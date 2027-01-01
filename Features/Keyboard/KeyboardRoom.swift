import SwiftUI
import UIKit

private func say(_ key:String) -> String { KeyWords.say(key) }

/// Every choice about the keyboard, saved as it is made.
@MainActor @Observable final class KeyboardDraft {
    var settings:KeyboardSettings { didSet { if settings != oldValue { KeyboardShare.save(settings) } } }
    var words:[(String,Int)] = []
    @ObservationIgnored let habits = Habits(Habits.location(shared:true))
    init() { settings = KeyboardShare.settings(); load() }
    func load() {
        habits.reload()
        words = habits.snapshot.words.map { ($0.key,$0.value.count) }.sorted { ($1.1,$0.0) < ($0.1,$1.0) }
    }
    func forget(_ word:String) { habits.forget(word); load() }
    func clearLearning() {
        settings.cleared += 1
        habits.clear(settings.cleared)
        load()
    }
    func clearCache() { Handoff.clear(); ClipStore.clear(); ChatReader.drop() }
    func clearAll() {
        clearLearning(); clearCache()
        settings.phrases = []
        settings.shares = []
        KeyboardPeople.save([],shared:true)
        KeyboardDay.save(nil)
        GifShelf.clear()
    }
    func uses(_ feature:KeyboardSettings.Feature) -> Binding<Bool> {
        Binding { self.settings.features.contains(feature) } set:{ if $0 { self.settings.features.insert(feature) } else { self.settings.features.remove(feature) } }
    }
}

enum KeyboardPlace:String,CaseIterable,Hashable {
    case languages, prediction, dictionary, keys, dot, knowledge, gifs, privacy, setup
    static let typing:[Self] = [.languages,.prediction,.dictionary,.keys]
    static let assistant:[Self] = [.dot,.knowledge]
    static let rest:[Self] = [.gifs,.privacy,.setup]
    var title:String {
        switch self {
        case .languages: say("Languages and input methods")
        case .prediction: say("Suggestions and corrections")
        case .dictionary: say("Phrases and learned words")
        case .keys: say("Keys, sound and look")
        case .dot: say("Dot and its model")
        case .knowledge: say("What Dot may know")
        case .gifs: say("GIFs")
        case .privacy: say("Privacy and stored data")
        case .setup: say("Set up the keyboard")
        }
    }
    var symbol:String {
        switch self {
        case .languages: "globe"
        case .prediction: "textformat.abc"
        case .dictionary: "character.book.closed"
        case .keys: "keyboard"
        case .dot: "person.crop.circle"
        case .knowledge: "person.2"
        case .gifs: "photo.stack"
        case .privacy: "hand.raised"
        case .setup: "checkmark.circle"
        }
    }
}

