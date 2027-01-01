import SwiftUI
import UniformTypeIdentifiers

/// The private mobile networks that are run from here.
struct SimsPage:View {
    @State private var desk = StarMesh.shared.sims
    @Environment(\.meshWay) private var way
    var body:some View {
        MeshPane(meshText("Private mobile networks")) {
            if desk.networks.isEmpty {
                VStack(spacing:10) {
                    Mark(name:"simcard",size:64).foregroundStyle(Night.ember).padding(.vertical,26)
                    Text(meshText("A mobile network of your own")).font(.face(size:28,weight:.semibold)).foregroundStyle(Night.warm)
                    Text(meshText("If you run a licensed private network, or a provider runs one for you, its eSIMs are given out here: one for each device, sent closed through StarMesh.")).font(.face(.subheadline)).foregroundStyle(Night.soft)
                }.multilineTextAlignment(.center).frame(maxWidth:.infinity)
            } else { NightRows { ForEach(desk.networks) { net in if net.id != desk.networks.first?.id { PlateLine() }; PlateRow(title:net.name,detail:meshText("%lld subscribers",desk.lines.filter { $0.network == net.id && $0.state != .revoked && !$0.over }.count),action:{ way.go(.sim(net.id)) }) { Mark(name:"chevron.forward",size:14).foregroundStyle(Night.soft) } } } }
            NightButton(title:meshText("Add a network"),quiet:!desk.networks.isEmpty) { let net = SimNetwork(name:meshText("Private network"),station:StarMesh.shared.stations.stations.first { $0.role == .owner }?.id); desk.keep(net); way.go(.sim(net.id)) }
            NightRows(title:meshText("What it takes")) {
                need(meshText("A licence for the band"),meshText("Sending on a mobile band without one is forbidden nearly everywhere, also at low power.")); PlateLine()
                need(meshText("A provider or server certified by the GSMA"),meshText("An iPhone only fetches eSIMs from a server that its chip trusts. One you run yourself works with test chips in a laboratory.")); PlateLine()
                need(meshText("A connection for the first installation"),meshText("Order and hand out codes ahead of time. The phone needs the server once. After that the network runs without the internet and without Veloxity.")); PlateLine()
                need(meshText("Equipment"),meshText("The LTE experiment for the ESP32-S31 takes one phone, needs a shielded room, and has not been shown to work with eSIMs. It never starts to send by itself."))
            }
        }
    }
    private func need(_ title:String,_ text:String) -> some View { VStack(alignment:.leading,spacing:4) { Text(title).font(.face(.body,.semibold)).foregroundStyle(Night.warm); Text(text).font(.face(.subheadline)).foregroundStyle(Night.soft).fixedSize(horizontal:false,vertical:true) }.frame(maxWidth:.infinity,alignment:.leading).padding(16) }
}

