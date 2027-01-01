import Foundation

/// Where a writing task can run right now, decided before anything is shown.
enum WritingRoute:Equatable {
    /// Apple's model on this device. It runs outside the keyboard, so it costs no memory here.
    case here
    /// The app has to be in front: a downloaded model, a provider or the microphone.
    case app
    case none(String)

    static func pick(_ settings:KeyboardSettings,access:Bool,apple:Bool = AppleModel.available,engines:[String] = KeyboardShare.engines) -> WritingRoute {
        let local = engines.contains("local"), provider = engines.contains("provider") && settings.cloudAllowed
        func hand(_ ready:Bool,_ missing:String) -> WritingRoute { !ready ? .none(missing) : access ? .app : .none("Allow Full Access to pass text to Veloxity.") }
        switch settings.model {
        case .apple: return apple ? .here : .none("Apple Intelligence isn’t available on this device right now.")
        case .local: return hand(local,"Install a model in Veloxity first.")
        case .provider: return hand(provider,"Connect a provider and allow cloud writing in Veloxity first.")
        case .automatic: return apple ? .here : hand(local || provider,"Turn on Apple Intelligence, or install a model in Veloxity.")
        }
    }
}

/// Runs one request at a time and can always be stopped. Typing never waits for it.
@MainActor final class WritingDesk {
    enum Phase:Equatable { case idle, running(String), asking(AgentPreview), done(KeyboardAnswer), failed(String), away }
    private(set) var phase = Phase.idle { didSet { if phase != oldValue { onPhase?() } } }
    private(set) var task:WritingTask?
    /// What is being looked at right now.
    private(set) var doing:String? { didSet { if doing != oldValue { onPhase?() } } }
    var onPhase:(()->Void)?
    var incognito = false, shared = false
    private var work:Task<Void,Never>?
    private var reply:CheckedContinuation<Bool,Never>?
    private let engine:KeyboardAgent.Engine

    init(engine:@escaping KeyboardAgent.Engine = { task,update in
        await AgentRuntime.session?.reads(.device)
        return try await AppleModel.generate(instruction:task.instruction,history:[],prompt:task.prompt,images:[],mode:task.mode,update:update)
    }) { self.engine = engine }

    func start(_ next:WritingTask) {
        stop()
        task = next
        phase = .running("")
        let warden = KeyboardWarden(incognito:incognito,ask:{ [weak self] in await self?.ask($0) ?? false },show:{ [weak self] text in await self?.tell(text) })
        work = Task { [weak self,engine,shared] in
            do {
                let answer = try await KeyboardAgent.run(next,warden:warden,shared:shared,engine:engine,drafts:{ early in
                    await MainActor.run { guard let self, self.task == next, case .running = self.phase else { return }; self.phase = .done(early) }
                },update:{ text in
                    await MainActor.run {
                        guard let self, self.task == next, case .running = self.phase else { return }
                        self.phase = .running(next.clean(text).first ?? "")
                    }
                })
                guard let self, !Task.isCancelled, self.task == next else { return }
                doing = nil
                phase = answer.drafts.isEmpty ? .failed(KeyWords.say("Nothing came back. Try again.")) : .done(answer)
            } catch is CancellationError {
            } catch {
                guard let self, self.task == next else { return }
                doing = nil
                phase = .failed(error.localizedDescription)
            }
        }
    }
    private func tell(_ text:String?) { doing = text }
    private func ask(_ preview:AgentPreview) async -> Bool {
        guard task != nil, reply == nil else { return false }
        let before = phase
        phase = .asking(preview)
        let yes = await withCheckedContinuation { reply = $0 }
        if case .asking = phase { phase = before }
        return yes
    }
    func answer(_ yes:Bool) { reply?.resume(returning:yes); reply = nil }
    private func stop() { work?.cancel(); work = nil; answer(false); doing = nil }

    /// The answer the app left while it was in front.
    func arrive(_ next:WritingTask,_ found:KeyboardAnswer) { stop(); task = next; phase = .done(found) }
    func leave(_ next:WritingTask) { stop(); task = next; phase = .away }
    func fail(_ next:WritingTask,_ message:String) { stop(); task = next; phase = .failed(message) }
    func cancel() { stop(); task = nil; phase = .idle }
}

/// The quiet helper beside the candidates: the next phrase, or a corrected
/// sentence, once the typing has paused. It runs only on the device.
@MainActor final class WritingHint {
    enum Hint:Equatable { case next(String), fix(original:String,better:String) }
    private var work:Task<Void,Never>?
    private var seen:[String:Hint?] = [:]
    var onHint:((Hint?)->Void)?

    static func sentence(_ text:String) -> String? {
        let trimmed = text.trimmingCharacters(in:.whitespaces)
        guard let last = trimmed.last, ".!?。！？".contains(last) else { return nil }
        let body = trimmed.dropLast()
        let start = body.lastIndex(where:{ ".!?。！？\n".contains($0) }).map { body.index(after:$0) } ?? body.startIndex
        let sentence = String(trimmed[start...]).trimmingCharacters(in:.whitespaces)
        return sentence.count >= 8 ? sentence : nil
    }
    static var calm:Bool {
        let info = ProcessInfo.processInfo
        return !info.isLowPowerModeEnabled && info.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
    }
    func watch(_ text:String,_ settings:KeyboardSettings,language:String) {
        work?.cancel()
        onHint?(nil)
        guard Self.calm, AppleModel.available, text.count >= 8 else { return }
        let sentence = Self.sentence(text)
        var task:WritingTask
        if let sentence {
            guard settings.features.contains(.proofread) else { return }
            task = WritingTask(kind:.proofread,text:sentence)
        } else {
            guard settings.features.contains(.prediction) else { return }
            task = WritingTask(kind:.predict,text:String(text.suffix(400)))
        }
        task.language = language
        let key = task.kind.rawValue + task.text
        if let known = seen[key] { onHint?(known); return }
        work = Task { [weak self,task] in
            // A pause in typing, not the gap between two letters.
            try? await Task.sleep(for:.milliseconds(850))
            guard !Task.isCancelled, let answer = try? await AppleModel.generate(instruction:task.instruction,history:[],prompt:task.prompt,images:[],mode:task.mode,update:{ _ in }) else { return }
            guard let self, !Task.isCancelled else { return }
            let first = task.clean(answer).first
            var hint:Hint?
            if let first, first.count < 4 * max(20,task.text.count) {
                if let sentence { hint = first == sentence ? nil : .fix(original:sentence,better:first) } else { hint = .next(first) }
            }
            if seen.count > 30 { seen.removeAll() }
            seen[key] = hint
            onHint?(hint)
        }
    }
    func stop() { work?.cancel(); onHint?(nil) }
    func forget() { stop(); seen = [:] }
}
