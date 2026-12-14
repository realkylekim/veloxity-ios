import UIKit
import CoreHaptics
import os

enum TactileEvent: String, CaseIterable, Sendable {
    case detent, tab, drawer, expand, retract, confirm, settle, effortUp, effortDown, effortLimit
    case photoAdd, photoRemove, completion
    case traitTick, traitSnap, traitRelease
    case waterTick, pour, waterGoal, mealSaved, placeSelected
    case send, cancel, retry, copy, bookmark, reaction, delete, success, warning
    case thinking, ultra, pro, firstToken, temporaryIn, temporaryOut
    case voiceReady, voiceListen, voiceStop, voiceInterrupt, mute, unmute, voiceExit
    case journalFilter, journalCompose, journalSync, journalJump
    case checkpointCapture, checkpointScrub, checkpointSnap, checkpointBoundary, checkpointRestore, checkpointFork

    var priority:Int {
        switch self {
        case .warning,.voiceInterrupt,.cancel,.delete,.voiceExit,.checkpointRestore: return 3
        case .waterGoal,.mealSaved,.thinking,.ultra,.pro,.temporaryIn,.temporaryOut,.success,.voiceStop,.voiceListen,.voiceReady,.journalCompose,.journalSync,.checkpointCapture,.checkpointFork: return 2
        case .traitSnap,.traitRelease,.pour,.placeSelected,.photoAdd,.photoRemove,.confirm,.send,.reaction,.bookmark,.retry,.mute,.unmute,.copy,.journalJump,.checkpointSnap,.checkpointBoundary: return 1
        default: return 0
        }
    }
    var cooldown:TimeInterval {
        switch self {
        case .traitTick,.traitSnap,.traitRelease,.waterTick,.photoAdd,.photoRemove,.detent,.tab,.effortUp,.effortDown,.journalFilter,.checkpointScrub: return 0.036
        case .settle,.firstToken,.confirm,.expand,.retract,.journalJump,.checkpointSnap,.checkpointBoundary: return 0.075
        case .thinking,.ultra,.pro,.warning,.checkpointRestore: return 0.28
        default: return 0.14
        }
    }
}

/// Lab adjustments are relative to each authored gesture, not absolute hardware levels.
struct HapticTuning: Codable, Equatable, Sendable {
    var intensity: Float = 1
    var sharpness: Float = 0
    var duration: Float = 1
    var attack: Float = 1
    var decay: Float = 1
    var curvature: Float = 1

    var bounded: Self {
        func clamp(_ value: Float, _ bounds: ClosedRange<Float>, fallback: Float = 1) -> Float {
            value.isFinite ? min(max(value, bounds.lowerBound), bounds.upperBound) : fallback
        }
        return Self(intensity: clamp(intensity, 0.25...1.5), sharpness: clamp(sharpness, -0.5...0.5, fallback: 0),
                    duration: clamp(duration, 0.6...1.5), attack: clamp(attack, 0.5...2),
                    decay: clamp(decay, 0.5...2), curvature: clamp(curvature, 0.4...2.5))
    }
}

struct HapticSettings {
    private let defaults: UserDefaults
    private var values: [TactileEvent: HapticTuning] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for event in TactileEvent.allCases {
            if let data = defaults.data(forKey: Self.key(event)),
               let value = try? JSONDecoder().decode(HapticTuning.self, from: data) {
                values[event] = value.bounded
            }
        }
    }

    private static func key(_ event: TactileEvent) -> String { "haptics.v1." + event.rawValue }
    func tuning(for event: TactileEvent) -> HapticTuning { values[event] ?? HapticTuning() }

    mutating func setTuning(_ value: HapticTuning, for event: TactileEvent) {
        let tuning = value.bounded
        guard self.tuning(for: event) != tuning else { return }
        if tuning == HapticTuning() {
            values.removeValue(forKey: event)
            defaults.removeObject(forKey: Self.key(event))
        } else if let data = try? JSONEncoder().encode(tuning) {
            values[event] = tuning
            defaults.set(data, forKey: Self.key(event))
        }
    }
}

struct TactileDynamics: Equatable, Sendable {
    let gain: Float, sharpness: Float

