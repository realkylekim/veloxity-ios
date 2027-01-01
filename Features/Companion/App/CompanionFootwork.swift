import Foundation
import simd

/// Bind-space distances are metres, +Y up, +Z toward the viewer. Foot targets
/// live in the floor frame, never in the breathing or swaying pelvis frame.
@MainActor final class CompanionFootwork {
    private typealias V = SIMD3<Float>
    private typealias Q = simd_quatf
    private typealias M = simd_float4x4

    private struct Leg {
        let upper, lower, ankle: Int
        let helper: Int?
        let side: Float
        let thigh, shin: V
        let a, b: Float
        let toe, heel: V

        init?(side: Float, hip: Int, index: [String:Int], rest: [V], parents: [Int]) {
            let prefix = side > 0 ? "L_" : "R_"
            guard let u = index[prefix + "Thigh"], let l = index[prefix + "Calf"],
                  let f = index[prefix + "Foot"], parents[f] == l, parents[l] == u,
                  parents[u] == hip || (parents[u] == index["Pelvis"] && parents[u] >= 0 && parents[parents[u]] == hip)
            else { return nil }
            upper = u
            lower = l
            ankle = f
            self.side = side
            helper = index[prefix + "KneeShareBone"]
            thigh = rest[l] - rest[u]
            shin = rest[f] - rest[l]
            a = length(thigh)
            b = length(shin)
            guard a > 0.01, b > 0.01 else { return nil }
            // PMX bakes toes into the shoe. Use its forward contact instead of
            // rotating the sole through the floor around the ankle.
            let sole = -max(rest[f].y, 0.03)
            let front = index[prefix + "ToeBase"].map { rest[$0].z - rest[f].z }
            toe = [0, sole, max(0.04, front ?? (a + b) * 0.178)]
            heel = [0, sole, -(a + b) * 0.034]
        }
    }

    private struct Sole {
        var offset = V.zero
        var yaw: Float = 0
        var pitch: Float = 0

        func mixed(_ other: Sole, _ t: Float) -> Sole {
            Sole(offset: offset + (other.offset - offset) * t,
                 yaw: yaw + deltaAngle(other.yaw - yaw) * t, pitch: pitch + (other.pitch - pitch) * t)
        }
    }

    private struct Pose {
        var pelvis = V.zero
        var hips = V.zero    // pitch, yaw, roll in degrees
        var spine = V.zero
        var left = Sole()
        var right = Sole()

        subscript(_ sign: Float) -> Sole {
            get { sign > 0 ? left : right }
            set { if sign > 0 { left = newValue } else { right = newValue } }
        }

        func mixed(_ b: Pose, _ t: Float) -> Pose {
            var rotation = b.hips - hips
            rotation.y = deltaAngle(rotation.y)
            return Pose(pelvis: pelvis + (b.pelvis - pelvis) * t, hips: hips + rotation * t,
                        spine: spine + (b.spine - spine) * t,
                        left: left.mixed(b.left, t), right: right.mixed(b.right, t))
        }
    }

    private struct Plant {
        var last: V?
        var anchor = V.zero
        var orientation = Q(real: 1, imag: .zero)
        var locked = false
        var weight: Float = 0
        var position = V.zero
        var angle = Q(real: 1, imag: .zero)
    }
    private var balanceOffset = V.zero
    private var balanceVelocity = V.zero
    private var supportLoad: Float = 0
    private(set) var supportLeg: Float = 0

    // Project the neural proposal into the two-shoe footprint BEFORE
    // integrating. A late window can change stage origin by many strides.
    // Never filter the authored step itself or the final ankle targets.
    private func balance(_ proposal: V, performance: Float, travelling: Bool) -> V {
        let lateral = min(0.043 * scale, max(0.021 * scale, stance * 0.68))
        let radius = V(lateral * (0.52 + 0.48 * performance),
                       scale * (0.005 + 0.009 * performance),
                       scale * (0.011 + 0.009 * performance))
        let d = proposal / radius
        let target = travelling ? V.zero : V(tanh(d.x), tanh(d.y), tanh(d.z)) * radius
        let rate: Float = travelling ? 17 : 10 + 4 * performance
        let error = balanceOffset - target
        let h = (balanceVelocity + rate * error) * step
        let decay = exp(-rate * step)
        balanceOffset = target + (error + h) * decay
        balanceVelocity = (balanceVelocity - rate * h) * decay
        return balanceOffset
    }

    private func support(_ pelvis: V, pose: Pose) {
        let l = target(legs[0], pose.left).position
        let r = target(legs[1], pose.right).position
        let axis = (l - r) * V(1,0,1)
        let loading = 2 * dot(pelvis - (l+r)*0.5,axis) / max(0.001,length_squared(axis))
        let bias = contact.x - contact.y
        let load = min(1,max(-1, loading * (1 - abs(bias)) + bias))
        supportLoad += (load - supportLoad) * (1 - exp(-step * 14))
        if abs(bias) > 0.85 { supportLeg = bias > 0 ? 1 : -1 }
        else if contact.max() < 0.1 || abs(supportLoad) < 0.08 { supportLeg = 0 }
        else if abs(supportLoad) > 0.22 { supportLeg = supportLoad > 0 ? 1 : -1 }
    }

