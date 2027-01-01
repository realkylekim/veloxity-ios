import Combine
import UIKit

/// Runs every computer that Dots work on. It opens them when they are needed, makes sure only one hand is on a screen,
/// asks the person before anything that needs a yes, and lets go of everything that is not used.
@MainActor final class ComputerAgent:ObservableObject {
    static let shared = ComputerAgent()
    enum Phase:Equatable { case idle, working, paused, person }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var sessions:[ComputerSession] = []
    /// The one that is shown.
    @Published var current:UUID?
    /// What is happening now, in the person's words.
    @Published private(set) var doing = ""
    /// Set by the app. Without it every question is answered no.
    var ask:(@MainActor (AgentPreview) async -> PersonalIntelligence.Answer)?
    /// How closely the person watches: 0 not at all, 1 small, 2 full.
    var watched = 0 { didSet { if watched != oldValue { pace(); if watched == 0, working.isEmpty { rest() } } } }

    /// Computers that have a window of their own, and how closely each is watched there. The person can hold several of them at
    /// once, and a Dot goes on working on another one meanwhile.
    private(set) var apart:[UUID:Int] = [:]
    func watch(_ id:UUID,_ closely:Int?) { guard apart[id] != closely else { return }; apart[id] = closely; objectWillChange.send(); pace(); if closely == nil, working.isEmpty { rest() } }
    /// The person takes only this one. A Dot waits for input on it, and everything else goes on.
    func hold(_ id:UUID) { guard let session = sessions.first(where:{ $0.id == id }) else { return }; session.hands = Self.person; session.pointer = nil; pace() }
    func release(_ id:UUID) { if let session = sessions.first(where:{ $0.id == id }), session.hands == Self.person { session.hands = nil }; pace() }

    private var chosen:[String:UUID] = [:]
    private var working = Set<String>(), agreed = Set<String>(), told = Set<String>(), stopped = Set<String>(), steps:[String:Int] = [:]
    private var awake = true, resting:Task<Void,Never>?, opening:[UUID:Task<ComputerSession,Error>] = [:], cooling = false

