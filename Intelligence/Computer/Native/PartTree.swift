import Foundation

/// Only rooted parts can be drawn. Keep detached parts indexed so their parent
/// can arrive later, and so a cut can reclaim even a detached cycle.
struct PartTree:Sendable {
    struct Change:Sendable {
        var ids:Set<String> = []
        var structure = false, accepted = false
    }
    static let limit = 6000
    private(set) var nodes:[String:PartNode] = [:]
    private var below:[String:[String]] = [:], attached:Set<String> = []
    private(set) var roots:[PartNode.ID] = []
    private(set) var sequence:Int?
    var count:Int { nodes.count }
    var waiting:Set<String> { Set(nodes.keys).subtracting(attached) }
    subscript(_ id:String) -> PartNode? { nodes[id] }
    func parent(of id:String) -> PartNode? { nodes[id]?.parent.flatMap { nodes[$0] } }
    func children(of id:String) -> [String] { attached.contains(id) ? below[id] ?? [] : [] }

    func subtree(_ id:String) -> [PartNode] { walk([id]) }
    var ordered:[PartNode] { walk(roots) }
    var visible:[PartNode] { walk(roots,visibleOnly:true) }
    private func walk(_ start:[String],visibleOnly:Bool = false) -> [PartNode] {
        var stack = Array(start.reversed()), result:[PartNode] = []
        while let id = stack.popLast() {
            guard attached.contains(id), let node = nodes[id], !visibleOnly || !node.hidden else { continue }
            result.append(node)
            stack.append(contentsOf:children(of:id).reversed())
        }
        return result
    }

    @discardableResult mutating func apply(_ put:DotValue) -> Change {
        guard case .object(let fields) = put, put.partFlags("full"),
              let batch = (fields["nodes"] ?? []).partArray(Self.limit,PartNode.init),
              let cut = (fields["cut"] ?? []).partArray(Self.limit,{ $0.partID }),
              fields["nodes"] != nil || fields["cut"] != nil else { return Change() }
        let seq = put["seq"].partInt(0...9_007_199_254_740_991)
        if fields["seq"] != nil, seq == nil { return Change() }
        if let seq, let sequence, seq <= sequence { return Change() }
        let change = apply(batch,cut:cut,full:put["full"].isOn)
        if change.accepted, let seq { sequence = seq }
        return change
    }

    @discardableResult mutating func apply(_ batch:[PartNode],cut:[String] = [],full:Bool = false) -> Change {
        guard batch.count <= Self.limit, cut.count <= Self.limit else { return Change() }
        let updated = Set(batch.map(\.id))
        guard updated.count == batch.count, updated.isDisjoint(with:cut) else { return Change() }
        var removed = full ? Set(nodes.keys).subtracting(updated) : Set(cut)
        if !full {
            var stack = cut
            while let id = stack.popLast() {
                // A child may move out of a disappearing container in the same put.
                for child in below[id] ?? [] where !updated.contains(child) && removed.insert(child).inserted {
                    stack.append(child)
                }
            }
            removed = removed.filter { nodes[$0] != nil }
        }
        guard count - removed.count + batch.filter({ nodes[$0.id] == nil }).count <= Self.limit else { return Change() }
        var change = Change(ids:removed,structure:!removed.isEmpty,accepted:true)
        for id in removed { nodes[id] = nil }
        for node in batch {
            let old = nodes[node.id]
            guard old != node else { continue }
            change.ids.insert(node.id)
            if old?.parent != node.parent || old?.at != node.at || old?.kind != node.kind || old?.hidden != node.hidden {
                change.structure = true
            }
            nodes[node.id] = node
        }
        if change.structure {
            let previous = attached, former = below
            rebuild()
            change.ids.formUnion(previous.symmetricDifference(attached))
            for id in Set(former.keys).union(below.keys) where former[id] != below[id] && nodes[id] != nil {
                change.ids.insert(id)
            }
        }
        return change
    }

    private mutating func rebuild() {
        var branches:[String:[String]] = [:], top:[String] = []
        for node in nodes.values {
            if let p = node.parent { branches[p,default:[]].append(node.id) }
            else { top.append(node.id) }
        }
        func before(_ a:String,_ b:String) -> Bool {
            (nodes[a]?.at ?? 0,a) < (nodes[b]?.at ?? 0,b)
        }
        roots = top.sorted(by:before)
        below = branches.mapValues { $0.sorted(by:before) }
        // With one parent per id no cycle can be reached from a root.
        var stack = roots
        attached.removeAll(keepingCapacity:true)
        while let id = stack.popLast() {
            if attached.insert(id).inserted { stack.append(contentsOf:below[id] ?? []) }
        }
    }
}
