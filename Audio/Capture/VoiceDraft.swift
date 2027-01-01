import AVFoundation
import NaturalLanguage
import Speech
import UIKit

/// Support for local speech does not guarantee that the installed language
/// asset is readable. A failed startup may use another Apple recognizer, but
/// must never silently change the user's language or writing system.
enum VoiceRecognitionPolicy {
    static func alternates(for original:Locale, supported:Set<Locale>, preferred:[String]) -> [Locale] {
        let language = original.language
        guard let code = language.languageCode else { return [] }
        let preferredIDs = preferred.map { Locale(identifier:$0).language.maximalIdentifier }
        return supported.filter { candidate in
            let alternate = candidate.language
            return alternate.languageCode == code && alternate.script == language.script
                && alternate.maximalIdentifier != language.maximalIdentifier
        }.sorted { left,right in
            let a = preferredIDs.firstIndex(of:left.language.maximalIdentifier) ?? Int.max
            let b = preferredIDs.firstIndex(of:right.language.maximalIdentifier) ?? Int.max
            return a == b ? left.identifier < right.identifier : a < b
        }
    }

    static func recover(_ error:NSError,hasText:Bool,retried:Bool) -> Bool {
        !hasText && !retried && error.domain == "kLSRErrorDomain" && [102,300].contains(error.code)
    }

    static func explanation(_ error:NSError) -> String {
        switch (error.domain,error.code) {
        case ("kLSRErrorDomain",102),("kLSRErrorDomain",300):
            return L10n.string("voice.voice_draft.speech_couldn_t_start_check", table: .voice)
        case ("kLSRErrorDomain",201):
            return L10n.string("voice.voice_draft.enable_dictation_in_settings_general", table: .voice)
        case ("kAFAssistantErrorDomain",203):
            return L10n.string("voice.voice_draft.speech_recognition_stopped_check_your", table: .voice)
        case ("kAFAssistantErrorDomain",1110):
            return L10n.string("voice.voice_draft.no_speech_detected_try_speaking", table: .voice)
        case ("kAFAssistantErrorDomain",1700):
            return L10n.string("voice.voice_draft.allow_speech_recognition_in_settings", table: .voice)
        default: return error.localizedDescription
        }
    }
}

/// One tap for the entire recording. A replacement request receives the
/// opening audio in order before accepting live buffers. Discard that small
/// in-memory prefix on first text, timeout, recovery or stop.
final class VoiceAudioInput: @unchecked Sendable {
    private let lock = NSLock()
    private var request:SFSpeechAudioBufferRecognitionRequest?
    private var opening:[AVAudioPCMBuffer] = []
    private var remaining:TimeInterval = 3
    private var retained:[AVAudioPCMBuffer] = []
    private var budget:TimeInterval = 0

    // Keep only short turns for on-device language rescoring. Never identify
    // a language from a truncated clip and then submit only that prefix.
    func enableReplay() { lock.withLock { budget = 12 } }
    func takeReplay() -> [AVAudioPCMBuffer] {
        lock.withLock {
            defer { retained.removeAll(); budget = 0 }
            return retained
        }
    }
    private var ended = false
    // Normalized autocorrelation on a bounded window. Unvoiced buffers
    // produce no pitch cue. No retained samples or allocations in the tap.
    static func frequency(_ samples:UnsafePointer<Float>, count:Int, rate:Double) -> CGFloat {
        guard rate > 0 else { return 0 }
        let step = max(1,Int(rate / 6000))
        let hz = rate / Double(step)
        let n = min(count/step,Int(hz*0.04))
        let upper = min(n/2,Int(hz/75))
        let lower = max(1,Int(hz/420))
        guard upper > lower else { return 0 }
        var best:Float = 0.58
        var lag = 0
        for k in lower...upper {
            var cross:Float = 0, power:Float = 0
            for i in 0..<(n-k) {
                let a = samples[i*step], b = samples[(i+k)*step]
                cross += a*b
                power += a*a+b*b
            }
            let score = 2*cross/max(0.00001,power)
            if score > best + 0.015 { best = score; lag = k }
        }
        return lag > 0 ? CGFloat(hz/Double(lag)) : 0
    }