    init(velocity: CGFloat = 0, distance: CGFloat = 0, acceleration: CGFloat = 0) {
        func load(_ input: CGFloat, _ scale: CGFloat) -> Float {
            guard input.isFinite else { return 0 }
            let x = Float(min(abs(input) / scale, 1))
            return x * (2 - x)
        }
        let speed = load(velocity, 1550)
        let tension = load(distance, 130)
        let impulse = load(acceleration, 8000)
        guard max(speed, tension, impulse) > 0 else { gain = 1; sharpness = 0; return }
        // A fast flick has a crisper attack. A slow, long pull adds weight without bite.
        gain = min(1, 0.75 + speed * 0.15 + tension * 0.08 + impulse * 0.06)
        sharpness = -0.07 + speed * 0.17 + impulse * 0.10 - tension * 0.03
    }
}

struct HapticGate {
    private var recent: [TactileEvent: TimeInterval] = [:]
    private var last: (event: TactileEvent, time: TimeInterval, duration: TimeInterval)?

    mutating func accept(_ event: TactileEvent, now: TimeInterval, recording: Bool = false,
                         enabled: Bool = true, duration: TimeInterval = 0) -> Bool {
        guard enabled, !recording else { return false }
        if let previous = recent[event], now - previous < event.cooldown { return false }
        if let last {
            let delay = now - last.time
            let prior = last.event.priority
            // Don't cut off a tuned signature with an incidental spring or streaming update.
            let reversing = (last.event == .temporaryIn && event == .temporaryOut) ||
                            (last.event == .temporaryOut && event == .temporaryIn)
            let quietPeriod = reversing ? 0.06 : max(prior >= 2 ? 0.145 : 0.044, last.duration)
            if event.priority <= prior && delay < quietPeriod { return false }
            if delay < 0.035 && prior >= 1 && event.priority < 3 { return false }
        }
        recent[event] = now
        last = (event, now, duration)
        return true
    }
}

enum TactilePattern {
    /// Time in milliseconds, intensity multiplier, optional transient strength and edge.
    /// Peaks sit on the same timeline as the bed, so changing tempo never separates them.
    private struct Knot {
        let ms: Double
        let level: Float
        let pulse: Float
        let edge: Float

        init(_ ms: Double, _ level: Float, _ pulse: Float = 0, _ edge: Float = 0) {
            self.ms = ms
            self.level = level
            self.pulse = pulse
            self.edge = edge
        }
    }

    private struct Score {
        let body: Float
        let sharpness: Float
        let sweep: Float
        let points: [Knot]
        let leadIn: Double
        var seconds: Double { (points.last?.ms ?? 0) / 1000 }

        init(_ body: Float, _ sharpness: Float, _ sweep: Float, _ points: Knot..., leadIn: Double = 0) {
            self.leadIn = leadIn
            self.body = body
            self.sharpness = sharpness
            self.sweep = sweep
            self.points = points
        }
    }

    private static let catalog = Dictionary(uniqueKeysWithValues: TactileEvent.allCases.map { ($0, author($0)) })

    private static func score(_ event: TactileEvent) -> Score {
        // Every CaseIterable value is in the immutable catalog.
        catalog[event] ?? author(event)
    }

