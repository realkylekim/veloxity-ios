import Foundation
import Clibsodium
import CryptoKit
import LocalAuthentication
import Security

/// Private VLV1 container. 4-byte magic, 16-byte salt, 60-byte wrapped key,
/// then one authenticated binary plist. Both GCM boxes include random nonces.
/// Credentials and header replacements are verified before the single atomic write.
final class LocalVault {
    struct Item: Codable {
        let name: String
        var bytes: Data

        /// External volumes may carry directory prefixes. Never interpret a
        /// volume-provided path as a relative destination in the Files folder.
        func exportURL(in folder: URL) throws -> URL {
            let parts = name.split(separator:"/",omittingEmptySubsequences:false)
            guard folder.isFileURL, let leaf = parts.last, !leaf.hasPrefix("."), leaf.utf8.count <= 255,
                  parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  !name.contains("\\"), !name.contains(":"),
                  name.rangeOfCharacter(from:.controlCharacters) == nil else { throw Issue.invalid }
            return folder.appending(component:String(leaf),directoryHint:.notDirectory)
        }
    }
    enum Issue: Error { case invalid, readOnly, tooLarge, unavailable, stale }
    static let capacity = 32 * 1024 * 1024
    static let headerLength = 80
    static let magic = Data("VLV1".utf8)
    static let folder = URL.applicationSupportDirectory.appending(path:"OfflineVault",directoryHint:.isDirectory)
    let folder: URL
    var file: URL { folder.appending(path:"Local.vlv") }
    var biometric: URL { folder.appending(path:"Device.key") }
    var exists: Bool { FileManager.default.fileExists(atPath:file.path) }
    var enrolled: Bool { FileManager.default.fileExists(atPath:biometric.path) }
    private var key: SymmetricKey?
    private var revision: SHA256.Digest?
    private(set) var items = [Item]()
    private(set) var readOnly = true
    private(set) var external = false
    var mounted: Bool { key != nil || external }

    /// VeraCrypt files never enter the VLV1 persistence or biometric paths.
    func mountExternal(_ entries:[Item]) throws {
        guard !mounted, entries.reduce(0,{ $0 + $1.bytes.count }) <= Self.capacity else { throw Issue.invalid }
        items = entries
        external = true
        readOnly = true
    }
    init(folder: URL = LocalVault.folder) { self.folder = folder }
    deinit { lock() }

    func lock() {
        key = nil
        external = false
        revision = nil
        readOnly = true
        for i in items.indices { items[i].bytes.wipeVaultBytes() }
        items.removeAll()
    }

    // PIM is a private work factor for this format. No parameter lowers the floor.
    static func derive(_ password: String, pim: Int, keyfile: Data?, salt: Data) throws -> SymmetricKey {
        guard sodium_init() >= 0, salt.count == 16, (1...10).contains(pim),
              (16...1024).contains(password.utf8.count), keyfile == nil || keyfile?.count == 64 else { throw Issue.invalid }
        var input = Data(password.utf8)
        defer { input.wipeVaultBytes() }
        var result = Data(count:32)
        defer { result.wipeVaultBytes() }
        let status = result.withUnsafeMutableBytes { output in
            input.withUnsafeBytes { pass in
                salt.withUnsafeBytes { saltBytes in
                    crypto_pwhash(output.bindMemory(to:UInt8.self).baseAddress!,32,
                                  pass.bindMemory(to:CChar.self).baseAddress!,UInt64(pass.count),
                                  saltBytes.bindMemory(to:UInt8.self).baseAddress!,UInt64(3 * pim),
                                  256 * 1024 * 1024,crypto_pwhash_alg_argon2id13())
                }
            }
        }
        guard status == 0 else { throw Issue.unavailable }
        return HKDF<SHA512>.deriveKey(inputKeyMaterial:SymmetricKey(data:result),salt:keyfile ?? Data(),
                                       info:Data("Veloxity/local-vault/wrapping/v1".utf8), outputByteCount:32)
    }

    static func read(_ url: URL, limit: Int = capacity + 128) throws -> Data {
        guard try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true else { throw Issue.invalid }
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard size <= limit else { throw Issue.tooLarge }
        try handle.seek(toOffset:0)
        let data = try handle.read(upToCount:limit+1) ?? Data()
        guard data.count == size else { throw Issue.invalid }
        return data
    }

    static func salt(_ header: Data) throws -> Data {
        guard header.count == headerLength, header.starts(with:magic) else { throw Issue.invalid }
        return header.subdata(in:4..<20)
    }

    private func current() throws -> Data {
        let data = try Self.read(file)
        guard let revision, revision == SHA256.hash(data:data) else { throw Issue.stale }
        return data
    }

