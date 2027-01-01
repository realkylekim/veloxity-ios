import Accelerate
import Foundation
import AVFAudio
import SoundAnalysis

/// One instance per voice turn. Call ingest from the ordered analysis worker,
/// never from an audio tap. Snapshots don't wait on FFT or Core ML prediction.
final class AudioIntelligence: @unchecked Sendable {
    private let worker = NSLock()
    private let publication = NSLock()
    private let extractor = SpeechSpectrum()
    private var stream = ProsodyStream()
    private let modelURL: URL?
    private var inference: AcousticInference?
    private let enableSoundEvents: Bool
    private var soundEvents: LocalSoundEvents?
    private var latest = AudioIntelligenceContext.unknown
    private var cached: (text: String, timing: SpeechTiming, context: AudioIntelligenceContext)?

    init(modelURL: URL? = SpeechEmotionModel.bundledURL,
         enableSoundEvents: Bool = true) {
        self.modelURL = modelURL
        inference = modelURL.map(AcousticInference.init)
        self.enableSoundEvents = enableSoundEvents
        soundEvents = LocalSoundEvents.make(enabled: enableSoundEvents)
    }

    /// Input is mono Float PCM at 16 kHz. Partial frames survive chunk boundaries.
    @discardableResult
    func ingest(_ samples: [Float]) -> AudioIntelligenceContext {
        worker.withLock {
            for value in samples {
                stream.pending.append(value.isFinite ? min(1, max(-1, value)) : 0)
                if stream.pending.count == 320 {
                    stream.consume(extractor, inference: inference)
                    soundEvents?.offer(stream.pending, speech: stream.context.speechDuration >= 0.1)
                    stream.pending.removeAll(keepingCapacity: true)
                }
            }
            var result = stream.context
            soundEvents?.reinforce(&result)
            // Decay the published snapshot once, independent of callback rate.
            if result.silence > 1.35 {
                result.confidence *= unit((3 - result.silence) / 1.65)
                if result.confidence < 0.18 { result.abstain() }
            }
            publication.withLock {
                latest = result
                cached = nil
            }
            return result
        }
    }

    func snapshot(transcript: String = "", timing: SpeechTiming = .init()) -> AudioIntelligenceContext {
        publication.withLock {
            if let cached, cached.text == transcript, cached.timing == timing { return cached.context }
            let result = latest.contextualized(with: transcript, timing: timing)
            cached = (transcript, timing, result)
            return result
        }
    }

    func reset() {
        worker.withLock {
            stream = ProsodyStream()
            inference = modelURL.map(AcousticInference.init)
            soundEvents = LocalSoundEvents.make(enabled: enableSoundEvents)
            publication.withLock {
                latest = .unknown
                cached = nil
            }
        }
    }
}

private func unit(_ x: Double) -> Double { max(0, min(1, x)) }
private func signed(_ x: Double) -> Double { max(-1, min(1, x)) }

private struct AcousticFrame {
    var db = -100.0
    var snr = 0.0
    var pitch = 0.0
    var periodicity = 0.0
    var centroid = 0.0
    var highRatio = 0.0
    var clipped = false
    var speech = false
    var breath = false
}

