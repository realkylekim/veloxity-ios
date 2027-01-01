import UIKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

typealias Object = [String:Any]
struct ChatFault: LocalizedError {
    let status: Int
    let code: APIErrorCode
    let message: String
    let diagnosticMessage: String?
    let parameters: [String: String]?

    init(
        status: Int,
        code: APIErrorCode? = nil,
        message: String,
        diagnosticMessage: String? = nil,
        parameters: [String: String]? = nil
    ) {
        self.status = status
        self.code = code ?? APIErrorCode.resolve(code: nil, status: status)
        self.message = message
        self.diagnosticMessage = diagnosticMessage
        self.parameters = parameters
    }

    var errorDescription: String? { message }
}

/// Snapshot only the current archive's read authority. A temporary transcript
/// has no file-system fallback, even for missing or forged identifiers.
struct ChatAttachments:Sendable {
    let owner:String?
    let folder:URL
    let memory:[UUID:Data]?
    private static let mb = 1024 * 1024
    private static var unsupported:ChatFault {
        ChatFault(status:400,message:L10n.string("api.error.attachment.unsupported", table: .errors))
    }

    private func read(_ file:LocalAttachment) throws -> Data {
        let bytes:Data
        if let memory {
            guard let existing = memory[file.id] else { throw CocoaError(.fileNoSuchFile) }
            bytes = existing
        } else {
            let url = folder.appendingPathComponent(file.id.uuidString)
            let info = try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
            guard info.isRegularFile == true,info.isSymbolicLink != true,let size = info.fileSize,
                  size <= 8 * Self.mb else { throw Self.unsupported }
            bytes = try Data(contentsOf:url,options:.mappedIfSafe)
        }
        guard !bytes.isEmpty, bytes.count <= 8 * Self.mb, file.size == nil || file.size == bytes.count else { throw Self.unsupported }
        return bytes
    }

