import AVFoundation
import Foundation

/// A turn of mono 16 kHz PCM. Updates replace the previous draft. A pause
/// commits one phrase and starts fresh language detection for the next.
final class WhisperStream: @unchecked Sendable {
    struct Word: Equatable, Sendable {
        let text: String
        let start: TimeInterval
        let end: TimeInterval
        let confidence: Float
    }

    enum Failure: Error, Equatable, Sendable {
        case unavailable, decode, overloaded, invalidAudio
    }

    struct Event: Sendable {
        let text: String
        let isFinal: Bool
        let language: String?
        let words: [Word]
        let model: String
        let failure: Failure?
    }

    struct Fragment {
        var text = ""
        var language: String?
        var words: [Word] = []
        var model = ""
    }

    typealias Decoder = ([Float], String?, String, OpaquePointer) throws -> Fragment
    typealias Callback = @MainActor @Sendable (Event) -> Void
    enum Engine: String, Sendable { case adaptive, whisper, blackBear }
    static var isAvailable: Bool { !Model.installed().isEmpty }
    static func isAvailable(for hint: String?) -> Bool {
        isAvailable || (MandarinLanguageProfile.isTaiwan(hint ?? "") && BlackBearASR.isInstalled)
    }

    /// Pin a recognizer for each stream. Only an explicit Taiwan-Mandarin
    /// hint can select the monolingual CTC decoder. Automatic detection and
    /// other locales keep Whisper's multilingual tokenizer and prompt.
    private final class Recognizer {
        let preference: Engine
        let taiwan: Bool
        var selected: Engine?
        init(_ preference: Engine, hint: String?) {
            self.preference = preference
            taiwan = MandarinLanguageProfile.isTaiwan(hint ?? "")
        }

        func run(_ pcm: [Float], hint: String?, prompt: String, request: OpaquePointer) throws -> Fragment {
            guard taiwan, preference != .whisper else {
                guard preference != .blackBear else { throw Failure.unavailable }
                return try Runtime.shared.run(pcm, hint: hint, prompt: prompt, request: request)
            }
            if selected == nil {
                let memory = MemoryGovernor.shared.snapshot()
                let light = memory.lowPowerMode || memory.heatLimited ||
                    memory.tier >= .elevated || SpeechQuality.current == .lightweight
                selected = (preference == .blackBear || ((light || !isAvailable) && BlackBearASR.isInstalled))
                    ? .blackBear : .whisper
            }
            if selected == .blackBear {
                do {
                    let memory = MemoryGovernor.shared.snapshot()
                    guard memory.tier != .critical else {
                        BlackBearASR.shared.unload()
                        throw Failure.unavailable
                    }
                    let result = try BlackBearASR.shared.decode(pcm, cancellation: request)
                    Self.blackBearLastUse = ProcessInfo.processInfo.systemUptime
                    let stamp = Self.blackBearLastUse
                    worker.asyncAfter(deadline: .now() + 8) {
                        if Self.blackBearLastUse == stamp { BlackBearASR.shared.unload() }
                    }
                    return result
                } catch is CancellationError { throw CancellationError() }
                catch {
                    // A forced benchmark must never silently score Whisper twice.
                    guard preference == .adaptive, isAvailable else { throw error }
                    selected = .whisper
                    BlackBearASR.shared.unload()
                }
            }
            return try Runtime.shared.run(pcm, hint: hint, prompt: prompt, request: request)
        }
        // Mutated only by WhisperStream.worker, including deferred retirement.
        nonisolated(unsafe) private static var blackBearLastUse: TimeInterval = 0
    }

    private static let worker = DispatchQueue(label: "xythera.audio.whisper", qos: .userInitiated)
    private let hint: String?
    private let prompt: String
    private let decode: Decoder
    private let callback: Callback

