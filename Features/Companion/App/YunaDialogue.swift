import Accelerate
import Foundation
import FoundationModels
import NaturalLanguage

/// The model interprets the addressee and purpose of a complete user turn
/// separately from how the character chooses to answer it. Only the model's
/// bounded first field can be acted on before the reply is complete.
enum CompanionAddress: String, CaseIterable, Codable, Sendable {
    case ordinary, affection, appreciation, mention, boundary, distress

    static let guide = """
    First classify the user's latest utterance in context, in any language. Choose one address:
    affection for a sincere expression of love, attachment or tenderness directed at you;
    appreciation for personal gratitude toward you; mention for quotations, translation, role examples,
    hypothetical talk, someone else or an object; boundary for refusal or withdrawal;
    distress for hurt or grief; ordinary for everything else. Do not classify your own reply here.
    """

    static func streaming(_ prefix: String) -> Self? {
        // Never inspect embedded speech, partial words or nested JSON as control metadata.
        let head = prefix.prefix(96).trimmingCharacters(in: .whitespacesAndNewlines)
        guard head.first == "{", let comma = head.firstIndex(of: ",") else { return nil }
        let fragment = String(head[..<comma]) + "}"
        guard let fields = try? JSONDecoder().decode([String:Self].self, from: Data(fragment.utf8)),
              fields.count == 1 else { return nil }
        return fields["address"]
    }

    /// Polarity is corroboration, never sufficient evidence of the recipient.
    static func polarity(_ text: String) -> Float? {
        let message = String(text.prefix(512))
        guard !message.isEmpty else { return nil }
        let tagger = NLTagger(tagSchemes:[.sentimentScore])
        tagger.string = message
        guard let tag = tagger.tag(at:message.startIndex,unit:.paragraph,scheme:.sentimentScore).0,
              let value = Float(tag.rawValue), value.isFinite else { return nil }
        return min(1,max(-1,value))
    }
}

/// Only bounded semantic evidence crosses from dialogue to the animation engine.
/// Identifiers, source, relationship signals and presentation time are local.
struct CompanionEmotionIntent: Sendable {
    var id: Int = 0
    var emotion: CompanionEmotion?
    var intensity: Float = 0
    var confidence: Float = 0
    var salience: Float = 0
    var noEffect = true
    var direct = false
    var affection: Float = 0

    var phrase: MotionPhrase?
    var accentDelay: Float?
    var voiceElapsed: Float?
    var allowsLocalEvidence = false
    var friendlyAffection = false
    var silent = false
    var listeningReaction = false

    static func reply(_ text: String, label: String?, intensity: Float?, gain: Float, confidence: Float?,
                      salience: Float?, noEffect: Bool?) -> Self {
        let proposed = label.flatMap(CompanionEmotion.init(rawValue:))
        let roles = MotionPhrase.clauses(text)
        let role = roles.first(where: { $0 == .joke || $0 == .celebration || $0 == .support })
            ?? roles.first(where: { $0 != .greeting && $0 != .agreement }) ?? roles.first
        let metadata = noEffect != nil || confidence != nil || salience != nil
        let valid = (0...1).contains(confidence ?? -1) && (0...1).contains(salience ?? -1)
            && (0...1).contains(intensity ?? -1)
        let base = (intensity ?? 0.55) * gain
        let amount = base.isFinite ? min(1, max(0, base)) : 0
        let known = label == nil || proposed != nil || label.flatMap(YunaDialogue.Expression.init(rawValue:)) != nil
        let legacy = !metadata && known && (0...1).contains(intensity ?? 0.55)
        let warmth = ReplyEmotionEvidence(text, roles: roles)
        let compatible = proposed == .fondness || proposed == .heartbeat || proposed == .joy ||
            proposed == .playful || proposed == .shy || proposed == .excitement ||
            (proposed == nil && (label == nil || label == "warm" || label == "amused" || label == "excited"))
        let friendly = compatible && warmth.personal && (warmth.heart || proposed != nil || warmth.strong)
        let local = friendly && legacy
        let accent = friendly && (local || (valid && label != nil && noEffect == false))
        let trust = (0...1).contains(confidence ?? -1) ? confidence ?? 0 : legacy ? 0.55 : 0
        let significance = valid && known ? salience ?? 0 : 0
        let supportingSymbol: Float = friendly && warmth.heart ? 0.15 : warmth.supports(proposed) ? 0.08 : 0
        // The confidence and delivery of a feeling survive a visual opt-out.
        // Only missing metadata can be supplemented by live evidence.
        let expressive = proposed == .heartbeat || proposed == .fondness || proposed == .shy
        return Self(emotion: friendly && !expressive ? .joy : proposed,
                    intensity: local && intensity == nil ? min(1, warmth.strength * gain) : amount,
                    confidence: local ? warmth.confidence : trust,
                    salience: local ? warmth.strength : min(1, significance + supportingSymbol),
                    noEffect: !accent && (!valid || proposed == nil || noEffect != false || role == nil),
                    affection: friendly ? warmth.strength : proposed == .fondness || proposed == .heartbeat ? 0.88 : 0,
                    phrase: friendly ? warmth.role : role, allowsLocalEvidence: legacy,
                    friendlyAffection: friendly)
    }

    mutating func contextualize(_ c: MotionContext, recentTouch: Bool) {
        guard c.affection != .boundary, c.affection != .support else {
            noEffect = true
            friendlyAffection = false
            affection = 0
            return
        }
        if c.receptive && c.affection == .fond { affection = 1 }
        if friendlyAffection {
            if c.confidence > 0.65 && c.valence < -0.4 {
                noEffect = true
                friendlyAffection = false
                affection = 0
            }
            if !c.receptive && (emotion == .fondness || emotion == .heartbeat) { emotion = .joy }
            if !noEffect && (recentTouch || c.affection == .fond || c.listenerIntent == .celebration) {
                salience = min(1, salience + 0.08)
            }
            return
        }
        if !c.receptive && (emotion == .heartbeat || emotion == .fondness) {
            noEffect = true
            affection = 0
            return
        }
        guard allowsLocalEvidence, let phrase, phrase != .greeting, phrase != .explanation else { return }
        // A legacy reply has no significance score. Require evidence from
        // both sides of the turn before proposing even a small accent.
        let responsive = c.confidence * max(0, c.valence + 0.35 * c.arousal)
        let reciprocal = c.listenerIntent == .celebration || c.phrase == .celebration
        let playful = c.affection == .playful || c.phrase == .joke
        let warmth = c.receptive && (c.affection == .fond || c.affection == .bashful)
        let engaged = recentTouch || responsive > 0.16 || c.rapport >= 0.5
        if phrase == .joke && (playful || engaged) {
            emotion = emotion ?? .playful
        } else if phrase == .celebration && (reciprocal || engaged) {
            emotion = emotion ?? .joy
        } else if warmth && (engaged || emotion != nil) && (phrase == .answer || phrase == .agreement) {
            emotion = emotion ?? (c.style == .shy ? .shy : .fondness)
        } else { return }
        confidence = min(0.82, 0.53 + responsive * 0.18 + (recentTouch ? 0.10 : 0))
        salience = min(0.72, 0.36 + c.style.energy * 0.08 + c.rapport * 0.12 + (reciprocal || playful ? 0.12 : 0))
        noEffect = false
    }
}

/// Read the speaker, addressee and sentiment within the same utterance.
/// A decorative heart has no effect on its own. Keep this evidence local,
/// before synthesis strips pictographs from the spoken text.
private struct ReplyEmotionEvidence {
    private let symbols: Set<UInt32>
    let personal: Bool
    let heart: Bool
    let strong: Bool
    let role: MotionPhrase
    var strength: Float { min(0.96, 0.57 + (strong ? 0.13 : 0) + (heart ? 0.18 : 0)) }
    var confidence: Float { min(0.94, 0.68 + (strong ? 0.09 : 0) + (heart ? 0.12 : 0)) }

