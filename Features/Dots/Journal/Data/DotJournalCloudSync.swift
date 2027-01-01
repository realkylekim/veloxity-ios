import Foundation

enum DotJournalSyncError: LocalizedError, Equatable {
    case uploadUnauthorized
    case offlineOrLocalPolicy
    case invalidResponse
    case entryMissing

    var errorDescription: String? {
        switch self {
        case .uploadUnauthorized:
            L10n.string("dots.dot_journal_cloud_sync.local_journal_upload_is_disabled", table: .dots)
        case .offlineOrLocalPolicy:
            L10n.string("dots.dot_journal_cloud_sync.cloud_sync_is_paused_under", table: .dots)
        case .invalidResponse:
            L10n.string("dots.dot_journal_cloud_sync.received_an_invalid_journal_sync", table: .dots)
        case .entryMissing:
            L10n.string("dots.dot_journal_cloud_sync.journal_entry_could_not_be", table: .dots)
        }
    }
}

struct DotJournalSyncPage: Codable, Sendable {
    let entries: [DotJournalEntry]
    let deletedIds: [UUID]
    let cursor: Int64
    let hasMore: Bool
}

struct DotJournalSyncAck: Codable, Sendable {
    let acceptedIds: [UUID]
    let rejectedIds: [UUID]
    let cursor: Int64
}

struct DotJournalSyncSummary: Equatable, Sendable {
    let pulledCount: Int
    let pushedCount: Int
    let deletedCount: Int
    let conflictCount: Int
    let cursor: Int64
    let skippedUploadBecauseUnauthorized: Bool
}

protocol DotJournalCloudTransport: Sendable {
    func fetchDelta(dotId: String, after cursor: Int64) async throws -> DotJournalSyncPage
    func pushMutations(dotId: String, upserts: [DotJournalEntry], deletedIds: [UUID]) async throws -> DotJournalSyncAck
    func updateRemotePolicy(dotId: String, policy: DotJournalPolicy) async throws
}

/// Default Console API transport (`/api/v1/dots/{id}/journal/...`).
struct ChatAPIJournalTransport: DotJournalCloudTransport {
    let api: ChatAPI

    init(api: ChatAPI = ChatAPI()) {
        self.api = api
    }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    func fetchDelta(dotId: String, after cursor: Int64) async throws -> DotJournalSyncPage {
        let raw = try await api.json("dots/\(dotId)/journal/sync?after=\(cursor)")
        let data = try JSONSerialization.data(withJSONObject: raw)
        return try Self.decoder.decode(DotJournalSyncPage.self, from: data)
    }

    func pushMutations(dotId: String, upserts: [DotJournalEntry], deletedIds: [UUID]) async throws -> DotJournalSyncAck {
        let encodedUpserts = try upserts.map { entry -> Object in
            let data = try Self.encoder.encode(entry)
            return (try JSONSerialization.jsonObject(with: data) as? Object) ?? [:]
        }
        let body: Object = [
            "upserts": encodedUpserts,
            "deletedIds": deletedIds.map(\.uuidString)
        ]
        let raw = try await api.json("dots/\(dotId)/journal/sync", "POST", body)
        let data = try JSONSerialization.data(withJSONObject: raw)
        return try Self.decoder.decode(DotJournalSyncAck.self, from: data)
    }

    func updateRemotePolicy(dotId: String, policy: DotJournalPolicy) async throws {
        let data = try Self.encoder.encode(policy)
        let body = try JSONSerialization.jsonObject(with: data) as? Object ?? [:]
        _ = try await api.json("dots/\(dotId)/journal/policy", "PUT", body)
    }
}

/// Incremental, conflict-aware dual-mode journal sync engine.
/// Never uploads local-only entries unless `policy.cloudSyncAuthorized` and `entry.syncAuthorized` are both true.
final class DotJournalCloudSync: @unchecked Sendable {
    enum ConflictResolution: Sendable {
        case keepLocal
        case useCloud
        case mergeBoth
    }

