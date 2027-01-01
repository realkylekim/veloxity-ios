import Foundation
import simd

/// Tracks own disjoint controls. A footfall can recruit an arm swing on an
/// otherwise free hand track. Expressions never take ownership of speech.
enum MotionRegion: Int, CaseIterable, Sendable { case legs, torso, hands, head, gaze, face }

enum MotionAction: String, CaseIterable, Codable, Sendable {
    case nod, shake, tilt, lookDown, lookUp, turnHead, lookBack, peek, cockHead, survey
    case eyeContact, glance, track, saccade, avert, thinkUp, curiousLook, blink
    case smile, laugh, giggle, squint, frown, raiseBrow, puff, pout, surprise, puzzled, resigned, bashful, haughty, wink
    case wave, beckon, point, heart, victory, thumbsUp, clap, palmsUp, handsHips, chinRest, coverMouth, forehead
    case fingerHeart, tuckHair, brushBangs, fingerTap, clasp, behindBack, explain, foldArms, cheer, blowKiss, adjustOutfit
    case shrug, straighten, relax, leanIn, leanBack, sideLean, bend, shoulderRoll, twist, hipTurn, bow
    case shiftWeight, crossLegs, singleLeg, alternate, bendKnees, tiptoe, toeTap, heelLift, stomp, stepForward
    case stepBack, sidestep, pace, turnStep, spin, squat, rise, jump, dance, shyTurn, approach, retreat, turn

    var region: MotionRegion {
        switch self {
        case .nod,.shake,.tilt,.lookDown,.lookUp,.turnHead,.lookBack,.peek,.cockHead,.survey: .head
        case .eyeContact,.glance,.track,.saccade,.avert,.thinkUp,.curiousLook,.blink: .gaze
        case .smile,.laugh,.giggle,.squint,.frown,.raiseBrow,.puff,.pout,.surprise,.puzzled,.resigned,.bashful,.haughty,.wink: .face
        case .wave,.beckon,.point,.heart,.fingerHeart,.victory,.thumbsUp,.clap,.palmsUp,.handsHips,.chinRest,.coverMouth,
             .forehead,.tuckHair,.brushBangs,.fingerTap,.clasp,.behindBack,.explain,.foldArms,.cheer,
             .blowKiss,.adjustOutfit: .hands
        case .shrug,.straighten,.relax,.leanIn,.leanBack,.sideLean,.bend,.shoulderRoll,.twist,.hipTurn,.bow: .torso
        case .shiftWeight,.crossLegs,.singleLeg,.alternate,.bendKnees,.tiptoe,.toeTap,.heelLift,.stomp,.stepForward,
             .stepBack,.sidestep,.pace,.turnStep,.spin,.squat,.rise,.jump,.dance,.shyTurn,.approach,.retreat,.turn: .legs
        }
    }
    var seconds: Float {
        switch self {
        case .blink: 0.27
        case .saccade: 0.41
        case .wink,.glance,.nod: 0.84
        case .shake,.raiseBrow,.surprise,.giggle,.shrug,.puff: 1.36
        case .eyeContact,.survey,.track,.behindBack,.foldArms: 2.95
        case .handsHips: 2.85
        case .shiftWeight,.singleLeg: 2.50
        case .twist: 1.90
        case .crossLegs: 3.1
        case .alternate: 3.3
        case .bendKnees,.heelLift: 1.4
        case .tiptoe: 1.65
        case .toeTap: 1.45
        case .stomp,.jump: 1.05
        case .stepForward,.stepBack,.sidestep,.hipTurn: 2.20
        case .pace: 3.60
        case .turnStep: 2.70
        case .spin: 2.45
        case .squat: 2.6
        case .rise: 1.6
        case .dance: 3.50
        case .shyTurn: 3.4
        case .approach: 2.55
        case .retreat: 2.30
        case .turn: 2.10
        case .bow: 2.25
        default: 2
        }
    }
    var intimate: Bool {
        switch self {
        case .blowKiss, .shyTurn, .heart, .fingerHeart, .wink, .approach, .retreat: true
        default: false
        }
    }
    var expansive: Bool {
        switch self {
        case .jump,.dance,.spin,.pace,.squat,.turnStep,.shyTurn,.bow,.bend,.cheer: true
        default: false
        }
    }
    var cooldown: Float {
        if expansive || intimate { return 22 }
        switch region {
        case .gaze: return 2
        case .head,.face: return 4
        case .torso: return 8
        case .legs,.hands: return 11
        }
    }
    /// Contact gestures must reach the target even with reserved delivery.
    var fullReach: Bool {
        switch self {
        case .clap,.heart,.fingerHeart,.tuckHair,.brushBangs,.chinRest,.coverMouth,.forehead,.handsHips,.clasp,
             .foldArms,.behindBack,.blowKiss,.adjustOutfit,.spin,.turnStep,.jump: true
        default: false
        }
    }
}

