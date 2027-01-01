import Combine
import Foundation

/// A terminal that the person can watch: what a Dot ran, or a program that is open.
@MainActor final class ComputerTerminal:ObservableObject,Identifiable {
    let id:String, computer:UUID
    /// False for the one that only shows what was run.
    let live:Bool
    @Published private(set) var grid:TerminalGrid
    @Published private(set) var status:Int32?
    var title = ""
    private var shell:(any ComputerShell)?
    /// Everything it said since the model last asked.
    private var unread = Data()
    private var waiting = Data(), drawing = false

    init(_ id:String,_ computer:UUID,live:Bool,rows:Int = 24,columns:Int = 80) { self.id = id; self.computer = computer; self.live = live; grid = TerminalGrid(rows:rows,columns:columns) }
    func opened(_ shell:any ComputerShell) { self.shell = shell }
    /// Collects what arrives and draws it at most thirty times a second.
    func heard(_ data:Data) {
        waiting.append(data)
        unread.append(data)
        if unread.count > 200_000 { unread = Data(unread.suffix(100_000)) }
        guard !drawing else { return }
        drawing = true
        Task { try? await Task.sleep(for:.milliseconds(33)); flush() }
    }
    func flush() {
        drawing = false
        guard !waiting.isEmpty else { return }
        let data = waiting
        waiting = Data()
        grid.feed(data)
        let answers = grid.takeAnswers()
        if live, !answers.isEmpty, let shell { Task { try? await shell.type(answers) } }
    }
    func ended(_ status:Int32) { flush(); self.status = status; shell = nil }
    func type(_ data:Data) async throws { guard let shell else { throw AgentProblem("This terminal is closed.") }; try await shell.type(data) }
    func resize(rows:Int,columns:Int) { guard live, rows != grid.rows || columns != grid.columns else { return }; grid.resize(rows:rows,columns:columns); if let shell { Task { await shell.resize(rows:rows,columns:columns) } } }
    func close() async { await shell?.close() }
    /// What is new, as plain text. Programs that take over the whole screen are given as the screen.
    func news() -> String {
        flush()
        defer { unread = Data() }
        if grid.apart { return "The screen shows:\n" + grid.text }
        var plain = TerminalGrid(rows:200,columns:max(80,grid.columns))
        plain.feed(unread)
        return plain.text(last:2000)
    }
    var isEmpty:Bool { grid.text.isEmpty && grid.past.isEmpty }
}

/// One computer while it is connected. Every Dot that uses it shares this, so that nobody works against somebody else.
@MainActor final class ComputerSession:ObservableObject,Identifiable {
    enum State:Equatable { case connecting, on, off }
    nonisolated let id:UUID
    let boxed:Bool
    let link:any ComputerLink
    @Published var state = State.connecting
    @Published var terminals:[ComputerTerminal] = []
    @Published private(set) var screen:(any ComputerScreen)?
    @Published var pointer:CGPoint?
    @Published var presses = 0
    /// Who has the mouse and the keyboard. Only one can.
    @Published var hands:String?
    var eyes:ScreenEyes?
    /// Its programs stand still because nobody used it for a while.
    var asleep = false
    var used = Date()
    /// The folder each Dot is in, so that several can work side by side.
    var folders:[String:String] = [:]
    var outputs:[String:String] = [:]
    var order:[String] = []

