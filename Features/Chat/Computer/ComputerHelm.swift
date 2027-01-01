import UIKit

/// The one control over a computer that fills the screen. At rest it is a grip at the edge that shows whose hands are on it.
/// The same piece of glass grows into a row, a panel, or a line to tell the Dot something, and shrinks again when nobody needs it.
final class ComputerHelm:UIView {
    enum Who:Equatable { case dot, paused, person, nobody }
    enum Face:Equatable { case grip, row, panel, tell }
    enum Deed { case take, back, pause, resume, stop, keys, small, windows }
    var act:((Deed)->Void)?
    /// What the panel offers right now.
    var offer:(()->[HelmPart])?
    var tell:((String) async -> Bool)? { didSet { if (tell == nil) != (oldValue == nil) { dress() } } }
    var writing:((Bool)->Void)?
    var turned:((Face)->Void)?
    /// Where the grip rests, so that nothing puts its own controls below it.
    var lies:((CGRect)->Void)?
    private(set) var face = Face.grip
    private(set) var who = Who.nobody
    /// The room it may use: inside the safe area and above the keyboard.
    var room = CGRect.zero { didSet { if room != oldValue, !held { settle(room.height != oldValue.height && oldValue != .zero) } } }
    /// While the person shows a Dot how something is done, the grip says so the whole time, and the main button ends it.
    var watched:(()->Void)? { didSet { if (watched == nil) != (oldValue == nil) { dress(); show(.grip) } } }
    /// Its programs have windows of their own that can be looked over.
    var stages = false { didSet { if stages != oldValue { dress(); settle(true) } } }
    var typing = false { didSet { if typing != oldValue { dress(); show(.grip) } } }
    private var seat = HelmPlace.load(), held = false, busy = false, ended = false
    private let glass = UIVisualEffectView(effect:glassMaterial(interactive:true)), grip = UIView(), row = UIView(), panel = HelmPanel(), line = HelmTell()
    private let ring = LoadRing(icon:"companion"), hand = UIImageView(), stop = ComputerHelm.icon("stop.fill"), divide = UIView()
    private let main = PressFeedbackButton(type:.custom), edge = UIView()
    private var icons:[(name:String,button:PressFeedbackButton)] = []
    private var rest:DispatchWorkItem?, move:UIViewPropertyAnimator?
    static let thick:CGFloat = 54

