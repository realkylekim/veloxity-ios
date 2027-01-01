import AVFoundation
import XCTest
@testable import Veloxity

final class WhisperStreamTests: XCTestCase {
    private let speech = [Float](repeating: 0.08, count: 16_000)

    func testSelectionHonorsInstallationLanguagePressureAndRecentLatency() {
        typealias Model = WhisperStream.Model
        let models = Model.Family.allCases.map {
            Model(family: $0, url: URL(fileURLWithPath: "/\($0.name)"), sizeMB: [57, 180, 540, 610][$0.rawValue])
        }
        func best(_ budget: Int, hint: String? = nil, lowPower: Bool = false,
                  slow: Set<Model.Family> = []) -> Model.Family? {
            Model.ranked(models, headroomMB: budget, constrained: lowPower, hint: hint,
                         slow: slow, resident: nil).first?.family
        }
        XCTAssertEqual(best(2200, hint: "zh-Hant-TW"), .turbo)
        XCTAssertEqual(best(2200, hint: "en-US"), .small)
        XCTAssertEqual(best(2200, slow: [.turbo]), .medium)
        XCTAssertEqual(best(2200, slow: [.base]), .base)
        XCTAssertEqual(best(2200, lowPower: true), .base)
        XCTAssertEqual(best(800), .small)
        XCTAssertEqual(best(500), .base)
        XCTAssertNil(best(100))
        XCTAssertTrue(Model.ranked([], headroomMB: 2200, constrained: false, hint: nil,
                                   slow: [], resident: nil).isEmpty)
    }

    func testWindowTrimsPreRollAndCommitsAtPause() {
        let quiet = [Float](repeating: 0, count: 16_000)
        XCTAssertNil(WhisperStream.window(quiet, atEnd: true).speech)
        XCTAssertNil(WhisperStream.window(Array(speech.prefix(800)) + quiet, atEnd: true).speech)
        let window = WhisperStream.window(quiet + speech + quiet + speech, atEnd: false)
        XCTAssertEqual(window.speech, 13_440..<34_560)
        XCTAssertEqual(window.consumed, 38_720)
        XCTAssertTrue(window.commit)
        XCTAssertFalse(WhisperStream.window(speech, atEnd: false).commit)
        let continuous = WhisperStream.window([Float](repeating: 0.1, count: 192_000), atEnd: false)
        XCTAssertTrue(continuous.commit)
        XCTAssertTrue((176_000...192_000).contains(continuous.consumed))
    }

    func testPromptBiasPreservesScriptAndNativePunctuation() {
        XCTAssertEqual(WhisperStream.context(hint: nil, prompt: "", previous: ""), "")
        XCTAssertTrue(WhisperStream.context(hint: "zh-TW", prompt: "Veloxity", previous: "測試").contains("繁體"))
        XCTAssertEqual(WhisperStream.context(hint: "en", prompt: "Ada", previous: "Hello."), "Ada Hello.")
        XCTAssertEqual(WhisperStream.join("你好，", "世界！"), "你好，世界！")
        XCTAssertEqual(WhisperStream.join("Hello.", "Goodbye."), "Hello. Goodbye.")
    }

    @MainActor func testPartialReplacedByMultilingualFinalWithAbsoluteTiming() async {
        let partial = expectation(description: "First draft")
        let final = expectation(description: "One final")
        final.assertForOverFulfill = true
        let stream = WhisperStream(languageHint: "zh-Hant", decoder: { _, _, prompt, _ in
            let second = prompt.contains("早安！")
            let text = second ? "Hello." : "早安！"
            return .init(text: text, language: second ? "en" : "zh",
                         words: [.init(text: text, start: 0.2, end: 0.9, confidence: 0.9)], model: "fixture")
        }) { event in
            XCTAssertNil(event.failure)
            if event.isFinal {
                XCTAssertEqual(event.text, "早安！ Hello.")
                XCTAssertEqual(event.language, "en")
                XCTAssertEqual(event.words.count, 2)
                XCTAssertEqual(event.words.last?.start ?? -1, 1.62, accuracy: 0.02)
                final.fulfill()
            } else {
                XCTAssertEqual(event.text, "早安！")
                partial.fulfill()
            }
        }
        stream.append(speech)
        await fulfillment(of: [partial], timeout: 3)
        stream.append([Float](repeating: 0, count: 8_000) + speech)
        stream.finish()
        stream.finish()
        stream.append(speech)
        await fulfillment(of: [final], timeout: 3)
    }

