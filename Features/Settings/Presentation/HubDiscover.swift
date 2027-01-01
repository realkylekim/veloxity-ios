import SwiftUI

// MARK: - Editorial Discover Screen

struct HubDiscoverView: View {
    let store: HubStore
    let onOpenDetail: (String, Bool) -> Void
    let onOpenCapability: (HubCapability) -> Void
    let onOpenFamily: (HubModelFamily) -> Void
    let onOpenStudio: (LocalModel, String?) -> Void
    var file: HubFile
    let pick: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var viewportWidth: CGFloat = 390
    @State private var viewportHeight: CGFloat = 760

    private var gutter: CGFloat { hubMargin(viewportWidth) }
    private var isWide: Bool { viewportWidth >= 720 && !dynamicType.isAccessibilitySize }

    static func split(width:CGFloat,accessible:Bool) -> Bool { width >= 760 && !accessible }
    var body:some View {
        GeometryReader { proxy in
            let split = Self.split(width:proxy.size.width,accessible:dynamicType.isAccessibilitySize)
            let rail = min(366,max(318,proxy.size.width * 0.32))
            HStack(alignment:.top,spacing:0) {
                if split {
                    ScrollView {
                        VStack(alignment:.leading,spacing:20) {
                            HubMemoryScale()
                            sources
                        }.padding(.horizontal,20).padding(.vertical,16)
                    }
                    .frame(width:rail)
                    .overlay(alignment:.trailing) { Divider() }
                }
                catalogue(split:split)
            }
            .frame(maxWidth:1460).frame(maxWidth:.infinity)
        }
    }
    private var sources:some View {
        VStack(spacing:14) {
            HubSources(store:store,pick:pick) { store.push($0,on:.discover) }
            if file.url != nil {
                HubFileCard(file:file) { onOpenStudio($0,$0.digest) }
                    .transition(.scale(scale:0.96,anchor:.top).combined(with:.opacity))
            }
        }.animation(reduced ? nil : .snappy,value:file.url)
    }
    private func catalogue(split:Bool) -> some View {
        ScrollView {
            VStack(alignment:.leading,spacing:24) {
                if !split { sources.padding(.horizontal,gutter) }
                if store.catalogStale {
                    HStack(spacing: 8) {
                        Image(icon: "clock.arrow.circlepath")
                            .font(.face(.caption,.semibold))
                        Text(L10n.string("settings.discover.offline", table: .settings))
                            .font(.footnote)
                        Spacer()
                        Button(L10n.string("Retry", table: .common)) {
                            store.loadDiscover(refresh: true)
                        }
                        .font(.face(.footnote,.semibold))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .hubGlassCard(cornerRadius: 14)
                    .padding(.horizontal, gutter)
                }

                if store.catalogLoading && store.catalogItems.isEmpty {
                    loadingSkeleton
                } else if let err = store.catalogError, store.catalogItems.isEmpty {
                    HubEmptyStateView(
                        symbol: "wifi.exclamationmark",
                        title: L10n.string("settings.discover.error", table: .settings),
                        message: err,
                        accent: .orange,
                        actionTitle: L10n.string("Retry", table: .common),
                        actionSymbol: "arrow.clockwise",
                        action: { store.loadDiscover(refresh: true) },
                        secondaryTitle: store.installed.isEmpty ? nil : hubLabel("installed"),
                        secondaryAction: store.installed.isEmpty ? nil : { store.selectedTab = .installed }
                    )
                    .frame(minHeight: max(360, viewportHeight * 0.62))
                } else if store.catalogItems.isEmpty {
                    HubEmptyStateView(
                        symbol: "sparkles",
                        title: L10n.string("settings.model_hub.no_models_found", table: .settings),
                        message: words("Pull down to ask again, or type a name above."),
                        actionTitle: L10n.string("Retry", table: .common),
                        actionSymbol: "arrow.clockwise",
                        action: { store.loadDiscover(refresh: true) }
                    )
                    .frame(minHeight: max(360, viewportHeight * 0.62))
                } else {
                    editorialContent(split:split)
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 40)
            .frame(maxWidth: 1220, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth:.infinity)
        .scrollEdgeEffectHidden(true, for: .top).scrollEdgeEffectStyle(.soft, for: .bottom)
        .refreshable {
            store.loadDiscover(refresh: true)
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            if size.width > 0 { viewportWidth = size.width }
            if size.height > 0 { viewportHeight = size.height }
        }
    }

    // MARK: - Editorial Sections

    @ViewBuilder
    private func editorialContent(split:Bool) -> some View {
        // 1. Featured Models — Editorial Horizontal Paging Gallery
        let featured = store.featuredItems
        if !featured.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                sectionHeader(L10n.string("settings.discover.featured", table: .settings))
                    .padding(.horizontal, gutter)
                featuredCarousel(featured)
            }
        }

        // 2. Recommended for Your Device (Strictly Verified Compatible Only)
        let recommended = store.recommendedForDevice
        if !recommended.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader(
                    L10n.string("settings.discover.device", table: .settings),
                    subtitle: split ? nil : HubScale.fair
                )
                .padding(.horizontal, gutter)
                modelRowsGrid(recommended)
                    .padding(.horizontal, gutter)
            }
        }

