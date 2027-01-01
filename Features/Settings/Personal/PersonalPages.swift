import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Settings, Intelligence, Personal Intelligence. It holds only permissions and preferences: everything the assistant
/// does with them happens in the conversation.
struct PersonalPage:View {
    enum Place:Hashable { case kinds([PersonalSource],String), photos, files, graph, ahead, actions, index, memory, history, privacy, stored, dots }
    @ObservedObject private var person = PersonalIntelligence.shared
    @State private var path:[Place] = []
    @State private var erasing = false
    let close:()->Void

    var body:some View {
        NavigationStack(path:$path) {
            SheetPage(title:words("Personal Intelligence"),close:close) {
                VStack(alignment:.leading,spacing:14) {
                    Text(words("Let Dot know your days")).font(.face(.title2)).accessibilityAddTraits(.isHeader)
                    Text(words("Choose what Dot may look at, one kind at a time. It is read on this device, and you ask for things in the chat as usual.")).font(.face(.body)).foregroundStyle(SheetKit.soft).fixedSize(horizontal:false,vertical:true)
                }
                .padding(.horizontal,16).padding(.top,6)
                Plate(note:person.settings.on ? nil : words("Everything below stays off until you turn this on.")) {
                    PlateRow(title:words("Personal Intelligence")) { Toggle("",isOn:Binding(get:{ person.settings.on },set:{ on in Task { await person.turn(on) } })).labelsHidden().accessibilityLabel(words("Personal Intelligence")) }
                }
                Group {
                    Plate(title:words("Connected data")) {
                        kinds(.photos,[.photos],words("Photos and what is in them"))
                        PlateLine(inset:54)
                        kinds(.kinds([.calendar,.reminders],words("Calendar and reminders")),[.calendar,.reminders],words("Calendar and reminders"))
                        PlateLine(inset:54)
                        kinds(.kinds([.contacts],words("Contacts")),[.contacts],words("Contacts"))
                        PlateLine(inset:54)
                        kinds(.kinds([.health,.motion],words("Health and fitness")),[.health,.motion],words("Health and fitness"))
                        PlateLine(inset:54)
                        kinds(.kinds([.location,.maps,.weather],words("Location and places")),[.location,.maps,.weather],words("Location and places"))
                        PlateLine(inset:54)
                        kinds(.files,[.documents],words("Files and documents"))
                        PlateLine(inset:54)
                        kinds(.kinds([.music,.home,.notifications],words("Music, home and notifications")),[.music,.home,.notifications],words("Music, home and notifications"))
                    }
                    Plate(title:words("What Dot may do")) {
                        link("bell",words("Speaking up first"),person.settings.ahead.on ? words("On") : words("Off"),.ahead)
                        PlateLine(inset:54)
                        link("check",words("Automatic actions"),"",.actions)
                        PlateLine(inset:54)
                        link("bot",words("Access for each Dot"),"",.dots)
                        PlateLine(inset:54)
                        link("bookmark",words("Memory and personalization"),"",.memory)
                    }
                }
                .disabled(!person.settings.on).opacity(person.settings.on ? 1 : 0.45)
                Plate(title:words("Kept on this device")) {
                    link("circle.grid.2x2",words("What Dot knows"),"",.graph)
                    PlateLine(inset:54)
                    link("retry",words("Background indexing"),person.settings.background ? words("On") : words("Off"),.index)
                    PlateLine(inset:54)
                    link("stack",words("Indexed data"),"",.stored)
                    PlateLine(inset:54)
                    link("clock",words("Data access history"),"",.history)
                    PlateLine(inset:54)
                    link("lock",words("Privacy and security"),"",.privacy)
                }
                Plate { PlateRow(icon:"trash",title:words("Delete all Personal Intelligence data"),destructive:true,action:{ erasing = true }) }
            }
            .toolbar(.hidden,for:.navigationBar)
            .navigationDestination(for:Place.self) { place in page(place).toolbar(.hidden,for:.navigationBar) }
        }
        .task { await person.refresh() }
        .confirmationDialog(words("Delete all Personal Intelligence data?"),isPresented:$erasing,titleVisibility:.visible) {
            Button(words("Delete everything"),role:.destructive) { Task { await person.eraseAll(); TouchFeedback.shared.play(.confirm) } }
        } message:{ Text(words("This removes the index, goals, plans, history and every choice here. Your photos, calendar and other originals are not touched.")) }
    }
    private func kinds(_ place:Place,_ list:[PersonalSource],_ title:String) -> some View {
        let on = list.filter { person.settings.chosen($0) != .disabled }
        return link(list[0].icon,title,on.isEmpty ? words("Off") : list.count == 1 ? AccessWords.short(person.settings.chosen(list[0])) : L10n.format("%1$lld of %2$lld",table:.personal,on.count,list.count),place)
    }
    private func link(_ icon:String,_ title:String,_ value:String,_ place:Place) -> some View {
        PlateRow(icon:icon,title:title,action:{ path.append(place) }) {
            HStack(spacing:8) { Text(value).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).lineLimit(1); Mark(name:"chevron.right",size:14).foregroundStyle(SheetKit.soft) }
        }
    }
    @ViewBuilder private func page(_ place:Place) -> some View {
        let back = { _ = path.popLast() }
        switch place {
        case .kinds(let list,let title): SourcesPage(title:title,list:list,back:back) { EmptyView() }
        case .photos: SourcesPage(title:words("Photos and what is in them"),list:[.photos],back:back) { PhotoRules() }
        case .files: SourcesPage(title:words("Files and documents"),list:[.documents],back:back) { FileRules() }
        case .ahead: AheadPage(back:back)
        case .actions: ActionsPage(back:back)
        case .dots: DotsPage(back:back)
        case .memory: SourcesPage(title:words("Memory and personalization"),list:[.memory],back:back) { MemoryRules() }
        case .graph: GraphPage(back:back)
        case .index: IndexPage(back:back)
        case .stored: StoredPage(back:back)
        case .history: HistoryPage(back:back)
        case .privacy: PrivacyPage(back:back)
        }
    }
}

