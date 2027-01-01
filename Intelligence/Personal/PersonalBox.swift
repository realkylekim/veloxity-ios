import CryptoKit
import Foundation
import Security

/// Encrypted files that stay on this device. The key never leaves the keychain, is not synced and is not in backups.
struct PersonalBox:Sendable {
    enum Fault:Error { case locked, damaged }
    let folder:URL
    private let key:@Sendable (Bool) throws -> SymmetricKey

    static let shared = PersonalBox(folder:URL.applicationSupportDirectory.appending(path:"Personal",directoryHint:.isDirectory))
    init(folder:URL,key:(@Sendable (Bool) throws -> SymmetricKey)? = nil) { self.folder = folder; self.key = key ?? Self.stored }

    private static func stored(_ create:Bool) throws -> SymmetricKey {
        let query:[String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:(Bundle.main.bundleIdentifier ?? "Veloxity") + ".personal",
                                  kSecAttrAccount as String:"box-v1",kSecAttrSynchronizable as String:false]
        var result:CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String:true]) { _,new in new } as CFDictionary,&result)
        if status == errSecSuccess, let bytes = result as? Data, bytes.count == 32 { return SymmetricKey(data:bytes) }
        guard create, status == errSecItemNotFound else { throw Fault.locked }
        let key = SymmetricKey(size:.bits256)
        var record = query
        // Indexing may finish while the phone is locked and charging.
        record[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        record[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        guard SecItemAdd(record as CFDictionary,nil) == errSecSuccess else { throw Fault.locked }
        return key
    }

    func write<T:Encodable>(_ value:T,_ name:String) throws {
        var place = folder
        try FileManager.default.createDirectory(at:place,withIntermediateDirectories:true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try place.setResourceValues(flags)
        let coder = PropertyListEncoder()
        coder.outputFormat = .binary
        guard let sealed = try AES.GCM.seal(coder.encode(value),using:key(true),authenticating:Data(name.utf8)).combined else { throw Fault.damaged }
        try sealed.write(to:folder.appending(path:name),options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }
    func read<T:Decodable>(_ type:T.Type,_ name:String) throws -> T? {
        let file = folder.appending(path:name)
        guard FileManager.default.fileExists(atPath:file.path) else { return nil }
        let open = try AES.GCM.open(.init(combined:Data(contentsOf:file)),using:key(false),authenticating:Data(name.utf8))
        return try PropertyListDecoder().decode(type,from:open)
    }
    func names(_ prefix:String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath:folder.path)) ?? []).filter { $0.hasPrefix(prefix) }.sorted()
    }
    func remove(_ prefix:String) { for name in names(prefix) { try? FileManager.default.removeItem(at:folder.appending(path:name)) } }
    func size(_ prefix:String = "") -> Int {
        names(prefix).reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath:folder.appending(path:$1).path)[.size] as? Int) ?? 0) }
    }
    /// Removes the files and the key, so nothing that was copied elsewhere can be opened.
    func destroy() {
        try? FileManager.default.removeItem(at:folder)
        SecItemDelete([kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:(Bundle.main.bundleIdentifier ?? "Veloxity") + ".personal",
                       kSecAttrAccount as String:"box-v1"] as CFDictionary)
    }
}