struct KeyboardRoom:View {
    @State private var draft = KeyboardDraft()
    @State private var added = KeyboardDeck.added
    @State private var typing = false
    @State private var sample = ""
    @State var path:[KeyboardPlace] = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    static func show(_ host:UIViewController,at place:KeyboardPlace? = nil) {
        KeyboardDeck.publish()
        host.present(UIHostingController(rootView:KeyboardRoom(path:place.map { [$0] } ?? []).typed()).asPage(),animated:true)
    }
    private func value(_ place:KeyboardPlace) -> String {
        let s = draft.settings
        switch place {
        case .setup: return added ? say("On") : say("Off")
        case .languages: return s.active.count.formatted()
        case .dot: return (KeyboardShare.dots.first { $0.id == s.dot } ?? KeyboardShare.dots.first)?.name ?? ""
        case .gifs: return s.giphy ? "GIPHY" : ""
        case .privacy: return s.incognito ? say("Incognito") : ""
        default: return ""
        }
    }
    var body:some View {
        NavigationStack(path:$path) {
            ProviderPage {
                if !added { welcome }
                VStack(alignment:.leading,spacing:8) {
                    ProviderHeading(say("Try the keyboard"))
                    KeyboardLab(typing:$typing,text:$sample)
                        .frame(height:112).background(Color(uiColor:TideTheme.floating.color),in:.rect(cornerRadius:18,style:.continuous))
                        .overlay(alignment:.topLeading) {
                            if sample.isEmpty && !typing { Text(say("Tap here to type with it")).foregroundStyle(Color(uiColor:TideTheme.secondary.color)).padding(.horizontal,16).padding(.vertical,14).allowsHitTesting(false) }
                        }
                    KeyNote("These are the same keys as in other apps. Nothing you type here is saved.")
                }
                plate("Typing",KeyboardPlace.typing)
                plate("Dot",KeyboardPlace.assistant)
                plate(nil,KeyboardPlace.rest)
            }
            .navigationTitle(say("Keyboard")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button { dismiss() } label:{ Image(icon:"chevron.backward") }.accessibilityLabel(L10n.string("Back",table:.common)).accessibilityIdentifier("keyboard.close") }
                if typing { ToolbarItem(placement:.confirmationAction) { Button(say("Done")) { typing = false } } }
            }
            .navigationDestination(for:KeyboardPlace.self) { place in
                page(place).navigationTitle(place.title).navigationBarTitleDisplayMode(.inline)
            }
        }
        .onChange(of:phase) { if phase == .active { added = KeyboardDeck.added; KeyboardDeck.publish(); draft.load() } }
        .onChange(of:path) { typing = false }
    }
    private func plate(_ title:String?,_ places:[KeyboardPlace]) -> some View {
        Plate(title:title.map(say)) {
            ForEach(places,id:\.self) { place in
                if place != places.first { PlateLine(inset:54) }
                NavigationLink(value:place) {
                    PlateRow(icon:place.symbol,title:place.title) {
                        HStack(spacing:8) {
                            Text(value(place)).foregroundStyle(SheetKit.soft).lineLimit(1)
                            Mark(name:"chevron.forward",size:15).foregroundStyle(Color(uiColor:TideTheme.tertiary.color))
                        }
                    }
                }
                .buttonStyle(PlatePress()).accessibilityIdentifier("keyboard." + place.rawValue)
            }
        }
    }
    private var welcome:some View {
        VStack(spacing:18) {
            InkState(kind:.keyboard,title:say("Type with Veloxity anywhere"),detail:say("Write, reply and ask your Dot in any app. It works without a network and keeps your typing on this device."))
            KeyButton(say("Turn on the keyboard")) { path = [.setup] }.accessibilityIdentifier("keyboard.start")
        }
    }
    @ViewBuilder private func page(_ place:KeyboardPlace) -> some View {
        switch place {
        case .languages: KeyboardLanguagePage(draft:draft)
        case .prediction: KeyboardPredictionPage(draft:draft)
        case .dictionary: KeyboardDictionaryPage(draft:draft)
        case .keys: KeyboardKeysPage(draft:draft)
        case .dot: KeyboardDotPage(draft:draft)
        case .knowledge: KeyboardKnowledgePage(draft:draft)
        case .gifs: KeyboardGifPage(draft:draft)
        case .privacy: KeyboardPrivacyPage(draft:draft)
        case .setup: KeyboardSetupPage(added:added)
        }
    }
}

// MARK: Pieces

struct KeyNote:View {
    let text:String
    init(_ key:String) { text = say(key) }
    init(verbatim:String) { text = verbatim }
    var body:some View { Text(text).font(.face(.footnote)).foregroundStyle(Color(uiColor:TideTheme.secondary.color)).fixedSize(horizontal:false,vertical:true) }
}
struct KeyButton:View {
    let title:String, act:()->Void
    init(_ title:String,_ act:@escaping ()->Void) { self.title = title; self.act = act }
    var body:some View {
        Button(action:act) { Text(title).font(.face(.body,weight:.semibold)).frame(maxWidth:.infinity).frame(minHeight:52) }
            .foregroundStyle(Color(uiColor:TideTheme.paper.color)).background(Color(uiColor:TideTheme.ink.color),in:.capsule)
    }
}
struct KeySwitch:View {
    let title:String, note:String?
    @Binding var on:Bool
    init(_ title:String,_ note:String? = nil,_ on:Binding<Bool>) { self.title = title; self.note = note; _on = on }
    var body:some View {
        Toggle(isOn:$on) {
            VStack(alignment:.leading,spacing:3) { Text(say(title)); if let note { KeyNote(note) } }.padding(.vertical,7)
        }
        .tint(Color(uiColor:TideTheme.controlAccent.color)).frame(minHeight:52)
    }
}
private struct KeyChoice:View {
    let title:String, note:String, on:Bool, act:()->Void
    init(_ title:String,_ note:String = "",on:Bool,_ act:@escaping ()->Void) { self.title = title; self.note = note; self.on = on; self.act = act }
    var body:some View {
        Button { TouchFeedback.shared.play(.detent); act() } label:{
            HStack(spacing:12) {
                VStack(alignment:.leading,spacing:3) { Text(title); if !note.isEmpty { KeyNote(verbatim:note) } }.padding(.vertical,7)
                Spacer(minLength:8)
                if on { Image(icon:"checkmark").fontWeight(.semibold).foregroundStyle(Color(uiColor:TideTheme.controlAccent.color)) }
            }
            .frame(minHeight:52).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}
/// Choices that belong together, on one plate with a hairline between them.
struct KeyGroup<Content:View>:View {
    var title:String? = nil
    var note:String? = nil
    @ViewBuilder let content:Content
    var body:some View {
        Plate(title:title.map(say),note:note.map(say)) {
            Group(subviews:content) { parts in
                ForEach(parts) { part in
                    if part.id != parts.first?.id { PlateLine() }
                    part.padding(.horizontal,16)
                }
            }
        }
    }
}
/// Sentences that explain, with no plate under them.
struct KeyWordsBlock<Content:View>:View {
    let title:String
    @ViewBuilder let content:Content
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(say(title)).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).accessibilityAddTraits(.isHeader)
            content
        }
        .padding(.horizontal,16)
    }
}