    func append(_ buffer:AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let request, !ended else { return }
        if budget > 0 {
            budget -= Double(buffer.frameLength) / buffer.format.sampleRate
            if budget > 0, let copy = buffer.copy() as? AVAudioPCMBuffer {
                retained.append(copy)
            } else { budget = 0; retained.removeAll() }
        }
        if remaining > 0 {
            remaining -= Double(buffer.frameLength) / buffer.format.sampleRate
            if remaining > 0, let copy = buffer.copy() as? AVAudioPCMBuffer {
                opening.append(copy)
            } else {
                remaining = 0
                opening.removeAll()
            }
        }
        request.append(buffer)
    }

    func attach(_ next:SFSpeechAudioBufferRecognitionRequest, replay:Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !replay || remaining > 0 else { return false }
        request?.endAudio()
        request = next
        if replay {
            for buffer in opening { next.append(buffer) }
            opening.removeAll()
            remaining = 0
        }
        if ended { next.endAudio() }
        return true
    }

    func discardOpening() {
        lock.lock()
        defer { lock.unlock() }
        remaining = 0
        opening.removeAll()
    }

    func finish() {
        lock.lock()
        defer { lock.unlock() }
        if !ended { request?.endAudio() }
        ended = true
        request = nil
    }
}

@MainActor
final class VoiceRecognitionSession {
    let input = VoiceAudioInput()
    private var recognizer:SFSpeechRecognizer
    private var task:SFSpeechRecognitionTask?
    private var attempt = 0
    var alternatives:[Locale] = []
    var contextualStrings: [String] = []
    private var best:(String,Float,Locale,[WhisperStream.Word])?
    private(set) var words: [WhisperStream.Word] = []
    private var replay:[AVAudioPCMBuffer] = []
    private var deadline:Task<Void,Never>?
    private var originalFailure:NSError?
    private var hasText = false
    var locale:Locale { best?.2 ?? recognizer.locale }
    private var recording:AVAudioPCMBuffer?
    private let update:(String)->Void
    private let completion:(NSError?)->Void

    init(recognizer:SFSpeechRecognizer,update:@escaping (String)->Void,completion:@escaping (NSError?)->Void) {
        self.recognizer = recognizer
        self.update = update
        self.completion = completion
    }

    func start(recording:AVAudioPCMBuffer? = nil) {
        guard attempt == 0 else { return }
        self.recording = recording
        if !alternatives.isEmpty { input.enableReplay() }
        _ = begin(recognizer)
    }

    private func begin(_ next:SFSpeechRecognizer) -> Bool {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.taskHint = .dictation
        request.shouldReportPartialResults = recording == nil
        if !contextualStrings.isEmpty { request.contextualStrings = contextualStrings }
        if !next.supportsOnDeviceRecognition {
            if attempt == 0 { completion(NSError(domain:"VeloxitySpeech",code:1,userInfo:[NSLocalizedDescriptionKey:L10n.string("voice.voice_draft.on_device_speech_recognition_is", table: .voice)])) }
            return false
        }
        request.requiresOnDeviceRecognition = true
        if recording == nil, !input.attach(request,replay:attempt > 0) { return false }
        attempt += 1
        let token = attempt
        task?.cancel()
        recognizer = next
        task = next.recognitionTask(with:request) { [weak self] result,error in
            let text = result?.bestTranscription.formattedString
            let words = result.map { VoiceLanguages.words($0.bestTranscription) } ?? []
            let final = result?.isFinal == true
            let confidence = result.map { VoiceLanguages.confidence($0.bestTranscription) } ?? 0
            let failure = error as NSError?
            Task { @MainActor in
                guard let self, self.attempt == token else { return }
                if let text, !text.isEmpty {
                    if !self.hasText { self.input.discardOpening() }
                    self.hasText = true
                    self.words = words
                    self.update(text)
                }
                guard self.attempt == token else { return }
                if final {
                    // In hands-free mode a stale partial must never be submitted
                    // if the final callback is empty or also carries an error.
                    let empty = text?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty != false
                    if !self.alternatives.isEmpty, failure == nil, !empty, let text {
                        self.best = (text,confidence,next.locale,words)
                        if confidence < 0.84, self.rescore() { return }
                    }
                    self.completion(failure ?? (empty ? NSError(domain:"kAFAssistantErrorDomain",code:1110) : nil))
                    return
                }
                guard let failure else { return }
                if !self.alternatives.isEmpty, failure.domain == "kAFAssistantErrorDomain", failure.code == 1110 {
                    self.originalFailure = failure
                    if self.rescore() { return }
                }
                if VoiceRecognitionPolicy.recover(failure,hasText:self.hasText,retried:token > 1),
                   let alternate = self.replacement(), self.begin(alternate) { return }
                self.completion(failure)
            }
        }
        if let recording {
            // A completed recording can be replayed in full on recovery,
            // unlike the bounded prefix kept for live microphone input.
            request.append(recording)
            request.endAudio()
        }
        return true
    }

