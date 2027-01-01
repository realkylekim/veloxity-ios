import SwiftUI
import UIKit

// MARK: - Editor Sheet

struct DotJournalEditorSheet: View {
    let entry: DotJournalEntry?
    let onSave: (String, String, DotJournalEntryKind, [String], Double) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String = ""
    @State private var bodyText: String = ""
    @State private var kind: DotJournalEntryKind = .dailyJournal
    @State private var tagsText: String = ""
    @State private var importance: Double = 0.60

    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.string("dots.dot_journal_sheets.entry", table: .dots)) {
                    Choice(L10n.string("dots.dot_journal_sheets.type", table: .dots), selection: $kind, named: true) {
                        ForEach(DotJournalEntryKind.allCases, id: \.self) { item in
                            Label(item.title, icon: item.symbol).tag(item)
                        }
                    }
                    TextField(L10n.string("dots.dot_journal_sheets.title", table: .dots), text: $title)
                    TextEditor(text: $bodyText)
                        .frame(minHeight: 160)
                }
                Section(L10n.string("dots.dot_journal_sheets.metadata", table: .dots)) {
                    TextField(L10n.string("dots.dot_journal_sheets.tags_comma_separated", table: .dots), text: $tagsText)
                    VStack(alignment: .leading) {
                        HStack {
                            Text(L10n.string("dots.dot_journal_sheets.importance", table: .dots))
                            Spacer()
                            Text("\(Int(importance * 100))%")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $importance, in: 0.1...1.0, step: 0.05)
                    }
                }
            }
            .navigationTitle(entry == nil ? L10n.string("dots.dot_journal_sheets.new_entry", table: .dots) : L10n.string("dots.dot_journal_sheets.edit_entry", table: .dots))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("dots.dot_journal_sheets.cancel", table: .dots)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("dots.dot_journal_sheets.save", table: .dots)) {
                        let tags = tagsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                        onSave(title, bodyText, kind, tags, importance)
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if let entry {
                    title = entry.title
                    bodyText = entry.body
                    kind = entry.kind
                    tagsText = entry.tags.joined(separator: ", ")
                    importance = entry.importance
                }
            }
        }
    }
}

// MARK: - Filters Sheet

struct DotJournalFiltersSheet: View {
    let dotId: String
    let store: DotJournalStore
    @Binding var filter: DotJournalSearchEngine.SearchFilter
    let onApply: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var datePreset: DatePreset = .all

    enum DatePreset: String, CaseIterable {
        case all, today, week, month
        var title: String {
            switch self {
            case .all: L10n.string("dots.dot_journal_sheets.any_time", table: .dots)
            case .today: L10n.string("dots.dot_journal_intelligence.today", table: .dots)
            case .week: L10n.string("dots.dot_journal_sheets.past_7_days", table: .dots)
            case .month: L10n.string("dots.dot_journal_sheets.past_30_days", table: .dots)
            }
        }
    }

