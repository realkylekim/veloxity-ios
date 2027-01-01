import CoreML
import Foundation

enum SpeechEmotion: String, CaseIterable, Sendable {
    case unknown, neutral, happy, sad, angry, fearful, surprised, calm
}

enum ParalinguisticCue: String, Sendable {
    case breath, sigh, laughter, quaver, cryingVoice, hesitation
}

/// Ephemeral evidence for a single turn. Axes/trend are signed (-1...1).
/// Confidence is a reliability weight, not a clinical or calibrated probability.
/// The categorical distribution sums to one, including abstentions.
struct AudioIntelligenceContext: Equatable, Sendable {
    static let unknown = AudioIntelligenceContext()
    var isSpeech = false
    var silence: TimeInterval = 0
    var speechDuration: TimeInterval = 0
    var recentSpeech: TimeInterval = 0
    var pitchHz = 0.0
    var pitchRangeSemitones = 0.0
    var level = 0.0
    var snrDB = 0.0
    var spectralCentroidHz = 0.0
    var highBandRatio = 0.0
    var tempo = 0.0 // stressed syllable peaks per second, not words per minute
    var stressCount = 0
    var pauseCount = 0
    var pauseFraction = 0.0
    // Stress peaks are relative to the turn's 16 kHz capture origin. The
    // five-second window excludes leading/trailing silence from its pauses.
    var stressTimes: [TimeInterval] = []
    var pauseDurations: [TimeInterval] = []
    var pitchSlopeSemitonesPerSecond = 0.0
    var wordRate = 0.0
    var recognitionConfidence: Double?
    var language: String?
    var tremor = 0.0
    var cues: Set<ParalinguisticCue> = []
    var emotion: SpeechEmotion = .unknown
    var distribution: [SpeechEmotion: Double] = [.unknown: 1]
    var confidence = 0.0
    var valence = 0.0
    var arousal = 0.0
    var dominance = 0.0
    var intensity = 0.0
    var trend = 0.0
    var usedModel = false
    var usedSoundClassifier = false
    var endpointDelay: TimeInterval = 1.5
    var shouldFinish = false

    /// Local generation only. Never interpolate ASR text or echo presumed emotions.
    var promptHint: String? {
        guard confidence >= 0.30, emotion != .unknown else { return nil }
        let energy = arousal > 0.25 ? "animated" : arousal < -0.25 ? "subdued" : "steady"
        let change = trend > 0.22 ? "rising" : trend < -0.22 ? "falling" : "stable"
        let cadence = pauseFraction > 0.22 ? "frequent pauses" : tempo > 4.5 ? "quick cadence" : "measured cadence"
        let certainty = confidence < 0.50 ? "low" : "moderate"
        return """
        Tentative voice cues (uncertain, may be wrong) include \(energy), \(change) energy and \(cadence).
        Possible \(emotion.rawValue) delivery with \(certainty) confidence.
        Prioritize the user's words. Adapt pacing subtly. Never state, diagnose or assume a feeling.
        """
    }

    var responseTone: String? {
        guard confidence >= 0.30 else { return nil }
        switch emotion {
        case .unknown, .neutral: return nil
        case .angry, .calm: return "calm"
        case .fearful, .sad: return "concerned"
        case .happy: return cues.contains(.laughter) ? "amused" : "warm"
        case .surprised: return "curious"
        }
    }

    static func endpointDelay(for transcript: String) -> TimeInterval {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let last = text.last else { return 1.50 }
        if text.hasSuffix("...") || "…—,，、:：".contains(last) { return 1.95 }
        if ".!?。！？".contains(last) { return 0.90 }
        let word = text.split(whereSeparator: \.isWhitespace).last
        let unfinished = ["uh", "um", "hmm", "and", "but", "or", "so", "if", "because", "to", "the", "erm"]
        if word.map({ unfinished.contains(String($0)) }) == true ||
            ["嗯", "呃", "那個", "就是", "然後", "可是", "如果", "因為", "所以", "但是", "還有", "えっと", "あの"].contains(where: text.hasSuffix) {
            return 1.95
        }
        return text.count >= 10 || text.split(whereSeparator: \.isWhitespace).count >= 4 ? 1.12 : 1.50
    }

