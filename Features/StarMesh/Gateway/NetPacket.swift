import Foundation

/// An address on the internet, four bytes or sixteen.
struct NetHost:Hashable,Sendable,CustomStringConvertible {
    let bytes:[UInt8]
    init?<C:Collection>(_ bytes:C) where C.Element == UInt8 { guard bytes.count == 4 || bytes.count == 16 else { return nil }; self.bytes = Array(bytes) }
    init?(_ text:String) {
        var a = in_addr(), b = in6_addr()
        if inet_pton(AF_INET,text,&a) == 1 { bytes = withUnsafeBytes(of:&a) { Array($0) } } else if inet_pton(AF_INET6,text,&b) == 1 { bytes = withUnsafeBytes(of:&b) { Array($0) } } else { return nil }
    }
    var six:Bool { bytes.count == 16 }
    var description:String {
        var out = [CChar](repeating:0,count:64)
        _ = bytes.withUnsafeBytes { inet_ntop(six ? AF_INET6 : AF_INET,$0.baseAddress!,&out,64) }
        return String(cString:out)
    }
    func inside(_ net:NetHost,_ bits:Int) -> Bool {
        guard net.bytes.count == bytes.count, bits >= 0, bits <= bytes.count * 8 else { return false }
        for n in 0..<bytes.count { let left = bits - n * 8; if left <= 0 { break }; let mask:UInt8 = left >= 8 ? 255 : ~(255 >> UInt8(left)); if bytes[n] & mask != net.bytes[n] & mask { return false } }
        return true
    }
    private static let shut:[(NetHost,Int)] = [("0.0.0.0",8),("10.0.0.0",8),("100.64.0.0",10),("127.0.0.0",8),("169.254.0.0",16),("172.16.0.0",12),("192.0.0.0",24),("192.168.0.0",16),("198.18.0.0",15),("224.0.0.0",3),("::",96),("::1",128),("fc00::",7),("fe80::",10),("ff00::",8)].map { (NetHost($0)!,$1) }
    /// The home of whoever shares, and everything else that is not the internet.
    var inner:Bool {
        // An old address inside a new one is judged as the old one.
        if six, Array(bytes[0..<12]) == [0,0,0,0,0,0,0,0,0,0,255,255] || Array(bytes[0..<12]) == [0,0x64,0xff,0x9b,0,0,0,0,0,0,0,0] { return NetHost(bytes[12...])!.inner }
        return Self.shut.contains { inside($0.0,$0.1) }
    }
}

/// The parts of an IP packet that the gateway works with, and how to make one.
struct NetPacket {
    enum Kind { static let icmp:UInt8 = 1, tcp:UInt8 = 6, udp:UInt8 = 17, icmp6:UInt8 = 58 }
    enum Flag { static let fin:UInt8 = 1, syn:UInt8 = 2, rst:UInt8 = 4, push:UInt8 = 8, ack:UInt8 = 16 }
    let from:NetHost, to:NetHost, kind:UInt8, body:[UInt8]
    init(from:NetHost,to:NetHost,kind:UInt8,body:[UInt8]) { self.from = from; self.to = to; self.kind = kind; self.body = body }
    init?(_ data:Data) {
        let b = [UInt8](data)
        guard let first = b.first else { return nil }
        if first >> 4 == 4 {
            let head = Int(first & 15) * 4
            guard b.count >= 20, head >= 20, b.count >= head else { return nil }
            let size = Int(b[2]) << 8 | Int(b[3])
            // The system does not cut what it sends into the tunnel. Something cut is not from it.
            guard size >= head, size <= b.count, (UInt16(b[6]) << 8 | UInt16(b[7])) & 0x3fff == 0 else { return nil }
            from = NetHost(b[12..<16])!; to = NetHost(b[16..<20])!; kind = b[9]; body = Array(b[head..<size])
        } else if first >> 4 == 6 {
            guard b.count >= 40 else { return nil }
            let end = 40 + (Int(b[4]) << 8 | Int(b[5])); guard end <= b.count else { return nil }
            var next = b[6], at = 40
            // Options that may stand in front.
            while [0,43,60].contains(next) { guard at + 8 <= end else { return nil }; next = b[at]; at += (Int(b[at + 1]) + 1) * 8 }
            guard at <= end else { return nil }
            from = NetHost(b[8..<24])!; to = NetHost(b[24..<40])!; kind = next; body = Array(b[at..<end])
        } else { return nil }
    }
    static func sum(_ parts:[ArraySlice<UInt8>]) -> UInt16 {
        var all:UInt64 = 0
        for part in parts { var at = part.startIndex; while at + 1 < part.endIndex { all += UInt64(part[at]) << 8 | UInt64(part[at + 1]); at += 2 }; if at < part.endIndex { all += UInt64(part[at]) << 8 } }
        while all >> 16 != 0 { all = all & 0xffff + all >> 16 }
        return ~UInt16(all)
    }
    static func two(_ n:Int) -> [UInt8] { [UInt8(n >> 8 & 255),UInt8(n & 255)] }
    static func four(_ n:UInt32) -> [UInt8] { [UInt8(n >> 24),UInt8(n >> 16 & 255),UInt8(n >> 8 & 255),UInt8(n & 255)] }
    private var frame:[UInt8] { from.bytes + to.bytes + (from.six ? Self.four(UInt32(body.count)) + [0,0,0,kind] : [0,kind] + Self.two(body.count)) }
    /// Everything checked by its sum, as it was before it came here.
    var sound:Bool { kind == Kind.icmp ? Self.sum([body[...]]) == 0 : (kind == Kind.udp && body.count >= 8 && body[6] == 0 && body[7] == 0 && !from.six) || Self.sum([frame[...],body[...]]) == 0 }
    var bytes:Data {
        var body = body
        let place = switch kind { case Kind.tcp: 16; case Kind.udp: 6; default: 2 }
        body[place] = 0; body[place + 1] = 0
        let sum = kind == Kind.icmp ? Self.sum([body[...]]) : Self.sum([frame[...],body[...]])
        body.replaceSubrange(place..<place + 2,with:Self.two(Int(sum == 0 && kind == Kind.udp ? 0xffff : sum)))
        if from.six { return Data([0x60,0,0,0] + Self.two(body.count) + [kind,64] + from.bytes + to.bytes + body) }
        var head = [0x45,0] + Self.two(20 + body.count) + [0,0,0x40,0,64,kind,0,0] + from.bytes + to.bytes
        head.replaceSubrange(10..<12,with:Self.two(Int(Self.sum([head[...]]))))
        return Data(head + body)
    }
    var ports:(from:Int,to:Int)? { body.count >= 8 ? (Int(body[0]) << 8 | Int(body[1]),Int(body[2]) << 8 | Int(body[3])) : nil }

