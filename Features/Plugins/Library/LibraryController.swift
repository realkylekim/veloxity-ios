import UIKit
import LocalAuthentication
import QuickLook
import UniformTypeIdentifiers

struct LibraryIndex: Codable {
    struct File {
        let file: LocalAttachment
        let date: Date
        var thread: LocalThread?
        var isImage: Bool {
            file.mime.lowercased().hasPrefix("image/") ||
            UTType(filenameExtension:(file.name as NSString).pathExtension)?.conforms(to:.image) == true
        }
    }
    struct Import: Codable { let file: LocalAttachment; let date: Date }
    // Only text deliberately shared by the sender. Never import database IDs, instructions or memory.
    struct Snapshot: Codable, Identifiable {
        var id = UUID()
        let project: String
        let transcripts: [String]
    }
    var favorites = Set<UUID>()
    var projects: [String] = []
    var imports: [Import] = []
    var shared: [Snapshot] = []

    static func load(in archive:ChatArchive) throws -> Self {
        let url = archive.folder.appendingPathComponent("library.json")
        guard FileManager.default.fileExists(atPath:url.path) else { return Self() }
        return try JSONDecoder().decode(Self.self, from:Data(contentsOf:url))
    }
    func save(in archive:ChatArchive) throws {
        ChatArchive.writeLock.lock()
        defer { ChatArchive.writeLock.unlock() }
        try JSONEncoder().encode(self).write(to:archive.folder.appendingPathComponent("library.json"),
                                             options:[.atomic,.completeFileProtection])
        archive.backup?.schedule()
    }
    func names(in threads:[LocalThread]) -> [String] {
        Set(projects + threads.compactMap { $0.deleted == nil && $0.locked != true && $0.archived != true ? $0.project : nil })
            .filter { !$0.isEmpty }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    mutating func create(_ title:String,threads:[LocalThread]) throws {
        let name = title.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80 else {
            throw ChatFault(status:0,message:L10n.string("errors.library.use_1_80_characters_for", table: .errors))
        }
        guard !names(in:threads).contains(where:{ $0.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw ChatFault(status:0,message:L10n.string("errors.library.a_project_already_has_this", table: .errors))
        }
        projects.append(name)
    }
    func files(in threads:[LocalThread]) -> [File] {
        var items = imports.map { File(file:$0.file,date:$0.date) }
        for thread in threads where thread.deleted == nil && thread.locked != true && thread.archived != true {
            for turn in thread.turns where !turn.files.isEmpty {
                let date = turn.at.map { Date(timeIntervalSince1970:Double($0)/1000) } ?? thread.updated
                for file in turn.files { items.append(File(file:file,date:date,thread:thread)) }
            }
        }
        var seen = Set<UUID>()
        return items.sorted { $0.date > $1.date }.filter { seen.insert($0.file.id).inserted }
    }
}

/// A common searchable browser keeps the same controls under the thumb in all three rooms.
class CollectionBrowser: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate {
    struct Entry {
        var title:String
        var detail:String = ""
        var icon:String
        var color:UIColor = TideTheme.ink.color
        var style:Style = .regular
        var accessory:String? = nil
        var more:(()->Void)? = nil
        var open:(()->Void)? = nil
        enum Style { case regular, suggestion, heading, empty }
    }
    let table = UITableView(frame:.zero,style:.plain)
    let search = UISearchTextField()
    let heading = label("",.list)
    private let choices = UIStackView()
    private weak var slidingTabs:GlassTabs?
    /// Only a place for the tabs. It never clips them, so the glass keeps its shadow.
    private let filters = UIView()
    fileprivate var usesFileTabs:Bool { false }
    private lazy var noFilters = filters.heightAnchor.constraint(equalToConstant:0)
    private let actions = UIStackView()
    private weak var close:GlyphButton?
    /// Chosen in the column beside it, so there is nothing to go back to.
    var standsAlone = false { didSet { viewIfLoaded?.setNeedsLayout() } }
    fileprivate var hasPages:Bool { false }
    private let reader = UILayoutGuide()
    private var readerWidth:NSLayoutConstraint!
    private var chrome:DuoHeader!
    private var searchBottom:NSLayoutConstraint?
    private let bottom = UIStackView()
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateTableInsets()
    }

    func updateTableInsets() {
        let header = filters.convert(filters.bounds,to:view).maxY
        let top = max(0,header - table.frame.minY) + 16
        let lower = max(0,table.frame.maxY - bottom.frame.minY) + 18
        let insets = UIEdgeInsets(top:top,left:0,bottom:lower,right:0)
        if table.contentInset != insets {
            let atTop = table.contentOffset.y <= -table.adjustedContentInset.top + 1
            table.contentInset = insets
            table.verticalScrollIndicatorInsets = insets
            if atTop { table.contentOffset.y = -table.adjustedContentInset.top }
        }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        close?.isHidden = standsAlone && !hasPages
        let space = workspaceSpacing
        readerWidth.constant = -2 * space.reading
        chrome.top.constant = space.top
        chrome.start.constant = space.controls
        chrome.end.constant = -space.controls
        chrome.update(in:self,actions:1 + actions.arrangedSubviews.count { !$0.isHidden })
        // At rest the field shares its baseline with the tab rail.
        let resting = search.isFirstResponder ? nil : DuoActionRail.footerOffset(in:self)
        searchBottom?.constant = resting ?? -max(10,space.bottom)
    }
    private var entries:[Entry] = []
    private var segment = 0
    var query:String { (search.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines) }
    var selection:Int { segment }
    func render() {}
    func compose() {}
    func back() { finishDetail() }
    func menu() {}
    private lazy var add = GlyphButton("plus","New") { [weak self] in self?.stopEditing(); self?.compose() }
    fileprivate lazy var more = GlyphButton("ellipsis","More") { [weak self] in self?.stopEditing(); self?.menu() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TideTheme.paper.color
        let safe = view.safeAreaLayoutGuide
        let close = GlyphButton("chevron.backward","Back") { [weak self] in self?.back() }
        self.close = close
        view.install(close); view.install(heading); view.install(actions)
        heading.textAlignment = .center; heading.numberOfLines = 1
        heading.accessibilityTraits.insert(.header)
        heading.adjustsFontSizeToFitWidth = true; heading.minimumScaleFactor = 0.65
        actions.addArrangedSubview(add); actions.addArrangedSubview(more); actions.spacing = 6
        if #unavailable(iOS 26) {
            for b in [add,more,close] { b.backgroundColor = TideTheme.floating.color; b.tintColor = TideTheme.ink.color }
        }
        view.install(filters); filters.install(choices)
        choices.distribution = .fill
        if usesFileTabs {
            // Keep the reader's clipping boundary stationary when the list moves.
            let viewport = UIView()
            viewport.clipsToBounds = true
            view.install(viewport)
            viewport.install(table)
            table.pinEdges(to:viewport)
            view.sendSubviewToBack(viewport)
            view.clipsToBounds = true
        } else {
            view.install(table)
            view.sendSubviewToBack(table)
        }
        table.backgroundColor = .clear
        table.contentInsetAdjustmentBehavior = .never
        table.separatorStyle = .none; table.keyboardDismissMode = .interactive
        table.dataSource = self; table.delegate = self; table.estimatedRowHeight = 68
        table.register(CollectionCell.self,forCellReuseIdentifier:"entry")
        table.contentInset = UIEdgeInsets(top:12,left:0,bottom:14,right:0)
        search.returnKeyType = .search; search.delegate = self
        search.autocorrectionType = .no; search.autocapitalizationType = .none
        search.clearButtonMode = .whileEditing
        search.addAction(UIAction { [weak self] _ in self?.render() },for:.editingChanged)
        view.addLayoutGuide(reader)
        styleSearch(search,radius:TideTheme.compactComposerRadius)
        search.textAlignment = .natural
        search.font = TideTheme.TypeRole.aside.font
        search.adjustsFontForContentSizeCategory = true
        bottom.addArrangedSubview(search)
        view.install(bottom)
        table.tideEdges(top:[filters,close,more,add],bottom:[bottom])
        FooterFade().install(over:usesFileTabs ? table.superview ?? table : table,from:bottom.topAnchor,across:view)
        let anchor = bottom.bottomAnchor.constraint(equalTo:view.keyboardLayoutGuide.topAnchor,constant:-10)
        searchBottom = anchor
        NSLayoutConstraint.activate([
            search.heightAnchor.constraint(greaterThanOrEqualToConstant:TideTheme.inputHeight),anchor,
            bottom.leadingAnchor.constraint(equalTo:reader.leadingAnchor,constant:16),bottom.trailingAnchor.constraint(equalTo:reader.trailingAnchor,constant:-16)
        ])
        table.tidePageEdges(floatingFooter:true)
        let listTop = table.topAnchor.constraint(equalTo:view.topAnchor)
        readerWidth = reader.widthAnchor.constraint(equalTo:safe.widthAnchor)
        readerWidth.priority = .init(999)
        chrome = DuoHeader(in:view,lead:close,trail:actions,title:heading)
        NSLayoutConstraint.activate([
            reader.centerXAnchor.constraint(equalTo:safe.centerXAnchor),readerWidth,
            reader.widthAnchor.constraint(lessThanOrEqualToConstant:820),
            reader.topAnchor.constraint(equalTo:safe.topAnchor),
            reader.bottomAnchor.constraint(equalTo:safe.bottomAnchor),
            heading.centerXAnchor.constraint(equalTo:reader.centerXAnchor),heading.centerYAnchor.constraint(equalTo:chrome.row.centerYAnchor),
            heading.widthAnchor.constraint(lessThanOrEqualTo:reader.widthAnchor,constant:-44),
            filters.topAnchor.constraint(equalTo:chrome.row.bottomAnchor,constant:20),
            filters.leadingAnchor.constraint(equalTo:reader.leadingAnchor),filters.trailingAnchor.constraint(equalTo:reader.trailingAnchor),
            choices.leadingAnchor.constraint(greaterThanOrEqualTo:filters.leadingAnchor,constant:20),
            choices.centerXAnchor.constraint(equalTo:filters.centerXAnchor),
            choices.topAnchor.constraint(equalTo:filters.topAnchor),choices.bottomAnchor.constraint(equalTo:filters.bottomAnchor),
            listTop,table.bottomAnchor.constraint(equalTo:view.bottomAnchor),
            table.leadingAnchor.constraint(equalTo:reader.leadingAnchor),table.trailingAnchor.constraint(equalTo:reader.trailingAnchor)
        ])
    }
    override func viewWillDisappear(_ animated:Bool) {
        super.viewWillDisappear(animated)
        stopEditing()
    }
    func stopEditing() { search.resignFirstResponder() }
    override func accessibilityPerformEscape()->Bool { if search.isFirstResponder { stopEditing() } else { back() }; return true }
    func textFieldShouldReturn(_ textField:UITextField)->Bool { stopEditing(); return true }
    func configure(_ name:String, hint:String, tabs:[String], plus:String?, options:Bool = false, initialTab:Int = 0) {
        heading.text = name
        search.text = nil
        search.attributedPlaceholder = NSAttributedString(string:hint,attributes:[.foregroundColor:TideTheme.secondary.color])
        search.accessibilityLabel = hint
        add.isHidden = plus == nil; add.accessibilityLabel = plus; more.isHidden = !options
        view.setNeedsLayout()
        for v in choices.arrangedSubviews { v.removeFromSuperview() }
        noFilters.isActive = false
        slidingTabs = nil
        if !tabs.isEmpty { installSlidingTabs(tabs) }
        filters.isHidden = tabs.isEmpty
        noFilters.isActive = tabs.isEmpty
        setTab(initialTab)
    }
    private func installSlidingTabs(_ titles:[String]) {
        let control = GlassTabs(titles)
        control.accessibilityIdentifier = titles.count == 4 ? "spaceTabs" : "collectionTabs"
        control.changed = { [weak self] index in self?.slide(to:index) }
        control.follow(table)
        slidingTabs = control
        choices.addArrangedSubview(control)
        table.tideEdges(top:[control],bottom:[])
    }

