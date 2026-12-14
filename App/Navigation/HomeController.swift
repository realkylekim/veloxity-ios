import UIKit
import CoreImage
import AVFAudio

final class HomeController: UIViewController, UITextViewDelegate, UIGestureRecognizerDelegate {
    private enum Page: Int, CaseIterable {
        case chat, bot, tools
        var title: String { ["Chat", "Dot", "Tools"][rawValue] }
        var symbol: String { ["house", "bot", "circle.grid.2x2"][rawValue] }
    }
    var onNativeTab:((Int)->Void)? {
        didSet { if isViewLoaded { tide.neutral = neutralCanvas; refreshDock() } }
    }
    var onNativeMenu:(()->Bool)?
    weak var sidebar:PadSidebar?
    private var detail:UIViewController?
    private var usesDetail:Bool { pad != nil || onNativeTab != nil }
    private var edgeTop:NSLayoutConstraint!
    private var edgeLead:NSLayoutConstraint!
    private var edgeTrail:NSLayoutConstraint!
    private var standardActions:[NSLayoutConstraint] = []
    private var sideActions:[NSLayoutConstraint] = []
    private var sidePosition:DuoActionRail?
    private var sidePage:Page?
    private lazy var collapseDraft = GlyphButton("chevron.down","Back") { [weak self] in
        self?.closeEditor()
    }
    private var gridLead:NSLayoutConstraint!
    private var gridTrail:NSLayoutConstraint!
    private func startTemporaryChat() {
        speech.stop()
        TemporaryChat.show(in:self)
    }

    private var compactLibrary:CollectionBrowser? {
        guard let browser = detail as? CollectionBrowser, browser.sharesSearch else { return nil }
        return browser
    }
    // UIKit associates one edge with a given container. Reuse it across
    // browser visits instead of competing for the same footer interaction.
    private func trackFooter(over current:UIScrollView) {
        guard #available(iOS 26,*) else { return }
        for case let edge as UIScrollEdgeElementContainerInteraction in footer.interactions where edge.edge == .bottom {
            edge.scrollView = current
        }
    }
    private var toolContent:[UIView] { [scroll,toolsTitle,lead,tabActionButton] }
    private var toolsQuery:String?
    private func showLibrary(_ browser:CollectionBrowser) {
        tabMotion.cancel()
        let enter = tabMotion.begin(in:view, above:toolSearch, from:0, to:1)
        toolSearch.resignFirstResponder()
        toolsQuery = toolSearch.text
        detail = browser
        browser.useSearch(toolSearch, in:footer)
        addChild(browser)
        view.insertSubview(browser.view, belowSubview:footer)
        browser.view.translatesAutoresizingMaskIntoConstraints = false
        browser.view.pinEdges(to:view)
        browser.didMove(toParent:self)
        // The outgoing snapshot already contains the visible grid. Park its
        // live pixels before lending the scroll edge to the incoming table.
        toolContent.forEach { $0.alpha = 0 }
        browser.view.backgroundColor = .clear
        trackFooter(over:browser.table)
        for sibling in view.subviews where sibling !== browser.view && sibling !== footer {
            sibling.accessibilityElementsHidden = true
        }
        view.layoutIfNeeded()
        enter?([browser.view])
        UIAccessibility.post(notification:.screenChanged, argument:browser.heading)
    }

