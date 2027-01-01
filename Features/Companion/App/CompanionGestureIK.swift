import Foundation
import simd

/// Arm effectors live in the upper spine's frame, in metres on a 42 cm arm.
/// They follow the solved stance, torso and gaze. No gesture writes a root,
/// a facial channel or a secondary simulation joint.
@MainActor final class CompanionGestureIK {
    private typealias V = SIMD3<Float>
    private typealias Q = simd_quatf
    private typealias M = simd_float4x4
    private let degree = Float.pi / 180
    private let index: [String: Int]
    private let rest: [V]
    private let parents: [Int]
    private let shoulders: V
    private var arms: [Arm] = []
    private var previous: [Int: Q] = [:]
    private var settling = false
    private var torsoTilt = V.zero
    private var clavicleSwing = V.zero
    private var elbowPlanes: [Int: V] = [:]
    private var confidence: [Int: Float] = [:]
    var garment = OpenANIGarment()
    private let rigWaist: [CompanionHipContact]
    private var hipContact = SIMD2<Float>.zero
    private var clothSwing = Array(repeating: ClothContact(), count: 2)

    /// Only the small garment offset lives in this spring. The incoming
    /// shoulder pose and intentional gesture velocity pass through unchanged.
    private struct ClothContact {
        private var initialized = false
        var offset = V.zero
        var velocity = V.zero

        func rotation(_ weight: Float = 1) -> Q {
            let size = length(offset)
            return size < 1e-7 ? Q(real: 1, imag: .zero) : Q(angle: size * weight, axis: offset / size)
        }

        mutating func follow(_ target: Q, dt: Float) -> Q {
            let q = target.real < 0 ? Q(vector: -target.vector) : target
            let s = length(q.imag)
            let goal = q.imag * (2 * atan2(s, q.real) / max(s, 1e-7))
            // There is no preceding visible arm on the first drawable. Start
            // in equilibrium instead of kicking the hands out of the skirt.
            if !initialized {
                initialized = true
                offset = goal
                return rotation()
            }
            let count = max(1, Int(ceil(dt * 120)))
            let h = dt / Float(count)
            let rate: Float = 38
            for _ in 0..<count {
                let error = goal - offset
                let demand = error * min(rate * 0.5, sqrt(54 / max(length(error), 1e-6)))
                let acceleration = (demand - velocity) * (2 * rate / (1 + rate * h))
                velocity += acceleration * min(h, 42 * h / max(length(acceleration), 1e-6))
                velocity *= min(1, 5.4 / max(length(velocity), 1e-6))
                offset += velocity * h
                let size = length(offset)
                if size > 28 * Float.pi / 180 {
                    let axis = offset / size
                    offset = axis * (28 * Float.pi / 180)
                    velocity -= axis * max(0, dot(velocity, axis))
                }
            }
            return rotation()
        }
    }

    /// +X outward, +Y up, +Z forward on either side. Finger direction
    /// and palm normal are separate constraints (e.g. clap vs. waving).
    private struct Reach {
        let wrist: V
        let fingers: V
        let palm: V
        let curl: SIMD4<Float>
        let thumb, opposition: Float
        let spread: Float
        let pole: V
        let sweep: Float
        var onHip = false
        var layers: [(Reach, Float)] = []

        init(_ wrist: V, _ fingers: V, _ palm: V, _ curl: SIMD4<Float> = .init(repeating: 0.12),
             thumb: Float = 0.2, opposition: Float = 0, spread: Float = 0,
             pole: V = [0.76, -1, -0.48], sweep: Float = 0.094) {
            self.wrist = wrist
            self.fingers = fingers
            self.palm = palm
            self.curl = curl
            self.thumb = thumb
            self.opposition = opposition
            self.spread = spread
            self.pole = pole
            self.sweep = sweep
        }

        func mixed(_ b: Reach, by w: Float) -> Reach {
            let a = 1 - w
            var point = wrist * a + b.wrist * w
            // A hand moving from the front to the back must go around the body.
            var bend = pole * a + b.pole * w
            if sweep * b.sweep < 0 {
                let arc = 4 * a * w
                point.x += 0.2 * arc
                // The hand goes around the flank. Keep the elbow below
                // that path, away from the shoulder-to-hand singularity.
                bend.y -= arc
            }
            // Keep the end frames separate until each has been solved in
            // anatomical coordinates. Opposed palms may have no valid
            // interpolated normal, even with a well-defined wrist path.
            var result = Reach(point, fingers, palm, curl * a + b.curl * w, thumb: thumb * a + b.thumb * w,
                               opposition: opposition * a + b.opposition * w, spread: spread * a + b.spread * w,
                               pole: bend, sweep: sweep * a + b.sweep * w)
            for (goal, gain) in [(self, a), (b, w)] where gain > 0 {
                if goal.layers.isEmpty { result.layers.append((goal, gain)) }
                else { for (part, value) in goal.layers { result.layers.append((part, value * gain)) } }
            }
            return result
        }
    }

    private struct Arm {
        let sign: Float
        let shoulder, elbow, wrist: Int
        let upper, lower: V
        let a, b: Float
        let hand, humerus: Q
        let indexReach, thumbReach: Float
        let fingers: [[Int?]]
        var scale: Float { (a + b) / 0.42 }
    }

