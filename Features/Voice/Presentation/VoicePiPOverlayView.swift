import AVKit
import CoreHaptics
import MetalKit
import UIKit

// MARK: - Non-Linear Spatial Math & Spring Physics

struct SpatialCubicBezier: Sendable {
    let p1x: CGFloat
    let p1y: CGFloat
    let p2x: CGFloat
    let p2y: CGFloat

    /// Apple system window / sheet expressive ease-out curve.
    static let appleWindow = SpatialCubicBezier(p1x: 0.32, p1y: 0.72, p2x: 0.0, p2y: 1.0)
    /// Fast initial dissolve for fullscreen chrome leaving the stage.
    static let chromeDissolve = SpatialCubicBezier(p1x: 0.22, p1y: 1.0, p2x: 0.36, p2y: 1.0)
    /// Organic Liquid Glass optical bloom curve.
    static let glassBloom = SpatialCubicBezier(p1x: 0.25, p1y: 0.1, p2x: 0.25, p2y: 1.0)
    /// Snappy tactile settle for PiP micro-controls.
    static let controlSettle = SpatialCubicBezier(p1x: 0.16, p1y: 1.0, p2x: 0.30, p2y: 1.0)

    func evaluate(_ x: CGFloat) -> CGFloat {
        let clampedX = min(max(x, 0), 1)
        if clampedX <= 0 { return 0 }
        if clampedX >= 1 { return 1 }

        // Newton-Raphson solve for parameter t where Bx(t) = clampedX.
        var t = clampedX
        for _ in 0..<5 {
            let bx = sampleX(t) - clampedX
            let dx = sampleDerivativeX(t)
            if abs(bx) < 1e-5 { break }
            if abs(dx) < 1e-5 { break }
            t = min(max(t - bx / dx, 0), 1)
        }
        return min(max(sampleY(t), 0), 1)
    }

    private func sampleX(_ t: CGFloat) -> CGFloat {
        let u = 1 - t
        return 3 * u * u * t * p1x + 3 * u * t * t * p2x + t * t * t
    }

    private func sampleY(_ t: CGFloat) -> CGFloat {
        let u = 1 - t
        return 3 * u * u * t * p1y + 3 * u * t * t * p2y + t * t * t
    }

    private func sampleDerivativeX(_ t: CGFloat) -> CGFloat {
        let u = 1 - t
        return 3 * u * u * p1x + 6 * u * t * (p2x - p1x) + 3 * t * t * (1 - p2x)
    }
}

struct SpatialSpring1D: Sendable, Equatable {
    var value: CGFloat
    var target: CGFloat
    var velocity: CGFloat = 0
    var stiffness: CGFloat
    var damping: CGFloat
    var restEpsilon: CGFloat = 0.0008
    var velocityEpsilon: CGFloat = 0.004

    var isSettled: Bool {
        abs(target - value) <= restEpsilon && abs(velocity) <= velocityEpsilon
    }

    mutating func snap(to newValue: CGFloat) {
        value = newValue
        target = newValue
        velocity = 0
    }

    mutating func step(dt rawDT: CGFloat) {
        let dt = min(max(rawDT, 0.001), 1.0 / 30.0)
        // 2 sub-steps of RK4 keep high-stiffness springs unconditionally stable at 60/90/120Hz.
        let subSteps = 2
        let h = dt / CGFloat(subSteps)
        for _ in 0..<subSteps {
            let (k1x, k1v) = derivatives(x: value, v: velocity)
            let (k2x, k2v) = derivatives(x: value + k1x * h * 0.5, v: velocity + k1v * h * 0.5)
            let (k3x, k3v) = derivatives(x: value + k2x * h * 0.5, v: velocity + k2v * h * 0.5)
            let (k4x, k4v) = derivatives(x: value + k3x * h, v: velocity + k3v * h)

            value += (h / 6.0) * (k1x + 2 * k2x + 2 * k3x + k4x)
            velocity += (h / 6.0) * (k1v + 2 * k2v + 2 * k3v + k4v)
        }
        if isSettled {
            value = target
            velocity = 0
        }
    }

    private func derivatives(x: CGFloat, v: CGFloat) -> (CGFloat, CGFloat) {
        let displacement = x - target
        let accel = -stiffness * displacement - damping * v
        return (v, accel)
    }

    /// Apple-style asymptotic rubber-band resistance for dragging beyond soft boundaries.
    static func rubberBand(_ offset: CGFloat, limit: CGFloat, coefficient: CGFloat = 0.55) -> CGFloat {
        guard limit > 0 else { return 0 }
        let absOffset = abs(offset)
        let damped = (1.0 - (1.0 / ((absOffset * coefficient / limit) + 1.0))) * limit
        return offset >= 0 ? damped : -damped
    }

    /// Natural fingertip deceleration projection (similar to UIScrollView.DecelerationRate.fast).
    static func project(position: CGFloat, velocity: CGFloat, decelerationRate: CGFloat = 0.992) -> CGFloat {
        position + (velocity / 1000.0) * decelerationRate / (1.0 - decelerationRate)
    }
}

// MARK: - Bespoke Velocity-Aware Core Haptics Engine for Dual PiP

