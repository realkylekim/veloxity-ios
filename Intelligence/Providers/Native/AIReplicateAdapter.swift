import Foundation

struct AIReplicateAdapter:AINativeAdapter {
    private func create(_ model:String,_ input:AIJSON,_ line:AILine,_ streams:Bool = false,_ extra:AIJSON = [:]) throws -> URLRequest {
        let parts = model.split(separator:":",maxSplits:1)
        var body:AIJSON = ["input":input]
        if streams { body["stream"] = true }
        let path:String
        if parts.count == 2 || !model.contains("/") {
            body["version"] = .text(String(parts.last ?? ""))
            path = "v1/predictions"
        } else {
            path = "v1/models/"+AINative.path(model)+"/predictions"
        }
        return try AINative.request(line,path,body.merged(extra))
    }

    func make(_ r:AIRequest,_ line:AILine) throws -> URLRequest {
        let place = line.provider.place
        var input:AIJSON = [:]
        if place["chatFormat"] == "messages" {
            input = AINativeChat.body(r,"replicate")
            input["model"] = nil
            input["stream"] = nil
        } else {
            let history = r.messages.map { m in
                let content = m.parts.compactMap { part -> String? in
                    switch part {
                    case .text(let s): return s
                    case .result(let result): return result.text
                    case .call(let call): return call.name+" "+call.arguments.string
                    default: return nil
                    }
                }.joined()
                return r.messages.count == 1 ? content : m.role.rawValue+": "+content
            }
            input[place["promptField"] ?? "prompt"] = .text(history.joined(separator:"\n"))
            if !r.system.isEmpty { input[place["systemField"] ?? "system_prompt"] = .text(r.system) }
            for part in r.messages.flatMap(\.parts) {
                if case .media(let m) = part { input[place["imageField"] ?? "image"] = .text(AINative.dataURL(m)) }
            }
            input["max_tokens"] = r.limit.map(AIJSON.int)
            input["temperature"] = r.temperature.map(AIJSON.number)
            input["top_p"] = r.topP.map(AIJSON.number)
        }
        return try create(r.model,input,line,r.streams,r.extra)
    }

    private func poll(_ initial:AIJSON,_ line:AILine,_ progress:@Sendable (Double)->Void) async throws -> AIJSON {
        var j = initial
        while true {
            try Task.checkCancellation()
            switch j["status"]?.text {
            case "succeeded":
                guard let result = j["output"], !result.isNull else { throw AINative.bad }
                progress(1)
                return result
            case "failed": throw AIFault(.rejected,"Prediction failed.")
            case "canceled","aborted": throw AIFault(.cancelled,"Prediction cancelled.")
            case "starting","processing","queued": break
            default: throw AINative.bad
            }
            if let value = j["progress"]?.double { progress(min(1,max(0,value))) }
            try await Task.sleep(for:.seconds(1))
            let req:URLRequest
            if let url = j["urls"]?["get"]?.text { req = try AINative.external(url,line,hosts:[]).0 }
            else if let id = j["id"]?.text { req = try AINative.request(line,"v1/predictions/"+AINative.escape(id)) }
            else { throw AINative.bad }
            j = try await AINative.json(AINative.send(req,line).0)
        }
    }

    func reader(_ r:AIRequest,_ line:AILine) async throws -> AINativeReader {
        let initial = try await AINative.json(AINative.send(make(r,line),line).0)
        let messages = line.provider.place["chatFormat"] == "messages"
        if r.streams, initial["status"]?.text != "failed", let url = initial["urls"]?["stream"]?.text {
            let (req,other) = try AINative.external(url,line,hosts:["stream.replicate.com"])
            let chat = AINativeChatDecoder("replicate",true)
            let decode:AINativeReader.Decode = { type,data in
                switch type {
                case "output":
                    if messages { return try chat.read("",data) }
                    guard let text = String(data:data,encoding:.utf8) else { throw AINative.bad }
                    return [.text(text)]
                case "done":
                    let reason = try AINative.json(data)["reason"]?.text
                    if reason == "canceled" { throw AIFault(.cancelled,"Prediction cancelled.") }
                    if reason == "error" { throw AIFault(.down,"Prediction failed.") }
                    if let reason { chat.stop = AINative.stop(reason) }
                    return try chat.finish()
                case "error": throw AIFault(.down,"Prediction stream failed.")
                default: return []
                }
            }
            do { return try await AINativeReader(req,other,.sse,decode:decode) }
            catch let fault as AIFault where !AINative.same(req.url,line.provider.base) &&
                (fault.kind == .credentials || fault.kind == .forbidden || fault.status == 401 || fault.status == 403) {
                // A stream on another origin may require a key. Poll the original prediction instead.
                guard initial["urls"]?["get"] != nil || initial["id"] != nil else { throw fault }
            }
        }
        let result = try await poll(initial,line) { _ in }
        if messages { return try AINativeReader(events:AINativeChatDecoder("replicate",false).read("",result.data)) }
        let strings = (result.list ?? [result]).compactMap { $0.text ?? $0["text"]?.text ?? $0["output"]?.text }
        guard !strings.isEmpty else { throw AINative.bad }
        return AINativeReader(events:strings.map(AIEvent.text)+[.stop(.done)])
    }

    func upload(_ media:AIMedia,_ line:AILine) async throws -> String {
        let req = try AINative.multipart(line,"v1/files",media,key:"content")
        let j = try await AINative.json(AINative.send(req,line).0)
        guard let raw = j["urls"]?["get"]?.text else { throw AINative.bad }
        _ = try AINative.external(raw,line,hosts:["replicate.delivery","api.replicate.com"])
        return raw
    }

