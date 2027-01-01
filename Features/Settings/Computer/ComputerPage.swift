import SwiftUI
import UIKit
import UniformTypeIdentifiers

private func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.computer) : L10n.filled(key,table:.computer,values) }

/// Settings, Computer. Which computers there are, and how far each Dot may go on them.
extension NativeWorkspace {
    func computerSettings() {
        let set = ComputerSettings.load(), all = ComputerBook.shared.all
        func inner<V:View>(_ page:String,_ title:String,value:String = "",group:String? = nil,footer:String? = nil,_ view:@escaping ()->V) -> Row {
            Row(title:title,action:{ [weak self] in self?.webPage("Computer." + page,title,[Row(title:title,roomCell:{ HostCell(view()) })]) },group:group,footer:footer,value:value)
        }
        var items = [webFlag(say("Let Dots use computers"),set.on,footer:say("A Dot decides by itself when a task needs a computer, and shows you what it does there.")) { [weak self] on in
            ComputerSettings.edit { $0.on = on }
            if !on { ComputerAgent.shared.stop(); Task { for session in ComputerAgent.shared.sessions { await ComputerAgent.shared.close(session.id) } } }
            DispatchQueue.main.async { self?.computerSettings() }
        }]
        if set.on {
            for (at,computer) in all.enumerated() {
                items.append(Row(title:computer.name,action:{ [weak self] in self?.computerPage(computer.id) },group:at == 0 ? say("My computers") : nil,note:ComputerText.kind(computer.kind),value:ComputerText.mode(computer.mode)))
            }
            items.append(Row(title:say("Add a computer"),action:{ [weak self] in self?.addComputer() },group:all.isEmpty ? say("My computers") : nil,footer:all.isEmpty ? say("Give your Dots a Linux on this device, or connect a computer you already have.") : nil))
            if !all.isEmpty {
                items += [
                    inner("activity",say("Activity"),group:"") { ComputerDeeds() },
                    inner("dots",say("Each Dot")) { ComputerDots() },
                    inner("performance",say("Performance")) { PerformancePage() },
                    inner("limits",say("Limits"),value:say("%lld steps",set.steps)) { ComputerLimits() }
                ]
            }
            items.append(inner("licenses",say("Open source"),group:all.isEmpty ? "" : nil) { ComputerLicenses() })
        }
        webPage("Computer",say("Computer"),items)
    }
    func computerPage(_ id:UUID) {
        guard let computer = ComputerBook.shared[id] else { computerSettings(); return }
        webPage("Computer.one",computer.name,[Row(title:computer.name,roomCell:{ [weak self] in HostCell(ComputerDetail(id:id,edit:{ self?.computerForm($0) },system:{ self?.systemPage(id) },left:{ self?.computerSettings() })) })])
    }
    /// The settings of the Linux on this device, and the pages behind them.
    private func systemPage(_ id:UUID) {
        let title = say("System")
        webPage("Computer.system",title,[Row(title:title,roomCell:{ [weak self] in HostCell(SystemHome(id:id) { page in
            self?.webPage("Computer.system." + page.rawValue,page.title,[Row(title:page.title,roomCell:{
                switch page {
                case .packages: HostCell(SystemPackages(id:id))
                case .general, .network, .accounts, .look: HostCell(SystemSettings(id:id,page:page))
                default: HostCell(SystemParts(id:id,page:page))
                }
            })])
        }) })])
    }
    private func addComputer() {
        webPage("Computer.add",say("Add a computer"),[Row(title:say("Add a computer"),roomCell:{ [weak self] in HostCell(ComputerKinds(linux:{ desktop,file in
            let name = UIDevice.current.userInterfaceIdiom == .pad ? say("Linux on this iPad") : say("Linux on this iPhone")
            var made = Computer(kind:.linux)
            made.name = ComputerBook.shared.fresh(file.map { $0.lastPathComponent.components(separatedBy:".")[0] } ?? name); made.uses = [.code]
            LinuxSetup.shared.make(made,desktop:desktop,from:file)
            self?.computerPage(made.id)
        },remote:{ self?.computerForm(Computer(kind:$0)) })) })])
    }
    private func computerForm(_ computer:Computer) {
        let sheet = SheetKit.host(ComputerForm(computer) { [weak self] saved in
            self?.dismiss(animated:true)
            if let saved { self?.computerPage(saved) }
        })
        present(sheet,animated:true)
    }
}

