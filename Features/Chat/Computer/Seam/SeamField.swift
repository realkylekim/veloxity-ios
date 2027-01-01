import Combine
import UIKit

/// The programs of a computer as windows of this app. There is no desktop below them: every window is a view of its own, and
/// what is pressed in it goes to the place where the same window lies on the computer.
final class SeamField:UIView,UIGestureRecognizerDelegate {
    private(set) weak var screen:SeamScreen?
    private(set) weak var session:ComputerSession?
    /// By this the computer knows which of its windows are here.
    let mark = UUID()
    /// It shows one program in a window of the system and nothing else: no dock, no desktops, and no frame of our own.
    var solo = false
    /// In a window of the system a program has all of it, without a frame of ours inside of theirs.
    var edged = false { didSet { if edged != oldValue { dress() } } }
    private(set) var windows:[UInt32:SeamWindow] = [:], pops:[UInt32:SeamPop] = [:]
    /// The lowest first.
    var order:[UInt32] = []
    private(set) var infos:[UInt32:SeamInfo] = [:], icons:[UInt32:Data] = [:], sent:[UInt32:CGRect] = [:]
    private(set) var away:Set<UInt32> = []
    var front:UInt32 = 0 { didSet { if (front == 0) != (oldValue == 0) { emptied?() } } }
    private(set) var plan = SeamPlan()
    let bar = SeamBar(), paper = SeamPaper(), views = SeamViews(), arranger = SeamArrange()
    /// The desktops of this computer, and where everything lay on them.
    var spaces = SeamSpaces()
    var keeping:DispatchWorkItem?
    /// The last picture of every window that was put away, for its place on the dock.
    var minis:[UInt32:UIImage] = [:]
    /// The dock was called back over a window that has the whole screen.
    var calling = false { didSet { if calling != oldValue { UIView.animate(withDuration:still ? 0 : 0.32,delay:0,usingSpringWithDamping:0.86,initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState]) { self.dress(); self.bar.layoutIfNeeded() } } } }
    /// The grip of the controls over the windows, in this view.
    private var thumb = CGRect.zero
    var knob:CGRect { get { thumb } set { if newValue != thumb { thumb = newValue; for one in windows.values { dodge(one) } } } }
    /// The fold of the device while it is bent, in this view. Nothing important lies across it.
    var fold:CGRect? { didSet { if fold != oldValue { arrange(true) } } }
    var halves:[CGRect] {
        guard let fold else { return [] }
        return fold.height > fold.width ? [CGRect(x:0,y:0,width:fold.minX,height:bounds.height),CGRect(x:fold.maxX,y:0,width:bounds.width - fold.maxX,height:bounds.height)] : [CGRect(x:0,y:0,width:bounds.width,height:fold.minY),CGRect(x:0,y:fold.maxY,width:bounds.width,height:bounds.height - fold.maxY)]
    }
    /// Nothing is there that could take a key any more, or something is again.
    var emptied:(()->Void)?
    let ghost = UIView(), divide = SeamDivider(), out = UIButton(type:.custom), empty = UILabel()
    /// A menu, a new size of everything, or another window in front: whoever shows this in small wants to know.
    var changed:(()->Void)?
    var launch:(()->Void)?, close:((UInt32)->Void)?
    /// The person opens a program.
    var started:((String)->Void)?
    /// A window is gone for good.
    var left:(()->Void)?
    /// The terminal of this app is native already, and it reaches the same computer.
    var shell:(()->Void)?
    /// A field of this device has the keyboard, so the windows make room for it as they do for the computer's own.
    var writing = false
    /// What the programs are made of.
    var natives:AnyCancellable?
    /// Groups of windows, of which one has the room and the others stand at the side.
    let stage = StageCoordinator()
    var seating = StageEngine.Feel.travel
    /// The person wants the dock at another side.
    var placed:((SeamBar.Side)->Void)?
    /// Opens a program in a window of the system. Only there where the system has windows.
    var detach:((SeamWindow)->Void)?
    /// How much of the row of programs is there. It goes away for a keyboard and in small.
    var barRoom:CGFloat = SeamBar.high { didSet { if barRoom != oldValue { arrange(true) } } }
    /// Shown in small only the window in front is there.
    var alone = false { didSet { if alone != oldValue { dress() } } }
    private var resizing:DispatchWorkItem?, placing:DispatchWorkItem?, last = 0.0, queue:[UInt32:CGRect] = [:]
    private let line = NSLock()
    nonisolated(unsafe) private var surfaces:[UInt32:SeamSurface] = [:]

    init() {
        super.init(frame:.zero)
        overrideUserInterfaceStyle = .dark
        accessibilityIdentifier = "seam"
        ghost.layer.cornerRadius = 16; ghost.layer.cornerCurve = .continuous; ghost.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.12); ghost.layer.borderWidth = 1; ghost.layer.borderColor = UIColor.white.withAlphaComponent(0.3).cgColor
        ghost.isUserInteractionEnabled = false; ghost.alpha = 0
        empty.font = .face(forTextStyle:.subheadline); empty.adjustsFontForContentSizeCategory = true; empty.textColor = TideTheme.secondary.color; empty.textAlignment = .center; empty.numberOfLines = 0
        empty.text = ComputerAgent.say("No app is open")
        out.setImage(glyph("chevron.down",withConfiguration:UIImage.SymbolConfiguration(pointSize:13,weight:.semibold)),for:.normal); out.tintColor = .white; out.backgroundColor = UIColor.black.withAlphaComponent(0.45); out.layer.cornerRadius = 15
        out.accessibilityLabel = ComputerAgent.say("Leave full screen")
        out.addAction(UIAction { [weak self] _ in guard let self, let one = windows[front] else { return }; TouchFeedback.shared.play(.retract); set(one,.large) },for:.touchUpInside)
        for view in [paper,stage.dim,empty,ghost,divide,stage.shelf,out,views,bar,arranger] as [UIView] { addSubview(view) }
        views.isHidden = true; hook(); stage.shelf.isHidden = true
        stage.shelf.act = { [weak self] in self?.stage($0) }; stage.shelf.menu = { [weak self] in self?.groupMenu($0) ?? KitPage() }
        stage.shelf.menued = { [weak self] id in guard let self else { return }; stage.fan = id.flatMap { self.members($0).filter { $0.info.over == 0 }.count > 1 ? $0 : nil }; stageSeat(true,.light) }
        divide.moved = { [weak self] by,ended in self?.divided(by,ended) }
        let pan = UIPanGestureRecognizer(target:self,action:#selector(stretch(_:))); pan.maximumNumberOfTouches = 1; pan.delegate = self; addGestureRecognizer(pan)
        // Pictures get ready one after another, and all of them change together with their look.
        NotificationCenter.default.addObserver(self,selector:#selector(pictured),name:SeamIcon.ready,object:nil)
        bar.open = { [weak self] in self?.launch?() }
        bar.pick = { [weak self] item in self?.pick(item) }
        bar.menu = { [weak self] item in self?.menu(item) ?? KitPage() }
        bar.own = { [weak self] in self?.dockMenu() ?? KitPage() }; bar.trash = { [weak self] in self?.openTrash() }
    }
    required init?(coder:NSCoder) { fatalError() }
    var still:Bool { UIAccessibility.isReduceMotionEnabled }

    // MARK: How large everything is

    /// What holds for all programs of this computer. A single one can have its own.
    var scale = SeamScale() { didSet { if scale != oldValue { scale.save(session?.id); letters(); arrange(true) } } }
    var percent:Int { scale.now(traitCollection) }
    /// What the computer itself enlarges everything with, so that large programs are drawn large instead of being blown up.
    private(set) var whole = 2
    private var base:CGFloat = 0
    private func letters() {
        let next = session?.link is LinuxLink ? SeamScale.whole(windows.values.filter { !$0.isHidden }.compactMap(\.scale.percent).reduce(percent,max)) : 2
        guard next != whole else { return }
        whole = next; screen?.letters(ComputerSession.letters.dpi,next)
    }
    func percent(_ one:SeamWindow) -> Int { one.scale.percent ?? percent }
    /// A terminal keeps the letters it began with, so for it only the picture changes.
    func each(_ one:SeamWindow) -> CGFloat { SeamScale.each(percent(one),whole:one.info.program == "XTerm" ? one.born : whole) }
    private var each:CGFloat { SeamScale.each(percent,whole:whole) }
    /// Pixels in one point of the window in front, for whoever turns movements of a finger into movements of a mouse.
    var pixels:CGFloat { windows[front]?.each ?? each }
    func rescale(_ one:SeamWindow,_ percent:Int?) {
        one.scale.percent = percent.map { min(SeamScale.range.upperBound,max(SeamScale.range.lowerBound,$0)) }
        one.scale.save(session?.id,program(one.info)?.id ?? key(one.info)); letters(); arrange(true)
    }

    // MARK: What the computer says

    func show(_ next:SeamScreen?,_ session:ComputerSession?) {
        if let old = self.session?.id, old != session?.id || next == nil { StageDesks.leave(old,self) }
        self.session = session
        if let id = session?.id, next != nil, !solo { StageDesks.register(id,self) }
        guard next !== screen else { return }
        screen?.hear(mark,nil)
        natives = nil; for one in windows.values { one.mount?.end(); one.removeFromSuperview() }; for one in pops.values { one.removeFromSuperview() }
        stageLetGo(); stage.book = session.map { StageCoordinator.load($0.id) } ?? StageBook(); stage.called = false; stage.carried = nil; stage.fan = nil; stage.asks = []; stage.dots = [:]; if next != nil { stageBack(after:4) }
        overview(false); arranger.close(); whole = ComputerSession.letters.scale; base = 0
        windows = [:]; pops = [:]; order = []; infos = [:]; icons = [:]; sent = [:]; away = []; queue = [:]; front = 0
        line.withLock { surfaces = [:] }
        screen = next
        bar.shelf = session.map { SeamShelf.load($0.id) } ?? SeamShelf()
        spaces = session.map { SeamSpaces.load($0.id) } ?? SeamSpaces(); scale = SeamScale.load(session?.id); paper.tone = spaces.now.paper
        guard let next else { return }
        letters()
        next.hear(mark,alone:solo) { [weak self,weak next] event in
            // Pixels need nobody's attention but the chip's.
            if case .drew(let id,_) = event { self?.surface(id)?.changed(); return }
            DispatchQueue.main.async { MainActor.assumeIsolated { guard let self, let next, self.screen === next else { return }; self.take(event) } }
        }
        arrange(false); listen()
        DispatchQueue.main.asyncAfter(deadline:.now() + 0.7) { [weak self,weak next] in if let self, let next, screen === next { changed?() } }
        DispatchQueue.main.asyncAfter(deadline:.now() + 2) { [weak self,weak next] in if let self, let next, screen === next { again() } }
    }
    nonisolated private func surface(_ id:UInt32) -> SeamSurface? { line.withLock { surfaces[id] } }
    private func take(_ event:SeamScreen.Event) {
        switch event {
        case .window(let info):
            let old = infos[info.id]
            infos[info.id] = info; away.remove(info.id)
            if info.pops { pop(info) } else if let one = windows[info.id], !one.isHidden { read(one,info,old) } else if let one = windows[info.id] { one.read(info); if one.elsewhere { break }; back(one) } else { fresh(info) }
        case .moved(let id,let frame):
            infos[id]?.frame = frame
            if let one = pops[id] { one.moved(frame); seat(one) }
            if let one = windows[id] {
                let grew = one.info.frame.size != frame.size
                one.moved(frame)
                // What has its own size says itself how large it is.
                if grew, own(one.info), sheet(one) != nil { lay(one,true) } else if grew, own(one.info) { let center = CGPoint(x:one.goal.midX,y:one.goal.midY); let (size,each) = SeamPlan.show(frame.size,in:inner,each:each(one)); one.resize(each); aim(one,plan.over(size,CGRect(origin:center,size:.zero)),false) }
                for pop in pops.values where owner(pop.info)?.id == id { seat(pop) }
            }
        case .hidden(let id): away.insert(id); keep(id); if let one = windows[id], !one.isHidden { leave(one,keeps:true); if one.spot.half { fill(after:one); one.spot = .large }; if staged { stageAgain(true) } }; next()
        case .gone(let id):
            StageMeter.note("gone \(id) \(windows[id]?.name ?? "")")
            infos[id] = nil; icons[id] = nil; sent[id] = nil; away.remove(id); queue[id] = nil; minis[id] = nil
            line.withLock { surfaces[id] = nil }
            if let one = pops.removeValue(forKey:id) { UIView.animate(withDuration:0.09,animations:{ one.alpha = 0 }) { _ in one.removeFromSuperview() } }
            if let one = windows.removeValue(forKey:id) { let mine = group(one)?.id; order.removeAll { $0 == id }; one.mount?.end(); one.mount = nil; leave(one,keeps:false); fill(after:one); if one.info.over == 0 { stageLost(one,mine) } }
            next(); remember(); if windows.isEmpty { changed?(); left?() }
        case .active(let id):
            var top = id; while let up = infos[top]?.over, up != 0, windows[up] != nil, windows[top] == nil { top = up }
            guard let one = windows[top], !one.elsewhere else { return }
            // Nobody asked for it, and the person is in another workspace. It has to wait there, and the keys stay where they are.
            if one.shelved, !stage.asked(id), !stage.asked(top), stage.follows?() != true { if !stage.bringing, let at = group(one)?.id { stage.asks.insert(at); stageSeat(true,.light) }; if front != 0 { screen?.act("show",front) }; return }
            raise(top)
        case .sized: for one in pops.values { seat(one) }
        case .icon(let id,let data): icons[id] = data; fillBar()
        case .shifted: for one in windows.values { tell(one) }
        case .drew,.dropped: break
        case .refused(let name,let denied): bar.waiting = nil; failed?(session?.programs.first { $0.id == name }?.name ?? name,denied)
        // The desktop is back by itself, with everything in it. The windows are asked for once more.
        case .ended: if let session { if session.link is LinuxLink { session.mend() } else { Task { _ = try? await session.show() } } }
        }
        see()
    }
    /// Dialogs and little tools know best how large they are.
    func own(_ info:SeamInfo) -> Bool { info.fixed || info.dialog || info.splash || info.over != 0 }
    private var inner:CGSize { CGSize(width:plan.room.width,height:max(40,plan.room.height - SeamPlan.bar)) }

    private func fresh(_ info:SeamInfo) {
        guard let screen else { return }
        let one = SeamWindow(info,screen), id = program(info)?.id ?? key(info)
        one.born = whole; one.scale = SeamScale.load(session?.id,id)
        one.name = SeamSpaces.key(id,(0...).first { n in !windows.values.contains { $0.name == SeamSpaces.key(id,n) } }!)
        // Started just now it belongs here. One that was open before goes back to its own desktop.
        one.solo = solo
        let here = spaces.now.id, asked = bar.waiting == id || info.over != 0
        one.space = spaces.everywhere.contains(id) ? nil : asked ? here : spaces.homes[one.name].flatMap { home in spaces.all.contains { $0.id == home } ? home : nil } ?? here
        if let owner = windows[info.over] { one.space = owner.space }
        windows[info.id] = one; order.append(info.id)
        line.withLock { surfaces[info.id] = one.surface }
        one.picture = icon(info.id)
        one.act = { [weak self,weak one] deed in if let self, let one { self.act(one,deed) } }
        one.dragged = { [weak self,weak one] pan in if let self, let one { self.drag(one,pan) } }
        one.menu = { [weak self,weak one] from,loose in if let self, let one { self.offer(one,from,loose) } else { nil } }
        insertSubview(one,belowSubview:ghost)
        one.alpha = 0
        // First it is known who it belongs to, and then where it has room among them.
        if let space = one.space, space != here { one.elsewhere = true; one.isHidden = true; one.surface.rests = true }
        let quiet = info.over == 0 && !one.elsewhere && !stageCame(one,id)
        if staged, !one.elsewhere { stageSort() }
        if own(info) {
            let (size,each) = SeamPlan.show(info.frame.size,in:inner,each:each(one))
            one.each = each; one.spot = .free(plan.over(size,windows[info.over]?.goal))
        } else if solo { one.spot = .large } else if fold != nil, !info.full, spaces.places[SeamSpaces.room(plan)]?[one.name] == nil {
            // Each program gets a side of the fold, the empty one first.
            let taken = windows.values.filter { $0 !== one && !$0.absent }.map(\.spot); one.spot = plan.halves.first { !taken.contains($0) } ?? plan.halves[windows.count % 2]
        } else if info.full { one.spot = .full } else if let kept = spaces.places[SeamSpaces.room(plan)]?[one.name] { one.spot = plan.again(kept.spot(plan.room),among:beside(one)) } else if plan.narrow || info.large { one.spot = .large }
        else if staged, beside(one).isEmpty { one.spot = .free(StageLayout.centre.frames([least(one)],plan(of:one),.init(x:[],y:[]),custom:[]).first ?? plan.room) }
        else { one.spot = .free(plan.fresh(CGSize(width:info.frame.width / each,height:info.frame.height / each),among:beside(one))) }
        lay(one,false)
        bar.waiting = nil
        guard !one.elsewhere else { order.removeAll { $0 == info.id }; order.insert(info.id,at:0); next(); return }
        // It is there with its content. A program that draws nothing for a while is shown all the same.
        one.came = { [weak self,weak one] in if let one { self?.appear(one) } }
        DispatchQueue.main.asyncAfter(deadline:.now() + 0.6) { [weak self,weak one] in if let one, one.alpha == 0, !one.isHidden { self?.appear(one) } }
        if quiet { if !stage.bringing, let at = group(one)?.id { stage.asks.insert(at) }; stageAgain(true) } else if staged { front = info.id; stageSort(); arrange(true); raise(info.id) } else { raise(info.id) }
        letters(); remember()
        if let link = session?.parted { match(link.programs,link) }
    }
    private func appear(_ one:SeamWindow) {
        guard one.superview != nil, one.alpha == 0, !one.isHidden, one.mount?.quiet != true, !(alone && one.id != front) else { return }
        if one.posed { UIView.animate(withDuration:0.22) { one.alpha = 1 }; changed?(); return }
        if !still { one.transform = CGAffineTransform(scaleX:0.96,y:0.96) }
        UIView.animate(withDuration:0.22,delay:0,usingSpringWithDamping:0.92,initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState]) { one.alpha = 1; one.transform = .identity }
        if views.on { seatViews(true) }
        changed?()
    }
    private func leave(_ one:SeamWindow,keeps:Bool) {
        let to = keeps ? bar.place(of:"~\(one.id)",in:self) ?? bar.place(of:program(one.info)?.id ?? key(one.info),in:self) : nil
        one.isUserInteractionEnabled = false; stage.engine.drop("\(one.id)")
        let away_ = CATransform3DScale(one.layer.transform,0.94,0.94,1)
        UIView.animate(withDuration:keeps ? 0.24 : 0.14,delay:0,options:[.curveEaseOut,.beginFromCurrentState]) {
            one.alpha = 0
            guard !self.still else { return }
            // Put away it goes where it can be found again.
            if let to, one.bounds.width > 0 { let share = max(0.06,44 / one.bounds.width); one.transform = CGAffineTransform(translationX:to.x - one.center.x,y:to.y - one.center.y).scaledBy(x:share,y:share) } else { one.transform3D = away_ }
        } completion:{ _ in one.transform = .identity; one.posed = false; one.isUserInteractionEnabled = true; if keeps { if self.away.contains(one.id) { one.isHidden = true; one.surface.rests = true } else { one.alpha = 1 } } else { one.removeFromSuperview() } }
    }
    func back(_ one:SeamWindow) { one.isHidden = false; one.surface.rests = false; one.alpha = 0; one.posed = false; one.shelved = false; lay(one,false); if staged { if !order.contains(one.id) { order.append(one.id) }; if let at = group(one)?.id, at != stage.book.current { appear(one); stageGo(at,front:one.id); return }; stageAgain(true) }; appear(one); raise(one.id) }
    private func read(_ one:SeamWindow,_ info:SeamInfo,_ old:SeamInfo?) {
        one.read(info)
        guard let old else { return }
        if info.full != old.full, info.full != (one.spot == .full) { set(one,info.full ? .full : .large) }
        else if info.large != old.large, info.large, one.spot.free, !own(info) { set(one,.large) }
        else if !info.large, old.large, one.spot == .large { set(one,.free(free(one))) }
        if info.least != old.least, !own(info) { lay(one,false) }
        fillBar()
    }
    private func pop(_ info:SeamInfo) {
        guard let screen else { return }
        if let one = pops[info.id] { one.read(info); seat(one); return }
        let one = SeamPop(info,screen)
        pops[info.id] = one; line.withLock { surfaces[info.id] = one.surface }
        insertSubview(one,belowSubview:ghost)
        seat(one)
        if screen.picture(info.id) != nil { one.surface.changed() }
    }

    // MARK: Between the computer and here

    /// The window a menu belongs to, also when it opened from another menu.
    private func owner(_ info:SeamInfo) -> SeamWindow? { var up = info.over; for _ in 0..<6 { if let one = windows[up] { return one }; guard let more = infos[up]?.over else { break }; up = more }; return windows[front] }
    func seat(_ pop:SeamPop) {
        guard let one = owner(pop.info) else { return }
        // A hint about a button that is not even shown would explain nothing. The controls of this device have their own.
        pop.isHidden = pop.info.hint && one.mount?.covers == true
        let from = one.info.frame.origin, at = one.content.origin, frame = pop.info.frame
        pop.frame = CGRect(x:at.x + (frame.minX - from.x) / one.each,y:at.y + (frame.minY - from.y) / one.each,width:frame.width / one.each,height:frame.height / one.each)
    }
    /// The place on the computer below a point of this view.
    func there(_ point:CGPoint) -> CGPoint? {
        for pop in pops.values.sorted(by:{ $0.id > $1.id }) where pop.frame.contains(point) && !pop.info.hint {
            guard let one = owner(pop.info) else { continue }
            return CGPoint(x:pop.info.frame.minX + (point.x - pop.frame.minX) * one.each,y:pop.info.frame.minY + (point.y - pop.frame.minY) * one.each)
        }
        guard let one = window(at:point), one.content.contains(point) else { return nil }
        let at = CGPoint(x:one.info.frame.minX + (point.x - one.content.minX) * one.each,y:one.info.frame.minY + (point.y - one.content.minY) * one.each)
        guard let size = screen?.size, at.x >= 0, at.y >= 0, at.x < size.width, at.y < size.height else { return nil }
        return at
    }
    /// And the other way round, for the pointer.
    func here(_ at:CGPoint) -> CGPoint {
        for id in order.reversed() { if let one = windows[id], !one.absent, one.info.frame.contains(at) { return CGPoint(x:one.content.minX + (at.x - one.info.frame.minX) / one.each,y:one.content.minY + (at.y - one.info.frame.minY) / one.each) } }
        return CGPoint(x:(at.x - (screen?.room(mark,root).shift ?? 0)) / each,y:at.y / each)
    }
    func window(at point:CGPoint) -> SeamWindow? { order.reversed().compactMap { windows[$0] }.first { !$0.absent && (!alone || $0.id == front) && $0.goal.contains(point) } }
    /// What is worth seeing when there is only little room.
    var focus:CGRect { windows[front].map { $0.isHidden || $0.content.width < 1 ? bounds : $0.content } ?? bounds }

    // MARK: Where they lie

    override func layoutSubviews() {
        super.layoutSubviews()
        if plan.whole != bounds, bounds.width > 40, bounds.height > 40 { arrange(false) }
    }
    /// On a device that is folded like a book the dock lies on one side of it.
    private var dockHalf:CGRect { if let fold, fold.height > fold.width, let last = halves.last { last } else { bounds } }
    func rearrange() { arrange(false); bar.setNeedsLayout(); bar.layoutIfNeeded() }
    func arrange(_ moving:Bool) {
        guard bounds.width > 40, bounds.height > 40 else { return }
        let old = plan
        plan.fold = fold; plan.whole = bounds; paper.frame = superview.map { convert($0.bounds,from:$0) } ?? bounds; arranger.frame = bounds
        let flat = bar.side == .bottom
        plan.room = flat ? CGRect(x:0,y:0,width:bounds.width,height:bounds.height - barRoom) : CGRect(x:bar.side == .left ? barRoom : 0,y:0,width:bounds.width - barRoom,height:bounds.height)
        stage.whole = plan.room; plan.room = narrowed(plan.room)
        let was = SeamSpaces.room(old), now = SeamSpaces.room(plan)
        empty.frame = plan.room.insetBy(dx:32,dy:0)
        let run = {
            self.bar.frame = flat ? CGRect(x:self.dockHalf.minX,y:self.bounds.height - (self.barRoom > 0 ? self.bar.high : 0),width:self.dockHalf.width,height:self.bar.high) : CGRect(x:self.bar.side == .left ? 0 : self.bounds.width - self.bar.high,y:0,width:self.bar.high,height:self.bounds.height); self.bar.alpha = self.barRoom > 0 && !self.alone ? 1 : 0; self.bar.isUserInteractionEnabled = self.barRoom > 0
            var placed:[CGRect] = []
            for one in self.windows.values.sorted(by:{ (self.order.firstIndex(of:$0.id) ?? .max) < (self.order.firstIndex(of:$1.id) ?? .max) }) {
                defer { if !one.absent, !self.own(one.info) { placed.append(one.goal) } }
                // In a window of its own a program always fills it. The remembered places are those of the desktop.
                if self.solo, !self.own(one.info) { if one.spot != .full { one.spot = .large }; self.lay(one,false); continue }
                // Each kind of room has its own arrangement, and it is there again when the room is.
                if was != now, old.room.width > 1, !self.own(one.info), let kept = self.spaces.places[now]?[one.name] {
                    // A share of a low room can be too little to read. It gets no smaller than it was, as far as there is room.
                    let last = one.spot; one.spot = kept.spot(self.plan.room)
                    if case .free(var frame) = one.spot {
                        if case .free(let before) = last { frame.size = CGSize(width:max(frame.width,min(before.width,self.plan.room.width,400)),height:max(frame.height,min(before.height,self.plan.room.height,340))) }
                        let seen = if case .free(let before) = last { SeamPlan.seen(before,in:old.room) } else { true }
                        one.spot = .free(self.plan.clear(seen ? self.plan.inside(frame) : self.plan.keep(frame),placed))
                    }
                    self.lay(one,false); continue
                }
                if old.fold == nil, self.plan.fold != nil, one.spot == .large { one.spot = self.plan.halves[(self.order.firstIndex(of:one.id) ?? 0) % 2] } else if old.stacks != self.plan.stacks { one.spot = self.plan.turned(one.spot) }
                // Turned over, a free window keeps its share of the room.
                if case .free(let frame) = one.spot, old.room.width > 1, old.room.size != self.plan.room.size || (old.fold == nil) != (self.plan.fold == nil) {
                    // Always reckoned from where the person put it, so that it is there again when the room is as large as before.
                    let from = one.anchor?.shown == frame ? one.anchor! : SeamWindow.Anchor(frame:frame,room:old.room,shown:frame)
                    one.spot = .free(self.plan.clear(SeamPlan.carry(from.frame,from.room,self.plan.room),placed)); self.lay(one,false)
                    if case .free(let shown) = one.spot { one.anchor = SeamWindow.Anchor(frame:from.frame,room:from.room,shown:shown) }
                } else { self.lay(one,false) }
            }
            if self.staged { for group in self.stage.book.groups where group.layout != .free { self.stageLay(group,false) } }
            for pop in self.pops.values { self.seat(pop) }
            self.seatDivider()
        }
        moving && !still ? UIView.animate(withDuration:0.3,delay:0,usingSpringWithDamping:1,initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState],animations:run) : run()
        dress(); stageSeat(moving || stage.engine.runs,seating); see(); if views.on { seatViews(false) }
    }
    /// Gives a window its frame, and tells the program how large it is now.
    func lay(_ one:SeamWindow,_ moving:Bool) {
        guard plan.room.width > 1 else { return }
        let plan = plan(of:one)
        defer { bend(one); dodge(one) }
        if let sheet = sheet(one) { aim(one,sheet,moving) } else if own(one.info) {
            let (size,each) = SeamPlan.show(one.info.frame.size,in:inner,each:each(one)); one.resize(each)
            var at = one.goal; if case .free(let frame) = one.spot { at = frame }
            aim(one,plan.keep(CGRect(x:at.minX,y:at.minY,width:size.width,height:size.height + one.head)),moving)
        } else {
            // A program that needs more than a small window gets it, instead of being shown too small to read.
            if case .free(var frame) = one.spot { let own = plan.roomy(one.info.least,each:each(one)), wants = one.mount?.wants ?? .zero, least = CGSize(width:max(own.width,min(plan.room.width,wants.width)),height:max(own.height,min(plan.room.height,wants.height))); if frame.width < least.width || frame.height < least.height { frame.size = CGSize(width:max(frame.width,least.width),height:max(frame.height,least.height)); frame.origin.x = min(frame.minX,max(plan.room.minX,plan.room.maxX - frame.width)); frame.origin.y = min(frame.minY,max(plan.room.minY,plan.room.maxY - frame.height)); one.spot = .free(frame) } }
            aim(one,plan.frame(one.spot),moving)
        }
    }
    private func aim(_ one:SeamWindow,_ frame:CGRect,_ moving:Bool) {
        if one.spot.free { one.spot = .free(frame) }
        let go = { one.aim(frame); one.layoutIfNeeded() }
        moving && !still ? UIView.animate(withDuration:0.34,delay:0,usingSpringWithDamping:0.86,initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState],animations:go) : go()
        tell(one); if views.on { seatViews(moving) } else if one.posed, !one.shelved { stageSeat(true,seating) }
    }
    private var root:CGSize {
        let base = max(base,each), least = windows.values.filter { !$0.isHidden }.map { own($0.info) ? $0.info.frame.size : $0.info.least }.reduce(CGSize.zero) { CGSize(width:max($0.width,$1.width),height:max($0.height,$1.height)) }
        return CGSize(width:Int(max(bounds.width * base,least.width).rounded(.up) + 3) & ~3,height:Int(max(bounds.height * base,least.height).rounded(.up) + 3) & ~3)
    }
    func tell(_ one:SeamWindow) {
        let content = one.content
        guard content.width > 1, content.height > 1, !one.elsewhere else { return }
        var size = one.info.frame.size
        if !own(one.info) { let (pixels,each) = SeamPlan.fill(content.size,least:one.info.least,each:each(one)); size = pixels; one.resize(each) }
        // Windows can have different sizes of pixels. Their places all use the largest, so what lies side by side here never
        // lies over each other there, and a press always reaches the window that was meant.
        let next = windows.values.filter { !$0.isHidden }.map(\.each).reduce(one.each,max)
        if next != base { base = next; for other in windows.values where other !== one && !other.isHidden { put(other,own(other.info) ? other.info.frame.size : sent[other.id]?.size ?? other.info.frame.size) } }
        put(one,size)
        let root = root
        guard let whole = screen?.room(mark,root).whole else { return }
        if let now = screen?.size, abs(now.width - whole.width) > 4 || abs(now.height - whole.height) > 4 { resizing?.cancel(); let work = DispatchWorkItem { [weak self] in guard let self, let to = screen?.room(mark,self.root).whole else { return }; _ = screen?.resize(width:Int(to.width),height:Int(to.height)) }; resizing = work; DispatchQueue.main.asyncAfter(deadline:.now() + 0.16,execute:work) }
    }
    private func put(_ one:SeamWindow,_ size:CGSize) {
        let content = one.content, root = root, shift = screen?.room(mark,root).shift ?? 0
        // The mouse of the computer only reaches what lies on its screen.
        let frame = CGRect(x:shift + max(0,min(root.width - size.width,(content.minX * base).rounded())),y:max(0,min(root.height - size.height,(content.minY * base).rounded())),width:size.width,height:size.height)
        if sent[one.id] != frame { sent[one.id] = frame; queue[one.id] = frame; flush() }
    }
    /// A program that is made larger under a finger draws itself again each time, so it hears of it twenty times a second at most.
    private func flush() {
        guard placing == nil else { return }
        let wait = max(0,0.05 - (CACurrentMediaTime() - last))
        let work = DispatchWorkItem { [weak self] in guard let self else { return }; placing = nil; last = CACurrentMediaTime(); for (id,frame) in queue { screen?.place(id,frame) }; queue = [:] }
        placing = work
        wait == 0 ? work.perform() : DispatchQueue.main.asyncAfter(deadline:.now() + wait,execute:work)
    }
    /// Only what somebody can see is sent and drawn.
    func see() {
        let shown = order.compactMap { windows[$0] }.filter { !$0.isHidden }, side = beside_ || over_ || stage.carried != nil, room = SeamPlan.seen(shown.filter { !$0.shelved }.map(\.goal)); var next = room.makeIterator()
        // What stands at the side is seen as long as the side is. What lies below others in the room is not.
        let seen = shown.map { one -> Bool in if one.shelved { return views.on || side && !alone }; let on = next.next() ?? true; return on || views.on || one.posed }
        var ids = Set<UInt32>()
        for (one,on) in zip(shown,seen) { if on { ids.insert(one.id) }; one.surface.rests = !on || one.mount?.covers == true; one.accessibilityElementsHidden = !on || one.shelved }
        screen?.see(mark,ids)
    }
    func seatDivider() {
        let halves = order.compactMap { windows[$0] }.filter { !$0.absent && $0.spot.half }
        let across = halves.contains { $0.spot == .left } && halves.contains { $0.spot == .right }, down = halves.contains { $0.spot == .top } && halves.contains { $0.spot == .bottom }
        divide.isHidden = !(across || down) || alone || views.on
        divide.upright = across || !down && !plan.stacks
        let a = plan.frame(divide.upright ? .left : .top)
        divide.frame = divide.upright ? CGRect(x:a.maxX + SeamPlan.gap / 2 - 13,y:0,width:26,height:plan.room.height) : CGRect(x:plan.room.minX,y:a.maxY + SeamPlan.gap / 2 - 13,width:plan.room.width,height:26)
        // It belongs to the two halves. What lies over them lies over the line as well.
        if !divide.isHidden, let top = order.reversed().lazy.compactMap({ self.windows[$0] }).first(where:{ !$0.absent && $0.spot.half }) { insertSubview(divide,aboveSubview:top) }
    }
    private func divided(_ by:CGFloat,_ ended:Bool) {
        let all = divide.upright ? plan.room.width : plan.room.height
        // A window needs room for its name and its buttons.
        let least = min(0.45,max(0.25,(divide.upright ? 168 : 132) / max(1,all)))
        plan.share = min(1 - least,max(least,plan.share + by / max(1,all)))
        if ended, let near = [1.0 / 3,0.5,2.0 / 3].map({ CGFloat($0) }).first(where:{ abs($0 - plan.share) < 0.035 }) { plan.share = near; TouchFeedback.shared.play(.detent) }
        for one in windows.values where one.spot.tiled { lay(one,ended) }
        seatDivider(); see()
    }

    // MARK: Which one is in front

    func raise(_ id:UInt32) {
        guard let one = windows[id] else { return }
        if staged, one.shelved || group(one).map({ $0.id != stage.book.current }) ?? false, !views.on, !one.elsewhere, let at = group(one)?.id { stageGo(at,front:id); return }
        // In a layout every window has its place, whichever was touched last.
        if let mine = group(one), mine.id == stage.book.current, mine.layout == .free, one.info.over == 0 { stage.book.raise(one.name) }
        front = id; screen?.turn(to:mark)
        // Halves stay together, and what a window asks stays above it.
        var up = [id]
        if one.spot.tiled { var taken = [one.goal]; for other in order.reversed() where other != id { if let beside = windows[other], !beside.absent, beside.spot.tiled, !taken.contains(where:{ $0.intersects(beside.goal) }) { taken.append(beside.goal); up.insert(other,at:0) } } }
        if let owner = windows[one.info.over] { up.insert(owner.id,at:0) }
        up += order.filter { child in windows[child].map { $0.info.over != 0 && $0.info.over == id } ?? false }
        order.removeAll { up.contains($0) }; order += up
        restack()
        dress(); fillBar(); see(); changed?()
    }
    /// The next one takes over when the front one is gone.
    func next() {
        if let one = windows[front], !one.absent, !away.contains(front) { fillBar(); dress(); return }
        front = order.last { windows[$0].map { !$0.absent && !away.contains($0.id) } ?? false } ?? 0
        if front != 0 { screen?.act("show",front) }
        dress(); fillBar(); changed?()
    }
    /// What was beside a window that closed gets its room.
    private func fill(after gone:SeamWindow) { if gone.spot.half { widen(gone.spot) } }
    private func widen(_ left:SeamPlan.Spot) {
        guard let half = order.reversed().compactMap({ windows[$0] }).first(where:{ !$0.absent && $0.spot == left.other }) else { return }
        half.spot = .large; screen?.act("large",half.id,["on":.flag(true)]); lay(half,true); dress(); remember()
    }
    func dress() {
        let shown = order.compactMap { windows[$0] }.filter { !$0.isHidden && !away.contains($0.id) }
        for one in shown {
            one.front = one.id == front
            one.plain = (one.spot == .large && (plan.narrow || edged) || one.spot == .full) && !views.on && !one.shelved
            let on = (!alone || one.id == front || infos[front]?.over == one.id) && one.mount?.quiet != true
            if one.alive, !one.shelved || alone { one.alpha = on ? 1 : 0 }
        }
        empty.alpha = shown.isEmpty ? 1 : 0
        let full = windows[front].map { $0.info.full && $0.spot == .full } ?? false && !alone
        // Over a window that has everything the dock is only its handle, until somebody wants it.
        bar.fold(windows[front]?.spot == .full && !alone && !calling && !views.on)
        out.isHidden = !full || views.on; out.frame = CGRect(x:bounds.midX - 24,y:6,width:48,height:30)
        bar.alpha = barRoom > 0 && !alone && !full ? 1 : 0; bar.isUserInteractionEnabled = bar.alpha > 0
        seatDivider()
    }

    // MARK: What a hand does with them

    func act(_ one:SeamWindow,_ deed:SeamWindow.Deed) {
        switch deed {
        case .close: TouchFeedback.shared.play(.detent); screen?.act("close",one.id)
        case .hide: TouchFeedback.shared.play(.retract); screen?.act("hide",one.id)
        case .touched: show(one.id)
        case .spot(let spot): TouchFeedback.shared.play(.traitSnap); set(one,spot)
        case .float: TouchFeedback.shared.play(.detent); set(one,.free(free(one)))
        case .flip: TouchFeedback.shared.play(one.spot == .full ? .retract : .expand); set(one,one.spot == .full ? .free(free(one)) : .full)
        }
    }
    func show(_ id:UInt32) { if let one = windows[id], one.elsewhere, let at = spaces.all.firstIndex(where:{ $0.id == one.space }) { go(at) }; stage.wants(id); screen?.act("show",id); if windows[id]?.isHidden == false { raise(id) } }
    /// Where it was before it filled everything, or a comfortable part of the room.
    func free(_ one:SeamWindow) -> CGRect {
        if let before = one.before { return plan.keep(before) }
        let room = plan.room, size = CGSize(width:room.width * (plan.narrow ? 0.86 : 0.62),height:room.height * (plan.narrow ? 0.6 : 0.72))
        return CGRect(x:room.midX - size.width / 2,y:room.minY + (room.height - size.height) / 3,width:size.width,height:size.height).integral
    }
    func set(_ one:SeamWindow,_ spot:SeamPlan.Spot) {
        if glide.id == one.id { glide.stop() }
        let last = one.spot
        if case .free(let frame) = last { one.before = frame }
        one.spot = spot
        // The program itself only hears of it when it was the one that asked.
        if one.info.full, spot != .full { screen?.act("full",one.id,["on":.flag(false)]) }
        // A window that is put somewhere else by itself no longer keeps to the layout of its group.
        loosen(one)
        if (last == .large) != (spot == .large) { screen?.act("large",one.id,["on":.flag(spot == .large)]) }
        // One half asks for the other: the window used last goes there.
        if let other = spot.other, last.free || last == .large || last == .full, !order.contains(where:{ $0 != one.id && windows[$0].map { !$0.absent && $0.spot.tiled } ?? false }), let half = order.reversed().compactMap({ windows[$0] }).first(where:{ $0.id != one.id && !$0.absent && !own($0.info) }) { if case .free(let frame) = half.spot { half.before = frame }; half.spot = other; lay(half,true) }
        raise(one.id); lay(one,true); dress(); see()
        for pop in pops.values { seat(pop) }
        remember()
    }
    private var start = CGRect.zero, grip = CGPoint.zero, snap:SeamPlan.Spot?, pull:SeamPlan.Pull?
    let glide = SeamGlide(); private let guides = SeamGuides()
    private var mirrored:Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }
    /// What a window can hold on to.
    private func beside(_ one:SeamWindow) -> [CGRect] { order.compactMap { windows[$0] }.filter { $0 !== one && !$0.absent && !own($0.info) }.map(\.goal) }
    private func drag(_ one:SeamWindow,_ pan:UIPanGestureRecognizer) {
        let finger = pan.location(in:self)
        switch pan.state {
        case .began:
            glide.stop(); show(one.id)
            // Pulled out of its place it becomes as large as it was before, and stays under the finger.
            let share = min(1,max(0,(finger.x - one.goal.minX) / max(1,one.goal.width)))
            if !one.spot.free { let size = free(one).size; start = CGRect(x:finger.x - size.width * share,y:one.goal.minY,width:size.width,height:size.height); let last = one.spot; one.spot = .free(start); if last.half { widen(last) }; if last == .large { screen?.act("large",one.id,["on":.flag(false)]) }; aim(one,start,true); dress() } else { start = one.goal }
            grip = finger; snap = nil; pull = SeamPlan.Pull(plan)
            if guides.superview == nil { insertSubview(guides,aboveSubview:ghost) }; guides.frame = bounds; bringSubviewToFront(guides)
            TouchFeedback.shared.play(.detent)
        case .changed:
            guard pull != nil else { return }
            // On its way to the side it gets as small as it will be there.
            if stagePull(one,finger) { snap = nil; guides.show([]); ghost.alpha = 0; return }
            let free = pull!.rubber(start.offsetBy(dx:finger.x - grip.x,dy:finger.y - grip.y),from:start), next = own(one.info) ? nil : plan.snap(finger)
            // Near another one its edges hold it a little. On the way to a side they would only be in the way.
            let held = next == nil && !own(one.info) ? pull!.magnet(free,beside(one)) : (free,[])
            guides.show(held.1); one.spot = .free(held.0); one.aim(held.0)
            for pop in pops.values { seat(pop) }
            if next != snap {
                snap = next; if next != nil { TouchFeedback.shared.play(.traitTick) }
                if let next { if ghost.alpha == 0 { ghost.frame = one.goal }; UIView.animate(withDuration:0.2,delay:0,options:[.beginFromCurrentState,.curveEaseOut]) { self.ghost.alpha = 1; self.ghost.frame = self.plan.frame(next).insetBy(dx:4,dy:4) } } else { UIView.animate(withDuration:0.14) { self.ghost.alpha = 0 } }
            }
            see()
        default:
            UIView.animate(withDuration:0.16) { self.ghost.alpha = 0 }; guides.show([])
            if stageDrop(one,finger,pan.state == .ended) { one.spot = .free(start); lay(one,false); snap = nil; pull = nil; return }
            loosen(one)
            let speed = pan.state == .ended ? pan.velocity(in:self) : .zero, thrown = pan.state == .ended && !own(one.info) ? snap ?? plan.throwSpot(one.goal,speed) : nil
            if let thrown { one.before = start; one.spot = .free(start); act(one,.spot(thrown)) }
            else {
                let to = plan.land(one.goal,still ? .zero : speed,beside(one),rtl:mirrored), end = { [weak self,weak one] in guard let self, let one else { return }; one.spot = .free(to); aim(one,to,false); for pop in pops.values { seat(pop) }; see(); remember() }
                if still { end() } else { glide.go(one.id,from:one.goal,to:to,speed,move:{ [weak self,weak one] frame in guard let self, let one, one.spot.free else { self?.glide.stop(); return }; one.spot = .free(frame); one.aim(frame); for pop in pops.values { seat(pop) } },done:end) }
            }
            snap = nil; pull = nil
        }
    }
    /// All windows that stand free, beside each other instead of over each other.
    func tidy() {
        let all = order.compactMap { windows[$0] }.filter { !$0.absent && !own($0.info) }
        guard !all.isEmpty else { return }
        glide.stop(); TouchFeedback.shared.play(.traitSnap)
        for (one,frame) in zip(all,plan.tidy(all.map(\.goal))) { if one.spot == .large { screen?.act("large",one.id,["on":.flag(false)]) }; one.spot = .free(frame); lay(one,true) }
        dress(); see(); remember()
    }
    private var calm:DispatchWorkItem?
    /// Only once the hand rests.
    func calmly(_ act:@escaping ()->Void) { calm?.cancel(); let rest = DispatchWorkItem(block:act); calm = rest; DispatchQueue.main.asyncAfter(deadline:.now() + 0.14,execute:rest) }
    /// The windows of its layout, and where they were when the hand came down.
    var linked:[(one:SeamWindow,from:CGRect)] = []
    private var pulled:(one:SeamWindow,edge:SeamPlan.Edge,from:CGRect)?
    @objc private func stretch(_ pan:UIPanGestureRecognizer) {
        let by = pan.translation(in:self)
        switch pan.state {
        case .began:
            guard let (one,edge) = held else { return }
            pulled = (one,edge,one.goal); linked = stageLinked(one); show(one.id); TouchFeedback.shared.play(.detent)
        case .changed:
            guard let (one,edge,from) = pulled else { return }
            let least = CGSize(width:one.info.least.width / each(one) / SeamPlan.dense,height:one.info.least.height / each(one) / SeamPlan.dense), frame = plan.stretch(from,edge,by,least:least)
            if !linked.isEmpty { stageStretch(one,edge,by); see(); return }
            // The picture follows the hand at once. The program hears of its new size when the hand rests, and only then.
            one.spot = .free(frame); one.pulled = true; one.aim(frame); one.layoutIfNeeded(); see()
            calm?.cancel(); let rest = DispatchWorkItem { [weak self,weak one] in if let self, let one { tell(one) } }; calm = rest; DispatchQueue.main.asyncAfter(deadline:.now() + 0.14,execute:rest)
        default:
            calm?.cancel(); calm = nil
            if let one = pulled?.one, !linked.isEmpty { stageStretched(one); linked = [] } else if let one = pulled?.one { tell(one); remember(); DispatchQueue.main.asyncAfter(deadline:.now() + 0.9) { [weak one] in one?.pulled = false } }
            pulled = nil
        }
    }
    /// The edge is the one the finger came down on. Once a pan begins, the finger is already somewhere else.
    private var held:(SeamWindow,SeamPlan.Edge)?
    func gestureRecognizer(_ one:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool { held = edge(touch.location(in:self)); return held != nil }
    private func edge(_ point:CGPoint) -> (SeamWindow,SeamPlan.Edge)? {
        for id in order.reversed() { if let one = windows[id], !one.absent { if let edge = one.edge(point) { return (one,edge) }; if one.goal.contains(point) { return nil } } }
        return nil
    }
    /// The content of a window is not touched here: such a touch falls through to the hands on the computer.
    override func hitTest(_ point:CGPoint,with event:UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, alpha > 0.01, !alone, bounds.contains(point) else { return nil }
        if arranger.on { return arranger }
        if views.on { return bar.hitTest(convert(point,to:bar),with:event) ?? views.hitTest(convert(point,to:views),with:event) ?? views }
        for one in [out,bar] as [UIView] { if let hit = one.hitTest(convert(point,to:one),with:event) { return hit } }
        if staged, let hit = stage.shelf.hitTest(convert(point,to:stage.shelf),with:event) { return hit }
        if pops.values.contains(where:{ $0.frame.contains(point) && !$0.info.hint }) { return nil }
        if !divide.isHidden, let hit = divide.hitTest(convert(point,to:divide),with:event), !(window(at:point)?.spot.free ?? false) { return hit }
        if edge(point) != nil { return self }
        guard let one = window(at:point) else { return self }
        return one.hitTest(convert(point,to:one),with:event)
    }

    // MARK: The row of programs

    func program(_ info:SeamInfo) -> SeamProgram? { session.flatMap { SeamProgram.of(info,in:$0.programs) } }
    func key(_ info:SeamInfo) -> String { "?" + info.program.lowercased() }
    func icon(_ id:UInt32,small:Bool = true) -> UIImage? {
        guard let session, let info = infos[id] else { return nil }
        if let one = program(info) { return SeamIcon.image(one,session.id,small:small) }
        return SeamIcon.image(window:icons[id] ?? Data(),info.program.isEmpty ? info.title : info.program,small:small)
    }
    @objc private func pictured() { fillBar(); if views.on { seatViews(false) } }
    /// The name, and whether the computer does not allow it at all.
    var failed:((String,Bool)->Void)?
    func start(_ id:String) {
        guard let session else { return }
        if views.on { overview(false) }
        started?(session.programs.first { $0.id == id }?.name ?? id)
        // What is opened here also appears here, and not in another window of the same computer.
        screen?.turn(to:mark)
        bar.waiting = id; bar.shelf.opened(id); bar.shelf.save(session.id); fillBar()
        Task { [weak self] in
            do { try await session.start(id) } catch { self?.bar.waiting = nil; self?.failed?(session.programs.first { $0.id == id }?.name ?? id,false); return }
            try? await Task.sleep(for:.seconds(20)); if self?.bar.waiting == id { self?.bar.waiting = nil }
        }
    }
    func pin(_ id:String,_ on:Bool) { guard let session else { return }; bar.shelf.pin(id,on,session.programs); bar.shelf.save(session.id); fillBar() }
}

