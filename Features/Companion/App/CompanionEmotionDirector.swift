import Foundation

private func unitEmotion(_ v: Float) -> Float { v.isFinite ? min(1, max(0, v)) : 0 }

private extension CompanionEmotionIntent {
    // The local dialogue analysis must corroborate both warmth and its
    // recipient. Neither a model label nor a touch alone grants this route.
    var friendlyHeart: Bool {
        friendlyAffection && !direct && emotion == .joy && unitEmotion(affection) >= 0.5
    }
}

/// Valence and dominance are bipolar. The other channels are unipolar.
/// This state drives the performance even when the renderer is switched off.
struct EmotionState: Sendable {
    var valence: Float = 0
    var arousal: Float = 0.24
    var dominance: Float = 0
    var affection: Float = 0
    var surprise: Float = 0

    init(_ v: Float = 0, _ a: Float = 0.24, _ d: Float = 0, _ f: Float = 0, _ s: Float = 0) {
        valence = v
        arousal = a
        dominance = d
        affection = f
        surprise = s
    }

    fileprivate mutating func approach(_ goal: Self, amount: Float) {
        valence += (goal.valence - valence) * amount
        arousal += (goal.arousal - arousal) * amount
        dominance += (goal.dominance - dominance) * amount
        affection += (goal.affection - affection) * amount
        surprise += (goal.surprise - surprise) * amount
    }

    fileprivate func distance(to other: Self) -> Float {
        let v = valence - other.valence
        let d = dominance - other.dominance
        let a = arousal - other.arousal
        let f = affection - other.affection
        let s = surprise - other.surprise
        return unitEmotion(sqrt(0.45*v*v + 0.36*d*d + 0.64*a*a + 0.74*f*f + 0.8*s*s))
    }
}

struct EmotionToEffectMapper {
    /// Corresponding values act as target poses in affect space, never as
    /// direct instructions to display a symbol or to play a gesture.
    static func signature(_ emotion: CompanionEmotion) -> EmotionState {
        switch emotion {
        case .fondness:      .init(0.85, 0.41, 0.12, 0.94)
        case .heartbeat:     .init(0.90, 0.89, -0.18, 1, 0.42)
        case .shy:           .init(0.51, 0.56, -0.65, 0.65, 0.17)
        case .playful:       .init(0.63, 0.66, 0.3, 0.47, 0.24)
        case .joy:           .init(0.92, 0.67, 0.34, 0.25, 0.17)
        case .excitement:    .init(0.89, 0.99, 0.48, 0.19, 0.44)
        case .pride:         .init(0.76, 0.48, 0.91, 0.09)
        case .anger:         .init(-0.83, 0.94, 0.87)
        case .displeasure:   .init(-0.44, 0.48, 0.4)
        case .jealousy:      .init(-0.36, 0.62, -0.16, 0.55)
        case .hurt:          .init(-0.78, 0.41, -0.74, 0.22)
        case .sadness:       .init(-0.89, 0.14, -0.68)
        case .surprise:      .init(0.12, 0.91, -0.35, 0.02, 1)
        case .confusion:     .init(-0.17, 0.53, -0.38, 0, 0.51)
        case .embarrassment: .init(-0.32, 0.65, -0.79, 0.11, 0.48)
        case .nervousness:   .init(-0.37, 0.85, -0.61, 0, 0.13)
        case .fatigue:       .init(-0.14, 0.03, -0.4)
        case .resignation:   .init(-0.38, 0.21, -0.55)
        case .thinking:      .init(0.03, 0.33, 0.08, 0, 0.11)
        case .relaxation:    .init(0.53, 0.10, 0.22, 0.09)
        }
    }

    static func delivery(_ emotion: String) -> CompanionEmotion? {
        switch emotion {
        case "amused": .playful
        case "excited": .excitement
        case "surprised": .surprise
        case "sad": .sadness
        case "concerned": .hurt
        case "curious": .thinking
        case "warm": .joy
        default: nil
        }
    }

    /// Loudness alone is not anger. A low-dominance complaint stays mild
    /// even when the speaker raises their voice.
    static func visual(_ emotion: CompanionEmotion, target: EmotionState,
                       friendlyHeart: Bool = false) -> CompanionEmotion {
        // A warm, personal reply can use heart geometry while the actual
        // performance stays joyful and retains the current relationship.
        if emotion == .joy && friendlyHeart { return .fondness }
        if emotion == .anger && (target.dominance < 0.49 || target.arousal < 0.67) {
            return .displeasure
        }
        return emotion
    }