struct SimPage:View {
    let id:String
    @State private var desk = StarMesh.shared.sims
    @State private var net = SimNetwork()
    @State private var loaded = false
    @State private var picking = false
    @State private var what = "key"
    @State private var asking:Data?
    @State private var word = ""
    @State private var trouble = ""
    @State private var removing = false
    @State private var turn = 0
    @Environment(\.meshWay) private var way
    var body:some View {
        let lines = desk.lines.filter { $0.network == id }.sorted { $0.made > $1.made }
        MeshPane(net.name) {
            NightRows(title:meshText("Subscribers")) {
                ForEach(lines) { line in PlateRow(title:line.name,detail:SimLinePage.word(line),action:{ way.go(.line(line.id)) }) { Mark(name:"chevron.forward",size:14).foregroundStyle(Night.soft) }; PlateLine() }
                PlateRow(icon:"plus",title:meshText("Add a subscriber"),action:{ save(); way.go(.subscriber(id,nil,"")) })
            }
            NightRows(title:meshText("Network"),note:meshText("The place that answers is asked over the mobile network to see whether the connection works. A StarMesh station proves with its key that it is the right one.")) {
                TextField(meshText("Name of the network"),text:$net.name).font(.face(.body)).padding(16); PlateLine()
                if !owned.isEmpty {
                    Choice(meshText("Station"),selection:Binding(get:{ net.station ?? "" },set:{ net.station = $0 }),named:true) {
                        ForEach(owned) { Text($0.card.name).tag($0.id) }
                    }.padding(16)
                    PlateLine()
                }
                field(meshText("Address that answers inside"),$net.service); PlateLine()
                HStack { Text(meshText("Port")).font(.face(.body)); Spacer(); TextField("7474",value:$net.port,format:.number.grouping(.never)).keyboardType(.numberPad).multilineTextAlignment(.trailing).font(.face(.body)) }.padding(16)
            }
            NightRows(title:meshText("Provisioning server"),note:meshText("Your provider gives you the address, an identifier and a certificate (SGP.22, ES2+). Without them, enter the codes that the provider sends you by hand.")) {
                field("https://",$net.server); PlateLine(); field(meshText("Your identifier"),$net.me); PlateLine(); field(meshText("Profile type"),$net.kind); PlateLine()
                PlateRow(title:meshText("Your certificate"),detail:desk.hasIdentity(id) ? meshText("Kept in the keychain of this device") : meshText("A .p12 file"),action:{ what = "key"; picking = true }) { Mark(name:desk.hasIdentity(id) ? "checkmark" : "plus",size:16).foregroundStyle(Night.ember) }.id(turn); PlateLine()
                PlateRow(title:meshText("Certificate of the server"),detail:desk.hasPin(id) ? meshText("Only this one is accepted") : meshText("Only needed when no public authority vouches for it"),action:{ if desk.hasPin(id) { _ = desk.setPin(nil,id); turn += 1 } else { what = "pin"; picking = true } }) { Mark(name:desk.hasPin(id) ? "xmark" : "plus",size:16).foregroundStyle(Night.ember) }.id(turn + 1000); PlateLine()
                PlateRow(title:meshText("Laboratory"),detail:meshText("Works with test chips, not with ordinary phones.")) { Toggle("",isOn:$net.lab).labelsHidden().accessibilityLabel(meshText("Laboratory")) }
            }
            StationTrouble(text:trouble)
            NightRows { PlateRow(title:meshText("Remove this network"),destructive:true,action:{ removing = true }) }
                .confirmationDialog(meshText("The list of its subscribers and the codes are deleted here. eSIMs that are installed go on working until the network ends them."),isPresented:$removing,titleVisibility:.visible) { Button(meshText("Remove"),role:.destructive) { loaded = false; desk.remove(id); way.back() } }
        }
        .onAppear { if !loaded, let one = desk.network(id) { net = one; loaded = true } }.onDisappear { save() }
        .fileImporter(isPresented:$picking,allowedContentTypes:what == "key" ? [.pkcs12] : [.x509Certificate,.data]) { result in
            guard case .success(let url) = result else { return }; let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf:url) else { return }; if what == "key" { asking = data } else { trouble = desk.setPin(data,id) ? "" : meshText("This is not a certificate."); turn += 1 }
        }
        .alert(meshText("Password of the certificate"),isPresented:Binding(get:{ asking != nil },set:{ if !$0 { asking = nil; word = "" } })) { SecureField(meshText("Password"),text:$word); Button(meshText("Use it")) { do { try desk.setIdentity(asking ?? Data(),word,id); trouble = "" } catch { trouble = meshText("The certificate could not be opened. Check the password.") }; asking = nil; word = ""; turn += 1 }; Button(L10n.string("Cancel",table:.common),role:.cancel) {} }
    }
    private var owned:[Station] { desk.stations.stations.filter { $0.role == .owner } }
    private func save() { if loaded { desk.keep(net) } }
    private func field(_ hint:String,_ text:Binding<String>) -> some View { TextField(hint,text:text).font(.face(.body)).autocorrectionDisabled().textInputAutocapitalization(.never).padding(16) }
}