    init(index: [String: Int], rest: [SIMD3<Float>], parents: [Int]) {
        self.index = index
        self.rest = rest
        self.parents = parents
        var names = Array(repeating: "", count: rest.count)
        for (name, i) in index { names[i] = name }
        rigWaist = CompanionHipContact.measure(nil, names: names, rest: rest)
        let left = index["L_Upperarm"].map { rest[$0] }
        let right = index["R_Upperarm"].map { rest[$0] }
        let anchor = left ?? right ?? .zero
        shoulders = V(0, anchor.y, anchor.z)
        for (side, sign) in [("L_", Float(1)), ("R_", -1)] {
            guard let s = index[side + "Upperarm"], let e = index[side + "Forearm"],
                  let h = index[side + "Hand"], parents[h] == e, parents[e] == s else { continue }
            let u = rest[e] - rest[s], l = rest[h] - rest[e]
            let a = length(u), b = length(l)
            guard a > 0.01, b > 0.01 else { continue }
            let digits = ["Index", "Mid", "Ring", "Pinky", "Thumb"].map { finger in
                (1...3).map { index[side + finger + String($0)] }
            }
            let finger = digits[1][0].map { rest[$0] - rest[h] } ?? l
            let radial = (digits[0][0].map { rest[$0] } ?? rest[h] + V(0, 0, 0.03))
                - (digits[3][0].map { rest[$0] } ?? rest[h])
            let hand = frame(unit(finger, l / b), cross(finger, radial) * sign)
            arms.append(Arm(sign: sign, shoulder: s, elbow: e, wrist: h,
                            upper: u / a, lower: l / b, a: a, b: b, hand: hand,
                            humerus: frame(u / a, [0, 0, 1]),
                            indexReach: digits[0][2].map { distance(rest[$0], rest[h]) } ?? 0.12,
                            thumbReach: digits[4][2].map { distance(rest[$0], rest[h]) } ?? 0.08, fingers: digits))
        }
    }

    func apply(_ strokes: [MotionStroke], dt: Float, locals: inout [simd_float4x4]) {
        guard locals.count == rest.count else { return }
        let step = dt.isFinite ? max(0, min(0.1, dt)) : 0
        hipContact = .zero
        guard !strokes.isEmpty || settling else { return }
        if step == 0 {
            // Repeated display timestamps must not advance the release state.
            for (i, q) in previous {
                let anchor = point(locals[i], rest[i])
                locals[i] = M(q)
                locals[i].columns.3 = SIMD4(anchor - q.act(rest[i]), 1)
            }
            return
        }
        settling = false
        var tilt = V.zero, shoulder = V.zero
        var applause: Float = 0
        for stroke in strokes where valid(stroke) {
            let s: Float = stroke.side < 0 ? -1 : 1
            let w = min(1, stroke.weight)
            switch stroke.action {
            case .handsHips:
                let engage = CompanionArrival.ease((stroke.progress - 0.075) / 0.25)
                shoulder += V(0, 5.5, -1.4) * w * engage
            case .shrug: shoulder += V(0, -6, 13) * w
            case .shoulderRoll:
                let t = stroke.progress
                shoulder += V(0, 8 * pulse(t, 0.08, 0.3, 0.58) - 7 * pulse(t, 0.45, 0.66, 0.92),
                              10 * pulse(t, 0.15, 0.47, 0.78)) * w
            case .straighten: tilt += V(-4, 0, 0) * w; shoulder += V(0, 6, 2) * w
            case .relax: tilt += V(4, 0, -2 * s) * w; shoulder += V(0, -3, -5) * w
            case .leanIn: tilt += V(12, 2 * s, 0) * w
            case .leanBack: tilt += V(-9, 0, 2 * s) * w
            case .sideLean: tilt += V(2, 4 * s, -11 * s) * w
            case .bend: tilt += V(24, 0, 0) * w
            case .chinRest: tilt += V(5, 0, -3 * s) * w
            case .clap:
                applause = max(applause, w)
                shoulder += V(0, -6, 2) * w
            case .foldArms: shoulder += V(0, -11, 2) * w
            case .cheer, .jump: shoulder.z += 8 * reachWeight(stroke)
            case .pace, .stepForward, .stepBack, .approach, .retreat, .sidestep:
                // Counter-swing around the clavicles. A hand reaching for a
                // contact still arrives there because IK runs after this.
                let direction: Float = stroke.action == .stepBack || stroke.action == .retreat ? -1 : 1
                let phase = stroke.progress
                let swing = pulse(phase, 0.09, 0.28, 0.49) - pulse(phase, 0.49, 0.72, 0.94)
                shoulder.x += 8 * direction * s * w * swing
            default: break
            }
        }
        tilt = simd_clamp(tilt, V(-14, -12, -16), V(27, 12, 16))
        // A cut between two gestures can reverse the clavicle and trunk
        // simultaneously. Ease only our additive offsets, never the base pose.
        torsoTilt = follow(torsoTilt, tilt, 19, step)
        clavicleSwing = follow(clavicleSwing, shoulder, 24, step)
        add("Waist", torsoTilt * 0.4, step, &locals)
        add("Spine01", torsoTilt * 0.34, step, &locals)
        add("Spine02", torsoTilt * 0.26, step, &locals)
        add("L_Clavicle", clavicleSwing, step, &locals)
        add("R_Clavicle", -clavicleSwing, step, &locals)
        guard let chest = index["Spine02"] ?? index["Spine01"] ?? index["Hip"] else { return }
        let neck = index["Head"].map { relative($0, to: chest, locals) }
        let head = index["Head"].map { point(neck ?? matrix_identity_float4x4, rest[$0]) } ?? shoulders + V(0, 0.13, 0)
        for (id, arm) in arms.enumerated() {
            let mirror = V(arm.sign, 1, 1)
            let face = (head - shoulders) / arm.scale * mirror
            let facing = (neck?.columns.2.xyzIK ?? V(0, 0, 1)) * mirror
            var choice: Reach?
            var strength: Float = 0
            var support: Reach?
            var supportGain: Float = 0
            for stroke in strokes where valid(stroke) {
                var gain = reachWeight(stroke)
                let goal: Reach
                if stroke.action == .handsHips {
                    let waist = garment.waist.count == 2 ? garment.waist : rigWaist
                    guard waist.count == 2 else { continue }
                    let lead: Float = stroke.side == arm.sign ? 0 : 0.045
                    let approach = CompanionArrival.ease((stroke.progress - 0.11 - lead) / 0.31)
                    let release = CompanionArrival.ease((stroke.progress - 0.65 - lead) / 0.26)
                    gain *= approach * (1 - release)
                    guard gain > 0 else { continue }
                    let patch = waist[id].posed { relative($0, to: -1, locals) }
                    let chestFromWorld = relative(chest, to: -1, locals).inverse
                    let n = Q(chestFromWorld).act(patch.normal)
                    let tangent = Q(chestFromWorld).act(V(0, -0.56, 0.83))
                    let fingers = unit(tangent - n * dot(tangent, n), [0,0,1])
                    let center = point(chestFromWorld, patch.point) + n * waist[id].pad
                    let wrist = center - fingers * waist[id].palmLength
                    var reach = Reach((wrist - shoulders) * mirror / arm.scale, fingers * mirror, -n * mirror,
                                      [0.045,0.07,0.11,0.16], thumb: 0.24, spread: 0.21,
                                      pole: [0.68,-0.74,-0.83], sweep: 0.028)
                    reach.onHip = true
                    goal = reach
                } else {
                    guard gain > 0, let other = target(stroke, arm, face, facing) else { continue }
                    goal = other
                }
                if stroke.action.region == .hands {
                    strength += gain
                    choice = choice?.mixed(goal, by: gain / strength) ?? goal
                } else {
                    supportGain += gain
                    support = support?.mixed(goal, by: gain / supportGain) ?? goal
                }
            }
            // Explicit hand tracks own their selected side. Body accents
            // fill in unclaimed hands and fade out under the next reach.
            strength = min(1, strength)
            if let support, strength < 1 {
                let amount = min(1, supportGain) * (1 - strength)
                strength += amount
                choice = choice?.mixed(support, by: amount / strength) ?? support
            }
            if let choice {
                // Confidence from a streamed cue can dither even when the
                // requested pose is unchanged. Filter before solving IK.
                let prior = confidence[arm.wrist] ?? 0
                let gain = prior + (strength - prior) * (1 - exp(-29 * step))
                confidence[arm.wrist] = gain
                if choice.onHip { hipContact[id] = CompanionArrival.ease((gain - 0.45) / 0.45) }
                solve(arm, choice, gain, chest, head, step, &locals)
            } else {
                confidence[arm.wrist] = nil
                restore(arm, step, &locals)
            }
        }
        if arms.count == 2, previous[arms[0].shoulder] != nil, previous[arms[1].shoulder] != nil {
            separateWrists(chest, step, applause, &locals)
        }
        if !settling { previous.removeAll(keepingCapacity: true) }
    }

