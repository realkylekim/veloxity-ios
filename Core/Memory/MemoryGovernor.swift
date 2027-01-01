import Darwin
import Foundation
import Metal
import UIKit
import os

// MARK: - Memory Pressure & Telemetry Models

enum MemoryPressureTier: Int, Comparable, Sendable, CaseIterable {
    case normal = 0
    case elevated = 1
    case warning = 2
    case critical = 3

    static func < (lhs: MemoryPressureTier, rhs: MemoryPressureTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .normal: return "Normal"
        case .elevated: return "Elevated"
        case .warning: return "Warning"
        case .critical: return "Critical"
        }
    }
}

enum MemorySubsystemPriority: Int, Comparable, Sendable {
    case cache = 0
    case rendering = 1
    case tts = 2
    case asr = 3
    case llm = 4

    static func < (lhs: MemorySubsystemPriority, rhs: MemorySubsystemPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Only the app's discretionary limits can be suspended. Keep raw telemetry
/// intact for diagnostics, benchmark validity and critical shutdown.
enum WorkloadHeat {
    private static let deadline = OSAllocatedUnfairLock(initialState: TimeInterval.zero)

    static func overrideForFiveMinutes() {
        deadline.withLock { $0 = ProcessInfo.processInfo.systemUptime + 300 }
    }

    static func reset() { deadline.withLock { $0 = 0 } }

    static func limits(_ state: ProcessInfo.ThermalState) -> Bool {
        switch state {
        case .nominal, .fair: return false
        case .serious: return deadline.withLock { ProcessInfo.processInfo.systemUptime >= $0 }
        case .critical: return true
        @unknown default: return true
        }
    }
}

struct MemorySnapshot: Sendable, Equatable {
    let timestamp: Date
    let physicalMemoryBytes: UInt64
    let availableHeadroomBytes: UInt64
    let physicalFootprintBytes: UInt64
    let virtualSizeBytes: UInt64
    let gpuRecommendedWorkingSetBytes: UInt64
    let gpuCurrentAllocatedBytes: UInt64
    let kernelPressure: MemoryPressureTier
    let thermalState: ProcessInfo.ThermalState
    let lowPowerMode: Bool

    var heatLimited: Bool { WorkloadHeat.limits(thermalState) }

    /// Effective process Jetsam ceiling derived purely from live OS telemetry (footprint + remaining headroom).
    /// Never hardcoded; automatically expands on devices where `increased-memory-limit` is granted.
    var effectiveProcessLimitBytes: UInt64 {
        if availableHeadroomBytes == 0 {
            return max(physicalFootprintBytes, physicalMemoryBytes / 2)
        }
        return physicalFootprintBytes &+ availableHeadroomBytes
    }

    /// Fraction of the effective process ceiling currently still available [0, 1].
    var headroomRatio: Double {
        let ceiling = effectiveProcessLimitBytes
        guard ceiling > 0 else { return 0 }
        return min(1.0, max(0.0, Double(availableHeadroomBytes) / Double(ceiling)))
    }

    /// Remaining Metal GPU working-set capacity based on live device telemetry.
    var gpuAvailableWorkingSetBytes: UInt64 {
        guard gpuRecommendedWorkingSetBytes > gpuCurrentAllocatedBytes else { return 0 }
        return gpuRecommendedWorkingSetBytes - gpuCurrentAllocatedBytes
    }

    /// Fraction of GPU working set currently allocated [0, 1].
    var gpuUtilizationRatio: Double {
        guard gpuRecommendedWorkingSetBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(gpuCurrentAllocatedBytes) / Double(gpuRecommendedWorkingSetBytes)))
    }

    /// True when the OS-granted effective process ceiling indicates expanded RAM allocation beyond default sandbox norms.
    var hasExpandedMemoryEnvelope: Bool {
        guard physicalMemoryBytes > 0, effectiveProcessLimitBytes > 0 else { return false }
        return Double(effectiveProcessLimitBytes) / Double(physicalMemoryBytes) >= 0.52
    }

