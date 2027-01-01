import SwiftUI
import AuthenticationServices
import UniformTypeIdentifiers

/// One connected service.
struct ProviderCard:View {
    let id:UUID, gone:()->Void
    @Environment(\.roomGo) private var go
    @State private var name = ""
    @State private var loading = false
    @State private var leaving = false
    @State private var export:ProfileFile?
    @State private var choosing = false
    @State private var accounts = 0
    private var store:ProviderStore { .shared }
    var body:some View {
        if let p = store.state.provider(id) { page(p) } else { RoomPage("") { EmptyView() } }
    }
    private func page(_ p:AIProvider) -> some View {
        let models = store.state.models(id), used = AITask.allCases.filter { store.state.routing.choices[$0]?.first?.id.provider == id }
        return RoomPage(p.name) {
            HStack(spacing:16) {
                BrandMark(p,size:46).frame(width:58)
                VStack(alignment:.leading,spacing:4) {
                    TextField(aiText("Name"),text:$name).font(.face(.headline)).submitLabel(.done).onSubmit { change { $0.name = name.isEmpty ? $0.name : name } }
                    Text(p.reach == .internet ? URL(string:p.base)?.host() ?? p.base : p.reach.title).font(.face(.footnote)).foregroundStyle(SheetKit.soft).textSelection(.enabled)
                }
                Toggle("",isOn:Binding(get:{ p.isOn },set:{ on in change { $0.isOn = on } })).labelsHidden().accessibilityLabel(aiText("In use"))
            }.padding(.horizontal,6)
            if p.isOn, store.state.routing.choices[.chat]?.first?.id.provider != id, !models.isEmpty { RoomButton(title:aiText("Choose its model for conversations")) { choosing = true } }
            if !used.isEmpty { Text(aiText("Used for: %@",used.map(\.title).formatted(.list(type:.and).locale(AppLocalePreferences.shared.formattingLocale)))).font(.face(.callout)).foregroundStyle(SheetKit.soft).padding(.horizontal,16) }
            Plate(note:refreshed) {
                if models.isEmpty { NameModel(provider:id) } else {
                    ForEach(models.prefix(5)) { m in
                        RoomRow(title:m.title ?? m.name,detail:m.title == nil || m.title == m.name ? "" : m.name,action:{ go(.model(m.id)) }) { Mark(name:"cube",size:21) }; PlateLine(inset:54)
                    }
                    if models.count > 5 { RoomRow("square.grid.2x2",aiText("All %@ models",L10n.number(models.count))) { go(.models) }; PlateLine(inset:54) }
                    NameModel(provider:id)
                }
                PlateLine()
                Button { refresh() } label:{
                    HStack(spacing:14) { Group { if loading { ProgressView() } else { Mark(name:"arrow.clockwise",size:21) } }.frame(width:24); Text(aiText("Ask for the list again")).font(.face(.body)); Spacer() }.padding(.horizontal,16).frame(minHeight:56).contentShape(Rectangle())
                }.buttonStyle(PlatePress()).disabled(loading)
            }
            Plate {
                if p.auth != .none || p.reach != .internet { RoomRow("key",aiText("Keys"),value:accounts > 1 ? L10n.number(accounts) : "") { go(.keys(id)) }; PlateLine(inset:54) }
                RoomRow("hand.raised",aiText("What it may be given")) { go(.access(id)) }; PlateLine(inset:54)
                RoomRow("waveform.path.ecg",aiText("Test the connection")) { go(.test(id)) }; PlateLine(inset:54)
                RoomRow("slider.horizontal.3",aiText("Advanced")) { go(.builder(id)) }
            }
            if let space = EarlierChats(id) {
                Plate(note:aiText("This provider had conversations of its own before all your providers shared one history.")) {
                    RoomRow("clock.arrow.circlepath",space.shown ? aiText("Its earlier chats are shown") : aiText("Show its earlier chats")) { space.show() }
                }
            }
            Plate {
                RoomRow("square.and.arrow.up",aiText("Export the settings"),detail:aiText("Without keys")) { store.act { export = ProfileFile(data:try AIProfile.export(p).data) } }
                PlateLine(inset:54)
                PlateRow(icon:"trash",title:aiText("Remove provider"),destructive:true) { leaving = true }
            }
        }
        .onAppear { name = p.name; accounts = (try? AIHub.shared.engine().registry.keys.vault.accounts(id).count) ?? 0 }
        .onDisappear { if name != p.name, !name.isEmpty { change { $0.name = name } } }
        .sheet(isPresented:$choosing) { ModelPicker(title:aiText("Who answers"),current:store.state.routing.choices[.chat]?.first,only:id,choose:{ place in if let place { store.act { try await AIHub.shared.choose(place) } } },close:{ choosing = false }) }
        .confirmationDialog(aiText("Remove %@?",p.name),isPresented:$leaving,titleVisibility:.visible) {
            Button(aiText("Remove provider"),role:.destructive) { store.act { try await AIHub.shared.remove(id); TouchFeedback.shared.play(.delete); gone() } }
        } message:{ Text(aiText("Its keys are deleted from this device. Your conversations stay.")) }
        .fileExporter(isPresented:Binding(get:{ export != nil },set:{ if !$0 { export = nil } }),document:export,contentType:.json,defaultFilename:p.name) { _ in export = nil }
    }
    private var refreshed:String? { store.state.refreshed[id].map { aiText("List from %@",L10n.date($0)) } }
    private func change(_ body:@escaping (inout AIProvider)->Void) { store.act { guard var p = store.state.provider(id) else { return }; body(&p); try await AIHub.shared.keep(p) } }
    private func refresh() {
        loading = true
        store.act { defer { loading = false }; _ = try await AIHub.shared.engine().models.refresh(id,force:true); TouchFeedback.shared.play(.settle) }
    }
}
struct ProfileFile:FileDocument {
    static let readableContentTypes = [UTType.json]
    var data = Data()
    init(data:Data) { self.data = data }
    init(configuration:ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration:WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents:data) }
}
/// Before there was one history for all, each connection kept its own.
@MainActor private struct EarlierChats {
    let id:UUID
    init?(_ id:UUID) {
        guard let root = try? FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:false), UserDefaults.standard.string(forKey:AIHub.space) != nil else { return nil }
        let folder = root.appendingPathComponent("Conversations/" + ChatArchive.key("direct-workspace-" + id.uuidString))
        guard FileManager.default.fileExists(atPath:folder.path), ProviderStore.shared.state.providers.count > 1 else { return nil }
        self.id = id
    }
    var shown:Bool { UserDefaults.standard.string(forKey:AIHub.space) == id.uuidString }
    func show() {
        UserDefaults.standard.set(id.uuidString,forKey:AIHub.space); ProviderStore.shared.read()
        NotificationCenter.default.post(name:IntelligencePolicy.changed,object:nil); TouchFeedback.shared.play(.settle)
    }
}
/// For what a service does not list.
private struct NameModel:View {
    let provider:UUID
    @State private var open = false
    @State private var name = ""
    var body:some View {
        if open {
            HStack(spacing:8) {
                TextField(aiText("Name of the model"),text:$name).font(.face(.body)).autocorrectionDisabled().textInputAutocapitalization(.never).onSubmit(add)
                Button(action:add) { Mark(name:"checkmark",size:19).frame(width:44,height:44) }.disabled(name.isEmpty).accessibilityLabel(L10n.string("Add",table:.common))
            }.padding(.leading,16).padding(.trailing,6).frame(minHeight:56)
        } else { PlateRow(icon:"plus",title:aiText("Write in a model")) { withAnimation(.snappy(duration:0.24)) { open = true } } }
    }
    private func add() {
        let one = name.trimmingCharacters(in:.whitespacesAndNewlines); guard !one.isEmpty else { return }
        ProviderStore.shared.act {
            guard var p = AIHub.shared.state.provider(provider) else { return }
            if !p.models.contains(where:{ $0.name == one }) { var m = AIModel(name:one,provider:provider); m.own = true; p.models.append(m) }
            try await AIHub.shared.keep(p); name = ""; open = false; TouchFeedback.shared.play(.confirm)
        }
    }
}

