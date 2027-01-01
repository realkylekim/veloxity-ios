import XCTest
@testable import Veloxity

private extension XCTestCase {
    // A simulator may already have a selected GGUF or direct provider. Both
    // intentionally override the policy under test. Restore the exact prior
    // preferences without changing the selected weight file or credentials.
    func isolateHybridPolicy() {
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey:"inferencePolicy")
        let direct = defaults.string(forKey:CustomProvider.selection)
        let local = defaults.object(forKey:"independentLocalMode") as? Bool
        addTeardownBlock {
            let defaults = UserDefaults.standard
            defaults.set(previous,forKey:"inferencePolicy")
            defaults.set(direct,forKey:CustomProvider.selection)
            defaults.set(local,forKey:"independentLocalMode")
        }
        defaults.set(false,forKey:"independentLocalMode")
        defaults.removeObject(forKey:CustomProvider.selection)
        defaults.set("automatic",forKey:"inferencePolicy")
    }
}

final class HybridTests:XCTestCase {
    override func setUp() {
        super.setUp()
        isolateHybridPolicy()
    }
    func testFallback() {
        for status in [402,408,429,500,502,503,504] {
            XCTAssertTrue(HybridRuntime.shouldFallback(ChatFault(status:status,message:"")))
        }
        for status in [0,400,401,403,404,451] {
            XCTAssertFalse(HybridRuntime.shouldFallback(ChatFault(status:status,message:"")))
        }
        XCTAssertTrue(HybridRuntime.shouldFallback(URLError(.notConnectedToInternet)))
        XCTAssertFalse(HybridRuntime.shouldFallback(URLError(.cancelled)))
        XCTAssertFalse(HybridRuntime.shouldFallback(URLError(.serverCertificateUntrusted)))
    }
    func testPolicyAndPartialOutput() {
        let timeout = URLError(.timedOut)
        XCTAssertTrue(HybridRuntime.canRetry(.automatic,timeout,started:false))
        XCTAssertFalse(HybridRuntime.canRetry(.cloudOnly,timeout,started:false))
        XCTAssertFalse(HybridRuntime.canRetry(.automatic,timeout,started:true))
        XCTAssertFalse(HybridRuntime.canRetry(.automatic,CancellationError(),started:false))
    }
    func testNoPrivateTurnsInCloudBody() throws {
        let turns = [LocalTurn(role:"user",content:"safe"), LocalTurn(role:"user",content:"private prompt",deviceOnly:true),LocalTurn(role:"assistant",content:"private answer",deviceOnly:true),LocalTurn(role:"user",content:"next")]
        let request = try ChatAPI().chatRequest(turns,instruction:"",temporary:false,attachments:nil)
        let json = String(decoding:try XCTUnwrap(request.httpBody),as:UTF8.self)
        XCTAssertFalse(json.contains("private"))
        XCTAssertTrue(json.contains("safe"))
        XCTAssertThrowsError(try ChatAPI().chatRequest(Array(turns.prefix(2)),instruction:"",temporary:false,attachments:nil))
    }
}

