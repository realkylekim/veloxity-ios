import CoreVideo
import Foundation
import Metal
import simd
import SwiftUI

/// What the live stage does while one of her pages is open, or while she floats
/// over the rest of the app. Pages write targets here and the renderer follows
/// them on its own clock, so nothing in this class invalidates a view.
@MainActor final class CompanionBond {
    enum Shot: Equatable { case stage, overview, profile, page, floating }

    var shot = Shot.stage
    var sideBySide = false
    var center: Float = 0.5
    /// How far the open page has scrolled, in view heights.
    var scroll: Float = 0
    var reduced = false
    let film = CompanionFilm()
    /// The small window does not need a full-size picture.
    private(set) var small = false
    private var smallFor: Float = 0
    private(set) var taps = 0
    private var tint = Palette.resting
    private var goal = Palette.resting

    private var amount: Float = 0
    private var framed = SIMD4<Float>(1.34, 0, 2, 2)
    /// Roughly where her face is. The air behind her and the tunnel share it.
    private var eye: Float = 0.27
    private var lag: Float = 0
    private var bloom: Float = 0
    private var tip = SIMD2<Float>(0.5, 0.5)

    /// Cool air behind her on a page that is otherwise night. Her hair and skin
    /// are the only warmth, so nothing behind them may be. Display values.
    struct Palette: Equatable {
        var halo: SIMD3<Float>
        static let resting = Self(halo: [0.46, 0.60, 0.92])
    }

    /// The layout the composite shader reads from buffer 4.
    struct Glow {
        /// Halo color, and how far a page is open.
        var halo = SIMD4<Float>.zero
        /// Whether the light may drift, how much the film covers, the halo's height, and where she starts to dissolve.
        var air = SIMD4<Float>.zero
        /// The halo's reach in x, horizontal center in y, and where she is gone in w.
        var edge = SIMD4<Float>.zero
        var heart = SIMD4<Float>.zero
    }

    func wear(_ palette: Palette) { goal = palette }
    func poke() { taps &+= 1 }

    var isOpen: Bool { shot != .stage && shot != .floating }
    /// Her eyes drop to the page as it comes up.
    private var reading: Float {
        switch shot {
        case .page: 1
        case .overview, .profile: min(1, max(0, (lag - 0.10) / 0.26))
        case .stage, .floating: 0
        }
    }

    var pose: MotionHold.Pose? {
        isOpen ? .init(heart: shot == .page ? 0 : 1 - reading, reading: reading, taps: taps) : nil
    }
    var gaze: SIMD2<Float>? { isOpen ? SIMD2(0, -0.95 * reading) : nil }

    /// X is the vertical span in metres, y moves her down the screen in view
    /// heights, z and w are where she starts and finishes dissolving.
    func frame(_ dt: Float, span: Float) -> (span: Float, shift: Float)? {
        // Wait for the window to settle so the change of size is never seen.
        smallFor = shot == .floating ? smallFor + dt : 0
        small = smallFor > 0.9
        let blend = reduced ? 1 : 1 - exp(-7.5 * dt)
        amount += ((isOpen ? 1 : 0) - amount) * (reduced ? 1 : 1 - exp(-6.5 * dt))
        if abs((isOpen ? 1 : 0) - amount) < 0.001 { amount = isOpen ? 1 : 0 }
        lag += (scroll - lag) * (reduced ? 1 : 1 - exp(-20 * dt))
        let k = min(1, 2.4 * dt)
        tint.halo += (goal.halo - tint.halo) * k
        // She follows the page at less than half its speed and steps back a
        // little, so the journal rises in front of her.
        // Scrolling the other column changes her gaze, not her place on the stage.
        let depth = sideBySide ? 0 : max(0, lag), rise = -0.42 * depth
        let target: SIMD4<Float>
        if sideBySide && isOpen {
            let distance: Float = shot == .profile ? 0.92 : shot == .page ? 1.32 : 1.18
            target = [distance, 0, 0.74, 1.04]
        } else {
            switch shot {
            case .stage: target = [span, 0, 2, 2]
            case .overview: target = [1.13 * (1 + 0.30 * min(1.4, depth)), 0.002 + rise, 0.35, 0.63]
            case .profile: target = [0.80 * (1 + 0.26 * min(1.4, depth)), -0.005 + rise, 0.50, 0.76]
            case .page: target = [1.02, -0.095, 0.10, 0.36]
            case .floating: target = [0.94, 0.012, 2, 2]
            }
        }
        let face: Float = sideBySide ? 0.32 : shot == .page ? 0.10 : (shot == .profile ? 0.36 : 0.275) + rise
        eye += (face - eye) * blend
        // A scroll must not drag behind the finger a second time.
        let y = target.y - rise * (isOpen ? 1 : 0)
        framed.x += (target.x - framed.x) * blend
        framed.y += (y - framed.y) * blend
        for i in 2..<4 { framed[i] += (target[i] - framed[i]) * (framed[i] > 1.5 ? 1 : blend) }
        if shot == .stage, abs(framed.x - span) < 0.002, abs(framed.y) < 0.0005, amount == 0 { return nil }
        return (framed.x, framed.y + (isOpen ? rise : 0))
    }

