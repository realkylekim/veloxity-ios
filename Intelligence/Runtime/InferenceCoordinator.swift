import Foundation
import CoreML
import Metal
import llama
import os

enum InferenceBackend: String, CaseIterable, Codable, Sendable {
    case automatic, metal, cpu, coreML, neuralEngine, coreMLGPU, coreMLCPU, hybrid
    var units: MLComputeUnits? {
        switch self {
        case .coreML: .all
        case .neuralEngine: .cpuAndNeuralEngine
        case .coreMLGPU: .cpuAndGPU
        case .coreMLCPU: .cpuOnly
        default: nil
        }
    }
    static func preference(_ digest: String) -> Self {
        Self(rawValue: UserDefaults.standard.string(forKey:"inference.backend."+digest) ?? "") ?? .automatic
    }
    func select(_ digest: String) {
        UserDefaults.standard.set(rawValue,forKey:"inference.backend."+digest)
    }
}

struct HardwareCapabilityDetector {
    let metal: Bool
    let neural: Bool
    let hardware: String
    let osVersion: String
    let thermalStart: Int
    let lowPowerMode: Bool
    init(device: DeviceProfile) {
        #if targetEnvironment(simulator)
        metal = false
        neural = false
        #else
        metal = MTLCreateSystemDefaultDevice() != nil && llama_supports_gpu_offload()
        neural = MLComputeDevice.allComputeDevices.contains { if case .neuralEngine = $0 { return true }; return false }
        #endif
        thermalStart = device.thermal.rawValue
        lowPowerMode = device.snapshot.lowPowerMode
        hardware = device.hardware
        osVersion = ProcessInfo.processInfo.operatingSystemVersionString
    }
}

enum InferenceFallback: String, Codable {
    case unavailable, vision, capacity, memory, load, incompatible, unmeasured
}

struct BackendCapabilityMatrix {
    let hardware: HardwareCapabilityDetector
    let artifact: CoreMLArtifact?
    let requiredContext: Int
    let headroom: Int64
    let images: Bool
    let warmID: String?
    let warmUnits: MLComputeUnits?
    let liveState: Bool
    let precision: String

    func rejection(_ backend: InferenceBackend) -> InferenceFallback? {
        guard backend.units != nil else {
            return backend == .metal && !hardware.metal ? .unavailable : nil
        }
        guard !images else { return .vision }
        guard !["BF16","F32"].contains(precision) else { return .incompatible }
        guard let artifact else { return .unavailable }
        guard artifact.context >= requiredContext else { return .capacity }
        let warm = warmID == artifact.id && warmUnits == backend.units
        let weights = warm ? 0 : artifact.bytes
        let state = warm && liveState ? 0 : artifact.stateBytes
        guard weights + state + CoreMLDecoder.scratchBytes(artifact) < headroom else { return .memory }
        if backend == .neuralEngine && !hardware.neural { return .unavailable }
        return nil
    }
}

struct RuntimeMeasurement: Codable, Sendable {
    var requested: InferenceBackend
    var backend: InferenceBackend
    var fallback: InferenceFallback?
    var planned: String?
    var observed: String?
    var artifact: String?
    var version: String
    var system = ProcessInfo.processInfo.operatingSystemVersionString
    var logicalBatch = 0
    var microbatch = 0
    var tokenizer = 0.0
    var prefixMatch = 0.0
    var submitted = 0
    var decodeBatches = 0
    var prefillFusions: [String:UInt64]?
    var decodeFusions: [String:UInt64]?
    var proposed = 0
    var accepted = 0
    var verificationBatches = 0
    var rollbacks = 0
    var sampling = 0.0
    var decode = 0.0
    var verification = 0.0
    var rollback = 0.0
    var streaming = 0.0
    var backendSampler = false
    var kvEstimate: Int64?
    var residentBytes: UInt64?
    var gpuBytes: UInt64?
    var joules: Double?
    var dramBytes: UInt64?
    var concurrent: [String] = []
    var thermalChanges: [String] = []
}

struct ExecutionPlan {
    var metrics: RuntimeMeasurement
    var artifact: CoreMLArtifact?
    var layers: Int
}

