import UIKit

/// What the button of a window offers when it is held, or when a pointer or a Pencil rests above it: pictures of where the
/// window can go, how large its content is, and the few things that are not a place.
final class SeamArrange:UIView {
    /// The part of the room a picture fills, as shares of it. The first one is the window itself.
    struct Place { let title:String, parts:[CGRect], on:Bool, act:()->Void }
    struct Line { let title:String, icon:String, on:Bool, act:()->Void }
    struct Look { let title:String, on:Bool, act:()->Void }
    struct Content { var looks:[Look] = [], rows:[(title:String,places:[Place])] = [], lines:[Line] = [], percent = 100, natural = true, scale:((Int?)->Void)? }
    private(set) var on = false { didSet { if on != oldValue { turned?(on) } } }
    var turned:((Bool)->Void)?
    /// A pointer that only passed by takes the menu away again when it leaves.
    private var loose = false, leaving:DispatchWorkItem?, anchor = CGRect.zero
    var source:CGRect { anchor }
    private let glass = UIVisualEffectView(effect:glassMaterial(interactive:true))
    private var spots:[(view:UIView,act:()->Void,stays:Bool)] = [], lit:Int?, amount = UILabel(), content = Content()
    private static let wide:CGFloat = 252, side:CGFloat = 12

    init() {
        super.init(frame:.zero)
        isHidden = true; accessibilityIdentifier = "seam.arrange"
        addSubview(glass)
        addGestureRecognizer(UIHoverGestureRecognizer(target:self,action:#selector(hover(_:))))
        let press = UILongPressGestureRecognizer(target:self,action:#selector(press(_:))); press.minimumPressDuration = 0; addGestureRecognizer(press)
        amount.font = .face(forTextStyle:.subheadline); amount.textAlignment = .center; amount.textColor = TideTheme.ink.color
    }
    required init?(coder:NSCoder) { fatalError() }
    override func accessibilityPerformEscape() -> Bool { close(); return true }

    func open(_ content:Content,from:CGRect,loose:Bool) {
        let again = on
        self.content = content; self.loose = loose; anchor = from; on = true; lit = nil
        leaving?.cancel(); isHidden = false; accessibilityViewIsModal = true
        let high = build(), wide = Self.wide * CGFloat(columns), x = min(bounds.width - wide - 8,max(8,from.midX - wide / 2)), below = from.maxY + 6
        let y = below + high < bounds.height - 8 ? below : max(8,min(bounds.height - high - 8,from.minY - high - 6))
        let end = CGRect(x:x,y:y,width:wide,height:high)
        glass.bounds.size = end.size; glass.roundGlass(26)
        // It grows out of the button that was pressed.
        let still = UIAccessibility.isReduceMotionEnabled
        glass.center = CGPoint(x:end.midX,y:end.midY); stem = CGPoint(x:min(end.maxX,max(end.minX,from.midX)) - end.midX,y:y >= from.maxY ? -high / 2 : high / 2)
        guard !again else { return }
        glass.alpha = 0; glass.transform = still ? .identity : small(0.72)
        UIView.animate(withDuration:0.28,delay:0,usingSpringWithDamping:0.86,initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState]) { self.glass.alpha = 1; self.glass.transform = .identity }
        TouchFeedback.shared.play(.expand)
        UIAccessibility.post(notification:.layoutChanged,argument:spots.first?.view)
    }
    /// Made smaller, but the side of the button stays where it is.
    private var stem = CGPoint.zero
    private func small(_ share:CGFloat) -> CGAffineTransform { CGAffineTransform(translationX:stem.x * (1 - share),y:stem.y * (1 - share)).scaledBy(x:share,y:share) }
    func close() {
        guard on else { return }
        on = false; leaving?.cancel(); accessibilityViewIsModal = false
        UIView.animate(withDuration:0.15,delay:0,options:[.curveEaseOut,.beginFromCurrentState]) { self.glass.alpha = 0; if !UIAccessibility.isReduceMotionEnabled { self.glass.transform = self.small(0.9) } } completion:{ _ in if !self.on { self.isHidden = true } }
    }

    // MARK: What is in it

    /// On a screen that is not high enough the things that are no places stand next to the places.
    private var columns = 1, names:[UIView:(label:UILabel,row:String,own:String)] = [:]
    private func build() -> CGFloat {
        for view in glass.contentView.subviews { view.removeFromSuperview() }
        spots = []; names = [:]
        let lines = CGFloat(content.lines.count) * 42, places = content.rows.reduce(0) { $0 + CGFloat(($1.places.count + 3) / 4) * 48 + 24 } + (content.looks.isEmpty ? 0 : 36 + CGFloat((content.looks.count + 1) / 2) * 40) + (content.scale == nil ? 0 : 112)
        columns = places + lines + 40 > bounds.height - 16 && bounds.width > Self.wide * 2 + 16 && !content.lines.isEmpty ? 2 : 1
        var column = 0
        let right = effectiveUserInterfaceLayoutDirection == .rightToLeft, inner = Self.wide - Self.side * 2
        var y:CGFloat = Self.side + 2
        func put(_ view:UIView,_ x:CGFloat,_ width:CGFloat,_ height:CGFloat) { let from = CGFloat(right ? columns - 1 - column : column) * Self.wide; view.frame = CGRect(x:from + (right ? Self.wide - x - width : x),y:y,width:width,height:height); glass.contentView.addSubview(view) }
        @discardableResult func words(_ text:String) -> UILabel { let label = UILabel(); label.text = text; label.font = .face(forTextStyle:.footnote); label.textColor = TideTheme.secondary.color; label.textAlignment = right ? .right : .left; label.adjustsFontSizeToFitWidth = true; label.minimumScaleFactor = 0.8; put(label,Self.side + 4,inner - 8,18); y += 22; return label }
        func rule() { let line = UIView(); line.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.1); y += 6; put(line,Self.side + 4,inner - 8,1); y += 7 }
        for row in content.rows where !row.places.isEmpty {
            let name = words(row.title)
            for (at,place) in row.places.enumerated() {
                let view = SeamGlyph(place.parts,place.on); view.accessibilityLabel = place.title
                if at > 0, at % 4 == 0 { y += 46 }
                put(view,Self.side + CGFloat(at % 4) * (inner / 4),inner / 4,44); spots.append((view,place.act,false)); names[view] = (name,row.title,place.title)
            }
            y += 50
        }
        if !content.looks.isEmpty {
            rule(); words(ComputerAgent.say("How the app looks"))
            for (at,look) in content.looks.enumerated() {
                let label = UILabel(); label.text = look.title; label.font = .face(forTextStyle:.footnote); label.textAlignment = .center; label.textColor = TideTheme.ink.color; label.adjustsFontSizeToFitWidth = true; label.minimumScaleFactor = 0.8
                label.backgroundColor = TideTheme.ink.color.withAlphaComponent(look.on ? 0.18 : 0.06); label.layer.cornerRadius = 18; label.clipsToBounds = true
                label.isAccessibilityElement = true; label.accessibilityTraits = look.on ? [.button,.selected] : .button; label.accessibilityLabel = look.title
                put(label,Self.side + CGFloat(at % 2) * (inner / 2) + 2,inner / 2 - 4,36); spots.append((label,look.act,false)); if at % 2 == 1 { y += 40 }
            }
        }
        if let scale = content.scale {
            rule(); words(ComputerAgent.say("Size of the content"))
            let now = content.percent
            func step(_ icon:String,_ name:String,_ to:Int) -> UIView { let view = UIImageView(image:glyph(icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:16,weight:.semibold))); view.contentMode = .center; view.tintColor = TideTheme.ink.color; view.isAccessibilityElement = true; view.accessibilityTraits = .button; view.accessibilityLabel = ComputerAgent.say(name); view.alpha = SeamScale.range.contains(to) ? 1 : 0.3; return view }
            let less = step("minus","Smaller",now - 5), more = step("plus","Larger",now + 5)
            put(less,Self.side,48,40); put(more,Self.side + inner - 48,48,40); put(amount,Self.side + 48,inner - 96,40)
            amount.text = "\(now) %" ; amount.isAccessibilityElement = true; amount.accessibilityTraits = .button; amount.accessibilityLabel = "\(now) %"; amount.accessibilityHint = content.natural ? nil : ComputerAgent.say("Automatic")
            amount.textColor = content.natural ? TideTheme.secondary.color : TideTheme.ink.color
            spots.append((less,{ scale(now - 5) },true)); spots.append((more,{ scale(now + 5) },true)); spots.append((amount,{ scale(nil) },true))
            y += 42
            for (at,percent) in SeamScale.steps.enumerated() {
                let label = UILabel(); label.text = "\(percent)"; label.font = .face(forTextStyle:.footnote); label.textAlignment = .center; label.textColor = TideTheme.ink.color
                label.backgroundColor = percent == now ? TideTheme.ink.color.withAlphaComponent(0.14) : .clear; label.layer.cornerRadius = 12; label.clipsToBounds = true
                label.isAccessibilityElement = true; label.accessibilityTraits = percent == now ? [.button,.selected] : .button; label.accessibilityLabel = "\(percent) %"
                put(label,Self.side + CGFloat(at) * (inner / 5) + 2,inner / 5 - 4,32); spots.append((label,{ scale(percent) },true))
            }
            y += 34
        }
        let first = y
        if columns == 2 { column = 1; y = Self.side } else if !content.lines.isEmpty { rule() }
        for line in content.lines {
            let view = UIView(), icon = UIImageView(image:glyph(line.icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:15,weight:.medium))), label = UILabel()
            icon.contentMode = .center; icon.tintColor = TideTheme.ink.color; label.text = line.title; label.font = .face(forTextStyle:.subheadline); label.textColor = TideTheme.ink.color; label.textAlignment = right ? .right : .left; label.adjustsFontSizeToFitWidth = true; label.minimumScaleFactor = 0.8
            put(view,Self.side - 4,inner + 8,42); view.layer.cornerRadius = 14; view.layer.cornerCurve = .continuous
            icon.frame = CGRect(x:right ? view.bounds.width - 36 : 4,y:0,width:32,height:42); label.frame = CGRect(x:right ? 8 : 42,y:0,width:view.bounds.width - 50,height:42)
            if line.on { let mark = UIImageView(image:glyph("checkmark",withConfiguration:UIImage.SymbolConfiguration(pointSize:13,weight:.semibold))); mark.contentMode = .center; mark.tintColor = TideTheme.controlAccent.color; mark.frame = CGRect(x:right ? 4 : view.bounds.width - 32,y:0,width:28,height:42); view.addSubview(mark); label.frame.size.width -= 28; if right { label.frame.origin.x += 28 } }
            view.addSubview(icon); view.addSubview(label); view.isAccessibilityElement = true; view.accessibilityLabel = line.title; view.accessibilityTraits = line.on ? [.button,.selected] : .button
            spots.append((view,line.act,false)); y += 42
        }
        for (at,spot) in spots.enumerated() { spot.view.accessibilityCustomActions = nil; (spot.view as? SeamGlyph)?.pressed = { [weak self] in self?.run(at) } }
        return max(first,y) + Self.side
    }

    // MARK: A finger, a pointer or a Pencil

    private func spot(_ point:CGPoint) -> Int? { let at = convert(point,to:glass.contentView); return spots.firstIndex { $0.view.frame.contains(at) } }
    private func light(_ next:Int?) {
        guard next != lit else { return }
        if let lit, spots.indices.contains(lit) { paint(spots[lit].view,false) }
        lit = next
        if let next { paint(spots[next].view,true); TouchFeedback.shared.play(.traitTick) }
    }
    private func paint(_ view:UIView,_ on:Bool) {
        // A picture says where, and the line above it says what that is called.
        if let one = view as? SeamGlyph { one.lit = on; if let name = names[view] { name.label.text = on ? name.own : name.row; name.label.textColor = on ? TideTheme.ink.color : TideTheme.secondary.color }; return }
        guard !(view is UILabel) else { view.alpha = on ? 0.6 : 1; return }
        view.backgroundColor = on ? TideTheme.ink.color.withAlphaComponent(0.14) : .clear
    }
    private func run(_ at:Int) {
        guard spots.indices.contains(at) else { return }
        let one = spots[at]
        TouchFeedback.shared.play(.traitSnap)
        if !one.stays { close() }
        one.act()
    }
    /// The same finger that opened it can go on to a place and let go there.
    func track(_ point:CGPoint) { leaving?.cancel(); loose = false; light(spot(point)) }
    func drop(_ point:CGPoint) { if let at = spot(point) { light(nil); run(at) } }
    @objc private func press(_ press:UILongPressGestureRecognizer) {
        let at = press.location(in:self)
        switch press.state {
        case .began,.changed: loose = false; leaving?.cancel(); light(spot(at))
        case .ended: light(nil); if let one = spot(at) { run(one) } else if !glass.frame.contains(at) { close() }
        default: light(nil)
        }
    }
    @objc private func hover(_ hover:UIHoverGestureRecognizer) {
        let at = hover.location(in:self)
        switch hover.state {
        case .began,.changed:
            light(spot(at))
            glass.frame.union(anchor).insetBy(dx:-10,dy:-10).contains(at) ? leaving?.cancel() : leave()
        default: light(nil); leave()
        }
    }
    private func leave() {
        guard loose, on, leaving == nil || leaving?.isCancelled == true else { return }
        let one = DispatchWorkItem { [weak self] in self?.close() }
        leaving = one; DispatchQueue.main.asyncAfter(deadline:.now() + 0.32,execute:one)
    }
    override func hitTest(_ point:CGPoint,with event:UIEvent?) -> UIView? { on ? self : nil }
    override var accessibilityElements:[Any]? { get { on ? spots.map(\.view) : [] } set {} }
}

