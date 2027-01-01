import Foundation
import simd

/// Additive face, gaze and neck tracks. All inputs are local transforms around
/// bind-space pivots. Re-evaluate fixation from the posed hierarchy each frame
/// so stepping, leaning and the learned residual do not displace a held look.
@MainActor final class CompanionExpression {
    private typealias V = SIMD3<Float>
    private typealias Q = simd_quatf
    private static let degree = Float.pi / 180
    private let rest: [V]
    private let parents: [Int]
    private let cervical: [(index: Int, share: Float)]
    private let head: Int?
    private let eyes: [(index: Int, suffix: String)]
    private let jaw: Int?
    private var tilt = Damper()
    private var fixation = Damper()
    private var started = false
    private var viewer = Damper()
    private var expression = Features()
    private var articulation: Float = 1

    init(index: [String: Int], rest: [SIMD3<Float>], parents: [Int]) {
        self.rest = rest
        self.parents = parents
        head = index["Head"]
        jaw = index["JawRoot"]
        let segments = [("NeckTwist01", Float(0.28)), ("NeckTwist02", 0.29), ("Head", 0.43)]
        let available = segments.compactMap { name, share in index[name].map { ($0, share) } }
        let sum = available.reduce(Float.zero) { $0 + $1.1 }
        cervical = available.map { ($0.0, $0.1 / sum) }
        eyes = ["L", "R"].compactMap { side in
            index[side + "_Eye"].map { ($0, side) }
        }
    }

    func apply(_ strokes: [MotionStroke], dt: Float, gaze: SIMD2<Float>?, speaking: Bool,
               deferFixation: Bool = false, arrival: CompanionArrival.Sample? = nil, locals: inout [simd_float4x4], morphs: inout [String: Float]) {
        let step = dt.isFinite ? min(0.1, max(0, dt)) : 0
        // The lens reports nil as it passes a dead zone. Dampen its target
        // separately from intentional fast saccades, including on release.
        let directed = gaze.map { $0.x.isFinite && $0.y.isFinite } ?? false
        viewer.follow(directed ? Intent.viewer(gaze) : .zero, 21, step)
        var target = Intent()
        for stroke in strokes where stroke.progress.isFinite && stroke.weight > 0 && stroke.weight.isFinite {
            target.combine(stroke, viewer: viewer.value)
        }
        if let entry = arrival, !directed {
            target.follow += entry.eyes * max(0, 1 - target.follow.z - target.override.z)
            target.features.smile += SIMD2(entry.smile, 0.91 * entry.smile)
            target.features.lift += SIMD2(repeating: entry.smile * 0.42)
            target.features.outer += SIMD2(repeating: entry.smile * 0.31)
        }
        // A deliberate camera orbit attracts the gaze even between gestures.
        // Give explicit glances and head turns first claim on both channels.
        if viewer.value.z > 0.0001 {
            let spare = max(0, 1 - target.follow.z - target.override.z)
            let lock = viewer.value
            target.follow += lock * (0.56 * spare)
            target.rotation += V(lock.x, lock.y, 0) * (0.25 * spare)
        }
        // Eyes lead the cervical chain. An interrupted cue preserves both
        // rotational velocity and the fractional claim on the gaze track.
        tilt.follow(target.rotation, 18, step)
        if !started, arrival != nil { fixation.value = target.aim }
        started = true
        fixation.follow(target.aim, 58, step)
        expression.approach(target.features, step)
        articulation += ((speaking ? 0 : 1) - articulation) * (1 - exp(-18 * step))
        poseHead(&locals)
        blendFace(&morphs, &locals, speaking: speaking)
        if !deferFixation { finishGaze(locals: &locals, morphs: &morphs) }
    }

    private struct Damper {
        var value = V.zero
        private var velocity = V.zero
        mutating func follow(_ goal: V, _ rate: Float, _ dt: Float) {
            let d = value - goal
            let move = (velocity + rate * d) * dt
            let decay = exp(-rate * dt)
            value = goal + (d + move) * decay
            velocity = (velocity - rate * move) * decay
        }
    }

    /// Paired lanes are (character left, character right). Interpolate in
    /// muscle space so a shift between two expressions has no neutral frame.
    private struct Features {
        typealias Pair = SIMD2<Float>
        var smile = Pair.zero, down = Pair.zero, inner = Pair.zero, outer = Pair.zero
        var knit = Pair.zero, widen = Pair.zero, narrow = Pair.zero, lift = Pair.zero
        var wink = Pair.zero, blink = Pair.zero
        var lips = V.zero // open, cheek pressure, pucker