    private static func author(_ event: TactileEvent) -> Score {
        switch event {
        // Frequent contact. Keep the tail shorter than the next detent.
        case .completion: return Score(0.035, 0.41, -0.12, .init(0,0.54,0.17,0.63), .init(5,0.82), .init(11,0.29), .init(22,0))
        case .traitTick: return Score(0.043,0.32,0.31,
            .init(0,0.34),.init(3,1,0.115,0.52),.init(7,0.39),.init(16,0))
        case .traitSnap: return Score(0.13,0.62,-0.37,
            .init(0,0.24),.init(4,1,0.29,0.74),.init(9,0.51),.init(15,0.18),.init(21,0.33,0.09,0.25),.init(32,0))
        case .traitRelease: return Score(0.082,0.42,-0.32,
            .init(0,0.22),.init(7,1,0.16,0.41),.init(17,0.24),.init(30,0.45,0.065,0.14),.init(49,0))
        case .detent: return Score(0.07, 0.54, -0.23, .init(0, 0.78, 0.26, 0.77), .init(3, 1), .init(8, 0.34), .init(19, 0))
        case .tab: return Score(0.12, 0.42, -0.21, .init(0, 0.87, 0.29, 0.52), .init(6, 1), .init(17, 0.39), .init(36, 0))
        case .drawer: return Score(0.16, 0.17, 0.24, .init(0, 0.82, 0.27, 0.23), .init(9, 1), .init(23, 0.37), .init(37, 0.58, 0.18, 0.44), .init(62, 0))
        case .expand: return Score(0.13, 0.11, 0.32, .init(0, 0.47, 0.25, 0.15), .init(17, 0.66), .init(33, 1, 0.24, 0.37), .init(53, 0.24), .init(71, 0))
        case .retract: return Score(0.15, 0.34, -0.29, .init(0, 0.43), .init(11, 1, 0.2, 0.19), .init(23, 0.52), .init(48, 0))
        case .settle: return Score(0.11, 0.18, -0.12, .init(0, 0.14), .init(7, 1, 0.1, 0.21), .init(18, 0.25), .init(33, 0))
        case .confirm: return Score(0.16, 0.29, 0.16, .init(0, 0.72), .init(5, 1, 0.3, 0.51), .init(20, 0.33), .init(41, 0))
        case .effortUp: return Score(0.09, 0.29, 0.45, .init(0, 0.53, 0.18, 0.35), .init(10, 0.64), .init(18, 1, 0.22, 0.79), .init(32, 0))
        case .effortDown: return Score(0.1, 0.5, -0.39, .init(0, 0.9, 0.2, 0.56), .init(4, 1), .init(21, 0.41, 0.17, 0.18), .init(35, 0))
        case .effortLimit: return Score(0.19, 0.19, -0.13, .init(0, 0.34), .init(8, 1, 0.21, 0.31), .init(22, 0.73), .init(46, 0))

        // The ruler clicks once per crossed mark. The pour has a soft impact and
        // a smaller rebound. Reaching the daily goal replaces it with a rising pair.
        case .waterTick: return Score(0.09, 0.39, 0.27, .init(0, 0.86, 0.28, 0.59), .init(4, 1), .init(11, 0.41), .init(24, 0))
        case .pour: return Score(0.24, 0.12, 0.36, .init(0, 0.36), .init(12, 1, 0.31, 0.24), .init(40, 0.25), .init(61, 0.68, 0.24, 0.53), .init(105, 0))
        case .waterGoal: return Score(0.26, 0.17, 0.55, .init(0, 0.85, 0.32, 0.21), .init(31, 0.38), .init(66, 0.12), .init(108, 1, 0.46, 0.68), .init(150, 0.25), .init(188, 0))
        case .mealSaved: return Score(0.28, 0.42, -0.30, .init(0, 0.69, 0.28, 0.55), .init(18, 0.24), .init(47, 1, 0.38, 0.25), .init(64, 0.55), .init(99, 0))
        case .placeSelected: return Score(0.17, 0.23, 0.39, .init(0, 0.38), .init(8, 0.88), .init(19, 1, 0.32, 0.57), .init(33, 0.22), .init(55, 0))
        case .photoAdd: return Score(0.13, 0.22, 0.41, .init(0, 0.51, 0.13, 0.2), .init(9, 1, 0.23, 0.54), .init(23, 0.32), .init(41, 0))
        case .photoRemove: return Score(0.12, 0.4, -0.36, .init(0, 0.74), .init(4, 1, 0.19, 0.31), .init(17, 0.38), .init(24, 0.49, 0.14, 0.16), .init(42, 0))
        // Messages. Send lifts, cancel lands, deletion crumbles in three shrinking grains.
        case .send: return Score(0.16, 0.18, 0.47,
            .init(0,0.82,0.27,0.28), .init(7,1), .init(18,0.84,0.32,0.63),
            .init(31,0.47), .init(47,0.17), .init(68,0))
        case .cancel: return Score(0.21, 0.27, -0.24, .init(0, 0.96, 0.34, 0.19), .init(8, 1), .init(19, 0.21), .init(38, 0))
        case .retry: return Score(0.13, 0.51, 0.28, .init(0, 0.65, 0.26, 0.45), .init(18, 0.18), .init(41, 1, 0.23, 0.71), .init(66, 0))
        case .copy: return Score(0.08, 0.68, -0.16, .init(0, 0.9, 0.23, 0.82), .init(2, 1), .init(9, 0.21), .init(23, 0))
        case .bookmark: return Score(0.13, 0.13, 0.5, .init(0, 0.62, 0.26, 0.18), .init(21, 0.36), .init(39, 1, 0.29, 0.68), .init(58, 0))
        case .reaction: return Score(0.14, 0.44, 0.31, .init(0, 0.5), .init(7, 1, 0.32, 0.42), .init(32, 0.13), .init(61, 0.55, 0.24, 0.58), .init(89, 0))
        case .delete: return Score(0.18, 0.23, 0.59, .init(0, 0.89, 0.39, 0.26), .init(7, 1), .init(43, 0.55, 0.3, 0.54), .init(91, 0.29, 0.28, 0.72), .init(138, 0))
        case .success: return Score(0.13, 0.23, 0.39, .init(0, 0.71, 0.26, 0.28), .init(35, 0.06), .init(72, 1, 0.32, 0.63), .init(96, 0.27), .init(124, 0))
        case .warning: return Score(0.18, 0.47, -0.28, .init(0, 0.77), .init(5, 1, 0.39, 0.49), .init(49, 0), .init(85, 0.85, 0.36, 0.37), .init(141, 0))

        // Signatures. Whisper, three-stage swell, then a single weighted lock.
        case .thinking: return Score(0.13, 0.14, 0.19, .init(0, 0.19), .init(15, 1, 0.2, 0.22), .init(54, 0.2), .init(79, 0.59, 0.18, 0.32), .init(128, 0))
        case .firstToken: return Score(0.085, 0.37, -0.22,
            .init(0,0.56), .init(6,1,0.17,0.39), .init(17,0.43), .init(38,0))
        case .ultra: return Score(0.31, 0.14, 0.46, .init(0, 0.14), .init(32, 0.76, 0.28, 0.55), .init(63, 0.28), .init(107, 1, 0.41, 0.44), .init(143, 0.38), .init(167, 0.63, 0.3, 0.71), .init(201, 0))
        case .pro: return Score(0.26, 0.24, -0.19, .init(0, 0.23), .init(24, 0.7), .init(51, 1, 0.42, 0.44), .init(68, 0.41), .init(108, 0))
        case .temporaryIn: return dissolve
        case .temporaryOut: return Score(0.21, 0.26, 0.39, .init(0, 0.77), .init(9, 1), .init(46, 0.57), .init(85, 0.34, 0.35, 0.64), .init(144, 0))

        // Voice cues never loop. Listen finishes inside the pre-recording window even at 1.5×.
        case .voiceReady: return Score(0.11, 0.23, 0.29, .init(0, 0.74, 0.21, 0.31), .init(31, 0.09), .init(62, 1, 0.23, 0.54), .init(91, 0))
        case .voiceListen: return Score(0.08, 0.41, 0.27, .init(0, 0.63), .init(5, 1, 0.16, 0.61), .init(16, 0.21), .init(28, 0))
        case .voiceStop: return Score(0.16, 0.28, -0.18, .init(0, 0.7), .init(6, 1, 0.24, 0.23), .init(16, 0.43), .init(43, 0))
        case .voiceInterrupt: return Score(0.12, 0.45, -0.33, .init(0, 0.94, 0.27, 0.53), .init(4, 1), .init(23, 0.08), .init(47, 0.62, 0.22, 0.28), .init(76, 0))
        case .mute: return Score(0.15, 0.21, -0.16, .init(0, 0.82, 0.26, 0.16), .init(6, 1), .init(21, 0.33), .init(39, 0))
        case .unmute: return Score(0.1, 0.18, 0.52, .init(0, 0.17), .init(14, 1, 0.2, 0.61), .init(28, 0.23), .init(51, 0))
        case .voiceExit: return Score(0.17, 0.26, -0.23, .init(0, 0.81), .init(7, 1, 0.29, 0.21), .init(33, 0.26), .init(60, 0.58, 0.22, 0.14), .init(102, 0))
        // Dot Journal. Paper index click, two-beat editorial settle, rising sync, directional jump.
        case .journalFilter: return Score(0.06, 0.56, -0.18, .init(0, 0.72, 0.22, 0.74), .init(4, 1), .init(10, 0.30), .init(20, 0))
        case .journalCompose: return Score(0.15, 0.24, 0.34, .init(0, 0.64, 0.24, 0.32), .init(14, 0.32), .init(42, 1, 0.31, 0.58), .init(74, 0.26), .init(104, 0))
        case .journalSync: return Score(0.12, 0.28, 0.44, .init(0, 0.52, 0.18, 0.34), .init(26, 0.18), .init(54, 1, 0.26, 0.62), .init(86, 0))
        case .journalJump: return Score(0.09, 0.46, 0.22, .init(0, 0.78, 0.24, 0.52), .init(6, 1), .init(18, 0.32), .init(34, 0))
        // Dot Checkpoints Time Machine. Precision ruler tick, magnetic focal snap, boundary bounce, capture lock, dual-beat restore, branching fork.
        case .checkpointScrub: return Score(0.042, 0.72, -0.18, .init(0, 0.62, 0.18, 0.84), .init(2, 1), .init(7, 0.22), .init(14, 0))
        case .checkpointSnap: return Score(0.11, 0.42, 0.16, .init(0, 0.56, 0.24, 0.54), .init(8, 1), .init(22, 0.34, 0.14, 0.72), .init(42, 0))
        case .checkpointBoundary: return Score(0.13, 0.18, -0.22, .init(0, 0.72, 0.20, 0.24), .init(12, 1), .init(32, 0.26), .init(54, 0))
        case .checkpointCapture: return Score(0.18, 0.34, 0.28, .init(0, 0.76, 0.30, 0.46), .init(10, 1), .init(34, 0.38), .init(62, 0.88, 0.34, 0.68), .init(98, 0))
        case .checkpointRestore: return Score(0.24, 0.22, 0.48, .init(0, 0.44), .init(22, 0.82, 0.28, 0.36), .init(58, 0.34), .init(96, 1, 0.40, 0.64), .init(146, 0.24), .init(182, 0))
        case .checkpointFork: return Score(0.16, 0.40, 0.36, .init(0, 0.70, 0.26, 0.48), .init(16, 0.24), .init(42, 0.92, 0.30, 0.72), .init(78, 0))
        }
    }

