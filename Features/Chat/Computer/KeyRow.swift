import UIKit

/// Keys that wait for the next one. Touched once they hold for one key, touched again they stay down until the third touch.
@MainActor final class HeldKeys {
    enum Hold { case once, locked }
    static let all = ["ctrl","alt","shift","super"]
    private(set) var held:[String:Hold] = [:] { didSet { if held != oldValue { changed?() } } }
    var changed:(()->Void)?
    var names:[String] { Self.all.filter { held[$0] != nil } }
    func touch(_ key:String) { held[key] = held[key] == nil ? .once : held[key] == .once ? .locked : nil }
    func used() { held = held.filter { $0.value == .locked } }
    func forget() { held = [:] }
    /// For a press of the mouse.
    func take() -> [ScreenKey] { defer { used() }; return names.compactMap(ScreenKey.named) }
}

/// Combinations the person made for themselves.
enum OwnKeys {
    private static let key = "computer.keys.own"
    static var all:[String] { get { UserDefaults.standard.stringArray(forKey:key) ?? [] } set { UserDefaults.standard.set(Array(newValue.prefix(24)),forKey:key) } }
    /// "Ctrl + Alt + T" in one way of writing, or nothing when a part of it is no key.
    static func read(_ text:String) -> String? {
        let parts = text.lowercased().split(whereSeparator:{ $0 == "+" || $0 == " " || $0 == "-" }).map(String.init)
        guard !parts.isEmpty, parts.count <= 5, Set(parts).count == parts.count, ScreenKey.combination(parts.joined(separator:"+")) != nil else { return nil }
        return parts.joined(separator:"+")
    }
}

/// The first row of the keyboard: the keys a phone has no place for, made like the ones below them.
final class KeyRow:UIInputView {
    var terminal = false { didSet { if terminal != oldValue { fill() } } }
    private let held:HeldKeys, act:(String)->Void
    private let row = UIStackView(), more = UIScrollView(), line = UIStackView(), stick = KeyStick(), open = KeyCap("ellipsis",icon:true), down = KeyCap("keyboard.hide",icon:true)
    private var caps:[String:KeyCap] = [:], tall = false
    private var size_:NSLayoutConstraint?, close:(()->Void)?
    @objc private func pushed() { TouchFeedback.shared.play(.retract); close?() }
    private static let low:CGFloat = 54, step:CGFloat = 50

