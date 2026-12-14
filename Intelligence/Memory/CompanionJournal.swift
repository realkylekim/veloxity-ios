import Foundation
import CryptoKit
import Security
import SQLite3
import NaturalLanguage

/// Local-only, one authenticated journal per owner/persona. Never include in account sync.
@MainActor enum CompanionJournal {
    struct Entry: Codable, Equatable, Identifiable {
        let id: UUID
        let revision: Int
        let kind: String
        let text: String
    }
    private enum Failure: Error { case invalid, unavailable, stale, index }
    private struct Event: Codable {
        let eventID: UUID
        let time: Date
        let subject: UUID
        let revision: Int
        let operation: Operation
        var value: Entry?
        enum Operation: String, Codable { case create, edit, delete }
    }
    private struct Journal: Codable {
        var version = 1
        var events = [Event]()

        // Retain the causality of edits and deletions without retaining superseded content.
        mutating func apply(_ operation: Event.Operation, previous: Entry?, value: Entry?) throws {
            guard let subject = previous?.id ?? value?.id else { throw Failure.invalid }
            if let previous {
                guard let index = events.lastIndex(where: { $0.subject == subject }),
                      events[index].value == previous else { throw Failure.stale }
                events[index].value = nil
            }
            events.append(Event(eventID: UUID(), time: Date(), subject: subject,
                                revision: (previous?.revision ?? 0) + 1, operation: operation, value: value))
        }

        func reduce() throws -> [Entry] {
            guard version == 1 else { throw Failure.invalid }
            var seen = Set<UUID>()
            var latest = [UUID: Int]()
            for (index, event) in events.enumerated() where seen.insert(event.eventID).inserted {
                let prior = latest[event.subject].map { events[$0] }
                guard event.revision == (prior?.revision ?? 0) + 1,
                      (event.operation == .create) == (prior == nil),
                      prior?.operation != .delete else { throw Failure.invalid }
                latest[event.subject] = index
            }
            return try latest.values.sorted(by: >).compactMap { index in
                let event = events[index]
                if event.operation == .delete { return nil }
                guard let entry = event.value, entry.id == event.subject,
                      entry.revision == event.revision else { throw Failure.invalid }
                return entry
            }
        }
    }

