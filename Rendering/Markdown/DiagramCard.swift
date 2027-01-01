import UIKit

/// Where every box and line of a diagram goes. Worked out once, then drawn at any size.
@MainActor struct DiagramSheet {
    private struct Box { var frame: CGRect, text: NSAttributedString, shape: DiagramPlan.Shape }
    private struct Line { var path: UIBezierPath, dashed: Bool, thick: Bool, tips: [(CGPoint, CGVector)], text: NSAttributedString?, spot: CGPoint }
    private(set) var size = CGSize.zero
    private var boxes: [Box] = [], lines: [Line] = [], notes: [Box] = [], rails: [(CGPoint, CGPoint)] = [], bands: [(CGRect, NSAttributedString)] = []
    private static let edge: CGFloat = 16

    private static func write(_ text: String, _ size: CGFloat, _ weight: UIFont.Weight, _ ink: UIColor, center: Bool = true) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = center ? .center : .left
        style.lineSpacing = 1
        return NSAttributedString(string: text, attributes: [.font: Typeface.variant(.face(ofSize: size, weight: weight), script: .of(text)), .foregroundColor: ink, .paragraphStyle: style])
    }
    private static func measure(_ text: NSAttributedString, _ width: CGFloat = 170) -> CGSize {
        let box = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], context: nil)
        return CGSize(width: ceil(box.width), height: ceil(box.height))
    }

    init(_ plan: DiagramPlan, font: UIFont) {
        let point = (font.pointSize * 0.86).rounded()
        switch plan.body {
        case .graph(let nodes, let edges, let across, let reversed): graph(nodes, edges, across, reversed, point)
        case .sequence(let people, let steps): sequence(people, steps, point)
        }
    }

    // MARK: Boxes and arrows

    private mutating func graph(_ nodes: [DiagramPlan.Node], _ edges: [DiagramPlan.Edge], _ across: Bool, _ reversed: Bool, _ point: CGFloat) {
        struct Seat { var node: Int?, size: CGSize, rank = 0, at: CGFloat = 0 }
        let ids = Dictionary(nodes.enumerated().map { ($1.id, $0) }) { a, _ in a }
        let words = nodes.map { node -> NSAttributedString in
            let text = NSMutableAttributedString()
            if !node.group.isEmpty, node.shape != .dot { text.append(Self.write(node.group + "\n", point * 0.78, .regular, TideTheme.secondary.color)) }
            if node.shape == .record {
                let rows = node.text.components(separatedBy: "\n")
                text.append(Self.write(rows[0], point, .semibold, TideTheme.ink.color))
                if rows.count > 1 { text.append(Self.write("\n" + rows.dropFirst().joined(separator: "\n"), point * 0.9, .regular, TideTheme.reply.color)) }
            } else { text.append(Self.write(node.text, point, .medium, TideTheme.ink.color)) }
            return text
        }
        var seats = nodes.enumerated().map { index, node -> Seat in
            if node.shape == .dot { return Seat(node: index, size: CGSize(width: 16, height: 16)) }
            var size = Self.measure(words[index])
            switch node.shape {
            case .diamond: size = CGSize(width: size.width * 1.5 + 30, height: size.height * 1.6 + 26)
            case .circle: let side = max(size.width, size.height) + 28; size = CGSize(width: side, height: side)
            case .hexagon: size = CGSize(width: size.width + 48, height: size.height + 22)
            case .cylinder: size = CGSize(width: size.width + 28, height: size.height + 34)
            default: size = CGSize(width: size.width + 28, height: size.height + 22)
            }
            return Seat(node: index, size: size)
        }
        // A loop is drawn against the flow, so it does not count for the order.
        let links = edges.compactMap { edge in ids[edge.from].flatMap { a in ids[edge.to].map { (a, $0, edge) } } }
        var next = Array(repeating: [Int](), count: nodes.count), state = Array(repeating: 0, count: nodes.count), back = Set<Int>()
        for (index, link) in links.enumerated() { next[link.0].append(index) }
        func walk(_ node: Int) {
            state[node] = 1
            for index in next[node] { let to = links[index].1; if state[to] == 1 { back.insert(index) } else if state[to] == 0 { walk(to) } }
            state[node] = 2
        }
        for node in nodes.indices where state[node] == 0 { walk(node) }
        for _ in nodes.indices {
            var moved = false
            for (index, link) in links.enumerated() where !back.contains(index) && seats[link.1].rank < seats[link.0].rank + 1 { seats[link.1].rank = seats[link.0].rank + 1; moved = true }
            if !moved { break }
        }
        // A long line keeps a lane through every rank it passes.
        var chains: [[Int]] = [], joints: [(Int, Int)] = []
        for (index, link) in links.enumerated() {
            let (a, b) = back.contains(index) ? (link.1, link.0) : (link.0, link.1)
            var chain = [a]
            if seats[b].rank > seats[a].rank + 1 { for rank in (seats[a].rank + 1)..<seats[b].rank { seats.append(Seat(node: nil, size: CGSize(width: 14, height: 14), rank: rank)); chain.append(seats.count - 1) } }
            chain.append(b)
            if a != b { joints += zip(chain, chain.dropFirst()).map { ($0, $1) } }
            chains.append(back.contains(index) ? chain.reversed() : chain)
        }
        let ranks = (seats.map(\.rank).max() ?? 0) + 1
        var rows = (0..<ranks).map { rank in seats.indices.filter { seats[$0].rank == rank } }
        var up = Array(repeating: [Int](), count: seats.count), down = up
        for (a, b) in joints { down[a].append(b); up[b].append(a) }
        for pass in 0..<6 {
            for rank in pass % 2 == 0 ? Array(0..<ranks) : Array((0..<ranks).reversed()) {
                let near = pass % 2 == 0 ? up : down
                var place: [Int: Double] = [:]
                for row in rows { for (at, seat) in row.enumerated() { place[seat] = Double(at) } }
                let weight = Dictionary(uniqueKeysWithValues: rows[rank].map { seat in (seat, near[seat].isEmpty ? place[seat]! : near[seat].map { place[$0]! }.reduce(0, +) / Double(near[seat].count)) })
                rows[rank] = rows[rank].enumerated().sorted { (weight[$0.element]!, $0.offset) < (weight[$1.element]!, $1.offset) }.map(\.element)
            }
        }
        func breadth(_ seat: Int) -> CGFloat { across ? seats[seat].size.height : seats[seat].size.width }
        let gap: CGFloat = across ? 16 : 22
        for row in rows { var at: CGFloat = 0; for seat in row { seats[seat].at = at + breadth(seat) / 2; at += breadth(seat) + gap } }
        for pass in 0..<12 {
            for row in pass % 2 == 0 ? rows : rows.reversed() {
                let near = pass % 2 == 0 ? up : down
                for seat in row where !near[seat].isEmpty { seats[seat].at = near[seat].map { seats[$0].at }.reduce(0, +) / CGFloat(near[seat].count) }
                // Push apart, then centre what was pushed.
                let wanted = row.map { seats[$0].at }
                for (a, b) in zip(row, row.dropFirst()) { seats[b].at = max(seats[b].at, seats[a].at + (breadth(a) + breadth(b)) / 2 + gap) }
                let drift = zip(row, wanted).map { seats[$0].at - $1 }.reduce(0, +) / CGFloat(max(1, row.count))
                for seat in row { seats[seat].at -= drift }
            }
        }
        let low = seats.indices.map { seats[$0].at - breadth($0) / 2 }.min() ?? 0
        for seat in seats.indices { seats[seat].at += Self.edge - low }
        var starts: [CGFloat] = [], depths: [CGFloat] = [], main = Self.edge
        for (rank, row) in rows.enumerated() {
            let deep = row.map { across ? seats[$0].size.width : seats[$0].size.height }.max() ?? 0
            starts.append(main); depths.append(deep)
            let labels = links.filter { !$0.2.text.isEmpty && min(seats[$0.0].rank, seats[$0.1].rank) == rank }.map { Self.measure(Self.write($0.2.text, point * 0.86, .regular, .label), 120) }
            main += deep + (labels.isEmpty ? 36 : 36 + (across ? labels.map(\.width).max()! : labels.map(\.height).max()!))
        }
        let long = (starts.last ?? 0) + (depths.last ?? 0) + Self.edge, wide = (seats.indices.map { seats[$0].at + breadth($0) / 2 }.max() ?? 0) + Self.edge
        size = across ? CGSize(width: long, height: wide) : CGSize(width: wide, height: long)
        func centre(_ seat: Int) -> CGPoint {
            var along = starts[seats[seat].rank] + depths[seats[seat].rank] / 2
            if reversed { along = long - along }
            return across ? CGPoint(x: along, y: seats[seat].at) : CGPoint(x: seats[seat].at, y: along)
        }
        func frame(_ seat: Int) -> CGRect { let c = centre(seat), s = seats[seat].size; return CGRect(x: c.x - s.width / 2, y: c.y - s.height / 2, width: s.width, height: s.height) }
        for (seat, item) in seats.enumerated() { if let node = item.node { boxes.append(Box(frame: frame(seat), text: words[node], shape: nodes[node].shape)) } }
        for (link, chain) in zip(links, chains) {
            let path = UIBezierPath(), label = link.2.text.isEmpty ? nil : Self.write(link.2.text, point * 0.86, .regular, TideTheme.reply.color)
            if link.0 == link.1 {
                let box = frame(link.0), top = CGPoint(x: box.maxX, y: box.midY - 8), end = CGPoint(x: box.maxX, y: box.midY + 8)
                path.move(to: top); path.addCurve(to: end, controlPoint1: CGPoint(x: box.maxX + 30, y: box.midY - 24), controlPoint2: CGPoint(x: box.maxX + 30, y: box.midY + 24))
                size.width = max(size.width, box.maxX + 34)
                lines.append(Line(path: path, dashed: link.2.dashed, thick: link.2.thick, tips: [(end, CGVector(dx: -1, dy: 0))], text: label, spot: CGPoint(x: box.maxX + 24, y: box.midY)))
                continue
            }
            // Which way the line runs on screen.
            let forward: CGFloat = (seats[link.1].rank >= seats[link.0].rank) == !reversed ? 1 : -1
            func port(_ seat: Int, _ side: CGFloat) -> CGPoint {
                let box = frame(seat)
                if seats[seat].node == nil { return centre(seat) }
                return across ? CGPoint(x: side > 0 ? box.maxX : box.minX, y: box.midY) : CGPoint(x: box.midX, y: side > 0 ? box.maxY : box.minY)
            }
            var points = chain.enumerated().map { index, seat in index == 0 ? port(seat, forward) : index == chain.count - 1 ? port(seat, -forward) : centre(seat) }
            let way = across ? CGVector(dx: forward, dy: 0) : CGVector(dx: 0, dy: forward), first = points[0], last = points[points.count - 1]
            // The line stops where the arrow begins.
            if link.2.end { points[points.count - 1] = CGPoint(x: last.x - way.dx * 7, y: last.y - way.dy * 7) }
            if link.2.start { points[0] = CGPoint(x: first.x + way.dx * 7, y: first.y + way.dy * 7) }
            path.move(to: points[0])
            for (a, b) in zip(points, points.dropFirst()) {
                let half = across ? abs(b.x - a.x) / 2 : abs(b.y - a.y) / 2
                path.addCurve(to: b, controlPoint1: CGPoint(x: a.x + way.dx * half, y: a.y + way.dy * half), controlPoint2: CGPoint(x: b.x - way.dx * half, y: b.y - way.dy * half))
            }
            // Beside the first box, so labels of one question sit near their own answers.
            let a = points[0], b = points[1], t: CGFloat = 0.5
            lines.append(Line(path: path, dashed: link.2.dashed, thick: link.2.thick, tips: (link.2.end ? [(last, way)] : []) + (link.2.start ? [(first, CGVector(dx: -way.dx, dy: -way.dy))] : []), text: label, spot: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)))
        }
        for line in lines { if let text = line.text { size.width = max(size.width, line.spot.x + Self.measure(text, 120).width / 2 + Self.edge) } }
    }

    // MARK: Who says what to whom

    private mutating func sequence(_ people: [DiagramPlan.Node], _ steps: [DiagramPlan.Step], _ point: CGFloat) {
        let names = people.map { Self.write($0.text, point, .semibold, TideTheme.ink.color) }, sizes = names.map { Self.measure($0, 130) }
        let at = Dictionary(people.enumerated().map { ($1.id, $0) }) { a, _ in a }
        var gaps = zip(sizes, sizes.dropFirst()).map { max(96, ($0.width + $1.width) / 2 + 52) }
        for case .message(let a, let b, let text, _) in steps {
            guard let i = at[a], let j = at[b], i != j else { continue }
            let need = min(220, Self.measure(Self.write(text, point * 0.9, .regular, .label), 200).width + 26), span = min(i, j)..<max(i, j), have = gaps[span].reduce(0, +)
            if need > have { for k in span { gaps[k] += (need - have) / CGFloat(span.count) } }
        }
        var xs = [Self.edge + (sizes.first?.width ?? 0) / 2 + 14]
        for gap in gaps { xs.append(xs.last! + gap) }
        let head = (sizes.map(\.height).max() ?? 0) + 20
        for (index, x) in xs.enumerated() { boxes.append(Box(frame: CGRect(x: x - sizes[index].width / 2 - 14, y: Self.edge, width: sizes[index].width + 28, height: head), text: names[index], shape: .box)) }
        var y = Self.edge + head + 14, right = xs.last! + (sizes.last?.width ?? 0) / 2 + 14, open: [(CGFloat, NSAttributedString)] = []
        for step in steps {
            switch step {
            case .message(let a, let b, let text, let dashed):
                guard let i = at[a], let j = at[b] else { continue }
                let label = Self.write(text, point * 0.9, .regular, TideTheme.ink.color), box = Self.measure(label, max(60, abs(xs[i] - xs[j]) - 12))
                let path = UIBezierPath()
                if i == j {
                    let words = Self.measure(label, 150)
                    y += 12
                    path.move(to: CGPoint(x: xs[i], y: y)); path.addLine(to: CGPoint(x: xs[i] + 26, y: y)); path.addLine(to: CGPoint(x: xs[i] + 26, y: y + 22)); path.addLine(to: CGPoint(x: xs[i] + 7, y: y + 22))
                    lines.append(Line(path: path, dashed: dashed, thick: false, tips: [(CGPoint(x: xs[i], y: y + 22), CGVector(dx: -1, dy: 0))], text: label, spot: CGPoint(x: xs[i] + 34 + words.width / 2, y: y + 11)))
                    right = max(right, xs[i] + 40 + words.width)
                    y += max(34, words.height)
                } else {
                    y += box.height + 14
                    let way: CGFloat = j > i ? 1 : -1
                    path.move(to: CGPoint(x: xs[i], y: y)); path.addLine(to: CGPoint(x: xs[j] - way * 7, y: y))
                    lines.append(Line(path: path, dashed: dashed, thick: false, tips: [(CGPoint(x: xs[j], y: y), CGVector(dx: way, dy: 0))], text: label, spot: CGPoint(x: (xs[i] + xs[j]) / 2, y: y - box.height / 2 - 4)))
                    y += 8
                }
            case .note(let id, let text):
                guard let i = at[id] else { continue }
                let label = Self.write(text, point * 0.9, .regular, TideTheme.ink.color), box = Self.measure(label, 160)
                y += 12
                let left = max(Self.edge, xs[i] - box.width / 2 - 10)
                notes.append(Box(frame: CGRect(x: left, y: y, width: box.width + 20, height: box.height + 14), text: label, shape: .round))
                right = max(right, left + box.width + 20)
                y += box.height + 20
            case .part(let text):
                y += 14
                let label = Self.write(text, point * 0.84, .medium, TideTheme.secondary.color, center: false)
                open.append((y, label))
                y += Self.measure(label, 400).height + 6
            case .close:
                if let last = open.popLast() { y += 10; bands.append((CGRect(x: Self.edge / 2, y: last.0, width: 0, height: y - last.0), last.1)) }
            }
        }
        for last in open { bands.append((CGRect(x: Self.edge / 2, y: last.0, width: 0, height: y - last.0), last.1)) }
        y += 14
        size = CGSize(width: right + Self.edge, height: y + 6)
        bands = bands.map { (CGRect(x: $0.0.minX, y: $0.0.minY, width: size.width - Self.edge, height: $0.0.height), $0.1) }
        rails = xs.map { (CGPoint(x: $0, y: Self.edge + head), CGPoint(x: $0, y: y)) }
    }

    // MARK: Drawing

    func draw(in box: CGRect, _ context: CGContext) {
        let scale = min(box.width / max(1, size.width), box.height / max(1, size.height), 1)
        context.saveGState()
        context.translateBy(x: box.minX + max(0, (box.width - size.width * scale) / 2), y: box.minY)
        context.scaleBy(x: scale, y: scale)
        TideTheme.line.color.setStroke()
        for (rect, _) in bands { let frame = UIBezierPath(roundedRect: rect, cornerRadius: 12); TideTheme.ink.color.withAlphaComponent(0.03).setFill(); frame.fill(); frame.stroke() }
        for (a, b) in rails { let path = UIBezierPath(); path.move(to: a); path.addLine(to: b); path.setLineDash([3, 4], count: 2, phase: 0); TideTheme.tertiary.color.setStroke(); path.stroke() }
        for (rect, text) in bands { text.draw(at: CGPoint(x: rect.minX + 12, y: rect.minY + 6)) }
        let stroke = TideTheme.secondary.color
        for line in lines {
            stroke.setStroke(); stroke.setFill()
            line.path.lineWidth = line.thick ? 2.6 : 1.4
            line.path.lineJoinStyle = .round
            if line.dashed { line.path.setLineDash([5, 4], count: 2, phase: 0) }
            line.path.stroke()
            for (point, way) in line.tips {
                let tip = UIBezierPath(), side = CGVector(dx: -way.dy, dy: way.dx)
                tip.move(to: point)
                tip.addLine(to: CGPoint(x: point.x - way.dx * 9 + side.dx * 4.5, y: point.y - way.dy * 9 + side.dy * 4.5))
                tip.addLine(to: CGPoint(x: point.x - way.dx * 9 - side.dx * 4.5, y: point.y - way.dy * 9 - side.dy * 4.5))
                tip.close(); tip.fill()
            }
        }
        for item in boxes {
            let path = Self.outline(item)
            if item.shape == .dot { TideTheme.ink.color.setFill(); path.fill(); continue }
            TideTheme.button.color.setFill(); path.fill()
            TideTheme.tertiary.color.setStroke(); path.lineWidth = 1; path.stroke()
            put(item.text, item.frame.offsetBy(dx: 0, dy: item.shape == .cylinder ? 5 : 0))
        }
        for item in notes { TideTheme.bubbleFill.setFill(); UIBezierPath(roundedRect: item.frame, cornerRadius: 10).fill(); put(item.text, item.frame) }
        for line in lines { if let text = line.text {
            let words = Self.measure(text, 200), rect = CGRect(x: line.spot.x - words.width / 2, y: line.spot.y - words.height / 2, width: words.width, height: words.height)
            if rails.isEmpty { TideTheme.paper.color.setFill(); UIBezierPath(roundedRect: rect.insetBy(dx: -5, dy: -2), cornerRadius: 6).fill() }
            text.draw(with: rect.insetBy(dx: -1, dy: 0), options: .usesLineFragmentOrigin, context: nil)
        } }
        context.restoreGState()
    }
    private func put(_ text: NSAttributedString, _ frame: CGRect) {
        let words = Self.measure(text)
        text.draw(with: CGRect(x: frame.midX - words.width / 2 - 1, y: frame.midY - words.height / 2, width: words.width + 2, height: words.height), options: .usesLineFragmentOrigin, context: nil)
    }
    private static func outline(_ item: Box) -> UIBezierPath {
        let r = item.frame, path = UIBezierPath()
        switch item.shape {
        case .box, .record: return UIBezierPath(roundedRect: r, cornerRadius: 8)
        case .round: return UIBezierPath(roundedRect: r, cornerRadius: 14)
        case .pill: return UIBezierPath(roundedRect: r, cornerRadius: r.height / 2)
        case .circle, .dot: return UIBezierPath(ovalIn: r)
        case .diamond:
            for (index, p) in [CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)].enumerated() { index == 0 ? path.move(to: p) : path.addLine(to: p) }
        case .hexagon:
            for (index, p) in [CGPoint(x: r.minX + 14, y: r.minY), CGPoint(x: r.maxX - 14, y: r.minY), CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.maxX - 14, y: r.maxY), CGPoint(x: r.minX + 14, y: r.maxY), CGPoint(x: r.minX, y: r.midY)].enumerated() { index == 0 ? path.move(to: p) : path.addLine(to: p) }
        case .cylinder:
            let h: CGFloat = 6
            path.append(UIBezierPath(ovalIn: CGRect(x: r.minX, y: r.minY, width: r.width, height: h * 2)))
            path.move(to: CGPoint(x: r.minX, y: r.minY + h)); path.addLine(to: CGPoint(x: r.minX, y: r.maxY - h))
            path.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY - h), controlPoint: CGPoint(x: r.midX, y: r.maxY + h))
            path.addLine(to: CGPoint(x: r.maxX, y: r.minY + h))
            return path
        }
        path.close()
        return path
    }
}

