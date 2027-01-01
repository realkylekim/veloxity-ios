import Foundation
import NaturalLanguage

/// What was really read for one answer. Only things on this desk have a number, so only they can be cited.
@MainActor final class EvidenceDesk {
    struct Evidence { var source:TurnSource; var parts:[String] }
    struct Option { var title:String; var result:(BrowserAgent.Result,BrowserPage)?; var article:(KnowledgeLibrary,String)? }
    /// Owned by this answer alone, including in a temporary conversation.
    nonisolated let retrieval = RetrievalCache()
    let question:String
    private(set) var read:[Evidence] = []
    private var options:[String:Option] = [:]
    private var offers:[String:String] = [:]
    private var webCount = 0, bookCount = 0
    /// Questions still to answer, set by a plan.
    var plan:[(question:String,done:Bool)] = []
    init(_ question:String) { self.question = question }

    func offer(_ result:BrowserAgent.Result,on page:BrowserPage) -> String {
        let key = ResearchGoal.address(result.href) ?? result.href
        if let known = offers[key] { return known }
        webCount += 1
        offers[key] = "r\(webCount)"
        options["r\(webCount)"] = Option(title:result.title,result:(result,page))
        return "r\(webCount)"
    }
    func offer(_ library:KnowledgeLibrary,_ path:String,_ title:String) -> String {
        if let known = options.first(where:{ $0.value.article?.0.id == library.id && $0.value.article?.1 == path }) { return known.key }
        bookCount += 1
        options["k\(bookCount)"] = Option(title:title,article:(library,path))
        return "k\(bookCount)"
    }
    func option(_ id:String) -> Option? { options[id.trimmingCharacters(in:CharacterSet(charactersIn:"[] ")).lowercased()] }

    func keep(_ page:PageReading,passage:String) -> TurnSource {
        let place = page.url.absoluteString
        return keep(TurnSource(id:0,kind:.web,title:page.title.isEmpty ? page.url.host() ?? place : page.title,origin:page.site.isEmpty ? page.url.host() ?? "" : page.site,place:place,language:page.language,passage:String(passage.prefix(600)),published:page.published.isEmpty ? page.changed : page.published,primary:page.primary),page.parts)
    }
    func keep(_ library:KnowledgeLibrary,_ path:String,_ title:String,_ parts:[String],passage:String) -> TurnSource {
        keep(TurnSource(id:0,kind:.library,title:title,origin:library.title,place:path,library:library.id.uuidString,language:library.languageName,edition:library.edition,passage:String(passage.prefix(600))),parts)
    }
    private func keep(_ source:TurnSource,_ parts:[String]) -> TurnSource {
        // A canonical URL is only a lookup key. Keep the exact address and
        // current passage that were actually read for every citation.
        func identity(_ source:TurnSource) -> String {
            source.library == nil ? ResearchGoal.address(source.place) ?? source.place : source.place
        }
        let place = identity(source)
        if let at = read.firstIndex(where:{ $0.source.library == source.library && identity($0.source) == place }) {
            let id = read[at].source.id
            read[at].source = source; read[at].source.id = id
            read[at].parts = parts
            return read[at].source
        }
        var source = source
        source.id = read.count + 1
        read.append(Evidence(source:source,parts:parts))
        return source
    }
    /// How a source is introduced to the model.
    nonisolated static func head(_ source:TurnSource) -> String {
        switch source.kind {
        case .library: "Source [\(source.id)] (offline library): \(source.title) — \(source.origin), \(source.language), edition \(source.edition)"
        case .web: "Source [\(source.id)] (web\(source.primary ? ", first-hand" : ", may repeat others")): \(source.title) — \(source.origin)" + (source.published.isEmpty ? ", no date given" : ", dated \(source.published)") + ", read \(AgentClock.text(source.read,day:true))"
        }
    }