/// A 20 ms Hann-windowed power spectrum and a 40 ms normalized pitch
/// correlation. Prefer the earliest strong peak to avoid octave-down errors.
private final class SpeechSpectrum {
    private let setup = vDSP_create_fftsetup(9, FFTRadix(kFFTRadix2))
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: 320, isHalfWindow: false)
    private var real = [Float](repeating: 0, count: 256)
    private var imaginary = [Float](repeating: 0, count: 256)
    private var correlation = [Float](repeating: 0, count: 60)

    deinit { if let setup { vDSP_destroy_fftsetup(setup) } }

    func measure(_ samples: [Float], history: inout [Float]) -> AcousticFrame {
        var frame = AcousticFrame()
        let mean = vDSP.mean(samples)
        var centered = vDSP.add(-mean, samples)
        let rms = vDSP.rootMeanSquare(centered)
        frame.db = 20 * log10(max(0.00001, Double(rms)))
        frame.clipped = samples.contains { abs($0) >= 0.999 }
        // Low pass by averaging each group of four samples for the F0 search.
        history.removeFirst(80)
        for i in stride(from: 0, to: 320, by: 4) {
            let first = centered[i] + centered[i + 1]
            let second = centered[i + 2] + centered[i + 3]
            history.append((first + second) * 0.25)
        }
        guard frame.db > -72 else { return frame }
        (frame.pitch, frame.periodicity) = pitch(history)
        guard let setup else { return frame }
        vDSP.multiply(centered, window, result: &centered)
        for i in 0..<160 {
            real[i] = centered[2 * i]
            imaginary[i] = centered[2 * i + 1]
        }
        for i in 160..<256 {
            real[i] = 0
            imaginary[i] = 0
        }
        real.withUnsafeMutableBufferPointer { r in
            imaginary.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                vDSP_fft_zrip(setup, &split, 1, 9, FFTDirection(kFFTDirection_Forward))
            }
        }
        var energy = 0.0, high = 0.0, weighted = 0.0
        for bin in 2..<256 {
            let power = Double(real[bin] * real[bin] + imaginary[bin] * imaginary[bin])
            energy += power
            weighted += Double(bin) * power
            if bin >= 64 { high += power }
        }
        if energy > 0 {
            frame.centroid = weighted * 31.25 / energy
            frame.highRatio = high / energy
        }
        return frame
    }

    private func pitch(_ x: [Float]) -> (Double, Double) {
        x.withUnsafeBufferPointer { buffer in
            let p = buffer.baseAddress!
            for lag in 8...59 {
                var cross: Float = 0, left: Float = 0, right: Float = 0
                let n = vDSP_Length(buffer.count - lag)
                vDSP_dotpr(p, 1, p + lag, 1, &cross, n)
                vDSP_dotpr(p, 1, p, 1, &left, n)
                vDSP_dotpr(p + lag, 1, p + lag, 1, &right, n)
                correlation[lag] = 2 * cross / max(0.0000001, left + right)
            }
        }
        let best = correlation[9...58].max() ?? 0
        guard best > 0.55 else { return (0, Double(max(0, best))) }
        for lag in 9...58 {
            let a = correlation[lag - 1], b = correlation[lag], c = correlation[lag + 1]
            guard b >= best * 0.92, b > a, b >= c else { continue }
            let offset = 0.5 * (a - c) / (a - 2 * b + c)
            return (4_000 / (Double(lag) + Double(offset)), Double(b))
        }
        return (0, 0)
    }
}

/// Per-turn mailbox. A slow model can skip windows but cannot stall the
/// ordered microphone queue, accumulate PCM jobs or update a later turn.
private final class AcousticInference: @unchecked Sendable {
    struct Estimate {
        let weights: [SpeechEmotion: Double]
        let isEmoDB: Bool
        let calibration: SpeechConfidenceCalibration?
        let tick: Int
    }
    private static let queue = DispatchQueue(label: "si.veloxity.voice.ser", qos: .userInitiated)
    private let url: URL
    private let lock = NSLock()
    private var busy = false
    private var unavailable = false
    private var estimate: Estimate?

    init(_ url: URL) { self.url = url }

    func offer(_ pcm: [Float], tick: Int) {
        guard lock.withLock({
            guard !busy && !unavailable else { return false }
            busy = true
            return true
        }) else { return }
        Self.queue.async { [weak self] in
            guard let self else { return }
            defer { self.lock.withLock { self.busy = false } }
            let budget = MemoryGovernor.shared.snapshot()
            guard budget.tier < .warning, !budget.lowPowerMode,
                  !budget.heatLimited,
                  budget.availableHeadroomBytes == 0 || budget.availableHeadroomBytes >= 256 * 1_048_576 else { return }
            guard let model = SpeechEmotionModel.cached(at: self.url) else {
                self.lock.withLock { self.unavailable = true }
                return
            }
            let result = model.predict(pcm).map {
                Estimate(weights: $0, isEmoDB: model.isEmoDB, calibration: model.calibration, tick: tick)
            }
            self.lock.withLock { self.estimate = result }
        }
    }

    func recent(at tick: Int) -> Estimate? {
        lock.withLock {
            guard let estimate, (0...65).contains(tick - estimate.tick) else { return nil }
            return estimate
        }
    }
}

