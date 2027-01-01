import Foundation
import Metal
import simd

nonisolated enum CompanionBodyRegion: String, CaseIterable, Sendable {
    case head, cheek, forehead, hair, ear, shoulder, arm, palm, finger, back, waist, leg
    case clothing, accessory, face, skirt, sleeve, torso, foot
}

/// A contact lives in a triangle's material coordinates. Never drive the hand
/// or physics from a screen-space rectangle, or from last frame's joint proxy.
@MainActor final class CompanionSurfaceQuery {
    nonisolated struct Anchor: Hashable, Sendable {
        let mesh: UUID
        let triangle: Int
        let barycentric: SIMD3<Float>
        // Preserve the contacted side of thin two-sided panels during turns.
        var reversed: Bool? = nil
    }

    nonisolated struct Hit: Sendable {
        let anchor: Anchor
        let body: CompanionBodyRegion
        let position, normal: SIMD3<Float>
        let screen, uv: SIMD2<Float>
        let depth: Float
        let vertices: SIMD3<UInt32>
        let material: String
        let kind, layer, region: Int
        let weights, guideWeights, guidePosition: [Int: Float]
        let joint: Int
        let jointName: String
        let time: Double
        var triangle: Int { anchor.triangle }
        var barycentric: SIMD3<Float> { anchor.barycentric }
    }

    // Extract only coverage, once per distinct ASTC diffuse map. The shader
    // uses the same normalized, repeating UVs as the character color pass.
    nonisolated static let alphaSource = """

    kernel void companionTouchCoverage(texture2d<float> color [[texture(0)]],
        device uchar *coverage [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
        constexpr sampler s(coord::normalized, address::repeat, filter::linear);
        constexpr uint size = \(Material.side);
        if (id.x >= size || id.y >= size) return;
        float2 uv = (float2(id) + 0.5f) / float(size);
        coverage[id.y * size + id.x] = uchar(saturate(color.sample(s, uv, level(0.f)).a) * 255.f + .5f);
    }

    """

    private let source: Source
    private weak var owner: YunaAsset?
    private var maps: [MTLTexture] = []
    private var extractor: MTLComputePipelineState?
    private var current: Snapshot?
    private var spare: MTLBuffer?
    private var pending = false
    var time: Double? { current?.time }

    init?(asset: YunaAsset, folder: URL, library: MTLLibrary? = nil) {
        let rig = asset.rig
        guard let eye = rig.names.firstIndex(of: "CC_Base_L_Eye"),
              let rest = try? Data(contentsOf: folder.appendingPathComponent("Vertex.bin"), options: .mappedIfSafe),
              rest.count == rig.vertices * 84, asset.indices.length == rig.indices * 4 else { return nil }
        owner = asset
        if let library, let fn = library.makeFunction(name: "companionTouchCoverage") {
            extractor = try? CompanionPipelineCache.shared.kernel(fn)
        }
        var materials: [Material] = []
        for draw in asset.draws {
            let part = draw.part
            var mask = -1
            if extractor != nil, part.toon != nil, let texture = draw.textures.first, texture.width > 1 {
                if let id = maps.firstIndex(where: { $0 === texture }) {
                    mask = id
                } else if maps.count < 32 {
                    mask = maps.count
                    maps.append(texture)
                }
            }
            materials.append(Material(start: part.offset / 3, count: part.count / 3, name: part.name,
                kind: part.kind, layer: Int(draw.paint.tint.w), region: part.toon?.region ?? 0,
                opacity: part.opacity ?? 1, mask: mask))
        }
        let indices = UnsafeBufferPointer(start: asset.indices.contents().assumingMemoryBound(to: UInt32.self),
                                          count: rig.indices)
        source = Source(rest: rest, indices: Array(indices), materials: materials, names: rig.names,
                        guideRoles: rig.guides.map { $0.role ?? "" }, eye: rig.rest[eye])
    }

    func hit(_ point: SIMD2<Float>) -> Hit? { current?.hit(point) }
    func track(_ anchor: Anchor) -> Hit? { current?.track(anchor) }

