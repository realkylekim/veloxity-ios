import Foundation

struct AIFinding:Sendable {
    enum Result:String,Sendable { case success, failure, skipped, inconclusive }
    let step:String, result:Result, seconds:Double, code:String
    init(_ step:String,_ result:Result,_ seconds:Double,_ code:String) {
        self.step = step; self.result = result; self.seconds = seconds; self.code = code
    }
}

struct AIProbe:Sendable {
    struct Attempt:Sendable {
        let address:String, path:String, auth:AIAuth, headers:[String:String]
        var carriesCredential:Bool { auth != .none }
    }
    struct Plan:Sendable {
        let host:String, reach:AIReach, candidates:[String], requests:[Attempt]
        fileprivate let base:String, hint:AIDialect, keyed:Bool
        var credentialRequests:[Attempt] { requests.filter(\.carriesCredential) }
    }
    struct Report:Sendable {
        let provider:AIProvider?, models:[AIModel], findings:[AIFinding], needsKey:Bool?, load:Double?
    }
    let transport:any AITransport
    var credential:AISecret?
    var network = AINetwork()
    func plan(_ address:String) throws -> Plan {
        var raw = address.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !raw.isEmpty else { throw AIBuilderHTTP.invalid }
        if !raw.contains("://") {
            let local = AIReach("https://" + raw) != .internet
            raw = (local && network.plain ? "http://" : "https://") + raw
        }
        var c = try AIBuilderHTTP.address(raw)
        guard let host = c.host,["https","http"].contains(c.scheme?.lowercased()) else { throw AIBuilderHTTP.invalid }
        while c.path.hasSuffix("/") { c.path.removeLast() }
        let (hint,prefix) = AICurl.dialect(c.path,[:])
        if hint != .custom { c.path = prefix }
        for suffix in ["/api/v1/models","/api/v0/models","/api/tags","/api/version","/models","/props"] where c.path.hasSuffix(suffix) {
            c.path.removeLast(suffix.count); break
        }
        guard let base = c.string else { throw AIBuilderHTTP.invalid }
        let hasVersion = ["/v1","/v1beta","/v2","/api"].contains(where:c.path.hasSuffix)
        if hasVersion,let slash = c.path.lastIndex(of:"/") { c.path = String(c.path[..<slash]) }
        guard let root = c.string else { throw AIBuilderHTTP.invalid }
        let known = AICatalogue.all.first { !$0.local && !$0.base.isEmpty && URL(string:$0.base)?.host == host }
        var attempts:[Attempt] = []
        let keyed = credential != nil
        func add(_ parent:String,_ path:String,_ auth:AIAuth = .none,_ headers:[String:String] = [:]) {
            let a = Attempt(address:parent+path,path:path,auth:keyed ? auth : .none,headers:headers)
            if !attempts.contains(where:{ $0.address == a.address && $0.auth == a.auth && $0.headers == a.headers }) { attempts.append(a) }
        }
        let anthropic = ["anthropic-version":"2023-06-01"]
        if let known {
            let target = base == root && c.path.isEmpty ? base + (URLComponents(string:known.base)?.percentEncodedPath ?? "") : base
            if known.id == "github" { throw AIFault(.unsupported,"This service has retired.") }
            if known.id == "cohere" { add(root,"/v1/models",known.auth) }
            else { add(target,"/models",known.auth,known.headers) }
        } else {
            if hint == .anthropic { add(base,"/models",.header(name:"x-api-key",prefix:""),anthropic) }
            if hint == .gemini { add(base,"/models",.header(name:"x-goog-api-key",prefix:"")) }
            for path in ["/api/version","/props","/api/extra/version","/api/v1/models","/api/v0/models","/server_info","/get_server_info","/health/readiness","/system","/version"] { add(root,path) }
            add(root,"/api/tags",.bearer)
            if keyed { add(root,"/api/v1/models",.bearer); add(root,"/api/v0/models",.bearer) }
            if hasVersion { add(base,"/models",.bearer) }
            add(root,"/v1/models",.bearer)
            add(base,"/models",.bearer)
            add(root,"/v1/models",.header(name:"x-api-key",prefix:""),anthropic)
            add(root,"/v1beta/models",.header(name:"x-goog-api-key",prefix:""))
        }
        var candidates = [base]
        for attempt in attempts {
            guard AIBuilderHTTP.origin(URL(string:attempt.address)) == AIBuilderHTTP.origin(URL(string:base)) else { throw AIBuilderHTTP.denied }
            let suffix = attempt.path.hasSuffix("/models") && !attempt.path.hasPrefix("/api/") ? "/models" : attempt.path
            let candidate = String(attempt.address.dropLast(suffix.count))
            if !candidates.contains(candidate) { candidates.append(candidate) }
        }
        return Plan(host:host,reach:AIReach(base),candidates:candidates,requests:attempts,base:base,hint:hint,keyed:keyed)
    }

