import Foundation
import XCTest
@testable import Veloxity

final class AINativeLimitsTests:XCTestCase {
    private final class Counter:@unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.withLock { count += 1 } }
        var value:Int { lock.withLock { count } }
    }

    func testDemandControlsReads() async throws {
        let first = "{\"message\":{\"content\":\"雪\"},\"done\":false}\n"
        let server = try AINativeLoopback([{ req,_ in
            XCTAssertEqual(req.path,"/api/chat")
            return .lines(first+"{\"message\":{\"content\":\"second\"},\"done\":true}\n")
        }])
        defer { server.close() }
        let reads = Counter()
        var line = server.line(.ollama,.none)
        line.transport = AINativeTestTransport { reads.increment() }
        var iterator = AIOllamaAdapter().stream(AIRequest(model:"sample"),line).makeAsyncIterator()
        XCTAssertEqual(reads.value,0)
        guard case .text("雪") = try await iterator.next() else { return XCTFail() }
        try await Task.sleep(for:.milliseconds(25))
        XCTAssertEqual(reads.value,first.utf8.count)
        guard case .text("second") = try await iterator.next() else { return XCTFail() }
        while let _ = try await iterator.next() {}
    }

    func testAssembledLimits() throws {
        var pieces = AINativeToolPieces()
        let portion = String(repeating:"a",count:AINative.eventLimit/2)
        for _ in 0..<2 { try pieces.add(["function":["arguments":.text(portion)]]) }
        XCTAssertThrowsError(try pieces.add(["function":["arguments":"x"]])) { error in
            XCTAssertEqual((error as? AIFault)?.kind,.tooLong)
        }
        var sse = AINativeSSE()
        sse.size = AINative.eventLimit
        XCTAssertThrowsError(try sse.push(10))
        XCTAssertThrowsError(try AINative.sum(Int.max,1))
        XCTAssertThrowsError(try AINative.sum(-1,1))
    }

    func testPreviewAndIsolation() throws {
        let server = try AINativeLoopback([])
        defer { server.close() }
        var r = AINativeFixtures.request(.anthropic)
        r.schema = AINativeFixtures.schema
        r.choice = .only("lookup")
        r.searches = true
        r.messages.append(AIMessage(.assistant,[.thinking(text:"private",sealed:["type":"thinking","signature":"opaque"],service:"bedrock"),.text("value")]))
        r.messages.append(AIMessage(.user,[.media(AIMedia(.document,"application/pdf",Data([0])))]))
        var line = AINativeFixtures.line(.anthropic,server)
        let preview = try AIAnthropicAdapter().preview(r,line)
        XCTAssertFalse(preview.allHTTPHeaderFields?.values.contains("fixture") == true)
        let body = try AIJSON(data:XCTUnwrap(preview.httpBody))
        XCTAssertEqual(body["tool_choice"]?["name"],"lookup")
        XCTAssertEqual(body["tools"]?[1]?["name"],"web_search")
        XCTAssertEqual(body["output_config"]?["format"]?["schema"],r.schema)
        XCTAssertEqual(body["messages"]?[2]?["content"]?[0]?["source"]?["media_type"],"application/pdf")
        XCTAssertFalse(body.string.contains("opaque"))
        r.choice = .auto
        r.effort = .medium
        let adaptive = try AIJSON(data:XCTUnwrap(AIAnthropicAdapter().preview(r,line).httpBody))
        XCTAssertEqual(adaptive["thinking"]?["type"],"adaptive")
        line.provider.place["thinking"] = "extended"
        let extended = try AIJSON(data:XCTUnwrap(AIAnthropicAdapter().preview(r,line).httpBody))
        XCTAssertEqual(extended["thinking"]?["budget_tokens"],2048)
        let gemini = try AIJSON(data:XCTUnwrap(AIGeminiAdapter().preview(r,AINativeFixtures.line(.gemini,server)).httpBody))
        XCTAssertEqual(gemini["generationConfig"]?["thinkingConfig"]?["thinkingLevel"],"MEDIUM")
        XCTAssertEqual(gemini["generationConfig"]?["responseJsonSchema"],r.schema)
        XCTAssertEqual(gemini["tools"]?[1]?["googleSearch"],[:])
        XCTAssertFalse(gemini.string.contains("opaque"))
    }
}
