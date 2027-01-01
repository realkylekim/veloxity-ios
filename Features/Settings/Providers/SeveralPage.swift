import SwiftUI

/// One question for more than one model.
struct SeveralPage:View {
    var question = ""
    var context:AIRequest?
    var conversation:UUID?
    var take:((String)->Void)?
    private enum Way:CaseIterable { case comparison, council, mixture, review, check, refine }
    private struct Card:Identifiable { let id:String, place:AIPlace, phase:AIEnsemble.Phase; var text = "", cost:Double?, fault:AIFault.Kind?, done = false }
    @State private var text = ""
    @State private var way = Way.comparison
    @State private var members:[AIPlace] = []
    @State private var cards:[Card] = []
    @State private var job:Task<Void,Never>?
    @State private var final:String?
    @State private var cost:Double?
    private var store:ProviderStore { .shared }
    var body:some View {
        RoomPage(aiText("Several models together")) {
            Plate(note:note) {
                PlateRow(title:aiText("How they work")) { Choice(aiText("How they work"),selection:$way) { ForEach(Way.allCases,id:\.self) { Text(title($0)).tag($0) } } }
            }
            PlaceChain(title:aiText("Who takes part"),note:roles,together:true,places:$members)
            Plate { SheetEditor(hint:aiText("Your question"),text:$text,least:96,limit:20000) }
            RoomButton(title:job == nil ? aiText("Ask them") : L10n.string("Stop",table:.common),quiet:job != nil) { job == nil ? run() : job?.cancel() }.disabled(!ready).opacity(ready ? 1 : 0.45)
            if let final, way != .comparison {
                VStack(alignment:.leading,spacing:12) {
                    Text(aiText("Together")).font(.face(.headline)).accessibilityAddTraits(.isHeader)
                    Text(final).font(.face(.body)).textSelection(.enabled)
                    bottom(final)
                }.padding(18).frame(maxWidth:.infinity,alignment:.leading).background(SheetKit.plate,in:.rect(cornerRadius:SheetKit.corner,style:.continuous))
                if let cost { Text(aiText("All of it cost about %@.",AINumber.money(cost))).font(.face(.footnote)).foregroundStyle(SheetKit.soft).padding(.horizontal,16) }
            }
            LazyVGrid(columns:[GridItem(.adaptive(minimum:280),spacing:12,alignment:.top)],alignment:.leading,spacing:12) { ForEach(cards) { card in show(card) } }
        }
        .onAppear { if text.isEmpty { text = question }; if members.isEmpty { members = Array(start.prefix(2)) } }
        .onDisappear { job?.cancel() }
    }
    private var start:[AIPlace] {
        var list = store.state.routing.choices[.chat] ?? []
        for id in store.state.recents + store.state.favourites { let place = AIPlace.model(id); if !list.contains(place), store.state.model(id) != nil { list.append(place) } }
        return list
    }
    private var ready:Bool { !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && members.count >= (way == .review ? 3 : way == .check || way == .refine ? 1 : 2) }
    private func title(_ way:Way) -> String { switch way { case .comparison: aiText("Side by side"); case .council: aiText("Council"); case .mixture: aiText("In layers"); case .review: aiText("Plan, do, review"); case .check: aiText("Check the facts"); case .refine: aiText("Draft here, finish there") } }
    private var note:String {
        switch way {
        case .comparison: aiText("Each answers by itself. You compare.")
        case .council: aiText("Each answers, then judges the others without knowing who wrote what. The first one sums up.")
        case .mixture: aiText("Each answers, then improves on what all of them wrote.")
        case .review: aiText("The first plans, the second does it, the third reviews and sends it back if needed.")
        case .check: aiText("The first names the facts in the text, the others judge each one.")
        case .refine: aiText("The model on this device writes a draft, the chosen one finishes it.")
        }
    }
    private var roles:String { way == .review ? aiText("Three models: plans, does, reviews.") : aiText("Every one of them is asked, and every one of them costs.") }
    private func run() {
        cards = []; final = nil; cost = nil
        let mode:AIEnsemble.Mode = switch way { case .comparison: .comparison; case .council: .council(chair:members[0]); case .mixture: .mixture(layers:2); case .review: .review(returns:2); case .check: .crossCheck; case .refine: .refine }
        var ask = CustomProvider.ask(.init(instruction:context?.system ?? "",text:text))
        if let context { ask.labelled.request.messages = context.messages + [AIMessage(.user,text)] }
        ask.conversation = conversation; ask.resume = false
        let team = members
        job = Task {
            defer { job = nil }
            do {
                if let conversation { try await CustomProvider.ready(conversation,for:team) }
                let result = try await AIEnsemble(AIHub.shared.engine()).run(mode,ask,members:team) { event in Task { @MainActor in take(event) } }
                final = result.final?.text; cost = result.cost
                TouchFeedback.shared.play(.completion)
            } catch is CancellationError {} catch { if (error as? AIFault)?.kind != .cancelled { store.fault = ProviderStore.words(error) } }
        }
    }
    private func take(_ event:AIEnsemble.Event) {
        func index(_ phase:AIEnsemble.Phase,_ place:AIPlace) -> Int? { cards.lastIndex { $0.phase == phase && $0.place == place && !$0.done } }
        switch event {
        case .began(let phase,let place): withAnimation(.snappy(duration:0.26)) { cards.append(Card(id:UUID().uuidString,place:place,phase:phase)) }
        case .delta(let phase,let place,.text(let more)): if let i = index(phase,place) { cards[i].text += more }
        case .delta: break
        case .ended(let one): if let i = index(one.phase,one.place) { cards[i].done = true; cards[i].cost = one.cost; cards[i].fault = one.fault; if let text = one.answer?.text { cards[i].text = text } }
        }
    }
    private func phase(_ one:AIEnsemble.Phase) -> String { switch one { case .answer: aiText("Answer"); case .rank: aiText("Judges"); case .chair: aiText("Sums up"); case .mix: aiText("Improves"); case .plan: aiText("Plans"); case .execute: aiText("Does it"); case .review: aiText("Reviews"); case .claims: aiText("Finds the facts"); case .verdict: aiText("Judges the facts"); case .draft: aiText("Draft"); case .refine: aiText("Finishes") } }
    private func show(_ card:Card) -> some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:11) {
                PlaceMark(place:card.place,size:24)
                VStack(alignment:.leading,spacing:1) { Text(AIHub.shared.title(card.place)).font(.face(.callout,.medium)).lineLimit(1); Text(phase(card.phase)).font(.face(.caption)).foregroundStyle(SheetKit.soft) }
                Spacer()
                if !card.done { ProgressView() } else if let cost = card.cost { Text(AINumber.money(cost)).font(.face(.footnote)).monospacedDigit().foregroundStyle(SheetKit.soft) }
            }
            if let fault = card.fault { Text(AIFault(fault,"").errorDescription ?? "").font(.face(.callout)).foregroundStyle(.red) }
            else { Text(card.text).font(.face(.callout)).textSelection(.enabled); if card.done, !card.text.isEmpty { bottom(card.text) } }
        }.padding(16).frame(maxWidth:.infinity,alignment:.leading).background(SheetKit.plate,in:.rect(cornerRadius:SheetKit.corner,style:.continuous))
    }
    private func bottom(_ text:String) -> some View {
        HStack(spacing:4) {
            Button { UIPasteboard.general.string = text; TouchFeedback.shared.play(.copy) } label:{ Mark(name:"copy",size:19).frame(width:44,height:36) }.accessibilityLabel(L10n.string("Copy",table:.common))
            if let take { Button { take(text) } label:{ Text(aiText("Use this answer")).font(.face(.callout,.medium)).frame(minHeight:36) } }
        }.foregroundStyle(SheetKit.tint)
    }
}
