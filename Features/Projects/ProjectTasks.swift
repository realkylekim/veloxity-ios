import UIKit

/// Everything a project has handed out, newest first, with the chats that are
/// filed under it.
final class ProjectTasks:UIViewController,UITableViewDataSource,UITableViewDelegate {
    var close:(()->Void)?
    var openErrand:((UUID)->Void)?
    var openChat:((String)->Void)?
    private let id:UUID
    private let table = UITableView(frame:.zero,style:.plain)
    private let empty = InkNote(.tasks,L10n.string("No tasks yet",table:.common),L10n.string("Tasks show up here once you give the project something to do.",table:.common))
    private var errands:[Project.Errand] = []
    private let chats:[ThreadLink]

    init(_ id:UUID) {
        self.id = id
        chats = ProjectDesk.shared.chats(in:id)
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TideTheme.paper.color
        let title = label("Tasks",.list)
        title.font = .face(forTextStyle:.headline)
        title.accessibilityTraits.insert(.header)
        let cross = GlyphButton("xmark","Close") { [weak self] in self?.close?() }
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.dataSource = self
        table.delegate = self
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 60
        table.sectionHeaderTopPadding = 0
        table.contentInsetAdjustmentBehavior = .never
        table.contentInset = .init(top:18 + TideTheme.hit + 12,left:0,bottom:24,right:0)
        table.register(ErrandRow.self,forCellReuseIdentifier:"errand")
        view.install(table)
        view.install(empty)
        view.install(title)
        view.install(cross)
        table.tideEdges(top:[title,cross],bottom:[])
        table.pinEdges(to:view)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            cross.leadingAnchor.constraint(equalTo:safe.leadingAnchor,constant:20),
            cross.topAnchor.constraint(equalTo:view.topAnchor,constant:18),
            title.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            title.centerYAnchor.constraint(equalTo:cross.centerYAnchor),
            empty.centerYAnchor.constraint(equalTo:safe.centerYAnchor),
            empty.leadingAnchor.constraint(equalTo:safe.leadingAnchor,constant:40),
            empty.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-40)
        ])
        NotificationCenter.default.addObserver(self,selector:#selector(refresh),name:ProjectDesk.changed,object:nil)
        refresh()
    }
    @objc private func refresh() {
        errands = (ProjectDesk.shared.project(id)?.errands ?? []).reversed()
        empty.isHidden = !errands.isEmpty || !chats.isEmpty
        table.reloadData()
    }
    func numberOfSections(in tableView:UITableView) -> Int { 2 }
    func tableView(_ tableView:UITableView,numberOfRowsInSection section:Int) -> Int { section == 0 ? errands.count : chats.count }
    func tableView(_ tableView:UITableView,titleForHeaderInSection section:Int) -> String? { nil }
    func tableView(_ tableView:UITableView,viewForHeaderInSection section:Int) -> UIView? {
        guard section == 1, !chats.isEmpty else { return nil }
        let caption = label("Conversations",.caption,color:TideTheme.secondary)
        caption.accessibilityTraits.insert(.header)
        let holder = UIView()
        holder.install(caption)
        NSLayoutConstraint.activate([caption.leadingAnchor.constraint(equalTo:holder.leadingAnchor,constant:24),
                                     caption.topAnchor.constraint(equalTo:holder.topAnchor,constant:22),
                                     caption.bottomAnchor.constraint(equalTo:holder.bottomAnchor,constant:-6)])
        return holder
    }
    func tableView(_ tableView:UITableView,heightForHeaderInSection section:Int) -> CGFloat {
        section == 1 && !chats.isEmpty ? UITableView.automaticDimension : 0
    }
    func tableView(_ tableView:UITableView,cellForRowAt path:IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier:"errand",for:path)
        guard let row = cell as? ErrandRow else { return cell }
        if path.section == 0 {
            let errand = errands[path.row]
            row.show(errand.title,detail:[errand.state.words,errand.problem].compactMap { $0 }.joined(separator:". "),state:errand.state) {
                errand.isOpen ? ProjectDesk.shared.stop(errand.id) : ProjectDesk.shared.retry(errand.id)
            }
        } else { row.show(chats[path.row].title,detail:nil,state:nil,act:nil) }
        return cell
    }
    func tableView(_ tableView:UITableView,didSelectRowAt path:IndexPath) {
        tableView.deselectRow(at:path,animated:true)
        TouchFeedback.shared.play(.tab)
        if path.section == 0 { openErrand?(errands[path.row].id) } else { openChat?(chats[path.row].id) }
    }
}

