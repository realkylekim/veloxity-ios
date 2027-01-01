import Foundation

// MARK: - Modular String Catalog Tables

/// Domain-scoped Apple String Catalog (`.xcstrings`) tables shipped offline inside the app bundle.
enum L10nTable: String, CaseIterable, Sendable {
    case common = "Common"
    case chat = "Chat"
    case dots = "Dots"
    case checkpoints = "Checkpoints"
    case voice = "Voice"
    case intelligence = "Intelligence"
    case health = "Health"
    case vault = "Vault"
    case settings = "Settings"
    case errors = "Errors"
    case accessibility = "Accessibility"
    case appShortcuts = "AppShortcuts"
    case keyboard = "Keyboard"
    case personal = "Personal"
    case web = "Web"
    case mesh = "StarMesh"
    case computer = "Computer"
    case providers = "Providers"
}

// MARK: - Supported Locales & BCP 47 Resolution

/// Supported production locales with BCP 47 tags and native display names.
/// American English (`en`) is the development source language.
enum SupportedLocale: String, CaseIterable, Codable, Identifiable, Sendable {
    case en = "en"
    case zhHantTW = "zh-Hant-TW"
    case zhHans = "zh-Hans"
    case ja = "ja"
    case ko = "ko"
    case fr = "fr"
    case de = "de"
    case es = "es"
    case it = "it"
    case ptBR = "pt-BR"
    case nl = "nl"
    case ar = "ar"
    case he = "he"

    var id: String { rawValue }

    var isRightToLeft: Bool {
        switch self {
        case .ar, .he: true
        default: false
        }
    }

    var nativeDisplayName: String {
        switch self {
        case .en: "English (US)"
        case .zhHantTW: "繁體中文（台灣）"
        case .zhHans: "简体中文"
        case .ja: "日本語"
        case .ko: "한국어"
        case .fr: "Français"
        case .de: "Deutsch"
        case .es: "Español"
        case .it: "Italiano"
        case .ptBR: "Português (Brasil)"
        case .nl: "Nederlands"
        case .ar: "العربية"
        case .he: "עברית"
        }
    }

    /// Resolves any BCP 47 language tag (e.g. `zh-TW`, `zh-Hant-HK`, `pt-PT`, `en-GB`, `ar-SA`)
    /// to the best-matching shipped locale using Apple's language fallback rules.
    static func resolve(_ identifier: String) -> SupportedLocale {
        let normalized = identifier.replacingOccurrences(of: "_", with: "-")
        if let exact = SupportedLocale(rawValue: normalized) {
            return exact
        }
        let lower = normalized.lowercased()
        if lower.hasPrefix("zh-hant") || lower.hasPrefix("zh-tw") || lower.hasPrefix("zh-hk") || lower.hasPrefix("zh-mo") {
            return .zhHantTW
        }
        if lower.hasPrefix("zh") {
            return .zhHans
        }
        if lower.hasPrefix("pt") {
            return .ptBR
        }
        let available = allCases.map(\.rawValue)
        if let matched = Bundle.preferredLocalizations(from: available, forPreferences: [normalized]).first,
           let resolved = SupportedLocale(rawValue: matched) {
            return resolved
        }
        let primary = String(lower.prefix(2))
        return allCases.first(where: { $0.rawValue.lowercased().hasPrefix(primary) }) ?? .en
    }
}

// MARK: - Decoupled Language & Regional Format Preferences

/// Decouples four independent localization axes:
/// 1. App UI Language (inherits iOS Per-App Language Settings)
/// 2. AI Conversation Language (prompts / Dot replies)
/// 3. Voice & Speech Language (ASR / TTS)
/// 4. Regional Formats (dates, numbers, currency, units)
final class AppLocalePreferences: @unchecked Sendable {
    static let shared = AppLocalePreferences()
    static let didChange = Notification.Name("si.veloxity.localePreferencesDidChange")

    private enum Keys {
        static let aiLanguage = "l10n.aiConversationLanguage"
        static let voiceLanguage = "l10n.voiceLanguage"
        static let regionalFormat = "l10n.regionalFormatLocale"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Current resolved App UI locale from the system / iOS Per-App Language preference.
    var resolvedAppLocale: SupportedLocale {
        if let preferred = Bundle.main.preferredLocalizations.first {
            return SupportedLocale.resolve(preferred)
        }
        if let systemFirst = Locale.preferredLanguages.first {
            return SupportedLocale.resolve(systemFirst)
        }
        return .en
    }

