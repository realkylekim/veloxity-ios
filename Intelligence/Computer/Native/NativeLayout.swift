import CoreGraphics
import Foundation

enum NativeFold:Equatable,Sendable { case none, book(x:CGFloat), desk(y:CGFloat) }

/// All references are guest ids. A row or a table describes how to draw a
/// part already assigned to a level. It does not create another copy of it.
struct NativePlan:Equatable,Sendable {
    enum Level:Sendable { case sidebar, content, detail }
    enum Navigation:Equatable,Sendable { case stack([Level]), columns([Level]) }
    struct Command:Equatable,Sendable { let id:String, keys:String, submenu:Bool }
    struct Menu:Equatable,Sendable { let parent:String; var commands:[Command] }
    struct FormRow:Equatable,Sendable { let label:String?, field:String }
    struct Section:Equatable,Sendable { let parent:String, heading:String?; var rows:[FormRow] }
    struct Tabs:Equatable,Sendable { let id:String, pages:[String], asList:Bool }
    struct Table:Equatable,Sendable { let id:String, asRows:Bool, title:Int?, details:[Int] }
    struct Action:Equatable,Sendable { let id:String, isDefault:Bool, cancel:Bool, destructive:Bool }
    var profile = ProgramProfile(role:nil), density = ControlTaste.Density.regular
    var navigation = Navigation.stack([.content])
    var panes:[CGRect] = [], stackedLabels = false, quietStatus = false
    var menus:[Menu] = [], toolbar:[String] = [], overflow:[String] = []
    var sidebar:[String] = [], content:[String] = [], detail:[String] = [], status:[String] = []
    var forms:[Section] = [], tabs:[Tabs] = [], actions:[Action] = [], tables:[Table] = []
    var pageOf:[String:String] = [:], fills:[String] = [], find:[String] = [], pads:[NativePad] = []
}

