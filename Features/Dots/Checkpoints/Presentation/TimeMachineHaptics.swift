import CoreHaptics
import Foundation
import UIKit

/// Velocity-aware Core Haptics synthesizer for Dot Time Machine.
///
/// All custom waveforms, continuous envelopes, and non-linear parameter curves route
/// exclusively through `TouchFeedback.shared` so the application maintains a single
/// arbitrated `CHHapticEngine` without system default feedback or competing engines.
@MainActor
final class TimeMachineHaptics {
    enum CrossingTier: Int, Comparable, Sendable {
        case standard = 1
        case dayBoundary = 2
        case monthBoundary = 3
        case yearOrMilestone = 4

        static func < (lhs: CrossingTier, rhs: CrossingTier) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    static let shared = TimeMachineHaptics()

    private var lastCrossTimestamp: TimeInterval = 0
    private var lastLatchTimestamp: TimeInterval = 0
    private var lastLatchIndex: Int?
    private var lastApproachIndex: Int?
    private var lastApproachTimestamp: TimeInterval = 0
    private var lastBoundaryTimestamp: TimeInterval = 0
    private var previousSign: Double = 0

    private init() {}

    /// Prewarms the shared Core Haptics engine ahead of timeline drags or rack-focus transitions.
    func prepare() {
        guard DisplayOptions.haptics else { return }
        TouchFeedback.shared.prewarmEngine()
    }

    /// Resets transient deduplication state between discrete gestures or snapshot reloads.
    func resetTracking() {
        lastApproachIndex = nil
        lastLatchIndex = nil
        previousSign = 0
    }

    /// Plays a precision mechanical dial pulse when crossing a historical checkpoint boundary.
    func playDetentCrossing(
        tier: CrossingTier,
        velocityIndicesPerSecond: Double,
        acceleration: Double = 0,
        checkpointDensity: Double = 1.0,
        directionReversed: Bool = false
    ) {
        guard DisplayOptions.haptics else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let speed = abs(velocityIndicesPerSecond)
        let normSpeed = min(max((speed - 0.8) / 28.0, 0.0), 1.0)
        let normAccel = min(max(abs(acceleration) / 90.0, 0.0), 1.0)
        let densityFactor = min(max(checkpointDensity, 0.4), 3.0)

        // Slow dragging preserves crisp per-checkpoint notches; fast flicking integrates
        // into a clean, fatigue-free cadence scaled by semantic tier.
        let baseInterval: TimeInterval
        switch tier {
        case .standard:
            baseInterval = 0.015 + normSpeed * 0.030 + max(0, densityFactor - 1.0) * 0.008
        case .dayBoundary:
            baseInterval = 0.016 + normSpeed * 0.018
        case .monthBoundary:
            baseInterval = 0.014
        case .yearOrMilestone:
            baseInterval = 0.012
        }

        let elapsed = now - lastCrossTimestamp
        if elapsed < baseInterval && tier == .standard {
            return
        }
        lastCrossTimestamp = now
        lastLatchIndex = nil

        let sign = velocityIndicesPerSecond >= 0 ? 1.0 : -1.0
        let reversed = directionReversed || (previousSign != 0 && previousSign != sign)
        previousSign = sign

        let tierValue = tier.rawValue
        let speedFloat = Float(normSpeed)
        let accelFloat = Float(normAccel)

        TouchFeedback.shared.playDynamicPattern(
            priority: tierValue,
            minimumInterval: baseInterval * 0.72
        ) {
            try Self.buildCrossingPattern(
                tierRaw: tierValue,
                normSpeed: speedFloat,
                normAccel: accelFloat,
                reversed: reversed
            )
        }
    }

