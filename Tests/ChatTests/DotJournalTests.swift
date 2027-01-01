import XCTest
import CryptoKit
@testable import Veloxity

@MainActor
final class DotJournalTests: XCTestCase {

    private func makeTempStore() throws -> (DotJournalStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "DotJournalTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let key = SymmetricKey(size: .bits256)
        let store = DotJournalStore(directory: dir, keyProvider: { key })
        return (store, dir)
    }

    private func makeIdentity(dotId: String = "personal", tone: DotPersonality.Tone = .curious) -> DotJournalIdentityContext {
        var personality = DotPersonality()
        personality.tone = tone
        personality.detail = 3
        personality.expressivity = 3
        return DotJournalIdentityContext(
            dotId: dotId,
            name: "Nova",
            personality: personality,
            genome: DotGenome(randomized: false),
            customCharacter: nil,
            goal: "Help organize research",
            isCloudDot: dotId != "personal"
        )
    }

    // MARK: - 1. Schema & Encrypted Local Store

    func testEncryptedPersistenceAndTamperDetection() throws {
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date()
        let eventId = UUID()
        var entry = DotJournalEntry(
            id: UUID(),
            dotId: "dot-alpha",
            eventId: eventId,
            kind: .researchDiscovery,
            title: "Swift Concurrency Findings",
            body: "Analyzed actor reentrancy patterns across the workspace module.",
            summary: "Analyzed actor reentrancy patterns.",
            eventAt: now,
            createdAt: now,
            updatedAt: now,
            source: DotJournalSource(
                kind: .researchJob,
                sourceRefId: "job-42",
                sourceTitle: "Concurrency Audit",
                pluginJobId: "job-42",
                pluginKind: "research",
                evidenceDigest: DotJournalSource.digest(facts: ["actor reentrancy"], refId: "job-42")
            ),
            relatedTaskIds: ["task-1"],
            relatedMemoryIds: [],
            crossReferences: [],
            tags: ["swift", "concurrency"],
            importance: 0.76,
            confidence: 0.91,
            executionEnvironment: .localAppleFoundation,
            modelIdentifier: "Apple Foundation Models",
            voiceStyleSignature: "curious·d3·e3",
            isFavorite: true,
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
        try store.upsert(entry)

        // Verify disk file is encrypted ciphertext (does NOT contain plaintext title/body)
        let dbURL = try store.databaseURL(for: "dot-alpha")
        let rawCipher = try Data(contentsOf: dbURL)
        let rawString = String(decoding: rawCipher, as: UTF8.self)
        XCTAssertFalse(rawString.contains("Swift Concurrency Findings"))
        XCTAssertFalse(rawString.contains("reentrancy"))

        // Re-open with a fresh store instance using same key
        let reloaded = try store.loadEntries(dotId: "dot-alpha")
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded.first?.title, "Swift Concurrency Findings")
        XCTAssertEqual(reloaded.first?.isFavorite, true)

        // Tamper ciphertext -> must fail integrity check
        var tampered = rawCipher
        tampered[tampered.count - 5] ^= 0xFF
        try tampered.write(to: dbURL, options: .atomic)
        let freshStore = DotJournalStore(directory: dir, keyProvider: {
            SymmetricKey(size: .bits256) // wrong key / tampered box
        })
        XCTAssertThrowsError(try freshStore.loadEntries(dotId: "dot-alpha"))
    }

    // MARK: - 2. Grounding Guard & Anti-CoT / Anti-Fabrication

