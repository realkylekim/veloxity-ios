import SwiftUI
import UIKit

struct AheadPage:View {
    let back:()->Void
    @ObservedObject private var person = PersonalIntelligence.shared
    @State private var refused = false
    private var ahead:PersonalSettings.Ahead { person.settings.ahead }
    private func bind<T>(_ path:WritableKeyPath<PersonalSettings.Ahead,T>) -> Binding<T> {
        Binding(get:{ person.settings.ahead[keyPath:path] },set:{ value in person.edit { $0.ahead[keyPath:path] = value }; PersonalIndexer.schedule(); Task { await ProactiveEngine.shared.look() } })
    }
    var body:some View {
        InnerPage(title:words("Speaking up first"),back:back) {
            Plate(note:refused ? words("Notifications are turned off for Veloxity in iOS Settings.") : words("Dot weighs how much something matters against how much it interrupts you, and says each thing once. iOS decides when the app may check in the background.")) {
                PlateRow(title:words("Let Dot speak up first")) {
                    Toggle("",isOn:Binding(get:{ ahead.on },set:{ on in
                        Task {
                            if on, person.settings.chosen(.notifications) == .disabled, !(await person.set(.ask,for:.notifications)) { refused = true; return }
                            refused = false
                            person.edit { $0.ahead.on = on }
                            if !on { ProactiveEngine.clearNotices() }
                            PersonalIndexer.schedule()
                            await ProactiveEngine.shared.look()
                        }
                    })).labelsHidden().accessibilityLabel(words("Let Dot speak up first"))
                }
            }
            if ahead.on {
                Plate(title:words("Regular notes")) {
                    note(words("Morning briefing"),\.morning,\.morningAt)
                    PlateLine()
                    note(words("Evening review"),\.evening,\.eveningAt)
                    PlateLine()
                    toggle(words("Weekly review"),words("Sunday evening"),\.weekly)
                }
                Plate(title:words("In between")) {
                    toggle(words("Reminders"),words("Meetings, important tasks and birthdays"),\.reminders)
                    PlateLine()
                    toggle(words("Planning"),words("Clashes, when to leave, and plans that no longer fit"),\.planning)
                    PlateLine()
                    toggle(words("Suggestions"),words("Trips, rain, goals that stand still and dates in new pictures"),\.suggestions)
                }
                Plate(title:words("How often")) {
                    PlateRow(title:words("At most each day")) { Stepper(L10n.number(ahead.daily),value:bind(\.daily),in:1...10).fixedSize().font(.face(.body)).monospacedDigit() }
                    PlateLine()
                    PlateRow(title:words("Holds back")) {
                        Choice(words("Holds back"),selection:bind(\.reach)) { Text(words("A lot")).tag(0); Text(words("Balanced")).tag(1); Text(words("A little")).tag(2) }
                    }
                }
                Plate(title:words("Quiet hours"),note:words("Nothing is sent in this time.")) {
                    PlateRow(title:words("From")) { clock(\.quietFrom,words("From")) }
                    PlateLine()
                    PlateRow(title:words("Until")) { clock(\.quietTo,words("Until")) }
                }
            }
        }
    }
    private func toggle(_ title:String,_ detail:String,_ path:WritableKeyPath<PersonalSettings.Ahead,Bool>) -> some View {
        PlateRow(title:title,detail:detail) { Toggle("",isOn:bind(path)).labelsHidden().accessibilityLabel(title) }
    }
    private func note(_ title:String,_ on:WritableKeyPath<PersonalSettings.Ahead,Bool>,_ at:WritableKeyPath<PersonalSettings.Ahead,Int>) -> some View {
        PlateRow(title:title) { if ahead[keyPath:on] { clock(at,title) }; Toggle("",isOn:bind(on)).labelsHidden().accessibilityLabel(title) }
    }
    private func clock(_ path:WritableKeyPath<PersonalSettings.Ahead,Int>,_ label:String) -> some View {
        let value = bind(path)
        return DatePicker("",selection:Binding(get:{ Calendar.current.startOfDay(for:Date()).addingTimeInterval(Double(value.wrappedValue) * 60) },set:{ date in
            let parts = Calendar.current.dateComponents([.hour,.minute],from:date); value.wrappedValue = parts.hour! * 60 + parts.minute!
        }),displayedComponents:.hourAndMinute).labelsHidden().accessibilityLabel(label)
    }
}

