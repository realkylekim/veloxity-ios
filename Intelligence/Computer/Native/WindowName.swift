import Foundation

enum WindowName {
    private static let places = ["menu://applications":"Applications","trash://":"Trash","network://":"Network",
                                 "recent://":"Recent","computer://":"Computer","search://":"Search"]
    static func read(_ title:String,program:String,name:String) -> (title:String,place:String?,edited:Bool) {
        let trim = CharacterSet.whitespacesAndNewlines
        var text = title.trimmingCharacters(in:trim), edited = false
        let app = (program.replacingOccurrences(of:"\\",with:"/") as NSString).lastPathComponent
        let fallback = [name,app,"Computer"].map { $0.trimmingCharacters(in:trim) }.first { !$0.isEmpty } ?? "Computer"
        func stripStar() {
            if text.first == "*" { edited = true; text.removeFirst(); text = text.trimmingCharacters(in:trim) }
        }
        stripStar()
        var aliases = [name,app]
        if app.lowercased().hasSuffix(".exe") { aliases.append(String(app.dropLast(4))) }
        outer: for alias in aliases where !alias.isEmpty {
            for divider in [" - "," – "," — ",": "] {
                if let match = text.range(of:divider + alias,options:[.anchored,.backwards,.caseInsensitive]) {
                    text.removeSubrange(match); break outer
                }
                if let match = text.range(of:alias + divider,options:[.anchored,.caseInsensitive]) {
                    text.removeSubrange(match); break outer
                }
            }
        }
        text = text.trimmingCharacters(in:trim); stripStar()
        if text.isEmpty { return (fallback,nil,edited) }
        let lower = text.lowercased()
        for (prefix,key) in places where lower.hasPrefix(prefix) {
            if prefix == "menu://applications" && lower != prefix && !lower.hasPrefix(prefix + "/") { continue }
            return (key,nil,edited)
        }
        if lower.hasPrefix("file://"), let url = URL(string:text), url.isFileURL {
            let path = url.path(percentEncoded:false)
            if let host = url.host(), !host.isEmpty && host.lowercased() != "localhost" { text = "//" + host + path }
            else { text = path.isEmpty ? "/" : path }
        }
        let windows = text.hasPrefix("\\\\") || text.dropFirst().hasPrefix(":\\")
        if windows || text.hasPrefix("/") || text.hasPrefix("~/") || text.hasPrefix("./") {
            let separator:Character = windows ? "\\" : "/"
            guard let end = text.lastIndex(where:{ $0 != separator }) else { return (String(separator),nil,edited) }
            if windows && text[end] == ":" { return (String(text[...end]) + String(separator),nil,edited) }
            text = String(text[...end])
            if let index = text.lastIndex(of:separator) {
                let leaf = String(text[text.index(after:index)...])
                var parent = String(text[..<index])
                if parent.isEmpty || (windows && parent.last == ":") { parent.append(separator) }
                return (leaf.isEmpty ? fallback : leaf,parent,edited)
            }
        }
        return (text,nil,edited)
    }
}
