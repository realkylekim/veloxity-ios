import Foundation
import XCTest
import CryptoKit
@testable import Veloxity

final class AITestWireParsers:XCTestCase {
    private func splits(_ bytes:Data,_ check:([Data]) throws -> Void) rethrows {
        for n in 0...bytes.count { try check([bytes.prefix(n),bytes.dropFirst(n)]) }
        try check(bytes.map { Data([$0]) })
    }
    func testSSE() throws {
        let bytes = Data("\u{feff}: ignored\r\nid: key\rretry: 123\nevent: hello\r\ndata: 🐈\rdata:  next\n\nid: invalid\0\rdata\r\rid\n\ndata:tail\n\ndata: lost\n".utf8)
        try splits(bytes) { pieces in
            var p = AISSEParser(), events = [AISSEParser.Event]()
            for piece in pieces { events += try p.feed(piece) }
            events += p.finish()
            XCTAssertEqual(p.retry,123)
            XCTAssertEqual(events,[.init(event:"hello",id:"key",data:"🐈\n next"),.init(event:"message",id:"key",data:""),.init(event:"message",id:"",data:"tail")])
        }
    }
    func testLines() throws {
        let bytes = Data("\u{feff}{\"a\":\"😃\"}\r\n\n{}\n[9]".utf8)
        try splits(bytes) { pieces in
            var p = AILineParser(), lines = [Data]()
            for piece in pieces { lines += try p.feed(piece) }
            lines += p.finish()
            XCTAssertEqual(try lines.map { try AIJSON(data:$0) },[["a":"😃"],[:],[9]])
        }
        var p = AILineParser()
        XCTAssertThrowsError(try p.feed(Data(repeating:32,count:AIWireLimit.event+1)))
    }
    func testEventStream() throws {
        func word(_ n:UInt32) -> Data { withUnsafeBytes(of:n.bigEndian) { Data($0) } }
        XCTAssertEqual(AIEventStreamParser.crc32(Data("123456789".utf8)),0xcbf43926)
        let headers = Data([1,97,7,0,3])+Data("字".utf8)+Data([1,98,2,255,1,99,0])
        let payload = Data("🐈".utf8)
        var frame = word(UInt32(16+headers.count+payload.count))+word(UInt32(headers.count))
        frame += word(AIEventStreamParser.crc32(frame))
        frame += headers+payload
        frame += word(AIEventStreamParser.crc32(frame))
        try splits(frame+frame) { parts in
            var parser = AIEventStreamParser(), result = [AIEventStreamParser.Frame]()
            for piece in parts { result += try parser.feed(piece) }
            try parser.finish()
            XCTAssertEqual(result.count,2)
            XCTAssertEqual(result.first?.headers,["a":"字","b":"-1","c":"true"])
            XCTAssertEqual(result.last?.payload,payload)
        }
        for i in frame.indices {
            var bad = frame, p = AIEventStreamParser()
            bad[i] ^= 1
            XCTAssertThrowsError(try p.feed(bad))
        }
        var parser = AIEventStreamParser()
        _ = try parser.feed(frame.dropLast())
        XCTAssertThrowsError(try parser.finish())
    }
    func testPinsAndPolicy() throws {
        let key = Data([48,6,48,0,3,2,0,114])
        let cert = Data([48,23,48,21,160,0,2,1,1,48,0,48,0,48,0,48,0])+key
        let expected = Data(SHA256.hash(data:key))
        XCTAssertEqual(AINetPolicy.digest(cert),expected)
        XCTAssertEqual(try AINetPolicy.pin("sha256/"+expected.base64EncodedString()),expected)
        for i in 0..<cert.count { XCTAssertNil(AINetPolicy.digest(cert.prefix(i))) }
        XCTAssertThrowsError(try AINetPolicy.pin("invalid"))
        var p = AIProvider()
        p.base = "http://127.0.0.1"
        XCTAssertFalse(AINetPolicy.allows(URL(string:p.base),p))
        p.network.plain = true
        XCTAssertTrue(AINetPolicy.allows(URL(string:p.base),p))
        p.network.pin = expected.base64EncodedString()
        XCTAssertFalse(AINetPolicy.allows(URL(string:p.base),p))
        p.network.pin = nil; p.base = "http://example.com"
        XCTAssertFalse(AINetPolicy.allows(URL(string:p.base),p))
        for scheme in ["http","https","socks5"] { _ = try AINetPolicy.proxy(scheme+"://localhost:8080") }
        XCTAssertThrowsError(try AINetPolicy.proxy("ftp://localhost"))
    }
}
