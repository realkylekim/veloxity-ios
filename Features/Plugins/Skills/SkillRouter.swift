import Foundation

/// Decides which installed skills a request needs. Reading all of them for
/// every message costs a small model most of its context, and its battery.
enum SkillRouter {
    struct Skill:Equatable { var name:String; var about:String; var body:String }
    /// Short house rules always fit. Longer documents have to earn their place.
    static let small = 420

    static func field(_ key:String,in body:String) -> String? {
        let lines = body.replacingOccurrences(of:"\r\n",with:"\n").trimmingCharacters(in:.whitespacesAndNewlines).components(separatedBy:"\n")
        guard lines.first == "---" else { return nil }
        let quotes = CharacterSet.whitespaces.union(CharacterSet(charactersIn:"'\""))
        for (index,line) in lines.enumerated().dropFirst() {
            if line.trimmingCharacters(in:.whitespaces) == "---" { return nil }
            guard line.lowercased().hasPrefix(key + ":") else { continue }
            let value = String(line.dropFirst(key.count + 1)).trimmingCharacters(in:.whitespaces)
            guard value.isEmpty || value.hasPrefix(">") || value.hasPrefix("|") else { return value.trimmingCharacters(in:quotes) }
            // A folded value goes on over the indented lines below it.
            let more = lines.dropFirst(index + 1).prefix { $0.hasPrefix(" ") || $0.hasPrefix("\t") }
            return more.map { $0.trimmingCharacters(in:.whitespaces) }.joined(separator:" ").trimmingCharacters(in:quotes)
        }
        return nil
    }
    /// The instructions without the lines that only describe them.
    static func core(_ body:String) -> String {
        let text = body.replacingOccurrences(of:"\r\n",with:"\n").trimmingCharacters(in:.whitespacesAndNewlines)
        guard text.hasPrefix("---\n"), let end = text.dropFirst(3).range(of:"\n---") else { return text }
        return text[end.upperBound...].trimmingCharacters(in:.whitespacesAndNewlines)
    }
    /// One line for a list.
    static func summary(_ body:String) -> String {
        let text = (field("description",in:body) ?? core(body)).replacingOccurrences(of:"\n",with:" ")
        return text.count > 150 ? String(text.prefix(149)) + "…" : text
    }

    static func choose(_ skills:[Skill],for request:String,room:Int) -> [String] {
        let all:[(Skill,String)] = skills.map { ($0,core($0.body)) }.filter { !$0.1.isEmpty }
        var left = room, chosen:[Int:String] = [:]
        for (index,item) in all.enumerated() where item.1.count <= small && item.1.count <= left {
            chosen[index] = item.1
            left -= item.1.count
        }
        var ranked:[(index:Int,score:Int)] = []
        for index in all.indices where chosen[index] == nil {
            let score = score(all[index].0,request)
            if score > 0 { ranked.append((index,score)) }
        }
        ranked.sort { a,b in a.score == b.score ? a.index < b.index : a.score > b.score }
        // Two long documents at once leave no room for the conversation.
        for (index,_) in ranked.prefix(2) where left >= small {
            let text = all[index].1
            chosen[index] = text.count <= left ? text : clip(text,left)
            left -= min(left,text.count)
        }
        return all.indices.compactMap { chosen[$0] }
    }
    static func score(_ skill:Skill,_ request:String) -> Int {
        let asked = terms(request)
        guard !asked.isEmpty else { return 0 }
        let name = skill.name.lowercased().replacingOccurrences(of:"-",with:" ")
        if name.count > 2, request.lowercased().replacingOccurrences(of:"-",with:" ").contains(name) { return 100 }
        // A name says more about a skill than its description does.
        let near = asked.intersection(terms(name)).count
        let far = asked.intersection(terms(skill.about)).count
        return near * 4 + (far > 1 || near > 0 ? far : 0)
    }
    /// Cuts at the end of a paragraph, so no instruction stops half way.
    private static func clip(_ text:String,_ room:Int) -> String {
        let head = String(text.prefix(room))
        guard let end = head.range(of:"\n\n",options:.backwards), head.distance(from:head.startIndex,to:end.lowerBound) > room / 2 else { return head }
        return String(head[..<end.lowerBound])
    }
    private static let idle = Set("the and for with when use user users wants this that from your you how what why are can its any not into which about them their asks ask have has will should would please help make need just some also our out was did does".split(separator:" ").map(String.init))
    static func terms(_ text:String) -> Set<String> {
        var result = Set<String>()
        text.enumerateSubstrings(in:text.startIndex...,options:[.byWords,.localized]) { word,_,_,_ in
            guard var word = word?.lowercased() else { return }
            let han = ConversationTitles.han(word)
            guard word.count > (han ? 1 : 2), !idle.contains(word) else { return }
            if !han, word.count > 4 {
                for tail in ["ing","ed","es","s"] where word.hasSuffix(tail) && word.count - tail.count > 3 { word.removeLast(tail.count); break }
            }
            result.insert(word)
        }
        return result
    }
}
