import Foundation

/// A computer that is only reached through its screen, over VNC.
final class ViewLink:ComputerLink,@unchecked Sendable {
    let abilities:Set<ComputerAbility> = [.screen]
    private(set) var system = "A desktop over VNC"
    private let computer:Computer, secret:ComputerSecret, trusts:@Sendable (String,String,String)->Bool
    private let tunnel:(@Sendable () async throws -> Int32)?
    private var view:ViewScreen?
    var screen:(any ComputerScreen)? { view }
    var guarded:Int { view?.door.guarded ?? 0 }
    /// `tunnel` opens the way there through another computer.
    init(_ computer:Computer,_ secret:ComputerSecret,tunnel:(@Sendable () async throws -> Int32)?,trusts:@escaping @Sendable (String,String,String)->Bool) { self.computer = computer; self.secret = secret; self.tunnel = tunnel; self.trusts = trusts }
    func open() async throws {
        let view = ViewScreen(trusts:trusts), socket = try await tunnel?() ?? -1
        try await view.open(host:computer.host,port:computer.port,socket:socket,user:computer.user,password:secret.password)
        self.view = view
        system = "A desktop over VNC, \(Int(view.size.width))x\(Int(view.size.height))" + (view.door.guarded == 2 || tunnel != nil ? "" : ", not encrypted")
    }
    func close() async { view?.close(); view = nil }
    func latency() async -> Double? { tunnel == nil ? await ComputerPing.time(computer.host,computer.port) : nil }
}

/// A Windows desktop over RDP.
final class WindowsLink:ComputerLink,@unchecked Sendable {
    let abilities:Set<ComputerAbility> = [.screen]
    private(set) var system = "Windows over RDP"
    private let computer:Computer, secret:ComputerSecret, trusts:@Sendable (String,String,String)->Bool
    private var desk:DeskScreen?, apps = false, size = CGSize(width:1280,height:800)
    var screen:(any ComputerScreen)? { desk }
    init(_ computer:Computer,_ secret:ComputerSecret,trusts:@escaping @Sendable (String,String,String)->Bool) { self.computer = computer; self.secret = secret; self.trusts = trusts }
    func open() async throws { _ = try await join(nil) }
    @discardableResult private func join(_ seam:SeamDesk?) async throws -> DeskScreen {
        // Windows keeps what is open for the same person, so the next connection finds it again.
        if let old = desk { if old.size.width > 0 { size = old.size }; old.news.hush(); old.close(); desk = nil }
        let next = DeskScreen(seam:seam,trusts:trusts), folder = computer.shares ? ComputerShare.folder : nil
        seam?.desk = next
        try await next.open(computer,secret,size:size,folder:folder)
        desk = next; apps = seam != nil
        system = "Windows over RDP, \(Int(next.size.width))x\(Int(next.size.height))" + (folder == nil ? "" : ". The folder shared with the person is \\\\tsclient\\Veloxity")
        return next
    }
    /// The whole desktop. Coming from single windows this takes another connection.
    func show() async throws -> any ComputerScreen { if let desk, !apps, !desk.news.ended { return desk }; return try await join(nil) }
    /// Each window by itself. RDP decides that when it connects, and the computer has to allow it.
    func apart() async throws -> SeamScreen {
        let seam = SeamDesk(), base = try await join(seam)
        let screen = SeamScreen(base,tell:{ seam.tell($0) },size:{ width,height in _ = base.resize(width:width,height:height) },leave:{ base.news.hush(); base.close() })
        seam.screen = screen
        screen.heard(["t":"size","w":.number(base.size.width),"h":.number(base.size.height)])
        for _ in 0..<200 where !seam.ready && !base.news.ended { try await Task.sleep(for:.milliseconds(100)) }
        guard seam.ready, !base.news.ended else { screen.close(); throw AgentProblem("This Windows does not show single apps. RemoteApp has to be allowed there.") }
        return screen
    }
    func run(_ program:String) throws { guard apps, let desk else { throw AgentProblem("Single apps are only opened while each app has its own window.") }; desk.run(program) }
    func close() async { desk?.close(); desk = nil }
    func latency() async -> Double? { await ComputerPing.time(computer.gateway.isEmpty ? computer.host : computer.gateway,computer.gateway.isEmpty ? computer.port : computer.gatewayPort) }
}

/// The one folder that computers and the person can both see, when the person turned that on.
enum ComputerShare {
    static var folder:URL {
        let folder = URL.documentsDirectory.appending(path:"Computer",directoryHint:.isDirectory)
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        return folder
    }
    /// A place in there that is not taken, whatever name a computer gave.
    static func place(_ name:String) -> URL {
        let clean = name.replacingOccurrences(of:"/",with:"-").trimmingCharacters(in:CharacterSet(charactersIn:". ").union(.controlCharacters)), whole = clean.isEmpty ? "file" : String(clean.suffix(120))
        let ending = (whole as NSString).pathExtension, stem = (whole as NSString).deletingPathExtension
        var url = folder.appending(path:whole), n = 2
        while FileManager.default.fileExists(atPath:url.path) { url = folder.appending(path:stem + " \(n)" + (ending.isEmpty ? "" : "." + ending)); n += 1 }
        return url
    }
}

/// How long a connection takes to open.
enum ComputerPing {
    static func time(_ host:String,_ port:Int) async -> Double? {
        await withCheckedContinuation { next in
            DispatchQueue.global(qos:.utility).async {
                var hints = addrinfo(), list:UnsafeMutablePointer<addrinfo>?
                hints.ai_socktype = SOCK_STREAM
                guard getaddrinfo(host,String(port),&hints,&list) == 0, let first = list else { next.resume(returning:nil); return }
                defer { freeaddrinfo(list) }
                let fd = socket(first.pointee.ai_family,SOCK_STREAM,0)
                guard fd >= 0 else { next.resume(returning:nil); return }
                defer { Darwin.close(fd) }
                _ = fcntl(fd,F_SETFL,O_NONBLOCK)
                let start = ContinuousClock.now
                var state = connect(fd,first.pointee.ai_addr,first.pointee.ai_addrlen)
                if state != 0, errno == EINPROGRESS {
                    var wait = pollfd(fd:fd,events:Int16(POLLOUT),revents:0), fault:Int32 = 0, size = socklen_t(4)
                    state = poll(&wait,1,4000) == 1 && getsockopt(fd,SOL_SOCKET,SO_ERROR,&fault,&size) == 0 && fault == 0 ? 0 : -1
                }
                next.resume(returning:state == 0 ? (.now - start) / .milliseconds(1) : nil)
            }
        }
    }
}
