import SwiftUI

/// Which model does which kind of work, and how one is picked.
struct ChoicesPage:View {
    @Environment(\.roomGo) private var go
    private var store:ProviderStore { .shared }
    var body:some View {
        let routing = store.state.routing
        RoomPage(aiText("Who does what")) {
            Plate(note:routing.mode.note) {
                PlateRow(title:aiText("How a model is picked")) {
                    Choice(aiText("How a model is picked"),selection:Binding(get:{ routing.mode },set:{ now in store.act { try await AIHub.shared.configure { $0.mode = now } } })) { ForEach(AIRouteMode.allCases,id:\.self) { Text($0.title).tag($0) } }
                }
            }
            if routing.mode == .rules { rules(routing) }
            Plate(note:aiText("What you leave open goes to the model for conversations, if it can do it.")) {
                ForEach(Array(AITask.allCases.enumerated()),id:\.element) { at,task in
                    if at > 0 { PlateLine(inset:54) }
                    let own = routing.choices[task] ?? []
                    RoomRow(task.icon,task.title,detail:own.count > 1 ? aiText("Then: %@",own.dropFirst().map { AIHub.shared.title($0) }.formatted(.list(type:.and).locale(AppLocalePreferences.shared.formattingLocale))) : "",value:own.first.map { AIHub.shared.title($0) } ?? "") { go(.task(task)) }
                }
            }
        }
    }
    private func rules(_ routing:AIRouting) -> some View {
        Plate(title:aiText("My rules"),note:aiText("If no rule fits, the choices below count.")) {
            ForEach(Array(routing.rules.enumerated()),id:\.offset) { at,rule in
                HStack(spacing:0) {
                    RoomRow(title:RuleWords.when(rule),detail:RuleWords.then(rule),action:{ go(.rule(at)) }) { Text(L10n.number(at + 1)).font(.face(.callout,.medium)).monospacedDigit().foregroundStyle(SheetKit.soft) }
                    if at > 0 { Button { store.act { try await AIHub.shared.configure { $0.rules.swapAt(at,at - 1) } } } label:{ Mark(name:"arrow.up",size:18).frame(width:48,height:48) }.accessibilityLabel(aiText("Move up")) }
                }
                PlateLine(inset:54)
            }
            RoomRow("plus",aiText("New rule")) { go(.rule(nil)) }
        }
    }
}
@MainActor enum RuleWords {
    static func when(_ rule:AIRule) -> String {
        var parts:[String] = []
        if let task = rule.task { parts.append(task.title) }
        if rule.pictures == true { parts.append(aiText("With pictures")) }
        if let length = rule.length { parts.append(aiText("From %@ tokens",L10n.number(length.lowerBound))) }
        if let kinds = rule.labels, !kinds.isEmpty { parts.append(kinds.map(\.title).sorted().formatted(.list(type:.and).locale(AppLocalePreferences.shared.formattingLocale))) }
        if rule.lowBattery == true { parts.append(aiText("Low Power Mode")) }
        if let wifi = rule.wifi { parts.append(aiText(wifi ? "On Wi-Fi" : "Away from Wi-Fi")) }
        if let a = rule.startHour, let b = rule.endHour { parts.append(aiText("From %1$@ to %2$@",hour(a),hour(b))) }
        if let cost = rule.costOver { parts.append(aiText("Costs more than %@",AINumber.money(cost))) }
        return parts.isEmpty ? aiText("Always") : parts.formatted(.list(type:.and).locale(AppLocalePreferences.shared.formattingLocale))
    }
    static func then(_ rule:AIRule) -> String { rule.places.map { AIHub.shared.title($0) }.joined(separator:rule.action == .ordered ? " › " : ", ") }
    static func hour(_ h:Int) -> String { (Calendar.current.date(bySettingHour:h % 24,minute:0,second:0,of:Date()) ?? Date()).formatted(.dateTime.hour().minute().locale(AppLocalePreferences.shared.formattingLocale)) }
}

