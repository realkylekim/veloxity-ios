// Swift adaptation of OpenANI-1 FlowModel.sample, generate.Steering and data.root_command.
// Copyright (c) 2026 OpenANImates contributors. Apache-2.0, see CompanionAssets/OpenANI-NOTICE.txt.
import Foundation

enum OpenANIError: Error {
    case invalidMetadata, invalidFeature(String), invalidPrediction, invalidPose
}

enum OpenANIFlow {
    enum Pass { case conditioned, free, unnamed }

    /// Classifier-free guidance must evaluate every branch at the same t and x.
    /// The original producer applies audio guidance before style guidance.
    static func integrate(noise: [Float], audio: Bool, style: Bool,
                          velocity: ([Float], Float, Pass) throws -> [Float]) throws -> [Float] {
        var x = noise
        for step in 0..<4 {
            try Task.checkCancellation()
            let t = Float(step) * 0.25
            var v = try velocity(x, t, .conditioned)
            guard v.count == x.count else { throw OpenANIError.invalidPrediction }
            func guide(_ branch: Pass) throws {
                let reference = try velocity(x, t, branch)
                guard reference.count == x.count else { throw OpenANIError.invalidPrediction }
                for i in v.indices { v[i] = reference[i] + 1.5 * (v[i] - reference[i]) }
            }
            if audio { try guide(.free) }
            if style { try guide(.unnamed) }
            for i in x.indices {
                x[i] += v[i] * 0.25
                guard x[i].isFinite else { throw OpenANIError.invalidPrediction }
            }
        }
        return x
    }
}

/// Coordinates are generator-space metres X,Z and yaw in radians.
struct OpenANISteering: Sendable {
    private var moving = false
    private var turning = false
    var goal = SIMD3<Float>.zero

    mutating func command(_ root: SIMD3<Float>) -> [Float] {
        let delta = goal - root
        let turn = atan2(sin(delta.z), cos(delta.z))
        moving = hypot(delta.x, delta.y) > (moving ? 0.595 : 0.7)
        turning = abs(turn) > (turning ? 15 : 25) * Float.pi / 180
        let c = cos(root.z), s = sin(root.z)
        func step(_ x: Float) -> Float { moving ? 2 * min(0.5, max(-0.5, x / 2.4)) : 0 }
        return [step(delta.x * c - delta.y * s), step(delta.x * s + delta.y * c),
                turning ? 3 * min(0.227, max(-0.227, turn / 2.4)) : 0, moving ? 1 : 0, turning ? 1 : 0]
    }
}

/// SplitMix64 and Box-Muller. Reusing the seed when reforecasting a buffered
/// window keeps the noise sample independent of packet delivery and GPU timing.
struct OpenANINoise {
    var seed: UInt64

    private mutating func uniform() -> Double {
        seed &+= 0x9E3779B97F4A7C15
        var x = seed
        x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
        x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
        return (Double((x ^ (x >> 31)) >> 12) + 0.5) / 4503599627370496
    }

    mutating func normal(_ count: Int) -> [Float] {
        var values = [Float]()
        values.reserveCapacity(count)
        while values.count < count {
            let radius = sqrt(-2 * log(uniform()))
            let angle = 2 * Double.pi * uniform()
            values.append(Float(radius * cos(angle)))
            if values.count < count { values.append(Float(radius * sin(angle))) }
        }
        return values
    }
}