struct MotionStroke: Sendable {
    /// Both the displayed stroke and SOMA's future constraints use this envelope.
    static func envelope(_ p: Float) -> Float {
        CompanionArrival.ease(p / 0.2) * CompanionArrival.ease((1 - p) / 0.24)
    }

    let action: MotionAction
    let progress: Float
    let weight: Float
    let side: Float
    var settleSupport = false
}

enum MotionStyle: String, CaseIterable, Sendable {
    case lively, reserved, shy, graceful, confident
    var energy: Float {
        switch self {
        case .lively: 0.95
        case .reserved: 0.26
        case .shy: 0.41
        case .graceful: 0.54
        case .confident: 0.78
        }
    }
    var tempo: Float {
        switch self {
        case .graceful: 0.82
        case .reserved: 0.9
        case .lively: 1.13
        default: 1
        }
    }
    var idle: [MotionAction] { AutonomousBehaviorScheduler.idleActions }
    var conversational: [MotionAction] {
        switch self {
        case .lively: [.smile,.nod,.raiseBrow]
        case .reserved: [.raiseBrow,.nod]
        case .shy: [.glance,.smile]
        case .graceful: [.tilt,.smile]
        case .confident: [.raiseBrow,.nod]
        }
    }
}

/// Transient cue for the current turn. Boundaries take precedence over
/// positive wording. Speech sentiment by itself never requests intimacy.
enum MotionAffection: Sendable {
    case none, fond, playful, bashful, farewell, boundary, support

    static func infer(from text: String) -> Self {
        let line = text.lowercased().replacingOccurrences(of: "’", with: "'")
        func has(_ cues: [String]) -> Bool { cues.contains(where: line.contains) }
        let words = Set(line.split { !$0.isLetter })
        if !words.isDisjoint(with: ["stop","no","not","never","uncomfortable","unwanted"]) ||
           has(["don't","can't","won't","leave me","back off","space please","不要","不用","不想","別","别","停止","停下","拒絕","不舒服","不喜歡","不愛","保持距離"]) { return .boundary }
        if has(["難過","傷心","害怕","心情不好","焦慮","失去","分手","i'm sad","scared","anxious","grieving","upset","heartbroken"]) { return .support }
        if has(["晚安","好夢","好梦","good night","goodnight","sweet dreams"]) { return .farewell }
        if has(["害羞","臉紅","脸红","blushing","feel shy","i'm shy","☺️"]) { return .bashful }
        if has(["調皮","調情","调情","逗你","眨單眼","tease me","flirt with me","wink at","😉"]) { return .playful }
        if has(["喜歡你","喜欢你","我愛你","我爱你","想你","比心","飛吻","飞吻","love you","miss you","make a heart","blow a kiss","❤️","😘"]) { return .fond }
        return .none
    }
}

/// Continuous evidence sampled at the output player's presentation time.
/// Breath is a quiet window suitable for drawing air, not a detected inhalation.
struct SpeechBeat: Sendable {
    var level: Float = 0
    var emphasis: Float = 0
    var breath: Float = 0
}

/// Semantic vocabulary only. Recipes, timing and geometry stay local.
enum CompanionEmotion: String, CaseIterable, Codable, Sendable {
    case fondness, heartbeat, shy, playful, joy, excitement, pride, anger, displeasure, jealousy
    case hurt, sadness, surprise, confusion, embarrassment, nervousness, fatigue, resignation, thinking, relaxation
}

