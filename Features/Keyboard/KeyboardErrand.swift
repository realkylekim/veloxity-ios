import CoreLocation
import SwiftUI
import UIKit

/// What the app tells the keyboard about itself. Written only once someone uses the keyboard.
@MainActor enum KeyboardDeck {
    /// iOS keeps the list of keyboards a person turned on where every app can read it.
    static var added:Bool {
        let id = (Bundle.main.bundleIdentifier ?? "") + ".Keyboard"
        return (UserDefaults.standard.object(forKey:"AppleKeyboards") as? [String])?.contains { $0 == id || $0.hasPrefix(id + "@") } ?? false
    }
    static func refresh(_ team:[StudioDot]? = nil) {
        guard added || team != nil || KeyboardShare.reported != nil else { return }
        publish(team)
        if !KeyboardShare.settings().shares.isEmpty { Task { await shareDay() } }
    }
    static func publish(_ team:[StudioDot]? = nil) {
        var engines:[String] = []
        if LocalModel.selected != nil { engines.append("local") }
        // With a provider of their own the app calls no service of ours, so that rule says nothing about this one.
        if CustomProvider.active, !NearbyModel.on { engines.append("provider") }
        if KeyboardShare.engines != engines { KeyboardShare.engines = engines }
        let profile = BotProfile.current
        let own = KeyboardShare.Dot(id:"dot",name:profile.name,instruction:voice(profile.name,profile.personality?.tone.rawValue,nil))
        // Memories and knowledge stay in the app. The keyboard gets a name, a manner and a purpose.
        let others = team.map { $0.map { KeyboardShare.Dot(id:$0.id,name:$0.name,instruction:voice($0.name,$0.personality,$0.goal)) } } ?? KeyboardShare.dots.filter { $0.id != "dot" }
        let all = [own] + others
        if KeyboardShare.dots != all { KeyboardShare.dots = all }
    }
    private static func voice(_ name:String,_ manner:String?,_ goal:String?) -> String {
        ["You are \(name), the user's assistant.",manner.map { "Your manner is \($0.prefix(160))." },goal.map { "Your purpose: \($0.prefix(400))" }].compactMap { $0 }.joined(separator:" ")
    }

    // MARK: The person's days

    /// What someone may let the keyboard know. Each needs its own switch there and the same source to be open in the app.
    static let shares:[(id:String,source:PersonalSource)] = [("calendar",.calendar),("weather",.weather),("likes",.memory)]
    private static var watching = false
    /// Writes a small summary for the keyboard: hours that are taken without their names, a forecast and stated preferences.
    /// Closing a source in the app removes it here at once.
    static func shareDay(_ settings:KeyboardSettings = KeyboardShare.settings()) async {
        if !watching {
            watching = true
            NotificationCenter.default.addObserver(forName:PersonalIntelligence.changed,object:nil,queue:.main) { _ in Task { @MainActor in await shareDay() } }
        }
        let personal = PersonalSettings.load()
        let open = Set(shares.filter { settings.shares.contains($0.id) && personal.mode($0.source) != .disabled }.map(\.id))
        guard !open.isEmpty else { KeyboardDay.save(nil); return }
        var day = KeyboardDay()
        let now = Date(), end = now.addingTimeInterval(14 * 86400)
        if open.contains("calendar"), let events = try? CalendarSource.shared.events(from:now.addingTimeInterval(-86400),to:end) {
            day.calendar = true
            day.busy = CalendarSource.busy(events).map { .init(from:$0.start,to:$0.end) }
        }
        if open.contains("weather"), personal.mode(.location) != .disabled, let here = try? await PlaceSource.Locator.shared.here(), let hours = try? await WeatherSource.hours(here,from:now,to:now.addingTimeInterval(7 * 86400)) {
            day.weather = WeatherSource.report(hours).components(separatedBy:"\n")
            day.place = (try? await CLGeocoder().reverseGeocodeLocation(here).first?.locality) ?? ""
        }
        if open.contains("likes") {
            day.likes = await PersonalGraph.shared.all([.preference],sources:[.memory]).filter { $0.standing != .guess }.sorted { $0.changed > $1.changed }.prefix(24).map { [$0.title,$0.detail].filter { !$0.isEmpty }.joined(separator:": ") }
        }
        // A source may have been closed while the forecast was on its way.
        guard KeyboardShare.settings().shares == settings.shares else { await shareDay(); return }
        KeyboardDay.save(day)
    }

