import Accelerate
import CryptoKit
import Foundation

/// Official v2.1 FP32 three-speaker graph, run locally one phrase at a time.
/// No requests to the model hub occur in the app. Merely checking availability
/// does not map a model, instantiate ORT, or open the pronunciation lexicon.
actor PrimeTTS: SpeechSynthesizing {
    static let shared = PrimeTTS()
    private static let digest = "0cf64ad010a9b92201222533900ece31562a0181e7a8e435e5de83b3d72b4bdf"
    private static var modelFile: URL? {
        ModelFiles.shared.url("PrimeTTS/primetts_v21_3voice.onnx", request: false)
    }
    nonisolated static var isInstalled: Bool { modelFile != nil }
    private init() {}

    enum Failure: Error {
        case unavailable, invalidModel, unsupportedLanguage, unpronounceable, inference
    }

    private final class Model {
        let pointer: OpaquePointer
        init(_ url: URL) throws {
            guard let pointer = VXPrimeOpen(url.path) else { throw Failure.invalidModel }
            self.pointer = pointer
        }
        deinit { VXPrimeClose(pointer) }
    }

    // SetTerminate is safe concurrently with Run. Each operation has a unique
    // request, so stopping the previous turn cannot terminate a later turn.
    private final class Request: @unchecked Sendable {
        let pointer: OpaquePointer
        init() throws {
            guard let pointer = VXPrimeCreateRequest() else { throw Failure.unavailable }
            self.pointer = pointer
        }
        deinit { VXPrimeRelease(pointer) }
        func cancel() { VXPrimeCancel(pointer) }
    }

    private var model: Model?
    private var verified = false
    private var invalid = false
    private var release: Task<Void, Never>?

    private func load() throws -> Model {
        try Task.checkCancellation()
        guard !invalid else { throw Failure.invalidModel }
        guard let url = Self.modelFile, MemoryGovernor.shared.canRunNeuralTTS() else { throw Failure.unavailable }
        if let model { return model }
        if !verified {
            // Stream the verification once per signed app bundle. Avoid an
            // extra full-model allocation during a cold open.
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hash = SHA256()
            while let bytes = try handle.read(upToCount: 1 << 20), !bytes.isEmpty {
                try Task.checkCancellation()
                hash.update(data: bytes)
            }
            guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == Self.digest else {
                invalid = true
                throw Failure.invalidModel
            }
            verified = true
        }
        try Task.checkCancellation()
        let opened = try Model(url)
        model = opened
        return opened
    }

    func prewarm() async throws {
        _ = try load()
        expireWhenIdle()
    }

    func unloadNow() {
        release?.cancel()
        release = nil
        if model != nil { MandarinG2PW.shared.unload() }
        model = nil
    }

    private func expireWhenIdle() {
        release?.cancel()
        let interval = MemoryGovernor.shared.neuralTTSIdleUnloadInterval()
        release = Task {
            do { try await Task.sleep(for: interval) } catch { return }
            if !Task.isCancelled { self.unloadNow() }
        }
    }

    private actor Reader {
        let owner: PrimeTTS
        let text, language: String
        let dna: VoiceDNA
        let speed: Float
        let context: SpeechContext
        var remaining: ArraySlice<Phrase>?
        private var envelope: ContextualVocalEnvelope?

        init(owner: PrimeTTS, text: String, language: String, dna: VoiceDNA, speed: Float, context: SpeechContext) {
            self.owner = owner
            self.text = text
            self.language = language
            self.dna = dna
            self.speed = speed
            self.context = context
        }

        func next() async throws -> SpeechChunk? {
            try Task.checkCancellation()
            if remaining == nil {
                guard PrimeTTS.isInstalled else { throw Failure.unavailable }
                let prepared = try PrimeTTS.prepare(text, language: language)
                envelope = ContextualVocalEnvelope(text: text, language: language, parts: prepared.map(\.text),
                                                   dna: dna, speed: speed, context: context)
                remaining = prepared[...]
            }
            guard let phrase = remaining?.popFirst() else { return nil }
            guard let (delivery, timeline) = envelope?.next(phrase.text, dna: dna, speed: speed,
                                                            final: remaining?.isEmpty == true) else { throw Failure.inference }
            let request = try Request()
            return try await withTaskCancellationHandler {
                let result = try await owner.render(phrase, speaker: PrimeTTS.speaker(dna),
                                                    delivery: delivery, timeline: timeline, request: request)
                try Task.checkCancellation()
                return result
            } onCancel: { request.cancel() }
        }
    }

    nonisolated func stream(_ text: String, language: String, dna: VoiceDNA, speed: Float = 1,
                            context: SpeechContext = .init()) -> AsyncThrowingStream<SpeechChunk, Error> {
        let reader = Reader(owner: self, text: text, language: language, dna: dna, speed: speed, context: context)
        return AsyncThrowingStream(unfolding: { try await reader.next() })
    }

    // Xinran, Anchen, Bowen. Keep the speaker fixed across clauses and emotion changes.
    nonisolated static func speaker(_ dna: VoiceDNA) -> Int64 {
        dna.pair == 0 ? 0 : 1 + Int64((dna.signature / 2) % 2)
    }

    private func render(_ phrase: Phrase, speaker: Int64, delivery: SpeechProsody,
                        timeline: ContextualVocalEnvelope.Timeline?, request: Request) throws -> SpeechChunk {
        let session = try load()
        release?.cancel()
        defer { expireWhenIdle() }
        try Task.checkCancellation()
        var input = phrase.input
        let count = input.x.count
        var samples = 0
        let output = VXPrimeRender(session.pointer, request.pointer, &input.x, &input.tone, &input.lang,
                                   count, speaker, 1 / delivery.rate, &samples)
        try Task.checkCancellation()
        guard let output else { throw Failure.inference }
        var wave = withExtendedLifetime(request) {
            Self.resample(UnsafeBufferPointer(start: output, count: samples))
        }
        // PrimeTTS returns waveform only. Keep alignment empty so the avatar
        // follows measured PCM instead of a synthetic 40 Hz duration sequence.
        var durations = [Int64]()
        try ContextualVocalEnvelope.apply(&wave, text: phrase.text, tokens: [], durations: &durations, timeline: timeline)
        guard var chunk = SpeechChunk(text: phrase.text, language: "zh-TW", approximate: true, prosody: delivery,
                                      waveform: wave, tokens: [], durations: [], delivery: timeline) else {
            throw Failure.inference
        }
        chunk.provider = .primeTTS
        return chunk
    }
}

