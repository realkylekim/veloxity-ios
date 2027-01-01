import Foundation

struct RuntimeEstimate: Sendable {
    let fits: Bool
    let context, threads, batch, gpuLayers, maxOutput: Int
    let kvBytes, totalBytes, availableBytes, reserveBytes: Int64
    let quantizeKeys: Bool
}

struct RuntimeTuning: Codable, Equatable, Sendable {
    enum Strategy: String, CaseIterable, Codable, Sendable {
        case automatic, performance, balanced, efficiency, custom
    }

    static let changed = Notification.Name("local.runtimeTuning.changed")
    var strategy: Strategy = .automatic
    var context = 16384
    var gpuLayers = 128
    var threads = min(4, ProcessInfo.processInfo.activeProcessorCount)
    var batch = 512
    var microbatch: Int?
    var lookupEnabled: Bool?
    var backendSampling: Bool?
    var quantizeKeys = false
    var temperature = 0.70
    var topP = 0.90
    var minP = 0.05
    var topK = 40
    var repetition = 1.08
    var seed = -1
    var maxOutput = 8192
    var sampling: SamplingPolicy? = nil

    static func preset(_ strategy: Strategy) -> Self {
        var value = Self(strategy: strategy)
        switch strategy {
        case .automatic, .custom: break
        case .performance:
            value.threads = ProcessInfo.processInfo.activeProcessorCount
        case .balanced:
            value.context = 4096
            value.batch = 256
            value.maxOutput = 1024
        case .efficiency:
            value.context = 2048
            value.threads = min(2, ProcessInfo.processInfo.activeProcessorCount)
            value.batch = 128
            value.maxOutput = 512
        }
        return value
    }

    static func load(_ model: LocalModel) -> Self {
        guard let data = UserDefaults.standard.data(forKey: "tuning." + model.digest),
              let stored = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return stored.bounded
    }

    func save(_ model: LocalModel) {
        guard let data = try? JSONEncoder().encode(bounded) else { return }
        UserDefaults.standard.set(data, forKey: "tuning." + model.digest)
        NotificationCenter.default.post(name: Self.changed, object: model.digest)
    }

    var bounded: Self {
        var value = self
        value.context = min(16384, max(512, context)) / 512 * 512
        value.threads = min(max(1, threads), ProcessInfo.processInfo.activeProcessorCount)
        value.gpuLayers = min(128, max(0, gpuLayers))
        value.batch = [512, 256, 128, 64, 32].first(where: { $0 <= batch }) ?? 32
        value.microbatch = microbatch.map { min(value.batch,max(32,$0)) }
        value.temperature = min(2, max(0, temperature))
        value.topP = min(1, max(0.01, topP))
        value.minP = min(1, max(0, minP))
        value.topK = min(200, max(1, topK))
        value.repetition = min(2, max(1, repetition))
        value.seed = min(Int(Int32.max), max(-1, seed))
        value.maxOutput = min(8192, max(32, maxOutput))
        return value
    }

    // The governor uses a conservative file-size heuristic. After a model has
    // loaded, its actual attention dimensions can require a tighter context.
    struct CacheShape: Codable, Equatable {
        let layers, keysPerToken, valuesPerToken: Int
        let supportsQ8: Bool

        func bytesPerToken(quantized: Bool) -> Int {
            quantized && supportsQ8 ? (keysPerToken + valuesPerToken) / 32 * 34 : (keysPerToken + valuesPerToken) * 2
        }
    }

    static let q8Architectures: Set<String> = ["llama", "qwen2", "qwen3", "smollm3", "phi3"]

    static func supportsQuantizedKeys(_ model: LocalModel) -> Bool {
        q8Architectures.contains(model.architecture) && (model.cacheShape?.supportsQ8 ?? true)
    }

    private static func available(_ snapshot: MemorySnapshot) -> Int64 {
        #if targetEnvironment(simulator)
        return Int64(clamping: snapshot.physicalMemoryBytes / 2)
        #else
        return Int64(clamping: snapshot.availableHeadroomBytes > 0
            ? snapshot.availableHeadroomBytes : snapshot.physicalMemoryBytes / 2)
        #endif
    }

