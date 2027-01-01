import XCTest
@testable import Veloxity

// The loopback fixture opens sockets. Capture at the same AITransport boundary without any network.
private final class ShieldWire:AITransport {
    let requests = AICapture<[URLRequest]>([])
    let handler:@Sendable (URLRequest,Int) throws -> Data
    init(_ handler:@escaping @Sendable (URLRequest,Int) throws -> Data) { self.handler = handler }
    private func reply(_ r:URLRequest,_ type:String) throws -> (Data,HTTPURLResponse) {
        var index = 0
        requests.change { index = $0.count; $0.append(r) }
        let data = try handler(r,index)
        guard let url = r.url, let http = HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":type])
        else { throw AIFault(.unreadable,"Fixture error.") }
        return (data,http)
    }
    func send(_ r:URLRequest,_ p:AIProvider) async throws -> (Data,HTTPURLResponse) { try reply(r,"application/json") }
    func open(_ r:URLRequest,_ p:AIProvider) async throws -> (AsyncThrowingStream<Data,Error>,HTTPURLResponse) {
        let (data,http) = try reply(r,"text/event-stream")
        return (.init { c in c.yield(data); c.finish() },http)
    }
    func socket(_ r:URLRequest,_ p:AIProvider) async throws -> any AISocket { throw AIFault(.offline,"No sockets.") }
}
final class ShieldWireTests:AIEngineCase {
    private static let mail = "mist+76@dune.example"
    private static let reply = AIJSON.object(["choices":[["index":0,"message":["role":"assistant","content":"done"],"finish_reason":"stop"]]]).data
    private func setup(_ wire:ShieldWire) throws {
        AIWire.register(); AINative.register(); AIAdapters.all[.custom] = AICustomAdapter()
        engine = try AIEngine(folder:folder,vault:vault,transport:wire)
    }
    private func install(_ dialect:AIDialect,_ name:String = "sample",retries:Int = 0) async throws -> AIPlace {
        var p = provider(name); p.dialect = dialect; p.network.retries = retries
        p.grants.answers[.photos] = .allow; p.grants.answers[.toolResults] = .allow
        if dialect == .custom {
            var profile = AICustom()
            profile.chat.flow = .whole; profile.chat.path = "/fixture"
            profile.chat.body = ["messages":"{{messages}}","system":"{{system}}","tools":"{{tools}}"]
            profile.reading.text = "$.text"; p.custom = profile
        }
        try await engine.registry.put(p)
        return .model(p.models[0].id)
    }
    private func assertProtected(_ r:URLRequest,_ secrets:[String],file:StaticString = #filePath,line:UInt = #line) throws {
        let body = try XCTUnwrap(r.httpBody,file:file,line:line)
        XCTAssertNil(r.httpBodyStream,file:file,line:line)
        let bytes = Data(((r.url?.absoluteString ?? "")+"\n"+(r.allHTTPHeaderFields ?? [:]).map { $0+":"+$1 }.joined(separator:"\n")+"\n").utf8)+body
        let text = String(decoding:bytes,as:UTF8.self).lowercased()
        for secret in secrets {
            let encoded = secret.addingPercentEncoding(withAllowedCharacters:.alphanumerics) ?? secret
            let variants = [secret,encoded,Data(secret.utf8).base64EncodedString(),
                            secret.utf16.map { String(format:"\\u%04X",$0) }.joined()]
            for v in variants { XCTAssertFalse(text.contains(v.lowercased()),"Leaked \(v)",file:file,line:line) }
            XCTAssertFalse(text.removingPercentEncoding?.contains(secret.lowercased()) == true,file:file,line:line)
        }
    }
    func testSerializedDialects() async throws {
        let wire = ShieldWire { _,_ in throw AIFault(.rejected,"Captured.",status:403) }
        try setup(wire)
        let secrets = ["msg","system","memory","call","result","extra","image","stop","schema"].map { $0+"+72@fog.example" }
        for d in [AIDialect.openAIChat,.openAIResponses,.anthropic,.gemini,.ollama,.custom] {
            let place = try await install(d)
            var a = ask([place],secrets[0])
            a.unsafe = { $0.reason == .picture }
            var r = a.labelled.request
            r.system = "Rules \(secrets[1])\nMemory \(secrets[2])"
            r.messages += [.init(.assistant,[.call(.init(id:"read1",name:"lookup",arguments:["q":.text(secrets[3])]))]),
                           .init(.tool,[.result(.init(id:"read1",name:"lookup",text:secrets[4]))]),
                           .init(.user,[.text("Review"),.media(AIMedia(.image,"image/png",Data([1,2,3]),name:secrets[6]))])]
            r.extra = ["metadata":["label":.text(secrets[5])]]
            r.tools = [.init(name:"lookup",about:"Read",schema:["type":"object","properties":["q":["type":"string","description":.text(secrets[8])]]])]
            r.stops = [secrets[7]]; r.streams = false
            a.labelled.request = r
            a.preview = { preview in
                let texts = ShieldSession.texts(preview.request).joined()
                XCTAssertTrue(secrets.allSatisfy { !texts.contains($0) })
                return true
            }
            let before = wire.requests.value.count
            await failure(.rejected) { _ = try await self.answer(a) }
            let requests = wire.requests.value.dropFirst(before)
            XCTAssertEqual(requests.count,1,d.rawValue)
            for req in requests {
                try assertProtected(req,secrets)
                let body = String(decoding:req.httpBody ?? Data(),as:UTF8.self)
                XCTAssertTrue(body.contains("Review") && body.contains("lookup") && body.contains(".example"),d.rawValue)
            }
        }
    }
    func testRetryFallbackAndEnsemble() async throws {
        let wire = ShieldWire { req,i in
            if i == 0 { throw AIFault(.busy,"Busy.",status:429) }
            if i == 1 || i == 2 { throw AIFault(.down,"Down.",status:503) }
            if i >= 4 {
                let body = try AIJSON(data:req.httpBody ?? Data())
                let content = body["messages"]?[0]?["content"]
                let covered = try XCTUnwrap(content?.text ?? content?[0]?["text"]?.text)
                if i >= 6 {
                    XCTAssertTrue(body.string.contains("candidate"))
                    XCTAssertGreaterThanOrEqual(body.string.components(separatedBy:covered).count,3)
                }
                let value:AIJSON = ["choices":[["index":0,"message":["role":"assistant","content":.text(covered)],"finish_reason":"stop"]]]
                return value.data
            }
            return Self.reply
        }
        try setup(wire)
        let p = try await install(.openAIChat,"alpha",retries:2), q = try await install(.openAIChat,"beta")
        var a = ask([p,q],Self.mail); a.labelled.request.streams = false
        let response = try await answer(a)
        XCTAssertEqual(response.text,"done")
        let first = wire.requests.value
        XCTAssertEqual(first.count,4)
        let messages = try first.map { try AIJSON(data:$0.httpBody ?? Data())["messages"]?.string }
        XCTAssertEqual(Set(messages.prefix(3)).count,1); XCTAssertNotEqual(messages.first,messages.last)
        _ = try await AIEnsemble(engine).run(.mixture(layers:2),a,members:[p,q])
        XCTAssertEqual(wire.requests.value.count,8)
        for req in wire.requests.value { try assertProtected(req,[Self.mail]) }
    }
    func testSummary() async throws {
        let wire = ShieldWire { _,_ in Self.reply }
        try setup(wire)
        var p = provider(); p.dialect = .openAIChat; p.models[0].context = 180
        try await engine.registry.put(p)
        var a = ask([.model(p.models[0].id)],"last")
        a.labelled.request.streams = false; a.labelled.request.limit = 32
        a.labelled.request.messages.insert(.init(.user,String(repeating:"older text ",count:500)),at:0)
        a.summarize = { _ in "Memory "+Self.mail }
        let result = try await answer(a)
        XCTAssertEqual(result.text,"done")
        let req = try XCTUnwrap(wire.requests.value.first)
        try assertProtected(req,[Self.mail])
        XCTAssertTrue(String(decoding:req.httpBody ?? Data(),as:UTF8.self).contains("Memory"))
    }
    func testResume() async throws {
        let wire = ShieldWire { req,i in
            let fake = try AIJSON(data:req.httpBody ?? Data())["messages"]?[0]?["content"]?.text ?? ""
            XCTAssertTrue(fake.hasSuffix(".example"))
            let delta:AIJSON = ["choices":[["index":0,"delta":["content":.text(i == 0 ? fake+" here " : "again")]]]]
            let suffix = i == 0 ? "" : "data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
            return Data(("data: "+delta.string+"\n\n"+suffix).utf8)
        }
        try setup(wire)
        let p = try await install(.openAIChat)
        var a = ask([p],Self.mail); a.resume = true
        let response = try await answer(a)
        XCTAssertEqual(response.text,Self.mail+" here again")
        XCTAssertEqual(wire.requests.value.count,2)
        for req in wire.requests.value { try assertProtected(req,[Self.mail]) }
        let last = try AIJSON(data:XCTUnwrap(wire.requests.value.last?.httpBody))
        let messages = try XCTUnwrap(last["messages"]?.list)
        XCTAssertEqual(messages[1]["content"]?.text,(messages[0]["content"]?.text ?? "")+" here ")
    }
}
