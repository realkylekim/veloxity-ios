import Foundation
import XCTest
@testable import Veloxity

final class ShieldTaggerTests:XCTestCase {
    func testModelFiles() throws {
        XCTAssertNil(ShieldTagger(model:shieldURL.appendingPathComponent("missing.mlmodelc")))
        let tagger = try XCTUnwrap(ShieldTagger(model:shieldURL))
        XCTAssertTrue(tagger.names(in:"\n \r\n\t").isEmpty)
        XCTAssertTrue(tagger.names(in:"").isEmpty)
    }

    func testOffsetsAndRepeatedSpans() throws {
        let tagger = try XCTUnwrap(ShieldTagger(model:shieldURL))
        let name = "Olia Mirrow", prefix = "🪁\r\n\n👩🏾‍💻 e\u{301}\nFrom: "
        let source = prefix + name + "\r\nFrom: " + name
        let hits = tagger.modelNames(in:source)
        XCTAssertEqual(hits.map(\.text),[name,name])
        XCTAssertEqual(hits.map(\.kind),[.person,.person])
        XCTAssertEqual(hits.map(\.range),[prefix.utf16.count..<(prefix+name).utf16.count,
                                        (source.utf16.count-name.utf16.count)..<source.utf16.count])
        XCTAssertTrue(hits.allSatisfy { $0.sureness > 0 && $0.sureness <= 1 })
    }

    func testWindowOverlap() throws {
        let tagger = try XCTUnwrap(ShieldTagger(model:shieldURL))
        let address = "572 Mossbeak Road"
        let prefix = String(repeating:" ",count:1012) + "Ship to "
        let text = prefix + address + String(repeating:" ",count:2100) + "Ship to " + address
        let hits = tagger.names(in:text)
        XCTAssertEqual(hits.map(\.kind),[.address,.address])
        XCTAssertEqual(hits.map(\.text),[address,address])
        XCTAssertEqual(hits.first?.range.lowerBound,prefix.utf16.count)
        XCTAssertEqual(hits.last?.range.upperBound,text.utf16.count)
    }

    func testParallelCalls() throws {
        let tagger = try XCTUnwrap(ShieldTagger(model:shieldURL))
        let rows = ["From: Olia Mirrow","Ship to 572 Mossbeak Road","Company: Skyflint LLC"]
        let expected = rows.map { tagger.names(in:$0) }
        XCTAssertEqual(expected.map { $0.map(\.kind) },[[.person],[.address],[.organization]])
        DispatchQueue.concurrentPerform(iterations:48) { i in
            let index = i % rows.count
            XCTAssertEqual(tagger.names(in:rows[index]),expected[index])
        }
    }

    func testScriptBoundaries() {
        let source = "甲乙「ひら」 𠮷 🐿️ O’Vera ٣٢"
        let tokens = ShieldTokens.read(source)
        XCTAssertEqual(tokens.map(\.value),["甲","乙","「","ひ","ら","」","𠮷","🐿️","O’Vera","٣٢"])
        for token in tokens {
            XCTAssertEqual((source as NSString).substring(with:NSRange(token.range)),token.value)
        }
    }
}
