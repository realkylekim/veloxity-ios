import SwiftUI

/// From a bare board to a station of one's own. iPhones cannot write to a board over a cable, so that one step happens on a
/// computer, with a tool that this page hands over.
struct StationNewPage:View {
    @State private var all = StarMesh.shared.stations
    @State private var chip = "esp32s3"
    @State private var file:URL?
    @State private var packing = false
    @State private var failed = false
    @Environment(\.meshWay) private var way
    private struct Board:Identifiable { let id:String, title:String, detail:String }
    private var boards:[Board] { [.init(id:"esp32s3",title:"ESP32-S3",detail:meshText("The best choice for every day: enough memory for long lists and large libraries.")),.init(id:"esp32c6",title:"ESP32-C6",detail:meshText("Small and sparing with power. Holds fewer letters.")),.init(id:"esp32c3",title:"ESP32-C3",detail:meshText("The cheapest. Holds fewer letters.")),.init(id:"esp32",title:"ESP32",detail:meshText("The first one, found in many older boards.")),.init(id:"esp32s31",title:"ESP32-S31",detail:meshText("New. The only one for which there is an LTE experiment."))] }
    var body:some View {
        let open = all.lives.values.filter { !$0.info.claimed }, near = all.found.values.filter { $0.info?.claimed == false && $0.card != nil }
        MeshPane(meshText("Set up a station")) {
            NightRows(title:meshText("Which board"),note:meshText("The name is printed on the metal lid of the chip. The board needs at least 4 MB of flash. The tool on the computer looks again by itself.")) { ForEach(boards) { board in
                if board.id != boards.first?.id { PlateLine() }
                PlateRow(title:board.title,detail:board.detail,action:{ chip = board.id; TouchFeedback.shared.play(.detent) }) { Circle().fill(chip == board.id ? Night.warm : Color(red:0.24,green:0.20,blue:0.19)).frame(width:12,height:12).shadow(color:chip == board.id ? Night.ember : .clear,radius:7) }.accessibilityAddTraits(chip == board.id ? .isSelected : [])
            } }
            Text(meshText("The firmware is built for all of these. It has not been tried on a real board yet.")).font(.face(.footnote)).foregroundStyle(Night.ember)
            VStack(alignment:.leading,spacing:14) {
                Text(meshText("Write the firmware")).font(.face(size:20,weight:.semibold)).foregroundStyle(Night.warm)
                Text(meshText("iPhones cannot write to a board over a cable. Send the tool to a Mac, a Windows or a Linux computer, connect the board there with USB, and start it. It finds the board, copies what is on it, writes the firmware and shows you a code.")).font(.face(.subheadline)).foregroundStyle(Night.soft)
                if let made = StationKit.firmware(chip) { Text(meshText("Version %1$@ for %2$@ is in it, %3$@.",made.version,StationNames.chip(chip),MeshNames.size(Int64(made.app.count)))).font(.face(.footnote)).foregroundStyle(Night.soft) }
                if StationKit.firmware(chip)?.sign == nil {
                    Label(meshText("Not signed"),systemImage:"exclamationmark.triangle").font(.face(.footnote,.medium)).foregroundStyle(Night.ember)
                }
                Text(verbatim:"python3 tool/station.py check-kit\npython3 -m pip install esptool\npython3 tool/station.py").font(.face(size:14,design:.monospaced)).foregroundStyle(Night.warm).textSelection(.enabled).padding(16).frame(maxWidth:.infinity,alignment:.leading).background(Night.line.opacity(0.5),in:RoundedRectangle(cornerRadius:16,style:.continuous))
                if failed || StationKit.firmware(chip) == nil {
                    StationTrouble(text:meshText("Could not prepare the station kit. Try again."))
                }
                NightButton(title:meshText("Send the tool")) {
                    packing = true
                    failed = false
                    Task {
                        file = await StationKit.pack()
                        failed = file == nil
                        packing = false
                    }
                }.disabled(packing || StationKit.firmware(chip) == nil)
                if packing { ProgressView().tint(Night.ember) }
            }
            NightRows(title:meshText("Take it over"),note:open.isEmpty && near.isEmpty ? meshText("Plug the board into any USB power and hold this device near it. It appears here by itself.") : "") {
                ForEach(Array(open)) { live in PlateRow(title:StationNames.chip(live.info.chip),detail:String(live.card.print.prefix(9)),action:{ way.go(.station(live.id)) }) { Text(live.reach.title).font(.face(.footnote)).foregroundStyle(Night.ember) } }
                ForEach(Array(near)) { one in if !open.contains(where:{ $0.id == one.card!.id }) { PlateRow(title:StationNames.chip(one.info?.chip ?? ""),detail:String(one.card!.print.prefix(9)),action:{ way.go(.station(one.card!.id)) }) { Text(StationNames.signal(one.rssi)).font(.face(.footnote)).foregroundStyle(Night.soft) } } }
                if open.isEmpty && near.isEmpty { HStack(spacing:12) { ProgressView().tint(Night.ember); Text(!all.running ? meshText("StarMesh is off, so no stations can be found.") : meshText("Looking for new boards")).font(.face(.body)).foregroundStyle(Night.soft) }.frame(maxWidth:.infinity,alignment:.leading).padding(16) }
            }
            NightRows(title:meshText("LTE, only as an experiment")) { Text(meshText("The open project ChipCell turns an ESP32-S31 into a tiny LTE cell for one phone. It may only be started with a licence for the band and inside a shielded room, and a shield alone is no permission. The tool can write it, asks for both, and never starts it. Veloxity does not switch it on.")).font(.face(.subheadline)).foregroundStyle(Night.soft).padding(16) }
        }.sheet(item:$file) { StationShare(items:[$0]) }
    }
}