private struct ProsodyStream {
    var pending: [Float] = []
    var context = AudioIntelligenceContext.unknown
    private var history = [Float](repeating: 0, count: 160)
    private var frames: [AcousticFrame] = []
    private var waveform: [Float] = []
    private var floorDB = -58.0
    private var onset = 0, hangover = 0, ticks = 0
    private var lastVoice = 0
    private var lastInference = 0
    private var smoothed: [SpeechEmotion: Double] = [:]
    private var previousEnergy: Double?

    mutating func consume(_ spectrum: SpeechSpectrum, inference: AcousticInference?) {
        var frame = spectrum.measure(pending, history: &history)
        ticks += 1
        frame.snr = frame.db - floorDB
        let voiced = frame.pitch > 0 && frame.centroid > 68 && frame.centroid < 3_700
        let onsetThreshold = hangover > 0 ? 5.0 : 9.0
        if voiced && frame.snr >= onsetThreshold && frame.db > -58 {
            onset += 1
            if onset >= 3 || hangover > 0 { hangover = 6 }
        } else {
            onset = 0
            hangover = max(0, hangover - 1)
            if hangover == 0 {
                // Track ambient changes without learning from sustained voiced speech.
                let gain = frame.db < floorDB ? 0.10 : 0.025
                floorDB = max(-70, min(-24, floorDB + gain * (frame.db - floorDB)))
            }
        }
        frame.speech = hangover > 0 && frame.snr >= 4 && frame.db > -60
        frame.breath = frame.pitch == 0 && frame.snr >= 4 && frame.db > -55
            && frame.highRatio > 0.15 && frame.centroid > 1_200 && frame.centroid < 4_800
        frames.append(frame)
        if frames.count > 250 { frames.removeFirst() }
        if inference != nil {
            waveform.append(contentsOf: pending)
            if waveform.count > SpeechEmotionModel.sampleCount { waveform.removeFirst(320) }
        }
        context.isSpeech = frame.speech
        context.level = unit((frame.db + 58) / 52)
        context.pitchHz = voiced && frame.speech ? frame.pitch : 0
        if frame.speech {
            lastVoice = ticks
            context.speechDuration += 0.02
            context.snrDB = max(0, frame.snr)
            context.spectralCentroidHz = frame.centroid
            context.highBandRatio = frame.highRatio
        }
        context.silence = Double(ticks - lastVoice) / 50
        context.recentSpeech = Double(frames.suffix(32).count(where: \.speech)) / 50
        if let inference, frame.speech, ticks - lastInference >= 45, context.speechDuration >= 0.65,
           context.recentSpeech >= 0.24, frame.snr >= 8, !frame.clipped {
            inference.offer(waveform, tick: ticks)
            lastInference = ticks
        }
        guard ticks % 10 == 0 else { return }
        if context.silence >= 3 {
            let duration = context.speechDuration, silence = context.silence, level = context.level
            context = .unknown
            context.speechDuration = duration
            context.silence = silence
            context.level = level
            frames.removeAll(keepingCapacity: true)
            waveform.removeAll(keepingCapacity: true)
            previousEnergy = nil
            smoothed.removeAll()
        } else if lastVoice > ticks - 10 || context.silence < 0.8 {
            updateAffect(estimate: inference?.recent(at: ticks))
        }
    }

