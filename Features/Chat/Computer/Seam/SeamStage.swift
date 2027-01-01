import UIKit

/// What the stage of one field of windows remembers. The windows themselves belong to the field.
@MainActor final class StageCoordinator {
    var book = StageBook()
    let engine = StageEngine(), shelf = StageShelf(), dim = StageShade()
    /// The side was called back over the windows, by a finger from the edge.
    var called = false
    /// Which group is looked at, which one shows all of its windows, and which one is under a finger.
    var peek:UUID?, fan:UUID?, carried:(id:UUID,at:CGPoint)?, scroll:CGFloat = 0
    /// Groups in which something happened that nobody looked at, and windows a Dot works in.
    var asks:Set<UUID> = [], dots:[UUID:String] = [:]
    /// On a device that is folded like a book each half has a group of its own. This is the other one, and the half of the one in front.
    var pair:UUID?, half = 0
    /// What the person asked for a moment ago. Anything else that comes to the front by itself has to wait.
    var wanted:[UInt32:CFTimeInterval] = [:], until = 0.0
    /// The room with the side in it.
    var whole = CGRect.zero
    /// The windows of before are on their way back. Until they are there nobody else takes their place.
    var bringing:Bool { CACurrentMediaTime() < until }
    /// The group that was in front on each desktop.
    var last:[UUID:UUID] = [:]
    /// A Dot has the computer, so what it does may be followed. Or it works while the person has the computer, so it may not.
    var follows:(()->Bool)?, beside:(()->Bool)?
    var changed:(()->Void)?
    var dwell:DispatchWorkItem?, dwelt:UUID?
    /// A drag has opened a group. Another one now lies below the finger, which nobody meant.
    var spent = false
    /// The window that is on its way to the side with a finger.
    var pulling:UInt32 = 0
    func wants(_ id:UInt32) { wanted[id] = CACurrentMediaTime() }
    func asked(_ id:UInt32) -> Bool { wanted[id].map { CACurrentMediaTime() - $0 < 4 } ?? false }

    private static func name(_ computer:UUID) -> String { "computer.stage." + computer.uuidString }
    static func load(_ computer:UUID) -> StageBook { UserDefaults.standard.data(forKey:name(computer)).flatMap { try? JSONDecoder().decode(StageBook.self,from:$0) } ?? StageBook() }
    func save(_ computer:UUID) { if let data = try? JSONEncoder().encode(book) { UserDefaults.standard.set(data,forKey:Self.name(computer)) } }
}

/// The ground below groups that lie over windows: the windows get blurrier towards the side, without an edge or a tint anywhere.
final class StageShade:UIView {
    private let blur = SoftBlurView(edge:.leading)
    var right = false { didSet { blur.edge = right ? .trailing : .leading } }
    init() { super.init(frame:.zero); isUserInteractionEnabled = false; alpha = 0; addSubview(blur) }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() { super.layoutSubviews(); blur.frame = bounds }
}

/// The stage: one group of windows has the room, and all the others stand at the side, small but alive. They are the same views
/// throughout, so nothing is painted twice, no program is told a new size, and there is no moment in which one of them is a picture.
extension SeamField {
    var staged:Bool { stage.book.on && !solo }

    // MARK: Who belongs together

