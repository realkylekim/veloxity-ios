import Foundation
import XCTest
@testable import Veloxity

final class MemoryGovernorTests: XCTestCase {

    private func makeSnapshot(
        physicalGB: Double,
        availableGB: Double,
        footprintGB: Double,
        gpuMaxGB: Double = 6.0,
        gpuUsedGB: Double = 0.4,
        kernelPressure: MemoryPressureTier = .normal,
        thermal: ProcessInfo.ThermalState = .nominal,
        lowPower: Bool = false
    ) -> MemorySnapshot {
        let gb: Double = 1024 * 1024 * 1024
        return MemorySnapshot(
            timestamp: Date(),
            physicalMemoryBytes: UInt64(physicalGB * gb),
            availableHeadroomBytes: UInt64(availableGB * gb),
            physicalFootprintBytes: UInt64(footprintGB * gb),
            virtualSizeBytes: UInt64((footprintGB + 2.0) * gb),
            gpuRecommendedWorkingSetBytes: UInt64(gpuMaxGB * gb),
            gpuCurrentAllocatedBytes: UInt64(gpuUsedGB * gb),
            kernelPressure: kernelPressure,
            thermalState: thermal,
            lowPowerMode: lowPower
        )
    }

    private func tuningModel() -> LocalModel {
        LocalModel(repo: "fixture", revision: "1", file: "fixture-Q4_K_M.gguf", digest: UUID().uuidString,
                   size: 600_000_000, architecture: "llama", license: "mit", context: 4096)
    }

    func testRuntimeTuningIsPerModelAndHonorsGovernor() {
        let model = tuningModel(), other = tuningModel()
        defer { model.clearRuntimeData() }
        var tuning = RuntimeTuning.preset(.custom)
        tuning.context = 16384
        tuning.batch = 512
        tuning.threads = 1000
        tuning.seed = 42
        tuning.topP = 3
        tuning.gpuLayers = 0
        tuning.save(model)
        let stored = RuntimeTuning.load(model)
        XCTAssertEqual(stored.topP, 1)
        XCTAssertEqual(stored.seed, 42)
        XCTAssertEqual(RuntimeTuning.load(other), .preset(.automatic))
        let live = makeSnapshot(physicalGB: 8, availableGB: 5, footprintGB: 0.6, lowPower: true)
        let estimate = stored.estimate(model, snapshot: live)
        XCTAssertTrue(estimate.fits)
        XCTAssertLessThanOrEqual(estimate.context, 4096)
        XCTAssertLessThanOrEqual(estimate.threads, 2)
        XCTAssertLessThanOrEqual(estimate.batch, 128)
        XCTAssertLessThanOrEqual(estimate.maxOutput, estimate.context / 2)
        XCTAssertEqual(estimate.gpuLayers, 0)
        XCTAssertGreaterThan(estimate.totalBytes, model.size + estimate.kvBytes)
        let hot = makeSnapshot(physicalGB: 8, availableGB: 5, footprintGB: 0.6, thermal: .serious)
        XCTAssertTrue(stored.estimate(model, snapshot: hot).fits)
        let critical = makeSnapshot(physicalGB: 8, availableGB: 5, footprintGB: 0.6, thermal: .critical)
        XCTAssertFalse(stored.estimate(model, snapshot: critical).fits)
        XCTAssertEqual(stored.estimate(model, snapshot: critical).context, 0)
    }

    func testRuntimeCacheEstimateUsesGgufDimensionsAndExcludesUnsupportedQuantization() {
        let model = tuningModel()
        defer { model.clearRuntimeData() }
        let live = makeSnapshot(physicalGB: 8, availableGB: 5, footprintGB: 0.6)
        var tuning = RuntimeTuning.preset(.custom)
        tuning.context = 512
        tuning.quantizeKeys = true
        model.cacheShape = .init(layers: 32, keysPerToken: 32768, valuesPerToken: 32768, supportsQ8: true)
        XCTAssertTrue(RuntimeTuning.supportsQuantizedKeys(model))
        let quantized = tuning.estimate(model, snapshot: live)
        XCTAssertEqual(quantized.context, 512)
        XCTAssertEqual(quantized.kvBytes, 512 * (65536 / 32 * 34))
        model.cacheShape = .init(layers: 32, keysPerToken: 32768, valuesPerToken: 32768, supportsQ8: false)
        XCTAssertFalse(RuntimeTuning.supportsQuantizedKeys(model))
        let fallback = tuning.estimate(model, snapshot: live)
        XCTAssertFalse(fallback.quantizeKeys)
        XCTAssertEqual(fallback.kvBytes, 512 * 32768 * 4)
        let critical = makeSnapshot(physicalGB: 8, availableGB: 5, footprintGB: 0.6, kernelPressure: .critical)
        XCTAssertFalse(tuning.estimate(model, snapshot: critical).fits)
    }

    func testFullyOffloadedModelsUseFewerFeederThreads() {
        XCTAssertEqual(InferenceThreads.threads(4, layers: 24, offloaded: 25, thermal: .nominal, lowPower: false), 2)
        XCTAssertEqual(InferenceThreads.threads(4, layers: 24, offloaded: 12, thermal: .nominal, lowPower: false), 4)
    }