    // Never run competing live speech tasks. If confidence is low, compare
    // final transcriptions of the same bounded audio, serially and offline.
    private func rescore() -> Bool {
        input.finish()
        replay = input.takeReplay()
        guard !replay.isEmpty else { return false }
        deadline = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(2400)) } catch { return }
            self?.resolve()
        }
        probe()
        return true
    }

    private func probe() {
        guard !alternatives.isEmpty, !VoiceLanguages.constrained, (best?.1 ?? 0) < 0.90 else { resolve(); return }
        let locale = alternatives.removeFirst()
        guard let next = SFSpeechRecognizer(locale:locale), next.supportsOnDeviceRecognition, next.isAvailable else { probe(); return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        attempt += 1
        let token = attempt
        recognizer = next
        task = next.recognitionTask(with:request) { [weak self] result,error in
            guard result?.isFinal == true || error != nil else { return }
            let score = result.map { VoiceLanguages.confidence($0.bestTranscription) } ?? 0
            let phrase = result?.bestTranscription.formattedString ?? ""
            let words = result.map { VoiceLanguages.words($0.bestTranscription) } ?? []
            Task { @MainActor in
                guard let self, self.attempt == token else { return }
                if error == nil, !phrase.isEmpty, score > (self.best?.1 ?? 0) + 0.045 {
                    self.best = (phrase,score,locale,words)
                }
                self.probe()
            }
        }
        for buffer in replay { request.append(buffer) }
        request.endAudio()
    }

    private func resolve() {
        deadline?.cancel()
        attempt += 1
        task?.cancel()
        replay.removeAll()
        if let best { words = best.3; update(best.0); completion(nil) }
        else { completion(originalFailure ?? NSError(domain:"kAFAssistantErrorDomain",code:1110)) }
    }

    private func replacement() -> SFSpeechRecognizer? {
        let preferredVoice = [AppLocalePreferences.shared.effectiveVoiceLanguage] + Locale.preferredLanguages
        let candidates = VoiceRecognitionPolicy.alternates(for:recognizer.locale,
            supported:SFSpeechRecognizer.supportedLocales(),preferred:preferredVoice)
        for locale in candidates {
            guard let candidate = SFSpeechRecognizer(locale:locale), candidate.isAvailable,
                  candidate.supportsOnDeviceRecognition,
                  candidate.locale.language.maximalIdentifier != recognizer.locale.language.maximalIdentifier else { continue }
            return candidate
        }
        return nil
    }

    func cancel() {
        attempt += 1
        recording = nil
        deadline?.cancel()
        replay.removeAll()
        input.finish()
        _ = input.takeReplay()
        input.discardOpening()
        task?.cancel()
        task = nil
    }
}

/// Decode the Watch's bounded recording locally. Never change the phone's
/// audio session or request access to its microphone for paired dictation.
enum WatchVoice {
    enum Failure:Error { case invalidAudio, permission, unavailable, timeout, silent }