    private func signature(_ path:String,_ v:AIJSON,_ response:HTTPURLResponse) -> String? {
        let server = response.value(forHTTPHeaderField:"Server")?.lowercased() ?? ""
        let owner = v["data"]?[0]?["owned_by"]?.text?.lowercased() ?? ""
        for name in ["vllm","sglang","litellm","localai","jan","koboldcpp","llamacpp","lmstudio"] {
            if owner == name || server.contains(name) || response.value(forHTTPHeaderField:"x-\(name)-version") != nil { return name }
        }
        if response.value(forHTTPHeaderField:"x-litellm-call-id") != nil { return "litellm" }
        if response.value(forHTTPHeaderField:"anthropic-version") != nil || v["data"]?[0]?["display_name"] != nil ||
            (v["type"]?.text == "error" && v["error"]?["type"]?.text == "authentication_error") { return "anthropic" }
        switch path {
        case "/api/version": if v["version"]?.text != nil { return "ollama" }
        case "/api/tags": if v["models"]?.list != nil { return "ollama" }
        case "/props": if v["default_generation_settings"] != nil || v["total_slots"] != nil || v["chat_template"] != nil { return "llamacpp" }
        case "/api/extra/version": if v["result"]?.text?.lowercased().contains("kobold") == true || v["version"] != nil { return "koboldcpp" }
        case "/api/v0/models": if v["data"]?.list != nil { return "lmstudio" }
        case "/api/v1/models": if v["models"]?.list != nil { return "lmstudio" }
        case "/server_info","/get_server_info": if v["model_path"] != nil || v["server_args"] != nil || v["scheduler_info"] != nil { return "sglang" }
        case "/health/readiness": if v["status"]?.text == "healthy" && (v["db"] != nil || v["litellm_version"] != nil) { return "litellm" }
        case "/system": if v["backends"] != nil || v["loaded_models"] != nil { return "localai" }
        case "/version":
            if v["version"]?.text?.lowercased().contains("localai") == true || v["commit"] != nil { return "localai" }
        default: break
        }
        if let rows = v["models"]?.list {
            if rows.first?["endpoints"] != nil || rows.first?["context_length"] != nil || v["next_page_token"] != nil { return "cohere" }
            if path.contains("v1beta") || rows.first?["supportedGenerationMethods"] != nil || rows.first?["name"]?.text?.hasPrefix("models/") == true { return "gemini" }
        }
        return nil
    }

