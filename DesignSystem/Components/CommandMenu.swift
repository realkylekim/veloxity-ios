import UIKit

/// UIKit selection offsets count UTF-16 code units. Filter on the prefix but
/// replace the whole mention when the caret is in the middle of a token.
struct CommandToken: Equatable {
    let query: String
    let range: NSRange

    init?(_ text: String, selection: NSRange) {
        guard selection.length == 0, selection.location > 0,
              selection.location <= text.utf16.count,
              let caret = Range(selection, in:text)?.lowerBound else { return nil }
        func valid(_ c: Character) -> Bool {
            c.isLetter || c.isNumber || "._-".contains(c)
        }
        var start = caret
        while start > text.startIndex, valid(text[text.index(before:start)]) {
            text.formIndex(before:&start)
        }
        guard start > text.startIndex else { return nil }
        let at = text.index(before:start)
        guard text[at] == "@" || text[at] == "＠" else { return nil }
        if at > text.startIndex {
            let previous = text[text.index(before:at)]
            guard previous.isWhitespace || "([{'“‘「『（【，。！：、？".contains(previous) ||
                    previous.unicodeScalars.first.map({ (0x3400...0x9fff).contains($0.value) }) == true else { return nil }
        }
        var end = caret
        while end < text.endIndex, valid(text[end]) { text.formIndex(after:&end) }
        query = String(text[start..<caret])
        range = NSRange(at..<end,in:text)
    }
}

struct CommandSuggestion: Equatable {
    let id: String
    let title: String
    let symbol: String
    let prompt: String?

    var plugin: ComposerPlugin? {
        guard id.hasPrefix("plugin-") else { return nil }
        return ComposerPlugin(rawValue:String(id.dropFirst(7)))
    }

    static func matches(_ query: String, files: [String], plugins:Bool = false) -> [Self] {
        let shortcuts = [
            ("idea","Think through an idea","lightbulb.fill","Help me think through this idea: "),
            ("plan","Turn notes into a plan","list.bullet.clipboard","Turn these notes into a plan: "),
            ("summary","Summarize","text.alignleft","Summarize this text: "),
            ("translate","Translate","translate","Translate this text: "),
            ("study","Study","book.fill","Help me study this topic: ")
        ]
        var result: [Self] = []
        if plugins {
            for tool in ComposerPlugin.allCases where query.isEmpty || tool.title.localizedStandardContains(query) || tool.rawValue.localizedStandardContains(query) {
                let suggestion = Self(id:"plugin-" + tool.rawValue,title:tool.title,symbol:tool.symbol,prompt:nil)
                // With a hardware keyboard Return accepts the first match. Prefer
                // @search over a match in the middle of “Deep research”.
                let exact = [tool.title,tool.rawValue].contains { $0.localizedCaseInsensitiveCompare(query) == .orderedSame }
                if exact { result.insert(suggestion,at:0) } else { result.append(suggestion) }
            }
        }
        let prompts = shortcuts.compactMap { id, name, symbol, prompt -> Self? in
            if plugins && id == "study" { return nil }
            guard query.isEmpty || [id,name,L10n.string(name, table: .common)].contains(where:{ $0.localizedStandardContains(query) }) else { return nil }
            return Self(id:id,title:L10n.string(name, table: .common),symbol:symbol,prompt:L10n.string(prompt, table: .common))
        }
        var seen = Set<String>()
        for (i,name) in files.enumerated() where !name.isEmpty && seen.insert(name).inserted {
            guard query.isEmpty || name.localizedStandardContains(query) else { continue }
            result.append(Self(id:"file-\(i)",title:name,symbol:"doc.fill",prompt:nil))
        }
        if plugins && (query.isEmpty || L10n.string("Files", table: .common).localizedStandardContains(query)) {
            result.append(Self(id:"browse", title:L10n.string("common.command_menu.browse_files", table: .common), symbol:"folder", prompt:nil))
        }
        return result + prompts
    }
}

