import Foundation

enum AIOpenAPI {
    private static let invalid = AIFault(.setup,"Invalid OpenAPI document or local reference.")
    private struct Operation {
        let path:String, method:String, spec:AIJSON, item:AIJSON
        var hint:String { (path + " " + (spec["operationId"]?.text ?? "") + " " + (spec["summary"]?.text ?? "")).lowercased() }
    }
    private struct Document {
        let root:AIJSON
        var budget = 20_000
        mutating func validateRefs(_ node:AIJSON,_ depth:Int = 0) throws {
            guard depth < 64 else { throw invalid }
            if node["$ref"] != nil {
                guard node["$ref"]?.text != nil else { throw invalid }
                _ = try resolve(node)
            }
            for item in node.list ?? [] { try validateRefs(item,depth+1) }
            if let map = node.object { for item in map.values { try validateRefs(item,depth+1) } }
        }
        mutating func resolve(_ node:AIJSON?,_ ancestors:Set<String> = [],_ depth:Int = 0) throws -> AIJSON {
            budget -= 1
            guard depth <= 40,budget >= 0 else { throw invalid }
            guard let node else { return .null }
            guard let ref = node["$ref"]?.text else { return node }
            guard ref.utf8.count < 2048,ref.hasPrefix("#/"),!ancestors.contains(ref),let decoded = ref.dropFirst(2).removingPercentEncoding else { throw invalid }
            var v = root
            for k in decoded.components(separatedBy:"/") {
                let key = k.replacingOccurrences(of:"~1",with:"/").replacingOccurrences(of:"~0",with:"~")
                guard let x = v[key] ?? Int(key).flatMap({ v[$0] }) else { throw invalid }
                v = x
            }
            return try resolve(v,ancestors.union([ref]),depth+1)
        }
        mutating func responsePaths(_ op:Operation) throws -> [String:String] {
            let responses = op.spec["responses"]
            let types = try resolve(responses?["200"] ?? responses?["default"])["content"]
            let schema = (types?["text/event-stream"] ?? types?["application/x-ndjson"] ?? types?["application/json"])?["schema"]
            var queue:[(AIJSON,String,Int)] = [(schema ?? .null,"$",0)], paths:[String:String] = [:]
            var index = 0
            while index < queue.count && index < 512 {
                let (raw,path,depth) = queue[index]
                index += 1
                if depth >= 12 { continue }
                let v = try resolve(raw)
                if let item = v["items"] { queue.append((item,path+"[*]",depth+1)) }
                let props = v["properties"]?.object ?? [:]
                for key in props.keys.sorted() where key.count < 128 && key.allSatisfy({ $0.isLetter || $0.isNumber || "_-".contains($0) }) {
                    let child = path+"."+key
                    if paths[key] == nil { paths[key] = child }
                    if queue.count < 512 { queue.append((props[key]!,child,depth+1)) }
                }
            }
            return paths
        }
        mutating func schema(_ value:AIJSON?,_ depth:Int = 0) throws -> AIJSON {
            guard depth < 32 else { throw invalid }
            let v = try resolve(value)
            if let choices = v["oneOf"]?.list ?? v["anyOf"]?.list { return try schema(choices.first,depth+1) }
            var fields:[String:AIJSON] = [:]
            for (key,item) in v["properties"]?.object ?? [:] where !AIProfile.sensitive(key) {
                if item["readOnly"]?.bool == true { continue }
                if let placeholder = AICurl.template(.object([key:item["type"]?.text == "array" ? [] : .null]))[key]?.text,placeholder.hasPrefix("{{") {
                    fields[key] = .text(placeholder)
                } else {
                    let child = try schema(item,depth+1)
                    if !child.isNull { fields[key] = child }
                }
            }
            var result = AIJSON.object(fields)
            for sub in v["allOf"]?.list ?? [] { result = result.merged(try schema(sub,depth+1)) }
            if result != [:] { return result }
            if let constant = v["const"] ?? v["default"],!AIProfile.sensitive("",constant.text ?? "") { return constant }
            if v["type"]?.text == "array" { return [] }
            return .null
        }
        mutating func call(_ op:Operation,embedding:Bool = false) throws -> AICustom.Call {
            let body = try resolve(op.spec["requestBody"])
            let media = body["content"]?["application/json"]
            var template = try schema(media?["schema"])
            if template.isNull { template = media?["example"] ?? [:] }
            let responses = op.spec["responses"]
            let types = try resolve(responses?["200"] ?? responses?["default"])["content"]?.object ?? [:]
            let flow:AICustom.Flow = types["text/event-stream"] != nil ? .sse :
                (types["application/x-ndjson"] != nil ? .lines : .whole)
            return .init(path:op.path,method:op.method,body:AICurl.template(template,embedding:embedding),flow:flow)
        }
        mutating func auth(_ op:Operation) throws -> AIAuth {
            let schemes = root["components"]?["securitySchemes"]?.object ?? [:]
            let security = op.spec["security"] ?? root["security"]
            if security?.list?.isEmpty == true { return .none }
            let requirements = security?.list ?? schemes.keys.sorted().map { AIJSON.object([$0:[]]) }
            for requirement in requirements {
                if requirement == [:] { return .none }
                guard requirement.object?.count == 1,let name = requirement.object?.keys.first else { continue }
                let entry = try resolve(schemes[name])
                switch entry["type"]?.text {
                case "http":
                    if entry["scheme"]?.text?.lowercased() == "basic" { return .basic }
                    if entry["scheme"]?.text?.lowercased() == "bearer" { return .bearer }
                case "apiKey":
                    guard let k = entry["name"]?.text,!k.isEmpty else { throw invalid }
                    if entry["in"]?.text == "query" { return .query(name:k) }
                    if entry["in"]?.text == "header" { try AIBuilderHTTP.header(k,""); return .header(name:k,prefix:"") }
                case "oauth2":
                    if let flow = entry["flows"]?["authorizationCode"],let url = flow["authorizationUrl"]?.text,let token = flow["tokenUrl"]?.text {
                        guard try AIBuilderHTTP.address(url).scheme == "https",try AIBuilderHTTP.address(token).scheme == "https" else { throw invalid }
                        return .oauth(.init(authorize:url,token:token,client:"",scopes:requirement[name]?.list?.compactMap(\.text) ?? [],redirect:"",audience:nil))
                    }
                    if entry["flows"]?["clientCredentials"] != nil { return .bearer }
                default: break
                }
            }
            guard requirements.isEmpty else { throw AIFault(.unsupported,"Unsupported OpenAPI authentication.") }
            return .none
        }
        mutating func provider(_ base:String?) throws -> AIProvider {
            guard let version = root["openapi"]?.text,version.hasPrefix("3.0.") || version.hasPrefix("3.1."),
                  let paths = root["paths"]?.object else { throw invalid }
            var ops:[Operation] = []
            for path in paths.keys.sorted() where path.hasPrefix("/") && !path.contains("{") {
                let item = try resolve(paths[path])
                for method in ["post","get"] where item[method] != nil {
                    ops.append(.init(path:path,method:method.uppercased(),spec:try resolve(item[method]),item:item))
                }
            }
            func pick(_ hints:[String],_ method:String) -> Operation? {
                for hint in hints {
                    if let op = ops.first(where:{ $0.method == method && $0.hint.contains(hint) }) { return op }
                }
                return nil
            }
            try validateRefs(root)
            let hints = ["chat/completions","chat","messages","responses","generate","completion","prompt","ask","predict","infer","talk"]
            let chat = pick(hints,"POST") ?? pick(hints,"GET")
            let embed = pick(["embed","vector"],"POST"), models = pick(["models","listmodel","engines"],"GET")
            guard let main = chat ?? embed ?? models ?? ops.first(where:{ $0.method == "POST" }) else { throw invalid }
            let server = (main.spec["servers"] ?? main.item["servers"] ?? root["servers"])?[0]
            var address = base ?? server?["url"]?.text ?? ""
            for (k,v) in server?["variables"]?.object ?? [:] where base == nil {
                guard let def = v["default"]?.text else { throw invalid }
                address = address.replacingOccurrences(of:"{\(k)}",with:def)
            }
            guard !address.contains("{") else { throw invalid }
            _ = try AIBuilderHTTP.address(address)
            var p = AIProvider()
            p.grants = .init(answers:[:],masks:true,previews:true)
            p.base = address; p.name = root["info"]?["title"]?.text ?? "OpenAPI"; p.isOn = false
            p.auth = try auth(main); p.dialect = .custom
            var c = AICustom()
            c.abilities = []
            if chat != nil || (embed == nil && models == nil) {
                c.chat = try call(main)
                c.abilities.append(.text)
                if c.chat.flow != .whole { c.abilities.append(.streaming) }
                let paths = try responsePaths(main)
                c.reading.text = paths["delta"] ?? paths["text"] ?? "$.text"
                c.reading.whole = paths["answer"] ?? paths["response"] ?? paths["content"] ?? paths["text"] ?? "$.answer"
                c.reading.stop = paths["finish_reason"] ?? paths["done"] ?? ""
                c.reading.input = paths["input_tokens"] ?? paths["prompt_tokens"] ?? ""
                c.reading.output = paths["output_tokens"] ?? paths["completion_tokens"] ?? ""
                let (dialect,prefix) = AICurl.dialect(main.path,c.chat.body)
                if dialect != .custom {
                    p.dialect = dialect
                    if !prefix.isEmpty { p.base = address.trimmingCharacters(in:CharacterSet(charactersIn:"/")) + prefix }
                }
            }
            if let models {
                c.list = try call(models)
                let paths = try responsePaths(models)
                c.listNames = paths["id"] ?? paths["name"] ?? paths["key"] ?? (paths["models"].map { $0+"[*]" } ?? "$.data[*].id")
                c.listTitles = paths["title"] ?? paths["display_name"] ?? ""
                c.listContext = paths["context_length"] ?? paths["context"] ?? ""
            }
            if let embed {
                c.abilities.append(.embeddings)
                c.embeddings = try call(embed,embedding:true)
                let paths = try responsePaths(embed)
                c.embeddingsVectors = paths["embedding"] ?? paths["vector"] ?? paths["vectors"] ?? paths["embeddings"] ?? "$.data[*].embedding"
            }
            if p.dialect == .custom { p.custom = c }
            for op in [main,embed,models].compactMap({$0}) { _ = try AIBuilderHTTP.request(p,op.path,op.method) }
            return p
        }
    }
    static func parse(_ text:String,base:String? = nil) throws -> AIProvider {
        guard text.utf8.count <= 4 << 20 else { throw AIBuilderHTTP.large }
        let root:AIJSON
        if let json = AIJSON(text) { root = json }
        else { var yaml = try AIBuilderYAML(text); root = try yaml.read() }
        var doc = Document(root:root)
        return try doc.provider(base)
    }
}
