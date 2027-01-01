import SwiftUI
import UIKit

/// A window of a program, laid out anew for this device. What was beside each other on a desk lies behind each other on a phone,
/// and the tools float where a thumb is.
struct NativePage:View {
    @ObservedObject var state:NativeState
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var searching = false

    private var plan:NativePlan { state.plan }
    var body:some View {
        Group {
            if let chooser = state.chooser { NativeChooser(state:state,id:chooser.id) }
            else if state.dialog { NativeDialog(state:state) }
            else if let files = state.files { FilesDesk(state:state,model:files) }
            else { window }
        }
        .foregroundStyle(SheetKit.ink).tint(SheetKit.tint).background(SheetKit.plate).environment(\.kit,state.measure).scrollEdgeEffectHidden().environment(\.firmGlass,true)
            .overlay(alignment:.top) { NativeTrouble(program:state.program) }
    }
    private var columns:[NativePlan.Level]? { if case .columns(let all) = plan.navigation { all } else { nil } }
    private var low:Bool { state.compact || { if case .desk = state.fold { true } else { false } }() }

    // MARK: A window

    private var window:some View {
        VStack(spacing:0) {
            if !state.headed, !low, hasTools { NativeStrip(state:state).padding(.horizontal,8).frame(minHeight:48) } else if low, !plan.find.isEmpty { find }
            if case .book(let x) = state.fold, let columns, columns.count > 1 {
                HStack(spacing:0) { level(columns[0]).frame(width:x); VStack(spacing:0) { ForEach(columns.dropFirst(),id:\.self) { level($0) } } }
            } else if let columns {
                HStack(spacing:0) {
                    ForEach(columns.filter { $0 != .sidebar || !state.taste.sidebarHidden },id:\.self) { one in
                        level(one).frame(width:one == .sidebar ? min(state.size.width * 0.5,state.taste.sidebar) : nil).background(one == .sidebar ? SheetKit.ink.opacity(0.03) : .clear)
                        if one != columns.last { KitDivider(value:state.taste.sidebar,range:160...420,stops:[200,232,280],set:{ if one == .sidebar { state.taste.sidebar = $0 } },fold:{ if one == .sidebar { withAnimation(Kit.spring) { state.taste.sidebarHidden = true } } }) }
                    }
                }
            } else {
                ZStack {
                    // The level below stays as it is, so that a list is where it was left.
                    level(.content).opacity(state.level == .content ? 1 : 0).allowsHitTesting(state.level == .content).accessibilityHidden(state.level != .content)
                    if state.level != .content { level(state.level).background(SheetKit.plate).transition(still ? .opacity : .move(edge:state.level == .sidebar ? .leading : .trailing)) }
                }
                .animation(still ? .easeOut(duration:0.15) : .spring(response:0.34,dampingFraction:0.92),value:state.level).clipped()
            }
            if !plan.status.isEmpty { NativeStatus(state:state) }
            if !plan.actions.isEmpty { ScrollView(.horizontal) { HStack(spacing:10) { ForEach(plan.actions,id:\.id) { NativeAct(state:state,act:$0) } }.padding(12) }.scrollIndicators(.hidden) }
        }
        .safeAreaInset(edge:.bottom,spacing:0) { if low, !state.headed, hasTools { floating } }
    }
    private var bars:[String] { state.bars }
    private var hasTools:Bool { !bars.isEmpty || !plan.toolbar.isEmpty || !plan.overflow.isEmpty || levels.count > 1 }
    private var levels:[NativePlan.Level] { if case .stack(let all) = plan.navigation { all } else { [] } }

    /// On a phone everything one can press is in one piece of glass at the thumb.
    private var floating:some View {
        HStack(spacing:0) {
            if levels.count > 1 {
                Button { TouchFeedback.shared.play(.tab); state.level = state.level == .content ? levels.contains(.sidebar) ? .sidebar : .detail : .content } label:{ Mark(name:state.level == .content ? "sidebar.leading" : "chevron.backward",size:20).frame(width:44,height:44).contentShape(Rectangle()) }
                    .buttonStyle(KitPressing()).accessibilityLabel(ComputerAgent.say(state.level == .content ? "Show the sidebar" : "Back to the content"))
            }
            if state.editing { NativeArrange(state:state) } else {
                NativeMenuNames(state:state,folded:true)
                NativeToolRow(state:state).fixedSize(horizontal:plan.toolbar.count < 6 && !plan.toolbar.contains { state[$0]?.kind.isField == true },vertical:false)
                NativeMore(state:state)
            }
        }
        .padding(.horizontal,6).padding(.vertical,3).modifier(GlassShape(shape:Capsule())).padding(.horizontal,12).padding(.bottom,8).padding(.top,4).accessibilityIdentifier("native.tools")
    }
    private var find:some View { ForEach(plan.find,id:\.self) { NativeEntry(state:state,id:$0).padding(.horizontal,16).background(Kit.fill,in:Capsule()).padding(.horizontal,12).padding(.vertical,8) } }
    private func level(_ one:NativePlan.Level) -> some View { NativeFlow(state:state,ids:one == .sidebar ? plan.sidebar : one == .content ? plan.content : plan.detail) }
}