private final class OfflineTransport:URLProtocol,@unchecked Sendable {
    static let lock=NSLock()
    static var calls=0
    override class func canInit(with request:URLRequest)->Bool { true }
    override class func canonicalRequest(for request:URLRequest)->URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.calls += 1 }
        client?.urlProtocol(self,didFailWithError:URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

@MainActor final class HybridIntegrationTests:XCTestCase {
    override func setUp() {
        super.setUp()
        isolateHybridPolicy()
    }

    private func transport()->ChatAPI {
        let config=URLSessionConfiguration.ephemeral
        config.protocolClasses=[OfflineTransport.self]
        OfflineTransport.lock.withLock { OfflineTransport.calls=0 }
        return ChatAPI(session:URLSession(configuration:config))
    }
    func testPolicyRemainsReachableInCloudOnlyDuringOutage() async throws {
        let before=IntelligencePolicy.current
        defer { IntelligencePolicy.current=before }
        IntelligencePolicy.current = .cloudOnly
        let workspace=NativeWorkspace(api:transport())
        workspace.loadViewIfNeeded()
        workspace.open(.settings)
        await workspace.requestTask?.value
        let row = try XCTUnwrap(workspace.rows.first { $0.title == L10n.string("Intelligence", table: .common) })
        row.action?()
        XCTAssertTrue(workspace.rows.contains { $0.title == L10n.string("Apple Intelligence", table: .common) && $0.action != nil })
        XCTAssertTrue(workspace.rows.contains { $0.title == L10n.string("Local models", table: .common) && $0.action != nil })
        XCTAssertEqual(IntelligencePolicy.current,.cloudOnly)
    }
    func testLocalIsolation() async throws {
        let before=IntelligencePolicy.current
        defer { IntelligencePolicy.current=before }
        IntelligencePolicy.current = .onDeviceOnly
        let api=transport()
        let id=try await HybridRuntime.archiveID(api)
        XCTAssertEqual(id,HybridRuntime.deviceSpace)
        for endpoint in ["plugins","plugins?kind=study","dots/runs","chat/completions","vision/completions","vault","chat/agents/say"] {
            XCTAssertThrowsError(try api.request(endpoint,method:"POST"))
        }
        let screens=["study","search","research","image"].map { PluginDesk(kind:$0,api:api) }
        screens.forEach { $0.loadViewIfNeeded() }
        try await Task.sleep(for:.milliseconds(300))
        XCTAssertEqual(OfflineTransport.lock.withLock { OfflineTransport.calls },0)
        let archive = ChatArchive.temporary(user:id)
        let thread = try archive.appending("Describe",files:[DraftFile(name:"brief.txt",mime:"text/plain",bytes:Data("sample".utf8))],to:nil)
        XCTAssertEqual(thread.turns.first?.deviceOnly,true)
        let input = try HybridRuntime.Input.make(thread.turns[0],archive.attachments,temporary:true)
        XCTAssertTrue(input.text.contains("sample"))
        XCTAssertThrowsError(try HybridRuntime.Input.make(thread.turns[0],archive.attachments,temporary:false))
    }
    func testPolicyWhenTransportFails() async throws {
        let before=IntelligencePolicy.current
        defer { IntelligencePolicy.current=before }
        IntelligencePolicy.current = .automatic
        let api=transport()
        let space = try await HybridRuntime.archiveID(api)
        XCTAssertEqual(space,HybridRuntime.deviceSpace)
        IntelligencePolicy.current = .cloudOnly
        do { _ = try await HybridRuntime.archiveID(api); XCTFail() }
        catch { XCTAssertEqual((error as? URLError)?.code,.notConnectedToInternet) }
        IntelligencePolicy.current = .onDeviceOnly
        let thread=LocalThread(title:"Test",turns:[LocalTurn(role:"user",content:"Hi")])
        let count=OfflineTransport.lock.withLock { OfflineTransport.calls }
        if !AppleModel.available {
            do {
                try await HybridRuntime.reply(api:api,thread:thread,instruction:"",temporary:true,source:nil,onLocal:{},snapshot:{_ in XCTFail()}) { _ in XCTFail() }
                XCTFail()
            } catch { XCTAssertEqual(error.localizedDescription,L10n.string(AppleModel.status, table: .common)) }
            XCTAssertEqual(count,OfflineTransport.lock.withLock { OfflineTransport.calls })
        }
    }
    func testOfflineFallbackWithRealModel() async throws {
        try XCTSkipUnless(AppleModel.available,AppleModel.status)
        let before=IntelligencePolicy.current
        defer { IntelligencePolicy.current=before }
        IntelligencePolicy.current = .automatic
        let api=transport()
        let thread=LocalThread(title:"Test",turns:[LocalTurn(role:"user",content:"What is the capital of France?")])
        var output="",local=false
        try await HybridRuntime.reply(api:api,thread:thread,instruction:"",temporary:true,source:nil,onLocal:{local=true},snapshot:{output=$0}) { _ in XCTFail("Cloud data received") }
        XCTAssertTrue(local)
        XCTAssertFalse(output.isEmpty)
        print("Offline local model response:",output.prefix(100))
        IntelligencePolicy.current = .cloudOnly
        do {
            try await HybridRuntime.reply(api:api,thread:thread,instruction:"",temporary:true,source:nil,onLocal:{XCTFail()},snapshot:{_ in XCTFail()}) { _ in }
            XCTFail("Cloud Only should report the outage")
        } catch { XCTAssertEqual((error as? URLError)?.code,.notConnectedToInternet) }
    }
}

extension HybridIntegrationTests {
    func testLocalEngineChoiceAndSkills() throws {
        let defaults = UserDefaults.standard
        let keys = ["independentLocalMode","inferencePolicy","local.selected"]
        let previous = keys.map { defaults.object(forKey:$0) }
        defer { for (key,value) in zip(keys,previous) { defaults.set(value,forKey:key) } }
        defaults.set(true,forKey:"independentLocalMode")
        defaults.set("missing",forKey:"local.selected")
        XCTAssertTrue(HybridRuntime.requiresDevice)
        XCTAssertFalse(HybridRuntime.ready)
        IntelligencePolicy.choose(.onDeviceOnly)
        XCTAssertFalse(LocalModel.enabled)
        XCTAssertNil(defaults.string(forKey:"local.selected"))
        XCTAssertEqual(HybridRuntime.ready,AppleModel.available)
        XCTAssertTrue(HybridRuntime.requiresDevice)
        XCTAssertThrowsError(try ChatAPI().request("chat/completions"))
        let entries = DeviceSkills.groups.flatMap { $0.entries }
        XCTAssertGreaterThanOrEqual(entries.count,40)
        XCTAssertEqual(Set(entries.map { $0.name }).count,entries.count)
        XCTAssertTrue(entries.allSatisfy { !$0.body.isEmpty })
    }
}

final class CustomProviderTests:XCTestCase {
    func testDirectArchiveNeverBuildsCloudBody() throws {
        let archive = ChatArchive.temporary(user:"direct-workspace-"+UUID().uuidString)
        let input = LocalTurn(role:"user",content:"test")
        XCTAssertThrowsError(try ChatAPI().chatRequest([input],instruction:"",temporary:true,attachments:archive.attachments))
    }
}

final class HubRankingTests: XCTestCase {
    private func device(_ state: ProcessInfo.ThermalState = .nominal) -> DeviceProfile {
        DeviceProfile(snapshot: MemorySnapshot(
            timestamp: Date(), physicalMemoryBytes: 12_000_000_000,
            availableHeadroomBytes: 6_000_000_000, physicalFootprintBytes: 300_000_000,
            virtualSizeBytes: 500_000_000, gpuRecommendedWorkingSetBytes: 6_000_000_000,
            gpuCurrentAllocatedBytes: 200_000_000, kernelPressure: .normal,
            thermalState: state, lowPowerMode: false))
    }

    private func model(_ family: String = "llama") -> LocalModel {
        LocalModel(repo: "studio/Llama-3-1B-Instruct", revision: String(repeating: "a", count: 40),
                   file: "llama-Q4_K_M.gguf", digest: UUID().uuidString, size: 650_000_000,
                   architecture: family, license: "mit", context: 4096)
    }

    private func repo(_ id: String, revision: String? = nil) throws -> HubRepository {
        var fields: [String: Any] = ["id": id, "tags": ["tool-use", "vision", "reasoning"]]
        fields["sha"] = revision
        return try JSONDecoder().decode(HubRepository.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    func testAuxiliaryGGUFDoesNotStandInForBaseWeights() throws {
        let files = [("MTP/mtp-model-Q4_0.gguf",1369590656),("model-Q4_0.gguf",16056478688),
                     ("model-Q4_0-00001-of-00003.gguf",4200000000),("tiny-Q4_K_M.gguf",300000000),
                     ("mmproj-F16.gguf",490000000)]
        let data:[String:Any] = [
            "id":"org/model-27B","sha":String(repeating:"a",count:40),
            "gguf":["architecture":"qwen35","total":27320697856] as [String:Any],
            "cardData":["license":"apache-2.0"],
            "siblings":files.enumerated().map { i, pair in
                ["rfilename":pair.0,"lfs":["size":pair.1,"sha256":String(repeating:String(i),count:64)]] as [String:Any]
            }
        ]
        let repo = try JSONDecoder().decode(HubRepository.self,from:JSONSerialization.data(withJSONObject:data))
        XCTAssertEqual(repo.variants.filter { !$0.adapter && $0.issue == nil }.map(\.size),[16056478688])
        XCTAssertEqual(repo.variants.filter(\.adapter).count,1)
        XCTAssertFalse(try XCTUnwrap(HubRanking(device:device(),installed:[]).rank([repo]).first).runnable)
    }

    func testHubAliasesPreferRunnableWeightsAndExcludeLoRA() throws {
        let files = ["model-Q4_K_L.gguf","model-Q4_K_M.gguf","lora-Q8_0.gguf","model.safetensors"]
        let object: [String:Any] = [
            "id":"example/model-35B", "sha":String(repeating:"a",count:40),
            "gguf":["architecture":"llama","total":26817024] as [String:Any],
            "cardData":["license":"mit"], "tags":["mlx"],
            "siblings":files.enumerated().map { i, file in
                ["rfilename":file,"lfs":["size":100,"sha256":String(repeating:i<2 ? "a":"b",count:64)]] as [String:Any]
            }
        ]
        let repo = try JSONDecoder().decode(HubRepository.self,from:JSONSerialization.data(withJSONObject:object))
        XCTAssertEqual(repo.variants.map(\.quant),["Q4_K_M"])
        XCTAssertEqual(repo.containers,["GGUF","Safetensors","MLX","LoRA"])
        XCTAssertNil(HubRanking(device:device(),installed:[]).rank([repo]).first?.parameterCount)
    }

    func testRankingSeparatesTemporaryPressureFromUnsupportedFiles() throws {
        let file = model()
        let enough = HubRanking(device: device(), storage: 5_000_000_000, installed: [])
        let tight = HubRanking(device: device(), storage: file.size + 256_000_000, installed: [])
        let warm = HubRanking(device: device(.serious), storage: 5_000_000_000, installed: [])
        XCTAssertTrue(enough.rating(file).fits)
        XCTAssertGreaterThan(try XCTUnwrap(enough.rating(file).estimate).kvBytes, 0)
        XCTAssertEqual(tight.rating(file).grade, .limited)
        XCTAssertEqual(warm.rating(file).grade, .limited)
        XCTAssertEqual(enough.rating(model("unsupported")).grade, .incompatible)
        XCTAssertNil(enough.rating(file).benchmark)
    }

    func testRankingDoesNotTransferMeasurementsBetweenDevicesOrRevisions() throws {
        let file = model(), profile = device()
        defer { file.clearRuntimeData() }
        let ranking = HubRanking(device: profile, storage: 4_000_000_000, installed: [file])
        var run = LocalRun(seconds: 0.3, speed: 18, tokens: 32, context: 4096, thermal: "Nominal",
                           date: Date(), machine: "other-machine")
        file.recordBenchmark(run)
        XCTAssertNil(ranking.rating(file).benchmark)
        run.machine = profile.hardware
        file.recordBenchmark(run)
        let matching = try repo(file.repo, revision: file.revision)
        let newer = try repo(file.repo, revision: String(repeating: "b", count: 40))
        let exact = try XCTUnwrap(ranking.rank([matching]).first)
        XCTAssertEqual(exact.rating.benchmark?.speed, 18)
        XCTAssertFalse(exact.rating.provisional)
        XCTAssertTrue(exact.visible(searching:false))
        let predicted = try XCTUnwrap(ranking.rank([newer]).first)
        XCTAssertTrue(predicted.rating.provisional)
        XCTAssertFalse(predicted.visible(searching:false))
        XCTAssertTrue(predicted.visible(searching:true))
        XCTAssertNil(predicted.rating.benchmark)
        XCTAssertNil(predicted.model)
        XCTAssertEqual(predicted.parameterCount, 1_000_000_000)
        XCTAssertTrue(predicted.focus.isSuperset(of: [.vision, .tools, .reasoning, .chat, .dots]))
    }

    func testRankingPreservesFamilyReleasesAndIndependentPublishers() throws {
        let ranking = HubRanking(device: device(), storage: 4_000_000_000, installed: [])
        let base = try repo("alpha/Llama-3-1B-Instruct")
        let child = try repo("beta/Llama-3-1B-Distilled")
        let next = try repo("alpha/Llama-4-1.5B-Instruct")
        let result = ranking.rank([base, child, base, next])
        let groups = HubRanking.groups(result)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.lead.id, result.first?.id)
        XCTAssertEqual(groups.first?.items.map(\.id), result.map(\.id))
        XCTAssertEqual(Set(result.map(\.id)), Set([base.id, child.id, next.id]))
        XCTAssertEqual(result.first(where: { $0.id == next.id })?.parameterCount, 1_500_000_000)
        let missing = try XCTUnwrap(ranking.rank([repo("other/Unknown")]).first)
        XCTAssertFalse(missing.rating.known)
        XCTAssertNil(missing.rating.estimate)
    }
}

final class ModelTransferTests: XCTestCase {
    func testRateExcludesResumedBytesAndShortIntervals() {
        var rate = ModelTransferRate()
        let start = ContinuousClock.now
        XCTAssertFalse(rate.sample(bytes: 500, at: start))
        XCTAssertFalse(rate.sample(bytes: 550, at: start + .milliseconds(750)))
        XCTAssertNil(rate.remainingSeconds(size: 1_000))
        XCTAssertTrue(rate.sample(bytes: 650, at: start + .milliseconds(1500)))
        XCTAssertEqual(rate.bytesPerSecond, 100)
        XCTAssertEqual(rate.remainingSeconds(size: 1_000), 3.5)
        XCTAssertNil(rate.remainingSeconds(size: 650))
    }

    func testRateRequiresFreshMonotonicProgress() {
        var rate = ModelTransferRate()
        let start = ContinuousClock.now
        XCTAssertFalse(rate.sample(bytes: 10, at: start))
        XCTAssertFalse(rate.sample(bytes: 10, at: start + .seconds(1)))
        XCTAssertTrue(rate.sample(bytes: 210, at: start + .seconds(2)))
        XCTAssertTrue(rate.sample(bytes: 0, at: start + .seconds(3)))
        XCTAssertNil(rate.bytesPerSecond)
        XCTAssertTrue(rate.sample(bytes: 50, at: start + .seconds(4)))
        XCTAssertEqual(rate.bytesPerSecond, 50)
        XCTAssertTrue(rate.sample(bytes: 100, at: start + .seconds(9)))
        XCTAssertNil(rate.bytesPerSecond)
        XCTAssertNil(rate.remainingSeconds(size: 1_000))
    }

    func testDownloadHistoryOnlyLinksPreviousMatchingInstallationsAndCapsStorage() throws {
        let suite = "ModelTransferTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func model(_ index: Int, file: String = "sample-Q4_0.gguf", repo: String = "studio/example") -> LocalModel {
            LocalModel(repo: repo, revision: String(format: "%040x", index), file: file,
                       digest: String(format: "%064x", index), size: 800, architecture: "llama",
                       license: "mit", context: 4096)
        }
        XCTAssertTrue(ModelDownloadReceipt.recent(in: defaults).isEmpty)
        ModelDownloadReceipt.record(model(1), installed: [model(2, file: "other.gguf"), model(3, repo: "other/example")], in: defaults)
        XCTAssertNil(ModelDownloadReceipt.recent(in: defaults).first?.previousDigest)
        ModelDownloadReceipt.record(model(1), installed: [model(2), model(1)], in: defaults)
        XCTAssertNil(ModelDownloadReceipt.recent(in: defaults).first?.previousRevision)
        for index in 2...22 {
            ModelDownloadReceipt.record(model(index), installed: [model(0), model(index - 1)], in: defaults)
        }
        let history = ModelDownloadReceipt.recent(in: defaults)
        XCTAssertEqual(history.count, 20)
        XCTAssertEqual(history.first?.digest, model(22).digest)
        XCTAssertEqual(history.first?.previousDigest, model(21).digest)
        XCTAssertEqual(history.first?.previousRevision, model(21).revision)
        XCTAssertEqual(history.last?.digest, model(3).digest)
        XCTAssertEqual(Set(history.map(\.id)).count, 20)
    }
}
