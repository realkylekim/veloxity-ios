import SwiftUI

/// Settings, Intelligence, Providers: whose models answer, and what they may be given.
@MainActor enum ProvidersRoom {
    static var heading:String { aiText("Providers") }
    static var detail:String { CustomProvider.label ?? aiText("Use models of your own choice") }
    static func show(_ host:UIViewController,at room:AIRoom? = nil,changed:(()->Void)? = nil) {
        guard ManagedAccess.current == .unmanaged else { return }
        ProviderStore.shared.read()
        let before = CustomProvider.selected
        weak var page:UIViewController?
        let view = ProvidersHome(start:room) { page?.dismiss(animated:true) { if before != CustomProvider.selected { changed?() } } }
        let one = UIHostingController(rootView:view); one.view.backgroundColor = TideTheme.paper.color
        page = one
        host.present(one.asPage(),animated:true)
    }
    /// The same question for others as well. What was said before goes with it; `take` puts one of the answers in place.
    static func several(_ host:UIViewController,question:String,before:[AIMessage],conversation:UUID?,take:@escaping (String)->Void) {
        ProviderStore.shared.read()
        weak var page:UIViewController?
        let view = SeveralPage(question:question,context:AIRequest(model:"",messages:before),conversation:conversation) { text in take(text); page?.dismiss(animated:true) }
            .environment(\.roomBack,.init(closes:true) { page?.dismiss(animated:true) })
        let one = UIHostingController(rootView:view); one.view.backgroundColor = TideTheme.paper.color; page = one
        host.present(one.asPage(),animated:true)
    }
    /// Another model for the conversation that is open. All that was said, and everything that belongs to it, stays.
    static func pick(_ host:UIViewController,for task:AITask = .chat,changed:(()->Void)? = nil) {
        let store = ProviderStore.shared; store.read()
        weak var page:UIViewController?
        let view = ModelPicker(title:task == .chat ? aiText("Who answers") : task.title,task:task,current:store.state.routing.choices[task]?.first,choose:{ place in
            guard let place else { return }
            Task { do { try await AIHub.shared.choose(place,for:task); changed?() } catch { store.fault = ProviderStore.words(error) } }
        },close:{ page?.dismiss(animated:true) })
        let one = SheetKit.host(view,tall:false); page = one
        host.present(one,animated:true)
    }
}

/// One column on a phone, two where there is room. The way taken stays when a Duo is opened or closed.
struct ProvidersHome:View {
    let close:()->Void
    @State private var path:[AIRoom]
    init(start:AIRoom?,close:@escaping ()->Void) { self.close = close; _path = State(initialValue:start.map { [$0] } ?? []) }
    var body:some View {
        GeometryReader { box in
            if box.size.width >= 820 {
                HStack(spacing:0) {
                    ProviderList(chosen:path.first).environment(\.roomBack,.init(closes:true,go:close)).environment(\.roomGo) { path = [$0] }.environment(\.roomQuiet,true)
                        .frame(width:min(420,box.size.width * 0.42))
                    SheetKit.line.frame(width:1).ignoresSafeArea()
                    let first = path.first ?? .choices
                    NavigationStack(path:Binding(get:{ Array(path.dropFirst()) },set:{ path = [first] + $0 })) {
                        page(first).environment(\.roomBack,nil).navigationDestination(for:AIRoom.self) { page($0).environment(\.roomBack,back) }
                    }.id(first).environment(\.roomGo) { path = path.isEmpty ? [first,$0] : path + [$0] }
                }
            } else {
                NavigationStack(path:$path) {
                    ProviderList(chosen:nil).environment(\.roomBack,.init(closes:true,go:close))
                        .navigationDestination(for:AIRoom.self) { page($0).environment(\.roomBack,back) }
                }.environment(\.roomGo) { path.append($0) }
            }
        }.background(SheetKit.paper.ignoresSafeArea())
    }
    private var back:RoomBack { .init { if !path.isEmpty { path.removeLast() } } }
    @ViewBuilder private func page(_ room:AIRoom) -> some View {
        switch room {
        case .add: AddProvider(done:{ path = [.provider($0)] })
        case .service(let id): ConnectService(entry:AICatalogue.entry(id),done:{ path = [.provider($0)] })
        case .builder(let id): ProviderBuilder(id:id,done:{ path = [.provider($0)] })
        case .provider(let id): ProviderCard(id:id,gone:{ path = [] })
        case .keys(let id): KeysPage(id:id)
        case .test(let id): TestPage(id:id)
        case .access(let id): AccessPage(id:id)
        case .nearby: NearbyPage(done:{ path = [.provider($0)] })
        case .models: ModelsPage()
        case .model(let id): ModelCard(id:id)
        case .choices: ChoicesPage()
        case .task(let task): TaskPage(task:task)
        case .rule(let at): RulePage(at:at) { if !path.isEmpty { path.removeLast() } }
        case .dots: DotModelsPage()
        case .dot(let id,let name): DotModelPage(id:id,name:name)
        case .several: SeveralPage()
        case .usage: UsagePage()
        case .privacy: ProviderPrivacy()
        case .journal: JournalPage()
        case .shield,.shieldKinds,.shieldWords,.shieldTrusted,.shieldEach,.shieldActivity,.shieldMaps,.shieldLab: ShieldRoom.page(room)
        }
    }
}

