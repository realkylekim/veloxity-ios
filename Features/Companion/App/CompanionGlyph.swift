import SwiftUI

/// All marks share a 24-point design space. Buttons own the hit target,
/// accessible name, foreground style and animation transaction.
struct CompanionGlyph: View {
    enum Kind: CaseIterable {
        case settings, back, character, expand, attachment, camera, flip, retake
        case microphone, send, stop, photo, close, check, looks
        case palette, wardrobe, lexicon, account, captions, cloud, phone
        case display, sun, motion, stats, info, leaf, moon, flame, halloween
    }

    let kind: Kind
    let active: Bool
    private let progress: CGFloat?
    fileprivate var sending: Bool = false
    fileprivate var power: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.legibilityWeight) private var legibility
    @Environment(\.iconPressed) private var pressed

    init(_ kind: Kind, active: Bool = false, progress: CGFloat? = nil) {
        self.progress = progress
        self.kind = kind
        self.active = active
    }

    var body: some View {
        CompanionMark(kind: kind, amount: progress ?? (active ? 1 : 0), send: sending ? 1 : 0,
                      power: reduceMotion ? 0 : power,
                      weight: contrast == .increased || legibility == .bold ? 2.05 : 1.7)
            .fill(.foreground)
            .scaleEffect(x: kind == .back && direction == .rightToLeft ? -1 : 1, y: 1)
            .transaction { if reduceMotion { $0.animation = nil } }
            .modifier(Response(kind: kind, pressed: pressed))
            .accessibilityHidden(true)
    }

    private struct Response: ViewModifier {
        let kind: Kind
        let pressed: Bool
        func body(content: Content) -> some View {
            #if COMPANION_STANDALONE
            content
            #else
            content.iconResponse(kind.motion, when: pressed)
            #endif
        }
    }
}

#if COMPANION_STANDALONE
extension EnvironmentValues {
    /// Set by a button style while its control is held.
    @Entry var iconPressed = false
}
#else
private extension CompanionGlyph.Kind {
    var motion: IconMotion? {
        switch self {
        case .flip, .retake: .turn
        case .send: .lift
        case .microphone: .pulse
        default: nil
        }
    }
}
#endif

/// The same five strokes form a microphone, five live samples, an open
/// stop mark or an arrow. Interpolation runs from the presentation pose
/// even if an incoming turn interrupts the previous animation.
struct ComposerMark: Shape {
    enum Mode: Int { case idle, listening, thinking, speaking, send, interrupted, muted }

    struct Pose: VectorArithmetic {
        var mix = SIMD8<Double>.zero
        var samples = SIMD8<Double>.zero
        static let zero = Self()
        static func + (lhs: Self, rhs: Self) -> Self {
            .init(mix: lhs.mix + rhs.mix, samples: lhs.samples + rhs.samples)
        }
        static func - (lhs: Self, rhs: Self) -> Self {
            .init(mix: lhs.mix - rhs.mix, samples: lhs.samples - rhs.samples)
        }
        mutating func scale(by rhs: Double) { mix *= rhs; samples *= rhs }
        var magnitudeSquared: Double { (mix * mix + samples * samples).sum() }
    }

    var animatableData = Pose()
    let increasedContrast: Bool

    init(mode: Mode, samples: SIMD8<Double>, increasedContrast: Bool) {
        animatableData.mix[mode.rawValue] = 1
        animatableData.samples = samples
        self.increasedContrast = increasedContrast
    }

