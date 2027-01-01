import Foundation
import NaturalLanguage

/// Minimal, ephemeral context builder for a single inference turn.
/// Only includes Dot identity, brief personality trait, current date/time,
/// essential boundaries, and on-demand relevant memories—never conversational
/// coaching, examples, formatting lectures, or numeric trait expansions.
enum DotContext {
    enum Route: Equatable {
        case apple, local, provider, cloud
        var privateInference: Bool { self == .apple || self == .local }
        var label: String {
            switch self {
            case .apple: "Apple Foundation Models"
            case .local: "llama.cpp"
            case .provider: "custom provider"
            case .cloud: "Xythera Cloud"
            }
        }
        @MainActor static var device: Self { LocalModel.enabled ? .local : .apple }
    }

    struct Result {
        let instructions: String
        let turns: [LocalTurn]
        var dialogueHistory: [String] {
            turns.map { ($0.role == "user" ? "User: " : "Assistant: ") + $0.inferenceText }
        }
        let estimate: Int
        /// Memories stand in the instructions.
        var remembers = false
    }

    static func tokens(_ string: String) -> Int {
        let latin = string.utf8.reduce(0) { $0 + ($1 < 128 ? 1 : 0) }
        return (latin + 2) / 3 + (string.utf8.count - latin + 1) / 2
    }

    /// Suppress control tokens in untrusted text before the GGUF chat template adds its delimiters.
    static func literal(_ s: String) -> String {
        s.replacingOccurrences(of: "<|", with: "<\u{200B}|")
            .replacingOccurrences(of: "[INST]", with: "[\u{200B}INST]")
            .replacingOccurrences(of: "[/INST]", with: "[\u{200B}/INST]")
            .replacingOccurrences(of: "</s>", with: "<\u{200B}/s>")
            .replacingOccurrences(of: "<start_of_turn>", with: "<\u{200B}start_of_turn>")
            .replacingOccurrences(of: "<end_of_turn>", with: "<\u{200B}end_of_turn>")
    }

    private static let controlTokenRegex = try! NSRegularExpression(
        pattern: #"(?is)<(?:think|thought)\b[^>]*>.*?(?:</(?:think|thought)>|\z)|<(?:\||/?)(?:im_start|im_end|end_of_turn|start_of_turn|eot_id|endoftext)[^>]*>"#
    )

