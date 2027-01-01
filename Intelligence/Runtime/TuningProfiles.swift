import Foundation
import NaturalLanguage

/// Local, versioned sampling overlays. Never write experiment settings into the user's
/// runtime controls. A new profile is resolved once, after the actual prefill is known.
enum TuningProfiles {
    enum Failure: Error { case invalid, unavailable, ineligible }

    private static let lock = NSLock()
    private static let version = 1

    struct Ledger: Codable {
        private struct Entry: Codable {
            let id: UUID
            let task: TuningTask
        }
        private var entries = [Entry]()
        var canRollback: Bool { !entries.isEmpty }
        func current(_ task: TuningTask) -> UUID? { entries.last { $0.task == task }?.id }
        mutating func activate(_ id: UUID, task: TuningTask) {
            if current(task) != id { entries.append(Entry(id:id,task:task)) }
        }
        mutating func rollback() throws {
            guard entries.popLast() != nil else { throw Failure.unavailable }
        }
    }

    private struct Version: Codable {
        let id: UUID
        let created: Date
        let model: LocalModel
        let device, runtime: String
        let settings: RuntimeTuning
        let proof: Proof?

        func matches(_ model: LocalModel, device: String) -> Bool {
            self.model == model && self.device == device && runtime == TuningExperiment.runtimeVersion
        }
    }

    private struct Compute: Codable, Equatable {
        let context, batch, threads, gpuLayers: Int
        let quantizeKeys: Bool
        init(_ t: RuntimeTuning) {
            context = t.context
            batch = t.batch
            threads = t.threads
            gpuLayers = t.gpuLayers
            quantizeKeys = t.quantizeKeys
        }
    }

    /// The complete GGUF digest also binds its embedded tokenizer and template.
    private struct Proof: Codable {
        let experiment: UUID
        let candidate: Int
        let task: TuningTask
        let languages: Set<String>
        let dataset, evaluator, engine, tokenizer: String
        let parameters: UInt64
        let fileDate: Date
        let controls: RuntimeTuning
        let compute: Compute
        let maxPrompt, outputLimit: Int
        let heldOut: TuningComparison
        let medianSeconds, medianFirstToken: Double
    }

    private struct Archive: Codable {
        let schema: Int
        var versions = [Version]()
        var ledger = Ledger()
    }

    static func key(_ model: LocalModel) -> String { "sampling.profiles." + model.digest }

    private static func read(_ model: LocalModel) throws -> Archive {
        guard let bytes = UserDefaults.standard.data(forKey:key(model)) else { return Archive(schema:version) }
        let store = try JSONDecoder().decode(Archive.self,from:bytes)
        guard store.schema == version else { throw Failure.unavailable }
        return store
    }

    private static func write(_ model: LocalModel, _ edit:(inout Archive) throws -> Void) throws {
        try lock.withLock {
            var archive = try read(model)
            try edit(&archive)
            UserDefaults.standard.set(try JSONEncoder().encode(archive), forKey:key(model))
        }
        NotificationCenter.default.post(name:RuntimeTuning.changed,object:model.digest)
    }

    static func saveDraft(_ tuning: RuntimeTuning, model: LocalModel) throws {
        guard tuning.bounded == tuning else { throw Failure.invalid }
        try (tuning.sampling ?? SamplingPolicy()).validate(tuning)
        let device = DeviceProfile().hardware
        try write(model) { store in
            if store.versions.last(where: { $0.proof == nil && $0.matches(model,device:device) })?.settings == tuning { return }
            store.versions.append(Version(id:UUID(),created:Date(),model:model,device:device,
                                          runtime:TuningExperiment.runtimeVersion,settings:tuning,proof:nil))
        }
    }

    static func drafts(_ model: LocalModel) -> [RuntimeTuning] {
        guard let store = try? read(model) else { return [] }
        let device = DeviceProfile().hardware
        return store.versions.reversed().compactMap {
            $0.proof == nil && $0.matches(model, device:device) ? $0.settings : nil
        }
    }

    static func canRollback(_ model: LocalModel) -> Bool {
        (try? read(model).ledger.canRollback) == true
    }

    static func rollback(_ model: LocalModel) throws {
        try write(model) { try $0.ledger.rollback() }
    }

