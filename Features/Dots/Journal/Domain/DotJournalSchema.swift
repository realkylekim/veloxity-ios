import Foundation
import CryptoKit

// MARK: - Entry Kinds & Tiers

enum DotJournalEntryKind: String, Codable, CaseIterable, Sendable {
    case dailyJournal
    case workLog
    case researchDiscovery
    case reflection
    case milestone
    case idea
    case memoryUpdate
    case relationshipEvent
    case goalProgress
    case decisionSummary
    case activity

    var title: String {
        switch self {
        case .dailyJournal: L10n.string("dots.dot_journal_schema.daily_journal", table: .dots)
        case .workLog: L10n.string("dots.dot_journal_schema.work_log", table: .dots)
        case .researchDiscovery: L10n.string("dots.dot_journal_schema.research_discovery", table: .dots)
        case .reflection: L10n.string("dots.dot_journal_schema.reflection", table: .dots)
        case .milestone: L10n.string("dots.dot_journal_schema.milestone", table: .dots)
        case .idea: L10n.string("dots.dot_journal_schema.idea", table: .dots)
        case .memoryUpdate: L10n.string("dots.dot_journal_schema.memory_update", table: .dots)
        case .relationshipEvent: L10n.string("dots.dot_journal_schema.relationship", table: .dots)
        case .goalProgress: L10n.string("dots.dot_journal_schema.goal_progress", table: .dots)
        case .decisionSummary: L10n.string("dots.dot_journal_schema.decision_summary", table: .dots)
        case .activity: L10n.string("dots.dot_journal_schema.activity", table: .dots)
        }
    }

    var symbol: String {
        switch self {
        case .dailyJournal: "book.closed"
        case .workLog: "hammer"
        case .researchDiscovery: "binoculars"
        case .reflection: "sparkles"
        case .milestone: "flag"
        case .idea: "lightbulb"
        case .memoryUpdate: "brain"
        case .relationshipEvent: "person.2"
        case .goalProgress: "target"
        case .decisionSummary: "checkmark.seal"
        case .activity: "waveform.path.ecg"
        }
    }

    var accent: TideTheme.Pigment {
        switch self {
        case .dailyJournal: TideTheme.Pigment("2D6A9F", "78B6EB")
        case .workLog: TideTheme.Pigment("3E6B5C", "7AC4A8")
        case .researchDiscovery: TideTheme.Pigment("5948B8", "A498F5")
        case .reflection: TideTheme.Pigment("9B6B38", "E4B27D")
        case .milestone: TideTheme.Pigment("B85D3B", "EE9B7B")
        case .idea: TideTheme.Pigment("9C7A1F", "E8C966")
        case .memoryUpdate: TideTheme.Pigment("3B7A8C", "7AC4D8")
        case .relationshipEvent: TideTheme.Pigment("A44D6E", "EA91B1")
        case .goalProgress: TideTheme.Pigment("2F7D55", "6FD19D")
        case .decisionSummary: TideTheme.Pigment("475569", "94A3B8")
        case .activity: TideTheme.Pigment("6B675F", "B4AEA3")
        }
    }

    var baseImportance: Double {
        switch self {
        case .milestone: 0.78
        case .decisionSummary: 0.72
        case .researchDiscovery: 0.70
        case .goalProgress: 0.65
        case .workLog: 0.60
        case .dailyJournal: 0.58
        case .reflection: 0.56
        case .relationshipEvent: 0.54
        case .idea: 0.52
        case .memoryUpdate: 0.50
        case .activity: 0.42
        }
    }

    var canonicalTag: String {
        switch self {
        case .dailyJournal: "daily-journal"
        case .workLog: "work-log"
        case .researchDiscovery: "research"
        case .reflection: "reflection"
        case .milestone: "milestone"
        case .idea: "idea"
        case .memoryUpdate: "memory"
        case .relationshipEvent: "relationship"
        case .goalProgress: "goal"
        case .decisionSummary: "decision"
        case .activity: "activity"
        }
    }
}

