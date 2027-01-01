import Foundation

struct AICurl:Sendable {
    var provider:AIProvider
    var secret:AISecret?
    var variables:[String]
    var bodyCredential:String?
    private static let bad = AIFault(.setup,"Invalid or unsupported curl command.")

    private static func tokens(_ command:String) throws -> [String] {
        var args:[String] = [], token = "", quote:Character?, escape = false, active = false
        for c in command.replacingOccurrences(of:"\r\n",with:"\n") {
            if escape {
                escape = false
                if c == "\n" { continue }
                if quote == "\"" && !"\\\"$".contains(c) { token.append("\\") }
                token.append(c); active = true
            } else if c == "\\" && quote != "'" { escape = true }
            else if let q = quote {
                if q == c { quote = nil } else { token.append(c) }
            } else if c == "'" || c == "\"" { quote = c; active = true }
            else if c.isWhitespace {
                if active { args.append(token); token = ""; active = false }
            } else {
                guard !";|&<>".contains(c) else { throw bad }
                active = true; token.append(c)
            }
        }
        guard quote == nil,!escape else { throw bad }
        if active { args.append(token) }
        return args
    }

    static func template(_ value:AIJSON,embedding:Bool = false) -> AIJSON {
        if let array = value.list { return .list(array.map { template($0,embedding:embedding) }) }
        guard let obj = value.object else { return value }
        var d:[String:AIJSON] = [:]
        for (key,item) in obj {
            let name = key.lowercased().filter(\.isLetter)
            let field:String?
            switch name {
            case "model","modelid","modelname": field = "model"
            case "messages","history","conversation","turns": field = "messages"
            case "message": field = item.list == nil ? "prompt" : "messages"
            case "text","texts","input","inputs","prompt","query","question": field = embedding ? "texts" : "prompt"
            case "system","systemprompt","instruction": field = "system"
            case "stream","streaming": field = "stream"
            case "limit","maxlength","maxoutputtokens","maxtokens","maxcompletiontokens": field = "limit"
            case "temperature","tools","schema","stops","stop": field = name
            case "topp": field = "topP"
            default: field = nil
            }
            if let field { d[key] = .text("{{\(field)}}") }
            else if !AIProfile.sensitive(key,item.text ?? "") { d[key] = template(item,embedding:embedding) }
        }
        return .object(d)
    }

    static func dialect(_ path:String,_ body:AIJSON) -> (AIDialect,String) {
        let lower = path.lowercased()
        if let r = lower.range(of:"/models/"),lower.contains("generatecontent") || lower.contains("embedcontent") {
            return (.gemini,String(path.prefix(lower.distance(from:lower.startIndex,to:r.lowerBound))))
        }
        for (marker,suffix,dialect) in [("/models/","/predictions",AIDialect.replicate),("/run/","/ai/",.cloudflare),("/model/","/converse",.bedrock)] {
            if let r = path.range(of:marker),lower.contains(suffix) { return (dialect,String(path[..<r.lowerBound])) }
        }
        let known:[(String,AIDialect)] = [("/chat/completions",.openAIChat),("/responses",.openAIResponses),
            ("/messages",.anthropic),("/api/chat",.ollama),("/api/generate",.ollama),("/api/embed",.ollama),
            ("/v2/chat",.cohere),("/v2/embed",.cohere),("/embeddings",.openAIChat),("/predictions",.replicate)]
        for (suffix,dialect) in known where lower.hasSuffix(suffix) { return (dialect,String(path.dropLast(suffix.count))) }
        if body["contents"] != nil && (body["generationConfig"] != nil || body["systemInstruction"] != nil) { return (.gemini,path) }
        if body["messages"] != nil && body["max_completion_tokens"] != nil { return (.openAIChat,path) }
        if body["input"] != nil && (body["previous_response_id"] != nil || body["instructions"] != nil) { return (.openAIResponses,path) }
        if body["options"] != nil && body["keep_alive"] != nil { return (.ollama,path) }
        if body["anthropic_version"] != nil { return (.anthropic,path) }
        return (.custom,"")
    }