    /// A matching pictograph can support a feeling the speaker already
    /// declared. It cannot select a different feeling or reverse a veto.
    func supports(_ emotion: CompanionEmotion?) -> Bool {
        guard !symbols.isEmpty, let emotion else { return false }
        let cues: [UInt32]
        switch emotion {
        case .fondness, .heartbeat: return false // require personal semantics
        case .shy, .embarrassment: cues = [0x1F633, 0x1F605, 0x1FAE3]
        case .playful: cues = [0x1F609, 0x1F61C, 0x1F602]
        case .joy, .excitement: cues = [0x1F389, 0x2728, 0x1F604, 0x1F929]
        case .pride: cues = [0x1F60E, 0x1F60F, 0x1F3C6]
        case .anger, .displeasure: cues = [0x1F4A2, 0x1F620, 0x1F621, 0x1F624]
        case .jealousy: cues = [0x1F612, 0x1F928]
        case .hurt, .sadness: cues = [0x1F622, 0x1F62D, 0x1F97A, 0x1F494]
        case .surprise: cues = [0x1F632, 0x1F62E, 0x1F92F]
        case .confusion, .thinking: cues = [0x1F914, 0x1F615, 0x1F9D0]
        case .nervousness: cues = [0x1F630, 0x1F62C]
        case .fatigue: cues = [0x1F634, 0x1F971]
        case .resignation: cues = [0x1F937, 0x1F644]
        case .relaxation: cues = [0x1F60C, 0x1F9D8]
        }
        return !symbols.isDisjoint(with: cues)
    }

    init(_ text: String, roles: [MotionPhrase]) {
        let line = String(text.prefix(1024)).lowercased().replacingOccurrences(of: "’", with: "'")
        let words = Set(line.split { !$0.isLetter }.map(String.init))
        func any(_ terms: [String]) -> Bool { !words.isDisjoint(with: terms) }
        func contains(_ terms: [String]) -> Bool { terms.contains(where: line.contains) }
        let speaker = any(["i", "me", "my", "we", "us"]) || contains(["我", "咱"])
        let addressee = any(["you", "us", "we"]) || contains(["你", "妳", "我們"])
        let connection = any(["with", "together", "beside", "company", "friendship", "love", "adore",
                              "cherish", "mean", "miss", "having", "around", "close", "spending"]) ||
            contains(["和你", "跟你", "陪", "身邊", "一起", "有你", "喜歡", "珍惜", "想念", "愛你", "在乎"])
        let feeling = any(["glad", "lucky", "love", "happy", "happiest", "special", "wonderful", "best",
                           "adore", "cherish", "grateful", "miss", "smile", "safe", "joy", "better", "favorite"]) ||
            contains(["開心", "快樂", "幸福", "幸運", "溫暖", "喜歡", "珍惜", "愛你", "想念", "安心", "美好", "感動"])
        let reported = line.unicodeScalars.contains { $0.value == 34 } || any(["if", "quote", "translate", "example", "emoji", "means", "lyrics", "pretend",
                             "never", "not", "no", "don", "didn", "cannot", "hate", "worst", "sarcasm"]) ||
            contains(["「", "“", "翻譯", "如果", "例如", "假設", "並不", "沒想", "不愛", "不喜歡", "不開心", "討厭"])
        personal = speaker && addressee && connection && feeling && !reported &&
            !roles.contains(.denial) && !roles.contains(.support) && !roles.contains(.explanation)
        let marks = Set(line.unicodeScalars.lazy.filter { $0.properties.isEmoji }.map { $0.value })
        symbols = marks
        heart = !marks.isDisjoint(with: [0x2764, 0x1F495, 0x1F496, 0x1F497, 0x1F493, 0x1F49E,
                                         0x1F49D, 0x1F970, 0x1FA77])
        strong = any(["best", "ever", "really", "so", "truly", "happiest", "favorite", "always"]) ||
            contains(["最", "真的", "好幸福", "特別", "非常", "超級"])
        role = roles.last(where: { $0 != .greeting && $0 != .joke }) ?? roles.last ?? .answer
    }
}

extension CompanionEmotion {
    /// The eight rig channels stay compatible with installed face models.
    var rigExpression: YunaDialogue.Expression {
        switch self {
        case .fondness, .heartbeat, .shy, .pride, .embarrassment: .warm
        case .playful, .joy: .amused
        case .excitement: .excited
        case .surprise: .surprised
        case .confusion, .thinking: .curious
        case .anger, .displeasure, .jealousy, .nervousness: .concerned
        case .sadness, .hurt, .resignation: .sad
        case .fatigue, .relaxation: .calm
        }
    }

    #if !COMPANION_STANDALONE
    var vocalStyle: ProsodyIntelligenceEngine.Style {
        switch self {
        case .fondness, .heartbeat: .affectionate
        case .shy, .embarrassment, .nervousness: .shy
        case .playful: .playful
        case .joy, .pride: .happy
        case .excitement: .excited
        case .anger, .displeasure, .jealousy: .dissatisfied
        case .hurt, .sadness: .hurt
        case .surprise: .surprised
        case .confusion: .confused
        case .fatigue, .resignation: .tired
        case .thinking: .neutral
        case .relaxation: .tender
        }
    }
    #endif
}

/// An event belongs to the heard reply, never to a queued packet or a model
/// completion. Replaying a sample, seeking and changing cameras keep its id.
struct CompanionEmotionSource {
    private var sequence = 0
    private var pending: CompanionEmotionIntent?
    private var heardVoice = false
    var unvoiced: CompanionEmotionIntent? { heardVoice ? nil : pending }
    private var presented: CompanionEmotionIntent?
    private var baseIntensity: Float = 0
    private var startTime: Double = 0
    private var expires = -Double.infinity
    var current: CompanionEmotionIntent? {
        ProcessInfo.processInfo.systemUptime < expires ? presented : nil
    }

    mutating func clear() { pending = nil; presented = nil }
    mutating func prepare(_ intent: CompanionEmotionIntent) {
        presented = nil
        heardVoice = false
        pending = intent
    }

    mutating func suppressPendingEffect() { pending?.noEffect = true }

    /// Text delivery starts when its caption is presented. It has neither
    /// speech beats nor permission to vibrate as a direct touch would.
    mutating func presentText(_ intent: CompanionEmotionIntent) {
        pending = nil
        var event = intent
        event.silent = true
        event.direct = false
        event.accentDelay = nil
        event.voiceElapsed = nil
        publish(event)
    }

    mutating func hear(_ sample: YunaSpeechTrack.Sample) {
        guard var event = pending else {
            // Keep a stable event id while its vocal dynamics follow the
            // player. A seek or a sustained vowel cannot retrigger effects.
            if presented?.direct == false && presented?.silent == false {
                presented?.intensity = min(1, baseIntensity * 0.62 + sample.intensity * 0.38)
                presented?.voiceElapsed = Float(max(0, sample.time - startTime))
            }
            return
        }
        guard sample.beat.level > 0.025 else { return }
        heardVoice = true
        // An introductory greeting can precede the punch line by seconds.
        // Wait for its own voiced clause. The director aligns to the accent.
        if !event.noEffect, let target = event.phrase {
            // RMS looks ahead by 16 ms. A future waveform cannot itself
            // authorize an effect while an alignment marker is still pending.
            guard let heard = sample.phrase else { return }
            if target != heard && (target == .joke || target == .celebration ||
                                   heard == .greeting || heard == .explanation) { return }
        }
        pending = nil
        event.accentDelay = sample.accentDelay
        event.voiceElapsed = 0
        startTime = sample.time
        baseIntensity = event.intensity
        let articulation = max(sample.mouth["V_Open"] ?? 0, sample.beat.emphasis)
        let evidence = 0.55 * sample.intensity + 0.45 * articulation
        event.intensity = min(1, max(0, event.intensity * 0.86 + evidence * 0.14))
        publish(event)
    }

    mutating func publish(_ event: CompanionEmotionIntent) {
        sequence &+= 1
        presented = event
        presented?.id = sequence
        // Speech is invalidated by the player. Captions and touches have no
        // playback clock, so their expression has a bounded presentation.
        if event.direct || event.silent {
            let duration = event.direct ? 1.6 : 1.7 + 1.3 * Double(event.intensity)
            expires = ProcessInfo.processInfo.systemUptime + duration
        } else { expires = .infinity }
    }
}

