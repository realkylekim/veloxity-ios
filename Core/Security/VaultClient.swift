import Foundation
import CryptoKit
import Sodium
import Clibsodium

enum VaultFormat {
    static let invalid = ChatFault(status:0,message:"Vault integrity or format check failed.")
    static func bytes(_ value:Any?) throws -> Data {
        guard let s = value as? String,let d = Data(base64Encoded:s) else { throw invalid }; return d
    }
    static func random(_ count:Int) throws -> Data {
        var buffer = [UInt8](repeating:0,count:count)
        guard SecRandomCopyBytes(kSecRandomDefault,count,&buffer) == errSecSuccess else { throw invalid }
        return Data(buffer)
    }
    static func keys(_ password:String,salt:Data) throws -> (Data,Data,Data) {
        guard salt.count == 16 else { throw invalid }
        var ikm = [UInt8](repeating:0,count:32)
        defer { ikm.withUnsafeMutableBytes{ sodium_memzero($0.baseAddress,$0.count) } }
        let code = password.withCString { pwd in
            salt.withUnsafeBytes { saltBytes in crypto_pwhash(&ikm,32,pwd,UInt64(password.utf8.count),saltBytes.bindMemory(to:UInt8.self).baseAddress!,3,19456*1024,crypto_pwhash_alg_argon2id13()) }
        }
        guard code == 0 else { throw invalid }
        func derive(_ name:String)->Data {
            HKDF<SHA512>.deriveKey(inputKeyMaterial:SymmetricKey(data:ikm),salt:salt,info:Data("veloxity.si/e2ee/\(name)/v1".utf8),outputByteCount:32).withUnsafeBytes{Data($0)}
        }
        return (derive("kek"),derive("proof"),derive("share"))
    }
    static func aad(_ label:String,_ id:String) throws -> [UInt8] {
        guard var uuid = UUID(uuidString:id)?.uuid else { throw invalid }
        return Array(label.utf8)+[0]+withUnsafeBytes(of:&uuid){Array($0)}
    }
    static func seal(_ content:Data,key:Data,id:String,kind:String) throws -> Data {
        let frame = Data(SHA512.hash(data:content))+content
        guard let encrypted:[UInt8] = Sodium().aead.xchacha20poly1305ietf.encrypt(message:Array(frame),secretKey:Array(key),additionalData:try aad(kind,id)) else { throw invalid }
        return Data("VXE1".utf8)+Data(encrypted)
    }
    static func open(_ body:Data,hash:Data,key:Data,id:String,kind:String) throws -> Data {
        guard Data(SHA512.hash(data:body)) == hash, body.prefix(4) == Data("VXE1".utf8),
              let frame = Sodium().aead.xchacha20poly1305ietf.decrypt(nonceAndAuthenticatedCipherText:Array(body.dropFirst(4)),secretKey:Array(key),additionalData:try aad(kind,id)), frame.count>=64 else { throw invalid }
        let result = Data(frame.dropFirst(64)); guard Data(SHA512.hash(data:result)) == Data(frame.prefix(64)) else { throw invalid }; return result
    }
    static func record(_ record:Object,id:String,key:Data?,kind:String) throws -> Data {
        let body = try bytes(record["body"]), hash = try bytes(record["bodySha512"])
        guard Data(SHA512.hash(data:body)) == hash else { throw invalid }
        if record["sealed"] as? Bool == false { return body }
        guard let key else { throw ChatFault(status:0,message:"Unlock your vault first.") }
        let dek = try open(bytes(record["wrappedDek"]),hash:bytes(record["wrappedDekSha512"]),key:key,id:id,kind:"dek")
        return try open(body,hash:hash,key:dek,id:id,kind:kind)
    }
    static func wrap(_ data:Data,id:String,key:Data?,kind:String) throws -> Object {
        guard let key else { return ["body":data.base64EncodedString(),"wrappedDek":NSNull(),"sealed":false] }
        let dek = try random(32)
        return ["body":try seal(data,key:dek,id:id,kind:kind).base64EncodedString(),"wrappedDek":try seal(dek,key:key,id:id,kind:"dek").base64EncodedString(),"sealed":true]
    }
}

