import Foundation
import CryptoKit

struct AIOpenAIFlavor:Sendable {
    enum Reason { case effort, nested, thinking, template, none }
    let service:String
    var root = "v1", chat = "chat/completions", list = "models", limit = "max_tokens"
    var reason = Reason.effort, streamUsage = true, tags = false, azure = false, github = false
    var nativeList:String?
    var mistral:Bool { ["mistral","mistralai"].contains(service) }
    var router:Bool { service == "openrouter" }
    init(_ p:AIProvider) {
        service = p.service.lowercased().filter { $0.isLetter || $0.isNumber }
        switch service {
        case "openai": limit = "max_completion_tokens"
        case "azure","azureopenai","azureopenaiv1":
            azure = true; root = "openai/v1"; limit = "max_completion_tokens"
        case "github","githubmodels":
            github = true; root = ""; chat = "inference/chat/completions"; list = "catalog/models"; streamUsage = false
        case "openrouter": root = "api/v1"; reason = .nested
        case "mistral","mistralai": streamUsage = false
        case "perplexity","sonar": root = ""; reason = .effort; streamUsage = false; tags = true
        case "ai21","ai21labs": root = "studio/v1"; reason = .none; streamUsage = false
        case "groq": root = "openai/v1"; limit = "max_completion_tokens"
        case "cerebras": limit = "max_completion_tokens"; nativeList = "public/v1/models"
        case "fireworks","fireworksai": root = "inference/v1"
        case "together","togetherai": reason = .thinking; tags = true
        case "sambanova","sambanovacloud": tags = true
        case "xai","grok": nativeList = "v1/language-models"; limit = "max_completion_tokens"
        case "llamacpp","lmstudio","vllm","sglang","localai","jan","koboldcpp","litellm":
            tags = true
            if service == "lmstudio" { nativeList = "api/v1/models" }
            if ["vllm","sglang","llamacpp"].contains(service) { reason = .template }
            if ["jan","koboldcpp"].contains(service) { streamUsage = false }
        default: root = ""; tags = p.reach != .internet
        }
    }
    func callID(_ id:String) -> String {
        guard mistral, id.utf8.count != 9 || !id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else { return id }
        return SHA256.hash(data:Data(id.utf8)).prefix(5).map { String(format:"%02x",$0) }.joined().prefix(9).description
    }
    func request(_ path:String,_ line:AILine,model:String? = nil,body:AIJSON? = nil,
                 preview:Bool = false, params:[String:String] = [:]) throws -> URLRequest {
        let p = line.provider, secret = line.secret
        let bad = AIFault(.setup,"Check the service address and deployment.",field:"base")
        guard var url = URLComponents(string:p.base), url.host != nil, url.user == nil, url.password == nil,
              ["http","https","ws","wss"].contains(url.scheme?.lowercased() ?? "") else { throw bad }
        var base = url.path.trimmingCharacters(in:CharacterSet(charactersIn:"/"))
        var route = path, query = p.query.merging(params) { $1 }
        let version = p.place["apiVersion"] ?? query["api-version"] ?? url.queryItems?.first(where:{ $0.name == "api-version" })?.value
        if path == nativeList {
            if base == "v1" { base = "" }
            else if base.hasSuffix("/v1") { base.removeLast(3) }
        } else if azure {
            let legacy = !base.hasSuffix("/v1") && base != "v1" && (version != nil || base.contains("deployments/") || p.place["deployment"] != nil)
            if legacy {
                if base.isEmpty { base = "openai" }
                if let version { query["api-version"] = version }
                if let model, !base.contains("deployments/"), !["responses","realtime"].contains(path) {
                    let deployment = p.place["deployment"] ?? model
                    guard !deployment.isEmpty, !deployment.contains("/"), ![".",".."].contains(deployment) else { throw bad }
                    base += "/deployments/" + deployment
                }
                if path == list, let range = base.range(of:"/deployments/") { base = String(base[..<range.lowerBound]) }
                if path == "realtime", let model { query["deployment"] = p.place["deployment"] ?? model; query["model"] = nil }
            } else if base == "openai" { base += "/v1" }
            else if base.isEmpty { base = root }
        } else if github {
            if base == "inference" || base == "catalog" || base == "v1" { base = "" }
            if ![list,chat].contains(path) { route = "inference/" + path }
        } else if base.isEmpty { base = root }
        if path == "realtime" { url.scheme = ["https","wss"].contains(url.scheme) ? "wss" : "ws" }
        url.path = "/" + [base,route].filter { !$0.isEmpty }.joined(separator:"/")
        url.fragment = nil
        var headers = p.headers
        let mask = "••••", key = preview ? mask : secret.key
        func put(_ name:String,_ value:String) {
            headers = headers.filter { $0.key.caseInsensitiveCompare(name) != .orderedSame }
            headers[name] = value
        }
        if github {
            if headers["Accept"] == nil { put("Accept","application/vnd.github+json") }
            if headers["X-GitHub-Api-Version"] == nil { put("X-GitHub-Api-Version","2022-11-28") }
        }
        if !secret.key.isEmpty {
            switch p.auth {
            case .none: break
            case .basic: put("Authorization","Basic " + (preview ? mask : Data("\(secret.user):\(key)".utf8).base64EncodedString()))
            case .query(let name): query[name] = key
            case .header(let name,let prefix): put(name,prefix+key)
            case .bearer where azure: put("api-key",key)
            case .oauth,.bearer: put("Authorization","Bearer "+key)
            case .aws,.google: throw AIFault(.setup,"Use a compatible authentication method.",field:"auth")
            }
        }
        for (name,value) in secret.headers { put(name,preview ? mask : value) }
        let items = (url.queryItems ?? []).filter { query[$0.name] == nil } + query.keys.sorted().map { URLQueryItem(name:$0,value:query[$0]) }
        url.queryItems = items.isEmpty ? nil : items
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        guard let address = url.url else { throw bad }
        var r = URLRequest(url:address)
        for (k,v) in headers {
            guard !k.isEmpty, k.utf8.allSatisfy({ $0 > 32 && $0 < 127 && $0 != 58 }),
                  !v.contains(where:\.isNewline) else { throw AIFault(.setup,"Invalid header.",field:"headers") }
            r.setValue(v,forHTTPHeaderField:k)
        }
        if let body {
            r.httpMethod = "POST"
            r.httpBody = body.data
            r.setValue("application/json",forHTTPHeaderField:"Content-Type")
            if body["stream"] == true { r.setValue("text/event-stream",forHTTPHeaderField:"Accept") }
        }
        return r
    }
}