private final class ErrandRow:UITableViewCell {
    private let mark = ErrandMark(.waiting,side:22)
    private let bubble = UIImageView(image:glyph("text.bubble"))
    private let title = UILabel()
    private let detail = UILabel()
    private let action = PressFeedbackButton(type:.custom)
    private var act:(()->Void)?

    override init(style:UITableViewCell.CellStyle,reuseIdentifier:String?) {
        super.init(style:style,reuseIdentifier:reuseIdentifier)
        backgroundColor = .clear
        setWorkspaceSelection(true)
        bubble.tintColor = TideTheme.glyph.color
        bubble.contentMode = .scaleAspectFit
        title.font = .face(forTextStyle:.body)
        title.textColor = TideTheme.ink.color
        title.numberOfLines = 2
        detail.font = .face(forTextStyle:.footnote)
        detail.textColor = TideTheme.secondary.color
        detail.numberOfLines = 2
        for text in [title,detail] { text.adjustsFontForContentSizeCategory = true }
        action.tintColor = TideTheme.glyph.color
        action.addAction(UIAction { [weak self] _ in TouchFeedback.shared.play(.confirm); self?.act?() },for:.touchUpInside)
        let words = UIStackView(arrangedSubviews:[title,detail])
        words.axis = .vertical
        words.spacing = 2
        for child in [mark,bubble,words,action] { contentView.install(child) }
        NSLayoutConstraint.activate([
            mark.leadingAnchor.constraint(equalTo:contentView.leadingAnchor,constant:24),
            mark.centerYAnchor.constraint(equalTo:contentView.centerYAnchor),
            bubble.centerXAnchor.constraint(equalTo:mark.centerXAnchor),bubble.centerYAnchor.constraint(equalTo:mark.centerYAnchor),
            bubble.widthAnchor.constraint(equalToConstant:22),bubble.heightAnchor.constraint(equalToConstant:22),
            words.leadingAnchor.constraint(equalTo:mark.trailingAnchor,constant:16),
            words.trailingAnchor.constraint(equalTo:action.leadingAnchor,constant:-8),
            words.topAnchor.constraint(equalTo:contentView.topAnchor,constant:13),
            words.bottomAnchor.constraint(equalTo:contentView.bottomAnchor,constant:-13),
            action.trailingAnchor.constraint(equalTo:contentView.trailingAnchor,constant:-12),
            action.centerYAnchor.constraint(equalTo:contentView.centerYAnchor),
            action.widthAnchor.constraint(equalToConstant:TideTheme.hit),action.heightAnchor.constraint(equalToConstant:TideTheme.hit)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }

    func show(_ name:String,detail words:String?,state:Project.Errand.State?,act:(()->Void)?) {
        title.text = name
        detail.text = words
        detail.isHidden = words == nil
        mark.isHidden = state == nil
        bubble.isHidden = state != nil
        if let state { mark.state = state }
        self.act = act
        // A finished task has nothing left to press here.
        action.isHidden = act == nil || state == .done
        let open = state == .waiting || state == .running
        action.setImage(open ? UIImage(icon:"stop.fill",withConfiguration:UIImage.SymbolConfiguration(pointSize:13,weight:.regular)) : glyph("retry"),for:.normal)
        action.accessibilityLabel = L10n.string(open ? "Stop" : "Retry",table:.common) + " " + name
    }
}