    init() {
        super.init(frame:CGRect(x:0,y:0,width:Self.thick,height:Self.thick))
        accessibilityIdentifier = "computer-helm"
        glass.contentView.clipsToBounds = true; glass.contentView.layer.cornerCurve = .continuous
        addSubview(glass)
        for view in [grip,row,panel,line] as [UIView] { glass.contentView.addSubview(view) }
        hand.image = glyph("hand.tap",withConfiguration:UIImage.SymbolConfiguration(pointSize:20,weight:.medium)); hand.contentMode = .center; hand.tintColor = TideTheme.ink.color
        divide.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.12)
        for view in [ring,hand,stop,divide] as [UIView] { grip.addSubview(view) }
        ring.isUserInteractionEnabled = false; ring.bounds.size = CGSize(width:40,height:40)
        stop.tintColor = UIColor.systemRed
        stop.accessibilityLabel = say("Stop the computer"); stop.accessibilityIdentifier = "helm.stop"
        stop.addAction(UIAction { [weak self] _ in TouchFeedback.shared.play(.confirm); self?.act?(.stop) },for:.touchUpInside)
        grip.isAccessibilityElement = false
        main.titleLabel?.font = .face(forTextStyle:.subheadline); main.titleLabel?.maximumContentSizeCategory = .extraExtraLarge
        main.backgroundColor = TideTheme.controlAccent.color; main.setTitleColor(TideTheme.onAccent,for:.normal)
        main.layer.cornerCurve = .continuous; main.accessibilityIdentifier = "helm.main"
        main.addAction(UIAction { [weak self] _ in guard let self else { return }; TouchFeedback.shared.play(.confirm); if who == .person, let watched { watched(); return }; act?(who == .person ? .back : who == .paused ? .resume : .take); wake() },for:.touchUpInside)
        row.addSubview(main); edge.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.14); edge.isUserInteractionEnabled = false; row.addSubview(edge)
        line.sent = { [weak self] text in guard let self, let tell else { return false }; let done = await tell(text); if done { show(.grip) }; return done }
        line.closed = { [weak self] in self?.show(.row) }
        line.grew = { [weak self] in self?.settle(true) }
        line.active = { [weak self] on in self?.writing?(on) }
        panel.closed = { [weak self] in self?.show(.grip) }
        panel.grew = { [weak self] in self?.settle(true) }
        let tap = UITapGestureRecognizer(target:self,action:#selector(tapped)), pan = UIPanGestureRecognizer(target:self,action:#selector(drag(_:)))
        grip.addGestureRecognizer(tap); addGestureRecognizer(pan)
        dress(); paint(false)
        // It belongs to the whole screen only.
        alpha = 0; isHidden = true
    }
    required init?(coder:NSCoder) { fatalError() }
    private func say(_ key:String) -> String { ComputerAgent.say(key) }
    private var still:Bool { UIAccessibility.isReduceMotionEnabled }
    static func icon(_ name:String) -> PressFeedbackButton {
        let button = PressFeedbackButton(type:.custom)
        button.setImage(glyph(name,withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.medium)),for:.normal)
        button.tintColor = TideTheme.ink.color; button.imageView?.contentMode = .scaleAspectFit
        return button
    }

    // MARK: What it says

    func set(_ who:Who,busy:Bool,ends:Bool) {
        guard who != self.who || busy != self.busy || ends != ended else { return }
        let turned = who != self.who
        self.who = who; self.busy = busy; ended = ends
        dress()
        if turned {
            // Whose turn it is is worth a look, then it gets out of the way.
            if face == .grip || face == .row { show(.row) } else if face == .panel { panel.fill(offer?() ?? []); settle(true) }
        } else { settle(true) }
    }
    private func dress() {
        ring.set(nil,busy:who == .dot)
        ring.isHidden = who == .person; hand.isHidden = who != .person
        let shown = watched != nil && who == .person
        hand.image = glyph(shown ? "circle.fill" : "hand.tap",withConfiguration:UIImage.SymbolConfiguration(pointSize:20,weight:.medium)); hand.tintColor = shown ? UIColor.systemRed : TideTheme.ink.color
        grip.accessibilityLabel = nil
        // Ending is no invitation, so it is only a word. What brings a hand back into the game is filled.
        let quiet = who == .person && ended && !shown
        main.backgroundColor = quiet ? .clear : TideTheme.controlAccent.color; main.setTitleColor(quiet ? .white : TideTheme.onAccent,for:.normal); edge.isHidden = !quiet
        main.setTitle(say(shown ? "Done showing" : who == .person ? (ended ? "Done" : "Hand back") : who == .paused ? "Go on" : "Take over"),for:.normal)
        for one in icons { one.button.removeFromSuperview() }
        icons = []
        func add(_ name:String,_ label:String,_ lit:Bool = false,_ body:@escaping ()->Void) {
            let button = Self.icon(name)
            button.accessibilityLabel = say(label); button.accessibilityIdentifier = "helm." + name
            if lit { button.tintColor = TideTheme.controlAccent.color; button.accessibilityTraits.insert(.selected) }
            button.addAction(UIAction { [weak self] _ in TouchFeedback.shared.play(.detent); body(); self?.wake() },for:.touchUpInside)
            row.addSubview(button); icons.append((name,button))
        }
        switch who {
        case .person:
            add("keyboard","Keyboard",typing) { [weak self] in self?.act?(.keys) }
            if stages { add("stage","Windows") { [weak self] in self?.act?(.windows) } }
        case .dot: add("stop.fill","Stop the computer") { [weak self] in self?.act?(.stop) }; icons[0].button.tintColor = UIColor.systemRed; add("pause.fill","Pause") { [weak self] in self?.act?(.pause) }
        case .paused: add("stop.fill","Stop the computer") { [weak self] in self?.act?(.stop) }; icons[0].button.tintColor = UIColor.systemRed; add("hand.tap","Take over") { [weak self] in self?.act?(.take) }
        case .nobody: break
        }
        if tell != nil { add("bubble.left","Tell the Dot") { [weak self] in self?.show(.tell) } }
        add("pip","Small window") { [weak self] in self?.act?(.small) }
        add("ellipsis","More") { [weak self] in self?.show(.panel) }
    }

    // MARK: What it is

    @objc private func tapped() { TouchFeedback.shared.play(.detent); show(.row) }
    func show(_ next:Face) {
        let before = face
        face = next
        if before != next { turned?(next) }
        if before == .tell, next != .tell { line.end() }
        if next == .panel { panel.fill(offer?() ?? []); panel.top() }
        if before != next { TouchFeedback.shared.play(next == .grip ? .retract : next == .row && before != .grip ? .retract : .expand) }
        settle(true)
        if next == .tell { line.begin() }
        if before != next, next != .grip { UIAccessibility.post(notification:.layoutChanged,argument:next == .row ? main : next == .panel ? panel : line) }
        nap()
    }
    /// Somebody reaches for the computer while the Dot has it.
    func offerHand() {
        show(.row)
        guard !still else { return }
        let nudge = CAKeyframeAnimation(keyPath:"transform.scale"); nudge.values = [1,1.09,0.98,1]; nudge.duration = 0.36
        main.layer.add(nudge,forKey:"nudge")
    }
    private func wake() { nap() }
    /// Nobody touched it for a while, so it makes itself small. With VoiceOver it stays as it is.
    private func nap() {
        rest?.cancel(); rest = nil
        guard !held, !UIAccessibility.isVoiceOverRunning else { return }
        switch face {
        case .row: later(7) { [weak self] in self?.show(.grip) }
        default: break
        }
    }
    private func later(_ seconds:Double,_ body:@escaping ()->Void) { let one = DispatchWorkItem(block:body); rest = one; DispatchQueue.main.asyncAfter(deadline:.now() + seconds,execute:one) }
    /// What is pressed next would lie under it, so it goes to the other side.
    func avoid(_ point:CGPoint) {
        guard face == .grip, !held, frame.insetBy(dx:-22,dy:-22).contains(point) else { return }
        seat.right.toggle(); settle(true)
    }
    /// How much of it is there while the computer grows to the whole screen.
    var alphaShare:CGFloat = 0 { didSet { if alphaShare != oldValue { tone(); isHidden = alphaShare < 0.01 } } }
    /// Out of the way as long as something else needs its place.
    var aside = false { didSet { if aside != oldValue { isUserInteractionEnabled = !aside; UIView.animate(withDuration:0.16,delay:0,options:[.beginFromCurrentState,.allowUserInteraction]) { self.tone() } } } }
    private func tone() { alpha = aside ? 0 : alphaShare }
    override func point(inside point:CGPoint,with event:UIEvent?) -> Bool { bounds.insetBy(dx:-6,dy:-6).contains(point) }

    // MARK: Where it is

    private var size:CGSize {
        switch face {
        case .grip: return CGSize(width:Self.thick,height:who == .dot || who == .paused ? Self.thick * 2 - 4 : Self.thick)
        case .row: return CGSize(width:12 + CGFloat(icons.count) * 44 + label,height:Self.thick)
        case .panel: let wide = min(348,room.width); return CGSize(width:wide,height:min(panel.height(wide),room.height))
        case .tell: let wide = min(480,room.width); return CGSize(width:wide,height:line.height(wide))
        }
    }
    private var label:CGFloat { min(max(84,(main.titleLabel?.intrinsicContentSize.width ?? 60) + 32),max(84,room.width - 14 - CGFloat(icons.count) * 44)) }
    private func settle(_ moving:Bool,_ speed:CGPoint = .zero) {
        guard room.width > 0 else { return }
        var seat = seat
        // With the keyboard up it lies on it, where the thumbs are.
        if typing || face == .tell { seat.height = 1 }
        let goal = seat.frame(size,in:room,middle:face == .tell); lies?(face == .grip ? goal : .zero); let now = layer.presentation()?.frame ?? frame
        guard moving, window != nil else { frame = goal; paint(false); return }
        // It goes on from where it is, with the speed it has, so nothing has to end first.
        move?.stopAnimation(true)
        frame = now; layoutIfNeeded()
        func share(_ speed:CGFloat,_ way:CGFloat) -> CGFloat { abs(way) < 1 ? 0 : max(-30,min(30,speed / way)) }
        let push = CGVector(dx:share(speed.x,goal.midX - now.midX),dy:share(speed.y,goal.midY - now.midY))
        let response = 0.38, damping = still ? 1 : face == .grip ? 0.76 : 0.84, pace = 2 * CGFloat.pi / response
        let made = UIViewPropertyAnimator(duration:0,timingParameters:UISpringTimingParameters(mass:1,stiffness:pace * pace,damping:2 * damping * pace,initialVelocity:push))
        made.addAnimations { self.frame = goal; self.paint(true) }
        made.isUserInteractionEnabled = true
        made.startAnimation()
        move = made
    }
    private func paint(_ moving:Bool) {
        glass.frame = bounds
        let round = min(bounds.height / 2,face == .panel ? 30 : 27)
        glass.roundGlass(round); glass.contentView.layer.cornerRadius = round
        // Small glass keeps what lies on it readable by itself. A panel full of words needs a calm ground: colours of a program would glow through it.
        glass.contentView.backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? TideTheme.floating.color : face == .panel || face == .tell ? TideTheme.floating.color.withAlphaComponent(0.86) : .clear
        let right = seat.right, wide = bounds.width, side = Self.thick
        grip.frame = CGRect(x:right ? wide - side : 0,y:face == .grip ? 0 : (bounds.height - side) / 2,width:side,height:face == .grip ? bounds.height : side)
        let on = who == .dot || who == .paused
        ring.center = CGPoint(x:side / 2,y:side / 2); hand.frame = CGRect(x:0,y:0,width:side,height:side)
        stop.frame = CGRect(x:0,y:side - 4,width:side,height:side); divide.frame = CGRect(x:16,y:side - 2,width:side - 32,height:1)
        stop.isHidden = !on; divide.isHidden = !on
        row.frame = CGRect(x:right ? wide - size(.row) : 0,y:(bounds.height - side) / 2,width:size(.row),height:side)
        // The main thing lies at the edge, under the thumb. Everything else follows inwards.
        let all = row.bounds.width, label = label
        main.frame = CGRect(x:right ? all - label - 6 : 6,y:6,width:label,height:side - 12); main.layer.cornerRadius = (side - 12) / 2; edge.frame = CGRect(x:right ? all - label - 7 : label + 6,y:16,width:1,height:side - 32)
        for (at,one) in icons.enumerated() { let x = 6 + CGFloat(at) * 44; one.button.frame = CGRect(x:right ? x : all - x - 44,y:5,width:44,height:44) }
        let panelWide = min(348,room.width)
        panel.frame = CGRect(x:right ? wide - panelWide : 0,y:0,width:panelWide,height:max(bounds.height,face == .panel ? 0 : 200))
        let lineWide = min(480,room.width)
        line.frame = CGRect(x:(wide - lineWide) / 2,y:0,width:lineWide,height:max(side,bounds.height))
        for (view,kind) in [(grip,Face.grip),(row,.row),(panel,.panel),(line,.tell)] as [(UIView,Face)] {
            view.alpha = face == kind ? 1 : 0; view.isUserInteractionEnabled = face == kind; view.accessibilityElementsHidden = face != kind
        }
        if moving { layoutIfNeeded() }
    }
    private func size(_ kind:Face) -> CGFloat { 12 + CGFloat(icons.count) * 44 + label }
    override var accessibilityElements:[Any]? {
        get { face == .grip ? [open] + (stop.isHidden ? [] : [stop]) : face == .row ? [main] + icons.map(\.button) : face == .panel ? [panel] : [line] }
        set {}
    }
    /// The grip for somebody who does not see it.
    private lazy var open:UIAccessibilityElement = { final class Grip:UIAccessibilityElement { override func accessibilityActivate() -> Bool { (accessibilityContainer as? ComputerHelm)?.show(.row); return true } }; let one = Grip(accessibilityContainer:self); one.accessibilityLabel = say("Computer controls"); one.accessibilityTraits = .button; one.accessibilityFrameInContainerSpace = CGRect(x:0,y:0,width:Self.thick,height:Self.thick); return one }()
    private var middle = CGPoint.zero
    @objc private func drag(_ pan:UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            held = true; rest?.cancel()
            let now = layer.presentation()?.frame ?? frame
            move?.stopAnimation(true); frame = now; middle = center
            TouchFeedback.shared.play(.detent)
            if face == .grip { UIView.animate(withDuration:0.16) { self.transform = CGAffineTransform(scaleX:1.07,y:1.07) } }
        case .changed:
            let by = pan.translation(in:superview), inner = room.insetBy(dx:bounds.width / 2,dy:bounds.height / 2)
            // Past the edge it gives way less and less.
            func soft(_ at:CGFloat,_ low:CGFloat,_ high:CGFloat) -> CGFloat { let low = min(low,high), over = at < low ? at - low : at > high ? at - high : 0; return at - over + over * 0.28 }
            center = CGPoint(x:soft(middle.x + by.x,inner.minX,inner.maxX),y:soft(middle.y + by.y,inner.minY,inner.maxY))
        case .ended,.cancelled:
            held = false
            let speed = pan.state == .ended ? pan.velocity(in:superview) : .zero, at = center
            UIView.animate(withDuration:0.2) { self.transform = .identity; }
            seat = HelmPlace.land(at,speed,in:room); seat.save()
            settle(true,speed); nap()
            TouchFeedback.shared.play(.settle)
        default: break
        }
    }
}
