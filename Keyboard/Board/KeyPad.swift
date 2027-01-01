import UIKit

@MainActor protocol KeyPadDelegate:AnyObject {
    func typed(_ text:String,flicked:Bool)
    func pressed(_ role:Key.Role,_ key:Key,_ view:UIView,_ event:UIEvent?)
    func deleting(_ step:Int)
    func cursor(_ offset:Int)
    func glided(_ path:[CGPoint])
    func shiftLocked()
    func feedback(_ kind:KeyPad.Feedback)
    func variants(_ key:Key) -> [String]
    var glides:Bool { get }
    var previews:Bool { get }
    var languages:Bool { get }
    /// The space bar is being pulled sideways. `done` comes once, with the speed of the finger.
    func pulled(_ distance:CGFloat,speed:CGFloat,done:Bool)
}

/// The keys. One view handles every touch, so there is no dead space between
/// two keys and a second thumb never waits for the first.
final class KeyPad:UIView {
    enum Feedback { case letter, action, remove, select, open, placed }
    weak var delegate:(any KeyPadDelegate)?
    private(set) var context:KeyPlan.Context?
    var metrics = KeyMetrics() { didSet { if metrics != oldValue { rebuild() } } }
    /// Room beside the keys when one hand types.
    var inset:(left:CGFloat,right:CGFloat) = (0,0) { didSet { setNeedsLayout() } }

    private struct Slot { let key:Key, view:KeyView, touch:CGRect }
    private var slots:[Slot] = []
    private var plan:[KeyPlan.Row] = []
    private final class Press {
        var slot:Int
        let start:CGPoint
        let began = CACurrentMediaTime()
        var timer:Timer?
        var trail:[CGPoint] = []
        var gliding = false, moving = false, pulling = false, finished = false
        var last:(x:CGFloat,at:TimeInterval) = (0,0), speed:CGFloat = 0
        var balloon:KeyBalloon?
        var steps = 0, moved = 0
        var page:KeyPage?
        init(_ slot:Int,_ start:CGPoint) { self.slot = slot; self.start = start }
    }
    private var presses:[UITouch:Press] = [:]
    private let line = CAShapeLayer()
    private var lastShift:TimeInterval = 0
    /// Every page fills the same height, so a page with fewer rows gets taller keys and nothing under them stays empty.
    private var pitch:CGFloat { plan.isEmpty || bounds.height < 60 ? metrics.pitch : (bounds.height + metrics.spacing - 3) / CGFloat(plan.count) }