    func deleteFile(_ id:String,_ line:AILine) async throws {
        _ = try await AINative.send(AINative.request(line,"v1/files/"+AINative.escape(id),method:"DELETE"),line)
    }

    private func generate(_ model:String,_ line:AILine,_ input:AIJSON,_ from:[AIMedia],_ kind:AIMedia.Kind,
                          _ progress:@Sendable (Double)->Void = { _ in }) async throws -> [AIMedia] {
        var body = input
        progress(0)
        var files = [AIJSON]()
        for item in from {
            let value = item.data.count > 256*1024 ? try await upload(item,line) : AINative.dataURL(item)
            files.append(.text(value))
        }
        if !files.isEmpty {
            body[line.provider.place["imageField"] ?? "image"] = files.count == 1 ? files[0] : .list(files)
        }
        let initial = try await AINative.json(AINative.send(create(model,body,line),line).0)
        let output = try await poll(initial,line) { progress($0*0.95) }
        var results = [AIMedia](), total = 0
        for value in output.list ?? [output] {
            guard let raw = value.text ?? value["url"]?.text else { throw AINative.bad }
            let data:Data, mime:String
            if raw.hasPrefix("data:"), let comma = raw.firstIndex(of:","),
               let decoded = Data(base64Encoded:String(raw[raw.index(after:comma)...])) {
                data = decoded
                mime = String(raw[..<comma].dropFirst(5).prefix { $0 != ";" })
            } else {
                let (req,other) = try AINative.external(raw,line,hosts:["replicate.delivery"])
                let response = try await AINative.send(req,other)
                data = response.0
                mime = response.1.mimeType ?? "application/octet-stream"
            }
            total += data.count
            guard total <= AINative.totalLimit else { throw AINative.large }
            results.append(AIMedia(kind,mime,data))
        }
        guard !results.isEmpty else { throw AINative.bad }
        progress(1)
        return results
    }

    func draw(_ prompt:String,from:[AIMedia],size:String?,model:String,_ line:AILine) async throws -> [AIMedia] {
        var b:AIJSON = ["prompt":.text(prompt)]
        let pair = (size ?? "").split(separator:"x").compactMap { Int($0) }
        if pair.count == 2 { b["width"] = .int(pair[0]); b["height"] = .int(pair[1]) }
        else if let size { b["aspect_ratio"] = .text(size) }
        return try await generate(model,line,b,from,.image)
    }

    func speak(_ text:String,voice:String,model:String,_ line:AILine) async throws -> AIMedia {
        let b:AIJSON = ["text":.text(text),"voice":.text(voice)]
        return try await generate(model,line,b,[],.audio)[0]
    }

    func film(_ prompt:String,from:[AIMedia],model:String,_ line:AILine,progress:@escaping @Sendable (Double)->Void) async throws -> AIMedia {
        try await generate(model,line,["prompt":.text(prompt)],from,.video,progress)[0]
    }

    func version(_ model:String,_ id:String?,_ line:AILine) async throws -> AIJSON {
        let base = "v1/models/"+AINative.path(model)
        let j = try await AINative.fetch(line,base+(id.map { "/versions/"+AINative.escape($0) } ?? ""))
        return j["latest_version"] ?? j
    }

    func model(_ name:String,_ version:AIJSON,_ line:AILine) -> AIModel {
        let schemas = version["openapi_schema"]?["components"]?["schemas"]
        let properties = schemas?["Input"]?["properties"]?.object ?? [:]
        var abilities = [AIAbility]()
        if properties["image"] != nil || properties["images"] != nil || properties["input_image"] != nil { abilities.append(.vision) }
        if properties["audio"] != nil { abilities.append(.hearing) }
        if properties["video"] != nil { abilities.append(.videoSeeing) }
        if properties["tools"] != nil { abilities.append(.tools) }
        if properties["response_format"] != nil { abilities.append(.structured) }
        let output = schemas?["Output"]?["items"] ?? schemas?["Output"]
        let mime = output?["contentMediaType"]?.text ?? output?["x-cog-mime-type"]?.text ?? ""
        if mime.hasPrefix("image/") { abilities.append(.imageMaking) }
        else if mime.hasPrefix("video/") { abilities.append(.videoMaking) }
        else if mime.hasPrefix("audio/"), properties["text"] != nil { abilities.append(.speech) }
        else if output?["type"]?.text == "string", output?["format"] == nil { abilities.append(.text) }
        return AINative.facts(name,line,nil,abilities)
    }

    func models(_ line:AILine) async throws -> [AIModel] {
        var req = try AINative.request(line,"v1/models")
        var models = [AIModel](), seen = Set<String>()
        while true {
            let j = try await AINative.json(AINative.send(req,line).0)
            guard let rows = j["results"]?.list else { throw AINative.bad }
            for row in rows {
                guard let owner = row["owner"]?.text, let name = row["name"]?.text else { throw AINative.bad }
                let id = owner+"/"+name
                var v = row["latest_version"] ?? .null
                if v["openapi_schema"] == nil, let key = v["id"]?.text { v = try await version(id,key,line) }
                models.append(model(id,v,line))
            }
            guard let url = j["next"]?.text else { return models }
            guard seen.insert(url).inserted else { throw AINative.bad }
            req = try AINative.external(url,line,hosts:[]).0
        }
    }
}
