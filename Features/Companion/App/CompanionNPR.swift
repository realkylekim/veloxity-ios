@preconcurrency import Metal
import Foundation
import simd

/// Values are linear RGB. Widths are in pixels at 1,480 px portrait height.
/// All fields shared with MSL use whole float4s, including the per-draw overrides.
struct CompanionArt {
    typealias V = SIMD4<Float>
    struct Palette {
        var warm: V = [1, 0.58, 0.38, 0.56]
        var cool: V = [0.38, 0.76, 1, 0.84]
        var rim: V = [5.7, 0.18, 1.02, 0.21] // width, softness, falloff, direction gate
        var shadow: V = [0.57, 0.55, 0.78, 0.56]
        var grade: V = [1.01, 1.0, 0.57, 0.007] // contrast, saturation, highlight knee, black lift
        var key: V = [1.08, 1.01, 0.96, 0.82]
        var camera: V = .zero // projected scale, quality, art proof stage, reserved
        var headUp: V = .zero
    }
    struct Brush {
        var edge: V = [1.0, 1.04, 0.68, 0.88] // hull, internal line, ink strength, rim
        var shade: V = [-0.26, 0.18, 0.59, 0.123]
        var diffuse: V = [0.28, 0.51, 0.81, 1]
        var gloss: V = [0.38, 0.71, 0.89, 0.08]
        var rimRamp: V = [0.05, 0.31, 0.69, 0.09]
        var highlights: V = [0.14, 0.32, 0.14, 0.018] // energy, primary width, secondary width, shift
        var tint: V = [0.115, 0.073, 0.185, 0.28] // colored ink and authored ink blend
        var response: V = [1, 1, 1, 1] // shadow hue strength, chroma, key, bounce
    }
    var palette = Palette()
    private(set) var brushes = [Brush](repeating: Brush(), count: 12)
    init(_ look: CompanionCharacter) {
        brushes[1].shade = [-0.19, 0.32, 0.69, 0.102]
        brushes[1].diffuse = [0.27, 0.48, 0.78, 1.01]
        brushes[1].highlights = [0.11, 0.42, 0.20, 0.03]
        brushes[2].edge = [0, 1.05, 0.71, 0.22]
        brushes[2].shade = [0.14, 0.43, 0.78, 0.09]
        brushes[2].diffuse = [0.59, 0.73, 0.90, 1.072]
        brushes[2].response = [0.57, 1.022, 1.023, 0.92]
        brushes[2].tint = [0.30, 0.075, 0.13, 0.08]
        brushes[2].highlights = [0.029, 0.28, 0.1, 0]
        brushes[3].edge = [0.76, 0.83, 0.57, 0.76]
        brushes[3].diffuse = [0.33, 0.51, 0.83, 1.02]
        brushes[3].tint = [0.42, 0.11, 0.19, 0.19]
        brushes[3].response.x = 0.73
        brushes[3].highlights = [0.048, 0.28, 0.12, 0]
        brushes[4].highlights = [0.92, 0.084, 0.05, 0.04]
        brushes[4].edge = [0.98, 0.89, 0.69, 1.07]
        brushes[5].highlights = [0.69, 0.24, 0.10, 0]
        brushes[6].edge = [1.15, 1.32, 0.86, 1.12]
        brushes[6].shade = [-0.09, 0.29, 0.67, 0.103]
        brushes[6].diffuse = [0.31, 0.50, 0.76, 1.015]
        brushes[6].gloss = [0.27, 0.59, 0.86, 0.078]
        brushes[7].edge = [0.87, 0.95, 0.60, 0.94]
        brushes[7].shade = [-0.18, 0.20, 0.57, 0.15]
        brushes[7].diffuse = [0.30, 0.55, 0.77, 1.04]
        brushes[8].edge = [1.1, 0.99, 0.73, 0.79]
        brushes[8].shade = [-0.28, 0.23, 0.68, 0.095]
        brushes[8].diffuse = [0.24, 0.40, 0.73, 0.96]
        brushes[4].tint = [0.18, 0.078, 0.085, 0.19]
        brushes[7].tint = [0.14, 0.084, 0.22, 0.25]
        brushes[8].tint = [0.10, 0.069, 0.14, 0.31]
        brushes[4].shade = [-0.35, 0.08, 0.66, 0.064]
        brushes[4].diffuse = [0.20, 0.53, 0.70, 0.93]
        brushes[7].highlights = [0.17, 0.26, 0.10, 0.16]
        brushes[8].highlights = [0.16, 0.21, 0.09, 0.08]
        brushes[9].highlights = [0.62, 0.13, 0.052, 0.11]
        for i in [5, 10, 11] { brushes[i].edge = [0, 0, 0, 0] }
        switch look {
        case .lumine, .ribbon:
            palette.shadow = [0.61, 0.49, 0.88, 0.65]
            palette.key = [1.04, 1.015, 1, 0.86]
            brushes[6].highlights = [0.48, 0.129, 0.065, 0.060]
            brushes[6].shade = [-0.04, 0.39, 0.78, 0.136]
            brushes[6].tint = [0.20, 0.083, 0.105, 0.15]
            brushes[6].response = [1.06, 0.74, 0.83, 0.81]
            if look == .ribbon {
                palette.cool = [0.57, 0.78, 1.0, 0.36]
                brushes[7].highlights = [0.15, 0.32, 0.14, 0.08]
                brushes[9].edge = [0.50, 0.49, 0.31, 0.55]
            }
        }
    }
}