    /// What a dialog belongs to stands where its window stands.
    private func head(_ one:SeamWindow) -> SeamWindow { var up = one; for _ in 0..<6 { guard let next = windows[up.info.over] else { break }; up = next }; return up }
    func group(_ one:SeamWindow) -> StageGroup? { stage.book.group(of:head(one).name) }
    private func here(_ one:SeamWindow) -> Bool { !one.elsewhere && !one.isHidden && !away.contains(one.id) }
    /// The windows of a group that can be seen now, the lowest first.
    func members(_ id:UUID) -> [SeamWindow] { order.compactMap { windows[$0] }.filter { here($0) && group($0)?.id == id } }
    var sides:[(group:StageGroup,members:[SeamWindow])] { stage.book.groups.filter { $0.id != stage.book.current && $0.id != stage.pair }.map { ($0,members($0.id)) }.filter { !$0.1.isEmpty } }
    func title(_ one:StageGroup) -> String {
        if !one.name.isEmpty { return one.name }
        var names:[String] = []
        for window in members(one.id).reversed() where window.info.over == 0 { let name = program(window.info)?.name ?? window.words; if !names.contains(name) { names.append(name) } }
        return names.isEmpty ? one.programs.compactMap { id in session?.programs.first { $0.id == id }?.name }.joined(separator:", ") : names.count == 1 && members(one.id).count == 1 ? members(one.id)[0].words : names.prefix(3).joined(separator:", ")
    }

    // MARK: The side

    /// Which side: +1 when the room lies to the right of it.
    var inwards:CGFloat {
        let right = switch stage.book.side { case .left: false; case .right: true; case .auto: bar.side == .left || bar.side == .bottom && effectiveUserInterfaceLayoutDirection == .rightToLeft }
        return right ? -1 : 1
    }
    /// Beside the room, where there is place for both.
    var beside_:Bool {
        guard staged, !alone, !views.on, windows[front]?.spot != .full, !sides.isEmpty else { return false }
        switch stage.book.show { case .hidden: return false; case .always: return bounds.width >= 360; case .auto: return bounds.width >= 600 }
    }
    var over_:Bool { staged && stage.called && !beside_ && !alone && !views.on }
    var strip:CGRect {
        let wide = StageRack.wide(bounds), low = bar.side == .bottom ? barRoom : 0, off = (bar.side == .left && inwards > 0) || (bar.side == .right && inwards < 0) ? barRoom : 0
        return CGRect(x:inwards > 0 ? off : bounds.width - wide - off,y:0,width:wide,height:bounds.height - low)
    }
    /// What the side takes from the room.
    func narrowed(_ room:CGRect) -> CGRect {
        guard beside_ else { return room }
        let part = strip.width; return CGRect(x:inwards > 0 ? room.minX + part : room.minX,y:room.minY,width:room.width - part,height:room.height)
    }
    /// The room of one window. Only a book has two.
    func plan(of one:SeamWindow) -> SeamPlan {
        guard staged, let pair = stage.pair, halves.count == 2, let mine = group(one)?.id, mine == pair || mine == stage.book.current else { return plan }
        var part = plan; part.fold = nil; part.room = halves[mine == pair ? 1 - stage.half : stage.half].intersection(plan.room); return part
    }

    // MARK: Who stands where

    /// Tells every window whether it is in the room, and puts those above that belong there.
    func stageSort() {
        guard staged else { return }
        if let now = stage.book.current, members(now).isEmpty, !(stage.bringing && stage.book.groups.contains { $0.id == now && !$0.windows.isEmpty }) { stage.book.current = nil }
        if stage.book.current == nil { stage.book.current = windows[front].flatMap { here($0) ? group($0)?.id : nil } ?? sides.first?.group.id }
        seatPair()
        for one in windows.values where !one.elsewhere {
            let at = group(one)?.id, out = at != nil && at != stage.book.current && at != stage.pair
            if out != one.shelved { one.shelved = out; if !one.posed { one.posed = true } }
        }
        if let now = stage.book.current { stage.last[spaces.now.id] = now; stage.asks.remove(now) }
        restack()
    }
    /// In a book each half has a group. Which half the one in front has stays as it is while the device moves.
    private func seatPair() {
        guard fold != nil, plan.fold.map({ $0.height > $0.width }) ?? false || (fold.map { $0.height > $0.width } ?? false) else { stage.pair = nil; return }
        if let pair = stage.pair, pair != stage.book.current, !members(pair).isEmpty { return }
        stage.pair = nil; stage.pair = sides.first?.group.id
    }
    func restack() {
        let low = order.filter { windows[$0]?.shelved == true }, high = order.filter { windows[$0]?.shelved != true }
        if staged { order = low + high }
        for id in order { if let one = windows[id] { insertSubview(one,belowSubview:ghost) } }
        if staged {
            // Called back over the windows, the side lies above them and above what softens them.
            insertSubview(stage.dim,belowSubview:ghost)
            if over_ || stage.carried != nil { for id in low { if let one = windows[id] { insertSubview(one,belowSubview:ghost) } } } else { insertSubview(stage.dim,aboveSubview:paper) }
        }
        for pop in pops.values.sorted(by:{ $0.id < $1.id }) { insertSubview(pop,belowSubview:ghost) }
        for one in [stage.shelf,ghost,out,views,bar,arranger] as [UIView] { bringSubviewToFront(one) }
        seatDivider()
    }

