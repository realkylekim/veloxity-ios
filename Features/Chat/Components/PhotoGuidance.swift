import SwiftUI
import UIKit

/// The presenter owns only a route. The composer keeps the original draft, selection and undo stack.
@MainActor final class PhotoGuidance {
    weak var host: UIViewController?
    private weak var sheet: UIViewController?
    private var pending: Task<Void, Never>?
    var selection: PhotoModel?
    var switchMode: ((Bool) -> Void)?

    func reset() {
        pending?.cancel()
        selection = nil
        sheet?.dismiss(animated: false)
    }

    @discardableResult
    func check(_ files: [DraftFile], in dock: GlassInput, owner: String? = nil) -> Bool {
        let images = files.filter(\.isImage)
        guard let first = images.first else {
            pending?.cancel()
            return true
        }
        // A connection returning between picking and sending must not move a local photo online.
        let keepLocal = selection?.onDevice == true && IntelligencePolicy.current == .automatic
        let scope = PhotoModel.Scope.chat(owner: owner, privateReply: dock.replyTo?.local == true || keepLocal)
        return check(scope, preview: first.bytes, count: images.count, total: files.count,
                     plugin: dock.selectedPlugin != nil ? dock : nil)
    }

    @discardableResult
    func check(_ scope: PhotoModel.Scope, preview: Data, count: Int = 1, total: Int = 1,
               plugin: GlassInput? = nil, alternative: PhotoModel.Scope? = nil) -> Bool {
        pending?.cancel()
        let current = [selection, scope.current].compactMap { $0 }.first { scope.permits($0, count: count) }
        if let current, total <= 6, plugin == nil {
            selection = current
            return true
        }
        // A single picker delivery can invoke the receive callback once per file.
        pending = Task { [weak self, weak plugin] in
            await Task.yield()
            guard !Task.isCancelled, let self, let host, host.viewIfLoaded?.window != nil,
                  host.presentedViewController == nil, sheet?.presentingViewController == nil else { return }
            let options = PhotoOptions(scope: scope, alternative: alternative, current: current, count: count,
                                       tooMany: total > 6, hasTool: plugin != nil)
            let page = PhotoModelSheet(options: options, preview: preview) { [weak self, weak plugin] model in
                guard let self else { return }
                plugin?.selectedPlugin = nil
                selection = model
                switchMode?(!model.onDevice)
            }
            let controller = UIHostingController(rootView: page.typed())
            controller.modalPresentationStyle = .pageSheet
            if let presentation = controller.sheetPresentationController {
                presentation.detents = [.medium(), .large()]
                presentation.prefersGrabberVisible = true
                presentation.prefersScrollingExpandsWhenScrolledToEdge = false
                if host.traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
                    presentation.selectedDetentIdentifier = .large
                }
            }
            sheet = controller
            host.present(controller, animated: true)
        }
        return false
    }
}

@MainActor final class PhotoOptions: ObservableObject {
    struct Option: Identifiable {
        let model: PhotoModel
        let fit: PhotoPair.Fit?
        var id: String {
            if case .local(let pair) = model { return pair.base.digest + pair.projector.digest }
            return model.title
        }
        var available: Bool { fit.map { $0.fits && $0.enoughSpace } ?? true }
    }

    let scope: PhotoModel.Scope
    let alternative: PhotoModel.Scope?
    let current: PhotoModel?
    let count: Int
    let tooMany: Bool
    let hasTool: Bool
    @Published private(set) var items: [Option] = []
    @Published private(set) var loading = false
    @Published private(set) var offline = HybridRuntime.offline
    @Published private(set) var working: Option?
    @Published private(set) var progress: Double?
    @Published private(set) var paused = false
    @Published private(set) var message: String?
    @Published private(set) var unknown: PhotoModel?
    private(set) var detected: PhotoModel?
    private var transferID: String?
    private var job: Task<Void, Never>?
    private var variants = PhotoPair.catalog
    private var onlineModels = [PhotoModel]()

    init(scope: PhotoModel.Scope, alternative: PhotoModel.Scope?, current: PhotoModel?,
         count: Int, tooMany: Bool, hasTool: Bool) {
        self.scope = scope
        self.alternative = alternative
        self.current = current
        self.count = count
        self.tooMany = tooMany
        self.hasTool = hasTool
    }

    private var allowsDevice: Bool {
        (scope == .device || alternative == .device) && (try? HybridRuntime.checkDevice()) != nil
    }

