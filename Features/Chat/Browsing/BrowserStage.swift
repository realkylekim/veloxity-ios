import Combine
import UIKit
import WebKit

/// Shows the assistant's browser while it works. The page inside is the real one, only drawn smaller, and the pointer
/// stands where the next press will land. A strip above the message field grows into a card and then into the whole screen.
@MainActor final class BrowserStage {
    static let shared = BrowserStage()
    /// Where the finished work goes, in window coordinates.
    var landing:(()->CGRect?)?
    static let moved = Notification.Name("browser.stage.moved")
    private(set) var panel:BrowserPanel?
    private var watch:Set<AnyCancellable> = []
    private var page:AnyCancellable?
    private var queued = false
    private let agent = BrowserAgent.shared

    func start() {
        agent.objectWillChange.sink { [weak self] _ in self?.soon() }.store(in:&watch)
    }
    private func soon() {
        guard !queued else { return }
        queued = true
        DispatchQueue.main.async { [weak self] in self?.queued = false; self?.refresh() }
    }
    private func refresh() {
        guard agent.phase != .idle, let current = agent.current else { land(); return }
        if panel == nil {
            guard UIApplication.shared.applicationState == .active, let window = UIApplication.shared.homeWindow else { return }
            let made = BrowserPanel(agent)
            made.enter(window)
            panel = made
            NotificationCenter.default.post(name:Self.moved,object:nil)
        }
        if panel?.page !== current {
            panel?.show(current)
            page = current.objectWillChange.sink { [weak self] _ in self?.soon() }
        }
        panel?.update()
    }
    private func land() {
        guard let panel else { return }
        self.panel = nil
        page = nil
        // The row with the sources is drawn first, so there is something to go to.
        DispatchQueue.main.asyncAfter(deadline:.now() + 0.18) { [weak self] in
            panel.leave(to:self?.landing?()) { NotificationCenter.default.post(name:Self.moved,object:nil) }
        }
    }
    /// The room it takes above the message field.
    var room:CGFloat { panel.map { $0.level == .full ? 0 : $0.docked + 10 } ?? 0 }
}

final class BrowserPanel:UIView {
    enum Level:Int { case strip, card, full }
    private(set) var level:Level = UserDefaults.standard.object(forKey:"browser.preview.open") as? Bool ?? true ? .card : .strip
    private(set) weak var page:BrowserPage?
    private let agent:BrowserAgent
    private let glass = UIVisualEffectView(effect:nil)
    private let head = UIView(), doing = UILabel(), title = UILabel()
    private let ring = LoadRing(), pause = BrowserPanel.round("pause.fill"), halt = BrowserPanel.round("stop.fill"), shrink = BrowserPanel.round("chevron.down")
    private let stage = UIView(), address = UILabel(), bar = UIView(), clip = UIView(), pointer = PagePointer()
    private let hand = HandBar()
    private weak var input:GlassInput?
    private weak var window_:UIWindow?
    private var link:CADisplayLink?
    private var extra:CGFloat = 0, moving = false, pressed = 0, asked = false
    private let strip:CGFloat = 64, inset:CGFloat = 7, corner:CGFloat = 32, line:CGFloat = 30

