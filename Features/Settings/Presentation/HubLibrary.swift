import SwiftUI

// MARK: - Installed Models (Personal Intelligence Library)

struct HubInstalledView: View {
    let store: HubStore
    let onExplore: () -> Void
    let onOpenStudio: (LocalModel) -> Void
    let onOpenDetail: (String) -> Void
    let onActivated: () -> Void

    enum Filter: String, CaseIterable, Identifiable {
        case all, favorites, vision, reasoning, attention
        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: L10n.string("All", table: .common)
            case .favorites: L10n.string("hub.filter.favorites", table: .settings)
            case .vision: HubRanking.Focus.vision.label
            case .reasoning: HubRanking.Focus.reasoning.label
            case .attention: L10n.string("hub.filter.attention", table: .settings)
            }
        }
    }

    enum Sort: String, CaseIterable, Identifiable {
        case recent, name, size, speed
        var id: String { rawValue }
        var label: String {
            switch self {
            case .recent: L10n.string("hub.sort.recent", table: .settings)
            case .name: L10n.string("hub.sort.name", table: .settings)
            case .size: L10n.string("Size", table: .common)
            case .speed: L10n.string("hub.sort.speed", table: .settings)
            }
        }
    }

    private enum ConfirmAction: Identifiable {
        case remove([LocalModel])
        case clearCache
        var id: String { title }
        var title: String {
            switch self {
            case .remove(let models): L10n.format("intelligence.hub.remove", table: .intelligence, models.count.formatted())
            case .clearCache: L10n.string("intelligence.hub.clear", table: .intelligence)
            }
        }
        var buttonTitle: String {
            if case .remove = self { return L10n.string("Delete", table: .common) }
            return title
        }
        var detail: String {
            switch self {
            case .remove(let models): models.map(\.file).joined(separator: "\n")
            case .clearCache: L10n.string("intelligence.hub.cache", table: .intelligence)
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var availableWidth: CGFloat = 0
    @State private var viewportHeight: CGFloat = 0
    @State private var searchText = ""
    @State private var activeFilter: Filter = .all
    @State private var activeSort: Sort = .recent
    @State private var selecting = false
    @State private var selectedDigests: Set<String> = []
    @State private var confirmation: ConfirmAction?
    @State private var inspectedModel: LocalModel?
    @State private var showingInspector = false
    @State private var verifyingDigest: String?

    private var wide: Bool { availableWidth >= 700 && typeSize <= .xLarge }
    private var columnWidth: CGFloat { min(352, max(224, availableWidth * 0.34)) }
    private var deviceHardware: String { DeviceProfile().hardware }

    private var updateDigests: Set<String> {
        Set(store.updateChanges.filter { $0.kind == .weights || $0.kind == .revision }.map(\.current.digest))
    }

    private var filteredModels: [LocalModel] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = store.installed.filter { model in
            let matchesQuery: Bool
            if query.isEmpty {
                matchesQuery = true
            } else {
                let info = HubModelPresentation.present(model)
                matchesQuery = info.title.lowercased().contains(query)
                    || model.repo.lowercased().contains(query)
                    || model.quant.lowercased().contains(query)
            }
            guard matchesQuery else { return false }
            switch activeFilter {
            case .all: return true
            case .favorites: return store.favorites.contains(model.repo) || store.favorites.contains(model.digest)
            case .vision: return model.vision != nil || model.adapter
            case .reasoning: return model.repo.lowercased().contains("r1") || model.repo.lowercased().contains("reason") || model.repo.lowercased().contains("think") || model.repo.lowercased().contains("qwen3")
            case .attention: return model.invalid || !model.verified || model.issue != nil || updateDigests.contains(model.digest)
            }
        }

        let activeDigest = store.activeModel?.digest
        return filtered.sorted { lhs, rhs in
            if lhs.digest == rhs.digest { return false }
            if lhs.digest == activeDigest { return true }
            if rhs.digest == activeDigest { return false }
            switch activeSort {
            case .recent:
                let ld = lhs.report?.date ?? .distantPast
                let rd = rhs.report?.date ?? .distantPast
                if ld != rd { return ld > rd }
                return lhs.size > rhs.size
            case .name:
                return HubModelPresentation.normalizeName(repoID: lhs.repo).title
                    .localizedCaseInsensitiveCompare(HubModelPresentation.normalizeName(repoID: rhs.repo).title) == .orderedAscending
            case .size:
                return lhs.size > rhs.size
            case .speed:
                let ls = lhs.report?.speed ?? -1
                let rs = rhs.report?.speed ?? -1
                if ls != rs { return ls > rs }
                return lhs.size < rhs.size
            }
        }
    }

    var body: some View {
        let margin = hubMargin(availableWidth)
        Group {
            if wide {
                HStack(alignment: .top, spacing: 24) {
                    ScrollView {
                        overview
                            .padding(.top, 16).padding(.bottom, 32)
                    }
                    .frame(width: columnWidth)
                    Divider().opacity(0.5)
                    ScrollView {
                        library.padding(.top, 12).padding(.bottom, 32)
                    }
                }
                .padding(.horizontal, margin)
                .frame(maxWidth: 1260)
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if !store.installed.isEmpty || store.storage?.hubTotal ?? 0 > 0 {
                            overview
                        }
                        library
                    }
                    .padding(.horizontal, margin)
                    .padding(.top, 14).padding(.bottom, 32)
                    .frame(maxWidth: 680, alignment: .topLeading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        .background(SheetKit.paper.ignoresSafeArea())
        .scrollEdgeEffectHidden(true, for: .top).scrollEdgeEffectStyle(.soft, for: .bottom)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            if size.width > 0 { availableWidth = size.width }
            if size.height > 0 { viewportHeight = size.height }
        }
        .inspector(isPresented: $showingInspector) {
            if let inspectedModel {
                modelInspector(inspectedModel)
                    .inspectorColumnWidth(min: 300, ideal: 350, max: 400)
            }
        }
        .alert(item: $confirmation) { action in
            Alert(
                title: Text(action.title),
                message: Text(action.detail),
                primaryButton: .destructive(Text(action.buttonTitle)) { execute(action) },
                secondaryButton: .cancel(Text(L10n.string("Cancel", table: .common)))
            )
        }
        .onAppear {
            store.syncInstalledAndActive()
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: wide ? 26 : 16) {
            if let active = store.activeModel { activeRuntime(active) }
            if let snapshot = store.storage {
                HubStorageBarView(snapshot: snapshot, expandedByDefault: wide) {
                    confirmation = .clearCache
                }
            }
            if !store.installed.isEmpty { updatesRow }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var library: some View {
        if store.installed.isEmpty {
            emptyLibraryView.frame(minHeight: max(330, viewportHeight * 0.74))
        } else {
            VStack(alignment: .leading, spacing: 12) {
                controlsStrip
                if selecting { selectionBar }
                modelsSection
            }
        }
    }

    private func activeRuntime(_ model: LocalModel) -> some View {
        let info = HubModelPresentation.present(model)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HubBrandIcon(family: info.family, size: 44)
                Text(L10n.string("hub.installed.active_model", table: .settings))
                    .font(.face(.subheadline, .medium)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Menu {
                    Button {
                        HubHaptics.selectModel()
                        onOpenStudio(model)
                    } label: {
                        Label(L10n.string("hub.action.open_studio", table: .settings), icon: "slider.horizontal.3")
                    }
                    Button {
                        store.unloadActiveModel()
                        showFeedback(L10n.string("hub.installed.unloaded", table: .settings), isError: false)
                    } label: {
                        Label(L10n.string("hub.action.unload_memory", table: .settings), icon: "memorychip")
                    }
                } label: {
                    Mark(name: "ellipsis", size: 19).frame(width: 44, height: 44).contentShape(Circle())
                }
                .buttonStyle(.plain).foregroundStyle(SheetKit.ink)
                .accessibilityLabel(L10n.string("More", table: .common))
            }
            Button {
                HubHaptics.selectModel()
                onOpenStudio(model)
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    Text(info.title).font(.hubSerif(wide ? 27 : 24, .title2))
                        .fixedSize(horizontal: false, vertical: true)
                    Text([model.quant, DeviceProfile.size(model.size), measuredSpeedText(model)]
                        .compactMap { $0 }.joined(separator: "  ·  "))
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hub.active.studio")
            .accessibilityHint(L10n.string("hub.action.open_studio", table: .settings))
        }
    }

    // Search, selection and sorting stay beside the files. A second navigation
    // toolbar would displace the three destinations on compact iPhones.
    private var controlsStrip: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(hubLabel("installed")).font(.hubSerif(22)).accessibilityAddTraits(.isHeader)
                Text(store.installed.count.formatted()).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Image(icon: "arrow.up.arrow.down")
                    .font(.face(.body, .medium)).frame(width: 44, height: 44)
                    .unfolds(L10n.string("hub.sort.title", table: .settings), selection: $activeSort) {
                        ForEach(Sort.allCases) { option in Text(option.label).tag(option) }
                    }
                    .accessibilityLabel(L10n.string("hub.sort.title", table: .settings))
                    .accessibilityValue(activeSort.label)
                Button {
                    HubHaptics.filterDetent()
                    withAnimation(reduced ? nil : .snappy(duration: 0.26)) {
                        selectedDigests.removeAll()
                        selecting.toggle()
                    }
                } label: {
                    Text(L10n.string(selecting ? "Done" : "Edit", table: .common))
                        .font(.face(.subheadline, .semibold)).frame(minWidth: 44, minHeight: 44)
                }.buttonStyle(.plain).accessibilityIdentifier("hub.library.edit")
            }
            if store.installed.count >= 3 || !searchText.isEmpty {
                HStack(spacing: 10) {
                    Image(icon: "magnifyingglass").font(.body).foregroundStyle(.secondary)
                    TextField(L10n.string("hub.installed.search_placeholder", table: .settings), text: $searchText)
                        .textFieldStyle(.plain).font(.body)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.search).accessibilityIdentifier("hub.library.search")
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(icon: "xmark.circle.fill").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.string("Clear", table: .common))
                    }
                }
                .padding(.leading, 16).padding(.trailing, searchText.isEmpty ? 16 : 5)
                .frame(minHeight: 46)
                .modifier(GlassShape(shape: Capsule()))
            }
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(Filter.allCases) { filter in
                            let chosen = activeFilter == filter
                            Button {
                                HubHaptics.filterDetent()
                                withAnimation(reduced ? nil : .smooth(duration: 0.21)) {
                                    activeFilter = filter
                                    reader.scrollTo(filter.id, anchor: .center)
                                }
                            } label: {
                                Text(filter.label)
                                    .font(.face(.subheadline, chosen ? .semibold : .medium))
                                    .foregroundStyle(chosen ? Color.primary : Color.secondary)
                                    .fixedSize().frame(minWidth: 44, minHeight: 44)
                                    .overlay(alignment: .bottom) {
                                        if chosen { Capsule().fill(Color.hubAccent).frame(height: 3) }
                                    }.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                            .accessibilityIdentifier("hub.library.filter." + filter.id)
                            .id(filter.id)
                        }
                    }
                }
            }
        }
        .onChange(of: activeFilter) { selectedDigests.removeAll() }
        .onChange(of: searchText) { selectedDigests.removeAll() }
    }

    // MARK: - Multi-Select Batch Delete Bar

    private var selectionBar: some View {
        let removable = filteredModels.filter { !store.isProtected($0) }
        let targets = removable.filter { selectedDigests.contains($0.digest) }
        return HStack(spacing: 12) {
            Button(L10n.string("intelligence.hub.select", table: .intelligence)) {
                HubHaptics.filterDetent()
                selectedDigests = Set(removable.map(\.digest))
            }
            .font(.face(.subheadline,.medium))

            Spacer()

            Button(role: .destructive) {
                confirmation = .remove(targets)
            } label: {
                Label(
                    "\(targets.count) · \(DeviceProfile.size(targets.reduce(0) { $0 + $1.size }))",
                    icon: "trash"
                )
                .font(.face(.subheadline,.semibold))
            }
            .disabled(targets.isEmpty)
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 4)
    }

    // MARK: - Installed Model List

    @ViewBuilder
    private var modelsSection: some View {
        let rows = filteredModels
        if rows.isEmpty {
            VStack(spacing: 10) {
                Text(L10n.string("hub.installed.no_matches", table: .settings))
                    .font(.headline)
                Button(L10n.string("hub.action.reset_filters", table: .settings)) {
                    HubHaptics.filterDetent()
                    searchText = ""
                    activeFilter = .all
                }
                .font(.face(.subheadline,.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows, id: \.digest) { model in
                    installedRow(model)
                    if model.digest != rows.last?.digest {
                        Divider()
                            .padding(.leading, 64)
                    }
                }
            }
        }
    }

    private func installedRow(_ model: LocalModel) -> some View {
        let info = HubModelPresentation.present(model)
        let isProtected = store.isProtected(model)
        let isActive = store.activeModel?.digest == model.digest
        let isVerifying = verifyingDigest == model.digest
        let hasUpdate = updateDigests.contains(model.digest)
        let isFavorite = store.favorites.contains(model.repo) || store.favorites.contains(model.digest)
        let status = modelStatus(model, isActive: isActive, isVerifying: isVerifying, hasUpdate: hasUpdate)

        let row = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        return row {
            Button {
                if selecting {
                    guard !isProtected else { return }
                    HubHaptics.filterDetent()
                    if !selectedDigests.insert(model.digest).inserted {
                        selectedDigests.remove(model.digest)
                    }
                } else {
                    HubHaptics.selectModel()
                    onOpenStudio(model)
                }
            } label: {
                HStack(spacing: 13) {
                    if selecting {
                        Image(icon: isProtected ? "lock.fill" : (selectedDigests.contains(model.digest) ? "checkmark.circle.fill" : "circle"))
                            .font(.title3)
                            .foregroundStyle(selectedDigests.contains(model.digest) ? Color.hubAccent : Color.secondary)
                            .frame(width: 38).accessibilityHidden(true)
                    } else {
                        HubBrandIcon(family: info.family, size: wide ? 44 : 38)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(info.title)
                                .font(.hubSerif(19))
                                .foregroundStyle(.primary)
                                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                                .multilineTextAlignment(.leading)
                            if isFavorite {
                                Image(icon: "star.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                        }

                        Text("\(info.developer) · \(model.quant) · \(DeviceProfile.size(model.size))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 6) {
                            Circle()
                                .fill(status.color)
                                .frame(width: 6, height: 6)
                            Text(status.label)
                                .font(.face(.caption,.medium))
                                .foregroundStyle(status.color)
                            if let speed = measuredSpeedText(model) {
                                Text("·")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                Text(speed)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hub.installed." + model.digest)
            .accessibilityAddTraits(selectedDigests.contains(model.digest) ? .isSelected : [])
            .disabled(selecting && isProtected)

            if !selecting {
                rowTrailingControl(model, isActive: isActive, isVerifying: isVerifying)
            }
        }
        .padding(.vertical, 13)
        .peekMenu {
            func word(_ key: String) -> String { L10n.string(key, table: .settings) }
            var items = [PaletteItem]()
            if !model.adapter && !model.invalid && model.issue == nil {
                items.append(isActive ? PaletteItem(word("hub.action.unload_memory"), icon: "memorychip") {
                    store.unloadActiveModel()
                    showFeedback(word("hub.installed.unloaded"), isError: false)
                } : PaletteItem(word("hub.action.set_active"), icon: "checkmark.circle") { activate(model) })
            }
            items += [PaletteItem(word("hub.action.open_studio"), icon: "slider.horizontal.3") { HubHaptics.selectModel(); onOpenStudio(model) },
                      PaletteItem(word(isFavorite ? "hub.action.unfavorite" : "hub.action.favorite"), icon: isFavorite ? "star.slash" : "star") { store.toggleFavorite(model.repo) },
                      PaletteItem(word("hub.action.verify_integrity"), icon: "checkmark.shield") { runIntegrityCheck(model) }]
            if model.origin == nil { items.insert(PaletteItem(word("hub.action.view_details"), icon: "doc.text.magnifyingglass") { HubHaptics.selectModel(); onOpenDetail(model.repo) }, at: items.count - 2) }
            if wide {
                items.append(PaletteItem(hubLabel("inspect"), icon: "sidebar.right") {
                    HubHaptics.selectModel()
                    inspectedModel = model
                    showingInspector = true
                })
            }
            if !isProtected { items.append(PaletteItem(word("settings.model_hub.delete_model"), icon: "trash", destructive: true) { confirmation = .remove([model]) }) }
            return items
        }
    }

    @ViewBuilder
    private func rowTrailingControl(_ model: LocalModel, isActive: Bool, isVerifying: Bool) -> some View {
        HStack(spacing: 6) {
            if isVerifying {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 66, height: 32)
            } else if isActive {
                Image(icon: "checkmark.circle.fill").foregroundStyle(Color.hubAccent)
                    .frame(width: 44, height: 44).accessibilityHidden(true)
            } else if model.invalid || !model.verified {
                Button {
                    runIntegrityCheck(model)
                } label: {
                    Text(L10n.string("hub.action.verify", table: .settings))
                        .font(.face(.caption,.semibold))
                        .foregroundStyle(Color.orange)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 32)
                        .hubGlassCapsule(interactive: true, tint: Color.orange.opacity(0.24))
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if !model.adapter && model.issue == nil {
                Button {
                    activate(model)
                } label: {
                    Text(L10n.string("hub.action.use", table: .settings))
                        .font(.face(.caption,.semibold))
                        .foregroundStyle(Color.primary)
                        .padding(.horizontal, 15)
                        .frame(minHeight: 32)
                        .hubGlassCapsule(interactive: true)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if wide {
                Button {
                    HubHaptics.filterDetent()
                    inspectedModel = model
                    showingInspector = true
                } label: {
                    Image(icon: "info.circle")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hubLabel("inspect"))
            }
        }
    }

    // MARK: - iPad Inspector (Reuses Read-Only StudioCompatibility Without Touching Studio)

    private func modelInspector(_ model: LocalModel) -> some View {
        let info = HubModelPresentation.present(model)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    HubBrandIcon(family: info.family, size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.title).font(.headline)
                        Text("\(info.developer) · \(model.quant)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                StudioCompatibility(model: model, installed: true)

                VStack(spacing: 10) {
                    Button {
                        showingInspector = false
                        onOpenStudio(model)
                    } label: {
                        Text(L10n.string("hub.action.open_studio", table: .settings))
                            .font(.face(.subheadline,.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Color.hubAccent)

                    if model.origin == nil {
                    Button {
                        showingInspector = false
                        onOpenDetail(model.repo)
                    } label: {
                        Text(L10n.string("hub.action.view_details", table: .settings))
                            .font(.face(.subheadline,.medium))
                            .frame(maxWidth: .infinity)
                            .frame(height: 38)
                    }
                    .buttonStyle(.glass)
                    }
                }
            }
            .padding(20)
        }
    }

    private var updatesRow: some View {
        Button { store.push(.updates, on: .installed) } label: {
            HStack(spacing: 12) {
                Mark(name: "arrow.triangle.2.circlepath", size: 20)
                VStack(alignment: .leading, spacing: 4) {
                    Text(hubLabel("updates")).font(.hubSerif(19))
                    Text(store.updateLine).font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Mark(name: "chevron.forward", size: 14).foregroundStyle(SheetKit.soft)
            }
            .multilineTextAlignment(.leading).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("hub.library.updates")
    }

    // MARK: - Empty State

    private var emptyLibraryView: some View {
        VStack(spacing: 16) {
            HubEmptyStateView(
                symbol: "square.stack.3d.up",
                title: hubLabel("beginTitle"),
                message: hubLabel("beginBody"),
                accent: Color.hubAccent,
                actionTitle: hubLabel("choose"),
                actionSymbol: "sparkles",
                action: onExplore
            )
        }
    }

    // MARK: - Helpers & Actions

    private func modelStatus(_ model: LocalModel, isActive: Bool, isVerifying: Bool, hasUpdate: Bool) -> (label: String, color: Color) {
        if isVerifying {
            return (L10n.string("Verifying SHA-256…", table: .common), .secondary)
        }
        if model.invalid {
            return (L10n.string("hub.status.integrity_failed", table: .settings), .red)
        }
        if model.issue != nil {
            return (L10n.string("Incompatible", table: .common), .red)
        }
        if !model.verified {
            return (L10n.string("hub.status.needs_verification", table: .settings), .orange)
        }
        if isActive {
            return (L10n.string("hub.status.active_ready", table: .settings), .green)
        }
        if hasUpdate {
            return (L10n.string("hub.status.update_available", table: .settings), .hubAccent)
        }
        return (L10n.string("hub.status.verified_ready", table: .settings), .secondary)
    }

    private func measuredSpeedText(_ model: LocalModel) -> String? {
        guard let run = model.report, run.machine == deviceHardware, let speed = run.speed, speed.isFinite, speed > 0 else {
            return nil
        }
        return "\(speed.formatted(.number.precision(.fractionLength(1)))) tok/s"
    }

    private func activate(_ model: LocalModel) {
        if let message = store.activateModel(model, onActivated: onActivated) {
            showFeedback(message, isError: false)
            onOpenStudio(model)
        }
    }

    private func runIntegrityCheck(_ model: LocalModel) {
        HubHaptics.selectModel()
        verifyingDigest = model.digest
        store.verifyIntegrity(model) { error in
            verifyingDigest = nil
            if let error {
                showFeedback(error, isError: true)
            } else {
                showFeedback(L10n.string("SHA-256 verified", table: .common), isError: false)
            }
        }
    }

    private func execute(_ action: ConfirmAction) {
        switch action {
        case .clearCache:
            store.clearCatalogCache()
            showFeedback(L10n.string("hub.installed.cache_cleared", table: .settings), isError: false)
        case .remove(let targets):
            if let error = store.deleteModels(targets) {
                showFeedback(error, isError: true)
            } else {
                selecting = false
                selectedDigests.removeAll()
                if let inspectedModel, targets.contains(where: { $0.digest == inspectedModel.digest }) {
                    showingInspector = false
                }
            }
        }
    }

    private func showFeedback(_ message: String, isError: Bool) { TideNotice.say(message, kind: isError ? .failed : .done) }
}

// MARK: - Downloads & Transfer Queue (Single Source of Truth)

struct HubDownloadsView: View {
    let store: HubStore
    let onExplore: () -> Void
    let onOpenStudio: (LocalModel) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @State private var availableWidth: CGFloat = 0
    @State private var viewportHeight: CGFloat = 0
    @State private var confirmCancelModel: LocalModel?

    @Environment(\.dynamicTypeSize) private var typeSize
    private var wide: Bool { availableWidth >= 700 && typeSize <= .xLarge }
    private var hasWork: Bool {
        store.transfer.model != nil || store.transfer.error != nil || !store.downloadQueue.isEmpty
            || TorrentJob.shared.magnet != nil || HubMeshTransfers.any
    }

    private var hasList: Bool { !store.downloadQueue.isEmpty || !store.receipts.isEmpty }

    @ViewBuilder private var packages: some View {
        let available = store.installed.filter { $0.verified && !$0.adapter }
        if !available.isEmpty {
            DisclosureGroup("Core ML") {
                ForEach(available,id:\.digest) { item in
                    InferenceSettingsLink(model:item,showModel:true)
                }
            }
        }
    }

    // The current transfer stays in view while browsing older receipts.
    var body: some View {
        let margin = hubMargin(availableWidth)
        Group {
            if wide {
                HStack(alignment: .top, spacing: 24) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 26) {
                            if hasWork && hasList { transfers }
                            if let snapshot = store.storage {
                                HubStorageBarView(snapshot: snapshot, expandedByDefault: !hasWork || !hasList)
                            }
                            if (hasWork && !hasList) || (!hasWork && hasList) { browse }
                        }
                        .padding(.top, 18).padding(.bottom, 32)
                    }
                    .frame(width: min(410, availableWidth * (hasWork ? 0.42 : 0.34)))
                    Divider().opacity(0.5)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            if !store.downloadQueue.isEmpty { queuedSection }
                            if !store.receipts.isEmpty { historySection }
                        packages
                            if !hasWork && store.receipts.isEmpty { empty }
                            if hasWork && !hasList { transfers }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 18).padding(.bottom, 32)
                    }
                }
                .padding(.horizontal, margin)
                .frame(maxWidth: 1260)
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        if hasWork { transfers }
                        if !store.downloadQueue.isEmpty { queuedSection }
                        if !store.receipts.isEmpty { historySection }
                        packages
                        if !hasWork && store.receipts.isEmpty { empty }
                        else if !hasWork { browse }
                    }
                    .frame(maxWidth: 620, alignment: .topLeading)
                    .padding(.horizontal, margin)
                    .padding(.top, 14).padding(.bottom, 32)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdgeEffectHidden(true, for: .top).scrollEdgeEffectStyle(.soft, for: .bottom)
        .onAppear { store.syncInstalledAndActive() }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            if size.width > 0 { availableWidth = size.width }
            if size.height > 0 { viewportHeight = size.height }
        }
        .alert(
            L10n.string("Cancel transfer", table: .common),
            isPresented: Binding(
                get: { confirmCancelModel != nil },
                set: { if !$0 { confirmCancelModel = nil } }
            ),
            presenting: confirmCancelModel
        ) { _ in
            Button(L10n.string("Cancel transfer", table: .common), role: .destructive) {
                HubHaptics.errorRecovery()
                store.cancelActiveDownload()
                confirmCancelModel = nil
            }
            Button(L10n.string("Cancel", table: .common), role: .cancel) {
                confirmCancelModel = nil
            }
        } message: { model in
            Text(model.file)
        }
    }

    private var empty: some View {
        HubEmptyStateView(symbol: "arrow.down.circle",
                          title: L10n.string("intelligence.hub.idle", table: .intelligence),
                          message: hubLabel("idleBody"), actionTitle: hubLabel("choose"), action: onExplore)
            .frame(minHeight: max(330, viewportHeight * 0.74))
    }

    private var browse: some View {
        Button(action: onExplore) {
            Label(hubLabel("choose"), icon: "magnifyingglass")
                .font(.face(.subheadline, .medium))
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.glass)
        .accessibilityIdentifier("hub.transfers.explore")
    }

    @ViewBuilder private var transfers: some View {
        if TorrentJob.shared.magnet != nil { HubTorrentCard() }
        HubMeshTransfers()
        if let model = store.transfer.model {
            activeTransferSection(model)
        } else if let error = store.transfer.error {
            errorNoticeCard(error)
        }
    }

    // MARK: - Active transfer

    private func activeTransferSection(_ model: LocalModel) -> some View {
        let info = HubModelPresentation.present(model)
        let snap = store.transfer
        let pct = HubFormat.integerPercent(snap.progress)
        let progress = snap.progress.isFinite ? min(1, max(0, snap.progress)) : 0
        let downloadedBytes = progress == 1 ? model.size : Int64(Double(model.size) * progress)
        let remainingBytes = max(0, model.size - downloadedBytes)
        let onAccent = Color.hubAccentForeground(for: scheme)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.string("hub.downloads.active_now", table: .settings))
                    .font(.hubSerif(21))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if snap.running && !snap.verifying && snap.threads > 1 {
                    HStack(spacing: 4) {
                        Image(icon: "bolt.fill")
                            .font(.face(size: 10, weight: .bold))
                        Text("\(snap.threads)×")
                            .font(.face(.caption2,.bold).monospacedDigit())
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                }
            }

            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    HubBrandIcon(family: info.family, size: 42)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(info.title)
                            .font(.hubSerif(20))
                            .fixedSize(horizontal: false, vertical: true)
                        Text("\(info.developer) · \(model.quant)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 5) {
                            Circle()
                                .fill(snap.error != nil ? Color.orange : (snap.verifying ? Color.hubAccent : (snap.running ? Color.green : Color.secondary)))
                                .frame(width: 6, height: 6)
                            Text(transferStatusText(snap))
                                .font(.face(.caption,.medium))
                                .foregroundStyle(snap.error != nil ? Color.orange : Color.secondary)
                        }
                    }
                }
                HStack(alignment: .firstTextBaseline) {
                    if !snap.verifying {
                        Text(pct)
                            .font(.face(size: 28, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(reduced ? .identity : .numericText())
                    } else {
                        ProgressView()
                            .controlSize(.regular)
                    }
                    Spacer(minLength: 6)
                    Text("\(DeviceProfile.size(downloadedBytes)) / \(DeviceProfile.size(model.size))")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }

                HubLiquidGlassProgressBar(
                    progress: progress,
                    tint: snap.error != nil ? .orange : .hubAccent,
                    height: 14,
                    active: snap.running && !snap.verifying,
                    indeterminate: snap.verifying
                )

                HStack(spacing: 10) {

                    if let rate = snap.rate, rate.isFinite, rate > 0, rate < Double(Int64.max), snap.running, !snap.verifying {
                        Text("\(DeviceProfile.size(Int64(rate)))/s")
                            .font(.face(.caption,.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                    }
                    if let eta = snap.remaining, eta.isFinite, eta >= 1, eta < Double(Int.max), snap.running, !snap.verifying {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(Duration.seconds(Int(eta.rounded())).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else if remainingBytes > 0 && !snap.running && !snap.verifying {
                        Text("\(DeviceProfile.size(remainingBytes)) \(L10n.string("hub.downloads.remaining", table: .settings))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                if let error = snap.error {
                    HStack(spacing: 8) {
                        Image(icon: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                // Native Liquid Glass controls grouped inside GlassEffectContainer
                if !snap.verifying {
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            if snap.running {
                                Button {
                                    HubHaptics.downloadPause()
                                    store.pauseActiveDownload()
                                } label: {
                                    Label(L10n.string("Pause", table: .common), icon: "pause.fill")
                                        .font(.face(.subheadline,.semibold))
                                        .foregroundStyle(.primary)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 44)
                                        .hubGlassCapsule(interactive: true)
                                }
                                .buttonStyle(.plain)
                                .disabled(!snap.canPause)
                            } else {
                                Button {
                                    HubHaptics.downloadResume()
                                    store.startOrQueueDownload(model)
                                } label: {
                                    Label(
                                        snap.error != nil ? L10n.string("Retry", table: .common) : L10n.string("Resume", table: .common),
                                        icon: snap.error != nil ? "arrow.clockwise" : "play.fill"
                                    )
                                    .font(.face(.subheadline,.semibold))
                                    .foregroundStyle(snap.error != nil ? Color.white : onAccent)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .hubGlassCapsule(interactive: true, tint: snap.error != nil ? Color.orange : Color.hubAccent)
                                }
                                .buttonStyle(.plain)
                            }

                            Button(role: .destructive) {
                                confirmCancelModel = model
                            } label: {
                                Image(icon: "xmark")
                                    .font(.face(.subheadline,.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, height: 44)
                                    .hubGlassCapsule(interactive: true)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.string("Cancel transfer", table: .common))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Queued Downloads

    private var queuedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.string("hub.downloads.up_next", table: .settings))
                    .font(.hubSerif(21))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(store.downloadQueue.count)")
                    .font(.face(.caption,.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(store.downloadQueue.enumerated()), id: \.element.digest) { index, model in
                    let info = HubModelPresentation.present(model)
                    HStack(spacing: 13) {
                        HubBrandIcon(family: info.family, size: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(info.title)
                                .font(.hubSerif(19))
                                .fixedSize(horizontal: false, vertical: true)
                            Text("\(model.quant) · \(DeviceProfile.size(model.size)) · #\(index + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button {
                            HubHaptics.downloadPause()
                            store.removeFromQueue(model)
                        } label: {
                            Image(icon: "xmark.circle.fill")
                                .font(.title3)
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.string("Cancel", table: .common))
                    }
                    .padding(.vertical, 11)
                    if index < store.downloadQueue.count - 1 {
                        Divider().padding(.leading, 55)
                    }
                }
            }

        }
    }

    // Group by local day, leaving space for the file name and quantization.
    private var historySection: some View {
        let calendar = Calendar.current
        let days = Dictionary(grouping: store.receipts) { calendar.startOfDay(for: $0.completedAt) }
        return LazyVStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(L10n.string("hub.downloads.recent", table: .settings))
                    .font(.hubSerif(23, .title2)).accessibilityAddTraits(.isHeader)
                Text(store.receipts.count.formatted()).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            }
            ForEach(days.keys.sorted(by: >), id: \.self) { date in
                let group = days[date] ?? []
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(dayName(date)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Text(DeviceProfile.size(group.reduce(Int64(0)) { $0 + $1.size })).monospacedDigit()
                }
                .font(.face(.subheadline, .medium)).foregroundStyle(.secondary)
                .padding(.top, 6)
                ForEach(group) { receipt in
                    let installed = store.installed.first { $0.digest == receipt.digest }
                    if let installed {
                        Button {
                            HubHaptics.selectModel()
                            onOpenStudio(installed)
                        } label: {
                            record(receipt, installed: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(L10n.string("hub.action.open_studio", table: .settings))
                        .accessibilityIdentifier("hub.receipt." + receipt.id.uuidString)
                    } else {
                        record(receipt, installed: false)
                    }
                    if receipt.id != group.last?.id { Divider().padding(.leading, 54) }
                }
            }
        }
    }

    private func dayName(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return L10n.string("Today") }
        if Calendar.current.isDateInYesterday(date) { return L10n.string("Yesterday") }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    private func record(_ item: ModelDownloadReceipt, installed: Bool) -> some View {
        let title = HubModelPresentation.normalizeName(repoID: item.repo).title
        return HStack(alignment: .top, spacing: 12) {
            HubBrandIcon(family: .resolve(repo: item.repo), size: 42)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.hubSerif(19)).fixedSize(horizontal: false, vertical: true)
                Text(item.file).font(.footnote).foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2).truncationMode(.middle)
                HStack(spacing: 10) {
                    Text(DeviceProfile.size(item.size))
                    Text(item.completedAt, style: .time)
                    if !installed { Text(L10n.string("hub.status.removed", table: .settings)) }
                }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if let previous = item.previousDigest {
                    Text("\(previous.prefix(7)) → \(item.digest.prefix(7))")
                        .font(.face(.caption, design: .monospaced)).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if installed {
                Image(icon: "chevron.forward").font(.face(.footnote, .medium))
                    .foregroundStyle(.secondary).padding(.top, 9)
            }
        }
        .contentShape(Rectangle())
        .multilineTextAlignment(.leading)
        .accessibilityElement(children: .combine)
    }

    private func errorNoticeCard(_ message: String) -> some View {
        HStack(spacing: 12) {
            Image(icon: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.string("hub.downloads.transfer_failed", table: .settings))
                    .font(.face(.subheadline,.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 10)
    }

    private func transferStatusText(_ snap: HubStore.ActiveTransferSnapshot) -> String {
        if snap.verifying { return L10n.string("Verifying SHA-256…", table: .common) }
        if snap.error != nil { return L10n.string("hub.downloads.transfer_failed", table: .settings) }
        if snap.running { return L10n.string("hub.downloads.downloading", table: .settings) }
        return L10n.string("hub.downloads.paused", table: .settings)
    }
}