        mutating func approach(_ target: Self, _ dt: Float) {
            let face = 1 - exp(-18 * dt), brow = 1 - exp(-24 * dt), lid = 1 - exp(-60 * dt)
            smile += (target.smile - smile) * face
            down += (target.down - down) * face
            inner += (target.inner - inner) * brow
            outer += (target.outer - outer) * brow
            knit += (target.knit - knit) * brow
            widen += (target.widen - widen) * brow
            narrow += (target.narrow - narrow) * brow
            lift += (target.lift - lift) * face
            wink += (target.wink - wink) * lid
            blink += (target.blink - blink) * lid
            lips += (target.lips - lips) * face
        }
    }

    private struct Intent {
        var rotation = V.zero
        var features = Features()
        // Pitch, yaw and weight. Angles are premultiplied to avoid targeting
        // an arbitrary half-angle when the direction changes at low weight.
        var follow = V.zero
        var override = V.zero
        var aim: V {
            func normalized(_ value: V) -> V { value / max(1, value.z) }
            let direct = normalized(override)
            return direct + normalized(follow) * (1 - direct.z)
        }

        static func viewer(_ point: SIMD2<Float>?) -> V {
            guard let point, point.x.isFinite, point.y.isFinite else { return [0, 0, 1] }
            let p = simd_clamp(point, SIMD2(repeating: -1), SIMD2(repeating: 1))
            return V(-16 * p.y, 32 * p.x, 1)
        }