    override init(frame:CGRect) {
        super.init(frame:frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        line.fillColor = nil
        line.lineCap = .round
        line.lineJoin = .round
        line.lineWidth = 7
        line.zPosition = 10
        layer.addSublayer(line)
        registerForTraitChanges([UITraitUserInterfaceStyle.self,UITraitAccessibilityContrast.self]) { (view:KeyPad,_:UITraitCollection) in view.slots.forEach { $0.view.paint() } }
    }
    required init?(coder:NSCoder) { fatalError() }

    func show(_ next:KeyPlan.Context) {
        let same = context.map { KeyPlan.rows($0).map(\.keys) } == KeyPlan.rows(next).map(\.keys) && context?.shift == next.shift && context?.enter == next.enter
        context = next
        if !same || slots.isEmpty { rebuild() }
    }
    private func rebuild() {
        guard let context else { return }
        plan = KeyPlan.rows(context)
        let keys = plan.flatMap(\.keys)
        // Views are kept between pages. Only what they show changes.
        var views = slots.map(\.view)
        while views.count > keys.count { views.removeLast().removeFromSuperview() }
        while views.count < keys.count { let view = KeyView(); addSubview(view); views.append(view) }
        for (key,view) in zip(keys,views) { view.show(key,context,metrics) }
        slots = zip(keys,views).map { Slot(key:$0,view:$1,touch:.zero) }
        setNeedsLayout()
    }
    private var old:UIView?
    /// Changes the page while the one before is still leaving. A new change takes over from wherever this one is.
    func slide(_ way:CGPoint,_ change:()->Void) {
        old?.removeFromSuperview()
        guard window != nil, !isHidden, alpha > 0.01, let copy = snapshotView(afterScreenUpdates:false) else { change(); return }
        copy.isUserInteractionEnabled = false
        copy.center = center
        copy.transform = transform
        superview?.insertSubview(copy,belowSubview:self)
        old = copy
        change()
        layoutIfNeeded()
        alpha = 0
        let still = KeyMotion.still
        transform = still ? .identity : CGAffineTransform(translationX:way.x,y:way.y)
        KeyMotion.spring(0.34,0.14) { self.transform = .identity }
        KeyMotion.fade(0.16) { self.alpha = 1 }
        KeyMotion.fade(0.13) { copy.alpha = 0; if !still { copy.transform = copy.transform.translatedBy(x:-way.x * 0.7,y:-way.y * 0.7) } } done:{ [weak self] _ in copy.removeFromSuperview(); if self?.old === copy { self?.old = nil } }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let context, !plan.isEmpty else { return }
        line.frame = bounds
        let area = bounds.inset(by:UIEdgeInsets(top:0,left:inset.left,bottom:0,right:inset.right))
        let columns = KeyPlan.columns(context), unit = (area.width - metrics.side * 2 + metrics.gap) / columns
        var at = 0
        for (y,row) in plan.enumerated() {
            var x = area.minX + metrics.side + row.indent * unit
            for (index,key) in row.keys.enumerated() {
                let width = key.width * unit
                let height = pitch * (key.tall ? 2 : 1)
                let frame = CGRect(x:x,y:CGFloat(y) * pitch,width:width - metrics.gap,height:height - metrics.spacing)
                let view = slots[at].view
                if view.bounds.size != frame.size { view.bounds.size = frame.size }
                if view.center != CGPoint(x:frame.midX,y:frame.midY) { view.center = CGPoint(x:frame.midX,y:frame.midY) }
                // The outer keys own the margin next to them.
                let left = index == 0 ? area.minX : x - metrics.gap / 2
                let right = index == row.keys.count - 1 ? area.maxX : x + width - metrics.gap / 2
                slots[at] = Slot(key:key,view:view,touch:CGRect(x:left,y:CGFloat(y) * pitch - 1,width:right - left,height:height))
                x += width
                at += 1
            }
        }
    }
    private func slot(_ point:CGPoint) -> Int? {
        if let hit = slots.firstIndex(where:{ $0.touch.contains(point) }) { return hit }
        guard bounds.insetBy(dx:-4,dy:-6).contains(point) else { return nil }
        return slots.indices.min { a,b in
            func far(_ r:CGRect) -> CGFloat { hypot(max(r.minX - point.x,0,point.x - r.maxX),max(r.minY - point.y,0,point.y - r.maxY)) }
            return far(slots[a].touch) < far(slots[b].touch)
        }
    }
    override func point(inside point:CGPoint,with event:UIEvent?) -> Bool { !isHidden && bounds.insetBy(dx:0,dy:-4).contains(point) }

    // MARK: Touches

    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent?) {
        for touch in touches {
            let point = touch.location(in:self)
            guard let index = slot(point) else { continue }
            // The next finger settles the last key, as fast typing overlaps.
            for (other,press) in presses where !press.finished && !press.gliding && !press.moving && slots[press.slot].key.isLetter { finish(other,press,event) }
            let press = Press(index,point)
            presses[touch] = press
            let key = slots[index].key
            slots[index].view.pressed = true
            switch key.role {
            case .type:
                delegate?.feedback(.letter)
                if key.flick.isEmpty { balloon(press) } else { flick(press,point) }
                if key.flick.isEmpty { after(0.42,press) { [weak self,weak press] in guard let self, let press else { return }; openVariants(press) } }
            case .space:
                delegate?.feedback(.letter)
                after(0.36,press) { [weak self,weak press] in guard let self, let press else { return }; press.moving = true; press.trail = [press.start]; delegate?.feedback(.select); dim(true) }
            case .delete:
                delegate?.feedback(.remove)
                delegate?.deleting(0)
                after(0.42,press) { [weak self,weak press] in guard let self, let press else { return }; repeatDelete(press) }
            case .page(let page) where page != .emoji && page != .clips:
                delegate?.feedback(.action)
                press.page = context?.page
                delegate?.pressed(key.role,key,slots[index].view,event)
                // Held still, the key shows what else there is instead of changing the page.
                if page == .symbols, let home = press.page { after(0.4,press) { [weak self,weak press] in
                    guard let self, let press, press.slot == index else { return }
                    press.finished = true
                    delegate?.feedback(.select)
                    delegate?.pressed(.page(home),key,slots[index].view,nil)
                    delegate?.pressed(.hand,key,slots[index].view,nil)
                } }
            case .globe, .language:
                delegate?.feedback(.action)
                if key.role == .globe { delegate?.pressed(key.role,key,slots[index].view,event); press.finished = true }
                else { after(0.4,press) { [weak self,weak press] in guard let self, let press else { return }; press.finished = true; delegate?.feedback(.select); delegate?.pressed(.hand,key,slots[press.slot].view,nil) } }
            default: delegate?.feedback(.action)
            }
        }
    }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent?) {
        for touch in touches {
            guard let press = presses[touch], !press.finished else { continue }
            let point = touch.location(in:self), key = slots[press.slot].key
            if press.moving {
                let step = Int((point.x - press.start.x) / 8.5)
                if step != press.moved { delegate?.cursor(step - press.moved); press.moved = step; delegate?.feedback(.select) }
                continue
            }
            if let balloon = press.balloon, balloon.choosing {
                if balloon.select(at:balloon.convert(point,from:self).x) { delegate?.feedback(.select) }
                continue
            }
            if !key.flick.isEmpty { flick(press,point); continue }
            if press.page != nil, let index = slot(point), index != press.slot {
                slots[press.slot].view.pressed = false
                press.slot = index
                slots[index].view.pressed = true
                continue
            }
            guard key.isLetter else {
                if key.role == .space, delegate?.languages == true, press.pulling || abs(point.x - press.start.x) > 18 {
                    if !press.pulling { press.pulling = true; press.timer?.invalidate(); delegate?.feedback(.select) }
                    let now = touch.timestamp
                    if press.last.at > 0, now > press.last.at { press.speed = press.speed * 0.4 + (point.x - press.last.x) / CGFloat(now - press.last.at) * 0.6 }
                    press.last = (point.x,now)
                    delegate?.pulled(point.x - press.start.x,speed:0,done:false)
                    continue
                }
                if key.role == .delete || key.role == .space { continue }
                if let index = slot(point), index != press.slot { slots[press.slot].view.pressed = false }
                continue
            }
            let samples = event?.coalescedTouches(for:touch) ?? [touch]
            if press.gliding { press.trail += samples.map { $0.location(in:self) }; draw(press.trail); continue }
            let far = hypot(point.x - press.start.x,point.y - press.start.y)
            if delegate?.glides == true, key.text.first?.isLetter == true, presses.count == 1, far > slots[press.slot].touch.width * 0.95 {
                press.gliding = true
                press.trail = [press.start] + samples.map { $0.location(in:self) }
                press.timer?.invalidate()
                drop(press)
                slots[press.slot].view.pressed = false
                draw(press.trail)
            } else if let index = slot(point), index != press.slot, slots[index].key.isLetter, delegate?.glides != true {
                // Without glide typing a finger may slide to the key it meant.
                slots[press.slot].view.pressed = false
                press.slot = index
                slots[index].view.pressed = true
                drop(press)
                balloon(press)
            }
        }
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent?) {
        for touch in touches { if let press = presses[touch] { finish(touch,press,event) }; presses[touch] = nil }
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent?) {
        for touch in touches {
            guard let press = presses[touch] else { continue }
            presses[touch] = nil
            if press.page != nil || press.finished || slots.isEmpty { end(press); continue }
            // The system takes touches near the edge for its own gestures. A quick tap still counts.
            if CACurrentMediaTime() - press.began < 0.18, slots.indices.contains(press.slot), slots[press.slot].key.isLetter { finish(touch,press,event) } else { end(press) }
        }
    }
    /// Lets go of everything, for when the page or the keyboard changes.
    func reset() { presses.values.forEach(end); presses.removeAll(); draw([]) }

    private func end(_ press:Press) {
        press.finished = true
        press.timer?.invalidate()
        if press.moving { dim(false) }
        if press.pulling { delegate?.pulled(0,speed:0,done:true); press.pulling = false }
        if press.gliding { draw([]) }
        drop(press)
        for slot in slots { slot.view.pressed = false }
    }
    private func finish(_ touch:UITouch,_ press:Press,_ event:UIEvent?) {
        guard !press.finished else { end(press); return }
        guard slots.indices.contains(press.slot) else { end(press); return }
        let slot = slots[press.slot], key = slot.key, chosen = press.balloon?.chosen, point = touch.location(in:self)
        if press.pulling {
            press.pulling = false
            let way = point.x - press.start.x, speed = press.speed
            end(press)
            delegate?.pulled(way,speed:speed,done:true)
            return
        }
        let gliding = press.gliding, moving = press.moving, trail = press.trail, page = press.page
        end(press)
        if moving { return }
        if gliding { delegate?.glided(trail.map(board)); return }
        if let page {
            // 123, slide to a symbol, let go: types it and returns to the letters.
            if key.role == .type { delegate?.typed(key.text,flicked:false); delegate?.pressed(.page(page),key,slot.view,event) }
            return
        }
        switch key.role {
        case .type:
            if let chosen { delegate?.typed(chosen,flicked:true) }
            else { delegate?.typed(key.text,flicked:false) }
        case .delete, .globe: break
        case .shift:
            let now = CACurrentMediaTime()
            if now - lastShift < 0.32 { delegate?.shiftLocked(); lastShift = 0 } else { lastShift = now; delegate?.pressed(.shift,key,slot.view,event) }
        default:
            guard key.role == .space || slot.touch.insetBy(dx:-14,dy:-14).contains(point) else { return }
            delegate?.pressed(key.role,key,slot.view,event)
        }
    }
    private func after(_ delay:TimeInterval,_ press:Press,_ body:@escaping ()->Void) {
        press.timer?.invalidate()
        press.timer = Timer.scheduledTimer(withTimeInterval:delay,repeats:false) { _ in MainActor.assumeIsolated { if !press.finished { body() } } }
    }
    private func repeatDelete(_ press:Press) {
        press.steps += 1
        delegate?.deleting(press.steps)
        delegate?.feedback(.remove)
        // Letters first, then whole words, a little slower so they can be read.
        after(press.steps > 18 ? 0.17 : 0.085,press) { [weak self,weak press] in guard let self, let press else { return }; repeatDelete(press) }
    }

    // MARK: Balloons

    private func balloon(_ press:Press) {
        guard delegate?.previews == true, !metrics.pad else { return }
        let slot = slots[press.slot]
        let view = KeyBalloon([slot.key.label ?? slot.key.text],over:slot.view.frame,in:bounds,metrics:metrics)
        addSubview(view)
        view.arrive()
        press.balloon = view
    }
    private func openVariants(_ press:Press) {
        let slot = slots[press.slot], options = delegate?.variants(slot.key) ?? []
        guard options.count > 0 else { return }
        drop(press)
        let view = KeyBalloon([slot.key.text] + options,over:slot.view.frame,in:bounds,metrics:metrics,choosing:true)
        addSubview(view)
        view.arrive()
        press.balloon = view
        delegate?.feedback(.select)
    }
    private func flick(_ press:Press,_ point:CGPoint) {
        let slot = slots[press.slot], dx = point.x - press.start.x, dy = point.y - press.start.y
        var at = 0
        if hypot(dx,dy) > 16 { at = abs(dx) > abs(dy) ? (dx < 0 ? 1 : 3) : (dy < 0 ? 2 : 4) }
        let options = [slot.key.text] + slot.key.flick
        if at >= options.count { at = 0 }
        if press.balloon == nil {
            let view = KeyBalloon([options[at]],over:slot.view.frame,in:bounds,metrics:metrics)
            view.chosen = at == 0 ? nil : options[at]
            addSubview(view)
            press.balloon = view
        } else if press.balloon?.shown != options[at] {
            press.balloon?.replace(options[at])
            press.balloon?.chosen = at == 0 ? nil : options[at]
            delegate?.feedback(.select)
        }
    }
    private func drop(_ press:Press) { press.balloon?.leave(); press.balloon = nil }

    /// While the cursor moves the letters step back, as on the system keyboard.
    private func dim(_ on:Bool) {
        UIView.animate(withDuration:0.18,delay:0,options:[.beginFromCurrentState,.allowUserInteraction]) { self.slots.forEach { $0.view.faded = on } }
    }

    // MARK: Glide

    private func draw(_ trail:[CGPoint]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard trail.count > 1 else { line.path = nil; return }
        let path = UIBezierPath()
        let recent = trail.suffix(60)
        path.move(to:recent.first!)
        for (a,b) in zip(recent,recent.dropFirst()) { path.addQuadCurve(to:CGPoint(x:(a.x + b.x) / 2,y:(a.y + b.y) / 2),controlPoint:a) }
        line.strokeColor = KeyInk.accent.withAlphaComponent(0.8).cgColor
        line.path = path.cgPath
    }
    /// From points on screen to key widths, the scale the decoder thinks in.
    private func board(_ point:CGPoint) -> CGPoint {
        guard let context else { return .zero }
        let columns = KeyPlan.columns(context)
        let unit = (bounds.width - inset.left - inset.right - metrics.side * 2 + metrics.gap) / columns
        let widest = CGFloat((context.mode.input.rows ?? []).map(\.count).max() ?? 10)
        let top = context.numberRow ? pitch : 0
        return CGPoint(x:(point.x - inset.left - metrics.side + metrics.gap / 2) / unit - 0.5 - (columns - widest) / 2,
                       y:((point.y - top + metrics.spacing / 2) / pitch - 0.5) * 1.3)
    }
    override var accessibilityElements:[Any]? { get { slots.map(\.view) } set {} }
    func activate(_ view:KeyView) -> Bool {
        guard let slot = slots.first(where:{ $0.view === view }) else { return false }
        switch slot.key.role {
        case .type: delegate?.typed(slot.key.text,flicked:false)
        case .delete: delegate?.deleting(0)
        default: delegate?.pressed(slot.key.role,slot.key,view,nil)
        }
        return true
    }
}

