import XCTest
@testable import Veloxity

final class TokenStreamTests: XCTestCase {
    func testEveryByteBoundaryInCombinedReply() {
        let input = Array("  <think>secret</think>\n中文 👩🏽‍💻 e\u{301} \n<|im_end|>junk".utf8)
        let answer = "中文 👩🏽‍💻 e\u{301}"
        for split in 0...input.count {
            var stream = TokenStream()
            stream.append(input.prefix(split))
            let partial = stream.snapshot()
            XCTAssertTrue(answer.utf8.starts(with: partial.utf8))
            stream.append(input.dropFirst(split))
            XCTAssertTrue(stream.stopped)
            XCTAssertEqual(stream.finish(), answer)
            stream.append("more".utf8)
            XCTAssertEqual(stream.finish(), answer)
        }
    }

    func testPrivateTextCannotAppearInAnyDelta() {
        var stream = TokenStream()
        for byte in " \n<ThOuGhT lang=\"en\">private<think>nested</think>private</THOUGHT>".utf8 {
            stream.append(CollectionOfOne(byte))
            XCTAssertNil(stream.takeDelta())
        }
        stream.append("A<|im_start|>B</start_of_turn>C <thought>unfinished".utf8)
        XCTAssertTrue(stream.inReasoning)
        XCTAssertEqual(stream.finish(), "ABC")
        var implicit = TokenStream(opensReasoning: true)
        implicit.append("private".utf8)
        XCTAssertFalse(implicit.hasVisibleText)
        implicit.append("</think> answer".utf8)
        XCTAssertEqual(implicit.finish(), "answer")
    }

    func testSpecialTokenReasoningMarkersAndStop() {
        var stream = TokenStream(stops: ["<|stop|>"])
        stream.appendControl("<think>")
        stream.append("private".utf8)
        XCTAssertNil(stream.takeDelta())
        stream.appendControl("</think>")
        stream.append("public".utf8)
        stream.appendControl("<|unrecognized|>")
        stream.appendControl("<|stop|>")
        XCTAssertTrue(stream.stopped)
        XCTAssertEqual(stream.finish(), "public")

        var agent = TokenStream(stops: ["</tool_call>"], toolCalls: true)
        agent.appendControl("<tool_call>")
        agent.append("{}".utf8)
        agent.appendControl("</tool_call>")
        XCTAssertEqual(agent.finish(), "<tool_call>{}")
        XCTAssertEqual(agent.snapshot(), "")
    }

    func testToolProtocolReachesOnlyFinalAgentResult() {
        let payload = #"<tool_call>{"name":"calendar","arguments":{"query":"行程"}}"#
        var stream = TokenStream(stops: ["</tool_call>"], toolCalls: true)
        for byte in (payload + "</tool_call>tail").utf8 {
            stream.append(CollectionOfOne(byte))
            XCTAssertNil(stream.takeDelta())
        }
        XCTAssertTrue(stream.stopped)
        XCTAssertEqual(stream.finish(), payload)
        XCTAssertEqual(stream.snapshot(), "")
        var privateCall = TokenStream(stops: ["</tool_call>"], toolCalls: true)
        privateCall.append(("<think>" + payload + "</think>visible").utf8)
        XCTAssertEqual(privateCall.finish(), "visible")
        var prose = TokenStream()
        prose.append((payload + "</tool_call>").utf8)
        XCTAssertEqual(prose.finish(), payload + "</tool_call>")
    }

    func testCustomStopsOverlapAndShareUtf8Prefixes() {
        var stream = TokenStream(stops: ["aaab", "aab", "abcdef", "bcd", "結束"])
        stream.append("123aaa".utf8)
        XCTAssertEqual(stream.snapshot(), "123")
        stream.append("abcd-other".utf8)
        XCTAssertEqual(stream.finish(), "123a")
        var suffix = TokenStream(stops: ["abcdef", "bcd"])
        suffix.append("xabcd".utf8)
        XCTAssertTrue(suffix.stopped)
        XCTAssertEqual(suffix.finish(), "xa")
        var wide = TokenStream(stops: ["結束"])
        for byte in "x結束discard".utf8 {
            wide.append(CollectionOfOne(byte))
            XCTAssertEqual(wide.snapshot(), "x")
        }
        XCTAssertTrue(wide.stopped)
        var prefix = TokenStream(stops: ["abc"])
        prefix.append("abcx".utf8.prefix(2))
        XCTAssertEqual(prefix.snapshot(), "")
        XCTAssertEqual(prefix.finish(), "ab")
    }

