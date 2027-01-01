import Foundation
import NaturalLanguage
import UIKit

/// Where the text goes: the document, or a field inside the keyboard's own panel.
@MainActor protocol TextTarget:AnyObject {
    var before:String { get }
    var after:String { get }
    var selected:String { get }
    var capitals:UITextAutocapitalizationType { get }
    var corrects:Bool { get }
    /// True for fields nothing may be learned from.
    var sensitive:Bool { get }
    func insert(_ text:String)
    func deleteBackward()
    func mark(_ text:String)
    func unmark()
    func move(_ offset:Int)
    /// Puts the cursor after a selection.
    func unselect()
}
extension TextTarget { func unselect() {} }

/// Decides what each key does. It owns the text being composed and the
/// suggestions, and asks the decoders for them away from the main thread.
@MainActor final class InputSession {
    private(set) var mode:KeyboardMode
    var settings:KeyboardSettings { didSet { if oldValue.modes != settings.modes { others = nil }; if oldValue.slang != settings.slang { slang = Slang(mode,on:settings.slang) } } }
    let habits:Habits
    weak var target:(any TextTarget)?
    /// Names and shortcuts from the system's own dictionary.
    var supplement:[String:String] = [:]
    private(set) var candidates:[Candidate] = []
    var onCandidates:(()->Void)?
    var onMode:(()->Void)?

    private(set) var composition:(any Composition)?
    private var fresh = true
    private var generation = 0
    private var previous:String?
    /// A correction that one press of Delete takes back.
    private var corrected:(typed:String,word:String)?
    private var lastSpace:Date?
    private var streak = 0
    private var others:[(KeyboardMode,WordDecoder)]?
    private let work = DispatchQueue(label:"si.veloxity.keyboard.decode",qos:.userInteractive)
    private let checker = UITextChecker()
    private var writing:Bool { composition?.isEmpty == false }

    private enum Decoder { case syllables(SyllableDecoder), shape(ShapeDecoder), kana(KanaDecoder), words(WordDecoder), none }
    private var decoder = Decoder.none
    private(set) var board = WordDecoder.Board([])
    private var continuations:Continuations?
    private var english:WordDecoder?
    private(set) var slang = Slang.none
    private var hongkong:[String:String] = [:]

    init(mode:KeyboardMode,settings:KeyboardSettings,habits:Habits) {
        self.mode = mode
        self.settings = settings
        self.habits = habits
        load()
    }
    var learning:Bool { settings.learns && !settings.incognito && target?.sensitive != true }
    private var preference:any Preference { settings.learns && !settings.incognito ? habits : NoPreference() }

    // MARK: Languages

