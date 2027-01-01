import SwiftUI
import UniformTypeIdentifiers

/// Programs: sets for a purpose, a search in the sources, what is installed, updates, and packages from files.
struct SystemPackages:View {
    @StateObject private var store:SystemStore
    @State private var tab = 0
    @State private var text = ""
    @State private var found:[DotValue]?
    @State private var plan:Plan?
    @State private var picking = false
    @State private var brought:URL?
    @State private var address = ""
    private struct Plan:Identifiable { let id = UUID(); let title:String, method:String, params:[String:DotValue], steps:[DotValue] }
    init(id:UUID) { _store = StateObject(wrappedValue:SystemStore(id)) }
    private static let after = ["package.bundles","package.list"]
    private static func name(_ bundle:String) -> (String,String) { switch bundle {
        case "development": ("hammer",systemText("Programming")); case "data": ("chart.xyaxis.line",systemText("Data and charts")); case "office": ("doc.richtext",systemText("Documents")); case "media": ("film",systemText("Pictures, sound and video"))
        case "network": ("network",systemText("Network tools")); case "node": ("curlybraces",systemText("Node.js and npm")); case "ai": ("sparkles",systemText("Machine learning")); default: ("shippingbox",bundle) } }
    var body:some View {
        SystemFrame(store:store,first:["package.bundles","package.list"]) {
            TabsRow(titles:[systemText("Sets"),systemText("Installed"),systemText("Sources")],index:$tab)
            if let plan { preview(plan) }
            switch tab { case 0: sets; case 1: installed; default: sources }
        }
        .fileImporter(isPresented:$picking,allowedContentTypes:[UTType(filenameExtension:"apk") ?? .data,.data]) { if case .success(let file) = $0 { brought = file } }
        .confirmationDialog(systemText("Install %@?",brought?.lastPathComponent ?? ""),isPresented:Binding(get:{ brought != nil },set:{ if !$0 { brought = nil } }),titleVisibility:.visible,presenting:brought) { file in
            Button(systemText("Only if its signature is known")) { bring(file,false) }
            Button(systemText("Install without a signature"),role:.destructive) { bring(file,true) }
        } message:{ _ in Text(systemText("A package can change everything in this Linux. Without a signature nobody can say where it comes from.")) }
    }
    /// Asks what would happen before anything does.
    private func ask(_ title:String,_ method:String,_ params:[String:DotValue],_ plan:[String:DotValue]) {
        store.act("plan " + title,"package.plan",plan,after:[]) { answer in withAnimation(.snappy(duration:0.25)) { self.plan = Plan(title:title,method:method,params:params,steps:answer["steps"].items) } }
    }
    private func preview(_ plan:Plan) -> some View {
        Slab(note:plan.steps.isEmpty ? systemText("Nothing has to be done.") : systemText("%lld packages. It can be undone in Changes and repair.",plan.steps.count)) {
            PlateRow(icon:"shippingbox",title:plan.title,detail:plan.steps.prefix(12).map { $0["name"].string + " " + $0["version"].string }.joined(separator:", ") + (plan.steps.count > 12 ? " …" : ""))
            PlateLine(inset:18)
            HStack(spacing:10) {
                Button { withAnimation(.snappy(duration:0.2)) { self.plan = nil } } label:{ Text(L10n.string("Cancel",table:.common)).font(.face(.body)).frame(maxWidth:.infinity,minHeight:46) }.buttonStyle(.plain).modifier(GlassShape(shape:Capsule()))
                if !plan.steps.isEmpty { Button { withAnimation(.snappy(duration:0.2)) { self.plan = nil }; store.act("run " + plan.title,plan.method,plan.params,after:Self.after) } label:{ Text(systemText("Apply")).font(.face(.body)).foregroundStyle(SheetKit.onTint).frame(maxWidth:.infinity,minHeight:46) }.buttonStyle(.plain).modifier(GlassShape(shape:Capsule(),tint:SheetKit.tint)) }
            }.padding(14)
        }
    }
    @ViewBuilder private func state(_ title:String) -> some View {
        if store.busy == "plan " + title { ProgressView() } else if store.busy == "run " + title { if let share = store.share { ProgressView(value:share).frame(width:64) } else { ProgressView() } }
    }
    @ViewBuilder private var sets:some View {
        SheetSearch(hint:systemText("Search programs"),text:$text).onSubmit { look() }
        if let found {
            Slab(note:found.isEmpty ? systemText("Nothing was found.") : "") {
                ForEach(Array(found.prefix(30).enumerated()),id:\.offset) { at,one in
                    let name = one["name"].string, here = store["package.list"].items.contains { $0["name"].string == name }
                    if at > 0 { PlateLine(inset:18) }
                    PlateRow(title:name,detail:one["description"].string,action:here ? nil : { ask(name,"package.add",["names":[.text(name)]],["add":[.text(name)]]) }) { state(name); if here { Mark(name:"checkmark",size:17).foregroundStyle(SheetKit.soft).accessibilityLabel(systemText("Installed")) } }
                }
            }
        } else {
            Slab(note:systemText("Everything comes from Alpine Linux and is checked by its signature.")) {
                ForEach(Array(store["package.bundles"].items.enumerated()),id:\.offset) { at,one in
                    let (icon,title) = Self.name(one["name"].string), here = one["installed"].isOn
                    if at > 0 { PlateLine(inset:54) }
                    PlateRow(icon:icon,title:title,detail:one["packages"].strings.joined(separator:", "),action:{ here ? ask(title,"package.remove",["names":one["packages"]],["remove":one["packages"]]) : ask(title,"package.add",["names":one["packages"]],["add":one["packages"]]) }) {
                        state(title); if store.busy.isEmpty { Text(here ? L10n.string("Remove",table:.common) : L10n.string("Add",table:.common)).font(.face(.subheadline)).foregroundStyle(here ? SheetKit.soft : SheetKit.tint) }
                    }
                }
            }
        }
    }
    private func look() {
        let words = text.trimmingCharacters(in:.whitespaces)
        guard !words.isEmpty else { found = nil; return }
        store.act("search","package.search",["text":.text(words)],after:[]) { found = $0.items }
    }
    @ViewBuilder private var installed:some View {
        let list = store["package.list"].items.filter { $0["chosen"].isOn }
        Slab { PlateRow(icon:"arrow.triangle.2.circlepath",title:systemText("Look for updates"),action:{ ask(systemText("Look for updates"),"package.upgrade",[:],["upgrade":true]) }) { state(systemText("Look for updates")) } }
        Slab(note:systemText("What you or a Dot chose. The parts they need come and go with them. A pinned package keeps its version when the rest is updated.")) {
            ForEach(Array(list.enumerated()),id:\.offset) { at,one in
                let name = one["name"].string
                if at > 0 { PlateLine(inset:18) }
                PlateRow(title:name,detail:one["version"].string + (one["pinned"].isOn ? ", " + systemText("pinned") : "")) {
                    state(name)
                    Menu {
                        Button(one["pinned"].isOn ? systemText("Do not pin the version") : systemText("Pin the version")) { store.act(name,"package.pin",["name":.text(name),"on":.flag(!one["pinned"].isOn)],after:Self.after) }
                        Button(L10n.string("Remove",table:.common),role:.destructive) { ask(name,"package.remove",["names":[.text(name)]],["remove":[.text(name)]]) }
                    } label:{ Mark(name:"ellipsis",size:18).frame(width:44,height:44) }.accessibilityLabel(systemText("More"))
                }
            }
        }
    }
    @ViewBuilder private var sources:some View {
        let list = store["package.repositories"].items
        Slab(note:systemText("Alpine knows the signatures of its own sources. Packages from another source are only accepted when its key is known here.")) {
            ForEach(Array(list.enumerated()),id:\.offset) { at,one in
                if at > 0 { PlateLine(inset:18) }
                PlateRow(title:one["address"].string) { Toggle("",isOn:Binding(get:{ one["on"].isOn },set:{ on in write(list.enumerated().map { $0.offset == at ? ["address":$0.element["address"],"on":.flag(on)] : $0.element }) })).labelsHidden().accessibilityLabel(one["address"].string) }
            }
            if !list.isEmpty { PlateLine(inset:18) }
            TextField("https://",text:$address).font(.system(.body,design:.monospaced)).keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never).padding(18).accessibilityLabel(systemText("Address of a source")).onSubmit { let one = address.trimmingCharacters(in:.whitespaces); if !one.isEmpty { write(list + [["address":.text(one),"on":true]]) } }
        }.task { if list.isEmpty { await store.load(["package.repositories"]) } }
        Slab { PlateRow(icon:"doc.badge.plus",title:systemText("Install a package file"),detail:systemText("An .apk file of Alpine Linux, also without the internet"),action:{ picking = true }) { state("file") }
            PlateLine(inset:54)
            PlateRow(icon:"trash",title:systemText("Empty the package cache"),action:{ store.act("clean","package.clean",after:[]) }) { if store.busy == "clean" { ProgressView() } } }
    }
    private func write(_ all:[DotValue]) { store.propose(systemText("Package sources"),"package.repositories",["addresses":.list(all)],after:["package.repositories"]) }
    private func bring(_ file:URL,_ unsigned:Bool) {
        Task {
            let open = file.startAccessingSecurityScopedResource()
            defer { if open { file.stopAccessingSecurityScopedResource() } }
            do {
                _ = try await store.agent()
                try await ComputerAgent.shared.session(store.id)?.link.send(file,to:"/home/dot/.dot/import.apk") { _ in true }
                store.act("run file","package.import",["path":".dot/import.apk","unsigned":.flag(unsigned)],after:Self.after)
            } catch { store.fault = SystemStore.words(error) }
        }
    }
}
