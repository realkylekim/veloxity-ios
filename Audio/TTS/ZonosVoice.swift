import CryptoKit
import Foundation
import os

enum SpeechQuality: String, CaseIterable, Sendable {
    case adaptive, expressive, lightweight

    static var current: Self {
        get { UserDefaults.standard.string(forKey: "voice.quality").flatMap(Self.init(rawValue:)) ?? .adaptive }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "voice.quality") }
    }

    /// Headroom already reflects allocated LLM, Metal and recognition buffers.
    /// Reserve additional space for outstanding work, not another copy of every model.
    func permitsZonos(_ memory: MemorySnapshot, context: SpeechContext, loaded: Bool, cores: Int) -> Bool {
        guard self != .lightweight, memory.tier < .warning, !memory.heatLimited else { return false }
        let reserve = 420 + (context.monitoring ? 180 : 0) + (context.generating ? 256 : 0)
            + (context.avatar ? 192 : 0)
        let required = UInt64(reserve + (loaded ? 0 : 1_840)) * 1_048_576
        #if targetEnvironment(simulator)
        if memory.availableHeadroomBytes == 0 { return self == .expressive }
        #endif
        guard memory.availableHeadroomBytes >= required else { return false }
        if self == .expressive { return true }
        return cores >= 6 && !memory.lowPowerMode && memory.tier == .normal &&
            memory.gpuUtilizationRatio < (context.avatar ? 0.62 : 0.75)
    }
}

/// Passed by reference only within a dialogue. No global dictionary of prior speakers.
final class SpeechContinuity: @unchecked Sendable {
    private let lock = NSLock()
    private var director = ProsodyIntelligenceEngine()

    static func emphasis(in line: String) -> [String] {
        ProsodyIntelligenceEngine.emphasis(in: line)
    }

    func plan(_ text: String, dna: VoiceDNA, speed: Float, context: SpeechContext) -> ProsodyIntelligenceEngine.Plan {
        lock.withLock {
            director.plan(text: text, dna: dna, speed: speed, context: context, final: context.finalPhrase,
                          relationship: context.relationship, emphasis: context.emphasis)
        }
    }
}

/// The release carries 136 IPA symbols, two group delimiters, start and four
/// pauses. A matching inventory alone doesn't specify how a Mandarin syllable
/// (especially a neutral tone) was transcribed in Zyphra's training lexicon.
/// Until we have that mapping, preserve natural spelling and reserve phonetic
/// overrides for the provider that can consume those readings directly.
enum ZonosMandarinCheckpoint {
    private static let checked = OSAllocatedUnfairLock(initialState: [String: Bool]())
    /// Checked once per installed copy. Weights that are still downloading are not remembered as bad.
    static var bundled: Bool {
        guard let url = ModelFiles.shared.url("Models/backbone-ptq.gguf") else { return false }
        return checked.withLock { known in
            if let result = known[url.path] { return result }
            let result = matches(url)
            known[url.path] = result
            return result
        }
    }

    /// Pin the tokenizer, tensor shapes and the actual extra FP16 rows from
    /// Vendor/Zonos/merge_rows.py. Read under 1 MiB once, off the audio thread.
    static func matches(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        func digest(at offset: UInt64, count: Int) throws -> String {
            try file.seek(toOffset: offset)
            let data = try file.read(upToCount: count) ?? Data()
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        do {
            guard try file.seekToEnd() == 663_444_672,
                  try digest(at: 0, count: 574_464) ==
                    "ede9659ab1737bf87d17d0bafb6552d2a691bd753dd615856951139f032747ae" else { return false }
            // text_embd.weight starts 83,927,040 bytes after the GGUF header.
            let offset: UInt64 = 574_464 + 83_927_040 + 8_197 * 1_024 * 2
            return try digest(at: offset, count: 143 * 1_024 * 2) ==
                "18eb52860e8c766007fd98a32fb36ef12ddd62d12939801f91faba917afb35a6"
        } catch { return false }
    }
}

struct ZonosRequest: Sendable {
    let plan: ProsodyIntelligenceEngine.Plan
    let language: String
    let dna: VoiceDNA
    var caption: String? = nil

    // Even a one-syllable reply without word spans keeps its timbre.
    private var companionFemale: Bool { plan.companionFemale }

