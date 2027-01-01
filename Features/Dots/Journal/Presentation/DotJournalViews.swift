import SwiftUI
import UIKit

// MARK: - Editorial Design System Helpers & Motion

struct JournalPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1.0)
            .opacity(configuration.isPressed ? 0.84 : 1.0)
            .animation(
                reduceMotion ? nil : (configuration.isPressed ? .easeOut(duration: 0.14) : .spring(duration: 0.28, bounce: 0.12)),
                value: configuration.isPressed
            )
    }
}

struct JournalGlassPillModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Color(TideTheme.floating.color), in: Capsule())
        } else if #available(iOS 26, *) {
            content
                .glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color(TideTheme.line.color), lineWidth: 0.5))
        }
    }
}

private struct JournalShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

typealias ActivityShareSheet = LocalFileShareSheet

// MARK: - Root Journal View

struct DotJournalRootView: View {
    @State var model: DotJournalViewModel
    let onClose: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tabUnderline
    @State private var showFilters = false
    @State private var showInsights = false
    @State private var showSettings = false
    @State private var editingEntry: DotJournalEntry?
    @State private var showComposer = false
    @State private var shareItem: JournalShareItem?
    @State private var selectedEntry: DotJournalEntry?

    private var paper: Color { Color(TideTheme.paper.color) }
    private var ink: Color { Color(TideTheme.ink.color) }
    private var reply: Color { Color(TideTheme.reply.color) }
    private var secondary: Color { Color(TideTheme.secondary.color) }
    private var hairline: Color { Color(TideTheme.line.color) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                editorialMasthead
                searchBar
                editorialTabStrip
                if !model.parsedQuery.activeBadges.isEmpty || model.filter.activeFilterCount > 0 {
                    activeCriteriaRow
                }
                if let notice = model.noticeMessage {
                    noticeBanner(notice)
                }
                journalContent
            }
            .background(paper.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onClose {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            onClose()
                        } label: {
                            Image(icon: "chevron.backward")
                                .font(.face(size: 16, weight: .medium))
                        }
                        .accessibilityLabel(L10n.string("Back", table: .common))
                        .accessibilityIdentifier("journal.close")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        TouchFeedback.shared.play(.detent)
                        showInsights = true
                    } label: {
                        Image(icon: "leaf")
                            .font(.face(size: 16, weight: .medium))
                    }
                    .accessibilityLabel(L10n.string("accessibility.dot_journal.knowledge_insights", table: .accessibility))
                    .accessibilityIdentifier("journal.insights")

