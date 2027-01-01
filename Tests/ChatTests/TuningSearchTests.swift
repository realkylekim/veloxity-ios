import XCTest
@testable import Veloxity

final class TuningSearchTests: XCTestCase {
    private let base = RuntimeTuning()

    func testEachMethodResumesFromItsOrderedObservations() throws {
        for method in TuningMethod.allCases {
            let search = TuningSearch(method: method, budget: 9, seed: 271828)
            let restored = try JSONDecoder().decode(TuningSearch.self, from: JSONEncoder().encode(search))
            var history = [(base, 0.5)]
            for _ in 0..<search.budget {
                let proposed = try XCTUnwrap(search.suggest(baseline: base, observations: history), method.rawValue)
                XCTAssertEqual(proposed, restored.suggest(baseline: base, observations: history))
                XCTAssertFalse(history.contains { $0.0 == proposed })
                try XCTUnwrap(proposed.sampling).validate(proposed)
                history.append((proposed, 1.0 - abs(proposed.temperature - 0.65)))
            }
            XCTAssertNil(search.suggest(baseline: base, observations: history))
        }
    }

    func testSurrogatesUseScoresAfterWarmup() throws {
        var history = [(RuntimeTuning, Double)]()
        for i in 0..<8 {
            var row = base
            row.temperature = 0.31 + Double(i) * 0.12
            history.append((row, Double(i)))
        }
        for method in [TuningMethod.tpe,.bayesian] {
            var search = TuningSearch(method: method, budget: 16, seed: 42)
            search.space.topK = 40...40
            search.space.topP = 0.9...0.9
            search.space.minP = 0.05...0.05
            search.space.repetition = 1.08...1.08
            search.space.varyOrder = false
            search.space.varyAdaptive = false
            search.space.varyDry = false
            let right = try XCTUnwrap(search.suggest(baseline: base, observations: history))
            let left = try XCTUnwrap(search.suggest(baseline: base, observations: history.map { ($0.0,-$0.1) }))
            XCTAssertGreaterThan(right.temperature, left.temperature)
        }
    }

    func testAblationPreservesUntouchedValuesBitForBit() throws {
        var baseline = base
        baseline.temperature = 0.679
        baseline.minP = 0.0298373
        baseline.sampling = SamplingPolicy()
        baseline.sampling?.dryMultiplier = 0.31
        let search = TuningSearch(method: .ablation, budget: 64, seed: 4)
        var history = [(RuntimeTuning,Double)]()
        while let proposal = search.suggest(baseline: baseline, observations: history) {
            try XCTUnwrap(proposal.sampling).validate(proposal)
            history.append((proposal,1.0))
        }
        var low = baseline
        low.temperature = search.space.temperature.lowerBound
        XCTAssertEqual(history.first?.0,low)
        var high = baseline
        high.temperature = search.space.temperature.upperBound
        XCTAssertEqual(history.dropFirst().first?.0,high)
        low.minP = search.space.minP.upperBound
        XCTAssertTrue(history.contains { $0.0 == low })
        for (proposal,_) in history {
            let dry = try XCTUnwrap(proposal.sampling?.dryMultiplier)
            XCTAssertTrue([baseline.sampling?.dryMultiplier,0.0,1.0].contains(dry))
            XCTAssertTrue([baseline.temperature,search.space.temperature.lowerBound,search.space.temperature.upperBound].contains(proposal.temperature))
        }
    }

    func testMaskedStagesNeverLeakIntoAblationsOrOtherSearchMethods() throws {
        var baseline = base
        baseline.repetition = 1.0
        baseline.sampling = SamplingPolicy()
        baseline.sampling?.order = [.temperature]
        baseline.sampling?.grammar = "root ::= [a-z]+"
        for method in TuningMethod.allCases {
            var search = TuningSearch(method:method,budget:64,seed:4)
            search.space.temperature = 0.7...0.7
            XCTAssertNil(search.suggest(baseline:baseline,observations:[]), method.rawValue)
        }
    }