    /// The Companion speaks with one voice in every language, taken from the
    /// first five seconds of the owner's reference.
    private var delivery: CompanionDelivery? {
        guard companionFemale else { return nil }
        let whisper = plan.controls["delivery.whisper"] ?? 0
        return CompanionDelivery(style: plan.expression?.style ?? .neutral, intensity: plan.intensity, mandarin: mandarin,
                                 confused: plan.controls["emotions.confused"] != nil,
                                 // The planner holds an unasked-for whisper at 0.10.
                                 whisper: whisper > 0.101 ? whisper : 0)
    }
    private var mandarin: Bool {
        (MandarinLanguageProfile.isTaiwan(language) || language.hasPrefix("zh")) && plan.text.contains(where: \.isHan)
    }
    /// Serious and wounded lines keep their own restrained delivery.
    private var companionDefault: Bool {
        guard companionFemale else { return false }
        let style = plan.expression?.style
        return style != .hurt && style != .displeased && style != .serious
    }

    /// Her voice places its own stress. Only an accent that was asked for is
    /// kept, since automatic ones make a lively line fall apart.
    private var companionSpans: [ProsodyIntelligenceEngine.Span] {
        let spans = companionFemale ? plan.spans.filter { ($0.controls["emphasis_nv_nodur.emphasis"] ?? 0) > 3 } : plan.spans
        // Statements settle softly instead of dropping to the floor.
        guard companionDefault, let last = spans.last, let fall = last.controls["delivery.pitch"], fall < 0 else { return spans }
        var settled = last.controls
        settled["delivery.pitch"] = fall * 0.35
        return spans.dropLast() + [.init(start: last.start, end: last.end, controls: settled)]
    }

