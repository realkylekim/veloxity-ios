import UIKit
import Combine

@MainActor
final class TuningSession: ObservableObject {
    @Published private(set) var experiment: TuningExperiment?
    @Published private(set) var message: String?
    @Published private(set) var running = false
    @Published private(set) var history: [UUID]
    private var worker: Task<Void,Never>?
    private let model: LocalModel
    private let file: URL
    private static var owner: UUID?

    init(model: LocalModel) {
        self.model = model
        file = model.url
        history = TuningRegistry.history(model)
    }

    #if DEBUG
    // XCTest may compare verified reference files without adding them to the user's library.
    init(reference: LocalModel, file: URL) {
        model = reference
        self.file = file
        history = []
    }
    #endif

    func start(tuning:RuntimeTuning, task:TuningTask, search:TuningSearch,
               seconds:Int, tokens:Int, trace:Bool, goal:TuningGoal = .quality, corpus:TuningCorpus? = nil) {
        guard !running, Self.owner == nil else { message = label("resourcePause"); return }
        let minOutput = max(tuning.sampling?.minimumTokens ?? 0, search.fixedPoint?.sampling?.minimumTokens ?? 0)
        guard corpus == nil || corpus?.cases.first?.task == task, minOutput < min(tuning.bounded.maxOutput,task.tokenLimit),
              (1...100).contains(search.budget), search.space.isValid, seconds > 0, tokens > 0,
              (try? (tuning.sampling ?? SamplingPolicy()).validate(tuning)) != nil
        else { message = label("failed"); return }
        let e = TuningExperiment(model:model,task:task,baseline:tuning.bounded,search:search,seconds:seconds,
                                 tokens:tokens,trace:trace,goal:goal,parent:experiment?.id,corpus:corpus)
        experiment = e
        history.insert(e.id,at:0)
        resume()
    }

    func pause() { worker?.cancel() }

    func load(_ id:UUID) {
        guard !running else { return }
        do {
            experiment = try TuningRegistry.load(id,model:model)
            message = experiment?.compatible == true ? experiment?.stopReason.map(label) : label("incompatible")
        } catch { message = label("failed") }
    }

    func export() throws -> [URL] {
        guard let experiment, !running else { throw CocoaError(.fileReadUnknown) }
        return try TuningRegistry.export(experiment)
    }

    func vote(_ vote:TuningVote) {
        guard !running, var e = experiment, e.records.contains(where: { $0.id == vote.id }),
              !e.votes.contains(where:{ $0.reviewer == vote.reviewer && $0.id == vote.id }) else { return }
        e.votes.append(vote)
        do { try TuningRegistry.save(e); experiment = e }
        catch { message = label("failed") }
    }

    func resume(seconds:Int = 0,tokens:Int = 0) {
        guard !running, var e = experiment, e.status != .completed else { return }
        guard Self.owner == nil else { message = label("resourcePause"); return }
        guard e.compatible, e.model == model else { message = label("incompatible"); return }
        e.seconds += max(0,min(seconds,86400))
        e.tokens += max(0,min(tokens,1_000_000))
        message = nil
        running = true
        Self.owner = e.id
        worker = Task { await execute(e) }
    }

    private func label(_ key:String) -> String {
        L10n.string("intelligence.lab."+key,table:.intelligence)
    }

    private var resourceStop: TuningExperiment.Interruption.Cause? {
        guard UIApplication.shared.applicationState == .active else { return .inactive }
        let snapshot = MemoryGovernor.shared.snapshot()
        if snapshot.lowPowerMode { return .lowPower }
        if snapshot.thermalState.rawValue > ProcessInfo.ThermalState.fair.rawValue { return .thermal }
        if snapshot.tier >= .warning || MemoryGovernor.shared.shouldAbortActiveGeneration(snapshot:snapshot) {
            return .memory
        }
        let battery = UIDevice.current
        if battery.batteryState == .unplugged && (0..<0.25).contains(battery.batteryLevel) { return .battery }
        return nil
    }

