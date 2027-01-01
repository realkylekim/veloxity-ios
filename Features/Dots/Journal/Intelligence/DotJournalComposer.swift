import Foundation
import CryptoKit
import os

// MARK: - On-Device & Compatible Model Backends

protocol DotJournalModelBackend: Sendable {
    var environment: DotJournalEnvironment { get }
    var modelIdentifier: String? { get }
    var isAvailable: Bool { get }
    func compose(prompt: String, instruction: String) async throws -> String
}

struct AppleFoundationJournalBackend: DotJournalModelBackend {
    let environment: DotJournalEnvironment = .localAppleFoundation
    var modelIdentifier: String? { "Apple Foundation Models" }
    var isAvailable: Bool { AppleModel.available }

    func compose(prompt: String, instruction: String) async throws -> String {
        try await AppleModel.generate(
            instruction: instruction,
            history: [],
            prompt: prompt,
            images: [],
            mode: "chat",
            update: { _ in }
        )
    }
}

struct LlamaCppJournalBackend: DotJournalModelBackend {
    let environment: DotJournalEnvironment = .localLlamaCpp
    var modelIdentifier: String? { LocalModel.selected?.name }
    var isAvailable: Bool {
        LocalModel.enabled && LocalModel.selected != nil && ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.critical.rawValue
    }

    func compose(prompt: String, instruction: String) async throws -> String {
        guard let model = LocalModel.selected else {
            throw LocalFailure("Choose an installed model in Local Model Hub.")
        }
        return try await LocalEngine.shared.generate(
            url: model.url,
            instruction: instruction,
            history: [],
            prompt: prompt,
            limit: 384,
            thinking: false,
            update: { _ in }
        ).0
    }
}

struct CompatibleLocalProviderBackend: DotJournalModelBackend {
    var environment: DotJournalEnvironment {
        .localCustomProvider
    }
    var modelIdentifier: String? { CustomProvider.label }
    var isAvailable: Bool { CustomProvider.active }

    func compose(prompt: String, instruction: String) async throws -> String {
        let input = CustomProvider.Prompt(
            instruction: instruction,
            history: [],
            text: prompt,
            images: [],
            mode: "memory",
            effort: "medium",
            holds: [.memories]
        )
        return try await CustomProvider.routed { provider in
            try await provider.complete(input, update: { _ in })
        }
    }
}

/// Deterministic zero-hallucination prose composer styled after Dot's personality & genome.
/// Used both as a direct local composer and as the guaranteed grounding fallback.
enum GroundedLocalProseComposer {
    struct Output: Sendable {
        let title: String
        let summary: String
        let body: String
    }

    static func compose(
        envelope: DotJournalEventEnvelope,
        kind: DotJournalEntryKind,
        identity: DotJournalIdentityContext
    ) -> Output {
        let cleanFacts = envelope.facts
            .map { DotJournalGroundingGuard.sanitize($0) }
            .filter { !$0.isEmpty }
        let userLine = envelope.userExcerpt.map(DotJournalGroundingGuard.sanitize)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let answerLine = envelope.assistantExcerpt.map(DotJournalGroundingGuard.sanitize)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let aiLocale = Locale(identifier: AppLocalePreferences.shared.effectiveAIConversationLanguage)

        let headlineSource = envelope.source.sourceTitle
            ?? cleanFacts.first
            ?? userLine
            ?? answerLine
            ?? kind.title
        let title = conciseTitle(from: headlineSource, kind: kind)

        let opening = styledOpening(identity: identity, kind: kind, locale: aiLocale)
        var paragraphs = [String]()
        if !opening.isEmpty { paragraphs.append(opening) }

        if !cleanFacts.isEmpty {
            let bulletText = cleanFacts.prefix(5).map { "• " + $0 }.joined(separator: "\n")
            paragraphs.append(bulletText)
        } else {
            if let userLine, !userLine.isEmpty {
                paragraphs.append(L10n.format("dots.journal.prose.context_explored", table: .dots, locale: aiLocale, String(userLine.prefix(240))))
            }
            if let answerLine, !answerLine.isEmpty {
                paragraphs.append(L10n.format("dots.journal.prose.outcome_noted", table: .dots, locale: aiLocale, String(answerLine.prefix(360))))
            }
        }

        if let closing = styledClosing(identity: identity, envelope: envelope, locale: aiLocale) {
            paragraphs.append(closing)
        }

        let body = paragraphs.joined(separator: "\n\n")
        let summarySource = cleanFacts.first ?? answerLine ?? userLine ?? title
        let summary = String(summarySource.prefix(180))
        return Output(title: title, summary: summary, body: body)
    }

