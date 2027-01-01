import UIKit

/// The app's three places on one line under the composer. The current one is
/// solid on a quiet pill. A finger drawn along the line carries the pill with
/// it, and a tag names the place it is over.
final class TabRibbon:UIView,UIGestureRecognizerDelegate {
    enum Event { case began, moved(CGFloat), ended(Int) }
    static let pitch:CGFloat = 84
    private static let rest = CGSize(width:68,height:44)

    var pick:((Int)->Void)?
    var scrub:((Event)->Void)?
    private(set) var buttons:[UIButton] = []
    private(set) var selected = 0
    private let titles:[String]
    private let pill = UIView()
    private var lines:[UIImageView] = []
    private var solids:[UIImageView] = []
    private let plate = UIView()
    private let name = UILabel()
    private lazy var pan = UIPanGestureRecognizer(target:self,action:#selector(drag(_:)))
    /// Where the pill is, counted in tabs from the leading one.
    private var position:CGFloat = 0
    private var origin:CGFloat = 0
    private var stretch:CGFloat = 0
    private var hovered = 0
    private var dragging = false
    private var width:CGFloat = 0

    init(_ items:[(title:String,line:UIImage?,solid:UIImage?)]) {
        titles = items.map(\.title)
        super.init(frame:.zero)
        pill.isUserInteractionEnabled = false
        pill.layer.cornerCurve = .continuous
        pill.layer.cornerRadius = Self.rest.height / 2
        addSubview(pill)
        for (index,item) in items.enumerated() {
            let button = UIButton(type:.custom)
            button.accessibilityLabel = item.title
            button.addAction(UIAction { [weak self] _ in self?.pick?(index) },for:.touchUpInside)
            func icon(_ image:UIImage?,_ color:UIColor) -> UIImageView {
                let icon = UIImageView(image:image)
                icon.contentMode = .scaleAspectFit
                icon.tintColor = color
                button.addSubview(icon)
                return icon
            }
            lines.append(icon(item.line,TideTheme.secondary.color))
            solids.append(icon(item.solid,TideTheme.ink.color))
            addSubview(button)
            buttons.append(button)
        }
        plate.isUserInteractionEnabled = false
        plate.isAccessibilityElement = false
        plate.backgroundColor = TideTheme.ink.color
        plate.layer.cornerCurve = .continuous
        plate.clipsToBounds = true
        plate.alpha = 0
        name.textColor = TideTheme.paper.color
        name.textAlignment = .center
        name.isAccessibilityElement = false
        plate.addSubview(name)
        addSubview(plate)
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        addGestureRecognizer(pan)
        tint()
        NotificationCenter.default.addObserver(self,selector:#selector(tint),name:UIAccessibility.reduceTransparencyStatusDidChangeNotification,object:nil)
    }
    required init?(coder:NSCoder) { fatalError() }

    static func restingColor(reduceTransparency:Bool) -> UIColor {
        if reduceTransparency { return TideTheme.floating.color }
        return UIColor { traits in
            TideTheme.ink.color.resolvedColor(with:traits).withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.09 : 0.07)
        }
    }
    @objc private func tint() {
        pill.backgroundColor = Self.restingColor(reduceTransparency:UIAccessibility.isReduceTransparencyEnabled)
    }

    /// Past either end the pill gives a little and no more.
    static func bounded(_ value:CGFloat,count:Int) -> CGFloat {
        let last = CGFloat(count - 1)
        if value < 0 { return -0.14 * (1 - 1 / (1 - value)) }
        if value > last { return last + 0.14 * (1 - 1 / (1 + value - last)) }
        return value
    }
    static func landing(_ value:CGFloat,speed:CGFloat,count:Int) -> Int {
        let carried = value + max(-0.35,min(0.35,speed * 0.06))
        return max(0,min(count - 1,Int(carried.rounded())))
    }

    private var rtl:Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }
    private func center(_ value:CGFloat) -> CGFloat {
        let slot = bounds.width / CGFloat(max(1,buttons.count))
        let x = (value + 0.5) * slot
        return rtl ? bounds.width - x : x
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width != width || buttons.first?.bounds.height != bounds.height else { return }
        width = bounds.width
        let slot = bounds.width / CGFloat(max(1,buttons.count))
        for (index,button) in buttons.enumerated() {
            button.frame = CGRect(x:center(CGFloat(index)) - slot / 2,y:0,width:slot,height:bounds.height)
            for icon in [lines[index],solids[index]] {
                icon.bounds = CGRect(x:0,y:0,width:23,height:23)
                icon.center = CGPoint(x:slot / 2,y:bounds.height / 2)
            }
        }
        place()
    }
    private func place() {
        pill.bounds = CGRect(x:0,y:0,width:Self.rest.width + stretch,height:Self.rest.height)
        pill.center = CGPoint(x:center(position),y:bounds.midY)
        plate.center = CGPoint(x:pill.center.x,y:-26)
        for index in buttons.indices {
            let near = max(0,1 - abs(position - CGFloat(index)) / 0.62)
            solids[index].alpha = near
            lines[index].alpha = 1 - near
        }
    }