    /// Plays a subtle magnetic pull cusp just before a card enters the focal plane.
    func playApproachFocusDetent(targetIndex: Int, velocityIndicesPerSecond: Double) {
        guard DisplayOptions.haptics else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if lastApproachIndex == targetIndex && (now - lastApproachTimestamp) < 0.095 {
            return
        }
        guard (now - lastCrossTimestamp) > 0.024 else { return }

        lastApproachIndex = targetIndex
        lastApproachTimestamp = now
        let speedFloat = Float(min(max(abs(velocityIndicesPerSecond) / 14.0, 0.0), 1.0))

        TouchFeedback.shared.playDynamicPattern(priority: 1, minimumInterval: 0.045) {
            let intensity = 0.24 + 0.16 * (1.0 - speedFloat)
            let sharpness = 0.56 + 0.18 * (1.0 - speedFloat)
            let preCatch = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
                ],
                relativeTime: 0
            )
            let hum = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.14),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.28),
                ],
                relativeTime: 0.004,
                duration: 0.028
            )
            let envelope = CHHapticParameterCurve(
                parameterID: .hapticIntensityControl,
                controlPoints: [
                    .init(relativeTime: 0, value: 0.25),
                    .init(relativeTime: 0.012, value: 1.0),
                    .init(relativeTime: 0.028, value: 0.0),
                ],
                relativeTime: 0.004
            )
            return try CHHapticPattern(events: [preCatch, hum], parameterCurves: [envelope])
        }
    }

    /// Plays a weighted magnetic latch + damped optical focus settle when locking onto a checkpoint.
    func playFocalLatch(settledIndex: Int, impactSpeed: Double = 0.4) {
        guard DisplayOptions.haptics else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if lastLatchIndex == settledIndex && (now - lastLatchTimestamp) < 0.16 {
            return
        }
        lastLatchIndex = settledIndex
        lastLatchTimestamp = now

        let speedFactor = Float(min(max(abs(impactSpeed) / 12.0, 0.0), 1.0))

        TouchFeedback.shared.playDynamicPattern(priority: 3, minimumInterval: 0.04) {
            let leadWeight = Float(0.58 + 0.26 * speedFactor)
            let lock = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: leadWeight),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.72),
                ],
                relativeTime: 0
            )
            let resonance = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.26 + 0.10 * speedFactor),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.34),
                ],
                relativeTime: 0.006,
                duration: 0.056
            )
            let tailTick = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.22),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.48),
                ],
                relativeTime: 0.036
            )
            let intensityDecay = CHHapticParameterCurve(
                parameterID: .hapticIntensityControl,
                controlPoints: [
                    .init(relativeTime: 0, value: 1.0),
                    .init(relativeTime: 0.018, value: 0.62),
                    .init(relativeTime: 0.038, value: 0.24),
                    .init(relativeTime: 0.056, value: 0.0),
                ],
                relativeTime: 0.006
            )
            let sharpnessDecay = CHHapticParameterCurve(
                parameterID: .hapticSharpnessControl,
                controlPoints: [
                    .init(relativeTime: 0, value: 0.12),
                    .init(relativeTime: 0.025, value: -0.10),
                    .init(relativeTime: 0.056, value: -0.24),
                ],
                relativeTime: 0.006
            )
            return try CHHapticPattern(
                events: [lock, resonance, tailTick],
                parameterCurves: [intensityDecay, sharpnessDecay]
            )
        }
    }

    /// Plays soft elastomeric damping at the temporal bounds of the archive.
    func playBoundaryResistance(overshoot: Double, atLowerEdge: Bool) {
        guard DisplayOptions.haptics else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastBoundaryTimestamp > 0.13 else { return }
        lastBoundaryTimestamp = now

        let tension = Float(min(max(abs(overshoot) * 1.45, 0.18), 1.0))
        let baseSharpness: Float = atLowerEdge ? 0.26 : 0.34

        TouchFeedback.shared.playDynamicPattern(priority: 2, minimumInterval: 0.09) {
            let buffer = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.22 + 0.34 * tension),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: baseSharpness),
                ],
                relativeTime: 0,
                duration: 0.072
            )
            let elasticityCurve = CHHapticParameterCurve(
                parameterID: .hapticIntensityControl,
                controlPoints: [
                    .init(relativeTime: 0, value: 0.22),
                    .init(relativeTime: 0.024, value: 0.95),
                    .init(relativeTime: 0.048, value: 0.44),
                    .init(relativeTime: 0.072, value: 0.0),
                ],
                relativeTime: 0
            )
            return try CHHapticPattern(events: [buffer], parameterCurves: [elasticityCurve])
        }
    }

    /// Shutter-precision optical capture signature for creating a new checkpoint.
    func playCaptureSignature() {
        guard DisplayOptions.haptics else { return }
        TouchFeedback.shared.playDynamicPattern(priority: 5, minimumInterval: 0.08) {
            let shutterClose = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.78),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.88),
                ],
                relativeTime: 0
            )
            let sealWave = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.38),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.44),
                ],
                relativeTime: 0.020,
                duration: 0.090
            )
            let shutterLatch = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.64),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.62),
                ],
                relativeTime: 0.075
            )
            let sealEnvelope = CHHapticParameterCurve(
                parameterID: .hapticIntensityControl,
                controlPoints: [
                    .init(relativeTime: 0, value: 0.30),
                    .init(relativeTime: 0.036, value: 1.0),
                    .init(relativeTime: 0.090, value: 0.0),
                ],
                relativeTime: 0.020
            )
            return try CHHapticPattern(
                events: [shutterClose, sealWave, shutterLatch],
                parameterCurves: [sealEnvelope]
            )
        }
    }

    /// Deep ascending wave and firm lock for restoring a historical checkpoint state.
    func playRestoreSignature() {
        guard DisplayOptions.haptics else { return }
        TouchFeedback.shared.playDynamicPattern(priority: 5, minimumInterval: 0.08) {
            let sweep = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.56),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.30),
                ],
                relativeTime: 0,
                duration: 0.145
            )
            let rise = CHHapticParameterCurve(
                parameterID: .hapticIntensityControl,
                controlPoints: [
                    .init(relativeTime: 0, value: 0.18),
                    .init(relativeTime: 0.068, value: 0.68),
                    .init(relativeTime: 0.120, value: 1.0),
                    .init(relativeTime: 0.145, value: 0.0),
                ],
                relativeTime: 0
            )
            let anchor = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.90),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.70),
                ],
                relativeTime: 0.128
            )
            return try CHHapticPattern(events: [sweep, anchor], parameterCurves: [rise])
        }
    }

    /// Divergent dual-pulse texture for forking an independent timeline branch.
    func playForkSignature() {
        guard DisplayOptions.haptics else { return }
        TouchFeedback.shared.playDynamicPattern(priority: 5, minimumInterval: 0.08) {
            let splitA = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.68),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.78),
                ],
                relativeTime: 0
            )
            let splitB = CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.56),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.54),
                ],
                relativeTime: 0.048
            )
            let diverge = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.28),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.42),
                ],
                relativeTime: 0.050,
                duration: 0.068
            )
            let fade = CHHapticParameterCurve(
                parameterID: .hapticIntensityControl,
                controlPoints: [
                    .init(relativeTime: 0, value: 0.90),
                    .init(relativeTime: 0.068, value: 0.0),
                ],
                relativeTime: 0.050
            )
            return try CHHapticPattern(events: [splitA, splitB, diverge], parameterCurves: [fade])
        }
    }

    // MARK: - Non-Linear Pattern Synthesis

    nonisolated private static func buildCrossingPattern(
        tierRaw: Int,
        normSpeed: Float,
        normAccel: Float,
        reversed: Bool
    ) throws -> CHHapticPattern {
        let tier = CrossingTier(rawValue: tierRaw) ?? .standard
        // Smooth velocity curve: crisp discrete teeth at slow speed, sleek damped ticks at high speed.
        let velocityScale = 1.0 - 0.42 * powf(normSpeed, 0.72) + 0.14 * normAccel
        var events: [CHHapticEvent] = []
        var curves: [CHHapticParameterCurve] = []

        if reversed {
            events.append(
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.30 * velocityScale),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.84),
                    ],
                    relativeTime: 0
                )
            )
        }

        let offset: TimeInterval = reversed ? 0.008 : 0

        switch tier {
        case .standard:
            let intensity = min(max(0.46 * velocityScale, 0.22), 0.76)
            let sharpness = min(max(0.76 - 0.18 * normSpeed, 0.45), 0.88)
            events.append(
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
                    ],
                    relativeTime: offset
                )
            )
            // Short continuous body softens metallic chatter and creates physical detent width.
            let bodyDuration = TimeInterval(0.018 - 0.007 * normSpeed)
            events.append(
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity * 0.34),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness * 0.55),
                    ],
                    relativeTime: offset + 0.002,
                    duration: bodyDuration
                )
            )
            curves.append(
                CHHapticParameterCurve(
                    parameterID: .hapticIntensityControl,
                    controlPoints: [
                        .init(relativeTime: 0, value: 1.0),
                        .init(relativeTime: bodyDuration * 0.45, value: 0.38),
                        .init(relativeTime: bodyDuration, value: 0.0),
                    ],
                    relativeTime: offset + 0.002
                )
            )

        case .dayBoundary:
            let primary = min(max(0.72 * velocityScale, 0.46), 0.88)
            events.append(
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: primary),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.84),
                    ],
                    relativeTime: offset
                )
            )
            events.append(
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: primary * 0.48),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.40),
                    ],
                    relativeTime: offset + 0.006,
                    duration: 0.032
                )
            )
            events.append(
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: primary * 0.52),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.62),
                    ],
                    relativeTime: offset + 0.022
                )
            )
            curves.append(
                CHHapticParameterCurve(
                    parameterID: .hapticIntensityControl,
                    controlPoints: [
                        .init(relativeTime: 0, value: 1.0),
                        .init(relativeTime: 0.014, value: 0.52),
                        .init(relativeTime: 0.032, value: 0.0),
                    ],
                    relativeTime: offset + 0.006
                )
            )

        case .monthBoundary:
            let primary = min(max(0.84 * velocityScale, 0.60), 0.94)
            events.append(
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: primary),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.88),
                    ],
                    relativeTime: offset
                )
            )
            events.append(
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.44),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.34),
                    ],
                    relativeTime: offset + 0.006,
                    duration: 0.056
                )
            )
            events.append(
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: primary * 0.64),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.56),
                    ],
                    relativeTime: offset + 0.028
                )
            )
            curves.append(
                CHHapticParameterCurve(
                    parameterID: .hapticIntensityControl,
                    controlPoints: [
                        .init(relativeTime: 0, value: 1.0),
                        .init(relativeTime: 0.026, value: 0.64),
                        .init(relativeTime: 0.056, value: 0.0),
                    ],
                    relativeTime: offset + 0.006
                )
            )

        case .yearOrMilestone:
            events.append(
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.94),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.90),
                    ],
                    relativeTime: offset
                )
            )
            events.append(
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.50),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.30),
                    ],
                    relativeTime: offset + 0.008,
                    duration: 0.082
                )
            )
            events.append(
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.72),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.50),
                    ],
                    relativeTime: offset + 0.036
                )
            )
            curves.append(
                CHHapticParameterCurve(
                    parameterID: .hapticIntensityControl,
                    controlPoints: [
                        .init(relativeTime: 0, value: 1.0),
                        .init(relativeTime: 0.032, value: 0.74),
                        .init(relativeTime: 0.060, value: 0.32),
                        .init(relativeTime: 0.082, value: 0.0),
                    ],
                    relativeTime: offset + 0.008
                )
            )
            curves.append(
                CHHapticParameterCurve(
                    parameterID: .hapticSharpnessControl,
                    controlPoints: [
                        .init(relativeTime: 0, value: 0.18),
                        .init(relativeTime: 0.044, value: -0.08),
                        .init(relativeTime: 0.082, value: -0.26),
                    ],
                    relativeTime: offset + 0.008
                )
            )
        }

        return try CHHapticPattern(events: events, parameterCurves: curves)
    }
}
