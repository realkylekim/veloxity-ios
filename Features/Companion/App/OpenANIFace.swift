import simd
import Foundation
import CryptoKit

/// Sparse, per-rig ARKit → installed morph matrix. The original authored PMX
/// vowels are preserved. Additional controls are present only when the matching
/// per-mesh sparse target bank passed validation at asset load.
struct OpenANIFace {
    static let channels = [
        "eyeBlinkLeft","eyeLookDownLeft","eyeLookInLeft","eyeLookOutLeft","eyeLookUpLeft","eyeSquintLeft","eyeWideLeft",
        "eyeBlinkRight","eyeLookDownRight","eyeLookInRight","eyeLookOutRight","eyeLookUpRight","eyeSquintRight","eyeWideRight",
        "jawForward","jawLeft","jawRight","jawOpen","mouthClose","mouthFunnel","mouthPucker","mouthLeft","mouthRight",
        "mouthSmileLeft","mouthSmileRight","mouthFrownLeft","mouthFrownRight","mouthDimpleLeft","mouthDimpleRight",
        "mouthStretchLeft","mouthStretchRight","mouthRollLower","mouthRollUpper","mouthShrugLower","mouthShrugUpper",
        "mouthPressLeft","mouthPressRight","mouthLowerDownLeft","mouthLowerDownRight","mouthUpperUpLeft","mouthUpperUpRight",
        "browDownLeft","browDownRight","browInnerUp","browOuterUpLeft","browOuterUpRight",
        "cheekPuff","cheekSquintLeft","cheekSquintRight","noseSneerLeft","noseSneerRight","tongueOut"
    ]
    private struct Binding {
        let source: Int
        let target: String
        let gain: Float
        let articulation: Bool
    }
    private var rows: [Binding] = []
    private var coupledVowels: [String] = []
    private var smoothed = [Float](repeating: 0, count: 52)
    private let convergence: Float

    init(morphs: [String], eyeSpan: Float) {
        convergence = atan2(eyeSpan / 2, 1.45)
        let names = Set(morphs)
        func bind(_ channel: Int, _ alias: String, _ gain: Float = 1, expression: Bool = false) {
            let direct = Self.channels[channel]
            let target = names.contains(direct) ? direct : alias
            if names.contains(target) {
                rows.append(Binding(source: channel, target: target, gain: gain, articulation: !expression))
            }
        }
        bind(14,"Jaw_Forward")
        bind(15,"Jaw_L")
        bind(16,"Jaw_R")
        bind(17,"V_Open")
        bind(18,"V_Explosive")
        bind(19,"V_Tight_O")
        bind(20,"Mouth_Pucker")
        bind(21,"Mouth_L")
        bind(22,"Mouth_R")
        bind(31,"Mouth_Roll_In_Lower")
        bind(32,"Mouth_Roll_In_Upper")
        bind(33,"Mouth_Shrug_Lower")
        bind(34,"Mouth_Shrug_Upper")
        bind(46,"Cheek_Puff",expression: true)
        bind(51,"V_Tongue_Out")
        for (i, suffix) in ["_L", "_R"].enumerated() {
            bind(5 + i*7,"Eye_Squint_Inner"+suffix,expression: true)
            bind(6 + i*7,"Eye_Widen"+suffix,expression: true)
            bind(23+i,"Mouth_Corner_Pull"+suffix,expression: true)
            bind(25+i,"Mouth_Corner_Depress"+suffix,expression: true)
            bind(27+i,"Mouth_Dimple"+suffix)
            bind(29+i,"Mouth_Stretch"+suffix)
            bind(35+i,"Mouth_Press"+suffix)
            bind(37+i,"Mouth_Lower_Down"+suffix)
            bind(39+i,"Mouth_Upper_Up"+suffix)
            bind(41+i,"Brow_Down"+suffix,expression: true)
            if !names.contains("browInnerUp") || i == 0 { bind(43,"Brow_Raise_In"+suffix,expression: true) }
            bind(44+i,"Brow_Raise_Outer"+suffix,expression: true)
            bind(47+i,"Eye_Cheek_Raise"+suffix,expression: true)
            bind(49+i,"Nose_Sneer"+suffix,expression: true)
        }
        let bound = Set(rows.map(\.target))
        coupledVowels = morphs.filter { $0.hasPrefix("V_") && !bound.contains($0) }
    }

    mutating func reset() {
        smoothed.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
    }

    mutating func apply(_ rawValues: [Float], dt: Float, weight: Float, eyes: SIMD3<Float>, gazeLocked: Bool,
                        morphs: inout [String: Float], locals: inout [simd_float4x4],
                        index: [String: Int], rest: [SIMD3<Float>]) {
        guard rawValues.count == 52, weight > 0 else {
            reset()
            return
        }
        // Asymmetric coarticulation smoothing: fast attack for crisp consonants/vowels,
        // smoother release to prevent mechanical jaw/lip snapping at 30 Hz boundaries.
        let step = dt.isFinite && dt > 0 ? min(0.1, dt) : (1.0 / 60.0)
        let attack = 1 - exp(-48 * step)
        let release = 1 - exp(-22 * step)
        for i in 0..<52 {
            let target = rawValues[i].isFinite ? max(0, min(1, rawValues[i])) : 0
            let rate = target >= smoothed[i] ? attack : release
            smoothed[i] += (target - smoothed[i]) * rate
        }
        apply(smoothed, weight: weight, eyes: eyes, gazeLocked: gazeLocked,
              morphs: &morphs, locals: &locals, index: index, rest: rest)
    }

