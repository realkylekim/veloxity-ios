import UIKit
import UserNotifications

enum DeviceDotNotice {
    static let prefix = "dot.local.reply."
    static var enabled:Bool {
        get { UserDefaults.standard.bool(forKey:"dot.local.notices") }
        set {
            UserDefaults.standard.set(newValue,forKey:"dot.local.notices")
            if !newValue {
                let center = UNUserNotificationCenter.current()
                Task {
                    let ids = await center.deliveredNotifications().map { $0.request.identifier }.filter { $0.hasPrefix(prefix) }
                    center.removeDeliveredNotifications(withIdentifiers:ids)
                }
            }
        }
    }
    static func eligible(_ thread:LocalThread) -> Bool {
        guard thread.bot == true,thread.locked != true,thread.deleted == nil,thread.archived != true,
              let last = thread.turns.last,last.role == "assistant",last.deviceOnly == true,
              last.failed != true,!last.content.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return false }
        return true
    }
    @MainActor static func post(_ thread:LocalThread) {
        guard enabled,eligible(thread),let id = thread.turns.last?.id else { return }
        let content = UNMutableNotificationContent()
        content.title = L10n.string("Dot", table: .common)
        content.body = L10n.string("Your Dot reply is ready.", table: .common)
        content.sound = .default
        content.interruptionLevel = .active
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:prefix+id.uuidString,content:content,trigger:nil),withCompletionHandler:nil)
    }
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static var pendingDot = false
    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification) async -> UNNotificationPresentationOptions {
        if notification.request.trigger == nil, notification.request.identifier.hasPrefix(DeviceDotNotice.prefix) {
            return DeviceDotNotice.enabled ? [.banner,.sound] : []
        }
        return []
    }
    static var invitation:UUID?
    static let openInvitation = Notification.Name("dot.openVoiceInvitation")

    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter, didReceive response:UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let request = response.notification.request
        if request.trigger == nil,request.identifier.hasPrefix(DeviceDotNotice.prefix) {
            await MainActor.run {
                guard DeviceDotNotice.enabled,HybridRuntime.requiresDevice,!CustomProvider.active else { return }
                Self.pendingDot = true
                NotificationCenter.default.post(name:Self.openInvitation,object:nil)
            }
            return
        }
        guard
              response.notification.request.trigger is UNPushNotificationTrigger,
              let raw = response.notification.request.content.userInfo["voiceInvite"] as? String,
              let id = UUID(uuidString:raw) else { return }
        await MainActor.run {
            guard !HybridRuntime.requiresDevice, UserDefaults.standard.bool(forKey:"dot.voiceInvites") else { return }
            Self.invitation = id
            NotificationCenter.default.post(name:Self.openInvitation,object:nil)
        }
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        MemoryGovernor.shared.triggerReclaim(tier: .critical, reason: "applicationDidReceiveMemoryWarning")
    }
    func application(_ application:UIApplication,didRegisterForRemoteNotificationsWithDeviceToken token:Data) {
        guard !HybridRuntime.requiresDevice, UserDefaults.standard.bool(forKey:"dot.push.requested") else { return }
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        Task {
            do {
                _ = try await ChatAPI().json("dots/push","PUT",["token":token.map { String(format:"%02x",$0) }.joined(),"sandbox":sandbox,"voiceInvites":UserDefaults.standard.bool(forKey:"dot.voiceInvites")])
            } catch { NotificationCenter.default.post(name:.init("dot.registrationFailed"),object:nil) }
        }
    }
    func application(_ application:UIApplication,didFailToRegisterForRemoteNotificationsWithError error:Error) {
        NotificationCenter.default.post(name:.init("dot.registrationFailed"),object:nil)
    }
    func application(_ application:UIApplication,handleEventsForBackgroundURLSession identifier:String,completionHandler:@escaping ()->Void) {
        guard identifier == ModelTransfers.identifier else { completionHandler(); return }
        ModelTransfers.shared.completion = completionHandler
        ModelTransfers.shared.reconnect()
    }
    func application(_ application:UIApplication, supportedInterfaceOrientationsFor window:UIWindow?) -> UIInterfaceOrientationMask {
        let target = window ?? application.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        let idiom = target?.traitCollection.userInterfaceIdiom ?? UIDevice.current.userInterfaceIdiom
        guard idiom == .phone else { return .all }
        if #available(iOS 27.1,*), let scene = target?.windowScene,
           scene.windows.contains(where: { $0.rootViewController is DuoWorkspace }) {
            return .allButUpsideDown
        }
        return .portrait
    }

    func application(_ application:UIApplication, didFinishLaunchingWithOptions options:[UIApplication.LaunchOptionsKey:Any]?) -> Bool {
        MemoryGovernor.shared.startMonitoring()
        MemoryGovernor.shared.registerResponder(name: "BotProfilePortraits", priority: .cache) { tier, snap in
            BotProfile.updatePortraitCacheBudget(snapshot: snap)
            if tier >= .warning { BotProfile.purgePortraitCache() }
        }
        MemoryGovernor.shared.registerResponder(name: "TimeMachineOptical", priority: .rendering) { tier, _ in
            if tier >= .warning { TimeMachineOpticalDefocusEngine.shared.purgeCaches() }
        }
        MemoryGovernor.shared.registerResponder(name: "NeuralVoiceTTS", priority: .tts) { tier, _ in
            if tier >= .warning { Task { await NeuralVoice.shared.unloadNow() } }
        }
        MemoryGovernor.shared.registerResponder(name: "LocalLLMEngine", priority: .llm) { tier, _ in
            if tier >= .critical { Task { await LocalEngine.shared.releaseWeights() } }
        }
        DotCalls.shared.warmUp()
        if !HybridRuntime.requiresDevice && UserDefaults.standard.bool(forKey:"dot.push.requested") {
            application.registerForRemoteNotifications()
        }
        UNUserNotificationCenter.current().delegate = self
        OxygenModels.observe()
        WatchRelay.shared.activate()
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        VoiceActivitySession.finishOrphans()
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var entry: EntryCover?
    private var loadingWindow:UIWindow?
    private var needsPreparation = true
    private var pendingLinks = Set<UIOpenURLContext>()
    private func installWorkspace() {
        guard let window, let scene = window.windowScene, window.rootViewController == nil else { return }
        window.rootViewController = scene.traitCollection.userInterfaceIdiom == .pad ? PadWorkspace() : HomeController()
        if #available(iOS 27.1,*) { FoldingDisplay.observe(window) }
        window.isHidden = false
    }

    private func openLocalModel() {
        guard needsPreparation, let window, let scene = window.windowScene else { return }
        needsPreparation = false
        guard LocalModel.enabled, UserDefaults.standard.string(forKey:"local.selected") != nil else { return }
        let curtain = UIWindow(windowScene:scene)
        curtain.windowLevel = .normal + 0.5
        curtain.overrideUserInterfaceStyle = window.overrideUserInterfaceStyle
        let loader = ModelLaunch()
        curtain.rootViewController = loader
        loader.prepared = { [weak self] in self?.installWorkspace() }
        loader.ready = { [weak self, weak curtain] in
            guard let self, let curtain, loadingWindow === curtain else { return }
            let restore = curtain.isKeyWindow
            curtain.isHidden = true
            curtain.windowScene = nil
            loadingWindow = nil
            if restore { self.window?.makeKeyAndVisible() }
            if let scene = self.window?.windowScene, !pendingLinks.isEmpty {
                let contexts = pendingLinks
                pendingLinks.removeAll()
                self.scene(scene,openURLContexts:contexts)
            }
        }
        loadingWindow = curtain
        window.endEditing(true)
        curtain.makeKeyAndVisible()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        openLocalModel()
        entry?.refresh()
        OxygenModels.refreshIfEnabled()
    }
    func scene(_ scene:UIScene,openURLContexts contexts:Set<UIOpenURLContext>) {
        if loadingWindow != nil { pendingLinks.formUnion(contexts); return }
        guard contexts.contains(where:{ $0.url.absoluteString == "veloxity://health" }),
              let root = window?.rootViewController else { return }
        if let phone = root as? HomeController { phone.openHealth() }
        else if let pad = root as? PadWorkspace { pad.showHealth() }
        else if #available(iOS 27.1,*), let duo = root as? DuoWorkspace { duo.showHealth() }
    }
    func sceneWillEnterForeground(_ scene: UIScene) { openLocalModel() }

    func sceneDidEnterBackground(_ scene: UIScene) {
        needsPreparation = loadingWindow == nil
        guard !UIApplication.shared.connectedScenes.contains(where:{ $0.activationState == .foregroundActive }) else { return }
        if !DotCalls.shared.isActive {
            MemoryGovernor.shared.triggerReclaim(tier: .warning, reason: "sceneDidEnterBackground")
            Task { await LocalEngine.shared.releaseWeights() }
        } else {
            BotProfile.purgePortraitCache()
            TimeMachineOpticalDefocusEngine.shared.purgeCaches()
        }
    }
    func sceneDidDisconnect(_ scene: UIScene) {
        entry = nil
        loadingWindow?.isHidden = true
        loadingWindow = nil
        needsPreparation = true
    }
    @available(iOS 26.0,*)
    func preferredWindowingControlStyle(for windowScene:UIWindowScene) -> UIWindowScene.WindowingControlStyle { .minimal }
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = DisplayOptions.style
        window.traitOverrides[TideTheme.AccentTrait.self] = TideTheme.accentHex
        window.tintColor = TideTheme.controlAccent.color
        self.window = window
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-debug-time-machine") {
            let count = args.firstIndex(of: "-debug-tm-count").flatMap { idx -> Int? in
                guard idx + 1 < args.count else { return nil }
                return Int(args[idx + 1])
            } ?? 10
            let progressArg = args.firstIndex(of: "-debug-tm-progress").flatMap { idx -> Double? in
                guard idx + 1 < args.count else { return nil }
                return Double(args[idx + 1])
            }
            let focusIndex = args.firstIndex(of: "-debug-tm-index").flatMap { idx -> Int? in
                guard idx + 1 < args.count else { return nil }
                return Int(args[idx + 1])
            } ?? 0
            let focusProgress = progressArg ?? Double(focusIndex)
            if args.contains("-debug-light") { window.overrideUserInterfaceStyle = .light }
            else if args.contains("-debug-dark") { window.overrideUserInterfaceStyle = .dark }
            window.rootViewController = DotCheckpointsViewController.debugPreview(
                count: count,
                focusProgress: focusProgress
            )
            window.makeKeyAndVisible()
            return
        }
        #endif
        openLocalModel()
        if loadingWindow == nil {
            installWorkspace()
            window.makeKeyAndVisible()
        }
        entry = EntryCover(window)
        VeloxityShortcuts.refresh()
        if !options.urlContexts.isEmpty {
            DispatchQueue.main.async { self.scene(scene,openURLContexts:options.urlContexts) }
        }
    }
}