    // MARK: Engines

    /// The same engines as the rest of the app, in the order the keyboard settings allow. The tools come from the session
    /// around this call, so every engine works with them in the same way.
    static func write(_ task:WritingTask,_ settings:KeyboardSettings,images:[Data] = [],update:@escaping AppleModel.Update) async throws -> String {
        let session = AgentRuntime.session
        func local() async throws -> String {
            guard let model = LocalModel.selected else { throw LocalFailure(KeyWords.say("Install a model in Veloxity first.")) }
            guard session != nil else {
                return try await LocalEngine.shared.generate(url:model.url,instruction:task.instruction,history:[],prompt:task.prompt,limit:768,thinking:false,greedy:task.kind != .help && task.attempt == 0,mode:task.mode,update:update).0
            }
            return try await HybridRuntime.local(instruction:task.instruction,history:[],prompt:task.prompt,images:model.vision == nil ? [] : images,mode:"keyboard",effort:"fast",deviceOnly:true,update:update)
        }
        func apple() async throws -> String {
            await session?.reads(.device)
            return try await AppleModel.generate(instruction:task.instruction,history:[],prompt:task.prompt,images:AppleModel.supportsImages ? images : [],mode:task.mode,update:update)
        }
        func provider() async throws -> String {
            let input = CustomProvider.Prompt(instruction:task.instruction,text:task.prompt,mode:"chat",effort:"fast")
            // Pictures stay here. The provider gets the words that were read from them.
            return try await HybridRuntime.acting(as:task.dot.isEmpty || task.dot == "dot" ? PersonalSettings.main : task.dot,in:nil) {
                if let session { return try await CustomProvider.routed { try await $0.converse(input,session,update:update) } }
                return try await CustomProvider.routed { try await $0.complete(input,update:update) }
            }
        }
        switch settings.model {
        case .provider:
            guard settings.cloudAllowed, CustomProvider.active else { throw LocalFailure(KeyWords.say("Connect a provider and allow cloud writing in Veloxity first.")) }
            return try await provider()
        case .apple: return try await apple()
        case .local: return try await local()
        case .automatic:
            if AppleModel.available { return try await apple() }
            if LocalModel.selected == nil, settings.cloudAllowed, CustomProvider.active { return try await provider() }
            return try await local()
        }
    }
}

/// Work the keyboard could not do itself. It runs while this page is open and stops when it closes.
@MainActor @Observable final class KeyboardErrand {
    enum Step:Equatable { case listening, working, done, failed(String) }
    private(set) var trip:Handoff
    private(set) var step:Step
    private(set) var text = ""
    private(set) var answer = KeyboardAnswer()
    /// What is being looked at right now.
    private(set) var doing:String?
    private(set) var level:CGFloat = 0
    /// The words were kept as they were heard, because no model was there to tidy them.
    private(set) var raw = false
    @ObservationIgnored private var draft:VoiceDraft?
    @ObservationIgnored private var work:Task<Void,Never>?
    @ObservationIgnored private var heard = ""
    @ObservationIgnored private let folder:URL?
    @ObservationIgnored private let settings:KeyboardSettings
    typealias Engine = @MainActor (WritingTask,KeyboardSettings,[Data],@escaping AppleModel.Update) async throws -> String
    @ObservationIgnored private let engine:Engine

    init(_ trip:Handoff,settings:KeyboardSettings = KeyboardShare.settings(),folder:URL? = nil,engine:@escaping Engine = { try await KeyboardDeck.write($0,$1,images:$2,update:$3) }) {
        self.trip = trip; self.settings = settings; self.folder = folder; self.engine = engine
        if case .dictate = trip.work { step = .listening } else { step = .working }
    }
    var task:WritingTask? { if case .write(let task) = trip.work { task } else { nil } }