        mutating func combine(_ stroke: MotionStroke, viewer: V) {
            let contact = V(viewer.x, viewer.y, 1)
            let w = min(1, stroke.weight), t = min(1, max(0, stroke.progress))
            let side: Float = stroke.side < 0 ? -1 : 1
            let both = SIMD2<Float>(repeating: w)
            let lead = side > 0 ? SIMD2<Float>(w, 0) : SIMD2<Float>(0, w)
            let other = both - lead
            func ease(_ a: Float, _ b: Float) -> Float {
                let u = min(1, max(0, (t - a) / (b - a)))
                return u * u * (3 - 2 * u)
            }
            func accent(_ a: Float, _ b: Float, _ c: Float, _ d: Float) -> Float {
                ease(a, b) * (1 - ease(c, d))
            }
            switch stroke.action {
            case .nod:
                let down = accent(0.11, 0.41, 0.47, 0.83)
                let rebound = accent(0.67, 0.81, 0.83, 1)
                rotation += V(15 * down - 3 * rebound - 3 * (1 - ease(0.08, 0.21)), 0, side) * w
                follow += V(2 * down, 0, 1) * w
            case .shake:
                let yaw = 16 - 30 * ease(0.16, 0.41) + 23 * ease(0.43, 0.68) - 11 * ease(0.70, 0.91)
                rotation += V(2, yaw * side, -0.13 * yaw * side) * w
                follow += V(0, 0, w)
            case .tilt:
                rotation += V(1, -3 * side, 13 * side) * w
                follow += V(0, 0, w)
            case .lookDown:
                rotation += V(18, 3 * side, 0) * w
                follow += V(27, 5 * side, 1) * w
            case .lookUp:
                rotation += V(-16, side, -2 * side) * w
                follow += V(-23, 3 * side, 1) * w
            case .turnHead, .lookBack:
                let back = stroke.action == .lookBack
                rotation += V(back ? -2 : 1, side * (back ? 54 : 27), side * (back ? -4 : 2)) * w
                follow += V(-2, side * (back ? 81 : 38), 1) * w
            case .peek:
                rotation += V(5, side * 9, -side * 15) * w
                follow += V(1, side * 3, 1) * w
                features.outer += lead * 0.43
            case .cockHead:
                rotation += V(-5, side * 8, side * 17) * w
                follow += V(-1, 0, 1) * w
            case .survey:
                let yaw = 28 - 49 * ease(0.27, 0.53) + 14 * ease(0.71, 0.91)
                rotation += V(-3 + 7 * ease(0.36, 0.65), side * yaw, -side * 2) * w
                let leadYaw = 37 - 66 * ease(0.23, 0.31) + 29 * ease(0.75, 0.83)
                follow += V(-6 + 12 * ease(0.23, 0.34), side * leadYaw, 1) * w
            case .eyeContact:
                override += contact * min(1, w * 1.6)
                rotation += V(contact.x, contact.y, 0) * (0.46 * w)
            case .glance, .saccade:
                let fast = stroke.action == .saccade
                let hold = fast ? accent(0, 0.18, 0.46, 0.68) : accent(0, 0.14, 0.50, 0.72)
                override += V(fast ? -3 : 2, side * (fast ? 11 : 19), 1) * (min(1, w * 1.6) * hold)
            case .track:
                let scan = SIMD2<Float>(side * (0.68 - 1.04 * ease(0.19, 0.73)), 0.18)
                let aim = viewer + Self.viewer(scan) * (1 - viewer.z)
                override += aim * min(1, w * 1.6)
                rotation += V(aim.x, aim.y, 0) * (0.47 * w)
            case .avert:
                override += V(14, side * 23, 1) * w
                rotation += V(6, side * 8, side * 3) * w
            case .thinkUp:
                override += V(-16, side * 14, 1) * w
                rotation += V(-5, side * 3, -side * 5) * w
            case .curiousLook:
                override += V(-4 + 9 * ease(0.37, 0.48), side * (6 - 11 * ease(0.30, 0.43)), 1) * w
                rotation += V(2, side * 2, -side * 8) * w
                features.outer += lead * 0.48
            case .blink:
                features.blink += both * (2.0 * accent(0, 0.31, 0.41, 0.94))
            case .smile:
                features.smile += both * 0.69 + lead * 0.13
                features.lift += both * 0.32
            case .laugh, .giggle:
                let laugh = stroke.action == .laugh
                let first = accent(0.04, 0.23, 0.27, 0.46)
                let second = accent(0.35, 0.52, 0.55, 0.80)
                let exhale = first + second * 0.64
                features.lips.x += w * (laugh ? 0.21 + 0.52 * exhale : 0.065 + 0.18 * exhale)
                features.smile += both * (laugh ? 0.79 : 0.60)
                features.narrow += both * (laugh ? 0.56 : 0.24)
                features.lift += both * 0.62
                rotation += V((laugh ? -7 : 4) * exhale, 0, side * 3) * w
            case .squint:
                features.narrow += both * 0.85
                features.lift += both * 0.48
            case .frown:
                features.knit += both * 0.89
                features.down += both * 0.66
            case .raiseBrow:
                features.inner += lead * 0.54
                features.outer += lead * 0.90
                features.knit += other * 0.19
            case .puff:
                features.lips.y += w
                features.lips.z += 0.29 * w
                features.knit += both * 0.42
            case .pout:
                features.lips.z += 0.88 * w
                features.inner += both * 0.39
                features.down += both * 0.32
            case .surprise:
                features.outer += both * 0.76
                features.inner += both * 0.83
                features.widen += both * 0.91
                features.lips.x += 0.39 * w
                rotation.x -= 5 * w
            case .puzzled:
                features.outer += lead * 0.86
                features.knit += other * 0.72
                features.narrow += other * 0.33
                features.down += other * 0.38
                rotation.z += 6 * side * w
            case .resigned:
                features.inner += both * 0.63
                features.down += lead * 0.38
                features.narrow += both * 0.63
                rotation.x += 6 * w
            case .bashful:
                features.smile += both * 0.45
                features.lift += both * 0.44
                features.inner += both * 0.32
                rotation += V(7, -5 * side, 4 * side) * w
                follow += V(15, -15 * side, 1) * w
            case .haughty:
                features.smile += lead * 0.57
                features.outer += lead * 0.74
                features.narrow += both * 0.44
                rotation += V(-8, 7 * side, -2 * side) * w
                follow += V(0, 0, w)
            case .wink:
                let close = accent(0.09, 0.30, 0.47, 0.74)
                features.wink += lead * (1.62 * close)
                features.smile += (lead * 0.65 + other * 0.33) * ease(0.01, 0.31)
                features.outer += other * 0.35
                features.lift += other * 0.18
                rotation.z -= 4 * side * w
                follow += contact * w
            case .heart:
                // Glance towards the hands as they meet. Return to the
                // listener before the hands lower, keeping the smile longer.
                let glance = accent(0.06, 0.21, 0.26, 0.44)
                let warmth = ease(0.10, 0.48)
                rotation += V(6 * glance, 0, side * 3 * warmth) * w
                follow += (contact + V(16 * glance, 0, 0)) * w
                features.smile += both * (0.54 * warmth)
                features.lift += both * (0.25 * warmth)
            case .fingerHeart:
                // The head leans into the raised hand and the eyes stay put.
                rotation += V(-1.5, 2.5 * side, 6.5 * side) * w
                follow += contact * w
                features.smile += both * 0.58
                features.lips.x += 0.32 * w
                features.lift += both * 0.52
                features.outer += both * 0.22
            case .approach, .retreat:
                let advancing = stroke.action == .approach
                let arrival = ease(0.09, 0.58)
                let aside = advancing ? 0 : accent(0.20, 0.38, 0.46, 0.72)
                let warmth = advancing ? 0.22 + 0.26 * arrival : 0.48 - 0.17 * arrival
                follow += (contact + V(7 * aside, -side * 11 * aside, 0)) * w
                rotation += V(2 * aside, -side * 4 * aside, side * 3 * arrival) * w
                features.smile += both * warmth
                features.lift += both * (0.38 * warmth)
                features.outer += lead * (0.18 * (1 - arrival))
            case .blowKiss:
                let purse = accent(0.03, 0.27, 0.44, 0.66)
                features.lips.z += w * purse
                features.lift += both * (0.32 * purse)
                features.smile += both * (0.63 * ease(0.51, 0.74))
                rotation.x -= 3 * w * ease(0.32, 0.69)
                follow += contact * w
            case .shyTurn:
                let back = accent(0.29, 0.51, 0.64, 0.88)
                rotation += V(8 - 5 * back, side * (8 - 49 * back), 6 * side) * w
                // Eyes return a little before the head completes the turn.
                let returnLook = accent(0.28, 0.43, 0.68, 0.93)
                follow += (V(13, side * 24, 1) * (1 - returnLook) + contact * returnLook) * w
                features.smile += both * (0.31 + back * 0.29)
                features.lift += both * (0.18 * returnLook)
            default: break
            }
        }
    }

