import AVFoundation
import Foundation
import CryptoKit

actor NeuralVoice: SpeechSynthesizing {
    static let shared = NeuralVoice()
    private let folder = Bundle.main.resourceURL?.appendingPathComponent("Kokoro")
    private lazy var frontend = SpeechFrontend(folder: folder)
    private var release: Task<Void, Never>?
    private var expireStandby: Task<Void, Never>?
    private var verifiedEnglishCache: URL?

    enum Failure: Error { case unsupportedLanguage, unavailable, invalidInput, inference }

    /// Pull-based stream. No background producer can outrun playback or keep
    /// generating subsequent phrases after the reader goes away.
    private actor Reader {
        let owner: NeuralVoice
        let text: String
        let language: String
        let dna: VoiceDNA
        let speed: Float
        let context: SpeechContext
        private var runs: ArraySlice<SpeechFrontend.Run>?
        private var envelope: ContextualVocalEnvelope?
        private var bilingual = false

        init(owner: NeuralVoice, text: String, language: String, dna: VoiceDNA, speed: Float, context: SpeechContext) {
            self.owner = owner
            self.text = text
            self.language = language
            self.dna = dna
            self.speed = speed
            self.context = context
        }

        func next() async throws -> SpeechChunk? {
            try Task.checkCancellation()
            if runs == nil {
                let prepared = try await owner.prepare(text, language: language)
                envelope = ContextualVocalEnvelope(text: text, language: language, parts: prepared.map(\.text),
                                                   dna: dna, speed: speed, context: context)
                bilingual = prepared.contains { $0.language != prepared.first?.language }
                runs = prepared[...]
            }
            guard let run = runs?.popFirst() else { return nil }
            guard let (delivery, timeline) = envelope?.next(run.text, dna: dna, speed: speed,
                                                            final: runs?.isEmpty == true) else { throw Failure.invalidInput }
            let ticket = UInt64.random(in: 1...UInt64.max)
            return try await withTaskCancellationHandler {
                let chunk = try await owner.synthesize(run, dna: dna, delivery: delivery, timeline: timeline,
                                                       ticket: ticket, bilingual: bilingual)
                try Task.checkCancellation()
                return chunk
            } onCancel: {
                VXCancelSpeech(ticket)
            }
        }
    }

    nonisolated func stream(_ text: String, language: String, dna: VoiceDNA, speed: Float = 1,
                            context: SpeechContext = .init()) -> AsyncThrowingStream<SpeechChunk, Error> {
        let reader = Reader(owner: self, text: text, language: language, dna: dna, speed: speed, context: context)
        return AsyncThrowingStream(unfolding: { try await reader.next() })
    }

    private func prepare(_ text: String, language: String) throws -> [SpeechFrontend.Run] {
        try Task.checkCancellation()
        guard ["zh","en","ja","ko"].contains(String(language.prefix(2)).lowercased()) ||
                MandarinLanguageProfile.isTaiwan(language) else {
            throw Failure.unsupportedLanguage
        }
        guard MemoryGovernor.shared.canRunNeuralTTS() else { throw Failure.unavailable }
        let runs = frontend.prepare(text, language: language, maxPhones: 150, taiwanVoice: true)
        try Task.checkCancellation()
        guard !runs.isEmpty else { throw Failure.invalidInput }
        return runs
    }

    func unloadNow() {
        release?.cancel()
        release = nil
        expireStandby?.cancel()
        expireStandby = nil
        VXUnloadVoice()
        MandarinG2PW.shared.unload()
    }

    struct TimedLine: Sendable {
        let wav: Data
        let gestures: [String]
        let frames: [Int64]
    }

    func render(_ text: String, language: String, dna: VoiceDNA, speed: Float = 1) async -> Data? {
        await renderForCompanion(text, language: language, dna: dna, speed: speed)?.wav
    }

    func renderForCompanion(_ text: String, language: String, dna: VoiceDNA, speed: Float = 1) async -> TimedLine? {
        var pcm = Data()
        var phones = [String](), frames = [Int64]()
        do {
            for try await chunk in stream(text, language: language, dna: dna, speed: speed) {
                try Task.checkCancellation()
                guard pcm.count + chunk.samples.count * 2 <= 48_000 * 600 else { return nil }
                chunk.samples.withUnsafeBytes { pcm.append(contentsOf: $0) }
                if chunk.frames.isEmpty {
                    phones.append("")
                    frames.append(Int64(chunk.samples.count))
                } else {
                    phones += chunk.phones
                    frames += chunk.frames
                }
            }
        } catch { return nil }
        guard !Task.isCancelled, !pcm.isEmpty else { return nil }
        var wav = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
        }
        wav.append(contentsOf: "RIFF".utf8)
        append(UInt32(36 + pcm.count))
        wav.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(24000)); append(UInt32(48000)); append(UInt16(2)); append(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        append(UInt32(pcm.count))
        wav.append(pcm)
        return TimedLine(wav: wav, gestures: phones, frames: frames)
    }

    /// Publish the English graph's existing duration tensor in a cache copy.
    /// Only graph metadata changes. Both playback and avatar use this timeline.
    private func companionEnglishTiming(from source: URL) -> URL? {
        guard let cache = FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask).first else { return nil }
        let digest = "fbae9257e1e05ffc727e951ef9b9c98418e6d79f1c9b6b13bd59f5c9028a1478"
        let output = cache.appendingPathComponent("companion-en-timed-" + digest.prefix(12) + ".onnx")
        if verifiedEnglishCache == output, FileManager.default.fileExists(atPath: output.path) { return output }
        if let data = try? Data(contentsOf: output, options: .mappedIfSafe), data.count == 92_361_164,
           SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == "fa2b6f3310ca821ef69bb910a096495d51c63d11d1ecf0dafedb63b9f3e536bf" {
            verifiedEnglishCache = output
            return output
        }
        guard let bytes = try? Data(contentsOf:source,options:.mappedIfSafe),
              SHA256.hash(data:bytes).map({ String(format:"%02x",$0) }).joined() == digest else { return nil }
        func appendVarint(_ value: Int, to out: inout Data) {
            var v = value
            while v >= 128 { out.append(UInt8(v & 127)|128); v >>= 7 }
            out.append(UInt8(v))
        }
        var i = 0
        func readVarint() -> Int? {
            var value = 0
            for step in 0..<8 {
                guard i < bytes.count else { return nil }
                let b = bytes[i]; i += 1
                value |= Int(b & 127) << (7*step)
                if b & 128 == 0 { return value }
            }
            return nil
        }
        // ModelProto.graph uses protobuf field 7; GraphProto.output is field 12.
        let newOutput = Data([10,24,47,101,110,99,111,100,101,114,47,71,97,116,104,101,114,95,111,117,116,112,117,116,95,48,18,18,10,16,8,7,18,12,10,10,18,8,117,110,107,95,95,51,53,56])
        var extra = Data([98]); appendVarint(newOutput.count,to:&extra); extra.append(newOutput)
        while i < bytes.count {
            guard let tag = readVarint() else { return nil }
            switch tag & 7 {
            case 0: guard readVarint() != nil else { return nil }
            case 1: i += 8
            case 2:
                let lengthAt = i
                guard let length = readVarint(), length <= bytes.count-i else { return nil }
                if tag >> 3 == 7 {
                    var patched = Data(); patched.reserveCapacity(bytes.count + extra.count + 4)
                    patched.append(bytes.prefix(lengthAt)); appendVarint(length + extra.count,to:&patched)
                    patched.append(bytes[i..<i+length]); patched.append(extra); patched.append(bytes.suffix(from:i+length))
                    do {
                        try patched.write(to: output, options: .atomic)
                        verifiedEnglishCache = output
                        return output
                    } catch { return nil }
                }
                i += length
            case 5: i += 4
            default: return nil
            }
        }
        return nil
    }

    private func synthesize(_ run: SpeechFrontend.Run, dna: VoiceDNA,
                            delivery: SpeechProsody, timeline: ContextualVocalEnvelope.Timeline?,
                            ticket: UInt64, bilingual: Bool) throws -> SpeechChunk {
                                let workload = ComputeResourceCoordinator.shared.begin(.tts)
                                defer { withExtendedLifetime(workload) {} }
        try Task.checkCancellation()
        let memory = MemoryGovernor.shared.snapshot()
        #if targetEnvironment(simulator)
        let hasRoom = memory.availableHeadroomBytes > 1_073_741_824 || memory.availableHeadroomBytes == 0
        #else
        let hasRoom = memory.availableHeadroomBytes > 1_073_741_824
        #endif
        let keepAlternate = hasRoom && bilingual && memory.tier == .normal && !memory.heatLimited
            && !memory.lowPowerMode && memory.physicalMemoryBytes >= 6_000_000_000
        let chinese = run.language.hasPrefix("zh")
        guard MemoryGovernor.shared.canRunNeuralTTS(snapshot: memory),
              let name = dna.style(run.language),
              let source = ModelFiles.shared.url("Kokoro/" + (chinese ? "1.1-zh.onnx" : "1.0.onnx")),
              let bank = ModelFiles.shared.url("Kokoro/" + name + ".bin")
                .flatMap({ try? Data(contentsOf: $0, options: .mappedIfSafe) })
        else { throw Failure.unavailable }
        guard (3...511).contains(run.ids.count), run.ids.first == 0, run.ids.last == 0,
              run.ids.count == run.phones.unicodeScalars.count + 2,
              run.ids.dropFirst().dropLast().allSatisfy({ (1...177).contains($0) })
        else { throw Failure.invalidInput }
        let timed = chinese ? source : companionEnglishTiming(from: source)
        release?.cancel()
        expireStandby?.cancel()
        defer {
            if keepAlternate {
                expireStandby = Task {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    if !Task.isCancelled { VXReleaseStandbyVoice() }
                }
            }
            let interval = MemoryGovernor.shared.neuralTTSIdleUnloadInterval()
            release = Task {
                do { try await Task.sleep(for: interval) } catch { return }
                if !Task.isCancelled {
                    VXUnloadVoice()
                    MandarinG2PW.shared.unload()
                }
            }
        }
        var ids = run.ids
        let tokens = [""] + run.phones.unicodeScalars.map(String.init) + [""]
        // Some quantized short sequences produce a non-finite waveform. Retry
        // with space tokens as right context, retaining the same voice and speed.
        for attempt in 0...1 {
            try Task.checkCancellation()
            if attempt == 1 {
                guard ids.count < 50, timed != nil else { break }
                ids.insert(contentsOf: repeatElement(16, count: 42), at: ids.count - 1)
            }
            let length = ids.count
            let row = length - 2
            guard bank.count >= (row + 1) * 1024 else { throw Failure.unavailable }
            var style = [Float](repeating: 0, count: 256)
            _ = style.withUnsafeMutableBytes { bank.copyBytes(to: $0, from: row*1024..<(row+1)*1024) }
            var count = 0
            var timing = [Int64](repeating: 0, count: length)
            let pcm: UnsafeMutablePointer<Int16>?
            if let timed {
                pcm = VXRenderSpeech(ticket, keepAlternate ? 1 : 0, timed.path, &ids, length, &style, delivery.rate, &count, &timing)
            } else {
                pcm = VXRenderSpeech(ticket, keepAlternate ? 1 : 0, source.path, &ids, length, &style, delivery.rate, &count, nil)
                timing.removeAll()
            }
            guard let pcm else { continue }
            defer { free(pcm) }
            try Task.checkCancellation()
            if attempt == 1 {
                // Padding can itself produce voiced samples. Exclude the entire
                // synthetic right context using this invocation's exact tensor.
                guard timing.allSatisfy({ (0...3600).contains($0) }),
                      timing.reduce(0, +) * 600 == count else { break }
                timing = Array(timing.prefix(tokens.count - 1)) + [0]
                count = Int(timing.reduce(0, +)) * 600
            }
            var waveform = Array(UnsafeBufferPointer(start: pcm, count: count))
            try ContextualVocalEnvelope.apply(&waveform, text: run.text, tokens: tokens,
                                               durations: &timing, timeline: timeline)
            if let chunk = SpeechChunk(text: run.text, language: run.language, approximate: run.approximate,
                                       prosody: delivery, waveform: waveform, tokens: tokens, durations: timing,
                                       delivery: timeline) {
                return chunk
            }
        }
        try Task.checkCancellation()
        throw Failure.inference
    }
}

