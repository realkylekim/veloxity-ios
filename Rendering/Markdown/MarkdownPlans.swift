import Foundation

/// Numbers a reply wants to show. Written as JSON, or as one `name: value` on each line.
nonisolated struct ChartPlan: Hashable, Sendable {
    enum Kind: String, Hashable, Sendable { case bar, row, line, area, pie, scatter }
    struct Series: Hashable, Sendable { var name: String, values: [Double?] }
    var kind = Kind.bar
    var title = "", unit = ""
    var labels: [String] = []
    var series: [Series] = []
    /// Shown under the chart when the reply says where the numbers are from.
    var source = ""

    init?(_ text: String) {
        if let data = text.data(using: .utf8), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            guard read(root) else { return nil }
        } else if !text.contains("{") {
            guard read(text) else { return nil }
        } else { return nil }
        guard finish() else { return nil }
    }
    /// The two kinds of Mermaid diagram that are charts.
    init?(mermaid text: String) {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("%%") }
        guard let head = lines.first?.lowercased() else { return nil }
        if head.hasPrefix("pie") {
            kind = .pie
            var values: [Double?] = []
            for line in lines {
                if let name = line.firstMatch(of: /(?:^|\s)title\s+(.+)$/) { title = String(name.1); continue }
                if let part = line.firstMatch(of: /^"([^"]+)"\s*:\s*([\d.]+)/) { labels.append(String(part.1)); values.append(Double(part.2)) }
            }
            series = [Series(name: title, values: values)]
        } else if head.hasPrefix("xychart") {
            for line in lines.dropFirst() {
                let list = line.firstMatch(of: /\[(.*)\]/).map { $0.1.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"")) } } ?? []
                if let name = line.firstMatch(of: /^title\s+"?([^"]+)"?/) { title = String(name.1) }
                else if line.hasPrefix("x-axis") { labels = list }
                else if line.hasPrefix("bar") || line.hasPrefix("line") {
                    if line.hasPrefix("line") { kind = .line }
                    series.append(Series(name: line.firstMatch(of: /^\w+\s+"([^"]+)"/).map { String($0.1) } ?? "", values: list.map { Double($0) }))
                }
            }
        } else { return nil }
        guard finish() else { return nil }
    }

    private static func number(_ any: Any?) -> Double? {
        if let number = any as? NSNumber { return number.doubleValue }
        guard let text = any as? String else { return nil }
        return Double(text.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " %$€£¥")))
    }
    private static func kind(_ text: String?) -> Kind {
        switch text?.lowercased() {
        case "line", "spline": .line
        case "area": .area
        case "pie", "donut", "doughnut": .pie
        case "scatter", "point": .scatter
        case "row", "horizontal", "hbar", "horizontalbar", "bar-horizontal": .row
        default: .bar
        }
    }
    private mutating func read(_ root: [String: Any]) -> Bool {
        kind = Self.kind(root["type"] as? String ?? root["kind"] as? String)
        title = root["title"] as? String ?? ""
        unit = root["unit"] as? String ?? ""
        source = root["source"] as? String ?? ""
        let box = root["data"] as? [String: Any] ?? root
        labels = (box["labels"] as? [Any] ?? box["x"] as? [Any] ?? box["categories"] as? [Any] ?? []).map { "\($0)" }
        if let sets = (box["series"] ?? box["datasets"]) as? [[String: Any]] {
            series = sets.map { set in
                Series(name: set["name"] as? String ?? set["label"] as? String ?? "", values: (set["values"] as? [Any] ?? set["data"] as? [Any] ?? []).map(Self.number))
            }
        } else if let values = (box["values"] ?? box["y"] ?? root["data"]) as? [Any], !values.isEmpty {
            if let points = values as? [[String: Any]] {
                labels = points.map { "\($0["label"] ?? $0["name"] ?? $0["x"] ?? "")" }
                series = [Series(name: "", values: points.map { Self.number($0["value"] ?? $0["y"]) })]
            } else { series = [Series(name: "", values: values.map(Self.number))] }
        }
        return !series.isEmpty
    }
    private mutating func read(_ text: String) -> Bool {
        var values: [Double?] = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard let mark = line.lastIndex(where: { $0 == ":" || $0 == "：" }) else { continue }
            let name = line[..<mark].trimmingCharacters(in: CharacterSet(charactersIn: " -*\"")), rest = line[line.index(after: mark)...].trimmingCharacters(in: .whitespaces)
            switch name.lowercased() {
            case "type": kind = Self.kind(rest)
            case "title": title = rest
            case "unit": unit = rest
            case "source": source = rest
            default: if let value = Self.number(rest) { labels.append(name); values.append(value) }
            }
        }
        series = [Series(name: "", values: values)]
        return !values.isEmpty
    }
    private mutating func finish() -> Bool {
        let count = series.map(\.values.count).max() ?? 0
        guard count > 0, count <= 400, (1...6).contains(series.count), series.contains(where: { $0.values.contains { $0 != nil } }) else { return false }
        if labels.isEmpty { labels = (1...count).map(String.init) }
        guard labels.count >= count else { return false }
        labels = Array(labels.prefix(count))
        // One label for two values would stack them.
        var seen: [String: Int] = [:]
        labels = labels.map { name in seen[name, default: 0] += 1; return seen[name]! > 1 ? name + String(repeating: "\u{200B}", count: seen[name]! - 1) : name }
        if kind == .pie {
            // A circle stops being readable after a few parts, and has no place for what is below zero.
            if series.count > 1 || count > 6 || series[0].values.contains(where: { ($0 ?? 0) < 0 }) { kind = .row }
        }
        if kind == .bar, series.count == 1, labels.contains(where: { $0.count > 9 }) || count > 8, count <= 24, Double(labels[0]) == nil { kind = .row }
        return true
    }
    var words: String {
        labels.enumerated().map { index, label in
            label + ": " + series.compactMap { set in
                guard index < set.values.count, let value = set.values[index] else { return nil }
                return (set.name.isEmpty ? "" : set.name + " ") + value.formatted() + unit
            }.joined(separator: ", ")
        }.joined(separator: ". ")
    }
}