    func path(in rect: CGRect) -> Path {
        let step = min(rect.width, rect.height) / 24
        guard step > 0 else { return Path() }
        func amount(_ mode: Mode) -> CGFloat { CGFloat(min(1, max(0, animatableData.mix[mode.rawValue]))) }
        let listen = amount(.listening), send = amount(.send), think = amount(.thinking)
        let stopping = amount(.speaking) + think
        let mute = amount(.muted), rebound = amount(.interrupted)
        let weight: CGFloat = (increasedContrast ? 2.12 : 1.79) + 0.4 * listen + 0.18 * send
        let style = StrokeStyle(lineWidth: weight, lineCap: .round, lineJoin: .round)
        var strokes = Path(), secondary = Path()
        func height(_ i: Int) -> CGFloat {
            let energy = CGFloat(max(0, min(1, animatableData.samples[i])))
            let taper: CGFloat = 1 - CGFloat(abs(i - 2)) * 0.23
            return 0.58 + taper * (2.65 + 6.85 * energy)
        }
        for side: CGFloat in [-1, 1] {
            let inner = height(side < 0 ? 1 : 3)
            let outer = height(side < 0 ? 0 : 4)
            // The capsule splits at its poles and unfolds into arrow wings.
            // Its side walls straighten into the inner pair of wave samples.
            func point(_ x: CGFloat, _ y: CGFloat, _ u: CGFloat, _ v: CGFloat,
                       _ arrow: CGFloat, _ wave: CGFloat) -> CGPoint {
                let a = x + (u - x) * stopping + (arrow - x) * send + (4.36 - x) * listen
                let b = y + (v - y) * stopping + (4.1 + arrow - y) * send + (12 + wave * inner - y) * listen
                return CGPoint(x: 12 + side * a, y: b + (12 - y) * 0.28 * rebound)
            }
            strokes.move(to: point(0, 2.25, 0, 4.65, 0, -1))
            strokes.addLine(to: point(0, 2.25, 3.15, 4.65, 1.7, -0.95))
            strokes.addCurve(to: point(3.42, 5.67, 7.35, 8.85, 3.45, -0.55),
                             control1: point(1.9, 2.25, 6.05, 4.65, 2.3, -0.85),
                             control2: point(3.42, 3.77, 7.35, 5.95, 2.9, -0.66))
            strokes.addLine(to: point(3.42, 10.47, 7.35, 15.15, 5, 0.55))
            strokes.addCurve(to: point(0, 13.89, 3.15, 19.35, 6.7, 0.95),
                             control1: point(3.42, 12.37, 7.35, 18.05, 5.56, 0.66),
                             control2: point(1.9, 13.89, 6.05, 19.35, 6.12, 0.85))
            strokes.addLine(to: point(0, 13.89, 0, 19.35, 7.36, 1))
            // Gather the cradle and stem into a centred ellipsis. Retract
            // the three dots in place as the first audio arrives.
            func cradle(_ x: CGFloat, _ y: CGFloat, _ t: CGFloat) -> CGPoint {
                let sx = x + (3.45 - x) * stopping + (8.72 - x) * listen - x * send
                let sy = y + (12 - y) * stopping + (12 + t * outer - y) * listen + (14 - y) * send + 8 * send * (1 - send)
                return CGPoint(x: 12 + side * sx, y: sy + (12 - y) * rebound * 0.28)
            }
            secondary.move(to: cradle(7.15, 10.18, -1))
            secondary.addCurve(to: cradle(0, 17.58, 1),
                             control1: cradle(7.15, 14.46, -0.35), control2: cradle(4.15, 17.58, 0.35))
        }
        func stem(_ y: CGFloat, _ t: CGFloat) -> CGPoint {
            let a = y + (12 - y) * stopping
            let b = a + (12 + t * height(2) - y) * listen + (12.15 + t * 7.6 - y) * send
            return .init(x: 12, y: b + (12 - y) * rebound * 0.28)
        }
        secondary.move(to: stem(17.58, -1))
        secondary.addLine(to: stem(21.55, 1))
        var outline = strokes.strokedPath(style)
        var accent = style
        accent.lineWidth *= 1 - amount(.speaking)
        if accent.lineWidth > 0.01 { outline.addPath(secondary.strokedPath(accent)) }
        if mute > 0.015 {
            var slash = Path()
            slash.move(to: CGPoint(x: 12 - 8.2 * mute, y: 12 - 8.2 * mute))
            slash.addLine(to: CGPoint(x: 12 + 8.2 * mute, y: 12 + 8.2 * mute))
            outline = outline.subtracting(slash.strokedPath(.init(lineWidth: (weight + 2.6) * mute, lineCap: .round)))
            outline.addPath(slash.strokedPath(.init(lineWidth: weight * mute, lineCap: .round)))
        }
        return outline.applying(.init(a: step, b: 0, c: 0, d: step,
                                      tx: rect.midX - 12 * step, ty: rect.midY - 12 * step))
    }
}