    struct Match { let source:TurnSource, text:String, score:Double, numbers:Bool }
    /// The passages that speak about a statement, best first. `numbers` tells whether the figures in it appear there.
    func passages(for claim:String,most:Int) async -> [Match] {
        let workload = ComputeResourceCoordinator.shared.begin(.retrieval)
        defer { withExtendedLifetime(workload) {} }
        let figures = Citations.figures(claim)
        var out = [Match]()
        for item in read {
            for hit in await Passages.rank(item.parts.filter { !$0.hasPrefix("# ") },for:claim,most:2,cache:retrieval) where hit.score > 0.8 {
                out.append(Match(source:item.source,text:String(hit.text.prefix(500)),score:hit.score,numbers:figures.isSubset(of:Citations.figures(hit.text))))
            }
        }
        return Array(out.sorted { $0.score > $1.score }.prefix(most))
    }
}

/// The numbers in square brackets, and what stands behind them.
enum Citations {
    static func figures(_ text:String) -> Set<String> {
        Set(text.matches(of:/\d[\d,.\u{00A0}\u{202F}]*\d|\d/).map { String($0.0).filter(\.isNumber) }.filter { $0.count > 1 })
    }
    private static let mark = #/\s?[\[【](?:source |來源|来源)?(\d{1,2}(?:\s?[,，、]\s?\d{1,2})*)[\]】]/#
    static func used(in text:String) -> [Int] {
        var seen = [Int]()
        for match in text.matches(of:mark) { for id in match.1.split(whereSeparator:{ !$0.isNumber }).compactMap({ Int($0) }) where !seen.contains(id) { seen.append(id) } }
        return seen
    }
    /// Removes numbers that stand for nothing that was read, and gives sentences that repeat a passage their number.
    static func settle(_ text:String,_ sources:[TurnSource]) -> String {
        guard !sources.isEmpty else { return text }
        let known = Set(sources.map(\.id))
        var code = false
        return text.components(separatedBy:"\n").map { line in
            if line.hasPrefix("```") { code.toggle(); return line }
            if code { return line }
            let checked = line.replacing(mark) { match in
                let ids = match.1.split(whereSeparator:{ !$0.isNumber }).compactMap { Int($0) }.filter(known.contains)
                return ids.map { "[\($0)]" }.joined()
            }
            guard line.count > 24, !line.hasPrefix("#") else { return checked }
            return sentences(checked).map { sentence -> String in
                guard used(in:sentence).isEmpty, sentence.count > 18, !sentence.hasSuffix("?"), !sentence.hasSuffix("？"), let id = support(sentence,sources) else { return sentence }
                let end = sentence.lastIndex { !$0.isWhitespace && !".。!！".contains($0) } ?? sentence.startIndex
                return sentence[...end] + "[\(id)]" + sentence[sentence.index(after:end)...]
            }.joined()
        }.joined(separator:"\n")
    }
    private static func sentences(_ text:String) -> [String] {
        let cut = NLTokenizer(unit:.sentence)
        cut.string = text
        return cut.tokens(for:text.startIndex..<text.endIndex).map { String(text[$0]) }
    }
    /// A sentence is only given a number when most of its words, and all of its figures, stand in one passage.
    static func support(_ sentence:String,_ sources:[TurnSource]) -> Int? {
        let keys = Set(Passages.keys(sentence)), figures = figures(sentence)
        guard keys.count > 3 else { return nil }
        let best = sources.map { source -> (Int,Double) in
            let bag = Set(Passages.terms(source.title + " " + source.passage))
            guard figures.isSubset(of:Self.figures(source.passage)) else { return (source.id,0) }
            return (source.id,Double(keys.filter(bag.contains).count) / Double(keys.count))
        }.max { $0.1 < $1.1 }
        return best.flatMap { $0.1 >= 0.6 ? $0.0 : nil }
    }
    static func plain(_ text:String) -> String { text.replacing(mark) { _ in "" } }
}
