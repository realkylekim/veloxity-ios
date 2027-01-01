import Foundation

/// A pair of independently recorded speakers with a stable character signature.
/// Changing languages switches banks, never a character's selected pair.
struct VoiceDNA: Sendable {
    let pair: Int
    let rate: Float
    let pause: Double
    // Retain checkpoint units while using a normalized expression level for delivery.
    let emphasis: Float
    var expressivity: Float { emphasis / 0.052 }
    let signature: Int
    let tone: String

    init(identity: String, personality: DotPersonality?, genome: DotGenome?) {
        let hash = Self.hash(identity)
        signature = hash
        pair = personality?.neuralVoice.flatMap { (0...1).contains($0) ? $0 : nil } ?? (identity.hasPrefix("companion.") ? 0 : hash % 2)
        let pace = Float(genome?[8] ?? 50) / 100
        let style = personality?.tone ?? .balanced
        tone = style.rawValue
        let offset: Float
        switch style {
        case .calm: offset = -0.06
        case .warm: offset = -0.03
        case .playful: offset = 0.05
        case .precise: offset = -0.04
        case .curious: offset = 0.02
        case .direct: offset = 0.04
        case .balanced: offset = 0
        }
        rate = 0.94 + pace * 0.12 + offset
        pause = 0.205 - 0.09 * Double(pace) - Double(offset) * 0.5
        emphasis = Float(min(4, max(0, personality?.expressivity ?? 2))) * 0.013
    }

    static func hash(_ identity: String) -> Int {
        identity.utf8.reduce(0) { ($0 * 31 + Int($1)) % 65521 }
    }

    func style(_ language: String) -> String? {
        if language.hasPrefix("zh") { return pair == 0 ? "zf_001" : "zm_010" }
        if language.hasPrefix("en") { return pair == 0 ? "af_heart" : "am_michael" }
        return nil
    }
}

struct SpeechContext: Sendable {
    enum Intent: Sendable { case conversation, explanation, question, reassurance, celebration, reading, preview }
    var emotion: String?
    var intensity: Float = 0.6
    var intent: Intent = .conversation
    var identity = ""
    var userText = ""
    var audio: AudioIntelligenceContext = .unknown
    var pauseOverride: TimeInterval?
    var quality: SpeechQuality?
    var relationship: Float = 0
    var emphasis: [String] = []
    var monitoring = false
    var generating = false
    var avatar = false
    var finalPhrase = true
    var continuity = SpeechContinuity()
    // Copying this context into queued segments preserves the first heard
    // speaker for the response, without retaining a choice across turns.
    var taiwanRoute: TaiwanVoiceRoute?
    var containsOtherLanguages = false
    // The utterance plan is immutable after dispatch. Every provider and the
    // visible performance consume the same score, including fallback before PCM.
    var vocal: ContextualVocalExpressionPlanner.Input?
    var deliveryPlan: ProsodyIntelligenceEngine.Plan?
    var delivery: ContextualVocalExpressionPlanner.Timeline? { deliveryPlan?.expression }
}

/// Kokoro takes a speaker embedding, punctuation/stress in the input IDs and
/// one speed per phrase. Dynamics and silence are applied to the actual PCM.
struct SpeechProsody: Sendable {
    var rate: Float
    let gain: Float
    var pause: Double
    let intent: SpeechContext.Intent
    let emotion: String
    var intensity: Float?
    var breath: Float?

    init(plan: ProsodyIntelligenceEngine.Plan, terminal: Bool) {
        rate = plan.rate
        gain = 1
        pause = terminal ? plan.pause : 0
        intent = plan.intent
        emotion = plan.style.rawValue
        intensity = plan.intensity
        breath = plan.breath
    }

    init(text: String, dna: VoiceDNA, speed: Float, context: SpeechContext, final: Bool) {
        if context.avatar, let plan = context.deliveryPlan, plan.expression != nil {
            self.init(plan: plan, terminal: final)
            return
        }
        self.init(legacyText: text, dna: dna, speed: speed, context: context, final: final)
    }

