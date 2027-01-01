import Foundation
import CryptoKit
import Security
import Clibsodium

/// Encrypted Local-First Content-Addressed Storage (CAS) for Dot Checkpoints.
/// Uses Copy-on-Write deduplicated domain blobs, per-Dot AES-256-GCM sealing,
/// cross-snapshot permanent deletion tombstones, and cryptographic key shredding.
final class DotCheckpointStore {
    enum Failure: LocalizedError, Equatable {
        case invalidDotId
        case keyUnavailable
        case corruptManifest
        case corruptBlob(String)
        case missingBlob(String)
        case checkpointNotFound
        case incompatibleSchema(found: Int, supported: Int)
        case invalidBundleIntegrity

        var errorDescription: String? {
            switch self {
            case .invalidDotId: L10n.string("checkpoints.dot_checkpoint.invalid_dot_identifier", table: .checkpoints)
            case .keyUnavailable: L10n.string("checkpoints.dot_checkpoint.checkpoint_encryption_key_is_unavailable", table: .checkpoints)
            case .corruptManifest: L10n.string("checkpoints.dot_checkpoint.checkpoint_ledger_failed_integrity_check", table: .checkpoints)
            case .corruptBlob(let h): L10n.format("checkpoints.dot_checkpoint.snapshot_data_block_is_corrupted", table: .checkpoints, String(describing: h.prefix(8)))
            case .missingBlob(let h): L10n.format("checkpoints.dot_checkpoint.snapshot_data_block_is_missing", table: .checkpoints, String(describing: h.prefix(8)))
            case .checkpointNotFound: L10n.string("checkpoints.dot_checkpoint.checkpoint_not_found", table: .checkpoints)
            case .incompatibleSchema(let f, let s): L10n.format("checkpoints.dot_checkpoint.checkpoint_schema_v_is_newer", table: .checkpoints, String(describing: f), String(describing: s))
            case .invalidBundleIntegrity: L10n.string("checkpoints.dot_checkpoint.imported_snapshot_failed_sha_256", table: .checkpoints)
            }
        }
    }

    struct BranchInfo: Codable, Equatable, Identifiable, Sendable {
        var id: UUID
        var name: String
        var headCheckpointId: UUID?
        var createdAt: Date
    }

    struct Ledger: Codable {
        var schemaVersion: Int = DotStateSnapshot.currentSchemaVersion
        var dotId: String
        var activeBranchId: UUID
        var branches: [BranchInfo]
        var manifests: [DotCheckpointManifest] = []
        var events: [DotCheckpointEventRecord] = []
        /// Permanent deletion tombstones (e.g. memory record IDs) propagated across all snapshots.
        var permanentTombstones: Set<String> = []
        var cloudBackupAuthorized: Bool = false
        var syncCursor: Int64 = 0
        var lastSyncedAt: Date?
        // Optional for ledgers written before individual removal was supported.
        var highestDeletedVersion: Int?
        var locallyRemovedIDs: Set<UUID>?
    }

    private let directory: URL
    private let keyProvider: (Bool) throws -> SymmetricKey
    private let lock = NSRecursiveLock()
    private var ledgerCache: [String: Ledger] = [:]

    static let shared = DotCheckpointStore()

    init(
        directory: URL? = nil,
        keyProvider: (() throws -> SymmetricKey)? = nil
    ) {
        self.directory = directory ?? URL.applicationSupportDirectory.appending(path: "DotCheckpoints", directoryHint: .isDirectory)
        if let keyProvider {
            self.keyProvider = { _ in try keyProvider() }
        } else {
            self.keyProvider = { create in try Self.keychainMasterKey(create: create) }
        }
    }

    // MARK: - Keychain Master Key & Paths

