import Foundation

extension AIOpenAIBase {
    func embed(_ texts:[String],model:String,_ line:AILine) async throws -> (vectors:[[Double]],usage:AIUsage) {
        let f = AIOpenAIFlavor(line.provider)
        let request = try f.request("embeddings",line,model:model,body:["model":.text(model),"input":.list(texts.map(AIJSON.text))])
        let result = try await fetch(request,line)
        guard let data = result["data"]?.list, data.count == texts.count else { throw AIWireLimit.invalid }
        var vectors = [[Double]](repeating:[],count:texts.count)
        for (position,row) in data.enumerated() {
            let index = row["index"]?.int ?? position
            guard vectors.indices.contains(index), vectors[index].isEmpty,
                  let vector = row["embedding"]?.list, !vector.isEmpty else { throw AIWireLimit.invalid }
            vectors[index] = try vector.map {
                guard let n = $0.double, n.isFinite else { throw AIWireLimit.invalid }
                return n
            }
        }
        return (vectors,AIWireOutput.usage(result["usage"] ?? [:]))
    }
    func rerank(_ query:String,_ texts:[String],model:String,_ line:AILine) async throws -> [(index:Int,score:Double)] {
        let f = AIOpenAIFlavor(line.provider)
        let body:AIJSON = ["model":.text(model),"query":.text(query),"documents":.list(texts.map(AIJSON.text))]
        let result = try await fetch(f.request("rerank",line,model:model,body:body),line)
        guard let items = result["results"]?.list ?? result["data"]?.list ?? result.list else { throw AIWireLimit.invalid }
        return try items.map {
            guard let index = $0["index"]?.int, texts.indices.contains(index),
                  let score = $0["relevance_score"]?.double ?? $0["score"]?.double, score.isFinite else { throw AIWireLimit.invalid }
            return (index,score)
        }
    }
    func speak(_ text:String,voice:String,model:String,_ line:AILine) async throws -> AIMedia {
        let f = AIOpenAIFlavor(line.provider)
        let body:AIJSON = ["model":.text(model),"voice":.text(voice),"input":.text(text),"response_format":"mp3"]
        let (data,http) = try await transfer(f.request("audio/speech",line,model:model,body:body),line)
        guard !data.isEmpty else { throw AIWireLimit.invalid }
        return AIMedia(.audio,http.mimeType ?? "audio/mpeg",data)
    }
    private func multipart(_ path:String,_ model:String,_ fields:[String:String],_ files:[AIMedia],_ field:String,_ line:AILine) throws -> URLRequest {
        var request = try AIOpenAIFlavor(line.provider).request(path,line,model:model)
        let boundary = UUID().uuidString
        var data = Data()
        func add(_ value:String) { data.append(contentsOf:value.utf8) }
        for key in fields.keys.sorted() {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(fields[key] ?? "")\r\n")
        }
        for file in files {
            let ext = ["audio/mpeg":"mp3","audio/mp4":"m4a","image/jpeg":"jpg"][file.mime] ?? file.mime.split(separator:"/").last.map(String.init) ?? "bin"
            let name = (file.name ?? "input."+ext).filter { !$0.isNewline && !"\"\\/\0".contains($0) }
            guard !file.mime.contains(where:\.isNewline) else { throw AIFault(.setup,"Invalid media type.") }
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"; filename=\"\(name)\"\r\nContent-Type: \(file.mime)\r\n\r\n")
            data.append(file.data)
            add("\r\n")
        }
        add("--\(boundary)--\r\n")
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("multipart/form-data; boundary="+boundary,forHTTPHeaderField:"Content-Type")
        return request
    }
    func hear(_ audio:AIMedia,language:String?,model:String,_ line:AILine) async throws -> String {
        var fields = ["model":model,"response_format":"json"]
        fields["language"] = language
        let request = try multipart("audio/transcriptions",model,fields,[audio],"file",line)
        guard let text = try await fetch(request,line)["text"]?.text else { throw AIWireLimit.invalid }
        return text
    }
    func draw(_ prompt:String,from:[AIMedia],size:String?,model:String,_ line:AILine) async throws -> [AIMedia] {
        var fields = ["model":model,"prompt":prompt]
        fields["size"] = size
        let f = AIOpenAIFlavor(line.provider)
        let request = try from.isEmpty
            ? f.request("images/generations",line,model:model,body:.object(fields.mapValues(AIJSON.text)))
            : multipart("images/edits",model,fields,from,from.count == 1 ? "image":"image[]",line)
        let json = try await fetch(request,line)
        guard let items = json["data"]?.list, !items.isEmpty else { throw AIWireLimit.invalid }
        var media = [AIMedia]()
        for item in items {
            if let raw = item["b64_json"]?.text {
                let format = item["output_format"]?.text ?? json["output_format"]?.text ?? "png"
                if case .media(let m) = try AIWireOutput.media(raw,.image,"image/"+format) { media.append(m) }
            } else if let raw = item["url"]?.text, let url = URL(string:raw) {
                // CDN downloads get neither provider headers nor provider credentials.
                var download = line
                if url.host()?.lowercased() != URL(string:line.provider.base)?.host()?.lowercased() {
                    guard url.scheme == "https", AIReach(raw) == .internet else { throw AIWireFault.denied }
                    download.provider.base = "https://" + (url.host() ?? "")
                    download.provider.network.pin = nil
                    download.secret = AISecret()
                }
                let (data,response) = try await transfer(URLRequest(url:url),download)
                try AIWireLimit.check(data.count)
                media.append(AIMedia(.image,response.mimeType ?? "image/png",data))
            } else { throw AIWireLimit.invalid }
        }
        return media
    }
    func film(_ prompt:String,from:[AIMedia],model:String,_ line:AILine,progress:@escaping @Sendable (Double)->Void) async throws -> AIMedia {
        let f = AIOpenAIFlavor(line.provider)
        guard from.count <= 1 else { throw AIFault(.setup,"Use a single reference image.") }
        var body:AIJSON = ["prompt":.text(prompt),"model":.text(model)]
        if let reference = from.first { body["input_reference"] = ["image_url":AIOpenAIFlavor.dataURL(reference)] }
        var job = try await fetch(f.request("videos",line,model:model,body:body),line)
        guard let id = job["id"]?.text, !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || "-_".contains($0) }) else { throw AIWireLimit.invalid }
        let path = "videos/"+id
        while job["status"] != "completed" {
            guard job["status"] == "queued" || job["status"] == "in_progress" else { throw AIWireFault.service(job) }
            progress(min(1,max(0,(job["progress"]?.double ?? 0)/100)))
            do { try await Task.sleep(for:.seconds(2)) } catch { throw AIWireFault.cancelled }
            job = try await fetch(f.request(path,line,model:model),line)
        }
        let (data,response) = try await transfer(f.request(path+"/content",line,model:model),line)
        progress(1)
        return AIMedia(.video,response.mimeType ?? "video/mp4",data)
    }
}