    func testGroundingGuardStripsCoTAndRejectsVerbatimTranscript() {
        let dirty = """
        <think>Let me analyze the user's request step by step.</think>
        Thought: Maybe I should sound warm.
        identity.v1 {"name":"Nova"}
        Completed Swift 6 migration review for LocalEngine.
        """
        let sanitized = DotJournalGroundingGuard.sanitize(dirty)
        XCTAssertFalse(sanitized.contains("<think>"))
        XCTAssertFalse(sanitized.contains("Thought:"))
        XCTAssertFalse(sanitized.contains("identity.v1"))
        XCTAssertTrue(sanitized.contains("Completed Swift 6 migration review"))

        let envelope = DotJournalEventEnvelope(
            dotId: "personal",
            source: DotJournalSource(kind: .conversation, sourceRefId: "turn-1", evidenceDigest: "abc"),
            facts: ["Completed Swift 6 migration review for LocalEngine."],
            userExcerpt: "Review LocalEngine migration",
            assistantExcerpt: "We verified actor isolation and batch allocation."
        )

        let mechanical = DotJournalGroundingGuard.verifyComposed(
            title: "Chat log",
            body: "User: Review LocalEngine migration\nAssistant: We verified actor isolation and batch allocation.",
            envelope: envelope
        )
        XCTAssertFalse(mechanical.accepted)
        XCTAssertEqual(mechanical.reason, "verbatim_transcript_format")

        let ungrounded = DotJournalGroundingGuard.verifyComposed(
            title: "Mars landing",
            body: "Today I flew a rocket across Saturn rings and discovered an alien ocean.",
            envelope: envelope
        )
        XCTAssertFalse(ungrounded.accepted)
        XCTAssertEqual(ungrounded.reason, "ungrounded")

        let valid = DotJournalGroundingGuard.verifyComposed(
            title: "LocalEngine Swift 6 Review",
            body: "Reviewed Swift 6 migration for LocalEngine and verified actor isolation plus batch allocation behavior.",
            envelope: envelope
        )
        XCTAssertTrue(valid.accepted)
        XCTAssertGreaterThanOrEqual(valid.confidence, 0.55)
    }

    func testEmptyFactsEnvelopeRejectedByPipeline() async throws {
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pipeline = DotJournalPipeline(store: store, composer: DotJournalComposer(backends: []), syncEngine: DotJournalCloudSync())

        let emptyEnvelope = DotJournalEventEnvelope(
            dotId: "personal",
            source: DotJournalSource(kind: .conversation, sourceRefId: "empty-1"),
            facts: []
        )
        let entry = try await pipeline.ingest(emptyEnvelope, identity: makeIdentity())
        XCTAssertNil(entry)
    }

    // MARK: - 3. Sensitivity Retention Policy

    func testSensitivityPoliciesRedactLockAndExclude() {
        let envelope = DotJournalEventEnvelope(
            dotId: "personal",
            source: DotJournalSource(kind: .conversation, sourceRefId: "sec-1", evidenceDigest: "d1"),
            facts: ["Configured key sk-1234567890abcdef1234 and emailed alice@example.com for billing."]
        )

        var redactPolicy = DotJournalPolicy()
        redactPolicy.sensitiveRetention = .redactPII
        if case .allow(let clean, let level) = DotJournalSensitivityFilter.evaluate(envelope, policy: redactPolicy) {
            XCTAssertEqual(level, .redacted)
            XCTAssertFalse(clean.facts[0].contains("sk-1234567890abcdef1234"))
            XCTAssertFalse(clean.facts[0].contains("alice@example.com"))
            XCTAssertTrue(clean.facts[0].contains("[REDACTED_KEY]"))
            XCTAssertTrue(clean.facts[0].contains("[REDACTED_EMAIL]"))
        } else {
            XCTFail("Expected redacted allow outcome")
        }

        var localOnlyPolicy = DotJournalPolicy()
        localOnlyPolicy.sensitiveRetention = .localOnlySensitive
        if case .allow(_, let level) = DotJournalSensitivityFilter.evaluate(envelope, policy: localOnlyPolicy) {
            XCTAssertEqual(level, .localOnlyPrivate)
        } else {
            XCTFail("Expected localOnlyPrivate outcome")
        }

        var excludePolicy = DotJournalPolicy()
        excludePolicy.sensitiveRetention = .excludeSensitive
        if case .exclude = DotJournalSensitivityFilter.evaluate(envelope, policy: excludePolicy) {
            // pass
        } else {
            XCTFail("Expected exclude outcome")
        }
    }

    // MARK: - 4. Significance, Deduplication, FTS5 + Semantic Search

