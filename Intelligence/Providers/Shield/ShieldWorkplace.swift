import Foundation
import NaturalLanguage

/// Companies that carry no "Ltd" and no "公司": what stands behind "I work at" is one all the same. And the wide net of
/// the strict mode, which rather takes a word too many.
extension ShieldDetector {
    private static let title = #"(\p{Lu}[\p{Latin}\p{M}\d’'&.-]*[\p{Latin}\d](?:\h+(?:(?:de|da|do|di|del|du|des|la|le|van|von|of|the|und|et|y|e|&)\h+){0,2}\p{Lu}[\p{Latin}\p{M}\d’'&.-]*[\p{Latin}\d]){0,3})"#
    private static let workplaces:[NSRegularExpression] = [
        #"(?i:\b(?:work(?:s|ed|ing)?\h+(?:at|for)|jobs?\h+at|employed\h+(?:at|by)|hired\h+by|interview(?:ed)?\h+(?:at|with)|offer\h+from|intern(?:ship|ed)?\h+(?:at|with)|contract\h+with|invoice\h+(?:from|to)|founder\h+of|ceo\h+of|manager\h+at|colleagues?\h+(?:at|from))\h+(?:the\h+)?)"# + title,
        #"(?i:\b(?:arbeite[nt]?|arbeitet|gearbeitet|angestellt|praktikum|job|stelle|vorstellungsgespräch|kunde|kundin|vertrag|rechnung|angebot)\h+(?:bei|von|mit|für)\h+(?:der\h+|dem\h+)?)"# + title,
        #"(?i:\b(?:travaill\p{L}+|embauchée?|stage|salariée?|entretien|contrat|facture|devis)\h+(?:chez|pour|avec|de)\h+)"# + title,
        #"(?i:\b(?:trabaj\p{L}+|empleo|prácticas|entrevista|contrato|factura|trabalh\p{L}+|emprego|estágio|fatura)\h+(?:en|para|con|na|no|com|da|do|de)\h+(?:la\h+|el\h+|a\h+|o\h+)?)"# + title,
        #"(?i:\b(?:lavor\p{L}+|impiego|tirocinio|colloquio|contratto|fattura|preventivo)\h+(?:presso|per|con|da|di|in|alla|al)\h+(?:la\h+|il\h+)?)"# + title,
        #"(?i:\b(?:werk(?:t|en|te)?|baan|stage|sollicitatie(?:gesprek)?|contract|factuur|offerte)\h+(?:bij|voor|met|van)\h+(?:de\h+|het\h+)?)"# + title,
        #"(?:在|於|于|進入|进入|加入)([\p{Han}\p{Latin}\d]{2,14}?)(?:工作|上班|任職|任职|就職|就职|實習|实习|當工程師|当工程师|擔任|担任)"#,
        #"(?:任職於|任职于|就職於|就职于|服務於|服务于|受僱於|受雇于)([\p{Han}\p{Latin}\d]{2,14}?)(?=[，。、！？,.!?\s]|$|擔任|担任|當|当|的)"#,
        #"(?:^|(?<=[、。，\sは]))([\p{Han}\p{Hiragana}\p{Katakana}ー\p{Latin}\d]{2,18}?)(?:で(?:働|勤務|バイト|インターン)|に(?:勤め|勤務|入社|就職|転職)|へ(?:入社|転職))"#,
        #"([가-힣\p{Latin}\d]{2,14})(?:에서\h*(?:일하|일했|일해|근무|인턴)|에\h*(?:다니|다녀|입사|취직|재직|근무))"#,
        #"(?:أعمل|يعمل|تعمل|عملت|نعمل|موظف|موظفة|وظيفة)\h+(?:في|لدى|عند)\h+([\p{Arabic}]{2,20}(?:\h+[\p{Arabic}]{2,20}){0,2})"#,
        #"(?:עובד|עובדת|עובדים|עבדתי|עבד|עבדה|מועסק|מועסקת|משרה)\h+ב([\p{Hebrew}׳״'"-]{2,20}(?:\h+[\p{Hebrew}׳״'"-]{2,20}){0,2})"#
    ].map { try! NSRegularExpression(pattern:$0) }
    /// Places and times one can work at or in, which are nobody's name.
    private static let nowhere = try! NSRegularExpression(pattern:#"^(?:我|你|他|她|這|这|那|哪|家|外|公司|學校|学校|辦公室|办公室|醫院|医院|咖啡|餐廳|餐厅|工廠|工厂|超市|便利商店|便利店|銀行$|银行$|書店$|书店$|圖書館|图书馆|晚|早|週|周|今|明|昨|平日|假日|同一|一|兩|两|海外|國外|国外|會社|会社|自宅|家|在宅|今|ここ|そこ|どこ|病院|学校|カフェ|コンビニ|レストラン|スーパー|工場|銀行$|店$|本屋|東京|大阪|京都|名古屋|福岡|海外|집|회사|여기|거기|어디|학교|병원|카페|식당|편의점|공장|은행$|서울|부산|해외|밖|מהבית|בית|חו|תל|ירושלים|חיפה|البيت|المنزل|شركة$|مكتب$|الخارج|دبي|القاهرة|الرياض|home$|night$|nights$|weekends$)"#,options:.caseInsensitive)
    private static let ends = try! NSRegularExpression(pattern:#"(?:市|縣|县|區|区|省|國|国|州|시|도|家|裡|里|時|时|間|间|天|日|點|点)$"#)

    static func workplaces(_ s:String) -> [Candidate] {
        var result:[Candidate] = []
        for (i,pattern) in workplaces.enumerated() {
            scan(pattern,s) { r,v in
                var range = r
                if i >= 6 {
                    func has(_ rx:NSRegularExpression) -> Bool { rx.firstMatch(in:v,range:NSRange(location:0,length:v.utf16.count)) != nil }
                    guard !has(nowhere), !has(ends) else { return }
                    if i >= 10 {
                        // The sentence goes on where a word is one that names nothing.
                        var length = 0, count = 0
                        v.enumerateSubstrings(in:v.startIndex...,options:.byWords) { word,at,_,stop in
                            guard let word, !rtlStops.contains(word), count == 0 || !["كمهندس","منذ","مع","כבר","מאז","בתור","עם"].contains(word) else { stop = true; return }
                            count += 1; length = v[..<at.upperBound].utf16.count
                        }
                        guard count > 0 else { return }
                        range.length = length
                    }
                } else {
                    let words = v.split(separator:" ").map { $0.lowercased() }
                    guard let first = words.first, !namesNobody(first) || words.count > 1 && !words.allSatisfy(namesNobody) else { return }
                }
                result.append(Candidate(hit:Hit(kind:.organization,range:range),strength:i < 6 ? 72 : i < 10 ? 85 : 79))
            }
        }
        return result
    }

    private static let word = try! NSRegularExpression(pattern:#"(?<![\p{L}\d@#/._-])\p{Lu}[\p{Latin}\p{Cyrillic}\p{Greek}\p{M}\d’'&-]*[\p{L}\d](?![\p{L}\d@/_])"#)
    /// Every capitalised word a dictionary doesn't know, and in languages that write only names that way every one that
    /// doesn't begin a sentence.
    static func wide(_ s:String) -> [Candidate] {
        let ns = s as NSString
        let found = word.matches(in:s,range:NSRange(location:0,length:ns.length)).map(\.range)
        guard !found.isEmpty else { return [] }
        let language = NLLanguageRecognizer.dominantLanguage(for:s) ?? .english
        let nouns = language == .german, known = NLTagger.availableTagSchemes(for:.word,language:language).contains(.lemma)
        let tagger = NLTagger(tagSchemes:[.lemma]); tagger.string = s
        if known { tagger.setLanguage(language,range:s.startIndex..<s.endIndex) }
        func stranger(_ r:NSRange) -> Bool {
            guard known, let at = Range(r,in:s) else { return false }
            return tagger.tag(at:at.lowerBound,unit:.word,scheme:.lemma).0?.rawValue.isEmpty ?? true
        }
        var result:[Candidate] = [], last:NSRange?
        for r in found {
            let raw = ns.substring(with:r), lower = raw.lowercased()
            let before = ns.substring(with:NSRange(location:max(0,r.location-3),length:min(3,r.location))).trimmingCharacters(in:.whitespaces)
            let opens = before.isEmpty || ".!?:\n•-“\"„«".contains(before.last ?? " ")
            // Shouting and short forms: API, PDF, USA.
            let letters = raw.filter(\.isLetter)
            guard letters.count > 1, !(letters.count <= 5 && letters == letters.uppercased()), !namesNobody(lower) else { continue }
            guard nouns || opens ? stranger(r) : true else { continue }
            if let l = last, NSMaxRange(l) + 1 == r.location, ns.character(at:NSMaxRange(l)) == 32 {
                let both = NSRange(location:l.location,length:NSMaxRange(r)-l.location)
                result[result.count-1] = Candidate(hit:Hit(kind:.person,range:both),strength:52); last = both
            } else {
                result.append(Candidate(hit:Hit(kind:.project,range:r),strength:52)); last = r
            }
        }
        return result
    }
}
