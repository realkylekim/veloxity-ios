import CoreGraphics
import Foundation

/// Buttons of a mouse, as many as every protocol has.
struct ScreenButtons:OptionSet,Sendable { let rawValue:UInt8; static let left = Self(rawValue:1), middle = Self(rawValue:2), right = Self(rawValue:4) }

struct ScreenPointer:@unchecked Sendable { let image:CGImage?; let spot:CGPoint }

/// The picture of a computer, and the hands on it. Positions are in its own pixels.
protocol ComputerScreen:AnyObject,Sendable {
    var news:ScreenNews { get }
    /// The pixels are only there during the call.
    func look<T>(_ body:(UnsafeRawPointer,_ width:Int,_ height:Int,_ stride:Int)->T) -> T?
    func point(_ at:CGPoint,_ buttons:ScreenButtons)
    /// Steps of a wheel, down and to the right when positive.
    func wheel(_ at:CGPoint,across:Int,down:Int)
    func key(_ key:ScreenKey,down:Bool)
    /// One character as if a keyboard had it.
    func letter(_ letter:Character)
    func copy(_ text:String)
    /// False when the other side cannot change its size.
    func resize(width:Int,height:Int) -> Bool
    /// The least milliseconds between two pictures. 0 rests until it is raised.
    func pace(_ milliseconds:Int)
}
extension ComputerScreen {
    var size:CGSize { news.size }
    /// A copy of a part, or of everything.
    func shot(_ part:CGRect? = nil) -> CGImage? {
        look { pixels,width,height,stride -> CGImage? in
            let whole = CGRect(x:0,y:0,width:width,height:height), area = (part ?? whole).integral.intersection(whole)
            guard !area.isEmpty else { return nil }
            let row = Int(area.width) * 4
            var data = Data(count:row * Int(area.height))
            data.withUnsafeMutableBytes { target in
                for y in 0..<Int(area.height) { memcpy(target.baseAddress! + y * row,pixels + (Int(area.minY) + y) * stride + Int(area.minX) * 4,row) }
            }
            return ScreenShot.image(data,Int(area.width),Int(area.height))
        } ?? nil
    }
}
enum ScreenShot {
    static func image(_ data:Data,_ width:Int,_ height:Int,alpha:Bool = false) -> CGImage? {
        guard let source = CGDataProvider(data:data as CFData) else { return nil }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | (alpha ? CGImageAlphaInfo.first : .noneSkipFirst).rawValue
        return CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width * 4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:info),provider:source,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
    }
}

/// What happens on a screen. One view may listen; everybody else asks what changed since they last looked.
final class ScreenNews:@unchecked Sendable {
    enum Event:Sendable { case drew(CGRect), sized, pointer, copied(String), ended(ComputerFault,String) }
    private let line = NSLock()
    private var ears:[UUID:@Sendable (Event)->Void] = [:]
    private var now = CGSize.zero, shape:ScreenPointer?, changed = ContinuousClock.now, count = 0, over = false
    /// Everything redrawn since the eyes last looked.
    private var stale = CGRect.null

    var size:CGSize { line.withLock { now } }
    var pointer:ScreenPointer? { line.withLock { shape } }
    var ended:Bool { line.withLock { over } }
    /// How long nothing has moved, and how often something has.
    var still:Duration { line.withLock { .now - changed } }
    var drawings:Int { line.withLock { count } }

    func hear(_ id:UUID,_ ear:(@Sendable (Event)->Void)?) { line.withLock { ears[id] = ear } }
    func tell(_ event:Event) {
        let all = line.withLock { () -> [@Sendable (Event)->Void] in
            switch event {
            case .drew(let area): stale = stale.union(area); changed = .now; count += 1
            case .ended: over = true
            default: break
            }
            return Array(ears.values)
        }
        for ear in all { ear(event) }
    }
    func resized(_ size:CGSize) { line.withLock { now = size; stale = CGRect(origin:.zero,size:size) }; tell(.sized) }
    func point(_ shape:ScreenPointer?) { line.withLock { self.shape = shape }; tell(.pointer) }
    /// Hands over what was redrawn, and starts anew.
    func takeStale() -> CGRect { line.withLock { defer { stale = .null }; return stale } }
    /// Nobody hears anything any more. For a connection that is replaced on purpose.
    func hush() { line.withLock { ears = [:] } }
    func putBack(_ area:CGRect) { line.withLock { stale = stale.union(area) } }
    /// Waits for the picture to rest, at most this long.
    func settle(quiet:Duration = .milliseconds(350),most:Duration = .seconds(4)) async {
        let end = ContinuousClock.now + most
        // Sleeps for exactly as long as it still has to be quiet, instead of looking again and again.
        while !Task.isCancelled, .now < end { let left = min(quiet - still,end - .now); guard left > .zero else { return }; try? await Task.sleep(for:max(left,.milliseconds(5))) }
    }
}
/// A server that is not who it was, or not known yet. Only the person can settle that.
struct ComputerDoubt:Error,Equatable,Sendable { var owner:UUID, place:String, name:String, print:String, changed:Bool }