    private var plants = [Plant(), Plant()]
    private var generatedActive = false
    private var generatedRoot: M?
    private let parents: [Int]
    private let hip: Int?
    private let centre: V
    private let spine: [(Int, Float)]
    private let rest: [V]
    private let legs: [Leg]
    private let scale: Float
    private let stance: Float
    private var current = Pose()
    private var outgoing = Pose()
    private var transition: Float = 1
    private var recoveryDuration: Float = 0.24
    private var lastAction: MotionAction?
    private var lastSide: Float = 0
    private var lastProgress: Float = 0
    private var entryProgress: Float = 0
    private var lastSample: MotionStroke?
    private var poleOffset = [V.zero, V.zero]
    private var step: Float = 0
    private var strideGain: Float = 0
    private var core = V.zero
    private var coreHips = V.zero
    private var coreOffset = V.zero
    private(set) var contact = SIMD2<Float>(repeating: 1)
    private(set) var reachError: Float = 0
    var supportsLegs: Bool { legs.count == 2 }
    var hasAuthoredStride: Bool { lastAction != nil || transition < 1 }

    init(index: [String:Int], rest: [SIMD3<Float>], parents: [Int]) {
        self.rest = rest
        self.parents = parents
        hip = index["Hip"]
        centre = index["Hip"].map { rest[$0] } ?? .zero
        let segments = ["Waist","Spine01","Spine02"].compactMap { index[$0] }
        spine = segments.map { ($0, 1 / Float(segments.count)) }
        if let hip,
           let left = Leg(side: 1, hip: hip, index: index, rest: rest, parents: parents),
           let right = Leg(side: -1, hip: hip, index: index, rest: rest, parents: parents) {
            legs = [left, right]
            scale = (left.a + left.b + right.a + right.b) / 1.64
            stance = abs(rest[left.ankle].x - rest[right.ankle].x) * 0.5
        } else {
            legs = []
            scale = 1
            stance = 0
        }
    }

    /// Standalone path for look-ahead goals and rigs running without a model.
    func apply(_ strokes: [MotionStroke], dt: Float, locals: inout [simd_float4x4]) {
        prepare(strokes, dt: dt, locals: &locals)
        resolve(nil, locals: &locals)
    }

    /// Evaluate the intent once. The hip in this palette is the unconstrained
    /// target for neural integration. The legs have not been posed yet.
    func prepare(_ strokes: [MotionStroke], dt: Float, locals: inout [simd_float4x4]) {
        let d = dt.isFinite ? min(0.1, max(0, dt)) : 0
        step = d
        var drive: MotionStroke?
        var overlay = Pose()
        reachError = 0
        contact = [1,1]
        for s in strokes where !s.settleSupport && s.progress.isFinite && s.weight.isFinite && s.side.isFinite {
            let sign: Float = s.side >= 0 ? 1 : -1
            let gain = min(1, max(0, s.weight))
            switch s.action {
            case .twist:
                overlay.hips.y += 4 * sign * gain
                overlay.spine += V(0, 19 * sign, -2 * sign) * gain
            case .hipTurn:
                overlay.hips += V(0, 11 * sign, -2 * sign) * gain
                overlay.pelvis.x += 0.019 * sign * gain
                overlay.spine.y -= 6 * sign * gain
            case .bow:
                overlay.pelvis += V(0, -0.018, -0.056) * gain
                overlay.spine.x += 32 * gain
            case .shiftWeight, .crossLegs, .singleLeg, .alternate, .bendKnees, .tiptoe,
                 .toeTap, .heelLift, .stomp, .stepForward, .stepBack, .sidestep, .pace,
                 .turnStep, .spin, .squat, .rise, .jump, .dance, .shyTurn, .approach, .retreat, .turn:
                if drive == nil || s.weight > (drive?.weight ?? 0) { drive = s }
            default: break
            }
        }

        // An interruption can cancel preparation, but it cannot stop a body
        // in mid-air. Keep the launch, ballistic and absorption phases intact.
        if lastAction == .jump, lastProgress >= 0.32, lastProgress < 0.78,
           drive?.action != .jump || (drive?.progress ?? 0) < lastProgress {
            drive = MotionStroke(action: .jump, progress: lastProgress + d / MotionAction.jump.seconds,
                                 weight: strideGain, side: lastSide)
        }
        if d == 0, let lastSample { drive = lastSample }
        lastSample = drive

        // The spine can still express intent if a rig lacks a functional leg chain.
        let follow = 1 - exp(-19 * d)
        core += (overlay.spine - core) * follow
        coreHips += (overlay.hips - coreHips) * follow
        coreOffset += (overlay.pelvis - coreOffset) * follow
        let restarted = drive.map { $0.side != lastSide || $0.progress < lastProgress } ?? false
        if drive?.action != lastAction || restarted {
            // A cut (barge-in, cancellation, change of lead) starts at the last
            // solved targets. Blend effectors, never interpolated joint matrices.
            outgoing = current
            let travel = max(length(current.left.offset), length(current.right.offset))
            let distance = max(travel, length(current.pelvis))
            recoveryDuration = 0.24 + 0.34 * ramp(distance, 0.034 * scale, 0.23 * scale)
            transition = lastAction == nil && transition >= 1 ? 1 : 0
            entryProgress = 0
            if let drive, transition == 0, drive.action != .spin, drive.action != .jump {
                // A queued step can already be at its planted phase when a
                // jump lands. Re-time the incoming stride from its own start
                // instead of blending directly to a displaced, planted shoe.
                let settle = travel > 0.003 ? 0.64 * recoveryDuration / drive.action.seconds : 0
                entryProgress = min(0.55, max(0, drive.progress) + settle)
            }
            strideGain = 0
        }
        lastAction = drive?.action
        lastProgress = drive?.progress ?? 0
        lastSide = drive?.side ?? 0
        transition = min(1, transition + d / recoveryDuration)
        var goal = Pose()
        if let drive, !legs.isEmpty {
            // Once the swing commits, do not let an intensity fade move a
            // planted foot. Its authored return swing carries it back instead.
            strideGain = max(strideGain, min(1, max(0, drive.weight)))
            let u = (drive.progress - entryProgress) / (1 - entryProgress)
            goal = trajectory(drive.action, min(1, max(0, u)), drive.side >= 0 ? 1 : -1)
        }
        current = transition >= 1 ? goal : recover(goal)
        let trunk = current.spine + core
        for (joint, amount) in spine {
            locals[joint] *= about(rest[joint], rotation(trunk * amount))
        }
        guard let hip, supportsLegs else { return }
        let base = locals[hip]
        let point = base * SIMD4(centre, 1)
        let delta = current.pelvis + coreOffset * scale
        let direction = rotation(current.hips + coreHips) * Q(base)
        locals[hip] = about(centre, direction)
        locals[hip].columns.3 += SIMD4(V(point.x, point.y, point.z) - centre + delta, 0)
    }

