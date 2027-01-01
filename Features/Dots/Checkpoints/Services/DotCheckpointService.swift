import Foundation
import os

/// Protocol abstracting live Dot state reads and atomic writes so both production
/// storage (`BotProfile`, `CompanionProfile`, `CompanionJournal`, `DotJournalStore`)
/// and deterministic unit tests share the exact same capture & restore engine.
@MainActor
protocol DotLiveStateAdapter {
    func captureLiveState(dotId: String, studioDot: StudioDot?, activeThread: LocalThread?) throws -> DotStateSnapshot
    func applyLiveState(
        dotId: String,
        snapshot: DotStateSnapshot,
        domains: Set<DotCheckpointDomain>,
        tombstones: Set<String>
    ) throws
}

/// Default production adapter reading/writing real on-device Dot state.
/// Never touches Genesis assets, subscriptions, credits, billing, credentials, or sent messages.
@MainActor
final class DefaultDotLiveStateAdapter: DotLiveStateAdapter {
    private let journalStore: DotJournalStore
    private let defaults: UserDefaults

    init(journalStore: DotJournalStore = .shared, defaults: UserDefaults = .standard) {
        self.journalStore = journalStore
        self.defaults = defaults
    }

    func captureLiveState(dotId: String, studioDot: StudioDot?, activeThread: LocalThread?) throws -> DotStateSnapshot {
        let isPersonal = studioDot == nil && dotId == CompanionRuntime.primary
        let profile = BotProfile.read(from: defaults)
        let personality = isPersonal ? (profile.personality ?? DotPersonality()) : DotPersonality()
        let genome = isPersonal ? DotGenome(profile.dna) : DotGenome(studioDot?.dna)
        let voice = VoiceDNA(identity: studioDot?.id ?? profile.character.rawValue, personality: personality, genome: genome)

        let companion = (try? CompanionProfile.load(dotId)) ?? CompanionProfile()
        let companionEntries = (try? CompanionJournal.list(dotId)) ?? []
        var memoryRecords = companionEntries.map {
            DotMemoryRecordSnapshot(id: $0.id.uuidString, kind: $0.kind, text: $0.text, revision: $0.revision, recordedAt: nil)
        }
        if let studioMemories = studioDot?.memories {
            for (idx, m) in studioMemories.enumerated() {
                memoryRecords.append(DotMemoryRecordSnapshot(
                    id: "studio-\(idx)-\(m.text.hashValue)",
                    kind: "memory",
                    text: m.text,
                    revision: 1,
                    recordedAt: m.createdAt.flatMap(DotCloud.time)
                ))
            }
        }

        let journalEntries = (try? journalStore.loadEntries(dotId: dotId)) ?? []
        let journalRevision = (try? journalStore.revision(for: dotId)) ?? 0
        let journalPolicy = (try? journalStore.policy(for: dotId)) ?? DotJournalPolicy()
        let knowledgeNodes = (try? journalStore.knowledgeNodes(for: dotId)) ?? []

        let recentTopics = Array((activeThread?.turns ?? [])
            .filter { $0.role == "user" && $0.failed != true }
            .suffix(6)
            .map { String($0.previewLine.prefix(64)) })

        let trackedGoals = journalEntries
            .filter { $0.kind == .goalProgress }
            .prefix(5)
            .map(\.title)

        return DotStateSnapshot(
            schemaVersion: DotStateSnapshot.currentSchemaVersion,
            identity: DotIdentitySnapshot(
                dotId: dotId,
                name: studioDot?.name ?? profile.name,
                createdAt: isPersonal ? profile.createdAt : nil,
                customCharacter: studioDot?.personality,
                isCloudDot: studioDot != nil
            ),
            personalityDNA: DotPersonalityDNASnapshot(
                tone: personality.tone.rawValue,
                detail: personality.detail,
                expressivity: personality.expressivity,
                genomeValues: genome?.values ?? DotGenome(randomized: false).values,
                signature: genome?.signature ?? personality.tone.name
            ),
            voiceDNA: DotVoiceDNASnapshot(
                neuralVoice: personality.neuralVoice,
                pair: voice.pair,
                rate: voice.rate,
                pause: voice.pause,
                emphasis: voice.emphasis
            ),
            relationshipState: DotRelationshipSnapshot(
                role: companion.role,
                archetype: companion.archetype,
                receipts: companion.receipts,
                presence: companion.presence,
                customRole: companion.custom
            ),
            memoryBlocks: DotMemoryBlocksSnapshot(
                longTermInstruction: studioDot?.memory ?? "",
                memories: memoryRecords
            ),
            knowledgeGraph: DotKnowledgeGraphSnapshot(
                nodes: knowledgeNodes.map {
                    .init(id: $0.id, topic: $0.topic, distilledFact: $0.distilledFact, tags: $0.tags, confidence: $0.confidence)
                }
            ),
            journalState: DotJournalStateSnapshot(
                journalRevision: journalRevision,
                activeEntryCount: journalEntries.count,
                highlightEntryIds: journalEntries.sorted { $0.importance > $1.importance }.prefix(6).map(\.id),
                policy: journalPolicy
            ),
            conversationContext: DotConversationContextSnapshot(
                activeThreadId: activeThread?.id,
                recentTopics: recentTopics,
                turnCount: activeThread?.turns.count ?? 0
            ),
            activeGoals: DotActiveGoalsSnapshot(
                primaryGoal: studioDot?.goal ?? "",
                trackedGoals: trackedGoals
            ),
            pendingTasks: DotPendingTasksSnapshot(tasks: []),
            skillConfiguration: DotSkillConfigurationSnapshot(
                companionSkills: companion.skills,
                studioTools: studioDot?.tools ?? [],
                skillPackageVersion: CompanionPackage.current?.version ?? 1
            ),
            agentPreferences: DotAgentPreferencesSnapshot(
                preferredEffort: defaults.string(forKey: "dot.preferredEffort") ?? "auto",
                replyStyle: defaults.string(forKey: "dot.replyStyle") ?? "Custom",
                useMemory: defaults.bool(forKey: "dot.useMemory"),
                formatMarkdown: defaults.object(forKey: "dot.formatMarkdown") as? Bool ?? true
            ),
            avatarConfiguration: DotAvatarConfigurationSnapshot(
                characterRaw: (studioDot?.character.character ?? profile.character).rawValue,
                tintRaw: (studioDot?.character.tint ?? profile.tint)?.rawValue
            )
        )
    }

