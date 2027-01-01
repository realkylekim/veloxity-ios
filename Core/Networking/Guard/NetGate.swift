import Foundation
import Network
import Security

/// The only way out for the built-in browser. WebKit hands every connection to this gate on the device itself. The gate looks up
/// the address, refuses the networks on the wall, and lets nothing pass that is not encrypted.
/// When the gate is not there, pages do not load. They never go round it.
final class NetGate:@unchecked Sendable {
    static let shared = NetGate()
    let queue = DispatchQueue(label:"net.gate",qos:.userInitiated)
    private let word = Data((0..<24).map { _ in UInt8.random(in:.min ... .max) }).base64EncodedString()
    private let lock = NSLock()
    private var door:NWListener?
    private var place:UInt16 = 0
    private var tor:UInt16?
    private var known:[String:(list:[String],until:Date)] = [:]
    private var waiting:[CheckedContinuation<Bool,Never>] = []

    /// Returns when connections can pass. iOS closes the door while the app sleeps, so this is asked before every use.
    @discardableResult func open() async -> Bool {
        await withCheckedContinuation { next in
            queue.async { [self] in
                if door?.state == .ready { next.resume(returning:true); return }
                waiting.append(next)
                if let door, case .cancelled = door.state {} else if let door, case .failed = door.state { door.cancel() } else if door != nil { return }
                listen()
            }
        }
    }
    private func listen() {
        let set = NWParameters.tcp
        set.allowLocalEndpointReuse = true
        // The same place as before, so pages that are open keep their way out.
        set.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:lock.withLock { NWEndpoint.Port(rawValue:self.place) } ?? .any)
        guard let door = try? NWListener(using:set) else { answer(false); return }
        self.door = door
        door.newConnectionHandler = { [weak self] line in self.map { GateLine(line,gate:$0,queue:$0.queue).start() } }
        door.stateUpdateHandler = { [weak self, weak door] state in
            guard let self, let door, door === self.door else { return }
            switch state {
            case .ready: lock.withLock { self.place = door.port?.rawValue ?? 0 }; answer(true)
            case .failed: door.cancel(); self.door = nil; lock.withLock { self.place = 0 }; answer(false)
            case .cancelled: self.door = nil
            default: break
            }
        }
        door.start(queue:queue)
    }
    private func answer(_ open:Bool) { let all = waiting; waiting = []; all.forEach { $0.resume(returning:open) } }
    /// Called when the app wakes. A door that iOS closed says nothing, so it is made anew.
    func wake() { queue.async { [self] in guard door != nil else { return }; door?.cancel(); door = nil; listen() } }

    /// Where Tor listens, or nil while it is not connected.
    func tor(at port:UInt16?) { lock.withLock { tor = port } }
    var torPort:UInt16? { lock.withLock { tor } }

    /// A name of its own keeps the traffic of one answer apart from another, also inside Tor.
    func proxies(for name:String,tor:Bool) -> [ProxyConfiguration] {
        let port = lock.withLock { place }
        // Port 9 answers nothing.
        var proxy = ProxyConfiguration(socksv5Proxy:.hostPort(host:"127.0.0.1",port:NWEndpoint.Port(rawValue:port == 0 ? 9 : port)!))
        proxy.applyCredential(username:(tor ? "t." : "d.") + name,password:word)
        proxy.allowFailover = false
        return [proxy]
    }
    /// Pictures and facts from the open web take the same way as pages.
    func session() async throws -> URLSession {
        guard await open() else { throw URLError(.cannotConnectToHost) }
        return lock.withLock {
            if let plain, plain.port == place { return plain.line }
            let set = URLSessionConfiguration.ephemeral
            set.httpShouldSetCookies = false
            set.timeoutIntervalForRequest = 20
            set.httpAdditionalHeaders = ["User-Agent":"Veloxity/1.0 (iOS)"]
            var proxy = ProxyConfiguration(socksv5Proxy:.hostPort(host:"127.0.0.1",port:NWEndpoint.Port(rawValue:place)!))
            proxy.applyCredential(username:"d.pictures",password:word)
            proxy.allowFailover = false
            set.proxyConfigurations = [proxy]
            let line = URLSession.guarded(set)
            plain = (place,line)
            return line
        }
    }
    private var plain:(port:UInt16,line:URLSession)?
    func accepts(_ word:String) -> Bool { word == self.word }

    enum Fault:Error { case refused, unknown, down }
    /// Every address behind a name. One on the wall refuses the name.
    func addresses(_ host:String,tor name:String?) async throws -> [String] {
        let key = (name ?? "") + "|" + host
        if let old = lock.withLock({ known[key] }), old.until > .now { return old.list }
        let list:[String]
        if Wall.Address(host) != nil { list = [host] }
        else if let name { list = [try await TorSocks.ask(.find,host,0,name:name,port:torPort)] }
        else { list = await Self.look(host) }
        guard !list.isEmpty else { throw Fault.unknown }
        guard !list.contains(where:{ Wall.shared.refuses($0) }) else { throw Fault.refused }
        lock.withLock { if known.count > 500 { known = known.filter { $0.value.until > .now } }; known[key] = (list,.now + 60) }
        return list
    }
    private static func look(_ host:String) async -> [String] {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos:.userInitiated).async {
                var hint = addrinfo(), found:UnsafeMutablePointer<addrinfo>?, list:[String] = []
                hint.ai_socktype = SOCK_STREAM
                guard getaddrinfo(host,nil,&hint,&found) == 0 else { done.resume(returning:[]); return }
                defer { freeaddrinfo(found) }
                var at = found
                while let one = at {
                    var text = [CChar](repeating:0,count:Int(NI_MAXHOST))
                    if getnameinfo(one.pointee.ai_addr,one.pointee.ai_addrlen,&text,socklen_t(text.count),nil,0,NI_NUMERICHOST) == 0 { let address = String(cString:text); if !list.contains(address) { list.append(address) } }
                    at = one.pointee.ai_next
                }
                done.resume(returning:list)
            }
        }
    }
    /// The first address that answers wins. The next one starts a moment later when the one before is slow.
    static func reach(_ list:[String],_ port:UInt16,queue:DispatchQueue) async throws -> NWConnection {
        try await withThrowingTaskGroup(of:NWConnection?.self) { group in
            let list = Array(list.prefix(6))
            for (turn,address) in list.enumerated() {
                group.addTask {
                    if turn > 0 { try await Task.sleep(for:.milliseconds(300 * turn)) }
                    let set = NWParameters.tcp
                    (set.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options)?.connectionTimeout = 12
                    set.preferNoProxies = true
                    let line = NWConnection(host:NWEndpoint.Host(address),port:NWEndpoint.Port(rawValue:port)!,using:set)
                    return await line.ready(on:queue) ? line : nil
                }
            }
            var won:NWConnection?
            while let next = await group.nextResult() {
                guard case .success(let line?) = next else { continue }
                if won == nil { won = line; group.cancelAll() } else { line.cancel() }
            }
            guard let won else { throw Fault.down }
            return won
        }
    }
}

