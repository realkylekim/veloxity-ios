import Foundation
import XCTest
@testable import Veloxity

enum AINativeFixtures {
    static let dialects:[AIDialect] = [.anthropic,.gemini,.ollama,.cohere,.bedrock,.replicate,.huggingFace,.cloudflare]
    static let image = AIMedia(.image,"image/png",Data([1,2,3]))
    static let schema:AIJSON = ["type":"object","properties":["n":["type":"integer"]],"required":["n"],"additionalProperties":false]
    static let paths:[AIDialect:String] = [.anthropic:"/v1/messages",.gemini:"/v1beta/models/sample:streamGenerateContent?alt=sse",
        .ollama:"/api/chat",.cohere:"/v2/chat",.bedrock:"/model/sample/converse-stream",.replicate:"/v1/models/acme/sample/predictions",
        .huggingFace:"/v1/chat/completions",.cloudflare:"/accounts/team/ai/run/sample"]

    static func request(_ d:AIDialect) -> AIRequest {
        var r = AIRequest(model:d == .replicate ? "acme/sample" : "sample",system:"rules",messages:[AIMessage(.user,[.text("question"),.media(image)])])
        r.tools = [AIToolSpec(name:"lookup",about:"Read",schema:schema)]
        return r
    }

    static func line(_ d:AIDialect,_ server:AINativeLoopback) -> AILine {
        var line = server.line(d)
        line.provider.place = ["account":"team","provider":"fastest","chatFormat":"messages","cache":"on","num_ctx":"8192","keep_alive":"5m"]
        if d == .anthropic { line.provider.auth = .header(name:"x-api-key",prefix:"") }
        if d == .gemini { line.provider.auth = .header(name:"x-goog-api-key",prefix:"") }
        return line
    }

    static func check(_ d:AIDialect,_ req:AINativeReceived,_ round:Int) {
        XCTAssertEqual(req.method,"POST")
        XCTAssertEqual(req.path,paths[d])
        XCTAssertEqual(req.headers["content-type"],"application/json")
        let body = req.json, raw = body.string
        XCTAssertTrue(raw.contains("AQID"))
        XCTAssertTrue(raw.contains("lookup") && raw.contains("question") && raw.contains("rules"))
        if d != .anthropic && d != .gemini { XCTAssertEqual(req.headers["authorization"],"Bearer fixture") }
        if round == 2 {
            XCTAssertTrue(raw.contains("returned") && raw.contains("plan"))
            if [.anthropic,.gemini,.bedrock].contains(d) { XCTAssertTrue(raw.contains("sig")) }
            if d != .ollama { XCTAssertTrue(raw.contains("call-7")) }
        }
        switch d {
        case .anthropic:
            XCTAssertEqual(req.headers["anthropic-version"],"2023-06-01")
            XCTAssertEqual(req.headers["x-api-key"],"fixture")
            XCTAssertEqual(body["tools"]?[0]?["cache_control"]?["type"],"ephemeral")
            XCTAssertEqual(body["system"]?[0]?["cache_control"]?["type"],"ephemeral")
            XCTAssertEqual(body["messages"]?.list?.last?["content"]?.list?.last?["cache_control"]?["type"],"ephemeral")
            if round == 2 {
                XCTAssertTrue(raw.contains("redacted_thinking"))
                XCTAssertEqual(body["messages"]?[2]?["content"]?[0]?["content"]?[1]?["type"],"image")
            }
        case .gemini:
            XCTAssertEqual(req.headers["x-goog-api-key"],"fixture")
            XCTAssertNil(body["tools"]?[0]?["functionDeclarations"]?[0]?["parametersJsonSchema"]?["additionalProperties"])
            if round == 2 { XCTAssertEqual(body["contents"]?[2]?["parts"]?[0]?["functionResponse"]?["id"],"call-7") }
        case .ollama:
            XCTAssertEqual(body["options"]?["num_ctx"],8192)
            XCTAssertEqual(body["keep_alive"],"5m")
            if round == 2 { XCTAssertEqual(body["messages"]?.list?.last?["tool_name"],"lookup") }
        case .cohere: if round == 2 { XCTAssertTrue(raw.contains("tool_plan")) }
        case .bedrock: XCTAssertTrue(raw.contains("cachePoint"))
        case .huggingFace: XCTAssertEqual(body["model"],"sample:fastest")
        case .cloudflare: XCTAssertNil(body["model"])
        case .replicate: XCTAssertNotNil(body["input"]?["messages"])
        default: XCTFail()
        }
    }

