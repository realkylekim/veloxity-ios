import Foundation

enum ShieldOffice {
    static func read(_ data:Data,_ kind:String) throws -> String {
        let zip = try ShieldZip(data)
        let root:String, label:String, pattern:String
        switch kind {
        case "docx": root = "document"; label = "Page"; pattern = #"^word/document\.xml$"#
        case "xlsx": root = "worksheet"; label = "Sheet"; pattern = #"^xl/worksheets/sheet[0-9]+\.xml$"#
        default: root = "sld"; label = "Slide"; pattern = #"^ppt/slides/slide[0-9]+\.xml$"#
        }
        let names = zip.names.filter { $0.range(of:pattern,options:.regularExpression) != nil }
            .sorted { $0.compare($1,options:.numeric) == .orderedAscending }
        guard (1...200).contains(names.count) else { throw ShieldReadError.unreadable }
        var shared:[String] = []
        if kind == "xlsx", zip.names.contains("xl/sharedStrings.xml") {
            let strings = Part("sst",[],ShieldText())
            try strings.parse(zip.read("xl/sharedStrings.xml"))
            shared = strings.items
        }
        var out = ShieldText(), any = false
        for name in names {
            try Task.checkCancellation()
            try out.page(label)
            let part = Part(root,shared,out)
            out = ShieldText()
            try part.parse(zip.read(name))
            any = any || part.hasText
            out = part.out
        }
        guard any else { throw ShieldReadError.unreadable }
        return out.value
    }

    // One delegate per part, owned exclusively by the synchronous parse call.
    private final class Part:NSObject,XMLParserDelegate,@unchecked Sendable {
        let root:String, shared:[String]
        var out:ShieldText, items:[String] = [], hasText = false
        private var depth = 0, failed = false, inText = false, inValue = false, reference = false
        private var value = "", item = ""
        init(_ root:String,_ shared:[String],_ out:ShieldText) {
            self.root = root; self.shared = shared; self.out = out
        }

        func parse(_ data:Data) throws {
            // Restrict the encoding before checking for declarations. No DTD or entity expansion.
            guard !data.contains(0), let xml = String(data:data,encoding:.utf8),
                  !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else { throw ShieldReadError.unreadable }
            let parser = XMLParser(data:data)
            parser.shouldResolveExternalEntities = false
            parser.externalEntityResolvingPolicy = .never
            parser.delegate = self
            guard parser.parse(), parser.parserError == nil, depth == 0, !failed else { throw ShieldReadError.unreadable }
        }

        private func stop(_ parser:XMLParser) { failed = true; parser.abortParsing() }

        func parser(_ parser:XMLParser,didStartElement name:String,namespaceURI:String?,qualifiedName:String?,
                    attributes attrs:[String:String]) {
            let tag = name.split(separator:":").last
            depth += 1
            guard depth <= 128, depth != 1 || tag == Substring(root) else { stop(parser); return }
            do {
                switch tag {
                case "c": reference = attrs["t"] == "s"
                case "v": inValue = true; value = ""
                case "si": item = ""
                case "t": inText = true
                case "tab": try out.append("\t")
                case "br","lastRenderedPageBreak":
                    if root == "document", tag == "lastRenderedPageBreak" || attrs["w:type"] == "page" || attrs["type"] == "page" {
                        try out.page("Page")
                    } else { try out.append("\n") }
                default: break
                }
            } catch { stop(parser) }
        }

        func parser(_ parser:XMLParser,foundCharacters string:String) {
            do {
                if inText {
                    try out.append(string)
                    if root == "sst" { item += string }
                    if !string.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { hasText = true }
                } else if inValue {
                    value += string
                    if value.utf8.count > ShieldText.limit { stop(parser) }
                }
            } catch { stop(parser) }
        }

        func parser(_ parser:XMLParser,foundCDATA data:Data) {
            guard let text = String(data:data,encoding:.utf8) else { stop(parser); return }
            self.parser(parser,foundCharacters:text)
        }

        func parser(_ parser:XMLParser,didEndElement name:String,namespaceURI:String?,qualifiedName:String?) {
            depth -= 1
            do {
                switch name.split(separator:":").last {
                case "t": inText = false
                case "si":
                    guard items.count < 200_000 else { stop(parser); return }
                    items.append(item)
                case "v":
                    inValue = false
                    if reference {
                        guard let n = Int(value), shared.indices.contains(n) else { stop(parser); return }
                        value = shared[n]
                    }
                    if !value.isEmpty { hasText = true }
                    try out.append(value)
                case "c","tc": try out.append("\t")
                case "p","row","tr": try out.append("\n")
                default: break
                }
            } catch { stop(parser) }
        }
    }
}