    func applyLiveState(
        dotId: String,
        snapshot: DotStateSnapshot,
        domains: Set<DotCheckpointDomain>,
        tombstones: Set<String>
    ) throws {
        // 1. Personal BotProfile (Identity, Personality DNA, Voice DNA, Avatar)
        if dotId == CompanionRuntime.primary,
           !domains.isDisjoint(with: [.identity, .personalityDNA, .voiceDNA, .avatarConfiguration]) {
            var profile = BotProfile.read(from: defaults)
            if domains.contains(.identity), !snapshot.identity.name.isEmpty {
                profile.name = snapshot.identity.name
            }
            if domains.contains(.avatarConfiguration) {
                if let character = BotProfile.Character(rawValue: snapshot.avatarConfiguration.characterRaw) {
                    profile.character = character
                }
                profile.tint = snapshot.avatarConfiguration.tintRaw.flatMap(BotProfile.Tint.init(rawValue:))
            }
            if domains.contains(.personalityDNA) || domains.contains(.voiceDNA) {
                var style = profile.personality ?? DotPersonality()
                if domains.contains(.personalityDNA) {
                    if let tone = DotPersonality.Tone(rawValue: snapshot.personalityDNA.tone) {
                        style.tone = tone
                    }
                    style.detail = min(4, max(0, snapshot.personalityDNA.detail))
                    style.expressivity = min(4, max(0, snapshot.personalityDNA.expressivity))
                    if let validGenome = DotGenome(snapshot.personalityDNA.genomeValues) {
                        profile.dna = validGenome.values
                    }
                }
                if domains.contains(.voiceDNA) {
                    style.neuralVoice = snapshot.voiceDNA.neuralVoice
                }
                profile.personality = style
            }
            try profile.save(to: defaults)
        }

        // 2. Companion Relationship & Skills
        if domains.contains(.relationshipState) || domains.contains(.skillConfiguration) {
            var comp = (try? CompanionProfile.load(dotId)) ?? CompanionProfile()
            if domains.contains(.relationshipState) {
                comp.role = snapshot.relationshipState.role
                comp.archetype = snapshot.relationshipState.archetype
                comp.receipts = snapshot.relationshipState.receipts
                comp.presence = snapshot.relationshipState.presence
                comp.custom = snapshot.relationshipState.customRole
            }
            if domains.contains(.skillConfiguration) {
                comp.skills = snapshot.skillConfiguration.companionSkills
            }
            if comp.valid {
                try comp.save(dotId)
            }
        }

        // 3. Memory Blocks (strictly honoring permanent deletion tombstones!)
        if domains.contains(.memoryBlocks) {
            try CompanionJournal.erase(dotId)
            for item in snapshot.memoryBlocks.memories where !tombstones.contains(item.id) {
                let validKinds = ["preference", "boundary", "memory", "commitment", "repair", "milestone"]
                let kind = validKinds.contains(item.kind) ? item.kind : "memory"
                try? CompanionJournal.remember(dotId, kind: kind, text: item.text)
            }
        }

        // 4. Knowledge Graph Nodes
        if domains.contains(.knowledgeGraph) {
            for ref in snapshot.knowledgeGraph.nodes {
                let node = DotKnowledgeNode(
                    id: ref.id,
                    dotId: dotId,
                    topic: ref.topic,
                    distilledFact: ref.distilledFact,
                    sourceEntryIds: [],
                    tags: ref.tags,
                    confidence: ref.confidence,
                    updatedAt: Date()
                )
                try journalStore.upsertKnowledgeNode(node)
            }
        }

        // 5. Journal Policy
        if domains.contains(.journalState) {
            try journalStore.savePolicy(snapshot.journalState.policy, for: dotId)
        }

        // 6. Agent Preferences
        if domains.contains(.agentPreferences) {
            defaults.set(snapshot.agentPreferences.preferredEffort, forKey: "dot.preferredEffort")
            defaults.set(snapshot.agentPreferences.replyStyle, forKey: "dot.replyStyle")
            defaults.set(snapshot.agentPreferences.useMemory, forKey: "dot.useMemory")
            defaults.set(snapshot.agentPreferences.formatMarkdown, forKey: "dot.formatMarkdown")
        }
    }
}

