import Foundation
import Security
import CryptoKit

extension AISecret: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description:String { "AISecret(••••)" }
    var debugDescription:String { description }
    var customMirror:Mirror { Mirror(self,children:[:]) }
}

protocol AIVaultStore:Sendable {
    func read(_ provider:UUID) throws -> [AISecret]
    func write(_ accounts:[AISecret],for provider:UUID) throws
}

struct AIKeychainStore:AIVaultStore {
    var service = "si.veloxity.ai.vault.v1"
    private func query(_ id:UUID) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:service,
         kSecAttrAccount as String:id.uuidString,
         kSecAttrSynchronizable as String:false,
         kSecUseDataProtectionKeychain as String:true]
    }
    func read(_ provider:UUID) throws -> [AISecret] {
        var q = query(provider), result:CFTypeRef?
        q[kSecReturnData as String] = true
        let status = SecItemCopyMatching(q as CFDictionary,&result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = result as? Data,
              let keys = try? JSONDecoder().decode([AISecret].self,from:data)
        else { throw AIFault(.credentials,"Cannot read keychain.") }
        return keys
    }
    func write(_ accounts:[AISecret],for provider:UUID) throws {
        let q = query(provider)
        var status:OSStatus
        if accounts.isEmpty {
            status = SecItemDelete(q as CFDictionary)
            if status == errSecItemNotFound { return }
        } else {
            let update:[String:Any] = [
                kSecValueData as String:try JSONEncoder().encode(accounts),
                kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            ]
            status = SecItemUpdate(q as CFDictionary,update as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(q.merging(update) { $1 } as CFDictionary,nil)
            }
        }
        guard status == errSecSuccess else { throw AIFault(.credentials,"Cannot update keychain.") }
    }
}

final class AIVault:@unchecked Sendable {
    private let store:any AIVaultStore
    private let lock = NSLock()
    init(_ store:any AIVaultStore = AIKeychainStore()) { self.store = store }
    func accounts(_ id:UUID) throws -> [AISecret] { try lock.withLock { try store.read(id) } }
    func replace(_ id:UUID,with keys:[AISecret]) throws {
        try lock.withLock {
            guard Set(keys.map(\.id)).count == keys.count else { throw AIFault(.setup,"Duplicate account.") }
            try store.write(keys,for:id)
        }
    }
    func update(_ id:UUID,_ change:(inout [AISecret])->Void) throws {
        try lock.withLock {
            var keys = try store.read(id)
            change(&keys)
            guard Set(keys.map(\.id)).count == keys.count else { throw AIFault(.setup,"Duplicate account.") }
            try store.write(keys,for:id)
        }
    }
}

extension AIVault:ShieldKeyStore {
    // Keep key creation under the same lock as account updates. A second session must see the winner.
    private static let shieldID = UUID(uuid:(46,33,199,155,93,220,74,152,143,214,4,42,85,93,205,111))
    private static let shieldLock = NSLock()
    private var shieldStore:any AIVaultStore {
        // A provider ID must never select the encryption key as an API account.
        store is AIKeychainStore ? AIKeychainStore(service:"si.veloxity.shield.v1") : store
    }
    func shieldKey() throws -> SymmetricKey {
        try Self.shieldLock.withLock {
            let accounts = try shieldStore.read(Self.shieldID)
            if accounts.isEmpty {
                let fresh = SymmetricKey(size:.bits256)
                let data = fresh.withUnsafeBytes { Data($0) }
                try shieldStore.write([AISecret(key:data.base64EncodedString())],for:Self.shieldID)
                return fresh
            }
            guard let bytes = accounts.first.flatMap({ Data(base64Encoded:$0.key) }), bytes.count == 32 else {
                throw AIFault(.credentials,"Shield key unavailable.")
            }
            return SymmetricKey(data:bytes)
        }
    }
    func eraseShieldKey() throws { try Self.shieldLock.withLock { try shieldStore.write([],for:Self.shieldID) } }
}

typealias AIClock = @Sendable () -> Date

actor AIKeyRing {
    let vault:AIVault
    private let now:AIClock
    private let cooldown:Double
    private var paused:[UUID:[UUID:Date]] = [:]
    init(_ vault:AIVault,cooldown:Double = 60,now:@escaping AIClock = { Date() }) {
        self.vault = vault; self.now = now; self.cooldown = cooldown
    }
    func next(_ provider:AIProvider,excluding:Set<UUID> = []) throws -> AISecret {
        let time = now()
        if provider.auth == .none { return AISecret() }
        for key in try vault.accounts(provider.id) where key.isOn && !excluding.contains(key.id) {
            if let until = paused[provider.id]?[key.id], until > time { continue }
            if let expires = key.expires, expires <= time, key.refresh == nil { continue }
            return key
        }
        throw AIFault(.credentials,"No available account.")
    }
    @discardableResult
    func failed(_ key:AISecret,for provider:AIProvider,fault:AIFault) -> Bool {
        guard provider.auth != .none, fault.kind == .credentials || fault.status == 429 || fault.status == 402 || fault.kind == .busy else { return false }
        paused[provider.id,default:[:]][key.id] = now().addingTimeInterval(max(cooldown,fault.wait ?? 0))
        return true
    }
}

struct AIFile:Sendable {
    let url:URL
    static var root:URL { URL.applicationSupportDirectory.appending(path:"Veloxity/AI",directoryHint:.isDirectory) }
    init(_ folder:URL,_ name:String) throws {
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,
                                               attributes:[.posixPermissions:0o700])
        url = folder.appendingPathComponent(name)
    }
    private struct Envelope<T:Codable>:Codable { var version = 1; var data:T }
    func save<T:Codable>(_ value:T) throws {
        let data = try JSONEncoder().encode(Envelope(data:value))
        #if os(iOS)
        try data.write(to:url,options:[.atomic,.completeFileProtection])
        #else
        try data.write(to:url,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
        #endif
    }
    func load<T:Codable>(_ empty:T) throws -> T {
        guard FileManager.default.fileExists(atPath:url.path) else { return empty }
        let data = try Data(contentsOf:url)
        guard let value = try? JSONDecoder().decode(Envelope<T>.self,from:data), value.version == 1 else {
            try quarantine()
            return empty
        }
        return value.data
    }
    func quarantine() throws {
        try FileManager.default.moveItem(at:url,to:url.appendingPathExtension("broken-" + UUID().uuidString))
    }
}
