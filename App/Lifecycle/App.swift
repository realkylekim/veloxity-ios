import CoreSpotlight
import SwiftUI
import UIKit
import UserNotifications

@main
final class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static var pendingDot = false, pendingAhead = false
    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification) async -> UNNotificationPresentationOptions {
        if notification.request.content.categoryIdentifier == CompanionMessages.category {
            let valid = await MainActor.run {
                let store = CompanionMessages.shared
                return !DotCalls.shared.isActive && store.receive(notification.request.content.userInfo, at:notification.date) != nil
            }
            if valid { await CompanionMessages.shared.pull() }
            return valid ? [.banner,.sound] : []
        }
        if notification.request.identifier.hasPrefix(ProactiveEngine.prefix) { return [.banner,.sound] }
        if notification.request.identifier.hasPrefix(MeshNotice.prefix) { return [.banner,.sound,.list] }
        if notification.request.trigger == nil, notification.request.identifier.hasPrefix(DeviceDotNotice.prefix) {
            return DeviceDotNotice.enabled ? [.banner,.sound] : []
        }
        return []
    }
    static var invitation:UUID?
    static let openInvitation = Notification.Name("dot.openVoiceInvitation")

    nonisolated func userNotificationCenter(_ center:UNUserNotificationCenter, didReceive response:UNNotificationResponse) async {
        if response.notification.request.content.categoryIdentifier == CompanionMessages.category {
            let store = await CompanionMessages.shared
            let target = await MainActor.run {
                store.receive(response.notification.request.content.userInfo, at:response.notification.date)
            }
            guard let target else { return }
            await store.pull()
            if let reply = response as? UNTextInputNotificationResponse {
                await store.read(target)
                await store.quickReply(reply.userText,to:target)
            } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                await store.open(target)
            }
            return
        }
        if response.notification.request.identifier.hasPrefix(MeshNotice.prefix) {
            await MeshNotice.act(response.actionIdentifier,(response as? UNTextInputNotificationResponse)?.userText,response.notification.request.content.userInfo["chat"] as? String ?? "")
            return
        }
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
        if request.identifier.hasPrefix(ProactiveEngine.prefix) {
            let id = request.identifier, body = request.content.body
            await MainActor.run {
                ProactiveEngine.shared.opened(id,words:body)
                Self.pendingDot = true; Self.pendingAhead = true
                NotificationCenter.default.post(name:Self.openInvitation,object:nil)
            }
            return
        }
        if request.trigger == nil,request.identifier.hasPrefix(CrewNotice.prefix) {
            guard let id = UUID(uuidString:String(request.identifier.dropFirst(CrewNotice.prefix.count))) else { return }
            await MainActor.run { SceneDelegate.follow(.thread(id)) }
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
        CompanionMessages.shared.registered(token)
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
        if identifier == KnowledgeDownloads.session { KnowledgeDownloads.shared.delivered = completionHandler; return }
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
        // A whole computer may be looked at lying down.
        return ComputerStage.shared.turns ? .allButUpsideDown : .portrait
    }

    func application(_ application:UIApplication, didFinishLaunchingWithOptions options:[UIApplication.LaunchOptionsKey:Any]?) -> Bool {
        MemoryGovernor.shared.startMonitoring()
        HeatNotice.shared.start()
        if StarMesh.turnedOn { StarMesh.shared.wake() }
        Task(priority:.utility) {
            await NetGate.shared.open()
            // The rules take a moment the first time. They are made when the app has settled.
            try? await Task.sleep(for:.seconds(6))
            if BrowserSettings.load().mode != .disabled { await Shield.shared.prepare() }
        }
        MemoryGovernor.shared.registerResponder(name: "BotProfilePortraits", priority: .cache) { tier, snap in
            BotProfile.updatePortraitCacheBudget(snapshot: snap)
            if tier >= .warning { BotProfile.purgePortraitCache() }
        }
        MemoryGovernor.shared.registerResponder(name: "TimeMachineOptical", priority: .rendering) { tier, _ in
            if tier >= .warning { TimeMachineOpticalDefocusEngine.shared.purgeCaches() }
        }
        MemoryGovernor.shared.registerResponder(name: "NeuralVoiceTTS", priority: .tts) { tier, _ in
            if tier >= .warning {
                ExpressiveVoice.shared.unload(interrupt: tier >= .critical)
                Task { await NeuralVoice.shared.unloadNow() }
            }
        }
        MemoryGovernor.shared.registerResponder(name: "LocalLLMEngine", priority: .llm) { tier, _ in
            if tier >= .elevated {
                Task {
                    await Meaning.shared.release()
                    if tier >= .critical { await LocalEngine.shared.releaseWeights() }
                    else { await LocalEngine.shared.evictIdleSession() }
                }
            }
        }
        DotCalls.shared.warmUp()
        if !HybridRuntime.requiresDevice && UserDefaults.standard.bool(forKey:"dot.push.requested") {
            application.registerForRemoteNotifications()
        }
        UNUserNotificationCenter.current().delegate = self
        CompanionMessages.shared.register(with:[DeviceDotNotice.reply] + MeshNotice.categories)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-dot-notice-preview") {
            Task {
                let words = "The **7:40** train is the calmer one. It gets you there with ten minutes to spare, and there is a window seat left."
                try? await UNUserNotificationCenter.current().add(.init(identifier:DeviceDotNotice.prefix+"preview",content:DeviceDotNotice.content(words),trigger:UNTimeIntervalNotificationTrigger(timeInterval:5,repeats:false)))
            }
        }
        #endif
        #if DEBUG
        ComputerTrial.start()
        #endif
        AgentWiring.start()
        ProviderWatch.start()
        #if DEBUG
        ProviderTrial.start()
        #endif
        CompanionMessages.shared.resume()
        OxygenModels.observe()
        WatchRelay.shared.activate()
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        VoiceActivitySession.finishOrphans()
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        // The app itself is there once. Every other window shows a computer, or asks which one.
        if PreviewScenes.isOurs(session,options) { configuration.delegateClass = PreviewScene.self; return configuration }
        let first = !application.connectedScenes.contains { $0.delegate is SceneDelegate } && !options.userActivities.contains { $0.activityType == ComputerScenes.activity } && session.stateRestorationActivity?.activityType != ComputerScenes.activity
        configuration.delegateClass = session.role == .windowExternalDisplayNonInteractive ? ComputerDisplay.self : first ? SceneDelegate.self : ComputerScene.self
        return configuration
    }
}