    /// A final text gate after the platform's acoustic echo cancellation.
    /// Require sustained recent speech and reject partial or slightly mistranscribed echoes.
    func allowsBargeIn(transcript: String, playback: String, elapsed: TimeInterval) -> Bool {
        guard elapsed >= 0.28, recentSpeech >= 0.16, silence < 0.38, snrDB >= 8 else { return false }
        func normalized(_ text: String) -> String {
            String(text.lowercased().filter { $0.isLetter || $0.isNumber })
        }
        let heard = normalized(String(transcript.suffix(120)))
        let spoken = normalized(String(playback.suffix(800)))
        guard heard.count >= 2, !spoken.isEmpty, !spoken.contains(heard) else { return false }
        // Local edit distance to any contiguous substring of the current playback.
        let reference = Array(spoken)
        var row = Array(repeating: 0, count: reference.count + 1)
        for letter in heard {
            var diagonal = row[0]
            row[0] += 1
            for i in reference.indices {
                let old = row[i + 1]
                row[i + 1] = min(old + 1, row[i] + 1, diagonal + (reference[i] == letter ? 0 : 1))
                diagonal = old
            }
        }
        return (row.min() ?? 0) > heard.count / 4
    }

    /// ASR can change while the frame stream is idle. Recompute from the latest
    /// acoustic result so duplicate callbacks never accumulate semantic evidence.
    func contextualized(with transcript: String, timing: SpeechTiming = .init()) -> Self {
        var result = self
        result.wordRate = timing.wordRate
        result.recognitionConfidence = timing.confidence
        result.language = timing.language
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let delay = Self.endpointDelay(for: text)
        if delay > 1.5 { result.cues.insert(.hesitation) }
        // Only extend an ambiguous boundary. A marked sentence ending or
        // a single rising syllable should never cut off or stall a question.
        let thinking = pauseFraction > 0.28 || (pauseCount >= 1 && pitchSlopeSemitonesPerSecond > 5)
        result.endpointDelay = delay + (thinking && delay >= 1.12 ? 0.16 : 0)
        result.shouldFinish = text.contains { $0.isLetter || $0.isNumber } && speechDuration >= 0.10
            && !isSpeech && silence >= result.endpointDelay
        guard emotion != .unknown, let cue = Self.semanticCue(text) else { return result }
        let positive = cue == .happy || cue == .calm
        let sign = positive ? 1.0 : -1.0
        let conflict = sign * valence < -0.20
        let trust = timing.confidence.map { min(1, max(0, ($0 - 0.30) / 0.50)) } ?? 1
        guard trust > 0 else { return result }
        let blend = (usedModel ? 0.16 : 0.40) * trust
        for (label, weight) in distribution { result.distribution[label] = weight * (1 - blend) }
        result.distribution[cue, default: 0] += blend
        result.valence = valence * (1 - blend) + sign * blend
        if conflict {
            let reduced = min(0.25, result.confidence * 0.48)
            result.confidence += trust * (reduced - result.confidence)
        } else if result.distribution[cue, default: 0] > result.distribution[emotion, default: 0] + 0.05 {
            result.emotion = cue
        }
        return result
    }

    // Conservative first-person phrases. Avoid treating isolated sentiment
    // words, quotations, or unsupported languages as evidence of speaker affect.
    private static func semanticCue(_ transcript: String) -> SpeechEmotion? {
        guard !transcript.isEmpty, !transcript.contains(where: { "\"“”「」?？".contains($0) }) else { return nil }
        let text = " " + transcript.lowercased().map { $0.isLetter || $0 == "'" ? String($0) : " " }.joined() + " "
        let patterns: [(SpeechEmotion, [String])] = [
            (.happy, [" i'm happy ", " i am happy ", " i feel great ", " i'm excited ", "我很開心", "我好高興", "我很期待"]),
            (.sad, [" i'm sad ", " i feel sad ", " i'm unhappy ", "我好難過", "我很傷心", "我很失落"]),
            (.angry, [" i'm angry ", " i'm furious ", "我很生氣", "我好氣"]),
            (.fearful, [" i'm scared ", " i'm afraid ", " i feel anxious ", "我很害怕", "我好緊張"]),
            (.calm, [" i feel calm ", " i'm relaxed ", "我很放鬆", "我很平靜"])
        ]
        let matches = patterns.filter { $0.1.contains(where: text.contains) }
        return matches.count == 1 ? matches.first?.0 : nil
    }
}

/// Text-free ASR timing for the current draft. Recompute on replacement,
/// never append cumulative partials. Keep ASR reliability separate from SER.
struct SpeechTiming: Equatable, Sendable {
    private(set) var wordRate = 0.0
    private(set) var confidence: Double?
    let language: String?

    init(language: String? = nil, words: [WhisperStream.Word] = []) {
        self.language = language
        var first: TimeInterval?
        var end = 0.0, weighted = 0.0, duration = 0.0
        var count = 0
        for word in words {
            guard word.start.isFinite, word.end.isFinite, word.start >= 0,
                  word.end > word.start, (0...1).contains(word.confidence),
                  word.text.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            // Multi-byte words can share a token's time span. Don't count
            // overlapping duration twice when calculating decoder reliability.
            let seconds = word.end - max(end, word.start)
            guard seconds > 0 else { continue }
            first = first ?? word.start
            weighted += Double(word.confidence) * seconds
            duration += seconds
            end = word.end
            count += 1
        }
        if duration > 0 { confidence = weighted / duration }
        if let first, count >= 2, end - first >= 0.4 {
            wordRate = Double(count) / (end - first)
        }
    }
}

