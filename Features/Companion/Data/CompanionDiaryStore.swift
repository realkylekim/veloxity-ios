import CryptoKit
import Foundation
import Security

/// One reflection, written by the character about a day you actually talked.
struct CompanionDiaryEntry: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let character: String
    /// Local calendar day when the conversation happened, "2026-12-19".
    let day: String
    let date: Date
    let title: String
    let body: String
    /// Everything below arrived later. Older pages simply go without.
    var mood: String?
    /// One line of yours from that day, word for word.
    var quote: String?
    var hearted: Bool?
    var note: String?
    /// How many of her turns have carried the note since you left it.
    var noteOffers: Int?

    var feeling: CompanionMood? { mood.flatMap(CompanionMood.init) }
}

/// Local calendar days are stored as keys, so travelling across time zones
/// never moves or duplicates a day that has already been recorded.
enum CompanionDay {
    static func key(_ date: Date, calendar: Calendar = .current) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func date(_ key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        // Noon exists on every day, including daylight-saving transitions.
        return gregorian.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    /// Days since you met, counting the first one and today.
    static func together(_ days: Set<String>, now: Date = .now, calendar: Calendar = .current) -> Int {
        guard let first = days.min().flatMap({ date($0, calendar: calendar) }),
              let today = date(key(now, calendar: calendar), calendar: calendar), first <= today else { return 0 }
        return (calendar.dateComponents([.day], from: first, to: today).day ?? 0) + 1
    }

    /// Consecutive days up to today. A streak is still alive this morning if
    /// you talked yesterday, and is over once a whole day passes.
    static func streak(_ days: Set<String>, now: Date = .now, calendar: Calendar = .current) -> Int {
        guard var cursor = date(key(now, calendar: calendar), calendar: calendar) else { return 0 }
        if !days.contains(key(cursor, calendar: calendar)) {
            cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor
        }
        var count = 0
        while days.contains(key(cursor, calendar: calendar)) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return count
    }

    static func week(of now: Date = .now, calendar: Calendar = .current) -> [Date] {
        guard let start = calendar.dateInterval(of: .weekOfYear, for: now)?.start else { return [now] }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }
}

/// Private, on-device record of interaction days and diary entries. Each
/// account and character has its own encrypted file, so a character can only
/// ever open its own diary. Nothing here is uploaded or backed up.
@MainActor final class CompanionDiaryStore: ObservableObject {
    enum Failure: Error { case keyUnavailable, corrupt }

    private struct Vault: Codable {
        var version = 1
        let character: String
        var days: Set<String> = []
        var entries: [CompanionDiaryEntry] = []
        var memories: [CompanionMemory]?
        /// Deleted on purpose, so it is not picked up a second time.
        var forgotten: Set<String>?
    }

    static let shared = CompanionDiaryStore()
    private let directory: URL
    private let keyProvider: (Bool) throws -> SymmetricKey
    private(set) var scope = ""
    private var temporary = false
    @Published private var vaults: [String: Vault] = [:]
    var available: Bool { !temporary && !scope.isEmpty }

    init(directory: URL? = nil, keyProvider: (() throws -> SymmetricKey)? = nil) {
        self.directory = directory ?? URL.applicationSupportDirectory.appending(path: "CompanionDiary", directoryHint: .isDirectory)
        if let keyProvider { self.keyProvider = { _ in try keyProvider() } }
        else { self.keyProvider = Self.keychainKey }
    }

    /// `scope` is the hashed account owner that Companion messages already use.
    func bind(_ scope: String, temporary: Bool) {
        self.temporary = temporary
        guard scope != self.scope else { return }
        self.scope = scope
        vaults.removeAll()
        // A character that has left the app leaves no diary behind.
        for id in Self.retired where !scope.isEmpty { try? FileManager.default.removeItem(at: file(id)) }
    }
    private static let retired = ["keqing"]

    func days(for character: CompanionCharacter) -> Set<String> { vault(character)?.days ?? [] }

    /// Newest first.
    func entries(for character: CompanionCharacter) -> [CompanionDiaryEntry] {
        (vault(character)?.entries ?? []).sorted { $0.day > $1.day }
    }

    func hasEntry(for character: CompanionCharacter, day: String) -> Bool {
        vault(character)?.entries.contains { $0.day == day } ?? false
    }

    /// Records days on which you and the character exchanged messages.
    func noteInteractions(_ dates: [Date], with character: CompanionCharacter, calendar: Calendar = .current) {
        guard var vault = vault(character) else { return }
        let days = vault.days.union(dates.map { CompanionDay.key($0, calendar: calendar) })
        guard days != vault.days else { return }
        vault.days = days
        try? save(vault)
    }

    /// Returns false if the character already wrote about that day.
    @discardableResult
    func add(_ entry: CompanionDiaryEntry) throws -> Bool {
        guard let character = CompanionCharacter(rawValue: entry.character), character.identity == character,
              var vault = vault(character), !vault.entries.contains(where: { $0.day == entry.day }) else { return false }
        vault.entries.append(entry)
        try save(vault)
        return true
    }

