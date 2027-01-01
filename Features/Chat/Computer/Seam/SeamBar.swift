import UIKit

/// Something that wants to be somewhere and gets there with weight.
struct DockSpring {
    var x:CGFloat, v:CGFloat = 0, to:CGFloat
    init(_ x:CGFloat) { self.x = x; to = x }
    /// Whether it still moves.
    mutating func step(_ time:CGFloat,_ stiff:CGFloat = 340,_ damp:CGFloat = 0.8) -> Bool {
        var left = time; let drag = 2 * damp * sqrt(stiff)
        while left > 0 { let dt = min(left,1 / 240); v += ((to - x) * stiff - v * drag) * dt; x += v * dt; left -= dt }
        if abs(to - x) < 0.002, abs(v) < 0.02 { x = to; v = 0; return false }
        return true
    }
    mutating func snap() { x = to; v = 0 }
}

/// Where everything on the dock lies along its glass, measured from the middle. Only numbers, so that it can be tested.
struct DockPlan {
    var unit:CGFloat = 54, gain:CGFloat = 0.4
    /// How far to each side a pointer is felt, in places.
    static let reach:CGFloat = 2.5
    /// The size of each thing and where its middle goes when a pointer stands at `point`. What lies under the pointer stays there.
    func spread(_ middles:[CGFloat],_ point:CGFloat,_ strength:CGFloat) -> (places:[CGFloat],sizes:[CGFloat],from:CGFloat,to:CGFloat) {
        guard let first = middles.first, let last = middles.last else { return ([],[],0,0) }
        let sizes = middles.map { one -> CGFloat in let d = abs(one - point) / unit / Self.reach; return d >= 1 ? 1 : 1 + gain * strength * pow(cos(d * .pi / 2),2) }
        var edge = first - unit / 2, at = edge, places:[CGFloat] = [], under = point
        for (n,one) in middles.enumerated() {
            let begin = one - unit / 2, free = begin - edge
            if point >= edge, point < begin { under = at + point - edge }
            at += free
            if point >= begin, point <= begin + unit { under = at + (point - begin) * sizes[n] }
            places.append(at + unit * sizes[n] / 2); at += unit * sizes[n]; edge = begin + unit
        }
        if point < first - unit / 2 { under = point } else if point > last + unit / 2 { under = at + point - edge }
        let shift = point - under
        return (places.map { $0 + shift },sizes,first - unit / 2 + shift,at + shift)
    }
    /// What is carried pushes its neighbours aside, the nearest most.
    func push(_ middle:CGFloat,_ point:CGFloat) -> CGFloat { let d = (middle - point) / unit; return abs(d) < 0.02 ? 0 : (d < 0 ? -1 : 1) * unit * 0.2 * exp(-d * d / 1.4) }
}

/// The dock: everything there is, what is kept at hand, and what is open, standing on one shelf of glass. All that moves here is
/// moved by the same springs.
final class SeamBar:UIView,UIDropInteractionDelegate,UIScrollViewDelegate {
    enum Side:String { case bottom, left, right }
    /// The glass, and the room that windows leave for it.
    static let thick:CGFloat = 72, high:CGFloat = 80
    /// On a large screen everything in it is a little larger. The pictures have the pixels for it.
    var grown:CGFloat = 1 { didSet { if grown != oldValue { rest = true; setNeedsLayout() } } }
    var high:CGFloat { (Self.high * grown).rounded() }
    static func grown(_ room:CGSize) -> CGFloat { min(room.width,room.height) >= 700 ? 1.2 : 1 }
    struct Item:Equatable { let id:String; var name:String, image:UIImage?, pinned:Bool, windows:[UInt32] = [], front = false, badge:UIImage? = nil
        var system:Bool { id.hasPrefix("=") }
        /// A window that was put away, with its own picture.
        var mini:Bool { id.hasPrefix("~") }
        /// What is kept, what else is open, and behind the last line windows that were put away and the trash.
        var part:Int { mini || id == "=trash" || id == "=keyboard" ? 2 : system || pinned ? 0 : 1 }
    }
    var shelf = SeamShelf()
    /// What the dock itself can be set to, for a finger that stays between its pictures.
    var own:(()->KitPage)?
    /// A real keyboard is there, so nobody has to call one.
    var typed = false { didSet { if typed != oldValue { fill(apps) } } }
    private var call:KitMenuCall?
    var open:(()->Void)?, pick:((Item)->Void)?, menu:((Item)->KitPage)?, keys:(()->Void)?, all_:(()->Void)?, trash:(()->Void)?
    /// Pictures of the windows of a program as they are right now.
    var order:((String,Int)->Void)?
    /// It was called while it was put away, or a pointer left it again.
    var called:((Bool)->Void)?
    /// A program that was asked for and has no window yet.
    var waiting:String? { didSet { if waiting != oldValue { for one in tiles { one.wait(one.item.id == waiting,side) } } } }
    var typing = false { didSet { if typing != oldValue { fill(apps) } } }
    var side = Side.bottom { didSet { if side != oldValue { rest = true; setNeedsLayout() } } }
    /// Away it is only a short handle of the same glass at the edge.
    private(set) var folded = false

