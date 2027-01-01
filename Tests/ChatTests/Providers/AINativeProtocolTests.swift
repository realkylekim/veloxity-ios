import XCTest
import Foundation
@testable import Veloxity

final class AINativeProtocolTests:XCTestCase {
    typealias Fixtures = AINativeFixtures
    override class func setUp() { super.setUp(); AINative.register() }

    func answer(_ r:AIRequest,_ line:AILine) async throws -> AIAnswer {
        var answer = AIAnswer()
        for try await e in try AIAdapters.of(line.provider.dialect).stream(r,line) {
            XCTAssertNil(answer.stop)
            answer.add(e)
        }
        XCTAssertNotNil(answer.stop)
        return answer
    }

    func testTwoRounds() async throws {
        for d in Fixtures.dialects {
            let server = try AINativeLoopback(Fixtures.route(d,1)+Fixtures.route(d,2))
            defer { server.close() }
            let line = Fixtures.line(d,server)
            var r = Fixtures.request(d)
            let first = try await answer(r,line)
            XCTAssertEqual(first.stop,.tools,d.rawValue)
            XCTAssertEqual(first.thinking,"plan",d.rawValue)
            XCTAssertFalse(first.kept.isEmpty,d.rawValue)
            let call = try XCTUnwrap(first.calls.first)
            XCTAssertEqual(call.arguments,["n":7])
            XCTAssertNil(call.broken)
            XCTAssertEqual(call.name,"lookup")
            if [.bedrock,.anthropic].contains(d) { XCTAssertEqual(first.usage.input,6) }
            let result = AIToolResult(id:call.id,name:call.name,text:"returned",media:[Fixtures.image])
            r.messages += [first.message,AIMessage(.tool,[.result(result)])]
            let second = try await answer(r,line)
            XCTAssertEqual(second.text,"雪",d.rawValue)
            XCTAssertEqual(second.stop,.done,d.rawValue)
            if [.anthropic,.gemini,.cohere].contains(d) { XCTAssertEqual(second.sources.first?.url,"https://example.org") }
        }
    }

    func testRefusalsAndTruncation() async throws {
        for d in Fixtures.dialects {
            let server = try AINativeLoopback(Fixtures.route(d,3)+Fixtures.route(d,4))
            defer { server.close() }
            let line = Fixtures.line(d,server), request = Fixtures.request(d)
            let filtered = try await answer(request,line)
            XCTAssertEqual(filtered.stop,.filtered,d.rawValue)
            do { _ = try await answer(request,line); XCTFail(d.rawValue) }
            catch let e as AIFault { XCTAssertEqual(e.kind,.interrupted,d.rawValue) }
        }
    }

