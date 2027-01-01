import UIKit

/// Keeps focus, selection and marked text intact while the result set changes.
final class ConversationFilter: UIStackView {
    let field = UISearchTextField()
    let tabs = GlassTabs(["Chats","Archived","Trash"].map { L10n.string($0,table:.common) },identifiers:["room-Conversations","room-Archived","room-Trash"])
    var newChat:(()->Void)?
    private let search = UIStackView()
    private lazy var compose = GlyphButton("square.and.pencil","New") { [weak self] in self?.newChat?() }
    var showsCompose = true {
        didSet {
            guard showsCompose != oldValue else { return }
            if showsCompose { search.addArrangedSubview(compose) }
            else { compose.removeFromSuperview() }
        }
    }
    var changed:((Int,String)->Void)?
    private var folder = 0

    override init(frame:CGRect) {
        super.init(frame:frame)
        axis = .vertical
        spacing = 10
        styleSearch(field)
        field.attributedPlaceholder = NSAttributedString(string:L10n.string("chat.conversation_list.search_conversations", table: .chat),attributes:[.foregroundColor:TideTheme.secondary.color])
        field.accessibilityIdentifier = "history-query"
        field.accessibilityLabel = L10n.string("accessibility.navigation_drawer.search_conversations", table: .accessibility)
        field.autocorrectionType = .no
        field.returnKeyType = .search
        field.font = .face(forTextStyle:.body)
        field.adjustsFontForContentSizeCategory = true
        field.tintColor = TideTheme.controlAccent.color
        field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        field.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
        field.addAction(UIAction { [weak self] _ in
            guard let self, field.markedTextRange == nil else { return }
            changed?(folder,field.text ?? "")
        },for:.editingChanged)
        field.addAction(UIAction { [weak self] _ in self?.field.resignFirstResponder() },for:.editingDidEndOnExit)
        compose.accessibilityIdentifier = "room-New"
        search.isLayoutMarginsRelativeArrangement = true
        search.directionalLayoutMargins = .init(top:0,leading:16,bottom:0,trailing:16)
        search.addArrangedSubview(field)
        search.addArrangedSubview(compose)
        search.spacing = 10
        search.alignment = .center
        addArrangedSubview(search)
        let line = UIView()
        line.install(tabs)
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo:line.topAnchor),tabs.bottomAnchor.constraint(equalTo:line.bottomAnchor),
            tabs.centerXAnchor.constraint(equalTo:line.centerXAnchor),tabs.leadingAnchor.constraint(greaterThanOrEqualTo:line.leadingAnchor,constant:16),
            tabs.trailingAnchor.constraint(lessThanOrEqualTo:line.trailingAnchor,constant:-16)
        ])
        addArrangedSubview(line)
        tabs.changed = { [weak self] index in
            guard let self else { return }
            field.resignFirstResponder()
            field.text = ""
            folder = index
            changed?(index,"")
        }
    }
    required init(coder:NSCoder) { fatalError() }
}

final class ConversationCell:UITableViewCell {
    private(set) var pointerInside = false
    @objc private func hover(_ gesture:UIHoverGestureRecognizer) {
        let inside = gesture.state == .began || gesture.state == .changed
        guard inside != pointerInside else { return }
        pointerInside = inside
        setNeedsUpdateConfiguration()
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        pointerInside = false
        setNeedsUpdateConfiguration()
    }

