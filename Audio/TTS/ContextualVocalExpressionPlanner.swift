import Foundation

/// A short-lived delivery plan for one in-character utterance. The dialogue
/// model supplies evidence, never gain curves, synthesis controls or timings.
struct ContextualVocalExpressionPlanner: Sendable {
    typealias Engine = ProsodyIntelligenceEngine

    struct Input: Sendable {
        var emotion: String? = nil
        var intent: String? = nil
        var valence: Float = 0
        var arousal: Float = 0
        var confidence: Float = 1
        var salience: Float = 0
        var affection: Float = 0
        var direct = false
        var interaction: Float = 0
        var style: String? = nil
        var noEffect = true  // A visual opt-out is independent of vocal expression.
    }

    enum Style: String, CaseIterable, Sendable {
        case neutral, gentle, intimate, bashful, sweet, playful, flirting
        case serious, cool, proud, displeased, hurt, surprised, excited
    }

    struct Point: Sendable, Equatable {
        var gain: Float = 1
        var tempo: Float = 1
        var breath: Float = 0
        var brightness: Float = 0
        var emphasis: Float = 0
        var lift: Float = 0

        fileprivate func interpolated(to other: Self, phase: Float) -> Self {
            let t = phase * phase * (3 - 2 * phase)
            func mix(_ a: Float, _ b: Float) -> Float { a + (b - a) * t }
            return Point(gain: mix(gain, other.gain), tempo: mix(tempo, other.tempo),
                         breath: mix(breath, other.breath), brightness: mix(brightness, other.brightness),
                         emphasis: mix(emphasis, other.emphasis), lift: mix(lift, other.lift))
        }
    }

    /// Text offsets are half-open Unicode scalar indices in sanitized speech.
    /// Phases refer to voiced time, before pauses are inserted into PCM.
    struct Beat: Sendable, Equatable {
        let start: Int
        let end: Int
        let phase: Float
        let endPhase: Float
        let pause: TimeInterval
        let point: Point
    }

    struct Timeline: Sendable, Equatable {
        let style: Style
        let gain: Float
        let duration: TimeInterval
        let beats: [Beat]
        // Retain the original interpolation knots by value. The array shares
        // storage, so a synthesis packet can start between two word centers
        // without resetting the contour or retaining any dialogue text.
        private var original: [Beat]?
        private var offset: Float = 0
        private var width: Float = 1
        private var attack: Point?
        private var release: Point?

        init(style: Style, gain: Float, duration: TimeInterval, beats: [Beat],
             attack: Point? = nil, release: Point? = nil) {
            self.style = style
            self.gain = gain
            self.duration = duration
            self.beats = beats
            self.attack = attack
            self.release = release
        }

        func sample(at phase: Float) -> Point {
            let knots = original ?? beats
            guard let first = knots.first, let last = knots.last else { return Point() }
            let position = offset + unit(phase) * width
            if position < first.phase, let attack {
                return attack.interpolated(to: first.point, phase: position / first.phase)
            }
            if position > last.phase, let release {
                return last.point.interpolated(to: release, phase: (position - last.phase) / (1 - last.phase))
            }
            if position <= first.phase { return first.point }
            if position >= last.phase { return last.point }
            var lo = 0, hi = knots.count - 1
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if knots[mid].phase > position { hi = mid } else { lo = mid }
            }
            let a = knots[lo], b = knots[hi]
            let t = (position - a.phase) / max(0.000001, b.phase - a.phase)
            return a.point.interpolated(to: b.point, phase: t)
        }

