import Foundation

struct StageGroup:Codable,Equatable,Identifiable,Sendable {
    var id = UUID(), name = "", pinned = false
    var kept = false
    var windows:[String] = [], programs:[String] = []
    var layout = StageLayout.free, shares = StageShares(x:[],y:[]), custom:[CGRect] = []
    var space:UUID?
    /// Two windows of one program may belong to different groups, even while both are closed.
    var names:[String:String] = [:]
}

extension StageGroup {
    init(from decoder:Decoder) throws {
        let data = try decoder.container(keyedBy:CodingKeys.self)
        id = (try? data.decodeIfPresent(UUID.self,forKey:.id)) ?? UUID()
        name = (try? data.decodeIfPresent(String.self,forKey:.name)) ?? ""
        pinned = (try? data.decodeIfPresent(Bool.self,forKey:.pinned)) ?? false
        kept = (try? data.decodeIfPresent(Bool.self,forKey:.kept)) ?? false
        windows = (try? data.decodeIfPresent([String].self,forKey:.windows)) ?? []
        programs = (try? data.decodeIfPresent([String].self,forKey:.programs)) ?? []
        layout = (try? data.decodeIfPresent(StageLayout.self,forKey:.layout)) ?? .free
        shares = (try? data.decodeIfPresent(StageShares.self,forKey:.shares)) ?? StageShares(x:[],y:[])
        custom = (try? data.decodeIfPresent([CGRect].self,forKey:.custom)) ?? []
        space = try? data.decodeIfPresent(UUID.self,forKey:.space)
        names = (try? data.decodeIfPresent([String:String].self,forKey:.names)) ?? [:]
    }

    fileprivate func program(_ window:String) -> String {
        if let known = names[window] { return known }
        let key = String(window.prefix { $0 != "#" })
        return programs.count == 1 ? programs[0] : key
    }

    fileprivate mutating func add(_ window:String,_ program:String) {
        windows.append(window); names[window] = program
        if !programs.contains(program) { programs.append(program) }
        if let most = layout.most, windows.count > most {
            layout = windows.count == 3 ? .main : windows.count == 4 ? .quarters : .cascade
            shares = StageShares(x:[],y:[]); custom = []
        }
    }

    fileprivate mutating func take(_ window:String,closed:Bool = false) {
        let old = program(window)
        windows.removeAll { $0 == window }
        if closed { names[window] = old } else { names[window] = nil }
        if !windows.contains(where:{ program($0) == old }), !kept || !names.values.contains(old) {
            programs.removeAll { $0 == old }
        }
    }
}

struct StageBook:Codable,Equatable,Sendable {
    enum Side:String,Codable,CaseIterable,Sendable { case auto, left, right }
    enum Show:String,Codable,CaseIterable,Sendable { case auto, always, hidden }
    var on = false, side = Side.auto, show = Show.auto
    var groups:[StageGroup] = [], current:UUID?
    /// Going round with a key must not follow the recently used group back to where we started.
    var order:[UUID] = []

    private func index(_ id:UUID?) -> Int? { groups.firstIndex { $0.id == id } }
    private func owner(_ window:String) -> Int? { groups.firstIndex { $0.windows.contains(window) } }
    private var first:Int { groups.firstIndex { !$0.pinned } ?? groups.count }
    func group(of window:String) -> StageGroup? { owner(window).map { groups[$0] } }

    private mutating func tidy() {
        groups.removeAll { $0.windows.isEmpty && !$0.kept }
        if index(current) == nil { current = nil }
        if !order.isEmpty {
            let ids = groups.map(\.id), live = Set(ids)
            var seen = Set<UUID>()
            order = (order + ids).filter { live.contains($0) && seen.insert($0).inserted }
        }
    }

    private func home(_ window:String,_ program:String,_ space:UUID?) -> Int? {
        if let i = groups.firstIndex(where:{ $0.space == space && $0.names[window] != nil }) { return i }
        // An older saved group may know only the programs to open.
        return groups.firstIndex { $0.space == space && $0.kept && $0.programs.contains(program) && !$0.names.values.contains(program) }
    }

    @discardableResult mutating func came(_ window:String,_ program:String,space:UUID?,into:UUID?,beside:Bool) -> UUID {
        let old = owner(window)
        var place = index(into)
        if place == nil, let old, groups[old].space == space { place = old }
        if place == nil { place = home(window,program,space) }
        if place == nil, beside, let i = index(current), groups[i].space == space { place = i }
        // An explicit destination replaces the old claim, even if the window was closed.
        for i in groups.indices where i != place && (old == i || groups[i].names[window] != nil) {
            groups[i].take(window)
        }
        let id:UUID
        if let place {
            id = groups[place].id
            if old == place && groups[place].program(window) == program {
                groups[place].names[window] = program; raise(window)
            } else {
                if old == place { groups[place].take(window) }
                groups[place].add(window,program)
            }
        } else {
            var one = StageGroup(space:space); one.add(window,program)
            id = one.id; groups.insert(one,at:first)
        }
        tidy(); select(id); return id
    }

