import Foundation
import Network
import XCTest
@testable import Veloxity

private final class AILoopback:@unchecked Sendable {
    private let listener:NWListener
    private let queue = DispatchQueue(label:"ai.tests.loopback")
    private let connections = AICapture<[NWConnection]>([])
    let served = AICapture(false)
    let closed:XCTestExpectation?
    init(waitForClose:XCTestExpectation? = nil) throws {
        closed = waitForClose
        let tcp = NWParameters.tcp
        tcp.requiredLocalEndpoint = .hostPort(host:.ipv4(.loopback),port:.any)
        listener = try NWListener(using:tcp,on:.any)
    }
    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning:listener.port!.rawValue)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing:error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] c in
                guard let self else { c.cancel(); return }
                connections.change { $0.append(c) }; c.start(queue:queue); read(c,Data())
            }
            listener.start(queue:queue)
        }
    }
    func stop() { listener.cancel(); for c in connections.value { c.cancel() } }
    private func read(_ c:NWConnection,_ data:Data) {
        c.receive(minimumIncompleteLength:1,maximumLength:4096) { [weak self] chunk,_,end,error in
            guard let self, let chunk, error == nil, data.count < 65536 else { c.cancel(); return }
            let next = data + chunk
            let divider = Data("\r\n\r\n".utf8)
            guard let range = next.range(of:divider) else { if !end { read(c,next) }; return }
            let headers = String(decoding:next[..<range.lowerBound],as:UTF8.self).lowercased()
            let length = headers.components(separatedBy:"\r\n").first { $0.hasPrefix("content-length:") }
            let size = length.flatMap { Int($0.dropFirst(15).trimmingCharacters(in:.whitespaces)) } ?? -1
            guard next.count - range.upperBound >= size else { if !end { read(c,next) }; return }
            XCTAssertTrue(headers.hasPrefix("post /v1/chat/completions http/1.1"))
            XCTAssertTrue(headers.contains("content-type: application/json"))
            XCTAssertTrue(headers.contains("authorization: bearer fixture"))
            let body = try? AIJSON(data:next[range.upperBound...])
            XCTAssertEqual(body?["model"],"local")
            XCTAssertEqual(body?["stream"],true)
            XCTAssertEqual(body?["messages"]?[0]?["role"],"user")
            let content = body?["messages"]?[0]?["content"]?.text ?? ""
            XCTAssertTrue(content.hasPrefix("Hello ") && content.hasSuffix(".example"))
            XCTAssertFalse(content.contains("someone@example.com"))
            let fake = content.dropFirst(6)
            served.change { $0 = true }
            let final:AIJSON = ["object":"chat.completion.chunk","id":"chatcmpl-test","model":"local","created":1,
                                "choices":[["index":0,"delta":[:],"finish_reason":"stop"]]]
            let lines = ["你好 " + fake.prefix(4),String(fake.dropFirst(4))].map { part -> String in
                let chunk:AIJSON = ["object":"chat.completion.chunk","id":"chatcmpl-test","model":"local","created":1,
                                    "choices":[["index":0,"delta":["content":.text(part)],"finish_reason":.null]]]
                return "data: \(chunk.string)\n\n"
            }.joined() + "data: \(final.string)\n\ndata: [DONE]\n\n"
            let bytes = Data(lines.utf8), split = bytes.range(of:Data("你".utf8))!.lowerBound + 1
            let header = Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\n\r\n".utf8)
            if let closed {
                let first = bytes.range(of:Data([10,10]))!.upperBound
                c.send(content:header + bytes.prefix(first),completion:.contentProcessed { _ in
                    c.receive(minimumIncompleteLength:1,maximumLength:16) { _,_,done,error in
                        if done || error != nil { closed.fulfill() }
                        c.cancel()
                    }
                })
            } else {
                send(c,[header + bytes.prefix(3),bytes[3..<split],bytes.suffix(from:split)])
            }
        }
    }
    private func send(_ c:NWConnection,_ parts:[Data]) {
        guard let first = parts.first else { c.cancel(); return }
        c.send(content:first,completion:.contentProcessed { [weak self] _ in
            self?.send(c,Array(parts.dropFirst()))
        })
    }
}

