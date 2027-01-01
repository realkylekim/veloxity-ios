import AVFoundation
import Combine
import FoundationModels
import OSLog
#if COMPANION_STANDALONE
import Speech
#endif
import SwiftUI
import UIKit

#if COMPANION_STANDALONE
@main struct CompanionApp: App {
    var body: some Scene { WindowGroup { CompanionView() } }
}
#endif

@MainActor final class CompanionExperience: NSObject, ObservableObject {
    let lens = CompanionLens()
    let bond = CompanionBond()
    let openANI = OpenANIPerformance()
    @Published private(set) var character: CompanionCharacter
    /// She is in the small window and the stage shows nothing else.
    @Published var floating = false { didSet { if floating { bond.shot = .floating } else if bond.shot == .floating { bond.shot = .stage } } }
    private let selectionDefaults: UserDefaults
    private var previews: [CompanionCharacter: CompanionCharacter] = [:]
    @Published private(set) var revision = UUID()
    private var sessions: [CompanionCharacter: (YunaHistory, YunaHistory)] = [:]

    func select(_ next: CompanionCharacter) {
        let switching = next.identity != character.identity
        guard choosingCharacter || !switching, next != character || !ready else { return }
        if switching {
            entrance = CompanionArrival()
            returning = nil
            #if !COMPANION_STANDALONE
            photoGuide.reset()
            #endif
            interrupt()
            sessions[character.identity] = (history, remoteHistory)
            (history, remoteHistory) = sessions[next.identity] ?? (YunaHistory(), YunaHistory())
            prompt = ""
            photo = nil
            reply = ""
        }
        note = ""
        ready = false
        staged = 0
        portrait.image = nil
        touchEngine?.reset()
        emotions.clear()
        openANI.resetCharacter(keepAudio: !switching)
        character = next
        persona.name = next.name
        persona.identity = next.persona
        direction.affection = .none
        direction.cue([])
        refreshRelationship()
        revision = UUID()
    }

    func preferredLook(for identity: CompanionCharacter) -> CompanionCharacter {
        previews[identity.identity] ?? identity.preferred(in: selectionDefaults)
    }

    func wear(_ look: CompanionCharacter) {
        guard look.identity == character.identity, character.appearances.contains(look) else { return }
        if choosingCharacter { previews[character.identity] = look }
        else { look.remember(in: selectionDefaults) }
        select(look)
    }

    func clearMemory(for target: CompanionCharacter) {
        let identity = target.identity
        sessions[identity] = nil
        #if !COMPANION_STANDALONE
        dialogue?.clear(avatar: identity.id)
        CompanionMessages.shared.clear(identity)
        CompanionDiaryWriter.shared.clear(identity)
        #endif
        guard identity == character.identity else { return }
        interrupt()
        history = YunaHistory()
        remoteHistory = YunaHistory()
        prompt = ""
        reply = ""
        photo = nil
        emotions.clear()
        direction = MotionContext()
        direction.style = persona.motionStyle
        refreshRelationship()
    }

    func confirmChoice() {
        guard choosingCharacter, ready else { return }
        character.confirmChoice(in: selectionDefaults)
        previews.removeAll()
        choosingCharacter = false
    }

    enum Phase: String { case idle, connecting, listening, thinking, speaking, muted, reconnecting }
    @Published var phase: Phase = .idle
    typealias Expression = YunaDialogue.Expression
    @Published private(set) var expression: Expression = .calm
    private(set) var intensity: Float = 0
    /// One player-clock read per draw for the mouth, neural face, gesture
    /// and posture. Neither inference completion nor UI updates advance it.
    func performance() -> YunaSpeechTrack.Sample? {
        if showingTextExpression && emotions.current?.silent != true {
            showingTextExpression = false
            expression = .calm
            intensity = 0
            direction.phrase = nil
        }
        #if !COMPANION_STANDALONE
        spokenTempo = nil
        guard phase == .speaking else { return nil }
        guard speech.audible else { direction.phrase = nil; return nil }
        let absolute = speech.currentPlaybackTime
        speechTrack.discard(before: absolute)
        guard var sample = speechTrack.sample(at: absolute) else { direction.phrase = nil; return nil }
        sample.lips = lipSync.sample(at: absolute + LipArticulation.display)
        // The track's local sequence starts over on every response. Keep the
        // motion revision monotonic across turns and drop skipped intervals.
        direction.phrase = direction.affection == .boundary ? nil : sample.phrase
        if direction.phrase != nil, sample.phraseRevision > (heardPhrase ?? 0) {
            heardPhrase = sample.phraseRevision
            direction.phraseRevision &+= 1
        }
        if let caption = sample.caption, subtitle != caption { subtitle = caption }
        spokenTempo = sample.tempo
        emotions.hear(sample)
        return sample
        #else
        return nil
        #endif
    }

    // Read by the portrait and the active mic only, without publishing each audio buffer.
    #if COMPANION_STANDALONE
    private var recognitionLevel = 0.0
    #endif
    var level: Double {
        #if COMPANION_STANDALONE
        if recognizer != nil, tap, phase == .listening { return recognitionLevel }
        #endif
        #if !COMPANION_STANDALONE
        return phase == .listening ? speech.evidence.level : outputLevel
        #elseif COMPANION_WHISPER
        return whisperCapture?.level ?? 0
        #else
        return 0
        #endif
    }

    #if !COMPANION_STANDALONE
    let photoGuide = PhotoGuidance()
    private let speech = VoiceIntelligenceEngine.shared.makeSession()
    private let facialSpeech = CompanionClaire()
    let lipSync = CompanionLipSync()
    private let speechGestures = CompanionEMAGE()
    private var gestureEnd = 0
    private var speechTrack = YunaSpeechTrack(sampleRate: SpeechChunk.sampleRate)
    private var heardPhrase: Int?
    private var spokenTempo: Float?
    private var responseFace: (expression: Expression, intensity: Float)?
    private var microphonePeak = -Double.infinity
    private var peakArrival = -Double.infinity

    private func clearPerformance(interrupted: Bool = false) {
        #if DEBUG
        if interrupted { CompanionSpeechTrace.current?.interrupted() }
        #endif
        clearSubtitles()
        openANI.endSpeech(interrupted: interrupted)
        emotions.clear()
        gestureEnd = 0
        heardPhrase = nil
        spokenTempo = nil
        responseFace = nil
        speechTrack = YunaSpeechTrack(sampleRate: SpeechChunk.sampleRate)
        facialSpeech.reset()
        lipSync.reset()
        speechGestures.cancel()
    }

    private func prepareSpeechMotion(at time: Double) {
        guard !lens.reduced, !choosingCharacter else { return }
        if let window = speechTrack.motionWindow(at: time, after: gestureEnd) {
            if window.start != gestureEnd { speechGestures.cancel() }
            let rate = SpeechChunk.sampleRate
            speechGestures.append(samples: window.pcm, sampleRate: rate,
                                  start: Double(window.start) / Double(rate), endsPhrase: window.terminal)
            gestureEnd = window.start + window.pcm.count
        }
    }

