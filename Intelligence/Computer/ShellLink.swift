import Foundation

/// A computer over SSH, with its files over SFTP.
final class ShellLink:ComputerLink,@unchecked Sendable {
    private(set) var abilities:Set<ComputerAbility> = [.terminal,.files]
    private(set) var system = ""
    /// Its commands follow the rules of Unix. Windows servers have others.
    private(set) var unix = false
    private let computer:Computer, secret:ComputerSecret
    private let trusts:@Sendable (_ kind:String,_ print:String)->Bool, gone:@Sendable (String)->Void
    private var shell:OpaquePointer?
    private let line = NSLock()
    /// Calls that are using the connection. It is only taken down when nobody does.
    private var users = 0, over = false
    private static let desk = DispatchQueue(label:"computer.ssh",attributes:.concurrent)

    init(_ computer:Computer,_ secret:ComputerSecret,trusts:@escaping @Sendable (String,String)->Bool,gone:@escaping @Sendable (String)->Void) { self.computer = computer; self.secret = secret; self.trusts = trusts; self.gone = gone }
    deinit { if let shell { Self.desk.async { [shell] in VXShellClose(shell) } } }

    private final class Ears { let trusts:@Sendable (String,String)->Bool, gone:@Sendable (String)->Void; init(_ trusts:@escaping @Sendable (String,String)->Bool,_ gone:@escaping @Sendable (String)->Void) { self.trusts = trusts; self.gone = gone } }
    static func taken(_ why:UnsafeMutablePointer<CChar>?) -> String { guard let why else { return "" }; defer { VXShellDrop(why) }; return String(cString:why) }

    private func work<T:Sendable>(_ job:@escaping @Sendable (OpaquePointer) throws -> T) async throws -> T {
        guard let shell = line.withLock({ () -> OpaquePointer? in guard !over, let shell else { return nil }; users += 1; return shell }) else { throw ComputerFault.lost }
        return try await withCheckedThrowingContinuation { next in
            Self.desk.async { [self] in
                let result = Result { try job(shell) }
                let last = line.withLock { users -= 1; return over && users == 0 && self.shell != nil ? { defer { self.shell = nil }; return self.shell }() : nil }
                if let last { VXShellClose(last) }
                next.resume(with:result)
            }
        }
    }
    func open() async throws {
        let ears = Unmanaged.passRetained(Ears(trusts,gone)), computer = computer, secret = secret
        let made:Result<OpaquePointer,ComputerFault> = await withCheckedContinuation { next in
            Self.desk.async {
                var why:UnsafeMutablePointer<CChar>?
                let shell = computer.host.withCString { host in computer.user.withCString { user in secret.password.withCString { password in secret.key.withCString { key in secret.passphrase.withCString { pass in
                    var options = VXShellOptions(host:host,user:user,password:password,key:key,passphrase:pass,port:UInt16(clamping:computer.port),seconds:15)
                    return VXShellOpen(&options,ears.toOpaque(),{ context,kind,print in Unmanaged<Ears>.fromOpaque(context!).takeUnretainedValue().trusts(String(cString:kind!),String(cString:print!)) ? 1 : 0 },
                                       { context,text in Unmanaged<Ears>.fromOpaque(context!).takeUnretainedValue().gone(String(cString:text!)) },&why)
                } } } } }
                next.resume(returning:shell.map { .success($0) } ?? .failure(ComputerFault.read(Self.taken(why))))
            }
        }
        let shell = try made.get()
        line.withLock { self.shell = shell; over = false }
        // What it is decides which tools make sense there.
        let asked = try? await run("uname -srm; . /etc/os-release 2>/dev/null; echo \"$PRETTY_NAME\"; for t in tmux screen git python3 node docker brew apt dnf apk pacman systemctl; do command -v $t; done; true",input:nil,seconds:12) { _,_ in }
        if let asked, asked.status == 0 || !asked.out.isEmpty, let head = asked.text.split(separator:"\n").first, !head.lowercased().contains("not recognized") {
            unix = true
            let words = asked.text.split(separator:"\n").map(String.init), tools = words.filter { $0.hasPrefix("/") }.map { ($0 as NSString).lastPathComponent }
            system = words.filter { !$0.hasPrefix("/") }.joined(separator:", ").replacingOccurrences(of:"Darwin",with:"macOS (Darwin)") + (tools.isEmpty ? "" : ". Has " + tools.joined(separator:", "))
            abilities.formUnion([.processes,.power])
            if !Set(tools).isDisjoint(with:["apt","dnf","apk","pacman","brew"]) { abilities.insert(.packages) }
        } else if let asked = try? await run("ver",input:nil,seconds:12,heard:{ _,_ in }) { system = asked.text.trimmingCharacters(in:.whitespacesAndNewlines) }
    }
    func close() async {
        let last = line.withLock { over = true; return users == 0 ? { defer { shell = nil }; return shell }() : nil }
        if let last { await withCheckedContinuation { next in Self.desk.async { VXShellClose(last); next.resume() } } }
    }
    func latency() async -> Double? { (try? await work { VXShellPing($0) }).flatMap { $0 < 0 ? nil : $0 } }
    /// A socket to a port that this computer can reach.
    func tunnel(_ host:String,_ port:Int) async throws -> Int32 {
        try await work { shell in var why:UnsafeMutablePointer<CChar>?; let fd = VXShellTunnel(shell,host,UInt16(clamping:port),&why); guard fd >= 0 else { throw AgentProblem(Self.taken(why)) }; return fd }
    }