    private func persist(_ data: Data) throws {
        var root = folder
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,
                                                attributes:[.protectionKey:FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        try data.write(to:file,options:[.atomic,.completeFileProtection])
        revision = SHA256.hash(data:data)
    }

    private func encode(_ entries:[Item], key:SymmetricKey, header:Data) throws -> Data {
        guard entries.count <= 512, entries.reduce(0,{ $0 + $1.bytes.count }) <= Self.capacity else { throw Issue.tooLarge }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var plain = try encoder.encode(entries)
        defer { plain.wipeVaultBytes() }
        guard plain.count <= Self.capacity else { throw Issue.tooLarge }
        guard let payload = try AES.GCM.seal(plain,using:key,authenticating:header).combined else { throw Issue.invalid }
        return header + payload
    }

    /// Rotate the data key too, so old header backups cannot decrypt later writes.
    func setPassword(wrapping: SymmetricKey, salt: Data) throws {
        guard salt.count == 16 else { throw Issue.invalid }
        if mounted {
            guard !readOnly else { throw Issue.readOnly }
            _ = try current()
        } else if exists { throw Issue.stale }
        let newKey = SymmetricKey(size:.bits256)
        var raw = newKey.withUnsafeBytes { Data($0) }
        defer { raw.wipeVaultBytes() }
        let prefix = Self.magic + salt
        guard let wrapped = try AES.GCM.seal(raw,using:wrapping,authenticating:prefix).combined else { throw Issue.invalid }
        let data = try encode(items,key:newKey,header:prefix + wrapped)
        if enrolled { try disableBiometrics() }
        try persist(data)
        key = newKey
        readOnly = false
    }

    func mount(wrapping: SymmetricKey, readOnly: Bool, restore: Data? = nil, importing: Data? = nil) throws {
        guard !mounted, !(restore != nil && (readOnly || importing != nil)), importing == nil || !exists else { throw Issue.invalid }
        let stored = try importing ?? Self.read(file)
        let header = restore ?? Data(stored.prefix(Self.headerLength))
        _ = try Self.salt(header)
        var raw = try AES.GCM.open(.init(combined:header.dropFirst(20)),using:wrapping,authenticating:header.prefix(20))
        defer { raw.wipeVaultBytes() }
        let candidate = SymmetricKey(data:raw)
        let data = header + stored.dropFirst(Self.headerLength)
        try mount(data,key:candidate,readOnly:readOnly,save:restore != nil || importing != nil)
    }

    private func mount(_ data:Data,key:SymmetricKey,readOnly:Bool,save:Bool) throws {
        guard !mounted, data.count <= Self.capacity + 128 else { throw Issue.invalid }
        var plain = try AES.GCM.open(.init(combined:data.dropFirst(Self.headerLength)),using:key,
                                     authenticating:data.prefix(Self.headerLength))
        defer { plain.wipeVaultBytes() }
        let entries = try PropertyListDecoder().decode([Item].self,from:plain)
        guard entries.count <= 512, entries.allSatisfy({ !$0.name.isEmpty && !$0.name.contains("/") &&
            $0.name != "." && $0.name != ".." && !$0.name.contains("\0") }) else { throw Issue.invalid }
        if save {
            if enrolled { try disableBiometrics() }
            try persist(data)
        }
        self.key = key
        self.readOnly = readOnly
        self.items = entries
        revision = SHA256.hash(data:data)
    }

    private func replace(_ entries:[Item]) throws {
        guard let key, !readOnly else { throw Issue.readOnly }
        let header = Data(try current().prefix(Self.headerLength))
        try persist(encode(entries,key:key,header:header))
        items = entries
    }

    func add(_ item:Item) throws {
        guard !item.name.isEmpty, !item.name.contains("/"), !item.name.contains("\0"),
              item.name != ".", item.name != ".." else { throw Issue.invalid }
        try replace(items + [item])
    }
    func remove(_ index:Int) throws {
        guard items.indices.contains(index) else { throw Issue.invalid }
        var updated = items
        updated.remove(at:index)
        try replace(updated)
    }
    func backup(headerOnly:Bool) throws -> Data {
        let data = try current()
        return headerOnly ? Data(data.prefix(Self.headerLength)) : data
    }
}

// Keychain keeps a non-exportable Secure Enclave private key. The device blob
// is separate from portable backups. Changing biometrics invalidates the key.
extension LocalVault {
    private static let tag = Data("xythera.chat.local-vault.v1".utf8)
    private static let algorithm = SecKeyAlgorithm.eciesEncryptionCofactorX963SHA256AESGCM
    private static var query:[CFString:Any] {
        [kSecClass:kSecClassKey,kSecAttrKeyType:kSecAttrKeyTypeECSECPrimeRandom,
         kSecAttrKeyClass:kSecAttrKeyClassPrivate,kSecAttrApplicationTag:tag]
    }

