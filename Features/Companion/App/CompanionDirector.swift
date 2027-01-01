import Foundation
import simd

/// The feedback loop observes the most recent *posed* skeleton, including IK.
/// Compare candidate entry poses in body units so a change of rig doesn't
/// require a second set of motion clips.
struct MotionFeedback {
    var hands = SIMD2<Float>.zero  // wrist height relative to hips in torso units
    var load: Float = 0
    var facing: Float = 0
    var contact = SIMD2<Float>(repeating: 1)

    mutating func observe(_ bones: [simd_float4x4], index: [String:Int], rest: [SIMD3<Float>], feet: SIMD2<Float>) {
        func point(_ name: String) -> SIMD3<Float>? {
            guard let i = index[name] else { return nil }
            let p = bones[i] * SIMD4(rest[i], 1)
            return SIMD3(p.x,p.y,p.z)
        }
        guard let hips = point("Hip"), let head = point("Head") else { return }
        contact = feet
        let height = max(0.2, length(head-hips))
        for (i,name) in ["L_Hand","R_Hand"].enumerated() {
            hands[i] = ((point(name) ?? hips).y - hips.y) / height
        }
        if let l = point("L_Foot"), let r = point("R_Foot") {
            let axis = l-r
            load = min(1,max(-1,2 * dot(hips-(l+r)*0.5,axis) / max(0.012,length_squared(axis))))
        }
        if let h = index["Head"] { facing = bones[h].columns.2.x }
    }

    func cost(_ a: MotionAction, side: Float) -> Float {
        switch a.region {
        case .hands:
            let target: Float
            switch a {
            case .wave,.fingerHeart,.tuckHair,.forehead,.coverMouth,.brushBangs,.chinRest,.victory: target = 0.86
            case .behindBack,.handsHips,.adjustOutfit,.fingerTap: target = 0.13
            default: target = 0.52
            }
            return abs(hands[side > 0 ? 0 : 1] - target)
        case .legs:
            let planted = side > 0 ? contact.y : contact.x
            return abs(load + 0.4 * side) * 0.52 + 1 - planted
        case .head,.gaze: return abs(facing - 0.25 * side)
        default: return 0
        }
    }
}

/// Each track recovers in its own time. A look does not spend a future
/// acknowledgement, and changing phase cannot replenish a tired arm.
struct AdaptiveMotionActivityController {
    enum Layer { case micro, response, performance, dialogue, listener, body, explicit }
    private var recovery: [Layer: Float] = [:]
    private var recentEffort: Float = 0
    private var interaction: Float = 0
    private(set) var drive: Float = 0.5
    private(set) var tempo: Float = 1

    mutating func advance(_ dt: Float, phase: String, context c: MotionContext,
                          arousal: Float, valence: Float, contact: Bool) {
        recentEffort *= exp(-dt / 6)
        interaction = contact ? 1 : interaction * exp(-dt / 2.2)
        let engagement: Float = phase == "speaking" ? 0.10 : phase == "listening" ? 0.04 : 0
        let target = 0.50 * c.style.energy + 0.34 * arousal + 0.09 * valence + engagement
        let social = 0.13 * interaction + 0.05 * min(1, max(0, c.rapport))
        let demand = min(1, max(0.12, target + social - 0.16 * recentEffort))
        drive += (demand - drive) * (1 - exp(-dt * 3))
        let cadence = c.tempo.isFinite && c.tempo > 0 ? min(1, c.tempo / 7) : 0.5
        tempo = c.style.tempo * (0.85 + 0.20 * drive + 0.12 * cadence)
        for layer in recovery.keys {
            let rate: Float = layer == .body ? 0.62 + drive * 0.85 : 0.68 + drive * 0.74
            recovery[layer, default: 0] = max(0, recovery[layer, default: 0] - dt * rate)
        }
    }

    /// Let idle exposure accrue during recovery instead of waiting out a
    /// second quiet period after a posture has already been held.
    func readiness(_ layer: Layer) -> Float { 1 / (1 + 0.78 * recovery[layer, default: 0]) }

