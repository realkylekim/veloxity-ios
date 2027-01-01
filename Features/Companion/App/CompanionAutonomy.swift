import Foundation
import simd

/// Cost follows the size of the performance, not just the joint it uses.
enum MotionGestureTier: String, Sendable, CaseIterable {
    case small, medium, large

    init(_ action: MotionAction) {
        if action.expansive || [.victory, .clap, .heart, .blowKiss, .stomp].contains(action) {
            self = .large
        } else if [.explain, .palmsUp, .thumbsUp].contains(action) {
            self = .small
        } else if [.hands, .torso, .legs].contains(action.region) || [.laugh, .lookBack].contains(action) {
            self = .medium
        } else {
            self = .small
        }
    }

    var threshold: Float {
        switch self {
        case .small: 0.32
        case .medium: 0.51
        case .large: 0.82
        }
    }
}

struct MotionDecision: Sendable {
    let time: Float
    let phase: String
    let action: MotionAction
    let tier: MotionGestureTier
    let score: Float
    let threshold: Float
    var reason: String
    var scheduled = false
}

/// Keep only cue metadata. These are admissions. YunaMotion counts accepted
/// visible strokes separately to expose cancellations and rejected poses.
struct MotionDecisionDiagnostics: Sendable {
    private var time: Float = 0
    private var starts: [(time: Float, tier: MotionGestureTier)] = []
    private(set) var decisions: [MotionDecision] = []
    var observedSeconds: Float { min(60, time) }
    private func rate(_ tier: MotionGestureTier? = nil) -> Float {
        guard observedSeconds > 0 else { return 0 }
        let n = starts.reduce(0) { $0 + (tier == nil || $1.tier == tier ? 1 : 0) }
        return 60 * Float(n) / observedSeconds
    }
    var scheduledPerMinute: Float { rate() }
    var smallPerMinute: Float { rate(.small) }
    var mediumPerMinute: Float { rate(.medium) }
    var largePerMinute: Float { rate(.large) }

    mutating func advance(_ dt: Float) {
        time += dt
        while let first = starts.first, time - first.time >= 60 { starts.removeFirst() }
    }

    mutating func scheduled(_ action: MotionAction) {
        if starts.count == 256 { starts.removeFirst() }
        starts.append((time, MotionGestureTier(action)))
    }

    mutating func record(_ candidates: [MotionDecision]) {
        decisions.append(contentsOf: candidates)
        if decisions.count > 48 { decisions.removeFirst(decisions.count - 48) }
    }
}

/// Presentation-time evidence. A quiet, clearly phrased answer and a strong
/// prosodic accent can each justify a gesture on their own.
struct ConversationMotionScore {
    enum Source: String { case phrase, listener, accent, cadence, affect }
    let source: Source
    let context: MotionContext
    let drive: Float
    let gap: Float
    let emphasis: Float
    let strength: Float
    let occupied: Bool

    func value(_ action: MotionAction, rank: Int, cost: Float, repetition: Float, variation: Float) -> Float {
        let tier = MotionGestureTier(action)
        let fit: Float
        switch source {
        case .phrase, .listener: fit = 0.64 - min(0.23, 0.09 * Float(rank))
        case .affect: fit = 0.29 + 0.47 * strength - 0.045 * Float(rank)
        case .accent: fit = 0.12 + 0.14 * emphasis
        case .cadence: fit = 0.33
        }
        let confidence = context.confidence.isFinite ? max(0, min(1, context.confidence)) : 0
        let preferred = context.style.conversational.contains(action)
        let preference: Float = preferred ? 0.042 : 0
        let style = preference + 0.09 * drive + 0.04 * confidence
        let timing = 0.08 * emphasis + 0.12 * min(1, gap / 4)
        let size: Float
        switch tier {
        case .small: size = 0
        case .medium: size = 0.08 * drive
        case .large: size = 0.35 * (strength - 0.55) + 0.17 * (drive - 0.5)
        }
        // Use the dominant cause of fatigue once. Stacking a layer cooldown,
        // a per-action timer and a recent-history ban used to starve speech.
        let cadence = exp(-gap / (1.96 - drive * 0.85))
        let fatigue = max(0.91 * cadence, 0.80 * repetition)
        let transition = min(1, cost) * 0.12 + (occupied ? 0.15 : 0)
        let variety: Float = source == .cadence || source == .accent ? 0.22 : 0.08
        let total = fit + style + timing + size + (variation - 0.5) * variety - fatigue - transition
        return total.isFinite ? max(0, min(1, total)) : 0
    }
}