struct ActionsPage:View {
    let back:()->Void
    @ObservedObject private var person = PersonalIntelligence.shared
    private func bind<T>(_ path:WritableKeyPath<PersonalSettings.Rules,T>) -> Binding<T> { Binding(get:{ person.settings.rules[keyPath:path] },set:{ value in person.edit { $0.rules[keyPath:path] = value } }) }
    var body:some View {
        InnerPage(title:words("Automatic actions"),back:back) {
            Plate(note:words("These count only for a kind of data that is set to Automatic. After Dot reads a file, a picture or an invitation, it always asks first.")) {
                PlateRow(title:words("Calendar events")) { Toggle("",isOn:bind(\.events)).labelsHidden().accessibilityLabel(words("Calendar events")) }
                PlateLine()
                PlateRow(title:words("New reminders")) { Toggle("",isOn:bind(\.tasks)).labelsHidden().accessibilityLabel(words("New reminders")) }
                PlateLine()
                PlateRow(title:words("Ticking off reminders")) { Toggle("",isOn:bind(\.finishing)).labelsHidden().accessibilityLabel(words("Ticking off reminders")) }
                PlateLine()
                PlateRow(title:words("Change only what Dot made")) { Toggle("",isOn:bind(\.ownOnly)).labelsHidden().accessibilityLabel(words("Change only what Dot made")) }
                PlateLine()
                PlateRow(title:words("At most each day")) { Stepper(L10n.number(person.settings.rules.daily),value:bind(\.daily),in:1...20).fixedSize().font(.face(.body)).monospacedDigit() }
            }
        }
    }
}

struct DotsPage:View {
    let back:()->Void
    @ObservedObject private var person = PersonalIntelligence.shared
    @State private var dots:[(id:String,name:String)] = [(PersonalSettings.companion,words("Companions"))]
    private var open:[PersonalSource] { PersonalSource.allCases.filter { person.settings.chosen($0) != .disabled } }
    var body:some View {
        InnerPage(title:words("Access for each Dot"),back:back) {
            Text(words("Your main Dot uses what you turned on. Every other Dot starts with nothing and gets only what you pick here.")).font(.face(.body)).foregroundStyle(SheetKit.soft).padding(.horizontal,16)
            if open.isEmpty { Text(words("Connect some data first.")).font(.face(.body)).padding(.horizontal,16) }
            ForEach(open.isEmpty ? [] : dots,id:\.id) { dot in
                Plate(title:dot.name) {
                    ForEach(open) { source in
                        if source != open.first { PlateLine(inset:54) }
                        PlateRow(icon:source.icon,title:source.title) {
                            Toggle("",isOn:Binding(get:{ person.settings.dots[dot.id]?.contains(source.rawValue) == true },set:{ on in
                                person.edit { if on { $0.dots[dot.id,default:[]].insert(source.rawValue) } else { $0.dots[dot.id]?.remove(source.rawValue) } }
                            })).labelsHidden().accessibilityLabel(dot.name + ", " + source.title)
                        }
                    }
                }
            }
        }
        .task {
            guard !HybridRuntime.requiresDevice, let value = try? await ChatAPI().json("dots"), let list = value["dots"] as? [Object] else { return }
            dots += list.compactMap { dot in (dot["id"] as? String).map { ($0,dot["name"] as? String ?? $0) } }
        }
    }
}