    private mutating func updateAffect(estimate: AcousticInference.Estimate?) {
        let spoken = frames.filter { $0.speech && $0.pitch > 0 }
        guard spoken.count >= 20 else { return }
        let prosody = Prosody(frames, voiced: spoken)
        context.pitchRangeSemitones = prosody.pitchRange
        context.stressCount = prosody.stresses
        context.stressTimes = prosody.peakFrames.map { (Double(ticks - frames.count + $0) + 0.5) / 50 }
        context.pauseDurations = prosody.pauseDurations
        context.pitchSlopeSemitonesPerSecond = prosody.slope
        context.tempo = prosody.tempo
        context.pauseCount = prosody.pauses
        context.pauseFraction = prosody.pauseFraction
        context.tremor = prosody.tremor
        context.cues = prosody.cues
        let quality = unit((prosody.snr - 6) / 14) * unit(Double(spoken.count - 16) / 35)
            * unit(1 - 5 * prosody.clipped) * unit((prosody.periodicity - 0.48) / 0.35)
        // A fixed oscillator, short click, or clipping is not reliable affect evidence.
        let modulation = unit(prosody.pitchRange / 2 + prosody.levelRange / 7)
        guard quality * modulation > 0.18 else {
            context.abstain()
            smoothed.removeAll()
            previousEnergy = nil
            return
        }

        let energy = unit((prosody.db + 47) / 34)
        let dynamic = unit(prosody.pitchRange / 10)
        let pace = unit(prosody.tempo / 6)
        let drive = 0.38 * energy + 0.32 * dynamic + 0.25 * pace
        let activity = unit(drive + 0.05 * prosody.brightness - 0.2 * prosody.pauseFraction)
        let shaky = prosody.tremor
        let laughter = prosody.cues.contains(.laughter) ? 1.0 : 0.0
        let sigh = prosody.cues.contains(.sigh) ? 1.0 : 0.0
        // Explicit low-weight cues, not learned model parameters. Preserve
        // ambiguity: energy alone says very little about positive vs negative.
        var evidence: [SpeechEmotion: Double] = [
            .neutral: 0.80, .calm: (1 - activity) * (1 - shaky),
            .happy: 0.55 * dynamic * pace + 0.8 * laughter,
            .sad: 0.20 * (1 - activity) + 0.6 * sigh + 0.5 * shaky,
            .angry: 0.36 * energy * pace, .fearful: 0.5 * shaky * dynamic,
            .surprised: 0.26 * dynamic * energy
        ]
        let sum = evidence.values.reduce(0, +)
        evidence = evidence.mapValues { $0 / sum }
        let modelWeights = estimate?.weights
        let modelPeak = modelWeights?.values.max() ?? 0
        let modelMix = modelWeights.map {
            estimate?.isEmoDB == true ? SpeechEmotionModel.compatibleMix($0, evidence: evidence)
                                     : SpeechEmotionModel.fusionWeight($0)
        } ?? 0
        let initial = smoothed.isEmpty
        let alpha = initial ? 1.0 : 0.32
        for label in SpeechEmotion.allCases where label != .unknown {
            let weight = (1 - modelMix) * evidence[label, default: 0] + modelMix * (modelWeights?[label] ?? 0)
            smoothed[label] = (1 - alpha) * smoothed[label, default: 0] + alpha * weight
        }
        let ranked = smoothed.sorted { $0.value > $1.value }
        let margin = ranked[0].value - ranked[1].value
        let bonus = estimate?.isEmoDB == true ? 0 : modelMix * max(0, min(0.51, modelPeak - 0.34))
        let reliability = 0.46 + bonus
        let raw = quality * modulation * reliability * (0.6 + 0.4 * unit(margin / 0.3))
        let adjusted = modelMix > 0 ? estimate?.calibration?.adjusted(raw) ?? raw : raw
        let confidence = min(quality * modulation, adjusted)
        guard confidence >= 0.18 else { context.abstain(); return }
        let prior = context.emotion
        let keep = prior != .unknown && ranked[0].value - smoothed[prior, default: 0] < 0.06
        context.emotion = keep ? prior : ranked[0].key
        context.distribution = smoothed
        context.usedModel = modelMix > 0
        context.confidence = confidence
        let positive = smoothed[.happy, default: 0] + 0.35 * smoothed[.calm, default: 0]
        let negative = smoothed[.sad, default: 0] + smoothed[.angry, default: 0] + smoothed[.fearful, default: 0]
        context.valence = signed(positive - negative)
        let rate = previousEnergy == nil ? 1.0 : 0.32
        context.arousal += rate * (2 * activity - 1 - context.arousal)
        let strength = signed(energy - 0.5 + 0.3 * pace - 0.5 * shaky - 0.5 * prosody.pauseFraction)
        context.dominance += rate * (strength - context.dominance)
        context.intensity += rate * (0.60 * energy + 0.40 * activity - context.intensity)
        let delta = signed(3 * (activity - (previousEnergy ?? activity)))
        context.trend += 0.35 * (delta - context.trend)
        previousEnergy = (previousEnergy ?? activity) * 0.85 + activity * 0.15
    }
}

private extension AudioIntelligenceContext {
    mutating func abstain() {
        emotion = .unknown
        distribution = [.unknown: 1]
        confidence = 0
        valence = 0
        arousal = 0
        dominance = 0
        intensity = 0
        trend = 0
        usedModel = false
    }
}