#if DEBUG
import Foundation
import CoreFoundation

/// Launch with -companion-npr-tune and atomically replace tmp/NPR.json in the app
/// container. Simulator also accepts an absolute file path after the flag.
/// {"pass":16,"palette":{"rim":[3,0.2,1.3,0.25]},"brushes":{"6":{"highlights":[0.38,0.11,0.05,0.08]}}}
/// Passes 15–18 show diffuse, specular, visible topology and strand tangent. Save {} to restore this look.
@MainActor final class CompanionArtTuner {
    private let url: URL?
    private var nextPoll = -Double.infinity
    private var pending = false
    private var lastRead: Data?
    private var changed = false
    private(set) var pass: Int?

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        guard let flag = arguments.firstIndex(of: "-companion-npr-tune") else { url = nil; return }
        #if targetEnvironment(simulator)
        if arguments.indices.contains(flag + 1), arguments[flag + 1].hasPrefix("/") {
            url = URL(fileURLWithPath: arguments[flag + 1])
            return
        }
        #endif
        url = FileManager.default.temporaryDirectory.appendingPathComponent("NPR.json")
    }

    func update(_ art: inout CompanionArt, look: CompanionCharacter, time: Double) -> Int? {
        guard let url else { return nil }
        if time >= nextPoll, !pending {
            pending = true
            nextPoll = time + 0.2
            Task { [weak self] in
                let data = await Task.detached(priority: .utility) { () -> Data? in
                    guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                          let file = try? FileHandle(forReadingFrom: url) else { return nil }
                    defer { try? file.close() }
                    return try? file.read(upToCount: 65537)
                }.value
                guard let self else { return }
                pending = false
                if let data, data != lastRead { lastRead = data; changed = true }
            }
        }
        if changed, let lastRead {
            changed = false
            do { try apply(lastRead, to: &art, look: look) }
            catch { print("Companion NPR override rejected", error) }
        }
        return pass
    }

    // Build from the look each time so deleted fields reset. A malformed save
    // never replaces either the last good pass or part of the uniform block.
    func apply(_ data: Data, to art: inout CompanionArt, look: CompanionCharacter) throws {
        var candidate = CompanionArt(look)
        let view = try candidate.loadOverrides(data)
        art = candidate
        pass = view
    }
}

private extension CompanionArt {
    enum OverrideError: Error { case invalid(String) }