/// Several accounts at one service. They take turns, and one that is refused rests.
struct KeysPage:View {
    let id:UUID
    @State private var keys:[AISecret] = []
    @State private var adding = false
    @State private var next = AISecret()
    @State private var trash:AISecret?
    @State private var signing = false
    private var store:ProviderStore { .shared }
    var body:some View {
        let p = store.state.provider(id)
        RoomPage(aiText("Keys")) {
            Plate(note:aiText("Keys stay in this device’s Keychain. With more than one, requests take turns, and a key that is refused is left out for a while.")) {
                ForEach(keys) { key in
                    HStack(spacing:14) {
                        Mark(name:"key",size:21).frame(width:24).opacity(key.isOn ? 1 : 0.4)
                        VStack(alignment:.leading,spacing:3) {
                            Text(key.label.isEmpty ? ending(key) : key.label).font(.face(.body))
                            Text(aiText("Added %@",L10n.date(key.added,timeStyle:.omitted))).font(.face(.footnote)).foregroundStyle(SheetKit.soft)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                        Toggle("",isOn:Binding(get:{ key.isOn },set:{ on in edit { list in if let i = list.firstIndex(where:{ $0.id == key.id }) { list[i].isOn = on } } })).labelsHidden().accessibilityLabel(key.label.isEmpty ? ending(key) : key.label)
                        Button { trash = key } label:{ Mark(name:"trash",size:19).frame(width:44,height:44) }.foregroundStyle(.red).accessibilityLabel(aiText("Delete key"))
                    }.padding(.leading,16).padding(.trailing,6).frame(minHeight:60)
                    PlateLine(inset:54)
                }
                if case .oauth(let config)? = p?.auth { PlateRow(icon:"person",title:signing ? aiText("Waiting for the sign-in…") : aiText("Sign in")) { sign(config) } }
                else { PlateRow(icon:"plus",title:aiText("Add a key")) { withAnimation(.snappy(duration:0.24)) { adding.toggle() } } }
            }
            if adding {
                Plate {
                    RoomField(title:aiText("Name, so you know it again"),text:$next.label); PlateLine()
                    if [.basic,.aws].contains(p?.auth ?? .none) { RoomField(title:aiText(p?.auth == .aws ? "Access key ID" : "User name"),text:$next.user); PlateLine() }
                    RoomField(title:aiText(p?.auth == .basic ? "Password" : "API key"),text:$next.key,secret:true)
                }
                RoomButton(title:aiText("Keep this key")) { edit { $0.append(next) }; next = AISecret(); adding = false; TouchFeedback.shared.play(.success) }.disabled(next.key.isEmpty).opacity(next.key.isEmpty ? 0.45 : 1)
            }
        }
        .onAppear(perform:read)
        .confirmationDialog(aiText("Delete this key?"),isPresented:Binding(get:{ trash != nil },set:{ if !$0 { trash = nil } }),titleVisibility:.visible) {
            Button(aiText("Delete key"),role:.destructive) { if let trash { edit { $0.removeAll { $0.id == trash.id } } }; trash = nil }
        } message:{ Text(aiText("It is removed from this device only. The provider still knows it until you revoke it there.")) }
    }
    private func ending(_ key:AISecret) -> String { key.key.count > 12 ? "••••" + key.key.suffix(4) : "••••" }
    private func read() { keys = (try? AIHub.shared.engine().registry.keys.vault.accounts(id)) ?? [] }
    private func edit(_ body:@escaping (inout [AISecret])->Void) { store.act { try AIHub.shared.engine().registry.keys.vault.update(id,body); read() } }
    private func sign(_ config:AIOAuth) {
        guard let p = store.state.provider(id), !signing else { return }
        signing = true
        store.act {
            defer { signing = false }
            let flow = AIOAuthFlow(config), start = try flow.begin(), line = AILine(provider:p,secret:AISecret(),transport:AIHub.transport)
            let back = try await SignInSheet().run(start.url,scheme:URL(string:config.redirect)?.scheme ?? "")
            let secret = try await flow.exchange(back,start,line)
            try AIHub.shared.engine().registry.keys.vault.update(id) { $0.append(secret) }
            read(); TouchFeedback.shared.play(.success)
        }
    }
}
@MainActor final class SignInSheet:NSObject,ASWebAuthenticationPresentationContextProviding {
    private var session:ASWebAuthenticationSession?
    func run(_ url:URL,scheme:String) async throws -> URL {
        try await withCheckedThrowingContinuation { done in
            let one = ASWebAuthenticationSession(url:url,callback:.customScheme(scheme)) { back,error in
                if let back { done.resume(returning:back) } else { done.resume(throwing:(error as? ASWebAuthenticationSessionError)?.code == .canceledLogin ? CancellationError() : error ?? CancellationError()) }
            }
            one.presentationContextProvider = self; one.prefersEphemeralWebBrowserSession = true; session = one; one.start()
        }
    }
    nonisolated func presentationAnchor(for session:ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated { let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }; return scenes.compactMap(\.keyWindow).first ?? UIWindow(windowScene:scenes[0]) }
    }
}