/// One key: its letter and nothing else, until a finger is on it.
final class KeyView:UIView {
    private let label = UILabel(), hint = UILabel(), icon = UIImageView(), light = CAGradientLayer()
    private var key = Key(), strong = false, lit = false
    var pressed = false { didSet { if pressed != oldValue { paint(); sink() } } }
    var faded = false { didSet { label.alpha = faded ? 0 : 1; icon.alpha = faded ? 0 : 1; hint.alpha = faded ? 0 : 1 } }

    init() {
        super.init(frame:.zero)
        isUserInteractionEnabled = false
        layer.shadowOffset = CGSize(width:0,height:1)
        layer.shadowRadius = 0.4
        layer.shadowOpacity = 1
        light.cornerCurve = .continuous
        layer.addSublayer(light)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.5
        label.baselineAdjustment = .alignCenters
        hint.textAlignment = .center
        icon.contentMode = .center
        for view in [label,hint,icon] { addSubview(view) }
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
    }
    required init?(coder:NSCoder) { fatalError() }

    func show(_ key:Key,_ context:KeyPlan.Context,_ metrics:KeyMetrics) {
        self.key = key
        light.cornerRadius = metrics.radius
        strong = key.role == .enter && [.go,.search,.send,.done,.join,.google,.yahoo,.route].contains(context.enter)
        lit = key.role == .shift && context.shift != .off
        var glyph = key.glyph, text = key.label ?? key.text
        if key.role == .shift { glyph = context.shift == .locked ? .shiftLock : context.shift == .once ? .shiftOn : .shift }
        if key.role == .enter {
            let word = switch context.enter {
            case .search, .google, .yahoo: "Search"
            case .go, .route: "Go"
            case .join: "Join"
            case .next: "Next"
            case .continue: "Continue"
            case .send: "Send"
            case .done: "Done"
            default: "return"
            }
            text = KeyWords.say(word)
        }
        let size:CGFloat = switch key.role {
        case .type: !key.flick.isEmpty ? 22 : text.count > 1 ? 16 : metrics.letter
        case .space: 15
        case .language: 17
        default: text.count > 2 ? 14.5 : 16
        }
        var picture = glyph?.image(metrics.pad ? 26 : metrics.landscape ? 20 : 23)
        if picture == nil, text.count == 1 {
            // Letters that fill a square sit by their own ink. Latin letters share a line, so they stay text.
            if let tone = KeyGlyph.tone(text) { picture = tone.image(size) }
            else if let first = text.unicodeScalars.first, first.value > 0x2E7F { picture = KeyLetter.image(text,size:key.role == .type ? size - 1.5 : size,language:context.mode.region) }
        }
        if picture != nil { text = "" }
        label.text = text
        label.font = .systemFont(ofSize:size,weight:.regular)
        icon.image = picture
        hint.text = key.hint
        hint.font = .systemFont(ofSize:9.5,weight:.medium)
        hint.isHidden = key.hint == nil
        accessibilityIdentifier = "key." + (key.role == .type ? key.text : "\(key.role)")
        accessibilityLabel = name(context)
        accessibilityTraits = lit ? [.keyboardKey,.selected] : .keyboardKey
        paint()
        setNeedsLayout()
    }
    private func name(_ context:KeyPlan.Context) -> String {
        switch key.role {
        case .type, .modify: key.text
        case .shift: KeyWords.say("Shift")
        case .delete: KeyWords.say("Delete")
        case .space: KeyWords.say("Space")
        case .enter: KeyWords.say("Return")
        case .page(.emoji): KeyWords.say("Emoji")
        case .page(.clips): KeyWords.say("Clipboard and phrases")
        case .page(.symbols): KeyWords.say("Numbers and symbols")
        case .page(.more): KeyWords.say("More symbols")
        case .page: KeyWords.say("Letters")
        case .globe: KeyWords.say("Next keyboard")
        case .language, .hand: KeyWords.say("Next language")
        case .dismiss: KeyWords.say("Hide keyboard")
        }
    }
    private func sink() {
        guard !KeyMotion.still else { return }
        let to = pressed ? CGAffineTransform(translationX:0,y:1.2).scaledBy(x:key.role == .space ? 0.985 : 0.945,y:0.945) : .identity
        KeyMotion.spring(pressed ? 0.09 : 0.36,pressed ? 0 : 0.36) { self.transform = to }
        CATransaction.begin()
        CATransaction.setAnimationDuration(pressed ? 0.05 : 0.22)
        layer.shadowOpacity = pressed ? 0.25 : 1
        CATransaction.commit()
    }
    func paint() {
        let plain = key.role == .type || key.role == .space || key.role == .modify
        // Someone who asked for more contrast or button shapes gets every key outlined again.
        let grounded = key.role == .space || key.role == .enter || traitCollection.accessibilityContrast == .high || UIAccessibility.buttonShapesEnabled
        var high = grounded ? key.role == .space ? KeyInk.letter : KeyInk.action : .clear, low = high
        if strong { high = KeyInk.strong; low = KeyInk.strong }
        if lit { high = KeyInk.letter; low = high }
        if pressed { high = strong ? KeyInk.strong.withAlphaComponent(0.72) : plain ? KeyInk.pressed : KeyInk.letter; low = high }
        let ink = strong ? KeyInk.onStrong : KeyInk.text
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        light.colors = [high.resolvedColor(with:traitCollection).cgColor,low.resolvedColor(with:traitCollection).cgColor]
        layer.shadowColor = UIColor.clear.cgColor
        light.borderWidth = traitCollection.accessibilityContrast == .high ? 1 : 0
        light.borderColor = KeyInk.quiet.resolvedColor(with:traitCollection).cgColor
        CATransaction.commit()
        label.textColor = key.role == .space ? KeyInk.quiet : ink
        hint.textColor = KeyInk.quiet
        icon.tintColor = ink
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        light.frame = bounds
        // Only the lower edge throws a shadow, so clear keys do not turn grey.
        let edge = UIBezierPath(roundedRect:bounds,cornerRadius:light.cornerRadius)
        edge.append(UIBezierPath(roundedRect:bounds.offsetBy(dx:0,dy:-1),cornerRadius:light.cornerRadius).reversing())
        layer.shadowPath = edge.cgPath
        CATransaction.commit()
        label.frame = bounds.insetBy(dx:3,dy:0)
        hint.frame = CGRect(x:0,y:3,width:bounds.width,height:11)
        icon.frame = bounds.offsetBy(dx:0,dy:hint.isHidden ? 0 : 5)
    }
    override func accessibilityActivate() -> Bool { (superview as? KeyPad)?.activate(self) ?? false }
}