/// Schedules consecutive buffers on a single sample clock. The active call,
/// avatar or preview owns the session category and microphone configuration.
@MainActor final class VoicePlayback {
    struct Segment {
        let line: AVSpeechUtterance
        let language: String
        let dna: VoiceDNA
        let speed: Float
        var context = SpeechContext()
    }

    private final class Request {
        let segment: Segment
        var id: ObjectIdentifier { ObjectIdentifier(segment.line) }
        var complete = false
        var pending = 0
        /// What the engine has made so far, against the clock.
        var made = 0.0, opening = 0.0, began: TimeInterval?
        let expected: Double
        init(_ segment: Segment) {
            self.segment = segment
            expected = segment.line.speechString.reduce(0.0) { $0 + ($1.isIdeographic || $1.isKana || $1.isHangul ? 0.24 : $1.isLetter || $1.isNumber ? 0.068 : 0.02) } / Double(max(0.5, segment.speed))
        }
    }

    private struct Scheduled {
        let serial: UInt64
        let start: Int64
        let offset: Int64
        let request: Request
        let chunk: SpeechChunk
    }

    private static weak var owner: VoicePlayback?
    private let provider: any SpeechSynthesizing
    private var queue = [Request]()
    private var scheduled = [Scheduled]()
    private var worker: Task<Void, Never>?
    private var meter: Task<Void, Never>?
    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var serial: UInt64 = 0
    /// How often speech ran out in the middle.
    private(set) var dry = 0
    /// Speech that ran dry once waits for more before it goes on.
    private var floor = 0.45
    private var scheduledEnd: Int64 = 0
    private var presented: Scheduled?
    private var cumulativeEnd: Int64 = 0
    // When an underrun restarts the node, the response sample clock keeps
    // its place until the first meter tick presents the next buffer.
    var currentSampleOffset: Int64 { presented?.offset ?? scheduled.first?.offset ?? cumulativeEnd }
    var onScheduled: ((SpeechChunk) -> Void)?
    var onOutput: ((CGFloat, CGFloat) -> Void)?
    var onChunk: ((SpeechChunk) -> Void)?
    var onChange: (() -> Void)?
    var onUnavailable: (() -> Void)?
    var onEnd: ((ObjectIdentifier) -> Void)?
    var audible: Bool { !scheduled.isEmpty && node?.isPlaying == true && engine?.isRunning == true }
    var isEmpty: Bool { queue.isEmpty }

