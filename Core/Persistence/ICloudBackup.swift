import Foundation
import CryptoKit
import Security

/// Each installation owns a separate snapshot in the app's private ubiquity
/// container. A fresh installation must never overwrite another device's data.
struct ICloudBackup: @unchecked Sendable {
    enum Issue: Error {
        case unavailable, keychain, downloading, missing, invalid, empty
        var message:String {
            switch self {
            case .unavailable: return L10n.string("common.icloud_backup.check_icloud_drive_in_settings", table: .common)
            case .keychain: return L10n.string("common.icloud_backup.check_icloud_keychain_and_retry", table: .common)
            case .downloading: return L10n.string("common.icloud_backup.downloading_from_icloud_retry_shortly", table: .common)
            case .missing: return L10n.string("common.icloud_backup.no_icloud_backup_found", table: .common)
            case .empty: return L10n.string("common.icloud_backup.nothing_to_back_up_yet", table: .common)
            case .invalid: return L10n.string("common.icloud_backup.couldn_t_verify_this_backup", table: .common)
            }
        }
    }
    private static let queue = DispatchQueue(label:"xythera.chat.icloud",qos:.utility)
    private static var pending = [URL:DispatchWorkItem]()
    private let folder:URL
    private let eligible:Bool
    private let defaults:UserDefaults
    private var scope:String { folder.lastPathComponent }
    private var prefix:String { "backup.icloud." + scope + "." }

    init(folder:URL,eligible:Bool,defaults:UserDefaults = .standard) {
        self.folder = folder
        self.eligible = eligible
        self.defaults = defaults
    }

    static var production:Bool {
        let process = ProcessInfo.processInfo
        return NSClassFromString("XCTestCase") == nil &&
            process.environment["XCTestConfigurationFilePath"] == nil &&
            process.environment["VELOXITY_LOCAL_PORT"] == nil &&
            !process.arguments.contains("-welcomeCompleted")
    }

    // Pin consent to the first Apple Account used for this local archive.
    // Switching identities requires explicit re-enablement, including for guests.
    private var identity:Data? {
        guard let token = FileManager.default.ubiquityIdentityToken else { return nil }
        return try? NSKeyedArchiver.archivedData(withRootObject:token,requiringSecureCoding:true)
    }
    func enabled(for identity:Data?) -> Bool {
        guard defaults.bool(forKey:prefix+"enabled") else { return false }
        guard let identity,let original = defaults.data(forKey:prefix+"identity") else { return true }
        return identity == original
    }
    var enabled:Bool { enabled(for:identity) }
    var available:Bool { eligible && identity != nil }
    func setEnabled(_ value:Bool) {
        defaults.set(value,forKey:prefix+"enabled")
        defaults.removeObject(forKey:prefix+"error")
        if value {
            if let account = identity {
                if let old = defaults.data(forKey:prefix+"identity"),old != account {
                    defaults.removeObject(forKey:prefix+"queued")
                    defaults.removeObject(forKey:prefix+"snapshot")
                }
                defaults.set(account,forKey:prefix+"identity")
            }
            schedule()
        }
    }

    var detail:String {
        if !available { return Issue.unavailable.message }
        if let error = defaults.string(forKey:prefix+"error") { return error }
        if let date = defaults.object(forKey:prefix+"queued") as? Date {
            return L10n.string("common.icloud_backup.queued", table: .common) + " · " + date.formatted(date:.abbreviated,time:.shortened)
        }
        return L10n.string("common.icloud_backup.encrypted_with_icloud_keychain", table: .common)
    }

    func schedule(changed:Bool = true) {
        guard eligible,enabled else { return }
        if changed { defaults.set(UUID().uuidString,forKey:prefix+"revision") }
        guard changed || defaults.string(forKey:prefix+"revision") != defaults.string(forKey:prefix+"savedRevision") || defaults.object(forKey:prefix+"queued") == nil else { return }
        Self.queue.async {
            if !changed,Self.pending[folder] != nil { return }
            Self.pending[folder]?.cancel()
            let item = DispatchWorkItem {
                Self.pending[folder] = nil
                guard enabled else { return }
                do { try upload() }
                catch {
                    defaults.set((error as? Issue)?.message ?? L10n.string("common.icloud_backup.backup_failed_try_again", table: .common),forKey:prefix+"error")
                }
            }
            Self.pending[folder] = item
            Self.queue.asyncAfter(deadline:.now()+1,execute:item)
        }
    }

    private func container() throws -> (URL,Data) {
        guard available,enabled,let account = identity,
              let url = FileManager.default.url(forUbiquityContainerIdentifier:"iCloud.xythera.chat"),
              identity == account,enabled else { throw Issue.unavailable }
        defaults.set(account,forKey:prefix+"identity")
        return (url.appendingPathComponent("Backups/"+scope,isDirectory:true),account)
    }

