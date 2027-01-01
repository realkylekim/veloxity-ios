import Foundation

enum AINative {
    static func register() {
        AIAdapters.all[.anthropic] = AIAnthropicAdapter()
        AIAdapters.all[.gemini] = AIGeminiAdapter()
        AIAdapters.all[.ollama] = AIOllamaAdapter()
        AIAdapters.all[.cohere] = AICohereAdapter()
        AIAdapters.all[.bedrock] = AIBedrockAdapter()
        AIAdapters.all[.replicate] = AIReplicateAdapter()
        AIAdapters.all[.huggingFace] = AIHuggingFaceAdapter()
        AIAdapters.all[.cloudflare] = AICloudflareAdapter()
    }

    static let bad = AIFault(.unreadable,"Invalid provider response.")
    static let broken = AIFault(.interrupted,"Stream ended early.")
    static let large = AIFault(.tooLong,"Response exceeds size limit.")
    static let denied = AIFault(.notAllowed,"Address outside allowed origin.")
    static let eventLimit = 8 * 1024 * 1024
    static let totalLimit = 64 * 1024 * 1024

    static func required(_ value:String?) throws -> String {
        guard let value, !value.isEmpty else { throw AIFault(.setup,"Missing provider setting.") }
        return value
    }

    static func append(_ text:String,to buffer:inout String) throws {
        guard text.utf8.count <= eventLimit-buffer.utf8.count else { throw large }
        buffer.append(text)
    }

    static func sum(_ values:Int...) throws -> Int {
        try values.reduce(0) { a,b in
            guard b >= 0, b <= Int.max-a else { throw bad }
            return a+b
        }
    }

    static func json(_ data:Data) throws -> AIJSON {
        guard let value = try? AIJSON(data:data) else { throw bad }
        return value
    }

    static func fault(_ error:any Error) -> any Error {
        if Task.isCancelled || error is CancellationError { return CancellationError() }
        if let fault = error as? AIFault { return fault }
        if (error as? URLError)?.code == .timedOut { return AIFault(.timeout,"Network timeout.") }
        return AIFault(.interrupted,"Request interrupted.")
    }

    static func escape(_ s:String) -> String {
        s.utf8.map { b in
            switch b {
            case 65...90,97...122,48...57,45,46,95,126: return String(UnicodeScalar(b))
            default: return String(format:"%%%02X",b)
            }
        }.joined()
    }

    static func path(_ s:String) -> String {
        s.split(separator:"/").map { escape(String($0)).replacingOccurrences(of:"%40",with:"@") }.joined(separator:"/")
    }

    static func same(_ url:URL?,_ base:String) -> Bool {
        guard let url, let b = URL(string:base), let host = b.host, !host.isEmpty,
              let scheme = b.scheme?.lowercased(), ["http","https"].contains(scheme), url.user == nil, url.password == nil else { return false }
        // A web socket is the same service on the same port, and exactly as protected.
        let asked = ["ws":"http","wss":"https"][url.scheme?.lowercased() ?? ""] ?? url.scheme?.lowercased()
        return asked == scheme && url.host?.lowercased() == host.lowercased() && url.port == b.port
    }