    /// Encode after yunaSkin. Only one command can own the back buffer at a
    /// time. A slow GPU or refit drops work instead of stalling the renderer.
    func capture(_ command: MTLCommandBuffer, asset: YunaAsset, frame: NativePortraitRenderer.Frame, time: Double) {
        let e = frame.eyeTime
        capture(command, asset: asset, viewProjection: frame.viewProjection, eye: [e.x, e.y, e.z],
                rasterOffset: frame.rasterOffset, time: time)
    }

    func capture(_ command: MTLCommandBuffer, asset: YunaAsset, viewProjection: simd_float4x4,
                 eye: SIMD3<Float>, rasterOffset: SIMD2<Float> = .zero, time: Double) {
        guard !pending, asset === owner, time.isFinite,
              let back = spare ?? command.device.makeBuffer(length: asset.points.length, options: .storageModeShared),
              let blit = command.makeBlitCommandEncoder() else { return }
        spare = nil
        back.label = "Companion contact • deformed vertices"
        blit.label = "Companion contact • skin snapshot"
        blit.copy(from: asset.points, sourceOffset: 0, to: back, destinationOffset: 0, size: asset.points.length)
        blit.endEncoding()
        var alpha: MTLBuffer?
        if current == nil, !maps.isEmpty, let extractor,
           let buffer = command.device.makeBuffer(length: maps.count * Material.pixels, options: .storageModeShared),
           let encoder = command.makeComputeCommandEncoder() {
            encoder.label = "Companion contact • cutout masks"
            encoder.setComputePipelineState(extractor)
            for (index, texture) in maps.enumerated() {
                encoder.setBuffer(buffer, offset: index * Material.pixels, index: 0)
                encoder.setTexture(texture, index: 0)
                encoder.dispatchThreadgroups(MTLSize(width: Material.side / 8, height: Material.side / 8, depth: 1),
                                             threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            }
            encoder.endEncoding()
            alpha = buffer
        }
        pending = true
        let storage = Storage.gpu(back, alpha)
        let mesh = current?.mesh
        command.addCompletedHandler { [weak self, source] completed in
            let ok = completed.status == .completed
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                var ready: Snapshot?
                if ok, let topology = mesh ?? Mesh(source, alpha: storage.alpha) {
                    ready = Snapshot(mesh: topology, storage: storage, camera: viewProjection,
                                     eye: eye, rasterOffset: rasterOffset, time: time)
                }
                Task { @MainActor [weak self, ready] in
                    guard let self else { return }
                    self.pending = false
                    if let ready {
                        self.spare = self.current?.storage.buffer
                        self.current = ready
                        self.maps.removeAll()
                        self.extractor = nil
                    } else {
                        self.spare = storage.buffer
                    }
                }
            }
        }
    }

    // The GPU relinquishes a buffer before the worker reads it. The actor
    // retires the old snapshot before recycling its buffer into a new blit.
    nonisolated enum Storage: @unchecked Sendable {
        case gpu(MTLBuffer, MTLBuffer?)
        case cpu([Float])
        var buffer: MTLBuffer? {
            if case let .gpu(b, _) = self { return b }
            return nil
        }
        var alpha: [UInt8] {
            guard case let .gpu(_, b?) = self else { return [] }
            return Array(UnsafeBufferPointer(start: b.contents().assumingMemoryBound(to: UInt8.self), count: b.length))
        }
        func read<T>(_ body: (UnsafeBufferPointer<Float>) -> T) -> T {
            switch self {
            case let .gpu(b, _):
                return body(UnsafeBufferPointer(start: b.contents().assumingMemoryBound(to: Float.self), count: b.length / 4))
            case let .cpu(data): return data.withUnsafeBufferPointer(body)
            }
        }
    }

    nonisolated struct Material: Sendable {
        static let side = 512
        static let pixels = side * side
        let start, count: Int
        let name: String
        let kind, layer, region: Int
        var opacity: Float = 1
        var mask: Int = -1

        func visible(_ uv: SIMD2<Float>, alpha: [UInt8]) -> Bool {
            guard uv.x.isFinite, uv.y.isFinite, opacity.isFinite, opacity > 0 else { return false }
            guard mask >= 0, mask < alpha.count / Self.pixels else { return opacity >= 0.05 }
            let s = Self.side, p = (uv - floor(uv)) * Float(s) - 0.5
            let g = floor(p), t = p - g, x = Int(g.x), y = Int(g.y)
            func sample(_ dx: Int, _ dy: Int) -> Float {
                Float(alpha[mask * Self.pixels + ((y + dy) & (s - 1)) * s + ((x + dx) & (s - 1))])
            }
            let a = sample(0, 0) * (1 - t.x) + sample(1, 0) * t.x
            let b = sample(0, 1) * (1 - t.x) + sample(1, 1) * t.x
            return (a * (1 - t.y) + b * t.y) * opacity >= (opacity < 0.999 ? 0.05 : 0.28) * 255
        }
    }