    func amplitude(_ action: MotionAction, layer: Layer) -> Float {
        if layer == .explicit { return 1 }
        if action == .turnStep { return 0.48 + 0.31 * drive }
        if action.fullReach || action == .wink { return 1 }
        switch action.region {
        case .gaze: return action == .eyeContact ? 0.65 : 0.26 + drive * 0.24
        case .face: return 0.39 + 0.36 * drive
        case .head: return (layer == .micro ? 0.22 : 0.31) + drive * 0.29
        case .hands: return 0.53 + 0.35 * drive
        case .torso: return 0.32 + 0.35 * drive
        case .legs: return 0.29 + 0.31 * drive
        }
    }

    mutating func admit(_ action: MotionAction, layer: Layer, duration: Float, variation: Float) {
        let large = action.region == .hands || action.region == .legs || action.region == .torso
        let effort: Float = large ? (action.fullReach || action.expansive ? 1 : 0.66) : 0.18
        recentEffort = min(2, recentEffort + effort)
        func wait(_ layer: Layer, _ seconds: Float) {
            recovery[layer] = max(recovery[layer] ?? 0, seconds)
        }
        switch layer {
        case .micro: wait(.micro, duration + 1.0 + 1.7 * variation)
        case .response: wait(.response, duration + 1.6 + 1.9 * variation)
        case .body, .performance, .dialogue, .listener, .explicit: break
        }
        if large {
            wait(.body, duration + 2.1 + 2.8 * variation + 2.4 * effort)
        }
        if action.region == .head || large { wait(.micro, duration + 1.5 + variation) }
    }
}

/// Presence is evaluated continuously by YunaMotion. Here, finite gestures
/// compete only for the anatomy they use. Explicit actions own their region.
struct MotionDirector {
    private typealias Layer = AdaptiveMotionActivityController.Layer
    private struct Track {
        var action: MotionAction
        var side: Float
        var gain: Float
        var length: Float
        var layer: Layer
        var age: Float = 0
        var release: Float?
        var affectionate = false
        var progress: Float { max(0, min(1, age / length)) }
        var expired: Bool { progress >= 1 || (release ?? 0) >= 1 }
        var stroke: MotionStroke {
            let envelope = MotionStroke.envelope(progress)
            return MotionStroke(action: action, progress: progress,
                                weight: gain * envelope * (1-CompanionArrival.ease(release ?? 0)), side: side,
                                settleSupport: layer == .body && (action == .shiftWeight || action == .alternate))
        }
        mutating func fade() {
            // Reversing a planted pivot would twist the support ankle.
            if action != .spin && release == nil { release = 0 }
        }
    }

    private var active: [Track] = []
    private var autonomy = AutonomousBehaviorScheduler()
    private var activity = AdaptiveMotionActivityController()
    private var seed: UInt64
    private var clock: Float = 0
    private var phase = ""
    private var revision = 0
    private var listenerRevision = 0
    private var sentenceRevision = 0
    private var phraseRevision = 0
    private var contactRevision = 0
    private var lastContact: Float = -.infinity
    private var baseline: Float = 0
    private(set) var valence: Float = 0
    private(set) var arousal: Float = 0.35
    var feedback = MotionFeedback()
    private(set) var diagnostics = MotionDecisionDiagnostics()

    init(seed: UInt64 = UInt64.random(in: 1 ... UInt64.max)) {
        self.seed = max(seed,1)
    }

    private mutating func random() -> Float { Self.draw(&seed) }

    private static func draw(_ seed: inout UInt64) -> Float {
        seed ^= seed << 13
        seed ^= seed >> 7
        seed ^= seed << 17
        return Float(seed >> 40) / 16_777_216
    }

    private func conflicts(_ a: MotionAction, _ b: MotionAction) -> Bool {
        let physical: Set<MotionRegion> = [.torso,.hands,.legs]
        return a.region == b.region || (physical.contains(a.region) && physical.contains(b.region)) ||
            (a.region == .head && b.fullReach) ||
            (b.region == .head && a.fullReach)
    }

