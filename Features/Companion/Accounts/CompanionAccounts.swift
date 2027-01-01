import Foundation
import Security
import UIKit

/// The one subscription linked to Companion. Chat, Dot and Voice read their
/// own provider settings and never see this type or its Keychain item.
@MainActor final class CompanionAccounts: ObservableObject {
    static let shared = CompanionAccounts()

    struct Link: Codable, Equatable {
        let service: CompanionService
        var grant: CompanionGrant
        var models: [CompanionModelChoice]
        var model: CompanionModelChoice
    }
    /// The issued client survives a sign-out, so signing in again does not
    /// register a second one. It carries no token.
    private struct Vault: Codable {
        var link: Link?
        var clients: [String: String] = [:]
    }

    @Published private(set) var link: Link?
    @Published private(set) var connecting: CompanionService?
    @Published private(set) var issue: String?
    /// A connected plan can rest while Xythera answers, without signing out.
    @Published private(set) var prefersPlan: Bool
    private let defaults: UserDefaults
    private static let preference = "companion.account.prefersPlan"
    /// The plan that answers now, if any.
    var active: Link? { prefersPlan ? link : nil }

    func prefer(plan: Bool) {
        guard plan != prefersPlan, !plan || link != nil else { return }
        prefersPlan = plan
        defaults.set(plan, forKey: Self.preference)
    }

    private var clients: [String: String] = [:]
    private var attempt: Task<Void, Never>?
    private var renewal: Task<CompanionGrant, Error>?
    private let store: any CompanionVault
    private let plans: @MainActor (CompanionService) -> (any CompanionSubscription)?

    init(store: (any CompanionVault)? = nil, defaults: UserDefaults = .standard, plans: @escaping @MainActor (CompanionService) -> (any CompanionSubscription)? = { $0.plan }) {
        let store = store ?? KeychainVault()
        self.store = store
        self.plans = plans
        self.defaults = defaults
        prefersPlan = defaults.object(forKey: Self.preference) as? Bool ?? true
        load()
    }

    private func load() {
        link = nil
        clients = [:]
        if let data = store.read(), let vault = try? JSONDecoder().decode(Vault.self, from: data) {
            link = vault.link
            clients = vault.clients
        }
    }

    /// A different Veloxity account signed in. It must not find this link.
    func rebind() {
        attempt?.cancel()
        renewal?.cancel()
        renewal = nil
        issue = nil
        load()
    }

    /// The person's own "on-device only" choice outranks a linked account.
    static var permitted: Bool {
        ManagedAccess.current == .unmanaged && !ServiceRegion.unavailable
            && (IntelligencePolicy.current != .onDeviceOnly || CustomProvider.active)
    }

    private func save() {
        let data = try? JSONEncoder().encode(Vault(link: link, clients: clients))
        if !store.write(data) { issue = companionText("companion.account.failed") }
    }

    func connect(_ service: CompanionService, browser: any CompanionBrowser) {
        guard connecting == nil, let plan = plans(service) else { return }
        guard Self.permitted else { issue = companionText("companion.account.deviceOnly"); return }
        issue = nil
        connecting = service
        attempt = Task {
            defer { connecting = nil }
            do {
                let previous = link?.service == service ? link?.grant : clients[service.rawValue].map {
                    CompanionGrant(access: "", client: $0)
                }
                let grant = try await plan.signIn(previous: previous, browser: browser)
                let models = try await plan.models(grant)
                try Task.checkCancellation()
                // Signed in, but the plan includes nothing to talk to.
                guard let first = models.first else { _ = await plan.revoke(grant); throw CompanionAccountError.notIncluded }
                let old = link
                let kept = old?.service == service ? models.first { $0.id == old?.model.id } : nil
                prefersPlan = true
                defaults.set(true, forKey: Self.preference)
                link = Link(service: service, grant: grant, models: models, model: kept ?? first)
                clients[service.rawValue] = grant.client
                save()
                if let old, old.service != service { _ = await plans(old.service)?.revoke(old.grant) }
            } catch { report(error, service) }
        }
    }

    func cancelConnecting() { attempt?.cancel() }

    func choose(_ model: CompanionModelChoice) {
        guard link?.models.contains(model) == true else { return }
        link?.model = model
        save()
    }

    /// Re-read what the plan includes. A model that left the plan is not kept.
    func refresh() async {
        guard let current = link, let plan = plans(current.service) else { return }
        do {
            let models = try await plan.models(try await grant(for: current, plan: plan))
            guard link?.service == current.service else { return }
            guard let first = models.first else { throw CompanionAccountError.notIncluded }
            link?.models = models
            if !models.contains(where: { $0.id == link?.model.id }) { link?.model = first }
            save()
            issue = nil
        } catch { if link?.service == current.service { report(error, current.service) } }
    }

