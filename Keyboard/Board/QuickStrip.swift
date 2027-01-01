import UIKit

/// The tools that fit what is there now, side by side. They slide under the finger and fade out at both ends.
final class QuickStrip:UIView {
    var onPick:((QuickTool)->Void)?
    private let scroll = UIScrollView(), fade = CAGradientLayer()
    private var cells:[QuickCell] = []
    private(set) var tools:[QuickTool] = []

    override init(frame:CGRect) {
        super.init(frame:frame)
        scroll.showsHorizontalScrollIndicator = false
        scroll.delaysContentTouches = false
        if #available(iOS 26,*) { for edge in [scroll.topEdgeEffect,scroll.bottomEdgeEffect,scroll.leftEdgeEffect,scroll.rightEdgeEffect] { edge.isHidden = true } }
        scroll.delegate = self
        addSubview(scroll)
        fade.startPoint = CGPoint(x:0,y:0.5)
        fade.endPoint = CGPoint(x:1,y:0.5)
        layer.mask = fade
        accessibilityIdentifier = "bar.tools"
    }
    required init?(coder:NSCoder) { fatalError() }

    func show(_ next:[QuickTool]) {
        guard next != tools else { return }
        let first = tools.isEmpty
        tools = next
        var kept = Dictionary(uniqueKeysWithValues:cells.map { ($0.tool,$0) })
        cells = next.map { tool in
            if let known = kept.removeValue(forKey:tool) { return known }
            let cell = QuickCell(tool)
            cell.addAction(UIAction { [weak self] _ in self?.onPick?(tool) },for:.touchUpInside)
            scroll.addSubview(cell)
            return cell
        }
        kept.values.forEach { $0.removeFromSuperview() }
        scroll.contentOffset = .zero
        setNeedsLayout()
        layoutIfNeeded()
        guard first, window != nil, !KeyMotion.still else { return }
        // They come out of the assistant's button one after the other.
        for (index,cell) in cells.prefix(6).enumerated() {
            cell.alpha = 0
            cell.transform = CGAffineTransform(translationX:(rtl ? 14 : -14),y:0).scaledBy(x:0.9,y:0.9)
            UIView.animate(springDuration:0.38,bounce:0.18,delay:0.028 * Double(index),options:[.allowUserInteraction]) { cell.alpha = 1; cell.transform = .identity }
        }
    }
    private var rtl:Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }
    /// What all of them need side by side.
    var need:CGFloat { cells.reduce(0) { $0 + $1.ideal } }
    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        let need = need, spare = max(0,bounds.width - need), high = min(36,bounds.height - 2)
        // They end where the keys end, with even air between them. Where there is too little room they follow each other closely.
        let gap = need > bounds.width ? 0 : min(96,(spare / CGFloat(max(1,cells.count))).rounded(.down))
        let total = max(bounds.width,need)
        var x = need > bounds.width ? 0 : bounds.width - need - gap * CGFloat(max(0,cells.count - 1))
        for cell in cells {
            let width = cell.ideal
            cell.bounds.size = CGSize(width:width,height:high)
            cell.center = CGPoint(x:(rtl ? total - x - width : x) + width / 2,y:bounds.midY)
            x += width + gap
        }
        let size = CGSize(width:total,height:bounds.height)
        scroll.alwaysBounceHorizontal = need > bounds.width
        if scroll.contentSize != size { scroll.contentSize = size; if rtl { scroll.contentOffset.x = size.width - bounds.width } }
        shade()
    }
    private func shade() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        let part = bounds.width > 0 ? min(0.4,40 / bounds.width) : 0
        let before = min(1,max(0,scroll.contentOffset.x / 18)), after = min(1,max(0,(scroll.contentSize.width - scroll.bounds.width - scroll.contentOffset.x) / 18))
        fade.locations = [0,NSNumber(value:Double(part)),NSNumber(value:Double(1 - part)),1]
        fade.colors = [UIColor(white:0,alpha:1 - before).cgColor,UIColor.black.cgColor,UIColor.black.cgColor,UIColor(white:0,alpha:1 - after).cgColor]
        CATransaction.commit()
    }
}
extension QuickStrip:UIScrollViewDelegate { func scrollViewDidScroll(_ view:UIScrollView) { shade() } }

