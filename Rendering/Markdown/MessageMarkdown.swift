import Foundation
#if os(iOS)
import UIKit
import SwiftMath
#endif

/// The parts of a reply that are more than text. The characters stay in the string for the watch, for search and for
/// VoiceOver, and iOS draws the real thing in their place.
nonisolated enum MarkdownBlock: Hashable, Sendable {
    struct Table: Hashable, Sendable {
        enum Edge: Hashable, Sendable { case leading, center, trailing }
        var edges: [Edge]
        /// The first row is the header.
        var rows: [[AttributedString]]
        var source: String {
            func line(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }
            var lines = rows.map { line($0.map { String($0.characters).replacingOccurrences(of: "|", with: "\\|") }) }
            if !lines.isEmpty {
                lines.insert(line(edges.map { $0 == .center ? ":---:" : $0 == .trailing ? "---:" : "---" }), at: 1)
            }
            return lines.joined(separator: "\n")
        }
    }
    case table(Table)
    case rule
    struct Picture: Hashable, Sendable { var url: URL, name: String }
    struct Spot: Hashable, Sendable { var name: String, latitude: Double, longitude: Double }
    /// One picture, or several that stand together.
    case pictures([Picture])
    case map([Spot])
    case code(String, String)
    case chart(ChartPlan)
    case diagram(DiagramPlan)
    /// A title, and Markdown that opens under it.
    case fold(String, String)
}

/// Where a paragraph stands: in a list, in a quote, or as a heading.
nonisolated struct MarkdownPlace: Hashable, Sendable {
    var level = 0
    /// What stands in front of the item. Nil on the paragraphs after its first.
    var marker: String?
    var done: Bool?
    var quote = 0
    /// NOTE, TIP, IMPORTANT, WARNING or CAUTION.
    var kind: String?
    /// Paragraphs with the same number stand in the same quote.
    var note = 0
    var heading = 0
}
nonisolated struct MarkdownStyle: OptionSet, Hashable, Sendable {
    let rawValue: Int
    static let mark = Self(rawValue: 1), raised = Self(rawValue: 2), lowered = Self(rawValue: 4), under = Self(rawValue: 8), key = Self(rawValue: 16), small = Self(rawValue: 32)
}