// MARK: - Checkpoint Service (Diff, Restore Plan, Atomic Restore, Fork)

@MainActor
final class DotCheckpointService {
    static let shared = DotCheckpointService()
    static let didChange = Notification.Name("si.veloxity.dotCheckpointsDidChange")

    let store: DotCheckpointStore
    let adapter: any DotLiveStateAdapter
    let syncEngine: DotCheckpointCloudSync
    private let logger = Logger(subsystem: "si.veloxity.chat", category: "DotCheckpoints")

    init(
        store: DotCheckpointStore = .shared,
        adapter: (any DotLiveStateAdapter)? = nil,
        syncEngine: DotCheckpointCloudSync = DotCheckpointCloudSync()
    ) {
        self.store = store
        self.adapter = adapter ?? DefaultDotLiveStateAdapter()
        self.syncEngine = syncEngine
    }

    // MARK: - Create Checkpoint

    @discardableResult
    func createCheckpoint(
        dotId: String,
        kind: DotCheckpointKind,
        label: String,
        note: String? = nil,
        studioDot: StudioDot? = nil,
        activeThread: LocalThread? = nil,
        branchId: UUID? = nil
    ) throws -> DotCheckpointManifest {
        let snapshot = try adapter.captureLiveState(dotId: dotId, studioDot: studioDot, activeThread: activeThread)
        let route = DotContext.Route.device
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let deps = CheckpointDependencyManifest(
            appVersion: appVersion,
            schemaVersion: snapshot.schemaVersion,
            skillPackageVersion: snapshot.skillConfiguration.skillPackageVersion,
            modelRoute: route.label,
            modelIdentifier: LocalModel.selected?.name ?? (AppleModel.available ? "Apple Foundation Models" : nil)
        )
        let manifest = try store.saveCheckpoint(
            dotId: dotId,
            snapshot: snapshot,
            kind: kind,
            label: label,
            note: note,
            dependencyManifest: deps,
            branchId: branchId
        )
        notifyChange(dotId: dotId)
        return manifest
    }

