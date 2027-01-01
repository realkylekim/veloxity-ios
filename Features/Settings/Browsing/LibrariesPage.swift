import SwiftUI
import UniformTypeIdentifiers

/// Settings, Intelligence, Offline libraries. What is on the device, and what can be fetched.
struct LibrariesPage:View {
    let close:()->Void
    @ObservedObject private var loads = KnowledgeDownloads.shared
    @State private var here = KnowledgeShelf.shared.all
    @State private var path:[Bool] = []
    @State private var picking = false
    @State private var busy = false
    @State private var fault = ""
    @State private var gone:KnowledgeLibrary?
    private func say(_ key:String) -> String { BrowserAgent.say(key) }
    var body:some View {
        NavigationStack(path:$path) {
            SheetPage(title:say("Offline libraries"),close:close) {
                if here.isEmpty, loads.jobs.isEmpty {
                    VStack(alignment:.leading,spacing:12) {
                        Text(say("Keep Wikipedia on your device")).font(.face(.title2)).accessibilityAddTraits(.isHeader)
                        Text(say("Dot reads these libraries when it answers, also with no connection. Nothing you ask leaves the device.")).font(.face(.body)).foregroundStyle(SheetKit.soft).fixedSize(horizontal:false,vertical:true)
                    }.padding(.horizontal,16).padding(.top,6)
                }
                if !loads.jobs.isEmpty { Plate(title:say("Downloading")) { ForEach(loads.jobs) { job in if job != loads.jobs.first { PlateLine() }; LoadRow(job:job) } } }
                if !here.isEmpty {
                    Plate(title:say("On this device"),note:BrowserAgent.say("%@ used, %@ free",here.reduce(0) { $0 + $1.bytes }.formatted(.byteCount(style:.file)),KnowledgeDownloads.free.formatted(.byteCount(style:.file)))) {
                        ForEach(here) { library in
                            if library != here.first { PlateLine() }
                            PlateRow(title:library.title,detail:LibraryWords.line(library.languageName,library.edition,library.bytes)) {
                                HStack(spacing:4) {
                                    Button { gone = library } label:{ Mark(name:"trash",size:18).foregroundStyle(SheetKit.soft).frame(width:44,height:44) }.accessibilityLabel(BrowserAgent.say("Remove %@",library.title))
                                    Toggle("",isOn:Binding(get:{ library.on },set:{ KnowledgeShelf.shared.turn(library.id,on:$0) })).labelsHidden().accessibilityLabel(library.title)
                                }
                            }
                        }
                    }
                }
                Plate(note:fault.isEmpty ? say("Libraries come from Kiwix, a non-profit that packs free knowledge for offline use. Each keeps the licence of its source.") : fault) {
                    PlateRow(icon:"magnifyingglass",title:say("Find a library"),action:{ path.append(true) }) { Mark(name:"chevron.right",size:14).foregroundStyle(SheetKit.soft) }
                    PlateLine(inset:54)
                    PlateRow(icon:"folder",title:say("Add a ZIM file"),action:{ picking = true }) { if busy { ProgressView() } }
                }
            }
            .toolbar(.hidden,for:.navigationBar)
            .navigationDestination(for:Bool.self) { _ in LibraryFinder(have:Set(here.map(\.id))) { _ = path.popLast() }.toolbar(.hidden,for:.navigationBar) }
        }
        .onReceive(NotificationCenter.default.publisher(for:KnowledgeShelf.changed)) { _ in withAnimation(.snappy) { here = KnowledgeShelf.shared.all } }
        .fileImporter(isPresented:$picking,allowedContentTypes:[UTType(filenameExtension:"zim") ?? .data]) { result in
            guard case .success(let url) = result else { return }
            busy = true; fault = ""
            Task {
                do { try await Task.detached { let open = url.startAccessingSecurityScopedResource(); defer { if open { url.stopAccessingSecurityScopedResource() } }; try KnowledgeShelf.shared.take(url,move:false) }.value; TouchFeedback.shared.play(.success) }
                catch { fault = error.localizedDescription; TouchFeedback.shared.play(.warning) }
                busy = false
            }
        }
        .confirmationDialog(gone.map { BrowserAgent.say("Remove %@?",$0.title) } ?? "",isPresented:Binding(get:{ gone != nil },set:{ if !$0 { gone = nil } }),titleVisibility:.visible,presenting:gone) { library in
            Button(say("Remove"),role:.destructive) { KnowledgeShelf.shared.remove(library) }
        } message:{ _ in Text(say("You can download it again later.")) }
    }
}
enum LibraryWords {
    static func line(_ language:String,_ edition:String,_ bytes:Int64) -> String { [language,edition.isEmpty ? "" : BrowserAgent.say("edition of %@",edition),bytes.formatted(.byteCount(style:.file))].filter { !$0.isEmpty }.joined(separator:", ") }
}
private struct LoadRow:View {
    let job:KnowledgeDownloads.Job
    @ObservedObject private var loads = KnowledgeDownloads.shared
    private var note:String {
        switch job.state {
        case .failed: job.fault ?? ""
        case .checking: BrowserAgent.say("Checking the file")
        case .paused: BrowserAgent.say("Paused")
        case .waiting,.running: BrowserAgent.say("%@ of %@",job.got.formatted(.byteCount(style:.file)),job.item.bytes.formatted(.byteCount(style:.file)))
        }
    }
    var body:some View {
        HStack(spacing:8) {
            VStack(alignment:.leading,spacing:6) {
                Text(job.item.title).font(.face(.body))
                if job.state != .failed { ProgressView(value:job.share).tint(SheetKit.tint) }
                Text(note).font(.face(.footnote)).monospacedDigit().foregroundStyle(SheetKit.soft)
            }
            .frame(maxWidth:.infinity,alignment:.leading)
            if job.state != .checking {
                let runs = job.state == .running || job.state == .waiting
                Button { TouchFeedback.shared.play(.detent); runs ? loads.pause(job.id) : loads.resume(job.id) } label:{ Mark(name:runs ? "pause.fill" : "play.fill",size:17).frame(width:44,height:44) }.accessibilityLabel(BrowserAgent.say(runs ? "Pause" : "Go on"))
                Button { loads.cancel(job.id) } label:{ Mark(name:"xmark",size:16).foregroundStyle(SheetKit.soft).frame(width:44,height:44) }.accessibilityLabel(BrowserAgent.say("Cancel download"))
            }
        }
        .padding(.leading,16).padding(.trailing,6).padding(.vertical,12)
    }
}