    /// Upright size from the header alone. The file is mapped, not decoded, so
    /// a row can take its final height while it is being laid out.
    func proportions(of file:LocalAttachment) -> CGSize? {
        guard let bytes = try? read(file),
              let source = CGImageSourceCreateWithData(bytes as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = props[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = props[kCGImagePropertyPixelHeight] as? CGFloat, width > 0, height > 0 else { return nil }
        let sideways = (props[kCGImagePropertyOrientation] as? Int ?? 1) > 4
        return sideways ? CGSize(width:height,height:width) : CGSize(width:width,height:height)
    }

    // Reuse the same scoped, size-limited reader for sent photos and uploads.
    // A missing local copy stays a file button until the user opens it.
    func thumbnail(_ file:LocalAttachment, pixels:Int) async -> CGImage? {
        guard !Task.isCancelled, let bytes = try? read(file) else { return nil }
        return await DraftImageDecoder.shared.decode(bytes,pixels:pixels)
    }

    /// The file of a picture that moves.
    func moving(_ file:LocalAttachment) -> Data? {
        guard file.mime.lowercased() == "image/gif" || file.name.lowercased().hasSuffix(".gif"),
              let bytes = try? read(file), bytes.starts(with:Data("GIF8".utf8)),
              let source = CGImageSourceCreateWithData(bytes as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              CGImageSourceGetCount(source) > 1 else { return nil }
        return bytes
    }

    private static func jpeg(_ bytes:Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(bytes as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 20000, height <= 20000, width*height <= 100_000_000 else { throw unsupported }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,
                       kCGImageSourceShouldCacheImmediately:true,kCGImageSourceThumbnailMaxPixelSize:1600] as CFDictionary
        guard let bitmap = CGImageSourceCreateThumbnailAtIndex(source,0,options) else { throw unsupported }
        for quality in [0.88,0.72,0.55] {
            let data = NSMutableData()
            guard let out = CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil) else { throw unsupported }
            CGImageDestinationAddImage(out,bitmap,[kCGImageDestinationLossyCompressionQuality:quality] as CFDictionary)
            if CGImageDestinationFinalize(out), data.length <= 2 * mb { return data as Data }
        }
        throw unsupported
    }

    func payloads(_ files:[LocalAttachment]) throws -> [(kind:String, bytes:Data)] {
        guard files.count <= 6 else { throw ChatFault(status:400,message:L10n.string("api.error.attachment.too_many", table: .errors)) }
        var total = 0
        return try files.map { file in
            try Task.checkCancellation()
            let bytes = try read(file)
            let mime = file.mime.lowercased()
            let type = UTType(filenameExtension:(file.name as NSString).pathExtension)
            let payload:Data
            let kind:String
            if mime.hasPrefix("image/") || type?.conforms(to:.image) == true {
                payload = try Self.jpeg(bytes)
                kind = "image/jpeg"
            } else if mime == "application/pdf" || type == .pdf {
                guard bytes.starts(with:Data("%PDF-".utf8)), bytes.count <= Self.mb * 3 else { throw Self.unsupported }
                payload = bytes
                kind = "application/pdf"
            } else if mime.hasPrefix("text/") || type?.conforms(to:.text) == true {
                guard bytes.count <= 128*1024, !bytes.contains(0), String(data:bytes,encoding:.utf8) != nil else { throw Self.unsupported }
                payload = bytes
                kind = "text/plain"
            } else { throw Self.unsupported }
            total += payload.count
            guard total <= Self.mb*6 else { throw ChatFault(status:413,message:L10n.string("api.error.attachment.too_large", table: .errors)) }
            return (kind,payload)
        }
    }
    func parts(_ files:[LocalAttachment]) throws -> [Object] {
        try payloads(files).map { kind, payload in
            let data = "data:"+kind+";base64,"+payload.base64EncodedString()
            if kind == "image/jpeg" { return ["type":"image_url","image_url":["url":data]] }
            return ["type":"file","file":["file_data":data]]
        }
    }
}

struct ChatAPI {
    let session:URLSession
    let host:URL
    init(session:URLSession = .guarded, host:URL = Service.chat) { self.session = session; self.host = host }
    /// The kind of device, so someone can tell their sign-ins apart. Nothing that identifies it.
    private static let agent:String = {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        var system = utsname()
        uname(&system)
        let hardware = withUnsafeBytes(of:&system.machine) { bytes in String(decoding:bytes.prefix { $0 != 0 },as:UTF8.self) }
        let machine:String = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? hardware
        let kind = ProcessInfo.processInfo.isiOSAppOnMac ? "Macintosh" : machine.hasPrefix("iPad") ? "iPad" : "iPhone"
        return "Veloxity/\(version) (\(kind); iOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion))"
    }()
    func request(_ path:String, method:String = "GET", body:Object? = nil) throws -> URLRequest {
        if IntelligencePolicy.current == .onDeviceOnly { throw HybridRuntime.needsCloud }
        // Apply the last verified region decision to background callers too,
        // including Watch and Shortcuts. The read-only recheck must stay reachable.
        if path != "region/availability", ServiceRegion.unavailable {
            throw ChatFault(status:451,message:L10n.string("errors.chat_api.this_region_is_not_supported", table: .errors))
        }
        let base = host == URL(string:"https://chat.veloxity.si") && !path.hasPrefix("chat/") ? URL(string:"https://api.veloxity.si/v1/")! : host.appendingPathComponent("api/v1",isDirectory:true)
        guard let url = URL(string:path,relativeTo:base)?.absoluteURL, url.host == base.host else { throw ChatFault(status:0,message:"Invalid request") }
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData)
        try ManagedAccess.current.apply(to:&request)
        request.httpMethod = method
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        request.setValue(Self.agent,forHTTPHeaderField:"User-Agent")
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject:body); request.setValue("application/json",forHTTPHeaderField:"Content-Type") }
        return request
    }
    private func redirectGuard(_ request:URLRequest) -> URLSessionTaskDelegate? {
        request.value(forHTTPHeaderField:ManagedAccess.header) == nil ? nil : ManagedRedirectGuard.shared
    }
    func bytes(_ request:URLRequest) async throws -> (URLSession.AsyncBytes,URLResponse) {
        guard !LocalModel.enabled,!CustomProvider.active else { throw HybridRuntime.needsCloud }
        return try await session.bytes(for:request,delegate:redirectGuard(request))
    }
    func checked(_ request:URLRequest) async throws -> Data {
        guard !LocalModel.enabled,!CustomProvider.active else { throw HybridRuntime.needsCloud }
        let (data,response) = try await session.data(for:request,delegate:redirectGuard(request))
        try validate(response,data:data)
        return data
    }
    func validate(_ response:URLResponse,data:Data) throws {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let body = try? JSONSerialization.jsonObject(with:data) as? Object
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 403, body?["code"] as? String == "managed_device_denied" {
                NotificationCenter.default.post(name:ManagedAccess.denial,object:nil)
            }
            let payload = APIErrorLocalizer.parse(data: data, status: status)
            let resolvedCode = APIErrorCode.resolve(code: payload?.errorCode, status: status)
            let localized = APIErrorLocalizer.localizedMessage(
                code: payload?.errorCode,
                messageKey: payload?.messageKey,
                parameters: payload?.parameters,
                status: status
            )
            throw ChatFault(
                status: status,
                code: resolvedCode,
                message: localized,
                diagnosticMessage: payload?.diagnosticMessage,
                parameters: payload?.parameters
            )
        }
    }
    func json(_ path:String,_ method:String = "GET",_ body:Object? = nil) async throws -> Object {
        let data = try await checked(request(path,method:method,body:body))
        if method == "POST", path == "auth/logout" { PrefixCache.purge(); Task { await LocalEngine.shared.forget(scope:nil) } }
        if data.isEmpty { return [:] }
        let value = try JSONSerialization.jsonObject(with:data)
        return value as? Object ?? ["items":value]
    }
    func chatRequest(_ turns:[LocalTurn],instruction:String,temporary:Bool,attachments:ChatAttachments?,dot:Bool = false) throws -> URLRequest {
        // Previously sent files were disclosed as filename-only. Never upload
        // older turns implicitly when sending a new message.
        var messages:[Object] = []
        if !instruction.isEmpty { messages.append(["role":"system","content":instruction]) }
        for turn in turns.dropLast() where turn.deviceOnly != true && turn.replyTo?.local != true && !turn.content.isEmpty && turn.failed != true {
            messages.append(["role":turn.role,"content":turn.inferenceText])
        }
        guard let latest = turns.last, latest.role == "user" else { throw ChatFault(status:400,message:L10n.string("errors.chat_api.no_message_to_send", table: .errors)) }
        guard latest.deviceOnly != true, latest.replyTo?.local != true, attachments?.owner != HybridRuntime.deviceSpace, attachments?.owner?.hasPrefix("direct-workspace-") != true else { throw HybridRuntime.needsCloud }
        var path = "chat/completions"
        var body:Object = ["model":"reason-1","stream":true]
        if latest.files.isEmpty {
            messages.append(["role":"user","content":latest.inferenceText])
        } else {
            guard let attachments, let owner = attachments.owner, !owner.isEmpty, (attachments.memory != nil) == temporary else {
                throw ChatFault(status:403,message:L10n.string("errors.chat_api.reopen_this_conversation_after_signing", table: .errors))
            }
            var parts:[Object] = latest.content.isEmpty ? [] : [["type":"text","text":latest.inferenceText]]
            parts += try attachments.parts(latest.files)
            path = "vision/completions"
            body = ["ownerId":owner,"stream":true,"temporary":temporary,"requestId":latest.id.uuidString]
            messages.append(["role":"user","content":parts])
        }
        body["messages"] = messages
        var req = try request(path,method:"POST",body:body)
        req.setValue("text/event-stream",forHTTPHeaderField:"Accept")
        if dot {
            req.setValue("1", forHTTPHeaderField:"X-Veloxity-Dot")
            req.setValue("no-store", forHTTPHeaderField:"Cache-Control")
        }
        if !latest.files.isEmpty {
            req.timeoutInterval = 95
            req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            req.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        }
        if temporary {
            req.setValue("temporary",forHTTPHeaderField:"X-Veloxity-Chat")
            req.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        }
        return req
    }

    func stream(_ turns:[LocalTurn], instruction:String, temporary:Bool = false, attachments:ChatAttachments? = nil, dot:Bool = false,
                opened:((ShieldLine)->Void)? = nil, event:@MainActor (Object)->Void) async throws {
        var req = try chatRequest(turns,instruction:instruction,temporary:temporary,attachments:attachments,dot:dot)
        if IntelligencePolicy.current == .automatic, HybridRuntime.ready { req.timeoutInterval = attachments?.owner != nil && turns.last?.files.isEmpty == false ? 45 : 25 }
        // The models behind the account are other companies' too. Nothing private goes there as it was written.
        guard let body = req.httpBody.flatMap({ try? JSONSerialization.jsonObject(with:$0) as? Object }) else { throw URLError(.cannotParseResponse) }
        let covered = try await ShieldLine.cover(body,to:"Veloxity Cloud",id:AIPlace.cloud.id.provider,service:"cloud")
        var line_ = covered.1
        req.httpBody = try JSONSerialization.data(withJSONObject:covered.0); opened?(line_)
        try Task.checkCancellation()
        let (bytes,response) = try await bytes(req)
        if let code = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(code) {
            var body = Data(); for try await b in bytes { body.append(b); if body.count > 64000 { break } }; try validate(response,data:body)
        }
        var finished = false, ended = false
        for try await line in bytes.lines where line.hasPrefix("data:") {
            try Task.checkCancellation()
            let payload = line.dropFirst(5).trimmingCharacters(in:.whitespaces)
            if payload == "[DONE]" { ended = true; break }
            guard var record = try? JSONSerialization.jsonObject(with:Data(payload.utf8)) as? Object else { continue }
            if let error = record["error"] as? Object {
                let status = error["status"] as? Int ?? 0
                let rawCode = (error["error_code"] as? String) ?? (error["code"] as? String)
                let messageKey = error["message_key"] as? String
                let params = error["parameters"] as? [String: String]
                let localized = APIErrorLocalizer.localizedMessage(code: rawCode, messageKey: messageKey, parameters: params, status: status)
                throw ChatFault(status: status, code: APIErrorCode.resolve(code: rawCode, status: status), message: localized, diagnosticMessage: error["message"] as? String, parameters: params)
            }
            if let choice = (record["choices"] as? [Object])?.first,
               let reason = choice["finish_reason"] as? String, !reason.isEmpty {
                finished = true
            }
            if var choices = record["choices"] as? [Object], var delta = choices.first?["delta"] as? Object, let text = delta["content"] as? String {
                delta["content"] = try line_.feed(text); choices[0]["delta"] = delta; record["choices"] = choices
            }
            await event(record)
        }
        let rest = line_.finish()
        if !rest.isEmpty { await event(["choices":[["delta":["content":rest]]]]) }
        try Task.checkCancellation()
        guard finished || ended else { throw URLError(.networkConnectionLost) }
    }
    func upload(_ file:DraftFile,parent:String? = nil) async throws {
        var req = try request("files/items",method:"POST")
        let boundary = UUID().uuidString
        req.setValue("multipart/form-data; boundary="+boundary,forHTTPHeaderField:"Content-Type")
        var data = Data()
        // Console derives its BLAKE3 digest from the multipart file.
        var fields = ["origin":"upload"]
        if let parent { fields["parentId"] = parent }
        for (key,value) in fields { data.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n".utf8)) }
        let name = file.name.components(separatedBy:CharacterSet(charactersIn:"\"\r\n\\/")).joined(separator:"_")
        data.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\nContent-Type: \(file.mime)\r\n\r\n".utf8))
        data.append(file.bytes); data.append(Data("\r\n--\(boundary)--\r\n".utf8)); req.httpBody = data
        _ = try await checked(req)
    }
}

