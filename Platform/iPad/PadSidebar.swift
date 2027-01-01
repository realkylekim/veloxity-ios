import UIKit

/// Keep one editor and one copy of its draft through every window-size transition.
final class PadWorkspace:SlidingColumns {
    let sidebar:PadSidebar
    private let home = HomeController()
    private var closedByUser = false
    var isCollapsed:Bool { !available }
    func follow(_ link:DeskLink) { home.follow(link) }
    func meet(_ person:MeshPersonID) { home.meet(person) }

    init() {
        let sidebar = PadSidebar()
        self.sidebar = sidebar
        super.init(column:sidebar)
        sidebar.perform = { [weak self] action in self?.home.receive(action) }
        changed = { [weak self] open in self?.home.layoutColumns(expanded:open) }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        adopt(home)
    }
    func toggle() {
        closedByUser = isOpen
        set(open:!isOpen,available:true,animated:true)
    }
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let room = traitCollection.horizontalSizeClass == .regular && view.bounds.width >= 640
        guard room != available else { return }
        set(open:!closedByUser,available:room)
        home.columnAvailable = room
    }
    // The first layout can run before there is a window to measure.
    override func viewIsAppearing(_ animated:Bool) {
        super.viewIsAppearing(animated)
        view.setNeedsLayout()
    }
}