    static func target(_ emotion: CompanionEmotion?, strength: Float, context c: MotionContext,
                       affinity: Float) -> EmotionState {
        let confidence = unitEmotion(c.confidence)
        let energy = c.style.energy
        let dominance: Float = c.style == .shy ? -0.19 : c.style == .confident ? 0.23 : 0
        var target = EmotionState(0, 0.13 + 0.18 * energy, dominance)
        if let emotion { target.approach(signature(emotion), amount: strength) }
        // Voice evidence corroborates intent without classifying a listener's
        // frustration as the character's anger.
        let valence = c.valence.isFinite ? max(-1, min(1, c.valence)) : 0
        let arousal = c.arousal.isFinite ? unitEmotion(0.5 + 0.5*c.arousal) : 0.5
        target.valence += (valence - target.valence) * (confidence * 0.14)
        target.arousal += (arousal - target.arousal) * (confidence * 0.19)
        target.arousal = unitEmotion(target.arousal + 0.06 * unitEmotion(c.beat?.emphasis ?? 0))
        if c.receptive {
            target.affection = max(target.affection, unitEmotion(affinity) * (0.77 + 0.23 * unitEmotion(c.rapport)))
        } else {
            target.affection = 0
        }
        return target
    }
}

/// A single local emission. All clocks are in seconds on the presentation
/// timeline. Particle birth, decay and material curves are owned by the recipe.
struct EffectTimeline: Sendable {
    enum Tier: Sendable { case subtle, medium, strong }
    let id: Int
    let emotion: CompanionEmotion
    let intensity: Float
    let duration: Float
    let direct: Bool
    let isPreview: Bool
    fileprivate let friendlyHeart: Bool
    private(set) var age: Float = 0
    private(set) var opacity: Float = 1
    private(set) var brightening: Float = 0
    var seed: UInt32 { UInt32(truncatingIfNeeded: id) &* 2_654_435_761 }
    var tier: Tier { intensity < 0.43 ? .subtle : intensity < 0.76 ? .medium : .strong }
    fileprivate var priority: Float
    private var releaseAge: Float?
    private var fadeLength: Float = 0
    private var brighten = false

    init(id: Int, emotion: CompanionEmotion, intensity: Float, direct: Bool = false,
         isPreview: Bool = false, priority: Float = 1, friendlyHeart: Bool = false) {
        self.id = id
        self.emotion = emotion
        self.intensity = unitEmotion(intensity)
        duration = EffectLibrary.duration(for: emotion)
        self.direct = direct
        self.isPreview = isPreview
        self.friendlyHeart = friendlyHeart
        self.priority = priority
    }

    fileprivate mutating func release(over seconds: Float, brighten: Bool = false) {
        guard releaseAge == nil else { return }
        releaseAge = age
        fadeLength = seconds
        self.brighten = brighten
    }

    fileprivate mutating func advance(_ dt: Float) {
        age += dt
        if let releaseAge {
            let u = unitEmotion((age - releaseAge) / fadeLength)
            opacity = 1 - u*u*(3 - 2*u)
            if brighten { brightening = 1 - opacity }
        }
    }
}

/// A performance record contains no text, user identity or audio. It lives
/// across conversation turns and is independent of the current animation.
struct EmotionEffectPolicy {
    enum Outcome: Equatable {
        case noEffect, missingEmotion, off, reducedMotion, zeroDensity, selecting, boundary, preview, wrongPhase
        case routineSpeech, repeated, context, lowConfidence, lowSalience, weakEmotion, exhaustedBudget
        case belowThreshold(score: Float, required: Float)
        case awaitingSpeech, superseded, expired, cancelled, arbitration, admitted
    }

    enum Decision {
        case noEffect(Outcome)
        case perform(CompanionEmotion, strength: Float, priority: Float)
    }

    private struct Memory {
        let emotion: CompanionEmotion
        let time: Double
        let strength: Float
    }
    private var recent: [Memory] = []
    private var credit: Float = 1.7
    private var time: Double = 0
    private var latched: CompanionEmotion?
    private var settled: Float = 0