    init(_ agent:BrowserAgent) {
        self.agent = agent
        pressed = agent.presses
        super.init(frame:.zero)
        accessibilityIdentifier = "browser-preview"
        glass.effect = glassMaterial()
        if UIAccessibility.isReduceTransparencyEnabled { glass.backgroundColor = TideTheme.floating.color }
        addSubview(glass)
        for (label,style,ink) in [(doing,UIFont.TextStyle.subheadline,TideTheme.ink.color),(title,.footnote,TideTheme.secondary.color)] {
            label.font = .face(forTextStyle:style)
            label.adjustsFontForContentSizeCategory = true
            label.maximumContentSizeCategory = .extraExtraLarge
            label.textColor = ink
            label.lineBreakMode = .byTruncatingTail
            head.addSubview(label)
        }
        head.addSubview(ring); head.addSubview(shrink); head.addSubview(pause); head.addSubview(halt)
        shrink.accessibilityLabel = BrowserAgent.say("Make the page smaller")
        halt.accessibilityLabel = BrowserAgent.say("Stop browsing")
        shrink.addAction(UIAction { [weak self] _ in self?.go(.card) },for:.touchUpInside)
        halt.addAction(UIAction { [weak self] _ in TouchFeedback.shared.play(.confirm); self?.agent.stop() },for:.touchUpInside)
        pause.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            TouchFeedback.shared.play(.detent)
            agent.phase == .working ? agent.pause() : agent.resume()
        },for:.touchUpInside)
        address.font = .face(forTextStyle:.caption1)
        address.textColor = TideTheme.secondary.color
        address.textAlignment = .center
        address.lineBreakMode = .byTruncatingMiddle
        bar.backgroundColor = TideTheme.paper.color
        bar.addSubview(address)
        clip.clipsToBounds = true
        clip.backgroundColor = .white
        stage.clipsToBounds = true
        stage.layer.cornerCurve = .continuous
        stage.addSubview(clip); stage.addSubview(bar); stage.addSubview(pointer)
        glass.contentView.addSubview(stage); glass.contentView.addSubview(head)
        addSubview(hand)
        hand.act = { [weak self] in
            guard let self else { return }
            TouchFeedback.shared.play(.confirm)
            if case .person = agent.phase { agent.resume(); go(.card) } else { agent.takeOver() }
        }
        head.addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(tapHead)))
        let pan = UIPanGestureRecognizer(target:self,action:#selector(drag(_:)))
        head.addGestureRecognizer(pan)
        clip.addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(tapPage)))
        head.isAccessibilityElement = false
        doing.accessibilityTraits = .updatesFrequently
        clip.isAccessibilityElement = true
        clip.accessibilityTraits = .button
        clip.accessibilityLabel = BrowserAgent.say("Show the whole page")
    }
    required init?(coder:NSCoder) { fatalError() }

    private static func round(_ icon:String) -> PressFeedbackButton {
        let button = PressFeedbackButton(type:.custom)
        button.setImage(glyph(icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:15,weight:.semibold)),for:.normal)
        button.tintColor = TideTheme.ink.color
        button.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.08)
        button.frame.size = CGSize(width:40,height:40)
        button.layer.cornerRadius = 20
        button.imageView?.contentMode = .scaleAspectFit
        return button
    }

    // MARK: Where it is

    private var still:Bool { UIAccessibility.isReduceMotionEnabled }
    private static func find(_ view:UIView) -> GlassInput? {
        guard !view.isHidden, view.alpha > 0.01 else { return nil }
        if let view = view as? GlassInput { return view }
        for child in view.subviews.reversed() { if let found = find(child) { return found } }
        return nil
    }
    /// Its height when it sits above the message field.
    var docked:CGFloat { height(level == .full ? .card : level) }
    private func height(_ level:Level) -> CGFloat {
        guard let window_ else { return strip }
        switch level {
        case .strip: return strip
        case .card: return min(strip + (width - inset * 2) * 0.98 + inset,max(strip + 120,(seat.maxY - window_.safeAreaInsets.top) * 0.58))
        case .full: return window_.bounds.height
        }
    }
    private var width:CGFloat { min(seat.width,460) }
    /// The line it stands on, in window coordinates.
    private var seat:CGRect {
        guard let window_ else { return .zero }
        if input?.window == nil { input = Self.find(window_) }
        guard let input, let parent = input.superview else { return CGRect(x:12,y:0,width:window_.bounds.width - 24,height:window_.bounds.height - window_.safeAreaInsets.bottom - 16) }
        let frame = parent.convert(input.layer.presentation()?.frame ?? input.frame,to:window_)
        return CGRect(x:max(12,frame.minX),y:0,width:min(frame.width,window_.bounds.width - 24),height:min(frame.minY,window_.bounds.height) - 10)
    }
    private func place(_ level:Level,_ extra:CGFloat = 0) -> CGRect {
        guard let window_ else { return .zero }
        let seat = seat, small = CGRect(x:seat.midX - width / 2,y:seat.maxY - height(level) - extra,width:width,height:height(level) + extra)
        if level == .full {
            // Pulled down, it leaves the edges little by little.
            let pull = max(0,-extra), share = min(1,pull / 500), whole = window_.bounds
            return whole.insetBy(dx:share * 24,dy:0).offsetBy(dx:0,dy:pull * 0.62)
        }
        return small
    }
    func enter(_ window:UIWindow) {
        window_ = window
        window.addSubview(self)
        frame = place(level)
        layoutIfNeeded()
        alpha = 0
        if !still { transform = CGAffineTransform(translationX:0,y:30).scaledBy(x:0.92,y:0.92) }
        UIView.animate(withDuration:still ? 0.2 : 0.5,delay:0,usingSpringWithDamping:0.8,initialSpringVelocity:0,options:[.allowUserInteraction]) { self.alpha = 1; self.transform = .identity }
        let link = CADisplayLink(target:Follow(self),selector:#selector(Follow.tick))
        link.preferredFrameRateRange = .init(minimum:30,maximum:120,preferred:60)
        link.add(to:.main,forMode:.common)
        self.link = link
        UIAccessibility.post(notification:.announcement,argument:agent.doing)
    }
    private final class Follow:NSObject { weak var panel:BrowserPanel?; init(_ panel:BrowserPanel) { self.panel = panel }; @objc func tick() { panel?.follow() } }
    /// Stays above the message field when the keyboard or a longer draft moves it.
    private func follow() {
        guard !moving, level != .full, transform.isIdentity else { return }
        // Another page or a sheet is in front. It waits out of sight.
        let covered = input.map { $0.window == nil || $0.isHidden } ?? false
        if covered { input = nil }
        let next = place(level)
        if abs(next.minY - frame.minY) > 0.5 || abs(next.width - frame.width) > 0.5 || abs(next.height - frame.height) > 0.5 { frame = next }
    }
    func go(_ next:Level,velocity:CGFloat = 0) {
        let before = level
        level = next
        moving = true
        extra = 0
        if next != .full { UserDefaults.standard.set(next == .card,forKey:"browser.preview.open") }
        if before != next { TouchFeedback.shared.play(.detent) }
        window_?.bringSubviewToFront(self)
        let target = place(next), distance = max(1,abs(target.minY - frame.minY))
        UIView.animate(withDuration:still ? 0.22 : 0.52,delay:0,usingSpringWithDamping:still ? 1 : 0.84,initialSpringVelocity:abs(velocity) / distance,options:[.allowUserInteraction,.beginFromCurrentState]) {
            self.frame = target
            self.arrange()
        } completion:{ _ in
            self.moving = false
            self.fit()
            NotificationCenter.default.post(name:BrowserStage.moved,object:nil)
        }
        accessibilityViewIsModal = next == .full
        update()
        UIAccessibility.post(notification:.layoutChanged,argument:nil)
    }
    func leave(to rect:CGRect?,_ done:@escaping ()->Void) {
        link?.invalidate(); link = nil
        moving = true
        isUserInteractionEnabled = false
        let from = page
        UIView.animate(withDuration:still || rect == nil ? 0.24 : 0.46,delay:0,usingSpringWithDamping:0.92,initialSpringVelocity:0,options:[.beginFromCurrentState]) {
            if let rect, !self.still {
                self.level = .strip
                self.frame = rect.insetBy(dx:-4,dy:-4)
                self.arrange()
            } else if !self.still { self.transform = CGAffineTransform(translationX:0,y:18).scaledBy(x:0.96,y:0.96) }
        } completion:{ _ in if let from { BrowserAgent.shared.reshelve(from) }; self.removeFromSuperview(); done() }
        UIView.animate(withDuration:0.2,delay:still || rect == nil ? 0 : 0.2) { self.alpha = 0 }
    }

    // MARK: Hands on it

    @objc private func tapHead() { go(level == .strip ? .card : level == .card ? .strip : .full) }
    @objc private func tapPage() { if level != .full { go(.full) } }
    @objc private func drag(_ pan:UIPanGestureRecognizer) {
        let y = -pan.translation(in:window_).y, speed = -pan.velocity(in:window_).y
        switch pan.state {
        case .began: moving = true
        case .changed:
            // It resists where there is nothing further.
            extra = level == .strip && y < 0 || level == .full && y > 0 ? y * 0.16 : level == .card && y < strip - height(.card) ? strip - height(.card) + (y - strip + height(.card)) * 0.16 : y
            frame = place(level,extra)
            arrange()
        case .ended,.cancelled:
            let now = (level == .full ? height(.full) : height(level)) + extra + speed * 0.16
            let order:[Level] = [.strip,.card,.full]
            var next = order.min { abs(height($0) - now) < abs(height($1) - now) } ?? level
            if case .person = agent.phase { next = .full }
            go(next,velocity:speed)
        default: break
        }
    }

    // MARK: What it shows

    func show(_ next:BrowserPage) {
        if let page, page !== next { BrowserAgent.shared.reshelve(page) }
        page = next
        let view = next.view
        view.removeFromSuperview()
        view.transform = .identity
        clip.addSubview(view)
        fit()
        view.alpha = 0
        UIView.animate(withDuration:0.22) { view.alpha = 1 }
    }
    /// The page keeps the width of a phone and is drawn smaller, so nothing on it moves when the card grows.
    private func fit() {
        guard let view = page?.view, clip.bounds.width > 1 else { return }
        let wide = level == .full && clip.bounds.width > 520, base:CGFloat = wide ? clip.bounds.width : 402, scale = clip.bounds.width / base
        let tall = level == .full ? clip.bounds.height / scale : 760
        if !moving, abs(view.bounds.width - base) > 0.5 || abs(view.bounds.height - tall) > 0.5 { view.bounds = CGRect(x:0,y:0,width:base,height:tall) }
        view.layer.anchorPoint = .zero
        let now = clip.bounds.width / view.bounds.width
        view.transform = CGAffineTransform(scaleX:now,y:now)
        view.center = .zero
        pointer.scale = now
        if let at = agent.pointer { pointer.center = CGPoint(x:clip.frame.minX + at.x * now,y:clip.frame.minY + at.y * now) }
    }
    func update() {
        guard let page else { return }
        let person:Bool, why:String
        if case .person(let text) = agent.phase { person = true; why = text } else { person = false; why = "" }
        let paused = agent.phase == .paused
        doing.text = person ? BrowserAgent.say("You have the page") : paused ? BrowserAgent.say("Paused") : agent.doing
        title.text = page.title.isEmpty ? page.url?.host() ?? "" : page.title
        address.text = page.url.map { ($0.host() ?? "") + ($0.path() == "/" ? "" : ($0.path().removingPercentEncoding ?? $0.path())) } ?? ""
        address.accessibilityLabel = page.url?.absoluteString
        pause.setImage(glyph(paused || person ? "play.fill" : "pause.fill",withConfiguration:UIImage.SymbolConfiguration(pointSize:15,weight:.semibold)),for:.normal)
        pause.accessibilityLabel = paused || person ? BrowserAgent.say("Go on") : BrowserAgent.say("Pause")
        ring.set(page.loading ? page.progress : nil,busy:agent.phase == .working)
        page.view.isUserInteractionEnabled = person && level == .full
        clip.isAccessibilityElement = !(person && level == .full)
        hand.set(person ? why.isEmpty ? BrowserAgent.say("Use the page yourself. Nothing you type is read.") : why : "",person ? BrowserAgent.say("Hand back") : BrowserAgent.say("Take over"))
        // It asks for a person only once for each time it needs one.
        if person, !asked { asked = true; if level != .full { go(.full) } } else if !person { asked = false }
        pointer.show(agent.pointer != nil && !person,typing:agent.typing)
        if let at = agent.pointer {
            let to = CGPoint(x:clip.frame.minX + at.x * pointer.scale,y:clip.frame.minY + at.y * pointer.scale)
            if pointer.center != to {
                let far = hypot(to.x - pointer.center.x,to.y - pointer.center.y) / max(0.2,pointer.scale)
                UIView.animate(withDuration:still ? 0.04 : 0.18 + min(0.32,far * 0.0005),delay:0,options:[.curveEaseInOut,.beginFromCurrentState]) { self.pointer.center = to }
            }
        }
        if agent.presses != pressed { pressed = agent.presses; pointer.press() }
        setNeedsLayout()
    }
    override func layoutSubviews() { super.layoutSubviews(); arrange() }
    private func arrange() {
        let full = level == .full, top = full ? max(12,window_?.safeAreaInsets.top ?? 0) : 0, away = full ? min(1,max(0,-extra) / 300) : 1
        glass.frame = bounds
        // The whole screen belongs to the page, so nothing shines through.
        glass.contentView.backgroundColor = full ? TideTheme.paper.color : .clear
        glass.roundGlass(full && extra == 0 ? 0 : full ? 54 * min(1,away * 4) : min(corner,bounds.height / 2))
        head.frame = CGRect(x:0,y:top,width:bounds.width,height:strip)
        let right = effectiveUserInterfaceLayoutDirection == .rightToLeft
        func put(_ view:UIView,_ x:CGFloat,_ width:CGFloat,_ height:CGFloat,_ y:CGFloat) { view.frame = CGRect(x:right ? bounds.width - x - width : x,y:y,width:width,height:height) }
        put(ring,12,40,40,12); put(shrink,12,40,40,12)
        ring.alpha = full ? 0 : 1; shrink.alpha = full ? 1 : 0
        put(halt,bounds.width - 52,40,40,12); put(pause,bounds.width - 98,40,40,12)
        let space = max(0,bounds.width - 98 - 72), a = doing.font.lineHeight, b = title.font.lineHeight, y = (strip - a - b) / 2
        put(doing,62,space,a,y); put(title,62,space,b,y + a)
        for label in [doing,title] { label.textAlignment = right ? .right : .left }
        let side = full ? 0 : inset
        stage.frame = CGRect(x:side,y:head.frame.maxY,width:max(0,bounds.width - side * 2),height:max(0,bounds.height - head.frame.maxY - side))
        stage.layer.cornerRadius = full ? 0 : corner - inset
        stage.alpha = min(1,max(0,(bounds.height - strip - 24) / 60))
        bar.frame = CGRect(x:0,y:0,width:stage.bounds.width,height:line)
        address.frame = bar.bounds.insetBy(dx:16,dy:0)
        clip.frame = CGRect(x:0,y:line,width:stage.bounds.width,height:max(0,stage.bounds.height - line))
        fit()
        let size = hand.fit(bounds.width - 32)
        hand.frame = CGRect(x:(bounds.width - size.width) / 2,y:bounds.height - size.height - max(16,window_?.safeAreaInsets.bottom ?? 0),width:size.width,height:size.height)
        hand.alpha = full ? 1 - away * (extra == 0 ? 0 : 1) : 0
        hand.isHidden = !full
    }
}