    static func accepts(_ text: String, language: String) -> Bool {
        guard MandarinLanguageProfile.isTaiwan(language) else { return true }
        // The native API interprets PUA markers even when submitted as typed
        // text. Don't permit a literal control group to bypass the frontend.
        return !text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0, 0x0250...0x02AF, 0x02E5...0x02E9, 0x3100...0x312F,
                 0x31A0...0x31BF, 0xE000...0xE00A: true
            default: false
            }
        }
    }

    struct Options: Codable {
        let controls: [String: Float]
        let spans: [ProsodyIntelligenceEngine.Span]
        let rate, loudness, spanRate: Float
        let seed, maxFrames: Int
        let language: String
        let endPause: Bool
        let voiceColor: String
        let mix: Float
        /// Sampling spread. A little tighter keeps the Companion's own voice steady.
        var temperature: Float?
    }

    private var nativeLanguage: String {
        // XyZonos selects the bundled _zh alignment heads and maps zh to the
        // cmn short-text filler. A BCP-47 tag (or "cmn") misses that lookup.
        MandarinLanguageProfile.isTaiwan(language) ? "zh" : language.prefix(2).lowercased()
    }

    private var mandarinSpans: [ProsodyIntelligenceEngine.Span] {
        // Keep the original, half-open Unicode scalar offsets. The native
        // short-text LACI retry path discards spans and keeps global steering.
        // Never emulate a lexical tone with steering. The release's generic
        // word-emphasis vector itself raises the F0 peak by several semitones.
        let scalars = Array(plan.text.unicodeScalars)
        return plan.spans.compactMap { span in
            guard span.start >= 0, span.start < span.end, span.end <= scalars.count else { return nil }
            // A code-switched English word keeps the original local accent.
            guard scalars[span.start..<span.end].contains(where: { Character($0).isHan }) else { return span }
            var local = span.controls.filter {
                $0.key == "delivery.tempo" || $0.key == "mood.loudness" ||
                (plan.expression != nil && ["mood.articulation", "mood.valence", "mood.arousal", "mood.dominance"].contains($0.key))
            }
            if let emphasis = span.controls["emphasis_nv_nodur.emphasis"] {
                // A full accent gets the same articulation as precise reading.
                local["mood.articulation"] = 0.69 * min(1, emphasis / 4)
            }
            guard !local.isEmpty else { return nil }
            return .init(start: span.start, end: span.end, controls: local)
        }
    }

    func encodedOptions() throws -> String {
        guard Self.accepts(plan.text, language: language) else { throw NeuralVoice.Failure.invalidInput }
        let mandarin = MandarinLanguageProfile.isTaiwan(language) && plan.text.contains(where: \.isHan)
        if mandarin, !ZonosMandarinCheckpoint.bundled { throw NeuralVoice.Failure.unavailable }
        // Delivery pitch, expressive (F0 spread) and whisper (devoicing) can
        // obscure a lexical contour. Express affect with mood, pace and energy.
        var controls = mandarin ? plan.controls.filter {
            switch $0.key {
            case "mood.valence", "mood.arousal", "mood.dominance", "mood.articulation",
                 "delivery.conversational": true
            // Feeling colours the whole phrase and leaves each syllable's contour alone.
            default: plan.expression != nil && $0.key.hasPrefix("emotions.")
            }
        } : plan.controls
        if let delivery { controls = delivery.controls }
        // Seed the sampler independently of the app's RNG. Voice identity is
        // encoded by the speaker vector, not by a sampled token or pitch shift.
        let pace = companionFemale ? CompanionDelivery.pace(mandarin: mandarin, bytes: plan.text.utf8.count) : 1
        let rate = plan.nativeRate * pace
        let expected = Float(plan.text.utf8.count) * 15 / rate
        let options = Options(controls: controls, spans: mandarin ? mandarinSpans : companionSpans, rate: rate,
                              // Asking this speaker for more than conversational level makes lively lines collapse.
                              loudness: companionFemale ? min(CompanionDelivery.loudest, plan.loudness) : plan.loudness, spanRate: plan.spanRate / pace,
                              seed: dna.signature &+ VoiceDNA.hash(plan.text),
                              maxFrames: min(900, max(120, Int(2.3 * expected) + 50)),
                              language: nativeLanguage, endPause: plan.pause > 0.10,
                              voiceColor: companionFemale ? "" : voiceColor,
                              mix: companionFemale ? 0 : 0.12 + Float(dna.signature % 101) * 0.001,
                              temperature: companionFemale ? 0.75 : nil)
        return String(decoding: try JSONEncoder().encode(options), as: UTF8.self)
    }

    // The accent anchor carries most of the timbre. Keep a smaller
    // character-specific component across language switches, including
    // banks that offer just one native speaker for the requested voice.
    private var voiceColor: String {
        let bank = dna.pair == 0
            ? ["AmericanFemale", "Savannah_en-American_F_1", "Imogen_en-British_F_1",
               "BritishFemale", "Sakura_en-anime_F_1", "Ginevra_it_F_1"]
            : ["AmericanMale", "Wyatt_en-American_M_1", "Rupert_en-British_M_1",
               "Jett_en-energetic_M_1", "Cillian_en-Irish_M_1", "Lorenzo_it_M_1"]
        let index = (dna.signature / 101) % bank.count
        return bank[index] + ".embedding.npy"
    }

    var embedding: String {
        // Keep each speaker stable within a voice bank, including code switching.
        // Pick the anchor accent once for the whole phrase.
        if companionFemale { return CompanionDelivery.embedding }
        if language.hasPrefix("zh") || MandarinLanguageProfile.isTaiwan(language) {
            return (dna.pair == 0 ? "Meilin_zh-energetic_F_1" : "Haoran_zh-energetic_M_1") + ".embedding.npy"
        }
        if language.hasPrefix("ko") {
            return (dna.pair == 0 ? "Seoyeon_ko_F_1" : "Minjun_ko_M_1") + ".embedding.npy"
        }
        let voices = dna.pair == 0
            ? ["AmericanFemale", "Savannah_en-American_F_1", "Imogen_en-British_F_1", "BritishFemale",
               "Meilin_zh-energetic_F_1", "Sakura_en-anime_F_1", "Seoyeon_ko_F_1"]
            : ["AmericanMale", "Wyatt_en-American_M_1", "Rupert_en-British_M_1", "Minjun_ko_M_1",
               "Haoran_zh-energetic_M_1", "Jett_en-energetic_M_1", "Cillian_en-Irish_M_1"]
        return voices[(dna.signature / 2) % voices.count] + ".embedding.npy"
    }
}