/// A connection that calls back from its own thread: opens once, ends once.
final class ScreenDoor:@unchecked Sendable {
    let news = ScreenNews()
    /// Where single windows go, when that is what was asked for.
    var seam:SeamDesk?
    private let line = NSLock()
    private var next:CheckedContinuation<Void,Error>?, settled = false
    let trusts:@Sendable (_ place:String,_ name:String,_ print:String)->Bool
    /// 0 anyone could read along, 1 only the password is safe, 2 encrypted.
    var guarded = 2
    init(_ trusts:@escaping @Sendable (String,String,String)->Bool) { self.trusts = trusts }
    func wait(_ begin:()->Bool) async throws {
        try await withCheckedThrowingContinuation { next in
            line.withLock { self.next = next }
            if !begin() { settle(.failure(ComputerFault.other)) }
        }
    }
    func settle(_ result:Result<Void,Error>) { let call = line.withLock { defer { next = nil; settled = true }; return next }; call?.resume(with:result) }
    func end(_ fault:ComputerFault,_ why:String) {
        let early = line.withLock { !settled }
        if early { settle(.failure(fault == .other && !why.isEmpty ? AgentProblem(why) : fault)) }
        news.tell(.ended(fault,why))
    }
    static func pointer(_ pixels:UnsafePointer<UInt8>?,_ width:Int32,_ height:Int32,_ x:Int32,_ y:Int32) -> ScreenPointer {
        guard let pixels, width > 0, height > 0 else { return .init(image:nil,spot:.zero) }
        return .init(image:ScreenShot.image(Data(bytes:pixels,count:Int(width) * Int(height) * 4),Int(width),Int(height),alpha:true),spot:CGPoint(x:Int(x),y:Int(y)))
    }
    /// Runs a call with the picture that a core lends for a moment.
    final class Loan<T> { let body:(UnsafeRawPointer,Int,Int,Int)->T; var result:T?; init(_ body:@escaping (UnsafeRawPointer,Int,Int,Int)->T) { self.body = body } }
}

/// A screen over VNC.
final class ViewScreen:ComputerScreen,@unchecked Sendable {
    let door:ScreenDoor
    var news:ScreenNews { door.news }
    private var view:OpaquePointer?
    private let line = NSLock()
    private var held:UInt8 = 0
    private static let desk = DispatchQueue(label:"computer.view",attributes:.concurrent)

    init(trusts:@escaping @Sendable (String,String,String)->Bool) { door = ScreenDoor(trusts) }
    deinit { if let view { Self.desk.async { [view,door] in VXViewClose(view); VXViewFree(view); withExtendedLifetime(door) {} } } }

