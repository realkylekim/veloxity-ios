import Foundation

extension ShieldTokens {
    // Reject unlikely shapes even when a short synthetic context gave them
    // a high score. These checks can veto a span, never invent one.
    private static let auxiliaries:Set<String> = [
        "can","could","do","does","did","would","should","will","has","have","had","was","were","is",
        "est","avez","hat","haben","heeft","kan","zou","zijn","hebt","ist","es","tem","ha"
    ]
    private static let koreanEndings:Set<Character> = Set("다요해에를은는의께색")
    // Keep only the supported part of a BIO run. A short continuation
    // can otherwise swallow a verb or a preposition after a house number.
    static func bounded(_ kind:ShieldKind,_ span:ArraySlice<Token>) -> ArraySlice<Token> {
        guard let first = span.first, span.count > 1 else { return span }
        switch kind {
        case .address:
            if first.feature == "streetEnd" || first.feature == "street",
               let end = span.lastIndex(where:{ $0.feature == "digits" }),
               !span[end...].contains(where:{ ["층","호","호실","階","号室"].contains($0.value) }) {
                return span[...end]
            }
            if first.feature == "digits", let marker = span.firstIndex(where:{ $0.feature == "street" }),
               marker > span.startIndex+1, !span[marker...].contains(where:{ $0.feature == "digits" }) {
                return span[...marker]
            }
        case .organization:
            if auxiliaries.contains(first.value.lowercased()), span.count >= 3, span.last?.feature == "companyEnd" {
                return span.dropFirst()
            }
            if let end = span.lastIndex(where:{ $0.feature == "companyEnd" }), end > span.startIndex {
                return span[...end]
            }
            if first.feature == "companyStart", let stop = span.dropFirst().firstIndex(where:{ ShieldDetector.rtlStops.contains($0.value) }) {
                return span[..<stop]
            }
            if first.feature != "firm", let end = span.lastIndex(where:{ $0.feature == "firm" }) {
                return span[...end]
            }
        case .person:
            if first.feature == "surname", let stop = span.dropFirst(2).firstIndex(where:{
                $0.feature == "grammar" || ["不","拿","要","請","请","正","說","说","剛","刚","去","從","从","把","能","打","寫","写","發","发","值"].contains($0.value)
            }) { return span[..<stop] }
        default: break
        }
        return span
    }

    static func accepts(_ kind:ShieldKind,_ span:ArraySlice<Token>,_ tokens:[Token],score:Double) -> Bool {
        guard let first = span.first, let last = span.last,
              !span.contains(where:{ $0.feature == "product" }) else { return false }
        switch kind {
        case .address:
            guard span.contains(where:{ $0.feature == "digits" }),
                  !span.contains(where:{ $0.value.contains { $0.isSymbol } }) else { return false }
            if first.feature == "streetEnd" {
                return first.value.count >= 3 && last.feature == "digits"
            }
            if first.feature == "street" { return last.feature == "digits" }
            if first.feature == "digits" { return span.contains { $0.feature == "street" } }
            return true
        case .organization:
            guard !auxiliaries.contains(first.value.lowercased()) else { return false }
            // Without case, an unmarked verb after a company is easy to absorb.
            if first.feature == "companyStart", ["hebrew","arabic"].contains(last.feature) {
                guard span.count <= 3 else { return false }
                if let next = tokens[span.endIndex...].first, next.feature == last.feature && !ShieldDetector.rtlStops.contains(next.value) { return false }
            }
            if span.contains(where:{ $0.feature == "firm" }) {
                return first.feature == "firm" || last.feature == "firm"
            }
            return first.feature == "companyStart" || last.feature == "companyEnd" ||
                first.feature == "corporation" || last.feature == "corporation"
        case .person:
            let before = tokens[..<span.startIndex].suffix(3)
            let after = tokens[span.endIndex...].prefix(3)
            if span.count == 1 {
                guard first.feature == "koreanName", !ShieldDetector.koCommon.contains(first.value), let end = first.value.last else { return false }
                return !koreanEndings.contains(end) || after.first?.feature == "title"
            }
            if ShieldDetector.rtlStops.contains(last.value) { return false }
            if first.feature == "given" && span.count == 2 && ["arabic","hebrew","lower","given"].contains(last.feature) {
                if last.feature == "lower" && !ShieldDetector.lowerPair(first.value.lowercased(),last.value.lowercased()) { return false }
                return score >= 0.9
            }
            if first.feature == "arabic" || first.feature == "hebrew" {
                // These scripts have no case distinction. Require local evidence
                // rather than trusting any pair of words after punctuation.
                return span.count == 2 && last.feature == first.feature &&
                    (before.contains { ["personCue","title"].contains($0.feature) } || score >= 0.97)
            }
            if let c = first.value.first, let u = c.unicodeScalars.first, (0x3400...0x9fff).contains(u.value) {
                let japanese = tokens.contains { t in
                    t.value.unicodeScalars.first.map { (0x3040...0x30ff).contains($0.value) } ?? false
                }
                if japanese {
                    let value = span.map(\.value).joined()
                    return (3...5).contains(span.count) && !ShieldDetector.notName.contains(value.last!) &&
                        !["先生","さん","さま","ちゃん","くん","様","氏"].contains(where:value.hasSuffix)
                }
                guard !ShieldDetector.commonHan.contains(span.prefix(2).map(\.value).joined()),
                      !"花方路家季成連连向".contains(c) || before.isEmpty && span.count == 3,
                      first.feature == "surname", (2...3).contains(span.count),
                      !span.contains(where:{ ["commonHan","grammar","firm","digits"].contains($0.feature) }) else { return false }
                // A common family character alone is weak evidence inside prose.
                let boundary = after.isEmpty || after.first?.feature == "grammar" ||
                    ["老師","老师","醫師","医师","先生","小姐","女士"].contains(after.prefix(2).map(\.value).joined()) ||
                    after.first?.value.first?.isPunctuation == true
                if !boundary && score < 0.93 { return false }
                return before.isEmpty || before.last?.feature == "grammar" || before.last?.value.last?.isPunctuation == true ||
                    (boundary && score >= 0.85)
            }
            guard span.count <= 5, ShieldDetector.plausible(first.value.lowercased(),last.value.lowercased()),
                  !span.contains(where:{ $0.feature == "title" }) else { return false }
            if first.value.first?.isLowercase == true || last.value.first?.isLowercase == true {
                return before.contains { ["personCue","title"].contains($0.feature) } && score >= 0.9
            }
            guard first.value.first?.isUppercase == true, last.value.first?.isUppercase == true else { return false }
            // At sentence start a capitalized noun pair can be a greeting or headline.
            return !before.isEmpty || score >= 0.9
        default: return false
        }
    }
}