    private static func conciseTitle(from raw: String, kind: DotJournalEntryKind) -> String {
        let firstSentence = raw
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { ".!?。！？".contains($0) })
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmed = firstSentence.isEmpty ? kind.title : firstSentence
        if trimmed.count <= 68 { return trimmed }
        return String(trimmed.prefix(67)) + "…"
    }

    private static func styledOpening(identity: DotJournalIdentityContext, kind: DotJournalEntryKind, locale: Locale) -> String {
        let key: String
        switch identity.personality.tone {
        case .calm: key = "dots.journal.opening.calm"
        case .warm: key = "dots.journal.opening.warm"
        case .playful: key = "dots.journal.opening.playful"
        case .curious: key = "dots.journal.opening.curious"
        case .precise: key = "dots.journal.opening.precise"
        case .direct: key = "dots.journal.opening.direct"
        case .balanced: key = "dots.journal.opening.balanced"
        }
        return L10n.format(key, table: .dots, locale: locale, kind.title)
    }

    private static func styledClosing(identity: DotJournalIdentityContext, envelope: DotJournalEventEnvelope, locale: Locale) -> String? {
        guard identity.personality.detail >= 2 else { return nil }
        if !envelope.taskIds.isEmpty {
            return L10n.format("dots.journal.closing.linked_tasks", table: .dots, locale: locale, envelope.taskIds.count)
        }
        if envelope.userBookmarked {
            return L10n.string("dots.journal.closing.bookmarked", table: .dots, locale: locale)
        }
        return nil
    }
}

// MARK: - Journal Composer

final class DotJournalComposer: @unchecked Sendable {
    struct ComposedDraft: Sendable {
        let title: String
        let summary: String
        let body: String
        let confidence: Double
        let environment: DotJournalEnvironment
        let modelIdentifier: String?
    }

    private let backends: [any DotJournalModelBackend]

    init(backends: [any DotJournalModelBackend]? = nil) {
        self.backends = backends ?? [
            AppleFoundationJournalBackend(),
            CompatibleLocalProviderBackend(),
            LlamaCppJournalBackend()
        ]
    }

    func compose(
        envelope: DotJournalEventEnvelope,
        kind: DotJournalEntryKind,
        identity: DotJournalIdentityContext
    ) async -> ComposedDraft {
        let instruction = buildSystemInstruction(identity: identity, kind: kind)
        let prompt = buildPrompt(envelope: envelope, kind: kind)

        for backend in backends where backend.isAvailable {
            do {
                let raw = try await backend.compose(prompt: prompt, instruction: instruction)
                if let parsed = parseAndVerify(
                    raw: raw,
                    envelope: envelope,
                    kind: kind,
                    environment: backend.environment,
                    modelIdentifier: backend.modelIdentifier
                ) {
                    return parsed
                }
            } catch {
                continue
            }
        }

        let fallback = GroundedLocalProseComposer.compose(envelope: envelope, kind: kind, identity: identity)
        return ComposedDraft(
            title: fallback.title,
            summary: fallback.summary,
            body: fallback.body,
            confidence: 0.92,
            environment: .localExtractive,
            modelIdentifier: nil
        )
    }

    private func buildSystemInstruction(identity: DotJournalIdentityContext, kind: DotJournalEntryKind) -> String {
        var lines = [
            "You are \(identity.name). Write a \(kind.rawValue) journal entry based only on the facts below.",
            "Return JSON only: {\"title\":\"...\",\"summary\":\"...\",\"body\":\"...\"}"
        ]
        if let label = identity.personality.shortLabel {
            lines.append("Personality: \(label).")
        }
        if let custom = identity.customCharacter, !custom.isEmpty {
            lines.append("Character: " + String(custom.prefix(120)))
        }
        return lines.joined(separator: "\n")
    }