    static func transcribe(_ audio:Data,locale:String) async throws -> String {
        let workload = ComputeResourceCoordinator.shared.begin(.asr)
        defer { withExtendedLifetime(workload) {} }
        try Task.checkCancellation()
        let deadline = ContinuousClock.now + .seconds(10)
        let buffer = try decode(audio)
        // A single reply budget includes the system prompt and any recovery.
        // Both streams below finish on task cancellation, even if the user
        // leaves the permission sheet open or Speech never returns a result.
        return try await withThrowingTaskGroup(of:String.self) { group in
            group.addTask {
                try await Task.sleep(until:deadline,clock:.continuous)
                throw Failure.timeout
            }
            group.addTask {
                try await recognize(buffer,locale:Locale(identifier:locale))
            }
            defer { group.cancelAll() }
            guard let text = try await group.next() else { throw Failure.unavailable }
            return text
        }
    }

    static func decode(_ audio:Data,in directory:URL = .temporaryDirectory) throws -> AVAudioPCMBuffer {
        guard !audio.isEmpty, audio.count <= 60_000 else { throw Failure.invalidAudio }
        let url = directory.appendingPathComponent(UUID().uuidString+".m4a")
        defer { try? FileManager.default.removeItem(at:url) }
        // Paired requests also arrive when the phone is locked. Remove the
        // protected file before waiting for either authorization or Speech.
        try audio.write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        let file = try AVAudioFile(forReading:url)
        let format = file.processingFormat
        guard file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC,
              format.channelCount == 1, (8000...48000).contains(format.sampleRate),
              file.length > 0, Double(file.length) <= 18 * format.sampleRate,
              let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(file.length))
        else { throw Failure.invalidAudio }
        try file.read(into:buffer)
        guard buffer.frameLength > 0 else { throw Failure.invalidAudio }
        return buffer
    }

    static func shouldRequest(_ status:SFSpeechRecognizerAuthorizationStatus,state:UIApplication.State) -> Bool {
        status == .notDetermined && state == .active
    }

    @MainActor private static func recognize(_ buffer:AVAudioPCMBuffer,locale:Locale) async throws -> String {
        try Task.checkCancellation()
        var status = SFSpeechRecognizer.authorizationStatus()
        if shouldRequest(status,state:UIApplication.shared.applicationState) {
            let (permissions,sink) = AsyncStream<SFSpeechRecognizerAuthorizationStatus>.makeStream()
            SFSpeechRecognizer.requestAuthorization { sink.yield($0); sink.finish() }
            var iterator = permissions.makeAsyncIterator()
            guard let answer = await iterator.next() else { throw CancellationError() }
            status = answer
        }
        try Task.checkCancellation()
        guard status == .authorized else { throw Failure.permission }
        let candidates = [locale] + VoiceRecognitionPolicy.alternates(for:locale,
            supported:SFSpeechRecognizer.supportedLocales(),preferred:Locale.preferredLanguages)
        guard let recognizer = candidates.lazy.compactMap({ SFSpeechRecognizer(locale:$0) }).first(where:{
            $0.isAvailable && $0.supportsOnDeviceRecognition && $0.locale.language.languageCode == locale.language.languageCode &&
                $0.locale.language.script == locale.language.script
        }) else { throw Failure.unavailable }
        let (results,sink) = AsyncThrowingStream<String,Error>.makeStream()
        var final = ""
        let session = VoiceRecognitionSession(recognizer:recognizer,update:{ final = $0 },completion:{ error in
            if let error { sink.finish(throwing:error); return }
            let text = final.trimmingCharacters(in:.whitespacesAndNewlines)
            if text.isEmpty { sink.finish(throwing:Failure.silent); return }
            sink.yield(text)
            sink.finish()
        })
        defer { session.cancel() }
        session.start(recording:buffer)
        var iterator = results.makeAsyncIterator()
        guard let text = try await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return text
    }
}