extension NWConnection {
    /// True when connected. A connection that is given up on is closed.
    func ready(on queue:DispatchQueue) async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (next:CheckedContinuation<Bool,Never>) in
                nonisolated(unsafe) var open:CheckedContinuation<Bool,Never>? = next
                stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready: open?.resume(returning:true); open = nil
                    case .failed, .cancelled: open?.resume(returning:false); open = nil
                    // No way to this address now. Waiting for the network to change helps nobody here.
                    case .waiting: self?.cancel()
                    default: break
                    }
                }
                start(queue:queue)
            }
        } onCancel: { cancel() }
    }
    func take(_ least:Int,_ most:Int) async throws -> Data {
        try await withCheckedThrowingContinuation { next in
            receive(minimumIncompleteLength:least,maximumLength:most) { data,_,_,fault in
                if let data, data.count >= least { next.resume(returning:data) } else { next.resume(throwing:fault ?? NWError.posix(.ECONNRESET)) }
            }
        }
    }
    func give(_ data:Data) async throws {
        try await withCheckedThrowingContinuation { (next:CheckedContinuation<Void,Error>) in
            send(content:data,completion:.contentProcessed { if let fault = $0 { next.resume(throwing:fault) } else { next.resume() } })
        }
    }
}

/// One connection of a page.
private final class GateLine:@unchecked Sendable {
    private let line:NWConnection, gate:NetGate, queue:DispatchQueue
    init(_ line:NWConnection,gate:NetGate,queue:DispatchQueue) { self.line = line; self.gate = gate; self.queue = queue }
    func start() {
        Task {
            guard await line.ready(on:queue) else { return }
            do { try await serve() } catch { line.cancel() }
        }
    }
    private func serve() async throws {
        // The greeting: a name and the word of this run are required, so no other app can use the gate.
        let hello = try await line.take(2,2)
        guard hello[0] == 5, hello[1] > 0 else { throw NetGate.Fault.refused }
        guard try await line.take(Int(hello[1]),Int(hello[1])).contains(2) else { try await line.give(Data([5,0xff])); throw NetGate.Fault.refused }
        try await line.give(Data([5,2]))
        let size = Int(try await line.take(2,2)[1])
        let name = size == 0 ? "" : String(decoding:try await line.take(size,size),as:UTF8.self)
        let long = Int(try await line.take(1,1)[0])
        let word = long == 0 ? "" : String(decoding:try await line.take(long,long),as:UTF8.self)
        guard gate.accepts(word) else { try await line.give(Data([1,1])); throw NetGate.Fault.refused }
        try await line.give(Data([1,0]))
        let ask = try await line.take(4,4)
        let host:String
        switch ask[3] {
        case 1: host = try await line.take(4,4).map(String.init).joined(separator:".")
        case 4: let raw = try await line.take(16,16); host = stride(from:0,to:16,by:2).map { String(UInt16(raw[$0]) << 8 | UInt16(raw[$0 + 1]),radix:16) }.joined(separator:":")
        case 3: let count = Int(try await line.take(1,1)[0]); host = Wall.plain(String(decoding:try await line.take(max(1,count),max(1,count)),as:UTF8.self))
        default: throw NetGate.Fault.refused
        }
        let end = try await line.take(2,2)
        let port = UInt16(end[0]) << 8 | UInt16(end[1])
        guard ask[1] == 1, port > 0 else { try await reply(7); throw NetGate.Fault.refused }
        let far:NWConnection
        do { far = try await reach(host,port,name:String(name.dropFirst(2)),tor:name.hasPrefix("t.")) }
        catch NetGate.Fault.refused { Refusals.shared.note(host,.wall); try await reply(2); throw NetGate.Fault.refused }
        catch { try await reply(4); throw error }
        do {
            try await reply(0)
            let first = try await line.take(1,65536)
            // A handshake record of TLS. A hidden service is encrypted by Tor.
            guard first[0] == 0x16 || GuardedLine.isHere(host) else { Refusals.shared.note(host,.plain); throw NetGate.Fault.refused }
            try await far.give(first)
        } catch { far.cancel(); throw error }
        pump(line,far); pump(far,line)
    }
    private func reply(_ code:UInt8) async throws { try await line.give(Data([5,code,0,1,0,0,0,0,0,0])) }
    private func reach(_ host:String,_ port:UInt16,name:String,tor:Bool) async throws -> NWConnection {
        if Wall.shared.refuses(host) { throw NetGate.Fault.refused }
        if host.hasSuffix(".onion") {
            guard tor else { throw NetGate.Fault.down }
            return try await TorSocks.connect(host,port,name:name,at:gate.torPort)
        }
        let list = try await gate.addresses(host,tor:tor ? name : nil)
        return tor ? try await TorSocks.connect(list[0],port,name:name,at:gate.torPort) : try await NetGate.reach(list,port,queue:queue)
    }
    private func pump(_ from:NWConnection,_ to:NWConnection) {
        from.receive(minimumIncompleteLength:1,maximumLength:65536) { data,_,done,fault in
            if fault != nil { from.cancel(); to.cancel(); return }
            to.send(content:data,contentContext:done ? .finalMessage : .defaultMessage,isComplete:done,completion:.contentProcessed { bad in
                if bad != nil { from.cancel(); to.cancel() } else if !done { self.pump(from,to) } else { self.close(from,to) }
            })
        }
    }
    private var ends = 0
    /// Both directions run on the gate's queue. The second end closes what is left.
    private func close(_ a:NWConnection,_ b:NWConnection) { ends += 1; if ends == 2 { a.cancel(); b.cancel() } }
}