    // MARK: Effector space

    /// On interruption a shoe already planted away from home must be picked
    /// up again. Recover the free foot first, transferring weight before the
    /// second foot releases. Never slide two flat soles back to centre.
    private func recover(_ goal: Pose) -> Pose {
        var pose = outgoing.mixed(goal, smooth(transition))
        let left = outgoing.left.offset, right = outgoing.right.offset
        let lead: Float
        if abs(left.y - right.y) > 0.001 {
            lead = left.y > right.y ? 1 : -1
        } else if min(length(left), length(right)) < 0.005 {
            lead = length(left) > length(right) ? 1 : -1
        } else {
            // On a lateral recovery the inside shoe must move first. Moving
            // the outside shoe directly back would cross through its support.
            lead = left.x + right.x > 0 ? -1 : 1
        }
        let release = ramp(transition, 0.27, 0.73)
        let transfer = (release - smooth(transition)) * (goal.pelvis - outgoing.pelvis)
        pose.pelvis += transfer * V(1, 0, 1)
        for leg in legs {
            let a = outgoing[leg.side]
            let b = goal[leg.side]
            let planar = a.offset * V(1, 0, 1)
            let travel = length(planar) + 0.002 * abs(deltaAngle(a.yaw))
            guard travel > 0.0001 else { continue }
            // Recovery timing is determined at the cut. Reclassifying the
            // limb on the incoming gait's first airborne sample causes a snap.
            let other = outgoing[-leg.side]
            let both = length(other.offset) > 0.005 || abs(deltaAngle(other.yaw)) > 1
            let t = !both ? smooth(transition) : leg.side == lead
                ? ramp(transition, 0, 0.5) : ramp(transition, 0.5, 1)
            var sole = a.mixed(b, t)
            let lift = max(0, min(0.034 * scale, 0.32 * travel) - max(a.offset.y, b.offset.y))
            sole.offset.y += 4 * t * (1 - t) * lift
            pose[leg.side] = sole
        }
        return pose
    }

