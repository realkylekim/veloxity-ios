import UIKit

/// The shared look of a card that waits: a mark, a title, a line under it.
@MainActor enum PlateBox {
    static func fill(_ box: CGRect) {
        TideTheme.ink.color.withAlphaComponent(0.055).setFill()
        UIBezierPath(roundedRect: box, cornerRadius: 16).fill()
    }
    static func draw(_ mark: String, _ title: String, _ detail: String, ink: UIColor, in box: CGRect, hint: String? = nil) {
        let plate = box.insetBy(dx: 0, dy: 4)
        fill(plate)
        glyph(mark, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular))?
            .withTintColor(TideTheme.reply.color, renderingMode: .alwaysOriginal).draw(at: CGPoint(x: 16, y: plate.midY - 11))
        var right = plate.maxX - 16
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        if let hint {
            let text = NSAttributedString(string: hint, attributes: [.font: UIFont.face(ofSize: 15, weight: .semibold), .foregroundColor: TideTheme.controlAccent.color])
            let size = text.size()
            text.draw(at: CGPoint(x: right - size.width, y: plate.midY - size.height / 2))
            right -= size.width + 12
        }
        let width = max(10, right - 52)
        NSAttributedString(string: title, attributes: [.font: UIFont.face(ofSize: 15, weight: .medium), .foregroundColor: ink, .paragraphStyle: style])
            .draw(with: CGRect(x: 52, y: plate.midY - 20, width: width, height: 20), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        NSAttributedString(string: detail, attributes: [.font: UIFont.face(ofSize: 13, weight: .regular), .foregroundColor: TideTheme.secondary.color, .paragraphStyle: style])
            .draw(with: CGRect(x: 52, y: plate.midY + 1, width: width, height: 18), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
    }
}

/// Code with its colours, and how much room it takes.
@MainActor struct CodeSheet {
    static let head: CGFloat = 40, side: CGFloat = 14
    let name: String
    let text: NSAttributedString
    let size: CGSize
    var height: CGFloat { Self.head + size.height + 14 + 12 }