/// Selects intents for MotionDirector. It never writes a joint, advances an IK
/// clip or starts a timer. All evidence and timing are on the display clock.
struct AutonomousBehaviorScheduler {
    enum Context: Hashable, Sendable {
        case idle, listening, thinking, speaking, response, explicit
    }
    enum Family: Sendable {
        case focus, survey, expression, acknowledge, posture, balance, steps, pivot
        case grooming, arms, conversation, celebration, intimacy, performance
    }
    struct Entry: Sendable {
        let family: Family
        let contexts: Set<Context>
        let weight: Float
        let minimumSpan: Float
        let settle: Float

        init(_ family: Family, _ contexts: Set<Context>, _ weight: Float = 1,
             span: Float = 0, settle: Float = 0) {
            self.family = family
            self.contexts = contexts.union([.explicit])
            self.weight = weight
            self.minimumSpan = span
            self.settle = settle
        }
    }

    // No default branch: a new authored motion needs an intentional use.
    // A request can always select an entry, subject to relationship/rig checks.
    static let catalog = Dictionary(uniqueKeysWithValues: MotionAction.allCases.map { ($0, entry($0)) })

    private static func entry(_ action: MotionAction) -> Entry {
        switch action {
        case .glance, .eyeContact, .saccade:
            return Entry(.focus,[.idle,.listening,.thinking,.speaking,.response],0.8)
        case .avert, .curiousLook, .tilt:
            return Entry(.focus,[.idle,.listening,.thinking,.speaking,.response],1.2)
        case .lookUp, .turnHead, .cockHead, .peek:
            return Entry(.survey,[.thinking,.speaking,.response],0.8)
        case .lookDown:
            return Entry(.focus,[.idle,.thinking,.speaking,.response])
        case .track, .survey:
            return Entry(.survey,[.thinking,.response],0.72,settle:4)
        case .lookBack:
            // The director pairs a look back with a full-body turn.
            return Entry(.pivot,[.response],0.5,span:1.1,settle:12)
        case .thinkUp: return Entry(.focus,[.thinking,.speaking,.response],3)
        case .nod, .shake: return Entry(.acknowledge,[.speaking,.response])
        case .blink: return Entry(.expression,[.response])
        case .smile: return Entry(.expression,[.idle,.speaking,.response],0.45)
        case .squint, .raiseBrow:
            return Entry(.expression,[.idle,.listening,.thinking,.speaking,.response],0.48)
        case .laugh, .giggle, .frown, .puff, .pout, .surprise, .puzzled, .resigned, .bashful, .haughty:
            return Entry(.expression,[.speaking,.response])
        case .wink, .heart, .fingerHeart, .blowKiss, .shyTurn, .approach, .retreat:
            return Entry(.intimacy,[.speaking,.response],span:action == .wink ? 0 : 0.9)
        case .wave, .beckon, .point, .thumbsUp, .palmsUp, .explain, .shrug:
            return Entry(.conversation,[.speaking,.response],span:0.85)
        case .victory, .clap, .cheer: return Entry(.celebration,[.speaking,.response],span:1.1)
        case .foldArms:
            return Entry(.arms,[.thinking,.speaking,.response],1.1,span:0.9,settle:5)
        case .handsHips, .behindBack, .clasp:
            return Entry(.arms,[.speaking,.response],1.1,span:0.9,settle:5)
        case .chinRest, .fingerTap:
            return Entry(.arms,[.thinking,.speaking,.response],0.65,span:0.85,settle:4)
        case .coverMouth, .forehead:
            return Entry(.expression,[.speaking,.response],span:0.72)
        case .tuckHair, .brushBangs:
            return Entry(.grooming,[.response],1.55,span:0.78,settle:5)
        case .adjustOutfit: return Entry(.grooming,[.response],0.55,span:1.05,settle:8)
        case .straighten, .relax, .sideLean:
            return Entry(.posture,[.idle,.listening,.thinking,.speaking,.response],1.1)
        case .leanIn, .leanBack: return Entry(.posture,[.listening,.thinking,.speaking,.response])
        case .shoulderRoll, .twist: return Entry(.posture,[.response],0.86)
        case .hipTurn: return Entry(.pivot,[.response],1.1,span:0.94)
        case .turn: return Entry(.pivot,[.response],1.1,span:0.94)
        case .shiftWeight, .alternate:
            return Entry(.balance,[.idle,.listening,.thinking,.speaking,.response],1.55)
        case .bendKnees, .heelLift, .toeTap:
            return Entry(.balance,[.response],0.52,span:1.2,settle:8)
        case .singleLeg, .tiptoe, .crossLegs:
            return Entry(.steps,[.response],0.55,span:1.65,settle:10)
        case .stepForward, .stepBack, .sidestep:
            return Entry(.steps,[.response],0.68,span:1.22,settle:9)
        case .turnStep:
            return Entry(.steps,[.response],0.45,span:1.7,settle:14)
        case .pace:
            return Entry(.steps,[.response],0.45,span:1.7,settle:14)
        case .bend, .bow, .stomp, .spin, .squat, .rise, .jump, .dance:
            return Entry(.performance,[.response],span:1.25)
        }
    }

