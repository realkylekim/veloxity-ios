import CryptoKit
import Foundation

struct TuningComparison: Codable, Sendable {
    let pairs, cases, wins, ties, losses: Int
    let mean, median, lower, upper, pValue, adjustedP: Double
    let standardDeviation, effectSize, seedVariance: Double?
    var winRate: Double { Double(wins) / Double(cases) }
    var tieRate: Double { Double(ties) / Double(cases) }
    var lossRate: Double { Double(losses) / Double(cases) }
    var significant: Bool { lower > 0 && adjustedP < 0.05 }
}

struct TuningSummary: Codable, Sendable {
    let count: Int
    let mean, median, p95, p99: Double
    let standardDeviation: Double?
}

struct TuningEffect: Codable, Sendable {
    let name: String
    let delta: Double
    let pairs: Int
}

struct TuningCell: Codable, Sendable {
    let temperature, minP, mean: Double
    let count: Int
}

enum TuningChoice: String, Codable, Sendable { case left, tie, right }

struct TuningVote: Codable, Sendable {
    let id: UUID
    let reviewer: String
    fileprivate let candidate: Int
    fileprivate let example: String
    fileprivate let seed: Int
    fileprivate let choice: TuningChoice
    fileprivate let candidateLeft: Bool
    fileprivate var delta: Double {
        choice == .tie ? 0 : ((choice == .left) == candidateLeft ? 1 : -1)
    }
}

struct TuningPair: Identifiable, Sendable {
    let id: UUID
    let instruction, prompt, left, right: String
    let history: [String]
    fileprivate let reviewer: String
    fileprivate let candidate: Int
    fileprivate let example: String
    fileprivate let seed: Int
    fileprivate let candidateLeft: Bool

    func vote(_ choice: TuningChoice) -> TuningVote {
        TuningVote(id: id, reviewer: reviewer, candidate: candidate, example: example,
                   seed: seed, choice: choice, candidateLeft: candidateLeft)
    }
}

