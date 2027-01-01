import Foundation

struct AIBuilderYAML {
    private struct Row {
        let indent:Int, raw:String, text:String
    }
    private static let invalid = AIFault(.setup,"Unsupported or malformed YAML.")
    private var rows:[Row] = [], i = 0
    init(_ text:String) throws {
        guard text.utf8.count < 4 << 20 else { throw AIBuilderHTTP.large }
        for raw in text.replacingOccurrences(of:"\r\n",with:"\n").components(separatedBy:"\n") {
            let n = raw.prefix { $0 == " " }.count
            let part = raw.dropFirst(n)
            guard part.first != "\t", rows.count < 100_000 else { throw Self.invalid }
            let line = Self.split(String(part),"#",comment:true).first ?? ""
            rows.append(Row(indent:n,raw:raw,text:line))
        }
    }
    private static func split(_ s:String,_ delim:Character,comment:Bool = false) -> [String] {
        var q:Character?, escape = false, depth = 0, result:[String] = [], part = ""
        for c in s {
            if escape { escape = false }
            else if q == "\"" && c == "\\" { escape = true }
            else if let quote = q { if c == quote { q = nil } }
            else if c == "\"" || c == "'" { q = c }
            else if c == "[" || c == "{" { depth += 1 }
            else if c == "]" || c == "}" { depth -= 1 }
            else if c == delim && depth == 0 {
                if comment {
                    if part.isEmpty || part.last?.isWhitespace == true { break }
                } else {
                    result.append(part.trimmingCharacters(in:.whitespaces)); part = ""; continue
                }
            }
            part.append(c)
        }
        result.append(part.trimmingCharacters(in:.whitespaces))
        return result
    }
    private static func scalar(_ raw:String,_ depth:Int) throws -> AIJSON {
        guard depth <= 48 else { throw invalid }
        if raw.hasPrefix("&") || raw.hasPrefix("*") || raw.hasPrefix("<<:") {
            throw AIFault(.setup,"YAML anchors and aliases are not allowed.")
        }
        guard !raw.hasPrefix("!") else { throw invalid }
        if raw.hasPrefix("\"") {
            guard let v = AIJSON(raw),v.text != nil else { throw invalid }
            return v
        }
        if raw.hasPrefix("'") {
            guard raw.count >= 2,raw.last == "'" else { throw invalid }
            return .text(raw.dropFirst().dropLast().replacingOccurrences(of:"''",with:"'"))
        }
        if raw.hasPrefix("[") || raw.hasPrefix("{") {
            let list = raw.first == "["
            guard raw.last == (list ? "]" : "}") else { throw invalid }
            let inner = String(raw.dropFirst().dropLast()).trimmingCharacters(in:.whitespaces)
            let parts = inner.isEmpty ? [] : split(inner,",")
            if list { return .list(try parts.map { try scalar($0,depth+1) }) }
            var map:[String:AIJSON] = [:]
            for part in parts {
                let pair = split(part,":")
                guard pair.count >= 2,let key = try scalar(pair[0],depth+1).text,map[key] == nil else { throw invalid }
                map[key] = try scalar(pair.dropFirst().joined(separator:":"),depth+1)
            }
            return .object(map)
        }
        if raw == "~" || raw.isEmpty { return .null }
        return AIJSON(raw) ?? .text(raw)
    }
    private mutating func skip() { while i < rows.count && rows[i].text.isEmpty { i += 1 } }
    private mutating func block(_ style:String,_ indent:Int) throws -> AIJSON {
        guard ["|",">","|-",">-","|+",">+"].contains(style) else { throw Self.invalid }
        var base:Int?, lines:[String] = []
        while i < rows.count {
            let r = rows[i]
            if r.raw.count == r.indent { lines.append(""); i += 1; continue }
            if r.indent <= indent { break }
            let n = base ?? r.indent; base = n
            guard r.indent >= n else { throw Self.invalid }
            lines.append(String(r.raw.dropFirst(n))); i += 1
        }
        var text = ""
        for (j,line) in lines.enumerated() {
            if j > 0 { text += style.first == ">" && !line.isEmpty && !lines[j-1].isEmpty ? " " : "\n" }
            text += line
        }
        if style.last != "+" {
            while text.last == "\n" { text.removeLast() }
            if style.last != "-" { text += "\n" }
        }
        return .text(text)
    }
    private mutating func node(_ indent:Int,_ depth:Int) throws -> AIJSON {
        guard depth < 48,i < rows.count else { throw Self.invalid }
        func listItem(_ t:String) -> Bool { t == "-" || t.hasPrefix("- ") }
        let list = listItem(rows[i].text)
        var map:[String:AIJSON] = [:], array:[AIJSON] = []
        while i < rows.count,rows[i].indent == indent,listItem(rows[i].text) == list {
            let row = rows[i], t = row.text
            var key = "", raw = ""
            if list {
                raw = t.dropFirst().trimmingCharacters(in:.whitespaces)
                if (raw.contains(": ") || raw.last == ":") && !raw.hasPrefix("{") && !raw.hasPrefix("[") && Self.split(raw,":").count > 1 {
                    let n = indent + t.count - raw.count
                    rows[i] = Row(indent:n,raw:row.raw,text:raw)
                    array.append(try node(n,depth+1)); skip(); continue
                }
            } else {
                let parts = Self.split(t,":")
                guard parts.count >= 2 else { throw Self.invalid }
                key = try Self.scalar(parts[0],depth+1).text ?? parts[0]
                guard !key.isEmpty,key != "<<",map[key] == nil,let colon = t.dropFirst(parts[0].count).firstIndex(of:":") else { throw Self.invalid }
                raw = t[t.index(after:colon)...].trimmingCharacters(in:.whitespaces)
            }
            i += 1
            let value:AIJSON
            if raw.isEmpty {
                skip()
                if i < rows.count && (rows[i].indent > indent || (!list && rows[i].indent == indent && listItem(rows[i].text))) {
                    value = try node(rows[i].indent,depth+1)
                } else { value = .null }
            } else if raw.first == "|" || raw.first == ">" { value = try block(raw,indent) }
            else { value = try Self.scalar(raw,depth+1) }
            if list { array.append(value) } else { map[key] = value }
            skip()
        }
        return list ? .list(array) : .object(map)
    }
    mutating func read() throws -> AIJSON {
        skip()
        if i < rows.count && rows[i].text == "---" { i += 1; skip() }
        guard i < rows.count else { throw Self.invalid }
        let root = try node(rows[i].indent,0)
        if i < rows.count && rows[i].text == "..." { i += 1; skip() }
        guard i == rows.count else { throw Self.invalid }
        return root
    }
}
