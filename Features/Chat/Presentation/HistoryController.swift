import UIKit

struct ThreadLink:Sendable, Equatable {
    let id:String
    let title:String
    let pinned:Bool
    let updated:Date
    private let terms:[String]

    init(_ thread:LocalThread) {
        id = thread.id.uuidString
        title = thread.title
        pinned = thread.pinned
        updated = thread.updated
        terms = thread.tags + [thread.project ?? ""] + thread.turns.flatMap { [$0.content] + $0.files.map(\.name) }
    }

    func matches(_ text:String) -> Bool {
        text.isEmpty || title.localizedStandardContains(text) || terms.contains { $0.localizedStandardContains(text) }
    }

    /// The words around the first match inside the conversation.
    func excerpt(_ text:String) -> String? {
        for term in terms {
            guard let range = term.range(of:text,options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive]) else { continue }
            var start = term.index(range.lowerBound,offsetBy:-24,limitedBy:term.startIndex) ?? term.startIndex
            // Begin at a whole word when the text has spaces.
            if start != term.startIndex, let gap = term[start..<range.lowerBound].firstIndex(where:\.isWhitespace) { start = term.index(after:gap) }
            let end = term.index(range.upperBound,offsetBy:90,limitedBy:term.endIndex) ?? term.endIndex
            let words = Self.plain(term[start..<end])
            return (start == term.startIndex ? "" : "…") + words
        }
        return nil
    }

    /// The same words without the marks that only format them.
    private static func plain(_ text:Substring) -> String {
        text.replacingOccurrences(of:"**",with:"").replacingOccurrences(of:"`",with:"")
            .split(whereSeparator:\.isWhitespace)
            .filter { !["*","-","#","##","###","####",">"].contains($0) }
            .joined(separator:" ")
    }

    static func visible(_ threads:[LocalThread]) -> [ThreadLink] {
        let active = threads.filter { $0.bot != true && !$0.belongsToDesk && $0.deleted == nil && $0.locked != true && $0.archived != true }
        return active.sorted { $0.pinned == $1.pinned ? $0.updated > $1.updated : $0.pinned }.map(ThreadLink.init)
    }
}

final class HistoryController: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate {
    private let threads: [ThreadLink]
    private var matches: [ThreadLink]
    private let select: (WorkspaceDestination) -> Void
    private let table = UITableView(frame: .zero, style: .plain)
    private let search = UISearchBar()
    private let empty = label("No conversations yet.", .aside, color: TideTheme.secondary)

    init(_ threads: [ThreadLink], select: @escaping (WorkspaceDestination) -> Void) {
        self.threads = threads
        self.matches = threads
        self.select = select
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        let tide = TideView()
        tide.browsing = true
        view.install(tide)
        tide.pinEdges(to: view)
        let back = GlyphButton("chevron.left", "Back") { [weak self] in self?.dismiss(animated: true) }
        let manage = GlyphButton("slider.horizontal.3", "Manage conversations") { [weak self] in self?.choose(.rail) }
        let heading = label("Conversations", .title)
        heading.accessibilityTraits.insert(.header)
        let spacer = UIView()
        let top = UIStackView(arrangedSubviews: [back, spacer, manage])
        view.install(top)
        let body = UIStackView(arrangedSubviews: [heading, search, empty, table])
        body.axis = .vertical
        body.spacing = TideTheme.row
        view.install(body)
        search.searchBarStyle = .minimal
        search.placeholder = L10n.string("chat.conversation_list.search_conversations", table: .chat)
        search.delegate = self
        search.searchTextField.backgroundColor = .clear
        search.searchTextField.font = TideTheme.TypeRole.caption.font
        table.dataSource = self
        table.delegate = self
        table.backgroundColor = .clear
        table.separatorColor = TideTheme.line.color
        table.separatorInset = .zero
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 72
        table.keyboardDismissMode = .onDrag
        empty.isHidden = !matches.isEmpty
        let start = UIButton(type: .system)
        var configuration: UIButton.Configuration
        if #available(iOS 26, *) { configuration = .glass().typed }
        else { configuration = .filled().typed }
        configuration.title = L10n.string("chat.history.new_conversation", table: .chat)
        configuration.image = glyph( "square.and.pencil")
        configuration.imagePadding = 8
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = TideTheme.button.color
        configuration.baseForegroundColor = TideTheme.ink.color
        start.configuration = configuration
        start.addAction(UIAction { [weak self] _ in self?.choose(.newChat) }, for: .touchUpInside)
        view.install(start)
        table.tideEdges(top:[top,search],bottom:[start])
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            top.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: TideTheme.margin - 10),
            top.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: 10 - TideTheme.margin),
            top.topAnchor.constraint(equalTo: safe.topAnchor), top.heightAnchor.constraint(equalToConstant: TideTheme.bar),
            body.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: TideTheme.margin),
            body.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -TideTheme.margin),
            body.topAnchor.constraint(equalTo: top.bottomAnchor, constant: TideTheme.row),
            body.bottomAnchor.constraint(equalTo: start.topAnchor, constant: -TideTheme.row),
            start.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            start.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -TideTheme.row),
            start.heightAnchor.constraint(greaterThanOrEqualToConstant: TideTheme.hit),
        ])
    }

    private func choose(_ destination: WorkspaceDestination) {
        dismiss(animated: true) { [select] in select(destination) }
    }
    func searchBar(_ searchBar: UISearchBar, textDidChange query: String) {
        matches = query.isEmpty ? threads : threads.filter { $0.matches(query) }
        empty.text = L10n.string(query.isEmpty ? "No conversations yet." : "No matching conversations.", table: .common)
        empty.isHidden = !matches.isEmpty
        table.reloadData()
    }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { matches.count }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Thread") ?? UITableViewCell(style: .default, reuseIdentifier: "Thread")
        cell.backgroundColor = .clear
        cell.contentView.directionalLayoutMargins = .init(top: TideTheme.row, leading: 0, bottom: TideTheme.row, trailing: 0)
        var content = cell.defaultContentConfiguration()
        content.text = matches[indexPath.row].title
        content.textProperties.font = TideTheme.TypeRole.list.font
        content.textProperties.color = TideTheme.ink.color
        content.textProperties.numberOfLines = 0
        content.directionalLayoutMargins = .zero
        cell.contentConfiguration = content
        cell.accessibilityTraits.insert(.button)
        return cell
    }
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) { choose(.thread(matches[indexPath.row].id)) }
}
