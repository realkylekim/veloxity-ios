import CryptoKit
import Foundation

/// What a line or a tunnel is closed with. Every entry pairs a classical algorithm with one that holds against a quantum
/// computer, and both must be broken to read or forge anything. A later standard becomes a new entry; an old one is
/// retired by taking it out of `spoken`. There is no entry without the second half, so nobody can talk a node down to one.
enum MeshSuite:UInt8,Codable,CaseIterable,Sendable,Comparable {
    /// X25519 with ML-KEM-768 (FIPS 203), Ed25519 with ML-DSA-65 (FIPS 204), HKDF-SHA256.
    case chacha = 1, aes = 2
    static let spoken:[MeshSuite] = allCases
    static func < (a:Self,b:Self) -> Bool { a.rawValue < b.rawValue }
    static let kem = "X25519 + ML-KEM-768", signature = "Ed25519 + ML-DSA-65"
    var cipher:String { self == .aes ? "AES-256-GCM" : "ChaCha20-Poly1305" }
    static func common(_ theirs:Data) -> MeshSuite? { spoken.filter { theirs.contains($0.rawValue) }.max() }

    private static func nonce(_ count:UInt64) -> Data { Data(count:4) + withUnsafeBytes(of:count.littleEndian) { Data($0) } }
    func close(_ data:Data,_ key:SymmetricKey,_ count:UInt64,_ beside:Data = Data()) throws -> Data {
        switch self {
        case .chacha: let box = try ChaChaPoly.seal(data,using:key,nonce:.init(data:Self.nonce(count)),authenticating:beside); return box.ciphertext + box.tag
        case .aes: let box = try AES.GCM.seal(data,using:key,nonce:.init(data:Self.nonce(count)),authenticating:beside); return box.ciphertext + box.tag
        }
    }
    func open(_ data:Data,_ key:SymmetricKey,_ count:UInt64,_ beside:Data = Data()) throws -> Data {
        guard data.count >= 16 else { throw MeshFault.broken }
        switch self {
        case .chacha: return try ChaChaPoly.open(.init(nonce:.init(data:Self.nonce(count)),ciphertext:data.dropLast(16),tag:data.suffix(16)),using:key,authenticating:beside)
        case .aes: return try AES.GCM.open(.init(nonce:.init(data:Self.nonce(count)),ciphertext:data.dropLast(16),tag:data.suffix(16)),using:key,authenticating:beside)
        }
    }
}

/// Two signing keys that always act together.
struct MeshSigner:Sendable {
    private let old:Curve25519.Signing.PrivateKey, new:MLDSA65.PrivateKey
    /// Both public keys, 32 and 1952 bytes.
    let keys:Data
    static let open = 32 + 1952, proof = 64 + 3309
    private init(_ old:Curve25519.Signing.PrivateKey,_ new:MLDSA65.PrivateKey) { self.old = old; self.new = new; keys = old.publicKey.rawRepresentation + new.publicKey.rawRepresentation }
    init() { self.init(.init(),try! .init()) }
    init?(raw:Data) {
        guard raw.count == 64, let old = try? Curve25519.Signing.PrivateKey(rawRepresentation:raw.prefix(32)), let new = try? MLDSA65.PrivateKey(seedRepresentation:Data(raw.suffix(32)),publicKey:nil) else { return nil }
        self.init(old,new)
    }
    var raw:Data { old.rawRepresentation + new.seedRepresentation }
    /// Thirty-two bytes that stand for both keys.
    var name:Data { Self.name(keys) }
    static func name(_ keys:Data) -> Data { MeshCode.hash(Data("starmesh key 2".utf8),keys) }
    func sign(_ data:Data) throws -> Data { try old.signature(for:data) + new.signature(for:data) }
    /// The small half alone, for what only says that something already proven is still so.
    func beat(_ data:Data) throws -> Data { try old.signature(for:data) }
    func prove(_ data:Data) throws -> MeshProof { MeshProof(keys:keys,sign:try sign(data)) }
    static func check(_ keys:Data,_ sign:Data,_ data:Data) -> Bool {
        guard keys.count == open, sign.count == proof, let old = try? Curve25519.Signing.PublicKey(rawRepresentation:keys.prefix(32)), let new = try? MLDSA65.PublicKey(rawRepresentation:keys.dropFirst(32)) else { return false }
        return old.isValidSignature(sign.prefix(64),for:data) && new.isValidSignature(sign.dropFirst(64),for:data)
    }
    static func beats(_ keys:Data,_ sign:Data,_ data:Data) -> Bool { keys.count == open && (try? Curve25519.Signing.PublicKey(rawRepresentation:keys.prefix(32)))?.isValidSignature(sign,for:data) == true }
}
/// Both keys and what they signed. Worth something only against the name of the keys, which is known from elsewhere.
struct MeshProof:Codable,Equatable,Sendable {
    let keys:Data, sign:Data
    func holds(_ name:Data,_ data:Data) -> Bool { MeshSigner.name(keys) == name && MeshSigner.check(keys,sign,data) }
}