// MARK: Pages

private struct KeyboardSetupPage:View {
    let added:Bool
    @Environment(\.openURL) private var open
    private func step(_ number:Int,_ title:String,_ note:String,done:Bool) -> some View {
        HStack(alignment:.top,spacing:14) {
            (done ? Text(Image(icon:"checkmark")) : Text(number.formatted())).font(.face(.callout,weight:.semibold))
                .frame(width:30,height:30).foregroundStyle(Color(uiColor:done ? TideTheme.paper.color : TideTheme.ink.color))
                .background(Color(uiColor:done ? TideTheme.ink.color : TideTheme.floating.color),in:.circle)
            VStack(alignment:.leading,spacing:4) { Text(say(title)).font(.face(.body,weight:.medium)); KeyNote(note) }.padding(.top,4)
        }
        .accessibilityElement(children:.combine).accessibilityValue(done ? say("Done") : "")
    }
    var body:some View {
        ProviderPage {
            VStack(alignment:.leading,spacing:22) {
                step(1,"Open Settings, then tap Keyboards","The button below opens the Veloxity page in iOS Settings.",done:added)
                step(2,"Turn on Veloxity","iOS may show a warning for every keyboard that is not its own.",done:added)
                step(3,"Hold the globe key in any app and pick Veloxity","It works right away, without Full Access and without a network.",done:KeyboardShare.reported != nil)
            }
            KeyButton(say("Open Settings")) { if let url = URL(string:UIApplication.openSettingsURLString) { open(url) } }.accessibilityIdentifier("keyboard.settings")
            KeyWordsBlock(title:"About Full Access") {
                Group {
                    KeyNote("Full Access is optional. Typing, suggestions, corrections, emoji and Apple Intelligence tools work without it.")
                    KeyNote("With it, the keyboard can pass text to Veloxity for a downloaded model or dictation, paste from the clipboard, give haptic feedback and share learned words with this page.")
                    KeyNote("The keyboard uses the network for one thing: searching GIPHY, and only after you turn that on. Your text leaves this device only if you allow cloud writing and use your own provider in the app.")
                }
            }
            KeyWordsBlock(title:"What iOS does not allow") {
                Group {
                    KeyNote("Keyboards cannot use the microphone. Dictation opens Veloxity, and the words wait in the keyboard when you return.")
                    KeyNote("Password fields, phone number fields and some apps always use the keyboard from Apple.")
                    KeyNote("A keyboard sees only the text near the cursor, not the whole conversation. To answer a message, copy it or a screenshot of it and bring it in with the button in the Ask line.")
                }
            }
        }
    }
}

