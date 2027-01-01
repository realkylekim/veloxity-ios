import Combine
import Foundation

/// The one place that decides whether personal data may be used, by whom, and what is asked first.
@MainActor final class PersonalIntelligence:ObservableObject {
    static let shared = PersonalIntelligence()
    nonisolated static let changed = Notification.Name("personal.changed")

    @Published private(set) var settings = PersonalSettings.load()
    @Published private(set) var grants:[PersonalSource:PersonalGrant] = [:]
    private var watch:AnyCancellable?

    /// What the person is asked, and what they can answer. The app decides how it looks.
    enum Question:Sendable {
        case change(AgentPreview)
        /// What would be sent, to whom, and why.
        case send(Disclosure)
    }
    struct Disclosure:Sendable {
        var service:String
        var sources:[(PersonalSource,Int)]
        /// Exactly what would be sent.
        var sample:String
    }
    enum Answer:Sendable { case yes, always, no }
    /// Set by the app. Without it every question is answered no.
    var ask:(@MainActor (Question) async -> Answer)?
    /// Shows what is going on in the conversation that asked.
    var progress:(@MainActor (String?) -> Void)?
    /// Puts what was done into the answer being written.
    var acted:(@MainActor ([TurnAct]) -> Void)?
    /// Hands over what was read, so the answer can point at it.
    var cited:(@MainActor ([TurnSource]) -> Void)?
    /// Tells the Dot's journal about something that happened.
    var journal:(@MainActor (_ title:String,_ facts:[String],_ key:String) async -> Void)?

    private init() {
        watch = NotificationCenter.default.publisher(for:Self.changed).receive(on:RunLoop.main).sink { [weak self] _ in
            let now = PersonalSettings.load()
            if self?.settings != now { self?.settings = now }
        }
    }
    func edit(_ change:(inout PersonalSettings)->Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        settings = next
        next.save()
        NotificationCenter.default.post(name:Self.changed,object:self)
    }
    func refresh() async {
        var found:[PersonalSource:PersonalGrant] = [:]
        for provider in PersonalSources.all { found[provider.source] = await provider.grant() }
        // Access taken away in Settings ends here as well.
        for (source,grant) in found where grant == .refused && settings.chosen(source) != .disabled { await set(.disabled,for:source) }
        grants = found
    }
    /// Turning a kind on asks iOS first. Turning it off stops use at once and removes what was indexed.
    @discardableResult func set(_ mode:AgentAccess,for source:PersonalSource) async -> Bool {
        guard mode != .disabled else {
            edit { $0.set(.disabled,for:source); for key in $0.cloud.keys { $0.cloud[key]?.remove(source.rawValue) } }
            await PersonalIndexer.shared.clear(source)
            if source == .documents { DocumentSource.keep([]) }
            PersonalIndexer.schedule()
            return true
        }
        let provider = PersonalSources.provider(source)
        var grant = await provider.grant()
        if grant == .notAsked { grant = await provider.ask() }
        grants[source] = grant
        guard grant.usable else { return false }
        edit { $0.set(mode,for:source) }
        if source.indexed { PersonalIndexer.shared.start() }
        return true
    }
    func turn(_ on:Bool) async {
        edit { $0.on = on }
        if on { PersonalIndexer.shared.start() } else { PersonalIndexer.shared.stop(); ProactiveEngine.clearNotices() }
        PersonalIndexer.schedule()
    }
    /// Removes everything this system has made. What is in the calendar, photos and so on is not touched.
    func eraseAll() async {
        PersonalIndexer.shared.stop()
        ProactiveEngine.clearNotices()
        for source in PersonalSource.allCases { await PersonalIndexer.shared.clear(source) }
        await PersonalGraph.shared.erase()
        await PersonalGoals.shared.erase()
        await PersonalPlans.shared.erase()
        await PersonalAudit.shared.erase()
        ProactiveEngine.shared.forget()
        PersonalOwn.erase()
        PersonalBox.shared.destroy()
        edit { $0 = PersonalSettings() }
        PersonalIndexer.schedule()
    }