    private func slide(to index:Int) {
        guard let control = slidingTabs, index != segment, control.buttons.indices.contains(index) else { return }
        setTab(index)
        render()
    }

    func setTab(_ index:Int) {
        segment = index
        if let control = slidingTabs, control.selected != index { control.select(index,animated:true) }
        table.setContentOffset(CGPoint(x:0,y:-table.adjustedContentInset.top),animated:false)
    }
    func show(_ rows:[Entry], empty:String, detail:String = "", icon:String = "magnifyingglass") {
        let searching = !query.isEmpty
        entries = rows.isEmpty ? [Entry(title:searching ? L10n.string("vault.library.no_results", table: .vault) : empty,
            detail:searching ? L10n.string("vault.library.try_another_search", table: .vault) : detail,
            icon:searching ? "magnifyingglass" : icon,style:.empty)] : rows
        table.reloadData()
    }
    func problem(_ message:String) {
        ActionPalette(message).show(in:self,submit:"OK") { _ in }
    }
    func tableView(_ tableView:UITableView,numberOfRowsInSection section:Int)->Int { entries.count }
    func tableView(_ tableView:UITableView,cellForRowAt indexPath:IndexPath)->UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier:"entry",for:indexPath) as! CollectionCell
        cell.bind(entries[indexPath.row])
        return cell
    }
    func tableView(_ tableView:UITableView,didSelectRowAt indexPath:IndexPath) {
        table.deselectRow(at:indexPath,animated:true)
        guard entries.indices.contains(indexPath.row),let action = entries[indexPath.row].open else { return }
        stopEditing(); TouchFeedback.shared.play(.detent); action()
    }
}

