import Foundation
import OSLog
import simd

/// Map the existing language model's validated controls to the trained
/// embeddings. Stay in one manner for a clause, across TTS packet boundaries.
struct OpenANIDirection {
    private var memory = SIMD4<Float>(0, 0.24, 0, 0)
    private var phrase = -1
    private var phase = ""
    private(set) var admitted: MotionAction?
    private var gesture: (name: String, first: Int, end: Int)?
    private(set) var style = 54

    mutating func observe(_ c: MotionContext, intent: CompanionEmotionIntent?, mode: String,
                          dt: Float, frame: Int, command: MotionAction? = nil) {
        let affect = c.affect ?? EmotionState(c.valence, c.arousal)
        let confidence = max(c.confidence, intent?.confidence ?? 0)
        let sample = SIMD4(affect.valence, affect.arousal, affect.dominance, confidence)
        let weight: Float = 1 - exp(-dt * (intent != nil ? 3.0 : 0.6))
        memory += (sample - memory) * weight
        if phase != mode || phrase != c.phraseRevision || c.affection == .boundary || c.affection == .support {
            phase = mode
            phrase = c.phraseRevision
            let energy = c.style.energy + memory.w * (0.45 * (memory.y - 0.35) + 0.15 * memory.x + 0.2 * memory.z)
            let role = intent?.phrase ?? c.phrase
            if mode == "thinking" || mode == "interrupted" || c.affection == .boundary ||
                c.affection == .support || role == .support || c.listenerIntent == .support {
                style = 54
            } else if mode == "listening" {
                style = c.listenerIntent == .celebration || energy > 0.8 ? 41 : 54
            } else if mode == "speaking" {
                style = role == .celebration || energy >= 0.88 ? 18 : 54
            } else if let arrival = c.arrival, arrival.engaged {
                style = arrival.style
            } else { style = 54 }
        }
        let accepted = c.selecting || c.affection == .boundary || c.affection == .support ? nil : command
        if admitted != accepted {
            gesture = nil
            admitted = accepted
            if let accepted { order([accepted], context: c, frame: frame) }
        }
    }

    mutating func order(_ actions: [MotionAction], context c: MotionContext, frame: Int) {
        guard !c.selecting, c.affection != .boundary, c.affection != .support else { gesture = nil; return }
        for a in actions {
            if a.intimate && (!c.receptive || (c.suggested && c.affection == .none)) { continue }
            let name: String
            switch a {
            case .wave: name = c.style == .lively ? "wave-high" : "wave"
            case .heart: name = c.style == .shy ? "heart-cheek" : "heart"
            case .blowKiss: name = "heart-send"
            case .adjustOutfit: name = "hem"
            default: continue
            }
            if let current = gesture, current.name == name, current.end > frame { return }
            gesture = (name, frame, frame + Int(a.seconds * 30))
            return
        }
    }

    mutating func cancel() { gesture = nil; admitted = nil }

    func condition(at frame: Int, names: [String]) -> (id: Int, cue: [Float]) {
        guard let g = gesture, g.first - 12 <= frame, frame < g.end,
              let i = names.firstIndex(of: g.name) else { return (0,[0,0]) }
        return (i + 1, [Float(frame - g.first) / 120, Float(g.end - frame) / 120])
    }
}

/// All time is in absolute 30 Hz source frames. Speech uses the audible PCM
/// clock exclusively. Lookahead switches to a new epoch on every interruption.
@MainActor final class OpenANIPerformance {
    private static let log = Logger(subsystem: "org.xythera", category: "OpenANI")
    private let models: any OpenANIInference
    private let poses = OpenANIPoseBuffer()
    private let audio = OpenANIAudioBuffer()
    private var direction = OpenANIDirection()
    private var openingArms: [[Int: simd_quatf]] = []
    private var recordedAt = -1

    /// Capture the visible pose during asynchronous model loading at 30 Hz.
    /// Once production has started, only decoded model frames feed back.
    func recordOpening(_ arms: @autoclosure () -> [Int: simd_quatf]) {
        guard enabled, poses.lastFrame == nil, Int(cursor) != recordedAt else { return }
        recordedAt = Int(cursor)
        openingArms.append(arms())
        if openingArms.count > 4 { openingArms.removeFirst() }
    }

