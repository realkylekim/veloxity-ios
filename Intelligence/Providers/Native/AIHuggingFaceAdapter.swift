import Foundation

struct AIHuggingFaceAdapter:AINativeAdapter {
    func make(_ r:AIRequest,_ line:AILine) throws -> URLRequest {
        let p = line.provider
        if p.place["endpoint"] == "tgi" {
            var parameters:AIJSON = ["details":true,"return_full_text":false]
            parameters["max_new_tokens"] = r.limit.map(AIJSON.int)
            parameters["temperature"] = r.temperature.map(AIJSON.number)
            parameters["top_p"] = r.topP.map(AIJSON.number)
            if !r.stops.isEmpty { parameters["stop"] = .list(r.stops.map(AIJSON.text)) }
            if let schema = r.schema { parameters["grammar"] = ["type":"json","value":schema] }
            let prompt = ([r.system]+r.messages.map(\.text)).filter { !$0.isEmpty }.joined(separator:"\n")
            let body:AIJSON = ["inputs":.text(prompt),"parameters":parameters]
            return try AINative.request(line,r.streams ? "generate_stream" : "generate",body.merged(r.extra))
        }
        var b = AINativeChat.body(r,"huggingFace")
        if let suffix = p.place["provider"], !suffix.isEmpty, !r.model.contains(":") { b["model"] = .text(r.model+":"+suffix) }
        return try AINative.request(line,"v1/chat/completions",b.merged(r.extra))
    }

    func reader(_ r:AIRequest,_ line:AILine) async throws -> AINativeReader {
        let request = try make(r,line)
        if line.provider.place["endpoint"] != "tgi" {
            return try await AINativeReader(request,line,r.streams ? .sse : .whole,decode:AINativeChatDecoder("huggingFace",r.streams).read)
        }
        return try await AINativeReader(request,line,r.streams ? .sse : .whole) { _,data in
            let j = try AINative.json(data)
            if j["error"] != nil { throw AIFault(.down,"Inference failed.") }
            var out = [AIEvent]()
            if let s = j["token"]?["text"]?.text, j["token"]?["special"]?.bool != true { out.append(.text(s)) }
            if let s = j["generated_text"]?.text {
                if !r.streams { out.append(.text(s)) }
                if let count = j["details"]?["generated_tokens"]?.int { out.append(.usage(AIUsage(output:count))) }
                out.append(.stop(AINative.stop(j["details"]?["finish_reason"]?.text ?? "stop")))
            }
            return out
        }
    }

    private func task(_ model:String,_ line:AILine,embed:Bool = false) -> String {
        if ["dedicated","tgi"].contains(line.provider.place["endpoint"]) { return "" }
        return "hf-inference/models/"+AINative.path(model)+(embed ? "/pipeline/feature-extraction" : "")
    }

    func embed(_ texts:[String],model:String,_ line:AILine) async throws -> (vectors:[[Double]],usage:AIUsage) {
        let j = try await AINative.fetch(line,task(model,line,embed:true),["inputs":.list(texts.map(AIJSON.text))])
        return (try AINative.vectors(j[0]?.double == nil ? j.list : [j],texts.count),AIUsage())
    }

    func hear(_ audio:AIMedia,language:String?,model:String,_ line:AILine) async throws -> String {
        var req = try AINative.request(line,task(model,line),method:"POST")
        if let language {
            let b:AIJSON = ["inputs":.text(audio.data.base64EncodedString()),"parameters":["generate_kwargs":["language":.text(language)]]]
            req.httpBody = b.data
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        } else {
            req.httpBody = audio.data
            try AISigner.header("Content-Type",audio.mime,&req)
        }
        guard let text = try await AINative.json(AINative.send(req,line).0)["text"]?.text else { throw AINative.bad }
        return text
    }

    func draw(_ prompt:String,from:[AIMedia],size:String?,model:String,_ line:AILine) async throws -> [AIMedia] {
        var b:AIJSON = ["inputs":.text(prompt)]
        if let size {
            let pair = size.split(separator:"x").compactMap { Int($0) }
            if pair.count == 2 { b["parameters"] = ["width":.int(pair[0]),"height":.int(pair[1])] }
        }
        if let image = from.first {
            var params = b["parameters"] ?? [:]
            params["prompt"] = .text(prompt)
            b["parameters"] = params
            b["inputs"] = .text(image.data.base64EncodedString())
        }
        let (data,response) = try await AINative.send(AINative.request(line,task(model,line),b),line)
        guard response.mimeType?.hasPrefix("image/") == true else { throw AINative.bad }
        return [AIMedia(.image,response.mimeType ?? "image/png",data)]
    }

