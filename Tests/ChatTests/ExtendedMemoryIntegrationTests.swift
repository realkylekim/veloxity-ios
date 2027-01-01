import XCTest
import Foundation
@testable import Veloxity

final class ExtendedMemoryIntegrationTests: XCTestCase {
    func testCapacityRoutingDoesNotPromiseUnsupportedModels() {
        let profile = DeviceProfile()
        var settings = ExtendedMemorySettings()
        settings.ramMiB = 256
        settings.diskMiB = 0
        settings.persistentPrefix = true
        XCTAssertFalse(settings.bounded.persistentPrefix)
        XCTAssertEqual(settings.bounded.prefixLimit,0)
        settings.mode = .maximumCapacity
        settings.streaming = .layered
        for architecture in ["qwen35","qwen2moe","deepseek2"] {
            let plan = ExtendedMemory.assess(size: 5 << 30,architecture:architecture,profile:profile,settings:settings)
            XCTAssertEqual(plan.route,.unsupported)
        }
        settings.streaming = .mapped
        XCTAssertEqual(ExtendedMemory.assess(size: 5 << 30,architecture:"llama",profile:profile,settings:settings).route,.unsupported)
    }

    func testLocalEngineBudgetedGeneration() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("qwen-stream.gguf")
        #if targetEnvironment(simulator)
        let model = FileManager.default.fileExists(atPath:file.path) ? file : URL(fileURLWithPath:"/tmp/xyInk/qwen-stream.gguf")
        #else
        let model = file
        #endif
        guard FileManager.default.fileExists(atPath:model.path) else { throw XCTSkip("Supply the Qwen2.5 0.5B Instruct Q8_0 fixture.") }
        let size = try XCTUnwrap(try model.resourceValues(forKeys:[.fileSizeKey]).fileSize)
        XCTAssertEqual(size,675710816)
        var settings = ExtendedMemorySettings()
        settings.ramMiB = 256
        settings.mode = .maximumCapacity
        settings.streaming = .layered
        settings.precision = .f16
        let plan = ExtendedMemory.assess(size:Int64(size),architecture:"qwen2",url:model,settings:settings)
        XCTAssertEqual(plan.route,.assisted)
        XCTAssertLessThanOrEqual(plan.ramBytes,256<<20)
        var tuning = RuntimeTuning()
        tuning.context = 512
        let before = MemoryGovernor.shared.snapshot().physicalFootprintBytes
        let (answer,run) = try await LocalEngine.shared.generate(url:model,instruction:"Respond in English.",
            history:[],prompt:"What is the capital of France?",limit:8,greedy:true,tuning:tuning,lab:true,
            memoryOverride:settings) { _ in }
        let io = try XCTUnwrap(run.storageMetrics)
        XCTAssertEqual(io.route,.assisted)
        XCTAssertGreaterThan(io.readBytes,Int64(size))
        XCTAssertFalse(answer.isEmpty)
        XCTAssertLessThanOrEqual(io.peakHotBytes,plan.ramBytes)
        XCTAssertLessThanOrEqual((run.peakBytes ?? 0) - Int64(before),256<<20)
        let evidence = try JSONEncoder().encode(run)
        print("XY_STREAM_GENERATION \(answer) \(String(decoding:evidence,as:UTF8.self))")
        let attachment = XCTAttachment(data:evidence,uniformTypeIdentifier:"public.json")
        attachment.name = "LocalEngine storage-assisted metrics"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
