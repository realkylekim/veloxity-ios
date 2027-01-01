import UIKit

/// New windows, hands on them, and the menu of a group.
extension SeamField {

    // MARK: A window comes or goes

    /// Finds the group of a new window. False when it opened by itself somewhere else, so that it must not take the room.
    func stageCame(_ one:SeamWindow,_ program:String) -> Bool {
        guard staged else { return true }
        let old = stage.book.current, asked = bar.waiting == program, again = stage.bringing
        // Another window of the program in front belongs beside it, and so does whatever that program opened.
        let same = windows[front].map { $0 !== one && (self.program($0.info)?.id ?? key($0.info)) == program } ?? false
        let before = again ? stage.book.group(of:one.name)?.windows : nil
        let id = stage.book.came(one.name,program,space:nil,into:nil,beside:same && !asked)
        if let before { stage.book.again(one.name,like:before) }
        // The last one is back: from now on everything is as always.
        if again { let here = Set(windows.values.map(\.name)).union([one.name]); if stage.book.groups.allSatisfy({ $0.windows.allSatisfy(here.contains) }) { stageBack(after:1.2) } }
        if id == old || old == nil { return true }
        // What comes back after a start goes to its old place without taking the room from the one that had it.
        let follows = asked || !again && stage.beside?() != true
        if !again { DispatchQueue.main.async { [weak self, weak one] in guard let self, let one, staged, windows[one.id] === one, let at = group(one)?.id, tiles_(at).count == 1 else { return }; fill(at); lay(one,true) } }
        if follows { stage.called = false } else { stage.book.current = old }
        return follows
    }
    func stageLost(_ one:SeamWindow,_ group:UUID?) {
        // While a computer shuts down its windows close one by one. That is not what was on it.
        guard let session, session.state == .on, screen?.isOver == false else { return }
        stage.book.left(one.name)
        guard staged else { return }
        if let group, let left = stage.book.groups.first(where:{ $0.id == group }), let most = left.layout.most, tiles_(group).count < most, tiles_(group).count > 1 { stage.book.arrange(group,StageLayout.suited(tiles_(group).count,plan)) }
        if let group { alone_(group) }
        front = windows[front] == nil ? 0 : front; stageAgain(true)
        if front == 0, let next = sides.first { stageGo(next.group.id) }
    }
    /// The windows of before are back, or will not come any more. What the groups remember now is what is there.
    func stageBack(after seconds:Double) {
        stage.until = CACurrentMediaTime() + seconds; let id = session?.id, until = stage.until
        DispatchQueue.main.asyncAfter(deadline:.now() + seconds + 0.1) { [weak self] in
            guard let self, session?.id == id, stage.until == until, let session, session.state == .on, screen?.isOver == false else { return }
            let current = stage.book.current
            stage.book.mend(open:windows.values.filter { $0.info.over == 0 }.sorted { $0.id < $1.id }.map { ($0.name,self.program($0.info)?.id ?? self.key($0.info),nil) })
            if let current, stage.book.groups.contains(where:{ $0.id == current }), !members(current).isEmpty { stage.book.current = current }
            // In a pile the first one is the one in front.
            for group in stage.book.groups where group.layout == .cascade { let ids = group.windows.reversed().compactMap { name in self.windows.values.first { $0.name == name }?.id }; order = order.filter { !ids.contains($0) } + ids; if group.id == stage.book.current, let top = ids.last, front != 0, front != top { show(top) } }
            if staged { stageAgain(true); if front == 0, let next = sides.first { stageGo(next.group.id) } }
        }
    }
    /// The person moved a window by hand, so the layout no longer holds for its group.
    func loosen(_ one:SeamWindow) {
        guard staged, let mine = group(one), mine.layout != .free, !own(one.info) else { return }
        stage.book.arrange(mine.id,.free)
    }

    // MARK: A window on its way to the side

