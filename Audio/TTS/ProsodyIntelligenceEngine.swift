import Foundation

/// One instance per conversation. Retain a short-lived affect vector only, never
/// transcripts, voice samples, model state or previous speaker embeddings.
struct ProsodyIntelligenceEngine: Sendable {
    enum Style: String, CaseIterable, Sendable {
        case neutral, happy, surprised, shy, affectionate, playful, tender
        case hurt, confused, dissatisfied, tired, excited, teasing

        // Signed target valence, activation, agency, and melodic lift. Native
        // steering doses are calculated after context and continuity are applied.
        var target: SIMD4<Float> {
            switch self {
            case .neutral:      [0, 0, 0, 0]
            case .happy:        [0.85, 0.48, 0.20, 0.32]
            case .surprised:    [0.21, 0.81, -0.10, 0.78]
            case .shy:          [0.34, -0.21, -0.78, 0.22]
            case .affectionate: [0.79, -0.19, -0.22, 0.14]
            case .playful:      [0.70, 0.53, 0.30, 0.55]
            case .tender:       [0.49, -0.54, -0.16, -0.12]
            case .hurt:         [-0.70, -0.44, -0.57, -0.24]
            case .confused:     [-0.17, 0.18, -0.52, 0.41]
            case .dissatisfied: [-0.65, 0.08, 0.65, -0.37]
            case .tired:        [-0.19, -0.80, -0.28, -0.53]
            case .excited:      [0.84, 0.92, 0.39, 0.62]
            case .teasing:      [0.50, 0.30, 0.51, 0.27]
            }
        }
    }

    enum Ending: String, Sendable {
        case rising, falling, suspended, emphatic, continuing, level

        fileprivate init(_ text: String, final: Bool) {
            let tail = text.reversed().drop { $0.isWhitespace || "”’」』】）)]}»'\"".contains($0) }
            guard let mark = tail.first else { self = .level; return }
            if "？?؟⁇⁈".contains(mark) { self = .rising }
            else if "！!‼⁉".contains(mark) { self = .emphatic }
            else if "…—".contains(mark) || tail.starts(with: "...") { self = .suspended }
            else if "、，,،；;：:".contains(mark) { self = .continuing }
            else if final || ".。।".contains(mark) { self = .falling }
            else { self = .level }
        }

        fileprivate var cadence: (pitch: Float, tempo: Float, gap: Float) {
            switch self {
            case .rising: (0.52, -0.23, 1.25)
            case .falling: (-0.37, -0.29, 1)
            case .emphatic: (0.17, -0.09, 1.10)
            case .continuing: (0.12, -0.08, 0.53)
            case .suspended: (-0.18, -0.44, 1.85)
            case .level: (0, 0, 0)
            }
        }
    }

    /// Half-open Unicode scalar indices into Plan.text, after sanitization.
    /// Zonos rejects overlaps and raw speaker-embedding controls in a span.
    struct Span: Codable, Equatable, Sendable {
        let start: Int
        let end: Int
        let controls: [String: Float]
    }

    struct Plan: Sendable {
        let text: String
        let style: Style
        let intensity: Float
        let intent: SpeechContext.Intent
        let ending: Ending
        let controls: [String: Float]
        let spans: [Span]
        let rate: Float          // ratio, e.g. the Kokoro phrase speed input
        let nativeRate: Float    // UTF-8 bytes / second
        let spanRate: Float      // 15 Hz codec frames / Unicode scalar
        let loudness: Float      // native LUFS condition
        let breath: Float
        let whisper: Float
        let pause: TimeInterval
        let expression: ContextualVocalExpressionPlanner.Timeline?
        let companionFemale: Bool
    }

    private var prior: (identity: String, signature: Int, avatar: Bool, time: TimeInterval, affect: SIMD4<Float>)?

    mutating func reset() { prior = nil }