/// A diagram in a reply. Wide ones shrink a little, then scroll. A tap opens it full screen.
final class DiagramCard: UIView {
    private static func scale(_ sheet: DiagramSheet, _ width: CGFloat) -> CGFloat { min(1, max(0.72, width / max(1, sheet.size.width))) }
    static func height(_ sheet: DiagramSheet, _ width: CGFloat) -> CGFloat { ceil(sheet.size.height * scale(sheet, width)) + 12 }

    fileprivate final class Paper: UIView {
        let sheet: DiagramSheet
        init(_ sheet: DiagramSheet) {
            self.sheet = sheet
            super.init(frame: .zero)
            isOpaque = false
            backgroundColor = .clear
            contentMode = .redraw
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Paper, _) in view.setNeedsDisplay() }
        }
        required init?(coder: NSCoder) { fatalError() }
        override func draw(_ rect: CGRect) { if let context = UIGraphicsGetCurrentContext() { sheet.draw(in: bounds, context) } }
    }
    private let scroll = UIScrollView(), paper: Paper, plan: DiagramPlan
    init(_ plan: DiagramPlan, font: UIFont) {
        self.plan = plan
        paper = Paper(DiagramSheet(plan, font: font))
        super.init(frame: .zero)
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.035)
        scroll.layer.cornerRadius = 16
        scroll.layer.cornerCurve = .continuous
        scroll.addSubview(paper)
        addSubview(scroll)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(open)))
        isAccessibilityElement = true
        accessibilityTraits = [.image, .button]
        accessibilityIdentifier = "markdown-diagram"
        accessibilityLabel = plan.words
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds.insetBy(dx: 0, dy: 6)
        let scale = Self.scale(paper.sheet, bounds.width), size = CGSize(width: max(bounds.width, paper.sheet.size.width * scale), height: scroll.bounds.height)
        paper.frame = CGRect(origin: .zero, size: size)
        scroll.contentSize = CGSize(width: size.width, height: 1)
        scroll.isScrollEnabled = size.width > bounds.width + 1
    }
    @objc private func open() {
        guard var top = window?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        TouchFeedback.shared.play(.expand)
        let room = DiagramRoom(paper.sheet, plan.words)
        if !UIAccessibility.isReduceMotionEnabled { room.preferredTransition = .zoom { [weak self] _ in self } }
        top.present(room, animated: true)
    }
}

