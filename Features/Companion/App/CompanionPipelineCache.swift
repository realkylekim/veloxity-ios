@preconcurrency import Metal
import Foundation

/// Compiled Metal products. Metal's objects are thread safe, which its
/// protocols do not all declare.
nonisolated struct CompiledStage<Value>: @unchecked Sendable { let value: Value }

/// The stage shaders compile once per launch. `warm` does that work away from
/// the main thread; the synchronous calls afterwards only look the result up.
@MainActor final class CompanionPipelineCache {
    static let shared = CompanionPipelineCache()
    nonisolated enum Variant: String, Sendable {
        case raster = ""
        case inlineRays = "#define COMPANION_RAYS 1\n"
        case computeRays = "#define COMPANION_COMPUTE_RAYS 1\n"
    }
    private var libraries: [Variant: MTLLibrary] = [:]
    private var pending: [Variant: Task<CompiledStage<MTLLibrary>, Error>] = [:]
    private var states: [String: MTLRenderPipelineState] = [:]
    private var kernels: [String: MTLComputePipelineState] = [:]
    private var deviceID: UInt64?
    #if DEBUG
    // Preserve the same shader body while isolating argument-table
    // instrumentation from individual texture validation on the simulator.
    let directTextures = ProcessInfo.processInfo.arguments.contains("-companion-direct-textures")
    #else
    let directTextures = false
    #endif

    private func adopt(_ device: MTLDevice) {
        guard deviceID != device.registryID else { return }
        deviceID = device.registryID
        libraries.removeAll()
        pending.removeAll()
        states.removeAll()
        kernels.removeAll()
    }

    nonisolated private static func build(_ device: MTLDevice, root: URL, variant: Variant, suffix: String, direct: Bool) throws -> MTLLibrary {
        let code = try CompanionStage.shaderSource(in: root) + suffix
        let prefix = direct ? "#define COMPANION_DIRECT_TEXTURES 1\n" : ""
        return try device.makeLibrary(source: prefix + variant.rawValue + code, options: nil)
    }

    func library(_ device: MTLDevice, root: URL, variant: Variant = .raster) throws -> MTLLibrary {
        adopt(device)
        if let hit = libraries[variant] { return hit }
        let result = try Self.build(device, root: root, variant: variant, suffix: CompanionSurfaceQuery.alphaSource, direct: directTextures)
        libraries[variant] = result
        return result
    }

    /// Two stages that open together share one compile.
    func compiled(_ device: MTLDevice, root: URL, variant: Variant = .raster) async throws -> MTLLibrary {
        adopt(device)
        if let hit = libraries[variant] { return hit }
        let suffix = CompanionSurfaceQuery.alphaSource, direct = directTextures
        let gpu = CompiledStage(value: device)
        let work = pending[variant] ?? Task.detached(priority: .userInitiated) {
            CompiledStage(value: try Self.build(gpu.value, root: root, variant: variant, suffix: suffix, direct: direct))
        }
        pending[variant] = work
        defer { pending[variant] = nil }
        let result = try await work.value.value
        libraries[variant] = result
        return result
    }

    // This stage has only two fixed blend recipes, disabled and premultiplied.
    private func key(_ d: MTLRenderPipelineDescriptor, _ rays: Bool) -> String? {
        guard let vertex = d.vertexFunction, let fragment = d.fragmentFunction, let color = d.colorAttachments[0] else { return nil }
        return "\(vertex.name)/\(fragment.name)/\(color.pixelFormat.rawValue)/\(color.isBlendingEnabled)/\(d.depthAttachmentPixelFormat.rawValue)/\(rays)"
    }

    /// Compiles every pass and kernel at once, off the main thread. A failure is
    /// left for the caller that needs the product, which reports it.
    func warm(_ library: MTLLibrary, passes: [MTLRenderPipelineDescriptor], rays: Bool = false, kernels wanted: Bool = true) async {
        var jobs: [(String, CompiledStage<MTLRenderPipelineDescriptor>)] = []
        for pass in passes {
            guard let key = key(pass, rays), states[key] == nil, let copy = pass.copy() as? MTLRenderPipelineDescriptor else { continue }
            jobs.append((key, CompiledStage(value: copy)))
        }
        let known = Set(kernels.keys)
        let names = wanted ? library.functionNames.filter { !known.contains($0) } : []
        let source = CompiledStage(value: library)
        let (drawn, computed) = await Task.detached(priority: .userInitiated) {
            await withTaskGroup(of: (String, CompiledStage<MTLRenderPipelineState>?, CompiledStage<MTLComputePipelineState>?).self) { group in
                for (key, job) in jobs {
                    group.addTask { (key, (try? source.value.device.makeRenderPipelineState(descriptor: job.value)).map(CompiledStage.init), nil) }
                }
                for name in names {
                    group.addTask {
                        guard let function = source.value.makeFunction(name: name), function.functionType == .kernel else { return (name, nil, nil) }
                        return (name, nil, (try? source.value.device.makeComputePipelineState(function: function)).map(CompiledStage.init))
                    }
                }
                var drawn: [String: CompiledStage<MTLRenderPipelineState>] = [:]
                var computed: [String: CompiledStage<MTLComputePipelineState>] = [:]
                for await (key, pass, kernel) in group {
                    if let pass { drawn[key] = pass }
                    if let kernel { computed[key] = kernel }
                }
                return (drawn, computed)
            }
        }.value
        guard deviceID == library.device.registryID else { return }
        for (key, state) in drawn { states[key] = state.value }
        for (key, state) in computed { kernels[key] = state.value }
    }

    func pipeline(_ d: MTLRenderPipelineDescriptor, rayTracing: Bool = false) throws -> MTLRenderPipelineState {
        guard let vertex = d.vertexFunction, let key = key(d, rayTracing) else { throw YunaRig.Failure.missingKernel }
        if let hit = states[key], hit.device.registryID == vertex.device.registryID { return hit }
        let result: MTLRenderPipelineState
        do {
            result = try vertex.device.makeRenderPipelineState(descriptor: d)
        } catch {
            #if DEBUG
            print("Companion render pipeline failed", key, error)
            #endif
            throw error
        }
        states[key] = result
        return result
    }

    func kernel(_ function: MTLFunction) throws -> MTLComputePipelineState {
        if let hit = kernels[function.name], hit.device.registryID == function.device.registryID { return hit }
        let result = try function.device.makeComputePipelineState(function: function)
        kernels[function.name] = result
        return result
    }
}

/// Decides when the curtain may open: a complete frame alone is not enough,
/// the stage has to keep its pace for a moment as well.
nonisolated struct CompanionReveal {
    static let steady = 8
    static let patience = 1.5
    private var began: Double?
    private var last = 0.0
    private var run = 0

    /// Called for every frame the GPU finished with the final scene in it.
    mutating func frame(at now: Double, fps: Int) -> Bool {
        guard let began else { began = now; last = now; return false }
        run = now - last <= max(0.045, 1.6 / Double(max(1, fps))) ? run + 1 : 0
        last = now
        return run >= Self.steady || now - began >= Self.patience
    }
}
