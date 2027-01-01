import SwiftUI
import UniformTypeIdentifiers

/// The parts of a station that have a page of their own.
struct StationPartPage:View {
    let id:String, part:StationPart
    @State private var all = StarMesh.shared.stations
    var body:some View {
        let live = all.lives[id]
        MeshPane(title) {
            if let live, live.work != nil { StationWorkRow(work:live.work!) }
            switch part {
            case .invites: StationInvitesPart(id:id)
            case .copies: StationCopiesPart(id:id)
            default:
                if let live { switch part { case .people: StationPeoplePart(live:live); case .quality: StationQualityPart(live:live); case .firmware: StationFirmwarePart(live:live); case .services: StationServicesPart(live:live); case .library: StationLibraryPart(live:live); default: StationSecurityPart(live:live) } }
                else { Text(meshText("The station is out of reach. This page comes back as soon as it is near.")).font(.face(.subheadline)).foregroundStyle(Night.soft).multilineTextAlignment(.center).frame(maxWidth:.infinity).padding(.top,80) }
            }
        }.onAppear { all.open = id }
    }
    private var title:String { switch part { case .people: meshText("People"); case .quality: meshText("Connection"); case .firmware: meshText("Firmware"); case .services: meshText("Name and services"); case .library: meshText("Library"); case .security: meshText("Security"); case .invites: meshText("Invitations"); case .copies: meshText("Copies of the settings") } }
}
/// Does something at the station and says when it did not work.
@MainActor private func act(_ id:String,_ trouble:Binding<String>,_ work:@escaping (StationLive) async throws -> Void) { Task { trouble.wrappedValue = await StarMesh.shared.stations.act(id,work) ?? ""; TouchFeedback.shared.play(trouble.wrappedValue.isEmpty ? .success : .warning) } }
struct StationTrouble:View { let text:String; var body:some View { if !text.isEmpty { Text(text).font(.face(.footnote)).foregroundStyle(Night.ember).fixedSize(horizontal:false,vertical:true) } } }

private struct StationPeoplePart:View {
    let live:StationLive
    @State private var trouble = ""
    @State private var removing:StationPerson?
    private var mine:Data { StarMesh.shared.stations.me.publicKey.x963Representation }
    var body:some View {
        StationTrouble(text:trouble)
        NightRows(note:meshText("Each person has a key of their own. Whoever is removed can no longer use the station, and you should then change the password of its Wi-Fi.")) {
            ForEach(live.people) { one in
                if one.id != live.people.first?.id { PlateLine() }
                PlateRow(title:one.name,detail:one.key == mine ? meshText("This device") : one.role == .owner ? meshText("Owner") : meshText("Member")) {
                    if one.key != mine { Menu { Button(one.role == .owner ? meshText("Make a member") : meshText("Make an owner")) { act(live.id,$trouble) { try await $0.change(one.id,one.role == .owner ? .member : .owner) } }; Button(meshText("Remove"),role:.destructive) { removing = one } } label:{ Mark(name:"ellipsis",size:18).foregroundStyle(Night.soft).frame(width:44,height:44).contentShape(Rectangle()) }.accessibilityLabel(meshText("Options for %@",one.name)) }
                }
            }
        }
        if let clients = live.status?.clients, !clients.isEmpty { NightRows(title:meshText("Connected now"),note:meshText("The station only sees that a device is there. It does not know whose it is until that device says so.")) { ForEach(Array(clients.enumerated()),id:\.element.id) { at,one in if at > 0 { PlateLine() }; PlateRow(title:one.reach.title,detail:meshText("for %@",MeshMailbox.time(Double(one.seconds)))) { Text(StationNames.signal(one.rssi)).font(.face(.footnote)).foregroundStyle(Night.soft) } } } }
        Color.clear.frame(height:0).task { _ = await StarMesh.shared.stations.act(live.id) { try await $0.readPeople() } }
            .confirmationDialog(meshText("Remove %@ from this station?",removing?.name ?? ""),isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),titleVisibility:.visible) { Button(meshText("Remove"),role:.destructive) { if let one = removing { act(live.id,$trouble) { try await $0.change(one.id,.remove) } } } }
    }
}

