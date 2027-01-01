import Foundation

struct StageView:Sendable {
    struct Window:Sendable { let number:UInt32, title:String, program:String }
    let id:UUID, title:String, current:Bool, kept:Bool, pinned:Bool, layout:String
    let windows:[Window], dot:String?
}

enum StageOrder:Sendable,Equatable {
    case turnOn, turnOff, make(windows:[UInt32],name:String), add(UInt32,to:UUID), take(UInt32)
    case name(UUID,String), layout(UUID,String), pin(UUID,Bool), keep(UUID,Bool), show(UUID), sort
    /// Leave the person's workspace in place. Do not select the new one.
    case own(windows:[UInt32],name:String)
}

@MainActor protocol StageDesk:AnyObject {
    var stageOn:Bool { get }
    func stageViews() -> [StageView]
    func stageDo(_ order:StageOrder,agent:String) throws -> String
    func stageOwner(of window:UInt32) -> String?
}

@MainActor enum StageDesks {
    private struct Entry { weak var desk:(any StageDesk)? }
    private static var fields:[UUID:[Entry]] = [:]

    static func register(_ computer:UUID,_ desk:any StageDesk) {
        leave(computer,desk)
        fields[computer,default:[]].append(Entry(desk:desk))
    }
    static func leave(_ computer:UUID,_ desk:any StageDesk) {
        fields[computer]?.removeAll { $0.desk == nil || $0.desk === desk }
        if fields[computer]?.isEmpty == true { fields[computer] = nil }
    }
    static subscript(_ computer:UUID) -> (any StageDesk)? {
        fields[computer]?.reversed().lazy.compactMap(\.desk).first
    }
}

/// A Dot can use parts in its own windows while the person works somewhere else.
enum StageAccess {
    static func beside(_ tool:String,person:Bool,on:Bool) -> Bool {
        person && on && (tool == "window_read" || tool == "window_use")
    }

    static func windows(_ views:[StageView],agent:String,owner:(UInt32)->String?) -> [UInt32] {
        var allowed = Set<UInt32>(), excluded = Set<UInt32>()
        for view in views {
            for window in view.windows where window.number != 0 {
                if !view.current, view.dot == agent, owner(window.number) == agent { allowed.insert(window.number) }
                else { excluded.insert(window.number) }
            }
        }
        return allowed.subtracting(excluded).sorted()
    }

    @MainActor static func owned(_ session:ComputerSession,_ agent:String) -> [UInt32] {
        guard let desk = StageDesks[session.id], desk.stageOn else { return [] }
        return windows(desk.stageViews(),agent:agent,owner:desk.stageOwner)
    }
}