enum MotionListenerIntent: Sendable { case neutral, question, support, agreement, celebration }

/// A clause describes the delivery, independent of the visual effect track.
/// Candidate order represents semantic fit, never a command to play them all.
enum MotionPhrase: String, CaseIterable, Sendable {
    case answer, question, agreement, denial, explanation, joke, thinking, support, celebration, greeting

    var suggestions: [MotionAction] {
        switch self {
        case .answer: [.nod, .eyeContact, .smile, .explain]
        case .question: [.raiseBrow, .tilt, .curiousLook, .cockHead]
        case .agreement: [.nod, .smile, .eyeContact]
        case .denial: [.shake, .raiseBrow, .shrug]
        case .explanation: [.nod, .eyeContact, .explain, .palmsUp]
        case .joke: [.smile, .giggle, .tilt, .coverMouth]
        case .thinking: [.thinkUp, .glance, .tilt, .lookDown]
        case .support: [.eyeContact, .nod, .tilt]
        case .celebration: [.smile, .thumbsUp, .victory, .clap]
        case .greeting: [.smile, .eyeContact, .wave, .nod]
        }
    }
}

/// The director authorizes semantic actions. A flow window alone is not
/// evidence of speech, locomotion or an intended hand gesture.
struct MotionComposition {
    enum State { case resting, listening, thinking, speaking, gesture, recovery }
    private(set) var state = State.resting
    private(set) var performance: Float = 0
    private var phase: Float = 0

    mutating func advance(_ dt: Float, phase mode: String, strokes: [MotionStroke],
                          voiced: Bool, level: Float, beat: SpeechBeat?) {
        let speaking = mode == "speaking" && (voiced || level > 0.025 || (beat?.level ?? 0) > 0.025)
        let gesture = strokes.contains { $0.action.region == .hands && $0.weight > 0.02 }
        // Speaking alone does not open continuous full-body motion. Only an
        // authorized semantic hand/torso gesture or explicit OpenANI command
        // opens the full body envelope, then smoothly recovers to stable stance.
        let commanded = strokes.contains {
            ([.wave, .heart, .blowKiss, .adjustOutfit].contains($0.action) ||
             $0.action.region == .hands) && $0.weight > 0.02
        }
        let active = commanded
        phase = min(1, max(0, phase + dt * (active ? 30.0 / 16 : -30.0 / 28)))
        performance = CompanionArrival.ease(phase)
        if gesture { state = .gesture }
        else if speaking { state = .speaking }
        else if phase > 0 { state = .recovery }
        else if mode == "listening" { state = .listening }
        else if mode == "thinking" || mode == "connecting" { state = .thinking }
        else { state = .resting }
    }

    func reaches(_ strokes: [MotionStroke], generated: Bool) -> [MotionStroke] {
        guard generated else { return strokes }
        return strokes.filter { stroke in
            // When OpenANI-1 owns the body, never stack procedural torso leans
            // or generic conversational arm strokes on top of generated motion.
            // Allow only deliberate contact/fullReach hand gestures that OpenANI
            // does not condition natively.
            if [.wave, .heart, .blowKiss, .adjustOutfit].contains(stroke.action) { return false }
            return stroke.action.region == .hands && stroke.action.fullReach
        }
    }
}

/// Only validated semantic controls cross the language/animation boundary.
/// No conversation strings or audio samples enter the motion history.
struct MotionContext: Sendable {
    var style: MotionStyle = .graceful
    var revision = 0
    var listenerRevision: Int = 0
    var sentenceRevision: Int = 0
    var contactRevision: Int = 0
    var listenerIntent: MotionListenerIntent = .neutral
    var phrase: MotionPhrase? = nil
    var phraseRevision: Int = 0
    var affect: EmotionState?
    var performing: CompanionEmotion?
    var performanceStrength: Float = 0
    var environment: Int = 0
    var requested: [MotionAction] = []
    var rapport: Float = 0
    var romance = false
    var affection: MotionAffection = .none
    var suggested = false
    private(set) var reaction = false
    var receptive: Bool {
        romance && !selecting && affection != .boundary && affection != .support &&
        !(confidence > 0.65 && valence < -0.4)
    }
    var valence: Float = 0
    var arousal: Float = 0
    var confidence: Float = 0
    var beat: SpeechBeat?
    var tempo: Float = 0
    var span: Float = 1.34
    var gaze: SIMD2<Float>?
    var selecting = false
    var inference = false
    /// Set while one of her pages is open. The director rests meanwhile.
    var hold: MotionHold.Pose?
    var arrival: CompanionArrival.Sample?
    #if DEBUG
    var audition = false
    #endif