extension AppDelegate {
    override func buildMenu(with builder:any UIMenuBuilder) { super.buildMenu(with:builder); ComputerCommands.build(builder) }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var entry: EntryCover?
    private var loadingWindow:UIWindow?
    private var needsPreparation = true
    private var pendingLinks:[DeskLink] = []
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
            if let link = pendingLinks.last {
                pendingLinks.removeAll()
                go(link)
            }
            resumeErrand()
        }
        loadingWindow = curtain
        window.endEditing(true)
        curtain.makeKeyAndVisible()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        HeatNotice.shared.refresh(preferred: scene as? UIWindowScene)
        CompanionMessages.shared.refresh()
        openLocalModel()
        entry?.refresh()
        OxygenModels.refreshIfEnabled()
        KeyboardDeck.refresh()
        AgentWiring.active()
        resumeErrand()
    }
    func scene(_ scene:UIScene,openURLContexts contexts:Set<UIOpenURLContext>) {
        if let url = contexts.map(\.url).first(where:{ Handoff.id($0) != nil }) { runErrand(url); return }
        if let card = contexts.lazy.compactMap({ MeshHub.read($0.url.absoluteString) }).first { meet(card); return }
        if let link = contexts.lazy.compactMap({ DeskLink($0.url) }).first { go(link) }
    }
    func scene(_ scene:UIScene,continue activity:NSUserActivity) { _ = ComputerSearch.open(activity) }
    private var pendingErrand:URL?
    /// The keyboard asked for something only the app can do.
    private func runErrand(_ url:URL) {
        guard loadingWindow == nil, let window, window.rootViewController?.viewIfLoaded?.window != nil else { pendingErrand = url; return }
        KeyboardDeck.refresh()
        _ = window.showErrand(url)
    }
    private func resumeErrand() {
        guard let url = pendingErrand else { return }
        pendingErrand = nil
        runErrand(url)
    }
    static func follow(_ link:DeskLink) {
        let scenes = UIApplication.shared.connectedScenes
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first { $0.delegate is SceneDelegate }
        (scene?.delegate as? SceneDelegate)?.go(link)
    }
    private func meet(_ card:MeshHub.MeshPass) {
        guard loadingWindow == nil, let root = window?.rootViewController else { return }
        guard let person = StarMesh.shared.hub.meet(card) else { return }
        if let phone = root as? HomeController { phone.meet(person) }
        else if let pad = root as? PadWorkspace { pad.meet(person) }
        else if #available(iOS 27.1,*), let duo = root as? DuoWorkspace { duo.meet(person) }
    }
    private func go(_ link:DeskLink) {
        guard loadingWindow == nil, let root = window?.rootViewController else { pendingLinks.append(link); return }
        if let phone = root as? HomeController { phone.follow(link) }
        else if let pad = root as? PadWorkspace { pad.follow(link) }
        else if #available(iOS 27.1,*), let duo = root as? DuoWorkspace { duo.follow(link) }
    }
    func sceneWillEnterForeground(_ scene: UIScene) { NetGate.shared.wake(); openLocalModel() }

    func sceneDidEnterBackground(_ scene: UIScene) {
        HeatNotice.shared.leave(scene)
        needsPreparation = loadingWindow == nil
        PersonalIndexer.schedule()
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
        HeatNotice.shared.leave(scene)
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
        Typeface.dress()
        IconTouches.watch(window)
        window.overrideUserInterfaceStyle = DisplayOptions.style
        window.traitOverrides[TideTheme.AccentTrait.self] = TideTheme.accentHex
        window.tintColor = TideTheme.controlAccent.color
        self.window = window
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-debug-companion") {
            let host = UIViewController()
            window.rootViewController = host
            window.makeKeyAndVisible()
            DispatchQueue.main.async { CompanionPresenter.show(from: host) }
            return
        }
        if args.contains("-debug-bot-profile") {
            if args.contains("-debug-light") { window.overrideUserInterfaceStyle = .light }
            else if args.contains("-debug-dark") { window.overrideUserInterfaceStyle = .dark }
            let controller = BotProfileController()
            window.rootViewController = controller
            window.makeKeyAndVisible()
            if args.contains("-debug-scroll-characters") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                    func findGrid(in view: UIView) -> UIScrollView? {
                        if view.accessibilityIdentifier == "character.grid", let sv = view as? UIScrollView { return sv }
                        for sub in view.subviews {
                            if let found = findGrid(in: sub) { return found }
                        }
                        return nil
                    }
                    if let grid = findGrid(in: controller.view) {
                        grid.setContentOffset(CGPoint(x: 0, y: -grid.adjustedContentInset.top + 38), animated: false)
                    }
                }
            }
            return
        }
        if args.contains("-debug-voice-pip") {
            if args.contains("-debug-light") { window.overrideUserInterfaceStyle = .light }
            else if args.contains("-debug-dark") { window.overrideUserInterfaceStyle = .dark }
            installWorkspace()
            window.makeKeyAndVisible()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                let stage = VoiceStage(frame: window.bounds)
                let demoState = VoiceStageState(
                    title: BotProfile.current.name,
                    portrait: BotProfile.current.avatar(size: 200),
                    elapsed: "0:14",
                    prompt: "",
                    caption: "",
                    phase: .listening,
                    audioEnabled: true,
                    continuous: true,
                    canSend: false,
                    canSpeak: true,
                    needsSettings: false,
                    canSelect: false,
                    selectedID: nil,
                    dots: [],
                    loadingDots: false,
                    needsModel: false
                )
                stage.render(demoState)
                let portal = VoiceCallPortalView(frame: window.bounds)
                portal.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                window.addSubview(portal)
                portal.mount(stage: stage)
                portal.apply(state: demoState, muted: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                    portal.setPresentation(minimized: true, animated: true, playHaptic: false)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.45) {
                    portal.setPresentation(minimized: false, animated: true, playHaptic: false)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.20) {
                    portal.setPresentation(minimized: true, animated: true, playHaptic: false)
                }
            }
            return
        }
        if args.contains("-debug-health") {
            window.overrideUserInterfaceStyle = args.contains("-debug-light") ? .light : .dark
            installWorkspace()
            window.makeKeyAndVisible()
            DispatchQueue.main.asyncAfter(deadline:.now()+0.6) { [weak window] in
                let root = window?.rootViewController
                if let phone = root as? HomeController { phone.openHealth() }
                else if let pad = root as? PadWorkspace { pad.follow(.health) }
                else if #available(iOS 27.1,*), let duo = root as? DuoWorkspace { duo.follow(.health) }
            }
            return
        }
        if args.contains("-debug-model-hub") {
            needsPreparation = false
            window.overrideUserInterfaceStyle = args.contains("-debug-light") ? .light : .dark
            window.rootViewController = ModelHub()
            window.makeKeyAndVisible()
            return
        }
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
        DeskPublisher.shared.start()
        ComputerAgent.shared.sweep(); ComputerSearch.refresh()
        if let found = options.userActivities.first(where:{ $0.activityType == CSSearchableItemActionType }) { DispatchQueue.main.async { _ = ComputerSearch.open(found) } }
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
        headline.font = .face(forTextStyle:.title2)
        detail.font = .face(forTextStyle:.subheadline)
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
            config.image = UIImage(icon:retry ? "arrow.clockwise" : "cpu")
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

