import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Preserved Shared Symbols for Untouched ModelStudio & StudioLab

/// Kept intact exclusively for `ModelStudio` and `StudioLab` to prevent any visual or functional regression.
struct HubBrand: View {
    let repo: String
    private var image: UIImage? {
        let name = repo.split(separator: "/").last?.lowercased() ?? ""
        let brands = [("deepseek", "deepseek"), ("qwen", "qwen"), ("gemma", "gemma"),
                      ("llama", "meta"), ("mistral", "mistral"), ("mixtral", "mistral"), ("phi-", "microsoft")]
        guard let brand = brands.first(where: { name.hasPrefix($0.0) }) else { return nil }
        return UIImage(named: "Model-" + brand.1)
    }

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else {
                Image(icon: "cpu").font(.title2).foregroundStyle(.secondary)
            }
        }.frame(width: 36, height: 36).accessibilityHidden(true)
    }
}

func hubName(_ id: String) -> (String, String) {
    let normalized = HubModelPresentation.normalizeName(repoID: id)
    return (normalized.title, normalized.sizeToken ?? "")
}

func hubMargin(_ width: CGFloat) -> CGFloat {
    width >= 1024 ? 32 : width >= 700 ? 24 : 18
}

func hubLabel(_ key: String) -> String {
    L10n.string("settings.browser." + key, table: .settings)
}

extension Color {
    static var hubAccent: Color { Color(uiColor: TideTheme.controlAccent.color) }

    /// Guaranteed readable ink on top of a solid or heavily tinted `Color.hubAccent` surface.
    static func hubAccentForeground(for scheme: ColorScheme) -> Color {
        let traits = UITraitCollection { mutable in
            mutable.userInterfaceStyle = scheme == .dark ? .dark : .light
            mutable[TideTheme.AccentTrait.self] = TideTheme.accentHex
        }
        let resolved = TideTheme.controlAccent.color.resolvedColor(with: traits)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return luminance > 0.58 ? Color.black : Color.white
    }
}

var hubIsPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

// MARK: - HubBrowser: one field, three places

struct HubBrowser: View {
    var activation: (() -> Void)?
    let close: () -> Void
    let leave: () -> Void

    @State private var store = HubStore()
    @State private var memoryOpen = false

    @State private var file = HubFile()
    @State private var picking = false
    @State private var filtering = false
    @FocusState private var typing: Bool

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var sizeClass
    // The Installed page adds its own edit and sort actions. Compact nav bars
    // cannot accommodate those alongside the entire segmented control.
    private var tabsInBar: Bool { sizeClass == .regular && typeSize <= .xLarge }
    private var places: [String] {
        let moving = store.activeTransferCount + (TorrentJob.shared.magnet == nil ? 0 : 1)
        return [words("Get"), hubLabel("downloads") + (moving > 0 ? " \(moving)" : ""), String(format: words("On this %@"), UIDevice.current.localizedModel)]
    }
    private var place: Binding<Int> {
        Binding { store.selectedTab == .downloads ? 1 : [.installed, .updates].contains(store.selectedTab) ? 2 : 0 }
            set: { store.selectedTab = [.discover, .downloads, .installed][$0] }
    }
    private var searching: Bool { !store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !store.activeFilters.isDefault }