/// Route changes can block for hundreds of milliseconds. Serialize activation
/// and restoration away from UIKit. A cancelled start owns only its own lease.
final class VoiceCaptureRoute:@unchecked Sendable {
    static let shared = VoiceCaptureRoute()
    private let queue = DispatchQueue(label:"si.veloxity.voice.capture",qos:.userInitiated)
    private var owner:UUID?
    private var outputOnly = false
    private var previous:(AVAudioSession.Category,AVAudioSession.Mode,AVAudioSession.CategoryOptions,TimeInterval)?

    // Submit activation and release in main-actor order. All AVAudioSession
    // operations still run on the serial queue off the UI thread.
    @MainActor func activate(_ id:UUID, duplex:Bool, playback:Bool = false) async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (done:CheckedContinuation<Void,Error>) in
            queue.async { [self] in
                let audio = AVAudioSession.sharedInstance()
                guard owner == nil || owner == id else { done.resume(throwing:CocoaError(.featureUnsupported)); return }
                // A duplex route already supports playback. Upgrade playback-only
                // once the user explicitly starts a microphone turn.
                if owner == id && (!outputOnly || playback) { done.resume(); return }
                if owner == nil {
                    previous = (audio.category,audio.mode,audio.categoryOptions,audio.preferredIOBufferDuration)
                }
                owner = id
                outputOnly = playback
                do {
                    if playback {
                        try audio.setCategory(.playback,mode:.spokenAudio)
                    } else if duplex {
                        try audio.setCategory(.playAndRecord,mode:.voiceChat,options:[.defaultToSpeaker,.allowBluetoothHFP])
                        try? audio.setPreferredIOBufferDuration(0.01)
                    } else { try audio.setCategory(.record,mode:.measurement) }
                    try audio.setActive(true)
                    done.resume()
                } catch {
                    restore(id)
                    done.resume(throwing:error)
                }
            }
        }
    }

    @MainActor func release(_ id:UUID) {
        queue.async { [self] in restore(id) }
    }

    private func restore(_ id:UUID) {
        guard owner == id, let previous else { return }
        let audio = AVAudioSession.sharedInstance()
        try? audio.setActive(false,options:.notifyOthersOnDeactivation)
        try? audio.setCategory(previous.0,mode:previous.1,options:previous.2)
        try? audio.setPreferredIOBufferDuration(previous.3)
        self.previous = nil
        owner = nil
    }
}

@MainActor
final class VoiceDraft {
    private let engine = AVAudioEngine()
    private var recognition: VoiceRecognitionSession?
    private var whisper: WhisperStream?
    private var frames: VoiceTurnInput?
    private var partial = ""
    private var generation = UUID()
    private var tapInstalled = false
    private var route:UUID?
    private(set) var active = false
    var announcesListening = false
    var requiresEchoCancellation = false
    var sessionLease: UUID?
    var promptName: String?
    private(set) var words: [WhisperStream.Word] = []
    private var timing = SpeechTiming()
    func resetConversation() {
        timing = SpeechTiming()
        sessionLease = nil
        requiresEchoCancellation = false
        promptName = nil
        lastLocale = nil
        words = []
        language = nil
        echoCancelled = false
        managed = false
    }

    var conversation = false
    var duplex = false
    var managed = false
    var language:String?
    /// The language of plain dictation. The phone's own when nothing else asked for it.
    var dictation:Locale?
    private(set) var lastLocale:Locale?
    private(set) var echoCancelled = false
    var onText: ((String) -> Void)?
    var onFinal: ((AudioIntelligenceContext) -> Void)?
    func context(for transcript: String) -> AudioIntelligenceContext {
        frames?.analysis.snapshot(transcript: transcript, timing: timing) ?? .unknown
    }
    var onState: ((Bool) -> Void)?
    var onError: ((String) -> Void)?
    /// Loudness from 0 to 1 for a waveform. Only dictation reports it, and no
    /// samples leave the audio callback.
    var onLevel: ((CGFloat) -> Void)?
    nonisolated static func level(_ buffer:AVAudioPCMBuffer) -> CGFloat {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var power:Float = 0
        let count = Int(buffer.frameLength)
        for index in 0..<count { power += samples[index] * samples[index] }
        let decibels = 10 * log10(max(1e-9,power / Float(count)))
        return CGFloat(min(1,max(0,(decibels + 48) / 34)))
    }