    // Read the bundled dissolve score once so the lab and the hardware share its AHAP data.
    private static let dissolve: Score = {
        guard let url = Bundle(for: TouchFeedback.self).url(forResource: "Dissolve", withExtension: "ahap"),
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pattern = object["Pattern"] as? [[String: [String: Any]]],
              let body = pattern.compactMap({ $0["Event"] }).first(where: { $0["EventType"] as? String == "HapticContinuous" }),
              let leadIn = body["Time"] as? NSNumber,
              let curve = pattern.compactMap({ $0["ParameterCurve"] }).first,
              let entries = curve["ParameterCurveControlPoints"] as? [[String: NSNumber]],
              entries.count == 5 else {
            Logger(subsystem: "si.veloxity.chat", category: "Touch").error("Missing or malformed Dissolve.ahap")
            return Score(0.22, 0.24, 0.4, .init(0, 0.5, 0.21, 0.64), .init(41, 1), .init(105, 0.56), .init(240, 0), leadIn: 0.008)
        }
        func parameter(_ event: String, _ id: String) -> Float {
            let source = pattern.compactMap { $0["Event"] }.first { $0["EventType"] as? String == event }
            let parameters = source?["EventParameters"] as? [[String: Any]]
            let item = parameters?.first { $0["ParameterID"] as? String == id }
            return (item?["ParameterValue"] as? NSNumber)?.floatValue ?? 0
        }
        func point(_ i: Int) -> Knot {
            let time = (entries[i]["Time"]?.doubleValue ?? 0) * 1000
            let level = entries[i]["ParameterValue"]?.floatValue ?? 0
            return Knot(time, level, i == 0 ? parameter("HapticTransient", "HapticIntensity") : 0,
                        i == 0 ? parameter("HapticTransient", "HapticSharpness") : 0)
        }
        return Score(parameter("HapticContinuous", "HapticIntensity"), parameter("HapticContinuous", "HapticSharpness"),
                     0.36, point(0), point(1), point(2), point(3), point(4), leadIn: leadIn.doubleValue)
    }()