/// Drawing the interpolated control points keeps the same shape alive even when
/// a draft is erased halfway through the transition or voice input is muted.
private struct CompanionMark: Shape {
    /// Only the back arrow turns with the language, at its call site. A check never does.
    var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }
    let kind: CompanionGlyph.Kind
    var amount: CGFloat
    var send: CGFloat
    var power: CGFloat
    let weight: CGFloat

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(amount, .init(send, power)) }
        set {
            amount = newValue.first
            send = newValue.second.first
            power = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let step = min(rect.width, rect.height) / 24
        guard step > 0 else { return Path() }
        let p = min(1, max(0, amount))
        let width = max(weight, 1.2 / step)
        let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
        var line = Path()
        var ink = Path()

        switch kind {
        case .settings:
            // The beads fold into the rails as the rails pivot into a cross.
            for side: CGFloat in [-1, 1] {
                let angle = -side * p * .pi / 4
                let reach = 9.25 + 0.25 * p
                let center = side * 3.9 * (1 - p)
                let r = 2.95 * max(0, 1 - 1.8 * p)
                func rail(_ x: CGFloat) -> CGPoint {
                    .init(x: 12 + x * cos(angle), y: 12 + 4.55 * side * (1 - p) + x * sin(angle))
                }
                line.move(to: rail(-reach))
                line.addLine(to: rail(center - r))
                line.move(to: rail(center + r))
                line.addLine(to: rail(reach))
                line.ring(rail(center), radius: r)
            }

        case .attachment, .close:
            // The horizontal stroke leads. Both ends trail along different
            // tangents and straighten when the join settles into the cross.
            let t = kind == .close ? 1.0 : p
            let bend = 4 * t * (1 - t)
            for axis: CGFloat in [-1, 1] {
                let phase = t - axis * 0.09 * bend
                let reach = 8.9 - 2.18 * phase - 0.75 * axis * bend
                let travel = 6.72 * phase
                func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    axis < 0 ? .init(x: 12 + x, y: 12 + y) : .init(x: 12 - y, y: 12 + x)
                }
                line.move(to: point(-reach, -travel))
                line.addCurve(to: point(reach, travel),
                              control1: point(-reach * 0.42, -travel * 0.42 + 2.7 * bend),
                              control2: point(reach * 0.42, travel * 0.42 - 1.1 * axis * bend))
            }

        case .back:
            line.move(to: .init(x: 15.5, y: 3.6))
            line.addLine(to: .init(x: 8.2, y: 10.9))
            line.addQuadCurve(to: .init(x: 8.2, y: 13.1), control: .init(x: 7.1, y: 12))
            line.addLine(to: .init(x: 15.5, y: 20.4))

        case .character:
            // Dot's eyes and open speech contour match the entrance glyph.
            line.move(to: .init(x: 12.5, y: 3.85))
            line.addCurve(to: .init(x: 2.25, y: 12), control1: .init(x: 7.1, y: 3.25), control2: .init(x: 2.25, y: 6.7))
            line.addCurve(to: .init(x: 4.78, y: 17.8), control1: .init(x: 2.25, y: 14.3), control2: .init(x: 3.12, y: 16.18))
            line.addCurve(to: .init(x: 3.65, y: 21.4), control1: .init(x: 4.8, y: 19.05), control2: .init(x: 4.46, y: 20.23))
            line.addCurve(to: .init(x: 9.32, y: 19.72), control1: .init(x: 5.78, y: 21.45), control2: .init(x: 7.69, y: 20.97))
            line.addCurve(to: .init(x: 21, y: 11.95), control1: .init(x: 15.65, y: 21.15), control2: .init(x: 21, y: 17.2))
            line.addQuadCurve(to: .init(x: 20.85, y: 10.5), control: .init(x: 21, y: 11.1))
            for x: CGFloat in [8.75, 14.5] {
                // The left lid reopens while the other eye holds the wink.
                let blink = x < 12 ? 3.35 * p * (1 - p) : p
                let y = 12 + 0.86 * blink
                let r = 1.1 + 1.2 * blink
                let top = y - 2.13 - 0.55 * blink
                let bottom = y + 2.13 - 2.83 * blink
                let handle = r * blink * 0.58
                ink.move(to: .init(x: x - r, y: y))
                ink.addCurve(to: .init(x: x + r, y: y),
                             control1: .init(x: x - r + handle, y: top),
                             control2: .init(x: x + r - handle, y: top))
                ink.addCurve(to: .init(x: x - r, y: y),
                             control1: .init(x: x + r - handle, y: bottom),
                             control2: .init(x: x - r + handle, y: bottom))
                ink.closeSubpath()
            }
            let extent = 4.1 - 0.45 * p
            let glint = CGPoint(x: 18.75, y: 5.1)
            ink.move(to: .init(x: glint.x, y: glint.y - extent))
            for i in 0..<4 {
                let angle = CGFloat(i) * .pi / 2
                func corner(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    .init(x: glint.x + x * cos(angle) - y * sin(angle),
                          y: glint.y + x * sin(angle) + y * cos(angle))
                }
                ink.addCurve(to: corner(extent, 0), control1: corner(0.85, -0.9), control2: corner(0.9, -0.85))
            }
            ink.closeSubpath()

        case .expand:
            // The heads travel along stationary diagonal shafts. Their tips
            // flex as they pass the middle, then tuck inside the frame.
            let flex = 4 * p * (1 - p)
            for sign: CGFloat in [-1, 1] {
                func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    .init(x: 12 + x * sign, y: 12 + y * sign)
                }
                let tip = 8.5 - 7 * p
                let outer = 1.05 * (1 - p), inner = 1.05 * p
                line.move(to: point(1.5 + 0.75 * flex, -8.5 + 0.75 * flex))
                line.addQuadCurve(to: point(tip - outer, -tip - inner),
                                  control: point((1.5 + tip - outer) / 2 + 1.1 * flex, (-8.5 - tip - inner) / 2 + 0.9 * flex))
                line.addQuadCurve(to: point(tip + inner, -tip + outer), control: point(tip, -tip))
                line.addQuadCurve(to: point(8.5 - 0.75 * flex, -1.5 - 0.75 * flex),
                                  control: point((8.5 + tip + inner) / 2 - 0.9 * flex, (-1.5 - tip + outer) / 2 - 1.1 * flex))
                let head = 8.25 + 0.1 * p - 0.25 * flex
                let tail = 1.65 + 0.1 * p + 0.25 * flex
                line.move(to: point(head, -head))
                line.addLine(to: point(tail, -tail))
            }

        case .camera:
            let roof = 3.6 + 1.1 * p
            line.move(to: .init(x: 3, y: 9.65))
            line.addQuadCurve(to: .init(x: 6, y: 6.55), control: .init(x: 3, y: 6.55))
            line.addCurve(to: .init(x: 10.5, y: roof), control1: .init(x: 8.8, y: 6.55), control2: .init(x: 7.3, y: roof))
            line.addLine(to: .init(x: 13.5, y: roof))
            line.addCurve(to: .init(x: 18, y: 6.55), control1: .init(x: 16.7, y: roof), control2: .init(x: 15.2, y: 6.55))
            line.addQuadCurve(to: .init(x: 21, y: 9.65), control: .init(x: 21, y: 6.55))
            line.addLine(to: .init(x: 21, y: 16.75))
            line.addQuadCurve(to: .init(x: 17, y: 20.5), control: .init(x: 21, y: 20.5))
            line.addLine(to: .init(x: 7, y: 20.5))
            line.addQuadCurve(to: .init(x: 3, y: 16.75), control: .init(x: 3, y: 20.5))
            line.closeSubpath()
            line.ring(.init(x: 12, y: 13), radius: 3.55 + p)
            ink.ring(.init(x: 12, y: 13), radius: 2.35 * p)

        case .flip, .retake:
            let turn = kind == .flip
            for i in 0..<(turn ? 2 : 1) {
                let a = CGFloat.pi * (CGFloat(i) + p + (turn ? 0.04 : 0.0))
                let end = a - .pi * (turn ? 0.86 : 0.83)
                let r: CGFloat = 7.75
                let first = turn ? a : a + .pi * 0.78
                line.move(to: .init(x: 12 + r * cos(first), y: 12 + r * sin(first)))
                line.addArc(center: .init(x: 12, y: 12), radius: r,
                            startAngle: .radians(first), endAngle: .radians(end), clockwise: true)
                let tip = CGPoint(x: 12 + r * cos(end), y: 12 + r * sin(end))
                for side: CGFloat in [-1, 1] {
                    let arm = end + .pi * (0.60 + side * 0.23)
                    line.move(to: tip)
                    line.addLine(to: .init(x: tip.x + 4.4 * cos(arm), y: tip.y + 4.4 * sin(arm)))
                }
            }

        case .microphone, .send:
            let t = kind == .send ? 1 : min(1, max(0, send))
            ink = voice(t, mute: p * (1 - t), style: style)

        case .stop:
            ink.addRoundedRect(in: .init(x: 5, y: 5, width: 14, height: 14), cornerSize: .init(width: 3.4, height: 3.4))

        case .photo:
            line.addRoundedRect(in: .init(x: 2.5, y: 3.8, width: 19, height: 16.4),
                                cornerSize: .init(width: 4, height: 4), style: .continuous)
            ink.ring(.init(x: 7.9, y: 9), radius: 1.6)
            line.move(to: .init(x: 3.1, y: 17.4))
            line.addLine(to: .init(x: 6.9, y: 13.85))
            line.addQuadCurve(to: .init(x: 9.3, y: 13.85), control: .init(x: 8.1, y: 12.65))
            line.addLine(to: .init(x: 11.2, y: 15.6))
            line.addLine(to: .init(x: 15.35, y: 11.5))
            line.addQuadCurve(to: .init(x: 18, y: 11.5), control: .init(x: 16.7, y: 10.15))
            line.addLine(to: .init(x: 21.35, y: 14.8))

        case .check:
            line.move(to: .init(x: 3.85, y: 12))
            line.addLine(to: .init(x: 8.8, y: 17.35))
            line.addQuadCurve(to: .init(x: 10.0, y: 17.35), control: .init(x: 9.4, y: 18.0))
            line.addLine(to: .init(x: 20.3, y: 6.35))

        case .palette:
            line.move(to: .init(x: 12.25, y: 2.9))
            line.addCurve(to: .init(x: 2.6, y: 12.35), control1: .init(x: 6.7, y: 2.9), control2: .init(x: 2.6, y: 7.1))
            line.addCurve(to: .init(x: 11.85, y: 21.2), control1: .init(x: 2.6, y: 17.9), control2: .init(x: 6.95, y: 21.2))
            line.addCurve(to: .init(x: 13.9, y: 17.9), control1: .init(x: 14.3, y: 21.2), control2: .init(x: 14.8, y: 19.9))
            line.addCurve(to: .init(x: 16.5, y: 14.15), control1: .init(x: 12.75, y: 15.2), control2: .init(x: 13.85, y: 14.15))
            line.addCurve(to: .init(x: 21.4, y: 10.9), control1: .init(x: 19.65, y: 14.15), control2: .init(x: 21.4, y: 13.4))
            line.addCurve(to: .init(x: 12.25, y: 2.9), control1: .init(x: 21.4, y: 6.5), control2: .init(x: 17.1, y: 2.9))
            line.closeSubpath()
            ink.ring(.init(x: 7.05, y: 12.5), radius: 1.35)
            ink.ring(.init(x: 10.2, y: 7.85), radius: 1.35)
            ink.ring(.init(x: 15.75, y: 8.65), radius: 1.35)

        case .wardrobe:
            line.move(to: .init(x: 8.25, y: 3.65))
            line.addCurve(to: .init(x: 15.75, y: 3.65), control1: .init(x: 9, y: 8.15), control2: .init(x: 15, y: 8.15))
            line.addLine(to: .init(x: 19.35, y: 5.2))
            line.addQuadCurve(to: .init(x: 20.3, y: 6.3), control: .init(x: 20, y: 5.45))
            line.addLine(to: .init(x: 21.95, y: 10.85))
            line.addLine(to: .init(x: 17.8, y: 12.55))
            line.addLine(to: .init(x: 17.8, y: 20.1))
            line.addQuadCurve(to: .init(x: 6.2, y: 20.1), control: .init(x: 12, y: 21.1))
            line.addLine(to: .init(x: 6.2, y: 12.55))
            line.addLine(to: .init(x: 2.05, y: 10.85))
            line.addLine(to: .init(x: 3.7, y: 6.3))
            line.addQuadCurve(to: .init(x: 4.65, y: 5.2), control: .init(x: 4, y: 5.45))
            line.closeSubpath()

        case .account:
            line.addEllipse(in: .init(x: 8.3, y: 3.9, width: 7.4, height: 7.4))
            line.move(to: .init(x: 4.9, y: 20))
            line.addCurve(to: .init(x: 19.1, y: 20), control1: .init(x: 5.6, y: 12.6), control2: .init(x: 18.4, y: 12.6))
        case .lexicon:
            for side: CGFloat in [-1, 1] {
                func page(_ x: CGFloat, _ y: CGFloat) -> CGPoint { .init(x: 12 + x * side, y: y) }
                line.move(to: page(0, 6.6))
                line.addQuadCurve(to: page(8.3, 4.25), control: page(3.3, 4.15))
                line.addQuadCurve(to: page(9.45, 5.35), control: page(9.45, 4.25))
                line.addLine(to: page(9.45, 18))
                line.addQuadCurve(to: page(0, 20.2), control: page(3.7, 17.85))
                line.closeSubpath()
            }
            line.move(to: .init(x: 16.7, y: 5))
            line.addLine(to: .init(x: 16.7, y: 10.2))

        case .captions:
            line.addRoundedRect(in: .init(x: 2.5, y: 4.6, width: 19, height: 14.8),
                                cornerSize: .init(width: 4, height: 4), style: .continuous)
            for (x, y, w): (CGFloat, CGFloat, CGFloat) in [(6.6, 10, 5.5), (15.6, 10, 1.8), (6.6, 14, 1.9), (12, 14, 5.4)] {
                line.move(to: .init(x: x, y: y))
                line.addLine(to: .init(x: x + w, y: y))
            }

        case .cloud:
            line.move(to: .init(x: 7.1, y: 18.8))
            line.addCurve(to: .init(x: 5.55, y: 9.85), control1: .init(x: 1.45, y: 18.8), control2: .init(x: 0.45, y: 11.15))
            line.addCurve(to: .init(x: 18.05, y: 9.8), control1: .init(x: 6.8, y: 2.6), control2: .init(x: 16.65, y: 2.4))
            line.addCurve(to: .init(x: 17.25, y: 18.8), control1: .init(x: 23.35, y: 10.9), control2: .init(x: 22.6, y: 18.8))
            line.closeSubpath()

        case .phone:
            line.addRoundedRect(in: .init(x: 5.6, y: 2.35, width: 12.8, height: 19.3),
                                cornerSize: .init(width: 3.8, height: 3.8), style: .continuous)
            line.move(to: .init(x: 10, y: 18.1))
            line.addLine(to: .init(x: 14, y: 18.1))

        case .display:
            let screen = CGRect(x: 2.35, y: 4 - p * 0.5, width: 19.3, height: 12.6 + p)
            line.addRoundedRect(in: screen, cornerSize: .init(width: 3.1, height: 3.1), style: .continuous)
            line.move(to: .init(x: 12, y: screen.maxY))
            line.addLine(to: .init(x: 12, y: 20.55))
            line.move(to: .init(x: 7.6, y: 20.55))
            line.addLine(to: .init(x: 16.4, y: 20.55))

        case .sun:
            line.ring(.init(x: 12, y: 12), radius: 4.55 + 0.55 * p)
            for i in 0..<8 {
                let a = (CGFloat(i) + p * 0.45) * .pi / 4
                let inner = 7.8 + p * 0.4
                line.move(to: .init(x: 12 + inner * cos(a), y: 12 + inner * sin(a)))
                line.addLine(to: .init(x: 12 + 10.1 * cos(a), y: 12 + 10.1 * sin(a)))
            }

        case .motion:
            ink.ring(.init(x: 15.1 + p, y: 3.95), radius: 1.97)
            let neck = CGPoint(x: 12.9 + p, y: 7.8)
            let hip = CGPoint(x: 10, y: 13.75)
            line.move(to: .init(x: 4.2, y: 10.7 - p))
            line.addQuadCurve(to: neck, control: .init(x: 7.5, y: 5.8 - p))
            line.addQuadCurve(to: .init(x: 20.1, y: 10.3 - 1.6 * p), control: .init(x: 15.7, y: 12.25))
            line.move(to: neck)
            line.addLine(to: hip)
            line.addQuadCurve(to: .init(x: 3.4, y: 19.95 - p), control: .init(x: 7.9, y: 18.7))
            line.move(to: hip)
            line.addLine(to: .init(x: 14.6 + p, y: 15.65 - p))
            line.addQuadCurve(to: .init(x: 15.6 + p, y: 16.9 - p), control: .init(x: 15.4 + p, y: 16.1 - p))
            line.addLine(to: .init(x: 16.35 + p, y: 21.4))

        case .stats:
            line.move(to: .init(x: 2.5, y: 12.8))
            line.addLine(to: .init(x: 6.2, y: 12.8))
            line.addLine(to: .init(x: 9.7, y: 4.65 - 1.3 * p))
            line.addLine(to: .init(x: 14.2, y: 19.5 + 0.8 * p))
            line.addLine(to: .init(x: 17.5, y: 11.1 - p))
            line.addLine(to: .init(x: 21.5, y: 11.1 - p))

        case .info:
            line.ring(.init(x: 12, y: 12), radius: 9.3)
            ink.ring(.init(x: 12, y: 7.6), radius: 1.25)
            line.move(to: .init(x: 10.75, y: 11.45))
            line.addLine(to: .init(x: 12, y: 11.45))
            line.addLine(to: .init(x: 12, y: 16.75))
            line.addLine(to: .init(x: 13.4, y: 16.75))

        case .leaf:
            line.move(to: .init(x: 5.65, y: 17.8))
            line.addCurve(to: .init(x: 10.15, y: 6.25), control1: .init(x: 3.3, y: 13.65), control2: .init(x: 4.7, y: 8.15))
            line.addQuadCurve(to: .init(x: 20.35, y: 2.9), control: .init(x: 17.4, y: 4.5))
            line.addCurve(to: .init(x: 5.65, y: 17.8), control1: .init(x: 21.8, y: 16.3), control2: .init(x: 14, y: 22.45))
            line.closeSubpath()
            line.move(to: .init(x: 3.5, y: 21.15))
            line.addQuadCurve(to: .init(x: 14.65, y: 9.45), control: .init(x: 6.4, y: 15.65))

        case .moon:
            line.move(to: .init(x: 11.45, y: 2.95))
            line.addCurve(to: .init(x: 3.1, y: 12.4), control1: .init(x: 6.95, y: 3.55), control2: .init(x: 3.1, y: 7.35))
            line.addCurve(to: .init(x: 21.1, y: 14.8), control1: .init(x: 3.1, y: 23.4), control2: .init(x: 18.15, y: 24.8))
            line.addCurve(to: .init(x: 11.45, y: 2.95), control1: .init(x: 13.4, y: 16.2), control2: .init(x: 8.4, y: 10.1))
            line.closeSubpath()
            ink.move(to: .init(x: 17.8, y: 2.8))
            ink.addQuadCurve(to: .init(x: 21.4, y: 6.55), control: .init(x: 18.35, y: 6))
            ink.addQuadCurve(to: .init(x: 17.8, y: 10.3), control: .init(x: 18.35, y: 7.1))
            ink.addQuadCurve(to: .init(x: 14.2, y: 6.55), control: .init(x: 17.25, y: 7.1))
            ink.addQuadCurve(to: .init(x: 17.8, y: 2.8), control: .init(x: 17.25, y: 6))
            ink.closeSubpath()

        case .halloween:
            // A curved stem and two ribs, legible even at menu size.
            line.move(to: .init(x: 12, y: 6.8))
            line.addQuadCurve(to: .init(x: 15.1, y: 2.8), control: .init(x: 11.8, y: 3.1))
            line.move(to: .init(x: 12, y: 6.8))
            line.addCurve(to: .init(x: 2.7, y: 13.3), control1: .init(x: 6.9, y: 4.4), control2: .init(x: 2.7, y: 7.9))
            line.addCurve(to: .init(x: 12, y: 20), control1: .init(x: 2.7, y: 18.4), control2: .init(x: 6.6, y: 22))
            line.addCurve(to: .init(x: 21.3, y: 13.3), control1: .init(x: 17.4, y: 22), control2: .init(x: 21.3, y: 18.4))
            line.addCurve(to: .init(x: 12, y: 6.8), control1: .init(x: 21.3, y: 7.9), control2: .init(x: 17.1, y: 4.4))
            for x in [7.5, 16.5] as [CGFloat] {
                line.move(to: .init(x: 12, y: 6.8))
                line.addCurve(to: .init(x: 12, y: 20), control1: .init(x: x, y: 8.8), control2: .init(x: x, y: 18))
            }
        case .flame:
            line.move(to: .init(x: 11.3, y: 2.25))
            line.addCurve(to: .init(x: 19.4, y: 13.8), control1: .init(x: 15.8, y: 5.1), control2: .init(x: 19.4, y: 9.5))
            line.addCurve(to: .init(x: 4.6, y: 14.5), control1: .init(x: 19.4, y: 23.85), control2: .init(x: 4.6, y: 23.85))
            line.addQuadCurve(to: .init(x: 7, y: 8.75), control: .init(x: 4.6, y: 11))
            line.addQuadCurve(to: .init(x: 8.55, y: 12.25), control: .init(x: 7.5, y: 11))
            line.addQuadCurve(to: .init(x: 11.3, y: 2.25), control: .init(x: 12.15, y: 8.1))
            line.closeSubpath()
            ink.move(to: .init(x: 12.65, y: 12))
            ink.addCurve(to: .init(x: 10, y: 16.4), control1: .init(x: 12.5, y: 14.15), control2: .init(x: 10, y: 14.6))
            ink.addCurve(to: .init(x: 14.7, y: 16.4), control1: .init(x: 10, y: 19.4), control2: .init(x: 14.7, y: 19.4))
            ink.addQuadCurve(to: .init(x: 12.65, y: 12), control: .init(x: 14.7, y: 14))
            ink.closeSubpath()

        case .looks:
            for side: CGFloat in [-1, 1] {
                let y = 12 + side * (7.85 - p * 0.75)
                line.move(to: .init(x: 6.85, y: y - side * 4.9))
                line.addLine(to: .init(x: 11.3, y: y - side * 0.6))
                line.addQuadCurve(to: .init(x: 12.7, y: y - side * 0.6), control: .init(x: 12, y: y + side * 0.1))
                line.addLine(to: .init(x: 17.15, y: y - side * 4.9))
            }
        }

        ink.addPath(line.strokedPath(style))
        return ink.applying(.init(a: step, b: 0, c: 0, d: step, tx: rect.midX - step * 12, ty: rect.midY - step * 12))
    }

    /// Each side of the capsule stretches into an arrow wing. The cradle
    /// contracts into the shaft, preserving the microphone's center line.
    private func voice(_ t: CGFloat, mute: CGFloat, style: StrokeStyle) -> Path {
        let energy = max(0, min(1, power)) * (1 - mute)
        let radius = 3.35 + 0.40 * energy
        let top = 2.45 - 0.48 * energy
        let bottom = 13.95 + 0.48 * energy
        let rise: CGFloat = 3.7
        let pull = t + 0.80 * t * (1 - t)
        var stroke = style
        stroke.lineWidth += 0.36 * t + 0.18 * energy * (1 - t)
        var line = Path()
        for side: CGFloat in [-1, 1] {
            func mix(_ x: CGFloat, _ y: CGFloat, _ u: CGFloat, _ v: CGFloat, _ phase: CGFloat = t) -> CGPoint {
                .init(x: 12 + side * (x + (u - x) * phase), y: y + (v - y) * phase)
            }
            line.move(to: mix(0, top, 0, rise))
            line.addCurve(to: mix(radius, top + radius, 3.45, rise + 3.45),
                          control1: mix(radius * 0.55, top, 1.15, rise + 1.15),
                          control2: mix(radius, top + radius * 0.45, 2.3, rise + 2.3))
            line.addLine(to: mix(radius, bottom - radius, 5.2, rise + 5.2, pull))
            line.addCurve(to: mix(0, bottom, 7.1, rise + 7.1, pull),
                          control1: mix(radius, bottom - radius * 0.45, 5.8, rise + 5.8, pull),
                          control2: mix(radius * 0.55, bottom, 6.5, rise + 6.5, pull))
            line.move(to: mix(7.0 + energy * 0.65, 10.6, 0, rise, pull))
            line.addCurve(to: mix(0, 17.6, 0, 14.8),
                          control1: mix(7.0 + energy * 0.65, 14.5, 0, 7, pull),
                          control2: mix(3.9, 17.6, 0, 11, pull))
        }
        line.move(to: .init(x: 12, y: 17.6 - 2.8 * t))
        line.addLine(to: .init(x: 12, y: 21.6 - 1.1 * t))
        let outline = line.strokedPath(stroke)
        guard mute > 0 else { return outline }
        var bar = Path()
        bar.move(to: .init(x: 12 - 8.4 * mute, y: 12 - 8.4 * mute))
        bar.addLine(to: .init(x: 12 + 8.4 * mute, y: 12 + 8.4 * mute))
        var cut = stroke
        cut.lineWidth = (stroke.lineWidth + 2.8) * mute
        stroke.lineWidth *= mute
        var muted = outline.subtracting(bar.strokedPath(cut))
        muted.addPath(bar.strokedPath(stroke))
        return muted
    }
}