/// Robust statistics over up to five seconds of speech. Timing includes
/// internal pauses but excludes leading and trailing endpoint silence.
private struct Prosody {
    let db: Double
    let snr: Double
    let periodicity: Double
    let brightness: Double
    let clipped: Double
    let pitchRange: Double
    let levelRange: Double
    var peakFrames: [Int] = []
    var pauseDurations: [TimeInterval] = []
    var stresses: Int { peakFrames.count }
    var pauses: Int { pauseDurations.count }
    var slope = 0.0
    var tempo = 0.0
    var pauseFraction = 0.0
    var tremor = 0.0
    var cues: Set<ParalinguisticCue> = []

    init(_ frames: [AcousticFrame], voiced: [AcousticFrame]) {
        let n = voiced.count
        let levels = voiced.map(\.db).sorted()
        let pitches = voiced.map(\.pitch).sorted()
        db = levels[n / 2]
        snr = voiced.map(\.snr).sorted()[n / 2]
        periodicity = voiced.map(\.periodicity).reduce(0, +) / Double(n)
        brightness = unit(voiced.map(\.highRatio).reduce(0, +) / Double(n) * 4)
        clipped = Double(voiced.count(where: \.clipped)) / Double(n)
        pitchRange = 12 * log2(pitches[9 * n / 10] / pitches[n / 10])
        levelRange = levels[9 * n / 10] - levels[n / 10]
        guard let first = frames.firstIndex(where: \.speech), let last = frames.lastIndex(where: \.speech) else { return }
        // Robust rising/falling inflection from the final contiguous voiced
        // segment. Ignore isolated pitch spikes and never bridge a pause.
        let tail = frames[...last].reversed().prefix(16).prefix { $0.speech && $0.pitch > 0 }
        if tail.count >= 8 {
            let recent = tail.prefix(4).map(\.pitch).sorted()[2]
            let older = tail.suffix(4).map(\.pitch).sorted()[2]
            slope = max(-36, min(36, 12 * log2(recent / older) * 50 / Double(tail.count - 4)))
        }
        var gap = 0, quiet = 0, noiseRun = 0, breathCount = 0
        var valley = -100.0, previousPeak = -10, bursts = 0
        var run: [Double] = []
        for i in first..<frames.endIndex {
            let f = frames[i]
            if f.breath {
                noiseRun += 1
                if noiseRun == 6 {
                    cues.insert(.breath)
                    breathCount += 1
                }
                let start = i - noiseRun + 1
                if noiseRun >= 14, start > first, frames[start].db - f.db > 4,
                   frames[max(first, start - 6)..<start].contains(where: { $0.speech && $0.pitch > 0 && $0.db - f.db > 6 }) {
                    cues.insert(.sigh)
                }
            } else {
                noiseRun = 0
            }
            if f.speech && f.pitch > 0 {
                run.append(12 * log2(f.pitch))
                if run.count == 50 {
                    tremor = max(tremor, Self.modulation(run))
                    run.removeFirst(25)
                }
            } else { run.removeAll(keepingCapacity: true) }
            guard i <= last else { continue }
            if !f.speech {
                gap += 1
                valley = -100
                continue
            }
            if gap >= 8 {
                pauseDurations.append(Double(gap) / 50)
                quiet += gap
            }
            gap = 0
            valley = min(valley, f.db)
            if i > first, i < last, i - previousPeak >= 6, f.pitch > 0,
               f.db >= db - 3, f.db - valley >= 4, f.db >= frames[i - 1].db, f.db > frames[i + 1].db {
                peakFrames.append(i)
                let spacing = i - previousPeak
                if stresses > 1, (6...14).contains(spacing), valley < db - 8 {
                    bursts += 1
                    if bursts >= 3 && pitchRange > 2 { cues.insert(.laughter) }
                } else { bursts = 0 }
                previousPeak = i
                valley = f.db
            }
        }
        let span = Double(last - first + 1)
        tempo = Double(stresses) * 50 / span
        pauseFraction = Double(quiet) / span
        if pauses >= 2 && pauseFraction > 0.18 { cues.insert(.hesitation) }
        if tremor > 0.42 {
            cues.insert(.quaver)
            if breathCount >= 2 && pauses >= 2 { cues.insert(.cryingVoice) }
        }
    }

