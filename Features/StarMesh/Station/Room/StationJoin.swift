import SwiftUI

/// Asks the owner of a station to be let in. The words go to them through StarMesh, and to the station when it is near.
struct StationJoinPage:View {
    let card:StationCard
    @State private var note = ""
    @State private var cellular = false
    @State private var eid = ""
    @State private var trouble = ""
    @State private var busy = false
    @Environment(\.meshWay) private var way
    private var all:StationHub { StarMesh.shared.stations }
    var body:some View {
        let info = all.lives[card.id]?.info ?? all.found.values.first { $0.card?.id == card.id }?.info
        MeshPane(meshText("Join Network")) {
            VStack(spacing:8) {
                Text(card.name).font(.face(size:28,weight:.semibold)).foregroundStyle(Night.warm)
                Text(card.owner.isEmpty ? all.trust(card).text : meshText("Run by %@",card.owner)).font(.face(.subheadline)).foregroundStyle(Night.soft)
                if !card.owner.isEmpty { Text(all.trust(card).text).font(.face(.footnote)).foregroundStyle(all.trust(card) == .new ? Night.ember : Night.soft) }
            }.multilineTextAlignment(.center).frame(maxWidth:.infinity).padding(.vertical,14)
            if let info { NightRows(title:meshText("What it offers")) { Text(StationServicesPart.names(info.services)).font(.face(.body)).foregroundStyle(Night.warm).frame(maxWidth:.infinity,alignment:.leading).padding(16) } }
            NightRows(note:meshText("The owner sees your name, these words and the key of this device.")) { SheetEditor(hint:meshText("Say who you are"),text:$note,least:88,limit:200) }
            NightRows(note:cellular ? meshText("The owner can only give you one if they run a licensed private network. Your EID stands in Settings, General, About. It ties the eSIM to this iPhone alone.") : "") {
                PlateRow(title:meshText("Also ask for an eSIM"),detail:SimEye.able ? "" : meshText("This device does not take eSIMs, or does not say so.")) { Toggle("",isOn:$cellular.animation(.snappy(duration:0.25))).labelsHidden().accessibilityLabel(meshText("Also ask for an eSIM")) }
                if cellular { PlateLine(); TextField("EID",text:$eid).font(.face(size:15,design:.monospaced)).keyboardType(.numberPad).padding(16) }
            }
            StationTrouble(text:trouble)
            NightButton(title:meshText("Ask to join")) {
                let clean = eid.trimmingCharacters(in:.whitespacesAndNewlines); guard !cellular || clean.isEmpty || SimChip.fine(clean) else { trouble = meshText("This is not a valid EID. It has 32 digits."); return }
                busy = true; Task { trouble = await all.ask(card,note:note,cellular:cellular,eid:cellular ? clean : "") ?? ""; busy = false; if trouble.isEmpty { TouchFeedback.shared.play(.success); MeshNotice.ask(); way.back() } }
            }.disabled(busy)
        }
    }
}