    mutating func loadOverrides(_ data: Data) throws -> Int? {
        guard data.count <= 65536, let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              root.keys.allSatisfy({ ["pass", "palette", "brushes"].contains($0) }),
              let colors = (root["palette"] ?? [String: Any]()) as? [String: Any],
              let layers = (root["brushes"] ?? [String: [String: Any]]()) as? [String: [String: Any]] else {
            throw OverrideError.invalid("document")
        }
        func vector(_ key: String, _ raw: Any) throws -> V {
            guard let a = raw as? [NSNumber], a.count == 4,
                  a.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() && $0.floatValue.isFinite }) else {
                throw OverrideError.invalid(key)
            }
            return V(a[0].floatValue, a[1].floatValue, a[2].floatValue, a[3].floatValue)
        }
        for (key, raw) in colors {
            let v = try vector(key, raw)
            guard v.min() >= 0, v.max() <= 3 || key == "rim" else { throw OverrideError.invalid(key) }
            switch key {
            case "warm": palette.warm = v
            case "cool": palette.cool = v
            case "rim" where v.x <= 12 && v.y <= 0.5 && (0.1...5).contains(v.z) && v.w < 0.95: palette.rim = v
            case "shadow" where v.w <= 1: palette.shadow = v
            case "grade" where v.x >= 0.1 && v.z >= 0.1 && v.w <= 0.2: palette.grade = v
            case "key": palette.key = v
            default: throw OverrideError.invalid(key)
            }
        }
        for (name, fields) in layers {
            guard let i = Int(name), String(i) == name, (1..<brushes.count).contains(i) else {
                throw OverrideError.invalid(name)
            }
            for (key, raw) in fields {
                let v = try vector(key, raw)
                let positive = v.min() >= 0 && v.max() <= 3
                let cuts = v.x < v.y && v.y < v.z && v.z <= 1 && (0.001...0.8).contains(v.w)
                switch key {
                case "edge" where positive && v.z <= 1: brushes[i].edge = v
                case "shade" where cuts && v.x >= -1: brushes[i].shade = v
                case "diffuse" where positive && v.x <= v.y && v.y <= v.z && v.z <= v.w: brushes[i].diffuse = v
                case "gloss" where cuts && positive: brushes[i].gloss = v
                case "rimRamp" where cuts && positive: brushes[i].rimRamp = v
                case "highlights" where (0...3).contains(v.x) && (0.001...1).contains(v.y)
                    && (0.001...1).contains(v.z) && abs(v.w) <= 1: brushes[i].highlights = v
                case "tint" where positive && v.max() <= 1: brushes[i].tint = v
                case "response" where positive: brushes[i].response = v
                default: throw OverrideError.invalid(key)
                }
            }
        }
        guard let raw = root["pass"] else { return nil }
        guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              let view = Int(exactly: n.doubleValue), (0...18).contains(view) else { throw OverrideError.invalid("pass") }
        return view
    }
}
#endif

/// A material's eight atlas references are invariant across passes and poses.
/// Draws in the shadow and visibility passes only need the opacity texture.
@MainActor fileprivate struct CompanionMaterialTable {
    let arguments: MTLBuffer
    let offsets: [Int: Int]
    let textures: [MTLResource]

    init(_ library: MTLLibrary, asset: YunaAsset) throws {
        guard let function = library.makeFunction(name: "companionAnimeFragment") else {
            throw YunaRig.Failure.missingKernel
        }
        let writer = function.makeArgumentEncoder(bufferIndex: 6)
        let alignment = max(256, writer.alignment)
        let stride = (writer.encodedLength + alignment - 1) / alignment * alignment
        guard let table = library.device.makeBuffer(length: stride * asset.draws.count, options: .storageModeShared)
        else { throw YunaRig.Failure.allocation }
        table.label = "NPR immutable material textures"
        var unique = Set<ObjectIdentifier>()
        var resources = [MTLResource]()
        var indices = [Int: Int]()
        for (index, item) in asset.draws.enumerated() {
            guard item.textures.count >= 8 else { throw YunaRig.Failure.invalidAsset }
            writer.setArgumentBuffer(table, offset: index * stride)
            indices[item.part.offset] = index * stride
            for (slot, map) in item.textures.prefix(8).enumerated() {
                writer.setTexture(map, index: slot)
                if unique.insert(ObjectIdentifier(map)).inserted { resources.append(map) }
            }
        }
        arguments = table
        offsets = indices
        textures = resources
    }
}

