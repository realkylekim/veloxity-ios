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
    private let localKey:ICloudPortable.KeyProvider
    private var scope:String { folder.lastPathComponent }
    private var prefix:String { "backup.icloud." + scope + "." }

    init(folder:URL,eligible:Bool,defaults:UserDefaults = .standard,
         localKey:@escaping ICloudPortable.KeyProvider = ICloudPortable.localKey) {
        self.folder = folder
        self.eligible = eligible
        self.defaults = defaults
        self.localKey = localKey
    }

    /// Consent is scoped to the local workspace and the same Apple Account as the archive.
    enum Extra:String, CaseIterable, Codable {
        case drafts, chatMemory, calls, companion, diary, personal, memories, journal, checkpoints, vault, mesh, knowledge, browser, device

        // These stores are shared by all workspaces on this device. Remember
        // the one workspace authorized for each, never a global opt-in.
        var ownerKey:String? {
            switch self {
            case .drafts, .chatMemory, .calls, .companion, .diary: return nil
            case .device: return "backup.icloud.deviceScope"
            default: return "backup.icloud.deviceScope."+rawValue
            }
        }
    }

    func includes(_ item:Extra) -> Bool {
        if let key = item.ownerKey { return defaults.string(forKey:key) == scope }
        return defaults.bool(forKey:prefix+"include."+item.rawValue)
    }
    func include(_ item:Extra,_ value:Bool) {
        if let key = item.ownerKey {
            if value { defaults.set(scope,forKey:key) }
            else if includes(item) { defaults.removeObject(forKey:key) }
        } else { defaults.set(value,forKey:prefix+"include."+item.rawValue) }
        schedule()
    }
    func signedOut() {
        for item in Extra.allCases where includes(item) {
            if let key = item.ownerKey { defaults.removeObject(forKey:key) }
        }
    }
    func becameActive() {
        for item in Extra.allCases {
            guard let key = item.ownerKey, let owner = defaults.string(forKey:key), owner != scope else { continue }
            defaults.removeObject(forKey:key)
        }
    }
    func saveSharedChanges() {
        guard eligible, enabled, let support else { return }
        Self.queue.async {
            let consent = selection
            guard consent.contains(where:{ $0.ownerKey != nil || $0 == .diary }),
                  ICloudPortable.stamp(support,scope,consent,defaults,Self.settingNames) != defaults.data(forKey:prefix+"sharedStamp")
            else { return }
            schedule()
        }
    }
    static func deviceDataChanged(_ item:Extra = .device) {
        guard production, let key = item.ownerKey,
              let scope = UserDefaults.standard.string(forKey:key), validScope(scope) else { return }
        let location = URL.applicationSupportDirectory.appending(path:"Conversations/"+scope,directoryHint:.isDirectory)
        Self(folder:location,eligible:true).schedule()
    }

    private var selection:Set<Extra> { Set(Extra.allCases.filter(includes)) }

    static func companionChanged(scope:String) {
        guard production, validScope(scope) else { return }
        let location = URL.applicationSupportDirectory.appending(path:"Conversations/"+scope,directoryHint:.isDirectory)
        let backup = Self(folder:location,eligible:true)
        if backup.includes(.companion) { backup.schedule() }
    }

    private static func validScope(_ value:String) -> Bool {
        value.count == 64 && value.allSatisfy(\.isHexDigit)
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
                    signedOut()
                    for item in Extra.allCases { defaults.removeObject(forKey:prefix+"include."+item.rawValue) }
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
        guard changed || defaults.integer(forKey:prefix+"format") < 3 || defaults.string(forKey:prefix+"revision") != defaults.string(forKey:prefix+"savedRevision") || defaults.object(forKey:prefix+"queued") == nil else { return }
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
        let consent = selection
        let stamp = support.map { ICloudPortable.stamp($0,scope,consent,defaults,Self.settingNames) }
        guard try snapshot(to:staging,key:secret,consent:consent) else { throw Issue.empty }
        guard identity == account,enabled,selection == consent else { throw Issue.unavailable }
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        var error:NSError?,failure:Error?
        NSFileCoordinator().coordinate(writingItemAt:url,options:.forReplacing,error:&error) { target in
            do {
                guard identity == account,enabled,selection == consent else { throw Issue.unavailable }
                if FileManager.default.fileExists(atPath:target.path) {
                    _ = try FileManager.default.replaceItemAt(target,withItemAt:staging)
                } else { try FileManager.default.moveItem(at:staging,to:target) }
            } catch { failure = error }
        }
        if let cause = failure ?? error { throw cause }
        defaults.removeObject(forKey:prefix+"error")
        defaults.set(stamp,forKey:prefix+"sharedStamp")
        defaults.set(3,forKey:prefix+"format")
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

// Frames are authenticated for this workspace, snapshot, file and offset.
// Older vx1 archives used a single frame per file and no optional stores.
extension ICloudBackup {
    private struct Manifest:Codable {
        var nonce = UUID()
        var threads:[LocalThread]
        var files:[UUID]
        var metadata:[String:Data]
        var lengths:[UUID:UInt64]?
        var drafts:[UUID:String]?
        var calls:[UUID:Data]?
        var companion:Data?
        var skills:Data?
        var settings:Data?
        var prompts:Data?
        var portable:ICloudPortable?
    }

    private static let metadata = ["preferences.json","library.json","reminders.json","projects.json","crew.json"]
    // Never copy the whole defaults domain. It contains access grants, tokens,
    // other accounts, active transfers and receipts for uninstalled weights.
    private static let settingNames = ["display.appearance","display.haptics","display.replyFace","display.replyStep",
                                       "display.startPage","display.autocorrect","theme.accent","writing.naming","writing.inline",
                                       "voice.speed","voice.language","voice.quality","voice.speakReplies","hub.favorites","prompts.favorites",
                                       "companion.lastChosen","companion.appearance.lumine","companion.graphics.v1","companion.effects.v1",
                                       "speech.spelling.v1.en","speech.spelling.v1.zh","speech.spelling.v1.ja","speech.spelling.v1.ko"]
    private static let chunk = 4 << 20
    private func context(_ name:String) -> Data { Data(("vx1/"+scope+"/"+name).utf8) }

    private var support:URL? {
        let parent = folder.deletingLastPathComponent()
        guard parent.lastPathComponent == "Conversations", Self.validScope(scope) else { return nil }
        return parent.deletingLastPathComponent()
    }

    private static func read(_ path:URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath:path.path) else { return nil }
        let values = try path.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw Issue.invalid }
        return try Data(contentsOf:path)
    }

    private static func json<T>(_ bytes:Data,as type:T.Type) throws -> T {
        guard let value = try JSONSerialization.jsonObject(with:bytes) as? T else { throw Issue.invalid }
        return value
    }

    static func isModel(_ name:String) -> Bool {
        let name = name.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        let ext = (name as NSString).pathExtension
        return ["gguf","ggml","safetensors","onnx","mlmodel","mlpackage","mlmodelc","pth","ckpt","pt","tflite","ggjt","lora"].contains(ext)
            || (ext == "bin" && ["ggml","pytorch_model","adapter_model","consolidated","model"].contains(where:name.hasPrefix))
    }

    // A backup transfers history, never the right to run a pending job.
    private static func stopped(_ task:Object) -> Object {
        var copy = task
        if ["waiting","running"].contains(task["state"] as? String) {
            copy["state"] = "stopped"
            copy["resumeAt"] = nil
        }
        return copy
    }

    private static func historyOnly(_ source:LocalThread,withMemory:Bool) -> LocalThread {
        var copy = source
        if !withMemory { copy.memory = nil }
        copy.original = nil // Unknown import fields can contain credentials or removed attachments.
        for index in copy.turns.indices {
            copy.turns[index].delivery = nil
            copy.turns[index].replyError = nil
        }
        return copy
    }

    private static func preferences(_ bytes:Data,memory:Bool) throws -> Data {
        let source = try json(bytes,as:Object.self)
        let keys = ["style","instructions","follow","cost","markdown"] + (memory ? ["memory"] : [])
        // Reading memories in new conversations needs a fresh local choice.
        return try JSONSerialization.data(withJSONObject:source.filter { keys.contains($0.key) && ($0.value is String || $0.value is NSNumber) })
    }

    /// Collect only referenced attachments. Model directories, resumable
    /// downloads, temporary files and credentials are never traversed.
    private func manifest(_ consent:Set<Extra>) throws -> Manifest {
        let loaded = try Self.read(folder.appending(path:"threads.json"))
        let threads = try loaded.map { try JSONDecoder().decode([LocalThread].self,from:$0) } ?? []
        var result = Manifest(threads:threads.map { Self.historyOnly($0,withMemory:consent.contains(.chatMemory)) },files:[],metadata:[:],lengths:[:])
        var allowed = Set<UUID>(), rejected = Set<UUID>()
        func collect(_ file:LocalAttachment) -> Bool {
            if !ICloudPortable.permitted(file.name) { rejected.insert(file.id); return false }
            allowed.insert(file.id)
            return true
        }
        func collectFile(_ row:Object) throws -> Bool {
            guard let file = row["file"] as? Object else { return true }
            return try collect(JSONDecoder().decode(LocalAttachment.self,from:JSONSerialization.data(withJSONObject:file)))
        }
        for i in result.threads.indices {
            for j in result.threads[i].turns.indices {
                result.threads[i].turns[j].files.removeAll { !collect($0) }
            }
            if consent.contains(.drafts) {
                let id = result.threads[i].id
                if let data = try Self.read(folder.appending(path:id.uuidString+".draft")) {
                    guard let text = String(data:data,encoding:.utf8) else { throw Issue.invalid }
                    if result.drafts == nil { result.drafts = [:] }
                    result.drafts?[id] = text
                }
            }
        }
        for name in Self.metadata {
            guard let bytes = try Self.read(folder.appending(path:name)) else { continue }
            switch name {
            case "preferences.json":
                result.metadata[name] = try Self.preferences(bytes,memory:consent.contains(.chatMemory))
            case "library.json":
                var library = try Self.json(bytes,as:Object.self)
                guard let imports = library["imports"] as? [Object] else { throw Issue.invalid }
                library["imports"] = try imports.filter(collectFile)
                result.metadata[name] = try JSONSerialization.data(withJSONObject:library)
            case "projects.json":
                var projects = try Self.json(bytes,as:[Object].self)
                for index in projects.indices {
                    guard let errands = projects[index]["errands"] as? [Object],
                          let notes = projects[index]["context"] as? [Object] else { throw Issue.invalid }
                    projects[index]["errands"] = errands.map(Self.stopped)
                    projects[index]["context"] = try notes.filter(collectFile)
                }
                result.metadata[name] = try JSONSerialization.data(withJSONObject:projects)
            case "crew.json":
                result.metadata[name] = try JSONSerialization.data(withJSONObject:Self.json(bytes,as:[Object].self).map(Self.stopped))
            default: result.metadata[name] = bytes
            }
        }
        // Server vault records may refer to attachments not yet cached here.
        for id in allowed.subtracting(rejected) {
            let path = folder.appending(path:id.uuidString)
            guard FileManager.default.fileExists(atPath:path.path), try ICloudPortable.permittedContents(path) else { continue }
            let values = try path.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, let count = values.fileSize else { throw Issue.invalid }
            result.files.append(id)
            result.lengths?[id] = UInt64(count)
        }
        return result
    }

    private func extras(_ consent:Set<Extra>,in result:inout Manifest) throws {
        if consent.contains(.calls) {
            let calls = folder.appending(path:"VoiceLog")
            if FileManager.default.fileExists(atPath:calls.path) {
                guard try calls.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else { throw Issue.invalid }
                for url in try FileManager.default.contentsOfDirectory(at:calls,includingPropertiesForKeys:nil) where url.pathExtension == "json" {
                    guard let id = UUID(uuidString:url.deletingPathExtension().lastPathComponent),
                          let data = try Self.read(url) else { continue }
                    let call = try Self.json(data,as:Object.self)
                    guard call["id"] as? String == id.uuidString else { throw Issue.invalid }
                    if result.calls == nil { result.calls = [:] }
                    result.calls?[id] = data
                }
            }
        }
        guard let support else { return }
        if consent.contains(.companion) {
            let location = support.appending(path:"CompanionMessages")
            if FileManager.default.fileExists(atPath:location.path) {
                guard try location.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else { throw Issue.invalid }
                if let bytes = try Self.read(location.appending(path:scope+".json")) {
                    var entries = try Self.json(bytes,as:[String:Object].self)
                    for (id,var entry) in entries {
                        guard var state = entry["state"] as? Object, state["characterID"] as? String == id,
                              var settings = state["settings"] as? Object else { throw Issue.invalid }
                        settings["enabled"] = false
                        state["settings"] = settings
                        state["messages"] = (state["messages"] as? [Object] ?? []).filter { $0["deliveredAt"] != nil }
                        entry["state"] = state
                        entry["online"] = false
                        entry["pendingRead"] = [String]()
                        entry["revoke"] = false
                        entries[id] = entry
                    }
                    result.companion = try JSONSerialization.data(withJSONObject:entries)
                }
            }
        }
        if consent.contains(.device) {
            if let bytes = try Self.read(support.appending(path:"DeviceSkills.json")) {
                let skills = try Self.json(bytes,as:[Object].self)
                let fields = ["id","name","description","body","enabled","symbol","kind"]
                result.skills = try JSONSerialization.data(withJSONObject:skills.map { $0.filter { fields.contains($0.key) } })
            }
            var settings = Object()
            for name in Self.settingNames { settings[name] = defaults.object(forKey:name) }
            if !settings.isEmpty { result.settings = try PropertyListSerialization.data(fromPropertyList:settings,format:.binary,options:0) }
            result.prompts = defaults.data(forKey:"prompts.own")
        }
    }

    func snapshot(to url:URL,key:SymmetricKey) throws -> Bool {
        try snapshot(to:url,key:key,consent:selection)
    }

    private func snapshot(to url:URL,key:SymmetricKey,consent:Set<Extra>) throws -> Bool {
        var manifest = try ChatArchive.writeLock.withLock { try self.manifest(consent) }
        try extras(consent,in:&manifest)
        if let support {
            let stores = try ICloudPortable(support:support,scope:scope,defaults:defaults,consent:consent,key:localKey)
            if !stores.empty {
                manifest.portable = stores
                for (id,file) in stores.files {
                    manifest.files.append(id)
                    manifest.lengths?[id] = file.length
                }
            }
        }
        guard !manifest.threads.isEmpty || !manifest.metadata.isEmpty || manifest.calls != nil ||
              manifest.skills != nil || manifest.prompts != nil || manifest.settings != nil || manifest.companion != nil || manifest.portable != nil else { return false }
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
            guard let length = manifest.lengths?[id] else { throw Issue.invalid }
            var source = folder.appending(path:id.uuidString)
            if let file = manifest.portable?.files[id], let support {
                source = try file.source(support)
            }
            let input = try FileHandle(forReadingFrom:source)
            defer { try? input.close() }
            let label = manifest.nonce.uuidString + id.uuidString
            var offset:UInt64 = 0
            while offset < length {
                let count = Int(min(UInt64(Self.chunk),length-offset))
                try autoreleasepool {
                    guard let data = try input.read(upToCount:count), data.count == count else { throw Issue.invalid }
                    try frame(data,label+"/"+String(offset))
                }
                offset += UInt64(count)
            }
            guard try input.seekToEnd() == length else { throw Issue.invalid }
        }
        try out.synchronize()
        return true
    }

    func restore(from url:URL,key:SymmetricKey,authorize:()->Bool = { true }) throws {
        let manager = FileManager.default
        let consent = selection
        let input = try FileHandle(forReadingFrom:url)
        defer { try? input.close() }
        let end = try input.seekToEnd()
        try input.seek(toOffset:0)
        func frame(_ name:String,limit:Int = 512 << 20) throws -> Data {
            guard let data = try input.read(upToCount:8),data.count == 8 else { throw Issue.invalid }
            let size = data.withUnsafeBytes { $0.loadUnaligned(as:UInt64.self).bigEndian }
            guard size >= 28,size <= end - (try input.offset()), size <= limit,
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
            let destination = staging.appending(path:id.uuidString)
            let label = manifest.nonce.uuidString + id.uuidString
            if let lengths = manifest.lengths {
                guard let length = lengths[id], length <= end else { throw Issue.invalid }
                try Data().write(to:destination,options:.completeFileProtection)
                let output = try FileHandle(forWritingTo:destination)
                defer { try? output.close() }
                var offset:UInt64 = 0
                while offset < length {
                    let count = Int(min(UInt64(Self.chunk),length-offset))
                    try autoreleasepool {
                        let data = try frame(label+"/"+String(offset),limit:count+28)
                        guard data.count == count else { throw Issue.invalid }
                        try output.write(contentsOf:data)
                    }
                    offset += UInt64(count)
                }
                try output.synchronize()
            } else {
                try autoreleasepool { try frame(label).write(to:destination,options:.completeFileProtection) }
            }
        }
        guard try input.offset() == end,authorize() else { throw Issue.invalid }
        try ChatArchive.writeLock.withLock {
            try install(manifest,from:staging) { selection == consent && authorize() }
        }
    }

    // Merge by stable identity. A fresh install often already has empty
    // library and settings files. Never replace a record edited here.
    private static func merged(_ name:String,_ backup:Data,_ local:Data?) throws -> Data {
        func joined(_ lhs:[Object],_ rhs:[Object],imports:Bool = false) throws -> [Object] {
            var ids = Set<String>()
            return try (lhs+rhs).filter { row in
                let record = imports ? row["file"] as? Object : row
                guard let id = record?["id"] as? String,!id.isEmpty else { throw Issue.invalid }
                return ids.insert(id).inserted
            }
        }
        var result:Any
        switch name {
        case "replace": return backup
        case "preferences.json","companion":
            let saved = try json(backup,as:Object.self)
            var current = try local.map { try json($0,as:Object.self) } ?? [:]
            current.merge(saved) { previous,_ in previous }
            result = current
        case "library.json":
            let saved = try json(backup,as:Object.self)
            var current = try local.map { try json($0,as:Object.self) } ?? [:]
            for field in ["projects","favorites"] {
                var known = Set<String>()
                let items = (current[field] as? [String] ?? []) + (saved[field] as? [String] ?? [])
                current[field] = items.filter { known.insert($0).inserted }
            }
            for field in ["imports","shared"] {
                current[field] = try joined(current[field] as? [Object] ?? [],saved[field] as? [Object] ?? [],imports:field == "imports")
            }
            result = current
        default:
            let saved = try json(backup,as:[Object].self)
            let current = try local.map { try json($0,as:[Object].self) } ?? []
            result = try joined(current,saved)
        }
        return try JSONSerialization.data(withJSONObject:result)
    }

    private func install(_ manifest:Manifest,from staging:URL,authorize:()->Bool) throws {
        let manager = FileManager.default
        var writes:[(source:URL,target:URL,prior:URL?)] = []
        func stage(_ bytes:Data,at target:URL,merging name:String? = nil) throws {
            let current = try Self.read(target)
            if current != nil && name == nil { return }
            let data = try name.map { try Self.merged($0,bytes,current) } ?? bytes
            let file = staging.appending(path:UUID().uuidString)
            try data.write(to:file,options:.completeFileProtection)
            var prior:URL?
            if let current {
                let copy = staging.appending(path:UUID().uuidString)
                try current.write(to:copy,options:.completeFileProtection)
                prior = copy
            }
            writes.append((file,target,prior))
        }
        func privateFolder(_ path:URL) throws {
            try manager.createDirectory(at:path,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.complete])
            let values = try path.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw Issue.invalid }
            var directory = path, protection = URLResourceValues()
            protection.isExcludedFromBackup = true
            try directory.setResourceValues(protection)
        }
        let index = folder.appending(path:"threads.json")
        let existing = try Self.read(index).map { try JSONDecoder().decode([LocalThread].self,from:$0) } ?? []
        let known = Set(existing.map(\.id))
        let withMemory = includes(.chatMemory)
        let combined = existing + manifest.threads.filter { !known.contains($0.id) }.map { Self.historyOnly($0,withMemory:withMemory) }
        for id in manifest.files where manifest.portable?.files[id] == nil {
            let destination = folder.appending(path:id.uuidString)
            if !manager.fileExists(atPath:destination.path) { writes.append((staging.appending(path:id.uuidString),destination,nil)) }
        }
        for (name,bytes) in manifest.metadata {
            let data = name == "preferences.json" ? try Self.preferences(bytes,memory:withMemory) : bytes
            try stage(data,at:folder.appending(path:name),merging:name)
        }
        if includes(.drafts), let drafts = manifest.drafts {
            let ids = Set(manifest.threads.map(\.id))
            for (id,text) in drafts where ids.contains(id) {
                try stage(Data(text.utf8),at:folder.appending(path:id.uuidString+".draft"))
            }
        }
        if includes(.calls), let calls = manifest.calls {
            let path = folder.appending(path:"VoiceLog")
            try privateFolder(path)
            for (id,data) in calls { try stage(data,at:path.appending(path:id.uuidString+".json")) }
        }
        if includes(.companion), let support, let bytes = manifest.companion {
            let path = support.appending(path:"CompanionMessages")
            try privateFolder(path)
            try stage(bytes,at:path.appending(path:scope+".json"),merging:"companion")
        }
        var settings = Object()
        if includes(.device), let support {
            if let bytes = manifest.skills {
                try stage(bytes,at:support.appending(path:"DeviceSkills.json"),merging:"skills")
            }
            if let bytes = manifest.settings {
                guard let values = try PropertyListSerialization.propertyList(from:bytes,options:[],format:nil) as? Object else { throw Issue.invalid }
                settings = values
            }
            if let prompts = manifest.prompts {
                settings["prompts.own"] = try Self.merged("prompts",prompts,defaults.data(forKey:"prompts.own"))
            }
        }
        var restored = [String:Data]()
        if let portable = manifest.portable, let support {
            restored = try portable.install(support:support,scope:scope,staging:staging,consent:selection,key:localKey,
                folder:privateFolder,stage:stage,move:{ source,destination in writes.append((source,destination,nil)) })
        }
        let history = try JSONEncoder().encode(combined.sorted { $0.updated > $1.updated })
        // All incoming frames, existing indexes and replacements must be
        // readable and valid before committing even the first attachment.
        var installed = 0
        do {
            guard authorize() else { throw Issue.invalid }
            for operation in writes {
                if operation.prior != nil {
                    _ = try manager.replaceItemAt(operation.target,withItemAt:operation.source,options:.usingNewMetadataOnly)
                } else {
                    try manager.moveItem(at:operation.source,to:operation.target)
                }
                installed += 1
            }
            guard authorize() else { throw Issue.invalid }
            try history.write(to:index,options:[.atomic,.completeFileProtection])
        } catch {
            for item in writes.prefix(installed).reversed() {
                if let old = item.prior { _ = try? manager.replaceItemAt(item.target,withItemAt:old) }
                else { try? manager.removeItem(at:item.target) }
            }
            throw error
        }
        for (name,value) in restored where defaults.object(forKey:name) == nil { defaults.set(value,forKey:name) }
        if includes(.device) {
            if let prompts = settings["prompts.own"] as? Data { defaults.set(prompts,forKey:"prompts.own") }
            for name in Self.settingNames {
                guard let value = settings[name] else { continue }
                if ["prompts.favorites","hub.favorites"].contains(name), let incoming = value as? [String] {
                    let combined = (defaults.stringArray(forKey:name) ?? []) + incoming
                    defaults.set(Array(Set(combined)).sorted(),forKey:name)
                } else if defaults.object(forKey:name) == nil { defaults.set(value,forKey:name) }
            }
        }
        if includes(.device), manifest.skills != nil, let support {
            var path = support.appending(path:"DeviceSkills.json"), values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? path.setResourceValues(values)
        }
    }
}
