import simd

// Numeric values are shared with the particle kernels. Append new geometry
// after the last case so a saved capture always decodes the same way.
enum EffectShape: UInt32, CaseIterable, Sendable {
    case heart = 0, glassHeart, jellyHeart, animeHeart, heartDust, bokehHeart
    case sparkle, star, glint, anger, impact, pulse, steam, streak, shard
    case exclamation, question, sweat, ellipsis, sleepy, tear, dust, blossom, ribbon
}

enum EffectSpace: UInt32, CaseIterable, Sendable { case world, character, bone, screen }
enum EffectBlend: UInt32, CaseIterable, Sendable { case normal, additive }

/// A group shares one trajectory and material. The GPU derives each member's
/// phase and variation from its index and a stable event seed. Inputs use
/// seconds, metres and radians. Screen offsets are fractions of the viewport height.
struct EffectEmitter: Sendable {
    var shape: EffectShape
    var space: EffectSpace = .bone
    var blend: EffectBlend = .normal
    var age: Float = 0
    var strength: Float = 1
    var fade: Float = 1
    var seed: UInt32 = 0
    var count: Int = 1
    var priority: Int = 80
    var delay: Float = 0
    var interval: Float = 0
    var lifetime: Float
    var offset: SIMD3<Float>
    var spread: SIMD3<Float> = .zero    // half extent of the birth volume
    var velocity: SIMD3<Float> = .zero
    var acceleration: SIMD3<Float> = .zero
    var gravity: Float = 0             // positive down
    var rotation: Float = 0
    var spin: Float = 0
    var size: Float                    // diameter
    var noise: Float = 0               // sway displacement
    var orbit: Float = 0               // radius around the vertical axis
    var radial: Float = 0              // outward speed in the camera plane
    var startColor: SIMD4<Float>       // linear HDR with straight alpha
    var endColor: SIMD4<Float>
    var material: SIMD4<Float> = [0.36, 0, 0.08, 0.12] // roughness, transmission, glow, elasticity
    var curve: SIMD4<Float> = [0.17, 0.12, 0.64, 1]    // size rise, attack, fade start, colour exponent
    var threshold: Float = 0           // local intensity required for this layer

    var end: Float { delay + interval * Float(count - 1) + lifetime }
}

private typealias Emitter = EffectEmitter

/// The primary silhouette is readable on its own. Higher intensity adds a
/// reply on the other side, an orbit and finally a short outward scatter.
private enum HeartEffectSystem {
    static let fondness = [
        Emitter(shape: .heart, priority: 96, lifetime: 1.52,
                offset: [0.099, 0.039, 0.130], velocity: [0.033, 0.126, 0.008],
                acceleration: [-0.034, -0.052, 0], rotation: -0.23, spin: 0.30,
                size: 0.064, noise: 0.0065,
                startColor: [1.12, 0.17, 0.27, 0.98], endColor: [1.04, 0.47, 0.51, 0.78],
                material: [0.28, 0.08, 0.15, 0.29], curve: [0.15, 0.07, 0.60, 1.4]),
        Emitter(shape: .glassHeart, priority: 74, delay: 0.28, lifetime: 1.29,
                offset: [-0.098, 0.026, 0.129], velocity: [-0.028, 0.136, 0.012],
                acceleration: [0.018, -0.047, 0], rotation: 0.32, spin: -0.36,
                size: 0.046, noise: 0.009,
                startColor: [1.15, 0.44, 0.49, 0.87], endColor: [1.14, 0.64, 0.51, 0.50],
                material: [0.11, 0.68, 0.11, 0.19], curve: [0.19, 0.12, 0.57, 0.82], threshold: 0.54),
        Emitter(shape: .heartDust, space: .world, blend: .additive, count: 5, priority: 36,
                delay: 0.18, interval: 0.08, lifetime: 1.09,
                offset: [0, 0.083, 0.017], spread: [0.009, 0.016, 0.006],
                velocity: [0, 0.092, 0], spin: 0.36, size: 0.017, noise: 0.008, orbit: 0.152,
                startColor: [1.14, 0.21, 0.32, 0.74], endColor: [1.33, 0.59, 0.43, 0.42],
                material: [0.26, 0, 0.20, 0.16], threshold: 0.72),
        Emitter(shape: .sparkle, space: .world, blend: .additive, count: 5, priority: 30,
                delay: 0.19, lifetime: 0.53, offset: [0.104, 0.082, 0.125],
                velocity: [0.02, 0.055, 0], gravity: 0.17, spin: -1.2, size: 0.019, radial: 0.13,
                startColor: [1.62, 0.90, 0.62, 0.91], endColor: [1.28, 0.20, 0.35, 0.26],
                curve: [0.12, 0.08, 0.32, 1.7], threshold: 0.90)
    ]