    func start() async {
        stop()
        let id = generation
        words = []
        timing = SpeechTiming()
        let lease = sessionLease
        let inputLocale = language ?? AppLocalePreferences.shared.effectiveVoiceLanguage
        let useWhisper = conversation && WhisperStream.isAvailable(for: inputLocale)
        let locales = conversation ? VoiceLanguages.ordered(language,previous:lastLocale) : [dictation ?? .current]
        var recognizer: SFSpeechRecognizer?
        if !useWhisper {
            let permission = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            guard id == generation else { return }
            guard permission == .authorized else { onError?(L10n.string("voice.voice_draft.allow_speech_recognition_in_settings", table: .voice)); return }
            recognizer = locales.lazy.compactMap({ SFSpeechRecognizer(locale:$0) }).first(where:{
                $0.isAvailable && $0.supportsOnDeviceRecognition
            })
            guard recognizer != nil else {
                onError?(conversation
                    ? L10n.string("voice.voice_draft.choose_an_installed_language_or", table: .voice)
                    : L10n.string("voice.voice_draft.on_device_speech_recognition_is", table: .voice))
                return
            }
        }
        let microphone = await AVAudioApplication.requestRecordPermission()
        guard id == generation else { return }
        guard microphone else { onError?(L10n.string("voice.voice_draft.allow_microphone_access_in_settings", table: .voice)); return }
        do {
            if announcesListening, TouchFeedback.shared.canPlay {
                let length = TactilePattern.duration(.voiceListen, tuning: TouchFeedback.shared.tuning(for: .voiceListen))
                TouchFeedback.shared.play(.voiceListen)
                // Finish the onset before audio capture. Never enable haptics during recording.
                try? await Task.sleep(for:.seconds(length))
                guard id == generation, !Task.isCancelled else { return }
            }
            await TouchFeedback.shared.beginCapture(self)
            guard id == generation else { return }
            if Task.isCancelled { stop(); return }
            if !managed {
                route = lease == nil ? id : nil
                try await VoiceCaptureRoute.shared.activate(lease ?? id, duplex: duplex)
            }
            guard id == generation else {
                // stop() or the owning session already enqueued release.
                // A continuous session keeps its route between turns.
                return
            }
            if Task.isCancelled { stop(); return }
            let input = engine.inputNode
            if input.isVoiceProcessingEnabled != duplex {
                do { try input.setVoiceProcessingEnabled(duplex) }
                catch { if requiresEchoCancellation || !duplex { throw error } }
            }
            if input.isVoiceProcessingEnabled {
                input.isVoiceProcessingBypassed = false
                input.isVoiceProcessingAGCEnabled = true
            }
            echoCancelled = input.isVoiceProcessingEnabled && !input.isVoiceProcessingBypassed
            guard !requiresEchoCancellation || echoCancelled else { throw CocoaError(.featureUnsupported) }
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw CocoaError(.featureUnsupported) }
            if let recognizer {
                let session = VoiceRecognitionSession(recognizer:recognizer,update:{ [weak self] text in
                    guard let self, self.generation == id else { return }
                    self.words = self.recognition?.words ?? []
                    self.timing = SpeechTiming(language: self.recognition?.locale.identifier, words: self.words)
                    self.partial = text
                    self.onText?(text)
                },completion:{ [weak self] failure in
                    guard let self, self.generation == id else { return }
                    self.complete(locale:self.recognition?.locale, error:failure.map(VoiceRecognitionPolicy.explanation))
                })
                if conversation {
                    session.contextualStrings = VoiceVocabulary.prompt(name: promptName)
                        .components(separatedBy: ", ").filter { !$0.isEmpty }
                }
                if conversation, language == nil, !VoiceLanguages.constrained {
                    session.alternatives = locales.filter { $0.language.languageCode != recognizer.locale.language.languageCode }
                }
                recognition = session
                session.start()
            } else {
                whisper = WhisperStream(languageHint: inputLocale,
                                        prompt: VoiceVocabulary.prompt(name: promptName)) { [weak self] event in
                    guard let self, self.generation == id else { return }
                    self.words = event.words
                    self.timing = SpeechTiming(language: event.language, words: event.words)
                    let text = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if event.failure == nil, !text.isEmpty {
                        self.partial = text
                        self.onText?(text)
                    }
                    guard self.generation == id, event.isFinal else { return }
                    let locale = event.language.map { Locale(identifier: $0) }
                    if event.failure != nil {
                        self.complete(locale:nil, error:L10n.string("voice.voice_draft.on_device_speech_recognition_is", table: .voice))
                    } else if text.isEmpty {
                        self.complete(locale:nil, error:L10n.string("voice.voice_draft.no_speech_detected_try_speaking", table: .voice))
                    } else {
                        self.complete(locale:locale, error:nil)
                    }
                }
            }
            guard generation == id else { return }
            if !conversation, let sink = recognition?.input {
                input.installTap(onBus:0,bufferSize:1024,format:format) { [weak self] buffer,_ in
                    sink.append(buffer)
                    let level = Self.level(buffer)
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        self.onLevel?(level)
                    }
                }
            } else {
                let failed: @Sendable () -> Void = { [weak self, whisper] in
                    if let whisper { whisper.fail(.invalidAudio); return }
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        self.complete(locale:nil, error:L10n.string("voice.voice_draft.speech_recognition_stopped_check_your", table: .voice))
                    }
                }
                guard let frames = VoiceTurnInput(format:format, apple:recognition?.input, whisper:whisper, onFailure:failed) else {
                    throw CocoaError(.featureUnsupported)
                }
                self.frames = frames
                input.installTap(onBus:0,bufferSize:512,format:format) { [weak frames] buffer,_ in
                    frames?.append(buffer)
                }
            }
            tapInstalled = true
            engine.prepare()
            try engine.start()
            active = true
            onState?(true)
        } catch {
            guard generation == id else { return }
            stop()
            onError?(error.localizedDescription)
        }
    }

    private func complete(locale: Locale?, error: String?) {
        let audio = context(for: partial)
        if error == nil, let locale { lastLocale = locale }
        stop()
        if let error { onError?(error) }
        else { onFinal?(audio) }
    }

    /// Let Speech finalize the utterance. A user-initiated stop still cancels
    /// immediately and never goes through the automatic-send callback.
    func finishUtterance() {
        guard active, tapInstalled else { return }
        engine.inputNode.removeTap(onBus:0)
        tapInstalled = false
        engine.stop()
        if let frames { frames.finish() }
        else { recognition?.input.finish() }
    }

    func stop() {
        generation = UUID()
        if engine.isRunning { engine.stop() }
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        frames = nil
        partial = ""
        whisper?.cancel()
        whisper = nil
        recognition?.cancel()
        recognition = nil
        if let route {
            VoiceCaptureRoute.shared.release(route)
            self.route = nil
        }
        TouchFeedback.shared.endCapture(self)
        if active { active = false; onState?(false) }
    }
}

