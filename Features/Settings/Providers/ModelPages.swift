import SwiftUI

/// Every model of every provider.
struct ModelsPage:View {
    @Environment(\.roomGo) private var go
    @State private var text = ""
    private var store:ProviderStore { .shared }
    var body:some View {
        RoomPage(aiText("All models")) {
            SheetSearch(hint:aiText("Search models"),text:$text)
            if store.state.providers.isEmpty { Text(aiText("Add a provider first. Its models appear here.")).font(.face(.callout)).foregroundStyle(SheetKit.soft).padding(.horizontal,16) }
            ForEach(store.state.providers.filter(\.isOn)) { p in
                let models = store.state.models(p.id).filter { text.isEmpty || $0.name.localizedCaseInsensitiveContains(text) || $0.title?.localizedCaseInsensitiveContains(text) == true || p.name.localizedCaseInsensitiveContains(text) }
                if !models.isEmpty {
                    Plate(title:p.name) {
                        LazyVStack(spacing:0) {
                            ForEach(models) { m in
                                RoomRow(title:m.title ?? m.name,detail:ModelPicker.facts(m),action:{ go(.model(m.id)) }) { BrandMark(p) }
                                if m.id != models.last?.id { PlateLine(inset:54) }
                            }
                        }
                    }
                }
            }
            Plate(note:aiText("Models that are kept on this device, with their downloads and speed.")) { RoomRow("arrow.down.circle",aiText("On this device")) { open() } }
        }
    }
    private func open() {
        guard var top = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first else { return }
        while let next = top.presentedViewController { top = next }
        ModelHub.show(top) { ProviderStore.shared.read() }
    }
}