    func deleteCheckpoint(dotId: String, checkpointId: UUID) throws {
        try store.deleteCheckpoint(dotId: dotId, checkpointId: checkpointId)
        notifyChange(dotId: dotId)
    }

    // MARK: - Semantic Comparison & Diff

    func compare(dotId: String, from fromId: UUID, to toId: UUID) throws -> DotCheckpointSemanticDiff {
        let a = try store.materializeSnapshot(dotId: dotId, checkpointId: fromId)
        let b = try store.materializeSnapshot(dotId: dotId, checkpointId: toId)

        var changedDomains = [DotCheckpointDomain]()
        if a.identity != b.identity { changedDomains.append(.identity) }
        if a.personalityDNA != b.personalityDNA { changedDomains.append(.personalityDNA) }
        if a.voiceDNA != b.voiceDNA { changedDomains.append(.voiceDNA) }
        if a.relationshipState != b.relationshipState { changedDomains.append(.relationshipState) }
        if a.memoryBlocks != b.memoryBlocks { changedDomains.append(.memoryBlocks) }
        if a.knowledgeGraph != b.knowledgeGraph { changedDomains.append(.knowledgeGraph) }
        if a.journalState != b.journalState { changedDomains.append(.journalState) }
        if a.conversationContext != b.conversationContext { changedDomains.append(.conversationContext) }
        if a.activeGoals != b.activeGoals { changedDomains.append(.activeGoals) }
        if a.pendingTasks != b.pendingTasks { changedDomains.append(.pendingTasks) }
        if a.skillConfiguration != b.skillConfiguration { changedDomains.append(.skillConfiguration) }
        if a.agentPreferences != b.agentPreferences { changedDomains.append(.agentPreferences) }
        if a.avatarConfiguration != b.avatarConfiguration { changedDomains.append(.avatarConfiguration) }

        var axisDeltas = [DotPersonalityAxisDelta]()
        for (idx, key) in DotGenome.keys.enumerated() {
            let before = a.personalityDNA.genomeValues[key] ?? 50
            let after = b.personalityDNA.genomeValues[key] ?? 50
            if before != after {
                axisDeltas.append(DotPersonalityAxisDelta(
                    axisKey: key,
                    axisName: DotGenome.names[idx],
                    before: before,
                    after: after
                ))
            }
        }

        let toneChanged = a.personalityDNA.tone != b.personalityDNA.tone
            ? (a.personalityDNA.tone, b.personalityDNA.tone) : nil
        let avatarChanged = a.avatarConfiguration != b.avatarConfiguration
            ? (a.avatarConfiguration.characterRaw, b.avatarConfiguration.characterRaw) : nil

        let mapA = Dictionary(uniqueKeysWithValues: a.memoryBlocks.memories.map { ($0.id, $0) })
        let mapB = Dictionary(uniqueKeysWithValues: b.memoryBlocks.memories.map { ($0.id, $0) })
        let added = b.memoryBlocks.memories.filter { mapA[$0.id] == nil }
        let removed = a.memoryBlocks.memories.filter { mapB[$0.id] == nil }
        var modified = [(before: DotMemoryRecordSnapshot, after: DotMemoryRecordSnapshot)]()
        for (id, itemB) in mapB {
            if let itemA = mapA[id], itemA.text != itemB.text || itemA.kind != itemB.kind {
                modified.append((itemA, itemB))
            }
        }

        let nodesA = Set(a.knowledgeGraph.nodes.map(\.id))
        let nodesB = Set(b.knowledgeGraph.nodes.map(\.id))
        let skillsA = Set(a.skillConfiguration.companionSkills + a.skillConfiguration.studioTools)
        let skillsB = Set(b.skillConfiguration.companionSkills + b.skillConfiguration.studioTools)
        let goalChanged = a.activeGoals.primaryGoal != b.activeGoals.primaryGoal
            ? (a.activeGoals.primaryGoal, b.activeGoals.primaryGoal) : nil

        var parts = [String]()
        if !axisDeltas.isEmpty || toneChanged != nil {
            parts.append(L10n.format("checkpoints.dot_checkpoint.personality_shifted_traits", table: .checkpoints, String(describing: axisDeltas.count)))
        }
        if !added.isEmpty || !removed.isEmpty {
            parts.append(L10n.format("checkpoints.dot_checkpoint.memories", table: .checkpoints, String(describing: added.count), String(describing: removed.count)))
        }
        if skillsA != skillsB {
            parts.append(L10n.string("checkpoints.dot_checkpoint.skills_updated", table: .checkpoints))
        }
        let summary = parts.isEmpty
            ? L10n.string("checkpoints.dot_checkpoint.no_semantic_state_changes_detected", table: .checkpoints)
            : parts.joined(separator: " · ")

        return DotCheckpointSemanticDiff(
            fromCheckpointId: fromId,
            toCheckpointId: toId,
            changedDomains: changedDomains,
            personalityDeltas: axisDeltas,
            toneChanged: toneChanged,
            avatarChanged: avatarChanged,
            memoriesAdded: added,
            memoriesRemoved: removed,
            memoriesModified: modified,
            knowledgeAddedCount: nodesB.subtracting(nodesA).count,
            knowledgeRemovedCount: nodesA.subtracting(nodesB).count,
            skillsAdded: Array(skillsB.subtracting(skillsA)).sorted(),
            skillsRemoved: Array(skillsA.subtracting(skillsB)).sorted(),
            goalChanged: goalChanged,
            summary: summary
        )
    }

