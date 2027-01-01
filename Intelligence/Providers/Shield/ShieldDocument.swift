import Foundation
import PDFKit
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

struct ShieldText:Sendable {
    static let limit = 2 * 1024 * 1024
    private(set) var value = ""
    private var remaining = limit, pages = 0
    mutating func append(_ text:String) throws {
        remaining -= text.utf8.count
        guard remaining >= 0 else { throw ShieldReadError.unreadable }
        value += text
    }
    mutating func page(_ label:String) throws {
        pages += 1
        guard pages <= 200 else { throw ShieldReadError.unreadable }
        try append((pages == 1 ? "" : "\n") + "[\(label) \(pages)]\n")
    }
}

enum ShieldDocument {
    static func read(_ media:AIMedia) throws -> String {
        let data = media.data
        guard !data.isEmpty, data.count <= 64*1024*1024 else { throw ShieldReadError.unreadable }
        let mime = media.mime.lowercased().prefix { $0 != ";" }.trimmingCharacters(in:.whitespaces)
        let ext = ((media.name ?? "") as NSString).pathExtension.lowercased()
        let types = ["application/pdf":"pdf","text/rtf":"rtf","application/rtf":"rtf",
                     "text/plain":"txt","text/markdown":"md","text/x-markdown":"md","text/csv":"csv",
                     "application/json":"json","text/json":"json","text/html":"html","application/xhtml+xml":"html",
                     "application/vnd.openxmlformats-officedocument.wordprocessingml.document":"docx",
                     "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet":"xlsx",
                     "application/vnd.openxmlformats-officedocument.presentationml.presentation":"pptx"]
        let kind = types[mime] ?? ext
        let text:String
        switch kind {
        case "pdf": text = try pdf(data)
        case "docx","xlsx","pptx": text = try ShieldOffice.read(data,kind)
        case "rtf":
            guard data.count <= 8*1024*1024, data.starts(with:"{\\rtf".utf8),
                  data.last(where:{ ![9,10,13,32].contains($0) }) == 125 else { throw ShieldReadError.unreadable }
            // Never let the rich text importer interpret web content or load attachments.
            let raw = String(decoding:data,as:UTF8.self).lowercased()
            for tag in ["\\object","\\pict","\\bin","\\filetbl","\\includepicture","\\nextgraphic","\\fromhtml"]
                where raw.contains(tag) { throw ShieldReadError.unreadable }
            var depth = 0, escaped = false
            for byte in data {
                if escaped { escaped = false; continue }
                switch byte {
                case 92: escaped = true
                case 123: depth += 1
                case 125: depth -= 1
                default: break
                }
                guard (0...128).contains(depth) else { throw ShieldReadError.unreadable }
            }
            guard depth == 0 else { throw ShieldReadError.unreadable }
            text = try NSAttributedString(data:data,options:[.documentType:NSAttributedString.DocumentType.rtf],
                                          documentAttributes:nil).string
        case "txt","text","md","markdown","csv","json","html","htm":
            guard data.count <= ShieldText.limit*2+2 else { throw ShieldReadError.unreadable }
            let utf16 = data.starts(with:[0xff,0xfe]) || data.starts(with:[0xfe,0xff])
            let input = data.starts(with:[0xef,0xbb,0xbf]) ? data.dropFirst(3) : data
            guard let decoded = String(data:input,encoding:utf16 ? .utf16 : .utf8), !decoded.contains("\0")
            else { throw ShieldReadError.unreadable }
            switch kind {
            case "html","htm": text = try ShieldHTML.read(decoded)
            case "json":
                // Escaped characters should be visible to the same finder as literal ones.
                _ = try JSONSerialization.jsonObject(with:Data(decoded.utf8),options:.fragmentsAllowed)
                text = try jsonText(decoded)
            default: text = decoded
            }
        default: throw ShieldReadError.unreadable
        }
        guard text.utf8.count <= ShieldText.limit, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        else { throw ShieldReadError.unreadable }
        if ["rtf","txt","text","md","markdown"].contains(kind), text.contains("\u{c}") {
            var out = ShieldText()
            for page in text.split(separator:"\u{c}",omittingEmptySubsequences:false) {
                try out.page("Page"); try out.append(String(page))
            }
            return out.value
        }
        return text
    }

    private static func jsonText(_ input:String) throws -> String {
        guard input.contains("\\") else { return input }
        var out = ShieldText(), start = input.startIndex, quoted = false, escaped = false
        for i in input.indices {
            if escaped { escaped = false; continue }
            if input[i] == "\\" { escaped = true; continue }
            guard input[i] == "\"" else { continue }
            if quoted {
                let decoded = try JSONDecoder().decode(String.self,from:Data(input[start...i].utf8))
                try out.append("\"\(decoded)\"")
                start = input.index(after:i)
            } else {
                try out.append(String(input[start..<i])); start = i
            }
            quoted.toggle()
        }
        try out.append(String(input[start...]))
        return out.value
    }

    private static func pdf(_ data:Data) throws -> String {
        guard let pdf = PDFDocument(data:data), !pdf.isEncrypted, !pdf.isLocked, (1...200).contains(pdf.pageCount)
        else { throw ShieldReadError.unreadable }
        var out = ShieldText()
        for index in 0..<pdf.pageCount {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let page = pdf.page(at:index) else { throw ShieldReadError.unreadable }
                try out.page("Page")
                if let text = page.string, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                    try out.append(text)
                } else {
                    let bounds = page.bounds(for:.cropBox)
                    guard bounds.width.isFinite, bounds.height.isFinite, bounds.width >= 1, bounds.height >= 1
                    else { throw ShieldReadError.unreadable }
                    let scale = min(3,3000/max(bounds.width,bounds.height))
                    let canvas = try ShieldPicture.bitmap(Int(ceil(bounds.width*scale)),Int(ceil(bounds.height*scale)))
                    canvas.scaleBy(x:scale,y:scale)
                    page.draw(with:.cropBox,to:canvas)
                    guard let image = canvas.makeImage() else { throw ShieldReadError.unreadable }
                    let words = try ShieldPicture.read(image)
                    guard !words.isEmpty else { throw ShieldReadError.unreadable }
                    try out.append(words.map(\.string).joined(separator:"\n"))
                }
            }
        }
        return out.value
    }
}