    /// The garment and the neural flow use the same shoulder-aligned outline.
    /// Project around the shoulder after hand IK, keeping elbow flexion, wrist
    /// rotation and finger poses intact. Each frame starts from the composed
    /// palette, never from last frame’s corrected shoulder.
    func resolveGarment(dt: Float, locals: inout [simd_float4x4]) {
        guard garment.present, let hip = index["Hip"], arms.count == 2, locals.count == rest.count else { return }
        let delta = dt.isFinite ? min(0.1, max(0, dt)) : 0
        let origin = point(relative(hip, to: -1, locals), rest[hip])
        let left = point(relative(arms[0].shoulder, to: -1, locals), rest[arms[0].shoulder])
        let right = point(relative(arms[1].shoulder, to: -1, locals), rest[arms[1].shoulder])
        let lateral = unit((left - right) * V(1,0,1), [1,0,0])
        let front = V(-lateral.z, 0, lateral.x)
        for (id, arm) in arms.enumerated() {
            let s = arm.shoulder, e = arm.elbow, h = arm.wrist
            let parent = relative(parents[s], to: -1, locals)
            let shoulder = point(parent, rest[s])
            let upper = parent * locals[s], lower = upper * locals[e], palm = lower * locals[h]
            let elbow = point(upper, rest[e]), wrist = point(lower, rest[h])
            let identity = Q(real: 1, imag: .zero)
            // A finger can straddle two equally close facets. Seed the
            // projection on its previous side, releasing toward the actual
            // pose when contact clears. Never accumulate the corrected pose.
            let basis = simd_normalize(Q(parent))
            var turn = basis * clothSwing[id].rotation(exp(-18 * delta)) * basis.inverse
            // Iterate against the deepest point; each swing changes the
            // occupied bands, including those crossed by the fingers.
            for _ in 0..<3 {
                var penetration: Float = 0
                var adjustment = identity
                func sample(_ p: V) {
                    let armVector = turn.act(p - shoulder)
                    let relativePoint = armVector + shoulder - origin
                    let frame = V(dot(relativePoint, lateral), relativePoint.y, dot(relativePoint, front))
                    let push = garment.correction(frame, side: arm.sign)
                    let depth = length_squared(push)
                    guard depth > penetration, length_squared(armVector) > 0.0001 else { return }
                    let direction = unit(armVector + lateral * push.x + front * push.z, normalize(armVector))
                    adjustment = Q(from: normalize(armVector), to: direction)
                    penetration = depth
                }
                sample(elbow)
                sample((elbow + wrist) * 0.5)
                sample(wrist)
                for digit in arm.fingers {
                    var link = palm
                    for case let joint? in digit {
                        link = link * locals[joint]
                        sample(point(link, rest[joint]))
                    }
                }
                if penetration < 1e-8 { break }
                turn = limited(adjustment * turn, 28)
            }
            // Hand off from broad skirt clearance to the measured contact
            // patch. Keep the correction spring live during entry and release.
            let clearance = simd_slerp(basis.inverse * turn * basis, identity, hipContact[id])
            let rotation = clothSwing[id].follow(clearance, dt: delta)
            guard length_squared(rotation.imag) > 1e-10 else { continue }
            let pivot = point(locals[s], rest[s])
            let corrected = rotation * Q(locals[s])
            locals[s] = M(corrected)
            locals[s].columns.3 = SIMD4(pivot - corrected.act(rest[s]), 1)
        }
    }

