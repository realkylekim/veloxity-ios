import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The controls of a program while somebody arranges them, in the very place where they stand. They are moved with a finger,
/// pulled out to be put away, and tapped to be changed.
struct NativeArrange:View {
    @ObservedObject var state:NativeState
    @State private var keys:[String] = []
    @State private var held:(key:String,by:CGSize)?
    @State private var opens = false
    @State private var anchor = KitAnchor()
    @Environment(\.layoutDirection) private var way
    @Environment(\.accessibilityReduceMotion) private var still
    private let step:CGFloat = 52
    private func say(_ key:String) -> String { ComputerAgent.say(key) }
    var body:some View {
        HStack(spacing:4) {
            KitMenuButton(name:say("Add a control"),look:.soft) { add } label:{ Mark(name:"plus",size:19).frame(width:40,height:40) }
            ScrollView(.horizontal) { HStack(spacing:0) { ForEach(keys,id:\.self) { chip($0) } }.padding(.horizontal,4).frame(minHeight:44) }.scrollIndicators(.hidden).scrollDisabled(held != nil).scrollClipDisabled()
                // One can be pulled out above and below. To the sides are the buttons.
                .mask { HStack(spacing:0) { edge(.leading); Color.black; edge(.trailing) }.padding(.vertical,-2000) }
            KitMenuButton(name:say("Settings of the controls")) { settings } label:{ Mark(name:"slider.horizontal.3",size:19).frame(width:40,height:40) }.background(KitAnchorView(anchor:anchor))
            Button { TouchFeedback.shared.play(.confirm); withAnimation(Kit.spring) { state.editing = false } } label:{ Text(L10n.string("Done",table:.common)).font(.face(.headline)).padding(.horizontal,14).frame(minHeight:36) }.buttonStyle(KitPressing(look:.main)).accessibilityIdentifier("native.arranged")
        }
        .onAppear { read() }.onChange(of:state.plan.toolbar) { _,_ in if held == nil { read() } }
        .fileImporter(isPresented:$opens,allowedContentTypes:[.json]) { result in
            guard case .success(let url) = result else { return }
            let open = url.startAccessingSecurityScopedResource(); defer { if open { url.stopAccessingSecurityScopedResource() } }
            do { try TasteStore.shared.import(Data(contentsOf:url)); state.taste = TasteStore.shared.load(state.computer,state.name); TouchFeedback.shared.play(.confirm) } catch { tell(say("These settings could not be read. Nothing was changed.")) }
        }
    }
    private func edge(_ side:HorizontalEdge) -> some View { LinearGradient(colors:side == .leading ? [.clear,.black] : [.black,.clear],startPoint:.leading,endPoint:.trailing).frame(width:10) }
    private func read() { withAnimation(Kit.spring) { var seen:Set<String> = []; keys = state.plan.toolbar.compactMap { state.key($0) }.filter { seen.insert($0).inserted } } }
    private func node(_ key:String) -> PartNode? { state.id(key).flatMap { state[$0] } }

    // MARK: One of them