    mutating func cue(_ actions: [MotionAction], suggested: Bool = false) {
        reaction = false
        self.suggested = suggested
        revision &+= 1
        requested = Array(actions.prefix(12))
    }

    /// A physical interaction is a proposal, never a forced performance.
    mutating func react(to action: MotionAction) {
        contactRevision &+= 1
        cue([action], suggested: true)
        reaction = true
    }

    static func cues(from text: String) -> [MotionAction] {
        AutonomousBehaviorScheduler.commands(in: text)
    }
}

/// Low-amplitude targets in degrees for the directed rig's existing springs.
/// A fixation is a place to look, not a timed rotation. The neck follows much
/// more slowly than the eyes. An explicit look, contact or reach takes priority.
struct MotionPresence {
    private typealias V = SIMD3<Float>
    private var fixation = V.zero
    private var side: Float = 1
    private var dwell: Float = 0.36
    private var away = false
    private var latestListener = 0, latestSentence = 0, latestContact = 0
    private var responseAge: Float = 10
    private var lastPhase = ""
    private var phaseAge: Float = 0
    private var intent = MotionListenerIntent.neutral

    private(set) var eyes = SIMD3<Float>.zero
    private(set) var neck = SIMD3<Float>.zero
    private(set) var lean = SIMD3<Float>.zero
    private(set) var brow = SIMD3<Float>.zero
    private(set) var cheek: Float = 0
    private(set) var aperture: Float = 0
    private(set) var breathScale: Float = 0.58
    private(set) var blinkOpportunity = false
    private(set) var ownsLids = false
    private(set) var freeEyes: Float = 1