                    Menu {
                        Button {
                            editingEntry = nil
                            showComposer = true
                        } label: {
                            Label(L10n.string("dots.dot_journal.new_journal_entry", table: .dots), icon: "square.and.pencil")
                        }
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
                        Divider()
                        Button {
                            export(markdown: true)
                        } label: {
                            Label(L10n.string("dots.dot_journal_sheets.export_markdown", table: .dots), icon: "doc.plaintext")
                        }
                        Button {
                            export(markdown: false)
                        } label: {
                            Label(L10n.string("dots.dot_journal_sheets.export_json", table: .dots), icon: "curlybraces")
                        }
                        Divider()
                        Button {
                            showSettings = true
                        } label: {
                            Label(L10n.string("dots.dot_journal.journal_policy_sync", table: .dots), icon: "slider.horizontal.3")
                        }
                    } label: {
                        Image(icon: "ellipsis")
                            .font(.face(size: 16, weight: .medium))
                    }
                    .accessibilityLabel(L10n.string("accessibility.dot_journal.journal_actions", table: .accessibility))
                    .accessibilityIdentifier("journal.menu")
                }
            }
            .navigationDestination(item: $selectedEntry) { entry in
                DotJournalDetailView(
                    entry: entry,
                    model: model,
                    onEdit: { target in
                        editingEntry = target
                        showComposer = true
                    },
                    onDeleted: {
                        selectedEntry = nil
                    }
                )
            }
            .sheet(isPresented: $showFilters) {
                DotJournalFiltersSheet(
                    dotId: model.subject.dotId,
                    store: model.pipeline.store,
                    filter: $model.filter,
                    onApply: { model.applySearch() }
                )
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showComposer) {
                DotJournalEditorSheet(entry: editingEntry) { title, body, kind, tags, importance in
                    model.saveEdit(entry: editingEntry, title: title, body: body, kind: kind, tags: tags, importance: importance)
                }
            }
            .sheet(isPresented: $showInsights) {
                DotJournalInsightsSheet(model: model)
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showSettings) {
                DotJournalSettingsView(model: model, onExportMarkdown: {
                    export(markdown: true)
                }, onExportJSON: {
                    export(markdown: false)
                })
            }
            .sheet(item: $shareItem) { item in
                ActivityShareSheet(url: item.url)
            }
            .task {
                model.load()
            }
            .onReceive(NotificationCenter.default.publisher(for: DotJournalPipeline.didChange)) { note in
                if let changedId = note.userInfo?["dotId"] as? String, changedId != model.subject.dotId { return }
                model.load()
            }
        }
    }

    // MARK: - Masthead & Controls

    private var editorialMasthead: some View {
        HStack(alignment: .center, spacing: 14) {
            if let portrait = model.subject.portrait {
                Image(uiImage: portrait)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 42, height: 42)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.format("dots.dot_journal_view.s_journal", table: .dots, String(describing: model.subject.name)))
                    .font(.face(size: 28, weight: .semibold, design: .serif))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                HStack(spacing: 8) {
                    Text(L10n.format("dots.dot_journal.entries", table: .dots, String(describing: model.totalActiveCount)))
                        .font(.face(size: 13.5, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(secondary)

                    Text("·")
                        .foregroundStyle(secondary)

                    Label(
                        model.policy.cloudSyncAuthorized
                            ? L10n.string("dots.dot_journal.cloud_sync_on", table: .dots)
                            : L10n.string("dots.dot_journal.on_device_encrypted", table: .dots),
                        icon: model.policy.cloudSyncAuthorized ? "icloud" : "lock"
                    )
                    .font(.face(size: 13, weight: .medium))
                    .foregroundStyle(secondary)
                }
            }
            Spacer(minLength: 8)
            if model.conflictCount > 0 {
                Button {
                    model.tab = .all
                    model.applySearch()
                } label: {
                    Label(
                        L10n.format("dots.dot_journal.conflict", table: .dots, String(describing: model.conflictCount)),
                        icon: "exclamationmark.triangle"
                    )
                    .font(.face(size: 12.5, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                }
                .buttonStyle(JournalPressStyle())
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(icon: "magnifyingglass")
                    .font(.face(size: 15, weight: .medium))
                    .foregroundStyle(secondary)
                    .accessibilityHidden(true)
                TextField(
                    L10n.string("dots.dot_journal.search_memories_dates_discoveries", table: .dots),
                    text: $model.filter.query
                )
                .font(.face(size: 15))
                .foregroundStyle(ink)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onChange(of: model.filter.query) { _, _ in
                    model.applySearch()
                }
                .accessibilityIdentifier("journal.searchField")

                if !model.filter.query.isEmpty {
                    Button {
                        model.filter.query = ""
                        model.applySearch()
                    } label: {
                        Image(icon: "xmark.circle.fill")
                            .font(.face(size: 15))
                            .foregroundStyle(secondary)
                    }
                    .accessibilityLabel(L10n.string("accessibility.dot_journal.clear_search", table: .accessibility))
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .modifier(JournalGlassPillModifier())

            Button {
                TouchFeedback.shared.play(.journalFilter)
                showFilters = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(icon: "line.3.horizontal.decrease")
                        .font(.face(size: 16, weight: .medium))
                        .foregroundStyle(model.filter.activeFilterCount > 0 ? Color(TideTheme.controlAccent.color) : ink)
                        .frame(width: 44, height: 44)
                        .modifier(JournalGlassPillModifier())
                    if model.filter.activeFilterCount > 0 {
                        Text("\(model.filter.activeFilterCount)")
                            .font(.face(size: 10.5, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(Color(TideTheme.onAccent))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color(TideTheme.controlAccent.color), in: Capsule())
                            .offset(x: 2, y: -2)
                    }
                }
            }
            .buttonStyle(JournalPressStyle())
            .accessibilityLabel(L10n.string("accessibility.dot_journal.filters", table: .accessibility))
            .accessibilityIdentifier("journal.filtersButton")
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 10)
    }

    private var editorialTabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 22) {
                ForEach(DotJournalViewModel.EditorialTab.allCases) { item in
                    let active = model.tab == item
                    Button {
                        TouchFeedback.shared.play(.journalFilter)
                        if reduceMotion {
                            model.tab = item
                        } else {
                            withAnimation(.spring(duration: 0.26, bounce: 0.08)) {
                                model.tab = item
                            }
                        }
                        model.applySearch()
                    } label: {
                        VStack(spacing: 6) {
                            Text(item.title)
                                .font(.face(size: 15.5, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? ink : secondary)
                            if active {
                                Rectangle()
                                    .fill(ink)
                                    .frame(height: 1.5)
                                    .matchedGeometryEffect(id: "journal.tabLine", in: tabUnderline)
                            } else {
                                Rectangle()
                                    .fill(.clear)
                                    .frame(height: 1.5)
                            }
                        }
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(.horizontal, 22)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(hairline).frame(height: 0.5)
        }
    }

    private var activeCriteriaRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.parsedQuery.activeBadges, id: \.self) { badge in
                    Text(badge)
                        .font(.face(size: 12.5, weight: .medium))
                        .foregroundStyle(ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(TideTheme.floating.color), in: Capsule())
                }
                if model.filter.activeFilterCount > 0 {
                    Button {
                        TouchFeedback.shared.play(.detent)
                        model.filter = DotJournalSearchEngine.SearchFilter(query: model.filter.query)
                        model.applySearch()
                    } label: {
                        Label(L10n.string("dots.dot_journal.reset_filters", table: .dots), icon: "xmark")
                            .font(.face(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color(TideTheme.controlAccent.color))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(TideTheme.floating.color), in: Capsule())
                    }
                    .buttonStyle(JournalPressStyle())
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 8)
        }
    }

    private func noticeBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(icon: "checkmark.circle")
                .font(.face(size: 13.5, weight: .semibold))
                .foregroundStyle(Color(TideTheme.controlAccent.color))
            Text(message)
                .font(.face(size: 13.5))
                .foregroundStyle(ink)
            Spacer()
            Button {
                model.noticeMessage = nil
            } label: {
                Image(icon: "xmark")
                    .font(.face(size: 12, weight: .semibold))
                    .foregroundStyle(secondary)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 8)
        .background(Color(TideTheme.floating.color))
    }

    // MARK: - Journal List / States

    @ViewBuilder
    private var journalContent: some View {
        if !model.loaded {
            loadingSkeleton
        } else if let error = model.errorMessage, model.entries.isEmpty {
            VStack(spacing: 12) {
                Spacer()
                Image(icon: "exclamationmark.triangle")
                    .font(.face(size: 34, weight: .light))
                    .foregroundStyle(reply)
                Text(error)
                    .font(.face(size: 16, weight: .medium))
                    .foregroundStyle(ink)
                    .multilineTextAlignment(.center)
                Button(L10n.string("dots.dot_journal.retry", table: .dots)) { model.load() }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(TideTheme.controlAccent.color))
                Spacer()
            }
            .padding(.horizontal, 26)
        } else if model.sections.isEmpty {
            emptyState
        } else {
            List {
                ForEach(model.sections) { section in
                    Section {
                        ForEach(section.entries) { entry in
                            Button {
                                TouchFeedback.shared.play(.detent)
                                selectedEntry = entry
                            } label: {
                                JournalRowView(entry: entry)
                            }
                            .buttonStyle(JournalPressStyle())
                            .listRowBackground(paper)
                            .listRowInsets(EdgeInsets(top: 14, leading: 22, bottom: 14, trailing: 22))
                            .listRowSeparatorTint(hairline)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    model.deleteEntry(entry)
                                } label: {
                                    Label(L10n.string("dots.dot_journal.delete", table: .dots), icon: "trash")
                                }
                                Button {
                                    editingEntry = entry
                                    showComposer = true
                                } label: {
                                    Label(L10n.string("dots.dot_journal.edit", table: .dots), icon: "pencil")
                                }
                                .tint(.gray)
                            }
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                Button {
                                    model.toggleFavorite(entry)
                                } label: {
                                    Label(
                                        entry.isFavorite ? L10n.string("dots.dot_journal.unfavorite", table: .dots) : L10n.string("dots.dot_journal.favorite", table: .dots),
                                        icon: entry.isFavorite ? "star.slash" : "star.fill"
                                    )
                                }
                                .tint(.orange)
                            }
                            .peekMenu {
                                func word(_ key: String) -> String { L10n.string(key, table: .dots) }
                                var items = [PaletteItem(word(entry.isFavorite ? "dots.dot_journal.remove_favorite" : "dots.dot_journal.favorite"),
                                                         icon: entry.isFavorite ? "star.slash" : "star") { model.toggleFavorite(entry) },
                                             PaletteItem(word("dots.dot_journal_sheets.edit_entry"), icon: "pencil") { editingEntry = entry; showComposer = true }]
                                if hasNavigableSource(entry) {
                                    items.append(PaletteItem(word("dots.dot_journal.jump_to_source"), icon: "arrow.up.right") { jumpToSource(entry) })
                                }
                                items.append(PaletteItem(word("dots.dot_journal.delete"), icon: "trash", destructive: true) { model.deleteEntry(entry) })
                                return items
                            }
                        }
                    } header: {
                        Text(section.title)
                            .font(.face(size: 13, weight: .semibold))
                            .foregroundStyle(secondary)
                            .textCase(nil)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .refreshable {
                if model.policy.cloudSyncAuthorized {
                    await model.syncNow()
                } else {
                    model.load()
                }
            }
        }
    }

    private var emptyState: some View {
        let isFiltered = model.tab != .all || !model.filter.query.isEmpty || model.filter.activeFilterCount > 0
        return VStack(spacing: 12) {
            Spacer()
            InkDrawing(kind: isFiltered ? .search : .journal, side: 104)
            .accessibilityHidden(true)
            Text(isFiltered
                 ? L10n.string("dots.dot_journal.no_matching_journal_entries", table: .dots)
                 : L10n.string("dots.dot_journal.no_journal_entries_yet", table: .dots))
                .font(Font(TideTheme.serif(24, .regular, .title2)))
                .foregroundStyle(ink)
            Text(isFiltered
                 ? L10n.string("dots.dot_journal.try_adjusting_your_search_or", table: .dots)
                 : L10n.string("dots.dot_journal.meaningful_conversations_research_discover", table: .dots))
                .font(.face(size: 14.5))
                .foregroundStyle(secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            Button {
                if isFiltered {
                    model.tab = .all
                    model.filter = DotJournalSearchEngine.SearchFilter()
                    model.applySearch()
                } else {
                    editingEntry = nil
                    showComposer = true
                }
            } label: {
                Text(isFiltered
                     ? L10n.string("dots.dot_journal.show_all_entries", table: .dots)
                     : L10n.string("dots.dot_journal.write_first_entry", table: .dots))
                    .font(.face(size: 15, weight: .semibold))
                    .padding(.horizontal, 18)
                    .frame(height: 44)
                    .background(Color(TideTheme.ink.color), in: Capsule())
                    .foregroundStyle(Color(TideTheme.paper.color))
            }
            .buttonStyle(JournalPressStyle())
            .padding(.top, 8)
            Spacer()
        }
        .padding(.horizontal, 26)
    }

    private var loadingSkeleton: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(0..<4, id: \.self) { _ in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(hairline)
                        .frame(width: 3, height: 56)
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(hairline)
                            .frame(width: 190, height: 18)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(hairline.opacity(0.6))
                            .frame(maxWidth: .infinity)
                            .frame(height: 14)
                    }
                }
            }
            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
    }

    // MARK: - Helpers

    private func export(markdown: Bool) {
        do {
            let url = try markdown ? model.markdownExportURL() : model.jsonExportURL()
            TouchFeedback.shared.play(.confirm)
            shareItem = JournalShareItem(url: url)
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }

    private func hasNavigableSource(_ entry: DotJournalEntry) -> Bool {
        entry.source.threadId != nil || entry.source.pluginJobId != nil || entry.source.runId != nil
    }

    private func jumpToSource(_ entry: DotJournalEntry) {
        TouchFeedback.shared.play(.journalJump)
        if let threadId = entry.source.threadId {
            model.navigator.openThread?(threadId, entry.source.turnId)
        } else if let jobId = entry.source.pluginJobId {
            model.navigator.openResearch?(jobId, entry.source.pluginKind)
        } else if let runId = entry.source.runId {
            model.navigator.openStudioRun?(runId)
        }
    }
}

