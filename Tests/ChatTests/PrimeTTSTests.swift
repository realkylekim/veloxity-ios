import Foundation
import XCTest
@testable import Veloxity

final class PrimeTTSTests: XCTestCase {
    func testOnlyMandarinContentCanOpenPrime() {
        XCTAssertTrue(PrimeTTS.isSupported("臺北今天二十五度。", language: "zh-TW"))
        XCTAssertTrue(PrimeTTS.isSupported("臺北 2026/12/16，氣溫 18°C。", language: "zh-TW"))
        for language in ["en-US", "ja-JP", "ko-KR", "zh-HK", "zh-Hans", "zh-CN"] {
            XCTAssertFalse(PrimeTTS.isSupported("臺灣", language: language))
        }
        for input in ["", "！？", "English", "你說 Hello", "你好、こんにちは", "中文과", "<think>你好</think>"] {
            XCTAssertFalse(PrimeTTS.isSupported(input, language: "zh-TW"), input)
        }
    }

    func testBlankToneAndLanguageLayout() throws {
        // Mandarin "你好！" after third-tone sandhi. Both parts of each
        // syllable carry the same tone. The entire utterance is Mandarin.
        let input = try PrimeTTS.Input(phones: "ㄋㄧ2ㄏㄠ3!")
        XCTAssertEqual(input.x, [0,10,0,38,0,14,0,31,0,83,0])
        XCTAssertEqual(input.tone, [0,2,0,2,0,3,0,3,0,0,0])
        XCTAssertEqual(input.lang, [Int64](repeating: 0, count: input.x.count))
        XCTAssertThrowsError(try PrimeTTS.Input(phones: "ㄅ"))
        XCTAssertThrowsError(try PrimeTTS.Input(phones: "ㄧ6"))
        XCTAssertThrowsError(try PrimeTTS.Input(phones: "?!"))
        XCTAssertThrowsError(try PrimeTTS.Input(phones: "ㄧ1ABC"))
    }

    func testApicalSyllablesAndNeutralTone() throws {
        // zh/ch/sh/r and z/c/s have no extra vowel in standard Zhuyin.
        let input = try PrimeTTS.Input(phones: "ㄕ4ㄗ3ㄒㄩㄝ2ㄉㄜ5")
        XCTAssertEqual(input.x, [0,20,0,22,0,17,0,40,0,28,0,8,0,27,0])
        XCTAssertEqual(input.tone, [0,4,0,3,0,2,0,2,0,2,0,5,0,5,0])
    }

    func testPhrasingPreservesWholeReadings() throws {
        let text = "今天好嗎？我剛剛去臺北車站買了便當，回家的時候又去公園走了一圈。"
        let lines = try PrimeTTS.prepare(text, language: "zh-TW")
        XCTAssertTrue(lines.count >= 2)
        XCTAssertTrue(lines.first?.text.hasSuffix("?") == true)
        XCTAssertEqual(lines.map(\.text).joined().filter(\.isHan), text.filter(\.isHan))
        for line in lines {
            XCTAssertEqual(line.input.x.count, line.input.tone.count)
            XCTAssertLessThanOrEqual(line.input.x.count, 257)
        }
    }

    func testResamplingMaintainsDurationAndDC() throws {
        for n in [1, 2, 3, 17, 16_000] {
            let input = [Float](repeating: 0.25, count: n)
            let output = input.withUnsafeBufferPointer(PrimeTTS.resample)
            XCTAssertEqual(output.count, (3*n + 1)/2)
            XCTAssertTrue(output.allSatisfy { abs(Int($0) - 8192) <= 1 })
        }
    }

    func testLongInputRespectsBoundedTensors() throws {
        let text = String(repeating: "臺灣銀行歡迎你", count: 22)
        let phrases = try PrimeTTS.prepare(text, language: "zh-TW")
        XCTAssertGreaterThan(phrases.count, 4)
        XCTAssertLessThanOrEqual(try XCTUnwrap(phrases.first).text.count, 16)
        XCTAssertEqual(phrases.map(\.text).joined(), text)
        for phrase in phrases {
            XCTAssertEqual(phrase.input.lang.count, phrase.input.x.count)
            XCTAssertLessThanOrEqual(phrase.input.x.count, 257)
        }
        XCTAssertThrowsError(try PrimeTTS.Input(phones: String(repeating: "ㄓ1", count: 129)))
    }

    func testOfficialModelWithRealVoiceBaseline() async throws {
        guard PrimeTTS.isInstalled else { throw XCTSkip("PrimeTTS v2.1 not bundled") }
        let text = "您好，歡迎來到臺灣。今天想和我一起去散散步嗎？"
        let dna = VoiceDNA(identity: "prime-test", personality: .init(tone: .warm, neuralVoice: 0), genome: nil)
        for voice in [PrimeTTS.shared as any SpeechSynthesizing, NeuralVoice.shared as any SpeechSynthesizing] {
            await PrimeTTS.shared.unloadNow()
            await NeuralVoice.shared.unloadNow()
            for run in ["cold", "warm"] {
                let startBytes = MemoryGovernor.shared.snapshot().physicalFootprintBytes
                let memory = Task.detached(priority: .utility) {
                    var peak = startBytes
                    while !Task.isCancelled {
                        peak = max(peak, MemoryGovernor.shared.snapshot().physicalFootprintBytes)
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                    return peak
                }
                defer { memory.cancel() }
                let start = ProcessInfo.processInfo.systemUptime
                var first: Double?
                var audio = 0.0
                for try await chunk in voice.stream(text, language: "zh-TW", dna: dna, speed: 1, context: .init()) {
                    if first == nil { first = ProcessInfo.processInfo.systemUptime - start }
                    XCTAssertTrue(chunk.samples.contains { $0.magnitude > 100 })
                    if voice is PrimeTTS {
                        XCTAssertEqual(chunk.provider, .primeTTS)
                        XCTAssertTrue(chunk.frames.isEmpty)
                    }
                    audio += chunk.duration
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                memory.cancel()
                let peak = await memory.value
                XCTAssertGreaterThan(audio, 0.5)
                let ttfa = try XCTUnwrap(first)
                print("tts=\(type(of: voice)) pass=\(run) ttfa_ms=\(ttfa * 1000) rtf=\(elapsed/audio) sampled_peak_footprint_delta_bytes=\(peak - startBytes)")
            }
        }
        await NeuralVoice.shared.unloadNow()
    }
}