/// Both columns send the same actions and mirror the current detail.
final class PadSidebar:UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
    enum Action:Hashable { case dot, tools, compose, incognito, health, search, hide, show(WorkspaceDestination) }
    var perform:((Action)->Void)?
    // The page sends the same list again and again. Only a change redraws it.
    var threads:[ThreadLink] = [] { didSet { if threads != oldValue { reload() } } }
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
        case "Projects": selection = .show(.projects)
        default: selection = .compose
        }
    }
    func highlight(_ destination:WorkspaceDestination) {
        switch destination {
        case .history, .rail: selection = .show(.history)
        case .studio, .agents, .plugins: selection = .tools
        case .settingsPanel: selection = .show(.settings)
        case .workspace, .newChat, .starter, .draft: selection = .compose
        default: selection = .show(destination)
        }
    }

    private let list = UICollectionView(frame:.zero,collectionViewLayout:
        UICollectionViewCompositionalLayout { index,environment in
            // Known heights. An estimated row corrects itself as it scrolls
            // into view, and every correction pushes the list back.
            let traits = environment.traitCollection
            let line = UIFont.face(forTextStyle:.body,compatibleWith:traits).lineHeight
            let large = traits.preferredContentSizeCategory.isAccessibilityCategory
            let height:NSCollectionLayoutDimension = large ? .estimated(ceil(line) + 26) : .absolute(max(48,ceil(line) + 26))
            let size = NSCollectionLayoutSize(widthDimension:.fractionalWidth(1),heightDimension:height)
            let section = NSCollectionLayoutSection(group:.vertical(layoutSize:size,subitems:[NSCollectionLayoutItem(layoutSize:size)]))
            if index == 1 {
                let title = ceil(UIFontMetrics(forTextStyle:.caption1).scaledValue(for:19,compatibleWith:traits)) + 28
                let header = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize:.init(widthDimension:.fractionalWidth(1),heightDimension:.absolute(title)),
                    elementKind:UICollectionView.elementKindSectionHeader,alignment:.top)
                section.supplementaryContentInsetsReference = .none
                section.boundarySupplementaryItems = [header]
            }
            section.contentInsets = .init(top:0,leading:PadSidebar.gutter,bottom:0,trailing:PadSidebar.gutter)
            return section
        })
    /// The selected row reaches this far. Every word and symbol starts on `margin`.
    private static let gutter:CGFloat = 14
    fileprivate static let margin:CGFloat = 28
    /// The account name behind the round profile button, when there is one.
    var owner:String? { didSet { if owner != oldValue { updateProfile() } } }
    private lazy var profile = GlyphButton("person","Settings") { [weak self] in self?.pick(.show(.settings)) }
    private let heading = UIStackView()
    private var topInset:NSLayoutConstraint!
    private var bottomInset:NSLayoutConstraint!
    private var matches:[ThreadLink] = []
    private let links:[(String,String,Action)]
    /// A fold keeps both panes, so only a free split offers to hide this one.
    var canHide = true { didSet { hideButton.isHidden = !canHide } }
    /// The rule separates side-by-side columns. Stacked panes have the hinge.
    var isBeside = true { didSet { rule.isHidden = !isBeside } }
    private let rule = UIView()
    private lazy var hideButton = GlyphButton("sidebar.leading","Hide sidebar") { [weak self] in
        TouchFeedback.shared.play(.retract)
        self?.perform?(.hide)
    }

    init(hasNativeTabs:Bool = false) {
        var destinations:[(String,String,Action)] = [
            ("Projects","folder",.show(.projects)),
            ("Files","doc",.show(.files)),
            ("Scheduled","clock",.show(.scheduled)),
            ("StarMesh","starmesh",.show(.starmesh))
        ]
        if !hasNativeTabs {
            destinations.insert(("Dot","",.dot),at:2)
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
        view.backgroundColor = TideTheme.column.color
        list.backgroundColor = .clear
        list.contentInsetAdjustmentBehavior = .never
        list.alwaysBounceVertical = true
        list.contentInset = UIEdgeInsets(top:6,left:0,bottom:6,right:0)
        let title = label("Veloxity",.list)
        title.font = TideTheme.serif(25,.medium,.title2)
        title.accessibilityTraits.insert(.header)
        title.numberOfLines = 1
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.65
        title.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let find = GlyphButton("magnifyingglass","Search conversations") { [weak self] in
            TouchFeedback.shared.play(.expand)
            self?.perform?(.search)
        }
        [title,find,hideButton].forEach(heading.addArrangedSubview)
        heading.insetsLayoutMarginsFromSafeArea = false
        heading.spacing = 10
        heading.alignment = .center
        heading.isLayoutMarginsRelativeArrangement = true
        heading.directionalLayoutMargins = .init(top:0,leading:Self.margin,bottom:0,trailing:20)
        // A touch selection must not also move hardware keyboard focus to
        // the row. Focus paints the split view's accent over the selection.
        list.allowsFocus = false
        list.keyboardDismissMode = .interactive
        list.dataSource = self
        list.delegate = self
        list.register(UICollectionViewCell.self,forCellWithReuseIdentifier:"link")
        list.register(SectionTitle.self,forSupplementaryViewOfKind:UICollectionView.elementKindSectionHeader,
                      withReuseIdentifier:"section-title")
        let new = GlyphButton("square.and.pencil","New conversation",primary:true) { [weak self] in self?.pick(.compose) }
        new.accessibilityIdentifier = "sidebar-new"
        updateProfile()
        let actions = UIStackView(arrangedSubviews:[profile,UIView(),new])
        actions.insetsLayoutMarginsFromSafeArea = false
        actions.isLayoutMarginsRelativeArrangement = true
        actions.directionalLayoutMargins = .init(top:4,leading:22,bottom:8,trailing:20)
        view.install(list)
        view.install(heading)
        view.install(actions)
        list.tideEdges(top:[heading],bottom:[actions])
        rule.backgroundColor = TideTheme.columnLine.color
        rule.isUserInteractionEnabled = false
        view.install(rule)
        NSLayoutConstraint.activate([
            rule.trailingAnchor.constraint(equalTo:view.trailingAnchor),
            rule.topAnchor.constraint(equalTo:view.topAnchor),
            rule.bottomAnchor.constraint(equalTo:view.bottomAnchor),
            rule.widthAnchor.constraint(equalToConstant:1 / max(1,traitCollection.displayScale))
        ])
        let safe = view.safeAreaLayoutGuide
        topInset = heading.topAnchor.constraint(equalTo:safe.topAnchor)
        bottomInset = actions.bottomAnchor.constraint(equalTo:safe.bottomAnchor)
        bottomInset.priority = UILayoutPriority(748)
        NSLayoutConstraint.activate([
            heading.leadingAnchor.constraint(equalTo:safe.leadingAnchor),
            heading.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            actions.leadingAnchor.constraint(equalTo:safe.leadingAnchor),
            actions.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            list.leadingAnchor.constraint(equalTo:safe.leadingAnchor),
            list.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            list.topAnchor.constraint(equalTo:view.topAnchor),
            list.bottomAnchor.constraint(equalTo:actions.topAnchor,constant:-10),
            topInset,bottomInset,
            list.bottomAnchor.constraint(greaterThanOrEqualTo:heading.bottomAnchor,constant:10 + TideTheme.hit)
        ])
        NotificationCenter.default.addObserver(self,selector:#selector(reload),name:.botProfileDidChange,object:nil)
    }
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let spacing = WorkspaceSpacing(width:view.safeAreaLayoutGuide.layoutFrame.width,adaptive:true,window:view.window?.bounds.width)
        let top = alignedInset() ?? spacing.top
        if abs(topInset.constant - top) > 0.5 { topInset.constant = top }
        let offset = DuoActionRail.footerOffset(in:self)
        // The action stack has its own eight-point lower margin.
        bottomInset.constant = offset.map { $0 + 8 } ?? -spacing.bottom
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Keep the first row below the controls while scrolling under the soft edge.
        let header = heading.frame.maxY - list.frame.minY + 10
        let inset = header + 6
        guard abs(list.contentInset.top - inset) > 0.5 else { return }
        let atTop = list.contentOffset.y <= -list.adjustedContentInset.top + 0.5
        list.contentInset.top = inset
        list.verticalScrollIndicatorInsets.top = header
        if atTop && !list.isDragging { list.contentOffset.y = -list.adjustedContentInset.top }
    }
    private weak var referenceControl:UIView?
    func alignHeader(to control:UIView) {
        referenceControl = control
        if isViewLoaded, let inset = alignedInset(), abs(topInset.constant - inset) > 0.5 { topInset.constant = inset }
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
    private func updateProfile() {
        let words = (owner ?? "").split(separator:" ")
        let initials = (words.prefix(1) + words.dropFirst().suffix(1)).compactMap(\.first).map(String.init).joined().uppercased()
        guard var configuration = profile.configuration else { return }
        configuration.image = initials.isEmpty ? UIImage(icon:"person",withConfiguration:UIImage.SymbolConfiguration(pointSize:18,weight:.regular)) : nil
        configuration.contentInsets = .zero
        configuration.attributedTitle = initials.isEmpty ? nil : AttributedString(initials,attributes:AttributeContainer([.font:UIFont.face(ofSize:15,weight:.semibold)]))
        profile.configuration = configuration
    }
    @objc private func reload() {
        matches = Array(threads.prefix(12))
        if case .show(.thread(let id)) = selection,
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
            if let row = links.firstIndex(where:{ $0.2 == selection }) {
                index = IndexPath(row:row,section:0)
            } else if case .show(.thread(let id)) = selection, let row = matches.firstIndex(where:{ $0.id == id }) {
                index = IndexPath(row:row,section:1)
            } else if selection == .show(.history) {
                index = IndexPath(row:matches.count,section:1)
            }
        }
        if index != list.indexPathsForSelectedItems?.first {
            list.selectItem(at:index,animated:false,scrollPosition:[])
        }
    }
    private func pick(_ action:Action) {
        TouchFeedback.shared.play(.tab)
        perform?(action)
    }
    func numberOfSections(in collectionView:UICollectionView) -> Int { 2 }
    func collectionView(_ collectionView:UICollectionView,numberOfItemsInSection section:Int) -> Int {
        section == 0 ? links.count : matches.count + 1
    }
    func collectionView(_ collectionView:UICollectionView,viewForSupplementaryElementOfKind kind:String,at indexPath:IndexPath) -> UICollectionReusableView {
        let view = collectionView.dequeueReusableSupplementaryView(ofKind:kind,withReuseIdentifier:"section-title",for:indexPath)
        (view as? SectionTitle)?.text = L10n.string("Recents",table:.common)
        return view
    }
    func collectionView(_ collectionView:UICollectionView,cellForItemAt index:IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier:"link",for:index)
        var row = UIListContentConfiguration.cell()
        let ink = TideTheme.ink.color
        row.textProperties.color = ink
        row.textProperties.font = .face(forTextStyle:.body)
        row.imageProperties.tintColor = ink
        row.imageProperties.preferredSymbolConfiguration = .init(pointSize:19,weight:.light)
        row.imageProperties.reservedLayoutSize = CGSize(width:24,height:24)
        row.imageToTextPadding = 14
        // One leading margin for the wordmark, section title and every row.
        row.axesPreservingSuperviewLayoutMargins = []
        row.directionalLayoutMargins = .init(top:13,leading:Self.margin - Self.gutter,bottom:13,trailing:12)
        row.textProperties.numberOfLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 0 : 1
        if index.section == 0 {
            let (title,symbol,action) = links[index.row]
            row.text = L10n.string(title, table: .common)
            row.image = action == .dot ? DotMark.image : glyph(symbol)
        } else if index.row < matches.count {
            row.text = matches[index.row].title
            if matches[index.row].pinned { row.image = glyph("pin") }
        } else {
            // The chevron belongs to the words, not to the far edge.
            let title = L10n.string("All conversations",table:.common)
            let font = UIFont.face(forTextStyle:.body)
            let muted = TideTheme.reply.color
            let line = NSMutableAttributedString(string:title + "  ",attributes:[.font:font,.foregroundColor:muted])
            let mark = UIImage(icon:"chevron.forward",withConfiguration:UIImage.SymbolConfiguration(font:.face(forTextStyle:.caption1),scale:.default).applying(UIImage.SymbolConfiguration(weight:.semibold)))
            if let mark { line.append(NSAttributedString(attachment:NSTextAttachment(image:mark.withTintColor(muted)))) }
            row.attributedText = line
            cell.accessibilityLabel = title
        }
        cell.contentConfiguration = row
        if index.section == 0 || index.row < matches.count { cell.accessibilityLabel = nil }
        cell.backgroundConfiguration = .clear()
        cell.configurationUpdateHandler = { cell,state in
            var bed = UIBackgroundConfiguration.clear()
            bed.cornerRadius = 13
            bed.backgroundInsets = .init(top:1,leading:0,bottom:1,trailing:0)
            bed.backgroundColor = state.isSelected || state.isHighlighted ? ink.withAlphaComponent(0.09) : .clear
            cell.backgroundConfiguration = bed
        }
        return cell
    }
    func collectionView(_ collectionView:UICollectionView,didSelectItemAt index:IndexPath) {
        pick(action(at:index))
        syncSelection()
    }
    private func action(at index:IndexPath) -> Action {
        if index.section == 0 { return links[index.row].2 }
        return index.row < matches.count ? .show(.thread(matches[index.row].id)) : .show(.history)
    }
}

private final class SectionTitle:UICollectionReusableView {
    private let title = label("",.caption,color:TideTheme.secondary)
    var text = "" { didSet { title.text = text } }
    override init(frame:CGRect) {
        super.init(frame:frame)
        title.accessibilityTraits.insert(.header)
        install(title)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo:leadingAnchor,constant:PadSidebar.margin),
            title.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-12),
            title.topAnchor.constraint(equalTo:topAnchor,constant:20),
            title.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-8)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }
}
