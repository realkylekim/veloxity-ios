import SwiftUI
import UIKit

/// The menus of a program, thought over anew for a hand. What is in them is asked for when one is opened, and every item presses
/// the same item of the program.
@MainActor enum NativeMenus {
    /// The items below something, in the groups the separators make.
    static func items(_ tree:PartTree,_ parent:String,_ find:(String)->PartNode?) -> [[PartNode]] {
        var groups:[[PartNode]] = [[]]
        func walk(_ id:String) {
            for key in tree.children(of:id) {
                guard let node = find(key), !node.hidden else { continue }
                switch node.kind {
                case .menu,.box: walk(key)
                case .separator: if groups.last?.isEmpty == false { groups.append([]) }
                case .item,.check,.radio,.button,.toggle: groups[groups.count - 1].append(node)
                default: break
                }
            }
        }
        walk(parent); return groups.filter { !$0.isEmpty }
    }
    private static func deep(_ state:NativeState,_ id:String) -> Bool { !items(state.tree(id),id) { state[$0] }.isEmpty }
    private static func page(_ state:NativeState,_ groups:[[PartNode]],_ place:MenuSetting.Place,title:String = "") -> KitPage {
        let chosen = state.chosen, spare = place == .context(onItem:false) ? state.program.tree.visible.filter { $0.kind == .item || $0.kind == .check || $0.kind == .radio } : []
        let plan = MenuSense.plan(groups,MenuSetting(place:place,role:state.role,chosen:chosen),find:{ state[$0] },kids:{ deep(state,$0) },extra:spare)
        func item(_ one:MenuPlan.Item) -> KitItem {
            var made = KitItem(id:one.id,title:one.title,icon:one.icon,keys:one.keys,mark:one.mark == .on ? .on : one.mark == .off ? .off : one.mark == .chosen ? .chosen : .none,danger:one.danger,off:one.off,note:one.reason.map { ComputerAgent.say($0) })
            // One of several choices is told by its name and the check mark. A picture for each would say nothing.
            if state[one.id]?.group != nil, made.icon == "command.any" || made.icon == "circle.inset.filled" { made.icon = nil } else { dress(&made,one.title,one.kids) }
            if let key = state.key(one.id) { if let name = state.taste.names[key] { made.title = name }; if let icon = state.taste.icons[key] { made.icon = icon; made.picture = nil } }
            if one.kids { made.page = { [weak state] in guard let state else { return KitPage() }; return await load(state,one.id,title:one.title) } }
            else { made.act = { [weak state] in state?.program.press(one.id) } }
            return made
        }
        let hidden = { (one:MenuPlan.Item) in state.key(one.id).map { state.taste.hidden.contains($0) } ?? false }
        return KitPage(title:title,quick:plan.quick.filter { !hidden($0) }.map(item),groups:plan.groups.map { $0.filter { !hidden($0) }.map(item) },hint:plan.hint.map { ComputerAgent.say($0) })
    }
    /// One menu of the row above a program, or one behind an item. Many programs fill a menu only when it is wanted.
    static func load(_ state:NativeState,_ id:String,title:String = "",_ place:MenuSetting.Place? = nil) async -> KitPage {
        state.program.fill(id)
        for turn in 0..<40 {
            if state[id]?.filled != false, deep(state,id) { break }
            try? await Task.sleep(for:.milliseconds(turn == 0 ? 60 : 25))
        }
        return page(state,items(state.tree(id),id) { state[$0] },place ?? (state[id]?.parent.map { state[$0]?.kind == .menubar } == true ? .bar : .submenu),title:title)
    }
    /// All menus behind one button, their names below each other.
    static func all(_ state:NativeState,_ bar:String) -> KitPage {
        KitPage(groups:items(state.program.tree,bar) { state[$0] }.map { group in group.map { node in
            let title = CommandSense.title(node.name)
            var made = KitItem(id:node.id,title:title,icon:CommandSense.glyph(node),page:{ [weak state] in guard let state else { return KitPage() }; return await load(state,node.id,title:title,.bar) })
            dress(&made,title,true); return made
        } })
    }
    /// A command nobody has drawn gets a drawing made from its words, and otherwise the one for any command.
    private static func dress(_ item:inout KitItem,_ title:String,_ leads:Bool) {
        guard item.icon == "command.any" || item.icon == "chevron.right" else { return }
        if let made = NativeIcons.composed(title) { item.picture = made; item.icon = nil } else if leads { item.icon = "list.bullet" }
    }
    /// The menu a program has for something that is held. It opens there too, and what is chosen here is chosen there.
    static func context(_ state:NativeState,onItem:Bool,_ call:@escaping (NativeProgram)->Void) async -> KitPage {
        let old = state.program.contextMenu?.id
        state.asking = true; call(state.program)
        for _ in 0..<80 { try? await Task.sleep(for:.milliseconds(25)); if let menu = state.program.contextMenu, menu.id != old { break } }
        guard let menu = state.program.contextMenu, menu.id != old else { return KitPage(hint:ComputerAgent.say("The app did not open a menu for this.")) }
        return page(state,menu.tree.roots.flatMap { items(menu.tree,$0) { state[$0] } },.context(onItem:onItem))
    }
    static func popup(_ state:NativeState) -> KitPage { state.program.contextMenu.map { menu in page(state,menu.tree.roots.flatMap { items(menu.tree,$0) { state[$0] } },.popup) } ?? KitPage() }