    private final class Run:@unchecked Sendable {
        let heard:@Sendable (Int,Data)->Void, ended:@Sendable (Int32)->Void
        init(_ heard:@escaping @Sendable (Int,Data)->Void,_ ended:@escaping @Sendable (Int32)->Void) { self.heard = heard; self.ended = ended }
    }
    private func start(_ command:String,rows:Int,columns:Int,heard:@escaping @Sendable (Int,Data)->Void,ended:@escaping @Sendable (Int32)->Void) async throws -> UInt64 {
        try await work { shell in
            let run = Unmanaged.passRetained(Run(heard,ended))
            var why:UnsafeMutablePointer<CChar>?
            let id = VXShellRun(shell,command,UInt32(rows),UInt32(columns),run.toOpaque(),{ context,stream,bytes,count in
                Unmanaged<Run>.fromOpaque(context!).takeUnretainedValue().heard(Int(stream),Data(bytes:bytes!,count:count))
            },{ context,status in Unmanaged<Run>.fromOpaque(context!).takeRetainedValue().ended(status) },&why)
            guard id != 0 else { run.release(); throw AgentProblem("The command did not start: " + Self.taken(why)) }
            return id
        }
    }
    func run(_ command:String,input:Data?,seconds:Double,heard:@escaping @Sendable (Int,Data)->Void) async throws -> ComputerRun {
        let caught = LinuxLink.Catch(), end = Later()
        let id = try await start(command,rows:0,columns:0,heard:{ caught.add($0,$1); heard($0,$1) },ended:{ end.set($0) })
        Task { [self] in
            if let input { for at in stride(from:0,to:input.count,by:32768) { let piece = input.subdata(in:at..<min(input.count,at + 32768)); _ = try? await work { shell in piece.withUnsafeBytes { VXShellWrite(shell,id,$0.bindMemory(to:UInt8.self).baseAddress,$0.count) } } } }
            _ = try? await work { VXShellFinish($0,id) }
        }
        let run = try await LinuxLink.waited(caught,seconds:seconds,stop:{ signal in
            Task { [weak self] in _ = try? await self?.work { shell in signal == 9 ? { _ = VXShellSignal(shell,id,"KILL"); VXShellStop(shell,id) }() : { _ = VXShellSignal(shell,id,"INT") }() } }
        }) { end.then($0) }
        if run.status == -1, !run.cut { throw ComputerFault.lost }
        return run
    }
    final class Later:@unchecked Sendable {
        private let line = NSLock(); private var value:Int32?, next:(@Sendable (Int32)->Void)?
        func set(_ now:Int32) { let call = line.withLock { value = now; defer { next = nil }; return next }; call?(now) }
        func then(_ call:@escaping @Sendable (Int32)->Void) { let known = line.withLock { if value == nil { next = call }; return value }; if let known { call(known) } }
    }
    private final class Remote:ComputerShell,@unchecked Sendable {
        let link:ShellLink, id:UInt64
        init(_ link:ShellLink,_ id:UInt64) { self.link = link; self.id = id }
        func type(_ data:Data) async throws { let id = id; guard try await link.work({ shell in data.withUnsafeBytes { VXShellWrite(shell,id,$0.bindMemory(to:UInt8.self).baseAddress,$0.count) } }) == 0 else { throw AgentProblem("The terminal is closed.") } }
        func resize(rows:Int,columns:Int) async { let id = id; _ = try? await link.work { VXShellResize($0,id,UInt32(rows),UInt32(columns)) } }
        func close() async { let id = id; try? await link.work { VXShellStop($0,id) } }
    }
    func shell(_ command:String,rows:Int,columns:Int,heard:@escaping @Sendable (Data)->Void,ended:@escaping @Sendable (Int32)->Void) async throws -> any ComputerShell {
        Remote(self,try await start(command,rows:rows,columns:columns,heard:{ heard($1) },ended:ended))
    }