    private func rejection(_ a: MotionAction, layer: Layer, context c: MotionContext) -> String? {
        if a.intimate && !c.receptive { return "consent" }
        if c.selecting { return "selection" }
        if layer == .explicit { return nil }
        if active.contains(where: { $0.layer == .explicit && $0.release == nil && conflicts(a,$0.action) }) {
            return "explicit"
        }
        guard let entry = AutonomousBehaviorScheduler.catalog[a] else { return "unavailable" }
        if c.span < entry.minimumSpan { return "framing" }
        if a.region == .gaze && c.gaze != nil { return "trackedGaze" }
        if a.region == .legs && feedback.contact.min() < 0.95 { return "footInFlight" }
        if layer == .response {
            if activity.readiness(layer) < 1 || autonomy.elapsed(since:a,now:clock) < a.cooldown { return "recovering" }
        }
        if layer == .dialogue {
            guard entry.contexts.contains(.speaking) else { return "context" }
            if entry.family == .celebration && c.phrase != .celebration &&
               c.performing != .excitement && c.performing != .joy { return "context" }
        }
        if (layer == .response || layer == .listener || layer == .performance) &&
            !entry.contexts.contains(.response) { return "context" }
        return nil
    }

    @discardableResult
    private mutating func schedule(_ a: MotionAction, layer: Layer, context c: MotionContext,
                                   delay: Float = 0, audition: Bool = false, paired: Bool = false) -> Bool {
        if paired && a == .eyeContact {
            guard c.receptive else { return false }
        } else if rejection(a,layer:layer,context:c) != nil { return false }
        let explicit = layer == .explicit
        let body = [.torso,.hands,.legs].contains(a.region)
        if active.contains(where: { $0.action == .spin && a.region == .legs }) { return false }
        if !explicit {
            // A real reaction can displace an incidental look or posture.
            // Check the whole composition before releasing anything. A foot
            // already in flight always gets to finish planting.
            var yielding: [Int] = []
            for i in active.indices where active[i].release == nil {
                let t = active[i]
                guard conflicts(a,t.action) || (layer == .performance && t.layer == .performance) else { continue }
                // Never interrupt or stack a new body/hand gesture before the
                // current gesture finishes its stroke and natural recovery.
                if body && [.hands, .torso, .legs].contains(t.action.region) && t.progress < 0.90 {
                    return false
                }
                guard layer == .response || layer == .performance || layer == .dialogue || layer == .listener,
                      t.layer == .micro || t.layer == .body || t.layer == .performance,
                      t.action.region != .legs else { return false }
                yielding.append(i)
            }
            for i in yielding { active[i].fade() }
        } else {
            if !audition && active.contains(where: { $0.layer == .explicit && $0.action == a && $0.release == nil }) {
                return false
            }
            active.removeAll { $0.action.region == a.region && $0.release != nil }
            for i in active.indices {
                let t = active[i]
                if t.action.region == a.region || (t.layer != .explicit && (body || t.action.fullReach)) {
                    active[i].fade()
                }
            }
        }
        let side: Float = (audition || feedback.cost(a,side:1) + (random()-0.5)*0.46 < feedback.cost(a,side:-1) ? 1 : -1)
        if a == .lookBack && !active.contains(where: { $0.action.region == .legs && $0.release == nil }) {
            if schedule(.turn,layer:layer,context:c,delay:delay,audition:audition) {
                active[active.count-1].side = side
            }
        }
        let pace: Float
        if audition || (explicit && a.region == .legs) { pace = 1 }
        else {
            let tempo = activity.tempo * (0.93 + random()*0.14)
            pace = max(0.68, min(a.fullReach ? 0.90 : 1.18, tempo))
        }
        let adjustment = layer == .body && (a == .shiftWeight || a == .alternate)
        let duration = a.seconds / pace * (adjustment ? 1.35 - activity.drive * 0.25 : 1)
        let scale = activity.amplitude(a,layer:layer)
        active.append(Track(action:a, side:side, gain:scale, length:duration, layer:layer,
                            age: -delay, affectionate:paired || a.intimate))
        if body { modelRevision &+= 1 }
        if !audition {
            activity.admit(a,layer:layer,duration:duration+delay,variation:random())
            diagnostics.scheduled(a)
        }
        autonomy.remember(a,now:clock)
        return true
    }

