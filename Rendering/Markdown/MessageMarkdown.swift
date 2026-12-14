import Foundation
#if os(iOS)
import UIKit
import SwiftMath
#endif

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
    private static let spans = try! NSRegularExpression(pattern:
        #"(?s)```.*?(?:```|\z)|~~~.*?(?:~~~|\z)|`+[^`\n]*`+|\\[$]|\\\\|https?://\S+|\$\$.+?\$\$|\\\[.+?\\\]|\\\(.+?\\\)|(?<!\$)\$(?![\s$])(?:\\\$|[^$\r\n])+?(?<![\s\\])\$(?![\d$])"#)

    private static func parse(_ source:String) -> AttributedString {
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
        return result
    }

    private static func markdown(_ source: String) -> AttributedString {
        // Plain responses never need the Markdown parser or a run-by-run copy.
        guard source.utf8.contains(where: { "#*-+_~`[]<>|\\.!)".utf8.contains($0) }) else {
            return AttributedString(source)
        }
        let blocks = source.split(whereSeparator: \.isNewline).contains { line in
            let start = line.drop(while: { $0 == " " || $0 == "\t" })
            guard let first = start.first else { return false }
            if first.isNumber {
                let suffix = start.drop(while: \.isNumber)
                return suffix.hasPrefix(". ") || suffix.hasPrefix(") ")
            }
            return first == "#" || first == ">" || first == "|" || start.hasPrefix("```")
                || start.hasPrefix("~~~") || start.hasPrefix("- ") || start.hasPrefix("+ ")
                || start.hasPrefix("* ") || start.hasPrefix("---") || start.hasPrefix("***")
        }
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: blocks ? .full : .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let parsed = try? AttributedString(markdown: source, options: options), !parsed.characters.isEmpty
        else { return AttributedString(source) }

        // Most previews are inline-only. Keep the native storage intact when
        // it contains no links or images that need validation.
        if !blocks && parsed.runs.allSatisfy({ $0.link == nil && $0.imageURL == nil }) {
            return parsed
        }

        var rendered = AttributedString()
        var previous: PresentationIntent?
        var lastItem: Int?
        for run in parsed.runs {
            let block = run.presentationIntent
            let components = block?.components ?? []
            let first = components.first?.kind
            var styles = run.inlinePresentationIntent ?? []
            if block != previous {
                let list = components.filter { if case .listItem = $0.kind { return true }; return false }
                let ordered = components.first { $0.kind == .orderedList || $0.kind == .unorderedList }?.kind == .orderedList
                let quote = components.contains { $0.kind == .blockQuote }
                if let previous {
                    if case .tableCell = first {
                        let sameRow = previous.components.dropFirst().first?.identity == components.dropFirst().first?.identity
                        rendered += AttributedString(sameRow ? "  ·  " : "\n")
                    } else {
                        rendered += AttributedString(!list.isEmpty || quote ? "\n" : "\n\n")
                    }
                }
                if quote { rendered += AttributedString("│ ") }
                if let item = list.first, case .listItem(let ordinal) = item.kind, item.identity != lastItem {
                    let indent = String(repeating: "  ", count: min(8, list.count - 1))
                    rendered += AttributedString(indent + (ordered ? "\(ordinal). " : "• "))
                    lastItem = item.identity
                }
                previous = block
            }
            if case .header = first { styles.insert(.stronglyEmphasized) }
            if components.contains(where: { $0.kind == .tableHeaderRow }) { styles.insert(.stronglyEmphasized) }
            var segment = String(parsed[run.range].characters)
            if case .codeBlock = first {
                styles.insert(.code)
                if segment.last?.isNewline == true { segment.removeLast() }
            }
            if styles.contains(.softBreak) || styles.contains(.lineBreak) {
                rendered += AttributedString("\n")
                continue
            }
            // Rebuild a small attribute allow-list. Images are alt text only.
            var piece = AttributedString(segment)
            if !styles.isEmpty { piece.inlinePresentationIntent = styles }
            if case .header = first { piece.presentationIntent = block }
            if let link = run.link, let scheme = link.scheme?.lowercased(),
               ["http", "https"].contains(scheme), link.host?.isEmpty == false,
               link.user == nil, link.password == nil {
                piece.link = link
            }
            rendered += piece
        }
        return rendered
    }
}

#if os(iOS)
extension NSAttributedString.Key {
    static let formulaSource = NSAttributedString.Key("xythera.formulaSource")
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
        attachment.image = UIGraphicsImageRenderer(size:canvas).image { renderer in
            renderer.cgContext.translateBy(x:0,y:canvas.height)
            renderer.cgContext.scaleBy(x:scale,y:-scale)
            list.draw(renderer.cgContext)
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
        let value = entry.value
        let text = NSMutableAttributedString(string: String(value.characters),
                                             attributes: [.font: font, .foregroundColor: ink])
        var formulas = [(NSRange,String)]()
        var fonts: [Int: UIFont] = [:]
        var offset = 0
        text.beginEditing()
        for run in value.runs {
            let range = NSRange(location: offset, length: String(value[run.range].characters).utf16.count)
            offset += range.length
            if run[Formula.self] != nil { formulas.append((range,String(value[run.range].characters))) }
            let styles = run.inlinePresentationIntent ?? []
            var traits = font.fontDescriptor.symbolicTraits
            if styles.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
            if styles.contains(.emphasized) { traits.insert(.traitItalic) }
            let code = styles.contains(.code)
            let heading = run.presentationIntent != nil
            if code || heading || traits != font.fontDescriptor.symbolicTraits {
                let key = (Int(traits.rawValue) << 2) | (heading ? 2 : 0) | (code ? 1 : 0)
                if fonts[key] == nil {
                    let base = code ? UIFont.monospacedSystemFont(ofSize: font.pointSize * 0.94, weight: .regular) : font
                    let descriptor = base.fontDescriptor.withSymbolicTraits(traits.union(base.fontDescriptor.symbolicTraits)) ?? base.fontDescriptor
                    fonts[key] = UIFont(descriptor: descriptor, size: base.pointSize * (heading ? 1.12 : 1))
                }
                if let face = fonts[key] { text.addAttribute(.font, value: face, range: range) }
            }
            if styles.contains(.strikethrough) {
                text.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }
            if let link = run.link {
                text.addAttributes([.link: link, .underlineStyle: NSUnderlineStyle.single.rawValue], range: range)
            }
        }
        for (range,raw) in formulas.reversed() {
            guard let image = equation(raw,font:font,ink:resolved,width:mathWidth) else { continue }
            let section = NSMutableAttributedString(attributedString:image)
            if raw.hasPrefix("$$") || raw.hasPrefix("\\[") {
                let line = NSAttributedString(string:"\n",attributes:[.font:font])
                let current = text.string as NSString
                if range.location > 0 && current.character(at:range.location-1) != 10 { section.insert(line,at:0) }
                if NSMaxRange(range) < current.length && current.character(at:NSMaxRange(range)) != 10 { section.append(line) }
            }
            text.replaceCharacters(in:range,with:section)
        }
        text.endEditing()
        let result = NSAttributedString(attributedString: text)
        entry.display = (font, resolved, mathWidth, result)
        return result
    }
}
#endif