/// Foundation owns Markdown syntax. Flatten its block intents into real separators
/// so VoiceOver, UIKit and watchOS Text agree about lists and line breaks.
nonisolated enum MessageMarkdown {
    private final class Entry {
        let value: AttributedString
        #if os(iOS)
        @MainActor var display: (font: UIFont, ink: UIColor, width: CGFloat, text: NSAttributedString)?
        #endif
        init(_ value: AttributedString) { self.value = value }
    }

    // NSCache is safe for concurrent reads, writes and eviction.
    private nonisolated(unsafe) static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        #if os(watchOS)
        cache.countLimit = 36
        cache.totalCostLimit = 512 * 1024
        #else
        cache.countLimit = 128
        cache.totalCostLimit = 4 * 1024 * 1024
        #endif
        return cache
    }()

    static func clearCache() { cache.removeAllObjects() }

    static func render(_ source: String) -> AttributedString {
        render(source, cacheable: true)
    }

    static func render(_ source: String, cacheable: Bool) -> AttributedString {
        entry(for: source, cacheable: cacheable).value
    }

    static func background(_ source: String, cacheable: Bool) async -> AttributedString {
        let job = Task.detached(priority: .userInitiated) { render(source, cacheable: cacheable) }
        return await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
    }

    /// A single live reply owns its completed inline paragraphs. The current
    /// paragraph can still acquire emphasis. Block markup, TeX, references or
    /// a rewrite can change earlier formatting, so those use the full parser.
    /// Never publish partial or temporary messages into the shared NSCache.
    struct Stream: Sendable {
        private var prefix = ""
        private var value = AttributedString()
        var retainedBytes: Int { prefix.utf8.count }

        mutating func render(_ source: String) -> AttributedString {
            guard source.utf8.count <= 128 * 1024 else {
                self = Self()
                return MessageMarkdown.parse(source)
            }
            if !source.utf8.starts(with: prefix.utf8) { self = Self() }
            let tail = prefix.isEmpty ? source : String(decoding: source.utf8.dropFirst(retainedBytes), as: UTF8.self)
            let split = tail.range(of: "\n\n", options: .backwards)
            if split == nil, prefix.isEmpty { return MessageMarkdown.parse(source) }
            guard !tail.utf8.contains(where: { "#$[<+\\`_~^=&{\r\t".utf8.contains($0) }),
                  !tail.hasPrefix(": "), !tail.contains("\n: "),
                  !MessageMarkdown.usesBlockSyntax(tail) else {
                self = Self()
                return MessageMarkdown.parse(source)
            }
            if let split {
                let complete = String(tail[..<split.upperBound])
                let rendered = MessageMarkdown.parse(complete)
                // A still-literal delimiter may pair with a future closing one.
                if !rendered.characters.contains("*") {
                    prefix.append(complete)
                    value += rendered
                    return value + MessageMarkdown.parse(String(tail[split.upperBound...]))
                }
            }
            return value + MessageMarkdown.parse(tail)
        }

        func background(_ source: String) async -> (Stream, AttributedString) {
            let job = Task.detached(priority: .userInitiated) {
                var updated = self
                let text = updated.render(source)
                return (updated, text)
            }
            return await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
        }
    }

    private static func entry(for source: String, cacheable: Bool) -> Entry {
        guard cacheable, source.utf8.count <= 128 * 1024 else { return Entry(parse(source)) }
        let key = source as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let value = Entry(parse(source))
        if !Task.isCancelled {
            let cost = source.utf8.count * 3 + value.value.runs.count * 128
            cache.setObject(value, forKey: key, cost: cost)
        }
        return value
    }

    // Protect TeX before Foundation interprets backslashes, underscores and stars.
    // The plain representation always retains the original delimiters for copying.
    private enum Formula: AttributedStringKey {
        typealias Value = Int
        static let name = "xythera.formula"
    }
    enum Block: AttributedStringKey {
        typealias Value = MarkdownBlock
        static let name = "xythera.block"
    }
    enum Place: AttributedStringKey {
        typealias Value = MarkdownPlace
        static let name = "xythera.place"
    }
    enum Style: AttributedStringKey {
        typealias Value = MarkdownStyle
        static let name = "xythera.style"
    }
    /// Characters that only stand for layout: bullets, bars and empty lines.
    enum Lead: AttributedStringKey {
        enum Kind: Hashable, Sendable { case marker, bar, gap }
        typealias Value = Kind
        static let name = "xythera.lead"
    }
    private static let spans = try! NSRegularExpression(pattern:
        #"(?s)```.*?(?:```|\z)|~~~.*?(?:~~~|\z)|`+[^`\n]*`+|\\[$]|\\\\|https?://\S+|\$\$.+?\$\$|\\\[.+?\\\]|\\\(.+?\\\)|(?<!\$)\$(?![\s$])(?:\\\$|[^$\r\n])+?(?<![\s\\])\$(?![\d$])"#)

    private static func parse(_ raw:String) -> AttributedString {
        let source = MarkdownSource.prepare(raw)
        guard source.contains("$") || source.contains("\\[") || source.contains("\\(") else { return markdown(source) }
        var protected = "", start = source.startIndex
        var expressions = [String]()
        let marker = "VXMath" + UUID().uuidString.replacingOccurrences(of:"-",with:"")
        for match in spans.matches(in:source,range:NSRange(source.startIndex...,in:source)) {
            guard let r = Range(match.range,in:source) else { continue }
            let token = source[r]
            guard token.hasPrefix("$") || token.hasPrefix("\\(") || token.hasPrefix("\\[") else { continue }
            protected += source[start..<r.lowerBound] + marker + String(expressions.count) + "X"
            expressions.append(String(token))
            start = r.upperBound
            if expressions.count == 64 { break }
        }
        guard !expressions.isEmpty else { return markdown(source) }
        protected += source[start...]
        var result = markdown(protected)
        for (i,raw) in expressions.enumerated() {
            guard let r = result.range(of:marker+String(i)+"X") else { continue }
            var piece = AttributedString(raw)
            if let attributes = result[r].runs.first?.attributes { piece.setAttributes(attributes) }
            if piece.inlinePresentationIntent?.contains(.code) != true { piece[Formula.self] = i }
            result.replaceSubrange(r,with:piece)
        }
        // A table keeps its own copy of every cell.
        for (value,range) in result.runs[Block.self].reversed() {
            guard case .table(var table) = value else { continue }
            for row in table.rows.indices {
                for column in table.rows[row].indices {
                    for (i,raw) in expressions.enumerated() {
                        guard let spot = table.rows[row][column].range(of:marker+String(i)+"X") else { continue }
                        var piece = AttributedString(raw)
                        piece[Formula.self] = i
                        table.rows[row][column].replaceSubrange(spot,with:piece)
                    }
                }
            }
            result[range][Block.self] = .table(table)
        }
        return result
    }

    private static let tags: [String: (InlinePresentationIntent, MarkdownStyle)] = [
        "b": (.stronglyEmphasized, []), "strong": (.stronglyEmphasized, []), "i": (.emphasized, []), "em": (.emphasized, []), "cite": (.emphasized, []), "var": (.emphasized, []), "dfn": (.emphasized, []),
        "s": (.strikethrough, []), "del": (.strikethrough, []), "strike": (.strikethrough, []), "code": (.code, []), "tt": (.code, []), "samp": (.code, []),
        "u": ([], .under), "ins": ([], .under), "mark": ([], .mark), "sup": ([], .raised), "sub": ([], .lowered), "kbd": (.code, .key), "small": ([], .small)
    ]
    private static func isSafe(_ link: URL) -> Bool {
        guard let scheme = link.scheme?.lowercased() else { return false }
        if scheme == "mailto" { return link.absoluteString.contains("@") }
        return ["http", "https"].contains(scheme) && link.host?.isEmpty == false && link.user == nil && link.password == nil
    }
    private static func spot(_ url: URL, _ name: String) -> MarkdownBlock.Spot? {
        guard url.scheme?.lowercased() == "geo" else { return nil }
        let parts = url.absoluteString.dropFirst(4).prefix { $0 != ";" && $0 != "?" }.split(separator: ",").compactMap { Double($0) }
        guard parts.count >= 2, abs(parts[0]) <= 90, abs(parts[1]) <= 180 else { return nil }
        return .init(name: name, latitude: parts[0], longitude: parts[1])
    }

    private static func usesBlockSyntax(_ source: String) -> Bool {
        source.split(whereSeparator: \.isNewline).contains { line in
            let start = line.drop(while: { $0 == " " || $0 == "\t" })
            guard let first = start.first else { return false }
            if first.isNumber {
                let suffix = start.drop(while: \.isNumber)
                return suffix.hasPrefix(". ") || suffix.hasPrefix(") ")
            }
            return first == "#" || first == ">" || first == "|" || start.hasPrefix("```")
                || start.hasPrefix("~~~") || start.hasPrefix("- ") || start.hasPrefix("+ ")
                || start.hasPrefix("* ") || start.hasPrefix("---") || start.hasPrefix("***") || start.hasPrefix("___")
                || start.hasPrefix("===") || start.hasPrefix("[") && start.contains("]:") || line.hasPrefix("    ") || line.contains("](geo:") || start.hasPrefix("![")
        }
    }

    private static func markdown(_ source: String) -> AttributedString {
        // Plain responses never need the Markdown parser or a run-by-run copy.
        guard source.utf8.contains(where: { "#*-+_~`[]<>|\\.!)".utf8.contains($0) }) else {
            return AttributedString(source)
        }
        let blocks = usesBlockSyntax(source)
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: blocks ? .full : .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let parsed = try? AttributedString(markdown: source, options: options), !parsed.characters.isEmpty
        else { return AttributedString(source.replacingOccurrences(of: MarkdownSource.glue, with: "")) }

        // Most previews are inline-only. Keep the native storage intact when
        // it contains nothing that needs a second look.
        if !blocks && !source.contains(MarkdownSource.glue) && parsed.runs.allSatisfy({ $0.link == nil && $0.imageURL == nil && $0.inlinePresentationIntent?.contains(.inlineHTML) != true }) {
            return parsed
        }

        var rendered = AttributedString()
        var previous: PresentationIntent?
        var lastItem: Int?
        var tables = [Int: MarkdownBlock.Table](), spans = [Int: Range<Int>](), pictures = [(Range<Int>, URL, String)]()
        var plates = [(Range<Int>, MarkdownBlock)]()
        var kinds = [Int: String](), place = MarkdownPlace(), fresh = false
        var open = [String](), links = [URL?]()
        func lead(_ text: String, _ kind: Lead.Kind) {
            var piece = AttributedString(text)
            piece[Lead.self] = kind
            if kind != .gap { piece[Place.self] = place }
            rendered += piece
        }
        for run in parsed.runs {
            let block = run.presentationIntent
            let components = block?.components ?? []
            let first = components.first?.kind
            var styles = run.inlinePresentationIntent ?? [], extra = MarkdownStyle()
            var segment = String(parsed[run.range].characters).replacingOccurrences(of: MarkdownSource.glue, with: "")
            if block != previous {
                open = []; links = []
                let list = components.filter { if case .listItem = $0.kind { return true }; return false }
                let ordered = components.first { $0.kind == .orderedList || $0.kind == .unorderedList }?.kind == .orderedList
                let quotes = components.filter { $0.kind == .blockQuote }
                if let previous {
                    if case .tableCell = first, previous.components.last?.identity == components.last?.identity {
                        let sameRow = previous.components.dropFirst().first?.identity == components.dropFirst().first?.identity
                        rendered += AttributedString(sameRow ? "  ·  " : "\n")
                    } else {
                        rendered += AttributedString("\n")
                        if list.isEmpty && quotes.isEmpty || previous.components.last?.identity != components.last?.identity { lead("\n", .gap) }
                    }
                }
                place = MarkdownPlace(level: list.count, quote: quotes.count)
                if case .header(let level) = first { place.heading = level }
                if let quote = quotes.first {
                    let parts = segment.components(separatedBy: MarkdownSource.note)
                    if parts.count == 3 {
                        kinds[quote.identity] = parts[1]
                        segment = parts[2].isEmpty ? noteTitle(parts[1]) : parts[2]
                    }
                    place.kind = kinds[quote.identity]
                    place.note = quotes.last?.identity ?? 0
                    lead(String(repeating: "│ ", count: quotes.count), .bar)
                }
                if let item = list.first, case .listItem(let ordinal) = item.kind, item.identity != lastItem {
                    var bullet = ordered ? "\(ordinal). " : "• "
                    if segment.hasPrefix(MarkdownSource.term) { segment.removeFirst(); bullet = ""; place.marker = "" }
                    else if let task = segment.firstMatch(of: /^\[([ xX])\](?:\s|$)/), styles.isEmpty {
                        place.done = task.1 != " "
                        segment.removeSubrange(task.range)
                        bullet = place.done == true ? "☑ " : "☐ "
                    }
                    if place.marker == nil { place.marker = bullet.trimmingCharacters(in: .whitespaces) }
                    lead(String(repeating: "  ", count: min(8, list.count - 1)) + bullet, .marker)
                    lastItem = item.identity
                    fresh = true
                }
                previous = block
            }
            if styles.contains(.inlineHTML) || styles.contains(.blockHTML) {
                styles.remove(.inlineHTML); styles.remove(.blockHTML)
                if segment.hasPrefix("<!--") { continue }
                if let tag = segment.firstMatch(of: /^<(\/?)([a-zA-Z][a-zA-Z0-9]*)([^>]*)>$/) {
                    let name = tag.2.lowercased(), ends = tag.1 == "/"
                    if name == "br" { segment = "\n" }
                    else if name == "a" {
                        if ends { _ = links.popLast() } else { links.append(HTMLMarkdown.value("href", tag.3).flatMap(URL.init(string:)).flatMap { isSafe($0) ? $0 : nil }) }
                        continue
                    } else if name == "img" {
                        guard let url = HTMLMarkdown.value("src", tag.3).flatMap(URL.init(string:)), url.scheme?.lowercased() == "https" else { continue }
                        let name = HTMLMarkdown.value("alt", tag.3) ?? "", shown = name.isEmpty ? url.lastPathComponent : name, start = rendered.characters.count
                        pictures.append((start..<start + shown.count, url, shown))
                        segment = shown
                    } else if name == "rt" || name == "rp" { if name == "rp" { continue }; segment = ends ? ")" : "(" }
                    else if tags[name] != nil {
                        if ends { if let last = open.lastIndex(of: name) { open.remove(at: last) } } else { open.append(name) }
                        continue
                    } else if ["ruby", "span", "font", "center", "div", "p", "q", "abbr", "time", "wbr", "figure", "figcaption"].contains(name) { continue }
                }
            }
            for name in open { if let (more, look) = tags[name] { styles.formUnion(more); extra.formUnion(look) } }
            if case .header = first { styles.insert(.stronglyEmphasized) }
            if components.contains(where: { $0.kind == .tableHeaderRow }) { styles.insert(.stronglyEmphasized) }
            var plate: MarkdownBlock?
            if case .codeBlock(let hint) = first {
                styles.insert(.code)
                if segment.last?.isNewline == true { segment.removeLast() }
                let name = (hint ?? "").split(whereSeparator: { $0 == " " || $0 == "{" || $0 == ":" }).first.map { $0.lowercased() } ?? ""
                switch name {
                case MarkdownSource.fold:
                    let parts = segment.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                    plate = .fold(parts[0], parts.count > 1 ? parts[1] : "")
                case "chart": plate = ChartPlan(segment).map(MarkdownBlock.chart) ?? .code(name, segment)
                case "mermaid": plate = ChartPlan(mermaid: segment).map(MarkdownBlock.chart) ?? DiagramPlan(segment).map(MarkdownBlock.diagram) ?? .code(name, segment)
                default: plate = .code(name, segment)
                }
            }
            if styles.contains(.softBreak) || styles.contains(.lineBreak) { segment = "\n" }
            // The first word of an item keeps no space the parser left there.
            if fresh, segment.first == " " { segment.removeFirst() }
            fresh = false
            // Rebuild a small attribute allow-list.
            var piece = AttributedString(segment)
            if !styles.isEmpty { piece.inlinePresentationIntent = styles.subtracting([.softBreak, .lineBreak]) }
            if !extra.isEmpty { piece[Style.self] = extra }
            if place != MarkdownPlace() { piece[Place.self] = place }
            if case .header = first { piece.presentationIntent = block }
            if let link = run.link ?? links.last ?? nil, isSafe(link) { piece.link = link }
            let start = rendered.characters.count
            if case .thematicBreak = first {
                plates.append((start..<start + 3, .rule))
                rendered += AttributedString("———")
                continue
            }
            if let image = run.imageURL {
                if segment.isEmpty { segment = image.lastPathComponent; piece = AttributedString(segment) }
                if spot(image, segment) != nil || image.scheme?.lowercased() == "https" && image.host?.isEmpty == false && image.user == nil { pictures.append((start..<start + segment.count, image, segment)) }
            }
            rendered += piece
            if let plate { plates.append((start..<start + segment.count, plate)) }
            guard case .tableCell(let column) = first,
                  let whole = components.first(where: { if case .table = $0.kind { return true }; return false }),
                  case .table(let columns) = whole.kind else { continue }
            var table = tables[whole.identity] ?? .init(edges: columns.map {
                $0.alignment == .center ? .center : $0.alignment == .right ? .trailing : .leading
            }, rows: [])
            var row = 0
            for part in components { if case .tableRow(let index) = part.kind { row = index } }
            while table.rows.count <= row { table.rows.append(Array(repeating: AttributedString(), count: columns.count)) }
            if column < columns.count { piece[Place.self] = nil; table.rows[row][column] += piece }
            tables[whole.identity] = table
            spans[whole.identity] = (spans[whole.identity]?.lowerBound ?? start)..<rendered.characters.count
        }
        func index(_ at: Int) -> AttributedString.Index { rendered.index(rendered.startIndex, offsetByCharacters: at) }
        // Pictures with nothing but space between them belong together.
        var groups = [(Range<Int>, [(URL, String)])]()
        for (range, url, name) in pictures where !range.isEmpty {
            if spans.values.contains(where: { $0.overlaps(range) }) { continue }
            let map = url.scheme?.lowercased() == "geo"
            if let last = groups.last, (last.1[0].0.scheme?.lowercased() == "geo") == map, last.1.count < 24,
               rendered[index(last.0.upperBound)..<index(range.lowerBound)].characters.allSatisfy(\.isWhitespace) {
                groups[groups.count - 1] = (last.0.lowerBound..<range.upperBound, last.1 + [(url, name)])
            } else { groups.append((range, [(url, name)])) }
        }
        for (range, items) in groups {
            let spots = items.compactMap { spot($0.0, $0.1) }
            plates.append((range, spots.isEmpty ? .pictures(items.map { .init(url: $0.0, name: $0.1) }) : .map(spots)))
        }
        for (range, block) in plates where !range.isEmpty { rendered[index(range.lowerBound)..<index(range.upperBound)][Block.self] = block }
        for (id, table) in tables { if let range = spans[id] { rendered[index(range.lowerBound)..<index(range.upperBound)][Block.self] = .table(table) } }
        return rendered
    }
    private static func noteTitle(_ kind: String) -> String {
        #if os(watchOS)
        kind.capitalized
        #else
        switch kind {
        case "TIP", "HINT", "SUCCESS": L10n.string("chat.markdown.tip", table: .chat)
        case "IMPORTANT": L10n.string("chat.markdown.important", table: .chat)
        case "WARNING", "ATTENTION": L10n.string("chat.markdown.warning", table: .chat)
        case "CAUTION", "DANGER", "ERROR", "BUG": L10n.string("chat.markdown.caution", table: .chat)
        case "NOTE", "INFO", "ABSTRACT", "SUMMARY": L10n.string("chat.markdown.note", table: .chat)
        default: kind.capitalized
        }
        #endif
    }
}