/// An invitation and how far it really is. Every state is written down with who knows it: this device, or a person.
struct StationPassPage:View {
    let id:String
    @State private var all = StarMesh.shared.stations
    @State private var showing = false
    @State private var trouble = ""
    @State private var busy = false
    @State private var revoking = false
    @State private var expired = false
    @Environment(\.meshWay) private var way
    @Environment(\.scenePhase) private var phase
    private var pass:StationPass? { all.passes.first { $0.id == id } }
    static func line(_ pass:StationPass) -> String { pass.revoked != nil ? meshText("Taken back") : !pass.live ? meshText("Run out") : pass.step.map(word) ?? meshText("On its way") }
    static func word(_ step:StationStep) -> String { switch step { case .received: meshText("Invitation received"); case .opened: meshText("Handed to iOS"); case .installed: meshText("Installed"); case .active: meshText("eSIM is on"); case .registered: meshText("Registered with the network"); case .connected: meshText("Data connection works") } }
    private static func steps(_ pass:StationPass) -> [StationStep] { pass.invite.sim ? StationStep.allCases : [.received,.opened,.installed,.connected] }
    var body:some View {
        MeshPane(pass?.invite.card.name ?? "") {
            if let pass {
                VStack(spacing:8) {
                    Text(Self.line(pass)).font(.face(size:28,weight:.semibold)).foregroundStyle(Night.warm).contentTransition(.opacity)
                    Text(pass.mine ? meshText("Sent to %@",pass.name) : meshText("From %@",pass.name)).font(.face(.subheadline)).foregroundStyle(Night.soft)
                    if pass.live { Text(meshText("Open until %@",pass.invite.until.formatted(date:.abbreviated,time:.shortened))).font(.face(.footnote)).foregroundStyle(Night.soft) }
                }.multilineTextAlignment(.center).frame(maxWidth:.infinity).padding(.vertical,14)
                ladder(pass)
                StationTrouble(text:trouble)
                if !pass.mine, pass.live, !expired {
                    NightRows {
                        PlateRow(title:meshText("Share installation and connection updates")) {
                            Toggle("",isOn:Binding(get:{ pass.shareUpdates == true },set:{ all.shareUpdates(id,$0) }))
                                .labelsHidden().accessibilityLabel(meshText("Share installation and connection updates"))
                        }
                    }
                    if pass.invite.sim { sim(pass) } else { profile(pass) }
                }
                NightRows { if pass.mine, pass.live { PlateRow(title:meshText("Take back"),destructive:true,action:{ revoking = true }) } else { PlateRow(title:meshText("Remove from the list"),destructive:true,action:{ all.remove(pass); way.back() }) } }
                    .confirmationDialog(meshText("Take this invitation back? What is installed already stays on their device. To shut them out, remove them from the station."),isPresented:$revoking,titleVisibility:.visible) { Button(meshText("Take back"),role:.destructive) { Task { await all.revoke(pass) } } }
            }
        }
        .task(id:pass?.invite.until) {
            guard let until = pass?.invite.until else { return }
            if until > Date() { try? await Task.sleep(for:.seconds(until.timeIntervalSinceNow)) }
            if !Task.isCancelled { showing = false; expired = true }
        }
        .onChange(of:phase) { _,now in if now != .active { showing = false } }
    }
    /// Lamps on one line, from the invitation to the working connection. A lamp is only lit when that very state is known.
    private func ladder(_ pass:StationPass) -> some View {
        let steps = Self.steps(pass)
        return VStack(alignment:.leading,spacing:0) { ForEach(steps,id:\.self) { step in
            let mark = pass.marks[step.rawValue]
            HStack(alignment:.top,spacing:16) {
                VStack(spacing:0) {
                    Circle().fill(mark == nil ? Color(red:0.24,green:0.20,blue:0.19) : mark!.seen ? Night.warm : Night.ember).frame(width:12,height:12).shadow(color:mark == nil ? .clear : Night.ember,radius:7).padding(.vertical,5)
                    if step != steps.last { Rectangle().fill(mark == nil ? Night.line : Night.ember.opacity(0.7)).frame(width:1.5).frame(minHeight:34) }
                }
                VStack(alignment:.leading,spacing:3) {
                    Text(Self.word(step)).font(.face(.body,mark == nil ? .regular : .semibold)).foregroundStyle(mark == nil ? Night.soft : Night.warm)
                    if let mark { Text((mark.seen ? pass.mine ? meshText("Seen by their device") : meshText("Seen by this device") : pass.mine ? meshText("They said so") : meshText("You said so")) + ", " + mark.at.formatted(.relative(presentation:.named))).font(.face(.footnote)).foregroundStyle(Night.soft) }
                }.padding(.bottom,14)
                Spacer(minLength:0)
            }.accessibilityElement(children:.combine).accessibilityValue(mark == nil ? meshText("Not yet") : "")
        } }.padding(.horizontal,4)
    }
    @ViewBuilder private func profile(_ pass:StationPass) -> some View {
        if case .profile(let data,_) = pass.invite.what, let seen = StationProfile.read(data),
           seen.station == pass.invite.card.id, seen.until.map({ $0 > Date() }) ?? true {
            StationProfileView(seen:seen,station:pass.invite.card)
            NightButton(title:meshText("Install")) {
                guard pass.live, seen.until.map({ $0 > Date() }) ?? true else { return }
                busy = true
                Task {
                    defer { busy = false }
                    guard self.pass?.live == true else { return }
                    if await StationDoor.hand(data) { all.step(id,.opened,seen:true); trouble = "" }
                    else { trouble = meshText("The profile could not be handed to iOS. Save it to Files and open it there.") }
                }
            }.disabled(busy)
            if pass.marks[StationStep.opened.rawValue] != nil, pass.marks[StationStep.installed.rawValue] == nil { NightButton(title:meshText("I have installed it"),quiet:true) { all.step(pass.id,.installed,seen:false) } }
            Text(meshText("iOS shows the profile once more in Settings, and installs it only when you agree there. It does not tell apps about it, so Veloxity asks you. The last lamp is lit once this device has reached the station over its Wi-Fi.")).font(.face(.footnote)).foregroundStyle(Night.soft)
        }
    }
    @ViewBuilder private func sim(_ pass:StationPass) -> some View {
        if case .sim(let network,_,_,let service) = pass.invite.what {
            if let (text,confirm) = all.code(pass), let code = SimCode(text) {
                NightRows(note:meshText("Installing needs a connection to %@ once. Your iPhone fetches the eSIM there itself, and only accepts servers certified by the GSMA. Afterwards the network works without it.",code.server)) {
                    PlateRow(title:meshText("Private network")) { Text(network).font(.face(.body)).foregroundStyle(Night.warm) }
                    if !confirm.isEmpty { PlateLine(); PlateRow(title:meshText("Confirmation code")) { Text(verbatim:confirm).font(.face(size:17,design:.monospaced)).textSelection(.enabled).foregroundStyle(Night.warm) } }
                }
                NightButton(title:meshText("Install the eSIM")) {
                    busy = true
                    Task {
                        defer { busy = false }
                        guard all.code(pass) != nil, let link = code.link, await UIApplication.shared.open(link) else {
                            trouble = meshText("The activation code could not be opened.")
                            return
                        }
                        all.step(id,.opened,seen:true)
                        trouble = ""
                    }
                }.disabled(!SimEye.able || busy)
                if !SimEye.able { Text(meshText("This device does not take eSIMs, or does not say so.")).font(.face(.footnote)).foregroundStyle(Night.ember) }
                NightButton(title:showing ? meshText("Hide the code") : meshText("Show a code for another device"),quiet:true) { showing.toggle() }
                if showing { QRPlate(text:code.text).foregroundStyle(.black).padding(22).frame(width:280,height:280).background(.white,in:RoundedRectangle(cornerRadius:26,style:.continuous)).frame(maxWidth:.infinity); Text(meshText("It works once. The first device that uses it gets the eSIM.")).font(.face(.footnote)).foregroundStyle(Night.soft).frame(maxWidth:.infinity) }
            }
            let installed = pass.marks[StationStep.installed.rawValue] != nil
            if !installed, pass.marks[StationStep.opened.rawValue] != nil || showing {
                NightButton(title:meshText("It stands in Settings, Cellular"),quiet:true) {
                    showing = false
                    all.step(id,.installed,seen:false)
                }
            }
            if installed {
                Text(meshText("iOS cannot identify this eSIM for Veloxity. Confirm its status in Settings and with the operator. A connection test only checks whether the service responds over cellular."))
                    .font(.face(.footnote)).foregroundStyle(Night.soft)
                if pass.marks[StationStep.active.rawValue] == nil {
                    NightButton(title:meshText("I turned on this eSIM"),quiet:true) { all.step(id,.active,seen:false) }
                } else if pass.marks[StationStep.registered.rawValue] == nil {
                    NightButton(title:meshText("I confirmed registration with the operator"),quiet:true) { all.step(id,.registered,seen:false) }
                }
                if let endpoint = SimEye.endpoint(service) {
                    NightRows {
                        PlateRow(title:meshText("Check the connection"),detail:service,action:{ look(pass,endpoint) }) {
                            if busy { ProgressView() }
                        }
                    }.disabled(busy)
                }
            }
        }
    }
    private func look(_ pass:StationPass,_ endpoint:(host:String,port:UInt16)) {
        guard pass.live, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            guard self.pass?.live == true else { return }
            let key = endpoint.port == StationWire.port ? pass.invite.card.key : nil
            if await SimEye.reaches(endpoint.host,endpoint.port,key:key) {
                if key != nil { all.step(id,.connected,seen:true); trouble = "" }
                else { trouble = meshText("The service did not verify the station’s identity.") }
            } else { trouble = meshText("Nothing answers over the cellular network yet.") }
        }
    }
}

