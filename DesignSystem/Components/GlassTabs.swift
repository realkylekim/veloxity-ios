import UIKit

/// A row of places on one piece of glass. The thumb can be tapped to, dragged along the row, or carried by a swipe
/// across the page underneath.
final class GlassTabs:UIView,UIGestureRecognizerDelegate {
    var changed:((Int)->Void)?
    private(set) var selected = 0
    private(set) var buttons:[UIButton] = []
    private let titles:[String]
    private let glass = UIVisualEffectView(effect:glassMaterial(interactive:true))
    private let window_ = UIView()
    private let lane = UIView()
    private let thumb = UIView()
    private var names:[UILabel] = []
    private var slots:[CGRect] = []
    private var measured = CGSize.zero
    /// Counted in tabs from the leading one.
    private var position:CGFloat = 0
    /// The two sides of the thumb, counted the same way. The side in front runs ahead and the other is pulled after it,
    /// so the glass stretches as it goes and gathers again when it stops.
    private var near:CGFloat = 0, nearSpeed:CGFloat = 0
    private var far:CGFloat = 0, farSpeed:CGFloat = 0
    private var glow:CGFloat = 0
    private var held = false
    var isMoving:Bool { clock != nil }
    private var clock:CADisplayLink?
    private let rim = CAGradientLayer(), edge = CAShapeLayer(), shine = CAGradientLayer()
    private var shift:CGFloat = 0
    private var origin:CGFloat = 0
    private var scrolls = false
    private var hovered = 0
    private lazy var pan = UIPanGestureRecognizer(target:self,action:#selector(drag(_:)))
    private static let gap:CGFloat = 4

    init(_ titles:[String],identifiers:[String] = []) {
        self.titles = titles
        super.init(frame:.zero)
        glass.contentView.backgroundColor = glass.effect == nil ? TideTheme.button.color : .clear
        addSubview(glass)
        // Text that runs past the end is cut by the capsule, never by the page.
        window_.clipsToBounds = true
        window_.layer.cornerCurve = .continuous
        addSubview(window_)
        window_.addSubview(lane)
        thumb.layer.cornerCurve = .continuous
        thumb.isUserInteractionEnabled = false
        thumb.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white:1,alpha:0.15) : UIColor(white:0,alpha:0.075) }
        shine.colors = [UIColor(white:1,alpha:0.26).cgColor,UIColor(white:1,alpha:0).cgColor,UIColor(white:1,alpha:0.1).cgColor]
        shine.locations = [0,0.5,1]
        shine.opacity = 0
        shine.cornerCurve = .continuous
        rim.colors = [UIColor(white:1,alpha:0.62).cgColor,UIColor(white:1,alpha:0.06).cgColor,UIColor(white:1,alpha:0.3).cgColor]
        rim.startPoint = CGPoint(x:0.2,y:0)
        rim.endPoint = CGPoint(x:0.8,y:1)
        edge.fillColor = nil
        edge.strokeColor = UIColor.black.cgColor
        edge.lineWidth = 1.4
        rim.mask = edge
        thumb.layer.addSublayer(shine)
        thumb.layer.addSublayer(rim)
        lane.addSubview(thumb)
        for (index,title) in titles.enumerated() {
            let button = UIButton(type:.custom)
            button.accessibilityLabel = title
            if identifiers.indices.contains(index) { button.accessibilityIdentifier = identifiers[index] }
            button.addAction(UIAction { [weak self] _ in self?.choose(index) },for:.touchUpInside)
            button.addAction(UIAction { [weak self] _ in self?.press(true) },for:[.touchDown,.touchDragEnter])
            button.addAction(UIAction { [weak self] _ in self?.press(false) },for:[.touchUpInside,.touchUpOutside,.touchCancel,.touchDragExit])
            let name = UILabel()
            name.text = title
            name.textAlignment = .center
            name.isAccessibilityElement = false
            button.addSubview(name)
            lane.addSubview(button)
            buttons.append(button)
            names.append(name)
        }
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        addGestureRecognizer(pan)
        accessibilityTraits = .tabBar
        style()
        mark()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (tabs:GlassTabs,_) in tabs.style() }
        setContentHuggingPriority(.defaultHigh,for:.horizontal)
        setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        setContentHuggingPriority(.required,for:.vertical)
        setContentCompressionResistancePriority(.required,for:.vertical)
    }
    required init?(coder:NSCoder) { fatalError() }

    private func style() {
        let font = UIFontMetrics(forTextStyle:.subheadline).scaledFont(for:.face(ofSize:15,weight:.medium),maximumPointSize:26)
        for name in names { name.font = font }
        measured = .zero
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }
    private var widths:[CGFloat] { names.map { max(44,ceil($0.intrinsicContentSize.width) + 28) } }
    override var intrinsicContentSize:CGSize {
        CGSize(width:widths.reduce(0,+) + Self.gap * 2,height:max(44,ceil(names.first?.font.lineHeight ?? 18) + 26))
    }
    private var rtl:Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != measured, bounds.width > 0 else { return }
        measured = bounds.size
        glass.frame = bounds
        glass.roundGlass(bounds.height / 2)
        window_.frame = bounds.insetBy(dx:Self.gap,dy:Self.gap)
        window_.layer.cornerRadius = window_.bounds.height / 2
        // The thumb sits inside the capsule, so its corner is the capsule's less the gap.
        thumb.layer.cornerRadius = window_.bounds.height / 2
        let widths = widths, spare = max(0,window_.bounds.width - widths.reduce(0,+)) / CGFloat(max(1,widths.count))
        var x:CGFloat = 0
        slots = widths.map { width in
            defer { x += width + spare }
            return CGRect(x:x,y:0,width:width + spare,height:window_.bounds.height)
        }
        lane.frame.size = CGSize(width:max(x,window_.bounds.width),height:window_.bounds.height)
        if rtl { slots = slots.map { CGRect(x:lane.bounds.width - $0.maxX,y:0,width:$0.width,height:$0.height) } }
        for (index,slot) in slots.enumerated() {
            buttons[index].frame = slot
            names[index].frame = buttons[index].bounds
        }
        shift = resting(selected)
        settle()
    }
    private var slack:CGFloat { max(0,lane.bounds.width - window_.bounds.width) }
    /// How far the row has moved so that `index` and the edge of the next one show.
    private func resting(_ index:Int) -> CGFloat {
        guard slots.indices.contains(index) else { return 0 }
        return max(0,min(slack,slots[index].midX - window_.bounds.width / 2))
    }
    /// The place of one tab, or a point between two.
    private func slot(_ at:CGFloat) -> CGRect {
        let held = max(0,min(CGFloat(slots.count - 1),at)), low = Int(held), high = min(slots.count - 1,low + 1), part = held - CGFloat(low)
        let a = slots[low], b = slots[high]
        return CGRect(x:a.minX + (b.minX - a.minX) * part,y:0,width:a.width + (b.width - a.width) * part,height:a.height)
    }
    /// Puts the thumb down where it belongs, without a movement.
    private func settle() {
        near = position; far = position
        nearSpeed = 0; farSpeed = 0
        place()
    }
    private func place() {
        guard !slots.isEmpty else { return }
        let last = CGFloat(slots.count - 1), a = slot(near), b = slot(far)
        var frame = CGRect(x:min(a.minX,b.minX),y:0,width:max(a.maxX,b.maxX) - min(a.minX,b.minX),height:a.height)
        // Glass that is drawn out gets thinner.
        let drawn = min(1,abs(near - far) / 0.9)
        frame = frame.insetBy(dx:0,dy:drawn * 4)
        // Past either end the thumb is pressed against the wall.
        let over = position < 0 ? -position : position > last ? position - last : 0
        if over > 0 {
            let squeeze = min(10,over * 22)
            frame.size.width -= squeeze
            if (position > last) != rtl { frame.origin.x += squeeze }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        thumb.frame = frame
        thumb.layer.cornerRadius = frame.height / 2
        shine.frame = thumb.bounds
        shine.cornerRadius = frame.height / 2
        shine.opacity = Float(max(glow,drawn))
        rim.frame = thumb.bounds
        rim.opacity = Float(0.35 + 0.65 * max(glow,drawn))
        edge.path = UIBezierPath(roundedRect:thumb.bounds.insetBy(dx:0.7,dy:0.7),cornerRadius:max(0,frame.height / 2 - 0.7)).cgPath
        lane.frame.origin.x = -shift
        for (index,name) in names.enumerated() {
            // A word grows a little while the lens is over it, and takes its color as the glass arrives.
            let reach = max(0,1 - abs((near + far) / 2 - CGFloat(index)))
            name.textColor = reach > 0.5 ? TideTheme.ink.color : TideTheme.secondary.color
            let size = 1 + 0.07 * reach * max(glow,drawn)
            name.transform = CGAffineTransform(scaleX:size,y:size)
        }
        CATransaction.commit()
    }
    private func press(_ on:Bool) {
        held = on
        if UIAccessibility.isReduceMotionEnabled { glow = on ? 1 : 0; place() } else { run() }
    }
    private func run() {
        guard clock == nil, window != nil else { return }
        let link = CADisplayLink(target:TabClock { [weak self] in self?.step($0) },selector:#selector(TabClock.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum:60,maximum:120,preferred:120)
        link.add(to:.main,forMode:.common)
        clock = link
    }
    private func rest() { clock?.invalidate(); clock = nil }
    override func didMoveToWindow() { super.didMoveToWindow(); if window == nil { rest(); held = false; glow = 0; if !slots.isEmpty { settle() } } }
    private func step(_ time:CFTimeInterval) {
        let aim = max(-1,min(CGFloat(slots.count),position)), ahead = aim >= (near + far) / 2
        // Whichever side faces the goal is the quick one.
        func pull(_ at:inout CGFloat,_ speed:inout CGFloat,quick:Bool,_ dt:CGFloat) {
            let stiff:CGFloat = quick ? 620 : 210, damp:CGFloat = quick ? 38 : 24
            speed += ((aim - at) * stiff - speed * damp) * dt
            at += speed * dt
        }
        let dt = CGFloat(min(1 / 30,max(1 / 240,time))), parts = 4
        for _ in 0..<parts {
            pull(&near,&nearSpeed,quick:!ahead,dt / CGFloat(parts))
            pull(&far,&farSpeed,quick:ahead,dt / CGFloat(parts))
        }
        glow += ((held ? 1 : 0) - glow) * min(1,dt * (held ? 18 : 9))
        let still = abs(near - aim) < 0.002 && abs(far - aim) < 0.002 && abs(nearSpeed) < 0.02 && abs(farSpeed) < 0.02
        if still, !held, glow < 0.01 { glow = 0; rest(); settle() } else { place() }
    }
    private func mark() {
        for (index,button) in buttons.enumerated() { button.accessibilityTraits = index == selected ? [.button,.selected] : .button }
    }

    private func choose(_ index:Int) {
        guard index != selected else { return }
        TouchFeedback.shared.play(.tab)
        select(index,animated:true)
        changed?(index)
    }
    func select(_ index:Int,animated:Bool) {
        guard titles.indices.contains(index) else { return }
        selected = index
        hovered = index
        position = CGFloat(index)
        mark()
        guard animated, window != nil, !UIAccessibility.isReduceMotionEnabled else { shift = resting(index); settle(); return }
        run()
        guard slack > 0 else { return }
        UIView.animate(withDuration:0.42,delay:0,usingSpringWithDamping:0.82,initialSpringVelocity:0,
                       options:[.allowUserInteraction,.beginFromCurrentState]) { self.shift = self.resting(index); self.lane.frame.origin.x = -self.shift }
    }
    /// A page being pulled aside carries the thumb part of the way.
    func lean(_ part:CGFloat) {
        position = CGFloat(selected) + part
        settle()
    }

    override func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
        guard gesture === pan else { return super.gestureRecognizerShouldBegin(gesture) }
        let speed = pan.velocity(in:self)
        return abs(speed.x) > abs(speed.y)
    }
    @objc private func drag(_ pan:UIPanGestureRecognizer) {
        guard !slots.isEmpty else { return }
        let travel = pan.translation(in:self).x
        switch pan.state {
        case .began:
            // A row longer than its glass scrolls, unless the finger is on the thumb.
            let start = pan.location(in:lane).x - travel
            scrolls = slack > 0 && !thumb.frame.insetBy(dx:-6,dy:0).contains(CGPoint(x:start,y:thumb.frame.midY))
            origin = scrolls ? shift : thumb.center.x
            hovered = selected
            if !scrolls { press(true) }
        case .changed:
            if scrolls {
                let free = origin - travel
                shift = free < 0 ? free * 0.35 : free > slack ? slack + (free - slack) * 0.35 : free
            } else {
                position = value(at:origin + travel)
                let near = max(0,min(slots.count - 1,Int(position.rounded())))
                if near != hovered {
                    hovered = near
                    TouchFeedback.shared.play(.detent,velocity:pan.velocity(in:self).x,distance:travel)
                }
                if slack > 0 { shift += (resting(near) - shift) * 0.16 }
                if UIAccessibility.isReduceMotionEnabled { settle() } else { run() }
            }
            place()
        default:
            press(false)
            if scrolls {
                let target = max(0,min(slack,shift - pan.velocity(in:self).x * 0.14))
                UIView.animate(withDuration:0.4,delay:0,usingSpringWithDamping:1,initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState]) {
                    self.shift = target
                    self.place()
                }
                return
            }
            let next = pan.state == .ended ? hovered : selected, moved = next != selected
            select(next,animated:true)
            if moved { changed?(next) }
        }
    }
    private func value(at x:CGFloat) -> CGFloat {
        let centers = slots.map(\.midX)
        let order = rtl ? Array(centers.enumerated().reversed()) : Array(centers.enumerated())
        guard let first = order.first, let last = order.last else { return 0 }
        func beyond(_ distance:CGFloat) -> CGFloat { 0.4 * (1 - 1 / (1 + distance / 90)) }
        if x <= first.element { return CGFloat(first.offset) + (rtl ? 1 : -1) * beyond(first.element - x) }
        if x >= last.element { return CGFloat(last.offset) + (rtl ? -1 : 1) * beyond(x - last.element) }
        for (a,b) in zip(order,order.dropFirst()) where x <= b.element {
            return CGFloat(a.offset) + CGFloat(b.offset - a.offset) * (x - a.element) / max(1,b.element - a.element)
        }
        return CGFloat(selected)
    }

    // MARK: Swiping the page

    private var pager:PageSwipe?
    /// Swiping `page` sideways changes the tab. `allows` keeps the swipe off rows that have their own.
    func follow(_ page:UIView,allows:((CGPoint)->Bool)? = nil) {
        pager = PageSwipe(page,tabs:self,allows:allows)
    }
    fileprivate func turn(_ step:Int) {
        TouchFeedback.shared.play(.tab)
        select(selected + step,animated:true)
        changed?(selected)
    }
}