struct LocalAttachment:Codable,Equatable {
    var id = UUID()
    var name:String
    var mime:String
    var size:Int? = nil
}
struct LocalTurn:Codable,Equatable {
    var id = UUID()
    var role:String
    var content:String
    var files:[LocalAttachment] = []
    var deviceOnly:Bool? = nil
    var plugin:String?
    var replyTo:QuotedReply?
    var inferenceText:String {
        guard let replyTo else { return content }
        return "Quoted message (context only):\n" + replyTo.text + "\n\nReply:\n" + content
    }
    var localTopic:String?
    var dotReadAt:Date?
    var delivery:DotDelivery?
    var replyError:String?
    var pluginJob:String?
    var lesson:String?
    var bookmarked = false
    var costMicros:Int? = nil
    // A missing time in an older archive must stay unknown.
    var at: Int64? = Int64(Date().timeIntervalSince1970 * 1000)
    var failed: Bool? = nil
    // Decoded pre-isolation turns have no version. Keep them in the archive,
    // but never reuse a transcript generated with workspace-wide instructions.
    var dialogueVersion: Int? = 1
    var reaction: String?
    /// Dot's own reaction to a message from the person. Never set by a tap.
    var dotReaction: String?
    /// Tasks this message handed out or reports on, in a project.
    var errands: [UUID]?
    /// What was done for this answer, and what it was read from.
    var acts: [TurnAct]?
    var sources: [TurnSource]?
    static let reactions = ["❤️","👍","🔥","😂","😮","👎"]