    private func rotate(_ angles: V) -> Q {
        let r = angles * Self.degree
        return Q(angle: r.y, axis: [0,1,0]) * Q(angle: r.x, axis: [1,0,0]) * Q(angle: r.z, axis: [0,0,1])
    }

    private func place(_ joint: Int, _ q: Q, _ locals: inout [simd_float4x4]) {
        // Keep translation supplied by neural and procedural controls intact.
        let p = rest[joint]
        let pivot = locals[joint] * SIMD4(p, 1)
        var m = simd_float4x4(q)
        m.columns.3 = pivot - SIMD4(q.act(p), 0)
        locals[joint] = m
    }

    private func poseHead(_ locals: inout [simd_float4x4]) {
        guard simd_length_squared(tilt.value) > 1e-7 else { return }
        let arc = V(33, 66, 27)
        func axisAngle(_ q: Q) -> V {
            let angle = q.angle > .pi ? q.angle - 2 * .pi : q.angle
            return abs(angle) > 1e-6 ? q.axis * angle : .zero
        }
        for (joint, share) in cervical {
            let original = Q(locals[joint])
            let q = simd_normalize(original * rotate(tilt.value * share))
            // Cap the combined angle. A pose already beyond this segment's
            // share may rotate back inwards without snapping on first contact.
            let limit = simd_max(arc * (share * Self.degree), abs(axisAngle(original)))
            let clipped = simd_clamp(axisAngle(q), -limit, limit)
            let angle = length(clipped)
            let safe = angle > 1e-6 ? Q(angle: angle, axis: clipped / angle) : Q(real: 1, imag: .zero)
            place(joint, safe, &locals)
        }
    }

    /// Apply after any hand reach that also moves the spine. This reads the
    /// final head transform but modifies neither the head nor hand contacts.
    func finishGaze(locals: inout [simd_float4x4], morphs: inout [String: Float]) {
        guard let head, !eyes.isEmpty else { return }
        let aim = fixation.value
        var world = locals[head], parent = parents[head]
        while parent >= 0 {
            world = locals[parent] * world
            parent = parents[parent]
        }
        // A single finite world target, measured from each cornea's own
        // pivot, yields convergence even in a turned or translated pose.
        let target = rest[head] + rotate(V(aim.x, aim.y, 0) / max(aim.z, 0.0001)).act([0, 0, 1.45])
        let inverse = Q(world).inverse
        for (i, side) in eyes {
            var applied = Q(locals[i])
            if aim.z > 0.0001 {
                let p = world * SIMD4(rest[i], 1)
                let local = inverse.act(target - V(p.x, p.y, p.z))
                if length_squared(local) > 1e-6 {
                    let dir = normalize(local)
                    let u = min(1, max(0, (dir.z + 0.04) / 0.46))
                    let attention = min(1, aim.z) * u * u * (3 - 2 * u)
                    let pitch = min(16, max(-14, -asin(min(1, max(-1, dir.y))) / Self.degree))
                    let yaw = min(20, max(-20, atan2(dir.x, dir.z) / Self.degree))
                    applied = simd_slerp(applied, rotate(V(pitch, yaw, 0)), attention)
                    place(i, applied, &locals)
                }
            }
            // PMX rigs have no Eye_Look_* targets. Follow the solved eyeball
            // with the upper lid without disturbing explicit blinks or winks.
            let point = applied.act([0, 0, 1])
            let opening = 1 - (morphs["Eye_Blink_" + side] ?? 0)
            let y = asin(min(1, max(-1, point.y))) * opening / Self.degree
            let x = atan2(point.x, point.z) * opening / Self.degree
            if morphs["Eye_Look_Up_" + side] != nil {
                morphs["Eye_Look_Up_" + side] = max(0, y / 28)
                morphs["Eye_Look_Down_" + side] = max(0, -y / 40)
                morphs["Eye_Look_Left_" + side] = max(0, x / 46)
                morphs["Eye_Look_Right_" + side] = max(0, -x / 46)
            }
            if morphs["Eye_Widen_" + side] != nil {
                let wide = morphs["Eye_Widen_" + side, default: 0]
                let down = min(0.22, max(0, -y * 0.012))
                morphs["Eye_Widen_" + side] = (wide + (1 - wide) * max(0, y * 0.008)) * (1 - down)
                morphs["Eye_Blink_" + side, default: 0] += down
            }
        }
    }

