import Foundation
import CryptoKit

protocol ShieldKeyStore:Sendable {
    func shieldKey() throws -> SymmetricKey
    func eraseShieldKey() throws
}
private enum ShieldCipher {
    static func save<T:Codable>(_ value:T,_ file:AIFile,_ key:SymmetricKey) throws {
        let data = try JSONEncoder().encode(value)
        let box = try AES.GCM.seal(data,using:key,authenticating:Data(file.url.lastPathComponent.utf8))
        guard let combined = box.combined else { throw AIFault(.shielded,"Cannot save mapping.") }
        try file.save(combined)
    }
    static func load<T:Codable>(_ file:AIFile,_ key:SymmetricKey) throws -> T {
        let box = try AES.GCM.SealedBox(combined:file.load(Data()))
        let raw = try AES.GCM.open(box,using:key,authenticating:Data(file.url.lastPathComponent.utf8))
        return try JSONDecoder().decode(T.self,from:raw)
    }
}

final class ShieldBook:@unchecked Sendable {
    private let file:AIFile, store:any ShieldKeyStore, lock = NSLock()
    private var settings:ShieldSettings
    init(folder:URL,store:any ShieldKeyStore) throws {
        self.store = store; file = try AIFile(folder,"shield.json")
        if FileManager.default.fileExists(atPath:file.url.path) {
            settings = try ShieldCipher.load(file,store.shieldKey())
        } else { settings = ShieldSettings() }
    }
    var snapshot:ShieldSettings { lock.withLock { settings } }
    func change(_ edit:(inout ShieldSettings)->Void) throws {
        try lock.withLock {
            var next = settings; edit(&next)
            try ShieldCipher.save(next,file,store.shieldKey()); settings = next
        }
    }
    fileprivate func erase() throws {
        try lock.withLock {
            if FileManager.default.fileExists(atPath:file.url.path) { try FileManager.default.removeItem(at:file.url) }
            try store.eraseShieldKey(); settings = ShieldSettings()
        }
    }
}

actor ShieldVault {
    private struct Record:Codable,Sendable {
        var conversation:UUID?, dot:UUID?, provider:UUID, used:Date
        var mapping = ShieldSession.Mapping(), receipts:[ShieldReceipt] = []
        var scope:ShieldScope { .init(conversation:conversation,dot:dot,provider:provider) }
        var counts:[ShieldKind:Int] { mapping.entries.values.reduce(into:[:]) { $0[$1.kind,default:0] += 1 } }
    }
    private let folder:URL, store:any ShieldKeyStore, now:AIClock
    nonisolated let book:ShieldBook
    private var memory:[ShieldScope:Record] = [:]
    init(folder:URL,store:any ShieldKeyStore = AIVault(),now:@escaping AIClock = { Date() }) throws {
        self.folder = folder.appendingPathComponent("Shield",isDirectory:true)
        self.store = store; self.now = now
        book = try ShieldBook(folder:folder,store:store)
    }
    private func name(_ scope:ShieldScope,_ key:SymmetricKey) -> String {
        let id = [scope.provider.uuidString,scope.dot?.uuidString ?? "-",scope.conversation?.uuidString ?? "-"].joined(separator:"/")
        return HMAC<SHA256>.authenticationCode(for:Data(id.utf8),using:key).map { String(format:"%02x",$0) }.joined()+".box"
    }
    private func expired(_ record:Record) -> Bool {
        now().timeIntervalSince(record.used) >= Double(max(0,book.snapshot.days))*86400
    }
    private func read(_ file:AIFile,_ key:SymmetricKey) throws -> Record? {
        guard FileManager.default.fileExists(atPath:file.url.path) else { return nil }
        do {
            let record:Record = try ShieldCipher.load(file,key)
            if name(record.scope,key) == file.url.lastPathComponent && !expired(record) { return record }
        } catch let error as CocoaError where error.code == .fileReadNoPermission { throw error }
        catch { }
        try? FileManager.default.removeItem(at:file.url)
        return nil
    }
    // No suspension between lookup, substitution and commit. User prompts run outside the actor.
    func cover(_ input:AIRequest,scope:ShieldScope,session:ShieldSession,embedding:Bool = false) throws -> (AIRequest,ShieldSession) {
        var s = session
        if scope.conversation == nil && !embedding { return (s.cover(input),s) }
        let key = scope.fleeting ? nil : try store.shieldKey()
        let file = try key.map { try AIFile(folder,name(scope,$0)) }
        var existing = memory[scope]
        if let key, let file { existing = try read(file,key) }
        var record = Record(conversation:scope.conversation,dot:scope.dot,provider:scope.provider,used:now())
        if let existing, !expired(existing) { record = existing }
        s.mapping = record.mapping
        let request = s.cover(input)
        record.mapping = s.mapping; record.used = now()
        if let key, let file { try ShieldCipher.save(record,file,key) }
        else { memory[scope] = record }
        return (request,s)
    }
    private func records() throws -> [ShieldScope:Record] {
        memory = memory.filter { !expired($0.value) }
        var all = memory
        guard FileManager.default.fileExists(atPath:folder.path) else { return all }
        let key = try store.shieldKey()
        for url in try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) where url.pathExtension == "box" {
            if let r = try read(AIFile(folder,url.lastPathComponent),key) { all[r.scope] = r }
        }
        return all
    }
    func record(_ receipt:ShieldReceipt,scope:ShieldScope) throws {
        guard let conversation = scope.conversation else { return }
        var all = try records().filter { $0.key.conversation == conversation && $0.key.fleeting == scope.fleeting }
        guard all[scope] != nil else { return }
        all[scope]?.receipts.append(receipt)
        let retained = Set(all.values.flatMap(\.receipts).sorted { $0.date > $1.date }.prefix(20).map(\.id))
        for (k,var r) in all {
            r.receipts.removeAll { !retained.contains($0.id) }
            if k.fleeting { memory[k] = r }
            else {
                let key = try store.shieldKey()
                try ShieldCipher.save(r,AIFile(folder,name(k,key)),key)
            }
        }
    }
    func receipts(conversation:UUID) -> [ShieldReceipt] {
        let all = (try? records()) ?? [:]
        return Array(all.filter { $0.key.conversation == conversation }.values.flatMap(\.receipts).sorted { $0.date > $1.date }.prefix(20))
    }
    func summary() -> [(scope:ShieldScope,counts:[ShieldKind:Int],used:Date)] {
        ((try? records()) ?? [:]).map { ($0.key,$0.value.counts,$0.value.used) }.sorted { $0.2 > $1.2 }
    }
    func end(_ conversation:UUID) { memory = memory.filter { $0.key.conversation != conversation } }
    private func drop(_ matches:(ShieldScope)->Bool) throws {
        for scope in try records().keys where matches(scope) {
            if scope.fleeting { memory.removeValue(forKey:scope) }
            else { try FileManager.default.removeItem(at:folder.appendingPathComponent(name(scope,try store.shieldKey()))) }
        }
    }
    func forget(conversation:UUID) throws { try drop { $0.conversation == conversation } }
    func forget(provider:UUID) throws { try drop { $0.provider == provider } }
    func clear() throws {
        memory = [:]
        try book.erase()
        if FileManager.default.fileExists(atPath:folder.path) { try FileManager.default.removeItem(at:folder) }
    }
}