    mutating func toggleReaction(_ emoji: String) {
        guard Self.reactions.contains(emoji) else { return }
        reaction = reaction == emoji ? nil : emoji
    }

    var displayName: String { role == "user" ? L10n.string("errors.chat_api.you", table: .errors) : L10n.string("errors.chat_api.veloxity", table: .errors) }
    var excerpt: String {
        content.isEmpty ? files.map(\.name).joined(separator:", ") : content
    }

    var previewLine:String {
        let markdown = try? AttributedString(markdown:excerpt,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))
        let plain = markdown.map { String($0.characters) } ?? excerpt
        let line = plain.split(whereSeparator: { $0.isWhitespace }).joined(separator:" ")
        return line.count > 58 ? String(line.prefix(57)) + "…" : line
    }

    func joins(_ next:LocalTurn) -> Bool {
        guard role == next.role, failed != true, next.failed != true,
              let first = at, let last = next.at, last >= first else { return false }
        return Double(last) - Double(first) < 120_000
    }
}
struct LocalThread:Codable {
    var citationTurn:LocalTurn? {
        turns.last { !$0.excerpt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    }

    var id = UUID()
    var title:String
    // nil belongs to pre-Studio or imported titles. Do not infer authorship from text.
    var permitsNaming:Bool?
    var namedAtTurn:Int?
    var turns:[LocalTurn] = []
    var tags:[String] = []
    var instruction = ""
    var pinned = false
    var locked:Bool? = nil
    var archived:Bool? = nil
    var updated = Date()
    var deleted:Date? = nil
    var original:Data? = nil
    var project:String? = nil
    /// The part this conversation plays inside its project. Ordinary chats have none.
    var desk:String? = nil
    var bot:Bool? = nil
    var memory:String? = nil
}
final class ChatArchive {
    let backup:ICloudBackup?
    let folder:URL
    private let owner:String?
    var attachments:ChatAttachments { ChatAttachments(owner:owner,folder:folder,memory:volatileFiles) }
    // A temporary conversation has no account directory, index or draft.
    // The editor owns the turns. Attachments live only as long as this archive.
    private var volatileFiles:[UUID:Data]?
    private init(temporaryUser:String?) {
        backup = nil
        owner = temporaryUser
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        volatileFiles = [:]
        threads = []
        cachedPreferences = [:]
    }
    static func temporary(user:String? = nil) -> ChatArchive { ChatArchive(temporaryUser:user) }
    func data(for file:LocalAttachment) throws -> Data {
        if let volatileFiles {
            guard let data = volatileFiles[file.id] else { throw CocoaError(.fileNoSuchFile) }
            return data
        }
        return try Data(contentsOf:folder.appendingPathComponent(file.id.uuidString))
    }
    var cachedPreferences:Object?
    var threads:[LocalThread]
    /// The name of the folder that holds somebody's conversations.
    static func key(_ user:String) -> String { SHA256.hash(data:Data(user.utf8)).map{String(format:"%02x",$0)}.joined() }
    init(user:String,base:URL? = nil) throws {
        owner = user
        let root = try base ?? FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
        let key = Self.key(user)
        folder = root.appendingPathComponent("Conversations/"+key,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.protectionKey:FileProtectionType.complete])
        if user == "device-only-workspace-v1" || user.hasPrefix("direct-workspace-") {
            var localFolder = folder
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try localFolder.setResourceValues(values)
        }
        backup = ICloudBackup(folder:folder,eligible:base == nil && ICloudBackup.production)
        let file = folder.appendingPathComponent("threads.json")
        threads = FileManager.default.fileExists(atPath:file.path) ? try JSONDecoder().decode([LocalThread].self,from:Data(contentsOf:file)) : []
        backup?.schedule(changed:false)
    }
    // An import and an in-flight Bot response may use separate archives.
    // Serialize disk read/modify/write operations across those instances.
    static let writeLock = NSLock()