    private init() {
        let center = NotificationCenter.default
        center.addObserver(forName:UIApplication.didEnterBackgroundNotification,object:nil,queue:.main) { [weak self] _ in MainActor.assumeIsolated { self?.awake = false; self?.pace() } }
        center.addObserver(forName:UIApplication.willEnterForegroundNotification,object:nil,queue:.main) { [weak self] _ in MainActor.assumeIsolated { self?.awake = true; self?.pace() } }
        center.addObserver(forName:ProcessInfo.thermalStateDidChangeNotification,object:nil,queue:.main) { [weak self] _ in MainActor.assumeIsolated { self?.cool() } }
        center.addObserver(forName:UIApplication.didReceiveMemoryWarningNotification,object:nil,queue:.main) { [weak self] _ in MainActor.assumeIsolated { self?.slim() } }
    }
    static func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.computer) : L10n.filled(key,table:.computer,values) }
    /// Nothing is loaded and nothing is asked when the person has no computer or turned this off.
    static func ready(for agent:String) -> Bool { ComputerSettings.load().on && !ComputerBook.shared.open(for:agent).isEmpty }

    /// Whether a Dot is in the middle of something.
    var busy:Bool { !working.isEmpty }

    // MARK: One answer

    func prepare(for agent:String) {
        guard !working.contains(agent) else { return }
        stopped.remove(agent); steps[agent] = 0
        agreed = agreed.filter { !$0.hasPrefix(agent + "|") }
    }
    /// Called when an answer is written. Connections stay a while, so that the next message can go on from here.
    func finish(_ agent:String) {
        working.remove(agent)
        for session in sessions where session.hands == agent { session.hands = nil }
        guard working.isEmpty else { return }
        doing = ""
        if phase != .person { phase = .idle }
        pace()
        rest()
    }
    /// The person left a page that needed a computer. Nothing is closed that somebody still uses.
    func settle() { if working.isEmpty { rest() } }
    private func rest() {
        resting?.cancel()
        let minutes = max(1,ComputerSettings.load().rest)
        let still = min(RuntimeKeeper.shared.rules.still,minutes * 60)
        resting = Task { [weak self] in
            try? await Task.sleep(for:.seconds(still))
            guard !Task.isCancelled, let self, self.working.isEmpty, self.phase != .person, self.watched == 0 else { return }
            for session in self.sessions where self.apart[session.id] == nil { self.doze(session) }
            try? await Task.sleep(for:.seconds(minutes * 60 - still))
            guard !Task.isCancelled, self.working.isEmpty, self.phase != .person, self.watched == 0 else { return }
            for session in self.sessions where self.apart[session.id] == nil && !session.terminals.contains(where:{ $0.live && $0.status == nil }) { await self.close(session.id) }
        }
    }
    /// Its programs stand still where they are, and what they do not need goes back to the device. With the next touch they go
    /// on in the same place. Not while something runs that somebody counts on: a terminal, or a server others may ask.
    private func doze(_ session:ComputerSession) {
        guard !session.asleep, let linux = session.link as? LinuxLink, !session.terminals.contains(where:{ $0.live && $0.status == nil }), !LocalServers.shared.all.contains(where:{ $0.computer == session.id }) else { return }
        session.asleep = true; linux.hold(true); RuntimeKeeper.shared.tidy(true)
    }
    /// The same, asked for by name.
    func still(_ id:UUID) -> Bool {
        guard let session = sessions.first(where:{ $0.id == id && $0.state == .on }), let linux = session.link as? LinuxLink else { return false }
        session.asleep = true; linux.hold(true); RuntimeKeeper.shared.tidy(true); return true
    }
    private func wake(_ session:ComputerSession) {
        guard session.asleep, !cooling, phase != .paused else { return }
        let begin = ContinuousClock.now
        session.asleep = false; (session.link as? LinuxLink)?.hold(false)
        RuntimeKeeper.shared.started(session.id,.resumed,Double((ContinuousClock.now - begin) / .milliseconds(1)) / 1000)
    }
    private func slim() { guard working.isEmpty, watched == 0 else { return }; Task { for session in sessions where apart[session.id] == nil { await session.hide() } } }
    /// The picture is asked for as often as somebody needs it, and not at all when nobody does.
    func repace() { pace() }
    private func pace() {
        RuntimeKeeper.shared.use(awake && (watched > 0 || !apart.isEmpty || !working.isEmpty))
        let least = max(1,1000 / RuntimeKeeper.shared.rules.frames)
        for session in sessions {
            let closely = apart[session.id] ?? (session.id == current ? watched : 0), seen = closely > 0 && session.screen != nil
            if closely > 0 { wake(session) }
            (session.screen ?? session.picture)?.pace(!awake ? 0 : seen ? (closely == 2 ? least : max(40,least)) : working.isEmpty ? 0 : 250)
        }
    }
    /// At the hottest level the programs of the local Linux stand still until the device has cooled down.
    private func cool() {
        pace()
        let hot = ProcessInfo.processInfo.thermalState == .critical
        guard hot != cooling else { return }
        cooling = hot
        for session in sessions { (session.link as? LinuxLink)?.hold(hot || session.asleep) }
        if hot, phase == .working { doing = Self.say("Waiting for the device to cool down") }
    }

    // MARK: The person's controls

    func pause() { if phase == .working { phase = .paused; for session in sessions { (session.link as? LinuxLink)?.hold(true) } } }
    func resume() {
        for session in sessions { if session.hands == Self.person, apart[session.id] == nil { session.hands = nil }; if !cooling { session.asleep = false; (session.link as? LinuxLink)?.hold(false) } }
        phase = working.isEmpty ? .idle : .working
        pace()
        if working.isEmpty { rest() }
    }
    /// The person has the mouse and the keyboard. Whatever a Dot was about to do there waits.
    func takeOver(_ id:UUID? = nil) {
        guard let session = sessions.first(where:{ $0.id == id ?? current }) else { return }
        if phase == .paused { (session.link as? LinuxLink)?.hold(false) }
        session.hands = Self.person; session.pointer = nil; current = session.id; phase = .person
        pace()
    }
    static let person = "person"
    /// Ends what is going on everywhere, at once.
    func stop() {
        stopped.formUnion(working)
        for session in sessions {
            // What the person has in a window of its own is theirs, including its terminals.
            if apart[session.id] != nil, session.hands == Self.person { continue }
            session.hands = nil
            for terminal in session.terminals where terminal.live && terminal.status == nil { Task { await terminal.close() } }
        }
        let running = tasks; tasks = [:]
        for task in running.values { task() }
        if !cooling { for session in sessions { session.asleep = false; (session.link as? LinuxLink)?.hold(false) } }
        working = []; phase = .idle; doing = ""
        pace(); rest()
    }
    private var tasks:[UUID:()->Void] = [:]
    /// Something long that Stop has to end.
    func track<T:Sendable>(_ job:@escaping @Sendable () async throws -> T) async throws -> T {
        let id = UUID(), task = Task { try await job() }
        tasks[id] = { task.cancel() }
        defer { tasks[id] = nil }
        return try await withTaskCancellationHandler { try await task.value } onCancel:{ task.cancel() }
    }

    // MARK: Which computer

    /// The one that was named, the one in use, or the one that fits best.
    func pick(_ name:String?,for agent:String,needs:ComputerAbility? = nil) throws -> Computer {
        let book = ComputerBook.shared, all = book.open(for:agent)
        guard ComputerSettings.load().on, !all.isEmpty else { throw AgentProblem("The person has no computer that this Dot may use. One can be added in Settings, Intelligence, Computer.") }
        if let name {
            guard let found = book.find(name,for:agent) else { throw AgentProblem("There is no computer called \(name.prefix(60)). There is: " + all.map(\.name).joined(separator:", ")) }
            return found
        }
        func can(_ computer:Computer) -> Bool { needs.map { Self.likely(computer).contains($0) } ?? true }
        if let id = chosen[agent], let same = all.first(where:{ $0.id == id }), can(same) { return same }
        let use:Computer.Use? = needs == .screen ? .screen : needs == nil ? nil : .code
        guard let best = all.first(where:{ computer in can(computer) && use.map { computer.uses.contains($0) } ?? false }) ?? all.first(where:can) else { throw AgentProblem("None of the computers can do that. " + all.map { "\($0.name): " + Self.likely($0).map(\.rawValue).sorted().joined(separator:", ") }.joined(separator:". ")) }
        return best
    }
    func choose(_ computer:Computer,for agent:String) { chosen[agent] = computer.id }
    func chosen(for agent:String) -> UUID? { chosen[agent] }
    /// What a kind can do before anybody has looked. After connecting, the computer says so itself.
    static func likely(_ computer:Computer) -> Set<ComputerAbility> {
        switch computer.kind {
        case .linux: computer.desktop ? [.terminal,.files,.power,.snapshots,.packages,.processes,.screen] : [.terminal,.files,.power,.snapshots,.packages,.processes]
        case .ssh: [.terminal,.files,.power,.packages,.processes]
        case .vnc,.rdp: [.screen]
        }
    }

    // MARK: Connecting

    /// Whoever asks for it is about to use it, so its programs go on.
    func session(_ id:UUID) -> ComputerSession? { let found = sessions.first { $0.id == id && $0.state == .on }; if let found, found.asleep { wake(found) }; return found }
    /// The connection that is there, or a new one. Two that ask at once get the same.
    @discardableResult func connect(_ computer:Computer,boxed:Bool = false) async throws -> ComputerSession {
        if let ready = session(computer.id), ready.boxed == boxed { ready.used = Date(); return ready }
        if let already = opening[computer.id] { return try await already.value }
        if sessions.contains(where:{ $0.id == computer.id }) { await close(computer.id) }
        let task = Task { () throws -> ComputerSession in
            let id = computer.id, begin = ContinuousClock.now, first = !LinuxLink.runs
            let link = try await ComputerConnector.open(computer,through:computer.through.flatMap { ComputerBook.shared[$0] },boxed:boxed) { [weak self] _ in Task { @MainActor in self?.lost(id) } }
            let session = ComputerSession(computer,link:link,boxed:boxed)
            if let linux = link as? LinuxLink { linux.asked = { [weak linux] agent,value in guard let linux else { return }; Task { await DeviceHelp.shared.take(id,linux,agent,value) } } }
            if link.screen != nil { _ = try await session.show() }
            session.state = .on
            sessions.append(session)
            if let screen = session.screen {
                // Linux says itself when it ends. When only its desktop does, that is put up again.
                session.changed = { [weak self,weak session] screen in
                    // A new picture rests until somebody says how often it is wanted.
                    self?.pace()
                    screen.news.hear(id) { event in if case .ended = event { Task { @MainActor in if let session, session.link is LinuxLink { session.mend() } else { self?.lost(id) } } } }
                }
                session.changed?(screen)
            }
            if current == nil || sessions.count == 1 { current = id }
            ComputerBook.shared.edit(id) { $0.used = Date(); if !link.system.isEmpty { $0.system = link.system } }
            pace()
            if computer.kind == .linux { RuntimeKeeper.shared.started(id,first ? .cold : .warm,Double((ContinuousClock.now - begin) / .milliseconds(1)) / 1000) }
            return session
        }
        opening[computer.id] = task
        defer { opening[computer.id] = nil }
        return try await task.value
    }
    private func lost(_ id:UUID) {
        guard let session = sessions.first(where:{ $0.id == id }), session.state == .on else { return }
        session.state = .off
        if current == id, phase == .person { resume() }
    }
    /// Turned off by the person. One that was made for one time is deleted with everything on it.
    func off(_ id:UUID) async { await close(id); if ComputerBook.shared[id]?.passing == true { await drop(id) } }
    private func drop(_ id:UUID) async { await LinuxDisk.shared.remove(id); try? FileManager.default.removeItem(at:FileTools.Versions.folder(id)); ComputerBook.shared.remove(id) }
    /// What was made for one time and is left over from before the app was started.
    func sweep() { for one in ComputerBook.shared.all where one.passing && session(one.id) == nil { Task { await drop(one.id) } } }
    func close(_ id:UUID) async {
        guard let at = sessions.firstIndex(where:{ $0.id == id }) else { return }
        let session = sessions.remove(at:at)
        session.state = .off
        if current == id { current = sessions.last?.id }
        for terminal in session.terminals { await terminal.close() }
        await session.link.close()
        if sessions.isEmpty, phase == .person { phase = .idle }
    }

    // MARK: Before every step

    /// Waits while the person holds things, and ends when they said stop or the limit is reached.
    private func gate(_ agent:String,_ line:String) async throws {
        // It may have been stopped before it began.
        guard !stopped.contains(agent) else { throw AgentProblem("The person stopped the computer. Say what was done until then, and do nothing more there.") }
        if working.insert(agent).inserted, phase == .idle { phase = .working }
        resting?.cancel()
        while !awake || phase == .paused || cooling {
            try await Task.sleep(for:.milliseconds(150))
            if stopped.contains(agent) { throw AgentProblem("The person stopped the computer. Say what was done until then, and do nothing more there.") }
        }
        try Task.checkCancellation()
        steps[agent,default:0] += 1
        let most = ComputerSettings.load().steps
        guard steps[agent]! <= most else { throw AgentProblem("The limit of \(most) steps for one answer is reached. Say what is done and what is left.") }
        doing = line
        pace()
    }
    /// Everything a tool does comes through here: the gate, the connection, the person's rules, and the record.
    func act<T>(_ agent:String,_ name:String?,needs:ComputerAbility?,tool:String,line:String,effect:ShellWords.Effect,detail:String,beside:((ComputerSession) async throws -> Bool)? = nil,body:(ComputerSession,Computer) async throws -> T) async throws -> T {
        try await gate(agent,line)
        let computer = try pick(name,for:agent,needs:needs), mode = computer.mode(for:agent)
        var leave = ComputerDeed.Leave.free, deed = ComputerDeed(computer:computer.id,name:computer.name,agent:agent,tool:tool,detail:String(ComputerVault.load(computer.id).hide(in:detail).prefix(600)))
        do {
            leave = try await permit(agent,computer,mode,effect,line:line,detail:deed.detail)
            deed.leave = leave
            let session = try await reach(computer,boxed:mode == .sandbox && computer.kind == .linux)
            if let needs, !session.link.abilities.contains(needs) { throw AgentProblem("\(computer.name) cannot do that. It has: " + session.link.abilities.map(\.rawValue).sorted().joined(separator:", ") + ".") }
            choose(computer,for:agent)
            current = session.id; session.used = Date()
            var took = false
            defer { if took, session.hands == agent { session.hands = nil } }
            if needs == .screen {
                let start = ContinuousClock.now
                while true {
                    try running(agent)
                    guard let other = session.hands, other != agent else { session.hands = agent; took = true; break }
                    if let beside, StageAccess.beside(tool,person:other == Self.person,on:StageDesks[session.id]?.stageOn == true) {
                        let allowed = try await beside(session)
                        try running(agent)
                        // The person may have left, or moved a window, while we asked.
                        if session.hands != Self.person { continue }
                        if allowed, awake, phase != .paused, !cooling, !StageAccess.owned(session,agent).isEmpty { break }
                    }
                    if other != Self.person, .now - start > .seconds(60) { throw AgentProblem("Another Dot is using this screen. Try later, or use the terminal.") }
                    try await Task.sleep(for:.milliseconds(120))
                }
            }
            try running(agent)
            let result = try await body(session,computer)
            if needs == .screen { try running(agent) }
            await ComputerAudit.shared.add(deed)
            return result
        } catch {
            deed.worked = false
            if error is Refusal { deed.leave = .refused }
            let kept = deed
            Task { await ComputerAudit.shared.add(kept) }
            if let refusal = error as? Refusal { throw AgentProblem(refusal.text) }
            if error as? ComputerFault == .lost { lost(computer.id) }
            throw error
        }
    }
    struct Refusal:Error { let text:String }
    /// Connects, and lets the person look at a key that is new.
    private func reach(_ computer:Computer,boxed:Bool) async throws -> ComputerSession {
        do { return try await connect(computer,boxed:boxed) }
        catch let doubt as ComputerDoubt {
            guard !doubt.changed else { throw AgentProblem("\(computer.name) shows another identity than before. Somebody may be in between. Only the person can settle that, in Settings, Intelligence, Computer.") }
            let answer = await ask?(AgentPreview(title:Self.say("Trust %@?",computer.name),lines:[.init(icon:"lock.shield",text:doubt.print,detail:doubt.name)],caution:Self.say("You connect to it for the first time. Compare this fingerprint with the one on the computer."),confirm:Self.say("Trust"))) ?? .no
            guard answer != .no else { throw Refusal(text:"The person did not trust this computer. Do not try again.") }
            ComputerTrust.keep(doubt.owner,doubt.place,doubt.print)
            return try await reach(computer,boxed:boxed)
        }
    }
    private func running(_ agent:String) throws {
        try Task.checkCancellation()
        if stopped.contains(agent) { throw AgentProblem("The person stopped the computer.") }
    }
    private func permit(_ agent:String,_ computer:Computer,_ mode:ComputerMode,_ effect:ShellWords.Effect,line:String,detail:String) async throws -> ComputerDeed.Leave {
        let boxed = mode == .sandbox && computer.kind == .linux
        switch mode {
        case .disabled: throw Refusal(text:"The person does not allow this Dot to use \(computer.name).")
        case .observe where effect > .looks: throw Refusal(text:"Only looking is allowed on \(computer.name). Describe what you would do instead.")
        case .auto where effect <= .changes: return .free
        default: if effect == .looks || (boxed && effect != .sends) { return .free }
        }
        let key = agent + "|" + computer.id.uuidString, once = effect > .changes
        if !once, agreed.contains(key) { return .free }
        let why = switch effect { case .destroys: Self.say("This can delete data or change the system, and may not be undone."); case .sends: Self.say("This sends something to others or to another place."); default: "" }
        let preview = AgentPreview(title:Self.say("Do this on %@?",computer.name),lines:[.init(icon:computer.icon,text:detail.isEmpty ? line : detail,detail:detail.isEmpty ? "" : line)],caution:why,confirm:Self.say("Allow"),destructive:effect == .destroys,always:once ? nil : Self.say("Allow for this answer"))
        switch await ask?(preview) ?? .no {
        case .no: throw Refusal(text:"The person said no to this. Do not try it again or in another way. Ask what they want instead.")
        case .always: agreed.insert(key)
        case .yes: break
        }
        return .asked
    }
    /// For the few things that are asked for whatever the mode, such as typing a saved password.
    func confirm(_ preview:AgentPreview) async throws { guard await ask?(preview) ?? .no != .no else { throw AgentProblem("The person said no to this. Do not try again.") } }
    /// What a computer shows can be private. A service outside the device only gets it when the person agreed.
    func disclose(_ text:String,to service:String) async -> Bool {
        let name = current.flatMap { ComputerBook.shared[$0] }
        if name?.kind == .linux || ComputerSettings.load().readers.contains(service) || told.contains(service) { return true }
        let sample = text.count > 700 ? String(text.prefix(700)) + "…" : text
        switch await ask?(AgentPreview(title:Self.say("Let %@ read what your computer shows?",service),lines:[.init(icon:"display",text:sample)],caution:Self.say("The answer is written there, so it needs to see results from %@.",name?.name ?? Self.say("your computer")),confirm:Self.say("Allow"),always:Self.say("Always allow %@",service))) ?? .no {
        case .no: return false
        case .always: ComputerSettings.edit { $0.readers.insert(service) }
        case .yes: told.insert(service)
        }
        return true
    }
}