    /// Unified pressure tier combining kernel VM pressure, live headroom ratio, and GPU working-set saturation.
    var tier: MemoryPressureTier {
        var computed = kernelPressure
        let ratio = headroomRatio
        if availableHeadroomBytes > 0 {
            if ratio < 0.08 {
                computed = max(computed, .critical)
            } else if ratio < 0.14 {
                computed = max(computed, .warning)
            } else if ratio < 0.22 {
                computed = max(computed, .elevated)
            }
        }
        if gpuUtilizationRatio > 0.90 {
            computed = max(computed, .warning)
        } else if gpuUtilizationRatio > 0.78 {
            computed = max(computed, .elevated)
        }
        if thermalState.rawValue >= ProcessInfo.ThermalState.critical.rawValue {
            computed = max(computed, .critical)
        } else if heatLimited {
            computed = max(computed, .elevated)
        }
        return computed
    }
}

struct LLMMemoryPlan: Sendable, Equatable {
    let fits: Bool
    let recommendedContext: Int
    let recommendedBatch: Int
    let useGPUOffload: Bool
    let useMemoryMapping: Bool
    let safetyReserveBytes: UInt64
    let estimatedTotalBytes: UInt64
    let reason: String?
    /// How much of the weights goes to the GPU and stays in memory. Below 1 the
    /// other layers are read from the mapped file, which iOS may drop and reread.
    var gpuShare = 1.0
}

extension Notification.Name {
    static let memoryGovernorPressureDidChange = Notification.Name("xythera.chat.memoryGovernorPressureDidChange")
}

// MARK: - Dynamic Memory Governor

/// Central runtime memory budgeter and pressure monitor for Local LLM, ASR, TTS,
/// and Companion 3D/Metal rendering. All decisions derive from live OS telemetry
/// (`os_proc_available_memory`, `task_vm_info`, `MTLDevice.recommendedMaxWorkingSetSize`)
/// without hardcoded RAM ceilings.
final class MemoryGovernor: @unchecked Sendable {
    static let shared = MemoryGovernor()

    private static let logger = Logger(subsystem: "xythera.chat", category: "MemoryGovernor")

    private struct Registration {
        let id: UUID
        let name: String
        let priority: MemorySubsystemPriority
        let handler: @Sendable (MemoryPressureTier, MemorySnapshot) -> Void
    }

    private let lock = NSLock()
    private let monitorQueue = DispatchQueue(label: "xythera.chat.memory.monitor", qos: .utility)
    private var pressureSource: DispatchSourceMemoryPressure?
    private var kernelPressure: MemoryPressureTier = .normal
    private var lastDispatchedTier: MemoryPressureTier = .normal
    private var monitoring = false
    private var registrations: [Registration] = []
    private let gpuDevice: MTLDevice? = MTLCreateSystemDefaultDevice()

    private init() {}

    // MARK: - Monitoring Lifecycle

