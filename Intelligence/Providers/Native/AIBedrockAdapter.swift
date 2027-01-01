import Foundation

struct AIBedrockAdapter:AINativeAdapter {
    private func media(_ media:AIMedia) throws -> AIJSON {
        let format = media.mime.split(separator:"/").last.map(String.init) ?? ""
        let source:AIJSON = ["bytes":.text(media.data.base64EncodedString())]
        if media.kind == .image { return ["image":["format":.text(format == "jpg" ? "jpeg" : format),"source":source]] }
        let types = ["plain":"txt","markdown":"md","vnd.openxmlformats-officedocument.wordprocessingml.document":"docx",
                     "msword":"doc","vnd.openxmlformats-officedocument.spreadsheetml.sheet":"xlsx","vnd.ms-excel":"xls"]
        guard media.kind == .document else { throw AIFault(.unsupported,"Expected image or document.") }
        return ["document":["format":.text(types[format] ?? format),"name":"Document","source":source]]
    }

    private func block(_ part:AIPart) throws -> AIJSON? {
        switch part {
        case .text(let s): return ["text":.text(s)]
        case .media(let m): return try media(m)
        case .call(let c): return ["toolUse":["toolUseId":.text(c.id),"name":.text(c.name),"input":c.arguments]]
        case .thinking(_,let sealed,let service): return service == "bedrock" ? sealed : nil
        case .result(let r):
            let content:[AIJSON] = [["text":.text(r.text)]] + (try r.media.map(media))
            var result:AIJSON = ["toolUseId":.text(r.id),"content":.list(content)]
            if r.failed { result["status"] = "error" }
            return ["toolResult":result]
        }
    }

    func make(_ r:AIRequest,_ line:AILine) throws -> URLRequest {
        let cache = line.provider.place["cache"].map { $0 == "on" } ?? (line.provider.models.first { $0.name == r.model }?.can(.caching).answer == .yes)
        let point:AIJSON = ["cachePoint":["type":"default"]]
        var messages = [AIJSON]()
        for m in r.messages {
            var content = try m.parts.compactMap(block)
            if content.isEmpty { continue }
            let role:AIJSON = m.role == .assistant ? "assistant" : "user"
            if messages.last?["role"] == role { content = (messages.removeLast()["content"]?.list ?? [])+content }
            messages.append(["role":role,"content":.list(content)])
        }
        if cache, var last = messages.last, var content = last["content"]?.list {
            content.append(point)
            last["content"] = .list(content)
            messages[messages.count-1] = last
        }
        var body:AIJSON = ["messages":.list(messages)]
        if !r.system.isEmpty {
            var system:[AIJSON] = [["text":.text(r.system)]]
            if cache { system.append(point) }
            body["system"] = .list(system)
        }
        if !r.tools.isEmpty, r.choice != .none {
            var tools:[AIJSON] = r.tools.map { ["toolSpec":["name":.text($0.name),"description":.text($0.about),"inputSchema":["json":$0.schema]]] }
            if cache { tools.append(point) }
            let choice:AIJSON
            switch r.choice {
            case .only(let name): choice = ["tool":["name":.text(name)]]
            case .required: choice = ["any":[:]]
            default: choice = ["auto":[:]]
            }
            body["toolConfig"] = ["tools":.list(tools),"toolChoice":choice]
        }
        var config:AIJSON = [:]
        config["maxTokens"] = r.limit.map(AIJSON.int)
        config["temperature"] = r.temperature.map(AIJSON.number)
        config["topP"] = r.topP.map(AIJSON.number)
        if !r.stops.isEmpty { config["stopSequences"] = .list(r.stops.map(AIJSON.text)) }
        if config != [:] { body["inferenceConfig"] = config }
        if let schema = r.schema {
            body["outputConfig"] = ["textFormat":["type":"json_schema","structure":["jsonSchema":["name":.text(r.schemaName),"schema":.text(schema.string)]]]]
        }
        let endpoint = r.streams ? "converse-stream" : "converse"
        return try AINative.request(line,"model/\(AINative.escape(r.model))/\(endpoint)",body.merged(r.extra))
    }

    func reader(_ r:AIRequest,_ line:AILine) async throws -> AINativeReader {
        let state = AINativeConverse()
        return try await AINativeReader(make(r,line),line,r.streams ? .frames : .whole,decode:state.read)
    }

    func models(_ line:AILine) async throws -> [AIModel] {
        let j = try await AINative.fetch(line,"foundation-models")
        guard let rows = j["modelSummaries"]?.list else { throw AINative.bad }
        let input:[String:AIAbility] = ["IMAGE":.vision,"VIDEO":.videoSeeing,"AUDIO":.hearing,"DOCUMENT":.reading]
        let output:[String:AIAbility] = ["TEXT":.text,"IMAGE":.imageMaking,"VIDEO":.videoMaking,"SPEECH":.speech,"AUDIO":.speech,"EMBEDDING":.embeddings]
        var models = try rows.map { row -> AIModel in
            guard let id = row["modelId"]?.text else { throw AINative.bad }
            let abilities = (row["inputModalities"]?.list ?? []).compactMap { input[$0.text ?? ""] } +
                            (row["outputModalities"]?.list ?? []).compactMap { output[$0.text ?? ""] }
            var m = AINative.facts(id,line,row["modelName"]?.text,abilities)
            if let yes = row["responseStreamingSupported"]?.bool { m.facts[.streaming] = AIFact(answer:yes ? .yes : .no,source:.service) }
            return m
        }
        var query = [String:String](), seen = Set<String>()
        while true {
            let page:AIJSON
            do { page = try await AINative.fetch(line,"inference-profiles",nil,query) }
            catch let fault as AIFault where fault.kind == .forbidden || fault.kind == .missing { return models }
            guard let profiles = page["inferenceProfileSummaries"]?.list else { throw AINative.bad }
            for profile in profiles {
                guard let id = profile["inferenceProfileId"]?.text else { throw AINative.bad }
                var m = AIModel(name:id,title:profile["inferenceProfileName"]?.text,provider:line.provider.id)
                let ids = Set((profile["models"]?.list ?? []).compactMap { $0["modelArn"]?.text?.split(separator:"/").last })
                if ids.count == 1, let key = ids.first, let match = models.first(where:{ $0.name == key }) { m.facts = match.facts }
                models.append(m)
            }
            guard let token = page["nextToken"]?.text, !token.isEmpty else { return models }
            guard seen.insert(token).inserted else { throw AINative.bad }
            query["nextToken"] = token
        }
    }