    mutating func left(_ window:String) {
        guard let i = owner(window) else { return }
        groups[i].take(window,closed:true)
        if groups[i].windows.isEmpty && current == groups[i].id { current = nil }
        tidy()
    }

    mutating func select(_ id:UUID) {
        guard index(id) != nil, current != id else { return }
        if let i = index(current), !groups[i].pinned {
            if order.isEmpty { order = groups.map(\.id) }
            let old = groups.remove(at:i); groups.insert(old,at:first)
        }
        current = id
    }

    mutating func join(_ window:String,_ group:UUID) {
        guard let i = owner(window), let j = index(group), i != j else { return }
        let program = groups[i].program(window), active = current == groups[i].id
        groups[i].take(window); groups[j].add(window,program)
        if active && groups[i].windows.isEmpty { current = group }
        tidy()
    }

    @discardableResult mutating func split(_ window:String) -> UUID? {
        guard let i = owner(window), groups[i].windows.count > 1 else { return nil }
        var one = StageGroup(space:groups[i].space); one.add(window,groups[i].program(window))
        groups[i].take(window); groups.insert(one,at:max(first,i + 1)); order = []
        return one.id
    }

    mutating func merge(_ from:UUID,_ into:UUID) {
        guard let i = index(from), let j = index(into), i != j else { return }
        let old = groups[i]
        for program in old.programs where !groups[j].programs.contains(program) { groups[j].programs.append(program) }
        for window in old.windows { groups[j].add(window,old.program(window)) }
        groups[j].names.merge(old.names) { a,_ in a }
        groups[j].kept = groups[j].kept || old.kept
        groups.remove(at:i)
        if current == from { current = into }
        tidy()
    }

    mutating func raise(_ window:String) {
        guard let i = owner(window) else { return }
        groups[i].windows.removeAll { $0 == window }; groups[i].windows.append(window)
    }

    /// Windows that come back one by one do not change the order they had among each other.
    mutating func again(_ window:String,like before:[String]) {
        guard let i = owner(window), before.contains(window) else { return }
        let place = Dictionary(before.enumerated().map { ($1,$0) },uniquingKeysWith:{ a,_ in a })
        groups[i].windows = groups[i].windows.enumerated().sorted { (place[$0.element] ?? before.count,$0.offset) < (place[$1.element] ?? before.count,$1.offset) }.map(\.element)
    }

    /// Count only the places visible here. Leave other desktops' groups in their slots.
    mutating func move(_ id:UUID,to:Int,space:UUID?) {
        guard let i = index(id), groups[i].space == space, current != id else { return }
        let places = groups.indices.filter { groups[$0].space == space && groups[$0].id != current }
        let pins = places.prefix { groups[$0].pinned }.count
        let target = groups[i].pinned ? min(pins - 1,max(0,to)) : min(places.count - 1,max(pins,to))
        var list = places.map { groups[$0] }; list.removeAll { $0.id == id }; list.insert(groups[i],at:target)
        for (j,one) in zip(places,list) { groups[j] = one }
        order = []
    }

    mutating func rename(_ id:UUID,_ name:String) { if let i = index(id) { groups[i].name = name } }
    mutating func pin(_ id:UUID,_ pinned:Bool) {
        guard let i = index(id), groups[i].pinned != pinned else { return }
        var one = groups.remove(at:i); one.pinned = pinned; groups.insert(one,at:first); order = []
    }
    mutating func keep(_ id:UUID,_ kept:Bool) {
        guard let i = index(id) else { return }
        groups[i].kept = kept; tidy()
    }
    mutating func arrange(_ id:UUID,_ layout:StageLayout) {
        guard let i = index(id) else { return }
        groups[i].layout = layout; groups[i].shares = StageShares(x:[],y:[])
        if layout != .custom { groups[i].custom = [] }
    }

    mutating func drop(_ id:UUID) {
        guard let i = index(id) else { return }
        let old = groups.remove(at:i)
        let singles = old.windows.map { window in
            var one = StageGroup(space:old.space); one.add(window,old.program(window)); return one
        }
        groups.insert(contentsOf:singles,at:max(i,first)); order = []
        if current == id { current = singles.last?.id }
    }

