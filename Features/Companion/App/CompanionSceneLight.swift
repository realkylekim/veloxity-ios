import UIKit
import simd

/// How each scene is lit, by day and by night. Every pair is painted for its
/// own place: a day can be overcast and a night can glow.
nonisolated extension CompanionStage {
    typealias Vector = SIMD3<Float>
    typealias Rig = (
        key: Vector, window: Vector, fill: Vector,
        keyColor: Vector, windowColor: Vector, bounce: Vector
    )

    /// Linear chromaticities plus radiance in w. Ambient.w is the scene EV
    /// trim. The first four diffuse SH coefficients include the cosine kernel
    /// and basis normalization, so the shader needs only three multiply-adds.
    struct SceneLightingProfile {
        typealias Color = SIMD4<Float>
        var key, fill, rim, bounce, shadow, ambient, shX, shY, shZ: Color
        static let zero = Self(key: .zero, fill: .zero, rim: .zero, bounce: .zero,
                               shadow: .zero, ambient: .zero, shX: .zero, shY: .zero, shZ: .zero)

        mutating func accumulate(_ other: Self, _ w: Float) {
            key += other.key * w
            fill += other.fill * w
            rim += other.rim * w
            bounce += other.bounce * w
            shadow += other.shadow * w
            ambient += other.ambient * w
            shX += other.shX * w
            shY += other.shY * w
            shZ += other.shZ * w
        }
    }

    /// Colours of one time of day, in the order key, fill, rim, bounce, shadow, sky.
    private struct Palette {
        let colors: [Int]
        let power, ev, rim: Float
        init(_ key: Int, _ fill: Int, _ rim: Int, _ bounce: Int, _ shadow: Int, _ sky: Int,
             _ power: Float, _ ev: Float, edge: Float) {
            colors = [key, fill, rim, bounce, shadow, sky]
            self.power = power
            self.ev = ev
            self.rim = edge
        }

        var profile: SceneLightingProfile {
            func linear(_ hex: Int, _ intensity: Float) -> SIMD4<Float> {
                func decode(_ channel: Int) -> Float {
                    let s = Float(channel & 255) / 255
                    return s <= 0.04045 ? s / 12.92 : powf((s + 0.055) / 1.055, 2.4)
                }
                return [decode(hex >> 16), decode(hex >> 8), decode(hex), intensity]
            }
            let k = linear(colors[0], power), f = linear(colors[1], 1.12), r = linear(colors[2], 1.08)
            let ground = linear(colors[3], 0.25), overhead = linear(colors[5], ev)
            // Upper/lower hemisphere irradiance is affine in the surface up
            // vector. Two softer lobes model side walls and rear window spill.
            let low = ground * 0.32
            let mean = (overhead + low) * 0.5 + f * 0.14 + r * 0.09
            let vertical = (overhead - low) * 0.5
            let across = (r - f) * 0.11
            let along = (f - r) * 0.07
            return .init(key: k, fill: f, rim: linear(colors[2], rim), bounce: ground, shadow: linear(colors[4], 0.82),
                         ambient: [mean.x, mean.y, mean.z, ev], shX: [across.x, across.y, across.z, 0],
                         shY: [vertical.x, vertical.y, vertical.z, 0], shZ: [along.x, along.y, along.z, 0])
        }
    }

    /// Day, then night, in the order of `backgrounds`.
    private static let profiles: [(day: SceneLightingProfile, night: SceneLightingProfile)] = [
        (Palette(0xFFF1DC, 0xE9ECF6, 0xFFDCA0, 0xEFE6DA, 0x6A6C7D, 0xF2EFEA, 1.16,  0.02, edge: 1.46),
         Palette(0xFFE9CB, 0xD3D8E8, 0xFFCF86, 0xD8CDC0, 0x5A5D70, 0xD6D3D0, 1.14, -0.02, edge: 1.52)),
        (Palette(0xF1F6FF, 0xD0E1FC, 0xDCEBFF, 0xDDE4EE, 0x5C677F, 0xE0EBFA, 1.12,  0.00, edge: 1.46),
         Palette(0xE6EEFF, 0xB2CBF4, 0xC8DEFF, 0xC2CCDC, 0x4C5976, 0xC2D3EE, 1.10, -0.03, edge: 1.58)),
        (Palette(0xFFE4C6, 0xBBA4C6, 0xFFC683, 0xFFA56B, 0x6A3C5C, 0xFFE3CE, 1.16, -0.02, edge: 1.36),
         Palette(0xFFE3C2, 0xC2C0C8, 0xFFB868, 0xC6B6A6, 0x4E505E, 0xC4BEBC, 1.11, -0.04, edge: 1.85)),
        (Palette(0xFFE6CC, 0xA59BC4, 0xFFCF9A, 0xD99A78, 0x56446E, 0xE6D3DC, 1.09, -0.02, edge: 1.36),
         Palette(0xC7C9FF, 0x746DA6, 0xA9DBFF, 0xFFAD77, 0x393450, 0x9695E0, 1.03, -0.15, edge: 1.44)),
        (Palette(0xFFF3DB, 0xA5D9DF, 0xDAFFF3, 0xA6C5C5, 0x46576A, 0xDEFBFF, 1.05,  0.01, edge: 1.28),
         Palette(0xC4DAFF, 0x5F8FB8, 0x8FE0F0, 0x6E8FB8, 0x27375E, 0x8FB4E6, 1.02, -0.10, edge: 1.46)),
        (Palette(0xFFCEB7, 0xCFACCB, 0xFFB087, 0xF08E87, 0x5A395D, 0xFFC6CB, 1.11, -0.02, edge: 1.40),
         Palette(0xD9C2F0, 0x8A78C0, 0xFF9E9A, 0xA86A98, 0x3A2A60, 0xA892DC, 1.03, -0.08, edge: 1.46)),
        (Palette(0xFFEBDD, 0xBFC8EE, 0xBFF5EC, 0xD6D8F5, 0x5C5A8E, 0xDCE6FF, 1.06,  0.00, edge: 1.28),
         Palette(0xBDBFF6, 0x897BB9, 0x87EEE9, 0x91A7F5, 0x302B57, 0xAABEF6, 1.05, -0.10, edge: 1.48)),
        (Palette(0xEEF3FC, 0xC4D3EA, 0xDCEAFF, 0xCED8E4, 0x566480, 0xD6E2F2, 1.10,  0.00, edge: 1.62),
         Palette(0xE4ECFA, 0xA9BEE0, 0xD2E4FF, 0xB4C2D4, 0x455372, 0xB4C6E2, 1.06, -0.04, edge: 1.90))
    ].map { ($0.0.profile, $0.1.profile) }

    /// An appearance picked in the app wins. Otherwise the device decides.
    static func isNight(chosen: String?, system: UIUserInterfaceStyle) -> Bool {
        chosen == "Light" ? false : chosen == "Dark" ? true : system != .light
    }

    static func profile(_ weights: SIMD8<Float>, night: Float) -> SceneLightingProfile {
        var result = SceneLightingProfile.zero
        for i in backgrounds.indices where weights[i] > 0 {
            if night < 1 { result.accumulate(profiles[i].day, weights[i] * (1 - night)) }
            if night > 0 { result.accumulate(profiles[i].night, weights[i] * night) }
        }
        return result
    }

    /// Lamps keep their place from day to night, so a shadow never swings across
    /// the face with the system appearance. Only candlelight moves, to its flames.
    static func lights(_ scene: Int, night: Float) -> Rig {
        func rig(_ key: Vector, _ window: Vector, _ fill: Vector,
                 day: (Vector, Vector, Vector), dark: (Vector, Vector, Vector)) -> Rig {
            func mix(_ a: Vector, _ b: Vector) -> Vector { night <= 0 ? a : night >= 1 ? b : a * (1 - night) + b * night }
            return (key, window, fill, mix(day.0, dark.0), mix(day.1, dark.1), mix(day.2, dark.2))
        }
        switch scene {
        case 1: // Blue hour: cool sky fill, silver-blue rim
            return rig([0.96, 2.24, 1.95], [1.37, 2.02, -1.54], [-1.22, 1.42, 1.04],
                       day: ([2.84, 2.90, 3.02], [2.20, 2.56, 3.10], [0.214, 0.226, 0.250]),
                       dark: ([2.60, 2.70, 2.92], [1.90, 2.34, 3.04], [0.172, 0.186, 0.220]))
        case 2: // Candlelight: a shuttered afternoon, then three flames on the other side
            return rig([1.26 - 2.34 * night, 1.95 - 0.05 * night, 1.82 + 0.08 * night],
                       [1.24 - 2.60 * night, 1.75 - 0.15 * night, -1.72 + 0.12 * night], [-1.18 + 2.36 * night, 1.46, 0.83],
                       day: ([2.98, 2.28, 1.74], [3.12, 1.82, 0.88], [0.236, 0.166, 0.150]),
                       dark: ([2.88, 2.36, 1.78], [3.00, 1.86, 0.84], [0.172, 0.160, 0.160]))
        case 3: // Halloween: a hazy harvest sun, then the moon above the key shoulder
            let moon = profiles[3].night
            func rgb(_ v: SIMD4<Float>) -> Vector { [v.x, v.y, v.z] }
            return rig([1.14, 2.51, 1.92], [1.42, 2.48, -1.56], [-1.32, 1.03, 0.90],
                       day: ([2.86, 2.40, 2.10], [2.92, 1.94, 1.18], [0.220, 0.166, 0.178]),
                       dark: (rgb(moon.key) * 2.80, rgb(moon.rim) * 2.86, rgb(moon.bounce) * 0.25))
        case 4: // Mountain mist: morning through the pass, then moonlight on the lake
            return rig([1.18, 2.28, 1.92], [1.48, 2.3, -1.67], [-1.15, 1.42, 1.04],
                       day: ([2.78, 2.72, 2.53], [1.47, 2.32, 2.18], [0.163, 0.227, 0.218]),
                       dark: ([2.42, 2.60, 2.82], [0.74, 2.02, 2.70], [0.110, 0.164, 0.236]))
        case 5: // Afterglow: the sun on the water, then its last ember
            return rig([1.3, 1.96, 1.87], [1.42, 1.85, -1.6], [-1.15, 1.34, 1.02],
                       day: ([2.96, 2.37, 2.26], [3.05, 1.46, 1.07], [0.239, 0.161, 0.205]),
                       dark: ([2.52, 2.18, 2.70], [2.54, 1.02, 1.22], [0.176, 0.124, 0.232]))
        case 6: // Aurora: low polar sun on pearl cloud, then the northern sky
            return rig([1.04, 2.52, 1.85], [1.23, 2.76, -1.7], [-1.32, 1.53, 1.12],
                       day: ([2.86, 2.66, 2.62], [1.72, 2.46, 2.52], [0.212, 0.214, 0.272]),
                       dark: ([2.52, 2.51, 2.71], [0.71, 2.23, 2.56], [0.144, 0.145, 0.258]))
        case 7: // Soft rain: silver light from a wet window
            return rig([0.74, 2.44, 2.04], [1.56, 2.41, -1.7], [-1.18, 1.36, 1.05],
                       day: ([2.74, 2.78, 2.82], [2.10, 2.26, 2.42], [0.212, 0.220, 0.230]),
                       dark: ([2.46, 2.58, 2.78], [1.90, 2.22, 2.74], [0.162, 0.178, 0.206]))
        default: // Golden hour: a gentle warm key and rim, neutral fill
            return rig([1.30, 2.08, 1.88], [1.53, 2.32, -1.84], [-1.21, 1.52, 1.05],
                       day: ([3.02, 2.76, 2.42], [2.92, 2.38, 1.62], [0.228, 0.220, 0.214]),
                       dark: ([2.84, 2.50, 2.10], [2.80, 2.14, 1.34], [0.192, 0.184, 0.182]))
        }
    }

    static func blendedLights(_ weights: SIMD8<Float>, night: Float) -> Rig {
        var result: Rig = (.zero, .zero, .zero, .zero, .zero, .zero)
        for i in backgrounds.indices where weights[i] > 0 {
            let rig = lights(i, night: night), w = weights[i]
            if w == 1 { return rig }
            result.key += rig.key * w
            result.window += rig.window * w
            result.fill += rig.fill * w
            result.keyColor += rig.keyColor * w
            result.windowColor += rig.windowColor * w
            result.bounce += rig.bounce * w
        }
        return result
    }

    /// How thick the air is, how fast it thins with height, how strongly light
    /// scatters toward the camera, and how broken the shafts are. The quiet
    /// presets have no air at all: nothing may veil her.
    static func air(_ weights: SIMD8<Float>, night: Float) -> SIMD4<Float> {
        let day: [SIMD4<Float>] = [.zero, .zero, [0.095, 0.45, 1.25, 1.00], [0.120, 0.70, 0.95, 0.75],
                                   [0.130, 0.95, 0.70, 0.35], [0.060, 0.80, 0.95, 0.25], [0.060, 0.70, 0.62, 0.20], .zero]
        let dark: [SIMD4<Float>] = [.zero, .zero, .zero, [0.125, 0.80, 0.80, 0.80],
                                    [0.125, 1.05, 0.66, 0.35], [0.075, 0.90, 0.62, 0.25], [0.065, 0.75, 0.62, 0.25], .zero]
        var result = SIMD4<Float>.zero
        for i in backgrounds.indices where weights[i] > 0 {
            result += (day[i] * (1 - night) + dark[i] * night) * weights[i]
        }
        return result
    }
}