    func embed(_ texts:[String],model:String,_ line:AILine) async throws -> (vectors:[[Double]],usage:AIUsage) {
        let path = "model/\(AINative.escape(model))/invoke"
        if line.provider.place["embeddingFormat"] == "cohere" {
            let j = try await AINative.fetch(line,path,["texts":.list(texts.map(AIJSON.text)),"input_type":"search_document"])
            return (try AINative.vectors(j["embeddings"]?.list ?? j["embeddings"]?["float"]?.list,texts.count),AIUsage())
        }
        var vectors = [[Double]](), usage = AIUsage()
        for text in texts {
            let j = try await AINative.fetch(line,path,["inputText":.text(text)])
            vectors += try AINative.vectors([j["embedding"] ?? .null],1)
            usage.input = try AINative.sum(usage.input,j["inputTextTokenCount"]?.int ?? 0)
        }
        return (vectors,usage)
    }
}

private final class AINativeConverse {
    struct Block {
        var tool:AIJSON?, raw = "", thought = "", signature = "", redacted = Data()
    }
    var blocks = [Int:Block](), stop:AIStop?

    func kept(_ reasoning:AIJSON) -> AIEvent {
        .kept(.thinking(text:reasoning["reasoningText"]?["text"]?.text ?? "",sealed:["reasoningContent":reasoning],service:"bedrock"))
    }

    func read(_ name:String,_ data:Data) throws -> [AIEvent] {
        let j = try AINative.json(data)
        var out = [AIEvent]()
        let index = j["contentBlockIndex"]?.int ?? 0
        switch name {
        case "contentBlockStart": blocks[index] = Block(tool:j["start"]?["toolUse"])
        case "contentBlockDelta":
            guard let d = j["delta"] else { throw AINative.bad }
            if let s = d["text"]?.text { out.append(.text(s)) }
            if let raw = d["toolUse"]?["input"]?.text { try AINative.append(raw,to:&blocks[index,default:Block()].raw) }
            if let reasoning = d["reasoningContent"] {
                if let s = reasoning["text"]?.text {
                    out.append(.thinking(s))
                    try AINative.append(s,to:&blocks[index,default:Block()].thought)
                }
                if let sig = reasoning["signature"]?.text { try AINative.append(sig,to:&blocks[index,default:Block()].signature) }
                if let raw = reasoning["redactedContent"]?.text, let data = Data(base64Encoded:raw) {
                    guard data.count <= AINative.eventLimit - (blocks[index]?.redacted.count ?? 0) else { throw AINative.large }
                    blocks[index,default:Block()].redacted += data
                }
            }
        case "contentBlockStop":
            if let b = blocks.removeValue(forKey:index) {
                if let tool = b.tool { out.append(.call(try AINative.call(tool["toolUseId"]?.text,tool["name"]?.text,.text(b.raw)))) }
                if !b.thought.isEmpty || !b.signature.isEmpty {
                    var text:AIJSON = ["text":.text(b.thought)]
                    if !b.signature.isEmpty { text["signature"] = .text(b.signature) }
                    out.append(kept(["reasoningText":text]))
                }
                if !b.redacted.isEmpty { out.append(kept(["redactedContent":.text(b.redacted.base64EncodedString())])) }
            }
        case "messageStop": stop = j["stopReason"]?.text.map { AINative.stop($0) }
        case "":
            for b in j["output"]?["message"]?["content"]?.list ?? [] {
                if let s = b["text"]?.text { out.append(.text(s)) }
                if let t = b["toolUse"] { out.append(.call(try AINative.call(t["toolUseId"]?.text,t["name"]?.text,t["input"]))) }
                if let reasoning = b["reasoningContent"] {
                    if let s = reasoning["reasoningText"]?["text"]?.text { out.append(.thinking(s)) }
                    out.append(kept(reasoning))
                }
            }
            stop = j["stopReason"]?.text.map { AINative.stop($0) }
            fallthrough
        case "metadata":
            guard let stop, blocks.isEmpty else { throw AINative.broken }
            if let u = j["usage"] {
                let read = u["cacheReadInputTokens"]?.int ?? 0, write = u["cacheWriteInputTokens"]?.int ?? 0
                let input = u["inputTokens"]?.int ?? 0, output = u["outputTokens"]?.int ?? 0
                let total = try AINative.sum(input,read,write)
                let included = try AINative.sum(input,output) == u["totalTokens"]?.int
                out.append(.usage(AIUsage(input:included ? input : total,output:output,cached:read,cacheWritten:write)))
            }
            out.append(.stop(stop))
        default: if name.hasSuffix("Exception") { throw AIFault(.down,"Converse failed.") }
        }
        return out
    }
}
