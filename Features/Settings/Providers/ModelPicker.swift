import SwiftUI

/// Chooses a model for something. What is not known about a model is said to be unknown, never guessed.
struct ModelPicker:View {
    let title:String
    var task:AITask = .chat
    var current:AIPlace?
    /// Offered on top where leaving it open means something.
    var open:String?
    var only:UUID?
    let choose:(AIPlace?)->Void
    let close:()->Void
    @State private var text = ""
    @State private var filters:Set<AIAbility> = []
    @State private var near = false
    @State private var liked = false
    @State private var picks:[AIModelRegistry.Pick] = []
    @State private var busy:[AIModelID:Bool] = [:]
    @State private var loading = false
    private var store:ProviderStore { .shared }
    private static let offered:[AIAbility] = [.vision,.tools,.reasoning,.webSearch,.imageMaking,.speech,.transcription,.embeddings]
    var body:some View {
        SheetPage(title:title,close:close) {
            SheetSearch(hint:aiText("Search models"),text:$text)
            ScrollView(.horizontal) {
                HStack(spacing:8) {
                    chip(aiText("Favorites"),"star",liked) { liked.toggle() }
                    chip(aiText("Near you"),"house",near) { near.toggle() }
                    ForEach(Self.offered,id:\.self) { one in chip(one.title,nil,filters.contains(one)) { filters.formSymmetricDifference([one]) } }
                }.padding(.horizontal,20)
            }.scrollIndicators(.hidden).scrollClipDisabled().padding(.horizontal,-20)
            if text.isEmpty, !liked, filters.isEmpty, only == nil, open != nil || store.hasDevice && task.talks {
                Plate {
                    if let open { special(open,"",nil) { Mark(name:"arrow.forward",size:21) } }
                    if store.hasDevice, task.talks {
                        if open != nil { PlateLine(inset:54) }
                        special(aiText("On this device"),LocalModel.installed.first(where:\.verified)?.name ?? "Apple Intelligence",.device) { BrandMark(service:"device") }
                    }
                }
            }
            let groups = groups
            if groups.isEmpty, !loading {
                VStack(spacing:8) {
                    Text(store.state.providers.isEmpty ? aiText("No provider yet") : aiText("No model fits")).font(.face(.headline))
                    Text(store.state.providers.isEmpty ? aiText("Add a provider first. Its models appear here.") : aiText("Take a filter away, or look at the models marked as unknown.")).font(.face(.callout)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.center)
                }.frame(maxWidth:.infinity).padding(.vertical,36)
            }
            ForEach(groups,id:\.title) { group in
                Plate(title:group.title) {
                    LazyVStack(spacing:0) {
                        ForEach(Array(group.picks.enumerated()),id:\.element.model.id) { at,pick in
                            if at > 0 { PlateLine(inset:54) }
                            row(pick)
                        }
                    }
                }
            }
            if !unknown.isEmpty, !filters.isEmpty || task.ability != .text {
                Plate(title:aiText("Not known whether they can"),note:aiText("The provider doesn’t say. You can test a model, or set it by hand.")) {
                    LazyVStack(spacing:0) {
                        ForEach(Array(unknown.enumerated()),id:\.element.model.id) { at,pick in
                            if at > 0 { PlateLine(inset:54) }
                            row(pick)
                        }
                    }
                }
            }
        }
        .task(id:key) { await load() }
        .task {
            guard let engine = try? AIHub.shared.engine() else { return }
            loading = picks.isEmpty
            for p in store.state.providers where p.isOn { _ = try? await engine.models.refresh(p.id) }
            loading = false; store.read(); await load()
        }
    }
    private var key:String { text + filters.map(\.rawValue).sorted().joined() + (liked ? "1" : "0") + (near ? "1" : "0") }
    private var needs:Set<AIAbility> { task.ability == .text ? filters : filters.union([task.ability]) }
    private func load() async {
        guard let engine = try? AIHub.shared.engine() else { return }
        let all = await engine.models.search(text,abilities:needs,showUnknown:true,favouritesOnly:liked,provider:only)
        picks = near ? all.filter { (store.state.provider($0.model.provider)?.reach ?? .internet) != .internet } : all
        for pick in picks.prefix(60) { busy[pick.model.id] = !(await engine.health.status(pick.model.id).available) }
    }
    private func knows(_ pick:AIModelRegistry.Pick) -> Bool { needs.allSatisfy { pick.model.can($0).answer == .yes } }
    private var unknown:[AIModelRegistry.Pick] { picks.filter { !knows($0) } }
    private var groups:[(title:String,picks:[AIModelRegistry.Pick])] {
        let known = picks.filter(knows)
        var result:[(String,[AIModelRegistry.Pick])] = []
        if text.isEmpty, only == nil {
            let recent = known.filter { ($0.recent ?? .max) < 4 }.sorted { $0.recent! < $1.recent! }
            if !recent.isEmpty { result.append((aiText("Used lately"),recent)) }
        }
        for p in store.state.providers {
            let own = known.filter { $0.model.provider == p.id }
            if !own.isEmpty { result.append((p.name,own)) }
        }
        return result
    }
    private func chip(_ title:String,_ icon:String?,_ on:Bool,_ act:@escaping ()->Void) -> some View {
        Button { act(); TouchFeedback.shared.play(.detent) } label:{
            HStack(spacing:7) { if let icon { Mark(name:icon,size:16) }; Text(title).font(.face(.subheadline)) }
                .padding(.horizontal,14).frame(minHeight:40).foregroundStyle(on ? SheetKit.onTint : SheetKit.ink)
                .background(on ? SheetKit.tint : SheetKit.plate,in:Capsule()).contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    private func special<L:View>(_ title:String,_ detail:String,_ place:AIPlace?,@ViewBuilder _ lead:()->L) -> some View {
        Button { take(place) } label:{
            HStack(spacing:14) {
                lead().frame(width:28)
                VStack(alignment:.leading,spacing:3) { Text(title).font(.face(.body)); if !detail.isEmpty { Text(detail).font(.face(.footnote)).foregroundStyle(SheetKit.soft) } }.frame(maxWidth:.infinity,alignment:.leading)
                if place == current { Mark(name:"checkmark",size:18).foregroundStyle(SheetKit.tint) }
            }.padding(.horizontal,16).padding(.vertical,13).frame(minHeight:56).contentShape(Rectangle())
        }.buttonStyle(PlatePress()).accessibilityAddTraits(place == current ? .isSelected : [])
    }
    private func take(_ place:AIPlace?) { TouchFeedback.shared.play(.confirm); choose(place); close() }
    private func row(_ pick:AIModelRegistry.Pick) -> some View {
        let m = pick.model, id = m.id, on = current == .model(id), p = store.state.provider(m.provider)
        return HStack(spacing:0) {
            Button { take(.model(id)) } label:{
                HStack(spacing:14) {
                    if let p { BrandMark(p).frame(width:28) }
                    VStack(alignment:.leading,spacing:3) {
                        Text(m.title ?? m.name).font(.face(.body)).multilineTextAlignment(.leading)
                        let line = Self.facts(m,latency:pick.latency)
                        if busy[id] == true { Text(aiText("Busy right now")).font(.face(.footnote)).foregroundStyle(.orange) }
                        else if !line.isEmpty { Text(line).font(.face(.footnote)).monospacedDigit().foregroundStyle(SheetKit.soft).multilineTextAlignment(.leading) }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    if on { Mark(name:"checkmark",size:18).foregroundStyle(SheetKit.tint) }
                }.padding(.leading,16).padding(.vertical,12).frame(minHeight:56).contentShape(Rectangle())
            }.buttonStyle(PlatePress()).accessibilityAddTraits(on ? .isSelected : [])
            Button {
                TouchFeedback.shared.play(.bookmark)
                store.act { try await AIHub.shared.engine().registry.mark(id,favourite:!pick.favourite); await load() }
            } label:{ Mark(name:pick.favourite ? "star.fill" : "star",size:19).foregroundStyle(pick.favourite ? SheetKit.tint : SheetKit.soft).frame(width:52,height:56) }
                .accessibilityLabel(aiText(pick.favourite ? "Remove from favorites" : "Add to favorites"))
        }
    }
    /// How much it reads, what it costs, how fast it was here.
    static func facts(_ m:AIModel,latency:Double? = nil) -> String {
        var parts:[String] = []
        if let context = m.context { parts.append(aiText("Reads %@ tokens",AINumber.short(context))) }
        if let price = m.price { parts.append(price.input == 0 && price.output == 0 ? aiText("Free") : aiText("%1$@ in, %2$@ out per million",AINumber.money(price.input),AINumber.money(price.output))) }
        if let latency { parts.append(aiText("%@ to answer",AINumber.seconds(latency))) }
        return parts.joined(separator:"\n")
    }
}
