import Foundation

enum DotCheckpointSyncError: LocalizedError, Equatable {
    case backupUnauthorized
    case offlineOrLocalPolicy
    case integrityMismatch
    case conflictDetected

    var errorDescription: String? {
        switch self {
        case .backupUnauthorized:
            L10n.string("checkpoints.dot_checkpoint_cloud_sync.cloud_checkpoint_backup_is_not", table: .checkpoints)
        case .offlineOrLocalPolicy:
            L10n.string("checkpoints.dot_checkpoint_cloud_sync.cloud_checkpoint_sync_is_unavailable", table: .checkpoints)
        case .integrityMismatch:
            L10n.string("checkpoints.dot_checkpoint_cloud_sync.downloaded_checkpoint_failed_state_hash", table: .checkpoints)
        case .conflictDetected:
            L10n.string("checkpoints.dot_checkpoint_cloud_sync.remote_checkpoint_history_diverged_created", table: .checkpoints)
        }
    }
}

struct DotCheckpointSyncPage: Codable, Sendable {
    let bundles: [DotCheckpointExportBundle]
    let tombstones: [String]
    let cursor: Int64
    let hasMore: Bool
}

struct DotCheckpointSyncSummary: Equatable, Sendable {
    let uploadedCount: Int
    let downloadedCount: Int
    let tombstonesPropagated: Int
    let divergedBranchCount: Int
    let cursor: Int64
    let skippedUploadBecauseUnauthorized: Bool
}

protocol DotCheckpointCloudTransport: Sendable {
    func fetchDelta(dotId: String, after cursor: Int64) async throws -> DotCheckpointSyncPage
    func uploadBundles(dotId: String, bundles: [DotCheckpointExportBundle], tombstones: [String]) async throws -> Int64
}

/// Default Console API + Object Storage transport (`/api/v1/dots/{id}/checkpoints/sync`).
struct ChatAPICheckpointTransport: DotCheckpointCloudTransport {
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

    func fetchDelta(dotId: String, after cursor: Int64) async throws -> DotCheckpointSyncPage {
        let raw = try await api.json("dots/\(dotId)/checkpoints/sync?after=\(cursor)")
        let data = try JSONSerialization.data(withJSONObject: raw)
        return try Self.decoder.decode(DotCheckpointSyncPage.self, from: data)
    }

    func uploadBundles(dotId: String, bundles: [DotCheckpointExportBundle], tombstones: [String]) async throws -> Int64 {
        let encoded = try bundles.map { bundle -> Object in
            let data = try Self.encoder.encode(bundle)
            return (try JSONSerialization.jsonObject(with: data) as? Object) ?? [:]
        }
        let body: Object = [
            "bundles": encoded,
            "tombstones": tombstones
        ]
        let response = try await api.json("dots/\(dotId)/checkpoints/sync", "POST", body)
        return (response["cursor"] as? NSNumber)?.int64Value ?? 0
    }
}

