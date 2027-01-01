import SwiftUI
import UniformTypeIdentifiers

// MARK: How big is it, against this device

/// The memory of this device, read once for each visit, so that every bar is measured with the same ruler.
@MainActor enum HubScale {
    private static var device = DeviceProfile(), needs:[Int64:Int64] = [:]
    static func refresh() { device = DeviceProfile(); needs = [:] }
    static var all:Int64 { max(1,device.physical) }
    /// What one app may take, as a part of the whole.
    static var limit:Double? { device.effectiveLimit > 0 && device.effectiveLimit < device.physical ? Double(device.effectiveLimit) / Double(all) : nil }
    static func part(_ size:Int64) -> Double { if let need = needs[size] { return Double(need) / Double(all) }; let need = device.estimate(size); needs[size] = need; return Double(need) / Double(all) }
    static var fair:String { String(format:words("A full bar is all the memory of this %1$@, %2$@."),UIDevice.current.localizedModel,ByteCountFormatter.string(fromByteCount:all,countStyle:.memory)) + (limit == nil ? "" : " " + words("The notch is what one app may use.")) }
}
/// A model as a length: how much of the memory here it fills.
struct HubGauge:View {
    let size:Int64
    var body:some View {
        let part = HubScale.part(size), limit = HubScale.limit, over = part > (limit ?? 1)
        GeometryReader { box in
            ZStack(alignment:.leading) {
                Capsule().fill(SheetKit.ink.opacity(0.10)).frame(height:6)
                Capsule().fill(over ? Color.orange : SheetKit.ink.opacity(0.78)).frame(width:max(6,box.size.width * min(1,part)),height:6)
                if let limit { Capsule().fill(SheetKit.paper).frame(width:6,height:12).overlay { Capsule().fill(SheetKit.ink.opacity(0.5)).frame(width:2) }.offset(x:box.size.width * limit - 3) }
            }.frame(maxHeight:.infinity)
        }.frame(height:12).accessibilityElement().accessibilityLabel(words("Memory")).accessibilityValue(L10n.percent(min(9.99,part)))
    }
}
struct HubGet:View {
    let title:String
    var busy = false
    let action:()->Void
    var body:some View {
        Button(action:action) { ZStack { Text(title).opacity(busy ? 0 : 1); if busy { ProgressView().controlSize(.small) } }.font(.face(size:14,weight:.semibold)).foregroundStyle(SheetKit.ink).padding(.horizontal,15).frame(minWidth:62,minHeight:36).hubGlassCapsule(interactive:true).frame(minHeight:44).contentShape(Rectangle()) }
            .buttonStyle(.plain).disabled(busy)
    }
}
@MainActor func hubTrouble(_ error:any Error) -> String {
    switch error {
    case ModelImport.Fault.notModel: words("This is not a GGUF file.")
    case ModelImport.Fault.piece: words("This is one part of a model that was split. Veloxity needs a model in one file.")
    case ModelImport.Fault.projector: words("This is the vision part of a model. Get it from the model’s own page.")
    case ModelImport.Fault.architecture(let name): String(format:words("Veloxity cannot run this kind of model yet: %@"),name.isEmpty ? "?" : name)
    case ModelImport.Fault.quant,ModelImport.Fault.auxiliary: words("Veloxity cannot run this file.")
    case ModelImport.Fault.space,TorrentFault.space: words("There is not enough space on this device.")
    case ModelImport.Fault.incomplete: words("The file could not be read to its end.")
    case TorrentFault.link: words("This is not a magnet link.")
    case TorrentFault.newer: words("This link uses only the new kind of torrent, which Veloxity cannot read yet.")
    case TorrentFault.broken: words("The torrent is damaged.")
    case TorrentFault.noPeers: words("Nobody who has it could be found. Try again later.")
    case TorrentFault.noModel: words("There is no GGUF file in this torrent.")
    default: error is MeshFault ? MeshState.trouble(error) : error.localizedDescription
    }
}