    private static func keychainMasterKey(create: Bool) throws -> SymmetricKey {
        let service = (Bundle.main.bundleIdentifier ?? "Veloxity") + ".dotcheckpoints"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "checkpoints-master-v1",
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

    private func dotFolder(_ dotId: String) throws -> URL {
        let clean = dotId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw Failure.invalidDotId }
        let hash = SHA256.hash(data: Data(clean.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: hash, directoryHint: .isDirectory)
    }

    private func ledgerURL(_ dotId: String) throws -> URL {
        try dotFolder(dotId).appending(path: "ledger.cpdb", directoryHint: .notDirectory)
    }

    func blobURL(dotId: String, hash: String) throws -> URL {
        try dotFolder(dotId).appending(path: "blobs/\(hash).cblob", directoryHint: .notDirectory)
    }

    private func ensureProtectedDirectory(_ url: URL) throws {
        var dir = url
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    // MARK: - Ledger Persistence

    func loadLedger(dotId: String) throws -> Ledger {
        lock.lock()
        defer { lock.unlock() }
        if let cached = ledgerCache[dotId] { return cached }
        let url = try ledgerURL(dotId)
        let cipher: Data
        do {
            cipher = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            let mainBranch = BranchInfo(id: UUID(), name: "main", headCheckpointId: nil, createdAt: Date())
            let fresh = Ledger(dotId: dotId, activeBranchId: mainBranch.id, branches: [mainBranch])
            ledgerCache[dotId] = fresh
            return fresh
        }
        let key = try keyProvider(false)
        guard let box = try? AES.GCM.SealedBox(combined: cipher),
              let plain = try? AES.GCM.open(box, using: key, authenticating: Data(url.lastPathComponent.utf8)),
              let ledger = try? Self.decoder.decode(Ledger.self, from: plain),
              ledger.dotId == dotId else {
            throw Failure.corruptManifest
        }
        if ledger.schemaVersion > DotStateSnapshot.currentSchemaVersion {
            throw Failure.incompatibleSchema(found: ledger.schemaVersion, supported: DotStateSnapshot.currentSchemaVersion)
        }
        ledgerCache[dotId] = ledger
        return ledger
    }

    func saveLedger(_ ledger: Ledger) throws {
        lock.lock()
        defer { lock.unlock() }
        let url = try ledgerURL(ledger.dotId)
        try ensureProtectedDirectory(url.deletingLastPathComponent())
        let plain = try Self.encoder.encode(ledger)
        let key = try keyProvider(true)
        guard let sealed = try AES.GCM.seal(plain, using: key, authenticating: Data(url.lastPathComponent.utf8)).combined else {
            throw Failure.keyUnavailable
        }
        try sealed.write(to: url, options: [.atomic, .completeFileProtection])
        ledgerCache[ledger.dotId] = ledger
    }

    // MARK: - Content-Addressed Storage (CAS) Blobs

    /// Stores a canonical JSON blob encrypted under AES-256-GCM. Returns `(hash, wasNew)`.
    private func writeCASBlob<T: Encodable>(_ value: T, dotId: String) throws -> (hash: String, isNew: Bool) {
        var plain = try Self.encoder.encode(value)
        defer { wipeBytes(&plain) }
        let hash = SHA256.hash(data: plain).map { String(format: "%02x", $0) }.joined()
        let url = try blobURL(dotId: dotId, hash: hash)
        if FileManager.default.fileExists(atPath: url.path) {
            return (hash, false)
        }
        try ensureProtectedDirectory(url.deletingLastPathComponent())
        let key = try keyProvider(true)
        guard let sealed = try AES.GCM.seal(plain, using: key, authenticating: Data(hash.utf8)).combined else {
            throw Failure.keyUnavailable
        }
        try sealed.write(to: url, options: [.atomic, .completeFileProtection])
        return (hash, true)
    }

    private func readCASBlob<T: Decodable>(_ type: T.Type, dotId: String, hash: String) throws -> T {
        let url = try blobURL(dotId: dotId, hash: hash)
        let cipher: Data
        do {
            cipher = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            throw Failure.missingBlob(hash)
        }
        let key = try keyProvider(false)
        guard let box = try? AES.GCM.SealedBox(combined: cipher),
              var plain = try? AES.GCM.open(box, using: key, authenticating: Data(hash.utf8)) else {
            throw Failure.corruptBlob(hash)
        }
        defer { wipeBytes(&plain) }
        let actualHash = SHA256.hash(data: plain).map { String(format: "%02x", $0) }.joined()
        guard actualHash == hash else { throw Failure.corruptBlob(hash) }
        do {
            return try Self.decoder.decode(type, from: plain)
        } catch {
            throw Failure.corruptBlob(hash)
        }
    }

    private func wipeBytes(_ data: inout Data) {
        data.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress { sodium_memzero(base, ptr.count) }
        }
        data.removeAll(keepingCapacity: false)
    }

    // MARK: - Checkpoint Write & Read (Copy-on-Write + Incremental Delta)

    func saveCheckpoint(
        dotId: String,
        snapshot rawSnapshot: DotStateSnapshot,
        kind: DotCheckpointKind,
        label: String,
        note: String? = nil,
        dependencyManifest: CheckpointDependencyManifest,
        branchId: UUID? = nil,
        forkedFromDotId: String? = nil,
        forkedFromCheckpointId: UUID? = nil,
        createdAt: Date = Date(),
        remoteID: UUID? = nil
    ) throws -> DotCheckpointManifest {
        lock.lock()
        defer { lock.unlock() }
        guard rawSnapshot.schemaVersion <= DotStateSnapshot.currentSchemaVersion else {
            throw Failure.incompatibleSchema(found: rawSnapshot.schemaVersion, supported: DotStateSnapshot.currentSchemaVersion)
        }
        var ledger = try loadLedger(dotId: dotId)

        if let remoteID, ledger.locallyRemovedIDs?.contains(remoteID) == true ||
            ledger.manifests.contains(where: { $0.id == remoteID }) {
            throw DotCheckpointSyncError.conflictDetected
        }

        // Scrub any permanently tombstoned memory IDs before persisting
        var snapshot = rawSnapshot
        if !ledger.permanentTombstones.isEmpty {
            snapshot.memoryBlocks.memories.removeAll { ledger.permanentTombstones.contains($0.id) }
        }

        let targetBranchId = branchId ?? ledger.activeBranchId
        let branchName = ledger.branches.first(where: { $0.id == targetBranchId })?.name ?? "main"
        let parentId = ledger.branches.first(where: { $0.id == targetBranchId })?.headCheckpointId
        let parentManifest = parentId.flatMap { pid in ledger.manifests.first { $0.id == pid } }

        var blobHashes: [String: String] = [:]
        var newBlobCount = 0
        var reusedBlobCount = 0

        func storeDomain<T: Encodable>(_ domain: DotCheckpointDomain, _ value: T) throws {
            let res = try writeCASBlob(value, dotId: dotId)
            blobHashes[domain.rawValue] = res.hash
            if res.isNew { newBlobCount += 1 } else { reusedBlobCount += 1 }
        }

        try storeDomain(.identity, snapshot.identity)
        try storeDomain(.personalityDNA, snapshot.personalityDNA)
        try storeDomain(.voiceDNA, snapshot.voiceDNA)
        try storeDomain(.relationshipState, snapshot.relationshipState)
        try storeDomain(.memoryBlocks, snapshot.memoryBlocks)
        try storeDomain(.knowledgeGraph, snapshot.knowledgeGraph)
        try storeDomain(.journalState, snapshot.journalState)
        try storeDomain(.conversationContext, snapshot.conversationContext)
        try storeDomain(.activeGoals, snapshot.activeGoals)
        try storeDomain(.pendingTasks, snapshot.pendingTasks)
        try storeDomain(.skillConfiguration, snapshot.skillConfiguration)
        try storeDomain(.agentPreferences, snapshot.agentPreferences)
        try storeDomain(.avatarConfiguration, snapshot.avatarConfiguration)

        var delta: CheckpointDeltaSummary?
        if let parentManifest {
            let changed = DotCheckpointDomain.allCases.filter {
                parentManifest.blobHashes[$0.rawValue] != blobHashes[$0.rawValue]
            }
            var memAdded = 0
            var memRemoved = 0
            if changed.contains(.memoryBlocks),
               let prevMemHash = parentManifest.blobHashes[DotCheckpointDomain.memoryBlocks.rawValue],
               let prevMem = try? readCASBlob(DotMemoryBlocksSnapshot.self, dotId: dotId, hash: prevMemHash) {
                let prevIds = Set(prevMem.memories.map(\.id))
                let nextIds = Set(snapshot.memoryBlocks.memories.map(\.id))
                memAdded = nextIds.subtracting(prevIds).count
                memRemoved = prevIds.subtracting(nextIds).count
            }
            delta = CheckpointDeltaSummary(
                changedDomains: changed,
                reusedBlobCount: reusedBlobCount,
                newBlobCount: newBlobCount,
                memoryAddedCount: memAdded,
                memoryRemovedCount: memRemoved
            )
        }

        let nextVersion = max(ledger.highestDeletedVersion ?? 0, ledger.manifests.map(\.version).max() ?? 0) + 1
        let stateHash = DotCheckpointManifest.computeStateHash(blobHashes: blobHashes, schemaVersion: snapshot.schemaVersion)
        let manifest = DotCheckpointManifest(
            id: remoteID ?? UUID(),
            dotId: dotId,
            parentId: parentId,
            branchId: targetBranchId,
            branchName: branchName,
            version: nextVersion,
            schemaVersion: snapshot.schemaVersion,
            kind: kind,
            label: label,
            note: note,
            createdAt: createdAt,
            stateHash: stateHash,
            blobHashes: blobHashes,
            deltaFromParent: delta,
            dependencyManifest: dependencyManifest,
            isCloudBackedUp: remoteID != nil,
            cloudSyncedAt: remoteID == nil ? nil : Date(),
            forkedFromDotId: forkedFromDotId,
            forkedFromCheckpointId: forkedFromCheckpointId
        )

        ledger.manifests.append(manifest)
        if let idx = ledger.branches.firstIndex(where: { $0.id == targetBranchId }) {
            ledger.branches[idx].headCheckpointId = manifest.id
        } else {
            ledger.branches.append(BranchInfo(id: targetBranchId, name: branchName, headCheckpointId: manifest.id, createdAt: createdAt))
        }
        ledger.events.append(DotCheckpointEventRecord(
            timestamp: createdAt,
            type: .created,
            checkpointId: manifest.id,
            branchId: targetBranchId,
            detail: "\(kind.rawValue) · v\(nextVersion) · \(label)"
        ))
        try saveLedger(ledger)
        return manifest
    }

    /// Keep every other snapshot independently readable, including identical captures.
    func deleteCheckpoint(dotId: String, checkpointId: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        var ledger = try loadLedger(dotId: dotId)
        guard let index = ledger.manifests.firstIndex(where: { $0.id == checkpointId }) else {
            throw Failure.checkpointNotFound
        }
        let removed = ledger.manifests.remove(at: index)
        ledger.highestDeletedVersion = max(removed.version, ledger.highestDeletedVersion ?? 0)
        ledger.locallyRemovedIDs = (ledger.locallyRemovedIDs ?? []).union([checkpointId])
        ledger.events.removeAll { $0.checkpointId == checkpointId }

        // Older compactions may have already removed the immediate parent.
        let previous = ledger.manifests
            .filter { $0.branchId == removed.branchId && $0.version < removed.version }
            .max { $0.version < $1.version }
        for i in ledger.branches.indices where ledger.branches[i].headCheckpointId == checkpointId {
            ledger.branches[i].headCheckpointId = previous?.id
        }
        for i in ledger.manifests.indices where ledger.manifests[i].parentId == checkpointId {
            ledger.manifests[i].parentId = previous?.id
            ledger.manifests[i].deltaFromParent = nil
        }

        // Commit the encrypted index before reclaiming unreferenced blobs. A later
        // maintenance pass can retry cleanup if the device locks after the commit.
        try saveLedger(ledger)
        _ = try? garbageCollectBlobs(dotId: dotId, ledger: ledger)
    }

    func materializeSnapshot(dotId: String, checkpointId: UUID) throws -> DotStateSnapshot {
        lock.lock()
        defer { lock.unlock() }
        let ledger = try loadLedger(dotId: dotId)
        guard let manifest = ledger.manifests.first(where: { $0.id == checkpointId }) else {
            throw Failure.checkpointNotFound
        }
        if manifest.schemaVersion > DotStateSnapshot.currentSchemaVersion {
            throw Failure.incompatibleSchema(found: manifest.schemaVersion, supported: DotStateSnapshot.currentSchemaVersion)
        }
        let expectedStateHash = DotCheckpointManifest.computeStateHash(blobHashes: manifest.blobHashes, schemaVersion: manifest.schemaVersion)
        guard expectedStateHash == manifest.stateHash else { throw Failure.corruptManifest }

        func loadDomain<T: Decodable>(_ domain: DotCheckpointDomain, _ type: T.Type) throws -> T {
            guard let hash = manifest.blobHashes[domain.rawValue] else { throw Failure.missingBlob(domain.rawValue) }
            return try readCASBlob(type, dotId: dotId, hash: hash)
        }

        var memBlocks = try loadDomain(.memoryBlocks, DotMemoryBlocksSnapshot.self)
        if !ledger.permanentTombstones.isEmpty {
            memBlocks.memories.removeAll { ledger.permanentTombstones.contains($0.id) }
        }

        return DotStateSnapshot(
            schemaVersion: manifest.schemaVersion,
            identity: try loadDomain(.identity, DotIdentitySnapshot.self),
            personalityDNA: try loadDomain(.personalityDNA, DotPersonalityDNASnapshot.self),
            voiceDNA: try loadDomain(.voiceDNA, DotVoiceDNASnapshot.self),
            relationshipState: try loadDomain(.relationshipState, DotRelationshipSnapshot.self),
            memoryBlocks: memBlocks,
            knowledgeGraph: try loadDomain(.knowledgeGraph, DotKnowledgeGraphSnapshot.self),
            journalState: try loadDomain(.journalState, DotJournalStateSnapshot.self),
            conversationContext: try loadDomain(.conversationContext, DotConversationContextSnapshot.self),
            activeGoals: try loadDomain(.activeGoals, DotActiveGoalsSnapshot.self),
            pendingTasks: try loadDomain(.pendingTasks, DotPendingTasksSnapshot.self),
            skillConfiguration: try loadDomain(.skillConfiguration, DotSkillConfigurationSnapshot.self),
            agentPreferences: try loadDomain(.agentPreferences, DotAgentPreferencesSnapshot.self),
            avatarConfiguration: try loadDomain(.avatarConfiguration, DotAvatarConfigurationSnapshot.self)
        )
    }

    func listManifests(dotId: String, branchId: UUID? = nil) throws -> [DotCheckpointManifest] {
        let ledger = try loadLedger(dotId: dotId)
        let filtered = branchId == nil ? ledger.manifests : ledger.manifests.filter { $0.branchId == branchId }
        return filtered.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.version > rhs.version
        }
    }

