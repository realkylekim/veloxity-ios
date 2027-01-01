# Veloxity iOS Localization Architecture

Veloxity uses Apple's native **String Catalog (`.xcstrings`)** toolchain as the single source of truth for all user-facing strings across iOS, iPadOS, iPhone Duo, watchOS (`DotWatch`), and WidgetKit/Live Activities (`VoiceWidget`). All localization resources ship inside the app bundle and operate **100% offline** without runtime network or AI translation calls.

---

## 1. Modular String Catalog Layout

All localization catalogs reside under `Resources/Localization/` and are organized by functional domain:

| Catalog | `L10nTable` | Ownership & Scope |
|---|---|---|
| `Common.xcstrings` | `.common` | Shared navigation, buttons, actions, plugins, and dynamic key lookups |
| `Chat.xcstrings` | `.chat` | Conversations, composer, quote/reply, attachments, effort panel |
| `Dots.xcstrings` | `.dots` | Dot Profile, Dot Studio, Personality Studio, Dot Activity, Dot Journal |
| `Checkpoints.xcstrings` | `.checkpoints` | Spatial Time Machine, Restore Plan, Semantic Diff, Fork, Advanced Details |
| `Voice.xcstrings` | `.voice` | Live Voice, CallKit, Voice Widget / Live Activity, ASR & TTS |
| `Intelligence.xcstrings` | `.intelligence` | Apple Foundation Models, Local Model Hub, Companion Skills, Hybrid Runtime |
| `Health.xcstrings` | `.health` | Oxygen hydration tracking, Meals, Food Vision, Calendar, HealthKit |
| `Vault.xcstrings` | `.vault` | Local Vault, Files Library, Depth Album & Depth Editor |
| `Settings.xcstrings` | `.settings` | Settings, Language & Region, Account, Subscription, Apple Watch companion |
| `Errors.xcstrings` | `.errors` | Language-agnostic structured API errors (`api.error.*`) and domain `LocalizedError` messages |
| `Accessibility.xcstrings` | `.accessibility` | VoiceOver labels, hints, and values |
| `AppShortcuts.xcstrings` | `.appShortcuts` | Siri & App Intents shortcut phrases |

---

## 2. Supported Locales & BCP 47 Resolution

- **Development / Source Language**: American English (`en`)
- **Shipped Target Locales (13 total)**:
  - `en` (English — US)
  - `zh-Hant-TW` (Traditional Chinese — Taiwan idiomatic terminology)
  - `zh-Hans` (Simplified Chinese — Mainland China terminology)
  - `ja` (Japanese)
  - `ko` (Korean)
  - `fr` (French)
  - `de` (German)
  - `es` (Spanish)
  - `it` (Italian)
  - `pt-BR` (Brazilian Portuguese)
  - `nl` (Dutch)
  - `ar` (Arabic — RTL)
  - `he` (Hebrew — RTL)

### Decoupled Language & Regional Preferences (`Core/Localization/Localization.swift`)
`AppLocalePreferences` decouples four independent axes so changing one never corrupts another:
1. **App Interface Language**: Inherits iOS Per-App Language Settings (`Bundle.main.preferredLocalizations`), resolved via `SupportedLocale.resolve(_:)`.
2. **AI Conversation Language**: Passed independently to `DotContext` and `DotJournalComposer`. Defaults to following App Interface Language.
3. **Voice & Speech Language**: Used independently by `VoiceDraft` (ASR) and `DotPersonality` / TTS audition. Defaults to following App Interface Language.
4. **Regional Formats**: Drives Foundation `FormatStyle` dates, relative times, numbers, currency, percentages, and measurements (`L10n.date`, `L10n.relativeDate`, `L10n.number`, `L10n.percent`, `L10n.currency`, `L10n.measurement`).

---

## 3. Key Naming & Developer Usage

### Naming Convention
Use semantic dot-namespaced keys:
```text
<domain>.<context>.<semantic_slug>
```
Examples:
- `checkpoints.dot_checkpoints.restore_v`
- `settings.language.ai_conversation`
- `api.error.rate_limit.exceeded`

### Calling `L10n`
```swift
// Static string
let title = L10n.string("settings.language.section_title", table: .settings)

// Parameterized / Pluralized string (supports positional reordering %1$@, %2$lld)
let steps = L10n.format("dots.studio.steps_count", table: .dots, count)

// SwiftUI / App Intents LocalizedStringResource
let res = L10n.resource("voice.widget.phase.listening", table: .voice)

// Markdown AttributedString
let md = L10n.markdown("chat.welcome.markdown", table: .chat)
```

### Strictly Prohibited Patterns
- **NEVER** reintroduce `BotProfile.text("en", "zh")`, `studioCopyText`, `libraryText`, `dotCopy`, `albumText`, `depthText`, `tr(`, or `NSLocalizedString`.
- **NEVER** branch UI strings on `Locale.preferredLanguages` or `Bundle.main.preferredLocalizations`.
- **NEVER** mechanically convert Simplified ↔ Traditional Chinese (`StringTransform("Traditional-Simplified")`). Taiwan Traditional Chinese (`zh-Hant-TW`) MUST use natural Taiwan terminology (e.g. 檔案、網路、資訊、軟體、記憶體、設定、專案、檢查點、匯入、匯出、本機).
- **NEVER** manually concatenate numbers and nouns (`"\(n) " + label`); always use parameterized `.xcstrings` entries with `variations.plural`.

---

## 4. Language-Agnostic Structured API Error Protocol

`Core/Localization/LocalizedAPIError.swift` defines the contract between the Console API and the iOS client:
```json
{
  "error_code": "rate_limit.exceeded",
  "message_key": "api.error.rate_limit.exceeded",
  "parameters": { "retry_after": "30" },
  "diagnostic_message": "Rate limit bucket exhausted on shard-3",
  "request_id": "req_01J..."
}
```
- `ChatFault` separates stable `code: APIErrorCode` and `diagnosticMessage: String?` (telemetry/logging only) from `LocalizedError.errorDescription` (resolved offline via `Errors.xcstrings`).
- Raw backend English error strings are never displayed directly to users.

---

## 5. Adding a New Language

1. Add the BCP 47 tag to `knownRegions` in `Veloxity.xcodeproj/project.pbxproj`.
2. Add a case to `SupportedLocale` in `Core/Localization/Localization.swift` (setting `isRightToLeft = true` for RTL scripts).
3. Add translations for every key across all 12 `.xcstrings` files under `Resources/Localization/`.
4. Add the locale tag to `REQUIRED_LOCALES` in `scripts/l10n/validate_localization.py`.
5. Run the CI Quality Gate:
   ```bash
   python3 scripts/l10n/validate_localization.py
   ```

---

## 6. QA, Pseudo-Localization, RTL & CI Quality Gate

- **Pseudo-Localization**: Pass `-L10nPseudoLocalize` as an Xcode launch argument (or set `VELOXITY_PSEUDOLOC=1`) to wrap all localized strings in accented +35% expanded `[... ···]` markers while preserving `%@` / `%lld` specifiers.
- **RTL Testing**: Run with `-AppleTextDirection YES -NSForceRightToLeftWritingDirection YES` or switch simulator language to Arabic (`ar`) / Hebrew (`he`).
- **CI Quality Gate**: Run `python3 scripts/l10n/validate_localization.py` on every PR and before Release builds. It fails on missing keys, empty translations, specifier mismatches, unresolved Swift keys, or any reintroduction of legacy localization helpers.