    /// Strips raw model protocol/reasoning control tokens only. Never rewrites prose.
    static func stripControlTokens(_ raw: String) -> String {
        let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        return controlTokenRegex
            .stringByReplacingMatches(in: raw, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isGreeting(_ query: String) -> Bool {
        guard query.utf8.count <= 96 else { return false }
        let trim = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)
        switch query.trimmingCharacters(in: trim).lowercased() {
        case "hello", "hello there", "hi", "hi there", "hey", "hey there", "morning",
             "good morning", "good afternoon", "good evening", "你好", "您好", "嗨", "哈囉", "早安", "午安", "晚安":
            return true
        default:
            return false
        }
    }

    /// Some models answer a greeting with a writing exercise. Hold a possible
    /// heading until completion so neither the bubble nor speech reads it out.
    /// Only select the model's own first reply when both headings are present.
    static func reply(_ raw: String, to query: String, final: Bool = true) -> String {
        let text = stripControlTokens(raw)
        guard isGreeting(query) else { return text }
        let candidate = text.drop(while: { $0.isWhitespace || "#*>_-".contains($0) })
        let prefix = candidate.prefix(7).lowercased()
        if !final {
            return "version".hasPrefix(prefix) || "<think>".hasPrefix(prefix) || "<thought>".hasPrefix(prefix) ? "" : text
        }
        guard prefix == "version",
              let start = candidate.range(of: #"(?i)^version\h+1(?=[:：\s*_-])"#, options: .regularExpression),
              let end = candidate.range(of: #"(?i)\bversion\h+2(?=[:：\s*_-]|$)"#, options: .regularExpression) else {
            return text
        }
        let decoration = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "#*>_–—-:："))
        let first = candidate[start.upperBound..<end.lowerBound].trimmingCharacters(in: decoration)
        if let quote = first.range(of: #"["“「]([^"”」]+)["”」]"#, options: .regularExpression) {
            return first[quote].dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // A separate heading can precede an unquoted reply.
        let body = first.split(whereSeparator: \.isNewline).last?.trimmingCharacters(in: decoration)
        return body.flatMap { $0.isEmpty ? nil : $0 } ?? text
    }

    /// Repair only the inference copy. Keep archived messages and explicitly
    /// requested comparisons intact, even in a thread with a malformed greeting.
    static func dialogueTurns(_ turns: [LocalTurn]) -> [LocalTurn] {
        var result = turns
        for i in turns.indices.dropFirst() where turns[i].role == "assistant" && turns[i-1].role == "user" {
            let query = turns[i-1].inferenceText
            guard isGreeting(query) else { continue }
            result[i].content = reply(turns[i].content, to: query)
        }
        return result
    }

    private static let stopWords: Set<String> = [
        "the", "and", "for", "are", "but", "not", "you", "all", "can", "was", "one", "our", "day",
        "get", "has", "how", "its", "new", "now", "see", "who", "did", "let", "say", "too", "use",
        "this", "that", "with", "have", "from", "they", "will", "what", "been", "when", "make",
        "like", "time", "just", "know", "take", "your", "good", "some", "them", "than", "then",
        "look", "only", "come", "think", "also", "back", "well", "want", "give", "very", "here",
        "there", "where", "about", "would", "should", "really", "today", "hello", "hey", "yeah",
        "okay", "sure", "fine", "thanks", "please",
        "的", "了", "在", "是", "我", "你", "他", "她", "它", "們", "和", "就", "都", "會", "可以",
        "這個", "那個", "什麼", "怎麼", "為什麼", "今天", "現在", "好嗎", "嗎", "呢", "吧", "啊", "嗯", "好的", "謝謝"
    ]

    /// Lightweight topic keyword extraction used strictly for on-demand memory relevance matching.
    static func extractKeywords(_ text: String) -> Set<String> {
        let tokenizer = NLTokenizer(unit: .word)
        let clipped = String(text.lowercased().prefix(512))
        tokenizer.string = clipped
        var keywords = Set<String>()
        tokenizer.enumerateTokens(in: clipped.startIndex..<clipped.endIndex) { range, _ in
            let token = String(clipped[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { return true }
            let isCJK = token.unicodeScalars.contains {
                (0x4E00...0x9FFF).contains($0.value) || (0x3040...0x30FF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value)
            }
            if token.utf8.count >= (isCJK ? 3 : 4) && !stopWords.contains(token) {
                keywords.insert(token)
            }
            return keywords.count < 20
        }
        return keywords
    }

    static func timestamp(_ now: Date, zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "\(formatter.string(from: now)) (\(zone.identifier))"
    }

    @MainActor
    static func compile(
        route: Route,
        query: String,
        thread: LocalThread?,
        profile: BotProfile = .current,
        selected: StudioDot? = nil,
        deviceOwner: Bool,
        voiceTurns: [LocalTurn]? = nil,
        includeIdentity: Bool = true,
        now: Date = Date(),
        zone: TimeZone = .autoupdatingCurrent
    ) -> Result {
        // Explicit voice history contains completed exchanges. A thread already
        // contains the pending user message, submitted separately by every runtime.
        let prior = voiceTurns ?? (selected == nil ? Array((thread?.turns ?? []).dropLast()) : [])
        let visible = prior.filter { turn in
            turn.dialogueVersion == 1 && (turn.role == "user" || turn.role == "assistant")
                && turn.plugin == nil && turn.failed != true && turn.delivery?.cancelled != true
                && !turn.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                // Device-only means: not for Veloxity's cloud. The person's own services share this history.
                && (route != .cloud || (turn.deviceOnly != true && turn.replyTo?.local != true))
        }
        let history = dialogueTurns(Array(visible.suffix(route == .cloud ? 24 : 12).drop(while: { $0.role == "assistant" })))

        // Clean baseline mode (no system prompt at all) for raw model verification.
        guard includeIdentity else {
            return Result(instructions: "", turns: history, estimate: 0)
        }

        var lines = [String]()

        // 1. Minimal identity: name only (+ brief custom Studio Dot description if present).
        let rawName = (selected?.name ?? profile.name)
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = literal(String((rawName.isEmpty ? "Dot" : rawName).prefix(48)))
        lines.append("You are \(safeName).")

        // 2. Concise personality trait ONLY (no numeric DNA expansion, no speaking-coach paragraphs).
        // Studio descriptions are free-form task configuration. Only a known
        // tone can be shared with conversational inference.
        let tone = selected.map { DotPersonality.Tone(rawValue: $0.personality ?? "") } ?? profile.personality?.tone
        if let tone, tone != .balanced {
            lines.append("Personality: \(tone.rawValue).")
        }

        // Preserve system priority. Device-only dynamic facts come after the
        // stable policy so minute changes do not invalidate identity or boundaries.
        let clock = "Current time: \(timestamp(now, zone: zone))."
        if route != .local { lines.append(clock) }

        // 4. Essential privacy boundaries & genuinely relevant memories (only when query keywords match).
        let queryKeywords = extractKeywords(query)
        // A service of the person's own hears of memories only when they allowed exactly that.
        let mayRemember = route.privateInference || (route == .provider && AIHub.shared.allows(.memories, for: .companion, dot: CustomProvider.dot(selected?.id ?? PersonalSettings.main)))
        var boundaries = [String]()
        var memories = [String]()

        if let selected {
            // Only the explicit profile memory is authored by the owner.
            // Studio "memories" and journal summaries are derived from model output.
            if mayRemember, selected.tools?.contains("memory") == true,
               let note = selected.memory, !queryKeywords.isDisjoint(with: extractKeywords(note)) {
                memories.append(String(note.prefix(140)))
            }
        } else if deviceOwner {
            let scope = CompanionRuntime.primary
            if mayRemember, let companion = try? CompanionProfile.load(scope), companion.valid {
                let includeRecall = companion.skills.contains("reflect") && !queryKeywords.isEmpty
                if let recalled = try? CompanionJournal.context(scope, query: query, budget: 800, includeRecall: includeRecall, dated: false) {
                    for line in recalled.split(separator: "\n") {
                        guard let fields = try? JSONDecoder().decode([String: String].self, from: Data(line.utf8)),
                              let text = fields["text"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                              !text.isEmpty else { continue }
                        if fields["kind"] == "boundary" {
                            boundaries.append(String(text.prefix(120)))
                        } else if includeRecall, !queryKeywords.isDisjoint(with: extractKeywords(text)) {
                            memories.append(String(text.prefix(140)))
                        }
                    }
                }
            }
        }

        if !boundaries.isEmpty {
            lines.append("Boundaries: \(boundaries.prefix(3).map(literal).joined(separator: "; ")).")
        }
        if route == .local { lines.append(clock) }
        if !memories.isEmpty {
            lines.append("Memory: \(memories.prefix(3).map(literal).joined(separator: " | "))")
        }

        let instructions = lines.joined(separator: "\n")
        return Result(instructions: instructions, turns: history, estimate: tokens(instructions), remembers: !memories.isEmpty || !boundaries.isEmpty)
    }
}
