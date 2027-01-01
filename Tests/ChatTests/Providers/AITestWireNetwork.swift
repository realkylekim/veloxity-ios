import Foundation
import XCTest
@testable import Veloxity

final class AITestWireNetwork:XCTestCase {
    func testFaults() throws {
        let url = URL(string:"https://example.com")!
        let http = HTTPURLResponse(url:url,statusCode:429,httpVersion:nil,headerFields:["Retry-After":"Thu, 01 Jan 1970 00:00:11 GMT"])!
        XCTAssertEqual(AIWireFault.delay(http,now:Date(timeIntervalSince1970:3)),8)
        for (code,kind) in ["invalid_api_key":AIFault.Kind.credentials,"context_length_exceeded":.tooLong,"insufficient_quota":.overBudget,
                            "content_filter":.filtered,"model_not_found":.missing] {
            let f = AIWireFault.service(["error":["code":.text(code),"message":"fixture"]],response:http)
            XCTAssertEqual(f.kind,kind); XCTAssertFalse(f.note.contains("fixture"))
        }
    }
    func testRetryAfterAndBrokenStream() async throws {
        let server = try await AITestWireServer { r,i in
            XCTAssertEqual(r.path,"/v1/chat/completions")
            XCTAssertEqual(r.json["model"],"demo")
            XCTAssertEqual(r["authorization"],"Bearer fixture")
            if i == 1 { return .json(["error":["code":"rate_limit_exceeded"]],429,["Retry-After":"1"]) }
            return .sse([["choices":[["delta":["content":"hey"]]]]],done:false)
        }
        defer { server.stop() }
        var line = server.line()
        line.provider.network.retries = 2
        let start = ContinuousClock.now
        var text = ""
        do {
            for try await e in AIOpenAIChatAdapter().stream(AIRequest(model:"demo"),line) { if case .text(let s) = e { text += s } }
            XCTFail()
        } catch let e as AIFault { XCTAssertEqual(e.kind,.interrupted) }
        XCTAssertEqual(text,"hey"); XCTAssertGreaterThanOrEqual(start.duration(to:.now),.seconds(1))
        XCTAssertEqual(server.count,2)
    }
    func testRedirectAndRefusal() async throws {
        let target = try await AITestWireServer { _,_ in XCTFail(); return .json([:]) }
        defer { target.stop() }
        let server = try await AITestWireServer { r,_ in
            XCTAssertEqual(r["authorization"],"Bearer fixture")
            return .json([:],307,["Location":target.base.replacingOccurrences(of:"127.0.0.1",with:"localhost")])
        }
        defer { server.stop() }
        let line = server.line()
        let request = try AIOpenAIFlavor(line.provider).request("models",line)
        do { _ = try await line.transport.send(request,line.provider); XCTFail() }
        catch let e as AIFault { XCTAssertEqual(e.kind,.notAllowed) }
        let blocked = AINetTransport { _ in throw URLError(.notConnectedToInternet) }
        do { _ = try await blocked.send(request,line.provider); XCTFail() }
        catch let e as AIFault { XCTAssertEqual(e.kind,.notAllowed) }
        XCTAssertEqual(target.count,0); XCTAssertEqual(server.count,1)
    }
    func testPace() async throws {
        let server = try await AITestWireServer { _,_ in .json([:]) }
        defer { server.stop() }
        var settings = AINetwork()
        settings.pace = 120
        let gate = AINetGate(settings)
        for _ in 0..<120 { try await gate.acquire(); await gate.release() }
        let start = ContinuousClock.now
        try await gate.acquire()
        XCTAssertGreaterThan(start.duration(to:.now),.milliseconds(350))
        await gate.release()
    }
    func testCancellationAndQueue() async throws {
        let server = try await AITestWireServer { r,i in
            XCTAssertEqual(r["authorization"],"Bearer fixture")
            if i == 1 { return .sse([["choices":[["delta":["content":"one"]]]]],done:false,hold:true) }
            return .sse([["choices":[["delta":["content":"two"]]]]])
        }
        defer { server.stop() }
        var setup = server.line()
        setup.provider.network.parallel = 1
        let line = setup
        let run:@Sendable () async throws -> Void = {
            for try await _ in AIOpenAIChatAdapter().stream(AIRequest(model:"m"),line) {}
        }
        let first = Task { try await run() }
        try await AITestWire.wait { server.bytesSent > 20 }
        let second = Task { try await run() }
        try await Task.sleep(for:.milliseconds(50))
        second.cancel()
        _ = await second.result
        XCTAssertEqual(server.count,1)
        first.cancel()
        _ = await first.result
        try await AITestWire.wait { server.closed > 0 }
        try await run()
        XCTAssertEqual(server.count,2)
    }
    func testBackpressure() async throws {
        let length = 24 << 20
        let server = try await AITestWireServer { _,_ in
            .init(mime:"application/octet-stream",data:Data(repeating:42,count:length),hold:true)
        }
        defer { server.stop() }
        let line = server.line()
        func pause() async throws {
            let (stream,_) = try await line.transport.open(URLRequest(url:URL(string:server.base)!),line.provider)
            var it = stream.makeAsyncIterator()
            let piece = try await it.next()
            XCTAssertNotNil(piece)
            try await Task.sleep(for:.milliseconds(300))
            XCTAssertLessThan(server.bytesSent,length)
            XCTAssertEqual(server.closed,0)
            _ = try await it.next()
        }
        try await pause()
        try await AITestWire.wait { server.closed > 0 }
    }
    func testSocketRedirect() async throws {
        let target = try await AITestWireServer { _,_ in XCTFail(); return .json([:]) }
        defer { target.stop() }
        let server = try await AITestWireServer { _,_ in
            .json([:],307,["Location":target.base.replacingOccurrences(of:"127.0.0.1",with:"localhost")+"/ws"])
        }
        defer { server.stop() }
        do { let client = try await AIRealtime.connect(model:"demo",server.line()); await client.close(); XCTFail() }
        catch let e as AIFault { XCTAssertEqual(e.kind,.notAllowed) }
        XCTAssertEqual(target.count,0)
    }
    func testIdleTimeout() async throws {
        let server = try await AITestWireServer { _,_ in .sse([],done:false,hold:true) }
        defer { server.stop() }
        var line = server.line()
        line.provider.network.timeout = 0.25
        do {
            let request = try AIOpenAIFlavor(line.provider).request("test",line)
            _ = try await line.transport.send(request,line.provider)
            XCTFail()
        } catch let e as AIFault { XCTAssertEqual(e.kind,.timeout) }
        try await AITestWire.wait { server.closed == 1 }
    }
    func testStreamFailureRetry() async throws {
        let server = try await AITestWireServer { _,i in
            if i == 1 { return .sse([["error":["code":"rate_limit_exceeded"]]],done:false) }
            if i == 2 { return .json([:],429,["retry-after-ms":"50"]) }
            return .sse([["choices":[["delta":["content":"ok"]]]]])
        }
        defer { server.stop() }
        var line = server.line()
        line.provider.network.retries = 2
        let a = try await AITestWire.answer(AIOpenAIChatAdapter().stream(AIRequest(model:"m"),line))
        XCTAssertEqual(a.text,"ok"); XCTAssertEqual(server.count,3)
    }
    func testTokenIsolationAndPreview() throws {
        var p = AIProvider()
        p.base = "https://api.example.org/v1"
        var token = URLRequest(url:URL(string:"https://login.example.org/token")!)
        token.httpMethod = "POST"
        XCTAssertThrowsError(try AINetPolicy.destination(token,p))
        p.auth = .oauth(.init(authorize:"",token:token.url!.absoluteString,client:"",redirect:"",audience:nil))
        XCTAssertEqual(try AINetPolicy.destination(token,p).base,"https://login.example.org")
        token.url = URL(string:"https://login.example.org/other")
        XCTAssertThrowsError(try AINetPolicy.destination(token,p))
        p.auth = .google
        XCTAssertThrowsError(try AINetPolicy.destination(token,p))
        token.url = URL(string:"https://oauth2.googleapis.com/token")
        XCTAssertNoThrow(try AINetPolicy.destination(token,p))
        p.auth = .aws; p.place["region"] = "us-east-2"
        token.url = URL(string:"https://sts.us-east-2.amazonaws.com/")
        XCTAssertNoThrow(try AINetPolicy.destination(token,p))
        for auth:AIAuth in [.query(name:"key"),.basic,.bearer,.header(name:"custom",prefix:"key ")] {
            p.auth = auth
            let secret = AISecret(key:"fixture",user:"fixture",headers:["X-Foo":"fixture"])
            let line = AILine(provider:p,secret:secret,transport:AINetTransport())
            let preview = try AIOpenAIChatAdapter().preview(AIRequest(model:"m"),line)
            XCTAssertFalse(preview.url!.absoluteString.contains("fixture"))
            XCTAssertFalse((preview.allHTTPHeaderFields ?? [:]).values.joined().contains("fixture"))
        }
    }
    func testFairQueueAndHook() async throws {
        actor Hook {
            var count = 0
            func invoked() { count += 1 }
        }
        let hook = Hook()
        let net = AINetTransport { _ in await hook.invoked(); return [] }
        let server = try await AITestWireServer { r,i in
            XCTAssertEqual(r.path,"/v1/\(i)")
            return i == 1 ? .sse([],done:false,hold:true) : .json([:])
        }
        defer { server.stop() }
        var setup = server.line("openai",net)
        setup.provider.network.parallel = 1
        let line = setup
        let run:@Sendable (Int) async throws -> Void = { n in
            let r = try AIOpenAIFlavor(line.provider).request(String(n),line)
            _ = try await net.send(r,line.provider)
        }
        let first = Task { try await run(1) }
        try await AITestWire.wait { server.count == 1 }
        let second = Task { try await run(2) }
        try await Task.sleep(for:.milliseconds(40))
        let third = Task { try await run(3) }
        try await Task.sleep(for:.milliseconds(40))
        XCTAssertEqual(server.count,1)
        first.cancel(); _ = await first.result
        try await second.value; try await third.value
        let count = await hook.count
        XCTAssertEqual(count,3)
    }
}