extension PrimeTTS {
    struct Input: Sendable {
        var x = [Int64](arrayLiteral: 0)
        var tone = [Int64](arrayLiteral: 0)
        var lang: [Int64]

        // PrimeTTS scripts/symbol_table.json. IDs 41...79 are English.
        private static let marks: [Character: Int64] = [
            " ":3, ",":80, "，":80, "、":80, ":":80, ";":80, ".":81, "。":81,
            "?":82, "？":82, "!":83, "！":83, "…":84, "-":85, "—":85, "'":86
        ]

        init(phones: String) throws {
            var pending: [Int64] = []
            var voiced = false
            for char in phones {
                if let scalar = char.unicodeScalars.first, (0x3105...0x3129).contains(scalar.value) {
                    pending.append(4 + Int64(scalar.value - 0x3105))
                    guard pending.count <= 3 else { throw Failure.unpronounceable }
                } else if let value = char.wholeNumberValue, (1...5).contains(value), !pending.isEmpty {
                    for id in pending {
                        x.append(id); x.append(0)
                        tone.append(Int64(value)); tone.append(0)
                    }
                    pending.removeAll(keepingCapacity: true)
                    voiced = true
                } else if let mark = Self.marks[char], pending.isEmpty {
                    x.append(mark); x.append(0)
                    tone.append(0); tone.append(0)
                } else { throw Failure.unpronounceable }
                guard x.count <= 257 else { throw Failure.unpronounceable }
            }
            guard voiced, pending.isEmpty else { throw Failure.unpronounceable }
            lang = Array(repeating: 0, count: x.count)
        }
    }

    struct Phrase: Sendable {
        let text: String
        let input: Input
    }

    nonisolated static func isSupported(_ text: String, language: String) -> Bool {
        guard MandarinLanguageProfile.isTaiwan(language) else { return false }
        let clean = SpeechFrontend.normalize(SpeechFrontend.sanitize(text))
        let pieces = SpeechFrontend.pieces(clean, language: "zh-TW")
        guard pieces.allSatisfy({ $0.language == "zh-TW" }) else { return false }
        return clean.contains { $0.isHan || $0.isASCIIDigit }
    }

