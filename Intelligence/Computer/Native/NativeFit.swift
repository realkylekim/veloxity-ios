import CoreGraphics
import Foundation

enum Fit:Sendable { case none, frame, whole }
enum NativeMode:String,Codable,Sendable { case original, hybrid, native, automatic }
enum NativeSizeClass:Sendable { case compact, regular }
enum NativeInput:Sendable { case touch, pointer }

enum CapabilityDetector {
    struct Report:Sendable {
        var fit = Fit.none, understood = 0.0
        var unsupported:[PartNode] = []
        var menus = true, toolbars = true, dialogs = true, lists = true, text = true
        // Diagnostics for the caller. Views can localize by kind and capability.
        var reasons:[String] = []
    }
    static func detect(_ tree:PartTree,dialog:Bool = false,texts:[String:GuestText]? = nil) -> Report {
        var result = Report()
        let nodes = tree.visible
        let bounds = nodes.first { $0.kind == .window }?.rect ?? nodes.compactMap(\.rect).reduce(CGRect.null) { $0.union($1) }
        var regions:[(CGRect,Bool)] = [], areas:[String:PartNode.Kind] = [:]
        var frame = false, content = false, hasMenu = false, hasTools = false, hasStatus = false
        var faults:Set<PartNode.Kind> = [], visibleParents:Set<String> = []
        for node in nodes { if let parent = node.parent { visibleParents.insert(parent) } }
        for node in nodes {
            let hasChildren = visibleParents.contains(node.id)
            var area = node.parent.flatMap { areas[$0] }
            switch node.kind {
            case .menubar,.menu: area = .menu
            case .toolbar: area = .toolbar
            case .status: area = .status
            case .list,.table,.tree,.icons: area = .list
            case .text: area = .text
            default: break
            }
            areas[node.id] = area
            let understood:Bool
            switch node.kind {
            case .canvas,.other,.terminal,.picture: understood = false
            case .menubar,.toolbar,.menu:
                let owner = tree.parent(of:node.id)
                understood = hasChildren || (node.submenu && !node.filled) || (owner?.submenu == true && owner?.filled == false)
            case .table: understood = node.total != nil && !node.cols.isEmpty
            case .list,.tree,.icons: understood = node.total != nil
            case .combo: understood = !node.opts.isEmpty || !node.text.isEmpty || node.off
            case .tabs: understood = hasChildren || !node.opts.isEmpty
            case .item: understood = (!node.name.isEmpty || !node.icon.isEmpty || !node.text.isEmpty || hasChildren)
                    && (!node.submenu || !node.filled || hasChildren)
            case .text: understood = texts == nil || (texts?[node.id]?.more == false && texts?[node.id]?.hasRevision == true)
            case .spin,.slider: understood = node.least != nil && node.most != nil && node.v.partNumber != nil
            case .image: understood = !node.icon.isEmpty
            case .button,.toggle,.link: understood = !node.name.isEmpty || !node.tip.isEmpty || !node.icon.isEmpty || !node.text.isEmpty || hasChildren
            default: understood = true
            }
            if !understood {
                result.unsupported.append(node)
                if let area { faults.insert(area) }
                if dialog { result.dialogs = false }
            }
            if [.window,.box,.grid,.frame,.scroll,.split,.sidebar,.page,.separator,.menubar,.menu,.toolbar,.tabs].contains(node.kind) {
                if node.kind == .menu && understood && !hasChildren { hasMenu = true }
                continue
            }
            if let rect = node.rect?.intersection(bounds), !rect.isNull, !rect.isEmpty { regions.append((rect,understood)) }
            switch area {
            case .menu: hasMenu = true
            case .toolbar: hasTools = true
            case .status: hasStatus = true
            default: content = true
            }
        }
        if !bounds.isEmpty, !bounds.isNull {
            result.understood = min(1,area(regions) / (bounds.width * bounds.height))
        }
        let detached = tree.waiting
        if !detached.isEmpty {
            result.unsupported += detached.sorted().compactMap { tree[$0] }
            result.reasons.append("Some parts have no path to the window.")
        }
        result.menus = !faults.contains(.menu); result.toolbars = !faults.contains(.toolbar)
        result.lists = !faults.contains(.list); result.text = !faults.contains(.text)
        frame = (hasMenu && result.menus) || (hasTools && result.toolbars) || (hasStatus && !faults.contains(.status))
        if dialog && (!content || !detached.isEmpty) { result.dialogs = false }
        if dialog && result.dialogs { frame = true }
        for kind in Set(result.unsupported.map(\.kind)).sorted(by:{ $0.rawValue < $1.rawValue }) {
            switch kind {
            case .canvas,.picture: result.reasons.append("The program draws part of this window itself.")
            case .terminal: result.reasons.append("The terminal needs its original display.")
            case .other: result.reasons.append("The program uses a control that is not recognized.")
            case .list,.tree,.table,.icons: result.reasons.append("The list description is incomplete.")
            case .text: result.reasons.append("The program has not sent all of the text.")
            default: result.reasons.append("A \(kind.rawValue) control is missing information.")
            }
        }
        if !content { result.reasons.append("The program has not described the contents of the window.") }
        if content && result.unsupported.isEmpty {
            result.fit = .whole; result.reasons.append("All visible parts are described.")
        } else if frame { result.fit = .frame }
        return result
    }

