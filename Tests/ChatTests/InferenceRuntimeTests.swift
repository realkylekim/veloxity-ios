import XCTest
import CryptoKit
@testable import Veloxity

final class InferenceRuntimeTests: XCTestCase {
    /// Opt in by installing the measured checkpoint. No conversation data, downloads or model selection UI.
    func testPairedFourB() async throws {
        try await paired(digest: "1f4fc7260a536f3fbbb9bf23fe85f6fe7e544b7a858bedb6fc7f7000e7622b81", rounds: 4)
    }
    func testTwentyTurns() async throws {
        try await paired(digest: "2e8040ceae7815abe0dcb3540b9995eaa1fa0d2ca9e797d0a635ae4433c68c2d", rounds: 20)
    }

    private func paired(digest: String, rounds: Int) async throws {
        guard let m = LocalModel.installed.first(where: { $0.verified && $0.digest == digest }) else {
            throw XCTSkip("Requires the verified local \(digest) benchmark model")
        }
        let defaults = UserDefaults.standard
        let keys = ["local.selected", "independentLocalMode", CustomProvider.selection, "tuning."+digest, "bench."+digest, "generations."+digest, "kvShape."+digest]
        let old = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys,old) { defaults.set(value, forKey:key) } }
        defaults.removeObject(forKey: CustomProvider.selection)
        defaults.set(true, forKey: "independentLocalMode")
        defaults.set(digest, forKey: "local.selected")
        await LocalEngine.shared.releaseWeights()
        var settings = RuntimeTuning()
        settings.context = 4096
        settings.batch = 256
        settings.seed = 42
        settings.gpuLayers = 128
        var history = [String]()
        let rules = "You copy text exactly.\n" + String(repeating: "Use the requested language. Keep the punctuation.\n", count: 18)
        for turn in 0..<rounds {
            let prompt = "Line \(turn). Copy exactly: The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog."
            let (answer, run) = try await LocalEngine.shared.generate(url:m.url, instruction:rules,history:history,prompt:prompt,limit:m.architecture == "qwen35" ? 160 : 32,thinking:m.architecture == "qwen35" ? true : nil,greedy:true,tuning:settings,conversation:"synthetic-benchmark") { _ in }
            let sig = SHA256.hash(data: Data(answer.utf8)).prefix(8).map { String(format:"%02x",$0) }.joined()
            print("VXPAIR \(digest.prefix(8)) \(turn) \(run.engine ?? "-") \(run.context) \(run.promptTokens ?? -1) \(run.storageMetrics?.prefixTokens ?? -1) \(run.tokens) \(run.seconds) \(run.prefillSeconds ?? -1) \(run.speed ?? -1) \(run.peakBytes ?? -1) \(run.thermalStart ?? "-") \(run.thermal) \(sig)")
            history.append(contentsOf:["User: "+prompt,"Assistant: "+answer])
            XCTAssertFalse(answer.isEmpty)
        }
        await LocalEngine.shared.releaseWeights()
    }
}

extension InferenceRuntimeTests {
    func testTwoBranchRadix() {
        var tree = PrefixRadix()
        tree.commit([1,2,3,4],checkpoint:[1,2,8,9,0])
        for new: [Int32] in [[],[1],[1,2],[1,9],[1,2,3],[1,2,8,9],[1,2,3,4,5],[1,2,8,9,0]] {
            let lengths = tree.matches(new)
            XCTAssertEqual(lengths.live,PrefixRadix.prefix(new,tree.live))
            XCTAssertEqual(lengths.alternate,PrefixRadix.prefix(new,tree.alternate))
        }
    }

    func testLookupIsBoundedAndBacksOff() {
        var lookup = PromptLookup(prompt:Array(1...20),maximum:4)
        for _ in 0..<3 {
            for t: Int32 in 1...3 { _ = lookup.observe(t,room:10,propose:false) }
            XCTAssertFalse(lookup.observe(4,room:10,propose:true).isEmpty)
            lookup.reject()
        }
        XCTAssertTrue(lookup.disabled)
        XCTAssertEqual(lookup.batches,3)
        XCTAssertTrue(lookup.observe(5,room:0,propose:true).isEmpty)
    }

