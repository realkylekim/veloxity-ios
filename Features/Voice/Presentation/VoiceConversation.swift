import AVFoundation
import CallKit
import NaturalLanguage
import Speech
import UIKit

struct VoiceStageState {
    enum Phase { case ready, preparing, listening, reviewing, thinking, speaking, blocked, failed, paused }
    let title:String, portrait:UIImage, elapsed:String, prompt:String, caption:String
    let phase:Phase
    let audioEnabled:Bool, continuous:Bool, canSend:Bool, canSpeak:Bool, needsSettings:Bool, canSelect:Bool
    let selectedID:String?, dots:[StudioDot], loadingDots:Bool, needsModel:Bool
}

enum VoiceStageAction {
    case back, end, audio, microphone, send, discard, settings, interrupt, select(String?), reloadDots
}

enum VoiceDotRun {
    static func answer(_ run:Object,id:String,dot:String) throws -> String? {
        guard run["id"] as? String == id, run["dotId"] as? String == dot,
              run["groupId"] == nil || run["groupId"] is NSNull else {
            throw ChatFault(status:409,message:L10n.string("errors.voice_conversation.this_reply_belongs_to_a", table: .errors))
        }
        switch run["status"] as? String {
        case "queued","running": return nil
        case "completed":
            guard let result = (run["result"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines),
                  !result.isEmpty else { throw ChatFault(status:0,message:L10n.string("errors.voice_conversation.no_reply_received", table: .errors)) }
            return DotContext.stripControlTokens(result)
        case "paused": throw ChatFault(status:409,message:L10n.string("errors.voice_conversation.task_paused_resume_in_dot", table: .errors))
        case "cancelled": throw ChatFault(status:409,message:L10n.string("errors.voice_conversation.task_stopped", table: .errors))
        case "failed": throw ChatFault(status:409,message:(run["error"] as? String) ?? L10n.string("errors.voice_conversation.task_failed", table: .errors))
        default: throw ChatFault(status:409,message:L10n.string("errors.voice_conversation.check_this_task_in_dot", table: .errors))
        }
    }
}

final class VoiceConversation: UIViewController, CXCallObserverDelegate {
    private weak var workspace: NativeWorkspace?
    private let generation: UUID
    private var threadID: UUID?
    private let speech = VoiceIntelligenceEngine.shared.makeSession()
    private var monitoring: Bool { speech.monitoring }
    private var requesting: Bool { speech.requesting }
    private let observer = CXCallObserver()
    private let calls = DotCalls.shared
    private var offerCall = true
    private var invitation:UUID?
    private var answeringInvitation = false
    private var callStarted = false
    private var muted = false
    private let liveSession = VoiceActivitySession()
    private let stage = VoiceStage()
    var stageView: VoiceStage { stage }
    var isMinimized = false
    private(set) var latestStageState: VoiceStageState?
    var isCallMuted: Bool { muted }
    private var inBackground = false
    private var interrupted = false
    private var closing = false
    private var continuous = false
    private var transcript = ""
    private var reply = ""
    private var errorMessage:String?
    private var audioEnabled = DisplayOptions.speakReplies
    private var timer:Timer?
    private var started:Date?
    private var pendingReply:UUID?
    private var turnEpoch:UInt64 = 0
    private var waiting:Task<Void,Never>?
    private var load:Task<Void,Never>?
    private var dots:[StudioDot] = []
    private var selected:StudioDot?
    private var history = VoiceDotContext()
    private var pack:Task<Void,Never>?
    private var streamMonitor:Task<Void,Never>?
    private var responseAudio = AudioIntelligenceContext.unknown
    private var responseText = ""
    private var responseVoice: VoiceIntelligenceEngine.Speaker?
    private var privateSession = false
    private let providerID = CustomProvider.selected
    private let providerName = CustomProvider.label
    private var suppressRead = false
    private var retry = StudioRetry()
    private var receipt:Task<String,Error>?
    private var capturing:Bool { speech.capturing }
    private var callActive = false
    private var foreground:Bool { !inBackground && (isMinimized || viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive) }
    // Only an explicitly started, system-activated call can continue while locked, or while System PiP / In-App PiP is active.
    private var activeCallAudio:Bool { callStarted && calls.managed && calls.audioActive && !callActive }
    private var canProcessSpeech:Bool {
        if callStarted && calls.managed { return activeCallAudio }
        if VoiceCallPiPCoordinator.shared.isSystemPiPActive || (isMinimized && !inBackground) { return true }
        return foreground
    }
    private var resumeAfterInterruption = false
    private var portrait = BotProfile.current.avatar(size:200)

    init(workspace:NativeWorkspace,dot:StudioDot? = nil,offerCall:Bool = true,invitation:UUID? = nil) {
        self.workspace = workspace
        generation = workspace.generation
        threadID = workspace.thread?.id
        super.init(nibName: nil, bundle: nil)
        self.offerCall = offerCall
        self.invitation = invitation
        privateSession = HybridRuntime.requiresDevice || workspace.archive?.attachments.owner == HybridRuntime.deviceSpace || workspace.archive == nil
        if let dot, dot.enabled {
            selected = dot
            dots = [dot]
            portrait = dot.portrait(200)
        }
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError() }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override func loadView() { view = stage }