/// The character speaks for herself. The Dot's personality only scales how far
/// the face and body move. The name is the localized character label, never the
/// user's profile name.
struct YunaPersona: Sendable {
    var name = "Companion"
    var deliveryHint: String?
    var identity: CompanionIdentity?
    var turnDirection = ""
    /// They are asking about her on this turn.
    var asked = false
    /// Private to this device. Set only when the reply is made here.
    var keepsake: String?
    /// What the open camera shows on this turn.
    var sight: String?
    static let seeing = "You are on a live call and can see through their camera. The picture is what it shows right now. Speak about it when it bears on what they say, in one to three short spoken sentences. Do not mention receiving a photo. If something is unclear, say so."
    var spokenLanguage: String?
    private(set) var motionStyle: MotionStyle = .graceful
    private(set) var fallback: YunaDialogue.Expression = .calm
    private(set) var gain: Float = 1

    init() {}

    #if !COMPANION_STANDALONE
    init(personality: DotPersonality?, genome: DotGenome?) {
        let style = personality ?? DotPersonality()
        gain = 0.60 + Float(min(4, max(0, style.expressivity))) * 0.20
        switch style.tone {
        case .playful: motionStyle = .lively
        case .precise: motionStyle = .reserved
        case .direct: motionStyle = .confident
        case .calm: motionStyle = style.expressivity < 2 ? .reserved : .graceful
        case .warm: motionStyle = style.expressivity < 2 || genome?.band(6) == 0 ? .shy : .graceful
        case .curious: motionStyle = style.expressivity >= 2 ? .lively : .shy
        case .balanced:
            if genome?.band(4) == 2 { motionStyle = .confident }
            else if genome?.band(6) == 0 { motionStyle = .shy }
        }
        switch style.tone {
        case .warm, .playful: fallback = .warm
        case .curious: fallback = .curious
        case .balanced where genome?.band(0) == 2: fallback = .curious
        default: fallback = .calm
        }
    }
    #endif

    var instructions: String {
        // Who she is, then where she stands, then this turn. Only the last part varies.
        let turn = [sight, turnDirection, deliveryHint].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        return ["You are \(name), a fictional character.", identity?.prompt(asked: asked), CompanionIdentity.footing, keepsake,
                turn.isEmpty ? nil : "This turn: " + turn, "Spoken form: " + CompanionSpokenText.instruction]
            .compactMap { $0 }.joined(separator: "\n")
    }

