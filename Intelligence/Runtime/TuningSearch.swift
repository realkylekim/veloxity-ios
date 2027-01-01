import Foundation

enum TuningMethod: String, CaseIterable, Codable, Sendable {
    case grid, random, latinHypercube, sobol, bayesian, tpe, local, ablation
    case successiveHalving, hyperband, evolutionary
}

struct TuningSpace: Codable, Sendable, Equatable {
    var temperature = 0.3...1.2
    var topP = 0.8...1.0
    var minP = 0.0...0.12
    var repetition = 1.0...1.2
    var topK = 10...100
    var varyOrder = true
    var varyAdaptive = true
    var varyDry = true

    private var limits: [ClosedRange<Double>] {
        [temperature, topP, minP, repetition, Double(topK.lowerBound)...Double(topK.upperBound)]
    }

    var isValid: Bool {
        let legal = [0.0...2.0, 0.01...1.0, 0.0...1.0, 1.0...2.0, 1.0...200.0]
        return zip(limits, legal).allSatisfy { $1.contains($0.lowerBound) && $1.contains($0.upperBound) }
    }

    fileprivate func encode(_ value: RuntimeTuning) -> [Double] {
        let settings = value.sampling ?? SamplingPolicy()
        let numeric = [value.temperature, value.topP, value.minP, value.repetition, Double(value.topK)]
        let point = zip(numeric, limits).map { v, range -> Double in
            guard range.lowerBound < range.upperBound else { return 0.5 }
            return (v - range.lowerBound) / (range.upperBound - range.lowerBound)
        }
        let orders = SamplingPolicy.orders
        let order = Double(orders.firstIndex(of: settings.order) ?? orders.count)
        return point + [(order + 0.5) / Double(orders.count), settings.adaptive ? 0.75 : 0.25,
                        settings.dryMultiplier > 0 ? 0.5 + settings.dryMultiplier / 2 : 0.25]
    }

    fileprivate func decode(_ point: [Double], baseline: RuntimeTuning, axes: Set<Int>? = nil) -> RuntimeTuning? {
        var value = baseline
        var policy = value.sampling ?? SamplingPolicy()
        // A contrast writes only the named axes. Normalizing unrelated values
        // can introduce an ulp of drift and invalidate exact matched comparisons.
        func varies(_ axis: Int) -> Bool { axes?.contains(axis) ?? true }
        let u = point.map { min(1.0, max(0.0, $0)) }
        let v = zip(u, limits).map { x, r -> Double in
            if x == 0 { return r.lowerBound }
            if x == 1 { return r.upperBound }
            return min(r.upperBound, r.lowerBound + x * (r.upperBound - r.lowerBound))
        }
        if varies(0) { value.temperature = v[0] }
        if varies(3), policy.order.contains(.penalties) { value.repetition = v[3] }
        if policy.mirostat == 0 {
            if varies(1), policy.order.contains(.topP) { value.topP = v[1] }
            if varies(2), policy.order.contains(.minP) { value.minP = v[2] }
            if varies(4), policy.order.contains(.topK) { value.topK = Int(v[4].rounded()) }
            // Preserve a deliberately narrowed chain or grammar while varying other dimensions.
            if varies(5), varyOrder, SamplingPolicy.orders.contains(policy.order) {
                let orders = SamplingPolicy.orders
                policy.order = orders[min(orders.count - 1, Int(u[5] * Double(orders.count)))]
            }
            if varies(6), varyAdaptive, policy.grammar.isEmpty, policy.temperatureDelta == 0,
               policy.adaptivePTarget < 0, value.temperature > 0 {
                policy.adaptive = u[6] >= 0.5
            }
        }
        if varies(7), varyDry, policy.order.contains(.dry), policy.dryWindow > policy.dryAllowedLength {
            policy.dryMultiplier = max(0, 2 * u[7] - 1)
        }
        value.sampling = policy
        guard (try? policy.validate(value)) != nil else { return nil }
        return value
    }
}

struct TuningRung: Codable, Sendable, Equatable {
    let bracket: Int
    let survivors: Int
    let cases: Int
}

struct TuningSearch: Codable, Sendable, Equatable {
    let method: TuningMethod
    let budget: Int
    let seed: UInt64
    var space = TuningSpace()
    // A one-point grid can also exercise controls outside the automatic axes.
    private(set) var fixedPoint: RuntimeTuning?