    func change(to next:KeyboardMode) {
        guard next != mode else { return }
        finish()
        mode = next
        load()
        onMode?()
        refresh()
    }
    private func load() {
        composition = nil; decoder = .none; continuations = nil; english = nil; hongkong = [:]
        let input = mode.input
        board = WordDecoder.Board(input.rows ?? [])
        var keep = Set<String>()
        func file(_ name:String?) -> LexiconFile? { guard let name else { return nil }; keep.insert(name); return LexiconStore.file(name) }
        switch input.engine {
        case .bopomofo:
            composition = BopomofoComposition()
            if let f = file(mode.lexiconName) { decoder = .syllables(.init(f,.bopomofo)) }
        case .pinyin:
            composition = LetterComposition()
            if let f = file(mode.lexiconName) { decoder = .syllables(.init(f,.latin(column:1))) }
        case .jyutping:
            composition = LetterComposition()
            if let f = file("yue") { decoder = .syllables(.init(f,.latin(column:0))) }
        case .cangjie, .quick:
            composition = LetterComposition(limit:input.engine == .quick ? 2 : 5,labels:LetterComposition.radicals)
            if let f = file(input.engine == .quick ? "quick" : "cangjie") { decoder = .shape(.init(file:f,looksAhead:input.engine == .cangjie)) }
        case .kana, .romaji:
            composition = KanaComposition(romaji:input.engine == .romaji)
            if let f = file(mode.lexiconName) { decoder = .kana(.init(f)) }
        case .hangul: composition = HangulComposition()
        case .alphabet:
            if let f = file(mode.lexiconName) { decoder = .words(.init(file:f,language:mode.language)) }
        }
        if mode.language.hasPrefix("zh"), let f = file(mode.lexiconName) {
            let next = Continuations(f)
            continuations = next
            DispatchQueue.global(qos:.utility).async { next.prepare() }
        }
        if [.pinyin,.jyutping,.romaji].contains(input.engine), let f = file("en-US") { english = .init(file:f,language:"en") }
        if mode.isHongKong, let url = LexiconStore.url("hongkong","txt"), let text = try? String(contentsOf:url,encoding:.utf8) {
            for line in text.split(separator:"\n") { let p = line.split(separator:"\t"); if p.count == 2 { hongkong[String(p[0])] = String(p[1]) } }
        }
        slang = Slang(mode,on:settings.slang)
        // Only the active language stays mapped. The others open again in a moment.
        LexiconStore.release(except:keep)
        others = nil
    }
    /// The other alphabets someone uses, so their words are never "corrected".
    private func neighbours() -> [(KeyboardMode,WordDecoder)] {
        if let others { return others }
        var seen:Set<String> = [mode.language]
        let found = settings.active.filter { $0.input.engine == .alphabet && !$0.isRightToLeft && seen.insert($0.language).inserted }.prefix(3)
            .compactMap { mode in mode.lexiconName.flatMap(LexiconStore.file).map { (mode,WordDecoder(file:$0,language:mode.language)) } }
        others = found
        return found
    }
    /// The language of what is already in the field.
    func follow() {
        guard settings.autoSwitch, !writing, let text = target?.before, text.count >= 10 else { return }
        let recognizer = NLLanguageRecognizer()
        let modes = settings.active
        guard Set(modes.map(\.language)).count > 1 else { return }
        recognizer.languageConstraints = Array(Set(modes.map(\.language))).map { NLLanguage($0) }
        recognizer.processString(String(text.suffix(160)))
        guard let best = recognizer.languageHypotheses(withMaximum:1).first, best.value > 0.9, best.key.rawValue != mode.language,
              let next = modes.first(where:{ $0.language == best.key.rawValue }) else { return }
        change(to:next)
    }

    // MARK: Keys

    func type(_ key:String) {
        corrected = nil; lastSpace = nil
        guard let target else { return }
        if key == "゛゜小" {
            if var kana = composition as? KanaComposition, kana.modify() { composition = kana; show() }
            return
        }
        if var active = composition {
            let upper = key.count == 1 && key.first!.isUppercase && ![.cangjie,.quick].contains(mode.input.engine)
            if !upper, active.insert(key) {
                composition = active
                show()
                return
            }
            if writing { accept() }
        }
        if key.count == 1, let c = key.first, !c.isLetter, !c.isNumber, !"'’-".contains(c) { closeWord(c); return }
        if settings.smartPunctuation, "\"'".contains(key), !mode.isDense, target.corrects { target.insert(quote(key)); refresh(); return }
        target.insert(key)
        refresh()
    }
    private func quote(_ key:String) -> String {
        let last = target?.before.last
        let opens = last == nil || last!.isWhitespace || "([{“‘«„".contains(last!)
        if key == "'" { return opens ? "‘" : "’" }
        let marks = mode.layout.quotes ?? ["“","”"]
        return opens ? marks[0] : marks[1]
    }
    /// Punctuation ends a word, so this is where corrections and learning happen.
    private func closeWord(_ c:Character) {
        guard let target else { return }
        if c.isPunctuation || c.isSymbol { correct() }
        if settings.smartPunctuation, target.corrects, "\"".contains(c), !mode.isDense { target.insert(quote(String(c))); refresh(); return }
        if settings.smartPunctuation, mode.region != "fr-CA", let spaced = mode.layout.spacedStops, spaced.contains(c), let last = target.before.last, last.isLetter {
            target.insert("\u{202F}" + String(c))
        } else if settings.smartPunctuation, target.corrects, c == "-", target.before.hasSuffix("-"), !target.before.hasSuffix("--") {
            target.deleteBackward(); target.insert("—")
        } else {
            // "word ." becomes "word." after a suggestion added the space itself.
            if autospaced, ".,?!;:)".contains(c), target.before.hasSuffix(" ") { target.deleteBackward() }
            target.insert(String(c))
        }
        autospaced = false
        if ".!?。！？".contains(c) { learnSentence(); previous = nil }
        refresh()
    }
    private var autospaced = false