#if os(iOS)
extension NSAttributedString.Key {
    static let formulaSource = NSAttributedString.Key("xythera.formulaSource")
    /// Marks a quoted paragraph. The value is the kind of note, or nothing, then the number of the quote.
    static let quoteBar = NSAttributedString.Key("xythera.quoteBar")
}

extension MessageMarkdown {
    @MainActor private static func equation(_ raw:String, font:UIFont, ink:UIColor, width:CGFloat) -> NSAttributedString? {
        let block = raw.hasPrefix("$$") || raw.hasPrefix("\\[")
        let n = raw.hasPrefix("$") && !block ? 1 : 2
        let tex = raw.dropFirst(n).dropLast(n).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !tex.isEmpty, tex.utf8.count <= 768, tex.filter({ $0 == "{" }).count <= 64,
              tex.filter({ $0 == "\\" }).count <= 80 else { return nil }
        let label = MTMathUILabel(frame:.zero)
        label.displayErrorInline = false
        label.fontSize = min(48,font.pointSize * (block ? 1.15 : 1))
        label.labelMode = block ? .display : .text
        label.textColor = ink
        label.backgroundColor = .clear
        label.isOpaque = false
        label.latex = tex
        guard label.error == nil else { return nil }
        let size = label.intrinsicContentSize
        guard size.width > 0, size.height > 0, size.width <= 2400, size.height <= 600 else { return nil }
        label.bounds.size = CGSize(width:ceil(size.width)+4,height:ceil(size.height)+4)
        label.setNeedsLayout()
        label.layoutIfNeeded()
        guard let list = label.displayList else { return nil }
        let scale = min(1,max(1,width)/label.bounds.width)
        guard scale >= 0.45 else { return nil }
        let canvas = CGSize(width:floor(label.bounds.width*scale),height:ceil(label.bounds.height*scale))
        let attachment = NSTextAttachment()
        // The typesetter keeps a fixed colour, so the formula is set once for light and once for dark.
        attachment.image = MarkdownPlate.both {
            label.textColor = ink.resolvedColor(with:.current)
            label.setNeedsLayout()
            label.layoutIfNeeded()
            return UIGraphicsImageRenderer(size:canvas).image { renderer in
                renderer.cgContext.translateBy(x:0,y:canvas.height)
                renderer.cgContext.scaleBy(x:scale,y:-scale)
                (label.displayList ?? list).draw(renderer.cgContext)
            }
        }
        attachment.bounds = CGRect(origin:CGPoint(x:0,y:-(list.descent+2)*scale),size:canvas)
        attachment.accessibilityLabel = tex
        let result = NSMutableAttributedString(attachment:attachment)
        result.addAttributes([.font:font,.formulaSource:raw],range:NSRange(location:0,length:1))
        return result
    }

