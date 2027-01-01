import CryptoKit
import Foundation

/// Noise_XX_25519_ChaChaPoly_SHA256, as the Noise specification describes it. Two people prove their Bitchat keys to each
/// other and agree on keys for what they say. It is classical: a quantum computer could read what was recorded.
struct BitNoise {
    let first:Bool
    private let me:Curve25519.KeyAgreement.PrivateKey, now = Curve25519.KeyAgreement.PrivateKey()
    private var hash:Data, chain:Data, key:SymmetricKey?, count:UInt64 = 0
    private var theirNow:Data?
    private(set) var them:Data?
    private var step = 0
    init(first:Bool,me:Curve25519.KeyAgreement.PrivateKey) {
        self.first = first; self.me = me
        hash = Data("Noise_XX_25519_ChaChaPoly_SHA256".utf8); chain = hash
        mix(Data())
    }
    private mutating func mix(_ data:Data) { hash = Data(SHA256.hash(data:hash + data)) }
    private static func two(_ chain:Data,_ input:Data) -> (Data,Data) {
        let mac = { (key:Data,data:Data) in Data(HMAC<SHA256>.authenticationCode(for:data,using:.init(data:key))) }
        let mid = mac(chain,input), a = mac(mid,Data([1]))
        return (a,mac(mid,a + [2]))
    }
    private mutating func mix(_ mine:Curve25519.KeyAgreement.PrivateKey,_ theirs:Data?) throws {
        guard let theirs else { throw MeshFault.broken }
        // CryptoKit refuses the few public keys that would lead to a known result.
        let secret = try mine.sharedSecretFromKeyAgreement(with:.init(rawRepresentation:theirs)).withUnsafeBytes { Data($0) }
        guard secret.contains(where:{ $0 != 0 }) else { throw MeshFault.broken }
        let (a,b) = Self.two(chain,secret)
        chain = a; key = .init(data:b); count = 0
    }
    static func nonce(_ count:UInt64) -> ChaChaPoly.Nonce { try! .init(data:Data(count:4) + withUnsafeBytes(of:count.littleEndian) { Data($0) }) }
    private mutating func close(_ data:Data) throws -> Data {
        guard let key else { mix(data); return data }
        let box = try ChaChaPoly.seal(data,using:key,nonce:Self.nonce(count),authenticating:hash), out = box.ciphertext + box.tag
        count += 1; mix(out); return out
    }
    private mutating func open(_ data:Data) throws -> Data {
        guard let key else { mix(data); return data }
        guard data.count >= 16 else { throw MeshFault.broken }
        let text = try ChaChaPoly.open(.init(nonce:Self.nonce(count),ciphertext:data.dropLast(16),tag:data.suffix(16)),using:key,authenticating:hash)
        count += 1; mix(data); return text
    }
    /// The next message from this side: e — e, ee, s, es — s, se.
    mutating func write() throws -> Data {
        guard step == (first ? (step == 0 ? 0 : 2) : 1) else { throw MeshFault.broken }
        defer { step += 1 }
        var out = Data()
        if step < 2 { let mine = now.publicKey.rawRepresentation; out += mine; mix(mine) }
        if step == 1 { try mix(now,theirNow); out += try close(me.publicKey.rawRepresentation); try mix(me,theirNow) }
        if step == 2 { out += try close(me.publicKey.rawRepresentation); try mix(me,theirNow) }
        return out + (try close(Data()))
    }
    mutating func read(_ data:Data) throws {
        guard step == (first ? 1 : (step == 0 ? 0 : 2)) else { throw MeshFault.broken }
        var rest = data
        if step < 2 { guard rest.count >= 32 else { throw MeshFault.broken }; theirNow = Data(rest.prefix(32)); mix(theirNow!); rest = rest.dropFirst(32) }
        if step > 0 {
            guard rest.count >= 48 else { throw MeshFault.broken }
            if step == 1 { try mix(now,theirNow) }
            them = try open(Data(rest.prefix(48))); rest = rest.dropFirst(48)
            try mix(now,them)
        }
        _ = try open(Data(rest))
        step += 1
    }
    var done:Bool { step == 3 }
    func keys() -> BitSession { let (a,b) = Self.two(chain,Data()); return BitSession(out:.init(data:first ? a : b),back:.init(data:first ? b : a),them:them!) }
}
/// Keys that both sides have agreed on. A message carries its number; none is taken twice.
struct BitSession {
    let out:SymmetricKey, back:SymmetricKey, them:Data
    private var sent:UInt32 = 0, window = MeshWindow()
    let made = Date()
    init(out:SymmetricKey,back:SymmetricKey,them:Data) { self.out = out; self.back = back; self.them = them }
    var old:Bool { Date().timeIntervalSince(made) > 0.9 * 86_400 || sent > 900_000_000 }
    mutating func close(_ data:Data) throws -> Data {
        defer { sent += 1 }
        let box = try ChaChaPoly.seal(data,using:out,nonce:BitNoise.nonce(UInt64(sent)))
        return BitPacket.be(sent) + box.ciphertext + box.tag
    }
    mutating func open(_ data:Data) throws -> Data {
        guard data.count >= 20 else { throw MeshFault.broken }
        let count = UInt64(data.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }), rest = data.dropFirst(4)
        guard window.takes(count) else { throw MeshFault.refused }
        let text = try ChaChaPoly.open(.init(nonce:BitNoise.nonce(count),ciphertext:rest.dropLast(16),tag:rest.suffix(16)),using:back)
        window.mark(count)
        return text
    }
}