private final class AIHTTPTestTransport:NSObject,AITransport,URLSessionTaskDelegate {
    private final class Reader:@unchecked Sendable {
        var iterator:URLSession.AsyncBytes.AsyncIterator
        init(_ bytes:URLSession.AsyncBytes) { iterator = bytes.makeAsyncIterator() }
        func next() async throws -> Data? { try await iterator.next().map { Data([$0]) } }
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping @Sendable (URLRequest?)->Void) { completionHandler(nil) }
    func open(_ request:URLRequest,_ provider:AIProvider) async throws -> (AsyncThrowingStream<Data,Error>,HTTPURLResponse) {
        guard request.url?.host() == "127.0.0.1" else { throw AIFault(.notAllowed,"Loopback only.") }
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]; config.timeoutIntervalForRequest = 5
        let session = URLSession(configuration:config,delegate:self,delegateQueue:nil)
        defer { session.finishTasksAndInvalidate() }
        let (bytes,response) = try await session.bytes(for:request), reader = Reader(bytes)
        return (AsyncThrowingStream(unfolding:{
            try await withTaskCancellationHandler { try await reader.next() } onCancel: { bytes.task.cancel() }
        }),response as! HTTPURLResponse)
    }
    func send(_ request:URLRequest,_ provider:AIProvider) async throws -> (Data,HTTPURLResponse) { throw AIEngine.invalid }
    func socket(_ request:URLRequest,_ provider:AIProvider) async throws -> any AISocket { throw AIEngine.invalid }
}
private struct AISSEFixture:AIAdapter {
    func models(_ line:AILine) async throws -> [AIModel] { line.provider.models }
    func preview(_ r:AIRequest,_ line:AILine) throws -> URLRequest {
        var req = URLRequest(url:URL(string:line.provider.base + "/v1/chat/completions")!)
        req.httpMethod = "POST"; req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        let body:AIJSON = ["stream":true,"model":.text(r.model),"messages":[["role":"user","content":.text(r.messages[0].text)]]]
        req.httpBody = body.data; return req
    }
    func stream(_ r:AIRequest,_ line:AILine) -> AsyncThrowingStream<AIEvent,Error> {
        AIEventPipe.stream { emit in
            var req = try preview(r,line)
            req.setValue("Bearer " + line.secret.key,forHTTPHeaderField:"Authorization")
            let (bytes,_) = try await line.transport.open(req,line.provider)
            var event = Data(), total = 0
            for try await chunk in bytes {
                event += chunk; total += chunk.count
                guard event.count <= 8 << 20, total <= 64 << 20 else { throw AIEngine.invalid }
                if event.suffix(2) == Data([10,10]) {
                    let value = String(decoding:event.dropFirst(6).dropLast(2),as:UTF8.self)
                    event.removeAll(keepingCapacity:true)
                    if value == "[DONE]" { try await emit(.stop(.done)); return }
                    let choice = AIJSON(value)?["choices"]?[0]
                    if choice?["finish_reason"]?.text == "stop" { continue }
                    guard let delta = choice?["delta"]?["content"]?.text else { throw AIEngine.invalid }
                    try await emit(.text(delta))
                }
            }
        }
    }
}

final class AILoopbackTests:AIEngineCase {
    func testLocalSSE() async throws {
        let server = try AILoopback(); defer { server.stop() }
        let port = try await server.start()
        engine = try AIEngine(folder:folder,vault:vault,transport:AIHTTPTestTransport())
        AIAdapters.all[.openAIChat] = AISSEFixture()
        var p = provider("local"); p.base = "http://127.0.0.1:\(port)"; p.network.plain = true
        p.dialect = .openAIChat; p.auth = .bearer
        try await engine.registry.put(p)
        try vault.replace(p.id,with:[AISecret(key:"fixture")])
        let a = try await answer(ask([.model(p.models[0].id)],"Hello someone@example.com"))
        XCTAssertEqual(a.text,"你好 someone@example.com"); XCTAssertEqual(a.stop,.done)
        XCTAssertTrue(server.served.value)
    }
    func testCancelClosesSocket() async throws {
        let closed = expectation(description:"socket closed"), received = expectation(description:"first delta")
        let server = try AILoopback(waitForClose:closed); defer { server.stop() }
        let port = try await server.start()
        engine = try AIEngine(folder:folder,vault:vault,transport:AIHTTPTestTransport())
        AIAdapters.all[.openAIChat] = AISSEFixture()
        var p = provider("local"); p.base = "http://127.0.0.1:\(port)"; p.network.plain = true
        p.dialect = .openAIChat; p.auth = .bearer
        try await engine.registry.put(p)
        try vault.replace(p.id,with:[AISecret(key:"fixture")])
        let stream = engine.stream(ask([.model(p.models[0].id)],"Hello someone@example.com"))
        let reading = Task {
            for try await event in stream {
                if case .text = event { received.fulfill() }
            }
        }
        await fulfillment(of:[received],timeout:2)
        reading.cancel()
        await fulfillment(of:[closed],timeout:1)
        _ = await reading.result
    }
    func testOfflineAlsoBlocksTokenRefresh() async throws {
        var p = provider("local","localhost"); p.auth = .google
        try await engine.registry.put(p)
        var config = AIRouting(); config.offline = true
        try await engine.registry.configure(config)
        let t = AIBoundTransport(base:AIClosedTransport(),provider:p,snapshot:engine.registry.snapshot)
        do {
            _ = try await t.send(URLRequest(url:URL(string:"https://oauth2.googleapis.com/token")!),p)
            XCTFail()
        } catch {
            XCTAssertEqual((error as? AIFault)?.note,"Offline mode.")
        }
    }
    func testOriginGuard() async {
        let p = provider()
        let t = AIBoundTransport(base:AIClosedTransport(),provider:p)
        await failure(.notAllowed) { _ = try await t.send(URLRequest(url:URL(string:"https://other.invalid")!),p) }
    }
}
