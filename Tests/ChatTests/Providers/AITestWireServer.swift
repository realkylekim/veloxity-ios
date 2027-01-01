import Foundation
import Network
import CryptoKit
import XCTest
@testable import Veloxity

final class AITestWireServer:@unchecked Sendable {
    struct Request:Sendable {
        let method:String, path:String, headers:[String:String], body:Data
        var json:AIJSON { (try? AIJSON(data:body)) ?? .null }
        subscript(_ key:String) -> String? { headers[key.lowercased()] }
    }
    struct Reply:Sendable {
        var status = 200, headers = [String:String](), mime = "application/json", data = Data()
        var hold = false, websocket = [AIJSON]()
        static func json(_ body:AIJSON,_ status:Int = 200,_ headers:[String:String] = [:]) -> Reply {
            Reply(status:status,headers:headers,data:body.data)
        }
        static func sse(_ values:[AIJSON],done:Bool = true,hold:Bool = false) -> Reply {
            let text = values.map { "data: "+$0.string+"\r\n\r\n" }.joined() + (done ? "data: [DONE]\n\n" : "")
            return Reply(mime:"text/event-stream",data:Data(text.utf8),hold:hold)
        }
    }
    private let listener:NWListener, queue = DispatchQueue(label:"ai.wire.loopback"), lock = NSLock()
    private let handler:@Sendable (Request,Int) -> Reply
    private var connections = [NWConnection](), counter = 0, ended = 0, packets = [AIJSON](), sent = 0
    var count:Int { lock.withLock { counter } }
    var closed:Int { lock.withLock { ended } }
    var received:[AIJSON] { lock.withLock { packets } }
    var bytesSent:Int { lock.withLock { sent } }
    private(set) var base = ""
    init(_ handler:@escaping @Sendable (Request,Int) -> Reply) async throws {
        self.handler = handler
        let config = NWParameters.tcp
        config.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        let listener = try NWListener(using:config,on:.any)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue:queue)
        for _ in 0..<200 where (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for:.milliseconds(10)) }
        guard let port = listener.port, port.rawValue != 0 else { listener.cancel(); throw URLError(.cannotConnectToHost) }
        base = "http://127.0.0.1:\(port.rawValue)"
    }
    func line(_ service:String = "openai",_ transport:any AITransport = AINetTransport()) -> AILine {
        var provider = AIProvider()
        provider.base = base
        provider.service = service
        provider.network.plain = true
        provider.network.timeout = 3
        provider.network.retries = 0
        return AILine(provider:provider,secret:AISecret(key:"fixture"),transport:transport)
    }
    func stop() {
        listener.cancel()
        for c in lock.withLock({ connections }) { c.cancel() }
    }
    deinit { stop() }
    private func accept(_ c:NWConnection) {
        lock.withLock { connections.append(c) }
        c.start(queue:queue)
        read(c,Data())
    }
    private func read(_ c:NWConnection,_ previous:Data) {
        c.receive(minimumIncompleteLength:1,maximumLength:65536) { [weak self] chunk,_,end,error in
            guard let self, let chunk, !end, error == nil else { c.cancel(); return }
            let bytes = previous + chunk
            guard let marker = bytes.range(of:Data("\r\n\r\n".utf8)) else { read(c,bytes); return }
            let lines = String(decoding:bytes[..<marker.lowerBound],as:UTF8.self).components(separatedBy:"\r\n")
            let first = lines[0].components(separatedBy:" ")
            var fields = [String:String]()
            for line in lines.dropFirst() {
                if let i = line.firstIndex(of:":") {
                    fields[line[..<i].lowercased()] = line[line.index(after:i)...].trimmingCharacters(in:.whitespaces)
                }
            }
            if fields["expect"] == "100-continue" && bytes.count == marker.upperBound {
                c.send(content:Data("HTTP/1.1 100 Continue\r\n\r\n".utf8),completion:.idempotent)
            }
            let body = Data(bytes[marker.upperBound...])
            guard body.count >= (Int(fields["content-length"] ?? "") ?? 0) else { read(c,bytes); return }
            let req = Request(method:first[0],path:first[1],headers:fields,body:body)
            let reply = handler(req,lock.withLock { self.counter += 1; return self.counter })
            if let key = req["sec-websocket-key"], reply.status == 200 {
                let digest = Insecure.SHA1.hash(data:Data((key+"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
                let header = "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Accept: \(Data(digest).base64EncodedString())\r\n\r\n"
                c.send(content:Data(header.utf8),completion:.idempotent)
                for event in reply.websocket {
                    let data = event.data, count = data.count
                    var frame = count < 126 ? Data([129,UInt8(count)]) : Data([129,126,UInt8(count>>8),UInt8(count&255)])
                    frame.append(data)
                    c.send(content:frame,completion:.idempotent)
                }
                monitor(c,Data(),ws:true)
            } else {
                let fields = reply.headers.map { "\($0.key): \($0.value)\r\n" }.joined()
                let length = reply.hold ? "" : "Content-Length: \(reply.data.count)\r\n"
                let head = "HTTP/1.1 \(reply.status) Fixture\r\nContent-Type: \(reply.mime)\r\n\(fields)\(length)Connection: close\r\n\r\n"
                c.send(content:Data(head.utf8),completion:.idempotent)
                if reply.hold { monitor(c,Data(),ws:false) }
                send(c,reply,0)
            }
        }
    }
    private func send(_ c:NWConnection,_ reply:Reply,_ offset:Int) {
        let data = reply.data
        guard offset < data.count else { if !reply.hold { c.cancel() }; return }
        var end = min(data.count,offset + (data.count > 10000 ? 65536 : 43))
        if offset == 0 { end = min(end,3) }
        if let split = data[offset..<end].firstIndex(where:{ $0 >= 192 }) { end = split+1 }
        let next = end
        c.send(content:data[offset..<end],completion:.contentProcessed { [weak self] error in
            guard let self, error == nil else { c.cancel(); return }
            lock.withLock { self.sent += next-offset }
            queue.asyncAfter(deadline:.now() + (data.count > 10000 ? 0 : 0.002)) { [weak self] in self?.send(c,reply,next) }
        })
    }
    private func monitor(_ c:NWConnection,_ previous:Data,ws:Bool) {
        c.receive(minimumIncompleteLength:1,maximumLength:65536) { [weak self] data,_,end,error in
            guard let self else { return }
            var bytes = previous + (data ?? Data())
            while ws && bytes.count >= 6 {
                var n = Int(bytes[1]&127), i = 2
                if n == 126 { n = Int(bytes[2])*256+Int(bytes[3]); i = 4 }
                guard bytes.count >= n+i+4 else { break }
                let raw = Data((0..<n).map { bytes[i+4+$0] ^ bytes[i+$0%4] })
                if let event = try? AIJSON(data:raw) { lock.withLock { self.packets.append(event) } }
                bytes = Data(bytes.dropFirst(i+4+n))
            }
            if end || error != nil { lock.withLock { self.ended += 1 }; c.cancel() }
            else { monitor(c,bytes,ws:ws) }
        }
    }
}

enum AITestWire {
    static func answer(_ stream:AIRetry.Events) async throws -> AIAnswer {
        var result = AIAnswer()
        for try await event in stream { XCTAssertNil(result.stop); result.add(event) }
        XCTAssertNotNil(result.stop)
        return result
    }
    static func wait(_ condition:() -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTFail("Timed out waiting for loopback connection.")
    }
}