enum AccessWords {
    static func short(_ mode:AgentAccess) -> String {
        switch mode {
        case .disabled: words("Off")
        case .read: words("Read only")
        case .ask: words("Ask first")
        case .auto: words("Automatic")
        }
    }
    static func long(_ mode:AgentAccess) -> String {
        switch mode {
        case .disabled: words("Dot cannot see it.")
        case .read: words("Dot can look, and never changes anything.")
        case .ask: words("Dot shows you each change and waits for your yes.")
        case .auto: words("Small changes happen within your limits. Deleting, many changes at once and anything that involves other people still wait for your yes.")
        }
    }
    static func grant(_ grant:PersonalGrant?) -> String {
        switch grant {
        case .granted: words("Allowed in iOS")
        case .limited: words("Partly allowed in iOS")
        case .notAsked,nil: words("iOS will ask when you turn it on")
        case .refused: words("Turned off in iOS Settings")
        case .missing: words("Not available on this device")
        }
    }
    static func scope(_ source:PersonalSource) -> String {
        switch source {
        case .photos: words("What is in your pictures, the words on them, dates and places. Hidden pictures and bank cards are left out.")
        case .calendar: words("Event names, times, places, notes and who is invited.")
        case .reminders: words("Titles, dates, notes and lists.")
        case .contacts: words("Names, relations, birthdays, numbers and addresses. Numbers and addresses are looked up when needed and not indexed.")
        case .health: words("Sleep, steps, distance, energy, heart rate, weight and workouts. Medical records are not included.")
        case .location: words("Where you are at the moment you ask. No history is kept.")
        case .motion: words("Whether you are moving, and your steps for the last seven days.")
        case .weather: words("The forecast from Apple Weather for a place.")
        case .maps: words("Places and travel times from Apple Maps, which receives the place names you ask about.")
        case .documents: words("Only files and folders you add here.")
        case .music: words("What you play most and lately, and starting or pausing music.")
        case .home: words("Lights, switches, fans, blinds and heating. Locks, doors, alarms and cameras are never included.")
        case .notifications: words("Sending you a notification. Notifications from other apps cannot be read.")
        case .memory: words("What you asked Dot to remember, and your goals and habits.")
        }
    }
}