    /// Core Haptics interpolates linearly. Subdivide each attack and decay to model a
    /// nonlinear approach and release, without shifting snap points or transient timing.
    private static func envelope(_ score: Score, _ tuning: HapticTuning) -> [Knot] {
        var points = [score.points[0]]
        for (start, end) in zip(score.points, score.points.dropFirst()) {
            let rising = end.level >= start.level
            // Keep at most 16 points per curve, including Ultra's six segments.
            let count = score.points.count <= 6 ? 3 : 2
            for step in 1..<count {
                let x = Float(step) / Float(count)
                let attack = powf(x, tuning.attack * 0.78)
                let decay = 1 - powf(1 - x, 1.65 / tuning.decay)
                let level = start.level + (end.level - start.level) * (rising ? attack : decay)
                points.append(Knot(start.ms + (end.ms - start.ms) * Double(x), powf(max(0, level), tuning.curvature)))
            }
            points.append(Knot(end.ms, powf(end.level, tuning.curvature), end.pulse, end.edge))
        }
        let first = score.points[0]
        points[0] = Knot(first.ms, powf(first.level, tuning.curvature), first.pulse, first.edge)
        return points
    }

    static func duration(_ event: TactileEvent, tuning: HapticTuning) -> TimeInterval {
        score(event).seconds * Double(tuning.bounded.duration)
    }