// MARK: Where models come from

/// A ruler for the model bars. Lit traces end at the actual per-process limit.
/// When iOS reports no separate limit, the ruler represents physical RAM only.
struct HubMemoryScale:View {
    var body:some View {
        let limit = HubScale.limit, ink = SheetKit.ink, copper = SheetKit.tint
        VStack(alignment:.leading,spacing:8) {
            HStack(alignment:.firstTextBaseline) {
                Text(words("Memory")).font(.face(.subheadline,.medium)).foregroundStyle(SheetKit.soft)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount:HubScale.all,countStyle:.memory)).font(.hubSerif(25))
            }
            Canvas { context,size in
                let count = 64, pitch = size.width / CGFloat(count)
                for i in 0..<count {
                    let x = (CGFloat(i) + 0.5) * pitch
                    let tall = i % 8 == 0
                    let rect = CGRect(x:x - 1.2,y:tall ? 0 : 7,width:2.4,height:size.height - (tall ? 0 : 14))
                    let color = x < size.width * (limit ?? 1) ? copper : ink.opacity(0.15)
                    context.fill(Path(roundedRect:rect,cornerRadius:1.2),with:.color(color))
                }
            }.frame(height:42).accessibilityHidden(true)
            if let limit {
                Text(ByteCountFormatter.string(fromByteCount:Int64(Double(HubScale.all) * limit),countStyle:.memory))
                    .font(.face(.footnote,.medium)).foregroundStyle(SheetKit.ink)
                    .frame(maxWidth:.infinity,alignment:.leading)
                Text(words("The notch is what one app may use.")).font(.face(.footnote)).foregroundStyle(SheetKit.soft)
            }
        }.padding(.horizontal,6).accessibilityElement(children:.combine)
    }
}

