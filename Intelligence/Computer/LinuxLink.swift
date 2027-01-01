import Foundation

/// The Linux on this device. A real user space with its own shell, packages and processes, separate from the app's files.
final class LinuxLink:ComputerLink,@unchecked Sendable {
    private let desktop:Bool
    var abilities:Set<ComputerAbility> { let all:Set<ComputerAbility> = [.terminal,.files,.power,.snapshots,.packages,.processes]; return desktop ? all.union([.screen]) : all }
    private(set) var system = "Dot OS"
    /// The service inside, which is missing in a Linux from before Dot OS.
    private(set) var agent:DotAgent?
    private var dot = false
    /// What a program inside asked of this device. Set by whoever may allow it.
    var asked:(@Sendable (DotAgent,DotValue)->Void)?
    /// Where work happens. Programs belong to an ordinary person there and not to the administrator.
    var home:String { dot ? "/home/dot" : "/root" }
    private let id:UUID, box:Bool
    private var name:String { Self.name(id,box) }
    var machine:String { name }
    private static func name(_ id:UUID,_ box:Bool) -> String { id.uuidString.prefix(8).lowercased() + (box ? "-box" : "") }
    /// Whether nothing reads or writes the disk any more. Only then may it be copied, exchanged or deleted.
    static func rests(_ id:UUID,box:Bool = false) -> Bool { VXLinuxDetach(name(id,box)) != -16 }
    private let line = NSLock()
    private var running:Set<Int32> = [], up = false
    /// Every call into the kernel waits for an answer, so none of them may hold a thread of Swift's own pool.
    private static let desk = DispatchQueue(label:"computer.linux",attributes:.concurrent)
    private static func work<T:Sendable>(_ job:@escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { next in desk.async { next.resume(with:Result { try job() }) } }
    }
    static let surroundings = ["PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin","HOME=/root","USER=root","LOGNAME=root","SHELL=/bin/sh","TERM=xterm-256color","LANG=C.UTF-8","PAGER=cat"]

    init(_ id:UUID,box:Bool = false,desktop:Bool = false) { self.id = id; self.box = box; self.desktop = desktop }