    func resolved(_ plan: LLMMemoryPlan, snapshot: MemorySnapshot, size: Int64, shape: CacheShape?,
                  resident: Bool = false, projectorSize: Int64 = 0) -> Self {
        var value = bounded
        let constrained = snapshot.lowPowerMode || snapshot.tier >= .elevated
        value.threads = constrained ? min(value.threads, 2) : value.threads
        value.context = plan.fits && !MemoryGovernor.shared.shouldAbortActiveGeneration(snapshot: snapshot)
            ? min(value.context, plan.recommendedContext) : 0
        value.batch = min(value.batch, plan.recommendedBatch)
        if !plan.useGPUOffload { value.gpuLayers = 0 }
        if let shape {
            value.gpuLayers = min(value.gpuLayers, shape.layers + 1)
            value.quantizeKeys = value.quantizeKeys && shape.supportsQ8
            let weights = resident ? 0 : Int64(Double(size) * plan.gpuShare)
            let overhead = plan.gpuShare < 1 ? max(size / 16, Int64(clamping: snapshot.physicalMemoryBytes / 32))
                : max(weights / 6, Int64(clamping: snapshot.physicalMemoryBytes / 24))
            let headroom = Self.available(snapshot) - Int64(clamping: plan.safetyReserveBytes)
            let kvBudget = max(0, headroom - weights - overhead - projectorSize)
            let affordable = Int(kvBudget) / max(1, shape.bytesPerToken(quantized: value.quantizeKeys))
            value.context = min(value.context, affordable / 512 * 512)
        }
        value.maxOutput = min(value.maxOutput, value.context / 2)
        return value
    }

    func estimate(_ model: LocalModel, snapshot: MemorySnapshot? = nil) -> RuntimeEstimate {
        let live = snapshot ?? MemoryGovernor.shared.snapshot()
        let plan = MemoryGovernor.shared.llmPlan(modelFileSize: model.size,
            modelTrainedContext: model.context ?? 8192, snapshot: live)
        let shape = model.cacheShape
        var value = resolved(plan, snapshot: live, size: model.size, shape: shape)
        if !Self.q8Architectures.contains(model.architecture) {
            value.quantizeKeys = false
        }
        let fallback = max(48 * 1024, Int(model.size / 24576))
        let perToken = shape?.bytesPerToken(quantized: value.quantizeKeys)
            ?? (value.quantizeKeys ? fallback * 34 / 64 : fallback)
        let kv = Int64(max(512, value.context) * perToken)
        let pinned = Int64(Double(model.size) * plan.gpuShare)
        let overhead = plan.gpuShare < 1 ? max(model.size / 16, Int64(clamping: live.physicalMemoryBytes / 32))
            : max(model.size / 6, Int64(clamping: live.physicalMemoryBytes / 24))
        return RuntimeEstimate(fits: plan.fits && value.context >= 512, context: value.context,
            threads: value.threads, batch: value.batch, gpuLayers: value.gpuLayers, maxOutput: value.maxOutput,
            kvBytes: kv, totalBytes: pinned + overhead + kv, availableBytes: Self.available(live),
            reserveBytes: Int64(clamping: plan.safetyReserveBytes), quantizeKeys: value.quantizeKeys)
    }
}

extension LocalModel {
    var cacheShape: RuntimeTuning.CacheShape? {
        get {
            guard let data = UserDefaults.standard.data(forKey: "kvShape." + digest) else { return nil }
            return try? JSONDecoder().decode(RuntimeTuning.CacheShape.self, from: data)
        }
        nonmutating set {
            UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "kvShape." + digest)
        }
    }

    private func history(_ prefix: String) -> [LocalRun] {
        guard let data = UserDefaults.standard.data(forKey: prefix + digest) else { return [] }
        return (try? JSONDecoder().decode([LocalRun].self, from: data)) ?? []
    }

    var benchmarkHistory: [LocalRun] {
        let previous = history("benchmarks.")
        return previous.isEmpty ? report.map { [$0] } ?? [] : previous
    }

    var generationHistory: [LocalRun] { history("generations.") }

    private func append(_ run: LocalRun, previous: [LocalRun], key: String) {
        // Store measurements only. Prompts, generated text and filenames never enter telemetry.
        guard let data = try? JSONEncoder().encode([run] + previous.prefix(29)) else { return }
        UserDefaults.standard.set(data, forKey: key + digest)
    }

    func recordBenchmark(_ run: LocalRun) {
        append(run, previous: benchmarkHistory, key: "benchmarks.")
        record(run)
    }

    func recordGeneration(_ run: LocalRun) {
        append(run, previous: generationHistory, key: "generations.")
    }

    func clearRuntimeData() {
        try? CoreMLArtifact.remove(for:digest)
        for key in ["inference.backend.", "inference.energy.", "kvShape.", "bench.", "benchmarks.", "generations.", "tuning."] {
            UserDefaults.standard.removeObject(forKey: key + digest)
        }
    }
}
