import Metal
import simd

/// One immutable groom per plush material. Each follicle lives on a skinned
/// triangle, so even a flexing ear transports the nap without a second pose.
@MainActor final class CompanionFur {
    private typealias Point = SIMD3<Float>
    private struct Profile {
        let name: String
        let length, diameter, density, curl, clump, transmission: Float
        let rootTint, tipTint, wind: Point
        let knot: Point
        let islandHeight: Float
    }

    // The similarly named 11-ヘッドホン contains eye detail. The headband
    // and knot share material 13 but are separate connected components.
    private static let ribbon = Profile(name: "13-ヘッドホン", length: 0.0048, diameter: 0.00024,
                                        density: 0.94, curl: 0.28, clump: 0.33, transmission: 0.14,
                                        rootTint: [0.97, 0.94, 0.96], tipTint: [1.04, 1.035, 1.035],
                                        wind: [0.024, 0.004, -0.009],
                                        knot: [0, 1.54, 0.014], islandHeight: 1.55)

    // Matches FurRoot in CompanionFur.metal.txt. Directions use the triangle's
    // orthonormal frame, not its UVs (the back of each ear is a mirrored chart).
    private struct Root {
        var indices: SIMD4<UInt32>
        var sample: SIMD4<Float>      // weights for b,c, dye variation, curl
        var normal: SIMD4<Float>      // local normal, length in metres
        var nap: SIMD4<Float>         // local sweep, diameter in metres
    }
    private struct Face {
        var ids: SIMD4<UInt32>
        var a, b, c: Point
        var area: Float
    }
    private struct Parameters {
        var tint, rootTint, tipTint, wind: SIMD4<Float>
        var lod: SIMD4<Float>          // segment count, diameter gain, opacity, transmission
    }

    private let pipeline: MTLRenderPipelineState
    private let roots: MTLBuffer
    private let dye: MTLTexture
    private let tint: SIMD4<Float>
    private let profile: Profile
    var materialName: String { profile.name }
    // Keep the camera envelope of the moving ears independent of the pile trim.
    var framingWidth: Float { 0.3738 }

    init?(device: MTLDevice, library: MTLLibrary, character: CompanionCharacter,
          draws: [YunaAsset.Draw], vertices: MTLBuffer, indices: MTLBuffer, guides: [YunaGuide]) throws {
        guard character == .ribbon,
              let item = draws.first(where: { $0.part.name == Self.ribbon.name }),
              let texture = item.textures.first, let descriptor = Self.pass(library) else { return nil }
        profile = Self.ribbon
        dye = texture
        tint = item.paint.tint
        guard let groom = try Self.groom(device, profile, item.part, vertices, indices, guides) else { return nil }
        roots = groom
        pipeline = try CompanionPipelineCache.shared.pipeline(descriptor)
    }

    static func pass(_ library: MTLLibrary) -> MTLRenderPipelineDescriptor? {
        guard let vertex = library.makeFunction(name: "companionFurVertex"),
              let fragment = library.makeFunction(name: "companionFurFragment") else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Companion plush pile"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.depthAttachmentPixelFormat = .depth32Float
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = .rgba16Float
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return descriptor
    }

