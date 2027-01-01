import SwiftUI

enum StationPart:Hashable { case people, quality, firmware, services, library, security, invites, copies }
extension StationReach { var title:String { self == .wifi ? "Wi-Fi" : "Bluetooth" } }
extension StationRole { var title:String { switch self { case .owner: meshText("Yours"); case .member: meshText("You are a member"); case .guest: meshText("You are a guest") } } }
@MainActor enum StationNames {
    /// What the firmware calls a chip, as it is printed on it.
    static func chip(_ name:String) -> String { ["esp32":"ESP32","esp32s2":"ESP32-S2","esp32s3":"ESP32-S3","esp32c3":"ESP32-C3","esp32c6":"ESP32-C6","esp32s31":"ESP32-S31"][name] ?? name }
    static func ago(_ date:Date?) -> String { date.map { meshText("Seen %@",$0.formatted(.relative(presentation:.named))) } ?? meshText("Not met yet") }
    static func signal(_ rssi:Int?) -> String { guard let rssi, rssi != 0 else { return "" }; return rssi > -60 ? meshText("Strong signal") : rssi > -78 ? meshText("Fair signal") : meshText("Weak signal") }
}

/// Every station that is near, known, or told of.
struct StationsPage:View {
    @State private var all = StarMesh.shared.stations
    @Environment(\.meshWay) private var way
    var body:some View {
        let mine = all.stations.filter { $0.role == .owner }, joined = all.stations.filter { $0.role != .owner }, seen = Set(all.stations.map(\.id))
        let near = all.found.values.filter { $0.card != nil && !seen.contains($0.card!.id) }.sorted { $0.rssi > $1.rssi }, lives = all.lives.values.filter { live in !seen.contains(live.id) && !near.contains { $0.card?.id == live.id } }
        let told = all.told.values.filter { card in !seen.contains(card.id) && !near.contains { $0.card?.id == card.id } && all.lives[card.id] == nil }.sorted { $0.name < $1.name }
        MeshPane(meshText("Stations")) {
            if mine.isEmpty && joined.isEmpty {
                VStack(spacing:10) {
                    StationField(live:nil).frame(height:300).padding(.horizontal,-way.seat.place.side)
                    Text(meshText("A radio that never sleeps")).font(.face(size:28,weight:.semibold)).foregroundStyle(Night.warm)
                    Text(meshText("A phone stops listening when it is put away. A small board that costs a few coins does not: it keeps letters for people who are out of reach, holds files for everyone near, and passes both on to the next station.")).font(.face(.subheadline)).foregroundStyle(Night.soft)
                    NightButton(title:meshText("Set up a station")) { way.go(.newStation) }.frame(maxWidth:420).padding(.top,12)
                }.multilineTextAlignment(.center).frame(maxWidth:.infinity)
            }
            if !all.asks.isEmpty { NightRows(title:meshText("Wants to join")) { ForEach(all.asks) { ask in if ask.id != all.asks.first?.id { PlateLine() }; StationAskRow(ask:ask) } } }
            let open = all.passes.filter { !$0.mine }; if !open.isEmpty { NightRows(title:meshText("Invitations")) { ForEach(open) { pass in if pass.id != open.first?.id { PlateLine() }; PlateRow(title:pass.invite.card.name,detail:StationPassPage.line(pass),action:{ way.go(.pass(pass.id)) }) { Mark(name:"chevron.forward",size:14).foregroundStyle(Night.soft) } } } }
            if !mine.isEmpty { NightRows(title:meshText("Yours")) { ForEach(mine) { one in if one.id != mine.first?.id { PlateLine() }; row(one) } } }
            if !joined.isEmpty { NightRows(title:meshText("Joined")) { ForEach(joined) { one in if one.id != joined.first?.id { PlateLine() }; row(one) } } }
            if !near.isEmpty || !lives.isEmpty { NightRows(title:meshText("Nearby")) {
                ForEach(Array(lives)) { live in PlateRow(title:name(live.card,live.info),detail:live.info.claimed ? live.info.owner : meshText("Nobody owns it yet"),action:{ way.go(.station(live.id)) }) { Text(live.reach.title).font(.face(.footnote)).foregroundStyle(Night.ember) } }
                ForEach(near) { one in PlateRow(title:name(one.card!,one.info),detail:one.info?.claimed == false ? meshText("Nobody owns it yet") : one.card!.owner,action:{ way.go(.station(one.card!.id)) }) { Text(StationNames.signal(one.rssi)).font(.face(.footnote)).foregroundStyle(Night.soft) } }
            } }
            if !told.isEmpty { NightRows(title:meshText("Known through people")) { ForEach(told) { card in PlateRow(title:name(card,nil),detail:card.owner,action:{ way.go(.station(card.id)) }) { Mark(name:"chevron.forward",size:14).foregroundStyle(Night.soft) } } } }
            NightRows(note:!all.running ? meshText("StarMesh is off, so no stations can be found.") : all.radioOn == false ? meshText("Bluetooth is off. Stations are then only found on their own Wi-Fi.") : "") {
                if !(mine.isEmpty && joined.isEmpty) { PlateRow(icon:"plus",title:meshText("Set up a station"),action:{ way.go(.newStation) }); PlateLine(inset:54) }
                PlateRow(icon:"simcard",title:meshText("Private mobile networks"),detail:meshText("Subscribers and their eSIMs"),action:{ way.go(.sims) }) { Mark(name:"chevron.forward",size:14).foregroundStyle(Night.soft) }
            }
        }.task { while !Task.isCancelled { await all.seek(); try? await Task.sleep(for:.seconds(20)) } }
    }
    private func name(_ card:StationCard,_ info:StationInfo?) -> String { card.name.isEmpty ? info.map { StationNames.chip($0.chip) } ?? meshText("Station") : card.name }
    private func row(_ one:Station) -> some View {
        let live = all.lives[one.id]
        return PlateRow(title:name(one.card,nil),detail:live != nil ? one.role == .owner ? meshText("%lld devices",live?.status?.clients.count ?? 0) : one.card.owner : StationNames.ago(one.seen),action:{ way.go(.station(one.id)) }) {
            if let live { HStack(spacing:7) { Circle().fill(Night.ember).frame(width:7,height:7).shadow(color:Night.ember,radius:5); Text(live.reach.title).font(.face(.footnote)).foregroundStyle(Night.warm) } } else { Text(meshText("Out of reach")).font(.face(.footnote)).foregroundStyle(Night.soft) }
        }
    }
}
/// A person who asked through StarMesh. Letting them in also works while the station is away.
struct StationAskRow:View {
    let ask:StationHub.Ask
    @State private var all = StarMesh.shared.stations
    @State private var trouble = ""
    @State private var answering = false
    @Environment(\.meshWay) private var way
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            VStack(alignment:.leading,spacing:4) {
                Text(ask.name).font(.face(size:19,weight:.semibold)).foregroundStyle(Night.warm)
                Text(all.station(ask.ask.station)?.card.name ?? "").font(.face(.footnote)).foregroundStyle(Night.soft)
                if !ask.ask.note.isEmpty { Text(verbatim:ask.ask.note).font(.face(.subheadline)).foregroundStyle(Night.warm.opacity(0.85)) }
                if ask.ask.cellular { Text(meshText("Also asks for an eSIM of your private network.")).font(.face(.footnote)).foregroundStyle(Night.soft) }
                if !trouble.isEmpty { Text(trouble).font(.face(.footnote)).foregroundStyle(Night.ember) }
            }
            HStack(spacing:10) { NightButton(title:meshText("Decline"),quiet:true) { answer(false) }; NightButton(title:meshText("Let in")) { answer(true) } }.disabled(answering)
        }.padding(16)
    }
    private func answer(_ yes:Bool) {
        guard !answering else { return }
        answering = true
        Task {
            defer { answering = false }
            trouble = await all.answer(ask,yes) ?? ""
            guard trouble.isEmpty else { return }
            TouchFeedback.shared.play(yes ? .success : .confirm)
            if yes, ask.ask.cellular {
                let network = StarMesh.shared.sims.networks.first { $0.station == ask.ask.station }
                // An identifier submitted for this station cannot be passed on to a different provider by default.
                way.go(.subscriber(network?.id,ask.person,network == nil ? "" : ask.ask.eid))
            }
        }
    }
}

