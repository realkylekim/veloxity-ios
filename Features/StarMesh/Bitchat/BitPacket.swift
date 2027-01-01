import Compression
import CryptoKit
import Foundation

// Bitchat is a public-domain mesh chat. These files speak its Bluetooth protocol, so that people who use the original can be
// talked to without installing anything. It has its own keys, its own identity and its own radio service. Nothing here can
// reach the keys or the lines of StarMesh, and StarMesh never falls back to it.

/// One Bitchat packet, byte for byte.
struct BitPacket:Sendable,Equatable {
    enum Kind { static let announce:UInt8 = 1, message:UInt8 = 2, leave:UInt8 = 3, handshake:UInt8 = 0x10, closed:UInt8 = 0x11, fragment:UInt8 = 0x20, sync:UInt8 = 0x21 }
    private enum Flag { static let to:UInt8 = 1, signed:UInt8 = 2, small:UInt8 = 4, route:UInt8 = 8, answer:UInt8 = 16 }
    var version:UInt8 = 1, type:UInt8, ttl:UInt8 = 7
    /// Milliseconds since 1970.
    var time:UInt64
    var sender:Data, to:Data?, route:[Data] = []
    var payload:Data, sign:Data?
    var answer = false
    /// The payload as it came, when it came compressed. A relay passes on exactly what was signed.
    fileprivate var small:Data?
    init(type:UInt8,sender:Data,to:Data? = nil,payload:Data,time:UInt64 = UInt64(Date().timeIntervalSince1970 * 1000)) { self.type = type; self.sender = sender; self.to = to; self.payload = payload; self.time = time }
    static let everyone = Data(repeating:255,count:8)
    var broadcast:Bool { to == nil || to == Self.everyone }
    var key:String { sender.hex + "-\(time)-\(type)-" + Data(SHA256.hash(data:payload)).prefix(4).hex }

    private func bytes(signing:Bool) -> Data {
        let body = small.map { version == 1 ? Self.be(UInt16(payload.count)) + $0 : Self.be(UInt32(payload.count)) + $0 } ?? payload
        var flags:UInt8 = 0
        if to != nil { flags |= Flag.to }; if !signing, sign != nil { flags |= Flag.signed }; if small != nil { flags |= Flag.small }
        if version == 2, !route.isEmpty { flags |= Flag.route }; if !signing, answer { flags |= Flag.answer }
        var out = Data([version,type,signing ? 0 : ttl]) + Self.be(time) + [flags]
        out += version == 1 ? Self.be(UInt16(body.count)) : Self.be(UInt32(body.count))
        out += sender; if let to { out += to }
        if version == 2, !route.isEmpty { out.append(UInt8(route.count)); route.forEach { out += $0 } }
        out += body
        if !signing, let sign { out += sign }
        return out
    }
    static func be<T:FixedWidthInteger>(_ value:T) -> Data { withUnsafeBytes(of:value.bigEndian) { Data($0) } }
    private static func pad(_ data:Data,_ many:Int) -> Data { many > 0 && many < 256 ? data + Data(repeating:UInt8(many),count:many) : data }
    /// On the air only what is closed is filled up, to hide how long it is.
    var wire:Data {
        let plain = bytes(signing:false)
        guard type == Kind.handshake || type == Kind.closed, plain.count < 2048 else { return plain }
        let many = (256 - plain.count % 256) % 256
        // One or two bytes behind the end would look like the beginning of the next packet.
        return many < 3 ? plain : Self.pad(plain,many)
    }
    /// What the signature covers. Nodes on the way count down the steps, so those are left out.
    var words:Data {
        let plain = bytes(signing:true)
        guard let size = [256,512,1024,2048].first(where:{ plain.count + 16 <= $0 }) else { return plain }
        return Self.pad(plain,size - plain.count)
    }
    mutating func sign(_ key:Curve25519.Signing.PrivateKey) { sign = try? key.signature(for:words) }
    func genuine(_ key:Data) -> Bool {
        guard let sign, let key = try? Curve25519.Signing.PublicKey(rawRepresentation:key) else { return false }
        if key.isValidSignature(sign,for:words) { return true }
        // Some versions of the original filled up to the next 256 here too.
        let plain = bytes(signing:true)
        return key.isValidSignature(sign,for:Self.pad(plain,(256 - plain.count % 256) % 256)) || key.isValidSignature(sign,for:plain)
    }
    init?(_ data:Data) {
        if let made = Self.read([UInt8](data)) { self = made; return }
        // Perhaps it was filled up.
        guard let last = data.last, last > 0, data.count > Int(last), data.suffix(Int(last)).allSatisfy({ $0 == last }), let made = Self.read([UInt8](data.dropLast(Int(last)))) else { return nil }
        self = made
    }
    /// How long the packet at the beginning of these bytes is. Nil while that cannot be told yet, or 0 when it is none.
    static func length(_ b:Data) -> Int? {
        guard let version = b.first else { return nil }
        guard version == 1 || version == 2 else { return 0 }
        let head = version == 1 ? 14 : 16
        guard b.count >= head else { return nil }
        let b = [UInt8](b.prefix(64)), flags = b[11]
        var size = head + 8 + (flags & Flag.to != 0 ? 8 : 0) + (flags & Flag.signed != 0 ? 64 : 0)
        let at = head + 8 + (flags & Flag.to != 0 ? 8 : 0)
        if version == 2, flags & Flag.route != 0 { guard b.count > at else { return nil }; size += 1 + Int(b[at]) * 8 }
        size += b[12..<head].reduce(0) { $0 << 8 | Int($1) }
        return size > 1_100_000 ? 0 : size
    }
    private static func read(_ b:[UInt8]) -> BitPacket? {
        guard b.count >= 22, length(Data(b)) == b.count else { return nil }
        let version = b[0], flags = b[11], head = version == 1 ? 14 : 16
        var at = head
        func take(_ n:Int) -> Data { defer { at += n }; return Data(b[at..<at+n]) }
        let size = b[12..<head].reduce(0) { $0 << 8 | Int($1) }
        var out = BitPacket(type:b[1],sender:take(8),payload:Data(),time:b[3..<11].reduce(0) { $0 << 8 | UInt64($1) })
        out.version = version; out.ttl = b[2]; out.answer = flags & Flag.answer != 0
        if flags & Flag.to != 0 { out.to = take(8) }
        if version == 2, flags & Flag.route != 0 { let many = Int(b[at]); at += 1; out.route = (0..<many).map { _ in take(8) } }
        var body = take(size)
        if flags & Flag.small != 0 {
            let wide = version == 1 ? 2 : 4
            guard body.count > wide else { return nil }
            let full = body.prefix(wide).reduce(0) { $0 << 8 | Int($1) }; body = Data(body.dropFirst(wide))
            guard full > 0, full <= 1 << 20, full <= body.count * 1100, let open = grow(body,full) else { return nil }
            out.small = body; out.payload = open
        } else { out.payload = body }
        if flags & Flag.signed != 0 { out.sign = take(64) }
        return out
    }
    /// Never makes more than it was told to expect.
    private static func grow(_ data:Data,_ size:Int) -> Data? {
        var out = Data(count:size + 1)
        let got = out.withUnsafeMutableBytes { to in data.withUnsafeBytes { from in compression_decode_buffer(to.bindMemory(to:UInt8.self).baseAddress!,size + 1,from.bindMemory(to:UInt8.self).baseAddress!,data.count,nil,COMPRESSION_ZLIB) } }
        return got == size ? Data(out.prefix(size)) : nil
    }

