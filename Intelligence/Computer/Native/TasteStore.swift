import Combine
import Foundation

/// One atomic document keeps an import from applying only some of its programs.
@MainActor final class TasteStore:ObservableObject {
    static let shared = TasteStore()
    private struct Entry:Codable {
        let computer:UUID, program:String, taste:ControlTaste
    }
    private struct Book:Codable {
        var version = 1, entries:[Entry] = []
    }
    private static let limit = 1_048_576
    private enum Limit:LocalizedError {
        case exceeded
        var errorDescription:String? { L10n.string("The control settings are too large.",table:.computer) }
    }
    private let file:URL
    private var loadFailure:Error?
    private var book = Book(), data = Data(#"{"version":1,"entries":[]}"#.utf8)
    @Published private(set) var change = 0
    @Published private(set) var problem:Error?

    init(folder:URL = URL.applicationSupportDirectory.appending(path:"Computers/taste",directoryHint:.isDirectory)) {
        file = folder.appending(path:"controls.json")
        do {
            let bytes = try Self.read(file)
            book = try Self.decode(bytes); data = bytes
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // A new installation has no preferences yet.
        } catch { loadFailure = error; problem = error }
    }
    func load(_ computer:UUID,_ program:String) -> ControlTaste {
        let name = program.lowercased()
        return book.entries.first { $0.computer == computer && $0.program == name }?.taste ?? .init()
    }
    @discardableResult func save(_ taste:ControlTaste,_ computer:UUID,_ program:String) -> Bool {
        do {
            let name = program.lowercased()
            try Self.validate(name,taste)
            var next = book
            next.entries.removeAll { $0.computer == computer && $0.program == name }
            if !taste.isUsual { next.entries.append(Entry(computer:computer,program:name,taste:taste)) }
            try write(next)
            return true
        } catch { problem = error; return false }
    }
    @discardableResult func reset(_ computer:UUID,_ program:String) -> Bool { save(.init(),computer,program) }
    @discardableResult func reset() -> Bool {
        do { try write(Book(),reset:true); return true }
        catch { problem = error; return false }
    }
    func export() -> Data { data }
    // Bound the read itself, even if a document provider changes the file after reporting its size.
    private static func read(_ url:URL) throws -> Data {
        let values = try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey])
        guard values.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
        if let size = values.fileSize, size > limit { throw Limit.exceeded }
        let handle = try FileHandle(forReadingFrom:url)
        var bytes = Data()
        while let chunk = try handle.read(upToCount:limit + 1 - bytes.count), !chunk.isEmpty {
            bytes.append(chunk)
            if bytes.count > limit { throw Limit.exceeded }
        }
        try handle.close()
        return bytes
    }
    func `import`(_ url:URL) throws { try self.import(Self.read(url)) }
    func `import`(_ bytes:Data) throws {
        let incoming = try Self.decode(bytes)
        var next = book
        for entry in incoming.entries {
            next.entries.removeAll { $0.computer == entry.computer && $0.program == entry.program }
            if !entry.taste.isUsual { next.entries.append(entry) }
        }
        try write(next)
    }
    private func write(_ next:Book,reset:Bool = false) throws {
        // An unreadable or newer file must survive an ordinary preference change.
        if let loadFailure, !reset { throw loadFailure }
        guard next.entries.count <= 256 else { throw Limit.exceeded }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        let bytes = try encoder.encode(next)
        guard bytes.count <= Self.limit else { throw Limit.exceeded }
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try bytes.write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        book = next; data = bytes; loadFailure = nil; problem = nil; change &+= 1
    }
    private static func decode(_ bytes:Data) throws -> Book {
        guard bytes.count <= limit else { throw Limit.exceeded }
        let incoming = try JSONDecoder().decode(Book.self,from:bytes)
        guard incoming.version == 1, incoming.entries.count <= 256 else { throw CocoaError(.fileReadCorruptFile) }
        var seen:[UUID:Set<String>] = [:], result = Book()
        for entry in incoming.entries {
            let name = entry.program.lowercased()
            guard seen[entry.computer,default:[]].insert(name).inserted else { throw CocoaError(.fileReadCorruptFile) }
            try validate(name,entry.taste)
            result.entries.append(Entry(computer:entry.computer,program:name,taste:entry.taste))
        }
        return result
    }
    private static func validate(_ program:String,_ taste:ControlTaste) throws {
        func valid(_ s:String,_ limit:Int = 512) -> Bool {
            s.utf8.count <= limit && !s.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
                && !s.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || $0.properties.isBidiControl }
        }
        let tools = taste.tools ?? []
        guard taste.version == 1, valid(program,1024), (32...96).contains(taste.touch), (120...640).contains(taste.sidebar),
              tools.count <= 128, Set(tools).count == tools.count, taste.added.count <= 128, Set(taste.added).count == taste.added.count,
              taste.hidden.count <= 256, taste.sizes.count <= 256, taste.icons.count <= 256, taste.names.count <= 256,
              taste.keys.count <= 256 else { throw CocoaError(.fileReadCorruptFile) }
        let gestures = [taste.hold,taste.twice,taste.swipeLeading,taste.swipeTrailing].compactMap { $0 }
        guard (tools + taste.added + gestures).allSatisfy({ valid($0) }), taste.hidden.allSatisfy({ valid($0) }),
              taste.sizes.keys.allSatisfy({ valid($0) }), taste.look.map({ valid($0,64) }) ?? true,
              taste.names.allSatisfy({ valid($0.key) && valid($0.value,256) }),
              taste.icons.allSatisfy({ valid($0.key) && valid($0.value,128) }),
              taste.keys.allSatisfy({ valid($0.key) && valid($0.value,128) }) else { throw CocoaError(.fileReadCorruptFile) }
    }

    nonisolated static func key(_ node:PartNode,_ tree:PartTree) -> String {
        if let command = CommandSense.read(node),
           !tree.nodes.values.contains(where:{ $0.id != node.id && CommandSense.read($0) == command }) { return command.rawValue }
        return path(node,tree)
    }
    // A whole toolbar needs only one count of the commands in the window.
    nonisolated static func keys(_ nodes:[PartNode],_ tree:PartTree) -> [String:String] {
        var counts:[PartCommand:Int] = [:], result:[String:String] = [:]
        for node in tree.nodes.values {
            if let command = CommandSense.read(node) { counts[command,default:0] += 1 }
        }
        for node in nodes {
            if let command = CommandSense.read(node), counts[command] == 1 { result[node.id] = command.rawValue }
            else { result[node.id] = path(node,tree) }
        }
        return result
    }
    nonisolated private static func path(_ node:PartNode,_ tree:PartTree) -> String {
        var current:PartNode? = node, names:[String] = [], seen:Set<String> = [], remaining = 512
        while let part = current, part.kind != .window, seen.insert(part.id).inserted, seen.count <= 64 {
            let caption = part.name.isEmpty && part.kind == .item ? part.text : part.name
            var name = caption.utf8.count <= 512 ? CommandSense.title(caption).replacingOccurrences(of:"/",with:"∕") : ""
            if names.isEmpty && (name.isEmpty || name.utf8.count > remaining) {
                name = part.icon.isEmpty || part.icon.utf8.count > remaining ? "\(part.kind.rawValue)[\(part.at)]" : part.icon
            }
            if !name.isEmpty && name != names.last {
                guard name.utf8.count <= remaining else { break }
                names.append(name); remaining -= name.utf8.count + 1
            }
            current = tree.parent(of:part.id)
        }
        return names.isEmpty ? node.kind.rawValue : names.reversed().joined(separator:"/")
    }
}