/// What may leave for this one service.
struct AccessPage:View {
    let id:UUID
    private var store:ProviderStore { .shared }
    var body:some View {
        RoomPage(aiText("What it may be given")) {
            if let p = store.state.provider(id) {
                Text(p.reach == .internet ? aiText("Everything here goes straight from this device to %@. Veloxity is not in between.",p.name) : aiText("%@ runs near you. The same rules hold for it.",p.name)).font(.face(.callout)).foregroundStyle(SheetKit.soft).padding(.horizontal,16)
                Plate {
                    ForEach(AIDatum.allCases,id:\.self) { kind in
                        if kind != AIDatum.allCases.first { PlateLine(inset:54) }
                        PlateRow(icon:kind.icon,title:kind.title) {
                            Choice(kind.title,selection:Binding(get:{ p.grants.answer(kind) },set:{ now in change { $0.answers[kind] = now } })) {
                                Text(aiText("Yes")).tag(AIGrants.Answer.allow); Text(aiText("Ask me")).tag(AIGrants.Answer.ask); Text(aiText("Never")).tag(AIGrants.Answer.never)
                            }
                        }
                    }
                }
                Plate(note:aiText("Card numbers, keys, e-mail addresses and phone numbers are swapped for marks before sending, and put back in the answer. Not everything can be recognized.")) {
                    PlateRow(title:aiText("Cover sensitive details")) { Toggle("",isOn:Binding(get:{ p.grants.masks },set:{ on in change { $0.masks = on } })).labelsHidden().accessibilityLabel(aiText("Cover sensitive details")) }
                    PlateLine()
                    PlateRow(title:aiText("Show me before sending"),detail:aiText("Every single time")) { Toggle("",isOn:Binding(get:{ p.grants.previews },set:{ on in change { $0.previews = on } })).labelsHidden().accessibilityLabel(aiText("Show me before sending")) }
                }
            }
        }
    }
    private func change(_ body:@escaping (inout AIGrants)->Void) { store.act { guard var p = store.state.provider(id) else { return }; body(&p.grants); try await AIHub.shared.keep(p) } }
}

