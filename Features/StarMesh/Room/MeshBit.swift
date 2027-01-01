import SwiftUI
import UIKit

/// Devices around that run the original Bitchat, or speak like it.
struct MeshBitPlate:View {
    @State private var hub = StarMesh.shared.hub
    @Environment(\.meshWay) private var way
    var body:some View {
        Plate(title:"Bitchat",note:hub.settings.bitchat ? nil : meshText("Talk to people nearby who use the Bitchat app. It runs beside StarMesh with keys of its own.")) {
            PlateRow(title:meshText("Talk to Bitchat devices")) { Toggle("",isOn:Binding(get:{ hub.settings.bitchat },set:{ hub.settings.bitchat = $0 })).labelsHidden().accessibilityLabel(meshText("Talk to Bitchat devices")) }
            if hub.settings.bitchat {
                let bit = hub.bit
                PlateLine(); row("network",meshText("Everyone on Bitchat"),bit.lines.last.map { ($0.from == nil ? hub.name : $0.name) + ": " + $0.text } ?? (bit.running ? meshText("Nobody has written yet") : meshText("Needs Bluetooth")),BitRoom.hall)
                ForEach(bit.peers) { peer in PlateLine(); row("person",peer.name,peer.closed ? meshText("Closed with keys that a quantum computer could break") : meshText("In reach"),peer.id) }
                let away = bit.whispers.keys.filter { id in !bit.peers.contains { $0.id == id } }.sorted()
                ForEach(away,id:\.self) { id in PlateLine(); row("person",bit.title(id),meshText("No way there right now"),id) }
            }
        }
    }
    private func row(_ icon:String,_ title:String,_ detail:String,_ id:String) -> some View {
        PlateRow(icon:icon,title:title,detail:detail,action:{ way.go(.bit(id)) }) {
            if let n = hub.bit.unread[id], n > 0 { Text(n,format:.number).font(.face(.footnote,.semibold)).foregroundStyle(SheetKit.onTint).padding(.horizontal,8).frame(minWidth:24,minHeight:24).background(SheetKit.tint,in:Capsule()) } else { Mark(name:"chevron.forward",size:14).foregroundStyle(SheetKit.soft) }
        }
    }
}
/// A conversation over the protocol of Bitchat, with the bubbles and the composer of Chat.
final class MeshBitController:MeshTranscript {
    private let id:String
    private var hall:Bool { id == BitRoom.hall }
    init(_ id:String,_ way:MeshWay) { self.id = id; super.init(way) }
    required init?(coder:NSCoder) { fatalError() }
    override func header() -> AnyView { AnyView(BitBar(id:id)) }
    override func opening() -> AnyView {
        AnyView(Text(hall ? meshText("Everyone in reach can read this, and Bitchat devices pass it on. It is signed, not secret.") : meshText("Only the two of you can read this. Bitchat closes it with X25519 and ChaCha20-Poly1305, which is weaker than StarMesh: a future quantum computer could open it.")).font(.face(.footnote)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.center).padding(.horizontal,34).padding(.top,18).frame(maxWidth:560))
    }
    override var writable:Bool { hub.settings.bitchat }
    override func viewDidLoad() { super.viewDidLoad(); dock.wordsOnly = true; dock.recipient = hall ? meshText("Write to everyone") : meshText("Message"); updateDock() }
    override func viewWillAppear(_ animated:Bool) { super.viewWillAppear(animated); hub.bit.open = id }
    override func viewDidDisappear(_ animated:Bool) { super.viewDidDisappear(animated); if hub.bit.open == id { hub.bit.open = nil } }
    override func content() -> [MeshLine] {
        var last:String?
        let all = hall ? hub.bit.lines : hub.bit.whispers[id] ?? []
        return all.enumerated().map { at,line in
            var turn = LocalTurn(role:line.from == nil ? "user" : "assistant",content:line.text)
            turn.id = MeshNames.mark("bit " + line.id); turn.at = Int64(line.at.timeIntervalSince1970 * 1000)
            let speaker = hall && line.from != nil ? line.name : nil
            defer { last = speaker }
            let fate:String? = !hall && line.from == nil && all.dropFirst(at + 1).allSatisfy({ $0.from != nil || $0.fate != line.fate }) ? word(line.fate) : nil
            return MeshLine(turn:turn,name:speaker == last ? nil : speaker,fate:fate)
        }
    }
    private func word(_ fate:BitLine.Fate) -> String { switch fate { case .waiting: meshText("Waiting for a way"); case .sent: meshText("Sent"); case .delivered: meshText("Delivered"); case .read: meshText("Seen") } }
    override func commands(_ index:Int) -> [PaletteItem] { [copyItem(lines[index].turn)].compactMap { $0 } }
    override func send() {
        let words = (dock.textView.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines); guard !words.isEmpty else { return }
        hub.bit.say(words,in:id); dock.textView.text = ""; updateDock(); table.anchorLatest = true; TouchFeedback.shared.play(.send)
    }
}
private struct BitBar:View {
    let id:String
    @State private var hub = StarMesh.shared.hub
    var body:some View { MeshBar(title:id == BitRoom.hall ? meshText("Everyone on Bitchat") : hub.bit.title(id),detail:id == BitRoom.hall ? meshText("Anyone in reach can read this") : "Bitchat") }
}