final class VoiceOrb: UIView {
    private let color = CAGradientLayer()
    private let light = CAGradientLayer()
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        layer.masksToBounds = true
        layer.addSublayer(color)
        layer.addSublayer(light)
        color.startPoint = CGPoint(x: 0.20, y: 0)
        color.endPoint = CGPoint(x: 0.82, y: 1)
        color.locations = [0, 0.47, 0.78, 1]
        light.type = .radial
        light.startPoint = CGPoint(x: 0.76, y: 0.7)
        light.endPoint = CGPoint(x: 1.45, y: 1.22)
        update()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: VoiceOrb, _: UITraitCollection) in v.update() }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func update() {
        color.colors = [TideTheme.listening.1.color.cgColor, TideTheme.listening.0.color.cgColor,
                        TideTheme.orbHighlight.color.cgColor, TideTheme.listening.0.color.cgColor]
        light.colors = [TideTheme.orbHighlight.color.withAlphaComponent(0.55).cgColor,TideTheme.orbHighlight.color.withAlphaComponent(0).cgColor]
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.cornerRadius = bounds.width / 2
        color.frame = bounds
        light.frame = bounds.insetBy(dx: -bounds.width * 0.12, dy: -bounds.height * 0.12)
        CATransaction.commit()
    }
    func breathe(_ on: Bool) {
        light.removeAnimation(forKey: "listening")
        guard on && !UIAccessibility.isReduceMotionEnabled else { return }
        let wave = CABasicAnimation(keyPath: "transform.translation.y")
        wave.fromValue = -7
        wave.toValue = 7
        wave.duration = 2
        wave.autoreverses = true
        wave.repeatCount = .infinity
        wave.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        light.add(wave, forKey: "listening")
    }
}