    // MARK: - Your side of the scrapbook

    func setHeart(_ hearted: Bool, on id: UUID, for character: CompanionCharacter) {
        edit(id, for: character) { $0.hearted = hearted ? true : nil }
    }

    func setNote(_ text: String?, on id: UUID, for character: CompanionCharacter) {
        let note = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        edit(id, for: character) {
            $0.note = note.isEmpty ? nil : String(note.prefix(140))
            $0.noteOffers = nil
        }
    }

    /// A note is new to her for a few turns, then it is simply on the page.
    func noteWasOffered(to character: CompanionCharacter) {
        guard let page = entries(for: character).prefix(7).first(where: { $0.note != nil && ($0.noteOffers ?? 0) < 3 }) else { return }
        edit(page.id, for: character) { $0.noteOffers = ($0.noteOffers ?? 0) + 1 }
    }

    private func edit(_ id: UUID, for character: CompanionCharacter, _ change: (inout CompanionDiaryEntry) -> Void) {
        guard var vault = vault(character), let i = vault.entries.firstIndex(where: { $0.id == id }) else { return }
        change(&vault.entries[i])
        try? save(vault)
    }

    /// Pinned first, then the newest.
    func memories(for character: CompanionCharacter) -> [CompanionMemory] {
        (vault(character)?.memories ?? []).sorted { $0.pinned == $1.pinned ? $0.date > $1.date : $0.pinned }
    }

    func learn(_ found: [CompanionMemory], about character: CompanionCharacter) {
        guard !found.isEmpty, var vault = vault(character) else { return }
        var kept = vault.memories ?? []
        var known = Set(kept.map { CompanionMemory.key($0.text) }).union(vault.forgotten ?? [])
        for memory in found where known.insert(CompanionMemory.key(memory.text)).inserted { kept.append(memory) }
        guard kept.count != vault.memories?.count ?? 0 else { return }
        // Pins never fall off the end.
        while kept.count > 40, let i = kept.firstIndex(where: { !$0.pinned }) { kept.remove(at: i) }
        vault.memories = kept
        try? save(vault)
    }

    func pin(_ pinned: Bool, memory id: UUID, for character: CompanionCharacter) {
        guard var vault = vault(character), let i = vault.memories?.firstIndex(where: { $0.id == id }) else { return }
        vault.memories?[i].pinned = pinned
        try? save(vault)
    }

    func forget(_ id: UUID, for character: CompanionCharacter) {
        guard var vault = vault(character), let i = vault.memories?.firstIndex(where: { $0.id == id }),
              let memory = vault.memories?.remove(at: i) else { return }
        vault.forgotten = (vault.forgotten ?? []).union([CompanionMemory.key(memory.text)])
        try? save(vault)
    }

    func clear(_ character: CompanionCharacter) {
        guard !scope.isEmpty else { return }
        let id = character.identity.id
        try? FileManager.default.removeItem(at: file(id))
        vaults[id] = nil
    }

    // MARK: - Encrypted files

    private func file(_ id: String) -> URL {
        let digest = SHA256.hash(data: Data((scope + "\u{0}" + id).utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: digest + ".diary", directoryHint: .notDirectory)
    }

    private func vault(_ character: CompanionCharacter) -> Vault? {
        guard available else { return nil }
        let id = character.identity.id
        if let vault = vaults[id] { return vault }
        do {
            // Not published: a view may be reading this for the first time.
            return try load(id)
        } catch { return nil }
    }

    private func load(_ id: String) throws -> Vault {
        let url = file(id)
        let sealed: Data
        do { sealed = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return Vault(character: id) }
        let plain = try AES.GCM.open(.init(combined: sealed), using: keyProvider(false),
                                     authenticating: Data(url.lastPathComponent.utf8))
        let vault = try JSONDecoder().decode(Vault.self, from: plain)
        guard vault.version == 1, vault.character == id else { throw Failure.corrupt }
        return vault
    }

    private func save(_ vault: Vault) throws {
        let url = file(vault.character)
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let sealed = try AES.GCM.seal(JSONEncoder().encode(vault), using: keyProvider(true),
                                      authenticating: Data(url.lastPathComponent.utf8))
        guard let data = sealed.combined else { throw Failure.keyUnavailable }
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        vaults[vault.character] = vault
    }

    private static func keychainKey(create: Bool) throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Veloxity") + ".companiondiary",
            kSecAttrAccount as String: "diary-master-v1",
            kSecAttrSynchronizable as String: false
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { _, new in new } as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 { return SymmetricKey(data: data) }
        guard create, status == errSecItemNotFound else { throw Failure.keyUnavailable }
        let key = SymmetricKey(size: .bits256)
        var record = query
        record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        record[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        guard SecItemAdd(record as CFDictionary, nil) == errSecSuccess else { throw Failure.keyUnavailable }
        return key
    }
}