        // 3. Explore by Capability Rail
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(hubLabel("browse"))
                .padding(.horizontal, gutter)
            HubCapabilityList(wide: isWide, onOpen: onOpenCapability)
                .padding(.horizontal, gutter)
        }

        // 4. Recently Released
        let recentReleases = store.recentlyReleased
        if !recentReleases.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader(L10n.string("settings.discover.latest", table: .settings))
                    .padding(.horizontal, gutter)
                modelRowsGrid(Array(recentReleases.prefix(isWide ? 4 : 3)), showReleaseDate: true)
                    .padding(.horizontal, gutter)
            }
        }

        // 5. Model Families Visual Grid
        let families = store.modelFamilies
        if !families.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                sectionHeader(L10n.string("settings.discover.family", table: .settings))
                    .padding(.horizontal, gutter)
                familyShowcase(families)
            }
        }

        // 6. Dynamic Capability Shelves (Only Shown When Matching Real Models Exist)
        let reasoningItems = Array(store.items(for: .reasoningCoding).prefix(isWide ? 4 : 3))
        if !reasoningItems.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader(HubCapability.reasoningCoding.title) {
                    onOpenCapability(.reasoningCoding)
                }
                .padding(.horizontal, gutter)
                modelRowsGrid(reasoningItems)
                    .padding(.horizontal, gutter)
            }
        }

        let multimodalItems = Array(store.items(for: .multimodal).prefix(isWide ? 4 : 3))
        if !multimodalItems.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader(HubCapability.multimodal.title) {
                    onOpenCapability(.multimodal)
                }
                .padding(.horizontal, gutter)
                modelRowsGrid(multimodalItems)
                    .padding(.horizontal, gutter)
            }
        }

        let lightweightItems = Array(store.items(for: .lightweight).prefix(isWide ? 4 : 3))
        if !lightweightItems.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader(HubCapability.lightweight.title) {
                    onOpenCapability(.lightweight)
                }
                .padding(.horizontal, gutter)
                modelRowsGrid(lightweightItems)
                    .padding(.horizontal, gutter)
            }
        }

        // 7. Recently Viewed
        let viewed = store.recentlyViewedItems
        if !viewed.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader(L10n.string("settings.discover.recent", table: .settings))
                    .padding(.horizontal, gutter)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(viewed) { item in
                            recentChipCard(item)
                        }
                    }
                    .padding(.horizontal, gutter)
                }
            }
        }
    }

    // MARK: - Featured Editorial Hero Carousel

    private func featuredCarousel(_ items: [HubRanking.Item]) -> some View {
        let usable = max(300, min(1220, viewportWidth) - gutter * 2)
        let columns: CGFloat = viewportWidth >= 980 ? 2.45 : (viewportWidth >= 750 ? 2.05 : 1.06)
        let cardWidth = min(560, max(260, (usable - 12) / columns))

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                ForEach(items) { item in
                    HubFeatureCard(item: item, store: store, width: cardWidth, onOpenDetail: onOpenDetail) { onOpenStudio($0, item.repo.id) }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, gutter)
        }
        .scrollTargetBehavior(.viewAligned)
        .clipped() // Keep the next model under the catalogue's bounds, clear of Duo controls.
    }

    // MARK: - Editorial Model Rows Grid (Clean, High-Contrast, Zero Clutter)

    private func modelRowsGrid(_ items: [HubRanking.Item], showReleaseDate: Bool = false) -> some View {
        let cols: [GridItem] = isWide
            ? [GridItem(.flexible(), spacing: 24, alignment: .top), GridItem(.flexible(), spacing: 24, alignment: .top)]
            : [GridItem(.flexible(), alignment: .top)]
        return LazyVGrid(columns: cols, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                HubModelRow(
                    item: item,
                    store: store,
                    showReleaseDate: showReleaseDate,
                    showDivider: isWide ? (idx < items.count - 2) : (idx < items.count - 1),
                    onOpenDetail: { onOpenDetail(item.repo.id, false) },
                    onOpenStudio: { model in onOpenStudio(model, item.repo.id) }
                )
            }
        }
    }

    // MARK: - Model Families Showcase

    private func familyShowcase(_ families: [(family: HubModelFamily, items: [HubRanking.Item])]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(families, id: \.family.id) { entry in
                    Button {
                        onOpenFamily(entry.family)
                    } label: {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                HubBrandIcon(family: entry.family, size: 42, cornerRadius: 11)
                                Spacer()
                                Text("\(entry.items.count)")
                                    .font(.face(.caption,.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.10 : 0.06)))
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.family.rawValue)
                                    .font(.hubSerif(20))
                                    .foregroundStyle(.primary)
                                Text(entry.family.creatorLabel)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(14)
                        .frame(width: 158, alignment: .leading)
                        .hubGlassCard(cornerRadius: 20, interactive: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, gutter)
            .padding(.vertical, 4)
        }
    }

    // MARK: - Recently Viewed Strip

    private func recentChipCard(_ item: HubRanking.Item) -> some View {
        let pres = HubModelPresentation.present(item)
        return Button {
            onOpenDetail(item.repo.id, false)
        } label: {
            HStack(spacing: 10) {
                HubBrandIcon(family: pres.family, size: 36, cornerRadius: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(pres.displayName)
                        .font(.face(.subheadline,.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(pres.downloadSizeLabel ?? pres.developer)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: 230, alignment: .leading)
            .hubGlassCard(cornerRadius: 16, interactive: true)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Editorial Skeleton Loader (Zero Floating Spinner Void)

    private var loadingSkeleton: some View {
        VStack(alignment: .leading, spacing: 24) {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.06))
                .frame(height: 240)
                .padding(.horizontal, gutter)

            VStack(spacing: 16) {
                ForEach(0..<4, id: \.self) { _ in
                    HStack(spacing: 14) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.06))
                            .frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: 5)
                                .fill(Color.primary.opacity(scheme == .dark ? 0.09 : 0.07))
                                .frame(width: 170, height: 14)
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.primary.opacity(scheme == .dark ? 0.06 : 0.05))
                                .frame(width: 230, height: 11)
                        }
                        Spacer()
                    }
                }
            }
            .padding(.horizontal, gutter)
        }
        .redacted(reason: .placeholder)
    }

    private func sectionHeader(_ title: String, subtitle: String? = nil, seeAll: (() -> Void)? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.hubSerif(21))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let seeAll {
                    Button {
                        HubHaptics.filterDetent()
                        seeAll()
                    } label: {
                        HStack(spacing: 3) {
                            Text(words("See all"))
                                .font(.face(.subheadline,.medium))
                            Image(icon: "chevron.forward")
                                .font(.face(.caption,.semibold))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            if let subtitle {
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Unified App Store–Style Model Row (Fixed Row Rhythm, Zero Height Shift)

struct HubModelRow: View {
    let item: HubRanking.Item
    let store: HubStore
    var showReleaseDate: Bool = false
    var showDivider: Bool = true
    let onOpenDetail: () -> Void
    let onOpenStudio: (LocalModel) -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let pres = HubModelPresentation.present(item)
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                Button(action: onOpenDetail) {
                    HStack(alignment: .center, spacing: 14) {
                        HubBrandIcon(family: pres.family, size: 38)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(pres.displayName)
                                    .font(.hubSerif(19))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if let param = pres.parameterTag, !pres.displayName.localizedCaseInsensitiveContains(param) {
                                    Text(param)
                                        .font(.face(.caption2,.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Text(pres.purposeSummary)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)

                            HStack(spacing: 12) {
                                if let size = item.model?.size { HubGauge(size: size).frame(maxWidth: 190); Text(DeviceProfile.size(size)).monospacedDigit().fixedSize() }
                                else { Text(pres.developer) }
                                if showReleaseDate, let date = item.repo.createdAt { Text(date, format: .dateTime.month(.abbreviated).day()).fixedSize() }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityElement(children: .combine).accessibilityHint(pres.fitLabel)
                            .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("hub.repo." + item.repo.id)

                if let model = item.model, item.runnable {
                    HubMorphDownloadButton(model: model, store: store) {
                        onOpenStudio(model)
                    }
                } else {
                    Button(action: onOpenDetail) {
                        Text(words("Details"))
                            .font(.face(size: 13, weight: .semibold))
                            .foregroundStyle(Color.primary)
                            .padding(.horizontal, 13)
                            .frame(height: 34)
                            .hubGlassCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 12)

            if showDivider {
                Divider()
                    .padding(.leading, 52)
            }
        }
        .peekMenu {
            var items = [PaletteItem(L10n.string(store.favorites.contains(item.repo.id) ? "hub.action.unfavorite" : "hub.action.favorite", table: .settings),
                                     icon: store.favorites.contains(item.repo.id) ? "star.slash" : "star") { store.toggleFavorite(item.repo.id) },
                         PaletteItem(L10n.string("hub.action.view_details", table: .settings), icon: "info.circle") { onOpenDetail() }]
            if let model = item.model, item.runnable {
                items.append(PaletteItem(words("Get"), icon: "arrow.down.circle") {
                    HubHaptics.downloadStart()
                    store.startOrQueueDownload(model)
                })
            }
            return items
        }
    }
}

// MARK: - Capability / Family Collection Drill-Down

struct HubCollectionListView: View {
    let title: String
    let subtitle: String
    let items: [HubRanking.Item]
    let store: HubStore
    let onOpenDetail: (String) -> Void
    let onOpenStudio: (LocalModel) -> Void

    @State private var width: CGFloat = 390

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !subtitle.isEmpty { Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary) }

                if items.isEmpty {
                    HubEmptyStateView(
                        symbol: "magnifyingglass",
                        title: L10n.string("settings.model_hub.no_models_found", table: .settings),
                        message: "No compatible models in this category are currently loaded. Search Hugging Face directly to explore more."
                    )
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                            HubModelRow(
                                item: item,
                                store: store,
                                showDivider: idx < items.count - 1,
                                onOpenDetail: { onOpenDetail(item.repo.id) },
                                onOpenStudio: onOpenStudio
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, hubMargin(width))
            .padding(.top, 8)
            .padding(.bottom, 32)
            .frame(maxWidth: 960, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .scrollEdgeEffectHidden(true, for: .top).scrollEdgeEffectStyle(.soft, for: .bottom)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
    }
}

// MARK: - Native Search Tab (Tab(role: .search))

struct HubSearchView: View {
    @Bindable var store: HubStore
    let onOpenDetail: (String, Bool) -> Void
    let onOpenStudio: (LocalModel) -> Void

    @State private var width: CGFloat = 390
    @Environment(\.colorScheme) private var scheme

    private var displayedResults: [HubRanking.Item] {
        let base = store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? store.catalogItems
            : store.searchResults
        return base.filter { store.activeFilters.accepts($0) }
    }

    var body: some View {
        let trimmed = store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Active Filter Strip
                if !store.activeFilters.isDefault {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            if let cap = store.activeFilters.capability {
                                filterChip(cap.shortLabel) { store.activeFilters.capability = nil }
                            }
                            if let fam = store.activeFilters.family {
                                filterChip(fam.rawValue) { store.activeFilters.family = nil }
                            }
                            if store.activeFilters.onlyFitsDevice {
                                filterChip(L10n.string("settings.discover.fits", table: .settings)) {
                                    store.activeFilters.onlyFitsDevice = false
                                }
                            }
                            if store.activeFilters.visionOnly {
                                filterChip(L10n.string("common.hub.vision", table: .common)) {
                                    store.activeFilters.visionOnly = false
                                }
                            }
                            if store.activeFilters.reasoningOnly {
                                filterChip(L10n.string("common.hub.reasoning", table: .common)) {
                                    store.activeFilters.reasoningOnly = false
                                }
                            }
                            Button(L10n.string("settings.discover.reset", table: .settings)) {
                                HubHaptics.filterDetent()
                                store.activeFilters = .init()
                            }
                            .font(.face(.caption,.semibold))
                            .foregroundStyle(Color.hubAccent)
                        }
                        .padding(.horizontal, hubMargin(width))
                    }
                }

                if trimmed.isEmpty && store.activeFilters.isDefault {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(hubLabel("browse"))
                            .font(.hubSerif(20))
                        HubCapabilityList(wide: width >= 620) { store.activeFilters.capability = $0 }
                    }
                    .padding(.horizontal, hubMargin(width))

                    let featured = store.featuredItems
                    if !featured.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(L10n.string("settings.discover.featured", table: .settings))
                                .font(.hubSerif(20))
                                .accessibilityAddTraits(.isHeader)
                                .padding(.horizontal, hubMargin(width))

                            let margin = hubMargin(width)
                            let usable = max(290, min(1000, width) - margin * 2)
                            let cols: CGFloat = width >= 960 ? 2.4 : (width >= 660 ? 1.85 : 1.08)
                            let cardWidth = min(420, max(284, (usable - 16) / cols))

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 14) {
                                    ForEach(featured) { item in
                                        HubFeatureCard(item: item, store: store, width: cardWidth, onOpenDetail: onOpenDetail, onOpenStudio: onOpenStudio)
                                    }
                                }
                                .scrollTargetLayout()
                                .padding(.horizontal, margin)
                                .padding(.vertical, 4)
                            }
                            .scrollTargetBehavior(.viewAligned)
                        }
                    }
                } else if store.searchLoading && displayedResults.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else if let err = store.searchError, displayedResults.isEmpty {
                    HubEmptyStateView(
                        symbol: "wifi.exclamationmark",
                        title: L10n.string("settings.discover.error", table: .settings),
                        message: err,
                        accent: .orange,
                        actionTitle: L10n.string("Retry", table: .common),
                        actionSymbol: "arrow.clockwise",
                        action: { store.runSearch(debounce: false) }
                    )
                } else if displayedResults.isEmpty {
                    HubEmptyStateView(
                        symbol: "magnifyingglass",
                        title: L10n.string("settings.model_hub.no_models_found", table: .settings),
                        message: words("Try a shorter name, an @author or the address of the model’s page."),
                        actionTitle: store.activeFilters.isDefault ? nil : L10n.string("settings.discover.reset", table: .settings),
                        actionSymbol: "arrow.counterclockwise",
                        action: store.activeFilters.isDefault ? nil : { store.activeFilters = .init() }
                    )
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(displayedResults.enumerated()), id: \.element.id) { idx, item in
                            HubModelRow(
                                item: item,
                                store: store,
                                showDivider: idx < displayedResults.count - 1,
                                onOpenDetail: { onOpenDetail(item.repo.id, true) },
                                onOpenStudio: onOpenStudio
                            )
                        }
                    }
                    .padding(.horizontal, hubMargin(width))
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 32)
            .frame(maxWidth: 1000, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectHidden(true, for: .top).scrollEdgeEffectStyle(.soft, for: .bottom)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
    }

    private func filterChip(_ title: String, remove: @escaping () -> Void) -> some View {
        Button {
            HubHaptics.filterDetent()
            remove()
        } label: {
            HStack(spacing: 5) {
                Text(title).font(.face(.caption,.semibold))
                Image(icon: "xmark").font(.face(size: 9, weight: .bold))
            }
            .foregroundStyle(Color.hubAccentForeground(for: scheme))
            .padding(.horizontal, 12)
            .frame(height: 30)
            .hubGlassCapsule(interactive: true, tint: Color.hubAccent)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Clean Native Filter Sheet

struct HubFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var filters: HubFilterCriteria
    let items: [HubRanking.Item]

    var body: some View {
        NavigationStack {
            Form {
                Section(words("What it can do")) {
                    Toggle(L10n.string("settings.discover.fits", table: .settings), isOn: $filters.onlyFitsDevice)
                    Toggle(L10n.string("common.hub.vision", table: .common), isOn: $filters.visionOnly)
                    Toggle(L10n.string("common.hub.reasoning", table: .common), isOn: $filters.reasoningOnly)
                    Toggle(L10n.string("Tools", table: .common), isOn: $filters.toolsOnly)
                }

                Section(words("Family and size")) {
                    Choice(L10n.string("settings.discover.family", table: .settings), selection: $filters.family, named: true) {
                        Text(L10n.string("All", table: .common)).tag(HubModelFamily?.none)
                        ForEach(HubModelFamily.allCases) { fam in
                            Text(fam.rawValue).tag(HubModelFamily?.some(fam))
                        }
                    }

                    Choice(L10n.string("settings.discover.parameters", table: .settings), selection: $filters.sizeTier, named: true) {
                        Text(L10n.string("All", table: .common)).tag(0)
                        ForEach(1...4, id: \.self) { i in
                            Text(L10n.string("settings.discover.range" + String(i), table: .settings)).tag(i)
                        }
                    }
                }

                Section(words("File")) {
                    let quants = Array(Set(items.flatMap { $0.repo.formats })).sorted()
                    if !quants.isEmpty {
                        Choice(L10n.string("Quantization", table: .common), selection: $filters.quant, named: true) {
                            Text(L10n.string("All", table: .common)).tag("")
                            ForEach(quants, id: \.self) { q in Text(q).tag(q) }
                        }
                    }
                    let licenses = Array(Set(items.compactMap { $0.repo.cardData?.license })).sorted()
                    if !licenses.isEmpty {
                        Choice(L10n.string("settings.discover.license", table: .settings), selection: $filters.license, named: true) {
                            Text(L10n.string("All", table: .common)).tag("")
                            ForEach(licenses, id: \.self) { lic in Text(lic).tag(lic) }
                        }
                    }
                }

                if !filters.isDefault {
                    Section {
                        Button(L10n.string("settings.discover.reset", table: .settings), role: .destructive) {
                            filters = .init()
                        }
                    }
                }
            }
            .navigationTitle(L10n.string("settings.discover.filters", table: .settings))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("Done", table: .common)) { dismiss() }
                }
            }
        }
    }
}