/// A small picture and a word, standing on the keyboard itself as the letters do. Only a finger brings a ground.
private final class QuickCell:UIControl {
    let tool:QuickTool
    private static let font = UIFont.systemFont(ofSize:15.5), edge:CGFloat = 9, sign:CGFloat = 17, air:CGFloat = 6
    private let label = UILabel(), icon = UIImageView()
    let ideal:CGFloat
    init(_ tool:QuickTool) {
        self.tool = tool
        ideal = ceil((tool.short as NSString).size(withAttributes:[.font:Self.font]).width) + 1 + Self.edge * 2 + Self.sign + Self.air
        super.init(frame:.zero)
        layer.cornerCurve = .continuous
        icon.image = tool.glyph.image(Self.sign,weight:2)
        icon.tintColor = KeyInk.quiet
        icon.contentMode = .center
        label.text = tool.short
        label.font = Self.font
        label.textColor = KeyInk.text
        for view in [icon,label] { addSubview(view) }
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = tool.title
        accessibilityIdentifier = "tool." + tool.rawValue
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft, lead = Self.edge + Self.sign + Self.air, text = bounds.width - lead - Self.edge
        icon.frame = CGRect(x:rtl ? bounds.width - Self.edge - Self.sign : Self.edge,y:0,width:Self.sign,height:bounds.height)
        label.frame = CGRect(x:rtl ? Self.edge : lead,y:0,width:text,height:bounds.height)
    }
    override var isHighlighted:Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            KeyMotion.fade(isHighlighted ? 0.06 : 0.26) { self.backgroundColor = self.isHighlighted ? KeyInk.action : .clear }
            KeyMotion.spring(isHighlighted ? 0.1 : 0.4,isHighlighted ? 0 : 0.36) { self.transform = self.isHighlighted ? CGAffineTransform(scaleX:0.95,y:0.95) : .identity }
        }
    }
}

/// The way to the assistant: its sign, the only colour in the row, and its name where there is room for it.
final class NameButton:UIControl {
    private let label = UILabel(), icon = UIImageView(), ground = UIView()
    private static let font = UIFont.systemFont(ofSize:15.5,weight:.medium)
    static let side:CGFloat = 38
    override init(frame:CGRect) {
        super.init(frame:frame)
        ground.isUserInteractionEnabled = false
        ground.backgroundColor = .clear
        icon.image = KeyGlyph.dot.image(24)
        icon.contentMode = .center
        icon.tintColor = KeyInk.accentText
        label.font = Self.font
        label.lineBreakMode = .byTruncatingTail
        for view in [ground,icon,label] { addSubview(view) }
        clipsToBounds = false
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "bar.needle"
    }
    required init?(coder:NSCoder) { fatalError() }
    func worth(_ text:String) -> CGFloat { text.isEmpty ? Self.side : min(190,ceil((text as NSString).size(withAttributes:[.font:Self.font]).width) + Self.side + 14) }
    /// `open` runs from 0 to 1. The ground belongs to the line once that is open.
    func show(_ text:String,name:String,open:CGFloat,ready:Bool) {
        if label.text != text, !text.isEmpty { label.text = text }
        label.alpha = text.isEmpty ? 0 : max(0,1 - open * 2.6)
        ground.alpha = ready ? 1 - open : 0
        icon.isHidden = !ready
        isEnabled = ready
        accessibilityLabel = name
        accessibilityValue = open > 0.5 ? KeyWords.say("Close") : nil
        label.textColor = ready ? KeyInk.text : KeyInk.quiet
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft, side = min(Self.side,bounds.height)
        ground.frame = bounds
        ground.layer.cornerRadius = bounds.height / 2
        ground.layer.cornerCurve = .continuous
        icon.bounds.size = CGSize(width:side,height:side)
        icon.center = CGPoint(x:rtl ? bounds.width - side / 2 : side / 2,y:bounds.midY)
        let lead = icon.isHidden ? 12 : side - 1
        label.frame = CGRect(x:rtl ? 6 : lead,y:0,width:max(0,bounds.width - lead - 6),height:bounds.height)
        label.textAlignment = .natural
    }
    override func point(inside point:CGPoint,with event:UIEvent?) -> Bool { bounds.insetBy(dx:-4,dy:-6).contains(point) }
    override var isHighlighted:Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            KeyMotion.fade(isHighlighted ? 0.06 : 0.26) { self.ground.backgroundColor = self.isHighlighted ? KeyInk.action : .clear }
            KeyMotion.spring(isHighlighted ? 0.1 : 0.42,isHighlighted ? 0 : 0.4) { self.icon.transform = self.isHighlighted ? CGAffineTransform(scaleX:0.84,y:0.84).rotated(by:-0.25) : .identity }
        }
    }
}