    static func activeCandidate(_ model: LocalModel, experiment: UUID) -> Int? {
        guard let store = try? read(model), let date = verifiedDate(model) else { return nil }
        let controls = RuntimeTuning.load(model)
        let device = DeviceProfile().hardware
        for item in store.versions.reversed() where item.proof?.experiment == experiment {
            if let proof = item.proof, store.ledger.current(proof.task) == item.id,
               item.matches(model,device:device), proof.controls == controls, proof.fileDate == date,
               proof.dataset == TuningDataset.version, proof.evaluator == TuningDataset.evaluationVersion {
                return proof.candidate
            }
        }
        return nil
    }

    private static func verifiedDate(_ model:LocalModel) -> Date? {
        guard model.verified, !model.adapter, model.issue == nil,
              LocalModel.installed.contains(model),
              let values = try? model.url.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]),
              values.fileSize == Int(exactly:model.size) else { return nil }
        return values.contentModificationDate
    }

    // Restrict ordinary chat routing to self-contained arithmetic. A keyword within
    // a document, a role-play or a general chat is insufficient evidence of intent.
    static func route(_ mode:String, _ prompt:String) -> (task:TuningTask, language:String)? {
        if mode == "chat" {
            guard prompt.utf8.count <= 160 else { return nil }
            let expression = #"\s*[0-9]{1,8}\s*[-+*×]\s*[0-9]{1,8}\s*[?？]?\s*\z"#
            if prompt.range(of:"(?i)^(?:what is|calculate)"+expression, options:.regularExpression) != nil {
                return (.math,"en")
            }
            if prompt.range(of:"^請計算"+expression, options:.regularExpression) != nil {
                return (.math,"zh-Hant")
            }
            return nil
        }
        let task: TuningTask
        switch mode {
        case "voice": task = .spoken
        case "dot": task = .companion
        default:
            guard let explicit = TuningTask(rawValue:mode) else { return nil }
            task = explicit
        }
        let detector = NLLanguageRecognizer()
        detector.processString(String(prompt.prefix(1024)))
        guard let language = detector.dominantLanguage,
              (detector.languageHypotheses(withMaximum:2)[language] ?? 0) >= 0.90 else { return nil }
        return (task,language.rawValue)
    }

    static func resolve(model:LocalModel, mode:String, prompt:String, settings:RuntimeTuning,
                        effective:RuntimeTuning, promptTokens:Int, limit:Int) -> RuntimeTuning {
        guard UserDefaults.standard.data(forKey:key(model)) != nil,
              let store = try? read(model), store.ledger.canRollback,
              let match = route(mode,prompt), let id = store.ledger.current(match.task),
              let item = store.versions.first(where:{ $0.id == id }), let proof = item.proof,
              item.matches(model,device:DeviceProfile().hardware),
              proof.task == match.task, proof.languages.contains(match.language),
              proof.controls == settings, proof.compute == Compute(effective),
              proof.dataset == TuningDataset.version, proof.evaluator == TuningDataset.evaluationVersion,
              proof.fileDate == verifiedDate(model), proof.heldOut.significant,
              promptTokens > 0, promptTokens <= proof.maxPrompt, proof.outputLimit <= limit,
              ProcessInfo.processInfo.thermalState == .nominal, !ProcessInfo.processInfo.isLowPowerModeEnabled
        else { return effective }
        var result = applying(item.settings,to:effective)
        result.maxOutput = proof.outputLimit
        guard (try? (result.sampling ?? SamplingPolicy()).validate(result)) != nil else { return effective }
        return result
    }

    // Only copy sampler values. Preserve the live governor plan and production seed.
    private static func applying(_ settings:RuntimeTuning, to target:RuntimeTuning) -> RuntimeTuning {
        var result = target
        result.temperature = settings.temperature
        result.topP = settings.topP
        result.topK = settings.topK
        result.minP = settings.minP
        result.repetition = settings.repetition
        result.sampling = settings.sampling
        return result
    }

    static func canPromote(_ experiment:TuningExperiment,model:LocalModel,candidate:Int) -> Bool {
        guard experiment.status == .completed, experiment.finalist == candidate, !experiment.trace else { return false }
        return activeCandidate(model,experiment:experiment.id) == nil && release(experiment,model:model,candidate:candidate) != nil
    }

    static func promote(_ experiment:TuningExperiment,model:LocalModel,candidate:Int) throws {
        // Re-open the persisted experiment. Transient UI state cannot grant a release.
        let stored = try TuningRegistry.load(experiment.id,model:model)
        guard stored.id == experiment.id, let item = release(stored,model:model,candidate:candidate),
              let proof = item.proof else { throw Failure.ineligible }
        try write(model) { store in
            guard proof.controls == RuntimeTuning.load(model) else { throw Failure.ineligible }
            if let id = store.ledger.current(proof.task),
               let prior = store.versions.first(where:{ $0.id == id }),
               prior.proof?.experiment == proof.experiment, prior.proof?.controls == proof.controls {
                throw Failure.invalid
            }
            store.versions.append(item)
            store.ledger.activate(item.id,task:proof.task)
        }
    }

    private static func release(_ experiment:TuningExperiment, model:LocalModel, candidate:Int) -> Version? {
        guard experiment.corpus == nil, experiment.status == .completed, experiment.failures.isEmpty, !experiment.trace, candidate > 0,
              experiment.finalist == candidate, experiment.model == model,
              experiment.candidates.indices.contains(candidate), experiment.candidates.first == experiment.baseline,
              experiment.finished.contains(candidate),
              !experiment.runtime.contains("unknown"),
              experiment.runtime == TuningExperiment.runtimeVersion,
              experiment.device == DeviceProfile().hardware,
              experiment.dataset == TuningDataset.version, experiment.evaluator == TuningDataset.evaluationVersion,
              let fileDate = verifiedDate(model), fileDate <= experiment.created,
              experiment.task.objective, Set(experiment.seeds).count >= 2,
              experiment.seeds.allSatisfy({ (0...Int(Int32.max)).contains($0) }) else { return nil }

        let controls = RuntimeTuning.load(model)
        var baselineSettings = experiment.baseline
        if baselineSettings.sampling == SamplingPolicy() { baselineSettings.sampling = nil }
        var userSettings = controls
        if userSettings.sampling == SamplingPolicy() { userSettings.sampling = nil }
        guard baselineSettings == userSettings else { return nil }
        let records = experiment.records.filter { $0.candidate == 0 || $0.candidate == candidate }
        guard let exemplar = records.first(where:{ $0.candidate == candidate && $0.example.split == .heldOut }),
              let effective = exemplar.run.tuning, let engine = exemplar.run.engine,
              let tokenizer = exemplar.run.tokenizerFingerprint, !tokenizer.isEmpty,
              let parameters = exemplar.run.parameterCount, parameters > 0,
              engine == (effective.gpuLayers > 0 ? "Metal" : "CPU"),
              applying(experiment.candidates[candidate],to:exemplar.tuning) == exemplar.tuning,
              records.contains(where: { $0.candidate == candidate && $0.example.split == .search }),
              records.contains(where: { $0.candidate == 0 && $0.example.split == .search })
        else { return nil }
        let cohort = TuningDataset.cases.filter { $0.task == experiment.task && $0.split == .search }
        let screen = records.filter { $0.example.split == .search }
        guard screen.count == cohort.count * 2, let initial = experiment.seeds.first else { return nil }
        for example in cohort {
            for arm in [0,candidate] {
                guard let row = screen.first(where:{ $0.candidate == arm && $0.example.id == example.id }),
                      row.seed == initial, row.example.prompt == example.prompt,
                      row.example.instruction == example.instruction, row.example.history == example.history,
                      row.run.tuning?.seed == initial, let truncated = row.run.truncated else { return nil }
                let observed = example.evaluate(row.output,truncated:truncated)
                guard observed.value == row.score.value, observed.rejected == row.score.rejected,
                      arm == 0 || !observed.rejected else { return nil }
            }
        }
        // Never activate an experiment's formatting instructions, bias table, custom
        // stops or EOS overrides for unrelated requests sharing a task label.
        let policy = exemplar.tuning.sampling ?? SamplingPolicy()
        guard policy.bias.isEmpty, policy.eosBias == 0, policy.stop.isEmpty, policy.grammar.isEmpty,
              policy.minimumTokens == 0, (try? policy.validate(exemplar.tuning)) != nil else { return nil }
        let measured = records.filter { $0.example.split != .search }
        let compute = Compute(effective)
        let cases = TuningDataset.cases.filter { $0.task == experiment.task && $0.split != .search }
        let reference = Dictionary(uniqueKeysWithValues:cases.map { ($0.id,$0) })
        let seeds = Set(experiment.seeds)
        guard measured.count == 2 * cases.count * seeds.count else { return nil }
        var seen = Set<Observation>()
        var maxPrompt = 0
        for record in measured {
            let run = record.run
            let settings = record.candidate == 0 ? experiment.baseline : exemplar.tuning
            guard let original = reference[record.example.id],
                  original.task == record.example.task, original.language == record.example.language,
                  original.split == record.example.split, original.prompt == record.example.prompt,
                  original.instruction == record.example.instruction, original.history == record.example.history,
                  seeds.contains(record.seed), seen.insert(Observation(record)).inserted,
                  let actual = run.tuning, Compute(actual) == compute,
                  applying(settings,to:actual) == actual, run.machine == experiment.device, run.engine == engine,
                  actual.maxOutput == original.limit, actual.seed == record.seed,
                  run.context == compute.context, run.tokens > 0, run.truncated != nil, run.coldStart == false,
                  run.parameterCount == parameters, run.tokenizerFingerprint == tokenizer,
                  run.thermalStart == "Nominal", run.thermal == "Nominal",
                  let prompt = run.promptTokens, prompt > 0, let elapsed = run.elapsed,
                  elapsed.isFinite, elapsed > 0, run.seconds.isFinite, run.seconds > 0 else { return nil }
            let score = original.evaluate(record.output,truncated:run.truncated == true)
            guard score.value != nil, score.value == record.score.value, score.rejected == record.score.rejected,
                  record.candidate == 0 || !score.rejected else { return nil }
            maxPrompt = max(maxPrompt,prompt)
        }
        guard Set(measured.map(\.id)).count == measured.count else { return nil }
        let comparisons = max(experiment.search.budget,Set(experiment.records.map(\.candidate)).count - 1)
        guard let validation = TuningAnalysis.compare(measured,candidate:candidate,split:.validation,comparisons:comparisons),
              validation.mean > 0,
              let heldOut = TuningAnalysis.compare(measured,candidate:candidate,split:.heldOut,comparisons:comparisons),
              heldOut.significant,
              let regression = TuningAnalysis.compare(measured,candidate:candidate,split:.regression,comparisons:comparisons),
              regression.losses == 0 else { return nil }

        let baseline = measured.filter { $0.candidate == 0 }
        let finalist = measured.filter { $0.candidate == candidate }
        // Block both cross-seed and language regressions. Multiple seeds are never
        // counted as independent prompts for the confidence interval above.
        for group in Dictionary(grouping:measured,by:{ $0.seed }).values {
            guard nonRegressing(group) else { return nil }
        }
        let languages = Set(cases.filter { $0.split == .heldOut }.map(\.language))
        for language in languages {
            let group = measured.filter { $0.example.language == language }
            guard Set(group.map(\.example.split)).count == 3, nonRegressing(group) else { return nil }
        }
        guard let baseTime = TuningAnalysis.summary(baseline.compactMap { $0.run.elapsed }),
              let newTime = TuningAnalysis.summary(finalist.compactMap { $0.run.elapsed }),
              let baseFirst = TuningAnalysis.summary(baseline.map { $0.run.seconds }),
              let newFirst = TuningAnalysis.summary(finalist.map { $0.run.seconds }),
              newTime.median <= baseTime.median * 1.10, newFirst.median <= baseFirst.median * 1.10,
              newTime.p95 <= baseTime.p95 * 1.20 else { return nil }

        let proof = Proof(experiment:experiment.id,candidate:candidate,task:experiment.task,languages:languages,
                          dataset:experiment.dataset,evaluator:experiment.evaluator,engine:engine,
                          tokenizer:tokenizer,parameters:parameters,fileDate:fileDate,controls:controls,compute:compute,maxPrompt:maxPrompt,
                          outputLimit:effective.maxOutput,heldOut:heldOut,medianSeconds:newTime.median,
                          medianFirstToken:newFirst.median)
        let settings = applying(exemplar.tuning,to:controls)
        guard settings != controls else { return nil }
        return Version(id:UUID(),created:Date(),model:model,device:experiment.device,
                       runtime:experiment.runtime,settings:settings,proof:proof)
    }

    private struct Observation: Hashable {
        let id: String
        let candidate, seed: Int
        init(_ record:TuningRecord) {
            id = record.example.id
            candidate = record.candidate
            seed = record.seed
        }
    }

    private static func nonRegressing(_ rows:[TuningRecord]) -> Bool {
        rows.reduce(0.0) { $0 + ($1.candidate == 0 ? -1 : 1) * ($1.score.value ?? 0) } >= 0
    }
}
