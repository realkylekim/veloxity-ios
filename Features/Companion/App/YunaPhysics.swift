import Metal
import simd

struct YunaGuide: Codable {
    var bone: Int
    var kind: Int  // 0 soft tissue, 1 hair, 2 fabric
    var points: [SIMD3<Float>]
    var mobility: [Float]
    var role: String? = nil

    /// Optional per-region authoring for an explicitly adult rig. Dimensionless
    /// multipliers are relative to the bind shape. Garment slack is in metres.
    struct Tissue: Codable {
        var density, elasticity, dampingRatio: Float?
        var coverage, support, clearance, friction: Float?
    }
    var tissue: Tissue? = nil
}

/// Independent of drawable cadence. Carry the fractional tick over to the next frame,
/// including across adaptive changes in the solver frequency.
struct YunaPhysicsClock {
    struct Frame {
        let seconds: Float
        let firstSeconds: Float
        let count: Int
        let fraction: Float
        let reset: Bool

        func poseFraction(step: Int, delta: Float) -> Float {
            guard !reset, delta > 0 else { return 1 }
            return max(0, min(1, 1 - (Float(count - 1 - step) + fraction) * seconds / delta))
        }
    }

    private var phase: Double = 0
    private var started = false
    private var elapsedSinceTick: Float = 0

    mutating func advance(delta: Float, hz: Int, reset: Bool) -> Frame {
        let rate = Double(min(120, max(30, hz)))
        let tick = Float(1 / rate)
        guard started, !reset, delta.isFinite, (0...0.125).contains(delta) else {
            phase = 0
            started = true
            elapsedSinceTick = 0
            return Frame(seconds: tick, firstSeconds: tick, count: 0, fraction: 0, reset: true)
        }
        phase += Double(delta) * rate
        let count = Int(phase + 1e-7)
        phase = max(0, phase - Double(count))
        // Preserve display phase on an LOD change, but derive anchor velocity
        // from real elapsed time. The first interval straddles both rates.
        let remaining = Float(phase) * tick
        let first = elapsedSinceTick + delta - remaining - Float(count - 1) * tick
        elapsedSinceTick = count > 0 ? remaining : elapsedSinceTick + delta
        return Frame(seconds: tick, firstSeconds: count == 0 ? tick : min(1/30, max(1/120, first)),
                     count: count, fraction: Float(phase), reset: false)
    }
}

/// The touch system supplies a tracked point on the deformed surface. Convert
/// screen-space distances at that point's homogeneous depth, never at the
/// camera target. Distances passed on to the solver are in metres.
nonisolated struct CompanionTouchForce: Sendable {
    typealias Point = SIMD3<Float>
    let hit: CompanionSurfaceQuery.Hit
    let drag, velocity: Point
    let strength: Float
    let active: Bool

    init(hit: CompanionSurfaceQuery.Hit, drag: SIMD2<Float>, velocity: SIMD2<Float>, strength: Float,
         active: Bool, viewProjection: simd_float4x4, size: SIMD2<Float>) {
        self.hit = hit
        let clip = viewProjection * SIMD4(hit.position, 1)
        let inverse = viewProjection.inverse
        let valid = size.min() > 0 && size.max().isFinite && clip.w > 1e-5 && clip.w.isFinite
            && simd_length_squared(hit.position) < 100 && simd_length_squared(hit.normal) > 1e-6
            && simd_length_squared(hit.normal) < 4 && simd_length_squared(inverse.columns.0).isFinite
            && simd_length_squared(inverse.columns.1).isFinite
        self.strength = valid && strength.isFinite ? min(1, max(0, strength)) : 0
        self.active = valid && active && self.strength > 0
        // A clip displacement has w=0. Removing the normal component leaves
        // tangential traction; pressure is supplied independently below.
        func tangent(_ delta: SIMD2<Float>, _ cap: Float) -> Point {
            guard valid else { return .zero }
            let d = inverse * SIMD4(2 * delta.x * clip.w, -2 * delta.y * clip.w, 0, 0)
            let v = Point(d.x, d.y, d.z) - hit.position * d.w
            let n = simd_normalize(hit.normal)
            return Self.bound(v - simd_dot(v, n) * n, cap)
        }
        self.drag = tangent(drag, 0.056)
        self.velocity = tangent(velocity / size, 0.72)
    }

    static func bound(_ v: Point, _ limit: Float) -> Point {
        let length = simd_length(v)
        return length.isFinite ? v * min(1, limit / max(1e-8, length)) : .zero
    }

    struct Profile {
        let kind: Int       // guide family, -1 for a local patch only
        let radius, travel, pressure, friction: Float
        let compliance: Float // travel available to the surface between guides
    }

    func response(_ profile: Profile) -> (pull: Point, patchNormal: Point) {
        // A two-sided pick orients the pressure normal towards the finger.
        // yunaSkin compares the patch against the original vertex normals.
        let normal = simd_normalize(hit.normal)
        let pull = Self.bound(drag * profile.friction, profile.travel) - normal * profile.pressure
        return (pull, hit.anchor.reversed == true ? -normal : normal)
    }

    var profile: Profile? {
        switch (hit.body, hit.layer) {
        case (.hair, 6):
            return Profile(kind: 1, radius: 0.043, travel: 0.026, pressure: 0.0034, friction: 0.72, compliance: 0.004)
        case (.cheek, 2):
            return Profile(kind: -1, radius: 0.025, travel: 0.0014, pressure: 0.0012, friction: 0.24, compliance: 0.0015)
        case (.ear, 9):
            return Profile(kind: 2, radius: 0.039, travel: 0.008, pressure: 0.002, friction: 0.62, compliance: 0.002)
        case (.sleeve, 1), (.sleeve, 7), (.skirt, 1), (.skirt, 7),
             (.clothing, 1), (.clothing, 7), (.accessory, 1), (.accessory, 7):
            let silk = hit.layer == 7
            let loose = hit.body == .skirt || hit.body == .sleeve || hit.body == .accessory
            return Profile(kind: 2, radius: loose ? 0.056 : 0.039, travel: loose ? 0.016 : 0.004,
                           pressure: loose ? 0.002 : 0.0007, friction: silk ? 0.42 : 0.61,
                           compliance: loose ? 0.004 : 0.0015)
        default: return nil
        }
    }
}

