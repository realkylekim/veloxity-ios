import Foundation
import CryptoKit

struct TuningRecord: Codable, Identifiable, Sendable {
    let id: UUID
    let candidate: Int
    let example: TuningCase
    let seed: Int
    let tuning: RuntimeTuning
    let output: String
    let run: LocalRun
    let score: TuningScore
}

enum TuningStatus: String, Codable, Sendable { case ready, running, paused, completed, failed }
enum TuningGoal: String, CaseIterable, Codable, Sendable {
    case quality, balanced, performance, lowLatency, powerSaving
}

struct TuningExperiment: Codable, Identifiable, Sendable {
    // Vendor builds can share a bundle version, or have none. Hash the actual
    // embedded image once per app process. A missing identity blocks promotion.
    static let runtimeVersion: String = {
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        let url = Bundle.main.privateFrameworksURL?.appendingPathComponent("llama.framework/llama")
        let data = url.flatMap { try? Data(contentsOf:$0,options:.mappedIfSafe) }
        let hash = data.map { SHA256.hash(data:$0).map { String(format:"%02x",$0) }.joined() }
        return "llama-\(hash ?? "unknown")/app-\(build)/chain-1"
    }()

    let id: UUID
    let created: Date
    let model: LocalModel
    let device, runtime, dataset, evaluator: String
    let task: TuningTask
    let corpus: TuningCorpus?
    let baseline: RuntimeTuning
    let search: TuningSearch
    let seeds: [Int]
    let salt: UInt64
    let trace: Bool
    let goal: TuningGoal
    let parent: UUID?
    var seconds, tokens: Int
    var duration = 0.0
    var records: [TuningRecord] = []
    var candidates: [RuntimeTuning]
    var failures: [String] = []
    var votes: [TuningVote] = []
    var status = TuningStatus.ready
    var finalist: Int?
    var rung = 0
    var pool: [Int] = []
    var finished: [Int] = []
    var warmups: [LocalRun] = []
    var stopReason: String?

    /// Optional for manifests created before resource events were recorded.
    struct Interruption: Codable, Sendable {
        enum Cause: String, Codable, Sendable {
            case inactive, lowPower, memory, thermal, battery, budget, cancelled, interrupted, failure
        }
        let cause: Cause
        let date: Date
        let completed: Int
        let elapsed: Double
    }
    var interruptions: [Interruption]?

    mutating func interrupted(_ cause: Interruption.Cause) {
        if interruptions == nil { interruptions = [] }
        interruptions?.append(.init(cause:cause,date:Date(),completed:records.count,elapsed:duration))
    }

    init(model: LocalModel, task: TuningTask, baseline: RuntimeTuning, search: TuningSearch,
         seconds: Int, tokens: Int, trace: Bool, goal: TuningGoal = .quality, parent: UUID? = nil, corpus: TuningCorpus? = nil) {
        self.id = UUID()
        self.created = Date()
        self.model = model
        self.device = DeviceProfile().hardware
        self.runtime = Self.runtimeVersion
        self.corpus = corpus
        self.dataset = corpus?.identity ?? TuningDataset.version
        self.evaluator = TuningDataset.evaluationVersion
        self.task = task
        self.baseline = baseline
        self.candidates = [baseline]
        self.search = search
        self.seeds = (0..<3).map { Int((search.seed &+ UInt64($0) &* 104729) & 0x7fffffff) }
        self.salt = .random(in: .min ... .max)
        self.trace = trace
        self.seconds = seconds
        self.tokens = tokens
        self.goal = goal
        self.parent = parent
    }

    var consumed: Int { records.reduce(0) { $0 + $1.run.tokens } + warmups.reduce(0) { $0 + $1.tokens } }

    var compatible: Bool {
        device == DeviceProfile().hardware && runtime == Self.runtimeVersion &&
        dataset == (corpus?.identity ?? TuningDataset.version) && evaluator == TuningDataset.evaluationVersion
    }

    struct Request {
        let candidate: Int
        let example: TuningCase
        let seed: Int
    }