    static func frame(_ name:String,_ value:AIJSON) -> Data {
        func number(_ value:UInt32) -> Data { withUnsafeBytes(of:value.bigEndian) { Data($0) } }
        var headers = Data()
        for (key,v) in [(":message-type","event"),(":event-type",name),(":content-type","application/json")] {
            headers.append(UInt8(key.utf8.count))
            headers += Data(key.utf8)
            headers += Data([7,0,UInt8(v.utf8.count)])
            headers += Data(v.utf8)
        }
        var data = number(UInt32(headers.count+value.data.count+16))+number(UInt32(headers.count))
        data += number(AINativeFrames.crc(data))
        data += headers+value.data
        data += number(AINativeFrames.crc(data))
        return data
    }

    static func route(_ d:AIDialect,_ round:Int) -> [AINativeLoopback.Handler] {
        let first:AINativeLoopback.Handler = { req,base in
            check(d,req,round)
            if d == .replicate { return .json(["status":"starting","urls":["stream":.text(base+"/events")]]) }
            return reply(d,round)
        }
        if d != .replicate { return [first] }
        return [first,{ req,_ in
            XCTAssertEqual(req.path,"/events")
            XCTAssertEqual(req.headers["accept"],"text/event-stream")
            return reply(d,round)
        }]
    }