    @discardableResult
    private mutating func select(_ options: [MotionAction], _ c: MotionContext, layer: Layer,
                                 source: ConversationMotionScore.Source, strength: Float,
                                 emphasis: Float = 0, delay: Float = 0) -> Bool {
        let occupied = active.contains { $0.release == nil && $0.progress < 0.82 }
        let evaluator = ConversationMotionScore(source:source, context:c, drive:activity.drive,
            gap:clock - lastGesture, emphasis:emphasis, strength:strength, occupied:occupied)
        var candidates: [MotionDecision] = []
        for a in options.prefix(12) where !candidates.contains(where: { $0.action == a }) {
            let tier = MotionGestureTier(a)
            let cost = min(feedback.cost(a,side:1),feedback.cost(a,side:-1))
            let repetition = autonomy.repetition(a,now:clock)
            let score = evaluator.value(a,rank:candidates.count,cost:cost,
                repetition:repetition,variation:random())
            var issue = rejection(a,layer:layer,context:c)
            if c.affection == .boundary { issue = "boundary" }
            if a.intimate && (c.affection == .none || clock < affectionAfter) { issue = "consent" }
            if (supporting || c.affection == .support) &&
               [.smile,.wave,.thumbsUp,.laugh,.giggle,.wink,.cheer,.victory].contains(a) { issue = "support" }
            if issue == nil && score < tier.threshold {
                issue = repetition > 0.45 ? "repetition" : occupied ? "inProgress" : "belowThreshold"
            }
            candidates.append(.init(time:clock, phase:phase, action:a, tier:tier, score:score,
                                    threshold:tier.threshold, reason:issue ?? "lowerRank"))
        }
        var scheduled = false
        // A blocked hand never consumes a viable gaze or head alternative.
        for i in candidates.indices.sorted(by: { candidates[$0].score > candidates[$1].score })
        where candidates[i].reason == "lowerRank" {
            let action = candidates[i].action
            if schedule(action,layer:layer,context:c,delay:delay) {
                candidates[i].reason = source.rawValue
                candidates[i].scheduled = true
                if action.intimate { affectionAfter = clock + 24 }
                lastGesture = clock
                exposure = 0
                target = 0.8 + random() * 0.4
                scheduled = true
                break
            }
            candidates[i].reason = "overlap"
        }
        diagnostics.record(candidates)
        return scheduled
    }
    private mutating func affect(_ emotion: String, gain: Float, level: Float, context c: MotionContext, dt: Float) {
        let expressed: SIMD2<Float>
        switch emotion {
        case "excited": expressed = [0.9,1]
        case "amused": expressed = [0.8,0.72]
        case "warm": expressed = [0.66,0.35]
        case "surprised": expressed = [0.1,0.87]
        case "curious": expressed = [0.28,0.54]
        case "sad": expressed = [-0.72,0.14]
        case "concerned": expressed = [-0.4,0.34]
        default: expressed = [0,0.26]
        }
        func signed(_ x: Float) -> Float { x.isFinite ? min(1, max(-1, x)) : 0 }
        let evidence = max(0,signed(c.confidence)) * 0.32
        // The shared actor state already includes the listener and voice
        // evidence. Legacy clips without a coordinator supply the rig channels.
        let targetV = c.affect?.valence ?? (expressed.x * gain * (1-evidence) + signed(c.valence) * evidence)
        let energy = c.affect?.arousal ?? ((0.28 + (expressed.y-0.28)*gain) * (1-evidence) +
                                           (0.5 + signed(c.arousal)*0.5) * evidence)
        // Do not map raw audio amplitude directly into body arousal/drive.
        let targetA = energy
        let alpha = 1-exp(-dt*5)
        valence += (targetV - valence)*alpha
        arousal += (min(1,max(0,targetA)) - arousal)*alpha
    }


    private var pending: [MotionAction] = []
    private var proposedAt: Float = 0
    private var expires: Float = 0
    private var listener: MotionListenerIntent?
    private var listenerUntil: Float = 0
    private var candidate = ""
    private var candidateAge: Float = 0
    private var emphasized = false
    private var accentPeak: Float = 0
    private var accentFloor: Float = 0
    private var affectionAfter: Float = 0
    private var lastGesture: Float = -.infinity
    private var exposure: Float = 0
    private var target: Float = 0.28
    private var supporting = false
    var flowCommand: MotionAction? {
        active.first { track in
            track.age >= 0 && track.release == nil &&
            [.wave, .heart, .blowKiss, .adjustOutfit].contains(track.action)
        }?.action
    }
    private(set) var modelRequested = false
    private(set) var modelRevision = 0
    private(set) var audioWeight: Float = 0