    func space() {
        guard let target else { return }
        if let active = composition, !active.isEmpty {
            if mode.input.engine == .hangul { accept(); target.insert(" "); refresh(); return }
            if mode.input.engine == .bopomofo, let last = active.raw.last, BopomofoComposition.tones[last] == nil, candidatesNow().first?.kind != .sentence, var next = composition {
                // The first tone has no mark. Space writes it, and a second Space accepts.
                if !toned { toned = true; _ = next.insert("ˉ"); composition = next; show(); return }
            }
            toned = false
            if let first = candidatesNow().first { pick(first) } else { accept() }
            return
        }
        correct()
        if settings.doubleSpacePeriod, let last = lastSpace, Date().timeIntervalSince(last) < 0.7, target.before.hasSuffix(" "),
           let c = target.before.dropLast().last, c.isLetter || c.isNumber || c == ")" {
            target.deleteBackward()
            target.insert(mode.isDense ? "。" : ". ")
            lastSpace = nil
            learnSentence(); previous = nil
        } else {
            target.insert(mode.isDense && !mode.language.hasPrefix("zh") ? "　" : " ")
            lastSpace = Date()
        }
        autospaced = false
        refresh()
    }
    private var toned = false

    func enter() {
        if writing { accept(); refresh(); return }
        correct()
        learnSentence()
        previous = nil
        target?.insert("\n")
        refresh()
    }
    func delete() {
        guard let target else { return }
        lastSpace = nil; autospaced = false; toned = false
        if var active = composition, !active.isEmpty {
            active.delete()
            composition = active
            show()
            return
        }
        if let last = corrected, target.before.hasSuffix(last.word + " ") || target.before.hasSuffix(last.word) {
            corrected = nil
            let tail = target.before.hasSuffix(" ") ? " " : ""
            for _ in 0..<(last.word.count + tail.count) { target.deleteBackward() }
            target.insert(last.typed + tail)
            if learning { habits.learn(last.typed,after:nil); habits.learn(last.typed,after:nil) }
            refresh()
            return
        }
        target.deleteBackward()
        refresh()
    }
    /// A held Delete takes whole words after a while.
    func deleteWord() {
        guard let target, !writing else { delete(); return }
        let text = target.before
        var count = 0
        var seen = false
        for c in text.reversed() {
            if c.isWhitespace { if seen { break } } else { seen = true; if mode.isDense && count >= 2 { break } }
            count += 1
        }
        for _ in 0..<max(1,count) { target.deleteBackward() }
        refresh()
    }

    // MARK: Composing

    private func show() {
        guard let composition else { return }
        target?.mark(composition.display)
        if composition.isEmpty { target?.unmark() }
        refresh()
    }
    /// Keeps what is there as it is written.
    func accept() {
        guard let active = composition, !active.isEmpty else { return }
        target?.mark(active.raw); target?.unmark()
        if mode.input.engine == .hangul { learnWord(active.raw) }
        clear()
    }
    private func clear() { composition?.consume(.max); toned = false }
    /// Leaves nothing half typed when the keyboard goes away or the language changes.
    func finish() {
        if writing { accept() }
        candidates = []
        generation += 1
    }