    init(_ language: String, _ code: String, font: UIFont, ink: UIColor, width: CGFloat, wraps: Bool) {
        name = CodeInk.title(language)
        let face = Typeface.variant(.code(ofSize: (font.pointSize * 0.82 * 2).rounded() / 2), script: Typeface.Script.of(code))
        text = CodeInk.draw(code, language, font: face, ink: ink)
        let room = CGSize(width: wraps ? max(20, width - Self.side * 2) : .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let box = text.boundingRect(with: room, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        size = CGSize(width: ceil(box.width) + 2, height: ceil(box.height))
    }
    func draw(_ box: CGSize) {
        PlateBox.fill(CGRect(x: 0, y: 6, width: box.width, height: box.height - 12))
        NSAttributedString(string: name, attributes: Self.title).draw(at: CGPoint(x: Self.side, y: 17))
        text.draw(with: CGRect(x: Self.side, y: 6 + Self.head, width: box.width - Self.side * 2, height: size.height), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }
    static var title: [NSAttributedString.Key: Any] { [.font: UIFont.face(ofSize: 13, weight: .medium), .foregroundColor: TideTheme.secondary.color] }
}

final class CodeCard: UIView {
    private let scroll = UIScrollView()
    private let words = UITextView(usingTextLayoutManager: false)
    private let title = UILabel()
    private let copy = PressFeedbackButton(type: .system)
    private let sheet: CodeSheet
    private let code: String
    private var back: Task<Void, Never>?

    init(_ language: String, _ code: String, font: UIFont, ink: UIColor) {
        self.code = code
        sheet = CodeSheet(language, code, font: font, ink: ink, width: 0, wraps: false)
        super.init(frame: .zero)
        backgroundColor = .clear
        contentMode = .redraw
        title.attributedText = NSAttributedString(string: sheet.name, attributes: CodeSheet.title)
        addSubview(title)
        words.attributedText = sheet.text
        words.isEditable = false
        words.isScrollEnabled = false
        words.backgroundColor = .clear
        words.textContainerInset = .zero
        words.textContainer.lineFragmentPadding = 0
        words.textContainer.lineBreakMode = .byClipping
        words.accessibilityIdentifier = "markdown-code"
        scroll.addSubview(words)
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInset = UIEdgeInsets(top: 0, left: CodeSheet.side, bottom: 0, right: CodeSheet.side)
        addSubview(scroll)
        copy.tintColor = TideTheme.reply.color
        copy.accessibilityLabel = L10n.string("chat.code.copy", table: .chat)
        copy.accessibilityIdentifier = "copy-code"
        mark("document.on.document")
        copy.addAction(UIAction { [weak self] _ in self?.take() }, for: .touchUpInside)
        addSubview(copy)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { back?.cancel() }

    private func mark(_ name: String) {
        copy.setImage(UIImage(icon: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)), for: .normal)
    }
    private func take() {
        UIPasteboard.general.string = code
        TouchFeedback.shared.play(.confirm)
        mark("checkmark")
        UIAccessibility.post(notification: .announcement, argument: L10n.string("chat.code.copied", table: .chat))
        back?.cancel()
        back = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { self?.mark("document.on.document") }
        }
    }
    override func draw(_ rect: CGRect) { PlateBox.fill(bounds.insetBy(dx: 0, dy: 6)) }
    override func layoutSubviews() {
        super.layoutSubviews()
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        copy.frame = CGRect(x: rtl ? 0 : bounds.width - 44, y: 4, width: 44, height: 44)
        title.frame = CGRect(x: rtl ? 44 : CodeSheet.side, y: 6, width: max(0, bounds.width - 58), height: CodeSheet.head)
        title.textAlignment = rtl ? .right : .left
        let first = scroll.bounds.width == 0
        scroll.frame = CGRect(x: 0, y: 6 + CodeSheet.head, width: bounds.width, height: max(0, bounds.height - 12 - CodeSheet.head))
        words.frame = CGRect(origin: .zero, size: CGSize(width: max(sheet.size.width, bounds.width - CodeSheet.side * 2), height: sheet.size.height))
        scroll.contentSize = CGSize(width: words.frame.width, height: 1)
        scroll.isScrollEnabled = sheet.size.width > bounds.width - CodeSheet.side * 2
        if first { scroll.contentOffset.x = -CodeSheet.side }
        scroll.layer.cornerRadius = 16
        scroll.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        scroll.clipsToBounds = true
    }
}

/// Colours for code. One quiet pass over the words, not a parser.
@MainActor enum CodeInk {
    private static let word = TideTheme.Pigment("A5431F", "F0A184"), quote = TideTheme.Pigment("2B6B4B", "9CCFAE"), number = TideTheme.Pigment("80560A", "E2B866"), type = TideTheme.Pigment("265E9E", "8FBDF0")
    private static let plus = TideTheme.Pigment("22774A", "8FD6AA"), minus = TideTheme.Pigment("B2342B", "F59A90")
    private static let names = ["js": "JavaScript", "javascript": "JavaScript", "jsx": "JSX", "ts": "TypeScript", "typescript": "TypeScript", "tsx": "TSX", "py": "Python", "python": "Python", "rb": "Ruby", "ruby": "Ruby", "swift": "Swift", "kt": "Kotlin", "kotlin": "Kotlin", "java": "Java", "c": "C", "cpp": "C++", "c++": "C++", "cs": "C#", "csharp": "C#", "objc": "Objective-C", "objective-c": "Objective-C", "go": "Go", "golang": "Go", "rs": "Rust", "rust": "Rust", "php": "PHP", "sh": "Shell", "bash": "Bash", "zsh": "Zsh", "shell": "Shell", "console": "Console", "powershell": "PowerShell", "sql": "SQL", "html": "HTML", "xml": "XML", "css": "CSS", "scss": "SCSS", "json": "JSON", "yaml": "YAML", "yml": "YAML", "toml": "TOML", "md": "Markdown", "markdown": "Markdown", "diff": "Diff", "dockerfile": "Dockerfile", "graphql": "GraphQL", "lua": "Lua", "r": "R", "dart": "Dart", "scala": "Scala", "haskell": "Haskell", "perl": "Perl", "matlab": "MATLAB", "latex": "LaTeX", "tex": "LaTeX", "vue": "Vue", "svelte": "Svelte", "metal": "Metal", "glsl": "GLSL", "mermaid": "Mermaid", "csv": "CSV"]
    static func title(_ language: String) -> String { names[language] ?? (["", "text", "txt", "plain", "plaintext"].contains(language) ? L10n.string("chat.code.plain", table: .chat) : language) }
    private static let words: Set<String> = Set("""
    abstract alias and as assert associatedtype async await base begin bool break case catch char class const constructor continue def default defer del delete do double echo elif else elsif end enum esac except export extends extension extern false fi final finally float fn for foreach from func function global go goto guard if impl implements import in include init inline inout instanceof int interface internal is lambda let local long loop map match mod module mut mutating namespace new nil none nonlocal not null nullptr object of operator or override package pass private protected protocol pub public raise range readonly ref repeat require return self short signed sizeof some static struct super switch template then this throw throws trait true try type typealias typedef typeof undefined union unless unsafe unsigned until use using val var virtual void volatile weak when where while with yield
    """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let tables: Set<String> = Set("select from where insert into values update set delete create table alter drop join left right inner outer full on group by order having limit offset union all distinct as and or not null primary key foreign references index view with case when then else end count sum avg min max like between exists in is asc desc default unique".split(separator: " ").map(String.init))
    private static let find = try! NSRegularExpression(pattern: ##"(?<c>//[^\n]*|/\*[\s\S]*?\*/|<!--[\s\S]*?-->)|(?<h>(?<![\w$&])[#][^\n]*)|(?<d>--[^\n]*)|(?<s>\"\"\"[\s\S]*?\"\"\"|'''[\s\S]*?'''|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\])*`)|(?<n>\b(?:0x[\da-fA-F_]+|\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?)\b)|(?<g></?[A-Za-z][\w:-]*|/?>)|(?<w>[A-Za-z_$@][\w$]*)"##)

    static func draw(_ code: String, _ language: String, font: UIFont, ink: UIColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        style.lineBreakMode = .byWordWrapping
        // Code reads from the left in every language.
        style.baseWritingDirection = .leftToRight
        style.alignment = .left
        style.tabStops = []
        style.defaultTabInterval = (" " as NSString).size(withAttributes: [.font: font]).width * 4
        let text = NSMutableAttributedString(string: code, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: style])
        guard code.utf16.count < 60_000, !["", "text", "txt", "plain", "plaintext", "csv", "mermaid"].contains(language) else { return text }
        let whole = code as NSString, all = NSRange(location: 0, length: whole.length)
        func paint(_ pigment: UIColor, _ range: NSRange) { text.addAttribute(.foregroundColor, value: pigment, range: range) }
        if language == "diff" || language == "patch" {
            whole.enumerateSubstrings(in: all, options: .byLines) { line, range, _, _ in
                if line?.hasPrefix("+") == true { paint(plus.color, range) } else if line?.hasPrefix("-") == true { paint(minus.color, range) } else if line?.hasPrefix("@@") == true { paint(type.color, range) }
            }
            return text
        }
        let hash = ["py", "python", "rb", "ruby", "sh", "bash", "zsh", "shell", "console", "yaml", "yml", "toml", "r", "perl", "dockerfile", "powershell", "graphql", "makefile", "ini"].contains(language)
        let markup = ["html", "xml", "svg", "vue", "svelte", "jsx", "tsx"].contains(language), sql = language == "sql", dashes = sql || ["lua", "haskell"].contains(language)
        let data = ["json", "yaml", "yml", "toml"].contains(language)
        for match in find.matches(in: code, range: all) {
            func has(_ name: String) -> NSRange? { let range = match.range(withName: name); return range.location == NSNotFound ? nil : range }
            if let range = has("c") { if !hash || !whole.substring(with: range).hasPrefix("//") { paint(TideTheme.secondary.color, range) } }
            else if let range = has("h") { if hash { paint(TideTheme.secondary.color, range) } else if ["c", "cpp", "c++", "objc", "swift", "metal", "glsl"].contains(language) { paint(word.color, NSRange(location: range.location, length: whole.substring(with: range).prefix { !$0.isWhitespace && $0 != "(" }.utf16.count)) } }
            else if let range = has("d") { if dashes { paint(TideTheme.secondary.color, range) } }
            else if let range = has("s") {
                let next = NSMaxRange(range)
                paint(data && next < whole.length && whole.character(at: next) == 58 ? type.color : quote.color, range)
            }
            else if let range = has("n") { paint(number.color, range) }
            else if let range = has("g") { if markup { paint(type.color, range) } }
            else if let range = has("w") {
                let item = whole.substring(with: range)
                if sql ? tables.contains(item.lowercased()) : words.contains(item) && !markup || item.hasPrefix("@") { paint(word.color, range) }
                else if !sql, !data, !markup, item.first?.isUppercase == true { paint(type.color, range) }
                else if data, NSMaxRange(range) < whole.length, whole.character(at: NSMaxRange(range)) == 58 { paint(type.color, range) }
                else if ["true", "false", "null"].contains(item) { paint(word.color, range) }
            }
        }
        return text
    }
}

/// The box in front of a task.
@MainActor enum TaskMark {
    static func draw(_ done: Bool, font: UIFont, ink: UIColor) -> NSAttributedString {
        let side = (font.pointSize * 1.02).rounded(), mark = NSTextAttachment()
        mark.image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in MainActor.assumeIsolated {
            let box = UIBezierPath(roundedRect: CGRect(x: 1, y: 1, width: side - 2, height: side - 2), cornerRadius: side * 0.28)
            if done {
                TideTheme.controlAccent.color.setFill(); box.fill()
                let tick = UIBezierPath()
                tick.move(to: CGPoint(x: side * 0.28, y: side * 0.52)); tick.addLine(to: CGPoint(x: side * 0.44, y: side * 0.68)); tick.addLine(to: CGPoint(x: side * 0.73, y: side * 0.34))
                tick.lineWidth = max(1.6, side * 0.1); tick.lineCapStyle = .round; tick.lineJoinStyle = .round
                TideTheme.onAccent.setStroke(); tick.stroke()
            } else { TideTheme.secondary.color.setStroke(); box.lineWidth = 1.5; box.stroke() }
        } }
        mark.bounds = CGRect(x: 0, y: (font.capHeight - side) / 2, width: side, height: side)
        let text = NSMutableAttributedString(attachment: mark)
        text.addAttributes([.font: font, .formulaSource: done ? "[x]" : "[ ]"], range: NSRange(location: 0, length: 1))
        return text
    }
}

/// A part that opens when asked.
final class FoldCard: UIView, PlateCard {
    private static var open: Set<Int> = []
    private static func key(_ title: String, _ body: String) -> Int { var hash = Hasher(); hash.combine(title); hash.combine(body); return hash.finalize() }
    private static func words(_ body: String, _ font: UIFont, _ ink: UIColor, _ width: CGFloat) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.attributedText = MessageMarkdown.attributed(body, font: font.withSize(font.pointSize * 0.95), ink: ink, mathWidth: width)
        return view
    }
    private static func head(_ title: String, _ width: CGFloat) -> CGFloat {
        max(48, ceil(text(title).boundingRect(with: CGSize(width: width - 58, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin, context: nil).height) + 26)
    }
    private static func text(_ title: String) -> NSAttributedString {
        MessageMarkdown.attributed(title, font: .face(ofSize: 16, weight: .medium), ink: TideTheme.ink.color)
    }
    static func height(_ title: String, _ body: String, font: UIFont, ink: UIColor, _ width: CGFloat) -> CGFloat {
        let top = head(title, width) + 8
        guard open.contains(key(title, body)) else { return top }
        return top + ceil(words(body, font, ink, width - 32).sizeThatFits(CGSize(width: width - 32, height: .greatestFiniteMagnitude)).height) + 16
    }
    static func draw(_ title: String, _ body: String, font: UIFont, ink: UIColor, in box: CGRect) {
        PlateBox.fill(box.insetBy(dx: 0, dy: 4))
        text(title).draw(with: CGRect(x: 16, y: 17, width: box.width - 32, height: box.height), options: .usesLineFragmentOrigin, context: nil)
    }

    var resized: (() -> Void)?
    private let title: String, body: String, font: UIFont, ink: UIColor
    private let bar = UIControl(), name = UILabel(), arrow = UIImageView()
    private var inside: UITextView?
    private var isOpen: Bool { Self.open.contains(Self.key(title, body)) }

    init(_ title: String, _ body: String, font: UIFont, ink: UIColor) {
        (self.title, self.body, self.font, self.ink) = (title, body, font, ink)
        super.init(frame: .zero)
        backgroundColor = .clear
        contentMode = .redraw
        clipsToBounds = true
        name.attributedText = Self.text(title)
        name.numberOfLines = 0
        arrow.image = UIImage(icon: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        arrow.tintColor = TideTheme.secondary.color
        arrow.contentMode = .center
        for part in [name, arrow] { part.isUserInteractionEnabled = false; bar.addSubview(part) }
        addSubview(bar)
        bar.isAccessibilityElement = true
        bar.accessibilityLabel = title
        bar.accessibilityTraits = .button
        bar.accessibilityIdentifier = "markdown-fold"
        bar.addAction(UIAction { [weak self] _ in self?.flip() }, for: .touchUpInside)
        update()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func update() {
        bar.accessibilityValue = L10n.string(isOpen ? "chat.fold.open" : "chat.fold.closed", table: .chat)
        arrow.transform = isOpen ? CGAffineTransform(rotationAngle: .pi) : .identity
        if isOpen, inside == nil {
            let view = Self.words(body, font, ink, max(80, bounds.width - 32))
            insertSubview(view, belowSubview: bar)
            inside = view
        } else if !isOpen { inside?.removeFromSuperview(); inside = nil }
        setNeedsLayout()
    }
    private func flip() {
        let key = Self.key(title, body)
        if isOpen { Self.open.remove(key) } else { Self.open.insert(key) }
        TouchFeedback.shared.play(.detent)
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.28, delay: 0, options: .curveEaseOut) { self.update() }
        resized?()
    }
    override func draw(_ rect: CGRect) { PlateBox.fill(bounds.insetBy(dx: 0, dy: 4)) }
    override func layoutSubviews() {
        super.layoutSubviews()
        let head = Self.head(title, bounds.width), rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        bar.frame = CGRect(x: 0, y: 4, width: bounds.width, height: head)
        name.frame = CGRect(x: rtl ? 42 : 16, y: 0, width: max(0, bounds.width - 58), height: head)
        arrow.bounds.size = CGSize(width: 24, height: 24)
        arrow.center = CGPoint(x: rtl ? 26 : bounds.width - 26, y: head / 2)
        inside?.frame = CGRect(x: 16, y: head + 4, width: max(0, bounds.width - 32), height: max(0, bounds.height - head - 20))
    }
}