    static let idleActions = MotionAction.allCases.filter { catalog[$0]?.contexts.contains(.idle) == true }

    /// An emotional gesture belongs to a reaction, independent of the
    /// decision to render particles. Return alternatives in a close-up.
    static func gestures(for mood: CompanionEmotion) -> [MotionAction] {
        switch mood {
        case .fondness: [.clasp,.smile,.tilt]
        case .heartbeat: [.coverMouth,.bashful,.avert]
        case .shy: [.tilt,.avert,.bashful]
        case .playful: [.peek,.giggle,.cockHead]
        case .joy: [.smile,.laugh,.clasp]
        case .excitement: [.victory,.cheer,.giggle]
        case .pride: [.handsHips,.haughty,.straighten]
        case .anger: [.foldArms,.handsHips,.frown]
        case .displeasure: [.shake,.pout,.squint]
        case .jealousy: [.foldArms,.avert,.puff]
        case .hurt: [.clasp,.lookDown,.pout]
        case .sadness: [.lookDown,.relax,.frown]
        case .surprise: [.leanBack,.surprise,.raiseBrow]
        case .confusion: [.cockHead,.puzzled,.tilt]
        case .embarrassment: [.coverMouth,.avert,.lookDown]
        case .nervousness: [.fingerTap,.clasp,.glance]
        case .fatigue: [.forehead,.relax,.blink]
        case .resignation: [.shrug,.resigned,.lookDown]
        case .thinking: [.chinRest,.thinkUp,.tilt]
        case .relaxation: [.relax,.shoulderRoll,.eyeContact]
        }
    }

    private var lastPerformance: CompanionEmotion?
    private var lastStrength: Float = 0
    private var background: Int?
    private var sceneChange: Float = 0
    private var previousPose: MotionFeedback?
    private var stillness: Float = 0
    private var phaseTime: Float = 0
    private var context: Context?
    private var hasMovedBody = false
    private var recent: [MotionAction] = []
    private var history: [MotionAction: Float] = [:]
    private var micro = Window()
    private var body = Window()

    func elapsed(since action: MotionAction, now: Float) -> Float {
        now - (history[action] ?? -.infinity)
    }

    /// One continuous history cost. A repeated gesture can still win when
    /// the next clause specifically calls for it. Unrelated regions recover
    /// independently, even while the player remains in the same turn.
    func repetition(_ action: MotionAction, now: Float) -> Float {
        let age = elapsed(since: action, now: now)
        let recency: Float = recent.last == action ? 0.78 : recent.suffix(3).contains(action) ? 0.48 : 0
        let same = max(exp(-age / (action.cooldown * 0.47)), recency * exp(-age / 14))
        guard let last = recent.last, last != action, last.region == action.region else { return same }
        let family: Float = Self.catalog[last]?.family == Self.catalog[action]?.family ? 0.56 : 0.28
        return max(same, family * exp(-elapsed(since: last, now: now) / 3))
    }

    /// A new quiet period must earn its own opportunities, even if both
    /// sides of an utterance are idle. Preserve the action history.
    mutating func observedSupportTransfer() {
        hasMovedBody = true
        body = Window()
        micro = Window()
    }

    mutating func suspend() {
        context = nil
        previousPose = nil
    }