    private func trajectory(_ action: MotionAction, _ u: Float, _ s: Float) -> Pose {
        let gain = strideGain
        let size = scale * gain
        let load = window(u, 0, 0.22, 0.74, 1)
        let amplitude = gain * load
        let shift = (stance + 0.013 * scale) * amplitude
        var p = Pose()
        switch action {
        case .shiftWeight, .singleLeg, .alternate:
            var support = s
            if action == .alternate { support *= 1 - 2 * ramp(u, 0.34, 0.65) }
            let lateral: Float = action == .singleLeg ? 1.05 : 0.77
            p.pelvis.x = lateral * support * shift
            p.hips = V(0, -3.4, 2.6) * (support * amplitude)
            p.spine = V(0, 2.8, -2) * (support * amplitude)
            if action == .singleLeg {
                let free = window(u, 0.18, 0.39, 0.67, 0.85)
                p[-s].offset = V(-s * 0.024, 0.052, -0.083) * (size * free)
                p[-s].pitch = 17 * free * gain
            }
        case .tiptoe, .heelLift, .toeTap:
            let lift = window(u, 0.15, 0.42, 0.58, 0.88)
            if action == .tiptoe {
                p.left.pitch = 20 * lift * gain
                p.right.pitch = p.left.pitch
                p.pelvis = V(0, 0.044 * lift, 0.047 * load) * size
                p.spine.x = -2 * amplitude
            } else {
                p.pelvis.x = -s * shift * 0.74
                p[s].pitch = action == .heelLift ? 19 * lift * gain : -12 * gain * window(u, 0.19, 0.36, 0.42, 0.56)
                p.hips.z = -s * amplitude * 1.7
            }
        case .bendKnees, .squat, .rise:
            let depth: Float
            switch action {
            case .squat: depth = 0.245 * window(u, 0.04, 0.43, 0.62, 0.96)
            case .rise: depth = 0.089 * window(u, 0, 0.23, 0.28, 0.72) - 0.003 * window(u, 0.6, 0.74, 0.76, 1)
            default: depth = 0.056 * window(u, 0.06, 0.42, 0.52, 0.92)
            }
            p.pelvis = V(0, -depth, -depth * 0.61) * size
            p.spine.x = depth * 79 * gain
        case .stomp:
            let lift = window(u, 0.18, 0.43, 0.46, 0.61)
            let impact = window(u, 0.56, 0.66, 0.67, 0.91)
            p[s].offset = V(s * 0.012, 0.091, 0.033) * (size * lift)
            p.pelvis = V(-s * shift * (1 - ramp(u, 0.48, 0.73)), -0.033 * impact * size, 0)
            p.spine.x = (3 * lift + 5 * impact) * gain
        case .jump:
            let prep = arc(u, 0, 0.22, 0.22, 0.38)
            let land = arc(u, 0.66, 0.785, 0.785, 1)
            let f = min(1, max(0, (u - 0.38) / 0.28))
            let flight = 4 * f * (1 - f)
            // Shoe clearance cannot follow the airborne root parabola
            // directly. It must leave and meet the floor at zero velocity.
            let toe = arc(u, 0.26, 0.425, 0.62, 0.775)
            let rise = min(1, max(0, (u - 0.35) / 0.34))
            let legLift = 16 * rise * rise * (1 - rise) * (1 - rise)
            let crouch = 0.097 * prep + 0.068 * land
            // The contact sections are Hermite curves matching both height
            // and vertical velocity of the parabola at lift-off and landing.
            let speed: Float = 4 * 0.106 / 0.28
            let height: Float
            if u < 0.22 { height = -crouch }
            else if u < 0.38 {
                let t = (u - 0.22) / 0.16
                height = -0.097 + 0.118 * smooth(t) - speed * 0.16 * t * t * (1 - t)
            } else if u <= 0.66 { height = 0.021 + 0.106 * flight }
            else if u < 0.785 {
                let t = (u - 0.66) / 0.125
                height = 0.021 - 0.089 * smooth(t) - speed * 0.125 * t * (1 - t) * (1 - t)
            } else { height = -crouch }
            p.pelvis = V(0, height, -0.51 * crouch) * size
            p.left.offset = V(0, 0.12, -0.043 * legLift) * (size * legLift)
            p.right.offset = p.left.offset
            p.left.pitch = (19 - 9 * arc(u, 0.39, 0.52, 0.52, 0.65)) * toe * gain
            p.right.pitch = p.left.pitch
            p.spine.x = (91 * crouch - 3 * flight) * gain
        case .turn:
            p.pelvis.x = 0.53 * s * shift
            p.hips.y = s * 18 * amplitude
            p.spine.y = s * 14 * amplitude
        case .spin:
            let support = s > 0 ? legs[1] : legs[0]
            let pivot = rest[support.ankle] + support.toe
            let angle = s * 360 * ramp(u, 0.2, 0.785)
            let yaw = rotation([0, angle, 0])
            let free = window(u, 0.12, 0.25, 0.74, 0.88)
            let balance = window(u, 0, 0.2, 0.78, 1)
            let radius = centre - pivot
            let overToe = V(-radius.x, 0.028, -radius.z) * balance
            p.pelvis = yaw.act(radius + overToe) - radius
            p.hips.y = angle
            for leg in legs {
                let arm = rest[leg.ankle] - pivot
                let lift = V(s * 0.023, 0.095, -0.074) * (leg.side == s ? free * scale : 0)
                p[leg.side] = Sole(offset: yaw.act(arm + lift) - arm, yaw: angle, pitch: free * 17)
            }
            p.spine.y = s * (9 * window(u, 0.02, 0.15, 0.2, 0.37) - 7 * window(u, 0.66, 0.75, 0.79, 0.94))
        default:
            p = steps(action, u, s, size)
        }
        return p
    }

