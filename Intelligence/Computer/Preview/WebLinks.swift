import Foundation

/// Hold the last word until a delimiter. A chunk can end halfway through a port or token.
struct WebLinks {
    private enum Escape { case plain, escape, control, string, end }
    private var escape = Escape.plain
    private var word = [Unicode.Scalar](), indices = [String.Index](), skipping = false
    // Keep fingerprints instead of storing notebook tokens for the lifetime of the terminal.
    private var seen = Set<Int>(), order = [Int](), oldest = 0

    mutating func reset() { self = Self() }

    /// An empty final chunk flushes an unterminated line.
    mutating func feed(_ text:String) -> [URL] {
        var found = [URL]()
        scan(text,finish:text.isEmpty,positions:false) { _,url in found.append(url) }
        return found
    }
    private mutating func first(_ url:URL) -> Bool {
        let key = url.absoluteString.hashValue
        guard seen.insert(key).inserted else { return false }
        // A busy terminal can print a fresh random query on every line.
        if order.count < 65536 { order.append(key) }
        else {
            seen.remove(order[oldest]); order[oldest] = key
            oldest = (oldest + 1) % order.count
        }
        return true
    }
    static func inLine(_ text:String) -> [(Range<String.Index>,URL)] {
        var scan = Self(), result = [(Range<String.Index>,URL)]()
        scan.scan(text,finish:true,positions:true) { range,url in
            if let range { result.append((range,url)) }
        }
        return result
    }
    private mutating func scan(_ text:String,finish:Bool,positions:Bool,emit:(Range<String.Index>?,URL)->Void) {
        let scalars = text.unicodeScalars
        for index in scalars.indices {
            let c = scalars[index]
            switch escape {
            case .escape:
                switch c {
                case "[": escape = .control
                case "]","P","^","_","X": escape = .string
                default: escape = .plain
                }
                continue
            case .control:
                if (64...126).contains(c.value) { escape = .plain }
                continue
            case .string,.end:
                if c.value == 7 || c.value == 156 || escape == .end && c == "\\" { escape = .plain }
                else { escape = c.value == 27 ? .end : .string }
                continue
            case .plain: break
            }
            if c.value == 27 { escape = .escape; continue }
            if c.value == 155 { escape = .control; continue }
            if c.value == 157 { escape = .string; continue }
            if c.properties.isWhitespace || c.value < 32 || "<>\"'`|".unicodeScalars.contains(c) {
                complete(scalars,emit); continue
            }
            guard !skipping else { continue }
            if word.count >= 4096 { skipping = true; continue }
            word.append(c)
            if positions { indices.append(index) }
        }
        if finish { complete(scalars,emit) }
    }
    private mutating func complete(_ scalars:String.UnicodeScalarView,_ emit:(Range<String.Index>?,URL)->Void) {
        defer { word.removeAll(keepingCapacity:true); indices.removeAll(keepingCapacity:true); skipping = false }
        guard !skipping, word.count >= 8 else { return }
        var start = 0, end = word.count
        while start < end {
            if (word[start] == "h" || word[start] == "H"), start == 0 || "([{:=>,;".unicodeScalars.contains(word[start-1]) {
                let prefix = String(String.UnicodeScalarView(word[start...].prefix(8))).lowercased()
                if prefix.hasPrefix("http://") || prefix == "https://" { break }
            }
            start += 1
        }
        guard start < end else { return }
        var balance = 0, brackets = 0
        for c in word[start...] {
            if c == "[" { brackets += 1 }
            if c == "]" { brackets -= 1 }
            if c == "(" { balance += 1 }
            if c == ")" { balance -= 1 }
        }
        while end > start {
            let last = word[end-1]
            if last == ")", balance < 0 { balance += 1 }
            else if last == "]", brackets < 0 { brackets += 1 }
            else if !".,;:!?}。，；！、）".unicodeScalars.contains(last) { break }
            end -= 1
        }
        let raw = String(String.UnicodeScalarView(word[start..<end]))
        guard let url = Self.local(raw), !indices.isEmpty || first(url) else { return }
        let range = indices.isEmpty ? nil : indices[start]..<scalars.index(after:indices[end-1])
        emit(range,url)
    }
    private static func local(_ raw:String) -> URL? {
        guard !raw.contains("\\"), let slash = raw.firstIndex(of:"/") else { return nil }
        let authority = raw[raw.index(slash,offsetBy:2)...].prefix { !"/?#".contains($0) }
        guard !authority.isEmpty, !authority.contains("@"), !authority.contains("%"), authority.utf8.count <= 260,
              var parts = URLComponents(string:raw), let host = parts.host?.lowercased(),
              parts.user == nil, parts.password == nil, (1...65535).contains(parts.port ?? 80) else { return nil }
        // Require the literal authority, too. URL parsers may normalise a surprising host.
        guard authority.lowercased() == host + (parts.port.map { ":\($0)" } ?? "") else { return nil }
        switch host {
        case "0.0.0.0","[::]": parts.host = "localhost"
        case "localhost","[::1]": break
        default:
            let labels = host.split(separator:".",omittingEmptySubsequences:false)
            if labels.last == "localhost" {
                guard labels.allSatisfy({ label in
                    (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                    label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
                }) else { return nil }
            } else {
                guard labels.count == 4, labels.first == "127",
                      labels.allSatisfy({ part in UInt8(part).map { String($0) == part } ?? false }) else { return nil }
            }
        }
        return parts.url
    }
}