    private func sideways(_ at:CGPoint) -> Bool { (beside_ || over_) && (inwards > 0 ? at.x < strip.maxX - 26 : at.x > strip.minX + 26) }
    /// True while the window is over the side.
    func stagePull(_ one:SeamWindow,_ finger:CGPoint) -> Bool {
        guard staged, !own(one.info) else { return false }
        let edge = inwards > 0 ? finger.x < 22 : finger.x > bounds.width - 22
        // Held at the edge for a moment, the side comes out.
        if edge, !beside_, !over_ { rest(at:nil,edge:true) } else if !sideways(finger) { stay() }
        guard sideways(finger) else {
            if stage.pulling == one.id { stage.pulling = 0; stage.peek = nil; TouchFeedback.shared.play(.traitTick); stage.engine.go("\(one.id)",from:StagePose(x:finger.x,y:finger.y),to:StagePose(x:one.goal.midX,y:one.goal.midY),.light,apply:{ [weak one] in one?.stand($0) }) { [weak self,weak one] in if let one, !one.shelved { self?.stage.engine.drop("\(one.id)"); one.rest() } }; stageSeat(true,.light) }
            else if one.posed { stage.engine.go("\(one.id)",from:StagePose(x:one.goal.midX,y:one.goal.midY),to:StagePose(x:one.goal.midX,y:one.goal.midY),.hand,apply:{ [weak one] in one?.stand($0) }) { [weak self,weak one] in if let one, !one.shelved { self?.stage.engine.drop("\(one.id)"); one.rest() } } }
            return false
        }
        let over = stage.shelf.card(convert(finger,to:stage.shelf))?.id
        if stage.pulling != one.id { stage.pulling = one.id; one.posed = true; TouchFeedback.shared.play(.traitSnap) }
        if over != stage.peek { stage.peek = over; if over != nil { TouchFeedback.shared.play(.traitTick) }; stageSeat(true,.light) }
        let share = min((strip.width - 34) / max(1,one.goal.width),130 / max(1,one.goal.height)) * (over == nil ? 1.1 : 0.8)
        stage.engine.go("\(one.id)",from:StagePose(x:one.goal.midX,y:one.goal.midY),to:StagePose(x:finger.x,y:finger.y,share:share),.light,apply:{ [weak one] in one?.stand($0) })
        return true
    }
    func stageDrop(_ one:SeamWindow,_ finger:CGPoint,_ good:Bool) -> Bool {
        stay()
        guard stage.pulling == one.id else {
            // In a book the other half has a group of its own.
            if good, staged, let pair = stage.pair, let mine = group(one)?.id, halves.count == 2, let half = halves.firstIndex(where:{ $0.contains(finger) }) {
                let to = half == stage.half ? stage.book.current : pair
                if let to, to != mine { stage.book.join(one.name,to); if to == pair { stageGo(pair,front:one.id) }; stageSort() }
            }
            return false
        }
        let to = stage.peek; stage.pulling = 0; stage.peek = nil
        guard good else { stageSeat(true,.light); return false }
        part(one,into:to); return true
    }

    // MARK: Something is carried over the side

    /// Files, words or a drag of a program that wait over a group open it, and then go on into its windows.
    func hovers(_ point:CGPoint?) {
        guard staged, let point else { stage.spent = false; if stage.pulling == 0 { stay(); if stage.peek != nil { stage.peek = nil; stageSeat(true,.light) } }; return }
        var card = beside_ || over_ ? stage.shelf.card(convert(point,to:stage.shelf))?.id : nil
        if card == nil { stage.spent = false } else if stage.spent { card = nil }
        if card != stage.peek { stage.peek = card; stageSeat(true,.light) }
        if let card { rest(at:card,edge:false) } else if !beside_, !over_, inwards > 0 ? point.x < 22 : point.x > bounds.width - 22 { rest(at:nil,edge:true) } else { stay() }
    }
    private func rest(at card:UUID?,edge:Bool) {
        if stage.dwell != nil, stage.dwelt == card { return }
        stay(); stage.dwelt = card
        let work = DispatchWorkItem { [weak self] in guard let self else { return }; stage.dwell = nil; if let card { stage.spent = true; stageGo(card) } else if edge { reveal(true) } }
        stage.dwell = work; DispatchQueue.main.asyncAfter(deadline:.now() + (edge ? 0.45 : 0.6),execute:work)
    }
    private func stay() { stage.dwell?.cancel(); stage.dwell = nil; stage.dwelt = nil }

    // MARK: Edges that belong together