    nonisolated struct Source: Sendable {
        let rest: Data
        let indices: [UInt32]
        let materials: [Material]
        let names: [String]
        let guideRoles: [String]
        let eye: SIMD3<Float>
    }

    /// Linear BVH. Morton ordering is built once from the rest pose. Every
    /// refit uses *all* live vertices of each leaf, including cloth guides
    /// and facial morphs. Splits do not constrain the range of deformation.
    nonisolated struct Mesh: Sendable {
        let id = UUID()
        let source: Source
        let alpha: [UInt8]
        let order, refs, offsets: [Int]
        let base: Int
        static let leaf = 16

        init?(_ source: Source, alpha: [UInt8] = []) {
            let count = source.indices.count / 3, vertices = source.rest.count / 84
            guard count > 0, count * 3 == source.indices.count, vertices > 0,
                  !source.names.isEmpty, source.materials.allSatisfy({ $0.start >= 0 && $0.count > 0 &&
                    $0.start <= count - $0.count }), source.indices.allSatisfy({ $0 < vertices }) else { return nil }
            self.source = source
            self.alpha = alpha
            // Spread ten bits across three lanes to keep neighboring triangles together.
            func spread(_ a: Float) -> UInt64 {
                var n = UInt64(max(0, min(1023, a)))
                n = (n | (n << 16)) & 0x030000ff
                n = (n | (n << 8))  & 0x0300f00f
                n = (n | (n << 4))  & 0x030c30c3
                return (n | (n << 2)) & 0x09249249
            }
            var keys = [UInt64]()
            keys.reserveCapacity(count)
            let ok = source.rest.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
                for i in 0..<count {
                    var sum = SIMD3<Float>.zero
                    for j in 0..<3 {
                        let offset = Int(source.indices[3 * i + j]) * 84
                        sum += bytes.loadUnaligned(fromByteOffset: offset, as: SIMD3<Float>.self)
                    }
                    let p = sum * (Float(384) / 3) + SIMD3<Float>(512, 32, 512)
                    guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { return false }
                    let code = spread(p.x) | (spread(p.y) << 1) | (spread(p.z) << 2)
                    keys.append(code << 32 | UInt64(i))
                }
                return true
            }
            guard ok else { return nil }
            keys.sort()
            let ids = keys.map { Int($0 & 0xffff_ffff) }
            order = ids
            var seen = [Int](repeating: -1, count: vertices)
            var flat: [Int] = [], starts = [0]
            for first in stride(from: 0, to: count, by: Self.leaf) {
                for i in first..<min(count, first + Self.leaf) {
                    for j in 0..<3 {
                        let vertex = Int(source.indices[3 * ids[i] + j])
                        if seen[vertex] != first {
                            seen[vertex] = first
                            flat.append(vertex * 9)
                        }
                    }
                }
                starts.append(flat.count)
            }
            refs = flat
            offsets = starts
            var capacity = 1
            while capacity < starts.count - 1 { capacity *= 2 }
            base = capacity
        }