private struct ComputerKinds:View {
    let linux:(Bool,URL?)->Void, remote:(Computer.Kind)->Void
    @State private var picking = false
    var body:some View {
        VStack(alignment:.leading,spacing:22) {
            Slab(note:say("Dot OS runs inside this app, apart from your data, and also without the internet. Programs run much slower than on a real computer.")) {
                PlateRow(icon:"terminal",title:say("Linux on this device"),detail:say("Terminal, Python, Git and more. Comes with the app."),action:{ linux(false,nil) })
                PlateLine(inset:54)
                PlateRow(icon:"display",title:say("Linux with a desktop"),detail:say("Windows, files, an editor and a terminal. Downloads about 80 MB."),action:{ linux(true,nil) })
                PlateLine(inset:54)
                PlateRow(icon:"square.and.arrow.down",title:say("Linux from a file"),detail:say("A computer that was packed here, as .tar.gz"),action:{ picking = true })
            }
            Slab(note:say("The connection goes straight from this device to your computer.")) {
                PlateRow(icon:"server.rack",title:say("Linux, Mac or server"),detail:say("Terminal and files over SSH"),action:{ remote(.ssh) })
                PlateLine(inset:54)
                PlateRow(icon:"pc",title:say("Windows PC"),detail:say("The desktop over RDP, called Remote Desktop in Windows"),action:{ remote(.rdp) })
                PlateLine(inset:54)
                PlateRow(icon:"desktopcomputer",title:say("Mac or Linux desktop"),detail:say("The desktop over VNC, called Screen Sharing on a Mac"),action:{ remote(.vnc) })
            }
        }
        .fileImporter(isPresented:$picking,allowedContentTypes:[.gzip,.data]) { if case .success(let file) = $0 { linux(false,file) } }
    }
}

private struct ComputerDetail:View {
    let id:UUID, edit:(Computer)->Void, system:()->Void, left:()->Void
    @ObservedObject private var book = ComputerBook.shared
    @ObservedObject private var agent = ComputerAgent.shared
    @ObservedObject private var setup = LinuxSetup.shared
    @State private var points:[LinuxDisk.Snapshot] = []
    @State private var size:Int64 = 0
    @State private var fault = ""
    @State private var busy = ""
    @State private var removing = false
    @State private var undressing = false
    var body:some View {
        if let computer = book[id] {
            VStack(alignment:.leading,spacing:22) {
                if let job = setup.jobs[id] { progress(job,computer) } else { opening(computer) }
                rules(computer)
                purpose(computer)
                if computer.kind == .linux { if setup.jobs[id] == nil { linux(computer) } } else { remote(computer) }
                if !computer.notes.isEmpty { notes(computer) }
                Slab { PlateRow(icon:"trash",title:say("Remove this computer"),destructive:true,action:{ removing = true }) }
            }
            .confirmationDialog(say("Remove this computer"),isPresented:$removing,titleVisibility:.visible) {
                Button(say("Remove"),role:.destructive) { remove(computer) }
            } message:{ Text(computer.kind == .linux ? say("Everything on this Linux is deleted, with all its snapshots. This cannot be undone.") : say("The saved password and what was learned about it are deleted. Nothing changes on the computer itself.")) }
            .task(id:setup.jobs[id] == nil) { await load() }
        }
    }
    private func load() async { guard book[id]?.kind == .linux else { return }; points = await LinuxDisk.shared.snapshots(id); size = await LinuxDisk.shared.size(id) }
    private func change(_ body:@escaping (inout Computer)->Void) { book.edit(id,body) }

    // MARK: Now

