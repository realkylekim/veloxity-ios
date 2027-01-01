import Foundation
import XCTest
@testable import Veloxity

final class AINativeEndpointTests:XCTestCase {
    func testTaskOutputsAndSignedTail() async throws {
        let server = try AINativeLoopback([
            { req,_ in
                XCTAssertEqual(req.json["contexts"]?[0]?["text"],"a")
                return .json(["result":["response":[["id":0,"score":0.75]]]])
            },{ req,_ in
                XCTAssertEqual(req.json["inputs"],"sample")
                return AINativeReply(Data([1]),"audio/wav")
            },{ req,_ in
                XCTAssertEqual(req.json["inputs"],"scene")
                return AINativeReply(Data([2]),"video/mp4")
            },{ _,_ in
                let a:AIJSON = ["candidates":[["content":["parts":[["text":"雪"]]]]]]
                let b:AIJSON = ["candidates":[["content":["parts":[["text":"tail","thoughtSignature":"opaque"]]],"finishReason":"STOP"]]]
                return .sse("data: \(a.string)\n\ndata: \(b.string)\n\n")
            },{ req,_ in
                let parts = req.json["contents"]?[1]?["parts"]
                XCTAssertEqual(parts?[0]?["text"],"雪")
                XCTAssertEqual(parts?[1]?["text"],"tail")
                XCTAssertEqual(parts?[1]?["thoughtSignature"],"opaque")
                XCTAssertEqual(parts?.list?.count,2)
                return AINativeFixtures.reply(.gemini,2)
            }])
        defer { server.close() }
        let line = AINativeFixtures.line(.cloudflare,server)
        let ranked = try await AICloudflareAdapter().rerank("query",["a"],model:"sample",line)
        XCTAssertEqual(ranked.first?.score,0.75)
        let hf = AIHuggingFaceAdapter()
        let audio = try await hf.speak("sample",voice:"",model:"sample",server.line(.huggingFace))
        XCTAssertEqual(audio.data,Data([1]))
        let movie = try await hf.film("scene",from:[],model:"sample",server.line(.huggingFace)) { _ in }
        XCTAssertEqual(movie.data,Data([2]))
        let gem = AIGeminiAdapter(), gemLine = AINativeFixtures.line(.gemini,server)
        var request = AINativeFixtures.request(.gemini), answer = AIAnswer()
        for try await e in gem.stream(request,gemLine) { answer.add(e) }
        request.messages += [answer.message,AIMessage(.user,"next")]
        for try await _ in gem.stream(request,gemLine) {}
    }

    func testEmbeddings() async throws {
        let vector:AIJSON = [1,2]
        let server = try AINativeLoopback([
            { req,_ in
                XCTAssertEqual(req.path,"/v1beta/models/sample:batchEmbedContents")
                XCTAssertEqual(req.json["requests"]?[1]?["content"]?["parts"]?[0]?["text"],"b")
                return .json(["embeddings":[["values":vector],["values":vector]]])
            },{ req,_ in
                XCTAssertEqual(req.path,"/api/embed")
                XCTAssertEqual(req.json["input"],["a","b"])
                return .json(["embeddings":[vector,vector],"prompt_eval_count":4])
            },{ req,_ in
                XCTAssertEqual(req.path,"/v2/embed")
                XCTAssertEqual(req.json["embedding_types"],["float"])
                return .json(["embeddings":["float":[vector,vector]]])
            },{ req,_ in
                XCTAssertEqual(req.path,"/model/sample/invoke")
                XCTAssertEqual(req.json["inputText"],"a")
                XCTAssertTrue(req.headers["authorization"]?.hasPrefix("AWS4-HMAC-SHA256") == true)
                return .json(["embedding":vector,"inputTextTokenCount":1])
            },{ req,_ in
                XCTAssertEqual(req.json["inputText"],"b")
                return .json(["embedding":vector,"inputTextTokenCount":2])
            },{ req,_ in
                XCTAssertEqual(req.path,"/hf-inference/models/sample/pipeline/feature-extraction")
                XCTAssertEqual(req.json["inputs"],["a","b"])
                return .json([vector,vector])
            },{ req,_ in
                XCTAssertEqual(req.path,"/accounts/team/ai/run/sample")
                XCTAssertEqual(req.json["text"],["a","b"])
                return .json(["result":["data":[vector,vector]]])
            }])
        defer { server.close() }
        let adapters:[any AIAdapter] = [AIGeminiAdapter(),AIOllamaAdapter(),AICohereAdapter(),AIBedrockAdapter(),AIHuggingFaceAdapter(),AICloudflareAdapter()]
        for adapter in adapters {
            var line = server.line()
            line.provider.place = ["account":"team","region":"us-east-1"]
            if adapter is AIBedrockAdapter { line.provider.auth = .aws; line.secret.user = "test" }
            let value = try await adapter.embed(["a","b"],model:"sample",line)
            XCTAssertEqual(value.vectors,[[1,2],[1,2]])
            if adapter is AIBedrockAdapter { XCTAssertEqual(value.usage.input,3) }
        }
    }