extension LocalThread {
    static func imported(_ obj:Object) throws -> LocalThread {
        guard let id = (obj["id"] as? String).flatMap(UUID.init(uuidString:)), let title = obj["title"] as? String, let turns = obj["turns"] as? [Object] else { throw VaultFormat.invalid }
        var t = LocalThread(id:id,title:title,bot:obj["iosBot"] as? Bool)
        t.archived = obj["iosArchived"] as? Bool
        t.updated = Date(timeIntervalSince1970:(obj["updatedAt"] as? Double ?? 0)/1000)
        t.deleted = (obj["deletedAt"] as? Double).map{Date(timeIntervalSince1970:$0/1000)}
        t.project = obj["projectId"] as? String; t.memory = (obj["memory"] as? [Object])?.compactMap{$0["text"] as? String}.joined(separator:"\n")
        t.instruction = obj["instruction"] as? String ?? ""; t.pinned = obj["pinned"] as? Bool ?? false
        t.tags = (obj["tags"] as? [Object] ?? []).compactMap{$0["label"] as? String}
        let bookmarks = Set((obj["bookmarks"] as? [String] ?? []).map{$0.lowercased()})
        t.turns = try turns.map { row in
            guard let id = (row["id"] as? String).flatMap(UUID.init(uuidString:)), let role = row["role"] as? String, ["assistant","user"].contains(role), let content = row["content"] as? String else { throw VaultFormat.invalid }
            var turn = LocalTurn(id:id,role:role,content:content)
            turn.at = (row["at"] as? NSNumber)?.int64Value
            turn.failed = row["failed"] as? Bool
            if let emoji = row["iosReaction"] as? String, LocalTurn.reactions.contains(emoji) {
                turn.reaction = emoji
            }
            if role == "user", let emoji = row["iosDotReaction"] as? String, LocalTurn.reactions.contains(emoji) {
                turn.dotReaction = emoji
            }
            turn.bookmarked = bookmarks.contains(id.uuidString.lowercased()); turn.costMicros = row["costMicros"] as? Int
            turn.files = try (row["files"] as? [Object] ?? []).map{ f in
                guard let fid = (f["id"] as? String).flatMap(UUID.init(uuidString:)),let name = f["name"] as? String else { throw VaultFormat.invalid }
                return LocalAttachment(id:fid,name:name,mime:f["mediaType"] as? String ?? "application/octet-stream")
            }; return turn
        }
        t.original = try JSONSerialization.data(withJSONObject:obj); return t
    }
    mutating func removeMessage(_ id: UUID) throws {
        guard let index = turns.firstIndex(where: { $0.id == id }) else { throw VaultFormat.invalid }
        let removed = turns.remove(at:index)
        if index == 0 && title == String(removed.excerpt.prefix(56)) {
            title = turns.first.map { String($0.excerpt.prefix(56)) } ?? L10n.string("New conversation", table: .common)
        }
        // An imported thread retains its original payload to preserve unknown fields.
        // Rebuild that payload as well so removed text cannot survive an export.
        if original != nil { original = try JSONSerialization.data(withJSONObject:wire()) }
    }

    func wire() throws -> Object {
        var obj = original.flatMap{try? JSONSerialization.jsonObject(with:$0) as? Object} ?? [:]
        let prior = obj["turns"] as? [Object] ?? []
        obj["id"] = id.uuidString.lowercased(); obj["title"] = title; obj["lane"] = obj["lane"] ?? "reason-1"
        obj["updatedAt"] = Int64(updated.timeIntervalSince1970*1000); obj["deletedAt"] = deleted.map{Int64($0.timeIntervalSince1970*1000)}
        obj["iosBot"] = bot
        obj["iosArchived"] = archived
        obj["projectId"] = project
        if let memory {
            let old = obj["memory"] as? [Object] ?? []
            obj["memory"] = memory.split(separator:"\n").map(String.init).map{ point in old.first{$0["text"] as? String == point} ?? ["id":UUID().uuidString.lowercased(),"text":point,"at":Int64(updated.timeIntervalSince1970*1000)] }
        }
        obj["instruction"] = instruction; obj["pinned"] = pinned
        let priorTags = obj["tags"] as? [Object] ?? []
        obj["tags"] = tags.map{ name in priorTags.first{$0["label"] as? String == name} ?? ["label":name,"color":"slate","id":UUID().uuidString.lowercased()] }
        obj["bookmarks"] = turns.filter(\.bookmarked).map{$0.id.uuidString.lowercased()}
        obj["turns"] = turns.map{ turn -> Object in
            var v = prior.first{ ($0["id"] as? String)?.lowercased() == turn.id.uuidString.lowercased() } ?? [:]
            v["id"] = turn.id.uuidString.lowercased(); v["role"] = turn.role; v["content"] = turn.content; v["costMicros"] = turn.costMicros
            v["at"] = turn.at
            v["failed"] = turn.failed
            v["iosReaction"] = turn.reaction
            v["iosDotReaction"] = turn.dotReaction
            let oldFiles = v["files"] as? [Object] ?? []
            v["files"] = turn.files.map{ f in oldFiles.first{($0["id"] as? String)?.lowercased() == f.id.uuidString.lowercased()} ?? ["id":f.id.uuidString.lowercased(),"name":f.name,"mediaType":f.mime,"size":f.size ?? 0] }
            return v
        }
        return obj
    }
}

