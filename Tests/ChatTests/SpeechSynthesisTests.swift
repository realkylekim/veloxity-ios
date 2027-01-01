import AVFoundation
import XCTest
@testable import Veloxity

final class SpeechSynthesisTests: XCTestCase {
    private let signature = VoiceDNA(identity: "companion-v1", personality: .init(neuralVoice: 1), genome: nil)

    func testVoiceIdentitySurvivesExpressionAndScriptSwitch() {
        for tone in DotPersonality.Tone.allCases {
            let speaker = VoiceDNA(identity: "companion-v1", personality: .init(tone: tone, neuralVoice: 1), genome: nil)
            XCTAssertEqual(speaker.style("zh-TW"), "zm_010")
            XCTAssertEqual(speaker.style("en-US"), "am_michael")
            XCTAssertNil(speaker.style("ja-JP"))
            XCTAssertEqual(speaker.signature, signature.signature)
        }
        let auto = VoiceDNA(identity: "reader", personality: nil, genome: nil)
        let restored = VoiceDNA(identity: "reader", personality: .init(neuralVoice: 42), genome: nil)
        XCTAssertEqual(auto.pair, restored.pair)
    }

    private func plan(_ context: SpeechContext, _ text: String = "We're here.", speed: Float = 1) -> SpeechProsody {
        SpeechProsody(text: text, dna: signature, speed: speed, context: context, final: true)
    }

    func testEmotionConfidenceContextAndIntentAffectDelivery() {
        var observed = AudioIntelligenceContext.unknown
        observed.speechDuration = 2
        observed.emotion = .fearful
        observed.arousal = 0.9
        observed.confidence = 0.12
        XCTAssertEqual(plan(.init(audio: observed)).rate, plan(.init()).rate)
        observed.confidence = 0.5
        let calm = plan(.init(audio: observed))
        let excited = plan(.init(emotion: "excited", intensity: 1, intent: .celebration))
        XCTAssertEqual(calm.intent, .reassurance)
        XCTAssertLessThan(calm.rate, excited.rate)
        XCTAssertLessThan(calm.gain, excited.gain)
        XCTAssertGreaterThan(calm.pause, excited.pause)
        XCTAssertEqual(plan(.init(userText: "有點擔心")).intent, .reassurance)
        XCTAssertEqual(plan(.init(), "Ready?").intent, .question)
        XCTAssertEqual(plan(.init(userText: "Explain that.")).intent, .explanation)
        XCTAssertTrue(plan(.init(intensity: .nan), speed: .infinity).rate.isFinite)
        XCTAssertTrue((0.68...1.45).contains(plan(.init(), speed: -100).rate))
    }

    func testModelAlignmentAfterSilenceTrimAndEdgeRamps() throws {
        let raw = [Int16](repeating: 0, count: 600) + [Int16](repeating: 5500, count: 1200) +
            [Int16](repeating: 0, count: 600)
        let chunk = try XCTUnwrap(SpeechChunk(text: "A", language: "en-US", approximate: false,
            prosody: plan(.init(pauseOverride: 0.1)), waveform: raw, tokens: ["","A",""], durations: [1,2,1]))
        XCTAssertEqual(chunk.frames, [288, 1200, 600, 1800])
        XCTAssertEqual(chunk.frames.reduce(0,+), Int64(chunk.samples.count))
        XCTAssertEqual(chunk.phones.count, chunk.frames.count)
        XCTAssertEqual(chunk.duration, Double(chunk.samples.count) / 24000, accuracy: 0.00001)
        let unaligned = try XCTUnwrap(SpeechChunk(text: "A", language: "en-US", approximate: true,
            prosody: plan(.init()), waveform: Array(raw[600..<1800]), tokens: ["A"], durations: [Int64.max]))
        XCTAssertTrue(unaligned.frames.isEmpty)
        XCTAssertTrue(unaligned.phones.isEmpty)
        XCTAssertEqual(unaligned.samples.first, 0)
        XCTAssertEqual(unaligned.samples[1199], 0)
        XCTAssertGreaterThan(unaligned.samples[600], 0)
        XCTAssertNil(SpeechChunk(text: "A", language: "en-US", approximate: false,
            prosody: plan(.init()), waveform: [0, 0], tokens: [], durations: []))
    }

    func testShortMandarinDoesNotExposeRecoveryPadding() async throws {
        // Release the model and G2PW before XCTest exits. The idle timer
        // normally outlives this test host and cannot drain after exit().
        addTeardownBlock { await NeuralVoice.shared.unloadNow() }
        var received = 0
        for try await chunk in NeuralVoice.shared.stream("好", language: "zh-TW", dna: signature) {
            received += 1
            XCTAssertFalse(chunk.samples.isEmpty)
            XCTAssertFalse(chunk.phones.contains(" "))
            XCTAssertGreaterThan(chunk.duration, 0.07)
            XCTAssertLessThan(chunk.duration, 1.5)
            XCTAssertEqual(chunk.frames.reduce(0, +), Int64(chunk.samples.count))
        }
        XCTAssertEqual(received, 1)
    }

    private struct EmptyProvider: SpeechSynthesizing {
        func stream(_ text: String, language: String, dna: VoiceDNA, speed: Float,
                    context: SpeechContext) -> AsyncThrowingStream<SpeechChunk, Error> {
            AsyncThrowingStream { $0.finish(throwing: NeuralVoice.Failure.unavailable) }
        }
    }

    @MainActor func testProviderFailureAdvancesQueueAndCancelInvalidatesWork() async {
        let playback = VoicePlayback(provider: EmptyProvider())
        let line = AVSpeechUtterance(string: "Now.")
        let cancelled = AVSpeechUtterance(string: "Stop.")
        var unavailable = 0
        var ended = [ObjectIdentifier]()
        playback.onUnavailable = { unavailable += 1 }
        playback.onEnd = { ended.append($0) }
        playback.append(.init(line: cancelled, language: "en-US", dna: signature, speed: 1))
        playback.cancel()
        playback.append(.init(line: line, language: "en-US", dna: signature, speed: 1))
        for _ in 0..<100 where !playback.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(unavailable, 1)
        XCTAssertEqual(ended, [ObjectIdentifier(line)])
        XCTAssertTrue(playback.isEmpty)
        XCTAssertFalse(playback.audible)
    }
}