/// Each slot is writable only after its own GPU completion. A skipped frame
/// releases the slot immediately. A saturated GPU never stalls the UI thread.
@MainActor final class CompanionFrameSlot {
    let uniforms: MTLBuffer
    private let available = DispatchSemaphore(value: 1)
    init(device: MTLDevice) throws {
        guard let buffer = device.makeBuffer(length: MemoryLayout<NativePortraitRenderer.Frame>.stride,
                                             options: [.storageModeShared, .cpuCacheModeWriteCombined])
        else { throw YunaRig.Failure.allocation }
        uniforms = buffer
        buffer.label = "NPR frame constants"
    }
    func acquire() -> Bool { available.wait(timeout: .now()) == .success }
    func write(_ frame: inout NativePortraitRenderer.Frame) {
        withUnsafeBytes(of: &frame) { bytes in
            uniforms.contents().copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
    }
    func release() { available.signal() }
    func releaseAfter(_ command: MTLCommandBuffer) {
        command.addCompletedHandler { [available] _ in available.signal() }
    }
}

/// Visibility reuses scene depth before the HDR pass clears it. No read/write
/// aliasing inside an encoder. The output contains warm/cool weights, ink and AO.
@MainActor final class CompanionNPR {
    let visibility: MTLRenderPipelineState
    let anime: MTLRenderPipelineState
    private let contour: MTLRenderPipelineState
    private let prefilter: MTLComputePipelineState
    private let frameSlots: [CompanionFrameSlot]
    private var nextSlot = 0
    fileprivate let materials: CompanionMaterialTable?
    let environment: MTLTexture
    private(set) var normals: MTLTexture?
    private(set) var edges: MTLTexture?
    var profile: CompanionArt
    init(library: MTLLibrary, anime: MTLRenderPipelineState, look: CompanionCharacter, asset: YunaAsset) throws {
        self.anime = anime
        self.profile = CompanionArt(look)
        materials = CompanionPipelineCache.shared.directTextures ? nil : try CompanionMaterialTable(library, asset: asset)
        frameSlots = try (0..<3).map { _ in try CompanionFrameSlot(device: library.device) }
        guard let function = library.makeFunction(name: "companionPrefilterStage") else { throw YunaRig.Failure.missingKernel }
        prefilter = try CompanionPipelineCache.shared.kernel(function)
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba16Float
        d.width = 64
        d.height = 32
        d.depth = 4
        d.storageMode = .private
        d.usage = [.shaderWrite, .shaderRead]
        guard let texture = library.device.makeTexture(descriptor: d) else { throw YunaRig.Failure.allocation }
        texture.label = "NPR prefiltered stage radiance by roughness"
        environment = texture
        let passes = Self.passes(library)
        visibility = try CompanionPipelineCache.shared.pipeline(passes[0])
        contour = try CompanionPipelineCache.shared.pipeline(passes[1])
    }

    static func passes(_ library: MTLLibrary) -> [MTLRenderPipelineDescriptor] {
        [("companionPortraitVertex", "companionVisibilityFragment", "NPR visibility", MTLPixelFormat.depth32Float),
         ("companionCompositeVertex", "companionRimFragment", "NPR directional rim and ink", .invalid)].map { vertex, fragment, label, depth in
            let d = MTLRenderPipelineDescriptor()
            d.label = label
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = .rgba8Unorm
            d.depthAttachmentPixelFormat = depth
            return d
        }
    }

    func reset() { normals = nil; edges = nil }

    func acquire() -> CompanionFrameSlot? {
        for _ in frameSlots.indices {
            let slot = frameSlots[nextSlot]
            nextSlot = (nextSlot + 1) % frameSlots.count
            if slot.acquire() { return slot }
        }
        return nil
    }

    func updateProbe(_ command: MTLCommandBuffer, light: MTLTexture, frame: inout NativePortraitRenderer.Frame) -> Bool {
        guard let e = command.makeComputeCommandEncoder() else { return false }
        e.label = "NPR roughness-filtered reflection probe"
        e.setComputePipelineState(prefilter)
        e.setTexture(light, index: 0)
        e.setTexture(environment, index: 1)
        e.setBytes(&frame, length: MemoryLayout<NativePortraitRenderer.Frame>.stride, index: 0)
        e.dispatchThreadgroups(.init(width: 8, height: 4, depth: 4),
                               threadsPerThreadgroup: .init(width: 8, height: 8, depth: 1))
        e.endEncoding()
        return true
    }