/// How much of the page has arrived, around a globe.
final class LoadRing:UIView {
    private let track = CAShapeLayer(), arc = CAShapeLayer(), mark = UIImageView()
    init(icon:String = "globe") {
        mark.image = glyph(icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:16,weight:.regular))
        super.init(frame:CGRect(x:0,y:0,width:40,height:40))
        isUserInteractionEnabled = false
        for shape in [track,arc] {
            shape.path = UIBezierPath(arcCenter:CGPoint(x:20,y:20),radius:18,startAngle:-.pi / 2,endAngle:.pi * 1.5,clockwise:true).cgPath
            shape.fillColor = nil; shape.lineWidth = 2; shape.lineCap = .round
            layer.addSublayer(shape)
        }
        arc.strokeEnd = 0
        mark.tintColor = TideTheme.ink.color
        mark.contentMode = .scaleAspectFit
        mark.frame = CGRect(x:10,y:10,width:20,height:20)
        addSubview(mark)
        paint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view:LoadRing,_:UITraitCollection) in view.paint() }
    }
    required init?(coder:NSCoder) { fatalError() }
    private func paint() {
        track.strokeColor = TideTheme.ink.color.resolvedColor(with:traitCollection).withAlphaComponent(0.1).cgColor
        arc.strokeColor = TideTheme.controlAccent.color.resolvedColor(with:traitCollection).cgColor
    }
    func set(_ share:Double?,busy:Bool) { arc.strokeEnd = share ?? (busy ? 1 : 0); arc.opacity = busy || share != nil ? 1 : 0.3 }
}