    private func initialHistory(_ rest: [Float]) -> [Float] {
        guard !openingArms.isEmpty else { return rest }
        var values = rest
        for t in 0..<4 {
            for (j,q) in openingArms[max(0, openingArms.count - 4 + t)] where (0..<61).contains(j) {
                let axes = simd_float3x3(q)
                let k = 370*t + 4 + 6*j
                for n in 0..<3 {
                    values[k+n] = axes.columns.0[n]
                    values[k+3+n] = axes.columns.1[n]
                }
            }
        }
        return values
    }
    private var steering = OpenANISteering()
    private var metadata: OpenANIMetadata?
    private var worker: Task<Void, Never>?
    private var epoch: UInt64 = 0
    private var start: Int?
    private var cursor: Double = 0
    private var next = 0
    private var partial: (first: Int, count: Int)?
    private var underrun: Float = 0
    private var interruptTime: Float = 0
    private var styleContext = MotionContext()
    private var intent: CompanionEmotionIntent?
    private var garment: [Float] = []
    private var facing: [Float] = []
    private var directionModeIsListening = false
    private var enabled = false
    private var loading = false
    private var attempted = false
    private var failures = 0
    private var lastTrim = 0
    private let seed: UInt64
    private(set) var generatedWindows = 0
    private(set) var generatedVoice = false

    private let folder: URL?
    init(resources: URL? = nil, models: any OpenANIInference = OpenANIModels(),
         seed: UInt64 = .random(in: 1 ... .max)) {
        self.seed = seed
        self.models = models
        let url = resources?.appendingPathComponent("CompanionAssets/OpenANI", isDirectory: true)
            ?? ModelFiles.shared.url("CompanionAssets/OpenANI")
        folder = url.flatMap { FileManager.default.fileExists(atPath: $0.appendingPathComponent("metadata.json").path) ? $0 : nil }
    }

    private func loadIfNeeded() {
        guard !attempted, let folder else { return }
        attempted = true
        loading = true
        Task { [weak self, models] in
            do {
                let meta = try await models.load(folder)
                guard let self else { return }
                self.loading = false
                guard self.poses.configure(offsets: meta.offsets, faceChannels: meta.faceChannels, rest: meta.rest)
                else { throw OpenANIError.invalidMetadata }
                self.metadata = meta
                self.next = max(self.next, Int(self.cursor))
            } catch {
                self?.loading = false
                self?.audio.reset()
                Self.log.error("Unavailable OpenANI pack: \(String(describing: error), privacy: .public)")
            }
        }
    }

    func prepare(intent: CompanionEmotionIntent?) {
        self.intent = intent
    }

    func append(_ pcm: [Float], sampleRate: Int, endsPhrase: Bool) {
        guard folder != nil, sampleRate == 24_000, !pcm.isEmpty, metadata != nil || loading || !attempted else { return }
        let opening = start == nil
        audio.append(pcm, sampleRate: sampleRate, endsPhrase: endsPhrase)
        if opening {
            invalidate(after: Int(cursor))
            start = next
            direction.observe(styleContext, intent: intent, mode: "speaking", dt: 0, frame: next)
        } else if let p = partial, p.first + 10 > Int(cursor), audio.availableFrames > p.count {
            invalidate(after: max(Int(cursor), p.first - 1))
        }
        schedule()
    }

    func endSpeech(interrupted: Bool = false) {
        let active = start != nil
        if active {
            invalidate(after: Int(cursor))
            if interrupted { interruptTime = 0.35 }
            audio.reset()
        }
        generatedVoice = false
        start = nil
        intent = nil
        direction.cancel()
        underrun = 0
        lastTrim = 0
    }

    func resetCharacter(keepAudio: Bool) {
        if !keepAudio { endSpeech(interrupted: true) }
        cancelWorker()
        poses.reset()
        recordedAt = -1
        openingArms.removeAll()
        direction = OpenANIDirection()
        steering = OpenANISteering()
        styleContext = MotionContext()
        garment = []
        next = Int(cursor)
        facing = []
        partial = nil
        generatedVoice = false
        enabled = false
    }

    private func cancelWorker() {
        epoch &+= 1
        worker?.cancel()
        worker = nil
    }

    private func invalidate(after frame: Int) {
        cancelWorker()
        poses.rewind(afterFrame: frame)
        next = frame + 1
        partial = nil
        facing = poses.faceHistory ?? []
    }

