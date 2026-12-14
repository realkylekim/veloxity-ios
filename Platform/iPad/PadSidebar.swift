import UIKit

/// Keep one editor and one copy of its draft through every window-size transition.
final class PadWorkspace: UISplitViewController, UISplitViewControllerDelegate {
    let sidebar = PadSidebar()
    private let home = HomeController()
    func showHealth() {
        if isCollapsed { show(.secondary) }
        home.openHealth()
    }

    init() {
        super.init(style:.doubleColumn)
        delegate = self
        preferredDisplayMode = .oneBesideSecondary
        displayModeButtonVisibility = .never
        sidebar.perform = { [weak self] action in
            guard let self else { return }
            if isCollapsed { show(.secondary) }
            home.receive(action)
        }
        setViewController(sidebar,for:.primary)
        setViewController(home,for:.secondary)
    }
    required init?(coder:NSCoder) { fatalError() }

    func splitViewController(_ svc:UISplitViewController, topColumnForCollapsingToProposedTopColumn proposed:Column) -> Column {
        .secondary
    }
    func splitViewController(_ svc:UISplitViewController, displayModeForExpandingToProposedDisplayMode proposed:DisplayMode) -> DisplayMode {
        .oneBesideSecondary
    }
    func splitViewController(_ svc:UISplitViewController, willChangeTo mode:DisplayMode) {
        home.layoutColumns(expanded:mode == .oneBesideSecondary)
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        home.layoutColumns(expanded:!isCollapsed && displayMode == .oneBesideSecondary)
    }
}