/// What one model can do, who said so, and what the person knows better.
struct ModelCard:View {
    let id:AIModelID
    @State private var testing = false
    @State private var sure = false
    @State private var tested:Set<AIAbility> = []
    @State private var context = ""
    @State private var limit = ""
    @State private var priceIn = ""
    @State private var priceOut = ""
    @State private var numbers = false
    private var store:ProviderStore { .shared }
    var body:some View {
        RoomPage(store.state.model(id)?.title ?? id.name) {
            if let m = store.state.model(id), let p = store.state.provider(id.provider) {
                VStack(spacing:10) {
                    BrandMark(p,size:44)
                    Text(id.name).font(.system(.footnote,design:.monospaced)).foregroundStyle(SheetKit.soft).textSelection(.enabled).multilineTextAlignment(.center)
                    let line = ModelPicker.facts(m); if !line.isEmpty { Text(line).font(.face(.callout)).monospacedDigit().multilineTextAlignment(.center) }
                }.frame(maxWidth:.infinity).padding(.vertical,6)
                RoomButton(title:store.state.routing.choices[.chat]?.first == .model(id) && store.isActive ? aiText("Answers your conversations") : aiText("Use in conversations"),quiet:store.state.routing.choices[.chat]?.first == .model(id) && store.isActive) { store.act { try await AIHub.shared.choose(.model(id)); TouchFeedback.shared.play(.success) } }
                Plate(title:aiText("What it can do"),note:aiText("What the provider does not say is unknown. Test it, or set it yourself. What you set counts most.")) {
                    ForEach(AIAbility.allCases,id:\.self) { one in
                        if one != AIAbility.allCases.first { PlateLine() }
                        let fact = m.can(one)
                        PlateRow(title:one.title,detail:source(fact)) {
                            Choice(one.title,selection:Binding(get:{ fact.answer },set:{ now in change { $0.facts[one] = .init(answer:now,source:now == .unknown ? .none : .person) } })) {
                                Text(aiText("Can")).tag(AIFact.Answer.yes); Text(aiText("Unknown")).tag(AIFact.Answer.unknown); Text(aiText("Cannot")).tag(AIFact.Answer.no)
                            }
                        }
                    }
                }
                RoomButton(title:aiText("Test what is unknown"),busy:testing,quiet:true) { sure = true }
                Plate(title:aiText("Size and price"),note:aiText("Prices are in US dollars for a million tokens. They are used for estimates and budgets.")) {
                    if numbers {
                        RoomField(title:aiText("Reads at most, in tokens"),text:$context).keyboardType(.numberPad); PlateLine()
                        RoomField(title:aiText("Writes at most, in tokens"),text:$limit).keyboardType(.numberPad); PlateLine()
                        RoomField(title:aiText("Price for reading"),text:$priceIn).keyboardType(.decimalPad); PlateLine()
                        RoomField(title:aiText("Price for writing"),text:$priceOut).keyboardType(.decimalPad); PlateLine()
                        PlateRow(icon:"checkmark",title:aiText("Keep these numbers")) { keep() }
                    } else {
                        figure(aiText("Reads at most, in tokens"),m.context.map(L10n.number)); PlateLine()
                        figure(aiText("Writes at most, in tokens"),m.limit.map(L10n.number)); PlateLine()
                        figure(aiText("Price for reading"),m.price.map { AINumber.money($0.input) }); PlateLine()
                        figure(aiText("Price for writing"),m.price.map { AINumber.money($0.output) }); PlateLine()
                        PlateRow(icon:"pencil",title:aiText("Correct the numbers")) {
                            context = m.context.map(String.init) ?? ""; limit = m.limit.map(String.init) ?? ""; priceIn = m.price.map { String($0.input) } ?? ""; priceOut = m.price.map { String($0.output) } ?? ""
                            withAnimation(.snappy(duration:0.26)) { numbers = true }
                        }
                    }
                }
            }
        }
        .confirmationDialog(aiText("Test this model?"),isPresented:$sure,titleVisibility:.visible) { Button(aiText("Test")) { test() } } message:{
            Text(aiText("This sends up to %1$@ short requests, about %2$@ tokens, on your account.",L10n.number(open.reduce(0) { $0 + $1.requests }),L10n.number(open.reduce(0) { $0 + $1.tokens })))
        }
    }
    private var open:[AIProbe.Estimate] { AIProbe.estimates.filter { store.state.model(id)?.can($0.ability).answer == .unknown } }
    private func figure(_ title:String,_ value:String?) -> some View { PlateRow(title:title) { Text(value ?? aiText("Unknown")).font(.face(.body)).monospacedDigit().foregroundStyle(SheetKit.soft) } }
    private func source(_ fact:AIFact) -> String { switch fact.source { case .none: ""; case .service: aiText("Says the provider"); case .tested: aiText("Tested here"); case .person: aiText("Set by you") } }
    private func change(_ body:@escaping (inout AIModel)->Void) {
        store.act {
            guard var p = store.state.provider(id.provider) else { return }
            if let i = p.models.firstIndex(where:{ $0.name == id.name }) { body(&p.models[i]) } else { var m = AIModel(name:id.name,provider:id.provider); body(&m); p.models.append(m) }
            try await AIHub.shared.keep(p)
        }
    }
    private func number(_ text:String) -> Double? { Double(text.replacingOccurrences(of:",",with:".")) }
    private func keep() {
        change { m in
            m.context = Int(context); m.limit = Int(limit)
            if let a = number(priceIn), let b = number(priceOut) { m.price = AIPrice(input:a,output:b,cached:m.price?.cached,cacheWritten:m.price?.cacheWritten,source:.person) }
        }
        withAnimation(.snappy(duration:0.26)) { numbers = false }
    }
    private func test() {
        guard let p = store.state.provider(id.provider), let m = store.state.model(id) else { return }
        let which = open.map(\.ability); testing = true
        store.act {
            defer { testing = false }
            let secret = try? await AIHub.shared.engine().registry.keys.next(p)
            let facts = try await AIProbe(transport:AIHub.transport,credential:secret,network:p.network).verify(model:m,provider:p,abilities:which)
            change { model in for (one,fact) in facts { model.facts[one] = fact } }
            TouchFeedback.shared.play(.success)
        }
    }
}
