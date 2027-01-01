import SwiftUI
import UIKit

@MainActor final class ModelHub:UIViewController {
    nonisolated static let entry = "I don't want to use Xythera Cloud Service"
    private let transfer = ModelTransfers.shared
    private let live = StudioSession()
    private var inspect: ((LocalModel) -> Void)?
    private var browse: ((String) -> Void)?
    private var pop: (() -> Void)?
    private var selected:LocalModel?
    private var benchmark:Task<Void,Never>?
    private var failure:String?
    private var activation:(()->Void)?
    static func show(_ host:UIViewController,activated:(()->Void)? = nil) {
        let hub = ModelHub()
        hub.activation = activated
        let nav = UINavigationController(rootViewController:hub)
        nav.setNavigationBarHidden(true,animated:false)
        host.present(nav.asPage(),animated:true)
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        if let selected {
            NotificationCenter.default.addObserver(self,selector:#selector(changed),name:ModelTransfers.changed,object:nil)
            mount(ModelStudio(model:selected,session:live) { [weak self] action in
                self?.perform(action, selected)
            })
            render()
        } else {
            mount(HubBrowser(activation:activation, close:{ [weak self] in self?.dismiss(animated:true) },
                             leave:{ [weak self] in self?.leave() }))
        }
    }

    private func mount<Content: View>(_ content:Content) {
        let host = UIHostingController(rootView:content.typed())
        addChild(host)
        view.install(host.view)
        host.view.pinEdges(to:view)
        host.didMove(toParent:self)
    }

    override func viewDidDisappear(_ animated:Bool) {
        super.viewDidDisappear(animated)
        benchmark?.cancel()
    }

    @objc private func changed() { live.refresh() }
    private func render() {
        live.running = benchmark != nil
        live.checking = checking != nil
        live.failure = failure
        live.refresh()
    }

    private var checking:String?
    private func recheck(_ model:LocalModel) {
        guard checking == nil, benchmark == nil else { return }
        checking = model.digest
        failure = nil
        render()
        Task { [weak self] in
            do {
                try await Task.detached(priority:.utility) { try model.verify(model.url) }.value
                UserDefaults.standard.set(1,forKey:model.integrityKey)
                TouchFeedback.shared.play(.confirm)
            } catch {
                if LocalModel.selected?.digest == model.digest { LocalModel.selected = nil }
                UserDefaults.standard.set(-1,forKey:model.integrityKey)
                if self?.selected?.digest == model.digest { self?.failure = error.localizedDescription }
            }
            self?.checking = nil
            self?.render()
        }
    }
    private func perform(_ action:StudioCommand, _ m:LocalModel) {
        guard selected?.digest == m.digest else { return }
        switch action {
        case .download:
            if UserDefaults.standard.data(forKey:"tuning."+m.digest) == nil,
               let previous = LocalModel.installed.last(where: { $0.repo == m.repo && $0.file == m.file && $0.digest != m.digest }) {
                RuntimeTuning.load(previous).save(m)
            }
            transfer.start(m)
        case .pause: transfer.pause()
        case .cancel: transfer.discard()
        case .verify: recheck(m)
        case .run: measure(m)
        case .stop: benchmark?.cancel()
        case .activate: use(m)
        case .leave: leave()
        case .remove: remove(m)
        case .inspect(let other): inspect?(other)
        case .variants: browse?(m.repo)
        case .output:
            ActionPalette(L10n.string("settings.model_hub.model_output",table:.settings),detail:live.sample).show(in:self)
        }
    }

    private func measure(_ m:LocalModel) {
        guard benchmark == nil, checking == nil, m.verified, !m.adapter else { return }
        failure = nil
        live.sample = ""
        let stream = live
        benchmark = Task { [weak self] in
            do {
                let (text,run) = try await LocalEngine.shared.generate(url:m.url,instruction:"Answer in English.",history:[],prompt:"Explain in two sentences why leaves change color in autumn.",limit:m.architecture.hasPrefix("qwen") ? 512 : 96) { answer in
                    await MainActor.run { stream.sample = answer }
                }
                try Task.checkCancellation()
                m.recordBenchmark(run)
                stream.sample = text
                TouchFeedback.shared.play(.confirm)
            } catch { if !Task.isCancelled { self?.failure = error.localizedDescription } }
            guard self?.live === stream else { return }
            self?.benchmark = nil
            self?.render()
        }
        render()
    }
    private func remove(_ m:LocalModel) {
        let alert = UIAlertController(title:L10n.string("settings.model_hub.delete_model", table: .settings),message:m.file,preferredStyle:.alert)
        alert.addAction(UIAlertAction(title:L10n.string("settings.custom_provider_settings.cancel", table: .settings),style:.cancel))
        alert.addAction(UIAlertAction(title:L10n.string("settings.custom_provider_settings.delete", table: .settings),style:.destructive) { [weak self] _ in
            do {
                let active = LocalModel.selected?.digest == m.digest
                try FileManager.default.removeItem(at:m.url)
                m.clearRuntimeData()
                UserDefaults.standard.removeObject(forKey:m.integrityKey)
                if active { LocalModel.selected = nil }
                LocalModel.installed.removeAll{$0.digest == m.digest}
                self?.pop?()
            } catch { self?.failure = error.localizedDescription; self?.render() }
        })
        present(alert,animated:true)
    }
    private func use(_ model:LocalModel) {
        guard model.verified,!model.adapter,model.report?.machine == DeviceProfile().hardware,ManagedAccess.current == .unmanaged else { failure = HybridRuntime.needsCloud.message;render();return }
        guard model.readyToActivate else { failure = memoryLabel("unsupported"); render(); return }
        if !LocalModel.enabled { UserDefaults.standard.set(IntelligencePolicy.current.rawValue,forKey:"local.previous") }
        UserDefaults.standard.removeObject(forKey:CustomProvider.selection)
        UserDefaults.standard.set(true,forKey:"independentLocalMode")
        LocalModel.selected = model
        IntelligencePolicy.current = .onDeviceOnly
        NotificationCenter.default.post(name:IntelligencePolicy.changed,object:nil)
        dismiss(animated:true,completion:activation)
    }
    private func leave() {
        let alert = UIAlertController(title:L10n.string("settings.model_hub.leave_local_intelligence_mode", table: .settings),message:L10n.string("settings.model_hub.cloud_access_may_resume_local", table: .settings),preferredStyle:.alert)
        alert.addAction(UIAlertAction(title:L10n.string("settings.custom_provider_settings.cancel", table: .settings),style:.cancel))
        alert.addAction(UIAlertAction(title:L10n.string("settings.model_hub.continue", table: .settings),style:.default) { [weak self] _ in
            UserDefaults.standard.set(false,forKey:"independentLocalMode")
            LocalModel.selected = nil
            let previous = IntelligencePolicy(rawValue:UserDefaults.standard.string(forKey:"local.previous") ?? "") ?? .automatic
            if IntelligencePolicy.current == previous { NotificationCenter.default.post(name:IntelligencePolicy.changed,object:nil) }
            else { IntelligencePolicy.current = previous }
            self?.dismiss(animated:true,completion:self?.activation)
        })
        present(alert,animated:true)
    }
}



extension ModelHub {
    struct Detail: UIViewControllerRepresentable {
        let model: LocalModel
        let activation: (() -> Void)?
        let inspect: (LocalModel) -> Void
        let browse: (String) -> Void
        @Environment(\.dismiss) private var dismiss

        func makeUIViewController(context:Context) -> ModelHub {
            let controller = ModelHub()
            controller.selected = model
            controller.activation = activation
            controller.inspect = inspect
            controller.browse = browse
            controller.pop = { dismiss() }
            return controller
        }

        func updateUIViewController(_ controller: ModelHub, context:Context) {}
    }
}