    /// Count exposure to quiet opportunities, not wall time. If a gesture
    /// is infeasible when a window opens, nothing is queued for a future turn.
    private struct Window {
        private var exposure: Float = 0
        private var threshold: Float = 0

        mutating func consider(dt: Float, rate: Float, random: () -> Float) -> Bool {
            if threshold == 0 { threshold = 0.68 + random() * 0.64 }
            exposure += dt * rate
            guard exposure >= threshold else { return false }
            exposure = 0
            threshold = 0
            return true
        }
    }

    mutating func remember(_ action: MotionAction, now: Float) {
        history[action] = now
        recent.append(action)
        if recent.count > 12 { recent.removeFirst() }
        micro = Window()
        if action.region == .legs || action.region == .torso || action.region == .hands {
            hasMovedBody = true
            body = Window()
        }
    }

    mutating func emotionalChange(_ c: MotionContext) -> CompanionEmotion? {
        guard let mood = c.performing else {
            lastPerformance = nil
            lastStrength = 0
            return nil
        }
        // Every change of meaning gets scored, including a quiet expression.
        // A sustained expression can build into a stronger one without
        // retriggering on every frame of the attack and release envelope.
        guard lastPerformance != mood || c.performanceStrength - lastStrength > 0.30 else { return nil }
        lastPerformance = mood
        lastStrength = c.performanceStrength
        return mood
    }

    /// Measure the committed skeleton. In-flight gestures, physical recovery
    /// and actual displacement lower the need for another adjustment.
    private mutating func observe(_ feedback: MotionFeedback, dt: Float, moving: Bool) {
        defer { previousPose = feedback }
        guard let prior = previousPose, dt > 0 else { return }
        let displacement = max(length(feedback.hands - prior.hands),
                               abs(feedback.facing - prior.facing), abs(feedback.load - prior.load) * 0.45)
        let resting = !moving && displacement < dt * 0.13
        stillness = resting ? min(10, stillness + dt) : max(0, stillness - 4 * dt)
    }

    mutating func propose(dt: Float, now: Float, context next: Context, input c: MotionContext,
                          feedback: MotionFeedback, activity: AdaptiveMotionActivityController,
                          valence: Float, arousal: Float, occupied: Bool,
                          random: () -> Float) -> MotionAction? {
        guard dt > 0 else { return nil }
        if context != next {
            context = next
            phaseTime = 0
            stillness = 0
            micro = Window()
            body = Window()
        }
        if let background, background != c.environment { sceneChange = 1 }
        background = c.environment
        sceneChange *= exp(-dt * 0.32)
        phaseTime += dt
        observe(feedback,dt:dt,moving:occupied)

        let drive = activity.drive
        let urgency = min(1, stillness / (5.6 - 2.5 * drive))
        let idle = next == .idle
        let thinking = next == .thinking
        let quiet = idle || next == .listening
        let early = idle && !hasMovedBody && !c.inference
        let bodyDelay: Float = early ? 1.4 : idle ? 2.4 : thinking ? 3.6 : 6.5
        let bodyRate: Float = early ? 0.61 : idle ? 0.32 : thinking ? 0.24 : 0.16
        let opportunity = 0.73 + 0.48 * drive + 0.47 * urgency + 0.28 * sceneChange
        // A settled stance needs very few changes. An actual imbalance,
        // recent contact or shift in mood can make one useful sooner.
        let load = min(1, abs(feedback.load))
        let need = max(sceneChange, max(load * load, c.performanceStrength))
        let rest = (0.045 + 0.065 * drive + 0.11 * need) * (0.72 + 0.28 * urgency)
        // Count only uninterrupted rests. A new focus or a weight shift
        // must settle before quiet time can justify a posture change.
        let quietTime = quiet && !early ? dt * rest * min(1, stillness / 6) : dt
        // A natural look need not postpone a change of support. The new body
        // motion still waits for a free region and a usable starting pose.
        if phaseTime > bodyDelay && !occupied &&
            body.consider(dt:quietTime,rate:bodyRate * opportunity * activity.readiness(.body),random:random) {
            if let action = pick(body:true,context:next,now:now,input:c,feedback:feedback,
                                 valence:valence,arousal:arousal,random:random) {
                return action
            }
        }
        guard !occupied else { return nil }
        let rate: Float = idle ? 0.51 : thinking ? 0.47 : 0.21
        if micro.consider(dt:idle && !early ? dt * (0.085 + 0.052 * drive + 0.14 * sceneChange) : dt,rate:rate * opportunity * activity.readiness(.micro),random:random) {
            return pick(body:false,context:next,now:now,input:c,feedback:feedback,
                        valence:valence,arousal:arousal,random:random)
        }
        return nil
    }

