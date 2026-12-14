import Foundation

// MARK: - Model Tier & Sampling Profiles

enum ModelTier: String, CaseIterable, Sendable {
    case appleFoundation
    case localNano        // <= 1.0B (SmolLM2 135M/360M, Qwen2.5 0.5B, Qwen3 0.6B)
    case localSmall       // 1.1B – 3.2B (Qwen3.5 2B, Llama 3.2 1B/3B, SmolLM3 3B)
    case localMedium      // 3.3B – 6.5B (Qwen3.5 4B, DeepSeek-Qwen3.5 4B, Gemma3 4B, Phi-3)
    case localLarge       // >= 7.0B (Qwen3.5 9B, Llama 8B+, Mistral 7B+)
    case cloud

    var isCompactLocal: Bool {
        switch self {
        case .appleFoundation, .localNano, .localSmall:
            return true
        case .localMedium, .localLarge, .cloud:
            return false
        }
    }

    var systemTokenBudget: Int {
        switch self {
        case .localNano: return 260
        case .localSmall: return 460
        case .appleFoundation: return 680
        case .localMedium: return 780
        case .localLarge: return 1100
        case .cloud: return 1650
        }
    }

    var maxRecentTurns: Int {
        switch self {
        case .localNano: return 6
        case .appleFoundation: return 8
        case .localSmall: return 10
        case .localMedium: return 14
        case .localLarge: return 20
        case .cloud: return 32
        }
    }

    var maxMemorySnippets: Int {
        switch self {
        case .localNano: return 0
        case .appleFoundation: return 1
        case .localSmall: return 2
        case .localMedium: return 3
        case .localLarge: return 4
        case .cloud: return 6
        }
    }

    var includesFewShotExamples: Bool {
        switch self {
        case .localNano, .localSmall, .appleFoundation, .localMedium:
            return true
        case .localLarge, .cloud:
            return false
        }
    }

    static func classify(route: DotContext.Route, modelName: String? = nil, contextLength: Int? = nil) -> ModelTier {
        switch route {
        case .apple:
            return .appleFoundation
        case .cloud:
            return .cloud
        case .provider:
            guard let modelName, !modelName.isEmpty else { return .cloud }
            let inferred = classifyLocalName(modelName, contextLength: contextLength)
            return inferred == .cloud ? .cloud : inferred
        case .local:
            return classifyLocalName(modelName ?? "", contextLength: contextLength)
        }
    }

    static func classifyLocalName(_ name: String, contextLength: Int? = nil) -> ModelTier {
        let lower = name.lowercased()
        if let billions = extractParameterBillions(from: lower) {
            if billions <= 1.0 { return .localNano }
            if billions <= 3.2 { return .localSmall }
            if billions <= 6.5 { return .localMedium }
            return .localLarge
        }
        if lower.contains("135m") || lower.contains("360m") || lower.contains("500m") {
            return .localNano
        }
        if let contextLength, contextLength <= 2048 {
            return .localSmall
        }
        return .localSmall
    }

    private static func extractParameterBillions(from lower: String) -> Double? {
        // Match patterns like "0.5b", "0.6b", "2b", "4b", "9b", "135m", "360m"
        let pattern = #"(?:^|[^0-9a-z])(\d+(?:\.\d+)?)\s*(b|m)(?:[^0-9a-z]|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(lower.startIndex..<lower.endIndex, in: lower)
        let matches = regex.matches(in: lower, range: range)
        for match in matches {
            guard match.numberOfRanges >= 3,
                  let numRange = Range(match.range(at: 1), in: lower),
                  let unitRange = Range(match.range(at: 2), in: lower),
                  let val = Double(lower[numRange]) else { continue }
            let unit = lower[unitRange]
            return unit == "m" ? val / 1000.0 : val
        }
        return nil
    }
}

struct SamplingProfile: Equatable, Sendable {
    let temperature: Float
    let topK: Int32
    let topP: Float
    let minP: Float
    let repeatPenalty: Float
    let frequencyPenalty: Float
    let presencePenalty: Float
    let repeatLastN: Int32
    let greedy: Bool

    static let deterministic = SamplingProfile(
        temperature: 0,
        topK: 1,
        topP: 1.0,
        minP: 0.0,
        repeatPenalty: 1.05,
        frequencyPenalty: 0.0,
        presencePenalty: 0.0,
        repeatLastN: 64,
        greedy: true
    )

    static func resolve(
        tier: ModelTier,
        mode: String,
        effort: String,
        voice: Bool,
        tone: DotPersonality.Tone? = nil,
        intent: ConversationalTurnAnalyzer.Intent = .casualChitchat
    ) -> SamplingProfile {
        if ["title", "completion", "study", "summary"].contains(mode) {
            return .deterministic
        }

        let isAnalytical = effort == "high" || effort == "ultra" || (tone == .precise && intent == .factualOrTask)
        let baseTemp: Float
        let minP: Float
        let topP: Float
        let topK: Int32
        let repeatPenalty: Float

        if isAnalytical {
            baseTemp = tier == .localNano ? 0.30 : 0.36
            minP = 0.05
            topP = 0.86
            topK = 36
            repeatPenalty = 1.09
        } else if voice || mode == "voice" {
            switch tier {
            case .localNano:
                baseTemp = 0.62
                minP = 0.08
                topP = 0.88
                topK = 32
                repeatPenalty = 1.16
            case .localSmall, .appleFoundation:
                baseTemp = 0.70
                minP = 0.06
                topP = 0.90
                topK = 40
                repeatPenalty = 1.14
            case .localMedium:
                baseTemp = 0.74
                minP = 0.05
                topP = 0.91
                topK = 44
                repeatPenalty = 1.12
            case .localLarge, .cloud:
                baseTemp = 0.76
                minP = 0.04
                topP = 0.92
                topK = 50
                repeatPenalty = 1.10
            }
        } else {
            // Natural text conversation
            switch tier {
            case .localNano:
                baseTemp = 0.60
                minP = 0.07
                topP = 0.88
                topK = 32
                repeatPenalty = 1.15
            case .localSmall, .appleFoundation:
                baseTemp = 0.68
                minP = 0.06
                topP = 0.90
                topK = 40
                repeatPenalty = 1.13
            case .localMedium:
                baseTemp = 0.72
                minP = 0.05
                topP = 0.90
                topK = 44
                repeatPenalty = 1.11
            case .localLarge, .cloud:
                baseTemp = 0.72
                minP = 0.04
                topP = 0.92
                topK = 48
                repeatPenalty = 1.09
            }
        }

        let toneOffset: Float
        switch tone {
        case .playful, .curious: toneOffset = isAnalytical ? 0 : 0.04
        case .precise: toneOffset = -0.08
        case .direct, .calm: toneOffset = -0.03
        default: toneOffset = 0
        }

        return SamplingProfile(
            temperature: max(0.18, min(0.88, baseTemp + toneOffset)),
            topK: topK,
            topP: topP,
            minP: minP,
            repeatPenalty: repeatPenalty,
            frequencyPenalty: voice ? 0.10 : 0.06,
            presencePenalty: voice ? 0.16 : 0.08,
            repeatLastN: 128,
            greedy: false
        )
    }
}