/// Speaks to Tor's own door.
enum TorSocks {
    enum Wish:UInt8 { case connect = 1, find = 0xF0 }
    static func connect(_ host:String,_ port:UInt16,name:String,at tor:UInt16?) async throws -> NWConnection { try await talk(.connect,host,port,name,tor).0 }
    static func ask(_ wish:Wish,_ host:String,_ port:UInt16,name:String,port tor:UInt16?) async throws -> String {
        let (line,address) = try await talk(wish,host,port,name,tor)
        line.cancel()
        return address
    }
    private static func talk(_ wish:Wish,_ host:String,_ port:UInt16,_ name:String,_ tor:UInt16?) async throws -> (NWConnection,String) {
        guard let tor, let door = NWEndpoint.Port(rawValue:tor) else { throw NetGate.Fault.down }
        let line = NWConnection(host:"127.0.0.1",port:door,using:.tcp)
        guard await line.ready(on:NetGate.shared.queue) else { throw NetGate.Fault.down }
        do {
            try await line.give(Data([5,1,2]))
            guard try await line.take(2,2) == Data([5,2]) else { throw NetGate.Fault.down }
            let user = Array(name.utf8.prefix(200))
            try await line.give(Data([1,UInt8(user.count)] + user + [1,0x78]))
            guard try await line.take(2,2)[1] == 0 else { throw NetGate.Fault.down }
            var words:[UInt8] = [5,wish.rawValue,0]
            switch Wall.Address(host) {
            case .four(let a): words += [1] + withUnsafeBytes(of:a.bigEndian) { Array($0) }
            case .six(let a): words += [4] + withUnsafeBytes(of:a.bigEndian) { Array($0) }
            case nil: let text = Array(host.utf8.prefix(255)); words += [3,UInt8(text.count)] + text
            }
            try await line.give(Data(words + [UInt8(port >> 8),UInt8(port & 255)]))
            let head = try await line.take(4,4)
            guard head[1] == 0 else { throw NetGate.Fault.unknown }
            var address = ""
            switch head[3] {
            case 1: address = try await line.take(4,4).map(String.init).joined(separator:".")
            case 4: let raw = try await line.take(16,16); address = stride(from:0,to:16,by:2).map { String(UInt16(raw[$0]) << 8 | UInt16(raw[$0 + 1]),radix:16) }.joined(separator:":")
            default: let count = Int(try await line.take(1,1)[0]); _ = try await line.take(max(1,count),max(1,count))
            }
            _ = try await line.take(2,2)
            return (line,address)
        } catch { line.cancel(); throw error }
    }
}