    // MARK: - Restore Plan & Atomic Restore with Rollback-on-Failure

    func buildRestorePlan(
        dotId: String,
        targetCheckpointId: UUID,
        selectedDomains: Set<DotCheckpointDomain> = DotCheckpointDomain.allSet,
        studioDot: StudioDot? = nil
    ) throws -> DotCheckpointRestorePlan {
        let ledger = try store.loadLedger(dotId: dotId)
        guard let manifest = ledger.manifests.first(where: { $0.id == targetCheckpointId }) else {
            throw DotCheckpointStore.Failure.checkpointNotFound
        }
        let target = try store.materializeSnapshot(dotId: dotId, checkpointId: targetCheckpointId)
        let current = try adapter.captureLiveState(dotId: dotId, studioDot: studioDot, activeThread: nil)

        var willModify = [DotCheckpointRestoreChange]()
        var willPreserve = [String]()
        var willDelete = [String]()

        for domain in DotCheckpointDomain.allCases {
            if !selectedDomains.contains(domain) {
                willPreserve.append(domain.title)
                continue
            }
            switch domain {
            case .personalityDNA where current.personalityDNA != target.personalityDNA:
                willModify.append(.init(domain: domain, description: L10n.format("checkpoints.dot_checkpoint.tone", table: .checkpoints, String(describing: current.personalityDNA.tone), String(describing: target.personalityDNA.tone), String(describing: target.personalityDNA.signature))))
            case .memoryBlocks where current.memoryBlocks != target.memoryBlocks:
                let currentIds = Set(current.memoryBlocks.memories.map(\.id))
                let targetIds = Set(target.memoryBlocks.memories.map(\.id))
                let removed = currentIds.subtracting(targetIds).count
                let restored = targetIds.subtracting(currentIds).count
                willModify.append(.init(domain: domain, description: L10n.format("checkpoints.dot_checkpoint.restore_memories", table: .checkpoints, String(describing: target.memoryBlocks.memories.count), String(describing: restored), String(describing: removed))))
                if removed > 0 {
                    willDelete.append(L10n.format("checkpoints.dot_checkpoint.newer_memory_block_s_will", table: .checkpoints, String(describing: removed)))
                }
            case .avatarConfiguration where current.avatarConfiguration != target.avatarConfiguration:
                willModify.append(.init(domain: domain, description: "\(current.avatarConfiguration.characterRaw) → \(target.avatarConfiguration.characterRaw)"))
            case .skillConfiguration where current.skillConfiguration != target.skillConfiguration:
                willModify.append(.init(domain: domain, description: L10n.format("checkpoints.dot_checkpoint.skills_active", table: .checkpoints, String(describing: target.skillConfiguration.companionSkills.count))))
            case .relationshipState where current.relationshipState != target.relationshipState:
                willModify.append(.init(domain: domain, description: "\(current.relationshipState.role) → \(target.relationshipState.role)"))
            case .knowledgeGraph where current.knowledgeGraph != target.knowledgeGraph:
                willModify.append(.init(domain: domain, description: L10n.format("checkpoints.dot_checkpoint.knowledge_garden_nodes", table: .checkpoints, String(describing: target.knowledgeGraph.nodes.count))))
            case .activeGoals where current.activeGoals != target.activeGoals:
                willModify.append(.init(domain: domain, description: target.activeGoals.primaryGoal.isEmpty ? L10n.string("checkpoints.dot_checkpoint.cleared_goal", table: .checkpoints) : target.activeGoals.primaryGoal))
            default:
                break
            }
        }

        let compatible = manifest.schemaVersion <= DotStateSnapshot.currentSchemaVersion
        var migrationNotes = [String]()
        if manifest.dependencyManifest.modelRoute != DotContext.Route.device.label {
            migrationNotes.append(L10n.format("checkpoints.dot_checkpoint.captured_under_identity_continues_seamless", table: .checkpoints, String(describing: manifest.dependencyManifest.modelRoute), String(describing: DotContext.Route.device.label)))
        }

        return DotCheckpointRestorePlan(
            targetManifest: manifest,
            selectedDomains: selectedDomains,
            willModify: willModify,
            willPreserve: willPreserve,
            willDelete: willDelete,
            excludedNonRollbackable: DotCheckpointSecurityGuard.standardNonRollbackableDisclosures(),
            willCreatePreRestoreCheckpoint: true,
            isCompatible: compatible,
            migrationNotes: migrationNotes
        )
    }