    // Only the submitted PCM and lifecycle flags cross queues. At most one
    // work item per stream, even while the native decoder is catching up.
    private let lock = NSLock()
    private var pending: [Float] = []
    private var nextUpdate = 12_800
    private var working = false
    private var finishing = false
    private var cancelled = false
    private var completed = false
    private var failure: Failure?
    private var active: OpaquePointer?
    private var partialCount: Int?
    // Confined to worker, like the shared whisper_context.
    private var offset = 0
    private var committed = Fragment()
    private var lastDraft = ""
    private var draft: (end: Int, fragment: Fragment)?

    init(languageHint: String? = nil, prompt: String = "", engine: Engine = .adaptive, decoder: Decoder? = nil,
         update: @escaping Callback) {
        hint = languageHint ?? Locale.preferredLanguages.first
        self.prompt = String(prompt.prefix(120))
        let recognizer = Recognizer(engine, hint: languageHint)
        decode = decoder ?? { try recognizer.run($0, hint: $1, prompt: $2, request: $3) }
        callback = update
    }

    func append(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        guard samples.allSatisfy(\.isFinite) else { fail(.invalidAudio); return }
        lock.withLock {
            guard !finishing, !cancelled, !completed else { return }
            guard samples.count <= 120 * 16_000 - pending.count else {
                stopLocked(.overloaded)
                return
            }
            pending.append(contentsOf: samples)
            scheduleLocked()
        }
    }