    private var matchingCount: Int {
        (try? DotJournalSearchEngine.search(dotId: dotId, filter: filter, store: store).count) ?? 0
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.string("dots.dot_journal_sheets.time_range", table: .dots)) {
                    Picker(L10n.string("dots.dot_journal_sheets.period", table: .dots), selection: $datePreset) {
                        ForEach(DatePreset.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: datePreset) { _, next in
                        let now = Date()
                        let cal = Calendar.current
                        switch next {
                        case .all: filter.dateRange = nil
                        case .today: filter.dateRange = cal.startOfDay(for: now)...now.addingTimeInterval(86_400)
                        case .week: filter.dateRange = (cal.date(byAdding: .day, value: -7, to: now) ?? now)...now.addingTimeInterval(86_400)
                        case .month: filter.dateRange = (cal.date(byAdding: .day, value: -30, to: now) ?? now)...now.addingTimeInterval(86_400)
                        }
                    }
                }

                Section(L10n.string("dots.dot_journal_sheets.importance_scope", table: .dots)) {
                    Toggle(L10n.string("dots.dot_journal_sheets.favorites_only", table: .dots), isOn: $filter.favoritesOnly)
                    Choice(L10n.string("dots.dot_journal_sheets.minimum_importance", table: .dots), selection: $filter.minImportance, named: true) {
                        Text(L10n.string("dots.dot_journal_intelligence.all", table: .dots)).tag(0.0)
                        Text(L10n.string("dots.dot_journal_sheets.notable_35", table: .dots)).tag(0.35)
                        Text(L10n.string("dots.dot_journal_sheets.important_60", table: .dots)).tag(0.60)
                        Text(L10n.string("dots.dot_journal_sheets.landmark_82", table: .dots)).tag(0.82)
                    }
                    Choice(L10n.string("dots.dot_journal_sheets.environment", table: .dots), selection: $filter.environmentScope, named: true) {
                        ForEach(DotJournalSearchEngine.EnvironmentScope.allCases, id: \.self) { scope in
                            Text(scope.title).tag(scope)
                        }
                    }
                }

                Section(L10n.string("dots.dot_journal_sheets.activity_types", table: .dots)) {
                    ForEach(DotJournalEntryKind.allCases, id: \.self) { kind in
                        let selected = filter.kinds.contains(kind)
                        Button {
                            TouchFeedback.shared.play(.detent)
                            if selected { filter.kinds.remove(kind) }
                            else { filter.kinds.insert(kind) }
                        } label: {
                            HStack {
                                Label(kind.title, icon: kind.symbol)
                                    .foregroundStyle(Color(TideTheme.ink.color))
                                Spacer()
                                if selected {
                                    Image(icon: "checkmark")
                                        .foregroundStyle(Color(TideTheme.controlAccent.color))
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(L10n.string("dots.dot_journal_sheets.filters", table: .dots))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("dots.dot_journal_sheets.clear_all", table: .dots)) {
                        datePreset = .all
                        filter = DotJournalSearchEngine.SearchFilter(query: filter.query)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.format("dots.dot_journal_sheets.show", table: .dots, String(describing: matchingCount))) {
                        onApply()
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Insights (Knowledge Garden, Dreaming, Checkpoints)

struct DotJournalInsightsSheet: View {
    @State var model: DotJournalViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        model.generateTodayDigest()
                    } label: {
                        Label(L10n.string("dots.dot_journal_sheets.compile_today_s_digest", table: .dots), icon: "text.justify.leading")
                    }
                    Button {
                        model.runDreaming()
                    } label: {
                        Label(L10n.string("dots.dot_journal_sheets.run_dreaming_reflection", table: .dots), icon: "moon.stars")
                    }
                    Button {
                        model.createCheckpoint()
                    } label: {
                        Label(L10n.string("dots.dot_journal_sheets.create_dot_checkpoint", table: .dots), icon: "bookmark.square")
                    }
                }

                Section(L10n.format("dots.dot_journal_sheets.knowledge_garden", table: .dots, String(describing: model.knowledgeNodes.count))) {
                    if model.knowledgeNodes.isEmpty {
                        Text(L10n.string("dots.dot_journal_sheets.high_confidence_discoveries_and_decisions", table: .dots))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.knowledgeNodes.prefix(12)) { node in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(node.topic).font(.headline)
                                Text(node.distilledFact).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section(L10n.format("dots.dot_journal_sheets.dreaming_sessions", table: .dots, String(describing: model.dreamingSessions.count))) {
                    if model.dreamingSessions.isEmpty {
                        Text(L10n.string("dots.dot_journal_sheets.periodic_reflections_linking_real_entries", table: .dots))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.dreamingSessions.prefix(8)) { session in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(session.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(session.synthesis).font(.subheadline).lineLimit(4)
                            }
                        }
                    }
                }

                Section(L10n.format("dots.dot_journal_sheets.dot_checkpoints", table: .dots, String(describing: model.checkpoints.count))) {
                    if model.checkpoints.isEmpty {
                        Text(L10n.string("dots.dot_journal_sheets.snapshots_of_journal_evolution_over", table: .dots))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.checkpoints.prefix(8)) { cp in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(cp.reason).font(.face(.subheadline,.semibold))
                                Text(L10n.format("dots.dot_journal_sheets.v_entries_knowledge_nodes", table: .dots, String(describing: cp.journalRevision), String(describing: cp.entryCount), String(describing: cp.knowledgeNodeCount)))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(L10n.string("dots.dot_journal_sheets.journal_graph", table: .dots))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("dots.dot_journal_sheets.done", table: .dots)) { dismiss() }
                }
            }
        }
    }
}

// MARK: - Settings & Privacy Policy View

struct DotJournalSettingsView: View {
    @State var model: DotJournalViewModel
    let onExportMarkdown: () -> Void
    let onExportJSON: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft = DotJournalPolicy()
    @State private var confirmErase = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Choice(L10n.string("dots.dot_journal_sheets.generation_frequency", table: .dots), selection: $draft.frequency, named: true) {
                        ForEach(DotJournalPolicy.GenerationFrequency.allCases, id: \.self) {
                            Text($0.title).tag($0)
                        }
                    }
                    Choice(L10n.string("dots.dot_journal_sheets.minimum_significance", table: .dots), selection: $draft.minimumImportance, named: true) {
                        Text(L10n.string("dots.dot_journal_sheets.all_notable_25", table: .dots)).tag(0.25)
                        Text(L10n.string("dots.dot_journal_sheets.balanced_35", table: .dots)).tag(0.35)
                        Text(L10n.string("dots.dot_journal_sheets.selective_55", table: .dots)).tag(0.55)
                        Text(L10n.string("dots.dot_journal_sheets.milestones_only_75", table: .dots)).tag(0.75)
                    }
                } header: {
                    Text(L10n.string("dots.dot_journal_sheets.journaling_cadence", table: .dots))
                }

                Section {
                    Choice(L10n.string("dots.dot_journal_sheets.sensitive_info_policy", table: .dots), selection: $draft.sensitiveRetention, named: true) {
                        ForEach(DotJournalPolicy.SensitiveRetention.allCases, id: \.self) {
                            Text($0.title).tag($0)
                        }
                    }
                    Choice(L10n.string("dots.dot_journal_sheets.retention_window", table: .dots), selection: $draft.retentionWindow, named: true) {
                        ForEach(DotJournalPolicy.RetentionWindow.allCases, id: \.self) {
                            Text($0.title).tag($0)
                        }
                    }
                } header: {
                    Text(L10n.string("dots.dot_journal_sheets.privacy_retention", table: .dots))
                } footer: {
                    Text(L10n.string("dots.dot_journal_sheets.all_local_journal_entries_are", table: .dots))
                }

                Section(L10n.string("dots.dot_journal_sheets.auto_organization", table: .dots)) {
                    Toggle(L10n.string("dots.dot_journal_sheets.automatic_tagging", table: .dots), isOn: $draft.autoTagging)
                    Toggle(L10n.string("dots.dot_journal_sheets.semantic_deduplication", table: .dots), isOn: $draft.semanticDeduplication)
                    Toggle(L10n.string("dots.dot_journal_schema.dreaming_synthesis", table: .dots), isOn: $draft.enableDreamingSynthesis)
                    Choice(L10n.string("dots.dot_journal_sheets.auto_summarization", table: .dots), selection: $draft.autoSummarization, named: true) {
                        ForEach(DotJournalPolicy.AutoSummarization.allCases, id: \.self) {
                            Text($0.title).tag($0)
                        }
                    }
                }

                Section {
                    Toggle(L10n.string("dots.dot_journal_sheets.authorize_cloud_journal_sync", table: .dots), isOn: $draft.cloudSyncAuthorized)
                    if draft.cloudSyncAuthorized {
                        Button {
                            model.savePolicy(draft)
                            Task { await model.syncNow() }
                        } label: {
                            HStack {
                                Label(L10n.string("dots.dot_journal_sheets.sync_now", table: .dots), icon: "arrow.triangle.2.circlepath")
                                Spacer()
                                if model.syncing { ProgressView() }
                            }
                        }
                    }
                } header: {
                    Text(L10n.string("dots.dot_journal_sheets.cloud_enhanced_sync", table: .dots))
                } footer: {
                    Text(L10n.string("dots.dot_journal_sheets.local_journals_remain_strictly_offline", table: .dots))
                }

                Section(L10n.string("dots.dot_journal_sheets.archive", table: .dots)) {
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { onExportMarkdown() }
                    } label: {
                        Label(L10n.string("dots.dot_journal_sheets.export_markdown", table: .dots), icon: "doc.plaintext")
                    }
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { onExportJSON() }
                    } label: {
                        Label(L10n.string("dots.dot_journal_sheets.export_json", table: .dots), icon: "curlybraces")
                    }
                    Button(role: .destructive) {
                        confirmErase = true
                    } label: {
                        Label(L10n.string("dots.dot_journal_sheets.erase_entire_journal", table: .dots), icon: "trash")
                    }
                }
            }
            .navigationTitle(L10n.string("dots.dot_journal_sheets.journal_policy", table: .dots))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("dots.dot_journal_sheets.cancel", table: .dots)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("dots.dot_journal_sheets.save", table: .dots)) {
                        model.savePolicy(draft)
                        dismiss()
                    }
                }
            }
            .confirmationDialog(
                L10n.format("dots.dot_journal_sheets.erase_all_journal_entries_for", table: .dots, String(describing: model.subject.name)),
                isPresented: $confirmErase,
                titleVisibility: .visible
            ) {
                Button(L10n.string("dots.dot_journal_sheets.erase_all", table: .dots), role: .destructive) {
                    model.eraseAll()
                    dismiss()
                }
            }
            .onAppear {
                draft = model.policy
            }
        }
    }
}