    private static let started = Flag()
    /// Whether the kernel is there already. The first machine takes longer than the next.
    static var runs:Bool { started.isSet }
    /// The one kernel of the app. It is started with the first machine and not before.
    private static func boot() throws {
        let hub = ComputerBook.folder.appending(path:"hub")
        // The path of a socket may have 103 letters at most. The simulator's folders are longer than that.
        #if targetEnvironment(simulator)
        let sockets = "/tmp/vxlx"
        #else
        let path = FileManager.default.temporaryDirectory.appending(path:"lx").path, sockets = path.hasPrefix("/private/var/") ? String(path.dropFirst(8)) : path
        #endif
        let state = VXLinuxStart(hub.path,sockets,"dot")
        guard state >= 0 else { throw AgentProblem("Linux could not start (\(state)).") }
        started.set()
    }
    func open() async throws {
        let folder = LinuxDisk.disk(id,box:box).path, name = name
        try await Self.work {
            try FileManager.default.createDirectory(at:ComputerBook.folder,withIntermediateDirectories:true)
            try Self.boot()
            let state = VXLinuxAttach(folder,name)
            // -16: it is still attached from before.
            guard state >= 0 || state == -16 else { throw AgentProblem("The disk could not be opened (\(state)).") }
            _ = VXLinuxNames(name)
        }
        listen(name,id)
        // A server may be told to stand still by an earlier session of the same machine.
        _ = VXLinuxHold(name,0)
        line.withLock { up = true; stands = false }
        let mark = URL(filePath:folder).deletingLastPathComponent().appending(path:box ? "new-box" : "new-disk")
        if FileManager.default.fileExists(atPath:mark.path) { try await renewed(); try? FileManager.default.removeItem(at:mark) }
        dot = FileManager.default.fileExists(atPath:folder + "/data/usr/bin/dot-agent")
        if dot { await freshen(folder); try await serve() }
        let found = try await run("(. /etc/os-release; echo $NAME $VERSION_ID); uname -m; for t in apk python3 uv git bash node sqlite3 gcc; do command -v $t; done; true",input:nil,seconds:20) { _,_ in }
        let words = found.text.split(separator:"\n")
        system = "\(words.first ?? "Linux")\(dot ? ", made of Alpine Linux" : "") (\(words.dropFirst().first ?? "i686"), emulated, 32-bit). Installed: " + words.dropFirst(2).map { ($0 as NSString).lastPathComponent }.joined(separator:", ") + ". Add more with apk." + (dot ? " You are the user dot; apk add, del and upgrade work without a password." : "")
    }
    /// A copy is a computer of its own. It must not share the name, the keys or the chance of the one it came from.
    private func renewed() async throws {
        let made = try await Self.work { try self.start(["/bin/sh","-c",Self.fresh],folder:"/",plain:true) }, done = Word()
        Darwin.close(made.in); Self.drain(made.out,DispatchGroup()) { _ in }; Self.drain(made.err,DispatchGroup()) { _ in }
        made.ending.then { done.set($0 == 0) }
        guard await done.wait(20) else { throw AgentProblem("The copy could not get an identity of its own.") }
    }
    static let fresh = "set -e; umask 022; head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \\n' > /etc/machine-id.new; echo >> /etc/machine-id.new; mv /etc/machine-id.new /etc/machine-id; rm -f /etc/ssh/ssh_host_*_key /etc/ssh/ssh_host_*_key.pub /var/lib/dbus/machine-id /var/lib/seedrng/* /var/lib/misc/random-seed; rm -rf /run/dot/desk /tmp/.X*-lock /tmp/.X11-unix"
    /// A computer keeps the service it was made with, so the one that came along with the app takes its place when it is another.
    /// The two are compared from outside, which costs the computer nothing. If this fails, the old one goes on.
    private func freshen(_ folder:String) async {
        guard let file = LinuxDesktop.file("dot-agent","bin"), let new = try? Data(contentsOf:file,options:.mappedIfSafe),
              let old = try? Data(contentsOf:URL(filePath:folder + "/data/usr/bin/dot-agent"),options:.mappedIfSafe), old != new else { return }
        let put = "set -e; umask 022; f=/usr/bin/dot-agent; cat > $f.new; [ $(wc -c < $f.new) = \(new.count) ]; chmod 755 $f.new; mv $f.new $f"
        guard let made = try? await Self.work({ try self.start(["/bin/sh","-c",put],folder:"/",plain:true) }) else { return }
        let done = Word()
        Self.drain(made.out,DispatchGroup()) { _ in }; Self.drain(made.err,DispatchGroup()) { _ in }
        made.ending.then { done.set($0 == 0) }
        _ = try? await Self.work {
            defer { Darwin.close(made.in) }
            try new.withUnsafeBytes { bytes in
                var at = 0
                while at < bytes.count { let n = Darwin.write(made.in,bytes.baseAddress! + at,bytes.count - at); if n < 0, errno == EINTR { continue }; guard n > 0 else { throw ComputerFault.lost }; at += n }
            }
        }
        _ = await done.wait(20)
    }
    /// Starts the service. It begins as the administrator and gives that up by itself.
    private func serve() async throws {
        let made = try await Self.work { try self.start(["/usr/bin/dot-agent","serve"],folder:"/",plain:true) }, ready = Word()
        Darwin.close(made.err)
        let box = Box()
        let agent = DotAgent(send:made.in) { [weak self] name,value in
            if name == "ready" { ready.set(true) } else if name == "host.request", let agent = box.agent { self?.asked?(agent,value) }
        }
        box.agent = agent
        Self.drain(made.out,DispatchGroup()) { agent.heard($0) }
        made.ending.then { _ in ready.set(false); agent.ended() }
        guard await ready.wait(4) else { throw AgentProblem("The service of Dot OS did not start.") }
        self.agent = agent
    }
    private final class Box:@unchecked Sendable { weak var agent:DotAgent? }
    func close() async {
        deaf(name,id)
        await hide()
        agent?.ended()
        let left = line.withLock { up = false; return running }, name = name
        _ = try? await Self.work {
            for pid in left { _ = VXLinuxSignal(pid,15) }
            // Everything has a moment to write what it holds. Then it is over.
            var state = VXLinuxDetach(name)
            for round in 0..<30 where state == -16 {
                if round == 5 { for pid in left { _ = VXLinuxSignal(pid,9) } }
                if round == 12 { _ = Self.quietly(name,"kill -9 -1") }
                usleep(100_000)
                state = VXLinuxDetach(name)
            }
        }
    }

