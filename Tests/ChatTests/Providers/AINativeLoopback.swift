import Foundation
import Network
import XCTest
@testable import Veloxity

struct AINativeReceived {
    let method:String, path:String, headers:[String:String], body:Data
    var json:AIJSON { (try? AIJSON(data:body)) ?? .null }
    var form:[String:String] {
        var c = URLComponents()
        c.percentEncodedQuery = String(decoding:body,as:UTF8.self)
        return Dictionary((c.queryItems ?? []).map { ($0.name,$0.value ?? "") }) { $1 }
    }
}

struct AINativeReply {
    let bytes:Data, mime:String, status:Int, extra:String, hold:Bool
    init(_ bytes:Data,_ mime:String = "application/json",status:Int = 200,extra:String = "",hold:Bool = false) {
        self.bytes = bytes; self.mime = mime; self.status = status; self.extra = extra; self.hold = hold
    }
    static func json(_ value:AIJSON) -> Self { Self(value.data) }
    static func sse(_ text:String) -> Self { Self(Data(text.utf8),"text/event-stream") }
    static func lines(_ text:String) -> Self { Self(Data(text.utf8),"application/x-ndjson") }
}

final class AINativeLoopback:@unchecked Sendable {
    typealias Handler = @Sendable (AINativeReceived,String) -> AINativeReply
    let listener:NWListener
    private let queue = DispatchQueue(label:"AI.Native.loopback")
    private var routes:[Handler]
    private var connections = [NWConnection]()
    private var closed = false
    var base:String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }

    init(_ routes:[Handler]) throws {
        self.routes = routes
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        listener = try NWListener(using:params,on:.any)
        let ready = DispatchSemaphore(value:0)
        listener.stateUpdateHandler = { state in
            switch state { case .ready,.failed: ready.signal(); default: break }
        }
        listener.newConnectionHandler = { [weak self] conn in
            guard let self, !self.closed else { conn.cancel(); return }
            self.connections.append(conn)
            conn.start(queue:self.queue)
            self.receive(conn,Data())
        }
        listener.start(queue:queue)
        guard ready.wait(timeout:.now()+5) == .success, listener.port != nil else { listener.cancel(); throw AINative.bad }
    }

    func close() {
        queue.sync {
            closed = true
            listener.cancel()
            connections.forEach { $0.cancel() }
            connections.removeAll()
            XCTAssertEqual(routes.count,0,"Unconsumed loopback routes")
        }
    }

    func line(_ dialect:AIDialect = .anthropic,_ auth:AIAuth = .bearer) -> AILine {
        var provider = AIProvider()
        provider.base = base
        provider.auth = auth
        provider.dialect = dialect
        provider.network.plain = true
        return AILine(provider:provider,secret:AISecret(key:"fixture"),transport:AINativeTestTransport())
    }

    private func receive(_ conn:NWConnection,_ prefix:Data) {
        conn.receive(minimumIncompleteLength:1,maximumLength:65536) { [weak self] data,_,end,error in
            guard let self, !self.closed, let data, error == nil else { conn.cancel(); return }
            let bytes = prefix+data
            guard bytes.count < 16*1024*1024 else { conn.cancel(); return }
            if let split = bytes.range(of:Data("\r\n\r\n".utf8)) {
                let lines = String(decoding:bytes[..<split.lowerBound],as:UTF8.self).components(separatedBy:"\r\n")
                let first = lines[0].split(separator:" ")
                var headers = [String:String]()
                for line in lines.dropFirst() {
                    let pair = line.split(separator:":",maxSplits:1)
                    if pair.count == 2 { headers[pair[0].lowercased()] = pair[1].trimmingCharacters(in:.whitespaces) }
                }
                let body = bytes.dropFirst(split.upperBound)
                if first.count >= 2, body.count >= (Int(headers["content-length"] ?? "") ?? 0) {
                    let req = AINativeReceived(method:String(first[0]),path:String(first[1]),headers:headers,body:Data(body))
                    guard !self.routes.isEmpty else { XCTFail("Unexpected loopback request"); conn.cancel(); return }
                    let reply = self.routes.removeFirst()(req,self.base)
                    self.respond(conn,reply)
                    return
                }
            }
            if !end { self.receive(conn,bytes) } else { conn.cancel() }
        }
    }

    private func respond(_ conn:NWConnection,_ reply:AINativeReply) {
        let bytes = reply.bytes
        let header = "HTTP/1.1 \(reply.status) Response\r\nContent-Type: \(reply.mime)\r\nContent-Length: \(bytes.count+(reply.hold ? 1 : 0))\r\n\(reply.extra)Connection: close\r\n\r\n"
        var cuts = Set([0,min(3,bytes.count),min(11,bytes.count),bytes.count])
        if let i = bytes.firstIndex(where:{ $0 == 0xe9 }) { cuts.insert(i+1) }
        let points = cuts.sorted()
        var chunks = [Data(header.utf8)]
        for (a,b) in zip(points,points.dropFirst()) { chunks.append(Data(bytes[a..<b])) }
        write(conn,chunks[...],reply.hold)
    }

    private func write(_ conn:NWConnection,_ chunks:ArraySlice<Data>,_ hold:Bool) {
        guard let next = chunks.first else {
            if !hold { conn.send(content:nil,contentContext:.finalMessage,isComplete:true,completion:.contentProcessed { _ in conn.cancel() }) }
            return
        }
        conn.send(content:next,completion:.contentProcessed { [weak self] error in
            guard let self, error == nil else { conn.cancel(); return }
            self.queue.asyncAfter(deadline:.now()+0.002) { self.write(conn,chunks.dropFirst(),hold) }
        })
    }
}