    // MARK: Files

    private static func kind(_ mark:Substring) -> ComputerFile.Kind { switch mark { case "d": .folder; case "f": .file; case "l": .link; default: .other } }
    private static func read(_ data:Data) -> [ComputerFile] {
        var files = [ComputerFile]()
        for row in data.split(separator:0) {
            let parts = String(decoding:row,as:UTF8.self).split(separator:"\t",maxSplits:4,omittingEmptySubsequences:false)
            guard parts.count == 5 else { continue }
            let changed = Date(timeIntervalSince1970:Double(parts[2]) ?? 0)
            files.append(ComputerFile(kind:kind(parts[0]),name:String(parts[4]),size:Int64(parts[1]) ?? 0,changed:changed,mode:String(parts[3])))
        }
        return files
    }
    private static func home(_ path:String) -> String { path == "~" ? "." : path.hasPrefix("~/") ? String(path.dropFirst(2)) : path }
    private func ask(_ call:@escaping @Sendable (OpaquePointer,UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>)->Bool) async throws {
        try await work { shell in var why:UnsafeMutablePointer<CChar>?; guard call(shell,&why) else { let text = Self.taken(why); throw text == "stopped" ? CancellationError() as Error : AgentProblem(text) } }
    }
    func list(_ path:String) async throws -> [ComputerFile] {
        let place = Self.home(path)
        let all:[ComputerFile] = try await work { shell in
            var why:UnsafeMutablePointer<CChar>?, count = 0
            guard let text = VXShellList(shell,place,&count,&why) else { throw AgentProblem(Self.taken(why)) }
            defer { VXShellDrop(text) }
            return Self.read(Data(bytes:text,count:count))
        }
        return all.filter { $0.name != "." && $0.name != ".." }.sorted { first,second in
            let one = first.kind == .folder, two = second.kind == .folder
            return one == two ? first.name < second.name : one
        }
    }
    func look(_ path:String) async throws -> ComputerFile? {
        let place = Self.home(path)
        return try await work { shell in
            var why:UnsafeMutablePointer<CChar>?, count = 0
            guard let text = VXShellLook(shell,place,&count,&why) else { _ = Self.taken(why); return nil }
            defer { VXShellDrop(text) }
            return Self.read(Data(bytes:text,count:count)).first
        }
    }
    private final class Moved { let call:@Sendable (Double)->Bool; init(_ call:@escaping @Sendable (Double)->Bool) { self.call = call } }
    func fetch(_ path:String,to file:URL,most:Int64,moved:@escaping @Sendable (Double)->Bool) async throws {
        let place = Self.home(path)
        try await ask { shell,why in withExtendedLifetime(Moved(moved)) { box in VXShellFetch(shell,place,file.path,UInt64(max(0,most)),Unmanaged.passUnretained(box).toOpaque(),{ Unmanaged<Moved>.fromOpaque($0!).takeUnretainedValue().call($2 > 0 ? Double($1) / Double($2) : 1) ? 1 : 0 },why) == 0 } }
    }
    func send(_ file:URL,to path:String,moved:@escaping @Sendable (Double)->Bool) async throws {
        let place = Self.home(path)
        try await ask { shell,why in withExtendedLifetime(Moved(moved)) { box in VXShellSend(shell,file.path,place,Unmanaged.passUnretained(box).toOpaque(),{ Unmanaged<Moved>.fromOpaque($0!).takeUnretainedValue().call($2 > 0 ? Double($1) / Double($2) : 1) ? 1 : 0 },why) == 0 } }
    }
    func make(folder:String) async throws { let place = Self.home(folder); try await ask { VXShellMakeFolder($0,place,$1) == 0 } }
    func rename(_ from:String,_ to:String) async throws { let a = Self.home(from), b = Self.home(to); try await ask { VXShellRename($0,a,b,$1) == 0 } }
}

/// Keys for signing in to a server.
enum ShellKey {
    static func make(_ name:String) -> (key:String,open:String)? {
        var open:UnsafeMutablePointer<CChar>?
        guard let key = VXShellMakeKey(name,&open) else { return nil }
        defer { VXShellDrop(key) }
        return (String(cString:key),ShellLink.taken(open))
    }
    /// The half that may be shown, or nil when the text is no key or the passphrase is wrong.
    static func open(_ key:String,_ passphrase:String) -> String? { VXShellReadKey(key,passphrase).map { ShellLink.taken($0) } }
}
