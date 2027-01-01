import Foundation
import simd

/// Bidirectional adapter for the 30-joint MotionBricks SOMA graph. PMX
/// palettes map vertices from bind space to world, whereas SOMA conditions
/// each joint on an absolute, oriented basis and a position in metres.
nonisolated struct CompanionSOMA: Sendable {
    struct Request: Sendable {
        let global, local, poses: [Float]
        fileprivate let unalign: simd_quatf
        fileprivate let origin: SIMD3<Float>
        fileprivate let start, end: Frame
    }

    struct Frame: Sendable {
        let rotations: [simd_quatf]
        let offset: SIMD3<Float>
        let contact: SIMD2<Float>
    }

    private typealias Q = simd_quatf
    private typealias V = SIMD3<Float>
    private static let identity = Q(real: 1, imag: .zero)
    private static let up = V(0, 1, 0)
    private static let count = 30
    private static let names: [String?] = [
        "Hip", "Waist", "Spine01", "Spine02", "NeckTwist01", "NeckTwist02", "Head",
        nil, nil, nil, // Jaw and eyes stay under the facial and viseme controllers.
        "L_Clavicle", "L_Upperarm", "L_Forearm", "L_Hand", nil, nil,
        "R_Clavicle", "R_Upperarm", "R_Forearm", "R_Hand", nil, nil,
        "L_Thigh", "L_Calf", "L_Foot", nil, "R_Thigh", "R_Calf", "R_Foot", nil
    ]
    private static let parent = [
        -1, 0, 1, 2, 3, 4, 5, 6, 6, 6, 3, 10, 11, 12, 13, 13, 3, 16, 17, 18, 19, 19,
        0, 22, 23, 24, 0, 26, 27, 28
    ]
    private static let bind: [simd_float4x4]? = {
        guard let url = Bundle.main.url(forResource: "soma_bind", withExtension: "f32",
                                        subdirectory: "CompanionAssets/SOMA"),
              let data = try? Data(contentsOf: url),
              data.count == count * MemoryLayout<simd_float4x4>.stride else { return nil }
        let matrices = data.withUnsafeBytes { buffer in
            (0..<count).map { buffer.loadUnaligned(fromByteOffset: $0 * MemoryLayout<simd_float4x4>.stride,
                                                   as: simd_float4x4.self) }
        }
        guard matrices.allSatisfy({ rigid($0) && length($0.columns.3) < 4 })
        else { return nil }
        return matrices
    }()

    let mapped: [Int]
    private let joint: [Int?]
    private let parents: [Int]
    private let tracked: [Bool]
    private let hip: Int
    private let root: V
    private let scale: Float
    private let rotation: [Q]
    private let basis: [Q]
    private let localBind: [V]

    init?(index: [String:Int], rest: [SIMD3<Float>], parents: [Int]) {
        guard let bind = Self.bind, rest.count == parents.count,
              parents.indices.allSatisfy({ parents[$0] >= -1 && parents[$0] < $0 }),
              index.values.allSatisfy({ rest.indices.contains($0) }),
              let hip = index["Hip"], rest[hip].y > 0.1, rest.allSatisfy({ length($0) < 5 })
        else { return nil }
        let joint = Self.names.map { $0.flatMap { index[$0] } }
        // A missing twist/helper is harmless. An unidentifiable head or
        // missing limb chain should use the procedural path instead.
        guard [6,11,12,13,17,18,19,22,23,24,26,27,28].allSatisfy({ joint[$0] != nil })
        else { return nil }
        let positions = bind.map { Self.xyz($0.columns.3) }
        let rotation = bind.map { simd_normalize(Q($0)) }
        var local = [V](repeating: .zero, count: Self.count)
        var basis = rotation
        for j in 1..<Self.count {
            let p = Self.parent[j]
            local[j] = rotation[p].inverse.act(positions[j] - positions[p])
        }
        // Map the bind directions once. MMD A-poses differ both in arm drop
        // and in forearm twist. A per-joint direction calibration avoids
        // feeding a permanent bent wrist / raised elbow into the network.
        for j in [10,11,12,13,16,17,18,19,22,23,26,27] {
            guard let a = joint[j] else { continue }
            let hand = j == 13 || j == 19
            let child = hand ? index[j == 13 ? "L_Mid3" : "R_Mid3"] : joint[j + 1]
            guard let b = child else { continue }
            let src = positions[j + (hand ? 2 : 1)] - positions[j]
            let dst = rest[b] - rest[a]
            guard length_squared(src) > 0.000001, length_squared(dst) > 0.000001 else { continue }
            let adjustment = Q(from: normalize(src), to: normalize(dst))
            basis[j] = simd_normalize(adjustment * rotation[j])
        }
        let mapped = joint.compactMap { $0 }
        guard Set(mapped).count == mapped.count else { return nil }
        var tracked = [Bool](repeating: false, count: parents.count)
        for i in mapped { tracked[i] = true }
        self.mapped = mapped
        self.tracked = tracked
        self.joint = joint
        self.parents = parents
        self.hip = hip
        self.root = rest[hip]
        self.scale = positions[0].y / rest[hip].y
        self.rotation = rotation
        self.basis = basis
        self.localBind = local
    }

    /// Four recent samples followed by four target poses, all at 30 Hz.
    /// Align the last context heading to +X and keep vertical displacement.
    func encode(_ poses: [[simd_float4x4]]) -> Request? {
        guard poses.count == 8, poses.allSatisfy({ $0.count == parents.count }) else { return nil }
        // A unit determinant alone also accepts reciprocal scale and shear.
        // Validate before constructing any quaternion, including helper parents
        // used by endpoint() that do not have a direct SOMA counterpart.
        for pose in poses {
            for i in mapped {
                guard Self.rigid(pose[i]) else { return nil }
                let p = parents[i]
                if p >= 0 && !tracked[p] && !Self.rigid(pose[p]) { return nil }
            }
        }
        var global = [Float](repeating: 0, count: 8 * 5)
        var local = [Float](repeating: 0, count: 8 * 4)
        var features = [Float](repeating: 0, count: 8 * 267)
        var points = [V](repeating: .zero, count: Self.count)
        var axes = [Q](repeating: Self.identity, count: Self.count)
        let pivot = Self.xyz(poses[3][hip] * SIMD4(root, 1))
        let origin = V(pivot.x, 0, pivot.z)
        let across = Q(poses[3][hip]).act(basis[0].act(localBind[26] - localBind[22]))
        guard length_squared(cross(Self.up, across)) > 0.000001 else { return nil }
        let align = Q(angle: .pi / 2 - Self.heading(across), axis: Self.up)
        var previous: Float = 0
        for (f, palette) in poses.enumerated() {
            let translation = Self.xyz(palette[hip] * SIMD4(root, 1))
            let position = align.act((translation - origin) * scale)
            points[0] = position
            let horizontal = V(position.x, 0, position.z)
            for j in 0..<Self.count {
                let p = Self.parent[j]
                if let index = joint[j] {
                    axes[j] = simd_normalize(align * Q(palette[index]) * basis[j])
                } else {
                    // Untracked toe tips, fingers and facial landmarks move
                    // with the nearest tracked parent in the reference pose.
                    axes[j] = axes[p] * rotation[p].inverse * rotation[j]
                }
                if j > 0 {
                    points[j] = points[p] + axes[p].act(localBind[j])
                    Self.write(points[j] - horizontal, &features, 267 * f + (j - 1) * 3)
                }
                let columns = simd_float3x3(axes[j]).columns
                let offset = 267 * f + 87 + 6 * j
                Self.write(columns.0, &features, offset)
                Self.write(columns.1, &features, offset + 3)
            }
            let heading = Self.heading(points[26] - points[22])
            Self.write(position, &global, f * 5)
            global[f * 5 + 3] = cos(heading)
            global[f * 5 + 4] = sin(heading)
            local[f * 4 + 3] = position.y
            // The last velocity of each token is unknown. Do not invent a
            // 1/30 s displacement that teleports from context to goal.
            if f != 0 && f != 4 {
                let delta = heading - previous
                let i = (f - 1) * 4
                local[i] = 30 * atan2(sin(delta), cos(delta))
                local[i + 1] = 30 * (position.x - global[(f - 1) * 5])
                local[i + 2] = 30 * (position.z - global[(f - 1) * 5 + 2])
            }
            previous = heading
        }
        guard global.allSatisfy(\.isFinite), local.allSatisfy(\.isFinite),
              features.allSatisfy(\.isFinite) else { return nil }
        return Request(global: global, local: local, poses: features, unalign: align.inverse,
                       origin: origin, start: endpoint(poses[3]), end: endpoint(poses[4]))
    }

    func decode(_ data: [Float], count: Int, request: Request) -> [Frame]? {
        guard (6...16).contains(count), data.count == 64 * 366,
              request.start.rotations.count == parents.count, request.end.rotations.count == parents.count
        else { return nil }
        let valid = count * 4 - 6
        var frames = [Frame]()
        frames.reserveCapacity(valid)
        var world = [Q](repeating: Self.identity, count: parents.count)
        for f in 0..<valid {
            let base = (f + 3) * 366
            guard data[base..<(base + 366)].allSatisfy(\.isFinite) else { return nil }
            let position = request.origin + request.unalign.act(Self.read(data, base)) / scale
            guard length(position - root) < 6 else { return nil }
            for j in joint.indices {
                guard let i = joint[j] else { continue }
                let offset = base + 92 + 6 * j
                let u = Self.read(data, offset)
                let v = Self.read(data, offset + 3)
                let w = cross(u, v)
                let uu = length_squared(u), vv = length_squared(v)
                guard (0.000001...16).contains(uu), (0.000001...16).contains(vv),
                      length_squared(w) > max(0.000001, 0.0001 * uu * vv) else { return nil }
                let x = normalize(u), z = normalize(w)
                let raw = Q(simd_float3x3(x, cross(z, x), z))
                world[i] = simd_normalize(request.unalign * raw * basis[j].inverse)
            }
            var local = [Q](repeating: Self.identity, count: parents.count)
            for i in parents.indices {
                let p = parents[i]
                if tracked[i] {
                    local[i] = p < 0 ? world[i] : simd_normalize(world[p].inverse * world[i])
                } else if p >= 0 { world[i] = world[p] }
            }
            let left = max(data[base + 362], data[base + 363])
            let right = max(data[base + 364], data[base + 365])
            let support = SIMD2<Float>(min(1, max(0, left)), min(1, max(0, right)))
            frames.append(Frame(rotations: local, offset: position - root, contact: support))
        }
        // Correct both endpoints in local joint space so a new neural block
        // begins at the last displayed pose and reaches its first target.
        let first = frames[0], last = frames[valid - 1]
        let start = request.start, end = request.end
        let a = start.offset - first.offset, b = end.offset - last.offset
        let corrections = mapped.map { i in
            (i, first.rotations[i].inverse * start.rotations[i], last.rotations[i].inverse * end.rotations[i])
        }
        for f in frames.indices {
            // Endpoint correction has zero velocity at either end. Interpolate
            // corrections on one shortest arc instead of composing two turns
            // about possibly opposed axes.
            let u = Float(f) / Float(valid - 1)
            let t = u * u * (3 - 2 * u)
            let offset = frames[f].offset + a * (1 - t) + b * t
            if f > 0 && distance(offset, frames[f-1].offset) > 0.45 { return nil }
            var local = frames[f].rotations
            for (i, l, r) in corrections {
                let q = simd_normalize(local[i] * simd_slerp(l, r, t))
                let reference = f == 0 ? start.rotations[i] : frames[f-1].rotations[i]
                let cosine = dot(reference.vector, q.vector)
                // A 120° jump within one 30 Hz sample is a broken prediction.
                // Keep equivalent q and -q in the same hemisphere at seams.
                guard abs(cosine) > 0.5 else { return nil }
                local[i] = cosine < 0 ? Q(vector: -q.vector) : q
            }
            frames[f] = Frame(rotations: local, offset: offset, contact: frames[f].contact)
        }
        return frames
    }

    private func endpoint(_ palette: [simd_float4x4]) -> Frame {
        var local = [Q](repeating: Self.identity, count: parents.count)
        for i in mapped {
            let p = parents[i]
            let world = Q(palette[i])
            local[i] = simd_normalize(p < 0 ? world : Q(palette[p]).inverse * world)
        }
        return Frame(rotations: local, offset: Self.xyz(palette[hip] * SIMD4(root, 1)) - root,
                     contact: .zero)
    }

    private static func rigid(_ m: simd_float4x4) -> Bool {
        let (x, y, z, p) = m.columns
        return abs(x.w) + abs(y.w) + abs(z.w) < 0.001 && abs(p.w - 1) < 0.001
            && length_squared(p) < 256
            && abs(length_squared(x) - 1) < 0.005 && abs(length_squared(y) - 1) < 0.005
            && abs(dot(x, y)) < 0.005 && length_squared(cross(xyz(x), xyz(y)) - xyz(z)) < 0.0001
    }

    private static func heading(_ across: V) -> Float {
        let forward = cross(up, across)
        return atan2(forward.x, forward.z)
    }

    private static func xyz(_ v: SIMD4<Float>) -> V { [v.x, v.y, v.z] }
    private static func read(_ data: [Float], _ i: Int) -> V { [data[i], data[i + 1], data[i + 2]] }
    private static func write(_ v: V, _ data: inout [Float], _ i: Int) {
        data[i] = v.x
        data[i + 1] = v.y
        data[i + 2] = v.z
    }
}

