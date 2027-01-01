import Foundation
import SwiftUI

// MARK: - Navigation Destinations & Tab Identity

enum HubTab: Int, CaseIterable, Hashable {
    case discover = 0
    case installed = 1
    case downloads = 2
    case updates = 3
    case search = 4

    var title: String {
        switch self {
        case .discover: hubLabel("discover")
        case .installed: hubLabel("installed")
        case .downloads: hubLabel("downloads")
        case .updates: hubLabel("updates")
        case .search: L10n.string("Search", table: .common)
        }
    }

    var icon: String {
        switch self {
        case .discover: "sparkles"
        case .installed: "square.stack.3d.up"
        case .downloads: "arrow.down.circle"
        case .updates: "arrow.triangle.2.circlepath"
        case .search: "magnifyingglass"
        }
    }
}

enum HubRoute: Hashable {
    case detail(String, Bool)           // repoID, showAllVariants
    case capability(HubCapability)
    case family(HubModelFamily)
    case studio(LocalModel, String?)    // untouched ModelStudio!
    case updates, nearby
    case magnet(Magnet?)

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
    private var key: String {
        switch self {
        case .detail(let id, _): return "detail/\(id)"
        case .capability(let cap): return "cap/\(cap.rawValue)"
        case .family(let fam): return "family/\(fam.rawValue)"
        case .studio(let model, _): return "studio/\(model.digest)"
        case .updates: return "updates"
        case .nearby: return "nearby"
        case .magnet(let magnet): return "magnet/" + (magnet?.id ?? "")
        }
    }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }
}

// MARK: - Unified Single-Source-of-Truth Hub Store

@MainActor
@Observable
final class HubStore {
    enum ModelTransferState: Equatable {
        case idle
        case queued(Int)
        case downloading(progress: Double, canPause: Bool)
        case paused(progress: Double, failed: Bool)
        case verifying
        case installed(isActive: Bool)
    }

    enum UpdateCheckState: Equatable {
        case noModels
        case checking(completed: Int, total: Int)
        case upToDate(lastChecked: Date)
        case available(count: Int, lastChecked: Date, partial: Bool)
        case offline(lastChecked: Date?)
    }

    struct UpdateChange: Identifiable {
        enum Kind: Int, CaseIterable {
            case weights, revision, generation, quantization
            var title: String {
                switch self {
                case .weights: L10n.string("intelligence.hub.weights", table: .intelligence)
                case .revision: L10n.string("intelligence.hub.revisions", table: .intelligence)
                case .generation: L10n.string("intelligence.hub.generation", table: .intelligence)
                case .quantization: L10n.string("Quantization", table: .common)
                }
            }
        }
        let kind: Kind
        let current: LocalModel
        let candidate: LocalModel
        let repository: HubRepository
        var id: String { "\(current.digest):\(candidate.digest):\(kind.rawValue)" }
    }

    struct ActiveTransferSnapshot: Equatable {
        let model: LocalModel?
        let running: Bool
        let verifying: Bool
        let progress: Double
        let error: String?
        let rate: Double?
        let remaining: TimeInterval?
        let canPause: Bool
        let canResume: Bool
        let threads: Int
    }

    // Navigation & per-tab preserved stacks
    var selectedTab: HubTab = .discover
    var discoverPath: [HubRoute] = []
    var installedPath: [HubRoute] = []
    var downloadsPath: [HubRoute] = []
    var updatesPath: [HubRoute] = []
    var searchPath: [HubRoute] = []

    // Discover & Search state (preserved across tab switches)
    var catalogItems: [HubRanking.Item] = []
    var catalogLoading = false
    var catalogError: String?
    var catalogStale = false
    var nextCursor: URL?
    var searchQuery = ""
    var searchResults: [HubRanking.Item] = []
    var searchLoading = false
    var searchError: String?
    var searchStale = false
    var activeFilters = HubFilterCriteria()