    private func steps(_ action: MotionAction, _ u: Float, _ s: Float, _ size: Float) -> Pose {
        var travel = V.zero
        var angle: Float = 0
        var follow = true
        var height: Float = 0.053
        switch action {
        case .stepForward: travel.z = 0.2; follow = false
        case .stepBack: travel.z = -0.16; follow = false
        case .approach: travel.z = 0.21
        case .retreat: travel.z = -0.185
        case .sidestep: travel.x = 0.156 * s
        case .pace: travel = [0.164 * s, 0, 0.061]
        case .dance: travel = [0.155 * s, 0, 0.086]; height = 0.076
        case .crossLegs: travel = [-s * (stance / scale * 2 + 0.021), 0, 0.169]; follow = false; height = 0.075
        case .turnStep: angle = 49 * s * strideGain
        case .shyTurn: angle = 86 * s * strideGain
        default: return Pose()
        }

        let lead = follow ? arc(u, 0.095, 0.276, 0.725, 0.906) : arc(u, 0.13, 0.38, 0.62, 0.87)
        let trailing = follow ? arc(u, 0.307, 0.473, 0.527, 0.693) : 0
        // Transfer over the next support during double contact. A small
        // lateral lead unloads the free leg before its heel leaves the floor.
        let shift = follow ? window(u, 0.18, 0.403, 0.597, 0.82) : window(u, 0.2, 0.486, 0.514, 0.8) * 0.48
        let swing = 4 * lead * (1 - lead)
        let chase = 4 * trailing * (1 - trailing)
        var p = Pose()
        let midpoint = (rest[legs[0].ankle] + rest[legs[1].ankle]) * 0.5
        let yaw = rotation([0, angle, 0])
        let spread = max(0, 0.054 * scale - stance) * ramp(abs(angle), 15, 78)
        for leg in legs {
            let t = leg.side == s ? lead : trailing
            let stride = rest[leg.ankle] - midpoint
            let widened = stride + V(leg.side * spread, 0, 0)
            var offset = (yaw.act(widened) - stride + travel * size) * t
            if action == .crossLegs {
                // Clear the planted shoe in front before crossing the ankle.
                offset.x = travel.x * size * ramp(t, 0.3, 1)
                offset.z = travel.z * size * ramp(t, 0, 0.64)
            }
            offset.y = 4 * t * (1 - t) * size * height
            p[leg.side] = Sole(offset: offset, yaw: angle * t, pitch: 6 * strideGain * 4 * t * (1 - t))
        }
        let body = centre - midpoint
        let supportWeight: Float
        if follow {
            let first = window(u, 0, 0.13, 0.205, 0.322) + window(u, 0.678, 0.795, 0.87, 1)
            let second = window(u, 0.26, 0.37, 0.63, 0.74)
            supportWeight = second - first
        } else {
            supportWeight = -window(u, 0, 0.15, 0.29, 0.47) - window(u, 0.53, 0.71, 0.85, 1)
        }
        let support = V(supportWeight * s * (stance + spread * shift) * 0.85 * strideGain, 0, 0)
        let turn = angle * (lead + trailing) * 0.5
        p.pelvis = rotation([0, turn, 0]).act(body + support) - body + travel * (size * shift)
        p.pelvis.y -= (swing + chase) * 0.012 * size
        p.hips.y = turn + 3 * s * (swing - chase) * strideGain
        p.spine.y = -4 * s * (swing - chase) * strideGain
        if action == .dance {
            let beat = (swing - chase) * s * strideGain
            p.spine.z = 7 * beat
            p.hips.z = -4 * beat
            p.pelvis.y -= 0.032 * (swing + chase) * size
        } else if action == .shyTurn {
            p.spine.x = 6 * shift * strideGain
            p.spine.y = -15 * s * shift * strideGain
        } else if action == .approach { p.spine.x = 5 * shift * strideGain }
        return p
    }

    // MARK: Two-bone inverse kinematics

