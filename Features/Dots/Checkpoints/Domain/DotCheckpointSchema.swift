import Foundation
import CryptoKit

// MARK: - Checkpoint Kind & Domain Scopes

enum DotCheckpointKind: String, Codable, CaseIterable, Hashable, Sendable {
    case manual
    case automatic
    case preUpdate
    case preDreaming
    case preRestore
    case milestone

    var title: String {
        switch self {
        case .manual: L10n.string("checkpoints.dot_checkpoint_schema.manual", table: .checkpoints)
        case .automatic: L10n.string("checkpoints.dot_checkpoint_schema.automatic", table: .checkpoints)
        case .preUpdate: L10n.string("checkpoints.dot_checkpoint_schema.pre_update", table: .checkpoints)
        case .preDreaming: L10n.string("checkpoints.dot_checkpoint_schema.pre_dreaming", table: .checkpoints)
        case .preRestore: L10n.string("checkpoints.dot_checkpoint_schema.pre_restore", table: .checkpoints)
        case .milestone: L10n.string("checkpoints.dot_checkpoint_schema.milestone", table: .checkpoints)
        }
    }

    var symbol: String {
        switch self {
        case .manual: "bookmark.circle"
        case .automatic: "clock.arrow.circlepath"
        case .preUpdate: "arrow.triangle.2.circlepath"
        case .preDreaming: "moon.stars"
        case .preRestore: "shield.lefthalf.filled"
        case .milestone: "flag.circle"
        }
    }

    var accent: TideTheme.Pigment {
        switch self {
        case .manual: TideTheme.Pigment("2D6A9F", "78B6EB")
        case .automatic: TideTheme.Pigment("6B675F", "B4AEA3")
        case .preUpdate: TideTheme.Pigment("5948B8", "A498F5")
        case .preDreaming: TideTheme.Pigment("9B6B38", "E4B27D")
        case .preRestore: TideTheme.Pigment("B85D3B", "EE9B7B")
        case .milestone: TideTheme.Pigment("2F7D55", "6FD19D")
        }
    }

    var protectedFromCompaction: Bool {
        self == .manual || self == .milestone || self == .preRestore
    }
}

enum DotCheckpointDomain: String, Codable, CaseIterable, Hashable, Sendable {
    case identity
    case personalityDNA
    case voiceDNA
    case relationshipState
    case memoryBlocks
    case knowledgeGraph
    case journalState
    case conversationContext
    case activeGoals
    case pendingTasks
    case skillConfiguration
    case agentPreferences
    case avatarConfiguration

    var title: String {
        switch self {
        case .identity: L10n.string("checkpoints.dot_checkpoint_schema.dot_identity", table: .checkpoints)
        case .personalityDNA: L10n.string("checkpoints.dot_checkpoint_schema.personality_dna", table: .checkpoints)
        case .voiceDNA: L10n.string("checkpoints.dot_checkpoint_schema.voice_dna", table: .checkpoints)
        case .relationshipState: L10n.string("checkpoints.dot_checkpoint_schema.relationship_state", table: .checkpoints)
        case .memoryBlocks: L10n.string("checkpoints.dot_checkpoint_schema.memory_blocks", table: .checkpoints)
        case .knowledgeGraph: L10n.string("checkpoints.dot_checkpoint_schema.knowledge_graph", table: .checkpoints)
        case .journalState: L10n.string("checkpoints.dot_checkpoint_schema.journal_state", table: .checkpoints)
        case .conversationContext: L10n.string("checkpoints.dot_checkpoint_schema.conversation_context", table: .checkpoints)
        case .activeGoals: L10n.string("checkpoints.dot_checkpoint_schema.active_goals", table: .checkpoints)
        case .pendingTasks: L10n.string("checkpoints.dot_checkpoint_schema.pending_tasks", table: .checkpoints)
        case .skillConfiguration: L10n.string("checkpoints.dot_checkpoint_schema.skill_configuration", table: .checkpoints)
        case .agentPreferences: L10n.string("checkpoints.dot_checkpoint_schema.agent_preferences", table: .checkpoints)
        case .avatarConfiguration: L10n.string("checkpoints.dot_checkpoint_schema.avatar_configuration", table: .checkpoints)
        }
    }