    private func blendFace(_ morphs: inout [String: Float], _ locals: inout [simd_float4x4], speaking: Bool) {
        func unit(_ a: Float) -> Float { min(1, max(0, a)) }
        let f = expression
        let clear = unit(1 - (morphs["V_Explosive"] ?? 0))
        let free: Float = speaking ? 0 : articulation * clear
        let purse = unit(f.lips.z) * free
        let puff = unit(f.lips.y) * free
        if puff > 0.0001 { morphs["Cheek_Puff"] = puff }
        if purse > 0.0001 { morphs["Mouth_Pucker"] = purse }
        // The phoneme stream owns the jaw while speaking. Take it back only
        // in silence, preserving both stop closures and the prior vowel tail.
        let open = unit(f.lips.x) * free * (1 - max(puff, purse))
        let voiced = morphs["V_Open"] ?? 0
        if open > voiced {
            morphs["V_Open"] = open
            if let jaw { place(jaw, Q(locals[jaw]) * rotate([16 * (open - voiced), 0, 0]), &locals) }
        }
        for j in 0...1 {
            let side = j == 0 ? "L" : "R"
            func previous(_ base: String) -> Float { morphs[base + side] ?? 0 }
            let wink = unit(f.wink[j])
            let closing = max(unit(f.blink[j]), wink)
            // Keep the other eye engaged through an intentional wink even
            // if the independent blink clock fires during the hold phase.
            let shield = unit(f.wink[1 - j] * 1.25)
            let blink = max(previous("Eye_Blink_") * (1 - shield), closing)
            if wink > 0.0001 { morphs["Eye_Wink_" + side] = wink }
            morphs["Eye_Blink_" + side] = blink
            let narrow = unit(f.narrow[j])
            let wide = unit(f.widen[j])
            let aperture = 1 - blink
            morphs["Eye_Widen_" + side] = max(previous("Eye_Widen_"), wide) * aperture * (1 - narrow)
            morphs["Eye_Cheek_Raise_" + side] = max(previous("Eye_Cheek_Raise_"), unit(f.lift[j])) * aperture
            morphs["Eye_Squint_Inner_" + side] = max(previous("Eye_Squint_Inner_"), narrow) * aperture * (1 - wide)
            if closing > 0, morphs["Eye_Look_Up_" + side] != nil {
                for axis in ["Up_", "Down_", "Left_", "Right_"] {
                    morphs["Eye_Look_" + axis + side, default: 0] *= aperture
                }
            }
            let knit = unit(f.knit[j])
            morphs["Brow_Raise_In_" + side] = max(previous("Brow_Raise_In_"), unit(f.inner[j])) * (1 - knit)
            morphs["Brow_Raise_Outer_" + side] = max(previous("Brow_Raise_Outer_"), unit(f.outer[j]))
            morphs["Brow_Down_" + side] = max(previous("Brow_Down_"), knit) * (1 - unit(f.inner[j]))
            let gain = 0.36 + 0.64 * articulation
            let smile = unit(f.smile[j]), down = unit(f.down[j])
            morphs["Mouth_Corner_Pull_" + side] = max(previous("Mouth_Corner_Pull_"), gain * smile)
                * (1 - max(down, max(puff, purse)))
            morphs["Mouth_Corner_Depress_" + side] = max(previous("Mouth_Corner_Depress_"), gain * down) * (1 - smile)
        }
    }
}