    struct Segment { let seq:UInt32, ack:UInt32, flags:UInt8, window:Int, options:ArraySlice<UInt8>, data:ArraySlice<UInt8> }
    var segment:Segment? {
        guard kind == Kind.tcp, body.count >= 20 else { return nil }
        let head = Int(body[12] >> 4) * 4; guard head >= 20, head <= body.count else { return nil }
        func n(_ at:Int) -> UInt32 { body[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) } }
        return Segment(seq:n(4),ack:n(8),flags:body[13],window:Int(body[14]) << 8 | Int(body[15]),options:body[20..<head],data:body[head...])
    }
    static func tcp(_ from:NetHost,_ port:Int,_ to:NetHost,_ far:Int,seq:UInt32,ack:UInt32,flags:UInt8,window:Int,options:[UInt8] = [],data:Data = Data()) -> Data {
        let head = 20 + options.count
        return NetPacket(from:from,to:to,kind:Kind.tcp,body:two(port) + two(far) + four(seq) + four(ack) + [UInt8(head / 4) << 4,flags] + two(min(65535,window)) + [0,0,0,0] + options + data).bytes
    }
    static func udp(_ from:NetHost,_ port:Int,_ to:NetHost,_ far:Int,_ data:Data) -> Data { NetPacket(from:from,to:to,kind:Kind.udp,body:two(port) + two(far) + two(8 + data.count) + [0,0] + data).bytes }
}

/// Small pieces of the talk between a device and its exit. Many of them travel in one closed packet.
enum NetFrame:Equatable,Sendable {
    enum Refusal:UInt8,Sendable { case off = 1, people, full, spent, battery, late, broken }
    case ask, welcome, no(Refusal), probe(UInt64), answer(UInt64)
    case open(UInt32,NetHost,Int), opened(UInt32), closed(UInt32)
    case data(UInt32,UInt64,Data), ack(UInt32,UInt64,UInt32), end(UInt32,UInt64)
    case datagram(UInt32,NetHost,Int,Data)
    case name(UInt32,Data)
    case ping(UInt32,NetHost,Data)