    init(_ computer:Computer,link:any ComputerLink,boxed:Bool) { id = computer.id; self.link = link; self.boxed = boxed
        // On the device itself the programs come without a desktop, until the person wants to see it.
        if link is LinuxLink { shape = UserDefaults.standard.string(forKey:Self.key(computer.id)).flatMap(ComputerShape.init) ?? .apps }
    }
    /// The log of what was run, first in the list.
    var log:ComputerTerminal {
        if let log = terminals.first(where:{ !$0.live }) { return log }
        let log = ComputerTerminal("log",id,live:false)
        terminals.insert(log,at:0)
        return log
    }
    /// The Linux on this device can show each window by itself, and so can Windows where that is allowed. VNC only knows the whole desktop.
    var parts:Bool { (link is LinuxLink || link is WindowsLink) && link.abilities.contains(.screen) }
    /// Is told of every new picture, for whoever has to know when it ends.
    var changed:((any ComputerScreen)->Void)?
    @Published private(set) var shape = ComputerShape.desktop
    @Published private(set) var programs:[SeamProgram] = []
    var seam:SeamScreen? { screen as? SeamScreen }
    /// What the programs are made of, for showing them with the controls of this device. Started with the first window.
    private(set) var parted:NativeLink?
    private var parting = false, partedAt = Date.distantPast
    func part() async -> NativeLink? {
        if let parted, !parted.isOver { return parted }
        // When it ends again and again the programs keep their own look.
        guard !parting, Date.now.timeIntervalSince(partedAt) > 8, let linux = link as? LinuxLink else { return nil }
        parting = true; partedAt = .now; defer { parting = false }
        parted = try? await linux.parts(); return parted
    }
    /// The programs that were open the last time have been brought back, or somebody opened one.
    var restored = false
    /// What gives the picture.
    private(set) var picture:(any ComputerScreen)?
    private var turning:Task<any ComputerScreen,Error>?
    /// How large letters are in windows of their own, and what everything else is multiplied with.
    nonisolated static let letters = (dpi:92,scale:2)

    func show() async throws -> any ComputerScreen {
        if let turning { return try await turning.value }
        if let picture, !picture.news.ended, seam?.isOver != true { return picture }
        let shape = parts ? shape : .desktop
        let task = Task { () throws -> any ComputerScreen in
            if shape == .apps, let windows = link as? WindowsLink {
                programs = SeamProgram.windows(SeamShelf.load(id))
                do { return try await windows.apart() } catch { if Task.isCancelled { throw error }; self.shape = .desktop; return try await link.show() }
            }
            guard shape == .apps, let linux = link as? LinuxLink else { return try await link.show() }
            let screen:SeamScreen
            // When that does not work the desktop always does.
            do { screen = try await linux.apart(dpi:Self.letters.dpi,scale:Self.letters.scale) } catch { if Task.isCancelled { throw error }; self.shape = .desktop; return try await link.show() }
            Task { [weak self] in if let all = try? await linux.programs(SeamText.language), let self { programs = all; if !boxed { ComputerSearch.learn(all,id) } } }
            return screen
        }
        turning = task; defer { turning = nil }
        let begin = ContinuousClock.now, next = try await task.value
        if link is LinuxLink { RuntimeKeeper.shared.started(id,.desktop,Double((ContinuousClock.now - begin) / .milliseconds(1)) / 1000) }
        picture = next; screen = next; eyes = ScreenEyes(next); pointer = nil
        changed?(next)
        return next
    }
    private var mending:Task<Void,Never>?, falls:[Date] = []
    /// A desktop that falls over does not take the computer with it: its terminals, servers and files go on. Only the desktop is
    /// started anew. Whoever is told first calls this, the others join. When it falls again and again it stays closed.
    func mend() {
        guard mending == nil, picture != nil, state == .on else { return }
        falls = SessionFalls.recent(falls + [Date()])
        guard falls.count <= SessionFalls.most else { falls = []; mending = Task { await hide(); mending = nil }; return }
        mending = Task {
            defer { mending = nil }
            // The two halves of it end one after the other. Asked too early, the dead one would be handed out again.
            try? await Task.sleep(for:.milliseconds(400))
            guard state == .on, picture != nil else { return }
            do { _ = try await show() } catch { await hide() }
        }
    }
    /// Another way of showing the same programs. None of them notices, and nothing in them is lost.
    func turn(to next:ComputerShape) async throws {
        guard parts, next != shape || picture == nil else { return }
        if let turning { _ = try? await turning.value }
        shape = next
        UserDefaults.standard.set(next.rawValue,forKey:Self.key(id))
        // Letting go of the windows brings the desktop back.
        if let seam = picture as? SeamScreen { seam.close(); try? await Task.sleep(for:.milliseconds(200)) }
        screen = nil; picture = nil; eyes = nil
        _ = try await show()
        if shape != next { throw AgentProblem("The windows could not be shown by themselves. The desktop is shown.") }
    }
    /// Opens a program in a window of its own.
    func start(_ program:String) async throws {
        if let agent = (link as? LinuxLink)?.agent { _ = try await agent.call("app.open",["name":.text(program)],seconds:30); return }
        guard let windows = link as? WindowsLink else { throw AgentProblem("Programs cannot be opened by name on this computer.") }
        try windows.run(program)
        if !programs.contains(where:{ $0.id == program }) { programs.append(.windows(program)) }
    }
    func reload() async { if parts, let linux = link as? LinuxLink, let all = try? await linux.programs(SeamText.language) { programs = all } }
    nonisolated static func key(_ id:UUID) -> String { "computer.shape." + id.uuidString }
    func hide() async { screen = nil; picture = nil; eyes = nil; pointer = nil; hands = nil; await link.hide() }
    func keep(_ text:String) -> String {
        let name = "out" + String((order.last.flatMap { Int($0.dropFirst(3)) } ?? 0) + 1)
        outputs[name] = text; order.append(name)
        if order.count > 12 { outputs[order.removeFirst()] = nil }
        return name
    }
}