    init(_ held:HeldKeys,_ act:@escaping (String)->Void,_ close:@escaping ()->Void) {
        self.held = held; self.act = act
        super.init(frame:CGRect(x:0,y:0,width:320,height:Self.low),inputViewStyle:.keyboard)
        allowsSelfSizing = true
        translatesAutoresizingMaskIntoConstraints = false
        // Four pieces, not eight boxes: keys that act, keys that wait for the next one, the way of the cursor, and everything else.
        row.spacing = 7; row.distribution = .fill; line.spacing = 6
        let acts = KeyFamily(["escape","tab"].map { cap($0,$0 == "escape" ? "esc" : $0,flat:true) })
        let waits = KeyFamily(HeldKeys.all.map { key in
            let one = KeyCap(key,icon:false,flat:true)
            one.accessibilityHint = ComputerAgent.say("Touch twice to keep it down")
            one.addAction(UIAction { [weak self] _ in TouchFeedback.shared.play(.detent); self?.held.touch(key) },for:.touchDown)
            caps[key] = one; return one
        })
        stick.act = act
        for view in [acts,waits,stick,open,down] as [UIView] { row.addArrangedSubview(view) }
        let unit = open.widthAnchor
        NSLayoutConstraint.activate([acts.widthAnchor.constraint(equalTo:unit,multiplier:2),waits.widthAnchor.constraint(equalTo:unit,multiplier:4.3),stick.widthAnchor.constraint(equalTo:unit,multiplier:1.15),down.widthAnchor.constraint(equalTo:unit)])
        // The way out is always in sight, at the end of the row, and a push down on the row does the same.
        down.accessibilityLabel = ComputerAgent.say("Hide the keyboard"); down.accessibilityIdentifier = "keys.hide"
        down.addAction(UIAction { _ in TouchFeedback.shared.play(.retract); close() },for:.touchUpInside)
        let push = UISwipeGestureRecognizer(target:self,action:#selector(pushed)); push.direction = .down; row.addGestureRecognizer(push); self.close = close
        open.accessibilityLabel = ComputerAgent.say("More keys")
        open.addAction(UIAction { [weak self] _ in self?.stretch() },for:.touchUpInside)
        more.showsHorizontalScrollIndicator = false; more.alpha = 0; more.addSubview(line)
        more.contentInset = UIEdgeInsets(top:0,left:6,bottom:0,right:6)
        // Keys keep their order whatever the language.
        for view in [row,more,line,stick,acts,waits] as [UIView] { view.semanticContentAttribute = .forceLeftToRight }
        for view in [row,more,line] { view.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(more); addSubview(row)
        let height = heightAnchor.constraint(equalToConstant:Self.low); height.priority = .init(999); size_ = height
        let wide = row.widthAnchor.constraint(equalTo:safeAreaLayoutGuide.widthAnchor,constant:-12); wide.priority = .init(990)
        NSLayoutConstraint.activate([height,wide,row.widthAnchor.constraint(lessThanOrEqualToConstant:640),row.centerXAnchor.constraint(equalTo:safeAreaLayoutGuide.centerXAnchor),row.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-4),row.heightAnchor.constraint(equalToConstant:44),
            more.leadingAnchor.constraint(equalTo:leadingAnchor),more.trailingAnchor.constraint(equalTo:trailingAnchor),more.bottomAnchor.constraint(equalTo:row.topAnchor,constant:-6),more.heightAnchor.constraint(equalToConstant:44),
            line.leadingAnchor.constraint(equalTo:more.contentLayoutGuide.leadingAnchor),line.trailingAnchor.constraint(equalTo:more.contentLayoutGuide.trailingAnchor),line.topAnchor.constraint(equalTo:more.contentLayoutGuide.topAnchor),line.bottomAnchor.constraint(equalTo:more.contentLayoutGuide.bottomAnchor),line.heightAnchor.constraint(equalToConstant:44)])
        held.changed = { [weak self] in self?.light() }
        fill()
    }
    required init?(coder:NSCoder) { fatalError() }
    private func light() { for key in HeldKeys.all { caps[key]?.hold = held.held[key] } }
    private func cap(_ key:String,_ face:String,flat:Bool = false) -> KeyCap {
        let one = KeyCap(face,icon:false,flat:flat)
        one.accessibilityLabel = face
        one.press = { [weak self] in TouchFeedback.shared.play(.detent); self?.act(key) }
        return one
    }
    private func stretch() {
        tall.toggle()
        TouchFeedback.shared.play(tall ? .expand : .retract)
        open.lit = tall
        size_?.constant = Self.low + (tall ? Self.step : 0)
        let still = UIAccessibility.isReduceMotionEnabled
        UIView.animate(withDuration:still ? 0.15 : 0.32,delay:0,usingSpringWithDamping:still ? 1 : 0.86,initialSpringVelocity:0,options:[.beginFromCurrentState,.allowUserInteraction]) {
            self.more.alpha = self.tall ? 1 : 0
            self.superview?.superview?.layoutIfNeeded()
        }
    }
    /// What people press most comes first, then what they made themselves, then the rest of a keyboard.
    private func fill() {
        for view in line.arrangedSubviews { view.removeFromSuperview() }
        let usual = terminal ? ["ctrl+c","ctrl+d","ctrl+z","ctrl+l","ctrl+r","ctrl+a","ctrl+e"] : ["ctrl+c","ctrl+v","ctrl+x","ctrl+z","ctrl+a","ctrl+f","alt+tab","alt+f4","super","ctrl+alt+delete"]
        for key in usual { line.addArrangedSubview(cap(key,Self.face(key))) }
        for key in OwnKeys.all {
            let one = cap(key,Self.face(key))
            let call = KitMenuCall(one); one.call = call
            call.ask = { [weak self,weak one] _ in one.map { ($0.bounds,{ KitPage(groups:[[KitItem(title:ComputerAgent.say("Remove"),icon:"trash",danger:true) { OwnKeys.all.removeAll { $0 == key }; self?.fill() }]]) }) } }
            line.addArrangedSubview(one)
        }
        let add = KeyCap("plus",icon:true)
        add.accessibilityLabel = ComputerAgent.say("New shortcut")
        add.press = { [weak self] in self?.make() }
        line.addArrangedSubview(add)
        for key in (1...12).map({ "f\($0)" }) + ["home","end","pageup","pagedown","insert","delete"] { line.addArrangedSubview(cap(key,Self.face(key))) }
        for case let one as KeyCap in line.arrangedSubviews { one.widthAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true }
    }
    static func face(_ key:String) -> String {
        let short = ["pageup":"pgup","pagedown":"pgdn","delete":"del","insert":"ins","escape":"esc"]
        return key.split(separator:"+").map { short[String($0)] ?? String($0) }.joined(separator:" ")
    }
    private func make() {
        guard let host = window?.windowScene?.windows.first(where:{ $0.isKeyWindow }) ?? UIApplication.shared.homeWindow else { return }
        KitAsk.open(host,title:ComputerAgent.say("New shortcut"),text:ComputerAgent.say("Write the keys with a plus between them, such as ctrl+shift+t."),entry:.init(hint:"ctrl+shift+t",keys:.asciiCapable,fits:{ OwnKeys.read($0) != nil }),answers:[
            .init(title:ComputerAgent.say("Add"),look:.main,said:{ [weak self] text in
                guard let key = OwnKeys.read(text) else { return }
                if !OwnKeys.all.contains(key) { OwnKeys.all.append(key) }
                self?.fill()
            }),.init(title:L10n.string("Cancel",table:.common))],style:.dark)
    }
}

/// Keys that belong together, on one piece.
final class KeyFamily:UIStackView {
    init(_ keys:[UIView]) {
        super.init(frame:.zero)
        for key in keys { addArrangedSubview(key) }
        distribution = .fillEqually; spacing = 2; isLayoutMarginsRelativeArrangement = true; layoutMargins = UIEdgeInsets(top:3,left:3,bottom:3,right:3)
        backgroundColor = KeyCap.ground; layer.cornerRadius = 14; layer.cornerCurve = .continuous
    }
    required init(coder:NSCoder) { fatalError() }
}

/// One key, shaped like those of the keyboard.
final class KeyCap:UIButton {
    var hold:HeldKeys.Hold? { didSet { paint() } }
    var lit = false { didSet { paint() } }
    /// Goes on for as long as it is held.
    var press:(()->Void)?
    var call:KitMenuCall?
    private var again:Timer?, bar = CALayer()
    static let ground = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white:1,alpha:0.17) : UIColor(white:1,alpha:0.92) }

    /// In a group it has no ground of its own.
    private let flat:Bool
    init(_ face:String,icon:Bool,flat:Bool = false) {
        self.flat = flat; super.init(frame:.zero)
        if icon { setImage(glyph(face,withConfiguration:UIImage.SymbolConfiguration(pointSize:16,weight:.medium)),for:.normal) }
        else { setTitle(face,for:.normal); titleLabel?.font = .face(forTextStyle:.subheadline); titleLabel?.adjustsFontSizeToFitWidth = true; titleLabel?.minimumScaleFactor = 0.6; titleLabel?.maximumContentSizeCategory = .large }
        layer.cornerRadius = flat ? 11 : 14; layer.cornerCurve = .continuous
        contentEdgeInsets = UIEdgeInsets(top:0,left:face.count > 5 ? 11 : 3,bottom:0,right:face.count > 5 ? 11 : 3)
        bar.cornerRadius = 1.25; layer.addSublayer(bar)
        addAction(UIAction { [weak self] _ in self?.began() },for:.touchDown)
        for event in [UIControl.Event.touchUpInside,.touchUpOutside,.touchCancel,.touchDragExit] { addAction(UIAction { [weak self] _ in self?.again?.invalidate(); self?.again = nil },for:event) }
        addAction(UIAction { [weak self] _ in self?.press?() },for:.touchUpInside)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (one:KeyCap,_) in one.paint() }
        paint()
    }
    required init?(coder:NSCoder) { fatalError() }
    override var isHighlighted:Bool { didSet {
        guard isHighlighted != oldValue else { return }
        UIView.animate(withDuration:isHighlighted ? 0.05 : 0.22,delay:0,options:[.beginFromCurrentState,.allowUserInteraction]) { self.alpha = self.isHighlighted ? 0.55 : 1 }
    } }
    private func began() { guard press != nil, menu == nil else { return }; again = Timer.scheduledTimer(withTimeInterval:0.42,repeats:false) { [weak self] _ in MainActor.assumeIsolated { self?.repeats() } } }
    private func repeats() { again = Timer.scheduledTimer(withTimeInterval:0.09,repeats:true) { [weak self] _ in MainActor.assumeIsolated { self?.press?() } } }
    private func paint() {
        let on = hold != nil || lit, ink = hold != nil ? TideTheme.onAccent : TideTheme.ink.color
        backgroundColor = hold != nil ? TideTheme.controlAccent.color : lit ? TideTheme.ink.color.withAlphaComponent(0.34) : flat ? .clear : Self.ground
        setTitleColor(ink,for:.normal); tintColor = ink
        // A line under the letters: this one stays down.
        bar.backgroundColor = ink.resolvedColor(with:traitCollection).cgColor; bar.isHidden = hold != .locked
        isSelected = on
        accessibilityValue = hold == .locked ? ComputerAgent.say("Stays down") : nil
    }
    /// The seam between two keys of a group belongs to them.
    override func point(inside point:CGPoint,with event:UIEvent?) -> Bool { bounds.insetBy(dx:flat ? -1 : -3,dy:flat ? -4 : -2).contains(point) }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        bar.frame = CGRect(x:bounds.midX - 9,y:bounds.maxY - 8,width:18,height:2.5)
        CATransaction.commit()
    }
}