    /// OpenANI supplies complete leg rotations. Lock only slow contacts and
    /// correct actual sole-floor penetrations. An airborne leg keeps the
    /// model's original local transforms, including its twist.
    func resolveGenerated(dt: Float, standing: Bool = false, locals: inout [simd_float4x4]) {
        guard let hip, supportsLegs, locals.count == rest.count else { return }
        let elapsed = dt.isFinite ? max(0, min(dt, 0.1)) : 0
        if !generatedActive || !dt.isFinite || dt > 0.125 {
            plants = [Plant(), Plant()]
            generatedActive = true
        }
        func point(_ m: M, _ p: V) -> V {
            let v = m * SIMD4(p, 1)
            return V(v.x, v.y, v.z)
        }
        // A CC rig can carry an intermediate Pelvis between Hip and Thigh.
        func parentPose(_ leg: Leg, _ locals: [M]) -> M {
            let p = parents[leg.upper]
            return p == hip ? locals[hip] : locals[hip] * locals[p]
        }
        var lowerRoot: Float = 0
        for (i, leg) in legs.enumerated() {
            let parent = parentPose(leg, locals)
            let pose = parent * locals[leg.upper] * locals[leg.lower] * locals[leg.ankle]
            let p = point(pose, rest[leg.ankle])
            let orientation = simd_normalize(Q(pose))
            var plant = plants[i]
            let speed = elapsed > 0 ? distance(p, plant.last ?? p) / elapsed : 0
            let clearance = p.y + min(orientation.act(leg.toe).y, orientation.act(leg.heel).y)
            if standing {
                // Preserve the solved support in world space. Never re-lock to
                // the moving ankle on each quiet sample or across a new window.
                if !plant.locked {
                    plant.anchor = plant.last == nil ? target(leg, Sole()).position : plant.position
                    plant.orientation = plant.last == nil ? Q(real: 1, imag: .zero) : plant.angle
                    plant.anchor.y = -min(plant.orientation.act(leg.toe).y, plant.orientation.act(leg.heel).y)
                    plant.locked = true
                    if plant.last == nil { plant.weight = 1 }
                }
            } else if plant.locked {
                if clearance > 0.025 * scale || speed > 0.32 * scale ||
                    distance(p, plant.anchor) > 0.083 * scale ||
                    abs(dot(orientation.vector, plant.orientation.vector)) < 0.976 {
                    plant.locked = false
                }
            } else if clearance < 0.009 * scale && speed < 0.105 * scale && plant.weight < 0.01 {
                plant.anchor = p - V(0,clearance,0)
                plant.orientation = orientation
                plant.locked = true
                if plant.last == nil { plant.weight = 1 }
            }
            plant.last = p
            plant.weight = plant.locked ? min(1, plant.weight + 18 * elapsed) : max(0, plant.weight - 14 * elapsed)
            let blend = smooth(plant.weight)
            contact[i] = blend
            let q = simd_slerp(orientation, plant.orientation, blend)
            var target = p + (plant.anchor - p) * blend
            target.y = max(target.y, -min(q.act(leg.toe).y, q.act(leg.heel).y))
            plant.position = target
            plant.angle = q
            plants[i] = plant
            if blend > 0 {
                let d = point(parent, rest[leg.upper]) - target
                let reach = (leg.a + leg.b) * 0.99995
                let height = sqrt(max(0, reach * reach - d.x * d.x - d.z * d.z))
                lowerRoot = max(lowerRoot, min(0.045 * scale, d.y - height))
            }
        }
        locals[hip].columns.3.y -= lowerRoot
        generatedRoot = locals[hip]
        for (i, leg) in legs.enumerated() {
            let target = plants[i].position
            let orientation = plants[i].angle
            let parent = parentPose(leg, locals)
            let thigh = parent * locals[leg.upper]
            let shin = thigh * locals[leg.lower]
            let start = point(parent, rest[leg.upper])
            let oldKnee = point(thigh, rest[leg.lower])
            let oldFoot = point(shin, rest[leg.ankle])
            if contact[i] == 0 && distance_squared(target, oldFoot) < 1e-12 { continue }
            let delta = target - start
            let len = length(delta)
            guard len > 1e-5 else { continue }
            let dir = delta / len
            let reach = max(abs(leg.a - leg.b) + 1e-5, min(len, leg.a + leg.b - 1e-5))
            reachError = max(reachError, abs(len - reach))
            plants[i].position = start + reach * dir
            let along = (leg.a * leg.a - leg.b * leg.b + reach * reach) / (2 * reach)
            let bend = oldKnee - start
            let hint = bend - dir * dot(bend,dir)
            let front = Q(parent).act([leg.side * 0.1, 0, 1])
            var pole = front - dir * dot(front,dir)
            if length_squared(pole) < 1e-8 { pole = cross(dir, abs(dir.y) > 0.9 ? [1,0,0] : [0,1,0]) }
            pole = normalize(pole)
            // Preserve model knee direction except near a straight leg,
            // where the bend plane is numerically underdetermined.
            if length_squared(hint) > 1e-8 && dot(hint,pole) > 0 {
                let weight = ramp(length(hint), 0.004 * scale, 0.028 * scale)
                pole = normalize(pole * (1-weight) + normalize(hint) * weight)
            }
            let knee = dir * along + pole * sqrt(max(0, leg.a * leg.a - along * along))
            let a = Q(from: normalize(bend), to: normalize(knee)) * Q(thigh)
            let b = Q(from: normalize(oldFoot - oldKnee), to: normalize(dir * reach - knee)) * Q(shin)
            locals[leg.upper] = about(rest[leg.upper], Q(parent).inverse * a)
            locals[leg.lower] = about(rest[leg.lower], a.inverse * b)
            locals[leg.ankle] = about(rest[leg.ankle], b.inverse * orientation)
            if let helper = leg.helper {
                locals[helper] = about(rest[helper], simd_slerp(Q(real: 1, imag: .zero), b.inverse * a, 0.5))
            }
        }
    }