        /// Keep a split word's residual audible, but apply its pause only to
        /// the run that owns its end. Source offsets stay in the full phrase.
        func slice(from lower: Float, to upper: Float) -> Self {
            let a = unit(lower), b = unit(upper)
            if a == 0 && b == 1 { return self }
            guard b > a else { return Self(style: style, gain: gain, duration: 0, beats: []) }
            var local = [Beat]()
            var prior: Float = 0
            for beat in beats {
                if prior >= b { break }
                defer { prior = beat.endPhase }
                guard beat.endPhase > a else { continue }
                let center = min(b, max(a, beat.phase))
                local.append(Beat(start: beat.start, end: beat.end, phase: (center - a) / (b - a),
                                  endPhase: (min(beat.endPhase, b) - a) / (b - a),
                                  pause: beat.endPhase <= b ? beat.pause : 0,
                                  point: center == beat.phase ? beat.point : sample(at: center)))
            }
            var sliced = Self(style: style, gain: gain, duration: duration * Double(b - a),
                              beats: local, attack: attack, release: release)
            sliced.original = original ?? beats
            sliced.offset = offset + width * a
            sliced.width = width * (b - a)
            return sliced
        }
    }

    private static func unit(_ x: Float) -> Float { x.isFinite ? min(1, max(0, x)) : 0 }
    private static func signed(_ x: Float) -> Float { x.isFinite ? min(1, max(-1, x)) : 0 }

    let style: Style
    let affect: SIMD4<Float>
    let companionWarmth: Float
    let softness: Float
    let hesitation: Float
    let sharpness: Float
    let bounce: Float
    let brilliance: Float
    let intensity: Float
    let intimacy: Float
    let surprise: Float
    let poise: Float
    /// Doses for the model's own feeling axes, below the level where the
    /// checkpoint's calibration reports the speaker drifting (4 happy and
    /// angry, 6 sad and calm, 3 confused). A dose under 1 is inaudible.
    let feeling: [String: Float]
    private let drive: Float

    /// Scores are separate evidence channels, not presets. For instance
    /// playfulness can be outgoing, restrained or intimate depending on
    /// rapport and interaction. No words in the reply select a style.
    init?(context: SpeechContext, dna: VoiceDNA, intent: SpeechContext.Intent, restrainedDelivery: Bool,
          base: Engine.Style, amount: Float, relationship: Float, ending: Engine.Ending) {
        guard context.avatar else { return nil }
        let input = context.vocal ?? Input()
        let trust = Self.unit(input.confidence)
        let salience = Self.unit(input.salience)
        let attention = Self.unit(input.interaction) * (input.direct ? 1 : 0.55)
        let strength = Self.unit(amount * (0.86 + 0.14 * salience) + attention * 0.08)
        let valence = Self.signed(input.valence) * trust
        let activation = Self.signed(input.arousal) * trust
        let motion = input.style?.lowercased() ?? ""
        let semantic = input.intent?.lowercased() ?? ""
        let cue = (input.emotion ?? context.emotion ?? base.rawValue).lowercased()
        let felt = Self.felt(input)
        let careful = restrainedDelivery || intent == .reading || intent == .explanation || intent == .reassurance ||
            ["explanation", "support", "reassurance", "boundary"].contains(semantic) || (semantic == "denial" && !felt)
        let personal = careful ? 0 : Self.unit(input.affection) * relationship * trust
        let restrained = motion == "reserved" || dna.tone == "precise"
        let lively = motion == "lively" || dna.tone == "playful"
        var score = [Style: Float]()
        score[.neutral] = 0.28
        score[.gentle] = 0.11 + 0.13 * relationship
        if motion == "graceful" || ["warm", "calm"].contains(dna.tone) { score[.gentle, default: 0] += 0.21 }
        if motion == "shy" { score[.bashful] = 0.24 + attention * 0.18 + personal * 0.25 }
        if motion == "confident" { score[.proud] = 0.14 + max(0, valence) * 0.24 }
        if lively { score[.playful] = 0.32 + 0.11 * attention }
        if restrained { score[.cool] = 0.36 }
        if dna.tone == "direct" { score[.serious] = 0.31 }
        if ending == .emphatic { score[.excited] = 0.12 + 0.23 * max(0, activation) }
        if intent == .celebration { score[.excited, default: 0] += 0.55 }
        if intent == .reassurance || semantic == "support" { score[.gentle, default: 0] += 1.25 }
        if careful && intent != .reassurance { score[.serious, default: 0] += 0.64 }
        if ["thinking", "explanation", "boundary"].contains(semantic) || (semantic == "denial" && !felt) { score[.serious, default: 0] += 0.48 }
        if ["joke", "tease", "teasing", "playful", "flirting"].contains(semantic) {
            score[.playful, default: 0] += 0.54 * trust
            if personal > 0.32 { score[.flirting] = (0.57 + 0.96 * personal) * trust }
        }
        if semantic == "celebration" { score[.excited, default: 0] += 0.42 * trust }
        if !careful {
            score[.intimate, default: 0] += personal * (0.50 + 0.28 * attention)
            score[.sweet, default: 0] += personal * (0.33 + 0.23 * max(0, valence))
        }
        // A categorical observation contributes to several axes. Continuous
        // evidence and the character's own disposition can outweigh it.
        // A feeling the character names herself is evidence enough. Models often leave out how sure they are, and then
        // every line used to fall back to the resting voice.
        let named = !["", "calm", "neutral"].contains(cue)
        if named { score[.neutral] = 0.12 }
        let evidence = max(named ? 0.7 : 0, trust) * (0.43 + 0.39 * strength + 0.18 * salience)
        func add(_ style: Style, _ weight: Float = 1) { score[style, default: 0] += weight * evidence }
        switch cue {
        case "warm", "calm", "tender", "gentle", "relaxation", "whisper", "whispering": add(.gentle)
        case "fondness", "affectionate", "intimate", "heartbeat", "sweet":
            add(.gentle, 0.44)
            if !careful {
                add(.sweet, cue == "sweet" ? 1.1 : 0.70)
                add(.intimate, relationship * (cue == "intimate" ? 1.5 : 0.92))
                if cue == "heartbeat" { add(.bashful, 0.64) }
            }
        case "shy", "bashful", "embarrassment", "nervousness": add(.bashful); add(.gentle, 0.22)
        case "playful", "amused", "teasing", "flirting", "joke":
            add(.playful, 0.94)
            if personal > 0.25 { add(.flirting, 0.67 + personal + 0.28 * attention) }
        case "serious", "thinking", "confused", "confusion": add(.serious)
        case "cool", "fatigue", "tired", "resignation": add(.cool)
        case "pride", "proud": add(.proud); add(.excited, 0.23)
        case "anger", "angry", "displeasure", "dissatisfied", "displeased", "jealousy":
            add(.displeased); add(.serious, 0.32)
        case "hurt", "sad", "sadness": add(.hurt); add(.gentle, 0.2)
        case "surprise", "surprised": add(.surprised)
        case "excited", "excitement", "happy", "joy": add(.excited, 0.81); add(.playful, 0.42)
        case "curious": add(.playful, 0.72); add(.surprised, 0.4)
        case "concerned": add(.gentle, 1.1); add(.hurt, 0.5)
        default: break
        }
        let positive = max(0, valence), negative = max(0, -valence)
        score[.excited, default: 0] += positive * max(0, activation) * 0.58
        score[.hurt, default: 0] += negative * max(0.2, -activation) * 0.77
        score[.displeased, default: 0] += negative * max(0.2, activation) * 0.81
        if careful {
            for s in [Style.playful, .excited, .surprised, .bashful] { score[s, default: 0] *= 0.36 }
        }
        if restrainedDelivery {
            score = [.serious: 0.7, .cool: restrained ? 0.5 : 0.2]
        }
        // Stable tie-breaking, including across streaming retries.
        style = Style.allCases.max { score[$0, default: 0] < score[$1, default: 0] } ?? .neutral
        func level(_ s: Style) -> Float { Self.unit(score[s, default: 0]) * strength }
        // Keep sensitive, negative and quoted deliveries out of the playful register.
        let sober = [Style.serious, .cool, .hurt, .displeased].contains(style)
        companionWarmth = dna.pair == 0 && !careful && !sober ? 0.36 + 0.64 * strength : 0
        intensity = strength
        intimacy = Self.unit(level(.intimate) + 0.5 * level(.flirting))
        hesitation = Self.unit(level(.bashful) + 0.22 * level(.hurt))
        surprise = level(.surprised)
        sharpness = Self.unit(level(.displeased) * (1 + max(0, activation) * 0.4) + 0.16 * level(.serious))
        bounce = Self.unit(level(.playful) + 0.58 * level(.excited) + 0.44 * level(.flirting))
        poise = Self.unit(level(.proud) + 0.48 * level(.serious) + 0.37 * level(.cool))
        softness = Self.unit(0.66 * level(.gentle) + 0.58 * level(.sweet) + 0.74 * intimacy
                             + 0.57 * hesitation + 0.51 * level(.hurt) - 0.31 * sharpness)
        brilliance = Self.signed(0.51 * level(.sweet) + 0.36 * bounce + 0.49 * surprise
                                + 0.51 * sharpness + 0.21 * intimacy - 0.53 * level(.hurt) - 0.28 * level(.cool))
        func dose(_ amount: Float, _ limit: Float) -> Float { min(limit, max(0, amount)) }
        let bright = max(level(.excited), 0.8 * level(.playful), 0.55 * level(.sweet), 0.6 * level(.proud))
        var feeling = restrainedDelivery ? [:] : [
            "emotions.happy": dose(3.4 * bright, 2),
            "emotions.sad": dose(8 * level(.hurt), 5),
            "emotions.angry": dose(4.8 * level(.displeased), 2.6),
            "emotions.serene": sober || bright > 0.3 ? dose(5 * level(.cool), 3) : dose(3 * level(.gentle), 2.2)]
        if !restrainedDelivery, cue == "confusion" || cue == "confused" { feeling["emotions.confused"] = dose(3.4 * strength, 2) }
        self.feeling = feeling.filter { $0.value > 0.15 }
        drive = restrainedDelivery ? 0 : 0.05 * level(.excited) - 0.07 * level(.hurt) - 0.10 * level(.cool)
        var mood = base.target * (strength * (input.emotion == nil ? 0.78 : 0.34 * trust))
        mood.x += (valence * 0.5 + relationship * 0.06) * strength
        mood.x += softness * 0.44 + bounce * 0.41 - sharpness * 0.80 - level(.hurt) * 0.98
        mood.y += 0.39 * activation * strength + 0.44 * bounce + 0.47 * sharpness + 0.63 * surprise
        mood.y -= 0.39 * softness + 0.27 * hesitation + 0.32 * level(.cool) + 0.25 * level(.hurt)
        mood.z += poise * 0.56 + sharpness * 0.57 - hesitation * 0.76 - level(.hurt) * 0.49
        mood.w += surprise * 0.75 + bounce * 0.48 + level(.sweet) * 0.37 - sharpness * 0.29 - level(.hurt) * 0.33
        affect = restrainedDelivery ? SIMD4(0, -strength * 0.12, poise * 0.3, 0) :
            SIMD4(Self.signed(mood.x), Self.signed(mood.y), Self.signed(mood.z), Self.signed(mood.w))
    }
}

