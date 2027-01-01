import XCTest
@testable import Veloxity

/// The same words, said for different reasons. Rendered audio is opt-in:
/// TEST_RUNNER_COMPANION_DELIVERY=<folder name>; measure it with
/// Scripts/Companion/measure_delivery.py.
@MainActor final class CompanionDeliveryTests: XCTestCase {
    struct Feeling { let name: String; let emotion: CompanionEmotion?; let face: String; let intensity: Float; let purpose: String? }
    static let feelings: [Feeling] = [
        .init(name: "plain", emotion: nil, face: "calm", intensity: 0.3, purpose: nil),
        .init(name: "excited", emotion: .excitement, face: "excited", intensity: 0.8, purpose: "celebration"),
        .init(name: "playful", emotion: .playful, face: "amused", intensity: 0.65, purpose: "joke"),
        .init(name: "sad", emotion: .sadness, face: "sad", intensity: 0.7, purpose: nil),
        .init(name: "annoyed", emotion: .displeasure, face: "concerned", intensity: 0.7, purpose: "denial"),
        .init(name: "tired", emotion: .fatigue, face: "calm", intensity: 0.6, purpose: nil)]
    static let lines = [("en", "You left the door open again, and I waited the whole time."), ("zh", "你又忘了關門，我一直在等你回來。"),
                        ("en2", "So that was the plan, and it is already half past nine."), ("zh2", "原來是這樣，那我們現在就出發吧。")]

    static func context(_ feeling: Feeling) -> SpeechContext {
        let motion = MotionContext()
        let state = EmotionToEffectMapper.target(feeling.emotion, strength: feeling.intensity, context: motion, affinity: 0)
        var context = SpeechContext()
        context.avatar = true
        context.identity = "companion.lumine"
        context.emotion = feeling.emotion?.vocalStyle.rawValue ?? feeling.face
        context.intensity = feeling.intensity
        context.vocal = .init(emotion: feeling.emotion?.rawValue ?? feeling.face, intent: feeling.purpose, valence: state.valence,
                              arousal: 2 * state.arousal - 1, confidence: 0.8, salience: 0.6, affection: 0, direct: false,
                              interaction: 0, style: motion.style.rawValue, noEffect: true)
        return context
    }
    static var dna: VoiceDNA { VoiceDNA(identity: "companion.lumine", personality: nil, genome: nil) }

    func testRenderFeelings() async throws {
        guard let name = ProcessInfo.processInfo.environment["COMPANION_DELIVERY"], !name.isEmpty else { throw XCTSkip("Audio export is opt-in") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Delivery/" + name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (code, text) in Self.lines {
            for feeling in Self.feelings {
                var pcm: [Int16] = []
                let language = code.hasPrefix("en") ? "en-US" : "zh-TW"
                for try await chunk in ExpressiveVoice.shared.stream(text, language: language, dna: Self.dna, speed: 1, context: Self.context(feeling)) {
                    if pcm.isEmpty { print("DELIVERY", code, feeling.name, "provider", chunk.provider, "style", chunk.prosody.emotion, "rate", chunk.prosody.rate) }
                    pcm += chunk.samples
                }
                try pcm.withUnsafeBytes { Data($0) }.write(to: folder.appendingPathComponent("\(code)-\(feeling.name).s16"))
            }
        }
    }
}
