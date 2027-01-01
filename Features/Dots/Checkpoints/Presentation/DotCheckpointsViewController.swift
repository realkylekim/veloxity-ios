import CryptoKit
import SwiftUI
import UIKit

/// UIKit host controller for the Dot Checkpoints Time Machine experience.
final class DotCheckpointsViewController: UIHostingController<DotCheckpointsRootView> {
    init(
        dotId: String,
        dotName: String,
        studioDot: StudioDot? = nil,
        portrait: UIImage? = nil,
        api: ChatAPI = ChatAPI(),
        service: DotCheckpointService? = nil,
        initialFocusProgress: Double? = nil,
        presentsCloseButton: Bool = true
    ) {
        let viewModel = DotCheckpointsViewModel(
            dotId: dotId,
            dotName: dotName,
            studioDot: studioDot,
            portrait: portrait,
            api: api,
            service: service,
            initialFocusProgress: initialFocusProgress
        )
        weak var weakSelf: DotCheckpointsViewController?
        let closeAction: (() -> Void)? = presentsCloseButton ? {
            weakSelf?.dismiss(animated: true)
        } : nil
        super.init(rootView: DotCheckpointsRootView(model: viewModel, onClose: closeAction))
        weakSelf = self
        view.backgroundColor = TideTheme.paper.color
        title = L10n.string("checkpoints.dot_checkpoints_view.checkpoints", table: .checkpoints)
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    #if DEBUG
    /// Launches an isolated in-tmp multi-scale archive fixture (`count`: 0, 1, 5, 10, 30, 100+)
    /// so Time Machine geometry, Rack Focus optics, and Focus+Context timeline scaling can be
    /// verified without touching user checkpoint storage or Keychain state.
    static func debugPreview(
        count: Int = 10,
        focusProgress: Double = 0
    ) -> DotCheckpointsViewController {
        let clampedCount = max(0, count)
        let previewRoot = FileManager.default.temporaryDirectory
            .appending(path: "tm-preview-\(clampedCount)", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: previewRoot)

        let fixedKey = SymmetricKey(data: Data(SHA256.hash(data: Data("xythera-tm-debug-preview-key".utf8))))
        let isolatedStore = DotCheckpointStore(directory: previewRoot, keyProvider: { fixedKey })
        let isolatedService = DotCheckpointService(store: isolatedStore)
        let previewDotId = "dot-preview-muse"
        let previewDotName = "Muse"

        let now = Date()
        let cal = Calendar.current
        let characters: [BotProfile.Character] = [.muse, .cloud, .spark, .orbit, .bloom, .echo, .sunny]
        let tints: [BotProfile.Tint] = [.sky, .pearl, .gold, .rose, .coral, .lime]
        let kinds: [DotCheckpointKind] = [.automatic, .manual, .preDreaming, .preUpdate, .milestone]
        let tones = ["Thoughtful", "Calm", "Curious", "Incisive", "Warm", "Lucid"]
        let goals = [
            "Synthesize weekly reading notes",
            "Track research hypotheses",
            "Maintain concise studio journal",
            "Refine creative problem framing",
            "Organize long-term memory graph",
        ]

        // Generate strictly monotonic chronological history from oldest (step = 0) to newest (step = clampedCount - 1).
        for step in 0..<clampedCount {
            let reverseOffset = clampedCount - 1 - step

            let timestamp: Date
            if clampedCount == 1 {
                timestamp = now
            } else if reverseOffset == 0 {
                timestamp = now
            } else if reverseOffset <= 2 {
                // Same-day tight capture cluster near Present.
                timestamp = now.addingTimeInterval(-Double(reverseOffset) * 180)
            } else if reverseOffset <= 5 {
                timestamp = now.addingTimeInterval(-Double(reverseOffset - 2) * 3600 * 3.5)
            } else if reverseOffset == 6 {
                timestamp = cal.date(byAdding: .day, value: -1, to: now) ?? now.addingTimeInterval(-86400)
            } else {
                // Strictly increasing days back across months & years.
                let daysBack = 2 + (reverseOffset - 6) * 5
                timestamp = cal.date(byAdding: .day, value: -daysBack, to: now) ?? now.addingTimeInterval(-Double(daysBack) * 86400)
            }

            // Force two identical-state captures at reverseOffset 1 & 2 (when count >= 5) to verify independent cards.
            let logicalStep = (clampedCount >= 5 && (reverseOffset == 1 || reverseOffset == 2))
                ? max(0, clampedCount - 3)
                : step

            let character = characters[(logicalStep / 4) % characters.count]
            let tint = tints[(logicalStep / 2) % tints.count]
            let warmth = 38 + ((logicalStep * 11) % 52)
            let curiosity = 46 + ((logicalStep * 7) % 48)
            let playfulness = 30 + ((logicalStep * 13) % 54)
            let kind: DotCheckpointKind = (logicalStep == 0)
                ? .manual
                : (logicalStep % 9 == 0 ? .milestone : kinds[logicalStep % kinds.count])

            let label: String
            switch kind {
            case .milestone:
                label = "Research Breakthrough #\(step / 9 + 1)"
            case .preDreaming:
                label = "Pre-Dreaming Consolidation"
            case .preUpdate:
                label = "Personality Tuning"
            case .manual:
                label = logicalStep == clampedCount - 1 ? "Studio Session Save" : "Manual Bookmark"
            case .automatic:
                label = "Scheduled Snapshot"
            case .preRestore:
                label = "Safety Checkpoint"
            }

            let memCount = 2 + (logicalStep % 4)
            let memories = (0..<memCount).map { idx in
                DotMemoryRecordSnapshot(
                    id: "mem-\(idx)",
                    kind: idx % 2 == 0 ? "insight" : "preference",
                    text: "Captured context note #\(idx + 1) during revision \(logicalStep + 1).",
                    revision: logicalStep + 1,
                    recordedAt: timestamp
                )
            }

            let snapshot = DotStateSnapshot(
                identity: DotIdentitySnapshot(
                    dotId: previewDotId,
                    name: previewDotName,
                    createdAt: timestamp,
                    customCharacter: character.rawValue,
                    isCloudDot: false
                ),
                personalityDNA: DotPersonalityDNASnapshot(
                    tone: tones[logicalStep % tones.count].lowercased(),
                    detail: 55 + (logicalStep % 30),
                    expressivity: 50 + (logicalStep % 35),
                    genomeValues: [
                        "warmth": warmth,
                        "curiosity": curiosity,
                        "playfulness": playfulness,
                        "calm": 45 + (logicalStep % 40),
                    ],
                    signature: "\(tones[logicalStep % tones.count]) · Clear · Expressive"
                ),
                voiceDNA: DotVoiceDNASnapshot(neuralVoice: 1, pair: 0, rate: 1.0, pause: 0.25, emphasis: 1.0),
                relationshipState: DotRelationshipSnapshot(
                    role: "Research Companion",
                    archetype: 0,
                    receipts: true,
                    presence: true,
                    customRole: ""
                ),
                memoryBlocks: DotMemoryBlocksSnapshot(
                    longTermInstruction: "Be thoughtful, accurate, and grounded in observable work.",
                    memories: memories
                ),
                knowledgeGraph: DotKnowledgeGraphSnapshot(nodes: [
                    .init(
                        id: UUID(),
                        topic: "Time Machine Architecture",
                        distilledFact: "Rebuilds optical stack depth continuously across snapshots.",
                        tags: ["spatial", "optics"],
                        confidence: 0.94
                    )
                ]),
                journalState: DotJournalStateSnapshot(
                    journalRevision: logicalStep + 1,
                    activeEntryCount: 4 + (logicalStep % 9),
                    highlightEntryIds: [],
                    policy: DotJournalPolicy()
                ),
                conversationContext: DotConversationContextSnapshot(
                    activeThreadId: nil,
                    recentTopics: ["Spatial UI", "Core Haptics", "Metal Shaders"],
                    turnCount: 12 + logicalStep * 2
                ),
                activeGoals: DotActiveGoalsSnapshot(
                    primaryGoal: goals[logicalStep % goals.count],
                    trackedGoals: goals
                ),
                pendingTasks: DotPendingTasksSnapshot(tasks: []),
                skillConfiguration: DotSkillConfigurationSnapshot(
                    companionSkills: ["Research", "Critique", "Writing"],
                    studioTools: ["Notes", "Web"],
                    skillPackageVersion: 2
                ),
                agentPreferences: DotAgentPreferencesSnapshot(
                    preferredEffort: "high",
                    replyStyle: "editorial",
                    useMemory: true,
                    formatMarkdown: true
                ),
                avatarConfiguration: DotAvatarConfigurationSnapshot(
                    characterRaw: character.rawValue,
                    tintRaw: tint.rawValue
                )
            )

            let deps = CheckpointDependencyManifest(
                appVersion: "2.0",
                schemaVersion: DotStateSnapshot.currentSchemaVersion,
                skillPackageVersion: 2,
                modelRoute: "On-Device",
                modelIdentifier: "Apple Foundation Models"
            )

            _ = try? isolatedStore.saveCheckpoint(
                dotId: previewDotId,
                snapshot: snapshot,
                kind: kind,
                label: label,
                note: kind == .milestone ? "Pinned milestone across long-term knowledge graph." : nil,
                dependencyManifest: deps,
                createdAt: timestamp
            )
        }

        let clampedProgress = min(max(0, focusProgress), Double(max(0, clampedCount - 1)))
        return DotCheckpointsViewController(
            dotId: previewDotId,
            dotName: previewDotName,
            service: isolatedService,
            initialFocusProgress: clampedProgress,
            presentsCloseButton: true
        )
    }
    #endif
}
