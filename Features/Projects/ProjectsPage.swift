import UIKit

/// The Projects tab: every project on one quiet list, or an invitation to
/// start the first one.
final class ProjectsPage:UIViewController,UITableViewDataSource,UITableViewDelegate,UITextFieldDelegate {
    var open:((UUID)->Void)?
    var create:(()->Void)?
    var edit:((Project)->Void)?
    var manageChats:(()->Void)?
    var failed:((String)->Void)?
    /// Tells the host whether the button under the list is needed.
    var contentChanged:(()->Void)?
    var isEmpty:Bool { ProjectDesk.shared.projects.isEmpty }
    private(set) var ready = false

    private enum Order:String { case recent, name }
    private struct Section { var title:String?; var items:[Project] }
    private let table = UITableView(frame:.zero,style:.plain)
    private let heading = UILabel()
    private let field = UISearchTextField()
    private let tools = UIStackView()
    private let toolGlass = UIVisualEffectView()
    private let find = PressFeedbackButton(type:.custom)
    private let filter = PressFeedbackButton(type:.custom)
    private let invitation = ProjectInvitation()
    private let nothing = label("No matching projects",.aside,color:TideTheme.secondary)
    private var sections:[Section] = []
    private var searching = false
    private var unreadOnly = false
    private var order = Order(rawValue:UserDefaults.standard.string(forKey:"projects.order") ?? "") ?? .recent
    private var line:NSLayoutConstraint!
    private var rail:DuoActionRail?
    private var railPins:[NSLayoutConstraint] = []
    private var edges:[NSLayoutConstraint] = []
    /// The menu button this page shares its first line with.
    weak var anchor:UIView? { didSet { if isViewLoaded { align() } } }
    weak var footer:UIView? { didSet { if isViewLoaded { frameEdges() } } }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.dataSource = self
        table.delegate = self
        table.contentInsetAdjustmentBehavior = .never
        table.keyboardDismissMode = .interactive
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 58
        table.sectionHeaderTopPadding = 0
        table.showsVerticalScrollIndicator = false
        table.register(ProjectRow.self,forCellReuseIdentifier:"project")
        PeekPress(on:table) { [weak self] point in
            guard let self, let path = table.indexPathForRow(at:point), let cell = table.cellForRow(at:path) else { return nil }
            let id = sections[path.section].items[path.row].id
            return .init(source:cell,area:cell.bounds.insetBy(dx:8,dy:0),radius:22,items:commands(for:id),open:{ [weak self] in self?.open?(id) })
        }
        view.install(table)
        view.install(invitation)
        invitation.start = { [weak self] in self?.create?() }
        view.install(nothing)
        nothing.textAlignment = .center
        nothing.isHidden = true

        heading.text = L10n.string("Projects",table:.common)
        heading.font = UIFontMetrics(forTextStyle:.title2).scaledFont(for:.face(ofSize:23,weight:.bold))
        heading.adjustsFontForContentSizeCategory = true
        heading.textColor = TideTheme.ink.color
        heading.accessibilityTraits.insert(.header)
        view.install(heading)

        toolGlass.effect = glassMaterial(interactive:true)
        if toolGlass.effect == nil { toolGlass.backgroundColor = TideTheme.button.color }
        toolGlass.roundGlass(TideTheme.hit / 2)
        view.install(toolGlass)
        for (button,symbol,name) in [(find,"magnifyingglass","Search projects"),(filter,"filter","Sort and filter")] {
            button.setImage(glyph(symbol),for:.normal)
            button.tintColor = TideTheme.ink.color
            button.accessibilityLabel = L10n.string(name,table:.common)
            button.widthAnchor.constraint(equalToConstant:48).isActive = true
            button.heightAnchor.constraint(equalToConstant:TideTheme.hit).isActive = true
            button.imageView?.contentMode = .scaleAspectFit
            tools.addArrangedSubview(button)
        }
        find.accessibilityIdentifier = "projects-search"
        filter.accessibilityIdentifier = "projects-filter"
        find.addAction(UIAction { [weak self] _ in self?.search(true) },for:.touchUpInside)
        filter.unfold { [weak self] in self.map { UIMenu(children:$0.choices()) } }
        toolGlass.contentView.install(tools)
        tools.pinEdges(to:toolGlass.contentView)

