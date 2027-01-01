import UIKit

/// One field for everything saved here: conversations, projects, files and the
/// rooms of the app. Results read like the conversations they come from. The
/// words can also start a new chat.
final class SearchPalette:UIViewController,UITableViewDataSource,UITableViewDelegate,UITextFieldDelegate {
    enum Choice { case place(PadSidebar.Action), ask(String), thread(String), project(UUID) }
    private enum Scope:String,CaseIterable { case all = "All", chats = "Chats", projects = "Projects", files = "Files", tools = "Tools" }
    fileprivate struct Entry {
        let choice:Choice
        let title:String
        var detail:String?
        var date:String?
        var image:UIImage?
        var tint = TideTheme.ink.color
    }
    private struct Section { var title:String?; var rows:[Entry] }
    private struct Place {
        let name:String, symbol:String, action:PadSidebar.Action
    }
    private static let places = [
        Place(name:"New chat",symbol:"square.and.pencil",action:.compose),
        Place(name:"Incognito chat",symbol:"ghost",action:.incognito),
        Place(name:"Dot",symbol:"bot",action:.dot),
        Place(name:"Projects",symbol:"folder",action:.show(.projects)),
        Place(name:"Files",symbol:"doc",action:.show(.files)),
        Place(name:"Settings",symbol:"gearshape",action:.show(.settings)),
        Place(name:"Conversations",symbol:"bubble.left.and.bubble.right",action:.show(.history)),
        Place(name:"Scheduled",symbol:"clock",action:.show(.scheduled)),
        Place(name:"Tools",symbol:"circle.grid.2x2",action:.tools),
        Place(name:"Prompts",symbol:"text.bubble",action:.show(.prompts)),
        Place(name:"Dot Studio",symbol:"wand.and.stars",action:.show(.studio)),
        Place(name:"Subagents",symbol:"person.2",action:.show(.agents)),
        Place(name:"Health",symbol:"heart",action:.health),
        Place(name:"StarMesh",symbol:"starmesh",action:.show(.starmesh)),
        Place(name:"Plugins",symbol:"puzzlepiece.extension",action:.show(.plugins)),
        Place(name:"Skills",symbol:"sparkles",action:.show(.settingsPanel("Skills"))),
        Place(name:"Vault",symbol:"lock",action:.show(.settingsPanel("Vault")))
    ]

    var pick:((Choice)->Void)?
    var close:(()->Void)?
    /// Docked, the field rests where the composer does. In a card it leads.
    private let docked:Bool
    private var threads:[ThreadLink] = []
    private var projects:[Project] = []
    private var files:[SearchFile] = []
    private var scope = Scope.all
    private var sections:[Section] = []
    private var highlighted = IndexPath(row:0,section:0)
    private var steered = false
    private var lookup:Task<Void,Never>?
    private var loaded = false
    private var searching = false
    private let field = PaletteField()
    private let table = UITableView(frame:.zero,style:.grouped)
    private let chips = UIStackView()
    private let strip = UIScrollView()
    private let spinner = UIActivityIndicatorView(style:.medium)
    private let nothing = UIStackView()
    private let start = UIButton(configuration:.filled().typed)
    private var bar = UIView()
    private var query:String { (field.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines) }

