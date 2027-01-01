import Foundation
import CryptoKit
import Security
import SQLite3
import NaturalLanguage

/// Encrypted local-first per-Dot journal persistence with an in-memory SQLite3 FTS5 index.
/// Plaintext entries never touch disk outside AES-256-GCM authenticated ciphertext.
final class DotJournalStore {
    enum Failure: LocalizedError {
        case invalidDotId
        case keyUnavailable
        case corruptStore
        case entryNotFound
        case indexFailure

        var errorDescription: String? {
            switch self {
            case .invalidDotId: L10n.string("dots.dot_journal.invalid_dot_identifier", table: .dots)
            case .keyUnavailable: L10n.string("dots.dot_journal.device_journal_key_is_locked", table: .dots)
            case .corruptStore: L10n.string("dots.dot_journal.journal_database_failed_integrity_verifica", table: .dots)
            case .entryNotFound: L10n.string("dots.dot_journal.journal_entry_could_not_be", table: .dots)
            case .indexFailure: L10n.string("dots.dot_journal.search_index_could_not_be", table: .dots)
            }
        }
    }

    struct VaultPayload: Codable {
        var schemaVersion: Int = 1
        var dotId: String
        var revision: Int = 0
        var entries: [DotJournalEntry] = []
        var knowledgeNodes: [DotKnowledgeNode] = []
        var dreamingSessions: [DotDreamingSession] = []
        var checkpoints: [DotJournalCheckpoint] = []
        var policy: DotJournalPolicy = .init()
        var syncCursor: Int64 = 0
        var lastSyncedAt: Date? = nil
    }

    struct FTSHit: Sendable {
        let entryId: UUID
        let rank: Int
    }

    private let directory: URL
    private let keyProvider: (Bool) throws -> SymmetricKey
    private let lock = NSRecursiveLock()
    private var cache: [String: VaultPayload] = [:]
    private var ftsDatabases: [String: OpaquePointer] = [:]

    static let shared = DotJournalStore()

    init(
        directory: URL? = nil,
        keyProvider: (() throws -> SymmetricKey)? = nil
    ) {
        self.directory = directory ?? URL.applicationSupportDirectory.appending(path: "DotJournals", directoryHint: .isDirectory)
        if let keyProvider {
            self.keyProvider = { _ in try keyProvider() }
        } else {
            self.keyProvider = { create in try Self.keychainKey(create: create) }
        }
    }

    deinit {
        lock.lock()
        for db in ftsDatabases.values { sqlite3_close(db) }
        ftsDatabases.removeAll()
        lock.unlock()
    }

    // MARK: - Keychain & Disk Encryption