    /// One projection for every displayed frame, including idle. A model
    /// supplies a root residual and optional pole directions, never a second
    /// set of leg transforms. The same solver owns the stance through gaps.
    func resolve(_ prediction: CompanionSOMA.Frame?, generated: Bool = false,
                 root: SIMD3<Float>? = nil, performance: Float = 0, locals: inout [simd_float4x4]) {
        guard let hip, supportsLegs else { return }
        if generatedActive {
            // Transfer the *solved* ankles to the authored recovery path,
            // including an in-flight shoe when a stream ends mid-stride.
            generatedActive = false
            outgoing = Pose()
            var travel: Float = 0
            for (i, leg) in legs.enumerated() {
                let facing = plants[i].angle.act([0,0,1])
                let yaw = atan2(facing.x, facing.z) * (180 / Float.pi)
                let pitch = -asin(min(1, max(-1, facing.y))) * (180 / Float.pi)
                var sole = Sole(yaw: yaw, pitch: pitch)
                sole.offset = plants[i].position - target(leg, sole).position
                sole.offset.y = max(0, sole.offset.y)
                outgoing[leg.side] = sole
                travel = max(travel, length(sole.offset))
            }
            recoveryDuration = 0.18 + 0.34 * ramp(travel, 0.014 * scale, 0.23 * scale)
            transition = min(1, step / recoveryDuration)
            current = recover(current)
        }
        if let root = generatedRoot {
            if transition < 1 {
                let progress = smooth(transition)
                let goal = locals[hip]
                let a = root * SIMD4(centre,1), b = goal * SIMD4(centre,1)
                let p = a + (b - a) * progress
                let q = simd_slerp(Q(root), Q(goal), progress)
                locals[hip] = about(centre, q)
                locals[hip].columns.3 += SIMD4(V(p.x,p.y,p.z) - centre,0)
                generatedRoot = locals[hip]
            } else { generatedRoot = nil }
        }
        let valid = prediction.flatMap { frame -> CompanionSOMA.Frame? in
            guard frame.rotations.count == rest.count, length(frame.offset) < 0.25 else { return nil }
            return frame
        }
        var pose = current
        pose.hips += coreHips
        pose.pelvis += coreOffset * scale
        let base = locals[hip]
        let hips = Q(base)
        let origin = rest[hip]
        let point = base * SIMD4(origin, 1)
        let residual = valid?.offset ?? .zero
        var pelvis = V(point.x, point.y, point.z)
        if let root {
            // A planted rest has no travel command. Let the residual spring
            // settle without feeding unvoiced root drift back into the IK.
            pelvis += balance((generated ? root : residual) * performance, performance: performance, travelling: hasAuthoredStride)
        } else { pelvis += residual }
        let hints = valid.flatMap { frame -> CompanionSOMA.Frame? in
            // Empty predictions carry identity rotations for both thighs.
            legs.contains { length_squared(frame.rotations[$0.upper].imag) > 1e-10 } ? frame : nil
        }
        let reach = max(length(pose.left.offset - pose.pelvis), length(pose.right.offset - pose.pelvis))
        let slack = ramp(reach, 0.008 * scale, 0.105 * scale)
        // Lower a shared root first, so neither support knee hyperextends.
        for leg in legs {
            let ankle = target(leg, pose[leg.side]).position
            let hipToUpper = hips.act(rest[leg.upper] - origin)
            let d = ankle - pelvis - hipToUpper
            // Ease into extension with enough reserve for foot lift to begin
            // without a square-root velocity spike at a straight knee.
            let maxReach = (leg.a + leg.b) * (0.9985 - 0.0067 * slack)
            let height = sqrt(max(0, maxReach * maxReach - d.x * d.x - d.z * d.z))
            let limit = ankle.y + height - hipToUpper.y
            // Preserve a small compliant range even at rest. A zero-width
            // limit there produces a kink when body weight changes sides.
            let width = (0.011 + 0.011 * slack) * scale
            let excess = max(0, width - abs(pelvis.y - limit))
            pelvis.y = min(pelvis.y, limit) - excess * excess / max(0.0001, 4 * width)
        }
        locals[hip] = about(origin, hips)
        locals[hip].columns.3 += SIMD4(pelvis - origin, 0)
        // Toe and heel have distinct pivots. A heel lift still carries load
        // through the toe. Only the authorized swing can clear both points.
        for (i, leg) in legs.enumerated() {
            let ankle = target(leg, pose[leg.side])
            let sole = min(ankle.orientation.act(leg.toe).y, ankle.orientation.act(leg.heel).y)
            let clearance = ankle.position.y + sole - (rest[leg.ankle].y + leg.toe.y)
            contact[i] = 1 - ramp(clearance, 0.0001, 0.012 * scale)
        }
        support(pelvis, pose: pose)
        for (i, leg) in legs.enumerated() {
            let foot = pose[leg.side]
            let ankle = target(leg, foot)
            let start = pelvis + hips.act(rest[leg.upper] - origin)
            let reach = ankle.position - start
            let distance = length(reach)
            guard distance > 0.0001 else { continue }
            let direction = reach / distance
            let d = max(abs(leg.a - leg.b) + 0.0001, min(distance, leg.a + leg.b - 0.00001))
            reachError = max(reachError, abs(distance - d))
            let yaw = pose.hips.y + deltaAngle(foot.yaw - pose.hips.y) * 0.47
            let axis = rotation([0, yaw, 0])
            let outward = 0.12 + 0.55 * ramp(-pose.pelvis.y, 0.06 * scale, 0.27 * scale)
            let forward = axis.act([leg.side * outward, 0, 1])
            var pole = forward - dot(forward, direction) * direction
            guard length_squared(pole) > 0.000001 else { continue }
            pole = normalize(pole)
            let candidate = generated ? Q(locals[leg.upper]) : hints?.rotations[leg.upper]
            let estimatedContact = generated ? contact[i] : hints?.contact[i] ?? 0
            if let candidate, estimatedContact.isFinite,
               abs(length_squared(candidate.vector) - 1) < 0.002 {
                let femur = (hips * candidate).act(leg.thigh / leg.a)
                let hint = femur - direction * dot(femur,direction)
                // Fade through the singularity and around perpendicular hints.
                // A hard sign test on the pole can flip the knee in one frame.
                var bias = V.zero
                if length_squared(hint) > 0.000001 {
                    let unit = normalize(hint)
                    let aligned = ramp(dot(unit, pole), 0, 0.75)
                    let planted = max(contact[i], min(1, max(0, estimatedContact)))
                    let confidence = ramp(length(hint), 0.04, 0.28) * (0.78 - 0.38 * planted)
                    let bearing = supportLeg == leg.side ? max(0, supportLoad * leg.side) : 0
                    bias = axis.inverse.act(unit - pole) * (confidence * aligned * (1 - 0.45 * bearing))
                }
                // Keep the motion memory in the heading frame. A fast turn
                // must not drag a previous world-space knee pole behind it.
                poleOffset[i] += (bias - poleOffset[i]) * (1 - exp(-22 * step))
            } else {
                poleOffset[i] *= exp(-12 * step)
            }
            let correction = axis.act(poleOffset[i])
            pole += correction - direction * dot(correction, direction)
            let along = (leg.a * leg.a - leg.b * leg.b + d * d) / (2 * d)
            let knee = direction * along + normalize(pole) * sqrt(max(0, leg.a * leg.a - along * along))
            // Keep axial twist through a turn even when a limb is vertical.
            let femur = Q(from: axis.act(leg.thigh / leg.a), to: normalize(knee)) * axis
            let tibia = Q(from: axis.act(leg.shin / leg.b), to: normalize(direction * d - knee)) * axis
            locals[leg.upper] = about(rest[leg.upper], hips.inverse * femur)
            locals[leg.lower] = about(rest[leg.lower], femur.inverse * tibia)
            locals[leg.ankle] = about(rest[leg.ankle], tibia.inverse * ankle.orientation)
            if let helper = leg.helper {
                locals[helper] = about(rest[helper], simd_slerp(Q(real: 1, imag: .zero), tibia.inverse * femur, 0.5))
            }
        }
    }

