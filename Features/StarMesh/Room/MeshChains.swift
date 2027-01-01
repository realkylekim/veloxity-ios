import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

extension MeshNames {
    static func kind(_ kind:ChainGenesis.Kind) -> String { switch kind { case .open: meshText("Open to everyone"); case .permitted: meshText("Chosen people write"); case .closed: meshText("Only for members") } }
    static func kind(_ kind:ChainRecord.Kind) -> String { switch kind { case .model: meshText("Model"); case .file: meshText("File"); case .work: meshText("Work"); case .statement: meshText("Statement"); case .identity: meshText("My identity"); case .software: meshText("Software version"); case .time: meshText("Point in time") } }
    static func standing(_ s:ChainBook.Standing) -> String { switch s { case .waiting: meshText("Waiting, not in a block yet"); case .held: meshText("In a block, can still change"); case .final: meshText("Final"); case .refused(let why): why == .funds ? meshText("Refused, not enough units") : why == .member ? meshText("Refused, may not write here") : meshText("Refused, contradicts an earlier one"); case .unknown: "" } }
    @MainActor static func author(_ hub:MeshHub,_ key:Data) -> String { key == hub.keys.me.name ? hub.name : hub.people.values.first { $0.key == key }?.title ?? MeshCode.name(key).prefix(8).description }
    static func act(_ entry:ChainTx) -> String { switch entry.act { case .record(let r): r.title; case .pay(_,let n): meshText("%lld units passed on",Int(n)); case .admit: meshText("Someone may write now") } }
}
/// Books that several devices keep together.
struct MeshChains:View {
    @State private var hub = StarMesh.shared.hub
    @State private var trouble = ""
    @Environment(\.meshWay) private var way
    var body:some View {
        MeshPane(meshText("Chains")) {
            let mine = hub.chain.chains.values.sorted { $0.joined > $1.joined }
            let near = hub.chain.found.values.map(\.genesis).sorted { $0.name < $1.name }, asked = hub.chain.invited.values.map(\.genesis).sorted { $0.name < $1.name }
            if mine.isEmpty {
                VStack(spacing:14) {
                    Button { way.go(.found) } label:{ ChainSeal(id:nil,name:"").frame(width:236,height:290) }.buttonStyle(SealPress()).accessibilityLabel(meshText("Start a chain"))
                    Text(meshText("Prove later what you had today")).font(.face(size:28,weight:.semibold)).foregroundStyle(Night.warm).fixedSize(horizontal:false,vertical:true)
                    Text(meshText("A chain is a book that several devices keep together. What is final in it cannot be changed by anyone. It holds checksums and statements, not your files, chats or memories.")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).fixedSize(horizontal:false,vertical:true)
                }.multilineTextAlignment(.center).frame(maxWidth:360).frame(maxWidth:.infinity).padding(.top,6)
            } else { VStack(spacing:34) { ForEach(mine) { one in kept(one) } }.padding(.top,10) }
            if !asked.isEmpty { Plate(title:meshText("Invitations")) { offers(asked) } }
            if !near.isEmpty { Plate(title:meshText("Kept by devices nearby")) { offers(near) } }
            if !trouble.isEmpty { Text(trouble).font(.face(.footnote)).foregroundStyle(.red).padding(.horizontal,16) }
            VStack(spacing:6) {
                NightButton(title:meshText("Start a chain")) { way.go(.found) }
                Button { way.go(.bridge) } label:{ Text(meshText("Send to another blockchain")).font(.face(.subheadline,.medium)).foregroundStyle(SheetKit.soft).frame(maxWidth:.infinity,minHeight:46).contentShape(Rectangle()) }.buttonStyle(.plain)
            }.frame(maxWidth:420).frame(maxWidth:.infinity).padding(.top,4)
        }
    }
    /// A chain that is kept here: its seal, a light for each keeper around it, and the last blocks as lights on a thread.
    private func kept(_ one:ChainRoom.Chain) -> some View {
        Button { way.go(.chain(one.id)) } label:{
            VStack(alignment:.leading,spacing:14) {
                HStack(spacing:18) {
                    KeeperLights(one:one,mine:hub.chain.me) { ChainSeal(id:one.id,name:one.genesis.name,ribbon:false).frame(width:98,height:98) }
                    VStack(alignment:.leading,spacing:5) { Text(one.genesis.name).font(.face(size:23,weight:.semibold)).lineLimit(2).minimumScaleFactor(0.8); Text(state(one)).font(.face(.subheadline)).foregroundStyle(SheetKit.soft); Text(MeshNames.kind(one.genesis.kind)).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }.multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading)
                }
                ChainLights(book:one.book).allowsHitTesting(false)
            }.contentShape(Rectangle())
        }.buttonStyle(SealPress()).accessibilityElement(children:.combine)
    }
    private func state(_ one:ChainRoom.Chain) -> String { one.syncing ? meshText("Catching up, block %1$lld of %2$lld",Int(one.book.head.height),Int(one.height)) : meshText("%lld final blocks",Int(one.book.settled.height)) }
    private func offers(_ all:[ChainGenesis]) -> some View {
        ForEach(all,id:\.id) { one in
            if one.id != all.first?.id { PlateLine() }
            PlateRow(icon:"blocks",title:one.name,detail:[MeshNames.kind(one.kind),one.about].filter { !$0.isEmpty }.joined(separator:". ")) {
                Menu { Button(meshText("Keep all of it")) { join(one,false) }; Button(meshText("Keep only what is needed to check")) { join(one,true) }; if hub.chain.invited[one.id] != nil { Button(meshText("Refuse"),role:.destructive) { hub.chain.refuse(one.id) } } } label:{ Text(meshText("Join")).font(.face(.subheadline,.semibold)).foregroundStyle(SheetKit.onTint).padding(.horizontal,16).frame(minHeight:38).background(SheetKit.tint,in:Capsule()) }
            }
        }
    }
    private func join(_ one:ChainGenesis,_ light:Bool) { do { try hub.chain.join(one,light:light); TouchFeedback.shared.play(.success); way.go(.chain(one.id)) } catch { trouble = error.localizedDescription } }
}
struct MeshFoundChain:View {
    @State private var hub = StarMesh.shared.hub
    @State private var name = ""
    @State private var about = ""
    @State private var unit = ""
    @State private var supply = 1000
    @State private var kind = ChainGenesis.Kind.open
    @State private var keepers:Set<MeshPersonID> = []
    @State private var members:Set<MeshPersonID> = []
    @State private var trouble = ""
    @Environment(\.meshWay) private var way
    var body:some View {
        MeshPane(meshText("Start a chain")) {
            Plate(note:meshText("None of this can be changed later.")) {
                TextField(meshText("Name"),text:$name).font(.face(.body)).padding(16); PlateLine(); TextField(meshText("What it is for"),text:$about,axis:.vertical).font(.face(.body)).padding(16); PlateLine()
                PlateRow(title:meshText("Who may use it")) { Choice(meshText("Who may use it"),selection:$kind) { ForEach(ChainGenesis.Kind.allCases,id:\.self) { Text(MeshNames.kind($0)).tag($0) } } }
            }
            let people = hub.people.values.filter(\.trusted).sorted { $0.title < $1.title }
            Plate(title:meshText("Who keeps it"),note:meshText("An entry becomes final when more than two thirds of the keepers have agreed. With you alone it works at once; with four, one may be missing.")) { PlateRow(icon:"person",title:hub.name) { Mark(name:"checkmark",size:18).foregroundStyle(SheetKit.soft) }; choose(people,$keepers) }
            if kind != .open, !people.isEmpty { Plate(title:kind == .closed ? meshText("Members") : meshText("Who may write")) { choose(people,$members,first:true) } }
            Plate(note:meshText("If you want, units that can be passed from one to another. They have no price and nobody needs them.")) { TextField(meshText("Name of a unit"),text:$unit).font(.face(.body)).padding(16); if !unit.isEmpty { PlateLine(); PlateRow(title:meshText("How many")) { TextField("",value:$supply,format:.number).keyboardType(.numberPad).multilineTextAlignment(.trailing).font(.face(.body)).frame(width:140) } } }
            if !trouble.isEmpty { Text(trouble).font(.face(.footnote)).foregroundStyle(.red).padding(.horizontal,16) }
            Button(action:make) { Text(meshText("Start the chain")).font(.face(.body,.semibold)).foregroundStyle(SheetKit.onTint).frame(maxWidth:.infinity,minHeight:52).background(SheetKit.tint,in:Capsule()) }.buttonStyle(.plain).disabled(plain.isEmpty).opacity(plain.isEmpty ? 0.4 : 1)
        }
    }
    private var plain:String { String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(60)) }
    private func choose(_ people:[MeshPerson],_ set:Binding<Set<MeshPersonID>>,first:Bool = false) -> some View {
        ForEach(people) { one in if !first || one.id != people.first?.id { PlateLine() }; let on = set.wrappedValue.contains(one.id)
            PlateRow(icon:"person",title:one.title,action:{ if set.wrappedValue.remove(one.id) == nil { set.wrappedValue.insert(one.id) }; TouchFeedback.shared.play(.detent) }) { Mark(name:on ? "checkmark.circle.fill" : "circle",size:23).foregroundStyle(on ? SheetKit.tint : SheetKit.soft) }.accessibilityAddTraits(on ? .isSelected : []) }
    }
    private func make() {
        func key(_ ids:Set<MeshPersonID>) -> [Data] { ids.sorted().compactMap { hub.people[$0]?.key } }
        do {
            let id = try hub.chain.make(kind,name:plain,about:String(about.prefix(500)),keepers:key(keepers),members:kind == .open ? [] : key(members),unit:String(unit.prefix(12)),supply:unit.isEmpty ? 0 : UInt64(max(1,supply)))
            TouchFeedback.shared.play(.success)
            if kind == .closed { for one in keepers.union(members) { if let to = hub.people[one]?.address { Task { _ = await hub.chain.invite(id,to) } } } }
            way.replace(.chain(id))
        } catch { trouble = error.localizedDescription }
    }
}
struct MeshChainPage:View {
    let id:Data
    @State private var hub = StarMesh.shared.hub
    @State private var checking = false
    @State private var found:String?
    @State private var leaving = false
    @Environment(\.meshWay) private var way
    var body:some View {
        MeshPane(hub.chain.chains[id]?.genesis.name ?? "") {
            if let one = hub.chain.chains[id] {
                KeeperLights(one:one,mine:hub.chain.me) { ChainSeal(id:id,name:one.genesis.name,ribbon:false).frame(width:196,height:196) }.frame(maxWidth:.infinity).padding(.vertical,6)
                ChainLights(book:one.book)
                Text(state(one)).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).fixedSize(horizontal:false,vertical:true)
                NightButton(title:meshText("Write something")) { way.go(.publish(id)) }
                let waiting = one.book.pending.values.sorted { $0.made > $1.made }, written = one.book.written(100)
                if !waiting.isEmpty { Plate(title:meshText("Waiting")) { list(waiting,one) } }
                if !written.isEmpty { Plate(title:meshText("Written")) { list(written.map(\.entry),one) } }
                Plate {
                    PlateRow(icon:"checkmark.shield",title:meshText("Check a file"),detail:found ?? meshText("Shows whether and when it was written here"),action:{ checking = true }); PlateLine()
                    if !one.genesis.unit.isEmpty { PlateRow(title:one.genesis.unit,detail:meshText("Yours, as far as it is final")) { Text(one.book.last?.units[hub.chain.me] ?? 0,format:.number).font(.face(.body)).monospacedDigit() }; PlateLine() }
                    PlateRow(title:meshText("Name of the chain"),detail:id.hex.prefix(32).description,action:{ UIPasteboard.general.string = id.hex; TouchFeedback.shared.play(.copy) }) { Mark(name:"doc.on.doc",size:17).foregroundStyle(SheetKit.soft) }; PlateLine()
                    PlateRow(icon:"trash",title:meshText("Remove from this device"),destructive:true,action:{ leaving = true })
                }
            }
        }
        .fileImporter(isPresented:$checking,allowedContentTypes:[.data]) { result in if case .success(let url) = result { check(url) } }
        .confirmationDialog(meshText("Remove this chain from this device? What others keep stays with them."),isPresented:$leaving,titleVisibility:.visible) { Button(meshText("Remove"),role:.destructive) { hub.chain.leave(id); way.back() } }
    }
    private func state(_ one:ChainRoom.Chain) -> String {
        if one.syncing { return meshText("Catching up, block %1$lld of %2$lld",Int(one.book.head.height),Int(one.height)) }
        let awake = hub.chain.awake(id), need = one.genesis.quorum
        if one.genesis.keepers.contains(hub.chain.me), awake < need { return meshText("%1$lld of %2$lld keepers are here. New entries become final when %3$lld are.",awake,one.genesis.keepers.count,need) }
        return MeshNames.kind(one.genesis.kind) + (one.genesis.about.isEmpty ? "" : ". " + one.genesis.about)
    }
    private func list(_ all:[ChainTx],_ one:ChainRoom.Chain) -> some View {
        ForEach(all) { entry in if entry.id != all.first?.id { PlateLine() }; let stands = one.book.standing(entry.id)
            PlateRow(icon:icon(stands),tint:{ if case .final = stands { SheetKit.tint } else { SheetKit.soft } }(),title:MeshNames.act(entry),detail:[MeshNames.author(hub,entry.from),Date(timeIntervalSince1970:Double(entry.made) / 1000).formatted(date:.abbreviated,time:.shortened),one.book.rivals(entry) ? meshText("Its author also signed a contradicting one") : MeshNames.standing(stands)].joined(separator:", ")) }
    }
    private func icon(_ s:ChainBook.Standing) -> String { switch s { case .final: "checkmark.seal.fill"; case .refused: "xmark.circle"; case .held: "blocks"; default: "hourglass" } }
    private func check(_ url:URL) {
        Task { guard let sum = await ChainFile.sum(url) else { return }
            found = hub.chain.chains[id]?.book.find(sum).first.map { meshText("Written by %1$@ on %2$@",MeshNames.author(hub,$0.entry.from),Date(timeIntervalSince1970:Double($0.entry.made) / 1000).formatted(date:.long,time:.shortened)) } ?? meshText("%@ is not in this chain",url.lastPathComponent) }
    }
}
enum ChainFile {
    /// The checksum of a file of any size, read in pieces.
    static func sum(_ url:URL) async -> Data? {
        await Task.detached(priority:.userInitiated) {
            let open = url.startAccessingSecurityScopedResource(); defer { if open { url.stopAccessingSecurityScopedResource() } }
            guard let file = try? FileHandle(forReadingFrom:url) else { return nil }; defer { try? file.close() }
            var hash = SHA256(); while let part = try? file.read(upToCount:1 << 20), !part.isEmpty { hash.update(data:part) }; return Data(hash.finalize())
        }.value
    }
}
struct MeshPublish:View {
    let id:Data
    @State private var hub = StarMesh.shared.hub
    @State private var kind = ChainRecord.Kind.statement
    @State private var title = ""
    @State private var text = ""
    @State private var version = ""
    @State private var license = ""
    @State private var digest = Data()
    @State private var file = ""
    @State private var choosing = false
    @State private var sure = false
    @State private var paying = false
    @State private var to:MeshPersonID = ""
    @State private var amount = 1
    @State private var trouble = ""
    @Environment(\.meshWay) private var way
    var body:some View {
        MeshPane(meshText("Write something")) {
            if let one = hub.chain.chains[id] {
                if !one.genesis.unit.isEmpty { TabsRow(titles:[meshText("Record"),one.genesis.unit],index:Binding(get:{ paying ? 1 : 0 },set:{ paying = $0 == 1 })).frame(height:44) }
                if paying {
                    let people = hub.people.values.filter(\.trusted).sorted { $0.title < $1.title }
                    Plate(note:meshText("It cannot be taken back once it is final.")) { PlateRow(title:meshText("To")) { Choice(meshText("To"),selection:$to) { Text(verbatim:"").tag(""); ForEach(people) { Text($0.title).tag($0.id) } } }; PlateLine(); PlateRow(title:meshText("How many")) { TextField("",value:$amount,format:.number).keyboardType(.numberPad).multilineTextAlignment(.trailing).font(.face(.body)).frame(width:140) } }
                } else {
                    Plate(note:needs ? meshText("Only the checksum is written. The file stays with you.") : nil) {
                        PlateRow(title:meshText("Kind")) { Choice(meshText("Kind"),selection:$kind) { ForEach(ChainRecord.Kind.allCases,id:\.self) { Text(MeshNames.kind($0)).tag($0) } } }; PlateLine()
                        if kind != .statement, kind != .identity { PlateRow(icon:"doc",title:file.isEmpty ? meshText("Choose the file") : file,detail:digest.isEmpty ? "" : digest.hex.prefix(24).description,action:{ choosing = true }); PlateLine() }
                        TextField(meshText("Title"),text:$title).font(.face(.body)).padding(16); PlateLine()
                        TextField(meshText("Text"),text:$text,axis:.vertical).font(.face(.body)).lineLimit(1...8).padding(16)
                        if kind == .model || kind == .software { PlateLine(); TextField(meshText("Version"),text:$version).font(.face(.body)).padding(16); PlateLine(); TextField(meshText("Licence"),text:$license).font(.face(.body)).textInputAutocapitalization(.never).padding(16) }
                    }
                }
                if !trouble.isEmpty { Text(trouble).font(.face(.footnote)).foregroundStyle(.red).padding(.horizontal,16) }
                Button { sure = true } label:{ Text(meshText("Look it over and publish")).font(.face(.body,.semibold)).foregroundStyle(SheetKit.onTint).frame(maxWidth:.infinity,minHeight:52).background(SheetKit.tint,in:Capsule()) }.buttonStyle(.plain).disabled(!ready).opacity(ready ? 1 : 0.4)
            }
        }
        .fileImporter(isPresented:$choosing,allowedContentTypes:[.data]) { result in if case .success(let url) = result { file = url.lastPathComponent; Task { digest = await ChainFile.sum(url) ?? Data(); if title.isEmpty { title = file } } } }
        .alert(meshText("Publish this for good?"),isPresented:$sure) { Button(meshText("Publish"),action:write); Button(L10n.string("Cancel",table:.common),role:.cancel) {} } message:{ Text(summary) }
    }
    private var needs:Bool { kind != .statement && kind != .identity }
    private var ready:Bool { paying ? hub.people[to] != nil && amount > 0 : !title.trimmingCharacters(in:.whitespaces).isEmpty && (!needs || !digest.isEmpty) }
    private var act:ChainAct { paying ? .pay(to:hub.people[to]?.key ?? Data(),amount:UInt64(max(0,amount))) : .record(.init(kind:kind,title:String(title.prefix(200)),text:String(text.prefix(1300)),version:String(version.prefix(80)),license:String(license.prefix(80)),digest:needs ? digest : Data())) }
    private var summary:String {
        let one = hub.chain.chains[id]?.genesis
        let what = paying ? meshText("%1$lld %2$@ to %3$@",amount,one?.unit ?? "",hub.people[to]?.title ?? "") : [title,text,needs ? digest.hex.prefix(16) + "…" : ""].filter { !$0.isEmpty }.joined(separator:"\n")
        return what + "\n\n" + (one?.kind == .closed ? meshText("Every member of %@ can read it, with your name and signature, and nobody can delete it again.",one?.name ?? "") : meshText("Everyone who follows %@ can read it, with your name and signature, and nobody can delete it again.",one?.name ?? ""))
    }
    private func write() { do { try hub.chain.write(act,to:id); TouchFeedback.shared.play(.success); way.back() } catch { trouble = (error as? ChainState.Refusal).map { MeshNames.standing(.refused($0)) } ?? error.localizedDescription } }
}
/// Entries for other blockchains, signed in a wallet of the owner.
struct MeshBridgePage:View {
    @State private var bridge = StarMesh.shared.bridge
    @State private var raw = ""
    @State private var node = ""
    @State private var kind = ChainBridge.Kind.ethereum
    @State private var sure = false
    @State private var trouble = ""
    var body:some View {
        MeshPane(meshText("Send to another blockchain")) {
            Plate(note:meshText("Sign it in your own wallet first and paste the result. Veloxity never asks for a wallet key. If there is no internet now, it goes out as soon as there is, also through a device nearby.")) {
                PlateRow(title:meshText("Blockchain")) { Choice(meshText("Blockchain"),selection:$kind) { Text(verbatim:"Ethereum, EVM").tag(ChainBridge.Kind.ethereum); Text(verbatim:"Bitcoin").tag(ChainBridge.Kind.bitcoin) } }; PlateLine()
                TextField(meshText("Address of a node, https://"),text:$node).font(.face(.body)).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().padding(16); PlateLine()
                TextField(meshText("Signed entry"),text:$raw,axis:.vertical).font(.face(.footnote,design:.monospaced)).lineLimit(3...8).textInputAutocapitalization(.never).autocorrectionDisabled().padding(16)
            }
            if !trouble.isEmpty { Text(trouble).font(.face(.footnote)).foregroundStyle(.red).padding(.horizontal,16) }
            Button { if ChainBridge.clean(raw,kind) == nil { trouble = meshText("This is not a signed entry for this blockchain.") } else if URL(string:node)?.scheme != "https" { trouble = meshText("The node needs an address that begins with https://") } else { trouble = ""; sure = true } } label:{ Text(meshText("Send")).font(.face(.body,.semibold)).foregroundStyle(SheetKit.onTint).frame(maxWidth:.infinity,minHeight:52).background(SheetKit.tint,in:Capsule()) }.buttonStyle(.plain).disabled(raw.isEmpty || node.isEmpty).opacity(raw.isEmpty || node.isEmpty ? 0.4 : 1)
            if !bridge.items.isEmpty { Plate { ForEach(bridge.items) { item in if item.id != bridge.items.first?.id { PlateLine() }
                PlateRow(title:item.raw.prefix(20) + "…",detail:state(item)) { Button { bridge.remove(item.id) } label:{ Mark(name:"xmark",size:15).foregroundStyle(SheetKit.soft).frame(width:44,height:44) }.buttonStyle(.plain).accessibilityLabel(L10n.string("Delete",table:.common)) }
            } } }
        }
        .alert(meshText("Send this entry?"),isPresented:$sure) { Button(meshText("Send")) { if let url = URL(string:node), bridge.add(raw,kind,url) { raw = ""; TouchFeedback.shared.play(.send); Task { await bridge.flush() } } else { trouble = meshText("It is in the list already.") } }; Button(L10n.string("Cancel",table:.common),role:.cancel) {} } message:{ Text(meshText("What it does was decided when you signed it. It cannot be called back once it is sent.")) }
    }
    private func state(_ item:ChainBridge.Item) -> String { switch item.state { case .waiting: meshText("Waiting for the internet"); case .sending: meshText("Sending"); case .taken(let name): meshText("Taken by the node, %@",name); case .refused(let why): why.isEmpty ? meshText("Refused by the node") : meshText("Refused by the node, %@",why) } }
}
