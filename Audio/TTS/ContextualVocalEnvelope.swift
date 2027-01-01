import Foundation

/// Shared by the waveform providers. The same immutable utterance plan
/// follows a fallback and is sliced once at each real provider boundary.
struct ContextualVocalEnvelope: Sendable {
    typealias Timeline = ContextualVocalExpressionPlanner.Timeline
    private let context: SpeechContext
    private let total: Int
    private var consumed = 0

    init(text: String, language: String, parts: [String], dna: VoiceDNA, speed: Float, context: SpeechContext) {
        total = max(1, parts.reduce(0) { $0 + $1.unicodeScalars.count })
        var request = context
        if request.avatar && (request.vocal != nil || MandarinLanguageProfile.isTaiwan(language)) {
            if request.deliveryPlan == nil {
                request.deliveryPlan = request.continuity.plan(text, dna: dna, speed: speed, context: request)
            }
        } else {
            request.deliveryPlan = nil
        }
        self.context = request
    }

    mutating func next(_ text: String, dna: VoiceDNA, speed: Float, final: Bool) -> (SpeechProsody, Timeline?) {
        var delivery = SpeechProsody(text: text, dna: dna, speed: speed, context: context, final: final)
        guard let line = context.delivery, !line.beats.isEmpty else { return (delivery, nil) }
        let lower = phase(at: consumed, in: line)
        consumed += text.unicodeScalars.count
        let upper = final ? 1 : phase(at: consumed, in: line)
        let phrase = lower == 0 && upper == 1 ? line : line.slice(from: lower, to: upper)

        // These models expose one native length control per invocation. Give
        // the landing extra weight on a terminal phrase without retiming
        // individual voiced cycles, which could flatten a lexical tone.
        let middle = phrase.sample(at: 0.50).tempo
        let tail = phrase.sample(at: 0.91).tempo
        let target = final ? 0.40 * middle + 0.60 * tail : 0.80 * middle + 0.20 * tail
        if target.isFinite {
            delivery.rate = min(1.45, max(0.68, delivery.rate * (1 + (target - 1) * 0.60)))
        }
        if !final, let last = phrase.beats.last, last.pause.isFinite,
           let mark = text.last(where: { !$0.isWhitespace }), Self.punctuation.contains(mark) {
            delivery.pause = min(0.42, max(0, last.pause))
        }
        return (delivery, phrase)
    }

    // The frontend may normalize dates or numbers. Map the relative text
    // position onto the planned beat clock instead of restarting the first
    // inflection at every provider packet.
    private func phase(at offset: Int, in line: Timeline) -> Float {
        if offset <= 0 { return 0 }
        if offset >= total { return 1 }
        let ratio = Float(offset) / Float(total)
        guard let length = context.deliveryPlan?.text.unicodeScalars.count, length > 0 else { return ratio }
        let target = ratio * Float(length)
        var phase: Float = 0
        for beat in line.beats {
            guard beat.end > beat.start else { continue }
            // Punctuation occupies source characters but no voiced time.
            // A cut just after a comma belongs to the preceding beat.
            if target <= Float(beat.start) + 0.0001 { return phase }
            if target < Float(beat.end) - 0.0001 {
                let fraction = (target - Float(beat.start)) / Float(beat.end - beat.start)
                return min(1, max(0, phase + fraction * (beat.endPhase - phase)))
            }
            phase = beat.endPhase
        }
        return max(phase, ratio)
    }

    private static let punctuation = "，、。？！；：…—,.?!;:"

    /// Operates on 24 kHz samples before the existing silence trim and edge
    /// ramp. Digital silence stays silent. No pitch or speaker transforms.
    static func apply(_ pcm: inout [Int16], text: String, tokens: [String], durations: inout [Int64],
                      timeline: Timeline?) throws {
        guard let timeline, !timeline.beats.isEmpty,
              let start = pcm.firstIndex(where: { $0.magnitude > 32 }),
              let last = pcm.lastIndex(where: { $0.magnitude > 32 }), last > start else { return }
        let extra = try extendPauses(&pcm, from: start, through: last, text: text,
                                     tokens: tokens, durations: &durations, timeline: timeline)
        let end = last + extra + 1
        let span = Float(max(1, end - start - 1))
        // Sample controls every 5 ms, then interpolate per sample. This keeps
        // the cost independent of the number of output phonemes per syllable.
        func controls(_ phase: Float) -> SIMD4<Float> {
            let point = timeline.sample(at: phase)
            func safe(_ value: Float, _ fallback: Float, _ lower: Float, _ upper: Float) -> Float {
                value.isFinite ? max(lower, min(upper, value)) : fallback
            }
            return [safe(timeline.gain * point.gain, 1, 0.64, 1.26),
                    safe(point.brightness, 0, -1, 1), safe(point.breath, 0, 0, 1),
                    safe(point.emphasis, 0, 0, 1)]
        }
        var previous = controls(0)
        var state = Coloration()
        for first in stride(from: start, to: end, by: 120) {
            try Task.checkCancellation()
            let next = min(end, first + 120)
            let target = controls(min(1, Float(next - start) / span))
            let slope = (target - previous) / Float(next - first)
            for i in first..<next {
                pcm[i] = state.process(pcm[i], previous + slope * Float(i - first))
            }
            previous = target
        }
    }

