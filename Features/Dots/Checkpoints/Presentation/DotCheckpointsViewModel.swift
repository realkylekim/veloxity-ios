import Observation
import SwiftUI
import UIKit

// MARK: - Presentation Models

struct DiffPresentation: Identifiable {
    let id = UUID()
    let from: DotCheckpointManifest
    let to: DotCheckpointManifest
    let diff: DotCheckpointSemanticDiff
}

// MARK: - ViewModel

@Observable
@MainActor
final class DotCheckpointsViewModel {
    let dotId: String
    let dotName: String
    let studioDot: StudioDot?
    let portrait: UIImage?
    let api: ChatAPI
    let service: DotCheckpointService

    let navigation = TimeMachineNavigationState()
    let backdropProxy = TimeMachineMetalBackdropProxy()

    var initialFocusProgress: Double?

    private(set) var items: [TimeMachineCardItem] = []
    private(set) var manifests: [DotCheckpointManifest] = []
    private(set) var branches: [DotCheckpointStore.BranchInfo] = []
    private(set) var events: [DotCheckpointEventRecord] = []
    private(set) var totalBlobCount: Int = 0

    var selectedBranchId: UUID?
    var cloudBackupAuthorized: Bool = false
    var syncing: Bool = false
    var errorMessage: String?

    var showingCreateSheet = false
    var diffPresentation: DiffPresentation?
    var deletionTarget: DotCheckpointManifest?
    var restoreTarget: DotCheckpointManifest?
    var forkTarget: DotCheckpointManifest?
    var advancedTarget: DotCheckpointManifest?
    var shareItem: CheckpointShareItem?
    var showingSettingsSheet = false
    var showingImportPicker = false

    private var hydrationTask: Task<Void, Never>?

    init(
        dotId: String,
        dotName: String,
        studioDot: StudioDot? = nil,
        portrait: UIImage? = nil,
        api: ChatAPI = ChatAPI(),
        service: DotCheckpointService? = nil,
        initialFocusProgress: Double? = nil
    ) {
        self.dotId = dotId
        self.dotName = dotName
        self.studioDot = studioDot
        self.portrait = portrait
        self.api = api
        self.service = service ?? .shared
        self.initialFocusProgress = initialFocusProgress

        navigation.crossingTierResolver = { [weak self] fromIdx, toIdx in
            self?.resolveCrossingTier(from: fromIdx, to: toIdx) ?? .standard
        }
        navigation.densityResolver = { [weak self] progress in
            self?.resolveDensity(around: progress) ?? 1.0
        }
        navigation.frameDidTick = { [weak self] progress, velocity in
            self?.backdropProxy.update(progress: progress, velocity: velocity)
        }
    }

    var selectedItem: TimeMachineCardItem? {
        guard !items.isEmpty else { return nil }
        let idx = min(max(0, navigation.selectedIndex), items.count - 1)
        return items[idx]
    }

    var selectedManifest: DotCheckpointManifest? {
        selectedItem?.manifest
    }

    var activeAccentUIColor: UIColor {
        UIColor.label
    }