    // Two unequal beats originate just off the sternum. The second beat
    // outlives the ring, leaving a field of softly defocused heart lights.
    static let heartbeat = [
        Emitter(shape: .jellyHeart, space: .character, priority: 98, lifetime: 1.18,
                offset: [0.032, 0.026, 0.145], velocity: [0.041, 0.144, 0.015],
                acceleration: [-0.016, -0.177, -0.032], rotation: -0.12, spin: 0.18,
                size: 0.078, noise: 0.006,
                startColor: [1.24, 0.074, 0.19, 1], endColor: [1.4, 0.40, 0.49, 0.92],
                material: [0.22, 0.28, 0.20, 0.42], curve: [0.14, 0.06, 0.64, 1.8]),
        Emitter(shape: .pulse, space: .character, blend: .additive, count: 2, priority: 70,
                delay: 0.08, interval: 0.33, lifetime: 0.51,
                offset: [0.036, 0.038, 0.132], velocity: [0.026, 0.076, 0],
                size: 0.165, startColor: [1.3, 0.28, 0.31, 0.46], endColor: [1.1, 0.16, 0.29, 0.16],
                material: [0.35, 0, 0.14, 0], curve: [0.78, 0.08, 0.31, 0.8], threshold: 0.40),
        Emitter(shape: .animeHeart, priority: 75, delay: 0.37, lifetime: 1.02,
                offset: [-0.101, -0.016, 0.123], velocity: [-0.036, 0.157, 0.004],
                acceleration: [0.034, -0.07, 0], rotation: 0.31, spin: -0.47, size: 0.040, noise: 0.004,
                startColor: [1.12, 0.10, 0.28, 0.99], endColor: [1.08, 0.33, 0.60, 0.82],
                material: [0.39, 0, 0.07, 0.35], curve: [0.11, 0.055, 0.55, 1.40], threshold: 0.58),
        Emitter(shape: .bokehHeart, space: .world, blend: .additive, count: 5, priority: 22,
                delay: 0.24, interval: 0.09, lifetime: 1.04,
                offset: [0, 0.035, -0.14], spread: [0.15, 0.07, 0.092], velocity: [0, 0.15, 0],
                spin: 0.32, size: 0.075, noise: 0.014, orbit: 0.145,
                startColor: [1.38, 0.21, 0.30, 0.51], endColor: [1.32, 0.47, 0.38, 0.18],
                material: [0.74, 0.42, 0.23, 0.04], curve: [0.30, 0.25, 0.57, 1.16], threshold: 0.72),
        Emitter(shape: .heartDust, space: .character, count: 7, priority: 48, delay: 0.39, lifetime: 0.76,
                offset: [0.048, 0.069, 0.14], velocity: [0, 0.107, 0.017], gravity: 0.19, spin: 1.08,
                size: 0.021, noise: 0.004, radial: 0.21,
                startColor: [1.27, 0.18, 0.3, 0.91], endColor: [1.1, 0.54, 0.47, 0.47],
                curve: [0.13, 0.06, 0.51, 1.2], threshold: 0.86)
    ]

    static let shy = [
        Emitter(shape: .heartDust, priority: 91, delay: 0.12, lifetime: 1.14,
                offset: [0.082, -0.032, 0.125], velocity: [0.034, 0.034, 0.006],
                acceleration: [-0.019, 0.085, 0], rotation: -0.36, spin: 0.4, size: 0.028, noise: 0.004,
                startColor: [1.22, 0.35, 0.38, 0.94], endColor: [1.10, 0.23, 0.34, 0.76],
                material: [0.33, 0.10, 0.095, 0.14], curve: [0.22, 0.2, 0.69, 0.89]),
        Emitter(shape: .glint, blend: .additive, count: 2, priority: 44, interval: 0.19, lifetime: 0.59,
                offset: [0.063, -0.039, 0.115], spread: [0.008, 0.005, 0.002],
                velocity: [0.02, 0.008, 0], rotation: 0.12, size: 0.017,
                startColor: [1.21, 0.61, 0.42, 0.57], endColor: [1.10, 0.26, 0.32, 0.13],
                curve: [0.26, 0.23, 0.39, 1.3]),
        Emitter(shape: .bokehHeart, priority: 52, delay: 0.42, lifetime: 0.96,
                offset: [0.098, -0.038, 0.115], velocity: [0.015, 0.079, 0.022],
                rotation: 0.13, spin: -0.44, size: 0.019, noise: 0.004,
                startColor: [1.12, 0.18, 0.28, 0.75], endColor: [1.31, 0.51, 0.51, 0.45], threshold: 0.63)
    ]