    private func refresh() {
        let installed = PhotoPair.installed
        var result = [Option]()
        if let current { result.append(Option(model: current, fit: nil)) }
        if allowsDevice {
            if AppleModel.supportsImages { result.append(.init(model: .apple, fit: nil)) }
            if count <= 3 {
                let pairs = PhotoPair.options(installed: installed, variants: variants, preferred: LocalModel.selected)
                let device = DeviceProfile()
                result += pairs.map { .init(model: .local($0), fit: $0.fit(installed: installed, device: device)) }
            }
        }
        let cloud = onlineModels.map { Option(model: $0, fit: nil) }
        if scope == .device { result += cloud } else { result.insert(contentsOf: cloud, at: 0) }
        var seen = Set<String>()
        result = result.filter { seen.insert($0.id).inserted }
        items = result.filter(\.available) + result.filter { !$0.available }
    }

    func load() async {
        guard !tooMany else { return }
        offline = HybridRuntime.offline
        loading = true
        message = nil
        unknown = nil
        detected = nil
        onlineModels = []
        defer { loading = false }
        let onlineScope = scope == .device ? alternative : scope
        if let onlineScope, !offline, let model = onlineScope.current, onlineScope.permits(model, count: count) {
            onlineModels = [model]
        }
        refresh()
        if let onlineScope, case .provider(let id) = onlineScope, !offline, let engine = try? AIHub.shared.engine() {
            for service in engine.registry.snapshot.value.providers where service.isOn { _ = try? await engine.models.refresh(service.id) }
            guard !Task.isCancelled, CustomProvider.selected == id else { return }
            let state = engine.registry.snapshot.value
            onlineModels += PhotoModel.providerModels(state)
            // The model for conversations may read pictures without being picked for them.
            // Never opt a local draft into that route.
            if case .model(let main)? = state.routing.choices[.chat]?.first {
                let active = PhotoModel.provider(id: main.provider.uuidString, model: main.name)
                if scope == onlineScope, !hasTool, onlineModels.contains(active), scope.permits(active, count: count) {
                    detected = active
                    return
                }
                if onlineModels.isEmpty, state.model(main)?.can(.vision).answer != .no { unknown = active }
            }
            refresh()
        }
        guard allowsDevice, count <= 3, current == nil else { return }
        if let selected = LocalModel.selected,
           let repo = await HubCatalog.shared.cachedRepository(selected.repo),
           repo.sha == selected.revision, !Task.isCancelled {
            variants = PhotoPair.catalog + repo.variants
            refresh()
        }
    }

    func stop() {
        job?.cancel()
        job = nil
        let transfer = ModelTransfers.shared
        if let transferID, transfer.current?.digest == transferID, transfer.canPause { transfer.pause() }
        transferID = nil
    }

    func pause() {
        stop()
        paused = true
    }

    func choose(_ option: Option, accept: @escaping (PhotoModel) -> Void) {
        guard job == nil, option.available else { return }
        message = nil
        paused = false
        working = option
        job = Task { [weak self] in
            guard let self else { return }
            do {
                if case .local(let pair) = option.model {
                    try HybridRuntime.checkDevice()
                    try await install(pair)
                    progress = nil
                    try await LocalEngine.shared.validateVision(pair)
                }
                try Task.checkCancellation()
                guard scope.permits(option.model, count: count) || alternative?.permits(option.model, count: count) == true
                else { throw HybridRuntime.needsCloud }
                accept(option.model)
            } catch {
                guard !Task.isCancelled else { return }
                offline = HybridRuntime.offline
                message = message ?? L10n.string("photo.failed", table: .chat)
                working = nil
                transferID = nil
                progress = nil
                job = nil
                refresh()
            }
        }
    }

    private func install(_ pair: PhotoPair) async throws {
        let transfer = ModelTransfers.shared
        let pending = pair.missing(from: PhotoPair.installed)
        let total = pending.reduce(Int64(0)) { $0 + $1.size }
        var finished: Int64 = 0
        for file in pending {
            try Task.checkCancellation()
            guard !HybridRuntime.offline else { throw URLError(.notConnectedToInternet) }
            if let other = transfer.current, other.digest != file.digest {
                message = L10n.format("photo.busy", table: .chat, other.name)
                throw CancellationError()
            }
            if !transfer.running {
                transferID = file.digest
                transfer.start(file)
            }
            let updates = NotificationCenter.default.notifications(named: ModelTransfers.changed)
            func update() {
                progress = transfer.verifying ? nil : (Double(finished) + transfer.progress * Double(file.size)) / Double(total)
            }
            if transfer.running && transfer.current?.digest == file.digest {
                update()
                for await _ in updates {
                    try Task.checkCancellation()
                    guard transfer.running && transfer.current?.digest == file.digest else { break }
                    update()
                }
            }
            try Task.checkCancellation()
            guard !pair.missing(from: PhotoPair.installed).contains(file) else {
                throw URLError(.cannotLoadFromNetwork)
            }
            finished += file.size
            transferID = nil
        }
    }
}
