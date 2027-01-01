import XCTest
@testable import Veloxity

final class TuningAnalysisTests: XCTestCase {
    func testExactSignTestUsesExamplesAsIndependentUnits() throws {
        let repeats = Dictionary(uniqueKeysWithValues: (0..<8).map { (String($0), [1.0,1,1,1]) })
        let report = try XCTUnwrap(TuningAnalysis.paired(repeats, comparisons: 10))
        XCTAssertEqual(report.cases, 8)
        XCTAssertEqual(report.pairs, 32)
        XCTAssertEqual(report.pValue, 2.0 / 256, accuracy: 1e-10)
        XCTAssertEqual(report.adjustedP, 20.0 / 256, accuracy: 1e-10)
        XCTAssertFalse(report.significant)
        XCTAssertNil(report.effectSize)
        XCTAssertEqual(report.seedVariance, 0)
        let direct = try XCTUnwrap(TuningAnalysis.paired(repeats, comparisons: 1))
        XCTAssertGreaterThan(direct.lower, 0)
        XCTAssertTrue(direct.significant)
    }

    func testTiesAreExcludedOnlyFromSignTest() throws {
        let deltas = ["a":[0.5,-0.5], "b":[1], "c":[1], "d":[1], "e":[-1]]
        let x = try XCTUnwrap(TuningAnalysis.paired(deltas, comparisons: 1))
        XCTAssertEqual(x.mean, 0.4, accuracy: 1e-10)
        XCTAssertEqual(x.median, 1)
        XCTAssertEqual(x.ties, 1)
        XCTAssertEqual(x.winRate + x.tieRate + x.lossRate, 1, accuracy: 1e-10)
        XCTAssertEqual(x.pValue, 0.625, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(x.seedVariance), 0.5, accuracy: 1e-10)
        XCTAssertFalse(x.significant)
        XCTAssertEqual(TuningAnalysis.paired(["a":[0]], comparisons: 1)?.pValue, 1)
        XCTAssertNil(TuningAnalysis.paired(["a":[]], comparisons: 1))
        XCTAssertNil(TuningAnalysis.paired(["a":[1.1]], comparisons: 1))
        XCTAssertNil(TuningAnalysis.paired(["a":[.nan]], comparisons: 1))
        XCTAssertNil(TuningAnalysis.paired(["a":[1]], comparisons: 0))
    }

    func testQuantilesAndParetoTies() throws {
        let x = try XCTUnwrap(TuningAnalysis.summary(Array(0...100).map(Double.init).reversed()))
        XCTAssertEqual(x.median, 50)
        XCTAssertEqual(x.p95, 95)
        XCTAssertEqual(x.p99, 99)
        XCTAssertEqual(TuningAnalysis.nondominated([0:[1,2], 1:[2,1], 2:[1,1], 3:[2,1]]), [0,1,3])
        XCTAssertTrue(TuningAnalysis.nondominated([0:[1], 1:[1,2]]).isEmpty)
        XCTAssertNil(TuningAnalysis.summary([.infinity]))
    }

    private func row(_ candidate: Int, _ index: Int, _ score: Double?, latency: Double = 1,
                     rejected: Bool = false, temperature: Double = 0.7, minP: Double = 0.05) -> TuningRecord {
        var tuning = RuntimeTuning()
        tuning.temperature = temperature
        tuning.minP = minP
        let item = TuningCase(id:"m\(index)", task:.math, split:.search, language:"en",
            instruction:"Reply with a number", history:[], prompt:"1 + \(index)", limit:32,
            version:"1", source:"unit test", difficulty:1, expected:"\(index + 1)")
        let run = LocalRun(seconds:latency, speed:nil, tokens:1, context:512, thermal:"nominal", date:Date())
        return TuningRecord(id:UUID(), candidate:candidate, example:item, seed:1, tuning:tuning,
                            output:"\(candidate)", run:run,
                            score:TuningScore(value:score, rejected:rejected, dimensions:[:]))
    }

    func testIncompleteAndDuplicateCohortsDoNotEnterComparisons() throws {
        let baseline = [row(0,0,0.25),row(0,1,0.5)]
        let data = baseline + [row(1,0,1)]
        XCTAssertNil(TuningAnalysis.compare(data, candidate:1, split:.search, comparisons:1))
        XCTAssertEqual(TuningAnalysis.frontier(data),[0])
        XCTAssertEqual(TuningAnalysis.blind(data, candidate:1, reviewer:"a", salt:7).count,1)
        let complete = data + [row(1,1,1)]
        XCTAssertEqual(TuningAnalysis.frontier(complete),[1])
        XCTAssertNil(TuningAnalysis.compare(complete + [row(1,1,1)], candidate:1, split:.search, comparisons:1))
        XCTAssertNil(TuningAnalysis.compare(data + [row(1,1,nil)], candidate:1, split:.search, comparisons:1))
        let rejected = data + [row(1,1,1,rejected:true)]
        XCTAssertEqual(TuningAnalysis.frontier(rejected),[0])
        XCTAssertEqual(TuningAnalysis.compare(rejected, candidate:1, split:.search, comparisons:1)?.mean, 0.125)
        XCTAssertEqual(TuningAnalysis.frontier(baseline + [row(1,0,1,latency:2),row(1,1,1)]),[0,1])
    }

