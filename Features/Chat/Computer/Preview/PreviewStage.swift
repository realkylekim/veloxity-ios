import Combine
import UIKit

/// Shows a preview over the app: as a small window beside a conversation, in one half of a device that folds or is wide,
/// or in full. The page is always the same one and never loads again because it moves.
@MainActor final class PreviewStage {
    static let shared = PreviewStage()
    private(set) var panel:PreviewPanel?
    private var watch:Set<AnyCancellable> = [], offer:PreviewOffer?
    private let desk = PreviewDesk.shared

    func start() {
        desk.start()
        desk.show = { [weak self] page,person in self?.show(page,person) }
        // Whatever lies under a computer in full stays out of reach, also while a preview shares the screen with it.
        NotificationCenter.default.publisher(for:ComputerStage.moved).sink { [weak self] _ in DispatchQueue.main.async { self?.quiet() } }.store(in:&watch)
        desk.objectWillChange.sink { [weak self] _ in DispatchQueue.main.async { self?.offers() } }.store(in:&watch)
    }
    private func show(_ page:PreviewPage,_ person:Bool) {
        guard page.place == nil else { return }
        guard let window = stand(page.computer), UIApplication.shared.applicationState == .active else { return }
        // Asked for in another window than the one it is in, it comes along.
        if let panel, person, panel.superview !== window { panel.move(window); moved() }
        if let panel { if person, panel.level == .float { panel.go(panel.home) }; return }
        // What a Dot opens comes in small. Whoever asked for it wants to see it.
        let made = PreviewPanel(); panel = made; made.enter(window,person ? nil : .float)
        moved()
    }
    func open(_ url:URL,on computer:UUID) { desk.open(url,on:computer) }
    func close() {
        guard let panel else { return }
        self.panel = nil
        for page in desk.pages(in:nil) { desk.close(page) }
        moved(); panel.leave { [weak self] in self?.moved() }
    }
    /// The window somebody looks at: the one a computer has for itself when that is in front, or else the app.
    private func stand(_ computer:UUID) -> UIWindow? {
        let app = UIApplication.shared.homeWindow
        let own = ComputerScenes.all.first { $0.room.computer == computer && !$0.room.gone && $0.window?.windowScene?.activationState == .foregroundActive }?.window
        // With both on the screen the computer in the app goes first, when it is there in full.
        if own != nil, app?.windowScene?.activationState == .foregroundActive, ComputerStage.shared.panel?.level == .full { return app }
        return own ?? app
    }
    /// A window goes. What was shown over it belongs to the app and goes back there.
    func left(_ window:UIWindow?) {
        guard let window else { return }
        if offer?.superview === window { offer?.removeFromSuperview(); offer = nil }
        guard let panel, panel.superview === window || panel.superview == nil, let app = UIApplication.shared.homeWindow, app !== window else { return }
        panel.move(app); moved()
    }
    /// Whether it is in the window of the app, where the conversation and the computer make room for it.
    private var home:PreviewPanel? { panel.flatMap { $0.superview === UIApplication.shared.homeWindow ? $0 : nil } }
    func near(_ window:UIWindow?) -> Bool { window != nil && (panel?.superview === window || offer?.superview === window) }
    private func quiet() { UIApplication.shared.homeWindow?.rootViewController?.view.accessibilityElementsHidden = near(UIApplication.shared.homeWindow) && ComputerStage.shared.panel?.level == .full }
    func moved() { NotificationCenter.default.post(name:ComputerStage.moved,object:nil); ComputerStage.shared.panel?.refold() }
    /// It has one half, and whatever else is there has the other.
    var halves:Bool { home?.level == .side }
    var homeSide:Int? { guard let panel = home, panel.level == .side else { return nil }; return panel.posture == .desk ? 1 : 0 }
    /// The half that is left, in the window of the app.
    var rest:CGRect? { home?.rest }

