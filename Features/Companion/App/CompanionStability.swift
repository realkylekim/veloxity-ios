import simd

/// One writer between motion composition and FK. Bone matrices rotate around
/// bind-space pivots, not the origin. Ankle chains retain the foot solver's
/// exact solution, otherwise independent joint filters introduce foot slide.
struct CompanionStability {
    private typealias Q = simd_quatf
    private typealias V = SIMD3<Float>
    private typealias M = simd_float4x4
    private struct Limits {
        let speed, acceleration, jerk: Float  // radians per second, second², second³
        let frequency: Float
        var generatedOnly = false

        static func forJoint(_ name: String) -> Self? {
            let part = name.hasPrefix("L_") || name.hasPrefix("R_") ? String(name.dropFirst(2)) : name
            switch part {
            case "Hip":
                return Self(speed: 6, acceleration: 70, jerk: 5100, frequency: 40, generatedOnly: true)
            case "Thigh", "Calf", "Foot", "ToeBase":
                return Self(speed: 12, acceleration: 150, jerk: 11700, frequency: 55, generatedOnly: true)
            case "KneeShareBone", "BoneRoot":
                return nil
            case "Head", "NeckTwist01", "NeckTwist02":
                return Self(speed: 5.8, acceleration: 65, jerk: 4300, frequency: 37)
            case "Eye": return Self(speed: 9, acceleration: 230, jerk: 19000, frequency: 84)
            case "Waist", "Spine01", "Spine02", "Clavicle":
                return Self(speed: 4.5, acceleration: 54, jerk: 3500, frequency: 38)
            case "Upperarm", "Forearm":
                return Self(speed: 10.5, acceleration: 125, jerk: 9500, frequency: 51)
            case "Hand": return Self(speed: 12.5, acceleration: 158, jerk: 12500, frequency: 57)
            default:
                guard ["Thumb","Index","Mid","Ring","Pinky"].contains(where: part.hasPrefix) else { return nil }
                return Self(speed: 14, acceleration: 170, jerk: 14000, frequency: 62)
            }
        }
    }

    private struct Joint {
        let slot: Int
        let limit: Limits
        var pose = Q(real: 1, imag: .zero)
        var target = Q(real: 1, imag: .zero)
        var velocity = V.zero
        var acceleration = V.zero
        var offset = V.zero

        private func clipped(_ v: V, _ r: Float) -> V {
            let sq = length_squared(v)
            return sq > r*r ? v * (r / sqrt(sq)) : v
        }

        /// Angular derivatives live in the parent frame. Move along the
        /// short arc across +/-pi and integrate bounded corrections in small
        /// steps. A bad target brakes existing momentum without snapping.
        mutating func follow(_ desired: Q?, dt: Float, steps: Int) -> (Float, Float) {
            let h = dt / Float(steps)
            var goal = desired ?? pose
            if dot(goal.vector, target.vector) < 0 { goal = Q(vector: -goal.vector) }
            // A feasible sample passes through exactly. In particular an
            // idle sample never goes through a lag filter. Only out-of-bound
            // proposals need inertial recovery.
            var relative = goal * pose.inverse
            if relative.real < 0 { relative = Q(vector: -relative.vector) }
            let axisLength = length(relative.imag)
            let exact = relative.imag * (2 * atan2(axisLength, relative.real) / (max(1e-8, axisLength) * dt))
            let dv = (exact - velocity) / dt
            let jerk = length(dv - acceleration) / dt
            // A single feasible step can still arrive too fast to stay
            // on target. Rejoin only if the following sample could keep
            // the target's velocity within both derivative bounds.
            let motion = goal * target.inverse
            let size = length(motion.imag)
            let desiredVelocity = motion.imag * (2 * atan2(size, motion.real) / (max(1e-8, size) * dt))
            let braking = (desiredVelocity - exact) / dt
            if desired != nil && length(exact) <= limit.speed &&
                length(dv) <= limit.acceleration && jerk <= limit.jerk &&
                length(braking) <= limit.acceleration && length(braking - dv) <= limit.jerk * dt {
                velocity = exact
                acceleration = dv
                pose = goal
                target = goal
                return (length(exact), jerk)
            }
            let drive = min(1, size * (0.42 / dt))
            let rate = limit.frequency * (0.75 + 0.55 * drive)
            let denom = (1 + h * rate) * (1 + h * rate)
            var largestJerk: Float = 0
            for j in 1...steps {
                let aim = j == steps ? goal : simd_slerp(target, goal, Float(j) / Float(steps))
                var delta = aim * pose.inverse
                if delta.real < 0 { delta = Q(vector: -delta.vector) }
                let sine = length(delta.imag)
                let angle = sine < 0.0001 ? 2 * sine : 2 * atan2(sine, delta.real)
                let tangent = delta.imag * (angle / max(1e-8, sine))
                // Braking distance is bounded even if the incoming target
                // moves an entire range of motion in a single display tick.
                let safeSpeed = min(limit.speed, sqrt(1.35 * limit.acceleration * angle))
                let demand = desired == nil ? V.zero : clipped(tangent * (rate * 0.5), safeSpeed)
                let command = clipped((demand - velocity) * (2 * rate / denom), limit.acceleration)
                let change = clipped(command - acceleration, limit.jerk * h)
                largestJerk = max(largestJerk, length(change)/h)
                acceleration += change
                velocity = clipped(velocity + acceleration * h, limit.speed)
                let speed = length(velocity)
                if speed > 1e-6 {
                    pose = simd_normalize(Q(angle: speed*h, axis: velocity/speed) * pose)
                }
            }
            target = desired == nil ? pose : goal
            return (length(velocity), largestJerk)
        }
    }

