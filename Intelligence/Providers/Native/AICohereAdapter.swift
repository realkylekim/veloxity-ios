import Foundation

struct AICohereAdapter:AINativeAdapter {
    func make(_ r:AIRequest,_ line:AILine) throws -> URLRequest {
        var body = AINativeChat.body(r,"cohere")
        var docs = [AIJSON]()
        for message in r.messages {
            for part in message.parts {
                if case .media(let m) = part, m.kind == .document {
                    guard let text = String(data:m.data,encoding:.utf8) else { throw AIFault(.unsupported,"Expected text document.") }
                    docs.append(["data":["text":.text(text),"title":.text(m.name ?? "")]])
                }
            }
        }
        if !docs.isEmpty { body["documents"] = .list(docs) }
        return try AINative.request(line,"v2/chat",body.merged(r.extra))
    }

    func reader(_ r:AIRequest,_ line:AILine) async throws -> AINativeReader {
        var pieces = [Int:AINativeToolPieces](), plan = "", called = false
        return try await AINativeReader(make(r,line),line,r.streams ? .sse : .whole) { name,data in
            let j = try AINative.json(data)
            let type = j["type"]?.text ?? name, delta = j["delta"] ?? j
            let msg = delta["message"], index = j["index"]?.int ?? 0
            if type == "error" || j["error"] != nil { throw AIFault(.down,"Chat stream failed.") }
            var out = [AIEvent]()
            if let s = msg?["tool_plan"]?.text { try AINative.append(s,to:&plan); out.append(.thinking(s)) }
            if let text = msg?["content"]?["text"]?.text { out.append(.text(text)) }
            for block in msg?["content"]?.list ?? [] {
                if let s = block["text"]?.text { out.append(.text(s)) }
            }
            if let c = msg?["tool_calls"], c.object != nil { try pieces[index,default:AINativeToolPieces()].add(c) }
            if type == "tool-call-end" {
                guard let piece = pieces.removeValue(forKey:index) else { throw AINative.bad }
                out.append(try piece.event())
                called = true
            }
            for call in msg?["tool_calls"]?.list ?? [] {
                var piece = AINativeToolPieces()
                try piece.add(call)
                out.append(try piece.event())
                called = true
            }
            if let citations = msg?["citations"] {
                for citation in citations.list ?? [citations] {
                    for source in citation["sources"]?.list ?? [] {
                        let doc = source["document"] ?? source
                        if let url = doc["url"]?.text ?? doc["data"]?["url"]?.text ?? source["id"]?.text {
                            out.append(.source(url:url,title:doc["title"]?.text ?? doc["data"]?["title"]?.text))
                        }
                    }
                }
            }
            if type == "message-end" || !r.streams {
                guard pieces.isEmpty, let reason = delta["finish_reason"]?.text else { throw AINative.broken }
                if reason.hasPrefix("ERROR") { throw AIFault(.down,"Generation failed.") }
                if !plan.isEmpty { out.append(.kept(.thinking(text:plan,sealed:nil,service:"cohere"))) }
                if let u = delta["usage"]?["tokens"] ?? delta["usage"]?["billed_units"] {
                    out.append(.usage(AIUsage(input:u["input_tokens"]?.int ?? 0,output:u["output_tokens"]?.int ?? 0)))
                }
                out.append(.stop(AINative.stop(reason,tools:called)))
            }
            return out
        }
    }

    func models(_ line:AILine) async throws -> [AIModel] {
        var models = [AIModel](), query = [String:String](), seen = Set<String>()
        while true {
            let j = try await AINative.fetch(line,"v1/models",nil,query)
            guard let rows = j["models"]?.list else { throw AINative.bad }
            for row in rows {
                guard let name = row["name"]?.text else { throw AINative.bad }
                let map:[String:AIAbility] = ["chat":.text,"generate":.text,"rerank":.reranking,"embed":.embeddings,
                                               "audio/transcriptions":.transcription,"embed-image":.vision]
                var m = AINative.facts(name,line,nil,(row["endpoints"]?.list ?? []).compactMap { map[$0.text ?? ""] })
                m.context = row["context_length"]?.int
                for (key,a) in ["supports_vision":AIAbility.vision,"supports_tools":.tools,"supports_reasoning":.reasoning] {
                    if let yes = row[key]?.bool { m.facts[a] = AIFact(answer:yes ? .yes : .no,source:.service) }
                }
                models.append(m)
            }
            guard let token = j["next_page_token"]?.text, !token.isEmpty else { return models }
            guard seen.insert(token).inserted else { throw AINative.bad }
            query["page_token"] = token
        }
    }

    func embed(_ texts:[String],model:String,_ line:AILine) async throws -> (vectors:[[Double]],usage:AIUsage) {
        let b:AIJSON = ["model":.text(model),"texts":.list(texts.map(AIJSON.text)),"embedding_types":["float"],
                        "input_type":.text(line.provider.place["input_type"] ?? "search_document")]
        let j = try await AINative.fetch(line,"v2/embed",b)
        return (try AINative.vectors(j["embeddings"]?["float"]?.list,texts.count),AIUsage(input:j["meta"]?["billed_units"]?["input_tokens"]?.int ?? 0))
    }

    func rerank(_ query:String,_ texts:[String],model:String,_ line:AILine) async throws -> [(index:Int,score:Double)] {
        let j = try await AINative.fetch(line,"v2/rerank",["model":.text(model),"query":.text(query),"documents":.list(texts.map(AIJSON.text))])
        guard let rows = j["results"]?.list else { throw AINative.bad }
        return try rows.map {
            guard let i = $0["index"]?.int, texts.indices.contains(i), let s = $0["relevance_score"]?.double else { throw AINative.bad }
            return (i,s)
        }
    }

    func hear(_ audio:AIMedia,language:String?,model:String,_ line:AILine) async throws -> String {
        let req = try AINative.multipart(line,"v2/audio/transcriptions",audio,fields:["model":model,"language":language ?? "auto"])
        guard let text = try await AINative.json(AINative.send(req,line).0)["text"]?.text else { throw AINative.bad }
        return text
    }
}