    init(provider: any SpeechSynthesizing = ExpressiveVoice.shared) {
        self.provider = provider
    }

    private var sampleTime: Int64 {
        guard let node, let time = node.lastRenderTime, let played = node.playerTime(forNodeTime: time)
        else { return 0 }
        return max(0, played.sampleTime - Int64(node.outputPresentationLatency * Double(SpeechChunk.sampleRate)))
    }

    var currentTime: TimeInterval {
        guard let presented else { return 0 }
        return min(presented.chunk.duration, Double(max(0, sampleTime - presented.start)) / Double(SpeechChunk.sampleRate))
    }

    /// Continuous hardware playback time across consecutive buffers, without
    /// waiting for the periodic meter tick to advance `presented`.
    var currentPlaybackTime: TimeInterval {
        let now = sampleTime
        if let active = scheduled.last(where: { $0.start <= now }) {
            let local = min(Int64(active.chunk.samples.count), max(0, now - active.start))
            return Double(active.offset + local) / Double(SpeechChunk.sampleRate)
        }
        if let first = scheduled.first {
            return Double(first.offset) / Double(SpeechChunk.sampleRate)
        }
        return Double(cumulativeEnd) / Double(SpeechChunk.sampleRate)
    }

    func append(_ segment: Segment) {
        if let previous = Self.owner, previous !== self {
            let last = previous.queue.last?.id
            previous.cancel()
            if let last { previous.onEnd?(last) }
        }
        Self.owner = self
        queue.append(Request(segment))
        pump()
    }

