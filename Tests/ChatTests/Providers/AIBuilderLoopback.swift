import Foundation
import Network
import CryptoKit
import XCTest
@testable import Veloxity

final class AIBuilderLoopback:@unchecked Sendable {
    struct Input:Sendable {
        let path:String, method:String, headers:[String:String], body:AIJSON?
    }
    struct Reply:Sendable {
        var code:Int, type:String, body:String, headers:[String:String], hang:Bool
        init(_ body:String,_ code:Int = 200,type:String = "application/json",headers:[String:String] = [:],hang:Bool = false) {
            self.body = body; self.code = code; self.type = type; self.headers = headers; self.hang = hang
        }
    }
    private let queue = DispatchQueue(label:"test.builder.local")
    private let listener:NWListener
    private let respond:@Sendable (Input)->Reply
    private var clients:[NWConnection] = []
    private var count = 0
    var hits:Int { queue.sync { count } }
    var port:Int { Int(listener.port!.rawValue) }
    var url:String { "http://127.0.0.1:\(port)" }
    init(_ handler:@escaping @Sendable (Input)->Reply) throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        listener = try NWListener(using:params,on:.any)
        respond = handler
        let ready = DispatchSemaphore(value:0)
        listener.stateUpdateHandler = { state in
            switch state { case .ready,.failed: ready.signal(); default: break }
        }
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { c.cancel(); return }
            clients.append(c); c.start(queue:queue); read(c,Data())
        }
        listener.start(queue:queue)
        guard ready.wait(timeout:.now()+4) == .success,listener.port != nil else {
            listener.cancel(); throw AIFault(.offline,"Loopback listener failed.")
        }
    }
    func stop() {
        queue.sync { listener.cancel(); clients.forEach { $0.cancel() }; clients.removeAll() }
    }
    private func read(_ c:NWConnection,_ previous:Data,upgrade:Input? = nil) {
        c.receive(minimumIncompleteLength:1,maximumLength:65536) { [weak self] data,_,done,error in
            guard let self,let data,error == nil,previous.count < 1 << 20 else { c.cancel(); return }
            let all = previous + data
            if let upgrade {
                guard all.count >= 6 else { read(c,all,upgrade:upgrade); return }
                let size = Int(all[1]&127)
                guard size < 126,all[1]&128 == 128 else { XCTFail("Unexpected socket frame"); c.cancel(); return }
                guard all.count >= size+6 else { read(c,all,upgrade:upgrade); return }
                let payload = Data((0..<size).map { all[6+$0]^all[2+$0%4] })
                let reply = respond(.init(path:upgrade.path,method:upgrade.method,headers:upgrade.headers,body:try? AIJSON(data:payload)))
                var frames = Data()
                for raw in reply.body.split(separator:"\n") {
                    let bytes = Data(raw.utf8)
                    if let cut = bytes.firstIndex(where:{ $0 >= 128 }) {
                        frames += Data([1,UInt8(cut+1)]) + bytes.prefix(cut+1)
                        frames += Data([128,UInt8(bytes.count-cut-1)]) + bytes.dropFirst(cut+1)
                    } else { frames += Data([129,UInt8(bytes.count)]) + bytes }
                }
                c.send(content:frames,completion:.idempotent)
                return
            }
            guard let split = all.range(of:Data("\r\n\r\n".utf8)) else {
                if !done { read(c,all) }; return
            }
            let lines = String(decoding:all[..<split.lowerBound],as:UTF8.self).components(separatedBy:"\r\n")
            let request = lines[0].split(separator:" ")
            guard request.count >= 2 else { c.cancel(); return }
            var headers:[String:String] = [:]
            for row in lines.dropFirst() {
                let pair = row.split(separator:":",maxSplits:1)
                if pair.count == 2 { headers[pair[0].lowercased()] = pair[1].trimmingCharacters(in:.whitespaces) }
            }
            let body = Data(all[split.upperBound...])
            if body.count < Int(headers["content-length"] ?? "0") ?? 0 { read(c,all); return }
            count += 1
            let input = Input(path:String(request[1]),method:String(request[0]),headers:headers,body:try? AIJSON(data:body))
            if let key = headers["sec-websocket-key"] {
                let hash = Data(Insecure.SHA1.hash(data:Data((key+"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
                let head = "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Accept: \(hash)\r\n\r\n"
                c.send(content:Data(head.utf8),completion:.idempotent); read(c,Data(),upgrade:input); return
            }
            let reply = respond(input), bytes = Data(reply.body.utf8)
            var head = "HTTP/1.1 \(reply.code) Result\r\nContent-Type: \(reply.type)\r\nContent-Length: \(bytes.count + (reply.hang ? 99 : 0))\r\nConnection: close\r\n"
            for (k,v) in reply.headers { head += "\(k): \(v)\r\n" }
            c.send(content:Data((head+"\r\n").utf8),completion:.idempotent)
            let splitAt = (bytes.firstIndex { $0 >= 128 } ?? (bytes.count/2))+1
            let cuts = Set([0,min(3,bytes.count),min(splitAt,bytes.count),bytes.count]).sorted()
            for (a,b) in zip(cuts,cuts.dropFirst()) {
                c.send(content:Data(bytes[a..<b]),completion:.idempotent)
            }
            if !reply.hang { c.send(content:nil,contentContext:.finalMessage,isComplete:true,completion:.contentProcessed { _ in c.cancel() }) }
        }
    }
}

final class AIBuilderTestTransport:NSObject,AITransport,URLSessionTaskDelegate,@unchecked Sendable {
    private final class Reader:@unchecked Sendable {
        var it:URLSession.AsyncBytes.Iterator
        let task:URLSessionTask
        init(_ b:URLSession.AsyncBytes) { it = b.makeAsyncIterator(); task = b.task }
        deinit { task.cancel() }
        func read() async throws -> Data? {
            try await withTaskCancellationHandler {
                guard let b = try await it.next() else { return nil }
                return Data([b])
            } onCancel:{ self.task.cancel() }
        }
    }
    private struct Socket:AISocket {
        let task:URLSessionWebSocketTask
        func send(_ data:Data,text:Bool) async throws { try await task.send(.string(String(decoding:data,as:UTF8.self))) }
        func receive() async throws -> Data? {
            switch try await task.receive() {
            case .string(let s): return Data(s.utf8)
            case .data(let d): return d
            @unknown default: return nil
            }
        }
        func close() async { task.cancel(with:.normalClosure,reason:nil) }
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping @Sendable (URLRequest?)->Void) { completionHandler(nil) }
    private func local(_ r:URLRequest) throws {
        guard r.url?.host == "127.0.0.1" else { throw AIBuilderHTTP.denied }
    }
    private func check(_ response:URLResponse) throws -> HTTPURLResponse {
        guard let h = response as? HTTPURLResponse else { throw AIBuilderHTTP.unreadable }
        guard (200..<300).contains(h.statusCode) else {
            throw AIFault(h.statusCode == 401 ? .credentials : .rejected,"HTTP refusal.",status:h.statusCode)
        }
        return h
    }
    private let session = URLSession(configuration:.ephemeral)
    deinit { session.invalidateAndCancel() }
    func send(_ r:URLRequest,_ provider:AIProvider) async throws -> (Data,HTTPURLResponse) {
        try local(r)
        let (d,response) = try await session.data(for:r,delegate:self)
        return (d,try check(response))
    }
    func open(_ r:URLRequest,_ provider:AIProvider) async throws -> (AsyncThrowingStream<Data,any Error>,HTTPURLResponse) {
        try local(r)
        let (bytes,response) = try await session.bytes(for:r,delegate:self)
        let reader = Reader(bytes)
        return (AsyncThrowingStream(unfolding:{ try await reader.read() }),try check(response))
    }
    func socket(_ r:URLRequest,_ provider:AIProvider) async throws -> any AISocket {
        try local(r)
        let task = session.webSocketTask(with:r); task.delegate = self; task.resume()
        return Socket(task:task)
    }
}