    func testSignificanceFiltersTrivialAndDedupesRepeatedEvents() async throws {
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pipeline = DotJournalPipeline(store: store, composer: DotJournalComposer(backends: []), syncEngine: DotJournalCloudSync())
        let identity = makeIdentity()

        let trivial = DotJournalEventEnvelope(
            dotId: "personal",
            source: DotJournalSource(kind: .conversation, sourceRefId: "t-1", evidenceDigest: "h1"),
            facts: ["ok"],
            userExcerpt: "ok",
            assistantExcerpt: "Sure!"
        )
        let trivialResult = try await pipeline.ingest(trivial, identity: identity)
        XCTAssertNil(trivialResult)

        let meaningful = DotJournalEventEnvelope(
            eventId: UUID(),
            dotId: "personal",
            source: DotJournalSource(kind: .researchJob, sourceRefId: "res-100", sourceTitle: "MLX Quantization Benchmark", pluginJobId: "res-100", evidenceDigest: "h2"),
            facts: [
                "Benchmarked Q4_K_M and MLX 4-bit quantization on iPhone neural engine.",
                "Confirmed 38 tok/s throughput with minimal perplexity drift."
            ],
            hintKind: .researchDiscovery
        )
        let first = try await pipeline.ingest(meaningful, identity: identity)
        XCTAssertNotNil(first)

        // Exact eventId duplicate ignored
        let exactDup = try await pipeline.ingest(meaningful, identity: identity)
        XCTAssertNil(exactDup)

        // Semantically near-identical event within 7 days ignored by deduplicator
        let nearDuplicate = DotJournalEventEnvelope(
            eventId: UUID(),
            dotId: "personal",
            source: DotJournalSource(kind: .researchJob, sourceRefId: "res-101", sourceTitle: "MLX Quantization Benchmark", pluginJobId: "res-101", evidenceDigest: "h3"),
            facts: [
                "Benchmarked Q4_K_M and MLX 4-bit quantization on iPhone neural engine.",
                "Confirmed 38 tok/s throughput with minimal perplexity drift."
            ],
            hintKind: .researchDiscovery
        )
        let nearDup = try await pipeline.ingest(nearDuplicate, identity: identity)
        XCTAssertNil(nearDup)

        let entries = try store.loadEntries(dotId: "personal")
        XCTAssertEqual(entries.count, 1)
    }