    /// A server came up: one button, for a moment, wherever the person is.
    private func offers() {
        defer { quiet() }
        if let old = offer, old.server.id != desk.fresh?.id { offer = nil; old.leave() }
        guard offer == nil, let server = desk.fresh, let window = stand(server.computer), UIApplication.shared.applicationState == .active else { return }
        let made = PreviewOffer(server) { [weak self] in self?.desk.seen(server); self?.open(server.address,on:server.computer) }
        offer = made; made.enter(window)
    }
}

final class PreviewPanel:UIView,UIGestureRecognizerDelegate {
    enum Level { case float, side, full }
    private(set) var level = Level.full
    let room = PreviewRoom()
    private var call:KitMenuCall?
    private let owner = UIViewController(), veil = UIView()
    private weak var window_:UIWindow?
    private var link:CADisplayLink?, motion = PanelMotion(), pose = PanelPose(frame:.zero), resting = true, last:CFTimeInterval = 0
    private var keep = FloatRest.load("preview.float.rest"), grabs = 0, middle = CGPoint.zero, wish:CGFloat = 0, warned = false, searched:CFTimeInterval = 0, floor:CGFloat = 0
    private var seen:(FoldLayout,CGRect)?
    /// It was beside the rest until the device was closed.
    private var sided = false
    private var still:Bool { UIAccessibility.isReduceMotionEnabled }