/// A bounded local elastic mode for vertices between control guides. It
/// remains attached to the last bone on lift, even if tracking ends at once.
nonisolated struct CompanionContactSpring {
    typealias Point = SIMD3<Float>
    var previous = Point.zero
    var offset = Point.zero
    var velocity = Point.zero

    mutating func step(target: Point, speed: Point, pressure: Float, limit: Float, dt: Float) {
        previous = offset
        let k: Float = 780
        let drag: Float = 36 + pressure * 11
        let friction = CompanionTouchForce.bound(speed * (pressure * 4), 1.25)
        let force = k * (target - offset) + friction
        velocity = (velocity + dt * force) / (1 + dt * (drag + k * dt))
        offset = CompanionTouchForce.bound(offset + dt * velocity, limit)
        velocity = (offset - previous) / dt
    }

    var settled: Bool { simd_length_squared(offset) < 1e-12 && simd_length_squared(velocity) < 1e-9 }
}

/// Submit in order on the portrait's command queue before skinning. The output is
/// a posed-space offset (meters) for each consecutive guide point, including roots.
@MainActor final class YunaPhysics {
    private typealias Point = SIMD3<Float>
    private typealias Vector = SIMD4<Float>
    private typealias Indices = SIMD4<Int32>
    private static let stride = 6

    // Keep these layouts in lockstep with YunaPhysics.metal.txt.
    private struct Node {
        var rest: Vector
        var binding: Indices
        var neighbors: Indices
        var response: Vector  // spring, damping, relative mass, maximum travel (m)
        var shape: Vector     // axial and bending compliance, cone cosine, contact thickness
        var fit: Vector       // tissue volume/slack/support/friction, or 0/cos/sin/twist compliance
    }

    private struct Collider {
        var a: Vector
        var b: Vector
        var oldA: Vector
        var oldB: Vector
    }

    private struct Capsule {
        let bone: Int
        let start: Point
        let end: Point
        let radius: Float
        let level: Float

        func posed(_ matrix: simd_float4x4, previous: Collider?) -> Collider {
            var a = matrix * Vector(start, 1)
            var b = matrix * Vector(end, 1)
            a.w = radius
            b.w = level
            return Collider(a: a, b: b, oldA: previous?.a ?? a, oldB: previous?.b ?? b)
        }
    }

    private enum Failure: Error { case invalidRig, missingFunction, allocation }
    private let predict: MTLComputePipelineState
    private let integrate: MTLComputePipelineState
    private let sample: MTLComputePipelineState
    private let nodes: MTLBuffer
    private let radii: MTLBuffer
    private let capsules: [Capsule]
    private let pivots: [Point]
    private var lastBounds: [Collider]
    private let predictions: MTLBuffer
    private let states: [MTLBuffer]
    let output: MTLBuffer
    private let guideCount: Int
    private let boneIDs: [Int]
    private var lastBones = [simd_float4x4]()
    // These palettes track solved ticks. lastBones tracks display frames,
    // including frames on which no simulation step ran.
    private var solvedBones: [[simd_float4x4]]
    private var displayBones: [simd_float4x4]
    private var current = 0
    private var hasPair = false
    private var clock = YunaPhysicsClock()
    var touches = [CompanionTouchForce]()
    private(set) var surfacePatches = [SIMD4<Float>]()
    private let guideKinds: [Int]

