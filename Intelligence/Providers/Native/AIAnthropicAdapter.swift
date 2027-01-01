import Foundation

struct AIAnthropicAdapter:AINativeAdapter {
    private let cache:AIJSON = ["type":"ephemeral"]
    private func part(_ item:AIPart,_ service:String) throws -> AIJSON? {
        switch item {
        case .text(let s): return ["type":"text","text":.text(s)]
        case .media(let m):
            guard m.kind == .image || m.mime == "application/pdf" else { throw AIFault(.unsupported,"Expected image or PDF.") }
            return ["type":m.kind == .image ? "image" : "document",
                    "source":["type":"base64","media_type":.text(m.mime),"data":.text(m.data.base64EncodedString())]]
        case .thinking(_,let sealed,let owner): return owner == service ? sealed : nil
        case .call(let c): return ["type":"tool_use","id":.text(c.id),"name":.text(c.name),"input":c.arguments]
        case .result(let r):
            let content = try ([AIPart.text(r.text)] + r.media.map(AIPart.media)).compactMap { try part($0,service) }
            return ["type":"tool_result","tool_use_id":.text(r.id),"is_error":.bool(r.failed),"content":.list(content)]
        }
    }

    func make(_ r:AIRequest,_ line:AILine) throws -> URLRequest {
        let p = line.provider, vertex = p.service == "vertex"
        let owner = vertex ? "vertex.anthropic" : "anthropic"
        let caching = p.place["cache"] != "off"
        var messages = [AIJSON]()
        for msg in r.messages {
            let role:AIJSON = msg.role == .assistant ? "assistant" : "user"
            var blocks = try msg.parts.compactMap { try part($0,owner) }
            if blocks.isEmpty { continue }
            if messages.last?["role"] == role { blocks = (messages.removeLast()["content"]?.list ?? []) + blocks }
            messages.append(["role":role,"content":.list(blocks)])
        }
        if caching, var last = messages.last, var blocks = last["content"]?.list, var block = blocks.last,
           !["thinking","redacted_thinking"].contains(block["type"]?.text) {
            block["cache_control"] = cache
            blocks[blocks.count-1] = block
            last["content"] = .list(blocks)
            messages[messages.count-1] = last
        }
        var b:AIJSON = ["messages":.list(messages),"stream":.bool(r.streams),"max_tokens":.int(r.limit ?? 4096)]
        if !r.system.isEmpty {
            var system:AIJSON = ["type":"text","text":.text(r.system)]
            if caching { system["cache_control"] = cache }
            b["system"] = .list([system])
        }
        var tools:[AIJSON] = r.tools.map { ["name":.text($0.name),"description":.text($0.about),"input_schema":$0.schema] }
        if r.searches { tools.append(["name":"web_search","type":.text(p.place["searchVersion"] ?? "web_search_20260318")]) }
        if !tools.isEmpty {
            if caching { tools[tools.count-1]["cache_control"] = cache }
            b["tools"] = .list(tools)
            var choice:AIJSON
            switch r.choice {
            case .auto: choice = ["type":"auto"]
            case .none: choice = ["type":"none"]
            case .required: choice = ["type":"any"]
            case .only(let name): choice = ["type":"tool","name":.text(name)]
            }
            if r.choice != .none { choice["disable_parallel_tool_use"] = .bool(p.place["parallel"] == "off") }
            b["tool_choice"] = choice
        }
        var output:AIJSON = [:]
        if let schema = r.schema { output["format"] = ["type":"json_schema","schema":schema] }
        switch r.effort {
        case .auto: break
        case .off: b["thinking"] = ["type":"disabled"]
        default:
            if p.place["thinking"] == "extended" {
                let budget = min(max(0,r.limit ?? 4096)-1,r.effort == .low ? 1024 : r.effort == .medium ? 2048 : 4096)
                guard budget >= 1024 else { throw AIFault(.setup,"Increase token limit for thinking.") }
                b["thinking"] = ["type":"enabled","budget_tokens":.int(budget)]
            } else {
                b["thinking"] = ["type":"adaptive"]
                output["effort"] = .text(r.effort.rawValue)
            }
        }
        if output != [:] { b["output_config"] = output }
        b["temperature"] = r.temperature.map(AIJSON.number)
        b["top_p"] = r.topP.map(AIJSON.number)
        if !r.stops.isEmpty { b["stop_sequences"] = .list(r.stops.map(AIJSON.text)) }
        if vertex {
            b["anthropic_version"] = "vertex-2023-10-16"
            let path = try AIGeminiAdapter.vertex(p,"anthropic",r.model,r.streams ? "streamRawPredict" : "rawPredict")
            return try AINative.request(line,path,b.merged(r.extra))
        }
        b["model"] = .text(r.model)
        var req = try AINative.request(line,"v1/messages",b.merged(r.extra))
        try AISigner.header("anthropic-version",p.place["apiVersion"] ?? "2023-06-01",&req)
        return req
    }

    func reader(_ r:AIRequest,_ line:AILine) async throws -> AINativeReader {
        let state = AINativeClaude(owner:line.provider.service == "vertex" ? "vertex.anthropic" : "anthropic")
        return try await AINativeReader(make(r,line),line,r.streams ? .sse : .whole,decode:state.read)
    }

