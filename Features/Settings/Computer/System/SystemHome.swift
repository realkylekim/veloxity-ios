import SwiftUI

/// The first page of the system: how it is right now, and the way to everything that can be set.
struct SystemHome:View {
    enum Page:String,CaseIterable {
        case packages, services, running, general, network, accounts, schedule, look, changes, log
        var icon:String { switch self { case .packages: "shippingbox"; case .services: "gearshape"; case .running: "waveform.path.ecg"; case .general: "slider.horizontal.3"; case .network: "network"; case .accounts: "person.2"; case .schedule: "calendar"; case .look: "paintbrush"; case .changes: "clock.arrow.circlepath"; case .log: "doc.text" } }
        var title:String { switch self {
        case .packages: systemText("Programs and packages"); case .services: systemText("Services"); case .running: systemText("What is running"); case .general: systemText("General")
        case .network: systemText("Network and SSH"); case .accounts: systemText("Users and rights"); case .schedule: systemText("Schedule"); case .look: systemText("Appearance")
        case .changes: systemText("Changes and repair"); case .log: systemText("Log") } }
        var detail:String { switch self {
        case .packages: systemText("Install, update, remove, sources"); case .services: systemText("Start, stop, start with the system"); case .general: systemText("Name, time zone, language, variables"); case .network: systemText("Name servers, proxy, remote sign-in")
        case .changes: systemText("Undo what was changed here"); default: "" } }
    }
    let id:UUID, open:(Page)->Void
    @StateObject private var store:SystemStore
    @State private var past:[Double] = []
    init(id:UUID,open:@escaping (Page)->Void) { self.id = id; self.open = open; _store = StateObject(wrappedValue:SystemStore(id)) }
    private var desktop:Bool { store["system.info"]["abilities"]["desktop"].isOn }
    var body:some View {
        SystemFrame(store:store,first:["system.info","system.stats"]) {
            SystemPulse(stats:store["system.stats"],past:past)
            Slab(note:systemText("Processor, memory, network and clock belong to this device. A firewall, partitions, swap, sound and kernel settings do not exist in this Linux, so they are not shown.")) {
                ForEach(Page.allCases.filter { $0 != .look || desktop },id:\.self) { page in
                    if page != .packages { PlateLine(inset:54) }
                    PlateRow(icon:page.icon,title:page.title,detail:page.detail,action:{ open(page) })
                }
            }
            about
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for:.seconds(2))
                guard !Task.isCancelled else { break }
                await store.load(["system.stats"])
                if case .number(let now) = store["system.stats"]["cpu"] { past = (past + [now]).suffix(40) }
            }
        }
    }
    private var about:some View {
        let info = store["system.info"]
        return Slab {
            fact(systemText("System"),info["name"].string + " " + info["version"].string); PlateLine(inset:18)
            fact(systemText("Made of"),info["base"].string); PlateLine(inset:18)
            fact(systemText("Included tools"),info["tools"].strings.joined(separator:", "))
        }
    }
    private func fact(_ title:String,_ value:String) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:16) { Text(title).font(.face(.body)); Spacer(minLength:0); Text(value).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.trailing) }.padding(.horizontal,18).padding(.vertical,14).accessibilityElement(children:.combine)
    }
}

