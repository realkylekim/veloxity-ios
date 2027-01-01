import SwiftUI

/// Voice and Companion read the same private device dictionary at the next utterance.
/// Browsing and editing are separate states of one page.
struct CompanionPronunciations: View {
    let limit: CGFloat
    let back: () -> Void
    @Binding var unsaved: Bool

    struct Entry: Identifiable, Equatable {
        let term, reading: String
        let phonetic: Bool
        var id: String { (phonetic ? "p " : "s ") + term }
    }
    private enum Field { case term, reading }
    private static let languages = ["en-US", "zh-TW", "ja-JP", "ko-KR"]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var language = Self.languages.first {
        $0.prefix(2) == Locale.preferredLanguages.first?.prefix(2)
    } ?? "en-US"
    @State private var entries: [Entry] = []
    @State private var editing = false
    /// The saved entry under edit. Nil while adding.
    @State private var original: Entry?
    @State private var phonetic = false
    @State private var term = ""
    @State private var reading = ""
    @State private var invalid = false
    @FocusState private var focus: Field?

    private var supportsPhones: Bool { language == "en-US" || language == "zh-TW" }
    private func name(_ code: String) -> String { Locale.current.localizedString(forIdentifier: code) ?? code }
    private func method(_ phones: Bool) -> String {
        companionText(!phones ? "speech.lexicon.spoken" : language == "zh-TW" ? "speech.lexicon.pinyin" : "speech.lexicon.ipa")
    }
    private var changed: Bool {
        guard let original else { return !term.isEmpty || !reading.isEmpty }
        return original != Entry(term: term, reading: reading, phonetic: phonetic)
    }

    static func entries(language: String) -> [Entry] {
        let spoken = UserDefaults.standard.dictionary(forKey: "speech.spelling.v1." + language.prefix(2)) as? [String: String] ?? [:]
        let phones = SpeechFrontend.pronunciations(language: language)
        return (spoken.map { Entry(term: $0.key, reading: $0.value, phonetic: false) }
            + phones.map { Entry(term: $0.key, reading: $0.value, phonetic: true) })
            .sorted { ($0.term, $0.id) < ($1.term, $1.id) }
    }

    @discardableResult
    static func write(_ value: String?, for word: String, phonetic: Bool, language: String) -> Bool {
        phonetic ? SpeechFrontend.setPronunciation(value, for: word, language: language)
            : SpeechFrontend.setSpokenForm(value, for: word, language: language)
    }

    /// The new form must validate before the one it replaces is removed.
    static func replace(_ old: Entry?, with entry: Entry, language: String) -> Bool {
        guard write(entry.reading, for: entry.term, phonetic: entry.phonetic, language: language) else { return false }
        let name = SpeechFrontend.normalize(entry.term).trimmingCharacters(in: .whitespacesAndNewlines)
        if let old, old.term != name || old.phonetic != entry.phonetic {
            write(nil, for: old.term, phonetic: old.phonetic, language: language)
        }
        return true
    }