extension CompanionSOMA {
    /// Local-space measurements before ownership masks and before final IK.
    /// Angles are radians, positions metres and durations milliseconds.
    struct Diagnostics: Sendable {
        var queued = 0
        var leadMS: Double = 0
        var ageMS: Double = 0
        var generation = 0
        var rejected = 0
        var underruns = 0
        var invalidKnots = 0
        var seamAngle: Float = 0
        var seamDistance: Float = 0
        var rawAngle: Float = 0
        var residualStep: Float = 0
        var rootStep: Float = 0
    }

    /// One bounded timeline on the presentation clock. Results from workers
    /// can change only future samples beyond the prebuffer. Adjacent blocks
    /// share the same grid as the measured 30 Hz conditioning history.
    struct Timeline {
        private struct Knot {
            let time: Double
            let origin: Double
            let pose: Frame
        }
        private var pending: [Knot] = []
        private var playing = false
        private(set) var diagnostics = Diagnostics()
        var end: Double? { pending.last?.time }

        mutating func flush() {
            pending.removeAll(keepingCapacity: true)
            playing = false
            diagnostics.queued = 0
            diagnostics.leadMS = 0
            diagnostics.ageMS = 0
            diagnostics.seamDistance = 0
            diagnostics.seamAngle = 0
        }

