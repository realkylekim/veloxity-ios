import UIKit

/// Lives inside a reply and may change its own height.
@MainActor protocol PlateCard: UIView {
    var resized: (() -> Void)? { get set }
}

/// Everything in a reply that is more than words: tables, code, pictures, maps, charts and diagrams. A text view gets a
/// live view it can scroll and tap. A label, which can only draw, gets the same thing as an image.
final class MarkdownPlate: NSTextAttachment {
    private let block: MarkdownBlock
    private let font: UIFont
    private let ink: UIColor
    /// The size of the still picture. `bounds` stays empty, because an attachment with bounds of its own never gets its view.
    private var size = CGSize.zero

    @MainActor static func text(_ block: MarkdownBlock, font: UIFont, ink: UIColor, width: CGFloat) -> NSAttributedString {
        let plate = MarkdownPlate(block, font: font, ink: ink, width: width)
        let result = NSMutableAttributedString(attachment: plate)
        let source = switch block {
        case .table(let table): table.source
        case .rule: "---"
        case .pictures(let all): all.map { "![\($0.name)](\($0.url.absoluteString))" }.joined(separator: "\n")
        case .map(let spots): spots.map { "![\($0.name)](geo:\($0.latitude),\($0.longitude))" }.joined(separator: "\n")
        case .code(let name, let text): "```\(name)\n\(text)\n```"
        case .chart(let plan): (plan.title.isEmpty ? "" : plan.title + "\n") + plan.words
        case .diagram(let plan): "```mermaid\n\(plan.source)\n```"
        case .fold(let title, let body): title + "\n" + body
        }
        result.addAttributes([.font: font, .formulaSource: source], range: NSRange(location: 0, length: 1))
        return result
    }

