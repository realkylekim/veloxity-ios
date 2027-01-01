// Swift adaptation of OpenANI-1 rig.py,
// revision ebaf1e3a3b4b00e7f8663549106d9bb928a11d88.
// Copyright (c) 2026 OpenANImates contributors. Apache-2.0. See OpenANI-1 NOTICE.
import simd
import Foundation

/// Converts the 61-joint model's anatomical T-pose to bind-pivot deltas.
/// The mirror and the 180° X basis change from OpenANI rig.py cancel for
/// these +X-left, +Y-up, +Z-front assets. Preserve the hips instead of
/// discarding their heading as the upper-body-only desktop client does.
struct OpenANIRetarget {
    private typealias Q = simd_quatf
    private typealias V = SIMD3<Float>
    private static let identity = Q(real: 1, imag: .zero)
    private static let parents = [
        -1,0,1,2,3,4,5,6,7, 5,9,10,11,12,13,14,12,16,17,12,19,20,21,12,23,24,25,12,27,28,29,
        5,31,32,33,34,35,36,34,38,39,34,41,42,43,34,45,46,47,34,49,50,51, 0,53,54,55,0,57,58,59
    ]
    private struct Binding {
        var target: Int
        var source: Int
        var ancestor: Int?
        var neutral: Q
        var pivot: V
        var shoulder: SIMD2<Float>? // clavicle length and elevation
        var abduction: Float
    }
    private var bindings: [Binding] = []
    private var sourceFrames = [Q](repeating: identity, count: 61)
    private var rigFrames: [Q]
    // One relaxed local offset per joint, independent of window cadence.
    // Capture on acquisition or during full expression, when the rest target
    // is invisible. Recovery therefore never tracks a moving rest pose.
    private var settled = [Q](repeating: identity, count: 61)
    private var scale: Float
    private var last: OpenANIPose?
    private var lastFace: [Float]?
    private var body: Float = 0
    private var legs: Float = 0
    private var face: Float = 0
    private var root = V.zero
    private var velocity = V.zero
    private var switching = false
    private var missing: Float = 0
    private var acquiring = false
    private var entryTime: Float?
    private var durations = [Float](repeating: 0, count: 61)
    private var facial: OpenANIFace

    // The integrated stage origin remains intact for steering and history.
    // Only the support solver can move an anchored pelvis in world space.
    var stanceProposal: SIMD3<Float> { root * legs }
    var ownsBody: Bool { last != nil && body > 0 }
    var ownsLegs: Bool { ownsBody && legs > 0 }
    var ownsFace: Bool { lastFace != nil && face > 0 }