    private mutating func settle(_ next: String, dt: Float, directed: Bool) -> Bool {
        if candidate != next {
            candidate = next
            candidateAge = 0
        }
        candidateAge += dt
        let dwell: Float = directed ? 0.075 : next == "speaking" || next == "listening" ? 0.16 : 0.28
        guard next != phase, candidateAge >= dwell else { return false }
        phase = next
        exposure = 0
        target = 0.24
        return true
    }

    /// Track rising edges even during a phase transition so a sustained level
    /// cannot become an accent merely because admission opened.
    private mutating func accent(_ signal: Float, eligible: Bool) -> Bool {
        guard signal.isFinite else { return false }
        let sample = max(0,min(1,signal))
        if emphasized {
            // A stressed syllable can resolve into quieter voiced speech.
            // Hysteresis detects an edge, never a held meter level.
            accentPeak = max(accentPeak,sample)
            guard sample <= min(accentPeak * 0.72, accentPeak - 0.07) else { return false }
            emphasized = false
            accentFloor = sample
            return false
        }
        accentFloor = min(accentFloor,sample)
        guard sample >= max(0.12, accentFloor + 0.10) else { return false }
        emphasized = true
        accentPeak = sample
        return eligible
    }

    private mutating func autonomous(_ dt: Float, _ c: MotionContext) {
        guard clock - lastContact > 1.4 else { return }
        let mode: AutonomousBehaviorScheduler.Context
        switch phase {
        case "idle", "muted": mode = .idle
        case "listening": mode = .listening
        case "thinking", "connecting", "reconnecting": mode = .thinking
        default: return // Speech decisions are driven by presentation time.
        }
        var state = seed
        let action = autonomy.propose(dt:dt,now:clock,context:mode,input:c,feedback:feedback,activity:activity,
                                      valence:valence,arousal:arousal,occupied:!active.isEmpty,random:{ Self.draw(&state) })
        seed = state
        guard let action else { return }
        let physical = [.torso,.hands,.legs].contains(action.region) || action == .lookBack
        // A quiet adjustment already answers the accumulated listening time.
        // A new clause or accent remains free to supply a different cue.
        if schedule(action, layer:physical ? .body : .micro, context:c, delay:0.06+0.10*random()) {
            exposure = 0
        }
    }

    private mutating func listen(_ c: MotionContext) {
        guard let intent = listener, clock <= listenerUntil else { return }
        listener = nil
        let choices: [MotionAction]
        switch intent {
        case .agreement: choices = [.nod, .smile, .eyeContact]
        case .support: choices = [.leanIn, .tilt, .eyeContact]
        case .question: choices = [.tilt, .raiseBrow, .curiousLook]
        case .celebration: choices = [.smile, .nod, .raiseBrow]
        case .neutral:
            switch c.phrase {
            case .joke: choices = [.smile, .giggle, .tilt]
            case .thinking, .explanation: choices = [.curiousLook, .leanIn, .tilt]
            case .denial: choices = [.raiseBrow, .tilt, .leanBack]
            default: choices = [.eyeContact, .nod, .tilt, .straighten]
            }
        }
        select(choices,c,layer:.listener,source:.listener,strength:0,delay:0.07 + random()*0.11)
    }

    private mutating func speak(_ c: MotionContext, entering: Bool, stressed: Bool,
                                strength: Float, level: Float, emphasis: Float) {
        if entering, c.receptive, c.affection != .none, !supporting, level > 0.1, clock >= affectionAfter {
            let cue: MotionAction = c.affection == .playful ? .wink : .smile
            if schedule(cue,layer:.response,context:c,paired:true) {
                schedule(.eyeContact,layer:.response,context:c,delay:0.04,paired:true)
                affectionAfter = clock + 24
                lastGesture = clock
                pending.removeAll()
                return
            }
        }
        guard !pending.isEmpty else { return }
        // Land on a nearby accent when present. A voiced soft clause still
        // supplies its own opportunity, without waiting for a peak.
        let wait = 0.29 - 0.12 * activity.drive - 0.10 * emphasis
        guard stressed || clock - proposedAt >= wait else { return }
        var options = pending
        if c.span < 0.85 {
            if options.contains(.palmsUp) { options.append(.tilt) }
            if options.contains(.explain) { options.append(.nod) }
        }
        pending.removeAll()
        select(options,c,layer:.dialogue,source:.phrase,strength:strength,emphasis:emphasis)
    }