enum DotJournalImportanceTier: String, Codable, CaseIterable, Sendable {
    case low
    case notable
    case high
    case landmark

    static func tier(for score: Double) -> Self {
        if score >= 0.82 { return .landmark }
        if score >= 0.60 { return .high }
        if score >= 0.35 { return .notable }
        return .low
    }

    var title: String {
        switch self {
        case .low: L10n.string("dots.dot_journal_schema.subtle", table: .dots)
        case .notable: L10n.string("dots.dot_journal_schema.notable", table: .dots)
        case .high: L10n.string("dots.dot_journal_schema.important", table: .dots)
        case .landmark: L10n.string("dots.dot_journal_schema.landmark", table: .dots)
        }
    }

    var threshold: Double {
        switch self {
        case .low: 0.0
        case .notable: 0.35
        case .high: 0.60
        case .landmark: 0.82
        }
    }
}

// MARK: - Execution Environment & Source

enum DotJournalEnvironment: String, Codable, CaseIterable, Sendable {
    case localAppleFoundation
    case localMLX
    case localLlamaCpp
    case localCustomProvider
    case localExtractive
    case cloudConsoleRuntime
    case userAuthored

    var isLocal: Bool {
        self != .cloudConsoleRuntime
    }

    var label: String {
        switch self {
        case .localAppleFoundation: L10n.string("dots.dot_journal_schema.apple_foundation_models", table: .dots)
        case .localMLX: L10n.string("dots.dot_journal_schema.mlx_on_device", table: .dots)
        case .localLlamaCpp: L10n.string("dots.dot_journal_schema.llama_cpp_on_device", table: .dots)
        case .localCustomProvider: L10n.string("dots.dot_journal_schema.local_compatible_endpoint", table: .dots)
        case .localExtractive: L10n.string("dots.dot_journal_schema.grounded_local_composer", table: .dots)
        case .cloudConsoleRuntime: L10n.string("dots.dot_journal_schema.xythera_cloud_runtime", table: .dots)
        case .userAuthored: L10n.string("dots.dot_journal_schema.manual_entry", table: .dots)
        }
    }

    var shortBadge: String {
        switch self {
        case .localAppleFoundation: "Apple"
        case .localMLX: "MLX"
        case .localLlamaCpp: "llama.cpp"
        case .localCustomProvider: "Local API"
        case .localExtractive: "Local"
        case .cloudConsoleRuntime: "Cloud"
        case .userAuthored: "Manual"
        }
    }
}

enum DotJournalSourceKind: String, Codable, CaseIterable, Sendable {
    case conversation
    case voiceCall
    case studioRun
    case researchJob
    case autonomousWake
    case memoryEngine
    case knowledgeGarden
    case dreaming
    case checkpoint
    case userManual
    case cloudRuntime

    var title: String {
        switch self {
        case .conversation: L10n.string("dots.dot_activity.conversation", table: .dots)
        case .voiceCall: L10n.string("dots.dot_journal_schema.voice_call", table: .dots)
        case .studioRun: L10n.string("dots.dot_journal_schema.dot_studio_task", table: .dots)
        case .researchJob: L10n.string("dots.dot_journal_schema.deep_research", table: .dots)
        case .autonomousWake: L10n.string("dots.dot_journal_schema.autonomous_wake", table: .dots)
        case .memoryEngine: L10n.string("dots.dot_journal_schema.memory_engine", table: .dots)
        case .knowledgeGarden: L10n.string("dots.dot_journal_schema.knowledge_garden", table: .dots)
        case .dreaming: L10n.string("dots.dot_journal_schema.dreaming_synthesis", table: .dots)
        case .checkpoint: L10n.string("dots.dot_journal_schema.dot_checkpoint", table: .dots)
        case .userManual: L10n.string("dots.dot_journal_schema.manual_note", table: .dots)
        case .cloudRuntime: L10n.string("dots.dot_journal_schema.cloud_agent_runtime", table: .dots)
        }
    }
}