    // Sweep disjoint vertical strips. A custom drawing masks any known
    // controls behind it. Even nested rectangles contribute only once.
    private static func area(_ regions:[(CGRect,Bool)]) -> Double {
        guard !regions.isEmpty else { return 0 }
        let y = Set(regions.flatMap { [$0.0.minY,$0.0.maxY] }).sorted()
        let index = Dictionary(uniqueKeysWithValues:y.enumerated().map { ($1,$0) })
        struct Span { var known = 0, unknown = 0, free = 0.0, covered = 0.0 }
        var spans = Array(repeating:Span(),count:4 * y.count)
        func update(_ i:Int,_ a:Int,_ b:Int,_ low:Int,_ high:Int,_ known:Bool,_ delta:Int) {
            if low <= a && b <= high {
                if known { spans[i].known += delta } else { spans[i].unknown += delta }
            } else {
                let mid = (a + b) / 2
                if low < mid { update(i*2,a,mid,low,high,known,delta) }
                if high > mid { update(i*2+1,mid,b,low,high,known,delta) }
            }
            let left = b - a == 1 ? Span() : spans[i*2], right = b - a == 1 ? Span() : spans[i*2+1]
            let free = b - a == 1 ? y[b] - y[a] : left.free + right.free
            spans[i].free = spans[i].unknown == 0 ? free : 0
            spans[i].covered = spans[i].unknown > 0 ? 0 : (spans[i].known > 0 ? free : left.covered + right.covered)
        }
        guard y.count >= 2 else { return 0 }
        // Initialize untouched leaves as available space.
        for j in 1..<y.count { update(1,0,y.count-1,j-1,j,true,0) }
        var events:[(CGFloat,Int,Int,Bool,Int)] = []
        for (box,known) in regions {
            guard let a = index[box.minY], let b = index[box.maxY], a < b else { continue }
            events.append((box.minX,a,b,known,1)); events.append((box.maxX,a,b,known,-1))
        }
        var last = 0.0, total = 0.0
        for (x,a,b,known,delta) in events.sorted(by:{ $0.0 < $1.0 }) {
            total += (x - last) * spans[1].covered
            update(1,0,y.count-1,a,b,known,delta); last = x
        }
        return total
    }
}

struct NativeChoice:Sendable {
    enum Presentation:Sendable { case original, hybrid, native }
    let presentation:Presentation, reason:String
}

func choose(_ mode:NativeMode,fit:Fit,sizeClass:NativeSizeClass,input:NativeInput,program:String) -> NativeChoice {
    switch mode {
    case .original: return NativeChoice(presentation:.original,reason:"Keep the original window.")
    case .hybrid: return NativeChoice(presentation:.hybrid,reason:"Keep the original contents and use available native controls.")
    case .native:
        guard fit == .whole else { return NativeChoice(presentation:.hybrid,reason:"Some parts are missing. The original picture keeps them available.") }
        return NativeChoice(presentation:.native,reason:"The entire window is described.")
    case .automatic:
        if fit == .none { return NativeChoice(presentation:.original,reason:"There are no complete native controls for this window.") }
        if input == .pointer, sizeClass == .regular, ProgramKnowledge.role(program) == nil {
            return NativeChoice(presentation:.original,reason:"The original window has room for pointer controls.")
        }
        return choose(fit == .whole ? .native : .hybrid,fit:fit,sizeClass:sizeClass,input:input,program:program)
    }
}

@MainActor enum NativeTaste {
    private static let key = "computer.native"
    private struct Entry:Codable { let computer:UUID, program:String, mode:NativeMode }
    private static func read(_ store:UserDefaults) -> [Entry] {
        guard let data = store.data(forKey:key), data.count <= 512_000,
              let entries = try? JSONDecoder().decode([Entry].self,from:data) else { return [] }
        return Array(entries.prefix(256))
    }
    static func load(_ computer:UUID,_ program:String,_ store:UserDefaults = .standard) -> NativeMode {
        read(store).first { $0.computer == computer && $0.program == program.lowercased() }?.mode ?? .automatic
    }
    static func save(_ mode:NativeMode,_ computer:UUID,_ program:String,_ store:UserDefaults = .standard) {
        let name = program.lowercased()
        guard !name.isEmpty, name.utf8.count <= 256 else { return }
        var entries = read(store).filter { $0.computer != computer || $0.program != name }
        if mode != .automatic { entries.insert(Entry(computer:computer,program:name,mode:mode),at:0) }
        if let data = try? JSONEncoder().encode(Array(entries.prefix(256))), data.count <= 512_000 { store.set(data,forKey:key) }
    }
}