/// A separate scene-local surface keeps the entire workspace (including its
/// keyboard and accessibility hierarchy) out of reach during weight loading.
private final class ModelLaunch:UIViewController {
    var prepared:(()->Void)?
    var ready:(()->Void)?
    private let wave = WeightField()
    private let headline = UILabel()
    private let detail = UILabel()
    private let actions = UIStackView()
    private var request:Task<Void,Never>?
    private var finished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityViewIsModal = true
        view.accessibilityIdentifier = "local.loading"
        view.backgroundColor = TideTheme.paper.color
        let column = UIStackView(arrangedSubviews:[wave,headline,detail,actions])
        column.axis = .vertical
        column.spacing = 10
        column.setCustomSpacing(22,after:detail)
        view.install(column)
        let safe = view.safeAreaLayoutGuide
        let width = column.widthAnchor.constraint(equalToConstant:410)
        width.priority = .defaultHigh
        let height = wave.heightAnchor.constraint(equalToConstant:156)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            column.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            column.centerYAnchor.constraint(equalTo:safe.centerYAnchor),
            column.widthAnchor.constraint(lessThanOrEqualTo:safe.widthAnchor,constant:-40),
            column.heightAnchor.constraint(lessThanOrEqualTo:safe.heightAnchor),
            width,height
        ])
        headline.font = .preferredFont(forTextStyle:.title2)
        detail.font = .preferredFont(forTextStyle:.subheadline)
        detail.textColor = .secondaryLabel
        for label in [headline,detail] {
            label.adjustsFontForContentSizeCategory = true
            label.textAlignment = .center
            label.numberOfLines = 0
        }
        actions.axis = .vertical
        actions.spacing = 10
        for retry in [true,false] {
            var config = UIButton.Configuration.tideGlass()
            config.image = UIImage(systemName:retry ? "arrow.clockwise" : "cpu")
            config.imagePadding = 10
            config.title = L10n.string(retry ? "Retry" : "Local Model Hub", table: .common)
            config.baseForegroundColor = .label
            let button = PressFeedbackButton(configuration:config,primaryAction:UIAction { [weak self] _ in
                guard let self else { return }
                TouchFeedback.shared.play(.detent)
                if retry { start() }
                else { ModelHub.show(self) { [weak self] in self?.start() } }
            })
            actions.addArrangedSubview(button)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant:48).isActive = true
        }
        actions.isHidden = true
    }

    override func viewDidAppear(_ animated:Bool) {
        super.viewDidAppear(animated)
        if request == nil && actions.isHidden && !finished { start() }
    }
    private func start() {
        guard request == nil, !finished else { return }
        let digest = UserDefaults.standard.string(forKey:"local.selected")
        guard LocalModel.enabled, digest != nil else { finish(); return }
        actions.isHidden = true
        let meter = Progress(totalUnitCount:1000)
        headline.text = L10n.string("common.app.loading_local_model", table: .common)
        detail.text = LocalModel.selected?.name.replacingOccurrences(of:"-GGUF",with:"").replacingOccurrences(of:"-",with:" ")
        wave.begin(meter)
        request = Task { [weak self] in
            do {
                try await LocalEngine.shared.prepare(progress:meter)
                guard let self else { return }
                request = nil
                if digest != UserDefaults.standard.string(forKey:"local.selected") { start(); return }
                finish()
            } catch {
                guard let self else { return }
                request = nil
                wave.stop()
                headline.text = L10n.string("common.app.can_t_load_the_model", table: .common)
                detail.text = error.localizedDescription
                actions.isHidden = false
                UIAccessibility.post(notification:.screenChanged,argument:headline)
            }
        }
    }
    private func finish() {
        finished = true
        prepared?()
        if UIAccessibility.isReduceMotionEnabled {
            wave.stop()
            ready?()
            return
        }
        // Complete the fold even if a tiny model loaded in a single frame.
        // The loading work itself is never padded with a timer.
        headline.text = L10n.string("common.app.model_ready", table: .common)
        wave.settle()
        UIView.animateKeyframes(withDuration:0.64,delay:0,options:.calculationModeCubic) {
            UIView.addKeyframe(withRelativeStartTime:0.45,relativeDuration:0.55) {
                self.view.alpha = 0
                self.headline.transform = .init(translationX:0,y:-6)
                self.detail.transform = .init(translationX:0,y:-6)
            }
        } completion: { _ in
            self.wave.stop()
            self.ready?()
        }
    }
}