    nonisolated static func prepare(_ text: String, language: String) throws -> [Phrase] {
        guard isSupported(text, language: language) else { throw Failure.unsupportedLanguage }
        let segments = SpeechFrontend.segments(text, language: "zh-TW")
        guard segments.allSatisfy({ $0.language == "zh-TW" }) else { throw Failure.unsupportedLanguage }
        let source = segments.map(\.text).joined()
        let overrides = SpeechFrontend.pronunciations(language: "zh-TW")
        let readings = MandarinSpeechFrontend.shared.readings(source, overrides: overrides)
        var result: [Phrase] = []
        var surface = "", phones = ""
        var syllables = 0
        func flush() throws {
            guard syllables > 0 else { return }
            result.append(Phrase(text: surface, input: try Input(phones: phones)))
            surface = ""
            phones = ""
            syllables = 0
        }
        for (index, reading) in readings.enumerated() {
            try Task.checkCancellation()
            if let spelling = reading.pinyin {
                // A short opening clause reduces time to first audio. Respect
                // word boundaries before splitting long unpunctuated text.
                let limit = result.isEmpty ? 12 : 24
                if syllables >= limit && index == reading.wordRange.lowerBound || syllables >= 32 { try flush() }
                guard let symbols = MandarinSpeechFrontend.zhuyin(spelling) else { throw Failure.unpronounceable }
                surface += reading.text
                phones += symbols
                syllables += 1
            } else if let mark = reading.text.first {
                guard !mark.isLetter && !mark.isNumber else { throw Failure.unpronounceable }
                guard syllables > 0 else { continue }
                surface += reading.text
                if mark.isWhitespace {
                    if phones.last != " " { phones.append(" ") }
                } else if ",，、:;.。?？!！…—-".contains(mark) {
                    phones.append(mark)
                    if ".。?？!！…".contains(mark) || syllables >= (result.isEmpty ? 4 : 10) { try flush() }
                }
            }
        }
        try flush()
        guard !result.isEmpty else { throw Failure.unpronounceable }
        return result
    }
}

extension PrimeTTS {
    // Complete, independent 16 kHz mono utterances. A three-phase windowed
    // sinc interpolator preserves the exact 3:2 clock of the 24 kHz mixer.
    private static let taps = 48
    private static let kernel: [Float] = {
        let cutoff = 0.923
        let radius = Double(taps / 2)
        return (0..<3).flatMap { phase -> [Float] in
            let row = (0..<taps).map { k -> Double in
                let x = Double(k) - radius + 1 - Double(phase)/3
                let angle = Double.pi * x
                let window = 0.42 + 0.5 * cos(angle/radius) + 0.08 * cos(2*angle/radius)
                let sinc = x == 0 ? cutoff : sin(cutoff * angle) / angle
                return sinc * window
            }
            let sum = row.reduce(0, +)
            return row.map { Float($0 / sum) }
        }
    }()

    nonisolated static func resample(_ input: UnsafeBufferPointer<Float>) -> [Int16] {
        guard let first = input.first, let last = input.last else { return [] }
        var padded = [Float]()
        padded.reserveCapacity(input.count + taps)
        padded.append(contentsOf: repeatElement(first, count: taps/2 - 1))
        padded.append(contentsOf: input)
        padded.append(contentsOf: repeatElement(last, count: taps/2))
        let count = (input.count * 3 + 1) / 2
        return padded.withUnsafeBufferPointer { source in
            kernel.withUnsafeBufferPointer { bank in
                let samples = source.baseAddress!, weights = bank.baseAddress!
                return [Int16](unsafeUninitializedCapacity: count) { output, initialized in
                    for index in 0..<count {
                        let tick = 2 * index
                        var value: Float = 0
                        vDSP_dotpr(samples + tick / 3, 1, weights + tick % 3 * taps, 1, &value, vDSP_Length(taps))
                        let scaled = max(-1, min(1, value)) * 32_768
                        output[index] = Int16(clamping: Int(scaled.rounded(.toNearestOrEven)))
                    }
                    initialized = count
                }
            }
        }
    }
}
