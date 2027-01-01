import UIKit
import CryptoKit
import Network
import OSLog

/// Bot and History share one cache per scene. Keys include the account directory.
final class DraftMediaEntry {
    let files:[DraftFile]
    init(_ files:[DraftFile]) { self.files = files }
}
final class DraftMediaCache:NSCache<NSURL,DraftMediaEntry> {
    override init() {
        super.init()
        totalCostLimit = 64 * 1024 * 1024
        countLimit = 8
    }
}

extension UITableViewCell {
    /// UIKit owns tracking, drag cancellation and deselection. Only the inner surface
    /// paints, leaving a small gutter between a pressed row and its neighbours.
    func setWorkspaceSelection(_ actionable: Bool) {
        selectionStyle = .none
        automaticallyUpdatesBackgroundConfiguration = false
        configurationUpdateHandler = { cell, state in
            var background = UIBackgroundConfiguration.clear()
            background.cornerRadius = 16
            background.backgroundInsets = .init(top:2,leading:8,bottom:2,trailing:8)
            if actionable && (state.isHighlighted || state.isSelected || (cell as? ConversationCell)?.pointerInside == true) {
                background.backgroundColor = .tertiarySystemFill
            }
            cell.backgroundConfiguration = background
        }
        setNeedsUpdateConfiguration()
    }
}

/// UIKit owns navigation, composition and the transcript. Requests go to the same services as chat.
final class NativeWorkspace: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextViewDelegate, UIGestureRecognizerDelegate, PageLevels {
    struct Row { var title:String; var detail:String = ""; var toggle:Bool? = nil; var action:(()->Void)?; var menu:[PaletteItem]?; var roomCell:(()->UITableViewCell)? = nil; var choices:UIMenu? = nil
        /// Settings only. A group starts at the row that names it; an empty name starts one without a label.
        var group:String? = nil; var footer:String? = nil; var note:String? = nil
        var value = "", symbol:String? = nil, destructive = false
    }
    private var followsTail = true {
        didSet { if !followsTail { table.anchorLatest = false } }
    }
    private weak var flight:MessageFlight?
    private var arrival:(id:UUID,typing:Bool,start:CFTimeInterval)?
    private var activeAnswer:UUID?