    private func follow(_ old: V, _ target: V, _ rate: Float, _ dt: Float) -> V {
        let next = old + (target - old) * (1 - exp(-rate * dt))
        return length_squared(target - next) < 0.0001 ? target : next
    }

    /// Resolve a crossing along the shortest separation, rather than forcing
    /// each hand into its own half-space (which would prevent folded arms).
    private func separateWrists(_ chest: Int, _ dt: Float, _ applause: Float, _ locals: inout [M]) {
        let left = arms[0], right = arms[1]
        let a = point(relative(left.wrist, to: chest, locals), rest[left.wrist])
        let b = point(relative(right.wrist, to: chest, locals), rest[right.wrist])
        // The heels of two aligned hands can meet inside the normal wrist capsules.
        let clearance = (0.062 - 0.014 * ramp(applause, 0.6, 1)) * min(left.scale, right.scale)
        let gap = distance(a, b)
        guard gap < clearance else { return }
        let normal = unit(a - b, [0, 1, 0])
        for arm in arms {
            let i = arm.shoulder
            let parent = relative(parents[i], to: chest, locals)
            let reach = (arm.sign > 0 ? a : b) - point(parent, rest[i])
            let axis = unit(reach, [0,-1,0])
            let shift = normal * (arm.sign * min(0.65 * (clearance - gap), 0.45 * dt))
            let correction = Q(from: axis, to: unit(reach + shift, axis))
            let q = Q(parent)
            store(i, q.inverse * correction * q * Q(locals[i]), &locals)
        }
    }

    private func valid(_ stroke: MotionStroke) -> Bool {
        stroke.weight.isFinite && stroke.weight > 0 && stroke.progress.isFinite && stroke.side.isFinite
    }

    private func reachWeight(_ stroke: MotionStroke) -> Float {
        let gain = min(1, stroke.weight)
        guard stroke.action == .jump else { return gain }
        return gain * ramp(stroke.progress, 0.065, 0.47) * (1 - ramp(stroke.progress, 0.59, 0.985))
    }

