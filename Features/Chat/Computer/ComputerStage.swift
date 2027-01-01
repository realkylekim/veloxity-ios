import Combine
import UIKit

/// Shows the computer a Dot works on. The picture is the real one, and the pointer stands where the next press lands.
/// A strip above the message field grows into a card, a small window that can be put anywhere, or the whole screen.
@MainActor final class ComputerStage {
    static let shared = ComputerStage()
    static let moved = Notification.Name("computer.stage.moved")
    private(set) var panel:ComputerPanel?
    private var watch:Set<AnyCancellable> = [], inner:AnyCancellable?, queued = false
    private weak var shown:ComputerSession?
    /// Another computer beside the one that is shown, on a device that has room for two.
    var second:ComputerSecond?
    /// Opens a computer for the person, in full.
    func open(_ id:UUID,program:String? = nil,small:Bool = false) {
        guard let book = ComputerBook.shared[id] else { return }
        Task { [weak self] in
            do { let session = try await ComputerAgent.shared.connect(book); if session.link.abilities.contains(.screen) { _ = try await session.show() } else if !session.terminals.contains(where:\.live) { _ = try await ShellTools.open("",session,ComputerAgent.person,title:ComputerAgent.say("Terminal")) }; self?.agent.takeOver(id); if small { self?.refresh(); self?.panel?.go(.float) }; if let program { try await session.start(program) } }
            catch { self?.panel?.news.show(ComputerText.fault(error),stays:false) }
        }
    }
    private let agent = ComputerAgent.shared
    /// Somebody made it small to keep it in sight, so it stays when the Dot is done, until the computer closes or they end it.
    private var kept = false
    /// It restarts by itself in a moment. Until then its last picture stays where it is.
    var between = false { didSet { if !between { soon() } } }

    func start() {
        RuntimeKeeper.shared.frames = { FrameBeat.shared.limit(Float($0)) }
        RuntimeKeeper.shared.drawn = { let sum = FrameBeat.shared.count; return (sum.pictures,sum.chip) }
        agent.ask = { preview in await AgentStage.shared.ask(.change(preview)) }
        agent.objectWillChange.sink { [weak self] _ in self?.soon() }.store(in:&watch)
        NotificationCenter.default.addObserver(forName:UIApplication.didBecomeActiveNotification,object:nil,queue:.main) { [weak self] _ in MainActor.assumeIsolated { self?.soon() } }
    }
    private func soon() {
        guard !queued else { return }
        queued = true
        DispatchQueue.main.async { [weak self] in self?.queued = false; self?.refresh() }
    }
    private func refresh() {
        guard !between else { return }
        // Whoever watches in full is not thrown out because an answer ended.
        if agent.phase != .idle { kept = false } else if panel?.level == .float || panel?.level == .full { kept = true }
        // One that has a window of its own is not shown here as well. When only a program of it has one, the rest stays here.
        guard agent.phase != .idle || kept, let session = agent.sessions.first(where:{ $0.id == agent.current }), agent.apart[session.id] == nil || panel != nil && !ComputerScenes.whole(session.id) else { leave(); return }
        if panel == nil {
            guard UIApplication.shared.applicationState == .active, let window = UIApplication.shared.homeWindow else { return }
            let made = ComputerPanel(agent)
            made.enter(window)
            panel = made
            NotificationCenter.default.post(name:Self.moved,object:nil)
        }
        if shown !== session { shown = session; inner = session.objectWillChange.sink { [weak self] _ in self?.soon() } }
        panel?.show(session)
    }
    /// The person ends it, also when nothing is running any more.
    func close() { kept = false; agent.stop(); if agent.phase == .idle { leave() } }
    private func leave() {
        kept = false
        guard let panel else { return }
        if second != nil { beside(nil) }
        self.panel = nil; shown = nil; inner = nil
        agent.watched = 0
        panel.leave { NotificationCenter.default.post(name:Self.moved,object:nil) }
    }
    /// In full it may be turned, whatever the rest of the app does on a phone.
    var turns:Bool { panel?.level == .full }
    /// The room it takes above the message field.
    var room:CGFloat { panel.map { $0.level == .strip || $0.level == .card ? $0.docked + 10 : 0 } ?? 0 }
}

final class ComputerPanel:UIView,UIGestureRecognizerDelegate {
    let fromEdge = StageFirst()
    enum Level:Int { case strip, card, float, full }
    private(set) var level:Level = UserDefaults.standard.object(forKey:"computer.preview.level").flatMap { ($0 as? Int).flatMap(Level.init) } ?? .card
    let agent:ComputerAgent
    private(set) weak var session:ComputerSession?
    /// What the person chose to look at, until the Dot turns to something else.
    enum Source:Equatable { case screen, terminal(String) }
    private(set) var source:Source?
    private var pinned = false
    private let glass = UIVisualEffectView(effect:nil), head = UIView(), doing = UILabel(), place = UILabel(), ring = LoadRing(icon:"display")
    private let pause = ComputerPanel.round("pause.fill"), halt = ComputerPanel.round("stop.fill")
    let hands = ScreenHands(), helm = ComputerHelm()
    var windows = Windows(), fits:[UUID:Bool] = [:], fitted:DispatchWorkItem?
    let shade = UIControl(), finder = PaletteBox()
    var fold = PanelFold()
    /// What the person is showing their Dots right now.
    var teaching:ComputerTeach?
    let news = HelmNews()
    let stage = UIView()
    let canvas = ScreenCanvas(), field = SeamField(), drawer = SeamDrawer(), wording = HandsWords()
    private let terminal = TerminalView(), pointer = PagePointer(), veil = UIView()
    private let tools = UIVisualEffectView(effect:nil), pick = PressFeedbackButton(type:.custom), small = ComputerPanel.round("pip")
    private let twice = UITapGestureRecognizer()
    private(set) weak var input:GlassInput?
    private weak var window_:UIView?
    private var home:UIViewController? { (window_ as? UIWindow)?.rootViewController }
    private var link:CADisplayLink?, extra:CGFloat = 0, pressed = 0, asked = false
    private var motion = PanelMotion(), pose = PanelPose(frame:.zero), resting = true, dragging = false, landing = false, last:CFTimeInterval = 0
    /// The small window in somebody's fingers: where its middle and its width would be without anything giving way.
    private var grabs = 0, middle = CGPoint.zero, wish:CGFloat = 0, wasAway = false, warned = false
    private var rest = FloatRest.load(), sent = false, lost:CFTimeInterval = 0, searched:CFTimeInterval = 0
    private let handle = UIVisualEffectView(effect:glassMaterial(interactive:true)), bar = UIView()
    private weak var ribbon:TabRibbon?
    /// A search field that floats at the bottom of a page.
    private weak var search:UIView?
    private(set) var zoom:CGFloat = 1
    private(set) var slide = CGPoint.zero, board:CGFloat = 0
    private var before:(zoom:CGFloat,slide:CGPoint)?
    private let strip:CGFloat = 64, inset:CGFloat = 7, corner:CGFloat = 32, hair:CGFloat = 1.5