    var isRightToLeft: Bool {
        if Locale.Language(identifier: resolvedAppLocale.rawValue).characterDirection == .rightToLeft {
            return true
        }
        return resolvedAppLocale.isRightToLeft
    }

    /// Explicit BCP 47 tag for AI conversations, or `nil` to follow App UI language.
    var aiConversationLanguage: String? {
        get { defaults.string(forKey: Keys.aiLanguage) }
        set {
            if let newValue, !newValue.isEmpty { defaults.set(newValue, forKey: Keys.aiLanguage) }
            else { defaults.removeObject(forKey: Keys.aiLanguage) }
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }

    var effectiveAIConversationLanguage: String {
        aiConversationLanguage ?? resolvedAppLocale.rawValue
    }

    /// Explicit BCP 47 tag for Voice ASR/TTS, or `nil` to follow App UI language.
    var voiceLanguage: String? {
        get { defaults.string(forKey: Keys.voiceLanguage) }
        set {
            if let newValue, !newValue.isEmpty { defaults.set(newValue, forKey: Keys.voiceLanguage) }
            else { defaults.removeObject(forKey: Keys.voiceLanguage) }
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }

    var effectiveVoiceLanguage: String {
        voiceLanguage ?? resolvedAppLocale.rawValue
    }

    /// Explicit regional format locale identifier (e.g. `en_US`, `zh_TW`, `de_DE`), or `nil` for `Locale.autoupdatingCurrent`.
    var regionalFormatIdentifier: String? {
        get { defaults.string(forKey: Keys.regionalFormat) }
        set {
            if let newValue, !newValue.isEmpty { defaults.set(newValue, forKey: Keys.regionalFormat) }
            else { defaults.removeObject(forKey: Keys.regionalFormat) }
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }

    var formattingLocale: Locale {
        if let id = regionalFormatIdentifier, !id.isEmpty {
            return Locale(identifier: id)
        }
        return .autoupdatingCurrent
    }
}

// MARK: - Apple-Native Localization Entry Point

/// Thin, type-safe interface over Apple's native String Catalogs (`.xcstrings`),
/// `String(localized:)`, `LocalizedStringResource`, `AttributedString`, and `FormatStyle`.
enum L10n {
    /// Enable pseudo-localization via `-L10nPseudoLocalize YES` launch argument or debug toggle
    /// to surface hardcoded strings, text expansion (+35%), and truncation issues.
    nonisolated(unsafe) static var pseudoLocalizationEnabled: Bool = {
        ProcessInfo.processInfo.arguments.contains("-L10nPseudoLocalize")
            || ProcessInfo.processInfo.environment["VELOXITY_PSEUDOLOC"] == "1"
    }()

    /// Looks up a localized string from a modular `.xcstrings` table using Apple's native API.
    static func string(
        _ key: String,
        table: L10nTable = .common,
        defaultValue: String? = nil,
        bundle: Bundle = .main,
        locale: Locale? = nil,
        comment: String = ""
    ) -> String {
        let resolved: String
        if let locale {
            var resource = LocalizedStringResource(
                String.LocalizationValue(key),
                table: table.rawValue,
                locale: locale,
                bundle: .atURL(bundle.bundleURL)
            )
            resource.locale = locale
            let value = String(localized: resource)
            resolved = (value == key && defaultValue != nil) ? defaultValue! : value
        } else {
            resolved = bundle.localizedString(forKey: key, value: defaultValue ?? key, table: table.rawValue)
        }
        return pseudoLocalizationEnabled ? pseudoLocalize(resolved) : resolved
    }

    /// Looks up a parameterized localized string (supports positional reordering `%1$@`, `%2$lld`, etc.
    /// and locale-aware number/plural formatting).
    static func format(
        _ key: String,
        table: L10nTable = .common,
        defaultValue: String? = nil,
        bundle: Bundle = .main,
        locale: Locale? = nil,
        _ arguments: CVarArg...
    ) -> String {
        let formatLocale = locale ?? AppLocalePreferences.shared.formattingLocale
        let template = bundle.localizedString(forKey: key, value: defaultValue ?? key, table: table.rawValue)
        let formatted = String(format: template, locale: formatLocale, arguments: arguments)
        return pseudoLocalizationEnabled ? pseudoLocalize(formatted) : formatted
    }

    /// Produces a native `LocalizedStringResource` for SwiftUI `Text`, App Intents, and Widgets.
    static func resource(
        _ key: String,
        table: L10nTable = .common,
        bundle: Bundle = .main
    ) -> LocalizedStringResource {
        LocalizedStringResource(
            String.LocalizationValue(key),
            table: table.rawValue,
            bundle: .atURL(bundle.bundleURL)
        )
    }

    /// Produces a localized Markdown-capable `AttributedString` from a String Catalog entry.
    static func markdown(
        _ key: String,
        table: L10nTable = .common,
        defaultValue: String? = nil,
        bundle: Bundle = .main
    ) -> AttributedString {
        let raw = string(key, table: table, defaultValue: defaultValue, bundle: bundle)
        return (try? AttributedString(markdown: raw)) ?? AttributedString(raw)
    }

    // MARK: - Locale-Aware Foundation FormatStyle Helpers

    static func date(_ date: Date, dateStyle: Date.FormatStyle.DateStyle = .abbreviated, timeStyle: Date.FormatStyle.TimeStyle = .shortened) -> String {
        date.formatted(Date.FormatStyle(date: dateStyle, time: timeStyle, locale: AppLocalePreferences.shared.formattingLocale))
    }

    static func time(_ date: Date) -> String { Self.date(date, dateStyle: .omitted) }

    /// `format` for values that are already in a list.
    static func filled(_ key: String, table: L10nTable = .common, _ values: [CVarArg]) -> String {
        String(format: string(key, table: table), locale: AppLocalePreferences.shared.formattingLocale, arguments: values)
    }

    static func relativeDate(_ date: Date, relativeTo reference: Date = Date()) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = AppLocalePreferences.shared.formattingLocale
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: reference)
    }

    static func number(_ value: Int) -> String {
        value.formatted(IntegerFormatStyle<Int>(locale: AppLocalePreferences.shared.formattingLocale))
    }

    /// Whole numbers only: a tail of decimals changes its length with every step and makes the line jump.
    static func percent(_ fraction: Double) -> String {
        fraction.formatted(FloatingPointFormatStyle<Double>.Percent(locale: AppLocalePreferences.shared.formattingLocale).precision(.fractionLength(0)).rounded(rule: .down))
    }

    static func currency(_ amount: Decimal, code: String) -> String {
        amount.formatted(Decimal.FormatStyle.Currency(code: code, locale: AppLocalePreferences.shared.formattingLocale))
    }

    static func measurement<U: Dimension>(_ value: Double, unit: U, style: Measurement<U>.FormatStyle.UnitWidth = .abbreviated) -> String {
        let m = Measurement(value: value, unit: unit)
        return m.formatted(.measurement(width: style, usage: .asProvided).locale(AppLocalePreferences.shared.formattingLocale))
    }

    // MARK: - Pseudo-Localization Transformer

    /// Transforms strings into accented, +35% expanded bracketed form `[!! ... !!]`
    /// while preserving printf/Swift format specifiers (`%@`, `%lld`, `%1$@`, etc.).
    static func pseudoLocalize(_ input: String) -> String {
        guard !input.isEmpty else { return input }
        let accentMap: [Character: Character] = [
            "a": "á", "e": "é", "i": "í", "o": "ó", "u": "ú",
            "A": "Á", "E": "É", "I": "Í", "O": "Ó", "U": "Ú",
            "c": "ç", "n": "ñ", "y": "ý"
        ]
        var result = ""
        var i = input.startIndex
        while i < input.endIndex {
            let ch = input[i]
            if ch == "%" {
                // Preserve format specifiers verbatim
                result.append(ch)
                i = input.index(after: i)
                while i < input.endIndex {
                    let c = input[i]
                    result.append(c)
                    i = input.index(after: i)
                    if c.isLetter || c == "@" || c == "%" { break }
                }
                continue
            }
            result.append(accentMap[ch] ?? ch)
            i = input.index(after: i)
        }
        let padCount = max(2, input.count / 3)
        let pad = String(repeating: "·", count: min(padCount, 12))
        return "[\(result) \(pad)]"
    }
}