    func pick(_ item:Candidate) {
        guard let target else { return }
        switch item.kind {
        case .emoji:
            finishWord()
            target.insert(item.text)
            if learning { habits.used(item.text) }
        case _ where writing:
            var active = composition!
            target.mark(item.text); target.unmark()
            learnWord(item.text)
            previous = item.text
            active.consume(item.consumed)
            composition = active
            toned = false
            if !active.isEmpty { target.mark(active.display) }
        case .prediction where item.consumed == 0:
            let glue = !mode.isDense && target.before.last.map { !$0.isWhitespace } == true && item.text.first?.isLetter == true
            target.insert((glue ? " " : "") + item.text + (mode.isDense ? "" : " "))
            autospaced = !mode.isDense
            learnWord(item.text)
            previous = item.text
        default:
            // Replace the word at the cursor.
            for _ in 0..<item.consumed { target.deleteBackward() }
            target.insert(item.text + (mode.isDense ? "" : " "))
            autospaced = true
            if item.kind == .raw, learning { habits.learn(item.text,after:nil) }
            learnWord(item.text)
            previous = item.text
        }
        refresh()
    }
    private func finishWord() { if writing { accept() } }

    /// A line drawn over the letters, in key widths.
    func glide(_ path:[CGPoint],done:@escaping (Bool)->Void) {
        guard case .words(let decoder) = decoder else { done(false); return }
        let board = board, previous = previous, preference = preference
        generation += 1
        let mine = generation
        work.async {
            let found = decoder.glide(path,board:board,previous:previous,preference:preference)
            DispatchQueue.main.async {
                guard mine == self.generation, let target = self.target, let best = found.first else { done(false); return }
                let start = target.before.last.map { !$0.isWhitespace && !"([{“‘¿¡".contains($0) } == true ? " " : ""
                let capital = self.capital
                func dress(_ text:String) -> String { capital ? text.prefix(1).uppercased() + text.dropFirst() : text }
                let word = dress(best.text)
                target.insert(start + word)
                self.corrected = nil; self.autospaced = false
                self.candidates = found.dropFirst().map { Candidate(text:dress($0.text),consumed:word.count,cost:$0.cost,kind:.prediction) }
                self.learnWord(word)
                self.previous = word
                self.onCandidates?()
                done(true)
            }
        }
    }

    // MARK: Corrections