    private func exercise(_ body: (LocalModel,RuntimeTuning) async throws -> Void) async throws {
        guard let m = LocalModel.installed.first(where: { $0.verified && $0.digest.hasPrefix("2e8040ceae7815ab") })
        else { throw XCTSkip("Install the verified SmolLM2 benchmark GGUF") }
        let defaults = UserDefaults.standard
        let keys = [CustomProvider.selection,"local.selected","independentLocalMode","inference.backend."+m.digest,"generations."+m.digest,"kvShape."+m.digest]
        let old = keys.map { defaults.object(forKey:$0) }
        defer { for (key, value) in zip(keys,old) { defaults.set(value,forKey:key) } }
        defaults.removeObject(forKey: CustomProvider.selection)
        defaults.set(true,forKey:"independentLocalMode")
        defaults.set(m.digest,forKey:"local.selected")
        InferenceBackend.cpu.select(m.digest)
        await LocalEngine.shared.releaseWeights()
        var settings = RuntimeTuning()
        settings.context = 4096
        settings.seed = 42
        do { try await body(m,settings) } catch { await LocalEngine.shared.releaseWeights(); throw error }
        await LocalEngine.shared.releaseWeights()
    }

    func testRealLookupSamplerRollbackIsolationAndCancellation() async throws {
        try await exercise { m, base in
            let question = "Copy exactly: The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog."
            func ask(_ scope:String?, _ tune:RuntimeTuning, _ prompt:String, greedy:Bool = true) async throws -> (String,LocalRun) {
                try await LocalEngine.shared.generate(url:m.url,instruction:"You copy text exactly.",history:[],prompt:prompt,limit:40,
                    greedy:greedy,tuning:tune,conversation:scope) { _ in }
            }
            let plain = try await ask(nil,base,question)
            var tuned = base
            tuned.lookupEnabled = true
            let copied = try await ask("a",tuned,question)
            let hit = try XCTUnwrap(copied.1.measurement)
            print("VXVERIFY",hit.proposed,hit.accepted,hit.verificationBatches,hit.rollbacks,hit.decodeBatches)
            XCTAssertGreaterThan(hit.accepted,0)
            XCTAssertEqual(copied.0,plain.0)
            let edited = try await ask("a",tuned,question.replacingOccurrences(of:"dog",with:"cat"))
            let fresh = try await ask("b",tuned,question.replacingOccurrences(of:"dog",with:"cat"))
            XCTAssertGreaterThan(edited.1.storageMetrics?.prefixTokens ?? 0,0)
            XCTAssertEqual(edited.0,fresh.0)
            XCTAssertEqual(fresh.1.storageMetrics?.prefixTokens,0)
            let ephemeral = try await ask(nil,tuned,question)
            XCTAssertEqual(ephemeral.1.storageMetrics?.prefixTokens,0)
            var grammar = SamplingPolicy()
            grammar.grammar = #"root ::= "The quick brown fox jumps over the lazy cat.""#
            tuned.sampling = grammar
            let constrained = try await ask("a",tuned,question,greedy:false)
            XCTAssertEqual(constrained.0,"The quick brown fox jumps over the lazy cat.")
            XCTAssertGreaterThan(hit.rollbacks,0,"Repeated prose must exercise rejection. Grammar can choose a different token segmentation.")
            tuned.lookupEnabled = false
            let reference = try await ask(nil,tuned,question,greedy:false)
            XCTAssertEqual(constrained.0,reference.0)
            let cancelled = Task {
                try await LocalEngine.shared.generate(url:m.url,instruction:"",history:[],prompt:question,limit:256,
                    greedy:true,tuning:base,conversation:"cancel") { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
            do { _ = try await cancelled.value; XCTFail("Cancellation must be propagated") } catch is CancellationError {}
            let retry = try await ask("cancel",base,question)
            XCTAssertEqual(retry.1.storageMetrics?.prefixTokens,0)
        }
    }

    func testBackendProjectionOnCPU() async throws {
        try await exercise { m, base in
            func answer(_ tune:RuntimeTuning, greedy:Bool) async throws -> (String,LocalRun) {
                try await LocalEngine.shared.generate(url:m.url,instruction:"Reply in English.",history:[],
                    prompt:"Name the capital of France.",limit:24,greedy:greedy,tuning:tune) { _ in }
            }
            let reference = try await answer(base,greedy:true)
            var tune = base
            tune.backendSampling = true
            let projected = try await answer(tune,greedy:true)
            XCTAssertEqual(projected.0,reference.0)
            XCTAssertTrue(projected.1.measurement?.backendSampler == true)
            let a = try await answer(tune,greedy:false)
            let b = try await answer(tune,greedy:false)
            XCTAssertEqual(a.0,b.0)
        }
    }

    func testImportedCoreMLAndSwitch() async throws {
        let folder = URL.cachesDirectory.appending(path:"runtime-smoke.vxcoreml")
        guard FileManager.default.fileExists(atPath:folder.path) else { throw XCTSkip("Stage the converted 135M package in Caches for integration testing") }
        try await exercise { m, tune in
            guard CoreMLArtifact.installed(for:m.digest) == nil else { throw XCTSkip("Existing package retained") }
            _ = try await CoreMLArtifact.install(from:folder,for:m.digest)
            defer { try? CoreMLArtifact.remove(for:m.digest) }
            InferenceBackend.coreMLCPU.select(m.digest)
            func run(_ scope:String) async throws -> (String,LocalRun) {
                try await LocalEngine.shared.generate(url:m.url,instruction:"Answer in one word.",history:[],
                    prompt:"What is the capital of France?",limit:16,greedy:true,tuning:tune,conversation:scope) { _ in }
            }
            let first = try await run("x")
            XCTAssertEqual(first.1.measurement?.backend,.coreMLCPU, String(describing:first.1.measurement?.fallback))
            let warm = try await run("x")
            let isolated = try await run("y")
            XCTAssertEqual(first.0,warm.0)
            XCTAssertEqual(warm.0,isolated.0)
            XCTAssertGreaterThan(warm.1.storageMetrics?.prefixTokens ?? 0,0)
            XCTAssertEqual(isolated.1.storageMetrics?.prefixTokens,0)
            print("VXCOREML",first.1.measurement?.planned ?? "-",first.1.tokens,first.1.seconds,warm.1.seconds,warm.1.storageMetrics?.prefixTokens ?? 0)
            InferenceBackend.cpu.select(m.digest)
            let back = try await run("y")
            XCTAssertEqual(back.1.measurement?.backend,.cpu)
            XCTAssertEqual(back.1.storageMetrics?.prefixTokens,0)
        }
    }
}

extension InferenceRuntimeTests {
    func testCancelledWaiterDoesNotStealNextAdmission() async throws {
        let coordinator = InferenceCoordinator()
        try await coordinator.enter()
        let cancelled = Task { try await coordinator.enter() }
        await Task.yield()
        cancelled.cancel()
        do { try await cancelled.value; XCTFail("Queued admission ignored cancellation") }
        catch is CancellationError {}
        await coordinator.leave()
        try await coordinator.enter()
        await coordinator.leave()
    }

    func testFourBHybridLookup() async throws {
        guard let model = LocalModel.installed.first(where: { $0.verified && $0.digest.hasPrefix("1f4fc7260a536f3f") })
        else { throw XCTSkip("Requires the verified Qwen3.5 4B checkpoint") }
        let defaults = UserDefaults.standard
        let keys = ["independentLocalMode", "local.selected", CustomProvider.selection, "inference.backend."+model.digest, "generations."+model.digest, "kvShape."+model.digest]
        let old = keys.map { defaults.object(forKey:$0) }
        defer { for (key,value) in zip(keys,old) { defaults.set(value,forKey:key) } }
        defaults.removeObject(forKey:CustomProvider.selection)
        defaults.set(true,forKey:"independentLocalMode")
        defaults.set(model.digest,forKey:"local.selected")
        InferenceBackend.cpu.select(model.digest)
        await LocalEngine.shared.releaseWeights()
        func run(_ lookup:Bool) async throws -> (String,LocalRun) {
            var tuning = RuntimeTuning()
            tuning.context = 4096
            tuning.batch = 256
            tuning.seed = 42
            tuning.lookupEnabled = lookup
            let prompt = "Line 0. Copy exactly: The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog."
            return try await LocalEngine.shared.generate(url:model.url,instruction:"You copy text exactly.",history:[],prompt:prompt,
                limit:160,thinking:true,greedy:true,tuning:tuning,conversation:"synthetic-hybrid") { _ in }
        }
        do {
            let normal = try await run(false)
            let spec = try await run(true)
            var tool = RuntimeTuning()
            tool.context = 4096
            tool.batch = 256
            tool.seed = 42
            tool.lookupEnabled = true
            let control = try await LocalEngine.shared.generate(url:model.url,instruction:AgentSteps.sorting,history:[],
                prompt:"Message: Hello\nNeeds:",limit:4,stops:["\n"],thinking:false,greedy:true,tuning:tool,
                conversation:"synthetic-hybrid",auxiliary:true) { _ in }
            XCTAssertEqual(control.1.storageMetrics?.prefixTokens,0)
            let repeated = try await run(true)
            for result in [spec,repeated] {
                let m = try XCTUnwrap(result.1.measurement)
                print("VXHYBRID",m.proposed,m.accepted,m.verificationBatches,m.rollbacks,result.1.tokens,result.1.storageMetrics?.prefixTokens ?? -1)
                XCTAssertEqual(result.0,normal.0)
                XCTAssertEqual(result.1.tokens,normal.1.tokens)
            }
            XCTAssertGreaterThan(repeated.1.storageMetrics?.prefixTokens ?? 0,0)
            XCTAssertGreaterThan(spec.1.measurement?.accepted ?? 0,0)
        } catch {
            await LocalEngine.shared.releaseWeights()
            throw error
        }
        await LocalEngine.shared.releaseWeights()
    }
}

extension InferenceRuntimeTests {
    func testProfileHysteresisAndQualityGates() {
        let baseline = EnergyProfile.Arm(backend:.metal,joulesPerToken:1,tokensPerSecond:20,ttft:1,p95:2,
                                         loadSeconds:0.3,peakBytes:1_000_000,n:20,qualityPassed:true,measured:true,confidence:0.99)
        var candidate = baseline
        candidate.backend = .cpu
        candidate.joulesPerToken = 0.90
        func profile(_ item: EnergyProfile.Arm) -> EnergyProfile {
            EnergyProfile(digest:"",hardware:"",os:"",version:"",coreArtifact:nil,context:4096,batch:256,
                          promptMinBytes:1,promptMaxBytes:1000,requestedMicrobatch:nil,threads:2,gpuLayers:128,
                          thermalStart:0,lowPowerMode:false,quantized:false,contention:[],baseline:baseline,candidates:[item])
        }
        XCTAssertEqual(profile(candidate).winner(resident:nil),.cpu)
        XCTAssertEqual(profile(candidate).winner(resident:.cpu),.cpu)
        XCTAssertNil(profile(candidate).winner(resident:.metal))
        candidate.joulesPerToken = 0.65
        XCTAssertNil(profile(candidate).winner(resident:.metal))
        candidate.ttft = 0.6
        XCTAssertEqual(profile(candidate).winner(resident:.metal),.cpu)
        candidate.measured = false
        XCTAssertNil(profile(candidate).winner(resident:nil))
        candidate.measured = true
        candidate.qualityPassed = false
        XCTAssertNil(profile(candidate).winner(resident:nil))
        candidate.qualityPassed = true
        candidate.tokensPerSecond = 18
        XCTAssertNil(profile(candidate).winner(resident:nil))
    }
}