/// A page inside the sheet, with a way back instead of a way out.
struct InnerPage<Content:View>:View {
    let title:String, back:()->Void
    @ViewBuilder let content:Content
    var body:some View {
        ScrollView { VStack(alignment:.leading,spacing:22) { content }.padding(.horizontal,20).padding(.top,8).padding(.bottom,36) }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge:.top,spacing:0) {
                ZStack {
                    Text(title).font(.face(.headline)).lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal,72).accessibilityAddTraits(.isHeader)
                    HStack { RoundGlass("chevron.left",label:words("Back"),action:back); Spacer() }
                }
                .padding(.horizontal,18).padding(.top,18).padding(.bottom,10)
            }
            .background(SheetKit.paper).foregroundStyle(SheetKit.ink).tint(SheetKit.tint)
    }
}

// MARK: One or more kinds of data

struct SourcesPage<Extra:View>:View {
    let title:String, list:[PersonalSource], back:()->Void
    @ViewBuilder let extra:Extra
    @ObservedObject private var person = PersonalIntelligence.shared
    var body:some View {
        InnerPage(title:title,back:back) {
            ForEach(list) { SourcePlate(source:$0,named:list.count > 1) }
            if list.contains(where:{ person.settings.chosen($0) != .disabled }) { extra }
        }
        .task { await person.refresh() }
    }
}

struct SourcePlate:View {
    let source:PersonalSource, named:Bool
    @ObservedObject private var person = PersonalIntelligence.shared
    @State private var last:Date?
    @State private var count = 0
    @State private var refused = false
    @State private var busy = false
    private var mode:AgentAccess { person.settings.chosen(source) }

    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Plate(title:named ? source.title : nil,note:AccessWords.long(mode)) {
                ForEach(source.modes,id:\.self) { choice in
                    if choice != source.modes.first { PlateLine() }
                    PlateRow(title:AccessWords.short(choice),action:{ choose(choice) }) {
                        if busy, choice != .disabled, mode == .disabled { ProgressView().opacity(choice == source.first ? 1 : 0) } else { Mark(name:"check",size:18).foregroundStyle(SheetKit.tint).opacity(mode == choice ? 1 : 0) }
                    }
                    .accessibilityAddTraits(mode == choice ? .isSelected : [])
                }
            }
            Plate {
                VStack(alignment:.leading,spacing:12) {
                    fact(words("iOS permission"),AccessWords.grant(person.grants[source]))
                    fact(words("Dot can use"),AccessWords.scope(source))
                    fact(words("Last used"),last.map { L10n.relativeDate($0) } ?? words("Never"))
                    if source.indexed { fact(words("Indexed"),mode == .disabled ? words("Nothing") : L10n.format("%1$@ items, %2$@",table:.personal,L10n.number(count),Int64(PersonalGraph.shared.size(source)).formatted(.byteCount(style:.file)))) }
                }
                .padding(16)
                if refused || person.grants[source] == .refused || person.grants[source] == .limited {
                    PlateLine()
                    PlateRow(icon:"gearshape",title:words("Change it in iOS Settings"),action:{ if let url = URL(string:UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } })
                }
                if source.indexed, mode != .disabled, count > 0 {
                    PlateLine()
                    PlateRow(icon:"trash",title:words("Clear this index"),action:{ Task { await PersonalIndexer.shared.clear(source); await load() } })
                }
            }
        }
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for:PersonalIndexer.changed)) { _ in Task { await load() } }
    }
    private func load() async { last = await PersonalAudit.shared.last(source); count = await PersonalGraph.shared.counts()[source] ?? 0 }
    private func choose(_ choice:AgentAccess) {
        guard choice != mode, !busy else { return }
        TouchFeedback.shared.play(.detent)
        busy = true
        Task { refused = !(await person.set(choice,for:source)); busy = false; await load() }
    }
    private func fact(_ name:String,_ value:String) -> some View {
        VStack(alignment:.leading,spacing:2) {
            Text(name).font(.face(.footnote)).foregroundStyle(SheetKit.soft)
            Text(value).font(.face(.subheadline)).fixedSize(horizontal:false,vertical:true)
        }
        .frame(maxWidth:.infinity,alignment:.leading).accessibilityElement(children:.combine)
    }
}