    /// Gives everything its place on the stage. What is under way turns round from where it is.
    func stageSeat(_ moving:Bool,_ feel:StageEngine.Feel = .travel) {
        let shelf = stage.shelf
        shelf.frame = bounds; shelf.isHidden = !staged || views.on || alone
        guard bounds.width > 40, !views.on else { return }
        guard staged else { for one in windows.values where one.posed { home(one,moving,feel) }; stage.engine.moved = nil; return }
        let all = sides, strip = strip, inner = inwards, shown = beside_ || over_
        var rack = StageRack(strip:strip); rack.low = bounds.width < 600 && bounds.height > 560
        let unions = all.map { $0.members.map(\.goal).reduce(CGRect.null) { $0.union($1) } }, fan = all.firstIndex { $0.group.id == stage.fan }
        var laid = rack.slots(unions,fan:fan,members:all.map { $0.members.filter { $0.info.over == 0 }.count },scroll:stage.scroll)
        let most = max(0,laid.high - strip.height + 24); if stage.scroll > most || stage.scroll < 0 { stage.scroll = min(most,max(0,stage.scroll)); laid = rack.slots(unions,fan:fan,members:all.map { $0.members.filter { $0.info.over == 0 }.count },scroll:stage.scroll) }
        var cards:[StageShelf.Card] = []
        for (n,(group,members)) in all.enumerated() {
            let slot = laid.slots[n], union = unions[n], held = stage.carried?.id == group.id ? stage.carried?.at : nil, near = stage.peek == group.id || held != nil
            var middle = CGPoint(x:slot.frame.midX,y:slot.frame.midY), share = slot.share, tilt = StagePose.most * inner, frame = slot.frame
            if !shown, held == nil { middle.x -= (strip.width + 60) * inner }
            if near, fan != n { share *= held != nil ? 1.5 : 1.12; tilt *= held != nil ? 0 : 0.3 }
            if let held { middle = held }
            var parts:[StageShelf.Part] = []
            if fan == n {
                // Every window of its own, one below another.
                let own = Array(members.filter { $0.info.over == 0 }.reversed()), each = (slot.frame.height + 14) / CGFloat(max(1,own.count)) - 14
                for (k,one) in own.enumerated() {
                    let small = min(slot.frame.width / max(1,one.goal.width),each / max(1,one.goal.height)), at = CGPoint(x:middle.x,y:slot.frame.minY + (each + 14) * CGFloat(k) + each / 2)
                    put(one,StagePose(x:at.x,y:at.y,share:small),moving,.light)
                    parts.append(.init(id:one.id,frame:CGRect(x:at.x - one.goal.width * small / 2,y:at.y - one.goal.height * small / 2,width:one.goal.width * small,height:one.goal.height * small),name:one.words))
                }
                for child in members where child.info.over != 0 { put(child,StagePose(x:middle.x,y:middle.y,share:0.05,alpha:0),moving,.light) }
                seat(group.id,StagePose(x:middle.x,y:middle.y),slot.frame.size,from:slot.frame,moving,.light)
            } else {
                for (k,one) in members.reversed().enumerated() {
                    put(one,StagePose(x:middle.x + (one.goal.midX - union.midX) * share,y:middle.y + (one.goal.midY - union.midY) * share,share:share,tilt:tilt,pivot:(union.midX - one.goal.midX) * share,depth:CGFloat(k) * 24),moving,held != nil ? .hand : near ? .light : feel)
                }
                seat(group.id,StagePose(x:middle.x,y:middle.y,share:share),union.size,from:union,moving,held != nil ? .hand : near ? .light : feel)
                frame = CGRect(x:middle.x - union.width * share / 2,y:middle.y - union.height * share / 2,width:union.width * share,height:union.height * share)
            }
            var icons:[UIImage] = []; for one in members.reversed() where one.info.over == 0 { if let image = icon(one.id), !icons.contains(where:{ $0 === image }) { icons.append(image) } }
            cards.append(.init(id:group.id,name:title(group),icons:icons,count:members.filter { $0.info.over == 0 }.count,asks:stage.asks.contains(group.id),works:stage.dots[group.id] != nil,frame:frame,parts:parts))
        }
        for one in windows.values where one.posed && !one.shelved && !one.elsewhere && one.id != stage.pulling { home(one,moving,feel) }
        shelf.inner = inner; shelf.over = over_; shelf.isUserInteractionEnabled = shown; shelf.accessibilityElementsHidden = !shown
        shelf.fill(cards,strip,rolls:most > 0)
        stage.dim.right = inner < 0; stage.dim.frame = CGRect(x:inner > 0 ? 0 : bounds.width - strip.width * 1.7,y:paper.frame.minY,width:strip.width * 1.7,height:paper.frame.height)
        if inner > 0 { stage.dim.frame.origin.x = paper.frame.minX; stage.dim.frame.size.width -= paper.frame.minX } else { stage.dim.frame.size.width = paper.frame.maxX - stage.dim.frame.minX }
        let fade:CGFloat = over_ ? 1 : 0; if stage.dim.alpha != fade { UIView.animate(withDuration:still ? 0 : 0.26,delay:0,options:[.beginFromCurrentState,.allowUserInteraction]) { self.stage.dim.alpha = fade } }
        // What is small is painted less often. Nobody sees the difference, and the chip has less to do.
        for one in windows.values { one.surface.pace = one.shelved ? (stage.peek == group(one)?.id && stage.peek != nil ? 0.1 : 0.25) : 0 }
        stage.changed?()
    }
    /// Where a window is right now, whatever moves it.
    private func present(_ one:SeamWindow) -> StagePose {
        let shown = one.layer.presentation() ?? one.layer, turn = shown.transform
        return StagePose(x:shown.position.x,y:shown.position.y,share:max(0.02,hypot(turn.m11,turn.m12)))
    }
    private func put(_ one:SeamWindow,_ pose:StagePose,_ moving:Bool,_ feel:StageEngine.Feel) {
        let first = stage.engine.pose("\(one.id)") == nil, from = first ? present(one) : pose
        if first { one.layer.removeAllAnimations() }
        one.posed = true
        stage.engine.go("\(one.id)",from:from,to:pose,feel,still:!moving || still || first && !one.alive,apply:{ [weak one] pose in one?.stand(pose) })
    }
    private func home(_ one:SeamWindow,_ moving:Bool,_ feel:StageEngine.Feel) {
        let id = "\(one.id)", first = stage.engine.pose(id) == nil, from = first ? present(one) : StagePose(x:0,y:0)
        if first { one.layer.removeAllAnimations() }
        stage.engine.go(id,from:from,to:StagePose(x:one.goal.midX,y:one.goal.midY),feel,still:!moving || still,apply:{ [weak one] pose in one?.stand(pose) }) { [weak self,weak one] in
            guard let self, let one, !one.shelved else { return }
            stage.engine.drop(id); one.rest(); for pop in pops.values { seat(pop) }
        }
    }
    private func seat(_ id:UUID,_ pose:StagePose,_ size:CGSize,from:CGRect,_ moving:Bool,_ feel:StageEngine.Feel) {
        let key = id.uuidString, from = StagePose(x:from.midX,y:from.midY,share:1,alpha:0)
        stage.engine.go(key,from:from,to:pose,feel,still:!moving || still,apply:{ [weak self] pose in self?.stage.shelf.seat(id,pose,size) })
    }
    /// Somebody else moves the windows for a while, or the stage is over.
    func stageLetGo() { stage.engine.clear() }

