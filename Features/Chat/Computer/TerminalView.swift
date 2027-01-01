import Combine
import CoreText
import UIKit

/// Shows a terminal, with the lines that went by above it. It draws letters itself, cell by cell, so columns stay columns.
final class TerminalView:UIScrollView,UIScrollViewDelegate {
    static let paper = UIColor(red:0.075,green:0.082,blue:0.098,alpha:1), ink = UIColor(red:0.875,green:0.89,blue:0.91,alpha:1)
    private let page = Page()
    private var watch:AnyCancellable?
    private(set) var terminal:ComputerTerminal?
    private var doors:[Door] = []
    /// Whether the program is told about the room that is there.
    var fits = false { didSet { if fits != oldValue { setNeedsLayout() } } }

    init() {
        super.init(frame:.zero)
        backgroundColor = Self.paper
        indicatorStyle = .white
        alwaysBounceVertical = false
        showsHorizontalScrollIndicator = false
        delegate = self
        addSubview(page)
        page.isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = [.staticText,.updatesFrequently]
    }
    required init?(coder:NSCoder) { fatalError() }
    override var accessibilityValue:String? { get { terminal?.grid.text(last:30) } set {} }

    func show(_ next:ComputerTerminal?) {
        guard next !== terminal else { return }
        terminal = next
        watch = next?.objectWillChange.receive(on:RunLoop.main).sink { [weak self] _ in self?.changed() }
        setNeedsLayout(); layoutIfNeeded(); changed(true)
    }
    private func changed(_ jump:Bool = false) {
        guard let terminal else { return }
        let low = jump || contentOffset.y >= contentSize.height - bounds.height - page.cell.height * 2
        page.grid = terminal.grid
        let used = fits || terminal.grid.apart ? terminal.grid.rows : max(1,(terminal.grid.screen.lastIndex { $0.contains { $0.letter != " " } } ?? 0) + 1, terminal.grid.y + 1)
        let height = CGFloat(terminal.grid.past.count + used) * page.cell.height + 16
        contentSize = CGSize(width:bounds.width,height:height)
        if low, !isTracking { contentOffset.y = max(0,height - bounds.height) }
        settle()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let terminal, bounds.width > 40, bounds.height > 20 else { return }
        if bounds.size != page.last {
            page.last = bounds.size
            if fits {
                page.set(12.5)
                terminal.resize(rows:Int((bounds.height - 16) / page.cell.height),columns:Int((bounds.width - 16) / page.cell.width))
            } else {
                // As large as its columns allow. Below seven points nobody can read, and the end of a line may go.
                let one = UIFont.code(ofSize:10).advance / 10
                page.set(max(7,min(13,(bounds.width - 16) / (CGFloat(terminal.grid.columns) * one))))
            }
            changed(true)
        }
        settle()
    }
    func scrollViewDidScroll(_ scrollView:UIScrollView) { settle() }
    /// The page only covers what can be seen. It moves along and draws what belongs there.
    private func settle() {
        page.frame = CGRect(origin:contentOffset,size:bounds.size)
        page.top = contentOffset.y
        page.setNeedsDisplay()
        offer()
    }
    /// Beside every address of a server on this Linux stands a button that shows its page.
    private func offer() {
        var found:[(URL,CGPoint)] = []
        if let terminal, ComputerAgent.shared.session(terminal.computer)?.link is LinuxLink {
            let grid = terminal.grid, past = grid.past.count, high = page.cell.height, first = max(0,Int((contentOffset.y - 8) / high)), end = min(past + grid.rows,first + Int(bounds.height / high) + 1)
            if first < end { for row in first..<end {
                let cells = row < past ? grid.past[row] : grid.screen[row - past]
                guard cells.contains(where:{ $0.letter == ":" }) else { continue }
                let text = String(cells.filter { !$0.tail }.map(\.letter))
                guard text.contains("http"), let (range,url) = WebLinks.inLine(text).last else { continue }
                found.removeAll { $0.0 == url }
                found.append((url,CGPoint(x:8 + CGFloat(text.distance(from:text.startIndex,to:range.upperBound) + 1) * page.cell.width,y:8 + (CGFloat(row) + 0.5) * high)))
            } }
        }
        let now = Array(found.suffix(5))
        while doors.count > now.count { doors.removeLast().removeFromSuperview() }
        while doors.count < now.count { let made = Door(); addSubview(made); doors.append(made) }
        for (door,(url,at)) in zip(doors,now) { door.show(url,terminal!.computer); let wide = door.wide; door.frame = CGRect(x:max(4,min(at.x,bounds.width - wide - 6)),y:at.y - 17,width:wide,height:34) }
    }
    private final class Door:UIButton {
        private var url:URL?, computer:UUID?
        private(set) var wide:CGFloat = 0
        init() {
            super.init(frame:.zero)
            var look = UIButton.Configuration.filled(); look.cornerStyle = .capsule; look.baseBackgroundColor = UIColor(white:0.26,alpha:1); look.baseForegroundColor = TerminalView.ink
            look.image = glyph("eye",withConfiguration:UIImage.SymbolConfiguration(pointSize:11,weight:.medium)); look.imagePadding = 5; look.contentInsets = .init(top:3,leading:10,bottom:3,trailing:12)
            look.attributedTitle = AttributedString(ComputerAgent.say("Preview"),attributes:.init([.font:UIFont.face(forTextStyle:.footnote)])); configuration = look
            wide = ceil(intrinsicContentSize.width); accessibilityIdentifier = "terminal.preview"
            addAction(UIAction { [weak self] _ in if let self, let url, let computer { TouchFeedback.shared.play(.confirm); PreviewDesk.shared.open(url,on:computer) } },for:.touchUpInside)
        }
        required init?(coder:NSCoder) { fatalError() }
        func show(_ url:URL,_ computer:UUID) { guard url != self.url || computer != self.computer else { return }; self.url = url; self.computer = computer; accessibilityLabel = ComputerAgent.say("Preview") + " " + url.absoluteString }
        /// As easy to press as anything else, however small the letters around it are.
        override func point(inside point:CGPoint,with event:UIEvent?) -> Bool { bounds.insetBy(dx:-5,dy:-5).contains(point) }
    }