/// The controls of one level: what belongs together on a plate, long lists and texts with all the room that is left.
struct NativeFlow:View {
    let state:NativeState, ids:[String]
    enum Block:Identifiable {
        case plate(String,String?,[(label:String?,field:String)]), words(String), big(String), tabs(String), picture(String), pad(NativePad), screen(String)
        var id:String { switch self { case .plate(let id,_,_),.words(let id),.big(let id),.tabs(let id),.picture(let id),.screen(let id): id; case .pad(let pad): pad.id } }
        var isBig:Bool { switch self { case .big: true; case .pad(let pad): pad.isPad; default: false } }
    }
    private var blocks:[Block] {
        var all:[Block] = [], rows:[(label:String?,field:String)] = [], heading:String?, first:String?
        let forms = state.plan.forms, labels = Dictionary(forms.flatMap(\.rows).map { ($0.field,$0.label) },uniquingKeysWith:{ a,_ in a }), taken = Set(forms.compactMap(\.heading))
        func close() { if let first, !rows.isEmpty { all.append(.plate(first,heading,rows)); heading = nil }; rows = []; first = nil }
        func add(_ id:String) { if first == nil { first = id }; rows.append((labels[id].flatMap { $0 }.flatMap { state[$0]?.text }?.trimmingCharacters(in:CharacterSet(charactersIn:": ：")),id)) }
        var group:String?
        let pads = state.plan.pads, keys = Set(state.plan.pads.flatMap { $0.keys.map(\.id) }), counts = state.plan.profile.style == .keypad
        // The first key that comes by brings all the others along.
        var brought = Set<String>()
        for id in ids {
            guard let node = state[id], !state.covered(id) else { continue }
            if keys.contains(id) { if !brought.contains(id), let pad = pads.first(where:{ $0.keys.contains { $0.id == id } }) { close(); all.append(.pad(pad)); brought.formUnion(pad.keys.map(\.id)) }; continue }
            // A calculator keeps fields it does not show. They have no place and no name.
            if counts, node.rect == nil, node.kind != .item { continue }
            if counts, node.kind == .text { close(); all.append(.screen(id)); continue }
            if node.group != group { close(); group = node.group }
            switch node.kind {
            case .list,.table,.tree,.icons,.text: close(); all.append(.big(id))
            case .tabs: close(); if node.opts.count > 1 || state.program.tree.children(of:id).count > 1 { all.append(.tabs(id)) }
            case .frame: close(); heading = node.name.isEmpty ? nil : node.name
            case .label:
                let text = node.text.isEmpty ? node.name : node.text
                guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { continue }
                if node.bold || taken.contains(id) { close(); heading = text } else { close(); all.append(.words(id)) }
            case .image: close(); if !node.icon.isEmpty { all.append(.picture(id)) }
            case .page,.sidebar: close()
            case .status,.separator,.box,.window,.grid,.scroll,.split: break
            default: add(id)
            }
        }
        close(); if let heading { all.append(.plate("heading-" + heading,heading,[])) }
        return all
    }
    var body:some View {
        let all = blocks, small = all.filter { !$0.isBig }.count
        if all.contains(where:\.isBig), small <= 3 {
            VStack(spacing:0) { ForEach(all) { one in show(one).padding(one.isBig ? 0 : 12).frame(maxHeight:one.isBig ? .infinity : nil) } }.frame(maxWidth:.infinity,maxHeight:.infinity)
        } else {
            ScrollView { VStack(alignment:.leading,spacing:18) { ForEach(all) { one in show(one).frame(height:one.isBig ? 260 : nil).clipShape(RoundedRectangle(cornerRadius:one.isBig ? SheetKit.corner : 0,style:.continuous)) } }.padding(16).frame(maxWidth:680).frame(maxWidth:.infinity) }.scrollDismissesKeyboard(.interactively)
        }
    }
    @ViewBuilder private func show(_ one:Block) -> some View {
        switch one {
        case .plate(_,let title,let rows):
            VStack(alignment:.leading,spacing:8) {
                if let title { Text(title).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).padding(.leading,16).accessibilityAddTraits(.isHeader) }
                if !rows.isEmpty {
                    VStack(spacing:0) {
                        ForEach(Array(rows.enumerated()),id:\.element.field) { at,row in
                            NativeControl(state,row.field,label:row.label,stacked:state.plan.stackedLabels).padding(.horizontal,16).padding(.vertical,10)
                            if at < rows.count - 1 { PlateLine() }
                        }
                    }.background(SheetKit.ink.opacity(0.05),in:RoundedRectangle(cornerRadius:SheetKit.corner,style:.continuous))
                }
            }
        case .words(let id): NativeControl(state,id).padding(.horizontal,16)
        case .picture(let id),.big(let id): NativeControl(state,id)
        case .tabs(let id): NativeTabs(state:state,id:id)
        case .pad(let pad): NativePadView(state:state,pad:pad)
        case .screen(let id): NativeReading(state:state,id:id)
        }
    }
}