struct PhotoRules:View {
    @ObservedObject private var person = PersonalIntelligence.shared
    @State private var albums:[(id:String,name:String,count:Int)] = []
    @State private var tick = 0
    private func bind<T>(_ path:WritableKeyPath<PersonalSettings.Photos,T>) -> Binding<T> {
        Binding(get:{ person.settings.photos[keyPath:path] },set:{ value in person.edit { $0.photos[keyPath:path] = value }; PersonalIndexer.shared.stop(); PersonalIndexer.shared.start() })
    }
    var body:some View {
        IndexProgress()
        Plate(title:words("What is included")) {
            PlateRow(title:words("Videos")) { Toggle("",isOn:bind(\.videos)).labelsHidden().accessibilityLabel(words("Videos")) }
            PlateLine()
            PlateRow(title:words("Hidden pictures")) { Toggle("",isOn:bind(\.hidden)).labelsHidden().accessibilityLabel(words("Hidden pictures")) }
            PlateLine()
            PlateRow(title:words("Sensitive pictures"),detail:words("Uses the check in iOS, when it is on.")) { Toggle("",isOn:bind(\.sensitive)).labelsHidden().accessibilityLabel(words("Sensitive pictures")) }
        }
        Plate(title:words("Dates")) {
            date(words("From"),bind(\.since),Date().addingTimeInterval(-365 * 86400))
            PlateLine()
            date(words("Until"),bind(\.until),Date())
        }
        if !albums.isEmpty {
            Plate(title:words("Albums"),note:words("With nothing chosen, every album is included.")) {
                ForEach(albums,id:\.id) { album in
                    if album.id != albums.first?.id { PlateLine() }
                    PlateRow(title:album.name) {
                        Menu(state(album.id)) {
                            Button(words("As usual")) { choose(album.id,nil) }
                            Button(words("Only these")) { choose(album.id,true) }
                            Button(words("Leave out")) { choose(album.id,false) }
                        }
                        .font(.face(.subheadline))
                    }
                }
            }
        }
        Color.clear.frame(height:0).task { albums = await Task.detached { PhotoSource.albums() }.value }
    }
    private func state(_ id:String) -> String { person.settings.photos.albums.contains(id) ? words("Only these") : person.settings.photos.excluded.contains(id) ? words("Leave out") : words("As usual") }
    private func choose(_ id:String,_ only:Bool?) {
        person.edit { settings in
            settings.photos.albums.removeAll { $0 == id }; settings.photos.excluded.removeAll { $0 == id }
            if only == true { settings.photos.albums.append(id) } else if only == false { settings.photos.excluded.append(id) }
        }
        PersonalIndexer.shared.stop(); PersonalIndexer.shared.start()
    }
    private func date(_ title:String,_ value:Binding<Date?>,_ first:Date) -> some View {
        PlateRow(title:title) {
            if value.wrappedValue != nil {
                DatePicker("",selection:Binding(get:{ value.wrappedValue ?? first },set:{ value.wrappedValue = $0 }),displayedComponents:.date).labelsHidden().accessibilityLabel(title)
                Button { value.wrappedValue = nil } label:{ Mark(name:"xmark",size:15).frame(width:36,height:44) }.accessibilityLabel(words("Any date"))
            } else { Button(words("Any date")) { value.wrappedValue = first }.font(.face(.subheadline)) }
        }
    }
}

