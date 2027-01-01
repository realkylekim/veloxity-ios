import Foundation

// Read inert text. A web view or the HTML attributed string importer can fetch remote resources.
enum ShieldHTML {
    private static let entities = ["amp":"&","lt":"<","gt":">","quot":"\"","apos":"'","nbsp":" ",
        "commat":"@","period":".","colon":":","sol":"/","hyphen":"-","lowbar":"_","plus":"+","equals":"="]
    static func decode(_ value:String) -> String {
        guard value.contains("&") else { return value }
        var out = "", rest = value[...]
        while let amp = rest.firstIndex(of:"&") {
            out += rest[..<amp]; rest = rest[rest.index(after:amp)...]
            guard let end = rest.prefix(33).firstIndex(of:";") else { out += "&"; continue }
            let key = String(rest[..<end]).lowercased()
            if let word = entities[key] { out += word }
            else if key.hasPrefix("#") {
                let hex = key.hasPrefix("#x")
                guard let n = UInt32(key.dropFirst(hex ? 2 : 1),radix:hex ? 16 : 10), let scalar = UnicodeScalar(n)
                else { out += "&"; continue }
                out.unicodeScalars.append(scalar)
            } else { out += "&"; continue }
            rest = rest[rest.index(after:end)...]
        }
        return out + rest
    }

    static func read(_ input:String) throws -> String {
        let bytes = Array(input.utf8)
        var i = 0, body = ShieldText(), attributes = ShieldText()
        let blocks = ["br","p","div","li","ul","ol","tr","td","th","h1","h2","h3","h4","h5","h6","section","hr","pre"]
        func space() { while i < bytes.count, bytes[i] <= 32 { i += 1 } }
        func part(_ start:Int) -> String { String(decoding:bytes[start..<i],as:UTF8.self) }
        while i < bytes.count {
            if bytes[i] != 60 {
                let start = i
                while i < bytes.count, bytes[i] != 60 { i += 1 }
                try body.append(decode(part(start)))
                continue
            }
            if bytes[i...].starts(with:"<!--".utf8) {
                i += 4
                while i < bytes.count, !bytes[i...].starts(with:"-->".utf8) { i += 1 }
                guard i < bytes.count else { throw ShieldReadError.unreadable }
                i += 3; continue
            }
            i += 1
            let closing = i < bytes.count && bytes[i] == 47
            if closing { i += 1 }
            let start = i
            while i < bytes.count, bytes[i] > 32, bytes[i] != 47, bytes[i] != 62 { i += 1 }
            let name = part(start).lowercased()
            guard !name.isEmpty else { try body.append("<"); continue }
            if blocks.contains(name) { try body.append("\n") }
            while true {
                space()
                guard i < bytes.count else { throw ShieldReadError.unreadable }
                if bytes[i] == 62 { i += 1; break }
                if bytes[i] == 47 { i += 1; continue }
                let key = i
                while i < bytes.count, bytes[i] > 32, bytes[i] != 61, bytes[i] != 62 { i += 1 }
                let label = part(key)
                space()
                guard i < bytes.count, bytes[i] == 61 else { continue }
                i += 1; space()
                guard i < bytes.count else { throw ShieldReadError.unreadable }
                let quote = bytes[i]
                let value:String
                if quote == 34 || quote == 39 {
                    i += 1
                    let pos = i
                    while i < bytes.count, bytes[i] != quote { i += 1 }
                    guard i < bytes.count else { throw ShieldReadError.unreadable }
                    value = part(pos); i += 1
                } else {
                    let pos = i
                    while i < bytes.count, bytes[i] > 32, bytes[i] != 62 { i += 1 }
                    value = part(pos)
                }
                try attributes.append("\n\(label): \(decode(value))")
            }
            if !closing, ["script","style","template"].contains(name) {
                let end = Array("</\(name)".utf8)
                while i < bytes.count {
                    if bytes[i] == 60, bytes.count-i >= end.count,
                       String(decoding:bytes[i..<(i+end.count)],as:UTF8.self).lowercased() == "</\(name)" { break }
                    i += 1
                }
                guard i < bytes.count else { throw ShieldReadError.unreadable }
            }
        }
        try body.append(attributes.value)
        return body.value
    }
}