    static let playful = [
        Emitter(shape: .animeHeart, priority: 92, lifetime: 1.00,
                offset: [0.087, -0.044, 0.124], velocity: [0.135, 0.24, 0.016],
                acceleration: [-0.25, 0, 0], gravity: 0.32, rotation: -0.55, spin: 0.98,
                size: 0.052, noise: 0.004,
                startColor: [1.13, 0.14, 0.42, 1], endColor: [1.27, 0.36, 0.23, 0.82],
                material: [0.44, 0, 0.10, 0.42], curve: [0.13, 0.057, 0.68, 1.9]),
        Emitter(shape: .ribbon, priority: 52, delay: 0.04, lifetime: 0.97,
                offset: [0.084, -0.049, 0.119], velocity: [0.135, 0.24, 0.016],
                acceleration: [-0.25, 0, 0], gravity: 0.32, size: 0.009,
                startColor: [1.21, 0.39, 0.63, 0.62], endColor: [1.12, 0.27, 0.22, 0.19],
                curve: [0.16, 0.10, 0.59, 1]),
        Emitter(shape: .sparkle, blend: .additive, count: 2, priority: 54, delay: 0.24,
                interval: 0.13, lifetime: 0.46, offset: [-0.091, 0.026, 0.118],
                spread: [0.019, 0.024, 0], velocity: [-0.018, 0.045, 0], spin: -1.7, size: 0.028,
                startColor: [1.7, 1.2, 0.62, 0.92], endColor: [1.15, 0.58, 0.42, 0.44], threshold: 0.64)
    ]
}

/// Displeasure is a short exhale with a smaller, delayed temple mark at
/// high intensity. Jealousy draws inward. The full mark for anger sits
/// above the orbital rim and slightly forward of the fringe.
private enum AngerEffectSystem {
    static let anger = [
        Emitter(shape: .anger, priority: 100, lifetime: 0.96,
                offset: [0.090, 0.092, 0.132], velocity: [0, 0.015, 0],
                rotation: -0.19, spin: 0.17, size: 0.072, noise: 0.0017,
                startColor: [1.50, 0.048, 0.024, 1], endColor: [0.92, 0.015, 0.037, 0.96],
                material: [0.48, 0, 0.07, 0.46], curve: [0.115, 0.05, 0.74, 0.59]),
        Emitter(shape: .steam, count: 2, priority: 47,
                delay: 0.06, interval: 0.21, lifetime: 0.93,
                offset: [0.116, 0.087, 0.092], spread: [0.009, 0.008, 0.009],
                velocity: [0.067, 0.084, -0.03], acceleration: [-0.095, 0.14, 0],
                spin: 0.52, size: 0.064, noise: 0.01,
                startColor: [1.34, 0.37, 0.129, 0.36], endColor: [1.16, 0.73, 0.58, 0.16],
                material: [0.78, 0.60, 0.05, 0], curve: [0.54, 0.21, 0.47, 0.83]),
        Emitter(shape: .impact, count: 4, priority: 61, delay: 0.04, lifetime: 0.29,
                offset: [0.094, 0.105, 0.122], size: 0.054, radial: 0.29,
                startColor: [1.53, 0.22, 0.05, 1], endColor: [1.11, 0.04, 0.031, 0.51],
                material: [0.47, 0, 0.086, 0.28], curve: [0.22, 0.08, 0.53, 1.3], threshold: 0.48),
        Emitter(shape: .pulse, blend: .additive, priority: 60, delay: 0.12, lifetime: 0.34,
                offset: [0.091, 0.097, 0.120], size: 0.181,
                startColor: [1.74, 0.19, 0.03, 0.56], endColor: [1.13, 0.07, 0.02, 0.18],
                material: [0.32, 0, 0.19, 0.1], curve: [0.66, 0.07, 0.33, 1.7], threshold: 0.61),
        Emitter(shape: .shard, space: .world, count: 5, priority: 38, delay: 0.15, lifetime: 0.46,
                offset: [0.098, 0.102, 0.121], velocity: [0.065, 0.17, 0.012],
                gravity: 0.51, spin: -3.8, size: 0.02, radial: 0.206,
                startColor: [1.48, 0.18, 0.036, 0.91], endColor: [0.61, 0.013, 0.058, 0.48],
                curve: [0.12, 0.07, 0.48, 0.72], threshold: 0.74),
        Emitter(shape: .streak, space: .screen, count: 7, priority: 30, delay: 0.035, lifetime: 0.24,
                offset: [0, 0.121, 0], spread: [0.058, 0.015, 0], velocity: [0, 0.18, 0],
                size: 0.071, radial: 0.41, startColor: [1.35, 0.22, 0.095, 0.67],
                endColor: [1.12, 0.064, 0.023, 0.22], curve: [0.23, 0.16, 0.39, 1.6], threshold: 0.87)
    ]