    private let pivots: [V]
    private var joints: [Joint]
    private let spineSlots: [Int]
    private var previous: [M]
    private var primed = false
    private(set) var rejected = 0
    private(set) var speed: Float = 0
    private(set) var jerk: Float = 0

    init(index: [String: Int], rest: [SIMD3<Float>]) {
        pivots = rest
        previous = Array(repeating: matrix_identity_float4x4, count: rest.count)
        spineSlots = ["Waist", "Spine01", "Spine02"].compactMap { index[$0] }.filter { rest.indices.contains($0) }
        joints = index.compactMap { name, i in
            guard rest.indices.contains(i), let limits = Limits.forJoint(name) else { return nil }
            return Joint(slot: i, limit: limits)
        }
    }

    /// Reject scale, shear, reflections, non-finite translation and corrupt
    /// homogeneous rows before converting anything into a quaternion.
    private func rigid(_ m: M) -> Bool {
        let (a,b,c,d) = m.columns
        return abs(a.w) + abs(b.w) + abs(c.w) + abs(d.w-1) < 0.0001 &&
            length_squared(d) < 101 && abs(length_squared(a)-1) + abs(length_squared(b)-1) +
            abs(length_squared(c)-1) < 0.004 && abs(dot(a,b)) + abs(dot(a,c)) + abs(dot(b,c)) < 0.004 &&
            m.determinant > 0.995
    }

    mutating func accepts(_ matrices: [simd_float4x4]) -> Bool {
        guard matrices.count == pivots.count, matrices.allSatisfy(rigid) else {
            rejected += 1
            return false
        }
        // Reject kinematically invalid single-joint spine bends (> 42° local)
        // before they can ever reach GPU skinning.
        for slot in spineSlots {
            let q = Q(matrices[slot])
            if abs(q.real) < 0.933 { // cos(21°) => 42° total local rotation
                rejected += 1
                return false
            }
        }
        return true
    }

    mutating func advance(_ matrices: inout [simd_float4x4], dt: Float, generatedLegs: Bool = false) {
        speed = 0
        jerk = 0
        guard matrices.count == pivots.count else { matrices = previous; rejected += 1; return }
        if primed && (!dt.isFinite || dt <= 0) { matrices = previous; return }
        let elapsed = dt.isFinite ? max(0, min(dt, 0.1)) : 0
        let steps = max(1, Int(ceil(elapsed * 120)))
        let valid = matrices.allSatisfy(rigid)
        if !valid {
            rejected += 1
            matrices = previous
            guard primed else { return }
        }
        for j in joints.indices {
            let i = joints[j].slot
            let target = simd_normalize(Q(matrices[i]))
            let p = matrices[i] * SIMD4(pivots[i], 1)
            let offset = V(p.x,p.y,p.z) - pivots[i]
            // Only neural lower-body proposals enter the limiter. Authored
            // footsteps and the final IK solution must pass through exactly.
            if !primed || (joints[j].limit.generatedOnly && !generatedLegs) {
                joints[j].velocity = .zero
                joints[j].acceleration = .zero
                joints[j].pose = target
                joints[j].target = target
                joints[j].offset = offset
                continue
            }
            let result = joints[j].follow(valid ? target : nil, dt: elapsed, steps: steps)
            speed = max(speed, result.0)
            jerk = max(jerk, result.1)
            let q = joints[j].pose
            // Preserve breathing translations, remove only implausible
            // displacements from joints which rotate in place.
            let shift = offset - joints[j].offset
            if joints[j].limit.generatedOnly {
                // Pelvis translation already follows the root spring.
                joints[j].offset = offset
            } else {
                joints[j].offset += shift * min(1, elapsed * 0.24 / max(length(shift), 1e-7))
            }
            matrices[i] = M(q)
            matrices[i].columns.3 = SIMD4(pivots[i] - q.act(pivots[i]) + joints[j].offset, 1)
        }
        primed = true
        previous = matrices
    }
}