    private func recordArrival(_ turn:LocalTurn) {
        guard botMode,turn.id == activeAnswer,view.window != nil,!view.isHidden else { return }
        let typing = turn.content.isEmpty && turn.files.isEmpty
        guard !typing || (streamTask != nil && dotProcessing && companion.presence) else { return }
        if arrival?.id == turn.id && arrival?.typing == typing { return }
        arrival = (turn.id,typing,CACurrentMediaTime())
        if !typing,presentedViewController == nil { TouchFeedback.shared.play(.firstToken) }
    }
    private var previousViewport:CGFloat = 0
    private let identityButton = UIButton(type:.custom)
    private let namePlateButton = UIButton(type:.system)
    var voiceAvailability: ((Bool) -> Void)?
    weak var siblingRoom: NativeWorkspace?
    var receivingElsewhere: Bool {
        if let thread, thread.belongsToDesk, ProjectDesk.shared.isWorking(on:thread.id) || CrewDesk.shared.run(on:thread.id)?.isOpen == true { return true }
        guard let siblingRoom, siblingRoom.streamTask != nil, let thread, let archive else { return false }
        return siblingRoom.thread?.id == thread.id && siblingRoom.archive?.folder == archive.folder
    }
    var canTalk: Bool { composing && streamTask == nil && !receivingElsewhere }
    var tabContents: [UIView] {
        // Bot empty states can arrive after the transition has begun.
        // They move with the same viewport as the transcript.
        [table.superview, status, jumpButton].compactMap { $0 }
    }
    private var draftOwner:String?
    var botMode = false
    var inlineHome = false
    /// The project whose main conversation this room shows.
    var project:UUID?
    var openErrand:((UUID)->Void)?
    var crewSkills:[Object] = [], crewCloud:CrewCloud?, crewShowsAll = false
    /// Sent as the person's first message once the conversation is open.
    var firstMessage:String?
    private var isDesk:Bool { thread?.belongsToDesk == true }
    var homeRoute: ((WorkspaceDestination) -> Void)?
    var streamChanged: ((Bool) -> Void)?
    var editingChanged: (() -> Void)?
    let dockBoundary = UILayoutGuide()
    private var embedded: Bool { inlineHome || botMode }
    private var sendOnReady = false
    private weak var departure:MessageFlight?
    func submitHomeDraft(_ text: String, departure:MessageFlight? = nil) {
        sendOnReady = true
        open(.draft(text))
        self.departure = departure
    }
    private func chooseChat(_ target: WorkspaceDestination) {
        if let homeRoute { homeRoute(target) } else { open(target) }
    }
    var sidebarVisible = false {
        didSet {
            if sidebarVisible != oldValue, isViewLoaded { updateSidebarControls() }
        }
    }
    /// Chosen in the column beside it, so there is nothing to go back to.
    var standsAlone = false { didSet { if standsAlone != oldValue { updateBack() } } }
    private func updateBack() {
        guard let headerBack, !temporary else { return }
        let hidden = standsAlone && filesRoom?.canGoBack != true
        guard headerBack.isEnabled == hidden else { return }
        headerBack.isEnabled = !hidden
        headerBack.accessibilityElementsHidden = hidden
        headerBack.alpha = hidden ? 0 : 1
    }
    private func updateSidebarControls() {
        if browsing, let menu = headerMenu {
            // Keep the title optically centred while hiding the redundant sidebar list button.
            menu.isEnabled = false
            menu.accessibilityElementsHidden = true
            menu.alpha = 0
            (actions.arrangedSubviews.first as? ConversationFilter)?.showsCompose = !sidebarVisible
        }
    }
    var temporary = false {
        didSet { if oldValue != temporary { resetVoiceDialogue() } }
    }
    weak var temporaryFooter:UIView?
    /// Looks for the pictures and places an answer asks for, once its words are there to read.
    private func illustrate(_ index:Int,asking query:String,session:AgentSession?,ticket:UUID) async {
        guard let turn = thread?.turns[index], turn.role == "assistant", !turn.content.isEmpty else { return }
        let small = turn.deviceOnly == true && AnswerArt.usable
        guard small || !AnswerArt.wishes(turn.content).isEmpty else { return }
        paintDelta(index)
        let whole = await AnswerArt.settle(turn.content,question:query,leaks:{ await session?.holds($0) ?? false },aside:small ? { await HybridRuntime.aside($0) } : nil)
        guard generation == ticket, thread?.turns.indices.contains(index) == true, thread?.turns[index].id == turn.id else { return }
        thread?.turns[index].content = whole
    }
    var formatsMarkdown: Bool { (try? archive?.preferences()["markdown"] as? Bool) ?? true }
    private var markdownWork: Task<Void, Never>?
    private var markdownStream = MessageMarkdown.Stream()
    private var streamedMarkdown: (id: UUID, text: AttributedString)?
    var compactEntry = false
    var cancelPrivateReveal:(()->Void)?
    var restoreHost:(()->Void)?
    var onClose:(()->Void)?
    var replyEffort = "auto"
    private var widthLimit:NSLayoutConstraint!
    private var headerHeight:NSLayoutConstraint?
    private var headerInset:NSLayoutConstraint!
    private let roomEdge = UIView()
    private let footerFade = FooterFade()
    private var headerBlur:TranscriptEdge?
    private var headingStart:NSLayoutConstraint!
    private var headingEnd:NSLayoutConstraint!
    private var inputBottom:NSLayoutConstraint!
    private var keyboardEdge:NSLayoutConstraint?
    private var restingEdge:NSLayoutConstraint?
    var onDestination:((WorkspaceDestination)->Void)?
    let api:ChatAPI
    init(api:ChatAPI = ChatAPI(), attachmentCache:DraftMediaCache = DraftMediaCache()) {
        self.api = api
        self.parkedFiles = attachmentCache
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }
    private var coveringMenus = Set<ObjectIdentifier>()
    func menuVisibility(_ menu:AnyObject, visible:Bool) {
        guard embedded else { return }
        if visible { coveringMenus.insert(ObjectIdentifier(menu)) }
        else { coveringMenus.remove(ObjectIdentifier(menu)) }
        (parent as? HomeController)?.coverChrome(for:self,visible:!coveringMenus.isEmpty)
        UIView.animate(withDuration:0.16,delay:0,options:[.beginFromCurrentState,.allowUserInteraction]) {
            self.statePanel?.alpha = self.coveringMenus.isEmpty ? 1 : 0
        }
    }
    private(set) var statePanel:WorkspaceState? {
        didSet {
            oldValue?.removeFromSuperview()
            guard let statePanel else { return }
            if !coveringMenus.isEmpty { statePanel.alpha = 0 }
            if botMode, let viewport = table.superview {
                viewport.insertSubview(statePanel,aboveSubview:table)
            } else {
                view.insertSubview(statePanel,aboveSubview:table.superview ?? table)
            }
            statePanel.translatesAutoresizingMaskIntoConstraints = false
            let bottom = statePanel.bottomAnchor.constraint(equalTo:composing ? dock.topAnchor :
                destination == .files || browsing ? view.keyboardLayoutGuide.topAnchor : table.bottomAnchor)
            bottom.priority = .init(999)
            NSLayoutConstraint.activate([
                statePanel.heightAnchor.constraint(greaterThanOrEqualToConstant:0),
                statePanel.leadingAnchor.constraint(equalTo:table.leadingAnchor),
                statePanel.trailingAnchor.constraint(equalTo:table.trailingAnchor),
                statePanel.topAnchor.constraint(equalTo:status.bottomAnchor),
                bottom
            ])
        }
    }
    let header = UIStackView()
    lazy var voiceNote = Dictation(speech,dock)
    /// The button an incognito chat was opened from.
    weak var ghostButton:UIView?
    var openingGhost = false
    var ghostFlight:GhostFlight?
    var ghostHome:(()->Void)?
    var reopenPrivate:(()->Void)?
    var incognitoIntro:IncognitoIntro? { rows.isEmpty ? statePanel?.incognito : nil }
    private(set) var headerBack:GlyphButton?
    private(set) var headerMenu:GlyphButton?
    private var sideActions:[NSLayoutConstraint] = []
    private var sidePosition:DuoActionRail?
    private let titleActions = UIStackView()
    private var transcriptStart:NSLayoutConstraint!, pageStart:NSLayoutConstraint!
    private var extendRoomUnderChrome:Bool {
        if #available(iOS 26,*), !botMode { return true }
        return false
    }
    private var jumpVisible = false
    private func floatJump(_ show:Bool,animated:Bool = true) {
        guard show != jumpVisible || !animated else { return }
        jumpVisible = show
        let down = CGAffineTransform(translationX:0,y:15).scaledBy(x:0.84,y:0.84)
        if show && jumpButton.isHidden {
            jumpButton.alpha = 0
            jumpButton.transform = down
            jumpButton.isHidden = false
        }
        jumpButton.isUserInteractionEnabled = show
        jumpButton.accessibilityElementsHidden = !show
        let changes = {
            self.jumpButton.transform = show ? .identity : down
            self.jumpButton.alpha = show ? 1 : 0
        }
        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            jumpButton.layer.removeAllAnimations()
            changes()
            jumpButton.isHidden = !show
            return
        }
        UIView.animate(withDuration:show ? 0.36 : 0.21,delay:0,usingSpringWithDamping:show ? 0.77 : 1,initialSpringVelocity:0.2,options:[.beginFromCurrentState,.allowUserInteraction],animations:changes) { [weak self] _ in
            guard let self, !jumpVisible else { return }
            jumpButton.isHidden = true
        }
    }
    private lazy var jumpButton = GlyphButton("down","Latest message") { [weak self] in self?.jumpToLatest() }
    private var transcriptEnd:NSLayoutConstraint!, pageEnd:NSLayoutConstraint!
    let table = TranscriptTable(frame:.zero,style:.plain)
    let heading = label("Workspace",.list), status = RoomStatusLabel()
    let dock = GlassInput(), media = MediaSelection(), drawer = NavigationDrawer()
    let actions = UIStackView()
    var rows:[Row] = []
    var archive: ChatArchive? {
        didSet {
            archive?.backup?.becameActive()
            if oldValue?.attachments.owner != archive?.attachments.owner { resetVoiceDialogue() }
        }
    }
    var thread: LocalThread? {
        didSet {
            if oldValue?.id != thread?.id && !attachingVoiceDraft { resetVoiceDialogue() }
        }
    }
    var user:Object = [:]
    var destination:WorkspaceDestination = .workspace {
        didSet { if destination != oldValue { viewIfLoaded?.setNeedsLayout() } }
    }
    var draftFiles:[DraftFile] = [], draftEffort:String?
    var onLogout:(()->Void)?
    var onTab:((String)->Void)?
    var roomRefresh:Task<Void,Never>?
    var onDraftTransferred:((String)->Void)?
    lazy var vault = VaultClient(api:api)
    var settingsStack: [(page:String, offset:CGFloat)] = []
    var settingsPosition: CGFloat?
    let pageMotion = TidePageStack()
    var settingsParents = [[Row]]()
    lazy var finder = SettingsFinder(self)
    var holdsReturn:Bool { !settingsStack.isEmpty || filesRoom?.canGoBack == true || pageMotion.busy }
    func returned() { finishSession() }
    func popPage() {
        guard !pageMotion.busy else { return }
        guard !settingsStack.isEmpty || filesRoom?.canGoBack == true else { navigateBack(); return }
        pageMotion.pop(view) { [weak self] in self?.commitPageBack() }
    }
    private func commitPageBack() {
        if let filesRoom,filesRoom.canGoBack { filesRoom.back() }
        else { navigateBack() }
    }
    var filesRoom: FilesRoom?
    var query = "", folder:String?, showingDeleted = false, settingsPage = "Account"
    var requestTask:Task<Void,Never>?
    var streamTask:Task<Void,Never>? {
        didSet {
            if (oldValue == nil) != (streamTask == nil) {
                // History can open the Dot conversation in Home while Dot keeps working.
                // Both drafts stay editable, but only one may append to the same turn log.
                if let siblingRoom, siblingRoom.isViewLoaded { siblingRoom.updateDock() }
                if project != nil, let thread { ProjectDesk.shared.hold(thread.id,streamTask != nil) }
                streamChanged?(streamTask != nil)
                updateWorkLabel()
            }
        }
    }
    private var activityLabel: UILabel?
    private var nameHeight: NSLayoutConstraint?
    private func updateWorkLabel() {
        guard let activityLabel else { return }
        let active = !botMode && streamTask != nil
        activityLabel.text = active ? (status.text?.isEmpty == false ? status.text : L10n.string("chat.native_workspace.thinking", table: .chat)) : nil
        nameHeight?.constant = active ? 50 : 32
        headerHeight?.constant = active ? 106 : 88
        activityLabel.isHidden = !active
        if viewIfLoaded?.window != nil && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration:0.22,delay:0,options:[.beginFromCurrentState,.allowUserInteraction]) { self.header.layoutIfNeeded() }
        }
    }
    var generation = UUID() {
        didSet {
            if oldValue != generation { resetVoiceDialogue() }
            writing?.invalidate()
            dock.clearCompletion()
        }
    }
    var lastPaint = Date.distantPast
    var writing:ConversationWriting?
    var keyFile:((String)->Void)?
    var previewURL:URL?,importing = false
    let watermark = WorkspaceWatermark()
    var markTask:Task<Void,Never>?
    let speech = VoiceDraft()
    // Retire the window immediately, even when a presented client still
    // holds it and no one has requested the new workspace's dialogue yet.
    private(set) var voiceDialogue = VoiceDialogue()
    private var attachingVoiceDraft = false
    private func resetVoiceDialogue() {
        voiceDialogue.clear()
        voiceDialogue = VoiceDialogue()
    }
    let replyReader = ReplyReader()
    private let portrait = DotPortrait()
    private let portraitSize:CGFloat = 58
    private var awaitingLogin = false
    var showingArchived = false
    private var historyItems:[LocalThread] = []
    private lazy var actionStart = actions.leadingAnchor.constraint(equalTo:header.leadingAnchor)
    private lazy var historyLayout:[NSLayoutConstraint] = {
        // Keep the search field and folders on the same reading column as the inbox.
        let fit = actions.widthAnchor.constraint(equalTo:table.widthAnchor)
        fit.priority = .init(998)
        return [actions.centerXAnchor.constraint(equalTo:table.centerXAnchor),
                actions.widthAnchor.constraint(lessThanOrEqualTo:table.widthAnchor),fit]
    }()
    /// What the find bar is looking for, and the match it is on.
    var finding = ""
    var findingAt:(row:Int,part:Int)?
    private final class HeldMenu { weak var view:PeekMenu? }
    private let heldMenu = HeldMenu()
    private var historyReceipt:ConversationReceipt?
    private var historyUndo:ConversationUndo?
    private lazy var inboxLimit = table.widthAnchor.constraint(lessThanOrEqualToConstant:640)
    private var browsing:Bool { destination == .history || destination == .rail }
    var unlockedID:UUID?
    override func viewWillDisappear(_ animated:Bool) {
        super.viewWillDisappear(animated)
        pageMotion.cancel()
        flight?.finish()
        replyReader.stop()
    }
    override func viewDidAppear(_ animated:Bool) {
        super.viewDidAppear(animated)
        refreshNotificationSettings()
        resumeDot()
        if case .settings = destination, settingsPage == "Settings" { table.reloadData() }
        if awaitingLogin { presentSignIn() }
    }
    @objc private func updateProfile() {
        portrait.display(BotProfile.current,size:portraitSize)
        heading.text = BotProfile.current.name
        dock.refreshRecipient()
    }
    func presentPersonality() {
        guard presentedViewController == nil else { return }
        view.endEditing(true)
        present(personalDotEditor(),animated:true)
    }
    func showDotEditor() {
        if let onDestination { onDestination(.character) }
        else { present(BotProfileController(),animated:true) }
    }
    func showDotJournal(source: UIView? = nil) {
        guard presentedViewController == nil else { return }
        view.endEditing(true)
        let profile = BotProfile.current
        let subject = DotJournalSubject(
            dotId: CompanionRuntime.primary,
            name: profile.name,
            isCloudDot: false,
            portrait: profile.avatar(size: 84),
            identity: .personal(profile: profile)
        )
        let navigator = DotJournalNavigator(
            openThread: { [weak self] threadId, turnId in
                self?.dismiss(animated: true) {
                    self?.openJournalSource(threadId: threadId, turnId: turnId, pluginJobId: nil, pluginKind: nil)
                }
            },
            openResearch: { [weak self] jobId, kind in
                self?.dismiss(animated: true) {
                    self?.openJournalSource(threadId: nil, turnId: nil, pluginJobId: jobId, pluginKind: kind)
                }
            },
            openStudioRun: nil
        )
        let controller = DotJournalViewController(subject: subject, api: api, navigator: navigator, presentsCloseButton: true)
        present(controller.asPage(), animated: true)
    }
    func showDotCheckpoints(source: UIView? = nil) {
        guard presentedViewController == nil else { return }
        view.endEditing(true)
        let profile = BotProfile.current
        let controller = DotCheckpointsViewController(
            dotId: CompanionRuntime.primary,
            dotName: profile.name,
            studioDot: nil,
            portrait: profile.avatar(size: 84),
            api: api,
            presentsCloseButton: true
        )
        present(controller.asPage(), animated: true)
    }
    func openJournalSource(threadId: UUID?, turnId: UUID?, pluginJobId: String?, pluginKind: String?) {
        if let pluginJobId {
            openPlugin(pluginKind ?? "research", jobId: pluginJobId)
            return
        }
        guard let threadId else { return }
        if thread?.id != threadId {
            open(.thread(threadId.uuidString))
        }
        guard let turnId else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, let index = self.thread?.turns.firstIndex(where: { $0.id == turnId }) else { return }
            self.revealMessage(index)
        }
    }
    var composing = false {
        didSet {
            status.isHidden = composing
            status.invalidateIntrinsicContentSize()
        }
    }
    private var companion = CompanionProfile()
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TideTheme.paper.color
        dock.revealReply = { [weak self] id in self?.jumpToReply(id) }
        view.clipsToBounds = true
        if temporary {
            let sky = PrivateSky()
            view.install(sky)
            sky.pinEdges(to:view)
            dock.accessibilityIdentifier = "temporaryComposer"
            dock.textView.accessibilityIdentifier = "temporaryDraft"
            dock.textView.autocorrectionType = .no
            dock.textView.spellCheckingType = .no
        }
        if embedded {
            NotificationCenter.default.addObserver(self,selector:#selector(archiveChanged(_:)),name:ChatArchive.stored,object:nil)
            NotificationCenter.default.addObserver(self,selector:#selector(deskChanged),name:ProjectDesk.changed,object:nil)
        }
        NotificationCenter.default.addObserver(self,selector:#selector(deskChanged),name:CrewDesk.changed,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(engineChanged),name:IntelligencePolicy.changed,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(replyTypeChanged),name:ReplyType.changed,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(protectLockedThread),name:UIApplication.didEnterBackgroundNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(saveBeforeBackground),
            name:UIApplication.didEnterBackgroundNotification,object:nil)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (screen:NativeWorkspace,_:UITraitCollection) in
            screen.table.reloadData()
            screen.updateDock()
        }
        let back = GlyphButton(temporary ? "xmark" : "chevron.left",temporary ? "End incognito chat" : "Back") { [weak self] in
            self?.popPage()
        }
        let menu = GlyphButton("line.3.horizontal","Conversations") { [weak self] in self?.settingsTrailingAction() }
        heading.textAlignment = .center
        heading.numberOfLines = 1
        heading.adjustsFontSizeToFitWidth = true; heading.minimumScaleFactor = 0.72
        heading.accessibilityTraits.insert(.header)
        status.numberOfLines = 3
        status.font = .face(forTextStyle:.footnote)
        status.textColor = TideTheme.reply.color
        status.textAlignment = .center
        if botMode {
            status.backgroundColor = TideTheme.paper.color
            status.layer.cornerRadius = 10
            status.layer.cornerCurve = .continuous
            status.clipsToBounds = true
        }
        header.alignment = .center
        heading.font = .face(forTextStyle:.headline)
        if botMode {
            heading.text = L10n.string("chat.native_workspace.dot", table: .chat); heading.font = TideTheme.serif(19,.regular,.headline)
            let avatar = portrait
            NotificationCenter.default.addObserver(self,selector:#selector(updateProfile),name:.botProfileDidChange,object:nil)
            updateProfile(); avatar.contentMode = .scaleAspectFit
            avatar.isUserInteractionEnabled = false
            avatar.heightAnchor.constraint(equalToConstant:portraitSize).isActive = true
            if #available(iOS 26, *) {
                var glass = UIButton.Configuration.glass().typed
                glass.cornerStyle = .capsule
                glass.contentInsets = .zero
                namePlateButton.configuration = glass
            } else {
                let fallback = UIVisualEffectView(effect:UIBlurEffect(style:.systemMaterial))
                fallback.isUserInteractionEnabled = false
                fallback.clipsToBounds = true
                fallback.layer.cornerRadius = 16
                namePlateButton.insertSubview(fallback,at:0)
                fallback.pinEdges(to:namePlateButton)
            }
            let activity = UILabel()
            activityLabel = activity
            activity.font = .face(forTextStyle:.caption1)
            activity.textColor = .secondaryLabel
            activity.lineBreakMode = .byTruncatingTail
            activity.isHidden = true
            let labels = UIStackView(arrangedSubviews:[heading,activity])
            labels.axis = .vertical
            labels.alignment = .center
            labels.isUserInteractionEnabled = false
            let height = namePlateButton.heightAnchor.constraint(equalToConstant:32)
            nameHeight = height
            namePlateButton.install(labels)
            NSLayoutConstraint.activate([
                labels.leadingAnchor.constraint(equalTo:namePlateButton.leadingAnchor,constant:11),
                labels.trailingAnchor.constraint(equalTo:namePlateButton.trailingAnchor,constant:-11),
                labels.centerYAnchor.constraint(equalTo:namePlateButton.centerYAnchor),
                labels.widthAnchor.constraint(lessThanOrEqualToConstant:164),
                height
            ])
            let identity = UIStackView(arrangedSubviews:[avatar,namePlateButton])
            identity.axis = .vertical; identity.alignment = .center; identity.spacing = -4
            identityButton.install(identity); identity.pinEdges(to:identityButton)
            identity.isUserInteractionEnabled = true
            identityButton.accessibilityLabel = L10n.string("accessibility.native_workspace.timeline", table: .accessibility)
            identityButton.accessibilityHint = L10n.string("accessibility.native_workspace.hold_for_conversation_options", table: .accessibility)
            identityButton.accessibilityIdentifier = "dot-profile"
            namePlateButton.accessibilityLabel = identityButton.accessibilityLabel
            namePlateButton.accessibilityHint = identityButton.accessibilityHint
            let openActivity = UIAction { [weak self] _ in
                guard let self, presentedViewController == nil else { return }
                TouchFeedback.shared.play(.confirm)
                view.endEditing(true)
                showDotActivity(status:activityLabel?.text,source:namePlateButton)
            }
            identityButton.addAction(openActivity,for:.touchUpInside)
            namePlateButton.addAction(openActivity,for:.touchUpInside)
            let dotMenu = UIMenu(children:[
                UIAction(title:L10n.string("chat.native_workspace.journal", table: .chat),image:DotJournalGlyph.image(pointSize: 17, weight: .regular)) { [weak self] _ in self?.showDotJournal(source:self?.namePlateButton) },
                UIAction(title:L10n.string("chat.native_workspace.checkpoints", table: .chat),image:UIImage(icon:"clock.arrow.circlepath")) { [weak self] _ in self?.showDotCheckpoints(source:self?.namePlateButton) },
                UIAction(title:L10n.string("chat.native_workspace.customize_dot", table: .chat),image:UIImage(icon:"paintbrush")) { [weak self] _ in self?.showDotEditor() },
                UIAction(title:L10n.string("chat.native_workspace.voice_conversation", table: .chat),image:UIImage(icon:"phone")) { [weak self] _ in self?.startConversation() },
                UIAction(title:L10n.string("chat.effort_panel.effort", table: .chat),image:UIImage(icon:"slider.horizontal.3")) { [weak self] _ in self?.dock.begin?() },
                UIMenu(title:L10n.string("chat.native_workspace.conversation", table: .chat),image:UIImage(icon:"bubble.left"),children:conversationMenu().children)
            ])
            identityButton.menu = dotMenu
            namePlateButton.menu = dotMenu
            // The parent owns the two stationary glass actions on every tab.
            identityButton.isEnabled = false
            namePlateButton.isEnabled = false
            header.alignment = .top
            dock.accessibilityIdentifier = "dotComposer"
            let left = UIView(), right = UIView()
            [left,identityButton,right].forEach(header.addArrangedSubview)
            left.widthAnchor.constraint(equalTo:right.widthAnchor).isActive = true
            dock.compactBot = true; dock.updateBotLayout()
        } else if inlineHome {
            header.isUserInteractionEnabled = false
            dock.accessibilityIdentifier = "conversationComposer"
        } else {
            let history = GlyphButton("clock","History") { [weak self] in self?.open(.history) }
            let more = GlyphButton("more","Conversation") {}
            more.menu = conversationMenu()
            more.showsMenuAsPrimaryAction = true
            [history,more].forEach(titleActions.addArrangedSubview)
            titleActions.spacing = 6
            header.spacing = 6
            heading.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            headerBack = back
            headerMenu = menu
            menu.isEnabled = false
            menu.accessibilityElementsHidden = true
            menu.alpha = 0
            (temporary ? [heading,back] : [back,heading,menu,titleActions]).forEach(header.addArrangedSubview)
            if temporary {
                let balance = UIView()
                balance.isUserInteractionEnabled = false
                header.insertArrangedSubview(balance,at:0)
                balance.widthAnchor.constraint(equalTo:back.widthAnchor).isActive = true
            }
            titleActions.isHidden = true
        }
        // Keep the transition inside the readable column, even when its
        // presentation layer translates by a full page width.
        let viewport = UIView()
        viewport.clipsToBounds = true
        view.install(viewport)
        viewport.install(table)
        viewport.pinEdges(to:table)
        view.install(header); view.install(actions); view.install(status); view.install(dock)

        if #unavailable(iOS 26) {
            let blur = TranscriptEdge(top:true)
            headerBlur = blur
            viewport.install(blur)
            NSLayoutConstraint.activate([
                blur.leadingAnchor.constraint(equalTo:table.leadingAnchor),
                blur.trailingAnchor.constraint(equalTo:table.trailingAnchor),
                blur.topAnchor.constraint(equalTo:view.topAnchor),
                blur.bottomAnchor.constraint(equalTo:status.bottomAnchor,constant:6)
            ])
        }
        view.install(jumpButton)
        jumpButton.isHidden = true
        let commands = UILongPressGestureRecognizer(target:self,action:#selector(showCommands(_:)))
        commands.delegate = self
        table.addGestureRecognizer(commands)
        if botMode { table.installTimelineGesture(identity:identityButton) }
        table.contentInsetAdjustmentBehavior = .never
        let compactActions = actions.heightAnchor.constraint(equalToConstant:0)
        compactActions.priority = .defaultLow; compactActions.isActive = true
        actions.alignment = .center; actions.spacing = 6
        table.backgroundColor = .clear; table.separatorStyle = .none; table.dataSource = self; table.delegate = self
        table.keyboardDismissMode = .interactive
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 58
        table.cellLayoutMarginsFollowReadableWidth = true
        table.contentInset.top = 8
        NotificationCenter.default.addObserver(forName:BrowserStage.moved,object:nil,queue:.main) { [weak self] _ in MainActor.assumeIsolated { self?.view.setNeedsLayout() } }
        NotificationCenter.default.addObserver(forName:ComputerStage.moved,object:nil,queue:.main) { [weak self] _ in MainActor.assumeIsolated {
            guard let self else { return }
            self.view.setNeedsLayout()
            if self.view.window != nil, !UIAccessibility.isReduceMotionEnabled { UIView.animate(withDuration:0.36,delay:0,usingSpringWithDamping:1,initialSpringVelocity:0,options:[.beginFromCurrentState,.allowUserInteraction]) { self.view.layoutIfNeeded() } }
        } }
        BrowserStage.shared.landing = { [weak self] in
            guard let self, composing, view.window != nil, let count = thread?.turns.count, let cell = table.cellForRow(at:IndexPath(row:count - 1,section:0)) as? TurnCell, let row = cell.sourceRow else { return nil }
            return row.convert(row.bounds,to:nil)
        }
        let safe = view.safeAreaLayoutGuide
        transcriptStart = table.topAnchor.constraint(equalTo:view.topAnchor)
        pageStart = table.topAnchor.constraint(equalTo:extendRoomUnderChrome ? view.topAnchor : status.bottomAnchor)
        // The embedded Dot already terminates at the parent keyboard guide.
        // A second guide can report the old keyboard frame during reparenting.
        let inputEdge: NSLayoutYAxisAnchor
        if embedded {
            view.addLayoutGuide(dockBoundary)
            inputEdge = dockBoundary.topAnchor
            NSLayoutConstraint.activate([
                dockBoundary.heightAnchor.constraint(equalToConstant:0),
                dockBoundary.leadingAnchor.constraint(equalTo:view.leadingAnchor),
                dockBoundary.trailingAnchor.constraint(equalTo:view.trailingAnchor)
            ])
        } else {
            // A covered window can retain its last keyboard geometry. Only
            // follow that guide while this draft actually owns input.
            let boundary = UILayoutGuide()
            view.addLayoutGuide(boundary)
            inputEdge = boundary.topAnchor
            restingEdge = inputEdge.constraint(equalTo:temporaryFooter?.bottomAnchor ?? safe.bottomAnchor)
            keyboardEdge = inputEdge.constraint(equalTo:view.keyboardLayoutGuide.topAnchor)
            if temporaryFooter == nil { restingEdge?.isActive = true }
            NSLayoutConstraint.activate([
                boundary.heightAnchor.constraint(equalToConstant:0),
                boundary.leadingAnchor.constraint(equalTo:safe.leadingAnchor),
                boundary.trailingAnchor.constraint(equalTo:safe.trailingAnchor)
            ])
        }
        transcriptEnd = table.bottomAnchor.constraint(equalTo:view.bottomAnchor)
        pageEnd = table.bottomAnchor.constraint(equalTo:extendRoomUnderChrome ? view.bottomAnchor : safe.bottomAnchor)
        if extendRoomUnderChrome {
            roomEdge.isUserInteractionEnabled = false
            view.install(roomEdge)
            NSLayoutConstraint.activate([
                roomEdge.leadingAnchor.constraint(equalTo:table.leadingAnchor),
                roomEdge.trailingAnchor.constraint(equalTo:table.trailingAnchor),
                roomEdge.bottomAnchor.constraint(equalTo:view.bottomAnchor),
                roomEdge.topAnchor.constraint(equalTo:inlineHome ? dock.topAnchor : safe.bottomAnchor,constant:inlineHome ? 0 : -18)
            ])
            table.tideEdges(top:[header,actions,status],bottom:[roomEdge])
            if inlineHome { footerFade.install(over:table,from:dock.topAnchor) }
        }
        else if botMode { table.tideEdges(top:[header],bottom:[dock]) }
        else { table.tideEdges(top:[],bottom:[dock]) }
        let preferredWidth = table.widthAnchor.constraint(equalTo:safe.widthAnchor)
        widthLimit = preferredWidth
        headingStart = header.leadingAnchor.constraint(equalTo:safe.leadingAnchor)
        headingEnd = header.trailingAnchor.constraint(equalTo:safe.trailingAnchor)
        headerInset = header.topAnchor.constraint(equalTo:safe.topAnchor)
        let titleHeight = header.heightAnchor.constraint(equalToConstant:botMode ? 88 : TideTheme.hit)
        headerHeight = titleHeight
        inputBottom = dock.bottomAnchor.constraint(equalTo:inputEdge,constant:botMode ? 0 : -4)
        preferredWidth.priority = .init(999)
        NSLayoutConstraint.activate([
            preferredWidth,table.widthAnchor.constraint(lessThanOrEqualToConstant:780),
            table.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            headingStart,headingEnd,
            headerInset,titleHeight,
            actions.topAnchor.constraint(equalTo:header.bottomAnchor,constant:20),actionStart,actions.trailingAnchor.constraint(lessThanOrEqualTo:header.trailingAnchor),
            status.topAnchor.constraint(equalTo:actions.bottomAnchor),
            status.centerXAnchor.constraint(equalTo:header.centerXAnchor),
            status.widthAnchor.constraint(lessThanOrEqualTo:header.widthAnchor),
            
            jumpButton.centerXAnchor.constraint(equalTo:table.centerXAnchor),
            jumpButton.bottomAnchor.constraint(equalTo:dock.topAnchor,constant:-18),
            pageStart,
            pageEnd,inputBottom])
        if !embedded && temporaryFooter == nil {
            NSLayoutConstraint.activate([
                dock.leadingAnchor.constraint(equalTo:table.leadingAnchor,constant:12),
                dock.trailingAnchor.constraint(equalTo:table.trailingAnchor,constant:-12)
            ])
        }

        dock.textView.delegate = self
        dock.textView.autocorrectionType = !temporary && DisplayOptions.autoCorrection ? .default : .no
        dock.begin = { [weak self] in
            guard let self else { return }
            if compactEntry {
                dock.animateExpansion(in:view,expanding:true) {
                    self.compactEntry = false
                    self.updateDock()
                }
                dock.textView.becomeFirstResponder()
                return
            }
            EffortPanel(selected:dock.effort,workMode:dock.workMode) { [weak self] value,work in
                self?.dock.workMode = work
                self?.applyEffort(value)
            }.show(over:self)
        }
        dock.perform = { [weak self] in
            guard let self else { return }
            if compactEntry && draftFiles.isEmpty && streamTask == nil && dock.textView.text.isEmpty {
                dock.animateExpansion(in:view,expanding:true) {
                    self.compactEntry = false
                    self.updateDock()
                }
                dock.mic.sendActions(for:.touchUpInside)
            } else { sendOrStop() }
        }
        if !temporary {
            dock.onPlugin = { [weak self] _ in self?.updateDock() }
            dock.onBrowseFiles = { [weak self] in self?.media.documents() }
        }
        dock.add.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            media.showMenu(over:self,anchor:dock.add,includePlugins:!temporary && streamTask == nil && !speech.active,prompts:{ [weak self] in
                self?.showPrompts { text in
                    guard let self else { return }
                    if self.compactEntry { self.dock.begin?() }
                    self.dock.place(text)
                }
            }) { [weak self] in
                guard let self else { return }
                if compactEntry { dock.begin?() }
                dock.beginPluginSearch()
            }
        },for:.touchUpInside)
        dock.shield.addAction(UIAction { [weak self] _ in
            guard let self, let id = thread?.id, presentedViewController == nil else { return }
            TouchFeedback.shared.play(.detent); view.endEditing(true)
            if !UserDefaults.standard.bool(forKey:ShieldRoom.met) { ShieldRoom.introduce(self); return }
            ShieldInspector.show(self,conversation:id,fleeting:temporary)
        },for:.touchUpInside)
        NotificationCenter.default.addObserver(forName:ShieldStore.covered,object:nil,queue:.main) { [weak self] note in
            MainActor.assumeIsolated { if let self, note.userInfo?["conversation"] as? UUID == self.thread?.id { self.showShield() } }
        }
        dock.mic.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            replyReader.stop()
            dock.textView.resignFirstResponder()
            voiceNote.start()
        },for:.touchUpInside)
        voiceNote.changed = { [weak self] in self?.updateDock() }
        voiceNote.failed = { [weak self] text in self?.status.isHidden = false; self?.status.text = text; self?.updateDock() }
        voiceNote.send = { [weak self] in self?.sendOrStop() }
        dock.hold = { [weak self] down in
            guard let self, streamTask == nil else { return }
            if down { replyReader.stop(); voiceNote.start() } else { voiceNote.end(.stop) }
        }
        media.host = self
        dock.onPaste = { [weak self] file in self?.media.receive?(file) }
        dock.photoGuide.host = self
        media.receive = { [weak self] file in
            guard let self else { return }
            if let consume = keyFile {
                keyFile = nil
                guard !file.bytes.isEmpty,file.bytes.count <= 1024*1024 else { status.text = "Choose a key file up to 1 MB."; return }
                consume("file:"+SHA256.hash(data:file.bytes).map{String(format:"%02x",$0)}.joined()); return
            }
            if importing { do { try archive?.mergeExport(file.bytes); status.text = L10n.string("chat.native_workspace.imported", table: .chat) } catch { status.text = error.localizedDescription }; return }
            if case .files = destination {
                filesRoom?.upload(file)
                return
            }
            guard draftFiles.count < 8, file.bytes.count <= 8*1024*1024 else { media.error("Up to 8 files, 8 MB each"); return }
            draftFiles.append(file); updateDock()
            dock.photoGuide.check(draftFiles, in: dock, owner: archive?.attachments.owner)
        }
        drawer.host = self
        drawer.source = { [weak self] in self?.archive }
        drawer.choose = { [weak self] id in
            switch id { case "settings":self?.open(.settings)
            case "history":self?.open(.history); case "projects":self?.open(.projects)
            case "files":self?.open(.files); case "scheduled":self?.open(.scheduled)
            case "search":self?.leave(); self?.onTab?("Search")
            case "new","Chat":self?.chooseChat(.newChat); case "Dot","Tools":self?.leave(); self?.onTab?(id)
            default:self?.chooseChat(.thread(id)) }
        }
        let edge = UIPanGestureRecognizer(target:self,action:#selector(panDrawer(_:))); edge.delegate = self; view.addGestureRecognizer(edge)
        table.panGestureRecognizer.require(toFail:edge)
        view.install(watermark); watermark.pinEdges(to:view); watermark.update([:])
    }
    private var sidebarTask:Task<Void,Never>?
    private(set) var accountName:String?
    func noteAccount(_ name:String?) { if let name { accountName = name } }
    func sidebarThreads(_ completion:@escaping ([ThreadLink],String)->Void) {
        sidebarTask?.cancel()
        sidebarTask = Task {
            do {
                let id = try await HybridRuntime.archiveID(api) { [weak self] in self?.accountName = $0 }
                let items = try await Task.detached(priority:.userInitiated) {
                    ThreadLink.visible(try ChatArchive(user:id).threads)
                }.value
                guard !Task.isCancelled else { return }
                completion(items,id)
            } catch { if !Task.isCancelled { completion([],"") } }
        }
    }
    func allowsDrawerPan(_ pan:UIPanGestureRecognizer) -> Bool {
        guard !temporary, !sidebarVisible, children.isEmpty, drawer.isHidden,
              presentedViewController == nil else { return false }
        let point = pan.location(in:view), translation = pan.translation(in:view)
        let start = CGPoint(x:point.x-translation.x,y:point.y-translation.y)
        guard dock.isHidden || start.y < dock.frame.minY else { return false }
        // A swipe to the right opens the sidebar anywhere in a conversation. Only with Dot, where the other direction
        // shows the times, does it quote when it begins on a bubble.
        guard pan.velocity(in:view).x > 0 else { return false }
        if start.x <= 26 || !botMode { return true }
        let location = table.convert(start,from:view)
        if let path = table.indexPathForRow(at:location) {
            guard let cell = table.cellForRow(at:path) as? TurnCell else { return true }
            return !cell.takesQuote(at:table.convert(location,to:cell))
        }
        return true
    }
    /// Code and tables scroll sideways by themselves, until they are back at their beginning.
    static func rests(_ view:UIView?,in table:UITableView) -> Bool {
        guard let scroll = view as? UIScrollView, scroll !== table, scroll.isDescendant(of:table) else { return false }
        return scroll.contentOffset.x <= -scroll.adjustedContentInset.left + 0.5
    }
    func gestureRecognizer(_ gesture:UIGestureRecognizer, shouldBeRequiredToFailBy other:UIGestureRecognizer) -> Bool {
        !embedded && gesture.view === view && gesture is UIPanGestureRecognizer &&
            other is UIPanGestureRecognizer && (other.view is TurnCell || Self.rests(other.view,in:table))
    }
    func gestureRecognizerShouldBegin(_ gestureRecognizer:UIGestureRecognizer)->Bool {
        if gestureRecognizer is UILongPressGestureRecognizer {
            var target = table.hitTest(gestureRecognizer.location(in:table),with:nil)
            while let hit = target, hit !== table {
                if let text = hit as? UITextView, text.isSelectable { return false }
                target = hit.superview
            }
            return true
        }
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer,!embedded,!temporary,drawer.isHidden,children.isEmpty else { return false }
        let v = pan.velocity(in:view)
        guard !pageMotion.interacting, presentedViewController == nil, !isBeingDismissed else { return false }
        if !settingsStack.isEmpty || filesRoom?.canGoBack == true {
            let sign:CGFloat = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
            let origin = pan.location(in:view).x - pan.translation(in:view).x
            let distance = sign > 0 ? origin : view.bounds.width-origin
            guard distance <= 32, v.x*sign > abs(v.y)*1.25 else { return false }
            var hit = view.hitTest(pan.location(in:view),with:nil)
            while let node = hit, node !== view {
                if node is UISlider || node is UISwitch || node is UISegmentedControl || node is UITextField { return false }
                if let scroll = node as? UIScrollView, scroll !== table,scroll.contentSize.width > scroll.bounds.width { return false }
                hit = node.superview
            }
            return true
        }
        return composing && abs(v.x) > abs(v.y)*1.3 && allowsDrawerPan(pan)
    }
    func showDrawer() { view.endEditing(true); drawer.setThreads(links); drawer.finish(true) }
    var links:[ThreadLink] { ThreadLink.visible(archive?.threads ?? []) }
    @objc func panDrawer(_ pan:UIPanGestureRecognizer) {
        if !settingsStack.isEmpty || filesRoom?.canGoBack == true {
            pageMotion.drive(pan,in:view) { [weak self] in self?.commitPageBack() }
            return
        }
        if pan.state == .began { view.endEditing(true); drawer.setThreads(links) }
        drawer.drive(pan)
    }
    func resetSession() {
        endMarkdownStream()
        MessageMarkdown.clearCache()
        filesRoom?.invalidate(); filesRoom = nil
        dismissMessageActions()
        replyReader.stop()
        media.invalidatePending()
        generation = UUID()
        streamTask?.cancel(); streamTask = nil
        roomRefresh?.cancel(); markTask?.cancel(); requestTask?.cancel()
        speech.stop(); vault.lock(); watermark.update([:])
        sidebarTask?.cancel()
        drawer.setThreads([])
        archive?.backup?.signedOut()
        if let archive { ScheduledController.signOut(archive) }
        archive = nil; thread = nil; user = [:]; draftOwner = nil
        draftFiles = []; dock.textView.text = ""; composing = false
        destination = .workspace
        savedDraft = ""; botDraftID = nil; parkedFiles.removeAllObjects()
        buttons([]); rows = []; table.reloadData(); updateDock(); if !botMode { resetSettingsNavigation(); destination = .settings; login() }
    }

    private var savedDraft = ""
    private var botDraftID:UUID?
    private let parkedFiles:DraftMediaCache
    func resumeBot() {
        guard streamTask != nil else { open(.workspace); return }
        // Keep the active stream alive. Another controller may have edited
        // this conversation while the Bot tab was out of view.
        guard let id = thread?.id, let archive else { return }
        if draftFiles.isEmpty { draftFiles = takeAttachments(id,from:archive) }
        if dock.textView.text == savedDraft {
            do {
                let current = try archive.draft(for:id)
                if current != savedDraft {
                    savedDraft = current
                    dock.textView.text = current
                }
            } catch { status.text = Self.readableError(error) }
        }
        updateDock()
    }
    @objc nonisolated private func archiveChanged(_ note:Notification) {
        guard let source = note.object as? ChatArchive, let next = note.userInfo?["thread"] as? LocalThread else { return }
        let origin = ObjectIdentifier(source), directory = source.folder
        if Thread.isMainThread {
            MainActor.assumeIsolated { accept(next,from:origin,in:directory) }
        } else {
            Task { @MainActor [weak self] in self?.accept(next,from:origin,in:directory) }
        }
    }

    private func accept(_ next:LocalThread,from origin:ObjectIdentifier,in directory:URL) {
        guard composing, let archive, archive.folder == directory, ObjectIdentifier(archive) != origin,
              let current = thread, next.id == current.id,
              let index = archive.threads.firstIndex(where: { $0.id == next.id }) else { return }
        if next.deleted != nil || next.archived == true || next.locked == true {
            // A lock, archive or deletion from another editor wins even if
            // generation was still in progress. Never persist a stale reply.
            generation = UUID()
            streamTask?.cancel()
            streamTask = nil
            endMarkdownStream()
            suspendDraft()
            presentedViewController?.dismiss(animated:false)
            thread = nil
            rows = []
            table.reloadData()
            if botMode { open(.workspace) } else { leave() }
            return
        }
        let previous = archive.threads[index]
        guard streamTask == nil || previous.turns == next.turns else { return }
        archive.threads[index] = next
        thread = next
        if streamTask != nil { thread?.turns = current.turns }
        if !botMode { heading.text = next.title }
        if previous.turns != next.turns { paint() }
    }

    @objc private func deskChanged() {
        if destination == .agents { crewChanged(); return }
        guard composing, isDesk else { return }
        updateDock()
        showDeskStatus()
        // A streaming answer repaints itself.
        if project != nil, streamTask == nil {
            UIView.performWithoutAnimation { table.reloadData(); if shouldFollow { jumpToLatest(animated:false) } }
        }
    }
    private func showDeskStatus() {
        guard project == nil, let thread, thread.belongsToDesk else { return }
        let state = ProjectDesk.shared.projects.lazy.flatMap(\.errands).first { $0.thread == thread.id }?.state ?? CrewDesk.shared.run(on:thread.id)?.state
        status.text = state == .running ? L10n.string("Working",table:.common) : state == .waiting ? L10n.string("Waiting",table:.common) : nil
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        endMarkdownStream()
        MessageMarkdown.clearCache()
    }

    @objc private func protectLockedThread() {
        if temporary || thread?.locked == true { endMarkdownStream() }
        MessageMarkdown.clearCache()
        if temporary { speech.stop(); replyReader.stop() }
        guard isViewLoaded, thread?.locked == true else { return }
        replyReader.stop()
        presentedViewController?.dismiss(animated:false)
        outermost.children.compactMap { $0 as? ActionPalette }.forEach {
            $0.willMove(toParent:nil); $0.view.removeFromSuperview(); $0.removeFromParent()
        }
        if inlineHome { leave() } else { open(botMode ? .workspace : .history) }
    }
    func suspendDraft() {
        flight?.finish()
        dismissMessageActions()
        replyReader.stop()
        media.invalidatePending()
        saveCurrentDraft()
        parkAttachments()
    }
    private func parkAttachments() {
        guard !temporary,let id = thread?.id, let archive, !draftFiles.isEmpty else { return }
        let key = archive.folder.appendingPathComponent(id.uuidString) as NSURL
        let bytes = draftFiles.reduce(0) { $0 + $1.bytes.count }
        parkedFiles.setObject(DraftMediaEntry(draftFiles),forKey:key,cost:bytes)
        draftFiles = []
    }
    private func takeAttachments(_ id:UUID,from archive:ChatArchive) -> [DraftFile] {
        let key = archive.folder.appendingPathComponent(id.uuidString) as NSURL
        defer { parkedFiles.removeObject(forKey:key) }
        return parkedFiles.object(forKey:key)?.files ?? []
    }

    @objc private func saveBeforeBackground() {
        saveCurrentDraft()
        if !temporary { archive?.backup?.saveSharedChanges() }
    }

    @objc func saveCurrentDraft() {
        guard !temporary,composing, let id = thread?.id, let archive else { return }
        let text = dock.textView.text ?? ""
        guard text != savedDraft else { return }
        do {
            try archive.saveDraft(text,for:id)
            savedDraft = text
        }
        catch { status.text = L10n.string("chat.native_workspace.couldn_t_save_this_draft", table: .chat) }
    }

    func finishSession() {
        dock.photoGuide.reset()
        pageMotion.reset()
        settingsParents.removeAll()
        clearConversationUndo()
        TemporaryChat.discard(in:self)
        filesRoom?.invalidate(); filesRoom = nil
        suspendDraft()
        roomRefresh?.cancel(); markTask?.cancel(); requestTask?.cancel()
        if streamTask != nil { interruptStream() }
        generation = UUID()
        speech.stop(); composing = false
        if temporary {
            if let id = thread?.id { ShieldStore.forget(id) }
            thread = nil
            archive = nil
            draftFiles = []
            dock.textView.text = ""
            dock.textView.undoManager?.removeAllActions()
            rows = []
            table.reloadData()
            updateDock()
        }
    }
    func leave() {
        // Retain the visual hierarchy through the dismissal. Stop all IO now,
        // then destroy the transient archive when the last frame has left.
        if temporary, let onClose {
            requestTask?.cancel()
            media.invalidatePending()
            streamTask?.cancel()
            speech.stop()
            replyReader.stop()
            onClose()
            return
        }
        finishSession()
        if let onClose { onClose(); return }
        dismiss(animated:true) { [weak self] in
            self?.rows = []; self?.buttons([]); self?.table.reloadData()
        }
    }
    func run(_ block:@escaping () async throws -> Void) {
        requestTask?.cancel()
        status.text = nil
        if rows.isEmpty && !temporary { statePanel = nil }
        requestTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let progress = Task { [weak self] in
                do { try await Task.sleep(for:.milliseconds(220)) } catch { return }
                guard let self, !Task.isCancelled, rows.isEmpty, !temporary, statePanel == nil else { return }
                statePanel = WorkspaceState("bot","Loading…","",loading:true)
            }
            let source = self.departure
            defer {
                progress.cancel()
                if self.departure === source { source?.finish() }
            }
            do { try await block(); try Task.checkCancellation(); refreshEmptyState() }
            catch { if !Task.isCancelled { showFailure(error) } }
        }
    }
    private func showFailure(_ error:Error) {
        TouchFeedback.shared.play(.warning)
        guard rows.isEmpty else { status.text = Self.readableError(error); return }
        status.text = nil
        let title = (error as? ChatFault).map { $0.status >= 500 ? "Server unavailable" : "Couldn’t load this page" } ?? "Couldn’t connect"
        let detail = (error as? ChatFault).map { $0.status >= 500 } == true ? "Please try again in a moment." : Self.readableError(error)
        statePanel = WorkspaceState("icloud.slash",title,detail,retry:{ [weak self] in
            guard let self else { return }
            if self.archive != nil {
                switch self.destination { case .files,.settings,.agents,.plugins: self.reloadRoom(); return; default: break }
            }
            self.open(self.destination)
        })
    }
    func refreshEmptyState() {
        table.tableFooterView = nil
        guard !awaitingLogin, !(presentedViewController is SignInController) else { return }
        if temporary { heading.text = rows.isEmpty ? "" : L10n.string("Incognito chat", table: .common) }
        guard rows.isEmpty else { statePanel = nil; return }
        let state:(String,String,String)
        if !query.isEmpty { state = ("magnifyingglass","No matches","Try another search.") }
        else if composing && temporary {
            if statePanel?.accessibilityIdentifier == "temporaryIntro" { return }
            state = ("temporary","Incognito","This chat stays out of your history, memory and search. It’s gone when you close it.")
        }
        else if composing { state = ("bot",botMode ? "Say hello to Dot" : "Start a conversation","Send a message or add a file.") }
        else {
            switch destination {
            case .files: state = ("doc","This folder is empty","Upload a file to get started.")
            case .agents: state = ("person.2","No activity yet","Messages from your subagents will appear here.")
            case .plugins: state = ("puzzlepiece.extension","No plugins available","Available connections will appear here.")
            case .history,.rail:
                if showingDeleted { state = ("trash","Trash is empty","Deleted chats will appear here.") }
                else if showingArchived { state = ("archivebox","No archived chats","Archive a conversation to keep it here.") }
                else {
                    statePanel = WorkspaceState("bubble.left.and.bubble.right.fill","No conversations yet.","Start a chat to keep it here.",start:{ [weak self] in self?.chooseChat(.newChat) })
                    return
                }
            default: state = ("bot","Nothing here yet","")
            }
        }
        statePanel = WorkspaceState(state.0,state.1,state.2)
        if temporary { statePanel?.accessibilityIdentifier = "temporaryIntro" }
        if temporary, let intro = statePanel?.incognito { revealIncognito(intro) }
    }
    private func watchWatermark() {
        guard (user["memberships"] as? [Object] ?? []).contains(where:{$0["visibleWatermark"] as? Bool == true || $0["hiddenWatermark"] as? Bool == true}) else { return }
        markTask = Task { [weak self] in
            while !Task.isCancelled,let self {
                if let data = try? await api.json("auth/screen-mark"), !Task.isCancelled { watermark.update(data) }
                try? await Task.sleep(for:.seconds(60))
            }
        }
    }
    var localSettings = false
    func open(_ next:WorkspaceDestination) {
        departure?.finish()
        flight?.finish()
        activeAnswer = nil
        arrival = nil
        endRevision()
        dock.replyTo = nil
        if case .draft = next {} else { sendOnReady = false; dock.selectedPlugin = nil; dock.photoGuide.reset() }
        if temporary { guard case .newChat = next else { return } }
        filesRoom?.invalidate(); filesRoom = nil
        dismissMessageActions()
        replyReader.stop()
        media.invalidatePending()
        loadViewIfNeeded()
        saveCurrentDraft()
        view.endEditing(true)
        speech.stop()
        if streamTask != nil { interruptStream() }
        if composing { parkAttachments() }
        if !botMode, composing {
            switch next { case .draft: break; default: draftFiles = [] }
        }
        roomRefresh?.cancel(); markTask?.cancel(); watermark.update([:]); archive = nil; thread = nil; user = [:]
        dock.textView.autocorrectionType = !temporary && DisplayOptions.autoCorrection ? .default : .no
        awaitingLogin = false
        showingArchived = false
        dock.commandFiles = []; dock.onCommandFile = nil
        generation = UUID(); destination = next; composing = false
        resetSettingsNavigation()
        updateSidebarControls()
        keyFile = nil; importing = false; query = ""; folder = nil; showingDeleted = false; settingsPage = "Account"
        // The destination is known before the account and its data arrive.
        // Avoid a transient "Workspace" title during the drill-in.
        switch next {
        case .agents: heading.text = L10n.string("chat.native_workspace.subagents", table: .chat)
        case .history, .rail: heading.text = L10n.string("chat.native_rooms.conversations", table: .chat)
        case .files: heading.text = L10n.string("chat.reply_actions.files", table: .chat)
        case .plugins: heading.text = L10n.string("chat.native_workspace.plugins", table: .chat)
        case .settings: heading.text = L10n.string("chat.native_workspace.settings", table: .chat)
        case .settingsPanel(let name): heading.text = L10n.string(name, table: .common)
        default: heading.text = L10n.string(botMode ? "Dot" : "Workspace", table: .common)
        }
        if botMode && next == .workspace { dock.textView.text = "" }
        // Local access stays available while account discovery is pending or fails.
        rows = next == .settingsPanel("Vault") ? [offlineVaultRow()] : []
        if !rows.isEmpty { statePanel = nil }
        table.tableFooterView = nil; table.reloadData(); buttons([]); updateDock()
        table.setContentOffset(CGPoint(x:0,y:-table.adjustedContentInset.top),animated:false)
        if temporary {
            dock.isUserInteractionEnabled = false
            showChat()
        }
        localSettings = false
        if next == .settings && (HybridRuntime.requiresDevice || HybridRuntime.offline) {
            localSettings = true
            run {
                try HybridRuntime.checkDevice()
                let store = try await Task.detached { try ChatArchive(user:HybridRuntime.deviceSpace) }.value
                try Task.checkCancellation()
                self.archive = store
                self.settingsHub()
            }
            return
        }
        run {
            var deviceWorkspace = false
            do {
                if let account = try await HybridRuntime.account(self.api) {
                    try Task.checkCancellation()
                    self.user = account
                } else {
                    try Task.checkCancellation()
                    switch next {
                    case .settings: self.localSettings = true; self.settingsHub(); return
                    case .workspace, .newChat, .draft, .history, .thread, .rail: deviceWorkspace = true
                    case .plugins,.agents,.settingsPanel("Skills"),.settingsPanel("Vault"),.settingsPanel("Preferences"): deviceWorkspace = true
                    default: throw HybridRuntime.needsCloud
                    }
                }
            }
            catch let error as ChatFault where error.status == 401 {
                try Task.checkCancellation()
                if next == .settings || next == .settingsPanel("Vault") || next == .settingsPanel("Skills") {
                    let store = try await Task.detached { try ChatArchive(user:HybridRuntime.deviceSpace) }.value
                    try Task.checkCancellation()
                    self.archive = store
                    self.localSettings = true
                    self.destination = .settings
                    self.settingsHub()
                    if case .settingsPanel(let name) = next { self.openSettingsPanel(name) }
                } else if next == .plugins { self.showPublicConnections(restricted:false) }
                else { self.login() }
                return
            } catch where next == .settings {
                // Recovery controls must remain reachable even in Cloud Only.
                try Task.checkCancellation()
                self.localSettings = true
                self.settingsHub()
                return
            }
            try Task.checkCancellation()
            guard let id = deviceWorkspace ? HybridRuntime.deviceSpace : self.user["id"] as? String else { self.login(); return }
            guard !["REVIEW","SUSPENDED","FROZEN"].contains(self.user["status"] as? String ?? "") else {
                if next == .plugins { self.showPublicConnections(restricted:true); return }
                throw ChatFault(status:403,message:"This account cannot use chat yet.")
            }
            if self.botMode, self.draftOwner != id {
                self.draftFiles = []; self.dock.textView.text = ""; self.draftOwner = id; self.botDraftID = nil
            }
            self.watchWatermark()
            if self.temporary {
                self.archive = .temporary(user:id)
                self.dock.isUserInteractionEnabled = true
                self.showChat()
                if !self.canUsePaidEffort && ["high","ultra"].contains(self.dock.effort) {
                    self.applyEffort(self.dock.effort)
                }
                return
            }
            let local = try await Task.detached(priority:.userInitiated){ try ChatArchive(user:id) }.value
            try Task.checkCancellation(); self.vault.scope(id); self.archive = local
            self.savedDraft = ""
            self.dock.connectFiles(local,receive:self.media.receive,error:{ [weak media = self.media] in media?.error($0) })
            let unlocked = self.unlockedID
            self.unlockedID = nil
            switch next {
            case .settings: self.settingsHub()
            case .thread(let id):
                guard let selected = local.threads.first(where:{$0.id.uuidString == id && $0.deleted == nil && ($0.locked != true || $0.id == unlocked)}) else {
                    if self.inlineHome { self.leave(); return }
                    self.showHistory()
                    self.status.text = L10n.string("chat.native_workspace.conversation_unavailable", table: .chat)
                    return
                }
                self.savedDraft = try local.draft(for:selected.id)
                self.thread = selected
                self.draftFiles = self.takeAttachments(selected.id,from:local)
                self.dock.textView.text = self.savedDraft
                self.showChat()
                self.showDeskStatus()
                if let first = self.firstMessage {
                    self.firstMessage = nil
                    self.dock.textView.text = first
                    self.sendOrStop()
                }
            case .draft(let text):
                self.thread = nil
                self.dock.textView.text = text
                self.showChat()
                self.applyEffort(self.draftEffort ?? "auto")
                if self.sendOnReady {
                    self.sendOnReady = false
                    self.sendOrStop()
                }
            case .workspace,.newChat:
                if self.botMode {
                    let unsavedID = self.botDraftID.flatMap { id in
                        local.threads.contains(where: { $0.id == id }) ? nil : id
                    }
                    let bot = local.threads.first { $0.bot == true && $0.deleted == nil && $0.locked != true && $0.archived != true }
                        ?? LocalThread(id:unsavedID ?? UUID(),title:BotProfile.current.name,permitsNaming:true,bot:true)
                    self.savedDraft = try local.draft(for:bot.id)
                    self.draftFiles = self.takeAttachments(bot.id,from:local)
                    self.botDraftID = bot.id
                    self.thread = bot
                    self.dock.textView.text = self.savedDraft
                }
                else { self.thread = nil; self.dock.textView.text = "" }
                self.showChat()
            case .rail,.history:self.showHistory()
            case .settingsPanel(let page): self.destination = .settings; self.settingsPage = page; try await self.loadRoom()
            default:try await self.loadRoom()
            }
        }
    }
    func login() {
        // A sign-in can change the account. Require an explicit send after it.
        sendOnReady = false
        status.text = nil
        if case .settings = destination { settingsHub(); return }
        heading.text = nil
        rows = []
        statePanel = nil
        table.reloadData()
        awaitingLogin = true
        if view.window != nil, !isBeingPresented, !view.isHidden { presentSignIn() }
    }
    func presentSignIn() {
        guard presentedViewController == nil, view.window != nil else { return }
        let direct = awaitingLogin
        awaitingLogin = false
        let page = SignInController()
        page.modalPresentationStyle = .fullScreen
        page.modalTransitionStyle = .crossDissolve
        page.finished = { [weak self] success in
            guard let self else { return }
            if success { open(destination) }
            else if case .settings = destination { settingsHub() }
            else if botMode { onTab?("Chat") }
            else { leave() }
        }
        present(page,animated:!direct)
    }
    func startConversation() {
        guard canTalk else { return }
        view.endEditing(true); speech.stop(); replyReader.stop()
        VoiceCallPiPCoordinator.shared.presentCall(VoiceConversation(workspace:self,offerCall:true),from:self)
    }
    func textViewDidChangeSelection(_ textView:UITextView) { dock.refreshCommands(); reviewDraft() }
    func buttons(_ entries:[(String,()->Void)]) {
        clearConversationUndo()
        inboxLimit.isActive = false
        NSLayoutConstraint.deactivate(historyLayout)
        actionStart.isActive = true
        historyItems = []
        actions.arrangedSubviews.forEach{$0.removeFromSuperview()}
        for (title,action) in entries {
            let b = GlyphButton(PaletteItem.symbols[title] ?? "more",title) {
                TouchFeedback.shared.play(.expand)
                action()
            }
            b.accessibilityIdentifier = "room-"+title
            actions.addArrangedSubview(b)
        }
    }
    var canUsePaidEffort:Bool { CustomProvider.active || (LocalModel.enabled && LocalModel.selected != nil) || Self.hasPaidEffort(user) }
    static func hasPaidEffort(_ user:[String:Any]) -> Bool {
        !(user["personalPlan"] as? String ?? "").isEmpty || user["tenantPaid"] as? Bool == true || user["personalPlanGranted"] as? Bool == true || user["platformRole"] as? String == "SUPER_ADMIN"
    }
    func applyEffort(_ effort:String) {
        if !canUsePaidEffort && ["ultra","high"].contains(effort) {
            TouchFeedback.shared.play(.warning)
            dock.effort = "auto"; status.text = L10n.string("chat.effort_panel.this_effort_level_requires_a", table: .chat)
        } else {
            dock.effort = effort
            if status.text == L10n.string("chat.effort_panel.this_effort_level_requires_a", table: .chat) { status.text = nil }
        }
        updateDock()
    }
    /// The shield stands beside the field while something of this conversation is covered.
    private func showShield() {
        guard composing, let id = thread?.id else { dock.covered = 0; return }
        dock.covered = ShieldStore.shared.receipts[id]?.last?.counts.values.reduce(0,+) ?? 0
        if !temporary, ShieldStore.shared.receipts[id] == nil { Task { await ShieldStore.shared.load(id) } }
    }
    func updateDock() {
        if !composing { table.anchorLatest = false }
        // Every page is named the same way.
        if !botMode && !composing { heading.font = .face(forTextStyle:.headline) }
        if table.chatting != composing {
            table.nativeHomeFooter = inlineHome && extendRoomUnderChrome
            table.chatting = composing
            headerBlur?.isHidden = !composing
            NSLayoutConstraint.deactivate(composing ? [pageStart,pageEnd] : [transcriptStart,transcriptEnd])
            NSLayoutConstraint.activate(composing ? [transcriptStart,transcriptEnd] : [pageStart,pageEnd])
            if #available(iOS 26,*), extendRoomUnderChrome {
                // TranscriptTable already handles the floating chat controls.
                table.topEdgeEffect.isHidden = false
            }
            if !botMode {
                headerMenu?.isHidden = composing
                titleActions.isHidden = !composing || temporary
            }
            floatJump(false,animated:false)
            view.setNeedsLayout()
        }
        identityButton.isEnabled = composing
        namePlateButton.isEnabled = composing
        // Retain the registered composer while resolving the account. The
        // previous draft is parked above and the new one is not writable yet.
        let pendingBot = botMode && destination == .workspace && !composing
        dock.isHidden = !composing && !pendingBot
        if botMode {
            dock.isUserInteractionEnabled = composing
            dock.accessibilityElementsHidden = pendingBot
            voiceAvailability?(canTalk)
        }
        media.availableSlots = 8-draftFiles.count
        dock.setAttachments(draftFiles) { [weak self] i in
            guard let self, draftFiles.indices.contains(i) else { return }
            draftFiles.remove(at:i)
            updateDock()
        }
        if !draftFiles.isEmpty || dock.selectedPlugin != nil || dock.replyTo != nil { compactEntry = false }
        dock.update(editing:!compactEntry,recording:streamTask != nil)
        showShield()
        dock.action.isEnabled = !receivingElsewhere || speech.active
        if compactEntry && streamTask == nil { return }
        dock.action.accessibilityLabel = L10n.string(streamTask != nil ? "Stop reply" : "Send message", table: .common)
    }
    func textViewDidBeginEditing(_ textView:UITextView) {
        guard textView === dock.textView else { return }
        restingEdge?.isActive = false
        keyboardEdge?.isActive = true
        editingChanged?()
    }
    func textViewDidEndEditing(_ textView:UITextView) {
        dock.clearCompletion()
        guard textView === dock.textView else { return }
        keyboardEdge?.isActive = false
        restingEdge?.isActive = true
        if inlineHome && textView.text.isEmpty && draftFiles.isEmpty && dock.selectedPlugin == nil && dock.replyTo == nil {
            compactEntry = true
            updateDock()
        }
        editingChanged?()
    }
    func textViewDidChange(_ textView:UITextView) { updateDock(); reviewDraft() }
    private func reviewDraft() {
        guard composing, !temporary, streamTask == nil, !speech.active, thread?.locked != true, draftFiles.isEmpty else { dock.clearCompletion(); return }
        dock.suggest(in:thread,past:archive?.threads)
    }
    func prompt(_ title:String,value:String,message:String? = nil,secure:Bool = false,submit:@escaping(String)->Void) {
        let form = ActionPalette(title,detail:message)
        let input = form.field(title,value:value,secure:secure)
        if title == "Email" { input.keyboardType = .emailAddress }
        if ["Sign-in link","Verification code","Email","Access token","Search"].contains(title) {
            form.canSubmit = { !$0[0].trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
        }
        form.show(in:self,submit:"Done") { submit($0[0]) }
    }
    func share(_ files:[URL]) {
        present(ReplyShareController(files:files),animated:true)
    }
    // Preserve native full-swipe behavior while keeping every mutation reversible.
    func tableView(_ tableView:UITableView,canEditRowAt indexPath:IndexPath) -> Bool {
        browsing && historyItems.indices.contains(indexPath.row)
    }
    func tableView(_ tableView:UITableView,leadingSwipeActionsConfigurationForRowAt path:IndexPath) -> UISwipeActionsConfiguration? {
        conversationSwipe(path,leading:true)
    }
    func tableView(_ tableView:UITableView,trailingSwipeActionsConfigurationForRowAt path:IndexPath) -> UISwipeActionsConfiguration? {
        conversationSwipe(path,leading:false)
    }
    private func conversationSwipe(_ path:IndexPath,leading:Bool) -> UISwipeActionsConfiguration? {
        guard browsing, historyItems.indices.contains(path.row) else { return nil }
        let item = historyItems[path.row]
        let move:ConversationMove = item.deleted != nil ? .restore :
            leading ? (item.archived == true ? .unarchive : .archive) : .trash
        let id = item.id
        let action = UIContextualAction(style:move == .trash ? .destructive : .normal,title:move.title) { [weak self] _,_,complete in
            guard let self else { complete(false); return }
            do {
                try self.moveConversation(id,to:move)
                complete(true)
            } catch {
                self.status.text = error.localizedDescription
                complete(false)
            }
        }
        action.image = UIImage(icon:move.symbol)
        action.backgroundColor = move == .trash ? .systemRed : move == .archive ? .systemGreen : .systemBlue
        let config = UISwipeActionsConfiguration(actions:[action])
        config.performsFirstActionWithFullSwipe = true
        return config
    }
    private func clearConversationUndo() {
        historyUndo = nil
        historyReceipt?.close()
        historyReceipt = nil
    }
    func moveConversation(_ id:UUID,to move:ConversationMove) throws {
        guard browsing, let archive, let index = historyItems.firstIndex(where:{ $0.id == id }),
              var item = archive.threads.first(where:{ $0.id == id }), item.locked != true,
              item.updated == historyItems[index].updated, item.deleted == historyItems[index].deleted else {
            throw ChatFault(status:409,message:L10n.string("errors.chat_api.this_conversation_changed_reopen_it", table: .errors))
        }
        let revision = Date()
        let undo = ConversationUndo(id:id,archived:item.archived,deleted:item.deleted,previousUpdate:item.updated,revision:revision)
        switch move {
        case .archive: item.archived = true
        case .unarchive: item.archived = false
        case .trash: item.deleted = revision
        case .restore: item.deleted = nil
        }
        item.updated = revision
        try archive.store(item)
        clearConversationUndo()
        historyUndo = undo
        // Long-press can change the destination folder of a trashed chat in place.
        if item.deleted != nil && showingDeleted {
            showHistory()
        } else {
            let visible = table.window != nil && table.numberOfRows(inSection:0) == rows.count
            historyItems.remove(at:index)
            rows.remove(at:index)
            if visible {
                table.deleteRows(at:[IndexPath(row:index,section:0)],with:UIAccessibility.isReduceMotionEnabled ? .none : .fade)
            } else {
                table.reloadData()
            }
            status.text = nil
            refreshEmptyState()
        }
        let receipt = ConversationReceipt(move:move,undo:{ [weak self] in self?.undoConversationMove() },
                                           expire:{ [weak self] in self?.clearConversationUndo() })
        historyReceipt = receipt
        receipt.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(receipt)
        NSLayoutConstraint.activate([
            receipt.centerXAnchor.constraint(equalTo:table.centerXAnchor),
            receipt.leadingAnchor.constraint(greaterThanOrEqualTo:table.leadingAnchor,constant:16),
            receipt.trailingAnchor.constraint(lessThanOrEqualTo:table.trailingAnchor,constant:-16),
            receipt.bottomAnchor.constraint(equalTo:view.keyboardLayoutGuide.topAnchor,constant:-16)
        ])
        if !UIAccessibility.isReduceMotionEnabled {
            receipt.alpha = 0
            receipt.transform = CGAffineTransform(translationX:0,y:34).scaledBy(x:0.92,y:0.92)
            UIView.animate(withDuration:0.46,delay:0,usingSpringWithDamping:0.8,initialSpringVelocity:0,options:[.allowUserInteraction]) {
                receipt.alpha = 1
                receipt.transform = .identity
            }
        }
        UIAccessibility.post(notification:.announcement,argument:move.confirmation)
    }
    func undoConversationMove() {
        guard let undo = historyUndo else { return }
        clearConversationUndo()
        guard browsing, let archive, var item = archive.threads.first(where:{ $0.id == undo.id }),
              item.updated == undo.revision, item.locked != true else {
            status.text = L10n.string("chat.native_workspace.this_conversation_changed_reopen_it", table: .chat)
            return
        }
        item.archived = undo.archived
        item.deleted = undo.deleted
        item.updated = undo.previousUpdate
        do {
            try archive.store(item)
            showHistory()
            TouchFeedback.shared.play(.confirm)
        } catch { status.text = error.localizedDescription }
    }
    func showHistory() {
        composing = false; updateDock(); heading.text = L10n.string("chat.native_rooms.conversations", table: .chat)
        if actionStart.isActive {
            buttons([])
            let filter = ConversationFilter(frame:.zero)
            filter.changed = { [weak self] folder,term in
                guard let self else { return }
                showingArchived = folder == 1
                showingDeleted = folder == 2
                query = term
                showHistory()
                table.setContentOffset(CGPoint(x:0,y:-table.adjustedContentInset.top),animated:false)
            }
            filter.tabs.follow(table) { [weak self] point in
                // A conversation keeps its own swipe. Everywhere else the page turns.
                self?.browsing == true && self?.table.indexPathForRow(at:point) == nil
            }
            filter.newChat = { [weak self] in self?.chooseChat(.newChat) }
            actions.addArrangedSubview(filter)
            updateSidebarControls()
            actionStart.isActive = false
            NSLayoutConstraint.activate(historyLayout)
            inboxLimit.isActive = true
        }
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        let list = (archive?.threads ?? []).filter { item in
            guard item.bot != true, !item.belongsToDesk, item.locked != true, (item.deleted != nil) == showingDeleted, showingDeleted || (item.archived == true) == showingArchived else { return false }
            return term.isEmpty || item.title.localizedStandardContains(term) || item.project?.localizedStandardContains(term) == true
                || item.tags.contains { $0.localizedStandardContains(term) }
                || item.turns.contains { $0.content.localizedStandardContains(term) || $0.files.contains { $0.name.localizedStandardContains(term) } }
        }.sorted { a,b in a.pinned == b.pinned ? a.updated > b.updated : a.pinned }
        historyItems = list
        rows = list.map { item in
            let move:(ConversationMove)->Void = { [weak self] target in
                do { try self?.moveConversation(item.id,to:target) }
                catch { self?.status.text = error.localizedDescription }
            }
            let edit:((inout LocalThread)->Void)->Void = { [weak self] change in
                guard let self, var copy = archive?.threads.first(where:{ $0.id == item.id }), copy.locked != true else { return }
                change(&copy)
                copy.updated = Date()
                do {
                    try archive?.store(copy)
                    if historyUndo?.id == item.id { clearConversationUndo() }
                    showHistory()
                } catch { status.text = error.localizedDescription }
            }
            return Row(title:item.title,detail:((item.pinned ? [L10n.string("chat.native_workspace.pinned", table: .chat)] : []) + item.tags + [item.updated.formatted(date:.abbreviated,time:.shortened)]).joined(separator:" · "),action:{ [weak self] in if item.deleted == nil { self?.chooseChat(.thread(item.id.uuidString)) } else { move(.restore) } },menu:[
                PaletteItem(item.pinned ? "Unpin":"Pin"){ edit { $0.pinned.toggle() } },
                PaletteItem("Rename",icon:"pencil"){ [weak self] in self?.prompt("Rename",value:item.title){ name in edit { $0.title = name; $0.permitsNaming = false } } },
                PaletteItem(item.archived == true ? "Unarchive":"Archive",icon:"archivebox"){ move(item.archived == true ? .unarchive : .archive) },
                PaletteItem("Tags"){ [weak self] in self?.prompt("Tags",value:item.tags.joined(separator:", ")){ names in edit { $0.tags = names.components(separatedBy:",").map{$0.trimmingCharacters(in:.whitespaces)}} } },
                PaletteItem(item.deleted == nil ? "Move to Trash":"Restore",destructive:item.deleted == nil){ move(item.deleted == nil ? .trash : .restore) }
            ])
        }
        status.text = nil; table.reloadData(); refreshEmptyState()
    }
    func showChat() {
        followsTail = true
        composing = true
        if botMode {
            companion = (try? CompanionProfile.load(CompanionRuntime.primary)) ?? CompanionProfile()
            thread?.normalizeDot()
            resumeDot()
        }
        if botMode {
            let branch:Bool
            if case .thread = destination { branch = thread?.bot != true } else { branch = false }
            heading.text = branch ? BotProfile.current.name + " · " + L10n.string("chat.native_workspace.branch", table: .chat) : BotProfile.current.name
            identityButton.accessibilityValue = branch ? heading.text : nil
            namePlateButton.accessibilityValue = identityButton.accessibilityValue
        } else { heading.font = .face(forTextStyle:.headline); heading.text = temporary ? L10n.string("Incognito chat", table: .common) : (thread?.title ?? L10n.string("chat.history.new_conversation", table: .chat)) }
        buttons([])
        status.text = nil
        updateDock(); view.layoutIfNeeded(); paint(); jumpToLatest(animated:false)
    }
    func ensureThread() { if thread == nil { thread = LocalThread(title:L10n.string("chat.history.new_conversation", table: .chat),permitsNaming:true) } }
    func persist() { thread?.updated = Date(); guard let thread else { return }; do { try archive?.store(thread) } catch { status.text = error.localizedDescription } }
    func openAttachment(_ item:LocalAttachment) {
        if temporary {
            guard let bytes = try? archive?.data(for:item) else { return }
            presentAttachment(DraftFile(name:item.name,mime:item.mime,bytes:bytes))
            return
        }
        run {
            guard let archive = self.archive else { return }
            if !FileManager.default.fileExists(atPath:archive.folder.appendingPathComponent(item.id.uuidString).path) {
                try await self.vault.download(item,to:archive)
            }
            if item.mime.hasPrefix("image/") {
                self.presentAttachment(DraftFile(name:item.name,mime:item.mime,bytes:try archive.data(for:item)))
            } else { self.preview(try archive.export(item)) }
        }
    }
    private var shouldFollow:Bool {
        followsTail && !table.isDragging && !table.isDecelerating &&
            (((try? archive?.preferences())?["follow"] as? Bool) ?? true)
    }

    func cite(_ source:LocalThread) {
        guard let turn = source.citationTurn else { return }
        quote(turn,sourceTitle:source.title)
    }
    /// Several messages become one quotation, in the order they were said.
    func cite(_ source:LocalThread,_ turns:[LocalTurn]) {
        guard let first = turns.first else { return }
        guard turns.count > 1 else { quote(first,sourceTitle:source.title); return }
        var joined = first
        joined.deviceOnly = turns.contains { $0.deviceOnly == true } ? true : nil
        let share = 1160 / turns.count
        joined.content = turns.map { $0.displayName + ": " + String($0.excerpt.prefix(max(60,share - 12))) }.joined(separator:"\n")
        quote(joined,sourceTitle:source.title)
    }

    private func quote(_ turn:LocalTurn,sourceTitle:String? = nil) {
        let source = String(turn.excerpt.prefix(1200))
        guard !source.isEmpty else { return }
        compactEntry = false
        endRevision()
        dock.replyTo = QuotedReply(id:turn.id,name:sourceTitle ?? (botMode && turn.role != "user" ? BotProfile.current.name : turn.displayName),
            text:source,local:turn.deviceOnly == true || archive?.attachments.owner == HybridRuntime.deviceSpace)
        updateDock()
        dock.textView.becomeFirstResponder()
    }

    /// Every message but the reply still being written.
    private func canReact(_ turn:LocalTurn) -> Bool {
        streamTask == nil || turn.role == "user" || turn.id != thread?.turns.last?.id
    }

    /// An unfinished reply is never written to the archive.
    private func settled(_ thread:LocalThread) -> LocalThread {
        var copy = thread
        if streamTask != nil, copy.turns.last?.role == "assistant" { copy.turns.removeLast() }
        return copy
    }

    private func changeMessage(_ id:UUID, threadID:UUID, reaction:String? = nil) {
        guard canTalk || (reaction != nil && composing && !receivingElsewhere), let archive, var changed = thread, changed.id == threadID,
              let index = changed.turns.firstIndex(where:{ $0.id == id }), canReact(changed.turns[index]) else { return }
        do {
            if let reaction {
                changed.turns[index].toggleReaction(reaction)
            } else {
                try changed.removeMessage(id)
            }
            changed.updated = Date()
            try archive.store(settled(changed))
        } catch {
            status.text = Self.readableError(error)
            return
        }
        let path = IndexPath(row:index,section:0)
        var handoff:MessageDust.Handoff?
        if reaction == nil {
            replyReader.stop()
            if let cell = table.cellForRow(at:path) as? TurnCell {
                handoff = MessageDust.scatter(cell.messageView,in:table)
            }
            if !botMode && !temporary { heading.text = changed.title }
        }
        thread = changed
        // An added reaction ticks when it lands on its badge.
        if reaction == nil { TouchFeedback.shared.play(.delete) }
        else if changed.turns[index].reaction == nil || UIAccessibility.isReduceMotionEnabled { TouchFeedback.shared.play(.reaction) }
        if reaction != nil {
            rows[index] = messageRow(changed.turns[index],index:index)
            if changed.turns[index].reaction == nil, changed.turns[index].dotReaction == nil,
               let badge = (table.cellForRow(at:path) as? TurnCell)?.reactionBadge {
                // Keep the actual glass surface alive until the exit finishes.
                // A snapshot of live glass loses its backdrop when the cell reloads.
                guard let strip = badge.superview else { table.reloadRows(at:[path],with:.none); return }
                badge.isUserInteractionEnabled = false
                // Animate outside UIButton's highlight / glass transition. Keep
                // the final keyframe until UIKit has actually displayed it.
                let reduced = UIAccessibility.isReduceMotionEnabled
                let collapse = CAKeyframeAnimation(keyPath:"transform")
                let pivot = badge.center.x - strip.bounds.midX
                collapse.values = [1.0,1.09,0.94,0.48,0.14,0.001].map { scale -> NSValue in
                    let move = CATransform3DMakeTranslation(pivot*(1-scale),-5*(1-scale),0)
                    return NSValue(caTransform3D:CATransform3DScale(move,scale,scale,1))
                }
                collapse.keyTimes = [0,0.20,0.35,0.63,0.84,1]
                collapse.calculationMode = .cubic
                let fade = CAKeyframeAnimation(keyPath:"opacity")
                fade.values = reduced ? [1,0] : [1,1,0.74,0]
                fade.keyTimes = reduced ? [0,1] : [0,0.58,0.83,1]
                let exit = CAAnimationGroup()
                exit.duration = reduced ? 0.16 : 0.34
                collapse.duration = exit.duration
                fade.duration = exit.duration
                exit.animations = reduced ? [fade] : [collapse,fade]
                exit.fillMode = .forwards
                exit.isRemovedOnCompletion = false
                CATransaction.begin()
                CATransaction.setCompletionBlock {
                    MainActor.assumeIsolated { [weak self] in
                        guard let self, composing, thread?.id == threadID,
                              let row = thread?.turns.firstIndex(where:{ $0.id == id }),
                              thread?.turns[row].reaction == nil, row < table.numberOfRows(inSection:0) else { return }
                        guard let cell = table.cellForRow(at:IndexPath(row:row,section:0)) as? TurnCell,
                              cell.reactionBadge?.superview === strip else { return }
                        let follow = shouldFollow
                        table.removeReaction(at:IndexPath(row:row,section:0)) {
                            if follow { jumpToLatest(animated:false) }
                        }
                    }
                }
                strip.layer.add(exit,forKey:"reaction-exit")
                CATransaction.commit()
                return
            }
            table.reloadRows(at:[path],with:.none)
            if shouldFollow { jumpToLatest(animated:false) }
        } else {
            rows = changed.turns.enumerated().map { messageRow($0.element,index:$0.offset) }
            table.closeMessageGap(at:index,after:handoff)
            refreshEmptyState()
        }
    }

    private func askToRemove(_ turn:LocalTurn,threadID:UUID) {
        guard streamTask == nil, threadID == thread?.id, presentedViewController == nil else { return }
        let alert = UIAlertController(title:L10n.string("chat.native_workspace.delete_message", table: .chat),
            message:L10n.string("chat.native_workspace.this_message_will_be_removed", table: .chat),preferredStyle:.alert)
        alert.addAction(UIAlertAction(title:L10n.string("chat.native_workspace.cancel", table: .chat),style:.cancel))
        alert.addAction(UIAlertAction(title:L10n.string("chat.native_workspace.delete", table: .chat),style:.destructive) { [weak self] _ in
            self?.changeMessage(turn.id,threadID:threadID)
        })
        present(alert,animated:true)
    }

    private weak var messageActions:MessageActions?
    /// The ribbon drops in when a message is saved and lifts away when it is not.
    private func openSources(_ turn:LocalTurn) {
        guard let sources = turn.sources, presentedViewController == nil else { return }
        SourceDesk.show(sources,cited:Citations.used(in:turn.content),from:self)
    }
    /// The numbers in an answer, and the links in it.
    func open(_ link:URL) {
        guard link.scheme == CitationInk.scheme else { UIApplication.shared.open(link); return }
        guard let turn = thread?.turns.first(where:{ $0.id.uuidString.lowercased() == link.host()?.lowercased() }) else { return }
        let ids = link.path().dropFirst().split(separator:",").compactMap { Int($0) }, picked = (turn.sources ?? []).filter { ids.contains($0.id) }
        TouchFeedback.shared.play(.detent)
        if picked.count == 1 { SourceDesk.open(picked[0],from:self) } else if !picked.isEmpty { SourceDesk.show(picked,cited:ids,from:self) }
    }
    private func replace(_ act:TurnAct,in id:UUID) {
        guard let i = thread?.turns.firstIndex(where:{ $0.id == id }), let at = thread?.turns[i].acts?.firstIndex(where:{ $0.id == act.id }) else { return }
        thread?.turns[i].acts?[at] = act
        persist()
        paint()
    }
    func toggleBookmark(_ id:UUID) {
        guard let i = thread?.turns.firstIndex(where:{ $0.id == id }) else { return }
        thread?.turns[i].bookmarked.toggle()
        TouchFeedback.shared.play(.bookmark)
        persist()
        if thread?.turns[i].bookmarked == true {
            BookmarkMark.fresh.insert(id)
            UIAccessibility.post(notification:.announcement,argument:L10n.string("chat.transcript.bookmarked", table: .chat))
            paint()
        } else {
            let marks = table.visibleCells.compactMap { ($0 as? TurnCell)?.bookmarkMark(id) }
            guard let mark = marks.first else { paint(); return }
            mark.leave { [weak self] in self?.paint() }
        }
    }
    private func dismissMessageActions() { messageActions?.detach() }

    private func presentMessageActions(_ index:Int) {
        guard composing, let thread, thread.turns.indices.contains(index), rows.indices.contains(index),
              let cell = table.cellForRow(at:IndexPath(row:index,section:0)) as? TurnCell,
              let menu = rows[index].menu, messageActions == nil else { return }
        let turn = thread.turns[index]
        let stage = outermost
        let source = cell.messageView.convert(cell.messageView.bounds,to:stage.view)
        let overlay = MessageActions(turn:turn,actions:menu,source:source,react:cell.onReaction,content:LiftedMessage(turn:turn,cell:cell))
        func current() -> TurnCell? {
            guard let row = self.thread?.turns.firstIndex(where:{ $0.id == turn.id }), row < table.numberOfRows(inSection:0) else { return nil }
            table.layoutIfNeeded()
            return table.cellForRow(at:IndexPath(row:row,section:0)) as? TurnCell
        }
        overlay.reactionTarget = { [weak self] in self == nil ? nil : current()?.reactionIcon }
        overlay.original = { [weak self] in self == nil ? nil : current()?.messageView }
        messageActions = overlay
        overlay.show(in:stage)
    }

    /// Dot reads the message first. A plain signal lands while Dot is still
    /// writing; a subtler one waits for the reply and the private model.
    private func considerReaction(_ threadID:UUID,_ id:UUID,afterReply:Bool) {
        guard botMode, !temporary, let thread, thread.id == threadID, let index = thread.turns.firstIndex(where:{ $0.id == id }) else { return }
        let heard = Array(thread.turns[...index])
        switch DotReaction.consider(heard) {
        case .none: return
        case .react(let emoji):
            guard !afterReply else { return }
            Task { [weak self] in
                try? await Task.sleep(for:.milliseconds(Int.random(in:800...1300)))
                self?.addDotReaction(emoji,to:id,in:threadID)
            }
        case .ask:
            guard afterReply else { return }
            let history = WritingPolicy.context(LocalThread(title:"",turns:Array(heard.dropLast().suffix(2))))
            Task { [weak self] in
                guard let answer = try? await WritingPolicy.infer("reaction",DotReaction.instruction,history,String(heard[index].content.prefix(280))),
                      let emoji = DotReaction.parse(answer) else { return }
                self?.addDotReaction(emoji,to:id,in:threadID)
            }
        }
    }

    private func addDotReaction(_ emoji:String,to id:UUID,in threadID:UUID) {
        guard thread?.id == threadID, let index = thread?.turns.firstIndex(where:{ $0.id == id }),
              thread?.turns[index].dotReaction == nil else { return }
        thread?.turns[index].dotReaction = emoji
        if let thread { try? archive?.store(settled(thread)) }
        guard composing, messageActions == nil, index < table.numberOfRows(inSection:0) else { return }
        paintDelta(index)
        table.layoutIfNeeded()
        guard view.window != nil, !view.isHidden,
              let icon = (table.cellForRow(at:IndexPath(row:index,section:0)) as? TurnCell)?.dotIcon, let badge = icon.superview else { return }
        TouchFeedback.shared.play(.reaction)
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        icon.play()
        badge.transform = CGAffineTransform(scaleX:0.01,y:0.01)
        UIView.animate(withDuration:0.4,delay:0,usingSpringWithDamping:0.656,initialSpringVelocity:0,options:[.allowUserInteraction]) { badge.transform = .identity }
        ReactionBurst.play(icon.index,at:badge.convert(CGPoint(x:badge.bounds.midX,y:badge.bounds.midY),to:view),in:view,large:false)
    }

    private func messageRow(_ turn:LocalTurn,index:Int) -> Row {
        var commands:[PaletteItem] = []
        if !turn.excerpt.isEmpty {
            commands.append(PaletteItem("Copy") { [weak self] in
                UIPasteboard.general.string = turn.excerpt
                TouchFeedback.shared.play(.copy)
                if let host = self?.view { TideNotice.show("Copied",symbol:"checkmark.circle.fill",in:host) }
            })
            commands.append(PaletteItem("Quote",icon:"text.quote") { [weak self] in self?.quote(turn) })
            commands.append(PaletteItem(turn.bookmarked ? "Remove bookmark":"Bookmark") { [weak self] in
                self?.toggleBookmark(turn.id)
            })
            if turn.role == "assistant", !turn.content.isEmpty, turn.failed != true,
               streamTask == nil || turn.id != thread?.turns.last?.id {
                commands.append(PaletteItem("Share") { [weak self] in self?.shareReply(turn.content) })
                commands.append(PaletteItem("Read aloud",icon:"speaker.wave.2") { [weak self] in
                    guard let self else { return }
                    speech.stop()
                    let markdown = MessageMarkdown.render(turn.content, cacheable: !temporary && thread?.locked != true)
                    replyReader.toggle(turn.id,text:String(markdown.characters))
                })
                commands.append(PaletteItem("Search the web",icon:"globe") { [weak self] in self?.searchReply(turn) })
            } else {
                commands.append(PaletteItem("Share") { [weak self] in self?.shareReply(turn.excerpt) })
            }
        }
        if streamTask != nil, turn.id == thread?.turns.last?.id, AIActivity.shared.control != nil {
            let held = AIActivity.shared.held
            commands.append(PaletteItem(aiText(held ? "Go on" : "Pause"),icon:held ? "play" : "pause") { AIActivity.shared.hold(!held); TouchFeedback.shared.play(.detent) })
        }
        if streamTask == nil, turn.role == "assistant", index > 0, thread?.turns[index - 1].role == "user", AIHub.shared.state.providers.contains(where:\.isOn) {
            commands.append(PaletteItem(aiText("Ask other models"),icon:"person.2") { [weak self] in self?.askOthers(turn.id) })
        }
        if streamTask == nil {
            if isDesk {
                // Its place in the project is fixed. A copy would belong nowhere.
            } else if thread?.bot != true {
                commands.append(PaletteItem("Branch") { [weak self] in self?.fork(index:index,edit:false) })
                commands.append(PaletteItem(turn.role == "user" ? "Edit":"Regenerate") { [weak self] in self?.fork(index:index,edit:true) })
            } else if canRevise(index) {
                // Dot is one continuous conversation. Only its latest exchange
                // can change, and it changes in place.
                commands.append(PaletteItem(turn.role == "user" ? "Edit":"Regenerate") { [weak self] in
                    if turn.role == "user" { self?.revise(turn.id) } else { self?.retryLast(turn.id) }
                })
            }
        }
        commands += turn.files.map { item in PaletteItem(item.name,icon:"doc") { [weak self] in self?.openAttachment(item) } }
        if streamTask == nil, let threadID = thread?.id {
            commands.append(PaletteItem("Delete",icon:"trash",destructive:true) { [weak self] in
                self?.askToRemove(turn,threadID:threadID)
            })
        }
        return Row(title:turn.content,detail:turn.displayName,menu:commands)
    }

    func paint() {
        if let last = thread?.turns.last { recordArrival(last) }
        rows = (thread?.turns ?? []).enumerated().map { messageRow($0.element,index:$0.offset) }
        refreshEmptyState()
        table.reloadData()
        if shouldFollow { jumpToLatest(animated:false) }
        flight?.reconcile()
    }
    private func paintDelta(_ index:Int) {
        guard rows.indices.contains(index),let turn = thread?.turns[index] else { return }
        recordArrival(turn)
        rows[index] = messageRow(turn,index:index)
        let path = IndexPath(row:index,section:0)
        let follow = shouldFollow
        UIView.performWithoutAnimation {
            table.reloadRows(at:[path],with:.none)
            if follow { jumpToLatest(animated:false) }
        }
    }

    // Keep receiving tokens while a long Markdown response is parsed. Only
    // one paint may be in flight. A later delta takes the latest snapshot.
    private func scheduleDelta(_ index: Int, ticket: UUID) {
        guard markdownWork == nil, let turn = thread?.turns[index] else { return }
        guard formatsMarkdown, turn.content.utf8.count > 1024 else {
            markdownStream = MessageMarkdown.Stream()
            streamedMarkdown = nil
            paintDelta(index)
            return
        }
        let renderer = markdownStream
        markdownWork = Task { [weak self] in
            let (next, text) = await renderer.background(turn.content)
            guard let self, !Task.isCancelled, generation == ticket, streamTask != nil,
                  thread?.turns.last?.id == turn.id else { return }
            markdownWork = nil
            markdownStream = next
            streamedMarkdown = (turn.id, text)
            paintDelta(index)
        }
    }

    private func endMarkdownStream() {
        markdownWork?.cancel()
        markdownWork = nil
        markdownStream = MessageMarkdown.Stream()
        streamedMarkdown = nil
    }

    deinit { networkMonitor?.cancel(); recoveryTimer?.cancel() }
    private var recoveryTimer:Task<Void,Never>?
    private var networkMonitor:NWPathMonitor?
    private static let recoveryLog = Logger(subsystem:"xythera.chat",category:"DotDelivery")
    private static var claims = Set<UUID>()
    private func monitorDot() {
        guard networkMonitor == nil else { return }
        NotificationCenter.default.addObserver(self,selector:#selector(resumeDot),name:UIApplication.didBecomeActiveNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(resumeDot),name:ModelTransfers.changed,object:nil)
        let monitor = NWPathMonitor()
        networkMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            if path.status == .satisfied { Task { @MainActor in self?.resumeDot() } }
        }
        monitor.start(queue:DispatchQueue(label:"Dot.Connectivity"))
    }
    @objc private func resumeDot() {
        recoveryTimer?.cancel()
        guard botMode,!temporary,composing,streamTask == nil,!receivingElsewhere,
              let thread,thread.bot == true,thread.deleted == nil,thread.archived != true,thread.locked != true,
              let last = thread.turns.last,let state = last.delivery,!state.cancelled,
              state.provider == CustomProvider.selected,!Self.claims.contains(thread.id) else { return }
        monitorDot()
        guard state.attempts < 10 else { return }
        if let dot = state.dot,let owner = archive?.attachments.owner,DotCloud.target(owner) != dot { return }
        let wait = state.retryAfter.timeIntervalSinceNow
        if wait > 0 {
            recoveryTimer = Task { [weak self] in
                do { try await Task.sleep(for:.seconds(min(1800,wait))) } catch { return }
                self?.resumeDot()
            }
            return
        }
        guard UIApplication.shared.applicationState == .active,
              let saved = try? archive?.latestThreads().first(where:{$0.id == thread.id}),
              saved.updated == thread.updated,saved.turns.last?.id == last.id else { return }
        reply(retrying:true)
    }

    @objc private func replyTypeChanged() {
        if composing { table.reloadData() }
    }

    @objc private func engineChanged() {
        speech.stop()
        if streamTask != nil { streamTask?.cancel() } else { resumeDot() }
    }

    private func interruptStream() {
        endMarkdownStream()
        streamTask?.cancel()
        streamTask = nil
        if let index = thread?.turns.indices.last,thread?.turns[index].role == "assistant" {
            if botMode { thread?.turns.removeLast() }
            else { thread?.turns[index].failed = true }
        }
        persist()
    }

    /// The question before this reply, for more than one model. One of their answers can take its place.
    private func askOthers(_ id:UUID) {
        guard let thread, let index = thread.turns.firstIndex(where:{ $0.id == id }), index > 0 else { return }
        let before = thread.turns.prefix(index - 1).suffix(24).filter { !$0.content.isEmpty && $0.failed != true }.map { AIMessage($0.role == "user" ? .user : .assistant,$0.content) }
        let place = thread.id
        ProvidersRoom.several(self,question:thread.turns[index - 1].content,before:Array(before),conversation:thread.id) { [weak self] text in
            guard let self, streamTask == nil, self.thread?.id == place, let now = self.thread?.turns.firstIndex(where:{ $0.id == id }) else { return }
            self.thread?.turns[now].content = text; self.thread?.turns[now].failed = nil
            persist(); paint()
        }
    }
    private func retryLast(_ id:UUID) {
        guard !receivingElsewhere, streamTask == nil, let last = thread?.turns.last, last.id == id, last.role == "assistant" else { return }
        if !last.excerpt.isEmpty, thread?.bot != true, !isDesk {
            guard var copy = thread, let archive else { return }
            copy.id = UUID()
            copy.bot = nil
            copy.title += " · " + L10n.string("chat.native_workspace.interrupted", table: .chat)
            do { try archive.store(copy) }
            catch { status.text = Self.readableError(error); return }
        }
        thread?.turns.removeLast()
        status.text = nil
        reply(retrying:true)
    }

    private func canRevise(_ index:Int) -> Bool {
        guard let turns = thread?.turns, turns.indices.contains(index) else { return false }
        if turns[index].role == "assistant" { return index == turns.count - 1 }
        return !turns[(index+1)...].contains { $0.role == "user" }
    }

    /// Dot's message under edit, with the draft it displaced. The strip above
    /// the composer shows this state. Closing the strip ends it.
    private var revision:(id:UUID,reply:QuotedReply?,text:String,files:[DraftFile])?
    private var revising:UUID? { revision.flatMap { dock.replyTo?.id == $0.id ? $0.id : nil } }

    private func restoreDraft(_ text:String,_ files:[DraftFile]) {
        dock.selectedPlugin = nil
        dock.textView.text = text
        draftFiles = files
        updateDock()
    }

    /// Leave an unsent edit and bring back the draft it displaced.
    private func endRevision() {
        let old = revising == nil ? nil : revision
        revision = nil
        guard let old else { return }
        dock.replyTo = nil
        restoreDraft(old.text,old.files)
    }

    func revise(_ id:UUID) {
        guard streamTask == nil, !receivingElsewhere, let archive,
              let index = thread?.turns.firstIndex(where:{ $0.id == id }), canRevise(index),
              let turn = thread?.turns[index], turn.role == "user" else { return }
        let files:[DraftFile]
        do { files = try turn.files.map { DraftFile(name:$0.name,mime:$0.mime,bytes:try archive.data(for:$0)) } }
        catch { status.text = L10n.string("chat.native_workspace.open_the_attachment_to_download", table: .chat); return }
        if revising == nil { revision = (id,turn.replyTo,dock.textView.text ?? "",draftFiles) }
        compactEntry = false
        dock.replyTo = QuotedReply(id:id,name:L10n.string("Edit", table: .common),text:turn.previewLine,local:turn.replyTo?.local == true)
        dock.onReplyCleared = { [weak self] cleared in
            guard let self, let old = revision, old.id == cleared else { return }
            revision = nil
            restoreDraft(old.text,old.files)
        }
        dock.selectedPlugin = turn.plugin.flatMap(ComposerPlugin.init(rawValue:))
        dock.textView.text = turn.content
        draftFiles = files
        updateDock()
        dock.textView.becomeFirstResponder()
    }

    func fork(index:Int,edit:Bool) {
        guard thread?.bot != true, streamTask == nil,let original = thread, original.turns.indices.contains(index) else { return }
        let selected = original.turns[index]
        let editing = edit && selected.role == "user"
        var files:[DraftFile] = []
        if editing {
            do {
                files = try selected.files.map { item in
                    guard let archive else { throw VaultFormat.invalid }
                    return DraftFile(name:item.name,mime:item.mime,bytes:try archive.data(for:item))
                }
            } catch {
                status.text = L10n.string("chat.native_workspace.open_the_attachment_to_download", table: .chat)
                return
            }
        }
        saveCurrentDraft()
        var branch = original
        branch.bot = nil
        branch.id = UUID()
        branch.title += " · " + L10n.string("chat.native_workspace.branch", table: .chat)
        branch.turns = Array(original.turns.prefix(index+(edit ? 0 : 1)))
        branch.updated = Date()
        do { try archive?.store(branch) }
        catch { status.text = Self.readableError(error); return }
        parkAttachments()
        draftFiles = []
        dock.textView.text = ""
        thread = branch
        media.invalidatePending()
        destination = .thread(branch.id.uuidString)
        savedDraft = ""
        dock.replyTo = editing ? selected.replyTo : nil
        dock.selectedPlugin = editing ? selected.plugin.flatMap(ComposerPlugin.init(rawValue:)) : nil
        if editing {
            compactEntry = false
            dock.textView.text = selected.content
            draftFiles = files
        }
        showChat()
        if editing { dock.textView.becomeFirstResponder() }
        if edit && selected.role == "assistant" { reply(retrying:true) }
    }
    func sendOrStop(voice:Bool = false, voiceEvidence: AudioIntelligenceContext = .unknown) {
        if speech.active { speech.stop(); return }
        if let streamTask {
            if botMode,let indices = thread?.pendingDot {
                let active = thread?.turns.last(where: { $0.role == "user" })?.delivery?.dot
                let group = indices.filter { thread?.turns[$0].delivery?.dot == active }
                let runs = Set(group.compactMap { thread?.turns[$0].delivery?.run })
                for i in group { thread?.turns[i].delivery?.cancelled = true }
                for run in runs {
                    Task { [api] in _ = try? await api.json("dots/runs/\(run.uuidString)/cancel","POST",[:]) }
                }
                if var checkpoint = thread,checkpoint.turns.last?.role == "assistant" {
                    checkpoint.turns.removeLast()
                    try? archive?.store(checkpoint)
                }
            }
            streamTask.cancel(); TouchFeedback.shared.play(.cancel); return
        }
        guard !receivingElsewhere, let archive else { return }
        guard dock.photoGuide.check(draftFiles, in: dock, owner: archive.attachments.owner) else {
            departure?.finish()
            departure = nil
            return
        }
        let text = dock.textView.text ?? ""
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || !draftFiles.isEmpty else { return }
        do {
            let asksForPicture = dock.selectedPlugin == nil && draftFiles.isEmpty && dock.replyTo == nil && canCreateImages && ImageRequest.matches(text)
            let tool = asksForPicture ? .image : dock.selectedPlugin
            if tool != nil && text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { return }
            let lesson = tool == .study ? thread?.turns.last?.lesson : nil
            let sendFromHome:Bool
            if case .draft = destination { sendFromHome = inlineHome } else { sendFromHome = false }
            let localPhoto = draftFiles.contains(where: \.isImage) && dock.photoGuide.selection?.onDevice == true
            // An edited Dot message takes the place of the original and its reply.
            let edited = revising == nil ? nil : revision
            var base = thread
            if let edited, let index = base?.turns.firstIndex(where:{ $0.id == edited.id }) {
                base?.turns.removeSubrange(index...)
            }
            let next = try archive.appending(text,files:draftFiles,to:base,plugin:tool?.rawValue,lesson:lesson,
                                             replyTo:edited == nil ? dock.replyTo : edited?.reply,localPhoto:localPhoto)
            revision = nil
            flight?.finish()
            view.layoutIfNeeded()
            if let departure, let turn = next.turns.last {
                departure.retarget(turn.id)
                flight = departure
                self.departure = nil
            } else {
                if !sendFromHome { TouchFeedback.shared.play(.send) }
                flight = next.turns.last.flatMap { MessageFlight(turn:$0,dock:dock,table:table,host:view) }
            }
            dock.replyTo = nil
            dock.selectedPlugin = nil
            // The first spoken send promotes this draft to a thread. It is
            // still the same conversation, unlike loading an existing thread.
            attachingVoiceDraft = voice && thread == nil
            thread = next
            attachingVoiceDraft = false
            if !botMode && !temporary { heading.text = next.title }
            if case .draft(let original) = destination { onDraftTransferred?(original) }
            destination = .thread(next.id.uuidString)
            media.invalidatePending()
            draftFiles = []
            dock.textView.text = ""
            if inlineHome { dock.textView.resignFirstResponder() }
            if inlineHome { compactEntry = true }
            status.text = nil
            do {
                try archive.saveDraft("",for:next.id)
                savedDraft = ""
            } catch { status.text = L10n.string("chat.native_workspace.couldn_t_save_this_draft", table: .chat) }
            reply(voice:voice, voiceEvidence:voiceEvidence)
            // A failed queue claim still leaves a durably appended local turn.
            if streamTask == nil { updateDock(); paint() }
            view.layoutIfNeeded()
            flight?.launch()
        } catch { status.text = error.localizedDescription }
    }
    /// Said from somewhere else in the app, such as the computer that is being watched. What the Dot is writing ends first,
    /// and what the person had begun to write here stays as it is.
    func tell(_ text:String) async -> Bool {
        guard archive != nil, !receivingElsewhere, !text.isEmpty else { return false }
        if speech.active { speech.stop() }
        if streamTask != nil { sendOrStop() }
        for _ in 0..<60 where streamTask != nil { try? await Task.sleep(for:.milliseconds(50)) }
        guard streamTask == nil else { return false }
        let words = dock.textView.text ?? "", files = draftFiles, before = thread?.turns.count ?? 0
        draftFiles = []; dock.textView.text = text
        sendOrStop()
        let sent = streamTask != nil || (thread?.turns.count ?? 0) > before
        dock.textView.text = words; draftFiles = files
        updateDock()
        return sent
    }
    private var dotProcessing = false
    private var eventCursor:[String:Int64] = [:]
    private func processCloud(_ dot:String,ids:Set<UUID>,ticket:UUID) async throws {
        guard let archive,let owner = archive.attachments.owner,let original = thread,
              DotCloud.target(owner) == dot, !HybridRuntime.requiresDevice,
              try await api.json("auth/me")["id"] as? String == owner else { throw HybridRuntime.needsCloud }
        func checkpoint() throws {
            guard var copy = thread,generation == ticket,copy.turns.last?.role == "assistant" else { throw CancellationError() }
            copy.turns.removeLast()
            try archive.store(copy)
        }
        var latest:UUID?
        for i in original.pendingDot where ids.contains(original.turns[i].id) {
            let input = original.turns[i]
            try Task.checkCancellation()
            guard generation == ticket,input.deviceOnly != true,input.replyTo?.local != true,
                  input.files.isEmpty,DotCloud.target(owner) == dot else { throw CancellationError() }
            if let run = input.delivery?.run { latest = run; continue }
            let body:Object = ["conversationId":original.id.uuidString,"dotId":dot,
                               "requestId":input.id.uuidString,"task":input.inferenceText]
            try await ShieldLine.permit([input.inferenceText],to:"Dot")
            guard generation == ticket,!Task.isCancelled else { throw CancellationError() }
            let result = try await api.json("dots/runs","POST",body)
            guard let run = (result["id"] as? String).flatMap(UUID.init(uuidString:)) else { throw URLError(.cannotParseResponse) }
            guard generation == ticket,!Task.isCancelled else { throw CancellationError() }
            thread?.turns[i].delivery?.run = run
            latest = run
            try checkpoint()
            paintDelta(i)
        }
        guard let run = latest else { throw URLError(.badServerResponse) }
        for poll in 0..<5 {
            if poll > 0 { try await Task.sleep(for:.seconds(2)) }
            try Task.checkCancellation()
            let state = try await api.json("dots/runs/\(run.uuidString)")
            guard generation == ticket,!Task.isCancelled,let index = thread?.turns.indices.last else { throw CancellationError() }
            if let page = try? await DotCloud.activity(api,dot:dot,after:eventCursor[dot] ?? 0) {
                guard generation == ticket,!Task.isCancelled else { throw CancellationError() }
                eventCursor[dot] = page.cursor
                companion.presence = page.presence
                companion.receipts = page.receipts
                for event in page.events where event.type == "read" && page.receipts {
                    guard let id = event.requestId, ids.contains(id),let i = thread?.turns.firstIndex(where:{$0.id == id}),
                          thread?.turns[i].delivery?.run == event.runId else { continue }
                    thread?.turns[i].dotReadAt = DotCloud.time(event.createdAt)
                    paintDelta(i)
                }
                try checkpoint()
            }
            guard generation == ticket,!Task.isCancelled else { throw CancellationError() }
            dotProcessing = state["status"] as? String == "running"
            paintDelta(index)
            switch state["status"] as? String {
            case "completed":
                guard let answer = state["result"] as? String,!answer.isEmpty else { throw URLError(.zeroByteResource) }
                let query = original.turns.last(where: { ids.contains($0.id) })?.inferenceText ?? ""
                thread?.turns[index].content = DotContext.reply(answer, to: query)
                return
            case "cancelled","failed":
                for i in original.pendingDot where ids.contains(original.turns[i].id) {
                    thread?.turns[i].delivery?.cancelled = true
                }
                throw CancellationError()
            default: break
            }
        }
        // A still-queued run belongs to the worker. Reconcile it by ID; never enqueue it again.
        throw URLError(.resourceUnavailable)
    }
    func reply(retrying:Bool = false, voice:Bool = false, voiceEvidence: AudioIntelligenceContext = .unknown) {
        guard var current = thread,streamTask == nil else { return }
        let ticket = generation
        dotProcessing = false
        let route = current.turns.last?.delivery?.dot
        let photoModel = current.turns.last?.files.contains(where: \.isPhoto) == true ? dock.photoGuide.selection : nil
        var pending = Set<UUID>()
        if botMode,!temporary,current.turns.last?.delivery?.cancelled == false {
            guard let archive, Self.claims.insert(current.id).inserted else { return }
            recoveryTimer?.cancel()
            for i in current.pendingDot where current.turns[i].delivery?.provider == CustomProvider.selected && current.turns[i].delivery?.dot == route {
                current.turns[i].delivery?.claim(now:Date())
                pending.insert(current.turns[i].id)
            }
            current.updated = Date()
            do { try archive.store(current) } catch {
                Self.claims.remove(current.id)
                Self.recoveryLog.error("Queue checkpoint refused")
                return
            }
            thread = current
            current = current.mergedDotRequest(pending)
        }
        if !botMode || !retrying { followsTail = true }
        thread?.turns.append(LocalTurn(role:"assistant",content:"",deviceOnly:current.turns.last?.deviceOnly,plugin:current.turns.last?.plugin))
        writing?.invalidate()
        dock.clearCompletion()
        replyEffort = botMode && !temporary ? DotGenome(BotProfile.current.dna)?.preferredEffort(dock.effort) ?? dock.effort : dock.effort
        activeAnswer = thread?.turns.last?.id
        arrival = nil
        if retrying && !botMode { TouchFeedback.shared.play(.retry) }
        if !retrying, let heard = current.turns.last, heard.role == "user" { considerReaction(current.id,heard.id,afterReply:false) }
        var receivedText = false
        endMarkdownStream()
        streamTask = Task {
            var complete = false
            defer {
                if !pending.isEmpty { Self.claims.remove(current.id) }
                if generation == ticket {
                    if botMode {
                        if complete {
                            for i in thread?.pendingDot ?? [] {
                                guard let id = thread?.turns[i].id,pending.contains(id) else { continue }
                                thread?.turns[i].delivery = nil
                            }
                        } else if thread?.turns.last?.role == "assistant",thread?.turns.last?.failed != true { thread?.turns.removeLast() }
                    }
                    endMarkdownStream(); streamTask = nil; persist(); paint(); updateDock()
                    activeAnswer = nil
                    if complete || !botMode {
                        if writing == nil { writing = ConversationWriting() }
                        writing?.nameIfNeeded(self)
                    }
                    if !complete { resumeDot() }
                    if complete,botMode,!temporary,!Task.isCancelled,let thread,archive?.attachments.owner == HybridRuntime.deviceSpace,
                       !CustomProvider.active,
                       (view.window == nil || view.isHidden || presentedViewController != nil || view.window?.windowScene?.activationState != .foregroundActive) {
                        DeviceDotNotice.post(thread)
                    }
                    if complete,botMode,!temporary,!Task.isCancelled,let thread,
                       let assistantTurn = thread.turns.last,assistantTurn.role == "assistant",
                       let userTurn = thread.turns.dropLast().last(where:{ $0.role == "user" }) {
                        considerReaction(thread.id,userTurn.id,afterReply:true)
                        let profile = BotProfile.current
                        Task { @MainActor in
                            await DotJournalPipeline.shared.ingestConversationTurn(
                                threadId:thread.id,
                                userTurn:userTurn,
                                assistantTurn:assistantTurn,
                                profile:profile
                            )
                        }
                    }
                }
            }
            do {
                if let input = current.turns.last, let kind = input.plugin {
                    // If the process exits mid-request the saved turn remains retryable.
                    if let index = thread?.turns.indices.last {
                        thread?.turns[index].failed = true
                        persist()
                        thread?.turns[index].failed = nil
                    }
                    try await runInlinePlugin(kind,input:input,ticket:ticket,retrying:retrying)
                    complete = true
                    return
                }
                if let route,!pending.isEmpty {
                    try await processCloud(route,ids:pending,ticket:ticket)
                    complete = true
                    return
                }
                let shows = !botMode && !temporary && formatsMarkdown && AnswerArt.usable
                let rules = instruction(current) + (shows ? "\n\n" + AnswerArt.guide : "")
                let person = PersonalIntelligence.shared
                person.acted = { [weak self] acts in
                    guard let self, generation == ticket, let index = thread?.turns.indices.last, thread?.turns[index].role == "assistant" else { return }
                    thread?.turns[index].acts = acts
                    scheduleDelta(index,ticket:ticket)
                }
                person.cited = { [weak self] sources in
                    guard let self, generation == ticket, let index = thread?.turns.indices.last, thread?.turns[index].role == "assistant" else { return }
                    thread?.turns[index].sources = sources
                }
                if let project {
                    defer { BrowserAgent.shared.finish() }
                    let answer = try await ProjectDesk.shared.reply(in:project,thread:current,personal:rules,effort:replyEffort) { [weak self] text in
                        guard let self, !Task.isCancelled, generation == ticket, let index = thread?.turns.indices.last else { return }
                        if thread?.turns[index].content.isEmpty == true, !text.isEmpty, view.window != nil, !view.isHidden { TouchFeedback.shared.play(.firstToken) }
                        thread?.turns[index].content = text
                        if Date().timeIntervalSince(lastPaint) > 0.06 { lastPaint = Date(); scheduleDelta(index,ticket:ticket) }
                    }
                    guard generation == ticket, let index = thread?.turns.indices.last else { return }
                    thread?.turns[index].content = Citations.settle(answer.text,thread?.turns[index].sources ?? [])
                    thread?.turns[index].errands = answer.errands.isEmpty ? nil : answer.errands
                    if formatsMarkdown { await illustrate(index,asking:current.turns.last?.content ?? "",session:nil,ticket:ticket); guard generation == ticket else { return } }
                    complete = true
                    status.text = nil
                    return
                }
                let privateDot = botMode && !temporary && !CustomProvider.active && archive?.attachments.owner == HybridRuntime.deviceSpace
                if privateDot,let request = current.turns.last {
                    companion = (try? CompanionProfile.load(CompanionRuntime.primary)) ?? CompanionProfile()
                    if let strategy = CompanionSkill.resolve(companion,query:request.content), replyEffort == "auto" {
                        if strategy == .plan { replyEffort = "medium" }
                        if strategy == .listen { replyEffort = "fast" }
                    }
                }
                let query = current.turns.last?.inferenceText ?? ""
                let inspectReply = botMode || DotContext.isGreeting(query)
                var rawReply = ""
                // Ordinary local chat can append the newly visible text. Dots,
                // greetings and external providers keep their own reply policies.
                let localDelta: TokenStream.OnDelta?
                if inspectReply || voice { localDelta = nil }
                else {
                    localDelta = { [self] change in
                        guard !Task.isCancelled, generation == ticket, let index = thread?.turns.indices.last else { return }
                        if !receivedText, view.window != nil, !view.isHidden { TouchFeedback.shared.play(.firstToken) }
                        receivedText = true
                        switch change {
                        case .append(let text): thread?.turns[index].content += text
                        case .replace(let text):
                            endMarkdownStream()
                            thread?.turns[index].content = text
                            paintDelta(index)
                            return
                        }
                        if Date().timeIntervalSince(lastPaint) > 0.06 { lastPaint = Date(); scheduleDelta(index,ticket:ticket) }
                    }
                }
                // An incognito chat keeps nothing and knows nothing.
                let agent = temporary ? nil : AgentKit.session(asking:query,held:botMode ? rules : "",effort:replyEffort)
                if agent != nil {
                    person.progress = { [weak self] text in
                        guard let self, generation == ticket else { return }
                        if botMode { activityLabel?.text = text; if let text { dotActivityDidChange(text) } } else { status.text = text; updateWorkLabel() }
                    }
                }
                defer { BrowserAgent.shared.finish() }
                try await AgentRuntime.$session.withValue(agent) { try await HybridRuntime.reply(api:api,thread:current,instruction:rules,temporary:temporary,source:archive?.attachments,effort:replyEffort,dot:botMode,photoModel:photoModel,voice:voice,voiceDialogue:voice ? voiceDialogue : nil,voiceEvidence:voiceEvidence,reason:retrying ? "resume" : "message",pendingCount:pending.isEmpty ? nil : pending.count,prepared: { [self] in
                    guard privateDot,generation == ticket,
                          let index = thread?.turns.indices.last,index > 0,
                          thread?.turns[index-1].id == current.turns.last?.id else { return }
                    dotProcessing = true
                    paintDelta(index)
                    guard companion.receipts else { return }
                    for i in thread?.pendingDot ?? [] {
                        guard let input = thread?.turns[i],pending.contains(input.id),input.dotReadAt == nil else { continue }
                        thread?.turns[i].dotReadAt = Date()
                        paintDelta(i)
                    }
                    if var checkpoint = thread {
                        checkpoint.turns.removeLast()
                        try? archive?.store(checkpoint)
                    }
                },onLocal: {
                    guard generation == ticket, let index = thread?.turns.indices.last,index > 0 else { return }
                    thread?.turns[index-1].deviceOnly = true
                    thread?.turns[index].deviceOnly = true
                    if botMode {
                        if var checkpoint = thread {
                            checkpoint.turns.removeLast()
                            try? archive?.store(checkpoint)
                        }
                        return
                    }
                    thread?.turns[index].failed = true
                    status.text = nil
                    persist()
                    thread?.turns[index].failed = nil
                },delta:localDelta,snapshot: { [self] text in
                    guard !Task.isCancelled, generation == ticket, let index = thread?.turns.indices.last else { return }
                    if !botMode,thread?.turns[index].content.isEmpty == true, view.window != nil, !view.isHidden {
                        TouchFeedback.shared.play(.firstToken)
                    }
                    if inspectReply { rawReply = text }
                    thread?.turns[index].content = inspectReply ? DotContext.reply(text, to: query, final: false) : text
                    if Date().timeIntervalSince(lastPaint)>0.06 { lastPaint = Date(); scheduleDelta(index,ticket:ticket) }
                }) { [weak self] event in
                    guard let self, !Task.isCancelled, generation == ticket, let index = thread?.turns.indices.last else { return }
                    if let delta = ((event["choices"] as? [Object])?.first?["delta"] as? Object)?["content"] as? String, !delta.isEmpty {
                        if !botMode,!receivedText, view.window != nil, !view.isHidden, presentedViewController == nil {
                            TouchFeedback.shared.play(.firstToken)
                        }
                        receivedText = true
                        if inspectReply {
                            rawReply += delta
                            thread?.turns[index].content = DotContext.reply(rawReply, to: query, final: false)
                        } else { thread?.turns[index].content += delta }
                    }
                    if let activity = event["activity"] as? String {
                        if botMode { activityLabel?.text = activity; dotActivityDidChange(activity) } else { status.text = activity }
                    }
                    if let cost = (event["usage"] as? Object)?["cost_micros"] as? Int { thread?.turns[index].costMicros = cost }
                    if let file = event["file"] as? Object,let name = file["name"] as? String,let b64 = file["data"] as? String,let data = Data(base64Encoded:b64),
                       let ref = try? archive?.attach(DraftFile(name:name,mime:file["mediaType"] as? String ?? "application/octet-stream",bytes:data)) { thread?.turns[index].files.append(ref) }
                    if Date().timeIntervalSince(lastPaint)>0.06 { lastPaint = Date(); scheduleDelta(index,ticket:ticket) }
                } }
                try Task.checkCancellation()
                guard generation == ticket else { return }
                if inspectReply, let index = thread?.turns.indices.last {
                    thread?.turns[index].content = DotContext.reply(rawReply, to: query)
                }
                if let index = thread?.turns.indices.last, let sources = thread?.turns[index].sources, let said = thread?.turns[index].content {
                    thread?.turns[index].content = Citations.settle(said,sources)
                }
                if let notice = await agent?.researchNotice {
                    guard generation == ticket, let index = thread?.turns.indices.last else { return }
                    thread?.turns[index].content += "\n\n" + notice
                }
                if !botMode, !temporary, formatsMarkdown, let index = thread?.turns.indices.last { await illustrate(index,asking:query,session:agent,ticket:ticket); guard generation == ticket else { return } }
                if thread?.turns.last?.excerpt.isEmpty == true {
                    throw ChatFault(status:0,message:L10n.string("errors.native_workspace.no_reply_received", table: .errors))
                }
                if let answer = thread?.turns.last, answer.content.utf8.count > 1024,
                   formatsMarkdown, !temporary, thread?.locked != true {
                    _ = await MessageMarkdown.background(answer.content, cacheable: true)
                    guard generation == ticket else { return }
                }
                try Task.checkCancellation()
                complete = true
                status.text = nil
            } catch {
                guard generation == ticket,let index = thread?.turns.indices.last else { return }
                if botMode, current.turns.last?.plugin == nil {
                    Self.recoveryLog.notice("Interrupted Dot operation, error code \((error as NSError).code)")
                    return
                }
                thread?.turns[index].failed = true
                if !Task.isCancelled && view.window != nil && !view.isHidden { TouchFeedback.shared.play(.warning) }
                thread?.turns[index].replyError = Task.isCancelled ? L10n.string("chat.native_workspace.stopped", table: .chat) : Self.readableError(error)
            }
        }
        if !retrying,flight != nil, !inlineHome {
            UIView.animate(withDuration:0.38,delay:0,usingSpringWithDamping:0.86,initialSpringVelocity:0,
                           options:[.allowUserInteraction,.beginFromCurrentState]) {
                self.updateDock()
                self.view.layoutIfNeeded()
            }
        } else { updateDock() }
        paint()
        if !botMode || !retrying { jumpToLatest(animated:false) }
        // The composer loses its reply accessory during this layout pass.
        if current.turns.last?.replyTo != nil {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.45) { [weak self] in
                guard let self, generation == ticket,followsTail,!table.isTracking,!table.isDecelerating,
                      thread?.turns.dropLast().last?.id == current.turns.last?.id else { return }
                table.layoutIfNeeded()
                let end = table.contentSize.height + table.adjustedContentInset.bottom - table.bounds.height
                table.setContentOffset(CGPoint(x:0,y:max(-table.adjustedContentInset.top,end)),animated:false)
            }
        }
    }

    static func readableError(_ error:Error) -> String {
        if let fault = error as? ChatFault {
            switch fault.status {
            case 401: return L10n.string("chat.native_workspace.sign_in_again_to_continue", table: .chat)
            case 429: return L10n.string("chat.native_workspace.too_many_requests_try_again", table: .chat)
            case 500...599: return L10n.string("chat.native_workspace.server_unavailable", table: .chat)
            default: return fault.message
            }
        }
        if error is URLError { return L10n.string("chat.native_workspace.check_your_connection_and_try", table: .chat) }
        return error.localizedDescription
    }

    func tableView(_ tableView:UITableView,numberOfRowsInSection section:Int)->Int { rows.count }
    func tableView(_ tableView:UITableView,cellForRowAt indexPath:IndexPath)->UITableViewCell {
        let index = indexPath.row
        if composing, let turns = thread?.turns, turns.indices.contains(index) {
            let turn = turns[index]
            let cell = tableView.dequeueReusableCell(withIdentifier:"turn") as? TurnCell ?? TurnCell(style:.default,reuseIdentifier:"turn")
            let prefs = (try? archive?.preferences()) ?? [:]
            var formatted: NSAttributedString?
            if turn.role == "assistant", prefs["markdown"] as? Bool ?? true {
                let live = index == turns.count - 1 && streamTask != nil
                let prepared = live && streamedMarkdown?.id == turn.id ? streamedMarkdown?.text : nil
                formatted = MessageMarkdown.attributed(turn.content, font: project == nil ? .reply() : .face(forTextStyle:.body),
                    ink: TideTheme.ink.color, cacheable: !live && !temporary && thread?.locked != true, prepared: prepared,
                    mathWidth: max(100,tableView.bounds.width * (botMode || project != nil ? 0.73 : 0.90) - 18))
            }
            let last = index == turns.count - 1
            let retry:(()->Void)? = last && turn.role == "assistant" ? { [weak self] in self?.retryLast(turn.id) } : nil
            let latestOutgoing = botMode && turn.role == "user" && index == turns.lastIndex(where:{ $0.role == "user" })
            let workingIcon = botMode && last && streamTask != nil && index > 0
                ? DotTopic(request:turns[index-1]).icon : project != nil && last && streamTask != nil ? "" : nil
            if let sources = turn.sources, let text = formatted { formatted = CitationInk.draw(text,sources,turn.id) }
            cell.render(turn,formatted:formatted,cost:prefs["cost"] as? Bool == true ? turn.costMicros : nil,
                        above:project == nil && index > 0 && turns[index-1].joins(turn),below:project == nil && !last && turn.joins(turns[index+1]),
                        showsTime:false,streaming:last && streamTask != nil,plainAnswer:!botMode && project == nil,
                        receipt:latestOutgoing && companion.receipts ? turn.dotReadAt : nil,
                        timeline:botMode,showDelivery:latestOutgoing,
                        presence:!botMode || (companion.presence && (dotProcessing || !turn.content.isEmpty)),effort:replyEffort,workingIcon:workingIcon,retry:retry,attachments:archive?.attachments,
                        onReply:{ [weak self] id in self?.jumpToReply(id) },onShare:{ [weak self] file in
                            guard let data = try? self?.archive?.data(for:file), let image = UIImage(data:data) else { return }
                            let original = DraftFile(name:file.name,mime:file.mime,bytes:data)
                            self?.present(ReplyShareController(picture:.init(preview:image,file:original)),animated:true)
                        },onFile:{ [weak self] file in self?.openAttachment(file) })
            if project != nil, let ids = turn.errands {
                cell.show(ids.compactMap { ProjectDesk.shared.errand($0)?.errand }) { [weak self] id in self?.openErrand?(id) }
            }
            if let sources = turn.sources, !sources.isEmpty { cell.show(sources) { [weak self] in self?.openSources(turn) } }
            if let acts = turn.acts, !acts.isEmpty { cell.show(acts) { [weak self] act in self?.replace(act,in:turn.id) } }
            flight?.configure(cell)
            if let arrival,arrival.id == turn.id {
                cell.arrive(since:arrival.start,typing:arrival.typing)
            }
            cell.onBookmark = { [weak self] in self?.toggleBookmark(turn.id) }
            cell.onQuote = rows[index].menu?.first { $0.title == L10n.string("chat.native_workspace.quote", table: .chat) }?.perform
            if canReact(turn),let threadID = thread?.id {
                cell.onReaction = { [weak self] emoji in self?.changeMessage(turn.id,threadID:threadID,reaction:emoji) }
            }
            if last, project == nil, let menu = rows[index].menu, menu.contains(where:{ $0.title == L10n.string("chat.native_workspace.read_aloud", table: .chat) }) {
                cell.addReplyBar(ReplyBar(turn,actions:menu,reader:replyReader,compact:!botMode))
            }
            attachActions(rows[index],to:cell)
            if !finding.isEmpty { markMatches(in:cell,row:index) }
            if cell.onReaction != nil {
                cell.accessibilityCustomActions?.insert(UIAccessibilityCustomAction(name:L10n.string("chat.native_workspace.react", table: .chat)) { [weak self] _ in
                    self?.presentMessageActions(index)
                    return true
                },at:0)
            }
            return cell
        }
        if browsing, historyItems.indices.contains(index) {
            let cell = tableView.dequeueReusableCell(withIdentifier:"conversation") as? ConversationCell
                ?? ConversationCell(style:.default,reuseIdentifier:"conversation")
            cell.show(historyItems[index])
            attachActions(rows[index],to:cell)
            return cell
        }
        if let file = filesRoom?.cell(at:indexPath) { return file }
        if let build = rows[index].roomCell { let cell = build(); attachActions(rows[index],to:cell); return cell }
        if let setting = settingsCell(at:indexPath) { return setting }
        let cell = tableView.dequeueReusableCell(withIdentifier:"item") ?? UITableViewCell(style:.subtitle,reuseIdentifier:"item")
        let row = rows[indexPath.row]; var config = cell.defaultContentConfiguration()
        config.text = row.title; config.textProperties.numberOfLines = 0
        config.textProperties.font = .face(forTextStyle:.body)
        config.secondaryTextProperties.font = .face(forTextStyle:.footnote)
        config.textProperties.color = TideTheme.ink.color
        config.secondaryTextProperties.color = TideTheme.reply.color
        config.textToSecondaryTextVerticalPadding = 4
        if row.title == L10n.string("chat.native_rooms.sign_out", table: .chat) { config.textProperties.color = .systemRed }
        let symbol = PaletteItem.symbols.first { L10n.string($0.key, table: .common) == row.title }?.value
        config.image = symbol.flatMap { glyph($0) }
        config.imageProperties.tintColor = config.textProperties.color
        config.imageProperties.reservedLayoutSize = symbol == nil ? .zero : CGSize(width:23,height:0)
        config.imageToTextPadding = 14
        config.secondaryText = row.detail.isEmpty || row.toggle != nil ? nil : row.detail
        config.secondaryTextProperties.numberOfLines = 0
        config.secondaryTextProperties.font = .face(forTextStyle:.footnote)
        config.textProperties.font = .face(forTextStyle:.body)
        let inset:CGFloat = 12
        config.directionalLayoutMargins = .init(top:inset,leading:20,bottom:inset,trailing:18)
        cell.contentConfiguration = config; cell.backgroundColor = .clear
        cell.setWorkspaceSelection(row.action != nil)
        cell.accessoryType = .none
        cell.accessibilityValue = nil
        if let enabled = row.toggle {
            let control = AccentSwitch()
            control.isOn = enabled
            control.isUserInteractionEnabled = false
            control.isAccessibilityElement = false
            cell.accessoryView = control
            cell.accessibilityValue = row.detail
        } else if row.action != nil {
            let icon = UIImageView(image:glyph("chevron.left")); icon.bounds.size = CGSize(width:17,height:17)
            icon.transform = CGAffineTransform(rotationAngle:.pi); icon.tintColor = TideTheme.secondary.color; cell.accessoryView = icon
        } else { cell.accessoryView = nil }
        attachActions(row,to:cell)
        return cell
    }
    func tableView(_ tableView:UITableView,didSelectRowAt indexPath:IndexPath) { tableView.deselectRow(at:indexPath,animated:true); rows[indexPath.row].action?() }

    private func attachActions(_ row:Row,to cell:UITableViewCell) {
        cell.accessibilityCustomActions = row.menu?.map { item in
            UIAccessibilityCustomAction(name:item.title) { _ in item.perform(); return true }
        }
    }

    private weak var rowMenu:PeekMenu? { get { heldMenu.view } set { heldMenu.view = newValue } }
    @objc private func showCommands(_ press:UILongPressGestureRecognizer) {
        if let overlay = messageActions {
            overlay.track(press)
            return
        }
        if let rowMenu { rowMenu.track(press); return }
        guard press.state == .began, let path = table.indexPathForRow(at:press.location(in:table)),
              rows.indices.contains(path.row),let items = rows[path.row].menu else { return }
        guard !items.isEmpty else { return }
        if composing { presentMessageActions(path.row); return }
        guard let cell = table.cellForRow(at:path) else { return }
        if browsing, historyItems.indices.contains(path.row), let archive {
            let item = historyItems[path.row]
            rowMenu = ConversationPeek.present(item,archive:archive,host:self,from:cell,items:items,open:rows[path.row].action) { [weak self] _ in self?.showHistory() }
        } else {
            rowMenu = PeekMenu.present(.init(source:cell,area:cell.bounds.insetBy(dx:8,dy:0),radius:22,items:items,open:rows[path.row].action))
        }
    }

    override func didMove(toParent parent:UIViewController?) {
        super.didMove(toParent:parent)
        // Cross-pane constraints require the editor and Home to share a hierarchy.
        guard parent != nil, let temporaryFooter, let restingEdge else { return }
        NSLayoutConstraint.activate([
            dock.leadingAnchor.constraint(equalTo:temporaryFooter.leadingAnchor),
            dock.trailingAnchor.constraint(equalTo:temporaryFooter.trailingAnchor),
            restingEdge
        ])
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        guard !botMode, let first = headerBack, let second = headerMenu else { return }
        updateBack()
        let rail = DuoActionRail.layout(in:self,minimumActions:temporary ? 1 : 2)
        guard rail != sidePosition else { return }
        sidePosition = rail
        NSLayoutConstraint.deactivate(sideActions)
        if let rail {
            for button in temporary ? [first] : [first,second] where button.superview !== view {
                header.removeArrangedSubview(button)
                button.removeFromSuperview()
                view.install(button)
            }
            if temporary { header.arrangedSubviews.first?.isHidden = true }
            sideActions = rail.constraints(in:view,first:first,second:temporary ? nil : second)
            NSLayoutConstraint.activate(sideActions)
        } else {
            sideActions.removeAll()
            first.removeFromSuperview()
            if temporary {
                header.arrangedSubviews.first?.isHidden = false
                header.addArrangedSubview(first)
            } else {
                second.removeFromSuperview()
                header.insertArrangedSubview(first,at:0)
                header.insertArrangedSubview(second,at:2)
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let spacing = workspaceSpacing
        widthLimit.constant = -2 * spacing.reading
        headingStart.constant = spacing.controls
        headingEnd.constant = -headingStart.constant
        if botMode, let center = (parent as? HomeController)?.duoHeaderCenterY {
            headerInset.constant = center - view.safeAreaInsets.top - portraitSize / 2
        } else {
            headerInset.constant = spacing.top
        }
        if temporaryFooter != nil, restingEdge?.isActive == true {
            inputBottom.constant = 0
        } else if temporary, restingEdge?.isActive == true, let offset = DuoActionRail.footerOffset(in:self) {
            inputBottom.constant = offset
        } else {
            inputBottom.constant = embedded ? 0 : -max(8,spacing.bottom)
        }
        let page = !composing && !botMode
        if !extendRoomUnderChrome {
            pageEnd.constant = page ? view.safeAreaInsets.bottom : 0
        }
        var insets:UIEdgeInsets
        if composing {
            insets = .init(top:header.frame.maxY+(botMode ? 16 : 12),left:0,bottom:max(0,view.bounds.maxY-dock.frame.minY)+12+BrowserStage.shared.room+ComputerStage.shared.room,right:0)
        } else if extendRoomUnderChrome {
            let chrome = max(header.frame.maxY,actions.frame.maxY,status.frame.maxY)
            let keyboard = destination == .files || browsing || (destination == .settings && ["Skills","Settings"].contains(settingsPage)) ? view.bounds.maxY-view.keyboardLayoutGuide.layoutFrame.minY : 0
            insets = .init(top:chrome+(destination == .files ? 4 : 12),left:0,bottom:max(keyboard,view.safeAreaInsets.bottom)+12+spacing.bottom,right:0)
        } else {
            insets = .init(top:8,left:0,bottom:page ? view.safeAreaInsets.bottom + 12 + spacing.bottom : 0,right:0)
        }
        if extendRoomUnderChrome {
            // The conversation index is a tool. Only the live transcript has a composer.
            table.tidePageEdges(page)
            if roomEdge.isHidden != page { roomEdge.isHidden = page; footerFade.isHidden = page }
        }
        if destination == .settings || finder.shown { insets.bottom += finder.layout() }
        if browsing, let receipt = historyReceipt {
            insets.bottom += receipt.bounds.height + 10
        }
        let viewport = table.bounds.height - insets.bottom
        let resized = previousViewport != viewport
        previousViewport = viewport
        if table.contentInset != insets {
            let atStart = !composing && !table.isDragging && !table.isDecelerating &&
                table.contentOffset.y <= -table.adjustedContentInset.top + 1
            table.contentInset = insets
            table.verticalScrollIndicatorInsets = insets
            if atStart { table.setContentOffset(CGPoint(x:0,y:-table.adjustedContentInset.top),animated:false) }
        }
        if resized && composing && shouldFollow && !rows.isEmpty {
            jumpToLatest(animated:false)
        }
    }

    func scrollViewDidScroll(_ scrollView:UIScrollView) {
        let remaining = table.contentSize.height + table.contentInset.bottom - table.bounds.height - table.contentOffset.y
        if table.isDragging || table.isDecelerating { followsTail = remaining < 32 }
        floatJump(composing && remaining >= (jumpVisible ? 22 : 40) && !rows.isEmpty)
    }

    func revealMessage(_ index:Int) {
        guard rows.indices.contains(index), composing else { return }
        followsTail = false
        table.scrollToRow(at:IndexPath(row:index,section:0),at:.middle,animated:!UIAccessibility.isReduceMotionEnabled)
    }

    private func jumpToLatest(animated:Bool = true) {
        guard !rows.isEmpty,table.numberOfRows(inSection:0) == rows.count else { return }
        followsTail = true
        let animate = animated && !UIAccessibility.isReduceMotionEnabled
        table.anchorLatest = !animate && shouldFollow
        table.scrollToRow(at:IndexPath(row:rows.count-1,section:0),at:.bottom,animated:animate)
        if !animate { table.layoutIfNeeded() }
    }
}

extension NativeWorkspace: EffortCameraHost {
    var cameraEffort:(String,Bool) { (dock.effort,dock.workMode) }
    func setCameraEffort(_ value:String,work:Bool) {
        dock.workMode = work
        applyEffort(value)
    }
}

final class RoomStatusLabel: UILabel {
    override var intrinsicContentSize: CGSize {
        if isHidden { return .zero }
        let size = super.intrinsicContentSize
        guard clipsToBounds, text?.isEmpty == false else { return size }
        return CGSize(width:size.width + 24,height:size.height + 10)
    }
}