    // MARK: Semantic targets. Accents are finite strokes within a phrase.
    private func target(_ stroke: MotionStroke, _ arm: Arm, _ face: V, _ facing: V) -> Reach? {
        let t = stroke.progress, lead = arm.sign * stroke.side > 0
        let one = lead || arms.count == 1
        let up = V(0, 1, 0), front = V(0, 0, 1), inward = V(-1, 0, 0)
        let fist = SIMD4<Float>(0.92, 1, 1, 0.94)
        let accent = pulse(t, 0.23, 0.43, 0.62)
        let reply = pulse(t, 0.49, 0.65, 0.81)
        let near = face + facing * 0.035
        switch stroke.action {
        case .wave where one:
            let sweep = 0.28 - 0.69 * accent + 0.26 * reply
            return Reach([0.265 + 0.056 * sweep, 0.033 + 0.02 * reply, 0.2], [sweep, 1, 0],
                         front, [0.05, 0.03, 0.1, 0.14], thumb: 0.08, spread: 0.43)
        case .beckon where one:
            let fold = 0.73 * accent + 0.61 * reply
            return Reach([0.2, -0.044, 0.29], [0.07, 0.61 + fold, 0.89 - fold],
                         [0, 0.84, -0.78], .init(repeating: 0.12 + fold), thumb: 0.2)
        case .point where one:
            return Reach([0.245, -0.03, 0.321 + 0.019 * accent], [0.5, 0.22, 1],
                         inward, [0, 0.84, 0.94, 1], thumb: 0.69)
        case .heart:
            let width = 0.4 * arm.indexReach / arm.scale + 0.043
            let overlap = min(0.4, max(0, (arm.thumbReach / arm.scale - 0.08) / 0.025))
            return Reach([width, -0.035, 0.257], [-0.47, 0.88, 0.03], [-0.42, -0.35, 1],
                         [0.34, 0.88, 1, 1], thumb: overlap)
        case .fingerHeart where one:
            return Reach(near + V(0.108, -0.082, 0.14), [-0.22, 1, 0.16], [-0.72, 0.05, 0.72],
                         [0.40, 1.1, 1.14, 1.16], thumb: 0.5, opposition: 16, pole: [0.72, -1, -0.18])
        case .victory where one:
            return Reach([0.21, 0.037, 0.215], [0.22, 1, 0], front,
                         [0.03, 0.01, 0.93, 1], thumb: 0.74, spread: 1)
        case .thumbsUp where one:
            return Reach([0.181, -0.01 + 0.032 * accent, 0.26], [0, 0, 1], inward, fist, thumb: -1)
        case .clap: return clap(t, arm, lead)
        case .palmsUp, .shrug:
            return Reach([0.265, stroke.action == .shrug ? -0.055 : -0.121, 0.236],
                         [0.48, 0.25, 1], up, spread: 0.28)
        case .chinRest where one:
            return Reach(near + V(0.045, -0.103, 0.16), [-0.46, 0.91, -0.25],
                         [0, 0, -1], [0.31, 0.77, 0.83, 0.89], thumb: 0.55)
        case .coverMouth where one, .blowKiss where one:
            let release = stroke.action == .blowKiss ? ramp(t, 0.35, 0.71) : 0
            return Reach(near + V(0.095, -0.052 - 0.04 * release, 0.162 + 0.145 * release),
                         [-0.88 + 0.73 * release, 0.6, 0.05 + release],
                         [0, 0.19 + release, -1 + 0.61 * release], spread: 0.13)
        case .forehead where one:
            return Reach(near + V(0.089, 0.071, 0.176), [-0.89, 0.66, -0.1],
                         [0, 0, -1], spread: 0.23)
        case .tuckHair where one, .brushBangs where one:
            let slide = ramp(t, 0.22, 0.71)
            let tuck = stroke.action == .tuckHair
            let x: Float = tuck ? 0.164 + 0.035 * accent : 0.045 + 0.129 * slide
            let z: Float = tuck ? 0.11 - 0.129 * slide : 0.18 - 0.09 * slide
            return Reach(near + V(x, (tuck ? -0.051 : 0.028) + 0.03 * accent, z),
                         [-0.46 + 0.34 * slide, 1, 0.03], [-0.7 - slide, 0, tuck ? -0.25 : -0.94],
                         [0.06, 0.08, 0.32, 0.48], spread: 0.29, pole: [1, -0.78, 0])
        case .fingerTap where one:
            return Reach([0.147, -0.183, 0.23], [-0.52, -0.36, 1], [0, -1, 0],
                         [0.17 + 0.57 * accent + 0.43 * reply, 0.25, 0.35, 0.39])
        case .clasp:
            let offset = 0.35 * arm.indexReach / arm.scale
            return Reach([0.065, -0.19 + (lead ? offset : -offset), 0.254], [-1, 0, 0.45],
                         [0, lead ? -1 : 1, 0], [0.35, 0.45, 0.53, 0.59], thumb: 0.45)
        case .behindBack:
            let offset: Float = lead ? 0 : 0.245 * arm.indexReach / arm.scale
            return Reach([0.078, -0.248, -0.195 - offset], [-1, -0.21, -0.16], [0, 0, lead ? 1 : -1],
                         pole: [1, -0.54, 0.13], sweep: -0.128)
        case .explain where one:
            return Reach([0.15 + 0.082 * accent, -0.112 + 0.058 * accent, 0.259 + 0.024 * reply],
                         [-0.39 + 0.47 * accent, 0.45, 1], [-0.53, 1, 0], spread: 0.22)
        case .jump, .cheer:
            let lift: Float = lead ? 0.028 : -0.012
            return Reach([0.285, 0.282 + lift, 0.097], [0.48, 1, 0], front, fist,
                         thumb: 0.79, pole: [1, -0.4, -0.52])
        case .foldArms:
            // Stack the forearms vertically, keeping both elbow poles on
            // distinct arcs all the way through the crossover.
            return Reach([-0.061, lead ? -0.042 : -0.132, lead ? 0.222 : 0.246],
                         [-1, 0.17, -0.46], [0, 0, -1],
                         pole: lead ? [0.8, -0.45, 0.83] : [0.78, -1, 0.69])
        case .adjustOutfit where one:
            return Reach([0.138, -0.184 - 0.078 * ramp(t, 0.23, 0.65), 0.183],
                         [-0.34, -0.94, -0.03], [0, 0, -1], [0.12, 0.21, 0.38, 0.46])
        case .dance:
            let lift = lead ? accent : reply
            return Reach([0.31 + 0.035 * lift, -0.081 + 0.2 * lift, 0.17], [0.8, 0.32 + lift, 0.4],
                         [0, -0.48, 1], spread: 0.33)
        default: return nil
        }
    }

