import Foundation
import simd

/// EMAGE supplies SMPL-X local rotations. Preserve the authored PMX posture,
/// joint pivots, lip sync and contacts by applying only speech-relative motion.
struct EMAGEPose: Sendable {
    private static let names: [String] = {
        var result = ["Waist", "Spine01", "Spine02", "NeckTwist01", "L_Clavicle", "R_Clavicle", "Head",
                      "L_Upperarm", "R_Upperarm", "L_Forearm", "R_Forearm", "L_Hand", "R_Hand"]
        // SMPL-X hand blocks start at 25 and 40. Little finger precedes ring.
        for side in ["L_", "R_"] {
            for finger in ["Index", "Mid", "Pinky", "Ring", "Thumb"] {
                for i in 1...3 { result.append(side + finger + String(i)) }
            }
        }
        return result
    }()
    fileprivate let radians: [SIMD3<Float>]

    fileprivate func blend(_ other: Self, amount: Float, scale: Float = 1) -> Self {
        Self(radians: zip(radians, other.radians).map { ($0 + ($1 - $0) * amount) * scale })
    }

    func apply(index: [String: Int], rest: [SIMD3<Float>], weight: Float, locals: inout [simd_float4x4]) {
        guard weight.isFinite, weight > 0, radians.count == Self.names.count else { return }
        // SMPL-X and the PMX exporter both use +X for anatomical left. Carry
        // axes from the horizontal T-pose into each arm's actual bind plane.
        func basis(_ side: String, _ sign: Float) -> simd_quatf {
            let unit = SIMD3<Float>(sign, 0, 0)
            guard let arm = index[side + "Upperarm"], let wrist = index[side + "Hand"],
                  rest.indices.contains(arm), rest.indices.contains(wrist) else { return simd_quatf() }
            let direction = rest[wrist] - rest[arm]
            guard length_squared(direction) > 1e-5 else { return simd_quatf() }
            return simd_quatf(from: unit, to: normalize(direction))
        }
        let left = basis("L_", 1), right = basis("R_", -1)
        for (slot, name) in Self.names.enumerated() {
            guard let i = index[name], locals.indices.contains(i), rest.indices.contains(i) else { continue }
            var vector = radians[slot] * min(1, weight)
            if slot >= 7 { vector = (name.hasPrefix("L_") ? left : right).act(vector) }
            let angle = length(vector)
            guard angle.isFinite, angle > 0.00001 else { continue }
            let rotation = simd_quatf(angle: angle, axis: vector / angle)
            var matrix = simd_float4x4(rotation)
            matrix.columns.3 = SIMD4(rest[i] - rotation.act(rest[i]), 1)
            locals[i] *= matrix
        }
    }
}

/// Accumulate TTS chunks on one playback clock. The main actor reads a small
/// prefix of solved windows as they arrive. A cancelled take cannot publish.
@MainActor final class CompanionEMAGE {
    private let worker = Network()
    private var task: Task<Void, Never>?
    private var frames = [EMAGEPose]()
    private var duration: Double = 0
    private var attack: Double?
    private(set) var predictions = 0

    deinit { task?.cancel() }

    func cancel() {
        task?.cancel()
        task = nil
        pending.removeAll()
        firstFrame = 0
        terminal = true
        tail.removeAll()
        tailEnd = 0
        frames.removeAll(keepingCapacity: false)
        attack = nil
        duration = 0
    }

    func prepare(samples: [Float], sampleRate: Int = 24000) {
        cancel()
        append(samples: samples, sampleRate: sampleRate, start: 0)
    }

    private struct Window {
        let start: Double
        let rate: Int
        var samples: [Float]
        var end: Double { start + Double(samples.count) / Double(rate) }
    }
    private var pending: [Window] = []
    private var terminal = true
    private var firstFrame = 0

