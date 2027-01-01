// Swift adaptation of OpenANI-1 openani/features.py and openani/live.py,
// revision ebaf1e3a3b4b00e7f8663549106d9bb928a11d88.
// Copyright (c) 2026 OpenANImates contributors. Apache-2.0. See OpenANI-1 NOTICE.
import Foundation
import simd

/// One 30 Hz OpenANI frame or an interpolated sample in the generator's
/// +X left, +Y up, +Z forward basis. Never hand a normalized tensor to FK.
struct OpenANIPose {
    let stream: UInt64
    let local: [simd_quatf]
    let displacement: SIMD3<Float>
    let face: [Float] // in OpenANIFace.channels order
}

/// The model predicts a future window. The listener sees the pose at the
/// audible sample, regardless of when the inference completed.
@MainActor final class OpenANIPoseBuffer {
    private typealias V = SIMD3<Float>
    private typealias Q = simd_quatf
    private struct Key {
        var frame: Int
        var pose: OpenANIPose
        var aligned: OpenANIPose?
        var displayed: OpenANIPose { aligned ?? pose }
        var root: V
    }
    private var keys: [Key] = []
    private var stream: UInt64 = 0
    private var channels: [Int] = []
    private var hipHeight: Float = 0
    private var lastRequested: Double = -.infinity
    private(set) var root = SIMD3<Float>.zero // X, Z, heading
    var lastFrame: Int? { keys.last?.frame }

    /// Interruptions can leave only one or two decoded frames. Pad from
    /// the oldest retained frame instead of falling back to the bind pose.
    private var tail: [Key] {
        guard let last = keys.last else { return [] }
        var start = keys.count - 1
        while start > 0, keys.count - start < 4, keys[start-1].pose.stream == last.pose.stream,
              keys[start-1].frame + 1 == keys[start].frame { start -= 1 }
        return (0..<4).map { keys[max(start, keys.count - 4 + $0)] }
    }

    /// Restore the original model order after discarding a speculative tail.
    var faceHistory: [Float]? {
        let frames = tail
        guard !frames.isEmpty, channels.count == 52 else { return nil }
        var values = [Float](repeating: 0, count: 208)
        for t in 0..<4 {
            let sample = frames[t]
            for (i,j) in channels.enumerated() { values[t*52+j] = sample.pose.face[i] }
        }
        return values.contains(where: { $0 > 0 }) ? values : nil
    }

    /// Match features.encode(shown[-4:]); row zero reuses the velocity
    /// of row one. Re-encoding the corrected pelvis prevents cumulative drift.
    var bodyHistory: [Float]? {
        let frames = tail
        guard !frames.isEmpty else { return nil }
        var result = [Float](repeating: 0, count: 1480)
        for t in 0..<4 {
            let k = frames[t]
            let i = 370 * t
            if t > 0 {
                let prev = frames[t-1].root
                let d = (k.root - prev) * 30
                let c = cos(prev.z), s = sin(prev.z)
                result[i] = c * d.x - s * d.y
                result[i+1] = s * d.x + c * d.y
                let delta = k.root.z - prev.z
                result[i+2] = 30 * atan2(sin(delta), cos(delta))
            }
            result[i+3] = hipHeight + k.pose.displacement.y
            for (bone, local) in k.pose.local.enumerated() {
                let q = bone == 0 ? Q(angle: -k.root.z, axis: [0,1,0]) * local : local
                let matrix = simd_float3x3(q)
                let j = i + 4 + 6 * bone
                for n in 0..<3 {
                    result[j+n] = matrix.columns.0[n]
                    result[j+3+n] = matrix.columns.1[n]
                }
            }
        }
        for n in 0..<3 { result[n] = result[370+n] }
        return result
    }

    func rewind(afterFrame: Int) {
        keys.removeAll { $0.frame > afterFrame }
        guard let kept = keys.last else { reset(); return }
        root = kept.root
        lastRequested = min(lastRequested, Double(kept.frame))
    }

    func reset() {
        stream &+= 1
        keys.removeAll(keepingCapacity: true)
        root = .zero
        lastRequested = -.infinity
    }