    private init(legacyText text: String, dna: VoiceDNA, speed: Float, context: SpeechContext, final: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let terminal = trimmed.last ?? " "
        let question = "?？".contains(terminal)
        let emphatic = "!！".contains(terminal)
        let words = String(context.userText.suffix(384)).lowercased()
        let reply = String(trimmed.prefix(160)).lowercased()
        let audio = context.audio
        let confident = (audio.isSpeech || audio.speechDuration >= 0.1) && audio.confidence.isFinite && audio.confidence >= 0.30
        let distressed = confident && [.sad, .angry, .fearful].contains(audio.emotion)
        let cue = context.emotion?.lowercased() ?? ""
        var purpose = context.intent
        if purpose == .conversation {
            if ["sad","concerned"].contains(cue) || distressed ||
                ["擔心","難過","害怕","焦慮","worried","afraid","upset","anxious"].contains(where: words.contains) {
                purpose = .reassurance
            } else if question {
                purpose = .question
            } else if ["恭喜","太棒了","congratulations","great news"].contains(where: reply.contains) {
                purpose = .celebration
            } else if ["說明","解釋","步驟","explain","how to"].contains(where: words.contains) {
                purpose = .explanation
            }
        }
        intent = purpose
        let feeling = cue.isEmpty ? dna.tone : cue
        emotion = feeling
        let amount = (context.intensity.isFinite ? min(1, max(0, context.intensity)) : 0) * (0.35 + 0.65 * dna.expressivity)
        var pace: Float = 0
        var energy: Float = 0
        switch feeling {
        case "excited", "happy", "playful": pace = 0.12; energy = 0.12
        case "surprised", "amused": pace = 0.075; energy = 0.10
        case "sad", "concerned": pace = -0.14; energy = -0.15
        case "calm", "warm": pace = -0.065; energy = -0.065
        case "curious": pace = -0.025; energy = 0.055
        default: break
        }
        pace *= amount
        energy *= amount
        switch purpose {
        case .reassurance: pace = min(pace, -0.075); energy = min(energy, -0.06)
        case .celebration: pace += 0.055; energy += 0.055
        case .question: pace -= 0.035; energy += 0.025
        case .explanation, .reading: pace -= 0.045
        default: break
        }
        if confident && audio.arousal.isFinite && purpose != .reassurance {
            pace += Float(min(1, max(-1, audio.arousal))) * 0.035
        }
        if emphatic && purpose != .reassurance { energy += 0.07 * dna.expressivity }
        if "…—".contains(terminal) { pace -= 0.05 }
        let signature = context.identity.isEmpty ? dna.signature : VoiceDNA.hash(context.identity)
        let cadence = Float(signature % 17 - 8) * 0.002
        let userRate = speed.isFinite ? min(1.45, max(0.68, speed)) : 1
        rate = min(1.45, max(0.68, userRate * (dna.rate + cadence + pace)))
        gain = min(1.15, max(0.80, 1 + energy))
        var gap: Double
        switch terminal {
        case "…", "—": gap = 1.65
        case "?", "？": gap = 1.28
        case ".", "。", "!", "！": gap = 1
        case ":", "：", ";", "；": gap = 0.72
        case ",", "，", "、": gap = 0.48
        default: gap = final ? 0.35 : 0
        }
        if purpose == .reassurance { gap *= 1.25 }
        if final, let explicit = context.pauseOverride, explicit.isFinite, explicit > 0 {
            pause = min(2, explicit)
        } else {
            pause = dna.pause * gap / Double(rate)
        }
    }
}

struct SpeechChunk: Sendable {
    static let sampleRate = 24_000
    let text: String
    let language: String
    let approximate: Bool
    let prosody: SpeechProsody
    let samples: [Int16]
    let phones: [String]
    /// Per-token duration in output samples, including edge cuts and pauses.
    /// Empty when the model did not supply a valid alignment.
    let frames: [Int64]
    enum Provider: Sendable { case kokoro, zonos, primeTTS }
    var provider: Provider = .kokoro
    // First packet only. The model may normalize full-width punctuation
    // and pronunciation, while the subtitle preserves the spoken original.
    var caption: String? = nil
    var continuation = false
    var endsPhrase = true
    var delivery: ContextualVocalExpressionPlanner.Timeline?

    // Consecutive codec buffers share one clock. Trimming or applying edge
    // envelopes to each one independently would introduce periodic clicks.
    init(streaming pcm: [Int16], language: String, plan: ProsodyIntelligenceEngine.Plan,
         continuation: Bool, terminal: Bool) {
        self.samples = pcm
        self.language = language
        text = plan.text
        provider = .zonos
        approximate = true
        phones = []
        frames = []
        self.continuation = continuation
        endsPhrase = terminal
        delivery = plan.expression
        prosody = .init(plan: plan, terminal: terminal)
    }

