import SwiftUI

/// Conversations that stay between the devices in them.
struct MeshTalks:View {
    @State private var hub = StarMesh.shared.hub
    @State private var erasing:MeshChat?
    @Environment(\.meshWay) private var way
    var body:some View {
        MeshPane(meshText("Chats")) {
            Plate { PlateRow(icon:"network",title:meshText("Everyone nearby"),detail:hub.settings.room ? (hub.room.last.map { ($0.author == nil ? hub.name : $0.name) + ": " + $0.note.text } ?? meshText("Nobody has written yet")) : meshText("Off"),action:{ way.go(.room) }) { Mark(name:"chevron.forward",size:14).foregroundStyle(SheetKit.soft) } }
            if !hub.requests.isEmpty { Plate(title:meshText("Requests"),note:meshText("They do not see whether you have read this. Files from them are not taken.")) { rows(hub.requests) } }
            if hub.talks.isEmpty {
                VStack(spacing:10) { Mark(name:"bubble.left.and.bubble.right",size:34).foregroundStyle(SheetKit.soft); Text(meshText("No chats yet")).font(.face(.headline)); Text(meshText("Tap a device on the planet and write to it, or scan the card of someone next to you.")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.center) }.frame(maxWidth:.infinity).padding(.vertical,44).padding(.horizontal,24)
            } else { Plate { rows(hub.talks) } }
            let people = hub.people.values.filter { person in person.trusted && hub.chats[person.id] == nil }.sorted { $0.title < $1.title }
            if !people.isEmpty { Plate(title:meshText("People you know")) { ForEach(people) { person in if person.id != people.first?.id { PlateLine() }; PlateRow(icon:"person",title:person.title,detail:presence(person),action:{ way.go(.talk(person.id)) }) } } }
            MeshBitPlate()
        } trailing:{
            Menu { Button(meshText("New group"),icon:"person.3") { way.go(.group(nil)) }; Button(meshText("Scan a card"),icon:"viewfinder") { way.go(.scan) } } label:{ Mark(name:"plus",size:19).frame(width:44,height:44) }.modifier(GlassShape(shape:Circle())).accessibilityLabel(meshText("New chat"))
        }
        .confirmationDialog(meshText("Delete this chat from this device?"),isPresented:Binding(get:{ erasing != nil },set:{ if !$0 { erasing = nil } }),titleVisibility:.visible) { Button(L10n.string("Delete",table:.common),role:.destructive) { if let chat = erasing { hub.erase(chat.id) }; erasing = nil } }
    }
    private func presence(_ person:MeshPerson) -> String { hub.map.nodes[person.address].map(MeshNames.detail) ?? person.seen.map { meshText("Last here %@",$0.formatted(.relative(presentation:.named))) } ?? "" }
    private func rows(_ chats:[MeshChat]) -> some View {
        ForEach(chats) { chat in
            if chat.id != chats.first?.id { PlateLine() }
            PlateRow(icon:chat.circle == nil ? "person" : "person.3",title:hub.title(chat),detail:last(chat),action:{ way.go(.talk(chat.id)) }) {
                if chat.unread > 0 { Text(chat.unread,format:.number).font(.face(.footnote,.semibold)).foregroundStyle(SheetKit.onTint).padding(.horizontal,8).frame(minWidth:24,minHeight:24).background(SheetKit.tint,in:Capsule()) }
                else if let at = chat.entries.last?.note.at { Text(at,format:Calendar.current.isDateInToday(at) ? .dateTime.hour().minute() : .dateTime.month().day()).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }
            }.contextMenu { Button(L10n.string("Delete",table:.common),icon:"trash",role:.destructive) { erasing = chat } }
        }
    }
    private func last(_ chat:MeshChat) -> String {
        guard let entry = chat.entries.last else { return chat.circle.map { $0.members.count == 1 ? meshText("Only you") : meshText("%lld people",$0.members.count) } ?? "" }
        let text = entry.note.text.isEmpty ? entry.note.piece.map { MeshNames.piece($0) } ?? "" : entry.note.text
        return String((chat.circle != nil && entry.author != nil ? (entry.note.dot?.name ?? entry.name) + ": " : "") + text.replacing("\n",with:" ").prefix(80))
    }
}
extension MeshNames { static func piece(_ piece:MeshPiece) -> String { switch piece.kind { case .photo: meshText("Photo"); case .voice: meshText("Voice message"); case .file: piece.name } } }