/// Floats within the owning controller so the editor retains first responder.
/// The keyboard guide moves the composer and its anchored results together.
final class CommandMenu: UIView, UITableViewDelegate, UITableViewDataSource, UIGestureRecognizerDelegate {
    var pick: ((CommandSuggestion) -> Void)?
    var cancel: (() -> Void)?
    private let glass = UIVisualEffectView()
    private let fade = CAGradientLayer()
    private var plugins = false
    private let heading = label("Type to search prompts and files",.caption,color:TideTheme.reply)
    private let close = PressFeedbackButton(type:.custom)
    private let table = UITableView(frame:.zero,style:.plain)
    private let empty = label("No matching prompts or files",.caption,color:TideTheme.reply)
    private var rows: [CommandSuggestion] = []
    private var highlighted = 0
    private lazy var preferredHeight = heightAnchor.constraint(equalToConstant:268)
    private lazy var outside = UITapGestureRecognizer(target:self,action:#selector(dismissMenu))
    private weak var input: GlassInput?

    override init(frame: CGRect) {
        super.init(frame:frame)
        accessibilityIdentifier = "commandMenu"
        install(glass)
        glass.pinEdges(to:self)
        glass.clipsToBounds = true
        glass.layer.cornerRadius = 28
        glass.layer.cornerCurve = .continuous
        if #available(iOS 26,*) { glass.cornerConfiguration = .uniformCorners(radius:28) }
        glass.contentView.addSubview(heading)
        heading.numberOfLines = 1
        heading.adjustsFontSizeToFitWidth = true
        heading.minimumScaleFactor = 0.8
        heading.accessibilityTraits.insert(.header)
        close.setImage(glyph("xmark",withConfiguration:UIImage.SymbolConfiguration(pointSize:11,weight:.semibold)),for:.normal)
        close.tintColor = TideTheme.secondary.color
        close.accessibilityIdentifier = "closeCommands"
        close.accessibilityLabel = L10n.string("accessibility.command_menu.close_suggestions", table: .accessibility)
        close.addTarget(self,action:#selector(dismissMenu),for:.touchUpInside)
        table.backgroundColor = .clear
        table.showsVerticalScrollIndicator = false
        table.layer.mask = fade
        table.separatorStyle = .none
        table.contentInsetAdjustmentBehavior = .never
        table.dataSource = self
        table.delegate = self
        table.register(CommandCell.self,forCellReuseIdentifier:"suggestion")
        glass.contentView.addSubview(table)
        glass.contentView.addSubview(close)
        empty.textAlignment = .center
        empty.numberOfLines = 2
        outside.delegate = self
        outside.cancelsTouchesInView = false
        preferredHeight.priority = .init(800)
        applyTheme()
        NotificationCenter.default.addObserver(self,selector:#selector(applyTheme),
            name:UIAccessibility.reduceTransparencyStatusDidChangeNotification,object:nil)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self, UITraitVerticalSizeClass.self]) {
            (menu: CommandMenu,_: UITraitCollection) in
            menu.applyTheme()
            menu.updateHeight()
            menu.table.reloadData()
        }
    }
    required init?(coder:NSCoder) { fatalError() }

    @objc private func applyTheme() {
        glass.effect = glassMaterial()
        glass.backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? TideTheme.floating.color : .clear
    }

    private func updateHeight() {
        let compact = traitCollection.preferredContentSizeCategory >= .extraExtraLarge
        if plugins {
            heading.text = compact ? L10n.string("common.command_menu.plugins_and_files", table: .common) : L10n.string("Type to search plugins and files", table: .common)
            empty.text = L10n.string("common.command_menu.no_matching_plugins_or_files", table: .common)
        } else {
            heading.text = compact ? L10n.string("common.command_menu.prompts_and_files", table: .common) : L10n.string("Type to search prompts and files", table: .common)
            empty.text = L10n.string("No matching prompts or files", table: .common)
        }
        let line = TideTheme.TypeRole.list.font.lineHeight
        table.rowHeight = max(48,ceil(line + 20))
        let header = max(44,ceil(heading.font.lineHeight + 12))
        let count = min(4.5,CGFloat(max(1,rows.count)))
        preferredHeight.constant = header + count * table.rowHeight + 8
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width, height = bounds.height
        let header = max(44,ceil(heading.font.lineHeight + 12))
        let short = height < header + table.rowHeight
        heading.isHidden = short
        heading.frame = CGRect(x:20,y:0,width:max(0,width - 66),height:header)
        close.frame = CGRect(x:width - 48,y:short ? 0 : (header - 44)/2,width:44,height:44)
        let top: CGFloat = short ? 0 : header
        table.frame = CGRect(x:8,y:top,width:max(0,width - (short ? 56 : 16)),height:max(0,height - top - (short ? 0 : 8)))
        table.alwaysBounceVertical = false
        table.isScrollEnabled = table.rowHeight * CGFloat(rows.count) > table.bounds.height
        updateFade()
    }

    func scrollViewDidScroll(_ scrollView:UIScrollView) { updateFade() }

    private func updateFade() {
        let bounds = table.bounds
        guard bounds.height > 0 else { return }
        let height = CGFloat(rows.count) * table.rowHeight
        let top = min(18,max(0,bounds.minY)) / bounds.height
        let bottom = min(22,max(0,height - bounds.maxY)) / bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        fade.colors = [top > 0 ? UIColor.clear.cgColor : UIColor.black.cgColor, UIColor.black.cgColor,
                       UIColor.black.cgColor, bottom > 0 ? UIColor.clear.cgColor : UIColor.black.cgColor]
        fade.locations = [0, NSNumber(value:Double(top)), NSNumber(value:Double(1 - bottom)), 1]
        CATransaction.commit()
    }