    // YPContact. The four strongest guide bindings are enough for all packed
    // vertices. Interpolating across a triangle can produce more than four.
    private struct Contact {
        var center = Vector.zero, previous = Vector.zero
        var pull = Vector.zero, velocity = Vector.zero
        var guides = Indices(repeating: -1)
        var weight = Vector.zero, along = Vector.zero
    }
    private struct Patch {
        let anchor: CompanionSurfaceQuery.Anchor
        var contact: Contact
        var joint: Int
        var local: Point
        var normal: Point
        var layer: Float
        var spring = CompanionContactSpring()
        var active = true
        var previousPosition: Point
        var limit: Float
        var last: Point
    }
    private var patches = [Patch]()

    // Store the patch in the dominant joint's frame. On release, it moves
    // with the original surface while the last contact impulse dissipates.
    private func updateContacts(_ bones: [simd_float4x4], quality: Indices) {
        guard !touches.isEmpty || !patches.isEmpty else { return }
        var live = [Patch]()
        for touch in touches.lazy.filter(\.active).prefix(5) {
            let hit = touch.hit
            guard let profile = touch.profile, bones.indices.contains(hit.joint),
                  profile.kind < 0 || quality[profile.kind] > 0 else { continue }
            let bindings = hit.guideWeights.filter { guideKinds.indices.contains($0.key) && $0.value > 0 }
            guard !bindings.keys.contains(where: { guideKinds[$0] == 0 }) else { continue }
            let links = bindings.filter { guideKinds[$0.key] == profile.kind }.sorted {
                $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
            }
            let response = touch.response(profile)
            var contact = Contact()
            // Keep the vertex patch attached to the grabbed triangle. The
            // fingertip itself sweeps a little farther than the patch as the
            // material slips, brushing nearby guides during a fast stroke.
            contact.center = Vector(hit.position + touch.drag, profile.radius)
            contact.previous = Vector(hit.position, touch.strength)
            contact.pull = Vector(response.pull, Float(profile.kind))
            contact.velocity = Vector(touch.velocity, profile.friction)
            for (index, binding) in links.prefix(4).enumerated() {
                contact.guides[index] = Int32(binding.key)
                contact.weight[index] = min(1, binding.value)
                contact.along[index] = min(1, max(0, hit.guidePosition[binding.key] ?? 0.5))
            }
            let bone = bones[hit.joint]
            let local = bone.transpose * (Vector(hit.position, 1) - bone.columns.3)
            let n = bone.transpose * Vector(response.patchNormal, 0)
            var patch = Patch(anchor: hit.anchor, contact: contact, joint: hit.joint,
                              local: Point(local.x, local.y, local.z), normal: Point(n.x, n.y, n.z),
                              layer: Float(hit.layer), previousPosition: hit.position,
                              limit: profile.compliance, last: hit.position)
            if let i = patches.firstIndex(where: { $0.anchor == hit.anchor }) {
                let prior = patches.remove(at: i)
                patch.spring = prior.spring
                let priorTip = prior.contact.center
                patch.previousPosition = Point(priorTip.x, priorTip.y, priorTip.z)
                patch.last = prior.last
            }
            live.append(patch)
        }
        // Limit the tails of rapidly replaced touches. Never replay an old
        // force on the guides, even if no explicit finger-up sample arrives.
        for var patch in patches where live.count < 10 && !patch.spring.settled {
            patch.active = false
            live.append(patch)
        }
        patches = live
    }