/// The keys behind an address. The address is their name, so nobody can hand out others for it.
struct MeshPassport:Codable,Sendable,Equatable {
    /// Written by the person's own key, so a name cannot be borrowed by another address.
    struct Face:Codable,Sendable,Equatable {
        let card:MeshCard, proof:MeshProof
        var mark:Data { MeshCode.hash(card.key,Data(card.name.utf8),proof.sign) }
    }
    let keys:Data, box:Data
    var face:Face?
    static let box = 1216
    static func address(_ keys:Data,_ box:Data) -> MeshAddress { MeshCode.name(MeshCode.hash(Data("starmesh passport 2".utf8),keys,box)) }
    var address:MeshAddress { Self.address(keys,box) }
    private static func claim(_ card:MeshCard,_ address:MeshAddress) -> Data { MeshCode.hash(Data("starmesh face 2".utf8),Data(card.name.utf8),Data(address.utf8)) }
    static func face(_ keys:MeshKeys,_ name:String) -> Face? { let card = keys.card(name); return (try? keys.me.prove(claim(card,keys.now.address))).map { Face(card:card,proof:$0) } }
    var genuine:Bool { keys.count == MeshSigner.open && box.count == Self.box && face.map { $0.card.name.count <= 32 && $0.proof.holds($0.card.key,Self.claim($0.card,address)) } ?? true }
}

/// Two devices that have just met agree on keys only they have, then show who they are. Nothing readable is sent before that.
/// Each makes a key for this line alone and wraps a secret for the other's, so both have a part in the result.
struct MeshHandshake:Sendable {
    private let mine = try! XWingMLKEM768X25519.PrivateKey()
    private let suites:Data
    static let mark = Data("SM2".utf8), wrap = 1120
    init(_ suites:[MeshSuite] = MeshSuite.spoken) { self.suites = Data(suites.map(\.rawValue)) }
    var opening:Data { Self.mark + [UInt8(suites.count)] + suites + mine.publicKey.rawRepresentation }