    // Keep the root editor mounted during detail navigation and resizes.
    // Containment lets UIKit forward safe areas, rotation and keyboard changes.
    private func display(_ child:UIViewController,for destination:WorkspaceDestination? = nil) {
        if !usesDetail, page == .tools, let browser = child as? CollectionBrowser {
            showLibrary(browser)
            return
        }
        guard usesDetail else { present(child,animated:true); return }
        cancelLibrary()
        tabMotion.cancel()
        // Composite the entire detail column in one transaction. Fading only
        // the new child would expose the parked root between two details.
        TideMotion.crossfade([view])
        closeDetail(restore:false)
        detail = child
        addChild(child)
        view.install(child.view)
        child.view.pinEdges(to:view)
        child.didMove(toParent:self)
        for sibling in view.subviews where sibling !== child.view { sibling.accessibilityElementsHidden = true }
        if let room = child as? NativeWorkspace {
            room.sidebarVisible = expanded
            room.onClose = { [weak self] in self?.closeDetail() }
            room.onDestination = { [weak self] in self?.open($0) }
        }
        if let destination { (pad?.sidebar ?? sidebar)?.highlight(destination) }
        else { (pad?.sidebar ?? sidebar)?.highlight(Page.tools.title) }
        updateTabAction(animated:false)
        UIAccessibility.post(notification:.screenChanged,argument:nil)
    }
    func closeDetail(restore:Bool = true) {
        if restore { cancelLibrary() }
        guard let child = detail else { return }
        let browser = compactLibrary
        let exit = restore && browser != nil ? tabMotion.begin(in:view,above:toolSearch,from:1,to:0) : nil
        if let browser {
            if restore { TideMotion.crossfade([toolSearch]) }
            browser.releaseSearch()
            trackFooter(over:scroll)
            toolContent.forEach { $0.alpha = 1 }
            toolSearch.text = toolsQuery
            toolsQuery = nil
            toolSearch.attributedPlaceholder = NSAttributedString(string:L10n.string("Search tools", table: .common),attributes:[.foregroundColor:TideTheme.secondary.color])
        }
        detail = nil
        child.view.endEditing(true)
        if let room = child as? NativeWorkspace {
            room.finishSession()
            room.onClose = nil
            room.onDestination = nil
        }
        child.willMove(toParent:nil)
        child.view.removeFromSuperview()
        child.removeFromParent()
        for sibling in view.subviews { sibling.accessibilityElementsHidden = false }
        if restore {
            (pad?.sidebar ?? sidebar)?.highlight(page.title)
            if expanded { refreshSidebar() }
            if page == .bot && reloadBotOnReturn { bot?.resumeBot(); reloadBotOnReturn = false }
            if browser != nil { exit?(toolContent) }
            else { TideMotion.crossfade([scroll,footer]) }
            updateTabAction(animated:false)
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
        if next == page { closeDetail(); return }
        closeDetail(restore:false)
        select(next)
    }
    private var expanded = false
    private let modes = GlassModeControl(identifierPrefix:"workspace.mode")
    private var pad:PadWorkspace? { splitViewController as? PadWorkspace }

    func layoutColumns(expanded:Bool) {
        guard self.expanded != expanded else { return }
        self.expanded = expanded
        (detail as? NativeWorkspace)?.sidebarVisible = expanded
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
    private func refreshSidebar() {
        guard let sidebar = pad?.sidebar ?? sidebar else { return }
        workspace.sidebarThreads { [weak sidebar] links,_ in sidebar?.threads = links }
    }
    func receive(_ action:PadSidebar.Action) {
        guard presentedViewController == nil else { return }
        switch action {
        case .dot: activateTab(Page.bot.rawValue)
        case .tools: activateTab(Page.tools.rawValue)
        case .compose:
            activateTab(Page.chat.rawValue)
            clearConversation()
            compose()
        case .show(let destination):
            exitTemporary()
            open(destination)
        }
    }
    @objc private func openInvitation() {
        if AppDelegate.pendingDot,viewIfLoaded?.window != nil,presentedViewController == nil {
            AppDelegate.pendingDot = false
            if HybridRuntime.requiresDevice,!CustomProvider.active,page != .bot { select(.bot,animate:false) }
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

    private func toggleSidebar() {
        if onNativeMenu?() == true { return }
        if let pad, !pad.isCollapsed {
            if expanded { pad.hide(.primary) } else { pad.show(.primary) }
        } else {
            prepareDrawer()
            drawer.finish(true)
        }
    }
    private var reloadBotOnReturn = false
    private var bot: NativeWorkspace?
    private var conversation:NativeWorkspace?
    private var activeRoom:NativeWorkspace? { page == .chat ? conversation : page == .bot ? bot : nil }
    private var embeddedBottom:[ObjectIdentifier:NSLayoutConstraint] = [:]
    private let workBadge = DotWorkingBadge()
    var dotWorking:((Bool)->Void)?

    private func mount(_ child:NativeWorkspace) {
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
        for control in [lead,tabActionButton,footer,drawer].compactMap({$0}) { view.bringSubviewToFront(control) }
    }

    func coverChrome(for room:NativeWorkspace,visible:Bool) {
        guard room === activeRoom else { return }
        if visible { view.bringSubviewToFront(room.view) }
        else { view.insertSubview(room.view,belowSubview:lead) }
        [lead,tabActionButton,footer].forEach { $0?.accessibilityElementsHidden = visible }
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
        if let shown = presentedViewController, shown === workspace || shown is CollectionBrowser {
            if shown === workspace { workspace.finishSession() }
            shown.dismiss(animated:true,completion:route)
        } else if presentedViewController == nil { route() }
    }
    private var searchHeight:NSLayoutConstraint!
    private lazy var promptHeight = dock.heightAnchor.constraint(greaterThanOrEqualToConstant:TideTheme.inputHeight)
    private let tide = TideView()
    private var neutralCanvas:Bool { usesDetail || page == .bot || activeRoom != nil }
    private let scroll = ToolViewport()
    private let content = UIView()
    private let pageStack = UIStackView()
    private let suggestions = UIStackView()
    private var restingDock:NSLayoutConstraint!
    private var keyboardDock:NSLayoutConstraint!
    private var minimumContent:NSLayoutConstraint!
    private var fittedContent:NSLayoutConstraint!
    private let toolsTitle = label("Tools",.list)
    private func addSuggestions() {
        suggestions.axis = .vertical
        suggestions.alignment = .fill
        suggestions.spacing = 2
        suggestions.isHidden = true
        for (symbol,title,seed) in [
            ("square.and.pencil","Write or edit","Help me write "),
            ("lightbulb","Think through an idea","Help me think through this idea: "),
            ("checklist","Turn notes into a plan","Make a plan from these notes: ")
        ] {
            let control = PressFeedbackButton(type:.custom)
            var style = UIButton.Configuration.plain()
            style.title = L10n.string(title, table: .common)
            style.image = StarterGlyph.image(symbol)
            style.imagePadding = 14
            style.contentInsets = .init(top:8,leading:12,bottom:8,trailing:12)
            control.contentHorizontalAlignment = .leading
            style.baseForegroundColor = TideTheme.reply.color
            style.titleAlignment = .leading
            control.configuration = style
            control.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
            control.addAction(UIAction { [weak self] _ in self?.compose(seed:L10n.string(seed, table: .common)) },for:.touchUpInside)
            suggestions.addArrangedSubview(control)
        }
        footer.addArrangedSubview(suggestions)
        suggestions.widthAnchor.constraint(equalTo:footer.widthAnchor).isActive = true
    }
    private func updateStarterVisibility() {
        let show = expanded && page == .chat && conversation == nil && !editingDraft && dock.textView.text.isEmpty &&
          !traitCollection.preferredContentSizeCategory.isAccessibilityCategory &&
          view.bounds.height > suggestions.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height + 260
        if suggestions.isHidden == show { suggestions.isHidden = !show }
        if page == .chat { pageStack.isHidden = show }
    }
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
    private let footer = UIStackView()
    private let tabs = UIStackView()
    private let selection = UIVisualEffectView()
    private let lensMask = CAGradientLayer()
    private let rimMask = CAGradientLayer()
    private let opticalOverlay = UIView()
    private let rim = LensBand()
    private let rimGlyphs = UIStackView()
    private let dock = GlassInput()
    private var tabActionButton: GlyphButton!
    private let actionSymbol = UIImageView()
    private enum TabAction { case settings, voice, temporary, conversation }
    private var activeAction: TabAction?


    private func updateTabAction(animated: Bool) {
        let hideAction = page == .tools || detail != nil
        tabActionButton.isHidden = hideAction
        tabActionButton.accessibilityElementsHidden = hideAction
        guard !hideAction else { return }
        let next: TabAction = page == .bot ? .voice : (conversation == nil ? .temporary : .conversation)
        tabActionButton.isEnabled = next != .voice || bot?.canTalk == true
        guard next != activeAction else { return }
        tabActionButton.menu = next == .conversation ? conversation?.conversationMenu() : nil
        tabActionButton.showsMenuAsPrimaryAction = next == .conversation
        let previous = activeAction
        activeAction = next
        let settings = UIImage(systemName:"slider.horizontal.3",withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.regular))
        let temporary = next == .temporary
        tabActionButton.accessibilityLabel = L10n.string(temporary ? "Temporary chat" : next == .voice ? "Voice conversation" : next == .conversation ? "Conversation" : "Settings", table: .common)
        tabActionButton.accessibilityIdentifier = temporary ? "temporary-chat" : nil
        let image = temporary ? TemporaryChat.symbol : next == .voice
            ? UIImage(systemName:"phone",withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.regular)) : next == .conversation ? glyph("more") : settings
        if animated, let image, !UIAccessibility.isReduceMotionEnabled {
            if !temporary && previous != .temporary {
                actionSymbol.setSymbolImage(image,contentTransition:.replace)
            } else {
                // The dotted conversation glyph is custom artwork, not an SF Symbol.
                UIView.transition(with:actionSymbol,duration:0.18,options:[.transitionCrossDissolve,.beginFromCurrentState,.allowUserInteraction]) {
                    self.actionSymbol.image = image
                }
            }
        } else { actionSymbol.image = image }
    }

    private var footerWidth: NSLayoutConstraint!
    private var navHeight: NSLayoutConstraint!
    private let toolSearch = UISearchTextField()
    private let drawer = NavigationDrawer()
    private var drawerRequest = UUID()
    private let media = MediaSelection()
    private var files: [DraftFile] = []
    private let lensGlyphs = UIStackView()
    private let speech = VoiceDraft()
    private var lead: GlyphButton!
    private var topAlignment: NSLayoutConstraint!
    private var centerAlignment: NSLayoutConstraint!
    private var editingDraft = false
    private let tabMotion = TabMotion()
    private weak var departingDot:UIView?

    private func liftIdentity(_ identity:UIView) {
        guard identity.window != nil, let copy = identity.snapshotView(afterScreenUpdates:false) else { return }
        let layer = identity.layer.presentation() ?? identity.layer
        copy.isUserInteractionEnabled = false
        copy.accessibilityElementsHidden = true
        copy.bounds = identity.bounds
        copy.center = identity.convert(CGPoint(x:identity.bounds.midX,y:identity.bounds.midY),to:view)
        copy.transform = layer.affineTransform()
        copy.alpha = CGFloat(layer.opacity)
        identity.layer.removeAnimation(forKey:"dot.enter")
        view.addSubview(copy)
        departingDot = copy
        UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0.12 : 0.21,delay:0,
                       options:[.curveEaseIn,.allowUserInteraction]) {
            copy.alpha = 0
            if !UIAccessibility.isReduceMotionEnabled {
                copy.transform = CGAffineTransform(translationX:0,y:-21).scaledBy(x:0.74,y:0.74)
            }
        } completion: { _ in copy.removeFromSuperview() }
    }

    private func landIdentity(_ identity:UIView) {
        let prior = departingDot?.layer.presentation()
        let start = prior?.affineTransform() ?? CGAffineTransform(translationX:0,y:-21).scaledBy(x:0.74,y:0.74)
        let reveal = CABasicAnimation(keyPath:"opacity")
        reveal.fromValue = prior?.opacity ?? 0
        reveal.toValue = 1
        reveal.duration = 0.16
        identity.layer.add(reveal,forKey:"dot.opacity")
        departingDot?.removeFromSuperview()
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let settle = CASpringAnimation(keyPath:"transform")
        settle.mass = 1
        settle.stiffness = 310
        settle.damping = 27
        settle.fromValue = CATransform3DMakeAffineTransform(start)
        settle.toValue = CATransform3DIdentity
        settle.duration = settle.settlingDuration
        identity.layer.add(settle,forKey:"dot.enter")
    }
    private var page = Page.chat
    private var speechPrefix = ""
    private var tabButtons: [UIButton] = []
    private var selectionAnimator: UIViewPropertyAnimator?
    private var closestTab = 0
    private var lensOffset: CGFloat = 0
    private var lensStartOffset: CGFloat = 0
    private var lensTargetOffset: CGFloat = 0
    private var dragAnchor:CGFloat = 0
    private var previousSample:(time:CFTimeInterval,speed:CGFloat)?
    private var releaseSpeed:CGFloat = 0
    private var lastSelectionWidth: CGFloat = 0
    private let attachmentCache = DraftMediaCache()
    private lazy var workspace: NativeWorkspace = {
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
            dock.textView.text = ""; files = []; refreshFiles(); refreshDock()
        }
        controller.onTab = { [weak self] name in if let page = Page.allCases.first(where:{$0.title == name}) { self?.select(page) } }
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
    func textViewDidChangeSelection(_ textView:UITextView) { dock.refreshCommands(); dock.suggest(in:nil) }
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
        bot?.suspendDraft()
        bot?.open(.workspace)
        refreshSidebar()
        if !drawer.isHidden { prepareDrawer() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self,selector:#selector(openInvitation),name:AppDelegate.openInvitation,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(intelligenceChanged),name:IntelligencePolicy.changed,object:nil)
        tide.neutral = neutralCanvas
        view.install(tide)
        tide.pinEdges(to: view)
        lead = GlyphButton("line.3.horizontal", "Conversations") { [weak self] in
            guard let self else { return }
            if self.editingDraft { self.closeEditor() } else { self.toggleSidebar() }
        }
        let options = GlyphButton("slider.horizontal.3", "Settings") { [weak self] in
            guard let self else { return }
            if page == .bot { bot?.startConversation() }
            else if page == .chat { if conversation == nil { startTemporaryChat() } }
            else { open(.settings) }
        }
        options.configuration?.image = nil
        options.setImage(nil,for:.normal)
        actionSymbol.contentMode = .center
        actionSymbol.tintColor = TideTheme.ink.color
        actionSymbol.isUserInteractionEnabled = false
        options.install(actionSymbol)
        actionSymbol.pinEdges(to:options)
        view.install(lead)
        tabActionButton = options
        view.install(options)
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
        toolsTitle.font = .preferredFont(forTextStyle:.headline)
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
        footer.spacing = 14
        let dismissKeyboard = UITapGestureRecognizer(target:self,action:#selector(closeEditor))
        dismissKeyboard.delegate = self
        scroll.addGestureRecognizer(dismissKeyboard)
        dock.accessibilityIdentifier = "homeComposer"
        addSuggestions()
        scroll.tideEdges(top:[lead,options,toolsTitle,modes],bottom:[footer])
        footer.addArrangedSubview(dock)
        footer.addArrangedSubview(toolSearch)
        toolSearch.accessibilityIdentifier = "toolSearch"
        styleSearch(toolSearch)
        toolSearch.attributedPlaceholder = NSAttributedString(string:L10n.string("Search tools", table: .common),attributes:[.foregroundColor:TideTheme.secondary.color])
        let lineHeight = GlassInput.compactHeight(for:traitCollection)
        promptHeight.constant = lineHeight
        promptHeight.priority = .init(999)
        promptHeight.isActive = true
        searchHeight = toolSearch.heightAnchor.constraint(equalToConstant:lineHeight)
        toolSearch.widthAnchor.constraint(equalTo:footer.widthAnchor).isActive = true
        toolSearch.addTarget(self,action:#selector(filterTools),for:.editingChanged)
        toolSearch.addTarget(self,action:#selector(searchFocusChanged),for:[.editingDidBegin,.editingDidEnd])
        let nav = UIView()
        nav.backgroundColor = .clear
        nav.layer.cornerRadius = TideTheme.hit / 2
        footer.addArrangedSubview(nav)
        nav.install(selection)
        nav.install(tabs)
        tabs.pinEdges(to:nav)
        tabs.distribution = .fillEqually
        let scrub = UIPanGestureRecognizer(target:self,action:#selector(scrubTabs(_:)))
        scrub.maximumNumberOfTouches = 1
        scrub.delegate = self
        tabs.addGestureRecognizer(scrub)
        selection.clipsToBounds = true
        selection.layer.cornerCurve = .continuous
        updateTabMaterial()
        NotificationCenter.default.addObserver(self, selector:#selector(updateTabMaterial), name:UIAccessibility.reduceTransparencyStatusDidChangeNotification, object:nil)
        selection.layer.cornerRadius = TideTheme.hit / 2
        selection.isUserInteractionEnabled = false
        selection.isAccessibilityElement = false
        for destination in Page.allCases {
            let button = UIButton(type:.system)
            button.setImage(glyph(destination.symbol, withConfiguration:UIImage.SymbolConfiguration(pointSize:18, weight:.medium)), for:.normal)
            button.accessibilityLabel = L10n.string(destination.title, table: .common)
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                if page == destination {
                    if compactLibrary != nil { closeDetail() }
                    return
                }
                select(destination)
            },for:.touchUpInside)
            tabs.addArrangedSubview(button)
            tabButtons.append(button)
        }
        nav.bringSubviewToFront(selection)
        lensMask.colors = [UIColor.clear.cgColor,UIColor.black.cgColor,UIColor.black.cgColor,UIColor.clear.cgColor]
        lensMask.locations = [0,0.17,0.83,1]
        lensMask.startPoint = CGPoint(x:0,y:0.5); lensMask.endPoint = CGPoint(x:1,y:0.5)
        opticalOverlay.isUserInteractionEnabled = false; opticalOverlay.accessibilityElementsHidden = true
        opticalOverlay.clipsToBounds = true; opticalOverlay.layer.cornerRadius = TideTheme.hit/2
        nav.install(opticalOverlay)
        NSLayoutConstraint.activate([opticalOverlay.leadingAnchor.constraint(equalTo:nav.leadingAnchor),opticalOverlay.topAnchor.constraint(equalTo:nav.topAnchor),
            opticalOverlay.widthAnchor.constraint(equalTo:selection.widthAnchor),opticalOverlay.heightAnchor.constraint(equalTo:selection.heightAnchor)])
        let core = LensBand()
        opticalOverlay.install(core); core.pinEdges(to:opticalOverlay)
        core.layer.mask = lensMask
        opticalOverlay.install(rim); rim.pinEdges(to:opticalOverlay)
        rimMask.colors = [UIColor.clear.cgColor,UIColor.black.cgColor,UIColor.clear.cgColor,UIColor.clear.cgColor,UIColor.black.cgColor,UIColor.clear.cgColor]
        rimMask.locations = [0,0.10,0.31,0.69,0.90,1]
        rimMask.startPoint = lensMask.startPoint; rimMask.endPoint = lensMask.endPoint; rim.layer.mask = rimMask
        rim.install(rimGlyphs); rimGlyphs.distribution = .fillEqually
        nav.install(workBadge)
        let dot = tabButtons[Page.bot.rawValue]
        NSLayoutConstraint.activate([
            workBadge.centerXAnchor.constraint(equalTo:dot.centerXAnchor,constant:12),
            workBadge.centerYAnchor.constraint(equalTo:dot.centerYAnchor,constant:-14),
            workBadge.widthAnchor.constraint(equalToConstant:30),
            workBadge.heightAnchor.constraint(equalToConstant:17)
        ])
        let renderer = CIContext(options:[.cacheIntermediates:false])
        for page in Page.allCases {
            let base = glyph(page.symbol+".fill")
            let icon = UIImageView(); icon.contentMode = .center; icon.tintColor = TideTheme.ink.color
            if let base {
                let bitmap = UIGraphicsImageRenderer(size:CGSize(width:34,height:34)).image { _ in base.draw(in:CGRect(x:4,y:4,width:26,height:26)) }
                if let input = CIImage(image:bitmap), let cg = renderer.createCGImage(input.applyingGaussianBlur(sigma:2.2*bitmap.scale),from:input.extent) {
                    icon.image = UIImage(cgImage:cg,scale:bitmap.scale,orientation:.up).withRenderingMode(.alwaysTemplate)
                }
            }
            rimGlyphs.addArrangedSubview(icon)
        }
        NSLayoutConstraint.activate([rimGlyphs.leadingAnchor.constraint(equalTo:rim.leadingAnchor),rimGlyphs.topAnchor.constraint(equalTo:rim.topAnchor),
            rimGlyphs.widthAnchor.constraint(equalTo:tabs.widthAnchor),rimGlyphs.heightAnchor.constraint(equalTo:tabs.heightAnchor)])
        core.install(lensGlyphs)
        lensGlyphs.distribution = .fillEqually
        lensGlyphs.isUserInteractionEnabled = false
        lensGlyphs.accessibilityElementsHidden = true
        for destination in Page.allCases {
            let icon = UIImageView(image:glyph(destination.symbol + ".fill",withConfiguration:UIImage.SymbolConfiguration(pointSize:22,weight:.semibold)))
            icon.contentMode = .center; icon.tintColor = TideTheme.ink.color
            lensGlyphs.addArrangedSubview(icon)
        }
        NSLayoutConstraint.activate([lensGlyphs.widthAnchor.constraint(equalTo:tabs.widthAnchor),lensGlyphs.heightAnchor.constraint(equalTo:tabs.heightAnchor),
            lensGlyphs.topAnchor.constraint(equalTo:core.topAnchor),lensGlyphs.leadingAnchor.constraint(equalTo:core.leadingAnchor)])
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
            nav.widthAnchor.constraint(equalToConstant:TideTheme.tabWidth),
            selection.widthAnchor.constraint(equalTo:nav.widthAnchor, multiplier:1/3),
            selection.leadingAnchor.constraint(equalTo:nav.leadingAnchor), selection.topAnchor.constraint(equalTo:nav.topAnchor),
            selection.heightAnchor.constraint(equalTo:nav.heightAnchor)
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
            if self.editingDraft { self.showEffort() } else { self.compose() }
        }
        dock.perform = { [weak self] in self?.performDockAction() }
        media.host = self
        media.receive = { [weak self] file in
            guard let self else { return }
            guard file.bytes.count <= 8*1024*1024, files.count < 8 else { media.error("Up to 8 files, 8 MB each"); return }
            files.append(file); refreshFiles(); refreshDock()
        }
        dock.mic.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            speechPrefix = dock.textView.text.isEmpty ? "" : dock.textView.text + " "
            Task { await self.speech.start() }
        }, for:.touchUpInside)
        view.install(drawer); drawer.pinEdges(to:view)
        drawer.host = self
        drawer.choose = { [weak self] id in
            guard let self else { return }
            if let tab = Page.allCases.first(where:{$0.title == id}) { select(tab); return }
            switch id {
            case "settings": open(.settings)
            case "new": clearConversation(); compose()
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
        reveal.delegate = self
        view.addGestureRecognizer(reveal)
        scroll.panGestureRecognizer.require(toFail:reveal)
        dock.onPlugin = { [weak self] _ in self?.refreshDock() }
        dock.onBrowseFiles = { [weak self] in self?.media.documents() }
        dock.add.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            media.showMenu(over:self, anchor:dock.add,includePlugins:!speech.active) { [weak self] in
                self?.compose()
                self?.dock.beginPluginSearch()
            }
        },for:.touchUpInside)
        speech.onText = { [weak self] phrase in
            guard let self else { return }
            var value = self.speechPrefix + phrase
            while value.utf16.count > 16000 { value.removeLast() }
            self.dock.textView.text = value
            self.refreshDock()
            self.updateGreeting()
        }
        speech.onState = { [weak self] _ in self?.refreshDock() }
        speech.onError = { [weak self] message in self?.media.error(message) }
        NotificationCenter.default.addObserver(self, selector:#selector(stopVoice), name:UIApplication.didEnterBackgroundNotification, object:nil)
        NotificationCenter.default.addObserver(self, selector:#selector(stopVoice), name:AVAudioSession.interruptionNotification, object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(updateProfile),name:.botProfileDidChange,object:nil)
        select(.chat, animate:false)
    }

    @objc private func updateTabMaterial() {
        if UIAccessibility.isReduceTransparencyEnabled {
            selection.effect = nil
            selection.backgroundColor = TideTheme.button.color
        } else {
            selection.backgroundColor = .clear
            if #available(iOS 26, *) {
                let glass = UIGlassEffect(style:.regular)
                glass.isInteractive = true
                selection.effect = glass
            } else { selection.effect = UIBlurEffect(style:.systemMaterial) }
        }
    }

    @objc private func stopVoice() { tabMotion.cancel(); speech.stop(); bot?.speech.stop(); conversation?.speech.stop(); workspace.speech.stop() }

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
        if let rail {
            NSLayoutConstraint.deactivate(standardActions)
            // With little vertical room, keep the keyboard dismissal on the
            // tab axis and move Temporary Chat into the header.
            if page == .chat && !railFitsChat {
                sideActions = standardActions
            } else {
                sideActions = rail.constraints(in:view,first:tabActionButton,second:nil)
            }
            if collapseDraft.superview == nil {
                // A fold can restore this strip while a detail is on screen.
                // Keep it beneath that detail, just like the other home actions.
                collapseDraft.translatesAutoresizingMaskIntoConstraints = false
                view.insertSubview(collapseDraft,belowSubview:tabActionButton)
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
        updateTabAction(animated:false)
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
        if sidePosition != nil { collapseDraft.isHidden = !lower }
        lead.isHidden = lower || (expanded && !editingDraft)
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
        let headerActions = railFitsChat && lead.isHidden ? 0 : TideTheme.hit + 8
        let fitsModes = width >= 158 + 2 * (spacing.controls + headerActions)
        modes.isHidden = !expanded || page != .chat || conversation != nil || !fitsModes || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        gridLead.constant = spacing.grid
        gridTrail.constant = -spacing.grid
        let restOffset: CGFloat = spacing.bottom > 0 ? -spacing.bottom : (view.safeAreaInsets.bottom >= 24 ? 10 : -4)
        restingDock.constant = restOffset
        keyboardDock.constant = -max(8,spacing.bottom)
        footerWidth.constant = -2 * (editingDraft ? spacing.composer : spacing.grid)
        updateStarterVisibility()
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
        compactLibrary?.updateTableInsets()
        if tabs.bounds.width != lastSelectionWidth {
            lastSelectionWidth = tabs.bounds.width
            updateSelection(animate:false)
        }
    }

    private func select(_ next: Page, animate: Bool = true, onSettle: (() -> Void)? = nil) {
        let enteringDot = page != .bot && next == .bot
        let input:UIView = activeRoom?.dock ?? (page == .tools ? toolSearch : dock)
        let transition = animate ? tabMotion.begin(in:view,above:input,below:page == .bot ? bot?.header : lead,rail:sidePosition,from:page.rawValue,to:next.rawValue) : nil
        if transition != nil, page == .bot, next != .bot, let bot { liftIdentity(bot.dotTabIdentity) }
        if compactLibrary != nil { closeDetail(restore:false) }
        if !animate { tabMotion.cancel(); departingDot?.removeFromSuperview() }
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
        toolSearch.resignFirstResponder()
        toolSearch.text = nil
        dock.textView.resignFirstResponder()
        editingDraft = false
        footerWidth.constant = -2 * workspaceSpacing.grid
        scroll.isHidden = true
        page = next
        view.setNeedsLayout()
        toolsTitle.isHidden = next != .tools
        pageStack.isHidden = false
        (pad?.sidebar ?? sidebar)?.highlight(next.title)
        onNativeTab?(next.rawValue)
        modes.isHidden = !expanded || next != .chat || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        pageStack.alpha = 1
        pageStack.accessibilityElementsHidden = false
        // An inactive transcript must not pin the next editor to its keyboard
        // guide while UIKit is still dismissing the previous tab's keyboard.
        searchHeight.isActive = next == .tools
        toolSearch.isHidden = next != .tools
        dock.isHidden = next != .chat || conversation != nil
        if transition != nil { TideMotion.crossfade([tide]) }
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
            let greeting = label(greetingKey, .aside)
            greeting.font = .preferredFont(forTextStyle:.title3)
            greeting.textAlignment = .center
            let prompt = label("What’s on your mind?", .aside, color:TideTheme.reply)
            prompt.font = greeting.font
            prompt.textAlignment = .center
            prompt.accessibilityTraits.insert(.header)
            pageStack.addArrangedSubview(greeting)
            pageStack.addArrangedSubview(prompt)
            pageStack.setCustomSpacing(4, after:greeting)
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
                view.bringSubviewToFront(tabActionButton)
                view.bringSubviewToFront(footer); view.bringSubviewToFront(drawer)
                bot.view.isHidden = false
                bot.resumeBot()
            }
        case .tools:
            // Reuse configured controls. Rebuilding the grid on each scrub
            // blocks the first frame of the selection animation.
            if tools.isEmpty {
                addTools([(.files,"Files",.files),(.agents,"Subagents",.agents),(.studio,"Dot Studio",.studio)])
                addTools([(.health,"Health",nil),(.history,"Conversations",.history)])
                addTools([(.plugins,"Plugins",.plugins),(.settings,"Settings",.settings)])
                addTools([(.projects,"Projects",.projects)])
                addTools([(.scheduled,"Scheduled",.scheduled),(.character,"Customize Dot",.character)])
                addTools([(.skills,"Skills",.settingsPanel("Skills")),(.vault,"Vault",.settingsPanel("Vault"))])
            }
            filterTools()
        }
        scroll.isHidden = next == .bot || (next == .chat && conversation != nil)
        updateTabAction(animated:transition != nil)
        updateSelection(animate:animate,onSettle:onSettle)
        refreshDock()
        scroll.setContentOffset(CGPoint(x:0,y:-scroll.contentInset.top), animated:false)
        if let transition {
            // Only the page moves. Keep the field registered with the tabs,
            // revealing the new editor at its final position.
            if let activeRoom {
                transition(activeRoom.tabContents)
            } else { transition([scroll,suggestions]) }
            // Never translate a glass button with the page behind it.
            if enteringDot, let bot { landIdentity(bot.dotTabIdentity) }
            for item in [toolsTitle, modes] where !item.isHidden {
                let appear = CABasicAnimation(keyPath:"opacity")
                appear.fromValue = 0
                appear.toValue = 1
                appear.duration = 0.18
                item.layer.add(appear, forKey:"tab.chrome")
            }
            let field:UIView = activeRoom?.dock ?? (next == .tools ? toolSearch : dock)
            let reveal = CABasicAnimation(keyPath:"opacity")
            reveal.fromValue = 0.55
            reveal.toValue = 1
            reveal.duration = TideTheme.reducedTransition
            field.layer.add(reveal,forKey:"input.change")
        }
    }

    func openHealth() {
        guard presentedViewController == nil, !(detail is HealthController) else { return }
        view.endEditing(true)
        stopVoice()
        cancelLibrary()
        exitTemporary()
        suspendBotForDetail()
        let health = HealthController()
        health.modalPresentationStyle = .fullScreen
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
            title.font = UIFontMetrics(forTextStyle:.body).scaledFont(for:.systemFont(ofSize:17,weight:.medium))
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
        guard compactLibrary == nil else { return }
        reflowTools(keepPosition:false)
    }
    private func reflowTools(keepPosition:Bool) {
        guard page == .tools else { return }
        // Split view animates our host. Its implicit position animation must
        // not also carry individual tiles across other rows.
        UIView.performWithoutAnimation { configureGrid(keepPosition:keepPosition) }
    }

    private func configureGrid(keepPosition:Bool) {
        let query = ((compactLibrary == nil ? toolSearch.text : toolsQuery) ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        let inSidebar:Set<String> = ["Scheduled","Projects","Conversations","Settings"]
        let matches = tools.filter {
            if !query.isEmpty { return ($0.accessibilityLabel ?? "").localizedStandardContains(query) }
            return !expanded || !inSidebar.contains($0.accessibilityIdentifier ?? "")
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
    private func nearestTab(to x:CGFloat) -> Int {
        tabButtons.indices.min { abs(tabButtons[$0].center.x-x) < abs(tabButtons[$1].center.x-x) } ?? page.rawValue
    }

    @objc private func scrubTabs(_ pan:UIPanGestureRecognizer) {
        guard let first = tabButtons.first, first.bounds.width > 0 else { return }
        let width = first.bounds.width
        let speed = pan.velocity(in:tabs).x
        let translation = pan.translation(in:tabs).x
        if pan.state == .began {
            stopLens()
            closestTab = page.rawValue
            // Preserve a grab away from the centre of the moving lens.
            let start = pan.location(in:tabs).x - translation
            let center = first.center.x + selection.transform.tx
            dragAnchor = abs(start-center) <= width/2 ? center-start : 0
            previousSample = nil
        }
        let x = min(max(pan.location(in:tabs).x + dragAnchor,width/2),tabs.bounds.width-width/2)
        let now = CACurrentMediaTime()
        previousSample = (now,speed)
        switch pan.state {
        case .began, .changed:
            let nearest = nearestTab(to:x)
            if nearest != closestTab && abs(x-tabButtons[closestTab].center.x) > width*0.55 {
                closestTab = nearest
            }
            moveLens(to:x-first.center.x)
        case .ended:
            let momentum = max(-width*0.3,min(width*0.3,speed*0.045))
            let next = Page.allCases[nearestTab(to:x+momentum)]
            releaseSpeed = speed
            if page == next { updateSelection(animate:true) }
            else { select(next) }
        case .cancelled, .failed:
            releaseSpeed = 0
            updateSelection(animate:true)
        default: break
        }
    }

    // The glass and mask move together. The enlarged glyphs stay registered
    // with the base icons throughout a tap, a drag and its settling spring.
    private func moveLens(to offset:CGFloat) {
        lensOffset = offset
        let t = CGAffineTransform(translationX:offset,y:0)
        selection.transform = t
        opticalOverlay.transform = t
        lensGlyphs.transform = t.inverted()
        rimGlyphs.transform = t.inverted()
    }
    private func stopLens() {
        guard let animator = selectionAnimator else { return }
        let lo = min(lensStartOffset, lensTargetOffset)
        let hi = max(lensStartOffset, lensTargetOffset)
        let interpolated = lensStartOffset + (lensTargetOffset - lensStartOffset) * animator.fractionComplete
        let rawTx = animator.fractionComplete > 0.001 ? selection.layer.presentation()?.affineTransform().tx : nil
        let visible = rawTx.map { min(hi, max(lo, $0)) } ?? interpolated
        animator.stopAnimation(true)
        selectionAnimator = nil
        moveLens(to:visible)
    }
    private func updateSelection(animate:Bool,onSettle:(() -> Void)? = nil) {
        stopLens()
        let speed = releaseSpeed
        releaseSpeed = 0
        let dot = DotMark.image
        for (index,button) in tabButtons.enumerated() {
            if index == Page.bot.rawValue {
                button.setImage(dot,for:.normal)
                button.accessibilityValue = BotProfile.current.name
                (lensGlyphs.arrangedSubviews[index] as? UIImageView)?.image = dot
                (rimGlyphs.arrangedSubviews[index] as? UIImageView)?.image = dot
            }
            button.tintColor = TideTheme.glyph.color
            if index == page.rawValue { button.accessibilityTraits.insert(.selected) }
            else { button.accessibilityTraits.remove(.selected) }
        }
        let target = tabButtons[page.rawValue].center.x - tabButtons[0].center.x
        let delta = target - lensOffset
        guard animate, abs(delta) > 0.5, !UIAccessibility.isReduceMotionEnabled,
              tabs.superview?.isHidden == false else { moveLens(to:target); onSettle?(); return }
        lensStartOffset = lensOffset
        lensTargetOffset = target
        let velocity = min(8,max(0,speed/delta))
        let timing = UISpringTimingParameters(dampingRatio:0.93,initialVelocity:CGVector(dx:velocity,dy:0))
        let animator = UIViewPropertyAnimator(duration:TideTheme.lensSettle,timingParameters:timing)
        animator.addAnimations { [weak self] in self?.moveLens(to:target) }
        animator.addCompletion { [weak self, weak animator] position in
            guard let self, let animator, selectionAnimator === animator else { return }
            selectionAnimator = nil
            if position == .end { onSettle?() }
        }
        selectionAnimator = animator
        animator.startAnimation()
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
        if let pan = gesture as? UIPanGestureRecognizer, pan.view === tabs {
            let velocity = pan.velocity(in:tabs)
            return abs(velocity.x) > abs(velocity.y)
        }
        if gesture is UITapGestureRecognizer { return editingDraft }
        if expanded || (pad != nil && pad?.isCollapsed == false) { return false }
        guard let pan = gesture as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in:view)
        guard detail == nil, conversation == nil, presentedViewController == nil,
              !children.contains(where: { $0 !== bot || !$0.children.isEmpty }) else { return false }
        if page == .bot, let bot, pan.location(in:view).x - pan.translation(in:view).x > 26,
           bot.table.indexPathForRow(at:pan.location(in:bot.table)) != nil { return false }
        return drawer.isHidden && velocity.x > abs(velocity.y) * 1.3 &&
            pan.location(in:view).y < footer.frame.minY
    }
    @objc private func revealDrawer(_ pan:UIPanGestureRecognizer) {
        if pan.state == .began { prepareDrawer() }
        drawer.drive(pan)
    }

    private func performDockAction() {
        if speech.active { speech.stop(); return }
        let text = dock.textView.text ?? ""
        if !files.isEmpty || !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { TouchFeedback.shared.play(.send); open(.draft(text)); return }
        if editingDraft { closeEditor(); return }
        compose()
        speechPrefix = text.isEmpty ? "" : text + " "
        Task { await speech.start() }
    }
    private func compose(seed: String = "") {
        if page != .chat { select(.chat) }
        if dock.textView.text.isEmpty { dock.textView.text = seed }
        setEditing(true)
        dock.textView.becomeFirstResponder()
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
        footerWidth.constant = -2 * (editing ? workspaceSpacing.composer : workspaceSpacing.grid)
        TouchFeedback.shared.play(editing ? .expand : .retract)
        dock.animateExpansion(in:view,expanding:editing) {
            self.refreshDock()
            self.updateGreeting()
        }
    }
    private func refreshDock() {
        dock.update(editing:editingDraft, recording:speech.active)
        updateStarterVisibility()
        let followKeyboard = editingDraft || toolSearch.isFirstResponder || activeRoom?.dock.textView.isFirstResponder == true
        if followKeyboard != keyboardDock.isActive {
            if followKeyboard { restingDock.isActive = false; keyboardDock.isActive = true }
            else { keyboardDock.isActive = false; restingDock.isActive = true }
        }
        let typing = activeRoom?.dock.textView.isFirstResponder == true
        navHeight.isActive = !editingDraft && !typing && !expanded && onNativeTab == nil
        tabs.superview?.isHidden = !navHeight.isActive
        let gap = navHeight.isActive ? navHeight.constant + footer.spacing : (typing ? 10 : 0)
        for constraint in embeddedBottom.values { constraint.constant = -gap }
        updateLead()
        modes.isHidden = !expanded || page != .chat || conversation != nil || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        modes.selectedSegmentIndex = dock.workMode ? 1 : 0
        lead.accessibilityLabel = L10n.string(editingDraft ? "Back" : "Conversations", table: .common)
        if var configuration = lead.configuration {
            configuration.image = glyph(editingDraft ? "chevron.down" : "line.3.horizontal")
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize:19,weight:.medium)
            lead.configuration = configuration
        }
    }
    @objc private func searchFocusChanged() {
        refreshDock()
    }
    func textViewDidChange(_ textView: UITextView) {
        speech.stop()
        refreshDock()
        dock.suggest(in:nil)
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
    private func openLibrary(_ destination:WorkspaceDestination) {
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
    private func open(_ destination: WorkspaceDestination) {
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
        case .projects,.scheduled: openLibrary(destination); return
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
        case .studio: display(DotStudioController(formatsMarkdown: workspace.formatsMarkdown),for:destination); return
        case .character: display(BotProfileController(),for:destination); return
        default: break
        }
        workspace.modalPresentationStyle = .fullScreen
        workspace.transitioningDelegate = TideMotion.shared
        display(workspace,for:destination)
        workspace.draftFiles = []; workspace.draftEffort = nil
        workspace.open(destination)
    }
}

private final class LensBand:UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.mask?.frame = bounds
        CATransaction.commit()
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
        super.init(effect:glassMaterial())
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
