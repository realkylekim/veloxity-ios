import UIKit
import WebKit

/// Holds a page at the width it believes it has. A wide page is made smaller as a whole, so its layout is the real one.
final class PreviewFrame:UIView {
    private(set) weak var page:PreviewPage?
    /// In small the page keeps the layout it had, and nothing in it can be pressed.
    var mini = false { didSet { if mini != oldValue { clip.isUserInteractionEnabled = !mini; setNeedsLayout() } } }
    /// Somebody looks for an element: the next touch chooses instead of pressing.
    var picks = false { didSet { finder.isHidden = !picks } }
    var picked:((CGPoint)->Void)?, sized:((PreviewSize)->Void)?
    private let clip = UIView(), handle = UIView(), grip = UIView(), readout = UILabel(), finder = UIView()
    private var last = CGSize(width:390,height:700), begun = CGFloat.zero, scale:CGFloat = 1
    private var rests:DispatchWorkItem?

    init() {
        super.init(frame:.zero)
        clipsToBounds = true
        clip.clipsToBounds = true; clip.layer.cornerCurve = .continuous; clip.backgroundColor = .white
        addSubview(clip); addSubview(handle); handle.addSubview(grip); addSubview(readout); addSubview(finder)
        grip.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.34); grip.layer.cornerRadius = 2.5
        readout.font = .face(forTextStyle:.footnote); readout.textColor = TideTheme.ink.color; readout.textAlignment = .center
        readout.backgroundColor = TideTheme.floating.color; readout.layer.cornerRadius = 14; readout.clipsToBounds = true; readout.alpha = 0; readout.isUserInteractionEnabled = false
        handle.isAccessibilityElement = true; handle.accessibilityTraits = .adjustable; handle.accessibilityLabel = ComputerAgent.say("Width of the page")
        handle.addGestureRecognizer(UIPanGestureRecognizer(target:self,action:#selector(pull(_:))))
        handle.addInteraction(UIPointerInteraction(delegate:self))
        finder.isHidden = true; finder.backgroundColor = .clear
        finder.addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(locate(_:))))
        finder.addGestureRecognizer(UIHoverGestureRecognizer(target:self,action:#selector(hover(_:))))
        finder.accessibilityLabel = ComputerAgent.say("Choose an element")
    }
    required init?(coder:NSCoder) { fatalError() }

    func show(_ next:PreviewPage?) {
        guard next !== page || next?.view.superview !== clip else { return }
        if let old = page, old.view.superview === clip { old.view.transform = .identity; old.view.removeFromSuperview() }
        page = next
        if let view = next?.view { view.removeFromSuperview(); clip.insertSubview(view,at:0) }
        setNeedsLayout()
    }
    /// The page has another size than when it was last laid out.
    func resize() { if let size = page?.size, size != laid { setNeedsLayout() } }
    private var laid:PreviewSize?
    private var fits:Bool { page?.size == .fit }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let page, page.view.superview === clip, bounds.width > 20, bounds.height > 20 else { return }
        laid = page.size
        let web = page.view, margin:CGFloat = fits || mini ? 0 : 22, room = CGSize(width:bounds.width - margin * 2,height:bounds.height - (fits || mini ? 0 : 16))
        var size:CGSize
        if mini { size = last; scale = room.width / size.width; size.height = room.height / scale }
        else if let wish = page.size.size {
            // As wide as asked. When it is higher than the room it scrolls, as it would there.
            scale = min(1,room.width / wish.width); size = CGSize(width:wish.width,height:min(wish.height,(room.height / scale).rounded(.down))); last = size
        } else { scale = 1; size = room; last = size }
        web.transform = .identity
        if web.bounds.size != size { web.bounds = CGRect(origin:.zero,size:size) }
        let shown = CGSize(width:size.width * scale,height:size.height * scale)
        clip.frame = CGRect(x:((bounds.width - shown.width) / 2).rounded(),y:fits || mini ? 0 : 8,width:shown.width,height:shown.height)
        web.center = CGPoint(x:shown.width / 2,y:shown.height / 2); web.transform = CGAffineTransform(scaleX:scale,y:scale)
        clip.layer.cornerRadius = fits || mini ? 0 : 14
        handle.isHidden = fits || mini
        handle.frame = CGRect(x:min(bounds.width - 30,clip.frame.maxX - 8),y:clip.frame.midY - 44,width:44,height:88)
        grip.frame = CGRect(x:14,y:22,width:5,height:44)
        finder.frame = clip.frame
        handle.accessibilityValue = readout.text; tell(size)
    }
    /// What the page really has, and only while it changes.
    private func tell(_ size:CGSize) {
        guard !mini, !fits else { return }
        let text = "\(Int(size.width)) × \(Int(size.height))" + (scale < 0.995 ? "   \(Int((scale * 100).rounded()))%" : "")
        guard text != readout.text else { return }
        readout.text = text
        let wide = readout.intrinsicContentSize.width + 28
        readout.frame = CGRect(x:(bounds.width - wide) / 2,y:clip.frame.minY + 14,width:wide,height:28)
        UIView.animate(withDuration:0.12) { self.readout.alpha = 1 }
        rests?.cancel()
        let one = DispatchWorkItem { [weak self] in UIView.animate(withDuration:0.3) { self?.readout.alpha = 0 } }
        rests = one; DispatchQueue.main.asyncAfter(deadline:.now() + 1.4,execute:one)
    }
    @objc private func pull(_ pan:UIPanGestureRecognizer) {
        guard let page else { return }
        if pan.state == .began { begun = page.size.size?.width ?? bounds.width; TouchFeedback.shared.play(.detent) }
        // It lies in the middle, so the edge under the finger moves half of what the width does.
        let wide = Int(begun + pan.translation(in:self).x * 2 / max(0.2,scale)), high = Int(page.size.size?.height ?? 844)
        let next = min(PreviewSize.range.upperBound,max(PreviewSize.range.lowerBound,wide))
        // The widths at which most pages change can be felt.
        if let now = page.size.size.map({ Int($0.width) }), [480,640,768,1024,1280].contains(where:{ (now < $0) != (next < $0) }) { TouchFeedback.shared.play(.traitTick) }
        sized?(.custom(next,high)); setNeedsLayout(); layoutIfNeeded()
    }
    @objc private func locate(_ tap:UITapGestureRecognizer) { let at = tap.location(in:finder); picked?(CGPoint(x:at.x / scale,y:at.y / scale)) }
    @objc private func hover(_ hover:UIHoverGestureRecognizer) { if hover.state == .began { TouchFeedback.shared.play(.traitTick) } }
}
extension PreviewFrame:UIPointerInteractionDelegate {
    func pointerInteraction(_ interaction:UIPointerInteraction,styleFor region:UIPointerRegion) -> UIPointerStyle? { UIPointerStyle(shape:.horizontalBeam(length:28),constrainedAxes:[]) }
}

/// Every request the page made since it was loaded, each where it began and as long as it took. What failed is red.
final class RequestTrace:UIView {
    var requests:[PageRecord.Request] = [] { didSet { if requests != oldValue { setNeedsDisplay() } } }
    override init(frame:CGRect) { super.init(frame:frame); isOpaque = false; backgroundColor = .clear; contentMode = .redraw; isUserInteractionEnabled = false; isAccessibilityElement = false }
    required init?(coder:NSCoder) { fatalError() }
    override func draw(_ rect:CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let first = requests.map(\.start).min(), let end = requests.map({ $0.start + $0.duration }).max(), bounds.width > 20 else { return }
        let span = max(120,end - first)
        for one in requests {
            let x = (one.start - first) / span * bounds.width, wide = max(2,one.duration / span * bounds.width)
            let bad = one.status >= 400 || !one.failed.isEmpty
            context.setFillColor((bad ? UIColor.systemRed : TideTheme.ink.color.withAlphaComponent(0.3)).cgColor)
            context.fill(CGRect(x:min(x,bounds.width - 2),y:0,width:min(wide,bounds.width - min(x,bounds.width - 2)),height:bounds.height))
        }
    }
}