extension ContextualVocalExpressionPlanner {
    /// Quotation is a structural boundary. Even an enthusiastic persona should
    /// not deliver a citation or a professional explanation as an endearment.
    /// A refusal someone means is not a statement being read out.
    private static func felt(_ input: Input) -> Bool {
        ["anger", "displeasure", "jealousy", "hurt", "sadness", "playful"].contains(input.emotion?.lowercased() ?? "")
    }

    static func restrained(_ text: String, context: SpeechContext, intent: SpeechContext.Intent) -> Bool {
        guard context.avatar else { return false }
        if [.reading, .preview, .explanation].contains(intent) { return true }
        let purpose = context.vocal?.intent?.lowercased() ?? ""
        if ["reading", "preview", "explanation", "professional", "quotation", "boundary"].contains(purpose) { return true }
        if purpose == "denial", !(context.vocal.map(felt) ?? false) { return true }
        return text.contains { "「『“«\"".contains($0) }
    }

    var tempoAdjustment: Float { drive + 0.032 * sharpness - 0.063 * hesitation - 0.026 * intimacy - 0.022 * poise }
    var gapMultiplier: Float { 1 + 0.62 * hesitation + 0.20 * softness - 0.26 * sharpness - 0.11 * bounce }
    var gain: Float {
        let power = 1 + 0.079 * sharpness + 0.046 * bounce + 0.036 * surprise
        return min(1.1, max(0.85, power - 0.096 * softness - 0.053 * hesitation))
    }