    /// Keep the previous acoustic context and a single network call in flight
    /// across streamed packets. The 30 Hz frame grid belongs to the utterance.
    func append(samples: [Float], sampleRate: Int, start: Double, endsPhrase: Bool = true) {
        guard (8000...96000).contains(sampleRate), !samples.isEmpty, (0...86400).contains(start) else { return }
        duration = start + Double(samples.count) / Double(sampleRate)
        terminal = endsPhrase
        if let last = pending.indices.last, pending[last].rate == sampleRate,
           abs(pending[last].end - start) < 1 / Double(sampleRate), duration - pending[last].start < 2.2 {
            pending[last].samples.append(contentsOf: samples)
        } else {
            // The player schedules at most three buffers. Older unprocessed
            // windows cannot be heard again and must not delay live inference.
            if pending.count == 3 { pending.removeFirst() }
            pending.append(Window(start: start, rate: sampleRate, samples: samples))
        }
        guard task == nil else { return }
        task = Task { [weak self, worker] in
            defer { if !Task.isCancelled { self?.task = nil } }
            do {
                while let packet = self?.pending.first {
                    self?.pending.removeFirst()
                    let pcm = try await worker.resample(packet.samples, rate: packet.rate)
                    try Task.checkCancellation()
                    guard let self else { return }
                    // Four frames overlap the previous output, four more give
                    // the decoder context. Align odd-sized PCM packets in the
                    // 16 kHz domain before splitting them into network windows.
                    let base = Int(packet.start * 30) - 8
                    let start = Int((packet.start * 16_000).rounded())
                    let prefix = start - base * 16_000 / 30
                    let contiguous = abs(self.tailEnd - start) <= 1
                    let prior = contiguous ? min(self.tail.count, prefix) : 0
                    var signal = [Float](repeating: 0, count: prefix - prior)
                    signal.append(contentsOf: self.tail.suffix(prior))
                    signal.append(contentsOf: pcm)
                    self.tail = Array(signal.suffix(5_000))
                    self.tailEnd = start + pcm.count
                    let count = Int(ceil(packet.end * 30))
                    for origin in stride(from: base, to: count - 4, by: 48) {
                        try Task.checkCancellation()
                        let window = try await worker.solve(signal, origin: origin - base)
                        try Task.checkCancellation()
                        for local in 4..<60 {
                            let t = origin + local
                            guard t >= self.firstFrame, t < count else { continue }
                            let i = t - self.firstFrame
                            if i < self.frames.count {
                                let u = min(1, Float(local - 3) / 5)
                                self.frames[i] = self.frames[i].blend(window[local], amount: u*u*(3-2*u))
                            } else {
                                if i > self.frames.count {
                                    // Fell behind, or motion was reduced. Never
                                    // shift a new pose onto an older time stamp.
                                    self.frames.removeAll(keepingCapacity: true)
                                    self.firstFrame = t
                                    self.attack = Double(t) / 30
                                }
                                self.frames.append(window[local])
                            }
                        }
                        self.predictions &+= 1
                        if self.firstFrame + self.frames.count == count { break }
                    }
                }
            } catch {
                #if DEBUG
                if !Task.isCancelled { print("EMAGE motion unavailable", error) }
                #endif
            }
        }
    }
    private var tail: [Float] = []
    private var tailEnd = 0

    func pose(at seconds: Double) -> EMAGEPose? {
        guard seconds.isFinite, seconds >= 0, seconds < duration else { return nil }
        let p = seconds * 30
        if Int(p) - firstFrame > 60 {
            let drop = min(frames.count, Int(p) - firstFrame - 12)
            frames.removeFirst(drop)
            firstFrame += drop
        }
        let i = Int(p) - firstFrame
        guard frames.indices.contains(i) else { attack = seconds; return nil }
        if let start = attack, seconds < start { attack = nil }
        let end = min(duration, Double(firstFrame + frames.count) / 30)
        // A network packet is not a phrase ending. Fading the final 160 ms
        // of every packet would pump hand movement at the codec cadence.
        let release = terminal && end == duration ? (end - seconds) / 0.16 : 1
        let envelope = Float(min(1, (seconds - (attack ?? 0)) / 0.14, release))
        return frames[i].blend(frames[min(i + 1, frames.count - 1)], amount: Float(p - floor(p)),
                               scale: envelope * envelope * (3 - 2 * envelope))
    }