enum ExecutionPlanner {
    /// Automatic may use only quality-qualified, paired measurements for this
    /// exact device, checkpoint and configuration. Never equate elapsed time to joules.
    static func plan(preference: InferenceBackend, matrix: BackendCapabilityMatrix, settings: RuntimeTuning,
                     measured: InferenceBackend?) -> ExecutionPlan {
        let native: InferenceBackend = settings.gpuLayers > 0 && matrix.hardware.metal ? .metal : .cpu
        let concurrent = ComputeResourceCoordinator.shared.active
        let split = (measured == .neuralEngine && concurrent.contains("companion")) ||
            (measured == .metal && concurrent.contains("motion"))
        let combined = preference == .hybrid
        let desired = combined ? (split ? measured ?? native : native) :
            (preference == .automatic ? measured ?? native : preference)
        var why = matrix.rejection(desired)
        let chosen = why == nil ? desired : native
        if combined && !split && why == nil { why = .unmeasured }
        let artifact = chosen.units == nil ? nil : matrix.artifact
        let version = artifact?.id ?? InferenceCoordinator.version
        var metrics = RuntimeMeasurement(requested:preference,backend:chosen,fallback:why,artifact:artifact?.id,version:version)
        metrics.concurrent = concurrent
        return ExecutionPlan(metrics:metrics,artifact:artifact,layers:chosen == .cpu ? 0 : (chosen == .metal && (preference == .metal || settings.gpuLayers == 0) ? 128 : settings.gpuLayers))
    }
}

/// One writer, FIFO handoff with cancellation. Admission suspends only while
/// another request owns the context. No polling or token pacing.
actor InferenceCoordinator {
    static let shared = InferenceCoordinator()
    static let version = (llama_version().map { String(cString:$0) } ?? "unknown") + "/vx3"
    static let trace = OSSignposter(subsystem:"org.xythera.veloxity",category:"Inference")
    private var active = false
    private var queue = [(UUID, CheckedContinuation<Void,Error>)]()

    func enter() async throws {
        try Task.checkCancellation()
        guard active else { active = true; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { queue.append((id,$0)) }
        } onCancel: { Task { await self.cancel(id) } }
    }
    private func cancel(_ id: UUID) {
        guard let i = queue.firstIndex(where:{ $0.0 == id }) else { return }
        queue.remove(at:i).1.resume(throwing:CancellationError())
    }
    func leave() {
        if queue.isEmpty { active = false }
        else { queue.removeFirst().1.resume() }
    }
}

final class ComputeResourceCoordinator: Sendable {
    static let shared = ComputeResourceCoordinator()
    enum Work: String { case companion, motion, tts, asr, embedding, retrieval, llm }
    private let users = OSAllocatedUnfairLock(initialState: [UUID:Work]())
    var active: [String] { users.withLock { Set($0.values.map(\.rawValue)).sorted() } }
    final class Lease {
        private let owner: ComputeResourceCoordinator
        private let id = UUID()
        init(_ kind: Work, owner: ComputeResourceCoordinator) {
            self.owner = owner
            owner.users.withLock { $0[id] = kind }
        }
        deinit { owner.users.withLock { $0[id] = nil } }
    }
    func begin(_ work: Work) -> Lease { Lease(work,owner:self) }
}

/// LocalEngine owns the only decoder and tokenizer for a Core ML artifact.
/// A different owner gets a fresh MLState. A rewind cannot leave the model
/// instance that created the state.
final class ModelResidencyManager {
    private(set) var decoder: CoreMLDecoder?
    private(set) var vocabulary: OpaquePointer?
    private(set) var scope: String?
    private(set) var ids = [Int32]()
    func release() {
        decoder = nil
        if let vocabulary { llama_model_free(vocabulary) }
        vocabulary = nil
        scope = nil
        ids.removeAll()
    }
    func install(_ model: CoreMLDecoder, vocabulary: OpaquePointer) {
        release()
        decoder = model
        self.vocabulary = vocabulary
    }
    func reset() {
        decoder?.reset()
        scope = nil
        ids.removeAll()
    }
    func start(_ owner: String?, input: [Int32]) throws -> Int {
        guard let decoder else { throw LocalFailure("Local decoding failed.") }
        let prefix = owner != nil && scope == owner ? LocalEngine.shared(ids,input) : 0
        if prefix == 0 { reset() } else { try decoder.rewind(to:prefix) }
        ids = Array(input.prefix(prefix))
        scope = owner
        return prefix
    }
    func keep(_ tokens:[Int32]) { ids = tokens }
}