/// A sound event can originate from another speaker or a nearby device.
/// Let it reinforce compatible evidence only. It cannot start VAD, assign
/// a mood, change the winning label, or raise response confidence.
struct SpeechSoundEvent: Sendable {
    let cue: ParalinguisticCue
    let confidence: Double
    let endTime: TimeInterval

    static func cue(for identifier: String) -> ParalinguisticCue? {
        switch identifier {
        case "laughter", "laughing", "giggle", "giggling", "chuckle", "chuckling": return .laughter
        case "sigh", "sighing": return .sigh
        case "breathing", "breath", "inhaling", "exhaling": return .breath
        case "crying", "sobbing", "crying_or_sobbing", "crying_sobbing": return .cryingVoice
        default: return nil
        }
    }

    func reinforce(_ audio: inout AudioIntelligenceContext, now: TimeInterval) {
        guard (0.75...1).contains(confidence), (0...1.5).contains(now - endTime),
              audio.emotion != .unknown, audio.confidence >= 0.30, audio.silence < 1.5,
              audio.speechDuration >= 0.5 else { return }
        let confirmed = audio.cues.contains(cue)
        let sign: Double
        switch cue {
        case .laughter: sign = 1
        case .sigh, .cryingVoice: sign = -1
        case .breath: sign = 0
        default: return
        }
        audio.usedSoundClassifier = true
        audio.cues.insert(cue)
        // An uncorroborated event is only a cue. Do not amplify discrepancies.
        if confirmed, sign * audio.valence > 0 {
            audio.valence += (sign - audio.valence) * confidence * 0.05
        }
    }
}