    func advance(dt: Float, playback: Double?, phase: String, context: MotionContext,
                 intent heard: CompanionEmotionIntent?, garment: [Float], active: Bool,
                 command: MotionAction? = nil) -> OpenANIPose? {
        guard folder != nil else { return nil }
        let dt = dt.isFinite ? min(0.1, max(0, dt)) : 0
        if !active {
            if enabled {
                invalidate(after: Int(cursor))
                enabled = false
                generatedVoice = false
            }
            return nil
        }
        loadIfNeeded()
        guard loading || metadata != nil else { return nil }
        enabled = true
        styleContext = context
        directionModeIsListening = phase == "listening"
        self.garment = garment
        if let start {
            if let playback, playback.isFinite, (0...86400).contains(playback) {
                let elapsed = playback * 30
                cursor = max(cursor, Double(start) + elapsed)
                underrun = 0
                if Int(elapsed) - lastTrim >= 12 {
                    lastTrim = Int(elapsed)
                    audio.discard(beforeFrame: lastTrim)
                }
            } else { underrun += dt }
        } else { cursor += Double(dt) * 30 }
        interruptTime = max(0, interruptTime - dt)
        let mode = start != nil ? "speaking" : interruptTime > 0 ? "interrupted" : phase
        // Keep the current interpolation bracket immutable. Only an admitted
        // director command can condition a future window, never a raw LLM cue.
        let previous = direction.admitted
        let boundary = min(Int(cursor) + 2, poses.lastFrame ?? Int(cursor))
        direction.observe(context, intent: heard ?? intent, mode: mode, dt: dt,
                          frame: max(Int(cursor), boundary + 1), command: command)
        if previous != direction.admitted {
            if boundary >= Int(cursor), next > boundary {
                invalidate(after: boundary)
            } else if worker != nil {
                // During cold start or starvation there may be no future keys
                // to rewind. Replace the in-flight request at the same frame.
                cancelWorker()
            }
        }
        if let partial, partial.first <= Int(cursor) { self.partial = nil }
        schedule()
        if underrun > 0.06 { return nil }
        return poses.sample(time: cursor / 30)
    }

    private func schedule() {
        guard enabled, worker == nil, let meta = metadata, garment.count == 144 else { return }
        if next + 12 <= Int(cursor) { next = Int(cursor) }
        let first = next
        let voice = start.map { first - $0 }
        if let voice {
            guard voice < audio.availableFrames, first <= Int(cursor) + 36 else { return }
            // Wait for real audio context before forecasting a window with
            // zero-padded lookahead, unless the live playback deadline is imminent.
            if voice == 0, audio.availableFrames < 6, first > Int(cursor) + 1 { return }
            if voice > 0, voice + 23 > audio.availableFrames, first > Int(cursor) + 5 { return }
        } else if first > Int(cursor) + 9 { return }
        let gesture = direction.condition(at: first, names: meta.gestures)
        // Match openani_producer.py: gently pull autoregressive history toward
        // the neutral rest pose every window so free-running idle and long
        // turns cannot random-walk out-of-distribution.
        let rawHistory = poses.bodyHistory ?? initialHistory(meta.rest)
        let leash: Float = gesture.id > 0 ? 0.025 : (voice != nil ? 0.06 : 0.08)
        let history: [Float]
        if poses.bodyHistory != nil, rawHistory.count == meta.rest.count {
            history = zip(rawHistory, meta.rest).map { $0 + leash * ($1 - $0) }
        } else {
            history = rawHistory
        }
        let faceHistory = facing.count == 208 ? facing : Array(repeating: meta.faceMean, count: 4).flatMap { $0 }
        let root = poses.root
        var goal = steering
        let request = OpenANIRequest(first: first, voiceFrame: voice, history: history, faceHistory: faceHistory,
            garment: garment, anchor: [sin(root.z), 1 - cos(root.z), 3 * root.x, 3 * root.y],
            command: goal.command(root), cue: gesture.cue, style: direction.style < meta.bodyStyles - 1 ? direction.style : 0,
            gesture: gesture.id, listening: start == nil && directionModeIsListening,
            seed: seed &+ UInt64(first))
        worker = Task(priority: .userInitiated) { [weak self, models, audio, epoch] in
            do {
                let packet = try await models.generate(request, audio: audio)
                guard let self, self.epoch == epoch, !Task.isCancelled else { return }
                self.worker = nil
                if first + 12 <= Int(self.cursor) { self.next = Int(self.cursor); return }
                if voice != nil, !packet.complete, packet.available < audio.availableFrames, first > Int(self.cursor) {
                    return
                }
                guard self.poses.append(startFrame: first, body: packet.body, face: packet.face,
                                        conditionedHistory: request.history)
                else { throw OpenANIError.invalidPose }
                self.openingArms.removeAll()
                self.generatedWindows += 1
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-companion-openani-trace"),
                   self.generatedWindows <= 3 || self.generatedWindows.isMultiple(of: 30) {
                    print("OpenANI accepted", self.generatedWindows, "frame", first,
                          "voice", packet.voiced, "body", packet.body.count, "face", packet.face.count)
                }
                #endif
                self.failures = 0
                self.steering = goal
                self.facing = packet.voiced ? Array(packet.face.suffix(208)) : []
                if voice != nil {
                    if packet.voiced { self.generatedVoice = true }
                    if !packet.complete { self.partial = (first, packet.available) }
                }
                self.next = first + 12
            } catch {
                guard let self, self.epoch == epoch, !Task.isCancelled else { return }
                self.worker = nil
                self.failures += 1
                Self.log.error("Rejected OpenANI window: \(String(describing: error), privacy: .public)")
                if self.failures >= 3 {
                    self.endSpeech()
                    self.metadata = nil
                }
            }
        }
    }
}