    /// Accompany an uninterrupted answer or a speaker still being transcribed.
    /// Integrate voiced time, not display frames. A breath pauses the exposure.
    private mutating func accompany(_ c: MotionContext, dt: Float, level: Float, emphasis: Float,
                                    onset: Bool, strength: Float) {
        let speaking = phase == "speaking"
        let voiced = speaking || !c.inference ? max(level, c.beat?.level ?? 0) : c.beat?.level ?? 0
        let breath = min(1,max(0,c.beat?.breath ?? 0))
        let rate: Float = speaking ? 0.17 + activity.drive * 0.22 : 0.15 + activity.drive * 0.14
        let evidence = min(1,max(0,voiced * 20)) * (1 - breath)
        guard evidence > 0 else { return }
        exposure += dt * rate * evidence
        guard pending.isEmpty, listener == nil, onset || exposure >= target else { return }
        let source: ConversationMotionScore.Source = onset ? .accent : .cadence
        if exposure >= target {
            exposure = 0
            target = speaking ? (1.65 + 1.35 * random()) : (0.95 + 0.65 * random())
        }
        let choices: [MotionAction]
        if supporting || c.affection == .support {
            choices = [.tilt, .lookDown, .eyeContact]
        } else if speaking {
            // Audio cadence during speech drives only occasional subtle head/gaze
            // micro-cues, never torso twists, side leans, or weight shifts.
            choices = [.nod, .tilt, .raiseBrow, .glance]
        } else {
            choices = [.nod, .eyeContact, .curiousLook, .raiseBrow, .tilt]
        }
        select(choices,c,layer:speaking ? .dialogue : .listener,source:source,
               strength:strength,emphasis:emphasis * evidence)
    }