    // Persisted user collections
    var favorites: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "hub.favorites") ?? [])
    var recentlyViewed: [String] = UserDefaults.standard.stringArray(forKey: "hub.recent") ?? []
    var searchHistory: [String] = UserDefaults.standard.stringArray(forKey: "hub.searchHistory") ?? []

    // Installed, Active, Storage, Downloads, Updates
    var installed: [LocalModel] = LocalModel.installed
    var activeModel: LocalModel? = LocalModel.enabled ? LocalModel.selected : nil
    var receipts: [ModelDownloadReceipt] = ModelTransfers.shared.recentDownloads
    var storage: HubStorageSnapshot?
    var transfer: ActiveTransferSnapshot = HubStore.readLiveTransfer()
    var downloadQueue: [LocalModel] = []
    var updateChanges: [UpdateChange] = []
    var updateState: UpdateCheckState = LocalModel.installed.isEmpty ? .noModels : .upToDate(lastChecked: Date())
    var lastCheckedUpdatesAt: Date?
    var pendingUpdateCount: Int {
        Set(updateChanges.filter { $0.kind == .weights || $0.kind == .revision }.map(\.current.digest)).count
    }

    var activeTransferCount: Int {
        (transfer.model != nil ? 1 : 0) + downloadQueue.count
    }

    var isDebugFixtureMode = false
    private var debugSimulatedTransfer: ActiveTransferSnapshot?
    private var discoverTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var updatesTask: Task<Void, Never>?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    private var hasLoadedDiscover = false
    private var hasCheckedUpdates = false

    init() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-debug-model-hub-fixtures") {
            configureDebugFixtures(args: args)
        }
        #endif
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: ModelTransfers.changed, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleTransferNotification() }
        })
        observers.append(center.addObserver(forName: ExtendedMemorySettings.changed, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.reassessMemory() }
        })
        observers.append(center.addObserver(forName: IntelligencePolicy.changed, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.syncInstalledAndActive() }
        })
        if !isDebugFixtureMode {
            refreshStorage()
        }
    }

    deinit {
        for token in observers { NotificationCenter.default.removeObserver(token) }
    }

    // MARK: - Path Accessors

    func pathBinding(for tab: HubTab) -> Binding<[HubRoute]> {
        Binding(
            get: {
                switch tab {
                case .discover: self.discoverPath
                case .installed: self.installedPath
                case .downloads: self.downloadsPath
                case .updates: self.updatesPath
                case .search: self.searchPath
                }
            },
            set: { newValue in
                switch tab {
                case .discover: self.discoverPath = newValue
                case .installed: self.installedPath = newValue
                case .downloads: self.downloadsPath = newValue
                case .updates: self.updatesPath = newValue
                case .search: self.searchPath = newValue
                }
            }
        )
    }

    func push(_ route: HubRoute, on tab: HubTab? = nil) {
        let target = tab ?? selectedTab
        HubHaptics.selectModel()
        if case .detail(let repoID, _) = route {
            recordRecentlyViewed(repoID)
        }
        switch target {
        case .discover: discoverPath.append(route)
        case .installed: installedPath.append(route)
        case .downloads: downloadsPath.append(route)
        case .updates: updatesPath.append(route)
        case .search: searchPath.append(route)
        }
    }

    // MARK: - Unified Transfer & Queue Management

    private static func readLiveTransfer() -> ActiveTransferSnapshot {
        let t = ModelTransfers.shared
        return ActiveTransferSnapshot(
            model: t.current,
            running: t.running,
            verifying: t.verifying,
            progress: min(1, max(0, t.progress)),
            error: t.error,
            rate: t.bytesPerSecond,
            remaining: t.remainingSeconds,
            canPause: t.canPause,
            canResume: t.canResume,
            threads: t.activeThreads
        )
    }

    func transferState(for model: LocalModel) -> ModelTransferState {
        if installed.contains(where: { $0.digest == model.digest }) {
            let isActive = activeModel?.digest == model.digest
            return .installed(isActive: isActive)
        }
        if transfer.model?.digest == model.digest {
            if transfer.verifying { return .verifying }
            if transfer.running { return .downloading(progress: transfer.progress, canPause: transfer.canPause) }
            return .paused(progress: transfer.progress, failed: transfer.error != nil)
        }
        if let idx = downloadQueue.firstIndex(where: { $0.digest == model.digest }) {
            return .queued(idx + 1)
        }
        return .idle
    }

    func startOrQueueDownload(_ model: LocalModel) {
        #if DEBUG
        if isDebugFixtureMode {
            debugSimulatedTransfer = ActiveTransferSnapshot(
                model: model,
                running: true,
                verifying: false,
                progress: max(0.08, transfer.model?.digest == model.digest ? transfer.progress : 0.14),
                error: nil,
                rate: 48_500_000,
                remaining: 24,
                canPause: true,
                canResume: true,
                threads: ModelTransfers.defaultThreadCount
            )
            transfer = debugSimulatedTransfer!
            return
        }
        #endif
        if transfer.model == nil || transfer.model?.digest == model.digest {
            if UserDefaults.standard.data(forKey: "tuning." + model.digest) == nil,
               let previous = installed.last(where: { $0.repo == model.repo && $0.file == model.file && $0.digest != model.digest }) {
                RuntimeTuning.load(previous).save(model)
            }
            ModelTransfers.shared.start(model)
            transfer = Self.readLiveTransfer()
        } else if !downloadQueue.contains(where: { $0.digest == model.digest }) {
            downloadQueue.append(model)
        }
    }

    func pauseActiveDownload() {
        #if DEBUG
        if isDebugFixtureMode, let current = debugSimulatedTransfer {
            debugSimulatedTransfer = ActiveTransferSnapshot(
                model: current.model,
                running: false,
                verifying: false,
                progress: current.progress,
                error: nil,
                rate: nil,
                remaining: nil,
                canPause: false,
                canResume: true,
                threads: 0
            )
            transfer = debugSimulatedTransfer!
            return
        }
        #endif
        ModelTransfers.shared.pause()
    }

    func cancelActiveDownload() {
        #if DEBUG
        if isDebugFixtureMode {
            debugSimulatedTransfer = nil
            transfer = ActiveTransferSnapshot(model: nil, running: false, verifying: false, progress: 0, error: nil, rate: nil, remaining: nil, canPause: false, canResume: false, threads: 0)
            if !downloadQueue.isEmpty {
                let next = downloadQueue.removeFirst()
                startOrQueueDownload(next)
            }
            return
        }
        #endif
        ModelTransfers.shared.discard()
        advanceQueueIfIdle()
    }

    func removeFromQueue(_ model: LocalModel) {
        downloadQueue.removeAll { $0.digest == model.digest }
    }

    private func handleTransferNotification() {
        guard !isDebugFixtureMode else { return }
        let oldModel = transfer.model
        let oldVerifying = transfer.verifying
        transfer = Self.readLiveTransfer()
        // Files, magnet links and StarMesh bring models without a transfer from the catalogue.
        if installed.count != LocalModel.installed.count { syncInstalledAndActive() }
        if oldModel != transfer.model || oldVerifying != transfer.verifying {
            if oldModel != nil && transfer.model == nil && transfer.error == nil {
                HubHaptics.installComplete()
            }
            syncInstalledAndActive()
            advanceQueueIfIdle()
        }
    }

    private func advanceQueueIfIdle() {
        guard transfer.model == nil, !downloadQueue.isEmpty else { return }
        let next = downloadQueue.removeFirst()
        startOrQueueDownload(next)
    }

    // MARK: - Installed Models, Activation, Favorites & Storage

    func syncInstalledAndActive() {
        guard !isDebugFixtureMode else { return }
        installed = LocalModel.installed
        activeModel = LocalModel.enabled ? LocalModel.selected : nil
        receipts = ModelTransfers.shared.recentDownloads
        if installed.isEmpty {
            updateChanges = []
            updateState = .noModels
        }
        refreshStorage()
    }

    func refreshStorage() {
        let files = installed
        let directory = HubCatalog.cacheDirectory
        let root = LocalModel.directory
        let free = DeviceProfile().storage
        Task {
            let scanned = await Task.detached(priority: .utility) {
                HubStorageSnapshot.scan(files, root: root, cache: directory, deviceFree: free)
            }.value
            self.storage = scanned
        }
    }

    func toggleFavorite(_ id: String) {
        HubHaptics.filterDetent()
        if favorites.contains(id) { favorites.remove(id) }
        else { favorites.insert(id) }
        UserDefaults.standard.set(Array(favorites), forKey: "hub.favorites")
    }

    func recordRecentlyViewed(_ repoID: String) {
        recentlyViewed = [repoID] + recentlyViewed.filter { $0 != repoID }.prefix(11)
        UserDefaults.standard.set(recentlyViewed, forKey: "hub.recent")
    }

    func recordSearch(_ term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 128, !trimmed.contains("://") else { return }
        searchHistory = [trimmed] + searchHistory.filter { $0 != trimmed }.prefix(9)
        UserDefaults.standard.set(searchHistory, forKey: "hub.searchHistory")
    }

    func clearSearchHistory() {
        searchHistory = []
        UserDefaults.standard.removeObject(forKey: "hub.searchHistory")
    }

    func clearCatalogCache() {
        Task {
            await HubCatalog.shared.clearCache()
            refreshStorage()
        }
    }

    func isProtected(_ model: LocalModel) -> Bool {
        let active = activeModel
        return active?.digest == model.digest
            || active?.vision?.digest == model.digest
            || transfer.model?.digest == model.digest
    }

    func activateModel(_ model: LocalModel, onActivated: (() -> Void)? = nil) -> String? {
        guard model.verified, !model.adapter, ManagedAccess.current == .unmanaged else {
            return HybridRuntime.needsCloud.message
        }
        guard model.report?.machine == DeviceProfile().hardware else {
            return hubLabel("bench")
        }
        guard model.readyToActivate else { return memoryLabel("unsupported") }
        if !LocalModel.enabled {
            UserDefaults.standard.set(IntelligencePolicy.current.rawValue, forKey: "local.previous")
        }
        UserDefaults.standard.removeObject(forKey: CustomProvider.selection)
        UserDefaults.standard.set(true, forKey: "independentLocalMode")
        LocalModel.selected = model
        IntelligencePolicy.current = .onDeviceOnly
        NotificationCenter.default.post(name: IntelligencePolicy.changed, object: nil)
        activeModel = model
        HubHaptics.installComplete()
        onActivated?()
        return nil
    }

    func unloadActiveModel() {
        Task {
            await LocalEngine.shared.releaseWeights()
        }
        HubHaptics.downloadPause()
    }

    func verifyIntegrity(_ model: LocalModel, onFinished: @escaping (String?) -> Void) {
        Task {
            do {
                try await Task.detached(priority: .utility) { try model.verify(model.url) }.value
                UserDefaults.standard.set(1, forKey: model.integrityKey)
                HubHaptics.installComplete()
                syncInstalledAndActive()
                onFinished(nil)
            } catch {
                if LocalModel.selected?.digest == model.digest { LocalModel.selected = nil }
                UserDefaults.standard.set(-1, forKey: model.integrityKey)
                HubHaptics.errorRecovery()
                syncInstalledAndActive()
                onFinished(error.localizedDescription)
            }
        }
    }

    func deleteModels(_ targets: [LocalModel]) -> String? {
        if isDebugFixtureMode {
            let digests = Set(targets.map(\.digest))
            installed.removeAll { digests.contains($0.digest) }
            refreshStorage()
            return nil
        }
        var remaining = LocalModel.installed
        var lastError: String?
        for model in targets where remaining.contains(model) && !isProtected(model) {
            guard model.digest.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
                lastError = L10n.string("intelligence.compatibility.unsupported", table: .intelligence)
                continue
            }
            do {
                do { try FileManager.default.removeItem(at: model.url) }
                catch CocoaError.fileNoSuchFile { /* stale registry entry */ }
                remaining.removeAll { $0.digest == model.digest }
                model.clearRuntimeData()
                UserDefaults.standard.removeObject(forKey: model.integrityKey)
            } catch {
                lastError = error.localizedDescription
            }
        }
        if remaining.count < LocalModel.installed.count {
            TouchFeedback.shared.play(.delete)
        }
        LocalModel.installed = remaining
        ModelTransfers.shared.notify()
        syncInstalledAndActive()
        return lastError
    }

    // MARK: - Discover Catalog Loading

    private func reassessMemory() async {
        let policy = ExtendedMemorySettings.current
        let catalog = catalogItems.map(\.repo), search = searchResults.map(\.repo)
        let ranked = await Self.rankOffMain(catalog)
        if policy == .current, catalogItems.map(\.id) == catalog.map(\.id) { catalogItems = ranked }
        let hits = await Self.rankOffMain(search)
        if policy == .current, searchResults.map(\.id) == search.map(\.id) { searchResults = hits }
    }

    func ensureDiscoverLoaded() {
        guard !isDebugFixtureMode, !hasLoadedDiscover, !catalogLoading else { return }
        loadDiscover(refresh: false)
    }

    func loadDiscover(refresh: Bool) {
        guard !isDebugFixtureMode else { return }
        discoverTask?.cancel()
        catalogLoading = true
        catalogError = nil
        discoverTask = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.catalogLoading = false } }
            do {
                var repos = [HubRepository]()
                var seen = Set<String>()
                var isStale = false
                let profile = DeviceProfile()
                let budget = min(profile.storage, profile.available > 0 ? profile.available : profile.physical / 2)
                let scale = min(4, max(1, budget / 2_000_000_000))

                async let popularPage = HubCatalog.shared.page(query: "", sort: "downloads", refresh: refresh)
                async let trendingPage = try? HubCatalog.shared.page(query: "", sort: "trendingScore", refresh: refresh)
                async let latestPage = try? HubCatalog.shared.page(query: "", sort: "createdAt", refresh: refresh)
                async let sizedPage = try? HubCatalog.shared.page(query: "\(scale)B", sort: "downloads", refresh: refresh)

                let main = try await popularPage
                try Task.checkCancellation()
                isStale = main.stale
                nextCursor = main.next

                var candidates = main.items
                if let t = await trendingPage { candidates += t.items; isStale = isStale || t.stale }
                if let l = await latestPage { candidates += l.items; isStale = isStale || l.stale }
                if let s = await sizedPage { candidates += s.items; isStale = isStale || s.stale }

                for repo in candidates where seen.insert(repo.id.lowercased()).inserted {
                    repos.append(repo)
                }

                let initialRanked = await Self.rankOffMain(repos)
                try Task.checkCancellation()
                catalogItems = initialRanked
                catalogStale = isStale
                hasLoadedDiscover = true

                // Hydrate LFS weights & hashes for top distinct families so verified compatibility is accurate
                let shortlist = Self.hydrationShortlist(from: initialRanked, limit: 12)
                if !shortlist.isEmpty {
                    let details = await withTaskGroup(of: HubRepository?.self) { group in
                        for id in shortlist {
                            group.addTask {
                                if isStale { return await HubCatalog.shared.cachedRepository(id) }
                                return try? await HubRepository.fetch(id, refresh: refresh)
                            }
                        }
                        var map = [String: HubRepository]()
                        for await item in group { if let item { map[item.id] = item } }
                        return map
                    }
                    try Task.checkCancellation()
                    if !details.isEmpty {
                        let merged = repos.map { details[$0.id] ?? $0 }
                        catalogItems = await Self.rankOffMain(merged)
                    }
                }
            } catch {
                if !Task.isCancelled {
                    if catalogItems.isEmpty {
                        catalogError = error.localizedDescription
                    } else {
                        catalogStale = true
                    }
                }
            }
        }
    }

    // MARK: - Search Execution

    func runSearch(debounce: Bool = true) {
        if isDebugFixtureMode {
            let term = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            searchResults = catalogItems.filter { item in
                let matchesText = term.isEmpty
                    || item.repo.id.lowercased().contains(term)
                    || item.repo.family.lowercased().contains(term)
                    || item.repo.tags.contains(where: { $0.lowercased().contains(term) })
                return matchesText && activeFilters.accepts(item)
            }
            return
        }
        searchTask?.cancel()
        let term = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            searchResults = []
            searchError = nil
            searchLoading = false
            return
        }
        searchLoading = true
        searchError = nil
        searchTask = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.searchLoading = false } }
            do {
                if debounce { try await Task.sleep(for: .milliseconds(280)) }
                try Task.checkCancellation()
                let page = try await HubCatalog.shared.page(query: term, sort: "downloads", refresh: false)
                try Task.checkCancellation()
                var repos = page.items
                let initial = await Self.rankOffMain(repos)
                try Task.checkCancellation()
                searchResults = initial
                searchStale = page.stale
                recordSearch(term)

                let shortlist = Self.hydrationShortlist(from: initial, limit: 8)
                if !shortlist.isEmpty {
                    let details = await withTaskGroup(of: HubRepository?.self) { group in
                        for id in shortlist {
                            group.addTask { try? await HubRepository.fetch(id, refresh: false) }
                        }
                        var map = [String: HubRepository]()
                        for await value in group { if let value { map[value.id] = value } }
                        return map
                    }
                    try Task.checkCancellation()
                    if !details.isEmpty {
                        repos = repos.map { details[$0.id] ?? $0 }
                        searchResults = await Self.rankOffMain(repos)
                    }
                }
            } catch {
                if !Task.isCancelled {
                    searchError = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Updates Engine (All 7 States + Safe Atomic Upgrades)

    func ensureUpdatesChecked() {
        guard !isDebugFixtureMode else { return }
        if installed.isEmpty {
            updateState = .noModels
            return
        }
        guard !hasCheckedUpdates else { return }
        checkUpdates()
    }

    func checkUpdates() {
        guard !isDebugFixtureMode else { return }
        updatesTask?.cancel()
        let models = installed.filter { $0.origin == nil }
        guard !models.isEmpty else {
            updateChanges = []
            updateState = .noModels
            return
        }
        let repos = Set(models.map(\.repo)).sorted()
        updateState = .checking(completed: 0, total: repos.count)
        updatesTask = Task { [weak self] in
            guard let self else { return }
            var found = [UpdateChange]()
            var incomplete = false
            var succeededAny = false
            let known = Set(models.map(\.digest))
            var families = Set<String>()
            var completed = 0

            for name in repos {
                guard !Task.isCancelled else { return }
                let current = models.filter { $0.repo == name }
                do {
                    let detailPage = try await HubCatalog.shared.page(query: name, sort: "createdAt", refresh: true)
                    try Task.checkCancellation()
                    if detailPage.stale { incomplete = true } else { succeededAny = true }
                    guard let repository = detailPage.items.first, repository.id.lowercased() == name.lowercased() else {
                        throw URLError(.badServerResponse)
                    }
                    let options = repository.variants
                    if options.isEmpty { incomplete = true }
                    for old in current {
                        if let match = options.first(where: { $0.file == old.file }) {
                            if match.digest != old.digest && !known.contains(match.digest) {
                                found.append(UpdateChange(kind: .weights, current: old, candidate: match, repository: repository))
                            } else if match.digest == old.digest && match.revision != old.revision {
                                found.append(UpdateChange(kind: .revision, current: old, candidate: match, repository: repository))
                            }
                        } else {
                            incomplete = true
                        }
                        guard !old.adapter, old.digest == current.first(where: { !$0.adapter })?.digest else { continue }
                        let seenQuants = Set(current.map(\.quant))
                        for variant in options where !variant.adapter && !seenQuants.contains(variant.quant) && !known.contains(variant.digest) && variant.issue == nil {
                            found.append(UpdateChange(kind: .quantization, current: old, candidate: variant, repository: repository))
                        }
                        let key = [repository.author, repository.family, repository.derivation, repository.generation].joined(separator: "/")
                        guard repository.generation != repository.family, families.insert(key).inserted else { continue }
                        let page = try await HubCatalog.shared.page(query: repository.family, sort: "createdAt", refresh: true)
                        try Task.checkCancellation()
                        if page.stale { incomplete = true }
                        if let newer = page.items.first(where: { candidate in
                            candidate.author == repository.author && candidate.family == repository.family &&
                            candidate.derivation == repository.derivation &&
                            candidate.generation.compare(repository.generation, options: .numeric) == .orderedDescending &&
                            candidate.id != repository.id
                        }), let detail = try? await HubRepository.fetch(newer.id, refresh: true) {
                            let choices = detail.variants.filter { !$0.adapter && !known.contains($0.digest) }
                            if let next = choices.first(where: { $0.quant == old.quant }) ?? choices.first {
                                found.append(UpdateChange(kind: .generation, current: old, candidate: next, repository: detail))
                            }
                        }
                    }
                } catch {
                    if Task.isCancelled { return }
                    incomplete = true
                }
                completed += 1
                self.updateState = .checking(completed: completed, total: repos.count)
            }

            let now = Date()
            self.lastCheckedUpdatesAt = now
            self.hasCheckedUpdates = true
            self.updateChanges = found
            if !found.isEmpty {
                self.updateState = .available(count: found.count, lastChecked: now, partial: incomplete)
            } else if incomplete && !succeededAny {
                self.updateState = .offline(lastChecked: now)
            } else {
                self.updateState = .upToDate(lastChecked: now)
            }
        }
    }

    func queueAllPrimaryUpdates() {
        let primaries = updateChanges.filter { $0.kind == .weights || $0.kind == .generation }.map(\.candidate)
        guard !primaries.isEmpty else { return }
        HubHaptics.downloadStart()
        for candidate in primaries {
            startOrQueueDownload(candidate)
        }
    }

    var updateLine: String {
        switch updateState {
        case .noModels: words("Nothing to check")
        case .checking: words("Checking")
        case .upToDate where lastCheckedUpdatesAt == nil: words("Not checked yet")
        case .upToDate: words("Everything is up to date")
        case .available(let count, _, _): count == 1 ? words("1 update") : String(format: words("%lld updates"), count)
        case .offline: words("Could not check")
        }
    }

    // MARK: - Curated Discover Slices (Strict Real-Data Gating)

    /// Featured models: diverse families with verified runnable weights first.
    var featuredItems: [HubRanking.Item] {
        let pool = catalogItems.filter(\.runnable)
        let source = pool.isEmpty ? catalogItems.filter { $0.repo.mayRun } : pool
        let leads = HubRanking.groups(source).map(\.lead)
        return Array(leads.prefix(5))
    }

    /// Recommended for Your Device: STRICTLY verified compatible models only (never provisional/unverified!).
    var recommendedForDevice: [HubRanking.Item] {
        let featuredIDs = Set(featuredItems.prefix(2).map(\.id))
        return catalogItems
            .filter { $0.runnable && $0.rating.fits && !featuredIDs.contains($0.id) }
            .prefix(6)
            .map { $0 }
    }

    var recentlyReleased: [HubRanking.Item] {
        catalogItems
            .filter { $0.repo.mayRun && $0.repo.createdAt != nil }
            .sorted { ($0.repo.createdAt ?? .distantPast) > ($1.repo.createdAt ?? .distantPast) }
            .prefix(6)
            .map { $0 }
    }

    var modelFamilies: [(family: HubModelFamily, items: [HubRanking.Item])] {
        let grouped = Dictionary(grouping: catalogItems.filter(\.repo.mayRun)) {
            HubModelFamily.resolve(repo: $0.repo.id, family: $0.repo.family)
        }
        return HubModelFamily.allCases.compactMap { fam in
            guard let list = grouped[fam], !list.isEmpty else { return nil }
            return (fam, list)
        }
    }

    func items(for capability: HubCapability) -> [HubRanking.Item] {
        catalogItems.filter { capability.matches($0) && ($0.repo.mayRun || capability == .imageGeneration || capability == .speechAudio || capability == .embedding) }
    }

    var recentlyViewedItems: [HubRanking.Item] {
        let map = Dictionary(uniqueKeysWithValues: catalogItems.map { ($0.id.lowercased(), $0) })
        return recentlyViewed.compactMap { map[$0.lowercased()] }
    }

    // MARK: - Off-Main Ranking Helpers

    private nonisolated static func rankOffMain(_ repos: [HubRepository]) async -> [HubRanking.Item] {
        await Task.detached(priority: .userInitiated) {
            let ranked = HubRanking().rank(repos)
            return ranked.filter(\.runnable) + ranked.filter { !$0.runnable && $0.repo.mayRun } + ranked.filter { !$0.repo.mayRun }
        }.value
    }

    private static func hydrationShortlist(from ranked: [HubRanking.Item], limit: Int) -> [String] {
        let eligible = ranked.filter { $0.rating.provisional && $0.repo.mayRun }
        let leads = HubRanking.groups(eligible).map(\.lead.id)
        let leadSet = Set(leads)
        let extras = eligible.map(\.id).filter { !leadSet.contains($0) }
        return Array((leads + extras).prefix(limit))
    }

    // MARK: - DEBUG Visual Verification Fixtures (Never Touches Real User Storage)

    #if DEBUG
    private func configureDebugFixtures(args: [String]) {
        isDebugFixtureMode = true
        hasLoadedDiscover = true
        hasCheckedUpdates = true

        func makeRepo(
            id: String,
            arch: String,
            params: Int64,
            ctx: Int,
            license: String,
            tags: [String],
            downloads: Int,
            daysAgo: Double,
            variants: [(file: String, size: Int64, sha: String)]
        ) -> HubRepository {
            let date = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-daysAgo * 86400))
            let siblings = variants.map { v in
                ["rfilename": v.file, "lfs": ["sha256": v.sha, "size": v.size]] as [String: Any]
            }
            let payload: [String: Any] = [
                "id": id,
                "sha": "a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2",
                "author": String(id.prefix(while: { $0 != "/" })),
                "downloads": downloads,
                "trendingScore": Double(downloads) / 5000.0,
                "createdAt": date,
                "pipeline_tag": "text-generation",
                "tags": tags,
                "gguf": ["architecture": arch, "context_length": ctx, "total": params],
                "cardData": ["license": license, "language": ["en", "zh", "ja"], "tags": tags],
                "siblings": siblings
            ]
            let data = try! JSONSerialization.data(withJSONObject: payload)
            return try! JSONDecoder().decode(HubRepository.self, from: data)
        }

        let d1 = String(repeating: "1", count: 64)
        let d2 = String(repeating: "2", count: 64)
        let d3 = String(repeating: "3", count: 64)
        let d4 = String(repeating: "4", count: 64)
        let d5 = String(repeating: "5", count: 64)
        let d6 = String(repeating: "6", count: 64)
        let d7 = String(repeating: "7", count: 64)
        let d8 = String(repeating: "8", count: 64)
        let d9 = String(repeating: "9", count: 64)

        let fixtureRepos = [
            makeRepo(
                id: "Qwen/Qwen3.5-4B-Instruct-GGUF",
                arch: "qwen35", params: 4_000_000_000, ctx: 32768, license: "apache-2.0",
                tags: ["conversational", "reasoning", "tools", "multilingual", "vision"],
                downloads: 482_000, daysAgo: 4,
                variants: [
                    ("Qwen3.5-4B-Instruct-Q4_K_M.gguf", 2_480_000_000, d1),
                    ("Qwen3.5-4B-Instruct-Q6_K.gguf", 3_290_000_000, d2),
                    ("Qwen3.5-4B-Instruct-Q8_0.gguf", 4_180_000_000, d3)
                ]
            ),
            makeRepo(
                id: "deepseek-ai/DeepSeek-R1-Distill-Qwen-1.5B-GGUF",
                arch: "qwen2", params: 1_500_000_000, ctx: 32768, license: "mit",
                tags: ["reasoning", "coding", "chat", "distill"],
                downloads: 615_000, daysAgo: 11,
                variants: [
                    ("DeepSeek-R1-Distill-Qwen-1.5B-Q4_K_M.gguf", 1_040_000_000, d4),
                    ("DeepSeek-R1-Distill-Qwen-1.5B-Q8_0.gguf", 1_780_000_000, d5)
                ]
            ),
            makeRepo(
                id: "google/gemma-3-4b-it-GGUF",
                arch: "gemma3", params: 4_000_000_000, ctx: 131072, license: "apache-2.0",
                tags: ["vision", "image-text-to-text", "multilingual", "chat"],
                downloads: 390_000, daysAgo: 7,
                variants: [
                    ("gemma-3-4b-it-Q4_K_M.gguf", 2_520_000_000, d6),
                    ("mmproj-gemma-3-4b-F16.gguf", 420_000_000, d7)
                ]
            ),
            makeRepo(
                id: "mistralai/Ministral-3B-Instruct-GGUF",
                arch: "llama", params: 3_000_000_000, ctx: 32768, license: "apache-2.0",
                tags: ["chat", "tools", "coding", "instruct"],
                downloads: 274_000, daysAgo: 18,
                variants: [
                    ("Ministral-3B-Instruct-Q4_K_M.gguf", 1_890_000_000, d8)
                ]
            ),
            makeRepo(
                id: "HuggingFaceTB/SmolLM3-1.7B-Instruct-GGUF",
                arch: "smollm3", params: 1_700_000_000, ctx: 16384, license: "apache-2.0",
                tags: ["chat", "assistant", "lightweight"],
                downloads: 218_000, daysAgo: 2,
                variants: [
                    ("SmolLM3-1.7B-Instruct-Q4_K_M.gguf", 1_080_000_000, d9)
                ]
            ),
            makeRepo(
                id: "microsoft/Phi-4-mini-instruct-GGUF",
                arch: "phi3", params: 3_800_000_000, ctx: 65536, license: "mit",
                tags: ["reasoning", "coding", "tools", "chat"],
                downloads: 342_000, daysAgo: 14,
                variants: [
                    ("Phi-4-mini-instruct-Q4_K_M.gguf", 2_310_000_000, String(repeating: "a", count: 64))
                ]
            ),
            makeRepo(
                id: "meta-llama/Llama-3.2-3B-Instruct-GGUF",
                arch: "llama", params: 3_200_000_000, ctx: 131072, license: "apache-2.0",
                tags: ["chat", "assistant", "multilingual", "tools"],
                downloads: 520_000, daysAgo: 26,
                variants: [
                    ("Llama-3.2-3B-Instruct-Q4_K_M.gguf", 2_010_000_000, String(repeating: "b", count: 64))
                ]
            )
        ]

        let device = DeviceProfile()
        let ranking = HubRanking(device: device, storage: 64_000_000_000, installed: [])
        catalogItems = ranking.rank(fixtureRepos)
        recentlyViewed = ["Qwen/Qwen3.5-4B-Instruct-GGUF", "google/gemma-3-4b-it-GGUF"]
        searchHistory = ["Qwen3.5", "DeepSeek", "Gemma vision"]

        if args.contains("-debug-hub-empty") {
            installed = []
            activeModel = nil
            receipts = []
            updateChanges = []
            updateState = .noModels
            storage = HubStorageSnapshot(weights: 0, adapters: 0, voices: 0, staging: 0, cache: 0, deviceFree: 64_000_000_000)
        } else {
            let m1 = fixtureRepos[0].variants[0]
            let m2 = fixtureRepos[1].variants[0]
            let m3 = fixtureRepos[4].variants[0]
            UserDefaults.standard.set(1, forKey: m1.integrityKey)
            UserDefaults.standard.set(1, forKey: m2.integrityKey)
            UserDefaults.standard.set(1, forKey: m3.integrityKey)
            installed = [m1, m2, m3]
            activeModel = m1
            favorites = [m1.repo, m2.repo]
            storage = HubStorageSnapshot(
                weights: m1.size + m2.size + m3.size,
                adapters: 420_000_000,
                voices: 185_000_000,
                staging: args.contains("-debug-hub-downloading") ? 640_000_000 : 0,
                cache: 24_800_000,
                deviceFree: 61_400_000_000
            )
            let updatedCandidate = LocalModel(
                repo: m2.repo,
                revision: "f9e8d7c6b5a4f9e8d7c6b5a4f9e8d7c6b5a4f9e8",
                file: m2.file,
                digest: String(repeating: "c", count: 64),
                size: 1_062_000_000,
                architecture: m2.architecture,
                license: m2.license,
                context: m2.context,
                parameterTotal: m2.parameterTotal
            )
            updateChanges = [
                UpdateChange(kind: .weights, current: m2, candidate: updatedCandidate, repository: fixtureRepos[1]),
                UpdateChange(kind: .quantization, current: m1, candidate: fixtureRepos[0].variants[1], repository: fixtureRepos[0])
            ]
            lastCheckedUpdatesAt = Date().addingTimeInterval(-180)
            updateState = .available(count: updateChanges.count, lastChecked: lastCheckedUpdatesAt!, partial: false)
        }

        if args.contains("-debug-hub-downloading"), let downloadingModel = fixtureRepos[2].variants.first {
            debugSimulatedTransfer = ActiveTransferSnapshot(
                model: downloadingModel,
                running: true,
                verifying: false,
                progress: 0.42,
                error: nil,
                rate: 52_400_000,
                remaining: 28,
                canPause: true,
                canResume: true,
                threads: ModelTransfers.defaultThreadCount
            )
            transfer = debugSimulatedTransfer!
            if let queued = fixtureRepos[5].variants.first {
                downloadQueue = [queued]
            }
        }

        if let tabIdx = args.firstIndex(of: "-debug-hub-tab"), tabIdx + 1 < args.count,
           let raw = Int(args[tabIdx + 1]), let tab = HubTab(rawValue: raw) {
            selectedTab = tab
        }
        if args.contains("-debug-hub-detail") {
            discoverPath = [.detail(fixtureRepos[0].id, true)]
        }
        if args.contains("-debug-hub-studio"), let first = installed.first ?? fixtureRepos[0].variants.first {
            discoverPath = [.studio(first, first.digest)]
        }
    }
    #endif
}