        styleSearch(field,radius:TideTheme.hit / 2)
        field.attributedPlaceholder = NSAttributedString(string:L10n.string("Search projects",table:.common),attributes:[.foregroundColor:TideTheme.secondary.color])
        field.font = .face(forTextStyle:.body)
        field.returnKeyType = .search
        field.delegate = self
        field.isHidden = true
        field.accessibilityIdentifier = "projects-field"
        field.addAction(UIAction { [weak self] _ in self?.arrange() },for:.editingChanged)
        let close = UIButton(type:.custom)
        close.setImage(glyph("xmark"),for:.normal)
        close.tintColor = TideTheme.secondary.color
        close.accessibilityLabel = L10n.string("Close",table:.common)
        close.frame = CGRect(x:0,y:0,width:TideTheme.hit,height:TideTheme.hit)
        close.addAction(UIAction { [weak self] _ in self?.search(false) },for:.touchUpInside)
        field.rightView = close
        field.rightViewMode = .always
        field.clearButtonMode = .never
        view.install(field)

        let safe = view.safeAreaLayoutGuide
        line = toolGlass.topAnchor.constraint(equalTo:safe.topAnchor)
        edges = [heading.leadingAnchor.constraint(equalTo:safe.leadingAnchor),
                 toolGlass.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
                 field.leadingAnchor.constraint(equalTo:safe.leadingAnchor)]
        NSLayoutConstraint.activate(edges + [
            line,
            heading.topAnchor.constraint(equalTo:field.bottomAnchor,constant:22),
            heading.trailingAnchor.constraint(lessThanOrEqualTo:safe.trailingAnchor,constant:-TideTheme.margin),
            field.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-20),
            field.topAnchor.constraint(equalTo:safe.topAnchor,constant:12),
            field.heightAnchor.constraint(equalToConstant:TideTheme.hit),
            table.leadingAnchor.constraint(equalTo:safe.leadingAnchor),
            table.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            table.topAnchor.constraint(equalTo:view.topAnchor),
            table.bottomAnchor.constraint(equalTo:view.bottomAnchor),
            invitation.leadingAnchor.constraint(equalTo:safe.leadingAnchor),
            invitation.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            invitation.topAnchor.constraint(equalTo:heading.bottomAnchor,constant:12),
            invitation.bottomAnchor.constraint(equalTo:safe.bottomAnchor,constant:-76),
            nothing.leadingAnchor.constraint(equalTo:safe.leadingAnchor,constant:28),
            nothing.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-28),
            nothing.topAnchor.constraint(equalTo:heading.bottomAnchor,constant:60)
        ])
        frameEdges()
        NotificationCenter.default.addObserver(self,selector:#selector(deskChanged),name:ProjectDesk.changed,object:nil)
        arrange()
    }
    @objc private func deskChanged() { arrange() }
    func markReady() { ready = true; arrange() }

    private func frameEdges() {
        table.tideEdges(top:[heading,toolGlass],bottom:[footer].compactMap { $0 })
    }
    private func align() { view.setNeedsLayout() }
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let next = DuoActionRail.layout(in:self,minimumActions:2)
        guard rail != next else { return }
        rail = next
        NSLayoutConstraint.deactivate(railPins + [line,edges[1]])
        tools.axis = next == nil ? .horizontal : .vertical
        railPins = next?.constraints(in:view,first:toolGlass,second:nil) ?? []
        NSLayoutConstraint.activate(next == nil ? [line,edges[1]] : railPins)
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let spacing = parent?.workspaceSpacing ?? workspaceSpacing
        line.constant = spacing.top
        edges[0].constant = spacing.grid + 5
        edges[1].constant = -spacing.controls
        // Leave the menu button in place while the search field is open.
        edges[2].constant = spacing.controls + (anchor?.isHidden == false && (anchor?.alpha ?? 0) > 0 ? TideTheme.hit + 10 : 0)
        let top = heading.frame.maxY + 18
        let floor = footer.map { max(0,view.bounds.maxY - $0.convert($0.bounds,to:view).minY) } ?? view.safeAreaInsets.bottom
        let insets = UIEdgeInsets(top:top,left:0,bottom:floor + 16,right:0)
        if table.contentInset != insets {
            let atTop = table.contentOffset.y <= -table.contentInset.top + 1
            table.contentInset = insets
            if atTop { table.contentOffset.y = -top }
        }
    }

    private func search(_ on:Bool) {
        guard searching != on else { return }
        searching = on
        TouchFeedback.shared.play(on ? .expand : .retract)
        TideMotion.crossfade([view])
        field.isHidden = !on
        toolGlass.isHidden = on
        if on { field.becomeFirstResponder() } else { field.text = nil; field.resignFirstResponder(); arrange() }
    }
    func textFieldShouldReturn(_ textField:UITextField) -> Bool { textField.resignFirstResponder(); return true }
    func leaveSearch() { if searching { search(false) } }

    private func choices() -> [UIMenuElement] {
        func sort(_ title:String,_ value:Order) -> UIAction {
            UIAction(title:L10n.string(title,table:.common),state:order == value ? .on : .off) { [weak self] _ in
                self?.order = value
                UserDefaults.standard.set(value.rawValue,forKey:"projects.order")
                self?.arrange()
            }
        }
        return [
            UIMenu(options:.displayInline,children:[sort("Recent activity",.recent),sort("Name",.name)]),
            UIMenu(options:.displayInline,children:[UIAction(title:L10n.string("Unread only",table:.common),state:unreadOnly ? .on : .off) { [weak self] _ in
                self?.unreadOnly.toggle()
                self?.arrange()
            }]),
            UIAction(title:L10n.string("Archived",table:.common),state:showsArchived ? .on : .off) { [weak self] _ in
                self?.showsArchived.toggle()
                self?.arrange()
            },
            UIAction(title:L10n.string("Filed chats and shared copies",table:.common),image:glyph("folder")) { [weak self] _ in self?.manageChats?() }
        ]
    }
    private var showsArchived = false
    private func arrange() {
        let term = (field.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        let all = ProjectDesk.shared.projects.filter { ($0.archived == true) == showsArchived }
        let list = all.filter { (term.isEmpty || $0.name.localizedStandardContains(term) || $0.goal.localizedStandardContains(term)) && (!unreadOnly || $0.unread) }
            .sorted { order == .name ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.touched > $1.touched }
        let pinned = list.filter(\.pinned), others = list.filter { !$0.pinned }
        sections = []
        if !pinned.isEmpty { sections.append(Section(title:L10n.string("Pinned",table:.common),items:pinned)) }
        if !others.isEmpty { sections.append(Section(title:pinned.isEmpty ? nil : L10n.string("All projects",table:.common),items:others)) }
        table.reloadData()
        invitation.isHidden = !ready || !all.isEmpty
        table.isHidden = all.isEmpty
        find.isEnabled = !all.isEmpty
        nothing.isHidden = all.isEmpty || !list.isEmpty
        contentChanged?()
        view.setNeedsLayout()
    }

    func numberOfSections(in tableView:UITableView) -> Int { sections.count }
    func tableView(_ tableView:UITableView,numberOfRowsInSection section:Int) -> Int { sections[section].items.count }
    func tableView(_ tableView:UITableView,viewForHeaderInSection section:Int) -> UIView? {
        guard let title = sections[section].title else { return nil }
        let caption = UILabel()
        caption.text = title
        caption.font = .face(forTextStyle:.subheadline)
        caption.adjustsFontForContentSizeCategory = true
        caption.textColor = TideTheme.secondary.color
        caption.accessibilityTraits.insert(.header)
        let holder = UIView()
        holder.install(caption)
        NSLayoutConstraint.activate([
            caption.leadingAnchor.constraint(equalTo:holder.leadingAnchor,constant:edges[0].constant),
            caption.topAnchor.constraint(equalTo:holder.topAnchor,constant:section == 0 ? 12 : 24),
            caption.bottomAnchor.constraint(equalTo:holder.bottomAnchor,constant:-8)
        ])
        return holder
    }
    func tableView(_ tableView:UITableView,heightForHeaderInSection section:Int) -> CGFloat {
        sections[section].title == nil ? 0 : UITableView.automaticDimension
    }
    func tableView(_ tableView:UITableView,cellForRowAt path:IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier:"project",for:path)
        (cell as? ProjectRow)?.show(sections[path.section].items[path.row],margin:edges[0].constant)
        return cell
    }
    func tableView(_ tableView:UITableView,didSelectRowAt path:IndexPath) {
        tableView.deselectRow(at:path,animated:false)
        TouchFeedback.shared.play(.tab)
        field.resignFirstResponder()
        let id = sections[path.section].items[path.row].id
        // The page beneath is pictured as it leaves. Let the row settle first.
        DispatchQueue.main.async { [weak self] in self?.open?(id) }
    }
    func tableView(_ tableView:UITableView,trailingSwipeActionsConfigurationForRowAt path:IndexPath) -> UISwipeActionsConfiguration? {
        let project = sections[path.section].items[path.row]
        let remove = UIContextualAction(style:.destructive,title:L10n.string("Delete",table:.common)) { [weak self] _,_,done in
            done(false)
            self?.confirmDelete(project.id)
        }
        remove.image = glyph("trash")
        let pin = UIContextualAction(style:.normal,title:L10n.string(project.pinned ? "Unpin" : "Pin",table:.common)) { [weak self] _,_,done in
            done(true)
            self?.perform { try ProjectDesk.shared.update(project.id) { $0.pinned.toggle() } }
        }
        pin.image = glyph("pin")
        let result = UISwipeActionsConfiguration(actions:[remove,pin])
        result.performsFirstActionWithFullSwipe = false
        return result
    }

    private func perform(_ work:() throws -> Void) {
        do { try work() } catch { failed?(NativeWorkspace.readableError(error)) }
    }
    func commands(for id:UUID) -> [PaletteItem] {
        guard let project = ProjectDesk.shared.project(id) else { return [] }
        return [
            PaletteItem("Project settings",icon:"slider.horizontal.3") { [weak self] in
                if let current = ProjectDesk.shared.project(id) { self?.edit?(current) }
            },
            PaletteItem(project.pinned ? "Unpin" : "Pin") { [weak self] in
                self?.perform { try ProjectDesk.shared.update(id) { $0.pinned.toggle() } }
            },
            PaletteItem("Delete",destructive:true) { [weak self] in self?.confirmDelete(id) }
        ]
    }
    func confirmDelete(_ id:UUID) {
        guard let project = ProjectDesk.shared.project(id), let host = parent else { return }
        ActionPalette("Delete this project?",detail:L10n.format("The conversation and task threads of “%@” move to the trash. Chats you filed here stay.",table:.common,project.name))
            .show(in:host,submit:"Delete",destructive:true) { [weak self] _ in self?.perform { try ProjectDesk.shared.delete(id) } }
    }
}