    /// Opens the tools for one answer, or returns nil when there is nothing to use.
    func session(for agent:String = PersonalSettings.main) -> AgentSession? {
        guard settings.on, !settings.open(for:agent).isEmpty, ManagedAccess.current == .unmanaged else { return nil }
        return AgentSession(PersonalTools.all(settings,agent:agent),warden:Warden(agent:agent),note:agent == PersonalSettings.main ? ProactiveEngine.shared.context : nil)
    }

    struct Warden:AgentWarden {
        let agent:String
        func access(_ tool:AgentTool) async -> AgentAccess {
            // Read again for every call, so a change in Settings counts at once.
            let settings = PersonalSettings.load()
            guard let source = tool.source.flatMap(PersonalSource.init(rawValue:)) else { return settings.on ? .ask : .disabled }
            return settings.mode(source,for:agent)
        }
        func approve(_ tool:AgentTool,_ preview:AgentPreview) async -> Bool {
            let ask = await PersonalIntelligence.shared.ask
            return await ask?(.change(preview)) ?? .no != .no
        }
        func disclose(_ tool:AgentTool,_ outcome:AgentOutcome,to reader:AgentReader) async -> Bool {
            guard case .service(let id,let name) = reader else { return true }
            let kinds = Self.kinds(tool,outcome)
            let known = PersonalSettings.load().cloud[id] ?? []
            guard !kinds.allSatisfy({ known.contains($0.0.rawValue) }) else { return true }
            let ask = await PersonalIntelligence.shared.ask
            switch await ask?(.send(Disclosure(service:name,sources:kinds,sample:outcome.text))) ?? .no {
            case .no: return false
            case .yes: return true
            case .always:
                await PersonalIntelligence.shared.edit { $0.cloud[id,default:[]].formUnion(kinds.map(\.0.rawValue)) }
                return true
            }
        }
        static func kinds(_ tool:AgentTool,_ outcome:AgentOutcome) -> [(PersonalSource,Int)] {
            if !outcome.sources.isEmpty { return outcome.sources.compactMap { key,count in PersonalSource(rawValue:key).map { ($0,count) } }.sorted { $0.0.rawValue < $1.0.rawValue } }
            return tool.source.flatMap(PersonalSource.init(rawValue:)).map { [($0,outcome.count)] } ?? []
        }
        func mayRunAlone(_ tool:AgentTool,_ arguments:AgentArguments) async -> Bool {
            let rules = PersonalSettings.load().rules
            guard await PersonalAudit.shared.alone(since:Calendar.current.startOfDay(for:Date())) < rules.daily else { return false }
            let action = arguments["action"] ?? "create"
            switch PersonalSource(rawValue:tool.source ?? "") {
            case .calendar: return rules.events && (action == "create" || !rules.ownOnly || PersonalOwn.has(arguments["id"]))
            case .reminders:
                if action == "complete" { return rules.finishing }
                return rules.tasks && (action == "create" || !rules.ownOnly || PersonalOwn.has(arguments["id"]))
            case .music,.notifications,.memory: return true
            // Lights and heating always wait for a yes.
            default: return false
            }
        }
        func record(_ tool:AgentTool,_ outcome:AgentOutcome?,reader:AgentReader,changed:Bool) async {
            let settings = PersonalSettings.load()
            for (source,count) in Self.kinds(tool,outcome ?? AgentOutcome(text:"")) where count > 0 || changed {
                await PersonalAudit.shared.add(.init(source:source,tool:tool.name,count:count,service:count > 0 ? reader.name : nil,changed:changed,agent:agent,alone:changed && settings.mode(source,for:agent) == .auto))
            }
        }
        func acted(_ acts:[TurnAct]) async { await PersonalIntelligence.shared.acted?(acts) }
        func progress(_ text:String?) async { await PersonalIntelligence.shared.progress?(text) }
    }
}