    @MainActor private init(_ block: MarkdownBlock, font: UIFont, ink: UIColor, width: CGFloat) {
        self.block = block
        self.font = font
        self.ink = ink
        super.init(data: nil, ofType: nil)
        size = CGSize(width: width, height: height(width))
        switch block {
        case .table(let table): accessibilityLabel = table.rows.map { $0.map { String($0.characters) }.joined(separator: ", ") }.joined(separator: ". ")
        case .rule: isAccessibilityElement = false
        case .pictures(let all): accessibilityLabel = all.map(\.name).joined(separator: ", ")
        case .map(let spots): accessibilityLabel = L10n.string("chat.map.title", table: .chat) + ", " + spots.map(\.name).joined(separator: ", ")
        case .code(let name, let text): accessibilityLabel = name + "\n" + text
        case .chart(let plan): accessibilityLabel = plan.title + ". " + plan.words
        case .diagram(let plan): accessibilityLabel = plan.words
        case .fold(let title, _): accessibilityLabel = title
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// An attachment with a picture counts as a picture only, so the text view has to be told that this one is a view too.
    override var usesTextAttachmentView: Bool { true }

    /// The still picture for text that cannot hold a live view. It is made when it is needed, once for light and once for
    /// dark, so it follows the window it is shown in.
    private var still: UIImage?
    override var image: UIImage? {
        get {
            if let still { return still }
            return MainActor.assumeIsolated {
                still = Self.both { self.paint(self.size) }
                return still
            }
        }
        set { still = newValue }
    }
    /// One picture that has a light and a dark side.
    @MainActor static func both(_ draw: () -> UIImage) -> UIImage {
        let asset = UIImageAsset(), now = UITraitCollection.current
        for style in [UIUserInterfaceStyle.light, .dark] {
            now.modifyingTraits { $0.userInterfaceStyle = style; $0.displayScale = max(1, now.displayScale) }.performAsCurrent {
                asset.register(draw(), with: UITraitCollection(userInterfaceStyle: style))
            }
        }
        return asset.image(with: UITraitCollection(userInterfaceStyle: now.userInterfaceStyle == .dark ? .dark : .light))
    }
    @MainActor private func paint(_ size: CGSize) -> UIImage {
        let width = size.width
        return UIGraphicsImageRenderer(size: size).image { context in MainActor.assumeIsolated {
            switch block {
            case .table(let table): TablePlan(table, font: font, ink: ink, width: width, fits: true).draw(context.cgContext)
            case .rule: Self.rule(CGRect(origin: .zero, size: size))
            case .pictures(let all): PictureBoard.draw(all, font: font, ink: ink, in: CGRect(origin: .zero, size: size))
            case .map(let spots): PlateBox.draw("map", spots.map(\.name).joined(separator: ", "), L10n.string("chat.map.title", table: .chat), ink: ink, in: CGRect(origin: .zero, size: size))
            case .code(let name, let text): CodeSheet(name, text, font: font, ink: ink, width: width, wraps: true).draw(size)
            case .chart(let plan): ChartCard.draw(plan, size)
            case .diagram(let plan): DiagramSheet(plan, font: font).draw(in: CGRect(origin: .zero, size: size).insetBy(dx: 0, dy: 6), context.cgContext)
            case .fold(let title, let body): FoldCard.draw(title, body, font: font, ink: ink, in: CGRect(origin: .zero, size: size))
            }
        } }
    }

    @MainActor fileprivate static func rule(_ box: CGRect) {
        TideTheme.line.color.setFill()
        UIRectFill(CGRect(x: 0, y: (box.midY * 2).rounded() / 2, width: box.width, height: 1))
    }

    private var known: (width: CGFloat, height: CGFloat)?
    fileprivate func height(_ width: CGFloat) -> CGFloat {
        // A loaded picture and a folded part change their own height. Everything else is measured once for each width.
        switch block { case .pictures, .fold: return MainActor.assumeIsolated { measure(width) }; default: break }
        if let known, known.width == width { return known.height }
        let height = MainActor.assumeIsolated { measure(width) }
        known = (width, height)
        return height
    }
    @MainActor private func measure(_ width: CGFloat) -> CGFloat {
        switch block {
        case .table(let table): TablePlan(table, font: font, ink: ink, width: width, fits: false).size.height + 12
        case .rule: 25
        case .pictures(let all): PictureBoard.height(all, width)
        case .map: MapCard.height(width)
        case .code(let name, let text): CodeSheet(name, text, font: font, ink: ink, width: width, wraps: false).height
        case .chart(let plan): ChartCard.height(plan)
        case .diagram(let plan): DiagramCard.height(DiagramSheet(plan, font: font), width)
        case .fold(let title, let body): FoldCard.height(title, body, font: font, ink: ink, width)
        }
    }

    override func viewProvider(for parentView: UIView?, location: any NSTextLocation, textContainer: NSTextContainer?) -> NSTextAttachmentViewProvider? {
        let provider = Provider(textAttachment: self, parentView: parentView, textLayoutManager: textContainer?.textLayoutManager, location: location)
        provider.tracksTextAttachmentViewBounds = true
        return provider
    }

    private final class Provider: NSTextAttachmentViewProvider {
        override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation, textContainer: NSTextContainer?,
                                       proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
            let width = max(1, min(proposedLineFragment.width, textContainer?.size.width ?? .greatestFiniteMagnitude))
            return CGRect(x: 0, y: 0, width: width, height: (textAttachment as? MarkdownPlate)?.height(width) ?? 0)
        }
        /// Asks the text and the list around it for room when a card grows.
        @MainActor private func join(_ card: some PlateCard) -> UIView {
            card.resized = { [weak self, weak card] in
                guard let self, let manager = textLayoutManager else { return }
                manager.invalidateLayout(for: NSTextRange(location: location))
                var parent = card?.superview
                while let node = parent {
                    if let text = node as? UITextView { text.invalidateIntrinsicContentSize(); text.setNeedsLayout() }
                    if let outer = node as? any PlateCard { outer.resized?(); break }
                    if let table = node as? UITableView { table.performBatchUpdates(nil); break }
                    parent = node.superview
                }
            }
            return card
        }
        override func loadView() {
            guard let plate = textAttachment as? MarkdownPlate else { return super.loadView() }
            MainActor.assumeIsolated { switch plate.block {
            case .table(let table): view = TableScroll(table, font: plate.font, ink: plate.ink)
            case .rule: view = RuleView()
            case .pictures(let all): view = join(PictureBoard(all, font: plate.font, ink: plate.ink))
            case .map(let spots): view = MapCard(spots)
            case .code(let name, let text): view = CodeCard(name, text, font: plate.font, ink: plate.ink)
            case .chart(let plan): view = ChartCard(plan)
            case .diagram(let plan): view = DiagramCard(plan, font: plate.font)
            case .fold(let title, let body): view = join(FoldCard(title, body, font: plate.font, ink: plate.ink))
            } }
        }
    }
}

private final class RuleView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: RuleView, _) in view.setNeedsDisplay() }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ rect: CGRect) { MarkdownPlate.rule(bounds) }
}

/// Column widths and row heights, worked out once and then drawn.
@MainActor private struct TablePlan {
    private static let side: CGFloat = 13, top: CGFloat = 10
    let size: CGSize
    private let cells: [[NSAttributedString]]
    private let columns: [CGFloat]
    private let rows: [CGFloat]
    let links: [[URL?]]