        mutating func reject() { diagnostics.rejected &+= 1 }

        private static func interpolate(_ a: Frame, _ b: Frame, _ t: Float, _ joints: [Int]) -> Frame {
            if t <= 0 { return a }
            if t >= 1 { return b }
            var rotations = a.rotations
            for i in joints { rotations[i] = simd_slerp(a.rotations[i], b.rotations[i], t) }
            return Frame(rotations: rotations, offset: a.offset + (b.offset-a.offset)*t,
                         contact: a.contact + (b.contact-a.contact)*t)
        }

        private func sample(at time: Double, joints: [Int]) -> Frame? {
            guard let first = pending.first, time >= first.time - 1e-7,
                  let last = pending.last, time <= last.time + 1e-7 else { return nil }
            guard let right = pending.firstIndex(where: { $0.time > time }) else { return last.pose }
            guard right > 0 else { return first.pose }
            let a = pending[right-1], b = pending[right]
            if time <= a.time + 1e-7 { return a.pose }
            guard b.time-a.time < 1.001/30 else { return nil }
            return Self.interpolate(a.pose, b.pose, Float((time-a.time)/(b.time-a.time)), joints)
        }

        /// A single change of direction is a valid accent. Two consecutive
        /// near-opposite changes at the 30 Hz sampling limit indicate an
        /// unresolved oscillation. Reject only the interior joint samples.
        /// Keep both boundary poses, contact data and all committed times.
        private static func validateDirections(_ knots: inout [Knot], from start: Int,
                                               joints: [Int]) -> Int {
            guard knots.count >= 4 else { return 0 }
            var repaired = 0
            for j in joints {
                var previous = V.zero
                var reversals = 0
                func repair(through end: Int) {
                    guard reversals >= 2 else { return }
                    let begin = max(start - 1, end - reversals - 1)
                    guard end > begin + 1 else { return }
                    let a = knots[begin], b = knots[end]
                    for i in (begin+1)..<end {
                        let k = knots[i]
                        let t = Float((k.time-a.time)/(b.time-a.time))
                        var q = k.pose.rotations
                        q[j] = simd_slerp(a.pose.rotations[j], b.pose.rotations[j], t)
                        let pose = Frame(rotations:q, offset:k.pose.offset, contact:k.pose.contact)
                        knots[i] = Knot(time:k.time, origin:k.origin, pose:pose)
                        repaired += 1
                    }
                }
                for i in max(1, start-1)..<knots.count {
                    let a = knots[i-1], b = knots[i]
                    let d = b.pose.rotations[j] * a.pose.rotations[j].inverse
                    // Signed chord velocity in the parent frame. The floor
                    // excludes quantization noise and sub-degree adjustments.
                    let v = b.time-a.time > 1.001/30 ? V.zero : d.imag * (d.real < 0 ? -60 : 60)
                    let u2 = length_squared(previous), v2 = length_squared(v)
                    if min(u2,v2) > 0.25 && dot(v,previous) < -0.5 * sqrt(u2*v2) {
                        reversals += 1
                    } else {
                        repair(through:i-1)
                        reversals = 0
                    }
                    previous = v
                }
                repair(through:knots.count-1)
            }
            return repaired
        }

