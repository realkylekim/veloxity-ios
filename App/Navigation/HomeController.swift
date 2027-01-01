import UIKit
import AVFAudio

final class HomeController: UIViewController, UITextViewDelegate, UIGestureRecognizerDelegate, ComputerListener {
    enum Page: Int, CaseIterable {
        case chat, bot, projects, tools
        var title: String { ["Chat", "Dot", "Projects", "Tools"][rawValue] }
        var symbol: String { ["chat", "bot", "stack", "circle.grid.2x2"][rawValue] }
    }
    var onNativeTab:((Int)->Void)? {
        didSet { if isViewLoaded { tide.neutral = neutralCanvas; refreshDock() } }
    }
    var onNativeMenu:(()->Bool)?
    weak var sidebar:PadSidebar?
    private var detail:UIViewController?
    private var meshPage:MeshPage?
    /// The open page was chosen in the column beside it. It took the place of the
    /// page before it instead of standing on top.
    private var beside = false
    private var fromColumn = false
    private func settleBeside() {
        let alone = beside && expanded
        (detail as? NativeWorkspace)?.standsAlone = alone
        (detail as? CollectionBrowser)?.standsAlone = alone
    }
    private var usesDetail:Bool { pad != nil || onNativeTab != nil }
    // The sidebar search button follows the centre of the Home leading action.
    var duoHeaderCenterY:CGFloat? {
        guard onNativeTab != nil else { return nil }
        return view.safeAreaInsets.top + workspaceSpacing.top + TideTheme.hit / 2
    }
    private var edgeTop:NSLayoutConstraint!
    private var edgeLead:NSLayoutConstraint!
    private var edgeTrail:NSLayoutConstraint!
    private var standardActions:[NSLayoutConstraint] = []
    private var sideActions:[NSLayoutConstraint] = []
    private var companionBeside:[NSLayoutConstraint] = []
    private var companionBelow:[NSLayoutConstraint] = []
    private var sidePosition:DuoActionRail?
    private var sidePage:Page?
    private lazy var railProjectBack = GlyphButton("chevron.backward","Back") { [weak self] in
        self?.stepBack()
    }
    private lazy var collapseDraft = GlyphButton("chevron.down","Back") { [weak self] in
        self?.closeEditor()
    }
    private var gridLead:NSLayoutConstraint!
    private var gridTrail:NSLayoutConstraint!
    private func startTemporaryChat() {
        speech.stop()
        TemporaryChat.show(in:self,from:tabActionButton)
    }

    /// The levels above the open tab: a project, a task, or a tool in the
    /// same column.
    let pages = TidePageStack()
    var levels:Int { (projectRoom == nil ? 0 : 1) + (errandRoom == nil ? 0 : 1) + (detail == nil || beside ? 0 : 1) }
    // Keep the root editor mounted during detail navigation and resizes.
    // Containment lets UIKit forward safe areas, rotation and keyboard changes.
    private func display(_ child:UIViewController,for destination:WorkspaceDestination? = nil) {
        guard usesDetail else { present(child.asPage(),animated:true); return }
        cancelLibrary()
        // One tool takes the place of another. The first one enters.
        let replaces = fromColumn && expanded
        fromColumn = false
        if replaces || detail != nil { TideMotion.crossfade([view]) } else { pages.push(view) }
        closeDetail(restore:false,keepsLevel:!replaces)
        beside = replaces
        detail = child
        addChild(child)
        view.install(child.view)
        child.view.pinEdges(to:view)
        child.didMove(toParent:self)
        if child.view.gestureRecognizers?.contains(where:{ $0 is PageReturnPan }) != true {
            child.view.addGestureRecognizer(PageReturnPan(child,ready:{ [weak self,weak child] in self?.detail === child && self?.beside == false },drive:{ [weak self] pan in
                guard let self else { return }
                pages.drive(pan,in:view) { [weak self] in self?.closeDetail() }
            }))
        }
        for sibling in view.subviews where sibling !== child.view { sibling.accessibilityElementsHidden = true }
        if let room = child as? NativeWorkspace {
            room.sidebarVisible = expanded
            room.onClose = { [weak self] in self?.popDetail() }
            room.onDestination = { [weak self] in self?.open($0) }
        }
        settleBeside()
        if let destination { (pad?.sidebar ?? sidebar)?.highlight(destination) }
        else { (pad?.sidebar ?? sidebar)?.highlight(Page.tools.title) }
        updateTabAction()
        UIAccessibility.post(notification:.screenChanged,argument:nil)
    }
    /// Back out of the column, the way its page came in.
    func popDetail(_ completion:(()->Void)? = nil) {
        guard detail != nil, !pages.busy else { return }
        view.endEditing(true)
        if beside {
            TideMotion.crossfade([view])
            closeDetail()
            completion?()
            return
        }
        pages.pop(view) { [weak self] in
            self?.closeDetail()
            completion?()
        }
    }
    func closeDetail(restore:Bool = true,keepsLevel:Bool = false) {
        if restore { cancelLibrary() }
        guard let child = detail else { return }
        detail = nil
        let replaced = beside
        beside = false
        child.view.endEditing(true)
        if let room = child as? NativeWorkspace {
            room.finishSession()
            room.onClose = nil
            room.onDestination = nil
        }
        child.leaveContainer()
        if !keepsLevel || replaced { pages.trim(to:levels) }
        for sibling in view.subviews { sibling.accessibilityElementsHidden = false }
        if restore {
            (pad?.sidebar ?? sidebar)?.highlight(page.title)
            if expanded { refreshSidebar() }
            if page == .bot && reloadBotOnReturn { bot?.resumeBot(); reloadBotOnReturn = false }
            updateTabAction()
            UIAccessibility.post(notification:.screenChanged,argument:nil)
        }
    }
    private func exitTemporary() {
        TemporaryChat.discard(in:self)
    }
    func activateTab(_ index:Int) {
        guard let next = Page(rawValue:index) else { return }
        cancelLibrary()
        exitTemporary()
        if next == page {
            if detail != nil { popDetail() } else if inProject { stepOut() }
            return
        }
        closeDetail(restore:false)
        select(next)
    }
    private var expanded = false
    /// A column can stand beside this page, open or not. Hiding it gives the
    /// page its width and changes nothing else.
    private var wide:Bool { expanded || opensColumn }
    private let modes = GlassModeControl(identifierPrefix:"workspace.mode")
    private var pad:PadWorkspace? { parent as? PadWorkspace }

