import XCTest
import Foundation
@testable import Veloxity

final class AITestWireChat:XCTestCase {
    let adapter = AIOpenAIChatAdapter()
    let request = AIRequest(model:"example",system:"system",messages:[AIMessage(.user,"hello")])
    func testChat() async throws {
        let server = try await AITestWireServer { r,_ in
            XCTAssertEqual(r.path,"/v1/chat/completions")
            XCTAssertEqual(r["authorization"],"Bearer fixture")
            XCTAssertEqual(r["accept"],"text/event-stream")
            XCTAssertEqual(r.json["messages"]?[0]?["content"],"system")
            XCTAssertEqual(r.json["messages"]?[1]?["content"],"hello")
            XCTAssertEqual(r.json["stream_options"]?["include_usage"],true)
            XCTAssertEqual(r.json["max_completion_tokens"],80)
            XCTAssertEqual(r.json["response_format"]?["type"],"json_schema")
            return .sse([
                ["choices":[["delta":["content":"😃字","tool_calls":[
                    ["index":0,"id":"c","function":["name":"one","arguments":"{\"k\":"]],
                    ["index":1,"function":["name":"two","arguments":"{"]]]]]]],
                ["choices":[["delta":["tool_calls":[["index":0,"function":["arguments":"1}"]]]],"finish_reason":"tool_calls"]]],
                ["choices":[],"usage":["prompt_tokens":10,"completion_tokens":4,"prompt_tokens_details":["cached_tokens":3]]]
            ])
        }
        defer { server.stop() }
        var req = request
        req.limit = 80; req.schema = ["type":"object"]
        let line = server.line()
        let preview = try adapter.preview(req,line)
        XCTAssertFalse((preview.value(forHTTPHeaderField:"Authorization") ?? "").contains("fixture"))
        let a = try await AITestWire.answer(adapter.stream(req,line))
        XCTAssertEqual(a.text,"😃字"); XCTAssertEqual(a.stop,.tools); XCTAssertEqual(a.usage.cached,3)
        XCTAssertEqual(a.calls.count,2)
        XCTAssertEqual(a.calls.first?.arguments,["k":1])
        XCTAssertFalse(a.calls.last?.id.isEmpty ?? true)
        XCTAssertEqual(a.calls.last?.broken,"{")
    }
    func testCompatibleServers() async throws {
        let server = try await AITestWireServer { r,i in
            XCTAssertEqual(r["authorization"],"Bearer fixture")
            XCTAssertEqual(r.json["model"],"example")
            switch i {
            case 1:
                XCTAssertEqual(r.path,"/v1/chat/completions")
                return .sse(["<th","ink>隱","藏</thi","nk>A"].map { ["choices":[["delta":["content":.text($0)]]]] })
            case 2:
                XCTAssertEqual(r.path,"/chat/completions")
                return .sse([["citations":["https://a","https://b"],"choices":[["delta":["content":"答"]]]],
                             ["search_results":[["url":"https://a","title":"A"]],"choices":[]]])
            case 3:
                XCTAssertEqual(r.path,"/v1/chat/completions")
                XCTAssertNil(r.json["stream_options"])
                return .sse([["choices":[["delta":["content":[["type":"thinking","thinking":[["text":"h"]]],["type":"text","text":"m"]],
                    "tool_calls":[["id":"not_valid!","function":["name":"n","arguments":[:]]]]]]]]])
            default:
                XCTAssertEqual(r.path,"/api/v1/chat/completions")
                XCTAssertEqual(r.json["reasoning"]?["effort"],"high")
                return .sse([["choices":[["delta":["reasoning":"think","reasoning_details":[["type":"reasoning.encrypted","data":"opaque"]],"content":"r"]]],
                              "usage":["cost":0.02,"completion_tokens":2]]])
            }
        }
        defer { server.stop() }
        let local = try await AITestWire.answer(adapter.stream(request,server.line("llama.cpp")))
        XCTAssertEqual(local.thinking,"隱藏"); XCTAssertEqual(local.text,"A")
        let perplexity = try await AITestWire.answer(adapter.stream(request,server.line("perplexity")))
        XCTAssertEqual(perplexity.sources.count,2); XCTAssertEqual(perplexity.sources.first?.title,"A")
        let mistral = try await AITestWire.answer(adapter.stream(request,server.line("mistral")))
        XCTAssertEqual(mistral.text,"m"); XCTAssertEqual(mistral.thinking,"h"); XCTAssertEqual(mistral.calls.first?.id.count,9)
        var req = request
        req.effort = .high
        let line = server.line("openrouter")
        let router = try await AITestWire.answer(adapter.stream(req,line))
        XCTAssertEqual(router.usage.billed,0.02)
        req.messages = [router.message]
        let replay = try adapter.preview(req,line)
        XCTAssertEqual(try AIJSON(data:replay.httpBody!)["messages"]?[1]?["reasoning_details"]?[0]?["data"],"opaque")
        let other = try adapter.preview(req,server.line())
        XCTAssertNil(try AIJSON(data:other.httpBody!)["messages"]?[1]?["reasoning_details"])
    }
    func testAzureAndOmissions() async throws {
        let server = try await AITestWireServer { r,i in
            XCTAssertEqual(r["api-key"],"fixture")
            XCTAssertNil(r["authorization"])
            XCTAssertEqual(r.path,i <= 3 ? "/openai/deployments/name/chat/completions?api-version=2025-01-01" : "/openai/v1/chat/completions")
            XCTAssertEqual(r.json["top_p"],0.8)
            if i == 1 {
                XCTAssertEqual(r.json["temperature"],0.2)
                return .json(["error":["message":"Unsupported parameter 'temperature'"]],422)
            }
            XCTAssertNil(r.json["temperature"])
            return .json(["choices":[["message":["content":"ok"],"finish_reason":"stop"]]])
        }
        defer { server.stop() }
        var line = server.line("azure-openai"), req = request
        req.temperature = 0.2; req.topP = 0.8; req.streams = false
        line.provider.place = ["deployment":"name","apiVersion":"2025-01-01"]
        for _ in 0..<2 { _ = try await AITestWire.answer(adapter.stream(req,line)) }
        line.provider.base += "/openai/v1"
        _ = try await AITestWire.answer(adapter.stream(req,line))
        XCTAssertEqual(server.count,4)
    }
}
