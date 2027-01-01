import Foundation

struct ShieldRestorer:Sendable,CustomReflectable {
    typealias Entry = ShieldSession.Entry
    var customMirror:Mirror { Mirror(self,children:[:]) }
    private struct Node:Sendable {
        var next:[UInt32:Int] = [:], fail = 0, depth = 0
        var end:[(Int,Entry)] = []
    }
    private struct Token:Sendable {
        var raw:String, decoded:String, key:UInt32, left:Bool, blocked:Bool
        var match:(Int,Entry)?
        var host = false, emphasis = ""
    }
    private static func fold(_ scalar:Unicode.Scalar) -> [UInt32] {
        let v = scalar.value
        if v < 128 {
            if v > 8 && v < 14 { return [32] }
            return [(65...90).contains(v) ? v+32 : v]
        }
        if scalar.properties.isWhitespace { return [32] }
        return String(scalar).folding(options:.widthInsensitive,locale:nil).lowercased()
            .decomposedStringWithCanonicalMapping.unicodeScalars.map(\.value)
    }
    private static func word(_ v:UInt32) -> Bool {
        if v < 128 { return (97...122).contains(v) || (48...57).contains(v) }
        guard v < 0x3000, !(0x1100...0x11ff).contains(v), let scalar = UnicodeScalar(v) else { return false }
        return CharacterSet.alphanumerics.contains(scalar) || CharacterSet.nonBaseCharacters.contains(scalar)
    }
    private var nodes = [Node()], state = 0, pending:[Token] = []
    private var opening = "", escape = "", previous:UInt32 = 0, extra = ""
    private var link = Link(), local = false
    private var matched:[Entry] = []
    var hits:[Entry] { matched }
    init(_ session:ShieldSession,local:Bool = false,excludeCredentials:Bool = false) {
        self.local = local; link.hosts = session.mapping.ownedHosts
        guard session.restores || local else { return }
        for entry in Array(session.mapping.entries.values) + EntityResolver(session.mapping).aliases where !(excludeCredentials && entry.kind == .credential) {
            let key = entry.instead.unicodeScalars.flatMap(Self.fold)
            if key.isEmpty { continue }
            var index = 0
            for ch in key {
                if let child = nodes[index].next[ch] { index = child }
                else {
                    let child = nodes.count
                    nodes[index].next[ch] = child
                    nodes.append(Node(depth:nodes[index].depth+1)); index = child
                }
            }
            nodes[index].end.append((key.count,entry))
        }
        var queue = Array(nodes[0].next.values), cursor = 0
        while cursor < queue.count {
            let i = queue[cursor]; cursor += 1
            for (ch,j) in nodes[i].next {
                var parent = nodes[i].fail
                while parent != 0 && nodes[parent].next[ch] == nil { parent = nodes[parent].fail }
                let fallback = nodes[parent].next[ch] ?? 0
                nodes[j].fail = fallback
                let suffix = nodes[fallback].end
                nodes[j].end += suffix; queue.append(j)
            }
        }
    }
    // Track destinations before any substitution. A URL in the answer is an outbound channel.
    private struct Link:Sendable {
        var hosts:Set<String> = [], scheme = false, reference = false
        mutating func endLine() {
            if reference { destination = false; reference = false }
        }
        var tail = "", url = false, destination = false, html = false, authority:String?, owned = false, unsafe = false
        mutating func step(_ key:UInt32) {
            let c = UnicodeScalar(key).map(String.init) ?? ""
            if c == "<" { html = true }
            if c == ">" { html = false }
            if c == ")" { destination = false }
            if key == 32 || c == ")" || c == ">" || c == "\"" {
                url = false; authority = nil; owned = false; unsafe = false; scheme = false
            }
            if url, let host = authority {
                if ["/","?","#"].contains(c) { owned = hosts.contains(host); authority = nil }
                else if host.count < 256 { authority = host+c } else { authority = nil }
            }
            tail += c
            if tail.utf8.count > 32 { tail.removeFirst() }
            if tail.hasSuffix("](") { destination = true }
            if tail.hasSuffix("]:") { destination = true; reference = true }
            if c == ":", tail.hasSuffix("data:") || tail.hasSuffix("javascript:") { unsafe = true }
            if !url && (tail.hasSuffix("//") || tail.hasSuffix("www.") || c == ":" && ["data:","javascript:","mailto:","tel:","https:","http:"].contains(where:tail.hasSuffix)) {
                url = true; owned = false; scheme = c == ":" && !unsafe
            }
            if scheme && tail.hasSuffix("//") && (tail.hasSuffix("http://") || tail.hasSuffix("https://")) { authority = ""; scheme = false }
        }
        var blocked:Bool { (url || destination || html) && !owned }
    }
    private func replacement(_ entry:Entry,_ raw:String) -> String {
        let letters = raw.filter(\.isLetter)
        if !letters.isEmpty && letters.lowercased() != letters.uppercased() {
            if letters == letters.uppercased() && entry.instead.uppercased() != entry.instead { return entry.original.uppercased() }
            if letters == letters.lowercased() && entry.instead.lowercased() != entry.instead { return entry.original.lowercased() }
        }
        return entry.original
    }
    private mutating func drain(_ hold:Int,_ right:Bool,_ out:inout String) {
        var offset = 0
        while offset < pending.count-hold {
            let token = pending[offset]
            if let (size,entry) = token.match {
                let end = offset+size
                let boundary = end == pending.count ? !right : !Self.word(pending[end].key)
                let completeHost = !token.host || (end == pending.count ? !right : [32,47,63,35,41,62,34,39].contains(pending[end].key))
                if completeHost && (boundary || !Self.word(pending[end-1].key)) {
                    let raw = pending[offset..<end].map(\.decoded).joined()
                    var value = replacement(entry,raw)
                    if let marker = pending[offset..<end].first(where:{ !$0.emphasis.isEmpty })?.emphasis {
                        value.insert(contentsOf:marker,at:value.firstIndex(of:" ") ?? value.endIndex)
                    }
                    out += value
                    if local { matched.append(entry) }
                    offset = end; continue
                }
            }
            out += token.raw; offset += 1
        }
        pending.removeFirst(offset)
        while nodes[state].depth > pending.count { state = nodes[state].fail }
    }
    private mutating func consume(_ scalar:Unicode.Scalar,_ source:String,_ out:inout String) {
        if scalar == "\n" || scalar == "\r" { link.endLine() }
        let keys = Self.fold(scalar)
        if !local { for key in keys { link.step(key) } }
        // Formatting is retained outside a match. Inside it, only emphasis and line wrapping are transparent.
        if (scalar == "*" || scalar == "_" || scalar == "\u{60}" || scalar == "~"),
           nodes[state].next[scalar.value] == nil {
            if pending.isEmpty { out += source; opening = String((opening+source).suffix(3)) } else { extra += source }
            return
        }
        if keys == [32], previous == 32, !pending.isEmpty { extra += source; return }
        for (i,key) in keys.enumerated() {
            let raw = (i == 0 ? source : "")
            if !extra.isEmpty {
                if nodes[state].next[key] == nil { drain(0,Self.word(key),&out); out += extra; opening = extra }
                else if !pending.isEmpty {
                    if key == 32 && extra == opening { pending[pending.count-1].emphasis = extra; pending[pending.count-1].raw += extra; opening = "" }
                    else { pending[pending.count-1].raw += extra }
                }
                extra = ""
            }
            while state != 0 && nodes[state].next[key] == nil { state = nodes[state].fail }
            state = nodes[state].next[key] ?? 0
            if state == 0 && pending.isEmpty { opening = ""; out += raw; previous = key; continue }
            let token = Token(raw:raw,decoded:String(scalar),key:key,left:Self.word(previous),blocked:!local && link.blocked)
            pending.append(token); previous = key
            for (length,entry) in nodes[state].end where length <= pending.count {
                let start = pending.count-length
                if pending[start].left && Self.word(pending[start].key) { continue }
                let inURL = pending[start].blocked || !local && (link.url || link.destination || link.html)
                if inURL && (!link.owned || entry.kind == .credential) {
                    guard (entry.kind == .host || entry.kind == .ip), link.hosts.contains(entry.instead.lowercased()), link.authority == entry.instead.lowercased() else { continue }
                    pending[start].host = true
                }
                pending[start].match = (length,entry)
            }
            if pending.count > nodes[state].depth { drain(nodes[state].depth,false,&out) }
        }
    }
    private mutating func literalEscape(_ out:inout String) {
        let raw = escape; escape = ""
        for s in raw.unicodeScalars { consume(s,String(s),&out) }
    }
    private mutating func parse(_ ch:Unicode.Scalar,_ out:inout String) {
        if escape.isEmpty {
            if ch == "\\" || ch == "&" { escape = String(ch) }
            else { consume(ch,String(ch),&out) }
            return
        }
        if escape.first == "\\" {
            if escape == "\\" && ch == "/" { escape = ""; consume("/","\\/",&out); return }
            if escape == "\\" && ["n","r","t"].contains(ch) {
                escape = ""; consume(" ","\\"+String(ch),&out); return
            }
            if escape == "\\" && ch == "u" || escape.hasPrefix("\\u") && ch.properties.isHexDigit {
                escape.unicodeScalars.append(ch)
                if escape.count == 6 {
                    if let v = UInt32(escape.dropFirst(2),radix:16), let s = UnicodeScalar(v) { consume(s,escape,&out); escape = "" }
                    else { literalEscape(&out) }
                }
                return
            }
        } else if ch == ";" {
            let body = escape.dropFirst(), value:UInt32?
            if body.hasPrefix("#x") || body.hasPrefix("#X") { value = UInt32(body.dropFirst(2),radix:16) }
            else if body.hasPrefix("#") { value = UInt32(body.dropFirst()) }
            else { value = ["amp":38,"lt":60,"gt":62,"quot":34,"apos":39,"nbsp":32,"commat":64,"colon":58,"sol":47,"period":46][String(body)] }
            if let value, let s = UnicodeScalar(value) { consume(s,escape+";",&out); escape = ""; return }
        } else if escape.count < 12 && (ch == "#" || CharacterSet.alphanumerics.contains(ch)) {
            escape.unicodeScalars.append(ch); return
        }
        literalEscape(&out); parse(ch,&out)
    }
    mutating func feed(_ text:String) throws -> String {
        if nodes.count == 1 { return text }
        var out = ""
        for scalar in text.unicodeScalars {
            parse(scalar,&out)
            if out.utf8.count > AIEventState.totalLimit || extra.utf8.count > AIEventState.eventLimit { throw AIFault(.tooLong,"Restored value too large.") }
        }
        return out
    }
    mutating func finish() -> String {
        var out = ""
        literalEscape(&out); drain(0,false,&out)
        out += extra; extra = ""
        return out
    }
}