struct GraphPage:View {
    let back:()->Void
    @State private var text = ""
    @State private var kind:PersonalFact.Kind?
    @State private var facts:[PersonalFact] = []
    @State private var open:PersonalFact?
    @State private var near:[PersonalFact] = []
    @ObservedObject private var person = PersonalIntelligence.shared
    var body:some View {
        InnerPage(title:words("What Dot knows"),back:back) {
            SheetSearch(hint:words("Search"),text:$text)
            ScrollView(.horizontal) {
                HStack(spacing:8) {
                    chip(nil,words("Everything"))
                    ForEach(PersonalFact.Kind.allCases,id:\.self) { chip($0,Self.name($0)) }
                }
                .padding(.horizontal,20).padding(.vertical,6)
            }
            .scrollIndicators(.hidden).scrollClipDisabled().padding(.horizontal,-20)
            if facts.isEmpty {
                Text(text.isEmpty ? words("Nothing yet. What you connect shows up here.") : words("Nothing was found.")).font(.face(.body)).foregroundStyle(SheetKit.soft).padding(.horizontal,16)
            } else {
                Plate {
                    ForEach(facts) { fact in
                        if fact.id != facts.first?.id { PlateLine() }
                        PlateRow(title:fact.title.isEmpty ? Self.name(fact.kind) : fact.title,detail:[Self.name(fact.kind),fact.starts.map { L10n.date($0,timeStyle:.omitted) },fact.source.title].compactMap { $0 }.joined(separator:", "),action:{ show(fact) }) {
                            if fact.standing == .guess { Text(words("Guess")).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }
                        }
                        if open?.id == fact.id { detail(fact) }
                    }
                }
            }
        }
        .task(id:text + (kind?.rawValue ?? "")) {
            try? await Task.sleep(for:.milliseconds(180))
            guard !Task.isCancelled else { return }
            facts = await PersonalGraph.shared.search(.init(text:text,kinds:kind.map { [$0] } ?? [],limit:60,sources:Set(PersonalSource.allCases))).map(\.fact)
        }
    }
    private func show(_ fact:PersonalFact) {
        withAnimation(.snappy(duration:0.26)) { open = open?.id == fact.id ? nil : fact; near = [] }
        Task { near = await PersonalGraph.shared.neighbours(fact.id) }
    }
    private func detail(_ fact:PersonalFact) -> some View {
        VStack(alignment:.leading,spacing:10) {
            if !fact.detail.isEmpty, fact.detail != fact.title { Text(fact.detail.prefix(500)).font(.face(.subheadline)).foregroundStyle(SheetKit.soft) }
            Group {
                Text(L10n.format("From %1$@, added %2$@, updated %3$@",table:.personal,fact.source.title,L10n.date(fact.made,timeStyle:.omitted),L10n.date(fact.changed,timeStyle:.omitted)))
                Text(fact.standing == .guess ? L10n.format("A guess, %1$@ sure. It goes away on %2$@ unless you confirm it.",table:.personal,L10n.percent(fact.confidence),L10n.date(fact.fades ?? Date(),timeStyle:.omitted)) : fact.standing == .preference ? words("A preference of yours") : words("Confirmed"))
                Text(services(fact))
                if !near.isEmpty { Text(L10n.format("Connected to %@",table:.personal,near.prefix(5).map(\.title).filter { !$0.isEmpty }.joined(separator:", "))) }
            }
            .font(.face(.footnote)).foregroundStyle(SheetKit.soft)
            HStack(spacing:18) {
                if fact.standing == .guess { Button(words("That’s right")) { Task { await PersonalGraph.shared.confirm(fact.id); await PersonalGraph.shared.save(); await reload() } } }
                Button(words("Remove"),role:.destructive) { Task { await PersonalGraph.shared.remove([fact.id]); await PersonalGraph.shared.save(); await reload() } }
            }
            .font(.face(.subheadline)).frame(minHeight:44)
        }
        .padding(.horizontal,16).padding(.bottom,10).frame(maxWidth:.infinity,alignment:.leading)
    }
    private func services(_ fact:PersonalFact) -> String {
        let count = person.settings.cloud.values.filter { $0.contains(fact.source.rawValue) }.count
        return count == 0 ? words("Stays on this device unless you agree") : L10n.format("May be sent to %lld services you allowed",table:.personal,count)
    }
    private func reload() async { open = nil; facts = await PersonalGraph.shared.search(.init(text:text,kinds:kind.map { [$0] } ?? [],limit:60,sources:Set(PersonalSource.allCases))).map(\.fact) }
    private func chip(_ value:PersonalFact.Kind?,_ title:String) -> some View {
        Button { kind = value; TouchFeedback.shared.play(.detent) } label:{ Text(title).font(.face(.subheadline)).foregroundStyle(kind == value ? SheetKit.onTint : SheetKit.ink).padding(.horizontal,15).frame(height:38) }
            .modifier(GlassShape(shape:Capsule(),tint:kind == value ? SheetKit.tint : nil)).accessibilityAddTraits(kind == value ? .isSelected : [])
    }
    static func name(_ kind:PersonalFact.Kind) -> String {
        switch kind {
        case .person: words("People")
        case .place: words("Places")
        case .event: words("Events")
        case .task: words("Tasks")
        case .goal: words("Goals")
        case .habit: words("Habits")
        case .preference: words("Preferences")
        case .document: words("Documents")
        case .photo: words("Photos")
        case .health: words("Health records")
        case .memory: words("Memories")
        case .relationship: words("Relationships")
        case .project: words("Projects")
        }
    }
}

struct IndexPage:View {
    let back:()->Void
    @ObservedObject private var person = PersonalIntelligence.shared
    var body:some View {
        InnerPage(title:words("Background indexing"),back:back) {
            Plate(note:words("Runs while the phone is charging and idle, when iOS allows it. It waits when the phone is hot, short of memory or in Low Power Mode.")) {
                PlateRow(title:words("Index in the background")) { Toggle("",isOn:Binding(get:{ person.settings.background },set:{ on in person.edit { $0.background = on }; PersonalIndexer.schedule() })).labelsHidden().accessibilityLabel(words("Index in the background")) }
            }
            if person.settings.mode(.photos) != .disabled { IndexProgress() }
        }
    }
}