    func models(_ line:AILine) async throws -> [AIModel] {
        if line.provider.service == "vertex" { return try await AIGeminiAdapter().publisherModels(line,"anthropic") }
        var models = [AIModel](), query = [String:String](), pages = Set<String>()
        while true {
            var req = try AINative.request(line,"v1/models",nil,query)
            try AISigner.header("anthropic-version",line.provider.place["apiVersion"] ?? "2023-06-01",&req)
            let json = try await AINative.json(AINative.send(req,line).0)
            guard let rows = json["data"]?.list else { throw AINative.bad }
            for row in rows {
                guard let id = row["id"]?.text else { throw AINative.bad }
                var m = AINative.facts(id,line,row["display_name"]?.text,[])
                m.context = row["max_input_tokens"]?.int
                m.limit = row["max_tokens"]?.int ?? row["max_output_tokens"]?.int
                let c = row["capabilities"]
                let map:[String:AIAbility] = ["image_input":.vision,"pdf_input":.reading,"structured_outputs":.structured,
                    "thinking":.reasoning,"web_search":.webSearch,"code_execution":.code,"tools":.tools,"prompt_caching":.caching]
                for (key,a) in map {
                    let value = c?[key] ?? c?["server_tools"]?[key]
                    if let yes = value?["supported"]?.bool ?? value?.bool { m.facts[a] = AIFact(answer:yes ? .yes : .no,source:.service) }
                }
                let levels = AIRequest.Effort.allCases.filter { c?["effort"]?[$0.rawValue]?["supported"]?.bool == true }
                if !levels.isEmpty { m.efforts = levels }
                models.append(m)
            }
            if json["has_more"]?.bool != true { return models }
            guard let id = json["last_id"]?.text, pages.insert(id).inserted else { throw AINative.bad }
            query["after_id"] = id
        }
    }
}

private final class AINativeClaude {
    let owner:String
    var blocks = [Int:AIJSON](), args = [Int:String]()
    var stop:AIStop?, usage = AIUsage(), uncached = 0
    init(owner:String) { self.owner = owner }

    func sources(_ entries:[AIJSON]) -> [AIEvent] {
        entries.compactMap { entry in
            guard let url = entry["url"]?.text else { return nil }
            return .source(url:url,title:entry["title"]?.text)
        }
    }

    func finish(_ index:Int) throws -> [AIEvent] {
        guard var b = blocks.removeValue(forKey:index) else { throw AINative.bad }
        let raw = args.removeValue(forKey:index)
        switch b["type"]?.text {
        case "tool_use": return [.call(try AINative.call(b["id"]?.text,b["name"]?.text,raw.map(AIJSON.text) ?? b["input"]))]
        case "thinking","redacted_thinking","server_tool_use","web_search_tool_result","code_execution_tool_result","bash_code_execution_tool_result","text_editor_code_execution_tool_result":
            if let raw { b["input"] = AIJSON(raw) }
            return [.kept(.thinking(text:b["thinking"]?.text ?? "",sealed:b,service:owner))] + sources(b["content"]?.list ?? [])
        default: return sources(b["citations"]?.list ?? [])
        }
    }

    func read(_ name:String,_ data:Data) throws -> [AIEvent] {
        let j = try AINative.json(data)
        let type = j["type"]?.text ?? name
        let index = j["index"]?.int ?? 0, delta = j["delta"]
        var out = [AIEvent]()
        if let u = j["usage"] ?? j["message"]?["usage"] {
            uncached = u["input_tokens"]?.int ?? uncached
            usage.cached = u["cache_read_input_tokens"]?.int ?? usage.cached
            usage.cacheWritten = u["cache_creation_input_tokens"]?.int ?? usage.cacheWritten
            usage.output = u["output_tokens"]?.int ?? usage.output
            usage.input = try AINative.sum(uncached,usage.cached,usage.cacheWritten)
            out.append(.usage(usage))
        }
        switch type {
        case "error":
            let kind:AIFault.Kind
            switch j["error"]?["type"]?.text {
            case "overloaded_error","rate_limit_error": kind = .busy
            case "authentication_error": kind = .credentials
            case "invalid_request_error": kind = .rejected
            default: kind = .down
            }
            throw AIFault(kind,"Messages stream error.")
        case "content_block_start","message":
            let entries = j["content"]?.list ?? [j["content_block"] ?? .null]
            for block in entries {
                guard blocks[index] == nil, block["type"] != nil else { throw AINative.bad }
                blocks[index] = block
                if let text = block["text"]?.text, !text.isEmpty { out.append(.text(text)) }
                if let thought = block["thinking"]?.text, !thought.isEmpty { out.append(.thinking(thought)) }
                if type == "message" { out += try finish(index) }
            }
            if type == "message", let reason = j["stop_reason"]?.text { out.append(.stop(AINative.stop(reason))) }
        case "content_block_delta":
            guard var b = blocks[index] else { throw AINative.bad }
            if let text = delta?["text"]?.text { out.append(.text(text)) }
            if let thought = delta?["thinking"]?.text {
                var accumulated = b["thinking"]?.text ?? ""
                try AINative.append(thought,to:&accumulated)
                b["thinking"] = .text(accumulated)
                out.append(.thinking(thought))
            }
            if let sig = delta?["signature"] { b["signature"] = sig }
            if let json = delta?["partial_json"]?.text { try AINative.append(json,to:&args[index,default:""]) }
            if let citation = delta?["citation"] { out += sources([citation]) }
            blocks[index] = b
        case "content_block_stop": out += try finish(index)
        case "message_delta":
            if let reason = delta?["stop_reason"]?.text { stop = AINative.stop(reason) }
        case "message_stop":
            guard blocks.isEmpty, let stop else { throw AINative.broken }
            out.append(.stop(stop))
        default: break
        }
        return out
    }
}