/// Incremental, integrity-verified Cloud-Enhanced checkpoint sync engine.
/// Local checkpoints NEVER upload unless `ledger.cloudBackupAuthorized == true`.
final class DotCheckpointCloudSync: @unchecked Sendable {
    func sync(
        dotId: String,
        store: DotCheckpointStore,
        transport: any DotCheckpointCloudTransport,
        allowCloudNetwork: Bool
    ) async throws -> DotCheckpointSyncSummary {
        guard allowCloudNetwork else { throw DotCheckpointSyncError.offlineOrLocalPolicy }
        var ledger = try store.loadLedger(dotId: dotId)
        var cursor = ledger.syncCursor
        var downloaded = 0
        var uploaded = 0
        var tombstonesApplied = 0
        var divergedBranches = 0

        // 1. Pull remote checkpoints & tombstones
        var hasMore = true
        var guardIterations = 0
        while hasMore && guardIterations < 24 {
            try Task.checkCancellation()
            guardIterations += 1
            let page = try await transport.fetchDelta(dotId: dotId, after: cursor)

            for recordId in page.tombstones where !ledger.permanentTombstones.contains(recordId) {
                _ = try store.propagatePermanentDeletion(dotId: dotId, recordId: recordId)
                tombstonesApplied += 1
            }

            ledger = try store.loadLedger(dotId: dotId)
            var knownHashes = Set(ledger.manifests.map(\.stateHash))
            var knownIds = Set(ledger.manifests.map(\.id)).union(ledger.locallyRemovedIDs ?? [])

            for bundle in page.bundles {
                let expectedDigest = try DotCheckpointExportBundle.computeDigest(manifest: bundle.manifest, snapshot: bundle.snapshot)
                guard expectedDigest == bundle.bundleDigest else {
                    throw DotCheckpointSyncError.integrityMismatch
                }
                if knownIds.contains(bundle.manifest.id) || knownHashes.contains(bundle.manifest.stateHash) {
                    continue
                }
                // Detect divergence: remote shares a parentId with an existing local child on the same branch,
                // or arrives on an unrecorded branch when local already has history.
                var targetBranch = bundle.manifest.branchId
                let hasDivergentSibling = ledger.manifests.contains {
                    ($0.parentId != nil && $0.parentId == bundle.manifest.parentId && $0.id != bundle.manifest.id)
                    || ($0.branchId != bundle.manifest.branchId && !ledger.branches.contains(where: { $0.id == bundle.manifest.branchId }))
                }
                if hasDivergentSibling {
                    let remoteBranch = DotCheckpointStore.BranchInfo(
                        id: UUID(),
                        name: "cloud-\(bundle.manifest.version)",
                        headCheckpointId: nil,
                        createdAt: bundle.manifest.createdAt
                    )
                    try store.updateLedger(dotId: dotId) { $0.branches.append(remoteBranch) }
                    targetBranch = remoteBranch.id
                    divergedBranches += 1
                }
                let saved = try store.saveCheckpoint(
                    dotId: dotId,
                    snapshot: bundle.snapshot,
                    kind: bundle.manifest.kind,
                    label: bundle.manifest.label,
                    note: bundle.manifest.note,
                    dependencyManifest: bundle.manifest.dependencyManifest,
                    branchId: targetBranch,
                    createdAt: bundle.manifest.createdAt,
                    remoteID: bundle.manifest.id
                )
                knownIds.insert(saved.id)
                knownHashes.insert(saved.stateHash)
                ledger = try store.loadLedger(dotId: dotId)
                downloaded += 1
            }

            if page.cursor <= cursor && page.hasMore { break }
            cursor = max(cursor, page.cursor)
            hasMore = page.hasMore
        }

        // 2. Push local checkpoints ONLY when explicitly authorized
        ledger = try store.loadLedger(dotId: dotId)
        var uploadedIDs = Set<UUID>()
        let skippedUpload = !ledger.cloudBackupAuthorized
        if ledger.cloudBackupAuthorized {
            let pending = ledger.manifests.filter { !$0.isCloudBackedUp }
            if !pending.isEmpty || !ledger.permanentTombstones.isEmpty {
                var bundles = [DotCheckpointExportBundle]()
                for manifest in pending {
                    let snap = try store.materializeSnapshot(dotId: dotId, checkpointId: manifest.id)
                    let digest = try DotCheckpointExportBundle.computeDigest(manifest: manifest, snapshot: snap)
                    bundles.append(DotCheckpointExportBundle(
                        exportedAt: Date(),
                        manifest: manifest,
                        snapshot: snap,
                        bundleDigest: digest
                    ))
                }
                let nextCursor = try await transport.uploadBundles(
                    dotId: dotId,
                    bundles: bundles,
                    tombstones: Array(ledger.permanentTombstones)
                )
                uploadedIDs = Set(pending.map(\.id))
                uploaded = bundles.count
                cursor = max(cursor, nextCursor)
            }
        }

        // Merge into the latest ledger so edits made during upload survive.
        try store.updateLedger(dotId: dotId) { current in
            let now = Date()
            for i in current.manifests.indices where uploadedIDs.contains(current.manifests[i].id) {
                current.manifests[i].isCloudBackedUp = true
                current.manifests[i].cloudSyncedAt = now
            }
            current.syncCursor = max(current.syncCursor, cursor)
            current.lastSyncedAt = now
            current.events.append(DotCheckpointEventRecord(
                type: .synced,
                detail: "Synced ↓\(downloaded) ↑\(uploaded) tombstones:\(tombstonesApplied)"
            ))
        }

        return DotCheckpointSyncSummary(
            uploadedCount: uploaded,
            downloadedCount: downloaded,
            tombstonesPropagated: tombstonesApplied,
            divergedBranchCount: divergedBranches,
            cursor: cursor,
            skippedUploadBecauseUnauthorized: skippedUpload
        )
    }
}