    func traceContour(_ command: MTLCommandBuffer, state: MTLComputePipelineState,
                      mesh: MTLAccelerationStructure, depth: MTLTexture, constants: MTLBuffer,
                      viewProjection: simd_float4x4) -> Bool {
        guard let edges, let normals, let e = command.makeComputeCommandEncoder() else { return false }
        e.label = "NPR compute ray contour visibility"
        e.setComputePipelineState(state)
        e.setTexture(edges, index: 0)
        e.setTexture(normals, index: 1)
        e.setTexture(depth, index: 2)
        e.setBuffer(constants, offset: 0, index: 0)
        var inverse = viewProjection.inverse
        e.setBytes(&inverse, length: MemoryLayout<simd_float4x4>.stride, index: 1)
        e.setAccelerationStructure(mesh, bufferIndex: 2)
        e.dispatchThreadgroups(.init(width: (edges.width+7)/8, height: (edges.height+7)/8, depth: 1),
                               threadsPerThreadgroup: .init(width: 8, height: 8, depth: 1))
        e.endEncoding()
        return true
    }

    func prepare(_ depth: MTLTexture, writableEdges: Bool = false) -> MTLRenderPassDescriptor? {
        if normals?.width != depth.width || normals?.height != depth.height || edges == nil ||
            (writableEdges && edges?.usage.contains(.shaderWrite) != true) {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                width: depth.width, height: depth.height, mipmapped: false)
            d.storageMode = .private
            d.usage = [.shaderRead, .renderTarget]
            normals = depth.device.makeTexture(descriptor: d)
            normals?.label = "NPR view normals, primitive group, material"
            if writableEdges { d.usage.insert(.shaderWrite) }
            edges = depth.device.makeTexture(descriptor: d)
            edges?.label = "NPR warm / cool / ink / contact"
        }
        guard let normals, edges != nil else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = normals
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .store
        return pass
    }

    func illuminate(_ command: MTLCommandBuffer, depth: MTLTexture, frame: inout NativePortraitRenderer.Frame) -> Bool {
        guard let edges, let normals else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = edges
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let e = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        e.label = "NPR 2 • occlusion-aware dual rim, depth and normal ink"
        e.setRenderPipelineState(contour)
        e.setFragmentTexture(depth, index: 0)
        e.setFragmentTexture(normals, index: 1)
        e.setFragmentBytes(&frame, length: MemoryLayout<NativePortraitRenderer.Frame>.stride, index: 0)
        e.setFragmentBytes(&profile.palette, length: MemoryLayout<CompanionArt.Palette>.stride, index: 1)
        profile.brushes.withUnsafeBytes { e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2) }
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
        return true
    }
}

/// Sample four small patches in the rendered scene. No drawable readback.
/// A dead band avoids repeated SwiftUI updates when fine strands cross the dock.
@MainActor final class CompanionDockMeter {
    private let pipeline: MTLComputePipelineState
    private let value: MTLBuffer
    private var last = -Double.infinity
    private var pending = false

    init(library: MTLLibrary) throws {
        guard let function = library.makeFunction(name: "companionDockMeter") else {
            throw YunaRig.Failure.missingKernel
        }
        pipeline = try CompanionPipelineCache.shared.kernel(function)
        guard let buffer = library.device.makeBuffer(length: 64 * MemoryLayout<SIMD2<Float>>.stride, options: .storageModeShared)
        else { throw YunaRig.Failure.allocation }
        value = buffer
    }