    init(index: [String: Int], parents: [Int], rest: [SIMD3<Float>], morphs: [String]) {
        func point(_ name: String) -> V? { index[name].map { rest[$0] } }
        let head = point("NeckTwist01") ?? point("Head") ?? [0,1.35,0]
        let feet = min(point("L_Foot")?.y ?? 0, point("R_Foot")?.y ?? 0)
        let span = max(0.8, head.y - feet)
        scale = span / 1.35
        rigFrames = Array(repeating: Self.identity, count: rest.count)
        facial = OpenANIFace(morphs: morphs, eyeSpan: abs((point("L_Eye")?.x ?? 0.03) - (point("R_Eye")?.x ?? -0.03)))
        var targets: [String: Int] = [
            "Hip": 0, "Waist": 1, "Spine01": 3, "Spine02": 5, "NeckTwist01": 6, "NeckTwist02": 7, "Head": 8
        ]
        var neutral: [String: Q] = [:]
        var shoulder: [String: SIMD2<Float>] = [:]
        var abduction: [String: Float] = [:]
        let rad = Float.pi / 180
        func align(_ a: V, _ b: V, above minimum: Float, below maximum: Float = 180) -> Q {
            guard length_squared(a) > 1e-9 else { return Self.identity }
            let q = Q(from: normalize(a), to: b)
            return q.angle >= minimum * rad && q.angle <= maximum * rad ? q : Self.identity
        }
        for side in 0...1 {
            let prefix = side == 0 ? "L_" : "R_"
            let sign: Float = side == 0 ? 1 : -1
            let axis = V(sign,0,0)
            let arm = 9 + side * 22
            for (i, name) in ["Thigh","Calf","Foot","ToeBase"].enumerated() {
                targets[prefix + name] = 53 + 4 * side + i
            }
            for (i, name) in ["Clavicle","Upperarm","Forearm","Hand"].enumerated() {
                targets[prefix + name] = arm + i
            }
            guard let upper = point(prefix+"Upperarm"), let elbow = point(prefix+"Forearm"),
                  let wrist = point(prefix+"Hand") else { continue }
            if let clavicle = point(prefix+"Clavicle") {
                let a = upper - clavicle
                if length(a) > 1e-4 { shoulder[prefix+"Clavicle"] = [length(a), asin(normalize(a).y)] }
            }
            let ratio = abs(upper.x - (point("Hip")?.x ?? 0)) / span
            abduction[prefix+"Upperarm"] = sign * min(8.5 * rad, max(2 * rad, (0.118 - ratio) * 3.8))
            let humerus = align(elbow - upper, axis, above: 4)
            var forearm = align(humerus.act(wrist - elbow), axis, above: 4) * humerus
            if let first = point(prefix+"Index1"), let fifth = point(prefix+"Pinky1") {
                var plane = forearm.act(first - fifth)
                plane.x = 0
                forearm = align(plane, [0,0,1], above: 1.5, below: 30) * forearm
            }
            neutral[prefix+"Upperarm"] = humerus
            neutral[prefix+"Forearm"] = forearm
            neutral[prefix+"Hand"] = forearm
            var thumb = forearm
            if let a = point(prefix+"Thumb1"), let b = point(prefix+"Thumb2") {
                thumb = align(forearm.act(b - a), axis, above: 8) * forearm
            }
            for (name, base) in [("Thumb",4),("Index",7),("Mid",11),("Ring",15),("Pinky",19)] {
                for i in 0..<3 {
                    let nameWithIndex = prefix + name + String(i + 1)
                    targets[nameWithIndex] = arm + base + i
                    neutral[nameWithIndex] = name == "Thumb" ? thumb : forearm
                }
            }
        }
        // Fold missing joints into their next driven descendant, including
        // the three metacarpals per hand absent on the PMX-derived rigs.
        var mapped = Set<Int>()
        for (name, i) in index.sorted(by: { $0.value < $1.value }) {
            guard let source = targets[name] else { continue }
            var p = parents[i]
            while p >= 0 && !mapped.contains(p) { p = parents[p] }
            bindings.append(Binding(target: i, source: source, ancestor: p >= 0 ? p : nil,
                                    neutral: neutral[name] ?? Self.identity, pivot: rest[i],
                                    shoulder: shoulder[name], abduction: abduction[name] ?? 0))
            mapped.insert(i)
        }
    }

    /// Invert the rest alignment on the rendered arm chain. Record only
    /// contiguous arm links. Missing fingers and twist helpers keep the
    /// trained priors, as do lower-body contacts owned by the foot solver.
    func armHistory(_ world: [simd_float4x4]) -> [Int: simd_quatf] {
        var result: [Int: Q] = [:]
        var frames: [Int: Q] = [:]
        for joint in bindings {
            let j = joint.source
            guard j == 5 || (9...12).contains(j) || (31...34).contains(j) else { continue }
            let q = simd_normalize(Q(world[joint.target]) * joint.neutral.inverse)
            frames[j] = q
            if let parent = frames[Self.parents[j]] {
                result[j] = simd_normalize(parent.inverse * q)
            }
        }
        return result
    }

