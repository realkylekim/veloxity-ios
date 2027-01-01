import SwiftUI
import UniformTypeIdentifiers

/// Makes a profile for one station from what that station really is set to, shows all of it, signs it and hands it on.
struct StationMakePage:View {
    let id:String
    @State private var all = StarMesh.shared.stations
    @State private var made:StationProfile?
    @State private var wifi = true
    @State private var mobile = false
    @State private var net = false
    @State private var days = 0
    @State private var data:Data?
    @State private var trouble = ""
    @State private var signer:StationSeal.Signer?
    @State private var picking = false
    @State private var asking:Data?
    @State private var word = ""
    @State private var file:URL?
    @State private var giving = false
    @State private var code = false
    @Environment(\.meshWay) private var way
    private static let numbers = "station.versions"
    private var profile:StationProfile? {
        guard var one = made else { return nil }
        if !wifi { one.wifi = nil }; if !mobile { one.cellular = nil }; if !net { one.net = nil }
        one.until = days == 0 ? nil : Calendar.current.startOfDay(for:Date() + Double(days + 1) * 86_400)
        return one
    }
    var body:some View {
        MeshPane(meshText("Make a profile")) {
            if let data, let seen = StationProfile.read(data) { finished(data,seen) } else if made != nil { form } else { InkState(kind:.offline,title:meshText("Out of reach"),detail:meshText("Come near the station once, so that the profile holds what it is really set to.")) }
        }
        .task { if made == nil, let card = all.station(id)?.card { if all.lives[id] != nil { _ = await all.act(id) { try await $0.readConfig() } }
            let set = all.lives[id]?.config; if let set { made = StationProfile(card:card,version:(UserDefaults.standard.dictionary(forKey:Self.numbers)?[id] as? Int ?? 0) + 1,wifi:.init(name:set.ssid,pass:set.pass),cellular:.init(apn:""),net:.init(name:card.name)) } } }
        .fileImporter(isPresented:$picking,allowedContentTypes:[.pkcs12]) { if case .success(let url) = $0 { let scoped = url.startAccessingSecurityScopedResource(); asking = try? Data(contentsOf:url); if scoped { url.stopAccessingSecurityScopedResource() } } }
        .alert(meshText("Password of the certificate"),isPresented:Binding(get:{ asking != nil },set:{ if !$0 { asking = nil; word = "" } })) { SecureField(meshText("Password"),text:$word); Button(meshText("Use it")) { do { signer = try StationSeal.file(asking ?? Data(),word); trouble = "" } catch { trouble = meshText("The certificate could not be opened. Check the password.") }; asking = nil; word = "" }; Button(L10n.string("Cancel",table:.common),role:.cancel) {} } message:{ Text(meshText("It is only used for this profile and not kept.")) }
        .sheet(item:$file) { StationShare(items:[$0]) }
        .sheet(isPresented:$giving) { StationGive { person in giving = false; guard let data else { return }; Task { trouble = await all.invite(all.station(id)!.card,.profile(data,name:made?.name ?? ""),to:person,days:days == 0 ? 14 : min(14,days)) ?? ""; if trouble.isEmpty { TouchFeedback.shared.play(.success); way.replace(.stationPart(id,.invites)) } } } }
    }
    @ViewBuilder private var form:some View {
        NightRows(title:meshText("What is in it")) {
            PlateRow(title:"Wi-Fi",detail:made?.wifi?.name ?? "") { Toggle("",isOn:$wifi).labelsHidden().accessibilityLabel("Wi-Fi") }; PlateLine()
            PlateRow(title:meshText("Mobile network access"),detail:meshText("The access point of a private network. Takes the place of what the SIM brings.")) { Toggle("",isOn:$mobile.animation(.snappy(duration:0.25))).labelsHidden().accessibilityLabel(meshText("Mobile network access")) }
            if mobile { TextField(meshText("Access point (APN)"),text:text(\.cellular!.apn)).font(.face(.body)).autocorrectionDisabled().textInputAutocapitalization(.never).padding(16); TextField(meshText("User, if there is one"),text:text(\.cellular!.user)).font(.face(.body)).autocorrectionDisabled().textInputAutocapitalization(.never).padding(16); if made?.cellular?.user.isEmpty == false { SecureField(meshText("Password"),text:text(\.cellular!.pass)).font(.face(.body)).padding(16) } }
            PlateLine()
            PlateRow(title:meshText("Private mobile network"),detail:meshText("Tells iOS that a SIM belongs to a private network, and when to prefer it.")) { Toggle("",isOn:$net.animation(.snappy(duration:0.25))).labelsHidden().accessibilityLabel(meshText("Private mobile network")) }
            if net { TextField(meshText("Name of the network"),text:text(\.net!.name)).font(.face(.body)).padding(16); PlateRow(title:meshText("Prefer it over Wi-Fi")) { Toggle("",isOn:Binding(get:{ made?.net?.prefer ?? false },set:{ made?.net?.prefer = $0 })).labelsHidden().accessibilityLabel(meshText("Prefer it over Wi-Fi")) } }
        }
        if mobile || net { Text(meshText("A profile is no ticket into a mobile network. That takes a SIM or eSIM of that very network, equipment that runs it, and a licence for the band.")).font(.face(.footnote)).foregroundStyle(Night.ember) }
        NightScale(title:meshText("Removes itself after"),options:[(0,meshText("Never")),(7,Self.span(7)),(30,Self.span(30)),(365,Self.span(365))],value:$days)
        NightRows(title:meshText("Signature"),note:signer == nil ? meshText("Signed by this device, iOS says Not Verified: it shows that nothing was changed, but no authority vouches for the name. With a certificate from an authority that iOS trusts, it says Verified.") : "") {
            PlateRow(title:signer?.name ?? meshText("Key of this device"),detail:signer == nil ? "" : meshText("Your certificate")) { Button(signer == nil ? meshText("Use a certificate") : meshText("Remove")) { if signer == nil { picking = true } else { signer = nil } }.font(.face(.footnote,.semibold)).foregroundStyle(Night.ember) }
        }
        StationTrouble(text:trouble)
        NightButton(title:meshText("Show the profile")) {
            guard let profile else { return }; if let fault = profile.fault { trouble = fault; return }
            do { data = try StationSeal.close(profile.plist(),signer ?? StationSeal.own(all.me,all.myName)); trouble = ""; var kept = UserDefaults.standard.dictionary(forKey:Self.numbers) ?? [:]; kept[id] = profile.version; UserDefaults.standard.set(kept,forKey:Self.numbers) } catch { trouble = meshText("The profile could not be signed.") }
        }
    }
    @ViewBuilder private func finished(_ data:Data,_ seen:StationProfile.Seen) -> some View {
        StationProfileView(seen:seen,station:all.station(id)?.card)
        StationTrouble(text:trouble)
        NightButton(title:meshText("Send through StarMesh")) { giving = true }
        NightButton(title:meshText("AirDrop or Files"),quiet:true) { let to = FileManager.default.temporaryDirectory.appending(path:"\(StationLive.plain(made?.name ?? "station"))-v\(seen.version).mobileconfig"); if (try? data.write(to:to,options:.completeFileProtection)) != nil { file = to } }
        if wifi || StationProfile.code(data) != nil { NightButton(title:code ? meshText("Hide the code") : meshText("Show as a code"),quiet:true) { code.toggle() } }
        if code {
            if let text = StationProfile.code((try? profile?.plist()) ?? data) ?? StationProfile.code(data) { plate(text,meshText("The profile, for Scan in StarMesh")) }
            if wifi, let own = made?.wifi { plate(StationProfile.wifiCode(own),meshText("Only the Wi-Fi, for any camera")) }
        }
        NightButton(title:meshText("Install on this device"),quiet:true) { Task { trouble = await StationDoor.hand(data) ? "" : meshText("The profile could not be handed to iOS. Save it to Files and open it there.") } }
        NightButton(title:meshText("Change something"),quiet:true) { self.data = nil; code = false }
    }
    private func plate(_ text:String,_ title:String) -> some View { VStack(spacing:10) { QRPlate(text:text).foregroundStyle(.black).padding(18).aspectRatio(1,contentMode:.fit).frame(maxWidth:340).background(.white,in:RoundedRectangle(cornerRadius:24,style:.continuous)); Text(title).font(.face(.footnote)).foregroundStyle(Night.soft) }.frame(maxWidth:.infinity) }
    private static func span(_ days:Int) -> String { Duration.seconds(days * 86_400).formatted(.units(allowed:[.days],width:.wide)) }
    private func text(_ path:WritableKeyPath<StationProfile,String>) -> Binding<String> { Binding(get:{ made.map { $0[keyPath:path] } ?? "" },set:{ made?[keyPath:path] = $0 }) }
}
/// Someone from StarMesh with whom a shared secret exists, so that a letter can be closed for them alone.
struct StationGive:View {
    let pick:(MeshPersonID)->Void
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        let people = StarMesh.shared.hub.people.values.filter { $0.trusted && $0.secret != nil }.sorted { $0.title < $1.title }
        SheetPage(title:meshText("Choose a person"),close:{ dismiss() }) {
            if people.isEmpty { InkState(kind:.people,title:meshText("Nobody yet"),detail:meshText("Meet someone in StarMesh first. The invitation is closed for them alone.")) }
            else { Plate { ForEach(people) { one in if one.id != people.first?.id { PlateLine() }; PlateRow(title:one.title,detail:one.trust == .verified ? meshText("Verified") : "",action:{ pick(one.id) }) } } }
        }
    }
}
