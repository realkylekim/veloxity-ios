// Swift/Accelerate adaptation of OpenANI-1 data.py and openani_producer.py,
// revision ebaf1e3a3b4b00e7f8663549106d9bb928a11d88.
// Copyright (c) 2026 OpenANImates contributors. Apache-2.0. See OpenANI-1 NOTICE.
import Accelerate
import Foundation

nonisolated struct OpenANIAudioWindow: Sendable {
    /// Raw natural log magnitudes, transposed for Conv1d [1, 80, 72].
    /// Each exported model applies its own checkpoint's mel_mean and mel_std.
    let mel: [Float]
    let turn: Int
    let remaining: [Float]
    let speaking: Bool
    /// The face model has a separate 12-frame release around each utterance.
    let faceActive: Bool
    /// False if the live right edge still contains temporary zero padding.
    let complete: Bool
    let availableFrames: Int

    static let floor = logf(1e-5)
    static let silence = OpenANIAudioWindow(mel: Array(repeating: floor, count: 80 * 72),
        turn: 2, remaining: [-0.5, 1], speaking: false, faceActive: false, complete: false, availableFrames: 0)
}

/// The source clock is SpeechChunk, after Zonos's continuous 44.1 → 24 kHz
/// SpeechResampler or the native 24 kHz generators, before the device mixer.
/// Never resample that PCM a second time or advance it using display timestamps.
nonisolated final class OpenANIAudioBuffer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.xythera.companion.openani.audio", qos: .userInitiated)
    private let countLock = NSLock()
    private var scheduledSamples = 0
    private var stream = Stream()
    private var analyzer: MelAnalyzer?

    var availableFrames: Int { countLock.withLock { (scheduledSamples + 799) / 800 } }

    /// Append is called before the player starts. Keep FFT and percentile
    /// analysis off both the main actor and the audio render callback.
    func append(_ pcm: [Float], sampleRate: Int, endsPhrase: Bool = true) {
        guard !pcm.isEmpty, sampleRate == 24_000 else { return }
        countLock.withLock {
            scheduledSamples += pcm.count
            queue.async { self.stream.append(pcm, terminal: endsPhrase) }
        }
    }

    func reset() {
        countLock.withLock {
            scheduledSamples = 0
            queue.async { self.stream = Stream() }
        }
    }

    /// The inference worker calls this with the absolute start of a 12-pose
    /// window. A snapshot cannot straddle an append, cancellation or discard.
    func window(firstFrame: Int) -> OpenANIAudioWindow {
        guard (-2_592_000...2_592_000).contains(firstFrame) else { return .silence }
        return queue.sync {
            guard !stream.segments.isEmpty else { return .silence }
            let fft = analyzer ?? MelAnalyzer()
            analyzer = fft
            return stream.window(first: firstFrame, analyzer: fft)
        }
    }

    /// Keep 14 frames of history plus one whole window so the worker can
    /// regenerate the current window if a late packet supplies its lookahead.
    func discard(beforeFrame: Int) {
        guard beforeFrame > 26 else { return }
        queue.async { self.stream.discard(before: beforeFrame) }
    }

    private struct Packet {
        let start: Int
        let pcm: [Float]
        var end: Int { start + pcm.count }
    }

    /// OpenANI turn_states runs on an utterance. Decoder packets can split a
    /// vowel or a single RMS frame, so accumulate those without any padding.
    private struct Segment {
        let start: Int
        var count = 0
        var terminal = false
        var levels = [Float]()
        var partialPower: Float = 0
        var states = [Int]()
        var speechEnd = 0

        mutating func append(_ pcm: [Float], terminal: Bool) {
            var index = 0
            pcm.withUnsafeBufferPointer { data in
                while index < pcm.count {
                    let n = min(800 - count % 800, pcm.count - index)
                    var power: Float = 0
                    vDSP_svesq(data.baseAddress! + index, 1, &power, vDSP_Length(n))
                    partialPower += power
                    count += n
                    index += n
                    if count % 800 == 0 {
                        levels.append(sqrtf(partialPower / 800))
                        partialPower = 0
                    }
                }
            }
            self.terminal = terminal
            var rms = levels
            if count % 800 != 0 { rms.append(sqrtf(partialPower / 800)) }
            let sorted = rms.sorted()
            let p = Double(sorted.count - 1) * 0.95
            let a = sorted[Int(p)], b = sorted[Int(p.rounded(.up))]
            let threshold = max(0.004, 0.08 * (a + (b - a) * Float(p - floor(p))))
            // SPEAKING=0, PAUSE=1, TAIL=2. Fill quiet runs shorter than 200 ms.
            states = rms.map { $0 > threshold ? 0 : 1 }
            var startQuiet = 0
            for i in 0...states.count where i == states.count || states[i] == 0 {
                if i - startQuiet < 6 {
                    for j in startQuiet..<i { states[j] = 0 }
                }
                startQuiet = i + 1
            }
            let last = (states.lastIndex(of: 0) ?? -1) + 1
            for i in last..<states.count { states[i] = 2 }
            speechEnd = (start + 799) / 800 + last
            if terminal { levels.removeAll() }
        }
    }

    private struct Stream {
        var packets = [Packet]()
        var segments = [Segment]()
        var end = 0
        var lastSpeechEnd = -1000
        var rows = [Int: [Float]]()
        var lastDiscard = 0

        mutating func append(_ pcm: [Float], terminal: Bool) {
            packets.append(Packet(start: end, pcm: pcm))
            if segments.last?.terminal != false { segments.append(Segment(start: end)) }
            segments[segments.count - 1].append(pcm, terminal: terminal)
            end += pcm.count
            // A partial quiet run may become a real pause on the next packet.
            lastSpeechEnd = segments.map(\.speechEnd).max() ?? -1000
        }

        mutating func discard(before: Int) {
            let cutoff = min(before, end / 800) - 26
            guard cutoff >= lastDiscard + 12 else { return }
            lastDiscard = cutoff
            packets.removeAll { $0.end <= cutoff * 800 }
            rows = rows.filter { $0.key >= cutoff * 800 }
            segments.removeAll { $0.terminal && $0.start + $0.count < (cutoff - 45) * 800 }
        }

        mutating func window(first: Int, analyzer: MelAnalyzer) -> OpenANIAudioWindow {
            let frames = (end + 799) / 800
            guard first <= frames + 45, first >= -30 else { return .silence }
            let mid = first + 6
            let turn = segments.last(where: { $0.start <= mid * 800 && mid * 800 < $0.start + $0.count })
                .map { $0.states[(mid * 800 - $0.start) / 800] } ?? (mid < lastSpeechEnd ? 1 : 2)
            let left = max(-2, min(8, Float(lastSpeechEnd - first) / 30))
            let start = (first - 14) * 800
            let stop = start + 71 * 400 + 1024
            var output = OpenANIAudioWindow.silence.mel
            var packetIndex = 0
            for t in 0..<72 {
                let base = start + 400 * t
                guard base + 1024 > 0, base < end else { continue }
                let row: [Float]
                if let cached = rows[base] {
                    row = cached
                } else {
                    while packetIndex < packets.count && packets[packetIndex].end <= base { packetIndex += 1 }
                    row = analyzer.analyze(base: base, packets: packets[packetIndex...])
                    // Never cache the predicted silence after an underrun.
                    if base + 1024 <= end { rows[base] = row }
                }
                for band in 0..<80 { output[band * 72 + t] = row[band] }
            }
            let speaking = turn != 2 || mid <= lastSpeechEnd + 8
            let faceActive = speaking || segments.contains { segment in
                let first = (segment.start + 799) / 800
                let last = (segment.start + segment.count + 799) / 800
                guard mid >= first, mid < last + 12 else { return false }
                let t = mid <= last ? min(1, Float(mid - first + 1) / 7) : Float(last + 12 - mid) / 12
                return t * t * (3 - 2 * t) > 0.005
            }
            return OpenANIAudioWindow(mel: output, turn: turn, remaining: [left / 4, 1],
                speaking: speaking, faceActive: faceActive, complete: stop <= end,
                availableFrames: frames)
        }
    }

    /// torch.stft(..., center=False) with magnitude, not power. The complex
    /// vDSP transform has unit forward scale and avoids packed DC/Nyquist.
    private final class MelAnalyzer {
        private let fft = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2))!
        private var real = [Float](repeating: 0, count: 1024)
        private var imag = [Float](repeating: 0, count: 1024)
        private var spectrum = [Float](repeating: 0, count: 513)
        private let hann = (0..<1024).map { 0.5 - 0.5 * cosf(2 * Float.pi * Float($0) / 1024) }

        deinit { vDSP_destroy_fftsetup(fft) }

        private struct Band {
            let start: Int
            let weights: [Float]
        }

        // Continuous HTK edges. Do not round to FFT bins or area-normalize.
        private static let bands: [Band] = {
            let low = 2595 * log10(1 + 50.0 / 700)
            let high = 2595 * log10(1 + 11000.0 / 700)
            let hz = (0..<82).map { i in
                700 * (pow(10, (low + (high - low) * Double(i) / 81) / 2595) - 1)
            }
            return (0..<80).map { i in
                let first = Int(hz[i] * 1024 / 24000)
                let last = Int(ceil(hz[i + 2] * 1024 / 24000))
                let weights = (first...last).map { bin in
                    let f = Double(bin) * 24000 / 1024
                    let lo = (f - hz[i]) / (hz[i + 1] - hz[i])
                    let hi = (hz[i + 2] - f) / (hz[i + 2] - hz[i + 1])
                    return Float(max(0, min(lo, hi)))
                }
                return Band(start: first, weights: weights)
            }
        }()

        func analyze(base: Int, packets: ArraySlice<Packet>) -> [Float] {
            vDSP_vclr(&real, 1, 1024)
            vDSP_vclr(&imag, 1, 1024)
            for packet in packets {
                if packet.start >= base + 1024 { break }
                let lo = max(packet.start, base), hi = min(packet.end, base + 1024)
                guard lo < hi else { continue }
                real.withUnsafeMutableBufferPointer { dest in
                    packet.pcm.withUnsafeBufferPointer { src in
                        (dest.baseAddress! + (lo - base)).update(from: src.baseAddress! + (lo - packet.start), count: hi - lo)
                    }
                }
            }
            real.withUnsafeMutableBufferPointer { re in
                imag.withUnsafeMutableBufferPointer { im in
                    vDSP_vmul(re.baseAddress!, 1, hann, 1, re.baseAddress!, 1, 1024)
                    var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                    vDSP_fft_zip(fft, &split, 1, 10, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &spectrum, 1, 513)
                }
            }
            return spectrum.withUnsafeBufferPointer { bins in
                Self.bands.map { band in
                    var value: Float = 0
                    vDSP_dotpr(bins.baseAddress! + band.start, 1, band.weights, 1, &value, vDSP_Length(band.weights.count))
                    return logf(max(1e-5, value))
                }
            }
        }
    }
}