/// Goes the way a question goes, step by step, and says where it stops.
struct TestPage:View {
    let id:UUID
    @State private var steps:[AIFinding] = []
    @State private var running = false
    @State private var model:AIModelID?
    @State private var speaks = false
    private var store:ProviderStore { .shared }
    var body:some View {
        let models = store.state.models(id)
        RoomPage(aiText("Test the connection")) {
            if !models.isEmpty {
                Plate(note:aiText("Uses a few tokens of your account.")) {
                    PlateRow(title:aiText("Ask a model to answer too")) { Toggle("",isOn:$speaks).labelsHidden().accessibilityLabel(aiText("Ask a model to answer too")) }
                    if speaks { PlateLine(); PlateRow(title:aiText("Model")) { Choice(aiText("Model"),selection:$model) { ForEach(models.prefix(80)) { Text($0.title ?? $0.name).tag(AIModelID?.some($0.id)) } } } }
                }
            }
            RoomButton(title:steps.isEmpty ? aiText("Start the test") : aiText("Test again"),busy:running,action:run)
            if !steps.isEmpty {
                Plate { TestSteps(steps:steps) }.transition(.opacity)
            }
        }
        .onAppear { model = store.state.routing.choices[.chat]?.first.flatMap { $0.id.provider == id ? $0.id : nil } ?? models.first?.id }
    }
    private func run() {
        guard let p = store.state.provider(id) else { return }
        running = true
        store.act {
            defer { running = false }
            let secret = try? await AIHub.shared.engine().registry.keys.next(p)
            let done = try await AIDiagnosis(line:AILine(provider:p,secret:secret ?? AISecret(),transport:AIHub.transport)).run(model:speaks ? model?.name : nil)
            withAnimation(.snappy(duration:0.3)) { steps = done }
            TouchFeedback.shared.play(done.contains { $0.result == .failure } ? .warning : .success)
        }
    }
}