    private func stepContacts(dt: Float, fraction: Float, bones: [simd_float4x4],
                              encoder: MTLComputeCommandEncoder) {
        var contacts = [Contact]()
        for i in patches.indices {
            var patch = patches[i]
            var c = patch.contact
            let strength = patch.active ? c.previous.w : 0
            let transform = bones[patch.joint].transpose
            let d = transform * Vector(c.pull.x, c.pull.y, c.pull.z, 0)
            let v = transform * Vector(c.velocity.x, c.velocity.y, c.velocity.z, 0)
            let target = CompanionTouchForce.bound(Point(d.x, d.y, d.z), patch.limit)
            patch.spring.step(target: target * strength, speed: Point(v.x, v.y, v.z),
                              pressure: strength * c.velocity.w, limit: patch.limit, dt: dt)
            if patch.active && c.pull.w > 0 {
                let p = Point(c.center.x, c.center.y, c.center.z)
                let at = patch.previousPosition + fraction * (p - patch.previousPosition)
                c.center = Vector(at, c.center.w)
                c.previous = Vector(patch.last, strength)
                patch.last = at
                contacts.append(c)
            }
            patches[i] = patch
        }
        var count = UInt32(contacts.count)
        encoder.setBytes(&count, length: MemoryLayout<UInt32>.stride, index: 11)
        if contacts.isEmpty {
            // Bind a valid buffer even for the no-contact shader path.
            encoder.setBuffer(nodes, offset: 0, index: 10)
        } else {
            encoder.setBytes(contacts, length: contacts.count * MemoryLayout<Contact>.stride, index: 10)
        }
    }

    private func sampleContacts(bones: [simd_float4x4], fraction: Float) {
        surfacePatches.removeAll(keepingCapacity: true)
        for patch in patches {
            let bone = bones[patch.joint]
            let p = bone * Vector(patch.local, 1)
            let n = bone * Vector(patch.normal, 0)
            let d = patch.spring.previous + (patch.spring.offset - patch.spring.previous) * fraction
            let world = bone * Vector(d, 0)
            surfacePatches.append(Vector(p.x, p.y, p.z, patch.contact.center.w))
            surfacePatches.append(Vector(world.x, world.y, world.z, patch.layer))
            surfacePatches.append(Vector(n.x, n.y, n.z, 0))
        }
    }