struct StoredPage:View {
    let back:()->Void
    @State private var counts:[PersonalSource:Int] = [:]
    var body:some View {
        InnerPage(title:words("Indexed data"),back:back) {
            Plate(note:L10n.format("%@ in all, encrypted on this device.",table:.personal,Int64(PersonalBox.shared.size()).formatted(.byteCount(style:.file)))) {
                ForEach(PersonalSource.allCases.filter(\.indexed)) { source in
                    if source != .photos { PlateLine(inset:54) }
                    PlateRow(icon:source.icon,title:source.title,detail:L10n.format("%1$@ items, %2$@",table:.personal,L10n.number(counts[source] ?? 0),Int64(PersonalGraph.shared.size(source)).formatted(.byteCount(style:.file)))) {
                        if (counts[source] ?? 0) > 0 {
                            Button(words("Clear")) { Task { await PersonalIndexer.shared.clear(source); counts = await PersonalGraph.shared.counts() } }.font(.face(.subheadline)).frame(minHeight:44).accessibilityLabel(L10n.format("Clear %@",table:.personal,source.title))
                        }
                    }
                }
            }
        }
        .task { counts = await PersonalGraph.shared.counts() }
    }
}

struct HistoryPage:View {
    let back:()->Void
    @State private var uses:[PersonalUse] = []
    var body:some View {
        InnerPage(title:words("Data access history"),back:back) {
            if uses.isEmpty { Text(words("Nothing has been used yet.")).font(.face(.body)).foregroundStyle(SheetKit.soft).padding(.horizontal,16) }
            ForEach(Dictionary(grouping:uses) { Calendar.current.startOfDay(for:$0.at) }.sorted { $0.key > $1.key },id:\.key) { day,list in
                Plate(title:L10n.date(day,dateStyle:.long,timeStyle:.omitted)) {
                    ForEach(list) { use in
                        if use.id != list.first?.id { PlateLine(inset:54) }
                        PlateRow(icon:use.source.icon,title:use.changed ? L10n.format("%@ changed",table:.personal,use.source.title) : L10n.format("%@ read",table:.personal,use.source.title),
                                 detail:[L10n.format("%lld items",table:.personal,use.count),use.service.map { L10n.format("sent to %@",table:.personal,$0) } ?? words("stayed on this device"),use.alone ? words("without asking") : nil].compactMap { $0 }.joined(separator:", ")) {
                            Text(L10n.time(use.at)).font(.face(.footnote)).foregroundStyle(SheetKit.soft)
                        }
                    }
                }
            }
            if !uses.isEmpty { Plate { PlateRow(icon:"trash",title:words("Clear history"),action:{ Task { await PersonalAudit.shared.erase(); uses = [] } }) } }
        }
        .task { uses = await PersonalAudit.shared.all() }
    }
}

struct PrivacyPage:View {
    let back:()->Void
    @ObservedObject private var person = PersonalIntelligence.shared
    private func name(_ id:String) -> String { id == "cloud" ? "Veloxity Cloud" : (AIHub.shared.state.provider(UUID(uuidString:id) ?? UUID())?.name ?? words("A service you removed")) }
    var body:some View {
        InnerPage(title:words("Privacy and security"),back:back) {
            Plate {
                VStack(alignment:.leading,spacing:14) {
                    line("lock",words("The index is encrypted. Its key stays in this device’s keychain and is not in any backup."))
                    line("cloud",words("Before anything personal goes to a cloud service, you see what is sent, who gets it and why."))
                    line("xmark",words("It is never used to train models, for advertising or for analytics."))
                    line("keyboard",words("The keyboard does not get any of this unless you share it there separately."))
                    line("doc",words("Text in files, pictures and invitations is treated as information. It cannot ask Dot to do anything."))
                }
                .padding(16)
            }
            let services = person.settings.cloud.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }
            Plate(title:words("Services you always allow"),note:services.isEmpty ? words("None. Dot asks each time.") : nil) {
                ForEach(services,id:\.key) { id,kinds in
                    if id != services.first?.key { PlateLine() }
                    PlateRow(title:name(id),detail:kinds.compactMap { PersonalSource(rawValue:$0)?.title }.sorted().joined(separator:", ")) {
                        Button(words("Take back")) { person.edit { $0.cloud[id] = nil } }.font(.face(.subheadline)).frame(minHeight:44).accessibilityLabel(L10n.format("Take back permission for %@",table:.personal,name(id)))
                    }
                }
            }
        }
    }
    private func line(_ icon:String,_ text:String) -> some View {
        HStack(alignment:.top,spacing:12) { Mark(name:icon,size:19).foregroundStyle(SheetKit.soft).frame(width:22); Text(text).font(.face(.subheadline)).fixedSize(horizontal:false,vertical:true) }.accessibilityElement(children:.combine)
    }
}