    private let title = label("",.list)
    private let preview = label("",.caption,color:TideTheme.reply)
    private let time = label("",.caption,color:TideTheme.secondary)
    private let line = UIStackView()
    private let pin = UIImageView()
    override init(style:UITableViewCell.CellStyle,reuseIdentifier:String?) {
        super.init(style:style,reuseIdentifier:reuseIdentifier)
        backgroundColor = .clear
        setWorkspaceSelection(true)
        addGestureRecognizer(UIHoverGestureRecognizer(target:self,action:#selector(hover(_:))))
        title.font = UIFontMetrics(forTextStyle:.body).scaledFont(for:.face(ofSize:17,weight:.medium))
        title.numberOfLines = 2
        title.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        preview.font = .face(forTextStyle:.subheadline)
        preview.textColor = TideTheme.secondary.color
        preview.numberOfLines = 2
        time.font = .face(forTextStyle:.footnote)
        time.setContentCompressionResistancePriority(.required,for:.horizontal)
        time.setContentHuggingPriority(.required,for:.horizontal)
        time.textAlignment = .natural
        line.spacing = 6
        pin.tintColor = TideTheme.controlAccent.color
        pin.preferredSymbolConfiguration = .init(textStyle:.subheadline,scale:.small)
        pin.setContentHuggingPriority(.required,for:.horizontal)
        let first = UIStackView(arrangedSubviews:[pin,title])
        first.alignment = .center
        first.spacing = 6
        line.addArrangedSubview(first)
        line.addArrangedSubview(time)
        let content = UIStackView(arrangedSubviews:[line,preview])
        content.axis = .vertical
        content.spacing = 4
        contentView.install(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo:contentView.leadingAnchor,constant:24),
            content.trailingAnchor.constraint(equalTo:contentView.trailingAnchor,constant:-24),
            content.topAnchor.constraint(equalTo:contentView.topAnchor,constant:13),
            content.bottomAnchor.constraint(equalTo:contentView.bottomAnchor,constant:-13)
        ])
        updateType()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (cell:ConversationCell,_) in cell.updateType() }
    }
    required init?(coder:NSCoder) { fatalError() }
    private func updateType() {
        let stack = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        preview.numberOfLines = stack ? 0 : 1
        title.numberOfLines = stack ? 0 : 1
        line.axis = stack ? .vertical : .horizontal
        line.alignment = stack ? .leading : .top
    }
    func show(_ item:LocalThread) {
        accessibilityIdentifier = "conversation-" + item.id.uuidString
        title.text = item.title
        pin.isHidden = !item.pinned && item.deleted == nil
        pin.image = UIImage(icon:item.deleted != nil ? "arrow.uturn.backward.circle" : "pin.fill")
        pin.accessibilityLabel = L10n.string(item.deleted != nil ? "Restore":"Pinned", table: .common)
        let date = item.deleted ?? item.updated
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { time.text = date.formatted(date:.omitted,time:.shortened) }
        else if calendar.isDate(date,equalTo:Date(),toGranularity:.year) { time.text = date.formatted(.dateTime.month(.abbreviated).day()) }
        else { time.text = date.formatted(date:.numeric,time:.omitted) }
        // Bound work per visible row. Leading blank lines and Markdown markers
        // should never be the only content visible in a one-line excerpt.
        let source = String((item.citationTurn?.excerpt ?? "").drop(while:{ $0.isWhitespace }).prefix(320))
        let excerpt = String(MessageMarkdown.render(source).characters)
            .split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ")
        var parts = item.tags.filter { !$0.isEmpty }.map { "#"+$0 }
        if let project = item.project, !project.isEmpty { parts.insert(project,at:0) }
        if !excerpt.isEmpty && excerpt != item.title { parts.append(excerpt) }
        if parts.isEmpty { parts.append(String.localizedStringWithFormat(L10n.string("chat.conversation_list.messages", table: .chat),item.turns.count)) }
        preview.text = parts.joined(separator:"  ")
        title.accessibilityLabel = nil
        preview.accessibilityLabel = nil
        TaiwanFlag.apply(to: title)
        TaiwanFlag.apply(to: preview)
        accessibilityHint = item.deleted == nil ? L10n.string("accessibility.conversation_list.open_conversation", table: .accessibility) : L10n.string("accessibility.conversation_list.restore_conversation", table: .accessibility)
    }
}

enum ConversationMove {
    case archive, unarchive, trash, restore

    var title:String {
        switch self {
        case .archive: return L10n.string("chat.conversation_list.archive", table: .chat)
        case .unarchive: return L10n.string("chat.conversation_list.unarchive", table: .chat)
        case .trash: return L10n.string("chat.workspace_preferences.move_to_trash", table: .chat)
        case .restore: return L10n.string("chat.conversation_list.restore", table: .chat)
        }
    }
    var confirmation:String {
        switch self {
        case .archive: return L10n.string("chat.conversation_list.conversation_archived", table: .chat)
        case .unarchive: return L10n.string("chat.conversation_list.moved_to_chats", table: .chat)
        case .trash: return L10n.string("chat.conversation_list.moved_to_trash", table: .chat)
        case .restore: return L10n.string("chat.conversation_list.conversation_restored", table: .chat)
        }
    }
    var symbol:String {
        switch self {
        case .archive: return "archivebox.fill"
        case .unarchive: return "tray.and.arrow.up.fill"
        case .trash: return "trash.fill"
        case .restore: return "arrow.uturn.backward"
        }
    }
}

/// Retain just the reversible metadata, never a second copy of chat contents.
struct ConversationUndo {
    let id:UUID
    let archived:Bool?
    let deleted:Date?
    let previousUpdate:Date
    let revision:Date
}

/// What just happened to a chat, on its own piece of glass. The ring around the arrow shows how long it can be undone.
final class ConversationReceipt:UIView {
    private var timeout:Task<Void,Never>?
    private let glass = UIVisualEffectView(effect:glassMaterial(interactive:true))
    private let ring = CAShapeLayer()
    private let disc = UIView()
    private let expire:()->Void
    private let seconds:Double