    func testGeminiMediaAndVertex() async throws {
        let server = try AINativeLoopback([
            { req,_ in
                XCTAssertEqual(req.path,"/v1beta/models/sample:generateContent")
                XCTAssertEqual(req.json["generationConfig"]?["responseModalities"],["AUDIO"])
                return .json(["candidates":[["finishReason":"STOP","content":["parts":[["inlineData":["mimeType":"audio/L16;rate=24000","data":"AAE="]]]]]]])
            },{ req,_ in
                XCTAssertEqual(req.json["generationConfig"]?["imageConfig"]?["aspectRatio"],"4:3")
                return .json(["candidates":[["finishReason":"STOP","content":["parts":[["inlineData":["mimeType":"image/png","data":"AQID"]]]]]]])
            },{ req,_ in
                XCTAssertEqual(req.path,"/v1beta/models/sample:predictLongRunning")
                XCTAssertEqual(req.json["instances"]?[0]?["prompt"],"scene")
                return .json(["name":"operations/test","done":false])
            },{ req,base in
                XCTAssertEqual(req.path,"/v1beta/operations/test")
                return .json(["done":true,"response":["generateVideoResponse":["generatedSamples":[["video":["uri":.text(base+"/movie")]]]]]])
            },{ req,_ in
                XCTAssertEqual(req.path,"/movie")
                return AINativeReply(Data([4,5]),"video/mp4")
            },{ req,_ in
                XCTAssertEqual(req.path,"/v1/projects/project/locations/global/publishers/google/models/sample:streamGenerateContent?alt=sse")
                return AINativeFixtures.reply(.gemini,2)
            },{ req,_ in
                XCTAssertEqual(req.path,"/v1/projects/project/locations/us-east1/publishers/anthropic/models/sample:streamRawPredict")
                XCTAssertEqual(req.json["anthropic_version"],"vertex-2023-10-16")
                XCTAssertNil(req.json["model"])
                return AINativeFixtures.reply(.anthropic,2)
            }])
        defer { server.close() }
        var line = server.line(.gemini)
        let gem = AIGeminiAdapter()
        let audio = try await gem.speak("text",voice:"voice",model:"sample",line)
        XCTAssertEqual(audio.mime,"audio/wav")
        XCTAssertEqual(audio.data.count,46)
        XCTAssertEqual(audio.data.prefix(4),Data("RIFF".utf8))
        let images = try await gem.draw("draw",from:[],size:"4:3",model:"sample",line)
        XCTAssertEqual(images,[AINativeFixtures.image])
        let film = try await gem.film("scene",from:[],model:"sample",line) { _ in }
        XCTAssertEqual(film.data,Data([4,5]))
        line.provider.service = "vertex"
        for publisher in ["google","anthropic"] {
            line.provider.place = ["project":"project","region":publisher == "google" ? "global" : "us-east1","publisher":publisher]
            var result = AIAnswer()
            for try await event in gem.stream(AINativeFixtures.request(.gemini),line) { result.add(event) }
            XCTAssertEqual(result.text,"雪")
        }
    }

    func testOllamaManagement() async throws {
        let server = try AINativeLoopback([
            { req,_ in
                XCTAssertEqual(req.path,"/api/ps")
                return .json(["models":[["model":"sample","size":4096,"size_vram":1024]]])
            },{ req,_ in
                XCTAssertEqual(req.path,"/api/version")
                return .json(["version":"test"])
            },{ req,_ in
                XCTAssertEqual(req.path,"/api/pull")
                XCTAssertEqual(req.json["model"],"sample")
                return .lines("{\"total\":10,\"completed\":5}\n{\"status\":\"success\"}\n")
            },{ req,_ in
                XCTAssertEqual(req.path,"/api/delete")
                XCTAssertEqual(req.method,"DELETE")
                XCTAssertEqual(req.json["model"],"sample")
                return .json([:])
            }])
        defer { server.close() }
        let adapter = AIOllamaAdapter(), line = server.line(.ollama,.none)
        let load = try await adapter.ps(line)
        XCTAssertEqual(load.first?.vramBytes,1024)
        let version = try await adapter.version(line)
        XCTAssertEqual(version,"test")
        try await adapter.pull("sample",line) { XCTAssertTrue([0.5,1].contains($0)) }
        try await adapter.delete("sample",line)
    }

