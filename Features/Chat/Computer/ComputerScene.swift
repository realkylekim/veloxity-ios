import Combine
import SwiftUI
import UIKit

/// Windows of the system that show a computer, or one program of it. They share the computer with the rest of the app: a
/// window that is closed only stops looking, and nothing on the computer ends.
@MainActor enum ComputerScenes {
    static let activity = "xythera.chat.computer"
    static var possible:Bool { UIApplication.shared.supportsMultipleScenes }
    static var all:[ComputerScene] { UIApplication.shared.connectedScenes.compactMap { $0.delegate as? ComputerScene } }

    /// A computer has one window with everything on it, so that is brought to the front when it is there already.
    static func open(_ id:UUID,window:UInt32? = nil,program:String? = nil,title:String = "") {
        let activity = NSUserActivity(activityType:activity)
        activity.title = title.isEmpty ? ComputerBook.shared[id]?.name : title
        activity.targetContentIdentifier = id.uuidString + (program.map { "|" + $0 } ?? "")
        var info:[String:Any] = ["computer":id.uuidString]; if let window { info["window"] = Int(window) }; if let program { info["program"] = program }
        activity.userInfo = info
        let there = window == nil && program == nil ? all.first { !$0.room.gone && $0.room.computer == id && $0.room.window_ == nil && $0.room.program == nil }?.window?.windowScene?.session : nil
        // A phone keeps every window that was ever opened. One that was left is taken again, rather than one more.
        let left = there == nil && UIDevice.current.userInterfaceIdiom == .phone ? idle(id,program) : nil
        left?.userInfo = info
        let options = UIWindowScene.ActivationRequestOptions(); options.requestingScene = UIApplication.shared.connectedScenes.first { $0.activationState == .foregroundActive }
        let request = (there ?? left).map { UISceneSessionActivationRequest(session:$0,userActivity:nil,options:options) } ?? UISceneSessionActivationRequest(role:.windowApplication,userActivity:activity,options:options)
        UIApplication.shared.activateSceneSession(for:request) { _ in TouchFeedback.shared.play(.warning) }
    }
    /// A window of a computer in which nothing goes on, best the one that showed the same.
    private static func idle(_ id:UUID,_ program:String?) -> UISceneSession? {
        let free = UIApplication.shared.openSessions.filter { one in
            guard one.role == .windowApplication, one.userInfo?["computer"] != nil else { return false }
            return one.scene == nil || (one.scene?.delegate as? ComputerScene)?.room.gone == true
        }
        return free.first { $0.userInfo?["computer"] as? String == id.uuidString && $0.userInfo?["program"] as? String == program } ?? free.first
    }
    /// The scene of the app itself, when somebody can see it.
    private static var app:UIWindowScene? { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { !($0.delegate is SideScene) && $0.session.role == .windowApplication && $0.activationState == .foregroundActive } }
    /// Brings the app itself to the front, so that what goes back into it does not end on the home screen.
    static func front(_ mine:UISceneSession,_ then:@escaping ()->Void) {
        guard app == nil else { return then() }
        let there = UIApplication.shared.openSessions.first { $0 !== mine && $0.role == .windowApplication && !($0.scene?.delegate is SideScene) && $0.userInfo?["computer"] == nil && $0.userInfo?["preview"] == nil }
        let request = there.map { UISceneSessionActivationRequest(session:$0) } ?? UISceneSessionActivationRequest(role:.windowApplication)
        UIApplication.shared.activateSceneSession(for:request) { _ in TouchFeedback.shared.play(.warning) }
        Task {
            for _ in 0..<40 { if app != nil { return then() }; try? await Task.sleep(for:.milliseconds(100)) }
        }
    }
    /// A phone shows one window at a time and closes none for an app. So the app comes to the front, and the window is left empty.
    static func close(_ panel:ComputerPanel,back:Bool = false,_ then:@escaping ()->Void = {}) {
        guard let mine = panel.window?.windowScene?.session else { return then() }
        // The system may take its time to say that the window is gone. What was shown in it goes back at once.
        func leave() { (mine.scene?.delegate as? ComputerScene)?.room.leave(); if UIDevice.current.userInterfaceIdiom != .phone { UIApplication.shared.requestSceneSessionDestruction(mine,options:nil) }; then() }
        guard back || UIDevice.current.userInterfaceIdiom == .phone else { return leave() }
        front(mine,leave)
    }
    /// Whether a window of its own shows all of a computer, and not just one program of it.
    static func whole(_ id:UUID) -> Bool { all.contains { $0.room.computer == id && !$0.room.solo && !$0.room.gone } }
    /// Back into the app itself, as the small window over the conversation.
    static func home(_ panel:ComputerPanel) {
        guard let id = panel.session?.id else { return }
        close(panel,back:true) { ComputerStage.shared.open(id,small:true) }
    }
}