    func run(_ plan:Plan,confirmedHost:String) async throws -> Report {
        guard plan.host == confirmedHost,plan.keyed == (credential != nil) else { throw AIBuilderHTTP.denied }
        var p = AIProvider(), findings:[AIFinding] = [], detected:String?, load:Double?, key:Bool?
        p.base = plan.base; p.network = network; p.auth = .none
        try AIBuilderHTTP.validate(p)
        let known = AICatalogue.all.first { !$0.local && URL(string:$0.base)?.host == plan.host }
        var hasVersion = false
        for attempt in plan.requests {
            try Task.checkCancellation()
            let path = attempt.path
            if detected == "ollama" && path != "/api/tags" { continue }
            if detected != nil && !path.hasSuffix("/models") && path != "/api/tags" { continue }
            if let detected,detected != "ollama" && path == "/api/tags" { continue }
            if let detected,detected != "lmstudio" && path.contains("/api/v") { continue }
            if detected == "anthropic" && attempt.headers["anthropic-version"] == nil { continue }
            p.base = String(attempt.address.dropLast(path.count))
            p.auth = attempt.auth; p.headers = attempt.headers
            let start = ProcessInfo.processInfo.systemUptime
            func elapsed() -> Double { ProcessInfo.processInfo.systemUptime-start }
            do {
                let line = AILine(provider:p,secret:credential ?? AISecret(),transport:transport)
                let bare = try AIBuilderHTTP.request(p,path)
                let r = attempt.carriesCredential ? try await AICustomAuth.signed(bare,line) : bare
                let (data,response) = try await transport.send(r,p)
                try AIBuilderHTTP.check(r,response)
                guard data.count <= 8 << 20 else { throw AIBuilderHTTP.large }
                let v = try AIBuilderHTTP.json(data)
                let sign = signature(path,v,response)
                if let sign { detected = sign }
                load = v["load"]?.double ?? v["server_load"]?.double ?? load
                let list = v["data"]?.list ?? v["models"]?.list
                let isList = (path.hasSuffix("/models") || path == "/api/tags") && list != nil
                if path == "/version" && v["version"] != nil { hasVersion = true }
                findings.append(.init(path,sign != nil || isList ? .success : .inconclusive,elapsed(),sign ?? (isList ? "models" : "shape")))
                if sign == "anthropic" && v["error"] != nil { key = true; continue }
                guard isList,let rows = list,rows.isEmpty || rows.first?["id"] != nil || rows.first?["name"] != nil || rows.first?["key"] != nil else { continue }
                if detected == nil && hasVersion && rows.first?["root"] != nil && rows.first?["max_model_len"] != nil { detected = "vllm" }
                if detected == nil && attempt.headers["anthropic-version"] != nil { detected = "anthropic" }
                let service = known?.id ?? detected ?? "other"
                let entry = AICatalogue.entry(service)
                p.service = service; p.name = service == "other" ? plan.host : entry?.name ?? plan.host
                p.dialect = service == "other" ? (plan.hint == .openAIResponses ? .openAIResponses : .openAIChat) : entry?.dialects.first ?? .openAIChat
                if service == "lmstudio" && path.hasPrefix("/api/") { p.base += "/v1" }
                else if service == "cohere" && p.base.hasSuffix("/v1") { p.base.removeLast(3) }
                else if path == "/v1/models" && service != "cohere" { p.base += "/v1" }
                else if path == "/v1beta/models" { p.base += "/v1beta" }
                if let entry,service != "other",!entry.local { p.auth = entry.auth; p.headers = entry.headers }
                if credential != nil && p.auth == .none && service != "ollama" { p.auth = .bearer }
                let models = rows.compactMap { row -> AIModel? in
                    guard var name = (row["key"] ?? row["id"] ?? row["name"] ?? row["model"])?.text,!name.isEmpty else { return nil }
                    if service == "gemini" && name.hasPrefix("models/") { name.removeFirst(7) }
                    var model = AIModel(name:name,title:(row["display_name"] ?? row["displayName"])?.text,provider:p.id)
                    model.context = (row["inputTokenLimit"] ?? row["max_context_length"] ?? row["max_model_len"] ?? row["context_length"])?.int
                    model.limit = row["outputTokenLimit"]?.int
                    for method in row["supportedGenerationMethods"]?.list?.compactMap(\.text) ?? [] {
                        if method == "embedContent" { model.facts[.embeddings] = .init(answer:.yes,source:.service) }
                    }
                    return model
                }
                return Report(provider:p,models:models,findings:findings,needsKey:attempt.carriesCredential ? key : false,load:load)
            } catch {
                try Task.checkCancellation()
                let fault = AIBuilderHTTP.safe(error)
                if fault.kind == .credentials || fault.status == 401 || fault.status == 403 { key = true }
                findings.append(.init(path,.failure,elapsed(),fault.kind.rawValue))
                if [.offline,.timeout,.notAllowed,.cancelled].contains(fault.kind) || (300...399).contains(fault.status ?? 0) { break }
            }
        }
        if let id = known?.id ?? detected,let entry = AICatalogue.entry(id),var proposal = try? entry.provider() {
            proposal.base = known != nil ? String(plan.requests.first.map { $0.address.dropLast($0.path.count) } ?? plan.base[...]) : plan.base
            if id == "ollama" && proposal.base.hasSuffix("/v1") { proposal.base.removeLast(3) }
            if entry.local && id != "ollama" && !proposal.base.hasSuffix("/v1") { proposal.base += "/v1" }
            if entry.local && (credential != nil || key == true) { proposal.auth = .bearer }
            proposal.network = network
            return Report(provider:proposal,models:[],findings:findings,needsKey:key,load:load)
        }
        return Report(provider:nil,models:[],findings:findings,needsKey:key,load:load)
    }
}