// MARK: - Editorial List Row

private struct JournalRowView: View {
    let entry: DotJournalEntry

    private var ink: Color { Color(TideTheme.ink.color) }
    private var reply: Color { Color(TideTheme.reply.color) }
    private var secondary: Color { Color(TideTheme.secondary.color) }
    private var accent: Color { Color(entry.kind.accent.color) }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(accent.opacity(0.35 + entry.importance * 0.65))
                .frame(width: 3)
                .padding(.vertical, 3)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(icon: entry.kind.symbol)
                        .font(.face(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                        .accessibilityHidden(true)
                    Text(entry.kind.title)
                        .font(.face(size: 12.5, weight: .semibold))
                        .foregroundStyle(accent)

                    Spacer(minLength: 6)

                    if entry.syncState == .conflict {
                        Image(icon: "exclamationmark.triangle.fill")
                            .font(.face(size: 12))
                            .foregroundStyle(.orange)
                    }
                    if entry.isFavorite {
                        Image(icon: "star.fill")
                            .font(.face(size: 11.5))
                            .foregroundStyle(.orange)
                    }
                    Text(entry.eventAt.formatted(date: .omitted, time: .shortened))
                        .font(.face(size: 12.5))
                        .monospacedDigit()
                        .foregroundStyle(secondary)
                }

                Text(entry.title)
                    .font(.face(size: 19, weight: .medium, design: .serif))
                    .foregroundStyle(ink)
                    .lineLimit(2)

                Text(entry.summary)
                    .font(.face(size: 14.5, weight: .regular))
                    .foregroundStyle(reply)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    Text(entry.executionEnvironment.shortBadge)
                        .font(.face(size: 11.5, weight: .medium))
                        .foregroundStyle(secondary)

                    Text("·")
                        .foregroundStyle(secondary)

                    Text(entry.importanceTier.title)
                        .font(.face(size: 11.5, weight: .medium))
                        .foregroundStyle(secondary)

                    if !entry.crossReferences.isEmpty {
                        Text("·")
                            .foregroundStyle(secondary)
                        Label("\(entry.crossReferences.count)", icon: "link")
                            .font(.face(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(secondary)
                    }

                    if !entry.tags.isEmpty {
                        Spacer(minLength: 4)
                        Text("#" + entry.tags.prefix(2).joined(separator: "  #"))
                            .font(.face(size: 11.5))
                            .foregroundStyle(secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.top, 2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Detail View

struct DotJournalDetailView: View {
    let entry: DotJournalEntry
    @State var model: DotJournalViewModel
    let onEdit: (DotJournalEntry) -> Void
    let onDeleted: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @State private var shareItem: JournalShareItem?

    private var liveEntry: DotJournalEntry {
        model.entries.first { $0.id == entry.id } ?? entry
    }

    private var paper: Color { Color(TideTheme.paper.color) }
    private var ink: Color { Color(TideTheme.ink.color) }
    private var reply: Color { Color(TideTheme.reply.color) }
    private var secondary: Color { Color(TideTheme.secondary.color) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 8) {
                    Label(liveEntry.kind.title, icon: liveEntry.kind.symbol)
                        .font(.face(size: 13, weight: .semibold))
                        .foregroundStyle(Color(liveEntry.kind.accent.color))
                    Spacer()
                    if liveEntry.sensitivity == .localOnlyPrivate || liveEntry.sensitivity == .redacted {
                        Label(
                            liveEntry.sensitivity == .localOnlyPrivate
                                ? L10n.string("dots.dot_journal.local_only", table: .dots)
                                : L10n.string("dots.dot_journal.redacted", table: .dots),
                            icon: "lock.shield"
                        )
                        .font(.face(size: 12, weight: .medium))
                        .foregroundStyle(secondary)
                    }
                }

                Text(liveEntry.title)
                    .font(.face(size: 27, weight: .semibold, design: .serif))
                    .foregroundStyle(ink)
                    .fixedSize(horizontal: false, vertical: true)

                if liveEntry.syncState == .conflict, let conflict = liveEntry.conflictSnapshot {
                    conflictCard(conflict)
                }

                Text(liveEntry.body)
                    .font(.face(size: 17.5, weight: .regular, design: .serif))
                    .foregroundStyle(ink)
                    .lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true)

                if !liveEntry.tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(liveEntry.tags, id: \.self) { tag in
                                Text("#\(tag)")
                                    .font(.face(size: 13, weight: .medium))
                                    .foregroundStyle(reply)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color(TideTheme.floating.color), in: Capsule())
                            }
                        }
                    }
                }

                if liveEntry.source.threadId != nil || liveEntry.source.pluginJobId != nil || liveEntry.source.runId != nil {
                    Button {
                        TouchFeedback.shared.play(.journalJump)
                        if let threadId = liveEntry.source.threadId {
                            model.navigator.openThread?(threadId, liveEntry.source.turnId)
                        } else if let jobId = liveEntry.source.pluginJobId {
                            model.navigator.openResearch?(jobId, liveEntry.source.pluginKind)
                        } else if let runId = liveEntry.source.runId {
                            model.navigator.openStudioRun?(runId)
                        }
                    } label: {
                        HStack {
                            Label(
                                liveEntry.source.threadId != nil
                                    ? L10n.string("dots.dot_journal.open_original_conversation", table: .dots)
                                    : liveEntry.source.pluginJobId != nil
                                    ? L10n.string("dots.dot_journal.open_research_report", table: .dots)
                                    : L10n.string("dots.dot_journal.open_task_run", table: .dots),
                                icon: "arrow.up.right.square"
                            )
                            .font(.face(size: 15, weight: .semibold))
                            Spacer()
                            Image(icon: "chevron.forward")
                                .font(.face(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(Color(TideTheme.controlAccent.color))
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .background(Color(TideTheme.floating.color), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(JournalPressStyle())
                }

                if !liveEntry.crossReferences.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.string("dots.dot_journal.cross_references", table: .dots))
                            .font(.face(size: 17, weight: .semibold, design: .serif))
                            .foregroundStyle(ink)

                        ForEach(liveEntry.crossReferences) { ref in
                            HStack(spacing: 12) {
                                Image(icon: ref.targetKind.symbol)
                                    .font(.face(size: 15, weight: .medium))
                                    .foregroundStyle(Color(TideTheme.controlAccent.color))
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ref.title)
                                        .font(.face(size: 14.5, weight: .medium))
                                        .foregroundStyle(ink)
                                    Text(ref.targetKind.title)
                                        .font(.face(size: 12.5))
                                        .foregroundStyle(secondary)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .padding(.top, 6)
                }

                Divider()
                    .overlay(Color(TideTheme.line.color))

                metadataGrid
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
        }
        .background(paper.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    model.toggleFavorite(liveEntry)
                } label: {
                    Image(icon: liveEntry.isFavorite ? "star.fill" : "star")
                        .foregroundStyle(liveEntry.isFavorite ? .orange : ink)
                }
                .accessibilityLabel(L10n.string("accessibility.dot_journal.favorite", table: .accessibility))

                Button {
                    onEdit(liveEntry)
                } label: {
                    Image(icon: "pencil")
                }
                .accessibilityLabel(L10n.string("accessibility.dot_journal.edit", table: .accessibility))

                Button {
                    let md = DotJournalStore.exportMarkdown(entries: [liveEntry], dotName: model.subject.name)
                    let url = FileManager.default.temporaryDirectory.appending(path: "Journal-\(liveEntry.id.uuidString.prefix(8)).md")
                    if (try? Data(md.utf8).write(to: url, options: .atomic)) != nil {
                        shareItem = JournalShareItem(url: url)
                    }
                } label: {
                    Image(icon: "square.and.arrow.up")
                }
                .accessibilityLabel(L10n.string("accessibility.dot_journal.export", table: .accessibility))

                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Image(icon: "trash")
                }
                .accessibilityLabel(L10n.string("accessibility.dot_journal.delete", table: .accessibility))
            }
        }
        .confirmationDialog(
            L10n.string("dots.dot_journal.delete_this_journal_entry", table: .dots),
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button(L10n.string("dots.dot_journal.delete_permanently", table: .dots), role: .destructive) {
                model.deleteEntry(liveEntry)
                onDeleted()
                dismiss()
            }
        }
        .sheet(item: $shareItem) { item in
            ActivityShareSheet(url: item.url)
        }
    }

