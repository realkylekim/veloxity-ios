import Foundation
import XCTest
@testable import Veloxity

final class AITestWireResponses:XCTestCase {
    let adapter = AIOpenAIResponsesAdapter()
    func testResponses() async throws {
        let sealed:AIJSON = ["type":"reasoning","id":"r","encrypted_content":"opaque","summary":[["type":"summary_text","text":"plan"]]]
        let server = try await AITestWireServer { r,_ in
            XCTAssertEqual(r.path,"/v1/responses")
            XCTAssertEqual(r["authorization"],"Bearer fixture")
            XCTAssertEqual(r.json["store"],false)
            XCTAssertEqual(r.json["include"],["reasoning.encrypted_content"])
            XCTAssertEqual(r.json["tools"]?[0]?["type"],"web_search")
            XCTAssertEqual(r.json["text"]?["format"]?["type"],"json_schema")
            XCTAssertEqual(r.json["input"]?[0]?["content"]?[0]?["text"],"hello")
            let message:AIJSON = ["id":"m","type":"message","content":[["type":"output_text","text":"🐈","annotations":[["type":"url_citation","url":"https://a","title":"A"]]]]]
            let call:AIJSON = ["id":"f","type":"function_call","call_id":"c","name":"weather"]
            return .sse([
                ["type":"response.created","response":["status":"in_progress"]],
                ["type":"response.reasoning_summary_text.delta","output_index":0,"delta":"plan"],
                ["type":"response.output_item.done","output_index":0,"item":sealed],
                ["type":"response.output_text.delta","output_index":1,"delta":"🐈"],
                ["type":"response.output_text.done","output_index":1,"text":"🐈"],
                ["type":"response.output_item.done","output_index":1,"item":message],
                ["type":"response.output_item.added","output_index":2,"item":call],
                ["type":"response.function_call_arguments.delta","item_id":"f","delta":"{\"x\":"],
                ["type":"response.function_call_arguments.delta","item_id":"f","delta":"3}"],
                ["type":"response.output_item.done","output_index":2,"item":call],
                ["type":"response.output_item.done","output_index":3,"item":["type":"image_generation_call","result":"YQ=="]],
                ["type":"response.completed","response":["output":[sealed,message,call],"usage":["input_tokens":7,"output_tokens":4,"output_tokens_details":["reasoning_tokens":2]]]]
            ],done:false)
        }
        defer { server.stop() }
        var line = server.line(), model = AIModel(name:"demo",provider:line.provider.id)
        model.facts[.webSearch] = AIFact(answer:.yes,source:.service)
        line.provider.models = [model]
        var request = AIRequest(model:model.name,messages:[AIMessage(.user,"hello")])
        request.schema = ["type":"object"]; request.searches = true; request.extra = ["store":true]
        let a = try await AITestWire.answer(adapter.stream(request,line))
        XCTAssertEqual(a.text,"🐈"); XCTAssertEqual(a.thinking,"plan"); XCTAssertEqual(a.kept.count,1)
        XCTAssertEqual(a.sources.first?.title,"A"); XCTAssertEqual(a.usage.thinking,2)
        XCTAssertEqual(a.calls.count,1); XCTAssertEqual(a.calls.first?.arguments,["x":3]); XCTAssertEqual(a.stop,.tools)
        XCTAssertEqual(a.media.first?.data,Data("a".utf8))
        request.messages = [a.message,AIMessage(.tool,[.result(.init(id:"c",name:"weather",text:"fine"))])]
        let preview = try adapter.preview(request,line)
        let next = try AIJSON(data:preview.httpBody!)["input"]?.list
        XCTAssertEqual(next?.first,sealed)
        XCTAssertEqual(next?.last?["call_id"],"c")
        XCTAssertEqual(next?.last?["type"],"function_call_output")
    }
    func testResponseTerminals() async throws {
        let server = try await AITestWireServer { _,i in
            switch i {
            case 1: return .sse([["type":"response.incomplete","response":["incomplete_details":["reason":"max_output_tokens"]]]],done:false)
            case 2: return .sse([["type":"response.refusal.delta","delta":"no"],["type":"response.completed"]],done:false)
            case 3: return .sse([["type":"response.failed","response":["error":["code":"invalid_api_key","message":"fixture"]]]],done:false)
            default: return .sse([["type":"response.created"]],done:false)
            }
        }
        defer { server.stop() }
        func run() async throws -> AIAnswer { try await AITestWire.answer(adapter.stream(AIRequest(model:"example"),server.line())) }
        let short = try await run(), refused = try await run()
        XCTAssertEqual(short.stop,.length); XCTAssertEqual(refused.stop,.filtered); XCTAssertEqual(refused.text,"no")
        for kind in [AIFault.Kind.credentials,.interrupted] {
            do { _ = try await run(); XCTFail() }
            catch let e as AIFault { XCTAssertEqual(e.kind,kind); XCTAssertFalse(e.note.contains("fixture")) }
        }
    }
    func testRealtime() async throws {
        let server = try await AITestWireServer { req,_ in
            XCTAssertEqual(req.path,"/v1/realtime?model=voice")
            XCTAssertEqual(req["authorization"],"Bearer fixture")
            XCTAssertEqual(req["upgrade"]?.lowercased(),"websocket")
            return .init(websocket:[
                ["type":"session.created"],["type":"response.created","response":["id":"a"]],
                ["type":"response.output_text.delta","delta":"hey"],
                ["type":"response.output_audio.delta","item_id":"audio","delta":"AQI="],
                ["type":"response.function_call_arguments.delta","call_id":"c","delta":"{}"],
                ["type":"response.function_call_arguments.done","call_id":"c","name":"test"],
                ["type":"response.done","response":["status":"cancelled"]]
            ])
        }
        defer { server.stop() }
        let client = try await AIRealtime.connect(model:"voice",server.line())
        try await client.update(instructions:"hello",voice:"v",vad:false)
        try await client.append(Data([1,2]))
        try await client.commit()
        try await client.respond()
        var it = client.events.makeAsyncIterator()
        guard case .ready = await it.next(), case .text("hey") = await it.next(),
              case .audio(let data) = await it.next() else { await client.close(); return XCTFail() }
        XCTAssertEqual(data,Data([1,2]))
        try await client.interrupt(playedMilliseconds:23)
        guard case .call(let call) = await it.next(), case .interrupted = await it.next() else { await client.close(); return XCTFail() }
        XCTAssertEqual(call.name,"test"); XCTAssertEqual(call.arguments,[:])
        try await AITestWire.wait { server.received.count == 6 }
        await client.close()
        let packets = server.received
        XCTAssertEqual(packets.compactMap { $0["type"]?.text },["session.update","input_audio_buffer.append","input_audio_buffer.commit","response.create","response.cancel","conversation.item.truncate"])
        XCTAssertEqual(packets.first?["session"]?["audio"]?["input"]?["format"]?["rate"],24000)
        XCTAssertEqual(packets.last?["audio_end_ms"],23)
        XCTAssertEqual(packets.last?["item_id"],"audio")
    }
}