        /// Compare predictions at identical timestamps, never the previous
        /// block's last frame against a late block's first. Reject inconsistent
        /// windows atomically so a bad result cannot erase committed poses.
        mutating func enqueue(_ frames: [Frame], origin: Double, now: Double, joints: [Int]) -> Bool {
            let hz = 30.0
            guard frames.count == 18, now.isFinite, origin.isFinite, origin <= now,
                  now - origin < 14 / hz, let size = frames.first?.rotations.count,
                  joints.allSatisfy({ $0 >= 0 && $0 < size }),
                  frames.allSatisfy({ frame in
                      frame.rotations.count == size && length_squared(frame.offset).isFinite
                      && length_squared(frame.contact).isFinite && joints.allSatisfy {
                          abs(length_squared(frame.rotations[$0].vector) - 1) < 0.002
                      }
                  }), pending.last.map({ $0.pose.rotations.count == size && $0.origin < origin }) ?? true else { reject(); return false }
            // Keep the next interpolation bracket intact even if Run completes
            // halfway through that bracket. Never delay the semantic target.
            let cut = Int(ceil((now-origin)*hz - 1e-4)) + 1
            let seam = origin + Double(cut) / hz
            // Reconcile at one timestamp. A short overlap (even 1–2 samples)
            // must not dictate the speed of a correction. Express the mismatch
            // as a parent-frame rotation vector and its first derivative.
            let anchor = sample(at: seam, joints: joints)
            let prior = sample(at: seam - 1/hz, joints: joints)
            var next = pending.filter { $0.time < seam - 1e-7 }
            var error: Float = 0
            var distanceError: Float = 0
            var dp = V.zero, dv = V.zero
            var angular = [(Int,V,V)]()
            let ticks = Float(frames.count - 1 - cut)
            func logRotation(_ q: Q) -> V {
                let v = q.real < 0 ? -q.imag : q.imag
                let r = length(v)
                return v * (r < 1e-6 ? 2 : 2 * atan2(r,abs(q.real))/r)
            }
            if let anchor {
                dp = anchor.offset - frames[cut].offset
                distanceError = length(dp)
                if let prior {
                    dv = dp - (prior.offset - frames[cut-1].offset)
                }
                for j in joints {
                    let delta = logRotation(anchor.rotations[j] * frames[cut].rotations[j].inverse)
                    var v = V.zero
                    if let prior {
                        v = delta - logRotation(prior.rotations[j] * frames[cut-1].rotations[j].inverse)
                    }
                    guard length_squared(v).isFinite, length_squared(delta).isFinite else {
                        reject()
                        return false
                    }
                    error = max(error, length(delta))
                    angular.append((j,delta,v))
                }
                guard error <= 2.36, distanceError <= 0.45, ticks >= 2 else { reject(); return false }
            }
            for i in cut..<frames.count {
                let timestamp = origin + Double(i)/hz
                var frame = frames[i]
                if let anchor, i == cut {
                    frame = anchor
                } else if let anchor, i < frames.count-1 {
                    // Hermite offset with prescribed start derivative and zero
                    // end derivative and curvature. The forecast endpoint and
                    // duration are unchanged and the correction never recurs
                    // on the already committed prefix.
                    let u = Float(i-cut)/ticks
                    let t = u*u*u*(10+u*(-15+6*u))
                    let w = (1-u)*(1-u)*(1-u)*u*(1+3*u)*ticks
                    var rotations = frame.rotations
                    for (j,r,velocity) in angular {
                        let v = r * (1-t) + velocity*w
                        let angle = length(v)
                        if angle > 1e-7 {
                            rotations[j] = simd_normalize(Q(angle:angle,axis:v/angle)*rotations[j])
                        }
                    }
                    frame = Frame(rotations:rotations,offset:frame.offset+dp*(1-t)+dv*w,
                                  contact:anchor.contact+(frame.contact-anchor.contact)*t)
                }
                if let prior = next.last, timestamp - prior.time < 1.001/hz {
                    guard timestamp > prior.time, distance(frame.offset, prior.pose.offset) < 0.45,
                          joints.allSatisfy({ abs(dot(frame.rotations[$0].vector,
                                                    prior.pose.rotations[$0].vector)) > 0.5 }) else {
                        reject()
                        return false
                    }
                }
                next.append(Knot(time: timestamp, origin: origin, pose: frame))
            }
            let start = next.count - (frames.count - cut) + (anchor == nil ? 0 : 1)
            diagnostics.invalidKnots += Self.validateDirections(&next, from:start, joints:joints)
            pending = next
            diagnostics.generation &+= 1
            diagnostics.seamAngle = error
            diagnostics.seamDistance = distanceError
            return true
        }

        mutating func play(at time: Double, joints: [Int]) -> Frame? {
            while pending.count > 1, pending[1].time <= time { pending.removeFirst() }
            let pose = sample(at: time, joints: joints)
            if pose == nil, playing { diagnostics.underruns &+= 1 }
            playing = pose != nil
            if let end, time > end { pending.removeAll(keepingCapacity: true) }
            diagnostics.queued = pending.count
            diagnostics.ageMS = playing ? (time - (pending.first?.origin ?? time)) * 1000 : 0
            diagnostics.leadMS = max(0, (end ?? time) - time) * 1000
            return pose
        }
    }
}