struct HubSources:View {
    let store:HubStore, pick:()->Void, open:(HubRoute)->Void
    @State private var source = ModelSource.current
    @State private var asking = false
    @State private var address = ""
    @State private var wrong = false
    @State private var answered:String?
    private static let other = URL(string:"other:")!
    private var job:TorrentJob { .shared }
    @Environment(\.dynamicTypeSize) private var type
    var body:some View {
        let hub = StarMesh.shared.hub, near = hub.around.filter { $0.offer.kind == .model }.count
        Plate(note:source == ModelSource.home ? nil : words("A mirror also supplies the checksums. Choose one that you trust.")) {
            HStack(spacing:12) {
                Mark(name:"books.vertical",size:20)
                VStack(alignment:.leading,spacing:3) {
                    Text(words("Catalogue")).font(.face(.body,.medium))
                    Text(state).font(.face(.caption)).foregroundStyle(SheetKit.soft).lineLimit(2)
                }
                Spacer(minLength:0)
                ChoiceMark(count:ModelSource.custom == nil ? 3 : 4,at:source == ModelSource.home ? 0 : source == ModelSource.mirror ? 1 : 2)
            }
            .padding(.horizontal,18).padding(.vertical,14)
            .unfolds(words("Catalogue"),selection:$source) {
                    Text(ModelSource.name(ModelSource.home)).tag(ModelSource.home)
                    Text(ModelSource.name(ModelSource.mirror)).tag(ModelSource.mirror)
                    if let own = ModelSource.custom { Text(ModelSource.name(own)).tag(own) }
                    Text(words("Another address")).tag(Self.other)
            }
            let nearby = !hub.settings.on ? words("Off") : near == 0 ? words("No device nearby shares a model") : near == 1 ? words("1 model on devices nearby") : String(format:words("%lld models on devices nearby"),near)
            let from = String(format:words("From this %@"),UIDevice.current.localizedModel)
            let link = job.magnet == nil ? words("Paste a link or open a torrent file") : HubTorrentCard.line(job)
            if type.isAccessibilitySize {
                PlateRow(icon:"magnet",title:words("Magnet link"),detail:link,action:{ open(.magnet(nil)) }) { more }
                PlateRow(icon:"folder",title:from,detail:words("Pick a GGUF file"),action:pick) { more }
                PlateRow(icon:"starmesh",title:"StarMesh",detail:nearby,action:{ open(.nearby) }) { more }
            } else {
                PlateLine(inset:16)
                HStack(alignment:.top,spacing:0) {
                    sourceButton("magnet",words("Magnet link"),link,active:job.magnet != nil) { open(.magnet(nil)) }
                    sourceButton("folder",from,words("Pick a GGUF file"),action:pick)
                    sourceButton("starmesh","StarMesh",nearby,active:hub.settings.on && near > 0) { open(.nearby) }
                }.padding(.horizontal,6).padding(.vertical,12)
                if job.magnet != nil || hub.settings.on {
                    Text(job.magnet != nil ? link : nearby).font(.face(.footnote))
                        .foregroundStyle(SheetKit.soft).padding(.horizontal,14).padding(.bottom,12)
                }
            }
        }
        .onChange(of:source) { old,new in
            if new == Self.other { source = old; address = ModelSource.custom?.absoluteString ?? ""; asking = true }
            else if new != ModelSource.current { ModelSource.current = new; answered = nil; store.loadDiscover(refresh:true) }
        }
        .task(id:store.catalogLoading) { answered = await HubCatalog.shared.answered }
        .alert(words("Address of the mirror"),isPresented:$asking) {
            TextField("https://",text:$address).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            Button(L10n.string("Cancel",table:.common),role:.cancel) {}
            Button(words("Use it")) { if let url = ModelSource.address(address) { source = url } else { wrong = true } }
        } message:{ Text(words("The site must be laid out like Hugging Face and start with https.")) }
        .alert(words("This address cannot be used."),isPresented:$wrong) { Button(L10n.string("OK",table:.common)) {} }
    }
    private func sourceButton(_ icon:String,_ title:String,_ detail:String,active:Bool = false,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            VStack(spacing:8) {
                Mark(name:icon,size:24).foregroundStyle(active ? SheetKit.tint : SheetKit.ink)
                Text(title).font(.face(.footnote,.medium)).lineLimit(2).multilineTextAlignment(.center)
                    .fixedSize(horizontal:false,vertical:true)
            }.frame(maxWidth:.infinity,minHeight:60).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityHint(detail).accessibilityIdentifier("hub.source." + icon)
    }
    private var more:some View { Mark(name:"chevron.forward",size:14).foregroundStyle(SheetKit.soft) }
    private var state:String {
        let host = source.host() ?? ""
        if store.catalogLoading { return String(format:words("Asking %@"),host) }
        if store.catalogError != nil { return String(format:words("%@ does not answer"),host) }
        if let answered, answered != host { return String(format:words("Passed us on to %@"),answered) }
        return source == ModelSource.home ? host : words("Answering")
    }
}

// MARK: A file of one's own