    // MARK: What a person does

    func stageTurn(_ on:Bool) {
        guard on != stage.book.on, !solo else { return }
        TouchFeedback.shared.play(on ? .expand : .retract)
        if on {
            for one in windows.values where one.info.over == 0 && stage.book.group(of:one.name) == nil { _ = stage.book.came(one.name,program(one.info)?.id ?? key(one.info),space:nil,into:nil,beside:false) }
            stage.book.on = true; stage.book.current = windows[front].flatMap { group($0)?.id }
            stage.book.groups.forEach { fill($0.id) }
        } else {
            stage.book.on = false; stage.called = false; stage.pair = nil; stage.fan = nil; stage.peek = nil
            for one in windows.values where one.shelved { one.shelved = false }
            stage.shelf.fill([],.zero,rolls:false); stage.dim.alpha = 0
        }
        stageAgain(true); remember()
    }
    /// After anything about the groups has changed.
    func stageAgain(_ moving:Bool,_ feel:StageEngine.Feel = .travel) { stageSort(); again_(moving,feel); next() }
    private func again_(_ moving:Bool,_ feel:StageEngine.Feel) { seating = feel; arrange(moving); seating = .travel }
    func reveal(_ on:Bool) {
        guard staged, stage.called != on, !on || !sides.isEmpty else { return }
        stage.called = on; stage.fan = nil; TouchFeedback.shared.play(on ? .expand : .retract); restack(); stageSeat(true,.light); see()
        if on { UIAccessibility.post(notification:.layoutChanged,argument:stage.shelf) }
    }
    /// One group takes the room, the other goes to the side from exactly where it is.
    func stageGo(_ id:UUID,front wanted:UInt32? = nil) {
        guard staged, stage.book.groups.contains(where:{ $0.id == id }) else { return }
        let list = members(id); guard !list.isEmpty else { return }
        if id == stage.pair { stage.pair = stage.book.current; stage.half = 1 - stage.half; stage.book.current = id } else { stage.book.select(id) }
        if stage.called || stage.fan != nil { stage.called = false; stage.fan = nil }; stage.peek = nil; stage.asks.remove(id)
        TouchFeedback.shared.play(.tab)
        // On the computer they lie above the others in the same order, or a press would reach a window that is not there.
        let top = wanted ?? list.last(where:{ $0.info.over == 0 })?.id ?? list[list.count - 1].id
        for one in list where one.id != top { stage.wants(one.id); screen?.act("show",one.id) }
        stage.wants(top); screen?.act("show",top); front = top
        order.removeAll { $0 == top }; order.append(top); let above = order.filter { windows[$0]?.info.over == top }; order.removeAll { above.contains($0) }; order += above
        stageSort(); if let group = stage.book.groups.first(where:{ $0.id == id }) { stageLay(group,false) }
        arrange(true); dress(); fillBar(); see(); changed?(); remember()
    }
    func stageStep(_ by:Int) {
        guard staged else { return }
        // Going round follows the order in which they stood when it began.
        var id = stage.book.after(by,nil)
        for _ in stage.book.groups { guard let now = id, members(now).isEmpty || now == stage.book.current else { break }; var look = stage.book; look.current = now; id = look.after(by,nil) }
        if let id, id != stage.book.current { stageGo(id) }
    }
    func stage(_ deed:StageShelf.Deed) {
        switch deed {
        case .pick(let id): stageGo(id)
        case .whole(let id): stageGo(id); if let one = windows[front], !one.info.fixed, group(one)?.id == id { set(one,.large) }
        case .window(let id): if let one = windows[id], let at = group(one)?.id { stageGo(at,front:id) }
        case .leave: reveal(false)
        case .hover(let id): stage.peek = id; stageSeat(true,.light)
        case .scroll(let by): stage.scroll -= by; stageSeat(true,.hand)
        case .shift(let id,let to): shift(id,to); stageSeat(true,.light); remember()
        case .carry(let id,let at): if stage.carried == nil { stage.fan = nil }; let first = stage.carried == nil; stage.carried = (id,at); if first { restack() }; stageSeat(true,.hand)
        case .back: guard stage.carried != nil else { return }; stage.carried = nil; restack(); stageSeat(true,.light)
        case .join(let id,let at): stage.carried = nil; join(id,at)
        }
    }
    private func shift(_ id:UUID,_ to:Int) {
        let row = sides.map(\.group.id); guard row.indices.contains(to) else { return }
        let others = stage.book.groups.filter { $0.id != stage.book.current }.map(\.id)
        stage.book.move(id,to:others.firstIndex(of:row[to]) ?? to,space:nil)
    }
    /// All windows of a group come to those in the room. They keep their size and lie where they were let go.
    func join(_ id:UUID,_ at:CGPoint) {
        guard let now = stage.book.current, now != id else { stageGo(id); return }
        let more = members(id).filter { $0.info.over == 0 }
        var taken = members(now).map(\.goal); let union = more.map(\.goal).reduce(CGRect.null) { $0.union($1) }
        stage.book.merge(id,now)
        for one in more where !own(one.info) {
            var to = one.goal; if one.spot == .large || one.spot == .full || one.spot.tiled { to = free(one) }
            if at != .zero { to.origin = CGPoint(x:at.x - to.width / 2 + (one.goal.midX - union.midX) * 0.3,y:at.y - to.height / 2 + (one.goal.midY - union.midY) * 0.3) }
            if one.spot == .large { screen?.act("large",one.id,["on":.flag(false)]) }
            to = plan.clear(plan.inside(to),taken); one.spot = .free(to); taken.append(to)
        }
        TouchFeedback.shared.play(.settle); stage.called = false
        if let group = stage.book.groups.first(where:{ $0.id == now }), group.layout != .free { stage.book.arrange(now,StageLayout.suited(tiles_(now).count,plan)) }
        if let top = more.last { stage.wants(top.id); screen?.act("show",top.id); front = top.id; order.removeAll { $0 == top.id }; order.append(top.id) }
        // Nobody said where, so they get places in which none covers another.
        if at == .zero, stage.book.groups.first(where:{ $0.id == now })?.layout == .free { stage.book.arrange(now,StageLayout.suited(tiles_(now).count,plan)) }
        stageSort(); if let group = stage.book.groups.first(where:{ $0.id == now }) { stageLay(group,false) }
        arrange(true); dress(); fillBar(); see(); remember()
    }
    /// A window leaves its group and stands at the side by itself, or goes into another one there.
    func part(_ one:SeamWindow,into id:UUID?) {
        let mine = group(one)?.id, alone = mine.map { members($0).filter { $0.info.over == 0 }.count == 1 } ?? true
        if let id { stage.book.join(one.name,id) } else if !alone { _ = stage.book.split(one.name) } else if mine == stage.book.current, let other = sides.first { stageGo(other.group.id); return }
        TouchFeedback.shared.play(.settle); if front == one.id { front = 0 }
        if let mine { alone_(mine) }
        if let mine, let group = stage.book.groups.first(where:{ $0.id == mine }), group.layout != .free, tiles_(mine).count > 1 { if (group.layout.most ?? 9) != tiles_(mine).count, group.layout.most != nil { stage.book.arrange(mine,StageLayout.suited(tiles_(mine).count,plan)) } }
        stageSort(); if let mine, let group = stage.book.groups.first(where:{ $0.id == mine }) { stageLay(group,true) }
        arrange(true); next(); see(); remember()
    }