/// Paired device evidence only. Stale profiles or estimates cannot switch the
/// selected route. Import is explicit and contains no prompts or text.
struct EnergyProfile: Codable {
    struct Arm: Codable {
        var backend: InferenceBackend
        var joulesPerToken, tokensPerSecond, ttft, p95, loadSeconds: Double
        var peakBytes: UInt64
        var n: Int
        var qualityPassed: Bool
        var measured: Bool
        var confidence: Double
        var valid: Bool {
            n >= 3 && confidence >= 0.95 && confidence <= 1 && qualityPassed && measured &&
            backend != .automatic && backend != .hybrid && peakBytes > 0 && loadSeconds.isFinite && loadSeconds >= 0 && [joulesPerToken,tokensPerSecond,ttft,p95].allSatisfy { $0.isFinite && $0 > 0 }
        }
    }
    let digest, hardware, os, version: String
    let coreArtifact: String?
    let context, batch, promptMinBytes, promptMaxBytes: Int
    let requestedMicrobatch: Int?
    let threads, gpuLayers, thermalStart: Int
    let lowPowerMode: Bool
    let quantized: Bool
    let contention: [String]
    let baseline: Arm
    let candidates: [Arm]
    func winner(resident: InferenceBackend?) -> InferenceBackend? {
        guard baseline.valid, baseline.backend == (gpuLayers == 0 ? .cpu : .metal),
              (0...1).contains(thermalStart) else { return nil }
        let eligible = candidates.filter { arm in
            let switching = resident != nil && arm.backend != resident
            return arm.valid && arm.backend != baseline.backend &&
                arm.joulesPerToken < baseline.joulesPerToken * (switching ? 0.80 : 0.95) &&
                arm.tokensPerSecond >= baseline.tokensPerSecond && arm.p95 <= baseline.p95 &&
                arm.ttft + (switching ? arm.loadSeconds : 0) <= baseline.ttft &&
                arm.peakBytes <= baseline.peakBytes
        }
        return eligible.min { $0.joulesPerToken < $1.joulesPerToken }?.backend
    }
    static func install(_ url: URL, model: LocalModel) throws {
        guard try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max <= 131072 else { throw CoreMLDecoderError.invalidPackage }
        let data = try Data(contentsOf:url)
        let p = try JSONDecoder().decode(Self.self,from:data)
        let device = HardwareCapabilityDetector(device:DeviceProfile())
        guard p.digest == model.digest, p.hardware == device.hardware, p.os == device.osVersion,
              p.version == InferenceCoordinator.version, p.coreArtifact == CoreMLArtifact.installed(for:model.digest)?.id,
              p.winner(resident:nil) != nil, p.promptMinBytes >= 0,
              p.candidates.allSatisfy({ $0.backend.units == nil || (model.quant == "F16" && !p.quantized && p.coreArtifact != nil) }),
              p.promptMaxBytes >= p.promptMinBytes else { throw CoreMLDecoderError.incompatibleModel }
        UserDefaults.standard.set(data,forKey:"inference.energy."+model.digest)
    }
    static func choice(model: LocalModel, hardware: HardwareCapabilityDetector, settings: RuntimeTuning,
                       artifact: String?, prompt: Int, resident: InferenceBackend?) -> InferenceBackend? {
        guard let bytes = UserDefaults.standard.data(forKey:"inference.energy."+model.digest),
              let p = try? JSONDecoder().decode(Self.self,from:bytes),
              p.digest == model.digest, p.hardware == hardware.hardware, p.os == hardware.osVersion,
              p.version == InferenceCoordinator.version, p.coreArtifact == artifact,
              p.context == settings.context, p.batch == settings.batch, p.quantized == settings.quantizeKeys,
              p.requestedMicrobatch == settings.microbatch, p.threads == settings.threads, p.gpuLayers == settings.gpuLayers,
              p.thermalStart == hardware.thermalStart, p.lowPowerMode == hardware.lowPowerMode,
              p.promptMinBytes <= prompt && prompt <= p.promptMaxBytes,
              p.contention.sorted() == ComputeResourceCoordinator.shared.active.filter({ $0 != "llm" }) else { return nil }
        guard let choice = p.winner(resident:resident),
              choice.units == nil || (model.quant == "F16" && !p.quantized && artifact != nil) else { return nil }
        return choice
    }
}

/// Passed to ggml CPU workers. Never capture UnsafeCurrentTask across threads.
/// Metal can finish an already submitted buffer. Check again before submitting.
final class GenerationAbort: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState:false)
    func cancel() { cancelled.withLock { $0 = true } }
    func check() throws {
        if Task.isCancelled || cancelled.withLock({ $0 }) { throw CancellationError() }
    }
    func install(_ context: OpaquePointer) {
        llama_set_abort_callback(context,{ pointer in
            guard let pointer else { return false }
            return Unmanaged<GenerationAbort>.fromOpaque(pointer).takeUnretainedValue().cancelled.withLock { $0 }
        },Unmanaged.passUnretained(self).toOpaque())
    }
}
