import UIKit
import GameController

/// One line of a menu.
struct KitItem {
    enum Mark:Equatable { case none, on, off, chosen }
    var id = UUID().uuidString
    var title:String
    var icon:String? = nil, picture:UIImage? = nil, keys = "", mark = Mark.none, danger = false, off = false
    /// Why it cannot be used, or what else is worth knowing.
    var note:String? = nil
    var act:(()->Void)? = nil
    /// What lies behind it. It is only asked for when somebody wants to see it.
    var page:(@MainActor () async -> KitPage)? = nil
}
struct KitPage {
    var title = "", quick:[KitItem] = [], groups:[[KitItem]] = [], hint:String? = nil
    var isEmpty:Bool { quick.isEmpty && groups.allSatisfy(\.isEmpty) }
}

/// Every menu over a program. It is one piece of glass: what lies behind an item opens in the same piece, which takes its new
/// shape, and one lens of ink goes from line to line under the finger, the pointer or the Pencil.
@MainActor final class KitMenu:UIView,UIGestureRecognizerDelegate {
    /// Another menu that takes over when the finger or the pointer goes to its name, as in a row of menus.
    struct Peer { let frame:CGRect, open:()->Void }
    static private(set) weak var now:KitMenu?
    /// How much of a window something else covers from below, such as a keyboard.
    static var floor:((UIWindow)->CGFloat)?
    private let glass = UIVisualEffectView(effect:glassMaterial(interactive:false)), clip = UIView(), shade = CAGradientLayer()
    /// A little tail that points at what the menu is about.
    private var tail:KitTail?
    private var stack:[KitMenuPage] = [], from = CGRect.zero, peers:[Peer] = [], ended:(()->Void)?
    private var hold:DispatchWorkItem?, on = true, moved = false, began = Date.now, before:UIResponder?
    private var still:Bool { UIAccessibility.isReduceMotionEnabled }
    private var page:KitMenuPage? { stack.last }