private final class ProjectRow:UITableViewCell {
    private let icon = UIImageView()
    private let name = UILabel()
    private let detail = UILabel()
    private let dot = UIView()
    private var lead:NSLayoutConstraint!
    private var trail:NSLayoutConstraint!

    override init(style:UITableViewCell.CellStyle,reuseIdentifier:String?) {
        super.init(style:style,reuseIdentifier:reuseIdentifier)
        backgroundColor = .clear
        setWorkspaceSelection(true)
        icon.contentMode = .scaleAspectFit
        name.font = .face(forTextStyle:.body)
        detail.font = .face(forTextStyle:.footnote)
        detail.textColor = TideTheme.secondary.color
        for text in [name,detail] { text.adjustsFontForContentSizeCategory = true }
        name.textColor = TideTheme.ink.color
        name.numberOfLines = 2
        dot.backgroundColor = ProjectInvitation.blue.color
        dot.layer.cornerRadius = 4
        let words = UIStackView(arrangedSubviews:[name,detail])
        words.axis = .vertical
        words.spacing = 2
        for child in [icon,words,dot] { contentView.install(child) }
        lead = icon.leadingAnchor.constraint(equalTo:contentView.leadingAnchor)
        trail = dot.trailingAnchor.constraint(equalTo:contentView.trailingAnchor)
        NSLayoutConstraint.activate([
            lead,trail,
            icon.widthAnchor.constraint(equalToConstant:24),icon.heightAnchor.constraint(equalToConstant:24),
            icon.centerYAnchor.constraint(equalTo:contentView.centerYAnchor),
            words.leadingAnchor.constraint(equalTo:icon.trailingAnchor,constant:16),
            words.trailingAnchor.constraint(lessThanOrEqualTo:dot.leadingAnchor,constant:-12),
            words.topAnchor.constraint(equalTo:contentView.topAnchor,constant:14),
            words.bottomAnchor.constraint(equalTo:contentView.bottomAnchor,constant:-14),
            contentView.heightAnchor.constraint(greaterThanOrEqualToConstant:52),
            dot.widthAnchor.constraint(equalToConstant:8),dot.heightAnchor.constraint(equalToConstant:8),
            dot.centerYAnchor.constraint(equalTo:contentView.centerYAnchor)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }

    func show(_ project:Project,margin:CGFloat) {
        lead.constant = margin
        trail.constant = -margin
        icon.image = glyph(project.icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.regular))
        icon.tintColor = project.color
        name.text = project.name
        let open = project.open
        detail.text = open == 0 ? nil : open == 1 ? L10n.string("Working on 1 task",table:.common) : L10n.format("Working on %lld tasks",table:.common,open)
        detail.isHidden = open == 0
        dot.isHidden = !project.unread
        accessibilityLabel = project.name
        accessibilityValue = [detail.text,project.unread ? L10n.string("Unread",table:.common) : nil].compactMap { $0 }.joined(separator:", ")
        accessibilityTraits = .button
        isAccessibilityElement = true
    }
}

/// What the tab shows before the first project.
final class ProjectInvitation:UIView {
    static let blue = TideTheme.Pigment("2A7DE1")
    var start:(()->Void)?