    func setValue(_ value:String,at index:Int) { buttons[index].accessibilityValue = value }

    func select(_ index:Int,animated:Bool) {
        let moved = index != selected
        selected = index
        for (i,button) in buttons.enumerated() {
            if i == index { button.accessibilityTraits.insert(.selected) }
            else { button.accessibilityTraits.remove(.selected) }
        }
        guard !dragging else { return }
        settle(animated:animated,pop:moved)
    }

    private func settle(animated:Bool,pop:Bool) {
        position = CGFloat(selected)
        stretch = 0
        hideTag()
        guard animated, window != nil, !isHidden, !UIAccessibility.isReduceMotionEnabled else { place(); return }
        UIView.animate(withDuration:0.42,delay:0,usingSpringWithDamping:0.74,initialSpringVelocity:0,
                       options:[.allowUserInteraction,.beginFromCurrentState]) { self.place() }
        guard pop else { return }
        let bounce = CASpringAnimation(keyPath:"transform.scale")
        bounce.fromValue = 0.8
        bounce.toValue = 1
        bounce.stiffness = 420
        bounce.damping = 15
        bounce.duration = bounce.settlingDuration
        solids[selected].layer.add(bounce,forKey:"pop")
    }

    override func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
        guard gesture === pan else { return super.gestureRecognizerShouldBegin(gesture) }
        let speed = pan.velocity(in:self)
        return abs(speed.x) > abs(speed.y)
    }
    @objc private func drag(_ pan:UIPanGestureRecognizer) {
        let slot = bounds.width / CGFloat(max(1,buttons.count))
        guard slot > 0 else { return }
        let sign:CGFloat = rtl ? -1 : 1
        let speed = pan.velocity(in:self).x * sign / slot
        switch pan.state {
        case .began:
            // Catch a pill that is still settling where the eye sees it.
            let x = pill.layer.presentation()?.position.x ?? pill.center.x
            origin = (rtl ? bounds.width - x : x) / slot - 0.5
            dragging = true
            hovered = selected
            pill.layer.removeAllAnimations()
            write(titles[hovered],animated:false)
            scrub?(.began)
            move(pan.translation(in:self).x * sign / slot,speed:speed)
            showTag()
        case .changed:
            move(pan.translation(in:self).x * sign / slot,speed:speed)
        case .ended,.cancelled,.failed:
            dragging = false
            let next = pan.state == .ended ? Self.landing(position,speed:speed,count:buttons.count) : selected
            if next != hovered { write(titles[next],animated:true) }
            let moved = next != selected
            scrub?(.ended(next))
            // The page may refuse to change. Follow whatever it settled on.
            settle(animated:true,pop:moved)
        default: break
        }
    }
    private func move(_ travel:CGFloat,speed:CGFloat) {
        position = Self.bounded(origin + travel,count:buttons.count)
        let pull = UIAccessibility.isReduceMotionEnabled ? 0 : 12 + min(14,abs(speed) * 4)
        stretch += (pull - stretch) * 0.28
        place()
        let nearest = Self.landing(position,speed:0,count:buttons.count)
        if nearest != hovered, abs(position - CGFloat(hovered)) > 0.55 {
            hovered = nearest
            write(titles[nearest],animated:true)
            TouchFeedback.shared.play(.detent,velocity:speed * Self.pitch,distance:Self.pitch)
        }
        scrub?(.moved(position))
    }

    private func write(_ text:String,animated:Bool) {
        name.font = UIFontMetrics(forTextStyle:.footnote).scaledFont(for:.face(ofSize:13,weight:.semibold),maximumPointSize:19)
        if animated {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.14
            name.layer.add(fade,forKey:"name")
        }
        name.text = text
        let fit = name.sizeThatFits(CGSize(width:220,height:40))
        let size = CGSize(width:ceil(fit.width) + 24,height:ceil(fit.height) + 12)
        let apply = {
            self.plate.bounds = CGRect(origin:.zero,size:size)
            self.plate.layer.cornerRadius = size.height / 2
            self.name.frame = self.plate.bounds
        }
        guard animated else { apply(); return }
        UIView.animate(withDuration:0.2,delay:0,options:[.beginFromCurrentState,.allowUserInteraction,.curveEaseOut],animations:apply)
    }
    private var tucked:CGAffineTransform {
        UIAccessibility.isReduceMotionEnabled ? .identity : CGAffineTransform(translationX:0,y:18).scaledBy(x:0.6,y:0.6)
    }
    private func showTag() {
        if plate.alpha == 0 { plate.transform = tucked }
        UIView.animate(withDuration:0.3,delay:0,usingSpringWithDamping:0.78,initialSpringVelocity:0,
                       options:[.beginFromCurrentState,.allowUserInteraction]) {
            self.plate.alpha = 1
            self.plate.transform = .identity
        }
    }
    private func hideTag() {
        guard plate.alpha > 0 else { return }
        UIView.animate(withDuration:0.26,delay:0.05,options:[.beginFromCurrentState,.allowUserInteraction,.curveEaseIn]) {
            self.plate.alpha = 0
            self.plate.transform = self.tucked
        }
    }
}