    /// Executes an atomic restore: creates a Pre-Restore checkpoint first, applies selected domains,
    /// and rolls back automatically if any mutation throws.
    @discardableResult
    func executeRestore(
        dotId: String,
        plan: DotCheckpointRestorePlan,
        studioDot: StudioDot? = nil
    ) throws -> DotCheckpointManifest {
        guard plan.isCompatible else {
            throw DotCheckpointStore.Failure.incompatibleSchema(
                found: plan.targetManifest.schemaVersion,
                supported: DotStateSnapshot.currentSchemaVersion
            )
        }
        // 1. Always capture a Pre-Restore protection checkpoint first
        let preRestore = try createCheckpoint(
            dotId: dotId,
            kind: .preRestore,
            label: L10n.format("checkpoints.dot_checkpoint.before_restoring_v", table: .checkpoints, String(describing: plan.targetManifest.version)),
            studioDot: studioDot
        )
        let rollbackSnapshot = try store.materializeSnapshot(dotId: dotId, checkpointId: preRestore.id)
        let targetSnapshot = try store.materializeSnapshot(dotId: dotId, checkpointId: plan.targetManifest.id)
        let tombstones = try store.loadLedger(dotId: dotId).permanentTombstones

        // 2. Apply atomically with rollback-on-failure
        do {
            try adapter.applyLiveState(
                dotId: dotId,
                snapshot: targetSnapshot,
                domains: plan.selectedDomains,
                tombstones: tombstones
            )
        } catch {
            logger.error("Restore failed, rolling back to pre-restore snapshot: \(error.localizedDescription, privacy: .public)")
            try? adapter.applyLiveState(
                dotId: dotId,
                snapshot: rollbackSnapshot,
                domains: plan.selectedDomains,
                tombstones: tombstones
            )
            try? store.appendEvent(DotCheckpointEventRecord(
                type: .restoreRolledBack,
                checkpointId: plan.targetManifest.id,
                detail: "Restore aborted and rolled back: \(error.localizedDescription)"
            ), dotId: dotId)
            throw error
        }

        let isFull = plan.selectedDomains == DotCheckpointDomain.allSet
        try store.appendEvent(DotCheckpointEventRecord(
            type: isFull ? .restored : .selectiveRestored,
            checkpointId: plan.targetManifest.id,
            branchId: plan.targetManifest.branchId,
            detail: "Restored v\(plan.targetManifest.version) (\(plan.selectedDomains.count) domains)"
        ), dotId: dotId)
        notifyChange(dotId: dotId)
        return preRestore
    }