struct DotJournalSource: Codable, Equatable, Hashable, Sendable {
    var kind: DotJournalSourceKind
    var sourceRefId: String
    var sourceTitle: String?
    var threadId: UUID?
    var turnId: UUID?
    var pluginJobId: String?
    var pluginKind: String?
    var runId: String?
    var evidenceDigest: String

    init(
        kind: DotJournalSourceKind,
        sourceRefId: String,
        sourceTitle: String? = nil,
        threadId: UUID? = nil,
        turnId: UUID? = nil,
        pluginJobId: String? = nil,
        pluginKind: String? = nil,
        runId: String? = nil,
        evidenceDigest: String = ""
    ) {
        self.kind = kind
        self.sourceRefId = sourceRefId
        self.sourceTitle = sourceTitle
        self.threadId = threadId
        self.turnId = turnId
        self.pluginJobId = pluginJobId
        self.pluginKind = pluginKind
        self.runId = runId
        self.evidenceDigest = evidenceDigest
    }

    static func digest(facts: [String], refId: String) -> String {
        let joined = ([refId] + facts).joined(separator: "\n")
        return SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Cross-References & Privacy

struct DotJournalCrossReference: Codable, Equatable, Hashable, Identifiable, Sendable {
    enum TargetKind: String, Codable, CaseIterable, Sendable {
        case memory
        case knowledgeGarden
        case personalTimeline
        case dreaming
        case checkpoint
        case conversation
        case research

        var title: String {
            switch self {
            case .memory: L10n.string("dots.dot_journal_schema.memory", table: .dots)
            case .knowledgeGarden: L10n.string("dots.dot_journal_schema.knowledge_garden", table: .dots)
            case .personalTimeline: L10n.string("dots.dot_journal_schema.personal_timeline", table: .dots)
            case .dreaming: L10n.string("dots.dot_journal_schema.dreaming", table: .dots)
            case .checkpoint: L10n.string("dots.dot_journal_schema.dot_checkpoint", table: .dots)
            case .conversation: L10n.string("dots.dot_activity.conversation", table: .dots)
            case .research: L10n.string("dots.dot_journal_schema.research", table: .dots)
            }
        }

        var symbol: String {
            switch self {
            case .memory: "brain"
            case .knowledgeGarden: "leaf"
            case .personalTimeline: "clock"
            case .dreaming: "moon.stars"
            case .checkpoint: "bookmark.square"
            case .conversation: "bubble.left.and.bubble.right"
            case .research: "binoculars"
            }
        }
    }

    enum Relation: String, Codable, Sendable {
        case derivedFrom
        case updates
        case supports
        case synthesizes
        case capturedAt
        case references
    }

    var id: UUID
    var targetKind: TargetKind
    var targetId: String
    var title: String
    var relation: Relation
    var createdAt: Date

    init(
        id: UUID = UUID(),
        targetKind: TargetKind,
        targetId: String,
        title: String,
        relation: Relation,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.targetKind = targetKind
        self.targetId = targetId
        self.title = title
        self.relation = relation
        self.createdAt = createdAt
    }
}

enum DotJournalSensitivity: String, Codable, CaseIterable, Sendable {
    case standard
    case personal
    case redacted
    case localOnlyPrivate
}

enum DotJournalSyncState: String, Codable, CaseIterable, Sendable {
    case localOnly
    case pendingUpload
    case synced
    case conflict
    case deleted
}

struct DotJournalConflictSnapshot: Codable, Equatable, Hashable, Sendable {
    var remoteVersion: Int
    var remoteUpdatedAt: Date
    var remoteTitle: String
    var remoteBody: String
    var remoteSummary: String
    var remoteTags: [String]
    var remoteContentHash: String
}

// MARK: - Unified Journal Entry

struct DotJournalEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: UUID
    var dotId: String
    var eventId: UUID
    var kind: DotJournalEntryKind
    var title: String
    var body: String
    var summary: String
    var eventAt: Date
    var createdAt: Date
    var updatedAt: Date
    var source: DotJournalSource
    var relatedTaskIds: [String]
    var relatedMemoryIds: [String]
    var crossReferences: [DotJournalCrossReference]
    var tags: [String]
    var importance: Double
    var confidence: Double
    var executionEnvironment: DotJournalEnvironment
    var modelIdentifier: String?
    var voiceStyleSignature: String
    var isFavorite: Bool
    var isUserEdited: Bool
    var sensitivity: DotJournalSensitivity
    var version: Int
    var contentHash: String
    var syncState: DotJournalSyncState
    var syncAuthorized: Bool
    var deletedAt: Date?
    var conflictSnapshot: DotJournalConflictSnapshot?

    var importanceTier: DotJournalImportanceTier {
        DotJournalImportanceTier.tier(for: importance)
    }

    var isDeleted: Bool {
        deletedAt != nil || syncState == .deleted
    }

    static func computeContentHash(
        kind: DotJournalEntryKind,
        title: String,
        body: String,
        summary: String,
        tags: [String],
        eventAt: Date,
        importance: Double,
        isFavorite: Bool
    ) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let canonical = [
            kind.rawValue,
            title.trimmingCharacters(in: .whitespacesAndNewlines),
            body.trimmingCharacters(in: .whitespacesAndNewlines),
            summary.trimmingCharacters(in: .whitespacesAndNewlines),
            tags.sorted().joined(separator: ","),
            iso.string(from: eventAt),
            String(format: "%.3f", importance),
            isFavorite ? "1" : "0"
        ].joined(separator: "\u{1E}")
        return SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    mutating func refreshContentHash() {
        contentHash = Self.computeContentHash(
            kind: kind,
            title: title,
            body: body,
            summary: summary,
            tags: tags,
            eventAt: eventAt,
            importance: importance,
            isFavorite: isFavorite
        )
    }
}

// MARK: - Pipeline Input & Policy

struct DotJournalEventEnvelope: Sendable {
    var eventId: UUID
    var dotId: String
    var eventAt: Date
    var source: DotJournalSource
    var facts: [String]
    var userExcerpt: String?
    var assistantExcerpt: String?
    var taskIds: [String]
    var memoryIds: [String]
    var hintKind: DotJournalEntryKind?
    var userBookmarked: Bool
    var hasArtifacts: Bool
    var isCloudOrigin: Bool