    /// The letters right before the cursor.
    var word:String {
        guard let text = target?.before, !mode.isDense else { return "" }
        return String(text.reversed().prefix { $0.isLetter || $0.isMark || "'’".contains($0) }.reversed()).trimmingCharacters(in:CharacterSet(charactersIn:"'’"))
    }
    private func known(_ word:String) -> Bool {
        if habits.knows(word) || supplement[word.lowercased()] != nil || slang.has(word) { return true }
        if case .words(let decoder) = decoder, decoder.cost(of:word) != nil { return true }
        if case .words = decoder {} else { return spelled(word) }
        return false
    }
    private func spelled(_ word:String) -> Bool {
        let language = spellingLanguage
        guard let language else { return true }
        return checker.rangeOfMisspelledWord(in:word,range:NSRange(location:0,length:word.utf16.count),startingAt:0,wrap:false,language:language).location == NSNotFound
    }
    private var spellingLanguage:String? {
        let region = mode.region.replacingOccurrences(of:"-",with:"_")
        return UITextChecker.availableLanguages.first { $0 == region } ?? UITextChecker.availableLanguages.first { $0.hasPrefix(mode.language) }
    }
    private func correct() {
        guard !mode.isDense, mode.input.engine == .alphabet, let target else { return }
        let typed = word
        guard !typed.isEmpty else { return }
        if let phrase = expansion(typed) { swap(typed,phrase); return }
        defer { let now = word; learnWord(now); previous = now }
        guard settings.autocorrect, target.corrects, typed.count > 1 else { return }
        if known(typed) {
            streak = 0
            // "i" and "dont" are in the list under their right spelling.
            return
        }
        let foreign = neighbours().first { $0.1.cost(of:typed) != nil }
        if let foreign {
            streak += 1
            // Two words in a row from another language: they switched, so the keyboard follows.
            if settings.autoSwitch, streak >= 2 {
                streak = 0
                let next = foreign.0
                DispatchQueue.main.async { [weak self] in self?.change(to:next) }
            }
            return
        }
        guard !deliberate(typed), let best = fix(typed) else { return }
        swap(typed,best)
    }
    /// Capitals inside a word, or an accent that has no key of its own, are never a slip: someone held a key and chose it.
    private func deliberate(_ typed:String) -> Bool {
        if typed.dropFirst().contains(where:\.isUppercase) { return true }
        let keys = Set((mode.input.rows ?? []).joined().lowercased())
        return typed.lowercased().contains { $0.isLetter && !$0.isASCII && !keys.contains($0) }
    }
    private func swap(_ typed:String,_ word:String) {
        guard let target, target.before.hasSuffix(typed), typed != word else { return }
        for _ in 0..<typed.count { target.deleteBackward() }
        target.insert(word)
        corrected = (typed,word)
    }
    /// The word a slip most likely stood for, or nothing when it is not clear.
    func fix(_ typed:String) -> String? {
        guard case .words(let decoder) = decoder else {
            guard let language = spellingLanguage, !spelled(typed) else { return nil }
            return checker.guesses(forWordRange:NSRange(location:0,length:typed.utf16.count),in:typed,language:language)?.first { abs($0.count - typed.count) < 2 }
        }
        return Self.pick(typed,decoder.completions(typed,previous:previous,preference:preference,limit:8),decoder.corrections(typed,board:board,previous:previous,preference:preference,limit:2))
    }
    private nonisolated static func pick(_ typed:String,_ longer:[Candidate],_ found:[Candidate]) -> String? {
        // The same letters with an accent or an apostrophe come first.
        let units = WordDecoder.units(typed)
        if let same = longer.first(where:{ WordDecoder.units($0.text) == units }), same.cost < 5200 { return same.text }
        guard let best = found.first, best.cost < (typed.count < 4 ? 4300 : typed.count < 6 ? 5900 : 7000) else { return nil }
        if found.count > 1, found[1].cost - best.cost < 120 { return nil }
        return best.text
    }
    /// Goes through a whole text with the word list alone, for phones without a writing model.
    func proof(_ text:String) -> String {
        guard !mode.isDense, mode.input.engine == .alphabet else { return text }
        var out = text
        text.enumerateSubstrings(in:text.startIndex...,options:[.byWords,.reverse]) { found,range,_,_ in
            guard let found, found.count > 2, !found.dropFirst().contains(where:\.isUppercase), !found.contains(where:\.isNumber), !self.known(found),
                  !self.neighbours().contains(where:{ $0.1.cost(of:found) != nil }), let better = self.fix(found) else { return }
            out.replaceSubrange(range,with:better)
        }
        return out
    }
    func expansion(_ typed:String) -> String? {
        settings.phrases.first { !$0.shortcut.isEmpty && $0.shortcut.caseInsensitiveCompare(typed) == .orderedSame }?.text ?? supplement[typed.lowercased()].flatMap { $0.lowercased() == typed.lowercased() ? nil : $0 }
    }

    // MARK: Learning

    private func learnWord(_ word:String) {
        guard learning, !word.isEmpty, let text = target?.before, !Sensitive.context(text) else { return }
        habits.learn(word,after:previous)
    }
    private func learnSentence() {
        guard learning, settings.learnsStyle, let text = target?.before else { return }
        habits.finished(String(text.split(whereSeparator:{ ".!?。！？\n".contains($0) }).last ?? "") + (text.last.map(String.init) ?? ""))
    }

    // MARK: Suggestions

    var capital:Bool {
        guard settings.autocapitalize, let target, !mode.isDense, mode.input.engine == .alphabet, !mode.isRightToLeft else { return false }
        switch target.capitals {
        case .none: return false
        case .allCharacters: return true
        case .words: return target.before.last.map(\.isWhitespace) ?? true
        default:
            let text = target.before
            guard let last = text.last else { return true }
            if last.isNewline { return true }
            guard last.isWhitespace else { return false }
            let trimmed = text.trimmingCharacters(in:.whitespaces)
            return trimmed.isEmpty || trimmed.last.map { ".!?…".contains($0) } == true
        }
    }

