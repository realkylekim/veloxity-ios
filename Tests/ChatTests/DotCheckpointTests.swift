import XCTest
import CryptoKit
import SwiftUI
import UIKit
@testable import Veloxity

@MainActor
final class DotCheckpointTests: XCTestCase {
    private var tempDir: URL!
    private var testKey: SymmetricKey!
    private var store: DotCheckpointStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory.appending(path: "DotCheckpointTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        testKey = SymmetricKey(size: .bits256)
        store = DotCheckpointStore(directory: tempDir, keyProvider: { [testKey] in testKey! })
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        store = nil
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private final class MockLiveAdapter: DotLiveStateAdapter {
        var states: [String: DotStateSnapshot] = [:]
        var failOnApplyDomains: Set<DotCheckpointDomain> = []
        var applyCount: Int = 0

        init(dotId: String, initial: DotStateSnapshot) {
            states[dotId] = initial
        }

        func captureLiveState(dotId: String, studioDot: StudioDot?, activeThread: LocalThread?) throws -> DotStateSnapshot {
            guard let s = states[dotId] else {
                throw DotCheckpointStore.Failure.checkpointNotFound
            }
            return s
        }

        func applyLiveState(
            dotId: String,
            snapshot: DotStateSnapshot,
            domains: Set<DotCheckpointDomain>,
            tombstones: Set<String>
        ) throws {
            applyCount += 1
            if !failOnApplyDomains.isDisjoint(with: domains) {
                throw NSError(domain: "DotCheckpointTests", code: 500, userInfo: [NSLocalizedDescriptionKey: "Simulated mid-restore write failure"])
            }
            var current = states[dotId] ?? snapshot
            if domains.contains(.identity) { current.identity = snapshot.identity }
            if domains.contains(.personalityDNA) { current.personalityDNA = snapshot.personalityDNA }
            if domains.contains(.voiceDNA) { current.voiceDNA = snapshot.voiceDNA }
            if domains.contains(.relationshipState) { current.relationshipState = snapshot.relationshipState }
            if domains.contains(.memoryBlocks) {
                var blocks = snapshot.memoryBlocks
                blocks.memories = blocks.memories.filter { !tombstones.contains($0.id) }
                current.memoryBlocks = blocks
            }
            if domains.contains(.knowledgeGraph) { current.knowledgeGraph = snapshot.knowledgeGraph }
            if domains.contains(.journalState) { current.journalState = snapshot.journalState }
            if domains.contains(.conversationContext) { current.conversationContext = snapshot.conversationContext }
            if domains.contains(.activeGoals) { current.activeGoals = snapshot.activeGoals }
            if domains.contains(.pendingTasks) { current.pendingTasks = snapshot.pendingTasks }
            if domains.contains(.skillConfiguration) { current.skillConfiguration = snapshot.skillConfiguration }
            if domains.contains(.agentPreferences) { current.agentPreferences = snapshot.agentPreferences }
            if domains.contains(.avatarConfiguration) { current.avatarConfiguration = snapshot.avatarConfiguration }
            states[dotId] = current
        }
    }

    private final class MockCloudTransport: DotCheckpointCloudTransport, @unchecked Sendable {
        var remoteBundles: [DotCheckpointExportBundle] = []
        var remoteTombstones: [String] = []
        var uploadedBatches: [[DotCheckpointExportBundle]] = []
        var uploadedTombstones: [[String]] = []
        var serverCursor: Int64 = 1

        func fetchDelta(dotId: String, after cursor: Int64) async throws -> DotCheckpointSyncPage {
            DotCheckpointSyncPage(
                bundles: remoteBundles,
                tombstones: remoteTombstones,
                cursor: serverCursor,
                hasMore: false
            )
        }

        func uploadBundles(dotId: String, bundles: [DotCheckpointExportBundle], tombstones: [String]) async throws -> Int64 {
            uploadedBatches.append(bundles)
            uploadedTombstones.append(tombstones)
            serverCursor += 1
            return serverCursor
        }
    }

    private func makeDeps() -> CheckpointDependencyManifest {
        CheckpointDependencyManifest(
            appVersion: "1.0",
            schemaVersion: DotStateSnapshot.currentSchemaVersion,
            skillPackageVersion: 1,
            modelRoute: "On-Device",
            modelIdentifier: "Apple Foundation Models"
        )
    }

    private func makeSnapshot(
        dotId: String = "dot-alpha",
        name: String = "Nova",
        tone: String = "calm",
        genome: [String: Int] = ["0": 50, "1": 50, "2": 50, "3": 50],
        memories: [DotMemoryRecordSnapshot] = [],
        skills: [String] = ["web_search", "journal"],
        primaryGoal: String = "Ship checkpoints"
    ) -> DotStateSnapshot {
        DotStateSnapshot(
            schemaVersion: DotStateSnapshot.currentSchemaVersion,
            identity: DotIdentitySnapshot(dotId: dotId, name: name, createdAt: Date(timeIntervalSince1970: 1_700_000_000), customCharacter: "Curious researcher", isCloudDot: false),
            personalityDNA: DotPersonalityDNASnapshot(tone: tone, detail: 2, expressivity: 2, genomeValues: genome, signature: "Balanced"),
            voiceDNA: DotVoiceDNASnapshot(neuralVoice: 0, pair: 0, rate: 1.0, pause: 0.16, emphasis: 0.026),
            relationshipState: DotRelationshipSnapshot(role: "companion", archetype: 1, receipts: true, presence: true, customRole: "Research partner"),
            memoryBlocks: DotMemoryBlocksSnapshot(longTermInstruction: "Be grounded", memories: memories),
            knowledgeGraph: DotKnowledgeGraphSnapshot(nodes: [
                .init(id: UUID(), topic: "Swift Architecture", distilledFact: "Feature-First modules", tags: ["engineering"], confidence: 0.92)
            ]),
            journalState: DotJournalStateSnapshot(journalRevision: 4, activeEntryCount: 4, highlightEntryIds: [], policy: DotJournalPolicy()),
            conversationContext: DotConversationContextSnapshot(activeThreadId: UUID(), recentTopics: ["checkpoints", "encryption"], turnCount: 12),
            activeGoals: DotActiveGoalsSnapshot(primaryGoal: primaryGoal, trackedGoals: [primaryGoal]),
            pendingTasks: DotPendingTasksSnapshot(tasks: [.init(id: "task-1", title: "Verify tests", status: "pending")]),
            skillConfiguration: DotSkillConfigurationSnapshot(companionSkills: skills, studioTools: [], skillPackageVersion: 1),
            agentPreferences: DotAgentPreferencesSnapshot(preferredEffort: "medium", replyStyle: "balanced", useMemory: true, formatMarkdown: true),
            avatarConfiguration: DotAvatarConfigurationSnapshot(characterRaw: "dot", tintRaw: "calm")
        )
    }

    // MARK: - Tests

    func testCASDeduplicationAndCopyOnWrite() throws {
        let dotId = "dot-cas"
        let mem1 = DotMemoryRecordSnapshot(id: "m-1", kind: "fact", text: "User prefers concise TypeScript.", revision: 1, recordedAt: Date())
        let s1 = makeSnapshot(dotId: dotId, memories: [mem1])
        let adapter = MockLiveAdapter(dotId: dotId, initial: s1)
        let service = DotCheckpointService(store: store, adapter: adapter)

        let cp1 = try service.createCheckpoint(dotId: dotId, kind: .manual, label: "Baseline")
        let blobsAfter1 = try store.blobCountOnDisk(dotId: dotId)
        XCTAssertEqual(blobsAfter1, DotCheckpointDomain.allCases.count)

        // Change ONLY personalityDNA — 12 of 13 domains must reuse existing CAS blobs
        var s2 = s1
        s2.personalityDNA = DotPersonalityDNASnapshot(tone: "playful", detail: 3, expressivity: 3, genomeValues: ["0": 80, "1": 60, "2": 50, "3": 75], signature: "Playful")
        adapter.states[dotId] = s2

        let cp2 = try service.createCheckpoint(dotId: dotId, kind: .automatic, label: "Tone Shift")
        let blobsAfter2 = try store.blobCountOnDisk(dotId: dotId)

        XCTAssertEqual(blobsAfter2, blobsAfter1 + 1, "Copy-on-Write CAS must only write 1 new blob for 1 changed domain")
        XCTAssertEqual(cp2.deltaFromParent?.changedDomains, [.personalityDNA])
        XCTAssertEqual(cp2.deltaFromParent?.reusedBlobCount, DotCheckpointDomain.allCases.count - 1)
        XCTAssertEqual(cp2.deltaFromParent?.newBlobCount, 1)
        XCTAssertEqual(cp2.parentId, cp1.id)
    }

    func testRemovingMiddleCheckpointPreservesSharedBlobsAndReconnectsChildren() throws {
        let dotId = "dot-delete-middle"
        let original = makeSnapshot(dotId: dotId)
        let adapter = MockLiveAdapter(dotId: dotId, initial: original)
        let service = DotCheckpointService(store: store, adapter: adapter)
        let first = try service.createCheckpoint(dotId: dotId, kind: .manual, label: "Original")
        let originalCount = try store.blobCountOnDisk(dotId: dotId)
        adapter.states[dotId]?.personalityDNA.tone = "playful"
        let middle = try service.createCheckpoint(dotId: dotId, kind: .milestone, label: "Private label")
        adapter.states[dotId] = original
        let last = try service.createCheckpoint(dotId: dotId, kind: .manual, label: "Same as original")
        XCTAssertEqual(try store.blobCountOnDisk(dotId: dotId), originalCount + 1)

        try service.deleteCheckpoint(dotId: dotId, checkpointId: middle.id)

        let reopened = DotCheckpointStore(directory: tempDir, keyProvider: { [testKey] in testKey! })
        let ledger = try reopened.loadLedger(dotId: dotId)
        XCTAssertEqual(ledger.manifests.map(\.id), [first.id, last.id])
        XCTAssertEqual(ledger.manifests.last?.parentId, first.id)
        XCTAssertNil(ledger.manifests.last?.deltaFromParent)
        XCTAssertEqual(ledger.branches.first?.headCheckpointId, last.id)
        XCTAssertFalse(ledger.events.contains { $0.checkpointId == middle.id })
        XCTAssertEqual(try reopened.blobCountOnDisk(dotId: dotId), originalCount)
        for id in [first.id, last.id] {
            XCTAssertEqual(try reopened.materializeSnapshot(dotId: dotId, checkpointId: id).personalityDNA,
                           original.personalityDNA)
        }
        XCTAssertThrowsError(try reopened.deleteCheckpoint(dotId: dotId, checkpointId: middle.id)) {
            XCTAssertEqual($0 as? DotCheckpointStore.Failure, .checkpointNotFound)
        }
        XCTAssertEqual(adapter.applyCount, 0)
    }

    func testRemovingLastCheckpointShowsEmptyTimelineAndPreservesVersionHistory() throws {
        let dotId = "dot-delete-last"
        let adapter = MockLiveAdapter(dotId: dotId, initial: makeSnapshot(dotId: dotId))
        let service = DotCheckpointService(store: store, adapter: adapter)
        let first = try service.createCheckpoint(dotId: dotId, kind: .manual, label: "First")
        let second = try service.createCheckpoint(dotId: dotId, kind: .manual, label: "Second")
        let model = DotCheckpointsViewModel(dotId: dotId, dotName: "Nova", service: service)
        model.reload()
        model.navigation.setImmediate(progress: 1)
        model.requestRemoval()
        XCTAssertEqual(model.deletionTarget?.id, first.id)
        model.deletionTarget = nil
        XCTAssertEqual(try store.listManifests(dotId: dotId).count, 2)
        model.navigation.setImmediate(progress: 0)
        model.requestRemoval()
        let confirmed = try XCTUnwrap(model.deletionTarget)
        XCTAssertEqual(confirmed.id, second.id)
        model.deletionTarget = nil
        model.deleteCheckpoint(confirmed)
        XCTAssertEqual(model.selectedManifest?.id, first.id)
        XCTAssertEqual(try store.listBranches(dotId: dotId).first?.headCheckpointId, first.id)
        model.deleteCheckpoint(first)
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertNil(model.selectedManifest)
        XCTAssertNil(try store.listBranches(dotId: dotId).first?.headCheckpointId)
        XCTAssertEqual(try store.blobCountOnDisk(dotId: dotId), 0)
        let next = try service.createCheckpoint(dotId: dotId, kind: .manual, label: "Fresh")
        XCTAssertNil(next.parentId)
        XCTAssertEqual(next.version, second.version + 1)
    }

    func testEncryptedAtRestAndCorruptionDetection() throws {
        let dotId = "dot-crypto"
        let secretMemory = "ULTRA_PRIVATE_CANARY_TOKEN_99421"
        let mem = DotMemoryRecordSnapshot(id: "m-secret", kind: "preference", text: secretMemory, revision: 1, recordedAt: Date())
        let adapter = MockLiveAdapter(dotId: dotId, initial: makeSnapshot(dotId: dotId, memories: [mem]))
        let service = DotCheckpointService(store: store, adapter: adapter)

        let cp = try service.createCheckpoint(dotId: dotId, kind: .manual, label: "Encrypted")
        let blobHash = try XCTUnwrap(cp.blobHashes[DotCheckpointDomain.memoryBlocks.rawValue])
        let blobURL = try store.blobURL(dotId: dotId, hash: blobHash)
        let rawEncrypted = try Data(contentsOf: blobURL)

        // Must NOT contain plaintext canary on disk
        XCTAssertNil(String(data: rawEncrypted, encoding: .utf8)?.range(of: secretMemory))
        XCTAssertNil(rawEncrypted.range(of: Data(secretMemory.utf8)))

        // Tamper with a byte inside the ciphertext -> must throw corruptBlob
        var tampered = rawEncrypted
        tampered[tampered.count / 2] ^= 0xFF
        try tampered.write(to: blobURL, options: .atomic)

        XCTAssertThrowsError(try store.materializeSnapshot(dotId: dotId, checkpointId: cp.id)) { error in
            XCTAssertEqual(error as? DotCheckpointStore.Failure, .corruptBlob(blobHash))
        }
    }

    func testSchemaVersionIncompatibilityRejected() throws {
        let dotId = "dot-schema"
        var futureSnapshot = makeSnapshot(dotId: dotId)
        futureSnapshot.schemaVersion = DotStateSnapshot.currentSchemaVersion + 99

        XCTAssertThrowsError(try store.saveCheckpoint(
            dotId: dotId,
            snapshot: futureSnapshot,
            kind: .manual,
            label: "Future",
            dependencyManifest: makeDeps()
        )) { error in
            XCTAssertEqual(error as? DotCheckpointStore.Failure, .incompatibleSchema(found: futureSnapshot.schemaVersion, supported: DotStateSnapshot.currentSchemaVersion))
        }
    }

    func testSemanticDiffDetectsPersonalityMemoryAndSkillsChanges() throws {
        let dotId = "dot-diff"
        let m1 = DotMemoryRecordSnapshot(id: "m1", kind: "fact", text: "Lives in Taipei", revision: 1, recordedAt: Date())
        let m2 = DotMemoryRecordSnapshot(id: "m2", kind: "fact", text: "Likes pour-over coffee", revision: 1, recordedAt: Date())
        let m2Edited = DotMemoryRecordSnapshot(id: "m2", kind: "fact", text: "Likes Ethiopian pour-over coffee", revision: 2, recordedAt: Date())
        let m3 = DotMemoryRecordSnapshot(id: "m3", kind: "goal", text: "Run half marathon", revision: 1, recordedAt: Date())

        let s1 = makeSnapshot(dotId: dotId, tone: "calm", genome: ["curiosity": 40, "creativity": 50], memories: [m1, m2], skills: ["journal"])
        let s2 = makeSnapshot(dotId: dotId, tone: "curious", genome: ["curiosity": 75, "creativity": 50], memories: [m2Edited, m3], skills: ["journal", "research"])

        let adapter = MockLiveAdapter(dotId: dotId, initial: s1)
        let service = DotCheckpointService(store: store, adapter: adapter)
        let cp1 = try service.createCheckpoint(dotId: dotId, kind: .manual, label: "v1")
        adapter.states[dotId] = s2
        let cp2 = try service.createCheckpoint(dotId: dotId, kind: .manual, label: "v2")

        let diff = try service.compare(dotId: dotId, from: cp1.id, to: cp2.id)
        XCTAssertEqual(diff.toneChanged?.from, "calm")
        XCTAssertEqual(diff.toneChanged?.to, "curious")
        XCTAssertEqual(diff.personalityDeltas.first?.delta, 35)
        XCTAssertEqual(diff.memoriesAdded.map(\.id), ["m3"])
        XCTAssertEqual(diff.memoriesRemoved.map(\.id), ["m1"])
        XCTAssertEqual(diff.memoriesModified.map(\.after.id), ["m2"])
        XCTAssertEqual(diff.skillsAdded, ["research"])
        XCTAssertTrue(diff.skillsRemoved.isEmpty)
    }

    func testSelectiveRestoreAndAtomicRollbackOnFailure() throws {
        let dotId = "dot-restore"
        let m1 = DotMemoryRecordSnapshot(id: "m1", kind: "fact", text: "Original memory", revision: 1, recordedAt: Date())
        let m2 = DotMemoryRecordSnapshot(id: "m2", kind: "fact", text: "Newer memory", revision: 1, recordedAt: Date())

        let s1 = makeSnapshot(dotId: dotId, tone: "calm", memories: [m1])
        let s2 = makeSnapshot(dotId: dotId, tone: "direct", memories: [m1, m2])

        let adapter = MockLiveAdapter(dotId: dotId, initial: s1)
        let service = DotCheckpointService(store: store, adapter: adapter)
        let cp1 = try service.createCheckpoint(dotId: dotId, kind: .manual, label: "Calm v1")
        adapter.states[dotId] = s2
        _ = try service.createCheckpoint(dotId: dotId, kind: .manual, label: "Direct v2")

        // 1. Selective Personality-only rollback must restore tone="calm" while KEEPING m2!
        let plan = try service.buildRestorePlan(dotId: dotId, targetCheckpointId: cp1.id, selectedDomains: [.personalityDNA])
        XCTAssertTrue(plan.selectedDomains.contains(.personalityDNA))
        XCTAssertFalse(plan.selectedDomains.contains(.memoryBlocks))
        XCTAssertFalse(plan.excludedNonRollbackable.isEmpty)

        let preRestore = try service.executeRestore(dotId: dotId, plan: plan)
        XCTAssertEqual(preRestore.kind, .preRestore)
        XCTAssertEqual(adapter.states[dotId]?.personalityDNA.tone, "calm")
        XCTAssertEqual(adapter.states[dotId]?.memoryBlocks.memories.count, 2, "Selective personality rollback must preserve newer memories")

        // 2. Atomic Rollback-on-Failure: fail mid-restore on memoryBlocks -> live state rolls back & logs restoreRolledBack
        adapter.failOnApplyDomains = [.memoryBlocks]
        let fullPlan = try service.buildRestorePlan(dotId: dotId, targetCheckpointId: cp1.id, selectedDomains: DotCheckpointDomain.allSet)
        XCTAssertThrowsError(try service.executeRestore(dotId: dotId, plan: fullPlan))

        let events = try store.listEvents(dotId: dotId)
        XCTAssertTrue(events.contains(where: { $0.type == .restoreRolledBack }))
        XCTAssertEqual(adapter.states[dotId]?.memoryBlocks.memories.count, 2, "Failed restore must not corrupt live memory state")
    }

    func testPermanentDeletionPropagationPreventsResurrection() throws {
        let dotId = "dot-tombstone"
        let keepMem = DotMemoryRecordSnapshot(id: "m-keep", kind: "fact", text: "Keep me", revision: 1, recordedAt: Date())
        let deletedMem = DotMemoryRecordSnapshot(id: "m-delete", kind: "secret", text: "Permanently deleted private note", revision: 1, recordedAt: Date())

        let adapter = MockLiveAdapter(dotId: dotId, initial: makeSnapshot(dotId: dotId, memories: [keepMem, deletedMem]))
        let service = DotCheckpointService(store: store, adapter: adapter)

        let cp1 = try service.createCheckpoint(dotId: dotId, kind: .manual, label: "Before Deletion")
        let cp2 = try service.createCheckpoint(dotId: dotId, kind: .automatic, label: "Also Has Secret")

        // Permanently delete m-delete across all checkpoints
        let scrubbedCount = try store.propagatePermanentDeletion(dotId: dotId, recordId: "m-delete")
        XCTAssertEqual(scrubbedCount, 2)

        // Materializing older cp1 and cp2 must NEVER resurrect m-delete
        let snap1 = try store.materializeSnapshot(dotId: dotId, checkpointId: cp1.id)
        let snap2 = try store.materializeSnapshot(dotId: dotId, checkpointId: cp2.id)
        XCTAssertEqual(snap1.memoryBlocks.memories.map(\.id), ["m-keep"])
        XCTAssertEqual(snap2.memoryBlocks.memories.map(\.id), ["m-keep"])

        // Restoring cp1 must also keep m-delete gone
        let plan = try service.buildRestorePlan(dotId: dotId, targetCheckpointId: cp1.id, selectedDomains: [.memoryBlocks])
        _ = try service.executeRestore(dotId: dotId, plan: plan)
        XCTAssertEqual(adapter.states[dotId]?.memoryBlocks.memories.map(\.id), ["m-keep"])
    }

    func testSecurityGuardStripsEconomicAndCredentialKeys() {
        let raw: [String: String] = [
            "tone": "calm",
            "genesis_wallet_balance": "99999",
            "subscription_receipt": "rcpt_123",
            "credit_balance": "500",
            "auth_token": "eyJhbGciOi...",
            "api_key": "sk-secret",
            "goal": "Learn Swift"
        ]
        let sanitized = DotCheckpointSecurityGuard.sanitizeDictionary(raw)
        XCTAssertEqual(sanitized["tone"], "calm")
        XCTAssertEqual(sanitized["goal"], "Learn Swift")
        XCTAssertNil(sanitized["genesis_wallet_balance"])
        XCTAssertNil(sanitized["subscription_receipt"])
        XCTAssertNil(sanitized["credit_balance"])
        XCTAssertNil(sanitized["auth_token"])
        XCTAssertNil(sanitized["api_key"])
    }

    func testForkDotCreatesIndependentIdentityWithCleanConversation() throws {
        let dotId = "dot-origin"
        let adapter = MockLiveAdapter(dotId: dotId, initial: makeSnapshot(dotId: dotId, name: "Origin Dot"))
        let service = DotCheckpointService(store: store, adapter: adapter)
        let cp = try service.createCheckpoint(dotId: dotId, kind: .milestone, label: "Milestone 1")

        let forked = try service.forkDot(fromDotId: dotId, checkpointId: cp.id, newName: "Forked Twin")
        XCTAssertNotEqual(forked.newDotId, dotId)
        XCTAssertEqual(forked.initialCheckpoint.dotId, forked.newDotId)

        let forkedSnapshot = try store.materializeSnapshot(dotId: forked.newDotId, checkpointId: forked.initialCheckpoint.id)
        XCTAssertEqual(forkedSnapshot.identity.name, "Forked Twin")
        XCTAssertNil(forkedSnapshot.conversationContext.activeThreadId, "Forked Dot must start with a clean conversation context")
    }

    func testCompactionPreservesMilestonesAndReclaimsOrphanBlobs() throws {
        let dotId = "dot-compact"
        let adapter = MockLiveAdapter(dotId: dotId, initial: makeSnapshot(dotId: dotId))
        let service = DotCheckpointService(store: store, adapter: adapter)

        let milestone = try service.createCheckpoint(dotId: dotId, kind: .milestone, label: "Keep Milestone")
        for i in 1...8 {
            var s = adapter.states[dotId]!
            s.activeGoals = DotActiveGoalsSnapshot(primaryGoal: "Goal \(i)", trackedGoals: ["Goal \(i)"])
            adapter.states[dotId] = s
            _ = try service.createCheckpoint(dotId: dotId, kind: .automatic, label: "Auto \(i)")
        }

        let beforeBlobs = try store.blobCountOnDisk(dotId: dotId)
        let result = try store.compact(dotId: dotId, keepRecent: 2)
        let afterBlobs = try store.blobCountOnDisk(dotId: dotId)
        let remainingIds = try store.listManifests(dotId: dotId).map(\.id)

        XCTAssertGreaterThan(result.removedCheckpoints, 0)
        XCTAssertGreaterThan(result.reclaimedBlobs, 0)
        XCTAssertLessThan(afterBlobs, beforeBlobs)
        XCTAssertTrue(remainingIds.contains(milestone.id), "Compaction must preserve milestone checkpoints")
    }

    func testExportImportRoundTripAndTamperRejection() throws {
        let dotId = "dot-export"
        let adapter = MockLiveAdapter(dotId: dotId, initial: makeSnapshot(dotId: dotId, name: "Exportable"))
        let service = DotCheckpointService(store: store, adapter: adapter)
        let cp = try service.createCheckpoint(dotId: dotId, kind: .manual, label: "Exportable Snapshot")

        let data = try store.exportBundle(dotId: dotId, checkpointId: cp.id)
        let imported = try store.importBundle(data, into: "dot-import-target")
        let materialized = try store.materializeSnapshot(dotId: "dot-import-target", checkpointId: imported.id)
        XCTAssertEqual(materialized.identity.name, "Exportable")

        // Tamper with exported JSON payload -> SHA-256 verification must fail
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var bundle = try decoder.decode(DotCheckpointExportBundle.self, from: data)
        bundle.snapshot.identity.name = "Hacked Name"
        let tamperedData = try encoder.encode(bundle)
        XCTAssertThrowsError(try store.importBundle(tamperedData, into: "dot-import-target")) { error in
            XCTAssertEqual(error as? DotCheckpointStore.Failure, .invalidBundleIntegrity)
        }
    }

    func testCloudSyncAuthorizationGateAndConflictBranching() async throws {
        let dotId = "dot-sync"
        let adapter = MockLiveAdapter(dotId: dotId, initial: makeSnapshot(dotId: dotId, name: "Local Dot"))
        let service = DotCheckpointService(store: store, adapter: adapter)
        let localCp = try service.createCheckpoint(dotId: dotId, kind: .manual, label: "Local v1")

        let transport = MockCloudTransport()
        let syncEngine = DotCheckpointCloudSync()

        // 1. Default unauthorized state must block upload without uploading local data
        let unauthorizedSummary = try await syncEngine.sync(dotId: dotId, store: store, transport: transport, allowCloudNetwork: true)
        XCTAssertTrue(unauthorizedSummary.skippedUploadBecauseUnauthorized)
        XCTAssertEqual(unauthorizedSummary.uploadedCount, 0)
        XCTAssertTrue(transport.uploadedBatches.isEmpty)

        // 2. Authorize cloud backup and simulate a divergent remote checkpoint + remote tombstone
        try store.setCloudBackupAuthorized(true, for: dotId)
        let remoteManifest = DotCheckpointManifest(
            id: UUID(),
            dotId: dotId,
            parentId: nil,
            branchId: UUID(),
            branchName: "Remote",
            version: 2,
            schemaVersion: DotStateSnapshot.currentSchemaVersion,
            kind: .manual,
            label: "Remote Divergent",
            note: "Other device",
            createdAt: Date(),
            stateHash: "remote-hash",
            blobHashes: [:],
            deltaFromParent: nil,
            dependencyManifest: makeDeps(),
            isCloudBackedUp: true,
            cloudSyncedAt: Date(),
            forkedFromDotId: nil,
            forkedFromCheckpointId: nil
        )
        let remoteSnap = makeSnapshot(dotId: dotId, name: "Remote Dot")
        let digest = try DotCheckpointExportBundle.computeDigest(manifest: remoteManifest, snapshot: remoteSnap)
        let remoteBundle = DotCheckpointExportBundle(
            formatVersion: 1,
            exportedAt: Date(),
            manifest: remoteManifest,
            snapshot: remoteSnap,
            bundleDigest: digest
        )
        transport.remoteBundles = [remoteBundle]
        transport.remoteTombstones = ["remote-deleted-mem-1"]

        let summary = try await syncEngine.sync(dotId: dotId, store: store, transport: transport, allowCloudNetwork: true)
        XCTAssertEqual(summary.uploadedCount, 1)
        XCTAssertEqual(summary.downloadedCount, 1)
        XCTAssertEqual(summary.divergedBranchCount, 1, "Divergent remote history must create a conflict branch instead of overwriting local")
        XCTAssertEqual(transport.uploadedBatches.first?.first?.manifest.id, localCp.id)

        let branches = try store.listBranches(dotId: dotId)
        XCTAssertGreaterThanOrEqual(branches.count, 2)
        let ledger = try store.loadLedger(dotId: dotId)
        XCTAssertTrue(ledger.permanentTombstones.contains("remote-deleted-mem-1"))

        try store.deleteCheckpoint(dotId: dotId, checkpointId: remoteManifest.id)
        let repeated = try await syncEngine.sync(dotId: dotId, store: store, transport: transport, allowCloudNetwork: true)
        XCTAssertEqual(repeated.downloadedCount, 0)
        XCTAssertEqual(try store.listManifests(dotId: dotId).map(\.id), [localCp.id])
        XCTAssertTrue(try store.loadLedger(dotId: dotId).permanentTombstones.contains("remote-deleted-mem-1"))
    }

    func testTimeMachineTwelveSnapshotsNeverCollapseAndRender3DStack() throws {
        let dotId = "dot-tm-12"
        let now = Date()
        let eras: [(offsetSec: TimeInterval, char: BotProfile.Character, tint: BotProfile.Tint, tone: String, sig: String, kind: DotCheckpointKind, label: String, mem: String, goal: String)] = [
            (-86400 * 35, .cloud,  .pearl, "calm",     "Quiet Observer",      .milestone,   "First Awakening",            "Met the user and learned their design taste.",              "Learn daily rhythms"),
            (-86400 * 24, .sprout, .lime,  "curious",  "Curious Seed",        .automatic,   "Evening Reflection",         "Explored Swift concurrency and Core Animation math.",        "Study graphics"),
            (-86400 * 16, .muse,   .sky,   "precise",  "Systems Architect",   .preUpdate,   "Before Architecture Shift",  "Mapped out modular Feature-First iOS architecture.",         "Refactor iOS repo"),
            (-86400 * 11, .muse,   .sky,   "precise",  "Systems Architect",   .manual,      "Post-Refactor Baseline",     "Verified zero regressions across iPhone, iPad, and Watch.",  "Ship clean modules"),
            (-86400 * 7,  .echo,   .rose,  "warm",     "Editorial Partner",   .preDreaming, "Before Dreaming Synthesis",  "Built Dot Journal with local-first encrypted FTS5 search.",  "Deepen memory graph"),
            (-86400 * 4,  .orbit,  .rose,  "playful",  "Creative Explorer",   .milestone,   "Journal v1 Shipped",         "Synthesized cross-day reflections into Knowledge Garden.",   "Design Time Machine"),
            (-86400 * 2,  .inky,   .sky,   "curious",  "Spatial Designer",    .automatic,   "Morning Study Session",      "Studied macOS Time Machine 3D perspective projection.",      "Craft 3D depth tunnel"),
            (-86400 * 1,  .bloom,  .coral, "warm",     "Tactile Artisan",     .preUpdate,   "Before Haptics Tuning",      "Tuned Core Haptics crown detents and magnetic latch curves.","Refine tactile feel"),
            (-3600 * 6,   .sunny,  .gold,  "warm",     "Radiant Companion",   .manual,      "Localization Overhaul",      "Migrated all 12 modular String Catalogs for 13 locales.",    "Verify global l10n"),
            (-3600 * 2,   .sunny,  .gold,  "warm",     "Radiant Companion",   .manual,      "Pre-Release Check",          "Verified RTL layout mirroring and structured API errors.",   "Polish Time Machine"),
            (-600,        .cloud,  .pearl, "calm",     "Balanced Guide",      .manual,      "Snapshot Identical A",       "All 12 checkpoints preserved as independent 3D cards.",      "Ship Time Machine"),
            (-60,         .cloud,  .pearl, "calm",     "Balanced Guide",      .manual,      "Snapshot Identical B",       "All 12 checkpoints preserved as independent 3D cards.",      "Ship Time Machine"),
        ]

        var firstSnap = makeSnapshot(dotId: dotId, name: "Dot", tone: eras[0].tone)
        let adapter = MockLiveAdapter(dotId: dotId, initial: firstSnap)
        let service = DotCheckpointService(store: store, adapter: adapter)

        var deps = makeDeps()
        deps.modelRoute = "On-Device"
        for (i, era) in eras.enumerated() {
            var s = makeSnapshot(
                dotId: dotId,
                name: "Dot",
                tone: era.tone,
                memories: [DotMemoryRecordSnapshot(id: "m-\(i)", kind: "fact", text: era.mem, revision: 1, recordedAt: now.addingTimeInterval(era.offsetSec))],
                skills: ["Journal", "Memory", "Research"],
                primaryGoal: era.goal
            )
            s.personalityDNA.signature = era.sig
            s.avatarConfiguration = DotAvatarConfigurationSnapshot(characterRaw: era.char.rawValue, tintRaw: era.tint.rawValue)
            adapter.states[dotId] = s
            _ = try store.saveCheckpoint(
                dotId: dotId,
                snapshot: s,
                kind: era.kind,
                label: era.label,
                dependencyManifest: deps,
                createdAt: now.addingTimeInterval(era.offsetSec)
            )
        }

        let vm = DotCheckpointsViewModel(dotId: dotId, dotName: "Dot", service: service)
        vm.reload(preservingFocus: false)

        // CRITICAL REQUIREMENT: Even when v11 & v12 have identical stateHash, ALL 12 checkpoints MUST remain independent cards!
        XCTAssertEqual(vm.manifests.count, 12)
        XCTAssertEqual(vm.items.count, 12, "Storage deduplication must NEVER collapse visual Time Machine cards")
        XCTAssertEqual(vm.items.first?.manifest.version, 12)
        XCTAssertEqual(vm.items.last?.manifest.version, 1)

        // Verify optical camera Circle of Confusion & Z-axis navigation physics + rubber-band boundary clamping
        let camera = TimeMachineCamera()
        XCTAssertEqual(camera.circleOfConfusionPoints(forDepth: 0.0), 0.0, accuracy: 0.001)
        XCTAssertGreaterThan(camera.circleOfConfusionPoints(forDepth: 1.0), 2.0)
        XCTAssertGreaterThan(camera.circleOfConfusionPoints(forDepth: 4.0), camera.circleOfConfusionPoints(forDepth: 1.0))
        XCTAssertGreaterThan(camera.circleOfConfusionPoints(forDepth: -0.4), 2.0)

        let nav = TimeMachineNavigationState()
        nav.configure(count: vm.items.count, focusIndex: 0)
        XCTAssertEqual(nav.selectedIndex, 0)
        nav.beginInteractiveDrag()
        nav.updateInteractiveProgress(rawProgress: 4.0, instantaneousVelocity: 3.5)
        XCTAssertEqual(nav.selectedIndex, 4)
        nav.updateInteractiveProgress(rawProgress: -2.0, instantaneousVelocity: -3.5)
        XCTAssertGreaterThan(nav.continuousProgress, -0.45, "Overscroll past Present must rubber-band smoothly")
        nav.setImmediate(progress: 0)

        // Render real screenshots using the active Simulator windowScene and attach to xcresult + tmp!
        let outDir = FileManager.default.temporaryDirectory.appending(path: "TimeMachineRenders", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        func captureShot(_ view: some View, size: CGSize, style: UIUserInterfaceStyle, name: String) {
            let host = UIHostingController(rootView: view)
            host.overrideUserInterfaceStyle = style
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            let window: UIWindow
            if let scene {
                window = UIWindow(windowScene: scene)
                window.frame = CGRect(origin: .zero, size: size)
            } else {
                window = UIWindow(frame: CGRect(origin: .zero, size: size))
            }
            window.overrideUserInterfaceStyle = style
            window.rootViewController = host
            window.isHidden = false
            host.view.frame = window.bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()

            let renderer = UIGraphicsImageRenderer(size: size)
            let image = renderer.image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            if let png = image.pngData() {
                try? png.write(to: outDir.appending(path: "\(name).png"))
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            window.isHidden = true
            window.rootViewController = nil
        }

        vm.navigation.setImmediate(progress: 0)
        captureShot(DotCheckpointsRootView(model: vm, onClose: {}), size: CGSize(width: 393, height: 852), style: .dark, name: "tm-12-iphone-dark")
        captureShot(DotCheckpointsRootView(model: vm, onClose: {}), size: CGSize(width: 393, height: 852), style: .light, name: "tm-12-iphone-light")
        vm.navigation.setImmediate(progress: 4.0)
        captureShot(DotCheckpointsRootView(model: vm, onClose: {}), size: CGSize(width: 393, height: 852), style: .dark, name: "tm-12-iphone-midtravel")
        vm.navigation.setImmediate(progress: 0)
        captureShot(DotCheckpointsRootView(model: vm, onClose: {}), size: CGSize(width: 1024, height: 768), style: .dark, name: "tm-12-ipad-dark")
    }
}
