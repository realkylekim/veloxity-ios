import Foundation

/// The few parts of CBOR (RFC 8949) that a bundle is made of, always in the shortest form.
struct Cbor {
    private(set) var data = Data()
    mutating func head(_ major:UInt8,_ n:UInt64) {
        let top = major << 5
        switch n {
        case 0..<24: data.append(top | UInt8(n))
        case 24...0xff: data.append(top | 24); data.append(UInt8(n))
        case 0x100...0xffff: data.append(top | 25); withUnsafeBytes(of:UInt16(n).bigEndian) { data.append(contentsOf:$0) }
        case 0x1_0000...0xffff_ffff: data.append(top | 26); withUnsafeBytes(of:UInt32(n).bigEndian) { data.append(contentsOf:$0) }
        default: data.append(top | 27); withUnsafeBytes(of:n.bigEndian) { data.append(contentsOf:$0) }
        }
    }
    mutating func number(_ n:UInt64) { head(0,n) }
    mutating func list(_ n:Int) { head(4,UInt64(n)) }
    mutating func bytes(_ d:Data) { head(2,UInt64(d.count)); data.append(d) }
    mutating func text(_ s:String) { let d = Data(s.utf8); head(3,UInt64(d.count)); data.append(d) }
    mutating func raw(_ d:Data) { data.append(d) }

    struct Reader {
        let all:[UInt8]; var at = 0
        init(_ data:Data) { all = [UInt8](data) }
        var done:Bool { at == all.count }
        mutating func byte() throws -> UInt8 { guard at < all.count else { throw MeshFault.broken }; defer { at += 1 }; return all[at] }
        mutating func head(_ major:UInt8) throws -> UInt64 {
            let first = try byte(); guard first >> 5 == major else { throw MeshFault.broken }
            let low = first & 31; if low < 24 { return UInt64(low) }
            guard low <= 27 else { throw MeshFault.broken }
            return try (0..<(1 << Int(low - 24))).reduce(0) { sum,_ in sum << 8 | UInt64(try byte()) }
        }
        mutating func number() throws -> UInt64 { try head(0) }
        mutating func small(_ most:Int = 1 << 30) throws -> Int { let n = try number(); guard n <= UInt64(most) else { throw MeshFault.broken }; return Int(n) }
        mutating func list() throws -> Int { let n = try head(4); guard n < 64 else { throw MeshFault.broken }; return Int(n) }
        mutating func bytes() throws -> Data { let n = try head(2); guard n <= UInt64(all.count - at) else { throw MeshFault.broken }; defer { at += Int(n) }; return Data(all[at..<at + Int(n)]) }
        mutating func text() throws -> String { let n = try head(3); guard n <= UInt64(all.count - at), let s = String(bytes:all[at..<at + Int(n)],encoding:.utf8) else { throw MeshFault.broken }; at += Int(n); return s }
        var next:UInt8? { at < all.count ? all[at] : nil }
    }
}
/// Checksums as the protocol wants them: X.25 with 16 bits, Castagnoli with 32.
enum BundleSum {
    static func short(_ data:Data) -> UInt16 { ~data.reduce(UInt16(0xffff)) { sum,byte in (0..<8).reduce(sum ^ UInt16(byte)) { s,_ in s & 1 == 1 ? s >> 1 ^ 0x8408 : s >> 1 } } }
    private static let table:[UInt32] = (0..<256).map { (0..<8).reduce(UInt32($0)) { s,_ in s & 1 == 1 ? s >> 1 ^ 0x82f6_3b78 : s >> 1 } }
    static func long(_ data:Data) -> UInt32 { ~data.withUnsafeBytes { $0.reduce(UInt32.max) { table[Int(UInt8(truncatingIfNeeded:$0) ^ $1)] ^ $0 >> 8 } } }
}

