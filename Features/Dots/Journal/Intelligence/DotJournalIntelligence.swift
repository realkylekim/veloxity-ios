import Foundation
import NaturalLanguage
import CryptoKit

// MARK: - 1. Grounding Guard (No Fabrication, No CoT Leakage, No Verbatim Copy)

enum DotJournalGroundingGuard {
    enum Violation: Error, LocalizedError, Equatable {
        case emptyFacts
        case missingSourceRef
        case futureTimestamp

        var errorDescription: String? {
            switch self {
            case .emptyFacts: L10n.string("dots.dot_journal_intelligence.cannot_journal_an_event_without", table: .dots)
            case .missingSourceRef: L10n.string("dots.dot_journal_intelligence.journal_event_is_missing_a", table: .dots)
            case .futureTimestamp: L10n.string("dots.dot_journal_intelligence.event_timestamp_cannot_be_in", table: .dots)
            }
        }
    }

    static func validateEnvelope(_ envelope: DotJournalEventEnvelope, now: Date = Date()) -> Result<Void, Violation> {
        let nonEmptyFacts = envelope.facts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let hasExcerpts = !(envelope.userExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || !(envelope.assistantExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        guard !nonEmptyFacts.isEmpty || hasExcerpts else { return .failure(.emptyFacts) }
        guard !envelope.source.sourceRefId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.missingSourceRef)
        }
        guard envelope.eventAt <= now.addingTimeInterval(300) else { return .failure(.futureTimestamp) }
        return .success(())
    }

    private static let thinkBlockRegex = try! NSRegularExpression(
        pattern: #"(?is)<think\b[^>]*>.*?(?:</think>|\z)"#
    )
    private static let reasoningLineRegex = try! NSRegularExpression(
        pattern: #"(?im)^(?:thought|reasoning|chain[- ]of[- ]thought|internal monologue|思考過程|推理過程)\s*[:：].*(?:\n|$)"#
    )
    private static let contextBlockRegex = try! NSRegularExpression(
        pattern: #"(?im)^(?:identity|personality|temporal|user|relationship|memory|environment|skill|agent|conversation)\.v1\s+\{.*\}\s*(?:\n|$)"#
    )

    static func sanitize(_ raw: String) -> String {
        var text = raw
        for regex in [thinkBlockRegex, reasoningLineRegex, contextBlockRegex] {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }
        return text
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func verifyComposed(
        title: String,
        body: String,
        envelope: DotJournalEventEnvelope
    ) -> (accepted: Bool, confidence: Double, reason: String) {
        let cleanTitle = sanitize(title)
        let cleanBody = sanitize(body)
        guard !cleanTitle.isEmpty, cleanBody.count >= 12 else {
            return (false, 0.0, "empty_output")
        }
        let lowerBody = cleanBody.lowercased()
        if lowerBody.contains("<think>") || lowerBody.contains("</think>")
            || lowerBody.contains("chain-of-thought") || lowerBody.contains("internal monologue:") {
            return (false, 0.0, "reasoning_leak")
        }
        // Reject mechanical User/Assistant transcript copy-paste
        if cleanBody.contains("User:") && cleanBody.contains("Assistant:") {
            return (false, 0.15, "verbatim_transcript_format")
        }
        if let assistant = envelope.assistantExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines),
           assistant.count > 80 {
            let bodyTokens = Set(contentTokens(cleanBody))
            let assistantTokens = Set(contentTokens(assistant))
            if !assistantTokens.isEmpty && bodyTokens == assistantTokens && cleanBody == assistant {
                return (false, 0.25, "verbatim_copy")
            }
        }
        // Verify factual overlap with source evidence
        let sourceText = (envelope.facts + [envelope.userExcerpt, envelope.assistantExcerpt].compactMap { $0 })
            .joined(separator: " ")
        let sourceTokens = Set(contentTokens(sourceText))
        let composedTokens = Set(contentTokens(cleanTitle + " " + cleanBody))
        guard !sourceTokens.isEmpty else {
            return (false, 0.0, "missing_source_tokens")
        }
        let intersectionCount = sourceTokens.intersection(composedTokens).count
        let overlapRatio = Double(intersectionCount) / Double(min(sourceTokens.count, max(1, composedTokens.count)))
        if intersectionCount == 0 && sourceTokens.count >= 3 {
            return (false, 0.2, "ungrounded")
        }
        let confidence = min(0.98, max(0.55, 0.62 + overlapRatio * 0.36))
        return (true, confidence, "grounded")
    }

    static func contentTokens(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var result = [String]()
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let token = String(text[range]).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if token.count >= 2 && !stopWords.contains(token) {
                result.append(token)
            }
            return true
        }
        return result
    }

    static let stopWords: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "have", "has", "was", "were", "are",
        "not", "but", "you", "your", "about", "into", "when", "what", "where", "how", "why",
        "can", "will", "just", "than", "then", "also", "been", "being", "had", "did", "does",
        "的", "了", "在", "是", "我", "你", "他", "她", "它", "們", "和", "與", "就", "都", "而", "及", "把", "被", "讓", "會", "可以", "這個", "那個"
    ]
}