/// A letter as a drawing, placed by the middle of its ink. Fonts for square scripts leave uneven room around their letters.
@MainActor enum KeyLetter {
    private static var made:[String:UIImage] = [:]
    static func image(_ text:String,size:CGFloat,language:String) -> UIImage? {
        let key = "\(text) \(size) \(language)"
        if let known = made[key] { return known }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string:text,attributes:[.font:UIFont.systemFont(ofSize:size),NSAttributedString.Key(kCTLanguageAttributeName as String):language]))
        let ink = CTLineGetBoundsWithOptions(line,.useGlyphPathBounds)
        guard ink.width > 0, ink.height > 0 else { return nil }
        let box = CGSize(width:max(size,ceil(ink.width) + 2),height:max(size,ceil(ink.height) + 2))
        // Marks such as 。 and 、 hang in a corner on purpose; pulling them all the way in would look wrong.
        let small = ink.width < size * 0.45 && ink.height < size * 0.45
        let image = UIGraphicsImageRenderer(size:box).image { context in
            let c = context.cgContext
            c.translateBy(x:0,y:box.height)
            c.scaleBy(x:1,y:-1)
            c.textPosition = CGPoint(x:box.width / 2 - ink.midX,y:box.height / 2 - ink.midY - (small && "，。、".contains(text) ? size * 0.1 : 0))
            CTLineDraw(line,c)
        }.withRenderingMode(.alwaysTemplate)
        if made.count > 260 { made.removeAll() }
        made[key] = image
        return image
    }
}

