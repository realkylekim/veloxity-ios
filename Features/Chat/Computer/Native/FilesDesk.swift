import QuickLook
import SwiftUI
import UIKit

/// A file manager of a computer, made for this device.
struct FilesDesk:View {
    @ObservedObject var state:NativeState
    @ObservedObject var model:FilesModel
    @Environment(\.kit) private var kit
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.layoutDirection) private var way
    @State private var pulled:CGFloat = 0
    static func can(_ session:ComputerSession) -> Bool { session.link is LinuxLink }
    private var narrow:Bool { state.size.width < 620 }

    var body:some View {
        HStack(spacing:0) {
            if !narrow, !state.taste.sidebarHidden {
                FilesPlaces(model:model) {}.frame(width:min(state.size.width * 0.42,state.taste.sidebar)).background(SheetKit.ink.opacity(0.03)).transition(still ? .opacity : .move(edge:.leading).combined(with:.opacity))
                KitDivider(value:state.taste.sidebar,range:170...400,stops:[200,232,280],set:{ state.taste.sidebar = $0 },fold:{ withAnimation(Kit.spring) { state.taste.sidebarHidden = true } })
            }
            VStack(spacing:0) {
                if narrow || !state.headed { FilesPath(model:model,state:state,narrow:narrow).padding(.horizontal,8).frame(minHeight:46) }
                files.frame(maxWidth:.infinity,maxHeight:.infinity).offset(x:pulled).overlay(alignment:.leading) { if pulled > 4 { Mark(name:"chevron.backward",size:20).padding(12).modifier(GlassShape(shape:Circle())).scaleEffect(min(1,pulled / 60)).opacity(min(1,pulled / 60)).padding(.leading,8) } }.gesture(swipe)
                    .overlay(alignment:.bottom) { low }
            }
        }
        .overlay(alignment:.leading) {
            if narrow, state.level == .sidebar {
                ZStack(alignment:.leading) {
                    Color.black.opacity(0.22).contentShape(Rectangle()).onTapGesture { state.level = .content }.transition(.opacity)
                    FilesPlaces(model:model) { state.level = .content }.frame(width:min(300,state.size.width * 0.8)).background(SheetKit.paper).clipShape(UnevenRoundedRectangle(bottomTrailingRadius:24,topTrailingRadius:24,style:.continuous)).shadow(color:.black.opacity(0.2),radius:24).transition(still ? .opacity : .move(edge:.leading))
                }
            }
        }
        .animation(still ? .easeOut(duration:0.15) : Kit.spring,value:state.level).animation(still ? nil : Kit.spring,value:state.taste.sidebarHidden)
        .onAppear { model.begin() }
        .quickLookPreview($model.previewing)
    }
    /// A pull from the edge goes back, as anywhere else on this device.
    private var swipe:some Gesture {
        DragGesture(minimumDistance:18,coordinateSpace:.local).onChanged { drag in
            let sign:CGFloat = way == .rightToLeft ? -1 : 1, from = way == .rightToLeft ? state.size.width - drag.startLocation.x : drag.startLocation.x
            guard from < 36, !model.past.isEmpty else { return }; pulled = max(0,drag.translation.width * sign) * 0.5
        }.onEnded { drag in let go = pulled > 46; withAnimation(Kit.spring) { pulled = 0 }; if go { TouchFeedback.shared.play(.retract); model.back() } }
    }

    // MARK: The files

    @ViewBuilder private var files:some View {
        if let problem = model.problem { FilesEmpty(icon:problem.kind == .denied ? "lock" : problem.kind == .unsupported ? "network" : problem.kind == .offline ? "wifi.slash" : "exclamationmark.triangle",title:problem.errorDescription ?? "",act:ComputerAgent.say(model.past.isEmpty ? "Go to the home folder" : "Go back"),go:{ model.past.isEmpty ? model.go(.folder(model.home)) : model.back() },again:{ model.read() }) }
        else if model.items.isEmpty, model.loading { FilesWaiting(grid:model.view == .grid) }
        else if model.items.isEmpty { empty }
        else {
            switch model.view {
            case .grid,.list: board(model.view,model.items)
            case .columns: FilesColumns(model:model,wide:state.size.width)
            case .gallery: VStack(spacing:0) { FilesLarge(model:model); board(.gallery,model.items).frame(height:kit.tile + 34) }.padding(.bottom,narrow ? 74 : 10)
            }
        }
    }
    private func board(_ view:FilesModel.View,_ items:[GuestItem]) -> some View { FilesBoard(model:model,view:view,items:items,kit:kit,chosen:model.chosen) }
    @ViewBuilder private var empty:some View {
        if !model.words.isEmpty { if model.searching { FilesWaiting(grid:false) } else { FilesEmpty(icon:"magnifyingglass",title:String(format:ComputerAgent.say("Nothing is called “%@” here"),model.words),act:ComputerAgent.say("Clear the search"),go:{ model.words = "" }) } }
        else {
            switch model.place {
            case .trash: FilesEmpty(icon:"trash",title:ComputerAgent.say("The trash is empty."))
            case .recent: FilesEmpty(icon:"clock.arrow.circlepath",title:ComputerAgent.say("No file was opened lately."))
            case .applications: FilesEmpty(icon:"square.grid.2x2",title:ComputerAgent.say("No apps are installed."))
            // The board lies under it, so a finger that stays has its menu here too and files can be dropped.
            default: ZStack { board(model.view == .list ? .list : .grid,[]); FilesEmpty(icon:"folder",title:ComputerAgent.say("This folder is empty."),act:ComputerAgent.say("New folder"),go:{ model.make(folder:true) }) }
            }
        }
    }

    // MARK: At the thumb

    private var low:some View {
        VStack(spacing:8) {
            if let work = model.work { HStack(spacing:12) { Text(work.text).font(.face(.footnote)).lineLimit(1); KitProgress(share:work.share > 0 ? work.share : nil).frame(width:120) }.padding(.horizontal,18).frame(minHeight:42).modifier(GlassShape(shape:Capsule())).transition(.move(edge:.bottom).combined(with:.opacity)) }
            if let said = model.said { HStack(spacing:10) { Mark(name:"exclamationmark.circle",size:18).foregroundStyle(.red); Text(said).font(.face(.footnote)).lineLimit(4); Button { model.said = nil } label:{ Mark(name:"xmark",size:13).frame(width:36,height:36) }.buttonStyle(KitPressing()).accessibilityLabel(L10n.string("Close",table:.common)) }.padding(.leading,16).padding(.trailing,4).frame(minHeight:44).modifier(GlassShape(shape:RoundedRectangle(cornerRadius:22,style:.continuous))).transition(.move(edge:.bottom).combined(with:.opacity)) }
            if model.picking { picked } else if narrow { thumb }
        }.padding(.horizontal,12).padding(.bottom,10).padding(.leading,state.clear.leading).padding(.trailing,state.clear.trailing).frame(maxWidth:.infinity).background(alignment:.bottom) { if narrow || model.picking { KitFade(high:86) } }.animation(Kit.spring,value:model.picking).animation(Kit.spring,value:model.work?.text).animation(Kit.spring,value:model.said)
    }
    private func tool(_ icon:String,_ name:String,_ off:Bool = false,_ act:@escaping ()->Void) -> some View { Button { TouchFeedback.shared.play(.detent); act() } label:{ Mark(name:icon,size:20).frame(width:46,height:46) }.buttonStyle(KitPressing()).disabled(off).accessibilityLabel(ComputerAgent.say(name)) }
    private var thumb:some View {
        HStack(spacing:0) {
            tool("sidebar.leading","Show the sidebar") { state.level = .sidebar }
            tool("chevron.backward","Back",model.past.isEmpty) { model.back() }
            KitMenuButton(name:ComputerAgent.say("Add")) { FilesMenu.blank(model) } label:{ Mark(name:"plus",size:22).frame(width:52,height:46) }
            tool("checkmark.circle","Select") { model.picking = true; model.chosen = [] }
            FilesMore(state:state,model:model)
        }.padding(.horizontal,4).modifier(GlassShape(shape:Capsule())).accessibilityIdentifier("files.tools")
    }
    private var picked:some View {
        let none = model.chosen.isEmpty, trash = model.place == .trash
        return HStack(spacing:0) {
            if trash { tool("trash.restore","Put back",none) { model.restore(); model.picking = false } }
            else { tool("doc.on.doc","Copy",none) { model.hold(cut:false) }; tool("scissors","Cut",none || model.folder == nil) { model.hold(cut:true) }; tool("trash","Trash",none) { model.throwAway() } }
            KitMenuButton(name:ComputerAgent.say("More")) { FilesMenu.page(model) } label:{ Mark(name:"ellipsis",size:20).frame(width:46,height:46) }
            Button { model.picking = false; model.chosen = [] } label:{ Text(L10n.string("Done",table:.common)).font(.face(.headline)).lineLimit(1).fixedSize().padding(.horizontal,14).frame(minHeight:38) }.buttonStyle(KitPressing(look:.main)).padding(.leading,4).padding(.trailing,4)
        }.padding(.leading,4).modifier(GlassShape(shape:Capsule())).transition(.move(edge:.bottom).combined(with:.opacity))
    }
}