    mutating func advance(_ dt: Float, emotion: CompanionEmotion?, strength: Float, style: MotionStyle) {
        time += Double(dt)
        credit = min(1.7, credit + dt / (7.8 - 2.2 * style.energy))
        recent.removeAll { time - $0.time > 48 }
        if emotion == latched && strength > 0.10 {
            settled = 0
        } else {
            settled += dt
            if settled > 0.68 { latched = nil }
        }
    }

    /// Re-evaluate at both proposal and playback. Consent, the selected rig
    /// or the conversational context may change before a stress is heard.
    static func permits(_ kind: CompanionEmotion, context c: MotionContext, friendlyHeart: Bool = false) -> Bool {
        guard !c.selecting, c.affection != .boundary else { return false }
        switch kind {
        case .fondness where friendlyHeart:
            return c.affection != .support && !(c.confidence > 0.65 && c.valence < -0.4)
        case .fondness, .heartbeat, .jealousy: return c.receptive
        case .excitement, .joy, .pride, .playful, .shy, .anger, .displeasure: return c.affection != .support
        default: return true
        }
    }

    /// A meaningful but quiet exchange can have low activation. Test the
    /// current conversational role against the proposed affect independently
    /// of vocal effort. Intimacy still requires an eligible relationship.
    private func fit(_ kind: CompanionEmotion, phrase: MotionPhrase?, context c: MotionContext) -> Float {
        switch (phrase, kind) {
        case (.joke, .playful), (.joke, .embarrassment), (.joke, .shy),
             (.celebration, .joy), (.celebration, .pride), (.celebration, .excitement),
             (.denial, .anger), (.denial, .displeasure), (.denial, .hurt),
             (.question, .confusion), (.question, .surprise), (.thinking, .thinking):
            return 1
        case (_, .fondness), (_, .heartbeat), (_, .jealousy):
            return 0.76 + 0.24 * unitEmotion(c.rapport)
        case (_, .shy), (_, .playful), (_, .joy):
            if [.fond, .bashful, .playful].contains(c.affection) { return 0.9 }
        case (.support, .hurt), (.support, .sadness), (.support, .relaxation): return 0.84
        default: break
        }
        return phrase == .answer || phrase == .agreement ? 0.06 : 0.25
    }

    func decide(_ input: CompanionEmotionIntent, target: EmotionState, state: EmotionState, baseline: EmotionState,
                context c: MotionContext, mode: CompanionEmotionStyle) -> Decision {
        guard !input.noEffect else { return .noEffect(.noEffect) }
        guard let emotion = input.emotion else { return .noEffect(.missingEmotion) }
        let phrase = input.phrase ?? c.phrase
        if !input.direct && (phrase == .greeting || phrase == .explanation) { return .noEffect(.routineSpeech) }
        let kind = EmotionToEffectMapper.visual(emotion, target: target, friendlyHeart: input.friendlyHeart)
        guard kind != latched else { return .noEffect(.repeated) }
        guard Self.permits(kind, context: c, friendlyHeart: input.friendlyHeart) else { return .noEffect(.context) }

        let strength = unitEmotion(input.intensity)
        let confidence = unitEmotion(input.confidence)
        let salience = unitEmotion(input.salience)
        // Loudness cannot rescue an uncertain or incidental observation.
        guard confidence >= 0.40 else { return .noEffect(.lowConfidence) }
        guard salience >= 0.28 else { return .noEffect(.lowSalience) }
        guard strength >= 0.14 else { return .noEffect(.weakEmotion) }
        let relevance = input.direct ? 0.96 : fit(kind, phrase: phrase, context: c)
        let shift = target.distance(to: state)
        let contrast = target.distance(to: baseline)
        let novelty = 0.72 * shift + 0.28 * contrast
        let trust = sqrt(confidence * salience)
        let stress = unitEmotion(c.beat?.emphasis ?? 0)
        let value = 0.46 * trust + 0.13 * strength + 0.17 * relevance + 0.19 * novelty + 0.05 * stress
        let energy = c.style.energy
        var threshold: Float
        switch mode {
        case .off: return .noEffect(.off)
        case .subtle: threshold = 0.50
        case .balanced: threshold = 0.415
        case .expressive: threshold = 0.38
        case .cinematic: threshold = 0.35
        }
        threshold += (0.5 - energy) * 0.06
        if relevance < 0.2 { threshold += 0.12 * (1 - shift) }
        if kind == .thinking || kind == .fatigue || kind == .relaxation {
            threshold += 0.10 * (1 - relevance)
        }

        // A repeated motif recovers more slowly after a strong performance.
        // A different affect pays only for current visual crowding, never
        // the sum of all recent, unrelated performances.
        var fatigue: Float = 0
        for record in recent {
            let elapsed = Float(time - record.time)
            let repeated = kind == record.emotion
            let recovery = repeated ? (2.6 + 5.8 * record.strength) / (0.86 + 0.3 * energy) : 3.8
            let cost: Float = repeated ? 0.88 : 0.14 * (1 - 0.6 * shift)
            fatigue = max(fatigue, cost * exp(-elapsed / recovery))
        }
        guard value >= threshold + fatigue else {
            return .noEffect(.belowThreshold(score: value, required: threshold + fatigue))
        }

        // Scale the display instead of demanding a large emotional spike.
        // A reversal can borrow part of the next accent, then repays it
        // through the same budget. Never debit a proposal that lost arbitration.
        let preferred = 0.72 * strength + 0.18 * salience + 0.10 * novelty
        let available = credit + (shift > 0.62 && value > 0.72 ? 0.32 : 0)
        guard available >= 0.28 else { return .noEffect(.exhaustedBudget) }
        let capacity = sqrt((available - 0.24) / 0.64)
        // Inferred legacy proposals have no explicit arousal or significance
        // estimate from the speaker. Keep that path to a single accent.
        let ceiling: Float = input.allowsLocalEvidence ? 0.42 : 0.13 + 0.95 * trust
        let magnitude = min(preferred, capacity, ceiling)
        return .perform(kind, strength: unitEmotion(magnitude), priority: value)
    }