/// One new subscription, for one device.
struct SubscriberPage:View {
    let network:String?
    @State var person:MeshPersonID?
    @State var eid:String
    @State private var desk = StarMesh.shared.sims
    @State private var chosen = ""
    @State private var name = ""
    @State private var code = ""
    @State private var confirm = ""
    @State private var days = 0
    @State private var hand = 0
    @State private var giving = false
    @State private var busy = false
    @State private var trouble = ""
    @Environment(\.meshWay) private var way
    init(network:String?,person:MeshPersonID?,eid:String) { self.network = network; _person = State(initialValue:person); _eid = State(initialValue:eid) }
    var body:some View {
        let net = desk.network(chosen)
        MeshPane(meshText("Add a subscriber")) {
            if desk.networks.isEmpty { InkState(kind:.plug,title:meshText("No network yet"),detail:meshText("Add your private network first.")); NightButton(title:meshText("Private mobile networks")) { way.replace(.sims) } }
            else {
                if desk.networks.count > 1 { NightRows { Choice(meshText("Network"),selection:$chosen,named:true) { ForEach(desk.networks) { Text($0.name).tag($0.id) } }.padding(16) } }
                NightRows { PlateRow(title:person.flatMap { StarMesh.shared.hub.people[$0]?.title } ?? meshText("Choose a person"),detail:meshText("The invitation is closed for them alone"),action:{ giving = true }) { Mark(name:"chevron.forward",size:14).foregroundStyle(Night.soft) }; if person == nil { PlateLine(); TextField(meshText("Or only a name"),text:$name).font(.face(.body)).padding(16) } }
                TabsRow(titles:[meshText("Order one"),meshText("Enter a code")],index:$hand)
                if hand == 0 { NightRows(note:net?.server.isEmpty != false ? meshText("This network has no provisioning server yet. Add it on the page of the network, or enter a code.") : meshText("With the EID the server ties the eSIM to that one device.")) { TextField("EID",text:$eid).font(.face(size:15,design:.monospaced)).keyboardType(.numberPad).padding(16) } }
                else { NightRows(note:meshText("Each code is for one device and works once.")) { TextField("LPA:1$",text:$code).font(.face(size:15,design:.monospaced)).autocorrectionDisabled().textInputAutocapitalization(.never).padding(16) } }
                NightRows { TextField(meshText("Confirmation code, if there is one"),text:$confirm).font(.face(.body)).keyboardType(.numberPad).padding(16) }
                NightScale(title:meshText("Valid for"),options:[(30,"30"),(90,"90"),(365,"365"),(0,meshText("No end"))],value:$days)
                StationTrouble(text:trouble)
                NightButton(title:hand == 0 ? meshText("Order the eSIM") : meshText("Add")) { add() }.disabled(busy || net == nil || (person == nil && name.isEmpty) || (hand == 0 ? net!.server.isEmpty : code.isEmpty))
            }
        }.onAppear { if chosen.isEmpty { chosen = network ?? desk.networks.first?.id ?? ""; if desk.network(chosen)?.server.isEmpty != false { hand = 1 } } }
            .onChange(of:chosen) { old,value in if !old.isEmpty, old != value { eid = ""; code = ""; confirm = "" } }
            .sheet(isPresented:$giving) { StationGive { if person != $0 { eid = "" }; person = $0; giving = false } }
    }
    private func add() {
        guard let net = desk.network(chosen) else { return }
        let who = person.flatMap { StarMesh.shared.hub.people[$0]?.title } ?? name, until = days == 0 ? nil : Date() + Double(days) * 86_400; busy = true
        let id = UUID().uuidString, target = person, chip = eid.trimmingCharacters(in:.whitespacesAndNewlines)
        Task {
            trouble = (hand == 0 ? await desk.order(net,name:who,person:target,eid:chip,confirm:confirm,until:until,id:id) : desk.add(net,name:who,person:target,code:code,confirm:confirm,until:until,id:id)) ?? ""; busy = false
            if trouble.isEmpty { TouchFeedback.shared.play(.success); way.replace(.line(id)) }
        }
    }
}