/// The line between two halves. It is moved with a finger, and stops softly at thirds and in the middle.
final class SeamDivider:UIView {
    var moved:((CGFloat,Bool)->Void)?
    var upright = true { didSet { setNeedsLayout() } }
    private let line = UIView()
    init() {
        super.init(frame:.zero)
        line.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.5); line.layer.cornerRadius = 2; line.isUserInteractionEnabled = false; addSubview(line)
        addGestureRecognizer(UIPanGestureRecognizer(target:self,action:#selector(pan(_:))))
        isAccessibilityElement = true; accessibilityTraits = .adjustable; accessibilityLabel = ComputerAgent.say("Share of the two windows")
    }
    required init?(coder:NSCoder) { fatalError() }
    override func accessibilityIncrement() { moved?(40,true) }
    override func accessibilityDecrement() { moved?(-40,true) }
    override func layoutSubviews() { super.layoutSubviews(); line.bounds.size = upright ? CGSize(width:4,height:44) : CGSize(width:44,height:4); line.center = CGPoint(x:bounds.midX,y:bounds.midY) }
    @objc private func pan(_ pan:UIPanGestureRecognizer) { let by = pan.translation(in:superview); pan.setTranslation(.zero,in:superview); moved?(upright ? by.x : by.y,pan.state == .ended || pan.state == .cancelled) }
}