    /// Retain the outgoing pose while the procedural fallback takes over.
    /// The pre-IK stability pass carries angular velocity between sources.
    mutating func advance(_ pose: OpenANIPose?, dt: Float, driveBody: Bool, driveFace: Bool) {
        let hasSample = pose != nil
        if let pose {
            if pose.stream != last?.stream || body == 0 { switching = true }
            if last == nil { acquiring = true }
            last = pose
            if driveFace { lastFace = pose.face }
        }
        // Late single ticks should not make the fallback fight the accepted
        // pose. Retain ownership over a four-frame history, then release it.
        missing = hasSample ? 0 : missing + dt
        let liveBody = hasSample && driveBody
        let liveFace = hasSample && driveFace
        if liveBody || !driveBody || missing > 4.0 / 30 {
            body = max(0, min(1, body + dt * (liveBody ? 6 : -4.5)))
        }
        face = max(0, min(1, face + dt * (liveFace ? 24 : -14)))
        if body == 0 { last = nil }
        if face == 0 {
            lastFace = nil
            facial.reset()
        }
        guard let target = last?.displacement else { return }
        // A barge-in can replace a prefetched trajectory at a different
        // absolute root. Carry its current velocity through the transition.
        let error = root - target * scale
        let rate: Float = switching ? 20 : 72
        let h = (velocity + error * rate) * dt
        let decay = exp(-rate * dt)
        root = target * scale + (error + h) * decay
        velocity = (velocity - rate * h) * decay
        if length(error) < 0.012 { switching = false }
    }

    mutating func applyFace(dt: Float, morphs: inout [String: Float], eyes: SIMD3<Float>,
                            gazeLocked: Bool, locals: inout [simd_float4x4],
                            index: [String: Int], rest: [SIMD3<Float>]) {
        guard let lastFace, face > 0 else { return }
        facial.apply(lastFace, dt: dt, weight: face, eyes: eyes, gazeLocked: gazeLocked,
                     morphs: &morphs, locals: &locals, index: index, rest: rest)
    }

    // Like the producer's rig_rotations, keep the decoder and its history
    // in model space. Only the displayed pose is relative to relaxed stance.
    // Within the quiet range, retain the entire excursion. Map exaggerated
    // free-running samples to the edge of each anatomical cone, continuously
    // across the quaternion sign cut. No filtering on the active path.
    private static func resting(_ q: Q, relativeTo base: Q, joint j: Int, hipRange: Float = 5) -> Q {
        let segment = (9...52).contains(j) ? (j - 9) % 22 : -1
        let degrees: Float
        switch segment {
        case 0: degrees = 2.2
        case 1: degrees = 5
        case 2: degrees = 7
        case 3...: degrees = 4
        default:
            switch j {
            case 0: degrees = hipRange
            case 1...5: degrees = 2.5
            case 6...8: degrees = 3.5
            default: degrees = 5
            }
        }
        let limit = degrees * Float.pi / 180
        let delta = simd_normalize(q * base.inverse)
        let axis = delta.imag * (2 * delta.real)
        let magnitude = length(axis)
        if magnitude < 1e-7 { return base }
        let angle = asin(min(1, magnitude))
        let knee = 0.45 * limit
        let room = limit - knee
        let excursion = angle <= knee ? angle : knee + room * tanh((angle - knee) / room)
        return Q(angle: excursion, axis: axis / magnitude) * base
    }