    /// Cuts what one write cannot hold.
    func slices(_ limit:Int) -> [BitPacket] {
        let whole = wire, size = max(64,limit - 43), id = MeshCode.random(8), many = (whole.count + size - 1) / size
        return (0..<many).map { n in
            var one = BitPacket(type:Kind.fragment,sender:sender,to:to,payload:id + Self.be(UInt16(n)) + Self.be(UInt16(many)) + [type] + whole[whole.startIndex + n * size ..< min(whole.endIndex,whole.startIndex + (n + 1) * size)],time:time)
            one.ttl = ttl; one.answer = answer
            return one
        }
    }
}

/// Puts slices together again, and gives up on what does not arrive whole.
struct BitPuzzle {
    private struct Open { var parts:[Int:Data] = [:], total:Int, type:UInt8, bytes = 0, at = Date() }
    private var open:[Data:Open] = [:], bytes = 0
    mutating func take(_ packet:BitPacket) -> BitPacket? {
        let b = packet.payload
        guard b.count > 13 else { return nil }
        let s = b.startIndex, key = packet.sender + b.prefix(8), index = Int(b[s + 8]) << 8 | Int(b[s + 9]), total = Int(b[s + 10]) << 8 | Int(b[s + 11]), type = b[s + 12]
        guard total > 0, total <= 10_000, index < total, type != BitPacket.Kind.fragment else { return nil }
        for (id,one) in open where Date().timeIntervalSince(one.at) > 30 { drop(id) }
        if open[key] == nil {
            if open.count >= 128, let old = open.min(by:{ $0.value.at < $1.value.at }) { drop(old.key) }
            open[key] = Open(total:total,type:type)
        }
        guard var one = open[key], one.total == total, one.type == type, one.parts[index] == nil else { return nil }
        let part = Data(b.dropFirst(13)); one.parts[index] = part; one.bytes += part.count; one.at = Date(); bytes += part.count; open[key] = one
        guard one.bytes <= 1_200_000, bytes <= 8 << 20 else { drop(key); return nil }
        guard one.parts.count == total else { return nil }
        drop(key)
        guard var whole = BitPacket((0..<total).reduce(into:Data()) { $0 += one.parts[$1]! }), whole.type == type, whole.sender == packet.sender else { return nil }
        whole.ttl = 0
        return whole
    }
    private mutating func drop(_ key:Data) { if let gone = open.removeValue(forKey:key) { bytes -= gone.bytes } }
}

