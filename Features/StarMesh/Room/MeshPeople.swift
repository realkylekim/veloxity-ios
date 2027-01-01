import SwiftUI
import UserNotifications
import VisionKit

struct MeshScan:View {
    @State private var hub = StarMesh.shared.hub
    @State private var pasted = ""
    @State private var trouble = ""
    @Environment(\.meshWay) private var way
    var body:some View {
        MeshPane(meshText("Scan a card")) {
            if DataScannerViewController.isSupported { MeshScanner { take($0,true) }.frame(height:380).clipShape(RoundedRectangle(cornerRadius:28,style:.continuous)) }
            Plate(note:meshText("Paste a card only when it came straight from the person.")) {
                HStack { TextField(meshText("Or paste a card"),text:$pasted).font(.face(.body)).textInputAutocapitalization(.never).autocorrectionDisabled(); if !pasted.isEmpty { Button(meshText("Add")) { take(pasted,false) }.font(.face(.body,.semibold)) } }.padding(16)
            }
            if MeshSticker.can { Plate { PlateRow(icon:"sensor",title:meshText("Read an NFC tag"),action:{ MeshSticker.read { take($0,false) } }) } }
            if !trouble.isEmpty { Text(trouble).font(.face(.footnote)).foregroundStyle(.red).padding(.horizontal,16) }
        }
    }
    /// A card read by the camera is proof. A pasted one is only a card.
    private func take(_ text:String,_ seen:Bool) {
        if let data = StationProfile.read(code:text) { TouchFeedback.shared.play(.success); way.replace(.seen(data)); return }
        guard let pass = MeshHub.read(text.trimmingCharacters(in:.whitespacesAndNewlines)), let person = hub.meet(pass,trust:seen ? .verified : .known) else { trouble = meshText("This is not a StarMesh card."); return }
        TouchFeedback.shared.play(.success); way.replace(.person(person))
    }
}
private struct MeshScanner:UIViewControllerRepresentable {
    let found:(String)->Void
    func makeCoordinator() -> Eye { Eye(found) }
    func makeUIViewController(context:Context) -> DataScannerViewController { let made = DataScannerViewController(recognizedDataTypes:[.barcode(symbologies:[.qr])],isHighlightingEnabled:true); made.delegate = context.coordinator; try? made.startScanning(); return made }
    func updateUIViewController(_ page:DataScannerViewController,context:Context) {}
    static func dismantleUIViewController(_ page:DataScannerViewController,coordinator:Eye) { page.stopScanning() }
    final class Eye:NSObject,DataScannerViewControllerDelegate {
        let found:(String)->Void; private var done = false
        init(_ found:@escaping (String)->Void) { self.found = found }
        func dataScanner(_ page:DataScannerViewController,didAdd items:[RecognizedItem],allItems:[RecognizedItem]) { for case .barcode(let code) in items { if !done, let text = code.payloadStringValue, MeshHub.read(text) != nil || StationProfile.read(code:text) != nil { done = true; found(text) } } }
    }
}

struct MeshPersonPage:View {
    let id:MeshPersonID
    @State private var hub = StarMesh.shared.hub
    @State private var nick = ""
    @State private var blocking = false
    @Environment(\.meshWay) private var way
    var body:some View {
        MeshPane(hub.people[id]?.title ?? "") {
            if let person = hub.people[id] {
                Plate(note:person.nick.isEmpty || person.name.isEmpty ? nil : meshText("Calls themselves %@",person.name)) { TextField(meshText("Your name for them"),text:$nick).font(.face(.body)).padding(16).submitLabel(.done).onSubmit { hub.call(id,nick) } }
                Plate(title:meshText("Safety number"),note:person.trust == .verified ? meshText("Verified. You have checked in person that this is them.") : meshText("Compare it with the number on their device. If both are the same, nobody is in between.")) {
                    Text(verbatim:hub.digits(person)).font(.face(size:17,design:.monospaced)).lineSpacing(9).frame(maxWidth:.infinity).multilineTextAlignment(.center).padding(20).textSelection(.enabled); PlateLine()
                    PlateRow(icon:"checkmark.seal",title:meshText("Verified")) { Toggle("",isOn:Binding(get:{ hub.people[id]?.trust == .verified },set:{ hub.trust(id,$0 ? .verified : .known) })).labelsHidden().accessibilityLabel(meshText("Verified")) }
                }
                if let suite = hub.map.seals[person.address] { Plate(title:meshText("Connection now"),note:meshText("Holds also against a quantum computer. The keys change every few minutes, and old ones are forgotten.")) { PlateRow(icon:"lock.shield",tint:SheetKit.tint,title:MeshNames.name(hub.map.links[person.address] ?? .wifi),detail:MeshSuite.kem + ", " + suite.cipher) } }
                let shelf = hub.shelves[person.address] ?? []
                Plate {
                    if person.trust != .blocked { PlateRow(icon:"bubble.left",title:meshText("Message"),action:{ way.go(.talk(id)) }); PlateLine(); MeshMute(id:id); PlateLine() }
                    if !shelf.isEmpty { PlateRow(icon:"shippingbox",title:meshText("%lld things on the shelf",shelf.count),action:{ way.go(.shelf) }); PlateLine() }
                    PlateRow(icon:"hand.raised",title:person.trust == .blocked ? meshText("Unblock") : meshText("Block"),destructive:person.trust != .blocked,action:{ if person.trust == .blocked { hub.trust(id,.known) } else { blocking = true } })
                }
            }
        }
        .onAppear { nick = hub.people[id]?.nick ?? "" }.onDisappear { if nick != hub.people[id]?.nick ?? "" { hub.call(id,nick) } }
        .confirmationDialog(meshText("Block this person? Your device then neither hears nor connects to theirs."),isPresented:$blocking,titleVisibility:.visible) { Button(meshText("Block"),role:.destructive) { hub.trust(id,.blocked); TouchFeedback.shared.play(.warning) } }
    }
}