    private static func key(create: Bool) throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Veloxity") + ".companion",
            kSecAttrAccount as String: "journal-v1",
            kSecAttrSynchronizable as String: false
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { _, b in b } as CFDictionary, &result)
        if status == errSecSuccess, let bytes = result as? Data, bytes.count == 32 {
            return SymmetricKey(data: bytes)
        }
        guard create, status == errSecItemNotFound else { throw Failure.unavailable }
        let key = SymmetricKey(size: .bits256)
        var record = query
        record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        record[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        guard SecItemAdd(record as CFDictionary, nil) == errSecSuccess else { throw Failure.unavailable }
        return key
    }

    private static func location(_ id: String) throws -> URL {
        guard !id.isEmpty else { throw Failure.invalid }
        let name = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.applicationSupportDirectory.appending(path: "CompanionJournal/\(name)")
    }

    private static func load(_ id: String) throws -> Journal {
        let file = try location(id)
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return Journal() }
        let bytes = try AES.GCM.open(.init(combined: data), using: key(create: false),
                                     authenticating: Data(file.lastPathComponent.utf8))
        return try JSONDecoder().decode(Journal.self, from: bytes)
    }

    private static func save(_ journal: Journal, _ id: String) throws {
        let file = try location(id)
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try directory.setResourceValues(flags)
        guard let data = try AES.GCM.seal(JSONEncoder().encode(journal), using: key(create: true),
                                         authenticating: Data(file.lastPathComponent.utf8)).combined
        else { throw Failure.unavailable }
        try data.write(to: file, options: [.atomic, .completeFileProtection])
    }

    static func erase(_ id: String) throws {
        do { try FileManager.default.removeItem(at: location(id)) }
        catch CocoaError.fileNoSuchFile { return }
    }

    static func list(_ id: String) throws -> [Entry] { try load(id).reduce() }

    private static func validate(_ text: String) throws -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.utf8.count <= 4096, !clean.contains("\0") else { throw Failure.invalid }
        return clean
    }

    static func remember(_ id: String, kind: String, text: String) throws {
        guard ["preference","boundary","memory","commitment","repair","milestone"].contains(kind)
        else { throw Failure.invalid }
        let clean = try validate(text)
        var journal = try load(id)
        if try journal.reduce().contains(where: { $0.kind == kind && $0.text == clean }) { return }
        try journal.apply(.create, previous: nil, value: Entry(id: UUID(), revision: 1, kind: kind, text: clean))
        try save(journal, id)
    }

    static func edit(_ id: String, entry: Entry, text: String, kind: String? = nil) throws {
        let newKind = kind ?? entry.kind
        guard ["preference","boundary","memory","commitment","repair","milestone"].contains(newKind) else { throw Failure.invalid }
        let clean = try validate(text)
        var journal = try load(id)
        let entries = try journal.reduce()
        if entries.contains(where: { $0.id == entry.id && $0.kind == newKind && $0.text == clean }) { return }
        guard !entries.contains(where: { $0.kind == newKind && $0.text == clean }) else { throw Failure.invalid }
        try journal.apply(.edit, previous: entry,
                          value: Entry(id: entry.id, revision: entry.revision + 1, kind: newKind, text: clean))
        try save(journal, id)
    }

    static func forget(_ id: String, entry: Entry) throws {
        var journal = try load(id)
        guard try journal.reduce().contains(where: { $0.id == entry.id }) else { return }
        try journal.apply(.delete, previous: entry, value: nil)
        try save(journal, id)
    }

    private static func terms(_ text: String) -> String {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var words = [String]()
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            words.append(String(text[range]))
            return true
        }
        return words.joined(separator: " ")
    }

    private static func matches(_ entries: [Entry], _ query: String) throws -> [Int] {
        let keywords = ConversationalTurnAnalyzer.extractTopicKeywords(query)
        let sourceTerms = keywords.isEmpty ? terms(query).split(separator: " ").map(String.init) : keywords.sorted()
        let expression = sourceTerms.prefix(16).map {
            "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }.joined(separator: " OR ")
        guard !expression.isEmpty else { return [] }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(":memory:", &db) == SQLITE_OK,
              sqlite3_exec(db, "PRAGMA temp_store=MEMORY; CREATE VIRTUAL TABLE notes USING fts5(body); BEGIN", nil, nil, nil) == SQLITE_OK
        else { throw Failure.index }
        var insert: OpaquePointer?
        defer { sqlite3_finalize(insert) }
        guard sqlite3_prepare_v2(db, "INSERT INTO notes VALUES (?)", -1, &insert, nil) == SQLITE_OK else { throw Failure.index }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for entry in entries {
            guard sqlite3_bind_text(insert, 1, terms(entry.text), -1, transient) == SQLITE_OK,
                  sqlite3_step(insert) == SQLITE_DONE, sqlite3_reset(insert) == SQLITE_OK else { throw Failure.index }
        }
        var search: OpaquePointer?
        defer { sqlite3_finalize(search) }
        let sql = "SELECT rowid FROM notes WHERE notes MATCH ? ORDER BY rank, rowid LIMIT 24"
        guard sqlite3_prepare_v2(db, sql, -1, &search, nil) == SQLITE_OK,
              sqlite3_bind_text(search, 1, expression, -1, transient) == SQLITE_OK else { throw Failure.index }
        var hits = [Int]()
        while true {
            switch sqlite3_step(search) {
            case SQLITE_ROW: hits.append(Int(sqlite3_column_int64(search, 0)) - 1)
            case SQLITE_DONE: return hits
            default: throw Failure.index
            }
        }
    }

    static func context(_ id: String, query: String, budget: Int, includeRecall:Bool = true, dated:Bool = false) throws -> String {
        guard budget > 0 else { return "" }
        let journal = try load(id)
        let entries = try journal.reduce().filter { includeRecall || $0.kind == "boundary" }
        let dates = Dictionary(journal.events.map { ($0.subject,$0.time) },uniquingKeysWith:max)
        guard !entries.isEmpty else { return "" }
        let prompt = String(query.prefix(512))
        let hits = try matches(entries, prompt)
        var scores = Dictionary(uniqueKeysWithValues: hits.enumerated().map { ($0.element, 1 / Double($0.offset + 1)) })
        if hits.count > 1, let language = NLLanguageRecognizer.dominantLanguage(for: prompt),
           let model = NLEmbedding.sentenceEmbedding(for: language) {
            for i in hits {
                let distance = model.distance(between: prompt, and: String(entries[i].text.prefix(512)))
                if distance.isFinite { scores[i, default: 0] += max(0, 1 - distance) }
            }
        }
        let priority = ["boundary": 8.0, "repair": 4, "commitment": 3, "preference": 2]
        func weight(_ i: Int) -> Double { (priority[entries[i].kind] ?? 0) + (scores[i] ?? 0) }
        let order = entries.indices.filter { priority[entries[$0].kind] != nil || scores[$0] != nil }
            .sorted { weight($0) > weight($1) }
        var result = ""
        for i in order {
            let item = entries[i]
            var fields = ["kind":item.kind,"text":item.text]
            if dated { fields["recordedAt"] = dates[item.id]?.ISO8601Format() }
            let data = try JSONEncoder().encode(fields)
            let line = (result.isEmpty ? "" : "\n") + String(decoding: data, as: UTF8.self)
            if result.count + line.count <= budget { result += line }
        }
        return result
    }
}
