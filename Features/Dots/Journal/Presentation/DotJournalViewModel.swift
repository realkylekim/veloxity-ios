import SwiftUI
import UIKit

// MARK: - View Model & Subject

struct DotJournalSubject: Equatable {
    let dotId: String
    let name: String
    let isCloudDot: Bool
    let portrait: UIImage?
    let identity: DotJournalIdentityContext

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.dotId == rhs.dotId
            && lhs.name == rhs.name
            && lhs.isCloudDot == rhs.isCloudDot
            && lhs.identity == rhs.identity
    }
}

struct DotJournalNavigator {
    var openThread: ((UUID, UUID?) -> Void)?
    var openResearch: ((String, String?) -> Void)?
    var openStudioRun: ((String) -> Void)?
}

@MainActor
@Observable
final class DotJournalViewModel {
    enum EditorialTab: String, CaseIterable, Identifiable {
        case all
        case favorites
        case workAndResearch
        case reflections
        case milestones

        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: L10n.string("dots.dot_journal_intelligence.all", table: .dots)
            case .favorites: L10n.string("dots.dot_journal_intelligence.favorites", table: .dots)
            case .workAndResearch: L10n.string("dots.dot_journal_view.work_research", table: .dots)
            case .reflections: L10n.string("dots.dot_journal_view.reflections", table: .dots)
            case .milestones: L10n.string("dots.dot_journal_view.milestones", table: .dots)
            }
        }
    }

    struct DateSection: Identifiable {
        let id: String
        let title: String
        let date: Date
        let entries: [DotJournalEntry]
    }

    let subject: DotJournalSubject
    let pipeline: DotJournalPipeline
    let api: ChatAPI
    let navigator: DotJournalNavigator

    var tab: EditorialTab = .all
    var filter = DotJournalSearchEngine.SearchFilter()
    var parsedQuery = DotJournalSearchEngine.ParsedQuery(
        keywords: "",
        inferredKinds: [],
        inferredDateRange: nil,
        inferredFavoritesOnly: false,
        inferredMinImportance: nil,
        activeBadges: []
    )
    var entries: [DotJournalEntry] = []
    var sections: [DateSection] = []
    var knowledgeNodes: [DotKnowledgeNode] = []
    var dreamingSessions: [DotDreamingSession] = []
    var checkpoints: [DotJournalCheckpoint] = []
    var policy = DotJournalPolicy()
    var lastSyncedAt: Date?
    var loaded = false
    var syncing = false
    var errorMessage: String?
    var noticeMessage: String?

    var totalActiveCount: Int {
        (try? pipeline.store.loadEntries(dotId: subject.dotId).count) ?? entries.count
    }

    var conflictCount: Int {
        entries.filter { $0.syncState == .conflict }.count
    }

    init(
        subject: DotJournalSubject,
        pipeline: DotJournalPipeline = .shared,
        api: ChatAPI = ChatAPI(),
        navigator: DotJournalNavigator = DotJournalNavigator()
    ) {
        self.subject = subject
        self.pipeline = pipeline
        self.api = api
        self.navigator = navigator
    }

    func load() {
        do {
            policy = try pipeline.store.policy(for: subject.dotId)
            lastSyncedAt = try pipeline.store.syncMetadata(for: subject.dotId).lastSyncedAt
            knowledgeNodes = try pipeline.store.knowledgeNodes(for: subject.dotId)
            dreamingSessions = try pipeline.store.dreamingSessions(for: subject.dotId)
            checkpoints = try pipeline.store.checkpoints(for: subject.dotId)
            applySearch()
            loaded = true
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            loaded = true
        }
    }

    func applySearch() {
        var effective = filter
        switch tab {
        case .all:
            break
        case .favorites:
            effective.favoritesOnly = true
        case .workAndResearch:
            effective.kinds.formUnion([.workLog, .researchDiscovery, .decisionSummary, .goalProgress])
        case .reflections:
            effective.kinds.formUnion([.reflection, .idea, .dailyJournal, .memoryUpdate])
        case .milestones:
            effective.kinds.insert(.milestone)
        }
        parsedQuery = DotJournalSearchEngine.parseNaturalLanguageQuery(filter.query)
        do {
            let hits = try DotJournalSearchEngine.search(dotId: subject.dotId, filter: effective, store: pipeline.store)
            entries = hits.map(\.entry)
            sections = Self.groupByDate(entries)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func groupByDate(_ items: [DotJournalEntry]) -> [DateSection] {
        let cal = Calendar.current
        let grouped = Dictionary(grouping: items) { cal.startOfDay(for: $0.eventAt) }
        return grouped.keys.sorted(by: >).map { day in
            let title: String
            if cal.isDateInToday(day) {
                title = L10n.string("dots.dot_journal_intelligence.today", table: .dots)
            } else if cal.isDateInYesterday(day) {
                title = L10n.string("dots.dot_journal_intelligence.yesterday", table: .dots)
            } else {
                title = day.formatted(date: .abbreviated, time: .omitted)
            }
            let dayEntries = (grouped[day] ?? []).sorted { $0.eventAt > $1.eventAt }
            return DateSection(id: day.ISO8601Format(), title: title, date: day, entries: dayEntries)
        }
    }

    func toggleFavorite(_ entry: DotJournalEntry) {
        do {
            _ = try pipeline.store.toggleFavorite(dotId: subject.dotId, id: entry.id)
            TouchFeedback.shared.play(.bookmark)
            load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteEntry(_ entry: DotJournalEntry) {
        do {
            try pipeline.store.softDelete(dotId: subject.dotId, id: entry.id)
            TouchFeedback.shared.play(.delete)
            load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveEdit(entry: DotJournalEntry?, title: String, body: String, kind: DotJournalEntryKind, tags: [String], importance: Double) {
        do {
            if let entry {
                _ = try pipeline.store.updateUserEdit(
                    dotId: subject.dotId,
                    id: entry.id,
                    title: title,
                    body: body,
                    kind: kind,
                    tags: tags,
                    importance: importance
                )
            } else {
                _ = try pipeline.createManualEntry(
                    dotId: subject.dotId,
                    kind: kind,
                    title: title,
                    body: body,
                    tags: tags,
                    importance: importance,
                    identity: subject.identity
                )
            }
            TouchFeedback.shared.play(.journalCompose)
            load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func savePolicy(_ updated: DotJournalPolicy) {
        do {
            try pipeline.store.savePolicy(updated, for: subject.dotId)
            let withdrawn = policy.cloudSyncAuthorized && !updated.cloudSyncAuthorized
            policy = updated
            TouchFeedback.shared.play(.confirm)
            // Tell the account at once, so another device cannot keep uploading.
            if withdrawn, !HybridRuntime.requiresDevice {
                let transport = ChatAPIJournalTransport(api: api), dotId = subject.dotId
                Task { try? await transport.updateRemotePolicy(dotId: dotId, policy: updated) }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func generateTodayDigest() {
        let cal = Calendar.current
        let start = cal.startOfDay(for: Date())
        let end = Date()
        do {
            let title = L10n.format("dots.dot_journal_view.daily_journal", table: .dots, String(describing: Date().formatted(date: .abbreviated, time: .omitted)))
            if let _ = try DotJournalSummarizer.generateDigest(
                dotId: subject.dotId,
                range: start...end,
                title: title,
                store: pipeline.store,
                identity: subject.identity
            ) {
                TouchFeedback.shared.play(.journalCompose)
                noticeMessage = L10n.string("dots.dot_journal_view.daily_journal_digest_created", table: .dots)
                load()
            } else {
                noticeMessage = L10n.string("dots.dot_journal_view.no_new_entries_recorded_today", table: .dots)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func runDreaming() {
        do {
            _ = try? DotCheckpointService.shared.createCheckpoint(
                dotId: subject.dotId,
                kind: .preDreaming,
                label: L10n.string("dots.dot_journal_view.pre_dreaming_synthesis", table: .dots),
                note: "Automatic safety snapshot before Dreaming memory synthesis"
            )
            if let _ = try DotJournalCrossReferenceEngine.runDreamingSynthesis(
                dotId: subject.dotId,
                store: pipeline.store,
                identity: subject.identity
            ) {
                TouchFeedback.shared.play(.journalCompose)
                noticeMessage = L10n.string("dots.dot_journal_view.dreaming_synthesis_completed", table: .dots)
                load()
            } else {
                noticeMessage = L10n.string("dots.dot_journal_view.at_least_two_recent_entries", table: .dots)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func createCheckpoint() {
        do {
            _ = try DotCheckpointService.shared.createCheckpoint(
                dotId: subject.dotId,
                kind: .manual,
                label: L10n.string("dots.dot_journal_view.manual_journal_checkpoint", table: .dots),
                note: "User triggered checkpoint from Dot Journal"
            )
            let memoryCount = (try? CompanionJournal.list(subject.dotId).count) ?? 0
            _ = try DotJournalCrossReferenceEngine.createCheckpoint(
                dotId: subject.dotId,
                reason: L10n.string("dots.dot_journal_view.manual_archive_checkpoint", table: .dots),
                store: pipeline.store,
                identity: subject.identity,
                memoryCount: memoryCount
            )
            TouchFeedback.shared.play(.checkpointCapture)
            noticeMessage = L10n.string("dots.dot_journal_view.checkpoint_saved", table: .dots)
            load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func syncNow() async {
        guard !syncing else { return }
        guard policy.cloudSyncAuthorized else {
            noticeMessage = L10n.string("dots.dot_journal_view.cloud_sync_is_disabled_enable", table: .dots)
            return
        }
        guard !HybridRuntime.requiresDevice else {
            noticeMessage = DotJournalSyncError.offlineOrLocalPolicy.localizedDescription
            return
        }
        syncing = true
        defer { syncing = false }
        do {
            let transport = ChatAPIJournalTransport(api: api)
            let summary = try await pipeline.syncEngine.sync(
                dotId: subject.dotId,
                store: pipeline.store,
                transport: transport,
                allowCloudNetwork: true
            )
            TouchFeedback.shared.play(.journalSync)
            noticeMessage = L10n.format("dots.dot_journal_view.synced", table: .dots, String(describing: summary.pulledCount), String(describing: summary.pushedCount))
            load()
        } catch {
            TouchFeedback.shared.play(.warning)
            errorMessage = error.localizedDescription
        }
    }

    func resolveConflict(_ entry: DotJournalEntry, resolution: DotJournalCloudSync.ConflictResolution) {
        do {
            _ = try pipeline.syncEngine.resolveConflict(
                dotId: subject.dotId,
                entryId: entry.id,
                resolution: resolution,
                store: pipeline.store
            )
            TouchFeedback.shared.play(.confirm)
            load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func eraseAll() {
        do {
            try pipeline.store.eraseAll(dotId: subject.dotId)
            TouchFeedback.shared.play(.delete)
            load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func markdownExportURL() throws -> URL {
        let items = entries.isEmpty ? try pipeline.store.loadEntries(dotId: subject.dotId) : entries
        let md = DotJournalStore.exportMarkdown(entries: items, dotName: subject.name)
        let url = FileManager.default.temporaryDirectory.appending(path: "\(subject.name)-Journal.md")
        try Data(md.utf8).write(to: url, options: .atomic)
        return url
    }

    func jsonExportURL() throws -> URL {
        let items = entries.isEmpty ? try pipeline.store.loadEntries(dotId: subject.dotId) : entries
        let data = try DotJournalStore.exportJSON(entries: items)
        let url = FileManager.default.temporaryDirectory.appending(path: "\(subject.name)-Journal.json")
        try data.write(to: url, options: .atomic)
        return url
    }
}
