import XCTest
@testable import Veloxity

final class LocalizationTests: XCTestCase {

    // MARK: - BCP 47 Locale Resolution & Fallback

    func testBCP47LocaleResolutionAndFallback() {
        XCTAssertEqual(SupportedLocale.resolve("en-US"), .en)
        XCTAssertEqual(SupportedLocale.resolve("en_GB"), .en)
        XCTAssertEqual(SupportedLocale.resolve("zh-Hant-TW"), .zhHantTW)
        XCTAssertEqual(SupportedLocale.resolve("zh-TW"), .zhHantTW)
        XCTAssertEqual(SupportedLocale.resolve("zh-Hant-HK"), .zhHantTW)
        XCTAssertEqual(SupportedLocale.resolve("zh-Hans-CN"), .zhHans)
        XCTAssertEqual(SupportedLocale.resolve("zh-CN"), .zhHans)
        XCTAssertEqual(SupportedLocale.resolve("pt-PT"), .ptBR)
        XCTAssertEqual(SupportedLocale.resolve("pt-BR"), .ptBR)
        XCTAssertEqual(SupportedLocale.resolve("ar-SA"), .ar)
        XCTAssertEqual(SupportedLocale.resolve("he-IL"), .he)
        XCTAssertEqual(SupportedLocale.resolve("ja-JP"), .ja)
        XCTAssertEqual(SupportedLocale.resolve("ko-KR"), .ko)
        XCTAssertEqual(SupportedLocale.resolve("xx-UNKNOWN"), .en)
    }

    func testRTLDirectionalityFlags() {
        XCTAssertTrue(SupportedLocale.ar.isRightToLeft)
        XCTAssertTrue(SupportedLocale.he.isRightToLeft)
        XCTAssertFalse(SupportedLocale.en.isRightToLeft)
        XCTAssertFalse(SupportedLocale.zhHantTW.isRightToLeft)
        XCTAssertFalse(SupportedLocale.ja.isRightToLeft)
    }

    // MARK: - Decoupled Language & Regional Format Preferences

    func testDecoupledLanguagePreferences() throws {
        let suiteName = "LocalizationTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = AppLocalePreferences(defaults: defaults)
        XCTAssertNil(prefs.aiConversationLanguage)
        XCTAssertNil(prefs.voiceLanguage)
        XCTAssertNil(prefs.regionalFormatIdentifier)

        // Setting AI conversation language must NOT affect voice or regional format
        prefs.aiConversationLanguage = SupportedLocale.ja.rawValue
        XCTAssertEqual(prefs.effectiveAIConversationLanguage, "ja")
        XCTAssertNotEqual(prefs.effectiveVoiceLanguage, "ja")

        // Setting Voice language independently
        prefs.voiceLanguage = SupportedLocale.de.rawValue
        XCTAssertEqual(prefs.effectiveVoiceLanguage, "de")
        XCTAssertEqual(prefs.effectiveAIConversationLanguage, "ja")

        // Setting Regional Format independently
        prefs.regionalFormatIdentifier = "de_DE"
        XCTAssertEqual(prefs.formattingLocale.identifier, "de_DE")
    }

    // MARK: - Structured Console API Error Protocol

    func testStructuredAPIErrorDecodingAndLocalization() throws {
        let json = """
        {
            "error_code": "rate_limit.exceeded",
            "message_key": "api.error.rate_limit.exceeded",
            "parameters": { "retry_after": "30" },
            "diagnostic_message": "RAW_BACKEND_ENGLISH_SHOULD_NOT_LEAK",
            "request_id": "req_123"
        }
        """
        let data = Data(json.utf8)
        let payload = try XCTUnwrap(APIErrorLocalizer.parse(data: data, status: 429))
        XCTAssertEqual(payload.errorCode, "rate_limit.exceeded")
        XCTAssertEqual(payload.requestId, "req_123")
        XCTAssertEqual(payload.diagnosticMessage, "RAW_BACKEND_ENGLISH_SHOULD_NOT_LEAK")

        let enMessage = APIErrorLocalizer.localizedMessage(
            code: payload.errorCode,
            messageKey: payload.messageKey,
            parameters: payload.parameters,
            status: 429,
            locale: Locale(identifier: "en")
        )
        XCTAssertFalse(enMessage.contains("RAW_BACKEND_ENGLISH_SHOULD_NOT_LEAK"))
        XCTAssertFalse(enMessage.isEmpty)

        let twMessage = APIErrorLocalizer.localizedMessage(
            code: payload.errorCode,
            messageKey: payload.messageKey,
            parameters: payload.parameters,
            status: 429,
            locale: Locale(identifier: "zh-Hant-TW")
        )
        XCTAssertFalse(twMessage.contains("RAW_BACKEND_ENGLISH_SHOULD_NOT_LEAK"))
        XCTAssertFalse(twMessage.isEmpty)
    }

    func testNestedAPIErrorFallbackByHTTPStatus() throws {
        let json = #"{"error":{"code":"unknown_backend_code","message":"Internal DB panic"}}"#
        let payload = try XCTUnwrap(APIErrorLocalizer.parse(data: Data(json.utf8), status: 503))
        let resolvedCode = APIErrorCode.resolve(code: payload.errorCode, status: 503)
        XCTAssertEqual(resolvedCode, .serverUnavailable)
        let userText = APIErrorLocalizer.localizedMessage(code: payload.errorCode, status: 503, locale: Locale(identifier: "en"))
        XCTAssertFalse(userText.contains("Internal DB panic"))
    }

    // MARK: - Pseudo-Localization & Specifier Preservation

    func testPseudoLocalizationPreservesFormatSpecifiers() {
        let input = "Restore v%1$@ (%2$lld memories)"
        let pseudo = L10n.pseudoLocalize(input)
        XCTAssertTrue(pseudo.hasPrefix("["))
        XCTAssertTrue(pseudo.hasSuffix("]"))
        XCTAssertTrue(pseudo.contains("%1$@"), "Positional string specifier must survive pseudo-localization")
        XCTAssertTrue(pseudo.contains("%2$lld"), "Positional integer specifier must survive pseudo-localization")
        XCTAssertGreaterThan(pseudo.count, input.count)
    }

    // MARK: - Offline String Catalog Multi-Locale Resolution

    func testModularStringCatalogsResolveOfflineAcrossLocales() {
        let twCancel = L10n.string("Cancel", table: .common, locale: Locale(identifier: "zh-Hant-TW"))
        let jaCancel = L10n.string("Cancel", table: .common, locale: Locale(identifier: "ja"))
        let arCancel = L10n.string("Cancel", table: .common, locale: Locale(identifier: "ar"))
        let heCancel = L10n.string("Cancel", table: .common, locale: Locale(identifier: "he"))

        XCTAssertEqual(twCancel, "取消")
        XCTAssertEqual(jaCancel, "キャンセル")
        XCTAssertEqual(arCancel, "إلغاء")
        XCTAssertEqual(heCancel, "ביטול")
    }
}