    private actor Network {
        private var session: CompanionONNX?
        private var neutral: [simd_quatf] = []

        /// Band-limit before decimating synthesized PCM. Cache the polyphase
        /// kernels for this chunk so 24 kHz needs only two sets of taps.
        func resample(_ samples: [Float], rate: Int) throws -> [Float] {
            let scale = Float(min(1, 16000.0 / Double(rate))) * 0.95
            var filters = [Int: [Float]]()
            var pcm = [Float](repeating: 0, count: (samples.count * 16000 + rate - 1) / rate)
            for i in pcm.indices {
                if i & 4095 == 0 { try Task.checkCancellation() }
                let (base, phase) = (i * rate).quotientAndRemainder(dividingBy: 16000)
                if filters[phase] == nil {
                    let taps = (-11...12).map { k -> Float in
                        let x = Float.pi * (Float(k) - Float(phase) / 16000)
                        let lowpass = x == 0 ? scale : sin(x * scale) / x
                        return lowpass * (0.5 + 0.5 * cos(x / 12))
                    }
                    let sum = taps.reduce(0, +)
                    filters[phase] = taps.map { $0 / sum }
                }
                guard let taps = filters[phase] else { continue }
                var total: Float = 0
                for j in taps.indices {
                    let k = base - 11 + j
                    if samples.indices.contains(k) { total += samples[k] * taps[j] }
                }
                pcm[i] = total.isFinite ? min(1, max(-1, total)) : 0
            }
            return pcm
        }

        /// 6D outputs are unnormalized rotation rows, not Euler angles.
        private func decode(_ pcm: [Float]) async throws -> [[simd_quatf]] {
            let workload = ComputeResourceCoordinator.shared.begin(.motion)
            defer { withExtendedLifetime(workload) {} }
            try Task.checkCancellation()
            if session == nil {
                guard let url = ModelFiles.shared.url("CompanionAssets/EMAGE/emage.onnx") else {
                    throw CompanionONNX.Failure.unavailable
                }
                session = try CompanionONNX(url: url)
            }
            guard let session else { throw CompanionONNX.Failure.unavailable }
            let result = try await withTaskCancellationHandler {
                try session.run(["audio": .init(pcm, shape: [1, 34133])])
            } onCancel: {
                session.cancel()
            }
            var poses = Array(repeating: [simd_quatf](), count: 64)
            for (key, width) in [("upper", 78), ("hands", 180)] {
                guard let output = result[key], output.shape == [1, 64, width],
                      output.values.count == 64 * width else { throw CompanionONNX.Failure.invalidPort }
                let v = output.values
                for t in 0..<64 {
                    for i in stride(from: t*width, to: (t+1)*width, by: 6) {
                        let a = SIMD3(v[i], v[i+1], v[i+2])
                        let b = SIMD3(v[i+3], v[i+4], v[i+5])
                        let n = cross(a, b)
                        guard length_squared(a) > 1e-9, length_squared(n) > 1e-9 else {
                            throw CompanionONNX.Failure.invalidPort
                        }
                        let x = normalize(a), z = normalize(n)
                        let m = simd_float3x3(rows: [x, cross(z,x), z])
                        poses[t].append(simd_normalize(simd_quatf(m)))
                    }
                }
            }
            return poses
        }

        func solve(_ signal: [Float], origin: Int) async throws -> [EMAGEPose] {
            let start = origin * 16000 / 30
            var pcm = [Float](repeating: 0, count: 34133)
            for i in pcm.indices where signal.indices.contains(start + i) { pcm[i] = signal[start + i] }
            // Calibrate against this exact quantized decoder, once per session.
            if neutral.isEmpty {
                let reference = try await decode(Array(repeating: 0, count: 34133))
                neutral = reference[8]
                for i in 9..<56 {
                    for j in neutral.indices {
                        neutral[j] = simd_slerp(neutral[j], reference[i][j], 1 / Float(i - 7))
                    }
                }
            }
            let decoded = try await decode(pcm)
            var track = [EMAGEPose]()
            for t in decoded.indices {
                let center = t * 16000 / 30
                let samples = pcm[max(0,center-1500)..<min(pcm.count,center+1500)]
                let rms = sqrt(samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(samples.count))
                let activity = min(1, max(0, (rms - 0.001) / 0.022))
                var angles = [SIMD3<Float>]()
                for j in neutral.indices {
                    let q = neutral[j].inverse * decoded[t][j]
                    let axis = q.real < 0 ? -q.imag : q.imag
                    let magnitude = length(axis)
                    let limit: Float, gain: Float
                    switch j {
                    case 0...2: (limit, gain) = (3.5, 0.34)
                    case 3...6: (limit, gain) = (5, 0.31)
                    case 7...8: (limit, gain) = (13, 0.46)
                    case 9...10: (limit, gain) = (21, 0.53)
                    case 11...12: (limit, gain) = (13, 0.48)
                    default: (limit, gain) = (18, 0.61)
                    }
                    let angle = min(limit * .pi / 180, 2 * atan2(magnitude, abs(q.real)) * gain)
                    angles.append(axis * (angle * activity / max(1e-7, magnitude)))
                }
                track.append(.init(radians: angles))
            }
            return track.indices.map { i in
                let adjacent = track[max(i-1,0)].blend(track[min(i+1,63)], amount: 0.5)
                return track[i].blend(adjacent, amount: 0.5)
            }
        }
    }
}
