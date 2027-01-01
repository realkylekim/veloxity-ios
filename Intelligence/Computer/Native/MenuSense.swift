import Foundation

enum MenuSense {
    private typealias Item = MenuPlan.Item
    private static let reasons:[PartCommand:String] = [
        .undo:"There is nothing to undo.",.redo:"There is nothing to redo.",.paste:"The clipboard is empty.",
        .save:"Everything is saved.",.back:"There is nowhere to go back to.",
        .forward:"There is nowhere to go forward to.",.restore:"There is nothing to restore."
    ]
    private static let extraCommands:Set<PartCommand> = [
        .viewIcons,.viewList,.viewColumns,.viewGallery,.viewCompact,.sort,.sortAscending,.sortDescending,.refresh,.showHidden
    ]
    static func plan(_ groups:[[PartNode]],_ setting:MenuSetting,find:(String)->PartNode?,kids:(String)->Bool,
                     extra:[PartNode] = []) -> MenuPlan {
        let background = setting.role == .files && setting.place == .context(onItem:false)
        let file = setting.role == .files && setting.place == .context(onItem:true)
        var source = groups, seen:Set<String> = [], best:[PartCommand:Item] = [:]
        if background { source.append(extra) }
        var rows:[[Item]] = []
        for (i,group) in source.enumerated() {
            var items:[Item] = []
            for original in group where seen.insert(original.id).inserted {
                let node = find(original.id) ?? original
                guard node.id == original.id, !node.hidden, [.item,.check,.radio,.toggle,.button,.link].contains(node.kind) else { continue }
                if i == groups.count && !inMenu(node,find) { continue }
                let item = describe(node,find,kids)
                if let command = item.command {
                    if i == groups.count && (!extraCommands.contains(command) || best[command] != nil) { continue }
                    if best[command] == nil || best[command]?.off == true && !item.off { best[command] = item }
                } else if i == groups.count { continue }
                items.append(item)
            }
            if !items.isEmpty { rows.append(items) }
        }
        var plan = MenuPlan()
        rows = rows.map { $0.filter { item in item.command.map { best[$0]?.id == item.id } ?? true } }
        let filtered = rows.map { group in
            group.filter { item in
                if !item.off || item.reason != nil { return true }
                if setting.chosen == 0 && item.command?.needsChoice == true {
                    plan.hint = setting.role == .files ? "Choose something first to cut, copy, rename or delete it." : "Select something first to cut or copy it."
                }
                return false
            }
        }
        if !filtered.allSatisfy(\.isEmpty) { rows = filtered }
        else { plan.hint = nil }

        let quick = shortcuts(setting,best)
        if quick.count >= 3 { plan.quick = quick }
        let used = Set(plan.quick.map(\.id))
        var danger:[Item] = []
        rows = rows.map { group in
            group.filter {
                if used.contains($0.id) { return false }
                if $0.danger { danger.append($0); return false }
                return true
            }
        }.filter { !$0.isEmpty }
        if background || file { rows = ordered(rows,background:background) }
        // Fold one-item sections into a neighbour without crossing the destructive boundary.
        for group in rows {
            if let last = plan.groups.indices.last, group.count == 1 || plan.groups[last].count == 1 {
                plan.groups[last] += group
            } else { plan.groups.append(group) }
        }
        if !danger.isEmpty { plan.groups.append(danger) }
        return plan
    }
    // The caller can supply all the window's toggles, including ones in the document.
    private static func inMenu(_ node:PartNode,_ find:(String)->PartNode?) -> Bool {
        var parent = node.parent
        for _ in 0..<64 {
            guard let id = parent, let part = find(id) else { return node.kind == .item || node.parent == nil }
            if part.kind == .menubar || part.kind == .menu { return true }
            parent = part.parent
        }
        return false
    }
    private static func describe(_ node:PartNode,_ find:(String)->PartNode?,_ kids:(String)->Bool) -> Item {
        let command = CommandSense.read(node), submenu = node.submenu || kids(node.id)
        let mark:MenuPlan.Mark
        if submenu { mark = .open }
        else if node.kind == .radio || node.group != nil { mark = node.v.isOn ? .chosen : .none }
        else if [.check,.toggle].contains(node.kind) || node.v == true || node.v == false { mark = node.v.isOn ? .on : .off }
        else { mark = .none }
        var off = node.off, parent = node.parent
        // Some bridges report a disabled parent only once.
        for _ in 0..<64 {
            guard !off, let id = parent, let ancestor = find(id) else { break }
            off = ancestor.off; parent = ancestor.parent
        }
        let label = node.name.isEmpty ? (node.text.isEmpty ? node.tip : node.text) : node.name
        return Item(id:node.id,title:CommandSense.title(label),command:command,icon:CommandSense.glyph(node),
                    keys:keys(node.keys),mark:mark,kids:submenu,danger:node.danger || command?.destroys == true,
                    off:off,reason:off ? command.flatMap { reasons[$0] } : nil)
    }
    private static func shortcuts(_ setting:MenuSetting,_ best:[PartCommand:Item]) -> [Item] {
        guard setting.place != .bar && setting.place != .submenu else { return [] }
        let editing = best[.undo] != nil || best[.redo] != nil || (best[.cut] != nil && best[.copy] != nil && best[.paste] != nil)
        let text = [.editor,.ide,.office,.terminal].contains(setting.role)
            || (editing && setting.role != .files && best[.rename] == nil && best[.properties] == nil && best[.trash] == nil)
        let order:[PartCommand]
        if text { order = [.undo,.redo,.cut,.copy,.paste] }
        else if setting.place == .context(onItem:true) {
            order = [.cut,.copy,.paste,.rename,best[.trash]?.off == false ? .trash : .delete,.share]
        } else { return [] }
        return Array(order.compactMap { best[$0] }.filter { !$0.off && !$0.kids }.prefix(5))
    }
    private static func ordered(_ rows:[[Item]],background:Bool) -> [[Item]] {
        let before:[[PartCommand]] = background
            ? [[.newFolder,.newFile],[.paste],[.sort,.sortAscending,.sortDescending],
               [.viewIcons,.viewList,.viewColumns,.viewGallery,.viewCompact,.showHidden],[.refresh],[.selectAll]]
            : [[.open,.openWith],[.cut,.copy,.paste,.rename,.share],[.copyPath,.link,.compress]]
        var buckets:[PartCommand:[Item]] = [:], rest:[[Item]] = []
        let priority = Set(before.flatMap { $0 } + [.properties])
        for group in rows {
            let other = group.filter { item in
                guard let command = item.command, priority.contains(command) else { return true }
                buckets[command,default:[]].append(item); return false
            }
            if !other.isEmpty { rest.append(other) }
        }
        var result = before.map { group in group.flatMap { buckets[$0] ?? [] } }.filter { !$0.isEmpty }
        result += rest
        if let properties = buckets[.properties] { result.append(properties) }
        return result
    }
    private static let modifiers = ["ctrl":"⌘","control":"⌘","primary":"⌘","cmd":"⌘","command":"⌘",
                                    "alt":"⌥","option":"⌥","shift":"⇧","super":"⌃","meta":"⌃","win":"⌃"]
    private static let special = [
        "return":"↩","enter":"↩","kpenter":"⌤","delete":"⌦","del":"⌦","backspace":"⌫","escape":"⎋","esc":"⎋",
        "tab":"⇥","left":"←","right":"→","up":"↑","down":"↓","home":"↖","end":"↘","pageup":"⇞","pagedown":"⇟",
        "pgup":"⇞","pgdn":"⇟","insert":"Insert","ins":"Insert","prior":"⇞","next":"⇟","space":"␣","plus":"+","minus":"-","equal":"=","comma":",","period":"."
    ]
    static func keys(_ raw:String) -> String {
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        let spelling = text.hasPrefix("<") ? text.replacingOccurrences(of:"<",with:"").replacingOccurrences(of:">",with:"+") : text
        let parts = spelling
            .split(separator:"+",omittingEmptySubsequences:false).map { $0.trimmingCharacters(in:.whitespaces) }
        var flags:Set<String> = []
        for part in parts.dropLast() where !part.isEmpty {
            guard let flag = modifiers[part.lowercased()] else { return text }
            flags.insert(flag)
        }
        let key = text.hasSuffix("+") ? "+" : parts.last ?? ""
        let name = key.lowercased().filter { !$0.isWhitespace && $0 != "_" }
        let symbol = special[name] ?? (key.count == 1 || name.first == "f" && Int(name.dropFirst()) != nil ? key.uppercased() : key)
        return ["⌃","⌥","⇧","⌘"].filter(flags.contains).joined() + symbol
    }
}