    func shelf(_ space:UUID?) -> [StageGroup] { groups.filter { $0.space == space && $0.id != current } }
    func all(_ space:UUID?) -> [StageGroup] {
        let here = groups.filter { $0.space == space }
        guard !order.isEmpty else { return here }
        return order.compactMap { id in here.first { $0.id == id } }
    }
    func after(_ by:Int,_ space:UUID?) -> UUID? {
        let list = all(space), n = list.count
        guard n > 0 else { return nil }
        guard let at = list.firstIndex(where:{ $0.id == current }) else { return by < 0 ? list.last?.id : list.first?.id }
        return list[(at + by % n + n) % n].id
    }

    mutating func moved(_ window:String,space:UUID?) {
        guard let i = owner(window), groups[i].space != space else { return }
        let active = groups[i].id == current
        if groups[i].windows.count == 1 && !groups[i].kept { groups[i].space = space }
        else {
            var one = StageGroup(space:space); one.add(window,groups[i].program(window))
            groups[i].take(window); groups.insert(one,at:first)
        }
        if active, let i = index(current), groups[i].space == space || groups[i].windows.isEmpty { current = nil }
        tidy()
    }

    mutating func gone(space:UUID,to:UUID) {
        for i in groups.indices where groups[i].space == space { groups[i].space = to }
    }

    /// Keep the first owner in shelf order. A duplicated id need not cost a whole group.
    private mutating func repair() {
        var ids = Set<UUID>(), seen = Set<String>()
        for i in groups.indices {
            while !ids.insert(groups[i].id).inserted { groups[i].id = UUID() }
            groups[i].windows.removeAll { !seen.insert($0).inserted }
            var programs = Set<String>()
            groups[i].programs.removeAll { !programs.insert($0).inserted }
        }
        groups = groups.filter(\.pinned) + groups.filter { !$0.pinned }
        tidy()
    }

    mutating func mend(open:[(window:String,program:String,space:UUID?)]) {
        let live = Dictionary(open.map { ($0.window,$0) },uniquingKeysWith:{ a,_ in a })
        for i in groups.indices {
            let space = groups[i].space
            for window in groups[i].windows {
                if let one = live[window] {
                    if one.space != space { groups[i].take(window); continue }
                    groups[i].names[window] = one.program
                } else { groups[i].take(window,closed:true) }
            }
        }
        repair()
        for item in open where owner(item.window) == nil {
            if let i = home(item.window,item.program,item.space) { groups[i].add(item.window,item.program) }
            else {
                var one = StageGroup(space:item.space); one.add(item.window,item.program); groups.append(one)
            }
        }
        for i in groups.indices {
            let used = groups[i].windows.compactMap { live[$0]?.program }
            if used.isEmpty && groups[i].id == current { current = nil }
            if !groups[i].kept { groups[i].programs.removeAll { !used.contains($0) } }
            for program in used where !groups[i].programs.contains(program) { groups[i].programs.append(program) }
        }
        tidy()
    }

    static func sorted(_ windows:[(window:String,role:String?)]) -> [(name:String,windows:[String])] {
        let roles = Set(windows.compactMap(\.role))
        let terminal = roles.contains("editor") ? "Development" : "System"
        func key(_ role:String?) -> String {
            switch role {
            case "terminal": terminal
            case "editor","preview": "Development"
            case "web","reader","notes": "Research"
            case "files","archive": "Files"
            case "settings","monitor": "System"
            default: ""
            }
        }
        var out = [(name:String,windows:[String])]()
        for (window,role) in windows {
            let name = key(role)
            if name.isEmpty || !roles.contains(where:{ $0 != role && key($0) == name }) { out.append(("",[window])) }
            else if let i = out.firstIndex(where:{ $0.name == name }) { out[i].windows.append(window) }
            else { out.append((name,[window])) }
        }
        return out
    }
}

extension StageBook {
    init(from decoder:Decoder) throws {
        let data = try decoder.container(keyedBy:CodingKeys.self)
        on = (try? data.decodeIfPresent(Bool.self,forKey:.on)) ?? false
        side = (try? data.decodeIfPresent(Side.self,forKey:.side)) ?? .auto
        show = (try? data.decodeIfPresent(Show.self,forKey:.show)) ?? .auto
        groups = (try? data.decodeIfPresent([StageGroup].self,forKey:.groups)) ?? []
        current = try? data.decodeIfPresent(UUID.self,forKey:.current)
        order = (try? data.decodeIfPresent([UUID].self,forKey:.order)) ?? []
        repair()
    }
}
