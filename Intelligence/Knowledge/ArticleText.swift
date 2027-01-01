import Foundation

/// Turns an article into the same kind of parts a web page is read as, without loading it anywhere.
struct ArticleText {
    var title = ""
    var parts:[String] = []
    /// Where it links to, in the order of the text.
    var links:[String] = []

    private static let hidden:Set<String> = ["script","style","noscript","template","svg","nav","footer","form","button","head"]
    private static let blocks:Set<String> = ["p","div","li","dd","dt","blockquote","figcaption","caption","section","article","details","summary","h1","h2","h3","h4","h5","h6","table","ul","ol","dl","pre","br","hr","main","figure"]
    private static let single:Set<String> = ["br","hr","img","meta","link","input","source","wbr","area","col","embed","track","base","param"]
    private static let junk = #/navbox|reflist|mw-editsection|noprint|reference\b|metadata|sidebar|hatnote|mw-jump|toc\b|mw-empty|infobox-below|ambox|catlinks/#

    init(_ data:Data,links most:Int = 80) { self.init(String(decoding:data,as:UTF8.self),links:most) }
    init(_ html:String,links most:Int = 80) {
        let text = Array(html.utf8)
        var at = 0, skip:[String] = [], line = [UInt8](), row:[String]?, rows = [[String]](), depth = 0, heading = 0, item = false, inTitle = false
        var seen = Set<String>()
        func flush(_ out:inout [String]) {
            let words = Self.clean(line)
            line.removeAll(keepingCapacity:true)
            guard !words.isEmpty else { return }
            if depth > 0 { if row != nil { row![row!.count - 1] += (row!.last!.isEmpty ? "" : " ") + words } else { out.append(words) } }
            else if heading > 0 { out.append(String(repeating:"#",count:heading) + " " + words) }
            else { out.append((item ? "- " : "") + words) }
            item = false
        }
        var out = [String]()
        while at < text.count {
            guard text[at] == UInt8(ascii:"<") else {
                let end = text[at...].firstIndex(of:UInt8(ascii:"<")) ?? text.count
                if inTitle { title += Self.clean(Array(text[at..<end])) } else if skip.isEmpty { line += text[at..<end] }
                at = end
                continue
            }
            if text[at...].starts(with:"<!--".utf8) {
                var end = at + 4
                while end + 2 < text.count, !(text[end] == 45 && text[end + 1] == 45 && text[end + 2] == 62) { end += 1 }
                at = min(text.count,end + 3)
                continue
            }
            // A > inside quotes does not end the tag.
            var end = at + 1, quote:UInt8 = 0
            while end < text.count { let c = text[end]; if quote != 0 { if c == quote { quote = 0 } } else if c == 34 || c == 39 { quote = c } else if c == 62 { break }; end += 1 }
            let tag = String(decoding:text[(at + 1)..<min(end,text.count)],as:UTF8.self), close = tag.hasPrefix("/")
            at = min(text.count,end + 1)
            let name = String((close ? tag.dropFirst() : tag[...]).prefix { $0.isLetter || $0.isNumber }).lowercased()
            guard !name.isEmpty else { continue }
            if name == "title" { inTitle = !close; continue }
            if let last = skip.last {
                if name == last { if close { skip.removeLast() } else if !Self.single.contains(name), !tag.hasSuffix("/") { skip.append(name) } }
                continue
            }
            if !close, !Self.single.contains(name), !tag.hasSuffix("/") {
                if Self.hidden.contains(name) || Self.value("class",in:tag).map({ $0.contains(Self.junk) }) == true || tag.contains("display:none") || Self.value("role",in:tag) == "navigation" { if name == "head" { continue }; skip.append(name); continue }
            }
            if Self.blocks.contains(name) || ["tr","td","th"].contains(name) { flush(&out) }
            switch name {
            case "h1","h2","h3","h4","h5","h6": heading = close ? 0 : Int(name.dropFirst()) ?? 2
            case "li": item = !close
            case "table":
                if close {
                    depth = max(0,depth - 1)
                    if depth == 0 { if rows.count > 1 { out.append(rows.prefix(80).map { "| " + $0.map { $0.replacingOccurrences(of:"|",with:"/") }.joined(separator:" | ") + " |" }.joined(separator:"\n")) } else if let only = rows.first { out += only.filter { !$0.isEmpty } }; rows = [] ; row = nil }
                } else { depth += 1 }
            case "tr": if close || row != nil { if let row, row.contains(where:{ !$0.isEmpty }), depth == 1 { rows.append(row.filter { !$0.isEmpty }) }; row = nil }; if !close { row = depth > 0 ? [""] : nil }
            case "td","th": if !close, depth > 0 { row = (row ?? []) + [""] }
            case "a": if !close, links.count < most, let to = Self.value("href",in:tag), !to.hasPrefix("#"), !to.contains("://"), !to.hasPrefix("mailto"), seen.insert(to).inserted { links.append(to) }
            case "img": if let words = Self.value("alt",in:tag), words.count > 24, depth == 0 { line += Array(" (Picture: \(words)) ".utf8) }
            case "br": line.append(32)
            default: break
            }
        }
        flush(&out)
        parts = out.filter { $0.count > 1 && $0 != "- " }
    }
    private static func value(_ name:String,in tag:String) -> String? {
        guard let at = tag.range(of:name + "=",options:.caseInsensitive), at.upperBound < tag.endIndex else { return nil }
        let rest = tag[at.upperBound...], quote = rest.first!
        if quote == "\"" || quote == "'" { return decoded(String(rest.dropFirst().prefix { $0 != quote })) }
        return String(rest.prefix { !$0.isWhitespace })
    }
    private static func clean(_ bytes:[UInt8]) -> String {
        decoded(String(decoding:bytes,as:UTF8.self)).split(whereSeparator:{ $0.isWhitespace || $0 == "\u{200B}" }).joined(separator:" ")
            .replacingOccurrences(of:#"\s*\[\d{1,3}\]"#,with:"",options:.regularExpression)
    }
    private static let names = ["amp":"&","lt":"<","gt":">","quot":"\"","apos":"'","nbsp":" ","ndash":"–","mdash":"—","hellip":"…","lsquo":"‘","rsquo":"’","ldquo":"“","rdquo":"”","times":"×","deg":"°","middot":"·","minus":"−","thinsp":" "]
    static func decoded(_ text:String) -> String {
        guard text.contains("&") else { return text }
        var out = "", rest = text[...]
        while let at = rest.firstIndex(of:"&") {
            out += rest[..<at]
            rest = rest[at...]
            guard let end = rest.prefix(12).firstIndex(of:";") else { out += "&"; rest = rest.dropFirst(); continue }
            let name = rest[rest.index(after:at)..<end]
            let made = names[String(name)] ?? (name.hasPrefix("#x") || name.hasPrefix("#X") ? UInt32(name.dropFirst(2),radix:16) : name.hasPrefix("#") ? UInt32(name.dropFirst()) : nil).flatMap(UnicodeScalar.init).map(String.init)
            out += made ?? String(rest[at...end])
            rest = rest[rest.index(after:end)...]
        }
        return out + rest
    }
}