/// What a Bitchat device says about itself.
struct BitCard:Sendable,Equatable {
    let name:String, noise:Data, sign:Data
    var near:[Data] = []
    static func id(_ noise:Data) -> Data { Data(SHA256.hash(data:noise)).prefix(8) }
    var id:Data { Self.id(noise) }
    init(name:String,noise:Data,sign:Data,near:[Data] = []) { self.name = name; self.noise = noise; self.sign = sign; self.near = near }
    var bytes:Data {
        var title = Data(name.utf8); while title.count > 60 { title = Data(String(String(decoding:title,as:UTF8.self).dropLast()).utf8) }
        var out = Data([1,UInt8(title.count)]) + title + [2,32] + noise + [3,32] + sign
        if !near.isEmpty { let all = near.prefix(10); out += [4,UInt8(all.count * 8)]; all.forEach { out += $0 } }
        return out
    }
    init?(_ data:Data) {
        guard let all = BitCard.fields(data), let name = all[1].flatMap({ String(data:$0,encoding:.utf8) }), let noise = all[2], let sign = all[3], noise.count == 32, sign.count == 32 else { return nil }
        self.init(name:String(name.prefix(60)),noise:noise,sign:sign)
        if let list = all[4], list.count % 8 == 0 { near = stride(from:0,to:min(80,list.count),by:8).map { Data(list.dropFirst($0).prefix(8)) } }
    }
    static func fields(_ data:Data) -> [UInt8:Data]? {
        var out:[UInt8:Data] = [:], rest = data
        while !rest.isEmpty { guard rest.count >= 2 else { return nil }; let type = rest[rest.startIndex], size = Int(rest[rest.startIndex + 1]); rest = rest.dropFirst(2); guard rest.count >= size else { return nil }; if out[type] == nil { out[type] = Data(rest.prefix(size)) }; rest = rest.dropFirst(size) }
        return out
    }
}

/// Which packets someone has, told in a few bytes. It may name one too many now and then, never one too few.
struct BitFilter {
    let p:Int, m:UInt64, values:Set<UInt64>
    /// The first sixteen bytes that name a packet, whoever passes it on.
    static func name(_ packet:BitPacket) -> Data { Data(SHA256.hash(data:Data([packet.type]) + packet.sender + BitPacket.be(packet.time) + packet.payload)).prefix(16) }
    private static func place(_ name:Data,_ m:UInt64) -> UInt64 { max(1,(Data(SHA256.hash(data:name)).prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } & 0x7fff_ffff_ffff_ffff) % m) }
    func has(_ packet:BitPacket) -> Bool { m > 1 && values.contains(Self.place(Self.name(packet),m)) }
    init(_ packets:[BitPacket]) { p = 7; let all = packets.prefix(300); m = max(1,UInt64(all.count) << 7); let size = m; values = Set(all.isEmpty ? [] : all.map { Self.place(Self.name($0),size) }) }
    /// Announcements and public messages are asked for.
    var bytes:Data {
        var bits:[Bool] = [], last:UInt64 = 0
        for one in values.sorted() { let x = one - last - 1; last = one; bits += Array(repeating:true,count:Int(x >> UInt64(p))) + [false]; bits += (0..<p).reversed().map { x >> UInt64($0) & 1 == 1 } }
        var packed = Data(count:(bits.count + 7) / 8)
        for (n,bit) in bits.enumerated() where bit { packed[n / 8] |= 0x80 >> (n % 8) }
        let field = { (type:UInt8,data:Data) in Data([type]) + BitPacket.be(UInt16(data.count)) + data }
        return field(1,Data([UInt8(p)])) + field(2,BitPacket.be(UInt32(m))) + field(3,packed) + field(4,Data([3]))
    }
    init?(_ data:Data) {
        var fields:[UInt8:Data] = [:], rest = data
        while !rest.isEmpty { guard rest.count >= 3 else { return nil }; let type = rest[rest.startIndex], size = Int(rest[rest.startIndex + 1]) << 8 | Int(rest[rest.startIndex + 2]); rest = rest.dropFirst(3); guard rest.count >= size else { return nil }; fields[type] = Data(rest.prefix(size)); rest = rest.dropFirst(size) }
        guard let p = fields[1]?.first, (1...32).contains(p), let m = fields[2], m.count == 4, let packed = fields[3], packed.count <= 1024 else { return nil }
        self.p = Int(p); self.m = m.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        var out:Set<UInt64> = [], last:UInt64 = 0, at = 0
        let end = packed.count * 8
        func bit() -> UInt64? { guard at < end else { return nil }; defer { at += 1 }; return packed[at / 8] & (0x80 >> (at % 8)) == 0 ? 0 : 1 }
        read:while at < end {
            var high:UInt64 = 0
            while true { guard let one = bit() else { break read }; if one == 0 { break }; high += 1 }
            var low:UInt64 = 0
            for _ in 0..<Int(p) { guard let one = bit() else { break read }; low = low << 1 | one }
            last = last &+ (high << UInt64(p) | low) &+ 1
            guard last < max(1,self.m) else { break }
            out.insert(last)
        }
        values = out
    }
}
