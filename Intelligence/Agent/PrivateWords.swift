import Foundation
import NaturalLanguage

/// Keeps personal words from leaving in a search or an address.
struct PrivateWords:Sendable {
    /// What the person typed. Those words are theirs to send.
    var said = ""
    /// What was read from their data in this answer, and what is remembered about them.
    private(set) var held:[String] = []
    private(set) var read = false
    mutating func hold(_ text:String,read:Bool = true) { if !text.isEmpty { held.append(text.lowercased()) }; if read { self.read = true } }

    /// The words that are personal and were not part of the message.
    func leaks(in outgoing:String) -> [String] {
        let text = (outgoing.removingPercentEncoding ?? outgoing).replacingOccurrences(of:"+",with:" "), said = said.lowercased()
        var found = [String]()
        for pattern in [#"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#,#"(?<!\d)\+?\d[\d \-()]{8,}\d(?!\d)"#] {
            var from = text.startIndex
            while let hit = text.range(of:pattern,options:[.regularExpression,.caseInsensitive],range:from..<text.endIndex) { found.append(String(text[hit])); from = hit.upperBound }
        }
        found.removeAll { said.contains($0.lowercased()) }
        guard !held.isEmpty else { return found }
        let tagger = NLTagger(tagSchemes:[.nameType,.lexicalClass])
        tagger.string = text
        tagger.enumerateTags(in:text.startIndex..<text.endIndex,unit:.word,scheme:.nameType,options:[.omitWhitespace,.omitPunctuation]) { tag,range in
            let word = text[range].lowercased(), named = [.personalName,.placeName,.organizationName].contains(tag)
            // After personal data was read, any of its longer words counts. Before that, only names and numbers do.
            let heavy = named || word.contains(where:\.isNumber) && word.count > 3 || read && word.count > (word.unicodeScalars.contains { $0.value > 0x2E80 } ? 1 : 4)
            if heavy, !said.contains(word), held.contains(where:{ $0.contains(word) }), !found.contains(where:{ $0.lowercased() == word }) { found.append(String(text[range])) }
            return true
        }
        return found
    }
}