    static let displeasure = [
        Emitter(shape: .steam, priority: 82, lifetime: 0.88,
                offset: [-0.092, -0.052, 0.125], velocity: [-0.106, 0.01, 0],
                acceleration: [0.15, 0.177, -0.045], rotation: 0.52, spin: -0.91,
                size: 0.054, noise: 0.004,
                startColor: [1.02, 0.41, 0.25, 0.58], endColor: [1.15, 0.69, 0.52, 0.21],
                material: [0.72, 0.46, 0.06, 0.13], curve: [0.38, 0.12, 0.46, 1.49]),
        Emitter(shape: .impact, priority: 64, delay: 0.09, lifetime: 0.31,
                offset: [-0.102, -0.029, 0.124], velocity: [-0.081, 0.055, 0],
                rotation: 1.02, size: 0.032,
                startColor: [1.13, 0.21, 0.067, 0.90], endColor: [1.03, 0.34, 0.098, 0.32], threshold: 0.55),
        Emitter(shape: .anger, priority: 86, delay: 0.24, lifetime: 0.63,
                offset: [0.087, 0.092, 0.132], rotation: 0.42, spin: -0.43, size: 0.039,
                startColor: [1.43, 0.28, 0.09, 0.91], endColor: [1.08, 0.112, 0.08, 0.46],
                material: [0.54, 0, 0.02, 0.27], curve: [0.17, 0.10, 0.60, 1], threshold: 0.82)
    ]

    static let jealousy = [
        Emitter(shape: .shard, count: 3, priority: 81, interval: 0.095, lifetime: 0.80,
                offset: [0.153, 0.073, 0.132], spread: [0.005, 0.021, 0.005],
                velocity: [-0.126, -0.009, 0], acceleration: [0.18, -0.022, 0],
                rotation: 0.88, spin: 0.31, size: 0.034, noise: 0.003,
                startColor: [0.63, 0.99, 0.59, 0.94], endColor: [0.34, 0.19, 0.70, 0.83],
                material: [0.25, 0.21, 0.08, 0.22], curve: [0.20, 0.11, 0.70, 0.74]),
        Emitter(shape: .ribbon, priority: 62, delay: 0.15, lifetime: 0.98,
                offset: [-0.128, 0.076, 0.122], velocity: [0.07, 0.021, -0.016],
                acceleration: [-0.082, -0.16, 0], size: 0.014, noise: 0.009,
                startColor: [0.65, 0.46, 0.91, 0.75], endColor: [0.30, 0.18, 0.48, 0.25],
                curve: [0.22, 0.23, 0.57, 1.51])
    ]
}

private enum RadiantEffects {
    static let joy = [
        Emitter(shape: .blossom, count: 4, priority: 86, interval: 0.135, lifetime: 1.4,
                offset: [0.121, -0.048, 0.121], spread: [0.026, 0.048, 0.018],
                velocity: [0.042, 0.194, -0.023], acceleration: [-0.062, 0, 0], gravity: 0.107,
                spin: 2.35, size: 0.037, noise: 0.016,
                startColor: [1.27, 0.38, 0.32, 0.93], endColor: [1.30, 0.83, 0.47, 0.54],
                material: [0.53, 0.14, 0.10, 0.17], curve: [0.2, 0.12, 0.64, 0.78]),
        Emitter(shape: .sparkle, blend: .additive, count: 3, priority: 68, delay: 0.14,
                interval: 0.21, lifetime: 0.62, offset: [-0.11, 0.03, 0.118],
                spread: [0.027, 0.04, 0.005], velocity: [0, 0.094, 0], spin: 0.86, size: 0.044,
                startColor: [1.86, 1.30, 0.58, 0.96], endColor: [1.46, 0.61, 0.34, 0.38],
                curve: [0.21, 0.12, 0.45, 1.32]),
        Emitter(shape: .heartDust, space: .character, count: 4, priority: 39, delay: 0.42,
                interval: 0.095, lifetime: 1.02, offset: [0, 0.094, 0.08],
                velocity: [0, 0.17, 0], spin: 0.52, size: 0.025, noise: 0.008, orbit: 0.162,
                startColor: [1.22, 0.19, 0.26, 0.82], endColor: [1.47, 0.59, 0.56, 0.51], threshold: 0.68)
    ]

    static let excitement = [
        Emitter(shape: .star, priority: 92, lifetime: 0.82, offset: [-0.088, 0.038, 0.13],
                velocity: [-0.108, 0.22, 0.009], acceleration: [0.19, 0, 0], gravity: 0.32,
                rotation: 0.35, spin: 2.43, size: 0.063,
                startColor: [1.78, 0.76, 0.07, 1], endColor: [1.54, 0.25, 0.10, 0.66],
                material: [0.24, 0, 0.18, 0.36], curve: [0.15, 0.065, 0.55, 1.82]),
        Emitter(shape: .sparkle, space: .world, blend: .additive, count: 5, priority: 67,
                delay: 0.12, interval: 0.072, lifetime: 0.59, offset: [0.095, 0.078, 0.123],
                velocity: [0.025, 0.161, 0.017], gravity: 0.36, spin: -2.2, size: 0.036, radial: 0.14,
                startColor: [1.74, 1.52, 0.62, 0.98], endColor: [0.91, 0.68, 1.30, 0.51],
                curve: [0.16, 0.10, 0.43, 1.87]),
        Emitter(shape: .ribbon, space: .world, blend: .additive, count: 4, priority: 42,
                delay: 0.16, interval: 0.046, lifetime: 0.81, offset: [0, 0.117, -0.045],
                velocity: [0, 0.21, 0], gravity: 0.51, size: 0.012, noise: 0.009, radial: 0.32,
                startColor: [1.76, 0.81, 0.18, 0.71], endColor: [1.13, 0.32, 0.15, 0.28],
                threshold: 0.71)
    ]