/// Makes a group, or changes one.
struct MeshGroupPage:View {
    let id:String?
    @State private var hub = StarMesh.shared.hub
    @State private var name = ""
    @State private var chosen:Set<MeshPersonID> = []
    @State private var dot = false
    @Environment(\.meshWay) private var way
    private var old:MeshCircle? { id.flatMap { hub.chats[$0]?.circle } }
    private var mine:Bool { old.map { $0.owner == hub.me } ?? true }
    private var main:MeshDot { MeshDot(id:"main",name:BotProfile.current.name,owner:hub.me) }
    var body:some View {
        MeshPane(old == nil ? meshText("New group") : meshText("Group")) {
            Plate { if mine { TextField(meshText("Name of the group"),text:$name).font(.face(.body)).padding(16) } else { PlateRow(title:old?.name ?? "") } }
            if mine {
                let people = hub.people.values.filter { $0.trusted && !$0.box.isEmpty }.sorted { $0.title < $1.title }
                if people.isEmpty { Text(meshText("You do not know anyone here yet. Write to someone first, or scan their card.")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).padding(.horizontal,16) }
                else { Plate(title:meshText("People")) { ForEach(people) { person in
                    if person.id != people.first?.id { PlateLine() }
                    PlateRow(icon:"person",title:person.title,action:{ if chosen.remove(person.id) == nil { chosen.insert(person.id) }; TouchFeedback.shared.play(.detent) }) { Mark(name:chosen.contains(person.id) ? "checkmark.circle.fill" : "circle",size:23).foregroundStyle(chosen.contains(person.id) ? SheetKit.tint : SheetKit.soft) }.accessibilityAddTraits(chosen.contains(person.id) ? .isSelected : [])
                } } }
                Plate(note:meshText("%@ answers when someone writes @%@ or replies to it. It thinks on this device and sees only this group, none of your memories.",main.name,main.name)) { PlateRow(icon:"bot",title:main.name) { Toggle("",isOn:$dot).labelsHidden().accessibilityLabel(main.name) } }
                Button(action:save) { Text(old == nil ? meshText("Make the group") : meshText("Save")).font(.face(.body,.semibold)).foregroundStyle(SheetKit.onTint).frame(maxWidth:.infinity,minHeight:52).background(SheetKit.tint,in:Capsule()) }.buttonStyle(.plain).disabled(!ready).opacity(ready ? 1 : 0.4)
            } else if let old { Plate(title:meshText("People")) { ForEach(old.members,id:\.card.key) { member in if member.card.key != old.members.first?.card.key { PlateLine() }; PlateRow(icon:"person",title:member.card.id == hub.me ? hub.name : hub.people[member.card.id]?.title ?? member.card.name,detail:member.card.id == old.owner ? meshText("Made this group") : "") } } }
            if let id, old != nil { Plate { MeshMute(id:id); PlateLine(); PlateRow(icon:"trash",title:mine ? meshText("Delete the group here") : meshText("Leave the group"),destructive:true,action:{ hub.erase(id); way.closeGroup() }) } }
        }.onAppear { if let old { name = old.name; chosen = Set(old.members.map(\.card.id)).subtracting([hub.me]); dot = old.dots.contains { $0.owner == hub.me } } }
    }
    private var ready:Bool { !name.trimmingCharacters(in:.whitespaces).isEmpty && !chosen.isEmpty }
    private func save() {
        TouchFeedback.shared.play(.confirm)
        if let id, old != nil {
            hub.change(id) { circle in
                circle.name = name; circle.members = [circle.members[0]] + circle.members.dropFirst().filter { chosen.contains($0.card.id) } + chosen.filter { !circle.has($0) }.compactMap { hub.member($0) }
                circle.dots.removeAll { $0.owner == hub.me }; if dot { circle.dots.append(main) }
            }; way.back()
        } else { way.replace(.talk(hub.circle(name,chosen.sorted(),dots:dot ? [main] : []))) }
    }
}