/// The pointer. It is drawn on top of the page and never sent to it.
final class PagePointer:UIView {
    var scale:CGFloat = 1
    private let arrow = CAShapeLayer(), caret = CAShapeLayer(), wave = CAShapeLayer()
    private var shown = false, typing = false
    init() {
        super.init(frame:CGRect(x:0,y:0,width:2,height:2))
        isUserInteractionEnabled = false
        let path = UIBezierPath()
        for (at,point) in [(0,0),(0,17),(4.3,13.2),(7.2,19.6),(10.1,18.3),(7.3,12.1),(12.9,11.9)].enumerated() { let p = CGPoint(x:point.0,y:point.1); at == 0 ? path.move(to:p) : path.addLine(to:p) }
        path.close()
        arrow.path = path.cgPath
        arrow.lineJoin = .round
        let beam = UIBezierPath()
        beam.move(to:CGPoint(x:-3.5,y:-9)); beam.addLine(to:CGPoint(x:3.5,y:-9)); beam.move(to:CGPoint(x:0,y:-9)); beam.addLine(to:CGPoint(x:0,y:9)); beam.move(to:CGPoint(x:-3.5,y:9)); beam.addLine(to:CGPoint(x:3.5,y:9))
        caret.path = beam.cgPath
        caret.lineCap = .round
        caret.isHidden = true
        wave.path = UIBezierPath(arcCenter:.zero,radius:16,startAngle:0,endAngle:.pi * 2,clockwise:true).cgPath
        wave.opacity = 0
        for shape in [wave,arrow,caret] { layer.addSublayer(shape) }
        let accent = TideTheme.controlAccent.color.resolvedColor(with:.init(userInterfaceStyle:.light)).cgColor
        // White around it keeps it visible on any page.
        arrow.fillColor = accent; arrow.strokeColor = UIColor.white.cgColor; arrow.lineWidth = 1.6
        arrow.shadowOpacity = 0.3; arrow.shadowRadius = 3; arrow.shadowOffset = CGSize(width:0,height:1.5)
        caret.strokeColor = accent; caret.lineWidth = 2; wave.fillColor = accent
        alpha = 0
    }
    required init?(coder:NSCoder) { fatalError() }
    func show(_ on:Bool,typing:Bool) {
        if on != shown { shown = on; UIView.animate(withDuration:0.18) { self.alpha = on ? 1 : 0 } }
        guard typing != self.typing else { return }
        self.typing = typing
        CATransaction.begin(); CATransaction.setDisableActions(true)
        arrow.isHidden = typing; caret.isHidden = !typing
        CATransaction.commit()
    }
    func press() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let grow = CABasicAnimation(keyPath:"transform.scale"), fade = CABasicAnimation(keyPath:"opacity"), both = CAAnimationGroup()
        grow.fromValue = 0.2; grow.toValue = 1.3; fade.fromValue = 0.5; fade.toValue = 0
        both.animations = [grow,fade]; both.duration = 0.42; both.timingFunction = .init(name:.easeOut)
        wave.add(both,forKey:"press")
        let dip = CAKeyframeAnimation(keyPath:"transform.scale")
        dip.values = [1,0.78,1]; dip.duration = 0.24
        arrow.add(dip,forKey:"press")
    }
}