/// What the program itself can do besides, and how its controls are arranged.
struct FilesMore:View {
    @ObservedObject var state:NativeState
    let model:FilesModel
    var body:some View {
        KitMenuButton(name:ComputerAgent.say("More tools")) {
            let density = KitItem(title:ComputerAgent.say("Density"),icon:"list.compact",page:{ KitPage(groups:[[KitItem(title:ComputerAgent.say("Automatic"),mark:state.taste.density == nil ? .chosen : .none) { state.taste.density = nil }],[(ControlTaste.Density.compact,"Compact"),(.regular,"Regular"),(.expanded,"Roomy")].map { one,name in KitItem(title:ComputerAgent.say(name),mark:state.taste.density == one ? .chosen : .none) { state.taste.density = one } }]) })
            let menus = state.bars.map { bar in KitItem(title:ComputerAgent.say("Menus of the app"),icon:"line.3.horizontal",page:{ NativeMenus.all(state,bar) }) }
            return KitPage(groups:[[FilesMenu.view(model),FilesMenu.sort(model),KitItem(title:ComputerAgent.say("Hidden files"),icon:"eye",mark:model.hidden ? .on : .off) { model.hidden.toggle() }],[density] + menus])
        } label:{ Mark(name:"ellipsis",size:20).frame(width:44,height:44) }.accessibilityIdentifier("native.more")
    }
}

