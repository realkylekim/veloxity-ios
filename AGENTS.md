# AGENTS.md — Veloxity iOS Engineering Standards

This repository uses a **Feature-First Modular Architecture**. Every contributor and coding agent MUST preserve these structural boundaries.

## Mandatory Directory Rules

1. **NEVER dump unrelated files into a flat directory.** There is no `Chat/` catch-all folder. Place every new file in its exact architectural layer:
   - `App/` — Lifecycle (`Lifecycle/`), root navigation shell (`Navigation/`), target plist/entitlements (`Config/`)
   - `Core/` — Localization (`Localization/`), Networking (`Networking/`), Persistence (`Persistence/`), Security & C++ Crypto (`Security/`), Web bridge (`WebBridge/`)
   - `DesignSystem/` — Theme (`Theme/`), Motion (`Motion/`), Adaptive Chrome (`Chrome/`), Shared UI Controls (`Components/`), Core Haptics (`Haptics/`)
   - `Intelligence/` — Inference Runtimes (`Runtime/`), Context Engineering (`Context/`), Encrypted Memory (`Memory/`), Companion Skills (`Skills/`)
   - `Audio/` — Neural TTS (`TTS/`), Voice Capture/ASR (`Capture/`), CallKit (`CallKit/`), Live Activities (`LiveActivity/`)
   - `Rendering/` — Metal Shaders (`Shaders/`), Depth/3D (`Depth/`), Markdown/Math (`Markdown/`), Media/Lightbox (`Media/`)
   - `Platform/` — iPad (`iPad/`), Duo foldable (`Duo/`), Apple Watch adapters (`Watch/`), App Intents (`Shortcuts/`)
   - `Features/<Domain>/` — Feature-first modules (`Authentication/`, `Chat/`, `Dots/`, `Health/`, `Plugins/`, `Settings/`, `Vault/`, `Voice/`), subdivided by `Domain/`, `Models/`, `Data/`, `Services/`, `Intelligence/`, `Presentation/`, `Components/` as appropriate for complexity.
   - `Resources/` — Assets (`Assets/`), ML models (`ML/`), Haptics (`Haptics/`), Bundled Data (`Data/`), Localization (`Localization/`), Licenses (`Licenses/`)
   - `Tests/` — `ChatTests/`, `ChatUITests/`, `DotWatchUITests/`

2. **Physical + Xcode Parity**:
   - `Veloxity.xcodeproj/project.pbxproj` uses explicit `PBXGroup`s and `PBXFileReference`s (not folder-synchronized).
   - Whenever you create, move, or delete a file, update BOTH the physical filesystem and `Veloxity.xcodeproj/project.pbxproj` in the same change, and validate with `plutil -lint Veloxity.xcodeproj/project.pbxproj`.

3. **Dependency Direction**:
   - `Core` and `DesignSystem` MUST NOT depend on `Features` or `App`.
   - Avoid creating God Objects or Massive View Controllers (> 800 lines). Split large features into Models, Data/Services, ViewModels, Views, and Sheets.
   - Cross-feature navigation MUST use explicit routes (`WorkspaceDestination`) or injected navigator callbacks.

4. **Local-First Privacy & Grounding**:
   - Never upload local-only memories, vault files, or local Dot Journal entries to cloud APIs without explicit per-feature user authorization.
   - Never leak chain-of-thought (`<think>...</think>`) or fabricated events into user-facing Dot Journals or replies.

5. **Internationalization & Localization (Apple-Native String Catalogs)**:
   - NEVER reintroduce inline bilingual helpers (`BotProfile.text`, `studioCopyText`, `libraryText`, `dotCopy`, `albumText`, `depthText`, `tr(`, or `NSLocalizedString`) or mechanical `Traditional-Simplified` script conversion.
   - All user-facing strings MUST live in modular `.xcstrings` String Catalogs under `Resources/Localization/` accessed through `L10n` (`Core/Localization/Localization.swift`).
   - Run `python3 scripts/l10n/validate_localization.py` before committing; see `docs/localization/README.md`.

6. **Verification Before Completion**:
   - Always verify compilation with `xcodebuild build-for-testing -project Veloxity.xcodeproj -scheme Veloxity -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max'` (or simulator UDID) and verify `DotWatch` / `VoiceWidget` targets remain intact.
   - See `docs/architecture/README.md` for full architectural specifications.