    // MARK: - Checkpoint Forking (Create Independent Dot from Historical Snapshot)

    func forkDot(
        fromDotId: String,
        checkpointId: UUID,
        newName: String
    ) throws -> DotCheckpointForkResult {
        let ledger = try store.loadLedger(dotId: fromDotId)
        guard let sourceManifest = ledger.manifests.first(where: { $0.id == checkpointId }) else {
            throw DotCheckpointStore.Failure.checkpointNotFound
        }
        var forkedSnapshot = try store.materializeSnapshot(dotId: fromDotId, checkpointId: checkpointId)
        let newDotId = "dot-fork-\(UUID().uuidString.lowercased())"
        let cleanName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = cleanName.isEmpty ? "\(forkedSnapshot.identity.name) Fork" : cleanName

        forkedSnapshot.identity.dotId = newDotId
        forkedSnapshot.identity.name = finalName
        forkedSnapshot.identity.createdAt = Date()
        forkedSnapshot.identity.isCloudDot = false
        // Fork starts with a clean conversation context (never duplicates sent message history)
        forkedSnapshot.conversationContext = DotConversationContextSnapshot(activeThreadId: nil, recentTopics: [], turnCount: 0)

        let branchId = UUID()
        let initial = try store.saveCheckpoint(
            dotId: newDotId,
            snapshot: forkedSnapshot,
            kind: .milestone,
            label: L10n.format("checkpoints.dot_checkpoint.forked_from", table: .checkpoints, String(describing: sourceManifest.label)),
            note: L10n.format("checkpoints.dot_checkpoint.independent_identity_branched_from_v", table: .checkpoints, String(describing: sourceManifest.version)),
            dependencyManifest: sourceManifest.dependencyManifest,
            branchId: branchId,
            forkedFromDotId: fromDotId,
            forkedFromCheckpointId: checkpointId
        )

        // Propagate source permanent deletion tombstones into the forked Dot too
        if !ledger.permanentTombstones.isEmpty {
            var forkLedger = try store.loadLedger(dotId: newDotId)
            forkLedger.permanentTombstones.formUnion(ledger.permanentTombstones)
            try store.saveLedger(forkLedger)
        }

        try store.appendEvent(DotCheckpointEventRecord(
            type: .forked,
            checkpointId: checkpointId,
            branchId: branchId,
            detail: "Forked independent Dot '\(finalName)' (\(newDotId))"
        ), dotId: fromDotId)

        notifyChange(dotId: fromDotId)
        notifyChange(dotId: newDotId)
        return DotCheckpointForkResult(
            sourceDotId: fromDotId,
            sourceCheckpointId: checkpointId,
            newDotId: newDotId,
            newDotName: finalName,
            branchId: branchId,
            initialCheckpoint: initial
        )
    }

    private func notifyChange(dotId: String) {
        NotificationCenter.default.post(name: Self.didChange, object: nil, userInfo: ["dotId": dotId])
    }
}