    func cancel() {
        if Self.owner === self { Self.owner = nil }
        worker?.cancel()
        worker = nil
        queue.removeAll()
        cumulativeEnd = 0
        floor = 0.45
        stopEngine()
    }

    private func stopEngine() {
        meter?.cancel()
        meter = nil
        scheduled.removeAll()
        presented = nil
        node?.stop()
        engine?.stop()
        node = nil
        engine = nil
        scheduledEnd = 0
    }

    private var scheduledSamples: Int {
        scheduled.reduce(0) { $0 + $1.chunk.samples.count }
    }

    /// The voice model hands over speech while it is still making it. Starting on the first tenth of a second leaves
    /// gaps in the middle of words, so hold back exactly what the rest of the reply will need at the pace seen so far.
    private func enough(_ request: Request, _ provider: SpeechChunk.Provider) -> Bool {
        guard provider == .zonos, !queue.allSatisfy(\.complete) else { return true }
        let held = Double(scheduledSamples) / Double(SpeechChunk.sampleRate)
        guard held >= floor, let began = request.began else { return false }
        let later = request.made - request.opening
        guard later > 0 else { return request.complete }
        let pace = later / max(0.001, ProcessInfo.processInfo.systemUptime - began)
        return held >= Self.reserve(pace: pace, left: queue.filter { !$0.complete }.reduce(0) { $0 + max(0, $1.expected - $1.made) }, floor: floor)
    }
    nonisolated static func reserve(pace: Double, left: Double, floor: Double) -> Double {
        guard pace.isFinite, pace > 0 else { return 4 }
        return min(4, max(floor, left * (1.1 / pace - 1)))
    }

