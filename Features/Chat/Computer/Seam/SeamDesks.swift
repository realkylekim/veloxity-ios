import UIKit

/// The desktops, all windows at once, the menu of a window, and what is remembered of it all.
extension SeamField {
    func hook() {
        bar.all_ = { [weak self] in guard let self else { return }; overview(!views.on) }
        bar.called = { [weak self] on in self?.call(on) }
        bar.order = { [weak self] id,at in
            guard let self, let session else { return }
            bar.shelf.move(id,to:at,session.programs); bar.shelf.save(session.id); fillBar()
        }
        views.width = { [weak self] id in self?.windows[id]?.goal.width ?? 1 }
        views.act = { [weak self] deed in self?.view(deed) }
    }

    // MARK: The dock over a full window

    private func call(_ on:Bool) {
        guard windows[front]?.spot == .full || calling else { return }
        calling = on
        guard on else { return }
        // Nobody took anything from it for a while, so it goes again.
        DispatchQueue.main.asyncAfter(deadline:.now() + 5) { [weak self] in self?.calling = false }
    }

    // MARK: The menu of a window

    private static func part(_ spot:SeamPlan.Spot) -> CGRect {
        switch spot {
        case .left: CGRect(x:0,y:0,width:0.5,height:1); case .right: CGRect(x:0.5,y:0,width:0.5,height:1); case .top: CGRect(x:0,y:0,width:1,height:0.5); case .bottom: CGRect(x:0,y:0.5,width:1,height:0.5)
        case .topLeft: CGRect(x:0,y:0,width:0.5,height:0.5); case .topRight: CGRect(x:0.5,y:0,width:0.5,height:0.5); case .bottomLeft: CGRect(x:0,y:0.5,width:0.5,height:0.5); case .bottomRight: CGRect(x:0.5,y:0.5,width:0.5,height:0.5)
        default: CGRect(x:0,y:0,width:1,height:1)
        }
    }
    static let names:[StageLayout:String] = [.free:"Freely",.side:"Beside each other",.stack:"One above the other",.thirds:"Three columns",.quarters:"Four quarters",.main:"One large, the others small",.centre:"In the middle",.cascade:"One behind the other",.custom:"Your own"]
    func offer(_ one:SeamWindow,_ from:CGRect,_ loose:Bool) -> SeamArrange? {
        guard !own(one.info) else { return nil }
        if !loose { show(one.id) }
        arranger.open(content(one),from:from,loose:loose)
        return arranger
    }
    private func content(_ one:SeamWindow) -> SeamArrange.Content {
        func say(_ key:String) -> String { ComputerAgent.say(key) }
        func place(_ title:String,_ spot:SeamPlan.Spot) -> SeamArrange.Place { .init(title:say(title),parts:[Self.part(spot)],on:one.spot == spot) { [weak self,weak one] in if let one { self?.act(one,.spot(spot)) } } }
        let halves = plan.stacks ? [place("Upper half",.top),place("Lower half",.bottom)] : [place("Left half",.left),place("Right half",.right),place("Upper half",.top),place("Lower half",.bottom)]
        let many = tiles.count
        let mine = plan(of:one), now = staged ? group(one) : nil, others = [one] + tiles.filter { $0 !== one }
        // Small pictures of what would really come out, for as many windows as there are.
        var groups = [SeamArrange.Place(title:say("Fill the room"),parts:[Self.part(.large)],on:one.spot == .large) { [weak self,weak one] in if let one { self?.set(one,.large) } }]
        groups += (many == 0 ? [] : StageLayout.choices(many,mine)).filter { $0 != .free }.map { kind in
            // One behind the other would all look the same in a picture this small.
            let steps = [0.36,0.18,0].map { CGRect(x:$0,y:$0,width:0.64,height:0.64) }
            let frames = kind == .cascade ? Array(steps.prefix(max(2,min(3,many)))) : StageLink.units(kind.frames(others.map(least),mine),mine.room)
            return .init(title:say(Self.names[kind] ?? ""),parts:frames,on:now?.layout == kind && many > 1) { [weak self,weak one] in if let one { self?.arrange(kind,one) } }
        }
        var all = SeamArrange.Content()
        all.rows = [(say("Move and resize"),halves),(say("Fill and arrange"),groups)]
        all.looks = looks(one); all.percent = percent(one); all.natural = one.scale.percent == nil
        all.scale = { [weak self,weak one] next in guard let self, let one else { return }; rescale(one,next); arranger.open(content(one),from:arranger.source,loose:false) }
        all.lines = [.init(title:say("Full screen"),icon:"window.grow",on:one.spot == .full) { [weak self,weak one] in if let one { self?.act(one,.spot(.full)) } },
                     .init(title:say("Float freely"),icon:"window.shrink",on:one.spot.free) { [weak self,weak one] in if let one { self?.act(one,.float) } }]
        if !solo { all.lines.append(.init(title:say("Stage Manager"),icon:"stage",on:staged) { [weak self] in guard let self else { return }; stageTurn(!staged) }) }
        if staged, let now, tiles_(now.id).count > 1 { all.lines.append(.init(title:say("Into a workspace of its own"),icon:"arrow.up.right",on:false) { [weak self,weak one] in if let one { self?.part(one,into:nil) } }) }
        if tiles.count > 1 { all.lines.append(.init(title:say("Tidy up the windows"),icon:"square.grid.2x2",on:false) { [weak self] in self?.tidy() }) }
        if let shell, ProgramKnowledge.role(one.info.program) == .terminal { all.lines.append(.init(title:say("New terminal in this app"),icon:"terminal",on:false) { shell() }) }
        if let detach, one.info.over == 0 { all.lines.append(.init(title:say("Open in its own window"),icon:"macwindow",on:false) { [weak one] in if let one { detach(one) } }) }
        return all
    }
    /// Windows that can be laid beside each other, the last used first.
    var tiles:[SeamWindow] { order.reversed().compactMap { windows[$0] }.filter { !$0.absent && !own($0.info) } }
    func lay(_ group:SeamPlan.Group,_ first:SeamWindow) {
        let spots = plan.places(group), all = [first] + tiles.filter { $0 !== first }
        TouchFeedback.shared.play(.traitSnap)
        if group == .one { set(first,.large); return }
        for (one,spot) in zip(all,spots).reversed() { if case .free(let frame) = one.spot { one.before = frame }; if one.spot == .large { screen?.act("large",one.id,["on":.flag(false)]) }; one.spot = spot; lay(one,true) }
        show(first.id); dress(); see(); remember()
    }

