import AVFoundation
import Foundation

/// Volatile, completed pairs only. An instance belongs to a single workspace
/// generation and thread. Audio, diagnostics and emotional cues are never saved.
@MainActor final class VoiceDialogue {
    enum Route: Hashable { case device, cloud, provider(String) }
    enum Surface: Hashable { case voice, avatar(String), dot(String) }
    private struct Exchange {
        let source: Surface
        let messages: [LocalTurn]
    }
    private var entries: [Route: [Exchange]] = [:]
    private var recentAvatar: [Route: String] = [:]

    func clear(avatar id: String) {
        for key in Array(entries.keys) {
            entries[key]?.removeAll { $0.source == .avatar(id) }
            if recentAvatar[key] == id { recentAvatar[key] = nil }
        }
    }

    func clear() {
        entries.removeAll()
        recentAvatar.removeAll()
    }

    func append(_ question: String, _ reply: String, from source: Surface, via route: Route) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let a = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !a.isEmpty else { return }
        let time = Int64(Date().timeIntervalSince1970 * 1000)
        let pair = Exchange(source: source, messages: [
            LocalTurn(role: "user", content: String(q.prefix(320)), at: time),
            LocalTurn(role: "assistant", content: String(a.prefix(480)), at: time)
        ])
        if case let .avatar(id) = source { recentAvatar[route] = id }
        entries[route] = Array(((entries[route] ?? []) + [pair]).suffix(18))
    }

    func turns(for target: Surface, via route: Route, otherSurfaceOnly: Bool = false) -> [LocalTurn] {
        let allowed = (entries[route] ?? []).filter { entry in
            if entry.source == target { return !otherSurfaceOnly }
            switch (target, entry.source) {
            case (.voice, .avatar(let id)): return id == recentAvatar[route]
            case (.avatar, .voice): return true
            default: return false
            }
        }
        return allowed.suffix(6).flatMap(\.messages)
    }
}

/// Studio run IDs are scoped to one call. Keep this adapter isolated from
/// personal and avatar prompts while using the same bounded exchange store.
@MainActor struct VoiceDotContext {
    private var owner: String?
    private var dialogue = VoiceDialogue()
    private(set) var conversationID = UUID()
    var sessionTurns: [LocalTurn] {
        guard let owner else { return [] }
        return dialogue.turns(for: .dot(owner), via: .cloud)
    }

    mutating func accept(_ question: String, answer: String, dot: String) {
        if let owner, owner != dot {
            conversationID = UUID()
            dialogue = VoiceDialogue()
        }
        owner = dot
        dialogue.append(question, answer, from: .dot(dot), via: .cloud)
    }

    func coherentSessionTurns(for dot: String, fallbackThread: LocalThread?) -> [LocalTurn] {
        if owner == dot { return sessionTurns }
        guard dot == "personal", fallbackThread?.bot == true, let turns = fallbackThread?.turns else { return [] }
        let cutoff = Int64((Date().timeIntervalSince1970 - 4 * 3600) * 1000)
        return Array(turns.filter {
            ($0.at ?? cutoff) >= cutoff && $0.failed != true && $0.delivery == nil && !$0.content.isEmpty
        }.suffix(6))
    }
}

/// One physical input, one sample clock, and one active audio owner. Session
/// callbacks contain no rendering, CallKit or workspace types. VoiceDraft
/// drives both on-device recognizers and the ordered acoustic analysis queue.
/// WhisperStream.Runtime and NeuralVoice retain their existing pressure-aware
/// model caches. Neither inference runtime is owned by a presentation.
@MainActor final class VoiceIntelligenceEngine {
    static let shared = VoiceIntelligenceEngine()

    struct Speaker {
        let id: String
        let name: String
        let dna: VoiceDNA

        init(id: String, name: String, personality: DotPersonality?, genome: DotGenome?) {
            self.id = id
            self.name = name
            dna = VoiceDNA(identity: id, personality: personality, genome: genome)
        }

        func delivery(question: String, audio: AudioIntelligenceContext,
                      emotion: String? = nil, intensity: Float = 0.6) -> SpeechContext {
            SpeechContext(emotion: emotion ?? audio.responseTone, intensity: intensity,
                          identity: id, userText: question, audio: audio)
        }
    }

    private lazy var capture = VoiceDraft()
    private let playback: VoicePlayback

    init(provider: any SpeechSynthesizing = ExpressiveVoice.shared) {
        playback = VoicePlayback(provider: provider)
    }
    private weak var owner: Session?
    private var lease: UUID?

    func makeSession() -> Session { Session(self) }

