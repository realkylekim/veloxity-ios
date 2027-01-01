import SwiftUI

/// Letters that are on their way without a connection: those from here, and those this device takes along for others.
struct MeshMailbox:View {
    @State private var hub = StarMesh.shared.hub
    @Environment(\.meshWay) private var way
    private var carries:Binding<Bool> { Binding(get:{ hub.settings.relay && hub.settings.store > 0 },set:{ on in if on { hub.settings.relay = true; if hub.settings.store == 0 { hub.settings.store = 64_000_000 } } else { hub.settings.store = 0 } }) }
    var body:some View {
        let mail = hub.map.mail.compactMap { one in hub.message(one).map { (one,$0.chat,$0.entry) } }
        MeshPane(meshText("Mailbox")) {
            VStack(spacing:0) {
                MeshSkyView(chosen:.constant(nil),middle:way.seat.place.middle,post:mail.map { one,_,entry in (Float(Date().timeIntervalSince(entry.note.at) / max(1,one.until.timeIntervalSince(entry.note.at))),one.given,one.sort == .urgent) },held:hub.map.held).frame(height:360).padding(.horizontal,-way.seat.place.side)
                VStack(spacing:10) {
                    Text(mail.isEmpty ? meshText("Everything you wrote has arrived") : mail.count == 1 ? meshText("1 letter is on its way") : meshText("%lld letters are on their way",mail.count)).font(.face(size:28,weight:.semibold)).foregroundStyle(Night.warm).fixedSize(horizontal:false,vertical:true)
                    Text(mail.isEmpty ? meshText("When someone is out of reach, their message waits here. Devices you meet take copies along and hand them on, until one of them meets the person.") : meshText("Each light is a letter, as far along as its time has run. A spark beside it is a device that carries a copy.")).font(.face(.subheadline)).foregroundStyle(Night.soft).fixedSize(horizontal:false,vertical:true)
                }.multilineTextAlignment(.center).frame(maxWidth:360)
            }.frame(maxWidth:.infinity)
            if !mail.isEmpty { NightRows { ForEach(mail,id:\.0.id) { one,chat,entry in if one.id != mail.first?.0.id { PlateLine() }; letter(one,chat,entry) } } }
            NightScale(title:meshText("Keep trying for"),options:MeshPost.choices.map { ($0,Self.time(Double($0))) },grows:true,value:Binding(get:{ hub.settings.life },set:{ hub.settings.life = $0 })).padding(.top,12)
            NightRows(note:help) { PlateRow(title:meshText("Take letters of others along"),detail:held) { Toggle("",isOn:carries).labelsHidden().accessibilityLabel(meshText("Take letters of others along")) } }
        }
    }
    private var held:String { !carries.wrappedValue || hub.map.held == 0 ? meshText("They are closed. This device cannot read them.") : hub.map.held == 1 ? meshText("1 closed letter of others is here, %@.",MeshNames.size(Int64(hub.map.weight))) : meshText("%1$lld closed letters of others are here, %2$@.",hub.map.held,MeshNames.size(Int64(hub.map.weight))) }
    private var help:String { hub.map.helped == 0 ? "" : hub.map.helped == 1 ? meshText("1 letter arrived with the help of this device") : meshText("%lld letters arrived with the help of this device",hub.map.helped) }
    static func time(_ seconds:Double) -> String { Duration.seconds(max(60,seconds)).formatted(.units(allowed:[.days,.hours,.minutes],width:.wide,maximumUnitCount:1)) }
    /// What is known of a letter: to whom, how many carry it, how long it has.
    private func letter(_ one:MeshMap.Mail,_ chat:MeshChat,_ entry:MeshEntry) -> some View {
        HStack(alignment:.top,spacing:12) {
            VStack(alignment:.leading,spacing:4) {
                Text(hub.title(chat)).font(.face(size:19,weight:.semibold)).foregroundStyle(Night.warm).lineLimit(1)
                Text(MeshNames.line(entry)).font(.face(.subheadline)).foregroundStyle(Night.warm.opacity(0.8)).lineLimit(2)
                Text((one.given == 0 ? meshText("Nobody has taken it along yet") : one.given == 1 ? meshText("1 device took it along") : meshText("%lld devices took it along",one.given)) + ", " + meshText("%@ left",Self.time(one.until.timeIntervalSinceNow))).font(.face(.footnote)).foregroundStyle(Night.soft)
            }.frame(maxWidth:.infinity,alignment:.leading)
            if one.sort == .urgent { Text(meshText("Urgent")).font(.face(.footnote,.semibold)).foregroundStyle(Night.ember).frame(minHeight:36) }
            else { Button { TouchFeedback.shared.play(.confirm); hub.hurry(entry.id,in:chat.id) } label:{ Text(meshText("Make urgent")).font(.face(.footnote,.semibold)).foregroundStyle(Night.warm).padding(.horizontal,14).frame(minHeight:36).contentShape(Capsule()) }.buttonStyle(.plain).modifier(GlassShape(shape:Capsule())) }
        }.padding(16).contentShape(Rectangle()).onTapGesture { way.go(.talk(chat.id)) }.accessibilityElement(children:.contain)
    }
}
