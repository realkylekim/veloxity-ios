import CryptoKit
import Foundation
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Files the person picked. Only their text and dates are indexed; the file stays where it is.
struct DocumentSource:PersonalProvider {
    let source = PersonalSource.documents
    func grant() async -> PersonalGrant { .granted }
    func ask() async -> PersonalGrant { .granted }

    struct Entry:Codable,Identifiable,Equatable,Sendable { var id:String; var name:String; var bookmark:Data; var added:Date; var folder:Bool }
    static func entries() -> [Entry] { (try? PersonalBox.shared.read([Entry].self,"documents")) ?? [] }
    static func keep(_ list:[Entry]) { try? PersonalBox.shared.write(list,"documents") }

    /// Called with a file or folder from the document picker.
    static func add(_ url:URL) throws {
        guard url.startAccessingSecurityScopedResource() else { throw AgentProblem("The file could not be opened.") }
        defer { url.stopAccessingSecurityScopedResource() }
        let mark = try url.bookmarkData(options:.minimalBookmark), folder = (try? url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) ?? false
        let id = SHA256.hash(data:Data(url.standardizedFileURL.path.utf8)).prefix(8).map { String(format:"%02x",$0) }.joined()
        keep(entries().filter { $0.id != id } + [Entry(id:id,name:url.lastPathComponent,bookmark:mark,added:Date(),folder:folder)])
    }
    static func remove(_ id:String) async {
        keep(entries().filter { $0.id != id })
        let gone = await PersonalGraph.shared.all(sources:[.documents]).filter { $0.ref == id }.map(\.id)
        await PersonalGraph.shared.remove(gone)
        await PersonalGraph.shared.save()
    }

    /// A format change (including a different file extension) may change
    /// how identical bytes are interpreted. Version the parser with the hash.
    static func fingerprint(_ bytes:Data,extension suffix:String) -> Data {
        var digest = SHA256()
        digest.update(data:Data("document-v1/\(suffix.lowercased())\u{0}".utf8))
        digest.update(data:bytes)
        return Data(digest.finalize())
    }

    static func priorParts(_ facts:[PersonalFact]) -> [Data:[String]] {
        var groups:[Data:[Int:String]] = [:], counts:[Data:Int] = [:]
        for fact in facts where fact.source == .documents {
            guard let chunk = fact.chunk, chunk.index >= 0, chunk.index < chunk.count else { continue }
            groups[chunk.digest,default:[:]][chunk.index] = fact.detail
            counts[chunk.digest] = chunk.count
        }
        var result:[Data:[String]] = [:]
        for (key,parts) in groups where parts.count == counts[key] {
            let ordered = (0..<parts.count).compactMap { parts[$0] }
            if ordered.count == parts.count { result[key] = ordered }
        }
        return result
    }