    private var apps:[Item] = [], tiles:[DockTile] = [], leaving:[DockTile] = [], began = false
    /// The row with everything on it. The shelf is only its lower part, what stands on it looks over its far edge.
    private let glass = UIView(), shelf_ = DockShelf(), scroll = UIScrollView(), handle = UIView(), tip = DockTip()
    private var need:CGFloat = 0
    private var plan = DockPlan(), lens = DockSpring(0), away = DockSpring(0), point:CGFloat = 0, long:CGFloat = 0
    private var carried:(id:String,slot:Int,at:CGFloat)?
    private var link:CADisplayLink?, clock:CFTimeInterval = 0, rest = true, painted = CGSize.zero
    private var flat:Bool { side == .bottom }
    /// Written from the right, it also begins there.
    private var sign:CGFloat { flat && effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1 }
    private var still:Bool { UIAccessibility.isReduceMotionEnabled }

    init() {
        super.init(frame:.zero)
        accessibilityIdentifier = "seam.bar"
        scroll.showsHorizontalScrollIndicator = false; scroll.showsVerticalScrollIndicator = false; scroll.contentInsetAdjustmentBehavior = .never; scroll.delegate = self
        addSubview(glass); for view in [shelf_,scroll,handle] as [UIView] { glass.addSubview(view) }; addSubview(tip)
        handle.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.7); handle.layer.cornerRadius = 2; handle.isUserInteractionEnabled = false; handle.alpha = 0
        addGestureRecognizer(UIHoverGestureRecognizer(target:self,action:#selector(hover(_:))))
        // Pushed away from its edge it shows all windows. Put away, a tap or the same push calls it.
        let push = UIPanGestureRecognizer(target:self,action:#selector(push(_:))); push.delegate = pushes; addGestureRecognizer(push)
        let tap = UITapGestureRecognizer(target:self,action:#selector(tapped)); tap.cancelsTouchesInView = false; addGestureRecognizer(tap)
        scroll.addInteraction(UIDropInteraction(delegate:self))
        let call = KitMenuCall(self); call.tailed = true; self.call = call
        call.ask = { [weak self] at in guard let self, !folded, let own, !tiles.contains(where:{ $0.frame.contains(self.convert(at,to:self.scroll)) }) else { return nil }; return (CGRect(x:at.x - 1,y:flat ? glass.frame.minY : at.y - 1,width:2,height:flat ? glass.frame.height : 2),{ own() }) }
        registerForTraitChanges([UITraitDisplayScale.self,UITraitLayoutDirection.self]) { (bar:SeamBar,_) in bar.rest = true; bar.setNeedsLayout() }
    }
    required init?(coder:NSCoder) { fatalError() }
    private final class Pushes:NSObject,UIGestureRecognizerDelegate {
        weak var bar:SeamBar?
        func gestureRecognizerShouldBegin(_ one:UIGestureRecognizer) -> Bool { guard let bar, let pan = one as? UIPanGestureRecognizer else { return true }; let by = pan.velocity(in:bar); return bar.side == .bottom ? by.y < 0 && abs(by.y) > abs(by.x) * 1.3 : (bar.side == .left ? by.x > 0 : by.x < 0) && abs(by.x) > abs(by.y) * 1.3 }
        func gestureRecognizer(_ one:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool { false }
    }
    private lazy var pushes:Pushes = { let one = Pushes(); one.bar = self; return one }()
    @objc private func push(_ pan:UIPanGestureRecognizer) { if pan.state == .ended { let by = pan.translation(in:self); if max(abs(by.x),abs(by.y)) > 24 { folded ? called?(true) : all_?() } } }
    @objc private func tapped() { if folded { called?(true) } }

    // MARK: What lies on it

    func fill(_ items:[Item]) {
        apps = items
        func own(_ id:String,_ name:String,_ on:Bool = false) -> Item { Item(id:"=" + id,name:ComputerAgent.say(name),image:SeamIcon.system(id),pinned:false,windows:on ? [0] : [],front:on) }
        let head = [own("launcher","All apps")] + (long >= 560 ? [own("windows","All windows")] : [])
        let all = head + items.filter { $0.part == 0 } + items.filter { $0.part == 1 } + items.filter(\.mini) + (items.isEmpty ? [] : [own("trash","Trash")]) + (typed ? [] : [own("keyboard","Keyboard",typing)])
        guard all != tiles.map(\.item) else { return }
        var old = Dictionary(uniqueKeysWithValues:tiles.map { ($0.item.id,$0) })
        tiles = all.map { item in
            if let one = old.removeValue(forKey:item.id) { one.item = item; return one }
            let one = DockTile(item,self); scroll.addSubview(one); shelf_.pool.addSubview(one.mirror)
            one.addAction(UIAction { [weak self,weak one] _ in if let one { self?.press(one.item) } },for:.touchUpInside)
            one.wait(item.id == waiting,side); one.born = false
            return one
        }
        for one in old.values { one.show.to = 0; one.isUserInteractionEnabled = false; one.accessibilityElementsHidden = true; leaving.append(one) }
        aim(); began ? move() : settle()
    }
    private func press(_ item:Item) {
        switch item.id {
        case "=launcher": TouchFeedback.shared.play(.expand); open?()
        case "=windows": all_?()
        case "=trash": TouchFeedback.shared.play(.detent); trash?()
        case "=keyboard": TouchFeedback.shared.play(.detent); keys?()
        default: pick?(item)
        }
    }
    func fold(_ on:Bool) { guard on != folded else { return }; folded = on; away.to = on ? 1 : 0; if on { lens.to = 0; tip.hide() }; scroll.accessibilityElementsHidden = on; scroll.isUserInteractionEnabled = !on; move() }
    /// Where a window goes when it is put away.
    func place(of id:String,in view:UIView) -> CGPoint? {
        layoutIfNeeded(); guard let one = tiles.first(where:{ $0.item.id == id }) else { return nil }
        // Where it is going to be, also while the others still make room for it.
        if !scroll.isScrollEnabled { return convert(flat ? CGPoint(x:bounds.midX + one.spot.to * sign,y:glass.frame.minY + one.middle) : CGPoint(x:bounds.midX,y:bounds.midY + one.spot.to),to:view) }
        return one.convert(CGPoint(x:one.bounds.midX,y:one.bounds.midY),to:view)
    }
    /// The glass, in the coordinates of whoever holds the dock.
    var ground:CGRect { convert(glass.frame,to:superview) }

    // MARK: Where everything goes

    /// The places in the row while nothing is enlarged. A thin line with a little air stands wherever another kind of thing begins.
    private static let air:CGFloat = 18, ends:CGFloat = 13
    private func aim() {
        let count = tiles.count; guard count > 0, long > 0 else { return }
        let head = tiles.prefix { $0.item.system && $0.item.part == 0 }.count
        func airs(_ row:[DockTile]) -> CGFloat { CGFloat(zip(row,row.dropFirst()).filter { $0.item.part != $1.item.part }.count) * Self.air }
        let gaps = airs(tiles)
        plan.unit = max(46,min((56 * grown).rounded(),(long - 4 - Self.ends * 2 - gaps) / CGFloat(count)))
        let need = CGFloat(count) * plan.unit + gaps
        var row = tiles
        if let carried, let from = row.firstIndex(where:{ $0.item.id == carried.id }) { let one = row.remove(at:from); row.insert(one,at:min(row.count,head + carried.slot)) }
        var past:CGFloat = 0, last = row.first?.item.part ?? 0
        for (n,one) in row.enumerated() {
            if carried == nil || one.item.id != carried?.id { if one.item.part != last { past += Self.air; last = one.item.part } }
            var to = -need / 2 + (CGFloat(n) + 0.5) * plan.unit + past
            if let carried, one.item.id != carried.id, !one.item.system { to += plan.push(to,carried.at) }
            one.spot.to = to; one.show.to = 1
            if !one.born { one.born = true; one.spot = DockSpring(to); one.show = DockSpring(0); one.show.to = 1 }
        }
        self.need = need
        // Enlarged it must still fit between the ends.
        plan.gain = need > long - 4 - Self.ends * 2 ? 0 : min(0.5,max(0,(long - Self.ends * 2 - need) / plan.unit / 2.2))
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let now = flat ? bounds.width : bounds.height
        if now != long { let crossed = (now >= 560) != (long >= 560); long = now; if crossed || !began { fill(apps) }; rest = true }
        if rest { rest = false; aim(); began ? move() : settle() } else if painted != bounds.size { render() }
    }
    private func settle() { began = long > 0; lens.snap(); away.snap(); for one in tiles { one.spot.snap(); one.show.snap() }; for one in leaving { one.mirror.removeFromSuperview(); one.removeFromSuperview() }; leaving = []; render() }
    private func move() {
        if still || window == nil { settle(); return }
        guard link == nil else { return }
        let made = CADisplayLink(target:DockClock(self),selector:#selector(DockClock.tick(_:))); made.preferredFrameRateRange = CAFrameRateRange(minimum:60,maximum:120,preferred:120)
        clock = 0; made.add(to:.main,forMode:.common); link = made
    }
    fileprivate func tick(_ link:CADisplayLink) {
        let time = clock == 0 ? link.duration : min(0.05,link.targetTimestamp - clock); clock = link.targetTimestamp
        var alive = lens.step(time,420,0.95)
        alive = away.step(time,260,0.86) || alive
        for one in tiles + leaving { alive = one.spot.step(time,carried == nil ? 300 : 380,carried == nil ? 0.82 : 0.66) || alive; alive = one.show.step(time,320,0.74) || alive }
        leaving.removeAll { one in guard one.show.to == 0, one.show.x < 0.02 else { return false }; one.mirror.removeFromSuperview(); one.removeFromSuperview(); return true }
        render()
        if !alive { link.invalidate(); self.link = nil }
    }
    override func didMoveToWindow() { super.didMoveToWindow(); if window == nil { link?.invalidate(); link = nil; carried = nil } else { rest = true; setNeedsLayout() } }
    private func render() { UIView.performWithoutAnimation { draw() } }
    private func draw() {
        painted = bounds.size
        guard !tiles.isEmpty, bounds.width > 1 else { return }
        let gone = min(1,max(0,away.x)), stay = 1 - gone, thick = (Self.thick * grown).rounded(), across = flat ? bounds.height : bounds.width
        // A place that is being opened or closed is only as wide as what lies there.
        let row = tiles.sorted { $0.spot.x < $1.spot.x }, at = plan.spread(row.map(\.spot.x),point,max(0,lens.x))
        let edge = Self.ends, most = long - 4, from = max(-most / 2,min(at.from,row[0].spot.x - plan.unit / 2) - edge), to = min(most / 2,max(at.to,row[row.count - 1].spot.x + plan.unit / 2) + edge)
        let run = max(1,to - from), middle = (from + to) / 2, small = flat ? CGSize(width:72,height:16) : CGSize(width:16,height:72)
        let shut = flat ? CGPoint(x:bounds.midX,y:bounds.height - 11) : CGPoint(x:side == .left ? 11 : bounds.width - 11,y:bounds.midY)
        let wide = CGSize(width:flat ? run : thick,height:flat ? thick : run), home = flat ? CGPoint(x:bounds.midX + middle * sign,y:across / 2) : CGPoint(x:across / 2,y:bounds.midY + middle)
        func mix(_ a:CGFloat,_ b:CGFloat) -> CGFloat { a + (b - a) * gone }
        let size = CGSize(width:mix(wide.width,small.width),height:mix(wide.height,small.height)), centre = CGPoint(x:mix(home.x,shut.x),y:mix(home.y,shut.y))
        glass.frame = CGRect(x:centre.x - size.width / 2,y:centre.y - size.height / 2,width:size.width,height:size.height)
        shelf_.frame = glass.bounds; shelf_.scale = grown; shelf_.lay(size,side,gone)
        handle.bounds.size = flat ? CGSize(width:36,height:4) : CGSize(width:4,height:36); handle.center = CGPoint(x:size.width / 2,y:size.height / 2); handle.alpha = max(0,gone * 2 - 1)
        let need = need + edge, rolls = need + edge > most + 1
        scroll.frame = glass.bounds; scroll.isScrollEnabled = rolls && !folded; scroll.clipsToBounds = rolls; scroll.alpha = max(0,1 - gone * 1.7)
        scroll.contentSize = rolls ? (flat ? CGSize(width:need + edge,height:size.height) : CGSize(width:size.width,height:need + edge)) : size
        let origin = rolls ? (need + edge) / 2 : (flat ? size.width : size.height) / 2 - (flat ? middle * sign : middle) * stay
        for (n,one) in row.enumerated() {
            let show = max(0,one.show.x), big = at.sizes[n] * (0.55 + 0.45 * show) * (1 - 0.6 * gone), along = origin + (rolls ? one.spot.x : at.places[n]) * (flat ? sign : 1) * stay
            one.thick = thick; one.scale = grown; one.set(flat ? CGPoint(x:along,y:size.height / 2) : CGPoint(x:size.width / 2,y:along),plan.unit,at.sizes[n],big,side)
            one.alpha = carried?.id == one.item.id ? 0 : min(1,show); one.mirror.alpha = one.alpha; one.layer.zPosition = at.sizes[n]
        }
        // The lines go with what they stand between.
        var crossings:[CGFloat] = [], shown:CGFloat = 1
        for (a,b) in zip(row,row.dropFirst()) where a.item.part != b.item.part {
            let end = flat ? a.center.x + sign * a.bounds.width / 2 : a.center.y + a.bounds.height / 2, begin = flat ? b.center.x - sign * b.bounds.width / 2 : b.center.y - b.bounds.height / 2
            crossings.append((end + begin) / 2); shown = min(shown,max(0,min(a.show.x,b.show.x)))
        }
        self.crossings = crossings; crossed = carried == nil && !crossings.isEmpty ? shown * max(0,1 - gone * 2) : 0; roll()
        for one in leaving { let show = max(0,one.show.x); one.set(flat ? CGPoint(x:origin + one.spot.x * sign,y:size.height / 2) : CGPoint(x:size.width / 2,y:origin + one.spot.x),plan.unit,1,0.55 + 0.45 * show,side); one.alpha = min(1,show); one.mirror.alpha = one.alpha }
        // The name of what lies below the pointer.
        if lens.to > 0, carried == nil, !folded, let n = row.indices.min(by:{ abs(at.places[$0] - point) < abs(at.places[$1] - point) }), abs(at.places[n] - point) < plan.unit * 0.8 {
            let far = (at.sizes[n] - 1) * DockTile.side * plan.unit / 56, base = flat ? CGPoint(x:bounds.midX + at.places[n] * sign,y:glass.frame.minY + row[n].over - 14) : CGPoint(x:side == .left ? glass.frame.maxX + far + 14 : glass.frame.minX - far - 14,y:bounds.midY + at.places[n])
            tip.show(row[n].item.name,base,side,within:flat ? bounds.width : 0)
        } else { tip.hide() }
    }
    private var crossings:[CGFloat] = [], crossed:CGFloat = 0
    /// What lies in the glass goes with what stands on it.
    private func roll() {
        let by = scroll.contentOffset
        shelf_.pool.bounds.origin = by; shelf_.cross(crossings.map { $0 - (flat ? by.x : by.y) },glass.bounds.size,crossed)
    }
    func scrollViewDidScroll(_ scroll:UIScrollView) { tip.hide(); if began { roll() } }
    override func hitTest(_ hit:CGPoint,with event:UIEvent?) -> UIView? {
        // What is enlarged can also be pressed where it looks over the edge.
        let over = lens.x > 0.5 ? 30.0 : 0, area = folded ? glass.frame.insetBy(dx:-28,dy:-14) : glass.frame.inset(by:UIEdgeInsets(top:flat ? -over : 0,left:side == .right ? -over : 0,bottom:0,right:side == .left ? -over : 0))
        guard area.contains(hit) else { return nil }
        if folded { return self }
        return super.hitTest(hit,with:event) ?? tiles.last { $0.frame.contains(convert(hit,to:scroll)) } ?? self
    }

    // MARK: A pointer, or a Pencil above it

    /// Where something lies along the row, from the middle.
    private func along(_ at:CGPoint) -> CGFloat { flat ? (at.x - bounds.midX) * sign : at.y - bounds.midY }
    @objc private func hover(_ hover:UIHoverGestureRecognizer) {
        let inside = hover.state == .began || hover.state == .changed
        if folded { if inside { called?(true) }; return }
        if !inside { called?(false) }
        guard !still else { return }
        if inside { point = along(hover.location(in:self)) }
        // A Pencil is felt more the nearer it comes.
        lens.to = inside && carried == nil ? 1 - 0.45 * min(1,max(0,hover.zOffset)) : 0
        move(); if link == nil { render() }
    }

    // MARK: Another order

    func lift(_ item:Item) { carried = (item.id,apps.firstIndex { $0.id == item.id } ?? 0,tiles.first { $0.item.id == item.id }?.spot.x ?? 0); lens.to = 0; aim(); move() }
    func drop() { guard carried != nil else { return }; carried = nil; aim(); move() }
    func dropInteraction(_ interaction:UIDropInteraction,canHandle session:any UIDropSession) -> Bool { session.localDragSession?.items.first?.localObject is Item }
    func dropInteraction(_ interaction:UIDropInteraction,sessionDidUpdate session:any UIDropSession) -> UIDropProposal {
        guard let item = session.localDragSession?.items.first?.localObject as? Item else { return UIDropProposal(operation:.cancel) }
        let at = along(convert(session.location(in:scroll),from:scroll)) + (scroll.isScrollEnabled ? (flat ? scroll.contentOffset.x + scroll.bounds.width / 2 - scroll.contentSize.width / 2 : scroll.contentOffset.y + scroll.bounds.height / 2 - scroll.contentSize.height / 2) : 0)
        let head = tiles.prefix { $0.item.system && $0.item.part == 0 }.count, kept = apps.filter { $0.pinned && $0.id != item.id }.count, begin = -need / 2 + CGFloat(head) * plan.unit
        let slot = min(kept,max(0,Int(((at - begin) / plan.unit).rounded(.down))))
        if carried?.slot != slot { if carried != nil { TouchFeedback.shared.play(.traitTick) } }
        carried = (item.id,slot,at); aim(); move()
        return UIDropProposal(operation:.move)
    }
    func dropInteraction(_ interaction:UIDropInteraction,sessionDidExit session:any UIDropSession) { if let item = session.localDragSession?.items.first?.localObject as? Item { lift(item) } }
    func dropInteraction(_ interaction:UIDropInteraction,performDrop session:any UIDropSession) {
        guard let carried else { return }
        self.carried = nil; order?(carried.id,carried.slot); TouchFeedback.shared.play(.settle); aim(); move()
    }
    func dropInteraction(_ interaction:UIDropInteraction,previewForDropping item:UIDragItem,withDefault preview:UITargetedDragPreview) -> UITargetedDragPreview? {
        guard let id = (item.localObject as? Item)?.id, let one = tiles.first(where:{ $0.item.id == id }) else { return preview }
        let to = one.spot.to, centre = CGPoint(x:flat ? (scroll.isScrollEnabled ? scroll.contentSize.width / 2 : bounds.midX - glass.frame.minX) + to * sign : scroll.bounds.midX,y:flat ? one.middle : (scroll.isScrollEnabled ? scroll.contentSize.height / 2 : bounds.midY - glass.frame.minY) + to)
        return preview.retargetedPreview(with:UIDragPreviewTarget(container:scroll,center:centre))
    }
}

/// A display link holds on to whoever it calls, so it calls this instead.
private final class DockClock:NSObject { weak var bar:SeamBar?; init(_ bar:SeamBar) { self.bar = bar }; @objc func tick(_ link:CADisplayLink) { if let bar { bar.tick(link) } else { link.invalidate() } } }