    func layoutColumns(expanded:Bool) {
        guard self.expanded != expanded else { return }
        self.expanded = expanded
        (detail as? NativeWorkspace)?.sidebarVisible = expanded
        settleBeside()
        bot?.sidebarVisible = expanded
        conversation?.sidebarVisible = expanded
        guard isViewLoaded else { return }
        refreshDock()
        if expanded { refreshSidebar() }
        if page == .tools { reflowTools(keepPosition:true) }
    }
    override func viewWillAppear(_ animated:Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true,animated:false)
    }
    private var sidebarRefresh:Task<Void,Never>?
    /// A conversation was named, moved or deleted. Several at once are one change for the list.
    @objc nonisolated private func conversationsChanged() {
        Task { @MainActor [weak self] in
            guard let self, expanded else { return }
            sidebarRefresh?.cancel()
            sidebarRefresh = Task { [weak self] in
                try? await Task.sleep(for:.milliseconds(120))
                guard !Task.isCancelled else { return }
                self?.refreshSidebar()
            }
        }
    }
    private func refreshSidebar() {
        guard let sidebar = pad?.sidebar ?? sidebar else { return }
        workspace.sidebarThreads { [weak self,weak sidebar] links,_ in
            sidebar?.threads = links
            sidebar?.owner = self?.workspace.accountName
        }
    }
    func popup(_ content:UIViewController) -> PopupController {
        view.endEditing(true)
        speech.stop()
        return PopupController(content)
    }
    private func showSearch() {
        guard presentedViewController == nil else { return }
        view.endEditing(true)
        speech.stop()
        // A narrow screen gives the search a page, a wide one a card.
        let narrow = view.window?.traitCollection.horizontalSizeClass != .regular
        let palette = SearchPalette(docked:narrow)
        let page = narrow ? palette.asPage() : popup(palette)
        palette.close = { [weak page] in page?.dismiss(animated:true) }
        palette.pick = { [weak self,weak page] choice in
            page?.dismiss(animated:true) { [weak self] in
                guard let self else { return }
                switch choice {
                case .place(let action): receive(action)
                case .thread(let id): receive(.show(.thread(id)))
                case .project(let id):
                    activateTab(Page.projects.rawValue)
                    readyProjects { [weak self] in self?.openProject(id) }
                case .ask(let words):
                    receive(.compose)
                    dock.textView.text = words
                    refreshDock()
                    updateGreeting()
                }
            }
        }
        present(page,animated:true)
        readyProjects { [weak palette] in palette?.show(ProjectDesk.shared.projects) }
        workspace.sidebarThreads { [weak palette] links,owner in
            palette?.show(links)
            Task { [weak palette] in palette?.show(await SearchFile.all(of:owner)) }
        }
    }
    /// Settings float over whatever is open, which stays exactly as it was.
    private func showSettings() {
        let card = popup(workspace)
        workspace.transitioningDelegate = nil
        workspace.onClose = { [weak card] in card?.dismiss(animated:true) }
        workspace.onDestination = nil
        card.closed = { [weak self] in
            guard let self else { return }
            workspace.finishSession()
            workspace.onClose = nil
            workspace.leaveContainer()
            if expanded { refreshSidebar() }
            if page == .bot && reloadBotOnReturn { bot?.resumeBot(); reloadBotOnReturn = false }
        }
        workspace.draftFiles = []
        workspace.draftEffort = nil
        workspace.sidebarVisible = true
        present(card,animated:true)
        workspace.open(.settings)
    }
    func receive(_ action:PadSidebar.Action) {
        guard presentedViewController == nil else { return }
        switch action {
        case .dot: activateTab(Page.bot.rawValue)
        case .tools: activateTab(Page.tools.rawValue)
        case .hide: toggleSidebar()
        case .search: showSearch()
        case .incognito:
            closeDetail()
            if page != .chat { select(.chat,animate:false) }
            clearConversation()
            view.layoutIfNeeded()
            startTemporaryChat()
        case .health: openHealth()
        case .compose:
            activateTab(Page.chat.rawValue)
            clearConversation()
            compose()
        case .show(let destination):
            exitTemporary()
            fromColumn = expanded
            open(destination)
        }
    }
    @objc private func openInvitation() {
        if AppDelegate.pendingDot,viewIfLoaded?.window != nil,presentedViewController == nil {
            AppDelegate.pendingDot = false
            let ahead = AppDelegate.pendingAhead
            AppDelegate.pendingAhead = false
            if ahead || HybridRuntime.requiresDevice && !CustomProvider.active,page != .bot { select(.bot,animate:false) }
            return
        }
        guard let invitation = AppDelegate.invitation,viewIfLoaded?.window != nil,
              presentedViewController == nil,!DotCalls.shared.isActive else { return }
        AppDelegate.invitation = nil
        guard !HybridRuntime.requiresDevice else { return }
        if page != .bot { select(.bot,animate:false) }
        guard let bot else { return }
        Task { [weak bot] in
            await bot?.requestTask?.value
            guard let bot,bot.viewIfLoaded?.window != nil,!bot.view.isHidden,bot.presentedViewController == nil,
                  !HybridRuntime.requiresDevice else { return }
            DotCalls.shared.history(from:bot,workspace:bot,invitation:invitation)
        }
    }

    /// The leading button brings back a column here, and a drawer elsewhere.
    var columnAvailable = false { didSet { if oldValue != columnAvailable, isViewLoaded { refreshDock() } } }
    private var opensColumn:Bool { columnAvailable || pad?.isCollapsed == false }
    private func toggleSidebar() {
        if onNativeMenu?() == true { return }
        if let pad, !pad.isCollapsed {
            pad.toggle()
        } else {
            prepareDrawer()
            drawer.finish(true)
        }
    }
    private var reloadBotOnReturn = false
    private var bot: NativeWorkspace?
    private var conversation:NativeWorkspace?
    private var activeRoom:NativeWorkspace? {
        switch page {
        case .chat: conversation
        case .projects: errandRoom ?? projectRoom
        case .bot: bot
        case .tools: nil
        }
    }

    // MARK: Projects

    let projects = ProjectsPage()
    var projectID:UUID?
    var projectRoom:NativeWorkspace?
    /// One task's own thread, on top of its project.
    var errandID:UUID?
    var errandRoom:NativeWorkspace?
    /// Main conversations left while an answer was still being written.
    var resting:[UUID:NativeWorkspace] = [:]
    var inProject:Bool { page == .projects && projectRoom != nil }
    let projectPill = PressFeedbackButton(type:.custom)
    lazy var newProject:UIButton = {
        var look = UIButton.Configuration.filled().typed
        look.cornerStyle = .capsule
        look.baseBackgroundColor = TideTheme.ink.color
        look.image = glyph("plus")
        look.imagePadding = 8
        look.title = L10n.string("New project",table:.common)
        look.baseForegroundColor = TideTheme.paper.color
        look.titleTextAttributesTransformer = .init { var copy = $0; copy.font = UIFontMetrics(forTextStyle:.body).scaledFont(for:.face(ofSize:17,weight:.medium)); return copy }
        let button = PressFeedbackButton(configuration:look,primaryAction:UIAction { [weak self] _ in self?.showProjectSheet() })
        button.accessibilityIdentifier = "new-project"
        return button
    }()
    var embeddedBottom:[ObjectIdentifier:NSLayoutConstraint] = [:]
    private let workBadge = DotWorkingBadge()
    var dotWorking:((Bool)->Void)?

    func mount(_ child:NativeWorkspace) {
        child.sidebarVisible = expanded
        child.editingChanged = { [weak self,weak child] in
            guard let self, activeRoom === child else { return }
            refreshDock()
        }
        addChild(child)
        view.install(child.view)
        child.view.backgroundColor = .clear
        child.view.pinEdges(to:view)
        let edge = child.dockBoundary.topAnchor.constraint(equalTo:footer.bottomAnchor)
        embeddedBottom[ObjectIdentifier(child)] = edge
        NSLayoutConstraint.activate([
            edge,
            child.dock.leadingAnchor.constraint(equalTo:footer.leadingAnchor),
            child.dock.trailingAnchor.constraint(equalTo:footer.trailingAnchor)
        ])
        child.didMove(toParent:self)
        // The blur is shaped by these controls. Start at the composer so it
        // builds through the tabs to the bottom of the screen.
        child.table.tideEdges(top:[],bottom:[child.dock,footer])
        for control in [lead,actionGlass,projectPill,footer].compactMap({$0}) { view.bringSubviewToFront(control) }
    }

    func coverChrome(for room:NativeWorkspace,visible:Bool) {
        guard room === activeRoom else { return }
        [lead,tabActionButton,projectPill,footer].forEach { $0?.accessibilityElementsHidden = visible }
        companionButton.accessibilityElementsHidden = visible || !companionVisible
    }

    private func clearConversation() {
        guard let room = conversation else { return }
        coverChrome(for:room,visible:false)
        conversation = nil
        if room.composing || room.requestTask != nil { room.finishSession() }
        embeddedBottom.removeValue(forKey:ObjectIdentifier(room))?.isActive = false
        room.willMove(toParent:nil)
        room.view.removeFromSuperview()
        room.removeFromParent()
        if page == .chat { select(.chat,animate:false) }
    }

    private func routeToHome(_ destination:WorkspaceDestination) {
        let route = { [weak self] in
            guard let self else { return }
            closeDetail(restore:false)
            if case .thread(let id) = destination, let conversation, conversation.thread?.id.uuidString == id {
                select(.chat,animate:false)
                return
            }
            if case .newChat = destination {
                clearConversation()
                compose()
                return
            }
            let room:NativeWorkspace
            if let conversation { room = conversation }
            else {
                room = NativeWorkspace(attachmentCache:attachmentCache)
                room.inlineHome = true
                room.onClose = { [weak self] in self?.clearConversation() }
                room.onDestination = { [weak self] in self?.open($0) }
                room.onDraftTransferred = { [weak self] original in
                    guard let self, dock.textView.text == original else { return }
                    files.removeAll()
                    dock.photoGuide.reset()
                    dock.selectedPlugin = nil
                    dock.textView.text = ""
                    refreshFiles()
                    refreshDock()
                    if expanded { refreshSidebar() }
                }
                conversation = room
                bot?.siblingRoom = room
                room.siblingRoom = bot
                mount(room)
            }
            room.unlockedID = workspace.unlockedID
            workspace.unlockedID = nil
            var departure:MessageFlight?
            if case .draft(let text) = destination {
                view.layoutIfNeeded()
                let previews = files.map { LocalAttachment(id:$0.id,name:$0.name,mime:$0.mime,size:$0.bytes.count) }
                let draft = LocalTurn(role:"user",content:text,files:previews)
                departure = MessageFlight(turn:draft,dock:dock,table:room.table,host:room.view)
                departure?.lift()
            }
            select(.chat,animate:false)
            room.compactEntry = true
            if case .draft(let text) = destination {
                room.dock.selectedPlugin = dock.selectedPlugin
                room.dock.photoGuide.selection = dock.photoGuide.selection
                room.draftFiles = files
                room.draftEffort = dock.effort
                room.dock.workMode = dock.workMode
                room.submitHomeDraft(text,departure:departure)
            } else {
                room.open(destination)
                (pad?.sidebar ?? sidebar)?.highlight(destination)
            }
            UIAccessibility.post(notification:.screenChanged,argument:tabActionButton)
        }
        if let shown = presentedViewController, shown === workspace || shown is CollectionBrowser || shown is PopupController {
            if shown === workspace { workspace.finishSession() }
            shown.dismiss(animated:true,completion:route)
        } else if presentedViewController == nil { route() }
    }
    private var searchHeight:NSLayoutConstraint!
    private lazy var promptHeight = dock.heightAnchor.constraint(greaterThanOrEqualToConstant:TideTheme.inputHeight)
    private let tide = TideView()
    private var neutralCanvas:Bool { usesDetail || page != .tools }
    private let scroll = ToolViewport()
    private let content = UIView()
    private let pageStack = UIStackView()
    private var restingDock:NSLayoutConstraint!
    private var keyboardDock:NSLayoutConstraint!
    private var minimumContent:NSLayoutConstraint!
    private var fittedContent:NSLayoutConstraint!
    private let toolsTitle = label("Tools",.list)
    private var lastColumns = 0
    private let toolGrid = ToolGrid()
    private var toolConstraints:[NSLayoutConstraint] = []
    // Keep the presentation position when a live resize crosses another
    // breakpoint before the previous rearrangement has settled.
    private var gridOrigins = [ObjectIdentifier:CGPoint]()
    private func rememberTools() {
        gridOrigins.removeAll(keepingCapacity:true)
        guard !UIAccessibility.isReduceMotionEnabled, view.window != nil else { return }
        for tile in tools where !tile.isHidden && tile.isDescendant(of:pageStack) && tile.bounds.width > 0 {
            let layer = tile.layer.presentation() ?? tile.layer
            let grid = pageStack.layer.presentation() ?? pageStack.layer
            let midpoint = CGPoint(x:layer.bounds.midX,y:layer.bounds.midY)
            gridOrigins[ObjectIdentifier(tile)] = layer.convert(midpoint,to:grid)
        }
    }

    private func settleTools() {
        guard !gridOrigins.isEmpty else { return }
        defer { gridOrigins.removeAll(keepingCapacity:true) }
        guard page == .tools, !UIAccessibility.isReduceMotionEnabled else { return }
        for tile in tools where !tile.isHidden && tile.isDescendant(of:pageStack) {
            guard let previous = gridOrigins[ObjectIdentifier(tile)] else {
                let reveal = CABasicAnimation(keyPath:"opacity")
                reveal.fromValue = 0
                reveal.toValue = 1
                reveal.duration = 0.22
                tile.layer.add(reveal,forKey:"tools.appear")
                continue
            }
            let end = tile.convert(CGPoint(x:tile.bounds.midX,y:tile.bounds.midY),to:pageStack)
            let delta = CGPoint(x:previous.x-end.x,y:previous.y-end.y)
            guard hypot(delta.x,delta.y)>1 else { continue }
            // A wrap across rows should not carry the full tile over its
            // neighbours. Ease it into the new lane within the grid gutters.
            let distance = hypot(delta.x,delta.y)
            let reach = min(1, 6 / distance)
            let motion = CASpringAnimation(keyPath:"position")
            motion.fromValue = NSValue(cgPoint:CGPoint(x:delta.x*reach,y:delta.y*reach))
            motion.toValue = NSValue(cgPoint:.zero)
            motion.isAdditive = true
            motion.mass = 1
            motion.stiffness = 330
            motion.damping = 34
            motion.duration = min(0.46,motion.settlingDuration)
            tile.layer.add(motion,forKey:"tools.reflow")
        }
    }
    private var tools: [UIButton] = []
    let footer = UIStackView()
    private let footerFade = FooterFade()
    var duoChatFooter:UIView? { onNativeTab == nil ? nil : footer }
    lazy var ribbon = TabRibbon(Page.allCases.map { page in
        page == .bot ? (L10n.string(page.title,table:.common),DotMark.image,DotMark.solid)
            : (L10n.string(page.title,table:.common),glyph(page.symbol),glyph(page.symbol + ".fill"))
    })
    private let stage = TabStage()
    /// Everything that belongs to the page in view, down to its input.
    private var stageViews:[UIView] {
        let content:[UIView] = activeRoom.map { [$0.view] } ?? (page == .projects ? [projects.view,newProject] : [scroll,footerFade,page == .tools ? toolSearch : dock])
        let chrome:[UIView] = [lead,projectPill,toolsTitle,modes]
        return (content + chrome).filter { !$0.isHidden && $0.alpha > 0 }
    }
    private let dock = GlassInput()
    var tabActionButton: GlyphButton!
    private var companionVisible = false
    private let actionGlass = GlassActions()
    private var leadSymbol = "line.3.horizontal"
    private lazy var companionButton = GlyphButton("companion","Companion") { [weak self] in
        guard let self, page == .bot, detail == nil, presentedViewController == nil, drawer.isHidden else { return }
        view.endEditing(true)
        CompanionMessages.shared.bind(bot?.archive?.attachments.owner, temporary:bot?.temporary == true)
        CompanionPresenter.show(from:self, dialogue:bot?.voiceDialogue)
    }
    private enum TabAction { case settings, voice, temporary, conversation, tasks }
    private var activeAction: TabAction?


    func updateTabAction() {
        let hideAction = page == .tools || detail != nil || page == .projects && projectRoom == nil
        companionVisible = page == .bot && detail == nil
        setChromeVisible(companionVisible, button: companionButton)
        let replacing = !tabActionButton.isHidden && tabActionButton.alpha > 0 && activeAction != nil
        setChromeVisible(!hideAction, button: tabActionButton)
        if railProjectBack.superview != nil { railProjectBack.isHidden = !inProject || detail != nil }
        guard !hideAction else { return }
        let next: TabAction = page == .bot ? .voice : page == .projects ? .tasks : (conversation == nil ? .temporary : .conversation)
        tabActionButton.isEnabled = next != .voice || bot?.canTalk == true
        guard next != activeAction else { return }
        tabActionButton.menu = next == .conversation ? conversation?.conversationMenu() : nil
        tabActionButton.showsMenuAsPrimaryAction = next == .conversation
        activeAction = next
        let settings = UIImage(icon:"slider.horizontal.3",withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.regular))
        let temporary = next == .temporary
        tabActionButton.accessibilityLabel = L10n.string(temporary ? "Incognito chat" : next == .voice ? "Voice conversation" : next == .conversation ? "Conversation" : next == .tasks ? "Tasks" : "Settings", table: .common)
        tabActionButton.accessibilityIdentifier = temporary ? "temporary-chat" : next == .tasks ? "project-tasks" : nil
        let image = temporary ? TemporaryChat.symbol : next == .voice
            ? glyph("phone") : next == .conversation ? glyph("more") : next == .tasks ? glyph("checklist") : settings
        actionGlass.replace(image,on:tabActionButton,animated:replacing)
    }

    private func setChromeVisible(_ visible: Bool, button: GlyphButton) {
        // Alpha is the destination even while the presentation layer is moving.
        // Compare the requested state, not presentation alpha. A press can
        // still be ending when the sidebar reopens or a tab switch reverses.
        if visible == button.isUserInteractionEnabled,
           visible ? (!button.isHidden && button.alpha == 1) : (button.isHidden || button.alpha == 0) { return }
        button.isUserInteractionEnabled = visible
        button.accessibilityElementsHidden = !visible
        // The two actions are one piece of glass that divides and closes up again.
        if button === lead && expanded && !visible {
            button.layer.removeAllAnimations()
            button.isHidden = true
            button.alpha = 0
            button.transform = .identity
            return
        }
        if button === companionButton, button.window != nil, !UIAccessibility.isReduceMotionEnabled {
            actionGlass.divide(companionButton,from:tabActionButton,visible:visible)
            return
        }
        button.imageView?.alpha = 1
        let motion = !UIAccessibility.isReduceMotionEnabled
        let small = motion ? CGAffineTransform(scaleX:0.82,y:0.82) : .identity
        if visible && button.isHidden {
            UIView.performWithoutAnimation {
                button.alpha = 0
                button.transform = small
                button.isHidden = false
            }
        }
        let apply = {
            button.alpha = visible ? 1 : 0
            button.transform = visible ? .identity : small
        }
        guard button.window != nil else {
            apply()
            button.isHidden = !visible
            return
        }
        UIView.animate(withDuration:motion ? (visible ? 0.28 : 0.18) : 0.12,delay:0,
                       options:[.beginFromCurrentState,.allowUserInteraction,.curveEaseInOut],
                       animations:apply) { [weak button] _ in
            guard let button, button.alpha == 0 else { return }
            button.isHidden = true
        }
    }

    private var footerWidth: NSLayoutConstraint!
    private var navHeight: NSLayoutConstraint!
    private let toolSearch = UISearchTextField()
    private let drawer = NavigationDrawer()
    private var drawerRequest = UUID()
    let media = MediaSelection()
    private var files: [DraftFile] = []
    private let speech = VoiceDraft()
    var lead: GlyphButton!
    private var topAlignment: NSLayoutConstraint!
    private var centerAlignment: NSLayoutConstraint!
    private var editingDraft = false
    var page = Page.chat
    private lazy var voiceNote = Dictation(speech,dock)
    let attachmentCache = DraftMediaCache()
    lazy var workspace: NativeWorkspace = {
        let controller = NativeWorkspace(attachmentCache:attachmentCache)
        controller.onLogout = { [weak self] in
            VeloxityShortcuts.refresh()
            guard let self else { return }
            media.invalidatePending()
            drawerRequest = UUID()
            fileTask?.cancel(); cancelLibrary()
            dock.commandFiles = []; dock.onCommandFile = nil
            drawer.setThreads([])
            pad?.sidebar.threads = []
            sidebar?.threads = []
            bot?.resetSession()
            parkedHomeDrafts.removeAll()
            clearConversation()
            dropProjects()
            dock.textView.text = ""; files = []; refreshFiles(); refreshDock()
        }
        controller.onTab = { [weak self] name in
            guard name != "Search" else {
                let leaving = self?.presentedViewController?.transitionCoordinator
                if leaving?.animate(alongsideTransition:nil,completion:{ _ in self?.showSearch() }) != true { self?.showSearch() }
                return
            }
            if let page = Page.allCases.first(where:{$0.title == name}) { self?.select(page) }
        }
        controller.homeRoute = { [weak self] in self?.routeToHome($0) }
        return controller
    }()

    private var firstVisit = true
    private var fileTask:Task<Void,Never>?
    private var libraryTask:Task<Void,Never>?
    private var previousSelection:PadSidebar.Action?
    private func cancelLibrary() {
        guard let pending = libraryTask else { return }
        pending.cancel()
        finishLibraryRequest(restore:true)
    }
    private func finishLibraryRequest(restore:Bool) {
        libraryTask = nil
        if restore { (pad?.sidebar ?? sidebar)?.selection = previousSelection }
        previousSelection = nil
    }
    func textViewDidChangeSelection(_ textView:UITextView) { dock.refreshCommands(); dock.suggest(in:nil,past:bot?.temporary == true ? nil : bot?.archive?.threads) }
    @objc private func updateProfile() { updateSelection(animate:false) }
    private var parkedHomeDrafts = [String:(String,[DraftFile],ComposerPlugin?)]()
    private static var draftSpace:String {
        IntelligencePolicy.current == .onDeviceOnly ? HybridRuntime.deviceSpace : "account"
    }
    private var isolatedWorkspace = HomeController.draftSpace
    @objc private func intelligenceChanged() {
        let next = Self.draftSpace
        guard isolatedWorkspace != next else { return }
        speech.stop()
        dock.photoGuide.reset()
        parkedHomeDrafts[isolatedWorkspace] = (dock.textView.text ?? "",files,dock.selectedPlugin)
        isolatedWorkspace = next
        let restored = parkedHomeDrafts.removeValue(forKey:next) ?? ("",[],nil)
        dock.textView.text = restored.0
        files = restored.1
        dock.selectedPlugin = restored.2
        dock.commandFiles = []
        dock.onCommandFile = nil
        refreshFiles()
        refreshDock()
        // Keep credentials and the previous archive intact. Rebind all readers.
        drawerRequest = UUID()
        drawer.setThreads([])
        drawer.source = nil
        sidebar?.threads = []
        pad?.sidebar.threads = []
        media.invalidatePending()
        fileTask?.cancel()
        cancelLibrary()
        clearConversation()
        dropProjects()
        bot?.suspendDraft()
        bot?.open(.workspace)
        refreshSidebar()
        if !drawer.isHidden { prepareDrawer() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self,selector:#selector(openInvitation),name:AppDelegate.openInvitation,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(conversationsChanged),name:ChatArchive.stored,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(intelligenceChanged),name:IntelligencePolicy.changed,object:nil)
        tide.neutral = neutralCanvas
        view.install(tide)
        tide.pinEdges(to: view)
        lead = GlyphButton("line.3.horizontal", "Conversations") { [weak self] in
            guard let self else { return }
            if self.editingDraft { self.closeEditor() } else if self.inProject { self.stepBack() } else { self.toggleSidebar() }
        }
        let options = GlyphButton("slider.horizontal.3", "Settings") { [weak self] in
            guard let self else { return }
            if page == .bot { bot?.startConversation() }
            else if page == .projects { showTasks() }
            else if page == .chat { if conversation == nil { startTemporaryChat() } }
            else { open(.settings) }
        }
        options.configuration?.image = nil
        options.setImage(nil,for:.normal)
        view.install(lead)
        tabActionButton = options
        view.install(actionGlass)
        actionGlass.pinEdges(to:view)
        actionGlass.hold(options)
        let companion = companionButton
        companion.accessibilityIdentifier = "home.companion"
        companion.accessibilityLabel = L10n.string("voice.voice_stage.companion",table:.voice)
        companion.isHidden = true
        companion.isUserInteractionEnabled = false
        companion.accessibilityElementsHidden = true
        actionGlass.hold(companion)
        companionBeside = [
            companion.trailingAnchor.constraint(equalTo:options.leadingAnchor,constant:-10),
            companion.centerYAnchor.constraint(equalTo:options.centerYAnchor)
        ]
        companionBelow = [
            companion.centerXAnchor.constraint(equalTo:options.centerXAnchor),
            companion.topAnchor.constraint(equalTo:options.bottomAnchor,constant:DuoActionRail.spacing)
        ]
        NSLayoutConstraint.activate(companionBeside)
        modes.selectedSegmentIndex = 0
        modes.isHidden = true
        modes.accessibilityIdentifier = "workspace-mode"
        modes.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            dock.workMode = modes.selectedSegmentIndex == 1
            if !dock.workMode && ["fast","ultra"].contains(dock.effort) { dock.effort = "auto" }
            refreshDock()
        },for:.valueChanged)
        view.install(modes)
        NSLayoutConstraint.activate([
            modes.centerYAnchor.constraint(equalTo:lead.centerYAnchor),
            modes.centerXAnchor.constraint(equalTo:view.safeAreaLayoutGuide.centerXAnchor),
            modes.widthAnchor.constraint(equalToConstant:158),
            modes.heightAnchor.constraint(equalToConstant:40)
        ])
        view.install(scroll)
        view.insertSubview(scroll,belowSubview:lead)
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsVerticalScrollIndicator = false
        toolsTitle.accessibilityTraits.insert(.header)
        toolsTitle.font = .face(forTextStyle:.headline)
        toolsTitle.isHidden = true
        view.install(toolsTitle)
        toolsTitle.centerXAnchor.constraint(equalTo:view.safeAreaLayoutGuide.centerXAnchor).isActive = true
        toolsTitle.centerYAnchor.constraint(equalTo:lead.centerYAnchor).isActive = true
        scroll.install(content)
        content.install(pageStack)
        scroll.keyboardDismissMode = .interactive
        scroll.alwaysBounceVertical = true
        pageStack.axis = .vertical
        pageStack.spacing = TideTheme.row
        pageStack.alignment = .fill
        view.install(footer)
        footer.axis = .vertical
        footer.alignment = .center
        footer.spacing = 12
        let dismissKeyboard = UITapGestureRecognizer(target:self,action:#selector(closeEditor))
        dismissKeyboard.delegate = self
        scroll.addGestureRecognizer(dismissKeyboard)
        dock.accessibilityIdentifier = "homeComposer"
        scroll.tideEdges(top:[lead,options,companion,toolsTitle,modes],bottom:[footer])
        footer.addArrangedSubview(dock)
        footer.addArrangedSubview(toolSearch)
        footer.addArrangedSubview(newProject)
        newProject.isHidden = true
        newProject.widthAnchor.constraint(equalTo:footer.widthAnchor).isActive = true
        newProject.heightAnchor.constraint(greaterThanOrEqualToConstant:52).isActive = true
        toolSearch.accessibilityIdentifier = "toolSearch"
        styleSearch(toolSearch,radius:TideTheme.compactComposerRadius)
        toolSearch.attributedPlaceholder = NSAttributedString(string:L10n.string("Search tools", table: .common),attributes:[.foregroundColor:TideTheme.secondary.color])
        let lineHeight = GlassInput.compactHeight(for:traitCollection)
        promptHeight.constant = lineHeight
        promptHeight.priority = .init(999)
        promptHeight.isActive = true
        searchHeight = toolSearch.heightAnchor.constraint(equalToConstant:lineHeight)
        toolSearch.widthAnchor.constraint(equalTo:footer.widthAnchor).isActive = true
        toolSearch.addTarget(self,action:#selector(filterTools),for:.editingChanged)
        toolSearch.addTarget(self,action:#selector(searchFocusChanged),for:[.editingDidBegin,.editingDidEnd])
        footerFade.install(over:scroll,from:footer.topAnchor)
        let nav = ribbon
        footer.addArrangedSubview(nav)
        stage.marks = [glyph(Page.chat.symbol + ".fill"),DotMark.solid,glyph(Page.projects.symbol + ".fill"),glyph(Page.tools.symbol + ".fill")]
        nav.pick = { [weak self] index in
            guard let self, let next = Page(rawValue:index) else { return }
            if page == next {
                if detail == nil, inProject { stepOut() }
                return
            }
            select(next)
        }
        installProjects()
        nav.scrub = { [weak self] in self?.scrub($0) }
        nav.install(workBadge)
        let dot = nav.buttons[Page.bot.rawValue]
        NSLayoutConstraint.activate([
            workBadge.centerXAnchor.constraint(equalTo:dot.centerXAnchor,constant:12),
            workBadge.centerYAnchor.constraint(equalTo:dot.centerYAnchor,constant:-14),
            workBadge.widthAnchor.constraint(equalToConstant:30),
            workBadge.heightAnchor.constraint(equalToConstant:17)
        ])
        let safe = view.safeAreaLayoutGuide
        topAlignment = pageStack.topAnchor.constraint(equalTo:content.topAnchor, constant:TideTheme.row)
        centerAlignment = pageStack.centerYAnchor.constraint(equalTo:content.centerYAnchor)
        centerAlignment.priority = .defaultHigh
        restingDock = footer.bottomAnchor.constraint(equalTo:safe.bottomAnchor,constant:-8)
        keyboardDock = footer.bottomAnchor.constraint(equalTo:view.keyboardLayoutGuide.topAnchor,constant:-8)
        minimumContent = content.heightAnchor.constraint(greaterThanOrEqualTo:scroll.frameLayoutGuide.heightAnchor)
        fittedContent = content.heightAnchor.constraint(equalTo:scroll.frameLayoutGuide.heightAnchor)
        fittedContent.priority = .defaultLow
        edgeLead = lead.leadingAnchor.constraint(equalTo:safe.leadingAnchor,constant:20)
        edgeTop = lead.topAnchor.constraint(equalTo:safe.topAnchor)
        edgeTrail = options.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-20)
        standardActions = [
            edgeTrail,
            options.centerYAnchor.constraint(equalTo:lead.centerYAnchor)
        ]
        NSLayoutConstraint.activate(standardActions)
        gridLead = pageStack.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:TideTheme.margin)
        gridTrail = pageStack.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-TideTheme.margin)
        NSLayoutConstraint.activate([
            edgeLead,edgeTop,
            scroll.leadingAnchor.constraint(equalTo:safe.leadingAnchor), scroll.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            scroll.topAnchor.constraint(equalTo:view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo:view.bottomAnchor),
            content.topAnchor.constraint(equalTo:scroll.contentLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo:scroll.contentLayoutGuide.bottomAnchor),
            content.leadingAnchor.constraint(equalTo:scroll.contentLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo:scroll.contentLayoutGuide.trailingAnchor),
            content.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor),
            minimumContent, fittedContent,
            pageStack.topAnchor.constraint(greaterThanOrEqualTo:content.topAnchor, constant:TideTheme.row),
            pageStack.bottomAnchor.constraint(lessThanOrEqualTo:content.bottomAnchor, constant:-TideTheme.row),
            gridLead,gridTrail,
            footer.leadingAnchor.constraint(greaterThanOrEqualTo:safe.leadingAnchor, constant:12),
            footer.trailingAnchor.constraint(lessThanOrEqualTo:safe.trailingAnchor, constant:-12),
            footer.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            footer.widthAnchor.constraint(lessThanOrEqualToConstant:600),
            restingDock,
            dock.widthAnchor.constraint(equalTo:footer.widthAnchor),
            nav.widthAnchor.constraint(equalToConstant:TabRibbon.pitch * CGFloat(Page.allCases.count))
        ])
        navHeight = nav.heightAnchor.constraint(equalToConstant:TideTheme.hit)
        navHeight.priority = .required
        navHeight.isActive = true
        footerWidth = footer.widthAnchor.constraint(equalTo:safe.widthAnchor, constant:-2 * TideTheme.margin)
        footerWidth.priority = .init(999)
        footerWidth.isActive = true
        dock.textView.delegate = self
        dock.begin = { [weak self] in
            guard let self else { return }
            if self.editingDraft || !self.files.isEmpty { self.showEffort() } else { self.compose() }
        }
        dock.perform = { [weak self] in self?.performDockAction() }
        media.host = self
        dock.onPaste = { [weak self] file in self?.media.receive?(file) }
        dock.photoGuide.host = self
        media.receive = { [weak self] file in
            guard let self else { return }
            guard file.bytes.count <= 8*1024*1024, files.count < 8 else { media.error("Up to 8 files, 8 MB each"); return }
            files.append(file); refreshFiles(); refreshDock()
            dock.photoGuide.check(files, in: dock)
        }
        dock.mic.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if editingDraft { closeEditor() }
            voiceNote.start()
        }, for:.touchUpInside)
        dock.hold = { [weak self] down in
            guard let self else { return }
            if down { voiceNote.start() } else { voiceNote.end(.stop) }
        }
        dock.converse = { [weak self] in self?.startVoice() }
        voiceNote.changed = { [weak self] in self?.refreshDock(); self?.updateGreeting() }
        voiceNote.failed = { [weak self] message in self?.media.error(message) }
        voiceNote.send = { [weak self] in self?.performDockAction() }
        drawer.host = self
        drawer.choose = { [weak self] id in
            guard let self else { return }
            if let tab = Page.allCases.first(where:{$0.title == id}) { select(tab); return }
            switch id {
            case "settings": open(.settings)
            case "search": showSearch()
            case "new": closeDetail(); clearConversation(); compose()
            case "history": open(.history)
            case "projects","Projects": open(.projects)
            case "files": open(.files)
            case "scheduled": open(.scheduled)
            case "starmesh": open(.starmesh)
            default: open(.thread(id))
            }
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (home:HomeController,_:UITraitCollection) in
            let lineHeight = GlassInput.compactHeight(for:home.traitCollection)
            home.promptHeight.constant = lineHeight
            home.searchHeight.constant = lineHeight
            if home.page == .tools { home.filterTools() }
        }
        let reveal = UIPanGestureRecognizer(target:self,action:#selector(revealDrawer(_:)))
        reveal.maximumNumberOfTouches = 1
        reveal.delegate = self
        view.addGestureRecognizer(reveal)
        scroll.panGestureRecognizer.require(toFail:reveal)
        dock.onPlugin = { [weak self] _ in self?.refreshDock() }
        dock.onBrowseFiles = { [weak self] in self?.media.documents() }
        dock.add.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            media.showMenu(over:self, anchor:dock.add,includePlugins:!speech.active,prompts:{ [weak self] in self?.showPrompts { self?.take($0) } }) { [weak self] in
                self?.compose()
                self?.dock.beginPluginSearch()
            }
        },for:.touchUpInside)
        NotificationCenter.default.addObserver(self, selector:#selector(stopVoice), name:UIApplication.didEnterBackgroundNotification, object:nil)
        NotificationCenter.default.addObserver(self, selector:#selector(stopVoice), name:AVAudioSession.interruptionNotification, object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(updateProfile),name:.botProfileDidChange,object:nil)
        select(.chat, animate:false)
    }

    @objc private func stopVoice() { speech.stop(); bot?.speech.stop(); conversation?.speech.stop(); workspace.speech.stop() }

    override func viewDidAppear(_ animated:Bool) {
        super.viewDidAppear(animated)
        if expanded { refreshSidebar() }
        dock.textView.autocorrectionType = DisplayOptions.autoCorrection ? .default : .no
        if firstVisit {
            firstVisit = false
            switch DisplayOptions.startPage {
            case "Bot","Dot": select(.bot,animate:false)
            case "History": open(.history)
            default: break
            }
        }
        fileTask?.cancel()
        dock.commandFiles = []; dock.onCommandFile = nil
        fileTask = Task { [weak self] in
            guard let id = try? await HybridRuntime.archiveID(ChatAPI()),
                  let archive = try? await Task.detached(operation:{ try ChatArchive(user:id) }).value,
                  !Task.isCancelled, let self else { return }
            // Tasks that were cut off go on without a visit to their project.
            if ProjectDesk.shared.owner != id { readyProjects() }
            dock.connectFiles(archive,receive:media.receive,error:{ [weak self] in self?.media.error($0) })
        }
        openInvitation()
        guard reloadBotOnReturn else { return }
        reloadBotOnReturn = false
        if page == .bot { bot?.resumeBot() }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        guard onNativeTab != nil, let tabActionButton else { return }
        let rail = DuoActionRail.layout(in:self,minimumActions:1)
        guard rail != sidePosition || sidePage != page else { return }
        sidePage = page
        sidePosition = rail
        NSLayoutConstraint.deactivate(sideActions)
        if rail == nil || page != .projects { railProjectBack.removeFromSuperview() }
        if let rail {
            NSLayoutConstraint.deactivate(standardActions)
            // With little vertical room, keep the keyboard dismissal on the
            // tab axis and move Temporary Chat into the header.
            if page == .projects {
                if railProjectBack.superview == nil {
                    railProjectBack.translatesAutoresizingMaskIntoConstraints = false
                    railProjectBack.accessibilityIdentifier = "project-back"
                    view.insertSubview(railProjectBack,belowSubview:actionGlass)
                }
                sideActions = rail.constraints(in:view,first:railProjectBack,second:tabActionButton)
            } else if page == .chat && !railFitsChat {
                sideActions = standardActions
            } else {
                sideActions = rail.constraints(in:view,first:tabActionButton,second:nil)
            }
            if collapseDraft.superview == nil {
                // A fold can restore this strip while a detail is on screen.
                // Keep it beneath that detail, just like the other home actions.
                collapseDraft.isHidden = true
                collapseDraft.translatesAutoresizingMaskIntoConstraints = false
                view.insertSubview(collapseDraft,belowSubview:actionGlass)
                collapseDraft.accessibilityElementsHidden = detail != nil
                collapseDraft.accessibilityIdentifier = "collapse-draft"
            }
            sideActions.append(contentsOf:[
                collapseDraft.centerXAnchor.constraint(equalTo:view.leftAnchor,constant:rail.centerX),
                collapseDraft.bottomAnchor.constraint(equalTo:view.topAnchor,constant:rail.bottom)
            ])
            NSLayoutConstraint.activate(sideActions)
        } else {
            sideActions.removeAll()
            collapseDraft.removeFromSuperview()
            NSLayoutConstraint.activate(standardActions)
        }
        // Dot's two calls share the rail. Beside each other, one of them would
        // leave the display edge and float over the conversation.
        // The keyboard leaves a shorter strip, so the pair closes up a little.
        let room = rail.map { $0.bottom + DuoActionRail.spacing - $0.top - 2 * TideTheme.hit } ?? 0
        let stacked = rail != nil && room >= 3
        companionBelow.last?.constant = min(DuoActionRail.spacing,max(3,room))
        NSLayoutConstraint.deactivate(stacked ? companionBeside : companionBelow)
        NSLayoutConstraint.activate(stacked ? companionBelow : companionBeside)
        updateTabAction()
        updateLead()
    }

    // Keep the header alignment anchor in place when the keyboard appears.
    // Only one of these two controls is ever visible or accessible.
    private var railFitsChat:Bool {
        guard let rail = sidePosition else { return false }
        return rail.bottom - rail.top >= 2 * TideTheme.hit + DuoActionRail.spacing
    }
    private func updateLead() {
        let lower = sidePosition != nil && page == .chat && editingDraft
        if sidePosition != nil { setChromeVisible(lower, button: collapseDraft) }
        let projectOnRail = railProjectBack.superview != nil && inProject
        if railProjectBack.superview != nil {
            railProjectBack.isHidden = !projectOnRail || detail != nil
        }
        setChromeVisible(!lower && !projectOnRail && (!expanded || editingDraft || inProject), button: lead)
    }

    // The first layout can run before there is a window to measure.
    override func viewIsAppearing(_ animated:Bool) {
        super.viewIsAppearing(animated)
        view.setNeedsLayout()
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if tide.neutral != neutralCanvas { tide.neutral = neutralCanvas }
        let spacing = workspaceSpacing
        edgeLead.constant = spacing.controls
        edgeTrail.constant = -spacing.controls
        edgeTop.constant = spacing.top
        (pad?.sidebar ?? sidebar)?.alignHeader(to:lead)
        let width = view.safeAreaLayoutGuide.layoutFrame.width
        // Reserve header space only for controls that actually remain here.
        let headerActions = railFitsChat && lead.alpha == 0 ? 0 : TideTheme.hit + 8
        let fitsModes = width >= 158 + 2 * (spacing.controls + headerActions)
        modes.isHidden = !wide || page != .chat || conversation != nil || !fitsModes || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        gridLead.constant = spacing.grid
        gridTrail.constant = -spacing.grid
        let restOffset: CGFloat = spacing.bottom > 0 ? -spacing.bottom : (view.safeAreaInsets.bottom >= 24 ? 10 : -4)
        restingDock.constant = DuoActionRail.footerOffset(in:self) ?? restOffset
        keyboardDock.constant = -max(8,spacing.bottom)
        footerWidth.constant = -2 * (editingDraft ? spacing.composer : spacing.dock)
        let top = max(0,lead.frame.maxY-scroll.frame.minY+8)
        let bottom = max(0,scroll.frame.maxY-footer.frame.minY+8)
        if scroll.contentInset.top != top || scroll.contentInset.bottom != bottom {
            let atTop = scroll.contentOffset.y <= -scroll.contentInset.top+1
            minimumContent.constant = -(top + bottom)
            fittedContent.constant = -(top + bottom)
            scroll.contentInset = UIEdgeInsets(top:top,left:0,bottom:bottom,right:0)
            if atTop { scroll.contentOffset = CGPoint(x:0,y:-top) }
        }
        updateGreeting()
        if page == .tools && lastColumns != toolColumns { reflowTools(keepPosition:true) }
    }

    private func scrub(_ event:TabRibbon.Event) {
        switch event {
        case .began:
            view.endEditing(true)
            stage.begin(stageViews,from:page.rawValue,in:view,below:footer)
        case .moved(let position):
            stage.move(position)
            let distance = position - CGFloat(page.rawValue)
            actionGlass.follow(opacity:TabStage.presence(distance),x:TabStage.offset(distance) * (view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1))
        case .ended(let index):
            if let next = Page(rawValue:index), next != page { select(next,scrubbed:true) }
            stage.land(stageViews,at:index)
            actionGlass.settle()
        }
    }
    private func select(_ next: Page, animate: Bool = true, scrubbed: Bool = false) {
        if !scrubbed { stage.clear() }
        speech.stop()
        cancelLibrary()
        reloadBotOnReturn = false
        if next != .chat { media.invalidatePending() }
        if let conversation {
            if next != .chat {
                conversation.view.endEditing(true)
                conversation.speech.stop()
                conversation.saveCurrentDraft()
            }
            conversation.view.isHidden = next != .chat
        }
        if next != .bot, let bot { bot.suspendDraft(); bot.view.endEditing(true); bot.speech.stop(); bot.view.isHidden = true }
        if next != .projects {
            projects.leaveSearch()
            projects.view.isHidden = true
            if let room = errandRoom ?? projectRoom {
                room.view.endEditing(true)
                room.speech.stop()
                room.saveCurrentDraft()
                room.view.isHidden = true
            }
        }
        toolSearch.resignFirstResponder()
        toolSearch.text = nil
        dock.textView.resignFirstResponder()
        editingDraft = false
        footerWidth.constant = -2 * workspaceSpacing.dock
        scroll.isHidden = true
        page = next
        view.setNeedsLayout()
        toolsTitle.isHidden = next != .tools
        pageStack.isHidden = false
        (pad?.sidebar ?? sidebar)?.highlight(next.title)
        onNativeTab?(next.rawValue)
        modes.isHidden = !wide || next != .chat || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        pageStack.alpha = 1
        pageStack.accessibilityElementsHidden = false
        // An inactive transcript must not pin the next editor to its keyboard
        // guide while UIKit is still dismissing the previous tab's keyboard.
        searchHeight.isActive = next == .tools
        toolSearch.isHidden = next != .tools
        dock.isHidden = next != .chat || conversation != nil
        if animate { TideMotion.crossfade([tide]) }
        tide.browsing = next == .tools
        tide.neutral = neutralCanvas
        view.backgroundColor = TideTheme.paper.color
        pageStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        pageStack.spacing = next == .tools ? 12 : TideTheme.row
        pageStack.alignment = next == .bot ? .center : .fill
        topAlignment.isActive = next == .tools
        centerAlignment.isActive = next != .tools
        switch next {
        case .chat:
            if conversation != nil { break }
            pageStack.addArrangedSubview(HomeGreeting(greetingKey))
        case .projects:
            (errandRoom ?? projectRoom)?.view.isHidden = false
            projects.view.isHidden = projectRoom != nil
            readyProjects()
        case .bot:
            if bot == nil {
                let child = NativeWorkspace(attachmentCache:attachmentCache)
                child.botMode = true
                child.sidebarVisible = expanded
                child.onTab = { [weak self] _ in self?.select(.chat) }
                child.voiceAvailability = { [weak self] ready in
                    guard let self, page == .bot else { return }
                    tabActionButton.isEnabled = ready
                }
                child.onDestination = { [weak self] in self?.open($0) }
                child.streamChanged = { [weak self] working in
                    self?.workBadge.setWorking(working)
                    self?.dotWorking?(working)
                }
                child.siblingRoom = conversation
                conversation?.siblingRoom = child
                mount(child)
                bot = child
            }
            if let bot {
                view.bringSubviewToFront(lead)
                view.bringSubviewToFront(actionGlass)
                view.bringSubviewToFront(footer)
                bot.view.isHidden = false
                bot.resumeBot()
            }
        case .tools:
            // Reuse configured controls. Rebuilding the grid on each scrub
            // blocks the first frame of the selection animation.
            if tools.isEmpty {
                addTools([(.files,"Files",.files),(.agents,"Subagents",.agents),(.studio,"Dot Studio",.studio)])
                addTools([(.prompts,"Prompts",.prompts)])
                addTools([(.health,"Health",nil),(.history,"Conversations",.history)])
                addTools([(.plugins,"Plugins",.plugins),(.settings,"Settings",.settings)])
                addTools([(.projects,"Projects",.projects)])
                addTools([(.starmesh,"StarMesh",.starmesh)])
                addTools([(.scheduled,"Scheduled",.scheduled)])
                addTools([(.skills,"Skills",.settingsPanel("Skills")),(.vault,"Vault",.settingsPanel("Vault"))])
            }
            filterTools()
        }
        paintPill()
        showNewProject()
        scroll.isHidden = next == .bot || next == .projects || (next == .chat && conversation != nil)
        footerFade.isHidden = scroll.isHidden
        updateTabAction()
        updateSelection(animate:animate)
        refreshDock()
        scroll.setContentOffset(CGPoint(x:0,y:-scroll.contentInset.top), animated:false)
        // A tap already names its page, so the page is simply there. The fixed
        // controls stay put and only what they frame is replaced.
        guard animate, !scrubbed else { return }
        let field:UIView = activeRoom?.dock ?? (next == .tools ? toolSearch : next == .projects ? newProject : dock)
        for item in (activeRoom?.tabContents ?? [next == .projects ? projects.view! : scroll]) + [toolsTitle,modes,projectPill] where !item.isHidden { TabStage.arrive(item,from:0,opacity:0) }
        TabStage.arrive(field,from:0,opacity:0.55)
    }

    func openHealth() {
        guard presentedViewController == nil, !(detail is HealthController) else { return }
        view.endEditing(true)
        stopVoice()
        cancelLibrary()
        exitTemporary()
        suspendBotForDetail()
        let health = HealthController()
        display(health)
    }

    private var greetingKey: String {
        switch Calendar.current.component(.hour, from:Date()) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }

    private func addTools(_ entries: [(ToolArtwork,String,WorkspaceDestination?)]) {
        for (symbol,name,destination) in entries {
            let button = PressFeedbackButton(type:.custom)
            var glass = UIButton.Configuration.tideGlass()
            glass.cornerStyle = .fixed
            glass.background.cornerRadius = 24
            button.configuration = glass
            button.layer.cornerCurve = .continuous
            button.layer.cornerRadius = 24
            button.accessibilityLabel = L10n.string(name, table: .common)
            button.accessibilityIdentifier = name
            let title = label(name,.aside)
            title.font = UIFontMetrics(forTextStyle:.body).scaledFont(for:.face(ofSize:17,weight:.medium))
            title.isAccessibilityElement = false
            let icon = UIImageView(image:symbol.image())
            icon.contentMode = .scaleAspectFit
            button.install(title)
            button.install(icon)
            NSLayoutConstraint.activate([
                button.heightAnchor.constraint(greaterThanOrEqualToConstant:TideTheme.tileHeight),
                title.leadingAnchor.constraint(equalTo:button.leadingAnchor,constant:18),
                title.trailingAnchor.constraint(equalTo:button.trailingAnchor,constant:-14),
                title.topAnchor.constraint(equalTo:button.topAnchor,constant:14),
                title.bottomAnchor.constraint(lessThanOrEqualTo:icon.topAnchor,constant:-12),
                icon.heightAnchor.constraint(equalToConstant:34),
                icon.widthAnchor.constraint(equalTo:icon.heightAnchor),
                icon.leadingAnchor.constraint(equalTo:title.leadingAnchor),
                icon.bottomAnchor.constraint(equalTo:button.bottomAnchor,constant:-14)
            ])
            button.addAction(UIAction { [weak self] _ in
                TouchFeedback.shared.play(.expand)
                if let destination { self?.open(destination) } else { self?.openHealth() }
            }, for:.touchUpInside)
            if symbol == .vault { installOfflineVaultShortcut(button) }
            tools.append(button)
        }
    }

    private var toolColumns:Int {
        if traitCollection.preferredContentSizeCategory.isAccessibilityCategory { return 1 }
        let usable = max(0,view.safeAreaLayoutGuide.layoutFrame.width - 2 * workspaceSpacing.grid)
        let minWidth = UIFontMetrics(forTextStyle:.body).scaledValue(for:150)
        return max(1,min(5,Int((usable+16)/(minWidth+16))))
    }
    @objc private func filterTools() {
        reflowTools(keepPosition:false)
    }
    private func reflowTools(keepPosition:Bool) {
        guard page == .tools else { return }
        // Split view animates our host. Its implicit position animation must
        // not also carry individual tiles across other rows.
        UIView.performWithoutAnimation { configureGrid(keepPosition:keepPosition) }
    }

    private func configureGrid(keepPosition:Bool) {
        let query = (toolSearch.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        let inSidebar:Set<String> = ["Scheduled","Projects","Conversations","Settings"]
        let matches = tools.filter {
            if !query.isEmpty { return ($0.accessibilityLabel ?? "").localizedStandardContains(query) }
            return !wide || !inSidebar.contains($0.accessibilityIdentifier ?? "")
        }
        if keepPosition { rememberTools() }
        else { gridOrigins.removeAll(keepingCapacity:true) }
        // Liquid Glass rebuilds its backdrop when moved between stack views.
        // Keep tiles in one hierarchy and replace only the grid constraints.
        NSLayoutConstraint.deactivate(toolConstraints)
        toolConstraints.removeAll(keepingCapacity:true)
        pageStack.arrangedSubviews.filter { $0 !== toolGrid }.forEach { $0.removeFromSuperview() }
        let columns = toolColumns
        lastColumns = columns
        for tile in tools {
            if tile.superview !== toolGrid { toolGrid.install(tile) }
            tile.isHidden = !matches.contains(tile)
            if tile.isHidden || !keepPosition { tile.layer.removeAnimation(forKey:"tools.reflow") }
        }
        if matches.isEmpty {
            toolGrid.removeFromSuperview()
            let empty = WorkspaceState("magnifyingglass","No matching tools","Try another search.")
            pageStack.addArrangedSubview(empty)
            empty.heightAnchor.constraint(greaterThanOrEqualToConstant:210).isActive = true
        } else {
            if toolGrid.superview == nil { pageStack.addArrangedSubview(toolGrid) }
            let fraction = 1 / CGFloat(columns)
            for (i,tile) in matches.enumerated() {
                let row = i - i % columns
                toolConstraints.append(tile.widthAnchor.constraint(equalTo:toolGrid.widthAnchor,
                    multiplier:fraction,constant:-16*(1-fraction)))
                if row == i {
                    toolConstraints.append(tile.leadingAnchor.constraint(equalTo:toolGrid.leadingAnchor))
                    if i == 0 { toolConstraints.append(tile.topAnchor.constraint(equalTo:toolGrid.topAnchor)) }
                    else { toolConstraints.append(tile.topAnchor.constraint(equalTo:matches[i-columns].bottomAnchor,constant:12)) }
                    if i+columns >= matches.count {
                        toolConstraints.append(tile.bottomAnchor.constraint(equalTo:toolGrid.bottomAnchor))
                    }
                } else {
                    toolConstraints.append(tile.leadingAnchor.constraint(equalTo:matches[i-1].trailingAnchor,constant:16))
                    toolConstraints.append(tile.topAnchor.constraint(equalTo:matches[row].topAnchor))
                    toolConstraints.append(tile.bottomAnchor.constraint(equalTo:matches[row].bottomAnchor))
                }
            }
            NSLayoutConstraint.activate(toolConstraints)
            if !gridOrigins.isEmpty {
                pageStack.layoutIfNeeded()
                toolGrid.layoutIfNeeded()
                settleTools()
            }
        }
        if !keepPosition { scroll.setContentOffset(CGPoint(x:0,y:-scroll.contentInset.top),animated:false) }
    }
    private func updateSelection(animate:Bool) {
        ribbon.setValue(BotProfile.current.name,at:Page.bot.rawValue)
        ribbon.select(page.rawValue,animated:animate)
    }

    private func refreshFiles() {
        media.availableSlots = 8-files.count
        dock.setAttachments(files) { [weak self] index in
            guard let self, files.indices.contains(index) else { return }
            files.remove(at:index)
            refreshFiles()
            refreshDock()
        }
    }
    private func showEffort() {
        let panel = EffortPanel(selected:dock.effort,workMode:dock.workMode) { [weak self] value,work in
            self?.dock.workMode = work
            self?.dock.effort = value
            self?.refreshDock()
        }
        panel.show(over:self)
    }
    private func prepareDrawer() {
        view.endEditing(true)
        drawer.setThreads([])
        let request = UUID()
        drawerRequest = request
        workspace.sidebarThreads { [weak self] links,owner in
            guard let self, drawerRequest == request else { return }
            drawer.source = { try? ChatArchive(user:owner) }
            drawer.setThreads(links)
        }
    }
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        if gesture is UITapGestureRecognizer { return editingDraft }
        if expanded || (pad != nil && pad?.isCollapsed == false) { return false }
        guard let pan = gesture as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in:view)
        guard detail == nil, presentedViewController == nil, drawer.isHidden,
              children.allSatisfy({ child in
                  child === bot || child === conversation || child === projects || child === projectRoom || child === errandRoom
                      || resting.values.contains { $0 === child }
              }),
              velocity.x > abs(velocity.y) * 1.3,
              pan.location(in:view).y - pan.translation(in:view).y < footer.frame.minY else { return false }
        return activeRoom?.allowsDrawerPan(pan) ?? true
    }
    func gestureRecognizer(_ gesture:UIGestureRecognizer, shouldBeRequiredToFailBy other:UIGestureRecognizer) -> Bool {
        guard gesture.view === view, gesture is UIPanGestureRecognizer, other is UIPanGestureRecognizer,
              let table = activeRoom?.table else { return false }
        return other.view === table || other.view is TurnCell || NativeWorkspace.rests(other.view,in:table)
    }
    @objc private func revealDrawer(_ pan:UIPanGestureRecognizer) {
        if inProject {
            pages.drive(pan,in:view) { [weak self] in self?.closeLevel() }
            return
        }
        if pan.state == .began { prepareDrawer() }
        drawer.drive(pan)
    }

    private func performDockAction() {
        let text = dock.textView.text ?? ""
        guard dock.photoGuide.check(files, in: dock) else { return }
        if !files.isEmpty || !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { TouchFeedback.shared.play(.send); open(.draft(text)); return }
        if editingDraft { closeEditor(); return }
        compose()
    }
    /// Said from the computer that is being watched, with no conversation open: it begins one. What is being written here stays.
    func tell(_ text:String) async -> Bool {
        guard files.isEmpty, presentedViewController == nil, !text.isEmpty else { return false }
        open(.draft(text))
        return true
    }
    /// Someone's StarMesh card was opened from outside. It is shown, never trusted by itself.
    func meet(_ person:MeshPersonID) {
        let go = { [weak self] in self?.meshPage = .person(person); self?.open(.starmesh) }
        if presentedViewController != nil { dismiss(animated:false,completion:go) } else { go() }
    }
    /// A widget, a control or another app points here.
    func follow(_ link:DeskLink) {
        let go = { [weak self] in
            guard let self else { return }
            switch link {
            case .health: openHealth()
            case .chat: open(.newChat)
            case .voice: startVoice()
            case .crew: open(.agents)
            case .projects: if page != .projects { open(.projects) }
            case .thread(let id): open(.thread(id.uuidString))
            case .mesh(let chat): meshPage = chat.map { .talk($0) }; open(.starmesh)
            }
        }
        // A sheet that is still open would swallow the new page.
        if presentedViewController != nil, link != .health { dismiss(animated:false,completion:go) } else { go() }
    }
    /// Voice conversations belong to Dot, so the call opens there.
    func startVoice() {
        select(.bot)
        guard let bot else { return }
        Task { [weak self,weak bot] in
            await bot?.requestTask?.value
            guard let self, let bot, page == .bot, presentedViewController == nil else { return }
            bot.startConversation()
        }
    }
    private func compose(seed: String = "") {
        if page != .chat { select(.chat) }
        if dock.textView.text.isEmpty { dock.textView.text = seed }
        setEditing(true)
        dock.textView.becomeFirstResponder()
    }
    private func take(_ prompt:String) {
        compose()
        dock.place(prompt)
    }
    @objc private func closeEditor() {
        speech.stop()
        dock.textView.resignFirstResponder()
        setEditing(false)
    }
    private func setEditing(_ editing: Bool) {
        guard editingDraft != editing else { return }
        view.layoutIfNeeded()
        editingDraft = editing
        footerWidth.constant = -2 * (editing ? workspaceSpacing.composer : workspaceSpacing.dock)
        TouchFeedback.shared.play(editing ? .expand : .retract)
        dock.animateExpansion(in:view,expanding:editing) {
            self.refreshDock()
            self.updateGreeting()
        }
    }
    func refreshDock() {
        // A draft with files needs its shelf, editor and Send. The capsule has
        // room for one line only, so it opens as soon as something is attached.
        dock.update(editing:editingDraft || !files.isEmpty, recording:false)
        let followKeyboard = editingDraft || toolSearch.isFirstResponder || activeRoom?.dock.textView.isFirstResponder == true
        if followKeyboard != keyboardDock.isActive {
            if followKeyboard { restingDock.isActive = false; keyboardDock.isActive = true }
            else { keyboardDock.isActive = false; restingDock.isActive = true }
        }
        let typing = activeRoom?.dock.textView.isFirstResponder == true
        navHeight.isActive = !editingDraft && !typing && !wide && onNativeTab == nil
        ribbon.isHidden = !navHeight.isActive
        // Both Chat and Dot inherit the footer's keyboard clearance.
        let gap = navHeight.isActive ? navHeight.constant + footer.spacing : 0
        for constraint in embeddedBottom.values { constraint.constant = -gap }
        updateLead()
        modes.isHidden = !wide || page != .chat || conversation != nil || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        modes.selectedSegmentIndex = dock.workMode ? 1 : 0
        lead.accessibilityLabel = L10n.string(editingDraft || inProject ? "Back" : opensColumn ? "Show sidebar" : "Conversations", table: .common)
        let symbol = editingDraft ? "chevron.down" : inProject ? "chevron.backward" : opensColumn ? "sidebar.leading" : "line.3.horizontal"
        if var configuration = lead.configuration {
            if symbol != leadSymbol, !UIAccessibility.isReduceMotionEnabled { TideMotion.crossfade([lead]) }
            leadSymbol = symbol
            configuration.image = glyph(symbol)
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize:19,weight:.medium)
            lead.configuration = configuration
        }
    }
    @objc private func searchFocusChanged() {
        refreshDock()
    }
    func textViewDidBeginEditing(_ textView: UITextView) {
        if textView === dock.textView { setEditing(true) }
    }
    func textViewDidChange(_ textView: UITextView) {
        speech.stop()
        refreshDock()
        dock.suggest(in:nil,past:bot?.temporary == true ? nil : bot?.archive?.threads)
        updateGreeting()
    }
    private func updateGreeting() {
        let concealed = editingDraft && (!files.isEmpty || !dock.textView.text.isEmpty || traitCollection.verticalSizeClass == .compact)
        let target: CGFloat = concealed ? 0 : 1
        guard page == .chat, target != pageStack.alpha else { return }
        pageStack.accessibilityElementsHidden = concealed
        UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0 : 0.16,
                       delay:0, options:[.beginFromCurrentState,.allowUserInteraction]) { self.pageStack.alpha = target }
    }
    func textView(_ textView: UITextView, shouldChangeTextIn range:NSRange, replacementText text:String) -> Bool {
        (textView.text as NSString).length - range.length + (text as NSString).length <= 16000
    }
    func openLibrary(_ destination:WorkspaceDestination) {
        cancelLibrary()
        let column = pad?.sidebar ?? sidebar
        previousSelection = column?.selection
        column?.highlight(destination)
        libraryTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled, libraryTask != nil { finishLibraryRequest(restore:true) }
            }
            do {
                let id = try await HybridRuntime.archiveID(ChatAPI())
                let archive = try await Task.detached { try ChatArchive(user:id) }.value
                guard !Task.isCancelled, presentedViewController == nil else { return }
                let browser:CollectionBrowser
                if case .scheduled = destination { browser = ScheduledController(archive:archive) }
                else {
                    let section:LibraryController.Section
                    if case .projects = destination { section = .projects } else { section = .files }
                    let library = LibraryController(section:section,archive:archive) { [weak self] id in self?.open(.thread(id.uuidString)) }
                    library.onUnlocked = { [weak self] id in
                        self?.workspace.unlockedID = id
                        self?.open(.thread(id.uuidString))
                    }
                    browser = library
                }
                finishLibraryRequest(restore:false)
                suspendBotForDetail()
                display(browser,for:destination)
            } catch let fault as ChatFault where fault.status == 401 {
                guard !Task.isCancelled, presentedViewController == nil else { return }
                let login = SignInController()
                login.modalPresentationStyle = .fullScreen
                login.finished = { [weak self] success in if success { self?.openLibrary(destination) } }
                present(login,animated:true)
            } catch { if !Task.isCancelled { media.error(NativeWorkspace.readableError(error)) } }
        }
    }
    func open(_ destination: WorkspaceDestination) {
        speech.stop()
        cancelLibrary()
        if case .draft = destination {} else { dock.textView.resignFirstResponder() }
        switch destination {
        case .draft, .thread, .newChat:
            media.invalidatePending()
            routeToHome(destination)
            return
        default: break
        }
        guard presentedViewController == nil else { return }
        media.invalidatePending()
        switch destination {
        case .files where HybridRuntime.requiresDevice: openLibrary(destination); return
        case .projects:
            if page == .projects { if detail != nil { popDetail() } else { stepOut() } } else { activateTab(Page.projects.rawValue) }
            return
        case .scheduled: openLibrary(destination); return
        case .prompts: showPrompts { [weak self] in self?.take($0) }; return
        default: break
        }
        suspendBotForDetail()
        showDetail(destination)
    }
    private func suspendBotForDetail() {
        if page == .bot, !reloadBotOnReturn, let bot {
            bot.speech.stop()
            bot.view.endEditing(true)
            bot.suspendDraft()
            reloadBotOnReturn = true
        }
    }
    private func showDetail(_ destination:WorkspaceDestination) {
        switch destination {
        case .settings:
            // On an unfolded phone keep the whole settings stack on the
            // action rail. A sidebar launch must keep its close button too.
            fromColumn = false
            guard onNativeTab != nil, DuoActionRail.layout(in:self) != nil else {
                showSettings()
                return
            }
        case .studio: display(DotStudioController(formatsMarkdown: workspace.formatsMarkdown),for:destination); return
        case .character: display(BotProfileController(),for:destination); return
        case .starmesh:
            let room = StarMeshController(meshPage)
            meshPage = nil
            room.leave = { [weak self] in self?.popDetail() }
            display(room,for:destination)
            return
        default: break
        }
        display(workspace,for:destination)
        workspace.draftFiles = []; workspace.draftEffort = nil
        workspace.open(destination)
    }
}