/// The processor as a line that moves on, and the two things that can run out.
private struct SystemPulse:View {
    let stats:DotValue, past:[Double]
    var body:some View {
        let memory = stats["memory"]["programs"].double, disk = stats["disk"]
        VStack(alignment:.leading,spacing:14) {
            HStack(alignment:.firstTextBaseline) {
                Text(systemText("Processor")).font(.face(.body))
                Spacer()
                Text(past.last.map { L10n.percent(min(1,$0 / 100)) } ?? "–").font(.face(.title2)).monospacedDigit().contentTransition(.numericText())
            }
            Line(values:past).stroke(SheetKit.tint,style:StrokeStyle(lineWidth:1.8,lineCap:.round,lineJoin:.round)).frame(height:46)
                .background(alignment:.bottom) { PlateLine(inset:0) }.animation(.linear(duration:0.3),value:past).accessibilityHidden(true)
            HStack(spacing:0) {
                value(systemText("Memory of its programs"),Int64(memory))
                value(systemText("Free on this device"),Int64(disk["free"].double))
            }
        }.padding(18).background(SheetKit.plate,in:RoundedRectangle(cornerRadius:SheetKit.corner,style:.continuous)).accessibilityElement(children:.combine)
    }
    private func value(_ title:String,_ bytes:Int64) -> some View {
        VStack(alignment:.leading,spacing:3) { Text(FileTools.size(bytes)).font(.face(.headline)).monospacedDigit(); Text(title).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private struct Line:Shape {
        let values:[Double]
        func path(in box:CGRect) -> Path {
            var path = Path()
            guard values.count > 1 else { return path }
            let top = max(20,values.max() ?? 0), step = box.width / 39, start = box.maxX - CGFloat(values.count - 1) * step
            for (at,value) in values.enumerated() {
                let point = CGPoint(x:start + CGFloat(at) * step,y:box.maxY - 1 - CGFloat(value / top) * (box.height - 2))
                if at == 0 { path.move(to:point) } else { path.addLine(to:point) }
            }
            return path
        }
    }
}

/// Services, programs, the schedule, the log and the way back.
struct SystemParts:View {
    let page:SystemHome.Page
    @StateObject private var store:SystemStore
    @State private var search = ""
    @State private var all = false
    @State private var when = "0 9 * * *"
    @State private var command = ""
    @State private var source = "changes"
    @State private var ending:DotValue?
    @State private var going:DotValue?
    init(id:UUID,page:SystemHome.Page) { self.page = page; _store = StateObject(wrappedValue:SystemStore(id)) }
    private var first:[String] { switch page { case .services: ["service.list"]; case .running: ["process.list"]; case .schedule: ["system.settings"]; case .changes: ["undo.list"]; default: ["system.info"] } }
    var body:some View {
        SystemFrame(store:store,first:first) {
            switch page {
            case .services: services
            case .running: running
            case .schedule: schedule
            case .changes: changes
            default: log
            }
        }
    }
    /// Those that look after hardware or a kernel have nothing to do here.
    private static let useful:Set<String> = ["dcron","sshd","syslog"]
    @ViewBuilder private var services:some View {
        let list = store["service.list"].items.filter { all || Self.useful.contains($0["name"].string) || $0["running"].isOn || $0["boot"].isOn || !Self.stock.contains($0["name"].string) }
        Slab(note:systemText("Services that start with the system run whenever this Linux runs.")) {
            ForEach(Array(list.enumerated()),id:\.offset) { at,one in
                let name = one["name"].string
                if at > 0 { PlateLine(inset:18) }
                VStack(spacing:0) {
                    PlateRow(title:name,detail:one["about"].string) {
                        if store.busy == name { ProgressView() } else { Toggle("",isOn:Binding(get:{ one["running"].isOn },set:{ on in store.act(name,on ? "service.start" : "service.stop",["name":.text(name)],after:["service.list"]) })).labelsHidden().accessibilityLabel(name) }
                    }
                    if one["running"].isOn || one["boot"].isOn {
                        PlateRow(title:systemText("Start with the system")) { Toggle("",isOn:Binding(get:{ one["boot"].isOn },set:{ on in store.act(name,on ? "service.enable" : "service.disable",["name":.text(name)],after:["service.list"]) })).labelsHidden().accessibilityLabel(systemText("Start with the system")) }
                    }
                }.disabled(!store.busy.isEmpty)
            }
        }
        if !all { Slab(note:systemText("The others look after hardware that this Linux does not have.")) { PlateRow(title:L10n.string("Show all",table:.common),action:{ all = true }) } }
    }
    private static let stock:Set<String> = ["vncserver","crond","acpid","backlight","binfmt","bootmisc","cgroups","consolefont","devfs","dmesg","firstboot","fsck","hostname","hwclock","hwdrivers","killprocs","klogd","loadkmap","local","localmount","loopback","machine-id","mdev","modloop","modules","mount-ro","mtab","net-online","netmount","networking","ntpd","numlock","osclock","procfs","rdate","root","runsvdir","s6-svscan","save-keymaps","save-termencoding","savecache","seedrng","staticroute","swap","swclock","sysctl","sysfs","sysfsconf","sysv-initctl","termencoding","user","watchdog","dbus"]
    @ViewBuilder private var running:some View {
        let list = store["process.list"].items.sorted { $0["memory"].double > $1["memory"].double }
        Slab(note:systemText("Touch a program to end it.")) {
            ForEach(Array(list.enumerated()),id:\.offset) { at,one in
                if at > 0 { PlateLine(inset:18) }
                PlateRow(title:one["name"].string,detail:String(one["command"].string.prefix(80)),action:one["name"] == "dot-agent" ? nil : { ending = one }) { Text(FileTools.size(Int64(one["memory"].double))).font(.face(.subheadline)).monospacedDigit().foregroundStyle(SheetKit.soft) }
            }
        }
        .task { while !Task.isCancelled { try? await Task.sleep(for:.seconds(3)); guard !Task.isCancelled else { break }; await store.load(["process.list"]) } }
        .confirmationDialog(systemText("End %@?",ending?["name"].string ?? ""),isPresented:Binding(get:{ ending != nil },set:{ if !$0 { ending = nil } }),titleVisibility:.visible,presenting:ending) { one in
            Button(systemText("Ask it to end")) { store.act("end","process.signal",["pid":one["pid"],"signal":15],after:["process.list"]) }
            Button(systemText("End at once"),role:.destructive) { store.act("end","process.signal",["pid":one["pid"],"signal":9],after:["process.list"]) }
        } message:{ _ in Text(systemText("What it has not saved is lost.")) }
    }
    @ViewBuilder private var schedule:some View {
        let list = store["system.settings"]["cron"].items
        if !list.isEmpty {
            Slab {
                ForEach(Array(list.enumerated()),id:\.offset) { at,one in
                    if at > 0 { PlateLine(inset:18) }
                    PlateRow(title:one["command"].string,detail:one["when"].string) { Button { store.act("cron","cron.remove",["when":one["when"],"command":one["command"]],after:["system.settings"]) } label:{ Mark(name:"xmark",size:15).foregroundStyle(SheetKit.soft).frame(width:44,height:44) }.buttonStyle(.borderless).accessibilityLabel(L10n.string("Remove",table:.common)) }
                }
            }
        }
        Slab(note:systemText("Runs only while this Linux runs, and only when the service dcron is on.")) {
            PlateRow(title:systemText("When")) {
                Choice(systemText("When"),selection:$when) {
                    Text(systemText("Every hour")).tag("0 * * * *"); Text(systemText("Every day at 9")).tag("0 9 * * *"); Text(systemText("Every Monday at 9")).tag("0 9 * * 1"); Text(systemText("Every ten minutes")).tag("*/10 * * * *")
                }
            }
            PlateLine(inset:18)
            CodeField(hint:systemText("Command"),text:$command).padding(18)
            PlateLine(inset:18)
            PlateRow(title:L10n.string("Add",table:.common),action:{ let line = command.trimmingCharacters(in:.whitespaces); guard !line.isEmpty else { return }; store.act("cron","cron.add",["when":.text(when),"command":.text(line)],after:["system.settings"]) { _ in command = "" } })
        }
    }
    /// The names of many packages would fill the page. All of them are in the question that follows.
    private static func short(_ label:String) -> String { let words = label.split(separator:" "); return words.count > 5 ? words.prefix(4).joined(separator:" ") + " +" + L10n.number(words.count - 4) : label }
    @ViewBuilder private var changes:some View {
        let list = store["undo.list"].items
        Slab(note:systemText("Looks at every installed file, puts back what is damaged and makes the lists of fonts anew.")) { PlateRow(icon:"hammer",title:systemText("Check and repair"),action:{ store.act("repair","repair.run",after:["undo.list"]) }) { if store.busy == "repair" { ProgressView() } } }
        if list.isEmpty { Text(systemText("Nothing was changed yet.")).font(.face(.body)).foregroundStyle(SheetKit.soft).padding(.horizontal,18) } else {
            Slab(note:systemText("The last fifty changes to settings and packages. Your files are not part of this; snapshots keep those.")) {
                ForEach(Array(list.enumerated()),id:\.offset) { at,one in
                    if at > 0 { PlateLine(inset:18) }
                    PlateRow(title:Self.short(one["label"].string),detail:L10n.date(Date(timeIntervalSince1970:one["at"].double)),action:{ going = one }) { if store.busy == one["id"].string { ProgressView() } else { Mark(name:"arrow.uturn.backward",size:18).foregroundStyle(SheetKit.soft) } }
                }
            }
            .confirmationDialog(systemText("Undo this change?"),isPresented:Binding(get:{ going != nil },set:{ if !$0 { going = nil } }),titleVisibility:.visible,presenting:going) { one in
                Button(systemText("Undo")) { store.act(one["id"].string,"undo.apply",["id":one["id"]],after:["undo.list"]) }
            } message:{ one in Text(one["label"].string) }
        }
    }
    @ViewBuilder private var log:some View {
        Slab { PlateRow(title:systemText("Show")) { Choice(systemText("Show"),selection:$source) { Text(systemText("Changes")).tag("changes"); Text(systemText("Messages")).tag("messages"); Text(systemText("Packages")).tag("packages"); Text(systemText("Desktop")).tag("desktop") } } }
        let text = store["system.log"].string
        if store["system.log"].string.isEmpty { Text(systemText("Nothing was written yet.")).font(.face(.footnote)).foregroundStyle(SheetKit.soft).padding(.horizontal,18) }
        Text(verbatim:text).font(.system(.caption,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,18).environment(\.layoutDirection,.leftToRight)
            .task(id:source) { await store.load(["system.log"],["source":.text(source),"lines":200]) }
    }
}