    // Compensate for light contact without clipping stronger cues at the Lab maximum.
    // Keep voice cues subdued near microphone activation.
    static func drive(_ event: TactileEvent, tuning: HapticTuning) -> Float {
        let weight: Float
        switch event {
        case .voiceReady,.voiceListen,.voiceStop,.voiceInterrupt,.mute,.unmute,.voiceExit: weight = 1
        case .ultra,.pro,.warning,.delete,.waterGoal,.mealSaved: weight = 1.18
        case .tab,.detent,.settle,.waterTick,.copy,.effortUp,.effortDown,.journalFilter,.journalJump,.checkpointScrub,.checkpointSnap,.checkpointBoundary: weight = 1.62
        case .firstToken: weight = 1.15
        default: weight = 1.42
        }
        return weight * tuning.bounded.intensity
    }

    /// The graph is a normalized control envelope, not an accelerometer measurement.
    static func samples(_ event: TactileEvent, tuning: HapticTuning) -> [CGPoint] {
        let score = score(event)
        let tuning = tuning.bounded
        return envelope(score, tuning).map { point in
            let body = point.ms / 1000 < score.leadIn ? 0 : score.body
            let gain = drive(event, tuning: tuning)
            let level = point.level * (min(1, body * gain) + min(1, point.pulse * gain))
            return CGPoint(x: (point.ms / 1000) / score.seconds, y: CGFloat(min(1, level)))
        }
    }

    private static func edge(_ value: Float, offset: Float) -> Float {
        min(1, max(0, value + offset))
    }

    private static func sharpness(_ score: Score, position: Float, offset: Float) -> Float {
        let sweep = position * (2 - position) * score.sweep
        return edge(score.sharpness + sweep, offset: offset)
    }

    /// Continuous sharpness follows its own trajectory even as the intensity fades.
    static func sharpnessSamples(_ event: TactileEvent, tuning: HapticTuning) -> [CGPoint] {
        let score = score(event)
        let tuning = tuning.bounded
        return envelope(score, tuning).map { point in
            let position = (point.ms / 1000) / score.seconds
            let value = sharpness(score, position: Float(position), offset: tuning.sharpness)
            return CGPoint(x: position, y: CGFloat(value))
        }
    }

    static func make(_ event: TactileEvent, tuning: HapticTuning = .init(),
                     dynamics: TactileDynamics = .init()) throws -> CHHapticPattern {
        let score = score(event)
        let tuning = tuning.bounded
        let span = score.seconds * Double(tuning.duration)
        let gain = drive(event, tuning: tuning) * dynamics.gain
        let offset = tuning.sharpness + dynamics.sharpness
        let initialEdge = edge(score.sharpness, offset: offset)
        let leadIn = score.leadIn * Double(tuning.duration)
        // DecayTime is ignored on sustained events. Explicit timed control points
        // shape the bed all the way to zero instead of guessing an exponential ADR time.
        var events = [CHHapticEvent(eventType: .hapticContinuous, parameters: [
            .init(parameterID: .hapticIntensity, value: min(1, score.body * gain)),
            .init(parameterID: .hapticSharpness, value: initialEdge)
        ], relativeTime: leadIn, duration: span - leadIn)]
        var intensity: [CHHapticParameterCurve.ControlPoint] = []
        var sharp: [CHHapticParameterCurve.ControlPoint] = []
        for point in envelope(score, tuning) {
            let time = (point.ms / 1000) * Double(tuning.duration)
            let position = Float(time / span)
            let value = sharpness(score, position: position, offset: offset)
            intensity.append(.init(relativeTime: time, value: point.level))
            sharp.append(.init(relativeTime: time, value: value - initialEdge))
            if point.pulse > 0 {
                events.append(CHHapticEvent(eventType: .hapticTransient, parameters: [
                    .init(parameterID: .hapticIntensity, value: min(1, point.pulse * gain)),
                    .init(parameterID: .hapticSharpness, value: edge(point.edge, offset: offset))
                ], relativeTime: time))
            }
        }
        return try CHHapticPattern(events: events, parameterCurves: [
            .init(parameterID: .hapticIntensityControl, controlPoints: intensity, relativeTime: 0),
            .init(parameterID: .hapticSharpnessControl, controlPoints: sharp, relativeTime: 0)
        ])
    }
}