    func testSharedPrefixAlwaysLeavesOneTokenToRead() {
        XCTAssertEqual(LocalEngine.shared([1, 2, 3, 4], [1, 2, 9, 4]), 2)
        XCTAssertEqual(LocalEngine.shared([1, 2, 3], [1, 2, 3]), 2)
        XCTAssertEqual(LocalEngine.shared([], [1]), 0)
        XCTAssertEqual(LocalEngine.shared([5], [1, 2]), 0)
    }

    func testBenchmarkHistoryIsBoundedAndMigratesLegacyReport() {
        let model = tuningModel()
        defer { model.clearRuntimeData() }
        var run = LocalRun(seconds: 0.2, speed: 7, tokens: 20, context: 512, thermal: "Nominal", date: Date())
        model.record(run)
        XCTAssertEqual(model.benchmarkHistory.count, 1)
        run.promptTokens = 128
        run.prefillSeconds = 2
        run.tuning = .preset(.balanced)
        for index in 1...32 {
            run.elapsed = Double(index)
            model.recordBenchmark(run)
        }
        XCTAssertEqual(model.benchmarkHistory.count, 30)
        XCTAssertEqual(model.benchmarkHistory.first?.elapsed, 32)
        XCTAssertEqual(model.benchmarkHistory.last?.elapsed, 3)
        XCTAssertEqual(model.report?.prefillSpeed, 64)
        XCTAssertEqual(model.report?.tuning?.strategy, .balanced)
        XCTAssertTrue(model.generationHistory.isEmpty)
    }

    func testDynamicLLMBudgetScalesWithExpandedMemoryEnvelope() {
        let gov = MemoryGovernor.shared
        let modelSize: Int64 = 3_200_000_000 // ~3.2 GB quantized model

        // A 6 GB phone with 2.1 GB free keeps part of a 3.2 GB model in the file.
        let tight = makeSnapshot(physicalGB: 6, availableGB: 2.1, footprintGB: 0.5, gpuMaxGB: 3.5)
        let tightPlan = gov.llmPlan(modelFileSize: modelSize, modelTrainedContext: 8192, snapshot: tight)
        #if !targetEnvironment(simulator)
        XCTAssertTrue(tightPlan.fits)
        XCTAssertGreaterThan(tightPlan.gpuShare, 0.2)
        XCTAssertLessThan(tightPlan.gpuShare, 1)
        XCTAssertLessThan(tightPlan.estimatedTotalBytes, UInt64(modelSize))
        #endif
        // Past the file cache it would read from storage for every word.
        XCTAssertFalse(gov.llmPlan(modelFileSize: 4_800_000_000, snapshot: tight).fits)
        let hot = makeSnapshot(physicalGB: 6, availableGB: 2.1, footprintGB: 0.5, thermal: .serious)
        XCTAssertLessThanOrEqual(gov.llmPlan(modelFileSize: 1_000_000_000, snapshot: hot).recommendedBatch, 128)

        // High-RAM / increased-memory-limit envelope (e.g. 12 GB device with 7.8 GB live headroom) -> fits with large context
        let expanded = makeSnapshot(physicalGB: 12, availableGB: 7.8, footprintGB: 0.6, gpuMaxGB: 8.5)
        XCTAssertTrue(expanded.hasExpandedMemoryEnvelope)
        let expandedPlan = gov.llmPlan(modelFileSize: modelSize, modelTrainedContext: 16384, snapshot: expanded)
        XCTAssertTrue(expandedPlan.fits)
        XCTAssertTrue(expandedPlan.useMemoryMapping)
        XCTAssertGreaterThanOrEqual(expandedPlan.recommendedContext, 4096)
    }

    func testCriticalPressureTriggersAbortAndReducesRenderAndCacheBudgets() {
        let gov = MemoryGovernor.shared
        let normal = makeSnapshot(physicalGB: 8, availableGB: 4.5, footprintGB: 0.5)
        let critical = makeSnapshot(physicalGB: 8, availableGB: 0.25, footprintGB: 4.75, kernelPressure: .critical)

        XCTAssertFalse(gov.shouldAbortActiveGeneration(snapshot: normal))
        XCTAssertTrue(gov.shouldAbortActiveGeneration(snapshot: critical))
        XCTAssertTrue(gov.canRunNeuralTTS(snapshot: normal))
        XCTAssertFalse(gov.canRunNeuralTTS(snapshot: critical))

        XCTAssertGreaterThan(
            gov.recommendedRenderScale(snapshot: normal),
            gov.recommendedRenderScale(snapshot: critical)
        )
        XCTAssertGreaterThan(
            gov.recommendedPortraitCacheLimitBytes(snapshot: normal),
            gov.recommendedPortraitCacheLimitBytes(snapshot: critical)
        )
    }