/// What the page does while the ribbon is scrubbed. The page slides aside and
/// fades, and each place passed shows its mark until the finger lifts. Only
/// presentation values change, so the views keep the state they had.
@MainActor final class TabStage {
    private static let shift = "stage.shift", fade = "stage.fade"
    private var views:[UIView] = []
    private var home = 0
    private var last:CGFloat = 0
    private let mark = UIImageView()
    private var sign:CGFloat = 1
    var marks:[UIImage?] = []

    /// How much of a page shows when the pill is `distance` tabs away from it.
    static func presence(_ distance:CGFloat) -> CGFloat {
        let left = max(0,1 - abs(distance) / 0.46)
        return left * left * (3 - 2 * left)
    }
    static func offset(_ distance:CGFloat) -> CGFloat {
        UIAccessibility.isReduceMotionEnabled ? 0 : -distance * TabRibbon.pitch * 1.1
    }

    func begin(_ views:[UIView],from index:Int,in host:UIView,below ribbon:UIView) {
        clear()
        self.views = views
        home = index
        sign = host.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        mark.contentMode = .scaleAspectFit
        mark.tintColor = TideTheme.ink.color
        mark.alpha = 0
        mark.isAccessibilityElement = false
        mark.bounds = CGRect(x:0,y:0,width:46,height:46)
        host.insertSubview(mark,belowSubview:ribbon)
        move(CGFloat(index))
    }
    func move(_ position:CGFloat) {
        last = position
        let distance = position - CGFloat(home)
        for view in views { hold(view,opacity:Self.presence(distance),x:Self.offset(distance) * sign) }
        guard let host = mark.superview else { return }
        let near = Int(position.rounded())
        guard marks.indices.contains(near), near != home else { mark.alpha = 0; return }
        if mark.image !== marks[near] { mark.image = marks[near] }
        let gap = position - CGFloat(near)
        mark.alpha = 0.17 * Self.presence(gap)
        mark.center = CGPoint(x:host.bounds.midX + Self.offset(gap) * sign,y:host.bounds.height * 0.46)
    }
    /// The page at `index` comes in from the side its tab was approached from.
    func land(_ views:[UIView],at index:Int) {
        let distance = last - CGFloat(index)
        let same = index == home
        let ahead = CGFloat(index) - CGFloat(home)
        var start = Self.offset(distance) * sign
        // A pill already over its tab leaves no distance to show the arrival.
        if !same, abs(start) < 30, !UIAccessibility.isReduceMotionEnabled { start = (ahead > 0 ? 30 : -30) * sign }
        let glow = same ? Self.presence(distance) : 0
        release()
        for view in views { Self.arrive(view,from:start,opacity:glow) }
        UIView.animate(withDuration:0.14,delay:0,options:[.beginFromCurrentState,.allowUserInteraction]) {
            self.mark.alpha = 0
        }
    }
    func clear() {
        release()
        mark.layer.removeAllAnimations()
        mark.removeFromSuperview()
    }
    private func release() {
        for view in views {
            view.layer.removeAnimation(forKey:Self.shift)
            view.layer.removeAnimation(forKey:Self.fade)
        }
        views = []
    }

    static func arrive(_ view:UIView,from start:CGFloat,opacity:CGFloat) {
        let reveal = CABasicAnimation(keyPath:"opacity")
        reveal.fromValue = opacity
        reveal.duration = UIAccessibility.isReduceMotionEnabled ? TideTheme.reducedTransition : 0.2
        reveal.timingFunction = CAMediaTimingFunction(name:.easeOut)
        view.layer.add(reveal,forKey:fade)
        guard abs(start) > 0.5 else { return }
        let slide = CASpringAnimation(keyPath:"transform.translation.x")
        slide.isAdditive = true
        slide.fromValue = start
        slide.toValue = 0
        slide.stiffness = 300
        slide.damping = 27
        slide.duration = slide.settlingDuration
        view.layer.add(slide,forKey:shift)
    }
    private func hold(_ view:UIView,opacity:CGFloat,x:CGFloat) {
        for (path,key,value) in [("opacity",Self.fade,opacity),("transform.translation.x",Self.shift,x)] {
            let still = CABasicAnimation(keyPath:path)
            still.isAdditive = key == Self.shift
            still.fromValue = value
            still.toValue = value
            still.duration = 3600
            view.layer.add(still,forKey:key)
        }
    }
}