    /// Aim the pads of the hands at a shared tilted plane, then work back
    /// to each wrist. A shorter receiving stroke lets the striking palm lead.
    private func clap(_ t: Float, _ arm: Arm, _ lead: Bool) -> Reach {
        func strike(_ beat: Float, _ windup: Float, _ recovery: Float) -> Float {
            ramp(t, beat - windup, beat - 0.021) * (1 - ramp(t, beat + 0.021, beat + recovery))
        }
        let first = strike(0.35, 0.12, 0.095)
        let next = strike(0.52, 0.078, 0.087)
        let last = strike(0.692, 0.085, 0.12)
        let open = 1 - max(first, next, last)
        let side: Float = lead ? 1 : -1
        let lift = pulse(t, 0.18, 0.44, 0.79)
        let frame = Q(angle: side * 0.21, axis: [0, 1, 0])
        let width: Float
        if let index = arm.fingers[0][0], let little = arm.fingers[3][0] {
            width = distance(rest[index], rest[little]) / arm.scale
        } else { width = 0.048 }
        let length = arm.fingers[1][0].map { distance(rest[$0], rest[arm.wrist]) / arm.scale } ?? 0.072
        let aim = unit(V(-0.11 + 0.18 * open, 1, lead ? 0.83 : 0.42), [0, 1, 0])
        // A wide thumb base leaves a flatter pad. Keep the estimate
        // bounded on skeletons with stylized or missing thumbs.
        let radial = arm.hand.act([0, 0, 1])
        let thumb = arm.fingers[4][1].map { abs(dot(radial, rest[$0] - rest[arm.wrist])) / arm.scale } ?? 0.72 * width
        let pad = min(0.48 * width, max(0.43 * width, 0.605 * width - 0.2 * thumb))
        // The return travels less after the initial emphatic beat.
        let rebound = 1 - 0.18 * ramp(t, 0.54, 0.61)
        let radius = pad + (lead ? 0.107 : 0.052) * open * rebound
        let rise: Float = (lead ? 0.033 : -0.009) * open
        let offset = V(-0.024 * side, -0.046 + 0.024 * lift + rise + 0.0035 * side, 0.287 + 0.016 * lift - 0.0015 * side)
        let wrist = offset + frame.act(V(radius, 0, 0) - aim * (0.68 * length))
        let curl = SIMD4<Float>(0.105, 0.114, 0.123, 0.136) + SIMD4<Float>(0.08, 0.1, 0.12, 0.16) * open
        return Reach(wrist, frame.act(aim), frame.act([-1, 0, 0]), curl,
                     thumb: 0.05 * open, opposition: -45, spread: 0.15 * open)
    }

    // MARK: Two-link IK

    private func solve(_ arm: Arm, _ goal: Reach, _ w: Float, _ chest: Int, _ head: V,
                       _ dt: Float, _ locals: inout [M]) {
        let (shoulder, elbow, wrist, _) = fit(arm, goal, w, chest, head, dt, locals, primary: true)
        move(arm, shoulder, elbow, wrist, dt, &locals)
        let curl = goal.onHip ? CompanionArrival.ease((w - 0.36) / 0.64) : w
        shape(arm, goal, curl, dt, &locals)
    }

