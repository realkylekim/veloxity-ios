import CryptoKit
import Foundation
import Security

/// The computers the person added. Kept on this device only, without any password in it.
@MainActor final class ComputerBook:ObservableObject {
    static let shared = ComputerBook()
    nonisolated static let folder = URL.applicationSupportDirectory.appending(path:"Computers",directoryHint:.isDirectory)
    @Published private(set) var all:[Computer] = []
    private let file:URL

    init(folder:URL = ComputerBook.folder) {
        file = folder.appending(path:"book.json")
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        all = (try? Data(contentsOf:file)).flatMap { try? JSONDecoder().decode([Computer].self,from:$0) } ?? []
    }
    subscript(_ id:UUID) -> Computer? { all.first { $0.id == id } }
    func save(_ computer:Computer) {
        if let at = all.firstIndex(where:{ $0.id == computer.id }) { all[at] = computer } else { all.append(computer) }
        write()
    }
    func edit(_ id:UUID,_ change:(inout Computer)->Void) {
        guard let at = all.firstIndex(where:{ $0.id == id }) else { return }
        change(&all[at])
        write()
    }
    func remove(_ id:UUID) {
        all.removeAll { $0.id == id }
        for index in all.indices where all[index].through == id { all[index].through = nil }
        ComputerVault.remove(id)
        ComputerTrust.forget(id)
        ComputerSearch.forget(id)
        Task { await IconStore.shared.forget(computer:id) }
        ComputerSettings.edit { set in set.first = set.first.filter { $0.value != id } }
        write()
    }
    private func write() { try? JSONEncoder().encode(all).write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication]) }

    /// What a Dot may use at all, its own first choice in front.
    func open(for agent:String) -> [Computer] {
        let first = ComputerSettings.load().first[agent]
        return all.filter { $0.mode(for:agent) != .disabled }.sorted { ($0.id == first ? 0 : 1,$1.used ?? .distantPast) < ($1.id == first ? 0 : 1,$0.used ?? .distantPast) }
    }
    /// A name the model wrote, or a part of it.
    func find(_ text:String,for agent:String) -> Computer? {
        let list = open(for:agent), text = text.lowercased()
        return list.first { $0.id.uuidString.lowercased() == text } ?? list.first { $0.name.lowercased() == text } ?? list.first { $0.name.lowercased().contains(text) }
    }
    func fresh(_ base:String) -> String {
        guard all.contains(where:{ $0.name == base }) else { return base }
        return (2...).lazy.map { base + " " + L10n.number($0) }.first { name in !self.all.contains { $0.name == name } }!
    }
}

/// Passwords and keys. They go from the keychain straight into a connection and nowhere else.
struct ComputerSecret:Codable,Equatable,Sendable {
    var password = "", key = "", passphrase = "", gateway = ""
    var isEmpty:Bool { self == Self() }
    /// Whatever a program prints, these never reach a model or a record.
    func hide(in text:String) -> String {
        [password,passphrase,gateway].filter { $0.count > 3 }.reduce(text) { $0.replacingOccurrences(of:$1,with:"•••") }
    }
}
enum ComputerVault {
    private static func query(_ id:UUID) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:(Bundle.main.bundleIdentifier ?? "Veloxity") + ".computer",kSecAttrAccount as String:id.uuidString]
    }
    static func load(_ id:UUID) -> ComputerSecret {
        var ask = query(id), found:CFTypeRef?
        ask[kSecReturnData as String] = true
        guard SecItemCopyMatching(ask as CFDictionary,&found) == errSecSuccess, let data = found as? Data else { return .init() }
        return (try? JSONDecoder().decode(ComputerSecret.self,from:data)) ?? .init()
    }
    @discardableResult static func save(_ secret:ComputerSecret,for id:UUID) -> Bool {
        remove(id)
        guard !secret.isEmpty, let data = try? JSONEncoder().encode(secret) else { return true }
        var item = query(id)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary,nil) == errSecSuccess
    }
    static func remove(_ id:UUID) { SecItemDelete(query(id) as CFDictionary) }
}

/// Which key each server showed when the person first agreed to it.
enum ComputerTrust {
    enum State:Equatable { case known, new, changed }
    private static let key = "computer.trust", line = NSLock()
    private static func all() -> [String:String] { UserDefaults.standard.dictionary(forKey:key) as? [String:String] ?? [:] }
    static func state(_ id:UUID,_ place:String,_ print:String) -> State {
        line.withLock { all()[id.uuidString + "/" + place] }.map { $0 == print ? .known : .changed } ?? .new
    }
    static func keep(_ id:UUID,_ place:String,_ print:String) { line.withLock { var now = all(); now[id.uuidString + "/" + place] = print; UserDefaults.standard.set(now,forKey:key) } }
    static func forget(_ id:UUID) { line.withLock { UserDefaults.standard.set(all().filter { !$0.key.hasPrefix(id.uuidString) },forKey:key) } }
}

/// Everything a Dot did on a computer, line by line. Only added to, and only the person can clear it.
struct ComputerDeed:Codable,Identifiable,Equatable,Sendable {
    enum Leave:String,Codable,Sendable { case free, asked, refused }
    var id = UUID()
    var at = Date()
    var computer:UUID, name:String, agent:String, tool:String, detail:String
    var leave = Leave.free
    var worked = true
}
actor ComputerAudit {
    static let shared = ComputerAudit()
    private let file:URL
    init(file:URL = ComputerBook.folder.appending(path:"deeds.jsonl")) { self.file = file }
    func add(_ deed:ComputerDeed) {
        guard var line = try? JSONEncoder().encode(deed) else { return }
        line.append(10)
        if let handle = try? FileHandle(forWritingTo:file) { defer { try? handle.close() }; _ = try? handle.seekToEnd(); try? handle.write(contentsOf:line) }
        else { try? line.write(to:file,options:.completeFileProtectionUntilFirstUserAuthentication) }
        // Long enough to look back months, short enough to open at once.
        if let size = try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize, size > 4_000_000 { keep(6000) }
    }
    func all(most:Int = 400) -> [ComputerDeed] {
        guard let text = try? String(contentsOf:file,encoding:.utf8) else { return [] }
        return text.split(separator:"\n").suffix(most).reversed().compactMap { try? JSONDecoder().decode(ComputerDeed.self,from:Data($0.utf8)) }
    }
    func erase() { try? FileManager.default.removeItem(at:file) }
    func erase(of agent:String) {
        guard let text = try? String(contentsOf:file,encoding:.utf8) else { return }
        let rest = text.split(separator:"\n").filter { (try? JSONDecoder().decode(ComputerDeed.self,from:Data($0.utf8)))?.agent != agent }
        if rest.isEmpty { erase() } else { try? (rest.joined(separator:"\n") + "\n").write(to:file,atomically:true,encoding:.utf8) }
    }
    private func keep(_ most:Int) {
        guard let text = try? String(contentsOf:file,encoding:.utf8) else { return }
        try? (text.split(separator:"\n").suffix(most).joined(separator:"\n") + "\n").write(to:file,atomically:true,encoding:.utf8)
    }
}