    init(comparing draft: RuntimeTuning, against baseline: RuntimeTuning, seed: UInt64) throws {
        self.init(method:.grid,budget:1,seed:seed)
        var value = baseline
        value.temperature = draft.temperature
        value.topK = draft.topK
        value.topP = draft.topP
        value.minP = draft.minP
        value.repetition = draft.repetition
        value.sampling = draft.sampling ?? SamplingPolicy()
        var original = baseline
        original.sampling = baseline.sampling ?? SamplingPolicy()
        guard value != original, value.bounded == value else { throw SamplingPolicy.Invalid.incompatible }
        try value.sampling?.validate(value)
        self.fixedPoint = value
    }

    init(method: TuningMethod, budget: Int, seed: UInt64) {
        self.method = method
        self.budget = min(4096, max(0, budget))
        self.seed = seed
    }

    /// Each rung specifies the entering population and cumulative example count.
    /// The scheduler retains the best survivors and only evaluates additional examples.
    func schedule(maxCases: Int) -> [TuningRung] {
        guard (1...4096).contains(budget), maxCases > 0 else { return [] }
        let depth = Int(log2(Double(min(maxCases, budget))))
        var allocations = [(depth: 0, size: budget)]
        if method == .successiveHalving { allocations = [(depth, budget)] }
        if method == .hyperband {
            // Pick the largest bracket family that can fund at least one final trial per bracket.
            var highest = depth
            while (1 << (highest + 1)) - 1 > budget { highest -= 1 }
            let weights = (0...highest).map { Double(1 << $0) / Double($0 + 1) }
            let total = weights.reduce(0,+)
            allocations = (0...highest).map { ($0, 1 << $0) }
            let spare = budget - allocations.reduce(0) { $0 + $1.size }
            for _ in 0..<spare {
                let index = allocations.indices.max { a, b in
                    weights[a] / total * Double(budget) - Double(allocations[a].size) <
                    weights[b] / total * Double(budget) - Double(allocations[b].size)
                } ?? 0
                allocations[index].size += 1
            }
            allocations.reverse()
        }
        return allocations.flatMap { depth, size in
            (0...depth).map { i in
                TuningRung(bracket: depth, survivors: size >> i, cases: maxCases >> (depth - i))
            }
        }
    }

    /// Baseline is free. Replaying the same ordered observations yields the same proposal.
    func suggest(baseline: RuntimeTuning, observations: [(RuntimeTuning, Double)]) -> RuntimeTuning? {
        guard space.isValid, (1...4096).contains(budget),
              (try? (baseline.sampling ?? SamplingPolicy()).validate(baseline)) != nil else { return nil }
        if let fixedPoint {
            guard method == .grid, budget == 1, observations.isEmpty,
                  let canonical = try? Self(comparing:fixedPoint,against:baseline,seed:seed),
                  canonical.fixedPoint == fixedPoint else { return nil }
            return fixedPoint
        }
        var seen = Set([Self.key(baseline)])
        for (row, _) in observations { seen.insert(Self.key(row)) }
        let offset = seen.count - 1
        guard offset < budget else { return nil }
        let history = observations.filter { $0.1.isFinite }
        let points = history.map { space.encode($0.0) }
        let scores = history.map { $0.1 }
        let ranked = scores.indices.sorted { scores[$0] > scores[$1] }
        let best = ranked.first.map { points[$0] } ?? space.encode(baseline)
        var rng = SearchRandom(state: seed &+ UInt64(offset) &* 0xd1342543de82ef95)
        let acquisition: (([Double]) -> Double)?
        switch method {
        case .bayesian where points.count >= 4:
            acquisition = GaussianSurrogate(points: points, scores: scores).confidence
        case .tpe where points.count >= 4:
            acquisition = densityRatio(ranked.map { points[$0] })
        default: acquisition = nil
        }
        var winner: (config: RuntimeTuning, score: Double)?
        var tested = 0
        let ablations = method == .ablation ? contrasts() : []
        let exhaustive = method == .grid || method == .ablation
        let start = exhaustive ? 0 : offset
        let end = method == .grid ? gridSize : (method == .ablation ? ablations.count : start + 256)
        guard start < end else { return nil }
        for index in start..<end {
            let point: [Double]
            switch method {
            case .ablation: point = ablations[index].point
            case .grid: point = grid(index)
            case .sobol, .successiveHalving, .hyperband: point = sobol(index)
            case .latinHypercube: point = latin(index)
            case .local:
                let width = 0.25 / sqrt(1 + Double(offset))
                point = best.map { $0 + width * rng.normal() }
            case .evolutionary where ranked.count >= 4:
                let n = max(2, ranked.count / 3)
                let a = points[ranked[Int(rng.unit() * Double(n))]]
                let b = points[ranked[Int(rng.unit() * Double(n))]]
                point = zip(a,b).map { x,y in
                    let parent = rng.unit() < 0.5 ? x : y
                    return rng.unit() < 0.25 ? parent + rng.normal() * 0.16 : parent
                }
            default:
                if acquisition == nil && method != .random { point = sobol(index) }
                else if acquisition != nil && !index.isMultiple(of: 2) { point = best.map { $0 + 0.17 * rng.normal() } }
                else { point = (0..<8).map { _ in rng.unit() } }
            }
            let axes = method == .ablation ? ablations[index].axes : nil
            guard let candidate = space.decode(point, baseline: baseline, axes: axes),
                  seen.insert(Self.key(candidate)).inserted else { continue }
            guard let acquisition else { return candidate }
            let score = acquisition(space.encode(candidate))
            if score.isFinite, score > (winner?.score ?? -.infinity) { winner = (candidate, score) }
            tested += 1
            if tested == 80 { break }
        }
        return winner?.config
    }