    // Find complete ear islands from their tips. This excludes metal fittings
    // without cutting a horizontal seam in the soft fabric below either tip.
    private static func groom(_ device: MTLDevice, _ profile: Profile, _ part: YunaRig.Part,
                              _ vertices: MTLBuffer, _ indices: MTLBuffer, _ guides: [YunaGuide]) throws -> MTLBuffer? {
        let vertexCount = vertices.length / 84
        let words = vertices.contents().assumingMemoryBound(to: Float.self)
        let stream = indices.contents().assumingMemoryBound(to: UInt32.self) + part.offset
        func point(_ id: UInt32) -> Point {
            let v = words + Int(id) * 21
            return Point(v[0], v[1], v[2])
        }
        var neighbors = [UInt32: [UInt32]]()
        var tips = [UInt32]()
        for i in stride(from: 0, to: part.count, by: 3) {
            for j in 0..<3 {
                let id = stream[i + j]
                guard id < vertexCount else { throw YunaRig.Failure.invalidAsset }
                neighbors[id, default: []].append(stream[i + (j + 1) % 3])
                if point(id).y > profile.islandHeight { tips.append(id) }
            }
        }
        var mask = Set<UInt32>()
        while let id = tips.popLast() {
            if mask.insert(id).inserted { tips.append(contentsOf: neighbors[id] ?? []) }
        }

        // Use the same smooth normals as the fabric. Area-averaging the coarse
        // triangles separately here introduced dark flecks along the folds.
        func normal(_ id: UInt32) -> Point {
            let v = words + Int(id) * 21
            return Point(v[3], v[4], v[5])
        }
        var faces = [Face]()
        var total: Float = 0
        for i in stride(from: 0, to: part.count, by: 3) where mask.contains(stream[i]) {
            let ids = SIMD4<UInt32>(stream[i], stream[i + 1], stream[i + 2], 0)
            let a = point(ids.x), b = point(ids.y), c = point(ids.z)
            let cross = simd_cross(b - a, c - a)
            let area = simd_length(cross) * 0.5
            guard area > 1e-10, area.isFinite else { continue }
            faces.append(Face(ids: ids, a: a, b: b, c: c, area: area))
            total += area
        }
        guard total > 0 else { return nil }
        let count = 65_536
        guard let buffer = device.makeBuffer(length: count * MemoryLayout<Root>.stride,
                                             options: .storageModeShared) else { throw YunaRig.Failure.allocation }
        buffer.label = "Companion area-weighted plush follicles"
        let output = buffer.contents().bindMemory(to: Root.self, capacity: count)
        var seed: UInt32 = 0x42c8d1
        func random() -> Float {
            seed = 1_664_525 &* seed &+ 1_013_904_223
            return Float(seed >> 8) / 16_777_216
        }

        // The guide index occupies the high 16 bits. The low 16 bits
        // locate the follicle along its ear. Zero is pinned to the knot.
        let ears = guides.enumerated().filter { $0.element.role == "ear" && $0.element.points.count == 6 }
        var start = 0
        var cumulative: Float = 0
        for face in faces {
            cumulative += face.area
            let end = Int((cumulative / total * Float(count)).rounded())
            let u = normalize(face.b - face.a)
            let n = normalize(simd_cross(u, face.c - face.a))
            let local = simd_float3x3(columns: (u, simd_cross(n, u), n)).transpose
            let na = normal(face.ids.x), nb = normal(face.ids.y), nc = normal(face.ids.z)
            let ear = ears.first { $0.element.points[5].x.sign == face.a.x.sign }
            let origin = ear?.element.points[0] ?? profile.knot
            let direction = (ear?.element.points[5] ?? origin) - origin
            let axisScale = direction / max(1e-8, simd_length_squared(direction))
            // A rotated low-discrepancy sequence avoids clumps of coincident
            // roots at a distance. Use an independent phase on each triangle.
            var phase = SIMD2<Float>(random(), random())
            for i in start..<end {
                phase += SIMD2<Float>(0.754877666, 0.569840291)
                phase -= phase.rounded(.down)
                let radius = phase.x.squareRoot()
                let b = radius * phase.y, c = radius - b, a = 1 - radius
                let p = face.a * a + face.b * b + face.c * c
                let smooth = na * a + nb * b + nc * c
                let normal = simd_length_squared(smooth) > 1e-8 ? normalize(smooth) : n
                let radial = p - profile.knot
                let fraction = min(1, max(0, dot(p - origin, axisScale)))
                // Fan out from the sewn knot, then follow the bend of this
                // ear's six-point guide. Comb the ends back toward its tip.
                let axis = radial / max(0.001, simd_length(radial))
                var comb = axis
                if let points = ear?.element.points {
                    let s = fraction * 5
                    let j = min(4, Int(s))
                    let t = s - Float(j)
                    let first = points[j + 1] - points[max(0, j - 1)]
                    let last = points[min(5, j + 2)] - points[j]
                    let sweep = first + (last - first) * t
                    let towardTip = points[5] - p
                    comb = sweep / max(0.001, simd_length(sweep))
                    comb += (towardTip / max(0.015, simd_length(towardTip))) * (profile.clump * fraction)
                }
                let stray = Point(random(), random(), random()) - 0.5
                let flow = axis * (0.66 - 0.44 * fraction) + comb * (0.34 + 0.44 * fraction) + stray * 0.19
                let tangent = flow - normal * dot(normal, flow)
                // Short, fine nap inside the folds. The rolled perimeter
                // retains a few fine guard hairs, tapering off at the seam.
                let seam = min(1, simd_length(radial) * 19)
                let fullness = (1 - normal.z * normal.z) * seam
                let roll = fullness * fullness
                let pile = seam * (0.72 + 0.36 * fullness + 0.26 * roll) * (1 - 0.18 * fraction * fraction)
                let guardHair: Float = random() < 0.036 * roll ? 1.27 : 1
                let length = profile.length * (0.78 + random() * 0.40) * pile * guardHair
                let width = profile.diameter * (0.80 + 0.32 * fullness + random() * 0.18) * seam / guardHair
                let variation = 0.97 + 0.06 * random()
                let curl = (random() * 2 - 1) * profile.curl
                // Odd-step permutation of 2^16 slots. Every quality level
                // draws a spatially distributed prefix of the same population.
                let slot = (i * 40_503) & (count - 1)
                var indices = face.ids
                if let ear {
                    indices.w = (UInt32(ear.offset) << 16) | UInt32(fraction * 65_535)
                }
                output[slot] = Root(indices: indices, sample: [b, c, variation, curl],
                                    normal: SIMD4(local * normal, length), nap: SIMD4(local * tangent, width))
            }
            start = end
        }
        return buffer
    }