    private func pick(body: Bool, context: Context, now: Float, input c: MotionContext, feedback: MotionFeedback,
                      valence: Float, arousal: Float, random: () -> Float) -> MotionAction? {
        // Weighted reservoir sampling avoids an array of transient candidates.
        // Use catalog order rather than randomized Dictionary iteration.
        var chosen: MotionAction?
        var sum: Float = 0
        let palette = c.performing.map(Self.gestures) ?? []
        for action in MotionAction.allCases {
            let physical = action.region == .legs || action.region == .torso || action.region == .hands || action == .lookBack
            guard physical == body, let entry = Self.catalog[action], entry.contexts.contains(context),
                  c.span >= entry.minimumSpan, phaseTime >= entry.settle,
                  elapsed(since:action,now:now) >= action.cooldown else { continue }
            // An unattended clock is evidence for a change of focus or
            // support, never for a complete arm gesture or a turn.
            if context == .idle && [.sideLean, .avert, .curiousLook, .squint, .raiseBrow].contains(action) { continue }
            if c.inference && (context == .idle || context == .listening) && physical && entry.family != .balance { continue }
            if action.region == .hands || entry.family == .pivot || entry.family == .steps { continue }
            if action.region == .legs && feedback.contact.min() < 0.95 { continue }
            if action.region == .gaze && c.gaze != nil { continue }
            if action == .smile && valence < 0.12 { continue }
            if action == .lookBack && (feedback.contact.min() < 0.95 || elapsed(since:.turn,now:now) < MotionAction.turn.cooldown) { continue }
            let cost = min(feedback.cost(action,side:1),feedback.cost(action,side:-1))
            var weight = entry.weight / (1 + cost * 0.4)
            weight *= preference(action, family:entry.family, context:context, input:c, arousal:arousal)
            if palette.contains(action) { weight *= 1 + 1.5 * c.performanceStrength }
            if let latest = recent.lastIndex(of: action) {
                let distance = recent.count - latest
                weight *= distance <= 2 ? 0.015 : min(0.84, Float(distance - 2) * 0.11)
            }
            if recent.suffix(3).contains(where: { Self.catalog[$0]?.family == entry.family }) {
                weight *= 0.32
            }
            guard weight > 0 && weight.isFinite else { continue }
            sum += weight
            if random() * sum < weight { chosen = action }
        }
        return chosen
    }

    private func preference(_ a: MotionAction, family: Family, context: Context, input c: MotionContext,
                            arousal: Float) -> Float {
        var score: Float = 1
        switch c.style {
        case .lively:
            if [.peek,.cockHead,.curiousLook,.toeTap,.sidestep,.shoulderRoll].contains(a) { score *= 2.4 }
        case .reserved:
            if [.eyeContact,.lookDown,.straighten,.shiftWeight,.foldArms].contains(a) { score *= 2.1 }
        case .shy:
            if [.avert,.lookDown,.clasp,.behindBack,.brushBangs,.crossLegs].contains(a) { score *= 2.5 }
        case .graceful:
            if [.tilt,.tuckHair,.behindBack,.sideLean,.turn,.alternate].contains(a) { score *= 2.1 }
        case .confident:
            if [.survey,.turnHead,.handsHips,.foldArms,.hipTurn,.stepForward].contains(a) { score *= 2.3 }
        }
        if context == .thinking && [.chinRest,.lookUp,.thinkUp,.fingerTap].contains(a) { score *= 3 }
        if context == .listening && [.eyeContact,.tilt,.leanIn,.straighten].contains(a) { score *= 2 }
        if family == .steps { score *= 0.52 + 0.68 * c.style.energy + 0.5 * arousal }
        if family == .survey || family == .pivot {
            score *= 1 + 2 * sceneChange
            if [3,5,6].contains(c.environment) { score *= 1.55 }
        }
        if family == .arms && [1,2,7].contains(c.environment) { score *= 1.45 }
        return score
    }
}