    static func spokenText(_ text: String) -> String {
        SpeechFrontend.sanitize(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    mutating func plan(text source: String, dna: VoiceDNA, speed: Float, context: SpeechContext,
                       final: Bool, relationship: Float = 0, emphasis: [String] = [],
                       now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Plan {
        let text = Self.spokenText(source)
        let terminal = final && context.finalPhrase
        let ending = Ending(text, final: terminal)
        let evidence = Evidence(context.audio)
        let cue = context.emotion?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let intent = Self.intent(context, ending, evidence)
        let restrained = ContextualVocalExpressionPlanner.restrained(text, context: context, intent: intent)
        let style: Style = restrained ? .neutral : Self.style(cue, intent, dna, ending, evidence)
        let closeness = Self.unit(relationship == 0 ? context.relationship : relationship)
        let amount = Self.unit(context.intensity) * (0.42 + 0.58 * Self.unit(dna.expressivity))
        let expression = ContextualVocalExpressionPlanner(context: context, dna: dna, intent: intent,
            restrainedDelivery: restrained, base: style, amount: amount, relationship: closeness, ending: ending)
        let precise = restrained || intent == .reading || intent == .explanation || dna.tone == "precise"
        let comforting = intent == .reassurance
        var target = expression?.affect ?? (style.target * amount)
        target.x += closeness * 0.10
        target.y += evidence.activation * 0.10
        target.w += evidence.pitchTrend * 0.06
        if comforting {
            target.y = min(target.y, -0.27)
            target.z = min(target.z, 0.04)
        }

        // Lower the influence of earlier clauses on long lines and after idle
        // time. Sampling the same plan for a preview never changes the next turn.
        if let prior, intent != .preview, !restrained, prior.avatar == context.avatar, prior.identity == context.identity,
           prior.signature == dna.signature, now >= prior.time, now - prior.time < 12 {
            let carry = Float(0.42 * exp(-(now - prior.time) / 3.1))
            target += (prior.affect - target) * carry
        }
        if now.isFinite, !text.isEmpty, intent != .preview {
            prior = (context.identity, dna.signature, context.avatar, now, target)
        }
        let activation = target.y
        let subdued = max(0, -activation)
        let intimate = style == .shy || style == .affectionate || style == .tender
        var breath = Self.unit(0.46 * subdued + (intimate ? 0.26 * amount : 0) + evidence.rest * 0.12)
        var whisper = !restrained && (cue == "whisper" || cue == "whispering") ? amount :
            (intimate ? breath * (0.19 + closeness * 0.35) : 0)
        if let expression {
            breath = Self.unit(breath + expression.softness * 0.31 + expression.hesitation * 0.19 - expression.sharpness * 0.25)
            whisper = max(whisper, breath * (expression.intimacy * 0.54 + expression.softness * 0.18))
        }
        let warmth = expression?.companionWarmth ?? 0
        let flirt = expression?.style == .flirting
        let shy = expression?.style == .bashful
        let sweet = expression?.style == .sweet
        let bright = expression?.style == .excited || expression?.style == .playful
        if warmth > 0 {
            breath = Self.unit(breath + warmth * (flirt ? 0.19 : shy ? 0.14 : 0.07))
            whisper = max(whisper, warmth * (flirt ? 0.15 : shy ? 0.11 : 0.045))
        }
        let companionFemale = context.avatar && dna.pair == 0
        let explicitWhisper = !restrained && (cue == "whisper" || cue == "whispering")
        let whisperControl = (companionFemale && !explicitWhisper)
            ? min(0.10, max(0.02, whisper * 0.45))
            : whisper * 1.22
        let liveliness = activation + abs(target.w) * 0.45 + (dna.tone == "playful" ? 0.14 : 0)
        var controls: [String: Float] = [
            "mood.valence": target.x * 2.1,
            "mood.arousal": activation * 1.60,
            "mood.dominance": target.z * 1.25,
            "mood.articulation": precise ? 0.69 : subdued * 0.22,
            "delivery.pitch": target.w * (companionFemale ? 0.22 : 0.62),
            "delivery.whisper": whisperControl,
            "delivery.conversational": precise ? -0.37 : 0.68 + closeness * 0.44,
            "expressive.expressive": liveliness * 1.18
        ]
        if let expression {
            controls["mood.articulation", default: 0] += expression.sharpness * 0.67 + expression.poise * 0.21
            controls["delivery.conversational", default: 0] += expression.intimacy * 0.28
        }
        if warmth > 0 {
            controls["mood.dominance", default: 0] -= warmth * 0.20
            controls["mood.valence", default: 0] += warmth * (bright ? 0.72 : 0.56)
            controls["mood.arousal", default: 0] += warmth * (bright ? 0.34 : 0.20)
            controls["delivery.conversational", default: 0] += warmth * 0.34
            controls["delivery.pitch", default: 0] += warmth * (sweet ? 0.08 : 0.05)
            controls["expressive.expressive", default: 0] += warmth * (bright ? 0.38 : 0.28)
        } else if companionFemale && !restrained && style != .hurt && style != .dissatisfied {
            controls["mood.dominance", default: 0] -= 0.10
            controls["mood.valence", default: 0] += 0.52
            controls["mood.arousal", default: 0] += 0.20
            controls["delivery.pitch", default: 0] += 0.05
            controls["delivery.conversational", default: 0] += 0.30
            controls["expressive.expressive", default: 0] += 0.26
        }
        if style == .confused { controls["emotions.confused"] = amount * 0.82 }
        if style == .hurt { controls["emotions.sad"] = amount * 0.97 }
        if style == .tender { controls["emotions.serene"] = amount * 0.85 }
        if let expression {
            controls.merge(expression.feeling) { $1 }
            // The happy and angry axes already raise arousal. Stacking both
            // lifts her into someone else's register.
            let stirred = max(expression.feeling["emotions.happy"] ?? 0, expression.feeling["emotions.angry"] ?? 0)
            if stirred > 0, let arousal = controls["mood.arousal"] { controls["mood.arousal"] = min(arousal, max(0.35, 1.4 - 0.5 * stirred)) }
        }
        // Keep pitch, articulation and loudness in the model. No waveform
        // stretching, synthetic inhalation or arbitrary embedding changes.
        let speedScale = speed.isFinite ? min(1.45, max(0.68, speed)) : 1
        var tempo = dna.rate + activation * 0.14 + evidence.pace * 0.037
        tempo -= precise ? 0.041 : 0
        tempo -= ending == .suspended ? 0.06 : 0
        tempo += expression?.tempoAdjustment ?? 0
        tempo -= warmth * (flirt ? 0.073 : shy ? 0.048 : bright ? 0.008 : 0.023)
        if comforting { tempo = min(0.94, tempo) }
        let rate = min(1.45, max(0.68, speedScale * tempo))
        let attenuation: Float = companionFemale
            ? warmth * (shy ? 0.45 : flirt ? 0.35 : bright ? 0.10 : 0.20)
            : warmth * (shy ? 1.15 : flirt ? 0.85 : bright ? 0.18 : 0.46)
        let baseLoudness: Float = companionFemale ? -19.5 : -21.7
        let whisperPenalty: Float = (companionFemale && !explicitWhisper) ? whisper * 1.4 : whisper * 3.4
        let loudness = baseLoudness - attenuation + activation * 3.2 + target.z * 1.15 - whisperPenalty
        let nativeRate = 15.19 * rate
        let density = Float(text.utf8.count) / Float(max(1, text.unicodeScalars.count))
        let spanRate = max(0.45, 15 * density / nativeRate)
        let beats = ending.cadence.gap + breath * 0.38 + evidence.rest * 0.23
        var pause = min(0.68, dna.pause * Double(beats / rate) * (comforting ? 1.21 : 1))
        if let expression { pause = min(0.68, pause * Double(expression.gapMultiplier)) }
        if flirt { pause = min(0.68, pause + Double(warmth) * 0.062) }
        if ending == .level || text.isEmpty { pause = 0 }
        if terminal, !text.isEmpty, let explicit = context.pauseOverride, explicit.isFinite, explicit > 0 {
            pause = min(2, explicit)
        }
        var words: [ContextualVocalExpressionPlanner.Word] = []
        let spans = Self.phrasing(text, source: source, context: context,
                                  emphasis: emphasis.isEmpty ? context.emphasis : emphasis,
                                  style: style, amount: amount, ending: ending, affect: target,
                                  breath: breath, stress: evidence.stress, expression: expression,
                                  rate: rate, pause: pause, delivery: &words)
        return Plan(text: text, style: style, intensity: amount, intent: intent, ending: ending,
                    controls: controls.filter { abs($0.value) > 0.001 }, spans: spans, rate: rate,
                    nativeRate: nativeRate, spanRate: spanRate, loudness: max(-29, min(-16, loudness)),
                    breath: breath, whisper: whisper, pause: pause, expression: expression?.timeline(words),
                    companionFemale: context.avatar && dna.pair == 0)
    }

    private static func unit(_ value: Float) -> Float {
        value.isFinite ? max(0, min(1, value)) : 0
    }

    /// A listener adapts gently to reliable signs of pace and effort. The
    /// user's measured mood is never copied directly into the speaker's voice.
    private struct Evidence {
        var activation: Float = 0
        var pitchTrend: Float = 0
        var pace: Float = 0
        var rest: Float = 0
        var stress: Float = 0
        var soothe = false
        var laughter = false

        init(_ input: AudioIntelligenceContext) {
            guard input.confidence.isFinite, input.confidence >= 0.30, input.silence <= 3,
                  input.emotion != .unknown, input.isSpeech || input.speechDuration >= 0.1 else { return }
            let trust = Float(min(1, input.confidence))
            func signed(_ value: Double) -> Float {
                value.isFinite ? Float(min(1, max(-1, value))) * trust : 0
            }
            activation = signed(input.arousal * 0.76 + input.trend * 0.24)
            pitchTrend = signed(input.pitchSlopeSemitonesPerSecond / 12)
            if input.wordRate > 0, (input.recognitionConfidence ?? 1) > 0.45 {
                pace = signed((input.wordRate - 2.4) / 1.6)
            } else if input.tempo > 0 { pace = signed((input.tempo - 3.5) / 2) }
            let holds = input.pauseDurations.suffix(8).filter { $0.isFinite && $0 > 0 }
            let gap = holds.reduce(0,+) / Double(max(1, holds.count))
            rest = max(0, signed(input.pauseFraction + gap * 0.6))
            let accents = input.stressTimes.suffix(12).filter(\.isFinite)
            if let start = accents.first, let end = accents.last, end - start > 0.2 {
                stress = max(0, signed(Double(accents.count - 1) / ((end - start) * 4)))
            }
            soothe = [.sad, .angry, .fearful].contains(input.emotion) || input.cues.contains(.cryingVoice)
            laughter = input.cues.contains(.laughter) && input.emotion == .happy
        }
    }

    private static func intent(_ context: SpeechContext, _ ending: Ending, _ evidence: Evidence) -> SpeechContext.Intent {
        guard context.intent == .conversation else { return context.intent }
        if evidence.soothe { return .reassurance }
        if ending == .rising { return .question }
        return .conversation
    }

    private static func style(_ cue: String, _ intent: SpeechContext.Intent, _ dna: VoiceDNA,
                              _ ending: Ending, _ evidence: Evidence) -> Style {
        if let explicit = Style(rawValue: cue) { return explicit }
        switch cue {
        case "amused", "laughing": return .playful
        case "sad": return .hurt
        case "angry": return .dissatisfied
        case "concerned", "warm", "calm", "whisper", "whispering": return .tender
        default: break
        }
        if intent == .reassurance { return .tender }
        if intent == .celebration { return ending == .emphatic ? .excited : .happy }
        if intent == .reading || intent == .explanation { return .neutral }
        if evidence.laughter { return .playful }
        if dna.tone == "warm" || dna.tone == "calm" { return .tender }
        if dna.tone == "playful" { return .playful }
        return .neutral
    }

    private static let markup = try? NSRegularExpression(
        pattern: #"(?i)(?:\*\*|__)([^*\n]{1,160}?)(?:\*\*|__)|<emphasis\b[^>]{0,80}>([^<]{1,160})</emphasis>"#
    )

    /// Capture emphasis before phonetic normalization removes Markdown or SSML.
    /// The returned strings are only match keys for later steering.
    static func emphasis(in source: String) -> [String] {
        guard source.contains("**") || source.contains("__") || source.contains("<") else { return [] }
        let text = spokenText(source)
        return highlights(source, text, []).map { String(text[$0]) }
    }

    /// Locate emphasis only in text that survived sanitization. Metadata can
    /// steer a phrase but cannot add words or provide arbitrary native controls.
    private static func highlights(_ source: String, _ text: String, _ emphasis: [String]) -> [Range<String.Index>] {
        var result = [Range<String.Index>]()
        var cursor = text.startIndex
        if source.contains("**") || source.contains("__") || source.contains("<") {
            let scan = SpeechFrontend.sanitize(String(source.prefix(4096)), preservingEmphasis: true)
            for match in markup?.matches(in: scan, range: NSRange(scan.startIndex..., in: scan)).prefix(12) ?? [] {
                let capture = match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1)
                guard let slice = Range(capture, in: scan), let full = Range(match.range, in: scan) else { continue }
                let target = spokenText(String(scan[slice]))
                let prefix = spokenText(String(scan[..<full.lowerBound]))
                if text.hasPrefix(prefix) {
                    cursor = text.index(text.startIndex, offsetBy: prefix.count)
                }
                if !target.isEmpty, let range = text.range(of: target, range: cursor..<text.endIndex) {
                    result.append(range)
                    cursor = range.upperBound
                }
            }
        }
        for word in emphasis.prefix(12) where !word.isEmpty && word.utf8.count <= 320 {
            if result.contains(where: { text[$0] == word }) { continue }
            if let range = text.range(of: word, options: .caseInsensitive) { result.append(range) }
        }
        return result
    }

    private static func phrasing(_ text: String, source: String, context: SpeechContext, emphasis: [String],
                                 style: Style, amount: Float, ending: Ending, affect: SIMD4<Float>,
                                 breath: Float, stress: Float, expression: ContextualVocalExpressionPlanner?,
                                 rate: Float, pause: TimeInterval,
                                 delivery: inout [ContextualVocalExpressionPlanner.Word]) -> [Span] {
        guard !text.isEmpty else { return [] }
        let marks = highlights(source, text, emphasis)
        let question = String(context.userText.suffix(384)).lowercased()
        var words = [Range<String.Index>]()
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            words.append(range)
        }
        guard !words.isEmpty else { return [] }

        // One nucleus per phrase. Prefer author instructions, then contrastive
        // information absent from the user's question, names and numeric detail.
        var spans: [Span] = []
        var first = 0
        var previous = text.startIndex
        var previousOffset = 0
        for last in words.indices {
            let terminal = last == words.count - 1
            let next = terminal ? text.endIndex : words[last+1].lowerBound
            let gap = text[words[last].upperBound..<next]
            let boundary = Ending(String(gap), final: false)
            guard terminal || boundary != .level || last - first >= 13 else { continue }
            let cadence = (terminal ? ending : boundary).cadence
            var nucleus = first
            var score = -Float.infinity
            let authored = (first...last).filter { i in marks.contains { $0.overlaps(words[i]) } }
            if authored.isEmpty {
                for i in first...last {
                    let word = text[words[i]]
                    let novelty: Float = question.contains(word.lowercased()) ? 0 : 0.35
                    let detail: Float = word.contains(where: \.isNumber) ? 0.44 : 0
                    let length = Float(min(word.count, 8)) * 0.07
                    let place = Float(i - first) / Float(max(1, last - first))
                    let salience = novelty + detail + length - abs(place - 0.66) * 0.29
                    if salience > score { score = salience; nucleus = i }
                }
            }
            for i in first...last {
                let marked = authored.contains(i)
                let focus = marked || (authored.isEmpty && i == nucleus && last - first >= 2)
                guard expression != nil || focus || i == last || i == first else { continue }
                let range = words[i]
                let scalars = text.unicodeScalars
                let start = previousOffset + scalars.distance(from: previous, to: range.lowerBound)
                previousOffset = start + scalars.distance(from: range.lowerBound, to: range.upperBound)
                previous = range.upperBound
                var pitch: Float = 0, tempo: Float = 0, loud: Float = 0
                var control: [String: Float] = [:]
                if i == first && i < last {
                    tempo += 0.08 + 0.13 * affect.y
                    pitch += 0.13 * affect.w
                }
                let accent: Float = marked ? 0.91 : (focus ? 0.19 + amount * 0.22 + stress * 0.08 : 0)
                if focus {
                    control["emphasis_nv_nodur.emphasis"] = 4 * accent
                    pitch += accent * 0.23
                    tempo -= accent * 0.17
                    loud += accent * 0.39
                }
                if i == last {
                    pitch += cadence.pitch
                    tempo += cadence.tempo
                    if style == .teasing || style == .playful { pitch += 0.29 * amount }
                    if style == .confused { pitch += 0.38 * amount }
                    loud -= 0.19 * breath
                    if breath > 0.08 { control["delivery.whisper"] = 0.23 * breath }
                }
                if let expression {
                    let word = expression.word(text[range], start: start, end: previousOffset, index: i - first,
                                               count: last - first + 1, accent: accent, ending: terminal ? ending : boundary,
                                               terminal: terminal && i == last, rate: rate, breath: breath, pause: pause)
                    delivery.append(word)
                    // Model-native words and timed PCM consume the same contour.
                    // Keep pitch in the model so tonal contrasts remain intact.
                    let point = word.point
                    tempo += (point.tempo - 1) * 1.4
                    pitch += point.lift * 0.31
                    loud += (point.gain - 1) * 1.7
                    control["delivery.whisper", default: 0] += point.breath * 0.18
                    control["mood.articulation"] = expression.sharpness * (0.2 + 0.31 * point.emphasis)
                }
                control["delivery.tempo"] = tempo
                control["delivery.pitch"] = pitch
                control["mood.loudness"] = loud
                let nonzero = control.filter { abs($0.value) > 0.001 }
                if !nonzero.isEmpty {
                    spans.append(Span(start: start, end: previousOffset, controls: nonzero))
                }
            }
            first = last + 1
        }
        guard spans.count > 32 else { return spans }
        // Preserve explicit accents and the final cadence first. Distribute the
        // remaining slots over the full utterance instead of starving its tail.
        let marked = spans.indices.filter { (spans[$0].controls["emphasis_nv_nodur.emphasis"] ?? 0) > 3 }
        var selected = Set(marked.prefix(30))
        selected.insert(0)
        selected.insert(spans.count - 1)
        let candidates = spans.indices.filter { !selected.contains($0) }
        let slots = 32 - selected.count
        for i in 0..<slots {
            selected.insert(candidates[(2 * i + 1) * candidates.count / (2 * slots)])
        }
        return selected.sorted().map { spans[$0] }
    }
}
