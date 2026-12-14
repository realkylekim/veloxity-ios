import Foundation
import Security
import CryptoKit

/// The entire profile lives in Keychain. Defaults contain only the active UUID,
/// observed protocol names and local aggregate counters, never request data.
struct CustomProvider: Codable, Identifiable, Sendable {
    enum API: String, Codable, CaseIterable { case automatic, chat, responses }
    var id = UUID()
    var name = "", base = "", key = "", headers = "", model = "", parameters = "", routes = ""
    var api = API.automatic
    var reasoning = "auto"
    var timeout = 90
    var fallback: UUID?
    static let selection = "directProvider.id"
    static var selected: String? { LocalModel.enabled ? nil : UserDefaults.standard.string(forKey:selection) }
    static var active: Bool { selected != nil }
    static var label: String? {
        guard let selected else { return nil }
        return (try? profiles().first { $0.id.uuidString == selected }?.name) ?? "Custom API"
    }

    struct Failure: LocalizedError {
        let message:String
        var errorDescription:String? { message }
        let field:String?
        init(_ message:String,field:String? = nil) {
            self.message = message
            self.field = field
        }
    }
    private static var match:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:"si.veloxity.direct-providers.v1",
         kSecAttrAccount as String:"profiles", kSecAttrSynchronizable as String:false]
    }
    static func profiles() throws -> [Self] {
        var query = match
        query[kSecReturnData as String] = true
        var value:CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary,&value)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = value as? Data,
              let profiles = try? JSONDecoder().decode([Self].self,from:data) else {
            throw Failure("Unlock your device to access provider credentials.")
        }
        return profiles
    }
    static func replace(_ profiles:[Self]) throws {
        let attributes:[String:Any] = [kSecValueData as String:try JSONEncoder().encode(profiles),
                                      kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var result = SecItemUpdate(match as CFDictionary,attributes as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(match.merging(attributes) { _,new in new } as CFDictionary,nil)
        }
        guard result == errSecSuccess else { throw Failure("Couldn’t save provider credentials in Keychain.") }
    }
    @MainActor func activate() throws {
        guard ManagedAccess.current == .unmanaged else { throw HybridRuntime.needsCloud }
        try validate()
        let defaults = UserDefaults.standard
        defaults.set(IntelligencePolicy.onDeviceOnly.rawValue,forKey:"inferencePolicy")
        defaults.set(id.uuidString,forKey:Self.selection)
        defaults.set(false,forKey:"independentLocalMode")
        LocalModel.selected = nil
        NotificationCenter.default.post(name:IntelligencePolicy.changed,object:nil)
    }
    static func object(_ json:String,field:String? = nil) throws -> Object {
        if json.isEmpty { return [:] }
        guard let value = try? JSONSerialization.jsonObject(with:Data(json.utf8)) as? Object else {
            throw Failure("Enter a JSON object.",field:field)
        }
        return value
    }
    static let modes = ["chat","dot","voice","thinking","study","vision","research","search","image","embeddings","speech","transcription"]
    func route(_ mode:String) throws -> String { try Self.object(routes)[mode] as? String ?? model }
    func validate() throws {
        guard !name.isEmpty else { throw Failure("Enter a provider name.",field:"name") }
        guard !model.isEmpty else { throw Failure("Enter a model ID or discover a model.",field:"model") }
        _ = try request("models")
        guard let map = try Self.object(routes,field:"routes") as? [String:String],
              map.allSatisfy({ Self.modes.contains($0.key) && !$0.value.isEmpty }) else { throw Failure("Check model routes and IDs.",field:"routes") }
        let allowed = ["temperature","top_p","top_k","max_tokens","max_completion_tokens","max_output_tokens","presence_penalty","frequency_penalty","seed","stop","verbosity","min_p"]
        guard try Self.object(parameters,field:"parameters").keys.allSatisfy(allowed.contains) else { throw Failure("Unsupported parameter. Check sampling or token limits.",field:"parameters") }
    }
    func request(_ path:String) throws -> URLRequest {
        guard let endpoint = URL(string:base,encodingInvalidCharacters:false), endpoint.scheme?.lowercased() == "https",
              endpoint.host?.isEmpty == false, endpoint.user == nil, endpoint.password == nil,
              endpoint.query == nil, endpoint.fragment == nil else {
            throw Failure(L10n.string("errors.custom_provider.use_an_https_url_without", table: .errors),field:"base")
        }
        guard (5...600).contains(timeout) else {
            throw Failure(L10n.string("errors.custom_provider.enter_a_timeout_from_5", table: .errors),field:"timeout")
        }
        guard key.unicodeScalars.allSatisfy({ (32...126).contains($0.value) }) else {
            throw Failure("Remove control characters from the API key.",field:"key")
        }
        var req = URLRequest(url:endpoint.appendingPathComponent(path),cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:TimeInterval(timeout))
        req.httpMethod = path == "models" ? "GET" : "POST"
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        guard let extra = try Self.object(headers,field:"headers") as? [String:String] else { throw Failure("Header values must be strings.",field:"headers") }
        let blocked = ["host","cookie","content-length","transfer-encoding","content-type","connection","proxy-authorization","upgrade"]
        var seen = Set<String>()
        for (name,value) in Array(extra) + (key.isEmpty ? [] : [("Authorization","Bearer " + key)]) {
            guard name.range(of:"^[a-zA-Z0-9_-]+$",options:.regularExpression) != nil,
                  value.unicodeScalars.allSatisfy({ (32...126).contains($0.value) }),
                  !blocked.contains(name.lowercased()), seen.insert(name.lowercased()).inserted else {
                throw Failure("Invalid, reserved or duplicate HTTP header.",field:"headers")
            }
            req.setValue(value,forHTTPHeaderField:name)
        }
        return req
    }

    private static let counterLock = NSLock()
    var statsKey:String { "directProvider.usage." + id.uuidString }
    var usage:[String:Int] { UserDefaults.standard.dictionary(forKey:statsKey) as? [String:Int] ?? [:] }
    func record(_ tokens:Object?, feature:String) {
        Self.counterLock.withLock {
            var counts = usage
            let values = ["requests":1,"input":tokens?["input_tokens"] as? Int ?? tokens?["prompt_tokens"] as? Int ?? 0,
                          "output":tokens?["output_tokens"] as? Int ?? tokens?["completion_tokens"] as? Int ?? 0]
            for (name,value) in values where value > 0 && value < 1_000_000_000 {
                counts[name,default:0] += value
            }
            counts[feature,default:0] += 1
            UserDefaults.standard.set(counts,forKey:statsKey)
        }
    }
    func preferredKey(_ model:String) -> String {
        "directProvider.api." + SHA256.hash(data:Data((id.uuidString+base+model).utf8)).map { String(format:"%02x",$0) }.joined()
    }
}