    init() {
        super.init(frame:.zero)
        accessibilityIdentifier = "preview.panel"
        layer.shadowColor = UIColor.black.cgColor; layer.shadowRadius = 18; layer.shadowOffset = CGSize(width:0,height:8)
        owner.view = self; owner.addChild(room); addSubview(room.view); room.didMove(toParent:owner)
        room.view.layer.cornerCurve = .continuous; room.bar.shrinks = ("chevron.down","Small window")
        addSubview(veil); veil.isAccessibilityElement = true; veil.accessibilityTraits = .button; veil.accessibilityLabel = ComputerAgent.say("Preview"); veil.accessibilityHint = ComputerAgent.say("Show all of it")
        veil.accessibilityCustomActions = [UIAccessibilityCustomAction(name:ComputerAgent.say("Close preview")) { _ in PreviewStage.shared.close(); return true }]
        veil.addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(tap)))
        for one in [UIPanGestureRecognizer(target:self,action:#selector(carry(_:))),UIPinchGestureRecognizer(target:self,action:#selector(spread(_:)))] { one.delegate = self; veil.addGestureRecognizer(one) }
        let call = KitMenuCall(veil); self.call = call
        call.ask = { [weak self] at in
            guard let self else { return nil }
            return (CGRect(origin:at,size:.zero),{ [weak self] in KitPage(groups:[[
                KitItem(title:ComputerAgent.say("Reload"),icon:"arrow.clockwise") { self?.room.page?.reload() },
                KitItem(title:ComputerAgent.say("Full screen"),icon:"arrow.up.left.and.arrow.down.right") { self?.go(.full) }],
                [KitItem(title:ComputerAgent.say("Close preview"),icon:"xmark") { PreviewStage.shared.close() }]]) })
        }
        room.want = { [weak self] in self?.want($0) }
        room.ways = { [weak self] in
            guard let self else { return [] }
            var all:[(String,String,PreviewRoom.Want)] = []
            if level != .full { all.append(("Full screen","arrow.up.left.and.arrow.down.right",.full)) }
            if level != .side, posture != .phone { all.append((superview === UIApplication.shared.homeWindow ? "Beside the conversation" : "Beside the computer","rectangle.split.2x1",.side)) }
            all.append(("Small window","pip",.float))
            if ComputerScenes.possible { all.append(("Open in its own window","macwindow",.window)) }
            return all
        }
    }
    required init?(coder:NSCoder) { fatalError() }

    // MARK: Where it is

    private var crease:CGRect? {
        guard #available(iOS 27.1,*), let window = window_, window.rootViewController is DuoWorkspace else { return nil }
        return window.reservedRegions(kind:.division).first { $0.frame.intersects(window.bounds) }?.frame
    }
    var posture:FoldLayout {
        guard let window = window_ else { return .phone }
        return FoldLayout.resolve(usable:window.bounds.inset(by:window.safeAreaInsets).size,division:crease,compact:window.traitCollection.horizontalSizeClass == .compact,minimumColumn:320)
    }
    /// Where it grows to: beside the conversation when both have room.
    var home:Level { posture == .phone ? .full : .side }
    /// The far half, or the one that stands upright when the device is folded like a laptop.
    private var half:CGRect {
        guard let window = window_ else { return .zero }
        let all = window.bounds
        switch posture {
        case .desk: return CGRect(x:0,y:0,width:all.width,height:crease?.minY ?? all.midY)
        case .book: let x = crease?.maxX ?? all.midX; return CGRect(x:x,y:0,width:all.width - x,height:all.height)
        case .spread: let x = (all.width * 0.5).rounded(); return CGRect(x:x + 1,y:0,width:all.width - x - 1,height:all.height)
        default: return all
        }
    }
    var rest:CGRect? {
        guard level == .side, let window = window_ else { return nil }
        let all = window.bounds, mine = half
        if posture == .desk { let y = crease?.maxY ?? mine.maxY; return CGRect(x:0,y:y,width:all.width,height:all.height - y) }
        return CGRect(x:0,y:0,width:crease?.minX ?? mine.minX - 1,height:all.height)
    }
    private var space:FloatRoom {
        guard let window = window_ else { return FloatRoom(screen:.zero,area:.zero,shape:1) }
        let safe = window.safeAreaInsets, all = window.bounds, now = CACurrentMediaTime()
        // Going through all views is not for every frame.
        if now - searched > 0.25 { searched = now; floor = ComputerPanel.find(GlassInput.self,window).map { $0.convert($0.bounds,to:window).minY - 10 } ?? all.height - max(12,safe.bottom + 4) }
        let top = safe.top + 52
        return FloatRoom(screen:all,area:CGRect(x:safe.left + 12,y:top,width:all.width - safe.left - safe.right - 24,height:max(120,min(floor,all.height - safe.bottom - 8) - top)),shape:1.5)
    }
    private var others:[CGRect] {
        let computer = ComputerStage.shared.panel.flatMap { $0.level == .full ? nil : $0.frame }
        return [computer,CompanionFloat.shared.smallFrame,VoiceCallPiPCoordinator.shared.portalView?.smallFrame].compactMap { $0 }
    }
    private var goal:PanelPose {
        guard let window = window_ else { return PanelPose(frame:.zero) }
        switch level {
        case .float: return PanelPose(frame:space.frame(keep,avoiding:others),small:1,full:0,away:0)
        case .side: return PanelPose(frame:half,small:0,full:1)
        case .full: return PanelPose(frame:window.bounds,small:0,full:1)
        }
    }
    func enter(_ window:UIWindow,_ to:Level?) {
        window_ = window; level = to ?? .full; if to == nil { level = home }
        window.addSubview(self); room.mini = level == .float; seen = (posture,window.bounds)
        motion.snap(goal); apply(true); layoutIfNeeded(); alpha = 0
        if !still { transform = level == .float ? CGAffineTransform(scaleX:0.9,y:0.9) : CGAffineTransform(translationX:0,y:level == .full ? 60 : 0) }
        UIView.animate(withDuration:still ? 0.18 : 0.38,delay:0,usingSpringWithDamping:0.9,initialSpringVelocity:0,options:[.allowUserInteraction]) { self.alpha = 1; self.transform = .identity }
        let link = CADisplayLink(target:Follow(self),selector:#selector(Follow.tick(_:))); link.preferredFrameRateRange = .init(minimum:10,maximum:30,preferred:15); link.add(to:.main,forMode:.common); self.link = link
        accessibilityViewIsModal = level == .full
        UIAccessibility.post(notification:.screenChanged,argument:self)
    }
    /// Into another window as it is. The one it leaves gets its whole room back.
    func move(_ window:UIWindow) {
        let was = level; level = .full; squeeze(); link?.invalidate(); link = nil; last = 0; removeFromSuperview()
        enter(window,was)
    }
    private final class Follow:NSObject { weak var panel:PreviewPanel?; init(_ panel:PreviewPanel) { self.panel = panel }; @objc func tick(_ link:CADisplayLink) { panel?.follow(link) } }
    private func follow(_ link:CADisplayLink) {
        let now = link.targetTimestamp, time = last == 0 ? 1 / 60 : min(0.05,CGFloat(now - last)); last = now
        guard let window = window_ else { return }
        // A fold is a movement and not an event. When the halves are gone it takes the whole, and the other way round.
        let place = (posture,half)
        if let seen, seen.0 != place.0 || seen.1 != place.1 {
            let was = seen.0; self.seen = place
            // Closed there is no room beside it. Opened again it stands where it stood.
            if level == .side, posture == .phone { level = .full; sided = true }
            else if level == .full, sided && posture != .phone || (was == .phone || was == .spread) && (posture == .book || posture == .desk) { level = .side; sided = false }
            PreviewStage.shared.moved(); motion.snap(goal); apply(true); return
        }
        seen = place; squeeze()
        if window.subviews.last !== self, level == .float { window.bringSubviewToFront(self) }
        let goal = goal
        if resting, grabs == 0 { if pose.near(goal) { return }; if level != .float { motion.snap(goal); apply(true); return }; wake() }
        if grabs == 0 { motion.aim(goal) } else { var held = goal; held.frame = pose.frame; motion.aim(held) }
        motion.step(time); apply(false)
        if grabs == 0, motion.settled { resting = true; self.link?.preferredFrameRateRange = .init(minimum:10,maximum:30,preferred:15); motion.snap(goal); apply(true) }
    }
    /// On a wide display without a fold the app itself makes room, as it does beside another app.
    private func squeeze() {
        guard let home = window_?.rootViewController, let all = window_?.bounds else { return }
        let goal = level == .side && posture == .spread ? rest ?? all : all
        guard home.view.frame != goal, home.presentedViewController == nil else { return }
        // Narrow columns only where a window of this width would have them too.
        if goal != all, goal.width < 600 { home.traitOverrides.horizontalSizeClass = .compact } else { home.traitOverrides.remove(UITraitHorizontalSizeClass.self) }
        UIView.animate(withDuration:still ? 0 : 0.3,delay:0,options:[.allowUserInteraction,.curveEaseOut]) { home.view.frame = goal; home.view.layoutIfNeeded() }
    }
    private func wake() { resting = false; link?.preferredFrameRateRange = .init(minimum:80,maximum:120,preferred:120) }
    private func apply(_ exact:Bool) {
        let next = motion.pose; pose = next
        center = CGPoint(x:next.frame.midX,y:next.frame.midY)
        if bounds.size != next.frame.size { bounds.size = next.frame.size; setNeedsLayout(); layoutIfNeeded() }
        let round = 24 * next.small + (1 - next.full) * 8; room.view.layer.cornerRadius = min(28,round)
        layer.shadowOpacity = Float(0.24 * next.small)
        if next.small > 0.01 { layer.shadowPath = UIBezierPath(roundedRect:bounds,cornerRadius:round).cgPath }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        room.view.frame = bounds; veil.frame = bounds; veil.isHidden = level != .float; bringSubviewToFront(veil)
    }
    func go(_ next:Level,_ speed:CGPoint = .zero) {
        guard next != level || speed != .zero else { return }
        let was = level; level = next; sided = false
        if was != next { TouchFeedback.shared.play(next == .float ? .retract : .expand) }
        window_?.bringSubviewToFront(self)
        // The page keeps its layout on the way to small. Growing, it gets its real room at once and is not laid out in every frame.
        room.mini = next == .float
        motion.tune(response:0.4,ratio:still || next != .float ? 1 : 0.8); if speed != .zero { motion.push(speed) }
        accessibilityViewIsModal = next == .full; wake(); setNeedsLayout()
        if still, was != next { UIView.animate(withDuration:0.1,animations:{ self.alpha = 0 }) { _ in self.motion.snap(self.goal); self.apply(true); UIView.animate(withDuration:0.16) { self.alpha = 1 } } }
        if was != next { PreviewStage.shared.moved(); UIAccessibility.post(notification:.layoutChanged,argument:next == .float ? veil : room.bar) }
    }
    private func want(_ want:PreviewRoom.Want) {
        switch want {
        case .shrink,.float: go(.float)
        case .full: go(.full)
        case .side: go(home)
        case .window: if let page = room.page { PreviewScenes.open(page); if PreviewDesk.shared.pages(in:nil).isEmpty { PreviewStage.shared.close() } }
        case .close: PreviewStage.shared.close()
        }
    }
    func leave(_ done:@escaping ()->Void) {
        link?.invalidate(); link = nil; isUserInteractionEnabled = false; level = .full; squeeze()
        UIView.animate(withDuration:0.22,delay:0,options:[.beginFromCurrentState,.curveEaseOut]) { self.alpha = 0; if !self.still { self.transform = CGAffineTransform(scaleX:0.96,y:0.96) } } completion:{ _ in self.room.frame.show(nil); self.removeFromSuperview(); self.owner.view = nil; done() }
    }
    override func accessibilityPerformEscape() -> Bool { level == .float ? PreviewStage.shared.close() : go(.float); return true }

    // MARK: The small window

    @objc private func tap() { go(home) }
    private func grab() { if grabs == 0 { middle = CGPoint(x:pose.frame.midX,y:pose.frame.midY); wish = pose.frame.width; warned = false; wake() }; grabs += 1 }
    private func hold() {
        let space = space, size = space.size(space.stretch(wish))
        motion.hold(CGRect(x:middle.x - size.width / 2,y:space.give(middle.y,size.height) - size.height / 2,width:size.width,height:size.height)); apply(false)
        let over = space.leaves(pose.frame,0); if over != warned { warned = over; TouchFeedback.shared.play(.detent) }
        alpha = over ? 0.6 : 1
    }
    private func release(_ speed:CGPoint) {
        grabs = max(0,grabs - 1); guard grabs == 0 else { return }
        let space = space
        // Thrown out over the side it is closed. The servers go on, and the offer to look comes back with their list.
        if space.leaves(pose.frame,speed.x) { TouchFeedback.shared.play(.retract); PreviewStage.shared.close(); return }
        alpha = 1
        if abs(space.width(wish) - space.width(keep.width)) > 1 { keep.width = space.width(wish) }
        keep = space.land(pose.frame,speed,keep); keep.stashed = false; keep.save("preview.float.rest"); go(.float,speed); TouchFeedback.shared.play(.settle)
    }
    @objc private func carry(_ pan:UIPanGestureRecognizer) {
        switch pan.state {
        case .began: grab()
        case .changed: let by = pan.translation(in:window_); pan.setTranslation(.zero,in:window_); middle.x += by.x; middle.y += by.y; hold()
        case .ended,.cancelled: release(pan.state == .ended ? pan.velocity(in:window_) : .zero)
        default: break
        }
    }
    @objc private func spread(_ pinch:UIPinchGestureRecognizer) {
        switch pinch.state {
        case .began: grab()
        case .changed: let share = pinch.scale; pinch.scale = 1; wish = min(1400,max(40,wish * share)); hold()
        case .ended,.cancelled: release(.zero)
        default: break
        }
    }
    func gestureRecognizer(_ one:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool { one.view === veil && other.view === veil && !(one is UITapGestureRecognizer) && !(other is UITapGestureRecognizer) }
}
/// One button that says which server is there and shows it.
final class PreviewOffer:UIControl {
    let server:LocalServer
    private let glass = UIVisualEffectView(effect:glassMaterial(interactive:true)), mark = UIImageView(), label = UILabel()
    private let act:()->Void
    init(_ server:LocalServer,_ act:@escaping ()->Void) {
        self.server = server; self.act = act; super.init(frame:.zero)
        accessibilityIdentifier = "preview.offer"
        glass.isUserInteractionEnabled = false; if UIAccessibility.isReduceTransparencyEnabled { glass.backgroundColor = TideTheme.floating.color }
        addSubview(glass); glass.contentView.addSubview(mark); glass.contentView.addSubview(label)
        mark.image = glyph("eye",withConfiguration:UIImage.SymbolConfiguration(pointSize:16,weight:.medium)); mark.tintColor = TideTheme.ink.color; mark.contentMode = .scaleAspectFit
        label.font = .face(forTextStyle:.subheadline); label.adjustsFontForContentSizeCategory = true; label.maximumContentSizeCategory = .accessibilityMedium; label.textColor = TideTheme.ink.color; label.lineBreakMode = .byTruncatingTail
        label.text = L10n.filled("Preview %@ on port %@",table:.computer,[server.kind == .other ? (server.title.isEmpty ? "HTTP" : server.title) : server.kind.displayName,String(server.port)])
        isAccessibilityElement = true; accessibilityTraits = .button; accessibilityLabel = label.text
        addAction(UIAction { [weak self] _ in TouchFeedback.shared.play(.confirm); self?.act() },for:.touchUpInside)
        addGestureRecognizer(UISwipeGestureRecognizer(target:self,action:#selector(dismiss)).with { $0.direction = .up })
    }
    required init?(coder:NSCoder) { fatalError() }
    override var isHighlighted:Bool { didSet { UIView.animate(withDuration:0.12,delay:0,options:[.beginFromCurrentState,.allowUserInteraction]) { self.transform = self.isHighlighted ? CGAffineTransform(scaleX:0.97,y:0.97) : .identity } } }
    func enter(_ window:UIWindow) {
        window.addSubview(self)
        let size = label.intrinsicContentSize, wide = min(window.bounds.width - 32,size.width + 62), high = max(48,size.height + 22)
        frame = CGRect(x:(window.bounds.width - wide) / 2,y:max(window.safeAreaInsets.top + 56,84),width:wide,height:high)
        glass.frame = bounds; glass.roundGlass(high / 2); mark.frame = CGRect(x:18,y:(high - 20) / 2,width:20,height:20); label.frame = CGRect(x:46,y:0,width:wide - 62,height:high)
        if effectiveUserInterfaceLayoutDirection == .rightToLeft { mark.frame.origin.x = wide - 38; label.frame.origin.x = 16 }
        alpha = 0; if !UIAccessibility.isReduceMotionEnabled { transform = CGAffineTransform(translationX:0,y:-14) }
        UIView.animate(withDuration:0.32,delay:0,usingSpringWithDamping:0.86,initialSpringVelocity:0,options:[.allowUserInteraction]) { self.alpha = 1; self.transform = .identity }
        TouchFeedback.shared.play(.settle); UIAccessibility.post(notification:.announcement,argument:label.text)
    }
    @objc private func dismiss() { PreviewDesk.shared.seen(server) }
    func leave() { isUserInteractionEnabled = false; UIView.animate(withDuration:0.2,delay:0,options:[.beginFromCurrentState,.curveEaseOut]) { self.alpha = 0; if !UIAccessibility.isReduceMotionEnabled { self.transform = CGAffineTransform(translationX:0,y:-10) } } completion:{ _ in self.removeFromSuperview() } }
}
private extension UISwipeGestureRecognizer { func with(_ body:(UISwipeGestureRecognizer)->Void) -> UISwipeGestureRecognizer { body(self); return self } }