    struct Answer:Sendable { let wrap:Data; fileprivate let secret:SymmetricKey, theirs:Data }
    func answer(_ theirs:Data) throws -> Answer {
        guard let (_,key) = Self.read(theirs), theirs != opening else { throw MeshFault.broken }
        let made = try XWingMLKEM768X25519.PublicKey(rawRepresentation:key).encapsulate()
        return Answer(wrap:made.encapsulated,secret:made.sharedSecret,theirs:theirs)
    }
    private static func read(_ data:Data) -> (Data,Data)? {
        guard data.count > 4, data.prefix(3) == mark else { return nil }
        let many = Int(data[data.startIndex + 3])
        guard many > 0, data.count == 4 + many + MeshPassport.box else { return nil }
        return (Data(data.dropFirst(4).prefix(many)),Data(data.suffix(MeshPassport.box)))
    }
    func lines(_ answer:Answer,_ wrap:Data) throws -> Lines {
        guard wrap.count == Self.wrap, let (offered,_) = Self.read(answer.theirs), let suite = MeshSuite.common(Data(offered.filter { suites.contains($0) })) else { throw MeshFault.refused }
        let mineSecret = answer.secret.withUnsafeBytes { Data($0) }, theirSecret = try mine.decapsulate(wrap).withUnsafeBytes { Data($0) }
        let first = opening.lexicographicallyPrecedes(answer.theirs)
        // Everything that was said goes into the keys. Whoever changed a word of it, such as the list of suites, ends up with other keys.
        let said = first ? MeshCode.hash(opening,answer.theirs,answer.wrap,wrap) : MeshCode.hash(answer.theirs,opening,wrap,answer.wrap)
        let keys = HKDF<SHA256>.deriveKey(inputKeyMaterial:.init(data:first ? mineSecret + theirSecret : theirSecret + mineSecret),salt:said,info:Data("starmesh line 2 \(suite.rawValue)".utf8),outputByteCount:64).withUnsafeBytes { Data($0) }
        let a = SymmetricKey(data:keys.prefix(32)), b = SymmetricKey(data:keys.suffix(32))
        return Lines(suite:suite,out:MeshChain(first ? a : b),back:MeshChain(first ? b : a),bond:MeshCode.hash(Data("starmesh bond 2".utf8),said))
    }
    struct Lines:Sendable {
        let suite:MeshSuite
        private var out:MeshChain, back:MeshChain
        let bond:Data
        fileprivate init(suite:MeshSuite,out:MeshChain,back:MeshChain,bond:Data) { self.suite = suite; self.out = out; self.back = back; self.bond = bond }
        mutating func close(_ data:Data) throws -> Data { let (key,count) = out.next(); return try suite.close(data,key,count) }
        /// Refuses what is changed, repeated or out of order.
        mutating func open(_ data:Data) throws -> Data { var next = back; let (key,count) = next.next(), text = try suite.open(data,key,count); back = next; return text }
        mutating func mix(out secret:SymmetricKey) { out.mix(secret) }
        mutating func mix(back secret:SymmetricKey) { back.mix(secret) }
    }
}
/// A key that only goes forward. What was closed before cannot be opened with what is held now.
struct MeshChain:Sendable {
    private var key:SymmetricKey, count:UInt64 = 0
    static let step:UInt64 = 4096
    init(_ key:SymmetricKey) { self.key = key }
    mutating func next() -> (SymmetricKey,UInt64) {
        if count > 0, count % Self.step == 0 { key = HKDF<SHA256>.expand(pseudoRandomKey:key,info:Data("starmesh next".utf8),outputByteCount:32) }
        defer { count += 1 }
        return (key,count)
    }
    /// A fresh secret from outside. Someone who had stolen the key is shut out again.
    mutating func mix(_ secret:SymmetricKey) { key = HKDF<SHA256>.deriveKey(inputKeyMaterial:secret,salt:key.withUnsafeBytes { Data($0) },info:Data("starmesh mix".utf8),outputByteCount:32); count = 0 }
}