/// Both columns send the same actions and mirror the current detail.
final class PadSidebar:UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
    enum Action:Hashable { case dot, tools, compose, show(WorkspaceDestination) }
    var perform:((Action)->Void)?
    var threads:[ThreadLink] = [] { didSet { reload() } }
    var selection:Action? {
        didSet {
            guard selection != oldValue else { return }
            // The active conversation may be outside the normal recent six.
            if case .show(.thread) = selection { reload() }
            else if case .show(.thread) = oldValue { reload() }
            else { syncSelection() }
        }
    }
    func highlight(_ page:String) {
        switch page {
        case "Dot": selection = .dot
        case "Tools": selection = .tools
        default: selection = .compose
        }
    }
    func highlight(_ destination:WorkspaceDestination) {
        switch destination {
        case .history, .rail: selection = .show(.history)
        case .studio, .files, .agents, .plugins: selection = .tools
        case .settingsPanel: selection = .show(.settings)
        case .workspace, .newChat, .starter, .draft: selection = .compose
        default: selection = .show(destination)
        }
    }

    private let list = UICollectionView(frame:.zero,collectionViewLayout:
        UICollectionViewCompositionalLayout { index,environment in
            var configuration = UICollectionLayoutListConfiguration(appearance:.sidebar)
            configuration.backgroundColor = .clear
            if index == 1 { configuration.headerMode = .supplementary }
            return NSCollectionLayoutSection.list(using:configuration,layoutEnvironment:environment)
        })
    private let search = UISearchTextField()
    private var keyboardLimit:NSLayoutConstraint!
    private var topInset:NSLayoutConstraint!
    private var bottomInset:NSLayoutConstraint!
    private var matches:[ThreadLink] = []
    private let links:[(String,String,Action)]

    init(hasNativeTabs:Bool = false) {
        var destinations:[(String,String,Action)] = [
            ("Scheduled","clock",.show(.scheduled)),
            ("Projects","folder",.show(.projects))
        ]
        if !hasNativeTabs {
            destinations.insert(("Dot","",.dot),at:0)
            destinations.append(("Tools","circle.grid.2x2",.tools))
        }
        links = destinations
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }

    override func viewWillAppear(_ animated:Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true,animated:false)
        reload()
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        // Carry the system sidebar surface behind its header and controls.
        // Only the container uses this color; selection belongs to the list.
        view.backgroundColor = TideTheme.Pigment("F4F6F9","181D21").color
        list.backgroundColor = .clear
        list.contentInset = UIEdgeInsets(top:6,left:0,bottom:6,right:0)
        let title = label("Veloxity",.list)
        title.font = UIFontMetrics(forTextStyle:.title2).scaledFont(for:.systemFont(ofSize:22,weight:.bold))
        title.accessibilityTraits.insert(.header)
        title.numberOfLines = 1
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.65
        title.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let find = GlyphButton("magnifyingglass","Search conversations") { [weak self] in
            guard let self else { return }
            search.isHidden.toggle()
            if search.isHidden { search.resignFirstResponder(); search.text = ""; reload() }
            else { reload(); view.layoutIfNeeded(); search.becomeFirstResponder() }
        }
        let heading = UIStackView(arrangedSubviews:[title,find])
        heading.alignment = .center
        heading.isLayoutMarginsRelativeArrangement = true
        heading.directionalLayoutMargins = .init(top:0,leading:14,bottom:0,trailing:6)
        styleSearch(search)
        let searchHeight = search.heightAnchor.constraint(greaterThanOrEqualToConstant:TideTheme.hit)
        searchHeight.priority = UILayoutPriority(999)
        searchHeight.isActive = true
        search.placeholder = L10n.string("Search conversations", table: .common)
        search.isHidden = true
        search.addTarget(self,action:#selector(reload),for:.editingChanged)
        search.addTarget(self,action:#selector(updateKeyboardLimit),for:[.editingDidBegin,.editingDidEnd])
        // A touch selection must not also move hardware keyboard focus to
        // the row. Focus paints the split view's accent over the selection.
        list.allowsFocus = false
        list.keyboardDismissMode = .interactive
        list.dataSource = self
        list.delegate = self
        list.register(UICollectionViewListCell.self,forCellWithReuseIdentifier:"link")
        list.register(ConversationDivider.self,forSupplementaryViewOfKind:UICollectionView.elementKindSectionHeader,
                      withReuseIdentifier:"conversation-divider")
        var style = UIButton.Configuration.tideGlass(primary:true)
        style.title = L10n.string("Chat", table: .common)
        style.image = UIImage(systemName:"square.and.pencil")
        style.imagePadding = 8
        style.baseBackgroundColor = TideTheme.controlAccent.color
        style.baseForegroundColor = TideTheme.onAccent
        let new = PressFeedbackButton(type:.custom)
        new.configuration = style
        new.accessibilityIdentifier = "sidebar-new"
        new.addAction(UIAction { [weak self] _ in self?.pick(.compose) },for:.touchUpInside)
        let profile = GlyphButton("person.crop.circle","Settings") { [weak self] in self?.pick(.show(.settings)) }
        let actions = UIStackView(arrangedSubviews:[new,UIView(),profile])
        actions.isLayoutMarginsRelativeArrangement = true
        actions.directionalLayoutMargins = .init(top:4,leading:10,bottom:8,trailing:8)
        let stack = UIStackView(arrangedSubviews:[heading,search,list,actions])
        stack.axis = .vertical
        stack.spacing = 6
        view.install(stack)
        list.tideEdges(top:[heading],bottom:[actions])
        let safe = view.safeAreaLayoutGuide
        let margins = view.layoutMarginsGuide
        topInset = stack.topAnchor.constraint(equalTo:safe.topAnchor)
        bottomInset = stack.bottomAnchor.constraint(equalTo:safe.bottomAnchor)
        bottomInset.priority = UILayoutPriority(748)
        keyboardLimit = stack.bottomAnchor.constraint(lessThanOrEqualTo:view.keyboardLayoutGuide.topAnchor,constant:-8)
        keyboardLimit.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo:margins.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo:margins.trailingAnchor),
            topInset,bottomInset,
            list.heightAnchor.constraint(greaterThanOrEqualToConstant:TideTheme.hit),
            new.heightAnchor.constraint(greaterThanOrEqualToConstant:44)
        ])
        NotificationCenter.default.addObserver(self,selector:#selector(reload),name:.botProfileDidChange,object:nil)
    }
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let spacing = WorkspaceSpacing(width:view.safeAreaLayoutGuide.layoutFrame.width,adaptive:true)
        topInset.constant = alignedInset() ?? spacing.top
        bottomInset.constant = -spacing.bottom
    }
    private weak var referenceControl:UIView?
    func alignHeader(to control:UIView) {
        referenceControl = control
        if isViewLoaded, let inset = alignedInset() { topInset.constant = inset }
    }
    private func alignedInset() -> CGFloat? {
        guard let referenceControl, let window = view.window, referenceControl.window === window else { return nil }
        // Convert the real control into the sidebar's local coordinate space.
        // Vertically stacked panes have independent safe areas.
        let target = referenceControl.convert(referenceControl.bounds,to:view).midY
        let inset = target - view.safeAreaInsets.top - TideTheme.hit / 2
        guard inset >= 0, inset < view.bounds.height / 2 else { return nil }
        return inset
    }
    @objc private func updateKeyboardLimit() {
        // A zero-height or stale keyboard guide in another pane must never
        // collapse the navigation list during an opening transition.
        keyboardLimit.isActive = search.isFirstResponder
    }
    @objc private func reload() {
        let query = search.text ?? ""
        matches = search.isHidden ? Array(threads.prefix(6)) : threads.filter { query.isEmpty || $0.matches(query) }
        if search.isHidden, case .show(.thread(let id)) = selection,
           !matches.contains(where:{ $0.id == id }), let current = threads.first(where:{ $0.id == id }) {
            matches.append(current)
        }
        guard isViewLoaded else { return }
        list.reloadData()
        syncSelection()
    }
    private func syncSelection() {
        guard isViewLoaded else { return }
        var index:IndexPath?
        if let selection {
            if search.isHidden, let row = links.firstIndex(where:{ $0.2 == selection }) {
                index = IndexPath(row:row,section:0)
            } else if case .show(.thread(let id)) = selection, let row = matches.firstIndex(where:{ $0.id == id }) {
                index = IndexPath(row:row,section:1)
            }
        }
        if index != list.indexPathsForSelectedItems?.first {
            list.selectItem(at:index,animated:false,scrollPosition:[])
        }
    }
    private func pick(_ action:Action) {
        if !search.isHidden {
            search.resignFirstResponder()
            search.isHidden = true
            search.text = ""
            reload()
        }
        TouchFeedback.shared.play(.tab)
        perform?(action)
    }
    func numberOfSections(in collectionView:UICollectionView) -> Int { matches.isEmpty ? 1 : 2 }
    func collectionView(_ collectionView:UICollectionView,numberOfItemsInSection section:Int) -> Int {
        section == 0 ? (search.isHidden ? links.count : 0) : matches.count
    }
    func collectionView(_ collectionView:UICollectionView,viewForSupplementaryElementOfKind kind:String,at indexPath:IndexPath) -> UICollectionReusableView {
        collectionView.dequeueReusableSupplementaryView(ofKind:kind,withReuseIdentifier:"conversation-divider",for:indexPath)
    }
    func collectionView(_ collectionView:UICollectionView,cellForItemAt index:IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier:"link",for:index)
        var row = UIListContentConfiguration.cell()
        row.imageProperties.tintColorTransformer = .monochromeTint
        row.imageProperties.preferredSymbolConfiguration = .init(pointSize:18,weight:.regular)
        row.imageProperties.reservedLayoutSize = CGSize(width:24,height:24)
        row.directionalLayoutMargins = .init(top:12,leading:12,bottom:12,trailing:12)
        row.textProperties.numberOfLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 0 : 2
        if index.section == 0 {
            let (title,symbol,action) = links[index.row]
            row.text = L10n.string(title, table: .common)
            row.image = action == .dot ? DotMark.image : glyph(symbol)
        } else {
            row.text = matches[index.row].title
            if matches[index.row].pinned { row.image = glyph("pin") }
        }
        cell.contentConfiguration = row
        return cell
    }
    func collectionView(_ collectionView:UICollectionView,didSelectItemAt index:IndexPath) {
        pick(action(at:index))
        syncSelection()
    }
    private func action(at index:IndexPath) -> Action {
        if index.section == 0 { return links[index.row].2 }
        return .show(.thread(matches[index.row].id))
    }
}

private final class ConversationDivider:UICollectionReusableView {
    override init(frame:CGRect) {
        super.init(frame:frame)
        let rule = UIView()
        rule.backgroundColor = .separator
        install(rule)
        NSLayoutConstraint.activate([
            rule.leadingAnchor.constraint(equalTo:leadingAnchor,constant:12),
            rule.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-12),
            rule.heightAnchor.constraint(equalToConstant:1 / max(1,traitCollection.displayScale)),
            rule.topAnchor.constraint(equalTo:topAnchor,constant:16),
            rule.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-16)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }
}