    /// `fits` wraps the words until everything is on screen. Otherwise a wide table keeps readable columns and scrolls.
    init(_ table: MarkdownBlock.Table, font: UIFont, ink: UIColor, width: CGFloat, fits: Bool) {
        let count = table.edges.count
        let small = font.withSize((font.pointSize * 0.9).rounded())
        let strong = UIFont.face(ofSize: small.pointSize * 0.94, weight: .semibold)
        let cells = table.rows.enumerated().map { index, row in
            row.enumerated().map { column, cell in
                let text = NSMutableAttributedString(attributedString: MessageMarkdown.attributed("", font: index == 0 ? strong : small,
                    ink: ink, cacheable: false, prepared: cell, mathWidth: 180))
                let style = NSMutableParagraphStyle()
                style.alignment = switch table.edges[column] { case .leading: .natural; case .center: .center; case .trailing: .right }
                style.lineSpacing = 1
                text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
                return text
            }
        }
        self.cells = cells
        links = table.rows.map { $0.map { cell in cell.runs.lazy.compactMap(\.link).first } }
        let room = CGFloat.greatestFiniteMagnitude
        var widths = (0..<count).map { column in
            cells.map { ceil($0[column].boundingRect(with: CGSize(width: room, height: room), options: [.usesLineFragmentOrigin], context: nil).width) }
                .max().map { max(24, $0) + 1 + Self.side * 2 } ?? 60
        }
        let natural = widths.reduce(0, +)
        if natural > width {
            let cap = fits ? width : max(150, width * 0.58)
            widths = widths.map { min($0, cap) }
            let now = widths.reduce(0, +)
            if now > width, fits || now < width * 1.12 {
                // Only the wide columns give up room.
                let even = width / CGFloat(max(1, count))
                let spare = widths.map { max(0, $0 - even) }.reduce(0, +)
                if spare > 0 { widths = widths.map { $0 - max(0, $0 - even) / spare * (now - width) } }
            }
        }
        let total = widths.reduce(0, +)
        if total < width { widths = widths.map { $0 * width / total } }
        columns = widths
        rows = cells.map { row in
            row.enumerated().map { column, cell in
                ceil(cell.boundingRect(with: CGSize(width: max(1, widths[column] - Self.side * 2), height: room), options: [.usesLineFragmentOrigin], context: nil).height)
            }.max().map { max($0, ceil(small.lineHeight)) + Self.top * 2 } ?? 0
        }
        size = CGSize(width: columns.reduce(0, +), height: rows.reduce(0, +))
    }

    func draw(_ context: CGContext) {
        let line = 1 / max(1, UITraitCollection.current.displayScale)
        let box = CGRect(origin: .zero, size: size).insetBy(dx: line / 2, dy: line / 2)
        let frame = UIBezierPath(roundedRect: box, cornerRadius: 14)
        context.saveGState()
        frame.addClip()
        var y: CGFloat = 0
        for (index, row) in cells.enumerated() {
            if index == 0 {
                TideTheme.ink.color.withAlphaComponent(0.055).setFill()
                UIRectFill(CGRect(x: 0, y: 0, width: size.width, height: rows[0]))
            } else {
                TideTheme.line.color.setFill()
                UIRectFill(CGRect(x: 0, y: y, width: size.width, height: line))
            }
            var x: CGFloat = 0
            for (column, cell) in row.enumerated() {
                let area = CGRect(x: x, y: y, width: columns[column], height: rows[index]).insetBy(dx: Self.side, dy: Self.top)
                cell.draw(with: area.insetBy(dx: -0.5, dy: 0), options: [.usesLineFragmentOrigin], context: nil)
                x += columns[column]
            }
            y += rows[index]
        }
        context.restoreGState()
        TideTheme.line.color.setStroke()
        frame.lineWidth = line
        frame.stroke()
    }

    func link(at point: CGPoint) -> URL? {
        var y: CGFloat = 0
        for (row, height) in rows.enumerated() {
            defer { y += height }
            guard (y..<y + height).contains(point.y) else { continue }
            var x: CGFloat = 0
            for (column, width) in columns.enumerated() {
                defer { x += width }
                if (x..<x + width).contains(point.x) { return links[row][column] }
            }
        }
        return nil
    }
}

private final class TableScroll: UIScrollView {
    private final class Sheet: UIView {
        var plan: TablePlan? { didSet { setNeedsDisplay() } }
        override func draw(_ rect: CGRect) {
            if let context = UIGraphicsGetCurrentContext() { plan?.draw(context) }
        }
    }
    private let sheet = Sheet()
    private let table: MarkdownBlock.Table
    private let font: UIFont
    private let ink: UIColor
    private var measured: CGFloat = 0

    init(_ table: MarkdownBlock.Table, font: UIFont, ink: UIColor) {
        self.table = table
        self.font = font
        self.ink = ink
        super.init(frame: .zero)
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        alwaysBounceVertical = false
        backgroundColor = .clear
        sheet.backgroundColor = .clear
        sheet.isOpaque = false
        addSubview(sheet)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
        sheet.isAccessibilityElement = true
        sheet.accessibilityIdentifier = "markdown-table"
        sheet.accessibilityLabel = table.rows.map { $0.map { String($0.characters) }.joined(separator: ", ") }.joined(separator: ". ")
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: TableScroll, _) in view.sheet.setNeedsDisplay() }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.width != measured else { return }
        measured = bounds.width
        let plan = TablePlan(table, font: font, ink: ink, width: bounds.width, fits: false)
        sheet.frame = CGRect(origin: CGPoint(x: 0, y: 6), size: plan.size)
        sheet.plan = plan
        contentSize = CGSize(width: plan.size.width, height: 1)
        isScrollEnabled = plan.size.width > bounds.width + 1
    }

    @objc private func tap(_ gesture: UITapGestureRecognizer) {
        if let link = sheet.plan?.link(at: gesture.location(in: sheet)) { UIApplication.shared.open(link) }
    }
}
