import CoreML
import simd

/// Local residual rotations in the parent joint's frame. The network has
/// no access to skin, IK effectors, guide offsets or secondary velocities.
struct CompanionPoseSample: Sendable {
    static let joints = ["Spine01", "Spine02", "NeckTwist01", "NeckTwist02", "Head",
                         "L_Clavicle", "R_Clavicle", "L_Upperarm", "R_Upperarm"]
    private static let limits: [Float] = [9, 10, 10, 12, 32, 9, 9, 22, 22]
    let rotations: [simd_quatf]

    init?(_ xyzw: [SIMD4<Float>]) {
        guard xyzw.count == Self.joints.count else { return nil }
        var result = [simd_quatf]()
        for (i, value) in xyzw.enumerated() {
            guard (0.01...4.0).contains(simd_length_squared(value)) else { return nil }
            let q = simd_quatf(vector: simd_normalize(value.w < 0 ? -value : value))
            let limit = Self.limits[i] * .pi / 180
            result.append(q.angle > limit ? simd_quatf(angle: limit, axis: q.axis) : q)
        }
        rotations = result
    }
}

/// One inference in flight, with a half second of audio/intent features.
/// If the local pack is absent, YunaMotion uses analytic gestures and IK.
@MainActor final class CompanionMotion {
    private let runtime: Runtime
    private var pending = false
    private var sequence = 0
    private var last: Double = -.infinity
    private var accepted: Double = -.infinity
    private var history = [Float](repeating: 0, count: 16 * 16)
    private var target: CompanionPoseSample?
    private var current = [simd_quatf](repeating: simd_quatf(real: 1, imag: .zero),
                                      count: CompanionPoseSample.joints.count)

    init?(root: URL, folder: URL) {
        guard let location = [folder, root].map({ $0.appendingPathComponent("CompanionMotion.mlmodelc") })
            .first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return nil }
        runtime = Runtime(location)
    }

    func advance(now: Double, delta: Float, phase: String, emotion: String, gain: Float,
                 level: Float, visemes: [String: Float], quality: Int, reset: Bool) -> CompanionPoseSample? {
        if reset {
            sequence &+= 1
            last = -.infinity
            target = nil
            current = current.map { _ in simd_quatf(real: 1, imag: .zero) }
            history = .init(repeating: 0, count: 256)
        }
        let interval = 1.0 / Double(quality > 1 ? 30 : 15)
        if now - last >= interval - 0.001 {
            last = now
            var input = [level, gain, visemes["V_Open"] ?? 0, visemes["V_Explosive"] ?? 0]
            input += ["idle", "listening", "thinking", "speaking"].map { phase == $0 ? 1 : 0 }
            input += YunaDialogue.Expression.allCases.map { emotion == $0.rawValue ? 1 : 0 }
            guard input.count == 16 else { return nil }
            history.removeFirst(16)
            history.append(contentsOf: input.map { $0.isFinite ? min(1, max(0, $0)) : 0 })
            if !pending {
                pending = true
                Task { [weak self, runtime, history, sequence] in
                    let next = await runtime.infer(history)
                    guard let self else { return }
                    self.pending = false
                    if let next, self.sequence == sequence {
                        self.target = next
                        self.accepted = now
                    }
                }
            }
        }
        guard let target else { return nil }
        let fresh = now - accepted < 0.16
        let alpha = 1 - exp(-(fresh ? 23 : 12) * max(0, delta))
        for i in current.indices {
            let q = fresh ? target.rotations[i] : simd_quatf(real: 1, imag: .zero)
            current[i] = simd_slerp(current[i], q, alpha)
        }
        if now - accepted > 1 { self.target = nil }
        return CompanionPoseSample(current.map(\.vector))
    }

    private actor Runtime {
        let url: URL
        var model: MLModel?
        var unavailable = false
        init(_ url: URL) { self.url = url }

        func infer(_ window: [Float]) -> CompanionPoseSample? {
            guard !unavailable else { return nil }
            do {
                if model == nil {
                    let config = MLModelConfiguration()
                    config.computeUnits = .cpuAndNeuralEngine
                    model = try MLModel(contentsOf: url, configuration: config)
                }
                let x = try MLMultiArray(shape: [1, 16, 16], dataType: .float32)
                for i in window.indices { x[i] = NSNumber(value: window[i]) }
                let input = try MLDictionaryFeatureProvider(dictionary: ["motion": x])
                guard let output = try model?.prediction(from: input).featureValue(for: "xyzw")?.multiArrayValue,
                      output.shape.map(\.intValue) == [1, CompanionPoseSample.joints.count, 4],
                      output.dataType == .float32 else {
                    unavailable = true
                    return nil
                }
                return CompanionPoseSample(CompanionPoseSample.joints.indices.map { i in
                    func value(_ c: Int) -> Float {
                        output[[0, NSNumber(value: i), NSNumber(value: c)]].floatValue
                    }
                    return SIMD4(value(0), value(1), value(2), value(3))
                })
            } catch {
                unavailable = true
                return nil
            }
        }
    }
}