    /// In a window of its own it fills it, and only knows the computer that window is for.
    let own:Bool
    init(_ agent:ComputerAgent,own:Bool = false) {
        self.agent = agent; self.own = own
        super.init(frame:.zero)
        accessibilityIdentifier = "computer-preview"
        glass.effect = glassMaterial()
        if UIAccessibility.isReduceTransparencyEnabled { glass.backgroundColor = TideTheme.floating.color }
        addSubview(glass)
        for (label,style,ink) in [(doing,UIFont.TextStyle.subheadline,TideTheme.ink.color),(place,.footnote,TideTheme.secondary.color)] {
            label.font = .face(forTextStyle:style)
            label.adjustsFontForContentSizeCategory = true
            label.maximumContentSizeCategory = .extraExtraLarge
            label.textColor = ink
            label.lineBreakMode = .byTruncatingTail
            head.addSubview(label)
        }
        doing.accessibilityTraits = .updatesFrequently
        for view in [ring,pause,halt] { head.addSubview(view) }
        halt.accessibilityLabel = say("Stop the computer"); small.accessibilityLabel = say("Small window")
        small.addAction(UIAction { [weak self] _ in self?.go(.float) },for:.touchUpInside)
        halt.addAction(UIAction { [weak self] _ in TouchFeedback.shared.play(.confirm); self?.end() },for:.touchUpInside)
        pause.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            TouchFeedback.shared.play(.detent)
            phase == .working ? agent.pause() : give()
        },for:.touchUpInside)
        stage.clipsToBounds = true
        stage.layer.cornerCurve = .continuous
        stage.backgroundColor = .black
        for view in [canvas,terminal,hands,field,pointer,wording,veil] as [UIView] { stage.addSubview(view) }
        veil.isAccessibilityElement = true
        veil.accessibilityTraits = .button
        tools.effect = glassMaterial(interactive:true)
        tools.contentView.layer.cornerCurve = .continuous; tools.contentView.clipsToBounds = true
        pick.titleLabel?.font = .face(forTextStyle:.footnote)
        pick.titleLabel?.lineBreakMode = .byTruncatingTail
        pick.setTitleColor(TideTheme.ink.color,for:.normal)
        pick.opens { [weak self] in self?.menu() ?? KitPage() }
        pick.accessibilityHint = say("Choose what is shown")
        for view in [pick,small] as [UIView] { view.backgroundColor = .clear; tools.contentView.addSubview(view) }
        glass.contentView.addSubview(stage); glass.contentView.addSubview(head)
        addSubview(tools); addSubview(news); addSubview(shade); addSubview(helm); addSubview(drawer); addSubview(finder)
        hands.pencil?.menu = { [weak self] in self?.helm.show(.panel) }
        addInteraction(UIDropInteraction(delegate:self))
        hands.command = { [weak self] name,held,down in self?.key(name,held,down) ?? false }
        // They lie on the picture of a computer in the dark, whatever the rest of the app looks like.
        for view in [helm,news,hands] as [UIView] { view.overrideUserInterfaceStyle = .dark }
        reach(); seams(); stageHands()
        head.addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(tapHead)))
        head.addGestureRecognizer(UIPanGestureRecognizer(target:self,action:#selector(drag(_:))))
        let once = UITapGestureRecognizer(target:self,action:#selector(tapStage)), carry = UIPanGestureRecognizer(target:self,action:#selector(carry(_:))), spread = UIPinchGestureRecognizer(target:self,action:#selector(spread(_:)))
        twice.addTarget(self,action:#selector(tapTwice)); twice.numberOfTapsRequired = 2
        once.require(toFail:twice)
        for one in [once,twice,carry,spread] as [UIGestureRecognizer] { one.delegate = self; veil.addGestureRecognizer(one) }
        // A put away window is only its handle.
        handle.contentView.addSubview(bar); addSubview(handle)
        handle.contentView.clipsToBounds = true; handle.contentView.layer.cornerCurve = .continuous
        handle.contentView.layer.cornerRadius = 12; handle.roundGlass(12); handle.isHidden = true
        bar.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.55); bar.layer.cornerRadius = 2; bar.isUserInteractionEnabled = false
        handle.isAccessibilityElement = true; handle.accessibilityTraits = .button; handle.accessibilityLabel = say("Bring the window back")
        handle.addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(tapHandle)))
        handle.addGestureRecognizer(UIPanGestureRecognizer(target:self,action:#selector(carry(_:))))
        layer.shadowColor = UIColor.black.cgColor; layer.shadowRadius = 16; layer.shadowOffset = CGSize(width:0,height:8); layer.shadowOpacity = 0
        let pinch = UIPinchGestureRecognizer(target:self,action:#selector(pinch(_:)))
        pinch.delegate = self; hands.addGestureRecognizer(pinch)
        terminal.addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(tapTerminal)))
        hands.place = { [weak self] point in self?.spot(point) }
        hands.zoomed = { [weak self] in (self?.zoom ?? 1) > 1.02 }
        field.shell = { [weak self] in if let self, let session { shell(session) } }
        hands.pixels = { [weak self] in guard let self, let size = session?.screen?.size, canvas.frame.width > 1 else { return 1 }; if seamed { return field.pixels / max(0.01,field.transform.a) }; return size.width / canvas.frame.width }
        hands.slide = { [weak self] by in self?.move(by) ?? false }
        hands.moved = { [weak self] _ in self?.follow() }
        hands.typed = { [weak self] in self?.canvas.typed() }
        canvas.wrote = { [weak self] area in self?.follow(writing:area) }
        hands.typing = { [weak self] on in
            guard let self else { return }
            helm.typing = on; field.bar.typing = on
            // With a real keyboard the news of its size comes before the hands have it, and only once.
            if level == .full, !seamed || (field.barRoom == 0) != on { UIView.animate(withDuration:0.25,delay:0,options:[.beginFromCurrentState]) { self.arrange() } }
        }
        canvas.resized = { [weak self] in guard let self else { return }; if !hands.isHidden, source == .screen, let size = session?.screen?.size { hands.start(on:size) }; setNeedsLayout() }
        // Only what the person copies there while they hold it reaches this device.
        canvas.copied = { [weak self] in self?.keep($0) }
        NotificationCenter.default.addObserver(self,selector:#selector(boardMoved(_:)),name:UIResponder.keyboardWillChangeFrameNotification,object:nil)
    }
    required init?(coder:NSCoder) { fatalError() }
    /// In full it is all there is, except for a preview beside it or over it.
    override var accessibilityViewIsModal:Bool { get { level == .full && !PreviewStage.shared.near(window) } set {} }
    func say(_ key:String) -> String { ComputerAgent.say(key) }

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

    var still:Bool { UIAccessibility.isReduceMotionEnabled }
    static func find<T:UIView>(_ kind:T.Type,_ view:UIView) -> T? {
        guard !view.isHidden, view.alpha > 0.01 else { return nil }
        if let view = view as? T { return onScreen(view) ? view : nil }
        for child in view.subviews.reversed() where !(child is ComputerPanel) { if let found = find(kind,child) { return found } }
        return nil
    }
    /// The lowest wide text field that does not scroll with its page.
    private static func low(_ view:UIView) -> UIView? {
        guard !view.isHidden, view.alpha > 0.01, !(view is UIScrollView), !(view is ComputerPanel) else { return nil }
        if view is UITextField { return onScreen(view) && view.bounds.width > (view.window?.bounds.width ?? 0) / 2 ? view : nil }
        func top(_ view:UIView) -> CGFloat { view.convert(view.bounds,to:nil).minY }
        return view.subviews.compactMap(low).max { top($0) < top($1) }
    }
    private static func onScreen(_ view:UIView) -> Bool {
        guard let window = view.window else { return false }
        var one:UIView? = view
        while let now = one { if now.isHidden || now.alpha < 0.02 { return false }; one = now.superview }
        let frame = view.convert(view.bounds,to:window)
        return frame.midX > 0 && frame.midX < window.bounds.width && frame.minY < window.bounds.height
    }
    /// Whether there is a conversation here for the card to stand in.
    private var docks:Bool {
        guard let window_, !own, home?.presentedViewController == nil else { return false }
        if let input, Self.onScreen(input) { return true }
        input = nil
        // Going through all views is not for every frame.
        if CACurrentMediaTime() - searched > 0.2 { searched = CACurrentMediaTime(); input = Self.find(GlassInput.self,window_); ribbon = Self.find(TabRibbon.self,window_); search = input == nil ? Self.low(window_) : nil }
        return input != nil
    }
    /// Where it goes back to.
    var berth:Level { docks ? .card : .float }
    var docked:CGFloat { height(level == .strip ? .strip : .card) }
    /// What there is to see: the whole picture, or in small the window in front.
    private var shown:CGSize? { seamed ? field.focus.size : session?.screen?.size }
    /// Height for one of width of what is shown.
    private var shape:CGFloat {
        if case .screen = source, let size = shown, size.width > 0 { return min(1.1,max(0.45,size.height / size.width)) }
        return 0.68
    }
    private func height(_ level:Level) -> CGFloat {
        guard let window_ else { return strip }
        switch level {
        case .strip: return strip
        case .card: return min(strip + (width - inset * 2) * shape + inset,max(strip + 120,(seat.maxY - window_.safeAreaInsets.top) * 0.58))
        case .float: return room.size(room.width(rest.width)).height
        case .full: return whole.height
        }
    }
    private var width:CGFloat { min(seat.width,520) }
    private var room:FloatRoom {
        guard let window_ else { return FloatRoom(screen:.zero,area:.zero,shape:shape) }
        let safe = window_.safeAreaInsets, all = window_.bounds, flat = all.height < 500, top = safe.top + (flat ? 8 : 52), side:CGFloat = 12
        var exact = shape
        if case .screen = source, let size = shown, size.width > 0 { exact = min(2.4,max(0.3,size.height / size.width)) }
        return FloatRoom(screen:all,area:CGRect(x:safe.left + side,y:top,width:max(60,all.width - safe.left - safe.right - side * 2),height:max(60,seat.maxY - top)),shape:exact)
    }
    /// The other small windows. Both calls keep to themselves, so this one goes out of their way.
    private var others:[CGRect] { [CompanionFloat.shared.smallFrame,VoiceCallPiPCoordinator.shared.portalView?.smallFrame].compactMap { $0 } }
    /// The line it stands on. The browser, when it is there too, stands below it.
    private var seat:CGRect {
        guard let window_ else { return .zero }
        guard docks, let input, let parent = input.superview else {
            // Pages without a message field may still have the tabs or a keyboard.
            var low = window_.bounds.height - max(window_.safeAreaInsets.bottom + 8,board + 10)
            if home?.presentedViewController == nil, let ribbon, Self.onScreen(ribbon) { low = min(low,ribbon.convert(ribbon.bounds,to:window_).minY - 10) }
            if let search, Self.onScreen(search) { let top = search.convert(search.bounds,to:window_).minY; if top > window_.bounds.height / 3 { low = min(low,top - 10) } }
            return CGRect(x:12,y:0,width:window_.bounds.width - 24,height:low)
        }
        let frame = parent.convert(input.layer.presentation()?.frame ?? input.frame,to:window_)
        return CGRect(x:max(12,frame.minX),y:0,width:min(frame.width,window_.bounds.width - 24),height:min(frame.minY,window_.bounds.height) - 10 - BrowserStage.shared.room)
    }
    private func place(_ level:Level,_ extra:CGFloat = 0) -> CGRect {
        guard let window_ else { return .zero }
        switch level {
        case .float: return room.frame(rest,avoiding:others)
        case .full:
            let pull = max(0,-extra), share = min(1,pull / 500)
            return whole.insetBy(dx:share * 24,dy:0).offsetBy(dx:0,dy:pull * 0.62)
        default: return CGRect(x:seat.midX - width / 2,y:seat.maxY - height(level) - extra,width:width,height:height(level) + extra)
        }
    }
    /// It lies on the window itself, above every sheet. UIKit only opens a menu for a view that belongs to a controller, so it has one.
    private var owner:UIViewController?
    func enter(_ window:UIView) {
        window_ = window
        if !own { let owner = UIViewController(); owner.view = self; self.owner = owner }
        window.addSubview(self)
        if own { level = .full } else if level == .full { level = .card }
        motion.snap(goal); apply()
        layoutIfNeeded()
        alpha = 0
        if !still, !own { transform = CGAffineTransform(translationX:0,y:30).scaledBy(x:0.92,y:0.92) }
        UIView.animate(withDuration:still ? 0.2 : 0.5,delay:0,usingSpringWithDamping:0.8,initialSpringVelocity:0,options:[.allowUserInteraction]) { self.alpha = 1; self.transform = .identity }
        let link = CADisplayLink(target:Follow(self),selector:#selector(Follow.tick(_:)))
        link.preferredFrameRateRange = .init(minimum:30,maximum:120,preferred:60)
        link.add(to:.main,forMode:.common)
        self.link = link
        look()
        UIAccessibility.post(notification:.announcement,argument:agent.doing)
    }
    private final class Follow:NSObject { weak var panel:ComputerPanel?; init(_ panel:ComputerPanel) { self.panel = panel }; @objc func tick(_ link:CADisplayLink) { panel?.follow(link) } }
    private var goal:PanelPose { PanelPose(frame:place(level),small:level == .float ? 1 : 0,full:level == .full ? 1 : 0,away:level == .float && rest.stashed ? 1 : 0) }
    /// Every frame it goes a little further to where it belongs, wherever that is by now. So nothing has to end before the next thing begins.
    private func follow(_ link:CADisplayLink) {
        let now = link.targetTimestamp, time = last == 0 ? 1 / 60 : CGFloat(now - last)
        last = now
        guard !dragging else { return }
        // The card belongs to a conversation. On other pages it goes on as a small window, and comes back with the conversation.
        if level == .card || level == .strip, !docks { if lost == 0 { lost = now } else if now - lost > 0.25 { lost = 0; sent = true; go(.float,itself:true) } }
        else { lost = 0; if sent, level == .float, grabs == 0, !rest.stashed, docks { sent = false; go(.card,itself:true) } }
        if level == .float, let window_, window_.subviews.last !== self { window_.bringSubviewToFront(self) }
        refold()
        let goal = goal
        if resting, grabs == 0 {
            if pose.near(goal) { return }
            // In place above the message field it sticks to it. The small window follows softly.
            if level != .float { motion.snap(goal); apply(); return }
            wake()
        }
        if grabs > 0 { var held = goal; held.frame = pose.frame; motion.aim(held) } else { motion.aim(goal) }
        motion.step(time)
        apply()
        if landing, grabs == 0, abs(pose.frame.midX - goal.frame.midX) < 3 { landing = false; TouchFeedback.shared.play(.settle) }
        if grabs == 0, motion.settled { calm() }
    }
    private func wake() {
        resting = false
        stage.isHidden = false; canvas.rests = seamed
        link?.preferredFrameRateRange = .init(minimum:80,maximum:120,preferred:120)
    }
    /// At rest there is little to look after, and put away there is nothing to draw.
    private func calm() {
        resting = true
        let gone = level == .float && rest.stashed
        stage.isHidden = gone; canvas.rests = gone || seamed
        link?.preferredFrameRateRange = level == .float ? .init(minimum:10,maximum:30,preferred:15) : .init(minimum:30,maximum:120,preferred:60)
        setNeedsLayout()
    }
    private func apply() {
        let next = motion.pose
        let same = next.frame.size == pose.frame.size && next.small == pose.small && next.full == pose.full && next.away == pose.away
        pose = next
        center = CGPoint(x:next.frame.midX,y:next.frame.midY)
        if !same { bounds.size = next.frame.size; setNeedsLayout() }
    }
    /// How closely the picture has to be followed.
    /// It is on its way out. What still changes in it meanwhile must not say that somebody watches, or the Linux never rests.
    private var goes = false
    private func look() { guard !goes else { return }; if own { if let session { agent.watch(session.id,session.state == .on ? 2 : 1) }; return }; agent.watched = level == .strip || level == .float && (rest.stashed || phase == .idle) ? 0 : level == .full ? 2 : 1 }
    func go(_ next:Level,velocity:CGPoint = .zero,tall:CGFloat = 0,itself:Bool = false) {
        guard !own || next == .full else { return }
        let last = level
        level = next
        dragging = false; extra = 0
        if !itself { sent = false; if next != .full { UserDefaults.standard.set(next.rawValue,forKey:"computer.preview.level") } }
        if next != .full { drawer.close(); zoom = 1; slide = .zero; before = nil; _ = hands.resignFirstResponder(); helm.show(.grip) } else if last != next { helm.show(.row) }
        if last != next { TouchFeedback.shared.play(next.rawValue == Level.float.rawValue || next == .strip ? .retract : last == .strip || next == .full || last == .float ? .expand : .retract); if next == .float { rest.stashed = false } }
        look()
        window_?.bringSubviewToFront(self)
        // The whole screen may not swing past its edges. The rest may, a little.
        motion.tune(response:next == .full ? 0.4 : 0.42,ratio:still || next == .full ? 1 : next == .float ? 0.78 : 0.84)
        if velocity != .zero || tall != 0 { motion.push(velocity,tall:tall) }
        wake()
        if still, last != next {
            UIView.animate(withDuration:0.1) { self.alpha = 0 } completion:{ _ in
                self.motion.snap(self.goal); self.apply(); self.layoutIfNeeded()
                UIView.animate(withDuration:0.16) { self.alpha = 1 }
            }
        }
        update()
        // The conversation takes back the room at once, while the card is still on its way.
        if last != next, last == .full || next == .full { DispatchQueue.main.async { [weak self] in self?.turnable() } }
        if last != next { NotificationCenter.default.post(name:ComputerStage.moved,object:nil); UIAccessibility.post(notification:.layoutChanged,argument:nil) }
    }
    private func turnable() {
        var one = home
        while let now = one { now.setNeedsUpdateOfSupportedInterfaceOrientations(); one = now.presentedViewController }
    }
    func leave(_ done:@escaping ()->Void) {
        DispatchQueue.main.async { [self] in turnable() }
        goes = true; link?.invalidate(); link = nil
        isUserInteractionEnabled = false
        _ = hands.resignFirstResponder()
        // A window that is gone finishes no animation, and what it showed has to come back to the others.
        if own { canvas.show(nil); field.show(nil,nil); removeFromSuperview(); done(); return }
        UIView.animate(withDuration:0.24,delay:0,options:[.beginFromCurrentState,.curveEaseOut]) {
            self.alpha = 0
            if !self.still { self.transform = CGAffineTransform(translationX:0,y:18).scaledBy(x:0.96,y:0.96) }
        } completion:{ _ in self.fold.deck = nil; self.canvas.show(nil); self.field.show(nil,nil); if !self.own { ComputerDisplay.show(nil) }; self.removeFromSuperview(); self.owner?.view = nil; self.owner = nil; done() }
    }

    // MARK: Hands on it

    @objc private func tapHead() { if level != .full { go(level == .strip ? .card : .strip) } }
    @objc private func tapStage() { if level != .full { go(level == .float && docks ? .card : .full) } else { helm.offerHand() } }
    @objc private func tapTerminal() { guard level == .full else { return }; if phase == .person { type() } else { helm.offerHand() } }
    func type() { _ = hands.isFirstResponder ? hands.resignFirstResponder() : hands.becomeFirstResponder() }
    @objc private func drag(_ pan:UIPanGestureRecognizer) {
        let y = -pan.translation(in:window_).y, speed = -pan.velocity(in:window_).y
        switch pan.state {
        case .began: dragging = true
        case .changed:
            // It resists where there is nothing further.
            extra = level == .strip && y < 0 || level == .full && y > 0 ? y * 0.16 : level == .card && y < strip - height(.card) ? strip - height(.card) + (y - strip + height(.card)) * 0.16 : y
            motion.snap(PanelPose(frame:place(level,extra),full:level == .full ? 1 - min(1,max(0,-extra) / 300) : 0)); apply()
        case .ended,.cancelled:
            let now = height(level) + extra + speed * 0.16
            var next = [Level.strip,.card,.full].min { abs(height($0) - now) < abs(height($1) - now) } ?? level
            if phase == .person, pan.state == .cancelled { next = .full }
            if next != .full, !docks { next = .float }
            level == .full ? go(next,velocity:CGPoint(x:0,y:-speed * 0.62)) : go(next,velocity:CGPoint(x:0,y:-speed / 2),tall:speed)
        default: break
        }
    }
    // The small window. One finger carries it, two make it larger, and it can be caught while it still moves.

    private func grab() {
        if grabs == 0 { middle = CGPoint(x:pose.frame.midX,y:pose.frame.midY); wish = pose.frame.width; wasAway = rest.stashed; rest.stashed = false; warned = wasAway; landing = false; wake(); look() }
        grabs += 1
    }
    private func hold() {
        let room = room, size = room.size(room.stretch(wish))
        motion.hold(CGRect(x:middle.x - size.width / 2,y:room.give(middle.y,size.height) - size.height / 2,width:size.width,height:size.height))
        apply()
        // It can be felt where letting go would put it away.
        let over = room.leaves(pose.frame,0)
        if over != warned { warned = over; TouchFeedback.shared.play(.detent) }
    }
    private func release(_ speed:CGPoint) {
        grabs = max(0,grabs - 1)
        guard grabs == 0 else { return }
        let room = room
        if abs(room.width(wish) - room.width(rest.width)) > 1 { rest.width = room.width(wish) }
        let right = rest.right
        var next = room.land(pose.frame,speed,rest)
        // Out from the side a short pull is enough.
        if wasAway {
            let pulled = right ? room.screen.maxX + 8 - pose.frame.minX : pose.frame.maxX - room.screen.minX + 8
            next.stashed = pulled + (right ? -speed.x : speed.x) * 0.16 < 44
            if next.stashed { next.right = right }
        }
        rest = next; rest.save()
        landing = true
        go(.float,velocity:speed)
    }
    @objc private func carry(_ pan:UIPanGestureRecognizer) {
        guard level == .float || grabs > 0 else { return }
        switch pan.state {
        case .began: grab()
        case .changed:
            let by = pan.translation(in:window_)
            pan.setTranslation(.zero,in:window_)
            middle.x += by.x; middle.y += by.y
            hold()
        case .ended,.cancelled: release(pan.state == .ended ? pan.velocity(in:window_) : .zero)
        default: break
        }
    }
    @objc private func spread(_ pinch:UIPinchGestureRecognizer) {
        guard level == .float || grabs > 0 else { return }
        switch pinch.state {
        case .began: grab()
        case .changed:
            // It grows around the fingers, not around its middle.
            let at = pinch.location(in:window_), share = pinch.scale
            pinch.scale = 1
            middle = CGPoint(x:at.x + (middle.x - at.x) * share,y:at.y + (middle.y - at.y) * share); wish = min(1400,max(40,wish * share))
            hold()
        case .ended,.cancelled: release(.zero)
        default: break
        }
    }
    @objc private func tapTwice() {
        guard level == .float else { return }
        let room = room
        rest.width = room.width(rest.width) > (room.usual + room.large) / 2 ? nil : room.large
        rest.save()
        TouchFeedback.shared.play(.detent)
        go(.float)
    }
    @objc private func tapHandle() { stash(false) }
    private func stash(_ away:Bool) { rest.stashed = away; TouchFeedback.shared.play(away ? .retract : .expand); go(.float) }
    override func point(inside point:CGPoint,with event:UIEvent?) -> Bool {
        pose.away > 0.5 ? handle.frame.insetBy(dx:-14,dy:-12).contains(point) : super.point(inside:point,with:event)
    }
    override func hitTest(_ point:CGPoint,with event:UIEvent?) -> UIView? {
        if pose.away > 0.5, isUserInteractionEnabled, self.point(inside:point,with:event) { return handle }
        return super.hitTest(point,with:event)
    }
    @objc private func pinch(_ pinch:UIPinchGestureRecognizer) {
        guard level == .full, case .screen = source else { return }
        let at = pinch.location(in:stage), old = zoom
        if pinch.state == .changed {
            before = nil
            // Further out than all of it, it gives way, and let go there it becomes the small window.
            let next = zoom * pinch.scale
            zoom = min(8,next < 1 ? max(0.6,zoom * (1 + (pinch.scale - 1) * 0.5)) : next)
            let share = zoom / old, middle = CGPoint(x:canvasRoom.midX,y:canvasRoom.midY)
            slide = CGPoint(x:(slide.x - (at.x - middle.x)) * share + (at.x - middle.x),y:(slide.y - (at.y - middle.y)) * share + (at.y - middle.y))
            pinch.scale = 1
            arrange()
        } else if pinch.state == .ended || pinch.state == .cancelled, zoom < 1 {
            if zoom < 0.78, pinch.state == .ended { go(.float); return }
            view(1,.zero)
        } else { arrange() }
    }
    /// Goes to a part of the picture in one movement.
    func view(_ next:CGFloat,_ place:CGPoint) {
        zoom = next; slide = place
        UIView.animate(withDuration:still ? 0.01 : 0.38,delay:0,usingSpringWithDamping:0.9,initialSpringVelocity:0,options:[.beginFromCurrentState,.allowUserInteraction]) { self.arrange() }
    }
    private func move(_ by:CGPoint) -> Bool {
        let last = slide
        slide.x += by.x; slide.y += by.y
        arrange()
        return hypot(slide.x - last.x,slide.y - last.y) > 0.2
    }
    /// The pointer of a trackpad stays in sight, and nothing lies on top of it.
    private func follow() {
        guard level == .full, let at = seen(hands.at) else { return }
        if hands.way != .touch { let by = HandMath.follow(at,canvas.frame,in:canvasRoom); if by != .zero { _ = move(by) }; point() }
        helm.avoid(stage.convert(at,to:self))
    }
    /// Where the letters appear stays in sight, with room for the words that follow.
    private func follow(writing area:CGRect) {
        guard level == .full, board > 0, zoom > 1.05, hands.isFirstResponder, let size = session?.screen?.size, size.width > 0 else { return }
        let each = canvas.frame.width / size.width, room = canvasRoom.insetBy(dx:min(48,canvasRoom.width / 6),dy:min(56,canvasRoom.height / 6))
        let at = CGPoint(x:canvas.frame.minX + area.maxX * each,y:canvas.frame.minY + area.midY * each)
        var by = CGPoint.zero
        if at.x < room.minX || at.x > room.maxX { by.x = room.minX + room.width * 0.3 - at.x }
        if at.y < room.minY || at.y > room.maxY { by.y = room.midY - at.y }
        if by != .zero { view(zoom,CGPoint(x:slide.x + by.x,y:slide.y + by.y)) }
    }
    /// Enlarged so far that small things can be hit, around where the pointer is.
    func near(_ least:CGFloat) {
        guard let size = session?.screen?.size, size.width > 0 else { return }
        if seamed {
            guard zoom < 1.5, let at = seen(hands.at) else { return }
            let far = CGPoint(x:at.x - canvasRoom.midX,y:at.y - canvasRoom.midY), share = 1.6 / zoom
            view(1.6,CGPoint(x:(slide.x - far.x) * share,y:(slide.y - far.y) * share)); return
        }
        let fit = min(canvasRoom.width / size.width,canvasRoom.height / size.height), next = max(zoom,least / max(0.01,fit))
        guard next > zoom * 1.05 else { return }
        view(next,CGPoint(x:(size.width / 2 - hands.at.x) * fit * next,y:(size.height / 2 - hands.at.y) * fit * next))
    }
    override func gestureRecognizerShouldBegin(_ one:UIGestureRecognizer) -> Bool {
        one.view === veil && !(one is UITapGestureRecognizer) ? level == .float : true
    }
    func gestureRecognizer(_ one:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool { one.view !== hands && (one is UIPinchGestureRecognizer || other is UIPinchGestureRecognizer) }
    /// A place on the stage in the pixels of the computer.
    private func spot(_ point:CGPoint) -> CGPoint? {
        if seamed { return field.there(stage.convert(point,to:field)) }
        guard let size = session?.screen?.size, canvas.frame.width > 1 else { return nil }
        let x = (point.x - canvas.frame.minX) / canvas.frame.width * size.width, y = (point.y - canvas.frame.minY) / canvas.frame.height * size.height
        return x >= 0 && y >= 0 && x < size.width && y < size.height ? CGPoint(x:x,y:y) : nil
    }
    /// And a place of the computer on the stage.
    private func seen(_ at:CGPoint) -> CGPoint? {
        if seamed { return field.convert(field.here(at),to:stage) }
        guard let size = session?.screen?.size, size.width > 0, canvas.frame.width > 1 else { return nil }
        return CGPoint(x:canvas.frame.minX + at.x / size.width * canvas.frame.width,y:canvas.frame.minY + at.y / size.height * canvas.frame.height)
    }
    @objc private func boardMoved(_ note:Notification) {
        guard let window_, let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        defer { DispatchQueue.main.async { [weak self] in guard let self else { return }; helm.typing = hands.isFirstResponder; field.bar.typing = hands.isFirstResponder } }
        board = max(0,whole.maxY - window_.convert(end,from:nil).minY)
        // More than a row of keys is there, so the real keyboard that is announced does not write here.
        if hands.isFirstResponder, board > hands.rowHigh + 120 { ScreenHands.soft = true }
        // On its way out the keyboard is low as well. Only a row that stays low belongs to real keys.
        else if hands.isFirstResponder, ScreenHands.soft { DispatchQueue.main.asyncAfter(deadline:.now() + 0.6) { [weak self] in if let self, hands.isFirstResponder, board <= hands.rowHigh + 120 { ScreenHands.soft = false } } }
        field.writing = board > 0 && seamed && field.windows.values.contains { $0.mount?.writes == true }
        drawer.area = drawerRoom; finder.area = finderRoom
        guard level == .full else { return }
        UIView.animate(withDuration:0.3,delay:0,options:[.beginFromCurrentState]) { self.arrange() }
        // What is typed has to be read, so the place that was pressed comes closer, and goes back afterwards.
        if board > 0, hands.isFirstResponder, source == .screen, !takesShape { if before == nil, zoom < 1.05 { before = (zoom,slide); near(0.92) } }
        else if board == 0, let last = before { before = nil; view(last.zoom,last.slide) }
    }

    // MARK: What it shows

    func show(_ next:ComputerSession) {
        IconGift.send(next)
        if session !== next { session = next; pressed = next.presses; hands.arrive(); pinned = false; source = nil; zoom = 1; slide = .zero; before = nil }
        update()
    }
    /// The screen while the Dot has its hands on it, otherwise the terminal where something happens.
    private func turn(_ session:ComputerSession) {
        let there:(Source)->Bool = { source in switch source { case .screen: session.screen != nil; case .terminal(let id): session.terminals.contains { $0.id == id } } }
        if let source, pinned, there(source) { return }
        pinned = false
        let latest = session.terminals.last { $0.live && $0.status == nil } ?? session.terminals.last { !$0.isEmpty }
        source = session.screen != nil && (session.hands != nil || latest == nil) ? .screen : latest.map { .terminal($0.id) } ?? (session.screen != nil ? .screen : nil)
    }
    func title(_ terminal:ComputerTerminal) -> String { terminal.live ? (terminal.title.isEmpty ? say("Terminal") : terminal.title) : say("Commands") }
    private func update() {
        guard let session else { return }
        let person = phase == .person, paused = phase == .paused, idle = phase == .idle, before = source
        turn(session)
        let name = ComputerBook.shared[session.id]?.name ?? ""
        doing.text = person ? say("You have the computer") : paused ? say("Paused") : idle ? name : agent.doing
        place.text = idle ? "" : session.boxed ? name + ", " + say("copy to try things in") : name
        pause.setImage(glyph(paused || person ? "play.fill" : "pause.fill",withConfiguration:UIImage.SymbolConfiguration(pointSize:15,weight:.semibold)),for:.normal)
        pause.accessibilityLabel = paused || person ? say("Go on") : say("Pause")
        // "Hand back" already says it when the person has it.
        pause.isHidden = person || idle
        twice.isEnabled = level == .float
        ring.set(nil,busy:phase == .working)
        canvas.show(session.screen)
        field.show(session.seam,session); seamed = session.seam != nil && source == .screen; canvas.rests = seamed || level == .float && rest.stashed && resting
        if !own { ComputerDisplay.show(level == .full && source == .screen ? session.screen : nil) }
        let onScreen = source == .screen
        canvas.isHidden = !onScreen || seamed; field.isHidden = !seamed; field.alone = level != .full
        if seamed { field.fillBar() }
        terminal.isHidden = onScreen
        if case .terminal(let id) = source {
            let shown = session.terminals.first { $0.id == id }
            terminal.fits = level == .full && shown?.live == true
            terminal.show(shown)
            hands.target = person && shown?.live == true && shown?.status == nil ? .terminal(shown!) : .none
        } else { terminal.show(nil); hands.target = person && onScreen && session.screen != nil && (!seamed || field.front != 0) ? .screen(session.screen!) : .none }
        hands.changes = session.link is LinuxLink || session.link is WindowsLink
        stage.backgroundColor = seamed ? Self.ground : onScreen ? .black : TerminalView.paper
        let awake = person && level == .full
        hands.isHidden = !awake
        veil.isHidden = level == .full && (person || !onScreen)
        veil.accessibilityLabel = say(level == .float ? "Dock the window" : "Show the whole screen")
        veil.accessibilityCustomActions = level != .float ? nil : [
            UIAccessibilityCustomAction(name:say("Change the size")) { [weak self] _ in self?.tapTwice(); return true },
            UIAccessibilityCustomAction(name:say("Put it away at the edge")) { [weak self] _ in self?.stash(true); return true }]
        small.isHidden = level != .card
        look()
        pick.setTitle(onScreen ? say(seamed ? "Apps" : "Screen") : { if case .terminal(let id) = source { return session.terminals.first { $0.id == id }.map(title) ?? "" } else { return say("Terminal") } }(),for:.normal)
        helm.stages = person && seamed && !field.solo
        helm.set(person ? .person : paused ? .paused : idle ? .nobody : .dot,busy:agent.busy,ends:!agent.busy)
        helm.tell = room_ == nil ? nil : { [weak self] in await self?.tell($0) ?? false }
        if level == .full { news.show(person ? say("You have the computer") : idle ? "" : doing.text ?? "",stays:paused) }
        // Taken over from somewhere else, it opens in full. That brings everything up to date by itself.
        if person, !asked { asked = true; if level != .full { go(.full); return } } else if !person { asked = false }
        pointer.show(onScreen && (person ? awake && hands.way != .touch : session.pointer != nil),typing:false)
        if awake != wasAwake { wasAwake = awake; if awake { refit() } }
        if awake, onScreen, let size = session.screen?.size { hands.start(on:size) }
        point()
        if session.presses != pressed { pressed = session.presses; pointer.press() }
        if before != source, before != nil { stage.layer.add({ let fade = CATransition(); fade.duration = 0.2; return fade }(),forKey:"turn") }
        setNeedsLayout()
    }
    private func point() {
        let mine = phase == .person
        guard let at = mine ? hands.at : session?.pointer, let to = seen(at) else { return }
        guard pointer.center != to else { return }
        // Under a finger it may not lag behind.
        if mine { pointer.center = to; return }
        let far = hypot(to.x - pointer.center.x,to.y - pointer.center.y)
        UIView.animate(withDuration:still ? 0.04 : 0.18 + min(0.32,far * 0.001),delay:0,options:[.curveEaseInOut,.beginFromCurrentState]) { self.pointer.center = to }
    }
    private func menu() -> KitPage {
        guard let session else { return KitPage() }
        let person = phase == .person
        func item(_ title:String,_ icon:String,_ what:Source) -> KitItem { KitItem(title:title,icon:icon,mark:source == what ? .chosen : .none) { [weak self] in self?.look(what) } }
        var here = session.screen == nil ? [] : [item(say(session.seam == nil ? "Screen" : "Apps"),"display",.screen)]
        here += session.terminals.filter { $0.live || !$0.isEmpty }.map { item(title($0),"terminal",.terminal($0.id)) }
        var more:[KitItem] = []
        if person, session.link.abilities.contains(.terminal) { more.append(KitItem(title:say("New terminal"),icon:"plus") { [weak self] in self?.shell(session) }) }
        if session.screen == nil, session.link.abilities.contains(.screen) { more.append(KitItem(title:say("Open the desktop"),icon:"display") { [weak self] in Task { _ = try? await session.show(); self?.source = .screen; self?.pinned = true; self?.update() } }) }
        let others = agent.sessions.filter { $0.id != session.id }.compactMap { other in ComputerBook.shared[other.id].map { book in
            KitItem(title:book.name,icon:book.icon) { [weak self] in guard let self else { return }; if own { ComputerScenes.open(other.id); return }; if person { agent.resume() }; agent.current = other.id }
        } }
        return KitPage(groups:[here,more,others].filter { !$0.isEmpty })
    }
    private func shell(_ session:ComputerSession) { Task { [weak self] in if let made = try? await ShellTools.open("",session,ComputerAgent.person,title:self?.say("Terminal") ?? "") { self?.look(.terminal(made.id)) } } }
    func look(_ what:Source) { source = what; pinned = true; zoom = 1; slide = .zero; before = nil; update() }
    override func layoutSubviews() { super.layoutSubviews(); arrange() }
    /// What is free of the island, the edges and the keyboard when it fills the screen.
    var free:UIEdgeInsets { let safe = edges; return UIEdgeInsets(top:max(8,safe.top),left:safe.left,bottom:max(board,hands.rowHigh,flush ? 0 : safe.bottom,deckHigh),right:safe.right) }
    /// The part of the device it has in full, and what of it lies under the edges of the device.
    var whole:CGRect { superview == nil ? .zero : ground_ }
    var edges:UIEdgeInsets {
        guard let window_ else { return .zero }
        let safe = window_.safeAreaInsets, all = window_.bounds, mine = whole
        return UIEdgeInsets(top:max(0,safe.top - mine.minY),left:max(0,safe.left - mine.minX),bottom:max(0,safe.bottom - (all.maxY - mine.maxY)),right:max(0,safe.right - (all.maxX - mine.maxX)))
    }
    private(set) var canvasRoom = CGRect.zero
    private var fitFor = CGSize.zero
    var wasAwake = false, seamed = false
    static let ground = UIColor(white:0.055,alpha:1)
    var movable:CGPoint { get { slide } set { slide = newValue } }
    var full:CGFloat { pose.full }
    func arrangeAgain() { setNeedsLayout() }
    func touchPoint() { point() }
    /// The room of the terminal when nothing moves. Its program is only told once about a new size, on the way it is scaled.
    private func terminalRoom() -> CGSize {
        guard window_ != nil else { return bounds.size }
        return level == .full ? CGSize(width:max(80,whole.width - free.left - free.right),height:max(40,whole.height - free.top - free.bottom)) : CGSize(width:max(80,width - inset * 2),height:max(40,height(.card) - strip - inset))
    }
    private func arrange() {
        func mix(_ a:CGFloat,_ b:CGFloat,_ share:CGFloat) -> CGFloat { a + (b - a) * share }
        let free = free, small = pose.small, full = pose.full
        glass.frame = bounds
        // The whole screen belongs to the computer, so nothing shines through.
        glass.contentView.backgroundColor = full > 0 ? TideTheme.paper.color.withAlphaComponent(full) : .clear
        // On the way to the whole screen the corners first take the roundness of the display.
        let round = max(0,mix(mix(min(corner,bounds.height / 2),18,small),0,full) + sin(.pi * full) * 26)
        glass.roundGlass(round)
        glass.contentView.layer.cornerCurve = .continuous; glass.contentView.layer.cornerRadius = round; glass.contentView.clipsToBounds = full > 0
        layer.shadowOpacity = Float(0.24 * small * (1 - pose.away))
        layer.shadowPath = small > 0 ? UIBezierPath(roundedRect:bounds,cornerRadius:round).cgPath : nil
        let right = effectiveUserInterfaceLayoutDirection == .rightToLeft
        func put(_ view:UIView,_ x:CGFloat,_ width:CGFloat,_ height:CGFloat,_ y:CGFloat,in all:CGFloat? = nil) { let all = all ?? bounds.width; view.frame = CGRect(x:right ? all - x - width : x,y:y,width:width,height:height) }
        head.frame = CGRect(x:0,y:free.top * full - strip * 0.4 * small,width:bounds.width,height:strip)
        let shown = max(0,1 - (small + full) * 2.2)
        head.alpha = shown; head.isUserInteractionEnabled = shown > 0.5; head.isHidden = shown < 0.01
        put(ring,12,40,40,12)
        put(halt,bounds.width - 52,40,40,12); put(pause,bounds.width - 98,40,40,12)
        let space = max(0,bounds.width - (pause.isHidden ? 52 : 98) - 72), a = doing.font.lineHeight, b = place.text?.isEmpty == false ? place.font.lineHeight : 0, y = (strip - a - b) / 2
        put(doing,62,space,a,y); put(place,62,space,b,y + a)
        for label in [doing,place] { label.textAlignment = right ? .right : .left }
        let side = mix(mix(inset,0,full),hair,small), begin = mix(mix(strip,0,full),hair,small)
        stage.frame = CGRect(x:side,y:begin,width:max(0,bounds.width - side * 2),height:max(0,bounds.height - begin - side))
        stage.layer.cornerRadius = max(0,round - side)
        stage.alpha = max(small,min(1,max(0,(bounds.height - strip - 24) / 60)))
        hands.frame = stage.bounds; veil.frame = stage.bounds
        let text = CGRect(x:free.left * full,y:free.top * full,width:max(0,stage.bounds.width - (free.left + free.right) * full),height:max(0,stage.bounds.height - (free.top + free.bottom) * full))
        // The line to the Dot lies on the keyboard. The picture ends above it.
        canvasRoom = text; if helm.face == .tell, board > 0 { canvasRoom.size.height = max(80,text.height - 70 * full) }
        let still = terminalRoom(), share = max(0.05,text.width / still.width)
        terminal.transform = .identity
        if terminal.bounds.size != still { terminal.bounds.size = still }
        terminal.transform = CGAffineTransform(scaleX:share,y:share)
        terminal.center = CGPoint(x:text.midX,y:canvasRoom.maxY - still.height * share / 2)
        if seamed { seat(full) } else if let size = session?.screen?.size, size.width > 0 {
            let room = canvasRoom, fit = min(room.width / size.width,room.height / size.height) * zoom, wide = size.width * fit, tall = size.height * fit
            // It can be moved until its edge meets the edge.
            slide.x = min(max(0,(wide - room.width) / 2),max(-max(0,(wide - room.width) / 2),slide.x)); slide.y = min(max(0,(tall - room.height) / 2),max(-max(0,(tall - room.height) / 2),slide.y))
            canvas.frame = CGRect(x:room.midX - wide / 2 + slide.x,y:room.midY - tall / 2 + slide.y,width:wide,height:tall)
            if resting, !canvas.rests { canvas.fit(wide) }
            point()
        }
        pointer.layer.sublayerTransform = CATransform3DMakeScale(1 - small * 0.45,1 - small * 0.45,1)
        // The tools: what is shown, and what can be done with it.
        let many = self.small.isHidden ? 0 : 1, label = min(190,(pick.titleLabel?.intrinsicContentSize.width ?? 60) + 28), wide = label + CGFloat(many) * 42 + (many > 0 ? 2 : 0)
        tools.alpha = stage.alpha * shown
        tools.isHidden = tools.alpha < 0.01
        let tall:CGFloat = 44
        put(tools,stage.frame.maxX - wide - 8,wide,tall,stage.frame.maxY - 52)
        tools.contentView.backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? TideTheme.floating.color : .clear
        tools.contentView.layer.cornerRadius = tall / 2; tools.roundGlass(tall / 2)
        put(pick,0,label,tall,0,in:wide)
        if !self.small.isHidden { put(self.small,label,42,tall,0,in:wide) }
        shade.frame = bounds
        if !seamed, board == 0 || hands.isFirstResponder, fitFor != text.size, full > 0.99 { fitFor = text.size; refit() }
        // Its room is known before the panel has grown, so it does not travel along.
        helm.alphaShare = max(0,full * 2.4 - 1.4)
        if window_ != nil, level == .full { drawer.frame = bounds; drawer.area = drawerRoom; finder.frame = bounds; finder.area = finderRoom; helm.room = CGRect(origin:.zero,size:whole.size).inset(by:UIEdgeInsets(top:free.top + (seamed ? SeamPlan.bar + 6 : 6),left:max(10,free.left + (seamed && field.bar.side == .left ? SeamBar.high : 0)),bottom:board > 0 ? board + 8 : max(deckHigh + 8,14,free.bottom + (seamed && field.bar.side == .bottom ? SeamBar.high : 0)),right:max(10,free.right + (seamed && field.bar.side == .right ? SeamBar.high : 0)))) }
        news.fit(CGRect(x:free.left,y:free.top + 4,width:bounds.width - free.left - free.right,height:40)); news.isHidden = full < 0.9
        // The handle comes out from behind the window as it leaves.
        handle.isHidden = pose.away < 0.01
        if !handle.isHidden {
            let high = min(76,max(56,bounds.height * 0.7)), wide = FloatRoom.handle + 12, out = 8 * pose.away - 12
            handle.alpha = min(1,max(0,pose.away * 1.8 - 0.8))
            handle.frame = CGRect(x:rest.right ? -out - wide : bounds.width + out,y:(bounds.height - high) / 2,width:wide,height:high)
            bar.frame = CGRect(x:rest.right ? 9 : wide - 13,y:high / 2 - 15,width:4,height:30)
        }
    }
}