    init(
        eventId: UUID = UUID(),
        dotId: String,
        eventAt: Date = Date(),
        source: DotJournalSource,
        facts: [String],
        userExcerpt: String? = nil,
        assistantExcerpt: String? = nil,
        taskIds: [String] = [],
        memoryIds: [String] = [],
        hintKind: DotJournalEntryKind? = nil,
        userBookmarked: Bool = false,
        hasArtifacts: Bool = false,
        isCloudOrigin: Bool = false
    ) {
        self.eventId = eventId
        self.dotId = dotId
        self.eventAt = eventAt
        self.source = source
        self.facts = facts
        self.userExcerpt = userExcerpt
        self.assistantExcerpt = assistantExcerpt
        self.taskIds = taskIds
        self.memoryIds = memoryIds
        self.hintKind = hintKind
        self.userBookmarked = userBookmarked
        self.hasArtifacts = hasArtifacts
        self.isCloudOrigin = isCloudOrigin
    }
}

struct DotJournalIdentityContext: Equatable, Sendable {
    var dotId: String
    var name: String
    var personality: DotPersonality
    var genome: DotGenome?
    var customCharacter: String?
    var goal: String?
    var isCloudDot: Bool

    var voiceStyleSignature: String {
        var parts = [personality.tone.rawValue, "d\(personality.detail)", "e\(personality.expressivity)"]
        if let genome { parts.append(genome.signature) }
        return parts.joined(separator: "·")
    }

    @MainActor static func personal(profile: BotProfile = .current) -> Self {
        Self(
            dotId: CompanionRuntime.primary,
            name: profile.name,
            personality: profile.personality ?? DotPersonality(),
            genome: DotGenome(profile.dna),
            customCharacter: nil,
            goal: nil,
            isCloudDot: false
        )
    }