/// How often a desktop may fall over before nobody tries any more.
enum SessionFalls {
    static let most = 3, within = 60.0
    static func recent(_ all:[Date],now:Date = Date()) -> [Date] { all.filter { now.timeIntervalSince($0) < within } }
}

/// Opens the right kind of connection for a computer, and finds out who is at the other end.
enum ComputerConnector {
    private final class Doubts:@unchecked Sendable { private let line = NSLock(); private var last:ComputerDoubt?; var doubt:ComputerDoubt? { get { line.withLock { last } } set { line.withLock { last = newValue } } } }
    /// Throws a `ComputerDoubt` when the person has to look at a key first.
    static func open(_ computer:Computer,secret:ComputerSecret? = nil,through way:Computer? = nil,boxed:Bool = false,gone:@escaping @Sendable (String)->Void = { _ in }) async throws -> any ComputerLink {
        let secret = secret ?? ComputerVault.load(computer.id), doubts = Doubts()
        func check(_ owner:UUID) -> @Sendable (String,String,String)->Bool {
            { place,name,print in
                let state = ComputerTrust.state(owner,place,print)
                if state != .known { doubts.doubt = ComputerDoubt(owner:owner,place:place,name:name,print:print,changed:state == .changed) }
                return state == .known
            }
        }
        let mine = check(computer.id), link:any ComputerLink
        switch computer.kind {
        case .linux:
            guard LinuxDisk.present(computer.id) else { throw ComputerFault.image }
            if boxed { try await LinuxDisk.shared.box(computer.id) } else if computer.saves { try? await LinuxDisk.shared.daily(computer.id,name:L10n.string("Automatic",table:.computer)) }
            link = LinuxLink(computer.id,box:boxed,desktop:computer.desktop)
        case .ssh: link = ShellLink(computer,secret,trusts:{ kind,print in mine("ssh",kind,print) },gone:gone)
        case .rdp: link = WindowsLink(computer,secret,trusts:mine)
        case .vnc:
            if let way {
                let theirs = check(way.id), door = ShellLink(way,ComputerVault.load(way.id),trusts:{ kind,print in theirs("ssh",kind,print) },gone:{ _ in })
                link = ViewLink(computer,secret,tunnel:{ try await door.open(); return try await door.tunnel(computer.host.isEmpty ? "127.0.0.1" : computer.host,computer.port) },trusts:mine)
            } else { link = ViewLink(computer,secret,tunnel:nil,trusts:mine) }
        }
        do { try await link.open(); return link }
        catch { await link.close(); throw doubts.doubt ?? error }
    }
}