    init(docked:Bool = false) {
        self.docked = docked
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = docked ? TideTheme.paper.color : .clear
        prepareField()
        prepareScopes()
        prepareEmpty()
        table.backgroundColor = .clear
        table.separatorStyle = .none
        table.dataSource = self
        table.delegate = self
        table.allowsFocus = false
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 62
        table.sectionHeaderTopPadding = 0
        table.keyboardDismissMode = .interactive
        table.contentInsetAdjustmentBehavior = .never
        table.register(SearchCell.self,forCellReuseIdentifier:"row")
        // A grouped table otherwise reserves a blank band above its first row.
        table.tableHeaderView = UIView(frame:CGRect(x:0,y:0,width:0,height:CGFloat.leastNonzeroMagnitude))
        spinner.hidesWhenStopped = true
        spinner.frame.size.height = 56
        table.tableFooterView = spinner
        view.install(table)
        view.install(nothing)
        if docked { layoutPage() } else { layoutCard() }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo:view.topAnchor),
            table.bottomAnchor.constraint(equalTo:view.bottomAnchor),
            table.leadingAnchor.constraint(equalTo:safe.leadingAnchor),
            table.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            chips.heightAnchor.constraint(equalTo:strip.frameLayoutGuide.heightAnchor)
        ])
        refresh()
    }
    private func prepareField() {
        styleSearch(field,radius:docked ? TideTheme.compactComposerRadius : 22)
        field.attributedPlaceholder = NSAttributedString(string:L10n.string("Search",table:.common),attributes:[.foregroundColor:TideTheme.secondary.color])
        field.font = TideTheme.TypeRole.aside.font
        field.adjustsFontForContentSizeCategory = true
        field.accessibilityLabel = L10n.string("Search conversations",table:.common)
        field.accessibilityIdentifier = "palette-search"
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.returnKeyType = .go
        field.delegate = self
        field.move = { [weak self] in self?.move($0) }
        field.ask = { [weak self] in self?.ask() }
        field.addAction(UIAction { [weak self] _ in self?.refresh() },for:.editingChanged)
    }
    private func prepareScopes() {
        chips.spacing = 6
        for item in Scope.allCases {
            let chip = PressFeedbackButton(type:.custom)
            chip.accessibilityIdentifier = "search-" + item.rawValue.lowercased()
            chip.addAction(UIAction { [weak self] _ in
                guard let self, scope != item else { return }
                TouchFeedback.shared.play(.detent)
                scope = item
                paintScopes()
                refresh()
            },for:.touchUpInside)
            chips.addArrangedSubview(chip)
        }
        strip.showsHorizontalScrollIndicator = false
        strip.clipsToBounds = false
        strip.install(chips)
        let track = strip.contentLayoutGuide
        NSLayoutConstraint.activate([
            chips.topAnchor.constraint(equalTo:track.topAnchor),chips.bottomAnchor.constraint(equalTo:track.bottomAnchor),
            chips.leadingAnchor.constraint(equalTo:track.leadingAnchor),chips.trailingAnchor.constraint(equalTo:track.trailingAnchor)
        ])
        paintScopes()
    }
    private func paintScopes() {
        for (item,view) in zip(Scope.allCases,chips.arrangedSubviews) {
            guard let chip = view as? UIButton else { continue }
            let on = item == scope
            var look = UIButton.Configuration.filled().typed
            look.cornerStyle = .capsule
            look.contentInsets = .init(top:7,leading:14,bottom:7,trailing:14)
            look.baseBackgroundColor = on ? TideTheme.ink.color : TideTheme.disc
            look.baseForegroundColor = on ? TideTheme.paper.color : TideTheme.ink.color
            look.attributedTitle = AttributedString(L10n.string(item.rawValue,table:.common),attributes:AttributeContainer([
                .font:UIFontMetrics(forTextStyle:.subheadline).scaledFont(for:.face(ofSize:15,weight:.medium),maximumPointSize:22)]))
            chip.configuration = look
            chip.accessibilityTraits = on ? [.button,.selected] : .button
        }
    }
    private func prepareEmpty() {
        let title = label("No matches",.aside,color:TideTheme.secondary)
        title.textAlignment = .center
        start.configuration?.cornerStyle = .capsule
        start.configuration?.baseBackgroundColor = TideTheme.disc
        start.configuration?.baseForegroundColor = TideTheme.ink.color
        start.configuration?.image = glyph("square.and.pencil",withConfiguration:UIImage.SymbolConfiguration(pointSize:16,weight:.regular))
        start.configuration?.imagePadding = 8
        start.configuration?.titleLineBreakMode = .byTruncatingTail
        start.configuration?.contentInsets = .init(top:11,leading:18,bottom:11,trailing:18)
        start.addAction(UIAction { [weak self] _ in self?.ask() },for:.touchUpInside)
        nothing.axis = .vertical
        nothing.alignment = .center
        nothing.spacing = 16
        nothing.addArrangedSubview(title)
        nothing.addArrangedSubview(start)
        nothing.isHidden = true
    }
    private func layoutPage() {
        let back = GlyphButton("chevron.backward","Back") { [weak self] in self?.close?() }
        let heading = label("Search",.list)
        heading.accessibilityTraits.insert(.header)
        view.install(back)
        view.install(heading)
        let foot = UIView()
        view.install(foot)
        foot.install(strip)
        foot.install(field)
        bar = back
        lower = foot
        table.tideEdges(top:[back,heading],bottom:[foot])
        let fade = FooterFade()
        fade.install(over:table,from:foot.topAnchor,across:view)
        let safe = view.safeAreaLayoutGuide, space = workspaceSpacing
        let dock = space.dock
        NSLayoutConstraint.activate([
            back.topAnchor.constraint(equalTo:safe.topAnchor,constant:space.top),
            back.leadingAnchor.constraint(equalTo:safe.leadingAnchor,constant:space.controls),
            heading.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            heading.centerYAnchor.constraint(equalTo:back.centerYAnchor),
            foot.leadingAnchor.constraint(equalTo:safe.leadingAnchor),
            foot.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            foot.bottomAnchor.constraint(equalTo:view.keyboardLayoutGuide.topAnchor,constant:-8),
            strip.topAnchor.constraint(equalTo:foot.topAnchor),
            strip.leadingAnchor.constraint(equalTo:foot.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo:foot.trailingAnchor),
            field.topAnchor.constraint(equalTo:strip.bottomAnchor,constant:12),
            field.leadingAnchor.constraint(equalTo:foot.leadingAnchor,constant:dock),
            field.trailingAnchor.constraint(equalTo:foot.trailingAnchor,constant:-dock),
            field.bottomAnchor.constraint(equalTo:foot.bottomAnchor),
            field.heightAnchor.constraint(greaterThanOrEqualToConstant:TideTheme.inputHeight),
            nothing.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            nothing.widthAnchor.constraint(lessThanOrEqualTo:safe.widthAnchor,constant:-48),
            nothing.topAnchor.constraint(equalTo:back.bottomAnchor,constant:72)
        ])
        strip.contentInset = UIEdgeInsets(top:0,left:dock,bottom:0,right:dock)
    }
    private func layoutCard() {
        let done = GlyphButton("xmark","Close") { [weak self] in self?.close?() }
        let row = UIStackView(arrangedSubviews:[field,done])
        row.spacing = 10
        row.alignment = .center
        view.install(row)
        view.install(strip)
        bar = strip
        table.tideEdges(top:[row,strip],bottom:[])
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo:safe.topAnchor,constant:14),
            row.leadingAnchor.constraint(equalTo:safe.leadingAnchor,constant:14),
            row.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-14),
            field.heightAnchor.constraint(greaterThanOrEqualToConstant:TideTheme.hit),
            strip.topAnchor.constraint(equalTo:row.bottomAnchor,constant:12),
            strip.leadingAnchor.constraint(equalTo:safe.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            nothing.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            nothing.widthAnchor.constraint(lessThanOrEqualTo:safe.widthAnchor,constant:-48),
            nothing.topAnchor.constraint(equalTo:strip.bottomAnchor,constant:56)
        ])
        strip.contentInset = UIEdgeInsets(top:0,left:14,bottom:0,right:14)
    }
    private weak var lower:UIView?
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let floor = lower.map { view.bounds.maxY - $0.frame.minY }
            ?? max(view.safeAreaInsets.bottom,view.bounds.maxY - view.keyboardLayoutGuide.layoutFrame.minY)
        let insets = UIEdgeInsets(top:bar.frame.maxY + 10,left:0,bottom:floor + 14,right:0)
        guard table.contentInset != insets else { return }
        let atTop = table.contentOffset.y <= -table.contentInset.top + 1
        table.contentInset = insets
        table.verticalScrollIndicatorInsets = insets
        if atTop { table.contentOffset.y = -insets.top }
    }
    override func viewWillAppear(_ animated:Bool) {
        super.viewWillAppear(animated)
        field.becomeFirstResponder()
    }
    func show(_ links:[ThreadLink]) {
        threads = links
        loaded = true
        if isViewLoaded { refresh() }
    }
    func show(_ items:[Project]) {
        projects = items.sorted { $0.touched > $1.touched }
        if isViewLoaded { refresh() }
    }
    func show(_ items:[SearchFile]) {
        files = items
        if isViewLoaded { refresh() }
    }

    private func refresh() {
        lookup?.cancel()
        let words = query
        highlighted = IndexPath(row:0,section:0)
        steered = false
        field.canAsk = !words.isEmpty
        func has(_ item:Scope) -> Bool { scope == .all || scope == item }
        func title(_ item:Scope) -> String? { scope == item ? nil : L10n.string(item.rawValue,table:.common) }
        let named = Self.places.map { ($0,L10n.string($0.name,table:.common)) }
        func rooms(_ found:[(Place,String)]) -> [Entry] {
            found.map { Entry(choice:.place($0.0.action),title:$0.1,image:Self.image($0.0.symbol)) }
        }
        guard !words.isEmpty else {
            switch scope {
            case .all where loaded && threads.isEmpty, .tools: sections = [Section(rows:rooms(named))]
            case .all, .chats: sections = byDay()
            case .projects: sections = [Section(rows:projects.map(entry))]
            case .files: sections = [Section(rows:files.prefix(80).map(entry))]
            }
            searching = !loaded
            reload()
            return
        }
        let some = scope == .all
        var found:[Section] = []
        if has(.tools) { found.append(Section(title:title(.tools),rows:rooms(Self.ranked(named,words)))) }
        if has(.projects) {
            let hits = projects.filter { $0.name.localizedStandardContains(words) || $0.goal.localizedStandardContains(words) }
            found.append(Section(title:title(.projects),rows:hits.prefix(some ? 3 : 40).map(entry)))
        }
        if has(.files) {
            let hits = files.filter { $0.name.localizedStandardContains(words) }
            found.append(Section(title:title(.files),rows:hits.prefix(some ? 3 : 80).map(entry)))
        }
        guard has(.chats) else {
            sections = found.filter { !$0.rows.isEmpty }
            searching = false
            reload()
            return
        }
        // Titles and places answer at once. The full text follows off the main thread.
        let heading = title(.chats)
        func present(_ rows:[Entry]) {
            sections = (found + [Section(title:heading,rows:rows)]).filter { !$0.rows.isEmpty }
            reload()
        }
        searching = true
        present(threads.filter { $0.title.localizedStandardContains(words) }.prefix(40).map(entry))
        guard loaded else { return }
        let all = threads
        lookup = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(140)) } catch { return }
            let hits = await Task.detached(priority:.userInitiated) {
                all.compactMap { link -> (ThreadLink,String?)? in
                    let excerpt = link.excerpt(words)
                    return excerpt != nil || link.title.localizedStandardContains(words) ? (link,excerpt) : nil
                }
            }.value
            guard !Task.isCancelled, let self, query == words else { return }
            // Matching titles first, in their existing order.
            let titled = hits.filter { $0.0.title.localizedStandardContains(words) }
            let quoted = hits.filter { !$0.0.title.localizedStandardContains(words) }
            searching = false
            present((titled + quoted).prefix(60).map { link,excerpt in
                var item = self.entry(link)
                item.detail = excerpt
                return item
            })
        }
    }
    /// Recent conversations under the day they were last used, then the month.
    private func byDay() -> [Section] {
        let calendar = Calendar.current
        var result:[Section] = []
        for link in threads.sorted(by:{ $0.updated > $1.updated }).prefix(60) {
            let name:String
            if calendar.isDateInToday(link.updated) { name = L10n.string("Today",table:.common) }
            else if calendar.isDateInYesterday(link.updated) { name = L10n.string("Yesterday",table:.common) }
            else {
                let near = calendar.isDate(link.updated,equalTo:Date(),toGranularity:.year)
                let style = Date.FormatStyle(locale:Self.locale).month(.wide)
                name = link.updated.formatted(near ? style : style.year())
            }
            if result.last?.title != name { result.append(Section(title:name,rows:[])) }
            result[result.count - 1].rows.append(entry(link))
        }
        return result
    }
    private static let locale = Locale(identifier:Bundle.main.preferredLocalizations.first ?? "en")
    private static func stamp(_ date:Date) -> String {
        let style = Date.FormatStyle(locale:locale)
        if Calendar.current.isDateInToday(date) { return date.formatted(style.hour().minute()) }
        return date.formatted(style.month(.abbreviated).day())
    }
    /// Names that begin with the words come first. A short list leaves room for
    /// the new chat and the conversations beneath it.
    static func ranked<T>(_ items:[(T,String)],_ words:String) -> [(T,String)] {
        let options:String.CompareOptions = [.caseInsensitive,.diacriticInsensitive,.widthInsensitive]
        let hits = items.filter { $0.1.range(of:words,options:options) != nil }
        let first = hits.filter { $0.1.range(of:words,options:options.union(.anchored)) != nil }
        let rest = hits.filter { $0.1.range(of:words,options:options.union(.anchored)) == nil }
        return Array((first + rest).prefix(4))
    }
    private func entry(_ link:ThreadLink) -> Entry {
        Entry(choice:.thread(link.id),title:link.title,date:Self.stamp(link.updated),image:link.pinned ? Self.image("pin") : nil,tint:TideTheme.secondary.color)
    }
    private func entry(_ project:Project) -> Entry {
        Entry(choice:.project(project.id),title:project.name,image:Self.image(project.icon),tint:project.color)
    }
    private func entry(_ file:SearchFile) -> Entry {
        Entry(choice:file.thread.map(Choice.thread) ?? .place(.show(.files)),title:file.name,date:Self.stamp(file.date),image:Self.image(file.picture ? "photo.on.rectangle" : "doc"))
    }
    private static func image(_ symbol:String) -> UIImage? {
        switch symbol {
        case "ghost": GhostMark.outline
        case "bot": DotMark.image
        default: glyph(symbol,withConfiguration:UIImage.SymbolConfiguration(pointSize:18,weight:.regular))
        }
    }
    private func reload() {
        guard isViewLoaded else { return }
        searching ? spinner.startAnimating() : spinner.stopAnimating()
        let vacant = !searching && sections.allSatisfy(\.rows.isEmpty)
        nothing.isHidden = !vacant
        start.isHidden = query.isEmpty
        if vacant, !query.isEmpty {
            start.configuration?.attributedTitle = AttributedString(L10n.format("New chat “%@”",table:.common,query),
                attributes:AttributeContainer([.font:UIFont.face(forTextStyle:.body)]))
        }
        table.reloadData()
    }

    private func move(_ step:Int) {
        let all = sections.enumerated().flatMap { section,group in group.rows.indices.map { IndexPath(row:$0,section:section) } }
        guard let current = all.firstIndex(of:highlighted) else { return }
        let previous = highlighted
        if steered || !docked {
            guard all.indices.contains(current + step) else { return }
            highlighted = all[current + step]
        }
        steered = true
        table.reconfigureRows(at:[previous,highlighted])
        table.scrollToRow(at:highlighted,at:.none,animated:false)
    }
    private func choose(_ path:IndexPath) {
        guard sections.indices.contains(path.section), sections[path.section].rows.indices.contains(path.row) else { return ask() }
        TouchFeedback.shared.play(.confirm)
        lookup?.cancel()
        pick?(sections[path.section].rows[path.row].choice)
    }
    private func ask() {
        guard !query.isEmpty else { return }
        TouchFeedback.shared.play(.confirm)
        lookup?.cancel()
        pick?(.ask(query))
    }
    func textFieldShouldReturn(_ textField:UITextField) -> Bool { choose(highlighted); return false }
    override func accessibilityPerformEscape() -> Bool { close?(); return true }

    func numberOfSections(in tableView:UITableView) -> Int { sections.count }
    func tableView(_ tableView:UITableView,numberOfRowsInSection section:Int) -> Int { sections[section].rows.count }
    func tableView(_ tableView:UITableView,heightForHeaderInSection section:Int) -> CGFloat {
        sections[section].title == nil ? .leastNormalMagnitude : UITableView.automaticDimension
    }
    func tableView(_ tableView:UITableView,estimatedHeightForHeaderInSection section:Int) -> CGFloat { 44 }
    func tableView(_ tableView:UITableView,heightForFooterInSection section:Int) -> CGFloat { .leastNormalMagnitude }
    func tableView(_ tableView:UITableView,viewForHeaderInSection section:Int) -> UIView? {
        guard let name = sections[section].title else { return nil }
        let title = label("",.caption,color:TideTheme.secondary)
        title.text = name
        title.accessibilityTraits.insert(.header)
        let box = UIView()
        box.install(title)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo:box.leadingAnchor,constant:SearchCell.margin),
            title.trailingAnchor.constraint(equalTo:box.trailingAnchor,constant:-SearchCell.margin),
            title.topAnchor.constraint(equalTo:box.topAnchor,constant:section == 0 ? 10 : 20),
            title.bottomAnchor.constraint(equalTo:box.bottomAnchor,constant:-4)
        ])
        return box
    }
    func tableView(_ tableView:UITableView,cellForRowAt path:IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier:"row",for:path) as! SearchCell
        cell.show(sections[path.section].rows[path.row],words:query)
        cell.lit = path == highlighted && (steered || !docked)
        return cell
    }
    func tableView(_ tableView:UITableView,didSelectRowAt path:IndexPath) {
        tableView.deselectRow(at:path,animated:false)
        choose(path)
    }
}