/// A list of models in order. The first answers, the others stand by.
struct PlaceChain:View {
    let title:String, note:String
    var task:AITask = .chat
    /// They work side by side. Nobody stands by.
    var together = false
    @Binding var places:[AIPlace]
    @State private var adding = false
    var body:some View {
        Plate(title:title.isEmpty ? nil : title,note:note) {
            ForEach(Array(places.enumerated()),id:\.element) { at,place in
                HStack(spacing:0) {
                    HStack(spacing:14) {
                        PlaceMark(place:place).frame(width:24)
                        VStack(alignment:.leading,spacing:3) {
                            Text(AIHub.shared.title(place)).font(.face(.body))
                            if !together { Text(at == 0 ? aiText("Answers") : aiText("Takes over if the one above cannot")).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }
                    if at > 0 { Button { move(at) } label:{ Mark(name:"arrow.up",size:18).frame(width:44,height:48) }.accessibilityLabel(aiText("Move up")) }
                    Button { withAnimation(.snappy(duration:0.24)) { places = places.filter { $0 != place } } } label:{ Mark(name:"xmark",size:16).frame(width:44,height:48) }.foregroundStyle(SheetKit.soft).accessibilityLabel(L10n.string("Remove",table:.common))
                }.padding(.leading,16).padding(.trailing,4).frame(minHeight:60)
                PlateLine(inset:54)
            }
            PlateRow(icon:"plus",title:places.isEmpty ? aiText("Choose a model") : together ? aiText("Add a model") : aiText("Add a spare")) { adding = true }
        }
        .sheet(isPresented:$adding) { ModelPicker(title:title,task:task,choose:{ one in if let one, !places.contains(one) { places = places + [one] } },close:{ adding = false }) }
    }
    private func move(_ at:Int) { var next = places; next.swapAt(at,at - 1); withAnimation(.snappy(duration:0.24)) { places = next }; TouchFeedback.shared.play(.detent) }
}
struct TaskPage:View {
    let task:AITask
    private var store:ProviderStore { .shared }
    var body:some View {
        RoomPage(task.title) {
            PlaceChain(title:"",note:aiText("A spare on the internet never takes over a conversation that started on this device, unless you allow it below."),task:task,places:Binding(get:{ store.state.routing.choices[task] ?? [] },set:{ list in
                store.act {
                    try await AIHub.shared.configure { $0.choices[task] = list.isEmpty && task != .chat ? nil : list }
                }
            }))
            Plate(note:aiText("Off means: what began on this device or your network stays there, even if no model there can answer.")) {
                PlateRow(title:aiText("May move to the internet")) { Toggle("",isOn:Binding(get:{ store.state.routing.mayLeave.contains(task) },set:{ on in store.act { try await AIHub.shared.configure { if on { $0.mayLeave.insert(task) } else { $0.mayLeave.remove(task) } } } })).labelsHidden().accessibilityLabel(aiText("May move to the internet")) }
            }
        }
    }
}

struct RulePage:View {
    let at:Int?, close:()->Void
    @State private var rule = AIRule(places:[])
    @State private var hours = false
    @State private var long = false
    @State private var dear = false
    private var store:ProviderStore { .shared }
    var body:some View {
        RoomPage(at == nil ? aiText("New rule") : aiText("Rule")) {
            Plate(title:aiText("When")) {
                PlateRow(title:aiText("Kind of work")) { Choice(aiText("Kind of work"),selection:$rule.task) { Text(aiText("Any")).tag(AITask?.none); ForEach(AITask.allCases) { Text($0.title).tag(AITask?.some($0)) } } }; PlateLine()
                toggle(aiText("With pictures"),Binding(get:{ rule.pictures == true },set:{ rule.pictures = $0 ? true : nil })); PlateLine()
                toggle(aiText("Low Power Mode"),Binding(get:{ rule.lowBattery == true },set:{ rule.lowBattery = $0 ? true : nil })); PlateLine()
                PlateRow(title:aiText("Network")) { Choice(aiText("Network"),selection:$rule.wifi) { Text(aiText("Any")).tag(Bool?.none); Text(aiText("On Wi-Fi")).tag(Bool?.some(true)); Text(aiText("Away from Wi-Fi")).tag(Bool?.some(false)) } }; PlateLine()
                toggle(aiText("Only at some hours"),$hours)
                if hours {
                    PlateLine(); PlateRow(title:aiText("From")) { clock(Binding(get:{ rule.startHour ?? 22 },set:{ rule.startHour = $0 })) }
                    PlateLine(); PlateRow(title:aiText("To")) { clock(Binding(get:{ rule.endHour ?? 7 },set:{ rule.endHour = $0 })) }
                }
                PlateLine(); toggle(aiText("Long conversations only"),$long)
                if long { PlateLine(); PlateRow(title:aiText("From")) { Choice(aiText("From"),selection:Binding(get:{ rule.length?.lowerBound ?? 16000 },set:{ rule.length = $0...Int.max })) { ForEach([4000,16000,32000,64000,128000],id:\.self) { Text(aiText("%@ tokens",L10n.number($0))).tag($0) } } } }
                PlateLine(); toggle(aiText("Only when it would be expensive"),$dear)
                if dear { PlateLine(); PlateRow(title:aiText("More than")) { Choice(aiText("More than"),selection:Binding(get:{ rule.costOver ?? 0.05 },set:{ rule.costOver = $0 })) { ForEach([0.01,0.05,0.1,0.5,1],id:\.self) { Text(AINumber.money($0)).tag($0) } } } }
            }
            Plate(title:aiText("Contains")) {
                ForEach(AIDatum.allCases.filter { $0 != .conversation },id:\.self) { kind in
                    if kind != .photos { PlateLine(inset:54) }
                    PlateRow(icon:kind.icon,title:kind.title) { Toggle("",isOn:Binding(get:{ rule.labels?.contains(kind) == true },set:{ on in var set = rule.labels ?? []; if on { set.insert(kind) } else { set.remove(kind) }; rule.labels = set.isEmpty ? nil : set })).labelsHidden().accessibilityLabel(kind.title) }
                }
            }
            PlaceChain(title:aiText("Then use"),note:rule.action == .balance ? aiText("The one with the least to do answers.") : rule.action == .parallel ? aiText("All start at once, and the first to answer wins. You pay for all of them.") : aiText("The first answers, the others stand by."),task:rule.task ?? .chat,places:$rule.places)
            if rule.places.count > 1 { Plate { PlateRow(title:aiText("Several models")) { Choice(aiText("Several models"),selection:$rule.action) { Text(aiText("In order")).tag(AIRule.Action.ordered); Text(aiText("Share the work")).tag(AIRule.Action.balance); Text(aiText("Race")).tag(AIRule.Action.parallel) } } } }
            RoomButton(title:aiText("Keep this rule")) { keep() }.disabled(rule.places.isEmpty).opacity(rule.places.isEmpty ? 0.45 : 1)
            if let at { RoomButton(title:aiText("Delete rule"),destructive:true) { store.act { try await AIHub.shared.configure { if $0.rules.indices.contains(at) { $0.rules.remove(at:at) } }; close() } } }
        }
        .onAppear { if let at, store.state.routing.rules.indices.contains(at), rule.places.isEmpty { rule = store.state.routing.rules[at]; hours = rule.startHour != nil; long = rule.length != nil; dear = rule.costOver != nil } }
    }
    private func toggle(_ title:String,_ on:Binding<Bool>) -> some View { PlateRow(title:title) { Toggle("",isOn:on).labelsHidden().accessibilityLabel(title) } }
    private func clock(_ hour:Binding<Int>) -> some View { Choice(aiText("Hour"),selection:hour) { ForEach(0..<24,id:\.self) { Text(RuleWords.hour($0)).tag($0) } } }
    private func keep() {
        var next = rule
        next.startHour = hours ? rule.startHour ?? 22 : nil; next.endHour = hours ? rule.endHour ?? 7 : nil
        next.length = long ? rule.length ?? 16000...Int.max : nil; next.costOver = dear ? rule.costOver ?? 0.05 : nil
        store.act { try await AIHub.shared.configure { if let at, $0.rules.indices.contains(at) { $0.rules[at] = next } else { $0.rules.append(next) } }; TouchFeedback.shared.play(.confirm); close() }
    }
}

struct DotModelsPage:View {
    @Environment(\.roomGo) private var go
    @State private var dots:[(id:String,name:String)] = [(PersonalSettings.main,BotProfile.current.name),(PersonalSettings.companion,aiText("Companions"))]
    private var store:ProviderStore { .shared }
    var body:some View {
        RoomPage(aiText("Each Dot")) {
            Text(aiText("A Dot can have a brain, eyes, a voice and hands from different providers. What you leave open is the same as for everything else.")).font(.face(.callout)).foregroundStyle(SheetKit.soft).padding(.horizontal,16)
            Plate {
                ForEach(dots,id:\.id) { dot in
                    if dot.id != dots.first?.id { PlateLine(inset:54) }
                    let own = store.state.routing.dots[CustomProvider.dot(dot.id)]
                    RoomRow(title:dot.name,value:own?.main.map { AIHub.shared.title($0) } ?? "",action:{ go(.dot(dot.id,dot.name)) }) {
                        if let main = own?.main { PlaceMark(place:main) } else { Mark(name:"companion",size:23).foregroundStyle(SheetKit.soft) }
                    }
                }
            }
        }
        .task { for dot in await ComputerDots.dots() where !dots.contains(where:{ $0.id == dot.id }) { dots.append(dot) } }
    }
}
struct DotModelPage:View {
    let id:String, name:String
    private struct Slot:Identifiable { let id:Int, path:WritableKeyPath<AIDotModels,AIPlace?>, title:String, icon:String, task:AITask }
    @State private var picking:Slot?
    private var store:ProviderStore { .shared }
    private var own:AIDotModels { store.state.routing.dots[CustomProvider.dot(id)] ?? AIDotModels() }
    private var slots:[Slot] {
        [.init(id:0,path:\.main,title:aiText("Thinks"),icon:"brain",task:.companion),.init(id:1,path:\.vision,title:aiText("Sees"),icon:"eye",task:.vision),
         .init(id:2,path:\.voice,title:aiText("Speaks with you"),icon:"waveform",task:.voice),.init(id:3,path:\.tools,title:aiText("Acts"),icon:"wrench",task:.computer),
         .init(id:4,path:\.reasoning,title:aiText("Hard questions"),icon:"lightbulb",task:.reasoning),.init(id:5,path:\.spare,title:aiText("Stands by"),icon:"arrow.triangle.2.circlepath",task:.companion)]
    }
    var body:some View {
        RoomPage(name) {
            DotParts(portrait:BotProfile.current.avatar(size:208),parts:slots.prefix(4).map { slot in .init(id:slot.id,title:slot.title,icon:slot.icon,place:own[keyPath:slot.path]) { picking = slot } })
            Plate(note:aiText("Memories, character and tools belong to the Dot, not to the model. They stay when you change it.")) {
                ForEach(slots.suffix(2)) { slot in
                    if slot.id > 4 { PlateLine(inset:54) }
                    RoomRow(slot.icon,slot.title,value:own[keyPath:slot.path].map { AIHub.shared.title($0) } ?? "") { picking = slot }
                }
            }
            if store.state.routing.dots[CustomProvider.dot(id)] != nil { RoomButton(title:aiText("Same as everything else"),quiet:true) { store.act { try await AIHub.shared.configure { $0.dots[CustomProvider.dot(id)] = nil } } } }
        }
        .sheet(item:$picking) { slot in
            ModelPicker(title:slot.title,task:slot.task,current:own[keyPath:slot.path],open:aiText("Same as everything else"),choose:{ place in
                var next = own; next[keyPath:slot.path] = place
                let empty = [next.main,next.spare,next.reasoning,next.vision,next.voice,next.tools].allSatisfy { $0 == nil }
                store.act { try await AIHub.shared.configure { $0.dots[CustomProvider.dot(id)] = empty ? nil : next } }
            },close:{ picking = nil })
        }
    }
}