    /// The portrait has parallax, but the edge of the paper moves with the
    /// text. Otherwise a swipe places white text over her face and clothes.
    private var dissolve: SIMD2<Float> {
        let offset = !sideBySide && (shot == .profile || shot == .overview) ? max(0, scroll) : 0
        return SIMD2(framed.z - offset, framed.w - offset)
    }

    /// `tip` is where thumb and forefinger cross, in view coordinates.
    func glow(_ dt: Float, tip next: SIMD2<Float>?, held: Float, aspect: Float) -> Glow {
        guard amount > 0 else { bloom = 0; return Glow() }
        if let next { tip += (next - tip) * (bloom < 0.02 ? 1 : 1 - exp(-16 * dt)) }
        let target: Float = isOpen && next != nil ? max(0, min(1, (held - 0.82) / 0.18)) : 0
        bloom += (target - bloom) * (1 - exp(-(target > bloom ? 5 : 11) * dt))
        let covered = film.presence
        let fade = dissolve
        return Glow(halo: SIMD4(tint.halo, amount), air: [reduced ? 0 : 1, covered, eye, fade.x], edge: [max(1, min(1.4, 1.13 / framed.x)), center, 0, fade.y],
                    heart: SIMD4(tip.x, tip.y, aspect, bloom * amount * (1 - covered)))
    }

    /// What the film needs to know about the page it plays on.
    func travel(_ dt: Float, device: MTLDevice, aspect: Float, time: Float) -> (portal: CompanionFilm.Portal, picture: MTLTexture?, owner: CVMetalTexture?)? {
        if !isOpen, film.isOpen { film.cut() }
        let fade = dissolve
        return film.advance(dt, device: device, view: aspect, heart: eye, fade: [fade.x - 0.02, fade.y - 0.06],
                            rise: sideBySide ? 0 : -0.42 * max(0, lag), time: time, reduced: reduced,
                            center: center, split: sideBySide)
    }
}

/// A pose she keeps for as long as a page is open. It sits outside the motion
/// director, whose gestures are always finite, and crossfades with the short
/// reactions a tap sets off.
struct MotionHold {
    struct Pose: Sendable, Equatable {
        var heart: Float
        var reading: Float
        var taps: Int
    }

    private(set) var heart: Float = 0
    private var reading: Float = 0
    private var opened: Float = -1
    private var taps: Int?
    private var turn = 0
    private var reaction: (action: MotionAction, age: Float)?

    mutating func advance(_ dt: Float, pose: Pose?, reduced: Bool) -> [MotionStroke] {
        guard let pose else {
            heart = max(0, heart - dt / 0.5)
            reading = max(0, reading - dt / 0.4)
            opened = -1
            taps = nil
            reaction = nil
            return strokes(0)
        }
        if opened < 0 { opened = 0; taps = pose.taps }
        opened += dt
        if pose.taps != taps {
            taps = pose.taps
            if reaction == nil, !reduced {
                reaction = ([MotionAction.wave, .wink][turn % 2], 0)
                turn += 1
            }
        }
        if let current = reaction {
            let age = current.age + dt / current.action.seconds
            reaction = age < 1 ? (current.action, age) : nil
        }
        // Let the camera arrive before the hand does.
        let target = opened > 0.22 ? pose.heart : 0
        let step = dt / (reduced ? 0.01 : 0.72)
        heart += max(-step, min(step, target - heart))
        reading += (pose.reading - reading) * (1 - exp(-7 * dt))
        return strokes(opened)
    }

    private func strokes(_ opened: Float) -> [MotionStroke] {
        var result = [MotionStroke]()
        var hold = CompanionArrival.ease(heart)
        if let reaction {
            let envelope = MotionStroke.envelope(reaction.age)
            if reaction.action == .wave { hold *= 1 - envelope }
            let side: Float = reaction.action == .wave ? -1 : 1
            result.append(.init(action: reaction.action, progress: reaction.age, weight: envelope, side: side))
        } else if opened > 0.75, opened < 0.75 + MotionAction.wink.seconds, heart > 0.5 {
            // One wink as the heart lands.
            let t = (opened - 0.75) / MotionAction.wink.seconds
            result.append(.init(action: .wink, progress: t, weight: MotionStroke.envelope(t), side: 1))
        }
        if hold > 0.001 { result.append(.init(action: .fingerHeart, progress: 0.5, weight: hold, side: -1)) }
        if reading > 0.01 { result.append(.init(action: .lookDown, progress: 0.5, weight: 0.62 * reading, side: -1)) }
        return result
    }
}

extension YunaAsset {
    /// Where the crossed thumb and forefinger meet on her raised right hand.
    func pinch(_ bones: [simd_float4x4]) -> SIMD3<Float>? {
        func tip(_ digit: String) -> SIMD3<Float>? {
            guard let a = rig.names.firstIndex(of: "CC_Base_R_" + digit + "2"),
                  let b = rig.names.firstIndex(of: "CC_Base_R_" + digit + "3") else { return nil }
            // The last joint is a knuckle. Carry on by most of a phalanx.
            let end = rig.rest[b] + (rig.rest[b] - rig.rest[a]) * 0.8
            let p = bones[b] * SIMD4(end, 1)
            return SIMD3(p.x, p.y, p.z)
        }
        guard let index = tip("Index"), let thumb = tip("Thumb") else { return nil }
        return (index + thumb) * 0.5
    }
}