@MainActor
enum VoicePiPHaptics {
    static func playDragPickup() {
        TouchFeedback.shared.playDynamicPattern(priority: 2, minimumInterval: 0.05) {
            let events: [CHHapticEvent] = [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.42),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.64),
                    ],
                    relativeTime: 0.0
                ),
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.22),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.34),
                    ],
                    relativeTime: 0.008,
                    duration: 0.026
                ),
            ]
            let decay = CHHapticParameterCurve(
                parameterID: .hapticIntensityControl,
                controlPoints: [
                    .init(relativeTime: 0.008, value: 1.0),
                    .init(relativeTime: 0.034, value: 0.0),
                ],
                relativeTime: 0.0
            )
            return try CHHapticPattern(events: events, parameterCurves: [decay])
        }
    }

    static func playQuadrantZoneCross(speed: CGFloat) {
        let norm = Float(min(max(speed / 1600.0, 0.0), 1.0))
        let intensity = 0.24 + norm * 0.20
        let sharpness = 0.66 + norm * 0.20
        TouchFeedback.shared.playDynamicPattern(priority: 1, minimumInterval: 0.095) {
            let event = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
                ],
                relativeTime: 0.0
            )
            return try CHHapticPattern(events: [event], parameterCurves: [])
        }
    }

    static func playEdgeResistanceThreshold(depth: CGFloat) {
        let norm = Float(min(max(depth / 56.0, 0.0), 1.0))
        let intensity = 0.28 + norm * 0.16
        TouchFeedback.shared.playDynamicPattern(priority: 2, minimumInterval: 0.14) {
            let events: [CHHapticEvent] = [
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.28),
                    ],
                    relativeTime: 0.0,
                    duration: 0.048
                ),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity * 1.15),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.44),
                    ],
                    relativeTime: 0.044
                ),
            ]
            let swell = CHHapticParameterCurve(
                parameterID: .hapticIntensityControl,
                controlPoints: [
                    .init(relativeTime: 0.0, value: 0.25),
                    .init(relativeTime: 0.036, value: 0.92),
                    .init(relativeTime: 0.048, value: 0.35),
                ],
                relativeTime: 0.0
            )
            return try CHHapticPattern(events: events, parameterCurves: [swell])
        }
    }

    static func playMinimizeToPiP(velocity: CGFloat = 0) {
        let boost = Float(min(max(abs(velocity) / 1400.0, 0.0), 1.0))
        TouchFeedback.shared.playDynamicPattern(priority: 3, minimumInterval: 0.05) {
            let events: [CHHapticEvent] = [
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.38 + boost * 0.14),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.30 + boost * 0.14),
                    ],
                    relativeTime: 0.0,
                    duration: 0.092
                ),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.56 + boost * 0.18),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.70 + boost * 0.12),
                    ],
                    relativeTime: 0.104
                ),
            ]
            let intensityCurve = CHHapticParameterCurve(
                parameterID: .hapticIntensityControl,
                controlPoints: [
                    .init(relativeTime: 0.0, value: 0.90),
                    .init(relativeTime: 0.050, value: 0.45),
                    .init(relativeTime: 0.092, value: 0.14),
                ],
                relativeTime: 0.0
            )
            let sharpnessCurve = CHHapticParameterCurve(
                parameterID: .hapticSharpnessControl,
                controlPoints: [
                    .init(relativeTime: 0.0, value: -0.15),
                    .init(relativeTime: 0.092, value: 0.28),
                ],
                relativeTime: 0.0
            )
            return try CHHapticPattern(events: events, parameterCurves: [intensityCurve, sharpnessCurve])
        }
    }

    static func playExpandToFullScreen(velocity: CGFloat = 0) {
        let boost = Float(min(max(abs(velocity) / 1400.0, 0.0), 1.0))
        TouchFeedback.shared.playDynamicPattern(priority: 3, minimumInterval: 0.05) {
            let events: [CHHapticEvent] = [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.46 + boost * 0.12),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.56),
                    ],
                    relativeTime: 0.0
                ),
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.42 + boost * 0.14),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.58),
                    ],
                    relativeTime: 0.024,
                    duration: 0.105
                ),
            ]
            let intensityCurve = CHHapticParameterCurve(
                parameterID: .hapticIntensityControl,
                controlPoints: [
                    .init(relativeTime: 0.024, value: 0.24),
                    .init(relativeTime: 0.088, value: 0.94),
                    .init(relativeTime: 0.129, value: 0.18),
                ],
                relativeTime: 0.0
            )
            return try CHHapticPattern(events: events, parameterCurves: [intensityCurve])
        }
    }

    static func playCornerMagneticSnap(impactSpeed: CGFloat) {
        let norm = Float(min(max(impactSpeed / 1500.0, 0.0), 1.0))
        let intensity = 0.40 + norm * 0.36
        let sharpness = 0.56 + norm * 0.28
        TouchFeedback.shared.playDynamicPattern(priority: 2, minimumInterval: 0.04) {
            let events: [CHHapticEvent] = [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
                    ],
                    relativeTime: 0.0
                ),
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity * 0.42),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.26),
                    ],
                    relativeTime: 0.012,
                    duration: 0.052
                ),
            ]
            let decay = CHHapticParameterCurve(
                parameterID: .hapticIntensityControl,
                controlPoints: [
                    .init(relativeTime: 0.012, value: 0.85),
                    .init(relativeTime: 0.042, value: 0.28),
                    .init(relativeTime: 0.064, value: 0.0),
                ],
                relativeTime: 0.0
            )
            return try CHHapticPattern(events: events, parameterCurves: [decay])
        }
    }

    static func playEdgeStash(stashed: Bool) {
        TouchFeedback.shared.playDynamicPattern(priority: 2, minimumInterval: 0.04) {
            let events: [CHHapticEvent] = [
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: stashed ? 0.34 : 0.44),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: stashed ? 0.26 : 0.64),
                    ],
                    relativeTime: 0.0,
                    duration: 0.056
                ),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: stashed ? 0.46 : 0.60),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: stashed ? 0.40 : 0.78),
                    ],
                    relativeTime: 0.050
                ),
            ]
            let curve = CHHapticParameterCurve(
                parameterID: .hapticIntensityControl,
                controlPoints: stashed
                    ? [.init(relativeTime: 0.0, value: 0.90), .init(relativeTime: 0.056, value: 0.22)]
                    : [.init(relativeTime: 0.0, value: 0.25), .init(relativeTime: 0.056, value: 0.95)],
                relativeTime: 0.0
            )
            return try CHHapticPattern(events: events, parameterCurves: [curve])
        }
    }

    static func playResizeToggle() {
        TouchFeedback.shared.playDynamicPattern(priority: 2, minimumInterval: 0.04) {
            let events: [CHHapticEvent] = [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.50),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.74),
                    ],
                    relativeTime: 0.0
                ),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.26),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.52),
                    ],
                    relativeTime: 0.038
                ),
            ]
            return try CHHapticPattern(events: events, parameterCurves: [])
        }
    }
}

// MARK: - Single Persistent Shared Dot Avatar Rendering Session

/// Owned by `VoiceCallPiPCoordinator`'s persistent portal and shared continuously
/// across Full Screen Voice, Shared Element Transitions, and In-App Liquid Glass PiP.
/// Uses a fixed normalized reference coordinate space for organic aura paths so
/// 120Hz resizing is pure GPU transform compositing with zero path rebuilds or stutter.
final class SharedDotAvatarView: UIView {
    private static let referenceSide: CGFloat = 220

    private let contentRoot = UIView()
    private let aura = UIView()
    private let rim = SharedVoiceSpectrum.make()
    private let waves = [CAShapeLayer(), CAShapeLayer()]
    private let face = UIImageView()

    private var moving = false
    private var active = false
    private var level: CGFloat = 0
    private var pitchBase: CGFloat = 0
    private var inflection: CGFloat = 0
    private var lastLevel: Double = 0
    private var clock: CADisplayLink?
    private var poses: [UIImage] = []
    private var pose = 0
    private var blink = 0.0
    private var glance = 0.0
    private var direction = 1
    private var rate = 1.0
    private var curiosity = 0.5
    private var expressiveness = 0.5
    private var phase = VoiceStageState.Phase.ready
    private var stance = SIMD3<Double>.zero
    private var velocity = SIMD3<Double>.zero
    private var target = SIMD3<Double>.zero
    private var previous = 0.0
    private var syllable = 0.0
    private var wavesBuilt = false
    private var identityKey = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear

        let ref = Self.referenceSide
        contentRoot.bounds = CGRect(x: 0, y: 0, width: ref, height: ref)
        addSubview(contentRoot)

        aura.bounds = CGRect(x: 0, y: 0, width: ref, height: ref)
        aura.center = CGPoint(x: ref * 0.5, y: ref * 0.5)
        contentRoot.addSubview(aura)

        if let rim {
            rim.frame = CGRect(x: 0, y: 0, width: ref, height: ref)
            contentRoot.addSubview(rim)
        }

        face.bounds = CGRect(x: 0, y: 0, width: ref * 0.68, height: ref * 0.68)
        face.center = CGPoint(x: ref * 0.5, y: ref * 0.5)
        face.contentMode = .scaleAspectFit
        face.layer.shadowColor = UIColor.black.cgColor
        face.layer.shadowOpacity = 0.20
        face.layer.shadowOffset = CGSize(width: 0, height: 10)
        face.layer.shadowRadius = 16
        contentRoot.addSubview(face)

        for (index, wave) in waves.enumerated() {
            wave.fillColor = UIColor.white.withAlphaComponent(index == 0 ? 0.14 : 0.22).cgColor
            wave.frame = aura.bounds
            aura.layer.addSublayer(wave)
        }
        buildUnitWavesIfNeeded()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(bounds.width, bounds.height)
        guard side > 1 else { return }
        let scale = side / Self.referenceSide
        contentRoot.center = CGPoint(x: bounds.midX, y: bounds.midY)
        contentRoot.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    func prepare(_ profile: BotProfile) {
        let key = "\(profile.character.rawValue)|\(profile.tint?.rawValue ?? "")|\(profile.dna?.description ?? "")"
        guard key != identityKey else { return }
        identityKey = key
        func trait(_ key: String) -> Double { Double(min(100, max(0, profile.dna?[key] ?? 50))) / 100 }
        rate = 0.76 + trait("work") * 0.44
        curiosity = trait("curiosity")
        expressiveness = (trait("communication") + trait("humor")) / 2
        pose = 0
        poses = []
        if profile.character == .cloud {
            poses = (0...12).map { profile.avatar(size: 146, pose: $0) }
            if face.image == nil, let first = poses.first {
                face.image = first
            }
        }
    }

    func setImage(_ image: UIImage, animated: Bool) {
        if face.image === image { return }
        if animated && face.image != nil {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.24
            face.layer.add(fade, forKey: "recipient")
        }
        face.image = image
    }

    func apply(phase: VoiceStageState.Phase) {
        self.phase = phase
        switch phase {
        case .listening: target = [0.24, 0.38, 0.36]
        case .thinking: target = [-0.72, 0.23, -0.45]
        case .speaking, .reviewing: target = [0.0, 0.14, 0.10]
        default: target = .zero
        }
        updateAuraTint(for: phase)
    }

    func update(_ phase: VoiceStageState.Phase, animated: Bool) {
        self.phase = phase
        updateAuraTint(for: phase)
        let energized = phase == .listening || phase == .speaking
        guard animated != moving || energized != active else { return }
        rim?.isPaused = !animated || !energized || VoiceLanguages.constrained
        rim?.isHidden = rim?.isPaused ?? true
        active = energized
        moving = animated
        runClock()
        if !energized { updateLevel(0) }
        updateWaveSpeed()
    }