    func stageLinked(_ one:SeamWindow) -> [(one:SeamWindow,from:CGRect)] {
        guard staged, let mine = group(one), mine.layout != .free, mine.layout != .cascade, mine.layout != .centre else { return [] }
        let all = mine.windows.compactMap { name in windows.values.first { $0.name == name && !$0.absent && !own($0.info) } }
        return all.count > 1 ? all.map { ($0,$0.goal) } : []
    }
    func stageStretch(_ one:SeamWindow,_ edge:SeamPlan.Edge,_ by:CGPoint) {
        guard let at = linked.firstIndex(where:{ $0.one === one }) else { return }
        let frames = StageLink.pull(linked.map(\.from),at,edge,by,least:linked.map { least($0.one) },room:plan(of:one).room)
        for (item,frame) in zip(linked,frames) where item.one.goal != frame { item.one.spot = .free(frame); item.one.pulled = true; item.one.aim(frame); item.one.layoutIfNeeded() }
        calmly { [weak self] in for item in self?.linked ?? [] { self?.tell(item.one) } }
    }
    func stageStretched(_ one:SeamWindow) {
        guard let id = group(one)?.id, let at = stage.book.groups.firstIndex(where:{ $0.id == id }) else { return }
        let all = linked.map(\.one), layout = stage.book.groups[at].layout, plan = plan(of:one)
        if layout == .custom { stage.book.groups[at].custom = StageLink.units(all.map(\.goal),plan.room) } else { stage.book.groups[at].shares = StageLink.shares(layout,all.map(\.goal),plan) }
        for each in all { tell(each) }
        DispatchQueue.main.asyncAfter(deadline:.now() + 0.9) { for each in all { each.pulled = false } }
        remember()
    }

    // MARK: Menus

