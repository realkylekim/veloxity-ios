import Foundation

/// A library on this device.
struct KnowledgeLibrary:Codable,Identifiable,Equatable,Sendable {
    var id:UUID
    var title:String
    var about = ""
    /// As the library writes it, such as eng or zho.
    var language = ""
    /// The day it was made, which is how recent its facts are.
    var edition = ""
    var creator = "", license = "", name = ""
    var articles = 0
    var bytes:Int64 = 0
    var file:String
    var on = true
    var added = Date()

    var url:URL { KnowledgeShelf.folder.appending(path:file) }
    var wiki:Bool { name.hasPrefix("wikipedia") || creator.lowercased().contains("wikipedia") }
    /// In the person's own language.
    var languageName:String {
        let codes = language.split(separator:",").map { code -> String in
            let two = Locale.Language(identifier:String(code)).languageCode?.identifier(.alpha2) ?? String(code)
            return Locale(identifier:Bundle.main.preferredLocalizations.first ?? "en").localizedString(forLanguageCode:two) ?? two
        }
        return codes.count > 3 ? BrowserAgent.say("%lld languages",codes.count) : codes.joined(separator:", ")
    }
}

/// Every library that is installed, and the open files behind them.
final class KnowledgeShelf:@unchecked Sendable {
    static let shared = KnowledgeShelf()
    static let changed = Notification.Name("knowledge.changed")
    static var folder:URL {
        var url = URL.applicationSupportDirectory.appending(path:"Knowledge")
        if !FileManager.default.fileExists(atPath:url.path) {
            try? FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
            // It can be fetched again, so it does not fill a backup.
            var rest = URLResourceValues()
            rest.isExcludedFromBackup = true
            try? url.setResourceValues(rest)
        }
        return url
    }
    private let lock = NSLock()
    private var list:[KnowledgeLibrary]
    private var open:[UUID:ZIMArchive] = [:]
    private static var index:URL { folder.appending(path:"libraries.json") }

    private init() { list = (try? Data(contentsOf:Self.index)).flatMap { try? JSONDecoder().decode([KnowledgeLibrary].self,from:$0) } ?? [] }
    var all:[KnowledgeLibrary] { lock.withLock { list } }
    var ready:[KnowledgeLibrary] { all.filter { $0.on && FileManager.default.fileExists(atPath:$0.url.path) } }

    func archive(_ library:KnowledgeLibrary) throws -> ZIMArchive {
        if let known = lock.withLock({ open[library.id] }) { return known }
        let made = try ZIMArchive(library.url)
        return lock.withLock { if let known = open[library.id] { return known }; open[library.id] = made; return made }
    }
    func library(_ id:UUID) -> KnowledgeLibrary? { all.first { $0.id == id } }
    /// Takes a finished file in. It is opened and read first, so a broken one never joins.
    @discardableResult func take(_ file:URL,move:Bool) throws -> KnowledgeLibrary {
        let archive = try ZIMArchive(file)
        guard let front = archive.front ?? archive.beginning("A",most:1).first ?? (try? archive.entry(0)) else { throw ZIMArchive.Fault(text:"The library is empty.") }
        _ = try archive.content(front)
        let size = (try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
        let name = archive.id.uuidString + ".zim", target = Self.folder.appending(path:name)
        var made = KnowledgeLibrary(id:archive.id,title:archive.metadata("Title") ?? file.deletingPathExtension().lastPathComponent,about:archive.metadata("Description") ?? "",language:archive.metadata("Language") ?? "",
            edition:String((archive.metadata("Date") ?? "").prefix(10)),creator:archive.metadata("Creator") ?? "",license:archive.metadata("License") ?? "",name:archive.metadata("Name") ?? "",bytes:Int64(size),file:name)
        // The counter lists every kind of file with how many there are.
        made.articles = (archive.metadata("Counter") ?? "").split(separator:";").filter { $0.hasPrefix("text/html") }.compactMap { $0.split(separator:"=").last.flatMap { Int($0) } }.reduce(0,+)
        if made.articles == 0 { made.articles = archive.count }
        if file.standardizedFileURL != target.standardizedFileURL {
            if FileManager.default.fileExists(atPath:target.path) { lock.withLock { open[archive.id] = nil }; try FileManager.default.removeItem(at:target) }
            if move { try FileManager.default.moveItem(at:file,to:target) } else { try FileManager.default.copyItem(at:file,to:target) }
        }
        try? FileManager.default.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:target.path)
        // A newer edition takes the place of the old one.
        let old = made.name.isEmpty ? [] : all.filter { $0.name == made.name && $0.id != made.id && $0.edition < made.edition && $0.language == made.language }
        lock.withLock { list.removeAll { $0.id == made.id }; list.append(made) }
        old.forEach(remove)
        keep()
        Task { await KnowledgeIndex.shared.build(made) }
        return made
    }
    func turn(_ id:UUID,on:Bool) { lock.withLock { if let at = list.firstIndex(where:{ $0.id == id }) { list[at].on = on } }; keep() }
    func remove(_ library:KnowledgeLibrary) {
        lock.withLock { open[library.id] = nil; list.removeAll { $0.id == library.id } }
        try? FileManager.default.removeItem(at:library.url)
        Task { await KnowledgeIndex.shared.forget(library.id) }
        keep()
    }
    private func keep() {
        let now = all
        try? JSONEncoder().encode(now).write(to:Self.index,options:.atomic)
        DispatchQueue.main.async { NotificationCenter.default.post(name:Self.changed,object:nil) }
    }
    func release() { for archive in lock.withLock({ Array(open.values) }) { archive.release() } }
}