    // MARK: Desktops

    func everywhere(_ id:String,_ on:Bool) {
        if on { spaces.everywhere.insert(id) } else { spaces.everywhere.remove(id) }
        for one in windows.values where (program(one.info)?.id ?? key(one.info)) == id { one.space = on ? nil : spaces.now.id }
        sort(0)
    }
    func go(_ at:Int) {
        guard spaces.all.indices.contains(at), at != spaces.current else { return }
        let way:CGFloat = at > spaces.current ? 1 : -1
        spaces.current = at; TouchFeedback.shared.play(.tab)
        UIView.transition(with:paper,duration:still ? 0 : 0.3,options:.transitionCrossDissolve) { self.paper.tone = self.spaces.now.paper }
        sort(way)
    }
    /// Shows the windows of this desktop and lets those of the others rest. Nothing is closed and no program notices.
    private func sort(_ way:CGFloat) {
        if staged { stageLetGo(); stage.pair = nil; stage.called = false; for one in windows.values { if one.shelved, one.elsewhere == false { one.isHidden = one.space != nil && one.space != spaces.now.id }; one.shelved = false; if one.posed { one.rest() } }; stage.book.current = stage.last[spaces.now.id] }
        let now = spaces.now.id, far = bounds.width * way * (effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1)
        for one in windows.values where !away.contains(one.id) {
            let here = one.space == nil || one.space == now
            guard here == one.elsewhere else { continue }
            one.elsewhere = !here
            if here {
                one.isHidden = false; one.accessibilityElementsHidden = false; one.surface.rests = false; one.alpha = 1; lay(one,false)
                if far != 0, !still, !views.on { one.transform = CGAffineTransform(translationX:far,y:0) }
            } else if far == 0 || still || views.on { one.isHidden = true; one.surface.rests = true }
        }
        let leaving = windows.values.filter { $0.elsewhere && !$0.isHidden }
        UIView.animate(withDuration:still ? 0 : 0.42,delay:0,usingSpringWithDamping:0.94,initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState]) {
            for one in self.windows.values { if one.elsewhere { one.transform = CGAffineTransform(translationX:-far,y:0) } else if !self.views.on, !one.posed { one.transform = .identity } }
        } completion:{ _ in for one in leaving where one.elsewhere { one.isHidden = true; one.surface.rests = true; one.transform = .identity } }
        order.sort { a,b in (windows[a]?.elsewhere == true ? 0 : 1) < (windows[b]?.elsewhere == true ? 0 : 1) }
        front = 0; if staged { stageAgain(false) }; next(); see(); remember()
        if views.on { seatViews(true) }
    }
    func move(_ one:SeamWindow,to at:Int) {
        guard spaces.all.indices.contains(at) else { return }
        one.space = spaces.all[at].id
        for child in windows.values where child.info.over == one.id { child.space = one.space }
        TouchFeedback.shared.play(.settle); sort(0)
    }

    // MARK: What is remembered

    /// Kept a moment later, so that a window that is pulled around does not write all the time.
    func remember() {
        keeping?.cancel()
        let one = DispatchWorkItem { [weak self] in self?.keep() }
        keeping = one; DispatchQueue.main.asyncAfter(deadline:.now() + 0.5,execute:one)
    }
    private func keep() {
        // While the computer shuts down its windows close one by one. That is not what was on it.
        guard !solo, let session, session.state == .on, let screen, !screen.isOver, plan.room.width > 1 else { return }
        let room = SeamSpaces.room(plan)
        for one in windows.values where !own(one.info) && one.info.over == 0 {
            if !one.elsewhere { spaces.places[room,default:[:]][one.name] = SeamPlace(one.spot,plan.room) }
            spaces.homes[one.name] = one.space
        }
        spaces.open = order.compactMap { windows[$0] }.filter { $0.info.over == 0 }.compactMap { program($0.info)?.id }
        spaces.save(session.id); stage.save(session.id)
        session.restored = true
    }
    /// A computer that starts anew gets the programs back that were open. They begin as they would by hand: nothing a program
    /// did before is done again, and what was not saved in it is not there.
    func again() {
        guard !solo, let session, session.link is LinuxLink, !session.restored, windows.isEmpty else { return }
        session.restored = true
        let wanted = spaces.open.filter { id in session.programs.contains { $0.id == id } }
        guard !wanted.isEmpty else { return }
        stageBack(after:14 + Double(min(8,wanted.count)) * 1.5)
        Task { [weak self] in for id in wanted.prefix(8) { guard self?.screen != nil else { return }; try? await session.start(id); try? await Task.sleep(for:.milliseconds(500)) } }
    }

    // MARK: All windows at once

    func overview(_ on:Bool) {
        guard on != views.on, !on || windows.values.contains(where:{ !$0.elsewhere }) || spaces.all.count > 1 else { return }
        arranger.close(); views.on = on; if staged { stageLetGo(); stage.called = false; stage.dim.alpha = 0; stage.shelf.isHidden = on }; TouchFeedback.shared.play(on ? .expand : .retract)
        // The same windows are only moved. Their pictures are the ones that are there already.
        dress(); see(); bringSubviewToFront(views); bringSubviewToFront(bar)
        if on { views.frame = bounds; views.isHidden = false; views.begin() } else { views.end() }
        UIView.animate(withDuration:still ? 0.01 : 0.44,delay:0,usingSpringWithDamping:0.88,initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState]) {
            self.views.alpha = on ? 1 : 0; self.paper.alpha = on ? 0.55 : 1
            if on { self.seatViews(false) } else { for one in self.windows.values where !one.elsewhere && !one.shelved { one.posed = false; one.transform = .identity; one.center = CGPoint(x:one.goal.midX,y:one.goal.midY); one.alpha = one.alive ? 1 : one.alpha } }
        } completion:{ _ in if !self.views.on { self.views.isHidden = true } }
        if !on { dress(); if staged { arrange(true); restack() } }
    }
    func seatViews(_ moving:Bool) {
        views.frame = bounds
        let words = views.words, shown = order.compactMap { windows[$0] }.filter { !$0.isHidden && !away.contains($0.id) && !$0.elsewhere && $0.info.over == 0 }
        let fits = shown.filter { words.isEmpty || $0.info.title.localizedStandardContains(words) || (program($0.info)?.name ?? $0.info.program).localizedStandardContains(words) }
        let wide = staged ? stage.whole : plan.room, room = CGRect(x:wide.minX,y:views.top,width:wide.width,height:max(60,plan.room.maxY - views.top))
        // On a device that is folded each half shows its own windows.
        var slots:[UInt32:CGRect] = [:]
        let parts = halves.count == 2 ? halves.map { $0.intersection(room) } : [room]
        for (at,part) in parts.enumerated() {
            let mine = fits.filter { one in parts.count == 1 || (parts.firstIndex { $0.contains(CGPoint(x:one.goal.midX,y:one.goal.midY)) } ?? 0) == at }
            for (one,slot) in zip(mine,SeamPlan.spread(mine.map(\.goal),in:part)) { slots[one.id] = slot }
        }
        let run = {
            for one in shown {
                guard let slot = slots[one.id] else { one.alpha = 0; continue }
                let share = slot.width / max(1,one.goal.width)
                one.alpha = 1; one.center = CGPoint(x:slot.midX,y:slot.midY); one.transform = CGAffineTransform(scaleX:share,y:share)
                for child in self.windows.values where child.info.over == one.id && !child.isHidden { child.transform = CGAffineTransform(scaleX:share,y:share); child.center = CGPoint(x:slot.midX + (child.goal.midX - one.goal.midX) * share,y:slot.midY + (child.goal.midY - one.goal.midY) * share) }
            }
        }
        moving && !still ? UIView.animate(withDuration:0.34,delay:0,usingSpringWithDamping:0.9,initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState],animations:run) : run()
        views.fill(fits.map { one in .init(id:one.id,title:one.words,image:one.picture,slot:slots[one.id] ?? .zero,front:one.id == front) },spaces,sketches())
    }
    /// Which windows lie where on each desktop, for its small picture.
    private func sketches() -> [[(CGRect,UIImage?)]] {
        spaces.all.map { space in
            windows.values.filter { ($0.space == nil || $0.space == space.id) && $0.info.over == 0 && !away.contains($0.id) }.sorted { $0.id < $1.id }.map { one in
                let frame = one.goal, whole = plan.whole
                return (CGRect(x:frame.minX / whole.width,y:frame.minY / whole.height,width:frame.width / whole.width,height:frame.height / whole.height),one.picture)
            }
        }
    }
    private func view(_ deed:SeamViews.Deed) {
        switch deed {
        case .pick(let id): overview(false); if let id { show(id) }
        case .close(let id): screen?.act("close",id)
        case .move(let id,let at): if let one = windows[id] { move(one,to:at) }
        case .hold(let id,let at,let share): if let one = windows[id] { bringSubviewToFront(one); bringSubviewToFront(views); one.center = at; one.transform = CGAffineTransform(scaleX:share,y:share) }
        case .rest: seatViews(true)
        case .search: seatViews(true)
        case .go(let at): if at == spaces.current { overview(false) } else { go(at) }
        case .add: _ = spaces.add(); remember(); seatViews(true); go(spaces.all.count - 1)
        case .copy(let at): spaces.copy(at); remember(); seatViews(true)
        case .shift(let from,let to): spaces.move(from,to); remember(); seatViews(true)
        case .name(let at,let text): spaces.all[at].name = String(text.trimmingCharacters(in:.whitespacesAndNewlines).prefix(40)); remember(); seatViews(true)
        case .paint(let at): spaces.all[at].paper = (spaces.all[at].paper + 1) % SeamPaper.count; paper.tone = spaces.now.paper; remember(); seatViews(true)
        case .drop(let at):
            guard spaces.all.indices.contains(at) else { return }
            let gone = spaces.all[at].id
            guard let to = spaces.remove(at) else { return }
            for one in windows.values where one.space == gone { one.space = to }
            paper.tone = spaces.now.paper; sort(0)
        }
    }
}

extension SeamPicture {
    /// A still picture of it, made small.
    func image(most:CGFloat) -> UIImage? {
        let whole = read { from in CGDataProvider(data:Data(bytes:from,count:stride * height) as CFData) }.flatMap { CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:stride,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),provider:$0,decode:nil,shouldInterpolate:true,intent:.defaultIntent) }
        guard let whole else { return nil }
        let share = min(1,most / CGFloat(max(width,height))), size = CGSize(width:CGFloat(width) * share,height:CGFloat(height) * share)
        return UIGraphicsImageRenderer(size:size).image { _ in UIImage(cgImage:whole).draw(in:CGRect(origin:.zero,size:size)) }
    }
}
extension SeamShelf {
    /// `at` counts among the others. What was only open gets a place by this.
    mutating func move(_ id:String,to at:Int,_ all:[SeamProgram]) {
        var now = pinned ?? row(all).map(\.id)
        now.removeAll { $0 == id }; now.insert(id,at:min(max(0,at),now.count)); pinned = now
    }
}