    private struct Coloration {
        var body: Float = 0, presence: Float = 0, air: Float = 0
        var fast: Float = 0, slow: Float = 0, hiss: Float = 0

        mutating func process(_ sample: Int16, _ p: SIMD4<Float>) -> Int16 {
            let x = Float(sample) / 32768
            // Complementary bands near 430 Hz, 2 kHz and 5 kHz. The airy
            // component comes from the source's own unvoiced detail.
            body += 0.107 * (x - body)
            presence += 0.408 * (x - presence)
            air += 0.730 * (x - air)
            let upper = x - presence
            fast += (abs(x) - fast) * (abs(x) > fast ? 0.018 : 0.002)
            slow += (abs(x) - slow) * 0.001
            hiss += (abs(upper) - hiss) * 0.008
            guard sample != 0 else { return 0 }
            let onset = max(0, min(1, (fast - slow) / (slow + 0.022)))
            let room = max(0, 1 - 1.45 * hiss / (fast + 0.006))
            let brightness = p.y
            let breath = p.z
            let accent = p.w
            // Strengthen the leading consonant on emphatic delivery while
            // backing off on sibilants. Preserve chest warmth for supported speech.
            let attack = onset * (0.17 * accent - 0.08 * breath)
            let core = x - body * (0.04 * breath)
            let focus = (presence - body) * (0.18 * brightness + 0.07 * accent)
            let detail = upper * (0.24 * brightness + 0.13 * accent * onset) * room
            let aspiration = (x - air) * (0.48 * breath * room)
            var y = (core + focus + detail + aspiration) * p.x * (1 + attack)
            // Soft knee only for peaks. Keep the speaker's quieter dynamics.
            if abs(y) > 0.84 {
                let excess = abs(y) - 0.84
                y = (y < 0 ? -1 : 1) * (0.84 + 0.155 * excess / (0.155 + excess))
            }
            return Int16(clamping: Int((y * 32768).rounded()))
        }
    }

    /// Extend existing low-energy punctuation gaps only. Kokoro gaps must
    /// belong to a punctuation token and are paid for in exact 40 Hz units.
    /// Prime has no token clock, so require a longer, measured quiet interval.
    private static func extendPauses(_ pcm: inout [Int16], from start: Int, through end: Int,
                                     text: String, tokens: [String], durations: inout [Int64],
                                     timeline: Timeline) throws -> Int {
        let marks = text.dropLast().filter { punctuation.contains($0) }.count
        guard marks > 0, timeline.beats.count > 1 else { return 0 }
        let timed = !tokens.isEmpty
        var spans = [(range: Range<Int>, token: Int)]()
        if timed {
            guard tokens.count == durations.count, durations.allSatisfy({ (0...3600).contains($0) }),
                  durations.reduce(0,+) * 600 == pcm.count else { return 0 }
            var sample = 0
            for i in tokens.indices {
                let next = sample + Int(durations[i]) * 600
                if let mark = tokens[i].first, punctuation.contains(mark) { spans.append((sample..<next, i)) }
                sample = next
            }
            if spans.isEmpty { return 0 }
        }
        var gaps = [(center: Int, count: Int, token: Int?)]()
        var i = start
        while i <= end {
            if pcm[i].magnitude > 96 { i += 1; continue }
            let first = i
            while i <= end && pcm[i].magnitude <= 96 { i += 1 }
            guard i - first >= (timed ? 288 : 600), first > start + 240, i < end - 240 else { continue }
            let center = (first + i) / 2
            let token = spans.first(where: { $0.range.contains(center) })?.token
            if !timed || token != nil { gaps.append((center, i - first, token)) }
        }

        var extra = 0, inserts = 0, right = end
        let budget = min((end - start) / 7, 2_160_000 - pcm.count)
        for beat in timeline.beats.dropLast().reversed() {
            try Task.checkCancellation()
            guard inserts < marks, extra < budget, beat.pause.isFinite, beat.pause >= 0.025,
                  beat.endPhase.isFinite, (0...1).contains(beat.endPhase) else { continue }
            let target = start + Int(Float(end - start) * beat.endPhase)
            guard let gap = gaps.filter({ $0.center < right }).min(by: {
                abs($0.center - target) < abs($1.center - target)
            }), abs(gap.center - target) <= min(3840, (end - start) / 6) else { continue }
            var added = min(budget - extra, Int(min(0.25, beat.pause) * 24_000) - gap.count)
            if let token = gap.token {
                added = added / 600 * 600
                guard added > 0, durations[token] + Int64(added / 600) <= 3600 else { continue }
                durations[token] += Int64(added / 600)
            }
            guard added > 0 else { continue }
            // Fade only the centre of an already quiet gap, never a consonant.
            for n in 0..<48 {
                let scale = Float(n) / 48
                for j in [gap.center - n - 1, gap.center + n] {
                    pcm[j] = Int16(Float(pcm[j]) * scale)
                }
            }
            pcm.insert(contentsOf: repeatElement(0, count: added), at: gap.center)
            extra += added
            inserts += 1
            right = gap.center - 240
        }
        return extra
    }
}