/// What a test found, one line for every step.
struct TestSteps:View {
    let steps:[AIFinding]
    var body:some View {
        ForEach(Array(steps.enumerated()),id:\.offset) { at,one in
            if at > 0 { PlateLine(inset:54) }
            HStack(alignment:.top,spacing:14) {
                Mark(name:icon(one),size:20).foregroundStyle(one.result == .failure ? .red : one.result == .success ? SheetKit.tint : SheetKit.soft).frame(width:24)
                VStack(alignment:.leading,spacing:3) { Text(title(one.step)).font(.face(.body)); let more = words(one); if !more.isEmpty { Text(more).font(.face(.footnote)).foregroundStyle(SheetKit.soft) } }.frame(maxWidth:.infinity,alignment:.leading)
                if one.seconds > 0.0005, one.result != .skipped { Text(Duration.seconds(one.seconds).formatted(.units(allowed:[.seconds,.milliseconds],width:.narrow,maximumUnitCount:1).locale(AppLocalePreferences.shared.formattingLocale))).font(.face(.footnote)).monospacedDigit().foregroundStyle(SheetKit.soft) }
            }.padding(.horizontal,16).padding(.vertical,12)
        }
    }
    private func icon(_ one:AIFinding) -> String { switch one.result { case .success: "checkmark"; case .failure: "xmark"; case .skipped: "minus"; case .inconclusive: "questionmark.circle" } }
    private func title(_ step:String) -> String {
        switch step { case "address": aiText("Address"); case "dns": aiText("Name found"); case "tcp": aiText("Server reached"); case "tls": aiText("Secure connection"); case "time": aiText("Clock"); case "auth": aiText("Key accepted"); case "list": aiText("List of models"); case "firstToken": aiText("First word"); case "answer": aiText("Whole answer"); default: step }
    }
    private func words(_ one:AIFinding) -> String {
        if let kind = AIFault.Kind(rawValue:one.code) { return AIFault(kind,"").errorDescription ?? "" }
        switch one.code {
        case "clockSkew": return aiText("This device’s clock is wrong. Many providers refuse requests then.")
        case "empty": return aiText("The list is empty.")
        case "plain": return aiText("Not encrypted. That is fine only at home.")
        case "optIn","noCheck","none": return aiText("Not tested")
        case "dns": return aiText("The name of the server is not known.")
        case "tcp": return aiText("Nobody answers at this address. Is the server running?")
        case "tls": return aiText("The certificate is not trusted.")
        default: return ""
        }
    }
}