    func speechBoundary() {
        syllable = CACurrentMediaTime()
    }

    func updateLevel(_ fraction: CGFloat, pitch: CGFloat = 0) {
        if pitch > 0 {
            pitchBase = pitchBase == 0 ? pitch : 0.94 * pitchBase + 0.06 * pitch
            inflection += 0.28 * (max(-1, min(1, log2(pitch / pitchBase) * 2)) - inflection)
        } else {
            inflection *= 0.75
        }
        let input = min(1, max(0, fraction))
        level = input == 0 ? 0 : level + (input - level) * (input > level ? 0.54 : 0.28)
        rim?.energy = Float(level)
        lastLevel = CACurrentMediaTime()
    }

    func stopRendering() {
        clock?.invalidate()
        clock = nil
        rim?.isPaused = true
    }

    private func updateAuraTint(for phase: VoiceStageState.Phase) {
        let base: UIColor
        switch phase {
        case .listening: base = .systemMint
        case .speaking: base = .white
        case .thinking, .preparing: base = UIColor(red: 0.74, green: 0.78, blue: 1.0, alpha: 1)
        case .paused, .blocked, .failed: base = .systemGray2
        case .ready, .reviewing: base = .white
        }
        let activeScale: CGFloat = (phase == .listening || phase == .speaking) ? 1.0 : 0.65
        waves[0].fillColor = base.withAlphaComponent(0.14 * activeScale).cgColor
        waves[1].fillColor = base.withAlphaComponent(0.22 * activeScale).cgColor
    }

    private func runClock() {
        guard moving, window != nil else {
            clock?.invalidate()
            clock = nil
            if !moving {
                face.transform = .identity
                if !poses.isEmpty { face.image = poses[0]; pose = 0 }
            }
            return
        }
        if let clock {
            clock.preferredFrameRateRange = .init(minimum: 30, maximum: 120, preferred: active ? 120 : 30)
            return
        }
        previous = CACurrentMediaTime()
        if blink == 0 { blink = previous + Double.random(in: 1.2...3.4) }
        if glance == 0 { glance = previous + Double.random(in: 0.7...2.0) }
        let link = CADisplayLink(target: self, selector: #selector(frameStep(_:)))
        link.preferredFrameRateRange = .init(minimum: 30, maximum: 120, preferred: active ? 120 : 30)
        link.add(to: .main, forMode: .common)
        clock = link
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        runClock()
    }

    @objc private func frameStep(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = max(0, min(0.05, now - previous))
        previous = now
        let t = now * rate
        let breath = sin(t * 1.41 + 0.45 * sin(t * 0.49)) + 0.21 * sin(t * 2.17)
        velocity += ((target - stance) * 68 - velocity * 15) * dt
        stance += velocity * dt
        let sound = (phase == .listening || phase == .speaking) ? Double(level) * exp(-max(0, now - lastLevel - 0.09) * 9) : 0
        let word = phase == .speaking ? exp(-max(0, now - syllable) * 9) : 0
        let tilt = stance.x * (0.055 + curiosity * 0.055) + 0.018 * sin(t * 0.79)
        let lift = 2.7 * breath + stance.y * (3 + 3 * expressiveness) + sound * (1 + Double(inflection) * 1.6)
        let strain = 0.009 * breath + 0.017 * stance.z + 0.012 * word
        face.transform = CGAffineTransform(translationX: sin(t * 0.67) * 1.8, y: -lift)
            .rotated(by: tilt)
            .scaledBy(x: 1 - strain * 0.65, y: 1 + strain)
        face.layer.shadowRadius = 15 + lift * 0.45
        let auraScale = 1.0 + sound * 0.14
        aura.transform = CGAffineTransform(rotationAngle: tilt * 1.6)
            .translatedBy(x: 0, y: -lift * 0.55)
            .scaledBy(x: auraScale, y: auraScale)
        guard !poses.isEmpty else { return }
        var next = 0
        if now >= blink {
            let step = Int((now - blink) * 30)
            if step < 5 { next = [10, 11, 12, 11, 10][step] }
            else { blink = now + Double.random(in: 2.3...6.5) / rate }
        } else if now >= glance {
            let age = now - glance
            if age > 0.84 {
                direction = Bool.random() ? 1 : -1
                glance = now + Double.random(in: 1.3...4.4) / (0.65 + curiosity)
            } else if phase != .listening {
                let n = Int(min(1, min(age, 0.84 - age) * 5) * 4)
                if n > 0 { next = n + ((phase == .thinking || direction < 0) ? 5 : 0) }
            }
        }
        if pose != next { pose = next; face.image = poses[next] }
    }

    private func buildUnitWavesIfNeeded() {
        guard !wavesBuilt else { return }
        wavesBuilt = true
        let ref = Self.referenceSide
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, wave) in waves.enumerated() {
            let radius = ref * (i == 0 ? 0.46 : 0.405)
            wave.path = unitContour(radius, phase: CGFloat(i), center: CGPoint(x: ref * 0.5, y: ref * 0.5))
        }
        CATransaction.commit()
    }

    private func updateWaveSpeed() {
        let ref = Self.referenceSide
        let center = CGPoint(x: ref * 0.5, y: ref * 0.5)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (i, wave) in waves.enumerated() {
            let radius = ref * (i == 0 ? 0.46 : 0.405)
            let sign: CGFloat = i == 0 ? 1 : -1
            if !moving {
                wave.removeAnimation(forKey: "wave")
                continue
            }
            let targetDuration = (active ? 2.4 : 7.2) + Double(i) * 0.75
            if let existing = wave.animation(forKey: "wave"), abs(existing.duration - targetDuration) < 0.05 {
                continue
            }
            let animation = CAKeyframeAnimation(keyPath: "path")
            animation.values = (0...16).map { step in
                unitContour(radius, phase: CGFloat(i) + sign * CGFloat(step) * .pi / 8, center: center)
            }
            animation.duration = targetDuration
            animation.repeatCount = .infinity
            wave.add(animation, forKey: "wave")
        }
    }

    private func unitContour(_ radius: CGFloat, phase: CGFloat, center: CGPoint) -> CGPath {
        let path = CGMutablePath()
        let points = (0..<32).map { i -> CGPoint in
            let angle = CGFloat(i) * .pi / 16
            let offset = 0.056 * cos(3 * angle + phase) + 0.029 * sin(5 * angle - phase)
            let length = radius * (1 + offset)
            return CGPoint(x: center.x + cos(angle) * length, y: center.y + sin(angle) * length)
        }
        for index in points.indices {
            let a = points[index]
            let b = points[(index + 1) % points.count]
            let midpoint = CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
            if index == 0 { path.move(to: midpoint) }
            else { path.addQuadCurve(to: midpoint, control: a) }
        }
        path.addQuadCurve(to: CGPoint(x: (points[0].x + points[1].x) * 0.5, y: (points[0].y + points[1].y) * 0.5), control: points[0])
        path.closeSubpath()
        return path
    }
}

/// Translucent Metal interference ring hosted inside `SharedDotAvatarView`.
private final class SharedVoiceSpectrum: MTKView {
    private var pipeline: MTLRenderPipelineState?
    private var queue: MTLCommandQueue?
    var energy: Float = 0

