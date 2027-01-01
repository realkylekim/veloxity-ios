import Foundation

struct AIGeminiAdapter:AINativeAdapter {
    static func vertex(_ p:AIProvider,_ publisher:String,_ model:String,_ action:String) throws -> String {
        let region = try AINative.required(p.place["region"]), project = try AINative.required(p.place["project"])
        let host = (region == "global" ? "" : region+"-")+"aiplatform.googleapis.com"
        if let actual = URL(string:p.base)?.host, actual.hasSuffix("googleapis.com"), actual != host { throw AINative.denied }
        return "v1/projects/\(AINative.escape(project))/locations/\(AINative.escape(region))/publishers/\(publisher)/models/\(AINative.escape(model)):\(action)"
    }

    func path(_ p:AIProvider,_ model:String,_ action:String) throws -> String {
        if p.service == "vertex" { return try Self.vertex(p,"google",model,action) }
        let name = model.hasPrefix("models/") ? String(model.dropFirst(7)) : model
        let version = p.place["apiVersion"] ?? "v1beta"
        return "\(version)/models/\(AINative.escape(name)):\(action)"
    }

    private func clean(_ schema:AIJSON) -> AIJSON {
        var out = [String:AIJSON]()
        for (key,v) in schema.object ?? [:] {
            switch key {
            case "properties","$defs": out[key] = .object((v.object ?? [:]).mapValues(clean))
            case "items": out[key] = clean(v)
            case "anyOf","oneOf": out["anyOf"] = .list((v.list ?? []).map(clean))
            case "$ref","description","title","type","format","enum","required","minimum","maximum","minItems","maxItems","propertyOrdering":
                out[key] = v
            default: break
            }
        }
        if schema["nullable"] == true, let t = schema["type"]?.text { out["type"] = [.text(t),"null"] }
        return .object(out)
    }

    private func inline(_ media:AIMedia) -> AIJSON {
        ["inlineData":["mimeType":.text(media.mime),"data":.text(media.data.base64EncodedString())]]
    }

    private func contents(_ r:AIRequest,_ owner:String) -> [AIJSON] {
        var messages = [AIJSON]()
        for message in r.messages {
            var parts = [AIJSON](), signedText = "", signedMedia = 0
            let combined = message.text
            for part in message.parts {
                switch part {
                case .thinking(_,let sealed,let service):
                    if service == owner, let sealed {
                        let block = sealed["signedPart"] ?? sealed
                        if let offset = sealed["offset"]?.int, offset > signedText.utf8.count, offset <= combined.utf8.count {
                            let prefix = String(decoding:combined.utf8.prefix(offset).dropFirst(signedText.utf8.count),as:UTF8.self)
                            parts.append(["text":.text(prefix)])
                            signedText += prefix
                        }
                        parts.append(block)
                        if block["thought"]?.bool != true { signedText += block["text"]?.text ?? "" }
                        if block["inlineData"] != nil { signedMedia += 1 }
                    }
                case .text(let text):
                    let value = text.hasPrefix(signedText) ? String(text.dropFirst(signedText.count)) : text
                    if !value.isEmpty { parts.append(["text":.text(value)]) }
                    signedText = ""
                case .media(let media):
                    if signedMedia > 0 { signedMedia -= 1 } else { parts.append(inline(media)) }
                case .call(let call):
                    var fn:AIJSON = ["name":.text(call.name),"args":call.arguments]
                    if !call.id.hasPrefix("local-") { fn["id"] = .text(call.id) }
                    var block:AIJSON = ["functionCall":fn]
                    if call.sealed?["service"]?.text == owner { block["thoughtSignature"] = call.sealed?["thoughtSignature"] }
                    parts.append(block)
                case .result(let result):
                    var fn:AIJSON = ["name":.text(result.name),"response":[result.failed ? "error" : "output":.text(result.text)]]
                    if !result.id.hasPrefix("local-") { fn["id"] = .text(result.id) }
                    if !result.media.isEmpty { fn["parts"] = .list(result.media.map(inline)) }
                    parts.append(["functionResponse":fn])
                }
            }
            guard !parts.isEmpty else { continue }
            let role:AIJSON = message.role == .assistant ? "model" : "user"
            if messages.last?["role"] == role { parts = (messages.removeLast()["parts"]?.list ?? []) + parts }
            messages.append(["role":role,"parts":.list(parts)])
        }
        return messages
    }

    func make(_ r:AIRequest,_ line:AILine) throws -> URLRequest {
        let p = line.provider
        if p.service == "vertex", p.place["publisher"] == "anthropic" { return try AIAnthropicAdapter().make(r,line) }
        let action = r.streams ? "streamGenerateContent" : "generateContent"
        var body:AIJSON = ["contents":.list(contents(r,p.service == "vertex" ? "vertex.google" : "gemini"))]
        if !r.system.isEmpty { body["systemInstruction"] = ["parts":[["text":.text(r.system)]]] }
        var config:AIJSON = [:], tools = [AIJSON]()
        config["maxOutputTokens"] = r.limit.map(AIJSON.int)
        config["temperature"] = r.temperature.map(AIJSON.number)
        config["topP"] = r.topP.map(AIJSON.number)
        if !r.stops.isEmpty { config["stopSequences"] = .list(r.stops.map(AIJSON.text)) }
        if let schema = r.schema {
            config["responseMimeType"] = "application/json"
            config["responseJsonSchema"] = schema
        }
        if r.effort == .off { config["thinkingConfig"] = ["thinkingBudget":0] }
        else if r.effort != .auto {
            config["thinkingConfig"] = ["thinkingLevel":.text(r.effort.rawValue.uppercased()),"includeThoughts":true]
        }
        if !r.tools.isEmpty {
            let defs:[AIJSON] = r.tools.map { ["name":.text($0.name),"description":.text($0.about),"parametersJsonSchema":clean($0.schema)] }
            tools.append(["functionDeclarations":.list(defs)])
            var choice:AIJSON
            switch r.choice {
            case .auto: choice = ["mode":"AUTO"]
            case .none: choice = ["mode":"NONE"]
            case .required: choice = ["mode":"ANY"]
            case .only(let name): choice = ["mode":"ANY","allowedFunctionNames":[.text(name)]]
            }
            body["toolConfig"] = ["functionCallingConfig":choice]
        }
        if r.searches { tools.append(["googleSearch":[:]]) }
        if !tools.isEmpty { body["tools"] = .list(tools) }
        if config != [:] { body["generationConfig"] = config }
        return try AINative.request(line,path(p,r.model,action),body.merged(r.extra),r.streams ? ["alt":"sse"] : [:])
    }

