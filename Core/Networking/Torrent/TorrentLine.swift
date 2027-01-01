import Foundation
import Network

struct TorrentPeer:Hashable,Sendable {
    let host:String, port:UInt16
    init(_ host:String,_ port:UInt16) { self.host = host; self.port = port }
    init?(_ text:String) {
        guard let at = text.lastIndex(of:":"), let port = UInt16(text[text.index(after:at)...]), port > 0 else { return nil }
        self.init(String(text[..<at]).trimmingCharacters(in:CharacterSet(charactersIn:"[]")),port)
    }
    /// Six bytes for an IPv4 address with its port, eighteen for IPv6.
    static func packed(_ data:Data,six:Bool = false) -> [TorrentPeer] {
        let all = Array(data), step = six ? 18 : 6
        return stride(from:0,to:all.count - all.count % step,by:step).compactMap { i in
            let port = UInt16(all[i + step - 2]) << 8 | UInt16(all[i + step - 1]); guard port > 0 else { return nil }
            if six { return IPv6Address(Data(all[i..<i + 16])).map { TorrentPeer("\($0)",port) } }
            return TorrentPeer(all[i..<i + 4].map(String.init).joined(separator:"."),port)
        }
    }
    /// Strangers may not send this device to itself, into the home network, or to a place the wall refuses.
    var open:Bool {
        if Wall.shared.refuses(host) { return false }
        if let a = IPv4Address(host) { let b = Array(a.rawValue); return !(a.isLoopback || a.isLinkLocal || a.isMulticast || b[0] == 0 || b[0] == 10 || b[0] >= 240 || b[0] == 172 && (16...31).contains(b[1]) || b[0] == 192 && b[1] == 168 || b[0] == 100 && (64...127).contains(b[1])) }
        if let a = IPv6Address(host) { let b = Array(a.rawValue); return a.asIPv4 == nil && b[0] & 0xe0 == 0x20 }
        return false
    }
}

/// One connection, read and written in order.
final class TorrentLine:Sendable {
    private let line:NWConnection
    init(_ peer:TorrentPeer,udp:Bool = false) {
        let options = NWParameters(tls:nil,tcp:NWProtocolTCP.Options()), datagrams = NWParameters.udp
        line = NWConnection(host:NWEndpoint.Host(peer.host),port:NWEndpoint.Port(rawValue:peer.port)!,using:udp ? datagrams : options)
    }
    func open(_ seconds:Double) async throws {
        let line = line
        try await Self.within(seconds,stop:{ line.cancel() }) {
            let once = Once()
            try await withCheckedThrowingContinuation { (go:CheckedContinuation<Void,Error>) in
                line.stateUpdateHandler = { state in
                    switch state {
                    case .ready: once.run { go.resume() }
                    case .failed(let error),.waiting(let error): once.run { go.resume(throwing:error) }; line.cancel()
                    case .cancelled: once.run { go.resume(throwing:CancellationError()) }
                    default: break
                    }
                }
                line.start(queue:.global(qos:.utility))
            }
        }
    }
    func close() { line.cancel() }
    func send(_ data:Data) async throws {
        try await withCheckedThrowingContinuation { (go:CheckedContinuation<Void,Error>) in line.send(content:data,completion:.contentProcessed { error in if let error { go.resume(throwing:error) } else { go.resume() } }) }
    }
    func read(_ count:Int,_ seconds:Double) async throws -> Data {
        guard count > 0 else { return Data() }
        let line = line
        return try await Self.within(seconds,stop:{ line.cancel() }) {
            try await withCheckedThrowingContinuation { go in line.receive(minimumIncompleteLength:count,maximumLength:count) { data,_,_,error in if let data, data.count == count { go.resume(returning:data) } else { go.resume(throwing:error ?? URLError(.networkConnectionLost)) } } }
        }
    }
    func datagram(_ seconds:Double) async throws -> Data {
        let line = line
        return try await Self.within(seconds,stop:{ line.cancel() }) { try await withCheckedThrowingContinuation { go in line.receiveMessage { data,_,_,error in if let data { go.resume(returning:data) } else { go.resume(throwing:error ?? URLError(.timedOut)) } } } }
    }
    private final class Once:@unchecked Sendable { private let lock = NSLock(); private var done = false; func run(_ work:()->Void) { let first = lock.withLock { () -> Bool in defer { done = true }; return !done }; if first { work() } } }
    /// Closing the connection is what ends a read that hangs.
    private static func within<T:Sendable>(_ seconds:Double,stop:@escaping @Sendable ()->Void,_ work:@escaping @Sendable () async throws -> T) async throws -> T {
        let clock = Task { try await Task.sleep(for:.seconds(seconds)); stop() }
        defer { clock.cancel() }
        return try await withTaskCancellationHandler(operation:work,onCancel:stop)
    }
}

/// Finding others that have it: trackers named in the link, and the shared directory that needs none.
enum TorrentFinder {
    private static func word<T:FixedWidthInteger>(_ value:T) -> Data { withUnsafeBytes(of:value.bigEndian) { Data($0) } }
    private static func number(_ data:Data,_ at:Int) -> UInt32 { data.dropFirst(at).prefix(4).reduce(0) { $0 << 8 | UInt32($1) } }