    // MARK: Its desktop

    private var view:ViewScreen?, server:Int32?, making:Task<ViewScreen,Error>?
    var screen:(any ComputerScreen)? { line.withLock { view } }
    func show() async throws -> any ComputerScreen {
        guard desktop else { throw AgentProblem("The desktop is not installed on this Linux. Use its terminal, or tell the person that the desktop can be added in Settings, Intelligence, Computer.") }
        if let view = line.withLock({ server == nil ? nil : view }), !view.news.ended { return view }
        let task = line.withLock { () -> Task<ViewScreen,Error> in
            if let making { return making }
            let task = Task { try await self.draw() }
            making = task
            return task
        }
        defer { line.withLock { making = nil } }
        return try await task.value
    }
    private func draw() async throws -> ViewScreen {
        if let old = line.withLock({ server }) { _ = VXLinuxSignal(old,9) }
        let display = Int.random(in:20...89), port = Int.random(in:42000...58000), password = String((0..<8).map { _ in "abcdefghijkmnpqrstuvwxyz23456789".randomElement()! })
        let owner = id; await MainActor.run { LocalServers.shared.ignore(port:port,of:owner) }
        let made = try await Self.work { try self.start(LinuxDesktop.start(display:display,port:port,width:1024,height:768),folder:"/",plain:true) }
        line.withLock { server = made.pid }
        made.ending.then { [weak self] _ in self?.line.withLock { if self?.server == made.pid { self?.server = nil } } }
        try await Self.work {
            _ = (password + "\n").utf8CString.withUnsafeBytes { Darwin.write(made.in,$0.baseAddress!,password.utf8.count + 1) }
            Darwin.close(made.in); Darwin.close(made.err)
        }
        // "ready" comes with the first line. The rest of what it says is of no use.
        let group = DispatchGroup(), said = Word()
        Self.drain(made.out,group) { if String(decoding:$0,as:UTF8.self).contains("ready") { said.set(true) } }
        made.ending.then { _ in said.set(false) }
        guard await said.wait(20) else { throw AgentProblem("The desktop of Dot OS did not start.") }
        for round in 0..<20 {
            let view = ViewScreen { _,_,_ in true }
            do { try await view.open(host:"127.0.0.1",port:port,user:"",password:password); line.withLock { self.view = view }; return view }
            catch { if round == 19 { throw error }; try await Task.sleep(for:.milliseconds(min(300,20 << round))) }
        }
        throw ComputerFault.lost
    }
    // MARK: Its windows, one by one