    @MainActor func testSilenceDoesNotInvokeDecoderAndInvalidFramesFail() async {
        for reason in [nil, WhisperStream.Failure.invalidAudio] {
            let final = expectation(description: "Terminal event")
            let stream = WhisperStream(decoder: { _, _, _, _ in
                XCTFail("Silence and invalid buffers must stay out of the native decoder")
                return .init()
            }) { event in
                XCTAssertTrue(event.text.isEmpty)
                XCTAssertTrue(event.isFinal)
                XCTAssertEqual(event.failure, reason)
                final.fulfill()
            }
            stream.append(reason == nil ? [Float](repeating: 0, count: 32_000) : [.nan])
            stream.finish()
            await fulfillment(of: [final], timeout: 3)
        }
    }

    @MainActor func testBacklogOverflowDoesNotSilentlySubmitTruncatedAudio() async {
        let final = expectation(description: "Overflow failure")
        let stream = WhisperStream(decoder: { _, _, _, _ in
            XCTFail("An oversized buffer must not reach inference")
            return .init()
        }) { event in
            XCTAssertEqual(event.failure, .overloaded)
            XCTAssertTrue(event.isFinal)
            final.fulfill()
        }
        stream.append([Float](repeating: 0.1, count: 120 * 16_000 + 1))
        await fulfillment(of: [final], timeout: 3)
    }

    @MainActor func testDecodeFailureIsNotSuccess() async {
        let final = expectation(description: "Failed")
        let stream = WhisperStream(decoder: { _, _, _, _ in throw WhisperStream.Failure.decode }) { event in
            XCTAssertEqual(event.failure, .decode)
            XCTAssertTrue(event.isFinal)
            final.fulfill()
        }
        stream.append(speech)
        stream.finish()
        await fulfillment(of: [final], timeout: 3)
    }

    @MainActor func testCancelDuringDecodeSuppressesQueuedCallbacks() async {
        let began = expectation(description: "Decoder entered")
        let release = DispatchSemaphore(value: 0)
        let stream = WhisperStream(decoder: { _, _, _, _ in
            began.fulfill()
            _ = release.wait(timeout: .now() + 3)
            return .init(text: "stale")
        }) { _ in XCTFail("Cancelled turn delivered a callback") }
        stream.append(speech)
        await fulfillment(of: [began], timeout: 3)
        stream.cancel()
        release.signal()
        stream.finish()
        let barrier = expectation(description: "Next turn processed")
        let next = WhisperStream { _ in barrier.fulfill() }
        next.finish()
        await fulfillment(of: [barrier], timeout: 3)
    }

    @MainActor func testFinishPromotesMatchingDraftWithoutDecodingAgain() async {
        let first = expectation(description: "Partial")
        let final = expectation(description: "Final")
        let decoded = expectation(description: "Only one inference needed")
        decoded.assertForOverFulfill = true
        let stream = WhisperStream(decoder: { _, _, _, _ in
            decoded.fulfill()
            return .init(text: "A short test.")
        }) { event in
            XCTAssertEqual(event.text, "A short test.")
            (event.isFinal ? final : first).fulfill()
        }
        stream.append(speech)
        await fulfillment(of: [first, decoded], timeout: 3)
        stream.finish()
        await fulfillment(of: [final], timeout: 3)
    }

    @MainActor func testResamplingPreservesDurationAndFlushIsIdempotent() async throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
        buffer.frameLength = buffer.frameCapacity
        let channels = try XCTUnwrap(buffer.floatChannelData)
        for i in 0..<Int(buffer.frameLength) {
            channels[0][i] = 0.1
            channels[1][i] = 0.1
        }
        let final = expectation(description: "Resampled")
        let stream = WhisperStream(decoder: { audio, _, _, _ in
            .init(text: String(audio.count))
        }) { event in
            if event.isFinal {
                XCTAssertEqual(Double(event.text) ?? -1, 24_000, accuracy: 50)
                final.fulfill()
            }
        }
        let input = try XCTUnwrap(WhisperStream.Input(format: format, stream: stream))
        for _ in 0..<15 { input.append(buffer) }
        input.finish()
        input.finish()
        input.append(buffer)
        stream.finish()
        await fulfillment(of: [final], timeout: 3)
    }

    @MainActor func testInstalledWhisperDecodesThroughNativeBridge() async throws {
        guard WhisperStream.isAvailable else { throw XCTSkip("No local multilingual checkpoint") }
        let final = expectation(description: "Native decode")
        // An unlabelled tone exercises the loader and inference path only.
        // Accuracy requires a labelled speech corpus.
        let stream = WhisperStream(languageHint: "en-US") { event in
            guard event.isFinal else { return }
            XCTAssertNil(event.failure)
            XCTAssertTrue(event.model.hasPrefix("ggml-"))
            XCTAssertTrue(event.words.allSatisfy { $0.start >= 0 && $0.end >= $0.start && $0.end <= 1.5 })
            final.fulfill()
        }
        stream.append((0..<24_000).map { Float(sin(Double($0) * 0.1)) * 0.1 })
        stream.finish()
        await fulfillment(of: [final], timeout: 90)
    }
}