private struct StationQualityPart:View {
    let live:StationLive
    var body:some View {
        let all = live.samples
        NightRows(note:meshText("Measured on this line while the page is open.")) {
            StationTrace(title:meshText("From the station"),now:MeshNames.speed(all.last?.out ?? 0),points:all.map(\.out)); PlateLine()
            StationTrace(title:meshText("To the station"),now:MeshNames.speed(all.last?.into ?? 0),points:all.map(\.into)); PlateLine()
            StationTrace(title:meshText("Answers after"),now:MeshNames.delay(all.last?.delay ?? 0),points:all.map(\.delay))
            if all.contains(where:{ $0.rssi != nil }) { PlateLine(); StationTrace(title:meshText("Signal"),now:"\(all.last?.rssi ?? 0) dBm",points:all.compactMap { $0.rssi.map { Double($0) + 100 } }) }
        }
        if let status = live.status {
            NightRows(title:meshText("Mail"),note:meshText("The station carries closed letters. Neither it nor its owner can read them.")) {
                row(meshText("Waiting here"),status.letters.formatted()); PlateLine(); row(meshText("Delivered"),status.delivered.formatted()); PlateLine(); row(meshText("Passed on to other stations"),status.relayed.formatted())
            }
        }
    }
    private func row(_ title:String,_ value:String) -> some View { PlateRow(title:title) { Text(value).font(.face(.body,.semibold)).monospacedDigit().foregroundStyle(Night.warm) } }
}

struct StationServicesPart:View {
    let live:StationLive
    @State private var new:StationConfig?
    @State private var trouble = ""
    @State private var shown = false
    /// What can be switched, in the words of what it is good for.
    static let list:[(StationServices,String,String)] = [
        (.wifi,"Wi-Fi",meshText("A network of its own, without internet.")),(.bluetooth,"Bluetooth",meshText("Found by phones that pass by, without joining a network.")),(.air,"ESP-NOW",meshText("Talks to your other stations directly.")),
        (.mail,meshText("Mailbox"),meshText("Keeps closed letters until someone comes who can take them on.")),(.shelf,meshText("Library"),meshText("Keeps files that are read without the internet.")),(.web,meshText("Page for browsers"),meshText("Devices without Veloxity can read open files at 192.168.4.1.")),
        (.guestMail,meshText("Letters of guests"),meshText("People who have not joined may leave letters too.")),(.memberShelf,meshText("Files of members"),meshText("Members may add to the library."))]
    static func names(_ on:StationServices) -> String { list.prefix(6).filter { on.contains($0.0) }.map(\.1).formatted() }
    var body:some View {
        StationTrouble(text:trouble.isEmpty ? new?.fault ?? "" : trouble)
        if let made = new {
            NightRows(title:meshText("Name")) { TextField(meshText("Name of the station"),text:bind(\.name)).font(.face(.body)).padding(16); PlateLine()
                PlateRow(title:meshText("Visible to people nearby"),detail:meshText("Others in StarMesh then see that this station is yours and can ask to join.")) { Toggle("",isOn:Binding(get:{ StarMesh.shared.stations.station(live.id)?.shown ?? false },set:{ StarMesh.shared.stations.show(live.id,$0) })).labelsHidden().accessibilityLabel(meshText("Visible to people nearby")) } }
            NightRows(title:"Wi-Fi",note:meshText("After a change here, every device has to join the network again.")) {
                TextField(meshText("Name of the network"),text:bind(\.ssid)).font(.face(.body)).autocorrectionDisabled().textInputAutocapitalization(.never).padding(16); PlateLine()
                HStack { Group { if shown { TextField(meshText("Password"),text:bind(\.pass)).font(.face(size:17,design:.monospaced)) } else { SecureField(meshText("Password"),text:bind(\.pass)).font(.face(.body)) } }.autocorrectionDisabled().textInputAutocapitalization(.never); Button { shown.toggle() } label:{ Mark(name:"eye",size:19).foregroundStyle(shown ? Night.ember : Night.soft).frame(width:44,height:44) }.accessibilityLabel(shown ? meshText("Hide the password") : meshText("Show the password")) }.padding(.leading,16).padding(.trailing,6).frame(minHeight:54)
            }
            NightRows(title:meshText("Services")) { ForEach(Self.list.indices,id:\.self) { n in
                let (flag,title,detail) = Self.list[n], able = !flag.isSubset(of:[.wifi,.bluetooth,.air]) || live.info.radios.contains(flag)
                if n > 0 { PlateLine() }
                PlateRow(title:title,detail:able ? detail : meshText("This board has no radio for that.")) { Toggle("",isOn:Binding(get:{ made.services.contains(flag) },set:{ if $0 { new?.services.insert(flag) } else { new?.services.remove(flag) } })).labelsHidden().disabled(!able).accessibilityLabel(title) }
            } }
            NightScale(title:meshText("Devices on its Wi-Fi at most"),options:[2,4,6,8].map { ($0,$0.formatted()) },grows:true,value:Binding(get:{ [2,4,6,8].min { abs($0 - made.places) < abs($1 - made.places) } ?? 4 },set:{ new?.places = $0 }))
            NightScale(title:meshText("Room for letters"),options:[20,40,60,80].map { ($0,(Double($0) / 100).formatted(.percent)) },grows:true,value:Binding(get:{ [20,40,60,80].min { abs($0 - made.mailPart) < abs($1 - made.mailPart) } ?? 40 },set:{ new?.mailPart = $0 }))
            if made != live.config { NightButton(title:meshText("Save changes")) { act(live.id,$trouble) { try await $0.configure(made); new = $0.config } }.disabled(made.fault != nil) }
        }
        Color.clear.frame(height:0).task { if new == nil { _ = await StarMesh.shared.stations.act(live.id) { try await $0.readConfig() }; new = live.config } }
    }
    private func bind(_ path:WritableKeyPath<StationConfig,String>) -> Binding<String> { Binding(get:{ new?[keyPath:path] ?? "" },set:{ new?[keyPath:path] = $0 }) }
}