    private func pump() {
        guard worker == nil, let request = queue.first(where: { !$0.complete }) else { return }
        let item = request.segment
        var context = item.context
        if item.line.postUtteranceDelay > 0 { context.pauseOverride = item.line.postUtteranceDelay }
        let stream = provider.stream(item.line.speechString, language: item.language, dna: item.dna,
                                     speed: item.speed, context: context)
        worker = Task { [weak self] in
            var iterator = stream.makeAsyncIterator()
            var delivered = false
            do {
                while !Task.isCancelled {
                    // Stay up to eight seconds ahead, so the next sentence is ready before this one ends.
                    while (self?.scheduledSamples ?? 0) >= 192_000 || (self?.scheduled.count ?? 0) >= 48 {
                        try await Task.sleep(for: .milliseconds(16))
                    }
                    guard self != nil, let chunk = try await iterator.next() else { break }
                    try Task.checkCancellation()
                    try self?.schedule(chunk, request: request)
                    delivered = true
                }
            } catch {
                // A partially heard phrase must never be re-enqueued from its start.
                if Task.isCancelled { return }
                if delivered { self?.onUnavailable?() }
            }
            guard let self, !Task.isCancelled else { return }
            request.complete = true
            self.worker = nil
            if !delivered { self.onUnavailable?() }
            else if self.node?.isPlaying == false, self.enough(request, .zonos) || self.queue.allSatisfy(\.complete) { self.start() }
            self.advance()
        }
    }