    // MARK: How the windows of a group lie

    /// The last one of a group no longer has to share.
    func alone_(_ id:UUID) {
        let list = tiles_(id); guard list.count == 1, let group = stage.book.groups.first(where:{ $0.id == id }), group.layout != .free, let one = list.first else { return }
        stage.book.arrange(id,.free); one.spot = .free(StageLayout.centre.frames([least(one)],plan(of:one)).first ?? one.goal); lay(one,true)
    }

    /// On a narrow screen a window that is alone in its group gets the whole room. Nothing lies beside it that could be seen.
    func fill(_ id:UUID) {
        let list = tiles_(id); guard bounds.width < 500, list.count == 1, let one = list.first, one.spot.free || one.spot.tiled else { return }
        one.spot = .large
    }

    func tiles_(_ id:UUID) -> [SeamWindow] { members(id).reversed().filter { !own($0.info) } }
    func least(_ one:SeamWindow) -> CGSize { let own = plan.roomy(one.info.least,each:each(one)), wants = one.mount?.wants ?? .zero; return CGSize(width:max(200,own.width,min(plan.room.width,wants.width)),height:max(160,own.height,min(plan.room.height,wants.height))) }
    /// Puts the windows of a group where its layout wants them. A free one leaves them alone.
    func stageLay(_ group:StageGroup,_ moving:Bool) {
        guard group.layout != .free, plan.room.width > 1 else { return }
        // Its own order keeps every window in its place, whichever is in front.
        let list = group.windows.compactMap { name in windows.values.first { $0.name == name && here($0) && !own($0.info) } }; guard let first = list.first else { return }
        let frames = group.layout.frames(list.map(least),plan(of:first),group.shares,custom:group.custom)
        for (one,frame) in zip(list,frames) {
            if one.spot == .large { screen?.act("large",one.id,["on":.flag(false)]) }
            if one.spot == .full { continue }
            one.spot = .free(frame); lay(one,moving)
        }
    }
    /// The person chose a layout. The window it was chosen for gets the first place.
    func arrange(_ layout:StageLayout,_ first:SeamWindow) {
        let list = [first] + tiles.filter { $0 !== first }
        TouchFeedback.shared.play(.traitSnap); glide.stop()
        for one in list { if case .free(let frame) = one.spot { one.before = frame }; if one.info.full { screen?.act("full",one.id,["on":.flag(false)]) }; if one.spot == .full { one.spot = .large } }
        if staged, let at = stage.book.groups.firstIndex(where:{ $0.id == group(first)?.id }) {
            let id = stage.book.groups[at].id; stage.book.arrange(id,layout)
            let names = list.map(\.name); stage.book.groups[at].windows = names + stage.book.groups[at].windows.filter { !names.contains($0) }
            stageLay(stage.book.groups[at],true)
        } else {
            for (one,frame) in zip(list,layout.frames(list.map(least),plan(of:first))).reversed() { if one.spot == .large { screen?.act("large",one.id,["on":.flag(false)]) }; one.spot = .free(frame); lay(one,true) }
        }
        show(first.id); dress(); see(); remember()
    }
    /// Keeps the places the windows have now as a layout of this group.
    func keepLayout(_ id:UUID) {
        guard let at = stage.book.groups.firstIndex(where:{ $0.id == id }) else { return }
        let list = stage.book.groups[at].windows.compactMap { name in windows.values.first { $0.name == name && here($0) && !own($0.info) } }; guard let first = list.first else { return }
        stage.book.groups[at].custom = StageLink.units(list.map(\.goal),plan(of:first).room); stage.book.groups[at].layout = .custom; stage.book.groups[at].kept = true
        TouchFeedback.shared.play(.success); remember()
    }
}