final class DiagramRoom: UIViewController, UIScrollViewDelegate {
    private let scroll = UIScrollView(), paper: DiagramCard.Paper
    private var room = CGSize.zero
    init(_ sheet: DiagramSheet, _ words: String) {
        paper = DiagramCard.Paper(sheet)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        paper.isAccessibilityElement = true
        paper.accessibilityLabel = words
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TideTheme.paper.color
        // Drawn at twice the detail, so it stays sharp close up.
        paper.contentScaleFactor = view.traitCollection.displayScale * 2
        paper.frame = CGRect(origin: .zero, size: paper.sheet.size)
        scroll.delegate = self
        scroll.addSubview(paper)
        scroll.contentSize = paper.sheet.size
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        view.install(scroll)
        scroll.pinEdges(to: view)
        let close = GlyphButton("xmark", "Close", circle: true) { [weak self] in self?.dismiss(animated: true) }
        view.install(close)
        NSLayoutConstraint.activate([close.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16), close.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8)])
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard room != view.bounds.size else { return }
        room = view.bounds.size
        let fit = min((room.width - 24) / paper.sheet.size.width, (room.height - 180) / paper.sheet.size.height)
        scroll.minimumZoomScale = min(1, fit)
        scroll.maximumZoomScale = 4
        scroll.zoomScale = min(1.6, fit)
        scrollViewDidZoom(scroll)
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { paper }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let x = max(12, (scroll.bounds.width - scroll.contentSize.width) / 2), y = max(12, (scroll.bounds.height - scroll.contentSize.height) / 2)
        scroll.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }
}