/// Each invocation must be scoped to a single immutable experiment manifest.
enum TuningAnalysis {
    private struct Key: Hashable, Comparable {
        let example: String
        let seed: Int
        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.example, lhs.seed) < (rhs.example, rhs.seed)
        }
    }

    private static func index(_ records: [TuningRecord]) -> [Key:TuningRecord]? {
        var index = [Key:TuningRecord]()
        for record in records {
            let key = Key(example: record.example.id, seed: record.seed)
            guard index.updateValue(record, forKey: key) == nil else { return nil }
        }
        return index.isEmpty ? nil : index
    }

    private static func matched(_ records: [TuningRecord], candidate: Int, partialRung: Bool = false) -> [(TuningRecord,TuningRecord)]? {
        guard candidate != 0,
              let a = index(records.filter { $0.candidate == 0 }),
              let b = index(records.filter { $0.candidate == candidate }),
              (a.keys == b.keys || (partialRung && b.keys.allSatisfy { a[$0] != nil })) else { return nil }
        var pairs = [(TuningRecord,TuningRecord)]()
        for key in b.keys.sorted() {
            guard let x = a[key], let y = b[key],
                  x.example.instruction == y.example.instruction,
                  x.example.prompt == y.example.prompt, x.example.history == y.example.history,
                  x.example.split == y.example.split, x.run.engine == y.run.engine,
                  x.run.machine == y.run.machine else { return nil }
            pairs.append((x,y))
        }
        return pairs
    }

    private static func value(_ record: TuningRecord) -> Double? {
        guard let score = record.score.value, (0...1).contains(score) else { return nil }
        return record.score.rejected ? 0 : score
    }

    static func compare(_ records: [TuningRecord], candidate: Int, split: TuningSplit,
                        comparisons: Int) -> TuningComparison? {
        guard let pairs = matched(records.filter { $0.example.split == split }, candidate: candidate)
        else { return nil }
        var deltas = [String:[Double]]()
        for (a,b) in pairs {
            guard let x = value(a), let y = value(b) else { return nil }
            deltas[b.example.id, default: []].append(y - x)
        }
        return paired(deltas, comparisons: comparisons)
    }

    /// Randomized balanced presentation. Save the salt with the study, outside the rater view.
    static func blind(_ records: [TuningRecord], candidate: Int, reviewer: String, salt: UInt64) -> [TuningPair] {
        guard !reviewer.isEmpty, let pairs = matched(records, candidate: candidate, partialRung: true) else { return [] }
        let prefix = "\(salt)-\(reviewer)-\(candidate)-"
        let shuffled = pairs.map { pair in
            (SHA256.hash(data: Data((prefix + pair.1.id.uuidString).utf8)), pair)
        }.sorted { $0.0.lexicographicallyPrecedes($1.0) }
        // Independent random permutation for side assignment avoids a predictable alternating pattern.
        let order = shuffled.map { ($0.0, SHA256.hash(data: Data($0.0))) }
            .sorted { $0.1.lexicographicallyPrecedes($1.1) }
        let extra = Int(Data(SHA256.hash(data: Data(prefix.utf8))).first ?? 0) % 2
        let left = Set(order.prefix((pairs.count + extra) / 2).map(\.0))
        return shuffled.map { hash, pair in
            let (a,b) = pair
            let flag = left.contains(hash)
            return TuningPair(id: b.id, instruction: b.example.instruction, prompt: b.example.prompt,
                              left: flag ? b.output : a.output, right: flag ? a.output : b.output,
                              history: b.example.history, reviewer: reviewer, candidate: candidate,
                              example: b.example.id, seed: b.seed, candidateLeft: flag)
        }
    }

    static func compare(_ votes: [TuningVote], candidate: Int, comparisons: Int) -> TuningComparison? {
        let ballots = Dictionary(grouping: votes.filter { $0.candidate == candidate }) {
            Key(example: $0.example, seed: $0.seed)
        }
        var panel: Set<String>?
        var deltas = [String:[Double]]()
        for key in ballots.keys.sorted() {
            guard let votes = ballots[key] else { return nil }
            let reviewers = Set(votes.map(\.reviewer))
            guard votes.count == reviewers.count, Set(votes.map(\.id)).count == 1,
                  panel == nil || panel == reviewers else { return nil }
            panel = reviewers
            deltas[key.example, default: []].append(votes.map(\.delta).reduce(0,+) / Double(votes.count))
        }
        return paired(deltas, comparisons: comparisons)
    }

    static func summary(_ samples: [Double]) -> TuningSummary? {
        guard !samples.isEmpty, samples.allSatisfy(\.isFinite) else { return nil }
        let sorted = samples.sorted(), n = Double(samples.count)
        let mean = sorted.reduce(0,+) / n
        func percentile(_ q: Double) -> Double {
            let position = (n - 1) * q
            let low = Int(position), high = Int(ceil(position))
            return sorted[low] + (sorted[high] - sorted[low]) * (position - Double(low))
        }
        let sum = sorted.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) }
        return TuningSummary(count: samples.count, mean: mean, median: percentile(0.5),
                             p95: percentile(0.95), p99: percentile(0.99),
                             standardDeviation: n > 1 ? sqrt(sum / (n - 1)) : nil)
    }

    /// Even unanimous wins cannot pass a confidence interval that spans zero.
    static func sufficientForPromotion(task: TuningTask, comparisons: Int) -> Bool {
        let n = TuningDataset.cases.filter { $0.task == task && $0.split == .heldOut }.count
        guard task.objective, comparisons > 0, n > 0 else { return false }
        return Double(n) > 2 * log(40 * Double(comparisons))
            && signProbability(n,0) * Double(comparisons) < 0.05
    }

    /// Cluster on example before testing. Equal weighting prevents high-seed prompts dominating.
    static func paired(_ deltas: [String:[Double]], comparisons: Int) -> TuningComparison? {
        guard comparisons > 0 else { return nil }
        var means = [Double](), variances = [Double]()
        for key in deltas.keys.sorted() {
            guard let values = deltas[key], values.allSatisfy({ (-1...1).contains($0) }),
                  let s = summary(values) else { return nil }
            means.append(s.mean)
            if let sd = s.standardDeviation { variances.append(sd * sd) }
        }
        guard let stats = summary(means) else { return nil }
        let wins = means.filter { $0 > 1e-12 }.count, losses = means.filter { $0 < -1e-12 }.count
        let p = signProbability(wins, losses)
        // Simultaneous, distribution-free Hoeffding bound for case deltas in [-1,1].
        let width = sqrt(2 * log(40 * Double(comparisons)) / Double(means.count))
        return TuningComparison(pairs: deltas.values.reduce(0) { $0 + $1.count },
            cases: means.count, wins: wins, ties: means.count - wins - losses, losses: losses,
            mean: stats.mean, median: stats.median, lower: max(-1, stats.mean - width),
            upper: min(1, stats.mean + width), pValue: p, adjustedP: min(1, p * Double(comparisons)),
            standardDeviation: stats.standardDeviation,
            effectSize: stats.standardDeviation.flatMap { $0 > 1e-12 ? stats.mean / $0 : nil },
            seedVariance: summary(variances)?.mean)
    }

    /// Two-sided binomial tail. Accumulate in log space even for thousands of cases.
    private static func signProbability(_ wins: Int, _ losses: Int) -> Double {
        let n = wins + losses, k = min(wins, losses)
        guard k < (n + 1) / 2 else { return 1 }
        var term = -Double(n) * log(2.0), cumulative = term
        for i in 0..<k {
            term += log(Double(n - i) / Double(i + 1))
            cumulative = term + log1p(exp(cumulative - term))
        }
        return min(1, 2 * exp(cumulative))
    }

    /// A candidate can enter only after completing the same examples and seeds as baseline.
    private static func cohorts(_ records: [TuningRecord]) -> [Int:[TuningRecord]] {
        let groups = Dictionary(grouping: records.filter { $0.example.split == .search }, by: \.candidate)
        guard let baseline = groups[0], let reference = index(baseline) else { return [:] }
        let keys = reference.keys.sorted()
        var result = [Int:[TuningRecord]]()
        for (candidate, rows) in groups {
            guard let map = index(rows), reference.keys == map.keys,
                  rows.allSatisfy({ value($0) != nil }) else { continue }
            let ordered = keys.compactMap { map[$0] }
            guard ordered.allSatisfy({ row in
                let base = reference[Key(example: row.example.id, seed: row.seed)]
                return base?.example.prompt == row.example.prompt && base?.example.history == row.example.history
                    && base?.example.instruction == row.example.instruction && base?.run.engine == row.run.engine
                    && base?.run.machine == row.run.machine
            }) else { continue }
            result[candidate] = ordered
        }
        return result
    }

    /// Every dimension uses "higher is better". Missing optional metrics are omitted for everyone.
    static func frontier(_ records: [TuningRecord]) -> Set<Int> {
        let eligible = cohorts(records).filter { _, rows in
            rows.allSatisfy { !$0.score.rejected && $0.run.seconds.isFinite && $0.run.seconds > 0 }
        }
        let rows = eligible.values.joined()
        let speed = rows.allSatisfy { ($0.run.speed ?? 0) > 0 && $0.run.speed?.isFinite == true }
        let memory = rows.allSatisfy { ($0.run.peakBytes ?? 0) > 0 }
        let vectors = eligible.mapValues { samples -> [Double] in
            // Equal sample counts make sums and means equivalent for dominance.
            var vector = [samples.compactMap(value).reduce(0,+), -samples.map(\.run.seconds).reduce(0,+)]
            if speed { vector.append(samples.compactMap(\.run.speed).reduce(0,+)) }
            if memory, let peak = samples.compactMap(\.run.peakBytes).max() { vector.append(-Double(peak)) }
            return vector
        }
        return nondominated(vectors)
    }

    static func nondominated(_ vectors: [Int:[Double]]) -> Set<Int> {
        guard let dimension = vectors.values.first?.count, dimension > 0,
              vectors.values.allSatisfy({ $0.count == dimension && $0.allSatisfy(\.isFinite) })
        else { return [] }
        return Set(vectors.keys.filter { id in
            guard let point = vectors[id] else { return false }
            return !vectors.values.contains { other in
                zip(other,point).allSatisfy { $0 >= $1 } && zip(other,point).contains { $0 > $1 }
            }
        })
    }

    /// Raw observed points only. A surface is descriptive since other dimensions can co-vary.
    static func surface(_ records: [TuningRecord]) -> [TuningCell] {
        struct Position: Hashable { let temperature, minP: Double }
        let groups = Dictionary(grouping: cohorts(records).values.joined()) {
            Position(temperature: $0.tuning.temperature, minP: $0.tuning.minP)
        }
        return groups.compactMap { entry -> TuningCell? in
            guard let s = summary(entry.value.compactMap(value)) else { return nil }
            return TuningCell(temperature: entry.key.temperature, minP: entry.key.minP, mean: s.mean, count: s.count)
        }.sorted { ($0.temperature,$0.minP) < ($1.temperature,$1.minP) }
    }

    private struct Contrast {
        let candidate: Int
        let axes: [String]
        let delta: Double
        let pairs: Int
    }

    /// Compute controlled changes only. Unaccounted-for controls invalidate the ablation.
    private static func contrasts(_ records: [TuningRecord]) -> [Contrast] {
        let groups = cohorts(records)
        guard let baseline = groups[0], let base = baseline.first?.tuning else { return [] }
        let policy = base.sampling ?? SamplingPolicy()
        let baseMean = baseline.compactMap(value).reduce(0,+) / Double(baseline.count)
        var results = [Contrast]()
        for (candidate, rows) in groups where candidate != 0 {
            guard var t = rows.first?.tuning else { continue }
            var p = t.sampling ?? SamplingPolicy()
            var axes = [String]()
            func add(_ name: String, _ changed: Bool, _ value: String) {
                if changed { axes.append(name + "=" + value) }
            }
            add("temperature", t.temperature != base.temperature, String(t.temperature))
            add("minP", t.minP != base.minP, String(t.minP))
            add("topP", t.topP != base.topP, String(t.topP))
            add("topK", t.topK != base.topK, String(t.topK))
            add("repetition", t.repetition != base.repetition, String(t.repetition))
            add("dry", p.dryMultiplier != policy.dryMultiplier, String(p.dryMultiplier))
            add("adaptive", p.adaptive != policy.adaptive, String(p.adaptive))
            add("order", p.order != policy.order, p.order.map(\.rawValue).joined(separator: ">"))
            guard (1...2).contains(axes.count) else { continue }
            t.temperature = base.temperature
            t.minP = base.minP
            t.topP = base.topP
            t.topK = base.topK
            t.repetition = base.repetition
            t.seed = base.seed
            p.dryMultiplier = policy.dryMultiplier
            p.adaptive = policy.adaptive
            p.order = policy.order
            t.sampling = base.sampling
            guard p == policy, t == base else { continue }
            let mean = rows.compactMap(value).reduce(0,+) / Double(rows.count)
            results.append(Contrast(candidate:candidate, axes:axes, delta:mean-baseMean, pairs:rows.count))
        }
        return results.sorted { $0.candidate < $1.candidate }
    }

    static func sensitivity(_ records: [TuningRecord]) -> [TuningEffect] {
        contrasts(records).filter { $0.axes.count == 1 }.map {
            TuningEffect(name:$0.axes[0], delta:$0.delta, pairs:$0.pairs)
        }
    }

    static func interactions(_ records: [TuningRecord]) -> [TuningEffect] {
        let changes = contrasts(records)
        let singles = Dictionary(grouping: changes.filter { $0.axes.count == 1 }) { $0.axes[0] }
        return changes.compactMap {
            guard $0.axes.count == 2,
                  let a = singles[$0.axes[0]], a.count == 1,
                  let b = singles[$0.axes[1]], b.count == 1 else { return nil }
            return TuningEffect(name:$0.axes.joined(separator:" × "),
                                delta:$0.delta - a[0].delta - b[0].delta, pairs:$0.pairs)
        }
    }
}