    func facts() async throws -> [PersonalFact] {
        var list:[PersonalFact] = []
        let entries = Self.entries()
        let allowed = Set(entries.map(\.id))
        // A digest can skip extraction only after the file is opened again
        // under the current authorization and all its bytes have been read.
        let saved = await PersonalGraph.shared.all(sources:[.documents]).filter { $0.ref.map(allowed.contains) == true }
        var parts = Self.priorParts(saved)
        for entry in entries {
            try Task.checkCancellation()
            var stale = false
            guard let url = try? URL(resolvingBookmarkData:entry.bookmark,bookmarkDataIsStale:&stale), url.startAccessingSecurityScopedResource() else { continue }
            defer { url.stopAccessingSecurityScopedResource() }
            let files:[URL]
            if entry.folder {
                let walk = FileManager.default.enumerator(at:url,includingPropertiesForKeys:[.contentModificationDateKey,.fileSizeKey],options:[.skipsHiddenFiles,.skipsPackageDescendants])
                files = Array((walk?.compactMap { $0 as? URL } ?? []).filter { !$0.hasDirectoryPath }.prefix(200))
            } else { files = [url] }
            for file in files {
                try Task.checkCancellation()
                guard let values = try? file.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]),
                      let size = values.fileSize, size < 24 * 1024 * 1024, let type = UTType(filenameExtension:file.pathExtension),
                      type.conforms(to:.text) || type.conforms(to:.rtf) || type.conforms(to:.pdf) || type.conforms(to:.image),
                      let bytes = try? Data(contentsOf:file,options:.uncached), bytes.count == size else { continue }
                let digest = Self.fingerprint(bytes,extension:file.pathExtension)
                if parts[digest] == nil {
                    guard let text = await Self.text(bytes,type:type), !text.isEmpty else { continue }
                    try Task.checkCancellation()
                    parts[digest] = Self.parts(text)
                }
                guard let chunks = parts[digest] else { continue }
                // Preserve the origin and order, including duplicate files in different subdirectories.
                let relative = entry.folder ? file.pathComponents.dropFirst(url.pathComponents.count).joined(separator:"/") : file.lastPathComponent
                for (index,part) in chunks.enumerated() {
                    var fact = PersonalFact(id:"doc-\(entry.id)-\(relative)-\(index)",kind:.document,title:file.lastPathComponent,detail:part,source:.documents)
                    fact.changed = values.contentModificationDate ?? Date(); fact.ref = entry.id
                    fact.chunk = .init(digest:digest,index:index,count:chunks.count)
                    list.append(fact)
                }
            }
        }
        return list
    }
    static func parts(_ text:String,size:Int = 900,most:Int = 40) -> [String] {
        guard size > 0, most > 0 else { return [] }
        var parts:[String] = [], now = ""
        for line in text.split(separator:"\n",omittingEmptySubsequences:true) {
            if now.count + line.count > size, !now.isEmpty { parts.append(now); now = "" }
            var rest = line[...]
            while let end = rest.index(rest.startIndex,offsetBy:size,limitedBy:rest.endIndex), end < rest.endIndex {
                parts.append(String(rest[..<end]))
                rest = rest[end...]
            }
            now += (now.isEmpty ? "" : "\n") + rest
            if parts.count >= most { return parts }
        }
        if !now.isEmpty { parts.append(now) }
        return parts
    }
    static func text(_ bytes:Data,type:UTType) async -> String? {
        if type.conforms(to:.pdf) {
            guard let file = PDFDocument(data:bytes), !file.isLocked else { return nil }
            var text = ""
            for index in 0..<min(60,file.pageCount) {
                guard !Task.isCancelled else { return nil }
                guard let page = file.page(at:index) else { continue }
                if let words = page.string, words.count > 20 { text += words + "\n" }
                else if let image = page.thumbnail(of:CGSize(width:1400,height:1900),for:.mediaBox).cgImage { text += await PhotoReader.words(image).joined(separator:"\n") + "\n" }
            }
            return text
        }
        if type.conforms(to:.image) {
            guard let source = CGImageSourceCreateWithData(bytes as CFData,nil), let image = CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:1800] as CFDictionary) else { return nil }
            return await PhotoReader.words(image).joined(separator:"\n")
        }
        if type.conforms(to:.rtf) || type.conforms(to:.html) {
            let kind:NSAttributedString.DocumentType = type.conforms(to:.rtf) ? .rtf : .html
            // HTML is read as plain text, so nothing in it is loaded.
            if kind == .rtf { return (try? NSAttributedString(data:bytes,options:[.documentType:kind],documentAttributes:nil))?.string }
        }
        guard type.conforms(to:.text) else { return nil }
        return String(data:bytes,encoding:.utf8).map { String($0.prefix(60000)) }
    }
}

/// What the app already remembers: the Companion's journal and what the person confirmed here.
struct MemorySource:PersonalProvider {
    let source = PersonalSource.memory
    func grant() async -> PersonalGrant { .granted }
    func ask() async -> PersonalGrant { .granted }
    func facts() async throws -> [PersonalFact] {
        let entries = await MainActor.run { (try? CompanionJournal.list(CompanionRuntime.primary)) ?? [] }
        return entries.map { entry in
            let kind:PersonalFact.Kind = ["preference","boundary"].contains(entry.kind) ? .preference : entry.kind == "commitment" ? .goal : .memory
            var fact = PersonalFact(id:"journal-" + entry.id.uuidString,kind:kind,title:String(entry.text.prefix(80)),detail:entry.text,source:.memory,standing:kind == .preference ? .preference : .confirmed)
            fact.tags = [entry.kind]
            return fact
        }
    }
}