    private func buildPrompt(envelope: DotJournalEventEnvelope, kind: DotJournalEntryKind) -> String {
        var parts = [
            "Event type: \(kind.rawValue)",
            "Event source: \(envelope.source.kind.rawValue) (\(envelope.source.sourceRefId))",
            "Verified facts:"
        ]
        for fact in envelope.facts.prefix(8) {
            parts.append("- " + DotJournalGroundingGuard.sanitize(fact))
        }
        if let user = envelope.userExcerpt, !user.isEmpty {
            parts.append("User context: " + String(DotJournalGroundingGuard.sanitize(user).prefix(320)))
        }
        if let assistant = envelope.assistantExcerpt, !assistant.isEmpty {
            parts.append("Outcome context: " + String(DotJournalGroundingGuard.sanitize(assistant).prefix(480)))
        }
        return parts.joined(separator: "\n")
    }

    private func parseAndVerify(
        raw: String,
        envelope: DotJournalEventEnvelope,
        kind: DotJournalEntryKind,
        environment: DotJournalEnvironment,
        modelIdentifier: String?
    ) -> ComposedDraft? {
        let cleaned = DotJournalGroundingGuard.sanitize(raw)
        var title = ""
        var summary = ""
        var body = ""

        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            let slice = String(cleaned[start...end])
            if let data = slice.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                title = (json["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                summary = (json["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                body = (json["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if body.isEmpty && !cleaned.isEmpty {
            let lines = cleaned.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if lines.count >= 2 {
                title = String(lines[0].prefix(80))
                body = lines.dropFirst().joined(separator: "\n\n")
            } else if let only = lines.first {
                title = envelope.source.sourceTitle ?? kind.title
                body = only
            }
        }
        if summary.isEmpty && !body.isEmpty {
            summary = String(body.prefix(180))
        }

        let verdict = DotJournalGroundingGuard.verifyComposed(title: title, body: body, envelope: envelope)
        guard verdict.accepted else { return nil }
        return ComposedDraft(
            title: DotJournalGroundingGuard.sanitize(title),
            summary: DotJournalGroundingGuard.sanitize(summary),
            body: DotJournalGroundingGuard.sanitize(body),
            confidence: verdict.confidence,
            environment: environment,
            modelIdentifier: modelIdentifier
        )
    }
}

// MARK: - Journal Event Pipeline & Orchestrator

@MainActor final class DotJournalPipeline {
    static let shared = DotJournalPipeline()
    static let didChange = Notification.Name("si.veloxity.dotJournalDidChange")

    let store: DotJournalStore
    let composer: DotJournalComposer
    let syncEngine: DotJournalCloudSync
    private let logger = Logger(subsystem: "si.veloxity.chat", category: "DotJournal")
    private var pendingDigestBuffer: [String: [DotJournalEventEnvelope]] = [:]

    init(
        store: DotJournalStore = .shared,
        composer: DotJournalComposer = DotJournalComposer(),
        syncEngine: DotJournalCloudSync = DotJournalCloudSync()
    ) {
        self.store = store
        self.composer = composer
        self.syncEngine = syncEngine
    }

    @discardableResult
    func ingest(
        _ envelope: DotJournalEventEnvelope,
        identity: DotJournalIdentityContext,
        forceManual: Bool = false
    ) async throws -> DotJournalEntry? {
        if case .failure(let violation) = DotJournalGroundingGuard.validateEnvelope(envelope) {
            logger.debug("Rejected ungrounded journal envelope: \(violation.localizedDescription, privacy: .public)")
            return nil
        }

        let policy = try store.policy(for: identity.dotId)
        if policy.frequency == .manualOnly && !forceManual {
            return nil
        }

        let existing = try store.loadEntries(dotId: identity.dotId, includeDeleted: true)
        if existing.contains(where: { $0.eventId == envelope.eventId }) {
            return nil
        }

        let filteredEnvelope: DotJournalEventEnvelope
        let sensitivity: DotJournalSensitivity
        switch DotJournalSensitivityFilter.evaluate(envelope, policy: policy) {
        case .exclude:
            return nil
        case .allow(let clean, let level):
            filteredEnvelope = clean
            sensitivity = level
        }

        let significance = DotJournalSignificanceEvaluator.evaluate(filteredEnvelope, identity: identity, policy: policy)
        guard significance.shouldRecord || forceManual else { return nil }

        // Defer routine events into digest buffer when configured for hourly/daily digest
        if !forceManual && (policy.frequency == .hourlyDigest || policy.frequency == .dailyDigest)
            && significance.importance < 0.78 && !filteredEnvelope.userBookmarked {
            pendingDigestBuffer[identity.dotId, default: []].append(filteredEnvelope)
            return nil
        }

        let composed = await composer.compose(
            envelope: filteredEnvelope,
            kind: significance.resolvedKind,
            identity: identity
        )

        if policy.semanticDeduplication {
            switch DotJournalDeduplicator.check(
                candidateTitle: composed.title,
                candidateBody: composed.body,
                envelope: filteredEnvelope,
                existing: existing
            ) {
            case .exactEventDuplicate, .semanticDuplicate:
                return nil
            case .mergeInto(let existingId, _):
                if var prior = existing.first(where: { $0.id == existingId && !$0.isDeleted }) {
                    let addition = "\n\n" + composed.body
                    if !prior.body.contains(composed.summary) {
                        prior.body += addition
                    }
                    prior.updatedAt = Date()
                    prior.version += 1
                    prior.importance = max(prior.importance, significance.importance)
                    prior.relatedTaskIds = Array(Set(prior.relatedTaskIds + filteredEnvelope.taskIds))
                    prior.relatedMemoryIds = Array(Set(prior.relatedMemoryIds + filteredEnvelope.memoryIds))
                    if policy.autoTagging {
                        prior.tags = DotJournalAutoTagger.extractTags(
                            title: prior.title,
                            body: prior.body,
                            kind: prior.kind,
                            existingTags: prior.tags
                        )
                    }
                    prior.refreshContentHash()
                    try store.upsert(prior)
                    notifyChange(dotId: identity.dotId)
                    return prior
                }
            case .unique:
                break
            }
        }

        let tags = policy.autoTagging
            ? DotJournalAutoTagger.extractTags(title: composed.title, body: composed.body, kind: significance.resolvedKind)
            : [significance.resolvedKind.canonicalTag]

        let now = Date()
        let entryId = UUID()
        let canSyncEntry = policy.cloudSyncAuthorized && sensitivity != .localOnlyPrivate && filteredEnvelope.isCloudOrigin
        var entry = DotJournalEntry(
            id: entryId,
            dotId: identity.dotId,
            eventId: filteredEnvelope.eventId,
            kind: significance.resolvedKind,
            title: composed.title,
            body: composed.body,
            summary: composed.summary,
            eventAt: filteredEnvelope.eventAt,
            createdAt: now,
            updatedAt: now,
            source: filteredEnvelope.source,
            relatedTaskIds: filteredEnvelope.taskIds,
            relatedMemoryIds: filteredEnvelope.memoryIds,
            crossReferences: [],
            tags: tags,
            importance: significance.importance,
            confidence: composed.confidence,
            executionEnvironment: filteredEnvelope.isCloudOrigin ? .cloudConsoleRuntime : composed.environment,
            modelIdentifier: composed.modelIdentifier,
            voiceStyleSignature: identity.voiceStyleSignature,
            isFavorite: filteredEnvelope.userBookmarked,
            isUserEdited: false,
            sensitivity: sensitivity,
            version: 1,
            contentHash: "",
            syncState: filteredEnvelope.isCloudOrigin ? .synced : .localOnly,
            syncAuthorized: canSyncEntry,
            deletedAt: nil,
            conflictSnapshot: nil
        )

        let companionMemories = (try? CompanionJournal.list(identity.dotId)) ?? []
        let crossRefs = try DotJournalCrossReferenceEngine.buildCrossReferences(
            for: entry,
            store: store,
            companionMemories: companionMemories
        )
        entry.crossReferences = crossRefs.refs
        entry.relatedMemoryIds = crossRefs.relatedMemoryIds
        entry.refreshContentHash()

        try store.upsert(entry)
        try? DotJournalSummarizer.applyRetentionPolicy(dotId: identity.dotId, store: store, now: now)
        if entry.kind == .milestone {
            let dotId = identity.dotId
            let title = entry.title
            Task { @MainActor in
                _ = try? DotCheckpointService.shared.createCheckpoint(
                    dotId: dotId,
                    kind: .milestone,
                    label: title,
                    note: "Milestone journal entry recorded"
                )
            }
        }
        notifyChange(dotId: identity.dotId)
        return entry
    }

    @discardableResult
    func flushDigestIfNeeded(identity: DotJournalIdentityContext) async throws -> DotJournalEntry? {
        guard let buffered = pendingDigestBuffer[identity.dotId], !buffered.isEmpty else { return nil }
        pendingDigestBuffer.removeValue(forKey: identity.dotId)
        let facts = buffered.flatMap(\.facts)
        let refId = "digest-" + ISO8601DateFormatter().string(from: Date())
        let envelope = DotJournalEventEnvelope(
            dotId: identity.dotId,
            eventAt: buffered.map(\.eventAt).max() ?? Date(),
            source: DotJournalSource(
                kind: .checkpoint,
                sourceRefId: refId,
                sourceTitle: L10n.string("dots.dot_journal_composer.activity_digest", table: .dots),
                evidenceDigest: DotJournalSource.digest(facts: facts, refId: refId)
            ),
            facts: facts,
            taskIds: Array(Set(buffered.flatMap(\.taskIds))),
            memoryIds: Array(Set(buffered.flatMap(\.memoryIds))),
            hintKind: .dailyJournal
        )
        return try await ingest(envelope, identity: identity, forceManual: true)
    }

    // MARK: - Event Adapters

    func ingestConversationTurn(
        dotId: String = CompanionRuntime.primary,
        threadId: UUID,
        userTurn: LocalTurn,
        assistantTurn: LocalTurn,
        profile: BotProfile = .current
    ) async {
        let userClean = userTurn.excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        let answerClean = assistantTurn.excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answerClean.isEmpty, assistantTurn.failed != true else { return }

        var facts = [String]()
        if !userClean.isEmpty { facts.append(L10n.string("dots.dot_journal_composer.topic", table: .dots) + String(userClean.prefix(240))) }
        facts.append(L10n.string("dots.dot_journal_composer.outcome", table: .dots) + String(answerClean.prefix(360)))
        if !userTurn.files.isEmpty || !assistantTurn.files.isEmpty {
            let names = (userTurn.files + assistantTurn.files).map(\.name).joined(separator: ", ")
            facts.append(L10n.string("dots.dot_journal_composer.attachments", table: .dots) + names)
        }
        let source = DotJournalSource(
            kind: .conversation,
            sourceRefId: assistantTurn.id.uuidString,
            sourceTitle: String(userClean.prefix(64)),
            threadId: threadId,
            turnId: assistantTurn.id,
            evidenceDigest: DotJournalSource.digest(facts: facts, refId: assistantTurn.id.uuidString)
        )
        let envelope = DotJournalEventEnvelope(
            eventId: assistantTurn.id,
            dotId: dotId,
            eventAt: assistantTurn.at.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? Date(),
            source: source,
            facts: facts,
            userExcerpt: userClean,
            assistantExcerpt: answerClean,
            userBookmarked: userTurn.bookmarked || assistantTurn.bookmarked,
            hasArtifacts: !userTurn.files.isEmpty || !assistantTurn.files.isEmpty,
            isCloudOrigin: false
        )
        _ = try? await ingest(envelope, identity: .personal(profile: profile))
    }

    func ingestResearchCompletion(
        jobId: String,
        kind: String,
        query: String,
        resultText: String,
        sourcesCount: Int,
        dotId: String = CompanionRuntime.primary
    ) async {
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanResult = resultText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanResult.isEmpty else { return }

        var facts = [
            L10n.string("dots.dot_journal_composer.investigated", table: .dots) + String(cleanQuery.prefix(220)),
            L10n.string("dots.dot_journal_composer.key_findings", table: .dots) + String(cleanResult.prefix(420))
        ]
        if sourcesCount > 0 {
            facts.append(L10n.format("dots.dot_journal_composer.verified_citations_sources", table: .dots, String(describing: sourcesCount)))
        }
        let eventUUID = deterministicUUID(for: "plugin:" + jobId)
        let source = DotJournalSource(
            kind: .researchJob,
            sourceRefId: jobId,
            sourceTitle: String(cleanQuery.prefix(72)),
            pluginJobId: jobId,
            pluginKind: kind,
            evidenceDigest: DotJournalSource.digest(facts: facts, refId: jobId)
        )
        let envelope = DotJournalEventEnvelope(
            eventId: eventUUID,
            dotId: dotId,
            eventAt: Date(),
            source: source,
            facts: facts,
            userExcerpt: cleanQuery,
            assistantExcerpt: cleanResult,
            hintKind: .researchDiscovery,
            hasArtifacts: sourcesCount > 0,
            isCloudOrigin: false
        )
        _ = try? await ingest(envelope, identity: .personal())
    }

    func ingestStudioRun(run: StudioRun, dot: StudioDot) async {
        guard run.status == "completed", let result = run.result, !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        let cleanTask = run.displayTask.trimmingCharacters(in: .whitespacesAndNewlines)
        let facts = [
            L10n.string("dots.dot_journal_composer.task", table: .dots) + String(cleanTask.prefix(240)),
            L10n.string("dots.dot_journal_composer.result", table: .dots) + String(result.prefix(420))
        ]
        let eventUUID = UUID(uuidString: run.id) ?? deterministicUUID(for: "studio-run:" + run.id)
        let source = DotJournalSource(
            kind: .studioRun,
            sourceRefId: run.id,
            sourceTitle: String(cleanTask.prefix(72)),
            runId: run.id,
            evidenceDigest: DotJournalSource.digest(facts: facts, refId: run.id)
        )
        let envelope = DotJournalEventEnvelope(
            eventId: eventUUID,
            dotId: dot.id,
            eventAt: DotCloud.time(run.updatedAt ?? "") ?? Date(),
            source: source,
            facts: facts,
            userExcerpt: cleanTask,
            assistantExcerpt: result,
            taskIds: [run.id],
            hintKind: .workLog,
            hasArtifacts: true,
            isCloudOrigin: true
        )
        _ = try? await ingest(envelope, identity: .studio(dot))
    }

    func ingestMemoryUpdate(dotId: String, kind: String, text: String, isEdit: Bool) async {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let verb = isEdit ? L10n.string("dots.dot_journal_composer.updated_memory", table: .dots) : L10n.string("dots.dot_journal_composer.recorded_memory", table: .dots)
        let facts = ["\(verb) (\(kind)): \(clean)"]
        let eventUUID = UUID()
        let source = DotJournalSource(
            kind: .memoryEngine,
            sourceRefId: eventUUID.uuidString,
            sourceTitle: verb,
            evidenceDigest: DotJournalSource.digest(facts: facts, refId: eventUUID.uuidString)
        )
        let envelope = DotJournalEventEnvelope(
            eventId: eventUUID,
            dotId: dotId,
            eventAt: Date(),
            source: source,
            facts: facts,
            memoryIds: [eventUUID.uuidString],
            hintKind: kind == "milestone" ? .milestone : .memoryUpdate,
            isCloudOrigin: false
        )
        _ = try? await ingest(envelope, identity: .personal())
    }

    func ingestVoiceCall(callId: UUID, dotId: String?, callerName: String, durationSeconds: Int, summary: String?) async {
        guard durationSeconds >= 5 else { return }
        let targetDot = dotId ?? CompanionRuntime.primary
        var facts = [
            L10n.format("dots.dot_journal_composer.voice_conversation_with", table: .dots, String(describing: callerName), String(describing: durationSeconds))
        ]
        if let summary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            facts.append(summary)
        }
        let source = DotJournalSource(
            kind: .voiceCall,
            sourceRefId: callId.uuidString,
            sourceTitle: callerName,
            evidenceDigest: DotJournalSource.digest(facts: facts, refId: callId.uuidString)
        )
        let envelope = DotJournalEventEnvelope(
            eventId: callId,
            dotId: targetDot,
            eventAt: Date(),
            source: source,
            facts: facts,
            assistantExcerpt: summary,
            hintKind: .relationshipEvent,
            isCloudOrigin: false
        )
        _ = try? await ingest(envelope, identity: .personal())
    }

    func ingestAutonomousWake(
        dotId: String,
        wakeId: String,
        reason: String,
        outcome: String,
        taskId: String? = nil,
        identity: DotJournalIdentityContext
    ) async throws -> DotJournalEntry? {
        let facts = [
            L10n.string("dots.dot_journal_composer.wake_reason", table: .dots) + reason,
            L10n.string("dots.dot_journal_composer.outcome", table: .dots) + outcome
        ]
        let eventUUID = UUID(uuidString: wakeId) ?? deterministicUUID(for: "wake:" + wakeId)
        let source = DotJournalSource(
            kind: .autonomousWake,
            sourceRefId: wakeId,
            sourceTitle: String(reason.prefix(64)),
            runId: taskId,
            evidenceDigest: DotJournalSource.digest(facts: facts, refId: wakeId)
        )
        let envelope = DotJournalEventEnvelope(
            eventId: eventUUID,
            dotId: dotId,
            eventAt: Date(),
            source: source,
            facts: facts,
            assistantExcerpt: outcome,
            taskIds: taskId.map { [$0] } ?? [],
            hintKind: .workLog,
            isCloudOrigin: identity.isCloudDot
        )
        return try await ingest(envelope, identity: identity)
    }

    func createManualEntry(
        dotId: String,
        kind: DotJournalEntryKind,
        title: String,
        body: String,
        tags: [String],
        importance: Double,
        identity: DotJournalIdentityContext
    ) throws -> DotJournalEntry {
        let cleanTitle = DotJournalGroundingGuard.sanitize(title)
        let cleanBody = DotJournalGroundingGuard.sanitize(body)
        let now = Date()
        let entryId = UUID()
        let policy = (try? store.policy(for: dotId)) ?? DotJournalPolicy()
        let normalizedTags = tags.isEmpty
            ? DotJournalAutoTagger.extractTags(title: cleanTitle, body: cleanBody, kind: kind)
            : Array(Set(tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })).sorted()
        let source = DotJournalSource(
            kind: .userManual,
            sourceRefId: entryId.uuidString,
            sourceTitle: cleanTitle,
            evidenceDigest: DotJournalSource.digest(facts: [cleanTitle, cleanBody], refId: entryId.uuidString)
        )
        let sensitivity: DotJournalSensitivity = DotJournalSensitivityFilter.containsSensitiveData(cleanBody)
            && policy.sensitiveRetention == .localOnlySensitive ? .localOnlyPrivate : .standard
        var entry = DotJournalEntry(
            id: entryId,
            dotId: dotId,
            eventId: entryId,
            kind: kind,
            title: cleanTitle,
            body: cleanBody,
            summary: String(cleanBody.prefix(180)),
            eventAt: now,
            createdAt: now,
            updatedAt: now,
            source: source,
            relatedTaskIds: [],
            relatedMemoryIds: [],
            crossReferences: [],
            tags: normalizedTags,
            importance: min(1.0, max(0.1, importance)),
            confidence: 1.0,
            executionEnvironment: .userAuthored,
            modelIdentifier: nil,
            voiceStyleSignature: identity.voiceStyleSignature,
            isFavorite: false,
            isUserEdited: true,
            sensitivity: sensitivity,
            version: 1,
            contentHash: "",
            syncState: .localOnly,
            syncAuthorized: policy.cloudSyncAuthorized && sensitivity != .localOnlyPrivate,
            deletedAt: nil,
            conflictSnapshot: nil
        )
        entry.refreshContentHash()
        try store.upsert(entry)
        notifyChange(dotId: dotId)
        return entry
    }

    // MARK: - DotContext Integration (Respects Local-Only Privacy Boundary)

    func contextEntries(dotId: String, query: String, limit: Int = 4, allowPrivate: Bool) -> [DotJournalEntry] {
        let topicKeywords = DotContext.extractKeywords(query)
        guard !topicKeywords.isEmpty else { return [] }
        var filter = DotJournalSearchEngine.SearchFilter()
        filter.query = topicKeywords.sorted().joined(separator: " ")
        if !allowPrivate {
            filter.environmentScope = .cloudOnly
        }
        guard let hits = try? DotJournalSearchEngine.search(dotId: dotId, filter: filter, store: store) else {
            return []
        }
        return hits.filter { $0.matchedFTS || $0.matchedSemantic || $0.score >= 0.02 }
            .map(\.entry)
            .filter { entry in
                if !allowPrivate && (entry.sensitivity == .localOnlyPrivate || entry.executionEnvironment.isLocal) {
                    return false
                }
                return true
            }.prefix(limit).map { $0 }
    }

    private func notifyChange(dotId: String) {
        NotificationCenter.default.post(name: Self.didChange, object: nil, userInfo: ["dotId": dotId])
    }

    private func deterministicUUID(for seed: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data(seed.utf8)))
        var bytes = [UInt8](digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}
