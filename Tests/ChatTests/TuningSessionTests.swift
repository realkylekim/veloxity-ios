import CryptoKit
import XCTest
@testable import Veloxity

final class TuningSessionTests: XCTestCase {
    private let fixture = LocalModel(repo:"test/sample",revision:"unit",file:"sample-Q3_K_M.gguf",
        digest:UUID().uuidString,size:100,architecture:"llama",license:"mit",context:4096)

    // Each test uses a fresh digest, independent of the installed model library.
    private var fixtureDirectory: URL {
        let key = SHA256.hash(data:Data(fixture.digest.utf8)).map { String(format:"%02x",$0) }.joined()
        return URL.applicationSupportDirectory.appending(path:"InferenceLab/\(key)",directoryHint:.isDirectory)
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath:fixtureDirectory.path) {
            try FileManager.default.removeItem(at:fixtureDirectory)
        }
        try super.tearDownWithError()
    }

    private func study(_ task:TuningTask = .math, method:TuningMethod = .random, budget:Int = 2) -> TuningExperiment {
        TuningExperiment(model:fixture,task:task,baseline:.init(),search:.init(method:method,budget:budget,seed:42),
                         seconds:120,tokens:4096,trace:false)
    }

    private func trial(_ request:TuningExperiment.Request, in experiment:TuningExperiment, output:String? = nil) -> TuningRecord {
        var config = experiment.candidates[request.candidate]
        config.seed = request.seed
        let answer = output ?? request.example.expected ?? "Response \(request.candidate)"
        let run = LocalRun(seconds:0.1,speed:10,tokens:2,context:512,thermal:"nominal",date:experiment.created)
        return TuningRecord(id:UUID(),candidate:request.candidate,example:request.example,seed:request.seed,
                            tuning:config,output:answer,run:run,score:request.example.evaluate(answer,truncated:false))
    }

    func testIncompleteCannotDeploy() throws {
        var e = TuningExperiment(model:fixture,task:.math,baseline:RuntimeTuning(),
            search:.init(method:.hyperband,budget:7,seed:9),seconds:100,tokens:2048,trace:false)
        let request = try XCTUnwrap(e.next())
        XCTAssertEqual(request.example.split,.search)
        XCTAssertEqual(request.candidate,0)
        e.status = .running
        try TuningRegistry.save(e)
        var restored = try TuningRegistry.load(e.id,model:fixture)
        XCTAssertEqual(restored.status,.paused)
        XCTAssertEqual(restored.stopReason,"interrupted")
        XCTAssertEqual(restored.interruptions?.last?.cause,.interrupted)
        XCTAssertEqual(restored.interruptions?.last?.completed,0)
        let retry = try XCTUnwrap(restored.next())
        XCTAssertEqual(request.example.id,retry.example.id)
        XCTAssertEqual(request.seed,retry.seed)
        XCTAssertFalse(TuningProfiles.canPromote(restored,model:fixture,candidate:0))
    }

    func testInterruptedHalvingResumesAtFirstUncommittedCase() throws {
        var e = study(method:.successiveHalving,budget:4)
        let count = TuningDataset.cases.filter { $0.task == e.task && $0.split == .search }.count
        let first = try XCTUnwrap(e.search.schedule(maxCases:count).first)
        e.status = .running
        // Commit the entire first rung and one new observation for the first survivor.
        for _ in 0..<(count + first.survivors * first.cases + 1) {
            let request = try XCTUnwrap(e.next())
            let row = trial(request,in:e)
            e.records.append(row)
        }
        XCTAssertEqual(e.rung,1)
        let pending = try XCTUnwrap(e.next())
        try TuningRegistry.save(e)
        var duplicated = e
        duplicated.records.append(trial(.init(candidate:0,example:e.records[0].example,seed:e.records[0].seed),in:e))
        XCTAssertThrowsError(try TuningRegistry.save(duplicated))
        let orphan = trial(pending,in:e)
        try JSONEncoder().encode(orphan).write(to:fixtureDirectory.appendingPathComponent(orphan.id.uuidString+".trial"))
        XCTAssertEqual(TuningRegistry.history(fixture),[e.id])
        var restored = try TuningRegistry.load(e.id,model:fixture)
        XCTAssertEqual(restored.status,.paused)
        XCTAssertEqual(restored.stopReason,"interrupted")
        XCTAssertEqual(restored.interruptions?.last?.cause,.interrupted)
        XCTAssertEqual(restored.interruptions?.last?.completed,e.records.count)
        XCTAssertEqual(restored.records.map(\.id),e.records.map(\.id))
        XCTAssertEqual(restored.pool,e.pool)
        XCTAssertEqual(restored.candidates,e.candidates)
        let retry = try XCTUnwrap(restored.next())
        XCTAssertEqual(retry.candidate,pending.candidate)
        XCTAssertEqual(retry.example.id,pending.example.id)
        XCTAssertEqual(retry.seed,pending.seed)
    }

    func testRegistryRejectsChangedTrialEvenWhenJSONStillDecodes() throws {
        var e = study()
        let request = try XCTUnwrap(e.next())
        let row = trial(request,in:e)
        e.records = [row]
        try TuningRegistry.save(e)
        let url = fixtureDirectory.appendingPathComponent(row.id.uuidString+".trial")
        var bytes = try Data(contentsOf:url)
        bytes.append(0x20)
        XCTAssertEqual(try JSONDecoder().decode(TuningRecord.self,from:bytes).id,row.id)
        try bytes.write(to:url,options:.atomic)
        XCTAssertThrowsError(try TuningRegistry.load(e.id,model:fixture)) {
            XCTAssertEqual(($0 as? CocoaError)?.code,.fileReadCorruptFile)
        }
    }

    func testRegistryRejectsTruncationReorderingAndMismatchedRevision() throws {
        var e = study()
        for _ in 0..<2 {
            let request = try XCTUnwrap(e.next())
            let row = trial(request,in:e)
            e.records.append(row)
        }
        try TuningRegistry.save(e)
        var stale = e
        stale.records.removeLast()
        XCTAssertThrowsError(try TuningRegistry.save(stale))
        stale.records = e.records.reversed()
        XCTAssertThrowsError(try TuningRegistry.save(stale))
        let other = LocalModel(repo:fixture.repo,revision:"other",file:fixture.file,digest:fixture.digest,
                               size:fixture.size,architecture:fixture.architecture,license:fixture.license,context:fixture.context)
        XCTAssertThrowsError(try TuningRegistry.load(e.id,model:other))
        XCTAssertEqual(try TuningRegistry.load(e.id,model:fixture).records.map(\.id),e.records.map(\.id))
    }

    func testRejectedCandidatesFinishWithoutHeldOutRequestsOrPromotion() throws {
        var e = study()
        let prompts = TuningDataset.cases.filter { $0.task == e.task && $0.split == .search }
        for _ in 0..<(prompts.count * (e.search.budget + 1)) {
            let request = try XCTUnwrap(e.next())
            XCTAssertEqual(request.example.split,.search)
            let row = trial(request,in:e,output:request.candidate == 0 ? nil : "")
            e.records.append(row)
        }
        XCTAssertNil(e.next())
        XCTAssertEqual(e.status,.completed)
        XCTAssertEqual(e.stopReason,"noEligible")
        XCTAssertNil(e.finalist)
        XCTAssertEqual(e.finished,[1,2])
        XCTAssertFalse(TuningProfiles.canPromote(e,model:fixture,candidate:1))
        try TuningRegistry.save(e)
        let committed = e.records.count
        var fresh = study()
        let extra = trial(try XCTUnwrap(fresh.next()),in:e)
        e.records.append(extra)
        XCTAssertThrowsError(try TuningRegistry.save(e))
        XCTAssertEqual(try TuningRegistry.load(e.id,model:fixture).records.count,committed)
    }

    func testGuidedSearchWaitsForAllBlindedVotesBeforeProposingAgain() throws {
        for method in [TuningMethod.bayesian,.tpe,.local,.evolutionary] {
            var e = study(.companion,method:method)
            let prompts = TuningDataset.cases.filter { $0.task == e.task && $0.split == .search }
            for _ in 0..<(prompts.count * 2) {
                let request = try XCTUnwrap(e.next())
                let row = trial(request,in:e)
                e.records.append(row)
            }
            XCTAssertNil(e.next(),method.rawValue)
            XCTAssertEqual(e.status,.paused)
            XCTAssertEqual(e.stopReason,"review")
            let pairs = TuningAnalysis.blind(e.records,candidate:1,reviewer:"panel",salt:e.salt)
            XCTAssertGreaterThan(pairs.count,1)
            e.votes = pairs.dropLast().map { $0.vote(.tie) }
            try TuningRegistry.save(e)
            var restored = try TuningRegistry.load(e.id,model:fixture)
            XCTAssertEqual(restored.salt,e.salt)
            XCTAssertEqual(restored.votes.map(\.id),e.votes.map(\.id))
            XCTAssertNil(restored.next(),method.rawValue)
            XCTAssertEqual(restored.candidates.count,2)
            XCTAssertNil(restored.finalist)
            restored.votes.append(try XCTUnwrap(pairs.last).vote(.tie))
            restored.status = .running
            restored.stopReason = nil
            let next = try XCTUnwrap(restored.next(),method.rawValue)
            XCTAssertEqual(next.candidate,2)
            XCTAssertEqual(next.example.split,.search)
        }
    }

    func testPairedEvaluationAlternatesArmsAcrossExamplesAndSeeds() throws {
        var e = study()
        let corpus = TuningDataset.cases.filter { $0.task == e.task }
        let prompts = corpus.filter { $0.split == .search }
        for _ in 0..<(prompts.count * (e.search.budget + 1)) {
            let request = try XCTUnwrap(e.next())
            XCTAssertEqual(request.example.split,.search)
            let row = trial(request,in:e,output:request.candidate == 1 ? "-999999" : nil)
            e.records.append(row)
        }
        for split in [TuningSplit.validation,.heldOut,.regression] {
            for (index,example) in corpus.filter({ $0.split == split }).enumerated() {
                for (repeatIndex,seed) in e.seeds.enumerated() {
                    var arms = [Int]()
                    for _ in 0..<2 {
                        let request = try XCTUnwrap(e.next())
                        XCTAssertEqual(request.example.id,example.id)
                        XCTAssertEqual(request.seed,seed)
                        arms.append(request.candidate)
                        let row = trial(request,in:e,output:request.candidate == 2 ? "-999999" : nil)
                        e.records.append(row)
                    }
                    XCTAssertEqual(arms,(index + repeatIndex).isMultiple(of:2) ? [0,2] : [2,0])
                }
            }
        }
        XCTAssertNil(e.next())
        XCTAssertEqual(e.status,.completed)
        XCTAssertEqual(e.finalist,2)
    }

    private func target(_ digest:String) throws -> (LocalModel,URL) {
        if let model = LocalModel.installed.first(where:{ $0.digest == digest }) {
            return (model,model.url)
        }
        let url = URL.cachesDirectory.appendingPathComponent(digest+".gguf")
        let model = try JSONDecoder().decode(LocalModel.self,from:Data(contentsOf:url.appendingPathExtension("json")))
        XCTAssertEqual(model.digest,digest)
        return (model,url)
    }

    @MainActor
    func testOfflineSearch() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let digest = env["TUNING_TARGET"] else { throw XCTSkip("Set TUNING_TARGET to a verified GGUF digest.") }
        let (model,url) = try target(digest)
        let previous = RuntimeTuning.load(model)
        let history = model.generationHistory.map(\.date)
        let method = TuningMethod(rawValue:env["TUNING_METHOD"] ?? "tpe") ?? .tpe
        let budget = Int(env["TUNING_COUNT"] ?? "5") ?? 5
        let task = try XCTUnwrap(TuningTask(rawValue:env["TUNING_TASK"] ?? "math"))
        let session = TuningSession(reference:model,file:url)
        var search = TuningSearch(method:method,budget:budget,seed:42)
        var settings = RuntimeTuning()
        settings.context = 2048
        settings.gpuLayers = 0
        settings.batch = 256
        settings.maxOutput = 512
        if let raw = env["TUNING_EOS"] {
            var comparison = settings
            var policy = SamplingPolicy()
            policy.eosBias = try XCTUnwrap(Double(raw))
            comparison.sampling = policy
            search = try TuningSearch(comparing:comparison,against:settings,seed:42)
        }
        let prior = try env["TUNING_RESUME"].map { try XCTUnwrap(UUID(uuidString:$0)) }
        if let prior {
            session.load(prior)
            session.resume(seconds:600,tokens:32_768)
        } else {
            session.start(tuning:settings,task:task,search:search,seconds:600,tokens:32_768,trace:false)
        }
        while session.running { try await Task.sleep(for:.milliseconds(250)) }
        let e = try XCTUnwrap(session.experiment)
        let stored = try TuningRegistry.load(e.id,model:model)
        XCTAssertEqual(stored.records.map(\.id),e.records.map(\.id))
        XCTAssertEqual(RuntimeTuning.load(model),previous)
        XCTAssertEqual(model.generationHistory.map(\.date),history)
        let exports = try session.export()
        for url in exports {
            let copy = URL.cachesDirectory.appendingPathComponent(e.id.uuidString+"-"+url.lastPathComponent)
            try Data(contentsOf:url).write(to:copy,options:.atomic)
        }
        let rows = e.records.filter { $0.example.split == .search }
        struct Effects: Codable {
            let sensitivity, interaction: [TuningEffect]
            let pareto: [Int]
        }
        let effects = Effects(sensitivity:TuningAnalysis.sensitivity(rows),
                              interaction:TuningAnalysis.interactions(rows),
                              pareto:TuningAnalysis.frontier(rows).sorted())
        let output = URL.cachesDirectory.appendingPathComponent(e.id.uuidString+"-effects.json")
        try JSONEncoder().encode(effects).write(to:output,options:.atomic)
        print("Experiment \(e.id) \(e.status) \(e.stopReason ?? "") rows=\(e.records.count) errors=\(e.failures)")
        if e.status == .completed && e.stopReason == "noEligible" {
            XCTAssertNil(e.finalist)
            XCTAssertTrue(e.records.allSatisfy { $0.example.split == .search })
        } else if !task.objective, e.status == .paused && e.stopReason == "review" {
            XCTAssertNil(e.finalist)
            XCTAssertFalse(e.records.isEmpty)
        } else {
            XCTAssertEqual(e.status,.completed,"\(e.stopReason ?? "") \(e.failures)")
            XCTAssertNotNil(e.finalist)
            XCTAssertEqual(Set(e.records.map(\.example.split)),Set(TuningSplit.allCases))
        }
    }

    func testPairedTrace() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let first = env["TUNING_TARGET"], let second = env["TUNING_SOURCE"] else {
            throw XCTSkip("Set TUNING_TARGET and TUNING_SOURCE to the derived and parent SHA-256.")
        }
        let (q3,a) = try target(first)
        let (q4,b) = try target(second)
        guard q3.repo == q4.repo, q3.revision == q4.revision, q3.file.contains(second),
              q3.quant == "Q3_K_M", q4.quant == "Q4_K_M" else { return XCTFail("Unmatched sources") }
        var all = [[TuningRecord]]()
        for (model,url) in [(q3,a),(q4,b)] {
            try model.verify(url)
            var rows = [TuningRecord]()
            var tuning = RuntimeTuning()
            tuning.seed = 42
            tuning.gpuLayers = 0
            tuning.batch = 256
            tuning.context = 2048
            for example in TuningDataset.cases where example.split == .search && example.task == .math {
                let (answer,run) = try await LocalEngine.shared.generate(url:url,instruction:example.instruction,
                    history:example.history,prompt:example.prompt,limit:example.limit,
                    thinking:["qwen3","qwen35"].contains(model.architecture) ? false : nil,
                    tuning:tuning,lab:true,trace:true) { _ in }
                rows.append(.init(id:UUID(),candidate:0,example:example,seed:tuning.seed,tuning:tuning,output:answer,
                                 run:run,score:example.evaluate(answer,truncated:run.truncated == true)))
            }
            await LocalEngine.shared.releaseWeights()
            all.append(rows)
        }
        let fingerprints = Set(try all.flatMap { $0 }.map { try XCTUnwrap($0.run.tokenizerFingerprint) })
        XCTAssertEqual(fingerprints.count,1)
        let comparison = try XCTUnwrap(TuningAnalysis.quantization(all[0],reference:all[1],provenanceVerified:fingerprints.count == 1))
        let result = URL.cachesDirectory.appendingPathComponent("quantization-"+first)
        try JSONEncoder().encode(comparison).write(to:result.appendingPathExtension("json"),options:.atomic)
        try JSONEncoder().encode(all).write(to:result.appendingPathExtension("traces.json"),options:.atomic)
        print("Quantization \(comparison)")
    }
}