    func authorizedOutboundEntries(from entries: [DotJournalEntry], policy: DotJournalPolicy) -> (upserts: [DotJournalEntry], deletedIds: [UUID]) {
        guard policy.cloudSyncAuthorized else { return ([], []) }
        let upserts = entries.filter { entry in
            !entry.isDeleted
                && entry.syncAuthorized
                && entry.sensitivity != .localOnlyPrivate
                && entry.syncState == .pendingUpload
        }
        let deleted = entries.filter { entry in
            entry.isDeleted
                && entry.syncAuthorized
                && entry.syncState == .deleted
        }.map(\.id)
        return (upserts, deleted)
    }

    func sync(
        dotId: String,
        store: DotJournalStore,
        transport: any DotJournalCloudTransport,
        allowCloudNetwork: Bool
    ) async throws -> DotJournalSyncSummary {
        guard allowCloudNetwork else { throw DotJournalSyncError.offlineOrLocalPolicy }
        let policy = try store.policy(for: dotId)
        let meta = try store.syncMetadata(for: dotId)
        var cursor = meta.cursor
        var pulledCount = 0
        var deletedCount = 0
        var conflictCount = 0

        var localEntries = try store.loadEntries(dotId: dotId, includeDeleted: true)
        var byId = Dictionary(uniqueKeysWithValues: localEntries.map { ($0.id, $0) })

        // 1. Pull remote autonomous cloud entries & updates incrementally
        var hasMore = true
        var safetyIterations = 0
        while hasMore && safetyIterations < 32 {
            try Task.checkCancellation()
            safetyIterations += 1
            let page = try await transport.fetchDelta(dotId: dotId, after: cursor)

            for remoteRaw in page.entries {
                var remote = remoteRaw
                if remote.contentHash.isEmpty { remote.refreshContentHash() }
                if let existing = byId[remote.id] {
                    if existing.isDeleted {
                        // Local deletion wins if newer or already marked deleted
                        if remote.updatedAt > (existing.deletedAt ?? existing.updatedAt) && remote.version > existing.version {
                            remote.syncState = .synced
                            byId[remote.id] = remote
                            pulledCount += 1
                        }
                    } else if existing.contentHash == remote.contentHash {
                        var aligned = existing
                        aligned.version = max(existing.version, remote.version)
                        aligned.syncState = .synced
                        aligned.conflictSnapshot = nil
                        byId[remote.id] = aligned
                    } else if existing.syncState == .synced && remote.version >= existing.version {
                        // Clean fast-forward
                        var updated = remote
                        updated.syncState = .synced
                        updated.isFavorite = existing.isFavorite || remote.isFavorite
                        byId[remote.id] = updated
                        pulledCount += 1
                    } else if existing.syncState == .pendingUpload || existing.syncState == .localOnly || existing.isUserEdited {
                        // Concurrent edits -> preserve both as an explicit resolvable conflict
                        var conflicted = existing
                        conflicted.syncState = .conflict
                        conflicted.isFavorite = existing.isFavorite || remote.isFavorite
                        conflicted.conflictSnapshot = DotJournalConflictSnapshot(
                            remoteVersion: remote.version,
                            remoteUpdatedAt: remote.updatedAt,
                            remoteTitle: remote.title,
                            remoteBody: remote.body,
                            remoteSummary: remote.summary,
                            remoteTags: remote.tags,
                            remoteContentHash: remote.contentHash
                        )
                        byId[remote.id] = conflicted
                        conflictCount += 1
                    }
                } else {
                    var incoming = remote
                    incoming.syncState = .synced
                    incoming.syncAuthorized = policy.cloudSyncAuthorized
                    byId[incoming.id] = incoming
                    pulledCount += 1
                }
            }

            for deletedId in page.deletedIds {
                if var existing = byId[deletedId], !existing.isDeleted {
                    if existing.syncState == .synced {
                        existing.deletedAt = Date()
                        existing.syncState = .deleted
                        existing.title = ""
                        existing.body = ""
                        existing.summary = ""
                        existing.tags = []
                        byId[deletedId] = existing
                        deletedCount += 1
                    }
                }
            }

            if page.cursor <= cursor && page.hasMore { break }
            cursor = max(cursor, page.cursor)
            hasMore = page.hasMore
        }

        // 2. Push ONLY explicitly authorized local mutations
        var pushedCount = 0
        let skippedUpload = !policy.cloudSyncAuthorized
        if policy.cloudSyncAuthorized {
            let outbound = authorizedOutboundEntries(from: Array(byId.values), policy: policy)
            if !outbound.upserts.isEmpty || !outbound.deletedIds.isEmpty {
                // The account keeps the same consent, and refuses uploads without it.
                try await transport.updateRemotePolicy(dotId: dotId, policy: policy)
                let ack = try await transport.pushMutations(
                    dotId: dotId,
                    upserts: outbound.upserts,
                    deletedIds: outbound.deletedIds
                )
                for id in ack.acceptedIds {
                    if var item = byId[id] {
                        if item.isDeleted {
                            byId.removeValue(forKey: id)
                        } else {
                            item.syncState = .synced
                            byId[id] = item
                        }
                        pushedCount += 1
                    }
                }
                cursor = max(cursor, ack.cursor)
            }
        }

        localEntries = Array(byId.values)
        try store.replaceAllEntries(localEntries, for: dotId)
        try store.updateSyncMetadata(dotId: dotId, cursor: cursor, syncedAt: Date())

        return DotJournalSyncSummary(
            pulledCount: pulledCount,
            pushedCount: pushedCount,
            deletedCount: deletedCount,
            conflictCount: conflictCount,
            cursor: cursor,
            skippedUploadBecauseUnauthorized: skippedUpload
        )
    }