    func sample(_ command: MTLCommandBuffer, frame: inout NativePortraitRenderer.Frame,
                hdr: MTLTexture, background: MTLTexture, time: Double, graphics: CompanionGraphics) {
        let value = self.value
        guard !pending, time - last > 0.22,
              let e = command.makeComputeCommandEncoder() else { return }
        e.label = "Companion glass contrast"
        e.setComputePipelineState(pipeline)
        e.setTexture(hdr, index: 0)
        e.setTexture(background, index: 1)
        e.setBytes(&frame, length: MemoryLayout<NativePortraitRenderer.Frame>.stride, index: 0)
        e.setBuffer(value, offset: 0, index: 1)
        let stage = graphics.glassRegions[0]
        let zones = graphics.glassRegions.dropFirst().map { r -> SIMD4<Float> in
            guard stage.width > 1, stage.height > 1, r.width > 0, r.height > 0 else { return .zero }
            return [Float((r.midX - stage.minX) / stage.width), Float((r.midY - stage.minY) / stage.height),
                    Float(r.width / stage.width), Float(r.height / stage.height)]
        }
        zones.withUnsafeBytes { e.setBytes($0.baseAddress!, length: $0.count, index: 2) }
        e.dispatchThreadgroups(.init(width: 2, height: 1, depth: 1),
                               threadsPerThreadgroup: .init(width: 32, height: 1, depth: 1))
        e.endEncoding()
        last = time
        pending = true
        command.addCompletedHandler { [weak self, weak graphics] cb in
            let success = cb.status == .completed
            guard success else {
                DispatchQueue.main.async { self?.pending = false }
                return
            }
            let data = value.contents().assumingMemoryBound(to: SIMD2<Float>.self)
            let patches = (0..<4).map { index -> SIMD3<Float> in
                let samples = UnsafeBufferPointer(start: data.advanced(by: index * 16), count: 16)
                let levels = samples.map(\.x).sorted()
                return [levels[4], levels[11], samples.map(\.y).reduce(0, +) / 16]
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.pending = false
                guard let graphics else { return }
                var ink = graphics.headerInk
                for i in 0..<3 {
                    let patch = patches[i]
                    // Isolated bright streaks get a slightly darker backing.
                    // Change ink polarity only if most of the area is bright.
                    let busy = patch.y - patch.x + 0.16 * patch.z > (ink[i] == 2 ? 0.22 : 0.32)
                    ink[i] = patch.x > (ink[i] == 1 ? 0.57 : 0.68) ? 1 : busy ? 2 : 0
                }
                if graphics.headerInk != ink { graphics.headerInk = ink }
                let dock = patches[3]
                let bright = (dock.x * 0.64 + dock.y * 0.36) > (graphics.composerIsBright ? 0.47 : 0.60)
                if graphics.composerIsBright != bright { graphics.composerIsBright = bright }
            }
        }
    }
}


/// The light-space shadow, camera-space visibility and HDR material passes
/// share the skinned vertex buffer and identical primitive/alpha ordering.
@MainActor struct CompanionSurfacePass {
    typealias Frame = NativePortraitRenderer.Frame
    let constants: MTLBuffer
    let depth: MTLDepthStencilState?
    let transparentDepth: MTLDepthStencilState?
    let sampler: MTLSamplerState?
    let graphics: CompanionGraphics

