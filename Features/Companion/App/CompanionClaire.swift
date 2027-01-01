#if !COMPANION_STANDALONE || COMPANION_ONNX
import Accelerate
import Foundation

/// NVIDIA Audio2Face-3D Claire. Only synthesized output enters this path.
/// The utterance clock, not the display or microphone clock, selects audio.
/// Face articulation remains available immediately if the model is late.
@MainActor final class CompanionClaire {
    private struct Clip: Sendable {
        let start: Int
        let pcm: [Float]
        let emotion: [Float]
        var end: Int { start + pcm.count }
    }

    private struct Sample: Sendable {
        let time: Double
        let pose: [Float]
        let activity: Float
    }

    private let decoder: Decoder
    private var clips: [Clip] = []
    private var generation = 0
    private var request: Task<Void, Never>?
    private var eviction: Task<Void, Never>?
    private var last: Double = -.infinity
    private var samples: [Sample] = []
    private var affect: Float = 0
    private var filtered = [Float](repeating: 0, count: 24)
    private var mix: Float = 0
    private var failed = false
    private(set) var predictions = 0

    init(model: URL? = ModelFiles.shared.url("CompanionAssets/Claire/Claire.onnx")) {
        decoder = Decoder(model)
        failed = model == nil
    }

    func reset() {
        generation &+= 1
        request?.cancel()
        request = nil
        clips.removeAll()
        samples.removeAll(keepingCapacity: true)
        affect = 0
        last = -.infinity
        mix = 0
        filtered = .init(repeating: 0, count: 24)
        // Keep warm across short pauses and release native weights after
        // a sustained silence, including a minimized conversation.
        eviction?.cancel()
        eviction = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(24)) }
            catch { return }
            await self?.decoder.release()
        }
    }

    /// Input is normalized mono float PCM. Timestamps are absolute seconds
    /// within this reply, across all TTS language and sentence boundaries.
    func append(_ pcm: [Float], sampleRate: Double, start: Double, emotion: String, intensity: Float) {
        guard !failed, !pcm.isEmpty, [16_000.0,24_000,48_000].contains(sampleRate),
              pcm.count <= Int(sampleRate) * 90, (0...86_400).contains(start) else { return }
        eviction?.cancel()
        eviction = nil
        let offset = Int((start * 16_000).rounded())
        let conditioning = Self.condition(emotion, intensity)
        Task { [weak self, decoder, generation] in
            guard let audio = await decoder.convert(pcm, sampleRate),
                  let self, self.generation == generation else { return }
            self.clips.append(Clip(start: offset, pcm: audio, emotion: conditioning))
            self.clips.sort { $0.start < $1.start }
            if self.clips.count > 16 { self.clips.removeFirst(self.clips.count - 16) }
            if self.last == -.infinity { self.schedule(at: start) }
        }
    }

    private static func condition(_ expression: String, _ gain: Float) -> [Float] {
        // Explicit slots in Claire network_info.json. The baked graph also
        // contains its 16 implicit controls from cp1_neutral, frame 212.
        var values = [Float](repeating: 0, count: 10)
        let a: Float = gain.isFinite ? max(0, min(1, gain)) : 0
        switch expression {
        case "amused": values[2] = a * 0.26; values[6] = a * 0.43
        case "warm": values[6] = a * 0.31
        case "excited": values[0] = a * 0.14; values[6] = a * 0.65
        case "curious": values[0] = a * 0.23; values[2] = a * 0.10
        case "concerned": values[4] = a * 0.09; values[9] = a * 0.18
        case "surprised": values[0] = a * 0.65
        case "sad": values[9] = a * 0.54
        default: break
        }
        return values
    }

    private func schedule(at time: Double) {
        guard request == nil, !failed, time - last >= 0.049 else { return }
        let device = ProcessInfo.processInfo
        let thermal = device.thermalState
        guard thermal != .critical else { return }
        #if COMPANION_STANDALONE
        let limited = thermal == .serious
        #else
        let limited = WorkloadHeat.limits(thermal)
        #endif
        let interval = limited ? 0.11 : device.isLowPowerModeEnabled ? 0.082 : 0.049
        let tick = Int((time * 16_000).rounded())
        guard time - last >= interval,
              let index = clips.lastIndex(where: { $0.start <= tick && $0.end > tick }) else { return }
        let clip = clips[index]
        // Aim one inference plus one sampling interval ahead. Cap the target
        // at this clip's last real sample, since the next TTS chunk might
        // not have arrived yet. Never interpolate a zero-padded future pose.
        let horizon = samples.isEmpty ? 0.033 : interval + 0.033
        let stamp = min(time + horizon, Double(clip.end - 1) / 16_000)
        if let previous = samples.last, stamp <= previous.time { return }
        last = time
        var conditioning = clip.emotion
        if index > 0, abs(clips[index-1].end - clip.start) <= 1 {
            let before = clips[index-1].emotion
            let t = Float(min(1, max(0, (stamp - Double(clip.start) / 16_000) / 0.18)))
            let amount = t * t * (3 - 2 * t)
            for i in conditioning.indices { conditioning[i] = before[i] + (conditioning[i] - before[i]) * amount }
        }
        request = Task { [weak self, decoder, clips, generation, conditioning] in
            let result = await decoder.predict(clips, at: stamp, emotion: conditioning)
            guard let self, generation == self.generation, !Task.isCancelled else { return }
            self.request = nil
            guard let result else { self.failed = true; return }
            self.samples.append(result)
            if self.samples.count > 5 { self.samples.removeFirst() }
            self.predictions &+= 1
        }
    }

    func apply(at playback: Double, dt: Float, morphs: inout [String: Float]) {
        guard !failed, (0...86_400).contains(playback) else { return }
        clips.removeAll { $0.end < Int(playback * 16_000) - 4160 }
        if !clips.isEmpty { schedule(at: playback) }
        // Drive interpolation by the audible sample clock. Decoder completion
        // time can vary significantly with thermal load and GPU scheduling.
        let clock = playback + 0.024
        while samples.count > 1, samples[1].time <= clock { samples.removeFirst() }
        guard let a = samples.first else { return }
        let b = samples.count > 1 ? samples[1] : a
        let t = Float(max(0, min(1, (clock - a.time) / max(1e-5, b.time - a.time))))
        let alive = (-0.135...0.16).contains(clock - a.time)
        let activity = alive ? a.activity + (b.activity - a.activity) * t : 0
        let step: Float = dt.isFinite ? max(0, min(dt, 0.1)) : 0
        // Speech muscles can release quickly. Do not pump the eyebrows,
        // cheeks or smile to zero at each voiceless consonant or breath.
        let mouthRate: Float = activity > mix ? 38 : 24
        let expressionRate: Float = activity > affect ? 13 : 4.2
        mix += (activity - mix) * (1 - exp(-mouthRate * step))
        affect += (activity - affect) * (1 - exp(-expressionRate * step))
        if alive {
            let lip: Float = 1 - exp(-43 * step)
            let face: Float = 1 - exp(-13 * step)
            for i in filtered.indices {
                let target = a.pose[i] + (b.pose[i] - a.pose[i]) * t
                let fast = i < 4 || (8...11).contains(i)
                filtered[i] += (target - filtered[i]) * (fast ? lip : face)
            }
        }
        guard max(mix, affect) > 0.001 else { return }
        // Projected controls are signed and correlated. Opposing lip poses
        // must cancel before clipping. Preserve explicit phoneme closures.
        let f = filtered
        func unit(_ x: Float) -> Float { min(1, max(0, x)) }
        func add(_ name: String, _ amount: Float, mouth: Bool = false) {
            let base = unit(morphs[name] ?? 0)
            let v = unit(amount) * (mouth ? mix : affect)
            if v > 0.0001 { morphs[name] = base + (1 - base) * v }
        }
        let free = 1 - unit(morphs["V_Explosive"] ?? 0)
        let pressure = max(0, f[10] - 0.16)
        let gape = unit(1.7 * f[0] + 0.78 * f[9] + 0.45 * f[11] - 0.93 * f[1] - pressure)
        let speech = unit(morphs["V_Open"] ?? 0)
        // A vowel crossing zero must not double the neural contribution.
        let voiced = unit(speech / 0.22)
        let influence = mix * (0.67 - 0.34 * voiced * voiced * (3 - 2 * voiced))
        morphs["V_Open"] = (speech + (gape - speech) * influence) * free
        add("Mouth_Pucker", (0.71 * f[3] + 0.40 * f[2]) * free, mouth: true)
        add("V_Tight_O", 0.55 * f[2] * free, mouth: true)
        add("V_Wide", 0.49 * f[8] * free, mouth: true)
        add("Cheek_Puff", 0.46 * f[23] * free, mouth: true)
        for (i, side) in ["L", "R"].enumerated() {
            let aperture = 1 - unit(morphs["Eye_Blink_" + side] ?? 0)
            let smile = f[4+i] - f[6+i]
            // A bilabial closure seals the central aperture. The cheeks
            // and lateral corners can hold a smile across /p/, /b/ and /m/.
            add("Mouth_Corner_Pull_" + side, smile * 0.64)
            add("Mouth_Corner_Depress_" + side, -smile * 0.39)
            add("Eye_Cheek_Raise_" + side, f[21+i] * 0.73 * aperture)
            let wide = f[14+i] - f[12+i]
            add("Eye_Widen_" + side, wide * 0.53 * aperture)
            add("Eye_Squint_Inner_" + side, -wide * 0.57 * aperture)
            add("Brow_Raise_In_" + side, f[18] * 0.61)
            add("Brow_Raise_Outer_" + side, f[19+i] * 0.63)
            add("Brow_Down_" + side, f[16+i] * 0.68)
        }
    }

    private actor Decoder {
        let url: URL?
        var model: CompanionONNX?

        init(_ url: URL?) { self.url = url }
        func release() { model = nil }

        /// Zero-phase windowed sinc decimation. The odd phase of 24→16 kHz
        /// is sampled at 1.5, 4.5, 7.5… input frames. Preserve chunk length
        /// without accumulating a filter delay at every language change.
        func convert(_ pcm: [Float], _ rate: Double) -> [Float]? {
            guard pcm.allSatisfy(\.isFinite) else { return nil }
            if rate == 16_000 { return pcm }
            let size = Int((Double(pcm.count) * 16_000 / rate).rounded())
            guard size > 0 else { return nil }
            let radius = 20
            let input = [Float](repeating: 0, count: radius) + pcm + [Float](repeating: 0, count: radius + 3)
            func filtered(_ offset: Int, _ phase: Double, _ count: Int) -> [Float] {
                guard count > 0 else { return [] }
                let cut = 0.91 * 16_000 / rate
                var kernel = (-radius...radius).map { i -> Float in
                    let x = Double(i) - phase
                    let a = Double.pi * x / Double(radius + 1)
                    let sinc = x == 0 ? cut : sin(Double.pi * x * cut) / (Double.pi * x)
                    return Float(sinc * (0.42 + 0.5 * cos(a) + 0.08 * cos(2 * a)))
                }
                let mass = kernel.reduce(0, +)
                for i in kernel.indices { kernel[i] /= mass }
                var result = [Float](repeating: 0, count: count)
                input.withUnsafeBufferPointer { samples in
                    vDSP_desamp(samples.baseAddress! + offset, 3, kernel, &result,
                                vDSP_Length(count), vDSP_Length(kernel.count))
                }
                return result
            }
            if rate == 48_000 { return filtered(0, 0, size) }
            let even = filtered(0, 0, (size+1)/2), odd = filtered(1, 0.5, size/2)
            var result = [Float](repeating: 0, count: size)
            for i in even.indices { result[i*2] = even[i] }
            for i in odd.indices { result[i*2+1] = odd[i] }
            return result
        }

        func predict(_ clips: [Clip], at time: Double, emotion: [Float]) -> Sample? {
            guard let url, !Task.isCancelled else { return nil }
            do {
                if model == nil { model = try CompanionONNX(url: url) }
                guard let model, !Task.isCancelled else { return nil }
                let offset = Int((time * 16_000).rounded()) - 4160
                var pcm = [Float](repeating: 0, count: 8320)
                for clip in clips {
                    let start = max(offset, clip.start), end = min(offset+8320, clip.end)
                    guard start < end else { continue }
                    pcm.replaceSubrange((start-offset)..<(end-offset), with: clip.pcm[(start-clip.start)..<(end-clip.start)])
                }
                var rms: Float = 0
                pcm.withUnsafeBufferPointer { p in
                    vDSP_rmsqv(p.baseAddress! + 3360, 1, &rms, 1600)
                }
                let values = try model.run([
                    "input": .init(pcm, shape: [1,1,8320]), "emotion": .init(emotion, shape: [1,1,10])
                ])
                guard let pose = values["pose"], pose.shape == [1,1,24], pose.values.count == 24,
                      pose.values.allSatisfy(\.isFinite) else { return nil }
                return Sample(time: time, pose: pose.values, activity: min(1, max(0, (rms - 0.0012) * 60)))
            } catch {
                #if DEBUG
                if !Task.isCancelled { print("Companion Claire unavailable", error) }
                #endif
                return nil
            }
        }
    }
}
#endif