    static func request(_ line:AILine,_ path:String,_ body:AIJSON? = nil,_ query:[String:String] = [:],method:String? = nil) throws -> URLRequest {
        let p = line.provider
        guard var c = URLComponents(string:p.base), c.fragment == nil else { throw denied }
        var parts = c.percentEncodedPath.split(separator:"/").map(String.init)
        var more = path.split(separator:"/").map(String.init)
        if let version = parts.last, version == more.first,
           ["api","v1","v1beta","v1beta1","v2"].contains(version) { more.removeFirst() }
        parts += more
        guard !parts.contains(where:{ [".",".."].contains($0.removingPercentEncoding) }) else { throw denied }
        let raw = "/" + parts.joined(separator:"/")
        guard raw.rangeOfCharacter(from:.urlPathAllowed.inverted.subtracting(CharacterSet(charactersIn:"%"))) == nil,
              raw.removingPercentEncoding != nil else { throw denied }
        c.percentEncodedPath = raw
        let params = p.query.merging(query) { $1 }
        if !params.isEmpty { c.queryItems = (c.queryItems ?? []) + params.keys.sorted().map { URLQueryItem(name:$0,value:params[$0]) } }
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        guard let url = c.url, same(url,p.base) else { throw denied }
        var req = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:p.network.timeout)
        req.httpMethod = method ?? (body == nil ? "GET" : "POST")
        req.httpShouldHandleCookies = false
        if let body {
            req.httpBody = body.data
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        }
        for (k,v) in p.headers { try AISigner.header(k,v,&req) }
        return req
    }

    static func send(_ req:URLRequest,_ line:AILine,sign:Bool = true) async throws -> (Data,HTTPURLResponse) {
        do {
            let request = sign ? try await AISigner.sign(req,line) : req
            try Task.checkCancellation()
            let (data,response) = try await line.transport.send(request,line.provider)
            try Task.checkCancellation()
            guard data.count <= totalLimit else { throw large }
            return (data,response)
        } catch { throw fault(error) }
    }

    static func fetch(_ line:AILine,_ path:String,_ body:AIJSON? = nil,_ query:[String:String] = [:]) async throws -> AIJSON {
        try await json(send(request(line,path,body,query),line).0)
    }

    static func external(_ url:String,_ line:AILine,hosts:[String]) throws -> (URLRequest,AILine) {
        guard let u = URL(string:url), u.user == nil, u.password == nil, let host = u.host?.lowercased() else { throw denied }
        var other = line
        if !same(u,line.provider.base) {
            guard u.scheme == "https", u.port == nil || u.port == 443,
                  hosts.contains(where:{ host == $0 || host.hasSuffix("."+$0) }) else { throw denied }
            other.provider.base = "https://"+host
            other.provider.headers = [:]
            other.provider.query = [:]
            other.provider.auth = .none
            other.secret = AISecret()
        }
        var req = URLRequest(url:u)
        req.httpShouldHandleCookies = false
        return (req,other)
    }

    static func multipart(_ line:AILine,_ path:String,_ media:AIMedia,fields:[String:String] = [:],key:String = "file") throws -> URLRequest {
        var req = try request(line,path,method:"POST")
        let boundary = UUID().uuidString
        var data = Data()
        for (name,value) in fields {
            data += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
        }
        guard !media.mime.contains(where:\.isNewline) else { throw bad }
        let ext = media.mime.split(separator:"/").last?.filter(\.isLetter) ?? "bin"
        data += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"; filename=\"input.\(ext)\"\r\nContent-Type: \(media.mime)\r\n\r\n".utf8)
        data += media.data
        data += Data("\r\n--\(boundary)--\r\n".utf8)
        req.httpBody = data
        req.setValue("multipart/form-data; boundary="+boundary,forHTTPHeaderField:"Content-Type")
        return req
    }

    static func vectors(_ list:[AIJSON]?,_ count:Int) throws -> [[Double]] {
        guard let list, list.count == count else { throw bad }
        return try list.map { row in
            guard let values = row.list, !values.isEmpty else { throw bad }
            return try values.map { guard let v = $0.double, v.isFinite else { throw bad }; return v }
        }
    }

    static func call(_ id:String?,_ name:String?,_ args:AIJSON?,sealed:AIJSON? = nil) throws -> AIToolCall {
        guard let name, !name.isEmpty else { throw bad }
        if let raw = args?.text, raw.utf8.count > eventLimit { throw large }
        let parsed = args?.text.flatMap { AIJSON($0) } ?? args ?? [:]
        return AIToolCall(id:id ?? UUID().uuidString,name:name,arguments:parsed.object == nil ? [:] : parsed,
                          broken:parsed.object == nil ? (args?.text ?? parsed.string) : nil,sealed:sealed)
    }

    static func stop(_ value:String,tools:Bool = false) -> AIStop {
        switch value.lowercased() {
        case "length","max_tokens","max_output_tokens","model_context_window_exceeded": return .length
        case "refusal","refused","content_filter","content_filtered","guardrail_intervened","safety","blocked","filtered",
             "recitation","model_armor","blocklist","prohibited_content","spii","image_safety","image_prohibited_content","image_recitation","toxicity": return .filtered
        case "tool_use","tool_calls","tool_call","function_call": return .tools
        case "stop","end_turn","stop_sequence","complete","done","eos_token","completed","": return tools ? .tools : .done
        case "error","error_limit": return .other("error")
        case "pause_turn": return .other("pause_turn")
        default: return .other("unknown")
        }
    }

    static func facts(_ name:String,_ line:AILine,_ title:String?,_ abilities:[AIAbility]) -> AIModel {
        var m = AIModel(name:name,title:title,provider:line.provider.id)
        for a in abilities { m.facts[a] = AIFact(answer:.yes,source:.service) }
        return m
    }

    static func tool(_ t:AIToolSpec) -> AIJSON {
        ["type":"function","function":["name":.text(t.name),"description":.text(t.about),"parameters":t.schema]]
    }

    static func dataURL(_ media:AIMedia) -> String { "data:\(media.mime);base64," + media.data.base64EncodedString() }
}

protocol AINativeAdapter:AIAdapter {
    func make(_ r:AIRequest,_ line:AILine) throws -> URLRequest
    func reader(_ r:AIRequest,_ line:AILine) async throws -> AINativeReader
}

extension AINativeAdapter {
    func preview(_ request:AIRequest,_ line:AILine) throws -> URLRequest {
        try AISigner.preview(make(request,line),line)
    }
    func stream(_ request:AIRequest,_ line:AILine) -> AsyncThrowingStream<AIEvent,any Error> {
        let source = AINativeSource { try await reader(request,line) }
        return AsyncThrowingStream(unfolding:{ try await source.next() })
    }
}
