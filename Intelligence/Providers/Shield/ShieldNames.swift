import Foundation
import NaturalLanguage

extension ShieldDetector {
    private static let publicNames = [
        "Albert Einstein","Haruki Murakami","Marie Curie","Isaac Newton","Ada Lovelace","Alan Turing","Taylor Swift",
        "Apple","Microsoft","Google","Amazon","OpenAI","Meta","Tesla","NVIDIA","ChatGPT","iPhone","macOS","Swift",
        "愛因斯坦","爱因斯坦","牛顿","村上春樹","苹果","蘋果","OpenAI API"
    ]
    private static let places:Set<String> = [
        "paris","london","new york","tokyo","taipei","beijing","shanghai","berlin","roma","madrid","amsterdam","são paulo",
        "france","japan","germany","italia","españa","nederland","brasil","china","taiwan","united states","canada","australia",
        "北京","東京","台北","臺北","臺南","日本","中国","台灣","서울","한국","القاهرة","مصر","ירושלים"
    ]
    private static let contexts:[(ShieldKind,NSRegularExpression)] = ([
        (.person,#"(?i:\b(?:mr|ms|mrs|dr|herr|frau|m|mme|mlle|monsieur|madame|sig|sig\.ra|sr|sra|señor|señora|signor|signora|dhr|mevr|meneer|mevrouw|doutor|dott|dra|don|doña|miss|prof)\.?\h+|(?:my (?:name is|friend|boss|daughter|son|wife|husband|colleague|doctor)|i am|i'm|patient|name|je m'appelle|ma fille|ich heiße|meine tochter|me llamo|mi hija|mi chiamo|mia figlia|meu nome é|minha filha|ik heet|mijn (?:dochter|vriend))[: ]+)((?:(?:van|von|de|der|den|del|da|dos) +){0,2}\p{Lu}[\p{Latin}’'-]+(?:(?: +(?:van|von|de|der|den|del|da|dos)){0,2} +\p{Lu}[\p{Latin}’'-]+){0,2})"#),
        (.person,#"(?:我叫|我是|姓名[：: ]*|我(?:的)?(?:朋友|女兒|女儿|同事|老板|老闆)|私は)([\p{Han}]{2,4}?)(?=です|明|要|在|[，。！？、\s]|$)"#),
        (.organization,#"(?i:i work (?:at|for)|company:|je travaille chez|ich arbeite bei|trabajo en|lavoro presso|trabalho na|ik werk bij) +(\p{Lu}\p{L}+(?: +\p{Lu}\p{L}+){0,2})"#),
        (.organization,#"(?:أعمل في|אני עובד בחברת) +([\p{Arabic}\p{Hebrew} ]+)"#),
        (.project,#"(?i)(?:project(?: is| name| heet)?|專案叫|项目叫|案件名は|프로젝트 이름은|projet s'appelle|projekt heißt|proyecto se llama|progetto si chiama|projeto se chama|project heet|اسم مشروعي|שם הפרויקט שלי)[:： ]*([\p{L}\d_-]{2,30})(?:です)?"#)
    ] as [(ShieldKind,String)]).map { ($0.0,try! NSRegularExpression(pattern:$0.1)) }

    static func names(_ s:String,full:Bool,add:(ShieldKind,NSRange,Int)->Void) {
        var latin = false, east = false, semitic = false
        for c in s.unicodeScalars {
            switch c.value {
            case 65...90,97...122,192...591: latin = true
            case 0x590...0x8ff: semitic = true
            case 0x3040...0xd7af,0x20000...0x323af: east = true
            default: break
            }
        }
        if latin { western(s,add) }
        if east { eastern(s,add) }
        if semitic { rtl(s,add) }
        for item in contexts {
            scan(item.1,s) { r,v in
                var range = r
                if ["先生","小姐","老師","老师","女士","醫師","医师"].contains(where:v.hasSuffix) { return }
                if v.hasSuffix("です") || v.hasSuffix("이야") { range.length -= 2 }
                add(item.0,range,80)
            }
        }
        if full {
            for (i,name) in publicNames.enumerated() {
                let r = (s as NSString).range(of:name,options:.caseInsensitive)
                if r.location != NSNotFound { add(i < 6 ? .person : .organization,r,56) }
            }
        }
        if latin {
            for h in ShieldTagger.systemNames(s) { add(h.kind,NSRange(h.range),50) }
        }
    }
    private static let knownPublic = Set(publicNames.map { $0.lowercased() })
    private static let privateCue = try! NSRegularExpression(pattern:#"@|\d{3}[- ]?\d{3}|\b(my|me|our|i|friend|boss|daughter|patient)\b|我|私"#)
    private static let publicCue = try! NSRegularExpression(pattern:#"who (?:is|was)|books by|stock|api|誰是|谁是|とは|qui est|biography"#)
    static func isPrivate(_ h:Hit,_ ns:NSString,_ value:String,_ strength:Int) -> Bool {
        let r = NSRange(h.range), prefix = before(r,ns,40), end = NSMaxRange(r)
        let near = prefix + " " + ns.substring(with:NSRange(location:end,length:min(48,ns.length-end))).lowercased()
        if places.contains(value) { return false }
        if strength <= 50 {
            let first = value.split(separator:" ").first ?? ""
            if ["der","die","das","den","dem","mein","meine","unser","ihre","im","ich","wir","bitte","meu","minha",
                "vivo","moro","anote","el","la","le","il","lo","the","this","my","mac","use","send","call","reply",
                "please","de","het","mi","ma","mon","open","compare","find","what","who","how"].contains(first) { return false }
        }
        var score = strength >= 80 ? 5 : strength >= 50 ? 2 : 1
        if privateCue.firstMatch(in:near,range:NSRange(location:0,length:near.utf16.count)) != nil { score += 4 }
        if knownPublic.contains(value) { score -= 4 }
        if prefix.hasSuffix("about ") || publicCue.firstMatch(in:near,range:NSRange(location:0,length:near.utf16.count)) != nil { score -= 5 }
        if value.contains(" "), value.split(separator:" ").count == 2, strength == 44 { score += 1 }
        return score >= 2
    }

    // Only literals and comments are prose in source code. Keep quoted dictionary keys byte-for-byte.
    static func protectedCode(_ text:String) -> IndexSet {
        var result = IndexSet()
        let source = text as NSString
        if text.contains("\"") || text.contains("'") {
            scan(keys,text) { r,_ in result.insert(integersIn:r.location..<NSMaxRange(r)) }
        }
        let trimmed = text.drop(while:\.isWhitespace)
        if (trimmed.first == "{" || trimmed.first == "["), AIJSON(text) != nil {
            var syntax = IndexSet(integersIn:0..<source.length)
            scan(quoted,text) { r,_ in
                syntax.remove(integersIn:(r.location+1)..<(NSMaxRange(r)-1))
            }
            return syntax.union(result)
        }
        var fenced = false
        source.enumerateSubstrings(in:NSRange(location:0,length:source.length),options:.byLines) { line,r,_,_ in
            guard let line else { return }
            if line.trimmingCharacters(in:.whitespaces).hasPrefix("\u{60}\u{60}\u{60}") { fenced.toggle(); return }
            guard fenced || code.firstMatch(in:line,range:NSRange(location:0,length:r.length)) != nil else { return }
            result.insert(integersIn:r.location..<NSMaxRange(r))
            scan(literals,line) { x,_ in
                let start = r.location+x.location
                if keys.firstMatch(in:line,options:.anchored,range:NSRange(location:x.location,length:r.length-x.location)) == nil {
                    result.remove(integersIn:start..<(start+x.length))
                }
            }
        }
        return result
    }
    private static let quoted = try! NSRegularExpression(pattern:#""(?:\\.|[^"\\])*""#)
    private static let keys = try! NSRegularExpression(pattern:#"(?:"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')\s*:"#)
    private static let literals = try! NSRegularExpression(pattern:#""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|//.*|#.*|/\*.*?\*/"#)
    private static let code = try! NSRegularExpression(pattern:#"^\s*(?:(?:let|var|const|func|def|class|import|return|function|struct)\s|[A-Za-z_]\w*\s*=\s*["']|[a-z_]\w*\()"#)
}