    @discardableResult
    func resolveConflict(
        dotId: String,
        entryId: UUID,
        resolution: ConflictResolution,
        store: DotJournalStore
    ) throws -> DotJournalEntry {
        guard var entry = try store.entry(dotId: dotId, id: entryId),
              let snapshot = entry.conflictSnapshot else {
            throw DotJournalSyncError.entryMissing
        }
        let policy = try store.policy(for: dotId)
        switch resolution {
        case .keepLocal:
            entry.version = max(entry.version, snapshot.remoteVersion) + 1
            entry.conflictSnapshot = nil
            entry.syncState = (policy.cloudSyncAuthorized && entry.syncAuthorized && entry.sensitivity != .localOnlyPrivate)
                ? .pendingUpload : .localOnly
        case .useCloud:
            entry.title = snapshot.remoteTitle
            entry.body = snapshot.remoteBody
            entry.summary = snapshot.remoteSummary
            entry.tags = snapshot.remoteTags
            entry.updatedAt = snapshot.remoteUpdatedAt
            entry.version = snapshot.remoteVersion
            entry.conflictSnapshot = nil
            entry.syncState = .synced
        case .mergeBoth:
            let mergedBody = entry.body == snapshot.remoteBody
                ? entry.body
                : entry.body + "\n\n---\n\n" + snapshot.remoteBody
            entry.body = mergedBody
            entry.summary = String(mergedBody.prefix(180))
            entry.tags = Array(Set(entry.tags + snapshot.remoteTags)).sorted()
            entry.version = max(entry.version, snapshot.remoteVersion) + 1
            entry.updatedAt = Date()
            entry.conflictSnapshot = nil
            entry.syncState = (policy.cloudSyncAuthorized && entry.syncAuthorized && entry.sensitivity != .localOnlyPrivate)
                ? .pendingUpload : .localOnly
        }
        entry.refreshContentHash()
        try store.upsert(entry)
        return entry
    }
}