final class ComputerScene:UIResponder,UIWindowSceneDelegate,SideScene {
    var window:UIWindow?
    private(set) var room = ComputerRoom()

    func scene(_ scene:UIScene,willConnectTo session:UISceneSession,options:UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        scene.sizeRestrictions?.minimumSize = CGSize(width:360,height:320)
        // What the session itself remembers is still there after the app was ended without notice.
        let info = options.userActivities.first { $0.activityType == ComputerScenes.activity }?.userInfo ?? session.userInfo.map { $0 as [AnyHashable:Any] } ?? session.stateRestorationActivity?.userInfo ?? [:]
        fill(session,info)
        Typeface.dress()
        let window = UIWindow(windowScene:scene), frame = UINavigationController(rootViewController:room)
        window.overrideUserInterfaceStyle = .dark
        window.traitOverrides[TideTheme.AccentTrait.self] = TideTheme.accentHex; window.tintColor = TideTheme.controlAccent.color
        window.rootViewController = frame; window.makeKeyAndVisible()
        self.window = window
    }
    private func fill(_ session:UISceneSession,_ info:[AnyHashable:Any]) {
        room = ComputerRoom()
        room.kept = { [weak session,weak room] in session?.userInfo = room?.computer.map { ["computer":$0.uuidString].merging(room?.program.map { ["program":$0] } ?? [:]) { $1 } } }
        // The number of a window only means something as long as the computer runs, so it is not kept. Its program is known longer.
        room.window_ = (info["window"] as? Int).map { UInt32(clamping:$0) }
        room.program = info["program"] as? String
        room.computer = (info["computer"] as? String).flatMap(UUID.init)
        room.kept?()
    }
    func stateRestorationActivity(for scene:UIScene) -> NSUserActivity? {
        guard let id = room.computer else { return nil }
        let one = NSUserActivity(activityType:ComputerScenes.activity); one.title = room.title
        one.userInfo = ["computer":id.uuidString].merging(room.program.map { ["program":$0] } ?? [:]) { $1 }
        return one
    }
    func sceneDidBecomeActive(_ scene:UIScene) {
        // It was left, and somebody came back to it or opened something in it.
        if room.gone { fill(scene.session,scene.session.userInfo.map { $0 as [AnyHashable:Any] } ?? [:]); (window?.rootViewController as? UINavigationController)?.setViewControllers([room],animated:false) }
        room.woke()
    }
    func sceneDidEnterBackground(_ scene:UIScene) { room.slept() }
    func sceneDidDisconnect(_ scene:UIScene) { room.leave() }
}

/// What such a window has in it: the computer with its real controls, or what stands in the way of it.
final class ComputerRoom:UIViewController {
    var computer:UUID? { didSet { if computer != oldValue { kept?() } } }
    var window_:UInt32?, program:String?
    /// Keeps in mind what is shown here.
    var kept:(()->Void)?
    private(set) var panel:ComputerPanel?
    private var watch:AnyCancellable?, all:AnyCancellable?, job:Task<Void,Never>?, tries = 0, came = false
    private(set) var gone = false
    private let agent = ComputerAgent.shared
    private let say = { (key:String) in ComputerAgent.say(key) }
    var solo:Bool { window_ != nil || program != nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ComputerPanel.ground
        navigationItem.style = .editor
        let clear = UINavigationBarAppearance(); clear.configureWithTransparentBackground()
        navigationItem.standardAppearance = clear; navigationItem.scrollEdgeAppearance = clear
        open()
    }
    override var canBecomeFirstResponder:Bool { true }
    /// The menus of the app act on the computer, wherever the keyboard is.
    override func target(forAction action:Selector,withSender sender:Any?) -> Any? { if let panel, panel.canPerformAction(action,withSender:sender) { return panel }; return super.target(forAction:action,withSender:sender) }