    mutating func advance(_ dt: Float, phase: String, context c: MotionContext,
                          strokes: [MotionStroke], reduced: Bool) {
        guard dt > 0 else { return }
        if phase != lastPhase { lastPhase = phase; phaseAge = 0 }
        phaseAge += dt
        responseAge += dt
        dwell -= dt
        let listening = phase == "listening"
        let speaking = phase == "speaking"
        let thought = phase == "thinking"
        let energy = c.style.energy
        let noticed = c.listenerRevision != latestListener
        let spoken = c.sentenceRevision != latestSentence
        let contact = c.contactRevision != latestContact
        latestListener = c.listenerRevision
        latestSentence = c.sentenceRevision
        latestContact = c.contactRevision

        var headClaim: Float = 0, gazeClaim: Float = 0, faceClaim: Float = 0, bodyClaim: Float = 0
        ownsLids = contact
        for stroke in strokes {
            let claim = min(1,max(0,stroke.weight * 2))
            switch stroke.action.region {
            case .gaze: gazeClaim = max(gazeClaim,claim)
            case .head: headClaim = max(headClaim,claim)
            case .hands,.torso,.legs: bodyClaim = max(bodyClaim,claim)
            case .face: faceClaim = max(faceClaim,claim)
            }
            if stroke.action == .wink || stroke.action == .blink { ownsLids = true }
        }
        let tracked = c.gaze != nil || contact
        let amplitude: Float = reduced ? 0 : c.selecting ? 0.55 : 1
        freeEyes = tracked ? 0 : amplitude * (1 - max(gazeClaim,headClaim))
        let freedom = amplitude * (1 - headClaim) * (1 - 0.80 * bodyClaim)
        let faceRoom = amplitude * (1 - faceClaim)
        let settle = phaseAge >= 0.32 && phaseAge - dt < 0.32
        let newTurn = noticed && (listening || thought || phase == "connecting")
        if newTurn && !reduced && !tracked && !c.selecting && responseAge > 0.64 {
            intent = c.listenerIntent
            responseAge = 0
        }
        blinkOpportunity = false
        if tracked || newTurn || (spoken && speaking) || (settle && listening) {
            // Reconnect with the speaker before responding. A touch and a
            // sentence change can arrive on the same display frame.
            fixation = .zero
            dwell = max(dwell,0.69)
            blinkOpportunity = !tracked && (away || spoken)
            away = false
        } else if dwell <= 0 || (settle && thought) {
            let wasAway = away
            away = !wasAway && (thought || (speaking && Float.random(in:0..<1) < 0.12))
            if Bool.random() { side = -side }
            if away {
                let yaw: Float = thought ? 6.6 : 5.2
                let pitch: Float = thought ? -3.6 : c.style == .shy ? 3 : 0.8
                fixation = V(pitch, yaw * side, -side * 1.1)
                dwell = thought ? .random(in:0.76...1.6) : .random(in:0.35...0.8)
            } else {
                // Viewer eye line, mouth and brow. Never drift indefinitely.
                let atMouth = listening && Float.random(in:0..<1) < 0.30
                let yaw: Float = atMouth ? 0.3 : wasAway ? 0 : 1.45
                fixation = V(atMouth ? 2.3 : -0.35,yaw * side,side * (0.38 + energy * 0.47))
                dwell = .random(in:1.15...2.85) / c.style.tempo
                blinkOpportunity = wasAway
            }
        }
        // The emotion biases the fixation, not the jaw. Existing gaze and
        // contact tracks retain priority. Eyes lead the slower neck spring.
        var aim = fixation
        let weight = min(1, max(0, c.performanceStrength))
        switch c.performing {
        case .shy, .embarrassment:
            aim = aim * (1-weight) + V(7.2, -9.5, 3.2) * weight
        case .anger, .displeasure:
            aim *= 1-weight
            aim.x -= 1.5 * weight
        case .hurt, .sadness, .fatigue:
            aim.x += 5.4 * weight
        case .pride: aim.x -= 3.2 * weight
        default: break
        }
        eyes = aim * freeEyes
        neck = aim * V(0.38,0.41,1) * (freeEyes * (1 - 0.80 * bodyClaim))

        // Listening cues modulate the brow and cheeks, never the jaw or
        // phonemes. Uncertain acoustic evidence cannot select the intent.
        let pulse = max(0,min(1,responseAge / 0.16)) * exp(-max(0,responseAge - 0.32) * 1.9)
        let face = speaking ? 0 : pulse * faceRoom * (0.65 + 0.35 * energy)
        var lift: V = .zero
        var warmth: Float = 0, wide: Float = 0
        switch intent {
        case .question: lift = [0.13,0.20,0]; wide = 0.10
        case .support: lift = [0.20,0,0.06]
        case .agreement: lift = [0.07,0.06,0]; warmth = 0.09
        case .celebration: lift = [0.13,0.17,0]; warmth = 0.19; wide = 0.09
        case .neutral: lift = [0.07,0.05,0]
        }
        let attend: Float = listening && phaseAge >= 0.32 ? faceRoom : 0
        let evidence = c.confidence.isFinite && c.valence.isFinite ? max(0,min(1,c.confidence)) * max(-1,min(1,c.valence)) : 0
        let alpha = 1 - exp(-dt * 8)
        let focus = V(0.031 + 0.044 * max(0,-evidence),0.023,0) * attend
        brow += (lift * face + focus - brow) * alpha
        cheek += (warmth * face + max(0,evidence) * attend * 0.06 - cheek) * alpha
        aperture += (wide * face + 0.018 * attend - aperture) * alpha

        let engagement: Float = listening ? 0.95 : thought ? -0.45 : 0
        let incline = intent == .question ? -0.55 : intent == .support ? 0.70 : 0.0
        // Fixations belong to the eyes and neck, never to twisting or tilting the spine.
        let tracking: Float = thought ? 0.5 : 0
        lean = V(engagement + Float(incline) * face, fixation.y * 0.08 * tracking, fixation.z * 0.14 * tracking) * freedom
        let depth: Float = reduced ? 0.28 : (speaking ? 0.65 : 0.72 + energy * 0.10) * (1 - 0.45 * bodyClaim)
        breathScale += (depth - breathScale) * (1 - exp(-dt * 3.6))
    }
}