private struct StationLibraryPart:View {
    let live:StationLive
    @State private var trouble = ""
    @State private var picking = false
    @State private var got:URL?
    private var adds:Bool { live.role == .owner || live.info.services.contains(.memberShelf) && live.role == .member }
    var body:some View {
        StationTrouble(text:trouble)
        if live.filed && live.files.isEmpty { InkState(kind:.page,title:meshText("Nothing here yet"),detail:meshText("Maps, timetables, instructions: what lies here can be read by everyone near, also when the internet is gone.")) }
        if !live.files.isEmpty {
            NightRows(note:meshText("Files lie on the station as they are, not closed like letters. Whoever has the board in hand can read them.")) { ForEach(live.files) { file in
                if file.id != live.files.first?.id { PlateLine() }
                PlateRow(title:file.title.isEmpty ? file.name : file.title,detail:MeshNames.size(file.size) + (file.open ? "" : ", " + meshText("only for members")),action:{ act(live.id,$trouble) { got = try await $0.get(file) } }) {
                    if live.role == .owner || file.mine { Menu {
                        Button(file.open ? meshText("Only for members") : meshText("Open to everyone")) { act(live.id,$trouble) { try await $0.mark(file,open:!file.open,shared:file.shared) } }
                        Button(file.shared ? meshText("Keep it on this station") : meshText("Copy to my other stations")) { act(live.id,$trouble) { try await $0.mark(file,open:file.open,shared:!file.shared) } }
                        Button(meshText("Delete"),role:.destructive) { act(live.id,$trouble) { try await $0.drop(file) } }
                    } label:{ Mark(name:"ellipsis",size:18).foregroundStyle(Night.soft).frame(width:44,height:44).contentShape(Rectangle()) }.accessibilityLabel(meshText("Options for %@",file.title)) }
                }
            } }
        }
        if let status = live.status { Text(meshText("%1$@ of %2$@",MeshNames.size(status.used),MeshNames.size(status.total))).font(.face(.footnote)).foregroundStyle(Night.soft).frame(maxWidth:.infinity) }
        if adds { NightButton(title:meshText("Add a file"),quiet:true) { picking = true }.disabled(live.work != nil) }
        Color.clear.frame(height:0).task { _ = await StarMesh.shared.stations.act(live.id) { try await $0.readFiles() } }
            .fileImporter(isPresented:$picking,allowedContentTypes:[.item]) { if case .success(let url) = $0 { act(live.id,$trouble) { try await $0.put(url,open:true,shared:false) } } }
            .sheet(item:$got) { StationShare(items:[$0]) }
    }
}
extension URL:@retroactive Identifiable { public var id:String { absoluteString } }
struct StationShare:UIViewControllerRepresentable {
    let items:[Any]
    func makeUIViewController(context:Context) -> UIActivityViewController { UIActivityViewController(activityItems:items,applicationActivities:nil) }
    func updateUIViewController(_ page:UIActivityViewController,context:Context) {}
}