    func open() {
        guard let computer, let book = ComputerBook.shared[computer] else { choose(); return }
        title = book.name; view.window?.windowScene?.title = book.name
        navigationItem.rightBarButtonItems = nil
        contentUnavailableConfiguration = { var one = UIContentUnavailableConfiguration.loading(); one.text = book.name; one.secondaryText = say("Connecting"); return one }()
        job?.cancel()
        job = Task { [weak self] in
            do {
                let session = try await ComputerAgent.shared.connect(book)
                if session.link.abilities.contains(.screen) { _ = try await session.show() } else if !session.terminals.contains(where:\.live) { _ = try await ShellTools.open("",session,ComputerAgent.person,title:ComputerAgent.say("Terminal")) }
                guard !Task.isCancelled, let self, !gone else { return }
                tries = 0; show(session)
            } catch is CancellationError {} catch { if !Task.isCancelled { self?.failed(error) } }
        }
    }
    private func show(_ session:ComputerSession) {
        contentUnavailableConfiguration = nil
        agent.watch(session.id,2)
        let made = panel ?? { let made = ComputerPanel(agent,own:true); made.field.solo = solo; panel = made; return made }()
        if made.superview == nil { made.enter(view) }
        if session.hands == nil { agent.hold(session.id) }
        made.show(session)
        if let seam = session.seam, solo {
            if let id = window_, seam.windows.contains(where:{ $0.id == id }) { seam.give(id,to:made.field.mark) }
            else if let program { seam.turn(to:made.field.mark); Task { try? await session.start(program) } }
            made.field.changed = { [weak self,weak made] in guard let self, let made else { return }; made.arrangeAgain(); if made.field.windows.values.contains(where:{ $0.alpha > 0 }) { came = true }; name() }
            made.field.left = { [weak self] in if let self, came, panel?.field.windows.isEmpty == true { ComputerScenes.close(panel!) } }
        }
        tools(session)
        watch = session.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.changed() } }
        all = agent.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.changed() } }
        becomeFirstResponder()
    }
    private func name() { guard let front = panel?.field.windows[panel?.field.front ?? 0], solo, title != front.words else { return }; title = front.words; view.window?.windowScene?.title = title }
    private func changed() {
        guard !gone, let panel, let session = panel.session else { return }
        guard session.state != .off else { again(); return }
        panel.show(session)
    }
    /// The connection is gone. The computer itself may well be there, so it is tried again, each time a little later.
    private func again() {
        watch = nil; all = nil
        guard tries < 5 else { failed(ComputerFault.lost); return }
        tries += 1; panel?.news.show(say("Connecting again"),stays:true)
        job?.cancel()
        let wait = min(20,1 << tries)
        job = Task { [weak self] in try? await Task.sleep(for:.seconds(wait)); if !Task.isCancelled { self?.back() } }
    }
    private func back() {
        guard !gone, let computer, let book = ComputerBook.shared[computer] else { return }
        job = Task { [weak self] in
            do {
                let session = try await ComputerAgent.shared.connect(book)
                if session.link.abilities.contains(.screen) { _ = try await session.show() }
                if !Task.isCancelled { self?.tries = 0; self?.panel?.news.show("",stays:false); self?.show(session) }
            } catch { if !Task.isCancelled { self?.again() } }
        }
    }
    private func failed(_ error:any Error) {
        panel?.removeFromSuperview(); panel?.leave {}; panel = nil
        var one = UIContentUnavailableConfiguration.empty()
        one.image = glyph("display"); one.text = error is ComputerDoubt ? say("Its identity has to be checked first, in Settings under Computer.") : ComputerText.fault(error)
        var button = UIButton.Configuration.glass(); button.title = say("Try again"); one.button = button
        one.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.tries = 0; self?.open() }
        contentUnavailableConfiguration = one
    }
    /// A new window that nobody said anything about asks which computer it is for.
    private func choose() {
        title = say("Computer")
        let list = UIHostingController(rootView:ComputerChoice { [weak self] id in
            guard let self else { return }
            for child in children { child.willMove(toParent:nil); child.view.removeFromSuperview(); child.removeFromParent() }
            computer = id; open()
        })
        list.view.backgroundColor = .clear; addChild(list); list.view.frame = view.bounds; list.view.autoresizingMask = [.flexibleWidth,.flexibleHeight]; view.addSubview(list.view); list.didMove(toParent:self)
    }

    // MARK: The bar of the window

    private func tools(_ session:ComputerSession) {
        func item(_ name:String,_ icon:String,_ act:Selector) -> UIBarButtonItem {
            let one = UIBarButtonItem(image:glyph(icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:16,weight:.medium)),style:.plain,target:nil,action:act); one.title = say(name); one.accessibilityLabel = say(name); return one
        }
        var items = [item("Ask or search","magnifyingglass",#selector(ComputerPanel.commandPalette(_:)))]
        if session.seam != nil, !solo { items.append(item("All windows","rectangle.on.rectangle",#selector(ComputerPanel.commandOverview(_:)))) }
        if session.link.abilities.contains(.files) { items.append(item("Files","folder",#selector(ComputerPanel.commandFiles(_:)))) }
        navigationItem.trailingItemGroups = [UIBarButtonItemGroup(barButtonItems:items,representativeItem:nil)]
        navigationItem.titleMenuProvider = { [weak self] _ in
            let here = self?.computer
            return UIMenu(children:[UIMenu(title:ComputerAgent.say("Other computers"),options:.displayInline,children:ComputerBook.shared.all.filter { $0.id != here }.map { book in UIAction(title:book.name,image:glyph(book.icon)) { _ in ComputerScenes.open(book.id) } }),
                UIAction(title:ComputerAgent.say("Back to the conversation"),image:glyph("pip")) { _ in if let panel = self?.panel { ComputerScenes.home(panel) } }])
        }
    }

    // MARK: The window comes and goes

    func woke() {
        guard let session = panel?.session else { return }
        agent.watch(session.id,2)
        // Two of our windows may show the same computer. Its keys go to the program that is in front in this one.
        if let field = panel?.field, let seam = session.seam { seam.turn(to:field.mark); if field.front != 0 { seam.act("show",field.front) } }
        if session.state == .off { again() }
    }
    func slept() { if let session = panel?.session { agent.watch(session.id,0) } }
    func leave() {
        gone = true; job?.cancel(); watch = nil; all = nil
        PreviewStage.shared.left(viewIfLoaded?.window)
        let id = panel?.session?.id
        panel?.leave {}; panel = nil
        // Another window may still show it.
        guard let id, !ComputerScenes.all.contains(where:{ $0.room !== self && $0.room.panel?.session?.id == id }) else { return }
        // In the app itself the person may still be at it.
        if agent.phase != .person || agent.current != id { agent.release(id) }
        agent.watch(id,nil)
    }
}

private struct ComputerChoice:View {
    let open:(UUID)->Void
    @ObservedObject private var book = ComputerBook.shared
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:22) {
                if book.all.isEmpty { Text(ComputerAgent.say("Computers are added in Settings, under Computer.")).font(.callout).foregroundStyle(SheetKit.soft).padding(.top,60) }
                else { Slab(note:"") { ForEach(book.all) { one in PlateRow(icon:one.icon,title:one.name,detail:ComputerText.system(one),action:{ open(one.id) }); if one.id != book.all.last?.id { PlateLine(inset:54) } } } }
            }.padding(20).frame(maxWidth:560).frame(maxWidth:.infinity)
        }
    }
}

// MARK: Menus and keys

/// The commands of a computer in the menu bar, with the keys for them. They are chosen so that programs on the computer keep theirs.
@MainActor enum ComputerCommands {
    static func build(_ builder:any UIMenuBuilder) {
        guard builder.system == .main else { return }
        // The person can choose other keys, so they are read each time.
        func one(_ name:String,_ icon:String,_ act:Selector,_ key:String,_ held:UIKeyModifierFlags) -> UIKeyCommand { UIKeyCommand(title:ComputerAgent.say(name),image:glyph(icon),action:act,input:key,modifierFlags:held) }
        let arrows = ["left":UIKeyCommand.inputLeftArrow,"right":UIKeyCommand.inputRightArrow,"up":UIKeyCommand.inputUpArrow,"down":UIKeyCommand.inputDownArrow,"tab":"\t","enter":"\r","space":" ","escape":UIKeyCommand.inputEscape], held:[String:UIKeyModifierFlags] = ["ctrl":.control,"alt":.alternate,"shift":.shift,"super":.command]
        let icons:[StageAct:String] = [.next:"chevron.right",.last:"chevron.left",.side:"stage",.stage:"stage",.overview:"rectangle.on.rectangle",.deskNext:"chevron.right",.deskLast:"chevron.left",.full:"arrow.up.left.and.arrow.down.right",.first:"rectangle.lefthalf.filled",.second:"rectangle.righthalf.filled"]
        func mine(_ acts:[StageAct]) -> UIMenu { UIMenu(options:.displayInline,children:acts.map { act in
            let parts = StageKeys.now.key(act).split(separator:"+",omittingEmptySubsequences:false).map(String.init), key = parts.last ?? ""
            guard !key.isEmpty else { return UICommand(title:ComputerAgent.say(act.title),image:glyph(icons[act] ?? "stage"),action:#selector(ComputerPanel.commandStage(_:)),propertyList:act.rawValue) }
            return UIKeyCommand(title:ComputerAgent.say(act.title),image:glyph(icons[act] ?? "stage"),action:#selector(ComputerPanel.commandStage(_:)),input:arrows[key] ?? key,modifierFlags:parts.dropLast().reduce(into:UIKeyModifierFlags()) { $0.formUnion(held[$1] ?? []) },propertyList:act.rawValue)
        }) }
        let menu = UIMenu(title:ComputerAgent.say("Computer"),identifier:.init("xythera.computer"),children:[
            one("Ask or search","magnifyingglass",#selector(ComputerPanel.commandPalette(_:)),"k",.command),
            mine([.next,.last,.side,.stage]),mine([.overview,.deskNext,.deskLast]),mine([.full,.first,.second]),
            UIMenu(options:.displayInline,children:[one("Files","folder",#selector(ComputerPanel.commandFiles(_:)),"e",[.control,.alternate])])])
        builder.insertSibling(menu,afterMenu:.view)
    }
}
extension ComputerPanel {
    private var hasWindows:Bool { seamed && level == .full && !field.solo }
    override func canPerformAction(_ action:Selector,withSender sender:Any?) -> Bool {
        switch action {
        case #selector(commandOverview(_:)),#selector(commandStage(_:)): hasWindows
        case #selector(commandPalette(_:)): level == .full
        case #selector(commandFiles(_:)): level == .full && session?.link.abilities.contains(.files) == true
        default: super.canPerformAction(action,withSender:sender)
        }
    }
    @objc func commandOverview(_ sender:Any?) { field.overview(!field.views.on) }
    @objc func commandStage(_ sender:Any?) { if let act = ((sender as? UICommand)?.propertyList as? String).flatMap(StageAct.init) { stage(act) } }
    @objc func commandFiles(_ sender:Any?) { files() }
    @objc func commandPalette(_ sender:Any?) { palette() }
    /// A real keyboard that is on the computer. What belongs to us is taken out before it gets there.
    func key(_ name:String,_ held:UIKeyModifierFlags,_ down:Bool) -> Bool {
        let held = held.intersection([.control,.alternate,.command,.shift])
        if field.views.on, held.isEmpty || StageKeys.now.act(StageKeys.name(name,held)) == .overview { if down { _ = held.isEmpty ? field.views.key(name) : { field.overview(false); return true }() }; return true }
        if hasWindows, let act = StageKeys.now.act(StageKeys.name(name,held)) { if down { stage(act) }; return true }
        // One workspace after another by its number, as they stand at the side.
        if hasWindows, field.staged, held == [.control,.alternate], let n = Int(name), n > 0, field.sides.indices.contains(n - 1) { if down { field.stageGo(field.sides[n - 1].group.id) }; return true }
        let act:Selector? = held == .command && name == "k" ? #selector(commandPalette(_:)) : held == [.control,.alternate] && name == "e" ? #selector(commandFiles(_:)) : nil
        guard let act, canPerformAction(act,withSender:nil) else { return false }
        if down { perform(act,with:nil) }
        return true
    }
}