    /// No held-out performance or labels enter proposal generation.
    private func utility(_ candidate: Int) -> Double? {
        let rows = records.filter { $0.candidate == candidate && $0.example.split == .search }
        guard !rows.isEmpty else { return nil }
        if rows.contains(where: \.score.rejected) { return -1 }
        if !task.objective {
            let ids = Set(rows.map(\.id))
            let ballots = votes.filter { ids.contains($0.id) }
            guard Set(ballots.map(\.id)) == ids else { return nil }
            return TuningAnalysis.compare(ballots,candidate:candidate,comparisons:search.budget).map { ($0.mean + 1)/2 }
        }
        let values = rows.compactMap(\.score.value)
        guard values.count == rows.count else { return nil }
        let quality = values.reduce(0,+) / Double(values.count)
        guard goal != .quality else { return quality }
        // Cost contributes at most 10%. Power saving uses elapsed time as a
        // work-duration proxy only, never a purported battery measurement.
        let time = rows.map { $0.run.elapsed ?? $0.run.seconds }.reduce(0,+) / Double(rows.count)
        let latency = rows.map(\.run.seconds).reduce(0,+) / Double(rows.count)
        let rates = rows.compactMap(\.run.speed)
        let rate = rates.reduce(0,+) / Double(max(1,rates.count))
        let benefit: Double
        switch goal {
        case .quality: benefit = 0
        case .balanced: benefit = 1 / (1 + (time + latency)/2)
        case .lowLatency: benefit = 1 / (1 + latency)
        case .powerSaving: benefit = 1 / (1 + time)
        case .performance: benefit = rate / (rate + 1)
        }
        return 0.9 * quality + 0.1 * benefit
    }

    private func rank(_ indices: [Int]) -> [Int] {
        let scores = indices.map { ($0,utility($0) ?? -1) }
        return scores.sorted { a,b in a.1 == b.1 ? a.0 < b.0 : a.1 > b.1 }.map(\.0)
    }

    /// Advance from durable case keys, including partially completed rungs.
    mutating func next() -> Request? {
        let corpus = self.corpus?.cases ?? TuningDataset.cases.filter { $0.task == task }
        let prompts = corpus.filter { $0.split == .search }
        let layout = search.schedule(maxCases:prompts.count)
        func missing(_ candidate:Int, _ example:TuningCase, _ seed:Int) -> Bool {
            !records.contains { $0.candidate == candidate && $0.example.id == example.id && $0.seed == seed }
        }
        guard !layout.isEmpty, let initial = seeds.first else { status = .failed; return nil }
        for example in prompts where missing(0,example,initial) {
            return Request(candidate:0,example:example,seed:initial)
        }
        while rung < layout.count {
            let target = layout[rung]
            for index in pool {
                for example in prompts.prefix(target.cases) where missing(index,example,initial) {
                    return Request(candidate:index,example:example,seed:initial)
                }
            }
            // A guided proposal must see the preceding blinded preference. A partial
            // panel cannot silently become a neutral rating or a random search.
            if !task.objective, [.bayesian,.tpe,.local,.evolutionary].contains(search.method),
               pool.contains(where:{ utility($0) == nil }) {
                status = .paused
                stopReason = "review"
                return nil
            }
            if pool.count < target.survivors {
                let observed = candidates.indices.dropFirst().map { (candidates[$0],utility($0) ?? .nan) }
                if let proposed = search.suggest(baseline:baseline,observations:observed) {
                    pool.append(candidates.count)
                    candidates.append(proposed)
                    continue
                }
            }
            if pool.contains(where:{ utility($0) == nil }) {
                status = .paused
                stopReason = "review"
                return nil
            }
            rung += 1
            if rung < layout.count, layout[rung].bracket == target.bracket {
                pool = Array(rank(pool).prefix(layout[rung].survivors))
            } else {
                finished += pool
                pool.removeAll()
            }
        }
        if finalist == nil {
            finalist = rank(finished).first { (utility($0) ?? -1) >= 0 }
        }
        guard let finalist else {
            status = .completed
            stopReason = "noEligible"
            return nil
        }
        // Alternate the first arm within each successive prompt/seed block.
        for split in [TuningSplit.validation,.heldOut,.regression] {
            for (i,example) in corpus.filter({ $0.split == split }).enumerated() {
                for (j,seed) in seeds.enumerated() {
                    for arm in (i+j).isMultiple(of:2) ? [0,finalist] : [finalist,0] {
                        if missing(arm,example,seed) { return Request(candidate:arm,example:example,seed:seed) }
                    }
                }
            }
        }
        status = .completed
        return nil
    }
}