private final class CollectionCell: UITableViewCell {
    private var sketch:InkSketch?
    private var sketched:InkSketch.Kind?
    private let tile = UIView()
    private let stack = UIStackView()
    private let mark = UIImageView()
    private let name = label("",.aside)
    private let detail = label("",.meta,color:TideTheme.reply)
    private let extra = PressFeedbackButton()
    private var onMore:(()->Void)?
    private var top:NSLayoutConstraint!
    private var bottom:NSLayoutConstraint!
    private var width:NSLayoutConstraint!
    private var height:NSLayoutConstraint!

    override init(style:UITableViewCell.CellStyle,reuseIdentifier:String?) {
        super.init(style:style,reuseIdentifier:reuseIdentifier)
        backgroundColor = .clear; selectionStyle = .none
        contentView.install(tile); tile.layer.cornerCurve = .continuous
        let text = UIStackView(arrangedSubviews:[name,detail]); text.axis = .vertical; text.spacing = 3
        mark.contentMode = .center; mark.layer.cornerCurve = .continuous; mark.layer.cornerRadius = 11
        stack.spacing = 14; stack.alignment = .center
        for v in [mark,text,extra] { stack.addArrangedSubview(v) }
        tile.install(stack)
        extra.tintColor = TideTheme.secondary.color
        extra.addAction(UIAction { [weak self] _ in self?.onMore?() },for:.touchUpInside)
        width = mark.widthAnchor.constraint(equalToConstant:40)
        height = mark.heightAnchor.constraint(equalTo:mark.widthAnchor)
        top = stack.topAnchor.constraint(equalTo:tile.topAnchor)
        bottom = stack.bottomAnchor.constraint(equalTo:tile.bottomAnchor)
        bottom.priority = .init(999)
        for c: NSLayoutConstraint in [width,height,extra.heightAnchor.constraint(equalToConstant:44),extra.widthAnchor.constraint(equalToConstant:44)] {
            c.priority = .init(999); c.isActive = true
        }
        NSLayoutConstraint.activate([
            tile.topAnchor.constraint(equalTo:contentView.topAnchor,constant:6),tile.bottomAnchor.constraint(equalTo:contentView.bottomAnchor,constant:-6),
            tile.leadingAnchor.constraint(equalTo:contentView.leadingAnchor,constant:22),tile.trailingAnchor.constraint(equalTo:contentView.trailingAnchor,constant:-22),
            stack.leadingAnchor.constraint(equalTo:tile.leadingAnchor),stack.trailingAnchor.constraint(equalTo:tile.trailingAnchor),
            top,bottom
        ])
    }
    required init?(coder:NSCoder) { fatalError() }
    func bind(_ row:CollectionBrowser.Entry) {
        let card = row.style == .suggestion
        let empty = row.style == .empty
        let heading = row.style == .heading
        let inset:CGFloat = card ? 18 : heading ? 20 : 0
        stack.axis = empty ? .vertical : .horizontal
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top:0,leading:inset,bottom:0,trailing:inset)
        top.constant = empty ? 68 : card ? 16 : heading ? 8 : 5
        bottom.constant = card ? -16 : heading ? 0 : -5
        tile.alpha = 1; tile.transform = .identity
        tile.backgroundColor = card ? TideTheme.floating.color : .clear
        tile.layer.cornerRadius = card ? 19 : 0
        tile.layer.borderWidth = card ? 1 / traitCollection.displayScale : 0
        tile.layer.borderColor = UIColor.separator.cgColor
        let drawing = empty ? InkSketch.kind(for:row.icon) : nil
        if drawing != sketched {
            sketch?.removeFromSuperview()
            sketch = drawing.map { InkSketch($0,side:104) }
            sketched = drawing
            if let sketch { stack.insertArrangedSubview(sketch,at:0) }
        }
        stack.spacing = empty ? 16 : 14
        mark.image = heading ? nil : glyph(row.icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:empty ? 32 : 20,weight:.medium))
        mark.tintColor = row.color
        mark.backgroundColor = card || empty ? .clear : TideTheme.floating.color
        mark.isHidden = heading || drawing != nil
        width.constant = card ? 28 : row.icon == "lock" ? 50 : 40
        name.text = row.title; name.numberOfLines = card || empty ? 0 : 2
        name.font = drawing != nil ? TideTheme.serif(24,.regular,.title2) : (heading || empty ? TideTheme.TypeRole.list : .aside).font
        name.textColor = heading ? TideTheme.reply.color : TideTheme.ink.color
        name.textAlignment = empty ? .center : .natural
        detail.text = row.detail; detail.isHidden = row.detail.isEmpty
        detail.textAlignment = name.textAlignment
        onMore = row.more; extra.isHidden = onMore == nil
        extra.setImage(glyph(row.accessory ?? "ellipsis"),for:.normal)
        extra.accessibilityLabel = L10n.string("accessibility.dot_checkpoints.more", table: .accessibility) + ", " + row.title
        isAccessibilityElement = true
        accessibilityTraits = heading ? .header : row.open == nil ? .staticText : .button
        accessibilityLabel = [row.title,row.detail].filter { !$0.isEmpty }.joined(separator:", ")
        accessibilityCustomActions = row.more.map { action in
            [UIAccessibilityCustomAction(name:L10n.string("vault.library.more", table: .vault)) { _ in action(); return true }]
        }
    }
    override func setHighlighted(_ highlighted:Bool,animated:Bool) {
        super.setHighlighted(highlighted,animated:animated)
        guard accessibilityTraits.contains(.button) else { return }
        UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0 : (highlighted ? 0.08 : 0.20),
                       delay:0,options:[.beginFromCurrentState,.allowUserInteraction]) {
            self.tile.alpha = highlighted ? 0.65 : 1
            self.tile.transform = highlighted && !UIAccessibility.isReduceMotionEnabled ? CGAffineTransform(scaleX:0.98,y:0.98) : .identity
        }
    }
}