private struct StationFirmwarePart:View {
    let live:StationLive
    @State private var trouble = ""
    @State private var picking = false
    @State private var ready:StationFirmware?
    @State private var asking = false
    @State private var returning = false
    private var all:StationHub { StarMesh.shared.stations }
    var body:some View {
        let here = StationKit.firmware(live.info.chip)
        VStack(spacing:8) {
            Text(live.info.version).font(.face(size:44,weight:.semibold)).foregroundStyle(Night.warm).monospacedDigit()
            Text(live.slots?.trial == true ? meshText("On trial. If it does not hold, the board returns to the one before.") : meshText("Running on %@",StationNames.chip(live.info.chip))).font(.face(.subheadline)).foregroundStyle(Night.soft).multilineTextAlignment(.center)
        }.frame(maxWidth:.infinity).padding(.vertical,18)
        StationTrouble(text:trouble)
        if let here, here.build > live.info.build { NightButton(title:meshText("Update to %@",here.version)) { ready = here; asking = true }.disabled(live.work != nil) }
        NightRows(note:meshText("The settings are copied first. The new firmware goes into the place that is not in use, is checked as a whole, and is only kept when the board comes up with it.")) {
            PlateRow(icon:"folder",title:meshText("Install from a file"),detail:meshText("Made by the tool on a computer, ending in .smfw"),action:{ picking = true })
            if let other = live.slots?.other, live.slots?.back == true { PlateLine(inset:54); PlateRow(icon:"arrow.uturn.backward",title:meshText("Return to %@",other),detail:meshText("The version before is still on the board."),action:{ returning = true }) }
            PlateLine(inset:54); PlateRow(icon:"clock.arrow.circlepath",title:meshText("Restart"),action:{ act(live.id,$trouble) { try await $0.restart() } })
        }
        if let slots = live.slots { NightRows(title:meshText("Signature"),note:slots.signs ? meshText("This board only takes firmware signed with the key it was made with.") : meshText("This board was made without a signing key, so it cannot tell whose firmware it gets. Make a key with the tool on a computer to change that.")) {
            PlateRow(title:meshText("Accept unsigned firmware"),detail:meshText("Only from an owner, and only while this is on.")) { Toggle("",isOn:Binding(get:{ live.config?.services.contains(.ownBuilds) ?? false },set:{ on in act(live.id,$trouble) { live in try await live.readConfig(); guard var new = live.config else { return }; if on { new.services.insert(.ownBuilds) } else { new.services.remove(.ownBuilds) }; try await live.configure(new) } })).labelsHidden().accessibilityLabel(meshText("Accept unsigned firmware")) }
        } }
        Color.clear.frame(height:0).task { _ = await all.act(live.id) { try await $0.readSlots() } }
            .fileImporter(isPresented:$picking,allowedContentTypes:[UTType(filenameExtension:"smfw") ?? .data]) { result in
                guard case .success(let url) = result else { return }; let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf:url,options:.mappedIfSafe), let made = StationFirmware(data) else { trouble = meshText("This is not a whole firmware file for a station."); return }
                guard made.chip == live.info.chip else { trouble = meshText("This firmware is for %1$@, and the board is %2$@.",StationNames.chip(made.chip),StationNames.chip(live.info.chip)); return }
                trouble = ""; ready = made; asking = true
            }
            .confirmationDialog(meshText("Install firmware %@? The station is away for about a minute.",ready?.version ?? ""),isPresented:$asking,titleVisibility:.visible) { Button(ready?.sign == nil ? meshText("Install without a signature") : meshText("Install")) { if let ready { Task { trouble = await all.install(live.id,ready) ?? "" } } } }
            .confirmationDialog(meshText("Return to the version before? Settings and files stay."),isPresented:$returning,titleVisibility:.visible) { Button(meshText("Return")) { act(live.id,$trouble) { try await $0.goBack() } } }
    }
}

