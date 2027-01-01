import SwiftUI
import UIKit

/// A tool of a program, large enough for a finger. It lights up where it is on, and says what it is for when a finger stays.
struct NativeTool:View {
    let state:NativeState, id:String
    @ObservedObject private var box:NativeBox
    @Environment(\.kit) private var kit
    init(_ state:NativeState,_ id:String) { self.state = state; self.id = id; box = state.box(id) }
    var body:some View {
        if let node = state[id], !node.hidden {
            let name = state.title(node), size = state.key(id).flatMap { state.taste.sizes[$0] } ?? .regular
            if node.kind == .entry || node.kind == .search { NativeSearch(state:state,id:id) }
            else if node.kind == .combo || node.kind == .label || node.kind == .spin { NativeControl(state,id).padding(.horizontal,6).fixedSize() }
            else if node.submenu || node.kind == .item && !state.program.tree.children(of:id).isEmpty { KitMenuButton(name:name) { await NativeMenus.load(state,id,title:"") } label:{ face(node,name,size,false) } }
            else {
                let on = node.kind != .button && state.program.value(id).isOn
                Button { TouchFeedback.shared.play(.detent); node.kind == .toggle || node.kind == .check ? state.program.set(id,.flag(!on)) : state.program.press(id) } label:{ face(node,name,size,on) }
                    .buttonStyle(KitPressing()).disabled(node.off).modifier(KitTip(text:state.icon(node) == nil && !told(node) ? "" : name + (node.keys.isEmpty ? "" : "   " + MenuSense.keys(node.keys)))).accessibilityLabel(name).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
    /// It has no name, only a sentence about what it does. That belongs into its hint, and a drawing in its place.
    private func told(_ node:PartNode) -> Bool { node.name.isEmpty && node.text.isEmpty && !node.tip.isEmpty }
    @ViewBuilder private func face(_ node:PartNode,_ name:String,_ size:ControlTaste.Size,_ on:Bool) -> some View {
        let icon = state.icon(node), wide = max(40,kit.touch - 2) * (size == .small ? 0.86 : size == .large ? 1.3 : 1)
        Group {
            if let icon { HStack(spacing:7) { Mark(name:icon,size:kit.icon * (size == .large ? 1.2 : 1)); if size == .large { Text(name).font(.face(.subheadline)).lineLimit(1).fixedSize() } } }
            else if told(node) { if let image = NativeIcons.composed(name) { Image(uiImage:image) } else { Mark(name:"command.any",size:kit.icon) } }
            else if name.isEmpty { node.icon.isEmpty ? AnyView(Mark(name:"chevron.down",size:15)) : AnyView(NativePicture(state:state,name:node.icon,size:32)) }
            else { Text(name).font(.face(.subheadline)).lineLimit(1).fixedSize() }
        }
        .padding(.horizontal,icon == nil && !told(node) || size == .large ? 11 : 0).frame(minWidth:wide,minHeight:40).foregroundStyle(on ? SheetKit.tint : SheetKit.ink).background { if on { Capsule().fill(SheetKit.tint.opacity(0.15)).padding(2) } }.contentShape(Capsule())
    }
}

/// Looking for something. It is a drop with a glass in it until somebody wants it, and then as wide as there is room. What was
/// looked for before is offered again.
struct NativeSearch:View {
    let state:NativeState, id:String
    @State private var open = false
    @FocusState private var writes:Bool
    @ObservedObject private var box:NativeBox
    @State private var used:[String] = []
    init(state:NativeState,id:String) { self.state = state; self.id = id; box = state.box(id) }
    private var store:String { "computer.native.find." + state.name }
    var body:some View {
        let text = state.program.texts[id]?.text ?? state[id]?.text ?? "", shown = open || !text.isEmpty || state.size.width > 1000
        HStack(spacing:4) {
            Button { open = true; writes = true; TouchFeedback.shared.play(.expand) } label:{ Mark(name:"magnifyingglass",size:18).frame(width:40,height:40) }.buttonStyle(KitPressing()).disabled(shown && writes).accessibilityLabel(ComputerAgent.say("Search"))
            if shown {
                NativeEntry(state:state,id:id).focused($writes).frame(minWidth:130,idealWidth:190,maxWidth:260)
                if !text.isEmpty { Button { state.program.edit(id,from:0,to:text.unicodeScalars.count,put:"") } label:{ Mark(name:"xmark.circle.fill",size:16).foregroundStyle(SheetKit.soft).frame(width:36,height:40) }.buttonStyle(KitPressing()).accessibilityLabel(ComputerAgent.say("Clear")) }
            }
        }
        .background { if shown { Capsule().fill(Kit.fill) } }.overlay { Capsule().strokeBorder(SheetKit.tint,lineWidth:writes ? 2 : 0) }.animation(Kit.spring,value:shown)
        .onChange(of:writes) { _,on in
            if !on { open = false; let word = text.trimmingCharacters(in:.whitespaces); if word.count > 1 { UserDefaults.standard.set(([word] + (UserDefaults.standard.stringArray(forKey:store) ?? []).filter { $0 != word }).prefix(5).map { $0 },forKey:store) } }
            used = on ? UserDefaults.standard.stringArray(forKey:store) ?? [] : []
        }
        .overlay(alignment:.bottomLeading) {
            if writes, text.isEmpty, !used.isEmpty {
                VStack(alignment:.leading,spacing:0) { ForEach(used,id:\.self) { word in Button { state.program.edit(id,from:0,to:0,put:word) } label:{ HStack(spacing:10) { Mark(name:"clock",size:16).foregroundStyle(SheetKit.soft); Text(word).font(.face(.subheadline)).lineLimit(1) }.padding(.horizontal,12).frame(maxWidth:.infinity,minHeight:40,alignment:.leading) }.buttonStyle(KitPressing()) } }
                    .padding(6).frame(width:240).background(SheetKit.plate,in:RoundedRectangle(cornerRadius:20,style:.continuous)).shadow(color:.black.opacity(0.16),radius:18,y:8).alignmentGuide(.bottom) { $0[.top] - 8 }
            }
        }.zIndex(4)
    }
}

/// The menus and tools of a program in one row, in the head of its window. The program's own picture gets the same row when only
/// what surrounds it was changed.
struct NativeStrip:View {
    @ObservedObject var state:NativeState
    var body:some View {
        HStack(spacing:0) {
            if state.editing { NativeArrange(state:state) } else if state.shows == .native, let files = state.files { FilesBar(model:files,state:state) } else {
                // Their names need the room only where no tools have to stand beside them.
                NativeMenuNames(state:state,folded:state.compact || state.profile.collapseMenus || !state.plan.toolbar.isEmpty && state.size.width < 860)
                NativeToolRow(state:state)
                NativeMore(state:state)
                if state.shows == .native { ForEach(state.plan.find.prefix(1),id:\.self) { NativeSearch(state:state,id:$0) } }
            }
        }.environment(\.kit,state.measure).foregroundStyle(SheetKit.ink).tint(SheetKit.tint).accessibilityIdentifier("native.strip")
    }
}
struct NativeToolRow:View {
    @ObservedObject var state:NativeState
    var body:some View {
        ScrollView(.horizontal) {
            HStack(spacing:0) {
                ForEach(Array(state.plan.toolbar.enumerated()),id:\.element) { at,id in
                    // What belongs together in the program stays together, with a little air instead of a line.
                    NativeTool(state,id).padding(.leading,at > 0 && state[id]?.group != state[state.plan.toolbar[at - 1]]?.group ? 8 : 0)
                }
            }.frame(minHeight:44)
        }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize,axes:.horizontal).scrollClipDisabled(false)
            .onGeometryChange(for:CGFloat.self) { $0.size.width } action:{ state.line = $0 }
    }
}
/// The tools there was no room for, and the way to arrange them.
struct NativeMore:View {
    @ObservedObject var state:NativeState
    var body:some View {
        KitMenuButton(name:ComputerAgent.say("More tools")) { page } label:{ Mark(name:"ellipsis",size:20).frame(width:40,height:40) }.accessibilityIdentifier("native.more")
    }
    private var page:KitPage {
        let tools = state.plan.overflow.compactMap { state[$0] }.map { node in KitItem(id:node.id,title:state.title(node),icon:state.icon(node) ?? "command.any",keys:MenuSense.keys(node.keys),mark:node.kind == .toggle || node.kind == .check ? state.program.value(node.id).isOn ? .on : .off : .none,danger:node.danger,off:node.off,act:{ node.kind == .toggle || node.kind == .check ? state.program.set(node.id,.flag(!state.program.value(node.id).isOn)) : state.program.press(node.id) }) }
        let density = KitItem(title:ComputerAgent.say("Density"),icon:"list.compact",page:{ KitPage(groups:[[KitItem(title:ComputerAgent.say("Automatic"),mark:state.taste.density == nil ? .chosen : .none) { state.taste.density = nil }],[(ControlTaste.Density.compact,"Compact"),(.regular,"Regular"),(.expanded,"Roomy")].map { one,name in KitItem(title:ComputerAgent.say(name),mark:state.taste.density == one ? .chosen : .none) { state.taste.density = one } }]) })
        return KitPage(groups:[tools,[density,KitItem(title:ComputerAgent.say("Arrange controls"),icon:"slider.horizontal.3") { withAnimation(Kit.spring) { state.editing = true } }]])
    }
}
