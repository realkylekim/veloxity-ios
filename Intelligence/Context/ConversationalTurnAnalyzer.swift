import Foundation
import NaturalLanguage

// MARK: - Turn, Intent, Topic, Emotion & Anti-Repetition Analysis

enum ConversationalTurnAnalyzer {
    enum Intent: String, Sendable {
        case greeting
        case casualChitchat
        case playfulBanter
        case emotionalVent
        case impatientOrClosure
        case topicShift
        case memoryRecall
        case identityInquiry
        case factualOrTask
    }

    enum EmotionalCue: String, Sendable {
        case neutral
        case warm
        case playful
        case subdued
        case frustrated
        case hurried
    }

    enum ResponseRhythm: String, Sendable {
        case microReaction        // 1 crisp natural sentence
        case spokenBrief          // 1–3 natural conversational sentences
        case conversational       // Short natural prose matching turn length
        case substantive          // Thorough structured response when genuinely asked
    }

    struct RepetitionSignals: Equatable, Sendable {
        let trailingQuestionStreak: Int
        let recentBoilerplateHits: [String]
        let repeatedOpeningWord: String?

        var shouldSuppressTrailingQuestion: Bool {
            trailingQuestionStreak >= 2 || recentBoilerplateHits.contains(where: { $0.contains("on your mind") || $0.contains("help") })
        }
    }

    struct Analysis: Equatable, Sendable {
        let intent: Intent
        let emotion: EmotionalCue
        let rhythm: ResponseRhythm
        let topicKeywords: Set<String>
        let shouldInjectMemory: Bool
        let shouldIncludeOlderExcerpts: Bool
        let allowIdentityMention: Bool
        let suppressTrailingQuestion: Bool
        let repetition: RepetitionSignals
        let coherentHistoryStartIndex: Int
    }

    // High-frequency conversational stop words that must never accidentally pull old topic memories
    private static let stopWords: Set<String> = [
        "the", "and", "for", "are", "but", "not", "you", "all", "can", "had", "her", "was", "one",
        "our", "out", "day", "get", "has", "him", "his", "how", "its", "may", "new", "now", "old",
        "see", "two", "way", "who", "did", "let", "put", "say", "she", "too", "use", "this", "that",
        "with", "have", "from", "they", "will", "what", "been", "when", "make", "like", "time",
        "just", "know", "take", "into", "year", "your", "good", "some", "could", "them", "than",
        "then", "look", "only", "come", "over", "think", "also", "back", "after", "well", "even",
        "want", "because", "these", "give", "most", "very", "much", "here", "there", "where",
        "about", "would", "should", "really", "actually", "today", "yesterday", "tomorrow",
        "hello", "hey", "yeah", "yep", "okay", "sure", "fine", "thanks", "thank", "please",
        "的", "了", "在", "是", "我", "你", "他", "她", "它", "們", "和", "與", "就", "都", "而",
        "及", "把", "被", "讓", "會", "可以", "這個", "那個", "什麼", "怎麼", "為什麼", "今天",
        "昨天", "明天", "現在", "好嗎", "嗎", "呢", "吧", "啊", "哦", "嗯", "好的", "謝謝", "拜託"
    ]

    private static let greetingTokens: Set<String> = [
        "hi", "hello", "hey", "yo", "sup", "morning", "afternoon", "evening", "good morning",
        "good afternoon", "good evening", "嗨", "哈囉", "你好", "早安", "午安", "晚安", "早",
        "おはよう", "こんにちは", "こんばんは", "안녕"
    ]

    private static let closureCues = [
        "bye", "goodbye", "good night", "goodnight", "gtg", "gotta go", "talk later", "never mind",
        "nevermind", "forget it", "stop asking", "shut up", "be quiet", "enough", "too long",
        "too much", "stop repeating", "quit asking", "leave it", "that's all", "thats all", "drop it",
        "算了", "不用了", "別問了", "不要再問", "先這樣", "就這樣", "掰掰", "晚安", "再見", "閉嘴",
        "太長了", "別一直", "沒事了", "好了停", "不聊了"
    ]

    private static let playfulCues = [
        "haha", "hehe", "lol", "lmao", "rofl", "omg", "bruh", "kidding", "jk", "joke", "funny",
        "哈哈", "笑死", "好笑", "開玩笑", "搞笑", "吐槽", "誇張", "哇塞", "笑"
    ]

    private static let emotionalCues = [
        "tired", "exhausted", "stressed", "overwhelmed", "anxious", "sad", "upset", "annoyed",
        "frustrated", "burnt out", "burnout", "lonely", "drained", "worried", "rough day",
        "好累", "累死", "煩死", "很煩", "難過", "壓力大", "崩潰", "沮喪", "心情不好", "焦慮", "疲憊", "好糟"
    ]

    private static let topicShiftMarkers = [
        "anyway", "by the way", "btw", "speaking of", "changing the subject", "unrelated",
        "switch topics", "new topic", "換個話題", "對了", "題外話", "先不管那個", "順便問"
    ]