private struct StationCopiesPart:View {
    let id:String
    @State private var trouble = ""
    @State private var asking:StationHub.Copy?
    private var all:StationHub { StarMesh.shared.stations }
    var body:some View {
        let copies = all.copies(id)
        StationTrouble(text:trouble)
        if copies.isEmpty { InkState(kind:.page,title:meshText("No copies yet"),detail:meshText("One is made before every update, and whenever you want.")) }
        else { NightRows(note:meshText("A copy holds the name, the network, the people and the services. Letters and files are not in it.")) { ForEach(copies) { one in if one.id != copies.first?.id { PlateLine() }; PlateRow(title:one.at.formatted(date:.abbreviated,time:.shortened)) { Button(meshText("Put back")) { asking = one }.font(.face(.footnote,.semibold)).foregroundStyle(Night.ember).disabled(all.lives[id] == nil) } } } }
        NightButton(title:meshText("Copy the settings now"),quiet:true) { Task { trouble = await all.backup(id) ?? "" } }.disabled(all.lives[id] == nil)
            .confirmationDialog(meshText("Put these settings back? People who were let in since then have to ask again."),isPresented:Binding(get:{ asking != nil },set:{ if !$0 { asking = nil } }),titleVisibility:.visible) { Button(meshText("Put back")) { if let one = asking { Task { trouble = await all.restore(id,one) ?? "" } } } }
    }
}

private struct StationSecurityPart:View {
    let live:StationLive
    @State private var trouble = ""
    @State private var erasing = false
    @Environment(\.meshWay) private var way
    private var all:StationHub { StarMesh.shared.stations }
    var body:some View {
        StationTrouble(text:trouble)
        NightRows(title:meshText("What protects it")) {
            fact(meshText("The line"),meshText("Encrypted, with new keys each time. The station proves who it is with the key it was born with.")); PlateLine()
            fact(meshText("Letters"),meshText("Closed before they get here, also against a quantum computer. The line itself is not.")); PlateLine()
            fact(meshText("The board"),meshText("Its memory is not encrypted. Whoever takes it away can read the files and the password of its Wi-Fi.")); PlateLine()
            fact(meshText("Traffic"),meshText("The station leads nobody to the internet and reads nothing that passes by."))
        }
        NightRows(title:meshText("Your stations together"),note:meshText("They hand letters and shared files to each other. The key for that is made on this device, and both have to be near when it is set.")) {
            PlateRow(icon:"network",title:all.joined(live) ? meshText("This station works with your others") : meshText("Join with your other stations"),action:all.joined(live) ? nil : { Task { trouble = await all.join() ?? "" } })
        }
        NightRows {
            PlateRow(icon:"clock.arrow.circlepath",title:meshText("Copies of the settings"),action:{ way.go(.stationPart(live.id,.copies)) }); PlateLine(inset:54)
            PlateRow(icon:"lightbulb",title:meshText("Let the board blink"),action:{ act(live.id,$trouble) { try await $0.blink() } }); PlateLine(inset:54)
            PlateRow(icon:"trash",title:meshText("Erase the station"),destructive:true,action:{ erasing = true })
        }.confirmationDialog(meshText("Everything on the station is erased: people, letters and files. This cannot be undone."),isPresented:$erasing,titleVisibility:.visible) { Button(meshText("Erase the station"),role:.destructive) { act(live.id,$trouble) { try await $0.erase(); all.forget(live.id); way.back(); way.back() } } }
        Color.clear.frame(height:0).task { _ = await all.act(live.id) { try await $0.readConfig() } }
    }
    private func fact(_ title:String,_ text:String) -> some View { VStack(alignment:.leading,spacing:4) { Text(title).font(.face(.body,.semibold)).foregroundStyle(Night.warm); Text(text).font(.face(.subheadline)).foregroundStyle(Night.soft).fixedSize(horizontal:false,vertical:true) }.frame(maxWidth:.infinity,alignment:.leading).padding(16) }
}

private struct StationInvitesPart:View {
    let id:String
    @State private var all = StarMesh.shared.stations
    @Environment(\.meshWay) private var way
    var body:some View {
        let sent = all.passes.filter { $0.mine && $0.invite.card.id == id }.sorted { $0.invite.made > $1.invite.made }
        if sent.isEmpty { InkState(kind:.page,title:meshText("No invitations"),detail:meshText("Send someone a profile that joins their iPhone to this station, or an eSIM of your private network.")) }
        else { NightRows { ForEach(sent) { pass in if pass.id != sent.first?.id { PlateLine() }; PlateRow(title:pass.name,detail:StationPassPage.line(pass),action:{ way.go(.pass(pass.id)) }) { Mark(name:"chevron.forward",size:14).foregroundStyle(Night.soft) } } } }
        NightRows { PlateRow(icon:"doc.text",title:meshText("Make a profile"),action:{ way.go(.profile(id)) }); PlateLine(inset:54); PlateRow(icon:"simcard",title:meshText("Private mobile networks"),action:{ way.go(.sims) }) }
    }
}