    static func tracker(_ text:String,_ hash:Data,_ me:Data,left:Int64) async throws -> [TorrentPeer] {
        guard let url = URL(string:text), let host = url.host(), !Wall.shared.refuses(host), IPv4Address(host) == nil && IPv6Address(host) == nil || TorrentPeer(host,1).open else { return [] }
        if url.scheme?.lowercased() == "udp" { return try await udp(TorrentPeer(host,UInt16(url.port ?? 80)),hash,me,left) }
        guard GuardedLine.allows(url), var parts = URLComponents(url:url,resolvingAgainstBaseURL:false) else { return [] }
        func raw(_ data:Data) -> String { data.map { String(format:"%%%02X",$0) }.joined() }
        let ask = "info_hash=\(raw(hash))&peer_id=\(raw(me))&port=6881&uploaded=0&downloaded=0&left=\(left)&compact=1&numwant=80&event=started"
        parts.percentEncodedQuery = (parts.percentEncodedQuery.map { $0 + "&" } ?? "") + ask
        guard let full = parts.url else { return [] }
        var request = URLRequest(url:full,timeoutInterval:12); request.httpShouldHandleCookies = false
        let (data,_) = try await URLSession.guarded.data(for:request)
        guard data.count < 1 << 20, let answer = Bencode.read(data)?.value else { return [] }
        let four = answer["peers"]?.data.map { TorrentPeer.packed($0) } ?? (answer["peers"]?.list ?? []).compactMap { one in guard let ip = one["ip"]?.text, let port = one["port"]?.int.flatMap(UInt16.init(exactly:)), port > 0 else { return nil }; return TorrentPeer(ip,port) }
        return four + (answer["peers6"]?.data.map { TorrentPeer.packed($0,six:true) } ?? [])
    }
    private static func udp(_ peer:TorrentPeer,_ hash:Data,_ me:Data,_ left:Int64) async throws -> [TorrentPeer] {
        let line = TorrentLine(peer,udp:true); defer { line.close() }
        try await line.open(5)
        let first = UInt32.random(in:0 ... .max)
        try await line.send(word(UInt64(0x41727101980)) + word(UInt32(0)) + word(first))
        let hello = try await line.datagram(6)
        guard hello.count >= 16, number(hello,0) == 0, number(hello,4) == first else { return [] }
        let second = UInt32.random(in:0 ... .max)
        var ask = Data(hello.dropFirst(8).prefix(8)); ask += word(UInt32(1)) + word(second) + hash + me; ask += word(Int64(0)) + word(left) + word(Int64(0)); ask += word(UInt32(2)) + word(UInt32(0)) + word(UInt32.random(in:0 ... .max)) + word(Int32(80)) + word(UInt16(6881))
        try await line.send(ask)
        let answer = try await line.datagram(8)
        guard answer.count >= 20, number(answer,0) == 1, number(answer,4) == second else { return [] }
        return TorrentPeer.packed(Data(answer.dropFirst(20)))
    }

    private static let doors = [TorrentPeer("router.bittorrent.com",6881),.init("dht.transmissionbt.com",6881),.init("router.utorrent.com",6881)]
    /// Asks ever closer places in the directory, a few at a time.
    static func directory(_ hash:Data,found:@escaping @Sendable ([TorrentPeer]) async -> Void) async {
        let me = Data((0..<20).map { _ in UInt8.random(in:0 ... 255) })
        struct Spot { let peer:TorrentPeer, far:Data }
        var asked = Set(doors), near = doors.map { Spot(peer:$0,far:Data(repeating:255,count:20)) }, total = 0
        while !near.isEmpty, total < 96, !Task.isCancelled {
            let turn = near.prefix(8); near.removeFirst(turn.count); total += turn.count
            await withTaskGroup(of:([TorrentPeer],[Spot]).self) { group in
                for spot in turn { group.addTask {
                    let line = TorrentLine(spot.peer,udp:true); defer { line.close() }
                    let ask = Bencode.dict([Data("t".utf8):.bytes(Data("vx".utf8)),Data("y".utf8):.bytes(Data("q".utf8)),Data("q".utf8):.bytes(Data("get_peers".utf8)),Data("a".utf8):.dict([Data("id".utf8):.bytes(me),Data("info_hash".utf8):.bytes(hash)])])
                    guard (try? await line.open(3)) != nil, (try? await line.send(ask.written)) != nil, let data = try? await line.datagram(3), let answer = Bencode.read(data)?.value["r"] else { return ([],[]) }
                    let peers = (answer["values"]?.list ?? []).compactMap(\.data).flatMap { TorrentPeer.packed($0,six:$0.count == 18) }
                    let all = Array(answer["nodes"]?.data ?? Data())
                    let spots = stride(from:0,to:all.count - all.count % 26,by:26).compactMap { i in TorrentPeer.packed(Data(all[i + 20..<i + 26])).first.map { Spot(peer:$0,far:Data(zip(all[i..<i + 20],hash).map { $0 ^ $1 })) } }
                    return (peers,spots)
                } }
                for await (peers,spots) in group {
                    if !peers.isEmpty { await found(peers) }
                    for spot in spots where spot.peer.open && asked.insert(spot.peer).inserted { near.append(spot) }
                }
            }
            near.sort { $0.far.lexicographicallyPrecedes($1.far) }; near = Array(near.prefix(64))
        }
    }
}