    init(move:ConversationMove,undo:@escaping ()->Void,expire:@escaping ()->Void) {
        self.expire = expire
        seconds = UIAccessibility.isVoiceOverRunning ? 15 : 6
        super.init(frame:.zero)
        install(glass)
        glass.pinEdges(to:self)
        glass.contentView.backgroundColor = glass.effect == nil ? TideTheme.button.color : .clear
        let message = UILabel()
        message.text = move.confirmation
        message.font = .face(forTextStyle:.subheadline)
        message.adjustsFontForContentSizeCategory = true
        message.textColor = TideTheme.ink.color
        message.numberOfLines = 2
        message.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let button = PressFeedbackButton(type:.custom)
        button.accessibilityLabel = L10n.string("chat.conversation_list.undo",table:.chat)
        button.accessibilityIdentifier = "history-undo"
        button.addAction(UIAction { _ in TouchFeedback.shared.play(.retry); undo() },for:.touchUpInside)
        let word = UILabel()
        word.text = L10n.string("chat.conversation_list.undo",table:.chat)
        word.font = UIFontMetrics(forTextStyle:.subheadline).scaledFont(for:.face(ofSize:15,weight:.semibold))
        word.adjustsFontForContentSizeCategory = true
        word.textColor = TideTheme.controlAccent.color
        word.setContentCompressionResistancePriority(.required,for:.horizontal)
        let arrow = UIImageView(image:UIImage(icon:"arrow.uturn.backward",withConfiguration:UIImage.SymbolConfiguration(pointSize:11,weight:.bold)))
        arrow.tintColor = TideTheme.controlAccent.color
        arrow.contentMode = .center
        for view in [word,arrow,disc] { view.isUserInteractionEnabled = false }
        [disc,arrow,word].forEach(button.install)
        ring.fillColor = nil
        ring.lineWidth = 2
        ring.lineCap = .round
        disc.layer.addSublayer(ring)
        [message,button].forEach(glass.contentView.install)
        let inside = glass.contentView
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant:52),
            message.leadingAnchor.constraint(equalTo:inside.leadingAnchor,constant:20),
            message.topAnchor.constraint(greaterThanOrEqualTo:inside.topAnchor,constant:12),
            message.centerYAnchor.constraint(equalTo:inside.centerYAnchor),
            button.leadingAnchor.constraint(equalTo:message.trailingAnchor,constant:18),
            button.trailingAnchor.constraint(equalTo:inside.trailingAnchor),
            button.topAnchor.constraint(equalTo:inside.topAnchor),button.bottomAnchor.constraint(equalTo:inside.bottomAnchor),
            disc.leadingAnchor.constraint(equalTo:button.leadingAnchor),disc.centerYAnchor.constraint(equalTo:button.centerYAnchor),
            disc.widthAnchor.constraint(equalToConstant:26),disc.heightAnchor.constraint(equalToConstant:26),
            arrow.centerXAnchor.constraint(equalTo:disc.centerXAnchor),arrow.centerYAnchor.constraint(equalTo:disc.centerYAnchor),
            word.leadingAnchor.constraint(equalTo:disc.trailingAnchor,constant:8),word.centerYAnchor.constraint(equalTo:button.centerYAnchor),
            word.trailingAnchor.constraint(equalTo:button.trailingAnchor,constant:-20)
        ])
        let away = UIPanGestureRecognizer(target:self,action:#selector(push(_:)))
        addGestureRecognizer(away)
        timeout = Task { [seconds] in
            do { try await Task.sleep(for:.seconds(seconds)) } catch { return }
            expire()
        }
    }
    required init?(coder:NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.roundGlass(min(26,bounds.height / 2))
        ring.strokeColor = TideTheme.controlAccent.color.resolvedColor(with:traitCollection).cgColor
        guard ring.path == nil, disc.bounds.width > 0 else { return }
        ring.path = UIBezierPath(arcCenter:CGPoint(x:13,y:13),radius:12,startAngle:-.pi / 2,endAngle:1.5 * .pi,clockwise:true).cgPath
        let drain = CABasicAnimation(keyPath:"strokeEnd")
        drain.fromValue = 1
        drain.toValue = 0
        drain.duration = seconds
        ring.strokeEnd = 0
        ring.add(drain,forKey:"time")
    }
    /// Pushed down, it goes at once.
    @objc private func push(_ pan:UIPanGestureRecognizer) {
        let y = pan.translation(in:superview).y
        switch pan.state {
        case .changed: transform = CGAffineTransform(translationX:0,y:y > 0 ? y : y / (1 - y / 24))
        case .ended where y > 26 || pan.velocity(in:superview).y > 420: expire()
        default: UIView.animate(withDuration:0.34,delay:0,usingSpringWithDamping:0.8,initialSpringVelocity:0,options:[.allowUserInteraction]) { self.transform = .identity }
        }
    }
    func close() {
        timeout?.cancel()
        isUserInteractionEnabled = false
        let still = UIAccessibility.isReduceMotionEnabled
        UIView.animate(withDuration:0.2,delay:0,options:[.curveEaseIn,.beginFromCurrentState]) {
            self.alpha = 0
            if !still { self.transform = CGAffineTransform(translationX:0,y:30).scaledBy(x:0.94,y:0.94) }
        } completion: { _ in self.removeFromSuperview() }
    }
}