    private final class Page:UIView {
        var grid = TerminalGrid(), top:CGFloat = 0, last = CGSize.zero
        private(set) var cell = CGSize(width:7,height:15)
        private var plain = UIFont.code(ofSize:12), heavy = UIFont.code(ofSize:12,weight:.bold)
        override init(frame:CGRect) { super.init(frame:frame); backgroundColor = TerminalView.paper; isOpaque = true; contentMode = .redraw }
        required init?(coder:NSCoder) { fatalError() }
        func set(_ size:CGFloat) {
            plain = .code(ofSize:size); heavy = .code(ofSize:size,weight:.bold)
            cell = CGSize(width:plain.advance,height:ceil(plain.lineHeight * 1.08))
        }
        private static func color(_ number:Int32,_ usual:UIColor) -> UIColor { TerminalGrid.rgb(number).map { UIColor(red:CGFloat($0.0) / 255,green:CGFloat($0.1) / 255,blue:CGFloat($0.2) / 255,alpha:1) } ?? usual }
        override func draw(_ rect:CGRect) {
            guard let context = UIGraphicsGetCurrentContext() else { return }
            context.setFillColor(TerminalView.paper.cgColor); context.fill(rect)
            let past = grid.past.count, first = max(0,Int((top - 8) / cell.height)), end = min(past + grid.rows,first + Int(bounds.height / cell.height) + 2)
            guard first < end else { return }
            for row in first..<end {
                let cells = row < past ? grid.past[row] : grid.screen[row - past], y = 8 + CGFloat(row) * cell.height - top
                var at = 0
                while at < cells.count {
                    let start = at, style = cells[at].style
                    var text = String(cells[at].letter), wide = cells[at].wide
                    at += 1
                    // Wide letters and pictures are placed one by one, everything else in runs of one style.
                    if wide { at = min(cells.count,at + 1) } else { while at < cells.count, cells[at].style == style, !cells[at].wide, cells[at].letter.isASCII, cells[at - 1].letter.isASCII { text.append(cells[at].letter); at += 1 } }
                    wide = false
                    paint(text,style,CGRect(x:8 + CGFloat(start) * cell.width,y:y,width:CGFloat(at - start) * cell.width,height:cell.height),context)
                }
                if row - past == grid.y, grid.shows, row >= past {
                    context.setFillColor(TerminalView.ink.withAlphaComponent(0.55).cgColor)
                    context.fill(CGRect(x:8 + CGFloat(grid.x) * cell.width,y:y,width:cell.width,height:cell.height))
                }
            }
        }
        private func paint(_ text:String,_ style:TerminalGrid.Style,_ area:CGRect,_ context:CGContext) {
            var ink = Self.color(style.bold && (0..<8).contains(style.ink) ? style.ink + 8 : style.ink,TerminalView.ink), paper = Self.color(style.paper,TerminalView.paper)
            if style.turned { swap(&ink,&paper) }
            if style.paper >= 0 || style.turned { context.setFillColor(paper.cgColor); context.fill(area) }
            guard !style.hidden, text.contains(where:{ $0 != " " }) || style.under else { return }
            if style.faint { ink = ink.withAlphaComponent(0.6) }
            var looks:[NSAttributedString.Key:Any] = [.font:style.bold ? heavy : plain,.foregroundColor:ink,.ligature:0]
            if style.under { looks[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if style.struck { looks[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if style.italic { looks[.obliqueness] = 0.18 }
            (text as NSString).draw(at:CGPoint(x:area.minX,y:area.minY),withAttributes:looks)
        }
    }
}
extension UIFont { /// The width of one letter of a font whose letters are all as wide.
    var advance:CGFloat { ("M" as NSString).size(withAttributes:[.font:self]).width }
}
