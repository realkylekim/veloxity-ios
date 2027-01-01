import Foundation
import NaturalLanguage

/// Things the assistant can do from one tap. Which ones are offered follows from what is there: chosen words, a text in the
/// field, or nothing yet.
enum QuickTool:String,CaseIterable {
    case fix, rewrite, shorter, longer, warmer, formal, translate, explain, goOn, letters, copy, reply, free, phrases, dictate

    var title:String {
        switch self {
        case .fix: KeyWords.say("Fix")
        case .rewrite: KeyWords.say("Rewrite")
        case .shorter: KeyWords.say("Shorter")
        case .longer: KeyWords.say("Longer")
        case .warmer: KeyWords.say("Friendlier")
        case .formal: KeyWords.say("More formal")
        case .translate: KeyWords.say("Translate")
        case .explain: KeyWords.say("Explain")
        case .goOn: KeyWords.say("Continue writing")
        case .letters: KeyWords.say("Capitals")
        case .copy: KeyWords.say("Copy")
        case .reply: KeyWords.say("Reply to what I copied")
        case .free: KeyWords.say("My free times")
        case .phrases: KeyWords.say("Phrases")
        case .dictate: KeyWords.say("Dictate")
        }
    }
    /// The same in the row over the keys, where every word costs room.
    var short:String {
        switch self {
        case .reply: KeyWords.say("Reply")
        case .goOn: KeyWords.say("Continue")
        default: title
        }
    }
    var glyph:KeyGlyph {
        switch self {
        case .fix: .fix
        case .rewrite: .rewrite
        case .shorter: .shorter
        case .longer: .longer
        case .warmer: .warm
        case .formal: .formal
        case .translate: .translate
        case .explain: .explain
        case .goOn: .right
        case .letters: .letters
        case .copy: .copy
        case .reply: .reply
        case .free: .clock
        case .phrases: .phrases
        case .dictate: .mic
        }
    }
    /// What the model is asked. Nil for the tools that work without one, or in their own way.
    var request:String? {
        switch self {
        case .rewrite: "Say the same thing in a clearer and more natural way."
        case .shorter: "Make it clearly shorter. Keep what matters, and keep the tone."
        case .longer: "Give it a little more detail and flow. Add no facts that are not there."
        case .warmer: "Make it warmer and friendlier, without overdoing it."
        case .formal: "Make it polite and professional."
        case .goOn: "Continue the text with one or two sentences that follow naturally. Return only the new sentences, not the text before them."
        default: nil
        }
    }
    static func translation(into language:String) -> String {
        "Translate it into " + (Locale(identifier:"en").localizedString(forIdentifier:language) ?? language) + ". Keep the tone, the names and the emoji."
    }

    struct Place {
        /// Words are chosen in the field.
        var chosen = false
        var text = ""
        /// The assistant may be asked here.
        var asks = false
        /// Full Access.
        var access = false
        var calendar = false, phrases = false, voice = false
    }
    static func offered(_ place:Place) -> [QuickTool] {
        let text = place.text.trimmingCharacters(in:.whitespacesAndNewlines)
        let cased = text.contains(where:\.isCased)
        if place.chosen, !text.isEmpty {
            // One word is looked up or translated more often than it is rewritten.
            let word = text.count < 12 && !text.contains(where:\.isWhitespace)
            let edits:[QuickTool] = word ? [.translate,.explain,.fix] : [.fix,.rewrite,.shorter,.translate,.warmer,.formal,.longer,.explain]
            return (place.asks ? edits : []) + (cased ? [.letters] : []) + (place.access ? [.copy] : [])
        }
        if !text.isEmpty { return place.asks ? [.fix,.goOn,.rewrite,.shorter,.translate,.warmer,.formal,.longer] : [] }
        return (place.asks && place.access ? [.reply] : []) + (place.asks && place.calendar ? [.free] : []) + (place.phrases ? [.phrases] : []) + (place.voice && place.access ? [.dictate] : [])
    }
    /// What fits a draft of the assistant.
    static let refining:[QuickTool] = [.shorter,.warmer,.formal,.longer,.translate]

    /// Small letters, then a capital for each word, then all capitals, then back.
    static func recase(_ text:String,locale:Locale) -> String {
        if text == text.uppercased(with:locale), text != text.lowercased(with:locale), text.filter(\.isLetter).count > 1 { return text.lowercased(with:locale) }
        let capital = text.capitalized(with:locale)
        return text == capital ? text.uppercased(with:locale) : capital
    }
    /// The languages worth offering: the person's own first, then the others the keyboard knows, without the one it is in.
    static func targets(for text:String,own:[String],all:[String],limit:Int = 5) -> [String] {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(400)))
        let now = recognizer.dominantLanguage?.rawValue
        var seen = Set<String>()
        return Array((own + all).filter { $0 != now && seen.insert($0).inserted }.prefix(limit))
    }
}