/// All four arrows in one key. A touch at a side goes one step, a push goes on for as long as it lasts, faster the further.
final class KeyStick:UIView {
    var act:((String)->Void)?
    private let knob = UIView(), marks = CAShapeLayer()
    private var from = CGPoint.zero, way = "", due:CFTimeInterval = 0, far:CGFloat = 0, link:CADisplayLink?
    init() {
        super.init(frame:.zero)
        layer.cornerRadius = 14; layer.cornerCurve = .continuous
        backgroundColor = KeyCap.ground
        marks.fillColor = nil; marks.lineWidth = 1.7; marks.lineCap = .round; marks.lineJoin = .round
        layer.addSublayer(marks)
        knob.isUserInteractionEnabled = false; knob.layer.cornerRadius = 4; knob.bounds.size = CGSize(width:8,height:8)
        knob.backgroundColor = TideTheme.ink.color
        addSubview(knob)
        isAccessibilityElement = true
        accessibilityLabel = ComputerAgent.say("Arrow keys"); accessibilityHint = ComputerAgent.say("Push it to where the text cursor should go")
        accessibilityCustomActions = [("up","Up"),("down","Down"),("left","Left"),("right","Right")].map { key,name in UIAccessibilityCustomAction(name:ComputerAgent.say(name)) { [weak self] _ in self?.act?(key); return true } }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        knob.center = CGPoint(x:bounds.midX,y:bounds.midY)
        let path = UIBezierPath(), out = min(bounds.width,bounds.height) / 2 - 7
        for turn in 0..<4 {
            let part = UIBezierPath()
            part.move(to:CGPoint(x:-3.2,y:-out + 3.2)); part.addLine(to:CGPoint(x:0,y:-out)); part.addLine(to:CGPoint(x:3.2,y:-out + 3.2))
            part.apply(CGAffineTransform(rotationAngle:CGFloat(turn) * .pi / 2)); part.apply(CGAffineTransform(translationX:bounds.midX,y:bounds.midY))
            path.append(part)
        }
        marks.path = path.cgPath
        marks.strokeColor = TideTheme.ink.color.resolvedColor(with:traitCollection).withAlphaComponent(0.72).cgColor
    }
    static func side(_ by:CGPoint) -> String { abs(by.x) > abs(by.y) ? (by.x > 0 ? "right" : "left") : (by.y > 0 ? "down" : "up") }
    private func go() { act?(way); TouchFeedback.shared.play(.detent) }
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent?) { from = touches.first!.location(in:self); way = ""; UIView.animate(withDuration:0.1) { self.knob.transform = CGAffineTransform(scaleX:1.5,y:1.5) } }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent?) {
        let now = touches.first!.location(in:self), by = CGPoint(x:now.x - from.x,y:now.y - from.y)
        far = hypot(by.x,by.y)
        let lean = min(9,far * 0.4) / max(1,far)
        knob.center = CGPoint(x:bounds.midX + by.x * lean,y:bounds.midY + by.y * lean)
        guard far > 12 else { return }
        let side = Self.side(by)
        guard side != way else { return }
        way = side; go(); due = CACurrentMediaTime() + 0.32
        if link == nil { let made = CADisplayLink(target:self,selector:#selector(tick)); made.add(to:.main,forMode:.common); link = made }
    }
    @objc private func tick() { let now = CACurrentMediaTime(); if now >= due { due = now + max(0.035,0.16 - Double(far) * 0.0011); go() } }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent?) {
        if way.isEmpty { way = Self.side(CGPoint(x:from.x - bounds.midX,y:from.y - bounds.midY)); go() }
        end()
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent?) { end() }
    private func end() {
        link?.invalidate(); link = nil; way = ""
        UIView.animate(withDuration:0.34,delay:0,usingSpringWithDamping:0.55,initialSpringVelocity:0,options:[.beginFromCurrentState]) { self.knob.transform = .identity; self.knob.center = CGPoint(x:self.bounds.midX,y:self.bounds.midY) }
    }
}

