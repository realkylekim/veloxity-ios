import Foundation
import MetalKit
import simd

/// All lengths in the manifest are element counts. Only the loader converts to byte offsets.
struct YunaRig: Decodable {
    /// PMX diffuse paint can represent both the substrate and the garment.
    /// A fitted layer shares its depth with the body. A separate veil instead
    /// uses the part opacity and is composited over the opaque pass.
    struct Nylon: Decodable {
        enum Warp: String, Decodable { case u, v }
        let warp: Warp
        let opticalDepth: Float
        let restArea: Float   // square metres per square UV at rest
        let skin: SIMD3<Float>? // linear colour, ignored for a free-hanging veil

        var signedDepth: Float { warp == .u ? opticalDepth : -opticalDepth }
        var substrate: SIMD4<Float> { SIMD4(skin ?? .zero, restArea) }
        var isValid: Bool {
            let rgb = skin ?? .zero
            return (0.05...10).contains(opticalDepth) && (0.0001...1000).contains(restArea)
                && rgb.min() >= 0 && rgb.max() <= 1
        }

        static func profile(for part: Part) -> Self? {
            guard let toon = part.toon, toon.layer == 1 || toon.layer == 7,
                  let fabric = toon.nylon, fabric.isValid else { return nil }
            return fabric
        }
    }
    struct Toon: Decodable {
        let diffuse, ambient, spec: SIMD3<Float>
        let edge: SIMD4<Float>
        let power, width: Float
        let region, mode, flags, toon, layer: Int
        let brdf: SIMD4<Float>
        let microstructure: SIMD4<Float>?
        let nylon: Nylon?
    }
    struct Part: Decodable {
        let toon: Toon?
        let name: String
        let kind: Int
        let offset: Int
        let count: Int
        let opacity: Float?
        var cutout: Bool { kind == 2 || kind == 4 || kind == 6 }
        var translucent: Bool { kind == 8 || kind == 9 }
        var castsShadow: Bool { !translucent && kind != 3 && kind != 7 }
        // Trace solid clothing and skin. Hair cards and eye decals use raster coverage.
        var rayOpaque: Bool { kind == 1 || kind == 13 || kind == 10 || (kind == 11 && toon?.layer == 2) }
    }
    let artDirection: SIMD4<Float>?
    let framing: String?
    // Missing age metadata is not an assertion about the character's age.
    let adultCharacter: Bool?
    let crown: Float
    let version, vertices, indices, deltas, liveCount: Int
    let names, morphs: [String]
    let parents: [Int]
    let bind: [[Float]]
    let rest: [SIMD3<Float>]
    let guides: [YunaGuide]
    let parts: [Part]

    enum Failure: Error { case invalidAsset, missingMap(String), invalidBuffer(String), missingKernel, allocation }
    static func read(_ root: URL, character: CompanionCharacter = .lumine) throws -> Self {
        let rig = try JSONDecoder().decode(Self.self, from: Data(contentsOf: character.manifest(in: root)))
        let n = rig.names.count
        let cc5 = rig.version == 4
        let kinds = cc5 ? Set(1...9).union([13]) : Set(10...12)
        guard rig.version == (cc5 ? 4 : 3), (1...128).contains(n), Set(rig.names).count == n,
              rig.rest.count == n, rig.parents.count == n, rig.bind.count == n,
              rig.bind.allSatisfy({ $0.count == 16 && $0.allSatisfy(\.isFinite) }),
              rig.parents.enumerated().allSatisfy({ $0.element >= -1 && $0.element < $0.offset }),
              (1...1_000_000).contains(rig.vertices), (3...8_000_000).contains(rig.indices),
              (1...25_000_000).contains(rig.deltas), (1...1024).contains(rig.morphs.count),
              rig.liveCount >= 0, rig.liveCount <= rig.morphs.count, Set(rig.morphs).count == rig.morphs.count,
              rig.names.contains("CC_Base_Head"), rig.names.contains("CC_Base_L_Eye"),
              !rig.guides.isEmpty, rig.guides.allSatisfy({ (0...2).contains($0.kind) }),
              rig.parts.contains(where: { cc5 ? $0.name == "Std_Skin_Head" : $0.kind == 11 }),
              (1...2.5).contains(rig.crown),
              cc5 || (rig.artDirection != nil && rig.parts.allSatisfy { $0.toon != nil }),
              !cc5 || rig.framing == "shoulders" || rig.parts.contains(where: { $0.kind == 13 }),
              rig.parts.allSatisfy({ kinds.contains($0.kind) && $0.offset >= 0 && $0.count > 0 &&
                  $0.count.isMultiple(of: 3) && $0.offset <= rig.indices - $0.count })
        else { throw Failure.invalidAsset }
        return rig
    }
}