struct SimLinePage:View {
    let id:String
    @State private var desk = StarMesh.shared.sims
    @State private var trouble = ""
    @State private var showing = false
    @State private var ending = false
    @State private var expired = false
    @Environment(\.scenePhase) private var phase
    @State private var moving = false
    @State private var eid = ""
    @Environment(\.meshWay) private var way
    static func word(_ line:SimLine) -> String { line.over && line.state != .revoked ? meshText("Run out") : word(line.state) }
    private static func word(_ state:SimLine.State) -> String { switch state { case .ordered: meshText("Ordered, not released yet"); case .ready: meshText("Ready to be sent"); case .sent: meshText("Sent, installation unconfirmed"); case .installed: meshText("Installed"); case .suspended: meshText("Suspended"); case .revoked: meshText("Ended") } }
    private static func note(_ what:String) -> String { switch what { case "imported": meshText("Activation code added"); case "ordered": meshText("Ordered"); case "ready": meshText("Released by the server"); case "sent": meshText("Sent"); case "installed": meshText("Installed"); case "suspended": meshText("Suspended"); case "resumed": meshText("Resumed"); case "revoked": meshText("Ended"); default: meshText("Extended") } }
    var body:some View {
        if let line = desk.lines.first(where:{ $0.id == id }) {
            MeshPane(line.name) {
                VStack(spacing:8) { Text(Self.word(line)).font(.face(size:28,weight:.semibold)).foregroundStyle(Night.warm); Text(desk.network(line.network)?.name ?? "").font(.face(.subheadline)).foregroundStyle(Night.soft); if let until = line.until { Text(meshText("Valid until %@",until.formatted(date:.abbreviated,time:.omitted))).font(.face(.footnote)).foregroundStyle(Night.soft) } }.frame(maxWidth:.infinity).multilineTextAlignment(.center).padding(.vertical,16)
                StationTrouble(text:trouble)
                if !expired, let (code,confirm) = desk.code(line) {
                    if line.person != nil, line.state == .ready { NightButton(title:meshText("Send through StarMesh")) { Task { trouble = await desk.send(id) ?? ""; if trouble.isEmpty { TouchFeedback.shared.play(.success) } } } }
                    NightButton(title:showing ? meshText("Hide the code") : meshText("Show the code"),quiet:true) { showing.toggle() }
                    if showing { VStack(spacing:10) { QRPlate(text:code.text).foregroundStyle(.black).padding(22).frame(width:280,height:280).background(.white,in:RoundedRectangle(cornerRadius:26,style:.continuous)); Text(verbatim:code.text).font(.face(size:13,design:.monospaced)).textSelection(.enabled); if !confirm.isEmpty { Text(meshText("Confirmation code") + " " + confirm) }; Text(meshText("It works once. The first device that uses it gets the eSIM.")) }.font(.face(.footnote)).foregroundStyle(Night.soft).multilineTextAlignment(.center).frame(maxWidth:.infinity) }
                }
                if line.state != .revoked { NightRows(note:meshText("An eSIM that is installed can only be shut out by the network itself. Suspending here notes it, so do the same in the core of your network or with your provider.")) {
                    if !expired, desk.code(line) != nil { PlateRow(title:meshText("They have installed it"),action:{ desk.installed(id) }); PlateLine() }
                    if !line.over, line.state == .installed || line.state == .suspended { PlateRow(title:line.state == .suspended ? meshText("Resume") : meshText("Suspend"),action:{ desk.suspend(id,line.state == .installed) }); PlateLine() }
                    if let until = line.until { PlateRow(title:meshText("Extend by 30 days"),action:{ desk.renew(id,max(Date(),until) + 30 * 86_400) }); PlateLine() }
                    if !line.over, line.person != nil, desk.network(line.network)?.server.isEmpty == false {
                        PlateRow(title:meshText("Move to another device"),detail:meshText("Only your provider can disable an issued code or an installed eSIM. This removes local access."),action:{ moving = true }); PlateLine()
                    }
                    PlateRow(title:meshText("End it"),destructive:true,action:{ ending = true })
                } } else { NightRows { if let next = line.next { PlateRow(title:meshText("Replaced by a new one"),action:{ way.go(.line(next)) }) { Mark(name:"chevron.forward",size:14).foregroundStyle(Night.soft) }; PlateLine() }; PlateRow(title:meshText("Remove from the list"),destructive:true,action:{ way.back(); desk.erase(id) }) } }
                NightRows(title:meshText("What happened")) { ForEach(line.log.indices.reversed(),id:\.self) { n in PlateRow(title:Self.note(line.log[n].what)) { Text(line.log[n].at.formatted(date:.abbreviated,time:.shortened)).font(.face(.footnote)).foregroundStyle(Night.soft) }; if n > 0 { PlateLine() } } }
                if !line.iccid.isEmpty { Text(verbatim:"ICCID " + line.iccid).font(.face(size:13,design:.monospaced)).foregroundStyle(Night.soft).frame(maxWidth:.infinity) }
            }
            .task(id:deadline(line)) {
                expired = false
                guard let end = deadline(line) else { return }
                if end > Date() { try? await Task.sleep(for:.seconds(end.timeIntervalSinceNow)) }
                if !Task.isCancelled { showing = false; expired = true }
            }
            .onChange(of:phase) { _,now in if now != .active { showing = false } }
            .confirmationDialog(meshText("Only your provider can disable an issued code or an installed eSIM. This removes local access."),isPresented:$ending,titleVisibility:.visible) { Button(meshText("End it"),role:.destructive) { Task { trouble = await desk.revoke(id) ?? "" } } }
            .alert(meshText("EID of the new device"),isPresented:$moving) { TextField("EID",text:$eid).keyboardType(.numberPad); Button(meshText("Move")) { Task { trouble = await desk.move(id,to:eid.trimmingCharacters(in:.whitespacesAndNewlines),confirm:"") ?? ""; eid = "" } }; Button(L10n.string("Cancel",table:.common),role:.cancel) {} } message:{ Text(meshText("It stands in Settings, General, About on the new device.")) }
        }
    }
    private func deadline(_ line:SimLine) -> Date? {
        let until = line.invite.flatMap { id in desk.stations.passes.first { $0.id == id }?.invite.until }
        return [line.until,until].compactMap { $0 }.min()
    }
}