    func reload(preservingFocus: Bool = true) {
        hydrationTask?.cancel()
        let previousSelectedID = preservingFocus ? selectedManifest?.id : nil
        let previousIndex = navigation.selectedIndex

        do {
            let loadedManifests = try service.store.listManifests(dotId: dotId, branchId: selectedBranchId)
                .sorted {
                    if $0.version != $1.version { return $0.version > $1.version }
                    return $0.createdAt > $1.createdAt
                }
            let loadedBranches = try service.store.listBranches(dotId: dotId)
            let loadedEvents = try service.store.listEvents(dotId: dotId)
            let blobTotal = try service.store.blobCountOnDisk(dotId: dotId)
            let cloudAuth = try service.store.isCloudBackupAuthorized(for: dotId)

            manifests = loadedManifests
            branches = loadedBranches
            events = loadedEvents
            totalBlobCount = blobTotal
            cloudBackupAuthorized = cloudAuth

            let targetInitialIdx = initialFocusProgress.map { Int($0.rounded()) } ?? 0
            let hydrateLow = max(0, targetInitialIdx - 6)
            let hydrateHigh = min(loadedManifests.count - 1, targetInitialIdx + 12)

            let newestVersion = loadedManifests.first?.version ?? 0
            var builtItems: [TimeMachineCardItem] = []
            builtItems.reserveCapacity(loadedManifests.count)

            let byID = Dictionary(uniqueKeysWithValues: loadedManifests.map { ($0.id, $0) })
            let placeholderPortrait = portrait ?? BotProfile.current.avatar(size: 112)

            for (idx, manifest) in loadedManifests.enumerated() {
                let inImmediateWindow = loadedManifests.count <= 20 || (idx >= hydrateLow && idx <= hydrateHigh)
                let snapshot = inImmediateWindow
                    ? (try? service.store.materializeSnapshot(dotId: dotId, checkpointId: manifest.id))
                    : nil
                let parentManifest = manifest.parentId.flatMap { byID[$0] }
                let portraitImg = snapshot != nil ? resolvePortrait(for: snapshot, size: 112) : placeholderPortrait
                let phrase = snapshot != nil ? resolveSignaturePhrase(for: snapshot) : dotName
                let (title, detail) = resolveEvolutionNarrative(
                    manifest: manifest,
                    snapshot: snapshot,
                    parent: parentManifest
                )

                // Every snapshot keeps its own independent card and temporal position even when CAS hashes match.
                builtItems.append(
                    TimeMachineCardItem(
                        manifest: manifest,
                        dotName: snapshot?.identity.name ?? dotName,
                        portraitImage: portraitImg,
                        signaturePhrase: phrase,
                        summaryTitle: title,
                        summaryDetail: detail,
                        accentColor: manifest.kind.accent.color,
                        isLatest: manifest.version == newestVersion,
                        isGroupRepresentative: false,
                        duplicateCount: 1
                    )
                )
            }

            items = builtItems

            // Hydrate off-frustum items lazily so 100+ snapshot archives open immediately without main-thread hitch.
            if loadedManifests.count > 20 {
                let store = service.store
                let dotIdentifier = dotId
                hydrationTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    var updated = self.items
                    for (idx, manifest) in loadedManifests.enumerated() where !(idx >= hydrateLow && idx <= hydrateHigh) {
                        if Task.isCancelled { return }
                        if idx % 10 == 0 { await Task.yield() }
                        guard updated.indices.contains(idx), updated[idx].id == manifest.id else { return }
                        let snapshot = try? store.materializeSnapshot(dotId: dotIdentifier, checkpointId: manifest.id)
                        let parentManifest = manifest.parentId.flatMap { byID[$0] }
                        let portraitImg = self.resolvePortrait(for: snapshot, size: 112)
                        let phrase = self.resolveSignaturePhrase(for: snapshot)
                        let (title, detail) = self.resolveEvolutionNarrative(
                            manifest: manifest,
                            snapshot: snapshot,
                            parent: parentManifest
                        )
                        updated[idx] = TimeMachineCardItem(
                            manifest: manifest,
                            dotName: snapshot?.identity.name ?? self.dotName,
                            portraitImage: portraitImg,
                            signaturePhrase: phrase,
                            summaryTitle: title,
                            summaryDetail: detail,
                            accentColor: manifest.kind.accent.color,
                            isLatest: manifest.version == newestVersion,
                            isGroupRepresentative: false,
                            duplicateCount: 1
                        )
                    }
                    guard !Task.isCancelled else { return }
                    self.items = updated
                }
            }

            let resolvedFocusIndex: Int
            if let initialFocus = initialFocusProgress {
                navigation.configure(count: builtItems.count, focusIndex: Int(initialFocus.rounded()))
                navigation.setImmediate(progress: initialFocus)
                initialFocusProgress = nil
            } else if let prevID = previousSelectedID,
                      let keptIdx = builtItems.firstIndex(where: { $0.id == prevID }) {
                resolvedFocusIndex = keptIdx
                navigation.configure(count: builtItems.count, focusIndex: resolvedFocusIndex)
            } else {
                resolvedFocusIndex = preservingFocus ? previousIndex : 0
                navigation.configure(count: builtItems.count, focusIndex: resolvedFocusIndex)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Checkpoint Actions

    func captureSnapshot(label: String, note: String?, kind: DotCheckpointKind) {
        do {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveLabel = trimmed.isEmpty ? kind.title : trimmed
            let created = try service.createCheckpoint(
                dotId: dotId,
                kind: kind,
                label: effectiveLabel,
                note: note,
                studioDot: studioDot,
                branchId: selectedBranchId
            )
            TimeMachineHaptics.shared.playCaptureSignature()
            reload(preservingFocus: false)
            if let idx = items.firstIndex(where: { $0.id == created.id }) {
                navigation.animateTo(index: idx)
            }
            showToast(L10n.format("checkpoints.dot_checkpoints.captured_v", table: .checkpoints, "\(created.version)"))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func requestRemoval() {
        // The stack scrolls independently of the menu. Freeze the visible version
        // at tap time and keep that exact ID through confirmation.
        guard !syncing, let target = selectedManifest else { return }
        navigation.setImmediate(progress: Double(navigation.selectedIndex))
        deletionTarget = target
    }

    func deleteCheckpoint(_ target: DotCheckpointManifest) {
        do {
            try service.deleteCheckpoint(dotId: dotId, checkpointId: target.id)
            reload()
            showToast(L10n.format("checkpoints.dot_checkpoints.removed_v", table: .checkpoints, String(target.version)))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func openCompareForSelected() {
        guard let target = selectedManifest, manifests.count > 1 else { return }
        let baseline: DotCheckpointManifest
        if let parentID = target.parentId,
           let parent = manifests.first(where: { $0.id == parentID }),
           parent.id != target.id {
            baseline = parent
        } else if let latest = manifests.first, latest.id != target.id {
            baseline = latest
        } else if manifests.count > 1 {
            baseline = manifests[1]
        } else {
            return
        }

        do {
            let older = baseline.version <= target.version ? baseline : target
            let newer = baseline.version <= target.version ? target : baseline
            let diff = try service.compare(dotId: dotId, from: older.id, to: newer.id)
            diffPresentation = DiffPresentation(from: older, to: newer, diff: diff)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func buildRestorePlan(target: DotCheckpointManifest, domains: Set<DotCheckpointDomain>) -> DotCheckpointRestorePlan? {
        try? service.buildRestorePlan(
            dotId: dotId,
            targetCheckpointId: target.id,
            selectedDomains: domains,
            studioDot: studioDot
        )
    }

    func executeRestore(plan: DotCheckpointRestorePlan) {
        do {
            try service.executeRestore(dotId: dotId, plan: plan, studioDot: studioDot)
            TimeMachineHaptics.shared.playRestoreSignature()
            reload(preservingFocus: false)
            showToast(L10n.format("checkpoints.dot_checkpoints.restored_to_v", table: .checkpoints, "\(plan.targetManifest.version)"))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func forkCheckpoint(_ target: DotCheckpointManifest, newName: String) {
        do {
            let result = try service.forkDot(fromDotId: dotId, checkpointId: target.id, newName: newName)
            TimeMachineHaptics.shared.playForkSignature()
            showToast("\(L10n.string("checkpoints.dot_checkpoints.forked", table: .checkpoints)) · \(result.newDotName)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func exportSelectedCheckpoint() {
        guard let target = selectedManifest else { return }
        do {
            let data = try service.store.exportBundle(dotId: dotId, checkpointId: target.id)
            let url = FileManager.default.temporaryDirectory
                .appending(path: "\(dotName)-v\(target.version).vxcheckpoint")
            try data.write(to: url, options: .atomic)
            shareItem = CheckpointShareItem(url: url)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func importCheckpoint(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let imported = try service.store.importBundle(data, into: dotId)
            TimeMachineHaptics.shared.playCaptureSignature()
            reload(preservingFocus: false)
            showToast(L10n.format("checkpoints.dot_checkpoints.imported_as_v", table: .checkpoints, "\(imported.version)"))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleCloudBackup(_ enabled: Bool) {
        do {
            try service.store.setCloudBackupAuthorized(enabled, for: dotId)
            cloudBackupAuthorized = enabled
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func syncNow() async {
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        do {
            _ = try await service.syncEngine.sync(
                dotId: dotId,
                store: service.store,
                transport: ChatAPICheckpointTransport(api: api),
                allowCloudNetwork: cloudBackupAuthorized
            )
            reload(preservingFocus: true)
            showToast(L10n.string("checkpoints.dot_checkpoints.synced", table: .checkpoints))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func compactStorage() {
        do {
            let stats = try service.store.compact(dotId: dotId, keepRecent: 8)
            reload(preservingFocus: true)
            let plural = stats.removedCheckpoints == 1 ? "" : "s"
            showToast(
                L10n.format(
                    "checkpoints.dot_checkpoints.compacted_older_snapshot",
                    table: .checkpoints,
                    "\(stats.removedCheckpoints)",
                    plural
                )
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func groupedVersions(for target: DotCheckpointManifest) -> [DotCheckpointManifest] {
        manifests.filter { $0.stateHash == target.stateHash }
    }

    // MARK: - Semantics & Haptics Resolvers

    private func resolveCrossingTier(from fromIdx: Int, to toIdx: Int) -> TimeMachineHaptics.CrossingTier {
        guard items.indices.contains(fromIdx), items.indices.contains(toIdx) else { return .standard }
        let toItem = items[toIdx]
        if toItem.manifest.kind == .milestone { return .yearOrMilestone }

        let cal = Calendar.current
        let a = items[fromIdx].manifest.createdAt
        let b = toItem.manifest.createdAt
        if cal.component(.year, from: a) != cal.component(.year, from: b) { return .yearOrMilestone }
        if cal.component(.month, from: a) != cal.component(.month, from: b) { return .monthBoundary }
        if !cal.isDate(a, inSameDayAs: b) { return .dayBoundary }
        return .standard
    }

    private func resolveDensity(around progress: Double) -> Double {
        guard items.count > 2 else { return 1.0 }
        let idx = min(max(0, Int(progress.rounded())), items.count - 1)
        let lo = max(0, idx - 2)
        let hi = min(items.count - 1, idx + 2)
        let spanSeconds = abs(items[lo].manifest.createdAt.timeIntervalSince(items[hi].manifest.createdAt))
        if spanSeconds < 600 { return 2.4 }
        if spanSeconds < 7200 { return 1.5 }
        return 0.85
    }

    // MARK: - Snapshot Formatting Helpers

    private func resolvePortrait(for snapshot: DotStateSnapshot?, size: CGFloat) -> UIImage {
        guard let snapshot else {
            return portrait ?? BotProfile.current.avatar(size: size)
        }
        var profile = BotProfile()
        profile.character = BotProfile.Character(rawValue: snapshot.avatarConfiguration.characterRaw)
            ?? (studioDot?.character.character ?? .cloud)
        if let tintRaw = snapshot.avatarConfiguration.tintRaw,
           let tint = BotProfile.Tint(rawValue: tintRaw) {
            profile.tint = tint
        } else {
            profile.tint = profile.character.tint
        }

        let genome = snapshot.personalityDNA.genomeValues
        let warmth = ((genome["warmth"] ?? 50) - 50) / 14
        let sheen = ((genome["playfulness"] ?? 50) + (genome["curiosity"] ?? 50) - 100) / 18
        let pose = snapshot.avatarConfiguration.characterRaw.count % 2
        return profile.avatar(size: size, pose: pose, warmth: warmth, sheen: sheen)
    }

    private func resolveSignaturePhrase(for snapshot: DotStateSnapshot?) -> String {
        guard let dna = snapshot?.personalityDNA else { return dotName }
        let sig = dna.signature.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sig.isEmpty { return sig }
        return dna.tone.isEmpty ? dotName : dna.tone.capitalized
    }

    private func resolveEvolutionNarrative(
        manifest: DotCheckpointManifest,
        snapshot: DotStateSnapshot?,
        parent: DotCheckpointManifest?
    ) -> (title: String, detail: String) {
        if let parent, parent.stateHash == manifest.stateHash {
            let title = manifest.label.isEmpty ? manifest.kind.title : manifest.label
            let detail = L10n.format("checkpoints.dot_checkpoints.no_state_changes_since_v", table: .checkpoints, "\(parent.version)")
            return (title, detail)
        }

        if let delta = manifest.deltaFromParent {
            var headline = manifest.label.isEmpty ? manifest.kind.title : manifest.label
            if !manifest.label.isEmpty {
                headline = manifest.label
            } else if delta.changedDomains.contains(.personalityDNA) {
                headline = L10n.string("checkpoints.dot_checkpoints.personality_shift", table: .checkpoints)
            } else if delta.memoryAddedCount > 0 || delta.memoryRemovedCount > 0 {
                headline = L10n.string("checkpoints.dot_checkpoints.memory_milestone", table: .checkpoints)
            } else if delta.changedDomains.contains(.activeGoals) {
                headline = L10n.string("checkpoints.dot_checkpoints.goal_updated", table: .checkpoints)
            } else if delta.changedDomains.contains(.skillConfiguration) {
                headline = L10n.string("checkpoints.dot_checkpoints.skills_updated", table: .checkpoints)
            }

            if let note = manifest.note, !note.isEmpty {
                return (headline, note)
            }
            if let goal = snapshot?.activeGoals.primaryGoal, !goal.isEmpty {
                return (headline, goal)
            }
            if let memCount = snapshot?.memoryBlocks.memories.count, memCount > 0 {
                return (headline, L10n.format("checkpoints.dot_checkpoints.memories_93e3", table: .checkpoints, "\(memCount)"))
            }
            if !delta.changedDomains.isEmpty {
                return (headline, delta.changedDomains.prefix(2).map(\.title).joined(separator: " · "))
            }
            return (headline, L10n.string("checkpoints.dot_checkpoints.saved_moment", table: .checkpoints))
        }

        let baselineTitle = manifest.label.isEmpty
            ? L10n.string("checkpoints.dot_checkpoints.initial_baseline", table: .checkpoints)
            : manifest.label
        let memCount = snapshot?.memoryBlocks.memories.count ?? 0
        let baselineDetail = snapshot?.activeGoals.primaryGoal.isEmpty == false
            ? "\(L10n.format("checkpoints.dot_checkpoints.memories_93e3", table: .checkpoints, "\(memCount)")) · \(snapshot?.activeGoals.primaryGoal ?? "")"
            : L10n.string("checkpoints.dot_checkpoints.baseline_memories_skills", table: .checkpoints)
        return (baselineTitle, baselineDetail)
    }

    private func showToast(_ text: String) { TideNotice.say(text) }
}
