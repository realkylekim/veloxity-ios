# Veloxity iOS Architecture

Veloxity for iOS follows a **Feature-First Modular Architecture** designed for clear domain boundaries, high cohesion, low coupling, independent testability, and multi-form-factor Apple platform delivery (iPhone, iPad, iPhone Duo, Apple Watch, Widgets, and Live Activities).

---

## Top-Level Directory Layout

```text
chat_veloxity_ios/
├── App/                      # Application lifecycle, root navigation shell, target config
│   ├── Lifecycle/            # AppDelegate, SceneDelegate, local notices
│   ├── Navigation/           # HomeController, NavigationDrawer, WorkspaceController/Layout/Watermark
│   └── Config/               # Info.plist, Chat.entitlements
├── Core/                     # Foundational infrastructure (zero upward dependency on Features/)
│   ├── Networking/           # ChatAPI, ChatArchive, ServiceRegion
│   ├── Persistence/          # LocalStore (GGUF model catalog), ICloudBackup
│   ├── Security/             # LocalVault, VaultClient, VaultVerification, Bridging/VolumeReader.h, Crypto/VolumeReader.cpp
│   └── WebBridge/            # BrowserInteractions
├── DesignSystem/             # Ivory Tide tokens, Liquid Glass chrome, Core Haptics, motion primitives
│   ├── Theme/                # TideTheme, TideView, AccentSwitch
│   ├── Motion/               # TideMotion, ThinkingMotion, MessageDust, ParticleSky
│   ├── Chrome/               # AdaptiveChrome, PrismEdge
│   ├── Components/           # Controls, ActionPalette, CommandMenu, ToolArtwork
│   └── Haptics/              # TouchFeedback (Core Haptics engine), HapticLab
├── Intelligence/             # On-device & hybrid AI runtime, Context Engineering, Memory, Skills
│   ├── Runtime/              # HybridRuntime, AppleModel, LocalEngine (llama.cpp), CustomProvider
│   ├── Context/              # DotContext, DotOutput, DotContextInspector
│   ├── Memory/               # CompanionJournal (AES-GCM local memory store)
│   └── Skills/               # Companion (profile, skill registry, runtime compiler)
├── Audio/                    # Neural TTS, ASR/Voice capture, CallKit, Voice Live Activities
│   ├── TTS/                  # Kokoro.cpp, NeuralVoice
│   ├── Capture/              # VoiceDraft
│   ├── CallKit/              # DotCalls
│   └── LiveActivity/         # VoiceActivityAttributes, VoiceActivitySession
├── Rendering/                # Metal shaders, 3D depth rendering, Markdown/Math, Media/Lightbox
│   ├── Shaders/              # Prism.metal
│   ├── Depth/                # DepthRenderer, DepthEditor, DepthAlbum
│   ├── Markdown/             # MessageMarkdown
│   └── Media/                # PhotoLightbox, MediaPanel, MediaSelection
├── Platform/                 # Multi-form-factor and Apple ecosystem adapters
│   ├── iPad/                 # PadSidebar
│   ├── Duo/                  # DuoWorkspace (foldable dual-pane)
│   ├── Watch/                # WatchRelay, WristMessages
│   └── Shortcuts/            # DotShortcuts (App Intents)
├── Features/                 # Business domains organized feature-first
│   ├── Authentication/       # WebLogin, Welcome
│   ├── Chat/                 # Presentation/, Components/, Preferences/
│   ├── Dots/                 # Profile/, Personality/, Activity/, Studio/, Journal/
│   ├── Health/               # Models/, Services/, ViewModels/, Views/, Intents/, Utilities/
│   ├── Plugins/              # Presentation/, Research/, Study/, Library/, Scheduled/
│   ├── Settings/             # Presentation/ (Settings, Account, CustomProvider, ModelHub)
│   ├── Vault/                # Presentation/ (LocalVaultController)
│   └── Voice/                # Presentation/ (VoiceConversation, VoiceStage)
├── Resources/                # Bundled assets, localizations, CoreML, AHAP haptics, data, licenses
│   ├── Assets/               # Assets.xcassets, TideMark.icon
│   ├── Data/                 # CompanionSkills.json
│   ├── Haptics/              # Dissolve.ahap
│   ├── Licenses/             # Third-party license texts
│   ├── Localization/         # en, es, fr, ja, zh-Hans, zh-Hant (.lproj)
│   └── ML/                   # DepthAnythingV2SmallF16P6.mlpackage
├── Tests/                    # Unit tests, UI tests, Watch UI tests
│   ├── ChatTests/            # Unit & integration tests (incl. DotJournalTests, DotStudioTests, WorkspaceTests)
│   ├── ChatUITests/          # iOS UI tests
│   └── DotWatchUITests/      # watchOS UI tests
├── DotWatch/                 # watchOS companion target root
├── VoiceWidget/              # WidgetKit & Live Activity extension target root
├── HealthShared/             # Shared Health/Oxygen models across App, Watch, and Widget targets
└── Vendor/                   # Prebuilt XCFrameworks & C++ dependencies (llama, onnxruntime, Botan, Kokoro)
```

