import Foundation
import NaturalLanguage

// MARK: - Natural Conversation Engine & Spoken Strategy

enum NaturalConversationEngine {
    struct Input {
        let route: DotContext.Route
        let tier: ModelTier
        let dotName: String
        let characterRole: String?
        let style: DotPersonality?
        let genome: DotGenome?
        let companion: CompanionProfile?
        let companionSkill: CompanionSkill?
        let boundaries: [String]
        let relevantMemories: [String]
        let workspaceRules: String
        let query: String
        let language: String
        let voice: Bool
        let effort: String
        let now: Date
        let lastContact: Date?
        let zone: TimeZone
        let analysis: ConversationalTurnAnalyzer.Analysis
        let servingModelLabel: String?
    }

    static func composeInstructions(_ input: Input) -> String {
        let lang = resolvedLanguageCode(query: input.query, preferredLanguage: input.language)
        var lines = [String]()

        // 1. Minimal identity & natural tone (zero meta-rules, zero negative phrase lists)
        let cleanName = input.dotName.trimmingCharacters(in: .whitespacesAndNewlines)
        var intro = input.voice
            ? "You are \(cleanName) on a voice call. Speak naturally in 1 to 3 short sentences using plain spoken words without markdown or lists."
            : "You are \(cleanName)."

        if let role = input.characterRole?.trimmingCharacters(in: .whitespacesAndNewlines), !role.isEmpty {
            intro += " \(String(role.prefix(140)))."
        }

        if let tone = input.style?.tone {
            intro += " " + toneSentence(tone)
        } else if let genome = input.genome {
            let cue = genomeSentence(genome)
            if !cue.isEmpty { intro += " " + cue }
        }
        lines.append(intro)

        // 2. Concise length / turn cue only when needed
        if input.analysis.intent == .impatientOrClosure {
            lines.append("Reply very briefly and do not ask follow-up questions.")
        } else if input.analysis.suppressTrailingQuestion {
            lines.append("Reply directly without ending with a question.")
        } else if !input.voice, let style = input.style {
            switch style.detail {
            case 0: lines.append("Keep replies to one short sentence.")
            case 1: lines.append("Keep replies brief and direct.")
            case 3: lines.append("Include helpful context when relevant.")
            case 4: lines.append("Explain thoroughly when the topic warrants it.")
            default: break
            }
        }

        // 3. Language alignment
        let targetLang = lang.isEmpty ? input.language : lang
        if !targetLang.isEmpty {
            lines.append("Reply in \(humanLanguageLabel(for: targetLang)).")
        }

        // 4. Hard boundaries & genuinely relevant memories only
        if !input.boundaries.isEmpty {
            let text = input.boundaries.prefix(input.tier == .localNano ? 1 : 3).joined(separator: "; ")
            lines.append("Respect: \(text).")
        }

        if input.analysis.shouldInjectMemory && !input.relevantMemories.isEmpty {
            let maxItems = max(0, input.tier.maxMemorySnippets)
            if maxItems > 0 {
                let picked = input.relevantMemories.prefix(maxItems).joined(separator: "\n- ")
                lines.append("Context:\n- \(picked)")
            }
        }

        // 5. User-defined workspace instructions (stripped of legacy numeric dumps)
        let cleanedRules = sanitizeWorkspaceRules(input.workspaceRules, tier: input.tier)
        if !cleanedRules.isEmpty {
            lines.append(cleanedRules)
        }

        // 6. Disclose serving model ONLY when user explicitly asks
        if input.analysis.allowIdentityMention, let model = input.servingModelLabel, !model.isEmpty {
            lines.append("Serving model: \(model).")
        }

        return packToBudget(lines, budget: input.tier.systemTokenBudget)
    }

    // MARK: - History Window Selection

    static func selectDialogueHistory(
        turns: [LocalTurn],
        tier: ModelTier,
        analysis: ConversationalTurnAnalyzer.Analysis,
        includePrivate: Bool
    ) -> [String] {
        guard !turns.isEmpty else { return [] }
        let start = min(max(0, analysis.coherentHistoryStartIndex), turns.count)
        let coherentSlice = turns[start...]
            .filter { $0.failed != true && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .filter { includePrivate || ($0.deviceOnly != true && $0.replyTo?.local != true) }

        let limit = tier.maxRecentTurns
        let clipped = coherentSlice.suffix(limit)
        let perTurnChars = tier == .localNano ? 220 : (tier == .localSmall || tier == .appleFoundation ? 360 : 520)

        return clipped.map { turn in
            let prefix = turn.role == "user" ? "User: " : "Assistant: "
            return prefix + String(turn.inferenceText.prefix(perTurnChars))
        }
    }

    // MARK: - Tone & Helpers

    private static func toneSentence(_ tone: DotPersonality.Tone) -> String {
        switch tone {
        case .calm: return "Keep a calm, steady tone."
        case .warm: return "Be warm and supportive."
        case .playful: return "Be playful and quick-witted."
        case .balanced: return "Be natural and conversational."
        case .curious: return "Be observant and curious."
        case .precise: return "Be clear, direct, and exact."
        case .direct: return "Get straight to the point."
        }
    }

    private static func genomeSentence(_ genome: DotGenome) -> String {
        var traits = [String]()
        if genome[3] >= 65 { traits.append("witty") }
        if genome[0] >= 68 { traits.append("curious") }
        if genome[2] >= 68 { traits.append("rational") }
        if genome.band(6) == 0 { traits.append("concise") }
        guard !traits.isEmpty else { return "" }
        return "Tone: \(traits.joined(separator: ", "))."
    }

    private static func sanitizeWorkspaceRules(_ raw: String, tier: ModelTier) -> String {
        let keptLines = raw
            .split(separator: "\n")
            .map(String.init)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                guard !line.isEmpty else { return false }
                if line.hasPrefix("Personality preferences (numeric traits") { return false }
                if line.hasPrefix("For Dot replies, unless the user requests otherwise") { return false }
                if line.hasPrefix("Preferred response language:") { return false }
                return true
            }
        guard !keptLines.isEmpty else { return "" }
        let charCap = tier.isCompactLocal ? 220 : 640
        return String(keptLines.joined(separator: "\n").prefix(charCap))
    }

    static func resolvedLanguageCode(query: String, preferredLanguage: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(trimmed)
            if let dominant = recognizer.dominantLanguage {
                switch dominant {
                case .traditionalChinese: return "zh-Hant-TW"
                case .simplifiedChinese: return "zh-Hans"
                case .japanese: return "ja-JP"
                case .korean: return "ko-KR"
                case .english: return "en"
                case .french: return "fr"
                case .german: return "de"
                case .spanish: return "es"
                default: break
                }
            }
        }
        return preferredLanguage
    }

    private static func humanLanguageLabel(for code: String) -> String {
        let lower = code.lowercased()
        if lower.hasPrefix("zh-hant") || lower == "zh-tw" || lower == "zh-hk" { return "Traditional Chinese" }
        if lower.hasPrefix("zh") { return "Chinese" }
        if lower.hasPrefix("ja") { return "Japanese" }
        if lower.hasPrefix("ko") { return "Korean" }
        if lower.hasPrefix("en") { return "English" }
        return code
    }

    private static func packToBudget(_ sections: [String], budget: Int) -> String {
        var result = ""
        for section in sections where !section.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let candidate = result.isEmpty ? section : result + "\n" + section
            if result.isEmpty || DotContext.tokens(candidate) <= budget {
                result = candidate
            }
        }
        return result
    }
}