enum AdaptiveLayoutEngine {
    private struct Place {
        var level = NativePlan.Level.content
        var bar:PartNode.Kind?, page:String?, disabled = false
    }
    static func plan(_ tree:PartTree,size:CGSize,sizeClass:NativeSizeClass,accessibility:Bool = false,
                     fold:NativeFold = .none,program:String = "",dialog:Bool = false,
                     rows:[String:NativeProgram.Rows] = [:],taste:ControlTaste = .init(),profile cached:ProgramProfile? = nil) -> NativePlan {
        let parts = tree.visible, profile = cached ?? ProgramProfile.detect(tree,program:program)
        var plan = NativePlan()
        plan.profile = profile; plan.quietStatus = profile.quietStatus; plan.density = taste.density ?? profile.density
        plan.panes = panes(size,fold)
        let book = plan.panes.count == 2 && plan.panes[1].minX > 0
        let compact = sizeClass == .compact || size.width < (accessibility ? 900 : 640)
        let columns = book || !compact
        let width = plan.panes.map(\.width).min() ?? 0
        let buttons = actionButtons(parts,tree,dialog || profile.role == .wizard)
        var places:[String:Place] = [:], tools:[PartNode] = [], menuItems:[PartNode] = [], groups:[String:Int] = [:]
        var split:[String:NativePlan.Level] = [:], controls:[PartNode] = []
        var containsSidebar:Set<String> = []
        for part in parts.reversed() where part.kind == .sidebar || containsSidebar.contains(part.id) {
            containsSidebar.insert(part.id)
            if let parent = part.parent { containsSidebar.insert(parent) }
        }
        for node in parts {
            let id = node.id
            var place = node.parent.flatMap { places[$0] } ?? Place()
            place.disabled = place.disabled || node.off
            if node.kind == .split {
                let children = tree.children(of:id).filter { tree[$0]?.hidden == false }
                if children.count >= 2 {
                    if containsSidebar.contains(children[0]) || (!containsSidebar.contains(id) && (split.isEmpty || profile.role == .files)) {
                        split[children[0]] = .sidebar
                    }
                    if children.count > 2 { for key in children.dropFirst(2) { split[key] = .detail } }
                    else if place.level == .content, split[children[0]] == nil { split[children[1]] = .detail }
                }
            }
            if let level = split[id] { place.level = level }
            if node.kind == .sidebar { place.level = .sidebar }
            // A notebook can own a scroller or a grid directly as a page.
            if node.kind == .page || tree.parent(of:id)?.kind == .tabs { place.page = id }
            if let page = place.page { plan.pageOf[id] = page }
            switch node.kind {
            case .menubar,.menu: place.bar = .menu
            case .toolbar,.status: place.bar = node.kind
            default: break
            }
            places[id] = place
            if node.kind == .tabs {
                let pages = tree.children(of:id).filter { tree[$0]?.hidden == false }
                let count = max(pages.count,node.opts.count)
                plan.tabs.append(.init(id:id,pages:pages,asList:count > 5 || (accessibility && count > 3)))
            }
            if profile.fills.contains(node.kind) { plan.fills.append(id) }
            if place.bar == .menu {
                let parent = node.parent ?? id
                if node.kind == .separator { groups[parent] = nil; continue }
                if node.kind == .menubar || node.kind == .box { continue }
                if [.item,.check,.radio,.button,.toggle].contains(node.kind), !node.submenu, tree.children(of:id).isEmpty {
                    menuItems.append(node)
                }
                if groups[parent] == nil {
                    groups[parent] = plan.menus.count
                    plan.menus.append(.init(parent:parent,commands:[]))
                }
                if let i = groups[parent] {
                    plan.menus[i].commands.append(.init(id:id,keys:node.keys,submenu:node.submenu || !tree.children(of:id).isEmpty))
                }
                continue
            }
            if place.bar == .toolbar {
                if node.kind.isPressable || node.kind == .other || (node.kind != .separator && node.kind != .toolbar && tree.children(of:id).isEmpty) {
                    tools.append(node)
                }
                continue
            }
            if place.bar == .status { plan.status.append(id); continue }
            if buttons.contains(id) {
                let cancel = node.keys.lowercased() == "escape" || ["gtk-cancel","dialog-cancel","window-close"].contains(icon(node))
                    || ProgramProfile.action(CommandSense.title(node.name)) == "cancel" || CommandSense.read(node) == .close
                plan.actions.append(.init(id:id,isDefault:node.isDefault,cancel:cancel,destructive:node.danger || CommandSense.read(node)?.destroys == true))
                continue
            }
            if profile.findOnTop && node.kind == .search { plan.find.append(id); continue }
            if node.kind.isField || node.kind == .label { controls.append(node) }
            if [.box,.window,.grid,.scroll,.split,.separator].contains(node.kind) { continue }
            switch place.level {
            case .sidebar: plan.sidebar.append(id)
            case .content: plan.content.append(id)
            case .detail: plan.detail.append(id)
            }
        }
        let levels:[NativePlan.Level] = (plan.sidebar.isEmpty ? [] : [.sidebar]) + [.content] + (plan.detail.isEmpty ? [] : [.detail])
        plan.navigation = columns && levels.count > 1 ? .columns(levels) : .stack(levels)
        let contentWidth = columns && !book ? max(0,width - CGFloat(levels.count - 1) * 260) : width
        plan.stackedLabels = accessibility || contentWidth < 360
        let standard:Double = switch plan.density { case .compact: 44; case .regular: 48; case .expanded: 56 }
        let touch = max(accessibility ? 72 : standard,min(96,taste.touch))
        let capacity = max(0,Int(min(width,10_000) / touch) - 2)
        toolbar(tools,menuItems,tree,taste,capacity,&plan)
        plan.pads = NativePad.find(plan.sidebar + plan.content + plan.detail,tree)
        var redundant = redundantLabels(parts,tree)
        let remaining = controls.filter { !redundant.contains($0.id) }
        plan.forms = forms(remaining,&redundant)
        let paired = redundant.union(plan.forms.flatMap { $0.rows.compactMap(\.label) })
        plan.content.removeAll { paired.contains($0) }
        plan.sidebar.removeAll { paired.contains($0) }
        plan.detail.removeAll { paired.contains($0) }
        for node in parts where node.kind.isList {
            plan.tables.append(table(node,width:contentWidth,large:accessibility,rows:rows[node.id]))
        }
        return plan
    }