    func reader(_ r:AIRequest,_ line:AILine) async throws -> AINativeReader {
        let p = line.provider
        if p.service == "vertex", p.place["publisher"] == "anthropic" { return try await AIAnthropicAdapter().reader(r,line) }
        let owner = p.service == "vertex" ? "vertex.google" : "gemini"
        var calls = false, textBytes = 0
        return try await AINativeReader(make(r,line),line,r.streams ? .sse : .whole) { _,data in
            let j = try AINative.json(data)
            if j["error"] != nil { throw AIFault(.down,"Generation failed.") }
            var events = [AIEvent]()
            if let u = j["usageMetadata"] {
                let thought = u["thoughtsTokenCount"]?.int ?? 0
                events.append(.usage(AIUsage(input:try AINative.sum(u["promptTokenCount"]?.int ?? 0,u["toolUsePromptTokenCount"]?.int ?? 0),
                    output:try AINative.sum(u["candidatesTokenCount"]?.int ?? 0,thought),cached:u["cachedContentTokenCount"]?.int ?? 0,thinking:thought)))
            }
            if let reason = j["promptFeedback"]?["blockReason"]?.text, reason != "BLOCK_REASON_UNSPECIFIED" { return events + [.stop(.filtered)] }
            let candidate = j["candidates"]?[0]
            for part in candidate?["content"]?["parts"]?.list ?? [] {
                let thought = part["thought"]?.bool == true
                if let fn = part["functionCall"] {
                    calls = true
                    let sealed:AIJSON? = part["thoughtSignature"].map { ["service":.text(owner),"thoughtSignature":$0] }
                    events.append(.call(try AINative.call(fn["id"]?.text ?? "local-"+UUID().uuidString,fn["name"]?.text,fn["args"],sealed:sealed)))
                    continue
                }
                if let text = part["text"]?.text { events.append(thought ? .thinking(text) : .text(text)) }
                if let media = part["inlineData"], let raw = media["data"]?.text, let bytes = Data(base64Encoded:raw) {
                    let mime = media["mimeType"]?.text ?? "application/octet-stream"
                    let kind:AIMedia.Kind = mime.hasPrefix("audio/") ? .audio : mime.hasPrefix("video/") ? .video : .image
                    events.append(.media(AIMedia(kind,mime,bytes)))
                }
                if thought || part["thoughtSignature"] != nil {
                    let sealed:AIJSON = !thought && textBytes > 0 ? ["signedPart":part,"offset":.int(textBytes)] : part
                    events.append(.kept(.thinking(text:thought ? part["text"]?.text ?? "" : "",sealed:sealed,service:owner)))
                }
                if !thought { textBytes += part["text"]?.text?.utf8.count ?? 0 }
            }
            for chunk in candidate?["groundingMetadata"]?["groundingChunks"]?.list ?? [] {
                if let web = chunk["web"], let url = web["uri"]?.text { events.append(.source(url:url,title:web["title"]?.text)) }
            }
            if let reason = candidate?["finishReason"]?.text { events.append(.stop(AINative.stop(reason,tools:calls))) }
            return events
        }
    }

    func models(_ line:AILine) async throws -> [AIModel] {
        try await publisherModels(line,line.provider.place["publisher"] ?? "google")
    }

    func publisherModels(_ line:AILine,_ publisher:String) async throws -> [AIModel] {
        let vertex = line.provider.service == "vertex"
        let path = vertex ? "v1beta1/publishers/\(AINative.escape(publisher))/models" : (line.provider.place["apiVersion"] ?? "v1beta")+"/models"
        var models = [AIModel](), query = [String:String](), seen = Set<String>()
        while true {
            let j = try await AINative.fetch(line,path,nil,query)
            guard let rows = j[vertex ? "publisherModels" : "models"]?.list else { throw AINative.bad }
            for row in rows {
                guard let name = row["name"]?.text?.split(separator:"/").last else { throw AINative.bad }
                let mapping:[String:AIAbility] = ["generateContent":.text,"streamGenerateContent":.streaming,
                    "embedContent":.embeddings,"batchEmbedContents":.embeddings,"createCachedContent":.caching,"bidiGenerateContent":.realtime]
                let abilities = (row["supportedGenerationMethods"]?.list ?? []).compactMap { mapping[$0.text ?? ""] }
                var m = AINative.facts(String(name),line,row["displayName"]?.text,abilities)
                m.context = row["inputTokenLimit"]?.int
                m.limit = row["outputTokenLimit"]?.int
                if let yes = row["thinking"]?.bool { m.facts[.reasoning] = AIFact(answer:yes ? .yes : .no,source:.service) }
                models.append(m)
            }
            guard let token = j["nextPageToken"]?.text, !token.isEmpty else { return models }
            guard seen.insert(token).inserted else { throw AINative.bad }
            query["pageToken"] = token
        }
    }
}