// One decision per heat episode across the phone, tablet and Companion windows.
@MainActor private final class HeatNotice: NSObject {
    static let shared = HeatNotice()
    private var panel: UIWindow?
    private var answered: ProcessInfo.ThermalState?
    private var expiration: Task<Void, Never>?

    func start() {
        _ = ProcessInfo.processInfo.thermalState
        NotificationCenter.default.addObserver(self, selector: #selector(heatChanged),
            name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
    }

    @objc nonisolated private func heatChanged() {
        Task { @MainActor in self.refresh() }
    }

    private func close() {
        panel?.isHidden = true
        panel?.windowScene = nil
        panel = nil
    }

    private func reset() {
        expiration?.cancel()
        expiration = nil
        WorkloadHeat.reset()
        answered = nil
        close()
    }

    func leave(_ scene: UIScene) {
        if panel?.windowScene === scene { close() }
        if let next = activeScene(excluding: scene) { refresh(preferred: next) }
        else { reset() }
    }

    private func activeScene(excluding scene: UIScene? = nil) -> UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first {
            $0 !== scene && $0.activationState == .foregroundActive && $0.delegate is SceneDelegate
        }
    }

    func refresh(preferred: UIWindowScene? = nil) {
        let heat = ProcessInfo.processInfo.thermalState
        guard heat == .serious || heat == .critical else { reset(); return }
        if answered == heat { return }
        if answered != nil { reset() }
        guard let scene = panel?.windowScene ?? preferred ?? activeScene() else { return }
        let window = panel ?? UIWindow(windowScene: scene)
        window.windowLevel = .alert - 1
        window.backgroundColor = .clear
        window.overrideUserInterfaceStyle = DisplayOptions.style
        let host = UIHostingController(rootView: HeatCard(critical: heat == .critical) { [weak self] override in
            guard let self else { return }
            guard ProcessInfo.processInfo.thermalState == heat else { refresh(); return }
            answered = heat
            close()
            guard override, heat == .serious else { return }
            WorkloadHeat.overrideForFiveMinutes()
            expiration = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                self?.reset()
                self?.refresh()
            }
        })
        host.view.backgroundColor = .clear
        host.view.accessibilityViewIsModal = true
        scene.keyWindow?.endEditing(true)
        window.rootViewController = host
        panel = window
        window.isHidden = false
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }
}