@MainActor final class TouchFeedback:NSObject {
    static let shared = TouchFeedback()
    private let playback = HapticPlayback()
    private var settings = HapticSettings()
    var supportsHaptics: Bool { playback.supported }

    func tuning(for event: TactileEvent) -> HapticTuning { settings.tuning(for: event) }
    func setTuning(_ tuning: HapticTuning, for event: TactileEvent) {
        settings.setTuning(tuning, for: event)
    }

    var canPlay: Bool { supportsHaptics && !suspended && capturing.isEmpty && DisplayOptions.haptics }

    func preview(_ event: TactileEvent, tuning: HapticTuning) {
        submit(event, tuning: tuning.bounded, dynamics: .init())
    }

    private var capturing = Set<ObjectIdentifier>()
    private var suspended = false
    private override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self,selector:#selector(suspend),name:UIApplication.willResignActiveNotification,object:nil)
        center.addObserver(self,selector:#selector(resume),name:UIApplication.didBecomeActiveNotification,object:nil)
    }
    @objc private func suspend() { suspended = true; playback.releaseEngine() }
    @objc private func resume() { suspended = false }
    func enabledChanged() {
        if !DisplayOptions.haptics { playback.releaseEngine() }
    }
    func prepare() {
        guard !suspended,capturing.isEmpty,DisplayOptions.haptics else { return }
        playback.enqueue(nil)
    }
    func play(_ event:TactileEvent,velocity:CGFloat = 0,distance:CGFloat = 0,acceleration:CGFloat = 0) {
        submit(event, tuning: settings.tuning(for: event),
               dynamics: .init(velocity: velocity, distance: distance, acceleration: acceleration))
    }

    /// Prewarms the shared Core Haptics engine without generating a pulse.
    func prewarmEngine() {
        guard canPlay else { return }
        playback.enqueue(nil)
    }

    /// Plays a custom authored Core Haptics pattern through the app's single shared engine.
    func playDynamicPattern(
        priority: Int = 1,
        minimumInterval: TimeInterval = 0.010,
        _ makePattern: @Sendable @escaping () throws -> CHHapticPattern
    ) {
        guard canPlay else { return }
        playback.enqueueDynamic(priority: priority, minimumInterval: minimumInterval, makePattern: makePattern)
    }

    private func submit(_ event: TactileEvent, tuning: HapticTuning, dynamics: TactileDynamics) {
        guard canPlay else { return }
        playback.enqueue(event, tuning: tuning, dynamics: dynamics)
    }

    func beginCapture(_ source:VoiceDraft) async {
        capturing.insert(ObjectIdentifier(source))
        await playback.quiesce()
    }
    func endCapture(_ source:VoiceDraft) { capturing.remove(ObjectIdentifier(source)) }
}

/// Queue-confined. Never start an audio engine or parse a pattern on the UI thread.
private final class HapticPlayback:@unchecked Sendable {
    private let queue = DispatchQueue(label:"si.veloxity.chat.haptics",qos:.userInteractive)
    let supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private var engine:CHHapticEngine?
    private let epoch = OSAllocatedUnfairLock(initialState:UInt64(0))
    private var running = false
    private var gate = HapticGate()
    private let stopping = DispatchGroup()

    init() {
        // Prime the score catalog (including the bundled AHAP) off the main thread.
        if supported {
            queue.async { _ = TactilePattern.duration(.temporaryIn, tuning: .init()) }
        }
    }

    private struct Prepared {
        let tuning: HapticTuning
        let dynamics: TactileDynamics
        let player: CHHapticAdvancedPatternPlayer
    }
    private var players: [TactileEvent: Prepared] = [:]
    private var current:CHHapticAdvancedPatternPlayer?
    private var lastDynamicTime: TimeInterval = 0
    private var lastDynamicPriority: Int = 0
    private let logger = Logger(subsystem:"si.veloxity.chat",category:"Touch")