/// Single-producer, single-reader. The dedicated native worker may wait for a
/// free slot. Playback never blocks a Swift concurrency thread or drops audio.
final class SpeechPipe: @unchecked Sendable {
    private let condition = NSCondition()
    private var queue: [SpeechChunk] = []
    private var waiter: CheckedContinuation<SpeechChunk?, Error>?
    private var terminal: Result<SpeechChunk?, Error>?
    private var handle: UnsafeMutableRawPointer?

    func attach(_ pointer: UnsafeMutableRawPointer?) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        handle = pointer
        return terminal == nil
    }

    var open: Bool { condition.withLock { terminal == nil } }

    func put(_ chunk: SpeechChunk) -> Bool {
        condition.lock()
        while terminal == nil && queue.count >= 8 { condition.wait() }
        guard terminal == nil else { condition.unlock(); return false }
        let reader = waiter
        waiter = nil
        if reader == nil { queue.append(chunk) }
        condition.unlock()
        reader?.resume(returning: chunk)
        return true
    }

    func finish(_ error: Error? = nil) {
        let result: Result<SpeechChunk?, Error> = error.map { .failure($0) } ?? .success(nil)
        condition.lock()
        guard terminal == nil else { condition.unlock(); return }
        terminal = result
        let reader = waiter
        waiter = nil
        condition.broadcast()
        condition.unlock()
        reader?.resume(with: result)
    }

    func cancel() {
        condition.lock()
        if let handle, terminal == nil { xyz_cancel(handle) }
        queue.removeAll()
        terminal = .failure(CancellationError())
        let reader = waiter
        waiter = nil
        condition.broadcast()
        condition.unlock()
        reader?.resume(throwing: CancellationError())
    }

    func next() async throws -> SpeechChunk? {
        try await withTaskCancellationHandler {
            let value: SpeechChunk? = try await withCheckedThrowingContinuation { reader in
                condition.lock()
                if !queue.isEmpty {
                    let chunk = queue.removeFirst()
                    condition.signal()
                    condition.unlock()
                    reader.resume(returning: chunk)
                } else if let terminal {
                    condition.unlock()
                    reader.resume(with: terminal)
                } else {
                    precondition(waiter == nil)
                    waiter = reader
                    condition.unlock()
                }
            }
            try Task.checkCancellation()
            return value
        } onCancel: { cancel() }
    }
}

/// Gentle 24 kHz peak safety limiter only. Keeps Zonos's native organic
/// vocal timbre untouched without treble boost or dynamic squashing.
private struct VocalMaster {
    mutating func process(_ samples: inout [Int16]) {
        for i in samples.indices {
            var y = Float(samples[i]) / 32_768
            let ly = abs(y)
            if ly > 0.88 {
                let excess = ly - 0.88
                let limited = 0.88 + 0.05 * excess / (0.05 + excess)
                y = y < 0 ? -limited : limited
                samples[i] = Int16(clamping: Int((y * 32_768).rounded(.toNearestOrEven)))
            }
        }
    }
}

private final class CodecSink {
    let request: ZonosRequest
    let pipe: SpeechPipe
    private var converter = SpeechResampler()
    private var master = VocalMaster()
    private var pending = [Int16]()
    private var sent = false
    private var audible = false

    init(_ request: ZonosRequest, _ pipe: SpeechPipe) {
        self.request = request
        self.pipe = pipe
    }