@MainActor @Observable final class HubFile {
    var url:URL?
    var draft:ModelImport.Draft?
    var fault:(any Error)?
    var part:Double?
    var done:LocalModel?
    @ObservationIgnored private var task:Task<Void,Never>?
    func look(_ url:URL) {
        close(); self.url = url
        let open = url.startAccessingSecurityScopedResource()
        Task { do { draft = try await Task.detached { try ModelImport.look(url) }.value } catch { fault = error }; if open { url.stopAccessingSecurityScopedResource() } }
    }
    func take() {
        guard let url, let draft, task == nil else { return }
        part = 0
        task = Task {
            let open = url.startAccessingSecurityScopedResource(); defer { if open { url.stopAccessingSecurityScopedResource() } }
            do { let model = try await ModelImport.take(url,draft,origin:"file",move:false) { part in Task { @MainActor [weak self] in if self?.part != nil { self?.part = part } } }; guard !Task.isCancelled else { return }; done = model; TouchFeedback.shared.play(.success) }
            catch { if !Task.isCancelled { fault = error } }
            part = nil; task = nil
        }
    }
    func close() { task?.cancel(); task = nil; url = nil; draft = nil; fault = nil; part = nil; done = nil }
}
struct HubFileCard:View {
    let file:HubFile, studio:(LocalModel)->Void
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(alignment:.firstTextBaseline) {
                Text(file.draft?.title ?? file.url?.lastPathComponent ?? "").font(.hubSerif(22,.title2)).lineLimit(3).frame(maxWidth:.infinity,alignment:.leading)
                Button { withAnimation(.snappy) { file.close() } } label:{ Mark(name:"xmark",size:15).foregroundStyle(SheetKit.soft).frame(width:44,height:36) }.buttonStyle(.plain).accessibilityLabel(L10n.string("Close",table:.common))
            }
            if let fault = file.fault { Text(hubTrouble(fault)).font(.face(.callout)).foregroundStyle(SheetKit.soft) }
            else if let draft = file.draft {
                HStack(spacing:12) { HubGauge(size:draft.size); Text(DeviceProfile.size(draft.size)).font(.face(.footnote)).monospacedDigit().foregroundStyle(SheetKit.soft) }
                Text(draft.header.license.isEmpty ? words("The file does not name a licence. Check that you may use it.") : String(format:words("Licence in the file: %@"),draft.header.license)).font(.face(.footnote)).foregroundStyle(SheetKit.soft)
                if let model = file.done { HubWide(title:words("Open")) { studio(model) } }
                else if let part = file.part { HStack(spacing:12) { HubLiquidGlassProgressBar(progress:part,tint:.hubAccent,height:10,active:true,indeterminate:false); Text(L10n.percent(part)).font(.face(.footnote)).monospacedDigit() }.frame(minHeight:46) }
                else { HubWide(title:words("Add to Veloxity")) { file.take() } }
            } else { ProgressView().frame(maxWidth:.infinity,minHeight:60) }
        }.padding(18).background(SheetKit.plate,in:RoundedRectangle(cornerRadius:SheetKit.corner,style:.continuous))
    }
}
struct HubWide:View {
    let title:String
    var quiet = false
    let action:()->Void
    var body:some View { Button(action:action) { Text(title).font(.face(.body,.semibold)).foregroundStyle(quiet ? SheetKit.ink : SheetKit.onTint).frame(maxWidth:.infinity,minHeight:48).background(quiet ? SheetKit.ink.opacity(0.08) : SheetKit.tint,in:Capsule()) }.buttonStyle(.plain) }
}

// MARK: Magnet