/// A small picture of a screen with the places that would be filled.
final class SeamGlyph:UIView {
    var pressed:(()->Void)?
    var lit = false { didSet { setNeedsDisplay() } }
    private let parts:[CGRect], on:Bool
    init(_ parts:[CGRect],_ on:Bool) { self.parts = parts; self.on = on; super.init(frame:.zero); backgroundColor = .clear; isOpaque = false; isUserInteractionEnabled = false; isAccessibilityElement = true; accessibilityTraits = on ? [.button,.selected] : .button; contentMode = .redraw }
    required init?(coder:NSCoder) { fatalError() }
    override func accessibilityActivate() -> Bool { pressed?(); return pressed != nil }
    override func draw(_ rect:CGRect) {
        if lit || on { TideTheme.ink.color.withAlphaComponent(lit ? 0.14 : 0.08).setFill(); UIBezierPath(roundedRect:bounds.insetBy(dx:4,dy:1),cornerRadius:12).fill() }
        let box = CGRect(x:bounds.midX - 14,y:bounds.midY - 10.5,width:28,height:21), ink = on ? TideTheme.controlAccent.color : TideTheme.ink.color
        ink.setStroke(); let frame = UIBezierPath(roundedRect:box,cornerRadius:5); frame.lineWidth = 1.6; frame.stroke()
        let room = box.insetBy(dx:3,dy:3)
        for (at,part) in parts.enumerated().reversed() {
            // The window it is about is the solid one.
            ink.withAlphaComponent(at == 0 ? 1 : 0.45).setFill()
            let gap:CGFloat = 0.8, over = parts.dropFirst(at + 1).contains { $0.intersection(part).width > 0.02 && $0.intersection(part).height > 0.02 }
            let path = UIBezierPath(roundedRect:CGRect(x:room.minX + part.minX * room.width,y:room.minY + part.minY * room.height,width:part.width * room.width,height:part.height * room.height).insetBy(dx:parts.count > 1 ? gap : 0,dy:parts.count > 1 ? gap : 0),cornerRadius:2)
            // What lies in front keeps a thin gap to what is behind it.
            if over { path.lineWidth = 2.4; path.stroke(with:.clear,alpha:1); path.fill(with:.clear,alpha:1) }
            path.fill()
        }
    }
}