    func feed(_ audio: UnsafeBufferPointer<Float>, final: Bool = false) -> Bool {
        guard pipe.open else { return false }
        var pcm = converter.process(audio, final: final)
        if !pcm.isEmpty { master.process(&pcm) }
        pending.append(contentsOf: pcm)
        if !audible {
            guard let onset = pending.firstIndex(where: { $0.magnitude > 32 }) else {
                if pending.count > 720 { pending.removeFirst(pending.count - 720) }
                return !final
            }
            // Keep 12 ms of natural pre-onset breath without dead silence.
            pending.removeFirst(max(0, onset - 288))
            // Smooth 3 ms (72-sample) fade-in at utterance start to prevent clicks.
            let fadeIn = min(72, pending.count)
            for i in 0..<fadeIn {
                let u = Float(i) / Float(fadeIn)
                let w = u * u * (3 - 2 * u)
                pending[i] = Int16(clamping: Int((Float(pending[i]) * w).rounded()))
            }
            audible = true
        }
        // Keep an uncommitted suffix, so a codec flush never needs a fabricated
        // end packet. At 24 kHz the first packet is 100 ms, then 240 ms.
        while pending.count > (sent ? 5760 : 2400) + 120 {
            let length = sent ? 5760 : 2400
            guard emit(Array(pending.prefix(length)), terminal: false) else { return false }
            pending.removeFirst(length)
        }
        if final {
            // Smooth 4 ms (96-sample) fade-out on the active tail before any trailing pause.
            if let lastVoiced = pending.lastIndex(where: { $0.magnitude > 32 }) {
                let tailEnd = min(pending.count, lastVoiced + 192)
                let fadeOut = min(96, tailEnd)
                for i in 0..<fadeOut {
                    let idx = tailEnd - 1 - i
                    let u = Float(i) / Float(fadeOut)
                    let w = u * u * (3 - 2 * u)
                    pending[idx] = Int16(clamping: Int((Float(pending[idx]) * w).rounded()))
                }
                if tailEnd < pending.count { pending.removeLast(pending.count - tailEnd) }
            }
            let existing = pending.reversed().prefix(while: { $0.magnitude <= 32 }).count
            let pause = Int(request.plan.pause * Double(SpeechChunk.sampleRate))
            if pause > existing { pending.append(contentsOf: repeatElement(0, count: pause - existing)) }
            return !pending.isEmpty && emit(pending, terminal: true)
        }
        return true
    }

    private func emit(_ samples: [Int16], terminal: Bool) -> Bool {
        var chunk = SpeechChunk(streaming: samples, language: request.language, plan: request.plan,
                                continuation: sent, terminal: terminal)
        if !sent { chunk.caption = request.caption }
        sent = true
        return pipe.put(chunk)
    }
}

private final class ZonosRuntime: @unchecked Sendable {
    private let worker = DispatchQueue(label: "si.veloxity.voice.zonos", qos: .userInitiated)
    private let lock = NSLock()
    private var active: SpeechPipe?
    private var ready = false
    private var handle: UnsafeMutableRawPointer? // owned exclusively by worker
    private var epoch: UInt64 = 0
    var loaded: Bool { lock.withLock { ready } }

    func unload(interrupt: Bool) {
        if interrupt { lock.withLock { active }?.cancel() }
        worker.async { self.close() }
    }

    private func close() {
        if let handle { xyz_close(handle) }
        handle = nil
        lock.withLock { ready = false }
    }

    func enqueue(_ request: ZonosRequest, pipe: SpeechPipe) {
        worker.async {
            guard pipe.open else { return }
            self.lock.withLock { self.active = pipe }
            defer {
                self.lock.withLock { self.active = nil }
                self.epoch &+= 1
                let stamp = self.epoch
                self.worker.asyncAfter(deadline: .now() + 24) {
                    if self.epoch == stamp { self.close() }
                }
            }
            do {
                try self.generate(request, pipe: pipe)
                pipe.finish()
            } catch {
                if !(error is CancellationError) { self.close() }
                pipe.finish(error)
            }
        }
    }

    private func generate(_ request: ZonosRequest, pipe: SpeechPipe) throws {
        guard let directory = ModelFiles.shared.url("Models") else { throw NeuralVoice.Failure.unavailable }
        let options = try request.encodedOptions()
        guard pipe.open else { throw CancellationError() }
        func path(_ name: String) -> String {
            // The Companion's voice ships in the app, next to the downloaded weights it conditions.
            if name == CompanionDelivery.embedding, let own = Bundle.main.url(forResource: name, withExtension: nil) { return own.path }
            return directory.appendingPathComponent(name).path
        }
        var error = [CChar](repeating: 0, count: 512)
        if handle == nil {
            #if targetEnvironment(simulator)
            let gpu: Int32 = 0
            #else
            let gpu: Int32 = 1
            #endif
            handle = xyz_open(path("backbone-ptq.gguf"), path("zac-keep2.gguf"), path("steer.gguf"),
                              gpu, &error, 512)
            guard let handle else {
                #if DEBUG
                print("ZONOS load failed", String(cString: error))
                #endif
                throw NeuralVoice.Failure.unavailable
            }
            lock.withLock { ready = true }
            #if DEBUG
            print("ZONOS native backend", xyz_uses_metal(handle) == 1 ? "Metal" : "CPU")
            #endif
        }
        guard let handle, pipe.attach(handle) else { throw CancellationError() }
        defer { _ = pipe.attach(nil) }
        let sink = CodecSink(request, pipe)
        let result = withExtendedLifetime(sink) {
            xyz_speak(handle, request.plan.text, path(request.embedding), options,
                { opaque, samples, count in
                    guard let opaque, let samples, count > 0 else { return 0 }
                    let sink = Unmanaged<CodecSink>.fromOpaque(opaque).takeUnretainedValue()
                    return sink.feed(.init(start: samples, count: Int(count))) ? 1 : 0
                }, Unmanaged.passUnretained(sink).toOpaque(), &error, 512)
        }
        if result == 1 || !pipe.open { throw CancellationError() }
        guard result == 0, sink.feed(.init(start: nil, count: 0), final: true) else {
            #if DEBUG
            print("ZONOS inference failed", String(cString: error))
            #endif
            throw NeuralVoice.Failure.inference
        }
    }
}