private struct KeyboardLanguagePage:View {
    @Bindable var draft:KeyboardDraft
    private func toggle(_ mode:KeyboardMode) {
        if let at = draft.settings.modes.firstIndex(of:mode.id) { if draft.settings.modes.count > 1 { draft.settings.modes.remove(at:at) } }
        else { draft.settings.modes.append(mode.id) }
    }
    private func title(_ mode:KeyboardMode) -> String { mode.name + (KeyboardCatalog.layout(mode.language).methods.count > 1 ? "  " + mode.short : "") }
    var body:some View {
        List {
            Section {
                ForEach(draft.settings.active) { mode in Text(title(mode)).frame(minHeight:34) }
                    .onMove { draft.settings.modes.move(fromOffsets:$0,toOffset:$1) }
                    .onDelete { if draft.settings.modes.count > $0.count { draft.settings.modes.remove(atOffsets:$0) } }
            } header:{ Text(say("Your keyboards")) } footer:{ KeyNote("The language key goes through them in this order. Hold it to pick one.") }
            Section { Toggle(say("Switch language automatically"),isOn:$draft.settings.autoSwitch).tint(Color(uiColor:TideTheme.controlAccent.color)) }
                footer:{ KeyNote("Words from your other keyboards are suggested too, and are not corrected into this language.") }
            // Whatever languages the app is localized in. Nothing here is a fixed list.
            ForEach(KeyboardCatalog.languages,id:\.self) { language in
                Section(Locale.current.localizedString(forIdentifier:language) ?? language) {
                    ForEach(KeyboardCatalog.modes(language)) { mode in
                        Button { TouchFeedback.shared.play(.detent); toggle(mode) } label:{
                            HStack {
                                Text(title(mode)); Spacer()
                                if draft.settings.modes.contains(mode.id) { Image(icon:"checkmark").fontWeight(.semibold).foregroundStyle(Color(uiColor:TideTheme.controlAccent.color)) }
                            }.frame(minHeight:34).contentShape(.rect)
                        }
                        .foregroundStyle(Color(uiColor:TideTheme.ink.color)).accessibilityIdentifier("language." + mode.id)
                        .accessibilityAddTraits(draft.settings.modes.contains(mode.id) ? .isSelected : [])
                    }
                }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(Color(uiColor:TideTheme.paper.color).ignoresSafeArea())
        .toolbar { EditButton() }
    }
}

private struct KeyboardKeysPage:View {
    @Bindable var draft:KeyboardDraft
    var body:some View {
        ProviderPage {
            KeyGroup(title:"Keyboard layout") {
                KeySwitch("Number row","Digits stay above the letters. Japanese kana keeps its own layout.",$draft.settings.numberRow)
                KeySwitch("Character preview",nil,$draft.settings.characterPreview)
                KeySwitch("Slide to type","For languages written with Latin letters or Hebrew.",$draft.settings.glide)
            }
            KeyGroup(title:"One-handed keyboard",note:"On iPhone in portrait. The hand button on the keyboard changes it too.") {
                ForEach(KeyboardSettings.Hand.allCases,id:\.self) { hand in
                    KeyChoice(say(["both":"Off","left":"Left hand","right":"Right hand"][hand.rawValue]!),on:draft.settings.hand == hand) { draft.settings.hand = hand }
                }
            }
            KeyGroup(title:"Appearance") {
                ForEach(KeyboardSettings.Look.allCases,id:\.self) { look in
                    KeyChoice(say(["system":"Match the app","light":"Light","dark":"Dark"][look.rawValue]!),on:draft.settings.look == look) { draft.settings.look = look }
                }
            }
            KeyGroup(title:"Feedback",note:"iOS allows keyboard haptics only with Full Access. Sound follows the silent switch.") {
                KeySwitch("Key sounds",nil,$draft.settings.sound)
                KeySwitch("Haptics",nil,$draft.settings.haptics)
                if draft.settings.haptics {
                    Slider(value:$draft.settings.hapticStrength,in:0.2...1) { Text(say("Strength")) } onEditingChanged:{ editing in
                        if !editing { UIImpactFeedbackGenerator(style:.light).impactOccurred(intensity:draft.settings.hapticStrength) }
                    }
                    .tint(Color(uiColor:TideTheme.controlAccent.color)).padding(.vertical,12)
                }
            }
        }
    }
}

/// Notes about people, in the person's own words. They belong to the keyboard and are not part of Dot's memory.
private struct KeyboardKnowledgePage:View {
    @Bindable var draft:KeyboardDraft
    @State private var people = KeyboardPeople.all(shared:true)
    @State private var open:UUID?
    private func save() { KeyboardPeople.save(people.filter { !$0.name.trimmingCharacters(in:.whitespaces).isEmpty },shared:true) }
    var body:some View {
        ProviderPage {
            KeyboardDays(draft:draft)
            VStack(alignment:.leading,spacing:8) {
                Text(say("People you write to")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).accessibilityAddTraits(.isHeader)
                KeyNote("Dot uses these when you write to someone, so a reply fits how close you are. They stay on this device, and only a model you ask can read them.")
            }
            .padding(.horizontal,16)
            ForEach($people) { $person in
                VStack(alignment:.leading,spacing:12) {
                    HStack {
                        TextField(say("Name"),text:$person.name).font(.face(.title3,weight:.semibold)).accessibilityIdentifier("person.name")
                        Button { let id = person.id; withAnimation(.smooth(duration:0.28)) { people.removeAll { $0.id == id } }; save() } label:{ Image(uiImage:KeyGlyph.trash.image(21)).frame(width:44,height:44).contentShape(.rect) }
                            .foregroundStyle(Color(uiColor:TideTheme.secondary.color)).accessibilityLabel(say("Delete"))
                    }
                    TextField(say("How you know each other"),text:$person.relation,axis:.vertical).lineLimit(1...4).accessibilityIdentifier("person.relation")
                    ForEach($person.notes,id:\.at) { $note in
                        HStack(alignment:.firstTextBaseline) {
                            TextField(say("Note"),text:$note.text,axis:.vertical).lineLimit(1...6)
                            Button { let at = note.at; person.notes.removeAll { $0.at == at }; save() } label:{ Image(uiImage:KeyGlyph.close.image(17)).frame(width:36,height:36).contentShape(.rect) }
                                .foregroundStyle(Color(uiColor:TideTheme.secondary.color)).accessibilityLabel(say("Remove note"))
                        }
                    }
                    Button { person.notes.append(.init(text:"")) } label:{ Label { Text(say("Add a note")) } icon:{ Image(uiImage:KeyGlyph.add.image(18)) }.frame(minHeight:36) }
                        .foregroundStyle(Color(uiColor:TideTheme.reply.color))
                }
                .padding(16).background(Color(uiColor:TideTheme.floating.color),in:.rect(cornerRadius:22,style:.continuous))
            }
            KeyButton(say("Add someone")) { withAnimation(.smooth(duration:0.28)) { people.insert(KeyboardPerson(name:""),at:0) } }.accessibilityIdentifier("people.add")
        }
        .buttonStyle(.plain)
        .onChange(of:people) { save() }
        .onDisappear(perform:save)
    }
}

/// What the app may tell the keyboard. The keyboard never gets the app's own access to these.
private struct KeyboardDays:View {
    @Bindable var draft:KeyboardDraft
    private let list:[(String,PersonalSource,String,String)] = [
        ("calendar",.calendar,"When you are busy","Only the hours. Titles, people and places stay in Veloxity."),
        ("weather",.weather,"Weather where you are","The forecast for the week and the name of your city."),
        ("likes",.memory,"What you like","Preferences you stated yourself, for ideas about where to go.")]
    var body:some View {
        let personal = PersonalSettings.load()
        KeyGroup(title:"Your days",note:"For questions like when you are free on Saturday. The keyboard gets a short summary from Veloxity and nothing else.") {
                ForEach(list,id:\.0) { id,source,title,note in
                    let ready = personal.mode(source) != .disabled
                    KeySwitch(title,ready ? note : "Turn this on in Personal Intelligence first.",Binding { ready && draft.settings.shares.contains(id) } set:{ if $0 { draft.settings.shares.insert(id) } else { draft.settings.shares.remove(id) } }).disabled(!ready)
                }
        }
        .onChange(of:draft.settings.shares) { Task { await KeyboardDeck.shareDay(draft.settings) } }
    }
}

private struct KeyboardDotPage:View {
    @Bindable var draft:KeyboardDraft
    @State private var asks = false
    static func name(_ model:KeyboardSettings.Model) -> String {
        switch model { case .automatic: say("Automatic"); case .apple: "Apple Intelligence"; case .local: say("Downloaded model"); case .provider: say("My provider") }
    }
    private func note(_ model:KeyboardSettings.Model) -> String {
        switch model {
        case .automatic: say("Apple Intelligence when it is ready, then your downloaded model.")
        case .apple: AppleModel.available ? say("Ready. It answers inside the keyboard.") : say("Not available on this device right now.")
        case .local: LocalModel.selected.map { KeyWords.say("%@. Opens Veloxity to write, because a keyboard has too little memory for it.",$0.name) } ?? say("No model is installed yet. Get one in Local Model Hub.")
        case .provider: CustomProvider.active ? KeyWords.say("%@. Opens Veloxity to write.",CustomProvider.label ?? "") : say("Connect a provider in Intelligence first.")
        }
    }
    private func feature(_ feature:KeyboardSettings.Feature,_ title:String,_ note:String) -> some View { KeySwitch(title,note,draft.uses(feature)) }
    var body:some View {
        let dots = KeyboardShare.dots
        ProviderPage {
            KeyGroup(title:"What it helps with",note:"You always see a result first. Your text changes only when you tap Insert or Replace, and you can undo it. Nothing is ever sent for you.") {
                feature(.ask,"Ask Dot","Tap the Dot button and say what you need. Dot reads what is in the field and works out the rest.")
                feature(.proofread,"Proofread","Finds spelling, grammar and punctuation mistakes.")
                feature(.voice,"Dictation","Opens Veloxity to listen, then brings the words back.")
            }
            KeyWordsBlock(title:"Without typing a request") {
                KeyNote("Select text in any app and a row of tools appears above the keys, such as fix, rewrite, shorten and translate.")
                KeyNote("Copy a message or a screenshot of a chat, then bring it in with the button in the Ask line. Words in a picture are read on this device.")
                if dots.count > 1 { KeyNote("Hold the Dot button to choose another Dot.") }
            }
            if dots.count > 1 {
                KeyGroup(title:"Default Dot",note:"The keyboard receives a name, a manner and a purpose. Memories and files stay in Veloxity.") {
                    ForEach(dots) { dot in
                        KeyChoice(dot.name,on:dot.id == (dots.contains { $0.id == draft.settings.dot } ? draft.settings.dot : dots.first?.id)) { draft.settings.dot = dot.id }
                    }
                }
            }
            KeyGroup(title:"Intelligence model",note:"Suggestions while you type never use a cloud model. Typing keeps working when no model is available.") {
                ForEach(KeyboardSettings.Model.allCases,id:\.self) { model in
                    KeyChoice(Self.name(model),note(model),on:draft.settings.model == model) { draft.settings.model = model }.accessibilityIdentifier("model." + model.rawValue)
                }
            }
            KeyGroup(title:"Cloud") {
                KeySwitch("Allow cloud writing","Off by default. When on, text you send to a writing tool may go to your own provider.",Binding { draft.settings.cloudAllowed } set:{ if $0 { asks = true } else { draft.settings.cloudAllowed = false } })
            }
        }
        .alert(say("Allow cloud writing?"),isPresented:$asks) {
            Button(say("Cancel"),role:.cancel) {}
            Button(say("Allow")) { draft.settings.cloudAllowed = true }
        } message:{ Text(say("The text you choose for a writing tool will be sent to the provider you connected. Nothing is sent while you just type.")) }
    }
}

private struct KeyboardPredictionPage:View {
    @Bindable var draft:KeyboardDraft
    var body:some View {
        ProviderPage {
            KeyGroup(title:"Suggestions") {
                KeySwitch("Suggestions","Words, phrases and emoji above the keys.",$draft.settings.predictions)
                if draft.settings.predictions {
                    KeySwitch("Smart prediction","Suggests the next phrase after a pause.",draft.uses(.prediction))
                    KeySwitch("Emoji suggestions","Matches emoji to your words.",draft.uses(.emoji))
                    KeySwitch("Internet slang","Everyday words and abbreviations people use online, in each of your languages.",$draft.settings.slang)
                }
            }
            KeyGroup(title:"Corrections") {
                KeySwitch("Autocorrection","Fixes a word when you press space. Delete right after to get your word back.",$draft.settings.autocorrect)
                KeySwitch("Auto-capitalization",nil,$draft.settings.autocapitalize)
                KeySwitch("Smart punctuation","Curly quotes and dashes that fit the language.",$draft.settings.smartPunctuation)
                KeySwitch("Double space for a full stop",nil,$draft.settings.doubleSpacePeriod)
            }
        }
    }
}

private struct KeyboardDictionaryPage:View {
    @Bindable var draft:KeyboardDraft
    @State private var shortcut = ""
    @State private var text = ""
    private var ready:Bool { !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    var body:some View {
        List {
            Section {
                TextField(say("Phrase"),text:$text,axis:.vertical).lineLimit(1...4).accessibilityIdentifier("phrase.text")
                TextField(say("Shortcut, if you want one"),text:$shortcut).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("phrase.shortcut")
                Button(say("Add phrase")) {
                    draft.settings.phrases.append(.init(shortcut:shortcut.trimmingCharacters(in:.whitespaces),text:text.trimmingCharacters(in:.whitespacesAndNewlines)))
                    shortcut = ""; text = ""
                }.disabled(!ready).accessibilityIdentifier("phrase.add")
            } header:{ Text(say("New phrase")) } footer:{ KeyNote("Type the shortcut and pick the phrase from the suggestions. Phrases also have their own page beside the clipboard.") }
            if !draft.settings.phrases.isEmpty {
                Section(say("Phrases")) {
                    ForEach(draft.settings.phrases) { phrase in
                        VStack(alignment:.leading,spacing:2) { Text(phrase.text).lineLimit(3); if !phrase.shortcut.isEmpty { KeyNote(verbatim:phrase.shortcut) } }
                    }
                    .onDelete { draft.settings.phrases.remove(atOffsets:$0) }
                    .onMove { draft.settings.phrases.move(fromOffsets:$0,toOffset:$1) }
                }
            }
            Section {
                ForEach(draft.words.prefix(300),id:\.0) { word,count in
                    HStack { Text(word); Spacer(); Text(count.formatted()).foregroundStyle(Color(uiColor:TideTheme.secondary.color)).monospacedDigit() }
                }
                .onDelete { offsets in let gone = offsets.map { draft.words[$0].0 }; gone.forEach(draft.forget) }
            } header:{ Text(say("Learned words")) } footer:{
                KeyNote(draft.words.isEmpty ? (draft.settings.learns ? "Words appear here after you use the keyboard with Full Access. Without it, they stay inside the keyboard." : "Learning is off. Turn it on under Privacy and stored data.") : "Swipe a word to make the keyboard forget it.")
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(Color(uiColor:TideTheme.paper.color).ignoresSafeArea())
        .toolbar { EditButton() }
        .onAppear { draft.load() }
    }
}

private struct KeyboardPrivacyPage:View {
    @Bindable var draft:KeyboardDraft
    var body:some View {
        ProviderPage {
            KeyGroup {
                KeySwitch("Incognito","Stops learning, history and saved clipboard at once. What was learned before is not used.",$draft.settings.incognito)
            }
            KeyGroup(title:"Learning") {
                KeySwitch("Learn my words","Remembers words, pairs of words and emoji you use, to put them first. Off by default.",$draft.settings.learns)
                KeySwitch("Learn how I write","Keeps counts such as sentence length and emoji use, never sentences. Rewrites can then sound more like you.",$draft.settings.learnsStyle)
                KeySwitch("Keep copied text for an hour","Only text you paste through the keyboard. Needs Full Access.",$draft.settings.clipboard)
            }
            .disabled(draft.settings.incognito).opacity(draft.settings.incognito ? 0.45 : 1)
            KeyWordsBlock(title:"Never kept") {
                KeyNote("Passwords, codes, card numbers, email addresses, links and anything typed in a private field are never learned, whatever you choose here.")
                KeyNote("Learned words are one file on this device. It is left out of backups and is never uploaded.")
            }
            KeyboardStorage(draft:draft)
            KeyboardReset(draft:draft)
        }
    }
}

private struct KeyboardStorage:View {
    @Bindable var draft:KeyboardDraft
    private struct Pack:Identifiable { let id:String, name:String, size:Int, used:Bool }
    private static func size(_ url:URL?) -> Int { url.flatMap { try? $0.resourceValues(forKeys:[.fileSizeKey]).fileSize } ?? 0 }
    private var packs:[Pack] {
        let active = Set(draft.settings.active.compactMap(\.lexiconName))
        var seen = Set<String>()
        return KeyboardCatalog.languages.flatMap(KeyboardCatalog.modes).compactMap { mode in
            guard let name = mode.lexiconName, seen.insert(name).inserted else { return nil }
            return Pack(id:name,name:Locale.current.localizedString(forIdentifier:name) ?? mode.name,size:Self.size(LexiconStore.url(name)),used:active.contains(name))
        }.filter { $0.size > 0 }.sorted { ($0.used ? 1 : 0,$0.size) > ($1.used ? 1 : 0,$1.size) }
    }
    private func bytes(_ value:Int) -> String { value.formatted(.byteCount(style:.file)) }
    private func line(_ title:String,_ value:String,_ note:String = "") -> some View {
        HStack { VStack(alignment:.leading,spacing:2) { Text(title); if !note.isEmpty { KeyNote(verbatim:note) } }; Spacer(); Text(value).foregroundStyle(Color(uiColor:TideTheme.secondary.color)).monospacedDigit() }
            .frame(minHeight:48).accessibilityElement(children:.combine)
    }
    private var gifs:Int { GifShelf.all.reduce(0) { $0 + Self.size(GifShelf.url($1)) } }
    private var licenses:String? { LexiconStore.url("NOTICE","txt").flatMap { try? String(contentsOf:$0,encoding:.utf8) } }
    var body:some View {
        KeyGroup(title:"Stored on this device") {
            line(say("Learned words"),bytes(Self.size(Habits.location(shared:true))))
            line(say("Clipboard and waiting text"),bytes(["clips.json","handoff.json","shared.jpg","day.json"].reduce(0) { $0 + Self.size(KeyboardShare.folder?.appending(path:$1)) }))
            line(say("Your GIFs"),bytes(gifs))
            NavigationLink { all } label:{
                HStack(spacing:8) {
                    line(say("Language packs"),bytes(packs.reduce(0) { $0 + $1.size }))
                    Mark(name:"chevron.forward",size:15).foregroundStyle(Color(uiColor:TideTheme.tertiary.color))
                }.contentShape(.rect)
            }.buttonStyle(.plain)
        }
    }
    private var all:some View {
        ProviderPage {
            KeyGroup(note:"Packs come with the app, so every language works offline. The keyboard reads only the pages it needs from a pack, and only for the language you type.") {
                ForEach(packs) { pack in line(pack.name,bytes(pack.size),pack.used ? say("In use") : "") }
            }
            if let licenses {
                KeyGroup(note:"Word lists come from open dictionaries. Their licenses are included in the app.") {
                    NavigationLink { ScrollView { Text(licenses).font(.face(.footnote)).textSelection(.enabled).padding(TideTheme.margin) }.background(Color(uiColor:TideTheme.paper.color).ignoresSafeArea()).navigationTitle(say("Licenses")) }
                        label:{ line(say("Licenses"),"").contentShape(.rect) }.buttonStyle(.plain)
                }
            }
        }
        .navigationTitle(say("Language packs")).navigationBarTitleDisplayMode(.inline)
    }
}

private struct KeyboardReset:View {
    @Bindable var draft:KeyboardDraft
    private enum Wipe { case learning, cache, everything }
    @State private var asked:Wipe?
    @State private var done = false
    private func row(_ title:String,_ note:String,_ wipe:Wipe) -> some View {
        Button { asked = wipe } label:{ VStack(alignment:.leading,spacing:3) { Text(say(title)).foregroundStyle(.red); KeyNote(note) }.frame(maxWidth:.infinity,minHeight:58,alignment:.leading).contentShape(.rect) }.buttonStyle(.plain)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            KeyGroup(title:"Clear",note:"The keyboard empties its own copy the next time it opens.") {
                row("Clear learned words and style","Suggestions go back to how they were on the first day.",.learning)
                row("Clear writing cache","Removes text waiting to return to the keyboard and copied text.",.cache)
                row("Clear everything","Also deletes your phrases, your GIFs, your notes about people and the summary of your days. Your settings stay.",.everything)
            }
            if done { KeyNote("Cleared.").padding(.horizontal,16) }
        }
        .confirmationDialog(say("This can’t be undone."),isPresented:Binding { asked != nil } set:{ if !$0 { asked = nil } },titleVisibility:.visible) {
            Button(say("Clear"),role:.destructive) {
                switch asked { case .learning: draft.clearLearning(); case .cache: draft.clearCache(); case .everything: draft.clearAll(); case nil: return }
                done = true
                TouchFeedback.shared.play(.confirm)
            }
        }
    }
}