    func testStratifiedDesignsCoverFirstDimension() throws {
        for method in [TuningMethod.sobol, .latinHypercube] {
            var search = TuningSearch(method: method, budget: 16, seed: 301)
            search.space.temperature = 0.5...1.5
            var history = [(RuntimeTuning,Double)]()
            for _ in 0..<16 {
                let item = try XCTUnwrap(search.suggest(baseline: base, observations: history))
                history.append((item, 0))
            }
            XCTAssertEqual(history.map { Int(($0.0.temperature - 0.5) * 16) }.sorted(), Array(0..<16))
        }
    }

    func testGridDeduplicatesSeedsAndFrozenDimensions() throws {
        var search = TuningSearch(method: .grid, budget: 64, seed: 4)
        search.space.temperature = 0.7...0.7
        search.space.repetition = 1.08...1.08
        search.space.topP = 0.9...0.9
        search.space.minP = 0.05...0.05
        search.space.topK = 39...41
        search.space.varyOrder = false
        search.space.varyAdaptive = false
        search.space.varyDry = false
        var a = try XCTUnwrap(search.suggest(baseline: base, observations: []))
        a.seed = 42
        let b = try XCTUnwrap(search.suggest(baseline: base, observations: [(a,1.0)]))
        XCTAssertEqual(Set([a.topK,b.topK]),[39,41])
        XCTAssertNil(search.suggest(baseline: base, observations: [(a,1),(b,0)]))
        search.space.minP = 0...2
        XCTAssertNil(search.suggest(baseline: base, observations: []))
    }

    func testMirostatDoesNotReintroduceDisabledFilters() throws {
        var baseline = base
        var policy = SamplingPolicy()
        policy.order = [.temperature,.penalties,.dry]
        policy.mirostat = 2
        baseline.sampling = policy
        let search = TuningSearch(method: .random, budget: 5, seed: 4)
        let proposed = try XCTUnwrap(search.suggest(baseline: baseline, observations: []))
        XCTAssertEqual(proposed.topK, baseline.topK)
        XCTAssertEqual(proposed.minP, baseline.minP)
        XCTAssertEqual(proposed.topP, baseline.topP)
        XCTAssertEqual(proposed.sampling?.order, policy.order)
        XCTAssertEqual(proposed.sampling?.adaptive, false)
        XCTAssertNotEqual(proposed.temperature, baseline.temperature)
    }

    func testHalvingPreservesBudgetAndCompletesEachBracket() {
        for method in [TuningMethod.successiveHalving,.hyperband] {
            for budget in [0,1,2,3,10,23,128] {
                let search = TuningSearch(method: method, budget: budget, seed: 50)
                let brackets = Dictionary(grouping: search.schedule(maxCases: 13), by: \.bracket)
                XCTAssertEqual(brackets.values.reduce(0) { $0 + ($1.first?.survivors ?? 0) }, budget)
                XCTAssertTrue(search.schedule(maxCases: 0).isEmpty)
                if method == .hyperband && budget >= 3 { XCTAssertGreaterThan(brackets.count, 1) }
                for (_, rungs) in brackets {
                    XCTAssertEqual(rungs.last?.cases, 13)
                    XCTAssertTrue(rungs.allSatisfy { $0.survivors > 0 && $0.cases > 0 })
                    for (a,b) in zip(rungs,rungs.dropFirst()) {
                        XCTAssertEqual(a.survivors/2, b.survivors)
                        XCTAssertLessThan(a.cases, b.cases)
                    }
                }
            }
        }
    }
}

extension TuningSearchTests {
    func testPairedGridLocksComputeAndSupportsEOS() throws {
        var draft = base
        draft.threads = base.threads + 1
        draft.seed = 938
        draft.maxOutput = 512
        XCTAssertThrowsError(try TuningSearch(comparing:draft,against:base,seed:83))
        var policy = SamplingPolicy()
        policy.eosBias = 2
        draft.sampling = policy
        let plan = try TuningSearch(comparing:draft,against:base,seed:83)
        let point = try XCTUnwrap(plan.suggest(baseline:base,observations:[]))
        XCTAssertEqual(point.threads,base.threads)
        XCTAssertEqual(point.maxOutput,base.maxOutput)
        XCTAssertEqual(point.seed,base.seed)
        XCTAssertEqual(point.sampling?.eosBias,2)
        XCTAssertNil(plan.suggest(baseline:base,observations:[(point,1)]))
    }
}