    static func studio(_ dot: StudioDot) -> Self {
        Self(
            dotId: dot.id,
            name: dot.name,
            personality: DotPersonality(),
            genome: DotGenome(dot.dna),
            customCharacter: dot.personality,
            goal: dot.goal,
            isCloudDot: true
        )
    }
}

struct DotJournalPolicy: Codable, Equatable, Hashable, Sendable {
    enum GenerationFrequency: String, Codable, CaseIterable, Sendable {
        case realtime
        case hourlyDigest
        case dailyDigest
        case manualOnly

        var title: String {
            switch self {
            case .realtime: L10n.string("dots.dot_journal_schema.real_time_per_meaningful_event", table: .dots)
            case .hourlyDigest: L10n.string("dots.dot_journal_schema.hourly_digest", table: .dots)
            case .dailyDigest: L10n.string("dots.dot_journal_schema.daily_digest", table: .dots)
            case .manualOnly: L10n.string("dots.dot_journal_schema.manual_only", table: .dots)
            }
        }
    }

    enum SensitiveRetention: String, Codable, CaseIterable, Sendable {
        case standard
        case redactPII
        case localOnlySensitive
        case excludeSensitive

        var title: String {
            switch self {
            case .standard: L10n.string("dots.dot_journal_schema.keep_as_recorded", table: .dots)
            case .redactPII: L10n.string("dots.dot_journal_schema.redact_secrets_pii", table: .dots)
            case .localOnlySensitive: L10n.string("dots.dot_journal_schema.lock_sensitive_entries_local_only", table: .dots)
            case .excludeSensitive: L10n.string("dots.dot_journal_schema.exclude_sensitive_events", table: .dots)
            }
        }
    }

    enum AutoSummarization: String, Codable, CaseIterable, Sendable {
        case off
        case daily
        case weekly

        var title: String {
            switch self {
            case .off: L10n.string("dots.dot_journal_schema.off", table: .dots)
            case .daily: L10n.string("dots.dot_journal_schema.daily", table: .dots)
            case .weekly: L10n.string("dots.dot_journal_schema.weekly", table: .dots)
            }
        }
    }

    enum RetentionWindow: String, Codable, CaseIterable, Sendable {
        case forever
        case days90
        case days365

        var title: String {
            switch self {
            case .forever: L10n.string("dots.dot_journal_schema.keep_forever", table: .dots)
            case .days90: L10n.string("dots.dot_journal_schema.90_days", table: .dots)
            case .days365: L10n.string("dots.dot_journal_schema.1_year", table: .dots)
            }
        }

        var timeInterval: TimeInterval? {
            switch self {
            case .forever: nil
            case .days90: 90 * 86_400
            case .days365: 365 * 86_400
            }
        }
    }

    var frequency: GenerationFrequency = .realtime
    var minimumImportance: Double = 0.35
    var sensitiveRetention: SensitiveRetention = .redactPII
    var autoTagging: Bool = true
    var semanticDeduplication: Bool = true
    var autoSummarization: AutoSummarization = .daily
    var retentionWindow: RetentionWindow = .forever
    var enableDreamingSynthesis: Bool = true
    /// Hard-enforced opt-in: local journal entries are NEVER uploaded to cloud unless true.
    var cloudSyncAuthorized: Bool = false
}

// MARK: - Knowledge Garden, Dreaming, Checkpoints

struct DotKnowledgeNode: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var dotId: String
    var topic: String
    var distilledFact: String
    var sourceEntryIds: [UUID]
    var tags: [String]
    var confidence: Double
    var updatedAt: Date
}

struct DotDreamingSession: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var dotId: String
    var createdAt: Date
    var periodStart: Date
    var periodEnd: Date
    var themes: [String]
    var synthesis: String
    var sourceEntryIds: [UUID]
    var journalEntryId: UUID?
}

struct DotJournalCheckpoint: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var dotId: String
    var createdAt: Date
    var reason: String
    var journalRevision: Int
    var entryCount: Int
    var knowledgeNodeCount: Int
    var memoryCount: Int
    var voiceStyleSignature: String
    var highlightEntryIds: [UUID]
}