    func listBranches(dotId: String) throws -> [BranchInfo] {
        try loadLedger(dotId: dotId).branches
    }

    func listEvents(dotId: String) throws -> [DotCheckpointEventRecord] {
        try loadLedger(dotId: dotId).events.sorted { $0.timestamp > $1.timestamp }
    }

    func updateLedger(dotId: String, mutate: (inout Ledger) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        var ledger = try loadLedger(dotId: dotId)
        mutate(&ledger)
        try saveLedger(ledger)
    }

    func appendEvent(_ event: DotCheckpointEventRecord, dotId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var ledger = try loadLedger(dotId: dotId)
        ledger.events.append(event)
        try saveLedger(ledger)
    }

    func blobCountOnDisk(dotId: String) throws -> Int {
        let blobsDir = try dotFolder(dotId).appending(path: "blobs", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: blobsDir.path) else { return 0 }
        return try FileManager.default.contentsOfDirectory(at: blobsDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "cblob" }.count
    }

    // MARK: - Cross-Snapshot Permanent Deletion Propagation & Cryptographic Shredding

    /// Permanently deletes a private memory/record across ALL historical checkpoints
    /// by rewriting affected memory blobs, updating manifest hashes, and shredding orphaned blobs.
    @discardableResult
    func propagatePermanentDeletion(dotId: String, recordId: String) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        var ledger = try loadLedger(dotId: dotId)
        ledger.permanentTombstones.insert(recordId)