    func spokenPose(at time: Double) -> EMAGEPose? {
        guard !lens.reduced, !choosingCharacter else { return nil }
        prepareSpeechMotion(at: time)
        return speechGestures.pose(at: time)
    }

    #if DEBUG
    var claireActive: Bool { facialSpeech.predictions > 0 }
    #endif

    func articulate(at time: Double, dt: Float, morphs: inout [String:Float]) {
        facialSpeech.apply(at: time, dt: dt, morphs: &morphs)
    }

    @discardableResult
    func checkPhoto() -> Bool {
        guard let photo else { return true }
        // A linked subscription reads the photo itself.
        if online, accounts.active != nil { return true }
        let other: PhotoModel.Scope? = online ? (offersLocal ? .device : nil) : (offersOnline ? .online : nil)
        return photoGuide.check(online ? .online : .device, preview: photo, alternative: other)
    }
    typealias Dialogue = VoiceDialogue
    private let dialogue: Dialogue?
    private var dialogueSource: VoiceDialogue.Surface { .avatar(character.identity.id) }
    private var dialogueRoute: VoiceDialogue.Route {
        if !online { return .device }
        // Kept apart from every route that Chat and Voice can read.
        if let link = accounts.active { return .provider("companion." + link.service.rawValue) }
        return CustomProvider.selected.map(VoiceDialogue.Route.provider) ?? .cloud
    }
    private var outputLevel = 0.0
    private var delivery = AudioIntelligenceContext.unknown
    private var lastQuestion = ""
    typealias DeviceSpeech = @MainActor (String, String) -> VoiceIntelligenceEngine.Speaker
    #else
    typealias DeviceSpeech = () -> Void
    typealias Dialogue = Void
    #endif
    @Published var prompt = ""
    @Published var photo: Data?
    let portrait = CompanionPortraitFeed()
    @Published private(set) var online = false
    private var resumeAfterInterruption = false
    var active: Bool { phase != .idle && phase != .muted }
    var hasDraft: Bool { photo != nil || !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    @Published var reply = ""
    @Published private(set) var subtitle: String?
    private var reading: Task<Void, Never>?

    private func clearSubtitles() {
        reading?.cancel()
        reading = nil
        if subtitle != nil { subtitle = nil }
    }

    // Only a response without a player uses reading time. Audio playback
    // gets its caption exclusively from the same sample as the character.
    private func showSilentSubtitles() {
        clearSubtitles()
        let parts = CompanionCaption.segments(reply)
        guard let first = parts.first else { return }
        subtitle = first.text
        reading = Task { [weak self] in
            for (index, part) in parts.enumerated() {
                let seconds = max(1.55, Double(part.weight) / 11 + 0.55)
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.subtitle = index + 1 < parts.count ? parts[index + 1].text : nil
            }
        }
    }
    @Published var note = ""
    @Published var shouldersOnly = false
    /// How far the stage behind the curtain has come, from real milestones.
    @Published var staged = 0.0
    @Published var ready = false
    @Published var choosingCharacter: Bool
    @Published var captions = true
    private var token = UUID()
    #if COMPANION_STANDALONE
    private var recognitionLocale = Locale.preferredLanguages.first ?? "en-US"
    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var tap = false
    #endif
    private var ownsSession = false
    private var resumeMicrophone = false
    #if COMPANION_STANDALONE
    private var lastSpeechSignal: TimeInterval = 0
    private var receivedWords = false
    #endif
    private var generation: Task<Void, Never>?
    #if COMPANION_WHISPER && COMPANION_STANDALONE
    private let whisper = CompanionWhisper()
    private var whisperCapture: CompanionCapture?
    private var transcription: Task<Void,Never>?
    #endif
    private var persona: YunaPersona
    #if !COMPANION_STANDALONE
    private var profileObserver: NotificationCenter.ObservationToken?
    #endif
    weak var touchEngine: CompanionTouchPerceptionEngine?
    var touchPersona: YunaPersona { persona }
    var touchAllowed: Bool { !choosingCharacter && direction.affection != .boundary }
    func reactToContact(_ action: MotionAction) {
        guard touchAllowed, phase == .idle || phase == .muted else { return }
        direction.react(to: action)
    }
    private var emotions = CompanionEmotionSource()
    private var showingTextExpression = false
    var emotionIntent: CompanionEmotionIntent? { choosingCharacter ? nil : emotions.current }
    private var addressRead = false
    private var inputReaction: CompanionEmotionIntent?
    private var reactionNumber = 0
    private var reactionDeadline: TimeInterval = 0

    /// Hold the onset across an immediate reply, including text-only replies.
    /// Consume it on the first portrait frame. The existing director owns the
    /// entire envelope, history, suppression and any subsequent voice event.
    func nextPerformanceIntent() -> CompanionEmotionIntent? {
        defer { inputReaction = nil }
        if !choosingCharacter, let inputReaction, ProcessInfo.processInfo.systemUptime < reactionDeadline {
            return inputReaction
        }
        return emotionIntent
    }

    private func interpret(_ address: CompanionAddress?, input: String, turn: UUID, final: YunaDialogue? = nil) {
        guard token == turn, !addressRead, !choosingCharacter, let address = address ?? final?.address else { return }
        addressRead = true
        let polarity = CompanionAddress.polarity(input)
        #if DEBUG
        print("Companion turn", address.rawValue, "polarity", polarity ?? 0, "rapport", direction.rapport,
              "boundary", direction.affection == .boundary, "support", direction.affection == .support)
        #endif
        guard address == .affection, direction.affection != .boundary, direction.affection != .support,
              (polarity ?? 0) > -0.45 else { return }
        let voiced = max(0,direction.valence) * direction.confidence
        let affinity = min(1, 0.69 + 0.12 * direction.rapport + 0.14 * max(0,polarity ?? 0) + 0.05 * voiced)
        reactionNumber &-= 1
        var reaction = CompanionEmotionIntent(id: reactionNumber, emotion: .joy,
            intensity: min(0.89, affinity * persona.gain), confidence: 0.82, salience: affinity,
            noEffect: false, affection: affinity, phrase: .agreement,
            friendlyAffection: true, silent: true, listeningReaction: true)
        reaction.contextualize(direction, recentTouch: touchAllowed && touchEngine?.hint != nil)
        inputReaction = reaction
        reactionDeadline = ProcessInfo.processInfo.systemUptime + 1
        if !reaction.noEffect {
            expression = .warm
            intensity = reaction.intensity
            if MotionContext.cues(from:input).isEmpty { direction.cue([.eyeContact,.smile],suggested:true) }
        }
    }
    private var direction = MotionContext()
    private var entrance = CompanionArrival()
    private var returning: Bool?

    func arrival(dt: Float, phase: String, context: MotionContext) -> CompanionArrival.Sample? {
        if returning == nil {
            #if COMPANION_STANDALONE
            returning = !history.local.isEmpty
            #else
            let last = CompanionMessages.shared.thread(character).interaction
            returning = last.map { (0...3600).contains(-$0.timeIntervalSinceNow) } ?? false
            #endif
        }
        return entrance.advance(dt: dt, context: context, phase: phase,
                                character: character, recent: returning == true)
    }
    private var listeningTurn = MotionListeningTurn()
    private var responseMotion: [MotionAction] = []

    private func resetListening() {
        listeningTurn = MotionListeningTurn()
        direction.listenerIntent = .neutral
        direction.phrase = nil
        #if !COMPANION_STANDALONE
        microphonePeak = -.infinity
        peakArrival = -.infinity
        #endif
    }

    /// A partial can change how the listener attends. Only a submitted turn
    /// may request an explicit action, and only a response can arm spoken VFX.
    private func attend(to text: String, final: Bool) {
        let before = direction.listenerRevision
        listeningTurn.observe(text, final: final, context: &direction)
        guard before != direction.listenerRevision, !choosingCharacter else { return }
        let cue: Expression
        switch direction.listenerIntent {
        case .question: cue = .curious
        case .support: cue = .concerned
        case .celebration: cue = .amused
        case .agreement: cue = .warm
        case .neutral:
            switch direction.phrase {
            case .greeting: cue = .warm
            case .joke: cue = .amused
            case .thinking, .explanation: cue = .curious
            default: cue = .calm
            }
        }
        if expression != cue { expression = cue }
        intensity = cue == .calm ? 0 : cue == .concerned ? 0.38 : 0.30
    }

    // Read once per draw without publishing audio features through SwiftUI.
    func motionContext(adult: Bool) -> MotionContext {
        var state = direction
        state.selecting = choosingCharacter
        state.inference = true
        state.romance = state.romance && adult && !choosingCharacter
        if var contact = touchEngine?.takeContactEmotion(), touchAllowed, phase == .idle || phase == .muted {
            if contact.emotion == .fondness && !state.receptive {
                contact.emotion = .relaxation
                contact.noEffect = true
                contact.affection = 0
            }
            emotions.publish(contact)
        }
        state.gaze = bond.gaze ?? lens.gazeTarget ?? touchEngine?.gaze
        state.hold = choosingCharacter ? nil : bond.pose
        if state.hold != nil { state.selecting = true }
        state.span = lens.motionSpan
        #if !COMPANION_STANDALONE
        let tone = phase == .listening ? speech.evidence : delivery
        // VAD is available before the first recognizer hypothesis. The stress
        // window can repeat for several frames, so key each accent by capture
        // time and decay in presentation time independently of the frame rate.
        if phase == .listening, !choosingCharacter, speech.active, !speech.monitoring,
           tone.recentSpeech >= 0.04, tone.silence < 0.30 {
            let now = ProcessInfo.processInfo.systemUptime
            // A soft onset can precede the first prosodic analysis window.
            if tone.isSpeech && !peakArrival.isFinite { peakArrival = now }
            if let peak = tone.stressTimes.last, peak.isFinite, peak > microphonePeak {
                microphonePeak = peak
                if tone.isSpeech { peakArrival = now }
            }
            let level = tone.isSpeech && tone.level.isFinite ? Float(max(0, min(1, tone.level))) : 0
            let accent = Float(exp(-max(0, now - peakArrival) / 0.115))
            let breath: Float = !tone.isSpeech && tone.cues.contains(.breath) ? 0.45 : 0
            state.beat = SpeechBeat(level: level, emphasis: accent * level, breath: breath)
        }
        applyAudio(tone, to: &state)
        if phase == .speaking, let spokenTempo { state.tempo = spokenTempo }
        #else
        if phase == .listening, !choosingCharacter, level.isFinite, level > 0.18 {
            state.beat = SpeechBeat(level: Float(min(1, level)))
        }
        #endif
        return state
    }

    #if !COMPANION_STANDALONE
    private func applyAudio(_ tone: AudioIntelligenceContext, to state: inout MotionContext) {
        state.confidence = tone.confidence.isFinite ? Float(max(0,min(1,tone.confidence))) : 0
        state.arousal = tone.arousal.isFinite ? Float(max(-1,min(1,tone.arousal))) : 0
        state.valence = tone.valence.isFinite ? Float(max(-1,min(1,tone.valence))) : 0
        state.tempo = tone.tempo.isFinite ? Float(max(0,min(10,tone.tempo))) : 0
    }
    #endif

    private func refreshRelationship() {
        #if !COMPANION_STANDALONE
        let profile = try? CompanionProfile.load(CompanionRuntime.primary)
        direction.romance = profile?.romantic == true && profile?.adultConfirmed == true
        #endif
        direction.rapport = min(1,Float((online ? remoteHistory : history).local.count)/8)
    }
    typealias DeviceReply = @MainActor (String, String, [String], Data?, @escaping @Sendable (String) async -> Void) async throws -> String
    typealias RemoteReply = @MainActor (String, String, [String], Data?, @escaping @MainActor (String) -> Void) async throws -> String
    private let remote: RemoteReply?
    #if COMPANION_STANDALONE
    var offersOnline: Bool { remote != nil }
    private var cloudReply: RemoteReply? { remote }
    #else
    let accounts: CompanionAccounts
    /// Tests substitute a store. The app always uses the shared one.
    static var accountStore: CompanionAccounts?
    private var accountChanges: AnyCancellable?
    var offersOnline: Bool { remote != nil || accounts.active != nil }
    private var cloudReply: RemoteReply? {
        guard accounts.active != nil else { return remote }
        return { [accounts] in try await accounts.reply($0, $1, $2, $3, progress: $4) }
    }

    /// Linking is an explicit choice to use that plan here. Disconnecting
    /// returns to the device and drops what the provider had been sent.
    private func accountChanged(to service: CompanionService?) {
        interrupt()
        remoteHistory = YunaHistory()
        reply = ""; note = ""
        online = service != nil || (!localAllowed && remote != nil)
        checkPhoto()
    }
    #endif
    private let localAllowed: Bool
    var offersLocal: Bool { localAllowed }
    private var remoteHistory = YunaHistory()
    private let customReply: DeviceReply?
    private let guided: Bool
    private let deviceSpeech: DeviceSpeech?
    private var history = YunaHistory()
    var liveAvailable: Bool {
        #if !COMPANION_STANDALONE
        if photo != nil, !online, photoGuide.selection?.onDevice == true { return localAllowed }
        #endif
        return online ? offersOnline : localAllowed && (customReply != nil || SystemLanguageModel.default.isAvailable)
    }
    init(persona: YunaPersona = .init(), deviceReply: DeviceReply? = nil, guided: Bool = false, remote: RemoteReply? = nil,
         localAllowed: Bool = true, deviceSpeech: DeviceSpeech? = nil, dialogue: Dialogue? = nil,
         selectionDefaults: UserDefaults = .standard) {
        #if !COMPANION_STANDALONE
        accounts = Self.accountStore ?? .shared
        #endif
        self.selectionDefaults = selectionDefaults
        let entry = CompanionCharacter.startup(defaults: selectionDefaults)
        self.character = entry.character
        self.choosingCharacter = entry.choosing
        #if !COMPANION_STANDALONE
        self.dialogue = dialogue
        #endif
        self.remote = remote
        self.localAllowed = localAllowed
        self.online = !localAllowed && remote != nil
        self.persona = persona
        self.customReply = deviceReply
        self.guided = guided
        self.deviceSpeech = deviceSpeech
        super.init()
        self.persona.name = character.name
        self.persona.identity = character.persona
        #if !COMPANION_STANDALONE
        profileObserver = NotificationCenter.default.addObserver(for: CompanionProfile.Changed.self) { [weak self] _ in
            self?.refreshRelationship()
        }
        #endif
        direction.style = persona.motionStyle
        refreshRelationship()
        #if !COMPANION_STANDALONE
        accountChanges = accounts.$link.combineLatest(accounts.$prefersPlan).map { $1 ? $0?.service : nil }.removeDuplicates().dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] in self?.accountChanged(to: $0) }
        #endif
        #if DEBUG
        let flags = ProcessInfo.processInfo.arguments
        if flags.contains("-companion-conversation") {
            choosingCharacter = false
            if flags.contains("-companion-full") { lens.compose(.full) }
            if flags.contains("-companion-detail") { lens.compose(.portrait) }
        }
        #endif
    }

    func switchRoute() {
        guard offersOnline, localAllowed else { return }
        interrupt()
        // Drafts are unsent. History stays partitioned by destination, and only a
        // subsequent explicit send can disclose the current attachment.
        reply = ""; note = ""
        online.toggle()
        #if !COMPANION_STANDALONE
        checkPhoto()
        #endif
    }

    /// Browsing the overview keeps the turn and its history. A reply already
    /// on its way can finish, but the microphone never stays open behind it.
    #if !COMPANION_STANDALONE
    /// Set while the camera conversation is open.
    weak var live: CompanionLive?
    /// The words of a turn that has no reply yet.
    private(set) var pendingInput: String?

    /// Changes who answers the next turn without ending the conversation.
    /// Speech already on its way is made here, so it can finish.
    func move(toOnline next: Bool) {
        guard next != online, next ? offersOnline : localAllowed else { return }
        if generation != nil { interrupt() }
        online = next
    }

    func answerAgain(_ input: String) {
        interrupt()
        note = ""
        phase = .listening
        prompt = input
        submit()
    }
    func stopListeningAfterReply() { resumeMicrophone = false; speech.stopInput() }
    func keepListeningAfterReply() { resumeMicrophone = true }
    #endif

    func pauseListening() {
        if phase == .listening { interrupt() }
        resumeMicrophone = false
    }

    func mute() {
        interrupt()
        note = ""
        phase = .muted
    }

    func interruption(_ notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .began {
            guard ownsSession else { return }
            let resume = phase == .listening || resumeMicrophone
            mute()
            resumeAfterInterruption = resume
        } else if resumeAfterInterruption {
            resumeAfterInterruption = false
            let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) {
                listen(reconnecting: true)
            }
        }
    }

    func interrupt() {
        inputReaction = nil
        stopSession(keepingInput: false)
    }

    private func stopSession(keepingInput: Bool) {
        clearSubtitles()
        showingTextExpression = false
        emotions.clear()
        if !keepingInput { resetListening() }
        direction.affection = .none
        direction.cue([])
        responseMotion.removeAll()
        resumeAfterInterruption = false
        token = UUID()
        #if COMPANION_WHISPER && COMPANION_STANDALONE
        whisperCapture = nil
        transcription?.cancel(); transcription = nil
        #endif
        #if COMPANION_STANDALONE
        recognition?.cancel()
        recognition = nil
        stopCapture()
        #endif
        generation?.cancel(); generation = nil
        #if !COMPANION_STANDALONE
        pendingInput = nil
        speech.cancel()
        clearPerformance(interrupted: true)
        outputLevel = 0
        delivery = .unknown
        lastQuestion = ""
        #endif
        resumeMicrophone = false
        #if COMPANION_STANDALONE
        if ownsSession { try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation) }
        #endif
        ownsSession = false
        if !keepingInput {
            expression = .calm
            intensity = 0
        }
        phase = .idle
    }

    func listen(reconnecting: Bool = false) {
        interrupt()
        guard liveAvailable else { note = companionText("voice.voice_conversation.choose_an_installed_model_in"); return }
        phase = reconnecting ? .reconnecting : .connecting
        prompt = ""; reply = ""; note = ""
        let id = token
        #if !COMPANION_STANDALONE
        configureSpeech(id)
        speech.listen(name: character.name)
        #else
        #if COMPANION_WHISPER
        if CompanionWhisper.model != nil {
            Task { @MainActor [weak self] in
                let allowed = await AVAudioApplication.requestRecordPermission()
                guard let self, self.token == id else { return }
                guard allowed else { self.interrupt(); self.note = companionText("voice.voice_draft.allow_microphone_access_in_settings"); return }
                self.startWhisperCapture(id)
            }
            return
        }
        if Bundle.main.bundleIdentifier == "xythera.chat" {
            interrupt(); note = companionText("companion.speechModelMissing")
            return
        }
        #endif
        SFSpeechRecognizer.requestAuthorization { [weak self] permission in
            Task { @MainActor in
                guard let self, self.token == id else { return }
                guard permission == .authorized, await AVAudioApplication.requestRecordPermission(), self.token == id else {
                    if self.token == id { self.interrupt(); self.note = companionText("companion.permission") }
                    return
                }
                self.startRecognition(id)
            }
        }
        #endif
    }

    #if COMPANION_STANDALONE
    private func startRecognition(_ id: UUID) {
        let locale = Locale(identifier: recognitionLocale)
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            interrupt(); note = companionText("voice.voice_draft.on_device_speech_recognition_is")
            return
        }
        self.recognizer = recognizer
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        self.request = request
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try s.setActive(true); ownsSession = true
            let input = engine.inputNode, format = input.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                interrupt(); note = companionText("voice.voice_draft.dictation_is_unavailable_you_can"); return
            }
            receivedWords = false
            lastSpeechSignal = ProcessInfo.processInfo.systemUptime
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
                request.append(buffer)
                guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
                var power: Float = 0
                for index in stride(from:0,to:Int(buffer.frameLength),by:4) { power += channel[index] * channel[index] }
                let rms = sqrt(power / Float(max(1, (Int(buffer.frameLength)+3)/4)))
                Task { @MainActor in
                    guard let self, self.token == id, self.phase == .listening else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    self.recognitionLevel = min(1, max(0, (20 * log10(max(0.00001, Double(rms))) + 58) / 52))
                    if rms > 0.015 { self.lastSpeechSignal = now }
                    else if self.receivedWords && now - self.lastSpeechSignal > 1.2 { self.submit() }
                }
            }
            tap = true
            try engine.start()
            phase = .listening
            recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let final = result?.isFinal == true
                let failed = error != nil
                Task { @MainActor in
                    guard let self, self.token == id, self.phase == .listening else { return }
                    if let text, !text.isEmpty, self.prompt != text {
                        self.prompt = text; self.receivedWords = true
                        self.attend(to: text, final: false)
                        self.lastSpeechSignal = ProcessInfo.processInfo.systemUptime
                    }
                    if final { self.submit() }
                    else if failed { self.interrupt(); self.note = companionText("voice.voice_draft.dictation_is_unavailable_you_can") }
                }
            }
        } catch { interrupt(); note = companionText("voice.voice_draft.dictation_is_unavailable_you_can") }
    }

    #endif

    func sendSpeech() {
        #if !COMPANION_STANDALONE
        if speech.active {
            speech.finishInput()
            note = companionText("companion.transcribing")
            return
        }
        #elseif COMPANION_WHISPER
        if whisperCapture != nil { decodeWhisper(token); return }
        #endif
        submit()
    }

    #if COMPANION_WHISPER && COMPANION_STANDALONE
    private func startWhisperCapture(_ id: UUID) {
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playAndRecord,mode:.default,options:[.defaultToSpeaker])
            try s.setActive(true); ownsSession = true
            let input = engine.inputNode, format = input.outputFormat(forBus:0)
            guard let capture = CompanionCapture(inputFormat:format) else {
                interrupt(); note = companionText("voice.voice_draft.dictation_is_unavailable_you_can"); return
            }
            whisperCapture = capture
            input.installTap(onBus:0,bufferSize:2048,format:format) { [weak self] buffer,_ in
                let complete = capture.append(buffer)
                if complete {
                    Task { @MainActor in
                        guard let self, self.token == id, self.phase == .listening else { return }
                        self.decodeWhisper(id)
                    }
                }
            }
            tap = true
            try engine.start(); phase = .listening
        } catch { interrupt(); note = companionText("voice.voice_draft.dictation_is_unavailable_you_can") }
    }

    private func decodeWhisper(_ id: UUID) {
        guard token == id, let capture = whisperCapture else { return }
        whisperCapture = nil; stopCapture()
        let samples = capture.finish()
        guard samples.count >= 4800 else { interrupt(); note = companionText("voice.voice_draft.no_speech_detected_try_speaking"); return }
        phase = .thinking
        note = companionText("companion.transcribing")
        transcription = Task { [weak self] in
            guard let self else { return }
            let text = await self.whisper.transcribe(samples)
            guard !Task.isCancelled, self.token == id else { return }
            self.transcription = nil
            guard let text, !text.isEmpty else { self.interrupt(); self.note = companionText("voice.voice_draft.no_speech_detected_try_speaking"); return }
            self.prompt = text
            self.phase = .listening
            self.submit()
        }
    }
    #endif

    #if !COMPANION_STANDALONE
    private func configureSpeech(_ id: UUID) {
        ownsSession = true
        speech.allowed = { [weak self] in self?.token == id }
        speech.onChange = { [weak self] in
            guard let self, self.token == id, self.speech.active, !self.speech.monitoring else { return }
            if self.phase == .connecting || self.phase == .reconnecting { self.phase = .listening }
        }
        speech.onBargeIn = { [weak self] in
            guard let self, self.token == id else { return }
            self.generation?.cancel()
            self.generation = nil
            self.resumeMicrophone = false
            self.note = ""
            self.outputLevel = 0
            self.expression = .calm
            self.intensity = 0
            self.reply = ""
            self.resetListening()
            self.direction.affection = .none
            self.direction.cue([])
            self.clearPerformance(interrupted: true)
            self.responseMotion.removeAll()
            self.phase = .listening
        }
        speech.onText = { [weak self] text, context in
            guard let self, self.token == id, self.phase == .listening else { return }
            if self.prompt != text { self.prompt = text }
            self.attend(to: text, final: false)
            if self.direction.listenerIntent == .neutral,
               self.direction.phrase == nil || self.direction.phrase == .answer, context.confidence.isFinite,
               let tone = context.responseTone, let cue = Expression(rawValue: tone) {
                if self.expression != cue { self.expression = cue }
                self.intensity = Float(min(0.42, context.confidence * 0.55))
            }
        }
        speech.onFinal = { [weak self] text, _ in
            guard let self, self.token == id, self.phase == .listening else { return }
            self.prompt = text
            self.submit()
        }
        speech.onError = { [weak self] message in
            guard let self, self.token == id else { return }
            self.interrupt()
            self.note = message
        }
        speech.onScheduled = { [weak self] chunk in
            guard let self, self.token == id else { return }
            #if DEBUG
            CompanionSpeechTrace.current?.schedule(chunk)
            #endif
            let rate = SpeechChunk.sampleRate
            let start = Double(self.speechTrack.end) / Double(rate)
            let pcm = chunk.samples.map { Float($0) / 32768 }
            self.lipSync.append(chunk, pcm: pcm, at: self.speechTrack.end)
            let fallback = self.responseFace?.expression ?? self.expression
            let emotion = Expression.delivery(chunk.prosody.emotion, fallback: fallback)
            let amount = chunk.prosody.intensity ?? self.responseFace?.intensity ?? self.intensity
            self.openANI.append(pcm, sampleRate: rate, endsPhrase: chunk.endsPhrase)
            self.speechTrack.append(chunk, pcm: pcm, phones: nil, emotion: emotion.rawValue, intensity: amount)
            if !self.openANI.generatedVoice {
                self.facialSpeech.append(pcm, sampleRate: Double(rate), start: start,
                                         emotion: emotion.rawValue, intensity: amount)
            }
        }
        speech.onChunk = { [weak self] chunk in
            guard let self, self.token == id else { return }
            if self.phase != .speaking {
                self.resetListening()
                if let face = self.responseFace {
                    self.expression = face.expression
                    self.intensity = face.intensity
                }
                self.phase = .speaking
            }
            // The player calls onChunk when the phrase is heard. Scheduling
            // happens ahead of playback and codec packets can split a vowel.
            guard !chunk.continuation else { return }
            self.direction.sentenceRevision &+= 1
            switch chunk.prosody.intent {
            case .reading, .preview: self.emotions.suppressPendingEffect()
            default: break
            }
            // Authored suggestions belong to the response opening. Local
            // semantic proposals follow the audible clauses in performance().
            let cues = self.responseMotion
            self.responseMotion.removeAll()
            guard !cues.isEmpty, self.direction.affection != .boundary else { return }
            self.direction.cue(cues, suggested: true)
            if !self.openANI.generatedVoice, cues.contains(.explain) || cues.contains(.palmsUp) {
                // Solve the first short window before the accent arrives.
                // The director still decides whether a pose can be applied.
                let time = Double(self.speech.currentSampleOffset) / Double(SpeechChunk.sampleRate)
                self.prepareSpeechMotion(at: time)
            }
        }
        speech.onLevel = { [weak self] level, _ in
            if self?.token == id { self?.outputLevel = Double(level) }
        }
        speech.onUnavailable = { [weak self] in
            if self?.token == id { self?.speechUnavailable() }
        }
        speech.onEnd = { [weak self] in
            guard let self, self.token == id, self.phase != .listening else { return }
            if let undelivered = self.emotions.unvoiced {
                self.presentText(undelivered, face: self.responseFace?.expression)
                return
            }
            self.touchEngine?.rememberDelivery(self.emotionIntent)
            self.clearPerformance()
            self.direction.affection = .none
            if self.resumeMicrophone && !self.hasDraft && !self.lens.editing {
                self.resetListening()
                self.phase = .listening
                self.outputLevel = 0
                self.expression = .calm
                self.intensity = 0
                self.resumeMicrophone = false
                if !self.speech.continueListening() { self.speech.listen(name: self.character.name) }
            } else { self.interrupt() }
        }
    }

    private func prepareResponse(monitor: Bool) -> Bool {
        guard let deviceSpeech else { return false }
        clearPerformance()
        configureSpeech(token)
        let speaker = deviceSpeech("companion." + character.identity.id, character.name)
        speech.beginResponse(speaker, question: lastQuestion, audio: delivery, monitor: monitor)
        return true
    }
    #else
    private func stopCapture() {
        recognitionLevel = 0
        if tap { engine.inputNode.removeTap(onBus:0); tap = false }
        if engine.isRunning { engine.stop() }
        request?.endAudio(); request = nil; recognizer = nil
    }

    #endif

    func submit() {
        let draft = prompt.trimmingCharacters(in:.whitespacesAndNewlines)
        #if COMPANION_STANDALONE
        let image = photo
        #else
        let glimpse = photo == nil && live?.running == true ? live?.camera.glimpse : nil
        let sighted = glimpse != nil && (online ? accounts.active != nil || PhotoModel.Scope.online.current != nil
                                                : PhotoModel.Scope.device.current != nil)
        let image = photo ?? (sighted ? glimpse : nil)
        #endif
        guard !draft.isEmpty || image != nil else {
            if phase == .listening { mute() }
            return
        }
        #if !COMPANION_STANDALONE
        guard checkPhoto() else {
            if phase == .listening { interrupt() }
            return
        }
        let photoModel = image == nil ? nil : glimpse == nil ? photoGuide.selection
            : online ? PhotoModel.Scope.online.current : PhotoModel.Scope.device.current
        #endif
        let input = draft.isEmpty ? companionText("companion.describe") : draft
        let continueConversation = phase == .listening
        #if !COMPANION_STANDALONE
        let context = continueConversation ? speech.evidence : AudioIntelligenceContext.unknown
        if continueConversation {
            // Preserve the duplex route and recognizer language across turns.
            token = UUID()
            generation?.cancel()
            generation = nil
            speech.stopInput()
            speech.stopSpeaking()
        } else { interrupt() }
        #else
        // Release the capture session but let the final hypothesis coalesce
        // with any response that already started during dictation.
        stopSession(keepingInput: continueConversation)
        #endif
        if !draft.isEmpty { attend(to: draft, final: true) }
        var turnPersona = persona
        turnPersona.spokenLanguage = CompanionSpokenText.language(of: input)
        #if !COMPANION_STANDALONE
        lastQuestion = input
        delivery = context
        if !online {
            // Only an existing local turn can consume an optional coarse cue.
            // Never send touch details, hit regions or a pressure trace to a provider.
            let touch = touchAllowed && MotionAffection.infer(from: input) != .boundary ? touchEngine?.hint : nil
            turnPersona.deliveryHint = [context.promptHint, touch].compactMap { $0 }.joined(separator: " ")
        }
        #endif
        guard liveAvailable else { interrupt(); note = companionText("voice.voice_conversation.choose_an_installed_model_in"); return }
        #if COMPANION_STANDALONE
        guard image == nil || online || customReply != nil else {
            interrupt()
            note = companionText("companion.needVision")
            return
        }
        let preparedAudio = false
        #else
        // A typed turn can still be answered if the audio session belongs
        // to a call, a player, or an unavailable synthesis provider.
        let audioAvailable = deviceSpeech != nil && speech.acquire()
        #endif
        if image == nil { prompt = ""; reply = "" }
        resumeMicrophone = continueConversation
        note = ""
        refreshRelationship()
        addressRead = false
        inputReaction = nil
        direction.affection = MotionAffection.infer(from: input)
        // An empty cue is a cancellation. Keep an in-flight acknowledgement
        // across the listening-to-thinking transition for ordinary speech.
        let explicit = MotionContext.cues(from: input)
        if !explicit.isEmpty || direction.affection == .boundary { direction.cue(explicit) }
        responseMotion.removeAll()
        phase = online ? .connecting : .thinking
        let id = token
        #if !COMPANION_STANDALONE
        let preparedAudio = audioAvailable && prepareResponse(monitor: continueConversation)
        let route = dialogueRoute
        let source = dialogueSource
        CompanionMessages.shared.interact(character)
        CompanionDiaryWriter.shared.yield()
        if let dialogue {
            let turns = dialogue.turns(for: source, via: route)
            if online { remoteHistory.restore(turns) }
            else { history.restore(turns) }
        }
        #endif
        turnPersona.asked = YunaPersona.asksAbout(input)
        turnPersona.turnDirection = (online ? remoteHistory : history).direction(for: input)
        #if !COMPANION_STANDALONE
        if !online, let kept = CompanionDiaryStore.shared.keepsake(for: character, input: input, brief: guided && image == nil) {
            turnPersona.keepsake = kept
            if turnPersona.turnDirection == CompanionIdentity.firstWords { turnPersona.turnDirection = CompanionIdentity.reunion }
        }
        #endif
        if image != nil { prompt = ""; photo = nil; reply = "" }
        #if !COMPANION_STANDALONE
        pendingInput = input
        if glimpse != nil { turnPersona.sight = YunaPersona.seeing }
        #endif
        generation = Task { [weak self, turnPersona] in
            var turnPersona = turnPersona
            do {
                #if !COMPANION_STANDALONE
                if let glimpse, !sighted {
                    let seen = await CompanionGlance.words(for: glimpse)
                    turnPersona.sight = seen.map { YunaPersona.seeing + " What this device recognises in it: " + $0 + "." }
                }
                #endif
                guard let self else { return }
                let line: YunaDialogue?
                guard self.token == id, !Task.isCancelled else { return }
                if self.online, let remote = self.cloudReply {
                    let connected: @MainActor (String) -> Void = { [weak self] prefix in
                        guard let self, self.token == id else { return }
                        if self.phase == .connecting || self.phase == .reconnecting { self.phase = .thinking }
                        if !self.addressRead { self.interpret(CompanionAddress.streaming(prefix),input:input,turn:id) }
                    }
                    @MainActor func request() async throws -> String {
                        #if !COMPANION_STANDALONE
                        if self.accounts.active == nil, case .provider = photoModel, let photoModel, let image {
                            let prompt = CustomProvider.Prompt(instruction: turnPersona.localInstructions,
                                history: self.remoteHistory.local, text: input, images: [image], mode: "voice")
                            return try await photoModel.complete(prompt) { prefix in await connected(prefix) }
                        }
                        #endif
                        return try await remote(turnPersona.localInstructions, input, self.remoteHistory.local, image, connected)
                    }
                    let raw: String
                    do { raw = try await request() }
                    catch let error as URLError where [.cannotConnectToHost, .notConnectedToInternet, .dnsLookupFailed].contains(error.code) {
                        // Only retry a failure to establish a connection. Never
                        // replay a turn whose server already began responding.
                        guard self.token == id, self.phase == .connecting else { throw error }
                        self.phase = .reconnecting
                        try await Task.sleep(for: .milliseconds(850))
                        guard self.token == id else { return }
                        raw = try await request()
                    }
                    line = YunaDialogue.parse(raw, persona: turnPersona)
                } else {
                    #if !COMPANION_STANDALONE
                    if let photoModel, photoModel.onDevice, let image {
                        let raw = try await HybridRuntime.local(instruction: turnPersona.localInstructions,
                            history: self.history.local, prompt: input, images: [image], mode: "voice",
                            deviceOnly: true, photoModel: photoModel, update: { _ in })
                        line = YunaDialogue.parse(raw, persona: turnPersona)
                    } else {
                        line = try await self.textReply(input, persona: turnPersona, image: image)
                    }
                    #else
                    line = try await self.textReply(input, persona: turnPersona, image: image)
                    #endif
                }
                guard !Task.isCancelled, self.token == id else { return }
                guard let line else {
                    self.failedTurn(draft, image, error: nil)
                    return
                }
                self.interpret(line.address, input:input, turn:id, final:line)
                #if DEBUG
                print("Companion reply", line.address?.rawValue ?? "unclassified", line.emotionIntent.emotion?.rawValue ?? "unlabelled",
                      "noEffect",line.emotionIntent.noEffect,"confidence",line.emotionIntent.confidence,"salience",line.emotionIntent.salience)
                #endif
                if self.online { self.remoteHistory.append(user: input, reply: line) }
                else { self.history.append(user: input, reply: line) }
                #if !COMPANION_STANDALONE
                self.dialogue?.append(input, line.speech, from: source, via: route)
                CompanionMessages.shared.record(self.character, user: input, reply: line.speech, cloud: route == .cloud)
                if turnPersona.keepsake != nil { CompanionDiaryStore.shared.noteWasOffered(to: self.character) }
                CompanionDiaryWriter.shared.record(self.character, user: input, reply: line.speech, onDevice: route == .device)
                #endif
                self.generation = nil
                #if !COMPANION_STANDALONE
                self.pendingInput = nil
                #endif
                self.refreshRelationship()
                self.deliver(line, preparedAudio: preparedAudio)
            } catch {
                guard let self, self.token == id, !Task.isCancelled else { return }
                #if !COMPANION_STANDALONE
                if self.live?.recover(from: error, input: input) == true { return }
                #endif
                self.failedTurn(draft, image, error: error)
            }
        }
    }

    private func textReply(_ input: String, persona: YunaPersona, image: Data?) async throws -> YunaDialogue? {
        if let customReply, !guided || image != nil {
            let id = token
            let raw = try await customReply(persona.localInstructions, input, history.local, image) { [weak self] prefix in
                guard let address = CompanionAddress.streaming(prefix) else { return }
                await self?.interpret(address, input:input, turn:id)
            }
            return YunaDialogue.parse(raw, persona: persona)
        }
        #if !COMPANION_STANDALONE
        if guided { try HybridRuntime.checkDevice() }
        #endif
        return try await history.respond(to: input, persona: persona)
    }

    private func failedTurn(_ draft: String, _ image: Data?, error: Error?) {
        interrupt()
        #if !COMPANION_STANDALONE
        // A frame from the live camera is never kept as a draft.
        if !hasDraft, live == nil { prompt = draft; photo = image }
        if let fault = error as? ChatFault { note = fault.message; return }
        if let fault = error as? CompanionAccountError, let text = accounts.message(for: fault) { note = text; return }
        #endif
        #if COMPANION_STANDALONE
        if !hasDraft { prompt = draft; photo = image }
        #endif
        note = companionText("voice.voice_conversation.no_reply_received")
    }

    func deliver(_ line: YunaDialogue, preparedAudio: Bool) {
        responseMotion = line.motion
        speak(line.speech, prepared: preparedAudio, intent: line.emotionIntent, face: line.expression)
    }

    private func speak(_ text: String, prepared: Bool = false, intent: CompanionEmotionIntent? = nil,
                       face: Expression? = nil) {
        clearSubtitles()
        reply = text
        var context = direction
        context.selecting = choosingCharacter
        #if !COMPANION_STANDALONE
        applyAudio(delivery, to: &context)
        #endif
        let touched = touchAllowed && touchEngine?.hint != nil
        var intent = intent
        intent?.contextualize(context, recentTouch: touched)
        if let intent, !prepared {
            presentText(intent, face: face)
            return
        }
        #if !COMPANION_STANDALONE
        guard prepared || prepareResponse(monitor: false) else { speechUnavailable(); return }
        phase = .thinking
        let expression = intent?.friendlyAffection == true ? intent?.emotion?.rigExpression ?? .amused : face ?? self.expression
        let amount = intent?.intensity ?? intensity
        responseFace = (expression, amount)
        var style = expression.rawValue
        var vocal: ContextualVocalExpressionPlanner.Input?
        if let intent {
            let intimate = intent.emotion == .fondness || intent.emotion == .heartbeat
            let emotion = intimate && !context.receptive ? nil : intent.emotion
            if let emotion { style = emotion.vocalStyle.rawValue }
            let feeling = EmotionToEffectMapper.target(emotion, strength: amount, context: context,
                                                       affinity: intent.affection)
            let purpose = context.affection == .boundary ? "boundary" :
                context.affection == .support ? "support" : intent.phrase?.rawValue
            let attention = max(context.confidence, touched ? 0.85 : 0.24 * context.rapport)
            vocal = .init(emotion: emotion?.rawValue ?? expression.rawValue, intent: purpose,
                          valence: feeling.valence, arousal: 2 * feeling.arousal - 1,
                          confidence: intent.confidence, salience: intent.salience,
                          affection: context.receptive ? feeling.affection : 0, direct: touched,
                          interaction: attention, style: context.style.rawValue, noEffect: intent.noEffect)
            if intent.friendlyAffection && responseMotion.isEmpty { responseMotion = [.eyeContact, .smile] }
            emotions.prepare(intent)
        }
        // The response face stays pending until the player actually starts.
        openANI.prepare(intent: intent)
        #if DEBUG
        CompanionSpeechTrace.current?.begin()
        #endif
        speech.respond(text, final: true, emotion: style, intensity: amount, vocal: vocal, rapport: direction.rapport)
        #else
        speechUnavailable()
        #endif
    }

    private func presentText(_ intent: CompanionEmotionIntent, face: Expression? = nil) {
        let gestures = responseMotion
        let blocked = direction.affection == .boundary || direction.affection == .support
        stopSession(keepingInput:false)
        showSilentSubtitles()
        emotions.presentText(intent)
        showingTextExpression = true
        expression = intent.emotion?.rigExpression ?? face ?? persona.fallback
        intensity = intent.intensity
        direction.phrase = intent.phrase
        direction.phraseRevision &+= 1
        if !blocked {
            let suggested: [MotionAction] = gestures.isEmpty && intent.friendlyAffection ? [.eyeContact, .smile] : gestures
            if !suggested.isEmpty { direction.cue(suggested, suggested: true) }
        }
        touchEngine?.rememberDelivery(emotionIntent)
    }

    private func speechUnavailable() {
        #if !COMPANION_STANDALONE
        if let event = emotions.unvoiced { presentText(event, face: responseFace?.expression) }
        else { interrupt() }
        #else
        interrupt()
        #endif
        note = companionText("voice.voice_conversation.voice_unavailable_for_this_passage")
    }
}