    struct Word {
        let start: Int
        let end: Int
        let duration: Double
        let pause: Double
        let point: Point
    }

    /// One gesture per meaningful accent. Attack, suspension and release share
    /// the exact scalar boundaries used by the provider's native controls.
    func word(_ text: Substring, start: Int, end: Int, index: Int, count: Int, accent: Float,
              ending: Engine.Ending, terminal: Bool, rate: Float, breath: Float, pause: TimeInterval) -> Word {
        let first = index == 0, last = index == count - 1
        let position = count > 1 ? Float(index) / Float(count - 1) : 0.55
        let attack = (1 - position) * (1 - position)
        let release = position * position
        let arch = 4 * position * (1 - position)
        let emphasis = Self.unit(accent + attack * (0.35 * surprise + 0.26 * sharpness) + 0.12 * arch * poise)
        let ease = 0.45 * softness + 0.41 * hesitation
        let lift = brilliance * (0.18 + arch * 0.28) + attack * surprise * 0.69
        let tail = (ending == .rising ? 0.23 : -0.13) * release * intensity
        let finish = terminal ? release * companionWarmth : 0
        let turnUp: Float = style == .sweet ? 0.29 : style == .playful ? 0.15 : style == .flirting ? 0.19 : 0
        let melody = turnUp * finish + lift + bounce * (0.46 * arch - 0.12 * attack) + tail + 0.28 * emphasis
        let color = brilliance * (0.72 + 0.28 * arch) + 0.22 * emphasis - 0.24 * ease * release
        var gain = 1 + emphasis * 0.11 + attack * (0.06 * sharpness + 0.045 * surprise)
        gain -= release * (0.086 * softness + 0.032 * intensity) + 0.063 * attack * hesitation
        var tempo = 1 + attack * (0.056 * bounce + 0.057 * sharpness - 0.082 * hesitation)
        tempo += arch * (0.075 * bounce + 0.052 * surprise) - emphasis * 0.069
        tempo -= release * (0.037 * intensity + 0.074 * ease)
        let linger: Float = style == .bashful ? 0.086 : style == .flirting ? 0.068 : 0.032
        tempo -= finish * linger
        gain -= finish * (0.038 + 0.024 * hesitation)
        let air = finish * (0.09 + intimacy * 0.12) + breath + 0.27 * release * softness + 0.18 * attack * hesitation - 0.16 * emphasis
        let point = Point(gain: min(1.14, max(0.82, gain)), tempo: min(1.12, max(0.88, tempo)),
                          breath: Self.unit(air), brightness: Self.signed(color), emphasis: emphasis,
                          lift: Self.signed(melody - sharpness * release * 0.26))
        var gap: Double = 0
        if terminal { gap = pause }
        else if last {
            switch ending {
            case .continuing: gap = 0.105
            case .suspended: gap = 0.245
            case .rising, .falling, .emphatic: gap = 0.17
            case .level: break
            }
            gap = min(0.44, gap * Double(gapMultiplier / rate))
        } else if first && start == 0 && count >= 3 && hesitation > 0.18 {
            gap = 0.052 + Double(hesitation) * 0.125
        }
        // The estimate only schedules local controls. Renderers replace it
        // with actual sample and phoneme durations when those are available.
        let length = Double(text.count)
        let syllabic = text.first.map { $0.isHan || $0.isKana || $0.isHangul || $0.isNumber } ?? false
        let seconds = syllabic ? 0.215 * length : 0.127 + 0.044 * min(18, length)
        return Word(start: start, end: end, duration: seconds / Double(rate * point.tempo), pause: gap, point: point)
    }