    mutating func admit(_ event: EffectTimeline) {
        latched = event.emotion
        settled = 0
        credit -= 0.24 + 0.64 * event.intensity * event.intensity
        recent.append(Memory(emotion: event.emotion, time: time, strength: event.intensity))
        if recent.count > 8 { recent.removeFirst() }
    }
}

struct EffectArbitrator {
    private(set) var active: [EffectTimeline] = []

    mutating func advance(_ dt: Float) {
        for i in active.indices {
            active[i].advance(dt)
            if active[i].tier == .subtle, !active[i].isPreview, active[i].age >= 0.48 {
                active[i].release(over: 0.28)
            }
        }
        active.removeAll { $0.age >= $0.duration || $0.opacity <= 0 }
    }

    mutating func interrupt() {
        for i in active.indices where !active[i].isPreview { active[i].release(over: 0.28) }
    }

    mutating func admit(_ event: EffectTimeline) -> Bool {
        // No third overlay. A quiet incoming cue cannot cut off the peak
        // of a high-priority performance just to make room for itself.
        if active.count >= 2 && !event.isPreview {
            guard active[0].opacity < 0.08, event.priority > active[1].priority else { return false }
        }
        if let last = active.last, !event.isPreview {
            if last.emotion == event.emotion || last.isPreview { return false }
            let emphasis = 0.11 + 0.23 * last.intensity
            if last.age < emphasis && event.priority < last.priority + 0.04 { return false }
            if last.tier == .strong && event.tier == .subtle && last.opacity > 0.25 && last.age < last.duration * 0.52 {
                return false
            }
        }
        if active.count >= 2 { active.removeFirst() }
        if !active.isEmpty {
            let previous = active[0].emotion
            let happy = event.emotion == .joy || event.emotion == .excitement
            let heart = previous == .shy || previous == .fondness || previous == .heartbeat
            let fusion = heart && happy
            active[0].release(over: fusion ? 0.83 : 0.28, brighten: fusion)
        }
        active.append(event)
        return true
    }
}

/// One director per performer. Semantic ids survive repeated PCM samples.
/// The face follows the filtered emotion even when nothing is admitted.
struct EmotionEffectDirector {
    /// A bounded diagnostic for the latest semantic event. This holds no
    /// reply text, waveforms, location data, or persistent identity.
    struct Report: Equatable {
        let id: Int
        let emotion: CompanionEmotion?
        let visual: CompanionEmotion?
        let confidence: Float
        let salience: Float
        let silent: Bool
        let direct: Bool
        var outcome: EmotionEffectPolicy.Outcome
    }
    private(set) var report: Report?
    private(set) var state = EmotionState()
    private(set) var expression: CompanionEmotion?
    private(set) var expressionStrength: Float = 0

    private var baseline = EmotionState()
    private(set) var policy = EmotionEffectPolicy()