@MainActor final class YunaAsset {
    // Matches PaintedMaterial in NativeCharacter.metal.txt.
    struct PaintedMaterial {
        var brdf = SIMD4<Float>(repeating: 0)
        var tint = SIMD4<Float>(repeating: 1)
        var ambient = SIMD4<Float>(repeating: 0)
        var specular = SIMD4<Float>(repeating: 0)
        var edge = SIMD4<Float>(repeating: 0)
        var maps = SIMD4<Float>(repeating: 0)
        // Threads per UV, slope, roughness contrast and directional reflectance.
        var weave = SIMD4<Float>(repeating: 0)
        // Positive and negative head-X iris islands, centre then radii in UV.
        // Keep catchlight and outline islands outside the lens warp.
        var irisPositive = SIMD4<Float>.zero
        var irisNegative = SIMD4<Float>.zero

        mutating func finish(_ toon: YunaRig.Toon, part: String, look: CompanionCharacter) {
            brdf = toon.brdf
            tint = SIMD4(toon.diffuse, Float(toon.layer))
            // Ribbon's PMX reuses a Japanese headset label for both irises
            // and the plush loops. Keep overrides scoped to this exact pack.
            if look == .ribbon {
                switch part {
                case "11-ヘッドホン": tint.w = 5; brdf = [0.23, 0, 0, 0.34]
                case "13-ヘッドホン": brdf = [0.85, 0, 0.29, 0.012]
                case "14-Yellow": tint.w = 7; brdf = [0.48, 0, 0.38, 0.19]
                default: break
                }
            }
            switch Int(tint.w) {
            case 1: weave = [430, 0.093, 0.086, 0.19]       // plain weave
            case 2: weave = [0, 0, 0, 0.014]               // untextured skin
            case 3: weave = [0, 0, 0, 0.026]
            case 4: weave = [620, 0.028, 0.041, 0.57]      // brushed trim
            case 6: weave = [226, 0.054, 0.064, 0.32]
            case 7: weave = [370, 0.047, 0.035, 0.66]
            case 8: weave = [345, 0.084, 0.095, 0.14]      // leather
            default: break
            }
            if look == .ribbon && part == "13-ヘッドホン" { weave = [320, 0.12, 0.11, -1] }
            if let authored = toon.microstructure, authored.min() >= 0, authored.x <= 4096,
               authored.y <= 1, authored.z <= 1, authored.w <= 1 { weave = authored }
            if tint.w == 5 {
                switch look {
                case .lumine, .ribbon:
                    irisPositive = [0.6555, 0.9067, 0.0844, 0.0893]
                    irisNegative = irisPositive
                }
            }
        }
    }
    struct Draw {
        let group: Int
        let paint: PaintedMaterial
        let part: YunaRig.Part
        let textures: [MTLTexture]
        let material: SIMD4<Float>
        let fabric: YunaRig.Nylon?
        var isVeil: Bool {
            part.toon != nil && (material.y < 0.999 || (fabric != nil && fabric?.skin == nil))
        }
    }
    /// A free translucent panel needs a camera-relative order even when only
    /// the wearer turns. Collapse indexed rest positions by joint once, then
    /// transport their centroid using the same skin palette as yunaSkin.
    /// Single-surface hosiery never enters this list or reads the GPU buffer.
    private struct Panel {
        let draw: Int
        let weights: [(Int, SIMD4<Float>)]
        var center = SIMD4<Float>.zero
    }
    private var panels = [Panel]()
    func orderedVeils(_ camera: simd_float4x4) -> [Int] {
        guard !panels.isEmpty else { return [] }
        // Clip w is positive axial distance for the Companion perspective lens.
        let z = camera.transpose.columns.3
        return panels.sorted {
            let a = dot(z, $0.center), b = dot(z, $1.center)
            return a == b ? $0.draw < $1.draw : a > b
        }.map(\.draw)
    }