    static func make() -> SharedVoiceSpectrum? {
        guard let gpu = MTLCreateSystemDefaultDevice(), !VoiceLanguages.constrained else { return nil }
        let view = SharedVoiceSpectrum(frame: .zero, device: gpu)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.isOpaque = false
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.preferredFramesPerSecond = 30
        view.isPaused = true
        view.queue = gpu.makeCommandQueue()
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct Point { float4 pos [[position]]; float2 uv; };
        vertex Point ringVertex(uint i [[vertex_id]]) {
            float2 uv = float2(i == 1 ? 3.0 : -1.0, i == 2 ? 3.0 : -1.0);
            return {float4(uv, 0, 1), uv};
        }
        fragment half4 ringFragment(Point p [[stage_in]], constant float2 &data [[buffer(0)]]) {
            float a = atan2(p.uv.y,p.uv.x), t = data.x, v = data.y;
            float ripple = sin(5*a + t*2) * cos(3*a - t);
            float r = length(p.uv) - .79 - (.025 + .105*v)*ripple;
            float alpha = (.20 + .58*v)*exp(-abs(r)*52.0);
            return half4(half3(.74, .93, 1.0)*half(alpha),half(alpha));
        }
        """
        gpu.makeLibrary(source: source, options: nil) { [weak view] library, _ in
            guard let library else { return }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "ringVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "ringFragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            let state = try? gpu.makeRenderPipelineState(descriptor: descriptor)
            Task { @MainActor [weak view] in view?.pipeline = state }
        }
        return view
    }

    override func draw(_ rect: CGRect) {
        guard let pipeline, let buffer = queue?.makeCommandBuffer(), let pass = currentRenderPassDescriptor,
              let frame = currentDrawable, let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        var data = SIMD2<Float>(Float(CACurrentMediaTime().truncatingRemainder(dividingBy: 2 * .pi)), energy)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&data, length: MemoryLayout.size(ofValue: data), index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(frame)
        buffer.commit()
    }
}

// MARK: - iOS Native System Picture-in-Picture Video Call View Controller

final class DotSystemPiPViewController: AVPictureInPictureVideoCallViewController {
    private let backdropLayer = CAGradientLayer()
    private let avatarView = SharedDotAvatarView()
    private let titleLabel = UILabel()
    private let statusLabel = UILabel()
    private var preparedID: String?

    override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = CGSize(width: 192, height: 248)
        view.backgroundColor = UIColor(white: 0.08, alpha: 1)

        backdropLayer.colors = [
            UIColor(red: 0.11, green: 0.12, blue: 0.16, alpha: 1).cgColor,
            UIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1).cgColor,
        ]
        backdropLayer.startPoint = CGPoint(x: 0.2, y: 0)
        backdropLayer.endPoint = CGPoint(x: 0.8, y: 1)
        view.layer.addSublayer(backdropLayer)

        view.addSubview(avatarView)

        titleLabel.font = .face(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        view.addSubview(titleLabel)

        statusLabel.font = .digits(ofSize: 12, weight: .medium)
        statusLabel.textColor = UIColor.white.withAlphaComponent(0.72)
        statusLabel.textAlignment = .center
        view.addSubview(statusLabel)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdropLayer.frame = view.bounds
        CATransaction.commit()

        let w = view.bounds.width
        let h = view.bounds.height
        let avatarSide = min(w * 0.72, h * 0.56)
        avatarView.frame = CGRect(
            x: (w - avatarSide) * 0.5,
            y: max(14, h * 0.14),
            width: avatarSide,
            height: avatarSide
        )
        titleLabel.frame = CGRect(x: 10, y: avatarView.frame.maxY + 6, width: w - 20, height: 20)
        statusLabel.frame = CGRect(x: 10, y: titleLabel.frame.maxY + 2, width: w - 20, height: 16)
    }

    func apply(state: VoiceStageState) {
        if preparedID != (state.selectedID ?? "__default__") {
            preparedID = state.selectedID ?? "__default__"
            let dot = state.selectedID.flatMap { id in state.dots.first { $0.id == id } }
            var identity = dot?.character ?? BotProfile.current
            if let dot { identity.dna = dot.dna }
            avatarView.prepare(identity)
        }
        avatarView.setImage(state.portrait, animated: false)
        avatarView.apply(phase: state.phase)
        avatarView.update(state.phase, animated: !UIAccessibility.isReduceMotionEnabled)
        titleLabel.text = state.title
        statusLabel.text = state.elapsed.isEmpty ? phaseLabel(state.phase) : state.elapsed
    }

    func updateAudio(level: CGFloat, pitch: CGFloat) {
        avatarView.updateLevel(level, pitch: pitch)
    }

    private func phaseLabel(_ phase: VoiceStageState.Phase) -> String {
        switch phase {
        case .listening: return L10n.string("voice.widget.phase.listening", table: .voice)
        case .speaking: return L10n.string("voice.voice_stage.speaking", table: .voice)
        case .thinking, .preparing: return L10n.string("voice.voice_stage.thinking", table: .voice)
        case .paused: return L10n.string("voice.voice_stage.paused", table: .voice)
        default: return ""
        }
    }
}

// MARK: - Unified Persistent Liquid Glass Morph Portal View

/// Single window-level pass-through portal hosting BOTH the full-screen `VoiceStage`
/// and the floating Apple Liquid Glass In-App PiP card with ONE continuously running
/// `SharedDotAvatarView`. Eliminates modal dismiss flashes, avatar re-initialization,
/// and offscreen mask passes while supporting 120Hz interruptible spring transitions.
final class VoiceCallPortalView: UIView, UIGestureRecognizerDelegate {
    enum Corner: CaseIterable, Equatable {
        case topLeading, topTrailing, bottomLeading, bottomTrailing
    }

    enum SizeClass: Equatable {
        case compact
        case expanded
    }

    var onRequestExpand: ((CGFloat) -> Void)?
    var onRequestMinimize: ((CGFloat) -> Void)?
    var onToggleMute: (() -> Void)?
    var onEndCall: (() -> Void)?
    var onPiPBoundsChanged: ((UIView) -> Void)?

    // Exposed shared avatar session owned permanently for the call's lifetime
    let sharedAvatar = SharedDotAvatarView()

    private(set) var corner: Corner = .topTrailing
    private(set) var sizeClass: SizeClass = .compact
    private(set) var stashedEdge: UIRectEdge? = nil

    // Single morphing container
    let morphCard = UIView()
    private let shadowShell = UIView()
    private let clipShell = UIView()
    private let fullScreenHost = UIView()
    private let glassView = UIVisualEffectView(effect: nil)
    private let rimLayer = CAShapeLayer()
    private let pipChrome = UIView()

    // PiP Chrome elements
    private let liveDot = UIView()
    private let elapsedLabel = UILabel()
    private let captionLabel = UILabel()
    private let controlsStack = UIStackView()
    private let muteButton = UIButton(type: .system)
    private let expandButton = UIButton(type: .system)
    private let endButton = UIButton(type: .system)
    private let stashChevron = UIImageView()
    private let stashEqBars = [UIView(), UIView(), UIView()]

    // Hosted full-screen VoiceStage (never removed from window until call ends)
    private weak var hostedStage: VoiceStage?

    // 120Hz ProMotion Spring Physics State
    private var physicsLink: CADisplayLink?
    private var lastPhysicsTimestamp: CFTimeInterval = 0
    private var morphSpring = SpatialSpring1D(value: 0, target: 0, stiffness: 340, damping: 31.5)
    private var centerXSpring = SpatialSpring1D(value: 0, target: 0, stiffness: 285, damping: 26.5, restEpsilon: 0.25, velocityEpsilon: 1.5)
    private var centerYSpring = SpatialSpring1D(value: 0, target: 0, stiffness: 285, damping: 26.5, restEpsilon: 0.25, velocityEpsilon: 1.5)
    private var widthSpring = SpatialSpring1D(value: 128, target: 128, stiffness: 320, damping: 29.0, restEpsilon: 0.25, velocityEpsilon: 1.5)
    private var heightSpring = SpatialSpring1D(value: 158, target: 158, stiffness: 320, damping: 29.0, restEpsilon: 0.25, velocityEpsilon: 1.5)
    private var stashProgressSpring = SpatialSpring1D(value: 0, target: 0, stiffness: 330, damping: 30.0)

    private var pipInitialized = false
    private var activeKeyboardHeight: CGFloat = 0
    private var isDraggingPiP = false
    private var isPullingFullScreen = false
    private var dragOriginCenter: CGPoint = .zero
    private var lastDragQuadrant: Corner?
    private var insideEdgeResistanceZone = false
    private var pullThresholdCrossed = false
    private var lastRenderedCardFrame: CGRect = .zero
    /// Where the small window is, for others to keep clear of it.
    var smallFrame: CGRect? { morphSpring.target == 1 && window != nil && !isHidden ? convert(lastRenderedCardFrame, to: nil) : nil }
    private var lastAvatarID: String?

    var currentMorphProgress: CGFloat { morphSpring.value }
    var targetMorphProgress: CGFloat { morphSpring.target }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false

        addSubview(morphCard)
        morphCard.backgroundColor = .clear
        morphCard.clipsToBounds = false

        shadowShell.backgroundColor = .clear
        shadowShell.layer.shadowColor = UIColor.black.cgColor
        shadowShell.layer.shadowOpacity = 0.28
        shadowShell.layer.shadowRadius = 22
        shadowShell.layer.shadowOffset = CGSize(width: 0, height: 10)
        morphCard.addSubview(shadowShell)

        clipShell.backgroundColor = .clear
        clipShell.clipsToBounds = true
        clipShell.layer.cornerCurve = .continuous
        morphCard.addSubview(clipShell)

        fullScreenHost.backgroundColor = .clear
        clipShell.addSubview(fullScreenHost)

        glassView.clipsToBounds = true
        glassView.layer.cornerCurve = .continuous
        glassView.isUserInteractionEnabled = false
        applyGlassMaterial()
        clipShell.addSubview(glassView)

        rimLayer.fillColor = UIColor.clear.cgColor
        rimLayer.lineWidth = 0.85
        clipShell.layer.addSublayer(rimLayer)

        // Shared Avatar sits permanently inside clipShell so it glides continuously from Full Screen <-> PiP
        clipShell.addSubview(sharedAvatar)

        pipChrome.backgroundColor = .clear
        clipShell.addSubview(pipChrome)

        liveDot.layer.cornerRadius = 3.5
        liveDot.backgroundColor = .systemGreen
        pipChrome.addSubview(liveDot)

        elapsedLabel.font = .digits(ofSize: 11.5, weight: .semibold)
        elapsedLabel.textColor = .label
        pipChrome.addSubview(elapsedLabel)

        captionLabel.font = .face(ofSize: 11, weight: .regular)
        captionLabel.textColor = .secondaryLabel
        captionLabel.textAlignment = .center
        captionLabel.numberOfLines = 2
        captionLabel.isHidden = true
        pipChrome.addSubview(captionLabel)

        controlsStack.axis = .horizontal
        controlsStack.alignment = .center
        controlsStack.distribution = .equalSpacing
        controlsStack.spacing = 8

        configureMiniButton(muteButton, symbol: "mic.fill", tint: .label, bg: UIColor.label.withAlphaComponent(0.10))
        configureMiniButton(expandButton, symbol: "arrow.up.left.and.arrow.down.right", tint: .label, bg: UIColor.label.withAlphaComponent(0.10))
        configureMiniButton(endButton, symbol: "phone.down.fill", tint: .white, bg: .systemRed)

        muteButton.addAction(UIAction { [weak self] _ in self?.onToggleMute?() }, for: .touchUpInside)
        expandButton.addAction(UIAction { [weak self] _ in self?.onRequestExpand?(0) }, for: .touchUpInside)
        endButton.addAction(UIAction { [weak self] _ in self?.onEndCall?() }, for: .touchUpInside)

        controlsStack.addArrangedSubview(muteButton)
        controlsStack.addArrangedSubview(expandButton)
        controlsStack.addArrangedSubview(endButton)
        pipChrome.addSubview(controlsStack)

        stashChevron.contentMode = .scaleAspectFit
        stashChevron.tintColor = UIColor.label.withAlphaComponent(0.80)
        stashChevron.alpha = 0
        pipChrome.addSubview(stashChevron)

        for bar in stashEqBars {
            bar.layer.cornerRadius = 1.1
            bar.backgroundColor = .systemMint
            bar.alpha = 0
            pipChrome.addSubview(bar)
        }

        // PiP gestures on morphCard (gated to PiP mode via delegate)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handlePiPTap))
        tap.delegate = self
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handlePiPDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        tap.require(toFail: doubleTap)
        morphCard.addGestureRecognizer(tap)
        morphCard.addGestureRecognizer(doubleTap)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePiPPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        morphCard.addGestureRecognizer(pan)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.applyGlassMaterial()
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAccessibilityChange),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
            object: nil
        )
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        physicsLink?.invalidate()
    }

    // MARK: - Hosting & State Sync

    func mount(stage: VoiceStage) {
        hostedStage = stage
        stage.usesExternalSharedAvatar = true
        stage.onInteractivePull = { [weak self] phase, translationY, velocityY in
            self?.handleFullScreenInteractivePull(phase: phase, translationY: translationY, velocityY: velocityY)
        }
        if stage.superview !== fullScreenHost {
            fullScreenHost.addSubview(stage)
        }
        stage.frame = bounds
        stage.layoutIfNeeded()
        syncPiPAnchorTargets(snapImmediately: !pipInitialized)
        pipInitialized = true
        applyVisualState()
    }

    func apply(state: VoiceStageState, muted: Bool) {
        let key = state.selectedID ?? "__default__"
        if lastAvatarID != key {
            lastAvatarID = key
            let dot = state.selectedID.flatMap { id in state.dots.first { $0.id == id } }
            var identity = dot?.character ?? BotProfile.current
            if let dot { identity.dna = dot.dna }
            sharedAvatar.prepare(identity)
            sharedAvatar.setImage(state.portrait, animated: false)
        }
        sharedAvatar.apply(phase: state.phase)
        let animate = window != nil && !UIAccessibility.isReduceMotionEnabled && !ProcessInfo.processInfo.isLowPowerModeEnabled && !VoiceLanguages.constrained && UIApplication.shared.applicationState == .active
        sharedAvatar.update(state.phase, animated: animate)

        elapsedLabel.text = state.elapsed.isEmpty ? state.title : state.elapsed
        captionLabel.text = state.caption
        captionLabel.isHidden = sizeClass == .compact || stashedEdge != nil || state.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let liveColor: UIColor = muted ? .systemOrange : (state.phase == .listening ? .systemMint : state.phase == .speaking ? .systemGreen : UIColor.label.withAlphaComponent(0.55))
        liveDot.backgroundColor = liveColor
        for bar in stashEqBars {
            bar.backgroundColor = liveColor
        }

        var muteConfig = muteButton.configuration ?? .filled().typed
        muteConfig.image = UIImage(icon: muted ? "mic.slash.fill" : "mic.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        )
        muteConfig.baseBackgroundColor = muted ? .systemOrange : UIColor.label.withAlphaComponent(0.10)
        muteConfig.baseForegroundColor = muted ? .white : .label
        muteButton.configuration = muteConfig
    }

    func updateAudio(level: CGFloat, pitch: CGFloat) {
        sharedAvatar.updateLevel(level, pitch: pitch)
        guard stashedEdge != nil else { return }
        let clamped = min(max(level, 0), 1)
        let heights: [CGFloat] = [
            5.0 + clamped * 6.5,
            8.0 + clamped * 10.5,
            5.0 + clamped * 7.5,
        ]
        for (idx, bar) in stashEqBars.enumerated() {
            var frame = bar.frame
            let midY = frame.midY
            frame.size.height = heights[idx]
            frame.origin.y = midY - heights[idx] * 0.5
            bar.frame = frame
        }
    }

    func speechBoundary() {
        sharedAvatar.speechBoundary()
    }

    // MARK: - Interruptible & Reversible Transitions

    func setPresentation(minimized: Bool, animated: Bool, initialVelocity: CGFloat = 0, playHaptic: Bool = true) {
        isPullingFullScreen = false
        if minimized {
            stashedEdge = nil
            stashProgressSpring.target = 0
            syncPiPAnchorTargets(snapImmediately: !pipInitialized)
            pipInitialized = true
        }
        let target: CGFloat = minimized ? 1.0 : 0.0
        if minimized {
            morphSpring.stiffness = 340
            morphSpring.damping = 31.5
        } else {
            morphSpring.stiffness = 365
            morphSpring.damping = 34.0
        }
        morphSpring.target = target
        if initialVelocity != 0 {
            morphSpring.velocity = initialVelocity
        }

        if playHaptic && !UIAccessibility.isReduceMotionEnabled {
            if minimized {
                VoicePiPHaptics.playMinimizeToPiP(velocity: initialVelocity * 300)
            } else {
                VoicePiPHaptics.playExpandToFullScreen(velocity: initialVelocity * 300)
            }
        }

        if !animated || UIAccessibility.isReduceMotionEnabled {
            morphSpring.snap(to: target)
            stashProgressSpring.snap(to: stashedEdge != nil ? 1.0 : 0.0)
            syncPiPAnchorTargets(snapImmediately: true)
            applyVisualState()
            stopPhysicsLoopIfSettled()
        } else {
            startPhysicsLoop()
        }
    }

    func updateKeyboardAvoidance(height: CGFloat, animated: Bool) {
        activeKeyboardHeight = height
        syncPiPAnchorTargets(snapImmediately: !animated || UIAccessibility.isReduceMotionEnabled)
        if animated && !UIAccessibility.isReduceMotionEnabled {
            startPhysicsLoop()
        } else {
            applyVisualState()
        }
    }

    func prepareForDismissal() {
        hostedStage?.onInteractivePull = nil
        onPiPBoundsChanged = nil
        isUserInteractionEnabled = false
        stopPhysicsLoop()
    }

    func teardown() {
        prepareForDismissal()
        sharedAvatar.stopRendering()
    }

    // MARK: - Interactive Full-Screen Pull-Down Directly Into PiP

    private func handleFullScreenInteractivePull(phase: UIGestureRecognizer.State, translationY: CGFloat, velocityY: CGFloat) {
        let travel: CGFloat = max(240, bounds.height * 0.34)
        switch phase {
        case .began:
            isPullingFullScreen = true
            pullThresholdCrossed = false
            stashedEdge = nil
            stashProgressSpring.snap(to: 0)
            syncPiPAnchorTargets(snapImmediately: true)
            stopPhysicsLoop()
        case .changed:
            let progress: CGFloat
            if translationY >= 0 {
                let raw = translationY / travel
                progress = raw <= 0.85 ? raw : 0.85 + SpatialSpring1D.rubberBand(raw - 0.85, limit: 0.15)
            } else {
                progress = SpatialSpring1D.rubberBand(translationY / travel, limit: 0.06)
            }
            if !pullThresholdCrossed && progress > 0.26 {
                pullThresholdCrossed = true
                VoicePiPHaptics.playQuadrantZoneCross(speed: abs(velocityY))
            } else if pullThresholdCrossed && progress < 0.18 {
                pullThresholdCrossed = false
            }
            morphSpring.value = progress
            morphSpring.target = progress
            morphSpring.velocity = 0
            applyVisualState()
        case .ended, .cancelled, .failed:
            isPullingFullScreen = false
            let shouldMinimize = (phase == .ended) && (morphSpring.value > 0.24 || (velocityY > 650 && translationY > 24))
            let normalizedVelocity = min(max(velocityY / travel, -4.5), 6.0)
            if shouldMinimize {
                onRequestMinimize?(normalizedVelocity)
            } else {
                setPresentation(minimized: false, animated: true, initialVelocity: normalizedVelocity, playHaptic: false)
            }
        default:
            break
        }
    }

    // MARK: - Touch Pass-Through

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
        // While Full Screen (or returning near Full Screen), portal owns full-screen touch space.
        if morphSpring.target < 0.5 && morphSpring.value < 0.45 && !isPullingFullScreen {
            return super.hitTest(point, with: event)
        }
        // In PiP mode (or minimizing toward PiP), ONLY capture touches on the morphCard (with ergonomic slop when stashed).
        let cardPoint = convert(point, to: morphCard)
        let slop: CGFloat = stashedEdge != nil ? -10 : -4
        if morphCard.bounds.insetBy(dx: slop, dy: slop).contains(cardPoint) {
            return morphCard.hitTest(cardPoint, with: event) ?? morphCard
        }
        return nil
    }

    // MARK: - Layout & Geometry

    override func layoutSubviews() {
        super.layoutSubviews()
        if let stage = hostedStage, stage.bounds.size != bounds.size {
            stage.bounds = CGRect(origin: .zero, size: bounds.size)
            stage.center = CGPoint(x: bounds.midX, y: bounds.midY)
            stage.layoutIfNeeded()
        }
        if !isDraggingPiP {
            syncPiPAnchorTargets(snapImmediately: !pipInitialized || physicsLink == nil)
            pipInitialized = true
        }
        applyVisualState()
    }

    private func preferredPiPSize() -> CGSize {
        if stashedEdge != nil {
            // Extra 16pt extends past screen bezel so iOS 26 UIGlassEffect's outer edge sits off-screen cleanly.
            return CGSize(width: 48, height: 64)
        }
        let isPad = bounds.width >= 600
        switch sizeClass {
        case .compact:
            return isPad ? CGSize(width: 146, height: 178) : CGSize(width: 128, height: 158)
        case .expanded:
            return isPad ? CGSize(width: 204, height: 248) : CGSize(width: 174, height: 214)
        }
    }

    private func safeAnchorBounds(for size: CGSize) -> (minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat) {
        let safe = safeAreaInsets
        let margin: CGFloat = bounds.width >= 600 ? 20 : 14
        let minX = safe.left + margin + size.width * 0.5
        let maxX = max(minX, bounds.width - safe.right - margin - size.width * 0.5)
        let minY = safe.top + 10 + size.height * 0.5
        let bottomObstruction = max(safe.bottom + 84, activeKeyboardHeight + 16)
        let maxY = max(minY, bounds.height - bottomObstruction - size.height * 0.5)
        return (minX, maxX, minY, maxY)
    }

    private func anchorCenter(for corner: Corner, size: CGSize) -> CGPoint {
        let limits = safeAnchorBounds(for: size)
        if let stashedEdge {
            let currentY = pipInitialized ? centerYSpring.value : limits.minY
            let y = min(max(currentY, limits.minY), limits.maxY)
            let overhang: CGFloat = 16
            if stashedEdge == .left {
                return CGPoint(x: size.width * 0.5 - overhang, y: y)
            } else {
                return CGPoint(x: bounds.width - size.width * 0.5 + overhang, y: y)
            }
        }
        switch corner {
        case .topLeading: return CGPoint(x: limits.minX, y: limits.minY)
        case .topTrailing: return CGPoint(x: limits.maxX, y: limits.minY)
        case .bottomLeading: return CGPoint(x: limits.minX, y: limits.maxY)
        case .bottomTrailing: return CGPoint(x: limits.maxX, y: limits.maxY)
        }
    }

    private func syncPiPAnchorTargets(snapImmediately: Bool) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let size = preferredPiPSize()
        let center = anchorCenter(for: corner, size: size)
        if snapImmediately {
            centerXSpring.snap(to: center.x)
            centerYSpring.snap(to: center.y)
            widthSpring.snap(to: size.width)
            heightSpring.snap(to: size.height)
            stashProgressSpring.snap(to: stashedEdge != nil ? 1.0 : 0.0)
        } else {
            centerXSpring.target = center.x
            centerYSpring.target = center.y
            widthSpring.target = size.width
            heightSpring.target = size.height
            stashProgressSpring.target = stashedEdge != nil ? 1.0 : 0.0
        }
    }

    private var displayCornerRadius: CGFloat {
        // Match physical device screen corner radius smoothly so Full Screen -> PiP has zero radius pop.
        let key = "displayCornerRadius"
        if let screen = window?.screen, screen.responds(to: NSSelectorFromString("_\(key)")),
           let value = screen.value(forKey: "_\(key)") as? CGFloat, value > 0 {
            return value
        }
        return safeAreaInsets.bottom > 0 ? 48 : 18
    }

    // MARK: - 120Hz Frame-Synchronized Physics Loop & Continuous Visual Projection

    private func startPhysicsLoop() {
        guard physicsLink == nil else { return }
        lastPhysicsTimestamp = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(stepPhysics(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        physicsLink = link
    }

    private func stopPhysicsLoop() {
        physicsLink?.invalidate()
        physicsLink = nil
    }

    private func stopPhysicsLoopIfSettled() {
        let allSettled = morphSpring.isSettled
            && centerXSpring.isSettled
            && centerYSpring.isSettled
            && widthSpring.isSettled
            && heightSpring.isSettled
            && stashProgressSpring.isSettled
        if allSettled && !isDraggingPiP && !isPullingFullScreen {
            stopPhysicsLoop()
            onPiPBoundsChanged?(morphCard)
        }
    }

    @objc private func stepPhysics(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = CGFloat(min(max(now - lastPhysicsTimestamp, 1.0 / 240.0), 1.0 / 30.0))
        lastPhysicsTimestamp = now

        if !isPullingFullScreen {
            morphSpring.step(dt: dt)
        }
        if !isDraggingPiP {
            centerXSpring.step(dt: dt)
            centerYSpring.step(dt: dt)
        }
        widthSpring.step(dt: dt)
        heightSpring.step(dt: dt)
        stashProgressSpring.step(dt: dt)

        applyVisualState()
        stopPhysicsLoopIfSettled()
    }

    private func applyVisualState() {
        guard bounds.width > 0, bounds.height > 0 else { return }

        let pRaw = morphSpring.value
        let p = min(max(pRaw, 0), 1)
        let stashP = min(max(stashProgressSpring.value, 0), 1)

        // 1. Interpolate unified morphCard geometry between Full Screen and PiP frame.
        let fullCenter = CGPoint(x: bounds.midX, y: bounds.midY)
        let fullSize = bounds.size
        let pipCenter = CGPoint(x: centerXSpring.value, y: centerYSpring.value)
        let pipSize = CGSize(width: max(32, widthSpring.value), height: max(48, heightSpring.value))

        // Preserve slight natural spring overshoot/undershoot cleanly.
        let cardCenter = CGPoint(
            x: fullCenter.x + (pipCenter.x - fullCenter.x) * pRaw,
            y: fullCenter.y + (pipCenter.y - fullCenter.y) * pRaw
        )
        let cardSize = CGSize(
            width: max(32, fullSize.width + (pipSize.width - fullSize.width) * pRaw),
            height: max(48, fullSize.height + (pipSize.height - fullSize.height) * pRaw)
        )
        let cardFrame = CGRect(
            x: cardCenter.x - cardSize.width * 0.5,
            y: cardCenter.y - cardSize.height * 0.5,
            width: cardSize.width,
            height: cardSize.height
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        morphCard.frame = cardFrame
        let cardBounds = morphCard.bounds
        shadowShell.frame = cardBounds
        clipShell.frame = cardBounds
        glassView.frame = cardBounds
        pipChrome.frame = cardBounds

        // 2. Continuous Corner Radius (Screen Corner Radius -> PiP Corner Radius -> Stashed Pill Radius)
        let startRadius = p < 0.002 ? 0 : displayCornerRadius
        let basePiPRadius: CGFloat = sizeClass == .compact ? 24 : 28
        let targetPiPRadius = basePiPRadius + (18 - basePiPRadius) * stashP
        let radiusCurve = SpatialCubicBezier.appleWindow.evaluate(p)
        let cornerRadius = p < 0.002 ? 0 : (startRadius + (targetPiPRadius - startRadius) * radiusCurve)

        clipShell.layer.cornerRadius = cornerRadius
        glassView.layer.cornerRadius = cornerRadius
        shadowShell.alpha = SpatialCubicBezier.glassBloom.evaluate(min(max((p - 0.15) / 0.65, 0), 1))
        if shadowShell.alpha > 0.01 && cardFrame.size != lastRenderedCardFrame.size {
            shadowShell.layer.shadowPath = UIBezierPath(roundedRect: cardBounds, cornerRadius: cornerRadius).cgPath
        }
        lastRenderedCardFrame = cardFrame

        // Hide custom rim when stashed so iOS 26 UIGlassEffect renders a clean bezel-tucked pill with zero stray lines.
        let rimAlpha = Float(SpatialCubicBezier.glassBloom.evaluate(min(max((p - 0.25) / 0.55, 0), 1)) * (1 - stashP))
        rimLayer.isHidden = rimAlpha < 0.01
        if !rimLayer.isHidden {
            rimLayer.opacity = rimAlpha
            rimLayer.frame = cardBounds
            rimLayer.path = UIBezierPath(roundedRect: cardBounds.insetBy(dx: 0.45, dy: 0.45), cornerRadius: cornerRadius).cgPath
        }

        // 3. Staggered Non-Linear Material & Chrome Choreography
        let fsChromeT = 1.0 - SpatialCubicBezier.chromeDissolve.evaluate(min(max(p / 0.38, 0), 1))
        let fsBackdropT = 1.0 - SpatialCubicBezier.appleWindow.evaluate(min(max((p - 0.05) / 0.68, 0), 1))
        let glassT = SpatialCubicBezier.glassBloom.evaluate(min(max((p - 0.12) / 0.60, 0), 1))
        let pipChromeT = SpatialCubicBezier.controlSettle.evaluate(min(max((p - 0.56) / 0.44, 0), 1))

        glassView.alpha = glassT
        glassView.isHidden = glassT < 0.005

        // Keep fullScreenHost pinned in window space so VoiceStage never reflows/distorts while dissolving cleanly.
        fullScreenHost.frame = CGRect(
            x: -cardFrame.minX,
            y: -cardFrame.minY,
            width: bounds.width,
            height: bounds.height
        )
        fullScreenHost.isHidden = fsBackdropT < 0.004 && fsChromeT < 0.004
        fullScreenHost.isUserInteractionEnabled = p < 0.35
        hostedStage?.applyTransitionState(backdropAlpha: fsBackdropT, chromeAlpha: fsChromeT, morphProgress: p)

        // 4. Layout PiP Chrome & Compute PiP Avatar Slot
        let unstashAlpha = pipChromeT * (1.0 - stashP)
        let stashAlpha = pipChromeT * stashP

        pipChrome.isHidden = pipChromeT < 0.005
        pipChrome.isUserInteractionEnabled = p > 0.65

        let w = cardBounds.width
        let h = cardBounds.height
        liveDot.frame = CGRect(x: 12, y: 13, width: 7, height: 7)
        elapsedLabel.frame = CGRect(x: 24, y: 9, width: max(0, w - 34), height: 15)

        let controlsHeight: CGFloat = 32
        let controlsY = h - controlsHeight - 10
        controlsStack.frame = CGRect(x: 12, y: controlsY, width: max(0, w - 24), height: controlsHeight)

        let hasCaption = !captionLabel.isHidden && stashP < 0.2
        let captionHeight: CGFloat = hasCaption ? 28 : 0
        if hasCaption {
            captionLabel.frame = CGRect(x: 10, y: controlsY - captionHeight - 4, width: max(0, w - 20), height: captionHeight)
        }

        let controlScale = 0.88 + 0.12 * unstashAlpha
        liveDot.alpha = unstashAlpha
        elapsedLabel.alpha = unstashAlpha
        captionLabel.alpha = hasCaption ? unstashAlpha : 0
        controlsStack.alpha = unstashAlpha
        controlsStack.transform = CGAffineTransform(scaleX: controlScale, y: controlScale)
        controlsStack.isUserInteractionEnabled = unstashAlpha > 0.5

        // Stash tab layout inside the visible 32pt bezel strip (x: 0...32 right, x: 16...48 left)
        if stashAlpha > 0.005, let edge = stashedEdge {
            let isRight = edge == .right
            let visibleMinX: CGFloat = isRight ? 0 : 16
            stashChevron.image = UIImage(icon: isRight ? "chevron.compact.left" : "chevron.compact.right",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            )
            let chevronX: CGFloat = isRight ? (visibleMinX + 6) : (visibleMinX + 14)
            stashChevron.frame = CGRect(x: chevronX, y: cardBounds.midY - 8.5, width: 12, height: 17)
            stashChevron.alpha = stashAlpha

            let eqOriginX: CGFloat = isRight ? (visibleMinX + 19.5) : (visibleMinX + 4.5)
            let defaultHeights: [CGFloat] = [6, 11, 7]
            for (idx, bar) in stashEqBars.enumerated() {
                if bar.frame.width < 1 {
                    let bh = defaultHeights[idx]
                    bar.frame = CGRect(x: eqOriginX + CGFloat(idx) * 3.2, y: cardBounds.midY - bh * 0.5, width: 2.0, height: bh)
                } else {
                    var bf = bar.frame
                    bf.origin.x = eqOriginX + CGFloat(idx) * 3.2
                    bar.frame = bf
                }
                bar.alpha = stashAlpha
            }
        } else {
            stashChevron.alpha = 0
            for bar in stashEqBars { bar.alpha = 0 }
        }

        // 5. Shared Continuous Avatar Interpolation (Full Screen Slot <-> PiP Slot)
        let fullAvatarInWindow = hostedStage?.avatarSlotFrame(in: self) ?? CGRect(x: bounds.midX - 110, y: bounds.midY - 170, width: 220, height: 220)
        let fullAvatarInCard = CGRect(
            x: fullAvatarInWindow.minX - cardFrame.minX,
            y: fullAvatarInWindow.minY - cardFrame.minY,
            width: fullAvatarInWindow.width,
            height: fullAvatarInWindow.height
        )

        let avatarTop: CGFloat = 26
        let avatarBottom = max(avatarTop + 44, (hasCaption ? captionLabel.frame.minY : controlsY) - 4)
        let pipAvatarSide = max(44, min(w - 24, avatarBottom - avatarTop))
        let pipAvatarInCard = CGRect(
            x: (w - pipAvatarSide) * 0.5,
            y: avatarTop + max(0, (avatarBottom - avatarTop - pipAvatarSide) * 0.5),
            width: pipAvatarSide,
            height: pipAvatarSide
        )

        let avatarEase = p
        let avatarFrame = CGRect(
            x: fullAvatarInCard.minX + (pipAvatarInCard.minX - fullAvatarInCard.minX) * avatarEase,
            y: fullAvatarInCard.minY + (pipAvatarInCard.minY - fullAvatarInCard.minY) * avatarEase,
            width: max(20, fullAvatarInCard.width + (pipAvatarInCard.width - fullAvatarInCard.width) * avatarEase),
            height: max(20, fullAvatarInCard.height + (pipAvatarInCard.height - fullAvatarInCard.height) * avatarEase)
        )
        sharedAvatar.frame = avatarFrame
        sharedAvatar.alpha = 1.0 - stashP
        sharedAvatar.isHidden = stashP > 0.98

        CATransaction.commit()
    }

    // MARK: - PiP Gestures (1:1 Direct Tracking + Velocity-Seeded Spring Release)

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Only activate PiP gestures once minimized (or past halfway minimizing).
        guard morphSpring.value > 0.45 else { return false }
        if let view = touch.view, [muteButton, expandButton, endButton].contains(where: { view === $0 || view.isDescendant(of: $0) }) {
            return false
        }
        return true
    }

    @objc private func handlePiPTap() {
        if stashedEdge != nil {
            stashedEdge = nil
            VoicePiPHaptics.playEdgeStash(stashed: false)
            syncPiPAnchorTargets(snapImmediately: false)
            startPhysicsLoop()
        } else {
            onRequestExpand?(0)
        }
    }

    @objc private func handlePiPDoubleTap() {
        guard stashedEdge == nil else { return }
        sizeClass = (sizeClass == .compact) ? .expanded : .compact
        VoicePiPHaptics.playResizeToggle()
        syncPiPAnchorTargets(snapImmediately: false)
        startPhysicsLoop()
    }

    @objc private func handlePiPPan(_ gesture: UIPanGestureRecognizer) {
        let size = preferredPiPSize()
        let limits = safeAnchorBounds(for: size)

        switch gesture.state {
        case .began:
            isDraggingPiP = true
            // Catch any running snap/morph spring cleanly mid-flight with zero jump!
            centerXSpring.velocity = 0
            centerYSpring.velocity = 0
            dragOriginCenter = CGPoint(x: centerXSpring.value, y: centerYSpring.value)
            lastDragQuadrant = quadrant(for: dragOriginCenter)
            insideEdgeResistanceZone = false
            VoicePiPHaptics.playDragPickup()

            if stashedEdge != nil {
                stashedEdge = nil
                stashProgressSpring.target = 0
                let expandedSize = preferredPiPSize()
                widthSpring.target = expandedSize.width
                heightSpring.target = expandedSize.height
                startPhysicsLoop()
            }

        case .changed:
            let delta = gesture.translation(in: self)
            let rawX = dragOriginCenter.x + delta.x
            let rawY = dragOriginCenter.y + delta.y

            // 1:1 tracking inside safe zone; logarithmic rubber-band resistance beyond vertical/horizontal boundaries.
            let trackedX: CGFloat
            if rawX < limits.minX {
                trackedX = limits.minX + SpatialSpring1D.rubberBand(rawX - limits.minX, limit: 58, coefficient: 0.62)
            } else if rawX > limits.maxX {
                trackedX = limits.maxX + SpatialSpring1D.rubberBand(rawX - limits.maxX, limit: 58, coefficient: 0.62)
            } else {
                trackedX = rawX
            }

            let trackedY: CGFloat
            if rawY < limits.minY {
                trackedY = limits.minY + SpatialSpring1D.rubberBand(rawY - limits.minY, limit: 42, coefficient: 0.48)
            } else if rawY > limits.maxY {
                trackedY = limits.maxY + SpatialSpring1D.rubberBand(rawY - limits.maxY, limit: 42, coefficient: 0.48)
            } else {
                trackedY = rawY
            }

            centerXSpring.snap(to: trackedX)
            centerYSpring.snap(to: trackedY)
            applyVisualState()

            // Semantic Haptic 1: Crossing quadrant midline
            let speed = hypot(gesture.velocity(in: self).x, gesture.velocity(in: self).y)
            let currentQuad = quadrant(for: CGPoint(x: trackedX, y: trackedY))
            if currentQuad != lastDragQuadrant {
                lastDragQuadrant = currentQuad
                VoicePiPHaptics.playQuadrantZoneCross(speed: speed)
            }

            // Semantic Haptic 2: Entering edge-stash resistance threshold (with 18pt hysteresis)
            let leftDepth = limits.minX - rawX
            let rightDepth = rawX - limits.maxX
            let edgeDepth = max(leftDepth, rightDepth)
            if !insideEdgeResistanceZone && edgeDepth > 26 {
                insideEdgeResistanceZone = true
                VoicePiPHaptics.playEdgeResistanceThreshold(depth: edgeDepth)
            } else if insideEdgeResistanceZone && edgeDepth < 8 {
                insideEdgeResistanceZone = false
            }

        case .ended, .cancelled, .failed:
            isDraggingPiP = false
            let vel = gesture.velocity(in: self)
            let projectedX = SpatialSpring1D.project(position: centerXSpring.value, velocity: vel.x)
            let projectedY = SpatialSpring1D.project(position: centerYSpring.value, velocity: vel.y)
            let speed = hypot(vel.x, vel.y)

            // Seed spring with exact fingertip release velocity for true inertial continuity.
            centerXSpring.velocity = min(max(vel.x, -2600), 2600)
            centerYSpring.velocity = min(max(vel.y, -2600), 2600)

            let stashThreshold: CGFloat = 20
            if projectedX < stashThreshold || centerXSpring.value < limits.minX - 30 {
                stashedEdge = .left
                VoicePiPHaptics.playEdgeStash(stashed: true)
            } else if projectedX > bounds.width - stashThreshold || centerXSpring.value > limits.maxX + 30 {
                stashedEdge = .right
                VoicePiPHaptics.playEdgeStash(stashed: true)
            } else {
                stashedEdge = nil
                corner = quadrant(for: CGPoint(x: projectedX, y: projectedY))
                VoicePiPHaptics.playCornerMagneticSnap(impactSpeed: speed)
            }
            syncPiPAnchorTargets(snapImmediately: false)
            startPhysicsLoop()

        default:
            break
        }
    }

    private func quadrant(for point: CGPoint) -> Corner {
        let isRight = point.x >= bounds.midX
        let isBottom = point.y >= bounds.midY
        return isBottom ? (isRight ? .bottomTrailing : .bottomLeading) : (isRight ? .topTrailing : .topLeading)
    }

    // MARK: - Materials & Helpers

    @objc private func handleAccessibilityChange() {
        applyGlassMaterial()
    }

    private func applyGlassMaterial() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        if UIAccessibility.isReduceTransparencyEnabled {
            glassView.effect = nil
            glassView.backgroundColor = isDark ? UIColor(white: 0.14, alpha: 0.96) : UIColor(white: 0.96, alpha: 0.96)
        } else if #available(iOS 26, *) {
            let effect = UIGlassEffect(style: .regular)
            effect.isInteractive = true
            glassView.effect = effect
            glassView.backgroundColor = .clear
        } else {
            glassView.effect = UIBlurEffect(style: .systemUltraThinMaterial)
            glassView.backgroundColor = .clear
        }
        rimLayer.strokeColor = (isDark ? UIColor.white.withAlphaComponent(0.24) : UIColor.white.withAlphaComponent(0.72)).cgColor
    }

    private func configureMiniButton(_ button: UIButton, symbol: String, tint: UIColor, bg: UIColor) {
        var config = UIButton.Configuration.filled().typed
        config.cornerStyle = .capsule
        config.baseBackgroundColor = bg
        config.baseForegroundColor = tint
        config.contentInsets = .zero
        config.image = UIImage(icon: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
        button.configuration = config
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 30),
            button.heightAnchor.constraint(equalToConstant: 30),
        ])
    }
}