    private func chip(_ key:String) -> some View {
        let on = held?.key == key, node = node(key), sign:CGFloat = way == .rightToLeft ? -1 : 1, out = on && abs(held?.by.height ?? 0) > 64
        return KitMenuButton(name:node.map(state.title) ?? key) { page(key) } label:{
            Group { if let node, let icon = state.icon(node) { Mark(name:icon,size:20) } else { Text(node.map(state.title) ?? "").font(.face(.caption)).lineLimit(1).padding(.horizontal,8) } }
                .frame(minWidth:step - 8,minHeight:40).background(Kit.fill,in:RoundedRectangle(cornerRadius:13,style:.continuous))
        }
        .frame(minWidth:step).scaleEffect(on && !still ? 1.12 : 1).opacity(out ? 0.35 : 1).offset(x:on ? (held?.by.width ?? 0) * sign : 0,y:on ? held?.by.height ?? 0 : 0).zIndex(on ? 1 : 0).shadow(color:.black.opacity(on ? 0.22 : 0),radius:12,y:6)
        .highPriorityGesture(DragGesture(minimumDistance:6,coordinateSpace:.global).onChanged { drag(key,$0.translation,sign) }.onEnded { _ in drop(key) })
        .accessibilityAction(named:Text(say("Move to the front"))) { move(key,-1) }.accessibilityAction(named:Text(say("Move to the back"))) { move(key,1) }.accessibilityAction(named:Text(say("Remove from the tools"))) { remove(key) }
    }
    /// How far it had to go already because the others made room.
    @State private var gone:CGFloat = 0
    private func drag(_ key:String,_ by:CGSize,_ sign:CGFloat) {
        if held == nil { gone = 0; TouchFeedback.shared.play(.traitSnap) }
        guard let at = keys.firstIndex(of:key) else { return }
        let x = by.width * sign - gone, to = min(keys.count - 1,max(0,at + Int((x / step).rounded())))
        if to != at { withAnimation(Kit.spring) { keys.move(fromOffsets:[at],toOffset:to > at ? to + 1 : to) }; gone += CGFloat(to - at) * step; TouchFeedback.shared.play(.traitTick) }
        held = (key,CGSize(width:(by.width * sign - gone) * sign,height:by.height))
    }
    private func drop(_ key:String) {
        let out = abs(held?.by.height ?? 0) > 64
        withAnimation(Kit.spring) { held = nil }
        if out { remove(key) } else { TouchFeedback.shared.play(.settle); state.taste.tools = keys }
    }
    private func move(_ key:String,_ by:Int) { guard let at = keys.firstIndex(of:key), keys.indices.contains(at + by) else { return }; keys.swapAt(at,at + by); state.taste.tools = keys }
    private func remove(_ key:String) { TouchFeedback.shared.play(.traitRelease); withAnimation(Kit.spring) { keys.removeAll { $0 == key } }; state.taste.hidden.insert(key); state.taste.tools = keys }

    private func page(_ key:String) -> KitPage {
        let size = state.taste.sizes[key] ?? .regular, own = state.taste.keys[key]
        return KitPage(title:node(key).map(state.title) ?? "",groups:[[
            KitItem(title:say("Name"),icon:"pencil") { rename(key) },
            KitItem(title:say("Icon"),icon:"paintbrush") { icons(key) },
            KitItem(title:say("Size"),icon:"arrow.up.left.and.arrow.down.right",page:{ KitPage(groups:[[(ControlTaste.Size.small,"Small"),(.regular,"Regular"),(.large,"Large")].map { one,name in KitItem(title:say(name),mark:size == one ? .chosen : .none) { state.taste.sizes[key] = one == .regular ? nil : one } }]) }),
            KitItem(title:say("Keyboard shortcut"),icon:"keyboard",keys:own.map(MenuSense.keys) ?? "") { shortcut(key) }
        ],[KitItem(title:say("Remove from the tools"),icon:"minus.circle",danger:true) { remove(key) }]])
    }

    // MARK: What there is besides