    // Ignore execution metadata and random seeds when detecting duplicate configurations.
    private static func key(_ tuning: RuntimeTuning) -> String {
        if tuning.temperature == 0 { return "greedy" }
        let policy = tuning.sampling ?? SamplingPolicy()
        let values = [tuning.temperature, tuning.topP, tuning.minP, tuning.repetition, Double(tuning.topK), policy.dryMultiplier]
        let numbers = values.map { String(Float($0).bitPattern) }.joined(separator:",")
        return numbers + ":" + policy.order.map(\.rawValue).joined(separator:",") + ":" + String(policy.adaptive)
    }

    private func contrasts() -> [(point: [Double], axes: Set<Int>)] {
        var result = [(point: [Double], axes: Set<Int>)]()
        for index in 0..<8 {
            let levels = index == 5 ? SamplingPolicy.orders.indices.map {
                (Double($0) + 0.5) / Double(SamplingPolicy.orders.count)
            } : [0.0,1.0]
            for level in levels {
                var point = Array(repeating: 0.0, count: 8)
                point[index] = level
                result.append((point, [index]))
            }
        }
        for (a,b) in [(0,2),(1,4),(3,7)] {
            for level in 0..<4 {
                var point = Array(repeating: 0.0, count: 8)
                point[a] = Double(level % 2)
                point[b] = Double(level / 2)
                result.append((point, [a,b]))
            }
        }
        return result
    }

    private var radices: [Int] {
        [3,3,3,3,3,space.varyOrder ? SamplingPolicy.orders.count : 1,space.varyAdaptive ? 2 : 1,space.varyDry ? 2 : 1]
    }
    private var gridSize: Int { radices.reduce(1,*) }

    private func grid(_ index: Int) -> [Double] {
        // Coprime stride spreads small budgets across axes before the full factorial is exhausted.
        var n = (index * 73 + Int(seed % UInt64(gridSize))) % gridSize
        return radices.enumerated().map { axis, count in
            let digit = n % count
            n /= count
            if axis == 5 { return (Double(digit) + 0.5) / Double(count) }
            return count == 1 ? 0.5 : Double(digit) / Double(count - 1)
        }
    }

    private func latin(_ index: Int) -> [Double] {
        (0..<8).map { axis in
            let cycle = index / budget
            var stream = SearchRandom(state: seed &+ UInt64(cycle * 8 + axis))
            var random = SearchRandom(state: stream.next())
            var labels = Array(0..<budget)
            for i in labels.indices.reversed() where i > 0 {
                labels.swapAt(i, Int(random.unit() * Double(i + 1)))
            }
            let position = index % budget
            for _ in 0..<position { _ = random.unit() }
            return (Double(labels[position]) + random.unit()) / Double(budget)
        }
    }

    private func sobol(_ index: Int) -> [Double] {
        let gray = UInt32(index ^ (index >> 1))
        var random = SearchRandom(state: seed)
        return Self.directions.map { row in
            var word = UInt32(truncatingIfNeeded: random.next())
            var bits = gray
            while bits != 0 {
                word ^= row[bits.trailingZeroBitCount]
                bits &= bits - 1
            }
            return Double(word) / 4_294_967_296.0
        }
    }

    private static let directions: [[UInt32]] = {
        // Binary primitive polynomial interior coefficients and initial odd numerators.
        let params: [(UInt32,[UInt32])] = [(0,[1]),(1,[1,3]),(1,[1,3,1]),(2,[1,1,1]),
                                           (1,[1,1,3,3]),(4,[1,3,5,13]),(2,[1,1,5,5,17])]
        var rows = [(0..<32).map { UInt32(1) << (31 - $0) }]
        for (a,m) in params {
            let s = m.count
            var v = m.enumerated().map { $0.element << (31 - $0.offset) }
            for j in s..<32 {
                var entry = v[j-s] ^ (v[j-s] >> s)
                for k in 1..<s where (a >> (s-1-k)) & 1 == 1 { entry ^= v[j-k] }
                v.append(entry)
            }
            rows.append(v)
        }
        return rows
    }()
}