    func latestThreads() throws -> [LocalThread] {
        if volatileFiles != nil { return [] }
        let url = folder.appendingPathComponent("threads.json")
        guard FileManager.default.fileExists(atPath:url.path) else { return [] }
        return try JSONDecoder().decode([LocalThread].self,from:Data(contentsOf:url))
    }

    static let stored = Notification.Name("ChatArchive.threadStored")
    func store(_ thread:LocalThread) throws {
        guard volatileFiles == nil else { return }
        if try write(thread) {
            PrefixCache.purge(scope: thread.id.uuidString)
            Task { await LocalEngine.shared.forget(scope:thread.id.uuidString) }
        }
        // Nothing may be left that could turn the stand-ins of a deleted conversation back.
        if thread.deleted != nil { AIHub.forgetShield(thread.id) }
        backup?.schedule()
        // Post after releasing writeLock. A visible editor can close itself or
        // save its draft in response. Scope observers by archive directory.
        NotificationCenter.default.post(name:Self.stored,object:self,userInfo:["thread":thread])
    }
    // Return an invalidation decision only after the protected write commits.
    // Appending turns and changing presentation metadata keep a valid prefix.
    private func write(_ thread:LocalThread) throws -> Bool {
        if volatileFiles != nil { return false }
        Self.writeLock.lock()
        defer { Self.writeLock.unlock() }
        let url = folder.appendingPathComponent("threads.json")
        let latest = try latestThreads()
        var invalidate = thread.locked == true || thread.deleted != nil
        if let saved = latest.first(where: { $0.id == thread.id }) {
            let known = threads.first { $0.id == thread.id }
            guard known?.deleted == saved.deleted, known?.updated == saved.updated else {
                throw ChatFault(status:409,message:L10n.string("errors.chat_api.this_conversation_changed_reopen_it", table: .errors))
            }
            invalidate = invalidate || saved.instruction != thread.instruction || saved.memory != thread.memory ||
                saved.turns.count > thread.turns.count || zip(saved.turns,thread.turns).contains { before, after in
                    // The local stream saves an empty assistant turn before prefill.
                    // Filling that placeholder retains every previously stored token.
                    let filled = before.role == "assistant" && before.content.isEmpty
                    return before.id != after.id || before.role != after.role || before.replyTo != after.replyTo ||
                        (!filled && before.content != after.content)
                }
        }
        var next = latest.filter{$0.id != thread.id}; next.insert(thread,at:0)
        try JSONEncoder().encode(next).write(to:url,options:[.atomic,.completeFileProtection])
        // Saving B must not advance this editor's version of A. A may have
        // changed on disk while its original copy is still being edited.
        threads.removeAll { $0.id == thread.id }
        threads.insert(thread,at:0)
        return invalidate
    }
    // Drafts are local to this account. They never enter an export or vault sync.
    private func draftURL(_ id:UUID) -> URL {
        folder.appendingPathComponent(id.uuidString + ".draft")
    }
    func draft(for id:UUID) throws -> String {
        if volatileFiles != nil { return "" }
        let url = draftURL(id)
        return FileManager.default.fileExists(atPath:url.path) ? try String(contentsOf:url,encoding:.utf8) : ""
    }
    func saveDraft(_ text:String,for id:UUID) throws {
        if volatileFiles != nil { return  }
        let url = draftURL(id)
        let changed = try Self.writeLock.withLock {
            if text.isEmpty {
                guard FileManager.default.fileExists(atPath:url.path) else { return false }
                try FileManager.default.removeItem(at:url)
            } else {
                try Data(text.utf8).write(to:url,options:[.atomic,.completeFileProtection])
            }
            return true
        }
        if changed,backup?.includes(.drafts) == true { backup?.schedule() }
    }
    func appending(_ text:String, files:[DraftFile], to thread:LocalThread?,plugin:String? = nil, lesson:String? = nil, replyTo:QuotedReply? = nil, localPhoto:Bool = false) throws -> LocalThread {
        var created:[LocalAttachment] = []
        do {
            for file in files { created.append(try attach(file)) }
            let title = text.isEmpty ? created.first?.name ?? L10n.string("errors.chat_api.new_conversation", table: .errors) : text
            var next = thread ?? LocalThread(title:text.isEmpty ? String(title.prefix(56)) : ConversationTitles.provisional(title))
            if thread == nil || (next.turns.isEmpty && next.permitsNaming == nil && (next.bot == true || next.title == L10n.string("errors.chat_api.new_conversation", table: .errors))) {
                next.permitsNaming = true
            }
            let local = localPhoto || owner == HybridRuntime.deviceSpace || owner?.hasPrefix("direct-workspace-") == true || HybridRuntime.requiresDevice || replyTo?.local == true
            next.turns.append(LocalTurn(role:"user",content:text,files:created,deviceOnly:local ? true : nil,plugin:plugin,replyTo:replyTo,lesson:lesson))
            if next.bot == true,plugin == nil {
                let input = next.turns.last!
                let target = !local && files.isEmpty && input.inferenceText.utf16.count <= 3000 ? owner.flatMap(DotCloud.target) : nil
                next.turns[next.turns.count-1].delivery = DotDelivery(provider:CustomProvider.selected,dot:target)
            }
            next.updated = Date()
            try store(next)
            return next
        } catch {
            // Only these newly allocated UUIDs belong to this failed send.
            for file in created {
                if volatileFiles != nil { volatileFiles?[file.id] = nil }
                else { try? FileManager.default.removeItem(at:folder.appendingPathComponent(file.id.uuidString)) }
            }
            throw error
        }
    }
    func attach(_ file:DraftFile) throws -> LocalAttachment {
        let item = LocalAttachment(name:file.name,mime:file.mime,size:file.bytes.count)
        if volatileFiles != nil { volatileFiles?[item.id] = file.bytes; return item }
        var path = folder.appendingPathComponent(item.id.uuidString)
        try file.bytes.write(to:path,options:[.atomic,.completeFileProtection])
        if ICloudBackup.isModel(file.name) {
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try path.setResourceValues(flags)
        }
        return item
    }
    func export(_ file:LocalAttachment) throws -> URL {
        guard volatileFiles == nil else { throw CocoaError(.fileWriteNoPermission) }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(file.id.uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:dest,withIntermediateDirectories:true)
        let name = URL(fileURLWithPath:file.name).lastPathComponent
        guard !name.isEmpty, name != ".",name != ".." else { throw ChatFault(status:0,message:"Invalid filename") }
        let url = dest.appendingPathComponent(name)
        try Data(contentsOf:folder.appendingPathComponent(file.id.uuidString)).write(to:url,options:[.atomic,.completeFileProtection]); return url
    }
}