enum VoiceLanguages {
    static let codes = ["zh-TW","en-US","ja-JP","ko-KR","fr-FR","de-DE"]
    static let names = ["繁體中文","English","日本語","한국어","Français","Deutsch"]
    static var constrained:Bool {
        MemoryGovernor.shared.isVoiceConstrained
    }

    static func ordered(_ fixed:String?,previous:Locale?) -> [Locale] {
        if let fixed, codes.contains(fixed) { return [Locale(identifier:fixed)] }
        let preferredVoice = [AppLocalePreferences.shared.effectiveVoiceLanguage] + Locale.preferredLanguages
        let preferences = ([previous?.identifier].compactMap { $0 } + preferredVoice).map { String($0.prefix(2)) }
        return codes.sorted {
            (preferences.firstIndex(of:String($0.prefix(2))) ?? Int.max) <
            (preferences.firstIndex(of:String($1.prefix(2))) ?? Int.max)
        }.map { Locale(identifier:$0) }
    }

    static func words(_ transcript: SFTranscription) -> [WhisperStream.Word] {
        transcript.segments.map {
            .init(text: $0.substring, start: $0.timestamp, end: $0.timestamp + $0.duration, confidence: $0.confidence)
        }
    }

    static func confidence(_ transcript:SFTranscription) -> Float {
        let parts = transcript.segments
        guard !parts.isEmpty else { return 0 }
        return parts.reduce(0) { $0 + $1.confidence } / Float(parts.count)
    }

    /// Keep kanji and kana together. Punctuation and whitespace belong to the
    /// preceding run so a script change does not swallow a natural pause.
    static func scriptRuns(_ phrase:String) -> [String] {
        enum Script { case japaneseOrChinese, korean, latin }
        var script:Script?
        var parts:[String] = []
        var run = ""
        for char in phrase {
            let next:Script?
            switch char.unicodeScalars.first?.value ?? 0 {
            case 0x3040...0x30FF,0x3400...0x9FFF,0xF900...0xFAFF: next = .japaneseOrChinese
            case 0x1100...0x11FF,0xAC00...0xD7AF: next = .korean
            case 65...90,97...122,0xC0...0x24F: next = .latin
            default: next = nil
            }
            if let next {
                if let script, script != next { parts.append(run); run = "" }
                script = next
            }
            run.append(char)
        }
        if !run.isEmpty { parts.append(run) }
        return parts
    }

    static func language(_ text:String, fallback:String) -> String {
        // Short names and abbreviations don't provide enough context for language detection.
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        if !letters.isEmpty, letters.allSatisfy({ (0x3400...0x9FFF).contains($0.value) }) {
            let base = fallback.prefix(2).lowercased()
            if base == "ja" || base == "ko" { return fallback }
            return MandarinLanguageProfile.hanLocale(fallback)
        }
        if !letters.isEmpty, letters.count <= 4, letters.allSatisfy({ $0.isASCII }) { return "en-US" }
        let detector = NLLanguageRecognizer()
        detector.languageConstraints = [.traditionalChinese,.simplifiedChinese,.english,.japanese,.korean,.french,.german]
        detector.processString(text)
        guard let code = detector.dominantLanguage?.rawValue.prefix(2) else { return fallback }
        if code == "zh" { return MandarinLanguageProfile.hanLocale(fallback) }
        return codes.first { $0.hasPrefix(code) } ?? fallback
    }
}