    private func execute(_ initial:TuningExperiment) async {
        var e = initial
        let battery = UIDevice.current
        let previous = battery.isBatteryMonitoringEnabled
        battery.isBatteryMonitoringEnabled = true
        defer {
            battery.isBatteryMonitoringEnabled = previous
            running = false
            Self.owner = nil
            worker = nil
        }
        let start = ProcessInfo.processInfo.systemUptime
        func elapsed() -> Double { initial.duration + ProcessInfo.processInfo.systemUptime - start }
        var active: TuningExperiment.Request?
        var warmed = false
        var attemptedInference = false
        var cause: TuningExperiment.Interruption.Cause?
        e.status = .running
        e.stopReason = nil
        do {
            try TuningRegistry.save(e)
            experiment = e
            guard !model.adapter, model.issue == nil else { throw CocoaError(.fileReadCorruptFile) }
            if let reason = resourceStop { cause = reason; throw CancellationError() }
            let digestCheck = Task.detached(priority:.utility) { [model,file] in try model.verify(file) }
            try await withTaskCancellationHandler { try await digestCheck.value } onCancel: { digestCheck.cancel() }
            while let request = e.next() {
                active = request
                try Task.checkCancellation()
                if let reason = resourceStop { cause = reason; throw CancellationError() }
                let example = request.example
                var proposed = e.candidates[request.candidate]
                proposed.seed = request.seed
                if !warmed { proposed.sampling = nil }
                let config = proposed
                let limit = warmed ? min(config.maxOutput,example.limit) : 4
                guard elapsed() < Double(e.seconds), e.consumed + limit <= e.tokens else {
                    cause = .budget; throw CancellationError()
                }
                let diagnostic = warmed && e.trace
                let thinking: Bool? = ["qwen3","qwen35"].contains(model.architecture) ? false : nil
                // Persist the proposed arm before expensive work. Restarting at this point
                // retries this exact case with no partially observed result.
                if experiment?.candidates.count != e.candidates.count || experiment?.finalist != e.finalist {
                    try TuningRegistry.save(e)
                }
                let remaining = Double(e.seconds) - elapsed()
                attemptedInference = true
                let inference = Task {
                    try await LocalEngine.shared.generate(url:file,instruction:example.instruction,
                        history:example.history,prompt:example.prompt,limit:limit,thinking:thinking,
                        tuning:config,lab:true,trace:diagnostic) { _ in }
                }
                let monitor = Task {
                    let deadline = ProcessInfo.processInfo.systemUptime + remaining
                    while !Task.isCancelled {
                        try await Task.sleep(for:.milliseconds(250))
                        if let reason = resourceStop {
                            cause = reason
                            inference.cancel()
                            return
                        }
                        if ProcessInfo.processInfo.systemUptime >= deadline {
                            cause = .budget
                            inference.cancel()
                            return
                        }
                    }
                }
                defer { monitor.cancel() }
                let (answer,run) = try await withTaskCancellationHandler {
                    try await inference.value
                } onCancel: { inference.cancel() }
                try Task.checkCancellation()
                if !warmed {
                    e.warmups.append(run)
                    warmed = true
                } else {
                    let score = example.evaluate(answer,truncated:run.truncated == true)
                    e.records.append(TuningRecord(id:UUID(),candidate:request.candidate,example:example,
                        seed:request.seed,tuning:config,output:answer,run:run,score:score))
                }
                e.duration = elapsed()
                let snapshot = e
                try await Task.detached(priority:.utility) { try TuningRegistry.save(snapshot) }.value
                experiment = snapshot
            }
        } catch is CancellationError {
            e.status = .paused
            let why = cause ?? (Task.isCancelled ? .cancelled : .interrupted)
            cause = why
            switch why {
            case .cancelled: e.stopReason = nil
            case .interrupted: e.stopReason = "interrupted"
            case .budget: e.stopReason = "budget"
            default: e.stopReason = "resourcePause"
            }
        } catch {
            cause = .failure
            let key = active.map { "\($0.candidate)/\($0.example.id)/\($0.seed)" } ?? "preflight"
            e.failures.append(key + " · " + error.localizedDescription)
            e.status = .failed
            e.stopReason = "failed"
        }
        if attemptedInference { await LocalEngine.shared.releaseWeights() }
        e.duration = elapsed()
        if let cause { e.interrupted(cause) }
        message = e.stopReason.map { label($0) }
        do { try TuningRegistry.save(e) }
        catch { message = label("failed"); e.status = .failed }
        experiment = e
    }
}