    private func target(_ leg: Leg, _ sole: Sole) -> (position: V, orientation: Q) {
        let yaw = rotation([0, sole.yaw, 0])
        let pitch = rotation([sole.pitch, 0, 0])
        let pivot = sole.pitch >= 0 ? leg.toe : leg.heel
        let position = rest[leg.ankle] + sole.offset + yaw.act(pivot - pitch.act(pivot))
        return (position, yaw * pitch)
    }
}

private func about(_ center: SIMD3<Float>, _ q: simd_quatf) -> simd_float4x4 {
    var matrix = simd_float4x4(q)
    matrix.columns.3 = SIMD4(center - q.act(center), 1)
    return matrix
}

private func rotation(_ degrees: SIMD3<Float>) -> simd_quatf {
    let r = degrees * (Float.pi / 180)
    return simd_quatf(angle: r.y, axis: [0,1,0]) * simd_quatf(angle: r.x, axis: [1,0,0])
        * simd_quatf(angle: r.z, axis: [0,0,1])
}

private func deltaAngle(_ degrees: Float) -> Float {
    degrees - 360 * (degrees / 360).rounded()
}

private func smooth(_ t: Float) -> Float {
    t * t * (3 - 2 * t)
}

private func ramp(_ t: Float, _ start: Float, _ end: Float) -> Float {
    smooth(min(1, max(0, (t - start) / (end - start))))
}

private func window(_ t: Float, _ a: Float, _ b: Float, _ c: Float, _ d: Float) -> Float {
    ramp(t, a, b) - ramp(t, c, d)
}

/// Quintic contact curve with zero velocity and acceleration at either end.
private func arc(_ t: Float, _ a: Float, _ b: Float, _ c: Float, _ d: Float) -> Float {
    func ease(_ x: Float) -> Float {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        return min(1, x * x * x * (10 + x * (-15 + 6 * x)))
    }
    return ease((t - a) / (b - a)) - ease((t - c) / (d - c))
}
