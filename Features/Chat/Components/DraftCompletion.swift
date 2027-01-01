import Foundation
import NaturalLanguage

/// Finishes what someone is typing. It looks at what they wrote before, then at the word list of their language, and only
/// then asks the system's model. A guess that is not clear is not shown.
actor DraftCompletion {
    static let shared = DraftCompletion()
    private var sentences:[String] = []
    private var stamp = ""

    /// Takes the person's own messages. Locked and deleted conversations stay out.
    func read(_ threads:[LocalThread]) {
        let open = threads.filter { $0.locked != true && $0.deleted == nil }
        let mark = "\(open.count) \(open.map(\.updated).max()?.timeIntervalSince1970 ?? 0)"
        guard mark != stamp else { return }
        stamp = mark
        var out:[String] = []
        for thread in open.sorted(by:{ $0.updated > $1.updated }) {
            for turn in thread.turns.reversed() where turn.role == "user" && !turn.content.isEmpty && turn.content.count < 1200 {
                out += Self.sentences(turn.content)
            }
            if out.count > 3000 { break }
        }
        sentences = out
    }
    func forget() { sentences = []; stamp = "" }

    static func sentences(_ text:String) -> [String] {
        text.split(whereSeparator:{ ".!?。！？\n".contains($0) }).map { $0.trimmingCharacters(in:.whitespaces) }.filter { (3...200).contains($0.count) && !$0.contains("://") }
    }
    static func dense(_ text:some StringProtocol) -> Bool { text.unicodeScalars.last { $0.properties.isAlphabetic }.map { (0x3040...0x9fff).contains($0.value) } ?? false }

    /// The rest of a phrase this person has written before.
    func phrase(_ draft:String) -> String? { Self.phrase(draft,sentences) }
    static func phrase(_ draft:String,_ sentences:[String]) -> String? {
        let part = String(draft.split(omittingEmptySubsequences:false,whereSeparator:{ ".!?。！？\n".contains($0) }).last ?? "")
        let tail = String(part.drop(while:\.isWhitespace)), low = tail.lowercased(), dense = dense(tail)
        guard tail.count >= (dense ? 3 : 6) else { return nil }
        // The whole sentence so far, as it was begun before.
        let same = sentences.filter { $0.count > tail.count + 1 && $0.lowercased().hasPrefix(low) }.map { next(String($0.dropFirst(tail.count)),dense,words:6) }
        if let found = agreed(same,least:tail.count >= (dense ? 7 : 14) ? 1 : 2) { return found }
        // Or only its last words.
        let context:String
        if dense { guard tail.count >= 4 else { return nil }; context = String(low.suffix(4)) }
        else {
            let words = low.split(separator:" ",omittingEmptySubsequences:true)
            guard words.count >= 3 else { return nil }
            context = " " + words.suffix(3).joined(separator:" ") + (low.last?.isWhitespace == true ? " " : "")
        }
        let later = sentences.compactMap { sentence -> String? in
            let hay = (dense ? "" : " ") + sentence
            guard let at = hay.range(of:context,options:.caseInsensitive), at.upperBound < hay.endIndex else { return nil }
            return next(String(hay[at.upperBound...]),dense,words:3)
        }
        return agreed(later,least:2)
    }
    /// The next few words, never half of one.
    private static func next(_ rest:String,_ dense:Bool,words:Int) -> String {
        if dense { return String(rest.prefix(while:{ !"，、,；;：:".contains($0) }).prefix(words * 2)) }
        var out = "", count = 0
        for c in rest {
            if c.isWhitespace, !out.trimmingCharacters(in:.whitespaces).isEmpty { count += 1; if count == words { break } }
            if ",;:".contains(c) { break }
            out.append(c)
        }
        return out
    }
    /// One continuation has to stand out from the others.
    private static func agreed(_ found:[String],least:Int) -> String? {
        let real = found.filter { $0.contains(where:\.isLetter) }
        guard real.count >= least, let best = Dictionary(grouping:real,by:{ $0.lowercased() }).max(by:{ ($0.value.count,$1.key) < ($1.value.count,$0.key) }) else { return nil }
        return best.value.count >= least && best.value.count * 5 >= real.count * 3 ? best.value[0] : nil
    }

    /// The rest of the word at the end, from the word list the keyboard uses.
    func word(_ draft:String,keyboard:String?) -> String? {
        let typed = String(draft.reversed().prefix { $0.isLetter }.reversed())
        guard typed.count >= 3, !Self.dense(typed), typed.unicodeScalars.allSatisfy({ $0.value < 0x250 }) else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(draft)
        let sure = recognizer.languageHypotheses(withMaximum:1).first.flatMap { $0.value > 0.75 && draft.count > 14 ? $0.key.rawValue : nil }
        guard let mode = [sure,keyboard,Locale.preferredLanguages.first].compactMap({ $0 }).lazy.compactMap({ KeyboardCatalog.usual($0) }).first(where:{ $0.input.engine == .alphabet }),
              let name = mode.lexiconName, let file = LexiconStore.file(name) else { return nil }
        let decoder = WordDecoder(file:file,language:String(name.prefix(2)))
        return Self.word(typed,decoder,.init(mode.input.rows ?? []))
    }
    static func word(_ typed:String,_ decoder:WordDecoder,_ board:WordDecoder.Board = .init([])) -> String? {
        // A word that is already whole is left alone.
        if decoder.cost(of:typed) != nil { return nil }
        let found = decoder.completions(typed,previous:nil,preference:NoPreference(),limit:4).filter { $0.text.count > typed.count + 1 && $0.text.lowercased().hasPrefix(typed.lowercased()) }
        guard let best = found.first, best.cost < 6200 else { return nil }
        if typed.count < 6, let second = found.dropFirst().first(where:{ !$0.text.lowercased().hasPrefix(best.text.lowercased()) }), second.cost - best.cost < 500 { return nil }
        // "Teh" is a slip for "The", not the start of "Tehran".
        if let meant = decoder.corrections(typed,board:board,previous:nil,preference:NoPreference(),limit:1).first, meant.cost < best.cost, !meant.text.lowercased().hasPrefix(typed.lowercased()) { return nil }
        return String(best.text.dropFirst(typed.count))
    }

    /// The system's model goes on with a sentence that has clearly begun. Smaller models answer a draft instead of
    /// continuing it, so they are not asked.
    func sentence(_ draft:String,_ thread:LocalThread?) async -> String? {
        guard AppleModel.available, Self.begun(draft) else { return nil }
        let prefix = String(draft.suffix(320))
        let instruction = "You are a text predictor inside a keyboard. The input is the beginning of a message a person is writing to someone. Output only the 1 to 5 words that come next in that same sentence, from the same person, in the same language, tone and letter case. Never reply to the message, never start a new sentence, never explain. Output SKIP when the next words are not obvious."
        guard let raw = try? await WritingPolicy.infer("completion",instruction,WritingPolicy.context(thread),prefix) else { return nil }
        guard let found = WritingPolicy.suffix(raw,after:prefix), Self.continues(found,prefix), await ConversationWriting.matchesLanguage(found,reference:prefix) else { return nil }
        return found
    }
    static func begun(_ draft:String) -> Bool {
        let last = draft.split(omittingEmptySubsequences:false,whereSeparator:{ ".!?。！？\n".contains($0) }).last ?? ""
        return dense(last) ? last.count >= 5 : last.split(separator:" ").count >= 3 && draft.last?.isWhitespace == true
    }
    /// False for text that talks back instead of going on.
    static func continues(_ text:String,_ draft:String) -> Bool {
        let clean = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !clean.isEmpty, clean.split(separator:" ").count <= 8 else { return false }
        let answers = #"(?i)(\bI understand\b|\bI can (help|assist)\b|\bhow (can|may) I\b|\bhelp you\b|\bassist\b|\byour (request|message|question)\b|\bthe (request|user|message)\b|\bplease provide\b|\blet me know\b|\bcertainly\b|\babsolutely\b|\bas an ai\b|我(可以|能)(幫|帮|協助|协助)|我(理解|明白|了解)(你|您)?|請問|请问|您的|好的[，,]|當然|当然|お手伝い|承知|かしこまり|도와드)"#
        guard clean.range(of:answers,options:.regularExpression) == nil else { return false }
        // A second sentence, or a new one with a capital, is no continuation.
        if clean.range(of:#"[.!?。！？]\s*\S"#,options:.regularExpression) != nil { return false }
        let words = clean.split(separator:" ")
        if words.count > 2, let first = words.first, first.first?.isUppercase == true, first != "I", !first.hasPrefix("I'"), !first.hasPrefix("I’"), !draft.hasSuffix(". ") { return false }
        // What was just written, said again.
        return !draft.lowercased().hasSuffix(clean.lowercased())
    }
}