// MARK: - Search & Discovery Filter Model

struct HubFilterCriteria: Equatable, Sendable {
    var capability: HubCapability? = nil
    var family: HubModelFamily? = nil
    var architecture = ""
    var quant = ""
    var license = ""
    var language = ""
    var sizeTier = 0 // 0=All, 1=<=1B, 2=1-4B, 3=4-8B, 4=8B+
    var onlyFitsDevice = false
    var visionOnly = false
    var reasoningOnly = false
    var toolsOnly = false

    var activeCount: Int {
        var c = 0
        if capability != nil { c += 1 }
        if family != nil { c += 1 }
        if !architecture.isEmpty { c += 1 }
        if !quant.isEmpty { c += 1 }
        if !license.isEmpty { c += 1 }
        if !language.isEmpty { c += 1 }
        if sizeTier > 0 { c += 1 }
        if onlyFitsDevice { c += 1 }
        if visionOnly { c += 1 }
        if reasoningOnly { c += 1 }
        if toolsOnly { c += 1 }
        return c
    }

    var isDefault: Bool { activeCount == 0 }

    func accepts(_ item: HubRanking.Item) -> Bool {
        let repo = item.repo
        if let capability, !capability.matches(item) { return false }
        if let family, HubModelFamily.resolve(repo: repo.id, family: repo.family) != family { return false }
        if !architecture.isEmpty && repo.gguf?.architecture != architecture { return false }
        if !quant.isEmpty && !repo.formats.contains(quant) { return false }
        if !license.isEmpty && repo.cardData?.license != license { return false }
        if !language.isEmpty && !repo.languages.contains(language) { return false }
        if visionOnly && !repo.vision { return false }
        if reasoningOnly && !repo.reasoning { return false }
        if toolsOnly && !repo.tools { return false }
        if onlyFitsDevice && !item.runnable { return false }
        if sizeTier > 0 {
            guard let count = item.parameterCount else { return false }
            let bounds: [Int64] = [0, 1_000_000_000, 4_000_000_000, 8_000_000_000, Int64.max]
            guard count > bounds[sizeTier - 1] && count <= bounds[sizeTier] else { return false }
        }
        return true
    }
}