private final class AINativeRedirect:NSObject,URLSessionTaskDelegate,@unchecked Sendable {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}

private final class AINativeTestBytes:@unchecked Sendable {
    private var iterator:URLSession.AsyncBytes.AsyncIterator
    private let task:URLSessionTask
    private let pulled:@Sendable () -> Void
    init(_ bytes:URLSession.AsyncBytes,_ pulled:@escaping @Sendable () -> Void) { self.pulled = pulled; iterator = bytes.makeAsyncIterator(); task = bytes.task }
    deinit { task.cancel() }
    func next() async throws -> Data? {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard let byte = try await iterator.next() else { return nil }
            pulled()
            return Data([byte])
        } onCancel: { self.task.cancel() }
    }
}

final class AINativeTestTransport:AITransport {
    let session:URLSession
    let pulled:@Sendable () -> Void
    init(pulled:@escaping @Sendable () -> Void = {}) {
        self.pulled = pulled
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        c.connectionProxyDictionary = [:]
        c.timeoutIntervalForRequest = 5
        session = URLSession(configuration:c,delegate:AINativeRedirect(),delegateQueue:nil)
    }
    deinit { session.invalidateAndCancel() }
    private func check(_ request:URLRequest) throws {
        guard request.url?.host == "127.0.0.1" else { throw AINative.denied }
    }
    private func status(_ response:URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw AINative.bad }
        guard (200..<300).contains(http.statusCode) else { throw AIFault(.rejected,"HTTP failure.",status:http.statusCode) }
        return http
    }
    func send(_ request:URLRequest,_ provider:AIProvider) async throws -> (Data,HTTPURLResponse) {
        try check(request)
        let (data,response) = try await session.data(for:request)
        return (data,try status(response))
    }
    func open(_ request:URLRequest,_ provider:AIProvider) async throws -> (AsyncThrowingStream<Data,any Error>,HTTPURLResponse) {
        try check(request)
        let (bytes,response) = try await session.bytes(for:request)
        let source = AINativeTestBytes(bytes,pulled)
        return (AsyncThrowingStream(unfolding:{ try await source.next() }),try status(response))
    }
    func socket(_ request:URLRequest,_ provider:AIProvider) async throws -> any AISocket { throw AINative.denied }
}