    private func fit(_ arm: Arm, _ goal: Reach, _ w: Float, _ chest: Int, _ head: V,
                     _ dt: Float, _ locals: [M], primary: Bool) -> (Q, Q, Q, Float) {
        let s = arm.shoulder, e = arm.elbow, h = arm.wrist
        let mirror = V(arm.sign, 1, 1)
        let clavicle = relative(parents[s], to: chest, locals)
        let shoulder = point(clavicle, rest[s])
        let upperBase = clavicle * locals[s], lowerBase = upperBase * locals[e]
        let start = point(lowerBase, rest[h])
        var target = start + (shoulders + mirror * goal.wrist * arm.scale - start) * w
        // Sweep around the ribs on approach. The trailing hand takes the
        // posterior path instead of passing through the waist.
        let arc = w * (1 - w) * 4 * arm.scale
        target += V(0.047 * arm.sign, 0, goal.sweep) * arc
        let origin = (target - shoulders) / arm.scale
        let screened = outside(origin, center: (head - shoulders) / arm.scale + V(0, 0.04, 0),
                               radii: [0.174, 0.19, 0.176])
        let clear = bodyClearance(screened)
        let flank: Float = goal.onHip ? 1 - CompanionArrival.ease((w - 0.15) / 0.8) : 1
        target += (clear - origin) * ramp(w, 0, 0.18) * arm.scale * flank
        let axis = unit(target - shoulder, [0, -1, 0])
        let a = arm.a, b = arm.b
        // Avoid the straight-arm singularity and cap elbow flexion at 145°.
        let distance = min((a + b) * 0.997, max(length(target - shoulder),
                                              sqrt(a * a + b * b - 1.6383 * a * b)))
        let along = (a * a - b * b + distance * distance) / (2 * distance)
        let radius = sqrt(max(0, a * a - along * along))
        let center = shoulder + axis * along
        let baseAxis = unit(start - shoulder, [0, -1, 0])
        let baseElbow = point(upperBase, rest[e]) - shoulder
        let basePole = unit(baseElbow - baseAxis * dot(baseElbow, baseAxis), [0, 0, -1])
        let pole = basePole + (goal.pole * mirror - basePole) * ramp(w, 0, 0.6)
        let reference: V = abs(axis.z) < 0.92 ? [0, 0, -1] : [arm.sign, 0, 0]
        let fallback = normalize(reference - dot(reference, axis) * axis)
        // Parallel-transport the bend plane through near-collinear reaches.
        // In the singular cone there is no well-defined new pole, so keep
        // the last one, then steer by a bounded signed angle when it clears.
        let projection = pole - dot(pole, axis) * axis
        let last = primary ? elbowPlanes[e] ?? basePole : basePole
        let carried = unit(last - dot(last, axis) * axis, fallback)
        let desiredBend = unit(projection, carried)
        let turn = atan2(dot(axis, cross(carried, desiredBend)), dot(carried, desiredBend))
        let limit = dt * 15 * ramp(length(projection), 0.015, 0.14)
        var bend = primary ? Q(angle: min(limit, max(-limit, turn)), axis: axis).act(carried) : desiredBend
        if primary { elbowPlanes[e] = bend }
        // Resolve elbow and forearm penetrations by moving only around the
        // feasible elbow circle. Both bone lengths and the wrist stay fixed.
        let wrist = shoulder + axis * distance
        for _ in 0..<3 {
            let elbow = center + radius * bend
            var correction = V.zero
            for f: Float in [0, 0.33, 0.67] {
                let p = (elbow + (wrist - elbow) * f - shoulders) / arm.scale
                correction += (bodyClearance(p) - p) * arm.scale
            }
            if length_squared(correction) < 1e-8 { break }
            let offset = radius * bend + correction
            bend = unit(offset - axis * dot(axis, offset), bend)
        }
        let elbow = center + radius * bend
        let u = unit(elbow - shoulder, arm.upper)
        let l = unit(wrist - elbow, arm.lower)
        let upper = frame(u, l) * arm.humerus.inverse
        let lower = Q(from: u, to: l) * upper * Q(from: arm.lower, to: arm.upper)
        let upperStart = Q(upperBase), lowerStart = Q(lowerBase)
        let ua = Q(from: upperStart.act(arm.upper), to: u) * upperStart
        let fa = Q(from: lowerStart.act(arm.lower), to: l) * lowerStart
        // Both quaternions align the same arm axis. A normalized blend
        // in this common frame keeps the acquired pole authoritative when
        // the shortest twist switches branch near a fully extended reach.
        let aligned = dot(ua.vector, upper.vector) < 0 ? -upper.vector : upper.vector
        let upperPose = Q(vector: normalize(ua.vector * (1 - w) + aligned * w))
        let shoulderRotation = Q(clavicle).inverse * upperPose
        if !goal.layers.isEmpty {
            // Transport each solution onto the common forearm axis. Blend
            // signed, anatomically limited rolls, never the wrapped angle
            // of a palm heading through the opposite direction.
            var roll: Float = 0
            var wristSum = SIMD4<Float>.zero
            for (layer, weight) in goal.layers {
                let (_, _, c, angle) = fit(arm, layer, w, chest, head, dt, locals, primary: false)
                roll += weight * angle
                wristSum += (c.real < 0 ? -c.vector : c.vector) * weight
            }
            let combined = Q(angle: roll, axis: l) * lower
            let wrist = length_squared(wristSum) > 1e-8 ? Q(vector: normalize(wristSum)) : Q(locals[h])
            return (shoulderRotation, upperPose.inverse * combined, wrist, roll)
        }
        let palm = frame(unit(mirror * goal.fingers, l), mirror * goal.palm) * arm.hand.inverse
        let desired = Q(from: palm.act(arm.lower), to: l) * palm
        let twist = limited(desired * lower.inverse, 101)
        let forearm = twist * lower
        let wristRotation = limited(forearm.inverse * palm, goal.onHip ? 58 : 69)
        let lowerPose = simd_slerp(fa, forearm, w)
        let delta = lowerPose * lower.inverse
        let sign: Float = delta.real < 0 ? -1 : 1
        let roll = 2 * atan2(sign * dot(delta.imag, l), abs(delta.real))
        let wristGain = goal.onHip ? CompanionArrival.ease((w - 0.18) / 0.82) : w
        return (shoulderRotation, upperPose.inverse * lowerPose, simd_slerp(Q(locals[h]), wristRotation, wristGain), roll)
    }

    private func bodyClearance(_ p: V) -> V {
        let rib = outside(p, center: [0, -0.103, 0.024], radii: [0.16, 0.181, 0.192])
        return outside(rib, center: [0, -0.336, 0.014], radii: [0.193, 0.19, 0.202])
    }

    private func outside(_ p: V, center: V, radii: V) -> V {
        let d = (p - center) / radii
        guard length_squared(d) < 1 else { return p }
        return center + unit(d, [0, 0, 1]) * radii
    }

    /// MCP/PIP/DIP curl around the measured radial axis. The thumb has
    /// a distinct opposition axis. Missing digits don't remove wrist IK.
    private func shape(_ arm: Arm, _ goal: Reach, _ w: Float, _ dt: Float, _ locals: inout [M]) {
        let palm = arm.hand.act([0, 1, 0]), shaft = arm.hand.act([1, 0, 0])
        let curlAxis = arm.hand.act([0, 0, 1])
        let splay = SIMD4<Float>(15, -12, -7, -12)
        let arc = V(62, 77, 45)
        for (digit, joints) in arm.fingers.enumerated() {
            for (joint, index) in joints.enumerated() {
                guard let i = index else { continue }
                let q: Q
                if digit == 4 {
                    let bend = V(41, 38, 47)[joint] * goal.thumb * degree * arm.sign
                    let open = joint == 0 ? -goal.thumb * arm.sign * degree * 44 : 0
                    let fold = joint == 0 ? (goal.thumb * 0.8 + goal.opposition * degree) * arm.sign : 0
                    q = goal.thumb < 0 ? Q(angle: open, axis: palm)
                        : Q(angle: -bend, axis: palm) * Q(angle: fold, axis: shaft)
                } else {
                    let spread = joint == 0 ? splay[digit] * goal.spread * arm.sign * degree : 0
                    q = Q(angle: spread, axis: palm) * Q(angle: arc[joint] * goal.curl[digit] * degree,
                                                       axis: curlAxis)
                }
                write(i, q, w, dt, &locals)
            }
        }
    }

