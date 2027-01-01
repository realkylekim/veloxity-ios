import Foundation

/// How the Companion's own voice carries a feeling. Every dose was rendered and
/// measured on this speaker. Half as much again
/// drops words and drifts into someone else, so treat these as ceilings.
struct CompanionDelivery: Sendable {
    typealias Style = ContextualVocalExpressionPlanner.Style

    /// Who is speaking, and how she sounds at rest.
    static let embedding = "CompanionVoice.embedding.npy"

    static let loudest: Float = -20.5

    let controls: [String: Float]

    /// Publisher's unit is UTF-8 bytes a second. The stock pace rushes this
    /// speaker and cuts Mandarin sentences short.
    /// A reply of a word or two can fall silent unless it is given more time.
    static func pace(mandarin: Bool, bytes: Int = .max) -> Float { mandarin ? 0.70 : bytes < 20 ? 0.69 : 0.88 }

    init(style: Style, intensity: Float, mandarin: Bool, confused: Bool = false, whisper: Float = 0) {
        let recipe = Self.recipe(confused ? .neutral : style)
        let amount = intensity.isFinite ? 0.65 + 0.35 * min(1, max(0, intensity)) : 0.65
        // English lifts much further than Mandarin for the same dose.
        let lift: Float = switch style {
        case .excited, .surprised: mandarin ? 1.25 : 0.72
        case .playful: mandarin ? 1.25 : 1
        case .hurt: mandarin ? 1.17 : 1
        default: 1
        }
        let dose = amount * lift
        var result = recipe.feeling.mapValues { $0 * dose }
        if confused { result["emotions.confused"] = 1.4 * amount }
        // Rests on the reference's own pitch. Lively feelings raise it by
        // themselves, so they start lower.
        result["pitch.pitch"] = mandarin ? recipe.pitch.mandarin : recipe.pitch.other
        if mandarin {
            // The reference speaks English. This gives her native Mandarin
            // sounds. Stronger doses replace the speaker.
            result["mandarin.cmn"] = 1.2
        }
        if whisper > 0 { result["delivery.whisper"] = min(1.2, max(result["delivery.whisper"] ?? 0, whisper)) }
        controls = result
    }

    private typealias Recipe = (feeling: [String: Float], pitch: (mandarin: Float, other: Float))

    private static func recipe(_ style: Style) -> Recipe {
        let valence = "mood.valence", arousal = "mood.arousal", dominance = "mood.dominance"
        let precise = "mood.articulation", lively = "expressive.expressive", casual = "delivery.conversational"
        switch style {
        case .neutral:
            return ([casual: 1, valence: 0.8, arousal: 0.3, lively: 1], (0.6, 0.4))
        case .gentle:
            return (["emotions.adoring": 1.1, "emotions.serene": 1.1, valence: 1, casual: 1], (0.5, 0.4))
        case .intimate:
            return (["emotions.adoring": 1.3, "emotions.serene": 1.3, valence: 0.9, casual: 1.2, "delivery.whisper": 0.25], (0.5, 0.4))
        case .bashful:
            return (["emotions.embarrassed": 1.4, "emotions.cute": 0.6, valence: 0.7, casual: 1.2], (0.4, 0.3))
        case .sweet:
            return (["emotions.cute": 0.9, "emotions.adoring": 1, valence: 1.2, casual: 1], (0.3, 0.1))
        case .playful:
            return (["emotions.happy": 0.8, "emotions.cute": 0.8, valence: 0.9, lively: 1.6, casual: 1.2], (0.1, -0.3))
        case .flirting:
            return (["emotions.adoring": 1.2, "emotions.cute": 0.6, valence: 1, lively: 1.2, casual: 1.2], (0.3, 0.1))
        case .serious:
            return (["emotions.serene": 1.4, dominance: 0.8, precise: 0.7, arousal: -0.3], (0.5, 0.5))
        case .cool:
            return (["emotions.serene": 2.2, arousal: -0.6, dominance: 0.5], (0.5, 0.5))
        case .proud:
            return (["emotions.proud": 1.2, valence: 0.9, dominance: 0.5, lively: 1], (0.3, 0.1))
        case .displeased:
            return (["emotions.angry": 1.5, dominance: 0.5, precise: 0.5, lively: 0.6], (0.2, 0))
        case .hurt:
            return (["emotions.sad": 3.4, arousal: -0.8, dominance: -0.6], (0.5, 0.4))
        case .surprised:
            return (["emotions.surprised": 1.4, arousal: 0.6, lively: 1.6], (0, -0.3))
        case .excited:
            return (["emotions.happy": 1.6, valence: 1.2, arousal: 0.5, lively: 1.3], (0.1, -0.4))
        }
    }
}