    static let pride = [
        Emitter(shape: .glint, blend: .additive, priority: 94, lifetime: 0.77,
                offset: [0.082, 0.027, 0.123], velocity: [0.053, 0.023, 0],
                rotation: -0.46, spin: 1.42, size: 0.072,
                startColor: [1.91, 1.63, 0.85, 1], endColor: [1.31, 0.85, 0.34, 0.67],
                material: [0.14, 0.02, 0.19, 0.23], curve: [0.115, 0.068, 0.48, 1.72]),
        Emitter(shape: .star, priority: 69, delay: 0.13, lifetime: 0.73,
                offset: [0.111, 0.076, 0.125], velocity: [-0.02, 0.054, -0.012],
                rotation: 0.65, spin: -0.84, size: 0.032,
                startColor: [1.51, 0.77, 0.09, 0.96], endColor: [1.17, 0.48, 0.07, 0.43]),
        Emitter(shape: .impact, count: 2, priority: 51, delay: 0.075, interval: 0.061, lifetime: 0.28,
                offset: [-0.102, 0.080, 0.123], spread: [0.004, 0.012, 0],
                velocity: [-0.089, 0.121, 0], rotation: 0.64, size: 0.042,
                startColor: [1.58, 0.82, 0.21, 0.95], endColor: [1.24, 0.42, 0.08, 0.48],
                threshold: 0.48)
    ]
}

private enum QuietEffects {
    // A catchlight clings beneath the lower lid before slipping down the
    // cheek. The wider, falling motes used for sadness occupy another depth.
    static let hurt = [
        Emitter(shape: .tear, priority: 92, lifetime: 1.56,
                offset: [0.055, -0.024, 0.114], velocity: [0.009, 0, 0], gravity: 0.048,
                rotation: -0.084, size: 0.022,
                startColor: [0.72, 1.12, 1.38, 0.92], endColor: [0.33, 0.60, 1.01, 0.69],
                material: [0.08, 0.58, 0.15, 0.06], curve: [0.34, 0.23, 0.76, 1.83]),
        Emitter(shape: .glint, blend: .additive, priority: 66, delay: 0.29, lifetime: 0.79,
                offset: [0.056, -0.028, 0.116], velocity: [0.01, -0.012, 0], gravity: 0.03,
                rotation: 0.16, spin: 0.63, size: 0.022,
                startColor: [1.26, 1.58, 1.86, 0.97], endColor: [0.61, 0.90, 1.24, 0.49],
                material: [0.11, 0.22, 0.16, 0], curve: [0.27, 0.31, 0.44, 0.91]),
        Emitter(shape: .tear, priority: 60, delay: 0.31, lifetime: 1.17,
                offset: [-0.055, -0.026, 0.114], velocity: [-0.005, -0.004, 0], gravity: 0.022,
                size: 0.015, startColor: [0.65, 1.06, 1.22, 0.82], endColor: [0.23, 0.55, 0.79, 0.53],
                material: [0.09, 0.51, 0.09, 0.05], curve: [0.43, 0.36, 0.68, 1.06], threshold: 0.75)
    ]

    static let sadness = [
        Emitter(shape: .dust, count: 6, priority: 76, interval: 0.11, lifetime: 1.74,
                offset: [-0.123, 0.06, 0.110], spread: [0.037, 0.085, 0.026],
                velocity: [-0.019, -0.045, 0], gravity: 0.088,
                spin: 0.21, size: 0.027, noise: 0.011,
                startColor: [0.43, 0.53, 0.97, 0.71], endColor: [0.22, 0.25, 0.45, 0.27],
                material: [0.52, 0.1, 0.04, 0], curve: [0.34, 0.27, 0.61, 0.65]),
        Emitter(shape: .ribbon, space: .world, count: 2, priority: 56, delay: 0.17, interval: 0.26,
                lifetime: 1.44, offset: [0.123, 0.074, 0.098], spread: [0.018, 0.023, 0.023],
                velocity: [0.027, -0.082, 0], gravity: 0.11, size: 0.006, noise: 0.006,
                startColor: [0.47, 0.61, 0.85, 0.57], endColor: [0.26, 0.30, 0.57, 0.18],
                material: [0.39, 0.28, 0.04, 0], curve: [0.23, 0.24, 0.49, 0.73])
    ]