    /// Fraction of pitch-contour power concentrated at 4...9 Hz. Require
    /// measurable excursion so small lag-estimator jitter cannot create a cue.
    private static func modulation(_ run: [Double]) -> Double {
        let center = run.reduce(0, +) / Double(run.count)
        let contour = run.map { $0 - center }
        let energy = contour.reduce(0.0) { $0 + $1 * $1 }
        guard energy > 4 else { return 0 }
        var peak = 0.0
        for hz in 4...9 {
            let coefficient = 2 * cos(2 * Double.pi * Double(hz) / 50)
            var one = 0.0, two = 0.0
            for value in contour {
                let next = value + coefficient * one - two
                two = one
                one = next
            }
            peak = max(peak, one * one + two * two - coefficient * one * two)
        }
        return unit(2 * peak / (50 * energy))
    }
}

/// Apple’s built-in environmental sound classifier is distinct from the optional
/// emotion model. The analyzer may block. Never queue more than two 100 ms
/// chunks, wait for results, or replay late events into another voice turn.
private final class LocalSoundEvents: NSObject, SNResultsObserving, @unchecked Sendable {
    private let queue = DispatchQueue(label: "si.veloxity.voice.sound-events", qos: .utility)
    private let capacity = DispatchSemaphore(value: 2)
    private let state = NSLock()
    private var stopped = false
    private var latest: SpeechSoundEvent?
    // Accessed only from the ordered microphone analysis worker.
    private var pending: [Float] = []
    private var position: Int64 = 0
    // Accessed only on the sound analysis queue.
    private var analyzer: SNAudioStreamAnalyzer?
    private var nextBudgetCheck: Int64 = 0

    static func make(enabled: Bool) -> LocalSoundEvents? {
        #if os(iOS) && !targetEnvironment(simulator)
        return enabled ? LocalSoundEvents() : nil
        #else
        return nil
        #endif
    }

    func offer(_ frame: [Float], speech: Bool) {
        position += Int64(frame.count)
        guard speech else { return }
        pending.append(contentsOf: frame)
        guard pending.count >= 1_600 else { return }
        defer { pending.removeAll(keepingCapacity: true) }
        guard !state.withLock({ stopped }), capacity.wait(timeout: .now()) == .success else { return }
        let samples = pending
        let start = position - Int64(samples.count)
        queue.async { [weak self, capacity] in
            defer { capacity.signal() }
            guard let self, !self.state.withLock({ self.stopped }) else { return }
            self.analyze(samples, at: start)
        }
    }

    func reinforce(_ audio: inout AudioIntelligenceContext) {
        let event = state.withLock { latest }
        event?.reinforce(&audio, now: Double(position) / 16_000)
    }

    private func analyze(_ samples: [Float], at start: Int64) {
        #if os(iOS)
        if start >= nextBudgetCheck {
            let budget = MemoryGovernor.shared.snapshot()
            guard budget.tier == .normal, !budget.lowPowerMode, !budget.heatLimited else {
                stop()
                return
            }
            nextBudgetCheck = start + 8_000
        }
        #endif
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else {
            stop()
            return
        }
        if analyzer == nil {
            guard let request = try? SNClassifySoundRequest(classifierIdentifier: .version1),
                  request.knownClassifications.contains(where: { SpeechSoundEvent.cue(for: $0) != nil })
            else { stop(); return }
            request.overlapFactor = 0.25
            let stream = SNAudioStreamAnalyzer(format: format)
            do { try stream.add(request, withObserver: self) }
            catch { stop(); return }
            analyzer = stream
        }
        let count = AVAudioFrameCount(samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = count
        channel.update(from: samples, count: samples.count)
        analyzer?.analyze(buffer, atAudioFramePosition: start)
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let classification = result as? SNClassificationResult,
              let top = classification.classifications.first, top.confidence >= 0.75,
              let cue = SpeechSoundEvent.cue(for: top.identifier) else { return }
        let end = classification.timeRange.end.seconds
        guard end.isFinite else { return }
        state.withLock {
            if !stopped, end > (latest?.endTime ?? -1) {
                latest = SpeechSoundEvent(cue: cue, confidence: top.confidence, endTime: end)
            }
        }
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {
        queue.async { [weak self] in self?.stop() }
    }

    private func stop() {
        state.withLock { stopped = true; latest = nil }
        analyzer?.removeAllRequests()
        analyzer = nil
    }
}
