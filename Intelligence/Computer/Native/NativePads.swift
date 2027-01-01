import CoreGraphics

/// Buttons that stand in rows and columns, as on a calculator, or beside each other. Where they are is read from the program,
/// so the order that a hand knows stays the same at any size.
struct NativePad:Equatable,Sendable {
    struct Key:Equatable,Sendable { let id:String, column:Int, row:Int, wide:Int, high:Int }
    let keys:[Key], columns:Int, rows:Int
    var id:String { keys.first?.id ?? "" }
    /// Enough of them that they are what the window is for.
    var isPad:Bool { rows > 1 && columns > 2 && keys.count >= 8 }

    init?(_ nodes:[PartNode]) {
        guard nodes.count > 1, nodes.count <= 160 else { return nil }
        let boxes = nodes.compactMap(\.rect)
        guard boxes.count == nodes.count, boxes.allSatisfy({ $0.width > 0 && $0.height > 0 }) else { return nil }
        // Edges that differ by a few points are the same line.
        func lines(_ all:[CGFloat],_ slack:CGFloat) -> [CGFloat] {
            var kept:[CGFloat] = []
            for one in all.sorted() where kept.last.map({ one - $0 > slack }) ?? true { kept.append(one) }
            return kept
        }
        let narrow = boxes.map(\.width).min() ?? 0, low = boxes.map(\.height).min() ?? 0
        let left = lines(boxes.map(\.minX),narrow * 0.4), top = lines(boxes.map(\.minY),low * 0.4)
        var taken = Set<[Int]>(), made:[Key] = []
        for (node,box) in zip(nodes,boxes) {
            let column = (left.lastIndex { $0 <= box.minX + 0.5 }) ?? 0, row = (top.lastIndex { $0 <= box.minY + 0.5 }) ?? 0
            let wide = max(1,left.filter { $0 > left[column] && $0 < box.maxX - narrow * 0.4 }.count + 1), high = max(1,top.filter { $0 > top[row] && $0 < box.maxY - low * 0.4 }.count + 1)
            for x in column..<(column + wide) { for y in row..<(row + high) { guard taken.insert([x,y]).inserted else { return nil } } }
            made.append(Key(id:node.id,column:column,row:row,wide:wide,high:high))
        }
        // A column of buttons is a list, and says more as one.
        guard left.count > 1, top.contains(where:{ y in boxes.filter { abs($0.minY - y) <= low * 0.4 }.count > 1 }) else { return nil }
        keys = made.sorted { ($0.row,$0.column) < ($1.row,$1.column) }; columns = left.count; rows = top.count
    }
    /// The buttons of each container that lie beside each other.
    static func find(_ ids:[String],_ tree:PartTree) -> [NativePad] {
        var groups:[(parent:String,nodes:[PartNode])] = []
        for id in ids {
            guard let node = tree[id], [.button,.toggle].contains(node.kind), !node.hidden, let parent = node.parent, tree.children(of:id).isEmpty else { continue }
            if let at = groups.firstIndex(where:{ $0.parent == parent }) { groups[at].nodes.append(node) } else { groups.append((parent,[node])) }
        }
        return groups.compactMap { NativePad($0.nodes) }.filter { $0.isPad || $0.rows == 1 && $0.keys.count <= 6 }
    }
}

/// What stands on a key, as it is written on a real one.
enum KeyFace {
    private static let signs = ["*":"×","/":"÷","-":"−","sqrt":"√","<-":"⌫","+/-":"±","+/−":"±","pi":"π","x^2":"x²","1/x":"¹⁄ₓ"]
    static func text(_ name:String) -> String { signs[name.trimmingCharacters(in:.whitespaces).lowercased()] ?? CommandSense.title(name) }
    static func isDigit(_ name:String) -> Bool { let name = name.trimmingCharacters(in:.whitespaces); return name.count == 1 && (name.first!.isNumber || name == "." || name == ",") }
}