    func disableBiometrics() throws {
        guard !readOnly || !mounted else { throw Issue.readOnly }
        let result = SecItemDelete(Self.query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw Issue.unavailable }
        if enrolled { try FileManager.default.removeItem(at:biometric) }
    }

    func enableBiometrics() throws {
        guard let key, !readOnly, SecureEnclave.isAvailable,
              LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:nil),
              let access = SecAccessControlCreateWithFlags(nil,kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                           [.biometryCurrentSet,.privateKeyUsage],nil) else { throw Issue.unavailable }
        _ = try current()
        try disableBiometrics()
        let privateAttrs:[CFString:Any] = [kSecAttrIsPermanent:true,kSecAttrApplicationTag:Self.tag,kSecAttrAccessControl:access]
        let attrs:[CFString:Any] = [kSecAttrKeyType:kSecAttrKeyTypeECSECPrimeRandom,kSecAttrKeySizeInBits:256,
                                    kSecAttrTokenID:kSecAttrTokenIDSecureEnclave,kSecPrivateKeyAttrs:privateAttrs]
        do {
            guard let privateKey = SecKeyCreateRandomKey(attrs as CFDictionary,nil),
                  let publicKey = SecKeyCopyPublicKey(privateKey) else { throw Issue.unavailable }
            var raw = key.withUnsafeBytes { Data($0) }
            defer { raw.wipeVaultBytes() }
            guard let wrapped = SecKeyCreateEncryptedData(publicKey,Self.algorithm,raw as CFData,nil) else { throw Issue.unavailable }
            try (wrapped as Data).write(to:biometric,options:[.atomic,.completeFileProtection])
        } catch {
            try? disableBiometrics()
            throw error
        }
    }

    static func deviceKey(blob:Data,context:LAContext) throws -> SymmetricKey {
        var query = Self.query
        query[kSecReturnRef] = true
        query[kSecUseAuthenticationContext] = context
        var result:CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary,&result) == errSecSuccess, let result,
              let plain = SecKeyCreateDecryptedData(result as! SecKey,algorithm,blob as CFData,nil) else { throw Issue.unavailable }
        var raw = plain as Data
        defer { raw.wipeVaultBytes() }
        guard raw.count == 32 else { throw Issue.invalid }
        return SymmetricKey(data:raw)
    }

    func mountDevice(_ key:SymmetricKey, readOnly:Bool) throws {
        try mount(Self.read(file),key:key,readOnly:readOnly,save:false)
    }
}

extension Data {
    mutating func wipeVaultBytes() {
        withUnsafeMutableBytes { if let ptr = $0.baseAddress { sodium_memzero(ptr,$0.count) } }
        removeAll(keepingCapacity:false)
    }
}

enum VeraVolume {
    private final class Inbox {
        var items = [LocalVault.Item]()
        var names = Set<String>()
        deinit { for i in items.indices { items[i].bytes.wipeVaultBytes() } }
    }
    static func read(url:URL,password:String,pim:Int) throws -> [LocalVault.Item] {
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        let inbox = Inbox()
        var bytes = Data(password.utf8)
        defer { bytes.wipeVaultBytes() }
        guard (0...2048).contains(pim), (1...128).contains(bytes.count) else { throw LocalVault.Issue.invalid }
        let result = bytes.withUnsafeBytes { buffer in
            VXReadVolume(handle.fileDescriptor,buffer.bindMemory(to:UInt8.self).baseAddress,buffer.count,
                         Int32(pim),Unmanaged.passUnretained(inbox).toOpaque()) { raw,chars,count,data,n in
                guard let raw,let chars,!Task.isCancelled else { return 0 }
                let inbox = Unmanaged<Inbox>.fromOpaque(raw).takeUnretainedValue()
                let name = String(decoding:UnsafeBufferPointer(start:chars,count:count),as:UTF16.self)
                guard !name.isEmpty, !name.contains("\u{FFFD}"), inbox.names.insert(name).inserted,
                      name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return 0 }
                inbox.items.append(.init(name:name,bytes:data.map { Data(bytes:$0,count:n) } ?? Data()))
                return 1
            }
        }
        guard result == 1 else { throw LocalVault.Issue.invalid }
        let entries = inbox.items
        inbox.items = []
        return entries
    }
}