    static let fatigue = [
        Emitter(shape: .sleepy, count: 2, priority: 84, interval: 0.54, lifetime: 1.54,
                offset: [0.092, 0.044, 0.12], velocity: [0.054, 0.062, 0.005],
                acceleration: [-0.06, 0.017, 0], rotation: -0.23, spin: 0.32, size: 0.045, noise: 0.009,
                startColor: [0.68, 0.68, 1.16, 0.84], endColor: [0.48, 0.52, 1.07, 0.37],
                material: [0.58, 0.11, 0.092, 0.076], curve: [0.36, 0.29, 0.60, 1.01]),
        Emitter(shape: .dust, count: 3, priority: 43, delay: 0.24, interval: 0.32, lifetime: 1.18,
                offset: [0.109, 0.028, 0.096], spread: [0.018, 0.022, 0.023],
                velocity: [0.025, 0.071, -0.04], size: 0.034, noise: 0.013,
                startColor: [0.98, 0.83, 1.36, 0.53], endColor: [0.48, 0.61, 1.19, 0.26],
                material: [0.65, 0.3, 0.12, 0], curve: [0.41, 0.35, 0.54, 1.3])
    ]

    static let resignation = [
        Emitter(shape: .ellipsis, priority: 83, lifetime: 1.44, offset: [-0.107, 0.104, 0.122],
                velocity: [0, -0.009, 0], gravity: 0.034, rotation: 0.10, spin: 0.09, size: 0.068,
                startColor: [0.9, 0.82, 0.74, 0.91], endColor: [0.54, 0.46, 0.54, 0.59],
                material: [0.5, 0, 0.03, 0], curve: [0.13, 0.15, 0.66, 0.93]),
        Emitter(shape: .steam, priority: 67, delay: 0.34, lifetime: 1.15,
                offset: [0.074, -0.060, 0.125], velocity: [0.112, -0.073, 0.021],
                acceleration: [-0.095, 0.19, 0], rotation: -0.8, spin: 0.75,
                size: 0.072, noise: 0.006, startColor: [1.1, 0.93, 0.73, 0.50],
                endColor: [0.76, 0.73, 0.83, 0.15],
                material: [0.77, 0.51, 0.018, 0], curve: [0.47, 0.14, 0.42, 1.21])
    ]

    static let thinking = [
        Emitter(shape: .ellipsis, priority: 86, lifetime: 1.87,
                offset: [0.103, 0.086, 0.134], velocity: [0, 0.024, -0.012],
                rotation: -0.11, spin: 0.076, size: 0.066, noise: 0.003,
                startColor: [0.93, 1.26, 1.33, 0.91], endColor: [0.58, 0.85, 1.07, 0.66],
                material: [0.32, 0.15, 0.055, 0.068], curve: [0.28, 0.22, 0.71, 1.11]),
        Emitter(shape: .pulse, count: 2, priority: 57, delay: 0.07, interval: 0.44, lifetime: 1.20,
                offset: [0.085, 0.047, 0.124], velocity: [0.009, 0.033, 0],
                size: 0.028, noise: 0.003, startColor: [0.53, 1.08, 1.32, 0.69],
                endColor: [0.34, 0.66, 1.17, 0.33], material: [0.14, 0.42, 0.065, 0],
                curve: [0.59, 0.32, 0.57, 1.40])
    ]

    static let relaxation = [
        Emitter(shape: .blossom, space: .character, count: 3, priority: 75, interval: 0.34,
                lifetime: 1.66, offset: [-0.058, 0.064, 0.126], spread: [0.018, 0.028, 0.012],
                velocity: [0.027, 0.060, 0], acceleration: [-0.044, -0.052, 0],
                spin: -0.78, size: 0.039, noise: 0.014, orbit: 0.110,
                startColor: [0.52, 1.08, 0.76, 0.83], endColor: [1.08, 0.94, 0.61, 0.48],
                material: [0.58, 0.2, 0.07, 0], curve: [0.35, 0.32, 0.66, 1.29]),
        Emitter(shape: .dust, space: .world, blend: .additive, count: 5, priority: 31, delay: 0.05,
                interval: 0.22, lifetime: 1.37, offset: [0, -0.16, -0.02], spread: [0.19, 0.041, 0.05],
                velocity: [0.006, 0.112, 0], gravity: 0.045, size: 0.019, noise: 0.012,
                startColor: [1.07, 0.90, 0.49, 0.65], endColor: [0.67, 1.13, 0.81, 0.31],
                material: [0.64, 0.16, 0.16, 0], curve: [0.4, 0.33, 0.62, 1.07])
    ]
}