// Queue state is committed in the same atomic archive write as the user message.
// A missing completion after process death leaves the original request reclaimable.
struct DotDelivery:Codable,Equatable {
    var provider:String?
    var dot:String?
    var run:UUID?
    var attempts = 0
    var retryAfter = Date.distantPast
    var cancelled = false
    mutating func claim(now:Date) {
        attempts += 1
        retryAfter = now.addingTimeInterval(min(1800,15 * pow(2,Double(min(attempts-1,7)))))
    }
}
extension LocalThread {
    var pendingDot:[Int] {
        guard bot == true else { return [] }
        return turns.indices.filter { turns[$0].role == "user" && turns[$0].delivery?.cancelled == false }
    }
    mutating func normalizeDot() {
        guard bot == true else { return }
        // Retain partial legacy content, never replay an old, possibly cancelled request.
        turns.removeAll { $0.role == "assistant" && $0.failed == true && $0.excerpt.isEmpty }
        for i in turns.indices where turns[i].role == "assistant" && turns[i].failed == true {
            turns[i].dialogueVersion = nil
            turns[i].failed = nil
            turns[i].replyError = nil
        }
    }
    func mergedDotRequest(_ ids:Set<UUID>) -> Self {
        var result = self
        let inputs = turns.filter { ids.contains($0.id) && $0.role == "user" }
        guard var last = inputs.last, inputs.count > 1 else { return self }
        last.content = inputs.map(\.inferenceText).joined(separator:"\n\n")
        last.replyTo = nil
        last.files = inputs.flatMap(\.files)
        if inputs.contains(where:{$0.deviceOnly == true}) { last.deviceOnly = true }
        result.turns.removeAll { ids.contains($0.id) }
        result.turns.append(last)
        return result
    }
}