    /// Local sign-out is immediate. The provider is then asked to end the session.
    func disconnect() async {
        attempt?.cancel()
        renewal?.cancel()
        renewal = nil
        guard let old = link else { return }
        link = nil
        issue = nil
        save()
        if let plan = plans(old.service), await !plan.revoke(old.grant), link == nil {
            issue = String(format: companionText("companion.account.unconfirmed"), old.service.name)
        }
    }

    func reply(_ instruction: String, _ text: String, _ history: [String], _ image: Data?,
               progress: @escaping @MainActor (String) -> Void) async throws -> String {
        guard let current = active, let plan = plans(current.service) else { throw CompanionAccountError.signInAgain }
        guard Self.permitted else { throw CompanionAccountError.unavailable }
        // A plan somebody brings along belongs to another company. It gets stand-ins like every other service.
        var asked = AIRequest(model: current.model.id, system: instruction)
        for line in history {
            let theirs = line.hasPrefix("Assistant: ")
            asked.messages.append(AIMessage(theirs ? .assistant : .user, theirs || line.hasPrefix("User: ") ? String(line.drop { $0 != " " }.dropFirst()) : line))
        }
        asked.messages.append(AIMessage(.user, [.text(text)] + (image.map { [.media(AIMedia(.image, "image/jpeg", $0))] } ?? [])))
        let shield = try await ShieldLine.open(asked, to: current.service.name, id: AIHub.identity("plan." + current.service.rawValue), service: current.service.rawValue)
        let safe = shield.request.messages, last = safe.last
        var picture: Data?
        for case .media(let media) in last?.parts ?? [] { picture = media.data }
        let turn = CompanionTurn(model: current.model.id, instruction: shield.request.system,
                                 history: safe.dropLast().map { ($0.role == .assistant ? "Assistant: " : "User: ") + $0.text }, text: last?.text ?? "", image: picture)
        var started = false
        let relay: @MainActor (String) -> Void = { [weak self] in
            guard self?.link?.service == current.service else { return }
            started = true
            progress($0)
        }
        func attempt(_ grant: CompanionGrant) async throws -> String {
            try await shield.whole(await plan.reply(turn, grant: grant) { text in
                if let shown = try? shield.whole(text, final: false), !shown.isEmpty { await relay(shown) }
            }, final: true)
        }
        let answer: String
        do { answer = try await attempt(try await grant(for: current, plan: plan)) }
        catch CompanionAccountError.signInAgain where !started && current.grant.refresh != nil {
            answer = try await attempt(try await grant(for: current, plan: plan, force: true))
        }
        // An account disconnected mid-reply must not deliver its answer.
        guard link?.service == current.service else { throw CancellationError() }
        return answer
    }

    /// Rotating refresh tokens can be used once, so concurrent turns share one renewal.
    private func grant(for current: Link, plan: any CompanionSubscription, force: Bool = false) async throws -> CompanionGrant {
        let latest = link?.service == current.service ? link!.grant : current.grant
        guard force ? latest == current.grant : latest.expired() else { return latest }
        let task = renewal ?? Task { try await plan.renew(latest) }
        renewal = task
        defer { if renewal == task { renewal = nil } }
        let next = try await task.value
        if link?.grant == latest { link?.grant = next; save() }
        return next
    }

    func message(for error: CompanionAccountError) -> String? {
        let name = (link?.service ?? connecting)?.name ?? ""
        func text(_ key: String) -> String { String(format: companionText("companion.account." + key), name) }
        switch error {
        case .cancelled: return nil
        case .declined: return text("declined")
        case .signInAgain: return text("expired")
        case .notIncluded: return text("notIncluded")
        case .limitReached: return text("limit")
        case .unavailable: return text("unavailable")
        case .failed: return text("failed")
        }
    }

    private func report(_ error: Error, _ service: CompanionService) {
        if error is CancellationError { return }
        issue = message(for: error as? CompanionAccountError ?? .unavailable)
    }
}

@MainActor protocol CompanionVault {
    func read() -> Data?
    func write(_ data: Data?) -> Bool
}

/// Readable only while this device is unlocked, and never synced or backed up.
struct KeychainVault: CompanionVault {
    private var match: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "si.veloxity.companion.subscription.v1",
         kSecAttrAccount as String: "link." + (UserDefaults.standard.string(forKey: "companion.activeScope") ?? ""), kSecAttrSynchronizable as String: false]
    }
    func read() -> Data? {
        var query = match, value: CFTypeRef?
        query[kSecReturnData as String] = true
        return SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess ? value as? Data : nil
    }
    func write(_ data: Data?) -> Bool {
        guard let data else { return [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(match as CFDictionary)) }
        let fields: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(match as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            return SecItemAdd(match.merging(fields) { $1 } as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }
}
