import Accelerate
import Foundation

/// One mono 44.1 kHz stream to 24 kHz. Source position advances by exactly
/// 147/80 of a sample per output frame. Preserve both the fractional phase and
/// the FIR overlap across native decoder callbacks, including empty callbacks.
struct SpeechResampler: Sendable {
    private static let phases = 80
    private static let stride = 147
    private static let radius = 80
    private static let taps = 2 * radius
    private static let left = radius - 1

    // 11 kHz low-pass with a 10–12 kHz transition and a four-term
    // Blackman–Harris window. Normalize each fractional delay for unity DC.
    private static let bank: [Float] = {
        var coefficients = [Float]()
        coefficients.reserveCapacity(phases * taps)
        let cutoff = 2 * 11_000.0 / 44_100
        for phase in 0..<phases {
            var row = [Double](repeating: 0, count: taps)
            var sum = 0.0
            for tap in 0..<taps {
                let x = Double(tap - left) - Double(phase) / Double(phases)
                let a = Double.pi * x / Double(radius)
                let w = 0.35875 + 0.48829 * cos(a) + 0.14128 * cos(2 * a) + 0.01168 * cos(3 * a)
                let lowpass = x == 0 ? cutoff : sin(Double.pi * cutoff * x) / (Double.pi * x)
                row[tap] = w * lowpass
                sum += row[tap]
            }
            for value in row { coefficients.append(Float(value / sum)) }
        }
        return coefficients
    }()

    private var carry: [Float] = []
    private var phase = 0

    // Clamp only pathological decoder excursions before convolution. Leave
    // modest overshoots intact until quantization to avoid pre-filter clipping.
    private static func clean(_ x: Float) -> Float { x.isFinite ? max(-4, min(4, x)) : 0 }

    mutating func process(_ samples: UnsafeBufferPointer<Float>, final: Bool) -> [Int16] {
        if carry.isEmpty {
            guard let first = samples.first else { return [] }
            carry.append(contentsOf: repeatElement(Self.clean(first), count: Self.left))
        }
        carry.reserveCapacity(carry.count + samples.count + (final ? Self.radius : 0))
        for sample in samples { carry.append(Self.clean(sample)) }

        // Remaining source length in 1/80-sample ticks. Only the final call
        // rounds the stream's duration. Otherwise withhold 80 future samples.
        let ticks = (carry.count - Self.left) * Self.phases - phase
        let count: Int
        if final {
            count = (ticks + Self.stride / 2) / Self.stride
            let last = carry.last ?? 0
            carry.append(contentsOf: repeatElement(last, count: Self.radius))
        } else {
            count = (ticks - Self.radius * Self.phases + Self.stride - 1) / Self.stride
            guard count > 0 else { return [] }
        }
        var offset = 0
        var p = phase
        let result = Self.bank.withUnsafeBufferPointer { bank in
            carry.withUnsafeBufferPointer { source in
                let input = source.baseAddress!
                let kernel = bank.baseAddress!
                return [Int16](unsafeUninitializedCapacity: count) { output, initialized in
                    for i in 0..<count {
                        var sample: Float = 0
                        vDSP_dotpr(input + offset, 1, kernel + p * Self.taps, 1, &sample, vDSP_Length(Self.taps))
                        output[i] = Int16(clamping: Int((sample * 32_768).rounded(.toNearestOrEven)))
                        p += Self.stride
                        offset += p / Self.phases
                        p %= Self.phases
                    }
                    initialized = count
                }
            }
        }
        if final {
            carry.removeAll(keepingCapacity: false)
            phase = 0
        } else {
            carry.removeFirst(offset)
            phase = p
        }
        return result
    }
}