    /// Re-entering a conversation carries only the recent budget. Do not
    /// restore in-flight emitters, queued utterances, or a previous gaze.
    mutating func resume(_ recent: EmotionEffectPolicy, elapsed: Float, style: MotionStyle) {
        guard elapsed.isFinite, elapsed >= 0, elapsed < 48 else { return }
        policy = recent
        policy.advance(elapsed, emotion: nil, strength: 0, style: style)
    }

    private var arbitrator = EffectArbitrator()
    private var serial = 0
    private var lastID: Int?
    private var pending: EmotionEffectPolicy.Decision?
    private var delay: Float = 0
    private var plannedStress: Float?
    private var proposedClause = 0
    private var heardVoice = false
    private var wasSpeaking = false
    private var previewNext: CompanionEmotion?

    mutating func reset() {
        // Preserve recent performances, the last consumed id and sequence.
        // Resuming a paused portrait must not replay a touch or a sentence.
        pending = nil
        report = nil
        arbitrator = EffectArbitrator()
        previewNext = nil
        state = EmotionState()
        expression = nil
        expressionStrength = 0
        wasSpeaking = false
        heardVoice = false
    }

    private mutating func start(_ emotion: CompanionEmotion, strength: Float, priority: Float,
                                direct: Bool = false, preview: Bool = false, friendlyHeart: Bool = false) {
        serial &+= 1
        let event = EffectTimeline(id: serial, emotion: emotion, intensity: strength,
                                   direct: direct, isPreview: preview, priority: priority, friendlyHeart: friendlyHeart)
        let accepted = arbitrator.admit(event)
        guard !preview else { return }
        report?.outcome = accepted ? .admitted : .arbitration
        if accepted { policy.admit(event) }
    }

    /// The first audible vowel, a later stress or a pause following a
    /// voiced segment are eligible. A stale silent packet never is.
    private mutating func audible(_ beat: SpeechBeat?, articulation: Float,
                                  emotion: CompanionEmotion) -> Bool {
        guard let beat else { return false }
        let voiced = unitEmotion(beat.level) > 0.025
        let pause = heardVoice && unitEmotion(beat.breath) > 0.72
        heardVoice = heardVoice || voiced
        if let plannedStress {
            // A measured future peak takes precedence over a loud initial
            // consonant. A missing packet may shift it to the next vowel.
            guard delay + 0.0001 >= plannedStress else { return false }
            return voiced || (pause && delay >= plannedStress + 0.08)
        }
        if pause { return true }
        guard voiced else { return false }
        let onset = emotion == .anger || emotion == .surprise || emotion == .heartbeat
        return onset || unitEmotion(beat.emphasis) >= 0.28 || unitEmotion(articulation) > 0.31 || delay >= 0.32
    }

