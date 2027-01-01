import XCTest
import Foundation
@testable import Veloxity

final class AITestWireMedia:XCTestCase {
    func testCatalogues() async throws {
        let server = try await AITestWireServer { r,i in
            XCTAssertEqual(r.method,"GET")
            XCTAssertEqual(r["authorization"],"Bearer fixture")
            switch i {
            case 1:
                XCTAssertEqual(r.path,"/api/v1/models")
                return .json(["data":[["id":"m","name":"Name","architecture":["input_modalities":["text","image"],"output_modalities":["text"]],
                                     "context_length":8192,"top_provider":["max_completion_tokens":32],
                                     "supported_parameters":["tools","reasoning","response_format"],
                                     "pricing":["prompt":"0.000002","completion":"0.000003","input_cache_read":"0.000001"]]]])
            case 2:
                XCTAssertEqual(r.path,"/catalog/models")
                return .json([["id":"owner/m","capabilities":["tool_calling"],"limits":["max_input_tokens":64,"max_output_tokens":12]]])
            case 3:
                XCTAssertEqual(r.path,"/v1/models")
                return .json(["data":[["id":"m","capabilities":["vision":false,"function_calling":true],"max_context_length":1234]]])
            case 4:
                XCTAssertEqual(r.path,"/v1/language-models")
                return .json(["models":[["name":"m","max_prompt_length":5678,"prompt_text_token_price":10000,"completion_text_token_price":30000]]])
            default:
                XCTAssertEqual(r.path,"/v1/models")
                return .json(["data":[["id":"fake-vision-reasoning"]]])
            }
        }
        defer { server.stop() }
        let adapter = AIOpenAIChatAdapter()
        let m = try await adapter.models(server.line("openrouter")).first
        XCTAssertEqual(m?.context,8192); XCTAssertEqual(m?.limit,32); XCTAssertEqual(m?.price?.input,2)
        XCTAssertEqual(m?.price?.cached,1); XCTAssertEqual(m?.can(.vision),AIFact(answer:.yes,source:.service))
        XCTAssertEqual(m?.can(.structured).answer,.yes)
        let gh = try await adapter.models(server.line("github-models")).first
        XCTAssertEqual(gh?.context,64); XCTAssertEqual(gh?.limit,12); XCTAssertEqual(gh?.can(.tools).answer,.yes)
        let mistral = try await adapter.models(server.line("mistral")).first
        XCTAssertEqual(mistral?.can(.vision).answer,.no); XCTAssertEqual(mistral?.context,1234)
        let x = try await adapter.models(server.line("xai")).first
        XCTAssertEqual(x?.price?.output,3); XCTAssertEqual(x?.context,5678)
        let unknown = try await adapter.models(server.line()).first
        XCTAssertEqual(unknown?.can(.vision),.unknown); XCTAssertNil(unknown?.price)
    }
    func testMedia() async throws {
        let server = try await AITestWireServer { r,_ in
            XCTAssertEqual(r["authorization"],"Bearer fixture")
            if r.method == "POST" && r["content-type"] == "application/json" { XCTAssertEqual(r.json["model"],"m") }
            switch r.path {
            case "/v1/embeddings":
                XCTAssertEqual(r.json["input"],["x","y"])
                return .json(["data":[["index":1,"embedding":[2,3]],["index":0,"embedding":[0,1]]],"usage":["prompt_tokens":4]])
            case "/v1/rerank":
                XCTAssertEqual(r.json["documents"],["x","y"]); XCTAssertEqual(r.json["query"],"q")
                return .json(["results":[["index":1,"relevance_score":0.9]]])
            case "/v1/audio/speech":
                XCTAssertEqual(r.json["voice"],"v")
                return .init(mime:"audio/mpeg",data:Data([1]))
            case "/v1/audio/transcriptions":
                let body = String(decoding:r.body,as:UTF8.self)
                XCTAssertTrue(body.contains("name=\"file\"; filename=\"input.mp3\""))
                XCTAssertTrue(body.contains("name=\"language\"\r\n\r\nen"))
                return .json(["text":"hi"])
            case "/v1/images/generations":
                XCTAssertEqual(r.json["prompt"],"draw")
                return .json(["data":[["b64_json":"AQ=="]]])
            case "/v1/images/edits":
                XCTAssertTrue(String(decoding:r.body,as:UTF8.self).contains("name=\"image\"; filename=\"input.png\""))
                return .json(["data":[["b64_json":"Ag=="]]])
            case "/v1/videos":
                XCTAssertEqual(r.json["input_reference"]?["image_url"],"data:image/png;base64,AQ==")
                return .json(["id":"job","status":"queued","progress":0])
            case "/v1/videos/job":
                XCTAssertEqual(r.method,"GET")
                return .json(["id":"job","status":"completed"])
            case "/v1/videos/job/content": return .init(mime:"video/mp4",data:Data([3]))
            default: XCTFail(); return .json([:],400)
            }
        }
        defer { server.stop() }
        let line = server.line()
        AIWire.register()
        let api = try AIAdapters.of(.openAIResponses)
        let embedding = try await api.embed(["x","y"],model:"m",line)
        XCTAssertEqual(embedding.vectors,[[0,1],[2,3]])
        XCTAssertEqual(embedding.usage.input,4)
        let ranked = try await api.rerank("q",["x","y"],model:"m",server.line("together"))
        XCTAssertEqual(ranked.first?.index,1)
        let spoken = try await api.speak("hi",voice:"v",model:"m",line)
        let transcript = try await api.hear(spoken,language:"en",model:"m",line)
        XCTAssertEqual(transcript,"hi")
        let images = try await api.draw("draw",from:[],size:nil,model:"m",line)
        let edit = try await api.draw("edit",from:images,size:nil,model:"m",line)
        XCTAssertEqual(edit.first?.data,Data([2]))
        let video = try await api.film("go",from:images,model:"m",line) { _ in }
        XCTAssertEqual(video.data,Data([3]))
    }
    func testPartsAndAudio() async throws {
        let server = try await AITestWireServer { r,_ in
            XCTAssertEqual(r.path,"/v1/chat/completions")
            XCTAssertEqual(r["authorization"],"Bearer fixture")
            let parts = r.json["messages"]?[0]?["content"]
            XCTAssertEqual(parts?[0]?["image_url"]?["url"],"data:image/png;base64,AQ==")
            XCTAssertEqual(parts?[1]?["input_audio"]?["format"],"wav")
            XCTAssertEqual(parts?[2]?["file"]?["filename"],"a.pdf")
            XCTAssertEqual(r.json["modalities"],["text","audio"])
            return .sse([["choices":[["delta":["audio":["id":"snd","data":"AQ==","transcript":"Hi"]]]]],
                         ["choices":[["delta":["audio":["data":"Ag=="]],"finish_reason":"stop"]]]])
        }
        defer { server.stop() }
        var request = AIRequest(model:"m",messages:[AIMessage(.user,[
            .media(.init(.image,"image/png",Data([1]))),.media(.init(.audio,"audio/wav",Data([2]))),
            .media(.init(.document,"application/pdf",Data([3]),name:"a.pdf"))])])
        request.extra = ["modalities":["text","audio"],"audio":["voice":"v","format":"pcm16"]]
        let answer = try await AITestWire.answer(AIOpenAIChatAdapter().stream(request,server.line()))
        XCTAssertEqual(answer.text,"Hi"); XCTAssertEqual(answer.media.first?.data,Data([1,2]))
    }
    func testNativeListsAndCompatibilityFallback() async throws {
        let server = try await AITestWireServer { r,i in
            XCTAssertEqual(r.method,"GET")
            switch i {
            case 1:
                XCTAssertEqual(r.path,"/public/v1/models")
                return .json(["data":[["id":"c","pricing":["prompt":"0.000001","completion":"0.000002"],
                                      "limits":["max_context_length":128,"max_completion_tokens":16],"capabilities":["streaming":true]]]])
            case 2:
                XCTAssertEqual(r.path,"/api/v1/models")
                return .json(["models":[["key":"lm","max_context_length":64,
                                         "capabilities":["trained_for_tool_use":true,"reasoning":["allowed_options":["off","low"]]]]]])
            case 3:
                XCTAssertEqual(r.path,"/api/v1/models")
                return .json([:],404)
            default:
                XCTAssertEqual(r.path,"/v1/models")
                return .json(["data":[["id":"fallback"]]])
            }
        }
        defer { server.stop() }
        let api = AIOpenAIChatAdapter()
        var line = server.line("cerebras")
        line.provider.base += "/v1"
        let c = try await api.models(line).first
        XCTAssertEqual(c?.context,128); XCTAssertEqual(c?.price?.input,1); XCTAssertEqual(c?.limit,16)
        line.provider.service = "lmstudio"
        let lm = try await api.models(line).first
        XCTAssertEqual(lm?.name,"lm"); XCTAssertEqual(lm?.can(.tools).answer,.yes); XCTAssertEqual(lm?.efforts,[.off,.low])
        let fallback = try await api.models(line).first
        XCTAssertEqual(fallback?.name,"fallback")
    }
}