    func speak(_ text:String,voice:String,model:String,_ line:AILine) async throws -> AIMedia {
        var input:AIJSON = ["inputs":.text(text)]
        if let field = line.provider.place["voiceField"], !voice.isEmpty {
            input["parameters"] = .object([field:.text(voice)])
        }
        let (bytes,response) = try await AINative.send(AINative.request(line,task(model,line),input),line)
        guard let mime = response.mimeType, mime.hasPrefix("audio/") else { throw AINative.bad }
        return AIMedia(.audio,mime,bytes)
    }

    func film(_ prompt:String,from:[AIMedia],model:String,_ line:AILine,progress:@escaping @Sendable (Double)->Void) async throws -> AIMedia {
        guard from.isEmpty else { throw AIFault(.unsupported,"Text-to-video expects a text prompt.") }
        progress(0)
        let req = try AINative.request(line,task(model,line),["inputs":.text(prompt)])
        let (bytes,response) = try await AINative.send(req,line)
        guard let mime = response.mimeType, mime.hasPrefix("video/") else { throw AINative.bad }
        progress(1)
        return AIMedia(.video,mime,bytes)
    }

    func translate(_ text:String,from:String,to:String,model:String,_ line:AILine) async throws -> String {
        let b:AIJSON = ["inputs":.text(text),"parameters":["src_lang":.text(from),"tgt_lang":.text(to)]]
        let j = try await AINative.fetch(line,task(model,line),b)
        guard let value = (j[0] ?? j)["translation_text"]?.text else { throw AINative.bad }
        return value
    }

    func models(_ line:AILine) async throws -> [AIModel] {
        if line.provider.place["endpoint"] == "tgi" {
            let j = try await AINative.fetch(line,"info")
            guard let id = j["model_id"]?.text else { throw AINative.bad }
            var model = AINative.facts(id,line,nil,[])
            model.context = j["max_input_length"]?.int ?? j["max_input_tokens"]?.int
            return [model]
        }
        var hub = line
        if URL(string:line.provider.base)?.host == "router.huggingface.co" {
            hub = try AINative.external("https://huggingface.co",line,hosts:["huggingface.co"]).1
        }
        let provider = line.provider.place["provider"] ?? "all"
        let filter = line.provider.place["inference_provider"] ?? (["fastest","cheapest","preferred","auto"].contains(provider) ? "all" : provider)
        var request = try AINative.request(hub,"api/models",nil,["inference_provider":filter,"limit":"100"])
        var seen = Set<URL>(), models = [AIModel]()
        while let url = request.url, seen.insert(url).inserted {
            let (data,response) = try await AINative.send(request,hub)
            guard let rows = try AINative.json(data).list else { throw AINative.bad }
            for row in rows {
                guard let id = row["id"]?.text ?? row["modelId"]?.text else { throw AINative.bad }
                let map:[String:AIAbility] = ["text-generation":.text,"conversational":.text,"image-text-to-text":.vision,
                    "automatic-speech-recognition":.transcription,"text-to-image":.imageMaking,"translation":.translation,
                    "feature-extraction":.embeddings,"text-to-speech":.speech,"text-to-video":.videoMaking,"image-to-image":.imageEditing]
                let tasks = (row["inferenceProviderMapping"]?.object ?? [:]).values.compactMap { $0["task"]?.text }
                models.append(AINative.facts(id,line,nil,(tasks+[row["pipeline_tag"]?.text ?? ""]).compactMap { map[$0] }))
            }
            guard let link = response.value(forHTTPHeaderField:"Link")?.components(separatedBy:",").first(where:{ $0.contains("rel=\"next\"") }),
                  let raw = link.split(separator:"<").last?.split(separator:">").first, let next = URL(string:String(raw)),
                  AINative.same(next,hub.provider.base) else { break }
            request.url = next
        }
        return models
    }
}