/// The Mermaid diagrams people use most, read into boxes and lines.
nonisolated struct DiagramPlan: Hashable, Sendable {
    enum Shape: Hashable, Sendable { case box, round, pill, circle, diamond, hexagon, cylinder, dot, record }
    struct Node: Hashable, Sendable { var id: String, text: String, shape = Shape.box, group = "" }
    struct Edge: Hashable, Sendable { var from: String, to: String, text = "", dashed = false, thick = false, start = false, end = true }
    enum Step: Hashable, Sendable { case message(String, String, String, Bool), note(String, String), part(String), close }
    enum Body: Hashable, Sendable { case graph([Node], [Edge], across: Bool, reversed: Bool), sequence([Node], [Step]) }
    var body: Body
    var source: String

    init?(_ text: String) {
        source = text
        let lines = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("%%") }
        guard let head = lines.first?.trimmingCharacters(in: .whitespaces) else { return nil }
        let rest = Array(lines.dropFirst()), name = head.split(separator: " ").first.map(String.init) ?? ""
        var book = Book()
        switch name {
        case "graph", "flowchart", "flowchart-elk":
            let way = head.split(whereSeparator: { $0 == " " || $0 == ";" }).dropFirst().first.map(String.init) ?? "TD"
            book.flow(rest)
            body = .graph(book.nodes, book.edges, across: way == "LR" || way == "RL", reversed: way == "RL" || way == "BT")
        case "stateDiagram", "stateDiagram-v2": book.states(rest); body = .graph(book.nodes, book.edges, across: false, reversed: false)
        case "classDiagram", "classDiagram-v2": book.classes(rest); body = .graph(book.nodes, book.edges, across: false, reversed: false)
        case "erDiagram": book.entities(rest); body = .graph(book.nodes, book.edges, across: false, reversed: false)
        case "mindmap": book.mind(rest); body = .graph(book.nodes, book.edges, across: true, reversed: false)
        case "timeline": book.time(rest); body = .graph(book.nodes, book.edges, across: true, reversed: false)
        case "sequenceDiagram":
            let (people, steps) = Self.talk(rest)
            guard !people.isEmpty else { return nil }
            body = .sequence(people, steps)
            return
        default: return nil
        }
        guard !book.nodes.isEmpty, book.nodes.count <= 120 else { return nil }
    }

    fileprivate static func clean(_ text: some StringProtocol) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: " \"`")).replacing(/<br\s*\/?>|\\n/, with: "\n").replacing(/<[^>]+>/, with: "").replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "**", with: "")
    }
    var words: String {
        switch body {
        case .graph(let nodes, let edges, _, _):
            let names = Dictionary(nodes.map { ($0.id, $0.text) }) { a, _ in a }
            return edges.isEmpty ? nodes.map(\.text).joined(separator: ", ") : edges.map { (names[$0.from] ?? "") + " → " + (names[$0.to] ?? "") + ($0.text.isEmpty ? "" : ", " + $0.text) }.joined(separator: ". ")
        case .sequence(let people, let steps):
            let names = Dictionary(people.map { ($0.id, $0.text) }) { a, _ in a }
            return steps.compactMap { step in
                switch step {
                case .message(let a, let b, let text, _): (names[a] ?? a) + " → " + (names[b] ?? b) + ": " + text
                case .note(_, let text), .part(let text): text
                case .close: nil
                }
            }.joined(separator: ". ")
        }
    }

    private struct Book {
        var nodes: [Node] = [], edges: [Edge] = [], group = ""
        private var known: [String: Int] = [:]
        mutating func add(_ id: String, _ text: String? = nil, _ shape: Shape = .box) {
            if let at = known[id] { if let text { nodes[at].text = text; nodes[at].shape = shape }; if nodes[at].group.isEmpty { nodes[at].group = group }; return }
            known[id] = nodes.count
            nodes.append(Node(id: id, text: text ?? id, shape: shape, group: group))
        }
        private static let shapes: [(String, String, Shape)] = [("(((", ")))", .circle), ("((", "))", .circle), ("([", "])", .pill), ("[[", "]]", .box), ("[(", ")]", .cylinder), ("{{", "}}", .hexagon), ("[/", "/]", .box), ("[\\", "\\]", .box), ("[/", "\\]", .box), ("[\\", "/]", .box), ("(", ")", .round), ("[", "]", .box), ("{", "}", .diamond), (">", "]", .box)]
        /// Reads one node at the start and hands back what is left.
        private mutating func node(_ text: Substring) -> (String, Substring)? {
            let text = text.drop { $0 == " " }
            let id = text.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-" && false || $0.unicodeScalars.first!.value > 0x2E80 }
            guard !id.isEmpty else { return nil }
            var rest = text[id.endIndex...]
            for (open, close, shape) in Self.shapes where rest.hasPrefix(open) {
                let inside = rest.dropFirst(open.count), quoted = inside.hasPrefix("\"") ? inside.dropFirst().firstIndex(of: "\"") : nil
                guard let end = inside.range(of: close, range: (quoted ?? inside.startIndex)..<inside.endIndex) else { continue }
                add(String(id), DiagramPlan.clean(inside[..<end.lowerBound]), shape)
                rest = inside[end.upperBound...]
                break
            }
            add(String(id))
            if rest.hasPrefix(":::") { rest = rest.dropFirst(3).drop { $0.isLetter || $0.isNumber || $0 == "_" } }
            return (String(id), rest)
        }
        private mutating func several(_ text: Substring) -> ([String], Substring)? {
            guard var (id, rest) = node(text) else { return nil }
            var all = [id]
            while rest.drop(while: { $0 == " " }).hasPrefix("&"), let next = node(rest.drop { $0 == " " || $0 == "&" }) { all.append(next.0); (id, rest) = next }
            return (all, rest)
        }
        mutating func flow(_ lines: [String]) {
            for line in lines.flatMap({ $0.split(separator: ";").map(String.init) }) {
                let line = line.trimmingCharacters(in: .whitespaces)
                if let name = line.firstMatch(of: /^subgraph\s+(?:[\w-]+\s*\[(.+)\]|(.+))$/) { group = DiagramPlan.clean(name.1 ?? name.2 ?? ""); continue }
                if line == "end" { group = ""; continue }
                if line.firstMatch(of: /^(classDef|class|style|linkStyle|click|direction|accTitle|accDescr)\b/) != nil { continue }
                guard var (from, rest) = several(Substring(line)) else { continue }
                while let link = rest.prefixMatch(of: /\s*(<|o|x)?(--+|==+|-\.+-?|~~~+)(?:\s*([^\s\-=.|>][^|>]*?)\s*(--+|==+|\.+-))?(>|o(?=\s)|x(?=\s))?\s*(?:\|([^|]*)\|)?/) {
                    guard let (to, more) = several(rest[link.range.upperBound...]) else { break }
                    if !link.2.hasPrefix("~") {
                        let words = DiagramPlan.clean(link.6 ?? link.3 ?? "")
                        for a in from { for b in to { edges.append(Edge(from: a, to: b, text: words, dashed: link.2.contains("."), thick: link.2.hasPrefix("="), start: link.1 != nil, end: link.5 != nil)) } }
                    }
                    (from, rest) = (to, more)
                }
            }
        }
        mutating func states(_ lines: [String]) {
            for line in lines.map({ $0.trimmingCharacters(in: .whitespaces) }) {
                if let state = line.firstMatch(of: /^state\s+"([^"]+)"\s+as\s+(\w+)/) { add(String(state.2), DiagramPlan.clean(state.1), .round); continue }
                if let state = line.firstMatch(of: /^state\s+(\S+)\s*\{/) { group = String(state.1); continue }
                if line == "}" { group = ""; continue }
                if let move = line.firstMatch(of: /^(\[\*\]|[^\s:]+)\s*-->\s*(\[\*\]|[^\s:]+)\s*(?::\s*(.*))?$/) {
                    let from = move.1 == "[*]" ? "\(group)*start" : String(move.1), to = move.2 == "[*]" ? "\(group)*end" : String(move.2)
                    for (id, raw) in [(from, move.1), (to, move.2)] { if raw == "[*]" { add(id, "", .dot) } else if known[id] == nil { add(id, id, .round) } }
                    edges.append(Edge(from: from, to: to, text: DiagramPlan.clean(move.3 ?? "")))
                } else if let state = line.firstMatch(of: /^(\w+)\s*:\s*(.+)$/) { add(String(state.1), DiagramPlan.clean(state.2), .round) }
            }
        }
        mutating func classes(_ lines: [String]) {
            var open: String?
            func tidy(_ text: some StringProtocol) -> String { String(text).replacing(/~(.+?)~/) { "<\($0.1)>" } }
            for line in lines.map({ $0.trimmingCharacters(in: .whitespaces) }) {
                if let id = open { if line.hasPrefix("}") { open = nil } else { nodes[known[id]!].text += "\n" + tidy(line) }; continue }
                if let item = line.firstMatch(of: /^class\s+([\w.]+)[^{]*(\{)?/) { let id = String(item.1); if known[id] == nil { add(id, id, .record) }; if item.2 != nil, !line.hasSuffix("}") { open = id }; continue }
                if let link = line.firstMatch(of: /^([\w.]+)\s*(?:"[^"]*")?\s*(<\||\*|o|<|\|>|>)?(--|\.\.)(\|>|\*|o|>|<\|)?\s*(?:"[^"]*")?\s*([\w.]+)\s*(?::\s*(.*))?$/) {
                    for id in [String(link.1), String(link.5)] where known[id] == nil { add(id, id, .record) }
                    edges.append(Edge(from: String(link.1), to: String(link.5), text: DiagramPlan.clean(link.6 ?? ""), dashed: link.3 == "..", start: link.2 != nil, end: link.4 != nil))
                } else if let member = line.firstMatch(of: /^([\w.]+)\s*:\s*(.+)$/) { let id = String(member.1); if known[id] == nil { add(id, id, .record) }; nodes[known[id]!].text += "\n" + tidy(member.2) }
            }
        }
        mutating func entities(_ lines: [String]) {
            var open: String?
            for line in lines.map({ $0.trimmingCharacters(in: .whitespaces) }) {
                if let id = open { if line.hasPrefix("}") { open = nil } else { nodes[known[id]!].text += "\n" + line.replacing(/\s*"[^"]*"$/, with: "") }; continue }
                if let link = line.firstMatch(of: /^([\w-]+)\s+(\S{2})(--|\.\.)(\S{2})\s+([\w-]+)\s*(?::\s*(.*))?$/) {
                    func many(_ text: Substring) -> String { text.contains("{") || text.contains("}") ? text.contains("o") ? "0…n" : "1…n" : text.contains("o") ? "0…1" : "1" }
                    for id in [String(link.1), String(link.5)] where known[id] == nil { add(id, id, .record) }
                    edges.append(Edge(from: String(link.1), to: String(link.5), text: [DiagramPlan.clean(link.6 ?? ""), many(link.2) + " : " + many(link.4)].filter { !$0.isEmpty }.joined(separator: "\n"), dashed: link.3 == "..", end: false))
                } else if let item = line.firstMatch(of: /^([\w-]+)\s*\{/) { let id = String(item.1); if known[id] == nil { add(id, id, .record) }; open = id }
            }
        }
        mutating func mind(_ lines: [String]) {
            var stack: [(Int, String)] = []
            for (index, line) in lines.enumerated() {
                let depth = line.prefix { $0 == " " || $0 == "\t" }.count, raw = line.trimmingCharacters(in: .whitespaces)
                if raw.hasPrefix("::") { continue }
                let id = "m\(index)", inside = raw.firstMatch(of: /^[\w-]*\s*(?:\(\((.+)\)\)|\((.+)\)|\[(.+)\]|\{\{(.+)\}\})$/)
                while let last = stack.last, last.0 >= depth { stack.removeLast() }
                add(id, DiagramPlan.clean(inside?.1 ?? inside?.2 ?? inside?.3 ?? inside?.4 ?? raw[...]), stack.isEmpty ? .pill : .round)
                if let last = stack.last { edges.append(Edge(from: last.1, to: id, end: false)) }
                stack.append((depth, id))
            }
        }
        mutating func time(_ lines: [String]) {
            var last: String?
            for (index, line) in lines.enumerated() {
                let raw = line.trimmingCharacters(in: .whitespaces)
                if raw.hasPrefix("title") { continue }
                if raw.hasPrefix("section") { group = raw.dropFirst(7).trimmingCharacters(in: .whitespaces); continue }
                let parts = raw.components(separatedBy: " : ").flatMap { $0.hasPrefix(": ") ? [String($0.dropFirst(2))] : [$0] }.map { DiagramPlan.clean($0) }
                if raw.hasPrefix(":"), let last { nodes[known[last]!].text += "\n" + parts.joined(separator: "\n"); continue }
                let id = "t\(index)"
                add(id, parts.joined(separator: "\n"), .record)
                if let last { edges.append(Edge(from: last, to: id)) }
                last = id
            }
        }
    }

    private static func talk(_ lines: [String]) -> ([Node], [Step]) {
        var people: [Node] = [], steps: [Step] = [], number = 0, counts = false
        func know(_ id: String, _ text: String? = nil) {
            if let at = people.firstIndex(where: { $0.id == id }) { if let text { people[at].text = text } } else { people.append(Node(id: id, text: text ?? id)) }
        }
        for line in lines.map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line == "autonumber" { counts = true; continue }
            if let person = line.firstMatch(of: /^(?:create\s+)?(?:participant|actor)\s+(\S+?)(?:\s+as\s+(.+))?$/) { know(String(person.1), person.2.map(clean)); continue }
            if let note = line.firstMatch(of: /^[Nn]ote\s+(?:over|left of|right of)\s+([^:,]+)(?:,[^:]+)?:\s*(.+)$/) { let id = note.1.trimmingCharacters(in: .whitespaces); know(id); steps.append(.note(id, clean(note.2))); continue }
            if let part = line.firstMatch(of: /^(loop|alt|else|opt|par|and|critical|option|break|rect)\b\s*(.*)$/) { if part.1 != "rect" { steps.append(.part(part.2.isEmpty ? String(part.1) : clean(part.2))) }; continue }
            if line == "end" { steps.append(.close); continue }
            if let message = line.firstMatch(of: /^(.+?)\s*(--?)(>>|>|x|\))\s*[+-]?\s*([^:]+?)\s*:\s*(.*)$/) {
                let a = String(message.1), b = String(message.4)
                know(a); know(b); number += 1
                steps.append(.message(a, b, (counts ? "\(number). " : "") + clean(message.5), message.2 == "--"))
            }
        }
        return (people, steps)
    }
}