    @discardableResult
    func configure(offsets: [Float], faceChannels: [String], rest: [Float]) -> Bool {
        reset()
        channels.removeAll()
        guard offsets.count == 183, offsets.allSatisfy(\.isFinite),
              rest.count == 1480, rest.allSatisfy(\.isFinite),
              faceChannels.count == 52, Set(faceChannels) == Set(OpenANIFace.channels) else { return false }
        hipHeight = rest[3 * 370 + 3]
        guard (0.1...3).contains(hipHeight) else { return false }
        channels = OpenANIFace.channels.compactMap { faceChannels.firstIndex(of: $0) }
        keys.reserveCapacity(84)
        return channels.count == 52
    }

    // openani/features.py packs two *columns*, with no quaternion component
    // or row transposition. Reject a corrupt window atomically, including its
    // root integrator, before it contaminates the next command.
    private static func rotation(_ body: [Float], _ i: Int) -> Q? {
        let a = V(body[i], body[i+1], body[i+2])
        let b = V(body[i+3], body[i+4], body[i+5])
        let aa = length_squared(a)
        guard aa.isFinite, aa > 1e-10 else { return nil }
        let x = a / sqrt(aa)
        let c = b - dot(b, x) * x
        let cc = length_squared(c)
        guard cc.isFinite, cc > 1e-10 else { return nil }
        let y = c / sqrt(cc)
        return simd_normalize(Q(simd_float3x3(columns: (x, y, cross(x, y)))))
    }

    @discardableResult
    func append(startFrame: Int, body: [Float], face: [Float], conditionedHistory: [Float]? = nil) -> Bool {
        guard channels.count == 52, (0...(Int.max - 12)).contains(startFrame),
              body.count == 12 * 370, face.count == 12 * 52,
              body.allSatisfy(\.isFinite), face.allSatisfy(\.isFinite),
              startFrame > (lastFrame ?? -1), Double(startFrame + 12) > lastRequested else { return false }

        // The Python producer prepends the last history frame to decode().
        // Consequently the *first* prediction also advances 1/30 second.
        var next = root
        var incoming: [Key] = []
        incoming.reserveCapacity(12)
        let gap = lastFrame.map { $0 + 1 != startFrame } ?? false
        let revision = gap ? stream &+ 1 : stream
        for t in 0..<12 {
            let i = t * 370
            let speed = V(body[i], body[i+1], body[i+2])
            guard abs(speed).max() <= 12, abs(body[i+3] - hipHeight) < 0.65 else { return false }
            let c = cos(next.z), s = sin(next.z)
            next.x += (c * speed.x + s * speed.y) / 30
            next.y += (c * speed.y - s * speed.x) / 30
            next.z += speed.z / 30

            // live.tether() applied about the portrait stage origin.
            let distance = sqrt(next.x * next.x + next.y * next.y)
            if distance > 0.35 {
                let scale = 1 - 0.03 * (distance - 0.35) / distance
                next.x *= scale
                next.y *= scale
            }
            var rotations: [Q] = []
            rotations.reserveCapacity(61)
            for j in 0..<61 {
                guard let q = Self.rotation(body, i + 4 + j * 6) else { return false }
                let prior = incoming.last?.pose.local[j] ?? keys.last?.pose.local[j]
                rotations.append(j > 0 && prior.map { dot(q.vector, $0.vector) < 0 } == true
                                 ? Q(vector: -q.vector) : q)
            }
            // A decoded 6D pelvis can retain some yaw. Tether the actual
            // direction, but do not integrate this residual as a yaw rate.
            let pelvis = rotations[0].act([0, 0, 1])
            let heading = next.z + atan2(pelvis.x, pelvis.z)
            let off = atan2(sin(heading), cos(heading))
            let limit = 20 * Float.pi / 180
            if abs(off) > limit { next.z -= 0.04 * (off - copysign(limit, off)) }
            rotations[0] = simd_normalize(Q(angle: next.z, axis: [0, 1, 0]) * rotations[0])
            if let prior = incoming.last?.pose.local[0] ?? keys.last?.pose.local[0],
               dot(prior.vector, rotations[0].vector) < 0 { rotations[0] = Q(vector: -rotations[0].vector) }
            let values = channels.map { max(0, min(1, face[t * 52 + $0])) }
            let move = V(next.x, body[i+3] - hipHeight, next.y)
            let pose = OpenANIPose(stream: revision, local: rotations, displacement: move, face: values)
            let forward = rotations[0].act([0, 0, 1])
            let actual = V(next.x, next.y, atan2(forward.x, forward.z))
            incoming.append(Key(frame: startFrame + t, pose: pose, root: actual))
        }
        if let history = conditionedHistory, !gap, let last = keys.last {
            guard history.count == 1480, history.allSatisfy(\.isFinite) else { return false }
            join(&incoming, history: history, last: last)
        }
        root = incoming[11].root
        stream = revision
        keys.append(contentsOf: incoming)
        if keys.count > 72 { keys.removeFirst(keys.count - 72) }
        return true
    }