enum AIWire {
    static func register() {
        AIAdapters.all[.openAIChat] = AIOpenAIChatAdapter()
        AIAdapters.all[.openAIResponses] = AIOpenAIResponsesAdapter()
    }
}

struct AIOpenAIChatAdapter:AIOpenAIBase { let responses = false }
struct AIOpenAIResponsesAdapter:AIOpenAIBase { let responses = true }

protocol AIOpenAIBase:AIAdapter { var responses:Bool { get } }

private final class AIWireOmissions:@unchecked Sendable {
    static let shared = AIWireOmissions()
    private let lock = NSLock()
    private var fields = [AIModelID:Set<String>]()
    func read(_ id:AIModelID) -> Set<String> { lock.withLock { fields[id] ?? [] } }
    func add(_ name:String,_ id:AIModelID) { _ = lock.withLock { fields[id,default:[]].insert(name) } }
}

extension AIOpenAIBase {
    func preview(_ request:AIRequest,_ line:AILine) throws -> URLRequest { try build(request,line,preview:true) }
    private func build(_ request:AIRequest,_ line:AILine,preview:Bool) throws -> URLRequest {
        let flavor = AIOpenAIFlavor(line.provider)
        var body = try flavor.body(request,line.provider,responses:responses)
        for key in AIWireOmissions.shared.read(AIModelID(provider:line.provider.id,name:request.model)) { body[key] = nil }
        return try flavor.request(responses ? "responses" : flavor.chat,line,model:request.model,body:body,preview:preview)
    }
    func stream(_ request:AIRequest,_ line:AILine) -> AIRetry.Events {
        AIRetry.stream(line.provider.network) {
            var wire = try build(request,line,preview:false)
            let flavor = AIOpenAIFlavor(line.provider)
            func start(_ r:URLRequest) async throws -> AIRetry.Events {
                let streaming = request.extra["stream"]?.bool ?? request.streams
                let events = AIWireEvents(line.provider.service,flavor,responses,request)
                if streaming {
                    let (data,http) = try await line.transport.open(r,line.provider)
                    return await events.read(data,whole:http.mimeType == "application/json")
                }
                let (data,_) = try await line.transport.send(r,line.provider)
                return try await events.whole(data)
            }
            do { return try await start(wire) }
            catch let f as AIFault {
                guard f.kind == .rejected, f.status == 400 || f.status == 422, let key = f.field,
                      AIWireFault.optional.contains(key), var json = try? AIJSON(data:wire.httpBody ?? Data()), json[key] != nil else { throw f }
                json[key] = nil
                wire.httpBody = json.data
                AIWireOmissions.shared.add(key,AIModelID(provider:line.provider.id,name:request.model))
                return try await start(wire)
            }
        }
    }
}