private final class TabClock:NSObject {
    private let act:(CFTimeInterval)->Void
    private var last:CFTimeInterval?
    init(_ act:@escaping (CFTimeInterval)->Void) { self.act = act }
    @objc func tick(_ link:CADisplayLink) { act(last.map { link.timestamp - $0 } ?? 1 / 120); last = link.timestamp }
}

/// Moves a page aside with the finger and brings the next one in from the other side.
private final class PageSwipe:NSObject,UIGestureRecognizerDelegate {
    private weak var page:UIView?
    private weak var tabs:GlassTabs?
    private let allows:((CGPoint)->Bool)?
    private let pan = UIPanGestureRecognizer()

    init(_ page:UIView,tabs:GlassTabs,allows:((CGPoint)->Bool)?) {
        self.page = page
        self.tabs = tabs
        self.allows = allows
        super.init()
        pan.addTarget(self,action:#selector(move))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        page.addGestureRecognizer(pan)
    }

    private var sign:CGFloat { page?.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1 }
    func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
        guard let page, tabs?.window != nil else { return false }
        let speed = pan.velocity(in:page), travel = pan.translation(in:page), at = pan.location(in:page)
        guard abs(speed.x) > abs(speed.y) * 1.4 else { return false }
        let start = CGPoint(x:at.x - travel.x,y:at.y - travel.y)
        // The first points of the screen still go back.
        guard start.x > 26 else { return false }
        return allows?(start) ?? true
    }
    func gestureRecognizer(_ gesture:UIGestureRecognizer,shouldBeRequiredToFailBy other:UIGestureRecognizer) -> Bool {
        (other.view as? UIScrollView)?.panGestureRecognizer === other
    }
    @objc private func move() {
        guard let page, let tabs else { return }
        let travel = pan.translation(in:page).x * sign, width = max(1,page.bounds.width)
        let step = travel < 0 ? 1 : -1, open = tabs.buttons.indices.contains(tabs.selected + step)
        let reduce = UIAccessibility.isReduceMotionEnabled
        switch pan.state {
        case .began,.changed:
            let part = min(1,abs(travel) / width)
            let reach = open ? travel * 0.6 : travel / (1 + abs(travel) / 60)
            if !reduce { page.transform = CGAffineTransform(translationX:reach * sign,y:0) }
            page.alpha = open ? 1 - part * 0.8 : 1
            tabs.lean((open ? part : part * 0.2) * CGFloat(step))
        case .ended where open && (abs(travel) > width * 0.3 || abs(pan.velocity(in:page).x) > 420 && pan.velocity(in:page).x * sign * travel > 0):
            tabs.turn(step)
            page.transform = reduce ? .identity : CGAffineTransform(translationX:CGFloat(step) * min(90,width * 0.24) * sign,y:0)
            page.alpha = 0
            rest(page)
        default:
            tabs.select(tabs.selected,animated:true)
            rest(page)
        }
    }
    private func rest(_ page:UIView) {
        UIView.animate(withDuration:0.36,delay:0,usingSpringWithDamping:0.94,initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState]) {
            page.transform = .identity
            page.alpha = 1
        }
    }
}
