import AVFoundation

/// Use the spellings of explicitly saved terms as local decoder context.
/// Keep readings out of the prompt. Whisper needs orthography, not IPA.
enum VoiceVocabulary {
    static func prompt(name: String? = nil) -> String {
        let words = ["zh", "en"].flatMap { SpeechFrontend.pronunciations(language: $0).keys }
            .filter { !$0.contains(where: \.isNewline) && $0.count <= 40 }
        let terms = Set(words).sorted()
        return String(([name].compactMap { $0 } + terms).joined(separator: ", ").prefix(120))
    }
}

/// One ordered queue per tap. The tap owns its buffer only until it returns.
/// Conversion, analysis, speech requests and finalization all run off the tap.
final class VoiceTurnInput: @unchecked Sendable {
    private let queue = DispatchQueue(label: "si.veloxity.voice.frames", qos: .userInitiated)
    private let apple: VoiceAudioInput?
    private let whisper: WhisperStream?
    private let converter: WhisperStream.Input
    private let capacity = DispatchSemaphore(value: 128)
    private let onFailure: @Sendable () -> Void
    let analysis: AudioIntelligence

    init?(format: AVAudioFormat, apple: VoiceAudioInput?, whisper: WhisperStream?,
          onFailure: (@Sendable () -> Void)? = nil) {
        let failure: @Sendable () -> Void = onFailure ?? { whisper?.fail(.invalidAudio) }
        self.onFailure = failure
        let analysis = AudioIntelligence()
        guard let converter = WhisperStream.Input(format: format, onSamples: { samples in
            analysis.ingest(samples)
            whisper?.append(samples)
        }, onFailure: failure) else { return nil }
        self.analysis = analysis
        self.converter = converter
        self.apple = apple
        self.whisper = whisper
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        // Never block the audio thread or send a transcript with dropped words.
        guard capacity.wait(timeout: .now()) == .success else { onFailure(); return }
        guard let copy = buffer.copy() as? AVAudioPCMBuffer else {
            capacity.signal()
            onFailure()
            return
        }
        queue.async { [weak self, capacity] in
            defer { capacity.signal() }
            guard let self else { return }
            converter.append(copy)
            apple?.append(copy)
        }
    }

    /// Remove the tap first. Flush all accepted audio before asking for the final text.
    func finish() {
        queue.async { [weak self] in
            guard let self else { return }
            converter.finish()
            whisper?.finish()
            apple?.finish()
        }
    }
}

/// Some recognizers emit a partial after the speaker has already paused.
/// Associate the words with recent voiced frames instead of testing only the
/// silent frame at the time of the callback. Never use level alone to interrupt.
struct VoiceInterruption {
    private(set) var playback = ""
    private var evidence: (audio: AudioIntelligenceContext, time: TimeInterval)?
    var partial = "" {
        didSet { if partial != oldValue { rejected = false } }
    }
    private var rejected = false

    mutating func playing(_ text: String) {
        playback = String((playback + " " + text).suffix(800))
    }

    mutating func observe(_ audio: AudioIntelligenceContext, at time: TimeInterval) {
        if audio.recentSpeech >= 0.16, audio.silence < 0.38, audio.snrDB >= 8 {
            evidence = (audio, time)
        }
    }

    mutating func allowsInterruption(echoCancelled: Bool, elapsed: TimeInterval, at time: TimeInterval) -> Bool {
        guard !rejected, echoCancelled, let evidence, time - evidence.time <= 2.5,
              partial.contains(where: { $0.isLetter || $0.isNumber }) else { return false }
        // Generation may still be preparing its first audible chunk.
        if playback.isEmpty { return true }
        guard elapsed >= 0.28 else { return false }
        rejected = !evidence.audio.allowsBargeIn(transcript: partial, playback: playback, elapsed: elapsed)
        return !rejected
    }

    static func distinct(_ words: String, from playback: String) -> Bool {
        let candidate = words.lowercased().filter { $0.isLetter || $0.isNumber }
        return candidate.count >= 2 && !playback.lowercased().filter { $0.isLetter || $0.isNumber }.contains(candidate)
    }
}

/// Adaptive level fallback for routes that produce text but no voiced frames.
struct VoiceEndpoint {
    private var lastWords = ""
    private var activity: TimeInterval = 0
    private var floor: CGFloat = 0.06

    mutating func heard(_ phrase: String, at time: TimeInterval) {
        let words = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words != lastWords else { return }
        lastWords = words
        activity = time
    }

    mutating func shouldFinish(level: CGFloat, at time: TimeInterval) -> Bool {
        shouldFinish(level: level, transcript: lastWords, at: time)
    }