    let headJoint: Int
    let eyeHeight: Float
    let rig: YunaRig
    let draws: [Draw]
    let motion: YunaMotion
    let generator: CompanionMotion?
    let physics: YunaPhysics
    let fur: CompanionFur?
    private let guideAxes, touchLayers: MTLBuffer
    let points, indices: MTLBuffer
    private let vertices, deltas: MTLBuffer
    private let pipeline: MTLComputePipelineState
    private let channels: [String: Int]
    private var weights: [Float]

    /// Decode each compressed atlas once per pack, off the display thread.
    /// Staging is immutable before publication to the main-actor rig.
    nonisolated struct Atlases: @unchecked Sendable {
        let maps: [String: [String: String]]
        let textures: [String: MTLTexture]

        init(device: MTLDevice, folder: URL) throws {
            let dir = folder.appendingPathComponent("Maps", isDirectory: true)
            maps = try JSONDecoder().decode([String: [String: String]].self,
                                            from: Data(contentsOf: dir.appendingPathComponent("maps.json")))
            let loader = MTKTextureLoader(device: device)
            var loaded = [String: MTLTexture]()
            for channels in maps.values {
                for file in channels.values where loaded[file] == nil && file.hasSuffix(".ktx") {
                    try Task.checkCancellation()
                    let texture = try loader.newTexture(URL: dir.appendingPathComponent(file), options: [
                        .textureUsage: MTLTextureUsage.shaderRead.rawValue,
                        .textureStorageMode: MTLStorageMode.private.rawValue
                    ])
                    texture.label = file
                    loaded[file] = texture
                }
            }
            textures = loaded
        }
    }

    /// The rig and its facial targets, decoded off the display thread.
    nonisolated struct Blueprint: @unchecked Sendable {
        let rig: YunaRig
        let base: Data
        let bank: OpenANIFacialBank?

        init(root: URL, character: CompanionCharacter) throws {
            rig = try YunaRig.read(root, character: character)
            let folder = character.folder(in: root)
            base = try Data(contentsOf: folder.appendingPathComponent("Delta.bin"), options: .mappedIfSafe)
            guard base.count == rig.deltas * 8 else { throw YunaRig.Failure.invalidBuffer("Delta") }
            bank = OpenANIFacialBank(folder: folder, names: rig.morphs, vertices: rig.vertices, base: base)
        }
    }