#if !COMPANION_STANDALONE
@MainActor enum CompanionPresenter {
    static func show(from presenter: UIViewController, dialogue: VoiceDialogue? = nil) {
        // She may already be here, in the small window.
        if CompanionFloat.shared.isShown { CompanionFloat.shared.restore(); return }
        guard presenter.presentedViewController == nil else { return }
        let profile = BotProfile.current
        let genome = DotGenome(profile.dna)
        let persona = YunaPersona(personality: profile.personality, genome: genome)
        let routes = CompanionRoutes()
        let state = CompanionScreen()
        weak var screen: UIViewController?
        var early: CompanionView?
        let page = {
            let page = CompanionView(onClose: { CompanionFloat.shared.minimise() }, persona: persona, deviceReply: routes.local, guided: routes.guided, remote: routes.remote,
                localAllowed: routes.allowsDevice, deviceSpeech: { identity, name in
                // Her timbre and resting pace are her own. The Dot lends only the chosen voice.
                .init(id: identity, name: name, personality: .init(neuralVoice: profile.personality?.neuralVoice), genome: nil)
            }, dialogue: dialogue, screen: state)
            page.media.host = screen
            if screen == nil { early = page }
            return page
        }
        let controller = UIHostingController(rootView:CompanionGate(look: CompanionCharacter.startup(defaults: .standard).character, screen: state,
                                                                        onClose: { CompanionFloat.shared.end() }, makePage: page).typed())
        screen = controller
        early?.media.host = controller
        early = nil
        CompanionMessages.shared.host = controller
        CompanionFloat.shared.present(controller, screen: state, over: presenter)
    }
}
#endif