    init(device: MTLDevice, library: MTLLibrary, guides: [YunaGuide], names: [String], rest: [SIMD3<Float>],
         character: CompanionCharacter? = nil, adultCharacter: Bool = false) throws {
        // A stale shader bundle must never interpret the 96-byte V2 node
        // buffer using the original 80-byte stride.
        guard MemoryLayout<Contact>.stride == 112, MemoryLayout<Node>.stride == 96, MemoryLayout<Collider>.stride == 64,
              names.count == rest.count, rest.allSatisfy({ simd_length_squared($0) < 100 }),
              (1...65536).contains(guides.count),
              guides.allSatisfy({ guide in
                  names.indices.contains(guide.bone) && (0...2).contains(guide.kind)
                  && guide.points.count == Self.stride && guide.mobility.count == Self.stride
                  && guide.points.allSatisfy { simd_length_squared($0) < 100 }
                  && guide.mobility.allSatisfy(\.isFinite)
              }) else { throw Failure.invalidRig }
        func pipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let fn = library.makeFunction(name: name) else { throw Failure.missingFunction }
            return try CompanionPipelineCache.shared.kernel(fn)
        }
        func upload<T>(_ data: [T]) throws -> MTLBuffer {
            guard let buffer = data.withUnsafeBytes({ raw in
                raw.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: raw.count, options: .storageModeShared) }
            }) else { throw Failure.allocation }
            return buffer
        }
        predict = try pipeline("yunaGuidePredictV4")
        integrate = try pipeline("yunaGuideStepV3")
        sample = try pipeline("yunaGuideSampleV3")
        guideCount = guides.count
        guideKinds = guides.map(\.kind)
        pivots = rest
        let ids = Set(guides.map(\.bone)).sorted()
        // Compact the 101-joint palette to the small subset that drives guides.
        // This keeps the entire immutable pose inside Metal's inline byte limit.
        guard ids.count * MemoryLayout<simd_float4x4>.stride <= 4096 else { throw Failure.invalidRig }
        boneIDs = ids
        displayBones = Array(repeating: matrix_identity_float4x4, count: ids.count)
        solvedBones = (0..<2).map { _ in Array(repeating: matrix_identity_float4x4, count: ids.count) }
        let slots = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, Int32($0)) })
        var particles = [Node]()
        for guide in guides {
            let (response, shape, fit) = Self.material(guide, character, adultCharacter)
            for j in 0..<Self.stride {
                let weight = j == 0 ? 0 : min(1, max(0, guide.mobility[j]))
                particles.append(Node(rest: Vector(guide.points[j], weight),
                                      binding: Indices(slots[guide.bone]!, Int32(guide.kind), -1, -1),
                                      neighbors: Indices(repeating: -1), response: response, shape: shape, fit: fit))
            }
        }
        Self.connect(&particles)
        nodes = try upload(particles)
        let shapes = Self.makeCapsules(names, rest)
        capsules = shapes
        lastBounds = shapes.map { $0.posed(matrix_identity_float4x4, previous: nil) }
        // A guide may deliberately lie inside a fitted garment or body capsule in
        // the bind pose. Preserve that clearance instead of inflating the mesh.
        var limits = [SIMD2<Float>]()
        limits.reserveCapacity(particles.count * shapes.count)
        for (i, node) in particles.enumerated() {
            let p = Point(node.rest.x, node.rest.y, node.rest.z)
            let a = particles[i % Self.stride == 0 ? i : i - 1].rest
            let middle = (p + Point(a.x, a.y, a.z)) * 0.5
            let kind = node.binding.y
            for shape in shapes {
                let edge = shape.end - shape.start
                func limit(_ point: Point) -> Float {
                    let t = simd_dot(point - shape.start, edge) / max(1e-8, simd_length_squared(edge))
                    let distance = simd_distance(point, shape.start + min(1, max(0, t)) * edge)
                    // VRM-style particle hit radius, measured independently
                    // from the body capsule and limited by the bind clearance.
                    let margin: Float = kind == 1 ? min(0.010, node.shape.w * (2 / 3))
                        : (kind == 2 ? min(0.005, node.shape.w * 0.3) : 0.002)
                    return min(shape.radius + margin, distance * (kind == 0 ? 0.87 : 0.995))
                }
                limits.append([limit(p), limit(middle)])
            }
        }
        radii = try upload(limits.isEmpty ? [SIMD2<Float>](repeating: .zero, count: 8) : limits)
        let bytes = particles.count * MemoryLayout<Vector>.stride
        guard let first = device.makeBuffer(length: 3 * bytes, options: .storageModePrivate),
              let second = device.makeBuffer(length: 3 * bytes, options: .storageModePrivate),
              let predicted = device.makeBuffer(length: bytes, options: .storageModePrivate),
              let offsets = device.makeBuffer(length: bytes, options: .storageModeShared)
        else { throw Failure.allocation }
        states = [first, second]
        predictions = predicted
        output = offsets
        output.label = "Yuna guide offsets"
    }

    func encode(command: MTLCommandBuffer, bones: [simd_float4x4], delta: Float, reset: Bool,
                options: CompanionOptions) -> MTLBuffer? {
        guard boneIDs.allSatisfy(bones.indices.contains),
              capsules.allSatisfy({ bones.indices.contains($0.bone) }),
              let encoder = command.makeComputeCommandEncoder() else { return nil }
        defer { encoder.endEncoding() }
        encoder.label = "Yuna fixed-step guide simulation"
        let frame = clock.advance(delta: delta, hz: options.simHz, reset: reset || lastBones.count != bones.count)
        if frame.reset {
            patches.removeAll(keepingCapacity: true)
            hasPair = false
            lastBones = bones
        }
        var quality = Indices(clampingLevel(options.softBody), clampingLevel(options.hairPhysics),
                              clampingLevel(options.cloth), clampingLevel(options.collisions))
        updateContacts(bones, quality: quality)
        let iterations = Float(min(8, max(2, options.iterations)))
        func dispatch(_ pipeline: MTLComputePipelineState, _ count: Int) {
            encoder.setComputePipelineState(pipeline)
            // Some simulator and older GPU families require uniform threadgroups.
            let width = pipeline.threadExecutionWidth
            var limit = UInt32(count)
            encoder.setBytes(&limit, length: MemoryLayout<UInt32>.stride, index: 8)
            encoder.dispatchThreadgroups(MTLSize(width: (count + width - 1) / width, height: 1, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))
        }
        if frame.reset || frame.count > 0 {
            encoder.setBuffer(nodes, offset: 0, index: 0)
            encoder.setBuffer(radii, offset: 0, index: 1)
            encoder.setBuffer(predictions, offset: 0, index: 9)
            encoder.setBytes(&quality, length: MemoryLayout<Indices>.stride, index: 6)
            // Serial dispatches over tracked buffers expose all predictions before
            // any guide reads its neighbors. The solver writes only its own chain.
            for step in 0..<max(1, frame.count) {
                let dt = step == 0 ? frame.firstSeconds : frame.seconds
                var params = Vector(dt, iterations, Float(capsules.count), frame.reset ? 1 : 0)
                encoder.setBytes(&params, length: MemoryLayout<Vector>.stride, index: 7)
                let t = frame.poseFraction(step: step, delta: delta)
                func posed(_ i: Int) -> simd_float4x4 {
                    if t >= 1 { return bones[i] }
                    // Interpolate about the joint instead of blending matrices,
                    // which shortens the guide during a fast head turn.
                    let a = lastBones[i], b = bones[i]
                    let pivot = Vector(pivots[i], 1)
                    var pose = simd_float4x4(simd_slerp(simd_quatf(a), simd_quatf(b), t))
                    pose.columns.3 = a * pivot + ((b * pivot) - (a * pivot)) * t - pose * Vector(pivots[i], 0)
                    return pose
                }
                // setBytes copies immediately. Reuse these CPU palettes
                // and collider slots through all substeps, including hitches.
                let next = 1 - current
                for (slot, id) in boneIDs.enumerated() { solvedBones[next][slot] = posed(id) }
                let size = boneIDs.count * MemoryLayout<simd_float4x4>.stride
                encoder.setBytes(solvedBones[next], length: size, index: 2)
                let prior = frame.reset ? next : current
                encoder.setBytes(solvedBones[prior], length: size, index: 12)
                for (slot, shape) in capsules.enumerated() {
                    let old = frame.reset ? nil : lastBounds[slot]
                    lastBounds[slot] = shape.posed(posed(shape.bone), previous: old)
                }
                if lastBounds.isEmpty {
                    encoder.setBuffer(radii, offset: 0, index: 3)
                } else {
                    encoder.setBytes(lastBounds, length: lastBounds.count * MemoryLayout<Collider>.stride, index: 3)
                }
                encoder.setBuffer(states[current], offset: 0, index: 4)
                stepContacts(dt: dt, fraction: t, bones: bones, encoder: encoder)
                dispatch(predict, guideCount)
                current = next
                encoder.setBuffer(states[current], offset: 0, index: 5)
                dispatch(integrate, guideCount)
                hasPair = !frame.reset
            }
        }
        lastBones = bones
        // Re-express both offsets in the displayed attachment frame. Reusing a
        // world-space offset from an older tick turns lateral bend into axial
        // stretch on a rotating joint, especially when simulation Hz < display Hz.
        let before = hasPair ? 1 - current : current
        for (slot, id) in boneIDs.enumerated() { displayBones[slot] = bones[id] }
        let size = displayBones.count * MemoryLayout<simd_float4x4>.stride
        var blend = hasPair ? frame.fraction : 1
        encoder.setBuffer(states[before], offset: 0, index: 0)
        encoder.setBuffer(states[current], offset: 0, index: 1)
        encoder.setBuffer(output, offset: 0, index: 2)
        encoder.setBytes(solvedBones[before], length: size, index: 3)
        encoder.setBytes(solvedBones[current], length: size, index: 4)
        encoder.setBytes(displayBones, length: size, index: 5)
        encoder.setBuffer(nodes, offset: 0, index: 7)
        encoder.setBytes(&blend, length: MemoryLayout<Float>.stride, index: 6)
        dispatch(sample, guideCount * Self.stride)
        sampleContacts(bones: bones, fraction: blend)
        return output
    }

    private func clampingLevel(_ value: Int) -> Int32 { Int32(min(3, max(0, value))) }

    // Relative masses include a share of the material suspended below the root.
    // A longer lock gains inertia, while trim, bows and hardware retain their shape.
    private static func material(_ guide: YunaGuide, _ character: CompanionCharacter?,
                                 _ adult: Bool) -> (Vector, Vector, Vector) {
        let length = zip(guide.points, guide.points.dropFirst()).reduce(Float.zero) {
            $0 + simd_distance($1.0, $1.1)
        }
        let bulk = min(1.55, max(0.60, sqrt(length / 0.22)))
        var fit = Vector.zero
        var dynamics: Vector
        let shape: Vector
        switch guide.kind {
        case 0 where adult && length > 0.005:
            let region = guide.tissue
            func value(_ raw: Float?, _ fallback: Float, _ range: ClosedRange<Float>) -> Float {
                let number = raw ?? fallback
                return number.isFinite ? min(range.upperBound, max(range.lowerBound, number)) : fallback
            }
            // Dimension comes from each side's attachment-to-surface depth.
            // A fitted garment shares those controls. A separate fabric guide
            // with role "garment" can also exchange contact with this region.
            let depth = min(1.25, max(0.70, length / 0.07))
            let density = value(region?.density, 1, 0.65...1.4)
            let coverage = value(region?.coverage, 1, 0...1)
            let support = coverage * value(region?.support, 0.58, 0...1)
            let elasticity = value(region?.elasticity, 1, 0.7...1.6)
            let ratio = value(region?.dampingRatio, 0.62, 0.50...1.1)
            let stiffness = (370 + 315 * support) * elasticity
            let mass = min(1.55, max(0.60, density * depth * depth * depth))
            let damping = 2 * (ratio + 0.17 * support) * sqrt(stiffness)
            let travel = min(0.021, length * 0.26) * (1 - 0.31 * support)
            dynamics = [stiffness, damping, mass, travel]
            shape = [0.000032 / elasticity, 0.00016 / elasticity, 0.966 + 0.019 * support, 0.024 * depth]
            fit = [0.00000018 * depth / elasticity, value(region?.clearance, 0.002, 0...0.012),
                   support, value(region?.friction, 0.36, 0...0.9)]
        case 0:
            // The skin and its fitted outer garment share a ribcage attachment.
            // The stiffer panels in the fitted looks reduce both travel and recoil.
            let support: Float = character == .ribbon ? 1.16 : 1
            dynamics = [430 * support, 20 * support, 1.06, 0.017 / support]
            shape = [0.000018, 0.00022, 0.968, 0.023]
        case 1:
            switch guide.role {
            case "fringe":
                dynamics = [215, 11, 0.84 * bulk, 0.026]
                shape = [0.000002, 0.00019, 0.91, 0.008]
            case "lock":
                dynamics = [102, 7.0, bulk, 0.062]
                shape = [0.000002, 0.00038, 0.81, 0.011]
            case "braid":
                dynamics = [132, 10.5, 1.28 * bulk, min(0.074, length * 0.35)]
                shape = [0.000001, 0.000135, 0.9, 0.015]
            case "tail":
                // The longest bundles still clear the portrait's 90 mm envelope.
                dynamics = [72, 8.8, 1.13 * bulk, 0.086]
                shape = [0.000001, 0.00049, 0.74, 0.020]
            default:
                dynamics = [94, 7.1, bulk, min(0.086, max(0.032, 0.46 * length))]
                shape = [0.000002, 0.00034, 0.82, 0.009]
            }
            switch character {
            case .lumine: dynamics.x *= 0.91
            case .ribbon: dynamics.z *= 0.90
            case nil: break
            }
        default:
            switch guide.role {
            case "earring":
                dynamics = [125, 7, 1.22, min(0.038, length * 0.47)]
                shape = [0.0000002, 0.000015, 0.79, 0.005]
            case "ear":
                dynamics = [270, 12, bulk, 0.032]
                shape = [0.000003, 0.000075, 0.92, 0.014]
            case "skirt", "dress":
                dynamics = [156, 13, 1.14 * bulk, min(0.045, length * 0.22)]
                shape = [0.000004, 0.00023, 0.86, 0.013]
            case "veil":
                dynamics = [68, 8.6, 0.63 * bulk, min(0.045, length * 0.4)]
                shape = [0.000007, 0.00062, 0.76, 0.006]
            case "ribbon":
                dynamics = [83, 6.1, 0.76 * bulk, 0.045]
                shape = [0.000006, 0.00055, 0.73, 0.009]
            default:
                dynamics = [184, 12, bulk, 0.045]
                shape = [0.000008, 0.00027, 0.88, 0.016]
            }
        }
        if adult && guide.kind == 2 && guide.role == "garment" {
            fit.x = -1
        } else if guide.kind > 0 {
            // A cross-strip director is meaningful only between neighbours
            // with the same attachment. Cos/sin are constant over the solve.
            let angle: Float
            switch guide.role {
            case "skirt", "dress", "braid": angle = 0.35
            case "veil", "ribbon": angle = 0.64
            default: angle = 0.51
            }
            fit = [0, cos(angle), sin(angle), shape.y * 0.34]
        }
        return (dynamics, shape, fit)
    }

    /// Find the closest segment on each nearby guide, not four samples from
    /// a single strand. Runtime contact projects onto those deformed segments.
    private static func connect(_ nodes: inout [Node]) {
        let p = nodes.map { Point($0.rest.x, $0.rest.y, $0.rest.z) }
        typealias Cell = SIMD3<Int32>
        let cells = p.map { Cell(floor($0 / 0.12)) }
        let spans = nodes.indices.filter { $0 % stride != stride - 1 }
        let buckets = Dictionary(grouping: spans, by: { cells[$0] })
        for i in nodes.indices where nodes[i].rest.w > 0 {
            let kind = nodes[i].binding.y
            let reach: Float = kind == 2 ? 0.115 : 0.085
            var neighbors = [Int: (id: Int, d: Float)]()
            var other: Int32 = -1
            var otherDistance: Float = 0.065 * 0.065
            var garmentDistance: Float = 0.04 * 0.04
            for dx: Int32 in -2...2 {
                for dy: Int32 in -2...2 {
                    for dz: Int32 in -2...2 {
                        let cell = cells[i] &+ Cell(dx, dy, dz)
                        guard let candidates = buckets[cell] else { continue }
                        for j in candidates where j / stride != i / stride {
                            let edge = p[j + 1] - p[j]
                            let t = simd_dot(p[i] - p[j], edge) / max(1e-9, simd_length_squared(edge))
                            let d = simd_distance_squared(p[i], p[j] + min(1, max(0, t)) * edge)
                            if nodes[i].fit.x * nodes[j].fit.x < 0 {
                                // Keep the opposing garment accessible even if
                                // hair or trim happens to be closer in bind pose.
                                if d < garmentDistance {
                                    nodes[i].binding.w = Int32(j)
                                    garmentDistance = d
                                }
                            } else if nodes[j].binding.y != kind {
                                if d < otherDistance {
                                    other = Int32(j)
                                    otherDistance = d
                                }
                            } else if d < (neighbors[j / stride]?.d ?? reach * reach) {
                                neighbors[j / stride] = (j, d)
                            }
                        }
                    }
                }
            }
            let sorted = neighbors.values.sorted { $0.d == $1.d ? $0.id < $1.id : $0.d < $1.d }
            for (slot, pair) in sorted.prefix(4).enumerated() {
                nodes[i].neighbors[slot] = Int32(pair.id)
            }
            nodes[i].binding.z = other
        }
    }

    private static func makeCapsules(_ names: [String], _ rest: [Point]) -> [Capsule] {
        var result = [Capsule]()
        func joint(_ name: String) -> Point? {
            names.firstIndex(of: "CC_Base_" + name).map { rest[$0] }
        }
        func add(_ name: String, _ a: Point, _ b: Point, _ r: Float, _ level: Float = 1) {
            guard let id = names.firstIndex(of: "CC_Base_" + name) else { return }
            result.append(Capsule(bone: id, start: a, end: b, radius: r, level: level))
        }
        // Fit each form in its own bind space. The eye sockets locate the
        // forehead and cheeks independently of hats or bows above the scalp.
        let scale = min(1.12, max(0.85, (joint("Head")?.y ?? 1.4) / 1.4))
        if let head = joint("Head"), let eye = joint("L_Eye") {
            let skull = Point(head.x, eye.y, head.z - 0.012 * scale)
            add("Head", skull, skull + Point(0, 0.052, 0) * scale, 0.086 * scale)
            let face = Point(head.x, eye.y, eye.z)
            add("Head", face, face + Point(0, 0.054, 0) * scale, 0.062 * scale)
            add("Head", face - Point(0, 0.038, -0.008) * scale, face, 0.05 * scale)
            if let neck = joint("NeckTwist01") {
                add("NeckTwist01", neck, head, 0.038 * scale)
                let chest = neck + Point(0, -0.107, 0.042) * scale
                add("Spine02", chest - Point(0.041, 0, 0), chest + Point(0.041, 0, 0), 0.086 * scale)
                if let waist = joint("Waist") {
                    add("Spine01", waist, chest, 0.084 * scale)
                    let back = Point(0, 0, -0.067) * scale
                    add("Spine02", waist + back, chest + back, 0.046 * scale)
                }
            }
        } else {
            // CC5 fallback for cropped rigs without an eye joint.
            add("Head", [0, 1.4867, -0.0055], [0, 1.5526, -0.0055], 0.0702)
        }
        for side in ["L_", "R_"] {
            func limb(_ start: String, _ end: String, _ radius: Float, _ level: Float = 1) {
                if let a = joint(side + start), let b = joint(side + end) {
                    add(side + start, a, b, radius * scale, level)
                }
            }
            // A zero-length capsule is a sphere. Seal the hinge when
            // the forearm or knee folds through a sharp angle.
            limb("Upperarm", "Upperarm", 0.048, 2)
            limb("Forearm", "Forearm", 0.040, 3)
            limb("Calf", "Calf", 0.068, 3)
            limb("Clavicle", "Upperarm", 0.042)
            limb("Upperarm", "Forearm", 0.038)
            limb("Forearm", "Hand", 0.032, 2)
            limb("Hand", "Mid1", 0.029, 2)
            limb("Mid1", "Mid3", 0.017, 3)
            limb("Thigh", "Calf", 0.066)
            limb("Calf", "Foot", 0.047, 3)
            if let hip = joint("Hip"), let thigh = joint(side + "Thigh") {
                add("Hip", hip, thigh, 0.083 * scale)
            }
        }
        return result
    }
}