    /// Keep raw keys for features.encode. Smoothly fade any seam discrepancy
    /// between the outgoing displayed pose and the incoming conditioned window
    /// over 8 frames using C1 smoothstep decay (matching openani_producer.py),
    /// without overshoot-prone tangent extrapolation.
    private func join(_ window: inout [Key], history: [Float], last: Key) {
        let end = last.displayed
        func log(_ q: Q) -> V {
            let v = q.real < 0 ? -q.imag : q.imag
            let n = length(v)
            return n < 1e-7 ? v * 2 : v * (2 * atan2(n, abs(q.real)) / n)
        }
        var position = [V]()
        position.reserveCapacity(61)
        let first = window[0].pose
        for j in 0..<61 {
            let error = simd_normalize(end.local[j] * first.local[j].inverse)
            position.append(log(error))
        }
        let dp = V(0, end.displacement.y - first.displacement.y, 0)
        for i in 0..<8 {
            let frame = window[i].pose
            let u = 1 - Float(i) / 8
            let weight = u * u * (3 - 2 * u)
            var local = frame.local
            let prev = i == 0 ? end.local : window[i - 1].displayed.local
            for j in local.indices {
                let v = position[j] * weight
                let size = length(v)
                if size > 1e-7 { local[j] = simd_normalize(Q(angle: size, axis: v / size) * local[j]) }
                if dot(local[j].vector, prev[j].vector) < 0 { local[j] = Q(vector: -local[j].vector) }
            }
            window[i].aligned = OpenANIPose(stream: frame.stream, local: local,
                displacement: frame.displacement + dp * weight, face: frame.face)
        }
    }

    func sample(time: Double) -> OpenANIPose? {
        guard time.isFinite, time >= 0 else { return nil }
        let cursor = time * 30
        guard cursor.isFinite, cursor + 1e-6 >= lastRequested else { return nil }
        lastRequested = cursor
        guard let i = keys.lastIndex(where: { Double($0.frame) <= cursor + 1e-6 }) else { return nil }
        let a = keys[i]
        let span = cursor - Double(a.frame)
        guard span < 2 else { return nil } // at most one absent frame; rig takes over smoothly
        guard span > 1e-6, i + 1 < keys.count, keys[i+1].frame == a.frame + 1 else { return a.displayed }
        let b = keys[i+1].displayed
        let t = Float(min(1, span))
        let q: [Q]
        var position = a.displayed.displacement + (b.displacement - a.displayed.displacement) * t
        if i > 0, i + 2 < keys.count, keys[i-1].frame == a.frame - 1, keys[i+2].frame == a.frame + 2,
           keys[i-1].displayed.stream == a.displayed.stream, b.stream == a.displayed.stream, keys[i+2].displayed.stream == b.stream {
            let prev = keys[i-1].displayed, next = keys[i+2].displayed
            // Spherical cubic interpolation requires four consistent quaternion signs.
            func align(_ v: Q, _ ref: Q) -> Q { dot(v.vector, ref.vector) < 0 ? Q(vector: -v.vector) : v }
            q = a.displayed.local.indices.map { j in
                let x = a.displayed.local[j], y = align(b.local[j], x)
                return simd_spline(align(prev.local[j], x), x, y, align(next.local[j], y), t)
            }
            // Monotone cubic Hermite slopes stop the pelvis overshooting at a planted foot.
            func slope(_ x: Float, _ y: Float) -> Float { x * y > 0 ? 2 * x * y / (x + y) : 0 }
            for axis in 0..<3 {
                let x = a.displayed.displacement[axis], y = b.displacement[axis]
                let u = slope(x - prev.displacement[axis], y - x)
                let v = slope(y - x, next.displacement[axis] - y)
                position[axis] = x + (y - x) * t*t*(3 - 2*t) + t*(1 - t)*((1 - t)*u - t*v)
            }
        } else {
            q = zip(a.displayed.local, b.local).map { simd_slerp($0, $1, t) }
        }
        let v = zip(a.displayed.face, b.face).map { $0 + ($1 - $0) * t }
        return OpenANIPose(stream: a.displayed.stream, local: q,
                           displacement: position,
                           face: v)
    }
}