    func testBlindOrderCounterbalancesAndRejectsDuplicateVotes() throws {
        let records = (0..<10).flatMap { [row(0,$0,nil),row(1,$0,nil)] }
        let pairs = TuningAnalysis.blind(records, candidate:1, reviewer:"a", salt:1)
        XCTAssertEqual(pairs.filter { $0.left == "1" }.count,5)
        let replay = TuningAnalysis.blind(records.reversed(), candidate:1, reviewer:"a", salt:1)
        XCTAssertEqual(pairs.map(\.id),replay.map(\.id))
        let votes = pairs.map { $0.vote($0.left == "1" ? .left : .right) }
        let report = try XCTUnwrap(TuningAnalysis.compare(votes, candidate:1, comparisons:1))
        XCTAssertEqual(report.wins,10)
        XCTAssertNil(TuningAnalysis.compare(votes + votes, candidate:1, comparisons:1))
        let second = TuningAnalysis.blind(records, candidate:1, reviewer:"b", salt:1)
        let panel = votes + second.map { $0.vote($0.left == "0" ? .left : .right) }
        XCTAssertEqual(TuningAnalysis.compare(panel, candidate:1, comparisons:1)?.ties,10)
        XCTAssertNil(TuningAnalysis.compare(Array(panel.dropLast()), candidate:1, comparisons:1))
    }

    func testQuantizationNeedsLineageAndMatchingTraces() throws {
        func traced(_ probability:Double) -> TuningRecord {
            let r = row(0,0,1)
            var run = r.run
            run.trace = [SamplingTrace(tokenIndex:0,stage:"raw",count:100,entropy:1,
                topProbability:probability,retainedMass:1,margin:0.1,token:nil,logProbability:nil,
                temperature:0.7,top:[.init(id:4,probability:probability)])]
            return TuningRecord(id:r.id,candidate:0,example:r.example,seed:r.seed,tuning:r.tuning,
                                output:r.output,run:run,score:r.score)
        }
        let a = [traced(0.6)], b = [traced(0.7)]
        XCTAssertNil(TuningAnalysis.quantization(a,reference:b,provenanceVerified:false))
        XCTAssertNil(TuningAnalysis.quantization(a,reference:[row(0,0,1)],provenanceVerified:true))
        let result = try XCTUnwrap(TuningAnalysis.quantization(a,reference:b,provenanceVerified:true))
        XCTAssertEqual(result.meanTopProbabilityDelta,-0.1,accuracy:1e-10)
        XCTAssertGreaterThan(result.meanCollapsedJSD,0)
        XCTAssertEqual(TuningAnalysis.quantization(a,reference:a,provenanceVerified:true)?.meanCollapsedJSD,0)
    }

    func testTwoFactorEffectRequiresAllFourCells() throws {
        let data = [row(0,0,0.2), row(1,0,0.3,temperature:1), row(2,0,0.5,minP:0.1),
                    row(3,0,0.8,temperature:1,minP:0.1)]
        XCTAssertEqual(TuningAnalysis.surface(data).count,4)
        XCTAssertEqual(TuningAnalysis.sensitivity(data).count,2)
        XCTAssertEqual(try XCTUnwrap(TuningAnalysis.interactions(data).first?.delta), 0.2, accuracy:1e-10)
        XCTAssertTrue(TuningAnalysis.interactions(data.filter { $0.candidate != 2 }).isEmpty)
    }
}

extension TuningAnalysisTests {
    func testInsufficientIndependentCasesAreFlaggedBeforeSearch() {
        XCTAssertFalse(TuningAnalysis.sufficientForPromotion(task:.companion,comparisons:1))
        XCTAssertFalse(TuningAnalysis.sufficientForPromotion(task:.logic,comparisons:1))
        XCTAssertFalse(TuningAnalysis.sufficientForPromotion(task:.math,comparisons:11))
        XCTAssertTrue(TuningAnalysis.sufficientForPromotion(task:.math,comparisons:5))
    }
}