        var rewrittenCount = 0
        for i in ledger.manifests.indices {
            guard let memHash = ledger.manifests[i].blobHashes[DotCheckpointDomain.memoryBlocks.rawValue],
                  var mem = try? readCASBlob(DotMemoryBlocksSnapshot.self, dotId: dotId, hash: memHash) else {
                continue
            }
            let before = mem.memories.count
            mem.memories.removeAll { $0.id == recordId }
            if mem.memories.count != before {
                let res = try writeCASBlob(mem, dotId: dotId)
                ledger.manifests[i].blobHashes[DotCheckpointDomain.memoryBlocks.rawValue] = res.hash
                ledger.manifests[i].stateHash = DotCheckpointManifest.computeStateHash(
                    blobHashes: ledger.manifests[i].blobHashes,
                    schemaVersion: ledger.manifests[i].schemaVersion
                )
                rewrittenCount += 1
            }
        }
        ledger.events.append(DotCheckpointEventRecord(
            type: .tombstonePropagated,
            detail: "Permanently scrubbed record \(recordId.prefix(12)) across \(rewrittenCount) checkpoint(s)"
        ))
        try saveLedger(ledger)
        try garbageCollectBlobs(dotId: dotId, ledger: ledger)
        return rewrittenCount
    }

    // MARK: - Version Compaction & Garbage Collection

    /// Compacts older non-protected automatic/preUpdate checkpoints while keeping milestones,
    /// manual checkpoints, preRestore checkpoints, branch heads, and the latest `keepRecent` entries.
    @discardableResult
    func compact(dotId: String, keepRecent: Int = 6) throws -> (removedCheckpoints: Int, reclaimedBlobs: Int) {
        lock.lock()
        defer { lock.unlock() }
        var ledger = try loadLedger(dotId: dotId)
        let heads = Set(ledger.branches.compactMap(\.headCheckpointId))
        let sorted = ledger.manifests.sorted { $0.version > $1.version }
        let recentIds = Set(sorted.prefix(max(1, keepRecent)).map(\.id))

        let beforeCount = ledger.manifests.count
        ledger.manifests.removeAll { manifest in
            if heads.contains(manifest.id) || recentIds.contains(manifest.id) || manifest.kind.protectedFromCompaction {
                return false
            }
            return true
        }
        let removedCheckpoints = beforeCount - ledger.manifests.count
        let reclaimedBlobs = try garbageCollectBlobs(dotId: dotId, ledger: ledger)
        if removedCheckpoints > 0 || reclaimedBlobs > 0 {
            ledger.events.append(DotCheckpointEventRecord(
                type: .compacted,
                detail: "Removed \(removedCheckpoints) checkpoints, reclaimed \(reclaimedBlobs) blobs"
            ))
            try saveLedger(ledger)
        }
        return (removedCheckpoints, reclaimedBlobs)
    }

    @discardableResult
    private func garbageCollectBlobs(dotId: String, ledger: Ledger) throws -> Int {
        let referenced = Set(ledger.manifests.flatMap { $0.blobHashes.values })
        let blobsDir = try dotFolder(dotId).appending(path: "blobs", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: blobsDir.path) else { return 0 }
        let files = try FileManager.default.contentsOfDirectory(at: blobsDir, includingPropertiesForKeys: nil)
        var removed = 0
        for file in files where file.pathExtension == "cblob" {
            let hash = file.deletingPathExtension().lastPathComponent
            if !referenced.contains(hash) {
                try? FileManager.default.removeItem(at: file)
                removed += 1
            }
        }
        return removed
    }

    // MARK: - Portable Export & Import

    func exportBundle(dotId: String, checkpointId: UUID) throws -> Data {
        let ledger = try loadLedger(dotId: dotId)
        guard let manifest = ledger.manifests.first(where: { $0.id == checkpointId }) else {
            throw Failure.checkpointNotFound
        }
        let snapshot = try materializeSnapshot(dotId: dotId, checkpointId: checkpointId)
        let digest = try DotCheckpointExportBundle.computeDigest(manifest: manifest, snapshot: snapshot)
        let bundle = DotCheckpointExportBundle(
            exportedAt: Date(),
            manifest: manifest,
            snapshot: snapshot,
            bundleDigest: digest
        )
        let data = try Self.encoder.encode(bundle)
        try? appendEvent(DotCheckpointEventRecord(type: .exported, checkpointId: checkpointId, detail: manifest.label), dotId: dotId)
        return data
    }

    func importBundle(_ data: Data, into dotId: String) throws -> DotCheckpointManifest {
        guard let bundle = try? Self.decoder.decode(DotCheckpointExportBundle.self, from: data) else {
            throw Failure.invalidBundleIntegrity
        }
        if bundle.snapshot.schemaVersion > DotStateSnapshot.currentSchemaVersion {
            throw Failure.incompatibleSchema(found: bundle.snapshot.schemaVersion, supported: DotStateSnapshot.currentSchemaVersion)
        }
        let expected = try DotCheckpointExportBundle.computeDigest(manifest: bundle.manifest, snapshot: bundle.snapshot)
        guard expected == bundle.bundleDigest else {
            throw Failure.invalidBundleIntegrity
        }
        var importedSnapshot = bundle.snapshot
        importedSnapshot.identity.dotId = dotId
        let manifest = try saveCheckpoint(
            dotId: dotId,
            snapshot: importedSnapshot,
            kind: .manual,
            label: L10n.string("checkpoints.dot_checkpoint.imported", table: .checkpoints) + bundle.manifest.label,
            note: bundle.manifest.note,
            dependencyManifest: bundle.manifest.dependencyManifest,
            forkedFromDotId: bundle.manifest.dotId,
            forkedFromCheckpointId: bundle.manifest.id
        )
        try? appendEvent(DotCheckpointEventRecord(type: .imported, checkpointId: manifest.id, detail: bundle.manifest.label), dotId: dotId)
        return manifest
    }

    // MARK: - Cloud Backup Authorization

    func setCloudBackupAuthorized(_ authorized: Bool, for dotId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var ledger = try loadLedger(dotId: dotId)
        ledger.cloudBackupAuthorized = authorized
        try saveLedger(ledger)
    }

    func isCloudBackupAuthorized(for dotId: String) throws -> Bool {
        try loadLedger(dotId: dotId).cloudBackupAuthorized
    }

    func eraseAll(dotId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        ledgerCache.removeValue(forKey: dotId)
        let folder = try dotFolder(dotId)
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }
}