    /// Native labels do not style Foundation inline intents. Resolve only the
    /// symbolic variants used in the reply, keyed by the current Dynamic Type font.
    @MainActor static func attributed(_ source: String, font: UIFont, ink: UIColor,
                                      cacheable: Bool = true, prepared: AttributedString? = nil, mathWidth: CGFloat = 260) -> NSAttributedString {
        let resolved = ink.resolvedColor(with:UITraitCollection.current)
        let entry = prepared.map(Entry.init) ?? entry(for: source, cacheable: cacheable)
        if let hit = entry.display, hit.font == font, hit.ink == resolved, hit.width == mathWidth { return hit.text }
        let value = entry.value, words = String(value.characters), script = Typeface.Script.of(words)
        let base = Typeface.variant(font, script: script)
        let text = NSMutableAttributedString(string: words, attributes: [.font: base, .foregroundColor: ink])
        // Everything that takes the place of characters. Applied from the end, so the ranges before stay true.
        var edits = [(range: NSRange, new: NSAttributedString, block: Bool)]()
        var fonts: [Int: UIFont] = [:]
        var offset = 0
        text.beginEditing()
        for run in value.runs {
            let characters = String(value[run.range].characters), range = NSRange(location: offset, length: characters.utf16.count)
            offset += range.length
            let styles = run.inlinePresentationIntent ?? [], extra = run[Style.self] ?? [], place = run[Place.self] ?? MarkdownPlace()
            if let lead = run[Lead.self] {
                switch lead {
                // Half a line separates paragraphs well. A whole one is a hole.
                case .gap: text.addAttribute(.font, value: base.withSize(font.pointSize * 0.5), range: range)
                case .bar: edits.append((range, NSAttributedString(), false))
                case .marker:
                    let marker = NSMutableAttributedString()
                    if let done = place.done { marker.append(TaskMark.draw(done, font: base, ink: ink)) }
                    else { marker.append(NSAttributedString(string: place.marker == "•" ? place.level % 2 == 1 ? "•" : "◦" : place.marker ?? "", attributes: [.font: place.marker == "•" ? base : Typeface.variant(font, weight: 500, script: script), .foregroundColor: place.marker == "•" ? ink : TideTheme.secondary.color])) }
                    if place.marker != "" { marker.append(NSAttributedString(string: "\t", attributes: [.font: base])) }
                    edits.append((range, marker, false))
                }
                continue
            }
            if run[Formula.self] != nil, run[Block.self] == nil, let image = equation(characters, font: font, ink: resolved, width: mathWidth) {
                edits.append((range, image, characters.hasPrefix("$$") || characters.hasPrefix("\\[")))
                continue
            }
            let code = styles.contains(.code), strong = styles.contains(.stronglyEmphasized), slanted = styles.contains(.emphasized)
            let small = extra.contains(.raised) || extra.contains(.lowered)
            if code || strong || slanted || place.heading > 0 || small || extra.contains(.small) {
                let key = place.heading << 8 | (code ? 1 : 0) | (strong ? 2 : 0) | (slanted ? 4 : 0) | (small ? 8 : 0) | (extra.contains(.small) ? 16 : 0) | (place.quote > 0 && place.kind != nil ? 32 : 0)
                if fonts[key] == nil {
                    // Six levels a reader can tell apart: size first, then weight, then colour.
                    let grown = [1, 1.5, 1.28, 1.13, 1.04, 0.97, 0.92][min(6, place.heading)]
                    var size = font.pointSize * grown
                    if code { size *= 0.88 }
                    if small { size *= 0.68 } else if extra.contains(.small) { size *= 0.84 }
                    let face: UIFont = code ? .code(ofSize: size) : (1...3).contains(place.heading) ? Typeface.heading.font(size, .medium) : base.withSize(size)
                    fonts[key] = Typeface.variant(face, weight: place.heading > 3 ? 600 : place.heading > 0 ? 500 : strong ? 700 : nil, italic: slanted, script: script)
                }
                if let face = fonts[key] { text.addAttribute(.font, value: face, range: range) }
            }
            if place.heading > 4 || extra.contains(.small) { text.addAttribute(.foregroundColor, value: TideTheme.reply.color, range: range) }
            if code, run[Block.self] == nil { text.addAttribute(.backgroundColor, value: TideTheme.ink.color.withAlphaComponent(extra.contains(.key) ? 0.13 : 0.07), range: range) }
            if extra.contains(.mark) { text.addAttribute(.backgroundColor, value: TideTheme.controlAccent.color.withAlphaComponent(0.26), range: range) }
            if extra.contains(.raised) { text.addAttribute(.baselineOffset, value: font.pointSize * 0.34, range: range) }
            if extra.contains(.lowered) { text.addAttribute(.baselineOffset, value: -font.pointSize * 0.14, range: range) }
            if extra.contains(.under) { text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
            if styles.contains(.strikethrough) || place.done == true {
                text.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
                if place.done == true { text.addAttribute(.foregroundColor, value: TideTheme.secondary.color, range: range) }
            }
            // Chinese has no italic face, so the shapes lean instead.
            if slanted {
                var at = range.location
                for mark in characters { let length = String(mark).utf16.count; if let v = mark.unicodeScalars.first?.value, (0x2E80...0x9FFF).contains(v) || (0xAC00...0xD7A3).contains(v) { text.addAttribute(.obliqueness, value: 0.2, range: NSRange(location: at, length: length)) }; at += length }
            }
            if let link = run.link {
                text.addAttributes([.link: link, .underlineStyle: NSUnderlineStyle.single.rawValue], range: range)
            }
        }
        // Lists hang from their marker, and quotes stand in from the side.
        let loose = script == .korean ? 3.0 : words.unicodeScalars.lazy.prefix(400).filter { (0x3040...0x9FFF).contains($0.value) }.count > 24 ? 5 : 2
        let whole = NSMutableParagraphStyle()
        whole.lineSpacing = loose; whole.paragraphSpacing = 3
        text.addAttribute(.paragraphStyle, value: whole, range: NSRange(location: 0, length: text.length))
        for (place, range) in value.runs[Place.self] {
            guard let place else { continue }
            let start = String(value[value.startIndex..<range.lowerBound].characters).utf16.count, span = NSRange(location: start, length: String(value[range].characters).utf16.count)
            let style = NSMutableParagraphStyle()
            style.lineSpacing = place.heading > 0 ? 1 : loose
            style.paragraphSpacing = place.level > 0 ? 5 : 3
            if place.heading > 0 { style.paragraphSpacingBefore = start == 0 ? 0 : font.pointSize * (place.heading < 3 ? 0.5 : 0.25) }
            let side = CGFloat(place.quote) * 17, step = font.pointSize * (place.marker?.count ?? 0 > 3 ? 1.9 : 1.45)
            let inside = side + CGFloat(max(0, place.level - 1)) * font.pointSize * 1.45 + (place.level > 0 ? step : 0)
            style.headIndent = inside
            style.firstLineHeadIndent = place.marker == nil || place.marker == "" ? inside : inside - step
            style.tabStops = [NSTextTab(textAlignment: .natural, location: inside)]
            style.defaultTabInterval = step
            text.addAttribute(.paragraphStyle, value: style, range: span)
            if place.quote > 0 {
                text.addAttribute(.quoteBar, value: (place.kind ?? "") + "#\(place.note)", range: span)
                if place.kind == nil { text.enumerateAttribute(.foregroundColor, in: span) { color, part, _ in if color as? UIColor == ink { text.addAttribute(.foregroundColor, value: TideTheme.reply.color, range: part) } } }
            }
        }
        for (block, range) in value.runs[Block.self] {
            guard let block else { continue }
            let start = String(value[value.startIndex..<range.lowerBound].characters).utf16.count, span = NSRange(location: start, length: String(value[range].characters).utf16.count)
            edits.removeAll { NSIntersectionRange($0.range, span).length > 0 }
            let level = range.lowerBound < value.endIndex ? value[range].runs.first?[Place.self] : nil
            let side = CGFloat(level?.quote ?? 0) * 17 + CGFloat(level?.level ?? 0) * font.pointSize * 1.45
            edits.append((span, MarkdownPlate.text(block, font: base, ink: ink, width: max(80, mathWidth - side)), true))
        }
        for (range, new, block) in edits.sorted(by: { $0.range.location > $1.range.location }) {
            let section = NSMutableAttributedString(attributedString: new), current = text.string as NSString
            if new.length > 0 {
                section.addAttribute(.paragraphStyle, value: text.attribute(.paragraphStyle, at: min(range.location, text.length - 1), effectiveRange: nil) ?? whole, range: NSRange(location: 0, length: section.length))
                if let bar = text.attribute(.quoteBar, at: min(range.location, text.length - 1), effectiveRange: nil) { section.addAttribute(.quoteBar, value: bar, range: NSRange(location: 0, length: section.length)) }
            }
            if block {
                let line = NSAttributedString(string: "\n", attributes: [.font: base])
                let before = current.substring(to: range.location).last
                if let before, before != "\n", before != "\t" { section.insert(line, at: 0) }
                if NSMaxRange(range) < current.length, current.character(at: NSMaxRange(range)) != 10 { section.append(line) }
            }
            text.replaceCharacters(in: range, with: section)
        }
        text.endEditing()
        let result = NSAttributedString(attributedString: text)
        entry.display = (font, resolved, mathWidth, result)
        return result
    }
}
#endif
