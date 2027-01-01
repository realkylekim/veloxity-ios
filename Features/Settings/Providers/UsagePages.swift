import SwiftUI
import Charts

/// What was used and what it cost. What a provider billed and what was worked out here are never mixed up.
struct UsagePage:View {
    @State private var span = 1
    @State private var by = AIUsageBook.Group.provider
    @State private var all:AIUsageBook.Stats?
    @State private var days:[AIUsageBook.Stats] = []
    @State private var parts:[AIUsageBook.Stats] = []
    @State private var budgets:[AIBudget] = []
    @State private var editing:AIBudget?
    @State private var names:[UUID:String] = [:]
    private var store:ProviderStore { .shared }
    private static let spans:[AIBudget.Period] = [.day,.week,.month]
    var body:some View {
        RoomPage(aiText("Usage and costs")) {
            TabsRow(titles:[aiText("Today"),aiText("This week"),aiText("This month")],index:$span)
            if let all, all.count > 0 {
                VStack(spacing:6) {
                    Text(all.spent.map(AINumber.money) ?? aiText("Unknown")).font(.face(.largeTitle,.semibold)).monospacedDigit().contentTransition(.numericText())
                    Text(origin(all)).font(.face(.callout)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.center)
                }.frame(maxWidth:.infinity).padding(.vertical,8)
                if span > 0, days.count > 1 { chart }
                Plate {
                    figure(aiText("Questions"),L10n.number(all.count)); PlateLine()
                    figure(aiText("Read"),aiText("%@ tokens",L10n.number(all.usage.input))); PlateLine()
                    figure(aiText("Written"),aiText("%@ tokens",L10n.number(all.usage.output))); PlateLine()
                    figure(aiText("First word after"),all.ttft.map(AINumber.seconds)); PlateLine()
                    figure(aiText("Speed"),all.rate.map { aiText("%@ tokens a second",$0.formatted(.number.precision(.fractionLength(0)))) }); PlateLine()
                    figure(aiText("Whole answer"),all.seconds.map(AINumber.seconds)); PlateLine()
                    figure(aiText("Failed"),L10n.percent(all.errorRate)); PlateLine()
                    figure(aiText("Read from cache"),L10n.percent(all.cacheHit),all.saving.map { $0 > 0 ? aiText("Saved about %@",AINumber.money($0)) : "" } ?? "")
                }
                Plate {
                    PlateRow(title:aiText("Split by")) { Choice(aiText("Split by"),selection:$by) { ForEach([AIUsageBook.Group.provider,.model,.dot,.conversation,.task,.account],id:\.self) { Text(title($0)).tag($0) } } }
                    ForEach(Array(parts.prefix(30).enumerated()),id:\.offset) { _,one in
                        PlateLine()
                        HStack(alignment:.firstTextBaseline,spacing:12) {
                            VStack(alignment:.leading,spacing:3) { Text(label(one)).font(.face(.body)).lineLimit(2); Text(aiText("%1$@ questions, %2$@ tokens",L10n.number(one.count),AINumber.short(one.usage.input + one.usage.output))).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }.frame(maxWidth:.infinity,alignment:.leading)
                            Text(one.spent.map(AINumber.money) ?? aiText("Unknown")).font(.face(.body)).monospacedDigit()
                        }.padding(.horizontal,16).padding(.vertical,12)
                    }
                }
            } else if all != nil { Text(aiText("Nothing was asked in this time.")).font(.face(.callout)).foregroundStyle(SheetKit.soft).frame(maxWidth:.infinity).padding(.vertical,40) }
            Plate(title:aiText("Budgets"),note:aiText("Costs that a model has no price for cannot be counted. Such a model is not asked while a strict budget is on.")) {
                ForEach(budgets) { one in
                    RoomRow(title:aiText("%1$@ %2$@",AINumber.money(one.limit),period(one.period)),detail:[one.provider.map { store.state.provider($0)?.name ?? "" } ?? aiText("All providers"),one.hard ? aiText("Stops there") : aiText("Only tells you")].joined(separator:"\n"),action:{ editing = one }) { Mark(name:"creditcard",size:21) }; PlateLine(inset:54)
                }
                RoomRow("plus",aiText("New budget")) { editing = AIBudget(period:.month,provider:nil,dot:nil,limit:10) }
            }
        }
        .task(id:"\(span)\(by.rawValue)") { await load() }
        .sheet(item:$editing) { one in BudgetSheet(budget:one,isNew:!budgets.contains { $0.id == one.id },keep:{ next in
            save { list in if let i = list.firstIndex(where:{ $0.id == next.id }) { list[i] = next } else { list.append(next) } }
        },remove:{ save { $0.removeAll { $0.id == one.id } } },close:{ editing = nil }) }
    }
    private func save(_ change:@escaping (inout [AIBudget])->Void) { store.act { let book = try AIHub.shared.engine().usage; var list = await book.budgets; change(&list); try await book.configure(list); budgets = list } }
    private func load() async {
        guard let book = try? AIHub.shared.engine().usage else { return }
        let range = Self.spans[span].interval(Date())
        budgets = await book.budgets
        all = try? await book.query(range).first; days = (try? await book.query(range,by:[.day])) ?? []
        parts = ((try? await book.query(range,by:[by])) ?? []).sorted { ($0.spent ?? 0,$0.count) > ($1.spent ?? 0,$1.count) }
        names = [CustomProvider.dot(PersonalSettings.main):BotProfile.current.name,CustomProvider.dot(PersonalSettings.companion):aiText("Companions")]
        for dot in await ComputerDots.dots() { names[CustomProvider.dot(dot.id)] = dot.name }
    }
    private func origin(_ one:AIUsageBook.Stats) -> String {
        switch (one.reported ?? 0 > 0,one.estimated ?? 0 > 0) {
        case (true,true): aiText("%1$@ billed by the provider, the rest estimated here",AINumber.money(one.reported ?? 0))
        case (true,false): aiText("Billed by the provider")
        case (false,true): aiText("Estimated here from the prices that are known")
        default: aiText("No prices are known for these models")
        }
    }
    private var chart:some View {
        let dates = days.compactMap { one -> (Date,Double)? in guard let text = one.keys[.day], let date = try? Date(text,strategy:.iso8601.year().month().day()) else { return nil }; return (date,one.spent ?? 0) }
        return Chart(dates,id:\.0) { one in
            BarMark(x:.value(aiText("Day"),one.0,unit:.day),y:.value(aiText("Cost"),one.1),width:.ratio(0.62)).foregroundStyle(SheetKit.tint).clipShape(.rect(cornerRadius:4))
                .accessibilityLabel(L10n.date(one.0,timeStyle:.omitted)).accessibilityValue(AINumber.money(one.1))
        }
        .chartYAxis { AxisMarks(position:.trailing,values:.automatic(desiredCount:3)) { value in AxisGridLine().foregroundStyle(SheetKit.line); AxisValueLabel { if let v = value.as(Double.self) { Text(AINumber.money(v)).font(.face(.caption2)) } } } }
        .chartXAxis { AxisMarks(values:.stride(by:.day,count:span == 1 ? 1 : 7)) { AxisValueLabel(format:.dateTime.day().month(.defaultDigits).locale(AppLocalePreferences.shared.formattingLocale)) } }
        .frame(height:150).padding(16).background(SheetKit.plate,in:.rect(cornerRadius:SheetKit.corner,style:.continuous))
    }
    private func figure(_ title:String,_ value:String?,_ detail:String = "") -> some View { PlateRow(title:title,detail:detail) { Text(value ?? aiText("Unknown")).font(.face(.body)).monospacedDigit().foregroundStyle(SheetKit.soft) } }
    private func title(_ one:AIUsageBook.Group) -> String { switch one { case .provider: aiText("Provider"); case .model: aiText("Model"); case .dot: aiText("Dot"); case .conversation: aiText("Conversation"); case .task: aiText("Kind of work"); case .account: aiText("Key"); default: one.rawValue } }
    private func period(_ one:AIBudget.Period) -> String { switch one { case .day: aiText("a day"); case .week: aiText("a week"); case .month: aiText("a month") } }
    private func label(_ one:AIUsageBook.Stats) -> String {
        let key = one.keys[by] ?? "", id = UUID(uuidString:key)
        switch by {
        case .provider: return id.flatMap { store.state.provider($0)?.name } ?? (id == AIPlace.device.id.provider ? aiText("On this device") : aiText("Removed provider"))
        case .dot: return id.map { names[$0] ?? aiText("A Dot") } ?? aiText("No Dot")
        case .task: return AITask(rawValue:key)?.title ?? key
        case .conversation: return id.map { ProviderTitles.shared.name($0) } ?? aiText("Outside conversations")
        case .account: return id.flatMap { id in store.state.providers.lazy.flatMap { (try? AIHub.shared.engine().registry.keys.vault.accounts($0.id)) ?? [] }.first { $0.id == id } }.map { $0.label.isEmpty ? "••••" + $0.key.suffix(4) : $0.label } ?? aiText("No key")
        default: return key.isEmpty ? aiText("Unknown") : key
        }
    }
}
/// Titles of the conversations on this device.
@MainActor final class ProviderTitles {
    static let shared = ProviderTitles()
    private var known:[UUID:String]?
    func name(_ id:UUID) -> String {
        if known == nil { known = Dictionary(((try? ChatArchive(user:HybridRuntime.deviceSpace))?.threads ?? []).map { ($0.id,$0.locked == true ? aiText("Locked conversation") : $0.title) }) { a,_ in a } }
        return known?[id].flatMap { $0.isEmpty ? nil : $0 } ?? aiText("A conversation")
    }
}
private struct BudgetSheet:View {
    @State var budget:AIBudget
    let isNew:Bool, keep:(AIBudget)->Void, remove:()->Void, close:()->Void
    @State private var amount = ""
    var body:some View {
        SheetPage(title:isNew ? aiText("New budget") : aiText("Budget"),done:aiText("Keep"),ready:(value ?? 0) > 0,commit:{ var next = budget; next.limit = value ?? next.limit; keep(next); close() },close:close) {
            Plate {
                RoomField(title:aiText("At most, in US dollars"),hint:"10",text:$amount).keyboardType(.decimalPad); PlateLine()
                PlateRow(title:aiText("Every")) { Choice(aiText("Every"),selection:$budget.period) { Text(aiText("Day")).tag(AIBudget.Period.day); Text(aiText("Week")).tag(AIBudget.Period.week); Text(aiText("Month")).tag(AIBudget.Period.month) } }; PlateLine()
                PlateRow(title:aiText("For")) { Choice(aiText("For"),selection:$budget.provider) { Text(aiText("All providers")).tag(UUID?.none); ForEach(ProviderStore.shared.state.providers) { Text($0.name).tag(UUID?.some($0.id)) } } }; PlateLine()
                PlateRow(title:aiText("Tell me at")) { Choice(aiText("Tell me at"),selection:$budget.warnAt) { ForEach([0.5,0.8,0.9,1],id:\.self) { Text(L10n.percent($0)).tag($0) } } }; PlateLine()
                PlateRow(title:aiText("Stop when it is used up")) { Toggle("",isOn:$budget.hard).labelsHidden().accessibilityLabel(aiText("Stop when it is used up")) }
            }
            if !isNew { RoomButton(title:aiText("Delete budget"),destructive:true) { remove(); close() } }
        }.onAppear { if amount.isEmpty { amount = budget.limit.formatted(.number.grouping(.never)) } }
    }
    private var value:Double? { Double(amount.replacingOccurrences(of:",",with:".")) }
}