    var symbol: String {
        switch self {
        case .identity: "person.text.rectangle"
        case .personalityDNA: "waveform.path"
        case .voiceDNA: "waveform"
        case .relationshipState: "person.2"
        case .memoryBlocks: "brain"
        case .knowledgeGraph: "leaf"
        case .journalState: "book.pages"
        case .conversationContext: "bubble.left.and.bubble.right"
        case .activeGoals: "target"
        case .pendingTasks: "checklist"
        case .skillConfiguration: "puzzlepiece.extension"
        case .agentPreferences: "slider.horizontal.3"
        case .avatarConfiguration: "paintbrush"
        }
    }

    static let allSet: Set<DotCheckpointDomain> = Set(allCases)
    static let personalityOnly: Set<DotCheckpointDomain> = [.personalityDNA, .voiceDNA, .avatarConfiguration]
    static let memoryOnly: Set<DotCheckpointDomain> = [.memoryBlocks, .knowledgeGraph, .journalState]
}

// MARK: - Domain State Payloads (Strict Non-Economic, Non-Credential State)

struct DotIdentitySnapshot: Codable, Equatable, Hashable, Sendable {
    var dotId: String
    var name: String
    var createdAt: Date?
    var customCharacter: String?
    var isCloudDot: Bool
}

struct DotPersonalityDNASnapshot: Codable, Equatable, Hashable, Sendable {
    var tone: String
    var detail: Int
    var expressivity: Int
    var genomeValues: [String: Int]
    var signature: String
}

struct DotVoiceDNASnapshot: Codable, Equatable, Hashable, Sendable {
    var neuralVoice: Int?
    var pair: Int
    var rate: Float
    var pause: Double
    var emphasis: Float
}

struct DotRelationshipSnapshot: Codable, Equatable, Hashable, Sendable {
    var role: String
    var archetype: Int
    var receipts: Bool
    var presence: Bool
    var customRole: String
}

struct DotMemoryRecordSnapshot: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String
    var kind: String
    var text: String
    var revision: Int
    var recordedAt: Date?
}

struct DotMemoryBlocksSnapshot: Codable, Equatable, Hashable, Sendable {
    var longTermInstruction: String
    var memories: [DotMemoryRecordSnapshot]
}

struct DotKnowledgeGraphSnapshot: Codable, Equatable, Hashable, Sendable {
    struct NodeRef: Codable, Equatable, Hashable, Sendable {
        var id: UUID
        var topic: String
        var distilledFact: String
        var tags: [String]
        var confidence: Double
    }
    var nodes: [NodeRef]
}

struct DotJournalStateSnapshot: Codable, Equatable, Hashable, Sendable {
    var journalRevision: Int
    var activeEntryCount: Int
    var highlightEntryIds: [UUID]
    var policy: DotJournalPolicy
}

struct DotConversationContextSnapshot: Codable, Equatable, Hashable, Sendable {
    var activeThreadId: UUID?
    var recentTopics: [String]
    var turnCount: Int
}

struct DotActiveGoalsSnapshot: Codable, Equatable, Hashable, Sendable {
    var primaryGoal: String
    var trackedGoals: [String]
}

struct DotPendingTasksSnapshot: Codable, Equatable, Hashable, Sendable {
    struct TaskSummary: Codable, Equatable, Hashable, Sendable {
        var id: String
        var title: String
        var status: String
    }
    var tasks: [TaskSummary]
}

struct DotSkillConfigurationSnapshot: Codable, Equatable, Hashable, Sendable {
    var companionSkills: [String]
    var studioTools: [String]
    var skillPackageVersion: Int
}

struct DotAgentPreferencesSnapshot: Codable, Equatable, Hashable, Sendable {
    var preferredEffort: String
    var replyStyle: String
    var useMemory: Bool
    var formatMarkdown: Bool
}