    mutating func advance(dt: Float, phase: String, emotion: String, intensity: Float,
                          context c: MotionContext, settings: CompanionEffectsSettings, reduced: Bool,
                          selecting: Bool, intent: CompanionEmotionIntent?, preview: CompanionEmotion? = nil,
                          previewIntensity: Float = 1, transitionTo: CompanionEmotion? = nil,
                          articulation: Float = 0) -> [EffectTimeline] {
        let step = dt.isFinite ? max(0, min(0.1, dt)) : 0
        let speaking = phase == "speaking"
        let changed = intent != nil && intent?.id != lastID
        let selecting = selecting || c.selecting
        let enabled = !reduced && settings.style != .off && settings.density > 0
        if let intent { lastID = intent.id }
        if !enabled {
            arbitrator = EffectArbitrator()
            previewNext = nil
        }

        arbitrator.advance(step)
        if enabled, let preview {
            previewNext = transitionTo
            start(preview, strength: previewIntensity, priority: 1, preview: true)
        } else if let current = arbitrator.active.last, current.isPreview, let next = previewNext,
                  current.age >= 0.42 * current.duration {
            previewNext = nil
            start(next, strength: current.intensity, priority: 1, preview: true)
        }
        let demo = arbitrator.active.last.flatMap { $0.isPreview ? $0 : nil }
        // A caption has an explicit presentation event. Never infer this
        // from quiet audio, a stalled player or the lack of a speech beat.
        let source = intent.flatMap { $0.listeningReaction || $0.direct || speaking || ($0.silent && phase == "idle") ? $0 : nil }
        let confidence = unitEmotion(source?.confidence ?? 0)
        let specific = confidence >= 0.4 ? source?.emotion : nil
        let cue = demo?.emotion ?? specific ?? EmotionToEffectMapper.delivery(emotion)
        let strength: Float
        if let demo {
            strength = demo.intensity
        } else if let source, specific != nil {
            strength = unitEmotion(source.intensity) * (0.68 + 0.32 * confidence)
        } else {
            // The base rig already supplies ordinary speech emotions.
            strength = cue == nil ? 0 : 0.26 * unitEmotion(intensity)
        }
        let target = EmotionToEffectMapper.target(cue, strength: strength, context: c, affinity: source?.affection ?? 0)
        let before = state
        state.approach(target, amount: 1 - exp(-step * (strength > expressionStrength ? 9 : 3.6)))
        baseline.approach(state, amount: 1 - exp(-step / 17))
        expressionStrength += (strength - expressionStrength) * (1 - exp(-step * (strength > expressionStrength ? 14 : 5)))
        // Let the previous gesture release before handing its envelope to
        // ordinary delivery, whose gain stays below the gesture threshold.
        if demo != nil || specific != nil || expressionStrength <= 0.30 {
            expression = cue ?? (expressionStrength > 0.03 ? expression : nil)
        }
        let effective = specific.map {
            EmotionToEffectMapper.visual($0, target: target, friendlyHeart: source?.friendlyHeart == true)
        }
        policy.advance(step, emotion: effective, strength: strength, style: c.style)

        let revoked = arbitrator.active.contains {
            !$0.isPreview && !EmotionEffectPolicy.permits($0.emotion, context: c, friendlyHeart: $0.friendlyHeart)
        }
        if (wasSpeaking && !speaking && phase != "idle") || revoked || selecting {
            arbitrator.interrupt()
        }
        wasSpeaking = speaking
        if changed, let intent {
            report = .init(id: intent.id, emotion: intent.emotion, visual: effective,
                           confidence: unitEmotion(intent.confidence), salience: unitEmotion(intent.salience),
                           silent: intent.silent, direct: intent.direct, outcome: .awaitingSpeech)
        }
        guard enabled, !selecting, demo == nil, c.affection != .boundary, let source else {
            if changed || pending != nil {
                if reduced { report?.outcome = .reducedMotion }
                else if settings.style == .off { report?.outcome = .off }
                else if !enabled { report?.outcome = .zeroDensity }
                else if selecting { report?.outcome = .selecting }
                else if demo != nil { report?.outcome = .preview }
                else if c.affection == .boundary { report?.outcome = .boundary }
                else { report?.outcome = intent == nil ? .cancelled : .wrongPhase }
            }
            pending = nil
            return arbitrator.active
        }

        if changed {
            delay = 0
            proposedClause = c.phraseRevision
            plannedStress = source.accentDelay.flatMap { (0...1.2).contains($0) ? $0 : nil }
            heardVoice = false
            pending = policy.decide(source, target: target, state: before, baseline: baseline,
                                    context: c, mode: settings.style)
            if case let .noEffect(reason) = pending {
                report?.outcome = reason
                pending = nil
            }
            if source.noEffect && (source.emotion == nil || source.emotion == .relaxation) {
                arbitrator.interrupt()
            }
        }
        if case let .perform(kind, value, priority) = pending {
            // Pausing playback or dropping a display frame must not move
            // the accent relative to the voice. Fall back to dt only for
            // providers which do not publish a presentation sample.
            if let elapsed = source.voiceElapsed, elapsed.isFinite, elapsed >= 0 {
                delay = elapsed
            } else if !changed { delay += step }
            let deadline = plannedStress.map { $0 + 0.22 } ?? 0.90
            let superseded = !source.direct && c.phraseRevision != proposedClause &&
                             source.phrase != nil && c.phrase != source.phrase
            if delay > deadline { report?.outcome = .expired }
            else if superseded { report?.outcome = .superseded }
            else if source.noEffect { report?.outcome = .noEffect }
            else if !EmotionEffectPolicy.permits(kind, context: c, friendlyHeart: source.friendlyHeart) {
                report?.outcome = .context
            } else if source.direct || source.silent || audible(c.beat, articulation: articulation, emotion: kind) {
                start(kind, strength: value, priority: priority, direct: source.direct && !source.silent,
                      friendlyHeart: source.friendlyHeart)
            } else { return arbitrator.active }
            pending = nil
        }
        return arbitrator.active
    }
}