/// A saved file, whether it was shared in a conversation or added on its own.
struct SearchFile:Sendable {
    let name:String
    let picture:Bool
    let date:Date
    let thread:String?

    static func all(of owner:String) async -> [SearchFile] {
        guard !owner.isEmpty else { return [] }
        return await Task.detached(priority:.userInitiated) {
            guard let archive = try? ChatArchive(user:owner), let index = try? LibraryIndex.load(in:archive) else { return [] }
            return index.files(in:archive.threads.filter { !$0.belongsToDesk }).map {
                SearchFile(name:$0.file.name,picture:$0.isImage,date:$0.date,thread:$0.thread?.id.uuidString)
            }
        }.value
    }
}

/// A title, and beneath it the line that matched, set in the face replies use.
private final class SearchCell:UITableViewCell {
    static let margin:CGFloat = 28
    var lit = false { didSet { setNeedsUpdateConfiguration() } }
    private let icon = UIImageView()
    private let title = UILabel()
    private let quote = UILabel()
    private let date = UILabel()

    override init(style:UITableViewCell.CellStyle,reuseIdentifier:String?) {
        super.init(style:style,reuseIdentifier:reuseIdentifier)
        backgroundColor = .clear
        icon.contentMode = .scaleAspectFit
        quote.numberOfLines = 2
        for text in [title,quote,date] { text.adjustsFontForContentSizeCategory = true }
        date.font = TideTheme.TypeRole.meta.font
        date.textColor = TideTheme.secondary.color
        date.setContentHuggingPriority(.required,for:.horizontal)
        date.setContentCompressionResistancePriority(.required,for:.horizontal)
        let head = UIStackView(arrangedSubviews:[title,date])
        head.spacing = 12
        head.alignment = .firstBaseline
        let words = UIStackView(arrangedSubviews:[head,quote])
        words.axis = .vertical
        words.spacing = 4
        let row = UIStackView(arrangedSubviews:[icon,words])
        row.spacing = 14
        row.alignment = .center
        contentView.install(row)
        let width = icon.widthAnchor.constraint(equalToConstant:24)
        width.priority = .init(999)
        NSLayoutConstraint.activate([
            width,icon.heightAnchor.constraint(equalToConstant:24),
            row.leadingAnchor.constraint(equalTo:contentView.leadingAnchor,constant:Self.margin),
            row.trailingAnchor.constraint(equalTo:contentView.trailingAnchor,constant:-Self.margin),
            row.topAnchor.constraint(equalTo:contentView.topAnchor,constant:12),
            row.bottomAnchor.constraint(equalTo:contentView.bottomAnchor,constant:-12)
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
    required init?(coder:NSCoder) { fatalError() }

    func show(_ entry:SearchPalette.Entry,words:String) {
        icon.image = entry.image
        icon.tintColor = entry.tint
        icon.isHidden = entry.image == nil
        title.attributedText = Self.mark(words,in:entry.title,.face(forTextStyle:.body),TideTheme.ink.color)
        quote.isHidden = entry.detail == nil
        let serif = UIFontMetrics(forTextStyle:.subheadline).scaledFont(for:Typeface.reply.font(15.5))
        if let detail = entry.detail { quote.attributedText = Self.mark(words,in:detail,serif,TideTheme.reply.color) }
        date.text = entry.date
        date.isHidden = entry.date == nil
        accessibilityLabel = [entry.title,entry.detail,entry.date].compactMap { $0 }.joined(separator:", ")
    }
    private static func mark(_ words:String,in text:String,_ font:UIFont,_ color:UIColor) -> NSAttributedString {
        let result = NSMutableAttributedString(string:text,attributes:[.font:font,.foregroundColor:color])
        guard !words.isEmpty, let range = text.range(of:words,options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive]) else { return result }
        result.addAttributes([.foregroundColor:TideTheme.controlAccent.color],range:NSRange(range,in:text))
        return result
    }
    override func updateConfiguration(using state:UICellConfigurationState) {
        super.updateConfiguration(using:state)
        var bed = UIBackgroundConfiguration.clear()
        bed.cornerRadius = 16
        bed.backgroundInsets = .init(top:1,leading:12,bottom:1,trailing:12)
        bed.backgroundColor = lit || state.isHighlighted || state.isSelected ? TideTheme.disc : .clear
        backgroundConfiguration = bed
    }
}

/// Arrow keys choose a result while the cursor stays in the field. With words
/// in it the field can also hand them to a new chat.
private final class PaletteField:UISearchTextField {
    var ask:(()->Void)?
    var canAsk = false {
        didSet {
            guard canAsk != oldValue else { return }
            rightViewMode = canAsk ? .always : .never
            setNeedsLayout()
        }
    }
    private lazy var tail:UIView = {
        let wipe = UIButton(configuration:.plain(),primaryAction:UIAction { [weak self] _ in
            self?.text = ""
            self?.sendActions(for:.editingChanged)
        })
        wipe.configuration?.image = UIImage(icon:"xmark.circle.fill",withConfiguration:UIImage.SymbolConfiguration(pointSize:16,weight:.regular))
        wipe.configuration?.baseForegroundColor = TideTheme.secondary.color
        wipe.configuration?.contentInsets = .zero
        wipe.accessibilityLabel = L10n.string("accessibility.dot_journal.clear_search",table:.accessibility)
        let write = PressFeedbackButton(type:.custom)
        write.configuration = .filled().typed
        write.configuration?.cornerStyle = .capsule
        write.configuration?.contentInsets = .zero
        write.configuration?.baseBackgroundColor = TideTheme.ink.color
        write.configuration?.baseForegroundColor = TideTheme.paper.color
        write.configuration?.image = glyph("square.and.pencil",withConfiguration:UIImage.SymbolConfiguration(pointSize:16,weight:.medium))
        write.addAction(UIAction { [weak self] _ in self?.ask?() },for:.touchUpInside)
        write.accessibilityLabel = L10n.string("New chat",table:.common)
        write.accessibilityIdentifier = "search-ask"
        let row = UIView(frame:CGRect(x:0,y:0,width:80,height:44))
        wipe.frame = CGRect(x:0,y:0,width:36,height:44)
        write.frame = CGRect(x:42,y:4,width:36,height:36)
        row.addSubview(wipe)
        row.addSubview(write)
        return row
    }()
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard rightView !== tail else { return }
        clearButtonMode = .never
        rightView = tail
        rightViewMode = canAsk ? .always : .never
    }
    override func leftViewRect(forBounds bounds:CGRect) -> CGRect {
        CGRect(x:effectiveUserInterfaceLayoutDirection == .rightToLeft ? bounds.width - 33 : 9,y:0,width:24,height:bounds.height)
    }
    override func rightViewRect(forBounds bounds:CGRect) -> CGRect {
        let inset = max(3,(bounds.height - 36) / 2) - 2
        return CGRect(x:effectiveUserInterfaceLayoutDirection == .rightToLeft ? inset : bounds.width - 80 - inset,y:(bounds.height - 44) / 2,width:80,height:44)
    }
    private func words(_ bounds:CGRect) -> CGRect {
        let lead:CGFloat = 38, tail:CGFloat = canAsk ? 94 : 18
        let flipped = effectiveUserInterfaceLayoutDirection == .rightToLeft
        return CGRect(x:flipped ? tail : lead,y:0,width:max(0,bounds.width - lead - tail),height:bounds.height)
    }
    override func textRect(forBounds bounds:CGRect) -> CGRect { words(bounds) }
    override func editingRect(forBounds bounds:CGRect) -> CGRect { words(bounds) }
    override func placeholderRect(forBounds bounds:CGRect) -> CGRect { words(bounds) }
    var move:((Int)->Void)?
    override var keyCommands:[UIKeyCommand]? {
        [UIKeyCommand.inputUpArrow,UIKeyCommand.inputDownArrow].map {
            let key = UIKeyCommand(input:$0,modifierFlags:[],action:#selector(step(_:)))
            key.wantsPriorityOverSystemBehavior = true
            return key
        } + (super.keyCommands ?? [])
    }
    @objc private func step(_ key:UIKeyCommand) { move?(key.input == UIKeyCommand.inputUpArrow ? -1 : 1) }
}