struct DotAvatarConfigurationSnapshot: Codable, Equatable, Hashable, Sendable {
    var characterRaw: String
    var tintRaw: String?
}

/// Complete materialised snapshot of a Dot's versionable state.
/// Explicitly excludes Genesis assets, billing, subscriptions, credits, credentials, and external side-effects.
struct DotStateSnapshot: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int = Self.currentSchemaVersion
    var identity: DotIdentitySnapshot
    var personalityDNA: DotPersonalityDNASnapshot
    var voiceDNA: DotVoiceDNASnapshot
    var relationshipState: DotRelationshipSnapshot
    var memoryBlocks: DotMemoryBlocksSnapshot
    var knowledgeGraph: DotKnowledgeGraphSnapshot
    var journalState: DotJournalStateSnapshot
    var conversationContext: DotConversationContextSnapshot
    var activeGoals: DotActiveGoalsSnapshot
    var pendingTasks: DotPendingTasksSnapshot
    var skillConfiguration: DotSkillConfigurationSnapshot
    var agentPreferences: DotAgentPreferencesSnapshot
    var avatarConfiguration: DotAvatarConfigurationSnapshot
}

// MARK: - Manifest, Delta, Dependency & Event Journal

struct CheckpointDependencyManifest: Codable, Equatable, Hashable, Sendable {
    var appVersion: String
    var schemaVersion: Int
    var skillPackageVersion: Int
    var modelRoute: String
    var modelIdentifier: String?
}

struct CheckpointDeltaSummary: Codable, Equatable, Hashable, Sendable {
    var changedDomains: [DotCheckpointDomain]
    var reusedBlobCount: Int
    var newBlobCount: Int
    var memoryAddedCount: Int
    var memoryRemovedCount: Int
}

struct DotCheckpointManifest: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: UUID
    var dotId: String
    var parentId: UUID?
    var branchId: UUID
    var branchName: String
    var version: Int
    var schemaVersion: Int
    var kind: DotCheckpointKind
    var label: String
    var note: String?
    var createdAt: Date
    var stateHash: String
    /// Content-Addressed Storage map: DotCheckpointDomain.rawValue -> SHA-256 hex blob hash
    var blobHashes: [String: String]
    var deltaFromParent: CheckpointDeltaSummary?
    var dependencyManifest: CheckpointDependencyManifest
    var isCloudBackedUp: Bool
    var cloudSyncedAt: Date?
    var forkedFromDotId: String?
    var forkedFromCheckpointId: UUID?

    static func computeStateHash(blobHashes: [String: String], schemaVersion: Int) -> String {
        let sorted = blobHashes.keys.sorted().map { "\($0)=\(blobHashes[$0] ?? "")" }.joined(separator: ";")
        let canonical = "v\(schemaVersion)|\(sorted)"
        return SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct DotCheckpointEventRecord: Codable, Equatable, Identifiable, Sendable {
    enum EventType: String, Codable, Sendable {
        case created
        case restored
        case selectiveRestored
        case forked
        case compacted
        case tombstonePropagated
        case synced
        case exported
        case imported
        case restoreRolledBack
    }
    var id: UUID = UUID()
    var timestamp: Date = Date()
    var type: EventType
    var checkpointId: UUID?
    var branchId: UUID?
    var detail: String
}

// MARK: - Comparison, Semantic Diff & Restore Plan

struct DotPersonalityAxisDelta: Equatable, Identifiable, Sendable {
    var id: String { axisKey }
    let axisKey: String
    let axisName: String
    let before: Int
    let after: Int
    var delta: Int { after - before }
}

struct DotCheckpointSemanticDiff: Equatable, Sendable {
    let fromCheckpointId: UUID
    let toCheckpointId: UUID
    let changedDomains: [DotCheckpointDomain]
    let personalityDeltas: [DotPersonalityAxisDelta]
    let toneChanged: (from: String, to: String)?
    let avatarChanged: (from: String, to: String)?
    let memoriesAdded: [DotMemoryRecordSnapshot]
    let memoriesRemoved: [DotMemoryRecordSnapshot]
    let memoriesModified: [(before: DotMemoryRecordSnapshot, after: DotMemoryRecordSnapshot)]
    let knowledgeAddedCount: Int
    let knowledgeRemovedCount: Int
    let skillsAdded: [String]
    let skillsRemoved: [String]
    let goalChanged: (from: String, to: String)?
    let summary: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.fromCheckpointId == rhs.fromCheckpointId
            && lhs.toCheckpointId == rhs.toCheckpointId
            && lhs.changedDomains == rhs.changedDomains
            && lhs.personalityDeltas == rhs.personalityDeltas
            && lhs.memoriesAdded == rhs.memoriesAdded
            && lhs.memoriesRemoved == rhs.memoriesRemoved
            && lhs.skillsAdded == rhs.skillsAdded
            && lhs.skillsRemoved == rhs.skillsRemoved
            && lhs.summary == rhs.summary
    }
}