private struct HeatCard: View {
    let critical: Bool
    let choose: (Bool) -> Void
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.42).ignoresSafeArea()
            ViewThatFits(in: .vertical) {
                content.fixedSize(horizontal: false, vertical: true)
                ScrollView { content }.scrollIndicators(.hidden)
            }
            .frame(maxWidth: 356)
            .background {
                let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
                if opaque { shape.fill(Color(uiColor: .secondarySystemBackground)) }
                else { Color.clear.glassEffect(.regular, in: shape) }
            }
            .padding(20)
            .scaleEffect(visible || reduceMotion ? 1 : 0.965)
        }
        .opacity(visible ? 1 : 0)
        .onAppear { withAnimation(.easeOut(duration: reduceMotion ? 0.1 : 0.22)) { visible = true } }
        .accessibilityAction(.escape) { choose(false) }
    }

    private var content: some View {
        VStack(spacing: 0) {
            Image(icon: "thermometer.high")
                .font(.face(size: 34, weight: .medium))
                .foregroundStyle(critical ? Color.red : Color.orange)
                .accessibilityHidden(true)
            Text(L10n.string(critical ? "heat.critical" : "heat.title"))
                .font(.face(.title3,.semibold)).accessibilityAddTraits(.isHeader).padding(.top, 14)
            Text(L10n.string(critical ? "heat.pause" : "heat.detail"))
                .font(.subheadline).foregroundStyle(.secondary).padding(.top, 8)
                .padding(.horizontal, 6)
            Button { choose(false) } label: {
                Text(L10n.string(critical ? "heat.ok" : "heat.keep"))
                    .font(.face(.body,.semibold)).padding(.horizontal, 14).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .background(Color.primary, in: Capsule())
            }
            .padding(.top, 22)
            .accessibilityIdentifier("heat.keep")
            if !critical {
                Button { choose(true) } label: {
                    Text(L10n.string("heat.override")).font(.face(.callout,.medium))
                        .padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: 48)
                        .contentShape(Rectangle())
                }
                .padding(.top, 4)
                .accessibilityIdentifier("heat.override")
            }
        }
        .buttonStyle(.plain)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 20).padding(.top, 26).padding(.bottom, critical ? 20 : 10)
    }
}