    var body: some View {
        let tab = store.selectedTab == .search ? HubTab.discover : store.selectedTab
        NavigationStack(path: store.pathBinding(for: tab)) {
            // One line at the top finds things, one at the bottom goes places. The page has everything in between and goes on under both.
            page(tab).id(tab)
                // One page leaves at once and the next comes in alone, so two of them are never read through each other.
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
                .overlay(alignment: .top) { HubSky() }
                .safeAreaBar(edge: .bottom, spacing: 0) { if !tabsInBar, !typing { bottom } }
                .overlay(alignment: .bottom) { if tabsInBar { HubGround() } }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { wide = $0 }
                .background(SheetKit.paper.ignoresSafeArea())
                .navigationTitle("").navigationBarTitleDisplayMode(.inline)
                .toolbar { tools(tab) }
                .navigationDestination(for: HubRoute.self) { destination($0, on: tab).background(SheetKit.paper.ignoresSafeArea()) }
        }
        .sheet(isPresented: $memoryOpen) { ExtendedMemoryEditor() }
        .sheet(isPresented: $filtering) { HubFilterSheet(filters: Bindable(store).activeFilters, items: store.catalogItems + store.searchResults) }
        .fileImporter(isPresented: $picking, allowedContentTypes: ["gguf", "torrent"].compactMap { UTType(filenameExtension: $0) }) { result in
            guard case .success(let url) = result else { return }
            if url.pathExtension.lowercased() == "torrent" { openTorrent(url) } else { store.discoverPath = []; store.selectedTab = .discover; file.look(url) }
        }
        .alert(words("This torrent file cannot be read."), isPresented: $damaged) { Button(L10n.string("OK", table: .common)) {} }
        .onChange(of: store.selectedTab) { _, new in
            HubHaptics.filterDetent(); typing = false
            if new == .updates { store.ensureUpdatesChecked() }
            if new == .installed { store.refreshStorage(); store.ensureUpdatesChecked() }
        }
        .onChange(of: StarMesh.shared.hub.getting.filter { $0.state == .done }.count) { store.syncInstalledAndActive() }
        .task { HubScale.refresh(); store.ensureDiscoverLoaded() }
    }
    @State private var damaged = false
    private func openTorrent(_ url: URL) {
        let open = url.startAccessingSecurityScopedResource(); defer { if open { url.stopAccessingSecurityScopedResource() } }
        guard ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) <= 32 << 20, let data = try? Data(contentsOf: url), let magnet = try? Magnet(torrent: data) else { damaged = true; return }
        store.selectedTab = .discover; store.discoverPath = [.magnet(magnet)]
    }

    @ViewBuilder private func page(_ tab: HubTab) -> some View {
        switch tab {
        case .discover, .search:
            if searching {
                HubSearchView(store: store, onOpenDetail: { store.push(.detail($0, $1), on: .discover) }, onOpenStudio: { store.push(.studio($0, $0.digest), on: .discover) })
            } else {
                HubDiscoverView(store: store, onOpenDetail: { store.push(.detail($0, $1), on: .discover) }, onOpenCapability: { store.push(.capability($0), on: .discover) },
                                onOpenFamily: { store.push(.family($0), on: .discover) }, onOpenStudio: { store.push(.studio($0, $1), on: .discover) }, file: file, pick: { picking = true })
            }
        case .downloads:
            HubDownloadsView(store: store, onExplore: { store.selectedTab = .discover }, onOpenStudio: { store.push(.studio($0, $0.digest), on: .downloads) })
        case .installed:
            HubInstalledView(store: store, onExplore: { store.selectedTab = .discover }, onOpenStudio: { store.push(.studio($0, $0.digest), on: .installed) },
                             onOpenDetail: { store.push(.detail($0, true), on: .installed) }, onActivated: { close(); activation?() })
        case .updates: updates(on: .updates)
        }
    }
    private func updates(on tab: HubTab) -> some View {
        HubUpdatesView(store: store, onExplore: { store.selectedTab = .discover }, onOpenDetail: { store.push(.detail($0, true), on: tab) }, onOpenStudio: { store.push(.studio($0, $0.digest), on: tab) })
    }

    @State private var wide: CGFloat = 0
    /// Within reach of a thumb, and the page goes on under it.
    private var bottom: some View {
        TabsRow(titles: places, index: place).id(places).padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 6)
            .frame(maxWidth: .infinity)
            .transition(.opacity)
    }
    /// One field for everything that can name a model.
    private var field: some View {
        HStack(spacing: 9) {
            Mark(name: "magnifyingglass", size: 19).foregroundStyle(SheetKit.soft)
            TextField(words("Name, @author, link or magnet"), text: Bindable(store).searchQuery).font(.face(.body)).focused($typing).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search)
                .accessibilityIdentifier("models.search")
                .onSubmit { store.runSearch(debounce: false) }
                .onChange(of: store.searchQuery) { _, new in
                    if new.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("magnet:"), let magnet = try? Magnet(new) { typing = false; store.searchQuery = ""; store.push(.magnet(magnet), on: .discover) }
                    else { store.runSearch(debounce: true) }
                }
            if !store.searchQuery.isEmpty { Button { store.searchQuery = "" } label: { Mark(name: "xmark", size: 15).frame(width: 36, height: 44).contentShape(Rectangle()) }.accessibilityLabel(L10n.string("Clear", table: .common)) }
            Button { filtering = true } label: { Mark(name: "slider.horizontal.3", size: 19).foregroundStyle(store.activeFilters.isDefault ? SheetKit.soft : SheetKit.tint).frame(width: 44, height: 44).contentShape(Rectangle()) }.accessibilityLabel(L10n.string("settings.discover.filters", table: .settings))
        }.buttonStyle(.plain).foregroundStyle(SheetKit.ink).padding(.leading, 16).padding(.trailing, 4).frame(height: 44).modifier(GlassShape(shape: Capsule()))
    }

    @ToolbarContentBuilder private func tools(_ tab: HubTab) -> some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) { Button(action: close) { Image(icon: "chevron.backward").font(.face(size: 14, weight: .semibold)) }.accessibilityLabel(L10n.string("Back", table: .common)) }
        // Always the same piece with the same width, between the two round buttons, so nothing slides about when only what is in it changes.
        ToolbarItem(placement: .principal) {
            HStack(spacing: 14) {
                if tabsInBar { TabsRow(titles: places, index: place).id(places).frame(maxWidth: 420) }
                if !tabsInBar || tab == .discover {
                    ZStack {
                        field.opacity(tab == .discover ? 1 : 0).allowsHitTesting(tab == .discover).accessibilityHidden(tab != .discover)
                        if tab != .discover { Text(places[place.wrappedValue]).font(.face(.headline)).foregroundStyle(SheetKit.ink).lineLimit(1).accessibilityAddTraits(.isHeader) }
                    }.frame(width: tabsInBar ? max(220, min(340, wide - 620)) : max(160, wide - 148)).transaction { $0.animation = nil }
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if LocalModel.enabled { Button(L10n.string("settings.model_hub.leave_local_intelligence_mode", table: .settings), icon: "cloud") { leave() } }
                Button(memoryLabel("title"), icon: "memorychip") { memoryOpen = true }.accessibilityIdentifier("hub.extendedMemory")
                Button(L10n.string("Storage", table: .common), icon: "internaldrive") { store.selectedTab = .installed }
                if let storage = store.storage, storage.cache > 0 { Button(L10n.string("intelligence.hub.clear", table: .intelligence), icon: "trash") { store.clearCatalogCache() } }
            } label: { Image(icon: "ellipsis") }.accessibilityLabel(L10n.string("More", table: .common))
        }
    }

    @ViewBuilder
    private func destination(_ route: HubRoute, on tab: HubTab) -> some View {
        switch route {
        case .detail(let repoID, let showAll):
            HubModelDetailView(
                repoID: repoID,
                showAllVariants: showAll,
                store: store,
                onOpenStudio: { model in
                    store.push(.studio(model, model.digest), on: tab)
                },
                onActivated: {
                    close()
                    activation?()
                }
            )

        case .capability(let cap):
            HubCollectionListView(
                title: cap.title,
                subtitle: "",
                items: store.items(for: cap),
                store: store,
                onOpenDetail: { id in store.push(.detail(id, true), on: tab) },
                onOpenStudio: { model in store.push(.studio(model, model.digest), on: tab) }
            )

        case .family(let family):
            let familyItems = store.catalogItems.filter {
                HubModelFamily.resolve(repo: $0.repo.id, family: $0.repo.family) == family
            }
            HubCollectionListView(
                title: family.rawValue,
                subtitle: family.creatorLabel,
                items: familyItems,
                store: store,
                onOpenDetail: { id in store.push(.detail(id, true), on: tab) },
                onOpenStudio: { model in store.push(.studio(model, model.digest), on: tab) }
            )

        case .updates: updates(on: tab).onAppear { store.ensureUpdatesChecked() }
        case .nearby: HubNearbyPage(store: store)
        case .magnet(let magnet): HubMagnetPage(given: magnet, pick: { picking = true }) { store.push(.studio($0, $0.digest), on: tab) }
        case .studio(let model, _):
            ModelHub.Detail(
                model: model,
                activation: activation,
                inspect: { other in store.push(.studio(other, nil), on: tab) },
                browse: { repoID in store.push(.detail(repoID, true), on: tab) }
            )
            .ignoresSafeArea(.all)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// Where no bar lies at the bottom the system draws no edge there. The page still softens on its way out.
private struct HubGround: View {
    var body: some View { SoftBlur(edge: .bottom).frame(height: 76).ignoresSafeArea(edges: .bottom).allowsHitTesting(false).accessibilityHidden(true) }
}
/// What passes under the clock fades out behind the controls. Below them nothing lies on the page: no edge, no shade.
private struct HubSky: View {
    var body: some View {
        GeometryReader { box in
            LinearGradient(stops: [.init(color: SheetKit.paper, location: 0), .init(color: SheetKit.paper.opacity(0.96), location: 0.62), .init(color: SheetKit.paper.opacity(0.7), location: 0.82), .init(color: SheetKit.paper.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: max(0, box.safeAreaInsets.top + 6)).offset(y: -box.safeAreaInsets.top)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
