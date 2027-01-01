import SwiftUI
import UniformTypeIdentifiers

@MainActor enum MeshState {
    static func text(_ one:MeshDepot.Progress) -> String {
        switch one.state {
        case .waiting,.running: one.from.isEmpty ? meshText("Waiting for a device that has it") : meshText("%1$@ of %2$@ from %3$lld devices",MeshNames.size(one.done),MeshNames.size(one.parcel.bytes),one.from.count)
        case .checking: meshText("Checking every byte"); case .paused: meshText("Paused at %@",MeshNames.size(one.done)); case .done: meshText("On this device")
        case .failed: one.problem == "storage" ? meshText("There is not enough space.") : one.problem.isEmpty ? meshText("It could not be put away.") : one.problem
        }
    }
    static func icon(_ kind:MeshParcel.Kind) -> String { switch kind { case .model: "cpu"; case .vision: "eye"; case .lora: "slider.horizontal.3"; case .embedding: "point.3.connected.trianglepath.dotted"; case .voice: "waveform"; case .library: "book"; case .file: "doc" } }
    static func name(_ kind:MeshParcel.Kind) -> String { switch kind { case .model: meshText("Model"); case .vision: meshText("Vision adapter"); case .lora: "LoRA"; case .embedding: meshText("Embedding"); case .voice: meshText("Voice model"); case .library: meshText("Library"); case .file: meshText("File") } }
    static func trouble(_ error:any Error) -> String {
        switch error { case MeshFault.full: meshText("There is not enough space. Raise the limit in the settings or free some space."); case MeshFault.refused: meshText("Its licence does not allow passing it on."); case MeshFault.unreachable: meshText("No device that has it can be reached."); default: error.localizedDescription }
    }
}