    /// Softly bound a local joint rotation into its anatomical cone using a
    /// C1 tanh knee so normal conversational motion passes through untouched
    /// while out-of-distribution spikes (90° spine bends, twisted wrists,
    /// hyper-rotated pelvis) can never reach the rig.
    private static func anatomical(_ q: Q, joint j: Int, planted: Bool) -> Q {
        let short = q.real < 0 ? Q(vector: -q.vector) : q
        let s = length(short.imag)
        guard s > 1e-7 else { return Self.identity }
        let angle = 2 * atan2(s, short.real)
        let axis = short.imag / s
        let v = axis * angle
        let rad = Float.pi / 180
        func soft(_ x: Float, _ limitDeg: Float) -> Float {
            let lim = limitDeg * rad
            let knee = 0.65 * lim
            let room = lim - knee
            let a = abs(x)
            guard a > knee else { return x }
            return copysign(knee + room * tanh((a - knee) / max(room, 1e-5)), x)
        }
        let clamped: V
        switch j {
        case 0: // Hip / Pelvis
            clamped = planted
                ? V(soft(v.x, 4.5), soft(v.y, 8), soft(v.z, 4))
                : V(soft(v.x, 14), soft(v.y, 65), soft(v.z, 12))
        case 1: // Waist
            clamped = planted
                ? V(soft(v.x, 6), soft(v.y, 7), soft(v.z, 4.5))
                : V(soft(v.x, 10), soft(v.y, 12), soft(v.z, 8))
        case 3, 5: // Spine01, Spine02
            clamped = planted
                ? V(soft(v.x, 5.5), soft(v.y, 6.5), soft(v.z, 4))
                : V(soft(v.x, 9), soft(v.y, 11), soft(v.z, 8))
        case 6, 7: // NeckTwist01, NeckTwist02
            clamped = V(soft(v.x, 14), soft(v.y, 18), soft(v.z, 12))
        case 8: // Head
            clamped = V(soft(v.x, 22), soft(v.y, 30), soft(v.z, 18))
        case 9, 31: // Clavicles
            clamped = V(soft(v.x, 10), soft(v.y, 14), soft(v.z, 14))
        case 12, 34: // Wrists / Hands (prevent 120°+ wrist twists)
            clamped = V(soft(v.x, 45), soft(v.y, 38), soft(v.z, 45))
        default:
            if (13...30).contains(j) || (35...52).contains(j) {
                clamped = V(soft(v.x, 75), soft(v.y, 45), soft(v.z, 75))
            } else {
                return short
            }
        }
        let mag = length(clamped)
        return mag > 1e-7 ? simd_normalize(Q(angle: mag, axis: clamped / mag)) : Self.identity
    }