    func testReplicatePollFilesAndRawSSE() async throws {
        let server = try AINativeLoopback([
            { req,base in
                XCTAssertEqual(req.path,"/v1/files")
                XCTAssertTrue(String(decoding:req.body,as:UTF8.self).contains("name=\"content\""))
                return .json(["urls":["get":.text(base+"/file")]])
            },{ req,base in
                XCTAssertEqual(req.path,"/v1/predictions")
                XCTAssertEqual(req.json["version"],"revision")
                XCTAssertEqual(req.json["input"]?["prompt"],"draw")
                return .json(["status":"processing","urls":["get":.text(base+"/poll")]])
            },{ req,base in
                XCTAssertEqual(req.path,"/poll")
                return .json(["status":"succeeded","output":[.text(base+"/image")]])
            },{ req,_ in
                XCTAssertEqual(req.path,"/image")
                return AINativeReply(Data([1,2,3]),"image/png")
            },{ req,base in
                XCTAssertEqual(req.path,"/v1/models/acme/sample/predictions")
                XCTAssertEqual(req.json["input"]?["prompt"],"question")
                return .json(["urls":["stream":.text(base+"/events")]])
            },{ _,_ in .sse("event: output\ndata: 雪\n\nevent: done\ndata: {}\n\n") }])
        defer { server.close() }
        let line = server.line(.replicate), adapter = AIReplicateAdapter()
        let url = try await adapter.upload(AINativeFixtures.image,line)
        XCTAssertEqual(url,server.base+"/file")
        let images = try await adapter.draw("draw",from:[],size:nil,model:"acme/sample:revision",line)
        XCTAssertEqual(images.first,AINativeFixtures.image)
        var answer = AIAnswer()
        for try await event in adapter.stream(AINativeFixtures.request(.replicate),line) { answer.add(event) }
        XCTAssertEqual(answer.text,"雪")
        XCTAssertEqual(answer.stop,.done)
    }

    func testNativeTasks() async throws {
        let server = try AINativeLoopback([
            { req,_ in
                XCTAssertEqual(req.path,"/v2/rerank")
                XCTAssertEqual(req.json["documents"],["a","b"])
                return .json(["results":[["index":1,"relevance_score":0.8]]])
            },{ req,_ in
                XCTAssertEqual(req.path,"/v2/audio/transcriptions")
                XCTAssertTrue(String(decoding:req.body,as:UTF8.self).contains("name=\"file\""))
                return .json(["text":"ok"])
            },{ req,_ in
                XCTAssertEqual(req.path,"/hf-inference/models/org/sample")
                XCTAssertEqual(req.json["parameters"]?["tgt_lang"],"fr")
                return .json([["translation_text":"bonjour"]])
            },{ req,_ in
                XCTAssertEqual(req.headers["content-type"],"audio/wav")
                return .json(["text":"ok"])
            },{ req,_ in
                XCTAssertEqual(req.path,"/generate_stream")
                XCTAssertEqual(req.json["inputs"],"input")
                return .sse("data: {\"token\":{\"text\":\"雪\"},\"generated_text\":\"雪\",\"details\":{\"finish_reason\":\"eos_token\"}}\n\n")
            },{ req,_ in
                XCTAssertEqual(req.path,"/v1/team/gateway/workers-ai/@cf/test")
                XCTAssertEqual(req.json["speaker"],"voice")
                return AINativeReply(Data([1,2]),"audio/mpeg")
            },{ req,_ in
                XCTAssertEqual(req.json["audio"],[1,2])
                return .json(["result":["text":"ok"]])
            },{ req,_ in
                XCTAssertNil(req.json["model"])
                return .sse("data: {\"response\":\"雪\"}\n\ndata: [DONE]\n\n")
            }])
        defer { server.close() }
        let co = AICohereAdapter(), hf = AIHuggingFaceAdapter(), cf = AICloudflareAdapter()
        var line = server.line()
        let audio = AIMedia(.audio,"audio/wav",Data([1,2]))
        let scores = try await co.rerank("q",["a","b"],model:"model",line)
        XCTAssertEqual(scores.first?.index,1)
        let transcript = try await co.hear(audio,language:"en",model:"model",line)
        XCTAssertEqual(transcript,"ok")
        let translated = try await hf.translate("hi",from:"en",to:"fr",model:"org/sample",line)
        XCTAssertEqual(translated,"bonjour")
        let heard = try await hf.hear(audio,language:nil,model:"org/sample",line)
        XCTAssertEqual(heard,"ok")
        line.provider.place["endpoint"] = "tgi"
        var result = AIAnswer()
        for try await event in hf.stream(AIRequest(model:"model",messages:[AIMessage(.user,"input")]),line) { result.add(event) }
        XCTAssertEqual(result.text,"雪")
        line.provider.place = ["account":"team","gateway":"gateway"]
        let speech = try await cf.speak("sample",voice:"voice",model:"@cf/test",line)
        XCTAssertEqual(speech.data,audio.data)
        let words = try await cf.hear(audio,language:"en",model:"@cf/test",line)
        XCTAssertEqual(words,"ok")
        var answer = AIAnswer()
        for try await event in cf.stream(AINativeFixtures.request(.cloudflare),line) { answer.add(event) }
        XCTAssertEqual(answer.text,"雪")
    }
}