/// Thin contours resolve from a travelling fold into one smooth, quiet line.
/// Only the loader's measured progress controls how far the fold has travelled.
private final class WeightField:UIView {
    private var meter:Progress?
    private var clock:CADisplayLink?
    private var origin = CACurrentMediaTime()
    private var settling:CFTimeInterval?
    func settle() { settling = CACurrentMediaTime() }
    func begin(_ meter:Progress) {
        stop()
        self.meter = meter
        origin = CACurrentMediaTime()
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        let link = CADisplayLink(target:self,selector:#selector(drawFrame))
        link.preferredFramesPerSecond = UIAccessibility.isReduceMotionEnabled ? 5 : 30
        link.add(to:.main,forMode:.common)
        clock = link
        setNeedsDisplay()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop() }
    }
    func stop() {
        clock?.invalidate()
        clock = nil
    }
    @objc private func drawFrame() { setNeedsDisplay() }
    override func draw(_ rect:CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let phase = UIAccessibility.isReduceMotionEnabled ? 0 : (CACurrentMediaTime()-origin)*2.2
        let t = settling.map { min(1,(CACurrentMediaTime()-$0)/0.6) } ?? 0
        let eased = t*t*(3-2*t)
        let fraction = meter?.fractionCompleted ?? 0
        let radius = min(bounds.width*0.44,165)
        let amplitude = min(bounds.height*0.32,48)*(1-eased)
        context.setLineWidth(0.95)
        for i in -12...12 {
            let v = Double(i)/12
            context.setStrokeColor(UIColor.label.withAlphaComponent(0.64-0.46*abs(v)).cgColor)
            for j in 0...160 {
                let x = Double(j)/80-1
                let u = x - 0.8*(fraction-0.5)*(1-eased)
                let envelope = exp(-3.6*u*u)*(1-x*x)
                let curve = sin(4*u + phase + v*1.35)
                let y = (curve + 0.46*v)*envelope
                let point = CGPoint(x:bounds.midX+radius*x,y:bounds.midY+amplitude*y)
                if j == 0 { context.move(to:point) } else { context.addLine(to:point) }
            }
            context.strokePath()
        }
    }
}
