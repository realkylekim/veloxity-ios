import Foundation

public struct AIServerLoad:Sendable,Hashable {
    public let name:String
    public let bytes:Int
    public let vramBytes:Int
    public let context:Int?
    public let expires:String?
}

struct AIOllamaAdapter:AINativeAdapter {
    func make(_ r:AIRequest,_ line:AILine) throws -> URLRequest {
        var messages = [AIJSON]()
        if !r.system.isEmpty { messages.append(["role":"system","content":.text(r.system)]) }
        for msg in r.messages {
            var entry:AIJSON = ["role":.text(msg.role.rawValue),"content":.text(msg.text)]
            var images = [AIJSON](), calls = [AIJSON](), results = [AIJSON]()
            for part in msg.parts {
                switch part {
                case .media(let m): images.append(.text(m.data.base64EncodedString()))
                case .thinking(let s,_,let service) where service == "ollama": entry["thinking"] = .text(s)
                case .call(let c): calls.append(["function":["name":.text(c.name),"arguments":c.arguments]])
                case .result(let result):
                    var item:AIJSON = ["role":"tool","tool_name":.text(result.name),"content":.text(result.text)]
                    if !result.media.isEmpty { item["images"] = .list(result.media.map { .text($0.data.base64EncodedString()) }) }
                    results.append(item)
                default: break
                }
            }
            if !images.isEmpty { entry["images"] = .list(images) }
            if !calls.isEmpty { entry["tool_calls"] = .list(calls) }
            if results.isEmpty { messages.append(entry) } else { messages += results }
        }
        var b:AIJSON = ["model":.text(r.model),"messages":.list(messages),"stream":.bool(r.streams)]
        var opts:AIJSON = [:]
        opts["temperature"] = r.temperature.map(AIJSON.number)
        opts["top_p"] = r.topP.map(AIJSON.number)
        opts["num_predict"] = r.limit.map(AIJSON.int)
        opts["num_ctx"] = line.provider.place["num_ctx"].flatMap(Int.init).map(AIJSON.int)
        if !r.stops.isEmpty { opts["stop"] = .list(r.stops.map(AIJSON.text)) }
        if opts != [:] { b["options"] = opts }
        b["keep_alive"] = line.provider.place["keep_alive"].map(AIJSON.text)
        b["format"] = r.schema
        if r.effort != .auto { b["think"] = r.effort == .off ? false : .text(r.effort.rawValue) }
        if !r.tools.isEmpty, r.choice != .none {
            let tools = r.tools.filter { t in if case .only(let name) = r.choice { return t.name == name }; return true }
            b["tools"] = .list(tools.map(AINative.tool))
        }
        return try AINative.request(line,"api/chat",b.merged(r.extra))
    }

    func reader(_ r:AIRequest,_ line:AILine) async throws -> AINativeReader {
        var thought = "", calls = false
        return try await AINativeReader(make(r,line),line,r.streams ? .lines : .whole) { _,data in
            let j = try AINative.json(data), message = j["message"]
            if j["error"] != nil { throw AIFault(.rejected,"Chat failed.") }
            var events = [AIEvent]()
            if let s = message?["thinking"]?.text { try AINative.append(s,to:&thought); events.append(.thinking(s)) }
            if let s = message?["content"]?.text, !s.isEmpty { events.append(.text(s)) }
            for item in message?["tool_calls"]?.list ?? [] {
                let fn = item["function"]
                events.append(.call(try AINative.call(item["id"]?.text,fn?["name"]?.text,fn?["arguments"])))
                calls = true
            }
            if j["done"]?.bool == true {
                if !thought.isEmpty { events.append(.kept(.thinking(text:thought,sealed:nil,service:"ollama"))) }
                events.append(.usage(AIUsage(input:j["prompt_eval_count"]?.int ?? 0,output:j["eval_count"]?.int ?? 0)))
                events.append(.stop(AINative.stop(j["done_reason"]?.text ?? "stop",tools:calls)))
            }
            return events
        }
    }

    func show(_ name:String,_ line:AILine) async throws -> AIModel {
        let j = try await AINative.fetch(line,"api/show",["model":.text(name)])
        let map:[String:AIAbility] = ["completion":.text,"embedding":.embeddings,"tools":.tools,"vision":.vision,
                                      "thinking":.reasoning,"audio":.hearing,"image":.imageMaking]
        let abilities = (j["capabilities"]?.list ?? []).compactMap { map[$0.text ?? ""] }
        var m = AINative.facts(name,line,nil,abilities)
        let info = j["model_info"]
        if let arch = info?["general.architecture"]?.text { m.context = info?[arch+".context_length"]?.int }
        if m.context == nil { m.context = info?.object?.first { $0.key.hasSuffix(".context_length") }?.value.int }
        let levels = (j["thinking"]?["values"]?.list ?? []).compactMap { AIRequest.Effort(rawValue:$0.text ?? "") }
        if !levels.isEmpty { m.efforts = levels }
        return m
    }

    func models(_ line:AILine) async throws -> [AIModel] {
        let j = try await AINative.fetch(line,"api/tags")
        guard let rows = j["models"]?.list else { throw AINative.bad }
        var models = [AIModel]()
        for row in rows {
            guard let name = row["model"]?.text ?? row["name"]?.text else { throw AINative.bad }
            models.append(try await show(name,line))
        }
        return models
    }

    func ps(_ line:AILine) async throws -> [AIServerLoad] {
        let j = try await AINative.fetch(line,"api/ps")
        guard let rows = j["models"]?.list else { throw AINative.bad }
        return try rows.map {
            guard let name = $0["model"]?.text ?? $0["name"]?.text else { throw AINative.bad }
            return AIServerLoad(name:name,bytes:$0["size"]?.int ?? 0,vramBytes:$0["size_vram"]?.int ?? 0,
                                context:$0["context_length"]?.int,expires:$0["expires_at"]?.text)
        }
    }

    func version(_ line:AILine) async throws -> String {
        guard let value = try await AINative.fetch(line,"api/version")["version"]?.text else { throw AINative.bad }
        return value
    }

    func pull(_ model:String,_ line:AILine,progress:@escaping @Sendable (Double)->Void) async throws {
        let req = try AINative.request(line,"api/pull",["model":.text(model),"stream":true])
        let reader = try await AINativeReader(req,line,.lines) { _,data in
            let j = try AINative.json(data)
            if j["error"] != nil { throw AIFault(.rejected,"Pull failed.") }
            if j["status"]?.text == "success" { progress(1); return [.stop(.done)] }
            if let n = j["total"]?.double, n > 0, let m = j["completed"]?.double { progress(min(1,max(0,m/n))) }
            return []
        }
        _ = try await reader.next()
    }

    func delete(_ model:String,_ line:AILine,progress:@Sendable (Double)->Void = { _ in }) async throws {
        progress(0)
        _ = try await AINative.send(AINative.request(line,"api/delete",["model":.text(model)],method:"DELETE"),line)
        progress(1)
    }

    func embed(_ texts:[String],model:String,_ line:AILine) async throws -> (vectors:[[Double]],usage:AIUsage) {
        let j = try await AINative.fetch(line,"api/embed",["model":.text(model),"input":.list(texts.map(AIJSON.text))])
        return (try AINative.vectors(j["embeddings"]?.list,texts.count),AIUsage(input:j["prompt_eval_count"]?.int ?? 0))
    }
}