private struct LibraryFinder:View {
    let have:Set<UUID>, back:()->Void
    @ObservedObject private var loads = KnowledgeDownloads.shared
    @State private var text = ""
    @State private var tongue = Self.mine
    @State private var items:[KnowledgeCatalog.Item] = []
    @State private var total = 0
    @State private var state = 0
    @AppStorage("knowledge.cellular") private var cellular = false
    /// The catalogue names languages with three letters.
    private static var mine:String { Locale.Language(identifier:Bundle.main.preferredLocalizations.first ?? "en").languageCode?.identifier(.alpha3) ?? "eng" }
    private static let tongues = ["eng","zho","jpn","kor","fra","deu","spa","ita","por","nld","ara","heb"]
    private struct Ask:Equatable { let text:String, tongue:String }
    var body:some View {
        InnerPage(title:BrowserAgent.say("Find a library"),back:back) {
            SheetSearch(hint:BrowserAgent.say("Wikipedia, medicine, travel"),text:$text)
            Plate(note:BrowserAgent.say("Your search is sent to Kiwix to look in its list.")) {
                PlateRow(title:BrowserAgent.say("Language")) {
                    Choice(BrowserAgent.say("Language"),selection:$tongue) { ForEach(Self.tongues.contains(Self.mine) ? Self.tongues : [Self.mine] + Self.tongues,id:\.self) { Text(Locale(identifier:Bundle.main.preferredLocalizations.first ?? "en").localizedString(forLanguageCode:$0) ?? $0) } }.labelsHidden().accessibilityLabel(BrowserAgent.say("Language"))
                }
                PlateLine()
                PlateRow(title:BrowserAgent.say("Use mobile data")) { Toggle("",isOn:$cellular).labelsHidden().accessibilityLabel(BrowserAgent.say("Use mobile data")) }
            }
            if state == 0 { ProgressView().frame(maxWidth:.infinity).padding(32) }
            else if state == 2 { note(BrowserAgent.say("The list could not be loaded. Check your connection.")) }
            else if items.isEmpty { note(BrowserAgent.say("Nothing was found. Try another word or language.")) }
            else {
                Plate {
                    LazyVStack(spacing:0) {
                        ForEach(items) { item in
                            if item != items.first { PlateLine() }
                            row(item)
                        }
                        if items.count < total { ProgressView().padding(20).onAppear { Task { await more() } } }
                    }
                }
            }
        }
        .task(id:Ask(text:text,tongue:tongue)) {
            state = items.isEmpty ? 0 : 1
            try? await Task.sleep(for:.milliseconds(text.isEmpty ? 0 : 350))
            guard !Task.isCancelled else { return }
            do { let found = try await KnowledgeCatalog.find(text,language:tongue); items = found.items; total = found.total; state = 1 }
            catch is CancellationError {} catch { if !Task.isCancelled { items = []; state = 2 } }
        }
    }
    private func note(_ text:String) -> some View { Text(text).font(.face(.body)).foregroundStyle(SheetKit.soft).padding(.horizontal,16) }
    private func more() async { guard let next = try? await KnowledgeCatalog.find(text,language:tongue,from:items.count) else { return }; items += next.items.filter { new in !items.contains { $0.id == new.id } } }
    private func row(_ item:KnowledgeCatalog.Item) -> some View {
        let owned = item.uuid.map(have.contains) ?? false, busy = loads.jobs.contains { $0.id == item.id }
        return PlateRow(title:item.title,detail:[item.about,BrowserAgent.say("%@ articles",L10n.number(item.articles)) + ", " + LibraryWords.line("",item.edition,item.bytes) + (item.pictures ? "" : ", " + BrowserAgent.say("no pictures"))].filter { !$0.isEmpty }.joined(separator:"\n")) {
            if owned { Mark(name:"check",size:18).foregroundStyle(SheetKit.tint).frame(width:44,height:44).accessibilityLabel(BrowserAgent.say("On this device")) }
            else { Button { TouchFeedback.shared.play(.confirm); loads.start(item) } label:{ Mark(name:"arrow.down",size:18).frame(width:44,height:44).opacity(busy ? 0.35 : 1) }.disabled(busy).accessibilityLabel(BrowserAgent.say("Download %@",item.title)) }
        }
    }
}