/// One bundle of the Bundle Protocol, version 7 (RFC 9171): a letter that can rest on any device until the next one comes by.
struct Bundle7:Sendable,Equatable {
    enum Place:Sendable,Equatable {
        case none, dtn(String), ipn(UInt64,UInt64)
        func write(_ out:inout Cbor) {
            out.list(2)
            switch self { case .none: out.number(1); out.number(0); case .dtn(let name): out.number(1); out.text(name); case .ipn(let node,let service): out.number(2); out.list(2); out.number(node); out.number(service) }
        }
        init(_ data:inout Cbor.Reader) throws {
            guard try data.list() == 2 else { throw MeshFault.broken }
            switch try data.number() {
            case 1: if data.next.map({ $0 >> 5 }) == 0 { guard try data.number() == 0 else { throw MeshFault.broken }; self = .none } else { let name = try data.text(); guard name.hasPrefix("//"), name.utf8.count <= 200 else { throw MeshFault.broken }; self = .dtn(name) }
            case 2: guard try data.list() == 2 else { throw MeshFault.broken }; self = .ipn(try data.number(),try data.number())
            default: throw MeshFault.broken
            }
        }
        static func dtn(_ node:String,_ service:String) -> Place { .dtn("//" + node + "/" + service) }
        /// Node and service of a name like `//node/service`.
        var parts:(String,String)? { guard case .dtn(let name) = self else { return nil }; let p = name.dropFirst(2).split(separator:"/",maxSplits:1,omittingEmptySubsequences:false); return p.count == 2 ? (String(p[0]),String(p[1])) : nil }
    }
    struct Flags:OptionSet,Sendable { let rawValue:UInt64; static let fragment = Flags(rawValue:1), administrative = Flags(rawValue:2), whole = Flags(rawValue:4) }
    /// What stands between the address and the letter.
    struct Extra:Sendable,Equatable { var kind:UInt64, number:UInt64, flags:UInt64 = 0, data:Data }
    var flags:Flags = [], to:Place, from:Place, report:Place = .none
    /// Milliseconds since 2000. Zero when the clock of the sender cannot be trusted.
    var made:UInt64, count:UInt64
    /// Milliseconds.
    var life:UInt64
    var offset:UInt64 = 0, total:UInt64 = 0
    var extras:[Extra] = []
    var payload:Data
    /// 0 none, 1 with 16 bits, 2 with 32.
    var check:UInt64 = 2
    static let most = 64_000_000

    private static func seal(_ make:(inout Cbor)->Void,_ check:UInt64) -> Data {
        var out = Cbor(); make(&out)
        guard check > 0 else { return out.data }
        // The sum is taken with zeros in its own place.
        let size = check == 1 ? 2 : 4; var zero = out; zero.bytes(Data(count:size))
        out.bytes(size == 2 ? withUnsafeBytes(of:BundleSum.short(zero.data).bigEndian) { Data($0) } : withUnsafeBytes(of:BundleSum.long(zero.data).bigEndian) { Data($0) })
        return out.data
    }
    var data:Data {
        var out = Data([0x9f])
        out += Self.seal({ o in
            let part = flags.contains(.fragment)
            o.list(8 + (part ? 2 : 0) + (check > 0 ? 1 : 0)); o.number(7); o.number(flags.rawValue); o.number(check)
            to.write(&o); from.write(&o); report.write(&o); o.list(2); o.number(made); o.number(count); o.number(life)
            if part { o.number(offset); o.number(total) }
        },check)
        for one in extras + [Extra(kind:1,number:1,data:payload)] {
            out += Self.seal({ o in o.list(check > 0 ? 6 : 5); o.number(one.kind); o.number(one.number); o.number(one.flags); o.number(check); o.bytes(one.data) },check)
        }
        out.append(0xff); return out
    }
    private static func sound(_ r:Cbor.Reader,_ start:Int,_ check:UInt64,_ sum:Data,_ end:Int) -> Bool {
        let size = check == 1 ? 2 : 4; guard sum.count == size else { return false }
        let block = Data(r.all[start..<end - size]) + Data(count:size)
        return sum == (check == 1 ? withUnsafeBytes(of:BundleSum.short(block).bigEndian) { Data($0) } : withUnsafeBytes(of:BundleSum.long(block).bigEndian) { Data($0) })
    }
    init(_ data:Data) throws {
        var r = Cbor.Reader(data)
        guard data.count <= Self.most, try r.byte() == 0x9f else { throw MeshFault.broken }
        var start = r.at
        let parts = try r.list(); guard try r.number() == 7 else { throw MeshFault.broken }
        flags = Flags(rawValue:try r.number()); check = try r.number(); guard check <= 2 else { throw MeshFault.broken }
        to = try Place(&r); from = try Place(&r); report = try Place(&r)
        guard try r.list() == 2 else { throw MeshFault.broken }; made = try r.number(); count = try r.number(); life = try r.number()
        if flags.contains(.fragment) { offset = try r.number(); total = try r.number() }
        guard parts == 8 + (flags.contains(.fragment) ? 2 : 0) + (check > 0 ? 1 : 0) else { throw MeshFault.broken }
        if check > 0 { let sum = try r.bytes(); guard Self.sound(r,start,check,sum,r.at) else { throw MeshFault.broken } }
        payload = Data(); var got = false, numbers:Set<UInt64> = []
        while let next = r.next, next != 0xff {
            // Nothing comes after the letter itself.
            guard !got, extras.count < 24 else { throw MeshFault.broken }
            start = r.at; let parts = try r.list(), kind = try r.number(), number = try r.number(), flags = try r.number(), check = try r.number(), body = try r.bytes()
            guard check <= 2, parts == (check > 0 ? 6 : 5), numbers.insert(number).inserted else { throw MeshFault.broken }
            if check > 0 { let sum = try r.bytes(); guard Self.sound(r,start,check,sum,r.at) else { throw MeshFault.broken } }
            if kind == 1 { guard number == 1 else { throw MeshFault.broken }; payload = body; got = true } else { extras.append(Extra(kind:kind,number:number,flags:flags,data:body)) }
        }
        guard got, try r.byte() == 0xff, r.done else { throw MeshFault.broken }
        if flags.contains(.fragment) { guard total <= UInt64(Self.most), offset + UInt64(payload.count) <= total else { throw MeshFault.broken } }
    }
    init(to:Place,from:Place,made:UInt64,count:UInt64 = 0,life:UInt64,payload:Data) { self.to = to; self.from = from; self.made = made; self.count = count; self.life = life; self.payload = payload }