    func finish() {
        lock.withLock {
            guard !finishing, !cancelled, !completed else { return }
            finishing = true
            // Discard an obsolete partial. A decode already covering the
            // entire utterance can be promoted to final without repeating it.
            if let partialCount, pending.count > partialCount { VXWhisperCancel(active) }
            scheduleLocked()
        }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            pending.removeAll()
            VXWhisperCancel(active)
        }
    }

    func fail(_ reason: Failure) {
        lock.withLock {
            guard !finishing, !cancelled, !completed else { return }
            stopLocked(reason)
        }
    }

    private func stopLocked(_ reason: Failure) {
        failure = reason
        finishing = true
        pending.removeAll()
        VXWhisperCancel(active)
        scheduleLocked()
    }

    private func scheduleLocked() {
        guard !working, finishing || pending.count >= nextUpdate else { return }
        working = true
        Self.worker.async { [self] in process() }
    }

    private func process() {
        let job: ([Float], Bool)? = lock.withLock {
            guard !cancelled else { return nil }
            let limit = 12 * 16_000
            return (Array(pending.prefix(limit)), finishing && pending.count <= limit)
        }
        guard let (audio, atEnd) = job else { return }
        let window = Self.window(audio, atEnd: atEnd)
        var fragment = Fragment()
        var error: Failure?
        var superseded = false
        let start = ProcessInfo.processInfo.systemUptime
        if let cached = draft, cached.end == offset + audio.count, atEnd {
            fragment = cached.fragment
        } else if let range = window.speech {
            if let request = VXWhisperCreate() {
                defer {
                    lock.withLock { active = nil; partialCount = nil }
                    VXWhisperDestroy(request)
                }
                superseded = lock.withLock {
                    active = request
                    if !window.commit { partialCount = audio.count }
                    return cancelled || failure != nil || (!window.commit && finishing && pending.count > audio.count)
                }
                if !superseded {
                    var pcm = Array(audio[range])
                    if pcm.count < 16_000 { pcm += [Float](repeating: 0, count: 16_000 - pcm.count) }
                    let context = Self.context(hint: hint, prompt: prompt, previous: committed.text)
                    do {
                        fragment = try decode(pcm, committed.language ?? hint, context, request)
                        let base = Double(offset + range.lowerBound) / 16_000
                        let duration = Double(range.count) / 16_000
                        fragment.words = Self.aligned(fragment.words, base: base, duration: duration)
                    } catch is CancellationError { superseded = true }
                    catch let reason as Failure { error = reason }
                    catch _ { error = .decode }
                }
            } else { error = .unavailable }
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        // Keep one outstanding inference and adapt draft cadence to its cost.
        let interval = Int(min(2.5, max(0.64, elapsed * 1.2)) * 16_000)
        let audioEnd = offset + audio.count
        let state: (final: Bool, commit: Bool, error: Failure?)? = lock.withLock {
            working = false
            guard !cancelled else { return nil }
            if let reason = failure ?? error {
                completed = true
                pending.removeAll()
                return (true, false, reason)
            }
            guard !superseded else { scheduleLocked(); return nil }
            let promote = finishing && pending.count == audio.count && !window.commit
            let consumed = promote ? audio.count : window.consumed
            pending.removeFirst(consumed)
            completed = finishing && pending.isEmpty
            nextUpdate = window.commit ? 12_800 : audio.count - consumed + interval
            if !completed { scheduleLocked() }
            offset += consumed
            return (completed, window.commit || promote, nil)
        }
        guard let state else { return }
        draft = state.commit || state.final ? nil : (audioEnd, fragment)
        var current = committed
        if state.error == nil {
            if !fragment.text.isEmpty {
                current.text = Self.join(current.text, fragment.text)
                current.words.append(contentsOf: fragment.words)
                current.language = fragment.language ?? current.language
            }
            if !fragment.model.isEmpty { current.model = fragment.model }
            if state.commit { committed = current }
        }
        guard state.final || current.text != lastDraft else { return }
        lastDraft = current.text
        let event = Event(text: current.text, isFinal: state.final, language: current.language,
                          words: current.words, model: current.model, failure: state.error)
        DispatchQueue.main.async { [self] in
            if !lock.withLock({ cancelled }) { callback(event) }
        }
    }

    /// Keep word timing on the captured PCM clock. The decoder may include
    /// its zero-padding tail, and adjacent words can share a BPE token.
    static func aligned(_ words: [Word], base: TimeInterval, duration: TimeInterval) -> [Word] {
        var cursor = 0.0
        return words.compactMap { word in
            guard word.start.isFinite, word.end.isFinite, word.end >= word.start,
                  word.end >= 0, word.start < duration else { return nil }
            let start = max(cursor, word.start)
            let end = min(duration, max(start, word.end))
            cursor = start
            let confidence = word.confidence.isFinite ? min(1,max(0,word.confidence)) : 0
            return Word(text: word.text, start: base + start, end: base + end, confidence: confidence)
        }
    }

    static func words(_ text: String, tokens: UnsafeBufferPointer<VXWhisperToken>) -> [Word] {
        Runtime.words(text, tokens: tokens)
    }

    struct Window {
        let speech: Range<Int>?
        let consumed: Int
        let commit: Bool
    }

    /// 20 ms energy gate. Discard old leading silence but keep 160 ms of
    /// pre-roll. Bound unbroken speech by cutting near a low-energy frame.
    static func window(_ audio: [Float], atEnd: Bool) -> Window {
        let padding = 2_560
        var first: Int?, last = 0, active = 0
        var trough = (power: Float.infinity, index: audio.count)
        for i in stride(from: 0, to: audio.count, by: 320) {
            let end = min(audio.count, i + 320)
            var sum: Float = 0
            for j in i..<end { sum += audio[j] * audio[j] }
            let power = sum / Float(end - i)
            if i >= 11 * 16_000, power < trough.power { trough = (power, i) }
            if power > 0.005 * 0.005 {
                if first == nil { first = i }
                active += end - i
                last = end
            } else if let from = first, end - last >= 6_720 {
                if active >= 2_560 {
                    return Window(speech: max(0, from - padding)..<(last + padding), consumed: end, commit: true)
                }
                first = nil
                active = 0
            }
        }
        let commit = atEnd || audio.count >= 12 * 16_000
        let lower = max(0, (first ?? audio.count) - padding)
        let upper = !atEnd && commit && trough.index > lower ? trough.index : audio.count
        let range = active >= 2_560 && lower < upper ? lower..<upper : nil
        return Window(speech: range, consumed: commit ? upper : lower, commit: commit)
    }

    static func context(hint: String?, prompt: String, previous: String) -> String {
        let traditional = hint.map { Locale(identifier: $0).language.script?.identifier == "Hant" } ?? false
        // Condition spelling and punctuation at decode time. Never rewrite
        // scripts in recognized text or force a translation.
        let spelling = traditional ? "繁體中文（臺灣），標點符號。" : ""
        return [spelling, prompt, String(previous.suffix(64))]
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func join(_ a: String, _ b: String) -> String {
        guard let tail = a.unicodeScalars.last, let head = b.unicodeScalars.first else { return a + b }
        func compact(_ scalar: Unicode.Scalar) -> Bool {
            (0x3000...0x30ff).contains(scalar.value) || (0x3400...0x9fff).contains(scalar.value)
                || (0xff01...0xff60).contains(scalar.value)
        }
        return a + (compact(tail) && compact(head) ? "" : " ") + b
    }
}

extension WhisperStream {
    /// One converter per tap. Delivery is synchronous. Drain before calling
    /// stream.finish() so the converter's final resampling tail is included.
    final class Input: @unchecked Sendable {
        private let lock = NSLock()
        private let converter: AVAudioConverter
        private let receive: @Sendable ([Float]) -> Void
        private let failed: @Sendable () -> Void
        private var ended = false

        convenience init?(format: AVAudioFormat, stream: WhisperStream) {
            self.init(format: format, onSamples: { stream.append($0) }, onFailure: { stream.fail(.invalidAudio) })
        }

        init?(format: AVAudioFormat, onSamples: @escaping @Sendable ([Float]) -> Void,
              onFailure: @escaping @Sendable () -> Void = {}) {
            guard format.channelCount > 0, format.sampleRate > 0,
                  let mono = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
                  let converter = AVAudioConverter(from: format, to: mono) else { return nil }
            self.converter = converter
            receive = onSamples
            failed = onFailure
        }

        func append(_ buffer: AVAudioPCMBuffer) {
            guard buffer.frameLength > 0 else { return }
            lock.withLock {
                guard !ended else { return }
                guard converter.inputFormat == buffer.format else { ended = true; failed(); return }
                convert(buffer)
            }
        }

        func finish() {
            lock.withLock {
                guard !ended else { return }
                ended = true
                convert(nil)
            }
        }

        private func convert(_ buffer: AVAudioPCMBuffer?) {
            let frames = Double(buffer?.frameLength ?? 0) * 16_000 / converter.inputFormat.sampleRate
            guard frames < Double(UInt32.max) - 512,
                  let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat,
                                                frameCapacity: AVAudioFrameCount(ceil(frames)) + 512)
            else { ended = true; failed(); return }
            var supplied = false
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, status in
                guard let buffer else { status.pointee = .endOfStream; return nil }
                guard !supplied else { status.pointee = .noDataNow; return nil }
                supplied = true
                status.pointee = .haveData
                return buffer
            }
            guard status != .error, error == nil else { ended = true; failed(); return }
            if let samples = output.floatChannelData?[0], output.frameLength > 0 {
                receive(Array(UnsafeBufferPointer(start: samples, count: Int(output.frameLength))))
            }
        }
    }

    struct Model: Equatable {
        enum Family: Int, CaseIterable {
            case base, small, medium, turbo
            var name: String { ["base", "small", "medium", "large-v3-turbo"][rawValue] }
            var workspaceMB: Int { [260, 480, 950, 1150][rawValue] }
        }
        let family: Family
        let url: URL
        let sizeMB: Int
        var name: String {
            url.lastPathComponent == "CompanionWhisper.bin" ? "ggml-base-q5_1" : url.deletingPathExtension().lastPathComponent
        }

        static func installed() -> [Model] {
            let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
                .first?.appendingPathComponent("Whisper", isDirectory: true)
            let assets = Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets", isDirectory: true)
            let downloaded = ModelFiles.shared.url("CompanionAssets/CompanionWhisper.bin", request: false)?.deletingLastPathComponent()
            return Set([folder, assets, downloaded].compactMap { $0?.standardizedFileURL }).flatMap { discover(in: $0) }
        }

        static func discover(in folder: URL) -> [Model] {
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
            let urls = try? FileManager.default.contentsOfDirectory(at: folder,
                includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
            return (urls ?? []).compactMap { url in
                let name = url.lastPathComponent
                let family = Family.allCases.first { family in
                    (family == .base && name == "CompanionWhisper.bin")
                        || ["q5_0", "q5_1", "q8_0"].contains { name == "ggml-\(family.name)-\($0).bin" }
                }
                guard let family, let values = try? url.resourceValues(forKeys: keys),
                      values.isRegularFile == true, values.isSymbolicLink != true, let bytes = values.fileSize,
                      bytes > [50, 140, 430, 470][family.rawValue] * 1_000_000,
                      let handle = try? FileHandle(forReadingFrom: url) else { return nil }
                defer { try? handle.close() }
                // Reject placeholders, English-only checkpoints, and mislabeled
                // weights before entering the native model loader.
                guard let header = try? handle.read(upToCount: 48), header.count == 48 else { return nil }
                let shape = header.withUnsafeBytes { bytes in
                    (0..<12).map { Int(bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
                }
                guard shape[0] == 0x67676d6c, (51_865...51_866).contains(shape[1]),
                      shape[2] == 1500, shape[6] == 448,
                      shape[3] == [512, 768, 1024, 1280][family.rawValue], shape[7] == shape[3],
                      shape[4] == shape[3] / 64, shape[8] == shape[4],
                      shape[5] == [6, 12, 24, 32][family.rawValue],
                      shape[9] == [6, 12, 24, 4][family.rawValue],
                      shape[10] == (family == .turbo ? 128 : 80),
                      let quantization = [8: "q5_0", 9: "q5_1", 7: "q8_0"][shape[11] % 1000],
                      name == "CompanionWhisper.bin" ? quantization == "q5_1" : name.hasSuffix("-\(quantization).bin")
                else { return nil }
                return Model(family: family, url: url, sizeMB: (bytes + 1_048_575) / 1_048_576)
            }
        }

        static func ranked(_ models: [Model], headroomMB: Int, constrained: Bool, hint: String?,
                           slow: Set<Family>, resident: Model?) -> [Model] {
            let english = hint?.lowercased().hasPrefix("en") == true
            let preferred: Family = constrained ? .base : (english ? .small : .turbo)
            // A slow model lowers the ceiling for every larger family. In
            // particular, never respond to a slow base by loading a turbo.
            let measuredCeiling = slow.map { max(0, $0.rawValue - 1) }.min() ?? Family.turbo.rawValue
            let target = min(preferred.rawValue, measuredCeiling)
            return models.filter { model in
                let needed = model == resident ? 128 : model.sizeMB + model.family.workspaceMB
                return needed <= headroomMB && (!constrained || [.base, .small].contains(model.family))
            }.sorted { a, b in
                func rank(_ model: Model) -> Int {
                    let diff = target - model.family.rawValue
                    return diff >= 0 ? diff : Family.allCases.count - diff
                }
                if rank(a) != rank(b) { return rank(a) < rank(b) }
                return a.sizeMB < b.sizeMB
            }
        }
    }
}

extension WhisperStream {
    /// Confined to the serial worker. Only one checkpoint and one native
    /// inference can be resident, including while switching between surfaces.
    private final class Runtime: @unchecked Sendable {
        static let shared = Runtime()
        private var context: UnsafeMutableRawPointer?
        private var resident: Model?
        private var slowUntil: [Model.Family: TimeInterval] = [:]
        private var lastUse: TimeInterval = 0

        private init() {
            MemoryGovernor.shared.registerResponder(name: "Whisper", priority: .asr) { [weak self] tier, _ in
                if tier >= .warning { self?.releaseWhenIdle() }
            }
        }

        private func releaseWhenIdle() {
            worker.async { [self] in unload() }
        }

        private func unload() {
            VXCompanionWhisperClose(context)
            context = nil
            resident = nil
        }

        func run(_ pcm: [Float], hint: String?, prompt: String, request: OpaquePointer) throws -> Fragment {
            let snapshot = MemoryGovernor.shared.snapshot()
            guard snapshot.tier != .critical else { unload(); throw Failure.unavailable }
            let constrained = snapshot.tier >= .elevated || snapshot.lowPowerMode || snapshot.heatLimited
            let budget = snapshot.availableHeadroomBytes > 0
                ? snapshot.availableHeadroomBytes : snapshot.physicalMemoryBytes / 4
            let now = ProcessInfo.processInfo.systemUptime
            let candidates = Model.ranked(Model.installed(), headroomMB: Int(budget / 1_048_576) * 3 / 4,
                constrained: constrained, hint: hint,
                slow: Set(slowUntil.filter { $0.value > now }.keys), resident: resident)
            for model in candidates {
                if model != resident {
                    unload()
                    context = model.url.path.withCString { VXCompanionWhisperOpen($0) }
                    if context != nil { resident = model }
                }
                guard let context else { continue }
                let start = ProcessInfo.processInfo.systemUptime
                defer {
                    lastUse = start
                    worker.asyncAfter(deadline: .now() + (constrained ? 3 : 20)) { [self] in
                        if lastUse == start { unload() }
                    }
                }
                var result = VXWhisperResult()
                let threads = min(constrained ? 2 : 4, max(1, ProcessInfo.processInfo.activeProcessorCount - 2))
                let status = pcm.withUnsafeBufferPointer { samples in
                    prompt.withCString {
                        VXWhisperTranscribe(context, request, samples.baseAddress, Int32(samples.count),
                                            $0, Int32(threads), &result)
                    }
                }
                if status == 1 { throw CancellationError() }
                guard status == 0, let ptr = result.text, let text = String(validatingUTF8: ptr) else {
                    unload()
                    throw Failure.decode
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                if elapsed > max(1, 0.85 * Double(pcm.count) / 16_000) {
                    slowUntil[model.family] = start + 120
                } else {
                    slowUntil[model.family] = nil
                }
                var language = result.language.map { String(cString: $0) }
                if language == "zh", let hint, Locale(identifier: hint).language.script?.identifier == "Hant" {
                    language = "zh-Hant"
                }
                let words = Self.words(text, tokens: UnsafeBufferPointer(start: result.tokens, count: Int(result.count)))
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let suppressed = trimmed.isEmpty || trimmed == prompt || words.isEmpty
                return Fragment(text: suppressed ? "" : trimmed, language: language,
                                words: suppressed ? [] : words, model: model.name)
            }
            unload()
            throw Failure.unavailable
        }

        static func words(_ text: String, tokens: UnsafeBufferPointer<VXWhisperToken>) -> [Word] {
            var words: [Word] = []
            var index = 0
            text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { word, range, _, _ in
                guard let word, word.contains(where: { !$0.isWhitespace }) else { return }
                let lower = text.utf8.distance(from: text.startIndex, to: range.lowerBound)
                let upper = lower + word.utf8.count
                while index < tokens.count && tokens[index].pastByte <= lower { index += 1 }
                var end = index
                while end < tokens.count && tokens[end].firstByte < upper { end += 1 }
                guard end > index else { return }
                let confidence = tokens[index..<end].reduce(Float(0)) { $0 + $1.confidence } / Float(end - index)
                let start = max(words.last?.start ?? 0, Double(tokens[index].startMS) / 1000)
                words.append(Word(text: word, start: start, end: max(start, Double(tokens[end - 1].endMS) / 1000),
                                  confidence: confidence))
            }
            return words
        }
    }
}