private enum ReactionEffects {
    static let surprise = [
        Emitter(shape: .exclamation, priority: 98, lifetime: 0.78,
                offset: [-0.086, 0.066, 0.128], velocity: [-0.03, 0.17, 0],
                gravity: 0.37, rotation: 0.21, spin: -0.18, size: 0.082,
                startColor: [1.76, 0.80, 0.12, 1], endColor: [1.13, 0.40, 0.072, 0.85],
                material: [0.42, 0, 0.12, 0.36], curve: [0.135, 0.05, 0.65, 1.86]),
        Emitter(shape: .glint, blend: .additive, count: 4, priority: 75, delay: 0.05, lifetime: 0.45,
                offset: [-0.092, 0.113, 0.124], velocity: [0, 0.078, 0], spin: 1.55, size: 0.031,
                radial: 0.18, startColor: [1.78, 1.26, 0.48, 0.97], endColor: [1.46, 0.63, 0.30, 0.57],
                curve: [0.13, 0.062, 0.44, 1.09]),
        Emitter(shape: .impact, count: 4, priority: 48, delay: 0.055, lifetime: 0.32,
                offset: [0.087, 0.125, 0.13], velocity: [0.05, 0.102, 0], size: 0.048, radial: 0.25,
                startColor: [1.59, 1.07, 0.40, 0.90], endColor: [1.23, 0.61, 0.22, 0.46],
                curve: [0.18, 0.08, 0.58, 0.81], threshold: 0.55)
    ]

    static let confusion = [
        Emitter(shape: .question, priority: 90, lifetime: 1.38,
                offset: [0.105, 0.051, 0.126], velocity: [-0.027, 0.119, 0],
                acceleration: [0.032, -0.09, 0], rotation: -0.36, spin: 0.51,
                size: 0.074, noise: 0.008,
                startColor: [0.47, 0.61, 1.29, 0.95], endColor: [0.86, 0.58, 1.11, 0.73],
                material: [0.36, 0, 0.073, 0.26], curve: [0.22, 0.13, 0.68, 1.03]),
        Emitter(shape: .dust, count: 3, priority: 59, delay: 0.08, interval: 0.24, lifetime: 0.81,
                offset: [0.102, 0.06, 0.135], velocity: [-0.004, 0.063, 0], size: 0.019, noise: 0.005,
                orbit: 0.044, startColor: [0.69, 0.83, 1.52, 0.79], endColor: [0.69, 0.47, 1.11, 0.43],
                curve: [0.28, 0.15, 0.48, 1.6])
    ]

    static let embarrassment = [
        Emitter(shape: .sweat, priority: 93, delay: 0.095, lifetime: 1.17,
                offset: [-0.089, 0.074, 0.129], velocity: [-0.019, 0.012, 0],
                gravity: 0.126, rotation: 0.21, spin: -0.12, size: 0.048,
                startColor: [0.50, 1.07, 1.39, 0.96], endColor: [0.21, 0.56, 1.18, 0.71],
                material: [0.13, 0.47, 0.10, 0.23], curve: [0.15, 0.08, 0.72, 1.58]),
        Emitter(shape: .glint, blend: .additive, priority: 67, delay: 0.17, lifetime: 0.59,
                offset: [-0.083, 0.075, 0.131], velocity: [-0.019, 0.003, 0],
                gravity: 0.126, spin: -0.79, size: 0.021,
                startColor: [1.05, 1.45, 1.87, 0.89], endColor: [0.47, 0.98, 1.35, 0.49]),
        Emitter(shape: .ellipsis, priority: 44, delay: 0.44, lifetime: 0.72,
                offset: [0.10, 0.094, 0.122], size: 0.04,
                startColor: [1.1, 0.78, 0.86, 0.79], endColor: [0.59, 0.52, 0.85, 0.34], threshold: 0.6)
    ]

    static let nervousness = [
        Emitter(shape: .shard, count: 3, priority: 73, interval: 0.17, lifetime: 0.63,
                offset: [0.102, 0.065, 0.127], spread: [0.012, 0.043, 0],
                velocity: [0.052, -0.073, 0], gravity: 0.046, rotation: 0.13, spin: -0.51,
                size: 0.034, noise: 0.007,
                startColor: [0.55, 0.84, 1.16, 0.93], endColor: [0.36, 0.34, 0.65, 0.51],
                material: [0.39, 0.18, 0.065, 0.125], curve: [0.17, 0.11, 0.60, 1.36]),
        Emitter(shape: .streak, count: 3, priority: 59, delay: 0.175, interval: 0.17, lifetime: 0.46,
                offset: [-0.102, 0.083, 0.127], spread: [0.022, 0.014, 0],
                velocity: [-0.037, -0.066, 0], gravity: 0.12, rotation: -0.20, size: 0.05, noise: 0.004,
                startColor: [0.62, 0.68, 1.41, 0.73], endColor: [0.36, 0.34, 0.69, 0.37],
                curve: [0.21, 0.16, 0.50, 0.73])
    ]
}

enum EffectLibrary {
    /// Anchors are in each rig's bind-scale metres. The palette tint is
    /// multiplicative in linear light so glass highlights can stay above one.
    private struct Look {
        let temple: Float
        let tint: SIMD4<Float>
        let drift: Float
        let finish: EffectShape
        let accent: EffectShape