    private var sameConversation:Bool {
        guard let workspace else { return false }
        return (workspace.composing || workspace.archive == nil) && workspace.generation == generation &&
            workspace.thread?.id == threadID
    }

    var blockReason: String? {
        if !callStarted && !isMinimized {
            guard let workspace, sameConversation else { return L10n.string("voice.voice_conversation.open_a_conversation_to_use", table: .voice) }
            guard providerID == CustomProvider.selected,
                  providerID == nil || (workspace.archive?.attachments.owner == HybridRuntime.deviceSpace && selected == nil) else {
                return L10n.string("voice.voice_conversation.reopen_voice_in_the_selected", table: .voice)
            }
            guard workspace.streamTask == nil, !workspace.speech.active, !workspace.importing else {
                return L10n.string("voice.voice_conversation.finish_the_current_action_in", table: .voice)
            }
            guard workspace.draftFiles.isEmpty, workspace.dock.textView.text.isEmpty else {
                return L10n.string("voice.voice_conversation.send_or_clear_the_draft", table: .voice)
            }
        }
        if callActive { return L10n.string("voice.voice_conversation.voice_is_paused_during_a", table: .voice) }
        if let selected, !dots.contains(where:{ $0.id == selected.id }) {
            return L10n.string("voice.voice_conversation.choose_an_available_dot", table: .voice)
        }
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        stage.onAction = { [weak self] in self?.handle($0) }
        configureLanguages()
        speech.allowed = { [weak self] in
            guard let self else { return false }
            return !closing && !interrupted && !callActive && canProcessSpeech && sameConversation
        }
        speech.onText = { [weak self] phrase, _ in
            guard let self, !muted else { return }
            transcript = phrase
            display()
        }
        speech.onFinal = { [weak self] words, audio in
            guard let self, continuous, !muted, pendingReply == nil else { return }
            transcript = words
            guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continuous = false
                display()
                return
            }
            send(audio: audio)
        }
        speech.onBargeIn = { [weak self] in
            guard let self else { return }
            stopWaiting(cancel: true)
            reply = ""
        }
        speech.onError = { [weak self] message in self?.fail(message) }
        speech.onLevel = { [weak self] level, pitch in
            self?.stage.updateLevel(level, pitch: pitch)
            VoiceCallPiPCoordinator.shared.syncAudio(level: level, pitch: pitch)
        }
        speech.onChange = { [weak self] in self?.display() }
        speech.onUnavailable = { [weak self] in
            self?.errorMessage = L10n.string("voice.voice_conversation.voice_unavailable_for_this_passage", table: .voice)
        }
        speech.onEnd = { [weak self] in self?.resumeAfterPlayback() }
        observer.setDelegate(self,queue:.main)
        callActive = observer.calls.contains { !$0.hasEnded && $0.uuid != self.calls.callID }
        let center = NotificationCenter.default
        center.addObserver(self,selector:#selector(background),name:UIApplication.didEnterBackgroundNotification,object:nil)
        center.addObserver(self,selector:#selector(finishActivity),name:UIApplication.willTerminateNotification,object:nil)
        center.addObserver(self,selector:#selector(sceneDisconnected(_:)),name:UIScene.didDisconnectNotification,object:nil)
        center.addObserver(self,selector:#selector(audioInterrupted(_:)),name:AVAudioSession.interruptionNotification,object:nil)
        center.addObserver(self,selector:#selector(routeChanged(_:)),name:AVAudioSession.routeChangeNotification,object:nil)
        center.addObserver(self,selector:#selector(refresh),name:UIApplication.didBecomeActiveNotification,object:nil)
        display()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        refresh()
        if blockReason == nil { TouchFeedback.shared.play(.voiceReady) }
        timer?.invalidate()
        let pulse = Timer(timeInterval:1,repeats:true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer = pulse
        RunLoop.main.add(pulse,forMode:.common)
        loadDots()
        if offerCall && !needsLocalModel {
            offerCall = false
            beginHandsFree()
            display()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if !VoiceCallPiPCoordinator.shared.isManaging(self) && !isMinimized && !closing && (isBeingDismissed || presentedViewController == nil) {
            teardown(cancel:true)
        }
    }

    private func loadDots() {
        guard !localOnly, !HybridRuntime.offline, let workspace, !workspace.temporary, sameConversation, load == nil else { return }
        let api = workspace.api
        load = Task { [weak self] in
            defer { self?.load = nil; self?.display() }
            do {
                let enabled = try await DotCommand.workspace(api:api).dots.filter(\.enabled)
                guard let self, !Task.isCancelled, sameConversation else { return }
                dots = enabled
                if let selected, let updated = dots.first(where:{ $0.id == selected.id }) {
                    self.selected = updated
                    portrait = updated.portrait(200)
                }
            } catch {
                guard !Task.isCancelled, let self, !capturing, pendingReply == nil else { return }
                if !HybridRuntime.ready { errorMessage = L10n.string("voice.voice_conversation.couldn_t_load_your_dots", table: .voice) }
            }
        }
        display()
    }

    private var canSelect:Bool {
        !answeringInvitation && !callStarted && workspace?.temporary == false && (!localOnly || !dots.isEmpty) && !capturing && pendingReply == nil && transcript.isEmpty && sameConversation
    }

    private var needsLocalModel:Bool {
        !callStarted && !capturing && !continuous && localOnly && !HybridRuntime.ready &&
            ManagedAccess.current == .unmanaged && IntelligencePolicy.current != .cloudOnly
    }
    private func handle(_ action:VoiceStageAction) {
        guard !closing else { return }
        switch action {
        case .back: leave(returnToChat:true)
        case .end: leave(returnToChat:false)
        case .settings:
            if let url = URL(string:UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        case .audio:
            audioEnabled.toggle()
            TouchFeedback.shared.play(audioEnabled ? .unmute : .mute)
            if !audioEnabled {
                suppressRead = true
                stopReading()
                if !capturing && pendingReply == nil { resumeListening() }
            } else if transcript.isEmpty && pendingReply == nil && !capturing { speak(reply) }
        case .microphone:
            if needsLocalModel { ModelHub.show(self); return }
            if callStarted && muted {
                calls.setMuted(false)
                setMuted(false)
            } else if monitoring {
                stopWaiting(cancel:true)
                stopReading()
                reply = ""
                resumeListening()
            } else if capturing && callStarted {
                calls.setMuted(true)
                setMuted(true)
            } else if capturing {
                continuous = false
                let wasListening = speech.active
                stopInput()
                if wasListening { TouchFeedback.shared.play(.voiceStop) }
            } else { beginHandsFree() }
        case .discard:
            transcript = ""
            errorMessage = nil
            retry = StudioRetry()
        case .send: send()
        case .interrupt:
            turnEpoch &+= 1
            stopReading()
            stopInput()
            stopWaiting(cancel:true)
            if callStarted && !muted { resumeListening() }
            else if !callStarted { continuous = false }
            TouchFeedback.shared.play(.voiceInterrupt)
        case .reloadDots:
            guard canSelect else { return }
            errorMessage = nil
            loadDots()
        case .select(let id):
            guard canSelect, id != selected?.id else { return }
            let next = dots.first { $0.id == id }
            guard id == nil || next != nil else { return }
            turnEpoch &+= 1
            continuous = false
            stopReading()
            invitation = nil
            selected = next
            history = VoiceDotContext()
            responseVoice = nil
            speech.cancel()
            retry = StudioRetry()
            portrait = next?.portrait(200) ?? BotProfile.current.avatar(size:200)
            reply = ""
            errorMessage = nil
            TouchFeedback.shared.play(.detent)
        }
        display()
    }

    private func beginHandsFree() {
        guard !answeringInvitation, !capturing, transcript.isEmpty, pendingReply == nil, blockReason == nil, foreground else { return }
        if callStarted {
            guard canProcessSpeech else { return }
            continuous = true
            interrupted = false
            if muted { calls.setMuted(false); setMuted(false) }
            else { listen() }
            return
        }
        if localOnly { privateSession = true }
        guard !closing, !needsLocalModel else { return }
        guard let workspace, !calls.isActive else { return }
        if invitation != nil && selected != nil && (localOnly || HybridRuntime.offline) {
            errorMessage = HybridRuntime.needsCloud.localizedDescription
            display()
            return
        }
        guard speech.acquire() else {
            errorMessage = L10n.string("voice.voice_conversation.voice_is_paused_during_a", table: .voice)
            display()
            return
        }
        if let id = invitation,let dot = selected {
            answeringInvitation = true
            Task { [self] in
                defer {
                    answeringInvitation = false
                    if !callStarted { speech.cancel() }
                }
                do {
                    let route = "dots/calls/"+id.uuidString
                    _ = try await workspace.api.json(route,"PUT",["state":"answered","direction":"incoming","dotId":dot.id])
                    guard !self.closing,self.foreground,self.sameConversation,self.selected?.id == dot.id,self.speech.isOwner,
                          !self.calls.isActive,!self.localOnly,!self.capturing,self.blockReason == nil else {
                        if !self.localOnly { _ = try await workspace.api.json(route,"PUT",["state":"ended","direction":"incoming"]) }
                        return
                    }
                    self.invitation = nil
                    self.startVoiceSession(workspace,id)
                } catch { self.errorMessage = error.localizedDescription; self.display() }
            }
        } else { startVoiceSession(workspace,nil) }
    }

    private func startVoiceSession(_ workspace:NativeWorkspace,_ invite:UUID?) {
        stopReading()
        continuous = true
        callStarted = true
        muted = false
        calls.start(workspace:workspace,dot:selected,invitation:invite,activate:{ [weak self] in
            guard let self, !closing, callStarted, !muted else { return }
            listen()
        },mute:{ [weak self] value in self?.setMuted(value) },end:{ [weak self] in
            guard let self, callStarted, !closing else { return }
            callStarted = false
            leave(returnToChat:false)
        },interrupted:{ [weak self] paused in
            guard let self, callStarted, !closing else { return }
            if paused { pauseSession() }
            else { resumeSession() }
        })
    }

    private func setMuted(_ value:Bool) {
        guard callStarted, !closing, value != muted else { return }
        muted = value
        if value { stopInput() }
        else if continuous, !speech.speaking { resumeListening() }
        TouchFeedback.shared.play(value ? .mute : .unmute)
        display()
    }

    private func finishCall() {
        guard callStarted else { return }
        callStarted = false
        resumeAfterInterruption = false
        muted = false
        calls.finish()
    }

    private func listen() {
        guard !closing, !muted, canProcessSpeech, !capturing, transcript.isEmpty, pendingReply == nil, blockReason == nil else { return }
        stopReading()
        errorMessage = nil
        interrupted = false
        speech.managed = calls.managed
        speech.listen(name: selected?.name ?? BotProfile.current.name, announce: true)
        display()
    }

    private func resumeListening() {
        guard continuous, !muted, !interrupted, !closing, canProcessSpeech,
              !capturing, pendingReply == nil, !speech.speaking else { return }
        listen()
    }

    private func stopInput() { speech.stopInput() }

    private func fail(_ message:String) {
        guard !closing else { return }
        continuous = false
        speech.cancel()
        finishCall()
        errorMessage = message
        TouchFeedback.shared.play(.warning)
        display()
    }
    /// Capture the response ID synchronously. A later reply or another account must never be read aloud.
    func sendConfirmed(_ message: String) -> UUID? {
        guard !closing, let workspace, workspace.streamTask == nil, selected == nil, blockReason == nil, !capturing, pendingReply == nil,
              !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, message.utf16.count <= 16000 else { return nil }
        workspace.dock.textView.text = message
        workspace.sendOrStop(voice: true, voiceEvidence: responseAudio)
        guard workspace.streamTask != nil, let response = workspace.thread?.turns.last, response.role == "assistant" else {
            workspace.dock.textView.text = ""
            workspace.updateDock()
            return nil
        }
        threadID = workspace.thread?.id
        return response.id
    }

    private func send(audio: AudioIntelligenceContext = .unknown) {
        let question = transcript.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !question.isEmpty, question.utf16.count <= limit, let workspace, !closing, !capturing,
              pendingReply == nil, blockReason == nil, canProcessSpeech else {
            continuous = false
            display()
            return
        }
        errorMessage = nil
        turnEpoch &+= 1
        let activeEpoch = turnEpoch
        if callStarted { calls.append(role:"user",text:question) }
        responseAudio = audio
        responseText = question
        let id = voiceID
        responseVoice = .init(id: id, name: selected?.name ?? BotProfile.current.name,
                              personality: selected == nil ? BotProfile.current.personality : nil, genome: genome)
        suppressRead = false
        if HybridRuntime.requiresDevice { privateSession = true }
        if providerID != nil || workspace.archive == nil || (selected != nil && localOnly) ||
            (privateSession && workspace.archive?.attachments.owner != HybridRuntime.deviceSpace && !HybridRuntime.requiresDevice) {
            localReply(question,epoch:activeEpoch)
        } else if let selected {
            sendDot(question,to:selected,api:workspace.api,epoch:activeEpoch)
        } else {
            guard let id = sendConfirmed(question), let stream = workspace.streamTask else {
                fail(workspace.status.text ?? L10n.string("voice.voice_conversation.couldn_t_send_this_message", table: .voice))
                return
            }
            pendingReply = id
            streamMonitor?.cancel()
            streamMonitor = Task { [weak self, weak workspace] in
                var previous = ""
                while !Task.isCancelled {
                    guard let self, pendingReply == id, turnEpoch == activeEpoch, sameConversation, !closing,
                          let turn = workspace?.thread?.turns.last, turn.id == id else { return }
                    if previous != turn.content {
                        previous = turn.content
                        self.stream(DotContext.stripControlTokens(previous))
                    }
                    do { try await Task.sleep(for:.milliseconds(85)) } catch { return }
                }
            }
            waiting = Task { [weak self] in
                await stream.value
                guard let self, !closing, pendingReply == id, turnEpoch == activeEpoch else { return }
                pendingReply = nil
                guard sameConversation, let response = workspace.thread?.turns.last, response.id == id else { display(); return }
                if response.failed == true { fail(workspace.status.text ?? L10n.string("voice.voice_conversation.no_reply_received", table: .voice)); return }
                let answer = DotContext.stripControlTokens(response.excerpt)
                // onLocal marks the actual response, including automatic fallback.
                // Network reachability may already have changed again.
                let route: VoiceDialogue.Route = response.deviceOnly == true ? .device : .cloud
                workspace.voiceDialogue.append(question, answer, from: .voice, via: route)
                received(answer)
            }
        }
        reply = ""
        transcript = ""
        if audioEnabled, let responseVoice {
            speech.managed = calls.managed
            speech.beginResponse(responseVoice, question: question, audio: audio, monitor: continuous && !muted)
        }
        display()
    }

    private func sendDot(_ question:String,to target:StudioDot,api:ChatAPI,epoch:UInt64) {
        let task = question
        let command = DotCommand(dot:.init(id:target.id,name:target.name),task:task)
        let key = UUID(uuidString:retry.id(for:["task":task,"dotId":target.id])) ?? UUID()
        let token = UUID()
        pendingReply = token
        TouchFeedback.shared.play(.send)
        // Do not cancel an in-flight creation. Resolve its receipt first so
        // that End can also stop a job accepted during a slow connection.
        let conversationID = history.conversationID
        let submission = Task { try await command.send(api:api,requestID:key,conversationID:conversationID) }
        receipt = submission
        waiting = Task { [weak self] in
            var accepted = false
            do {
                let id = try await submission.value
                guard let self, !Task.isCancelled, pendingReply == token, turnEpoch == epoch, sameConversation, !closing else { return }
                accepted = true
                retry = StudioRetry()
                let deadline = ContinuousClock.now + .seconds(120)
                while pendingReply == token && turnEpoch == epoch && sameConversation && !closing {
                    try Task.checkCancellation()
                    let body = try await api.json("dots/runs/"+id)
                    guard pendingReply == token, turnEpoch == epoch, sameConversation, !closing else { return }
                    if let result = try VoiceDotRun.answer(body,id:id,dot:target.id) {
                        let answer = DotContext.reply(result, to: question)
                        pendingReply = nil
                        receipt = nil
                        history.accept(question,answer:answer,dot:target.id)
                        received(answer)
                        return
                    }
                    if ContinuousClock.now >= deadline {
                        throw ChatFault(status:0,message:L10n.string("errors.voice_conversation.still_working_follow_this_task", table: .errors))
                    }
                    try await Task.sleep(for:.milliseconds(850))
                }
            } catch {
                guard let self, pendingReply == token, turnEpoch == epoch, !closing, sameConversation else { return }
                pendingReply = nil
                receipt = nil
                if !accepted, IntelligencePolicy.current == .automatic, HybridRuntime.ready,
                   HybridRuntime.shouldFallback(error), !Task.isCancelled {
                    // The cloud may already have received this idempotent task.
                    // Generate text locally only, never resubmit or invoke tools.
                    localReply(question,epoch:epoch)
                    return
                }
                if !accepted { transcript = question }
                fail(NativeWorkspace.readableError(error))
            }
        }
    }

    private func stopWaiting(cancel:Bool) {
        turnEpoch &+= 1
        streamMonitor?.cancel()
        guard let id = pendingReply else { return }
        pendingReply = nil
        waiting?.cancel()
        if cancel, let workspace, sameConversation {
            if let receipt {
                let api = workspace.api
                Task { [weak self, weak workspace] in
                    do {
                        let id = try await receipt.value
                        _ = try await api.json("dots/runs/"+id+"/cancel","POST",[:])
                    } catch {
                        let message = L10n.string("voice.voice_conversation.couldn_t_confirm_cancellation_check", table: .voice)
                        if let self, !closing, pendingReply == nil, !capturing { fail(message) }
                        else { workspace?.status.text = message }
                    }
                }
            } else if workspace.thread?.turns.last?.id == id { workspace.streamTask?.cancel() }
        }
        waiting = nil
        receipt = nil
        retry = StudioRetry()
    }

    private func localReply(_ question:String,epoch:UInt64 = 0) {
        let token = UUID(), id = voiceID
        let capturedEpoch = epoch == 0 ? turnEpoch : epoch
        pendingReply = token
        let sessionKey = selected == nil ? CompanionRuntime.primary : id
        let deviceOnly = providerID == nil || HybridRuntime.offline
        let destination: VoiceDialogue.Route = deviceOnly ? .device : (providerID.map(VoiceDialogue.Route.provider) ?? .device)
        let source: VoiceDialogue.Surface = selected.map { .dot($0.id) } ?? .voice
        let memory = workspace?.voiceDialogue
        var voiceHistory = memory?.turns(for: source, via: destination) ?? []
        if voiceHistory.isEmpty, deviceOnly, providerID == nil, selected == nil {
            voiceHistory = history.coherentSessionTurns(for: sessionKey, fallbackThread: workspace?.thread)
        }
        let hint = deviceOnly ? responseAudio.promptHint : nil
        let compiled = DotContext.compile(
            route:providerID == nil ? .device : .provider,
            query:question,
            thread:workspace?.thread,
            selected:selected,
            deviceOwner:workspace?.archive?.attachments.owner == HybridRuntime.deviceSpace || workspace?.archive == nil,
            voiceTurns:voiceHistory
        )
        waiting = Task { [weak self] in
            do {
                let speaker = selected?.id ?? PersonalSettings.main
                let agent = AgentKit.spoken(for:speaker,asking:question)
                let rawAnswer = try await HybridRuntime.acting(as:speaker,in:workspace?.thread?.id,fleeting:workspace?.temporary == true) { try await AgentRuntime.$session.withValue(agent) { try await HybridRuntime.local(
                    instruction:compiled.instructions,
                    history:compiled.dialogueHistory,
                    prompt:question,
                    images:[],
                    mode:"voice",
                    effort:"fast",
                    deviceVoiceHint:hint, deviceOnly:deviceOnly
                ) { [weak self] snapshot in
                    await self?.accept(snapshot,question:question,token:token,epoch:capturedEpoch)
                } } }
                guard let self, !Task.isCancelled, pendingReply == token, turnEpoch == capturedEpoch, sameConversation, !closing else { return }
                pendingReply = nil
                let answer = DotContext.reply(rawAnswer, to: question)
                memory?.append(question, answer, from: source, via: destination)
                received(answer)
            } catch {
                guard let self, pendingReply == token, turnEpoch == capturedEpoch, !closing, !Task.isCancelled else { return }
                pendingReply = nil
                transcript = question
                fail(NativeWorkspace.readableError(error))
            }
        }
    }

    private func accept(_ snapshot:String,question:String,token:UUID,epoch:UInt64) {
        guard pendingReply == token, turnEpoch == epoch, !closing, sameConversation else { return }
        stream(DotContext.reply(snapshot, to: question, final: false))
    }

    private func stream(_ snapshot:String) {
        reply = snapshot
        if audioEnabled, !suppressRead, !interrupted, canProcessSpeech {
            speech.respond(snapshot, final: false)
        }
        display()
    }

    private func received(_ answer:String) {
        streamMonitor?.cancel()
        reply = VoiceIntelligenceEngine.Session.plain(answer)
        if callStarted { calls.append(role:"assistant",text:reply) }
        if audioEnabled, !suppressRead, !interrupted, canProcessSpeech {
            speech.respond(answer, final: true)
        } else { resumeAfterPlayback() }
        display()
    }

    static func distinct(_ words:String,from playback:String) -> Bool {
        VoiceInterruption.distinct(words, from: playback)
    }

    private func speak(_ phrase:String) {
        guard let responseVoice, !phrase.isEmpty else { return }
        speech.managed = calls.managed
        speech.beginResponse(responseVoice, question: responseText, audio: responseAudio, monitor: continuous && !muted)
        speech.respond(phrase, final: true)
    }

    private func resumeAfterPlayback() {
        guard pendingReply == nil, !closing, continuous, !muted, !interrupted, canProcessSpeech else { return }
        if !speech.continueListening() { resumeListening() }
        display()
    }

    private func stopReading() { speech.stopSpeaking() }

    nonisolated func callObserver(_ callObserver:CXCallObserver,callChanged call:CXCall) {
        Task { @MainActor [weak self] in
            guard let self, !closing else { return }
            callActive = observer.calls.contains { !$0.hasEnded && $0.uuid != self.calls.callID }
            if callActive { pauseSession() } else { resumeSession(); display() }
        }
    }

    private func pauseSession() {
        if activeOrPendingCall && continuous { resumeAfterInterruption = true }
        suspend()
    }

    private var activeOrPendingCall:Bool { callStarted && calls.managed }

    private func resumeSession() {
        guard !closing, resumeAfterInterruption, activeCallAudio, sameConversation else { return }
        resumeAfterInterruption = false
        interrupted = false
        // Never auto-send a partial phrase captured before an interruption.
        continuous = transcript.isEmpty
        if continuous && !muted { resumeListening() }
        display()
    }

    @objc private nonisolated func audioInterrupted(_ note:Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let kind = AVAudioSession.InterruptionType(rawValue:raw) else { return }
        let options = AVAudioSession.InterruptionOptions(rawValue:note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
        Task { @MainActor [weak self] in
            if kind == .began { self?.pauseSession() }
            else if options.contains(.shouldResume) { self?.resumeSession() }
            else { self?.resumeAfterInterruption = false }
        }
    }

    @objc private nonisolated func routeChanged(_ note:Notification) {
        guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue:raw) == .oldDeviceUnavailable else { return }
        Task { @MainActor [weak self] in self?.resumeAfterInterruption = false; self?.suspend() }
    }

    private func suspend() {
        guard !closing else { return }
        interrupted = true
        continuous = false
        // The playback transaction is gone. A late completion may update
        // the transcript, but must not restart or stall the resumed call.
        if pendingReply != nil { suppressRead = true }
        speech.cancel()
        display()
    }

    @objc private func background() {
        inBackground = true
        if VoiceCallPiPCoordinator.shared.isManaging(self) && (callStarted || continuous || capturing || pendingReply != nil || speech.speaking) {
            VoiceCallPiPCoordinator.shared.handleAppDidEnterBackground()
            return
        }
        if !activeCallAudio { pauseSession() }
    }
    @objc private func refresh() {
        inBackground = false
        if AVAudioApplication.shared.recordPermission == .granted && (WhisperStream.isAvailable || SFSpeechRecognizer.authorizationStatus() == .authorized) {
            if interrupted { errorMessage = nil }
        }
        display()
    }
    @objc private func finishActivity() { liveSession.finish() }

    @objc private func sceneDisconnected(_ notification: Notification) {
        guard notification.object as? UIWindowScene === viewIfLoaded?.window?.windowScene else { return }
        teardown(cancel:true)
    }

    private var limit:Int { selected == nil ? 16000 : 3000 }

    private func tick() {
        if !sameConversation && !isMinimized && !VoiceCallPiPCoordinator.shared.isManaging(self) {
            teardown(cancel:false)
            dismiss(animated:true)
            return
        }
        display()
    }

    private func display() {
        guard !closing, isViewLoaded else { return }
        let busy = pendingReply != nil
        let block = busy ? nil : blockReason
        let reviewing = !busy && !capturing && !transcript.isEmpty
        let phase:VoiceStageState.Phase
        var prompt = ""
        if let block {
            phase = .blocked
            prompt = block
        } else if speech.speaking { phase = speech.audible ? .speaking : .thinking }
        else if busy { phase = .thinking }
        else if requesting { phase = .preparing }
        else if speech.active { phase = .listening }
        else if reviewing {
            phase = .reviewing
            prompt = errorMessage ?? (transcript.utf16.count > limit ?
                L10n.string("voice.voice_conversation.too_long_return_to_chat", table: .voice) : L10n.string("voice.voice_conversation.review_before_sending", table: .voice))
        } else if let errorMessage { phase = .failed; prompt = errorMessage }
        else if interrupted { phase = .paused }
        else {
            phase = .ready
            if muted { prompt = L10n.string("voice.voice_conversation.microphone_muted", table: .voice) }
            else if reply.isEmpty {
                if pack != nil { prompt = L10n.string("voice.voice_conversation.installing_dictation_language", table: .voice) }
                else if let providerName {
                    prompt = L10n.format("voice.voice_conversation.voice_is_transcribed_here_text", table: .voice, String(describing: providerName))
                } else if localOnly {
                    prompt = HybridRuntime.ready ? L10n.string("voice.voice_conversation.speech_and_replies_stay_on", table: .voice)
                        : L10n.string("voice.voice_conversation.choose_an_installed_model_in", table: .voice)
                } else { prompt = L10n.string("voice.voice_conversation.speech_is_recognized_on_this", table: .voice) }
                if selected != nil && !localOnly { prompt += L10n.string("voice.voice_conversation.tasks_are_saved_in_dot", table: .voice) }
            }
        }
        let missing = phase == .ready && needsLocalModel
        if started == nil && block == nil && view.window != nil && (callStarted || capturing || busy) { started = Date() }
        let seconds = max(0,Int(-(started?.timeIntervalSinceNow ?? 0)))
        let denied = phase == .failed && (AVAudioApplication.shared.recordPermission == .denied ||
            (SFSpeechRecognizer.authorizationStatus() == .denied && !WhisperStream.isAvailable))
        let stateSnapshot = VoiceStageState(title:selected?.name ?? BotProfile.current.name,portrait:portrait,
            elapsed:started == nil ? "" : String(format:"%d:%02d",seconds/60,seconds%60),
            prompt:prompt,caption:(capturing && !monitoring) || reviewing ? transcript : reply,phase:phase,
            audioEnabled:audioEnabled,continuous:continuous,canSend:reviewing && block == nil && transcript.utf16.count <= limit,
            canSpeak:!busy && !reviewing && block == nil,needsSettings:denied,canSelect:canSelect,
            selectedID:selected?.id,dots:dots,loadingDots:load != nil,needsModel:missing)
        latestStageState = stateSnapshot
        stage.render(stateSnapshot)
        if VoiceCallPiPCoordinator.shared.isManaging(self) {
            VoiceCallPiPCoordinator.shared.syncLiveState(stateSnapshot,muted:muted)
        }
        if calls.managed {
            // Physical iOS devices use native CallKit Dynamic Island & Lock Screen call UI;
            // suppress ActivityKit Live Activity so it never competes with CallKit.
            liveSession.finish()
        } else if let started, sameConversation || isMinimized || callStarted {
            let state:VoiceActivitySession.Phase
            if (inBackground && !activeCallAudio && !VoiceCallPiPCoordinator.shared.isSystemPiPActive) || interrupted || block != nil { state = .paused }
            else if busy || speech.speaking { state = .replying }
            else if speech.active { state = .listening }
            else if reviewing { state = .reviewing }
            else { state = .ready }
            liveSession.update(state,startedAt:started)
        }
    }

    private func teardown(cancel:Bool) {
        turnEpoch &+= 1
        closing = true
        responseAudio = .unknown
        responseText = ""
        continuous = false
        timer?.invalidate()
        load?.cancel()
        pack?.cancel()
        observer.setDelegate(nil,queue:nil)
        speech.cancel()
        stopWaiting(cancel:cancel)
        finishActivity()
        finishCall()
    }

    override func accessibilityPerformEscape() -> Bool { leave(returnToChat:true); return true }

    func toggleMuteFromPiP() {
        handle(.microphone)
    }

    func endCallFromPiP() {
        leave(returnToChat:false)
    }

    private func leave(returnToChat:Bool) {
        let hasLiveCall = callStarted || continuous || capturing || pendingReply != nil || speech.speaking || started != nil
        if returnToChat && hasLiveCall && VoiceCallPiPCoordinator.shared.isManaging(self) {
            VoiceCallPiPCoordinator.shared.minimizeToInAppPiP()
            return
        }
        teardown(cancel:!returnToChat)
        TouchFeedback.shared.play(.voiceExit)
        if returnToChat, !transcript.isEmpty, sameConversation, let workspace, workspace.streamTask == nil,
           workspace.draftFiles.isEmpty, workspace.dock.textView.text.isEmpty {
            workspace.dock.textView.text = transcript
            workspace.updateDock()
            workspace.saveCurrentDraft()
        }
        if VoiceCallPiPCoordinator.shared.isManaging(self) {
            VoiceCallPiPCoordinator.shared.endCall()
        } else {
            dismiss(animated:true)
        }
    }
}

private extension VoiceConversation {
    var localOnly:Bool {
        privateSession || HybridRuntime.requiresDevice || workspace?.archive == nil ||
            workspace?.archive?.attachments.owner == HybridRuntime.deviceSpace
    }
    var voiceID:String {
        selected?.id ?? BotProfile.current.character.rawValue
    }
    var genome:DotGenome? {
        if let selected { return DotGenome(selected.dna) }
        return DotGenome(BotProfile.current.dna)
    }
    func configureLanguages() {
        stage.languageMenu = UIMenu(children:[UIDeferredMenuElement.uncached { [weak self] done in
            Task { @MainActor [weak self] in
                guard let self else { done([]); return }
                var installed:Set<String> = []
                var supported:Set<String> = []
                if #available(iOS 26,*) {
                    installed = Set(await DictationTranscriber.installedLocales.map { $0.language.maximalIdentifier })
                    supported = Set(await DictationTranscriber.supportedLocales.map { $0.language.maximalIdentifier })
                }
                let automatic = UIAction(title:L10n.string("voice.voice_conversation.automatic", table: .voice),image:UIImage(icon:"waveform"),
                                         state:speech.language == nil ? .on : .off) { [weak self] _ in self?.choose(nil) }
                let whisperInstalled = WhisperStream.isAvailable
                var languages:[UIMenuElement] = [automatic]
                var downloads:[UIMenuElement] = []
                for (code,name) in zip(VoiceLanguages.codes, VoiceLanguages.names) {
                    let locale = Locale(identifier:code)
                    let id = locale.language.maximalIdentifier
                    let local = whisperInstalled || SFSpeechRecognizer(locale:locale)?.supportsOnDeviceRecognition == true
                    languages.append(UIAction(title:name,image:UIImage(icon:local ? "mic" : "mic.slash"),
                                              attributes:local ? [] : .disabled,state:speech.language == code ? .on : .off) { [weak self] _ in
                        self?.choose(code)
                    })
                    if #available(iOS 26,*), supported.contains(id) {
                        let ready = installed.contains(id)
                        downloads.append(UIAction(title:name,image:UIImage(icon:ready ? "checkmark.circle" : "arrow.down.circle"),
                                                  attributes:ready || pack != nil ? .disabled : []) { [weak self] _ in self?.install(locale) })
                    }
                }
                var rows:[UIMenuElement] = [UIMenu(options:.displayInline,children:languages)]
                if !downloads.isEmpty {
                    rows.append(UIMenu(title:L10n.string("voice.voice_conversation.language_packs", table: .voice),image:UIImage(icon:"arrow.down.circle"),children:downloads))
                }
                if !callStarted, IntelligencePolicy.current != .cloudOnly, ManagedAccess.current == .unmanaged {
                    rows.append(UIAction(title:L10n.string("voice.voice_conversation.local_model_hub", table: .voice),image:UIImage(icon:"cpu")) { [weak self] _ in
                        guard let self, !capturing else { return }
                        ModelHub.show(self)
                    })
                }
                if !callStarted, workspace?.archive != nil, workspace?.temporary == false {
                    rows.append(UIAction(title:L10n.string("voice.voice_conversation.call_history", table: .voice),image:UIImage(icon:"clock.arrow.circlepath")) { [weak self] _ in
                        guard let self, let workspace else { return }
                        calls.history(from:self,workspace:workspace)
                    })
                }
                done(rows)
            }
        }])
    }

    func choose(_ code:String?) {
        guard !capturing, pendingReply == nil else { return }
        speech.language = code
        UserDefaults.standard.set(code,forKey:"voice.language")
        errorMessage = nil
        TouchFeedback.shared.play(.detent)
        display()
    }

    @available(iOS 26,*)
    func install(_ locale:Locale) {
        guard pack == nil, !closing else { return }
        errorMessage = nil
        pack = Task { [weak self] in
            defer { self?.pack = nil; self?.display() }
            do {
                let module = DictationTranscriber(locale:locale,preset:.progressiveShortDictation)
                if let request = try await AssetInventory.assetInstallationRequest(supporting:[module]) {
                    try await request.downloadAndInstall()
                }
                guard !Task.isCancelled else { return }
                if await AssetInventory.status(forModules:[module]) == .installed {
                    self?.choose(locale.identifier)
                } else { self?.errorMessage = L10n.string("voice.voice_draft.on_device_speech_recognition_is", table: .voice) }
            } catch { if !Task.isCancelled { self?.errorMessage = error.localizedDescription } }
        }
        display()
    }
}