    private func release(_ id: UUID) {
        guard lease == id else { return }
        owner = nil
        lease = nil
        capture.onState = nil
        capture.onText = nil
        capture.onError = nil
        capture.onFinal = nil
        capture.stop()
        capture.resetConversation()
        playback.cancel()
        playback.onUnavailable = nil
        playback.onScheduled = nil
        playback.onChunk = nil
        playback.onOutput = nil
        playback.onChange = nil
        playback.onEnd = nil
        VoiceCaptureRoute.shared.release(id)
    }

    @MainActor final class Session {
        private let service: VoiceIntelligenceEngine
        private var id = UUID()
        private var input: VoiceDraft { service.capture }
        private var playback: VoicePlayback { service.playback }
        private var startTask: Task<Void, Never>?
        private var meter: Task<Void, Never>?
        private var interruption = VoiceInterruption()
        private var endpoint = VoiceEndpoint()
        private var started: TimeInterval = 0
        private var finishing: TimeInterval?
        private var echoTail: TimeInterval?
        private var text = ""
        private var speaker: Speaker?
        private var context = SpeechContext()
        private var segments = SpokenSegments()
        private var waiting: [VoicePlayback.Segment] = []
        private var lastLine: AVSpeechUtterance?
        private var playbackRoute: Task<Void, Never>?
        private var outputReady = false
        private var finalReceived = false
        private(set) var monitoring = false
        private(set) var requesting = false
        private(set) var evidence = AudioIntelligenceContext.unknown
        private(set) var words: [WhisperStream.Word] = []
        var managed = false
        var language = UserDefaults.standard.string(forKey: "voice.language")
        var allowed: () -> Bool = { true }
        var onChange: (() -> Void)?
        var onText: ((String, AudioIntelligenceContext) -> Void)?
        var onFinal: ((String, AudioIntelligenceContext) -> Void)?
        var onError: ((String) -> Void)?
        var onBargeIn: (() -> Void)?
        var onLevel: ((CGFloat, CGFloat) -> Void)?
        private let continuity = SpeechContinuity()
        var currentSampleOffset: Int64 { isOwner ? playback.currentSampleOffset : 0 }
        var onScheduled: ((SpeechChunk) -> Void)?
        var onChunk: ((SpeechChunk) -> Void)?
        var onUnavailable: (() -> Void)?
        var onEnd: (() -> Void)?
        var isOwner: Bool { service.owner === self }
        var active: Bool { isOwner && input.active }
        var capturing: Bool { requesting || active }
        var speaking: Bool { lastLine != nil }
        var audible: Bool { isOwner && playback.audible }
        var currentTime: TimeInterval { isOwner ? playback.currentTime : 0 }
        var currentPlaybackTime: TimeInterval { isOwner ? playback.currentPlaybackTime : 0 }
        private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

        fileprivate init(_ service: VoiceIntelligenceEngine) { self.service = service }

        deinit {
            startTask?.cancel()
            meter?.cancel()
            playbackRoute?.cancel()
            let engine = service, key = id
            Task { @MainActor in engine.release(key) }
        }

        @discardableResult func acquire() -> Bool {
            if isOwner { return true }
            guard service.owner == nil else { return false }
            if let stale = service.lease { service.release(stale) }
            id = UUID()
            service.owner = self
            service.lease = id
            input.conversation = true
            input.onState = { [weak self] active in self?.inputChanged(active) }
            input.onText = { [weak self] phrase in self?.received(phrase) }
            input.onFinal = { [weak self] audio in self?.finalize(audio) }
            input.onError = { [weak self] message in self?.failed(message) }
            playback.onScheduled = { [weak self] in self?.onScheduled?($0) }
            playback.onChunk = { [weak self] chunk in
                guard let self else { return }
                if monitoring && !chunk.continuation { interruption.playing(chunk.text) }
                onChunk?(chunk)
            }
            playback.onOutput = { [weak self] in self?.onLevel?($0, $1) }
            playback.onUnavailable = { [weak self] in self?.onUnavailable?() }
            playback.onChange = { [weak self] in self?.onChange?() }
            playback.onEnd = { [weak self] identity in
                guard let self, let line = lastLine, ObjectIdentifier(line) == identity else { return }
                lastLine = nil
                if finalReceived { onEnd?() }
                onChange?()
            }
            return true
        }

