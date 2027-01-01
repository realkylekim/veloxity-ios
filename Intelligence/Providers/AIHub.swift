import Foundation
import Network
import CryptoKit

/// Where the app meets the engine: one engine, the app's own rules for the network, and the answers to what a
/// service may be given.
final class AIHub:@unchecked Sendable {
    static let shared = AIHub()
    /// Defaults hold which service is in use and which history belongs to it, nothing else.
    static let space = "directProvider.space"
    private let lock = NSRecursiveLock()
    private var made:AIEngine?
    private static let adapters:Void = {
        AIWire.register(); AINative.register(); AIBuilder.register()
        AICustomAdapter.sign = { request,line in try await AISigner.sign(request,line) }
        AINetGuard.allows = { !Wall.shared.refuses($0) }
        AINetGuard.trusts = { trust,host in
            switch await Certificates.judge(trust) {
            case .fine: return true
            case .broken: Refusals.shared.note(host,.certificate)
            case .chinese(let name): Refusals.shared.note(host,.authority(name))
            }
            return false
        }
    }()
    static let transport = AINetTransport { provider in
        // The own network and this device are reached directly. No tunnel leads there.
        guard provider.reach == .internet else { return [] }
        guard await NetGate.shared.open() else { throw URLError(.cannotConnectToHost) }
        return NetGate.shared.proxies(for:"provider",tor:false)
    }

    /// Opened when first needed. While the device is locked its files cannot be read, so it is tried again.
    func engine() throws -> AIEngine {
        try lock.withLock {
            if let made { return made }
            _ = Self.adapters
            let engine = try AIEngine(transport:Self.transport,shield:PrivacyShield(folder:AIFile.root,naming:Self.naming,known:Self.known,keep:Self.keep,reader:Self.reader,media:Self.cleaner))
            made = engine
            AIMigration.run(engine)
            return engine
        }
    }
    /// Tests bring an engine with a folder and a server of their own.
    func use(_ engine:AIEngine?) { _ = Self.adapters; lock.withLock { made = engine } }

    static func identity(_ name:String) -> UUID {
        let b = Array(SHA256.hash(data:Data(("veloxity.dot." + name).utf8)))
        return UUID(uuid:(b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],b[8],b[9],b[10],b[11],b[12],b[13],b[14],b[15]))
    }
    var state:AIProviderRegistry.State { (try? engine())?.registry.snapshot.value ?? .init() }
    /// Names of what answers, for a line of text.
    func title(_ place:AIPlace) -> String {
        switch place {
        case .device: return L10n.string("On this device",table:.providers)
        case .cloud: return "Veloxity Cloud"
        case .model(let id): return state.model(id)?.title ?? id.name
        }
    }

    // MARK: Changes

    /// Keeps a new or changed service and its keys. The keys go to the Keychain and nowhere else.
    func keep(_ provider:AIProvider,keys:[AISecret]? = nil) async throws {
        let engine = try engine()
        try await engine.registry.put(provider)
        if let keys { try engine.registry.keys.vault.replace(provider.id,with:keys) }
    }
    func remove(_ id:UUID) async throws {
        let engine = try engine(), wasMain = CustomProvider.selected == id.uuidString
        try await engine.registry.remove(id)
        if wasMain { await MainActor.run { settle() } }
    }
    func configure(_ change:(inout AIRouting)->Void) async throws {
        let engine = try engine(); var routing = engine.registry.snapshot.value.routing
        change(&routing)
        try await engine.registry.configure(routing)
        await MainActor.run { settle() }
    }
    /// The model that answers in conversations from now on. The conversation and all that belongs to it stay.
    func choose(_ place:AIPlace,for task:AITask = .chat) async throws {
        try await configure { routing in
            let list = routing.choices[task] ?? []
            // The spares stay behind it, for when it cannot answer.
            routing.choices[task] = [place] + list.dropFirst().filter { $0 != place }
        }
        if task == .chat { try await MainActor.run { try activate() } }
    }

    // MARK: In use or not

    /// Answers come from the person's own services from here on, not from the account.
    @MainActor func activate() throws {
        guard ManagedAccess.current == .unmanaged else { throw HybridRuntime.needsCloud }
        guard let place = state.routing.choices[.chat]?.first else { throw CustomProvider.Failure(L10n.string("Choose a model first.",table:.providers)) }
        let defaults = UserDefaults.standard, id = place.id.provider.uuidString, before = CustomProvider.selected
        if defaults.string(forKey:Self.space) == nil { defaults.set(id,forKey:Self.space) }
        defaults.set(IntelligencePolicy.onDeviceOnly.rawValue,forKey:"inferencePolicy")
        defaults.set(id,forKey:CustomProvider.selection)
        defaults.set(false,forKey:"independentLocalMode")
        LocalModel.selected = nil
        if before != id { NotificationCenter.default.post(name:IntelligencePolicy.changed,object:nil) }
    }
    /// After a change to the choices: the service in use is the first that is chosen for conversations.
    @MainActor private func settle() {
        guard CustomProvider.selected != nil else { return }
        if state.routing.choices[.chat]?.first == nil { IntelligencePolicy.choose(.onDeviceOnly) } else { try? activate() }
    }

    // MARK: What leaves

    /// Whether a kind of personal thing may go to whatever answers this kind of work, without another question.
    func allows(_ kind:AIDatum,for task:AITask,dot:UUID? = nil) -> Bool {
        let state = state, dots = dot.flatMap { state.routing.dots[$0] }
        guard let first = [dots?.main].compactMap({ $0 }).first ?? state.routing.chosen(task).first else { return false }
        if first == .device { return true }
        return state.provider(first.id.provider)?.grants.answer(kind) == .allow
    }
}