    private static func panes(_ size:CGSize,_ fold:NativeFold) -> [CGRect] {
        let w = size.width.isFinite ? max(0,size.width) : 0, h = size.height.isFinite ? max(0,size.height) : 0
        switch fold {
        case .book(let x) where x > 0 && x < w:
            return [CGRect(x:0,y:0,width:x,height:h),CGRect(x:x,y:0,width:w-x,height:h)]
        case .desk(let y) where y > 0 && y < h:
            return [CGRect(x:0,y:0,width:w,height:y),CGRect(x:0,y:y,width:w,height:h-y)]
        default: return [CGRect(x:0,y:0,width:w,height:h)]
        }
    }
    private static func icon(_ node:PartNode) -> String {
        let name = node.icon.lowercased()
        return name.hasSuffix("-symbolic") ? String(name.dropLast(9)) : name
    }
    // Rank the controls once, without looking at whether a command happens to be enabled.
    private static func toolbar(_ tools:[PartNode],_ items:[PartNode],_ tree:PartTree,_ taste:ControlTaste,
                                _ capacity:Int,_ plan:inout NativePlan) {
        let preferred = plan.profile.tools, existing = Set((tools + plan.find.compactMap { tree[$0] }).compactMap(CommandSense.read))
        let order = (taste.tools ?? []) + taste.added
        let keys = order.isEmpty && taste.hidden.isEmpty ? [:] : TasteStore.keys(tools + items,tree)
        var ranks:[String:Int] = [:]
        for (i,key) in order.enumerated() where ranks[key] == nil { ranks[key] = i }
        var candidates:[(node:PartNode,command:PartCommand?,rank:Int)] = []
        for (i,node) in (tools + items).enumerated() {
            let command = CommandSense.read(node), key = keys[node.id]
            if let key, taste.hidden.contains(key) { continue }
            let pinned = key.flatMap { ranks[$0] }, profile = command.flatMap { preferred.firstIndex(of:$0) }
            if i >= tools.count && pinned == nil {
                guard let command, profile != nil, !existing.contains(command) else { continue }
            }
            // An overflow menu can press a command but cannot replace a text field.
            let input = [.entry,.search,.spin,.combo,.slider].contains(node.kind)
            let rank = pinned ?? order.count + (input ? 0 : (profile ?? preferred.count) + 1)
            candidates.append((node,command,rank))
        }
        var seen:Set<PartCommand> = [], sorted:[String] = []
        for item in candidates.sorted(by:{ $0.rank < $1.rank }) {
            if let command = item.command, !seen.insert(command).inserted { continue }
            sorted.append(item.node.id)
        }
        let shown = sorted.count > capacity ? max(0,capacity - 1) : capacity
        plan.toolbar = Array(sorted.prefix(shown)); plan.overflow = Array(sorted.dropFirst(shown))
    }

    private static func redundantLabels(_ parts:[PartNode],_ tree:PartTree) -> Set<String> {
        func caption(_ node:PartNode) -> String {
            CommandSense.title(node.name.isEmpty && node.kind == .label ? node.text : node.name)
                .trimmingCharacters(in:CharacterSet(charactersIn:" :：")).lowercased()
        }
        var discard:Set<String> = [], previous:[String:PartNode] = [:]
        func compare(_ label:PartNode,_ other:PartNode) {
            guard label.kind == .label, !label.bold, other.kind.isField || [.page,.tabs,.frame].contains(other.kind)
                    || (other.kind == .label && other.bold) else { return }
            let text = caption(label)
            if !text.isEmpty && text == caption(other) { discard.insert(label.id) }
        }
        for part in parts {
            let parent = part.parent ?? ""
            if let last = previous[parent] { compare(part,last); compare(last,part) }
            if let container = tree[parent] { compare(part,container) }
            previous[parent] = part
        }
        return discard
    }