struct ProviderList:View {
    let chosen:AIRoom?
    @Environment(\.roomGo) private var go
    @State private var picking:AITask?
    private var store:ProviderStore { .shared }
    var body:some View {
        RoomPage(aiText("Providers")) {
            VStack(spacing:14) {
                DotParts(portrait:BotProfile.current.avatar(size:208),parts:parts)
                if !store.isActive { idle }
            }
            Plate(title:store.state.providers.isEmpty ? nil : aiText("Connected")) {
                ForEach(store.state.providers) { p in
                    RoomRow(title:p.name,detail:line(p),action:{ go(.provider(p.id)) }) { BrandMark(p).opacity(p.isOn ? 1 : 0.4) }.background(mark(.provider(p.id)))
                    PlateLine(inset:54)
                }
                if !store.state.providers.isEmpty { RoomRow("plus",aiText("Add a provider")) { go(.add) }.background(mark(.add)); PlateLine(inset:54) }
                RoomRow("wifi",aiText("Look on your network")) { go(.nearby) }.background(mark(.nearby))
            }
            Plate(title:aiText("Models")) {
                RoomRow("cube",aiText("All models"),value:count) { go(.models) }.background(mark(.models))
                PlateLine(inset:54)
                RoomRow("arrow.triangle.branch",aiText("Who does what"),value:store.state.routing.mode.title) { go(.choices) }.background(mark(.choices))
                PlateLine(inset:54)
                RoomRow("companion",aiText("Each Dot")) { go(.dots) }.background(mark(.dots))
                PlateLine(inset:54)
                RoomRow("person.2",aiText("Several models together")) { go(.several) }.background(mark(.several))
            }
            Plate {
                RoomRow("gauge.with.dots.needle.67percent",aiText("Usage and costs")) { go(.usage) }.background(mark(.usage))
                PlateLine(inset:54)
                RoomRow("hand.raised",aiText("Privacy"),value:store.state.routing.offline ? aiText("Offline") : "") { go(.privacy) }.background(mark(.privacy))
            }
        }
        .sheet(item:$picking) { task in
            ModelPicker(title:title(task),task:task,current:store.state.routing.choices[task]?.first,open:task == .chat ? nil : aiText("Same as thinking"),choose:{ place in
                store.act {
                    if let place { try await AIHub.shared.choose(place,for:task) } else { try await AIHub.shared.configure { $0.choices[task] = nil } }
                }
            },close:{ picking = nil })
        }
    }
    private func title(_ task:AITask) -> String { switch task { case .vision: aiText("Sees"); case .voice: aiText("Speaks with you"); case .computer: aiText("Acts"); default: aiText("Thinks") } }
    private var parts:[DotParts.Part] {
        [(AITask.chat,"brain"),(.vision,"eye"),(.voice,"waveform"),(.computer,"wrench")].enumerated().map { at,one in
            .init(id:at,title:title(one.0),icon:one.1,place:store.state.routing.choices[one.0]?.first) { picking = one.0 }
        }
    }
    private var count:String { let n = store.state.providers.filter(\.isOn).reduce(0) { $0 + store.state.models($1.id).count }; return n > 0 ? L10n.number(n) : "" }
    /// Answers still come from somewhere else.
    private var idle:some View {
        VStack(spacing:12) {
            Text(store.state.routing.choices[.chat]?.first == nil ? aiText("Pick any model you like for each part. Your Dot, its memories and your conversations stay the same.") : aiText("These models are ready but not in use. Answers still come from where you chose in Settings."))
                .font(.face(.callout)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.center).frame(maxWidth:420)
            if store.state.routing.choices[.chat]?.first != nil { RoomButton(title:aiText("Use these models")) { store.act { try await MainActor.run { try AIHub.shared.activate() }; TouchFeedback.shared.play(.success) } }.frame(maxWidth:360) }
            else if store.state.providers.isEmpty { RoomButton(title:aiText("Add a provider")) { go(.add) }.frame(maxWidth:360) }
        }.frame(maxWidth:.infinity)
    }
    private func line(_ p:AIProvider) -> String {
        if !p.isOn { return aiText("Turned off") }
        let n = store.state.models(p.id).count
        return n == 0 ? p.reach.title : aiText("%@ models",L10n.number(n))
    }
    private func mark(_ room:AIRoom) -> Color { chosen == room ? SheetKit.ink.opacity(0.07) : .clear }
}
extension AITask:Identifiable { var id:String { rawValue } }
extension AIRouteMode {
    var title:String {
        switch self { case .manual: aiText("As I choose"); case .automatic: aiText("Automatic"); case .localFirst: aiText("Near you first"); case .cloudFirst: aiText("Internet first"); case .privacyFirst: aiText("Private first"); case .performance: aiText("Fastest first"); case .cost: aiText("Cheapest first"); case .rules: aiText("My rules") }
    }
    var note:String {
        switch self {
        case .manual: aiText("The model you picked answers. Its spares take over only when it cannot.")
        case .automatic: aiText("Among your models, one that is known to fit the work.")
        case .localFirst: aiText("Models on this device and your network before any on the internet.")
        case .cloudFirst: aiText("Models on the internet first. What started on this device stays here unless you allowed otherwise.")
        case .privacyFirst: aiText("Anything personal stays on this device or your network. If no model there can do it, nothing is sent.")
        case .performance: aiText("The model that answered quickest here lately.")
        case .cost: aiText("The cheapest model that fits, by the prices that are known.")
        case .rules: aiText("Your own rules, read from top to bottom. The first that fits decides.")
        }
    }
}