private final class RejectProviderRedirects:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession, task:URLSessionTask, willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest, completionHandler:@escaping (URLRequest?)->Void) { completionHandler(nil) }
}

extension CustomProvider {
    static func send(_ request:URLRequest, limit:Int = 32*1024*1024,
                     event:((Object) async throws -> Void)? = nil) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = request.timeoutInterval
        let client = URLSession(configuration:config,delegate:RejectProviderRedirects(),delegateQueue:nil)
        defer { client.invalidateAndCancel() }
        try Task.checkCancellation()
        let (bytes,response) = try await client.bytes(for:request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            // Never surface untrusted response bodies. Some gateways echo credentials.
            throw ChatFault(status:http.statusCode,message:"Provider returned HTTP \(http.statusCode).")
        }
        guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        if let event, response.mimeType == "text/event-stream" {
            var size = 0
            for try await line in bytes.lines {
                try Task.checkCancellation()
                size += line.utf8.count
                guard size <= limit else { throw URLError(.dataLengthExceedsMaximum) }
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in:.whitespaces)
                if payload == "[DONE]" { try await event(["done":true]); break }
                guard let chunk = try JSONSerialization.jsonObject(with:Data(payload.utf8)) as? Object else { throw URLError(.cannotParseResponse) }
                try await event(chunk)
            }
            return Data()
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        guard !data.isEmpty else { throw URLError(.zeroByteResource) }
        return data
    }
    func json(_ path:String,_ body:Object? = nil) async throws -> Object {
        var req = try request(path)
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject:body) }
        let data = try await Self.send(req)
        guard let result = try JSONSerialization.jsonObject(with:data) as? Object, result["error"] == nil else { throw URLError(.cannotParseResponse) }
        return result
    }
    func models() async throws -> [String] {
        let result = try await json("models")
        guard let rows = result["data"] as? [Object] else { throw Failure("This endpoint does not provide a model list. Enter an ID manually.") }
        return Set(rows.compactMap { $0["id"] as? String }).sorted()
    }
    func embeddings(_ input:[String]) async throws -> [[Double]] {
        let result = try await json("embeddings",["input":input,"model":route("embeddings")])
        guard let rows = result["data"] as? [Object], rows.count == input.count else { throw URLError(.cannotParseResponse) }
        let vectors = try rows.sorted { ($0["index"] as? Int ?? 0) < ($1["index"] as? Int ?? 0) }.map { row in
            guard let vector = row["embedding"] as? [Double], !vector.isEmpty else { throw URLError(.cannotParseResponse) }
            return vector
        }
        record(result["usage"] as? Object,feature:"embeddings")
        return vectors
    }
    func speech(_ text:String,voice:String) async throws -> Data {
        var req = try request("audio/speech")
        req.httpBody = try JSONSerialization.data(withJSONObject:["input":text,"voice":voice,"model":route("speech")])
        let audio = try await Self.send(req)
        guard audio.starts(with:[73,68,51]) || audio.first == 255 else { throw Failure("Expected MP3 audio.") }
        record(nil,feature:"speech")
        return audio
    }
    func transcription(wav:Data) async throws -> String {
        var req = try request("audio/transcriptions")
        let boundary = UUID().uuidString
        req.setValue("multipart/form-data; boundary="+boundary,forHTTPHeaderField:"Content-Type")
        let model = try route("transcription")
        guard !model.contains(where:{ $0.isNewline }) else { throw Failure("Invalid audio model.") }
        var data = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n\(model)\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8)
        data += wav + Data("\r\n--\(boundary)--\r\n".utf8)
        req.httpBody = data
        let bytes = try await Self.send(req)
        guard let result = try JSONSerialization.jsonObject(with:bytes) as? Object, let text = result["text"] as? String else { throw URLError(.cannotParseResponse) }
        record(result["usage"] as? Object,feature:"transcription")
        return text
    }
    func image(_ prompt:String) async throws -> DraftFile {
        var body:Object = ["model":try route("image"),"prompt":prompt,"response_format":"b64_json"]
        let result:Object
        do { result = try await json("images/generations",body) }
        catch let fault as ChatFault where [400,422].contains(fault.status) {
            body.removeValue(forKey:"response_format")
            result = try await json("images/generations",body)
        }
        guard let b64 = (result["data"] as? [Object])?.first?["b64_json"] as? String,
              let bytes = Data(base64Encoded:b64),bytes.starts(with:[137,80,78,71]) || bytes.starts(with:[255,216]) else {
            throw Failure("The image endpoint must return inline PNG or JPEG data.")
        }
        record(result["usage"] as? Object,feature:"image")
        return bytes.first == 255 ? DraftFile(name:"Image.jpg",mime:"image/jpeg",bytes:bytes) : DraftFile(name:"Image.png",mime:"image/png",bytes:bytes)
    }
}
