import CryptoKit
import Foundation
import Security

/// An explicit allowlist for the optional stores outside Conversations. Large
/// files use the same authenticated 4 MiB frames as conversation attachments.
/// Small records are carried inside the authenticated, encrypted index only.
struct ICloudPortable:Codable {
    typealias Extra = ICloudBackup.Extra
    typealias Issue = ICloudBackup.Issue
    typealias KeyProvider = (_ store:Extra,_ create:Bool) throws -> SymmetricKey
    private static let manager = FileManager.default
    private static func hash(_ bytes:Data) -> String { SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined() }
    private static func hash(_ text:String) -> String { hash(Data(text.utf8)) }
    private static func digest(_ name:String,_ count:Int = 64) -> Bool {
        name.utf8.count == count && name.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    // Device-only encryption keys stay in the local Keychain. Destination
    // devices get their own key using the owning store's protection class.
    static func localKey(_ store:Extra,_ create:Bool) throws -> SymmetricKey {
        let service:String, account:String
        switch store {
        case .diary: (service,account) = ("companiondiary","diary-master-v1")
        case .memories: (service,account) = ("companion","journal-v1")
        case .personal: (service,account) = ("personal","box-v1")
        case .journal: (service,account) = ("dotjournal","journal-master-v1")
        case .checkpoints: (service,account) = ("dotcheckpoints","checkpoints-master-v1")
        default: throw Issue.invalid
        }
        let query:[CFString:Any] = [kSecClass:kSecClassGenericPassword,
            kSecAttrService:(Bundle.main.bundleIdentifier ?? "Veloxity")+"."+service,
            kSecAttrAccount:account,kSecAttrSynchronizable:false]
        var result:CFTypeRef?
        var lookup = query
        lookup[kSecReturnData] = true
        let status = SecItemCopyMatching(lookup as CFDictionary,&result)
        if status == errSecSuccess, let bytes = result as? Data, bytes.count == 32 { return SymmetricKey(data:bytes) }
        guard status == errSecItemNotFound, create else { throw Issue.keychain }
        let key = SymmetricKey(size:.bits256)
        var insert = query
        insert[kSecAttrAccessible] = store == .personal ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        insert[kSecValueData] = key.withUnsafeBytes { Data($0) }
        if SecItemAdd(insert as CFDictionary,nil) == errSecSuccess { return key }
        return try localKey(store,false)
    }

    static func permitted(_ name:String) -> Bool {
        let lower = name.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        let ext = (lower as NSString).pathExtension
        return !ICloudBackup.isModel(lower) && ![".gguf.",".ggml.",".safetensors.",".ckpt."].contains(where:lower.contains) &&
            !["vx","p12","pfx","key","keychain","keychain-db","pem","mobileconfig","mobileprovision","kdbx","ovpn","vlv","safetens"].contains(ext)
    }
    static func permittedContents(_ url:URL) throws -> Bool {
        let attrs = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true else { throw Issue.invalid }
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        let start = try file.read(upToCount:4096) ?? Data()
        if ["GGUF","ggml","ggmf","ggjt","VLV1"].contains(where:{ start.starts(with:$0.utf8) }) { return false }
        let header = String(decoding:start,as:UTF8.self)
        return !header.contains("PRIVATE KEY-----") && !header.contains("LPA:1$") &&
            !(header.contains("\"dtype\"") && header.contains("\"data_offsets\""))
    }

    private static func child(_ root:URL,_ path:String) throws -> URL {
        var url = root
        for part in path.split(separator:"/",omittingEmptySubsequences:false) {
            guard !part.isEmpty, !part.hasPrefix("."), !part.contains("\\"), !part.contains(":"),
                  part.utf8.count <= 255, !part.contains("\0") else { throw Issue.invalid }
            url.appendPathComponent(String(part))
            if (try? manager.destinationOfSymbolicLink(atPath:url.path)) != nil { throw Issue.invalid }
        }
        return url
    }
    private static func bytes(_ url:URL) throws -> Data? {
        guard manager.fileExists(atPath:url.path) else { return nil }
        guard try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]).isRegularFile == true,
              try url.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else { throw Issue.invalid }
        return try Data(contentsOf:url)
    }
    private static func list(_ root:URL,_ path:String) throws -> [String] {
        let url = try child(root,path)
        guard manager.fileExists(atPath:url.path) else { return [] }
        return try manager.contentsOfDirectory(atPath:url.path).filter { !$0.hasPrefix(".") }
    }
    private static func object(_ data:Data) throws -> Object {
        guard let body = try JSONSerialization.jsonObject(with:data) as? Object else { throw Issue.invalid }
        return body
    }
    private static func plist(_ value:Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList:value,format:.binary,options:0)
    }
    private static func unpack<T>(_ data:Data) throws -> T {
        guard let value = try PropertyListSerialization.propertyList(from:data,options:[],format:nil) as? T else { throw Issue.invalid }
        return value
    }

    /// No absolute paths or directory trees are accepted from the archive.
    struct File:Codable {
        let path:String, length:UInt64
        var store:Extra { path.hasPrefix("Knowledge/") ? .knowledge : .mesh }
        func source(_ support:URL) throws -> URL {
            let parts = path.components(separatedBy:"/")
            let name = parts.last ?? ""
            guard permitted(name) else { throw Issue.invalid }
            switch parts.first {
            case "Knowledge":
                guard parts.count == 2, name.hasSuffix(".zim"), UUID(uuidString:String(name.dropLast(4))) != nil else { throw Issue.invalid }
            case "StarMesh":
                guard parts.count >= 3 else { throw Issue.invalid }
                switch parts[1] {
                case "Files":
                    guard parts.count == 3, digest((name as NSString).deletingPathExtension,24) else { throw Issue.invalid }
                case "Received","Library":
                    guard parts.count == 4, digest(parts[2]) || UUID(uuidString:parts[2]) != nil else { throw Issue.invalid }
                case "Chains":
                    guard parts.count == 4, digest(parts[2]),
                          ["first","snapshot","votes"].contains(name) || (name.hasPrefix("b") && digest(String(name.dropFirst()))) else { throw Issue.invalid }
                default: throw Issue.invalid
                }
            default: throw Issue.invalid
            }
            return try child(support,path)
        }
    }
    private(set) var files = [UUID:File]()
    private var records = [String:Data]()
    private var preferences = [String:Data]()
    var empty:Bool { files.isEmpty && records.isEmpty && preferences.isEmpty }
    private static let primary = hash("personal")
    private static let ledger = "DotCheckpoints/"+primary+"/ledger.cpdb"
    private static let blobs = "DotCheckpoints/"+primary+"/blobs/"
    private static func diary(_ scope:String) -> String { "CompanionDiary/"+hash(scope+"\0lumine")+".diary" }
    private static let journal = "DotJournals/"+primary+".djdb"
    private static let memories = ["personal","profile-personal"].map { "CompanionJournal/"+hash($0) }
    private static let personal = ["Personal/goals","Personal/plans"]
    private static let vault = "OfflineVault/Local.vlv"

    /// Bind the feature to a unique, validated path on both ends. Never scan
    /// other accounts' hashed journals looking for a probable match.
    private static func store(_ path:String,_ scope:String) throws -> Extra {
        if path == diary(scope) { return .diary }
        if path == journal { return .journal }
        if memories.contains(path) { return .memories }
        if personal.contains(path) { return .personal }
        if path == ledger || (path.hasPrefix(blobs) && path.hasSuffix(".cblob") &&
            digest(String(path.dropFirst(blobs.count).dropLast(6)))) { return .checkpoints }
        if path == vault { return .vault }
        if path == "Knowledge/libraries.json" { return .knowledge }
        if path == "browser-visits.json" { return .browser }
        if path == "StarMesh/people" || (path.hasPrefix("StarMesh/Chats/") && digest(String(path.dropFirst("StarMesh/Chats/".count)))) { return .mesh }
        throw Issue.invalid
    }
    private static func associated(_ path:String) -> Data {
        let name = (path as NSString).lastPathComponent
        return Data((path.hasSuffix(".cblob") ? String(name.dropLast(6)) : name).utf8)
    }
    private static func validVault(_ bytes:Data) -> Bool {
        bytes.count > 108 && bytes.count <= (32 << 20) + 128 && bytes.starts(with:"VLV1".utf8)
    }

    // Compare only opted-in indexes and settings at background transitions.
    // In particular, do not encrypt a multi-GB ZIM again after every app switch.
    static func stamp(_ support:URL,_ scope:String,_ consent:Set<Extra>,_ defaults:UserDefaults,_ settings:[String]) -> Data {
        var paths = [String](), keys = [String]()
        if consent.contains(.personal) { paths += personal }
        if consent.contains(.diary) { paths.append(diary(scope)) }
        if consent.contains(.journal) { paths.append(journal) }
        if consent.contains(.checkpoints) { paths.append(ledger) }
        if consent.contains(.vault) { paths.append(vault) }
        if consent.contains(.knowledge) { paths.append("Knowledge/libraries.json") }
        if consent.contains(.memories) { paths += memories; keys.append("display.botProfile") }
        if consent.contains(.device) { paths.append("DeviceSkills.json"); keys += settings + ["prompts.own"] }
        if consent.contains(.browser) { paths.append("browser-visits.json"); keys.append("browser.settings") }
        if consent.contains(.mesh) {
            paths += ["StarMesh/people","StarMesh/Chats","StarMesh/Files","StarMesh/Received","StarMesh/Library","StarMesh/Chains"]
            let chains = (try? list(support,"StarMesh/Chains")) ?? []
            paths += chains.filter { digest($0) }.sorted().map { "StarMesh/Chains/"+$0 }
            keys.append("starmesh.settings")
        }
        var digest = SHA256()
        for path in paths {
            digest.update(data:Data(path.utf8))
            guard let url = try? child(support,path),
                  let date = try? url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate else { continue }
            digest.update(data:Data(String(date.timeIntervalSince1970).utf8))
        }
        for name in keys {
            if let value = defaults.object(forKey:name), let bytes = try? plist([name,value]) { digest.update(data:bytes) }
        }
        return Data(digest.finalize())
    }

    init(support:URL,scope:String,defaults:UserDefaults,consent:Set<Extra>,key:KeyProvider) throws {
        func read(_ path:String) throws -> Data? { try Self.bytes(Self.child(support,path)) }
        func open(_ path:String) throws -> Data? {
            let type = try Self.store(path,scope)
            guard consent.contains(type), let bytes = try read(path) else { return nil }
            return try AES.GCM.open(.init(combined:bytes),using:key(type,false),authenticating:Self.associated(path))
        }
        if consent.contains(.vault), let bytes = try read(Self.vault) {
            guard Self.validVault(bytes) else { throw Issue.invalid }
            records[Self.vault] = bytes
        }
        for path in Self.personal + Self.memories + [Self.diary(scope)] {
            if let bytes = try open(path) { records[path] = bytes }
        }
        // A separate iCloud switch never grants permission to sync a journal
        // or checkpoint to a server. Also respect each store's own restriction.
        if let data = try open(Self.journal) {
            var body = try Self.object(data)
            if body["dotId"] as? String == "personal", var policy = body["policy"] as? Object,
               policy["cloudSyncAuthorized"] as? Bool == true {
                policy["cloudSyncAuthorized"] = false
                body["policy"] = policy
                let entries = body["entries"] as? [Object] ?? []
                let allowed = entries.filter {
                    $0["syncAuthorized"] as? Bool == true && $0["sensitivity"] as? String != "localOnlyPrivate"
                }
                // Derived text can quote a withheld entry. Leave it on the
                // device if the complete source set was not authorized.
                if allowed.count != entries.count {
                    for field in ["knowledgeNodes","dreamingSessions","checkpoints"] { body[field] = [Object]() }
                }
                body["entries"] = allowed.map { entry in
                    var copy = entry
                    copy["syncAuthorized"] = false
                    copy["conflictSnapshot"] = nil
                    return copy
                }
                body["syncCursor"] = 0
                body["lastSyncedAt"] = nil
                records[Self.journal] = try JSONSerialization.data(withJSONObject:body)
            }
        }
        if let data = try open(Self.ledger) {
            var body = try Self.object(data)
            if body["dotId"] as? String == "personal", body["cloudBackupAuthorized"] as? Bool == true {
                body["cloudBackupAuthorized"] = false
                body["syncCursor"] = 0
                body["lastSyncedAt"] = nil
                guard let manifests = body["manifests"] as? [Object] else { throw Issue.invalid }
                for manifest in manifests {
                    guard let hashes = manifest["blobHashes"] as? [String:String] else { throw Issue.invalid }
                    for digest in hashes.values {
                        let path = Self.blobs+digest+".cblob"
                        if records[path] != nil { continue }
                        guard let bytes = try open(path), Self.hash(bytes) == digest else { throw Issue.invalid }
                        records[path] = bytes
                    }
                }
                records[Self.ledger] = try JSONSerialization.data(withJSONObject:body)
            }
        }
        if consent.contains(.knowledge), let bytes = try read("Knowledge/libraries.json") {
            guard let libraries = try JSONSerialization.jsonObject(with:bytes) as? [Object] else { throw Issue.invalid }
            var present = [Object]()
            for library in libraries {
                guard let id = library["id"] as? String, library["file"] as? String == id+".zim" else { throw Issue.invalid }
                if try stream("Knowledge/"+id+".zim",support) { present.append(library) }
            }
            if !present.isEmpty { records["Knowledge/libraries.json"] = try JSONSerialization.data(withJSONObject:present) }
        }
        if consent.contains(.mesh) { try mesh(support,defaults) }
        if consent.contains(.browser) { try browser(support,defaults) }
        if consent.contains(.memories) { preferences["display.botProfile"] = defaults.data(forKey:"display.botProfile") }
    }

    @discardableResult private mutating func stream(_ path:String,_ support:URL) throws -> Bool {
        let url = try File(path:path,length:0).source(support)
        guard Self.manager.fileExists(atPath:url.path), try Self.permittedContents(url),
              let count = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize else { return false }
        files[UUID()] = File(path:path,length:UInt64(count))
        return true
    }

    private mutating func browser(_ support:URL,_ defaults:UserDefaults) throws {
        if let bytes = try Self.bytes(Self.child(support,"browser-visits.json")) {
            guard let pages = try JSONSerialization.jsonObject(with:bytes) as? [Object] else { throw Issue.invalid }
            let safe:[Object] = pages.compactMap { page in
                guard let raw = page["url"] as? String, var url = URLComponents(string:raw),
                      ["http","https"].contains(url.scheme), url.host != nil else { return nil }
                // URL paths, queries and fragments can all embed access tokens.
                url.user = nil; url.password = nil; url.path = ""; url.query = nil; url.fragment = nil
                guard let site = url.string, let id = page["id"] as? String, let at = page["at"] as? NSNumber else { return nil }
                return ["id":id,"url":site,"title":url.host ?? site,"at":at]
            }
            if !safe.isEmpty { records["browser-visits.json"] = try JSONSerialization.data(withJSONObject:safe) }
        }
        if let data = defaults.data(forKey:"browser.settings") {
            let body = try Self.object(data).filter { ["block","secret","shield","calm","scriptless","engine","tor","steps","seconds"].contains($0.key) }
            preferences["browser.settings"] = try JSONSerialization.data(withJSONObject:body)
        }
    }

    private mutating func mesh(_ support:URL,_ defaults:UserDefaults) throws {
        if let bytes = defaults.data(forKey:"starmesh.settings") {
            let settings = try Self.object(bytes).filter {
                ["name","sight","receive","receipts","sharePace","relayPace","store","space","battery","mindMinutes","mindCharging","notices","muted","life"].contains($0.key)
            }
            preferences["starmesh.settings"] = try JSONSerialization.data(withJSONObject:settings)
        }
        if let bytes = try Self.bytes(Self.child(support,"StarMesh/people")) {
            let groups:[[Object]] = try Self.unpack(bytes)
            guard let people = groups.first else { throw Issue.invalid }
            // Preserve names and public cards, never the halves of shared
            // secrets, routing addresses, trust grants or live sessions.
            let contacts = people.map { person -> Object in
                var card = person.filter { ["id","name","key","nick","seen"].contains($0.key) }
                card["trust"] = (person["trust"] as? String == "blocked") ? "blocked" : "stranger"
                card["address"] = ""
                for key in ["mine","theirs","box"] { card[key] = Data() }
                return card
            }
            records["StarMesh/people"] = try Self.plist([contacts])
        }
        var kept = Set<String>()
        for name in try Self.list(support,"StarMesh/Chats") where Self.digest(name) {
            let path = "StarMesh/Chats/"+name
            guard let bytes = try Self.bytes(Self.child(support,path)) else { continue }
            let rows:[Object] = try Self.unpack(bytes)
            guard var chat = rows.first, var entries = chat["entries"] as? [Object] else { throw Issue.invalid }
            for i in entries.indices {
                // A restored transcript must never retry sends or re-offer a file.
                entries[i]["tries"] = 200
                entries[i]["seen"] = true
                let file = entries[i].removeValue(forKey:"file") as? String
                guard var note = entries[i]["note"] as? Object, var piece = note["piece"] as? Object else { continue }
                let original = piece["name"] as? String ?? ""
                piece["parcel"] = nil
                piece["data"] = nil
                if Self.permitted(original), let file, Self.permitted(file),
                   Self.digest((file as NSString).deletingPathExtension,24) {
                    if !kept.contains(file), try stream("StarMesh/Files/"+file,support) { kept.insert(file) }
                    if kept.contains(file) { entries[i]["file"] = file }
                    note["piece"] = piece
                } else { note["piece"] = nil }
                entries[i]["note"] = note
            }
            chat["entries"] = entries
            records[path] = try Self.plist([chat])
        }
        for id in try Self.list(support,"StarMesh/Received") where Self.digest(id) {
            let path = "StarMesh/Received/"+id
            for name in try Self.list(support,path) where Self.permitted(name) { try stream(path+"/"+name,support) }
        }
        for id in try Self.list(support,"StarMesh/Library") where Self.digest(id) || UUID(uuidString:id) != nil {
            let path = "StarMesh/Library/"+id
            guard let label = try Self.bytes(Self.child(support,path+"/label")) else { continue }
            let rows:[Object] = try Self.unpack(label)
            guard let kind = rows.first?["kind"] as? String, ["file","library"].contains(kind),
                  let name = rows.first?["name"] as? String, name != "label", Self.permitted(name) else { continue }
            if try stream(path+"/"+name,support) { try stream(path+"/label",support) }
        }
        // Only committed chain history. Pending transactions, station profiles,
        // relay queues, wallets, activation codes and EIDs are not portable.
        for id in try Self.list(support,"StarMesh/Chains") where Self.digest(id) {
            let path = "StarMesh/Chains/"+id
            for name in try Self.list(support,path) where ["first","snapshot","votes"].contains(name) ||
                (name.first == "b" && Self.digest(String(name.dropFirst()))) { try stream(path+"/"+name,support) }
        }
    }

    func install(support:URL,scope:String,staging:URL,consent:Set<Extra>,key:KeyProvider,
                 folder:(URL)throws->Void,stage:(Data,URL,String?)throws->Void,move:(URL,URL)->Void) throws -> [String:Data] {
        let manager = Self.manager
        let hasLedger = try consent.contains(.checkpoints) && manager.fileExists(atPath:Self.child(support,Self.ledger).path)
        var destinations = Set<URL>()
        func prepare(_ path:String) throws -> URL {
            let url = try Self.child(support,path)
            guard destinations.insert(url).inserted else { throw Issue.invalid }
            var directory = support
            for part in path.split(separator:"/").dropLast() {
                directory.appendPathComponent(String(part),isDirectory:true)
                try folder(directory)
            }
            return url
        }
        for (id,file) in files where consent.contains(file.store) {
            let source = staging.appending(path:id.uuidString)
            guard try source.resourceValues(forKeys:[.fileSizeKey]).fileSize.map(UInt64.init) == file.length,
                  try file.source(support) == prepare(file.path) else { throw Issue.invalid }
            let target = try file.source(support)
            if !manager.fileExists(atPath:target.path) { move(source,target) }
        }
        for (path,bytes) in records {
            let type = try Self.store(path,scope)
            guard consent.contains(type) else { continue }
            if type == .checkpoints && hasLedger { continue }
            let target = try prepare(path)
            switch type {
            case .vault:
                guard Self.validVault(bytes) else { throw Issue.invalid }
                try stage(bytes,target,nil)
            case .browser,.knowledge:
                try stage(bytes,target,"list")
            case .mesh:
                if path == "StarMesh/people", let local = try Self.bytes(target) {
                    let current:[[Object]] = try Self.unpack(local), incoming:[[Object]] = try Self.unpack(bytes)
                    let people = try Self.join(current.first ?? [],incoming.first ?? [])
                    try stage(Self.plist([people]),target,"replace")
                } else { try stage(bytes,target,nil) }
            case .personal,.memories,.journal,.checkpoints,.diary:
                let aad = Self.associated(path)
                var data = bytes
                if let local = try Self.bytes(target) {
                    guard type == .personal else { continue }
                    let clear = try AES.GCM.open(.init(combined:local),using:key(type,false),authenticating:aad)
                    data = try Self.plist(Self.join(Self.unpack(clear),Self.unpack(bytes)))
                }
                guard let sealed = try AES.GCM.seal(data,using:key(type,true),authenticating:aad).combined else { throw Issue.invalid }
                try stage(sealed,target,type == .personal ? "replace" : nil)
            default: throw Issue.invalid
            }
        }
        var result = [String:Data]()
        if consent.contains(.mesh) { result["starmesh.settings"] = preferences["starmesh.settings"] }
        if consent.contains(.browser) { result["browser.settings"] = preferences["browser.settings"] }
        if consent.contains(.memories) { result["display.botProfile"] = preferences["display.botProfile"] }
        return result
    }

    private static func join(_ left:[Object],_ right:[Object]) throws -> [Object] {
        var seen = Set<String>()
        return try (left+right).filter { item in
            guard let id = item["id"] as? String, !id.isEmpty else { throw Issue.invalid }
            return seen.insert(id).inserted
        }
    }
}