        init(_ character: CompanionCharacter) {
            switch character {
            case .lumine:
                temple = 1
                tint = [1.08, 1.02, 0.91, 1]
                drift = 0.94
                finish = .heart
                accent = .sparkle
            case .ribbon:
                temple = 1.035
                tint = [1.11, 0.95, 1.04, 1]
                drift = 1.16
                finish = .jellyHeart
                accent = .blossom
            }
        }
    }

    private static func recipe(_ emotion: CompanionEmotion) -> [EffectEmitter] {
        switch emotion {
        case .fondness: HeartEffectSystem.fondness
        case .heartbeat: HeartEffectSystem.heartbeat
        case .shy: HeartEffectSystem.shy
        case .playful: HeartEffectSystem.playful
        case .joy: RadiantEffects.joy
        case .excitement: RadiantEffects.excitement
        case .pride: RadiantEffects.pride
        case .anger: AngerEffectSystem.anger
        case .displeasure: AngerEffectSystem.displeasure
        case .jealousy: AngerEffectSystem.jealousy
        case .hurt: QuietEffects.hurt
        case .sadness: QuietEffects.sadness
        case .surprise: ReactionEffects.surprise
        case .confusion: ReactionEffects.confusion
        case .embarrassment: ReactionEffects.embarrassment
        case .nervousness: ReactionEffects.nervousness
        case .fatigue: QuietEffects.fatigue
        case .resignation: QuietEffects.resignation
        case .thinking: QuietEffects.thinking
        case .relaxation: QuietEffects.relaxation
        }
    }

    static func duration(for emotion: CompanionEmotion) -> Float {
        recipe(emotion).reduce(0) { max($0, $1.end) }
    }

    /// Evaluate from the presentation clock. Mirroring and per-emitter seeds
    /// stay constant even when a second emotion interrupts the first one.
    static func emitters(for timelines: [EffectTimeline], character: CompanionCharacter) -> [EffectEmitter] {
        guard !timelines.isEmpty else { return [] }
        let look = Look(character)
        var result: [EffectEmitter] = []
        result.reserveCapacity(12)
        for event in timelines where event.age >= 0 && event.age < event.duration && event.opacity > 0 {
            let mirror: Float = event.seed & 0x4000_0000 == 0 ? 1 : -1
            for (layer, prototype) in recipe(event.emotion).enumerated() where event.intensity >= prototype.threshold {
                var e = prototype
                // A small moment has one readable primary silhouette. A
                // medium beat can answer it with a short secondary trail.
                // Preserve the original geometry and key poses for a peak.
                switch event.tier {
                case .subtle:
                    guard layer == 0 else { continue }
                    e.count = 1
                    e.size *= 0.84
                    e.delay = min(e.delay, 0.10)
                    e.lifetime = min(e.lifetime, 0.78)
                    e.curve.x = min(e.curve.x, 0.23)
                    e.curve.y = min(e.curve.y, 0.15)
                case .medium:
                    guard layer < 3 else { continue }
                    e.count = min(e.count, layer == 0 ? 3 : 2)
                case .strong: break
                }
                e.age = event.age
                e.strength = event.intensity
                e.fade = event.opacity
                e.seed = event.seed ^ (UInt32(layer + 1) &* 0x85eb_ca6b)
                e.startColor *= look.tint
                e.endColor *= look.tint
                if e.space == .bone { e.offset.x *= look.temple }
                // Ribbon's high crown shifts the close-up crop up the torso.
                // Keep the initial beat visible even with motion disabled.
                if e.space == .character && character == .ribbon { e.offset.y += 0.046 }
                if e.space != .character {
                    e.offset.x *= mirror
                    e.velocity.x *= mirror
                    e.acceleration.x *= mirror
                    e.spin *= mirror
                    e.rotation *= mirror
                }
                if e.shape == .heart {
                    e.shape = look.finish
                    switch look.finish {
                    case .glassHeart: e.material = [0.09, 0.61, 0.14, 0.17]
                    case .jellyHeart: e.material = [0.22, 0.23, 0.12, 0.38]
                    case .animeHeart: e.material = [0.46, 0, 0.08, 0.22]
                    default: break
                    }
                }
                if e.shape == .sparkle && e.priority < 70 { e.shape = look.accent }
                e.spin *= look.drift
                e.noise *= look.drift
                if event.brightening > 0 {
                    // Outgoing hearts warm in place while incoming stars appear.
                    let highlight = SIMD4<Float>(1.54, 0.99, 0.54, 0)
                    let amount = event.brightening
                    e.startColor += (highlight - e.startColor) * SIMD4(amount, amount, amount, 0)
                    e.endColor += (highlight - e.endColor) * SIMD4(amount, amount, amount, 0)
                    e.material.z += amount * 0.12
                }
                // The incoming contour receives the first slots on low tiers.
                // Supporting layers yield gracefully as the older cue releases.
                e.priority += (event.direct ? 4 : 0) - Int(20 * (1 - e.fade))
                result.append(e)
            }
        }
        result.sort { $0.priority > $1.priority }
        return result
    }
}