/// The way out of the keyboard for a text that has no row of keys of its own. Beside the key everything goes through.
final class KeyDown:UIInputView {
    private let key = KeyCap("keyboard.hide",icon:true)
    init(_ text:UIView) {
        super.init(frame:CGRect(x:0,y:0,width:320,height:50),inputViewStyle:.default)
        backgroundColor = .clear; translatesAutoresizingMaskIntoConstraints = true; autoresizingMask = .flexibleWidth
        key.translatesAutoresizingMaskIntoConstraints = false; addSubview(key)
        key.accessibilityLabel = ComputerAgent.say("Hide the keyboard"); key.accessibilityIdentifier = "keys.hide"
        key.addAction(UIAction { [weak text] _ in TouchFeedback.shared.play(.retract); text?.endEditing(true) },for:.touchUpInside)
        NSLayoutConstraint.activate([key.trailingAnchor.constraint(equalTo:safeAreaLayoutGuide.trailingAnchor,constant:-8),key.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-5),key.widthAnchor.constraint(equalToConstant:52),key.heightAnchor.constraint(equalToConstant:42)])
    }
    required init?(coder:NSCoder) { fatalError() }
    override func point(inside point:CGPoint,with event:UIEvent?) -> Bool { key.frame.insetBy(dx:-6,dy:-6).contains(point) }
}