    func testPriorityOrderedPressureDispatch() {
        let gov = MemoryGovernor.shared
        let lock = NSLock()
        var order: [String] = []

        let idLLM = gov.registerResponder(name: "test-llm", priority: .llm) { _, _ in
            lock.lock(); order.append("llm"); lock.unlock()
        }
        let idCache = gov.registerResponder(name: "test-cache", priority: .cache) { _, _ in
            lock.lock(); order.append("cache"); lock.unlock()
        }
        let idTTS = gov.registerResponder(name: "test-tts", priority: .tts) { _, _ in
            lock.lock(); order.append("tts"); lock.unlock()
        }
        defer {
            gov.unregisterResponder(idLLM)
            gov.unregisterResponder(idCache)
            gov.unregisterResponder(idTTS)
        }

        gov.triggerReclaim(tier: .warning, reason: "unit-test")

        lock.lock()
        let captured = order
        lock.unlock()
        XCTAssertEqual(captured, ["cache", "tts", "llm"])
    }
}

private final class CatalogFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let conditional = request.value(forHTTPHeaderField: "If-None-Match") == "abc"
        let headers = ["ETag": "abc", "Link": "<https://huggingface.co/api/models?cursor=next>; rel=\"next\""]
        let response = HTTPURLResponse(url: url, statusCode: conditional ? 304 : 200,
                                       httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !conditional {
            client?.urlProtocol(self, didLoad: Data(#"[{"id":"a/repo"},{"id":"A/Repo"}]"#.utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class OfflineCatalogFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

extension MemoryGovernorTests {
    func testGGUFMetadataAndExactRepositoryValidation() throws {
        XCTAssertEqual(HubRepository.repositoryID("https://huggingface.co/a/repo/"), "a/repo")
        for invalid in ["a/..", "a/repo/other", "https://huggingface.co.evil.invalid/a/repo",
                        "https://user@huggingface.co/a/repo", "https://huggingface.co/a/%2e%2e"] {
            XCTAssertNil(HubRepository.repositoryID(invalid))
        }
        let minimal = try JSONDecoder().decode(HubRepository.self, from: Data(#"{"id":"a/Vision-Reasoning-Tools-GGUF"}"#.utf8))
        XCTAssertFalse(minimal.vision || minimal.reasoning || minimal.tools)
        let raw = #"""
        {"id":"a/Llama-3.2-Uncensored-GGUF","sha":"0123456789012345678901234567890123456789",
         "gguf":{"architecture":"llama","total":3200000000},"tags":["tool-use","reasoning","image-text-to-text"],
         "cardData":{"language":"en","license":"mit"},"createdAt":"2025-12-15T11:30:20.000Z",
         "siblings":[{"rfilename":"a.Q4_K_M.gguf","lfs":{"size":400,"sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}},
                     {"rfilename":"../bad.gguf","lfs":{"size":50,"sha256":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}},
                     {"rfilename":"copy.Q4_K_M.gguf","lfs":{"size":400,"sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}]}
        """#
        let repo = try JSONDecoder().decode(HubRepository.self, from: Data(raw.utf8))
        XCTAssertEqual(repo.variants.count, 1)
        if let old = repo.variants.first {
            let updated = LocalModel(repo: old.repo, revision: String(repeating: "f", count: 40),
                file: old.file, digest: String(repeating: "c", count: 64), size: 600,
                architecture: old.architecture, license: old.license, context: old.context)
            XCTAssertEqual(LocalModel.uniqueInstallations([old, old, updated]), [old, updated])
        }
        XCTAssertEqual(repo.derivation, "Uncensored")
        XCTAssertEqual(repo.languages, ["en"])
        XCTAssertEqual(repo.formats, ["Q4_K_M"])
        XCTAssertTrue(repo.vision && repo.reasoning && repo.tools)
        XCTAssertNotNil(repo.createdAt)
        XCTAssertEqual(repo.parameters, 3_200_000_000)
    }

    func testCatalogPaginationAndConditionalDiskCache() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CatalogFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let catalog = HubCatalog(session: session, directory: root)
        let first = try await catalog.page(query: "abc", sort: "downloads")
        XCTAssertEqual(first.items.map(\.id), ["a/repo"])
        XCTAssertNotNil(first.next)
        let second = try await HubCatalog(session: session, directory: root).page(query: "abc", sort: "downloads", refresh: true)
        XCTAssertEqual(second.items.map(\.id), ["a/repo"])
        XCTAssertEqual(first.next, second.next)
        XCTAssertFalse(second.stale)
        config.protocolClasses = [OfflineCatalogFixture.self]
        let offline = URLSession(configuration: config)
        defer { offline.invalidateAndCancel() }
        let fallback = try await HubCatalog(session: offline, directory: root).page(query: "abc", sort: "downloads", refresh: true)
        XCTAssertTrue(fallback.stale)
        XCTAssertEqual(fallback.items.map(\.id), ["a/repo"])
        do {
            _ = try await catalog.page(query: "abc", sort: "downloads", cursor: URL(string: "https://example.com/api/models?cursor=abc"))
            XCTFail("Unexpected cursor accepted")
        } catch let error as URLError { XCTAssertEqual(error.code, .badURL) }
    }
}