    private static let recallMarkers = [
        "remember", "recall", "last time", "earlier", "previously", "you said", "we talked",
        "what did i", "journal", "memory", "記得", "上次", "之前說", "還記得", "我說過"
    ]

    private static let identityMarkers = [
        "who are you", "what are you", "what model", "which model", "are you an ai", "are you ai",
        "your name", "how do you work", "你是誰", "你是什麼", "你叫什麼", "用什麼模型", "哪個模型", "你是ai嗎"
    ]

    private static let boilerplatePhrases = [
        "what's on your mind", "what is on your mind", "i'm here to help", "i am here to help",
        "how can i help", "how can i assist", "happy to help", "feel free to", "let me know if you need",
        "got it!", "got it.", "as an ai", "as your dot", "in xythera"
    ]

    static func extractTopicKeywords(_ text: String) -> Set<String> {
        let tokenizer = NLTokenizer(unit: .word)
        let clipped = String(text.lowercased().prefix(768))
        tokenizer.string = clipped
        var keywords = Set<String>()
        tokenizer.enumerateTokens(in: clipped.startIndex..<clipped.endIndex) { range, _ in
            let token = String(clipped[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { return true }
            let isCJK = token.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3040...0x30FF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }
            let minBytes = isCJK ? 3 : 4
            if token.utf8.count >= minBytes && !stopWords.contains(token) {
                keywords.insert(token)
            }
            return keywords.count < 24
        }
        return keywords
    }

    static func analyze(
        query: String,
        historyTurns: [LocalTurn],
        voice: Bool,
        now: Date = Date()
    ) -> Analysis {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let topicKeywords = extractTopicKeywords(trimmed)

        let recentAssistantTexts = historyTurns
            .filter { $0.role == "assistant" && $0.failed != true && !$0.content.isEmpty }
            .suffix(4)
            .map(\.content)
        let repetition = analyzeRepetition(assistantReplies: recentAssistantTexts)

        let isIdentity = identityMarkers.contains { lower.contains($0) }
        let isRecall = recallMarkers.contains { lower.contains($0) }
        let isClosure = matchesClosure(trimmed: trimmed, lower: lower)
        let isTopicShift = topicShiftMarkers.contains { lower.contains($0) }
        let isGreeting = matchesGreeting(lower: lower)
        let isEmotional = emotionalCues.contains { lower.contains($0) }
        let isPlayful = matchesPlayful(trimmed: trimmed, lower: lower)

        let previousTurns = historyTurns.suffix(4)
        let previousText = previousTurns.map(\.content).joined(separator: " ")
        let previousKeywords = extractTopicKeywords(previousText)
        let shiftedImplicitly = !isRecall && !isGreeting && !isClosure && topicKeywords.count >= 2
            && !previousKeywords.isEmpty && topicKeywords.isDisjoint(with: previousKeywords)

        let intent: Intent
        if isIdentity {
            intent = .identityInquiry
        } else if isClosure {
            intent = .impatientOrClosure
        } else if isRecall {
            intent = .memoryRecall
        } else if isTopicShift || shiftedImplicitly {
            intent = .topicShift
        } else if isGreeting && topicKeywords.count <= 1 {
            intent = .greeting
        } else if isEmotional && trimmed.count < 160 {
            intent = .emotionalVent
        } else if isPlayful && trimmed.count < 140 {
            intent = .playfulBanter
        } else if isFactualOrTask(trimmed: trimmed, lower: lower, topicKeywords: topicKeywords) {
            intent = .factualOrTask
        } else {
            intent = .casualChitchat
        }

        let emotion: EmotionalCue
        if intent == .impatientOrClosure {
            emotion = lower.contains("stop") || lower.contains("別") || lower.contains("算了") || lower.contains("閉嘴") ? .frustrated : .hurried
        } else if isEmotional {
            emotion = .subdued
        } else if isPlayful {
            emotion = .playful
        } else if isGreeting || lower.contains("thank") || lower.contains("謝") {
            emotion = .warm
        } else {
            emotion = .neutral
        }

        let rhythm: ResponseRhythm
        switch intent {
        case .impatientOrClosure, .greeting:
            rhythm = .microReaction
        case .casualChitchat, .playfulBanter, .emotionalVent:
            rhythm = voice ? .spokenBrief : .conversational
        case .topicShift, .memoryRecall, .identityInquiry:
            rhythm = voice ? .spokenBrief : .conversational
        case .factualOrTask:
            let asksDeep = trimmed.count > 140 || lower.contains("explain") || lower.contains("compare")
                || lower.contains("detail") || lower.contains("why ") || lower.contains("how does")
                || lower.contains("詳細") || lower.contains("分析") || lower.contains("比較")
            if voice {
                rhythm = asksDeep ? .conversational : .spokenBrief
            } else {
                rhythm = asksDeep ? .substantive : .conversational
            }
        }

        let suppressQuestion = repetition.shouldSuppressTrailingQuestion
            || intent == .impatientOrClosure
            || intent == .greeting
            || (voice && emotion == .frustrated)

        // Strict gating against irrelevant topic/memory resurrection
        let shouldInjectMemory: Bool
        switch intent {
        case .memoryRecall:
            shouldInjectMemory = true
        case .greeting, .impatientOrClosure, .identityInquiry:
            shouldInjectMemory = false
        case .playfulBanter, .casualChitchat:
            shouldInjectMemory = topicKeywords.count >= 2 && !voice
        case .emotionalVent, .topicShift, .factualOrTask:
            shouldInjectMemory = !topicKeywords.isEmpty
        }

        let shouldIncludeExcerpts = intent == .memoryRecall || (intent == .factualOrTask && !voice && topicKeywords.count >= 2)

        let coherentStart = computeCoherentStartIndex(
            historyTurns: historyTurns,
            intent: intent,
            now: now
        )

        return Analysis(
            intent: intent,
            emotion: emotion,
            rhythm: rhythm,
            topicKeywords: topicKeywords,
            shouldInjectMemory: shouldInjectMemory,
            shouldIncludeOlderExcerpts: shouldIncludeExcerpts,
            allowIdentityMention: intent == .identityInquiry,
            suppressTrailingQuestion: suppressQuestion,
            repetition: repetition,
            coherentHistoryStartIndex: coherentStart
        )
    }

    static func analyzeRepetition(assistantReplies: [String]) -> RepetitionSignals {
        var streak = 0
        for reply in assistantReplies.reversed() {
            let clean = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.hasSuffix("?") || clean.hasSuffix("？") {
                streak += 1
            } else {
                break
            }
        }

        var hits = [String]()
        for reply in assistantReplies {
            let lower = reply.lowercased()
            for phrase in boilerplatePhrases where lower.contains(phrase) && !hits.contains(phrase) {
                hits.append(phrase)
            }
        }

        let openings = assistantReplies.compactMap { reply -> String? in
            let first = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .split(whereSeparator: { $0.isWhitespace || $0.isPunctuation })
                .prefix(2)
                .joined(separator: " ")
            return first.isEmpty ? nil : first
        }
        var repeatedOpening: String?
        if openings.count >= 2, openings[openings.count - 1] == openings[openings.count - 2] {
            repeatedOpening = openings.last
        }

        return RepetitionSignals(
            trailingQuestionStreak: streak,
            recentBoilerplateHits: hits,
            repeatedOpeningWord: repeatedOpening
        )
    }

    private static func computeCoherentStartIndex(
        historyTurns: [LocalTurn],
        intent: Intent,
        now: Date
    ) -> Int {
        guard !historyTurns.isEmpty else { return 0 }
        // On explicit closure or hard topic shift, keep at most the most recent 2 exchanges so closed topics stay buried
        if intent == .topicShift {
            return max(0, historyTurns.count - 2)
        }
        // Cut off across long session gaps (> 6 hours) so yesterday's topic doesn't ambush today's greeting
        let cutoffMs = Int64((now.timeIntervalSince1970 - 6 * 3600) * 1000)
        var start = 0
        for idx in historyTurns.indices.reversed() {
            if let at = historyTurns[idx].at, at < cutoffMs {
                start = min(historyTurns.count, idx + 1)
                break
            }
        }
        return start
    }

    private static func matchesGreeting(lower: String) -> Bool {
        let stripped = lower.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        if greetingTokens.contains(stripped) { return true }
        return ["hi dot", "hey dot", "hello dot", "morning dot", "嗨dot", "你好dot"].contains(stripped)
    }

    private static func matchesClosure(trimmed: String, lower: String) -> Bool {
        if closureCues.contains(where: { lower.contains($0) }) { return true }
        let compact = lower.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        return ["k", "ok", "okay", "fine", "whatever", "noted", "嗯", "喔", "好", "行"].contains(compact)
            && trimmed.count <= 8
    }

    private static func matchesPlayful(trimmed: String, lower: String) -> Bool {
        if playfulCues.contains(where: { lower.contains($0) }) { return true }
        return trimmed.contains("😂") || trimmed.contains("🤣") || trimmed.contains("😜") || trimmed.contains("🙃")
    }

    private static func isFactualOrTask(trimmed: String, lower: String, topicKeywords: Set<String>) -> Bool {
        let questionStarters = [
            "what ", "why ", "how ", "when ", "where ", "who ", "which ", "can you ", "could you ",
            "explain ", "compare ", "write ", "summarize ", "help me ", "fix ", "debug ",
            "什麼", "為什麼", "怎麼", "如何", "幫我", "寫一個", "解釋", "比較"
        ]
        if questionStarters.contains(where: { lower.hasPrefix($0) }) { return true }
        if (trimmed.contains("?") || trimmed.contains("？")) && topicKeywords.count >= 2 { return true }
        return topicKeywords.count >= 4 || trimmed.count >= 90
    }
}