    static func parse(_ command:String) throws -> AICurl {
        guard command.utf8.count <= 1 << 20 else { throw bad }
        var args = try tokens(command)[...]
        guard args.popFirst() == "curl" else { throw bad }
        var address:String?, method:String?, get = false, data:[String] = [], headers:[String:String] = [:], basic:String?
        func url(_ s:String) throws { guard address == nil else { throw bad }; address = s }
        while let arg = args.popFirst() {
            if ["-s","-S","-sS","--silent","--show-error","-L","--location","-N","--no-buffer"].contains(arg) { continue }
            if arg == "-G" || arg == "--get" { get = true; continue }
            if !arg.hasPrefix("-") { try url(arg); continue }
            var flag = arg, inline:String?
            if arg.hasPrefix("--"),let eq = arg.firstIndex(of:"=") { flag = String(arg[..<eq]); inline = String(arg[arg.index(after:eq)...]) }
            else if !arg.hasPrefix("--"),arg.count > 2 { flag = String(arg.prefix(2)); inline = String(arg.dropFirst(2)) }
            guard let value = inline ?? args.popFirst() else { throw bad }
            switch flag {
            case "--url": try url(value)
            case "-X","--request": method = value.uppercased()
            case "-H","--header":
                guard let colon = value.firstIndex(of:":") else { throw bad }
                let name = String(value[..<colon]), v = value[value.index(after:colon)...].trimmingCharacters(in:.whitespaces)
                try AIBuilderHTTP.header(name,v); headers[name] = v
            case "-u","--user": basic = value
            case "-d","--data","--data-raw","--data-binary","--json":
                guard !value.hasPrefix("@") else { throw bad }
                data.append(value)
                if flag == "--json" { headers["Accept"] = "application/json"; headers["Content-Type"] = "application/json" }
            default: throw bad
            }
        }
        guard let address,var c = URLComponents(string:address),c.host != nil else { throw bad }
        var p = AIProvider(), secret = AISecret(), vars = Set<String>(), bodyCredential:String?
        p.auth = .none; p.isOn = false; p.name = c.host ?? ""
        func capture(_ value:String) -> String {
            if value.hasPrefix("$") {
                let name = value.dropFirst().trimmingCharacters(in:CharacterSet(charactersIn:"{}"))
                if !name.isEmpty,name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) { vars.insert(value) }
                return ""
            }
            return value
        }
        if let user = c.user { basic = user + ":" + (c.password ?? ""); c.user = nil; c.password = nil }
        if let basic {
            let pair = basic.split(separator:":",maxSplits:1,omittingEmptySubsequences:false)
            p.auth = .basic; secret.user = capture(String(pair[0])); secret.key = capture(pair.count == 2 ? String(pair[1]) : "")
        }
        for k in headers.keys.sorted(by:{ $0.lowercased() < $1.lowercased() }) {
            let v = headers[k]!
            if k.lowercased() == "authorization" {
                let parts = v.split(separator:" ",maxSplits:1)
                if parts.first?.lowercased() == "bearer",parts.count == 2 { p.auth = .bearer; secret.key = capture(String(parts[1])) }
                else if parts.first?.lowercased() == "basic",parts.count == 2,let raw = Data(base64Encoded:String(parts[1])),
                        let pair = String(data:raw,encoding:.utf8)?.split(separator:":",maxSplits:1,omittingEmptySubsequences:false),pair.count == 2 {
                    p.auth = .basic; secret.user = String(pair[0]); secret.key = String(pair[1])
                } else { p.auth = .header(name:k,prefix:""); secret.key = capture(v) }
            } else if AIProfile.sensitive(k,v) || v.contains("$") {
                if p.auth == .none { p.auth = .header(name:k,prefix:""); secret.key = capture(v) }
                else { secret.headers[k] = capture(v) }
            } else { p.headers[k] = v }
        }
        var items = c.queryItems ?? []
        if get {
            for d in data {
                guard let query = URLComponents(string:"?"+d) else { throw bad }
                items += query.queryItems ?? []
            }
        }
        for item in items {
            let value = item.value ?? ""
            if AIProfile.sensitive(item.name,value) || (value.contains("$") && template(.object([item.name:.null]))[item.name]?.text == nil) {
                guard p.auth == .none else { throw bad }
                p.auth = .query(name:item.name); secret.key = capture(value)
            } else { p.query[item.name] = value }
        }
        c.query = nil
        let path = c.path
        var body:AIJSON = [:]
        if !get && !data.isEmpty {
            guard let json = AIJSON(data.joined()) else { throw bad }
            body = json
        }
        var (dialect,base) = self.dialect(path,body)
        if get,method == nil || method == "GET" { dialect = .custom; base = "" }
        p.dialect = dialect; c.path = base
        p.base = c.string ?? ""
        _ = try AIBuilderHTTP.address(p.base)
        let verb = method ?? (get || data.isEmpty ? "GET" : "POST")
        _ = try AIBuilderHTTP.request(p,path,verb)
        if dialect == .custom {
            if verb == "GET" {
                for (key,value) in p.query where template(.object([key:.null]))[key]?.text != nil {
                    body[key] = .text(value); p.query[key] = nil
                }
            }
            if let obj = body.object {
                for (k,v) in obj where AIProfile.sensitive(k,v.text ?? "") {
                    if let value = v.text {
                        guard p.auth == .none,bodyCredential == nil else { throw bad }
                        bodyCredential = k; secret.key = capture(value)
                    }
                    body[k] = nil
                }
            }
            var custom = AICustom()
            let streaming = body["stream"]?.bool == true || headers.values.contains("text/event-stream")
            let lines = headers.values.contains("application/x-ndjson")
            custom.chat = .init(path:path,method:verb,body:template(body),flow:lines ? .lines : (streaming ? .sse : .whole))
            custom.abilities = streaming || lines ? [.text,.streaming] : [.text]
            p.custom = custom
        }
        if let entry = AICatalogue.all.first(where:{ !$0.local && $0.id != "other" && URL(string:$0.base)?.host == c.host }) {
            p.service = entry.id; p.name = entry.name
        }
        return .init(provider:p,secret:p.auth == .none && bodyCredential == nil ? nil : secret,variables:vars.sorted(),bodyCredential:bodyCredential)
    }
}