        func vertices(_ id: Int) -> SIMD3<UInt32> {
            let i = 3 * id, data = source.indices
            return [data[i], data[i + 1], data[i + 2]]
        }
        func part(_ id: Int) -> Material? {
            source.materials.first { id >= $0.start && id < $0.start + $0.count }
        }
    }

    private nonisolated struct Box: Sendable {
        var lo = SIMD3<Float>(repeating: .infinity)
        var hi = SIMD3<Float>(repeating: -.infinity)
        func entry(_ ray: Ray) -> Float {
            if lo.x > hi.x { return .infinity }
            // Pad bounds by a few micrometres to include parallel edge rays.
            let a = (lo - ray.origin - 0.000004) * ray.inverse
            let b = (hi - ray.origin + 0.000004) * ray.inverse
            let start = max(0, simd_min(a, b).max())
            return simd_max(a, b).min() >= start ? start : .infinity
        }
    }

    private nonisolated struct Ray {
        let origin, direction, inverse: SIMD3<Float>
        let length: Float
        init?(_ uv: SIMD2<Float>, inverseProjection: simd_float4x4) {
            let x = uv.x * 2 - 1, y = 1 - uv.y * 2
            let a = inverseProjection * SIMD4(x, y, 0, 1)
            let b = inverseProjection * SIMD4(x, y, 1, 1)
            guard abs(a.w) > 1e-8, abs(b.w) > 1e-8 else { return nil }
            origin = SIMD3(a.x, a.y, a.z) / a.w
            let delta = SIMD3(b.x, b.y, b.z) / b.w - origin
            length = simd_length(delta)
            guard length.isFinite, length > 1e-8 else { return nil }
            direction = delta / length
            func reciprocal(_ d: Float) -> Float { abs(d) < 1e-16 ? 1e20 : 1 / d }
            inverse = [reciprocal(direction.x), reciprocal(direction.y), reciprocal(direction.z)]
        }

        /// Two-sided Möller–Trumbore. Interpolation in world space gives
        /// perspective-correct coordinates even on oblique skirt panels.
        func intersect(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>,
                       before limit: Float) -> (Float, SIMD3<Float>)? {
            let ab = b - a, ac = c - a
            let p = cross(direction, ac), det = dot(ab, p)
            guard abs(det) > 1e-12 else { return nil }
            let delta = origin - a, u = dot(delta, p) / det
            guard u >= -1e-6, u <= 1.000001 else { return nil }
            let q = cross(delta, ab), v = dot(direction, q) / det
            guard v >= -1e-6, u + v <= 1.000001 else { return nil }
            let t = dot(ac, q) / det
            guard t >= 0, t <= limit else { return nil }
            let weights = simd_max(SIMD3(1 - u - v, u, v), .zero)
            return (t, weights / weights.sum())
        }
    }

    nonisolated struct Snapshot: Sendable {
        let mesh: Mesh
        let storage: Storage
        let camera, inverseProjection: simd_float4x4
        let eye: SIMD3<Float>
        let rasterOffset: SIMD2<Float>
        let time: Double
        private let tree: [Box]

        init?(mesh: Mesh, storage: Storage, camera: simd_float4x4, eye: SIMD3<Float>,
              rasterOffset: SIMD2<Float> = .zero, time: Double) {
            guard time.isFinite, abs(camera.determinant) > 1e-9 else { return nil }
            var boxes = [Box](repeating: Box(), count: 2 * mesh.base)
            let valid = storage.read { data -> Bool in
                guard data.count == mesh.source.rest.count / 84 * 9 else { return false }
                // The topology has already checked every vertex index. Use
                // packed scalar lanes here to avoid materializing a vector
                // for every live vertex on unoptimized simulator builds.
                return mesh.refs.withUnsafeBufferPointer { refs -> Bool in
                    guard let ptr = data.baseAddress, let indices = refs.baseAddress else { return false }
                    var i = 0, v = 0
                    while i < mesh.offsets.count - 1 {
                        let end = mesh.offsets[i + 1]
                        var x0 = Float.infinity, y0 = Float.infinity, z0 = Float.infinity
                        var x1 = -Float.infinity, y1 = -Float.infinity, z1 = -Float.infinity
                        while v < end {
                            let j = indices[v]
                            let x = ptr[j], y = ptr[j + 1], z = ptr[j + 2]
                            guard x.isFinite, y.isFinite, z.isFinite else { return false }
                            if x < x0 { x0 = x }; if x > x1 { x1 = x }
                            if y < y0 { y0 = y }; if y > y1 { y1 = y }
                            if z < z0 { z0 = z }; if z > z1 { z1 = z }
                            v += 1
                        }
                        boxes[mesh.base + i] = Box(lo: [x0, y0, z0], hi: [x1, y1, z1])
                        i += 1
                    }
                    return true
                }
            }
            guard valid else { return nil }
            for i in (1..<mesh.base).reversed() {
                let a = boxes[2 * i], b = boxes[2 * i + 1]
                boxes[i] = Box(lo: simd_min(a.lo, b.lo), hi: simd_max(a.hi, b.hi))
            }
            self.mesh = mesh
            self.storage = storage
            self.camera = camera
            self.inverseProjection = camera.inverse
            self.eye = eye
            self.rasterOffset = rasterOffset
            self.time = time
            self.tree = boxes
        }

        private func vector(_ data: UnsafeBufferPointer<Float>, _ id: UInt32, _ lane: Int = 0) -> SIMD3<Float> {
            let offset = Int(id) * 9 + lane
            return SIMD3(data[offset], data[offset + 1], data[offset + 2])
        }

        private func uv(_ data: UnsafeBufferPointer<Float>, _ ids: SIMD3<UInt32>, _ w: SIMD3<Float>) -> SIMD2<Float> {
            var tex = SIMD2<Float>.zero
            for i in 0..<3 {
                let j = Int(ids[i]) * 9 + 6
                tex += SIMD2(data[j], data[j + 1]) * w[i]
            }
            return tex
        }

        func hit(_ point: SIMD2<Float>) -> Hit? {
            guard (0...1).contains(point.x), (0...1).contains(point.y),
                  let ray = Ray(point + rasterOffset, inverseProjection: inverseProjection),
                  tree[1].entry(ray) <= ray.length else { return nil }
            let anchor = storage.read { data -> Anchor? in
                var best: Anchor?, limit = ray.length, stack = [1]
                while let node = stack.popLast() {
                    guard tree[node].entry(ray) <= limit else { continue }
                    if node < mesh.base {
                        let l = node * 2, r = l + 1
                        let a = tree[l].entry(ray), b = tree[r].entry(ray)
                        if max(a, b) <= limit { stack.append(a < b ? r : l) }
                        if min(a, b) <= limit { stack.append(a < b ? l : r) }
                        continue
                    }
                    let first = (node - mesh.base) * Mesh.leaf
                    for index in first..<min(first + Mesh.leaf, mesh.order.count) {
                        let id = mesh.order[index], v = mesh.vertices(id)
                        guard let (t, w) = ray.intersect(vector(data, v.x), vector(data, v.y), vector(data, v.z),
                                                        before: limit),
                              t < limit || id > (best?.triangle ?? -1),
                              let part = mesh.part(id), part.visible(uv(data, v, w), alpha: mesh.alpha) else { continue }
                        best = Anchor(mesh: mesh.id, triangle: id, barycentric: w)
                        limit = t
                    }
                }
                return best
            }
            return anchor.flatMap(track)
        }

        /// Continue following the *same* physical patch through self-occlusion.
        /// A new pointer down always runs a fresh nearest-visible query.
        func track(_ anchor: Anchor) -> Hit? {
            let w = anchor.barycentric, triangle = anchor.triangle
            guard anchor.mesh == mesh.id, mesh.order.indices.contains(triangle),
                  abs(w.sum() - 1) <= 1e-4, w.min() >= 0, let part = mesh.part(triangle) else { return nil }
            let ids = mesh.vertices(triangle)
            return storage.read { data -> Hit? in
                let a = vector(data, ids.x), b = vector(data, ids.y), c = vector(data, ids.z)
                let p = a * w.x + b * w.y + c * w.z
                let clip = camera * SIMD4(p, 1)
                guard clip.w > 0, clip.z >= 0, clip.z <= clip.w else { return nil }
                let screen = SIMD2(clip.x, -clip.y) / (2 * clip.w) + 0.5 - rasterOffset
                let tex = uv(data, ids, w)
                guard part.visible(tex, alpha: mesh.alpha) else { return nil }
                var n = SIMD3<Float>.zero
                for j in 0..<3 { n += vector(data, ids[j], 3) * w[j] }
                if simd_length_squared(n) < 1e-10 { n = cross(b - a, c - a) }
                let length = simd_length(n)
                guard length.isFinite, length > 1e-12 else { return nil }
                var attachment = anchor
                let reversed = anchor.reversed ?? (dot(n, eye - p) < 0)
                attachment.reversed = reversed
                n /= reversed ? -length : length
                let binding = Binding(source: mesh.source, ids: ids, weights: w)
                guard let joint = binding.bone else { return nil }
                let name = mesh.source.names[joint]
                let body = binding.body(source: mesh.source, part: part, joint: name)
                return Hit(anchor: attachment, body: body, position: p, normal: n, screen: screen, uv: tex, depth: clip.w,
                           vertices: ids, material: part.name, kind: part.kind, layer: part.layer, region: part.region,
                           weights: binding.skin, guideWeights: binding.guides, guidePosition: binding.at,
                           joint: joint, jointName: name, time: time)
            }
        }
    }

    /// YunaRest has 6 packed skin slots and 4 weighted guide attachments.
    /// Rest-space landmarks keep cheek/forehead and back/front classification
    /// invariant under camera orbit, leaning and head turns.
    private nonisolated struct Binding {
        var skin: [Int: Float] = [:]
        var guides: [Int: Float] = [:]
        var at: [Int: Float] = [:]
        var rest = SIMD3<Float>.zero
        var bone: Int? { skin.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key }

        init(source: Source, ids: SIMD3<UInt32>, weights: SIMD3<Float>) {
            source.rest.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                for i in 0..<3 where weights[i] > 0 {
                    let base = Int(ids[i]) * 84
                    func half(_ offset: Int) -> Float {
                        Float(bytes.loadUnaligned(fromByteOffset: base + offset, as: Float16.self))
                    }
                    let p = bytes.loadUnaligned(fromByteOffset: base, as: SIMD3<Float>.self)
                    rest += p * weights[i]
                    var total: Float = 0
                    for slot in 0..<6 {
                        let amount = half(40 + 2 * slot)
                        if amount.isFinite, amount > 0 { total += amount }
                    }
                    for slot in 0..<6 where total > 0 {
                        let id = Int(bytes[base + 32 + slot]), amount = half(40 + 2 * slot)
                        guard source.names.indices.contains(id), amount.isFinite, amount > 0 else { continue }
                        skin[id, default: 0] += weights[i] * amount / total
                    }
                    for slot in 0..<4 {
                        let id = Int(bytes.loadUnaligned(fromByteOffset: base + 56 + 2 * slot, as: UInt16.self))
                        let amount = half(64 + 2 * slot) * weights[i], t = half(72 + 2 * slot)
                        guard source.guideRoles.indices.contains(id), amount.isFinite, amount > 0, t.isFinite else { continue }
                        guides[id, default: 0] += amount
                        at[id, default: 0] += max(0, min(1, t)) * amount
                    }
                }
            }
            for (id, amount) in guides { at[id] = (at[id] ?? 0) / amount }
        }

        func body(source: Source, part: Material, joint: String) -> CompanionBodyRegion {
            let name = part.name.lowercased(), key = joint.lowercased()
            let role = guides.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }
                .map { source.guideRoles[$0.key] }
            let x = abs(rest.x), radius = max(abs(source.eye.x), 0.008)
            let y = (rest.y - source.eye.y) / radius
            if role == "ear" || (name.contains("ヘッドホン") && part.layer == 9) { return .ear }
            if part.kind == 12 || part.layer == 6 || name.contains("hair") { return .hair }
            if part.layer == 2 || name == "std_skin_head" {
                if x > radius * 2.1 && rest.z < source.eye.z { return .ear }
                if y > 0.60 { return .forehead }
                if (-1.65 ... -0.25).contains(y) && x > radius * 0.52 && rest.z > source.eye.z { return .cheek }
                return .face
            }
            if part.kind == 11 || key.contains("eye") { return .face }
            if ["thumb", "index", "mid", "ring", "pinky"].contains(where: key.contains) { return .finger }
            if key.contains("hand") { return .palm }
            if part.layer == 4 || part.layer == 9 || role == "ribbon" { return .accessory }
            if role == "skirt" || name.contains("裙") || name.contains("skirt") { return .skirt }
            if name.contains("袖") || name.contains("sleeve") { return .sleeve }
            if key.contains("head") { return .head }
            if key.contains("foot") || key.contains("toe") { return .foot }
            if key.contains("calf") || key.contains("thigh") || name.contains("袜") || name.contains("腿") { return .leg }
            if key.contains("clavicle") { return .shoulder }
            let covered = [1, 7, 8].contains(part.layer) && part.kind >= 10
            if key.contains("arm") { return covered ? .sleeve : .arm }
            if key.contains("waist") || key.contains("hip") { return .waist }
            if key.contains("spine"), rest.z < 0 { return .back }
            return covered ? .clothing : .torso
        }
    }
}