    static func asksName(_ input: String) -> Bool {
        input.range(of: #"(?i)\byour name\b|who are you|[你妳]的?(名字|是誰|是谁|叫什麼|叫什么)"#, options: .regularExpression) != nil
    }

    /// Her own life is the subject, in the words people use for that.
    static func asksAbout(_ input: String) -> Bool {
        // A second-person request ("can you help?") is not permission to recite a biography.
        if asksName(input) { return true }
        let questions = [
            #"(?i)\b(?:tell me about yourself|introduce yourself|your (?:life|story|past|family|hobbies|interests|tastes|favou?rite|background|childhood|personality)|(?:do|did|would) you (?:like|love|enjoy|hate|prefer)|where (?:are you from|did you (?:grow up|come from))|how old are you|what (?:are|were|have) you (?:doing|up to|like|been up to))\b"#,
            #"[你妳您](?:自己|最|的|平常|平時|平时|剛剛|刚刚|最近|以前|都|是){0,3}(?:喜歡|喜欢|愛|爱|討厭|讨厌|興趣|兴趣|家鄉|家乡|哪裡人|哪里人|來自|来自|怎麼樣的|怎么样的|幾歲|几岁|在幹嘛|在干嘛|在做什麼|在做什么)|(?:介紹|介绍|說說|说说)(?:一下)?[你妳](?:自己|的故事)"#,
            #"(?:あなた|君)(?:の(?:趣味|好み|出身)|は何が好き)|(?:너|당신)(?:의 취미|는 뭘 좋아)"#
        ]
        return questions.contains { input.range(of: $0, options: .regularExpression) != nil }
    }

    /// For the system's small on-device model, whose reply is shaped by a schema.
    func simpleInstructions(for input: String) -> String {
        let asked = Self.asksAbout(input)
        // The system filter takes some names for impersonation and refuses
        // harmless lines, so she is told hers when it is what they said or asked.
        let named = input.localizedCaseInsensitiveContains(name) || Self.asksName(input)
        return ["You are \(named ? name + ", " : "")talking out loud with someone you get along with.", (identity?.manner).map { "Your manner: " + $0 },
                asked ? (identity?.tastes).map { "Your tastes: " + $0 } : nil, CompanionIdentity.simpleFooting,
                keepsake, sight, turnDirection, deliveryHint, CompanionSpokenText.tongue(of: input).map { "Speak " + $0 + "." }]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var localInstructions: String {
        let emotions = YunaDialogue.emotionNames.joined(separator: ", ")
        return """
        \(instructions) \(CompanionAddress.guide)
        The private control envelope is one JSON object. Only speech is delivered. Apply the spoken-word rules to that field. Start with the address field. Follow it with purpose (the main intent of your reply, one of \(YunaDialogue.purposes.joined(separator: ", "))), emotion, intensity, confidence, salience, noEffect (boolean for your own reply only), speech (string), motion (string). \
        \(YunaDialogue.motionGuide) \
        Choose emotion from \(emotions). \(YunaDialogue.emotionGuide)
        """
    }
}

/// Both local paths retain the same bounded pairs of visible dialogue.
struct YunaHistory: Sendable {
    private var exchanges: [(user: String, speech: String)] = []
    private var lastFeeling: (speech: String, mood: CompanionEmotion)?

    /// Derive turn-taking constraints from real, completed exchanges. Do not
    /// add dialogue to the system message or reuse text across routes.
    func direction(for input: String) -> String {
        guard !exchanges.isEmpty else { return CompanionIdentity.firstWords }
        var cues = [String]()
        if let last = exchanges.last {
            let endings = exchanges.suffix(2).filter { pair in
                pair.speech.last.map { "?？؟".contains($0) } ?? false
            }
            if !endings.isEmpty {
                cues.append("A recent reply ended in a question. Give this turn room to settle without another prompt.")
            }
            if last.speech.count > 80 && input.count < 24 {
                cues.append("Leave more space for the other speaker this turn.")
            }
            if let lastFeeling, lastFeeling.speech == last.speech {
                cues.append("Your previous mood was " + lastFeeling.mood.rawValue + ". Allow it to change with the conversation.")
            }
        }
        return cues.joined(separator: " ")
    }
    #if !COMPANION_STANDALONE
    mutating func restore(_ turns: [LocalTurn]) {
        exchanges.removeAll(keepingCapacity: true)
        for i in stride(from: 0, to: turns.count - 1, by: 2) {
            guard turns[i].role == "user", turns[i+1].role == "assistant" else { continue }
            guard let line = YunaDialogue.parse(turns[i+1].content) else { continue }
            exchanges.append((turns[i].content, line.speech))
        }
        exchanges = Array(exchanges.suffix(4))
        if lastFeeling?.speech != exchanges.last?.speech { lastFeeling = nil }
    }
    #endif
    mutating func append(user: String, reply: YunaDialogue) {
        lastFeeling = reply.emotionIntent.emotion.map { (reply.speech, $0) }
        exchanges.append((user, reply.speech))
        if exchanges.count > 4 { exchanges.removeFirst() }
    }

    var local: [String] {
        exchanges.flatMap { ["User: \($0.user)", "Assistant: \($0.speech)"] }
    }

    /// Small models report every number as its maximum. Named strengths keep a
    /// passing feeling quiet in the voice and the face.
    static let strengths: [String: Double] = ["slight": 0.35, "clear": 0.6, "strong": 0.85]

    static func responseSchema(speaking tongue: String?) throws -> GenerationSchema {
        let response = DynamicGenerationSchema(name: "YunaResponse", properties: [
            .init(name: "address", description: CompanionAddress.guide,
                  schema: .init(type: String.self, guides: [.anyOf(CompanionAddress.allCases.map(\.rawValue))])),
            .init(name: "purpose", description: "The conversational purpose of this reply.",
                  schema: .init(type: String.self, guides: [.anyOf(YunaDialogue.purposes)])),
            .init(name: "emotion", description: "Your own feeling as you say it. Calm only when nothing stirs you.",
                  schema: .init(type: String.self, guides: [.anyOf(YunaDialogue.emotionNames)])),
            .init(name: "strength", description: "How strongly you feel it. Everyday talk is slight.",
                  schema: .init(type: String.self, guides: [.anyOf(["slight", "clear", "strong"])])),
            .init(name: "speech", description: "What you say out loud" + (tongue.map { ", in " + $0 } ?? "") + ".",
                  schema: .init(type: String.self))
        ])
        return try GenerationSchema(root: response, dependencies: [])
    }

    func respond(to prompt: String, persona: YunaPersona) async throws -> YunaDialogue? {
        do {
            if let line = try await ask(prompt, persona: persona, recalling: exchanges) { return line }
        } catch {
            // The system filter sometimes rejects its own harmless draft, and a
            // long history can overflow. One shorter attempt covers both.
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
        }
        try Task.checkCancellation()
        do { return try await ask(prompt, persona: persona, recalling: exchanges.suffix(1)) }
        catch {
            // Her name is the one fact the filter can withhold.
            guard !Task.isCancelled, !(error is CancellationError), YunaPersona.asksName(prompt) else { throw error }
            return YunaDialogue(speech: persona.name, emotion: "calm", intensity: 0.35, persona: persona)
        }
    }

    private func ask(_ prompt: String, persona: YunaPersona, recalling past: some Sequence<(user: String, speech: String)>) async throws -> YunaDialogue? {
        var entries: [Transcript.Entry] = [
            .instructions(.init(segments: [.text(.init(content: persona.simpleInstructions(for: prompt)))], toolDefinitions: []))
        ]
        for exchange in past {
            entries.append(.prompt(.init(segments: [.text(.init(content: exchange.user))])))
            entries.append(.response(.init(assetIDs: [], segments: [.text(.init(content: exchange.speech))])))
        }
        #if !COMPANION_STANDALONE
        let agent = await AgentKit.spoken(for: PersonalSettings.companion, asking: prompt)
        let tools: [any Tool] = agent.map { agent in agent.few.map { AppleAgentTool(tool: $0, session: agent) } } ?? []
        let session = LanguageModelSession(tools: tools, transcript: Transcript(entries: entries))
        #else
        let session = LanguageModelSession(transcript: Transcript(entries: entries))
        #endif
        let reply = try await session.respond(to: prompt, schema: Self.responseSchema(speaking: CompanionSpokenText.tongue(of: prompt)),
                                              options: GenerationOptions(maximumResponseTokens: 256)).content
        return Self.line(reply.jsonString, persona: persona)
    }

    static func line(_ json: String, persona: YunaPersona) -> YunaDialogue? {
        guard var fields = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return nil }
        // A draft can trail off into its own closing brackets.
        if let speech = fields["speech"] as? String {
            fields["speech"] = speech.replacingOccurrences(of: #"(?s)\s*[」”"']?\s*(\}|```).*\z"#, with: "", options: .regularExpression)
        }
        fields["intensity"] = (fields.removeValue(forKey: "strength") as? String).flatMap { strengths[$0] }
        guard let data = try? JSONSerialization.data(withJSONObject: fields) else { return nil }
        return YunaDialogue.parse(String(decoding: data, as: UTF8.self), persona: persona)
    }
}

/// The only part of a generated reply that enters captions, history or speech is
/// the validated speech field. The remaining values drive the rig and prosody.
struct YunaDialogue: Sendable {
    enum Expression: String, CaseIterable, Sendable {
        case calm, warm, curious, concerned, amused, surprised, sad, excited
        /// Project the spoken delivery onto the rig's existing expressions.
        /// This carries no new motion cues or relationship permissions.
        static func delivery(_ emotion: String, fallback: Self) -> Self {
            switch emotion {
            case "happy", "playful", "teasing": .amused
            case "shy", "affectionate", "tender": .warm
            case "hurt": .sad
            case "confused": .curious
            case "dissatisfied": .concerned
            case "tired": .calm
            default: Self(rawValue: emotion) ?? fallback
            }
        }

        var pace: Float {
            switch self {
            case .concerned: 0.89
            case .warm: 0.97
            case .curious: 0.96
            case .amused: 1.06
            case .surprised: 1.04
            case .calm: 0.94
            case .sad: 0.86
            case .excited: 1.10
            }
        }
    }
    let expression: Expression
    let intensity: Float
    let speech: String
    let motion: [MotionAction]
    let emotionIntent: CompanionEmotionIntent
    let address: CompanionAddress?
    static let purposes = MotionPhrase.allCases.map(\.rawValue)
    static let emotionNames = ["calm","warm","curious","concerned"] + CompanionEmotion.allCases.map(\.rawValue)
    static let emotionGuide = "Rate your own feeling, confidence and significance of this turn from 0 to 1. " +
        "Everyday talk carries feeling too: name the one that is really there and keep calm for moments that are truly level. Write speech the way that feeling talks, in its rhythm and word choice, without naming the feeling. " +
        "Keep noEffect true for everyday conversation, explanations, greetings and uncertain moments. " +
        "Use false only when a visual accent adds meaning, including shared humor, mutual affection or a shift of mood. " +
        "Use your own reaction to appreciation, without assuming an obligation to reciprocate. " +
        "Use low intensity for a fleeting feeling, medium for a clear reaction and high for a genuine peak. " +
        "A continuing feeling needs no repeated accent. Speak in character even when noEffect is true."
    static let motionGuide = "Normally leave motion blank. Suggest one cue only when it adds meaning. Steps or turns require a direct request. " +
        MotionRegion.allCases.map { region in
            MotionAction.allCases.filter { $0.region == region }.map(\.rawValue).joined(separator: ",")
        }.joined(separator: " / ")

    init?(speech: String, emotion: String?, intensity: Float?, persona: YunaPersona, motion: String? = nil,
          confidence: Float? = nil, salience: Float? = nil, noEffect: Bool? = nil, address: CompanionAddress? = nil,
          purpose: MotionPhrase? = nil) {
        self.address = address
        let text = CompanionSpokenText.render(speech, name: persona.name, language: persona.spokenLanguage)
        guard !text.isEmpty else { return nil }
        self.speech = text
        self.motion = (motion ?? "").prefix(256).split(separator: "+").prefix(6).compactMap {
            MotionAction(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let label = emotion?.lowercased()
        var intent = CompanionEmotionIntent.reply(text, label: label, intensity: intensity, gain: persona.gain, confidence: confidence,
                               salience: salience, noEffect: noEffect)
        // The model can suggest delivery, never relationship permission.
        // Preserve the existing local reading when a smaller model omits the field.
        if let purpose, intent.confidence >= 0.45, !intent.friendlyAffection {
            intent.phrase = purpose
        }
        emotionIntent = intent
        self.intensity = emotionIntent.intensity
        expression = label.flatMap(Expression.init(rawValue:)) ?? emotionIntent.emotion?.rigExpression ?? persona.fallback
    }

    private struct Envelope: Decodable {
        let speech: String
        let address: CompanionAddress?
        let purpose: MotionPhrase?
        let emotion: String?
        let intensity: Float?
        let motion: String?
        let confidence: Float?
        let salience: Float?
        let noEffect: Bool?
        private enum Keys: String, CodingKey { case address, purpose, speech, emotion, intensity, motion, confidence, salience, noEffect }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            address = try? fields.decode(CompanionAddress.self, forKey: .address)
            purpose = (try? fields.decode(String.self, forKey: .purpose)).flatMap(MotionPhrase.init(rawValue:))
            speech = try fields.decode(String.self, forKey: .speech)
            motion = try? fields.decode(String.self, forKey: .motion)
            emotion = try? fields.decode(String.self, forKey: .emotion)
            intensity = try? fields.decode(Float.self, forKey: .intensity)
            confidence = try? fields.decode(Float.self, forKey: .confidence)
            salience = try? fields.decode(Float.self, forKey: .salience)
            if (fields.contains(.emotion) && emotion == nil) || (fields.contains(.intensity) && intensity == nil) {
                noEffect = true
            } else if fields.contains(.confidence) || fields.contains(.salience) || fields.contains(.noEffect) {
                noEffect = (try? fields.decode(Bool.self, forKey: .noEffect)) ?? true
            } else { noEffect = nil }
        }
    }

    /// Also accept legacy single-line cues and plain replies from smaller local models.
    static func parse(_ raw: String, persona: YunaPersona = .init()) -> Self? {
        var text = CompanionSpokenText.visible(raw)
        if text.range(of: #"(?i)^```(?:json)?\s*\{"#, options: .regularExpression) != nil {
            text = text.replacingOccurrences(of: #"(?i)^```(?:json)?\s*|\s*```$"#, with: "", options: .regularExpression)
        }
        if text.hasPrefix("{") {
            guard let fields = try? JSONDecoder().decode(Envelope.self, from: Data(text.utf8)) else { return nil }
            return Self(speech: fields.speech, emotion: fields.emotion, intensity: fields.intensity, persona: persona, motion: fields.motion,
                        confidence: fields.confidence, salience: fields.salience, noEffect: fields.noEffect, address: fields.address,
                        purpose: fields.purpose)
        }
        var cue: String?
        if text.hasPrefix("["), let end = text.firstIndex(of: "]"), !text[text.index(after: end)...].hasPrefix("(") {
            cue = String(text[..<end].dropFirst())
            text = String(text[text.index(after: end)...])
        }
        return Self(speech: text, emotion: cue, intensity: nil, persona: persona)
    }

}

extension MotionPhrase {
    /// Bound the retained plan to semantic roles. The renderer never receives
    /// a transcript or interprets quoted actions as performance commands.
    static func clauses(_ text: String) -> [Self] {
        let line = text.suffix(2048).replacingOccurrences(of: #"(?<=\d)[.,:](?=\d)"#, with: "_", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)(?<=\p{Han})(?=因為|所以|例如|接著|然後|不過|但是)|(?<=\w)\s+(?=because |for example |but |then )"#,
                                  with: "，", options: .regularExpression)
        var result = [Self](), part = ""
        for c in line + "\n" {
            part.append(c)
            guard "。！？；，：.?!;,:\n".contains(c) else { continue }
            if part.contains(where: { $0.isLetter || $0.isNumber }) { result.append(classify(part)) }
            part = ""
        }
        return result
    }

    static func classify(_ text: String) -> Self {
        let line = text.suffix(256).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let words = " " + line.split { !$0.isLetter }.joined(separator: " ") + " "
        func has(_ phrases: [String]) -> Bool { phrases.contains(where: line.contains) }
        func says(_ phrases: [String]) -> Bool { phrases.contains { words.contains(" " + $0 + " ") } }
        if has(["不難過","不傷心","不擔心","不焦慮","不害怕","不用擔心"]) || says(["not worried","not sad"]) { return .answer }
        let affection = MotionAffection.infer(from: line)
        if affection == .support || has(["擔心","沮喪","好累","撐不住","不開心"]) ||
           says(["i feel sad","i m worried","overwhelmed","i m here for you"]) { return .support }
        if has(["?","？","為什麼","怎麼辦","你覺得","可不可以","能不能","沒錯吧"]) || line.hasSuffix("嗎") ||
           ["why ","how ","what ","when ","which ","where ","could you ","do you "].contains(where: line.hasPrefix) { return .question }
        if [" 嗯 ", " 對 ", " no problem "].contains(words) { return .agreement }
        if words == " 不 " { return .denial }
        if has(["不對","不同意","沒成功","沒有贏","沒贏","沒做到","沒道理","不太好","不是","不一定"]) ||
           says(["i disagree","don t agree","did not","not really","no","not quite"]) { return .denial }
        if affection == .boundary { return .answer }
        if has(["開玩笑","逗你的","哈哈","被我騙到"]) || says(["just kidding","only joking","just teasing","haha"]) { return .joke }
        if has(["想一想","想一下","我想想","讓我想","不確定"]) || says(["let me think","think about it","i wonder"]) { return .thinking }
        if has(["太棒了","成功了","我贏了","做到了","恭喜","好消息","🎉"]) ||
           says(["i made it","we did it","i won","great news","congratulations","i passed"]) { return .celebration }
        if line.hasPrefix("好的") || has(["沒錯","我同意","說得對","有道理","原來如此","對啊"]) ||
           says(["exactly","i agree","that makes sense","you re right","yes","sounds good"]) { return .agreement }
        if has(["舉例","例如","因為","原因是","所以","換句話說","第一步","接著","然後","一方面","兩種選擇"]) ||
           says(["for example","because","the reason","the first step","in other words","on the other hand","two options"]) { return .explanation }
        if ["你好","嗨","晚安","早安","再見"].contains(where: line.hasPrefix) ||
           says(["hello","hi","good morning","good night","goodbye"]) { return .greeting }
        return .answer
    }

    var listener: MotionListenerIntent {
        switch self {
        case .agreement: .agreement
        case .question: .question
        case .celebration: .celebration
        case .support: .support
        default: .neutral
        }
    }
}

extension MotionListenerIntent {
    static func infer(from text: String) -> Self { MotionPhrase.clauses(text).last?.listener ?? .neutral }
}

/// Revisions to a partial recognition are not additional conversational turns.
struct MotionListeningTurn {
    private var previous: (count: Int, phrase: MotionPhrase, size: Int)?
    mutating func observe(_ text: String, final: Bool, context: inout MotionContext) {
        defer { if final { previous = nil } }
        let plan = MotionPhrase.clauses(text)
        guard let phrase = plan.last, final || phrase != .answer || text.count >= 6 else { return }
        let size = text.count(where: { $0.isLetter || $0.isNumber })
        if let previous {
            if previous.phrase == phrase && (previous.count == plan.count || previous.size == size) { return }
            if !final && phrase == .answer && previous.count == plan.count { return }
        }
        previous = (plan.count, phrase, size)
        context.phrase = phrase
        context.phraseRevision &+= 1
        context.listenerIntent = phrase.listener
        context.listenerRevision &+= 1
    }
}

#if !COMPANION_STANDALONE
extension YunaDialogue {
    static func speechGestures(from text: String, intent: SpeechContext.Intent = .conversation) -> [MotionAction] {
        switch intent {
        case .reading, .preview: return []
        case .reassurance: return [.leanIn, .nod]
        case .question: return [.palmsUp, .tilt]
        case .explanation: return [.explain, .nod]
        case .celebration: return [.thumbsUp, .smile]
        case .conversation: break
        }
        guard let phrase = MotionPhrase.clauses(text).first, phrase != .answer else { return [] }
        return phrase == .explanation ? [.explain] : phrase.suggestions
    }
}
#endif

/// Kokoro supplies relative durations for a single language and PCM sample counts
/// for a stitched utterance. In both cases the player owns the time base.
struct YunaVisemeTrack: Sendable {
    typealias Weights = [String: Float]
    struct Segment: Sendable {
        let start: Double
        var end: Double
        let weights: Weights
        var overlap: Double { min(0.045, (end - start) * 0.42) }
    }
    private let segments: [Segment]
    var count: Int { segments.count }

    init(segments: [Segment]) { self.segments = segments }

    init?(phones: [String], frames: [Int64], duration: Double) {
        guard duration.isFinite, duration > 0, phones.count == frames.count,
              frames.allSatisfy({ (0...2_160_000).contains($0) }) else { return nil }
        let total = frames.reduce(0.0) { $0 + Double($1) }
        guard total > 0 else { return nil }
        var track: [Segment] = []
        var elapsed = 0.0
        for (phone, length) in zip(phones, frames) where length > 0 {
            elapsed += Double(length)
            let end = elapsed / total * duration
            // Kokoro tokenizes stress before the vowel, and tone / length after it.
            // Carry those frames into the vowel instead of inserting a mouth closure.
            if ["ˈ", "ˌ"].contains(phone) { continue }
            if !track.isEmpty, ["1", "2", "3", "4", "5", "ː", "̃", "ʰ"].contains(phone) {
                track[track.count - 1].end = end
                continue
            }
            let weights = Self.weights(for: phone)
            if track.last?.weights == weights {
                track[track.count - 1].end = end
            } else {
                track.append(Segment(start: track.last?.end ?? 0, end: end, weights: weights))
            }
        }
        guard track.contains(where: { !$0.weights.isEmpty }) else { return nil }
        segments = track
    }

    /// No incremental animation clock. Dropped frames, seeks, or a change of
    /// render rate must all land at the same place in the utterance.
    func sample(at time: Double) -> [String: Float] {
        guard time.isFinite, time >= 0 else { return [:] }
        var lower = 0, upper = segments.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if time < segments[mid].end { upper = mid } else { lower = mid + 1 }
        }
        guard lower < segments.count else { return [:] }
        let current = segments[lower]
        let early = time - current.start < current.end - time
        let neighbor = early ? lower - 1 : lower + 1
        guard segments.indices.contains(neighbor) else { return current.weights }
        let other = segments[neighbor]
        let overlap = min(current.overlap, other.overlap)
        let delta = early ? time - current.start : current.end - time
        guard delta < overlap else { return current.weights }
        let x = Float(0.5 - 0.5 * delta / overlap)
        let mix = x * x * (3 - 2 * x)
        var blended = current.weights.mapValues { (1 - mix) * $0 }
        for (name, weight) in other.weights { blended[name, default: 0] += mix * weight }
        return blended
    }

    /// Bundled English Kokoro IPA and Mandarin pinyin.json tokens. The latter
    /// also uses individual Han characters to encode compound finals.
    static func weights(for phone: String) -> Weights {
        guard let c = phone.first else { return [:] } // Padding, silence or unavailable timing.
        switch c {
        case _ where "pbmㄅㄆㄇ".contains(c):
            return ["V_Explosive": 1]
        case _ where "fvㄈ".contains(c):
            return ["V_Dental_Lip": 0.85]
        case _ where "θð".contains(c):
            return ["V_Tongue_Out": 0.54, "V_Lip_Open": 0.25]
        case _ where "tdnlɾㄉㄊㄋㄌ".contains(c):
            return ["V_Tongue_up": 0.63, "V_Lip_Open": 0.21]
        case _ where "kɡgŋㄍㄎ".contains(c):
            return ["V_Tongue_Raise": 0.51, "V_Open": 0.16]
        case _ where "ʃʒʧʤㄓㄔㄕ十".contains(c):
            return ["V_Affricate": 0.72, "V_Tight": 0.22, "V_Tongue_up": 0.32]
        case _ where "szʣʦʥʨㄐㄑㄒㄗㄘㄙㄭ".contains(c):
            return ["V_Affricate": 0.52, "V_Wide": 0.18, "V_Tongue_Narrow": 0.47]
        case _ where "ɹrɚɝɜㄖㄦ".contains(c):
            return ["V_Tight": 0.31, "V_Tongue_up": 0.48, "V_Open": 0.19]
        case _ where "uʊwㄨㄩ云瓮".contains(c):
            return ["V_Tight_O": 0.74, "V_Tight": 0.22, "V_Tongue_Raise": 0.19]
        case _ where "oOɔɒWYㄛㄡ中用又我".contains(c):
            return ["V_Tight_O": 0.59, "V_Open": 0.25, "V_Tongue_Lower": 0.17]
        case _ where "iɪᵻjyㄧ阴应".contains(c):
            return ["V_Wide": 0.63, "V_Lip_Open": 0.14, "V_Tongue_Raise": 0.33]
        case _ where "eɛæAㄝㄟ言月元为".contains(c):
            return ["V_Wide": 0.46, "V_Open": 0.36, "V_Tongue_Narrow": 0.19]
        case _ where "aɑɐʌIㄚㄞㄢㄤ压阳穵外万王".contains(c):
            return ["V_Open": 0.74, "V_Tongue_Lower": 0.41]
        case _ where "ㄠ要".contains(c):
            return ["V_Open": 0.49, "V_Tight_O": 0.23, "V_Tongue_Lower": 0.28]
        case _ where "əᵊhʔㄏㄜㄣㄥ文".contains(c):
            return ["V_Lip_Open": 0.28, "V_Open": 0.17]
        default: return [:] // Pauses and unrecognized phones.
        }
    }
}

/// The same mono PCM scheduled for playback drives the face, breath and hand
/// accents. A buffer boundary can fall inside a vowel. Sample both neighbours
/// instead of restarting an envelope. Loudness never opens the mouth: the lips
/// come from timed phones (CompanionLipSync) or the neural face.
struct YunaSpeechTrack {
    struct Sample {
        let time: Double
        let beat: SpeechBeat
        let mouth: [String: Float]
        let emotion: String
        let intensity: Float
        /// Timed lip shape. Nil while this instant has no alignment.
        var lips: [String: Float]? = nil
        var phrase: MotionPhrase? = nil
        var phraseRevision: Int = 0
        var tempo: Float?
        var accentDelay: Float?
        var caption: String? = nil
    }

    #if !COMPANION_STANDALONE
    /// A vocal plan advances in voiced time. Internal pauses and appended
    /// silence are already in the player clock and must not stretch the plan.
    private struct Delivery {
        let plan: ContextualVocalExpressionPlanner.Timeline
        let hop: Int
        let voiced: [Int]
        let span: Int
        let accents: [(sample: Int, strength: Float)]

        init(plan: ContextualVocalExpressionPlanner.Timeline, pcm: [Float], rate: Int,
             streamed: Bool, previous: Delivery?) {
            self.plan = plan
            let hop = max(1, rate / 100)
            self.hop = hop
            var voiced = [previous?.voiced.last ?? 0]
            for i in stride(from: 0, to: pcm.count, by: hop) {
                let window = pcm[i..<min(i + hop, pcm.count)]
                let active = vDSP.rootMeanSquare(window) > 0.0025
                voiced.append(voiced[voiced.count - 1] + (active ? window.count : 0))
            }
            self.voiced = voiced
            let estimate = plan.duration.isFinite ? min(300, max(0, plan.duration)) : 0
            let span = streamed ? max(1, Int(estimate * Double(rate))) : max(1, voiced.last ?? 0)
            self.span = span
            var peaks: [(Int, Float)] = []
            var cursor = 0
            for beat in plan.beats where beat.phase.isFinite {
                let strength = beat.point.emphasis + 0.20 * max(0, beat.point.lift)
                guard strength >= 0.18 else { continue }
                let target = Int(max(0, min(1, beat.phase)) * Float(span))
                guard target >= voiced[0] else { continue }
                while cursor + 1 < voiced.count && voiced[cursor + 1] <= target { cursor += 1 }
                // For an ongoing codec stream the next packet may not yet
                // exist. Estimate only the unrendered portion of the phrase.
                let at = min(pcm.count, cursor * hop) + target - voiced[cursor]
                peaks.append((at, strength))
                if streamed && at > pcm.count + rate * 2 { break }
            }
            accents = peaks
        }

        func heard(at offset: Int) -> Int {
            let i = min(voiced.count - 2, offset / hop)
            return min(voiced[i + 1], voiced[i] + offset - i * hop)
        }

        func point(at offset: Int) -> ContextualVocalExpressionPlanner.Point {
            plan.sample(at: Float(heard(at: offset)) / Float(span))
        }

        func accentDelay(at offset: Int, rate: Int) -> Float? {
            var best: Float = 0
            var delay: Float?
            for peak in accents where peak.sample >= offset {
                let dt = Float(peak.sample - offset) / Float(rate)
                if dt > 1.2 { break }
                let score = peak.strength / (1 + 0.33 * dt)
                if score > best { best = score; delay = dt }
            }
            return delay
        }
    }
    #endif

    private struct Clip {
        let start: Int
        let pcm: [Float]
        let phones: YunaVisemeTrack?
        let breath: Float
        let terminal: Bool
        let emotion: String
        let intensity: Float
        #if !COMPANION_STANDALONE
        var delivery: Delivery?
        var subtitles: CompanionCaptionClock?
        #endif
        var end: Int { start + pcm.count }
    }

    private let rate: Int
    private var clips: [Clip] = []
    private(set) var end = 0
    init(sampleRate: Int) { rate = sampleRate }

    private var clauses = [MotionPhrase]()
    private var markers = [(at: Int, phrase: MotionPhrase?)]()
    private var quiet = 0, voiced = 0

    #if !COMPANION_STANDALONE
    private static func captionPlan(_ text: String) -> ContextualVocalExpressionPlanner.Timeline? {
        guard !text.isEmpty else { return nil }
        let units = CompanionCaption.segments(text).reduce(0) { $0 + $1.weight }
        return .init(style: .neutral, gain: 1, duration: max(0.2, Double(units) / 12), beats: [])
    }

    mutating func append(_ chunk: SpeechChunk, pcm: [Float], phones: YunaVisemeTrack?, emotion: String, intensity: Float) {
        guard !pcm.isEmpty, rate > 0 else { return }
        let previous = chunk.continuation ? clips.last?.delivery : nil
        let pending = chunk.continuation ? clips.last?.subtitles : nil
        append(pcm, phones: phones, emotion: emotion, intensity: intensity,
               breath: chunk.prosody.breath ?? 0, endsPhrase: chunk.endsPhrase,
               text: chunk.continuation ? "" : chunk.text,
               allowsMotion: chunk.prosody.intent != .reading && chunk.prosody.intent != .preview)
        if let plan = chunk.delivery ?? previous?.plan ?? Self.captionPlan(chunk.text) {
            let delivery = Delivery(plan: plan, pcm: pcm, rate: rate,
                streamed: chunk.continuation || !chunk.endsPhrase, previous: previous)
            let clock = pending ?? CompanionCaptionClock(text: chunk.caption ?? chunk.text,
                modelText: chunk.text, plan: plan, duration: delivery.span)
            if chunk.endsPhrase { clock.finish(samples: delivery.voiced.last ?? 0) }
            clips[clips.count - 1].delivery = delivery
            clips[clips.count - 1].subtitles = clock
        }
    }
    #endif

    mutating func append(_ pcm: [Float], phones: YunaVisemeTrack?, emotion: String, intensity: Float,
                         breath: Float = 0, endsPhrase: Bool = true, text: String = "", allowsMotion: Bool = true) {
        guard !pcm.isEmpty, rate > 0 else { return }
        if !text.isEmpty || !allowsMotion || clips.last?.terminal != false {
            markers.append((end, nil))
            clauses = allowsMotion ? MotionPhrase.clauses(text).reversed() : []
            quiet = rate
            voiced = rate
        }
        // Consume a clause on real voiced re-entry. A codec packet boundary
        // or an unchanging loud vowel cannot manufacture another gesture.
        let hop = max(1, rate / 100)
        for start in stride(from: 0, to: pcm.count, by: hop) {
            guard !clauses.isEmpty else { break }
            let frame = pcm[start..<min(pcm.count, start + hop)]
            if vDSP.rootMeanSquare(frame) > 0.005 {
                if quiet >= rate / 15 && voiced >= rate / 8 {
                    markers.append((end + start, clauses.popLast()))
                    voiced = 0
                }
                voiced += frame.count
                quiet = 0
            } else { quiet += frame.count }
        }
        clips.append(Clip(start: end, pcm: pcm, phones: phones,
                          breath: breath.isFinite ? min(1, max(0, breath)) : 0, terminal: endsPhrase, emotion: emotion,
                          intensity: intensity.isFinite ? min(1, max(0, intensity)) : 0))
        end += pcm.count
    }

    /// Only the listener's position makes a packet old. The player decides how
    /// far ahead it buffers, so a packet count says nothing about what was heard.
    mutating func discard(before time: Double) {
        guard time.isFinite, rate > 0 else { return }
        let heard = Int(min(Double(end), max(0, time) * Double(rate)))
        let kept = clips.firstIndex { $0.end + rate / 2 >= heard } ?? max(0, clips.count - 1)
        guard kept > 0 else { return }
        clips.removeFirst(kept)
        while markers.count > 1 && markers[1].at <= clips[0].start { markers.removeFirst() }
    }

    /// Bound body inference to the approved gesture, even if the queued
    /// audio contains a long paragraph. All indices are presentation samples.
    func motionWindow(at time: Double, after last: Int) -> (start: Int, pcm: [Float], terminal: Bool)? {
        guard rate > 0, time.isFinite, time >= 0, time < Double(end)/Double(rate),
              let first = clips.first else { return nil }
        let now = Int(time * Double(rate))
        guard last < now + rate / 3 else { return nil }
        let start = max(first.start, last, now - rate / 4)
        let stop = min(end, now + rate * 3 / 4)
        guard stop > start else { return nil }
        var samples: [Float] = []
        var terminal = false
        for clip in clips {
            let a = max(0, start - clip.start), b = min(clip.pcm.count, stop - clip.start)
            guard b > a else { continue }
            samples.append(contentsOf: clip.pcm[a..<b])
            terminal = b == clip.pcm.count && clip.terminal
        }
        return samples.isEmpty ? nil : (start, samples, terminal)
    }

    func sample(at time: Double) -> Sample? {
        guard time.isFinite, time >= 0, rate > 0, time < Double(end) / Double(rate) else { return nil }
        let center = Int((time * Double(rate)).rounded())
        guard let clip = clips.last(where: { $0.start <= center && $0.end > center }) else { return nil }
        let ms = max(1, rate / 1000)
        func power(_ from: Int, _ to: Int) -> Float {
            var total: Float = 0
            var count = 0
            for item in clips {
                let a = max(0, center + from * ms - item.start)
                let b = min(item.pcm.count, center + to * ms - item.start)
                guard a < b else { continue }
                var sum: Float = 0
                item.pcm.withUnsafeBufferPointer { samples in
                    vDSP_svesq(samples.baseAddress! + a, 1, &sum, vDSP_Length(b-a))
                }
                count += b - a
                total += sum
            }
            return count > 0 && total.isFinite ? sqrt(total / Float(count)) : 0
        }
        func unit(_ v: Float) -> Float { min(1, max(0, v)) }
        let rms = power(-12, 16)
        let prior = power(-158, -28)
        let recent = power(-74, 16)
        let level = unit((rms - 0.001) * 6.5)
        let emphasis = unit((rms - 1.14 * prior - 0.004) / max(0.032, prior)) * unit(level * 3.5)
        let quiet = 1 - unit((recent - 0.001) * 105)
        // A plan can shape the strength of a breath, never insert one in
        // voiced speech or claim that its exact onset came from the model.
        var beat = SpeechBeat(level: level, emphasis: emphasis, breath: quiet * (0.91 + 0.09 * clip.breath))
        var contour: Float = 1
        var tempo: Float?
        var accentDelay: Float?
        var caption: String?
        #if !COMPANION_STANDALONE
        if let delivery = clip.delivery {
            let offset = center - clip.start
            caption = clip.subtitles?.caption(heard: delivery.heard(at: offset))
            let point = delivery.point(at: offset)
            let voiced = unit(level * 4.5)
            beat.emphasis = max(emphasis, unit(point.emphasis + 0.16 * point.lift) * voiced)
            beat.breath = quiet * (0.88 + 0.12 * unit(point.breath))
            contour += voiced * (point.gain - 1 + 0.12 * point.brightness + 0.09 * point.lift)
            if !delivery.plan.beats.isEmpty {
                let cadence = Float(delivery.plan.beats.count) * Float(rate) / Float(delivery.span)
                tempo = min(10, max(0, cadence * point.tempo))
            }
            accentDelay = delivery.accentDelay(at: offset, rate: rate)
        }
        #endif
        let mouth: [String: Float]
        if let phones = clip.phones {
            // A measured /p b m/ closure is authoritative even at zero RMS.
            mouth = phones.sample(at: Double(center - clip.start) / Double(rate))
        } else { mouth = [:] }
        let gain = clip.intensity * contour * (0.87 + 0.13 * unit(recent * 9) + 0.12 * beat.emphasis)
        let cue = markers.last { $0.at <= center }
        return Sample(time: time, beat: beat, mouth: mouth, emotion: clip.emotion, intensity: unit(gain),
                      phrase: cue?.phrase, phraseRevision: (cue?.at ?? -1) + 1,
                      tempo: tempo, accentDelay: accentDelay, caption: caption)
    }
}

#if !COMPANION_STANDALONE
/// A session keeps local turns isolated, even while switching providers.
/// No Dot journal, memory retrieval, workspace transcript or file archive.
@MainActor struct CompanionRoutes {
    let local: CompanionExperience.DeviceReply?
    let remote: CompanionExperience.RemoteReply?
    let allowsDevice: Bool
    /// Apple's model ignores a written envelope and would speak its labels. Its
    /// spoken turns go through the schema in `YunaHistory` instead.
    let guided: Bool

    init() {
        guided = !LocalModel.enabled && AppleModel.available
        let provider = CustomProvider.selected
        let policy = IntelligencePolicy.current, talk = UUID()
        allowsDevice = policy != .cloudOnly && ManagedAccess.current == .unmanaged && !ServiceRegion.unavailable
        if LocalModel.enabled {
            local = { instruction, prompt, history, image, progress in
                guard LocalModel.enabled, LocalModel.selected != nil else { throw HybridRuntime.needsCloud }
                return try await AgentRuntime.$session.withValue(AgentKit.spoken(for: PersonalSettings.companion, asking: prompt)) {
                    try await HybridRuntime.local(instruction: instruction, history: history,
                        prompt: prompt, images: image.map { [$0] } ?? [], mode: "voice", deviceOnly: true, update: progress)
                }
            }
        } else if AppleModel.available {
            local = { instruction, prompt, history, image, progress in
                try HybridRuntime.checkDevice()
                return try await AgentRuntime.$session.withValue(AgentKit.spoken(for: PersonalSettings.companion, asking: prompt)) {
                    try await AppleModel.generate(instruction: instruction, history: history, prompt: prompt,
                        images: image.map { [$0] } ?? [], mode: "voice", update: progress)
                }
            }
        } else { local = nil }

        if let provider {
            remote = { instruction, prompt, history, image, connected in
                try HybridRuntime.checkDevice()
                guard !HybridRuntime.offline, provider == CustomProvider.selected else { throw CancellationError() }
                let input = CustomProvider.Prompt(instruction: instruction, history: history, text: prompt,
                                                  images: image.map { [$0] } ?? [], mode: "voice")
                let agent = AgentKit.spoken(for: PersonalSettings.companion, asking: prompt)
                return try await HybridRuntime.acting(as: PersonalSettings.companion, in: talk) {
                    try await CustomProvider.routed { service in
                        if let agent { return try await service.converse(input, agent) { prefix in await connected(prefix) } }
                        return try await service.complete(input) { prefix in await connected(prefix) }
                    }
                }
            }
        } else if policy != .onDeviceOnly {
            remote = { instruction, prompt, history, image, connected in
                guard !HybridRuntime.requiresDevice else { throw HybridRuntime.needsCloud }
                let api = ChatAPI()
                var turns = history.enumerated().map { i, entry in
                    let user = i.isMultiple(of: 2)
                    return LocalTurn(role: user ? "user" : "assistant",
                                     content: String(entry.dropFirst(user ? 6 : 11)))
                }
                var current = LocalTurn(role: "user", content: prompt)
                var photos: ChatAttachments?
                if let image {
                    let account = try await api.json("auth/me")
                    guard let owner = Service.accountID(account) else { throw HybridRuntime.needsCloud }
                    let file = LocalAttachment(name: "photo.jpg", mime: "image/jpeg", size: image.count)
                    current.files = [file]
                    photos = ChatAttachments(owner: owner, folder: FileManager.default.temporaryDirectory,
                                             memory: [file.id: image])
                }
                turns.append(current)
                var response = ""
                try await api.stream(turns, instruction: instruction, temporary: true,
                                     attachments: photos, dot: true) { event in
                    let delta = (event["choices"] as? [Object])?.first?["delta"] as? Object
                    if let text = delta?["content"] as? String { response += text }
                    connected(response)
                }
                return response
            }
        } else { remote = nil }
    }
}
#endif

/// Scalar positions match the speech planner. Break only at a word, punctuation
/// or grapheme boundary. A complete caption is the smallest unit of animation.
struct CompanionCaption: Equatable {
    let text: String
    let start: Int
    let end: Int
    let weight: Int

    static func segments(_ text: String) -> [Self] {
        var result = [Self]()
        var line = "", width = 0, offset = 0, start = 0
        func flush() {
            let value = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty {
                result.append(Self(text: value, start: start, end: offset, weight: width))
            }
            line = ""
            width = 0
            start = offset
        }
        var word = ""
        func emit() {
            guard !word.isEmpty else { return }
            let cost = word.count
            if width + cost > 40 && width > 0 { flush() }
            line += word
            width += cost
            offset += word.unicodeScalars.count
            word = ""
        }
        var boundaries = Set<String.Index>()
        if text.count > 19 && text.unicodeScalars.contains(where: { $0.value >= 0x2E80 }) {
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = text
            tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
                boundaries.insert(range.lowerBound)
                return true
            }
        }
        for i in text.indices {
            let ch = text[i]
            let wide = ch.unicodeScalars.contains { $0.value >= 0x2E80 }
            if !wide && (ch.isLetter || ch.isNumber || "'’–-".contains(ch)) {
                word.append(ch)
                if word.count >= 36 { emit() }
                continue
            }
            emit()
            if ch.isWhitespace && width == 0 { offset += ch.unicodeScalars.count; start = offset; continue }
            if width >= 39 && !ch.isPunctuation || width >= 32 && boundaries.contains(i) { flush() }
            line.append(ch)
            offset += ch.unicodeScalars.count
            width += wide ? 2 : 1
            let next = text.index(after: i)
            if ch.isPunctuation && next < text.endIndex && "。！？!?….".contains(text[next]) { continue }
            if ch.isNewline || ("。！？!?….".contains(ch) && width >= 7) ||
                ("，,、；;：:—".contains(ch) && width >= 13) { flush() }
        }
        emit()
        flush()
        return result
    }
}

#if !COMPANION_STANDALONE
/// Shared across packets from a single synthesis request. Only voiced time
/// advances the cue. The final packet supplies the measured duration.
private final class CompanionCaptionClock {
    private let cues: [(text: String, phase: Float)]
    private var duration: Int
    private var current = 0

    init(text: String, modelText: String, plan: ContextualVocalExpressionPlanner.Timeline, duration: Int) {
        self.duration = duration
        let parts = CompanionCaption.segments(text)
        let total = max(1, parts.reduce(0) { $0 + $1.weight })
        var weight = 0
        let aligned = text.unicodeScalars.count == modelText.unicodeScalars.count
        var beat = 0
        cues = parts.map { part in
            while beat < plan.beats.count && plan.beats[beat].end <= part.start { beat += 1 }
            let estimate = Float(weight) / Float(total)
            let phase = aligned && beat > 0 ? plan.beats[beat - 1].endPhase : estimate
            weight += part.weight
            return (part.text, phase.isFinite && phase > 0 && phase < 1 ? phase : estimate)
        }
    }

    func finish(samples: Int) { duration = max(1, samples) }

    func caption(heard: Int) -> String? {
        guard heard > 0, !cues.isEmpty else { return nil }
        let phase = Float(heard) / Float(duration)
        // Once visible, a cue cannot rewind when the estimate is corrected.
        while current + 1 < cues.count && phase >= cues[current + 1].phase { current += 1 }
        return cues[current].text
    }
}
#endif