    func open(host:String,port:Int,socket:Int32 = -1,user:String,password:String) async throws {
        let context = Unmanaged.passUnretained(door).toOpaque()
        try await door.wait {
            let calls = VXViewCalls(context:context,ready:{ context,width,height,_,guarded in
                let door = Unmanaged<ScreenDoor>.fromOpaque(context!).takeUnretainedValue()
                door.guarded = Int(guarded); door.news.resized(CGSize(width:Int(width),height:Int(height))); door.settle(.success(()))
            },drew:{ Unmanaged<ScreenDoor>.fromOpaque($0!).takeUnretainedValue().news.tell(.drew(CGRect(x:Int($1),y:Int($2),width:Int($3),height:Int($4)))) },
            sized:{ Unmanaged<ScreenDoor>.fromOpaque($0!).takeUnretainedValue().news.resized(CGSize(width:Int($1),height:Int($2))) },
            pointer:{ Unmanaged<ScreenDoor>.fromOpaque($0!).takeUnretainedValue().news.point(ScreenDoor.pointer($1,$2,$3,$4,$5)) },
            copied:{ Unmanaged<ScreenDoor>.fromOpaque($0!).takeUnretainedValue().news.tell(.copied(String(cString:$1!))) },
            trusts:{ context,name,issuer,print in Unmanaged<ScreenDoor>.fromOpaque(context!).takeUnretainedValue().trusts("vnc",name.map { String(cString:$0) } ?? "",print.map { String(cString:$0) } ?? "") ? 1 : 0 },
            ended:{ context,why in let why = why.map { String(cString:$0) } ?? ""; Unmanaged<ScreenDoor>.fromOpaque(context!).takeUnretainedValue().end(why.isEmpty ? .stopped : ComputerFault.read(why),why) })
            view = VXViewOpen(host,Int32(port),socket,user,password,calls)
            return view != nil
        }
    }
    func close() { line.withLock { if let view { VXViewClose(view) } } }
    func look<T>(_ body:(UnsafeRawPointer,Int,Int,Int)->T) -> T? {
        guard let view else { return nil }
        return withoutActuallyEscaping(body) { body in
            let loan = ScreenDoor.Loan<T>(body)
            let call = Lender { loan.result = loan.body($0,$1,$2,$3) }
            VXViewLook(view,Unmanaged.passUnretained(call).toOpaque()) { Unmanaged<Lender>.fromOpaque($0!).takeUnretainedValue().body(UnsafeRawPointer($1!),Int($2),Int($3),Int($4)) }
            return loan.result
        }
    }
    private static func place(_ at:CGPoint) -> (UInt16,UInt16) { (UInt16(clamping:Int(at.x)),UInt16(clamping:Int(at.y))) }
    func point(_ at:CGPoint,_ buttons:ScreenButtons) { guard let view else { return }; let (x,y) = Self.place(at); held = buttons.rawValue; VXViewPoint(view,buttons.rawValue,x,y) }
    func wheel(_ at:CGPoint,across:Int,down:Int) {
        guard let view else { return }
        let (x,y) = Self.place(at)
        for (count,less,more) in [(down,UInt8(8),UInt8(16)),(across,UInt8(32),UInt8(64))] where count != 0 {
            for _ in 0..<min(abs(count),40) { VXViewPoint(view,held | (count < 0 ? less : more),x,y); VXViewPoint(view,held,x,y) }
        }
    }
    func key(_ key:ScreenKey,down:Bool) { if let view { VXViewKey(view,key.symbol,down ? 1 : 0) } }
    func letter(_ letter:Character) {
        guard let view else { return }
        if let key = ScreenKey.control(letter) { self.key(key,down:true); self.key(key,down:false); return }
        // Some servers only believe a capital when shift is held with it.
        let shifts = ScreenKey.shifted(letter)
        if shifts { key(.shift,down:true) }
        for scalar in letter.unicodeScalars { let symbol = ScreenKey.symbol(scalar); VXViewKey(view,symbol,1); VXViewKey(view,symbol,0) }
        if shifts { key(.shift,down:false) }
    }
    func copy(_ text:String) { if let view { VXViewCopy(view,text) } }
    func resize(width:Int,height:Int) -> Bool { view.map { VXViewSize($0,Int32(width),Int32(height)) != 0 } ?? false }
    func pace(_ milliseconds:Int) { if let view { VXViewPace(view,Int32(milliseconds)) } }
}
/// Hides the type of the result from C.
private final class Lender { let body:(UnsafeRawPointer,Int,Int,Int)->Void; init(_ body:@escaping (UnsafeRawPointer,Int,Int,Int)->Void) { self.body = body } }

/// A Windows screen over RDP.
final class DeskScreen:ComputerScreen,@unchecked Sendable {
    let door:ScreenDoor
    var news:ScreenNews { door.news }
    private var desk:OpaquePointer?
    private var held = ScreenButtons()
    private static let queue = DispatchQueue(label:"computer.desk",attributes:.concurrent)

    /// With `seam` it shows windows by themselves instead of a desktop. That is settled when the connection opens.
    init(seam:SeamDesk? = nil,trusts:@escaping @Sendable (String,String,String)->Bool) { door = ScreenDoor(trusts); door.seam = seam }
    deinit { if let desk { Self.queue.async { [desk,door] in VXDeskClose(desk); VXDeskFree(desk); withExtendedLifetime(door) {} } } }