    static func reply(_ d:AIDialect,_ round:Int) -> AINativeReply {
        let call = round == 1, refused = round == 3, broken = round == 4
        let fn:AIJSON = ["name":"lookup","arguments":["n":7]]
        let text:AIJSON = "雪"
        var chunks = [AIJSON]()
        func sse(_ packet:AIJSON) -> String {
            let name = d == .replicate ? "output" : packet["type"]?.text ?? "message"
            return "event: \(name)\r\ndata: \(packet.string)\r\n\r\n"
        }
        switch d {
        case .anthropic:
            chunks = [["type":"message_start","message":["usage":["input_tokens":1,"cache_read_input_tokens":2,"cache_creation_input_tokens":3]]]]
            if call {
                chunks += [
                    ["type":"content_block_start","index":0,"content_block":["type":"thinking","thinking":""]],
                    ["type":"content_block_delta","index":0,"delta":["type":"thinking_delta","thinking":"plan"]],
                    ["type":"content_block_delta","index":0,"delta":["type":"signature_delta","signature":"sig"]],
                    ["type":"content_block_stop","index":0],
                    ["type":"content_block_start","index":1,"content_block":["type":"redacted_thinking","data":"opaque"]],
                    ["type":"content_block_stop","index":1],
                    ["type":"content_block_start","index":2,"content_block":["type":"tool_use","id":"call-7","name":"lookup","input":[:]]],
                    ["type":"content_block_delta","index":2,"delta":["type":"input_json_delta","partial_json":"{\"n\":"]],
                    ["type":"content_block_delta","index":2,"delta":["type":"input_json_delta","partial_json":"7}"]],
                    ["type":"content_block_stop","index":2]]
            } else {
                chunks += [["type":"content_block_start","content_block":["type":"text","text":""]],
                           ["type":"content_block_delta","delta":["type":"text_delta","text":text]],
                           ["type":"content_block_delta","delta":["type":"citations_delta","citation":["url":"https://example.org"]]],
                           ["type":"content_block_stop"]]
            }
            chunks.append(["type":"message_delta","delta":["stop_reason":call ? "tool_use" : refused ? "refusal" : "end_turn"],"usage":["output_tokens":4]])
            if !broken { chunks.append(["type":"message_stop"]) }
        case .gemini:
            if refused { return .sse(sse(["promptFeedback":["blockReason":"SAFETY"]])) }
            let parts:AIJSON = call ? [["thought":true,"text":"plan"],["functionCall":["name":"lookup","args":["n":7],"id":"call-7"],"thoughtSignature":"sig"]] : [["text":text]]
            var candidate:AIJSON = ["content":["parts":parts],"groundingMetadata":["groundingChunks":[["web":["uri":"https://example.org"]]]]]
            if !broken { candidate["finishReason"] = "STOP" }
            chunks = [["candidates":[candidate]]]
        case .ollama:
            let message:AIJSON = call ? ["thinking":"plan","tool_calls":[["function":fn]]] : ["content":text]
            chunks = [["message":message,"done":false]]
            if !broken { chunks.append(["done":true,"done_reason":refused ? "content_filter" : "stop"]) }
            return .lines(chunks.map(\.string).joined(separator:"\n")+"\n")
        case .cohere:
            if call {
                chunks = [["type":"tool-plan-delta","delta":["message":["tool_plan":"plan"]]],
                          ["type":"tool-call-start","index":0,"delta":["message":["tool_calls":["id":"call-7","function":["name":"lookup","arguments":""]]]]],
                          ["type":"tool-call-delta","index":0,"delta":["message":["tool_calls":["function":["arguments":"{\"n\":7}"]]]]],
                          ["type":"tool-call-end","index":0]]
            } else {
                chunks = [["type":"content-delta","delta":["message":["content":["type":"text","text":text]]]],
                          ["type":"citation-start","delta":["message":["citations":["sources":[["document":["url":"https://example.org"]]]]]]]]
            }
            if !broken { chunks.append(["type":"message-end","delta":["finish_reason":call ? "TOOL_CALL" : refused ? "TOXICITY" : "COMPLETE"]]) }
        case .bedrock:
            var data = frame("messageStart",["role":"assistant"])
            if call {
                data += frame("contentBlockDelta",["contentBlockIndex":0,"delta":["reasoningContent":["text":"plan"]]])
                data += frame("contentBlockDelta",["contentBlockIndex":0,"delta":["reasoningContent":["signature":"sig"]]])
                data += frame("contentBlockStop",["contentBlockIndex":0])
                data += frame("contentBlockStart",["contentBlockIndex":1,"start":["toolUse":["name":"lookup","toolUseId":"call-7"]]])
                data += frame("contentBlockDelta",["contentBlockIndex":1,"delta":["toolUse":["input":"{\"n\":7}"]]])
            } else { data += frame("contentBlockDelta",["contentBlockIndex":1,"delta":["text":text]]) }
            data += frame("contentBlockStop",["contentBlockIndex":1])
            data += frame("messageStop",["stopReason":call ? "tool_use" : refused ? "guardrail_intervened" : "end_turn"])
            if !broken { data += frame("metadata",["usage":["inputTokens":1,"outputTokens":4,"cacheReadInputTokens":2,"cacheWriteInputTokens":3,"totalTokens":10]]) }
            return AINativeReply(data,"application/vnd.amazon.eventstream")
        default:
            func choice(_ delta:AIJSON,_ reason:AIJSON = .null) -> AIJSON { ["choices":[["delta":delta,"finish_reason":reason]]] }
            if call {
                chunks = [choice(["reasoning_content":"plan"]),
                          choice(["tool_calls":[["index":0,"id":"call-7","function":["name":"lookup","arguments":"{\"n\":"]]]]),
                          choice(["tool_calls":[["index":0,"function":["arguments":"7}"]]]],"tool_calls")]
            } else { chunks = [choice(["content":text],refused ? "content_filter" : "stop")] }
            let end = d == .replicate ? "event: done\ndata: {}\n\n" : "data: [DONE]\n\n"
            return .sse(chunks.map(sse).joined()+(broken ? "" : end))
        }
        return .sse(chunks.map(sse).joined())
    }
}