/// One station: its field, what it is doing, and the ways into its parts.
struct StationPage:View {
    let id:String
    @State private var all = StarMesh.shared.stations
    @State private var trouble = ""
    @State private var code = ""
    @State private var called = ""
    @State private var forgetting = false
    @Environment(\.meshWay) private var way
    private var live:StationLive? { all.lives[id] }
    private var card:StationCard? { live?.card ?? all.station(id)?.card ?? all.found.values.first { $0.card?.id == id }?.card ?? all.told[id] }
    private var role:StationRole { live?.role ?? all.station(id)?.role ?? .guest }
    var body:some View {
        MeshPane(live?.info.name ?? card?.name ?? meshText("Station")) {
            VStack(spacing:0) {
                StationField(live:live).frame(height:360).padding(.horizontal,-way.seat.place.side)
                VStack(spacing:8) {
                    Text(state).font(.face(size:28,weight:.semibold)).foregroundStyle(Night.warm).contentTransition(.opacity)
                    Text(line).font(.face(.subheadline)).foregroundStyle(Night.soft).monospacedDigit()
                }.multilineTextAlignment(.center).frame(maxWidth:360)
            }.frame(maxWidth:.infinity)
            if let live, !live.info.claimed { claim(live) } else if role == .guest { join }
            if !trouble.isEmpty { Text(trouble).font(.face(.footnote)).foregroundStyle(Night.ember).fixedSize(horizontal:false,vertical:true) }
            if let work = live?.work { StationWorkRow(work:work) }
            if let live, role != .guest { parts(live) } else if live == nil, role == .owner { NightRows { row("doc.text",meshText("Make a profile"),"") { way.go(.profile(id)) }; PlateLine(inset:54); row("clock.arrow.circlepath",meshText("Copies of the settings"),all.copies(id).count.formatted()) { way.go(.stationPart(id,.copies)) } } }
            about
        }
        .onAppear { all.open = id }.onDisappear { all.leave(id) }.task { await all.reach(id) }
        .confirmationDialog(meshText("This device forgets the station. The station itself stays as it is."),isPresented:$forgetting,titleVisibility:.visible) { Button(meshText("Forget"),role:.destructive) { all.forget(id); way.back() } }
    }
    private var state:String { guard let live else { return meshText("Out of reach") }; if !live.info.claimed { return meshText("Waiting for an owner") }; return live.reach == .wifi ? meshText("Connected over Wi-Fi") : meshText("Connected over Bluetooth") }
    private var line:String {
        guard let live else { return StationNames.ago(all.station(id)?.seen) }
        guard let status = live.status else { return live.info.owner }
        return meshText("%lld devices",status.clients.count) + ", " + meshText("on for %@",MeshMailbox.time(status.up)) + (status.letters > 0 ? ", " + meshText("%lld letters",status.letters) : "")
    }
    private func claim(_ live:StationLive) -> some View {
        VStack(spacing:14) {
            NightRows(note:live.info.open ? meshText("The button on the board was held. For two minutes it can be taken without a code.") : meshText("The code was shown by the tool on the computer when it wrote the firmware. Or hold the BOOT button on the board for three seconds.")) {
                TextField(meshText("Name of the station"),text:$called).font(.face(.body)).padding(16); PlateLine()
                if !live.info.open { TextField(meshText("Code of the station"),text:$code).font(.face(size:17,design:.monospaced)).textInputAutocapitalization(.characters).autocorrectionDisabled().padding(16) }
            }
            NightButton(title:meshText("Make it mine")) { act { await all.claim(id,code,name:called.isEmpty ? StationNames.chip(live.info.chip) : called) } }.disabled(!live.info.open && code.count < 10)
        }
    }
    @ViewBuilder private var join:some View {
        if let card {
            switch all.asked(id) {
            case .waiting: Text(meshText("You have asked to join. The owner decides, and the answer finds you even when they are out of reach now.")).font(.face(.subheadline)).foregroundStyle(Night.warm).frame(maxWidth:.infinity).multilineTextAlignment(.center)
            case .no: Text(meshText("The owner has declined.")).font(.face(.subheadline)).foregroundStyle(Night.soft).frame(maxWidth:.infinity)
            default: NightButton(title:meshText("Join Network")) { way.go(.join(card)) }.frame(maxWidth:420).frame(maxWidth:.infinity)
            }
        }
    }
    @ViewBuilder private func parts(_ live:StationLive) -> some View {
        if role == .owner, !live.askers.isEmpty { NightRows(title:meshText("Wants to join")) { ForEach(live.askers) { one in
            HStack { VStack(alignment:.leading,spacing:3) { Text(one.name).font(.face(.body,.semibold)).foregroundStyle(Night.warm); if !one.note.isEmpty { Text(verbatim:one.note).font(.face(.footnote)).foregroundStyle(Night.soft) } }.frame(maxWidth:.infinity,alignment:.leading)
                Button(meshText("Decline")) { act { await all.act(id) { try await $0.change(one.id,.remove) } } }.foregroundStyle(Night.soft).frame(minHeight:44); Button(meshText("Let in")) { act { await all.act(id) { try await $0.change(one.id,.admit) } } }.foregroundStyle(Night.ember).padding(.leading,12).frame(minHeight:44) }.font(.face(.body,.semibold)).buttonStyle(.plain).padding(.horizontal,16).padding(.vertical,8)
        } } }
        NightRows {
            row("wifi",meshText("Connection"),live.samples.last.map { MeshNames.speed($0.into + $0.out) } ?? "") { way.go(.stationPart(id,.quality)) }; PlateLine(inset:54)
            row("books.vertical",meshText("Library"),live.status.map { $0.files.formatted() } ?? "") { way.go(.stationPart(id,.library)) }
            if role == .owner {
                PlateLine(inset:54); row("person.2",meshText("People"),live.people.count.formatted()) { way.go(.stationPart(id,.people)) }
                PlateLine(inset:54); row("envelope",meshText("Invitations"),all.passes.filter { $0.mine && $0.invite.card.id == id && $0.live }.count.formatted()) { way.go(.stationPart(id,.invites)) }
                PlateLine(inset:54); row("gearshape",meshText("Name and services"),"") { way.go(.stationPart(id,.services)) }
                PlateLine(inset:54); row("cpu",meshText("Firmware"),live.info.version) { way.go(.stationPart(id,.firmware)) }
                PlateLine(inset:54); row("shield",meshText("Security"),"") { way.go(.stationPart(id,.security)) }
            }
        }
        if live.status?.near.isEmpty == false { NightRows(title:meshText("Hears these stations")) { ForEach(live.status!.near) { one in PlateRow(title:one.name,detail:one.near.isEmpty ? "" : meshText("hears %lld more",one.near.count)) { Text(StationNames.signal(one.rssi)).font(.face(.footnote)).foregroundStyle(Night.soft) } } } }
    }
    @ViewBuilder private var about:some View {
        if let card {
            NightRows(title:meshText("About"),note:meshText("The fingerprint is the station. A name can be anything, but nobody else can have this fingerprint.")) {
                if !card.owner.isEmpty { fact(meshText("Owner"),card.owner); PlateLine() }
                fact(meshText("Trust"),all.trust(card).text); PlateLine()
                if let info = live?.info { fact(meshText("Board"),StationNames.chip(info.chip)); PlateLine(); fact(meshText("Offers"),StationServicesPart.names(info.services)); PlateLine(); fact(meshText("Places"),info.places.formatted()); PlateLine() }
                if let status = live?.status { fact(meshText("Power"),status.power.map { meshText("%lld percent",$0.part) } ?? meshText("This board cannot measure it")); PlateLine(); fact(meshText("Storage"),meshText("%1$@ of %2$@",MeshNames.size(status.used),MeshNames.size(status.total))); PlateLine() }
                VStack(alignment:.leading,spacing:6) { Text(meshText("Fingerprint")).font(.face(.footnote)).foregroundStyle(Night.soft); Text(verbatim:card.print).font(.face(size:15,design:.monospaced)).foregroundStyle(Night.warm).lineSpacing(5).textSelection(.enabled) }.frame(maxWidth:.infinity,alignment:.leading).padding(16)
                if all.station(id) != nil { PlateLine(); PlateRow(title:meshText("Forget"),destructive:true,action:{ forgetting = true }) }
            }
        }
    }
    private func fact(_ title:String,_ value:String) -> some View { HStack(alignment:.firstTextBaseline) { Text(title).foregroundStyle(Night.soft); Spacer(minLength:16); Text(value).foregroundStyle(Night.warm).multilineTextAlignment(.trailing).monospacedDigit() }.font(.face(.subheadline)).padding(.horizontal,16).padding(.vertical,13).accessibilityElement(children:.combine) }
    private func row(_ icon:String,_ title:String,_ value:String,_ go:@escaping ()->Void) -> some View { PlateRow(icon:icon,title:title,action:go) { HStack(spacing:8) { Text(value).font(.face(.subheadline)).monospacedDigit(); Mark(name:"chevron.forward",size:14) }.foregroundStyle(Night.soft) } }
    private func act(_ work:@escaping () async -> String?) { Task { trouble = await work() ?? ""; TouchFeedback.shared.play(trouble.isEmpty ? .success : .warning) } }
}
/// What is being carried right now, with the part that has really arrived.
struct StationWorkRow:View {
    let work:StationLive.Work
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack { Text(work.what == .firmware ? meshText("Writing firmware %@",work.name) : work.name).lineLimit(1); Spacer(); Text(work.done,format:.percent.precision(.fractionLength(0))).monospacedDigit().contentTransition(.numericText()) }.font(.face(.body,.semibold)).foregroundStyle(Night.warm)
            GeometryReader { box in Capsule().fill(Night.line).overlay(alignment:.leading) { Capsule().fill(Night.ember).frame(width:max(6,box.size.width * work.done)).shadow(color:Night.ember,radius:6) } }.frame(height:6).animation(.linear(duration:0.2),value:work.done)
            if work.rate > 0 { Text(MeshNames.speed(work.rate)).font(.face(.footnote)).foregroundStyle(Night.soft).monospacedDigit() }
        }.accessibilityElement(children:.combine)
    }
}