/// The path of a folder, and looking for something in it.
struct FilesPath:View {
    @ObservedObject var model:FilesModel
    let state:NativeState, narrow:Bool
    @State private var open = false
    @FocusState private var writes:Bool
    var body:some View {
        HStack(spacing:4) {
            // While somebody chooses, the line says how many there are and offers all of them.
            if model.picking {
                Text(String(format:ComputerAgent.say("%lld selected"),model.chosen.count)).font(.face(.headline)).monospacedDigit().contentTransition(.numericText()).lineLimit(1).padding(.leading,10).frame(maxWidth:.infinity,alignment:.leading).animation(Kit.quick,value:model.chosen.count)
                Button { TouchFeedback.shared.play(.detent); let every = Set(model.items.map(\.id)); model.chosen = model.chosen == every ? [] : every } label:{ Text(ComputerAgent.say(model.chosen.count == model.items.count && !model.items.isEmpty ? "Select none" : "Select all")).font(.face(.subheadline)).lineLimit(1).padding(.horizontal,12).frame(minHeight:40) }.buttonStyle(KitPressing())
            } else if !(narrow && open) { KitCrumbs(parts:parts).frame(maxWidth:.infinity,alignment:.leading).transition(.opacity) }
            HStack(spacing:0) {
                Button { TouchFeedback.shared.play(.expand); withAnimation(Kit.spring) { open = true }; writes = true } label:{ Mark(name:"magnifyingglass",size:18).frame(width:40,height:40) }.buttonStyle(KitPressing()).accessibilityLabel(ComputerAgent.say("Search"))
                if open {
                    TextField(ComputerAgent.say("Search in this folder"),text:$model.words).font(.face(.body)).autocorrectionDisabled().textInputAutocapitalization(.never).focused($writes).submitLabel(.search).frame(minWidth:120,maxWidth:narrow ? .infinity : 220).accessibilityIdentifier("files.find")
                    Button { model.words = ""; withAnimation(Kit.spring) { open = false }; writes = false } label:{ Mark(name:"xmark.circle.fill",size:16).foregroundStyle(SheetKit.soft).frame(width:38,height:40) }.buttonStyle(KitPressing()).accessibilityLabel(L10n.string("Close",table:.common))
                }
            }.background { if open { Capsule().fill(Kit.fill) } }.overlay { Capsule().strokeBorder(SheetKit.tint,lineWidth:writes ? 2 : 0) }
        }.onChange(of:model.place) { _,_ in open = false }
    }
    private var parts:[KitCrumbs.Part] {
        guard case .folder(let path) = model.place else { return [.init(id:0,title:ComputerAgent.say(model.place.name),icon:FilesPlaces.icon(model.place)) { model.read() }] }
        var all:[(String,String,String?)] = []
        var rest = path
        if path == model.home || path.hasPrefix(model.home + "/") { all.append((ComputerAgent.say("Home"),model.home,"house")); rest = String(path.dropFirst(model.home.count)) } else { all.append((ComputerAgent.say("Computer"),"/","internaldrive")) }
        var at = all[0].1
        for part in rest.split(separator:"/") { at = (at as NSString).appendingPathComponent(String(part)); all.append((String(part),at,nil)) }
        return all.enumerated().map { index,one in .init(id:index,title:one.0,icon:one.2) { model.go(.folder(one.1)) } }
    }
}
/// Everything of a file manager in the head of its window.
struct FilesBar:View {
    @ObservedObject var model:FilesModel
    @ObservedObject var state:NativeState
    private func tool(_ icon:String,_ name:String,_ off:Bool = false,_ act:@escaping ()->Void) -> some View { Button { TouchFeedback.shared.play(.detent); act() } label:{ Mark(name:icon,size:19).frame(width:40,height:40) }.buttonStyle(KitPressing()).disabled(off).modifier(KitTip(text:ComputerAgent.say(name))).accessibilityLabel(ComputerAgent.say(name)) }
    var body:some View {
        HStack(spacing:0) {
            tool("sidebar.leading",state.taste.sidebarHidden ? "Show the sidebar" : "Hide the sidebar") { state.taste.sidebarHidden.toggle() }
            tool("chevron.backward","Back",model.past.isEmpty) { model.back() }
            tool("chevron.forward","Forward",model.next.isEmpty) { model.forward() }
            FilesPath(model:model,state:state,narrow:false).padding(.horizontal,4)
            KitMenuButton(name:ComputerAgent.say("Add")) { FilesMenu.blank(model) } label:{ Mark(name:"plus",size:20).frame(width:40,height:40) }
            KitMenuButton(name:ComputerAgent.say("View")) { KitPage(groups:[FilesMenu.views.map { one,name,icon in KitItem(title:ComputerAgent.say(name),icon:icon,mark:model.view == one ? .chosen : .none) { model.view = one } }]) } label:{ Mark(name:FilesMenu.views.first { $0.0 == model.view }!.2,size:19).frame(width:40,height:40) }
            tool(model.picking ? "checkmark.circle.fill" : "checkmark.circle","Select") { model.picking.toggle(); if !model.picking { model.chosen = [] } }
            FilesMore(state:state,model:model)
        }
    }
}