    func testLiteralMarkupDeltasAndWhitespace() {
        var stream = TokenStream()
        stream.append(" \r\n\u{3000}a\t ".utf8)
        XCTAssertEqual(stream.takeDelta(), .append("a"))
        XCTAssertNil(stream.takeDelta())
        stream.append("<thinking> a < b & b > c <svg/>".utf8)
        XCTAssertEqual(stream.takeDelta(), .append("\t <thinking> a < b & b > c <svg/>"))
        stream.append("</think>next".utf8)
        XCTAssertEqual(stream.takeDelta(), .replace("next"))
        stream.append("\u{3000}".utf8)
        XCTAssertNil(stream.takeDelta())
        XCTAssertEqual(stream.finish(), "next")
    }

    func testMalformedAndTruncatedUtf8UseStandardReplacement() {
        for bytes: [UInt8] in [[0xf0, 0x9f], [0x80, 0x80], [0xc0, 0x80, 0x61], [0xed, 0xa0, 0x80],
                                [0xf4, 0x90, 0x80, 0x80], [0xe0, 0x80, 0x80], [0xc2, 0x62]] {
            var stream = TokenStream()
            for byte in bytes { stream.append(CollectionOfOne(byte)) }
            XCTAssertEqual(stream.finish(), String(decoding: bytes, as: UTF8.self))
        }
    }

    func testExhaustiveBinaryAlphabetAgainstNaiveFirstCompletedStop() {
        let patterns = ["abbbba", "baa", "ababb", "bbb"]
        for length in 1...9 {
            for bits in 0..<(1 << length) {
                var stream = TokenStream(stops: patterns)
                var expected = ""
                var stopped = false
                for index in 0..<length {
                    let byte: UInt8 = bits & (1 << index) == 0 ? 97 : 98
                    stream.append(CollectionOfOne(byte))
                    if stopped { continue }
                    expected.append(Character(Unicode.Scalar(byte)))
                    if let match = patterns.filter({ expected.hasSuffix($0) }).max(by: { $0.count < $1.count }) {
                        expected.removeLast(match.count)
                        stopped = true
                    }
                }
                XCTAssertEqual(stream.finish(), expected)
                XCTAssertEqual(stream.stopped, stopped)
            }
        }
    }
}

extension TokenStreamTests {
    func testIncrementalMarkdownMatchesFullAttributesAndInvalidatesOnRewrite() {
        var renderer = MessageMarkdown.Stream()
        let prefix = "First paragraph, with **emphasis**.\n\n第二段在這裡。\n\n"
        var source = ""
        for char in prefix + "One *more* paragraph." {
            source.append(char)
            XCTAssertEqual(renderer.render(source), MessageMarkdown.render(source, cacheable: false), source)
        }
        XCTAssertEqual(renderer.retainedBytes, prefix.utf8.count)
        for tail in ["\n\n# Heading", "\n\n1. Item", "\n\n```swift\nprint(42)", " [name][1]\n\n[1]: https://example.org",
                     "\n\n: details", " $a_b$", "\n\n<details>body</details>", "\n\n> Note"] {
            _ = renderer.render(source)
            XCTAssertEqual(renderer.render(source + tail), MessageMarkdown.render(source + tail, cacheable: false))
            XCTAssertEqual(renderer.retainedBytes, 0, tail)
        }
        _ = renderer.render(source)
        let edited = "Different\n\nUser"
        XCTAssertEqual(renderer.render(edited), MessageMarkdown.render(edited, cacheable: false))
        XCTAssertEqual(renderer.retainedBytes, "Different\n\n".utf8.count)
    }

    func testMarkdownRetainsNoIncompleteDelimiterOrOversizedText() {
        var renderer = MessageMarkdown.Stream()
        let open = "Open **text\n\ncurrent"
        XCTAssertEqual(renderer.render(open), MessageMarkdown.render(open, cacheable: false))
        XCTAssertEqual(renderer.retainedBytes, 0)
        XCTAssertEqual(renderer.render(open + "**"), MessageMarkdown.render(open + "**", cacheable: false))
        _ = renderer.render(String(repeating: "word ", count: 27000) + "\n\nend")
        XCTAssertEqual(renderer.retainedBytes, 0)
    }
}