@MainActor
final class VaultClient {
    let api:ChatAPI
    var owner = ""
    private var kek:Data?
    init(api:ChatAPI) { self.api = api }
    func lock() { if let n = kek?.count { kek?.resetBytes(in:0..<n) }; kek = nil }
    func scope(_ id:String) { if id != owner { lock(); owner = id } }
    var unlocked:Bool { kek != nil }
    func sealed(_ status:Object) -> Bool {
        if status["mode"] as? String == "tenant" { return status["tenantE2ee"] as? Bool == true }
        return status["improveModel"] as? Bool != true && status["vaultRevoked"] as? Bool != true && status["e2eeEnabled"] as? Bool != false
    }
    func unlock(_ password:String,status:Object,gate:String = "") async throws {
        let id = owner
        guard let kdf = status["kdf"] as? Object,kdf["memoryKib"] as? Int == 19456,kdf["iterations"] as? Int == 3,kdf["parallelism"] as? Int == 1,(kdf["hashLength"] as? Int ?? 32)==32 else { throw VaultFormat.invalid }
        let salt = try VaultFormat.bytes(kdf["salt"])
        let keys = try await Task.detached{ try VaultFormat.keys(password,salt:salt) }.value
        let challenge = try await api.json("vault/challenge","POST",["replace":false,"gate":gate])
        guard let challengeID = challenge["id"] as? String else { throw VaultFormat.invalid }
        if status["envelope"] as? Bool != true {
            guard var verifier = status["verifier"] as? Object else { throw VaultFormat.invalid }
            verifier["sealed"] = true
            do {
                let plain = try VaultFormat.record(verifier,id:id,key:keys.0,kind:"verifier")
                guard plain == Data("veloxity.si/e2ee/verifier/v1".utf8) else { throw VaultFormat.invalid }
            } catch {
                _ = try? await api.json("vault/challenge/miss","POST",["challengeId":challengeID])
                throw error
            }
            let share = try VaultFormat.random(32), client = try VaultFormat.seal(share,key:keys.2,id:id,kind:"share")
            _ = try await api.json("vault/upgrade","POST",["challengeId":challengeID,"salt":salt.base64EncodedString(),"memoryKib":19456,"iterations":3,"parallelism":1,"body":client.base64EncodedString(),"proofPublicKey":try Curve25519.Signing.PrivateKey(rawRepresentation:keys.1).publicKey.rawRepresentation.base64EncodedString(),"serverShare":Data(zip(keys.0,share).map(^)).base64EncodedString(),"passwordKind":status["passwordKind"] ?? "custom"])
            guard owner == id else { throw VaultFormat.invalid }; kek = keys.0; return
        }
        let signature = try Curve25519.Signing.PrivateKey(rawRepresentation:keys.1).signature(for:VaultFormat.bytes(challenge["nonce"]))
        let proof = try await api.json("vault/proof","POST",["challengeId":challengeID,"signature":signature.base64EncodedString()])
        let client = try VaultFormat.open(VaultFormat.bytes(status["clientShare"]),hash:VaultFormat.bytes(status["clientShareSha512"]),key:keys.2,id:id,kind:"share")
        let server = try VaultFormat.bytes(proof["serverShare"])
        guard id == owner,client.count == 32,server.count == 32 else { throw VaultFormat.invalid }
        kek = Data(zip(client,server).map(^))
    }
    func enroll(_ password:String) async throws {
        guard password.count >= 10,password.count <= 128 else { throw ChatFault(status:0,message:"Use 10–128 characters.") }
        let id = owner,salt = try VaultFormat.random(16)
        let keys = try await Task.detached{ try VaultFormat.keys(password,salt:salt) }.value
        let share = try VaultFormat.random(32)
        let client = try VaultFormat.seal(share,key:keys.2,id:id,kind:"share").base64EncodedString()
        _ = try await api.json("vault","POST",["salt":salt.base64EncodedString(),"memoryKib":19456,"iterations":3,"parallelism":1,"wrappedDek":client,"body":client,"proofPublicKey":try Curve25519.Signing.PrivateKey(rawRepresentation:keys.1).publicKey.rawRepresentation.base64EncodedString(),"serverShare":Data(zip(keys.0,share).map(^)).base64EncodedString(),"passwordKind":"custom"])
        guard owner == id else { throw VaultFormat.invalid }; kek = keys.0
    }
    func sync(_ archive:ChatArchive) async throws {
        let id = owner, status = try await api.json("vault")
        let encrypt = sealed(status), key = kek
        guard !encrypt || key != nil else { throw ChatFault(status:0,message:"Unlock your vault before syncing.") }
        let heads = try await api.json("vault/conversations")["items"] as? [Object] ?? []
        var versions:[UUID:Double] = [:]
        for head in heads {
            try Task.checkCancellation()
            guard id == owner,let uuid = (head["id"] as? String).flatMap(UUID.init(uuidString:)) else { throw VaultFormat.invalid }
            let timestamp = max(head["updatedAt"] as? Double ?? 0, head["deletedAt"] as? Double ?? 0)
            versions[uuid] = timestamp
            if let local = archive.threads.first(where:{$0.id == uuid}), local.locked == true || local.turns.contains(where:{ $0.deviceOnly == true }) || (local.updated.timeIntervalSince1970*1000).rounded() >= timestamp { continue }
            let record = try await api.json("vault/conversations/"+uuid.uuidString.lowercased())
            let raw = try VaultFormat.record(record,id:uuid.uuidString,key:key,kind:"body")
            guard id == owner,var json = try JSONSerialization.jsonObject(with:raw) as? Object else { throw VaultFormat.invalid }
            json["deletedAt"] = head["deletedAt"]; let t = try LocalThread.imported(json)
            guard t.id == uuid else { throw VaultFormat.invalid }
            try archive.store(t)
        }
        for t in archive.threads where !t.turns.contains(where:{ $0.deviceOnly == true }) && t.locked != true && (versions[t.id] ?? -1) < (t.updated.timeIntervalSince1970*1000).rounded(.down) {
            try Task.checkCancellation()
            guard id == owner else { throw VaultFormat.invalid }
            let uuid = t.id.uuidString.lowercased()
            for f in t.turns.flatMap(\.files) {
                let url = archive.folder.appendingPathComponent(f.id.uuidString)
                if !FileManager.default.fileExists(atPath:url.path) { continue }
                let fid = f.id.uuidString.lowercased()
                var payload = try VaultFormat.wrap(Data(contentsOf:url),id:fid,key:encrypt ? key:nil,kind:"file")
                payload["conversationId"] = uuid
                if !encrypt { payload["name"] = f.name; payload["mediaType"] = f.mime }
                try await upload("vault/files/"+fid,payload)
            }
            let obj = try t.wire()
            var payload = try VaultFormat.wrap(JSONSerialization.data(withJSONObject:obj),id:uuid,key:encrypt ? key:nil,kind:"body")
            payload["updatedAt"] = obj["updatedAt"]; payload["deletedAt"] = obj["deletedAt"] ?? NSNull()
            try await upload("vault/conversations/"+uuid,payload)
        }
    }
    private func upload(_ path:String,_ payload:Object) async throws {
        let result = try await api.json(path,"PUT",payload)
        for (name,hash) in [("body","bodySha512"),("wrappedDek","wrappedDekSha512")] where payload[name] is String {
            guard try Data(SHA512.hash(data:VaultFormat.bytes(payload[name]))) == VaultFormat.bytes(result[hash]) else { throw VaultFormat.invalid }
        }
    }
    func download(_ file:LocalAttachment,to archive:ChatArchive) async throws {
        let id = file.id.uuidString.lowercased(),record = try await api.json("vault/files/"+id)
        try VaultFormat.record(record,id:id,key:kek,kind:"file").write(to:archive.folder.appendingPathComponent(file.id.uuidString),options:[.atomic,.completeFileProtection])
    }
}