/// The places beside the files. One drop of color goes to where one is.
struct FilesPlaces:View {
    @ObservedObject var model:FilesModel
    let done:()->Void
    @Namespace private var drop
    @State private var own:[(String,GuestPlace)] = []
    static func icon(_ place:GuestPlace) -> String { switch place { case .applications: "square.grid.2x2"; case .trash: "trash"; case .recent: "clock.arrow.circlepath"; case .network: "network"; case .computer: "internaldrive"; case .folder: "folder" } }
    private static let known = ["Desktop":"desktopcomputer","Documents":"doc.text","Downloads":"arrow.down.to.line","Music":"music.note","Notes":"note","Pictures":"photo","Projects":"chevron.left.forwardslash.chevron.right","Public":"person.2","Shared":"person.2","Templates":"doc.plaintext","Videos":"film"]
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:2) {
                row(ComputerAgent.say("Home"),"house",.folder(model.home)); row(ComputerAgent.say("Recent"),"clock.arrow.circlepath",.recent)
                ForEach(own,id:\.0) { name,place in row(name,Self.known[name] ?? "folder",place) }
                Color.clear.frame(height:6)
                row(ComputerAgent.say("Applications"),"square.grid.2x2",.applications); row(ComputerAgent.say("Computer"),"internaldrive",.computer); row(ComputerAgent.say("Network"),"network",.network); row(ComputerAgent.say("Trash"),"trash",.trash)
                if let usage = model.usage, usage.total > 0 {
                    VStack(alignment:.leading,spacing:8) {
                        KitProgress(share:Double(usage.used) / Double(usage.total))
                        Text(String(format:ComputerAgent.say("%@ free of %@"),FileTools.size(max(0,usage.total - usage.used)),FileTools.size(usage.total))).font(.face(.caption)).foregroundStyle(SheetKit.soft)
                    }.padding(.horizontal,12).padding(.top,8).accessibilityElement(children:.combine)
                }
            }.padding(10)
        }.scrollIndicators(.hidden).animation(Kit.spring,value:model.place)
        .task(id:model.home) { if let all = try? await model.files.list(.folder(model.home)) { own = all.filter { $0.kind == .folder && Self.known[$0.name] != nil }.compactMap { one in one.path.map { (one.name,.folder($0)) } } } }
        .accessibilityIdentifier("files.places")
    }
    private func row(_ title:String,_ icon:String,_ place:GuestPlace) -> some View {
        let on = model.place == place
        return Button { TouchFeedback.shared.play(.tab); model.go(place); done() } label:{
            HStack(spacing:12) { Mark(name:icon,size:19).foregroundStyle(on ? SheetKit.tint : SheetKit.soft).frame(width:24); Text(title).font(.face(.subheadline)).lineLimit(1); Spacer(minLength:0) }.padding(.horizontal,12).frame(minHeight:42)
                .background { if on { RoundedRectangle(cornerRadius:14,style:.continuous).fill(SheetKit.tint.opacity(0.14)).matchedGeometryEffect(id:"drop",in:drop) } }.contentShape(RoundedRectangle(cornerRadius:14,style:.continuous))
        }.buttonStyle(.plain).hoverEffect(.highlight).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Folders beside each other, as deep as one has gone.
private struct FilesColumns:View {
    @ObservedObject var model:FilesModel
    let wide:CGFloat
    @State private var lists:[GuestPlace:[GuestItem]] = [:]
    @Environment(\.kit) private var kit
    var body:some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing:0) {
                    ForEach(Array(model.trail.enumerated()),id:\.element) { at,place in
                        let last = place == model.place
                        FilesBoard(model:model,view:.list,items:last ? model.items : lists[place] ?? [],kit:kit,chosen:last ? model.chosen : next(at),tap:last ? nil : { item in if item.kind == .folder, let path = item.path { model.go(.folder(path)) } else { model.go(place) } })
                            .frame(width:max(210,min(300,wide * 0.46))).id(place)
                        SheetKit.line.opacity(0.7).frame(width:1)
                    }
                }.frame(maxHeight:.infinity)
            }.scrollIndicators(.hidden).onChange(of:model.trail) { _,all in withAnimation(Kit.spring) { reader.scrollTo(all.last,anchor:.trailing) } }
        }
        .task(id:model.trail) { for place in model.trail.dropLast() where lists[place] == nil { if let all = try? await model.files.list(place) { lists[place] = GuestItem.sorted(all.filter { model.hidden || !$0.hidden },by:model.sort,ascending:model.rising) } } }
    }
    private func next(_ at:Int) -> Set<String> { guard at + 1 < model.trail.count, case .folder(let path) = model.trail[at + 1] else { return [] }; return Set((lists[model.trail[at]] ?? []).filter { $0.path == path }.map(\.id)) }
}
/// One file, as large as there is room.
private struct FilesLarge:View {
    @ObservedObject var model:FilesModel
    @State private var image:UIImage?
    @State private var words:String?
    private var item:GuestItem? { model.picked.first ?? model.items.first }
    var body:some View {
        VStack(spacing:14) {
            if let item {
                Group {
                    if let words { ScrollView { Text(words).font(.system(.footnote,design:.monospaced)).frame(maxWidth:.infinity,alignment:.leading).padding(18) }.frame(maxWidth:520).background(Kit.fill,in:RoundedRectangle(cornerRadius:20,style:.continuous)) }
                    else { Image(uiImage:image ?? FileArt.image(item,180)).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:image == nil ? 0 : 16,style:.continuous)).frame(maxWidth:image == nil ? 180 : .infinity) }
                }.frame(maxHeight:.infinity).id(item.id).transition(.opacity)
                VStack(spacing:3) { Text(item.name).font(.face(.headline)).lineLimit(2).multilineTextAlignment(.center); if item.kind == .file { Text(FileTools.size(item.size)).font(.face(.footnote)).foregroundStyle(SheetKit.soft) } }
                Button { model.open(item) } label:{ Text(ComputerAgent.say("Open")).font(.face(.headline)).padding(.horizontal,26).frame(minHeight:44) }.buttonStyle(KitPressing(look:.soft))
            }
        }.padding(20).frame(maxWidth:.infinity,maxHeight:.infinity).animation(.easeOut(duration:0.18),value:item?.id)
        .task(id:item?.id) { image = nil; words = nil; guard let item else { return }; if let data = await model.files.thumbnail(item,pixels:1200) { image = UIImage(data:data) } else if item.mime.hasPrefix("text/") { words = try? await model.files.preview(item) } }
    }
}
struct FilesEmpty:View {
    let icon:String, title:String
    var act = "", go:(()->Void)? = nil, again:(()->Void)? = nil
    var body:some View {
        VStack(spacing:16) {
            Mark(name:icon,size:38).foregroundStyle(SheetKit.soft).allowsHitTesting(false)
            Text(title).font(.face(.body)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.center).frame(maxWidth:340).allowsHitTesting(false)
            HStack(spacing:10) {
                if let go { Button(action:go) { Text(act).font(.face(.headline)).padding(.horizontal,20).frame(minHeight:44) }.buttonStyle(KitPressing(look:.soft)) }
                if let again { Button(action:again) { Text(ComputerAgent.say("Try again")).font(.face(.headline)).padding(.horizontal,20).frame(minHeight:44) }.buttonStyle(KitPressing(look:.soft)) }
            }
        }.padding(28).frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}
/// The shape of what is about to be there.
private struct FilesWaiting:View {
    let grid:Bool
    @State private var on = false
    @Environment(\.kit) private var kit
    /// It takes the room there is and never asks for more, or it would push the window's own controls out of it.
    var body:some View { Color.clear.overlay(alignment:.top) { shape }.clipped() }
    private var shape:some View {
        Group {
            if grid { LazyVGrid(columns:[GridItem(.adaptive(minimum:kit.tile),spacing:kit.gap)],spacing:kit.gap) { ForEach(0..<12,id:\.self) { _ in VStack(spacing:8) { RoundedRectangle(cornerRadius:14,style:.continuous).fill(Kit.fill).frame(width:kit.tile * 0.56,height:kit.tile * 0.5); Capsule().fill(Kit.fill).frame(width:kit.tile * 0.6,height:9) }.frame(height:kit.tile) } } }
            else { VStack(spacing:0) { ForEach(0..<9,id:\.self) { at in HStack(spacing:12) { RoundedRectangle(cornerRadius:8,style:.continuous).fill(Kit.fill).frame(width:30,height:30); Capsule().fill(Kit.fill).frame(width:CGFloat(110 + at * 37 % 90),height:10); Spacer() }.frame(height:kit.hit + 6) } } }
        }.padding(16).fixedSize(horizontal:false,vertical:true).opacity(on ? 0.5 : 1).animation(.easeInOut(duration:0.8).repeatForever(),value:on).onAppear { on = true }.accessibilityLabel(ComputerAgent.say("Loading"))
    }
}