struct HubMagnetPage:View {
    @State var given:Magnet?
    let pick:()->Void, studio:(LocalModel)->Void
    @State private var text = ""
    @State private var fault:(any Error)?
    private var job:TorrentJob { .shared }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                Text(words("Magnet link")).font(.hubSerif(32,.largeTitle)).accessibilityAddTraits(.isHeader)
                if job.magnet != nil { HubTorrentCard() }
                else if let model = job.arrived, given == nil, text.isEmpty { arrived(model); entry }
                else if let given { ready(given) }
                else { entry }
            }.padding(.horizontal,18).padding(.vertical,8).frame(maxWidth:640,alignment:.leading).frame(maxWidth:.infinity)
        }.scrollDismissesKeyboard(.interactively).navigationTitle("").navigationBarTitleDisplayMode(.inline)
            .onChange(of:text) { _,new in read(new) }
    }
    private var entry:some View {
        VStack(alignment:.leading,spacing:14) {
            SheetEditor(hint:"magnet:?xt=urn:btih:…",text:$text,least:96,limit:16_000).autocorrectionDisabled().textInputAutocapitalization(.never)
            if let fault { Text(hubTrouble(fault)).font(.face(.footnote)).foregroundStyle(.orange) }
            HStack(spacing:10) {
                HubWide(title:words("Paste"),quiet:true) { text = UIPasteboard.general.string ?? "" }
                HubWide(title:words("Open a torrent file"),quiet:true,action:pick)
            }
        }
    }
    private func read(_ text:String) {
        fault = nil; guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
        do { let magnet = try Magnet(text); withAnimation(.snappy) { given = magnet } } catch { fault = error }
    }
    private func ready(_ magnet:Magnet) -> some View {
        VStack(alignment:.leading,spacing:14) {
            Text(magnet.name.isEmpty ? String(magnet.id.prefix(16)) : magnet.name).font(.hubSerif(22,.title2)).lineLimit(4)
            Text(words("To fetch it, this device connects straight to the people who share it. They can see your internet address. Nothing is uploaded to them.")).font(.face(.callout)).foregroundStyle(SheetKit.soft)
            HubWide(title:words("Look for it")) { job.start(magnet); withAnimation(.snappy) { given = nil; text = "" } }
            HubWide(title:L10n.string("Cancel",table:.common),quiet:true) { withAnimation(.snappy) { given = nil; text = "" } }
        }.padding(18).background(SheetKit.plate,in:RoundedRectangle(cornerRadius:SheetKit.corner,style:.continuous))
    }
    private func arrived(_ model:LocalModel) -> some View {
        HStack(spacing:14) { VStack(alignment:.leading,spacing:3) { Text(HubModelPresentation.present(model).title).font(.hubSerif(20)); Text(words("Every byte was checked. It is with your models now.")).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }.frame(maxWidth:.infinity,alignment:.leading); HubGet(title:words("Open")) { studio(model) } }
            .padding(18).background(SheetKit.plate,in:RoundedRectangle(cornerRadius:SheetKit.corner,style:.continuous))
    }
}
struct HubTorrentCard:View {
    private var job:TorrentJob { .shared }
    static func line(_ job:TorrentJob) -> String {
        if let fault = job.fault { return hubTrouble(fault) }
        guard job.running else { return job.state.total > 0 ? String(format:words("Paused at %@"),L10n.percent(job.part)) : words("Paused") }
        switch job.state.phase {
        case .searching: return job.state.known == 0 ? words("Looking for people who have it") : String(format:words("Found %lld, asking them what it holds"),job.state.known)
        case .choosing: return words("Choose which file to fetch")
        case .running: return job.state.peers == 0 ? words("Looking for people who have it") : String(format:words("%1$@ of %2$@ from %3$lld people"),DeviceProfile.size(job.state.done),DeviceProfile.size(job.state.total),job.state.peers)
        case .checking,.done: return words("Checking every byte")
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            HStack(alignment:.top,spacing:8) {
                VStack(alignment:.leading,spacing:4) { Text(job.name).font(.hubSerif(20)).lineLimit(3); Text(Self.line(job)).font(.face(.footnote)).monospacedDigit().foregroundStyle(job.fault == nil ? SheetKit.soft : .orange) }.frame(maxWidth:.infinity,alignment:.leading)
                if job.state.phase != .checking || !job.running {
                    button(job.running ? "pause.fill" : "play.fill",L10n.string(job.running ? "Pause" : "Resume",table:.common)) { job.running ? job.pause() : job.resume() }
                    button("xmark",L10n.string("Cancel transfer",table:.common)) { withAnimation(.snappy) { job.drop() } }
                }
            }
            if job.state.phase == .choosing {
                ForEach(job.choices,id:\.index) { one in
                    HStack(spacing:14) {
                        VStack(alignment:.leading,spacing:6) { Text(one.file.name).font(.face(.subheadline)).lineLimit(2); HStack(spacing:12) { HubGauge(size:one.file.length); Text(DeviceProfile.size(one.file.length)).font(.face(.footnote)).monospacedDigit().foregroundStyle(SheetKit.soft) } }
                        HubGet(title:words("Get")) { job.choose(one.index) }
                    }
                }
            } else {
                HubLiquidGlassProgressBar(progress:job.part,tint:job.fault == nil ? .hubAccent : .orange,height:10,active:job.running && job.state.phase == .running,indeterminate:job.running && (job.state.phase == .searching || job.state.phase == .checking))
                if job.state.rate > 0 { Text(String(format:words("%@ per second"),DeviceProfile.size(Int64(job.state.rate)))).font(.face(.footnote)).monospacedDigit().foregroundStyle(SheetKit.soft) }
            }
        }.padding(18).background(SheetKit.plate,in:RoundedRectangle(cornerRadius:SheetKit.corner,style:.continuous))
    }
    private func button(_ icon:String,_ label:String,_ action:@escaping ()->Void) -> some View { Button(action:action) { Mark(name:icon,size:17).foregroundStyle(SheetKit.ink).frame(width:40,height:44) }.buttonStyle(.plain).accessibilityLabel(label) }
}