/// A calibrated local classifier can supersede the bundled EmoDB encoder.
/// Both take 16 kHz mono Float32[1,48000] PCM with right zero padding.
final class SpeechEmotionModel {
    static let sampleCount = 48_000
    static var bundledURL: URL? {
        Bundle.main.url(forResource: "SpeechEmotion", withExtension: "mlmodelc")
            ?? ModelFiles.shared.url("WhisperAffect.mlmodelc")
    }
    // Only immutable weights are shared. PCM, smoothing and confidence
    // belong to the current turn. In-flight predictions hold a strong reference.
    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var slot: (URL, SpeechEmotionModel)?
        init() {
            MemoryGovernor.shared.registerResponder(name: "SpeechEmotion", priority: .asr) { [weak self] tier, _ in
                guard tier >= .warning, let self else { return }
                self.lock.withLock { self.slot = nil }
            }
        }
        func resolve(_ url: URL) -> SpeechEmotionModel? {
            lock.withLock {
                if let slot, slot.0 == url { return slot.1 }
                guard let model = SpeechEmotionModel(url: url) else { return nil }
                slot = (url, model)
                return model
            }
        }
    }
    private static let cache = Cache()
    static func cached(at url: URL) -> SpeechEmotionModel? { cache.resolve(url) }
    private let inferenceLock = NSLock()
    private let model: MLModel
    let isEmoDB: Bool
    let calibration: SpeechConfidenceCalibration?

    init?(url: URL) {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        guard url.isFileURL, url.pathExtension == "mlmodelc",
              let model = try? MLModel(contentsOf: url, configuration: configuration) else { return nil }
        let description = model.modelDescription
        guard description.inputDescriptionsByName.count == 1,
              let input = description.inputDescriptionsByName["waveform"],
              input.type == .multiArray, let array = input.multiArrayConstraint,
              array.dataType == .float32, array.shape.map(\.intValue) == [1, Self.sampleCount] else { return nil }
        let outputs = description.outputDescriptionsByName
        if let output = outputs["probabilities"], output.type == .dictionary,
           output.dictionaryConstraint?.keyType == .string {
            isEmoDB = false
        } else if url.lastPathComponent == "WhisperAffect.mlmodelc",
                  let scores = outputs["scores"]?.multiArrayConstraint,
                  scores.dataType == .float32, scores.shape.map(\.intValue) == [1, 7] {
            isEmoDB = true
        } else { return nil }
        self.model = model
        let metadata = description.metadata[.creatorDefinedKey] as? [String: String]
        calibration = metadata?["ser.reliability.v1"].flatMap(SpeechConfidenceCalibration.init)
    }

    func predict(_ samples: [Float]) -> [SpeechEmotion: Double]? {
        inferenceLock.lock()
        defer { inferenceLock.unlock() }
        guard !samples.isEmpty, samples.count <= Self.sampleCount, samples.allSatisfy({ (-1...1).contains($0) }),
              samples.contains(where: { abs($0) > 0.001 }),
              let input = try? MLMultiArray(shape: [1, NSNumber(value: Self.sampleCount)], dataType: .float32)
        else { return nil }
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            buffer.update(repeating: 0)
            _ = buffer.update(from: samples)
        }
        guard let features = try? MLDictionaryFeatureProvider(dictionary: ["waveform": MLFeatureValue(multiArray: input)]),
              let output = try? model.prediction(from: features) else { return nil }
        if isEmoDB {
            guard let scores = output.featureValue(for: "scores")?.multiArrayValue, scores.count == 7 else { return nil }
            return Self.emoDBWeights((0..<7).map { scores[$0].doubleValue })
        }
        guard let value = output.featureValue(for: "probabilities"), value.type == .dictionary else { return nil }
        return Self.validated(value.dictionaryValue)
    }

    /// Label order is pinned to the checkpoint in WhisperAffect-NOTICE.
    /// Abstain on boredom or disgust rather than inferring sadness or anger.
    static func emoDBWeights(_ scores: [Double]) -> [SpeechEmotion: Double]? {
        guard scores.count == 7, scores.allSatisfy({ (0...1).contains($0) }),
              abs(scores.reduce(0, +) - 1) <= 0.001, scores[1] + scores[2] < 0.20 else { return nil }
        let weights: [SpeechEmotion: Double] = [
            .angry: scores[0], .fearful: scores[3], .happy: scores[4], .sad: scores[5], .neutral: scores[6]
        ]
        let total = weights.values.reduce(0, +)
        return weights.mapValues { $0 / total }
    }

    /// Acted German training speech can yield very sharp scores on unrelated
    /// languages and even synthetic audio. Let it reinforce prosody only.
    static func compatibleMix(_ weights: [SpeechEmotion: Double], evidence: [SpeechEmotion: Double]) -> Double {
        guard let best = weights.max(by: { $0.value < $1.value }), let support = evidence[best.key],
              let peak = evidence.values.max(), peak > 0 else { return 0 }
        let agreement = max(0, min(1, (support / peak - 0.20) / 0.60))
        return 0.20 * fusionWeight(weights) * agreement
    }

    /// An indecisive classifier should not displace more reliable acoustics.
    /// This is a mixing weight, separate from the optional calibration curve.
    static func fusionWeight(_ distribution: [SpeechEmotion: Double]) -> Double {
        let sorted = distribution.values.sorted(by: >)
        guard sorted.count >= 2 else { return 0 }
        let gap = sorted[0] - sorted[1]
        return 0.82 * max(0, min(1, (gap - 0.04) / 0.36))
    }

    static func validated(_ values: [AnyHashable: NSNumber]) -> [SpeechEmotion: Double]? {
        guard values.count >= 2 else { return nil }
        var weights: [SpeechEmotion: Double] = [:]
        for (key, value) in values {
            guard let name = key as? String, let label = SpeechEmotion(rawValue: name), label != .unknown,
                  value.doubleValue.isFinite, (0...1).contains(value.doubleValue) else { return nil }
            weights[label] = value.doubleValue
        }
        let total = weights.values.reduce(0, +)
        guard abs(total - 1) <= 0.001 else { return nil }
        return weights.mapValues { $0 / total }
    }
}


/// Optional held-out reliability curve, packaged alongside the model that
/// produced it. JSON pairs [raw fusion score, observed top-label accuracy]
/// must be monotone and span the unit domain. Never infer a curve from a
/// single conversation or ship synthetic calibration data.
struct SpeechConfidenceCalibration {
    private let knots: [[Double]]

    init?(_ json: String) {
        guard json.utf8.count < 8_192,
              let points = try? JSONDecoder().decode([[Double]].self, from: Data(json.utf8)),
              points.count >= 2,
              points.allSatisfy({ $0.count == 2 && $0.allSatisfy { (0...1).contains($0) } }),
              points.first?[0] == 0, points.last?[0] == 1 else { return nil }
        for (a, b) in zip(points, points.dropFirst()) where a[0] >= b[0] || a[1] > b[1] { return nil }
        knots = points
    }

    func adjusted(_ score: Double) -> Double {
        for (a, b) in zip(knots, knots.dropFirst()) where score <= b[0] {
            let fraction = max(0, score - a[0]) / (b[0] - a[0])
            return a[1] + fraction * (b[1] - a[1])
        }
        return knots.last?[1] ?? score
    }
}
