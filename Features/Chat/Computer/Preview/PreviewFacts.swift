import SwiftUI

/// The faults of a layout that can be measured, in words.
enum PreviewFaults {
    static let titles = ["horizontalOverflow":"The page is wider than the screen","overflow":"Reaches beyond the edge","clippedText":"Text is cut off","overlap":"Two controls cover each other","smallTarget":"Too small to press","missingAlt":"A picture without a description","brokenImage":"A picture did not load","contrast":"Hard to read against its background","missingViewport":"The page does not adapt to phones"]
    static func detail(_ fault:[String:Any]) -> String {
        let rect = (fault["rect"] as? [String:Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.doubleValue }
        var text = "<\(fault["tag"] as? String ?? "?")>"
        // Which of them it is: by its id or by its words.
        if let name = fault["name"] as? String, !name.isEmpty { text += name.hasPrefix("#") ? " " + name : " “" + name + "”" }
        if let wide = rect["width"], let high = rect["height"] { text += " \(Int(wide)) × \(Int(high))" }
        if let more = (fault["pixels"] as? NSNumber)?.doubleValue { text += ", +\(Int(more)) px" }
        if let ratio = (fault["ratio"] as? NSNumber)?.doubleValue { text += String(format:", %.2f : 1",ratio) }
        return text
    }
}

/// One element: what it is, how much room it takes, and the rules that made it so.
struct ElementFacts:View {
    let facts:[String:Any]
    private func say(_ key:String) -> String { ComputerAgent.say(key) }
    private func text(_ key:String) -> String { facts[key] as? String ?? "" }
    private var styles:[String:String] { facts["styles"] as? [String:String] ?? [:] }
    private var shown:[(String,String)] {
        ["display","position","width","height","gap","flexDirection","alignItems","justifyContent","gridTemplateColumns","overflow","fontFamily","fontSize","fontWeight","lineHeight","color","backgroundColor","borderRadius","zIndex","opacity"].compactMap { key in
            guard let value = styles[key], !value.isEmpty, key != "flexDirection" || (styles["display"] ?? "").contains("flex"), !["auto","normal","none","static","visible","0px","rgba(0, 0, 0, 0)"].contains(value), !(key == "opacity" && value == "1") else { return nil }; return (key,value)
        }
    }
    private static let code = Font(UIFont.code(ofSize:12))
    var body:some View {
        if facts["ok"] as? Bool == false { Text(verbatim:say("This element is no longer on the page.")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft) } else {
            VStack(alignment:.leading,spacing:14) {
                VStack(alignment:.leading,spacing:4) {
                    Text(verbatim:"<" + text("tag") + (text("id").isEmpty ? "" : "#" + text("id")) + ((facts["classes"] as? [String] ?? []).prefix(4).map { "." + $0 }.joined()) + ">").font(Self.code).textSelection(.enabled)
                    if !text("text").isEmpty { Text(verbatim:text("text")).font(.face(.footnote)).foregroundStyle(SheetKit.soft).lineLimit(3) }
                }
                box
                VStack(spacing:0) { ForEach(shown,id:\.0) { key,value in
                    HStack(alignment:.firstTextBaseline) { Text(verbatim:key.reduce("") { $0 + ($1.isUppercase ? "-" + $1.lowercased() : String($1)) }).foregroundStyle(SheetKit.soft); Spacer(minLength:16)
                        if key.lowercased().contains("color"), let ink = Self.ink(value) { RoundedRectangle(cornerRadius:3).fill(ink).frame(width:12,height:12).overlay { RoundedRectangle(cornerRadius:3).stroke(SheetKit.line) } }
                        Text(verbatim:value).multilineTextAlignment(.trailing).textSelection(.enabled) }.font(Self.code).padding(.vertical,6).overlay(alignment:.bottom) { PlateLine(inset:0) }
                } }
            }
        }
    }
    /// Margin, border, padding and the content, each around the next, with their real numbers.
    private var box:some View {
        let all = facts["box"] as? [String:[String]] ?? [:], rect = (facts["rect"] as? [String:Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.doubleValue }
        return ring("margin",all["margin"] ?? [],0.05) { ring("border",all["border"] ?? [],0.09) { ring("padding",all["padding"] ?? [],0.14) {
            Text(verbatim:"\(Int(rect["width"] ?? 0)) × \(Int(rect["height"] ?? 0))").font(Self.code).monospacedDigit().frame(maxWidth:.infinity,minHeight:34).background(SheetKit.paper.opacity(0.85),in:RoundedRectangle(cornerRadius:6,style:.continuous))
        } } }.accessibilityElement(children:.combine)
    }
    private func ring<V:View>(_ name:String,_ sides:[String],_ dark:Double,@ViewBuilder _ inside:()->V) -> some View {
        func side(_ n:Int) -> String { guard sides.indices.contains(n) else { return "0" }; let text = sides[n].replacingOccurrences(of:"px",with:""); return Double(text).map { String(format:"%.4g",($0 * 10).rounded() / 10) } ?? text }
        return VStack(spacing:3) {
            Text(verbatim:side(0)).frame(maxWidth:.infinity).overlay(alignment:.leading) { Text(verbatim:name).foregroundStyle(SheetKit.soft) }
            HStack(spacing:6) { Text(verbatim:side(3)); inside(); Text(verbatim:side(1)) }
            Text(verbatim:side(2))
        }.font(Font(UIFont.code(ofSize:10))).monospacedDigit().padding(6).background(SheetKit.ink.opacity(dark),in:RoundedRectangle(cornerRadius:12,style:.continuous))
    }
    private static func ink(_ text:String) -> Color? {
        let parts = text.split { !($0.isNumber || $0 == ".") }.compactMap { Double($0) }
        guard parts.count >= 3 else { return nil }; return Color(red:parts[0] / 255,green:parts[1] / 255,blue:parts[2] / 255).opacity(parts.count > 3 ? parts[3] : 1)
    }
}

/// Every server that runs on a computer, with what can be done about it.
struct PreviewServers:View {
    let computer:UUID
    @ObservedObject private var all = LocalServers.shared
    @State private var fault = ""
    @State private var busy = Set<Int>()
    @State private var shared = false
    @Environment(\.dismiss) private var dismiss
    private func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.computer) : L10n.filled(key,table:.computer,values) }
    private var link:LinuxLink? { ComputerAgent.shared.session(computer)?.link as? LinuxLink }
    var body:some View {
        SheetPage(title:say("Servers"),close:{ dismiss() }) {
            let mine = all.servers(of:computer)
            if !fault.isEmpty { Text(verbatim:fault).font(.face(.footnote)).foregroundStyle(Color.red) }
            if mine.isEmpty { Text(verbatim:say("No web server is running. Start one in the terminal, or ask a Dot to build a page.")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).frame(maxWidth:.infinity).multilineTextAlignment(.center).padding(.vertical,30) }
            else { Plate { ForEach(mine) { one in row(one); if one.id != mine.last?.id { PlateLine() } } } }
            if link != nil {
                Plate(note:say("Servers can be reached from this device only. With this on, anyone in the same Wi-Fi can open servers that offer themselves to the network. It holds for servers started from now on, until the computer closes.")) {
                    PlateRow(icon:"wifi",title:say("Open to the local network")) {
                        KitToggle(on:shared) { on in if on { ask() } else { share(false) } }
                            .accessibilityElement().accessibilityLabel(say("Open to the local network")).accessibilityAddTraits(.isToggle).accessibilityValue(L10n.string(shared ? "On" : "Off",table:.common)).accessibilityAction { if shared { share(false) } else { ask() } }
                    }
                }
            }
        }
        .onAppear { shared = link?.shares ?? false }
    }
    private func ask() {
        guard let host = NativeMount.top()?.view.window else { return }
        KitAsk.open(host,title:say("Open servers to the local network?"),text:say("Development servers usually have no password. Everyone in this network could use them and see what they show."),answers:[.init(title:say("Open to the network"),look:.danger) { share(true) },.init(title:L10n.string("Cancel",table:.common))])
    }
    private func share(_ on:Bool) { link?.share(on); shared = link?.shares ?? false }
    private func row(_ one:LocalServer) -> some View {
        HStack(spacing:6) {
            Button { TouchFeedback.shared.play(.confirm); dismiss(); PreviewDesk.shared.open(one.address,on:computer) } label:{
                HStack(spacing:12) {
                    Circle().fill(one.state == .stopped ? Color.clear : Color.green).overlay { Circle().stroke(one.state == .stopped ? SheetKit.soft : .clear,lineWidth:1.5) }.frame(width:9,height:9)
                    VStack(alignment:.leading,spacing:2) {
                        Text(verbatim:one.title.isEmpty ? one.kind.displayName : one.title).font(.face(.body)).lineLimit(1)
                        Text(verbatim:one.kind.displayName + ", " + String(one.port) + (one.state == .stopped ? ", " + say("Stopped") : "")).font(.face(.footnote)).foregroundStyle(SheetKit.soft).lineLimit(1)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.frame(minHeight:60).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if busy.contains(one.port) { ProgressView().frame(width:44,height:44) } else {
                if PreviewDesk.shared.canRestart(one) { press("arrow.clockwise",say(one.state == .stopped ? "Start again" : "Restart")) { try await PreviewDesk.shared.restart(one) } on:{ one.port } }
                if one.state != .stopped, one.pid > 1 { press("stop",say("Stop")) { try await PreviewDesk.shared.stop(one) } on:{ one.port } }
            }
        }.padding(.leading,16).padding(.trailing,4)
    }
    private func press(_ icon:String,_ name:String,_ act:@escaping () async throws->Void,on port:@escaping ()->Int) -> some View {
        Button { TouchFeedback.shared.play(.detent); fault = ""; busy.insert(port()); Task { do { try await act() } catch { fault = ComputerText.fault(error) }; busy.remove(port()) } } label:{ Mark(name:icon,size:18).frame(width:44,height:44).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(name)
    }
}