    private nonisolated(unsafe) var renewed = false
    /// A desktop from an earlier version of the app cannot do this yet. Its programs stay open while it learns it.
    func renew() async throws {
        guard line.withLock({ defer { renewed = true }; return !renewed }) else { return }
        guard try await run("cat /usr/lib/apk/db/installed /lib/apk/db/installed 2>/dev/null | grep -x -A1 P:dot-desktop | grep -q -x V:" + LinuxDesktop.shell,input:nil,seconds:20,heard:{ _,_ in }).status != 0 else { return }
        let name = LinuxDesktop.parts[1]
        guard let agent, let file = LinuxDesktop.file(name,"apk") else { throw ComputerFault.image }
        try await send(file,to:"/home/dot/.dot/\(name).apk") { _ in true }
        try await agent.call("package.import",["path":.text(".dot/\(name).apk"),"unsigned":true,"offline":true],seconds:600)
        _ = try? await agent.call("file.remove",["path":.text(".dot/\(name).apk")])
        // The next one takes over the windows that are there.
        _ = try await run(LinuxDesktop.join + "[ -n \"$DISPLAY\" ] && { pkill -x dot-shell; sleep 0.3; setsid dot-shell >/run/dot/shell.log 2>&1 </dev/null & } ; sleep 0.4",input:nil,seconds:20) { _,_ in }
    }
    /// Takes the desktop away from around the programs and hands over each window. When this ends, for whatever reason, the desktop is back.
    func apart(dpi:Int,scale:Int) async throws -> SeamScreen {
        let base = try await show()
        try await renew()
        let made = try await Self.work { try self.start(["/bin/sh","-c",LinuxDesktop.whenUp + "exec dot-shell windows \(dpi) \(scale)"],folder:self.home) }
        let output = DispatchQueue(label:"computer.seam"), box = Seam(), agent = agent
        let screen = SeamScreen(base,tell:{ value in
            guard var data = try? JSONEncoder().encode(value) else { return }
            data.append(10)
            output.async { data.withUnsafeBytes { bytes in var at = 0; while at < bytes.count { let n = Darwin.write(made.in,bytes.baseAddress! + at,bytes.count - at); if n < 0, errno == EINTR { continue }; if n <= 0 { return }; at += n } } }
        },size:{ width,height in Task { _ = try? await agent?.call("display.size",["width":.number(Double(width)),"height":.number(Double(height))]) } },
        leave:{ output.async { Darwin.close(made.in) }; DispatchQueue.global().asyncAfter(deadline:.now() + 2) { _ = VXLinuxSignal(made.pid,15) } })
        box.screen = screen
        let caught = Catch(), shown = Word(), ear = UUID()
        screen.news.hear(ear) { [weak screen] event in if case .sized = event { shown.set(true) } else if case .ended = event { shown.set(false) } else if screen?.news.size != .zero { shown.set(true) } }
        defer { screen.news.hear(ear,nil) }
        Self.drain(made.err,DispatchGroup()) { caught.add(2,$0) }
        // One that gave up needs no more waiting for.
        made.ending.then { _ in shown.set(false) }
        Thread.detachNewThread { SeamReader.run(made.out) { box.screen } ; box.screen?.ended() }
        _ = await shown.wait(15)
        guard screen.news.size != .zero else { screen.close(); throw AgentProblem("The windows could not be shown by themselves. " + String(decoding:caught.run.err,as:UTF8.self).prefix(200)) }
        return screen
    }
    /// Listens to what the windows are made of, and changes it. The programs do not notice whether anybody does.
    func parts() async throws -> NativeLink {
        let made = try await Self.work { try self.start(["/bin/sh","-c",LinuxDesktop.whenUp + "exec dot-shell parts"],folder:self.home) }
        let output = DispatchQueue(label:"computer.parts")
        let link = await MainActor.run { NativeLink { data in
            output.async { data.withUnsafeBytes { bytes in var at = 0; while at < bytes.count { let n = Darwin.write(made.in,bytes.baseAddress! + at,bytes.count - at); if n < 0, errno == EINTR { continue }; if n <= 0 { return }; at += n } } }
        } }
        let group = DispatchGroup()
        Self.drain(made.out,group) { [weak link] in link?.heard($0) }
        Self.drain(made.err,DispatchGroup()) { _ in }
        made.ending.then { _ in output.async { Darwin.close(made.in) }; DispatchQueue.global().async { _ = group.wait(timeout:.now() + 0.5); Task { @MainActor [weak link] in link?.ended() } } }
        return link
    }
    private final class Seam:@unchecked Sendable { weak var screen:SeamScreen? }
    /// The programs with a window, in the person's language, each with its own picture.
    func programs(_ language:String) async throws -> [SeamProgram] {
        guard desktop else { return [] }
        try await renew()
        let run = try await run("dot-shell programs " + ShellWords.quote(language) + " 128",input:nil,seconds:40) { _,_ in }
        return run.text.split(separator:"\n").compactMap { DotValue.read(String($0)).flatMap(SeamProgram.init) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Ends every program of the desktop and gives its memory back. The terminal goes on.
    func hide() async {
        let (view,server) = line.withLock { () -> (ViewScreen?,Int32?) in defer { self.view = nil; self.server = nil }; return (self.view,self.server) }
        view?.close()
        guard let server else { return }
        _ = VXLinuxSignal(server,15)
        try? await Task.sleep(for:.milliseconds(400))
        _ = VXLinuxSignal(server,9)
        // Some of them step out of the group they were started in.
        let name = name
        _ = try? await Self.work { Self.quietly(name,"killall -q -9 Xvnc dot-shell dbus-daemon at-spi-bus-launcher at-spi2-registryd xterm pcmanfm mousepad; rm -f /run/dot/desk") }
    }

    /// Holds or lets go every program of this machine, for when the device is too warm or nobody looks.
    /// They do not notice: each is stopped where it is by the kernel, without a signal that a shell would tell the person about.
    func hold(_ on:Bool) {
        let change = line.withLock { () -> Bool in
            guard stands != on else { return false }
            stands = on; if on { since = .now } else { stood += .now - since }
            return true
        }
        if change { _ = VXLinuxHold(name,on ? 1 : 0) }
    }
    var busy:Bool { line.withLock { !running.isEmpty } }
    private var stands = false, since = ContinuousClock.now, stood = Duration.zero
    /// How long it stood still so far.
    private var held:Duration { line.withLock { stands ? stood + (.now - since) : stood } }

    private static func packed(_ words:[String]) -> [CChar] { words.flatMap { $0.utf8CString } + [0] }
    private static func quietly(_ name:String,_ command:String) -> Int32 {
        var a:Int32 = -1, b:Int32 = -1, c:Int32 = -1
        let pid = VXLinuxRun(name,packed(["/bin/sh","-c",command]),3,packed(surroundings),"/",0,0,&a,&b,&c,{ _,_,_ in },nil)
        for fd in [a,b,c] where fd >= 0 { Darwin.close(fd) }
        return pid
    }
    /// Waits for the end of a process that may be over before its number is known.
    private final class Ending:@unchecked Sendable {
        private let line = NSLock(); private var status:Int32?, next:((Int32)->Void)?
        func over(_ status:Int32) { let call = line.withLock { self.status = status; defer { next = nil }; return next }; call?(status) }
        func then(_ call:@escaping (Int32)->Void) { let known = line.withLock { if status == nil { next = call }; return status }; if let known { call(known) } }
        static func read(_ wait:Int32) -> Int32 { wait & 0x7f != 0 ? 128 + (wait & 0x7f) : (wait >> 8) & 0xff }
    }
    private func start(_ words:[String],folder:String,rows:Int = 0,columns:Int = 0,plain:Bool = false) throws -> (pid:Int32,in:Int32,out:Int32,err:Int32,ending:Ending) {
        guard line.withLock({ up }) else { throw ComputerFault.lost }
        // Only what the app itself starts for the system runs as the administrator.
        let words = dot && !plain ? ["/usr/bin/dot-agent","as","dot","--"] + words : words
        let ending = Ending(), context = Unmanaged.passRetained(ending).toOpaque()
        var a:Int32 = -1, b:Int32 = -1, c:Int32 = -1
        let pid = VXLinuxRun(name,Self.packed(words),Int32(words.count),Self.packed(Self.surroundings),folder,Int32(rows),Int32(columns),&a,&b,&c,{ context,_,status in
            // The kernel holds a lock here, so the rest happens elsewhere.
            let ending = Unmanaged<Ending>.fromOpaque(context!).takeRetainedValue()
            DispatchQueue.global().async { ending.over(Ending.read(status)) }
        },context)
        guard pid > 0 else {
            Unmanaged<Ending>.fromOpaque(context).release()
            throw AgentProblem(pid == -2 ? "There is no such program or folder." : "The program could not start (\(pid)).")
        }
        // A program that ended before it read everything must not end the app with it.
        _ = fcntl(a,F_SETNOSIGPIPE,1)
        line.withLock { _ = running.insert(pid) }
        ending.then { [weak self] _ in self?.line.withLock { _ = self?.running.remove(pid) } }
        return (pid,a,b,c,ending)
    }
    private static func drain(_ fd:Int32,_ group:DispatchGroup,_ heard:@escaping @Sendable (Data)->Void) {
        group.enter()
        desk.async {
            var piece = [UInt8](repeating:0,count:32768)
            while true { let n = Darwin.read(fd,&piece,piece.count); if n < 0, errno == EINTR { continue }; guard n > 0 else { break }; heard(Data(piece[0..<n])) }
            Darwin.close(fd)
            group.leave()
        }
    }

    func run(_ command:String,input:Data?,seconds:Double,heard:@escaping @Sendable (Int,Data)->Void) async throws -> ComputerRun {
        let made = try await Self.work { try self.start(["/bin/sh","-c",command],folder:self.home) }
        let caught = Catch(), group = DispatchGroup()
        Self.drain(made.out,group) { caught.add(1,$0); heard(1,$0) }
        Self.drain(made.err,group) { caught.add(2,$0); heard(2,$0) }
        Self.desk.async {
            input?.withUnsafeBytes { bytes in
                var at = 0
                while at < bytes.count { let n = Darwin.write(made.in,bytes.baseAddress! + at,bytes.count - at); if n <= 0 { break }; at += n }
            }
            Darwin.close(made.in)
        }
        return try await Self.waited(caught,seconds:seconds,held:{ [weak self] in self?.held ?? .zero },stop:{ _ = VXLinuxSignal(made.pid,$0) }) { done in
            made.ending.then { status in
                // A program left in the background can hold the pipe for good.
                DispatchQueue.global().async { _ = group.wait(timeout:.now() + 0.6); done(status) }
            }
        }
    }
    /// Ends with the command, with its time, or with the task that asked for it.
    static func waited(_ caught:Catch,seconds:Double,held:@escaping @Sendable ()->Duration = { .zero },stop:@escaping @Sendable (Int32)->Void,_ begin:@escaping (@escaping @Sendable (Int32)->Void)->Void) async throws -> ComputerRun {
        let late = Flag()
        let timer = Task {
            // While the person holds it, or the device cools down, its time does not run out.
            let before = held(), begin = ContinuousClock.now
            while true {
                let left = .seconds(seconds) - ((.now - begin) - (held() - before))
                guard left > .zero else { break }
                // Not all at once: it may begin to stand still meanwhile, and then this is asked again.
                try await Task.sleep(for:max(left,.milliseconds(50)))
            }
            late.set(); stop(2); try await Task.sleep(for:.seconds(2)); stop(9)
        }
        defer { timer.cancel() }
        let status = await withTaskCancellationHandler {
            await withCheckedContinuation { (next:CheckedContinuation<Int32,Never>) in let once = Flag(); begin { if once.set() { next.resume(returning:$0) } } }
        } onCancel:{ stop(2); DispatchQueue.global().asyncAfter(deadline:.now() + 1.5) { stop(9) } }
        try Task.checkCancellation()
        var run = caught.run
        run.status = status; run.cut = late.isSet
        return run
    }
    final class Flag:@unchecked Sendable { private let line = NSLock(); private var on = false; @discardableResult func set() -> Bool { line.withLock { defer { on = true }; return !on } }; var isSet:Bool { line.withLock { on } } }
    /// One answer that somebody waits for. It wakes them the moment it is there, and nobody asks again and again.
    final class Word:@unchecked Sendable {
        private let line = NSLock(); private var said:Bool?, next:CheckedContinuation<Bool,Never>?
        func set(_ yes:Bool) { let call = line.withLock { () -> CheckedContinuation<Bool,Never>? in guard said == nil else { return nil }; said = yes; defer { next = nil }; return next }; call?.resume(returning:yes) }
        /// False when it was no, when the time is up, or when the task was given up. For one that waits.
        func wait(_ seconds:Double) async -> Bool {
            let timer = Task { try await Task.sleep(for:.seconds(seconds)); self.set(false) }
            defer { timer.cancel() }
            return await withTaskCancellationHandler {
                await withCheckedContinuation { one in let known = line.withLock { () -> Bool? in if said == nil { next = one }; return said }; if let known { one.resume(returning:known) } }
            } onCancel:{ set(false) }
        }
    }
    /// Keeps the start and the end of what a program wrote, so that a flood cannot fill the memory.
    final class Catch:@unchecked Sendable {
        private let line = NSLock(); private var out = Data(), err = Data()
        static let most = 4 << 20
        func add(_ stream:Int,_ data:Data) { line.withLock { if stream == 1 { Self.join(&out,data) } else { Self.join(&err,data) } } }
        private static func join(_ all:inout Data,_ data:Data) { all.append(data); if all.count > most * 2 { all = Data(all.prefix(most / 2)) + Data(all.suffix(most / 2)) } }
        var run:ComputerRun { line.withLock { ComputerRun(out:out,err:err) } }
    }

    final class Shell:ComputerShell,@unchecked Sendable {
        let pid:Int32
        init(_ pid:Int32) { self.pid = pid }
        func type(_ data:Data) async throws {
            var left = data
            for _ in 0..<200 where !left.isEmpty {
                let now = left, n = try await LinuxLink.work { [pid] in now.withUnsafeBytes { VXLinuxType(pid,$0.baseAddress,$0.count) } }
                if n > 0 { left = Data(left.dropFirst(Int(n))) } else if n == -11 { try await Task.sleep(for:.milliseconds(20)) } else { throw AgentProblem("The terminal is closed.") }
            }
        }
        func resize(rows:Int,columns:Int) async { _ = VXLinuxResize(pid,Int32(rows),Int32(columns)) }
        func close() async { _ = VXLinuxSignal(pid,1); try? await Task.sleep(for:.milliseconds(300)); _ = VXLinuxSignal(pid,9) }
    }
    func shell(_ command:String,rows:Int,columns:Int,heard:@escaping @Sendable (Data)->Void,ended:@escaping @Sendable (Int32)->Void) async throws -> any ComputerShell {
        let words = command.isEmpty ? [dot ? "/bin/bash" : "/bin/sh","-l"] : ["/bin/sh","-c",command]
        let made = try await Self.work { try self.start(words,folder:self.home,rows:rows,columns:columns) }
        let group = DispatchGroup()
        Self.drain(made.out,group,heard)
        made.ending.then { status in DispatchQueue.global().async { _ = group.wait(timeout:.now() + 0.5); ended(status) } }
        return Shell(made.pid)
    }

    // MARK: Files, through programs that every Linux has

    private func plain(_ command:String,input:Data? = nil,seconds:Double = 60) async throws -> ComputerRun {
        let run = try await run(command,input:input,seconds:seconds) { _,_ in }
        guard run.status == 0 else { throw AgentProblem(String(decoding:run.err,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? "It ended with \(run.status)." : String(String(decoding:run.err,as:UTF8.self).prefix(300))) }
        return run
    }
    private static func read(_ line:Substring) -> ComputerFile? {
        let parts = line.split(separator:"|",maxSplits:4,omittingEmptySubsequences:false)
        guard parts.count == 5 else { return nil }
        let kind:ComputerFile.Kind = parts[0] == "directory" ? .folder : parts[0] == "symbolic link" ? .link : parts[0].contains("regular") ? .file : .other
        return ComputerFile(kind:kind,name:String(parts[4]),size:Int64(parts[1]) ?? 0,changed:Date(timeIntervalSince1970:Double(parts[2]) ?? 0),mode:String(parts[3]))
    }
    func list(_ path:String) async throws -> [ComputerFile] {
        let run = try await plain("cd " + ShellWords.quote(path) + " && find . -mindepth 1 -maxdepth 1 -print0 | xargs -0 -r stat -c '%F|%s|%Y|%a|%n'")
        return run.text.split(separator:"\n").compactMap(Self.read).map { var file = $0; file.name = String(file.name.dropFirst(2)); return file }.sorted { ($0.kind == .folder ? 0 : 1,$0.name) < ($1.kind == .folder ? 0 : 1,$1.name) }
    }
    func look(_ path:String) async throws -> ComputerFile? {
        let run = try await run("stat -L -c '%F|%s|%Y|%a|%n' " + ShellWords.quote(path),input:nil,seconds:20) { _,_ in }
        return run.status == 0 ? run.text.split(separator:"\n").first.flatMap(Self.read) : nil
    }
    func fetch(_ path:String,to file:URL,most:Int64,moved:@escaping @Sendable (Double)->Bool) async throws {
        guard let there = try await look(path), there.kind != .folder else { throw AgentProblem("There is no file at \(path).") }
        FileManager.default.createFile(atPath:file.path,contents:nil)
        let handle = try FileHandle(forWritingTo:file), made = try await Self.work { try self.start(["/bin/cat",path],folder:self.home) }
        Darwin.close(made.in); Darwin.close(made.err)
        try await Self.work {
            defer { Darwin.close(made.out); try? handle.close() }
            var piece = [UInt8](repeating:0,count:65536), done:Int64 = 0
            while done < most {
                let n = Darwin.read(made.out,&piece,Int(min(Int64(piece.count),most - done)))
                guard n > 0 else { break }
                try handle.write(contentsOf:piece[0..<n]); done += Int64(n)
                if !moved(there.size > 0 ? Double(done) / Double(there.size) : 1) { _ = VXLinuxSignal(made.pid,9); throw CancellationError() }
            }
            guard done == min(most,there.size) || there.size == 0 else { throw AgentProblem("Only \(done) of \(there.size) bytes arrived.") }
        }
    }
    func send(_ file:URL,to path:String,moved:@escaping @Sendable (Double)->Bool) async throws {
        let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0, handle = try FileHandle(forReadingFrom:file)
        let made = try await Self.work { try self.start(["/bin/sh","-c","cat > " + ShellWords.quote(path)],folder:self.home) }
        Darwin.close(made.out); Darwin.close(made.err)
        try await Self.work {
            defer { try? handle.close() }
            var done = 0
            while let piece = try handle.read(upToCount:65536), !piece.isEmpty {
                let wrote = piece.withUnsafeBytes { bytes in var at = 0; while at < bytes.count { let n = Darwin.write(made.in,bytes.baseAddress! + at,bytes.count - at); if n <= 0 { return false }; at += n }; return true }
                done += piece.count
                guard wrote, moved(size > 0 ? Double(done) / Double(size) : 1) else { break }
            }
            Darwin.close(made.in)
        }
        let status = await withCheckedContinuation { next in made.ending.then { next.resume(returning:$0) } }
        guard status == 0, try await look(path)?.size == Int64(size) else { throw AgentProblem("The file did not arrive in full.") }
    }
}