    private func restore(_ arm: Arm, _ dt: Float, _ locals: inout [M]) {
        let s = arm.shoulder, e = arm.elbow, h = arm.wrist
        if previous[s] != nil {
            move(arm, Q(locals[s]), Q(locals[e]), Q(locals[h]), dt, &locals, release: true)
        }
        if previous[s] == nil { elbowPlanes[e] = nil }
        for digit in arm.fingers {
            for case let i? in digit where previous[i] != nil {
                write(i, Q(locals[i]), 0, dt, &locals)
            }
        }
    }

    // MARK: Joint masks and interruption continuity

    /// An interrupt can change the elbow pole and the palm simultaneously.
    /// Budget Cartesian speed and total palm turn across the whole chain.
    /// Slerping each link by the same fraction preserves segment lengths.
    private func move(_ arm: Arm, _ upper: Q, _ lower: Q, _ hand: Q, _ dt: Float,
                      _ locals: inout [M], release: Bool = false) {
        let s = arm.shoulder, e = arm.elbow, h = arm.wrist
        let a = previous[s] ?? Q(locals[s])
        let b = previous[e] ?? Q(locals[e])
        let c = previous[h] ?? Q(locals[h])
        let from = a.act(arm.upper * arm.a + b.act(arm.lower * arm.b))
        let to = upper.act(arm.upper * arm.a + lower.act(arm.lower * arm.b))
        let travel = distance(from, to) / (2.15 * arm.scale)
        let swivel = max(angle(a, upper), angle(b, lower), angle(c, hand), angle(a * b * c, upper * lower * hand))
        let time = max(travel, swivel / 8)
        // A common response in seconds makes tiny alternating input errors
        // decay without weakening a held target or penalizing short frames.
        let blend = 1 - exp(-34 * dt)
        let settled: Float = release ? min(0.005, dt * 0.4) : 0.00065
        let t: Float = time < settled ? 1 : min(blend, dt / time)
        for (i, before, after) in [(s, a, upper), (e, b, lower), (h, c, hand)] {
            if release && t == 1 { previous[i] = nil }
            else { store(i, simd_slerp(before, after, t), &locals) }
        }
    }

    private func angle(_ a: Q, _ b: Q) -> Float {
        2 * acos(min(1, abs(simd_dot(a.vector, b.vector))))
    }

    private func add(_ name: String, _ angles: V, _ dt: Float, _ locals: inout [M]) {
        guard let i = index[name], angles != .zero || previous[i] != nil else { return }
        let turn = Q(angle: angles.y * degree, axis: [0, 1, 0])
            * Q(angle: angles.x * degree, axis: [1, 0, 0])
            * Q(angle: angles.z * degree, axis: [0, 0, 1])
        write(i, Q(locals[i]) * turn, angles == .zero ? 0 : 1, dt, &locals)
    }

    private func write(_ i: Int, _ target: Q, _ weight: Float, _ dt: Float, _ locals: inout [M]) {
        let original = Q(locals[i])
        let next = simd_slerp(original, target, weight)
        let last = previous[i] ?? original
        let delta = angle(last, next)
        let limit = dt * 6
        if weight > 0 || delta > min(0.018, limit * 0.25) {
            let blend: Float = delta < 0.004 ? 1 : min(1 - exp(-32 * dt), limit / delta)
            store(i, simd_slerp(last, next, blend), &locals)
        } else { previous[i] = nil }
    }

    private func store(_ i: Int, _ q: Q, _ locals: inout [M]) {
        previous[i] = q
        settling = true
        let anchor = point(locals[i], rest[i])
        locals[i] = M(q)
        locals[i].columns.3 = SIMD4(anchor - q.act(rest[i]), 1)
    }

    private func relative(_ child: Int, to ancestor: Int, _ locals: [M]) -> M {
        var result = matrix_identity_float4x4, i = child
        while i >= 0 && i != ancestor {
            result = locals[i] * result
            i = parents[i]
        }
        return result
    }

    private func point(_ m: M, _ p: V) -> V { (m * SIMD4(p, 1)).xyzIK }

    private func unit(_ direction: V, _ fallback: V) -> V {
        length_squared(direction) > 1e-9 ? normalize(direction) : fallback
    }

    private func frame(_ x: V, _ guide: V) -> Q {
        let ref: V = abs(x.y) < 0.9 ? [0, 1, 0] : [0, 0, 1]
        let z = unit(cross(x, guide), normalize(cross(x, ref)))
        return Q(simd_float3x3(columns: (x, cross(z, x), z)))
    }

    private func limited(_ q: Q, _ degrees: Float) -> Q {
        let short = Q(vector: q.real < 0 ? -q.vector : q.vector)
        return short.angle > degrees * degree ? Q(angle: degrees * degree, axis: short.axis) : short
    }

    private func ramp(_ t: Float, _ a: Float, _ b: Float) -> Float {
        let u = min(1, max(0, (t - a) / (b - a)))
        return u * u * (3 - 2 * u)
    }

    private func pulse(_ t: Float, _ a: Float, _ b: Float, _ c: Float) -> Float {
        ramp(t, a, b) * (1 - ramp(t, b, c))
    }
}

private extension SIMD4 where Scalar == Float {
    var xyzIK: SIMD3<Float> { SIMD3(x, y, z) }
}