/// Asks the person what a service may be given. The app sets `present`; where nobody can be asked the answer is no.
@MainActor final class AIConsent {
    enum Answer { case no, once, always }
    static let shared = AIConsent()
    var present:((AIPrivacy.Question) async -> Answer)?
    var preview:((AIPrivacy.Preview) async -> Bool)?
    /// A conversation is about to leave the place where it began.
    var move:((AIProvider,AIReach) async -> Bool)?
    /// A yes holds for one conversation until the app is closed.
    private var given:[String:Set<AIDatum>] = [:]
    private var asking:Task<Bool,Never>?

    func ask(_ question:AIPrivacy.Question,conversation:UUID?) async -> Bool {
        while let asking { _ = await asking.value }
        let key = question.provider.id.uuidString + (conversation?.uuidString ?? "")
        if conversation != nil, question.kinds.isSubset(of:given[key] ?? []) { return true }
        guard let present else { return false }
        let task = Task { () -> Bool in
            switch await present(question) {
            case .no: return false
            case .once: self.given[key,default:[]].formUnion(question.kinds); return true
            case .always:
                guard let engine = try? AIHub.shared.engine(), var provider = engine.registry.snapshot.value.provider(question.provider.id) else { return false }
                for kind in question.kinds { provider.grants.answers[kind] = .allow }
                do { try await engine.registry.put(provider) } catch { return false }
                return true
            }
        }
        asking = task
        defer { asking = nil }
        return await task.value
    }
    func show(_ item:AIPrivacy.Preview) async -> Bool { await preview?(item) ?? false }
    func moves(to provider:AIProvider,from start:AIReach) async -> Bool {
        while let asking { _ = await asking.value }
        guard let move else { return false }
        let task = Task { await move(provider,start) }; asking = task
        defer { asking = nil }
        return await task.value
    }
    /// Covered details that are needed as they are.
    var shield:((ShieldQuestion) async -> Bool)?
    func shielded(_ question:ShieldQuestion) async -> Bool {
        while let asking { _ = await asking.value }
        guard let shield else { return false }
        let task = Task { await shield(question) }; asking = task
        defer { asking = nil }
        return await task.value
    }
    func forget() { given = [:] }
}

extension AIFault:LocalizedError {
    var errorDescription:String? {
        let key = switch kind {
        case .setup: "Something in the setup of this provider isn’t right."
        case .credentials: "The key was refused. Check it in Providers."
        case .forbidden: "This key may not use the model."
        case .missing: "The provider doesn’t have this model."
        case .rejected: "The provider didn’t accept the request."
        case .tooLong: "This conversation is too long for the model."
        case .busy: "The provider is busy or the limit is reached. Try again soon."
        case .down: "The provider isn’t working right now."
        case .offline: "There is no connection to the provider."
        case .timeout: "The provider took too long to answer."
        case .interrupted: "The answer broke off. Try again."
        case .unreadable: "The provider answered in a form that can’t be read."
        case .unsupported: "None of your models can do this."
        case .filtered: "The provider declined to answer."
        case .notAllowed where declined: "Not sent. You decided to keep it."
        case .notAllowed: "This wasn’t sent, because it isn’t allowed for the provider."
        case .shielded: "This wasn’t sent, because private details in it can’t be made safe. Change the protection or leave them out."
        case .overBudget: "Your budget for this is used up."
        case .cancelled: "Stopped."
        }
        return L10n.string(key,table:.providers)
    }
}