/// Everything that is in a profile, before it goes anywhere.
struct StationProfileView:View {
    let seen:StationProfile.Seen, station:StationCard?
    @State private var shown:Set<String> = []
    private static func title(_ kind:String) -> String { kind == StationProfile.kinds[0] ? "Wi-Fi" : kind == StationProfile.kinds[1] ? meshText("Mobile network access") : meshText("Private mobile network") }
    var body:some View {
        ForEach(seen.parts,id:\.kind) { part in NightRows(title:Self.title(part.kind)) { ForEach(part.lines) { line in
            if line.id != part.lines.first?.id { PlateLine() }
            HStack(alignment:.firstTextBaseline) {
                Text(line.title).foregroundStyle(Night.soft); Spacer(minLength:16)
                if line.secret, !shown.contains(line.id) { Button(meshText("Show")) { shown.insert(line.id) }.foregroundStyle(Night.ember) } else { Text(verbatim:line.value).foregroundStyle(Night.warm).multilineTextAlignment(.trailing).textSelection(.enabled) }
            }.font(.face(.subheadline)).padding(.horizontal,16).padding(.vertical,13)
        } } }
        NightRows(title:meshText("The profile"),note:meshText("This is all of it. It holds no certificates, no VPN and no device management. Remove it in Settings, General, VPN & Device Management.")) {
            fact(meshText("Owner"),seen.owner); PlateLine(); fact(meshText("Version"),seen.version.formatted()); PlateLine()
            fact(meshText("Signature"),seen.signer.map { meshText("Unchanged, signed by %@",$0) } ?? meshText("Not signed")); PlateLine()
            fact(meshText("Removes itself"),seen.until?.formatted(date:.abbreviated,time:.shortened) ?? meshText("Never"))
            if let station { PlateLine(); fact(meshText("Station"),seen.station == station.id ? meshText("Matches the fingerprint") : meshText("Another fingerprint")) }
        }
    }
    private func fact(_ title:String,_ value:String) -> some View { HStack(alignment:.firstTextBaseline) { Text(title).foregroundStyle(Night.soft); Spacer(minLength:16); Text(value).foregroundStyle(Night.warm).multilineTextAlignment(.trailing) }.font(.face(.subheadline)).padding(.horizontal,16).padding(.vertical,13) }
}
/// A profile that came through a code of the camera.
struct StationSeenPage:View {
    let data:Data
    @State private var trouble = ""
    var body:some View {
        let seen = StationProfile.read(data)
        MeshPane(seen?.name ?? meshText("Profile")) {
            if let seen { StationProfileView(seen:seen,station:nil); StationTrouble(text:trouble); NightButton(title:meshText("Install")) { Task { trouble = await StationDoor.hand(data) ? "" : meshText("The profile could not be handed to iOS. Save it to Files and open it there.") } } }
            else { InkState(kind:.page,title:meshText("This profile was refused"),detail:meshText("It is damaged, or it holds more than a station needs.")) }
        }
    }
}