extension AutonomousBehaviorScheduler {
    /// Parse a request clause, never a substring of a story or a question
    /// about how gestures work. Model suggestions use the separate JSON path.
    static func commands(in text: String) -> [MotionAction] {
        guard text.count <= 512, MotionAffection.infer(from:text) != .boundary else { return [] }
        let prefixes = ["i'd like you to ", "could you ", "would you ", "can you ", "please ", "show me ",
                        "let's ", "then ", "first ", "我想看你", "能不能請你", "能不能", "麻煩你", "可不可以", "你可以", "可以",
                        "請你", "請", "幫我", "給我", "你能", "來個", "先", "再"]
        let endings = [" for me", " please", " a little", "給我看看", "給我看", "好嗎", "可以嗎", "一下", "吧", "嗎"]
        var line = text.lowercased().replacingOccurrences(of:"’",with:"'")
            .replacingOccurrences(of:"妳",with:"你")
            .replacingOccurrences(of:"pace back and forth",with:"pace around")
            .replacingOccurrences(of:"look up and think",with:"look up to think")
        for separator in [" and then ", " and ", "然後", "接著", "並且", "再來"] {
            line = line.replacingOccurrences(of:separator,with:",")
        }
        let clauses = line.split { ",，、;；.。?!？！\n".contains($0) }
        var actions: [MotionAction] = []
        for (index,clause) in clauses.enumerated() {
            var request = clause.trimmingCharacters(in:.whitespaces)
            // "She can wave and smile" contains a bare second verb, but
            // doesn't start with a request. A new explicit request is fine.
            guard index == 0 || !actions.isEmpty || prefixes.contains(where:request.hasPrefix) else { continue }
            for _ in 0..<4 {
                if let action = commandIndex[request] {
                    if !actions.contains(action) { actions.append(action) }
                    break
                }
                let prefix = prefixes.first(where:request.hasPrefix)
                let suffix = endings.first(where:request.hasSuffix)
                guard prefix != nil || suffix != nil else { break }
                request = String(request.dropFirst(prefix?.count ?? 0).dropLast(suffix?.count ?? 0))
                    .trimmingCharacters(in:.whitespaces)
            }
        }
        return actions
    }

    private static let commandIndex: [String: MotionAction] = {
        var index: [String: MotionAction] = [:]
        for action in MotionAction.allCases {
            for phrase in forms(action) { index[phrase] = action }
        }
        return index
    }()