    init(device: MTLDevice, library: MTLLibrary, root: URL, character: CompanionCharacter = .lumine,
         prepared: Atlases? = nil, blueprint: Blueprint? = nil) throws {
        let plan = try blueprint ?? Blueprint(root: root, character: character)
        let rig = plan.rig
        guard let head = rig.names.firstIndex(of: "CC_Base_Head"),
              let eye = rig.names.firstIndex(of: "CC_Base_L_Eye") else { throw YunaRig.Failure.invalidAsset }
        headJoint = head
        eyeHeight = rig.rest[eye].y
        let folder = character.folder(in: root)
        self.rig = rig
        let baseDeltas = plan.base, bank = plan.bank
        let targets = bank?.names ?? rig.morphs
        channels = Dictionary(uniqueKeysWithValues: targets.enumerated().map { ($1, $0) })
        weights = Array(repeating: 0, count: targets.count)
        generator = CompanionMotion(root: root, folder: folder)
        motion = YunaMotion(names: rig.names, parents: rig.parents, rest: rig.rest, morphs: targets)
        physics = try YunaPhysics(device: device, library: library, guides: rig.guides, names: rig.names,
                                  rest: rig.rest, character: character, adultCharacter: rig.adultCharacter == true)
        // Differential of the rest guide for the inverse-transpose skin correction.
        var axes: [SIMD4<Float>] = []
        for g in rig.guides {
            for i in 0..<5 {
                axes.append(SIMD4(g.points[i+1] - g.points[i], Float(g.bone)))
            }
        }
        guard let axisBuffer = axes.withUnsafeBytes({ bytes in
            bytes.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: bytes.count, options: .storageModeShared) }
        }) else { throw YunaRig.Failure.allocation }
        axisBuffer.label = "Companion rest guide derivatives"
        guideAxes = axisBuffer
        guard let function = library.makeFunction(name: "yunaSkin") else { throw YunaRig.Failure.missingKernel }
        pipeline = try CompanionPipelineCache.shared.kernel(function)
        func buffer(_ name: String, _ size: Int) throws -> MTLBuffer {
            let data = try Data(contentsOf: folder.appendingPathComponent(name + ".bin"), options: .mappedIfSafe)
            guard data.count == size, size <= device.maxBufferLength, let buffer = data.withUnsafeBytes({ bytes in
                bytes.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: size, options: .storageModeShared) }
            }) else { throw YunaRig.Failure.invalidBuffer(name) }
            buffer.label = "Yuna " + name
            return buffer
        }
        vertices = try buffer("Vertex", rig.vertices * 84)
        motion.garment = OpenANIGarment(guides: rig.guides, names: rig.names, rest: rig.rest,
                                         vertices: UnsafeRawBufferPointer(start: vertices.contents(),
                                                                          count: vertices.length))
        let packed = bank?.deltas ?? baseDeltas
        guard packed.count <= device.maxBufferLength, let shapes = packed.withUnsafeBytes({ data in
            data.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: data.count, options: .storageModeShared) }
        }) else { throw YunaRig.Failure.invalidBuffer("FaceTargets") }
        bank?.install(into: UnsafeMutableRawBufferPointer(start: vertices.contents(), count: vertices.length))
        shapes.label = "Companion facial targets"
        deltas = shapes
        indices = try buffer("Index", rig.indices * 4)
        guard let output = device.makeBuffer(length: rig.vertices * 36, options: .storageModePrivate)
        else { throw YunaRig.Failure.allocation }
        output.label = "Yuna skinned surface"
        points = output
        let dir = folder.appendingPathComponent("Maps", isDirectory: true)
        let atlases = try prepared ?? Atlases(device: device, folder: folder)
        let maps = atlases.maps
        let loader = MTKTextureLoader(device: device)
        var cache = atlases.textures
        func constant(_ value: [UInt8]) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
            guard let t = device.makeTexture(descriptor: desc) else { throw YunaRig.Failure.allocation }
            value.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0,0,1,1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 4) }
            return t
        }
        let white = try constant([255,255,255,255]), flat = try constant([128,128,255,255])
        let gray = try constant([128,128,128,255])
        draws = try rig.parts.enumerated().map { index, part in
            guard let info = maps[part.name], part.kind < 10 || info["color"] != nil else { throw YunaRig.Failure.missingMap(part.name) }
            func map(_ key: String, _ fallback: MTLTexture) throws -> MTLTexture {
                guard let file = info[key] else { return fallback }
                if let t = cache[file] { return t }
                let t = try loader.newTexture(URL: dir.appendingPathComponent(file),
                    options: [.textureUsage: MTLTextureUsage.shaderRead.rawValue, .textureStorageMode: MTLStorageMode.private.rawValue])
                t.label = file
                cache[file] = t
                return t
            }
            let textures: [MTLTexture]
            let faceSweep = info["nprFaceAngular"] != nil ? "nprFaceAngular" : "nprFace"
            if part.toon != nil {
                textures = try [map("color", white), map("normal", flat), map("ramp", white),
                                map("sphere", gray), map("faceSDF", white),
                                map("nprMask", white), map("nprFlow", flat), map(faceSweep, white)]
            } else {
                textures = try [map("color", white), map("normal", flat), map("rough", gray), map("opacity", white),
                                map("ao", white), map("micro", flat), map("flow", flat), map("specular", gray),
                                map("sss", white), map("blend", white)]
            }
            let brow: Float = part.name.hasPrefix("AC_Brows_Base") ? 2 : (part.name.hasPrefix("AC_Brows") ? 1 : 0)
            var paint = PaintedMaterial()
            if let toon = part.toon {
                paint.finish(toon, part: part.name, look: character)
                paint.ambient = SIMD4(toon.ambient, Float(toon.toon))
                paint.specular = SIMD4(toon.spec, toon.power)
                paint.edge = toon.edge
                paint.maps = [info["ramp"] != nil ? 1 : 0, info["sphere"] != nil ? Float(toon.mode) : 0,
                              (toon.flags & 16) == 0 ? 0 : min(1.5, toon.width), (info["normal"] != nil ? 1 : 0) + (info["faceSDF"] != nil ? 2 : 0)]
                if info["nprFlow"] != nil { paint.maps.w += 4 }
                if info[faceSweep] != nil { paint.maps.w += 8 }
                if info["nprFaceAngular"] != nil { paint.maps.w += 16 }
                // The shipping eye meshes have painted or separate glints.
                if paint.tint.w == 5 && info["dynamicCatchlight"] != "true" { paint.maps.w += 32 }
                // A solid yellow bow has no gold trim or metal sphere map.
                if character == .ribbon && part.name == "14-Yellow" { paint.maps.y = -1 }
            }
            let fabric = YunaRig.Nylon.profile(for: part)
            // Fragment material.z is free on PMX colour draws. Visibility
            // continues to replace it with the group ID for edge detection.
            let tag: Float = fabric?.signedDepth ?? (part.name == "Std_Skin_Head" ? 1 : 0)
            return Draw(group: 1 + index % 255, paint: paint, part: part, textures: textures,
                        material: SIMD4(Float(part.kind), part.opacity ?? (part.toon == nil ? brow : 1), tag, 0), fabric: fabric)
        }
        // A sleeve can overlap the face or hair in world space. Preserve
        // material membership for the local contact patch in yunaSkin.
        guard let layers = device.makeBuffer(length: rig.vertices, options: .storageModeShared)
        else { throw YunaRig.Failure.allocation }
        layers.label = "Companion vertex contact layers"
        let tags = layers.contents().assumingMemoryBound(to: UInt8.self)
        tags.initialize(repeating: 0, count: rig.vertices)
        let vertexIDs = indices.contents().assumingMemoryBound(to: UInt32.self)
        for item in draws {
            let tag = UInt8(clamping: Int(item.paint.tint.w))
            for i in item.part.offset..<(item.part.offset + item.part.count) {
                let id = Int(vertexIDs[i])
                guard id < rig.vertices else { throw YunaRig.Failure.invalidBuffer("Index") }
                // Pin boundaries shared by dissimilar layers.
                tags[id] = tags[id] == 0 || tags[id] == tag ? tag : 255
            }
        }
        touchLayers = layers
        for (index, item) in draws.enumerated() where item.isVeil {
            var sums = [SIMD4<Float>](repeating: .zero, count: rig.names.count)
            let part = item.part
            let ix = indices.contents().assumingMemoryBound(to: UInt32.self)
            for i in part.offset..<(part.offset + part.count) {
                let id = Int(ix[i])
                guard id < rig.vertices else { throw YunaRig.Failure.invalidBuffer("Index") }
                let ptr = vertices.contents().advanced(by: id * 84)
                let p = ptr.assumingMemoryBound(to: Float.self)
                let position = SIMD4<Float>(p[0], p[1], p[2], 1)
                for slot in 0..<6 {
                    let joint = Int(ptr.load(fromByteOffset: 32 + slot, as: UInt8.self))
                    let w = Float(ptr.load(fromByteOffset: 40 + 2 * slot, as: Float16.self))
                    if joint < sums.count && w > 0 { sums[joint] += position * w }
                }
            }
            let mass = sums.reduce(Float.zero) { $0 + $1.w }
            guard mass > 0 else { throw YunaRig.Failure.invalidBuffer("Veil") }
            let active = sums.indices.filter { sums[$0].w > 0 }.map { ($0, sums[$0] / mass) }
            panels.append(Panel(draw: index, weights: active))
        }
        fur = try CompanionFur(device: device, library: library, character: character,
                               draws: draws, vertices: vertices, indices: indices, guides: rig.guides)
        #if DEBUG
        print("Companion rig ready", character.id, rig.vertices, rig.indices/3, rig.guides.count, "textures", cache.count,
              "texture bytes",cache.values.reduce(0) { $0 + $1.allocatedSize })
        #endif
    }

    /// One deformation feeds the shadow, ray and material passes. Split the
    /// palette at 64 matrices to respect Metal's 4 KiB limit for inline data.
    func deform(command: MTLCommandBuffer, pose: [simd_float4x4], expressions: [String: Float],
                delta: Float, reset: Bool, options: CompanionOptions) -> Bool {
        guard pose.count == rig.names.count, !pose.isEmpty, pose.count <= 128,
              let offsets = physics.encode(command: command, bones: pose, delta: delta, reset: reset, options: options),
              let encoder = command.makeComputeCommandEncoder() else { return false }
        defer { encoder.endEncoding() }
        for index in panels.indices {
            let center = panels[index].weights.reduce(SIMD4<Float>.zero) { $0 + pose[$1.0] * $1.1 }
            panels[index].center = center
        }
        encoder.label = "Yuna facial morphs, joint palette and guide deformation"
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(vertices, offset: 0, index: 0)
        encoder.setBuffer(deltas, offset: 0, index: 1)
        encoder.setBuffer(points, offset: 0, index: 2)
        encoder.setBuffer(offsets, offset: 0, index: 3)
        pose.withUnsafeBytes { bytes in
            let first = min(4096, bytes.count)
            encoder.setBytes(bytes.baseAddress!, length: first, index: 4)
            // PMX rigs fit in the first bank. Metal still requires a bound second bank.
            let start = bytes.count > first ? first : 0
            encoder.setBytes(bytes.baseAddress! + start, length: start == 0 ? 64 : bytes.count - start, index: 5)
        }
        weights.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        var full: UInt32 = 0
        for (name, value) in expressions where value.isFinite && abs(value) > 0.0001 {
            if let i = channels[name] {
                weights[i] = min(1,max(-1,value))
                if i >= rig.liveCount { full = 1 }
            }
        }
        weights.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 6) }
        let patches = physics.surfacePatches
        var limits = SIMD4<UInt32>(full, UInt32(rig.vertices), UInt32(patches.count / 3), 0)
        encoder.setBytes(&limits, length: MemoryLayout.size(ofValue: limits), index: 7)
        encoder.setBuffer(guideAxes, offset: 0, index: 8)
        if patches.isEmpty {
            encoder.setBuffer(guideAxes, offset: 0, index: 9)
        } else {
            encoder.setBytes(patches, length: patches.count * MemoryLayout<SIMD4<Float>>.stride, index: 9)
        }
        encoder.setBuffer(touchLayers, offset: 0, index: 10)
        // Some simulator and older GPU families require uniform threadgroups.
        let width = min(128, pipeline.maxTotalThreadsPerThreadgroup)
        encoder.dispatchThreadgroups(MTLSize(width: (rig.vertices + width - 1) / width, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))
        return true
    }
}

#if DEBUG
extension YunaAsset {
    /// The exact facial weights bound to the last skinning pass.
    func submitted(_ names: [String]) -> [String: Float] {
        Dictionary(uniqueKeysWithValues: names.compactMap { name in channels[name].map { (name, weights[$0]) } })
    }

    // Immutable shared YunaRest data. Only the position (first 12 bytes) is read.
    var diagnosticRest: MTLBuffer { vertices }

    /// Snapshot both streams in command order before the next frame can
    /// overwrite them. Never access the private skinned surface from the CPU.
    func diagnosticReadback(on command: MTLCommandBuffer) -> MTLBuffer? {
        let guides = physics.output
        guard let copy = command.device.makeBuffer(length: guides.length + points.length, options: .storageModeShared),
              let blit = command.makeBlitCommandEncoder() else { return nil }
        copy.label = "Companion diagnostic guide and surface snapshot"
        blit.label = "Companion deformation readback"
        blit.copy(from: guides, sourceOffset: 0, to: copy, destinationOffset: 0, size: guides.length)
        blit.copy(from: points, sourceOffset: 0, to: copy, destinationOffset: guides.length, size: points.length)
        blit.endEncoding()
        return copy
    }
}
#endif