    mutating func compose(dt: Float, authoredStride: Bool, matchingEntry: Bool = false,
                          performance: Float = 1, planted: Bool = false, locals: inout [simd_float4x4]) {
        guard let sample = last, body > 0 else { legs = 0; return }
        // Only match the first live sample. Window boundaries and a change of
        // conversation phase must not restart the acquisition envelope.
        let acquiringPose = acquiring
        if acquiring {
            entryTime = matchingEntry ? 0 : nil
            acquiring = false
        }
        let age = entryTime
        if let age { entryTime = age > 0.94 ? nil : age + dt }
        // Transfer the residual relative to the authored trajectory, never
        // snap a rotated pelvis to identity on the first frame of a step.
        let release = authoredStride && planted ? max(0, legs - dt * 5) : 0
        legs = min(body, authoredStride ? release : legs + dt * 5)
        for (i, parent) in Self.parents.enumerated() {
            sourceFrames[i] = parent < 0 ? sample.local[i] : simd_normalize(sourceFrames[parent] * sample.local[i])
        }
        // Calibrate arm clearance in the sagittal frame; yawing the pelvis
        // must not move the model's arm-abduction axis into camera space.
        let forward = sourceFrames[0].act([0,0,1])
        let rootYaw = atan2(forward.x, forward.z)
        let heading = Q(angle: rootYaw, axis: [0,1,0])
        // When standing planted in conversation, strip excess root heading drift
        // (matching rig.py's yaw_inv) so the torso stays oriented toward the viewer
        // instead of twisting against pinned feet.
        let stripYaw = planted ? Q(angle: -rootYaw * 0.90, axis: [0, 1, 0]) : Self.identity
        var clearance = (Self.identity, Self.identity)
        for joint in bindings {
            let j = joint.source, slot = joint.target
            let parent = joint.ancestor.map { rigFrames[$0] } ?? Self.identity
            var world = stripYaw * sourceFrames[j]
            let sign: Float = j < 31 ? 1 : -1
            if let clavicle = joint.shoulder {
                let q = parent.inverse * world
                let angle = q.angle > .pi ? q.angle - 2 * Float.pi : q.angle
                var v = abs(angle) > 1e-6 ? q.axis * angle : .zero
                let factor = min(1, 0.085 / max(0.04, clavicle.x))
                let elevation = sign * v.z
                let sloped = clavicle.y <= Float.pi / 180
                let lower = sloped ? -Float.pi / 120 : -min(clavicle.y * 0.65, Float.pi / 18)
                v.z = sign * max(lower, elevation * (sloped && elevation < 0 ? 0.15 : factor))
                v.x *= 0.35 * factor
                v.y *= factor
                world = length(v) > 1e-6 ? parent * Q(angle: length(v), axis: normalize(v)) : parent
            } else if (10...30).contains(j) || (32...52).contains(j) {
                if joint.abduction != 0 {
                    let direction = (stripYaw * heading).inverse.act(world.act([sign, 0, 0]))
                    let down = max(0, min(1, (-direction.y - 0.76) * 5))
                    let outer = max(0, min(1, (sign * direction.x + 0.05) * 5))
                    let t = down * outer
                    let q = Q(angle: joint.abduction * t * t * (3 - 2 * t), axis: (stripYaw * heading).act([0,0,1]))
                    if sign > 0 { clearance.0 = q } else { clearance.1 = q }
                }
                world = (sign > 0 ? clearance.0 : clearance.1) * world
            }
            let corrected = simd_normalize(world * joint.neutral)
            let rawLocal = simd_normalize(parent.inverse * corrected)
            let full = Self.anatomical(rawLocal, joint: j, planted: planted)
            // Propagate the anatomically bounded world orientation to descendants
            // so clamping a parent spine or shoulder never introduces a twist error
            // in the child joint.
            rigFrames[slot] = simd_normalize(parent * full)
            // With a grounded shoe the toe shares the solver's sole frame.
            // A free toe delta here would flex through the planted surface.
            if planted && (j == 56 || j == 60) { continue }
            var amount = j == 0 || j >= 53 ? legs : body
            let pivot = joint.pivot
            let original = locals[slot]
            let from = Q(original)
            let to: Q
            if planted {
                let core = j == 0 || j == 1 || j == 3 || j == 5
                let live = core ? Self.resting(full, relativeTo: from, joint: j, hipRange: 6) : full
                if acquiringPose || performance >= 1 {
                    // The feet and torso share the directed stance. Retain
                    // learned arm carriage relative to the current base.
                    settled[j] = (9...52).contains(j)
                        ? simd_normalize(Self.resting(full, relativeTo: from, joint: j) * from.inverse)
                        : Self.identity
                }
                to = simd_slerp(settled[j] * from, live, performance)
            } else if performance < 1 {
                let quiet = Self.resting(full, relativeTo: from, joint: j)
                to = simd_slerp(quiet, full, performance)
            } else { to = full }
            if let age {
                if age == 0 {
                    let distance = 2 * acos(min(1, abs(simd_dot(from.vector, to.vector))))
                    durations[j] = min(0.72, 0.30 + distance * 0.28)
                }
                let segment = (9...52).contains(j) ? (j - 9) % 22 : -1
                let lag = segment < 0 ? 0 : 0.045 + 0.033 * Float(min(segment, 4))
                let t = max(0, min(1, (age - lag) / durations[j]))
                amount = min(amount, t * t * t * (10 + t * (6 * t - 15)))
            }
            guard amount > 0 else { continue }
            let q = simd_slerp(from, to, amount)
            let point = original * SIMD4(pivot,1)
            let offset = V(point.x, point.y, point.z) - pivot
            var move = offset
            if j == 0 && !planted {
                // A stationary support foot cannot follow an arbitrary walk
                // sampled by the silent flow. Preserve weight shifts in metres.
                let r = root - offset
                let bound = V(0.026,0.013,0.019)
                let quiet = V(tanh(r.x / bound.x), tanh(r.y / bound.y), tanh(r.z / bound.z)) * bound
                move += (quiet + (r - quiet) * performance) * amount
            }
            locals[slot] = simd_float4x4(q)
            locals[slot].columns.3 = SIMD4(pivot - q.act(pivot) + move,1)
        }
    }
}