/// Nothing is told about this chat until it is switched back.
struct MeshMute:View {
    let id:String
    @State private var hub = StarMesh.shared.hub
    var body:some View {
        PlateRow(icon:hub.settings.muted.contains(id) ? "bell.slash" : "bell",title:meshText("Notifications")) {
            Toggle("",isOn:Binding(get:{ !hub.settings.muted.contains(id) },set:{ if $0 { hub.settings.muted.remove(id) } else { hub.settings.muted.insert(id); MeshNotice.clear(id) }; MeshNotice.badge(hub) })).labelsHidden().accessibilityLabel(meshText("Notifications"))
        }
    }
}

/// Every limit in one place. The same page is in the settings of the app.
struct MeshRules:View {
    @State private var hub = StarMesh.shared.hub
    @State private var name = ""
    @State private var denied = false
    private let megabyte = 1_000_000
    var body:some View {
        Plate(note:meshText("Devices with Veloxity find each other over Wi-Fi and Bluetooth, without internet.")) { flag(meshText("StarMesh"),\.on) }
        background
        Plate(title:meshText("Who can see me"),note:hub.settings.sight == .everyone ? meshText("Everyone in reach sees your name.") : hub.settings.sight == .known ? meshText("Only people you know recognize you. Others see a device without a name.") : meshText("This device finds others and does not announce itself.")) {
            HStack { Text(meshText("Name")).font(.face(.body)); TextField(hub.name,text:$name).font(.face(.body)).multilineTextAlignment(.trailing).submitLabel(.done).onSubmit(keep) }.padding(16); PlateLine()
            choice(meshText("Visible to"),\.sight,[(.everyone,meshText("Everyone")),(.known,meshText("People I know")),(.nobody,meshText("Nobody"))]); PlateLine()
            PlateRow(title:meshText("New address now"),detail:meshText("It also changes by itself every day."),action:{ TouchFeedback.shared.play(.confirm); Task { await hub.newAddress() } })
        }
        Plate(title:meshText("Chats")) {
            choice(meshText("Who may write to me"),\.receive,people); PlateLine()
            flag(meshText("Read receipts"),\.receipts); PlateLine()
            choice(meshText("Get files by themselves"),\.grab,sizes); PlateLine(); flag(meshText("Room of everyone nearby"),\.room)
        }
        notices
        Plate(title:meshText("Sharing"),note:meshText("What you give away is chosen on the shelf.")) {
            PlateRow(title:meshText("Share models and libraries")) { Toggle("",isOn:Binding(get:{ hub.settings.share },set:{ hub.settings.share = $0; StarMesh.shared.prepare() })).labelsHidden().accessibilityLabel(meshText("Share models and libraries")) }; PlateLine()
            choice(meshText("With"),\.shareTo,people.filter { $0.0 != .nobody }); PlateLine()
            choice(meshText("Speed for others"),\.sharePace,paces); PlateLine()
            choice(meshText("Space for things from others"),\.space,[5,10,20,50,100].map { (Int64($0) * 1_000_000_000,MeshNames.size(Int64($0) * 1_000_000_000)) })
        }
        Plate(title:meshText("Passing on"),note:meshText("Your device helps others reach each other. It cannot read what it passes on.")) {
            flag(meshText("Pass on for others"),\.relay); PlateLine()
            choice(meshText("Speed"),\.relayPace,paces); PlateLine()
            choice(meshText("Letters kept for people who are away"),\.store,[(0,meshText("None"))] + [16,64,256].map { ($0 * megabyte,MeshNames.size(Int64($0 * megabyte))) })
        }
        Plate(title:meshText("Lending my model"),note:lending) {
            choice(meshText("Who may ask it"),\.mind,people); PlateLine()
            choice(meshText("Time in a day"),\.mindMinutes,[5,20,60,240].map { ($0,Duration.seconds($0 * 60).formatted(.units(allowed:[.hours,.minutes],width:.wide))) }); PlateLine()
            flag(meshText("Only while charging"),\.mindCharging)
        }
        Plate(title:meshText("Battery"),note:meshText("Below this, in Low Power Mode or when it is hot, the device stops passing on, sharing and lending. Your own chats go on.")) {
            choice(meshText("Rest below"),\.battery,[0.1,0.2,0.3,0.5].map { ($0,L10n.percent($0)) }); PlateLine(); flag(meshText("Use Bluetooth"),\.bluetooth)
        }
        .onAppear { name = hub.settings.name }.onDisappear(perform:keep)
    }
    private var notices:some View {
        Plate(title:meshText("Notifications"),note:denied ? meshText("Notifications are off for Veloxity, so this has no effect.") : meshText("Made on this device. No server knows that something arrived.")) {
            let title = meshText("Tell me when something arrives")
            PlateRow(title:title) { Toggle("",isOn:Binding(get:{ hub.settings.notices },set:{ hub.settings.notices = $0; if $0 { MeshNotice.ask() }; MeshNotice.badge(hub) })).labelsHidden().accessibilityLabel(title) }
            if denied { PlateLine(); PlateRow(title:meshText("Change it in the Settings app"),action:{ if let url = URL(string:UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) } }) }
        }.task { denied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied }
    }
    private var background:some View {
        let keeper = StarMesh.shared.keeper, lost = hub.settings.keep && keeper.leave == .refused
        return Plate(title:meshText("In the background"),note:meshText("iOS lets an app run on only while it uses your location. Veloxity asks for it for this reason alone; where you are is not looked at, stored or sent. The location mark stays on, it uses battery, and iOS can still stop it. Dot and your model answer others only while Veloxity is open.")) {
            let keep = meshText("Keep going when Veloxity is not open")
            PlateRow(title:keep,detail:lost ? meshText("Location access is off for Veloxity, so this has no effect.") : "") { Toggle("",isOn:Binding(get:{ hub.settings.keep },set:{ keeper.turn($0) })).labelsHidden().accessibilityLabel(keep) }
            if hub.settings.keep, !lost {
                PlateLine()
                PlateRow(title:meshText("Come back after iOS closed it"),detail:meshText("Needs location access set to Always. iOS then wakes Veloxity when you have moved about 500 meters.")) { Toggle("",isOn:Binding(get:{ hub.settings.rouse },set:{ keeper.rouse($0) })).labelsHidden().accessibilityLabel(meshText("Come back after iOS closed it")) }
            }
            if lost || (hub.settings.keep && hub.settings.rouse && keeper.leave == .open) {
                PlateLine(); PlateRow(title:meshText("Change it in the Settings app"),action:{ if let url = URL(string:UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } })
            }
        }
    }
    private var lending:String { StarMesh.model.map { meshText("%1$@ answers here. Used today: %2$@.",$0.name,Duration.seconds(StarMesh.used).formatted(.units(allowed:[.hours,.minutes,.seconds],width:.wide,maximumUnitCount:1))) } ?? meshText("Install a model in Local Model Hub first.") }
    private func keep() { let new = String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(32)); if hub.settings.name != new { hub.settings.name = new } }
    private var people:[(MeshSettings.People,String)] { [(.everyone,meshText("Everyone")),(.known,meshText("People I know")),(.verified,meshText("Verified people")),(.nobody,meshText("Nobody"))] }
    private var sizes:[(Int64,String)] {
        let some:[(Int64,String)] = [Int64(25_000_000),100_000_000,500_000_000].map { ($0,meshText("Up to %@",MeshNames.size($0))) }
        return [(0,meshText("Never"))] + some + [(Int64.max,meshText("Always"))]
    }
    private var paces:[(Int,String)] { [(0,meshText("No limit"))] + [500_000,2_000_000,10_000_000].map { ($0,meshText("%@ per second",MeshNames.size(Int64($0)))) } }
    private func flag(_ title:String,_ path:WritableKeyPath<MeshSettings,Bool>) -> some View { PlateRow(title:title) { Toggle("",isOn:Binding(get:{ hub.settings[keyPath:path] },set:{ hub.settings[keyPath:path] = $0 })).labelsHidden().accessibilityLabel(title) } }
    private func choice<V:Hashable>(_ title:String,_ path:WritableKeyPath<MeshSettings,V>,_ options:[(V,String)]) -> some View {
        PlateRow(title:title) { Choice(title,selection:Binding(get:{ hub.settings[keyPath:path] },set:{ hub.settings[keyPath:path] = $0 })) { ForEach(options,id:\.0) { Text(verbatim:$0.1).tag($0.0) } } }
    }
}