    init() {
        super.init(frame:.zero)
        let tiles = UIStackView()
        tiles.spacing = 16
        tiles.isAccessibilityElement = false
        for (index,symbol) in ["calendar","house","stack","scribble","graduationcap"].enumerated() {
            let centre = index == 2
            let tile = UIView()
            tile.backgroundColor = centre ? Self.blue.color : TideTheme.floating.color
            tile.layer.cornerCurve = .continuous
            tile.layer.cornerRadius = 15
            tile.alpha = [0.45,0.85,1,0.85,0.45][index]
            let icon = UIImageView(image:glyph(symbol))
            icon.tintColor = centre ? .white : TideTheme.secondary.color
            icon.contentMode = .scaleAspectFit
            tile.install(icon)
            NSLayoutConstraint.activate([
                tile.widthAnchor.constraint(equalToConstant:56),tile.heightAnchor.constraint(equalToConstant:56),
                icon.centerXAnchor.constraint(equalTo:tile.centerXAnchor),icon.centerYAnchor.constraint(equalTo:tile.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant:30),icon.heightAnchor.constraint(equalToConstant:30)
            ])
            tiles.addArrangedSubview(tile)
        }
        let title = label("Create your first project",.list)
        title.font = UIFontMetrics(forTextStyle:.headline).scaledFont(for:.face(ofSize:17,weight:.semibold))
        title.textAlignment = .center
        title.accessibilityTraits.insert(.header)
        let words = label("Projects are where Veloxity can work on tasks in parallel, perfect for bigger, ongoing work.",.caption,color:TideTheme.secondary)
        words.font = UIFontMetrics(forTextStyle:.subheadline).scaledFont(for:.face(ofSize:16))
        words.textAlignment = .center
        var look = UIButton.Configuration.filled().typed
        look.cornerStyle = .capsule
        look.title = L10n.string("Create a project",table:.common)
        look.baseBackgroundColor = TideTheme.ink.color
        look.baseForegroundColor = TideTheme.paper.color
        look.contentInsets = .init(top:13,leading:20,bottom:13,trailing:20)
        look.titleTextAttributesTransformer = .init { var copy = $0; copy.font = UIFontMetrics(forTextStyle:.body).scaledFont(for:.face(ofSize:16,weight:.semibold)); return copy }
        let button = PressFeedbackButton(configuration:look,primaryAction:UIAction { [weak self] _ in self?.start?() })
        button.accessibilityIdentifier = "create-first-project"
        let stack = UIStackView(arrangedSubviews:[tiles,title,words,button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.setCustomSpacing(26,after:tiles)
        stack.setCustomSpacing(26,after:words)
        let scroll = UIScrollView()
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsVerticalScrollIndicator = false
        install(scroll)
        scroll.pinEdges(to:self)
        scroll.install(stack)
        let room = scroll.contentLayoutGuide, frame = scroll.frameLayoutGuide
        let fit = room.heightAnchor.constraint(equalTo:frame.heightAnchor)
        fit.priority = .defaultLow
        NSLayoutConstraint.activate([
            room.widthAnchor.constraint(equalTo:frame.widthAnchor),
            room.heightAnchor.constraint(greaterThanOrEqualTo:frame.heightAnchor),fit,
            stack.centerXAnchor.constraint(equalTo:room.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo:room.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo:room.topAnchor,constant:12),
            stack.bottomAnchor.constraint(lessThanOrEqualTo:room.bottomAnchor,constant:-12),
            stack.widthAnchor.constraint(lessThanOrEqualTo:room.widthAnchor,constant:-64),
            words.widthAnchor.constraint(lessThanOrEqualToConstant:360)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }
}
