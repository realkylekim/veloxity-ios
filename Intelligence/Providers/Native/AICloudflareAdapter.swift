import Foundation

struct AICloudflareAdapter:AINativeAdapter {
    private func path(_ model:String,_ line:AILine) throws -> String {
        let account = try AINative.escape(AINative.required(line.provider.place["account"]))
        let name = AINative.path(model)
        if let gateway = line.provider.place["gateway"] {
            return "v1/\(account)/\(AINative.escape(gateway))/workers-ai/\(name)"
        }
        return "accounts/\(account)/ai/run/\(name)"
    }

    func make(_ r:AIRequest,_ line:AILine) throws -> URLRequest {
        var b = AINativeChat.body(r,"cloudflare")
        b["model"] = nil
        return try AINative.request(line,path(r.model,line),b.merged(r.extra))
    }

    func reader(_ r:AIRequest,_ line:AILine) async throws -> AINativeReader {
        try await AINativeReader(make(r,line),line,r.streams ? .sse : .whole,decode:AINativeChatDecoder("cloudflare",r.streams).read)
    }

    func models(_ line:AILine) async throws -> [AIModel] {
        let account = try AINative.escape(AINative.required(line.provider.place["account"]))
        let map:[String:AIAbility] = ["text generation":.text,"text embeddings":.embeddings,"automatic speech recognition":.transcription,
            "text-to-image":.imageMaking,"text-to-speech":.speech,"translation":.translation,"image-to-text":.vision,"reranking":.reranking]
        var models = [AIModel](), page = 1
        while true {
            let j = try await AINative.fetch(line,"accounts/\(account)/ai/models/search",nil,["page":String(page),"per_page":"100"])
            guard let rows = j["result"]?.list else { throw AINative.bad }
            for row in rows {
                guard let name = row["name"]?.text else { throw AINative.bad }
                let task = row["task"]?["name"]?.text ?? row["task"]?.text ?? ""
                var m = AINative.facts(name,line,nil,[map[task.lowercased()]].compactMap { $0 })
                for prop in row["properties"]?.list ?? [] {
                    if ["context_window","context_length"].contains(prop["property_id"]?.text ?? "") { m.context = prop["value"]?.int }
                }
                models.append(m)
            }
            guard !rows.isEmpty, page < (j["result_info"]?["total_pages"]?.int ?? 1) else { return models }
            page += 1
        }
    }

    func rerank(_ query:String,_ texts:[String],model:String,_ line:AILine) async throws -> [(index:Int,score:Double)] {
        let contexts:[AIJSON] = texts.map { ["text":.text($0)] }
        let j = try await AINative.fetch(line,path(model,line),["query":.text(query),"contexts":.list(contexts)])
        guard let rows = (j["result"] ?? j)["response"]?.list else { throw AINative.bad }
        return try rows.map {
            guard let i = $0["id"]?.int ?? $0["index"]?.int, texts.indices.contains(i),
                  let score = $0["score"]?.double else { throw AINative.bad }
            return (i,score)
        }
    }

    func embed(_ texts:[String],model:String,_ line:AILine) async throws -> (vectors:[[Double]],usage:AIUsage) {
        let j = try await AINative.fetch(line,path(model,line),["text":.list(texts.map(AIJSON.text))])
        let result = j["result"] ?? j
        return (try AINative.vectors(result["data"]?.list,texts.count),AIUsage(input:result["usage"]?["prompt_tokens"]?.int ?? 0))
    }

    private func media(_ input:AIJSON,_ model:String,_ line:AILine,_ kind:AIMedia.Kind) async throws -> AIMedia {
        let (data,response) = try await AINative.send(AINative.request(line,path(model,line),input),line)
        let key = kind == .image ? "image" : "audio"
        let mime = response.mimeType ?? "application/octet-stream"
        if mime.hasPrefix(key+"/") || mime == "application/octet-stream" { return AIMedia(kind,mime,data) }
        let j = try AINative.json(data)
        guard let raw = (j["result"] ?? j)[key]?.text, let bytes = Data(base64Encoded:raw) else { throw AINative.bad }
        return AIMedia(kind,kind == .image ? "image/jpeg" : "audio/mpeg",bytes)
    }

    func draw(_ prompt:String,from:[AIMedia],size:String?,model:String,_ line:AILine) async throws -> [AIMedia] {
        var b:AIJSON = ["prompt":.text(prompt)]
        b["image_b64"] = from.first.map { .text($0.data.base64EncodedString()) }
        let pair = (size ?? "").split(separator:"x").compactMap { Int($0) }
        if pair.count == 2 { b["width"] = .int(pair[0]); b["height"] = .int(pair[1]) }
        return [try await media(b,model,line,.image)]
    }

    func speak(_ text:String,voice:String,model:String,_ line:AILine) async throws -> AIMedia {
        try await media(["text":.text(text),"speaker":.text(voice),"encoding":"mp3"],model,line,.audio)
    }

    func hear(_ audio:AIMedia,language:String?,model:String,_ line:AILine) async throws -> String {
        var b:AIJSON = [:]
        if line.provider.place["audioFormat"] == "base64" { b["audio"] = .text(audio.data.base64EncodedString()) }
        else { b["audio"] = .list(audio.data.map { .int(Int($0)) }) }
        b["language"] = language.map(AIJSON.text)
        let j = try await AINative.fetch(line,path(model,line),b)
        guard let text = (j["result"] ?? j)["text"]?.text else { throw AINative.bad }
        return text
    }
}