final class ExpressiveVoice: SpeechSynthesizing, Sendable {
    static let shared = ExpressiveVoice()
    private let runtime = ZonosRuntime()

    func unload(interrupt: Bool) {
        runtime.unload(interrupt: interrupt)
        if PrimeTTS.isInstalled { Task { await PrimeTTS.shared.unloadNow() } }
    }

    func stream(_ text: String, language: String, dna: VoiceDNA, speed: Float,
                context: SpeechContext) -> AsyncThrowingStream<SpeechChunk, Error> {
        let reader = Reader(runtime: runtime, text: text, language: language, dna: dna, speed: speed, context: context)
        return AsyncThrowingStream(unfolding: { try await reader.next() })
    }

    private actor Reader {
        static let languages = Set("en fr de es it pt ja zh ko ar bn bg cs da nl fi ka el gu he hi hu id kn ms ml mr no or pl pa ro ru sk sv tl ta te th tr uk ur vi".split(separator: " ").map(String.init))
        let runtime: ZonosRuntime
        let text: String
        let language: String
        let dna: VoiceDNA
        let speed: Float
        var context: SpeechContext
        var pipe: SpeechPipe?
        var delivered = false
        var prime: AsyncThrowingStream<SpeechChunk, Error>.Iterator?
        var fallback: AsyncThrowingStream<SpeechChunk, Error>.Iterator?
        var prepared = false

        init(runtime: ZonosRuntime, text: String, language: String, dna: VoiceDNA, speed: Float, context: SpeechContext) {
            self.runtime = runtime
            self.text = text
            self.language = language
            self.dna = dna
            self.speed = speed
            self.context = context
        }

        deinit { pipe?.cancel() }

        func next() async throws -> SpeechChunk? {
            try Task.checkCancellation()
            if !prepared {
                prepared = true
                let clean = SpeechFrontend.sanitize(context.avatar ? SpeechFrontend.withoutEmoji(text) : text)
                guard !clean.isEmpty else { return nil }
                let taiwan = MandarinLanguageProfile.isTaiwan(language)
                let lang = taiwan ? "zh" : language.prefix(2).lowercased()
                let supported = Self.languages.contains(lang)
                let kokoro = ["zh","en","ko","ja"].contains(lang)
                // A text tokenizer cannot honor a raw IPA/Pinyin override.
                // Prefer the user's exact reading over a guessed Zonos rendering.
                let dictionaries = taiwan ? ["zh", "en"] : ["en"]
                let corrected = !context.avatar && dictionaries.contains { code in
                    SpeechFrontend.pronunciations(language: code).keys.contains {
                        !$0.isEmpty && clean.localizedCaseInsensitiveContains($0)
                    }
                }
                let mode = context.quality ?? SpeechQuality.current
                let memory = MemoryGovernor.shared.snapshot()
                let policy = kokoro || mode == .lightweight ? mode : .expressive
                let compatible = supported && ZonosRequest.accepts(clean, language: language)
                // Companion owns its voice for the whole turn, including live
                // segments, regardless of the general voice quality setting.
                let forced = context.avatar && compatible
                if forced && (memory.kernelPressure == .critical || memory.thermalState == .critical) {
                    throw NeuralVoice.Failure.unavailable
                }
                let allowed = forced || (compatible && !corrected && policy.permitsZonos(
                    memory, context: context, loaded: runtime.loaded, cores: ProcessInfo.processInfo.activeProcessorCount))
                var chosen: SpeechChunk.Provider = allowed ? .zonos : .kokoro
                if taiwan && !forced {
                    let primeCapable = memory.tier < .warning && memory.thermalState.rawValue < 3 &&
                        (memory.availableHeadroomBytes == 0 || memory.availableHeadroomBytes > 320_000_000) &&
                        PrimeTTS.isInstalled && PrimeTTS.isSupported(clean, language: language)
                    // Text-only Zonos lacks a verified Mandarin tone alphabet. In
                    // adaptive mode choose a phoneme-capable backend for readings
                    // where locally resolved pronunciation changes the meaning.
                    let precise = corrected || (mode == .adaptive && TaiwanVoiceRoute.requiresReading(clean))
                    let marked = context.intensity > 0.68 && !["", "neutral", "calm"].contains(context.emotion ?? "")
                    let pinned = context.taiwanRoute?.provider
                    chosen = TaiwanVoiceRoute.select(mode: mode, allowsZonos: allowed, primeAvailable: primeCapable,
                                                     context: context, precise: precise, expressive: marked)
                    if let pinned {
                        switch pinned {
                        case .kokoro: chosen = .kokoro
                        case .zonos where allowed: chosen = .zonos
                        case .primeTTS where primeCapable: chosen = .primeTTS
                        default: chosen = .kokoro
                        }
                    }
                }
                let expressive = chosen == .zonos
                let normalized = expressive && kokoro ?
                    SpeechFrontend.normalizedText(clean, language: language) : clean
                context.emphasis += SpeechContinuity.emphasis(in: text)
                if expressive && kokoro {
                    context.emphasis = context.emphasis.map { SpeechFrontend.normalizedText($0, language: language) }
                }
                let plan = context.continuity.plan(normalized, dna: dna, speed: speed, context: context)
                guard !plan.text.isEmpty else { return nil }
                if context.avatar { context.deliveryPlan = plan }
                context.intent = plan.intent
                context.emotion = plan.style.rawValue
                context.intensity = plan.intensity
                if chosen == .primeTTS {
                    if runtime.loaded { runtime.unload(interrupt: false) }
                    prime = PrimeTTS.shared.stream(clean, language: language, dna: dna, speed: speed,
                                                   context: context).makeAsyncIterator()
                } else if expressive {
                    if !runtime.loaded {
                        await NeuralVoice.shared.unloadNow()
                        if forced && PrimeTTS.isInstalled { await PrimeTTS.shared.unloadNow() }
                    }
                    try Task.checkCancellation()
                    let channel = SpeechPipe()
                    pipe = channel
                    runtime.enqueue(ZonosRequest(plan: plan, language: language, dna: dna,
                                                 caption: context.avatar ? clean : nil), pipe: channel)
                } else if runtime.loaded && (mode == .lightweight || memory.tier >= .elevated || memory.lowPowerMode || memory.availableHeadroomBytes < 600_000_000) {
                    runtime.unload(interrupt: false)
                }
            }
            if var iterator = prime {
                do {
                    let chunk = try await iterator.next()
                    prime = iterator
                    if let chunk { delivered = true; context.taiwanRoute?.heard(chunk.provider) }
                    return chunk
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    guard !delivered else { throw error }
                    prime = nil
                }
            }
            if let pipe {
                do {
                    let chunk = try await pipe.next()
                    if let chunk { delivered = true; context.taiwanRoute?.heard(chunk.provider) }
                    return chunk
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Never silently switch an avatar to a different speaker.
                    guard !delivered, !context.avatar else { throw error }
                    self.pipe = nil
                }
            }
            try Task.checkCancellation()
            var iterator = fallback ?? NeuralVoice.shared.stream(context.avatar ? SpeechFrontend.withoutEmoji(text) : text, language: language, dna: dna, speed: speed,
                                                                 context: context).makeAsyncIterator()
            let chunk = try await iterator.next()
            fallback = iterator
            if let chunk, MandarinLanguageProfile.isTaiwan(language) { context.taiwanRoute?.heard(chunk.provider) }
            return chunk
        }
    }
}