    func encode(_ command: MTLCommandBuffer, pass: MTLRenderPassDescriptor,
                               asset: YunaAsset, state: MTLRenderPipelineState, frame: inout Frame,
                               shadow: MTLTexture?, rays: MTLAccelerationStructure?, pixelsPerMeter: Float = 0,
                               art: CompanionNPR? = nil, visibility: Bool = false) -> Bool {
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        defer { encoder.endEncoding() }
        encoder.label = visibility ? "NPR 1 • skinned visibility, linear depth source" :
            shadow == nil ? "Companion cutout shadows" :
            art != nil ? "NPR 3 • painted bands, rim, ink, hull and groom" : "Companion native HDR materials"
        encoder.setRenderPipelineState(state)
        encoder.setDepthStencilState(depth)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(asset.points, offset: 0, index: 0)
        encoder.setVertexBuffer(constants, offset: 0, index: 2)
        encoder.setFragmentSamplerState(sampler, index: 0)
        if let shadow {
            encoder.setFragmentBuffer(constants, offset: 0, index: 0)
            encoder.setFragmentTexture(shadow, index: asset.rig.version == 3 ? 5 : 10)
            if let rays { encoder.setFragmentAccelerationStructure(rays, bufferIndex: 2) }
        }
        if let art, !visibility, shadow != nil {
            encoder.setFragmentBytes(&art.profile.palette, length: MemoryLayout<CompanionArt.Palette>.stride, index: 4)
            encoder.setFragmentTexture(art.edges, index: 9)
            encoder.setFragmentTexture(art.environment, index: 10)
            if let table = art.materials {
                encoder.useResources(table.textures, usage: .read, stages: .fragment)
            }
        }
        func sheer(_ item: YunaAsset.Draw) -> Bool {
            art != nil && item.isVeil
        }
        func draw(_ item: YunaAsset.Draw, edge: Bool = false, outline: Bool = false) {
            #if DEBUG
            if graphics.isolatedMaterial > 0 && graphics.isolatedMaterial != Int(item.paint.tint.w) { return }
            #endif
            var material = item.material
            if visibility { material.z = Float(item.group) }
            material.w = outline ? -1 : sheer(item) ? 2 : edge ? 1 : 0
            encoder.setFragmentBytes(&material, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
            if shadow == nil {
                encoder.setFragmentTexture(item.textures[item.part.kind >= 10 ? 0 : 3], index: 3)
            } else {
                var paint = item.paint
                var width: Float = outline ? paint.maps.z : 0
                if let art, !visibility {
                    if let fabric = item.fabric { paint.specular = fabric.substrate }
                    var brush = art.profile.brushes[min(11, max(0, Int(paint.tint.w)))]
                    encoder.setFragmentBytes(&brush, length: MemoryLayout<CompanionArt.Brush>.stride, index: 5)
                    if outline {
                        width = brush.edge.x * (0.92 + 0.24 * min(1, paint.maps.z)) * art.profile.palette.camera.x
                    }
                }
                encoder.setVertexBytes(&width, length: MemoryLayout<Float>.stride, index: 3)
                if item.part.toon != nil {
                    encoder.setFragmentBytes(&paint, length: MemoryLayout<YunaAsset.PaintedMaterial>.stride, index: 3)
                }
                if visibility {
                    encoder.setFragmentTexture(item.textures[0], index: 0)
                } else if let table = art?.materials, let offset = table.offsets[item.part.offset] {
                    encoder.setFragmentBuffer(table.arguments, offset: offset, index: 6)
                } else {
                    for (slot, map) in item.textures.prefix(8).enumerated() {
                        encoder.setFragmentTexture(map, index: slot > 4 ? slot+1 : slot)
                    }
                }
            }
            encoder.drawIndexedPrimitives(type:.triangle, indexCount:item.part.count, indexType:.uint32,
                indexBuffer:asset.indices, indexBufferOffset:item.part.offset*4)
        }
        if shadow == nil {
            for item in asset.draws where item.part.castsShadow && !sheer(item) { draw(item) }
        } else {
            for item in asset.draws where !item.part.translucent && !item.part.cutout && !sheer(item) { draw(item) }
            for item in asset.draws where item.part.cutout { draw(item) }
            if visibility { return true }
            #if DEBUG
            if art != nil && frame.grade.z == 17 {
                // Rasterize the actual triangle edges against the filled front surface.
                // A small slope bias keeps rear hair cards out of the diagram.
                encoder.setTriangleFillMode(.lines)
                encoder.setDepthBias(-2, slopeScale: -0.6, clamp: -0.0001)
                encoder.setDepthStencilState(transparentDepth)
                for item in asset.draws where !sheer(item) { draw(item, edge: true) }
                return true
            }
            #endif
            if asset.rig.version == 3 && (frame.grade.z == 0 || frame.grade.z == 11) {
                encoder.setFrontFacing(.counterClockwise)
                encoder.setCullMode(.front)
                for item in asset.draws where item.part.name != asset.fur?.materialName && !sheer(item) {
                    if let art {
                        guard art.profile.palette.camera.z >= 3, art.profile.brushes[min(11, max(0, Int(item.paint.tint.w)))].edge.x > 0 else { continue }
                    } else if item.paint.maps.z <= 0.15 { continue }
                    draw(item, outline: true)
                }
                encoder.setCullMode(.none)
            }
            encoder.setDepthStencilState(transparentDepth)
            for item in asset.draws where item.part.translucent { draw(item) }
            if art != nil {
                for index in asset.orderedVeils(frame.viewProjection) { draw(asset.draws[index]) }
            }
            for item in asset.draws where item.part.cutout { draw(item,edge:true) }
            var isolated = 0
            #if DEBUG
            isolated = graphics.isolatedMaterial
            #endif
            if frame.grade.z >= 9 || (art != nil && frame.grade.z == 2) || (art?.profile.palette.camera.z ?? 5) < 5 { return true }
            if asset.fur != nil { encoder.setVertexBuffer(asset.physics.output, offset: 0, index: 4) }
            asset.fur?.encode(encoder, quality: Int(frame.surfaceOptions.y),
                              pixelsPerMeter: pixelsPerMeter, isolatedMaterial: isolated)
        }
        return true
    }
}