    func startMonitoring() {
        lock.lock()
        if monitoring {
            lock.unlock()
            return
        }
        monitoring = true
        lock.unlock()

        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical],
            queue: monitorQueue
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let event = source.data
            let tier: MemoryPressureTier
            if event.contains(.critical) {
                tier = .critical
            } else if event.contains(.warning) {
                tier = .warning
            } else {
                tier = .normal
            }
            self.handleKernelPressure(tier)
        }
        source.resume()

        lock.lock()
        pressureSource = source
        lock.unlock()

        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(handleSystemMemoryWarning),
            name: UIApplication.didReceiveMemoryWarningNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleThermalOrPowerChange),
            name: ProcessInfo.thermalStateDidChangeNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleThermalOrPowerChange),
            name: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil
        )

        let snap = snapshot()
        Self.logger.info(
            "MemoryGovernor started — physical=\(snap.physicalMemoryBytes / 1_048_576)MB headroom=\(snap.availableHeadroomBytes / 1_048_576)MB effectiveLimit=\(snap.effectiveProcessLimitBytes / 1_048_576)MB gpuMax=\(snap.gpuRecommendedWorkingSetBytes / 1_048_576)MB"
        )
    }

    @discardableResult
    func registerResponder(
        name: String,
        priority: MemorySubsystemPriority,
        handler: @escaping @Sendable (MemoryPressureTier, MemorySnapshot) -> Void
    ) -> UUID {
        let id = UUID()
        lock.lock()
        registrations.append(Registration(id: id, name: name, priority: priority, handler: handler))
        registrations.sort { $0.priority < $1.priority }
        lock.unlock()
        return id
    }

    func unregisterResponder(_ id: UUID) {
        lock.lock()
        registrations.removeAll { $0.id == id }
        lock.unlock()
    }

    /// Manually notify subsystems (for example on `applicationDidReceiveMemoryWarning` or app backgrounding).
    func triggerReclaim(tier: MemoryPressureTier, reason: String) {
        let snap = snapshot(overrideKernelPressure: max(currentKernelPressure(), tier))
        Self.logger.warning(
            "Memory reclaim triggered (\(reason, privacy: .public)) tier=\(tier.label, privacy: .public) headroom=\(snap.availableHeadroomBytes / 1_048_576)MB footprint=\(snap.physicalFootprintBytes / 1_048_576)MB"
        )
        dispatchToResponders(tier: tier, snapshot: snap)
    }

    // MARK: - Live Telemetry Sampling

    func snapshot(overrideKernelPressure: MemoryPressureTier? = nil) -> MemorySnapshot {
        let vm = Self.readTaskVMInfo()
        let available = UInt64(os_proc_available_memory())
        let physical = ProcessInfo.processInfo.physicalMemory
        let gpuMax = gpuDevice?.recommendedMaxWorkingSetSize ?? 0
        let gpuAllocated = UInt64(max(0, gpuDevice?.currentAllocatedSize ?? 0))
        let pressure = overrideKernelPressure ?? currentKernelPressure()
        return MemorySnapshot(
            timestamp: Date(),
            physicalMemoryBytes: physical,
            availableHeadroomBytes: available,
            physicalFootprintBytes: vm.footprint,
            virtualSizeBytes: vm.virtualSize,
            gpuRecommendedWorkingSetBytes: gpuMax,
            gpuCurrentAllocatedBytes: gpuAllocated,
            kernelPressure: pressure,
            thermalState: ProcessInfo.processInfo.thermalState,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }

    private func currentKernelPressure() -> MemoryPressureTier {
        lock.lock()
        defer { lock.unlock() }
        return kernelPressure
    }

    private func handleKernelPressure(_ newKernelTier: MemoryPressureTier) {
        lock.lock()
        kernelPressure = newKernelTier
        lock.unlock()
        let snap = snapshot(overrideKernelPressure: newKernelTier)
        let effective = max(newKernelTier, snap.tier)
        if effective >= .warning {
            Self.logger.warning(
                "Kernel VM pressure=\(newKernelTier.label, privacy: .public) effective=\(effective.label, privacy: .public) headroom=\(snap.availableHeadroomBytes / 1_048_576)MB"
            )
            dispatchToResponders(tier: effective, snapshot: snap)
        } else {
            lock.lock()
            let changed = lastDispatchedTier != effective
            lastDispatchedTier = effective
            lock.unlock()
            if changed {
                postPressureNotification(tier: effective, snapshot: snap)
            }
        }
    }

    @objc private func handleSystemMemoryWarning() {
        triggerReclaim(tier: .critical, reason: "UIApplication.didReceiveMemoryWarning")
    }

    @objc private func handleThermalOrPowerChange() {
        let snap = snapshot()
        if snap.tier >= .warning {
            dispatchToResponders(tier: snap.tier, snapshot: snap)
        } else {
            postPressureNotification(tier: snap.tier, snapshot: snap)
        }
    }

    private func dispatchToResponders(tier: MemoryPressureTier, snapshot snap: MemorySnapshot) {
        lock.lock()
        lastDispatchedTier = tier
        let targets = registrations
        lock.unlock()

        for entry in targets {
            entry.handler(tier, snap)
        }
        postPressureNotification(tier: tier, snapshot: snap)
    }

    private func postPressureNotification(tier: MemoryPressureTier, snapshot snap: MemorySnapshot) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: .memoryGovernorPressureDidChange,
                object: self,
                userInfo: ["tier": tier, "snapshot": snap]
            )
        }
    }

    // MARK: - Dynamic Subsystem Budgeting (No Hardcoded Ceilings)

    /// Computes a dynamic safety reserve proportional to the device's live process limit.
    func dynamicSafetyReserveBytes(for snap: MemorySnapshot) -> UInt64 {
        let ceiling = snap.effectiveProcessLimitBytes
        let proportional = UInt64(Double(ceiling) * (snap.tier >= .warning ? 0.16 : 0.10))
        // Floor scales softly with physical RAM (3% of physical RAM) rather than a fixed ceiling.
        let floor = snap.physicalMemoryBytes / 32
        return max(proportional, floor)
    }

    /// Evaluates whether a local GGUF model (+ optional vision projector) fits in current headroom
    /// and selects optimal context length, batch size, and GPU offload policy dynamically.
    func llmPlan(
        modelFileSize: Int64,
        projectorFileSize: Int64 = 0,
        modelTrainedContext: Int = 8192,
        residentAlreadyLoaded: Bool = false,
        snapshot provided: MemorySnapshot? = nil
    ) -> LLMMemoryPlan {
        let snap = provided ?? snapshot()
        let reserve = dynamicSafetyReserveBytes(for: snap)

        let weightBytes = residentAlreadyLoaded ? 0 : UInt64(max(0, modelFileSize))
        let projectorBytes = UInt64(max(0, projectorFileSize))
        // Metal compute graph + scratch buffers scale proportionally with weight size.
        let runtimeOverhead = max(weightBytes / 6, snap.physicalMemoryBytes / 24)
        let baseRequired = weightBytes &+ projectorBytes &+ runtimeOverhead

        #if targetEnvironment(simulator)
        let budgetPool = snap.physicalMemoryBytes / 2
        #else
        // Rely directly on OS-reported live headroom (`os_proc_available_memory`) so devices with
        // `increased-memory-limit` automatically unlock their full available memory envelope.
        let budgetPool = snap.availableHeadroomBytes > 0 ? snap.availableHeadroomBytes : (snap.physicalMemoryBytes / 2)
        #endif

        let usableForLLM = budgetPool > reserve ? (budgetPool - reserve) : 0
        let constrained = snap.lowPowerMode || snap.tier >= .elevated

        guard snap.thermalState.rawValue < ProcessInfo.ThermalState.critical.rawValue else {
            return LLMMemoryPlan(
                fits: false,
                recommendedContext: 0,
                recommendedBatch: 128,
                useGPUOffload: false,
                useMemoryMapping: true,
                safetyReserveBytes: reserve,
                estimatedTotalBytes: baseRequired,
                reason: "Thermal state is too high for local inference."
            )
        }

        // Minimum KV cache footprint estimate scales with model size (~128 KB per token for larger models, ~48 KB for small).
        let kvBytesPerToken: UInt64 = max(48 * 1024, UInt64(max(0, modelFileSize)) / 24_576)
        let minContext = min(max(512, modelTrainedContext), 1024)
        let minTotal = baseRequired &+ (UInt64(minContext) * kvBytesPerToken)

        guard usableForLLM >= minTotal else {
            if let mapped = mappedPlan(weights: weightBytes, projector: projectorBytes, perToken: kvBytesPerToken,
                                       minContext: minContext, usable: usableForLLM, reserve: reserve, snapshot: snap) { return mapped }
            return LLMMemoryPlan(
                fits: false,
                recommendedContext: 0,
                recommendedBatch: 128,
                useGPUOffload: false,
                useMemoryMapping: true,
                safetyReserveBytes: reserve,
                estimatedTotalBytes: minTotal,
                reason: "Insufficient live memory headroom."
            )
        }

        let kvBudget = usableForLLM - baseRequired
        let rawAffordableTokens = Int(min(UInt64(Int.max), kvBudget / max(1, kvBytesPerToken)))
        // Context capacity follows actual headroom and the reserve. Heat
        // changes admission and batch planning, never dialogue length.
        let scaledTokens = rawAffordableTokens
        // Quantize context cleanly to power-of-two/1024 steps bounded by model's own trained context.
        let maxReasonable = min(max(512, modelTrainedContext), 16384)
        let clampedTokens = min(maxReasonable, max(minContext, (scaledTokens / 512) * 512))

        let batch: Int
        if constrained || snap.tier >= .elevated {
            batch = 128
        } else if clampedTokens >= 6144 {
            batch = 512
        } else {
            batch = 256
        }

        // Verify Metal GPU working set can safely accommodate weights + KV cache.
        let estimatedTotal = baseRequired &+ (UInt64(clampedTokens) * kvBytesPerToken)
        let gpuCanFit: Bool
        #if targetEnvironment(simulator)
        gpuCanFit = false
        #else
        if snap.gpuRecommendedWorkingSetBytes == 0 {
            gpuCanFit = true
        } else {
            let gpuAllowance = UInt64(Double(snap.gpuAvailableWorkingSetBytes) * 0.90)
            gpuCanFit = residentAlreadyLoaded || gpuAllowance >= weightBytes
        }
        #endif

        return LLMMemoryPlan(
            fits: true,
            recommendedContext: clampedTokens,
            recommendedBatch: batch,
            useGPUOffload: gpuCanFit,
            useMemoryMapping: true, // Takes full advantage of `extended-virtual-addressing`
            safetyReserveBytes: reserve,
            estimatedTotalBytes: estimatedTotal,
            reason: nil
        )
    }

    /// A model larger than the free memory still runs when part of it stays in
    /// the file. Every token reads all weights, so the whole model must be able to
    /// sit in the file cache. Past that point it would read from storage all the time.
    private func mappedPlan(weights: UInt64, projector: UInt64, perToken: UInt64, minContext: Int, usable: UInt64,
                            reserve: UInt64, snapshot snap: MemorySnapshot) -> LLMMemoryPlan? {
        guard weights > 0, projector == 0, snap.tier < .warning,
              snap.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue,
              Double(weights) <= Double(snap.physicalMemoryBytes) * 0.62 else { return nil }
        let context = min(minContext * 2, 2048)
        let scratch = max(weights / 16, snap.physicalMemoryBytes / 32) &+ UInt64(context) * perToken
        guard usable > scratch else { return nil }
        let room = usable - scratch
        var share = min(1, Double(room) * 0.8 / Double(weights))
        if snap.gpuRecommendedWorkingSetBytes > 0 {
            share = min(share, Double(snap.gpuAvailableWorkingSetBytes) * 0.8 / Double(weights))
        }
        // A few layers on the GPU cost more in copies than they save.
        if share < 0.2 { share = 0 }
        return LLMMemoryPlan(fits: true, recommendedContext: context, recommendedBatch: 128,
                             useGPUOffload: share > 0, useMemoryMapping: true, safetyReserveBytes: reserve,
                             estimatedTotalBytes: UInt64(Double(weights) * share) &+ scratch, reason: nil, gpuShare: share)
    }

    /// Checked periodically during token generation to stop cleanly before Jetsam kills the app.
    func shouldAbortActiveGeneration(snapshot provided: MemorySnapshot? = nil) -> Bool {
        let snap = provided ?? snapshot()
        if snap.thermalState.rawValue >= ProcessInfo.ThermalState.critical.rawValue { return true }
        if snap.kernelPressure >= .critical { return true }
        #if !targetEnvironment(simulator)
        if snap.availableHeadroomBytes > 0 {
            let emergencyFloor = max(snap.effectiveProcessLimitBytes / 20, snap.physicalMemoryBytes / 64)
            if snap.availableHeadroomBytes < emergencyFloor {
                return true
            }
        }
        #endif
        return false
    }

    /// Dynamic check for on-device Kokoro ONNX neural TTS synthesis.
    func canRunNeuralTTS(snapshot provided: MemorySnapshot? = nil) -> Bool {
        let snap = provided ?? snapshot()
        if snap.tier >= .critical { return false }
        #if !targetEnvironment(simulator)
        if snap.availableHeadroomBytes > 0 {
            // Require at least 8% headroom above emergency floor to load ONNX session safely.
            return snap.headroomRatio >= 0.09
        }
        #endif
        return true
    }

    /// Adaptive idle timeout before releasing Kokoro ONNX TTS weights.
    func neuralTTSIdleUnloadInterval(snapshot provided: MemorySnapshot? = nil) -> Duration {
        let snap = provided ?? snapshot()
        switch snap.tier {
        case .normal: return .seconds(60)
        case .elevated: return .seconds(25)
        case .warning: return .seconds(8)
        case .critical: return .seconds(0)
        }
    }

    /// Dynamic ASR / Voice constraint flag replacing hardcoded RAM thresholds.
    var isVoiceConstrained: Bool {
        let snap = snapshot()
        if snap.lowPowerMode || snap.heatLimited {
            return true
        }
        if snap.tier >= .warning {
            return true
        }
        #if !targetEnvironment(simulator)
        if snap.availableHeadroomBytes > 0 && snap.headroomRatio < 0.16 {
            return true
        }
        #endif
        return false
    }

    /// Dynamic Metal / Companion 3D render scale multiplier based on GPU working set & VM pressure.
    func recommendedRenderScale(snapshot provided: MemorySnapshot? = nil) -> CGFloat {
        let snap = provided ?? snapshot()
        switch snap.tier {
        case .normal: return snap.lowPowerMode ? 0.85 : 1.0
        case .elevated: return 0.85
        case .warning: return 0.67
        case .critical: return 0.50
        }
    }

    /// Scales requested offscreen Metal render edge cleanly when GPU working set or VM headroom is tight.
    func recommendedMaxRenderEdge(requested: Int, snapshot provided: MemorySnapshot? = nil) -> Int {
        let scale = recommendedRenderScale(snapshot: provided)
        return max(256, Int((CGFloat(requested) * scale).rounded()))
    }

    /// Dynamic portrait image cache ceiling (~0.6% of effective process limit, never hardcoded to a fixed device class).
    func recommendedPortraitCacheLimitBytes(snapshot provided: MemorySnapshot? = nil) -> Int {
        let snap = provided ?? snapshot()
        let fraction: Double
        switch snap.tier {
        case .normal: fraction = 0.006
        case .elevated: fraction = 0.003
        case .warning: fraction = 0.001
        case .critical: return 0
        }
        let target = UInt64(Double(snap.effectiveProcessLimitBytes) * fraction)
        let bounded = min(target, UInt64(Int.max / 4))
        return max(4 * 1024 * 1024, Int(bounded))
    }

    // MARK: - Mach VM Inspection

    private static func readTaskVMInfo() -> (footprint: UInt64, virtualSize: UInt64) {
        let vm = processResidency()
        return (vm.footprint,vm.virtualSize)
    }

    static func processResidency() -> (footprint: UInt64, virtualSize: UInt64, resident: UInt64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, 0, 0) }
        return (UInt64(info.phys_footprint), UInt64(info.virtual_size), UInt64(info.resident_size))
    }
}
