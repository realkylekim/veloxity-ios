#if !COMPANION_STANDALONE
import Accelerate
import Foundation

/// Finds when each phone of a known sentence is heard in its own audio.
/// Zonos reports no timings, so the lips are timed from the synthesized PCM.
/// Trained and measured by Scripts/Companion/train_alignment.py.
struct SpeechAligner: Sendable {
    struct Segment: Equatable, Sendable { let phone: String; let start, end: Double }

    private struct File: Decodable {
        struct State: Decodable { let m, v: [Double] }
        let version: Int
        let prior: [Double]
        let duration: [String: Double]
        let phones: [String: [State]]
    }
    static let rate = 24_000, hop = 240, size = 26
    private static let window = 600, length = 1024, mels = 24, ceps = 13
    private static let scale = 0.35, spread = 0.3, lengths = 2.0, gap = 3.0, longest = 45
    static let silence = "sil"

    private let prior: [Double]
    private let duration: [String: Double]
    private let slot: [String: Int]
    private let weights: [Double], offsets: [Double]   // (2 * size) x states, states
    private let bank: [Double], dct: [Double], taper: [Double]

    static let bundled: SpeechAligner? = Bundle.main.url(forResource: "SpeechAlignment", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }.flatMap(SpeechAligner.init)

    init?(_ data: Data) {
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.version == 1, file.prior.count == Self.ceps,
              file.phones[Self.silence] != nil,
              file.phones.values.allSatisfy({ $0.count == 2 && $0.allSatisfy { $0.m.count == Self.size && $0.v.count == Self.size && $0.v.allSatisfy { $0 > 0 } } })
        else { return nil }
        prior = file.prior
        duration = file.duration
        let names = file.phones.keys.sorted(), states = names.count * 2
        slot = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0 * 2) })
        var w = [Double](repeating: 0, count: 2 * Self.size * states), c = [Double](repeating: 0, count: states)
        for (i, name) in names.enumerated() {
            for (k, state) in file.phones[name]!.enumerated() {
                let s = i * 2 + k
                for d in 0..<Self.size {
                    w[d * states + s] = Self.scale * state.m[d] / state.v[d]
                    w[(d + Self.size) * states + s] = -0.5 * Self.scale / state.v[d]
                    c[s] -= 0.5 * Self.scale * (state.m[d] * state.m[d] / state.v[d] + log(state.v[d]))
                }
            }
        }
        weights = w; offsets = c
        func mel(_ f: Double) -> Double { 2595 * log10(1 + f / 700) }
        let edges = (0..<Self.mels + 2).map { i in
            700 * (pow(10, (mel(80) + (mel(8000) - mel(80)) * Double(i) / Double(Self.mels + 1)) / 2595) - 1) / Double(Self.rate) * Double(Self.length)
        }
        let bins = Self.length / 2
        var b = [Double](repeating: 0, count: bins * Self.mels)
        for m in 0..<Self.mels {
            for k in 0..<bins {
                let x = Double(k)
                b[k * Self.mels + m] = max(0, min((x - edges[m]) / (edges[m+1] - edges[m]), (edges[m+2] - x) / (edges[m+2] - edges[m+1])))
            }
        }
        bank = b
        var t = [Double](repeating: 0, count: Self.mels * Self.ceps)
        for m in 0..<Self.mels {
            for n in 0..<Self.ceps { t[m * Self.ceps + n] = cos(.pi * Double(n) * (Double(m) + 0.5) / Double(Self.mels)) * sqrt(2 / Double(Self.mels)) }
        }
        dct = t
        taper = (0..<Self.window).map { 0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(Self.window)) }
    }

    /// Cepstra of whole 10 ms frames from `first`, row-major.
    func cepstra(_ pcm: [Float], from first: Int = 0) -> [Double] {
        let total = pcm.count / Self.hop
        guard total > first, let dft = vDSP.DFT(count: Self.length, direction: .forward, transformType: .complexComplex, ofType: Double.self) else { return [] }
        let bins = Self.length / 2, lead = (Self.window - Self.hop) / 2
        var power = [Double](repeating: 0, count: (total - first) * bins)
        var frame = [Double](repeating: 0, count: Self.length)
        let zeros = [Double](repeating: 0, count: Self.length)
        for i in first..<total {
            let start = i * Self.hop - lead
            for k in 0..<Self.window {
                let j = start + k
                frame[k] = j >= 0 && j < pcm.count ? Double(pcm[j]) * taper[k] : 0
            }
            let (re, im) = dft.transform(inputReal: frame, inputImaginary: zeros)
            let at = (i - first) * bins
            for k in 0..<bins { power[at + k] = re[k] * re[k] + im[k] * im[k] }
        }
        let rows = total - first
        var energy = [Double](repeating: 0, count: rows * Self.mels)
        vDSP_mmulD(power, 1, bank, 1, &energy, 1, vDSP_Length(rows), vDSP_Length(Self.mels), vDSP_Length(bins))
        energy = vForce.log(vDSP.add(1e-5, energy))
        var out = [Double](repeating: 0, count: rows * Self.ceps)
        vDSP_mmulD(energy, 1, dct, 1, &out, 1, vDSP_Length(rows), vDSP_Length(Self.ceps), vDSP_Length(Self.mels))
        return out
    }

    /// Level relative to the loud frames and timbre relative to this voice, with slopes.
    private func features(_ c: [Double]) -> [Double] {
        let n = Self.ceps, rows = c.count / n
        guard rows > 0 else { return [] }
        let level = (0..<rows).map { c[$0 * n] }
        let top = max(level.sorted()[Int(0.95 * Double(rows - 1))], prior[0] - 12)
        var mean = prior.map { $0 * 100 }, count = 100.0
        for i in 0..<rows where level[i] > top - 12 {
            for k in 1..<n { mean[k] += c[i * n + k] }
            count += 1
        }
        var base = [Double](repeating: 0, count: rows * n)
        for i in 0..<rows {
            base[i * n] = max(c[i * n] - top, -45)
            for k in 1..<n { base[i * n + k] = c[i * n + k] - mean[k] / count }
        }
        var x = [Double](repeating: 0, count: rows * 2 * Self.size)
        for i in 0..<rows {
            let a = max(0, i - 2) * n, b = min(rows - 1, i + 2) * n, at = i * 2 * Self.size
            for k in 0..<n {
                let value = base[i * n + k], slope = base[b + k] - base[a + k]
                x[at + k] = value; x[at + n + k] = slope
                x[at + Self.size + k] = value * value; x[at + Self.size + n + k] = slope * slope
            }
        }
        return x
    }

    /// Stress joins the phone after it, tone and length the one before.
    static func units(_ phones: [String]) -> [String] {
        var out: [String] = []
        for phone in phones {
            if phone == "ˈ" || phone == "ˌ" { continue }
            if let last = out.last, last != silence, ["1", "2", "3", "4", "5", "ː", "\u{303}", "ʰ"].contains(phone) { continue }
            let sound = phone.unicodeScalars.first.map { $0.properties.isAlphabetic } == true
            if sound { out.append(phone) } else if out.last != silence { out.append(silence) }
        }
        return out
    }

    /// Explicit-duration Viterbi over whole phrases. While a phrase is still
    /// arriving, the last sound is left open and later ones are not guessed.
    func align(_ source: [String], cepstra c: [Double], final: Bool) -> [Segment] {
        let frames = c.count / Self.ceps
        guard frames > 1, !source.isEmpty else { return [] }
        var units = source
        if units.first != Self.silence { units.insert(Self.silence, at: 0) }
        if units.last != Self.silence { units.append(Self.silence) }
        if !final {
            // Sounds that could not have been reached yet only cost time.
            var least = 0.0
            let reach = units.firstIndex { least += $0 == Self.silence ? 0 : max(1, 0.3 * (duration[$0] ?? 9)); return least > Double(frames) }
            if let reach, reach > 1 { units.removeLast(units.count - reach) }
        }
        let states = offsets.count, x = features(c)
        var emission = [Double](repeating: 0, count: frames * states)
        vDSP_mmulD(x, 1, weights, 1, &emission, 1, vDSP_Length(frames), vDSP_Length(states), vDSP_Length(2 * Self.size))
        var sums: [Int: [Double]] = [:]
        func sum(_ s: Int) -> [Double] {
            if let known = sums[s] { return known }
            var out = [Double](repeating: 0, count: frames + 1)
            if s >= 0 { for t in 0..<frames { out[t + 1] = out[t] + emission[t * states + s] + offsets[s] } }
            else { for t in 0..<frames { out[t + 1] = out[t] - 14 } }   // a sound the model never learned
            sums[s] = out
            return out
        }
        let n = units.count, width = frames + 1
        var best = [Double](repeating: -1e9, count: (n + 1) * width)
        best[0] = 0
        var tail = (score: -Double.infinity, unit: 0, length: 1)
        var line = [Double](repeating: 0, count: width)
        func cost(_ unit: String, _ d: Int) -> Double {
            if unit == Self.silence { return 0 }
            let z = log(Double(d) / (duration[unit] ?? 9)) / Self.spread
            return Self.lengths * z * z / 2
        }
        func halves(_ unit: String) -> (a: [Double], b: [Double]) {
            let s = slot[unit] ?? -2
            return (sum(s), sum(s < 0 ? s : s + 1))
        }
        for (i, unit) in units.enumerated() {
            let quiet = unit == Self.silence, (a, b) = halves(unit)
            best.withUnsafeMutableBufferPointer { table in
                let from = table.baseAddress! + i * width, to = from + width
                if quiet {
                    let fee = i > 0 && i < n - 1 ? Self.gap : 0
                    for e in 0..<width { to[e] = from[e] - fee }
                }
                for d in 1...min(frames, quiet ? 150 : Self.longest) {
                    let m = (d + 1) / 2, count = vDSP_Length(width - d)
                    line.withUnsafeMutableBufferPointer { line in
                        let out = line.baseAddress!
                        a.withUnsafeBufferPointer { a in
                            b.withUnsafeBufferPointer { b in
                                vDSP_vaddD(from, 1, a.baseAddress! + m, 1, out, 1, count)
                                vDSP_vsubD(a.baseAddress!, 1, out, 1, out, 1, count)
                                vDSP_vaddD(out, 1, b.baseAddress! + d, 1, out, 1, count)
                                vDSP_vsubD(b.baseAddress! + m, 1, out, 1, out, 1, count)
                            }
                        }
                        let price = cost(unit, d)
                        if !final {
                            let open = out[width - d - 1] - (Double(d) > (duration[unit] ?? 9) ? price : 0)
                            if open > tail.score { tail = (open, i, d) }
                        }
                        var less = -price
                        vDSP_vsaddD(out, 1, &less, out, 1, count)
                        vDSP_vmaxD(out, 1, to + d, 1, to + d, 1, count)
                    }
                }
            }
        }
        var found: [Segment] = [], end = frames, i = n
        let seconds = Double(Self.hop) / Double(Self.rate)
        func add(_ unit: String, _ a: Int, _ b: Int) { found.append(.init(phone: unit, start: Double(a) * seconds, end: Double(b) * seconds)) }
        if !final {
            add(units[tail.unit], end - tail.length, end)
            end -= tail.length; i = tail.unit
        }
        while i > 0 {
            let unit = units[i - 1], quiet = unit == Self.silence, (a, b) = halves(unit)
            let fee = quiet && i > 1 && i < n ? Self.gap : 0
            var choice = (score: quiet ? best[(i - 1) * width + end] - fee : -Double.infinity, length: 0)
            if end > 0 {
                for d in 1...min(end, quiet ? 150 : Self.longest) {
                    let s = end - d, m = (d + 1) / 2
                    let sound: Double = a[s + m] - a[s] + b[end] - b[s + m]
                    let score: Double = best[(i - 1) * width + s] + sound - cost(unit, d)
                    if score > choice.score { choice = (score, d) }
                }
            }
            if choice.length > 0 { add(unit, end - choice.length, end); end -= choice.length }
            i -= 1
        }
        return found.reversed()
    }
}
#endif