#if COMPANION_WHISPER && COMPANION_STANDALONE
private final class CompanionCapture: @unchecked Sendable {
    private let lock = NSLock()
    private let converter: AVAudioConverter
    private let dest: AVAudioFormat
    private var samples: [Float] = []
    private var power = 0.0
    var level: Double { lock.withLock { power } }
    private var active = 0
    private var quiet = 0
    private var finished = false

    init?(inputFormat: AVAudioFormat) {
        guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0,
              let output = AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:16000,channels:1,interleaved:false),
              let converter = AVAudioConverter(from:inputFormat,to:output) else { return nil }
        self.converter = converter; self.dest = output
    }

    // Called by the single capture tap. No audio files or network requests.
    func append(_ buffer: AVAudioPCMBuffer) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !finished,
              let out = AVAudioPCMBuffer(pcmFormat:dest,frameCapacity:AVAudioFrameCount(ceil(Double(buffer.frameLength)*16000/buffer.format.sampleRate))+256)
        else { return false }
        var supplied = false
        var error: NSError?
        converter.convert(to:out,error:&error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true; status.pointee = .haveData; return buffer
        }
        let count = Int(out.frameLength)
        guard error == nil, let channel = out.floatChannelData?[0], count > 0 else { return false }
        var sum: Float = 0
        for i in stride(from:0,to:count,by:4) { sum += channel[i]*channel[i] }
        let rms = sqrt(sum/Float(max(1,(count+3)/4)))
        power += (min(1,Double(rms) * 9) - power) * 0.45
        if rms > 0.014 {
            active += count; quiet = 0
        } else if active > 0 { quiet += count }
        samples.append(contentsOf:UnsafeBufferPointer(start:channel,count:count))
        if active == 0 && samples.count > 8800 { samples.removeFirst(samples.count-8000) }
        if (active > 5000 && quiet > 16000) || samples.count >= 320000 { finished = true; return true }
        return false
    }

    func finish() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        finished = true
        guard active > 2200 else { return [] }
        return samples
    }
}

