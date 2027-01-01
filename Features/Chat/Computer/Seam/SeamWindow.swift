import UIKit

/// A window of a program as a native one: its head, its buttons and its edges are drawn here, its content comes from the computer.
final class SeamWindow:UIView {
    enum Deed { case close, hide, spot(SeamPlan.Spot), float, touched, flip }
    let id:UInt32
    private(set) var info:SeamInfo
    /// Where the person put it, in which room, and where that is shown now.
    struct Anchor { let frame:CGRect, room:CGRect, shown:CGRect }
    var anchor:Anchor?
    var spot = SeamPlan.Spot.large { didSet { if (spot == .full) != (oldValue == .full) { dress(); setNeedsLayout() } } }
    /// Where it goes back to when it no longer fills everything.
    var before:CGRect?
    /// Pixels of the program in one point.
    var each:CGFloat = 2
    /// Set for this program only, instead of what holds for all of them.
    var scale = SeamScale()
    /// What the computer enlarged everything with when this was opened, and the name it is remembered by.
    var born = 2, name = ""
    /// It lies on another desktop. It goes on there, and nothing of it is drawn.
    var elsewhere = false
    /// It stands small at the side of the stage. The program knows nothing of it and keeps its size.
    var shelved = false { didSet { if shelved != oldValue { dress(); setNeedsLayout() } } }
    /// The stage says where it is, not its frame.
    var posed = false
    var absent:Bool { isHidden || shelved }
    /// How round its corners are although it fills the room: a window gets its corners while it leaves, not all at once.
    private var soft:CGFloat = 0 { didSet { if soft != oldValue { box.layer.cornerRadius = corner } } }
    private var corner:CGFloat { plain || spot == .full ? 20 * soft : 20 }
    func stand(_ pose:StagePose) {
        layer.position = CGPoint(x:pose.x,y:pose.y); layer.transform = pose.transform; soft = min(1,max(0,(1 - pose.share) * 7))
        if shelved, alive { alpha = pose.alpha }
    }
    /// Back in the room, where its frame says everything again.
    func rest() { posed = false; layer.transform = CATransform3DIdentity; soft = 0; center = CGPoint(x:goal.midX,y:goal.midY) }
    /// Which desktop, and nothing for one that is on all of them.
    var space:UUID?
    /// While an edge is pulled its picture is stretched. The program only draws anew when the hand rests.
    var pulled = false { didSet { if pulled != oldValue { if !pulled, last != .zero { surface.bounds.size = CGSize(width:last.width / each,height:last.height / each) }; seat() } } }
    private var last = CGSize.zero
    /// The frame it is going to, whatever an animation shows right now.
    private(set) var goal = CGRect.zero
    var act:((Deed)->Void)?, dragged:((UIPanGestureRecognizer)->Void)?, menu:((CGRect,Bool)->SeamArrange?)?
    var picture:UIImage? { didSet { icon.image = picture; icon.isHidden = picture == nil; bar.setNeedsLayout() } }
    /// Alone and as large as possible it needs no edge of its own.
    var plain = false { didSet { if plain != oldValue { dress() } } }
    var front = false { didSet { if front != oldValue { dress() } } }
    private let box = UIView(), bar = Head(), pane = UIView(), icon = UIImageView(), title = UILabel(), place = UILabel(), knobs = UIView(), veil = UIView(), near = CALayer()
    private let less = SeamWindow.button("window.hide"), way = SeamWindow.button("window.grow"), close = SeamWindow.button("window.close")
    /// The head also takes the tools of the program, where there is room for both.
    final class Head:UIView { var laid:(()->Void)?; override func layoutSubviews() { super.layoutSubviews(); laid?() } }
    let surface:SeamSurface
    private(set) var alive = false
    /// The controls of this device for what is in it, when the program says what that is.
    var mount:NativeMount? { didSet { if let mount { box.insertSubview(mount,belowSubview:bar); mount.head = roomy ? bar : nil }; setNeedsLayout() } }
    var came:(()->Void)?