    /// Opens beside something in a view. A finger that is still down can go on into it.
    @discardableResult static func open(_ source:UIView,_ from:CGRect,peers:[Peer] = [],ended:(()->Void)? = nil,tailed:Bool = false,sided:Bool = false,_ load:@escaping @MainActor () async -> KitPage) -> KitMenu? {
        guard let window = source.window else { return nil }
        now?.close(false)
        let menu = KitMenu(frame:window.bounds)
        menu.overrideUserInterfaceStyle = source.traitCollection.userInterfaceStyle
        menu.autoresizingMask = [.flexibleWidth,.flexibleHeight]; menu.from = source.convert(from,to:window); menu.peers = peers; menu.ended = ended
        window.addSubview(menu); now = menu
        menu.sided = sided
        if tailed { let one = KitTail(); menu.tail = one; menu.insertSubview(one,at:0); one.alpha = 0 }
        menu.take(KitPage(),waits:true); menu.glass.alpha = 0
        // What is there at once is shown at once. Only what takes longer shows that it is awaited.
        let wait = Task { try? await Task.sleep(for:.milliseconds(140)); if !Task.isCancelled { menu.come() } }
        Task { let page = await load(); wait.cancel(); menu.fill(page); menu.come() }
        return menu
    }
    override init(frame:CGRect) {
        super.init(frame:frame)
        accessibilityViewIsModal = true; accessibilityIdentifier = "kit.menu"
        clip.clipsToBounds = true; clip.layer.cornerCurve = .continuous; clip.layer.cornerRadius = 22
        glass.contentView.addSubview(clip); addSubview(glass); glass.roundGlass(22)
        // Words stay readable over anything the glass lies on.
        glass.contentView.backgroundColor = TideTheme.floating.color.withAlphaComponent(UIAccessibility.isReduceTransparencyEnabled ? 1 : 0.62); glass.contentView.layer.cornerRadius = 22; glass.contentView.layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor; layer.shadowOpacity = 0.22; layer.shadowRadius = 28; layer.shadowOffset = CGSize(width:0,height:14)
        let press = UILongPressGestureRecognizer(target:self,action:#selector(press(_:))); press.minimumPressDuration = 0; press.delegate = self; press.cancelsTouchesInView = false; addGestureRecognizer(press)
        addGestureRecognizer(UIHoverGestureRecognizer(target:self,action:#selector(hover(_:))))
        let back = UIPanGestureRecognizer(target:self,action:#selector(back(_:))); back.delegate = self; back.maximumNumberOfTouches = 1; addGestureRecognizer(back)
    }
    required init?(coder:NSCoder) { fatalError() }

    // MARK: Coming and going

    private func come() {
        guard on, glass.alpha == 0 else { return }
        let stem = CGPoint(x:min(glass.frame.maxX,max(glass.frame.minX,from.midX)) - glass.center.x,y:(glass.center.y < from.midY ? 1 : -1) * glass.bounds.height / 2)
        if !still { glass.transform = CGAffineTransform(translationX:stem.x * 0.3,y:stem.y * 0.3).scaledBy(x:0.7,y:0.7) }
        UIView.animate(withDuration:still ? 0.12 : 0.3,delay:0,usingSpringWithDamping:0.88,initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState]) { self.glass.alpha = 1; self.glass.transform = .identity; self.tail?.alpha = 1 }
        TouchFeedback.shared.play(.expand); UIAccessibility.post(notification:.screenChanged,argument:page?.first)
        // Arrows and Return only work for the one who has the keys, and only somebody with real keys needs them.
        if GCKeyboard.coalesced != nil { before = window?.activeEditor; becomeFirstResponder() }
    }
    func close(_ animated:Bool = true) {
        guard on else { return }
        on = false; hold?.cancel(); if Self.now === self { Self.now = nil }; isUserInteractionEnabled = false; accessibilityViewIsModal = false
        if isFirstResponder { resignFirstResponder(); before?.becomeFirstResponder() }
        ended?()
        guard animated else { removeFromSuperview(); return }
        UIView.animate(withDuration:0.15,delay:0,options:[.curveEaseOut,.beginFromCurrentState]) { self.glass.alpha = 0; self.tail?.alpha = 0; if !self.still { self.glass.transform = CGAffineTransform(scaleX:0.94,y:0.94) } } completion:{ _ in self.removeFromSuperview() }
    }
    override func accessibilityPerformEscape() -> Bool { if stack.count > 1 { pop() } else { close() }; return true }

    // MARK: Pages

    private func take(_ next:KitPage,waits:Bool = false) {
        let page = KitMenuPage(next,back:!stack.isEmpty,waits:waits,most:room); stack.append(page); clip.addSubview(page)
        page.picked = { [weak self] item in self?.run(item) }
        seat(page)
    }
    /// Everything around that it may not lie on: the edges of the device, and a keyboard that is up.
    private var edges:UIEdgeInsets {
        var safe = safeAreaInsets
        if let window { let guide = window.keyboardLayoutGuide.layoutFrame, board = guide.height > 0 && guide.width >= bounds.width - 1 ? bounds.height - guide.minY : 0; safe.bottom = max(safe.bottom,board,Self.floor?(window) ?? 0) }
        // Whatever it is about lies on the keyboard itself.
        if from.minY > bounds.height - safe.bottom { safe.bottom = max(safe.bottom,bounds.height - from.minY) }
        return safe
    }
    private var room:CGSize { let safe = edges; return CGSize(width:min(340,bounds.width - safe.left - safe.right - 20),height:bounds.height - max(12,safe.top) - max(12,safe.bottom) - 8) }
    private func fill(_ next:KitPage) {
        guard on, let page else { return }
        page.show(next,most:room)
        glass.alpha == 0 ? seat(page) : morph { self.seat(page) }
        UIAccessibility.post(notification:.layoutChanged,argument:page.first)
    }
    private func morph(_ run:@escaping ()->Void,_ done:(()->Void)? = nil) {
        UIView.animate(withDuration:still ? 0.12 : 0.36,delay:0,usingSpringWithDamping:0.9,initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState],animations:run) { _ in done?() }
    }
    /// Things that stand in a column keep each other in view, so the menu of one opens next to it.
    private var sided = false
    /// Beside what it is about and never over it, on the side with the most room.
    private func seat(_ page:KitMenuPage) {
        let safe = edges, all = bounds.inset(by:UIEdgeInsets(top:max(12,safe.top),left:safe.left + 10,bottom:max(12,safe.bottom),right:safe.right + 10)), gap:CGFloat = tail == nil ? 6 : 13
        var size = page.full
        let below = all.maxY - from.maxY - gap, above = from.minY - gap - all.minY, right = all.maxX - from.maxX - gap, left = from.minX - gap - all.minX, rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        var at = CGPoint.zero
        if size.height <= below || below >= max(above,260), below >= 160 { size.height = min(size.height,below); at.y = from.maxY + gap }
        else if size.height <= above || above >= 260 { size.height = min(size.height,above); at.y = from.minY - gap - size.height }
        else { size.height = min(size.height,all.height); at.y = min(all.maxY - size.height,max(all.minY,from.midY - size.height / 2)) }
        at.x = rtl ? from.maxX - size.width : from.minX
        if at.y < from.maxY, at.y + size.height > from.minY { at.x = right >= size.width || right >= left ? from.maxX + gap : from.minX - gap - size.width }
        if tail != nil, at.y + size.height <= from.minY || at.y >= from.maxY { at.x = from.midX - size.width / 2 }
        if sided, max(right,left) >= size.width { size.height = min(page.full.height,all.height); at = CGPoint(x:right >= left ? from.maxX + gap : from.minX - gap - size.width,y:min(all.maxY - size.height,max(all.minY,from.midY - size.height / 2))) }
        at.x = min(all.maxX - size.width,max(all.minX,at.x))
        let shrink = glass.transform; glass.transform = .identity
        glass.frame = CGRect(origin:at,size:size).integral; glass.transform = shrink
        tail?.seat(CGRect(origin:at,size:size),from)
        clip.frame = glass.bounds; page.transform = .identity; page.frame = clip.bounds; page.alpha = 1; page.layoutIfNeeded()
    }
    private func push(_ item:KitItem) {
        guard let load = item.page, let old = page else { return }
        TouchFeedback.shared.play(.traitSnap)
        old.light(nil)
        let way:CGFloat = effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        take(KitPage(title:item.title),waits:true)
        guard let new = page else { return }
        let end = glass.frame
        stack.removeLast(); seat(old); stack.append(new); new.frame = CGRect(origin:.zero,size:end.size); new.alpha = 0; new.transform = still ? .identity : CGAffineTransform(translationX:36 * way,y:0)
        func go() { morph { self.seat(new); old.alpha = 0; if !self.still { old.transform = CGAffineTransform(translationX:-28 * way,y:0) } } }
        // Its shape changes once, when it is known what is in it.
        var shown = false
        let wait = Task { try? await Task.sleep(for:.milliseconds(120)); if !Task.isCancelled, !shown { shown = true; go() } }
        Task { var next = await load(); wait.cancel(); if next.title.isEmpty { next.title = item.title }; guard on, stack.last === new else { return }; new.show(next,most:room); shown = true; go(); UIAccessibility.post(notification:.layoutChanged,argument:new.first) }
    }
    private func pop() {
        guard stack.count > 1, let old = stack.popLast(), let new = page else { return }
        TouchFeedback.shared.play(.retract)
        let way:CGFloat = effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        morph { self.seat(new); old.alpha = 0; if !self.still { old.transform = CGAffineTransform(translationX:36 * way,y:0) } } _: { old.removeFromSuperview() }
    }
    private func run(_ item:KitItem?) {
        guard let item else { pop(); return }
        guard !item.off else { TouchFeedback.shared.play(.effortLimit); page?.explain(item); return }
        if item.page != nil { push(item); return }
        TouchFeedback.shared.play(item.danger ? .warning : .traitSnap)
        close(); item.act?()
    }

    // MARK: A finger, a pointer, a Pencil or keys

    func track(_ point:CGPoint) {
        moved = true
        if let peer = peers.first(where:{ $0.frame.contains(point) && !$0.frame.contains(CGPoint(x:from.midX,y:from.midY)) }) { hold?.cancel(); ended = nil; peer.open(); return }
        light(point,dwell:0.34)
    }
    func drop(_ point:CGPoint) { hold?.cancel(); guard let page, glass.frame.contains(point) else { return }; page.light(nil); if let at = page.at(convert(point,to:page)) { page.press(at) } }
    private func light(_ point:CGPoint,dwell:Double) {
        guard let page else { return }
        let at = glass.frame.contains(point) ? page.at(convert(point,to:page)) : nil
        guard page.light(at) else { return }
        hold?.cancel()
        guard let at, let item = page.item(at), item.page != nil, !item.off else { return }
        let work = DispatchWorkItem { [weak self,weak page] in guard let self, on, self.page === page else { return }; run(item) }
        hold = work; DispatchQueue.main.asyncAfter(deadline:.now() + dwell,execute:work)
    }
    @objc private func press(_ press:UILongPressGestureRecognizer) {
        let at = press.location(in:self)
        switch press.state {
        case .began: moved = false; if glass.frame.contains(at) { light(at,dwell:.infinity) } else { close() }
        case .changed: if page?.isDragging == true { page?.light(nil); hold?.cancel() } else if glass.frame.contains(at) { light(at,dwell:.infinity) } else { page?.light(nil) }
        case .ended: if page?.isDragging != true { drop(at) } else { page?.light(nil) }
        default: page?.light(nil)
        }
    }
    @objc private func hover(_ hover:UIHoverGestureRecognizer) {
        let at = hover.location(in:self)
        switch hover.state { case .began,.changed: if let peer = peers.first(where:{ $0.frame.contains(at) && !$0.frame.contains(CGPoint(x:from.midX,y:from.midY)) }) { ended = nil; peer.open() } else { light(at,dwell:0.24) }
        default: page?.light(nil); hold?.cancel() }
    }
    @objc private func back(_ pan:UIPanGestureRecognizer) {
        let way:CGFloat = effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1, x = max(0,pan.translation(in:self).x * way)
        guard let page, stack.count > 1 else { return }
        switch pan.state {
        case .changed: page.light(nil); if !still { page.transform = CGAffineTransform(translationX:x * way,y:0) }; page.alpha = max(0.2,1 - x / 260)
        case .ended,.cancelled: if x > 70 || pan.velocity(in:self).x * way > 500 { pop() } else { morph { page.transform = .identity; page.alpha = 1 } }
        default: break
        }
    }
    func gestureRecognizer(_ one:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool { true }
    override func gestureRecognizerShouldBegin(_ one:UIGestureRecognizer) -> Bool { guard let pan = one as? UIPanGestureRecognizer else { return true }; let speed = pan.velocity(in:self); return stack.count > 1 && abs(speed.x) > abs(speed.y) * 1.4 }
    override var canBecomeFirstResponder:Bool { on }
    override var keyCommands:[UIKeyCommand]? {
        [(UIKeyCommand.inputUpArrow,#selector(keyUp)),(UIKeyCommand.inputDownArrow,#selector(keyDown)),(UIKeyCommand.inputLeftArrow,#selector(keyBack)),(UIKeyCommand.inputRightArrow,#selector(keyInto)),("\r",#selector(keyGo)),(UIKeyCommand.inputEscape,#selector(keyEnd))].map { let key = UIKeyCommand(input:$0.0,modifierFlags:[],action:$0.1); key.wantsPriorityOverSystemBehavior = true; return key }
    }
    @objc private func keyUp() { page?.step(-1) }
    @objc private func keyDown() { page?.step(1) }
    @objc private func keyBack() { pop() }
    @objc private func keyInto() { if let page, let at = page.lit, page.item(at)?.page != nil { page.press(at) } }
    @objc private func keyGo() { if let page, let at = page.lit { page.press(at) } }
    @objc private func keyEnd() { close() }
}

/// The tail of a menu: it stands on the edge that looks at what the menu belongs to.
final class KitTail:UIView {
    override class var layerClass:AnyClass { CAShapeLayer.self }
    private static let wide:CGFloat = 22, high:CGFloat = 9
    init() {
        super.init(frame:CGRect(x:0,y:0,width:Self.wide,height:Self.high)); isUserInteractionEnabled = false
        let path = UIBezierPath(); let w = Self.wide, h = Self.high
        path.move(to:.zero)
        path.addCurve(to:CGPoint(x:w / 2 - 2,y:h - 1),controlPoint1:CGPoint(x:5,y:0),controlPoint2:CGPoint(x:w / 2 - 5,y:h - 3))
        path.addQuadCurve(to:CGPoint(x:w / 2 + 2,y:h - 1),controlPoint:CGPoint(x:w / 2,y:h + 0.6))
        path.addCurve(to:CGPoint(x:w,y:0),controlPoint1:CGPoint(x:w / 2 + 5,y:h - 3),controlPoint2:CGPoint(x:w - 5,y:0))
        path.close(); (layer as! CAShapeLayer).path = path.cgPath
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (one:KitTail,_) in one.paint() }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func didMoveToWindow() { super.didMoveToWindow(); paint() }
    private func paint() { (layer as! CAShapeLayer).fillColor = TideTheme.floating.color.resolvedColor(with:traitCollection).withAlphaComponent(0.94).cgColor }
    func seat(_ menu:CGRect,_ from:CGRect) {
        let half = Self.high / 2, x = min(menu.maxX - 34,max(menu.minX + 34,from.midX)), y = min(menu.maxY - 34,max(menu.minY + 34,from.midY))
        transform = .identity
        if menu.maxY <= from.minY { center = CGPoint(x:x,y:menu.maxY + half - 0.5) }
        else if menu.minY >= from.maxY { center = CGPoint(x:x,y:menu.minY - half + 0.5); transform = CGAffineTransform(rotationAngle:.pi) }
        else if menu.minX >= from.maxX { center = CGPoint(x:menu.minX - half + 0.5,y:y); transform = CGAffineTransform(rotationAngle:.pi / 2) }
        else { center = CGPoint(x:menu.maxX + half - 0.5,y:y); transform = CGAffineTransform(rotationAngle:-.pi / 2) }
    }
}