    private static func actionButtons(_ parts:[PartNode],_ tree:PartTree,_ dialog:Bool) -> Set<String> {
        var groups:[String:[PartNode]] = [:], last:String?
        for node in parts where node.kind == .button {
            guard let parent = node.parent, tree[parent]?.kind != .toolbar else { continue }
            groups[parent,default:[]].append(node); last = parent
        }
        var result:Set<String> = []
        for (parent,buttons) in groups {
            guard buttons.contains(where:{ $0.isDefault || $0.danger || $0.keys.lowercased() == "escape" })
                    || (dialog && last == parent) else { continue }
            result.formUnion(buttons.map(\.id))
        }
        return result
    }

    private static func forms(_ controls:[PartNode],_ redundant:inout Set<String>) -> [NativePlan.Section] {
        var result:[NativePlan.Section] = [], headings:[String:String] = [:], section:[String:Int] = [:]
        var siblings:[String:[PartNode]] = [:], used:Set<String> = []
        for node in controls where node.kind == .label && !node.bold {
            if let id = node.parent { siblings[id,default:[]].append(node) }
        }
        for field in controls {
            guard let parent = field.parent else { continue }
            if field.bold && field.kind == .label { headings[parent] = field.id; section[parent] = nil }
            guard field.kind.isField else { continue }
            let labels = siblings[parent] ?? []
            var best:String?, distance = CGFloat.infinity
            for label in labels where !used.contains(label.id) {
                let score:CGFloat
                if let box = field.rect, let title = label.rect, !box.isEmpty, !title.isEmpty {
                    let sameRow = abs(box.midY - title.midY) <= max(box.height,title.height) * 0.55
                    guard sameRow, title.maxX <= box.minX + 4 || title.minX >= box.maxX - 4 else { continue }
                    score = min(abs(box.minX - title.maxX),abs(title.minX - box.maxX)) + abs(box.midY - title.midY)
                } else if label.at + 1 == field.at || (!label.keys.isEmpty && abs(label.at - field.at) == 1) {
                    score = 0
                } else { continue }
                if score < distance { distance = score; best = label.id }
            }
            if let label = best, let node = labels.first(where:{ $0.id == label }) {
                used.insert(label)
                let title = CommandSense.title(node.text.isEmpty ? node.name : node.text).trimmingCharacters(in:CharacterSet(charactersIn:" :："))
                if !title.isEmpty && title.caseInsensitiveCompare(CommandSense.title(field.name)) == .orderedSame { redundant.insert(label); best = nil }
            }
            if section[parent] == nil {
                section[parent] = result.count
                result.append(.init(parent:parent,heading:headings[parent],rows:[]))
            }
            if let i = section[parent] { result[i].rows.append(.init(label:best,field:field.id)) }
        }
        return result
    }

    private static func table(_ node:PartNode,width:CGFloat,large:Bool,rows:NativeProgram.Rows?) -> NativePlan.Table {
        let columns = node.cols.indices
        let text = columns.filter { node.cols[$0].kind == .text }
        var weights:[Int:Int] = [:]
        if let rows {
            for row in rows.items.values {
                for i in text where i < row.cells.count { weights[i,default:0] += row.cells[i].unicodeScalars.count }
            }
        }
        let title = text.max { weights[$0,default:0] < weights[$1,default:0] } ?? columns.first
        let needed = CGFloat(text.count) * (large ? 196 : 128) + CGFloat(columns.count - text.count) * 48
        return .init(id:node.id,asRows:columns.count > 1 && (needed > width || large),title:title,details:columns.filter { $0 != title })
    }
}