    /// Everything the program can do that is not among its tools yet, under the menu it comes from.
    private var add:KitPage {
        let tree = state.program.tree, there = Set(keys)
        func head(_ id:String) -> String { var at = tree.parent(of:id), name = ""; while let one = at { if one.kind == .item, !one.name.isEmpty { name = one.name }; at = tree.parent(of:one.id) }; return CommandSense.title(name) }
        var rest = state.plan.overflow.compactMap { state[$0] }, seen = Set(rest.map(\.id)), groups:[(String,[KitItem])] = []
        for (key,_) in state.taste.hidden.map({ ($0,0) }) { if let node = node(key), seen.insert(node.id).inserted { rest.append(node) } }
        func item(_ node:PartNode) -> KitItem? { guard let key = state.key(node.id), !there.contains(key) else { return nil }; return KitItem(title:state.title(node),icon:state.icon(node) ?? "command.any") { state.taste.hidden.remove(key); state.taste.tools = keys + [key]; withAnimation(Kit.spring) { keys.append(key) } } }
        let first = rest.compactMap(item); if !first.isEmpty { groups.append(("",first)) }
        for node in tree.visible where node.kind == .item && !node.name.isEmpty && !node.submenu && tree.children(of:node.id).isEmpty && !seen.contains(node.id) {
            guard let made = item(node) else { continue }
            let name = head(node.id); if let at = groups.firstIndex(where:{ $0.0 == name }) { groups[at].1.append(made) } else { groups.append((name,[made])) }
        }
        let menus = groups.filter { !$0.0.isEmpty }.map { name,all in KitItem(title:name,icon:"line.3.horizontal",page:{ KitPage(groups:[all]) }) }
        return KitPage(groups:[first,menus].filter { !$0.isEmpty },hint:first.isEmpty && menus.isEmpty ? say("Open the menus of the app once, then what is in them can be added here.") : nil)
    }
    private var settings:KitPage {
        func gesture(_ name:String,_ icon:String,_ path:WritableKeyPath<ControlTaste,String?>) -> KitItem {
            let now = state.taste[keyPath:path]
            return KitItem(title:say(name),icon:icon,keys:now.flatMap(node).map(state.title) ?? "",page:{
                let all = (keys + state.plan.overflow.compactMap(state.key)).filter { node($0)?.kind.isField == false }
                return KitPage(groups:[[KitItem(title:say("As usual"),mark:now == nil ? .chosen : .none) { state.taste[keyPath:path] = nil }],all.compactMap { key in node(key).map { KitItem(title:state.title($0),icon:state.icon($0) ?? "command.any",mark:now == key ? .chosen : .none) { state.taste[keyPath:path] = key } } }])
            })
        }
        let density = KitItem(title:say("Density"),icon:"list.compact",page:{ KitPage(groups:[[KitItem(title:say("Automatic"),mark:state.taste.density == nil ? .chosen : .none) { state.taste.density = nil }],[(ControlTaste.Density.compact,"Compact"),(.regular,"Regular"),(.expanded,"Roomy")].map { one,name in KitItem(title:say(name),mark:state.taste.density == one ? .chosen : .none) { state.taste.density = one } }]) })
        let touch = KitItem(title:say("Touch area"),icon:"hand.tap",keys:"\(Int(state.taste.touch))",page:{ KitPage(groups:[[36,40,44,50,58,68].map { size in KitItem(title:"\(size) pt",mark:Int(state.taste.touch) == size ? .chosen : .none) { state.taste.touch = Double(size) } }]) })
        return KitPage(groups:[[density,touch],[gesture("Touch and hold a line","hand.tap",\.hold),gesture("Double tap a line","hand.tap",\.twice),gesture("Swipe a line to the right","arrow.right",\.swipeLeading),gesture("Swipe a line to the left","arrow.left",\.swipeTrailing)],
            [KitItem(title:say("Export the settings"),icon:"square.and.arrow.up") { export() },KitItem(title:say("Import settings"),icon:"square.and.arrow.down") { opens = true }],
            [KitItem(title:say("Back to how it was"),icon:"arrow.counterclockwise",danger:true,off:state.taste.isUsual,note:state.taste.isUsual ? say("Nothing was changed yet.") : nil) { state.taste = ControlTaste(); read() }]])
    }

    // MARK: Changing one

