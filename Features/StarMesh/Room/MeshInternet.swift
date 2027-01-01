import SwiftUI

extension MeshNames {
    static func speed(_ bytes:Double) -> String { meshText("%@ per second",size(Int64(max(0,bytes)))) }
    static func delay(_ seconds:Double) -> String { Duration.milliseconds(Int(seconds * 1000)).formatted(.units(allowed:[.milliseconds],width:.abbreviated)) }
    static func refusal(_ why:UInt8) -> String {
        switch NetFrame.Refusal(rawValue:why) { case .people: meshText("Only for people its owner knows"); case .full: meshText("All places are taken"); case .spent: meshText("Its share for today is used up"); case .battery: meshText("Its battery is low"); case .late,.off: meshText("Not sharing any more"); default: meshText("Does not answer") }
    }
    static func way(_ way:MeshExitSign.Way) -> String { switch way { case .wifi: "Wi-Fi"; case .mobile: meshText("Mobile data"); case .wired: "Ethernet"; case .other: meshText("Other network") } }
}

/// The internet of someone near for this whole device, and that of this device for others. The exits stand on the ground as
/// lamps, as far away as they are. Once one of them lets this device through, the sun comes up.
struct MeshInternet:View {
    @State private var hub = StarMesh.shared.hub
    @State private var gate = StarMesh.shared.gate
    @Environment(\.meshWay) private var way
    var body:some View {
        MeshPane(meshText("Internet from nearby")) {
            VStack(spacing:0) {
                MeshSkyView(chosen:pick,middle:way.seat.place.middle).frame(height:380).padding(.horizontal,-way.seat.place.side)
                VStack(spacing:10) {
                    Text(title).font(.face(size:28,weight:.semibold)).foregroundStyle(Night.warm).fixedSize(horizontal:false,vertical:true).contentTransition(.opacity)
                    if gate.state == .on { numbers } else { Text(words).font(.face(.subheadline)).foregroundStyle(Night.soft).fixedSize(horizontal:false,vertical:true) }
                }.multilineTextAlignment(.center).frame(maxWidth:360).animation(.snappy(duration:0.3),value:gate.state)
                NightButton(title:gate.active ? meshText("Disconnect") : meshText("Connect"),quiet:gate.active) { TouchFeedback.shared.play(.confirm); if gate.active { Task { await gate.disconnect() } } else { connect() } }.frame(maxWidth:420).padding(.top,22)
            }.frame(maxWidth:.infinity)
            if !open.isEmpty { NightRows { ForEach(open) { node in if node.id != open.first?.id { PlateLine() }
                PlateRow(title:MeshNames.title(hub,node),detail:detail(node),action:{ pick.wrappedValue = node.id }) { if gate.report.exits.contains(where:{ $0.id == node.id && $0.main }) { Text(meshText("In use")).font(.face(.footnote)).foregroundStyle(Night.ember) } else if pick.wrappedValue == node.id { Mark(name:"checkmark",size:17).foregroundStyle(Night.ember) } }
            } } }
            VStack(alignment:.leading,spacing:26) {
                NightScale(title:meshText("Farthest exit"),options:[1,2,4,8].map { ($0,$0 == 1 ? meshText("Connected directly") : meshText("%lld steps away",$0)) },grows:true,value:bind(\.steps))
                NightScale(title:meshText("Take exits from"),options:[(MeshSettings.People.verified,meshText("Verified people")),(.known,meshText("People I know")),(.everyone,meshText("Everyone"))],grows:true,value:bind(\.people))
                NightScale(title:meshText("Apps"),options:[(NetWish.Reach.all,meshText("All of them")),(.listed,meshText("Only my rules"))],value:bind(\.reach))
            }.padding(.top,18)
            NightRows(note:meshText("iOS always keeps a few things outside: calls and messages of the mobile network, the local network, and its own first connections. Everything else goes through.")) {
                flag(meshText("Block the internet without an exit"),meshText("Nothing leaves this device outside the tunnel, also while it looks for another exit."),\.strict); PlateLine()
                flag(meshText("Connect by itself"),meshText("As soon as an app wants the internet."),\.demand); PlateLine()
                flag(meshText("Use several exits at once"),"",\.spread)
            }
            NightRows(note:meshText("The owner of an exit can see which addresses you open, like any network can. Devices on the way there cannot.")) {
                PlateRow(title:meshText("My rules"),detail:hub.settings.wish.rules.isEmpty ? meshText("None") : "\(hub.settings.wish.rules.count)",action:{ way.go(.ways) }) { chevron }; PlateLine()
                PlateRow(title:meshText("Share my internet"),detail:hub.settings.terms.on ? (hub.guests == 0 ? meshText("On, nobody uses it now") : meshText("%lld devices use it now",hub.guests)) : meshText("Off"),action:{ way.go(.sharing) }) { chevron }
            }
        }
    }
    private func connect() { Task { if !hub.settings.on { hub.settings.on = true }; await StarMesh.shared.connect() } }
    /// The planet above shows the exits as lights with a beam. Touching one chooses it, touching it again leaves the choice to StarMesh.
    private var pick:Binding<MeshAddress?> {
        func owner(_ node:MeshMap.Node) -> MeshPersonID? { hub.person(at:node)?.id ?? node.card?.id }
        return Binding(get:{ hub.settings.wish.exit.isEmpty ? nil : open.first { owner($0) == hub.settings.wish.exit }?.id },set:{ id in
            let one = id.flatMap { id in open.first { $0.id == id } }.flatMap(owner) ?? ""
            StarMesh.shared.wish { $0.exit = one == $0.exit ? "" : one }
        })
    }
    private func flag(_ title:String,_ note:String,_ path:WritableKeyPath<NetWish,Bool>) -> some View { PlateRow(title:title,detail:note) { Toggle("",isOn:bind(path)).labelsHidden().accessibilityLabel(title) } }
    private func bind<V>(_ path:WritableKeyPath<NetWish,V>) -> Binding<V> { Binding(get:{ hub.settings.wish[keyPath:path] },set:{ new in StarMesh.shared.wish { $0[keyPath:path] = new } }) }
    private var chevron:some View { Mark(name:"chevron.forward",size:14).foregroundStyle(SheetKit.soft) }
    private var open:[MeshMap.Node] { hub.map.nodes.values.filter { $0.exit != nil && $0.steps != nil }.sorted { ($0.steps!,$0.id) < ($1.steps!,$1.id) } }
    private var title:String {
        switch gate.state {
        case .on: meshText("Online through %@",gate.report.exits.first(where:\.main).map(name) ?? "")
        case .searching: meshText("Looking for an exit"); case .asking,.starting: meshText("Connecting"); case .ending: meshText("Disconnecting")
        case .failed: meshText("It could not connect")
        case .off: open.isEmpty ? meshText("Nobody nearby shares the internet") : open.count == 1 ? meshText("1 device nearby shares its internet") : meshText("%lld devices nearby share their internet",open.count)
        }
    }
    private var words:String {
        switch gate.state {
        case .failed(let why): why
        case .searching: hub.settings.wish.strict ? meshText("Until one is found, nothing leaves this device. Chats, files and models of StarMesh go on.") : meshText("Until one is found, this device uses its own internet.")
        default: open.isEmpty ? meshText("You can connect now. As soon as a device in reach shares its internet, all apps here use it.") : meshText("All apps here can use it. Tap a light to choose that exit, or let StarMesh take the best one.")
        }
    }
    private func name(_ one:NetReport.Exit) -> String { one.person.flatMap { hub.people[$0]?.title } ?? (one.name.isEmpty ? meshText("Hidden node") : one.name) }
    private var numbers:some View {
        let one = gate.report, main = one.exits.first(where:\.main)
        return VStack(spacing:6) {
            HStack(spacing:22) { figure("arrow.down",MeshNames.speed(one.downRate)); figure("arrow.up",MeshNames.speed(one.upRate)) }
            Text([main?.delay.map(MeshNames.delay),main.flatMap { $0.loss > 0.004 ? meshText("%@ lost",L10n.percent($0.loss)) : nil },meshText("%@ so far",MeshNames.size(one.down + one.up))].compactMap(\.self).joined(separator:", ")).font(.face(.footnote)).foregroundStyle(SheetKit.soft).monospacedDigit()
            if let suite = one.suite { HStack(spacing:7) { Mark(name:"lock.shield",size:15); Text(verbatim:MeshSuite.kem + ", " + suite.cipher) }.font(.face(.footnote)).foregroundStyle(SheetKit.soft) }
        }
    }
    private func figure(_ icon:String,_ text:String) -> some View { HStack(spacing:7) { Mark(name:icon,size:16).foregroundStyle(SheetKit.tint); Text(text).font(.face(.body,.medium)).monospacedDigit().contentTransition(.numericText()) } }
    private func detail(_ node:MeshMap.Node) -> String {
        guard let sign = node.exit else { return "" }
        return [MeshNames.way(sign.way),MeshNames.detail(node),sign.free == 0 ? meshText("All places are taken") : sign.known ? meshText("Only for people its owner knows") : nil].compactMap(\.self).joined(separator:", ")
    }
}
/// What the owner of this device lets others have of its internet.
struct MeshSharing:View {
    @State private var hub = StarMesh.shared.hub
    @State private var asking = false
    var body:some View {
        MeshPane(meshText("Share my internet")) {
            Plate(note:meshText("Others then reach the internet through this device, and websites see it as yours. Your home network stays closed to them, and mail servers are blocked.")) {
                PlateRow(title:meshText("Share my internet"),detail:state) { Toggle("",isOn:Binding(get:{ hub.settings.terms.on },set:{ if $0 { asking = true } else { hub.settings.terms.on = false } })).labelsHidden().accessibilityLabel(meshText("Share my internet")) }
            }
            Plate(title:meshText("Which one")) { flag("Wi-Fi",\.wifi); PlateLine(); flag(meshText("Mobile data"),\.mobile); PlateLine(); flag(meshText("Other networks"),\.other) }
            Plate(title:meshText("For whom")) {
                pick(meshText("Allowed"),\.people,[(.verified,meshText("Verified people")),(.known,meshText("People I know")),(.everyone,meshText("Everyone"))]); PlateLine()
                pick(meshText("Devices at once"),\.most,[1,2,4,8].map { ($0,"\($0)") })
            }
            limits
        }
        .confirmationDialog(meshText("Let others use the internet of this device?"),isPresented:$asking,titleVisibility:.visible) { Button(meshText("Share")) { if hub.settings.terms.until.map({ $0 < Date() }) == true { hub.settings.terms.until = nil }; hub.settings.terms.on = true; if !hub.settings.on { hub.settings.on = true }; TouchFeedback.shared.play(.confirm) } } message:{ Text(meshText("What they do counts as coming from your connection, and it uses your data and battery. You can stop at any time.")) }
    }
    private var limits:some View {
        let free = meshText("No limit")
        let day:[(Int64,String)] = [(0,free)] + [500,2000,10_000,50_000].map { (n:Int64) in (n * 1_000_000,MeshNames.size(n * 1_000_000)) }
        let pace:[(Int,String)] = [(0,free)] + [250_000,1_000_000,5_000_000].map { (n:Int) in (n,MeshNames.speed(Double(n))) }
        let low:[(Double,String)] = [0.1,0.2,0.3,0.5].map { (n:Double) in (n,L10n.percent(n)) }
        return Plate(title:meshText("Limits"),note:meshText("Used by others today: %@",MeshNames.size(StarMesh.given))) {
            pick(meshText("In a day"),\.quota,day); PlateLine(); pick(meshText("Speed"),\.pace,pace); PlateLine(); pick(meshText("Rest below"),\.battery,low); PlateLine()
            PlateRow(title:meshText("Ends"),detail:hub.settings.terms.until.map { $0.formatted(date:.omitted,time:.shortened) } ?? "") { ends }
        }
    }
    private var ends:some View {
        // What was chosen is a moment. The list offers how far away it is.
        let left = hub.settings.terms.until.map { $0.timeIntervalSinceNow / 3600 }, near = left.flatMap { left in [1,3,8].min { abs(Double($0) - left) < abs(Double($1) - left) } } ?? 0
        return Choice(meshText("Ends"),selection:Binding(get:{ near },set:{ hub.settings.terms.until = $0 == 0 ? nil : Date() + Double($0) * 3600 })) {
            Text(meshText("When I turn it off")).tag(0)
            ForEach([1,3,8],id:\.self) { Text(meshText("In %@",MeshMailbox.time(Double($0) * 3600))).tag($0) }
        }
    }
    private var state:String { !hub.settings.terms.on ? "" : hub.tunnelled ? meshText("Paused while this device is connected through others") : hub.sign == nil ? meshText("Waiting, by the limits below") : hub.guests == 0 ? meshText("On, nobody uses it now") : meshText("%lld devices use it now",hub.guests) }
    private func flag(_ title:String,_ path:WritableKeyPath<NetTerms,Bool>) -> some View { PlateRow(title:title) { Toggle("",isOn:Binding(get:{ hub.settings.terms[keyPath:path] },set:{ hub.settings.terms[keyPath:path] = $0 })).labelsHidden().accessibilityLabel(title) } }
    private func pick<V:Hashable>(_ title:String,_ path:WritableKeyPath<NetTerms,V>,_ options:[(V,String)]) -> some View {
        PlateRow(title:title) { Choice(title,selection:Binding(get:{ hub.settings.terms[keyPath:path] },set:{ hub.settings.terms[keyPath:path] = $0 })) { ForEach(options,id:\.0) { Text(verbatim:$0.1).tag($0.0) } } }
    }
}
/// Names and addresses that go another way than the rest.
struct MeshWays:View {
    @State private var hub = StarMesh.shared.hub
    @State private var what = ""
    @State private var chosen = NetRule.Way.direct
    var body:some View {
        MeshPane(meshText("My rules")) {
            Plate(note:meshText("A name like example.com counts for everything below it. A range looks like 10.0.0.0/8. The first rule that fits wins.")) {
                TextField(meshText("Name or address"),text:$what).font(.face(.body)).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).padding(16); PlateLine()
                PlateRow(title:meshText("Goes")) { Choice(meshText("Goes"),selection:$chosen) { ForEach(NetRule.Way.allCases,id:\.self) { Text(name($0)).tag($0) } } }; PlateLine()
                PlateRow(icon:"plus",tint:SheetKit.tint,title:meshText("Add"),action:{ let one = what.trimmingCharacters(in:.whitespacesAndNewlines); guard !one.isEmpty else { return }; StarMesh.shared.wish { $0.rules.append(.init(what:one,way:chosen)) }; what = "" })
            }
            if !hub.settings.wish.rules.isEmpty { Plate { ForEach(hub.settings.wish.rules) { rule in
                if rule.id != hub.settings.wish.rules.first?.id { PlateLine() }
                PlateRow(title:rule.what,detail:name(rule.way)) { Button { StarMesh.shared.wish { $0.rules.removeAll { $0.id == rule.id } } } label:{ Mark(name:"xmark",size:15).foregroundStyle(SheetKit.soft).frame(width:44,height:44) }.buttonStyle(.plain).accessibilityLabel(L10n.string("Delete",table:.common)) }
            } } }
        }
    }
    private func name(_ way:NetRule.Way) -> String { switch way { case .mesh: meshText("Through StarMesh"); case .direct: meshText("Straight out"); case .block: meshText("Nowhere") } }
}