        func listen(name: String, monitor: Bool = false, announce: Bool = false) {
            guard allowed(), !capturing else { return }
            guard acquire() else {
                if !monitor { onError?(L10n.string("voice.voice_conversation.voice_is_paused_during_a", table: .voice)) }
                return
            }
            text = ""
            words = []
            evidence = .unknown
            monitoring = monitor
            echoTail = nil
            interruption = VoiceInterruption()
            endpoint = VoiceEndpoint()
            requesting = true
            input.language = language
            input.promptName = name
            input.duplex = true
            input.requiresEchoCancellation = monitor
            input.managed = managed
            input.sessionLease = managed ? nil : id
            input.announcesListening = announce && !monitor
            startTask?.cancel()
            startTask = Task { [weak self] in
                guard let self, !Task.isCancelled, isOwner, requesting else { return }
                await input.start()
            }
            onChange?()
        }

        private func inputChanged(_ active: Bool) {
            meter?.cancel()
            meter = nil
            finishing = nil
            requesting = false
            guard active else {
                if !audible { onLevel?(0, 0) }
                onChange?()
                return
            }
            started = now
            outputReady = true
            flush()
            meter = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(42)) } catch { return }
                    guard let self, self.active else { return }
                    self.sample()
                }
            }
            onChange?()
        }

        private func received(_ phrase: String) {
            guard isOwner, allowed() else { return }
            words = input.words
            evidence = input.context(for: phrase)
            if monitoring || echoTail != nil {
                interruption.partial = phrase
                checkInterruption(at: now)
            } else { heard(phrase, at: now) }
        }

        private func heard(_ phrase: String, at time: TimeInterval) {
            text = phrase
            endpoint.heard(phrase, at: time)
            onText?(phrase, evidence)
        }

        private func checkInterruption(at time: TimeInterval) {
            interruption.observe(evidence, at: time)
            guard interruption.allowsInterruption(echoCancelled: input.echoCancelled,
                    elapsed: time - started, at: time) else { return }
            let phrase = interruption.partial
            let interrupt = monitoring
            monitoring = false
            echoTail = nil
            interruption = VoiceInterruption()
            started = time
            if interrupt {
                // Retain the original tap and its opening words.
                stopSpeaking()
                onBargeIn?()
            }
            if isOwner { heard(phrase, at: time) }
        }

        private func sample() {
            guard active, allowed() else { return }
            let time = now
            evidence = input.context(for: text)
            if monitoring || echoTail != nil {
                checkInterruption(at: time)
                if monitoring { return }
                if let ended = echoTail, time - ended > 0.7, !evidence.isSpeech, evidence.recentSpeech == 0 {
                    if !interruption.partial.isEmpty || (evidence.speechDuration >= 0.1 && evidence.silence > 2.5) {
                        restart()
                        return
                    }
                    if evidence.speechDuration < 0.1 {
                        echoTail = nil
                        interruption = VoiceInterruption()
                    }
                }
            }
            let level = CGFloat(evidence.level)
            onLevel?(finishing == nil ? level : 0, CGFloat(evidence.pitchHz))
            if let finishing {
                if time - finishing > 8 {
                    stopInput()
                    onError?(L10n.string("voice.voice_conversation.speech_took_too_long_review", table: .voice))
                }
                return
            }
            guard echoTail == nil else { return }
            let unmatched = text.isEmpty && evidence.speechDuration >= 0.16 && evidence.silence > 2.5
            let fallback = evidence.speechDuration < 0.10 && !evidence.isSpeech &&
                endpoint.shouldFinish(level: level, transcript: text, at: time)
            if evidence.shouldFinish || fallback || unmatched || (time - started > 52 && !text.isEmpty) {
                finishInput()
            } else if time - started > 20, text.isEmpty, !evidence.isSpeech, evidence.speechDuration < 0.16 {
                restart()
            }
        }

        func finishInput() {
            guard active, finishing == nil, !monitoring else { return }
            finishing = now
            input.finishUtterance()
        }

        private func restart() {
            let name = input.promptName ?? ""
            stopInput()
            if allowed() { listen(name: name) }
        }

        private func finalize(_ audio: AudioIntelligenceContext) {
            guard isOwner, allowed() else { return }
            if monitoring || echoTail != nil { endMonitor(); return }
            evidence = audio
            onFinal?(text, audio)
        }

        private func failed(_ message: String) {
            requesting = false
            if monitoring || echoTail != nil { endMonitor(); return }
            onError?(message)
        }

        private func endMonitor() {
            if echoTail != nil { restart(); return }
            monitoring = false
            prepareOutput()
        }

        /// Promote the already running echo-cancelled tap to the next user turn.
        func continueListening() -> Bool {
            guard monitoring, active, allowed() else { stopInput(); return false }
            monitoring = false
            started = now
            echoTail = interruption.playback.isEmpty ? nil : started
            return true
        }

        func stopInput() {
            guard isOwner else { return }
            startTask?.cancel()
            startTask = nil
            requesting = false
            monitoring = false
            echoTail = nil
            interruption = VoiceInterruption()
            meter?.cancel()
            meter = nil
            input.stop()
            if !waiting.isEmpty { prepareOutput() }
        }

        func beginResponse(_ voice: Speaker, question: String, audio: AudioIntelligenceContext,
                           monitor: Bool, emotion: String? = nil, intensity: Float = 0.6) {
            stopSpeaking()
            speaker = voice
            context = voice.delivery(question: question, audio: audio, emotion: emotion, intensity: intensity)
            context.continuity = continuity
            context.monitoring = monitor
            context.avatar = voice.id.hasPrefix("companion.")
            let scope = context.avatar || voice.id == BotProfile.current.character.rawValue ? CompanionRuntime.primary : voice.id
            if let profile = try? CompanionProfile.load(scope), profile.valid {
                context.relationship = profile.romantic ? 1 : (profile.role == "companion" ? 0.65 : 0.25)
            }
            if monitor { listen(name: voice.name, monitor: true) }
        }

        func respond(_ snapshot: String, final: Bool, emotion: String? = nil, intensity: Float? = nil,
                     vocal: ContextualVocalExpressionPlanner.Input? = nil, rapport: Float? = nil) {
            guard let speaker, allowed(), !finalReceived else { return }
            guard acquire() else { onUnavailable?(); return }
            if let emotion { context.emotion = emotion }
            if let intensity { context.intensity = intensity }
            if context.avatar, let vocal {
                context.vocal = vocal
                if let rapport, rapport.isFinite {
                    context.relationship = max(context.relationship, 0.62 * min(1, max(0, rapport)))
                }
            }
            let speed: Float = DisplayOptions.speechSpeed == "Slow" ? 0.8 : DisplayOptions.speechSpeed == "Fast" ? 1.25 : 1
            let parts = segments.take(snapshot, final: final, coalesce: context.avatar && final)
            for (index, phrase) in parts.enumerated() {
                context.emphasis = SpeechContinuity.emphasis(in: phrase)
                context.generating = !final
                context.finalPhrase = final && index == parts.count - 1
                let plain = Self.plain(context.avatar ? SpeechFrontend.withoutEmoji(phrase) : phrase)
                guard !plain.isEmpty else { continue }
                let line = AVSpeechUtterance(string: plain)
                let locale = VoiceLanguages.language(plain, fallback: input.lastLocale?.identifier ??
                    language ?? AVSpeechSynthesisVoice.currentLanguageCode())
                if MandarinLanguageProfile.isTaiwan(locale) {
                    if context.taiwanRoute == nil { context.taiwanRoute = TaiwanVoiceRoute() }
                    if !context.containsOtherLanguages {
                        context.containsOtherLanguages = !final || snapshot.contains {
                            $0.isKana || $0.isHangul || ($0.isLetter && !$0.isHan)
                        }
                    }
                }
                lastLine = line
                waiting.append(.init(line: line, language: locale, dna: speaker.dna, speed: speed, context: context))
            }
            finalReceived = final
            prepareOutput()
            if final && !speaking { onEnd?() }
        }

        static func plain(_ phrase: String) -> String {
            let phrase = SpeechFrontend.sanitize(phrase)
            let markdown = try? AttributedString(markdown: phrase, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            return markdown.map { String($0.characters) } ?? phrase
        }

        private func prepareOutput() {
            guard isOwner, !waiting.isEmpty, !requesting else { return }
            if managed || outputReady { flush(); return }
            guard playbackRoute == nil else { return }
            playbackRoute = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                do {
                    try await VoiceCaptureRoute.shared.activate(id, duplex: false, playback: true)
                    guard isOwner, !Task.isCancelled else { return }
                    playbackRoute = nil
                    outputReady = true
                    flush()
                } catch {
                    guard !Task.isCancelled, isOwner else { return }
                    playbackRoute = nil
                    waiting.removeAll()
                    lastLine = nil
                    onUnavailable?()
                    if isOwner, finalReceived { onEnd?() }
                }
            }
        }

        private func flush() {
            guard isOwner, allowed() else { return }
            let ready = waiting
            waiting.removeAll()
            for segment in ready { playback.append(segment) }
        }

        func stopSpeaking() {
            playbackRoute?.cancel()
            playbackRoute = nil
            waiting.removeAll()
            lastLine = nil
            speaker = nil
            context = SpeechContext()
            finalReceived = false
            segments = SpokenSegments()
            if monitoring { stopInput() }
            if isOwner { playback.cancel() }
        }

        func cancel() {
            stopSpeaking()
            stopInput()
            service.release(id)
            outputReady = false
            evidence = .unknown
            words = []
            text = ""
            speaker = nil
            context = SpeechContext()
        }
    }
}