private actor CompanionWhisper {
    static var model: URL? { ModelFiles.shared.url("CompanionAssets/CompanionWhisper.bin") }
    private var context: UnsafeMutableRawPointer?

    func transcribe(_ audio: [Float]) -> String? {
        guard !Task.isCancelled, let model = Self.model else { return nil }
        if context == nil {
            context = model.path.withCString { VXCompanionWhisperOpen($0) }
        }
        guard let context else { return nil }
        // Pause boundaries let Whisper re-detect the language rather than
        // forcing every clause through the language of the first clause.
        let ranges = Self.phraseRanges(audio)
        var fragments: [String] = []
        for range in ranges {
            guard !Task.isCancelled else { return nil }
            if let fragment = decode(Array(audio[range]),using:context), !fragment.isEmpty { fragments.append(fragment) }
        }
        return fragments.joined(separator:" ").trimmingCharacters(in:.whitespacesAndNewlines)
    }

    private func decode(_ audio: [Float], using context: UnsafeMutableRawPointer) -> String? {
        let text = audio.withUnsafeBufferPointer { VXCompanionWhisperDecode(context,$0.baseAddress,Int32($0.count)) }
        guard let text else { return nil }
        defer { free(text) }
        return String(cString:text).trimmingCharacters(in:.whitespacesAndNewlines)
    }

    private static func phraseRanges(_ samples: [Float]) -> [Range<Int>] {
        let step = 320
        let threshold: Float = 0.012
        let minimumTalk = 9600, gap = 6560, padding = 2400
        var regions: [Range<Int>] = []
        var first: Int?, last: Int?
        for i in stride(from:0,to:samples.count,by:step) {
            let end = min(i+step,samples.count)
            var power: Float = 0
            for j in stride(from:i,to:end,by:4) { power += samples[j]*samples[j] }
            if sqrt(power / Float(max(1,(end-i+3)/4))) >= threshold {
                if first == nil { first = i }
                last = end
            } else if let from = first, let through = last, i-through >= gap {
                if through-from >= minimumTalk {
                    regions.append(max(0,from-padding)..<min(samples.count,through+padding))
                    first = nil; last = nil
                }
            }
        }
        if let from = first, let through = last, through-from >= minimumTalk/2 {
            regions.append(max(0,from-padding)..<min(samples.count,through+padding))
        }
        return (2...4).contains(regions.count) ? regions : [0..<samples.count]
    }

    deinit { if let context { VXCompanionWhisperClose(context) } }
}
#endif
