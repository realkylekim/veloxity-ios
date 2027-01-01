import Foundation
import XCTest
@testable import Veloxity

/// Signal-processing fixtures exercise timing and abstention, not the accuracy
/// of emotion labels on actual speakers.
final class AcousticEmotionTests: XCTestCase {
    private func syllables(rising: Bool) -> [Float] {
        var phase = 0.0
        return (0..<16_000).map { index in
            let t = Double(index) / 16_000
            let frequency = rising ? 145 + 85*t : 230 - 85*t
            phase += frequency * 2 * .pi / 16_000
            return Float((0.14 + 0.09 * sin(6 * .pi * t)) * sin(phase))
        }
    }

    func testStressAndPauseOffsetsSurviveRollingWindow() throws {
        let stream = AudioIntelligence(modelURL: nil, enableSoundEvents: false)
        stream.ingest([Float](repeating: 0, count: 16_000 * 5))
        let rise = stream.ingest(syllables(rising: true))
        XCTAssertGreaterThan(rise.pitchSlopeSemitonesPerSecond, 2)
        XCTAssertGreaterThan(try XCTUnwrap(rise.stressTimes.first), 5)
        stream.ingest([Float](repeating: 0, count: 6_400))
        let fall = stream.ingest(syllables(rising: false))
        XCTAssertLessThan(fall.pitchSlopeSemitonesPerSecond, -2)
        XCTAssertEqual(fall.stressTimes.count, fall.stressCount)
        XCTAssertEqual(fall.stressTimes.sorted(), fall.stressTimes)
        XCTAssertEqual(fall.pauseDurations.count, 1)
        XCTAssertEqual(try XCTUnwrap(fall.pauseDurations.first), 0.4, accuracy: 0.07)
        let late = stream.ingest([Float](repeating: 0, count: 36_000))
        XCTAssertLessThan(late.confidence, fall.confidence)
        let expired = stream.ingest([Float](repeating: 0, count: 16_000))
        XCTAssertEqual(expired.emotion, .unknown)
        XCTAssertTrue(expired.stressTimes.isEmpty)
        XCTAssertTrue(expired.pauseDurations.isEmpty)
        XCTAssertEqual(expired.tempo, 0)
        XCTAssertEqual(expired.pitchSlopeSemitonesPerSecond, 0)
    }

    func testTimingUpdatesWithoutReinforcingUncertainTranscript() {
        let stream = AudioIntelligence(modelURL: nil, enableSoundEvents: false)
        let plain = stream.ingest(syllables(rising: true) + syllables(rising: false))
        let text = "我很開心"
        func timing(_ confidence: Float) -> SpeechTiming {
            SpeechTiming(language: "zh-Hant", words: [
                .init(text: "我", start: 0.3, end: 0.5, confidence: confidence),
                .init(text: "很", start: 0.5, end: 0.7, confidence: confidence),
                .init(text: "開心", start: 0.9, end: 1.3, confidence: confidence)
            ])
        }
        let weak = stream.snapshot(transcript: text, timing: timing(0.15))
        XCTAssertEqual(weak.wordRate, 3, accuracy: 0.001)
        XCTAssertEqual(weak.language, "zh-Hant")
        XCTAssertEqual(weak.valence, plain.valence)
        let strong = stream.snapshot(transcript: text, timing: timing(0.90))
        XCTAssertGreaterThan(strong.valence, weak.valence)
        XCTAssertEqual(strong, stream.snapshot(transcript: text, timing: timing(0.90)))
        XCTAssertFalse(strong.usedModel)
        XCTAssertEqual(strong.confidence, weak.confidence)
    }

    func testWordClockAndClassifierAmbiguity() throws {
        let words = WhisperStream.aligned([
            .init(text: "hello", start: -0.02, end: 0.25, confidence: 0.8),
            .init(text: "世界", start: 0.25, end: 0.85, confidence: 0.4),
            .init(text: "padding", start: 0.66, end: 0.9, confidence: 0.9),
            .init(text: "invalid", start: .nan, end: 0.8, confidence: 0.9)
        ], base: 1.5, duration: 0.5)
        XCTAssertEqual(words.map(\.text), ["hello", "世界"])
        XCTAssertEqual(words.first?.start, 1.5)
        XCTAssertEqual(words.last?.end, 2)
        let timing = SpeechTiming(words: words)
        XCTAssertEqual(try XCTUnwrap(timing.confidence), 0.60, accuracy: 0.001)
        XCTAssertEqual(SpeechEmotionModel.fusionWeight([.happy: 0.51, .sad: 0.49]), 0)
        XCTAssertGreaterThan(SpeechEmotionModel.fusionWeight([.happy: 0.85, .sad: 0.15]), 0.7)
    }

    func testBundledCoreMLMatchesReferenceAndRejectsInvalidInput() throws {
        let url = try XCTUnwrap(ModelFiles.shared.url("WhisperAffect.mlmodelc"))
        let model = try XCTUnwrap(SpeechEmotionModel.cached(at: url))
        XCTAssertTrue(model.isEmoDB)
        XCTAssertTrue(model === SpeechEmotionModel.cached(at: url))
        let up = syllables(rising: true)
        let down = syllables(rising: false)
        let input = up + down + up
        XCTAssertNil(model.predict(Array(repeating: 0, count: 48_000)))
        XCTAssertNil(model.predict([.nan] + up))
        XCTAssertNil(model.predict(input + [0]))
        // Synthetic numerical fixture from the pinned FP32 network. The pitch
        // sweeps have no emotion and must not be used as accuracy labels.
        let result = try XCTUnwrap(model.predict(input))
        XCTAssertEqual(result.values.reduce(0, +), 1, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(result[.sad]), 0.99954, accuracy: 0.03)
    }

    func testActedSpeechModelDoesNotInventEvidence() throws {
        XCTAssertNil(SpeechEmotionModel.emoDBWeights([0, 1, 0, 0, 0, 0, 0]))
        XCTAssertNil(SpeechEmotionModel.emoDBWeights([0, 0, 1, 0, 0, 0, 0]))
        XCTAssertNil(SpeechEmotionModel.emoDBWeights([0, 0, 0, .nan, 0, 0, 1]))
        XCTAssertNil(SpeechEmotionModel.emoDBWeights([0.8, 0.1, 0, 0.5, 0, 0, 0]))
        let weights = try XCTUnwrap(SpeechEmotionModel.emoDBWeights([0.88, 0.05, 0.05, 0, 0, 0.02, 0]))
        XCTAssertEqual(SpeechEmotionModel.compatibleMix(weights, evidence: [.angry: 0.05, .neutral: 0.95]), 0)
        let mix = SpeechEmotionModel.compatibleMix(weights, evidence: [.angry: 0.50, .neutral: 0.50])
        XCTAssertGreaterThan(mix, 0)
        XCTAssertLessThan(mix, 0.17)
    }
}