---

## Dependency Direction

Dependencies flow strictly downward from application shell and features toward foundational layers:

```text
          ┌──────────────┐
          │     App      │  (Composition root, scenes, navigation)
          └──────┬───────┘
                 ▼
     ┌───────────────────────┐      ┌──────────────┐
     │       Features        │◄────►│   Platform   │
     └─────┬─────┬─────┬─────┘      └──────────────┘
           ▼     ▼     ▼
 ┌──────────────┐ ┌──────────────┐ ┌──────────────┐
 │ Intelligence │ │    Audio     │ │  Rendering   │
 └──────┬───────┘ └──────┬───────┘ └──────┬───────┘
        └────────┬───────┴────────┬───────┘
                 ▼                ▼
         ┌──────────────┐ ┌──────────────┐
         │ DesignSystem │ │     Core     │
         └──────────────┘ └──────────────┘
```

### Hard Rules
1. **`Core/`** MUST NOT import or reference `Features/`, `App/`, or UI controllers.
2. **`DesignSystem/`** MUST NOT depend on business domain state (`Features/` or `Intelligence/`).
3. **`Intelligence/`** owns inference routing, context compilation, and encrypted memory; UI views in `Features/` consume it through explicit pipelines and protocols.
4. **`Features/`** domains MUST NOT couple directly to another feature's internal view controllers — communicate via explicit navigation callbacks (`WorkspaceDestination`, `DotJournalNavigator`) or domain services (`DotJournalPipeline`).
5. **Physical Parity**: Every directory on disk MUST correspond 1:1 with its Xcode `PBXGroup` in `Veloxity.xcodeproj/project.pbxproj`. Flat dumping of unrelated files into a single directory is prohibited.

---

## Dot Journal System Architecture (`Features/Dots/Journal/`)

The Dot Journal System exemplifies the target modular pattern inside `Features/Dots/Journal/`:
- **`Domain/DotJournalSchema.swift`**: Pure `Sendable`/`Codable`/`Hashable` models, metadata, policies, cross-references, Knowledge Garden nodes, Dreaming sessions, and Checkpoints.
- **`Data/DotJournalStore.swift`**: Per-Dot AES-256-GCM encrypted persistence with device-only Keychain key and in-memory SQLite3 FTS5 index (`NLTokenizer` CJK + EN segmentation).
- **`Data/DotJournalCloudSync.swift`**: Incremental cursor sync, conflict detection/resolution, tombstone propagation, and hard-enforced local-only upload guard (`cloudSyncAuthorized` defaults to `false`).
- **`Intelligence/DotJournalIntelligence.swift`**: Grounding Guard (anti-fabrication, anti-CoT stripping, anti-verbatim copy), Sensitivity Filter, Significance Evaluator, Semantic Deduplicator, Auto-Tagger, Hybrid FTS5 + Semantic RRF Search Engine with NL query parsing, Cross-Reference Engine, and Summarizer.
- **`Intelligence/DotJournalComposer.swift`**: Multi-backend on-device composer (`AppleModel` → `MLX/CustomProvider` → `llama.cpp` → `GroundedLocalProseComposer`) and `@MainActor` `DotJournalPipeline`.
- **`Presentation/`**: Separated cleanly into `DotJournalViewModel.swift`, `DotJournalViews.swift`, `DotJournalSheets.swift`, and `DotJournalViewController.swift`.

---

## Engineering Standards & Conventions

- **File Naming**: `<Feature><Role>.swift` (e.g., `DotJournalStore.swift`, `StudioModels.swift`, `PersonalityStudioController.swift`). Avoid ambiguous generic names like `Helpers.swift` or `Manager.swift`.
- **File Size Budget**: Keep Swift files focused on a single cohesive responsibility (target < 600–800 lines). When a controller or view grows beyond one concern, decompose along Domain / Data / Presentation / Components boundaries.
- **Access Control**: Default to `private` / `fileprivate` for implementation details; expose `internal` only at module boundaries; use `final` on non-subclassed classes.
- **Concurrency & Safety**: Keep UI state on `@MainActor`; offload heavy CPU/crypto/inference work to actors (`LocalEngine`) or background tasks; never block the main thread.
- **Privacy by Construction**: Local-only private data (`CompanionJournal`, `LocalVault`, `DotJournalStore`) MUST stay encrypted at rest with `.completeFileProtection`, `isExcludedFromBackup = true`, and device-only keys, and MUST NEVER cross into cloud prompts or uploads without explicit user authorization.

## Local inference optimization

See [Offline inference optimization](InferenceOptimization.md) for sampling, automated search, the on-device tuning lab, experimental evidence, verification commands and profile deployment gates.