    static func forms(_ a: MotionAction) -> [String] {
        switch a {
        case .nod: ["點頭","點點頭","点头","nod","nod your head"]
        case .shake: ["搖頭","摇头","shake your head"]
        case .tilt: ["歪頭","歪歪頭","tilt your head"]
        case .lookDown: ["低頭","往下看","look down"]
        case .lookUp: ["抬頭","往上看","look up"]
        case .turnHead: ["轉頭","turn your head"]
        case .lookBack: ["回眸","回頭看","look over your shoulder"]
        case .peek: ["探頭","peek out"]
        case .cockHead: ["側頭","cock your head"]
        case .survey: ["環顧四周","四處看看","look around"]
        case .eyeContact: ["凝視我","看著我","look into my eyes","look at me"]
        case .glance: ["往旁邊看","glance aside"]
        case .track: ["跟著我的視線","follow my gaze"]
        case .saccade: ["快速瞄一眼","glance quickly"]
        case .avert: ["移開視線","look away"]
        case .thinkUp: ["抬頭想想","look up to think"]
        case .curiousLook: ["好奇地看看","look curious"]
        case .blink: ["眨眼","眨眨眼","blink","blink your eyes"]
        case .smile: ["微笑","笑一個","笑一笑","smile"]
        case .laugh: ["笑給我看","大笑","laugh"]
        case .giggle: ["偷笑","giggle"]
        case .squint: ["瞇眼","瞇起眼睛","squint"]
        case .frown: ["皺眉","frown"]
        case .raiseBrow: ["挑眉","raise an eyebrow"]
        case .puff: ["鼓起臉頰","puff your cheeks"]
        case .pout: ["噘嘴","嘟嘴","pout"]
        case .surprise: ["裝驚訝","look surprised"]
        case .puzzled: ["裝疑惑","look confused"]
        case .resigned: ["裝無奈","look resigned"]
        case .bashful: ["裝害羞","look shy"]
        case .haughty: ["裝得意","look proud"]
        case .wink: ["眨單眼","wink","wink at me"]
        case .wave: ["揮手","挥手","揮揮手","跟我揮手","向我揮手","抬手","舉手","wave","wave at me","wave to me","wave your hand","raise your hand"]
        case .beckon: ["招手","beckon me","beckon"]
        case .point: ["指向前方","point forward"]
        case .heart: ["比心","比個心","make a heart"]
        case .fingerHeart: ["手指愛心","手指爱心","指ハート","손가락 하트","finger heart","make a finger heart"]
        case .victory: ["比v","比個v","peace sign","make a peace sign"]
        case .thumbsUp: ["豎起拇指","比讚","thumbs up","give me a thumbs up"]
        case .clap: ["鼓掌","拍拍手","clap","clap your hands","applause"]
        case .palmsUp: ["攤手","turn your palms up"]
        case .handsHips: ["叉腰","雙手叉腰","put your hands on your hips"]
        case .chinRest: ["托腮","rest your chin on your hand"]
        case .coverMouth: ["摀嘴","捂嘴","cover your mouth"]
        case .forehead: ["扶額","touch your forehead"]
        case .tuckHair: ["整理頭髮","整理一下頭髮","撩動頭髮","撩頭髮","tuck your hair","tuck your hair behind your ear"]
        case .brushBangs: ["撥瀏海","brush your bangs"]
        case .fingerTap: ["輕敲手指","tap your fingers"]
        case .clasp: ["雙手交握","clasp your hands"]
        case .behindBack: ["背手","雙手放在背後","put your hands behind your back"]
        case .explain: ["做解說手勢","make an explaining gesture"]
        case .foldArms: ["抱臂","雙手抱胸","fold your arms","cross your arms"]
        case .cheer: ["歡呼","cheer"]
        case .blowKiss: ["飛吻","飞吻","blow a kiss","blow me a kiss"]
        case .adjustOutfit: ["整理衣服","adjust your outfit"]
        case .shrug: ["聳肩","shrug","shrug your shoulders"]
        case .straighten: ["站直","調整站姿","調整一下站姿","stand up straight","straighten up","adjust your stance"]
        case .relax: ["放鬆肩膀","relax your shoulders"]
        case .leanIn: ["前傾","lean in","lean in closer"]
        case .leanBack: ["後仰","lean back"]
        case .sideLean: ["向旁邊傾斜","lean to the side"]
        case .bend: ["彎腰","bend forward"]
        case .shoulderRoll: ["轉動肩膀","roll your shoulders"]
        case .twist: ["扭腰","twist your waist"]
        case .hipTurn: ["側身站","轉胯","turn sideways"]
        case .bow: ["鞠躬","take a bow"]
        case .shiftWeight: ["換重心","切換重心","shift your weight"]
        case .crossLegs: ["交叉站","cross your legs"]
        case .singleLeg: ["單腳站立","stand on one leg"]
        case .alternate: ["交替重心","alternate your weight"]
        case .bendKnees: ["屈膝","bend your knees"]
        case .tiptoe: ["踮腳","stand on tiptoe"]
        case .toeTap: ["腳尖點地","tap your toe"]
        case .heelLift: ["抬腳跟","lift one heel"]
        case .stomp: ["跺腳","stomp your foot"]
        case .stepForward: ["往前一步","向前一步","step forward"]
        case .stepBack: ["後退一步","往後一步","step back"]
        case .sidestep: ["往旁邊一步","sidestep","take a step to the side"]
        case .pace: ["來回踱步","pace back and forth","pace around"]
        case .turnStep: ["轉身踏步","take a turning step"]
        case .spin: ["轉一圈","转一圈","spin around","twirl"]
        case .squat: ["蹲下","下蹲","squat","squat down"]
        case .rise: ["起身","站起來","stand up","rise up"]
        case .jump: ["跳","跳起","跳起來","jump","jump up"]
        case .dance: ["跳舞","跳支舞","dance"]
        case .shyTurn: ["害羞轉身","turn away shyly"]
        case .approach: ["走近我","靠近我","come closer"]
        case .retreat: ["俏皮後退","playfully step back"]
        case .turn: ["轉身","轉個身","側過身","turn to the side"]
        }
    }
}