    func show(_ choices: [CommandSuggestion], above input: GlassInput, in host: UIView) {
        plugins = input.onPlugin != nil
        let opening = superview == nil
        if opening {
            self.input = input
            host.install(self)
            host.addGestureRecognizer(outside)
            let top = topAnchor.constraint(greaterThanOrEqualTo:host.safeAreaLayoutGuide.topAnchor,constant:8)
            top.priority = .init(990)
            NSLayoutConstraint.activate([top,preferredHeight,
                heightAnchor.constraint(greaterThanOrEqualToConstant:44),
                leadingAnchor.constraint(equalTo:input.leadingAnchor),
                trailingAnchor.constraint(equalTo:input.trailingAnchor),
                bottomAnchor.constraint(equalTo:input.topAnchor,constant:-12)])
        }
        guard opening || choices != rows else { return }
        rows = choices
        highlighted = 0
        table.backgroundView = rows.isEmpty ? empty : nil
        updateHeight()
        table.reloadData()
        table.setContentOffset(.zero,animated:false)
        if opening {
            if !UIAccessibility.isReduceMotionEnabled {
                transform = CGAffineTransform(translationX:0,y:6)
                alpha = 0
                UIView.animate(withDuration:0.16,delay:0,options:[.allowUserInteraction,.curveEaseOut]) {
                    self.transform = .identity
                    self.alpha = 1
                }
            }
            UIAccessibility.post(notification:.announcement,argument:heading.text)
        }
    }
    override func willMove(toSuperview newSuperview: UIView?) {
        if newSuperview == nil { outside.view?.removeGestureRecognizer(outside) }
        super.willMove(toSuperview:newSuperview)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let view = touch.view else { return false }
        return !view.isDescendant(of:self) && !(input.map { view.isDescendant(of:$0.textView) } ?? false)
    }
    @objc private func dismissMenu() { cancel?() }
    override func accessibilityPerformEscape() -> Bool { dismissMenu(); return true }

    func handleKey(_ key: String) {
        switch key {
        case UIKeyCommand.inputEscape: dismissMenu()
        case "\r": if rows.indices.contains(highlighted) { pick?(rows[highlighted]) }
        default:
            guard !rows.isEmpty else { return }
            highlighted = (highlighted + (key == UIKeyCommand.inputUpArrow ? -1 : 1) + rows.count) % rows.count
            for case let cell as CommandCell in table.visibleCells {
                cell.current = table.indexPath(for:cell)?.row == highlighted
            }
            table.scrollToRow(at:IndexPath(row:highlighted,section:0),at:.none,animated:false)
        }
    }

    func tableView(_ tableView:UITableView,numberOfRowsInSection section:Int) -> Int { rows.count }
    func tableView(_ tableView:UITableView,cellForRowAt indexPath:IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier:"suggestion",for:indexPath) as! CommandCell
        cell.configure(rows[indexPath.row],current:indexPath.row == highlighted)
        return cell
    }
    func tableView(_ tableView:UITableView,didSelectRowAt indexPath:IndexPath) {
        guard rows.indices.contains(indexPath.row) else { return }
        pick?(rows[indexPath.row])
    }
}

private final class CommandCell: UITableViewCell {
    private let icon = UIImageView()
    private let title = label("",.list)
    private let detail = label("",.caption,color:TideTheme.reply)
    var current = false { didSet { updateTint() } }

    override init(style:UITableViewCell.CellStyle,reuseIdentifier:String?) {
        super.init(style:style,reuseIdentifier:reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        isAccessibilityElement = true
        contentView.layer.cornerCurve = .continuous
        contentView.layer.cornerRadius = 16
        icon.contentMode = .scaleAspectFit
        title.numberOfLines = 1
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        detail.numberOfLines = 1
        let stack = UIStackView(arrangedSubviews:[icon,title,detail])
        stack.spacing = 12
        stack.alignment = .center
        contentView.install(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant:23),icon.heightAnchor.constraint(equalToConstant:24),
            stack.leadingAnchor.constraint(equalTo:contentView.leadingAnchor,constant:13),
            stack.trailingAnchor.constraint(equalTo:contentView.trailingAnchor,constant:-13),
            stack.centerYAnchor.constraint(equalTo:contentView.centerYAnchor)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }
    func configure(_ item:CommandSuggestion,current:Bool) {
        let accents:[String:UIColor] = ["idea":.systemOrange,"plan":.systemBlue,"study":.systemPink,
                                       "translate":.systemIndigo,"summary":.systemTeal]
        icon.image = item.plugin?.artwork ?? UIImage(systemName:item.symbol,withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.medium))
        icon.tintColor = accents[item.id] ?? TideTheme.controlAccent.color
        title.text = item.title
        detail.text = item.plugin != nil ? L10n.string("common.command_menu.plugin", table: .common) : L10n.string(item.prompt == nil ? "File" : "Prompt", table: .common)
        detail.isHidden = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        accessibilityIdentifier = "command-" + item.id
        accessibilityLabel = item.title
        accessibilityValue = detail.text
        accessibilityTraits = current ? [.button,.selected] : .button
        self.current = current
    }
    override func setHighlighted(_ highlighted:Bool,animated:Bool) {
        super.setHighlighted(highlighted,animated:animated)
        updateTint()
    }
    private func updateTint() {
        contentView.backgroundColor = TideTheme.ink.color.withAlphaComponent(isHighlighted ? 0.17 : current ? 0.09 : 0)
        if current { accessibilityTraits.insert(.selected) } else { accessibilityTraits.remove(.selected) }
    }
}