    private func key(_ id:String,create:Bool) throws -> SymmetricKey {
        let query:[CFString:Any] = [kSecClass:kSecClassGenericPassword,
            kSecAttrService:"xythera.chat.icloud.v1", kSecAttrAccount:scope+"."+id,kSecAttrSynchronizable:true]
        var lookup = query
        lookup[kSecReturnData] = true
        var result:CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary,&result)
        if status == errSecSuccess,let data = result as? Data,data.count == 32 { return SymmetricKey(data:data) }
        guard status == errSecItemNotFound,create else { throw Issue.keychain }
        let key = SymmetricKey(size:.bits256)
        var record = query
        record[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlocked
        record[kSecValueData] = key.withUnsafeBytes { Data($0) }
        guard SecItemAdd(record as CFDictionary,nil) == errSecSuccess else { throw Issue.keychain }
        return key
    }

    private func upload() throws {
        let (root,account) = try container()
        let id = defaults.string(forKey:prefix+"snapshot") ?? UUID().uuidString
        let url = root.appendingPathComponent(id+".vx")
        let secret = try key(id,create:defaults.string(forKey:prefix+"snapshot") == nil)
        defaults.set(id,forKey:prefix+"snapshot")
        let revision = defaults.string(forKey:prefix+"revision")
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:staging) }
        guard try snapshot(to:staging,key:secret) else { throw Issue.empty }
        guard identity == account,enabled else { throw Issue.unavailable }
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        var error:NSError?,failure:Error?
        NSFileCoordinator().coordinate(writingItemAt:url,options:.forReplacing,error:&error) { target in
            do {
                guard identity == account,enabled else { throw Issue.unavailable }
                if FileManager.default.fileExists(atPath:target.path) {
                    _ = try FileManager.default.replaceItemAt(target,withItemAt:staging)
                } else { try FileManager.default.moveItem(at:staging,to:target) }
            } catch { failure = error }
        }
        if let cause = failure ?? error { throw cause }
        defaults.removeObject(forKey:prefix+"error")
        defaults.set(revision,forKey:prefix+"savedRevision")
        defaults.set(Date(),forKey:prefix+"queued")
    }

    func perform(restore:Bool) async throws {
        try await withCheckedThrowingContinuation { (done:CheckedContinuation<Void,Error>) in
            Self.queue.async {
                do {
                    if restore { try download() }
                    else { try upload() }
                    done.resume()
                } catch {
                    done.resume(throwing:error)
                }
            }
        }
    }

    private func download() throws {
        let (root,account) = try container()
        let manager = FileManager.default
        guard manager.fileExists(atPath:root.path) else { throw Issue.missing }
        let urls = try manager.contentsOfDirectory(at:root,includingPropertiesForKeys:[.contentModificationDateKey])
            .map { item -> URL in
                // A newly installed device can see an evicted file as .<name>.icloud.
                if item.pathExtension == "icloud",item.lastPathComponent.hasPrefix(".") {
                    return root.appendingPathComponent(String(item.deletingPathExtension().lastPathComponent.dropFirst()))
                }
                return item
            }
            .filter { $0.pathExtension == "vx" && UUID(uuidString:$0.deletingPathExtension().lastPathComponent) != nil }
            .sorted { lhs,rhs in
                func date(_ url:URL)->Date { (try? url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
                return date(lhs) > date(rhs)
            }
        let local = defaults.string(forKey:prefix+"snapshot")
        guard let url = urls.first(where:{ $0.deletingPathExtension().lastPathComponent != local }) ?? urls.first else { throw Issue.missing }
        let status = try url.resourceValues(forKeys:[.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
        if let status,status != .current {
            try manager.startDownloadingUbiquitousItem(at:url)
            throw Issue.downloading
        }
        let secret = try key(url.deletingPathExtension().lastPathComponent,create:false)
        var error:NSError?,failure:Error?
        NSFileCoordinator().coordinate(readingItemAt:url,options:[],error:&error) { source in
            do {
                try restore(from:source,key:secret) { identity == account && enabled }
            } catch { failure = error }
        }
        if let cause = failure ?? error { throw cause }
        schedule()
    }
}

// Authenticated frames bound to one archive and one snapshot. Process each
// attachment separately so a large history doesn't need to fit in memory.
extension ICloudBackup {
    private struct Manifest:Codable {
        var nonce = UUID()
        var threads:[LocalThread]
        var files:[UUID]
        var metadata:[String:Data]
    }
    private static let metadata = ["preferences.json","library.json","reminders.json"]
    private func context(_ name:String)->Data { Data(("vx1/"+scope+"/"+name).utf8) }

    @discardableResult
    // A backup transfers message history, never the right to run a pending job.
    private func historyOnly(_ source:LocalThread) -> LocalThread {
        var copy = source
        for index in copy.turns.indices {
            copy.turns[index].delivery = nil
            copy.turns[index].replyError = nil
        }
        return copy
    }
    func snapshot(to url:URL,key:SymmetricKey) throws -> Bool {
        let manager = FileManager.default
        let manifest = try ChatArchive.writeLock.withLock { () throws -> Manifest in
            func read(_ name:String) throws -> Data? {
                let path = folder.appendingPathComponent(name)
                return manager.fileExists(atPath:path.path) ? try Data(contentsOf:path) : nil
            }
            let threads = try read("threads.json").map { try JSONDecoder().decode([LocalThread].self,from:$0) } ?? []
            var metadata = [String:Data]()
            for name in Self.metadata { metadata[name] = try read(name) }
            let library = try metadata["library.json"].map { try JSONDecoder().decode(LibraryIndex.self,from:$0) }
            var ids = Set(threads.flatMap { $0.turns.flatMap { $0.files.map(\.id) } })
            ids.formUnion(library?.imports.map { $0.file.id } ?? [])
            // Server vault records may refer to attachments not yet cached here.
            let files = ids.compactMap { id in
                manager.fileExists(atPath:folder.appendingPathComponent(id.uuidString).path) ? id : nil
            }
            return Manifest(threads:threads.map(historyOnly),files:files,metadata:metadata)
        }
        guard !manifest.threads.isEmpty || !manifest.metadata.isEmpty else { return false }
        try Data().write(to:url,options:.completeFileProtection)
        let out = try FileHandle(forWritingTo:url)
        defer { try? out.close() }
        func frame(_ data:Data,_ name:String) throws {
            guard data.count <= 512*1024*1024-28,let sealed = try AES.GCM.seal(data,using:key,authenticating:context(name)).combined else { throw Issue.invalid }
            var size = UInt64(sealed.count).bigEndian
            try out.write(contentsOf:withUnsafeBytes(of:&size) { Data($0) })
            try out.write(contentsOf:sealed)
        }
        try frame(JSONEncoder().encode(manifest),"index")
        for id in manifest.files {
            try autoreleasepool {
                try frame(Data(contentsOf:folder.appendingPathComponent(id.uuidString)),manifest.nonce.uuidString+id.uuidString)
            }
        }
        try out.synchronize()
        return true
    }

    func restore(from url:URL,key:SymmetricKey,authorize:()->Bool = { true }) throws {
        let manager = FileManager.default
        let input = try FileHandle(forReadingFrom:url)
        defer { try? input.close() }
        let end = try input.seekToEnd()
        try input.seek(toOffset:0)
        func frame(_ name:String) throws -> Data {
            guard let data = try input.read(upToCount:8),data.count == 8 else { throw Issue.invalid }
            let size = data.withUnsafeBytes { $0.loadUnaligned(as:UInt64.self).bigEndian }
            guard size >= 28,size <= end - (try input.offset()), size <= 512*1024*1024,
                  let bytes = try input.read(upToCount:Int(size)),bytes.count == size else { throw Issue.invalid }
            return try AES.GCM.open(AES.GCM.SealedBox(combined:bytes),using:key,authenticating:context(name))
        }
        let manifest = try JSONDecoder().decode(Manifest.self,from:frame("index"))
        guard Set(manifest.files).count == manifest.files.count,
              Set(manifest.threads.map(\.id)).count == manifest.threads.count,
              manifest.metadata.keys.allSatisfy(Self.metadata.contains) else { throw Issue.invalid }
        let staging = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at:staging,withIntermediateDirectories:false)
        defer { try? manager.removeItem(at:staging) }
        for id in manifest.files {
            try autoreleasepool {
                try frame(manifest.nonce.uuidString+id.uuidString).write(to:staging.appendingPathComponent(id.uuidString),options:.completeFileProtection)
            }
        }
        guard try input.offset() == end,authorize() else { throw Issue.invalid }
        try ChatArchive.writeLock.withLock {
            let index = folder.appendingPathComponent("threads.json")
            let existing = manager.fileExists(atPath:index.path) ? try JSONDecoder().decode([LocalThread].self,from:Data(contentsOf:index)) : []
            let known = Set(existing.map(\.id))
            let combined = existing + manifest.threads.filter { !known.contains($0.id) }.map(historyOnly)
            for id in manifest.files {
                let destination = folder.appendingPathComponent(id.uuidString)
                if !manager.fileExists(atPath:destination.path) { try manager.moveItem(at:staging.appendingPathComponent(id.uuidString),to:destination) }
            }
            for (name,bytes) in manifest.metadata {
                let target = folder.appendingPathComponent(name)
                if !manager.fileExists(atPath:target.path) { try bytes.write(to:target,options:[.atomic,.completeFileProtection]) }
            }
            try JSONEncoder().encode(combined.sorted { $0.updated > $1.updated }).write(to:index,options:[.atomic,.completeFileProtection])
        }
    }
}