    func groupMenu(_ id:UUID) -> KitPage {
        func say(_ key:String) -> String { ComputerAgent.say(key) }
        guard let group = stage.book.groups.first(where:{ $0.id == id }) else { return KitPage() }
        let list = members(id).reversed().filter { $0.info.over == 0 }, row = sides.map(\.group.id), at = row.firstIndex(of:id) ?? 0
        let each = list.map { one in KitItem(title:one.words,picture:icon(one.id),page:{ [weak self,weak one] in
            KitPage(title:one?.words ?? "",groups:[[KitItem(title:say("Open"),icon:"arrow.up.right") { if let self, let one { stageOpen(self,id,one.id) } }]
                + (list.count > 1 ? [KitItem(title:say("Into a workspace of its own"),icon:"square.on.square") { if let self, let one { self.part(one,into:nil) } }] : [])
                + [KitItem(title:say("Hide"),icon:"window.hide") { if let one { self?.screen?.act("hide",one.id) } }],[KitItem(title:say("Close the window"),icon:"window.close") { if let one { self?.screen?.act("close",one.id) } }]])
        }) }
        var main = [KitItem(title:say("Add to this workspace"),icon:"plus") { [weak self] in self?.join(id,.zero) }]
        if list.count > 1 { main.append(KitItem(title:say("Break up the workspace"),icon:"square.grid.2x2") { [weak self] in guard let self else { return }; stage.book.drop(id); stageAgain(true); remember() }) }
        var own = [KitItem(title:say("Rename"),icon:"pencil") { [weak self] in self?.rename(id) },
                   KitItem(title:say("Keep at the top"),icon:"pin",mark:group.pinned ? .on : .off) { [weak self] in guard let self else { return }; stage.book.pin(id,!group.pinned); stageSeat(true,.light); remember() },
                   KitItem(title:say("Keep for later"),icon:"bookmark",mark:group.kept ? .on : .off,note:say("Its programs can be opened together again.")) { [weak self] in guard let self else { return }; stage.book.keep(id,!group.kept); remember() }]
        if at > 0 { own.append(KitItem(title:say("Move up"),icon:"arrow.up") { [weak self] in self?.stage(.shift(id,at - 1)) }) }
        if at < row.count - 1 { own.append(KitItem(title:say("Move down"),icon:"arrow.down") { [weak self] in self?.stage(.shift(id,at + 1)) }) }
        return KitPage(groups:[each,main,own,[KitItem(title:say("Close all windows"),icon:"window.close") { [weak self] in for one in list { self?.screen?.act("close",one.id) } }]])
    }
    func rename(_ id:UUID) {
        guard let window, let group = stage.book.groups.first(where:{ $0.id == id }) else { return }
        KitAsk.open(window,title:ComputerAgent.say("Name of the workspace"),text:"",field:group.name.isEmpty ? title(group) : group.name,answers:[.init(title:ComputerAgent.say("Save"),look:.main,said:{ [weak self] in guard let self else { return }; stage.book.rename(id,String($0.trimmingCharacters(in:.whitespacesAndNewlines).prefix(40))); stageSeat(true,.light); remember() }),.init(title:L10n.string("Cancel",table:.common))],style:.dark)
    }
    /// Everything about the stage as a whole, for the dock.
    func stageMenu() -> [KitItem] {
        func say(_ key:String) -> String { ComputerAgent.say(key) }
        guard !solo else { return [] }
        var all = [KitItem(title:say("Stage Manager"),icon:"stage",mark:staged ? .on : .off) { [weak self] in guard let self else { return }; stageTurn(!staged) }]
        guard staged else { return all }
        all.append(KitItem(title:say("Recent workspaces"),icon:"rectangle.on.rectangle",page:{ [weak self] in self?.stageLook() ?? KitPage() }))
        if let now = stage.book.current, let group = stage.book.groups.first(where:{ $0.id == now }) {
            all.append(KitItem(title:say("This workspace"),icon:"macwindow",page:{ [weak self] in
                KitPage(title:self?.title(group) ?? "",groups:[[KitItem(title:say("Rename"),icon:"pencil") { self?.rename(now) },
                    KitItem(title:say("Keep for later"),icon:"bookmark",mark:group.kept ? .on : .off,note:say("Its programs can be opened together again.")) { self?.stage.book.keep(now,!group.kept); self?.remember() },
                    KitItem(title:say("Keep this arrangement"),icon:"square.grid.2x2",mark:group.layout == .custom ? .chosen : .none) { self?.keepLayout(now) }]])
            }))
        }
        all.append(KitItem(title:say("Sort the windows into workspaces"),icon:"sparkles") { [weak self] in self?.stageSorted() })
        let closed = stage.book.groups.filter { $0.kept && members($0.id).isEmpty && !$0.programs.isEmpty }
        if !closed.isEmpty { all.append(KitItem(title:say("Open a kept workspace"),icon:"bookmark",page:{ [weak self] in KitPage(groups:[closed.map { one in KitItem(title:self?.title(one) ?? one.name) { self?.reopen(one.id) } }]) })) }
        return all
    }
    func stageLook() -> KitPage {
        func say(_ key:String) -> String { ComputerAgent.say(key) }
        let sides_ = [(StageBook.Side.auto,"Automatic"),(.left,"At the left"),(.right,"At the right")].map { side,name in KitItem(title:say(name),mark:stage.book.side == side ? .chosen : .none) { [weak self] in self?.stageSide(side) } }
        let shows = [(StageBook.Show.auto,"When there is room"),(.always,"Always"),(.hidden,"Only from the edge")].map { show,name in KitItem(title:say(name),mark:stage.book.show == show ? .chosen : .none) { [weak self] in self?.stageShow(show) } }
        return KitPage(groups:[shows,sides_])
    }
    func stageSide(_ side:StageBook.Side) { stage.book.side = side; arrange(true); remember() }
    func stageShow(_ show:StageBook.Show) { stage.book.show = show; stage.called = false; restack(); arrange(true); remember() }
    /// Opens the programs of a kept workspace together. They begin as they would by hand.
    func reopen(_ id:UUID) {
        guard let session, let group = stage.book.groups.first(where:{ $0.id == id }) else { return }
        let ids = group.programs.filter { program in session.programs.contains { $0.id == program } }
        stage.book.select(id); front = 0; stageSort(); arrange(true)
        Task { [weak self] in for (n,one) in ids.enumerated() { if n > 0 { try? await Task.sleep(for:.milliseconds(700)) }; self?.start(one) } }
    }
    /// Puts programs together that are used together. A workspace somebody named or kept stays as it is.
    func stageSorted() {
        let free = windows.values.filter { !$0.elsewhere && !$0.isHidden && $0.info.over == 0 && !(group($0)?.kept ?? false) && (group($0)?.name.isEmpty ?? true) }.sorted { $0.id < $1.id }
        let role:(SeamWindow)->String? = { one in switch ProgramKnowledge.role(one.info.program) { case .terminal: "terminal"; case .editor: "editor"; case .files: "files"; case .archive: "archive"; case .monitor: "monitor"; case .settings: "settings"; case .browser: "web"; case .ide: "editor"; default: nil } }
        for part in StageBook.sorted(free.map { ($0.name,role($0)) }) {
            guard let first = part.windows.first, let to = stage.book.group(of:first) else { continue }
            for name in part.windows.dropFirst() { stage.book.join(name,to.id) }
            if !part.name.isEmpty { stage.book.rename(to.id,ComputerAgent.say(part.name)); stage.book.arrange(to.id,StageLayout.suited(part.windows.count,plan)) }
        }
        TouchFeedback.shared.play(.settle); stageAgain(true); see(); remember()
    }
}
@MainActor private func stageOpen(_ field:SeamField,_ group:UUID,_ id:UInt32) { field.stageGo(group,front:id) }