// MARK: - 2. Sensitivity Filter & Retention Policy Enforcement

enum DotJournalSensitivityFilter {
    enum Outcome: Sendable {
        case allow(DotJournalEventEnvelope, sensitivity: DotJournalSensitivity)
        case exclude
    }

    private static let patterns: [(name: String, regex: NSRegularExpression, replacement: String)] = [
        ("api_key", try! NSRegularExpression(pattern: #"\b(?:sk-[A-Za-z0-9_-]{16,}|ghp_[A-Za-z0-9]{20,}|xox[baprs]-[A-Za-z0-9-]{12,}|AIza[0-9A-Za-z_-]{20,})\b"#), "[REDACTED_KEY]"),
        ("bearer", try! NSRegularExpression(pattern: #"(?i)\bBearer\s+[A-Za-z0-9._\-]{16,}\b"#), "Bearer [REDACTED_TOKEN]"),
        ("secret_kv", try! NSRegularExpression(pattern: #"(?i)\b(password|passwd|secret|api_key|token)\s*[:=]\s*\S+"#), "$1: [REDACTED]"),
        ("ssn", try! NSRegularExpression(pattern: #"\b\d{3}-\d{2}-\d{4}\b"#), "[REDACTED_ID]"),
        ("card", try! NSRegularExpression(pattern: #"\b(?:\d[ -]*?){13,19}\b"#), "[REDACTED_CARD]"),
        ("email", try! NSRegularExpression(pattern: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#), "[REDACTED_EMAIL]"),
        ("phone", try! NSRegularExpression(pattern: #"(?<!\d)(?:\+?\d{1,3}[\s\-]?)?(?:\(\d{2,4}\)|\d{2,4})[\s\-]\d{3,4}[\s\-]\d{4}(?!\d)"#), "[REDACTED_PHONE]")
    ]

    static func containsSensitiveData(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return patterns.contains { $0.regex.firstMatch(in: text, range: range) != nil }
    }

    static func redact(_ text: String) -> String {
        var current = text
        for item in patterns {
            let range = NSRange(current.startIndex..<current.endIndex, in: current)
            current = item.regex.stringByReplacingMatches(in: current, range: range, withTemplate: item.replacement)
        }
        return current
    }

    static func evaluate(_ envelope: DotJournalEventEnvelope, policy: DotJournalPolicy) -> Outcome {
        let combined = (envelope.facts + [envelope.userExcerpt, envelope.assistantExcerpt, envelope.source.sourceTitle].compactMap { $0 })
            .joined(separator: "\n")
        let hasSensitive = containsSensitiveData(combined)
        guard hasSensitive else {
            return .allow(envelope, sensitivity: .standard)
        }
        switch policy.sensitiveRetention {
        case .excludeSensitive:
            return .exclude
        case .localOnlySensitive:
            return .allow(envelope, sensitivity: .localOnlyPrivate)
        case .redactPII:
            var clean = envelope
            clean.facts = envelope.facts.map(redact)
            clean.userExcerpt = envelope.userExcerpt.map(redact)
            clean.assistantExcerpt = envelope.assistantExcerpt.map(redact)
            clean.source.sourceTitle = envelope.source.sourceTitle.map(redact)
            return .allow(clean, sensitivity: .redacted)
        case .standard:
            return .allow(envelope, sensitivity: .personal)
        }
    }
}

// MARK: - 3. Significance Evaluator

enum DotJournalSignificanceEvaluator {
    struct Assessment: Sendable {
        let shouldRecord: Bool
        let importance: Double
        let resolvedKind: DotJournalEntryKind
        let reason: String
    }

    private static let trivialUtterances: Set<String> = [
        "hi", "hello", "hey", "ok", "okay", "k", "thanks", "thank you", "thx", "bye", "cool", "nice", "yes", "no", "sure",
        "嗨", "哈囉", "你好", "好的", "好", "謝謝", "感謝", "嗯", "哦", "了解", "收到", "掰掰"
    ]

    private static let milestoneCues = ["milestone", "launched", "shipped", "completed", "achieved", "breakthrough", "里程碑", "完成", "上線", "突破", "達成"]
    private static let decisionCues = ["decided", "decision", "choose", "chosen", "agreed", "tradeoff", "決定", "決策", "選擇", "採用", "取捨"]
    private static let researchCues = ["research", "discovered", "finding", "citation", "evidence", "paper", "study", "研究", "發現", "引用", "實證", "報告"]
    private static let ideaCues = ["idea", "brainstorm", "hypothesis", "proposal", "what if", "靈感", "想法", "假設", "提案"]
    private static let goalCues = ["goal", "progress", "target", "roadmap", "deadline", "目標", "進度", "計畫", "規劃"]
    private static let reflectionCues = ["reflect", "learned", "pattern", "insight", "realized", "反思", "學到", "洞察", "體會"]
    private static let workCues = ["built", "fixed", "implemented", "tested", "deployed", "refactored", "task", "實作", "修復", "測試", "部署", "重構", "任務"]

    static func inferKind(for envelope: DotJournalEventEnvelope) -> DotJournalEntryKind {
        if let hint = envelope.hintKind { return hint }
        switch envelope.source.kind {
        case .researchJob: return .researchDiscovery
        case .memoryEngine: return .memoryUpdate
        case .dreaming: return .reflection
        case .checkpoint: return .milestone
        case .studioRun: return .workLog
        case .voiceCall: return .relationshipEvent
        case .knowledgeGarden: return .researchDiscovery
        default: break
        }
        let text = (envelope.facts + [envelope.userExcerpt, envelope.assistantExcerpt].compactMap { $0 })
            .joined(separator: " ")
            .lowercased()
        if milestoneCues.contains(where: text.contains) { return .milestone }
        if decisionCues.contains(where: text.contains) { return .decisionSummary }
        if researchCues.contains(where: text.contains) { return .researchDiscovery }
        if goalCues.contains(where: text.contains) { return .goalProgress }
        if ideaCues.contains(where: text.contains) { return .idea }
        if workCues.contains(where: text.contains) { return .workLog }
        if reflectionCues.contains(where: text.contains) { return .reflection }
        return .activity
    }

    static func evaluate(
        _ envelope: DotJournalEventEnvelope,
        identity: DotJournalIdentityContext,
        policy: DotJournalPolicy
    ) -> Assessment {
        let kind = inferKind(for: envelope)
        let userClean = (envelope.userExcerpt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedUser = userClean.lowercased().trimmingCharacters(in: .punctuationCharacters)
        let hasSubstantiveFact = envelope.facts.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).count >= 28 }

        if envelope.source.kind == .conversation,
           !envelope.userBookmarked,
           !envelope.hasArtifacts,
           envelope.taskIds.isEmpty,
           envelope.memoryIds.isEmpty,
           (trivialUtterances.contains(normalizedUser) || (userClean.count < 16 && !hasSubstantiveFact)) {
            return Assessment(shouldRecord: false, importance: 0.12, resolvedKind: kind, reason: "trivial_exchange")
        }

        var score = kind.baseImportance
        let bodyText = (envelope.facts + [envelope.userExcerpt, envelope.assistantExcerpt].compactMap { $0 })
            .joined(separator: " ")
            .lowercased()

        if envelope.facts.count >= 3 { score += 0.08 }
        if bodyText.count >= 240 { score += 0.06 }
        if envelope.userBookmarked { score += 0.20 }
        if envelope.hasArtifacts { score += 0.12 }
        if !envelope.taskIds.isEmpty { score += 0.10 }
        if !envelope.memoryIds.isEmpty { score += 0.08 }
        if envelope.source.kind == .autonomousWake || envelope.source.kind == .studioRun { score += 0.08 }
        if milestoneCues.contains(where: bodyText.contains) { score += 0.10 }
        if decisionCues.contains(where: bodyText.contains) { score += 0.08 }

        if let genome = identity.genome {
            if kind == .researchDiscovery || kind == .idea {
                score += Double(genome[0] - 50) / 500.0 // curiosity
            } else if kind == .workLog || kind == .decisionSummary {
                score += Double(genome[2] - 50) / 500.0 // rationality
            }
        }

        let clamped = min(1.0, max(0.05, score))
        let shouldRecord = clamped >= policy.minimumImportance || envelope.userBookmarked || envelope.source.kind == .userManual
        return Assessment(
            shouldRecord: shouldRecord,
            importance: clamped,
            resolvedKind: kind,
            reason: shouldRecord ? "above_threshold" : "below_importance_threshold"
        )
    }
}

// MARK: - 4. Semantic Deduplication

enum DotJournalDeduplicator {
    enum Decision: Equatable, Sendable {
        case unique
        case exactEventDuplicate(UUID)
        case semanticDuplicate(UUID, score: Double)
        case mergeInto(UUID, score: Double)
    }

    static func similarity(_ lhs: String, _ rhs: String) -> Double {
        let a = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1.0 }

        let tokensA = Set(DotJournalGroundingGuard.contentTokens(a))
        let tokensB = Set(DotJournalGroundingGuard.contentTokens(b))
        let jaccard: Double
        if tokensA.isEmpty || tokensB.isEmpty {
            jaccard = 0
        } else {
            jaccard = Double(tokensA.intersection(tokensB).count) / Double(tokensA.union(tokensB).count)
        }

        let vectorCos = hashedNGramCosine(a, b)
        var semanticSim = max(jaccard, vectorCos)

        if let lang = NLLanguageRecognizer.dominantLanguage(for: a),
           let emb = NLEmbedding.sentenceEmbedding(for: lang) {
            let dist = emb.distance(between: String(a.prefix(512)), and: String(b.prefix(512)))
            if dist.isFinite {
                let embSim = max(0, min(1, 1.0 - dist / 2.0))
                semanticSim = max(semanticSim, embSim * 0.65 + vectorCos * 0.35)
            }
        }
        return semanticSim * 0.72 + jaccard * 0.28
    }

    static func check(
        candidateTitle: String,
        candidateBody: String,
        envelope: DotJournalEventEnvelope,
        existing: [DotJournalEntry]
    ) -> Decision {
        if let exact = existing.first(where: { $0.eventId == envelope.eventId }) {
            return .exactEventDuplicate(exact.id)
        }
        let candidateText = candidateTitle + "\n" + candidateBody
        let cutoff = envelope.eventAt.addingTimeInterval(-7 * 86_400)
        let calendar = Calendar.current
        var bestDuplicate: (UUID, Double)?
        var bestMerge: (UUID, Double)?

        for item in existing where !item.isDeleted && item.eventAt >= cutoff {
            let score = similarity(candidateText, item.title + "\n" + item.body)
            if score >= 0.86 {
                if bestDuplicate == nil || score > bestDuplicate!.1 {
                    bestDuplicate = (item.id, score)
                }
            } else if score >= 0.70,
                      (item.source.sourceRefId == envelope.source.sourceRefId
                       || (calendar.isDate(item.eventAt, inSameDayAs: envelope.eventAt) && item.kind == (envelope.hintKind ?? item.kind))) {
                if bestMerge == nil || score > bestMerge!.1 {
                    bestMerge = (item.id, score)
                }
            }
        }
        if let bestDuplicate { return .semanticDuplicate(bestDuplicate.0, score: bestDuplicate.1) }
        if let bestMerge { return .mergeInto(bestMerge.0, score: bestMerge.1) }
        return .unique
    }

    static func hashedNGramCosine(_ lhs: String, _ rhs: String, dims: Int = 128) -> Double {
        func vector(for text: String) -> [Double] {
            var v = [Double](repeating: 0, count: dims)
            let tokens = DotJournalGroundingGuard.contentTokens(text)
            for token in tokens {
                let h = stableHash(token) % dims
                v[h] += 1.0
            }
            let scalars = Array(text.lowercased().unicodeScalars.filter { !$0.properties.isWhitespace })
            if scalars.count >= 3 {
                for i in 0...(scalars.count - 3) {
                    var tri = ""
                    tri.unicodeScalars.append(contentsOf: scalars[i..<(i + 3)])
                    let h = stableHash(tri) % dims
                    v[h] += 0.35
                }
            }
            let norm = sqrt(v.reduce(0) { $0 + $1 * $1 })
            if norm > 0 {
                for i in v.indices { v[i] /= norm }
            }
            return v
        }
        let va = vector(for: lhs)
        let vb = vector(for: rhs)
        return zip(va, vb).reduce(0) { $0 + $1.0 * $1.1 }
    }

    private static func stableHash(_ s: String) -> Int {
        var hash: UInt64 = 14695981039346656037
        for b in s.utf8 {
            hash ^= UInt64(b)
            hash &*= 1099511628211
        }
        return Int(hash & 0x7FFF_FFFF)
    }
}

// MARK: - 5. Automatic Tagging

enum DotJournalAutoTagger {
    static func extractTags(
        title: String,
        body: String,
        kind: DotJournalEntryKind,
        existingTags: [String] = []
    ) -> [String] {
        var counts = [String: Double]()
        for existing in existingTags {
            let clean = normalizeTag(existing)
            if !clean.isEmpty { counts[clean, default: 0] += 3.0 }
        }
        counts[kind.canonicalTag, default: 0] += 1.5

        let full = title + "\n" + body
        let tagger = NLTagger(tagSchemes: [.nameType, .lexicalClass])
        tagger.string = full
        let options: NLTagger.Options = [.omitWhitespace, .omitPunctuation, .joinNames]
        tagger.enumerateTags(in: full.startIndex..<full.endIndex, unit: .word, scheme: .nameType, options: options) { tag, range in
            if let tag, [.personalName, .organizationName, .placeName].contains(tag) {
                let candidate = normalizeTag(String(full[range]))
                if candidate.count >= 2 { counts[candidate, default: 0] += 2.5 }
            }
            return true
        }

        for token in DotJournalGroundingGuard.contentTokens(title) {
            let clean = normalizeTag(token)
            if clean.count >= 3 { counts[clean, default: 0] += 1.8 }
        }
        for token in DotJournalGroundingGuard.contentTokens(body) {
            let clean = normalizeTag(token)
            if clean.count >= 3 { counts[clean, default: 0] += 0.6 }
        }

        return counts
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(6)
            .map(\.key)
    }

    private static func normalizeTag(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
            .lowercased()
            .replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
    }
}

// MARK: - 6. Hybrid Search (SQLite3 FTS5 + Semantic Retrieval + NL Query Parser)

enum DotJournalSearchEngine {
    enum EnvironmentScope: String, CaseIterable, Sendable {
        case all
        case localOnly
        case cloudOnly

        var title: String {
            switch self {
            case .all: L10n.string("dots.dot_journal_intelligence.all", table: .dots)
            case .localOnly: L10n.string("dots.dot_journal_intelligence.on_device", table: .dots)
            case .cloudOnly: L10n.string("dots.dot_journal_intelligence.cloud_runtime", table: .dots)
            }
        }
    }

    struct SearchFilter: Equatable, Sendable {
        var query: String = ""
        var kinds: Set<DotJournalEntryKind> = []
        var minImportance: Double = 0
        var favoritesOnly: Bool = false
        var dateRange: ClosedRange<Date>? = nil
        var environmentScope: EnvironmentScope = .all
        var tags: Set<String> = []

        var activeFilterCount: Int {
            var count = kinds.count + tags.count
            if minImportance > 0 { count += 1 }
            if favoritesOnly { count += 1 }
            if dateRange != nil { count += 1 }
            if environmentScope != .all { count += 1 }
            return count
        }
    }

    struct ParsedQuery: Equatable, Sendable {
        var keywords: String
        var inferredKinds: Set<DotJournalEntryKind>
        var inferredDateRange: ClosedRange<Date>?
        var inferredFavoritesOnly: Bool
        var inferredMinImportance: Double?
        var activeBadges: [String]
    }

    struct SearchHit: Equatable, Identifiable, Sendable {
        var id: UUID { entry.id }
        let entry: DotJournalEntry
        let score: Double
        let matchedFTS: Bool
        let matchedSemantic: Bool
    }

    static func parseNaturalLanguageQuery(
        _ raw: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ParsedQuery {
        var remaining = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var kinds = Set<DotJournalEntryKind>()
        var dateRange: ClosedRange<Date>?
        var favoritesOnly = false
        var minImportance: Double?
        var badges = [String]()

        func consume(_ patterns: [String], action: () -> Void) {
            for p in patterns {
                if let range = remaining.range(of: p, options: [.caseInsensitive, .regularExpression]) {
                    remaining.removeSubrange(range)
                    action()
                    break
                }
            }
        }

        consume([#"\btoday\b"#, "今天", "今日"]) {
            let start = calendar.startOfDay(for: now)
            dateRange = start...now.addingTimeInterval(86_400)
            badges.append(L10n.string("dots.dot_journal_intelligence.today", table: .dots))
        }
        if dateRange == nil {
            consume([#"\byesterday\b"#, "昨天", "昨日"]) {
                let startToday = calendar.startOfDay(for: now)
                if let startYest = calendar.date(byAdding: .day, value: -1, to: startToday) {
                    dateRange = startYest...startToday
                    badges.append(L10n.string("dots.dot_journal_intelligence.yesterday", table: .dots))
                }
            }
        }
        if dateRange == nil {
            consume([#"\blast week\b"#, #"\bpast 7 days\b"#, "這週", "本週", "過去七天", "最近一週"]) {
                if let start = calendar.date(byAdding: .day, value: -7, to: now) {
                    dateRange = start...now.addingTimeInterval(86_400)
                    badges.append(L10n.string("dots.dot_journal_intelligence.last_7_days", table: .dots))
                }
            }
        }
        if dateRange == nil {
            consume([#"\bthis month\b"#, #"\bpast 30 days\b"#, "本月", "這個月", "最近一個月"]) {
                if let start = calendar.date(byAdding: .day, value: -30, to: now) {
                    dateRange = start...now.addingTimeInterval(86_400)
                    badges.append(L10n.string("dots.dot_journal_intelligence.last_30_days", table: .dots))
                }
            }
        }

        consume([#"\bfavorites?\b"#, #"\bstarred\b"#, "收藏", "最愛"]) {
            favoritesOnly = true
            badges.append(L10n.string("dots.dot_journal_intelligence.favorites", table: .dots))
        }

        consume([#"\bimportant\b"#, #"\bhigh priority\b"#, #"\blandmark\b"#, "重要", "關鍵"]) {
            minImportance = 0.65
            badges.append(L10n.string("dots.dot_journal_schema.important", table: .dots))
        }

        let kindMap: [(DotJournalEntryKind, [String])] = [
            (.researchDiscovery, [#"\bresearch\b"#, "研究"]),
            (.milestone, [#"\bmilestones?\b"#, "里程碑"]),
            (.decisionSummary, [#"\bdecisions?\b"#, "決策"]),
            (.reflection, [#"\breflections?\b"#, "反思"]),
            (.idea, [#"\bideas?\b"#, "靈感"]),
            (.workLog, [#"\bwork logs?\b"#, "工作紀錄"]),
            (.memoryUpdate, [#"\bmemories\b"#, #"\bmemory\b"#, "記憶"])
        ]
        for (kind, phrases) in kindMap {
            consume(phrases) {
                kinds.insert(kind)
                badges.append(kind.title)
            }
        }

        let cleanKeywords = remaining
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return ParsedQuery(
            keywords: cleanKeywords,
            inferredKinds: kinds,
            inferredDateRange: dateRange,
            inferredFavoritesOnly: favoritesOnly,
            inferredMinImportance: minImportance,
            activeBadges: badges
        )
    }

    static func search(
        dotId: String,
        filter: SearchFilter,
        store: DotJournalStore,
        now: Date = Date()
    ) throws -> [SearchHit] {
        let all = try store.loadEntries(dotId: dotId, includeDeleted: false)
        let parsed = parseNaturalLanguageQuery(filter.query, now: now)

        let effectiveKinds = filter.kinds.union(parsed.inferredKinds)
        let effectiveRange = filter.dateRange ?? parsed.inferredDateRange
        let effectiveFavorites = filter.favoritesOnly || parsed.inferredFavoritesOnly
        let effectiveMinImportance = max(filter.minImportance, parsed.inferredMinImportance ?? 0)

        let candidates = all.filter { entry in
            if !effectiveKinds.isEmpty && !effectiveKinds.contains(entry.kind) { return false }
            if effectiveFavorites && !entry.isFavorite { return false }
            if entry.importance < effectiveMinImportance { return false }
            if let effectiveRange, !effectiveRange.contains(entry.eventAt) { return false }
            switch filter.environmentScope {
            case .all: break
            case .localOnly: if !entry.executionEnvironment.isLocal { return false }
            case .cloudOnly: if entry.executionEnvironment.isLocal { return false }
            }
            if !filter.tags.isEmpty && filter.tags.isDisjoint(with: Set(entry.tags.map { $0.lowercased() })) {
                return false
            }
            return true
        }

        let queryText = parsed.keywords.isEmpty ? filter.query.trimmingCharacters(in: .whitespacesAndNewlines) : parsed.keywords
        guard !queryText.isEmpty else {
            return candidates.map { SearchHit(entry: $0, score: $0.importance, matchedFTS: false, matchedSemantic: false) }
        }

        let ftsHits = (try? store.ftsSearch(dotId: dotId, query: queryText, limit: 100)) ?? []
        var ftsRankMap = [UUID: Int]()
        for hit in ftsHits { ftsRankMap[hit.entryId] = hit.rank }

        // Semantic ranking across candidates
        let semanticScored: [(id: UUID, sim: Double)] = candidates.map { entry in
            let text = entry.title + "\n" + entry.summary + "\n" + entry.body + "\n" + entry.tags.joined(separator: " ")
            let sim = DotJournalDeduplicator.similarity(queryText, text)
            return (entry.id, sim)
        }.filter { $0.sim >= 0.10 }
            .sorted { $0.sim > $1.sim }

        var semanticRankMap = [UUID: Int]()
        var semanticScoreMap = [UUID: Double]()
        for (idx, item) in semanticScored.enumerated() {
            semanticRankMap[item.id] = idx
            semanticScoreMap[item.id] = item.sim
        }

        let k = 60.0
        var results = [SearchHit]()
        for entry in candidates {
            let ftsRank = ftsRankMap[entry.id]
            let semRank = semanticRankMap[entry.id]
            let semVal = semanticScoreMap[entry.id] ?? 0
            if ftsRank == nil && semRank == nil { continue }
            var rrf = 0.0
            if let ftsRank { rrf += 1.0 / (k + Double(ftsRank + 1)) }
            if let semRank { rrf += (1.0 / (k + Double(semRank + 1))) * (0.6 + semVal) }
            rrf += entry.importance * 0.004
            results.append(SearchHit(
                entry: entry,
                score: rrf,
                matchedFTS: ftsRank != nil,
                matchedSemantic: semRank != nil
            ))
        }
        return results.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.entry.eventAt > rhs.entry.eventAt
        }
    }
}

// MARK: - 7. Cross-Reference Engine (Memory, Knowledge Garden, Timeline, Dreaming, Checkpoints)

enum DotJournalCrossReferenceEngine {
    static func buildCrossReferences(
        for entry: DotJournalEntry,
        store: DotJournalStore,
        companionMemories: [CompanionJournal.Entry] = [],
        studioMemories: [StudioDot.Memory] = []
    ) throws -> (refs: [DotJournalCrossReference], relatedMemoryIds: [String], knowledgeNodes: [DotKnowledgeNode]) {
        var refs = entry.crossReferences
        var memoryIds = Set(entry.relatedMemoryIds)
        var newNodes = [DotKnowledgeNode]()

        func appendRef(_ targetKind: DotJournalCrossReference.TargetKind, _ targetId: String, _ title: String, _ relation: DotJournalCrossReference.Relation) {
            guard !refs.contains(where: { $0.targetKind == targetKind && $0.targetId == targetId }) else { return }
            refs.append(DotJournalCrossReference(
                targetKind: targetKind,
                targetId: targetId,
                title: title,
                relation: relation,
                createdAt: entry.eventAt
            ))
        }

        if let threadId = entry.source.threadId {
            appendRef(
                .conversation,
                threadId.uuidString,
                entry.source.sourceTitle ?? L10n.string("dots.dot_journal_intelligence.source_conversation", table: .dots),
                .derivedFrom
            )
            appendRef(
                .personalTimeline,
                entry.eventAt.ISO8601Format(),
                entry.eventAt.formatted(date: .abbreviated, time: .shortened),
                .capturedAt
            )
        }
        if let jobId = entry.source.pluginJobId {
            appendRef(
                .research,
                jobId,
                entry.source.sourceTitle ?? L10n.string("dots.dot_journal_intelligence.deep_research_report", table: .dots),
                .derivedFrom
            )
        }

        let entryText = entry.title + " " + entry.body
        for mem in companionMemories {
            if DotJournalDeduplicator.similarity(entryText, mem.text) >= 0.22 {
                memoryIds.insert(mem.id.uuidString)
                appendRef(.memory, mem.id.uuidString, String(mem.text.prefix(64)), .references)
            }
        }
        for (idx, mem) in studioMemories.enumerated() {
            if DotJournalDeduplicator.similarity(entryText, mem.text) >= 0.22 {
                let memId = "studio-\(idx)"
                memoryIds.insert(memId)
                appendRef(.memory, memId, String(mem.text.prefix(64)), .references)
            }
        }

        // Distill Knowledge Garden nodes from grounded high-confidence discoveries & decisions
        let knowledgeEligible: Set<DotJournalEntryKind> = [.researchDiscovery, .workLog, .decisionSummary, .milestone, .idea]
        if knowledgeEligible.contains(entry.kind), entry.confidence >= 0.65, entry.importance >= 0.50 {
            let topic = entry.tags.first(where: { $0 != entry.kind.canonicalTag })?.capitalized ?? entry.title
            let node = DotKnowledgeNode(
                id: UUID(),
                dotId: entry.dotId,
                topic: String(topic.prefix(72)),
                distilledFact: String(entry.summary.prefix(240)),
                sourceEntryIds: [entry.id],
                tags: entry.tags,
                confidence: entry.confidence,
                updatedAt: entry.updatedAt
            )
            try store.upsertKnowledgeNode(node)
            newNodes.append(node)
            appendRef(.knowledgeGarden, node.id.uuidString, node.topic, .updates)
        }

        return (refs, Array(memoryIds).sorted(), newNodes)
    }

    static func runDreamingSynthesis(
        dotId: String,
        store: DotJournalStore,
        identity: DotJournalIdentityContext,
        now: Date = Date()
    ) throws -> (session: DotDreamingSession, entry: DotJournalEntry)? {
        let cutoff = now.addingTimeInterval(-14 * 86_400)
        let recent = try store.loadEntries(dotId: dotId).filter {
            $0.eventAt >= cutoff && $0.source.kind != .dreaming
        }
        guard recent.count >= 2 else { return nil }

        var tagFrequency = [String: Int]()
        for entry in recent {
            for tag in entry.tags where tag != entry.kind.canonicalTag {
                tagFrequency[tag, default: 0] += 1
            }
        }
        let themes = tagFrequency
            .sorted { $0.value > $1.value }
            .prefix(4)
            .map(\.key)
        let topEntries = recent.sorted { $0.importance > $1.importance }.prefix(5)
        let periodStart = recent.map(\.eventAt).min() ?? cutoff
        let periodEnd = recent.map(\.eventAt).max() ?? now

        let themeText = themes.isEmpty
            ? L10n.string("dots.dot_journal_intelligence.recent_activities", table: .dots)
            : themes.joined(separator: ", ")
        let highlights = topEntries.map { "• \($0.title) (\($0.eventAt.formatted(date: .abbreviated, time: .omitted)))" }
            .joined(separator: "\n")

        let synthesisTitle = L10n.format("dots.dot_journal_intelligence.reflection_across_recorded_events", table: .dots, String(describing: recent.count))
        let synthesisBody = L10n.format("dots.dot_journal_intelligence.looking_back_over_verified_journal", table: .dots, String(describing: recent.count), String(describing: themeText), String(describing: highlights))

        let sessionId = UUID()
        let entryId = UUID()
        let refs = topEntries.map {
            DotJournalCrossReference(
                targetKind: .personalTimeline,
                targetId: $0.id.uuidString,
                title: $0.title,
                relation: .synthesizes,
                createdAt: now
            )
        } + [
            DotJournalCrossReference(
                targetKind: .dreaming,
                targetId: sessionId.uuidString,
                title: synthesisTitle,
                relation: .derivedFrom,
                createdAt: now
            )
        ]

        let sourceFacts = topEntries.map { "\($0.title): \($0.summary)" }
        let source = DotJournalSource(
            kind: .dreaming,
            sourceRefId: sessionId.uuidString,
            sourceTitle: synthesisTitle,
            evidenceDigest: DotJournalSource.digest(facts: sourceFacts, refId: sessionId.uuidString)
        )
        var entry = DotJournalEntry(
            id: entryId,
            dotId: dotId,
            eventId: sessionId,
            kind: .reflection,
            title: synthesisTitle,
            body: synthesisBody,
            summary: String(synthesisBody.prefix(180)),
            eventAt: periodEnd,
            createdAt: now,
            updatedAt: now,
            source: source,
            relatedTaskIds: Array(Set(topEntries.flatMap(\.relatedTaskIds))),
            relatedMemoryIds: Array(Set(topEntries.flatMap(\.relatedMemoryIds))),
            crossReferences: refs,
            tags: Array(Set(["dreaming", "reflection"] + themes)).sorted(),
            importance: min(0.88, max(0.62, topEntries.map(\.importance).reduce(0, +) / Double(max(1, topEntries.count)))),
            confidence: 0.94,
            executionEnvironment: .localExtractive,
            modelIdentifier: nil,
            voiceStyleSignature: identity.voiceStyleSignature,
            isFavorite: false,
            isUserEdited: false,
            sensitivity: .standard,
            version: 1,
            contentHash: "",
            syncState: .localOnly,
            syncAuthorized: false,
            deletedAt: nil,
            conflictSnapshot: nil
        )
        entry.refreshContentHash()

        let session = DotDreamingSession(
            id: sessionId,
            dotId: dotId,
            createdAt: now,
            periodStart: periodStart,
            periodEnd: periodEnd,
            themes: themes,
            synthesis: synthesisBody,
            sourceEntryIds: topEntries.map(\.id),
            journalEntryId: entryId
        )

        try store.upsert(entry)
        try store.appendDreamingSession(session)
        return (session, entry)
    }

    static func createCheckpoint(
        dotId: String,
        reason: String,
        store: DotJournalStore,
        identity: DotJournalIdentityContext,
        memoryCount: Int,
        now: Date = Date()
    ) throws -> DotJournalCheckpoint {
        let entries = try store.loadEntries(dotId: dotId)
        let nodes = try store.knowledgeNodes(for: dotId)
        let rev = try store.revision(for: dotId)
        let highlights = entries.sorted { $0.importance > $1.importance }.prefix(5).map(\.id)
        let checkpoint = DotJournalCheckpoint(
            id: UUID(),
            dotId: dotId,
            createdAt: now,
            reason: reason,
            journalRevision: rev,
            entryCount: entries.count,
            knowledgeNodeCount: nodes.count,
            memoryCount: memoryCount,
            voiceStyleSignature: identity.voiceStyleSignature,
            highlightEntryIds: highlights
        )
        try store.appendCheckpoint(checkpoint)
        return checkpoint
    }
}

// MARK: - 8. Summarization & Retention Policy

enum DotJournalSummarizer {
    static func generateDigest(
        dotId: String,
        range: ClosedRange<Date>,
        title: String,
        store: DotJournalStore,
        identity: DotJournalIdentityContext,
        now: Date = Date()
    ) throws -> DotJournalEntry? {
        let entries = try store.loadEntries(dotId: dotId).filter {
            range.contains($0.eventAt) && $0.kind != .dailyJournal
        }
        guard !entries.isEmpty else { return nil }

        let bullets = entries.prefix(8).map { "• [\($0.kind.title)] \($0.title) — \($0.summary)" }.joined(separator: "\n")
        let body = L10n.format("dots.dot_journal_intelligence.summary_of_verified_activities", table: .dots, String(describing: entries.count), (range.lowerBound..<range.upperBound).formatted(date: .abbreviated, time: .omitted), bullets)
        let digestId = UUID()
        let refs = entries.prefix(8).map {
            DotJournalCrossReference(
                targetKind: .personalTimeline,
                targetId: $0.id.uuidString,
                title: $0.title,
                relation: .synthesizes,
                createdAt: now
            )
        }
        let source = DotJournalSource(
            kind: .checkpoint,
            sourceRefId: digestId.uuidString,
            sourceTitle: title,
            evidenceDigest: DotJournalSource.digest(facts: entries.map(\.title), refId: digestId.uuidString)
        )
        var digest = DotJournalEntry(
            id: digestId,
            dotId: dotId,
            eventId: digestId,
            kind: .dailyJournal,
            title: title,
            body: body,
            summary: String(body.prefix(180)),
            eventAt: entries.map(\.eventAt).max() ?? now,
            createdAt: now,
            updatedAt: now,
            source: source,
            relatedTaskIds: Array(Set(entries.flatMap(\.relatedTaskIds))),
            relatedMemoryIds: Array(Set(entries.flatMap(\.relatedMemoryIds))),
            crossReferences: refs,
            tags: DotJournalAutoTagger.extractTags(title: title, body: body, kind: .dailyJournal),
            importance: min(0.85, max(0.55, entries.map(\.importance).max() ?? 0.58)),
            confidence: 0.95,
            executionEnvironment: .localExtractive,
            modelIdentifier: nil,
            voiceStyleSignature: identity.voiceStyleSignature,
            isFavorite: false,
            isUserEdited: false,
            sensitivity: entries.contains(where: { $0.sensitivity == .localOnlyPrivate }) ? .localOnlyPrivate : .standard,
            version: 1,
            contentHash: "",
            syncState: .localOnly,
            syncAuthorized: false,
            deletedAt: nil,
            conflictSnapshot: nil
        )
        digest.refreshContentHash()
        try store.upsert(digest)
        return digest
    }

    @discardableResult
    static func applyRetentionPolicy(
        dotId: String,
        store: DotJournalStore,
        now: Date = Date()
    ) throws -> Int {
        let policy = try store.policy(for: dotId)
        guard let window = policy.retentionWindow.timeInterval else { return 0 }
        let cutoff = now.addingTimeInterval(-window)
        let entries = try store.loadEntries(dotId: dotId)
        var pruned = 0
        for entry in entries where entry.eventAt < cutoff && !entry.isFavorite && entry.kind != .milestone {
            try store.softDelete(dotId: dotId, id: entry.id)
            pruned += 1
        }
        return pruned
    }
}
