import XCTest
@testable import Veloxity

final class SamplingTests: XCTestCase {
    func testLegacyTuningAndExplicitPolicyRoundTrip() throws {
        let old = RuntimeTuning()
        let data = try JSONEncoder().encode(old)
        XCTAssertNil(try JSONDecoder().decode(RuntimeTuning.self,from:data).sampling)
        var tuning = old
        var policy = SamplingPolicy()
        policy.frequency = 0.35
        policy.bias = [4:1.25, 7:-1]
        policy.stop = ["<end>"]
        policy.order = SamplingPolicy.orders[1]
        tuning.sampling = policy
        XCTAssertEqual(try JSONDecoder().decode(RuntimeTuning.self,from:JSONEncoder().encode(tuning)),tuning)
        XCTAssertEqual(SamplingPolicy.orders[0].filter { ![.dry,.typical,.xtc,.sigma].contains($0) },
                       [.topK,.topP,.minP,.penalties,.temperature])
    }

    func testChainValidationAndBackendIsolation() throws {
        let tuning = RuntimeTuning()
        var policy = SamplingPolicy()
        for order in SamplingPolicy.orders {
            policy.order = order
            policy.adaptive = true
            policy.dryMultiplier = 0.4
            try policy.validate(tuning)
        }
        policy.order.append(.topK)
        XCTAssertThrowsError(try policy.validate(tuning))
        policy.order = SamplingPolicy.orders[0]
        policy.grammar = "root ::= \"ok\""
        XCTAssertThrowsError(try policy.validate(tuning))
        policy.adaptive = false
        try policy.validate(tuning)
        policy.grammar = ""
        policy.mirostat = 2
        XCTAssertThrowsError(try policy.validate(tuning))
        policy.order = [.penalties,.dry,.temperature]
        try policy.validate(tuning)
        policy.frequency = .nan
        XCTAssertThrowsError(try policy.validate(tuning))
        XCTAssertTrue(SamplingBackend.llama.allowsSearch)
        XCTAssertFalse(SamplingBackend.llama.supports(.etaSampling))
        XCTAssertFalse(SamplingBackend.foundationModels.allowsSearch)
        XCTAssertFalse(SamplingBackend.remote.supports(.temperature))
    }

    func testAdaptiveBoundsHysteresisAndRecovery() {
        var control = SamplingFeedback()
        for token in [1,2,3,1,2,3] { control.accept(Int32(token)) }
        XCTAssertTrue(control.recurring)
        let initial = control.temperature(base:1,index:0,entropy:0.5,margin:0.3)
        XCTAssertGreaterThan(initial,1)
        for token in 4...80 { control.accept(Int32(token)) }
        XCTAssertFalse(control.recurring)
        for step in 1...7 {
            XCTAssertGreaterThan(control.temperature(base:1,index:step,entropy:0.95,margin:0.02),initial)
        }
        for step in 8...40 {
            let current = control.temperature(base:1,index:step,entropy:0.95,margin:0.02)
            XCTAssertTrue((0.88...1.12).contains(current))
        }
        XCTAssertEqual(control.temperature(base:1,index:41,entropy:.nan,margin:0.01),1)
    }
}

extension SamplingTests {
    /// Weights are deliberately not bundled. Exercise the real llama backend when
    /// the same public small-model fixture as WorkspaceTests is already present.
    func testNativeObserverParityAndGrammar() async throws {
        let digest = "2e8040ceae7815abe0dcb3540b9995eaa1fa0d2ca9e797d0a635ae4433c68c2d"
        let file = LocalModel.directory.appendingPathComponent(digest + ".gguf")
        try XCTSkipUnless(FileManager.default.fileExists(atPath:file.path), "Requires SmolLM2 135M Q4_K_M.")
        let engine = LocalEngine()
        func run(_ policy:SamplingPolicy?, trace:Bool = false) async throws -> (String,LocalRun) {
            var tuning = RuntimeTuning.preset(.efficiency)
            tuning.seed = 31
            tuning.sampling = policy
            return try await engine.generate(url:file,instruction:"Answer briefly.",history:[],
                prompt:"What is the capital of France?",limit:8,tuning:tuning,lab:true,trace:trace) { _ in }
        }
        do {
            let reference = try await run(nil)
            let observed = try await run(SamplingPolicy(),trace:true)
            XCTAssertEqual(observed.0,reference.0)
            XCTAssertEqual(observed.1.tokenizerFingerprint?.count,64)
            XCTAssertEqual(observed.1.tokenizerFingerprint,reference.1.tokenizerFingerprint)
            XCTAssertNil(reference.1.trace)
            let traces = try XCTUnwrap(observed.1.trace)
            let first = traces.filter { $0.tokenIndex == 0 }
            XCTAssertEqual(first.map(\.stage),["raw","topK","topP","minP","penalties","temperature","distribution"])
            XCTAssertEqual(first.first?.retainedMass ?? 0,1,accuracy:1e-6)
            XCTAssertTrue(first.allSatisfy { $0.count > 0 && $0.entropy.isFinite })
            XCTAssertLessThanOrEqual(first[1].count,40)
            XCTAssertNotNil(first.last?.logProbability)
            var adaptive = SamplingPolicy()
            adaptive.adaptive = true
            adaptive.dryMultiplier = 0.25
            let adjusted = try await run(adaptive)
            XCTAssertFalse(adjusted.0.isEmpty)
            var grammar = SamplingPolicy()
            grammar.grammar = "root ::= \"yes\""
            let constrained = try await run(grammar)
            XCTAssertEqual(constrained.0.trimmingCharacters(in:.whitespacesAndNewlines),"yes")
        } catch {
            await engine.releaseWeights()
            throw error
        }
        await engine.releaseWeights()
    }
}