    func apply(_ values: [Float], weight: Float, eyes: SIMD3<Float>, gazeLocked: Bool,
               morphs: inout [String: Float], locals: inout [simd_float4x4],
               index: [String: Int], rest: [SIMD3<Float>]) {
        guard values.count == 52, weight > 0 else { return }
        let seal = values[18]
        let jaw = values[17]
        for name in coupledVowels { morphs[name,default: 0] *= 1 - weight }
        for row in rows {
            let previous = morphs[row.target,default: 0]
            var v = row.gain * values[row.source]
            switch row.source {
            case 17 where row.target == "V_Open":
                // These PMX vowels already include a jaw. Allocate one
                // aperture across both to avoid applying the mandible twice.
                v *= (1 - seal) * (1 - values[19])
            case 19 where row.target == "V_Tight_O": v *= (1 - seal)
            case 37...40: v *= 1 - seal
            case 51: v *= (1 - seal) * min(1, 3 * jaw)
            default: break
            }
            if row.articulation {
                morphs[row.target] = previous + (v - previous) * weight
            } else {
                morphs[row.target] = previous + (1 - previous) * v * weight
            }
        }
        if let slot = index["JawRoot"] {
            let q = simd_slerp(simd_quatf(locals[slot]),
                               simd_quatf(angle: jaw * 16 * .pi / 180, axis: [1,0,0]), weight)
            let lateral = SIMD3<Float>(values[15] - values[16], 0, values[14]) * (0.004 * weight)
            locals[slot] = simd_float4x4(q)
            locals[slot].columns.3 = SIMD4(rest[slot] - q.act(rest[slot]) + lateral,1)
        }
        for (i, side) in ["L","R"].enumerated() {
            let j = i * 7
            let blink = "Eye_Blink_" + side
            // Independent saccade/attention and blink tracks remain active.
            // A deliberate fixation takes priority over the audio suggestion.
            morphs[blink] = max(morphs[blink] ?? 0, values[j] * weight)
            guard !gazeLocked, let k = index[side+"_Eye"] else { continue }
            let sign: Float = i == 0 ? 1 : -1
            let pitch = max(-15, min(18, eyes.x + 16 * (values[j+1] - values[j+4])))
            let yaw = max(-21, min(21, eyes.y + 20 * sign * (values[j+3] - values[j+2])))
            let horizontal = simd_quatf(angle: yaw * .pi / 180 - sign * convergence, axis: [0,1,0])
            let vertical = simd_quatf(angle: pitch * .pi / 180, axis: [1,0,0])
            let q = simd_slerp(simd_quatf(locals[k]), horizontal * vertical, weight)
            locals[k] = simd_float4x4(q)
            locals[k].columns.3 = SIMD4(rest[k] - q.act(rest[k]),1)
        }
    }
}

/// A sidecar supplements, but never rewrites, the user's packed mesh. Its
/// sparse ranges are pre-merged offline. Validate them before changing any
/// vertex, so a stale bank leaves the original avatar usable.
struct OpenANIFacialBank {
    private struct Manifest: Decodable {
        let version, vertices: Int
        let base: [String]
        let checksum: String
        let targets: [String]
        let patches: [[Int]]
    }
    let names: [String]
    let deltas: Data
    private let patches: [[Int]]

    init?(folder: URL, names: [String], vertices: Int, base: Data) {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("FaceTargets.bin"), options: .mappedIfSafe),
              data.count >= 12, data.count < 4_000_000 else { return nil }
        let bytes = data.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self)) }
        guard bytes < data.count - 4,
              let info = try? JSONDecoder().decode(Manifest.self, from: data[4..<(4+bytes)]),
              info.version == 1, info.vertices == vertices, info.base == names,
              info.checksum == SHA256.hash(data: base).map({ String(format: "%02x",$0) }).joined() else { return nil }
        let all = names + info.targets
        guard all.count <= 1024, Set(all).count == all.count else { return nil }
        let packed = data.suffix(from: 4 + bytes)
        guard packed.count.isMultiple(of: 8) else { return nil }
        let valid = packed.withUnsafeBytes { p in
            for j in stride(from: 0, to: p.count, by: 8) {
                guard p.loadUnaligned(fromByteOffset: j+6, as: UInt16.self) < all.count else { return false }
                for axis in [0,2,4] {
                    let value = p.loadUnaligned(fromByteOffset: j+axis, as: Float16.self)
                    guard value.isFinite, abs(value) < 10 else { return false }
                }
            }
            return true
        }
        guard valid else { return nil }
        var count = 0
        var previous = -1
        for pair in info.patches {
            guard pair.count == 2, pair[0] > previous, pair[0] < vertices,
                  (1...all.count).contains(pair[1]) else { return nil }
            count += pair[1]
            previous = pair[0]
        }
        guard count == packed.count / 8 else { return nil }
        self.names = all
        self.deltas = base + packed
        self.patches = info.patches
    }

    func install(into storage: UnsafeMutableRawBufferPointer) {
        var end = deltas.count / 8
        for pair in patches.reversed() {
            end -= pair[1]
            let start = pair[0] * 84
            storage.storeBytes(of: UInt16(pair[1]), toByteOffset: start+38, as: UInt16.self)
            storage.storeBytes(of: UInt32(end), toByteOffset: start+52, as: UInt32.self)
            storage.storeBytes(of: UInt16(pair[1]), toByteOffset: start+82, as: UInt16.self)
        }
    }
}
