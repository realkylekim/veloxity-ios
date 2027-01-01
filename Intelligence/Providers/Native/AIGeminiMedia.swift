import Foundation

extension AIGeminiAdapter {
    func embed(_ texts:[String],model:String,_ line:AILine) async throws -> (vectors:[[Double]],usage:AIUsage) {
        let vertex = line.provider.service == "vertex"
        let name = model.hasPrefix("models/") ? model : "models/"+model
        var vectors = [[Double]](), usage = AIUsage()
        let batch = vertex ? 1 : 100
        for start in stride(from:0,to:texts.count,by:batch) {
            let slice = texts[start..<min(start+batch,texts.count)]
            let items:[AIJSON] = slice.map { text in
                if vertex { return ["content":.text(text)] }
                return ["model":.text(name),"content":["parts":[["text":.text(text)]]]]
            }
            let endpoint = try path(line.provider,model,vertex ? "predict" : "batchEmbedContents")
            let body:AIJSON = vertex ? ["instances":.list(items)] : ["requests":.list(items)]
            let j = try await AINative.fetch(line,endpoint,body)
            let rows = j[vertex ? "predictions" : "embeddings"]?.list ?? []
            let entries = rows.map { $0["embeddings"] ?? $0 }
            vectors += try AINative.vectors(entries.compactMap { $0["values"] },items.count)
            for item in entries { usage.input = try AINative.sum(usage.input,item["statistics"]?["token_count"]?.int ?? 0) }
        }
        return (vectors,usage)
    }

    private func generate(_ prompt:String,_ from:[AIMedia],_ model:String,_ config:AIJSON,_ line:AILine) async throws -> [AIMedia] {
        var r = AIRequest(model:model,messages:[AIMessage(.user,[.text(prompt)]+from.map(AIPart.media))])
        r.streams = false
        r.extra = ["generationConfig":config]
        var media = [AIMedia]()
        for try await event in stream(r,line) {
            if case .media(let item) = event { media.append(item) }
            if case .stop(.filtered) = event { throw AIFault(.filtered,"Media generation refused.") }
        }
        guard !media.isEmpty else { throw AINative.bad }
        return media
    }

    func draw(_ prompt:String,from:[AIMedia],size:String?,model:String,_ line:AILine) async throws -> [AIMedia] {
        var config:AIJSON = ["responseModalities":["TEXT","IMAGE"]]
        if let size { config["imageConfig"] = size.contains(":") ? ["aspectRatio":.text(size)] : ["imageSize":.text(size)] }
        return try await generate(prompt,from,model,config,line)
    }

    func speak(_ text:String,voice:String,model:String,_ line:AILine) async throws -> AIMedia {
        let config:AIJSON = ["responseModalities":["AUDIO"],"speechConfig":["voiceConfig":["prebuiltVoiceConfig":["voiceName":.text(voice)]]]]
        let media = try await generate(text,[],model,config,line)
        guard let first = media.first, first.kind == .audio else { throw AINative.bad }
        let mime = first.mime.lowercased()
        guard mime.contains("pcm") || mime.contains("l16") else { return first }
        let rate = mime.components(separatedBy:"rate=").dropFirst().first?.split(separator:";").first.flatMap { Int($0) } ?? 24000
        guard (1...384000).contains(rate) else { throw AINative.bad }
        let pcm = media.reduce(into:Data()) { $0 += $1.data }
        var wav = Data("RIFF".utf8)
        func put(_ n:Int,_ width:Int = 4) {
            for i in 0..<width { wav.append(UInt8(truncatingIfNeeded:n >> (8*i))) }
        }
        put(36+pcm.count)
        wav += Data("WAVEfmt ".utf8)
        put(16); put(1,2); put(1,2); put(rate); put(rate*2); put(2,2); put(16,2)
        wav += Data("data".utf8)
        put(pcm.count)
        wav += pcm
        return AIMedia(.audio,"audio/wav",wav)
    }

    func film(_ prompt:String,from:[AIMedia],model:String,_ line:AILine,progress:@escaping @Sendable (Double)->Void) async throws -> AIMedia {
        let p = line.provider
        var instance:AIJSON = ["prompt":.text(prompt)]
        func image(_ m:AIMedia) -> AIJSON { ["bytesBase64Encoded":.text(m.data.base64EncodedString()),"mimeType":.text(m.mime)] }
        instance["image"] = from.first.map(image)
        let params:AIJSON = ["sampleCount":1]
        if from.count > 1 { instance["lastFrame"] = image(from[1]) }
        progress(0)
        var j = try await AINative.fetch(line,path(p,model,"predictLongRunning"),["instances":[instance],"parameters":params])
        let name = j["name"]?.text
        while j["done"]?.bool != true {
            guard let name, j["error"] == nil else { throw AINative.bad }
            if let percent = j["metadata"]?["progressPercent"]?.double { progress(percent/100) }
            try await Task.sleep(for:.seconds(2))
            if p.service == "vertex" {
                j = try await AINative.fetch(line,path(p,model,"fetchPredictOperation"),["operationName":.text(name)])
            } else {
                j = try await AINative.fetch(line,(p.place["apiVersion"] ?? "v1beta")+"/"+AINative.path(name))
            }
        }
        guard let response = j["response"] else { throw AIFault(.rejected,"Video generation failed.") }
        let result = response["generateVideoResponse"] ?? response
        if (result["raiMediaFilteredCount"]?.int ?? 0) > 0 { throw AIFault(.filtered,"Video refused.") }
        let video = result["generatedSamples"]?[0]?["video"] ?? result["videos"]?[0]
        let bytes:Data
        if let uri = video?["uri"]?.text {
            let (req,other) = try AINative.external(uri,line,hosts:["googleusercontent.com","storage.googleapis.com"])
            bytes = try await AINative.send(req,other).0
        } else if let raw = video?["bytesBase64Encoded"]?.text, let data = Data(base64Encoded:raw) { bytes = data }
        else { throw AINative.bad }
        progress(1)
        return AIMedia(.video,video?["mimeType"]?.text ?? "video/mp4",bytes)
    }
}