    var body: some View {
        VStack(spacing: 0) {
            if editing {
                CompanionPageHeader(title: companionText(original == nil ? "speech.lexicon.add" : "speech.lexicon.edit"),
                                    cancel: companionText("companion.keep"), back: close) {
                    CompanionPrimaryAction(title: companionText("companion.save"),
                                           enabled: changed && !term.isEmpty && !reading.isEmpty, action: save)
                        .accessibilityIdentifier("speech.save")
                }
                CompanionPageScroll(limit: limit - 50) { editor }
            } else {
                CompanionPageHeader(title: companionText("speech.lexicon.title"), back: back) {
                    Button { edit(nil) } label: {
                        Image(icon: "plus").font(.face(.body,.semibold)).foregroundStyle(CompanionInk.accent)
                            .frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .accessibilityLabel(companionText("speech.lexicon.add")).accessibilityIdentifier("speech.add")
                }
                CompanionPageScroll(limit: limit - 50) { browser }
            }
        }
        .tint(CompanionInk.accent)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("speech.lexicon.panel")
        .onAppear { entries = Self.entries(language: language) }
        .onChange(of: language) { _, next in entries = Self.entries(language: next) }
        .onChange(of: editing && changed) { _, next in unsaved = next }
        .onDisappear { unsaved = false }
    }

    @ViewBuilder private var browser: some View {
        CompanionChoice(title: companionText("speech.lexicon.language"), selection: $language,
                        choices: Self.languages, id: "speech.language", label: name)
        CompanionRule()
        if entries.isEmpty {
            Button { edit(nil) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(companionText("speech.lexicon.empty")).foregroundStyle(CompanionInk.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(companionText("speech.lexicon.add")).fontWeight(.semibold).foregroundStyle(CompanionInk.accent)
                        .frame(minHeight: 44)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10).contentShape(.rect)
            }.buttonStyle(.plain)
        }
        LazyVStack(spacing: 0) {
            ForEach(entries) { entry in
                Button { edit(entry) } label: {
                    CompanionRow(title: entry.term) {
                        Text(verbatim: entry.reading).foregroundStyle(CompanionInk.quiet)
                    }.contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint(method(entry.phonetic))
                .accessibilityAction(named: companionText("speech.lexicon.delete")) { remove(entry) }
                .peekMenu(radius: 16) { [PaletteItem(companionText("speech.lexicon.delete"), icon: "trash", destructive: true) { remove(entry) }] }
                .accessibilityIdentifier("speech.entry." + entry.term)
            }
        }
    }

    @ViewBuilder private var editor: some View {
        Text(name(language)).font(.footnote).foregroundStyle(CompanionInk.quiet)
        input(companionText("speech.lexicon.term"), text: $term, field: .term, id: "speech.term")
        if supportsPhones {
            CompanionTabs(choices: [(false, companionText("speech.lexicon.spoken"), "speech.mode.spoken"),
                                    (true, companionText("speech.lexicon.phones"), "speech.mode.phones")], selected: phonetic) { phones in
                // The two notations are not interchangeable.
                phonetic = phones
                reading = original?.phonetic == phones ? original?.reading ?? "" : ""
                invalid = false
            }.padding(.top, 8)
        }
        input(method(phonetic), text: $reading, field: .reading, id: "speech.reading")
        if invalid {
            Text(companionText("speech.lexicon.invalid")).font(.footnote).foregroundStyle(Color(uiColor: .systemRed))
                .fixedSize(horizontal: false, vertical: true).padding(.top, 6).accessibilityIdentifier("speech.invalid")
        }
        if language == "zh-TW" && PrimeTTS.isInstalled {
            Text(companionText("speech.prime.generated")).font(.footnote).foregroundStyle(CompanionInk.quiet)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
        }
        if let original {
            Button(companionText("speech.lexicon.delete"), role: .destructive) { remove(original); finish() }
                .buttonStyle(.plain).foregroundStyle(Color(uiColor: .systemRed)).frame(minHeight: 46)
                .padding(.top, 6).accessibilityIdentifier("speech.delete")
        }
    }

    /// The label stays put and the rule lights up, so the active field is never in doubt.
    private func input(_ title: String, text: Binding<String>, field: Field, id: String) -> some View {
        let active = focus == field
        return VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.footnote).foregroundStyle(active ? CompanionInk.accent : CompanionInk.quiet).accessibilityHidden(true)
            TextField("", text: text)
                .font(.title3).autocorrectionDisabled().textInputAutocapitalization(.never)
                .focused($focus, equals: field)
                .submitLabel(field == .term ? .next : .done)
                .onSubmit { if field == .term { focus = .reading } else if changed && !term.isEmpty && !reading.isEmpty { save() } }
                .accessibilityLabel(title).accessibilityIdentifier(id)
                .frame(minHeight: 36)
            Rectangle().fill(active ? CompanionInk.accent : .white.opacity(0.24)).frame(height: active ? 2 : 1)
                .frame(height: 2, alignment: .bottom)
        }
        .padding(.top, 12).contentShape(.rect).onTapGesture { focus = field }
        .onChange(of: text.wrappedValue) { _, _ in invalid = false }
    }

    private func edit(_ entry: Entry?) {
        original = entry
        term = entry?.term ?? ""
        reading = entry?.reading ?? ""
        phonetic = entry?.phonetic ?? false
        invalid = false
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.26)) { editing = true }
        Task { @MainActor in focus = entry == nil ? .term : .reading }
    }

    private func close() { finish() }
    private func finish() {
        focus = nil
        unsaved = false
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.26)) { editing = false }
        entries = Self.entries(language: language)
    }
    private func remove(_ entry: Entry) {
        Self.write(nil, for: entry.term, phonetic: entry.phonetic, language: language)
        entries = Self.entries(language: language)
    }
    private func save() {
        if Self.replace(original, with: Entry(term: term, reading: reading, phonetic: phonetic), language: language) { finish() }
        else { invalid = true; focus = .reading }
    }
}