    var duration: TimeInterval { Double(samples.count) / Double(Self.sampleRate) }

    init?(text: String, language: String, approximate: Bool, prosody: SpeechProsody,
          waveform: [Int16], tokens: [String], durations: [Int64],
          delivery: ContextualVocalExpressionPlanner.Timeline? = nil) {
        self.delivery = delivery
        // Remove only quiet padding. Preserve weak consonants and keep 12 ms of
        // room before the first voiced sample. Use a smooth 4 ms edge window.
        guard let first = waveform.firstIndex(where: { $0.magnitude > 32 }),
              let last = waveform.lastIndex(where: { $0.magnitude > 32 }) else { return nil }
        let start = max(0, first - 288)
        let tail = max(192, Int(Double(Self.sampleRate) * prosody.pause))
        let end = min(waveform.count, last + 1 + tail)
        let silence = max(0, last + 1 + tail - waveform.count)
        var pcm = Array(waveform[start..<end])
        let window = min(96, pcm.count / 2)
        for i in pcm.indices {
            let distance = min(i, pcm.count - 1 - i)
            var scale = prosody.gain
            if distance < window {
                let x = Float(distance) / Float(window)
                scale *= x * x * (3 - 2 * x)
            }
            pcm[i] = Int16(clamping: Int(Float(pcm[i]) * scale))
        }
        pcm.append(contentsOf: repeatElement(0, count: silence))
        self.samples = pcm
        self.text = text
        self.language = language
        self.approximate = approximate
        self.prosody = prosody

        // Both bundled graphs emit 40 Hz integer durations. Intersect their
        // sample spans with the retained waveform. Never fabricate a timeline.
        guard tokens.count == durations.count, durations.allSatisfy({ (0...3600).contains($0) }),
              durations.reduce(0, +) * 600 == waveform.count else {
            phones = []
            frames = []
            return
        }
        var position = 0
        var weights: [Int64] = []
        for length in durations {
            let next = position + Int(length) * 600
            weights.append(Int64(max(0, min(end, next) - max(start, position))))
            position = next
        }
        phones = tokens + (silence > 0 ? [""] : [])
        frames = weights + (silence > 0 ? [Int64(silence)] : [])
    }
}

protocol SpeechSynthesizing: Sendable {
    func stream(_ text: String, language: String, dna: VoiceDNA, speed: Float,
                context: SpeechContext) -> AsyncThrowingStream<SpeechChunk, Error>
}

final class TaiwanVoiceRoute: @unchecked Sendable {
    private let lock = NSLock()
    private var committed: SpeechChunk.Provider?
    var provider: SpeechChunk.Provider? { lock.withLock { committed } }
    func heard(_ next: SpeechChunk.Provider) {
        lock.withLock { if committed == nil { committed = next } }
    }

    // Exclude ordinary variants differing only in tone. A segmental
    // contrast such as hang/xing needs a real phoneme adapter. Lazily
    // indexed only on a Taiwanese Mandarin route.
    private static let variableReadings: Set<Character> = {
        guard let url = Bundle.main.url(forResource: "POLYPHONIC_CHARS", withExtension: "txt", subdirectory: "Mandarin"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var first: [Character: Substring] = [:]
        var different = Set<Character>()
        for line in text.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "\t")
            guard pair.count == 2, let c = pair[0].first else { continue }
            let base = pair[1].dropLast()
            if let other = first[c], base != other { different.insert(c) }
            else { first[c] = base }
        }
        return different
    }()

    static func requiresReading(_ source: String) -> Bool {
        source.contains { variableReadings.contains($0) }
    }

    static func select(mode: SpeechQuality, allowsZonos: Bool, primeAvailable: Bool,
                       context: SpeechContext, precise: Bool, expressive: Bool) -> SpeechChunk.Provider {
        let richDelivery = mode == .expressive || (mode == .adaptive && expressive)
        if allowsZonos && richDelivery && !precise { return .zonos }
        if primeAvailable && !context.generating && !context.containsOtherLanguages { return .primeTTS }
        if allowsZonos && !precise { return .zonos }
        return .kokoro
    }
}
