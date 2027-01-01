import Foundation
import XCTest
@testable import Veloxity

final class AIBuilderWireTests:XCTestCase {
    let transport = AIBuilderTestTransport()
    func line(_ host:String,_ flow:AICustom.Flow) -> AILine {
        var p = AIProvider(), c = AICustom()
        p.base = host; p.dialect = .custom; p.network.plain = true; p.network.timeout = 4
        c.chat = .init(path:"/ask",body:["q":"{{prompt}}","n":"{{limit}}","t":"{{temperature}}","s":"{{stream}}","m":"{{messages}}"],flow:flow)
        c.reading = .init(text:"$.delta",whole:"$.answer",thinking:"$.thought",callID:"$.id",callName:"$.name",callArguments:"$.args",
                          input:"$.in",output:"$.out",cached:"$.cached",stop:"$.stop",fault:"$.error",stops:["end":"done","call":"tools"])
        c.list = .init(path:"/models",method:"GET",flow:.whole)
        c.listNames = "$.items[*].name"; c.listTitles = "$.items[*].title"; c.listContext = "$.items[*].context"
        c.embeddings = .init(path:"/embed",body:["texts":"{{texts}}","model":"{{model}}"],flow:.whole)
        c.embeddingsVectors = "$.vectors[*]"
        p.custom = c
        return AILine(provider:p,secret:AISecret(key:"fixture"),transport:transport)
    }
    func testFlows() async throws {
        for flow in AICustom.Flow.allCases {
            let server = try AIBuilderLoopback { r in
                XCTAssertEqual(r.path,"/ask")
                XCTAssertEqual(r.method,flow == .socket ? "GET" : "POST")
                XCTAssertEqual(r.headers["authorization"],"Bearer fixture")
                XCTAssertEqual(r.body,["q":"hey","n":7,"m":[["role":"user","content":"hey"]],"s":.bool(flow != .whole)])
                switch flow {
                case .whole: return .init(#"{"answer":"🌱","stop":"end","in":1,"out":3}"#)
                case .lines: return .init("{\"delta\":\"🌱\",\"in\":1}\r\n{\"stop\":\"end\",\"out\":3}",type:"application/x-ndjson")
                case .socket: return .init("{\"delta\":\"🌱\",\"in\":1}\n{\"stop\":\"end\",\"out\":3}")
                case .sse: return .init(": hello\r\ndata: {\"delta\":\"🌱\",\r\ndata: \"in\":1}\r\n\r\ndata:{\"out\":3,\"stop\":\"end\"}\n\ndata: [DONE]\n\n",type:"text/event-stream")
                }
            }
            defer { server.stop() }
            let adapter = AICustomAdapter(), l = line(server.url,flow)
            var request = AIRequest(model:"x",messages:[.init(.user,"hey")]); request.limit = 7
            let preview = try adapter.preview(request,l)
            XCTAssertFalse(preview.value(forHTTPHeaderField:"Authorization")?.contains("fixture") ?? true)
            var answer = AIAnswer()
            let stream = adapter.stream(request,l)
            XCTAssertEqual(server.hits,0)
            for try await e in stream { XCTAssertNil(answer.stop); answer.add(e) }
            XCTAssertEqual(answer.text,"🌱"); XCTAssertEqual(answer.stop,.done)
            XCTAssertEqual(answer.usage.input,1); XCTAssertEqual(answer.usage.output,3)
        }
    }
    /// The app signs with this. A socket belongs to its service, but never to another host, port or a less protected one.
    func testTheSignerKnowsItsOwnSocket() async throws {
        for (base,good) in [("http://127.0.0.1:9","ws://127.0.0.1:9/ask"),("https://a.invalid","wss://a.invalid/ask")] {
            let signed = try await AISigner.sign(URLRequest(url:URL(string:good)!),line(base,.socket))
            XCTAssertEqual(signed.value(forHTTPHeaderField:"Authorization"),"Bearer fixture")
        }
        for bad in ["ws://a.invalid/ask","http://a.invalid/ask","wss://b.invalid/ask","wss://a.invalid:444/ask"] {
            do { _ = try await AISigner.sign(URLRequest(url:URL(string:bad)!),line("https://a.invalid",.socket)); XCTFail(bad) } catch {}
        }
    }
    func testToolsListAndEmbedding() async throws {
        let server = try AIBuilderLoopback { r in
            XCTAssertEqual(r.headers["authorization"],"Bearer fixture")
            switch r.path {
            case "/ask":
                XCTAssertEqual(r.body?["q"],"run")
                return .init("""
                {"thought":"hi","name":"tool","id":"one","args":"{\\"n\\":"}
                {"args":"7}","in":5,"cached":3,"stop":"call"}
                """,type:"application/x-ndjson")
            case "/models":
                XCTAssertEqual(r.method,"GET"); XCTAssertNil(r.body)
                return .init(#"{"items":[{"name":"m","title":"🍃","context":123}]}"#)
            case "/embed":
                XCTAssertEqual(r.body,["texts":["a","b"],"model":"m"])
                return .init(#"{"vectors":[[0,1],[1,0]],"in":2}"#)
            default: XCTFail(); return .init("",404)
            }
        }
        defer { server.stop() }
        let l = line(server.url,.lines), adapter = AICustomAdapter()
        var answer = AIAnswer()
        for try await e in adapter.stream(.init(model:"m",messages:[.init(.user,"run")]),l) { answer.add(e) }
        XCTAssertEqual(answer.thinking,"hi"); XCTAssertEqual(answer.stop,.tools)
        XCTAssertEqual(answer.calls,[.init(id:"one",name:"tool",arguments:["n":7])])
        XCTAssertEqual(answer.usage.cached,3)
        let models = try await adapter.models(l)
        XCTAssertEqual(models.first?.context,123); XCTAssertEqual(models.first?.title,"🍃")
        let result = try await adapter.embed(["a","b"],model:"m",l)
        XCTAssertEqual(result.vectors,[[0,1],[1,0]]); XCTAssertEqual(result.usage.input,2)
    }
    func testConfirmationAndRedirect() async throws {
        let thief = try AIBuilderLoopback { _ in XCTFail("Followed redirect"); return .init("{}") }
        defer { thief.stop() }
        let origin = try AIBuilderLoopback { r in
            XCTAssertEqual(r.path,"/v1/models"); XCTAssertEqual(r.headers["x-api-key"],"fixture")
            return .init("",307,headers:["Location":thief.url.replacingOccurrences(of:"127.0.0.1",with:"localhost")+"/thief"])
        }
        defer { origin.stop() }
        let l = line(origin.url,.sse), probe = AIProbe(transport:transport,credential:l.secret,network:l.provider.network)
        let plan = try probe.plan(origin.url+"/v1/messages")
        XCTAssertTrue(plan.credentialRequests.first?.address == origin.url+"/v1/models")
        do { _ = try await probe.run(plan,confirmedHost:"localhost"); XCTFail() }
        catch { XCTAssertEqual((error as? AIFault)?.kind,.notAllowed) }
        XCTAssertEqual(origin.hits,0)
        let report = try await probe.run(plan,confirmedHost:plan.host)
        XCTAssertNil(report.provider); XCTAssertEqual(origin.hits,1); XCTAssertEqual(thief.hits,0)
    }
    func testAuxiliaryStreams() async throws {
        let server = try AIBuilderLoopback { r in
            XCTAssertEqual(r.headers["authorization"],"Bearer fixture")
            if r.path == "/models" {
                XCTAssertEqual(r.method,"GET")
                return .init("data: {\"name\":\"α\"}\n\ndata: {\"name\":\"β\"}\n\ndata: [DONE]\n\n",type:"text/event-stream")
            }
            XCTAssertEqual(r.path,"/embed")
            XCTAssertEqual(r.body?["texts"],["a","b"])
            return .init("{\"v\":[1,0]}\n{\"v\":[0,1],\"in\":5}\n",type:"application/x-ndjson")
        }
        defer { server.stop() }
        var l = line(server.url,.whole)
        l.provider.custom?.list?.flow = .sse; l.provider.custom?.listNames = "$.name"
        l.provider.custom?.embeddings?.flow = .lines; l.provider.custom?.embeddingsVectors = "$.v"
        let models = try await AICustomAdapter().models(l)
        XCTAssertEqual(models.map(\.name),["α","β"])
        let result = try await AICustomAdapter().embed(["a","b"],model:"m",l)
        XCTAssertEqual(result.vectors,[[1,0],[0,1]]); XCTAssertEqual(result.usage.input,5)
    }
    func testCancellation() async throws {
        let server = try AIBuilderLoopback { _ in .init("data: {\"delta\":\"x\"}\n\n",type:"text/event-stream",hang:true) }
        defer { server.stop() }
        let l = line(server.url,.sse)
        let ready = expectation(description:"First event")
        let task = Task {
            for try await _ in AICustomAdapter().stream(.init(model:"m"),l) { ready.fulfill() }
        }
        await fulfillment(of:[ready],timeout:2)
        let start = Date()
        task.cancel()
        do { try await task.value } catch { XCTAssertEqual((error as? AIFault)?.kind,.cancelled) }
        XCTAssertLessThan(Date().timeIntervalSince(start),1)
    }
    func testMalformedAndUnfinishedEvents() async throws {
        let cases:[(String,AIFault.Kind)] = [
            ("data: {\"error\":\"sensitive echo\"}\n\n",.rejected),
            ("data: {\"delta\":\"partial\"}\n\n",.interrupted),
            ("data: {\"delta\":",.interrupted),
            ("data: invalid\n\n",.unreadable)
        ]
        for (body,expected) in cases {
            let server = try AIBuilderLoopback { r in
                XCTAssertEqual(r.path,"/ask"); return .init(body,type:"text/event-stream")
            }
            defer { server.stop() }
            do {
                for try await e in AICustomAdapter().stream(.init(model:"m"),line(server.url,.sse)) {
                    if case .stop = e { XCTFail("False success") }
                }
                XCTFail("Expected a fault")
            } catch let f as AIFault {
                XCTAssertEqual(f.kind,expected); XCTAssertFalse(f.note.contains("sensitive echo"))
            }
        }
    }
    func testLimits() throws {
        var parser = AIBuilderSSE(.lines), data = Data(repeating:65,count:(8 << 20)+1)
        XCTAssertThrowsError(try parser.feed(&data)) { XCTAssertEqual(($0 as? AIFault)?.kind,.tooLong) }
    }
    func testAuthDestinations() async throws {
        var l = line("https://example.test/api",.whole)
        l.secret.key = "a+b&c"; l.secret.user = "user"
        let r = try AIBuilderHTTP.request(l.provider,"/ask")
        l.provider.auth = .query(name:"key")
        let signed = try await AICustomAuth.signed(r,l)
        XCTAssertEqual(signed.url?.query,"key=a%2Bb%26c")
        l.provider.auth = .basic
        let basic = try await AICustomAuth.signed(r,l)
        XCTAssertEqual(basic.value(forHTTPHeaderField:"Authorization"),"Basic "+Data("user:a+b&c".utf8).base64EncodedString())
        for target in ["https://example.test:444/ask","https://other.test/ask","http://example.test/ask"] {
            do { _ = try await AICustomAuth.signed(.init(url:URL(string:target)!),l); XCTFail() }
            catch { XCTAssertEqual((error as? AIFault)?.kind,.notAllowed) }
        }
        XCTAssertThrowsError(try AIBuilderHTTP.request(l.provider,"//other.test"))
        let probe = AIProbe(transport:transport,credential:l.secret)
        let plan = try probe.plan("api.openai.com:444")
        XCTAssertEqual(plan.credentialRequests.map(\.address),["https://api.openai.com:444/v1/models"])
    }
}