    private func conflictCard(_ conflict: DotJournalConflictSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L10n.string("dots.dot_journal.sync_conflict_detected", table: .dots), icon: "exclamationmark.triangle.fill")
                .font(.face(size: 14, weight: .semibold))
                .foregroundStyle(.orange)
            Text(L10n.format("dots.dot_journal.cloud_revision_v", table: .dots, String(describing: conflict.remoteVersion), String(describing: conflict.remoteTitle)))
                .font(.face(size: 13.5))
                .foregroundStyle(reply)
            HStack(spacing: 10) {
                Button(L10n.string("dots.dot_journal.keep_local", table: .dots)) {
                    model.resolveConflict(liveEntry, resolution: .keepLocal)
                }
                .buttonStyle(.bordered)
                Button(L10n.string("dots.dot_journal.use_cloud", table: .dots)) {
                    model.resolveConflict(liveEntry, resolution: .useCloud)
                }
                .buttonStyle(.bordered)
                Button(L10n.string("dots.dot_journal.merge", table: .dots)) {
                    model.resolveConflict(liveEntry, resolution: .mergeBoth)
                }
                .buttonStyle(.borderedProminent)
            }
            .font(.face(size: 13, weight: .semibold))
        }
        .padding(14)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var metadataGrid: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("dots.dot_journal.provenance_metadata", table: .dots))
                .font(.face(size: 13, weight: .semibold))
                .foregroundStyle(secondary)
            metaRow(L10n.string("dots.dot_journal.event_time", table: .dots), liveEntry.eventAt.formatted(date: .abbreviated, time: .shortened))
            metaRow(L10n.string("dots.dot_journal.recorded", table: .dots), liveEntry.createdAt.formatted(date: .abbreviated, time: .shortened))
            metaRow(L10n.string("dots.dot_journal_sheets.environment", table: .dots), liveEntry.executionEnvironment.label)
            if let modelID = liveEntry.modelIdentifier, !modelID.isEmpty {
                metaRow(L10n.string("dots.dot_journal.model", table: .dots), modelID)
            }
            metaRow(L10n.string("dots.dot_journal.source", table: .dots), liveEntry.source.kind.title)
            metaRow(L10n.string("dots.dot_journal_sheets.importance", table: .dots), String(format: "%.0f%% · %@", liveEntry.importance * 100, liveEntry.importanceTier.title))
            metaRow(L10n.string("dots.dot_journal.confidence", table: .dots), String(format: "%.0f%%", liveEntry.confidence * 100))
            metaRow(L10n.string("dots.dot_journal.revision", table: .dots), "v\(liveEntry.version)")
        }
    }

    private func metaRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.face(size: 13.5))
                .foregroundStyle(secondary)
            Spacer()
            Text(value)
                .font(.face(size: 13.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(ink)
                .multilineTextAlignment(.trailing)
        }
    }
}