/// Between two nodes that are both there, however many others are on the way. The nodes on the way see only bytes.
/// Pieces may be lost or come in another order; none is taken twice.
struct MeshTunnel:Sendable {
    let id:Data, peer:MeshAddress, card:MeshCard, suite:MeshSuite, made = ContinuousClock.now
    private let out:SymmetricKey, back:SymmetricKey
    private var sent:UInt64 = 0, bytes = 0
    private var window = MeshWindow()
    static let life:Duration = .seconds(3600)
    init(id:Data,peer:MeshAddress,card:MeshCard,secret:SymmetricKey,said:Data,suite:MeshSuite,first:Bool) {
        let keys = HKDF<SHA256>.deriveKey(inputKeyMaterial:secret,salt:said,info:Data("starmesh tunnel 2 \(suite.rawValue)".utf8) + id,outputByteCount:64).withUnsafeBytes { Data($0) }
        let a = SymmetricKey(data:keys.prefix(32)), b = SymmetricKey(data:keys.suffix(32))
        self.id = id; self.peer = peer; self.card = card; self.suite = suite; out = first ? a : b; back = first ? b : a
    }
    var stale:Bool { ContinuousClock.now - made > Self.life || bytes > 1 << 30 || sent > 1 << 24 }
    mutating func close(_ data:Data,_ beside:Data) throws -> Data {
        defer { sent += 1; bytes += data.count }
        return id + withUnsafeBytes(of:sent.bigEndian) { Data($0) } + (try suite.close(data,out,sent,beside + id))
    }
    mutating func open(_ data:Data,_ beside:Data) throws -> Data {
        guard data.count >= 32 else { throw MeshFault.broken }
        let count = data.dropFirst(8).prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard window.takes(count) else { throw MeshFault.refused }
        let text = try suite.open(Data(data.dropFirst(16)),back,count,beside + id)
        window.mark(count)
        return text
    }
}
/// Remembers the last thousand numbers, so that nothing is taken twice.
struct MeshWindow:Sendable {
    private var top:UInt64?, bits = [UInt64](repeating:0,count:16)
    static let size:UInt64 = 1024
    func takes(_ count:UInt64) -> Bool {
        guard let top else { return true }
        if count > top { return true }
        guard top - count < Self.size else { return false }
        return bits[Int(count % Self.size / 64)] & (1 << (count % 64)) == 0
    }
    mutating func mark(_ count:UInt64) {
        if let top, count > top { if count - top >= Self.size { bits = [UInt64](repeating:0,count:16) } else { for gone in (top + 1)...count { bits[Int(gone % Self.size / 64)] &= ~(1 << (gone % 64)) } } }
        top = max(top ?? 0,count)
        bits[Int(count % Self.size / 64)] |= 1 << (count % 64)
    }
}

/// A letter only one address can open. Who wrote it is inside.
enum MeshSeal {
    private static let suite = HPKE.Ciphersuite.XWingMLKEM768X25519_SHA256_AES_GCM_256, info = Data("starmesh letter 2".utf8)
    private struct Outer:Codable { let key:Data, text:Data }
    /// How two nodes that are both there begin a tunnel, inside letters that already prove who writes.
    enum Dig:Codable,Sendable {
        case offer(id:Data,key:Data,suites:Data)
        case answer(id:Data,wrap:Data,suite:MeshSuite)
        /// The other side has forgotten this tunnel.
        case lost(id:Data)
    }
    struct Inner:Codable,Sendable { let card:MeshCard, body:Data; var proof:MeshProof?; var dig:Data?
        /// Opens the lock on the outside. Who can show it has read the letter.
        var key:Data? }
    private static func words(_ id:String,_ from:MeshAddress,_ address:MeshAddress,_ card:MeshCard,_ body:Data,_ dig:Data?) -> Data { MeshCode.hash(info,Data(id.utf8),Data(from.utf8),Data(address.utf8),Data(card.name.utf8),body,dig ?? Data()) }
    static func close(_ body:Data,id:String,to address:MeshAddress,box:Data,card:MeshCard,keys:MeshKeys,dig:Dig? = nil,key:Data? = nil) throws -> Data {
        let dig = dig.map { MeshCode.pack($0) }
        let inner = Inner(card:card,body:body,proof:try keys.me.prove(words(id,keys.now.address,address,card,body,dig)),dig:dig,key:key)
        var sender = try HPKE.Sender(recipientKey:XWingMLKEM768X25519.PublicKey(rawRepresentation:box),ciphersuite:suite,info:info)
        let text = try sender.seal(MeshCode.pack(inner),authenticating:Data((id + address).utf8))
        return MeshCode.pack(Outer(key:sender.encapsulatedKey,text:text))
    }
    static func open(_ data:Data,id:String,from:MeshAddress,to address:MeshAddress,keys:MeshKeys) throws -> Inner {
        guard let turn = keys.turns.first(where:{ $0.address == address }), let outer = MeshCode.open(Outer.self,data) else { throw MeshFault.broken }
        var reader = try HPKE.Recipient(privateKey:turn.box,ciphersuite:suite,info:info,encapsulatedKey:outer.key)
        guard let inner = MeshCode.open(Inner.self,try reader.open(outer.text,authenticating:Data((id + address).utf8))),
              inner.proof?.holds(inner.card.key,words(id,from,address,inner.card,inner.body,inner.dig)) == true else { throw MeshFault.broken }
        return inner
    }
}