/// What the devices around have, and what is on its way here, on a bookcase.
struct MeshShelf:View {
    @State private var hub = StarMesh.shared.hub
    @State private var items:[MeshItem] = []
    /// Checksums of the things here, by their names.
    @State private var sums:[String:Data] = [:]
    @State private var preparing:[String:Double] = [:]
    @State private var trouble = ""
    @State private var asking:Set<String> = []
    @State private var out:String?
    @State private var search = ""
    @Environment(\.meshWay) private var way
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    private struct Bay:Identifiable { let id:MeshAddress, name:String, things:[ShelfThing]; var empty = ("","") }
    /// One board. The first of a device carries its name.
    private struct Row:Identifiable { let id:Int; var name = "", things:[ShelfThing] = [], empty = ("","") }
    private var night:Bool { scheme == .dark }
    private var woods:ShelfWoods { night ? .night : .day }
    var body:some View {
        GeometryReader { box in
            let count = max(3,Int((box.size.width - 40) / 138)), gap:CGFloat = box.size.width < 500 ? 20 : 30, wide = min(118,(box.size.width - 2 * (ShelfBoard.wall + 15) - gap * CGFloat(count - 1)) / CGFloat(count)), high = wide * 1.46 + 30
            let rows = rows(count,Int(((box.size.height + box.safeAreaInsets.bottom) / (high + 22)).rounded(.up)))
            ScrollView {
                VStack(spacing:0) {
                    ForEach(rows) { row in board(row,count,wide,gap,high) }
                }
            }
            .scrollDismissesKeyboard(.interactively).ignoresSafeArea(edges:.bottom)
        }
        .safeAreaInset(edge:.top,spacing:0) { bar }
        .safeAreaInset(edge:.bottom,spacing:0) { taken }
        .background { WoodBoard(woods:woods,seed:0.4).overlay(woods.under.opacity(0.2)).ignoresSafeArea() }
        .task { load(); await hub.refresh() }
        .refreshable { load(); await hub.refresh(); try? await Task.sleep(for:.seconds(1)) }
        .onChange(of:hub.getting.map(\.id)) { load() }
        .onReceive(NotificationCenter.default.publisher(for:StarMesh.changed)) { _ in let now = StarMesh.shared.preparing; if now.count < preparing.count { load() }; preparing = now }
        .onChange(of:out) { trouble = "" }
    }
    private var bar:some View {
        ZStack {
            Text(meshText("Shelf")).font(.face(size:20,weight:.bold)).modifier(Carved(woods:woods,night:night)).accessibilityAddTraits(.isHeader)
            HStack {
                if way.seat.place.beside {
                    WoodButton(woods:woods,night:night,label:L10n.string("Back",table:.common),action:way.back) { Mark(name:"chevron.backward",size:16) }
                }
                Spacer()
                WoodButton(woods:woods,night:night,label:meshText("Share from this device"),action:{ way.go(.mine) }) { Text(L10n.string("Edit",table:.common)) }
            }
        }.padding(.horizontal,max(12,way.seat.place.side - 4)).padding(.top,way.seat.place.top).padding(.bottom,7)
            .background {
                ZStack { WoodBoard(woods:woods,lying:true,seed:3.2); LinearGradient(colors:[.white.opacity(night ? 0.10 : 0.26),.clear,woods.under.opacity(0.16)],startPoint:.top,endPoint:.bottom) }
                    .overlay(alignment:.bottom) { Rectangle().fill(.white.opacity(night ? 0.16 : 0.5)).frame(height:0.7).offset(y:-1) }.overlay(alignment:.bottom) { Rectangle().fill(woods.under.opacity(0.75)).frame(height:0.8) }
                    .compositingGroup().shadow(color:.black.opacity(0.55),radius:6,y:3).ignoresSafeArea(edges:.top)
            }
    }
    private var field:some View {
        HStack(spacing:7) {
            Mark(name:"magnifyingglass",size:15)
            TextField("",text:$search,prompt:Text(L10n.string("Search",table:.common)).foregroundStyle((night ? woods.carved : .white).opacity(0.72))).font(.face(size:16)).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.done).accessibilityLabel(L10n.string("Search",table:.common))
            if !search.isEmpty { Button { search = "" } label:{ Mark(name:"xmark",size:13).frame(width:34,height:36) }.buttonStyle(.plain).accessibilityLabel(L10n.string("Clear",table:.common)) }
        }.foregroundStyle(night ? woods.carved : .white).padding(.leading,13).padding(.trailing,search.isEmpty ? 13 : 0).frame(height:36)
            .background { Capsule().fill(woods.under.opacity(night ? 0.5 : 0.34).shadow(.inner(color:.black.opacity(0.6),radius:2.5,y:1.5))).shadow(color:.white.opacity(night ? 0.12 : 0.4),radius:0,y:1) }
    }
    private func board(_ row:Row,_ count:Int,_ wide:CGFloat,_ gap:CGFloat,_ high:CGFloat) -> some View {
        VStack(spacing:0) {
            ZStack(alignment:.bottom) {
                ShelfWall(woods:woods,seed:Double(row.id % 7) * 1.3 + 1)
                VStack(spacing:0) {
                    if row.id == 0 { field.padding(.horizontal,46).padding(.top,14) }
                    if !row.name.isEmpty { Text(row.name).font(.face(size:16,weight:.semibold)).lineLimit(1).modifier(Carved(woods:woods,night:night)).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,ShelfBoard.wall + 16).padding(.top,15).accessibilityAddTraits(.isHeader) }
                    Spacer(minLength:0)
                    if !row.empty.0.isEmpty { VStack(spacing:5) { Text(row.empty.0).font(.face(size:18,weight:.semibold)); Text(row.empty.1).font(.face(size:14,weight:.medium)).opacity(0.86) }.multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true).modifier(Carved(woods:woods,night:night)).padding(.horizontal,46); Spacer(minLength:0) }
                }
                HStack(alignment:.bottom,spacing:gap) {
                    ForEach(row.things) { thing in
                        Button { TouchFeedback.shared.play(.detent); withAnimation(still ? nil : .spring(response:0.34,dampingFraction:0.70)) { out = out == thing.id ? nil : thing.id } } label:{ ShelfCover(thing:thing,width:wide,night:night,out:out == thing.id).contentShape(Rectangle()) }
                            .buttonStyle(.plain).zIndex(out == thing.id ? 1 : 0).accessibilityLabel(thing.title).accessibilityValue([MeshState.name(thing.kind),MeshNames.size(thing.bytes),thing.part.map(L10n.percent) ?? thing.ribbon ?? ""].filter { !$0.isEmpty }.joined(separator:", ")).accessibilityAddTraits(out == thing.id ? .isSelected : [])
                    }
                    if row.things.count < count { Spacer(minLength:0) }
                }.padding(.horizontal,ShelfBoard.wall + 15).padding(.bottom,-ShelfBoard.depth + 4)
            }.frame(height:high + (row.name.isEmpty ? 0 : 26) + (row.id == 0 ? 52 : 0)).zIndex(1)
            ShelfBoard(woods:woods,seed:Double(row.id % 5) * 2.1 + 20)
        }
    }
    private func rows(_ count:Int,_ least:Int) -> [Row] {
        var out:[Row] = []; let word = search.trimmingCharacters(in:.whitespaces)
        for bay in [Bay(id:"me",name:hub.name + (hub.settings.share ? "" : ", " + meshText("Closed")),things:mine,empty:(meshText("Put something on your shelf"),meshText("Models and libraries you choose can then be copied by others nearby.")))] + bays {
            let things = word.isEmpty ? bay.things : bay.things.filter { ($0.title + " " + $0.by).localizedCaseInsensitiveContains(word) }
            if things.isEmpty { if word.isEmpty { out.append(Row(id:out.count,name:bay.name,empty:bay.empty)) }; continue }
            for at in stride(from:0,to:things.count,by:count) { out.append(Row(id:out.count,name:at == 0 ? bay.name : "",things:Array(things[at..<min(things.count,at + count)]))) }
        }
        if out.isEmpty { out.append(Row(id:0,empty:(meshText("Nothing here has this name"),""))) }
        // The case goes on to the end of the screen. Boards nobody uses stay bare.
        while out.count < least { out.append(Row(id:out.count)) }
        return out
    }
    private func load() { items = MeshCatalog.items(); sums = Dictionary(uniqueKeysWithValues:items.compactMap { one in MeshCatalog.sum(one).map { (one.id,$0) } }) }
    private var live:[MeshDepot.Progress] { hub.getting.filter { $0.state != .done && $0.parcel.kind != .file } }
    private static func maker(_ source:String) -> String { source.hasPrefix("huggingface.co/") ? source.split(separator:"/").dropFirst().first.map(String.init) ?? "" : source.contains("://") ? "" : source }
    /// What is given away from here, and beside it what is still arriving.
    private var mine:[ShelfThing] {
        live.map { ShelfThing(id:"live " + $0.id,title:$0.parcel.title,by:"",kind:$0.parcel.kind,bytes:$0.parcel.bytes,part:Double($0.done) / Double(max(1,$0.parcel.bytes)),stuck:$0.rate <= 0,sum:MeshCatalog.sum($0.parcel.details,$0.parcel.id)) }
            + items.filter { hub.settings.offered.contains($0.id) }.map { ShelfThing(id:"mine " + $0.id,title:$0.title,by:Self.maker($0.source),kind:$0.kind,bytes:$0.bytes,sum:sums[$0.id]) }
    }
    private var bays:[Bay] {
        let going = Set(live.map(\.id)), all = hub.around.filter { !going.contains($0.offer.id) }
        let near = Set(all.flatMap(\.from)).compactMap { hub.map.nodes[$0] }.sorted { ($0.steps ?? 99,$0.id) < ($1.steps ?? 99,$1.id) }.map { node in
            Bay(id:node.id,name:MeshNames.title(hub,node),things:all.filter { $0.from.contains(node.id) }.map { ShelfThing(id:node.id + " " + $0.offer.id,title:$0.offer.title,by:Self.maker($0.offer.source),kind:$0.offer.kind,bytes:$0.offer.bytes,ribbon:ribbon($0.offer),sum:MeshCatalog.sum($0.offer.details,$0.offer.id)) })
        }
        return near.isEmpty ? [Bay(id:"",name:meshText("Nearby"),things:[],empty:(meshText("Nothing on the shelves nearby"),meshText("When a device around you shares a model or a library, it appears here.")))] : near
    }
    private func ribbon(_ offer:MeshOffer) -> String? { switch MeshCatalog.have(offer,items) { case .no: MeshLicense.free(offer.license) && MeshCatalog.fit(offer) != .never ? meshText("Get") : nil; case .older: meshText("New"); default: nil } }
    /// What was pulled out, with what can be done with it.
    @ViewBuilder private var taken:some View {
        let part = out.flatMap { $0.split(separator:" ",maxSplits:1).last.map(String.init) } ?? ""
        Group {
            if out?.hasPrefix("live ") == true, let one = live.first(where:{ $0.id == part }) { coming(one) }
            else if out?.hasPrefix("mine ") == true, let one = items.first(where:{ $0.id == part }) {
                HStack(spacing:14) { Mark(name:MeshState.icon(one.kind),size:22); VStack(alignment:.leading,spacing:4) { Text(one.title).font(.face(.headline)).lineLimit(2); Text([MeshState.name(one.kind),MeshNames.size(one.bytes),one.license].filter { !$0.isEmpty }.joined(separator:", ")).font(.face(.footnote)).foregroundStyle(SheetKit.ink.opacity(0.74)); origin(sums[one.id],preparing[one.id]) }.frame(maxWidth:.infinity,alignment:.leading)
                    Button { StarMesh.shared.offer(one,false); withAnimation { out = nil } } label:{ Text(meshText("Take off")).font(.face(.subheadline,.semibold)).padding(.horizontal,16).frame(minHeight:40).background(SheetKit.ink.opacity(0.12),in:Capsule()) }.buttonStyle(.plain) }.padding(18)
            } else if let line = hub.around.first(where:{ out != nil && $0.offer.id == part }) { card(line.offer,line.from) }
        }
        .modifier(GlassShape(shape:RoundedRectangle(cornerRadius:28,style:.continuous))).frame(maxWidth:560).padding(.horizontal,16).padding(.bottom,10)
        .transition(.move(edge:.bottom).combined(with:.opacity)).id(out ?? "")
    }
    /// Where the cover comes from. Whoever holds the same thing sees the same cover and reads the same figures.
    private func origin(_ sum:Data?,_ part:Double?) -> some View {
        Text(sum.map { one in let all = Array(one.hex); return meshText("Cover made from the checksum %@",stride(from:0,to:16,by:4).map { String(all[$0..<$0 + 4]) }.joined(separator:" ")) } ?? part.map { meshText("Making checksums, %@",L10n.percent($0)) } ?? meshText("The cover comes with the checksum, once this device shares")).font(.face(.footnote)).foregroundStyle(SheetKit.ink.opacity(0.74)).monospacedDigit()
    }
    private func coming(_ one:MeshDepot.Progress) -> some View {
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:12) {
                Mark(name:MeshState.icon(one.parcel.kind))
                VStack(alignment:.leading,spacing:3) { Text(one.parcel.title).font(.face(.body)).lineLimit(1); Text(MeshState.text(one)).font(.face(.footnote)).foregroundStyle(one.state == .failed ? Color.red : SheetKit.ink.opacity(0.74)).monospacedDigit() }.frame(maxWidth:.infinity,alignment:.leading)
                let halted = one.state == .paused || one.state == .failed
                Button { Task { if halted { await hub.depot.resume(one.id) } else { await hub.depot.pause(one.id) } } } label:{ Mark(name:halted ? "play.fill" : "pause.fill",size:17).frame(width:40,height:44) }.buttonStyle(.plain).accessibilityLabel(halted ? meshText("Continue") : meshText("Pause"))
                Button { Task { await hub.depot.cancel(one.id) } } label:{ Mark(name:"xmark",size:15).foregroundStyle(SheetKit.ink.opacity(0.74)).frame(width:36,height:44) }.buttonStyle(.plain).accessibilityLabel(L10n.string("Cancel",table:.common))
            }
            MeshMeter(part:Double(one.done) / Double(max(1,one.parcel.bytes)))
            if one.rate > 0 || one.reused > 0 || one.bad > 0 {
                Text([one.rate > 0 ? meshText("%@ per second",MeshNames.size(Int64(one.rate))) : "",one.reused > 0 ? meshText("%@ were already here",MeshNames.size(one.reused)) : "",one.bad > 0 ? meshText("%lld damaged pieces fetched again",one.bad) : ""].filter { !$0.isEmpty }.joined(separator:", ")).font(.face(.caption)).foregroundStyle(SheetKit.ink.opacity(0.74))
            }
        }.padding(16)
    }
    private func card(_ offer:MeshOffer,_ from:[MeshAddress]) -> some View {
        let have = MeshCatalog.have(offer,items), fit = MeshCatalog.fit(offer), free = MeshLicense.free(offer.license)
        return VStack(alignment:.leading,spacing:12) {
                HStack(alignment:.top,spacing:14) {
                    Mark(name:MeshState.icon(offer.kind),size:22).padding(.top,2)
                    VStack(alignment:.leading,spacing:4) {
                        Text(offer.title).font(.face(.headline)).lineLimit(2)
                        Text([MeshState.name(offer.kind),offer.details["quant"] ?? "",MeshNames.size(offer.bytes),offer.version].filter { !$0.isEmpty }.joined(separator:", ")).font(.face(.footnote)).foregroundStyle(SheetKit.ink.opacity(0.74))
                        let holders = from.compactMap { hub.map.nodes[$0] }.map { MeshNames.title(hub,$0) }
                        Text(meshText("On %@",holders.formatted(.list(type:.and)))).font(.face(.footnote)).foregroundStyle(SheetKit.ink.opacity(0.74))
                        if let signer = offer.signer { Text(meshText("Signed by %1$@, licence %2$@",hub.people[signer.id]?.title ?? (signer.id == hub.me ? hub.name : signer.name),offer.license)).font(.face(.footnote)).foregroundStyle(SheetKit.ink.opacity(0.74)) }
                        origin(MeshCatalog.sum(offer.details,offer.id),nil)
                        if !offer.source.isEmpty { Text(offer.source).font(.face(.footnote)).foregroundStyle(SheetKit.ink.opacity(0.74)).lineLimit(1) }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
                HStack(spacing:12) {
                    Text(note(have,fit,free)).font(.face(.footnote)).foregroundStyle(fit == .never || !free ? Color.orange : SheetKit.ink.opacity(0.74)).frame(maxWidth:.infinity,alignment:.leading)
                    if have != .same, free, fit != .never {
                        Button { get(offer,from) } label:{ Group { if asking.contains(offer.id) { ProgressView() } else { Text(meshText("Get")).font(.face(.subheadline,.semibold)) } }.foregroundStyle(SheetKit.onTint).frame(minWidth:74,minHeight:40).background(SheetKit.tint,in:Capsule()) }.buttonStyle(.plain).disabled(asking.contains(offer.id))
                    }
                }
                if !trouble.isEmpty { Text(trouble).font(.face(.footnote)).foregroundStyle(Color.red) }
            }.padding(18)
    }
    private func note(_ have:MeshCatalog.Have,_ fit:MeshCatalog.Fit,_ free:Bool) -> String {
        switch have { case .same: return meshText("On this device"); case .older(let v): return meshText("A newer version than yours, %@",v); case .newer(let v): return meshText("Older than yours, %@",v); case .no: break }
        guard free else { return meshText("Its licence does not allow passing it on.") }
        switch fit { case .runs: return meshText("Runs on this device"); case .tight: return meshText("May be slow or tight on this device"); case .never: return meshText("Does not run on this device"); case .keeps: return meshText("Is kept to pass on or save to Files") }
    }
    private func get(_ offer:MeshOffer,_ from:[MeshAddress]) {
        trouble = ""; asking.insert(offer.id)
        Task {
            defer { asking.remove(offer.id) }
            do {
                try await hub.take(offer,from:from); TouchFeedback.shared.play(.confirm); StarMesh.shared.spareTransfer(offer.title)
                // A model that sees comes with its eyes.
                if offer.kind == .model, let eyes = hub.around.first(where:{ $0.offer.kind == .vision && $0.offer.details["repo"] == offer.details["repo"] && $0.offer.details["revision"] == offer.details["revision"] }), MeshCatalog.have(eyes.offer,items) == .no { try? await hub.take(eyes.offer,from:eyes.from) }
            } catch { trouble = MeshState.trouble(error); TouchFeedback.shared.play(.warning) }
        }
    }
}

/// What this device gives away, chosen one by one.
struct MeshMine:View {
    @State private var hub = StarMesh.shared.hub
    @State private var items:[MeshItem] = []
    @State private var preparing:[String:Double] = [:]
    @State private var choosing = false
    @State private var adding:URL?
    @State private var checked = ""
    var body:some View {
        MeshPane(meshText("Share from this device")) {
            Plate(note:meshText("Others nearby can copy what you choose, and pass it on themselves. Each copy is checked against its checksums and your signature.")) {
                PlateRow(title:meshText("Share with others")) { Toggle("",isOn:Binding(get:{ hub.settings.share },set:{ hub.settings.share = $0; StarMesh.shared.prepare() })).labelsHidden().accessibilityLabel(meshText("Share with others")) }
            }
            ForEach(MeshParcel.Kind.allCases,id:\.self) { kind in
                let list = items.filter { $0.kind == kind }
                if !list.isEmpty { Plate(title:MeshState.name(kind)) { ForEach(list) { item in if item.id != list.first?.id { PlateLine() }; row(item) } } }
            }
            if items.isEmpty { Text(meshText("There is no model or library on this device yet. Get one in Local Model Hub, or from a device nearby.")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).padding(.horizontal,16) }
            Plate(note:meshText("For a LoRA, an embedding model or another file with a free licence.")) { PlateRow(icon:"plus",title:meshText("Add a file"),action:{ choosing = true }) }
            if !checked.isEmpty { Text(checked).font(.face(.footnote)).foregroundStyle(SheetKit.soft).padding(.horizontal,16) }
        }
        .task { items = MeshCatalog.items() }
        .onReceive(NotificationCenter.default.publisher(for:StarMesh.changed)) { _ in preparing = StarMesh.shared.preparing }
        .fileImporter(isPresented:$choosing,allowedContentTypes:[.data]) { result in if case .success(let url) = result { adding = url } }
        .sheet(item:Binding(get:{ adding.map(Chosen.init) },set:{ if $0 == nil { adding = nil } })) { chosen in MeshLabelSheet(url:chosen.url) { adding = nil; items = MeshCatalog.items() }.preferredColorScheme(.dark) }
    }
    private struct Chosen:Identifiable { let url:URL; var id:URL { url } }
    private func row(_ item:MeshItem) -> some View {
        PlateRow(icon:MeshState.icon(item.kind),title:item.title,detail:detail(item)) {
            HStack(spacing:6) {
                Menu {
                    Button(meshText("Check and repair"),icon:"checkmark.shield") { check(item) }
                    ShareLink(item:item.files[0].url) { Label(meshText("Save to Files"),icon:"square.and.arrow.up") }
                    if item.id.hasPrefix("kept.") { Button(L10n.string("Delete",table:.common),icon:"trash",role:.destructive) { MeshCatalog.remove(item); StarMesh.shared.offer(item,false); items = MeshCatalog.items() } }
                } label:{ Mark(name:"ellipsis",size:18).foregroundStyle(SheetKit.soft).frame(width:36,height:44) }.accessibilityLabel(L10n.string("More",table:.common))
                if item.free { Toggle("",isOn:Binding(get:{ hub.settings.offered.contains(item.id) },set:{ StarMesh.shared.offer(item,$0) })).labelsHidden().accessibilityLabel(item.title) }
            }
        }
    }
    private func detail(_ item:MeshItem) -> String {
        if let part = preparing[item.id] { return meshText("Making checksums, %@",L10n.percent(part)) }
        guard item.free else { return item.license.isEmpty ? meshText("It names no licence, so it cannot be passed on.") : meshText("The licence %@ does not allow passing it on.",item.license) }
        return [MeshNames.size(item.bytes),item.license,item.version].filter { !$0.isEmpty }.joined(separator:", ")
    }
    private func check(_ item:MeshItem) {
        checked = meshText("Checking %@",item.title)
        Task {
            guard let id = StarMesh.shared.offered[item.id] else { checked = meshText("Turn sharing on for it first. The check compares it with its checksums."); return }
            do { let bad = try await hub.depot.repair(id); checked = bad == 0 ? meshText("%@ is in order.",item.title) : meshText("%lld damaged pieces found. They come again from a device that has them.",bad) } catch { checked = error.localizedDescription }
        }
    }
}
private struct MeshLabelSheet:View {
    let url:URL, done:()->Void
    @State private var title = ""
    @State private var source = ""
    @State private var kind = MeshParcel.Kind.lora
    @State private var license = "apache-2.0"
    @State private var trouble = ""
    private static let kinds:[MeshParcel.Kind] = [.lora,.embedding], licenses = ["apache-2.0","mit","bsd-3-clause","cc-by-4.0","cc-by-sa-4.0","cc0-1.0"]
    var body:some View {
        SheetPage(title:meshText("Add a file"),done:meshText("Add"),ready:!title.isEmpty,commit:add,close:done) {
            Plate(note:meshText("Choose the licence its maker gave it. You vouch for this with your signature.")) {
                TextField(meshText("Name"),text:$title).font(.face(.body)).padding(16); PlateLine()
                PlateRow(title:meshText("Kind")) { Choice(meshText("Kind"),selection:$kind) { ForEach(Self.kinds,id:\.self) { Text(MeshState.name($0)).tag($0) } } }; PlateLine()
                PlateRow(title:meshText("Licence")) { Choice(meshText("Licence"),selection:$license) { ForEach(Self.licenses,id:\.self) { Text(verbatim:$0).tag($0) } } }; PlateLine()
                TextField(meshText("Where it comes from"),text:$source).font(.face(.body)).textInputAutocapitalization(.never).autocorrectionDisabled().padding(16)
            }
            if !trouble.isEmpty { Text(trouble).font(.face(.footnote)).foregroundStyle(Color.red) }
        }.onAppear { title = url.deletingPathExtension().lastPathComponent; if url.lastPathComponent.lowercased().contains("embed") { kind = .embedding } }
    }
    private func add() {
        let open = url.startAccessingSecurityScopedResource(); defer { if open { url.stopAccessingSecurityScopedResource() } }
        do { _ = try MeshCatalog.keep(url,kind:kind,title:String(title.prefix(120)),license:license,source:String(source.prefix(200)),move:false); done() } catch { trouble = error.localizedDescription }
    }
}