    func enqueueDynamic(
        priority: Int,
        minimumInterval: TimeInterval,
        makePattern: @Sendable @escaping () throws -> CHHapticPattern
    ) {
        guard supported else { return }
        let sequence = epoch.withLock { $0 }
        let requested = ProcessInfo.processInfo.systemUptime
        queue.async { [self] in
            do {
                guard epoch.withLock({ $0 }) == sequence, ProcessInfo.processInfo.systemUptime - requested < 0.085 else { return }
                let elapsed = requested - lastDynamicTime
                if elapsed < minimumInterval, priority <= lastDynamicPriority {
                    return
                }
                let device = try ready()
                let pattern = try makePattern()
                let player = try device.makeAdvancedPlayer(with: pattern)
                guard epoch.withLock({ $0 }) == sequence, ProcessInfo.processInfo.systemUptime - requested < 0.085 else { return }
                try? current?.stop(atTime: CHHapticTimeImmediate)
                try player.start(atTime: CHHapticTimeImmediate)
                current = player
                lastDynamicTime = requested
                lastDynamicPriority = priority
            } catch {
                logger.error("Dynamic haptic playback failed: \(error.localizedDescription, privacy: .public)")
                reset()
            }
        }
    }

    func enqueue(_ event: TactileEvent?, tuning: HapticTuning = .init(), dynamics: TactileDynamics = .init()) {
        guard supported else { return }
        let sequence = epoch.withLock { $0 }
        let requested = ProcessInfo.processInfo.systemUptime
        queue.async { [self] in
            do {
                guard epoch.withLock({ $0 }) == sequence, ProcessInfo.processInfo.systemUptime-requested < 0.085 else { return }
                guard let event else { _ = try ready(); return }
                let duration = TactilePattern.duration(event, tuning: tuning)
                var candidate = gate
                guard candidate.accept(event, now: requested, duration: duration) else { return }
                let device = try ready()
                let player:CHHapticAdvancedPatternPlayer
                if let cached = players[event], cached.tuning == tuning, cached.dynamics == dynamics {
                    player = cached.player
                } else {
                    let pattern = try TactilePattern.make(event, tuning: tuning, dynamics: dynamics)
                    player = try device.makeAdvancedPlayer(with: pattern)
                    players[event] = Prepared(tuning: tuning, dynamics: dynamics, player: player)
                }
                guard epoch.withLock({ $0 }) == sequence, ProcessInfo.processInfo.systemUptime-requested < 0.085 else { return }
                try? current?.stop(atTime: CHHapticTimeImmediate)
                // Gesture modulation is embedded in both curves and transients. Sending
                // intensity again after start would replace the authored gain envelope.
                try player.start(atTime: CHHapticTimeImmediate)
                current = player
                gate = candidate
            } catch {
                logger.error("Haptic playback failed: \(error.localizedDescription,privacy:.public)")
                reset()
            }
        }
    }
    private func ready() throws -> CHHapticEngine {
        if engine == nil {
            let device = try CHHapticEngine()
            device.playsHapticsOnly = true
            device.isAutoShutdownEnabled = true
            let identity = ObjectIdentifier(device)
            device.resetHandler = { [weak self] in self?.invalidate(identity) }
            device.stoppedHandler = { [weak self] _ in self?.invalidate(identity) }
            engine = device
        }
        guard let engine else { throw CocoaError(.featureUnsupported) }
        if !running { try engine.start(); running = true }
        return engine
    }
    private func invalidate(_ id:ObjectIdentifier) {
        queue.async { [weak self] in
            guard let self, let device = engine,ObjectIdentifier(device) == id else { return }
            gate = HapticGate()
            running = false
            players.removeAll()
            current = nil
        }
    }
    private func reset() {
        try? current?.stop(atTime:CHHapticTimeImmediate)
        if let engine {
            stopping.enter()
            engine.stop { [stopping] _ in stopping.leave() }
        }
        gate = HapticGate()
        engine = nil
        players.removeAll()
        current = nil
        running = false
    }
    func releaseEngine() {
        epoch.withLock { $0 &+= 1 }
        queue.async { [weak self] in self?.reset() }
    }
    func quiesce() async {
        epoch.withLock { $0 &+= 1 }
        await withCheckedContinuation { done in
            queue.async { [self] in
                reset()
                // Multiple recorder leases and a coincident background transition must
                // all wait for the last retiring engine before the microphone opens.
                stopping.notify(queue: queue) { done.resume() }
            }
        }
    }
}