    mutating func advance(dt: Float, phase next: String, emotion: String, strength: Float, level: Float,
                          context c: MotionContext, reduced: Bool) -> [MotionStroke] {
        let dt: Float = dt.isFinite ? max(0,min(0.1,dt)) : 0
        clock += dt
        let level = level.isFinite ? min(1,max(0,level)) : 0
        let strength = strength.isFinite ? min(1,max(0,strength)) : 0
        let event = revision != c.revision
        let phraseChanged = phraseRevision != c.phraseRevision
        let heard = listenerRevision != c.listenerRevision
        let directed = phraseChanged || heard || !pending.isEmpty || listener != nil || (event && c.suggested)
        let changed = settle(next,dt:dt,directed:directed)
        // A live microphone meter includes background noise. Only the VAD
        // track supplies listener beats, independent of the raw level meter.
        let raw = next == "listening" && c.inference ? 0 : (level - baseline) * 1.6
        let signal = c.beat?.emphasis ?? raw
        let emphasis = signal.isFinite ? max(0,min(1,signal)) : 0
        supporting = emotion == "sad" || emotion == "concerned"
        baseline += (level - baseline)*(1-exp(-dt*5))
        affect(emotion,gain:strength,level:level,context:c,dt:dt)
        activity.advance(dt,phase:next,context:c,arousal:arousal,valence:valence,
                         contact:contactRevision != c.contactRevision)
        var audition = false
        #if DEBUG
        audition = c.audition
        #endif
        // Arrival already transfers support. Do not bank another first
        // posture or queue a large gesture underneath the attention shift.
        let arriving = c.arrival?.engaged == true && next == "idle"
        if arriving { autonomy.observedSupportTransfer() }
        let automatic = !reduced && !audition && !c.selecting && !arriving
        if !automatic || changed { autonomy.suspend() }
        let canDecide = automatic && next == phase && dt > 0
        let onset = accent(signal, eligible: canDecide && (phase == "speaking" || phase == "listening"))
        if !audition { diagnostics.advance(dt) }
        let allowed = c.receptive && emotion != "sad" && emotion != "concerned"
        if !allowed {
            for i in active.indices where active[i].affectionate { active[i].fade() }
        }
        if event || !automatic || next != "speaking" || clock > expires ||
            sentenceRevision != c.sentenceRevision {
            pending.removeAll()
        }
        if automatic, next == "speaking", phraseChanged, let phrase = c.phrase {
            // onChunk can deliver a model suggestion just before the first
            // audible sample. Preserve its priority for that clause alone.
            let model = c.suggested && !c.reaction && pending == c.requested ? pending : []
            pending = model + phrase.suggestions.filter { !model.contains($0) }
            proposedAt = clock
            expires = clock + 1.25
        }
        let attending = next == "listening" || next == "thinking" || next == "connecting"
        if !automatic || !attending || clock > listenerUntil { listener = nil }
        if automatic && attending && (heard || phraseChanged && c.phrase != nil) {
            listener = c.listenerIntent
            listenerUntil = clock + 1.1
        }
        for i in active.indices {
            active[i].age += dt
            if let release = active[i].release { active[i].release = release + dt / 0.32 }
            let t = active[i]
            let leaving = changed && t.layer != .explicit && !((t.layer == .response || t.layer == .listener) && attending)
            if reduced || c.selecting || leaving || (event && c.requested.isEmpty) { active[i].fade() }
        }
        active.removeAll(where: \.expired)
        revision = c.revision
        listenerRevision = c.listenerRevision
        sentenceRevision = c.sentenceRevision
        phraseRevision = c.phraseRevision
        let newContact = clock - lastContact > 0.55
        if contactRevision != c.contactRevision { lastContact = clock }
        contactRevision = c.contactRevision
        if event && !reduced && !c.selecting {
            if c.reaction && !audition {
                if newContact, let a = c.requested.first, !active.contains(where: { $0.layer == .explicit }),
                   (!a.intimate || allowed), c.affection != .boundary {
                    schedule(a,layer:.response,context:c)
                }
            } else if c.suggested && !audition {
                if next == "speaking" && !c.requested.isEmpty && c.affection != .boundary {
                    pending = c.requested + pending.filter { !c.requested.contains($0) }
                    proposedAt = clock
                    expires = clock + 1.25
                }
            } else {
                var used = Set<MotionRegion>()
                for a in c.requested where !used.contains(a.region) {
                    if a.intimate && !allowed { continue }
                    let delay: Float = audition ? 0 : 0.045*Float(used.count)
                    if schedule(a,layer:.explicit,context:c,delay:delay,audition:audition) { used.insert(a.region) }
                }
            }
        }
        if canDecide {
            let semantic = !pending.isEmpty || listener != nil
            switch phase {
            case "listening", "thinking", "connecting": listen(c)
            case "speaking": speak(c,entering:changed,stressed:onset,strength:strength,level:level,emphasis:emphasis)
            default: break
            }
            if !semantic, let mood = autonomy.emotionalChange(c) {
                select(AutonomousBehaviorScheduler.gestures(for:mood),c,layer:.performance,
                       source:.affect,strength:min(1,max(0,c.performanceStrength)))
            }
            if !semantic && (phase == "speaking" || phase == "listening") {
                accompany(c,dt:dt,level:level,emphasis:emphasis,onset:onset,strength:strength)
            }
            autonomous(dt,c)
        }
        let result = active.compactMap { $0.age < 0 ? nil : $0.stroke }
        modelRequested = !reduced && !c.selecting && active.contains {
            $0.release == nil && $0.age >= 0 && [.torso,.hands,.legs].contains($0.action.region)
        }
        audioWeight = 0
        if audition && !reduced && !c.selecting {
            modelRevision = c.revision
            modelRequested = next == "speaking" || result.contains { $0.action.region != .face && $0.action.region != .gaze }
            audioWeight = 0.52 + 0.35 * c.style.energy
        } else if next == "speaking", phase == next, automatic {
            for stroke in result where stroke.action == .explain || stroke.action == .palmsUp {
                audioWeight = max(audioWeight, (0.45 + 0.36 * activity.drive) * stroke.weight)
            }
        }
        return result
    }
}