    func testModelFacts() async throws {
        for d in Fixtures.dialects {
            var routes:[AINativeLoopback.Handler] = []
            let ability:AIAbility
            func add(_ path:String,_ result:AIJSON,post:Bool = false) {
                routes.append { req,_ in
                    XCTAssertEqual(req.path,path)
                    XCTAssertEqual(req.method,post ? "POST" : "GET")
                    if post { XCTAssertEqual(req.json["model"],"sample") }
                    if d == .anthropic { XCTAssertEqual(req.headers["anthropic-version"],"2023-06-01") }
                    return .json(result)
                }
            }
            switch d {
            case .anthropic:
                ability = .reasoning
                add("/v1/models",["data":[["id":"sample","max_input_tokens":4096,"capabilities":["thinking":["supported":true]]]],"has_more":true,"last_id":"sample"])
                add("/v1/models?after_id=sample",["data":[],"has_more":false])
            case .gemini:
                ability = .embeddings
                add("/v1beta/models",["models":[["name":"models/sample","inputTokenLimit":4096,"outputTokenLimit":512,"supportedGenerationMethods":["embedContent"]]]])
            case .ollama:
                ability = .tools
                add("/api/tags",["models":[["model":"sample"]]])
                add("/api/show",["capabilities":["tools"],"model_info":["example.context_length":4096]],post:true)
            case .cohere:
                ability = .reranking
                add("/v1/models",["models":[["name":"sample","context_length":4096,"endpoints":["rerank"]]]])
            case .bedrock:
                ability = .streaming
                add("/foundation-models",["modelSummaries":[["modelId":"sample","responseStreamingSupported":true]]])
                add("/inference-profiles",["inferenceProfileSummaries":[["inferenceProfileId":"region.sample","models":[["modelArn":"arn:example/model/sample"]]]]])
            case .replicate:
                ability = .vision
                add("/v1/models",["results":[["owner":"acme","name":"sample","latest_version":["id":"rev"]]]])
                add("/v1/models/acme/sample/versions/rev",["openapi_schema":["components":["schemas":["Input":["properties":["image":["type":"string","format":"uri"]]]]]]])
            case .huggingFace:
                ability = .translation
                add("/api/models?inference_provider=all&limit=100",[["id":"sample","pipeline_tag":"translation"]])
            case .cloudflare:
                ability = .text
                add("/accounts/team/ai/models/search?page=1&per_page=100",["result":[["name":"sample","task":["name":"Text Generation"]]]])
            default: throw AINative.bad
            }
            let server = try AINativeLoopback(routes)
            defer { server.close() }
            let models = try await AIAdapters.of(d).models(Fixtures.line(d,server))
            let m = try XCTUnwrap(models.first)
            XCTAssertEqual(m.can(ability),AIFact(answer:.yes,source:.service))
            XCTAssertEqual(m.can(.computer),.unknown)
            if [.anthropic,.gemini,.ollama,.cohere].contains(d) { XCTAssertEqual(m.context,4096) }
            if d == .bedrock { XCTAssertEqual(models.last?.can(.streaming).answer,.yes) }
        }
    }

    func testErrorsAndPause() async throws {
        let server = try AINativeLoopback([{ _,_ in .sse("event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\",\"message\":\"fixture\"}}\n\n") },
            { _,_ in .json(["type":"message","content":[],"stop_reason":"pause_turn"]) }])
        defer { server.close() }
        let line = Fixtures.line(.anthropic,server)
        var r = Fixtures.request(.anthropic)
        do { _ = try await answer(r,line); XCTFail() }
        catch let fault as AIFault { XCTAssertEqual(fault.kind,.busy); XCTAssertFalse(fault.note.contains("fixture")) }
        r.streams = false
        let result = try await answer(r,line)
        XCTAssertEqual(result.stop,.other("pause_turn"))
    }

    func testCancellation() async throws {
        let opened = expectation(description:"opened")
        let server = try AINativeLoopback([{ _,_ in
            opened.fulfill()
            return AINativeReply(Data(": ping\n\n".utf8),"text/event-stream",hold:true)
        }])
        defer { server.close() }
        let line = Fixtures.line(.anthropic,server)
        let task = Task {
            for try await _ in AIAnthropicAdapter().stream(Fixtures.request(.anthropic),line) {}
        }
        await fulfillment(of:[opened],timeout:2)
        let start = Date()
        task.cancel()
        do { try await task.value } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(start),1)
    }

    func testParsers() throws {
        var parser = AINativeSSE()
        var items = [(String,Data)]()
        for byte in "\u{feff}event: a\rdata: hi\r\ndata: 雪\n\n".utf8 {
            if let packet = try parser.push(byte) { items.append(packet) }
        }
        XCTAssertEqual(items.first?.0,"a")
        XCTAssertEqual(items.first?.1,Data("hi\n雪".utf8))
        XCTAssertEqual(AINativeFrames.crc(Data("123456789".utf8)),0xcbf43926)
        var frame = Fixtures.frame("metadata",[:])
        frame[frame.count-1] ^= 1
        var frames = AINativeFrames()
        XCTAssertThrowsError(try frame.forEach { _ = try frames.push($0) })
        var lines = AINativeLines(bytes:Data(count:AINative.eventLimit))
        XCTAssertThrowsError(try lines.push(1))
        let call = try AINative.call(nil,"name","{")
        XCTAssertEqual(call.arguments,[:])
        XCTAssertEqual(call.broken,"{")
    }
}