    func open(_ computer:Computer,_ secret:ComputerSecret,size:CGSize,folder:URL?) async throws {
        let context = Unmanaged.passUnretained(door).toOpaque()
        try await door.wait {
            let calls = VXDeskCalls(context:context,ready:{ let door = Unmanaged<ScreenDoor>.fromOpaque($0!).takeUnretainedValue(); door.news.resized(CGSize(width:Int($1),height:Int($2))); door.settle(.success(())) },
            drew:{ Unmanaged<ScreenDoor>.fromOpaque($0!).takeUnretainedValue().news.tell(.drew(CGRect(x:Int($1),y:Int($2),width:Int($3),height:Int($4)))) },
            sized:{ Unmanaged<ScreenDoor>.fromOpaque($0!).takeUnretainedValue().news.resized(CGSize(width:Int($1),height:Int($2))); DeskScreen.seam($0)?.screen?.heard(["t":"size","w":.number(Double($1)),"h":.number(Double($2))]) },
            pointer:{ Unmanaged<ScreenDoor>.fromOpaque($0!).takeUnretainedValue().news.point(ScreenDoor.pointer($1,$2,$3,$4,$5)) },
            copied:{ Unmanaged<ScreenDoor>.fromOpaque($0!).takeUnretainedValue().news.tell(.copied(String(cString:$1!))) },
            trusts:{ context,host,_,name,_,print,gateway in Unmanaged<ScreenDoor>.fromOpaque(context!).takeUnretainedValue().trusts(gateway != 0 ? "gateway" : "rdp",name.map { String(cString:$0) } ?? "",print.map { String(cString:$0) } ?? "") ? 1 : 0 },
            reconnecting:{ _,_ in },
            apps:{ DeskScreen.seam($0)?.agree() },
            window:{ if let one = $1 { DeskScreen.seam($0)?.window(one.pointee) } },
            windowGone:{ DeskScreen.seam($0)?.gone($1) },
            windowFront:{ DeskScreen.seam($0)?.front($1) },
            windowDrew:{ if let pixels = $6 { DeskScreen.seam($0)?.drew($1,Int($2),Int($3),Int($4),Int($5),UnsafeRawPointer(pixels),Int($7)) } },
            windowProgram:{ if let name = $2 { DeskScreen.seam($0)?.program($1,String(cString:name)) } },
            windowIcon:{ if let pixels = $2, let image = ScreenShot.image(Data(bytes:pixels,count:Int($3) * Int($4) * 4),Int($3),Int($4),alpha:true) { DeskScreen.seam($0)?.icon($1,image) } },
            refused:{ DeskScreen.seam($0)?.refused($1.map { String(cString:$0) } ?? "",Int($2)) },
            ended:{ context,code,name,text in
                let name = name.map { String(cString:$0) } ?? "", text = text.map { String(cString:$0) } ?? ""
                Unmanaged<ScreenDoor>.fromOpaque(context!).takeUnretainedValue().end(code == 0 ? .stopped : DeskScreen.fault(name),text)
            })
            let settings = FileManager.default.temporaryDirectory.appending(path:"rdp"), pair = computer.user.split(separator:"\\",maxSplits:1).map(String.init)
            try? FileManager.default.createDirectory(at:settings,withIntermediateDirectories:true)
            let user = pair.count == 2 ? pair[1] : computer.user, domain = pair.count == 2 ? pair[0] : computer.domain
            // Texts only have to live until the call returns.
            var kept = [UnsafeMutablePointer<CChar>]()
            defer { for text in kept { memset(text,0,strlen(text)); free(text) } }
            func hold(_ text:String?) -> UnsafePointer<CChar>? { guard let text, !text.isEmpty, let copy = strdup(text) else { return nil }; kept.append(copy); return UnsafePointer(copy) }
            let gate = !computer.gateway.isEmpty
            var options = VXDeskOptions(host:hold(computer.host),user:hold(user),domain:hold(domain),password:hold(secret.password),port:Int32(computer.port),width:Int32(size.width),height:Int32(size.height),scale:100,
                                        gateway:hold(computer.gateway),gatewayUser:gate ? hold(computer.gatewayUser.isEmpty ? user : computer.gatewayUser) : nil,gatewayDomain:gate ? hold(domain) : nil,gatewayPassword:gate ? hold(secret.gateway.isEmpty ? secret.password : secret.gateway) : nil,
                                        gatewayPort:Int32(computer.gatewayPort),sound:computer.sound ? 1 : 0,folder:hold(folder?.path),folderName:folder == nil ? nil : hold("Veloxity"),settings:hold(settings.path),apps:door.seam == nil ? 0 : 1)
            desk = VXDeskOpen(&options,calls)
            return desk != nil
        }
    }
    private static func seam(_ context:UnsafeMutableRawPointer?) -> SeamDesk? { Unmanaged<ScreenDoor>.fromOpaque(context!).takeUnretainedValue().seam }
    func run(_ program:String) { if let desk { VXDeskRun(desk,program) } }
    func front(_ id:UInt32) { if let desk { VXDeskFront(desk,id) } }
    func command(_ id:UInt32,_ command:UInt16) { if let desk { VXDeskCommand(desk,id,command) } }
    func place(_ id:UInt32,_ frame:CGRect) { if let desk { VXDeskPlace(desk,id,Int32(frame.minX),Int32(frame.minY),Int32(frame.width),Int32(frame.height)) } }
    func again(_ id:UInt32) { if let desk { VXDeskAgain(desk,id) } }
    func rest(_ on:Bool) { if let desk { VXDeskRest(desk,on ? 1 : 0) } }
    static func fault(_ name:String) -> ComputerFault {
        if name.contains("LOGON") || name.contains("AUTH") || name.contains("PASSWORD") || name.contains("ACCOUNT") || name.contains("ACCESS_DENIED") || name.contains("CREDENTIALS") { return .auth }
        if name.contains("TLS") || name.contains("SECURITY_NEGO") { return .tls }
        if name.contains("DNS") || name.contains("CONNECT_FAILED") || name.contains("TRANSPORT") || name.contains("UNDEFINED") { return .reach }
        if name.contains("CANCELLED") { return .trust }
        return .lost
    }
    func close() { if let desk { VXDeskClose(desk) } }
    func look<T>(_ body:(UnsafeRawPointer,Int,Int,Int)->T) -> T? {
        guard let desk else { return nil }
        return withoutActuallyEscaping(body) { body in
            let loan = ScreenDoor.Loan<T>(body)
            let call = Lender { loan.result = loan.body($0,$1,$2,$3) }
            VXDeskLook(desk,Unmanaged.passUnretained(call).toOpaque()) { Unmanaged<Lender>.fromOpaque($0!).takeUnretainedValue().body(UnsafeRawPointer($1!),Int($2),Int($3),Int($4)) }
            return loan.result
        }
    }
    // [MS-RDPBCGR] 2.2.8.1.1.3.1.1.3
    func point(_ at:CGPoint,_ buttons:ScreenButtons) {
        guard let desk else { return }
        let x = UInt16(clamping:Int(at.x)), y = UInt16(clamping:Int(at.y))
        VXDeskPoint(desk,0x0800,x,y)
        for (button,flag) in [(ScreenButtons.left,UInt16(0x1000)),(.right,0x2000),(.middle,0x4000)] where held.contains(button) != buttons.contains(button) {
            VXDeskPoint(desk,flag | (buttons.contains(button) ? 0x8000 : 0),x,y)
        }
        held = buttons
    }
    func wheel(_ at:CGPoint,across:Int,down:Int) {
        guard let desk else { return }
        let x = UInt16(clamping:Int(at.x)), y = UInt16(clamping:Int(at.y))
        // Up is positive there. Below zero it is written as nine bits.
        for _ in 0..<min(abs(down),40) { VXDeskPoint(desk,0x0200 | (down < 0 ? 0x0078 : 0x0100 | 0x0088),x,y) }
        for _ in 0..<min(abs(across),40) { VXDeskPoint(desk,0x0400 | (across > 0 ? 0x0078 : 0x0100 | 0x0088),x,y) }
    }
    func key(_ key:ScreenKey,down:Bool) { if let desk, key.code != 0 { VXDeskKey(desk,key.code,down ? 1 : 0) } }
    func letter(_ letter:Character) {
        guard let desk else { return }
        if let key = ScreenKey.control(letter) { self.key(key,down:true); self.key(key,down:false); return }
        for unit in String(letter).utf16 { VXDeskLetter(desk,unit,1); VXDeskLetter(desk,unit,0) }
    }
    func copy(_ text:String) { if let desk { VXDeskCopy(desk,text) } }
    func resize(width:Int,height:Int) -> Bool { guard let desk else { return false }; VXDeskSize(desk,Int32(width),Int32(height),100); return true }
    /// The server sends on its own there; a screen nobody looks at is told to rest by the session.
    func pace(_ milliseconds:Int) {}
}