    /// The first byte tells these from letters.
    static let mark:UInt8 = 1
    private static func big<T:FixedWidthInteger>(_ n:T) -> Data { withUnsafeBytes(of:n.bigEndian) { Data($0) } }
    private static func host(_ h:NetHost) -> Data { Data([UInt8(h.bytes.count)] + h.bytes) }
    var bytes:Data {
        let (kind,body):(UInt8,Data) = switch self {
        case .ask: (1,Data()); case .welcome: (2,Data()); case .no(let r): (3,Data([r.rawValue])); case .probe(let n): (4,Self.big(n)); case .answer(let n): (5,Self.big(n))
        case .open(let f,let h,let p): (10,Self.big(f) + Self.host(h) + Self.big(UInt16(p))); case .opened(let f): (11,Self.big(f)); case .closed(let f): (12,Self.big(f))
        case .data(let f,let at,let d): (13,Self.big(f) + Self.big(at) + d); case .ack(let f,let at,let w): (14,Self.big(f) + Self.big(at) + Self.big(w)); case .end(let f,let at): (15,Self.big(f) + Self.big(at))
        case .datagram(let f,let h,let p,let d): (20,Self.big(f) + Self.host(h) + Self.big(UInt16(p)) + d)
        case .name(let f,let d): (21,Self.big(f) + d); case .ping(let f,let h,let d): (22,Self.big(f) + Self.host(h) + d)
        }
        return Data([kind]) + Self.big(UInt32(body.count)) + body
    }
    static func pack(_ all:[NetFrame]) -> Data { all.reduce(into:Data([mark])) { $0 += $1.bytes } }
    static func read(_ data:Data) -> [NetFrame] {
        guard data.first == mark else { return [] }
        let b = [UInt8](data); var out:[NetFrame] = [], at = 1
        while at + 5 <= b.count {
            let kind = b[at], size = b[at + 1..<at + 5].reduce(0) { $0 << 8 | Int($1) }, end = at + 5 + size
            guard end <= b.count else { break }
            var p = at + 5; at = end
            func n(_ many:Int) -> UInt64? { guard p + many <= end else { return nil }; defer { p += many }; return b[p..<p + many].reduce(0) { $0 << 8 | UInt64($1) } }
            func host() -> NetHost? { guard let many = n(1), p + Int(many) <= end else { return nil }; defer { p += Int(many) }; return NetHost(b[p..<p + Int(many)]) }
            switch kind {
            case 1: out.append(.ask); case 2: out.append(.welcome); case 3: out.append(.no(n(1).flatMap { Refusal(rawValue:UInt8($0)) } ?? .broken))
            case 4: if let x = n(8) { out.append(.probe(x)) }; case 5: if let x = n(8) { out.append(.answer(x)) }
            case 10: if let f = n(4), let h = host(), let port = n(2) { out.append(.open(UInt32(f),h,Int(port))) }
            case 11: if let f = n(4) { out.append(.opened(UInt32(f))) }; case 12: if let f = n(4) { out.append(.closed(UInt32(f))) }
            case 13: if let f = n(4), let o = n(8) { out.append(.data(UInt32(f),o,Data(b[p..<end]))) }
            case 14: if let f = n(4), let o = n(8), let w = n(4) { out.append(.ack(UInt32(f),o,UInt32(w))) }
            case 15: if let f = n(4), let o = n(8) { out.append(.end(UInt32(f),o)) }
            case 20: if let f = n(4), let h = host(), let port = n(2) { out.append(.datagram(UInt32(f),h,Int(port),Data(b[p..<end]))) }
            case 21: if let f = n(4) { out.append(.name(UInt32(f),Data(b[p..<end]))) }
            case 22: if let f = n(4), let h = host() { out.append(.ping(UInt32(f),h,Data(b[p..<end]))) }
            default: break
            }
        }
        return out
    }
}

/// One direction of a stream across the mesh. Ways change and packets get lost, so everything is kept until the other side
/// has it.
struct NetSend {
    private(set) var held = Data(), base:UInt64 = 0, next:UInt64 = 0, limit:UInt64 = 32_768
    private(set) var ending = false, ended = false
    private var again = 0, moved = ContinuousClock.now, wait = Duration.milliseconds(1200)
    static let piece = 16_000
    mutating func push(_ data:Data) { if held.isEmpty { moved = .now }; held.append(data) }
    mutating func finish() { ending = true }
    /// What may go now.
    mutating func take(_ flow:UInt32) -> [NetFrame] {
        var out:[NetFrame] = []
        while next < min(limit,base + UInt64(held.count)) { let from = held.startIndex + Int(next - base), many = min(Self.piece,Int(min(limit,base + UInt64(held.count)) - next)); out.append(.data(flow,next,Data(held[from..<from + many]))); next += UInt64(many) }
        if ending, !ended, next == base + UInt64(held.count) { ended = true; out.append(.end(flow,next)) }
        return out
    }
    mutating func ack(_ at:UInt64,_ window:UInt32) {
        guard at >= base, at <= base + UInt64(held.count) else { return }
        if at > base { held = Data(held.dropFirst(Int(at - base))); base = at; next = max(next,base); again = 0; moved = .now; wait = .milliseconds(1200) }
        // The same word three times means that something in between is missing.
        else if at == base, next > base, at + UInt64(window) <= limit { again += 1; if again == 3 { next = base; ended = false } }
        limit = max(limit,at + UInt64(window))
    }
    /// Nothing heard for a while: from the last known place once more.
    mutating func tick() { if (next > base || ended), ContinuousClock.now - moved > wait { next = base; ended = false; moved = .now; wait = min(wait * 2,.seconds(10)) } }
    var done:Bool { ended && held.isEmpty }
}
struct NetTake {
    private(set) var at:UInt64 = 0, over = false
    mutating func take(_ from:UInt64,_ data:Data) -> Data? { guard from <= at, from + UInt64(data.count) > at else { return nil }; let new = Data(data.dropFirst(Int(at - from))); at += UInt64(new.count); return new }
    mutating func end(_ from:UInt64) -> Bool { if from == at { over = true }; return over }
}