extension HomeController: EffortCameraHost {
    var cameraEffort:(String,Bool) { activeRoom?.cameraEffort ?? (dock.effort,dock.workMode) }
    func setCameraEffort(_ value:String,work:Bool) {
        if let activeRoom { activeRoom.setCameraEffort(value,work:work); return }
        dock.workMode = work
        dock.effort = value
        refreshDock()
    }
}

private final class ToolGrid:UIView {
    override func layoutSubviews() {
        UIView.performWithoutAnimation {
            super.layoutSubviews()
            for tile in subviews where !tile.isHidden {
                tile.layoutIfNeeded()
            }
        }
    }
}

private final class DotWorkingBadge: UIVisualEffectView {
    private let lights = (0..<3).map { _ in UIView() }

    init() {
        super.init(effect:nil)
        backgroundColor = TideTheme.floating.color
        isHidden = true
        isUserInteractionEnabled = false
        clipsToBounds = true
        layer.cornerRadius = 8.5
        accessibilityIdentifier = "dot-working"
        isAccessibilityElement = true
        accessibilityLabel = L10n.string("accessibility.home.thinking", table: .accessibility)
        for (index,light) in lights.enumerated() {
            light.backgroundColor = .label
            light.layer.cornerRadius = 1.7
            light.frame = CGRect(x:7+CGFloat(index)*6.3,y:6.8,width:3.4,height:3.4)
            contentView.addSubview(light)
        }
    }
    required init?(coder:NSCoder) { fatalError() }
    func setWorking(_ working:Bool) {
        isHidden = !working
        for (index,light) in lights.enumerated() {
            light.layer.removeAnimation(forKey:"work")
            guard working && !UIAccessibility.isReduceMotionEnabled else { continue }
            let breathe = CAKeyframeAnimation(keyPath:"opacity")
            breathe.values = [0.3,1,0.3,0.3]
            breathe.keyTimes = [0,0.26,0.52,1]
            breathe.duration = 1.1
            breathe.timeOffset = Double(2-index)*0.15
            breathe.repeatCount = .infinity
            light.layer.add(breathe,forKey:"work")
        }
    }
}