final class LibraryController: CollectionBrowser,PageLevels, QLPreviewControllerDataSource, QLPreviewControllerDelegate, UIDocumentPickerDelegate {
    enum Section { case files, projects }
    private enum Page { case root, project(String), assign(String), locked }
    private let section:Section
    fileprivate override var usesFileTabs:Bool { section == .files }
    private let archive:ChatArchive
    var onUnlocked:((UUID)->Void)?
    private let openThread:(UUID)->Void
    private let media = MediaSelection()
    private var library = LibraryIndex()
    private var threads:[LocalThread] = []
    private var page = Page.root
    private let pages = TidePageStack()
    private var previousPages:[(Page,String,Int,CGPoint)] = []
    private lazy var returnPan = UIScreenEdgePanGestureRecognizer(target:self,action:#selector(revealParent(_:)))
    @objc private func revealParent(_ pan:UIScreenEdgePanGestureRecognizer) {
        pages.drive(pan,in:view) { [weak self] in self?.restorePage() }
    }
    private var alphabetical = false
    private var preview:URL?
    private var authentication:LAContext?
    private var loaded = false
    private var available:[LocalThread] { threads.filter { !$0.belongsToDesk && $0.deleted == nil && $0.locked != true && $0.archived != true } }
    private let lockedTitle = L10n.string("vault.library.locked_chats", table: .vault)
    private let addChat = L10n.string("vault.library.add_a_conversation", table: .vault)
    private let newProject = L10n.string("vault.library.new_project", table: .vault)
    private let importFiles = L10n.string("vault.library.add_files", table: .vault)
    private let importShared = L10n.string("vault.library.import_shared_project", table: .vault)

    init(section:Section,archive:ChatArchive,openThread:@escaping(UUID)->Void) {
        self.section = section; self.archive = archive; self.openThread = openThread
        super.init(nibName:nil,bundle:nil)
        _ = asPage()
    }
    required init?(coder:NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        returnPan.edges = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? .right : .left
        returnPan.isEnabled = false
        view.addGestureRecognizer(returnPan)
        table.panGestureRecognizer.require(toFail:returnPan)
        if section == .files { installSortMenu() }
        media.host = self; media.receive = { [weak self] in self?.addFile($0) }
        NotificationCenter.default.addObserver(self,selector:#selector(relock),name:UIApplication.didEnterBackgroundNotification,object:nil)
        load()
    }
    private func load() {
        do {
            let index = try LibraryIndex.load(in:archive)
            threads = try archive.latestThreads()
            library = index; loaded = true
            browse(.root)
        } catch {
            configure(L10n.string("vault.library.retry", table: .vault),hint:L10n.string("vault.library.search", table: .vault),tabs:[],plus:nil)
            show([Entry(title:L10n.string("vault.library.couldn_t_load_the_library", table: .vault),detail:L10n.string("vault.library.retry", table: .vault),icon:"arrow.clockwise",open:{ [weak self] in self?.load() })],empty:"")
        }
    }
    var holdsReturn:Bool { !previousPages.isEmpty }
    func returned() {
        authentication?.invalidate()
        media.invalidatePending()
    }
    @objc private func relock() {
        authentication?.invalidate(); authentication = nil
        if case .locked = page {
            stopEditing()
            browse(.root)
        }
    }
    private func browse(_ next:Page,restoring:Bool = false) {
        if !restoring {
            if case .root = next {
                pages.reset()
                previousPages.removeAll()
            } else {
                previousPages.append((page,search.text ?? "",selection,table.contentOffset))
                pages.push(view)
            }
        }
        returnPan.isEnabled = !previousPages.isEmpty
        page = next
        let all = L10n.string("vault.library.all", table: .vault)
        switch next {
        case .root where section == .files:
            configure(L10n.string("vault.files_room.files", table: .vault),hint:L10n.string("vault.library.search", table: .vault),tabs:[
                L10n.string("vault.library.suggested", table: .vault),L10n.string("vault.library.favorites", table: .vault),L10n.string("vault.library.images", table: .vault),all
            ],plus:importFiles,options:true,initialTab:3)
        case .root:
            configure(L10n.string("vault.library.projects", table: .vault),hint:L10n.string("vault.library.search_projects", table: .vault),
                      tabs:[all,L10n.string("vault.library.created_by_you", table: .vault),L10n.string("vault.library.shared_with_you", table: .vault)],plus:newProject)
        case .project(let name):
            configure(name,hint:L10n.string("vault.library.search", table: .vault),tabs:[],plus:addChat,options:true)
        case .assign:
            configure(addChat,hint:L10n.string("vault.library.search", table: .vault),tabs:[],plus:nil)
        case .locked:
            configure(lockedTitle,hint:L10n.string("vault.library.search", table: .vault),tabs:[],plus:nil)
        }
        render()
        UIAccessibility.post(notification:.screenChanged,argument:heading)
    }
    override var hasPages:Bool { !previousPages.isEmpty }
    override func back() {
        stopEditing()
        guard !previousPages.isEmpty else {
            authentication?.invalidate()
            media.invalidatePending()
            super.back()
            return
        }
        pages.pop(view) { [weak self] in self?.restorePage() }
    }
    private func restorePage() {
        guard let (route,filter,tab,offset) = previousPages.popLast() else { return }
        stopEditing()
        browse(route,restoring:true)
        search.text = filter
        setTab(tab)
        render()
        table.layoutIfNeeded()
        table.contentOffset = offset
    }
    private func change(_ edit:(inout LibraryIndex)throws->Void) throws {
        var copy = library
        try edit(&copy)
        try copy.save(in:archive)
        library = copy
        render()
    }
    private func matches(_ value:String)->Bool { query.isEmpty || value.localizedStandardContains(query) }
    private func enter(_ id:UUID) {
        if case .locked = page, let onUnlocked, threads.contains(where:{ $0.id == id && $0.locked == true && $0.deleted == nil }) {
            finishDetail { onUnlocked(id) }
        } else {
            finishDetail { [openThread] in openThread(id) }
        }
    }

    override func render() {
        guard loaded else { return }
        switch page {
        case .root where section == .files: renderFiles()
        case .root:
            var entries:[Entry] = []
            if selection != 2 {
                if matches(lockedTitle) {
                    entries.append(Entry(title:lockedTitle,icon:"lock",open:{ [weak self] in self?.unlock() }))
                }
                for name in library.names(in:available) where matches(name) {
                    let count = available.lazy.filter { $0.project == name }.count
                    entries.append(Entry(title:name,detail:L10n.string("vault.library.chats", table: .vault) + " · \(count)",icon:"folder",open:{ [weak self] in self?.browse(.project(name)) }))
                }
            }
            if selection != 1 {
                for snapshot in library.shared where matches(snapshot.project) {
                    entries.append(Entry(title:snapshot.project,detail:L10n.string("vault.library.shared_copy", table: .vault),icon:"person.2",more:{ [weak self] in
                        self?.removeSnapshot(snapshot)
                    },open:{ [weak self] in self?.viewSnapshot(snapshot) }))
                }
            }
            if selection == 2 && query.isEmpty {
                entries.append(Entry(title:importShared,detail:L10n.string("vault.library.open_a_text_copy_from", table: .vault),icon:"square.and.arrow.down",open:{ [weak self] in self?.pickSnapshot() }))
            }
            show(entries,empty:L10n.string("vault.library.no_projects", table: .vault),icon:"folder")
        case .project(let name):
            let chats = available.filter { $0.project == name }
            show(chatRows(chats),empty:L10n.string("vault.library.no_conversations_yet", table: .vault),detail:L10n.string("vault.library.tap_to_add_a_conversation", table: .vault),icon:"folder")
        case .assign(let name):
            show(chatRows(available.filter { $0.project != name }),empty:L10n.string("vault.library.no_other_conversations", table: .vault),icon:"text.bubble")
        case .locked:
            show(chatRows(threads.filter { $0.deleted == nil && $0.locked == true }),empty:L10n.string("vault.library.no_locked_chats", table: .vault),icon:"lock")
        }
    }
    private func chatRows(_ chats:[LocalThread])->[Entry] {
        chats.filter { matches($0.title) || $0.turns.contains { matches($0.excerpt) } }.map { thread in
            var row = Entry(title:thread.title,detail:thread.turns.last?.previewLine ?? "",icon:"text.bubble",open:{ [weak self] in self?.enter(thread.id) })
            if case .assign(let name) = page {
                row.detail = thread.project ?? row.detail
                row.icon = "plus.circle"
                row.open = { [weak self] in self?.assign(thread,to:name) }
            } else if case .project = page {
                row.more = { [weak self] in self?.assign(thread,to:nil) }
                row.accessory = "minus.circle"
            }
            return row
        }
    }
    private func assign(_ thread:LocalThread,to name:String?) {
        let save = { [weak self] in
            guard let self else { return }
            do {
                var updated = thread; updated.project = name; updated.updated = Date()
                try archive.store(updated)
                threads = try archive.latestThreads()
                if let name { browse(.project(name)) } else { render() }
            } catch { problem(error.localizedDescription) }
        }
        if let previous = thread.project,!previous.isEmpty {
            let title = name == nil ? L10n.string("vault.library.remove_from_project", table: .vault) : L10n.string("vault.library.move_to_this_project", table: .vault)
            ActionPalette(title,detail:thread.title + " · " + previous).show(in:self,submit:name == nil ? L10n.string("vault.library.remove", table: .vault) : L10n.string("vault.library.move", table: .vault)) { _ in save() }
        } else { save() }
    }
    private func unlock() {
        guard authentication == nil else { return }
        let context = LAContext()
        authentication = context
        Task { [weak self] in
            do {
                let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication,localizedReason:L10n.string("vault.library.view_locked_chats", table: .vault))
                guard let self, self.authentication === context else { return }
                self.authentication = nil
                if ok { self.threads = try self.archive.latestThreads(); self.browse(.locked) }
            } catch {
                guard let self,self.authentication === context else { return }
                self.authentication = nil
                if let failure = error as? LAError,[.userCancel,.systemCancel,.appCancel].contains(failure.code) { return }
                self.problem(error.localizedDescription)
            }
        }
    }

    override func compose() {
        if case .project(let name) = page { browse(.assign(name)); return }
        if section == .files {
            ActionPalette(importFiles,items:[
                PaletteItem(L10n.string("vault.library.photo_library", table: .vault),icon:"photo") { [weak self] in self?.media.photos() },
                PaletteItem(L10n.string("vault.files_room.files", table: .vault),icon:"folder") { [weak self] in self?.media.documents() }
            ]).show(in:self)
        } else if selection == 2 { pickSnapshot() }
        else {
            let prompt = ActionPalette(newProject)
            prompt.field(L10n.string("vault.library.project_name", table: .vault))
            prompt.canSubmit = { !(($0.first ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty) }
            prompt.show(in:self,submit:L10n.string("vault.library.create_project", table: .vault)) { [weak self] values in
                guard let self,let raw = values.first else { return }
                do {
                    try change { try $0.create(raw,threads:self.threads) }
                    browse(.project(raw.trimmingCharacters(in:.whitespacesAndNewlines)))
                } catch { problem(error.localizedDescription) }
            }
        }
    }

    override func menu() {
        if case .project(let name) = page {
            let chats = available.filter { $0.project == name }
            if chats.isEmpty {
                ActionPalette(L10n.string("vault.library.delete_empty_project", table: .vault),detail:name).show(in:self,submit:"Delete",destructive:true) { [weak self] _ in
                    guard let self else { return }
                    do { try change { $0.projects.removeAll { $0 == name } }; browse(.root) }
                    catch { problem(error.localizedDescription) }
                }
                return
            }
            ActionPalette(L10n.string("vault.library.share_a_text_copy", table: .vault),
                detail:L10n.string("vault.library.includes_every_visible_chat_in", table: .vault)
            ).show(in:self,submit:"Share") { [weak self] _ in
                guard let self else { return }
                let texts = chats.map { chat in
                    ([chat.title] + chat.turns.filter { !$0.content.isEmpty }.map { $0.displayName + "\n" + $0.content }).joined(separator:"\n\n")
                }
                do {
                    let data = try JSONEncoder().encode(LibraryIndex.Snapshot(project:name,transcripts:texts))
                    guard data.count <= 8*1024*1024 else { throw ChatFault(status:0,message:L10n.string("errors.library.maximum_file_size_is_8", table: .errors)) }
                    let url = try self.temporary(data,extension:"json")
                    self.share(url)
                } catch { self.problem(error.localizedDescription) }
            }
        }
    }

    private func installSortMenu() {
        more.accessibilityIdentifier = "files.sort"
        more.accessibilityLabel = L10n.string("accessibility.library.sort_files", table: .accessibility)
        let titles = [L10n.string("vault.library.newest_first", table: .vault),L10n.string("vault.library.file_name", table: .vault)]
        let menu = UIMenu(options:.singleSelection,children:titles.enumerated().map { index,title in
            UIAction(title:title,image:UIImage(icon:index == 0 ? "clock" : "textformat.abc"),
                     state:alphabetical == (index == 1) ? .on : .off) { [weak self] _ in
                guard let self, alphabetical != (index == 1) else { return }
                alphabetical = index == 1
                render()
            }
        })
        more.unfold { menu }
    }
    private func pickSnapshot() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes:[.json],asCopy:true)
        picker.delegate = self
        present(picker,animated:true)
    }
    func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]) {
        guard let url = urls.first else { return }
        do {
            guard let bytes = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize,bytes <= 8*1024*1024 else {
                throw ChatFault(status:0,message:L10n.string("errors.library.maximum_file_size_is_8", table: .errors))
            }
            var copy = try JSONDecoder().decode(LibraryIndex.Snapshot.self,from:Data(contentsOf:url))
            guard !copy.project.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,!copy.transcripts.isEmpty else {
                throw ChatFault(status:0,message:L10n.string("errors.library.this_project_is_empty", table: .errors))
            }
            copy.id = UUID()
            search.text = nil
            try change { $0.shared.insert(copy,at:0) }
        } catch { problem(error.localizedDescription) }
    }
    private func removeSnapshot(_ copy:LibraryIndex.Snapshot) {
        ActionPalette(L10n.string("vault.library.remove_this_copy", table: .vault),detail:copy.project).show(in:self,submit:"Delete",destructive:true) { [weak self] _ in
            guard let self else { return }
            do { try change { $0.shared.removeAll { $0.id == copy.id } } }
            catch { problem(error.localizedDescription) }
        }
    }
    private func viewSnapshot(_ copy:LibraryIndex.Snapshot) {
        let text = ([copy.project] + copy.transcripts).joined(separator:"\n\n────────\n\n")
        do { display(try temporary(Data(text.utf8),extension:"txt")) }
        catch { problem(error.localizedDescription) }
    }
    private func temporary(_ data:Data,extension ext:String)throws->URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Project-\(UUID().uuidString).\(ext)")
        try data.write(to:url,options:[.atomic,.completeFileProtection]); return url
    }
    private func addFile(_ item:DraftFile) {
        do {
            let file = try archive.attach(item)
            do {
                search.text = nil; setTab(3)
                try change { $0.imports.append(.init(file:file,date:Date())) }
            } catch {
                try? FileManager.default.removeItem(at:archive.folder.appendingPathComponent(file.id.uuidString))
                throw error
            }
        } catch { problem(error.localizedDescription) }
    }
    private func renderFiles() {
        var files = library.files(in:threads).filter { matches($0.file.name) || matches($0.thread?.title ?? "") }
        if selection == 0 {
            files = Array(files.filter { library.favorites.contains($0.file.id) } + files.filter { !library.favorites.contains($0.file.id) }.prefix(24))
        } else if selection == 1 { files = files.filter { library.favorites.contains($0.file.id) } }
        else if selection == 2 { files = files.filter(\.isImage) }
        if alphabetical { files.sort { $0.file.name.localizedStandardCompare($1.file.name) == .orderedAscending } }
        let formatter = RelativeDateTimeFormatter()
        let now = Date()
        let rows = files.map { entry in
            let pdf = entry.file.mime == "application/pdf" || entry.file.name.lowercased().hasSuffix(".pdf")
            let age = now.timeIntervalSince(entry.date)
            let detail = age < 60 ? L10n.string("vault.library.just_now", table: .vault) : formatter.localizedString(for:entry.date,relativeTo:now)
            return Entry(title:entry.file.name,detail:detail,
                         icon:entry.isImage ? "photo" : pdf ? "doc.richtext" : "doc",
                         color:pdf ? .systemRed : .systemBlue,accessory:library.favorites.contains(entry.file.id) ? "star.fill" : nil,
                         more:{ [weak self] in self?.fileMenu(entry) },open:{ [weak self] in self?.openFile(entry) })
        }
        let title = selection == 1 ? L10n.string("vault.library.no_favorites_yet", table: .vault) : selection == 2 ? L10n.string("vault.library.no_images_yet", table: .vault) : L10n.string("vault.library.no_files_yet", table: .vault)
        show(rows,empty:title,detail:selection == 1 ? L10n.string("vault.library.use_a_file_s_menu", table: .vault) :
            L10n.string("vault.library.tap_to_add_files_or", table: .vault),icon:selection == 1 ? "star" : selection == 2 ? "photo" : "doc")
    }
    private func fileMenu(_ item:LibraryIndex.File) {
        let favorite = library.favorites.contains(item.file.id)
        let title = favorite ? L10n.string("vault.library.remove_from_favorites", table: .vault) : L10n.string("vault.library.add_to_favorites", table: .vault)
        var items = [
            PaletteItem(title,icon:favorite ? "star.slash" : "star") { [weak self] in
                guard let self else { return }
                do { try change { $0.favorites.formSymmetricDifference([item.file.id]) } }
                catch { problem(error.localizedDescription) }
            },
            PaletteItem("Share") { [weak self] in self?.openFile(item,shareOnly:true) }
        ]
        if let thread = item.thread {
            items.append(PaletteItem(L10n.string("vault.library.open_conversation", table: .vault),icon:"text.bubble") { [weak self] in self?.enter(thread.id) })
        } else {
            items.append(PaletteItem("Delete",destructive:true) { [weak self] in self?.removeFile(item.file) })
        }
        ActionPalette(item.file.name,items:items).show(in:self)
    }
    private func removeFile(_ file:LocalAttachment) {
        ActionPalette(L10n.string("vault.library.delete_this_file", table: .vault),detail:file.name).show(in:self,submit:"Delete",destructive:true) { [weak self] _ in
            guard let self else { return }
            do {
                try change { $0.imports.removeAll { $0.file.id == file.id }; $0.favorites.remove(file.id) }
                try FileManager.default.removeItem(at:archive.folder.appendingPathComponent(file.id.uuidString))
            } catch { problem(error.localizedDescription) }
        }
    }
    private func openFile(_ item:LibraryIndex.File,shareOnly:Bool = false) {
        do {
            let url = try archive.export(item.file)
            if shareOnly { share(url) } else { display(url) }
        } catch {
            if let thread = item.thread {
                ActionPalette(L10n.string("vault.library.file_unavailable_on_this_device", table: .vault),items:[
                    PaletteItem(L10n.string("vault.library.open_conversation", table: .vault),icon:"text.bubble") { [weak self] in self?.enter(thread.id) }
                ]).show(in:self)
            } else { problem(error.localizedDescription) }
        }
    }
    private func share(_ url:URL) {
        let sheet = ReplyShareController(files:[url], cleanupURL:url)
        present(sheet,animated:true)
    }
    private func display(_ url:URL) {
        if previewPhoto(at:url) { try? FileManager.default.removeItem(at:url); return }
        if openReadableFile(url,removeAfter:true) { return }
        guard QLPreviewController.canPreview(url as NSURL) else { share(url); return }
        preview = url
        let ql = QLPreviewController()
        ql.delegate = self; ql.dataSource = self
        present(ql,animated:true)
    }
    func numberOfPreviewItems(in controller:QLPreviewController)->Int { preview == nil ? 0 : 1 }
    func previewController(_ controller:QLPreviewController,previewItemAt index:Int)->QLPreviewItem { preview! as NSURL }
    func previewControllerDidDismiss(_ controller:QLPreviewController) {
        if let preview { try? FileManager.default.removeItem(at:preview) }
        preview = nil
    }
}