    private func name(_ step:LinuxSetup.Step) -> String { switch step { case .unpack: say("Unpacking"); case .packages: say("Installing the desktop"); case .finish: say("Finishing the desktop"); case .remove: say("Removing the desktop"); case .pack: say("Packing") } }
    private func name(_ use:Computer.Use) -> String { switch use { case .code: say("Prefer it for programming"); case .screen: say("Prefer it for work on a screen"); case .heavy: say("Prefer it for heavy work") } }
    private func progress(_ job:LinuxSetup.Job,_ computer:Computer) -> some View {
        Slab(note:job.fault ?? say("You can leave this page. Keep the app open until it is done.")) {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text(job.fault != nil ? say("Setting up stopped") : name(job.step)).font(.face(.body))
                    Spacer()
                    if job.fault == nil, ![.finish,.remove].contains(job.step) { Text(L10n.percent(job.share)).font(.face(.body)).monospacedDigit().foregroundStyle(SheetKit.soft) }
                }
                if job.fault == nil { if [.finish,.remove].contains(job.step) { ProgressView().progressViewStyle(.linear) } else { ProgressView(value:job.share) } }
            }.padding(18)
            PlateLine(inset:18)
            if job.fault != nil { PlateRow(title:say("Try again"),action:{ setup.again(id) }) } else { PlateRow(title:say("Cancel"),action:{ setup.cancel(id); if !LinuxDisk.present(id) { book.remove(id); left() } }) }
        }
    }
    private func opening(_ computer:Computer) -> some View {
        let on = agent.session(id) != nil
        return Slab(note:!fault.isEmpty ? fault : computer.passing ? say("Made for one time. It is deleted with everything on it when you turn it off, or when the app starts again.") : ComputerText.system(computer)) {
            PlateRow(icon:computer.icon,title:say("Use it yourself"),detail:on ? say("Connected") : "",action:{ use(computer) }) { if busy == "use" { ProgressView() } }
            if on { PlateLine(inset:54); PlateRow(icon:"power",title:computer.kind == .linux ? say("Turn off") : say("Disconnect"),action:{ let gone = computer.passing; Task { await agent.off(id); if gone { left() } } }) }
            if computer.passing { PlateLine(inset:54); PlateRow(icon:"checkmark",title:say("Keep it for good"),action:{ change { $0.passing = false } }) }
        }
    }
    private func use(_ computer:Computer) {
        guard busy.isEmpty else { return }
        busy = "use"; fault = ""
        Task {
            defer { busy = "" }
            do {
                let session = try await agent.connect(computer)
                if session.screen == nil { if session.link.abilities.contains(.screen) { _ = try await session.show() } else if !session.terminals.contains(where:{ $0.live && $0.status == nil }) { _ = try await ShellTools.open("",session,ComputerAgent.person,title:say("Terminal")) } }
                agent.takeOver(id)
            } catch is ComputerDoubt { edit(computer) } catch { fault = ComputerText.fault(error) }
        }
    }

    // MARK: Rules

    private func rules(_ computer:Computer) -> some View {
        let modes = ComputerMode.allCases.filter { $0 != .sandbox || computer.kind == .linux }
        return Slab(note:ComputerText.about(computer.mode)) {
            PlateRow(title:say("What Dots may do")) {
                Choice(say("What Dots may do"),selection:Binding(get:{ computer.mode },set:{ now in change { $0.mode = now }; if now == .disabled { Task { await agent.close(id) } } })) { ForEach(modes,id:\.self) { Text(ComputerText.mode($0)).tag($0) } }
            }
        }
    }
    private func purpose(_ computer:Computer) -> some View {
        Slab(note:say("Dots read this when they choose a computer.")) {
            TextField(say("What it is for"),text:Binding(get:{ computer.purpose },set:{ now in change { $0.purpose = String(now.prefix(300)) } }),axis:.vertical).font(.face(.body)).lineLimit(1...4).padding(18)
            ForEach(Computer.Use.allCases,id:\.self) { use in
                PlateLine(inset:18)
                PlateRow(title:name(use)) {
                    Toggle("",isOn:Binding(get:{ computer.uses.contains(use) },set:{ on in change { if on { $0.uses.insert(use) } else { $0.uses.remove(use) } } })).labelsHidden()
                }
            }
        }
    }
    private func notes(_ computer:Computer) -> some View {
        Slab(note:say("What Dots learned while they worked here.")) {
            ForEach(Array(computer.notes.enumerated()),id:\.offset) { at,note in
                if at > 0 { PlateLine(inset:18) }
                PlateRow(title:note) { Button { change { if $0.notes.indices.contains(at) { $0.notes.remove(at:at) } } } label:{ Mark(name:"xmark",size:15).foregroundStyle(SheetKit.soft).frame(width:44,height:44) }.buttonStyle(.borderless).accessibilityLabel(say("Forget this")) }
            }
        }
    }
    private func remote(_ computer:Computer) -> some View {
        Slab {
            PlateRow(icon:"network",title:say("Address and sign-in"),detail:computer.host + ":" + String(computer.port),action:{ edit(computer) })
        }
    }

    // MARK: The Linux on this device

    @ViewBuilder private func linux(_ computer:Computer) -> some View {
        Slab(note:say("Programs, services, network, users and everything else that can be set.")) { PlateRow(icon:"gearshape",title:say("System"),action:system) }
        Slab(note:computer.desktop ? say("It only runs while it is used.") : say("Windows, files, an editor and a terminal. It only runs while it is used. Downloads about 80 MB.")) {
            if computer.desktop { PlateRow(icon:"display",title:say("Remove the desktop"),detail:say("Your files stay"),action:{ undressing = true }) } else { PlateRow(icon:"display",title:say("Add the desktop"),action:{ setup.desktop(id) }) }
        }
        .confirmationDialog(say("Remove the desktop"),isPresented:$undressing,titleVisibility:.visible) { Button(say("Remove"),role:.destructive) { setup.undress(id) } } message:{ Text(say("Its programs are removed. Your files stay, and it can be added again.")) }
        Slab(note:say("Programs inside can then use the text recognition, the PDF reader and the language model of this device, with the command dot. Nothing leaves the device.")) {
            PlateRow(icon:"sparkles",title:say("Let its programs use this device")) { Toggle("",isOn:Binding(get:{ computer.helped },set:{ on in change { $0.helped = on } })).labelsHidden().accessibilityLabel(say("Let its programs use this device")) }
        }
        Slab(note:say("A snapshot only takes up what changes afterwards. Going back keeps the present state as a new snapshot.")) {
            PlateRow(icon:"internaldrive",title:say("Space used")) { Text(FileTools.size(size)).font(.face(.body)).foregroundStyle(SheetKit.soft) }
            PlateLine(inset:54)
            PlateRow(icon:"camera",title:say("Take a snapshot"),action:{ work { _ = try await LinuxDisk.shared.snapshot(id,name:say("Kept by you")) } }) { if busy == "disk" { ProgressView() } }
            ForEach(points) { point in
                PlateLine(inset:54)
                PlateRow(title:point.name,detail:L10n.date(point.at)) {
                    Menu {
                        Button(say("Go back to this snapshot")) { work { try await LinuxDisk.shared.restore(id,to:point.id,keeping:say("Before going back")) } }
                        Button(say("Delete this snapshot"),role:.destructive) { work { try await LinuxDisk.shared.forget(id,point.id) } }
                    } label:{ Mark(name:"ellipsis",size:18).frame(width:44,height:44) }.accessibilityLabel(say("More"))
                }
            }
            PlateLine(inset:54)
            PlateRow(icon:"clock.arrow.circlepath",title:say("A snapshot every day"),detail:say("Before it starts. The last three are kept.")) { Toggle("",isOn:Binding(get:{ computer.saves },set:{ on in change { $0.saves = on } })).labelsHidden().accessibilityLabel(say("A snapshot every day")) }
            PlateLine(inset:54)
            PlateRow(icon:"wand.and.stars",title:say("A copy for one time"),detail:say("To try something without risk to this one"),action:{ work {
                var copy = computer
                copy.id = UUID(); copy.name = book.fresh(computer.name); copy.added = Date(); copy.used = nil; copy.dots = [:]; copy.notes = []; copy.mode = .ask; copy.passing = true; copy.saves = false
                try await LinuxDisk.shared.clone(id,to:copy.id)
                book.save(copy)
            } })
            PlateLine(inset:54)
            PlateRow(icon:"doc.on.doc",title:say("Make a copy"),action:{ work {
                var copy = computer
                copy.id = UUID(); copy.name = book.fresh(computer.name); copy.added = Date(); copy.used = nil; copy.dots = [:]; copy.passing = false
                try await LinuxDisk.shared.clone(id,to:copy.id)
                book.save(copy)
            } })
            PlateLine(inset:54)
            if let file = setup.packed[id] {
                ShareLink(item:file) { PlateRow(icon:"square.and.arrow.up",title:say("Share the packed file"),detail:file.lastPathComponent) }.buttonStyle(.plain)
            } else { PlateRow(icon:"archivebox",title:say("Pack into a file"),detail:say("With all its files, to keep or to use on another device"),action:{ setup.pack(id) }) }
        }
    }
    /// The disk has to rest while it is copied.
    private func work(_ body:@escaping () async throws -> Void) {
        guard busy.isEmpty else { return }
        busy = "disk"; fault = ""
        Task {
            await agent.close(id)
            do { try await body() } catch { fault = ComputerText.fault(error) }
            await load()
            busy = ""
        }
    }
    private func remove(_ computer:Computer) {
        setup.cancel(id)
        Task {
            await agent.close(id)
            if computer.kind == .linux { await LinuxDisk.shared.remove(id) }
            try? FileManager.default.removeItem(at:FileTools.Versions.folder(id))
            await PreviewDesk.shared.erase(id)
            book.remove(id)
            left()
        }
    }
}