    func begin() {
        switch trip.work {
        case .write(let task): run(task,fallback:nil)
        case .dictate(let language): listen(language)
        case .settings: step = .done
        }
    }
    private func listen(_ language:String) {
        draft?.stop()
        heard = ""; text = ""; raw = false; step = .listening
        let draft = VoiceDraft()
        self.draft = draft
        draft.dictation = Locale(identifier:language)
        draft.onText = { [weak self] words in guard let self, step == .listening else { return }; heard = words; text = words }
        draft.onLevel = { [weak self] value in self?.level = value }
        draft.onError = { [weak self] message in
            guard let self, step == .listening else { return }
            heard.isEmpty ? fail(message) : finish()
        }
        Task { await draft.start() }
    }
    /// Stop listening, then turn the transcript into clean text on the device.
    func finish() {
        guard step == .listening else { return }
        draft?.stop(); draft = nil; level = 0
        let words = heard.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !words.isEmpty else { fail(KeyWords.say("Nothing was heard. Try again.")); return }
        guard case .dictate(let language) = trip.work else { return }
        var task = WritingTask(kind:.tidy,text:words)
        task.language = language
        run(task,fallback:words)
    }
    private func run(_ first:WritingTask,fallback:String?) {
        work?.cancel()
        step = .working
        doing = nil
        if fallback == nil { text = "" }
        work = Task { [weak self,engine,settings] in
            var task = first
            do {
                if task.kind == .help {
                    var images:[Data] = []
                    if task.context.picture, let picture = self?.picture ?? ChatReader.take() {
                        self?.picture = picture
                        self?.doing = KeyWords.say("Reading the picture")
                        task.context.shared = await ChatReader.read(picture)
                        images = [picture]
                    }
                    let warden = KeyboardWarden(incognito:settings.incognito,ask:{ preview in await AgentStage.shared.ask(.change(preview)) != .no },show:{ [weak self] words in await MainActor.run { self?.doing = words } })
                    let ready = task, pictures = images
                    let found = try await KeyboardAgent.run(ready,warden:warden,shared:true,engine:{ task,update in try await engine(task,settings,pictures,update) }) { partial in
                        await MainActor.run { self?.text = ready.clean(partial).joined(separator:"\n") }
                    }
                    guard let self, !Task.isCancelled else { return }
                    guard !found.drafts.isEmpty else { throw LocalFailure(KeyWords.say("Nothing came back. Try again.")) }
                    leave(found,.answered(found),work:.write(ready))
                    return
                }
                let small = task
                let written = try await engine(small,settings,[]) { partial in
                    await MainActor.run { self?.text = small.clean(partial).joined(separator:"\n") }
                }
                guard let self, !Task.isCancelled else { return }
                let found = small.clean(written)
                guard !found.isEmpty else { throw LocalFailure(KeyWords.say("Nothing came back. Try again.")) }
                leave(KeyboardAnswer(drafts:found),.done(found))
            } catch {
                guard let self, !Task.isCancelled else { return }
                doing = nil
                if let fallback { raw = true; leave(KeyboardAnswer(drafts:[fallback]),.done([fallback])) } else { fail(error.localizedDescription) }
            }
        }
    }
    @ObservationIgnored private var picture:Data?
    private func leave(_ found:KeyboardAnswer,_ state:Handoff.State,work:Handoff.Work? = nil) {
        answer = found
        doing = nil
        text = found.drafts.joined(separator:"\n\n")
        // The keyboard has ten minutes from now, not from when it left.
        var next = Handoff(work ?? trip.work,id:trip.id)
        next.state = state
        trip = next
        next.save(in:folder)
        step = .done
    }
    private func fail(_ message:String) {
        draft?.stop(); draft = nil; level = 0
        step = .failed(message)
    }
    func again() { begin() }
    func close() {
        work?.cancel(); draft?.stop(); draft = nil
        // Nothing useful was left, so nothing stays behind.
        if step != .done { Handoff.clear(in:folder) }
        picture = nil
        ChatReader.drop()
    }
}

struct KeyboardErrandPage:View {
    @State private var errand:KeyboardErrand
    let close:()->Void
    @Environment(\.accessibilityReduceMotion) private var still
    init(_ errand:KeyboardErrand,close:@escaping ()->Void) { _errand = State(initialValue:errand); self.close = close }