    private static func keychainKey(create: Bool) throws -> SymmetricKey {
        let service = (Bundle.main.bundleIdentifier ?? "Veloxity") + ".dotjournal"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "journal-master-v1",
            kSecAttrSynchronizable as String: false
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { _, new in new } as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 {
            return SymmetricKey(data: data)
        }
        guard create, status == errSecItemNotFound else { throw Failure.keyUnavailable }
        let key = SymmetricKey(size: .bits256)
        var record = query
        record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        record[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        guard SecItemAdd(record as CFDictionary, nil) == errSecSuccess else { throw Failure.keyUnavailable }
        return key
    }

    func databaseURL(for dotId: String) throws -> URL {
        let clean = dotId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw Failure.invalidDotId }
        let digest = SHA256.hash(data: Data(clean.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: "\(digest).djdb", directoryHint: .notDirectory)
    }

    private func loadPayload(dotId: String) throws -> VaultPayload {
        if let cached = cache[dotId] { return cached }
        let fileURL = try databaseURL(for: dotId)
        let cipherData: Data
        do {
            cipherData = try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            let fresh = VaultPayload(dotId: dotId)
            cache[dotId] = fresh
            return fresh
        }
        let key = try keyProvider(false)
        let box = try AES.GCM.SealedBox(combined: cipherData)
        let plain: Data
        do {
            plain = try AES.GCM.open(box, using: key, authenticating: Data(fileURL.lastPathComponent.utf8))
        } catch {
            throw Failure.corruptStore
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let payload = try? decoder.decode(VaultPayload.self, from: plain),
              payload.schemaVersion == 1, payload.dotId == dotId else {
            throw Failure.corruptStore
        }
        cache[dotId] = payload
        return payload
    }

    private func savePayload(_ payload: VaultPayload) throws {
        let fileURL = try databaseURL(for: payload.dotId)
        var dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try dir.setResourceValues(resourceValues)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let plain = try encoder.encode(payload)
        let key = try keyProvider(true)
        guard let combined = try AES.GCM.seal(
            plain,
            using: key,
            authenticating: Data(fileURL.lastPathComponent.utf8)
        ).combined else {
            throw Failure.keyUnavailable
        }
        try combined.write(to: fileURL, options: [.atomic, .completeFileProtection])
        cache[payload.dotId] = payload
    }

    // MARK: - SQLite3 FTS5 Index (Tokenized via NLTokenizer for CJK + EN)

    static func tokenizeForIndex(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = trimmed
        var tokens = [String]()
        tokenizer.enumerateTokens(in: trimmed.startIndex..<trimmed.endIndex) { range, _ in
            let token = String(trimmed[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !token.isEmpty { tokens.append(token.lowercased()) }
            return true
        }
        return tokens.joined(separator: " ")
    }

    private func rebuildFTSIndex(dotId: String, entries: [DotJournalEntry]) throws -> OpaquePointer {
        if let existing = ftsDatabases[dotId] {
            sqlite3_close(existing)
            ftsDatabases.removeValue(forKey: dotId)
        }
        var db: OpaquePointer?
        guard sqlite3_open(":memory:", &db) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            throw Failure.indexFailure
        }
        let schemaSQL = """
        PRAGMA temp_store=MEMORY;
        CREATE VIRTUAL TABLE entries_fts USING fts5(
            entry_id UNINDEXED,
            title,
            body,
            summary,
            tags,
            source_title,
            tokenize='unicode61'
        );
        """
        guard sqlite3_exec(db, schemaSQL, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw Failure.indexFailure
        }
        try insertEntries(entries.filter { !$0.isDeleted }, into: db)
        ftsDatabases[dotId] = db
        return db
    }

    private func ensureFTSIndex(dotId: String, entries: [DotJournalEntry]) throws -> OpaquePointer {
        if let existing = ftsDatabases[dotId] { return existing }
        return try rebuildFTSIndex(dotId: dotId, entries: entries)
    }

    private func insertEntries(_ entries: [DotJournalEntry], into db: OpaquePointer) throws {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "INSERT INTO entries_fts(entry_id, title, body, summary, tags, source_title) VALUES (?, ?, ?, ?, ?, ?)"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw Failure.indexFailure }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for entry in entries {
            let fields = [
                entry.id.uuidString,
                Self.tokenizeForIndex(entry.title),
                Self.tokenizeForIndex(entry.body),
                Self.tokenizeForIndex(entry.summary),
                Self.tokenizeForIndex(entry.tags.joined(separator: " ")),
                Self.tokenizeForIndex(entry.source.sourceTitle ?? "")
            ]
            for (col, value) in fields.enumerated() {
                guard sqlite3_bind_text(stmt, Int32(col + 1), value, -1, transient) == SQLITE_OK else {
                    throw Failure.indexFailure
                }
            }
            guard sqlite3_step(stmt) == SQLITE_DONE, sqlite3_reset(stmt) == SQLITE_OK else {
                throw Failure.indexFailure
            }
        }
    }

    private func syncFTSMutation(dotId: String, entries: [DotJournalEntry]) throws {
        // Keep index strictly consistent with active entries
        _ = try rebuildFTSIndex(dotId: dotId, entries: entries)
    }

    func ftsSearch(dotId: String, query: String, limit: Int = 64) throws -> [FTSHit] {
        lock.lock()
        defer { lock.unlock() }
        let payload = try loadPayload(dotId: dotId)
        let db = try ensureFTSIndex(dotId: dotId, entries: payload.entries)
        let words = Self.tokenizeForIndex(query).split(separator: " ").prefix(24)
        guard !words.isEmpty else { return [] }
        let matchExpr = words.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }.joined(separator: " OR ")
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "SELECT entry_id FROM entries_fts WHERE entries_fts MATCH ? ORDER BY bm25(entries_fts, 0.0, 4.0, 1.5, 2.5, 3.0, 1.2) LIMIT ?"
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK,
              sqlite3_bind_text(stmt, 1, matchExpr, -1, transient) == SQLITE_OK,
              sqlite3_bind_int(stmt, 2, Int32(max(1, limit))) == SQLITE_OK else {
            throw Failure.indexFailure
        }
        var hits = [FTSHit]()
        var rank = 0
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                if let ptr = sqlite3_column_text(stmt, 0),
                   let id = UUID(uuidString: String(cString: ptr)) {
                    hits.append(FTSHit(entryId: id, rank: rank))
                    rank += 1
                }
            case SQLITE_DONE:
                return hits
            default:
                throw Failure.indexFailure
            }
        }
    }

    // MARK: - Entries CRUD

    func loadEntries(dotId: String, includeDeleted: Bool = false) throws -> [DotJournalEntry] {
        lock.lock()
        defer { lock.unlock() }
        let payload = try loadPayload(dotId: dotId)
        let filtered = includeDeleted ? payload.entries : payload.entries.filter { !$0.isDeleted }
        return filtered.sorted { lhs, rhs in
            if lhs.eventAt != rhs.eventAt { return lhs.eventAt > rhs.eventAt }
            return lhs.createdAt > rhs.createdAt
        }
    }

    func entry(dotId: String, id: UUID) throws -> DotJournalEntry? {
        lock.lock()
        defer { lock.unlock() }
        return try loadPayload(dotId: dotId).entries.first { $0.id == id && !$0.isDeleted }
    }

    func entry(dotId: String, eventId: UUID) throws -> DotJournalEntry? {
        lock.lock()
        defer { lock.unlock() }
        return try loadPayload(dotId: dotId).entries.first { $0.eventId == eventId }
    }

    func revision(for dotId: String) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        return try loadPayload(dotId: dotId).revision
    }

    func upsert(_ entry: DotJournalEntry) throws {
        lock.lock()
        defer { lock.unlock() }
        var payload = try loadPayload(dotId: entry.dotId)
        var sanitized = entry
        if sanitized.contentHash.isEmpty { sanitized.refreshContentHash() }
        if let idx = payload.entries.firstIndex(where: { $0.id == sanitized.id }) {
            payload.entries[idx] = sanitized
        } else {
            payload.entries.append(sanitized)
        }
        payload.revision += 1
        try savePayload(payload)
        try syncFTSMutation(dotId: entry.dotId, entries: payload.entries)
    }

    func replaceAllEntries(_ entries: [DotJournalEntry], for dotId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var payload = try loadPayload(dotId: dotId)
        payload.entries = entries
        payload.revision += 1
        try savePayload(payload)
        try syncFTSMutation(dotId: dotId, entries: payload.entries)
    }

    @discardableResult
    func updateUserEdit(
        dotId: String,
        id: UUID,
        title: String,
        body: String,
        summary: String? = nil,
        kind: DotJournalEntryKind,
        tags: [String],
        importance: Double
    ) throws -> DotJournalEntry {
        lock.lock()
        defer { lock.unlock() }
        var payload = try loadPayload(dotId: dotId)
        guard let idx = payload.entries.firstIndex(where: { $0.id == id && !$0.isDeleted }) else {
            throw Failure.entryNotFound
        }
        var updated = payload.entries[idx]
        updated.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.summary = (summary ?? String(updated.body.prefix(180))).trimmingCharacters(in: .whitespacesAndNewlines)
        updated.kind = kind
        updated.tags = Array(Set(tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
        updated.importance = min(1.0, max(0.0, importance))
        updated.isUserEdited = true
        updated.updatedAt = Date()
        updated.version += 1
        updated.refreshContentHash()
        if updated.syncAuthorized && payload.policy.cloudSyncAuthorized && updated.sensitivity != .localOnlyPrivate {
            updated.syncState = .pendingUpload
        }
        payload.entries[idx] = updated
        payload.revision += 1
        try savePayload(payload)
        try syncFTSMutation(dotId: dotId, entries: payload.entries)
        return updated
    }

    @discardableResult
    func toggleFavorite(dotId: String, id: UUID) throws -> DotJournalEntry {
        lock.lock()
        defer { lock.unlock() }
        var payload = try loadPayload(dotId: dotId)
        guard let idx = payload.entries.firstIndex(where: { $0.id == id && !$0.isDeleted }) else {
            throw Failure.entryNotFound
        }
        var updated = payload.entries[idx]
        updated.isFavorite.toggle()
        updated.updatedAt = Date()
        updated.version += 1
        updated.refreshContentHash()
        if updated.syncAuthorized && payload.policy.cloudSyncAuthorized && updated.sensitivity != .localOnlyPrivate {
            updated.syncState = .pendingUpload
        }
        payload.entries[idx] = updated
        payload.revision += 1
        try savePayload(payload)
        return updated
    }

    func softDelete(dotId: String, id: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        var payload = try loadPayload(dotId: dotId)
        guard let idx = payload.entries.firstIndex(where: { $0.id == id && !$0.isDeleted }) else {
            throw Failure.entryNotFound
        }
        var tombstone = payload.entries[idx]
        tombstone.deletedAt = Date()
        tombstone.updatedAt = Date()
        tombstone.version += 1
        tombstone.syncState = .deleted
        // Scrub sensitive content immediately on local deletion while keeping tombstone ID/version for sync.
        tombstone.title = ""
        tombstone.body = ""
        tombstone.summary = ""
        tombstone.tags = []
        tombstone.conflictSnapshot = nil
        payload.entries[idx] = tombstone
        payload.revision += 1
        try savePayload(payload)
        try syncFTSMutation(dotId: dotId, entries: payload.entries)
    }

    func eraseAll(dotId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        if let db = ftsDatabases.removeValue(forKey: dotId) {
            sqlite3_close(db)
        }
        cache.removeValue(forKey: dotId)
        let fileURL = try databaseURL(for: dotId)
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch CocoaError.fileNoSuchFile {
            return
        }
    }

    // MARK: - Policy, Cross-Reference Stores & Sync Cursor

    func policy(for dotId: String) throws -> DotJournalPolicy {
        lock.lock()
        defer { lock.unlock() }
        return try loadPayload(dotId: dotId).policy
    }

    func savePolicy(_ policy: DotJournalPolicy, for dotId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var payload = try loadPayload(dotId: dotId)
        payload.policy = policy
        payload.revision += 1
        try savePayload(payload)
    }

    func knowledgeNodes(for dotId: String) throws -> [DotKnowledgeNode] {
        lock.lock()
        defer { lock.unlock() }
        return try loadPayload(dotId: dotId).knowledgeNodes.sorted { $0.updatedAt > $1.updatedAt }
    }

    func upsertKnowledgeNode(_ node: DotKnowledgeNode) throws {
        lock.lock()
        defer { lock.unlock() }
        var payload = try loadPayload(dotId: node.dotId)
        if let idx = payload.knowledgeNodes.firstIndex(where: { $0.id == node.id || $0.topic.caseInsensitiveCompare(node.topic) == .orderedSame }) {
            var merged = payload.knowledgeNodes[idx]
            merged.distilledFact = node.distilledFact
            merged.sourceEntryIds = Array(Set(merged.sourceEntryIds + node.sourceEntryIds))
            merged.tags = Array(Set(merged.tags + node.tags)).sorted()
            merged.confidence = max(merged.confidence, node.confidence)
            merged.updatedAt = node.updatedAt
            payload.knowledgeNodes[idx] = merged
        } else {
            payload.knowledgeNodes.append(node)
        }
        payload.revision += 1
        try savePayload(payload)
    }

    func dreamingSessions(for dotId: String) throws -> [DotDreamingSession] {
        lock.lock()
        defer { lock.unlock() }
        return try loadPayload(dotId: dotId).dreamingSessions.sorted { $0.createdAt > $1.createdAt }
    }

    func appendDreamingSession(_ session: DotDreamingSession) throws {
        lock.lock()
        defer { lock.unlock() }
        var payload = try loadPayload(dotId: session.dotId)
        payload.dreamingSessions.append(session)
        payload.revision += 1
        try savePayload(payload)
    }

    func checkpoints(for dotId: String) throws -> [DotJournalCheckpoint] {
        lock.lock()
        defer { lock.unlock() }
        return try loadPayload(dotId: dotId).checkpoints.sorted { $0.createdAt > $1.createdAt }
    }

    func appendCheckpoint(_ checkpoint: DotJournalCheckpoint) throws {
        lock.lock()
        defer { lock.unlock() }
        var payload = try loadPayload(dotId: checkpoint.dotId)
        payload.checkpoints.append(checkpoint)
        payload.revision += 1
        try savePayload(payload)
    }

    func syncMetadata(for dotId: String) throws -> (cursor: Int64, lastSyncedAt: Date?) {
        lock.lock()
        defer { lock.unlock() }
        let payload = try loadPayload(dotId: dotId)
        return (payload.syncCursor, payload.lastSyncedAt)
    }

    func updateSyncMetadata(dotId: String, cursor: Int64, syncedAt: Date) throws {
        lock.lock()
        defer { lock.unlock() }
        var payload = try loadPayload(dotId: dotId)
        payload.syncCursor = max(payload.syncCursor, cursor)
        payload.lastSyncedAt = syncedAt
        try savePayload(payload)
    }

    // MARK: - Export

    static func exportMarkdown(entries: [DotJournalEntry], dotName: String) -> String {
        let iso = ISO8601DateFormatter()
        var lines = [
            "# \(dotName) — Dot Journal",
            "",
            "Exported: \(iso.string(from: Date())) · Entries: \(entries.count)",
            ""
        ]
        for entry in entries where !entry.isDeleted {
            lines.append("---")
            lines.append("## \(entry.title)")
            lines.append("- **Kind**: \(entry.kind.title) (`\(entry.kind.rawValue)`)")
            lines.append("- **Event Time**: \(iso.string(from: entry.eventAt))")
            lines.append("- **Created Time**: \(iso.string(from: entry.createdAt))")
            lines.append("- **Importance**: \(String(format: "%.2f", entry.importance)) (\(entry.importanceTier.title)) · **Confidence**: \(String(format: "%.2f", entry.confidence))")
            lines.append("- **Environment**: \(entry.executionEnvironment.label)\(entry.modelIdentifier.map { " (\($0))" } ?? "")")
            lines.append("- **Source**: \(entry.source.kind.title) · `\(entry.source.sourceRefId)`")
            if !entry.tags.isEmpty {
                lines.append("- **Tags**: " + entry.tags.map { "#\($0)" }.joined(separator: " "))
            }
            if !entry.crossReferences.isEmpty {
                let refs = entry.crossReferences.map { "\($0.targetKind.title): \($0.title)" }.joined(separator: "; ")
                lines.append("- **Cross-References**: \(refs)")
            }
            lines.append("")
            lines.append(entry.body)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    static func exportJSON(entries: [DotJournalEntry]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(entries.filter { !$0.isDeleted })
    }
}