    private func rename(_ key:String) {
        guard let window = anchor.view?.window else { return }
        KitAsk.open(window,title:say("Name"),text:"",field:node(key).map(state.title) ?? "",answers:[.init(title:say("Save"),look:.main,said:{ text in let name = text.trimmingCharacters(in:.whitespaces); state.taste.names[key] = name.isEmpty ? nil : String(name.prefix(60)) }),.init(title:say("Name from the app")) { state.taste.names[key] = nil },.init(title:L10n.string("Cancel",table:.common))],style:style)
    }
    private var style:UIUserInterfaceStyle { anchor.view?.traitCollection.userInterfaceStyle ?? .unspecified }
    private static let drawings:[String] = { var seen:Set<String> = []; return PartCommand.allCases.map(\.glyph).filter { seen.insert($0).inserted } }()
    private func icons(_ key:String) {
        guard let view = anchor.view else { return }
        let now = node(key).flatMap(state.icon)
        KitPop.open(view,view.bounds,width:324) { close in
            ScrollView { LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:4),count:6),spacing:4) {
                Button { state.taste.icons[key] = nil; close() } label:{ Mark(name:"arrow.counterclockwise",size:20).frame(maxWidth:.infinity,minHeight:46) }.buttonStyle(KitPressing(look:.soft)).accessibilityLabel(say("As usual"))
                ForEach(Self.drawings,id:\.self) { one in Button { state.taste.icons[key] = one; TouchFeedback.shared.play(.traitSnap); close() } label:{ Mark(name:one,size:21).frame(maxWidth:.infinity,minHeight:46) }.buttonStyle(KitPressing(look:one == now ? .main : .plain)).accessibilityLabel(one.replacingOccurrences(of:".",with:" ")) }
            }.padding(14) }.frame(height:340)
        }
    }
    private func shortcut(_ key:String) {
        guard let view = anchor.view else { return }
        KitPop.open(view,view.bounds,width:300) { close in ShortcutPick(now:state.taste.keys[key] ?? "") { state.taste.keys[key] = $0; close() } }
    }
    private func tell(_ text:String) { if let window = anchor.view?.window { KitAsk.open(window,title:text,text:"",answers:[.init(title:L10n.string("Close",table:.common),look:.main)],style:style) } }
    private func export() {
        let file = FileManager.default.temporaryDirectory.appending(path:"Controls.json")
        do { try TasteStore.shared.export().write(to:file,options:.atomic) } catch { tell(error.localizedDescription); return }
        guard let top = NativeMount.top(), let view = anchor.view else { return }
        let sheet = UIActivityViewController(activityItems:[file],applicationActivities:nil); sheet.popoverPresentationController?.sourceView = view; sheet.popoverPresentationController?.sourceRect = view.bounds; top.present(sheet,animated:true)
    }
}

/// Keys that press a control. They are picked by hand, so it works without a keyboard as well.
private struct ShortcutPick:View {
    @State var flags:Set<String> = ["ctrl"]
    @State var letter = ""
    @FocusState private var writes:Bool
    let had:Bool, done:(String?)->Void
    init(now:String,done:@escaping (String?)->Void) {
        self.done = done; had = !now.isEmpty
        if !now.isEmpty { let parts = now.split(separator:"+").map(String.init); _flags = State(initialValue:Set(parts.dropLast())); _letter = State(initialValue:(parts.last ?? "").uppercased()) }
    }
    private var text:String { (["ctrl","alt","shift"].filter(flags.contains) + [letter.lowercased()]).joined(separator:"+") }
    private var good:Bool { letter.count == 1 && !flags.isEmpty && NativeMenus.command(text) != nil }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text(ComputerAgent.say("Keyboard shortcut")).font(.face(.headline))
            HStack(spacing:8) {
                ForEach([("ctrl","⌘"),("alt","⌥"),("shift","⇧")],id:\.0) { one,sign in Button { TouchFeedback.shared.play(.traitTick); if flags.remove(one) == nil { flags.insert(one) } } label:{ Text(sign).font(.face(.title3)).frame(width:46,height:46) }.buttonStyle(KitPressing(look:flags.contains(one) ? .main : .soft)).accessibilityAddTraits(flags.contains(one) ? .isSelected : []) }
                TextField("K",text:$letter).font(.face(.title3)).multilineTextAlignment(.center).autocorrectionDisabled().textInputAutocapitalization(.characters).focused($writes).frame(maxWidth:.infinity,minHeight:46).modifier(KitWell(focus:writes)).onChange(of:letter) { _,next in if next.count > 1 { letter = String(next.suffix(1)).uppercased() } }
            }
            if !letter.isEmpty, !good { Text(ComputerAgent.say("These keys already have a use. Choose others.")).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }
            HStack(spacing:8) {
                if had { Button { done(nil) } label:{ Text(ComputerAgent.say("Remove")).font(.face(.headline)).frame(maxWidth:.infinity,minHeight:44) }.buttonStyle(KitPressing(look:.soft)) }
                Button { done(text) } label:{ Text(ComputerAgent.say("Save")).font(.face(.headline)).frame(maxWidth:.infinity,minHeight:44) }.buttonStyle(KitPressing(look:.main)).disabled(!good)
            }
        }.padding(18).foregroundStyle(SheetKit.ink).onAppear { writes = true }
    }
}