    init(_ info:SeamInfo,_ screen:SeamScreen) {
        self.info = info; id = info.id
        surface = SeamSurface(clear:false) { [weak screen, id = info.id] in screen?.picture(id) }
        super.init(frame:.zero)
        layer.shadowColor = UIColor.black.cgColor; near.shadowColor = UIColor.black.cgColor; layer.addSublayer(near)
        box.clipsToBounds = true; box.layer.cornerCurve = .continuous; pane.clipsToBounds = true
        pane.backgroundColor = TideTheme.floating.color
        addSubview(box); box.addSubview(pane); pane.addSubview(surface); box.addSubview(bar); veil.isUserInteractionEnabled = false; box.addSubview(veil); knobs.layer.cornerCurve = .continuous; knobs.isUserInteractionEnabled = false
        for (label,style) in [(title,UIFont.TextStyle.subheadline),(place,.footnote)] { label.font = .face(forTextStyle:style); label.adjustsFontForContentSizeCategory = true; label.maximumContentSizeCategory = .extraExtraLarge; label.lineBreakMode = .byTruncatingMiddle }; place.textColor = TideTheme.secondary.color
        icon.contentMode = .scaleAspectFit; icon.isHidden = true; icon.clipsToBounds = true; icon.layer.cornerRadius = 5; icon.layer.cornerCurve = .continuous
        for view in [icon,title,place,knobs,less,way,close] as [UIView] { bar.addSubview(view) }
        bar.laid = { [weak self] in self?.seatHead() }
        for (button,name) in [(less,"Put away"),(way,"Arrange the window"),(close,"Close")] { button.accessibilityLabel = name == "Close" ? L10n.string(name,table:.common) : ComputerAgent.say(name) }
        less.addAction(UIAction { [weak self] _ in self?.act?(.hide) },for:.touchUpInside); close.addAction(UIAction { [weak self] _ in self?.act?(.close) },for:.touchUpInside)
        way.accessibilityIdentifier = "seam.way"
        way.addAction(UIAction { [weak self] _ in self?.act?(.flip) },for:.touchUpInside)
        way.accessibilityCustomActions = [UIAccessibilityCustomAction(name:ComputerAgent.say("Arrange the window")) { [weak self] _ in self?.offer(false); return true }]
        let hold = UILongPressGestureRecognizer(target:self,action:#selector(hold(_:))); hold.minimumPressDuration = 0.32; way.addGestureRecognizer(hold)
        way.addGestureRecognizer(UIHoverGestureRecognizer(target:self,action:#selector(hover(_:))))
        let twice = UITapGestureRecognizer(target:self,action:#selector(flip)), once = UITapGestureRecognizer(target:self,action:#selector(touch)), pan = UIPanGestureRecognizer(target:self,action:#selector(drag(_:)))
        let rest = UILongPressGestureRecognizer(target:self,action:#selector(press(_:))); rest.minimumPressDuration = 0.4
        twice.numberOfTapsRequired = 2; for one in [twice,once,pan,rest] { bar.addGestureRecognizer(one) }
        bar.accessibilityIdentifier = "seam.head"; isAccessibilityElement = false
        surface.shown = { [weak self] size in guard let self else { return }; last = size; if pulled { pulled = false }; surface.bounds.size = CGSize(width:size.width / each,height:size.height / each); seat(); if !alive { alive = true; came?() } }
        read(info); dress()
    }
    required init?(coder:NSCoder) { fatalError() }
    private static func button(_ name:String) -> PressFeedbackButton {
        let button = PressFeedbackButton(type:.custom)
        button.setImage(glyph(name,withConfiguration:UIImage.SymbolConfiguration(pointSize:15,weight:.medium)),for:.normal)
        button.tintColor = TideTheme.ink.color; button.imageView?.contentMode = .scaleAspectFit
        button.isPointerInteractionEnabled = true
        return button
    }
    /// What the program is called, for a window whose own title is only an address.
    var called = "" { didSet { if called != oldValue { read(info) } } }
    /// The title for people, wherever this window is named.
    var words:String { ComputerAgent.say(WindowName.read(info.title,program:info.program,name:called).title) }
    func read(_ next:SeamInfo) {
        info = next; let words = WindowName.read(next.title,program:next.program,name:called)
        // Where it is shown is a name of ours. A path is the computer's.
        let main = ComputerAgent.say(words.title); title.text = main + (words.edited ? " •" : ""); place.text = words.place == words.title ? "" : words.place ?? ""; bar.accessibilityLabel = main
        turns = !(next.fixed || next.dialog); hides = !(next.dialog || next.over != 0); bar.setNeedsLayout(); setNeedsLayout()
    }
    func moved(_ frame:CGRect) { info.frame = frame }
    /// What this window can do, whether or not there is room for the button.
    private var turns = true, hides = true
    @objc private func flip() { guard turns else { return }; act?(.flip) }
    /// A tap goes between the whole screen and a window. Everything else is in a menu of its own.
    private var offered:SeamArrange?, soon:DispatchWorkItem?
    private func offer(_ loose:Bool) { let from:UIView = way.isHidden ? icon.isHidden ? title : icon : way; offered = menu?(from.convert(from.bounds,to:superview),loose) }
    /// Without room for its button the arrangement is behind a finger that rests on the name.
    @objc private func press(_ press:UILongPressGestureRecognizer) { if press.state == .began, turns, way.isHidden { TouchFeedback.shared.play(.expand); offer(false) } else if let offered, way.isHidden { press.state == .changed ? offered.track(press.location(in:offered)) : press.state == .ended ? offered.drop(press.location(in:offered)) : () } }
    @objc private func hold(_ press:UILongPressGestureRecognizer) {
        switch press.state {
        case .began: soon?.cancel(); offer(false)
        case .changed: if let offered { let at = press.location(in:offered); if !way.bounds.insetBy(dx:-6,dy:-6).contains(press.location(in:way)) { offered.track(at) } }
        case .ended: if let offered { offered.drop(press.location(in:offered)) }
        default: break
        }
    }
    @objc private func hover(_ hover:UIHoverGestureRecognizer) {
        switch hover.state {
        case .began: soon?.cancel(); let one = DispatchWorkItem { [weak self] in self?.offer(true) }; soon = one; DispatchQueue.main.asyncAfter(deadline:.now() + 0.42,execute:one)
        case .ended,.cancelled: soon?.cancel()
        default: break
        }
    }
    @objc private func touch() { act?(.touched) }
    @objc private func drag(_ pan:UIPanGestureRecognizer) { dragged?(pan) }

    /// The head goes away when the program itself asked for the whole screen, as a film does. Otherwise there is always a way back.
    private var top:CGFloat { info.full || info.splash || solo && !info.dialog && info.over == 0 ? 0 : SeamPlan.bar }
    var head:CGFloat { top + (mount?.strip ?? 0) }
    /// The system has put a frame around it already.
    var solo = false
    /// What the program has of it, in the field.
    var content:CGRect { CGRect(x:goal.minX,y:goal.minY + head,width:goal.width,height:max(0,goal.height - head)) }
    func aim(_ frame:CGRect) { goal = frame; if !posed { center = CGPoint(x:frame.midX,y:frame.midY) }; bounds.size = frame.size; layoutSubviews() }
    private func seat() {
        if pulled, pane.bounds.width > 0 { surface.frame = pane.bounds; return }
        surface.bounds.size = surface.bounds.size == .zero ? pane.bounds.size : surface.bounds.size; surface.center = CGPoint(x:surface.bounds.width / 2,y:surface.bounds.height / 2) }
    /// The picture in points changes with the pixels a point holds, even before the program has drawn anew.
    func resize(_ each:CGFloat) { guard each != self.each else { return }; let size = surface.bounds.size, share = self.each / each; self.each = each; surface.bounds.size = CGSize(width:size.width * share,height:size.height * share); seat() }
    private func dress() {
        let bare = plain || spot == .full, dark = traitCollection.userInterfaceStyle == .dark
        box.layer.cornerRadius = corner
        // One shadow says how high it floats, a close one where it touches. The window in front floats higher, and that is all
        // that has to change: the others stay as bright as they are.
        layer.shadowOpacity = shelved ? 0.34 : bare ? 0 : front ? 0.26 : 0.12; layer.shadowRadius = front ? 30 : 14; layer.shadowOffset = CGSize(width:0,height:front ? 16 : 6)
        near.shadowOpacity = bare ? 0 : front ? 0.16 : 0.1; near.shadowRadius = 3; near.shadowOffset = CGSize(width:0,height:1)
        // On a dark ground a shadow says nothing, so there a breath of light runs along the edge.
        box.layer.borderWidth = bare || !dark ? 0 : 1; box.layer.borderColor = UIColor.white.withAlphaComponent(front ? 0.1 : 0.06).cgColor
        way.setImage(glyph(spot == .full ? "window.shrink" : "window.grow",withConfiguration:UIImage.SymbolConfiguration(pointSize:15,weight:.medium)),for:.normal)
        way.accessibilityLabel = ComputerAgent.say(spot == .full ? "Float freely" : "Full screen")
        title.textColor = front ? TideTheme.ink.color : TideTheme.secondary.color; icon.alpha = front ? 1 : 0.75
        for one in [less,way,close] { one.tintColor = front ? TideTheme.ink.color : TideTheme.secondary.color }
        knobs.backgroundColor = TideTheme.ink.color.withAlphaComponent(front ? 0.07 : 0); bar.backgroundColor = TideTheme.floating.color
        veil.backgroundColor = shelved ? UIColor.white.withAlphaComponent(0.05) : TideTheme.paper.color.withAlphaComponent(front || bare ? 0 : 0.14)
    }
    override func traitCollectionDidChange(_ last:UITraitCollection?) { super.traitCollectionDidChange(last); dress() }
    /// Wide enough for the name, the tools and the buttons in one line.
    private var roomy:Bool { top > 0 && !info.dialog && (bounds.width >= 620 || mount?.slim == true) }
    override func layoutSubviews() {
        super.layoutSubviews()
        let wide = bounds.width, top = top
        if let mount, (mount.head != nil) != roomy { mount.head = roomy ? bar : nil }
        let head = head
        box.frame = bounds; veil.frame = bounds; bar.frame = CGRect(x:0,y:0,width:wide,height:SeamPlan.bar); bar.alpha = top > 0 ? 1 : 0; bar.isUserInteractionEnabled = top > 0
        mount?.frame = CGRect(x:0,y:top,width:wide,height:max(0,bounds.height - top))
        pane.frame = CGRect(x:0,y:head,width:wide,height:max(0,bounds.height - head))
        seat()
        let path = layer.shadowOpacity > 0 ? UIBezierPath(roundedRect:bounds,cornerRadius:20).cgPath : nil
        layer.shadowPath = path; near.shadowPath = path
    }
    private func seatHead() {
        let wide = bar.bounds.width, high = SeamPlan.bar, right = effectiveUserInterfaceLayoutDirection == .rightToLeft
        func put(_ view:UIView,_ x:CGFloat,_ width:CGFloat,_ y:CGFloat,_ height:CGFloat) { let to = CGRect(x:right ? wide - x - width : x,y:y,width:max(0,width),height:height); if view.frame != to { view.frame = to } }
        // The name comes first. In a narrow window the buttons go one after the other, and closing stays.
        let lead:CGFloat = icon.isHidden ? 18 : 44, name = min(120,ceil(title.intrinsicContentSize.width)), spare = wide - lead - 20 - 38
        way.isHidden = !turns || spare < min(name,64) + 38; less.isHidden = !hides || spare < name + (turns ? 76 : 38)
        title.lineBreakMode = wide < 340 ? .byTruncatingTail : .byTruncatingMiddle
        var end = wide - 8
        for one in [close,way,less] where !one.isHidden { end -= 38; put(one,end,38,1,high - 2) }
        put(knobs,end,wide - 8 - end,6,high - 12); knobs.layer.cornerRadius = (high - 12) / 2
        let start = lead; put(icon,14,22,(high - 22) / 2,22)
        for one in [title,place] { one.textAlignment = right ? .right : .left }
        guard let tools = mount?.tools else {
            let room = end - start - 12, own = min(room,ceil(title.intrinsicContentSize.width)); title.isHidden = false; put(title,start,own,0,high)
            let left = room - own - 10; place.isHidden = left < 60 || place.text?.isEmpty != false; put(place,start + own + 10,left,1,high); return
        }
        if mount?.slim == true, wide < 620 {
            title.isHidden = false; place.isHidden = true; put(tools,end - 92,88,0,high); put(title,start,end - 100 - start,0,high); return
        }
        // A page that says itself where one is does not need to hear it twice.
        let says = mount?.state.role == .files && mount?.covers == true, own = ceil(title.intrinsicContentSize.width), room = says ? 0 : min(own,max(0,min(220,wide * 0.24)))
        // A short name needs little. Only a long one that would be cut to nothing goes.
        title.isHidden = room < min(40,own) || own == 0 || says; place.isHidden = true; put(title,start,room,0,high)
        put(tools,start + (title.isHidden ? 0 : room + 10),end - 6 - start - (title.isHidden ? 0 : room + 10),0,high)
    }
    override func hitTest(_ point:CGPoint,with event:UIEvent?) -> UIView? {
        guard mount?.quiet != true else { return nil }
        if top > 0, bar.frame.contains(point) { return super.hitTest(point,with:event) }
        // Only the controls of this device take a touch. What is on the picture belongs to the hands on the computer.
        guard let mount, let hit = mount.hitTest(convert(point,to:mount),with:event) else { return nil }
        act?(.touched); return hit
    }
    /// Which edge a finger near the border takes. Only a window that stands free has any.
    func edge(_ point:CGPoint) -> SeamPlan.Edge? {
        guard spot.free, !info.fixed, !info.dialog else { return nil }
        let at = CGPoint(x:point.x - goal.minX,y:point.y - goal.minY), out:CGFloat = 14, into:CGFloat = 8, corner:CGFloat = 26
        guard at.x > -out, at.y > SeamPlan.bar, at.x < goal.width + out, at.y < goal.height + out else { return nil }
        let left = at.x < into, right = at.x > goal.width - into, low = at.y > goal.height - into
        if at.y > goal.height - corner, at.x > goal.width - corner, at.x + at.y > goal.width + goal.height - corner { return .rightBottom }
        if at.y > goal.height - corner, at.x < corner, at.x - at.y < corner - goal.height { return .leftBottom }
        return left ? .left : right ? .right : low ? .bottom : nil
    }
}

/// A menu, a list or a hint: only the picture, in its place above everything.
final class SeamPop:UIView {
    let id:UInt32
    private(set) var info:SeamInfo
    let surface:SeamSurface
    init(_ info:SeamInfo,_ screen:SeamScreen) {
        self.info = info; id = info.id
        surface = SeamSurface(clear:info.clear) { [weak screen, id = info.id] in screen?.picture(id) }
        super.init(frame:.zero)
        isUserInteractionEnabled = false; alpha = 0
        surface.layer.cornerCurve = .continuous; surface.layer.cornerRadius = info.hint ? 5 : 9; surface.clipsToBounds = true
        layer.shadowColor = UIColor.black.cgColor; layer.shadowOpacity = info.clear ? 0 : 0.3; layer.shadowRadius = 14; layer.shadowOffset = CGSize(width:0,height:8)
        addSubview(surface)
        // It is there the moment it has something to show. Waiting for a menu feels slow, however pretty.
        surface.shown = { [weak self] _ in self?.alpha = 1 }
    }
    required init?(coder:NSCoder) { fatalError() }
    func read(_ next:SeamInfo) { info = next }
    func moved(_ frame:CGRect) { info.frame = frame }
    override func layoutSubviews() { super.layoutSubviews(); surface.frame = bounds; layer.shadowPath = UIBezierPath(roundedRect:bounds,cornerRadius:9).cgPath }
}