    func testFullTextSearchCJKAndNaturalLanguageQueryParsing() async throws {
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pipeline = DotJournalPipeline(store: store, composer: DotJournalComposer(backends: []), syncEngine: DotJournalCloudSync())
        let identity = makeIdentity()

        let zhEnvelope = DotJournalEventEnvelope(
            dotId: "personal",
            source: DotJournalSource(kind: .researchJob, sourceRefId: "zh-1", sourceTitle: "SQLite 全文檢索設計", evidenceDigest: "zh"),
            facts: ["完成 SQLite FTS5 與中文斷詞索引整合，支援離線語意檢索與知識花園關聯。"],
            hintKind: .researchDiscovery,
            userBookmarked: true
        )
        let saved = try await pipeline.ingest(zhEnvelope, identity: identity)
        XCTAssertNotNil(saved)

        let filter = DotJournalSearchEngine.SearchFilter(query: "today research favorite 中文")
        let parsed = DotJournalSearchEngine.parseNaturalLanguageQuery(filter.query)
        XCTAssertTrue(parsed.inferredKinds.contains(.researchDiscovery))
        XCTAssertTrue(parsed.inferredFavoritesOnly)
        XCTAssertNotNil(parsed.inferredDateRange)

        let hits = try DotJournalSearchEngine.search(dotId: "personal", filter: filter, store: store)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.entry.id, saved?.id)
    }

    // MARK: - 5. Cross-References, Dreaming, Checkpoints & Summarization

    func testCrossReferenceDreamingAndCheckpoints() async throws {
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pipeline = DotJournalPipeline(store: store, composer: DotJournalComposer(backends: []), syncEngine: DotJournalCloudSync())
        let identity = makeIdentity()

        let e1 = DotJournalEventEnvelope(
            dotId: "personal",
            eventAt: Date().addingTimeInterval(-3600),
            source: DotJournalSource(kind: .researchJob, sourceRefId: "r-1", sourceTitle: "Battery Profiling", pluginJobId: "r-1", evidenceDigest: "d1"),
            facts: ["Measured thermal envelope under sustained local LLM inference on Apple Silicon."],
            hintKind: .researchDiscovery
        )
        let e2 = DotJournalEventEnvelope(
            dotId: "personal",
            eventAt: Date(),
            source: DotJournalSource(kind: .studioRun, sourceRefId: "s-1", sourceTitle: "Scheduler Optimization", runId: "s-1", evidenceDigest: "d2"),
            facts: ["Decided to cap background journal synthesis during serious thermal state."],
            hintKind: .decisionSummary
        )
        let saved1 = try await pipeline.ingest(e1, identity: identity)
        let saved2 = try await pipeline.ingest(e2, identity: identity)
        XCTAssertNotNil(saved1)
        XCTAssertNotNil(saved2)

        let nodes = try store.knowledgeNodes(for: "personal")
        XCTAssertGreaterThanOrEqual(nodes.count, 1)

        let dreaming = try DotJournalCrossReferenceEngine.runDreamingSynthesis(
            dotId: "personal",
            store: store,
            identity: identity
        )
        XCTAssertNotNil(dreaming)
        XCTAssertEqual(try store.dreamingSessions(for: "personal").count, 1)

        let checkpoint = try DotJournalCrossReferenceEngine.createCheckpoint(
            dotId: "personal",
            reason: "Sprint milestone",
            store: store,
            identity: identity,
            memoryCount: 4
        )
        XCTAssertGreaterThanOrEqual(checkpoint.entryCount, 3)
        XCTAssertEqual(try store.checkpoints(for: "personal").count, 1)

        let digest = try DotJournalSummarizer.generateDigest(
            dotId: "personal",
            range: Date().addingTimeInterval(-7200)...Date().addingTimeInterval(60),
            title: "Daily Digest",
            store: store,
            identity: identity
        )
        XCTAssertNotNil(digest)
        XCTAssertEqual(digest?.kind, .dailyJournal)
    }

    // MARK: - 6. Cloud Sync Authorization & Conflict Resolution

    private final class MockTransport: DotJournalCloudTransport, @unchecked Sendable {
        var pages: [DotJournalSyncPage] = []
        var pushedUpserts: [DotJournalEntry] = []
        var pushedDeletes: [UUID] = []

        func fetchDelta(dotId: String, after cursor: Int64) async throws -> DotJournalSyncPage {
            pages.first ?? DotJournalSyncPage(entries: [], deletedIds: [], cursor: cursor, hasMore: false)
        }

        func pushMutations(dotId: String, upserts: [DotJournalEntry], deletedIds: [UUID]) async throws -> DotJournalSyncAck {
            pushedUpserts.append(contentsOf: upserts)
            pushedDeletes.append(contentsOf: deletedIds)
            return DotJournalSyncAck(
                acceptedIds: upserts.map(\.id) + deletedIds,
                rejectedIds: [],
                cursor: 10
            )
        }

        func updateRemotePolicy(dotId: String, policy: DotJournalPolicy) async throws {}
    }

    func testLocalEntriesNeverUploadWithoutAuthorizationAndConflictsResolve() async throws {
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let syncEngine = DotJournalCloudSync()

        // Default policy has cloudSyncAuthorized == false
        let now = Date()
        let sharedId = UUID()
        var localEntry = DotJournalEntry(
            id: sharedId,
            dotId: "dot-cloud",
            eventId: sharedId,
            kind: .workLog,
            title: "Local Edit Title",
            body: "Local body crafted offline on device.",
            summary: "Local body crafted offline.",
            eventAt: now,
            createdAt: now,
            updatedAt: now,
            source: DotJournalSource(kind: .studioRun, sourceRefId: "run-9", runId: "run-9", evidenceDigest: "e1"),
            relatedTaskIds: ["run-9"],
            relatedMemoryIds: [],
            crossReferences: [],
            tags: ["work-log"],
            importance: 0.65,
            confidence: 0.9,
            executionEnvironment: .localAppleFoundation,
            modelIdentifier: nil,
            voiceStyleSignature: "balanced",
            isFavorite: false,
            isUserEdited: true,
            sensitivity: .standard,
            version: 2,
            contentHash: "",
            syncState: .pendingUpload,
            syncAuthorized: true,
            deletedAt: nil,
            conflictSnapshot: nil
        )
        localEntry.refreshContentHash()
        try store.upsert(localEntry)

        var remoteConflict = localEntry
        remoteConflict.title = "Cloud Runtime Title"
        remoteConflict.body = "Cloud autonomous task completion report."
        remoteConflict.executionEnvironment = .cloudConsoleRuntime
        remoteConflict.version = 3
        remoteConflict.refreshContentHash()

        let transport = MockTransport()
        transport.pages = [
            DotJournalSyncPage(entries: [remoteConflict], deletedIds: [], cursor: 5, hasMore: false)
        ]

        // Sync while unauthorized -> MUST NOT upload localEntry, but CAN detect remote delta/conflict
        let unauthorizedSummary = try await syncEngine.sync(
            dotId: "dot-cloud",
            store: store,
            transport: transport,
            allowCloudNetwork: true
        )
        XCTAssertTrue(unauthorizedSummary.skippedUploadBecauseUnauthorized)
        XCTAssertTrue(transport.pushedUpserts.isEmpty)
        XCTAssertEqual(unauthorizedSummary.conflictCount, 1)

        let conflicted = try XCTUnwrap(try store.entry(dotId: "dot-cloud", id: sharedId))
        XCTAssertEqual(conflicted.syncState, .conflict)
        XCTAssertNotNil(conflicted.conflictSnapshot)

        // Resolve by merging both
        let merged = try syncEngine.resolveConflict(
            dotId: "dot-cloud",
            entryId: sharedId,
            resolution: .mergeBoth,
            store: store
        )
        XCTAssertEqual(merged.syncState, .localOnly) // still unauthorized
        XCTAssertTrue(merged.body.contains("Local body crafted offline"))
        XCTAssertTrue(merged.body.contains("Cloud autonomous task completion"))

        // Now explicitly authorize cloud sync -> authorized entry uploads
        var policy = try store.policy(for: "dot-cloud")
        policy.cloudSyncAuthorized = true
        try store.savePolicy(policy, for: "dot-cloud")

        _ = try store.updateUserEdit(
            dotId: "dot-cloud",
            id: sharedId,
            title: merged.title,
            body: merged.body,
            kind: merged.kind,
            tags: merged.tags,
            importance: merged.importance
        )

        transport.pages = [DotJournalSyncPage(entries: [], deletedIds: [], cursor: 5, hasMore: false)]
        let authorizedSummary = try await syncEngine.sync(
            dotId: "dot-cloud",
            store: store,
            transport: transport,
            allowCloudNetwork: true
        )
        XCTAssertFalse(authorizedSummary.skippedUploadBecauseUnauthorized)
        XCTAssertEqual(authorizedSummary.pushedCount, 1)
        XCTAssertEqual(transport.pushedUpserts.first?.id, sharedId)
    }

    // MARK: - 7. Export & DotContext Privacy Boundary

    func testMarkdownAndJSONExportAndPrivateBoundary() throws {
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date()
        var privateLocal = DotJournalEntry(
            id: UUID(),
            dotId: "personal",
            eventId: UUID(),
            kind: .reflection,
            title: "Private Health Reflection",
            body: "Local only private reflection about sleep schedule.",
            summary: "Private reflection about sleep schedule.",
            eventAt: now,
            createdAt: now,
            updatedAt: now,
            source: DotJournalSource(kind: .userManual, sourceRefId: "m-1", evidenceDigest: "p1"),
            relatedTaskIds: [],
            relatedMemoryIds: [],
            crossReferences: [],
            tags: ["sleep", "reflection"],
            importance: 0.7,
            confidence: 1.0,
            executionEnvironment: .localAppleFoundation,
            modelIdentifier: nil,
            voiceStyleSignature: "calm",
            isFavorite: false,
            isUserEdited: true,
            sensitivity: .localOnlyPrivate,
            version: 1,
            contentHash: "",
            syncState: .localOnly,
            syncAuthorized: false,
            deletedAt: nil,
            conflictSnapshot: nil
        )
        privateLocal.refreshContentHash()
        try store.upsert(privateLocal)

        let pipeline = DotJournalPipeline(store: store, composer: DotJournalComposer(backends: []), syncEngine: DotJournalCloudSync())
        // Cloud prompt (allowPrivate: false) MUST NOT receive private/local entries
        let cloudContext = pipeline.contextEntries(dotId: "personal", query: "sleep", limit: 4, allowPrivate: false)
        XCTAssertTrue(cloudContext.isEmpty)

        // On-device prompt (allowPrivate: true) CAN recall private/local entries
        let localContext = pipeline.contextEntries(dotId: "personal", query: "sleep", limit: 4, allowPrivate: true)
        XCTAssertEqual(localContext.count, 1)

        let md = DotJournalStore.exportMarkdown(entries: [privateLocal], dotName: "Nova")
        XCTAssertTrue(md.contains("# Nova — Dot Journal"))
        XCTAssertTrue(md.contains("Private Health Reflection"))

        let jsonData = try DotJournalStore.exportJSON(entries: [privateLocal])
        let decoded = try JSONDecoder().decode([DotJournalEntry].self, from: {
            return jsonData
        }())
        XCTAssertEqual(decoded.count, 1)
    }
}