    private var title:String {
        switch errand.step {
        case .listening: KeyWords.say("Listening")
        case .working: errand.task == nil ? KeyWords.say("Tidying your words") : KeyWords.say("Writing…")
        case .done: KeyWords.say("Ready in your keyboard")
        case .failed: KeyWords.say("That didn’t work")
        }
    }
    var body:some View {
        VStack(spacing:0) {
            HStack {
                Spacer()
                Button { errand.close(); close() } label:{ Image(uiImage:KeyGlyph.close.image(22)).frame(width:44,height:44).contentShape(.circle) }
                    .foregroundStyle(Color(uiColor:TideTheme.ink.color)).accessibilityLabel(KeyWords.say("Close")).accessibilityIdentifier("errand.close")
            }
            .padding(.horizontal,12).padding(.top,8)
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    Text(title).font(Font(TideTheme.serif(32,.regular,.largeTitle))).foregroundStyle(Color(uiColor:TideTheme.ink.color))
                        .accessibilityAddTraits(.isHeader).contentTransition(.opacity)
                    if errand.step == .listening { Loudness(level:errand.level,still:still) }
                    if let doing = errand.doing, errand.text.isEmpty { Text(doing).foregroundStyle(Color(uiColor:TideTheme.secondary.color)).contentTransition(.opacity).accessibilityIdentifier("errand.doing") }
                    if errand.step == .done, !errand.answer.note.isEmpty { Text(errand.answer.note).foregroundStyle(Color(uiColor:TideTheme.reply.color)) }
                    if case .failed(let why) = errand.step {
                        Text(why).foregroundStyle(Color(uiColor:TideTheme.reply.color))
                    } else {
                        Text(errand.text.isEmpty ? (errand.step == .listening ? KeyWords.say("Speak now. Your voice stays on this device.") : "") : errand.text)
                            .font(.face(.title3)).foregroundStyle(Color(uiColor:errand.text.isEmpty ? TideTheme.secondary.color : TideTheme.ink.color))
                            .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).accessibilityIdentifier("errand.text")
                    }
                    if errand.step == .done {
                        Text(KeyWords.say(errand.raw ? "No model was available, so these are the words as they were heard. Go back to your app to use them." : "Go back to your app. The text is waiting in the keyboard for ten minutes."))
                            .foregroundStyle(Color(uiColor:TideTheme.secondary.color)).font(.face(.callout))
                    }
                }
                .padding(.horizontal,24).padding(.top,12).frame(maxWidth:620,alignment:.leading).frame(maxWidth:.infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            action.padding(.horizontal,24).padding(.bottom,20).frame(maxWidth:620)
        }
        .background(Color(uiColor:TideTheme.paper.color).ignoresSafeArea())
        .animation(still ? nil : .spring(duration:0.38,bounce:0.1),value:errand.step)
        .task { errand.begin() }
        .onDisappear { errand.close() }
        .interactiveDismissDisabled(errand.step == .working)
    }
    @ViewBuilder private var action:some View {
        switch errand.step {
        case .listening: wide(KeyWords.say("Done speaking")) { errand.finish() }
        case .working: ProgressView().frame(height:50)
        case .done: wide(KeyWords.say("Copy")) { UIPasteboard.general.string = errand.answer.drafts.first ?? errand.text; TouchFeedback.shared.play(.confirm) }
        case .failed: wide(KeyWords.say("Try again")) { errand.again() }
        }
    }
    private func wide(_ title:String,_ act:@escaping ()->Void) -> some View {
        Button(action:act) { Text(title).font(.face(.body,weight:.semibold)).frame(maxWidth:.infinity).frame(height:52) }
            .foregroundStyle(Color(uiColor:TideTheme.paper.color)).background(Color(uiColor:TideTheme.ink.color),in:.capsule)
            .accessibilityIdentifier("errand.action")
    }
}

/// Bars that follow the real loudness of the microphone.
private struct Loudness:View {
    let level:CGFloat, still:Bool
    var body:some View {
        HStack(spacing:4) {
            ForEach(0..<24,id:\.self) { index in
                let shape = 0.35 + 0.65 * abs(sin(Double(index) * 1.7))
                Capsule().fill(Color(uiColor:TideTheme.controlAccent.color)).frame(width:4,height:6 + 38 * level * shape)
            }
        }
        .frame(height:46).animation(still ? nil : .linear(duration:0.09),value:level).accessibilityHidden(true)
    }
}

extension UIWindow {
    /// Shows the errand over whatever is open. True when the link was one.
    func showErrand(_ url:URL) -> Bool {
        guard let id = Handoff.id(url) else { return false }
        guard let trip = Handoff.current(), trip.id == id else { return true }
        var top = rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        guard let top else { return true }
        let show = { [weak top] in
            let page = UIHostingController(rootView:KeyboardErrandPage(KeyboardErrand(trip)) { }.typed())
            page.rootView = KeyboardErrandPage(KeyboardErrand(trip)) { [weak page] in page?.dismiss(animated:true) }.typed()
            top?.present(page,animated:true)
        }
        show()
        return true
    }
}