    func timeline(_ words: [Word]) -> Timeline? {
        let time = words.reduce(0) { $0 + $1.duration }
        guard time.isFinite, time > 0 else { return nil }
        var cursor: Double = 0
        let beats = words.map { word in
            let center = cursor + word.duration * 0.5
            cursor += word.duration
            return Beat(start: word.start, end: word.end, phase: Float(center / time), endPhase: Float(cursor / time),
                        pause: word.pause, point: word.point)
        }
        // A single-word reply also has an onset and a release. Keep these
        // inside the voiced interval rather than adding synthetic breaths.
        guard var onset = beats.first?.point, var tail = beats.last?.point else { return nil }
        onset.gain = max(0.82, onset.gain - 0.034 * softness - 0.042 * hesitation)
        onset.emphasis *= 0.45
        onset.lift = Self.signed(onset.lift - 0.14 * hesitation + 0.10 * surprise)
        tail.gain = max(0.82, tail.gain - 0.041 * intensity - 0.052 * softness)
        tail.emphasis *= 0.27
        tail.breath = Self.unit(tail.breath + 0.16 * softness)
        tail.brightness = Self.signed(tail.brightness - 0.18 * softness - 0.11 * sharpness)
        return Timeline(style: style, gain: gain, duration: time, beats: beats, attack: onset, release: tail)
    }
}