/// How far the pictures have been read, with pause and go on.
struct IndexProgress:View {
    @State private var now = PersonalIndexer.shared.photos
    @State private var state = PersonalIndexer.shared.state
    @ObservedObject private var person = PersonalIntelligence.shared
    var body:some View {
        Plate {
            VStack(alignment:.leading,spacing:10) {
                HStack(alignment:.firstTextBaseline) {
                    Text(line).font(.face(.body)).fixedSize(horizontal:false,vertical:true)
                    Spacer()
                    if now.total > 0 { Text(L10n.format("%1$@ of %2$@",table:.personal,L10n.number(now.done),L10n.number(now.total))).font(.face(.subheadline)).monospacedDigit().foregroundStyle(SheetKit.soft) }
                }
                if now.total > 0 { ProgressView(value:Double(min(now.done,now.total)),total:Double(max(1,now.total))).tint(SheetKit.tint).accessibilityLabel(line) }
            }
            .padding(16)
            PlateLine()
            PlateRow(icon:person.settings.photos.paused ? "retry" : "clock",title:person.settings.photos.paused ? words("Go on reading") : words("Pause reading"),action:{ PersonalIndexer.shared.pause(!person.settings.photos.paused) })
        }
        .onReceive(NotificationCenter.default.publisher(for:PersonalIndexer.changed).receive(on:RunLoop.main)) { _ in now = PersonalIndexer.shared.photos; state = PersonalIndexer.shared.state }
    }
    private var line:String {
        if person.settings.photos.paused { return words("Paused") }
        switch state {
        case .working: return words("Reading your pictures")
        case .waiting(.heat): return words("Waiting for the phone to cool down")
        case .waiting(.power): return words("Waiting until Low Power Mode is off")
        case .waiting(.memory): return words("Waiting for free memory")
        case .waiting(.locked): return words("Waiting until you unlock the phone")
        default: return now.total > 0 && now.done >= now.total ? words("All pictures are read") : words("Not started")
        }
    }
}

struct FileRules:View {
    @State private var files = DocumentSource.entries()
    @State private var picking = false
    @State private var problem:String?
    var body:some View {
        Plate(title:words("Your files"),note:problem ?? words("The file stays where it is. Its words are indexed on this device.")) {
            ForEach(files) { file in
                PlateRow(icon:file.folder ? "folder" : "doc",title:file.name,detail:L10n.date(file.added,timeStyle:.omitted)) {
                    Button { Task { await DocumentSource.remove(file.id); files = DocumentSource.entries() } } label:{ Mark(name:"xmark",size:16).foregroundStyle(SheetKit.soft).frame(width:44,height:44) }.accessibilityLabel(L10n.format("Remove %@",table:.personal,file.name))
                }
                PlateLine(inset:54)
            }
            PlateRow(icon:"plus",tint:SheetKit.tint,title:words("Add files or a folder"),action:{ picking = true })
        }
        .fileImporter(isPresented:$picking,allowedContentTypes:[.pdf,.text,.rtf,.image,.html,.folder],allowsMultipleSelection:true) { result in
            do { for url in try result.get() { try DocumentSource.add(url) }; problem = nil } catch { problem = error.localizedDescription }
            files = DocumentSource.entries()
            Task { await PersonalIndexer.shared.sync(.documents) }
        }
    }
}

struct MemoryRules:View {
    @ObservedObject private var person = PersonalIntelligence.shared
    @State private var goals:[PersonalGoal] = []
    var body:some View {
        Plate(note:words("Dot may offer to remember something you said. A guess is never kept as a fact.")) {
            PlateRow(title:words("Offer new memories")) { Toggle("",isOn:Binding(get:{ person.settings.learns },set:{ on in person.edit { $0.learns = on } })).labelsHidden().accessibilityLabel(words("Offer new memories")) }
        }
        if !goals.isEmpty {
            Plate(title:words("Goals and habits")) {
                ForEach(goals) { goal in
                    if goal.id != goals.first?.id { PlateLine() }
                    PlateRow(title:goal.title,detail:goal.closed ? words("Finished") : goal.habit ? L10n.format("%lld days in a row",table:.personal,goal.streak()) : goal.due.map { L10n.date($0,timeStyle:.omitted) } ?? "") {
                        Button { Task { try? await PersonalGoals.shared.drop(goal.id); goals = await PersonalGoals.shared.all() } } label:{ Mark(name:"trash",size:17).foregroundStyle(SheetKit.soft).frame(width:44,height:44) }.accessibilityLabel(L10n.format("Remove %@",table:.personal,goal.title))
                    }
                }
            }
        }
        Color.clear.frame(height:0).task { goals = await PersonalGoals.shared.all() }
    }
}