private struct SearchRandom {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var x = state
        x = (x ^ (x >> 30)) &* 0xbf58476d1ce4e5b9
        x = (x ^ (x >> 27)) &* 0x94d049bb133111eb
        return x ^ (x >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / 9_007_199_254_740_992.0 }
    mutating func normal() -> Double {
        sqrt(-2 * log(max(1e-15, unit()))) * cos(2 * Double.pi * unit())
    }
}

// Maximise log l(x)/g(x) with one-dimensional Parzen mixtures. Use a categorical
// smoothed prior on order/adaptive, continuous kernels with a uniform prior elsewhere.
private func densityRatio(_ sorted: [[Double]]) -> ([Double]) -> Double {
    let split = max(1, sorted.count / 4)
    let good = sorted.prefix(split)
    let poor = sorted.dropFirst(split)
    func logDensity(_ point: [Double], _ data: ArraySlice<[Double]>) -> Double {
        let bandwidth = max(0.07, 0.25 * pow(Double(data.count), -0.2))
        var logP = 0.0
        for i in point.indices {
            if i == 7 {
                // DRY has a point mass at zero. Model activation first, then the
                // multiplier conditional on activation instead of smoothing across zero.
                let on = point[i] > 0.5
                let branch = data.filter { ($0[i] > 0.5) == on }
                logP += log((Double(branch.count) + 1) / Double(data.count + 2))
                if on {
                    var weight = 1.0
                    for sample in branch {
                        let z = (point[i] - sample[i]) * 2 / bandwidth
                        weight += exp(-0.5 * z * z) / (bandwidth * sqrt(2 * Double.pi))
                    }
                    logP += log(weight / Double(branch.count + 1))
                }
                continue
            }
            let classes = i == 5 ? SamplingPolicy.orders.count : (i == 6 ? 2 : 0)
            var weight = classes > 0 ? 1 / Double(classes) : 1
            for sample in data {
                if classes > 0 {
                    if point[i] == sample[i] { weight += 1 }
                } else {
                    let z = (point[i] - sample[i]) / bandwidth
                    weight += exp(-0.5 * z * z) / (bandwidth * sqrt(2 * Double.pi))
                }
            }
            logP += log(weight / Double(data.count + 1))
        }
        return logP
    }
    return { logDensity($0, good) - logDensity($0, poor) }
}

// Exact GP regression over a bounded recent window. Fixed kernel and diagonal
// noise make acquisition deterministic even with tied or repeated observations.
private struct GaussianSurrogate {
    private let data: [[Double]]
    private let lower: [[Double]]
    private let alpha: [Double]

    private static func kernel(_ x: [Double], _ y: [Double]) -> Double {
        var distance = 0.0
        for i in x.indices {
            if i == 5 || i == 6 { distance += x[i] == y[i] ? 0 : 0.20 }
            else { distance += (x[i] - y[i]) * (x[i] - y[i]) }
        }
        return exp(-distance / 0.72)
    }

    init(points: [[Double]], scores: [Double]) {
        data = Array(points.suffix(96))
        let count = data.count
        var y = Array(scores.suffix(count))
        let mean = y.reduce(0,+) / Double(count)
        let scale = max(1e-8,sqrt(y.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(count)))
        var l = Array(repeating: Array(repeating: 0.0, count: count), count: count)
        for i in 0..<count {
            for j in 0...i {
                var x = Self.kernel(data[i], data[j])
                for k in 0..<j { x -= l[i][k] * l[j][k] }
                l[i][j] = i == j ? sqrt(max(1e-8, x + 0.01)) : x / l[j][j]
            }
            y[i] = (y[i] - mean) / scale
            for j in 0..<i { y[i] -= l[i][j] * y[j] }
            y[i] /= l[i][i]
        }
        for i in y.indices.reversed() {
            for j in (i+1)..<count { y[i] -= l[j][i] * y[j] }
            y[i] /= l[i][i]
        }
        lower = l
        alpha = y
    }

    func confidence(_ x: [Double]) -> Double {
        var v = data.map { Self.kernel($0, x) }
        var mean = 0.0
        var variance = 1.0
        for i in v.indices {
            mean += alpha[i] * v[i]
            for j in 0..<i { v[i] -= lower[i][j] * v[j] }
            v[i] /= lower[i][i]
            variance -= v[i] * v[i]
        }
        return mean + 1.96 * sqrt(max(0,variance))
    }
}