    /// Space may come before the last search ended. Then the answer is worked out here.
    private func candidatesNow() -> [Candidate] {
        if !fresh { let request = request(); generation += 1; candidates = request(); fresh = true }
        return candidates
    }
    func refresh() {
        generation += 1
        let mine = generation
        guard let target else { return }
        guard settings.predictions || writing else { candidates = []; onCandidates?(); return }
        if !writing, !mode.isDense, !target.corrects, !settings.predictions { candidates = []; onCandidates?(); return }
        fresh = false
        let request = request()
        work.async {
            let found = request()
            DispatchQueue.main.async { [weak self] in
                guard let self, mine == generation else { return }
                candidates = found; fresh = true
                onCandidates?()
            }
        }
    }
    /// Collects what a search needs on the main thread and returns the search itself.
    private func request() -> () -> [Candidate] {
        let preference = preference, decoder = decoder, before = target?.before ?? ""
        let previous = previous ?? (mode.isDense ? nil : before.split(whereSeparator:{ !$0.isLetter && !"'’".contains($0) }).dropLast(word.isEmpty ? 0 : 1).last.map(String.init))
        let emoji = settings.features.contains(.emoji) ? EmojiIndex.shared.predict(before,used:settings.learns ? habits.snapshot.emoji : [:]).map { Candidate(text:$0,consumed:0,cost:0,kind:.emoji) } : []
        let phrases = settings.phrases
        if let active = composition, !active.isEmpty {
            let text = (active as? KanaComposition)?.reading ?? (active as? BopomofoComposition)?.typed ?? active.raw
            let raw = active.raw, english = english, table = [.cangjie,.quick,.jyutping].contains(mode.input.engine) ? [:] : hongkong
            let slang = slang
            if mode.input.engine == .hangul {
                let language = spellingLanguage, checker = checker
                return { [weak self] in
                    _ = self
                    let online = slang.starting(raw,limit:3).map { Candidate(text:$0,consumed:raw.count,cost:0,kind:.prediction) }
                    guard let language else { return online }
                    let range = NSRange(location:0,length:raw.utf16.count)
                    return online + (checker.completions(forPartialWordRange:range,in:raw,language:language) ?? []).prefix(6).map { Candidate(text:$0,consumed:raw.count,cost:0,kind:.prediction) }
                }
            }
            return {
                var out:[Candidate]
                switch decoder {
                case .syllables(let d): out = d.candidates(text,previous:previous,preference:preference)
                case .shape(let d): out = d.candidates(text,previous:previous,preference:preference)
                case .kana(let d): out = d.candidates(text,previous:previous,preference:preference)
                default: out = []
                }
                out = slang.merge(Self.localize(out,table),typed:text)
                var seen = Set<String>()
                out = out.filter { seen.insert($0.text).inserted }
                for phrase in phrases where phrase.shortcut == raw { out.insert(Candidate(text:phrase.text,consumed:text.count,cost:0,kind:.phrase),at:0) }
                // Latin words typed in the middle of Chinese or Japanese.
                if let english, raw.count > 1, raw.allSatisfy({ $0.isASCII && $0.isLetter }), !seen.contains(raw) {
                    let cost = english.cost(of:raw)
                    let whole = out.first?.consumed == text.count
                    let place = cost != nil && (!whole || raw.count > 3 && (cost ?? 9999) < 3600) ? min(1,out.count) : min(3,out.count)
                    if cost != nil || !whole { out.insert(Candidate(text:raw,consumed:text.count,cost:0,kind:.raw),at:whole ? place : 0) }
                }
                return out
            }
        }
        if mode.isDense {
            let continuations = continuations, table = hongkong
            return {
                var out = emoji
                for word in preference.next(previous ?? "",limit:4) { out.append(Candidate(text:word,consumed:0,cost:0,kind:.prediction)) }
                let tail = String(before.reversed().prefix { $0.isLetter }.prefix(4).reversed())
                for word in continuations?.after(tail,limit:14) ?? [] where !out.contains(where:{ $0.text == word }) {
                    out.append(Candidate(text:RegionalForms.convert(word,table),consumed:0,cost:0,kind:.prediction))
                }
                return out
            }
        }
        let typed = word, corrects = target?.corrects == true && settings.autocorrect
        let expanded = expansion(typed), known = typed.isEmpty || known(typed)
        // Only the word that Space is about to put in is marked as a correction. The rest are offers.
        let mends = corrects && !known && typed.count > 1 && !deliberate(typed) && !neighbours().contains { $0.1.cost(of:typed) != nil }, last = self.previous
        let board = board, supplement = supplement, slang = slang
        let checker = checker, language = spellingLanguage
        return {
            guard !typed.isEmpty else {
                return emoji + preference.next(previous ?? "",limit:3).map { Candidate(text:$0,consumed:0,cost:0,kind:.prediction) }
            }
            var out:[Candidate] = [], seen:Set<String> = []
            func offer(_ c:Candidate) { if seen.insert(c.text).inserted { out.append(c) } }
            if let expanded { offer(Candidate(text:expanded,consumed:typed.count,cost:0,kind:.phrase)) }
            if case .words(let d) = decoder {
                if !known, corrects {
                    let found = d.corrections(typed,board:board,previous:last,preference:preference,limit:2)
                    if mends, let best = Self.pick(typed,d.completions(typed,previous:last,preference:preference,limit:8),found), best != typed { offer(Candidate(text:best,consumed:typed.count,cost:0,kind:.correction)) }
                    found.forEach { offer(Candidate(text:$0.text,consumed:typed.count,cost:$0.cost,kind:.prediction)) }
                }
                var words = d.completions(typed,previous:previous,preference:preference,limit:5).filter { $0.text != typed }
                // Everyday words keep the rank of the word list. Only what it leaves out comes from the other one.
                let online = typed.count > 1 ? slang.starting(typed,limit:6).filter { d.cost(of:$0) == nil }.prefix(2) : []
                words.insert(contentsOf:online.map { Candidate(text:WordDecoder.dress($0,like:typed),consumed:typed.count,cost:0,kind:.prediction) },at:min(1,words.count))
                words.forEach(offer)
            } else if let language {
                let range = NSRange(location:0,length:typed.utf16.count)
                let guesses = known ? [] : checker.guesses(forWordRange:range,in:typed,language:language) ?? []
                if mends, let best = guesses.first(where:{ abs($0.count - typed.count) < 2 }) { offer(Candidate(text:best,consumed:typed.count,cost:0,kind:.correction)) }
                slang.starting(typed,limit:2).forEach { offer(Candidate(text:$0,consumed:typed.count,cost:0,kind:.prediction)) }
                (checker.completions(forPartialWordRange:range,in:typed,language:language) ?? []).prefix(5).forEach { offer(Candidate(text:$0,consumed:typed.count,cost:0,kind:.prediction)) }
                guesses.prefix(2).forEach { offer(Candidate(text:$0,consumed:typed.count,cost:0,kind:.prediction)) }
            }
            for name in supplement.values where name.lowercased().hasPrefix(typed.lowercased()) && typed.count > 1 { offer(Candidate(text:name,consumed:typed.count,cost:0,kind:.prediction)) }
            // What was typed stays within reach whenever something else is offered.
            if !known { out.insert(Candidate(text:typed,consumed:typed.count,cost:0,kind:.raw),at:0) }
            return Array(out.prefix(4)) + emoji.prefix(2)
        }
    }
    /// Hong Kong forms of a candidate: the letters change, and a word that differs there is offered beside it.
    private nonisolated static func localize(_ list:[Candidate],_ table:[String:String]) -> [Candidate] {
        guard !table.isEmpty else { return list }
        return list.flatMap { item -> [Candidate] in
            var out = item
            out = Candidate(text:RegionalForms.convert(item.text,table),consumed:item.consumed,cost:item.cost,kind:item.kind)
            guard item.text.count > 1, let word = table[item.text] else { return [out] }
            return [out,Candidate(text:word,consumed:item.consumed,cost:item.cost,kind:item.kind)]
        }
    }
}

private extension Character {
    var isMark:Bool { unicodeScalars.allSatisfy { $0.properties.generalCategory == .nonspacingMark } }
}