private extension Path {
    mutating func ring(_ center: CGPoint, radius: CGFloat) {
        guard radius > 0 else { return }
        addEllipse(in: .init(x: center.x - radius, y: center.y - radius,
                             width: radius * 2, height: radius * 2))
    }
}

#if DEBUG
/// Drag to inspect all intermediate poses, including the mute cutout,
/// without starting a Metal scene, microphone or camera session.
private struct CompanionGlyphStudy: View {
    @GestureState private var progress: CGFloat = 0

    var body: some View {
        VStack(spacing: 24) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 20) {
                ForEach(CompanionGlyph.Kind.allCases, id: \.self) { kind in
                    CompanionMark(kind: kind, amount: progress, send: 0, power: 0, weight: 1.7)
                        .frame(width: 24, height: 24)
                }
            }
            HStack(spacing: 24) {
                CompanionMark(kind: .microphone, amount: 0, send: progress, power: 0, weight: 1.7)
                CompanionMark(kind: .microphone, amount: progress, send: 0, power: 0, weight: 1.7)
                CompanionMark(kind: .microphone, amount: 0, send: 0, power: progress, weight: 1.7)
            }
            .frame(height: 56)
            ProgressView(value: progress)
        }
        .overlay {
            GeometryReader { bounds in
                Color.clear.contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 0).updating($progress) { value, state, _ in
                        state = min(1, max(0, value.location.x / max(1, bounds.size.width)))
                    })
            }
        }
        .padding(24)
    }
}

private struct CompanionGlyphPreview: PreviewProvider {
    static var previews: some View { CompanionGlyphStudy() }
}
#endif
