import XCTest
@testable import Veloxity

final class BlackBearTests: XCTestCase {
    func testSplitUTF8RepeatedTokensAndBlankSeparationKeepAudioTimes() throws {
        // 臺 = E8 87 BA, split over two byte-BPE symbols. The blank after
        // the first X lets the second X survive CTC repeat collapse.
        let tokenizer = try BlackBearASR.Tokenizer(
            vocabulary: ["<blank>": 0, "è": 1, "ĩº": 2, "ĠX": 3, "<pad>": 4], special: [4])
        let result = try tokenizer.decode([(1,0.8), (1,0.9), (2,0.8), (4,0.5), (3,0.7),
                                           (3,0.6), (0,1), (3,0.9)])
        XCTAssertEqual(result.text, "臺 X X")
        XCTAssertEqual(result.language, "zh-Hant-TW")
        XCTAssertEqual(result.words.map(\.text), ["臺", "X", "X"])
        let first = try XCTUnwrap(result.words.first)
        XCTAssertEqual(first.start, 0)
        XCTAssertEqual(first.end, 0.06, accuracy: 0.001)
        XCTAssertEqual(first.confidence, 0.85, accuracy: 0.001)
        XCTAssertEqual(result.words.last?.start ?? -1, 0.14, accuracy: 0.001)
        XCTAssertEqual(result.words.last?.end ?? -1, 0.16, accuracy: 0.001)
    }

    func testPartialDraftDoesNotExposeBrokenUTF8() throws {
        let tokenizer = try BlackBearASR.Tokenizer(vocabulary: ["_": 0, "A": 1, "è": 2], special: [])
        let result = try tokenizer.decode([(1,0.9), (2,0.82)])
        XCTAssertEqual(result.text, "A")
        XCTAssertEqual(result.words.map(\.text), ["A"])
        XCTAssertTrue(try tokenizer.decode([(0,1)]).text.isEmpty)
        XCTAssertThrowsError(try tokenizer.decode([(3,1)]))
        XCTAssertThrowsError(try BlackBearASR.Tokenizer(vocabulary: ["_": 0, "X": 0], special: []))
    }

    func testMissingManifestAndInvalidAudioFailBeforeLoadingWeights() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertNil(BlackBearASR.Package(folder: missing))
        for pcm in [[], [Float.nan], [Float.infinity]] {
            XCTAssertThrowsError(try BlackBearASR.shared.decode(pcm)) { error in
                XCTAssertEqual(error as? WhisperStream.Failure, .invalidAudio)
            }
        }
        XCTAssertThrowsError(try BlackBearASR.shared.decode([Float](repeating: 0, count: 192_001))) { error in
            XCTAssertEqual(error as? WhisperStream.Failure, .overloaded)
        }
        if !BlackBearASR.isInstalled {
            XCTAssertThrowsError(try BlackBearASR.shared.decode([Float](repeating: 0, count: 16_000))) { error in
                XCTAssertEqual(error as? WhisperStream.Failure, .unavailable)
            }
        }
    }

    func testInstalledINT8GraphAcceptsMonoPCM() throws {
        try XCTSkipUnless(BlackBearASR.isInstalled, "Requires the authorized OpenFormosa INT8 export.")
        defer { BlackBearASR.shared.unload() }
        let result = try BlackBearASR.shared.decode([Float](repeating: 0, count: 16_000))
        XCTAssertEqual(result.model, BlackBearASR.name)
        XCTAssertEqual(result.language, "zh-Hant-TW")
        XCTAssertTrue(result.words.allSatisfy { $0.start >= 0 && $0.end <= 1 && $0.confidence.isFinite })
    }
}