/// The pages of a notebook: tabs of glass for a few, a menu for many.
private struct NativeTabs:View {
    let state:NativeState, id:String
    @ObservedObject private var box:NativeBox
    init(state:NativeState,id:String) { self.state = state; self.id = id; box = state.box(id) }
    var body:some View {
        if let node = state[id] {
            let names = node.opts.isEmpty ? state.program.tree.children(of:id).map { state[$0]?.name ?? "" } : node.opts
            let now = max(0,node.n ?? 0)
            if state.plan.tabs.first(where:{ $0.id == id })?.asList == true { KitDropdown(options:names,chosen:node.n,shown:names.indices.contains(now) ? names[now] : "",name:ComputerAgent.say("Pages")) { state.program.pick(id,$0) } }
            else { KitTabs(titles:names,chosen:now) { state.program.pick(id,$0) } }
        }
    }
}

struct NativeAct:View {
    let state:NativeState, act:NativePlan.Action
    var wide = false
    @ObservedObject private var box:NativeBox
    init(state:NativeState,act:NativePlan.Action,wide:Bool = false) { self.state = state; self.act = act; self.wide = wide; box = state.box(act.id) }
    var body:some View {
        if let node = state[act.id] {
            Button { TouchFeedback.shared.play(act.cancel ? .retract : .confirm); state.program.press(act.id) } label:{
                Text(node.name.isEmpty ? node.tip : node.name).font(.face(.headline)).lineLimit(2).multilineTextAlignment(.center).padding(.horizontal,18).frame(maxWidth:wide ? .infinity : nil,minHeight:50).contentShape(Capsule())
            }.buttonStyle(KitPressing(look:act.destructive ? .danger : act.isDefault ? .main : .soft)).disabled(node.off).keyboardShortcut(act.isDefault ? .defaultAction : act.cancel ? .cancelAction : nil)
        }
    }
}

/// A dialog as a sheet: its question above, its answers below, where a thumb reaches them.
struct NativeDialog:View {
    @ObservedObject var state:NativeState
    var body:some View {
        VStack(spacing:0) {
            NativeFlow(state:state,ids:state.plan.sidebar + state.plan.content + state.plan.detail)
            if !state.plan.actions.isEmpty {
                // What the program meant to be pressed comes first. Many answers stand below each other.
                let all = state.plan.actions.sorted { ($0.isDefault ? 0 : $0.cancel ? 2 : 1) < ($1.isDefault ? 0 : $1.cancel ? 2 : 1) }, many = all.count > 2 || all.contains { (state[$0.id]?.name.count ?? 0) > 16 }
                (many ? AnyLayout(VStackLayout(spacing:8)) : AnyLayout(HStackLayout(spacing:10))) { ForEach(many ? all : all.reversed(),id:\.id) { NativeAct(state:state,act:$0,wide:true) } }.padding(16).frame(maxWidth:680)
            }
        }
    }
}

/// What a program says at the bottom of its window. Each part can be taken along.
struct NativeStatus:View {
    @ObservedObject var state:NativeState
    var body:some View {
        let all = state.plan.status.compactMap { state[$0] }.map { $0.text.isEmpty ? $0.name : $0.text }.filter { !$0.isEmpty }
        if !all.isEmpty {
            ScrollView(.horizontal) { HStack(spacing:4) { ForEach(all,id:\.self) { text in
                KitMenuButton(name:text) { KitPage(groups:[[KitItem(title:ComputerAgent.say("Copy text"),icon:"doc.on.doc") { UIPasteboard.general.string = text }]]) } label:{ Text(text).font(.face(.caption)).foregroundStyle(SheetKit.soft).lineLimit(1).padding(.horizontal,8).frame(minHeight:26) }
            } }.padding(.horizontal,10) }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize,axes:.horizontal).frame(height:30).accessibilityIdentifier("native.status")
        }
    }
}
/// Something was pressed and the program did not do it. That is said where it happened, and what was shown goes back.
struct NativeTrouble:View {
    @ObservedObject var program:NativeProgram
    @State private var shown:String?
    var body:some View {
        Group { if let shown { HStack(spacing:10) { Mark(name:"exclamationmark.circle",size:18).foregroundStyle(.red); Text(shown).font(.face(.footnote)).foregroundStyle(SheetKit.ink).lineLimit(3) }.padding(.horizontal,14).padding(.vertical,10).modifier(GlassShape(shape:RoundedRectangle(cornerRadius:20,style:.continuous))).padding(10).transition(.move(edge:.top).combined(with:.opacity)) } }
            .animation(Kit.spring,value:shown)
            .onChange(of:program.trouble?.time) { _,time in
                guard time != nil else { return }
                shown = program.trouble?.text; TouchFeedback.shared.play(.effortLimit); UIAccessibility.post(notification:.announcement,argument:shown)
                Task { try? await Task.sleep(for:.seconds(4)); if program.trouble?.time == time { shown = nil } }
            }
    }
}