    /// Encoded after opaque and cutout depth, with depth writes disabled.
    /// Frame, posed surface and shadow map stay bound from the material pass.
    func encode(_ encoder: MTLRenderCommandEncoder, quality: Int, pixelsPerMeter: Float, isolatedMaterial: Int = 0) {
        guard quality > 0, pixelsPerMeter.isFinite, pixelsPerMeter > 0,
              isolatedMaterial == 0 || isolatedMaterial == Int(tint.w) else { return }
        let projected = pixelsPerMeter * profile.length
        let ceiling = quality == 1 ? 24_576 : quality == 2 ? 45_056 : 65_536
        let amount = min(1, max(0.20, projected / 15))
        let budget = min(ceiling, Int(amount * 65_536))
        let instances = Int(Float(budget) * min(1, max(0, profile.density)))
        guard instances > 0 else { return }
        let segments = projected < 7 ? 1 : quality < 3 || projected < 15 ? 2 : 3
        let gain = min(1.65, powf(65_536 / Float(budget), 0.46))
        let opacity = min(1, projected / 5)
        var params = Parameters(tint: tint, rootTint: SIMD4(profile.rootTint, 1),
                                tipTint: SIMD4(profile.tipTint, 1), wind: SIMD4(profile.wind, 0),
                                lod: [Float(segments), gain, opacity, profile.transmission])
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(roots, offset: 0, index: 1)
        encoder.setVertexTexture(dye, index: 0)
        encoder.setVertexBytes(&params, length: MemoryLayout<Parameters>.stride, index: 3)
        encoder.setFragmentBytes(&params, length: MemoryLayout<Parameters>.stride, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: (segments + 1) * 2,
                               instanceCount: instances)
    }
}
