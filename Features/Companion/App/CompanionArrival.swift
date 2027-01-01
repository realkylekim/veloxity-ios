import Foundation
import simd

/// One continuous change of attention. All offsets are measured relative to
/// the live pose, so the last sample can leave the character on a new foot.
struct CompanionArrival {
    struct Sample: Sendable {
        var eyes = SIMD3<Float>.zero
        var neck = SIMD3<Float>.zero
        var smile: Float = 0
        var support: Float = 0
        var shrug: Float = 0
        var asymmetry: Float = 0
        var invitation: Float = 0
        var elbow: Float = 0
        var wrist: Float = 0
        var fingers: Float = 0
        var side: Float = 1
        var engaged = false
        var style: Int = 54
    }
    private var elapsed: Float = 0
    private var interrupted: Float?
    private var duration: Float = 0
    private var warmth: Float = 0
    private var side: Float = 1
    private var inviting = false
    private var style = 54
    private let variation: Float

    init(variation: Float = .random(in: 0...1)) { self.variation = variation }

    static func ease(_ x: Float) -> Float {
        let t = max(0, min(1, x))
        return min(1, t * t * t * (10 + t * (6 * t - 15)))
    }

    mutating func advance(dt: Float, context c: MotionContext, phase: String,
                          character: CompanionCharacter, recent: Bool) -> Sample? {
        let step = min(0.1, max(0, dt))
        if duration == 0 {
            let light = character.identity == .lumine
            let energy = c.style.energy
            let feeling = c.affect?.valence ?? c.valence
            let comfort = c.affection == .support || c.listenerIntent == .support
            side = (variation < 0.5) == light ? 1 : -1
            let affinity = max(0, min(1, c.rapport)) + (recent ? 0.35 : 0)
            warmth = comfort ? 0.045 : max(0.03, min(0.38, 0.06 + 0.16 * energy + 0.10 * feeling
                + 0.08 * affinity + (light ? 0.045 : 0)))
            duration = (2.05 + 0.38 * variation + (light ? 0.14 : 0)) / c.style.tempo
            inviting = !comfort && energy > 0.6 && feeling > -0.25 && variation + affinity * 0.22 > 0.48
            style = !comfort && energy + 0.2 * feeling + 0.12 * affinity > 0.72 ? 41 : 54
        }
        if phase != "idle" || c.gaze != nil || !c.requested.isEmpty || c.affection == .boundary {
            if interrupted == nil { interrupted = 0 }
        }
        let release = 1 - Self.ease((interrupted ?? 0) / 0.38)
        if let age = interrupted { interrupted = age + step }
        let u = elapsed / duration
        elapsed += step
        guard release > 0, u < 1.65 else { return nil }
        func rise(_ start: Float, _ end: Float) -> Float { Self.ease((u - start) / (end - start)) }
        let focus = rise(0.025, 0.16)
        let notice = rise(0.08, 0.36)
        let greet = rise(0.19, 0.43) * (1 - rise(0.46, 0.78))
        let settle = (1 - rise(0.80, 1.65)) * release
        let turn = side * (1 - notice)
        var sample = Sample()
        sample.engaged = interrupted == nil && u < 1
        sample.side = side
        sample.style = style
        sample.eyes = SIMD3(3.8 * (1 - focus), side * 8 * (1 - focus), 1) * settle
        sample.neck = SIMD3(4 * (1 - notice) - 1.6 * greet, 5 * turn, side * (1 + 1.2 * greet)) * settle
        sample.smile = warmth * rise(0.13, 0.44) * (1 - 0.55 * rise(0.56, 0.89)) * settle
        sample.support = side * (0.007 - 0.022 * rise(0.18, 0.64) + 0.002 * rise(0.59, 0.82)) * settle
        sample.shrug = (1.7 * (1 - rise(0.12, 0.53)) - 0.8 * greet) * settle
        sample.asymmetry = side * settle
        if inviting {
            func arc(_ lag: Float) -> Float {
                rise(0.22 + lag, 0.49 + lag) * (1 - rise(0.55 + lag, 0.91 + lag)) * release
            }
            sample.invitation = arc(0)
            sample.elbow = arc(0.034)
            sample.wrist = arc(0.063)
            sample.fingers = arc(0.092)
        }
        return sample
    }
}

/// A local layer ahead of stability and foot IK. No writes to the generated
/// history, to the post-IK palette, or to a second independent animation clock.
extension YunaMotion {
    static func applySupport(_ entry: CompanionArrival.Sample?, contact: Float,
                             breath: Float, index: [String:Int], rest: [SIMD3<Float>],
                             locals: inout [simd_float4x4]) {
        let shift = (entry?.support ?? 0) + 0.026 * contact
        let side = entry?.side ?? 1
        func rotate(_ name: String, _ angles: SIMD3<Float>, offset: SIMD3<Float> = .zero) {
            guard let i = index[name] else { return }
            let v = angles * (Float.pi / 180)
            let size = length(v)
            let q = size > 1e-7 ? simd_quatf(angle: size, axis: v / size) : simd_quatf(real: 1, imag: .zero)
            var m = simd_float4x4(q)
            m.columns.3 = SIMD4(rest[i] - q.act(rest[i]) + offset, 1)
            locals[i] *= m
        }
        if shift != 0 {
            rotate("Hip", [0, -125 * shift, 64 * shift], offset: [shift, -0.24 * abs(shift), 0])
            rotate("Waist", [0, 109 * shift, -64 * shift])
        }
        rotate("Spine02", [-0.55 * breath, 102 * shift, -31 * shift])
        guard let entry else { return }
        for (prefix, sign) in [("L_", Float(1)), ("R_", Float(-1))] {
            let invite: Float = sign == side ? entry.invitation : 0
            rotate(prefix + "Clavicle", [0, -sign * 2 * invite, sign * (entry.shrug + 2.5 * invite)])
            rotate(prefix + "Upperarm", [0, -sign * 3 * invite, sign * (1.6 * entry.asymmetry + 4 * invite)])
            if sign == side {
                rotate(prefix + "Forearm", [-6 * abs(entry.asymmetry) - 10 * entry.elbow, 0, 0])
                rotate(prefix + "Hand", [0, sign * 6 * entry.wrist, 0])
                for digit in ["Index", "Mid", "Ring", "Pinky"] {
                    rotate(prefix + digit + "1", [0, 0, sign * 4 * entry.fingers])
                }
            }
        }
        rotate("NeckTwist01", entry.neck * 0.35)
        rotate("Head", entry.neck * 0.65)
    }
}