struct ProviderPrivacy:View {
    @Environment(\.roomGo) private var go
    private var store:ProviderStore { .shared }
    var body:some View {
        let routing = store.state.routing
        RoomPage(aiText("Privacy")) {
            Plate(note:aiText("No question goes to the internet. Models on this device keep working.")) {
                PlateRow(title:aiText("Offline")) { Toggle("",isOn:Binding(get:{ routing.offline },set:{ on in store.act { try await AIHub.shared.configure { $0.offline = on }; TouchFeedback.shared.play(.settle) } })).labelsHidden().accessibilityLabel(aiText("Offline")) }
                if routing.offline { PlateLine(); PlateRow(title:aiText("Allow models on my network")) { Toggle("",isOn:Binding(get:{ routing.allowNetwork },set:{ on in store.act { try await AIHub.shared.configure { $0.allowNetwork = on } } })).labelsHidden().accessibilityLabel(aiText("Allow models on my network")) } }
            }
            Plate { RoomRow("shield",ShieldRoom.heading,value:ShieldRoom.detail) { go(.shield) } }
            Plate(title:aiText("What each may be given"),note:aiText("Questions go straight from this device to the provider. Veloxity is not in between and sees neither them nor your keys.")) {
                if store.state.providers.isEmpty { PlateRow(title:aiText("No provider yet")) }
                ForEach(store.state.providers) { p in
                    if p.id != store.state.providers.first?.id { PlateLine(inset:54) }
                    let given = AIDatum.allCases.filter { p.grants.answer($0) == .allow }
                    RoomRow(title:p.name,detail:given.isEmpty ? aiText("Nothing without asking") : given.map(\.title).formatted(.list(type:.and).locale(AppLocalePreferences.shared.formattingLocale)),action:{ go(.access(p.id)) }) { BrandMark(p) }
                }
            }
            Plate {
                RoomRow("clock",aiText("What was sent"),detail:aiText("Which kinds of things went where, and when. Never the words themselves.")) { go(.journal) }; PlateLine(inset:54)
                PlateRow(icon:"arrow.counterclockwise",title:aiText("Ask me again"),detail:aiText("Forgets every yes given for one conversation")) { AIConsent.shared.forget(); TouchFeedback.shared.play(.settle) }
            }
        }
    }
}
struct JournalPage:View {
    @State private var entries:[AIJournal.Entry]?
    @State private var export:ProfileFile?
    @State private var clearing = false
    private var store:ProviderStore { .shared }
    var body:some View {
        RoomPage(aiText("What was sent")) {
            if let entries {
                if entries.isEmpty { Text(aiText("Nothing was sent yet.")).font(.face(.callout)).foregroundStyle(SheetKit.soft).frame(maxWidth:.infinity).padding(.vertical,40) } else {
                    Plate {
                        LazyVStack(spacing:0) {
                            ForEach(Array(entries.reversed().prefix(300).enumerated()),id:\.offset) { at,one in
                                if at > 0 { PlateLine(inset:54) }
                                HStack(alignment:.top,spacing:14) {
                                    Group { if let p = store.state.provider(one.provider) { BrandMark(p) } else { BrandMark(service:"device") } }.frame(width:24)
                                    VStack(alignment:.leading,spacing:3) {
                                        Text(one.counts.keys.sorted { $0.rawValue < $1.rawValue }.map(\.title).formatted(.list(type:.and).locale(AppLocalePreferences.shared.formattingLocale))).font(.face(.body))
                                        Text(one.model + "\n" + L10n.date(one.date) + (one.masked > 0 ? "\n" + aiText("%@ details covered",L10n.number(one.masked)) : "")).font(.face(.footnote)).foregroundStyle(SheetKit.soft)
                                    }.frame(maxWidth:.infinity,alignment:.leading)
                                }.padding(.horizontal,16).padding(.vertical,12)
                            }
                        }
                    }
                    RoomButton(title:aiText("Export"),quiet:true) { store.act { export = ProfileFile(data:try await AIHub.shared.engine().journal.export()) } }
                    RoomButton(title:aiText("Delete this list"),destructive:true) { clearing = true }
                }
            } else { ProgressView().frame(maxWidth:.infinity).padding(40) }
        }
        .task { entries = (try? await AIHub.shared.engine().journal.entries) ?? [] }
        .confirmationDialog(aiText("Delete this list?"),isPresented:$clearing,titleVisibility:.visible) { Button(aiText("Delete this list"),role:.destructive) { store.act { try await AIHub.shared.engine().journal.clear(); entries = [] } } }
        .fileExporter(isPresented:Binding(get:{ export != nil },set:{ if !$0 { export = nil } }),document:export,contentType:.json,defaultFilename:"Veloxity access") { _ in export = nil }
    }
}