/// Says who holds the page, and passes it over.
final class HandBar:UIVisualEffectView {
    var act:(()->Void)?
    private let note = UILabel(), button = PressFeedbackButton(type:.custom)
    init() {
        super.init(effect:glassMaterial(interactive:true))
        // Glass rounds only itself. What lies on it has to be cut to the same shape.
        contentView.layer.cornerCurve = .continuous; contentView.clipsToBounds = true
        note.font = .face(forTextStyle:.subheadline)
        note.textColor = TideTheme.ink.color
        note.numberOfLines = 3
        button.titleLabel?.font = .face(forTextStyle:.subheadline)
        button.setTitleColor(TideTheme.onAccent,for:.normal)
        button.backgroundColor = TideTheme.controlAccent.color
        button.addAction(UIAction { [weak self] _ in self?.act?() },for:.touchUpInside)
        contentView.addSubview(note); contentView.addSubview(button)
    }
    required init?(coder:NSCoder) { fatalError() }
    func set(_ text:String,_ title:String) { note.text = text; button.setTitle(title,for:.normal) }
    func fit(_ width:CGFloat) -> CGSize {
        let wide = max(104,(button.titleLabel?.intrinsicContentSize.width ?? 0) + 36), empty = note.text?.isEmpty != false
        let text = empty ? .zero : note.sizeThatFits(CGSize(width:min(420,width) - wide - 40,height:200))
        let height = max(56,text.height + 24), total = empty ? wide + 12 : min(width,text.width + wide + 40)
        button.frame = CGRect(x:total - wide - 6,y:height / 2 - 22,width:wide,height:44)
        button.layer.cornerRadius = 22
        note.frame = CGRect(x:20,y:(height - text.height) / 2,width:text.width,height:text.height)
        // Words float over any website, so they bring their own ground. The button alone needs none.
        contentView.backgroundColor = empty ? .clear : TideTheme.floating.color.withAlphaComponent(UIAccessibility.isReduceTransparencyEnabled ? 1 : 0.9)
        contentView.layer.cornerRadius = min(28,height / 2)
        roundGlass(28)
        return CGSize(width:total,height:height)
    }
}
