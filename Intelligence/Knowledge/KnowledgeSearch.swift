import Foundation
import NaturalLanguage

/// Finds articles for a question. Titles come first because people name what they ask about; then the full text where
/// there is an index; then everything is put in order by what the articles really say.
enum KnowledgeSearch {
    struct Hit:Sendable,Equatable {
        let library:KnowledgeLibrary
        let path:String, title:String
        var lead:String
        var score:Double
    }

    private struct Lookup:Sendable {
        var keys:[String]
        var titles:[(forms:[String],weight:Double)]
        var search:[String]
        var sense:Sense?
    }

    static func find(_ question:String,in libraries:[KnowledgeLibrary],most:Int = 6,cache:RetrievalCache = RetrievalCache()) async -> [Hit] {
        guard most > 0, !libraries.isEmpty, !Task.isCancelled else { return [] }
        let keys = Passages.keys(question)
        guard !keys.isEmpty else { return [] }
        let names = names(question)
        let titles = names.map { (spellings($0),Double(Passages.keys($0).count) / Double(keys.count)) }
        let search = keys + names.filter { $0.count > 2 && !keys.contains($0.lowercased()) }.prefix(6)
        let lookup = Lookup(keys:keys,titles:titles,search:search,sense:await Meaning.shared.vector(question,cache:cache))
        return await withTaskGroup(of:[Hit].self) { group in
            for library in libraries.prefix(8) { group.addTask { await one(lookup,library,most:most,cache:cache) } }
            var all = [Hit]()
            for await hits in group { all += hits }
            return Array(all.sorted { $0.score > $1.score }.prefix(most))
        }
    }
    /// Runs of words from the question that could be the name of something, longest first.
    static func names(_ question:String) -> [String] {
        let tokens = NLTokenizer(unit:.word)
        tokens.string = question
        var words = [(text:String,at:Range<String.Index>)]()
        tokens.enumerateTokens(in:question.startIndex..<question.endIndex) { range,_ in words.append((String(question[range]),range)); return words.count < 40 }
        var out = [String]()
        for size in stride(from:min(6,words.count),through:1,by:-1) {
            for start in 0...(words.count - size) {
                let piece = words[start..<(start + size)], text = String(question[piece.first!.at.lowerBound..<piece.last!.at.upperBound])
                if Passages.keys(text).isEmpty || (size == 1 && text.count < 2) { continue }
                if !out.contains(text) { out.append(text) }
            }
        }
        return out
    }
    /// The ways a title may be written.
    private static func spellings(_ name:String) -> [String] {
        let lower = name.lowercased(), first = lower.prefix(1).uppercased() + lower.dropFirst()
        var out = [name,name.prefix(1).uppercased() + name.dropFirst(),first,name.capitalized]
        // One of something is filed under the thing itself.
        if first.hasSuffix("s"), first.count > 4 { out.append(String(first.dropLast())) }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    private static func one(_ lookup:Lookup,_ library:KnowledgeLibrary,most:Int,cache:RetrievalCache) async -> [Hit] {
        guard !Task.isCancelled, let archive = try? KnowledgeShelf.shared.archive(library) else { return [] }
        let keys = lookup.keys
        var found:[String:(entry:ZIMArchive.Entry,score:Double)] = [:]
        func add(_ entry:ZIMArchive.Entry,_ score:Double) {
            guard let real = try? archive.resolve(entry), archive.isText(real), real.space == archive.article else { return }
            if (found[real.path]?.score ?? -1) < score { found[real.path] = (real,score) }
        }
        for (forms,weight) in lookup.titles {
            if Task.isCancelled { return [] }
            for text in forms {
                for path in Set([text.replacingOccurrences(of:" ",with:"_"),text]) { if let entry = archive.article(path) { add(entry,3 + 5 * weight) } }
            }
            // Titles that only begin like it, when there are few of the exact ones.
            if found.count < 12, let name = forms.first, name.count > 2 { for text in forms.prefix(3) { for entry in archive.titled(text,most:4) { add(entry,1 + 3 * weight - Double(entry.title.count - text.count) * 0.03) } } }
        }
        for (place,row) in await KnowledgeIndex.shared.search(lookup.search,in:library.id,most:12).enumerated() { if let entry = archive.article(row.path) { add(entry,3.2 - Double(place) * 0.15) } }
        var hits = [Hit](), texts = [String]()
        for item in found.values.sorted(by:{ $0.score > $1.score }).prefix(14) {
            guard !Task.isCancelled, let data = try? archive.content(item.entry) else { continue }
            let text = ArticleText(data,links:0), prose = text.parts.filter { !$0.hasPrefix("#") && !$0.hasPrefix("|") && $0.count > 40 }
            guard let lead = prose.first ?? text.parts.first(where:{ !$0.hasPrefix("#") }) else { continue }
            let bag = Set(Passages.terms(item.entry.title + " " + prose.prefix(30).joined(separator:" ")))
            var score = item.score + 4 * Double(keys.filter(bag.contains).count) / Double(keys.count)
            if lookup.sense != nil { texts.append(item.entry.title + ". " + lead) }
            // A page that only lists other pages answers nothing.
            if lead.contains("may refer to") || lead.contains("可以指") || lead.contains("可以指") { score -= 4 }
            hits.append(Hit(library:library,path:item.entry.path,title:item.entry.title,lead:String(lead.prefix(320)),score:score))
        }
        if let asked = lookup.sense {
            let vectors = await Meaning.shared.vectors(texts,cache:cache)
            for (index,vector) in vectors.enumerated() {
                if let vector { hits[index].score += 3 * max(0,vector.near(asked) - 0.4) }
            }
        }
        guard !Task.isCancelled else { return [] }
        return Array(hits.sorted { $0.score > $1.score }.prefix(most))
    }

    static func read(_ library:KnowledgeLibrary,_ path:String) throws -> (title:String,path:String,text:ArticleText) {
        let archive = try KnowledgeShelf.shared.archive(library)
        guard let entry = archive.article(path) ?? archive.article(path.replacingOccurrences(of:" ",with:"_")) else { throw AgentProblem("There is no such article in this library.") }
        let real = try archive.resolve(entry), text = ArticleText(try archive.content(real))
        guard !text.parts.isEmpty else { throw AgentProblem("The article has no text.") }
        return (real.title,real.path,text)
    }
    /// The articles this one links to, that the library really has.
    static func related(_ library:KnowledgeLibrary,_ path:String,most:Int = 12) throws -> [(title:String,path:String)] {
        let archive = try KnowledgeShelf.shared.archive(library), (_,from,text) = try read(library,path)
        var seen = Set([from]), out = [(String,String)]()
        for link in text.links {
            let clean = link.split(separator:"#").first.map(String.init) ?? link
            let whole = clean.hasPrefix("../") || clean.hasPrefix("./") ? String(clean.drop { $0 == "." || $0 == "/" }) : clean
            guard let entry = archive.article(whole).flatMap({ try? archive.resolve($0) }), archive.isText(entry), entry.space == archive.article, seen.insert(entry.path).inserted else { continue }
            out.append((entry.title,entry.path))
            if out.count >= most { break }
        }
        return out
    }
}