struct TuningQuantization: Codable, Sendable {
    let pairs: Int
    let topAgreement, meanRankOverlap: Double
    let meanEntropyDelta, meanTopProbabilityDelta, meanCollapsedJSD: Double
}

extension TuningAnalysis {
    /// The caller must establish common parent weights, token IDs and chat template
    /// independently of the filename. Later tokens can have different histories.
    static func quantization(_ records: [TuningRecord], reference: [TuningRecord],
                             provenanceVerified: Bool) -> TuningQuantization? {
        guard provenanceVerified, Set(records.map(\.candidate)).count == 1,
              Set(reference.map(\.candidate)).count == 1,
              let a = index(records), let b = index(reference), a.keys == b.keys else { return nil }
        func raw(_ run: LocalRun) -> SamplingTrace? {
            run.trace?.first { $0.tokenIndex == 0 && $0.stage == "raw" }
        }
        var agreement = 0.0, overlap = 0.0, entropy = 0.0, probability = 0.0, distance = 0.0
        for key in a.keys.sorted() {
            guard let x = a[key], let y = b[key], x.example.instruction == y.example.instruction,
                  x.example.prompt == y.example.prompt, x.example.history == y.example.history,
                  x.example.split == y.example.split, x.run.engine == y.run.engine,
                  x.run.machine == y.run.machine, x.run.promptTokens == y.run.promptTokens,
                  x.tuning == y.tuning, let p = raw(x.run), let q = raw(y.run),
                  p.count == q.count, !p.top.isEmpty, p.top.count == q.top.count else { return nil }
            if p.top[0].id == q.top[0].id { agreement += 1 }
            entropy += p.entropy - q.entropy
            probability += p.topProbability - q.topProbability
            let ids = Set(p.top.map(\.id)).intersection(q.top.map(\.id)).sorted()
            overlap += Double(ids.count) / Double(p.top.count)
            func buckets(_ trace: SamplingTrace) -> [Double] {
                let common = ids.compactMap { id in trace.top.first { $0.id == id }?.probability }
                return common + [max(0, 1 - common.reduce(0,+))]
            }
            for (u,v) in zip(buckets(p),buckets(q)) {
                let midpoint = (u + v) / 2
                if u > 0 { distance += 0.5 * u * log(u / midpoint) }
                if v > 0 { distance += 0.5 * v * log(v / midpoint) }
            }
        }
        let n = Double(a.count)
        return TuningQuantization(pairs:a.count, topAgreement:agreement/n, meanRankOverlap:overlap/n,
            meanEntropyDelta:entropy/n, meanTopProbabilityDelta:probability/n,
            meanCollapsedJSD:distance/n)
    }
}