    // MARK: What the blocks say

    /// Numbers of the standard: the last one that had it, its age, and how many more may take it.
    enum Kind { static let last:UInt64 = 6, age:UInt64 = 7, hops:UInt64 = 10
        /// From the range that is free for private use: the class, the copies and the lock.
        static let star:UInt64 = 193 }
    func extra(_ kind:UInt64) -> Data? { extras.first { $0.kind == kind }?.data }
    mutating func set(_ kind:UInt64,_ data:Data) {
        if let at = extras.firstIndex(where:{ $0.kind == kind }) { extras[at].data = data } else { extras.append(Extra(kind:kind,number:(extras.map(\.number).max() ?? 1) + 1,data:data)) }
    }
    /// Milliseconds since it was made, counted by those who had it. It holds also where clocks are wrong.
    var age:UInt64 { get { extra(Kind.age).flatMap { var r = Cbor.Reader($0); return try? r.number() } ?? 0 } set { var c = Cbor(); c.number(newValue); set(Kind.age,c.data) } }
    var last:Place? { get { extra(Kind.last).flatMap { var r = Cbor.Reader($0); return try? Place(&r) } } set { var c = Cbor(); (newValue ?? .none).write(&c); set(Kind.last,c.data) } }
    var hops:(limit:Int,done:Int)? {
        get { extra(Kind.hops).flatMap { var r = Cbor.Reader($0); guard (try? r.list()) == 2, let a = try? r.small(255), let b = try? r.small(255) else { return nil }; return (a,b) } }
        set { var c = Cbor(); c.list(2); c.number(UInt64(newValue?.limit ?? 0)); c.number(UInt64(newValue?.done ?? 0)); set(Kind.hops,c.data) }
    }

    // MARK: Pieces

    /// Cut so that a short meeting still moves something. Each piece finds its own way.
    func cut(_ size:Int) -> [Bundle7] {
        guard payload.count > size, !flags.contains(.whole) else { return [self] }
        let start = flags.contains(.fragment) ? offset : 0, whole = flags.contains(.fragment) ? total : UInt64(payload.count)
        return stride(from:0,to:payload.count,by:size).map { at in
            var one = self; one.flags.insert(.fragment); one.offset = start + UInt64(at); one.total = whole
            one.payload = Data(payload.dropFirst(at).prefix(size)); return one
        }
    }
    /// Whole again, or nil while something is missing.
    static func join(_ parts:[Bundle7]) -> Bundle7? {
        guard var out = parts.first, out.flags.contains(.fragment) else { return parts.first }
        var data = Data()
        for one in parts.sorted(by:{ $0.offset < $1.offset }) where one.total == out.total {
            guard one.offset <= UInt64(data.count) else { return nil }
            data += one.payload.dropFirst(data.count - Int(one.offset))
        }
        guard data.count == Int(out.total) else { return nil }
        out.flags.remove(.fragment); out.offset = 0; out.total = 0; out.payload = data; return out
    }
}