struct DotCheckpointRestoreChange: Equatable, Identifiable, Sendable {
    let id = UUID()
    let domain: DotCheckpointDomain
    let description: String
}

struct DotCheckpointRestorePlan: Equatable, Sendable {
    let targetManifest: DotCheckpointManifest
    let selectedDomains: Set<DotCheckpointDomain>
    let willModify: [DotCheckpointRestoreChange]
    let willPreserve: [String]
    let willDelete: [String]
    let excludedNonRollbackable: [String]
    let willCreatePreRestoreCheckpoint: Bool
    let isCompatible: Bool
    let migrationNotes: [String]
}

struct DotCheckpointForkResult: Equatable, Sendable {
    let sourceDotId: String
    let sourceCheckpointId: UUID
    let newDotId: String
    let newDotName: String
    let branchId: UUID
    let initialCheckpoint: DotCheckpointManifest
}

// MARK: - Security & Economic Redaction Guard

enum DotCheckpointSecurityGuard {
    /// Keys or terms representing security, billing, or economic state that MUST NEVER be snapshotted or restored.
    static let forbiddenEconomicKeys: Set<String> = [
        "genesis_asset", "genesis_token", "subscription_receipt", "credit_balance",
        "voucher", "payment_method", "access_token", "refresh_token", "api_key",
        "private_key", "vault_master_key", "session_cookie", "oauth_token"
    ]

    static func sanitizeDictionary(_ raw: [String: String]) -> [String: String] {
        raw.filter { key, _ in
            let lower = key.lowercased()
            return !forbiddenEconomicKeys.contains(lower)
                && !lower.contains("token")
                && !lower.contains("secret")
                && !lower.contains("password")
                && !lower.contains("billing")
                && !lower.contains("payment")
                && !lower.contains("credit")
                && !lower.contains("genesis")
        }
    }

    static func standardNonRollbackableDisclosures() -> [String] {
        [
            L10n.string("checkpoints.dot_checkpoint_schema.sent_messages_and_delivered_external", table: .checkpoints),
            L10n.string("checkpoints.dot_checkpoint_schema.genesis_assets_subscriptions_credits_billi", table: .checkpoints),
            L10n.string("checkpoints.dot_checkpoint_schema.permanently_deleted_private_records_stay", table: .checkpoints)
        ]
    }
}

// MARK: - Portable Export Bundle

struct DotCheckpointExportBundle: Codable, Sendable {
    var formatVersion: Int = 1
    var exportedAt: Date
    var manifest: DotCheckpointManifest
    var snapshot: DotStateSnapshot
    var bundleDigest: String

    static func computeDigest(manifest: DotCheckpointManifest, snapshot: DotStateSnapshot) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let mData = try encoder.encode(manifest)
        let sData = try encoder.encode(snapshot)
        var hasher = SHA256()
        hasher.update(data: mData)
        hasher.update(data: sData)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
