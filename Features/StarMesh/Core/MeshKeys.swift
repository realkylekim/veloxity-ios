import CryptoKit
import Foundation
import Security

/// Where the keys of this device rest. Tests keep them in memory.
protocol MeshVault:Sendable { func read(_ name:String) -> Data?; func write(_ name:String,_ data:Data?) }
struct MeshKeychain:MeshVault {
    /// The tunnel of the gateway stands for the same person, so it reads the same key.
    static let group = "group.si.veloxity.chat.starmesh"
    private func match(_ name:String) -> [String:Any] { [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"si.veloxity.starmesh.v2",kSecAttrAccount as String:name,kSecAttrSynchronizable as String:false,kSecAttrAccessGroup as String:Self.group] }
    func read(_ name:String) -> Data? {
        var ask = match(name), value:CFTypeRef?
        ask[kSecReturnData as String] = true
        return SecItemCopyMatching(ask as CFDictionary,&value) == errSecSuccess ? value as? Data : nil
    }
    func write(_ name:String,_ data:Data?) {
        guard let data else { SecItemDelete(match(name) as CFDictionary); return }
        let set = [kSecValueData as String:data,kSecAttrAccessible as String:kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] as [String:Any]
        if SecItemUpdate(match(name) as CFDictionary,set as CFDictionary) == errSecItemNotFound { SecItemAdd(match(name).merging(set) { $1 } as CFDictionary,nil) }
    }
}

typealias MeshAddress = String
typealias MeshPersonID = String

/// Binary property lists carry bytes as they are, and every type here already knows how to become one.
enum MeshCode {
    static func pack<T:Encodable>(_ value:T) -> Data { let coder = PropertyListEncoder(); coder.outputFormat = .binary; return (try? coder.encode([value])) ?? Data() }
    static func open<T:Decodable>(_ type:T.Type,_ data:Data) -> T? { (try? PropertyListDecoder().decode([T].self,from:data))?.first }
    static func hash(_ parts:Data...) -> Data {
        var hash = SHA256()
        for part in parts { withUnsafeBytes(of:UInt64(part.count).littleEndian) { hash.update(bufferPointer:$0) }; hash.update(data:part) }
        return Data(hash.finalize())
    }
    static func name(_ key:Data) -> String { hash(Data("starmesh name".utf8),key).prefix(16).hex }
    static func random(_ count:Int) -> Data { var data = Data(count:count); _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault,count,$0.baseAddress!) }; return data }
}
extension Data {
    var hex:String { map { String(format:"%02x",$0) }.joined() }
    init?(hex:String) {
        guard hex.count % 2 == 0 else { return nil }
        var out = Data(capacity:hex.count/2), at = hex.startIndex
        while at < hex.endIndex { let next = hex.index(at,offsetBy:2); guard let byte = UInt8(hex[at..<next],radix:16) else { return nil }; out.append(byte); at = next }
        self = out
    }
}

/// Who someone is: a name they chose and a key nobody else has. There is no register of these anywhere.
struct MeshCard:Codable,Equatable,Sendable {
    var name:String
    /// Stands for both public keys of the person, the classical one and the one that holds against a quantum computer.
    let key:Data
    var id:MeshPersonID { MeshCode.name(key) }
    /// Compared by two people in person: the same sixty digits on both screens mean nobody is in between.
    static func digits(_ a:Data,_ b:Data) -> String {
        let both = [a,b].sorted { $0.lexicographicallyPrecedes($1) }
        var seed = MeshCode.hash(Data("starmesh digits".utf8),both[0],both[1])
        for _ in 0..<2000 { seed = MeshCode.hash(seed,both[0],both[1]) }
        let more = MeshCode.hash(seed)
        return stride(from:0,to:60,by:5).map { at in String(format:"%05d",(Data(seed + more)[at..<at+5].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }) % 100_000) }.joined(separator:" ")
    }
}

/// The keys of this device. The person's key stays. What the network sees is changed every day.
struct MeshKeys:Sendable {
    let me:MeshSigner
    private(set) var turns:[Turn]
    struct Turn:Sendable {
        let sign:MeshSigner, box:XWingMLKEM768X25519.PrivateKey, made:Date
        let open:Data, address:MeshAddress
        init(_ sign:MeshSigner,_ box:XWingMLKEM768X25519.PrivateKey,_ made:Date) { self.sign = sign; self.box = box; self.made = made; open = box.publicKey.rawRepresentation; address = MeshPassport.address(sign.keys,open) }
    }
    private struct Kept:Codable { var sign:Data, box:Data, made:Date }
    static let day:TimeInterval = 86_400, keep:TimeInterval = 8 * 86_400
    private let vault:any MeshVault, shelf:String

    /// The tunnel runs beside the app and has addresses of its own, for the same person.
    init(_ vault:any MeshVault,part:String = "",now:Date = Date()) {
        self.vault = vault; shelf = "turns 2" + part
        if let key = vault.read("me 2").flatMap(MeshSigner.init(raw:)) { me = key }
        else { me = MeshSigner(); vault.write("me 2",me.raw) }
        turns = (vault.read(shelf).flatMap { MeshCode.open([Kept].self,$0) } ?? []).compactMap { kept in
            guard let sign = MeshSigner(raw:kept.sign), let box = try? XWingMLKEM768X25519.PrivateKey(seedRepresentation:kept.box,publicKey:nil) else { return nil }
            return Turn(sign,box,kept.made)
        }
        turn(now)
    }
    var now:Turn { turns[0] }
    /// A new address when the old one is a day old. Letters to the last ones can still be opened for eight days, as long as one can be on its way.
    @discardableResult mutating func turn(_ date:Date = Date(),force:Bool = false) -> Bool {
        let old = turns.first.map { date.timeIntervalSince($0.made) >= Self.day } ?? true
        guard old || force else { return false }
        // Asked for by hand, the new address has no tie to the old one.
        turns = [Turn(MeshSigner(),try! XWingMLKEM768X25519.PrivateKey(),date)] + (force ? [] : turns.filter { date.timeIntervalSince($0.made) < Self.keep })
        vault.write(shelf,MeshCode.pack(turns.map { Kept(sign:$0.sign.raw,box:$0.box.seedRepresentation,made:$0.made) }))
        return true
    }
    func card(_ name:String) -> MeshCard { MeshCard(name:String(name.prefix(32)),key:me.name) }
}

enum MeshFault:Error { case broken, closed, unreachable, refused, full, tooLarge }

struct MeshSum { private var hash = SHA256(); mutating func add(_ data:Data) { hash.update(data:data) }; var hex:String { Data(hash.finalize()).hex } }