    // MARK: Keys

    static func command(_ text:String) -> (String,UIKeyModifierFlags)? {
        let parts = text.split(separator:"+",omittingEmptySubsequences:false).map { $0.lowercased() }
        guard let last = parts.last, parts.count > 1 || last.hasPrefix("f") else { return nil }
        var flags:UIKeyModifierFlags = []
        for one in parts.dropLast() { switch one { case "ctrl","control","primary": flags.insert(.command); case "shift": flags.insert(.shift); case "alt": flags.insert(.alternate); default: return nil } }
        let keys = ["left":UIKeyCommand.inputLeftArrow,"right":UIKeyCommand.inputRightArrow,"up":UIKeyCommand.inputUpArrow,"down":UIKeyCommand.inputDownArrow,"delete":UIKeyCommand.inputDelete,"home":UIKeyCommand.inputHome,"end":UIKeyCommand.inputEnd,"page_up":UIKeyCommand.inputPageUp,"page_down":UIKeyCommand.inputPageDown,"return":"\r","f1":UIKeyCommand.f1,"f2":UIKeyCommand.f2,"f3":UIKeyCommand.f3,"f4":UIKeyCommand.f4,"f5":UIKeyCommand.f5,"f6":UIKeyCommand.f6,"f7":UIKeyCommand.f7,"f8":UIKeyCommand.f8,"f9":UIKeyCommand.f9,"f10":UIKeyCommand.f10,"f11":UIKeyCommand.f11,"f12":UIKeyCommand.f12]
        if let key = keys[last] { return (key,flags) }
        // Those of the system stay with the system.
        guard last.count == 1, !(flags == .command && ["q","h","c","v","x","a","z"].contains(last)) else { return nil }
        return (last,flags)
    }
}

/// The menus above a program: one button where there is little room, their names in a row where there is more.
struct NativeMenuNames:View {
    @ObservedObject var state:NativeState
    let folded:Bool
    var body:some View {
        ForEach(state.bars,id:\.self) { bar in
            if folded {
                KitMenuButton(name:ComputerAgent.say("Menus")) { NativeMenus.all(state,bar) } label:{ Mark(name:"line.3.horizontal",size:19).frame(width:44,height:44) }.accessibilityIdentifier("native.menu")
            } else {
                ForEach(NativeMenus.items(state.program.tree,bar) { state[$0] }.flatMap { $0 }) { node in
                    let name = CommandSense.title(node.name)
                    KitMenuButton(row:bar,name:name) { await NativeMenus.load(state,node.id,.bar) } label:{ Text(name).font(.face(.subheadline)).lineLimit(1).fixedSize().padding(.horizontal,10).frame(minHeight:36) }.accessibilityIdentifier("native.menu")
                }
            }
        }
    }
}
