import UIKit

/// What a Dot can do with the workspaces. It never decides what the person looks at while the person has the computer.
extension SeamField:StageDesk {
    var stageOn:Bool { staged }
    private var person:Bool { session?.hands == ComputerAgent.person }
    private func number(_ name:String) -> UInt32? { windows.values.first { $0.name == name && !$0.isHidden && !away.contains($0.id) }?.id }

    func stageViews() -> [StageView] {
        stage.book.groups.compactMap { group in
            let list = group.windows.compactMap(number).compactMap { windows[$0] }
            guard !list.isEmpty || group.kept else { return nil }
            return StageView(id:group.id,title:title(group),current:staged && (group.id == stage.book.current || group.id == stage.pair),kept:group.kept,pinned:group.pinned,layout:group.layout.rawValue,
                             windows:list.map { .init(number:$0.id,title:$0.words,program:program($0.info)?.name ?? "") },dot:stage.dots[group.id])
        }
    }
    func stageOwner(of window:UInt32) -> String? { windows[window].flatMap(group).flatMap { stage.dots[$0.id] } }

    func stageDo(_ order:StageOrder,agent:String) throws -> String {
        guard !solo else { throw AgentProblem("This program is in a window of its own and has no workspaces.") }
        if order == .turnOn { stageTurn(true); return "Stage Manager is on." }
        if order == .turnOff { stageTurn(false); return "Stage Manager is off." }
        if !staged { guard !person else { throw AgentProblem("Stage Manager is off, and the person has the computer. Ask them to turn it on.") }; stageTurn(true) }
        switch order {
        case .turnOn,.turnOff: break
        case .make(let ids,let name): let id = try gather(ids,name,agent,own:false); return "Made the workspace \(id)."
        case .own(let ids,let name): let id = try gather(ids,name,agent,own:true); return "The workspace \(id) is yours. The person can go on in another one."
        case .add(let window,let to): let one = try mine(window,agent); try free(to,agent); stage.book.join(one.name,to); settled(to)
        case .take(let window): _ = try gather([window],"",agent,own:false)
        case .name(let id,let name): stage.book.rename(id,String(name.prefix(40))); settled(nil)
        case .layout(let id,let name):
            guard let layout = StageLayout(rawValue:name) else { throw AgentProblem("There is no such layout.") }
            guard layout != .custom || stage.book.groups.first(where:{ $0.id == id })?.custom.isEmpty == false else { throw AgentProblem("The person has not saved an arrangement of their own here.") }
            if let most = layout.most, tiles_(id).count > most { throw AgentProblem("This layout holds \(most) windows, and there are \(tiles_(id).count).") }
            stage.book.arrange(id,layout); settled(id)
        case .pin(let id,let on): stage.book.pin(id,on); settled(nil)
        case .keep(let id,let on): stage.book.keep(id,on); settled(nil)
        case .show(let id):
            guard !person else { throw AgentProblem("The person chooses what they look at while they have the computer.") }
            guard !members(id).isEmpty else { throw AgentProblem("Nothing is open in this workspace.") }
            stageGo(id)
        case .sort: stageSorted()
        }
        return "Done."
    }
    /// While the person works, what lies in front of them stays there.
    private func mine(_ id:UInt32,_ agent:String) throws -> SeamWindow {
        guard let one = windows[id], one.info.over == 0, !one.elsewhere, !one.isHidden else { throw AgentProblem("There is no window \(id) on this desktop.") }
        if person, let at = group(one)?.id {
            if at == stage.book.current || at == stage.pair { throw AgentProblem("The person is using the workspace of window \(id). Open the program again for yourself, or ask.") }
            try free(at,agent)
        }
        return one
    }
    private func free(_ id:UUID,_ agent:String) throws {
        if let other = stage.dots[id], other != agent { throw AgentProblem("Another Dot works in this workspace.") }
        if person, id == stage.book.current || id == stage.pair { throw AgentProblem("The person is using this workspace.") }
    }
    /// All or none: the windows are looked at first, and only then moved.
    private func gather(_ ids:[UInt32],_ name:String,_ agent:String,own:Bool) throws -> UUID {
        let list = try ids.map { try mine($0,agent) }, now = stage.book.current
        guard let first = list.first else { throw AgentProblem("Give at least one window number.") }
        var to = group(first)?.id
        if to == nil || members(to!).contains(where:{ one in one.info.over == 0 && !list.contains { $0 === one } }) || to == now && !person && list.count < tiles_(now!).count { to = stage.book.split(first.name) }
        guard let to else { throw AgentProblem("This window belongs to no workspace.") }
        for one in list where group(one)?.id != to { stage.book.join(one.name,to) }
        if !name.isEmpty { stage.book.rename(to,String(name.prefix(40))) }
        if own { stage.dots[to] = agent }
        // The workspace of the person stays in front, as long as something is left in it.
        if let now, now != to, !members(now).isEmpty { stage.book.current = now }
        if list.count > 1 { stage.book.arrange(to,StageLayout.suited(list.count,plan)) }
        settled(to); return to
    }
    private func settled(_ id:UUID?) {
        stage.dots = stage.dots.filter { one in stage.book.groups.contains { $0.id == one.key } }
        stageSort(); if let id, let group = stage.book.groups.first(where:{ $0.id == id }) { stageLay(group,false) }
        arrange(true); see(); remember()
    }
}