// MARK: StarMesh

struct HubNearbyPage:View {
    let store:HubStore
    @State private var hub = StarMesh.shared.hub
    @State private var items:[MeshItem] = []
    @State private var asked:Set<String> = []
    @State private var trouble = ""
    var body:some View {
        let going = Set(hub.getting.filter { $0.state != .done }.map(\.id)), offers = hub.around.filter { ($0.offer.kind == .model || $0.offer.kind == .vision) && !going.contains($0.offer.id) }
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                VStack(alignment:.leading,spacing:6) {
                    Text("StarMesh").font(.hubSerif(32,.largeTitle)).accessibilityAddTraits(.isHeader)
                    Text(words("Models that devices around you share. They come straight from those devices.")).font(.face(.callout)).foregroundStyle(SheetKit.soft)
                }
                if !hub.settings.on { Plate(note:words("This device then talks to other StarMesh devices nearby over Bluetooth and Wi-Fi.")) { PlateRow(title:"StarMesh") { Toggle("",isOn:Binding { hub.settings.on } set:{ hub.settings.on = $0 }).labelsHidden().accessibilityLabel("StarMesh") } } }
                HubMeshTransfers()
                if hub.settings.on, offers.isEmpty, going.isEmpty { InkState(kind:.people,title:words("Nothing nearby yet"),detail:words("When someone around you puts a model on their StarMesh shelf, it appears here.")) }
                ForEach(offers,id:\.offer.id) { line in row(line.offer,line.from) }
                if !trouble.isEmpty { Text(trouble).font(.face(.footnote)).foregroundStyle(.orange) }
            }.padding(.horizontal,18).padding(.vertical,8).frame(maxWidth:720,alignment:.leading).frame(maxWidth:.infinity)
        }.navigationTitle("").navigationBarTitleDisplayMode(.inline)
            .task(id:hub.settings.on) { items = MeshCatalog.items(); while !Task.isCancelled { await hub.refresh(); try? await Task.sleep(for:.seconds(8)) } }
            .onChange(of:store.installed.count) { items = MeshCatalog.items() }
    }
    private func row(_ offer:MeshOffer,_ from:[MeshAddress]) -> some View {
        let have = MeshCatalog.have(offer,items) == .same, free = MeshLicense.free(offer.license), never = MeshCatalog.fit(offer) == .never
        return HStack(spacing:14) {
            VStack(alignment:.leading,spacing:6) {
                Text(HubModelPresentation.normalizeName(repoID:offer.title).title).font(.hubSerif(20)).lineLimit(2)
                HStack(spacing:12) { HubGauge(size:offer.bytes); Text(DeviceProfile.size(offer.bytes)).font(.face(.footnote)).monospacedDigit().foregroundStyle(SheetKit.soft) }
                Text(!free ? meshText("Its licence does not allow passing it on.") : never ? words("Veloxity cannot run this file.") : meshText("On %@",from.compactMap { hub.map.nodes[$0] }.map { MeshNames.title(hub,$0) }.formatted(.list(type:.and)))).font(.face(.footnote)).foregroundStyle(SheetKit.soft)
            }
            if have { Mark(name:"checkmark",size:18).foregroundStyle(SheetKit.soft).frame(width:62).accessibilityLabel(words("On this device")) }
            else if free, !never { HubGet(title:words("Get"),busy:asked.contains(offer.id)) { take(offer,from) } }
        }
    }
    private func take(_ offer:MeshOffer,_ from:[MeshAddress]) {
        asked.insert(offer.id); trouble = ""
        Task { do { try await hub.take(offer,from:from) } catch { trouble = MeshState.trouble(error) }; asked.remove(offer.id) }
    }
}
struct HubMeshTransfers:View {
    @State private var hub = StarMesh.shared.hub
    static var any:Bool { StarMesh.shared.hub.getting.contains(where:moving) }
    private static func moving(_ one:MeshDepot.Progress) -> Bool { one.state != .done && (one.parcel.kind == .model || one.parcel.kind == .vision) }
    var body:some View {
        ForEach(hub.getting.filter(Self.moving)) { one in
            let halted = one.state == .paused || one.state == .failed
            VStack(alignment:.leading,spacing:12) {
                HStack(alignment:.top,spacing:8) {
                    VStack(alignment:.leading,spacing:4) { Text(one.parcel.title).font(.hubSerif(20)).lineLimit(2); Text(MeshState.text(one)).font(.face(.footnote)).monospacedDigit().foregroundStyle(SheetKit.soft) }.frame(maxWidth:.infinity,alignment:.leading)
                    Button { Task { if halted { await hub.depot.resume(one.id) } else { await hub.depot.pause(one.id) } } } label:{ Mark(name:halted ? "play.fill" : "pause.fill",size:17).frame(width:40,height:44) }.accessibilityLabel(L10n.string(halted ? "Resume" : "Pause",table:.common))
                    Button { Task { await hub.depot.cancel(one.id) } } label:{ Mark(name:"xmark",size:17).frame(width:40,height:44) }.accessibilityLabel(L10n.string("Cancel transfer",table:.common))
                }.buttonStyle(.plain).foregroundStyle(SheetKit.ink)
                HubLiquidGlassProgressBar(progress:Double(one.done) / Double(max(1,one.parcel.bytes)),tint:one.state == .failed ? .orange : .hubAccent,height:10,active:one.rate > 0,indeterminate:one.state == .checking)
            }.padding(18).background(SheetKit.plate,in:RoundedRectangle(cornerRadius:SheetKit.corner,style:.continuous))
        }
    }
}
/// On the page of a model: someone nearby has exactly this file.
struct HubNearbyOffer:View {
    let model:LocalModel
    @State private var hub = StarMesh.shared.hub
    @State private var busy = false
    @State private var trouble = ""
    var body:some View {
        if hub.settings.on, !hub.getting.contains(where:{ $0.parcel.details["digest"] == model.digest }), let line = hub.around.first(where:{ $0.offer.details["digest"] == model.digest && MeshLicense.free($0.offer.license) }) {
            let name = line.from.first.flatMap { hub.map.nodes[$0] }.map { MeshNames.title(hub,$0) } ?? "StarMesh"
            HStack(spacing:12) {
                Mark(name:"starmesh",size:20); Text(trouble.isEmpty ? String(format:words("%@ nearby has this file"),name) : trouble).font(.face(.footnote)).frame(maxWidth:.infinity,alignment:.leading)
                HubGet(title:words("Get from there"),busy:busy) { busy = true; Task { do { try await hub.take(line.offer,from:line.from) } catch { trouble = MeshState.trouble(error) }; busy = false } }
            }
        }
    }
}