    mutating func shouldFinish(level: CGFloat, transcript: String, at time: TimeInterval) -> Bool {
        if level < floor { floor = level } else { floor = min(0.48, floor + 0.004) }
        if level > floor + 0.16 { activity = time }
        return !lastWords.isEmpty && time - activity >= AudioIntelligenceContext.endpointDelay(for: transcript)
    }
}

/// Commit whole phrases from cumulative model output. Short opening clauses
/// can play during generation. Wait for a following character around decimals.
struct SpokenSegments {
    private(set) var consumed = ""
    private var boundaries: [Int] = []

    private mutating func commit(_ phrase: String) {
        consumed += phrase
        boundaries.append((boundaries.last ?? 0) + phrase.count)
    }

    private static let abbreviations: Set<String> = [
        "mr.", "mrs.", "ms.", "dr.", "prof.", "rev.", "sr.", "jr.", "st.", "no.", "vs.", "fig.", "dept.", "approx."
    ]

    private static func abbreviated(_ pending: String) -> Bool {
        let end = pending.suffix(24).reversed().prefix { $0.isLetter || $0 == "." }.reversed()
        let word = String(end)
        if abbreviations.contains(word.lowercased()) { return true }
        let initials = word.split(separator: ".")
        guard !initials.isEmpty, initials.allSatisfy({ $0.count == 1 && $0.first?.isASCII == true }) else { return false }
        return initials.count > 1 || word.first?.isUppercase == true
    }

    mutating func take(_ snapshot: String, final: Bool, coalesce: Bool = false) -> [String] {
        if !snapshot.hasPrefix(consumed) {
            // A provider may revise an earlier sentence. Do not speak unstable
            // rewrites. On the final snapshot keep only unchanged whole phrases.
            guard final else { return [] }
            let shared = snapshot.commonPrefix(with: consumed).count
            while let last = boundaries.last, last > shared { boundaries.removeLast() }
            consumed = String(snapshot.prefix(boundaries.last ?? 0))
        }
        let tail = String(snapshot.dropFirst(consumed.count))
        // When a complete reply is available up front (e.g., Companion turn),
        // avoid chopping at commas. Synthesize whole sentences together so
        // prosody, breath and timbre stay continuous across the entire turn.
        if coalesce && final && consumed.isEmpty {
            return takeCoalesced(tail)
        }
        var protected = SpeechFrontend.protectedRanges(tail, final: final)[...]
        var parts = [String]()
        var pending = ""
        var length = 0
        for i in tail.indices {
            let c = tail[i]
            pending.append(c)
            while let first = protected.first, first.upperBound <= i { protected.removeFirst() }
            if protected.first?.contains(i) == true { continue }
            length += 1
            let next = tail.index(after: i)
            let period = c == "." && (next == tail.endIndex ? final : tail[next].isWhitespace) &&
                !Self.abbreviated(pending)
            let comma = c == "," && (next == tail.endIndex ? final : tail[next].isWhitespace)
            let first = consumed.isEmpty
            let clause = length >= (first ? 8 : 34) && (comma || "，、：".contains(c))
            let whitespace = length >= (first ? 44 : 88) && c.isWhitespace &&
                !Self.abbreviated(String(pending.dropLast()))
            let ideographs = length >= (first ? 28 : 52) && c.isIdeographic
            if "。！？!?；;\n".contains(c) || period || clause || whitespace || ideographs {
                parts.append(pending)
                commit(pending)
                pending = ""
                length = 0
            }
        }
        if final, !pending.isEmpty { parts.append(pending); commit(pending) }
        return parts.map { SpeechFrontend.sanitize($0, preservingEmphasis: true) }.filter { !$0.isEmpty }
    }

    private mutating func takeCoalesced(_ tail: String) -> [String] {
        var protected = SpeechFrontend.protectedRanges(tail, final: true)[...]
        var sentences = [String]()
        var pending = ""
        for i in tail.indices {
            let c = tail[i]
            pending.append(c)
            while let first = protected.first, first.upperBound <= i { protected.removeFirst() }
            if protected.first?.contains(i) == true { continue }
            let next = tail.index(after: i)
            let period = c == "." && (next == tail.endIndex || tail[next].isWhitespace) &&
                !Self.abbreviated(pending)
            if "。！？!?；;\n".contains(c) || period {
                sentences.append(pending)
                pending = ""
            }
        }
        if !pending.isEmpty { sentences.append(pending) }
        // Emit one complete sentence per synthesis request (never chopping at
        // commas, and never merging multiple sentences into one call so Zonos
        // never hits early EOS or stalls multi-sentence subtitle progression).
        for sentence in sentences {
            commit(sentence)
        }
        return sentences.map { SpeechFrontend.sanitize($0, preservingEmphasis: true) }.filter { !$0.isEmpty }
    }
}

extension Character {
    var isIdeographic: Bool { unicodeScalars.first?.properties.isIdeographic == true }
}