    private func schedule(_ chunk: SpeechChunk, request: Request) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(SpeechChunk.sampleRate), channels: 1),
              !chunk.samples.isEmpty, chunk.samples.count <= 2_208_000,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk.samples.count)),
              let channel = buffer.floatChannelData?[0] else { throw NeuralVoice.Failure.invalidInput }
        buffer.frameLength = buffer.frameCapacity
        for i in chunk.samples.indices { channel[i] = Float(chunk.samples[i]) / 32768 }
        if engine == nil {
            let graph = AVAudioEngine()
            let player = AVAudioPlayerNode()
            guard graph.outputNode.outputFormat(forBus: 0).sampleRate > 0 else { throw NeuralVoice.Failure.unavailable }
            graph.attach(player)
            try graph.connectNode(player, to: graph.mainMixerNode, format: format)
            graph.prepare()
            try graph.start()
            engine = graph
            node = player
        }
        guard let node, engine?.isRunning == true else { throw NeuralVoice.Failure.unavailable }
        serial &+= 1
        let ticket = serial
        request.pending += 1
        request.made += chunk.duration
        if request.began == nil { request.began = ProcessInfo.processInfo.systemUptime; request.opening = chunk.duration }
        let start = scheduled.isEmpty ? 0 : max(sampleTime, scheduledEnd)
        scheduled.append(Scheduled(serial: ticket, start: start, offset: cumulativeEnd, request: request, chunk: chunk))
        scheduledEnd = start
        scheduledEnd += Int64(chunk.samples.count)
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in self?.played(ticket) }
        }
        // Expose queued PCM before starting the first buffer. Inference is
        // asynchronous and must never hold up the player's render callback.
        cumulativeEnd += Int64(chunk.samples.count)
        onScheduled?(chunk)
        guard self.node === node, scheduled.last?.serial == ticket else { throw CancellationError() }
        guard node.isPlaying || enough(request, chunk.provider) else { return }
        if !node.isPlaying {
            do { try node.playAudio() }
            catch {
                for entry in scheduled { entry.request.pending -= 1 }
                stopEngine()
                throw error
            }
        }
        watch()
    }

    private func start() {
        guard let node, !scheduled.isEmpty, engine?.isRunning == true else { return }
        do { try node.playAudio(); watch() }
        catch { cancel(); onUnavailable?() }
    }

    private func watch() {
        if meter == nil {
            meter = Task { [weak self] in
                while !Task.isCancelled && self != nil {
                    self?.tick()
                    do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                }
            }
        }
    }

    private func tick() {
        guard !scheduled.isEmpty else { return }
        guard audible else {
            let last = queue.last?.id
            cancel()
            onUnavailable?()
            if let last { onEnd?(last) }
            return
        }
        let now = sampleTime
        guard let active = scheduled.last(where: { $0.start <= now }) else { return }
        if presented?.serial != active.serial {
            presented = active
            onChunk?(active.chunk)
            guard presented?.serial == active.serial else { return }
            onChange?()
        }
        guard let onOutput, presented?.serial == active.serial else { return }
        let pcm = active.chunk.samples
        let end = min(pcm.count, Int(now - active.start))
        guard end > 0 else { onOutput(0, 0); return }
        let signal = pcm[max(0, end - 960)..<end].map { Float($0) / 32768 }
        let rms = sqrt(signal.reduce(Float(0)) { $0 + $1 * $1 } / Float(signal.count))
        let pitch = rms > 0.008 ? VoiceAudioInput.frequency(signal, count: signal.count, rate: 24000) : 0
        onOutput(min(1, CGFloat(rms) * 6), pitch)
    }

    private func played(_ ticket: UInt64) {
        guard let index = scheduled.firstIndex(where: { $0.serial == ticket }) else { return }
        for buffer in scheduled.prefix(index + 1) { buffer.request.pending -= 1 }
        scheduled.removeFirst(index + 1)
        if scheduled.isEmpty {
            // An underrun breaks the sample timeline. Start the next buffer
            // from frame zero rather than reusing a clock that ran through it.
            node?.stop()
            meter?.cancel()
            meter = nil
            scheduledEnd = 0
            presented = nil
            if !queue.allSatisfy(\.complete) { floor = min(1.8, floor * 2); dry += 1 }
            onOutput?(0, 0)
            onChange?()
        } else {
            tick()
        }
        advance()
    }

    private func advance() {
        while let first = queue.first, first.complete && first.pending == 0 {
            queue.removeFirst()
            if queue.isEmpty {
                if Self.owner === self { Self.owner = nil }
                stopEngine()
            }
            onEnd?(first.id)
        }
        pump()
    }

    deinit {
        worker?.cancel()
        meter?.cancel()
    }
}