/// The key swelling upward with its letter, or with the row of its variants.
final class KeyBalloon:UIView {
    let choosing:Bool
    var chosen:String?
    private(set) var shown:String
    private var labels:[UILabel] = []
    private let mark = UIView(), shape = CAShapeLayer()
    private var options:[String]
    /// From the finger to the letter that is lit first. The finger has to travel to change it, a tremble is not enough.
    private var reach:CGFloat = 0
    private var home:CGFloat = 0
    /// A long row beside a key near the edge: the finger has less room than the row, so each step counts for more.
    private var pace:(left:CGFloat,right:CGFloat) = (1,1)

    init(_ list:[String],over key:CGRect,in area:CGRect,metrics:KeyMetrics,choosing:Bool = false) {
        options = list
        self.choosing = choosing
        shown = options[0]
        chosen = nil
        super.init(frame:.zero)
        isUserInteractionEnabled = false
        let cell = max(40,key.width + (choosing ? 4 : 22)), high = max(46,min(56,key.height + 6))
        let wide = min(area.width - 8,cell * CGFloat(options.count) + (choosing ? 10 : 0))
        // Opens toward the side with room.
        var x = key.midX - (choosing ? cell / 2 + 5 : wide / 2)
        // Toward the left the row is turned round, so the usual letters stay by the finger.
        let turned = choosing && x + wide > area.maxX - 3 && key.midX > area.midX
        if turned { options.reverse() }
        if x + wide > area.maxX - 3 { x = turned ? key.midX + cell / 2 + 5 - wide : area.maxX - 3 - wide }
        x = max(area.minX + 3,min(x,area.maxX - 3 - wide))
        // The system cuts off everything above the keyboard.
        let head = CGRect(x:x,y:max(2 - metrics.bar,key.minY - high - 5),width:wide,height:high)
        frame = head.union(key)
        let top = head.offsetBy(dx:-frame.minX,dy:-frame.minY), foot = key.offsetBy(dx:-frame.minX,dy:-frame.minY)
        shape.path = Self.outline(top,foot,radius:metrics.radius)
        shape.shadowPath = shape.path
        shape.shadowColor = UIColor.black.cgColor
        shape.shadowOpacity = 0.2
        shape.shadowRadius = 7
        shape.shadowOffset = CGSize(width:0,height:2)
        layer.addSublayer(shape)
        layer.zPosition = 20
        // Grows out of the key. Moving the anchor moves the view, so its place is read first.
        let floor = frame.maxY
        layer.anchorPoint = CGPoint(x:foot.midX / bounds.width,y:1)
        layer.position = CGPoint(x:key.midX,y:floor)
        mark.backgroundColor = KeyInk.strong
        mark.layer.cornerRadius = metrics.radius - 2
        mark.layer.cornerCurve = .continuous
        mark.isHidden = !choosing
        addSubview(mark)
        let each = (wide - (choosing ? 10 : 0)) / CGFloat(options.count)
        for (index,text) in options.enumerated() {
            let label = UILabel(frame:CGRect(x:top.minX + (choosing ? 5 : 0) + CGFloat(index) * each,y:top.minY,width:each,height:high))
            label.text = text
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            label.font = .systemFont(ofSize:choosing ? 23 : 32,weight:.regular)
            label.textColor = KeyInk.text
            addSubview(label)
            labels.append(label)
        }
        if choosing {
            let first = options.firstIndex(of:list[list.count > 1 ? 1 : 0]) ?? 0
            chosen = options[first]
            home = foot.midX
            reach = labels[first].center.x - home
            pace = (max(1,(labels[first].center.x - labels[0].center.x) / max(20,key.midX - area.minX - 14)),
                max(1,(labels[labels.count - 1].center.x - labels[first].center.x) / max(20,area.maxX - 14 - key.midX)))
            light(first)
        }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func didMoveToWindow() { super.didMoveToWindow(); shape.fillColor = KeyInk.balloon.resolvedColor(with:traitCollection).cgColor }
    func arrive() {
        guard !KeyMotion.still else { return }
        transform = CGAffineTransform(scaleX:0.82,y:0.6)
        KeyMotion.spring(choosing ? 0.3 : 0.16,choosing ? 0.2 : 0.1) { self.transform = .identity }
    }
    /// The last letter fades while the next one is already up, so fast typing reads as one movement.
    func leave() {
        layer.zPosition = 19
        KeyMotion.fade(choosing ? 0.14 : 0.1) { self.alpha = 0; if !KeyMotion.still { self.transform = CGAffineTransform(scaleX:0.94,y:0.86) } } done:{ _ in self.removeFromSuperview() }
    }
    private static func outline(_ t:CGRect,_ k:CGRect,radius r:CGFloat) -> CGPath {
        let path = UIBezierPath(), R = r + 4, bend = max(4,k.minY - t.maxY + 8)
        path.move(to:CGPoint(x:t.minX + R,y:t.minY))
        path.addLine(to:CGPoint(x:t.maxX - R,y:t.minY))
        path.addQuadCurve(to:CGPoint(x:t.maxX,y:t.minY + R),controlPoint:CGPoint(x:t.maxX,y:t.minY))
        func side(_ edge:CGFloat,_ key:CGFloat,_ sign:CGFloat,down:Bool) {
            // sign is 1 on the right side.
            let far = (edge - key) * sign > 26
            let a = CGPoint(x:edge,y:t.maxY - R), b = CGPoint(x:edge - R * sign,y:t.maxY), c = CGPoint(x:key + R * sign,y:t.maxY), d = CGPoint(x:key,y:t.maxY + bend)
            if down {
                path.addLine(to:a)
                if far { path.addQuadCurve(to:b,controlPoint:CGPoint(x:edge,y:t.maxY)); path.addLine(to:c); path.addQuadCurve(to:d,controlPoint:CGPoint(x:key,y:t.maxY)) }
                else { path.addCurve(to:d,controlPoint1:CGPoint(x:edge,y:t.maxY),controlPoint2:CGPoint(x:key,y:t.maxY)) }
            } else {
                path.addLine(to:d)
                if far { path.addQuadCurve(to:c,controlPoint:CGPoint(x:key,y:t.maxY)); path.addLine(to:b); path.addQuadCurve(to:a,controlPoint:CGPoint(x:edge,y:t.maxY)) }
                else { path.addCurve(to:a,controlPoint1:CGPoint(x:key,y:t.maxY),controlPoint2:CGPoint(x:edge,y:t.maxY)) }
            }
        }
        side(t.maxX,k.maxX,1,down:true)
        path.addLine(to:CGPoint(x:k.maxX,y:k.maxY - r))
        path.addQuadCurve(to:CGPoint(x:k.maxX - r,y:k.maxY),controlPoint:CGPoint(x:k.maxX,y:k.maxY))
        path.addLine(to:CGPoint(x:k.minX + r,y:k.maxY))
        path.addQuadCurve(to:CGPoint(x:k.minX,y:k.maxY - r),controlPoint:CGPoint(x:k.minX,y:k.maxY))
        side(t.minX,k.minX,-1,down:false)
        path.addLine(to:CGPoint(x:t.minX,y:t.minY + R))
        path.addQuadCurve(to:CGPoint(x:t.minX + R,y:t.minY),controlPoint:CGPoint(x:t.minX,y:t.minY))
        path.close()
        return path.cgPath
    }
    private func light(_ index:Int) {
        let to = labels[index].frame.insetBy(dx:1,dy:5)
        if mark.frame.isEmpty { mark.frame = to } else { KeyMotion.spring(0.22,0.16) { self.mark.frame = to } }
        for (at,label) in labels.enumerated() { label.textColor = at == index ? KeyInk.onStrong : KeyInk.text }
    }
    func replace(_ text:String) { shown = text; labels.first?.text = text }
    /// True when the choice changed.
    func select(at finger:CGFloat) -> Bool {
        let moved = finger - home, x = home + reach + moved * (moved < 0 ? pace.left : pace.right)
        guard let index = labels.indices.min(by:{ abs(labels[$0].center.x - x) < abs(labels[$1].center.x - x) }), options[index] != chosen else { return false }
        chosen = options[index]
        light(index)
        return true
    }
}
