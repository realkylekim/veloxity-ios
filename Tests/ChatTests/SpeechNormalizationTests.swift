import Foundation
import XCTest
@testable import Veloxity

final class SpeechNormalizationTests: XCTestCase {
    private let domain = "SpeechNormalizationTests." + UUID().uuidString
    private lazy var defaults = UserDefaults(suiteName: domain)!

    override func tearDown() {
        defaults.removePersistentDomain(forName: domain)
        super.tearDown()
    }

    func testTaiwanDialectBoundariesAndSharedScripts() {
        for locale in ["zh", "zh-Hant-TW", "zh_TW", "zh-TW-u-nu-hanidec", "cmn-Hant-TW"] {
            XCTAssertTrue(MandarinLanguageProfile.isTaiwan(locale))
            XCTAssertEqual(SpeechFrontend.segments("三月", language: locale, defaults: defaults).first?.language, "zh-TW")
        }
        for locale in ["zh-Hans", "zh-Hant-HK", "zh-CN", "zh-SG", "ja-JP", "ko-KR", "en-US", "yue-HK"] {
            XCTAssertFalse(MandarinLanguageProfile.isTaiwan(locale))
            XCTAssertEqual(MandarinLanguageProfile.normalizeEntities("民國115年", language: locale), "民國115年")
        }
        XCTAssertTrue(SpeechFrontend.setSpokenForm("車站", for: "車站名", language: "zh-TW", defaults: defaults))
        XCTAssertTrue(SpeechFrontend.setSpokenForm("えき", for: "車站名", language: "ja", defaults: defaults))
        for (locale, expected) in [("ja-JP", "えき"), ("zh-Hant-TW", "車站"), ("zh-CN", "車站名"), ("ko-KR", "車站名")] {
            XCTAssertEqual(SpeechFrontend.source("車站名", language: locale, defaults: defaults), expected)
        }
    }

    func testTaiwanNumbersStayLocalAndSlashesDoNotSplitADate() {
        func tw(_ text: String) -> String { MandarinLanguageProfile.normalizeEntities(text, language: "zh-TW") }
        XCTAssertEqual(tw("2026/06/01"), "2026/06/01")
        XCTAssertEqual(tw("請用3/4杯"), "請用四分之三杯")
        XCTAssertEqual(tw("面積2 km^2"), "面積二平方公里")
        XCTAssertEqual(tw("時速90km/h"), "時速每小時九十公里")
        XCTAssertEqual(tw("攝影棚26°C"), "攝影棚攝氏二十六度")
        XCTAssertEqual(tw("驗證碼：00123".precomposedStringWithCompatibilityMapping), "驗證碼:零零一二三")
        XCTAssertEqual(tw("請撥0912-345-678"), "請撥零九一二三四五六七八")
        XCTAssertEqual(tw("For a 3/4 inch adapter"), "For a 3/4 inch adapter")
    }

    func testRoutePrefersExplicitTonesAndPinsOnlyHeardAudio() {
        var c = SpeechContext()
        let route = TaiwanVoiceRoute()
        XCTAssertNil(route.provider)
        XCTAssertTrue(TaiwanVoiceRoute.requiresReading("銀行行長"))
        func choose(_ precise: Bool) -> SpeechChunk.Provider {
            TaiwanVoiceRoute.select(mode: .adaptive, allowsZonos: true, primeAvailable: true,
                                     context: c, precise: precise, expressive: true)
        }
        XCTAssertEqual(choose(true), .primeTTS)
        XCTAssertEqual(choose(false), .zonos)
        c.containsOtherLanguages = true
        XCTAssertEqual(choose(true), .kokoro)
        route.heard(.kokoro)
        route.heard(.zonos)
        XCTAssertEqual(route.provider, .kokoro)
    }

    func testCompanionEmojiGraphemesAreSilentButTextAndArithmeticSurvive() {
        XCTAssertEqual(SpeechFrontend.withoutEmoji("👨‍👩‍👦🥹🇹🇼1️⃣❤️🧑🏽‍🚀"), "")
        XCTAssertEqual(SpeechFrontend.withoutEmoji("很高興見到你！🎉"), "很高興見到你！")
        XCTAssertEqual(SpeechFrontend.withoutEmoji("Hi👋🏻Kyle"), "Hi Kyle")
        XCTAssertEqual(SpeechFrontend.withoutEmoji("C# 2 * 3 = 6"), "C# 2 * 3 = 6")
    }

    func testControlBlocksAndDirectionsDoNotEraseMath() {
        let source = "<think>hidden <analysis>nested</analysis></think><|im_start|>assistant\n" +
            "[emotion:happy] *smiles* **Hello**! [whisper]quiet[/whisper] 2 * 3 < 8 && x > 1"
        XCTAssertEqual(SpeechFrontend.sanitize(source), "Hello! quiet 2 * 3 < 8 && x > 1")
        XCTAssertEqual(SpeechFrontend.sanitize("**Keep** x*y*z, (x + 2), array[2] and a<b."), "Keep x*y*z, (x + 2), array[2] and a<b.")
        XCTAssertEqual(SpeechFrontend.sanitize("Visible. <tool_call>pending payload"), "Visible.")
        XCTAssertEqual(SpeechFrontend.sanitize("（輕輕點頭）<emphasis level=\"strong\">你好！</emphasis>"), "你好！")
        XCTAssertTrue(SpeechFrontend().prepare("*smiles* [whisper]", language: "en", defaults: defaults).isEmpty)
    }

    func testSegmentLanguagesAndTerminalMarks() {
        let input = "臺灣，Hello! 東京で音楽を聴く。한국어 세상!"
        let parts = SpeechFrontend.segments(input, language: "zh-TW", defaults: defaults)
        XCTAssertEqual(parts.map(\.language), ["zh-TW","en-US","ja-JP","ko-KR"])
        XCTAssertEqual(parts.map(\.text), ["臺灣,", "Hello!", "東京で音楽を聴く。", "한국어 세상!"])
        XCTAssertEqual(SpeechFrontend.normalizedText("Wait… really?!", language: "en", defaults: defaults), "Wait… really?!")
    }

    func testNumbersAndCodeWithoutPhoneTokens() {
        func spoken(_ text: String, _ lang: String) -> String {
            SpeechFrontend.normalizedText(text, language: lang, defaults: defaults)
        }
        XCTAssertEqual(spoken("NT$1,234.50，15%，½", "zh-TW"), "新臺幣一千二百三十四點五零元,百分之十五,二分之一")
        XCTAssertEqual(spoken("x_id == 2² + 09", "en-US"), "x underscore id equals two to the power of two plus zero nine")
        XCTAssertEqual(spoken("１２:３０", "ja-JP"), "十二時三十分")
        XCTAssertEqual(spoken("2026-12-16 15%", "ko-KR"), "이천이십육년 십이월 십육일 십오퍼센트")
        XCTAssertTrue(spoken("Flarquilox 🛰", "en").contains("Flarquilox"))
    }

    func testSpellingCorrectionsPersistAndRespectBoundaries() throws {
        XCTAssertTrue(SpeechFrontend.setSpokenForm("ひなた", for: "日向", language: "ja-JP", defaults: defaults))
        XCTAssertTrue(SpeechFrontend.setSpokenForm("ひゅうがし", for: "日向市", language: "ja", defaults: defaults))
        XCTAssertFalse(SpeechFrontend.setSpokenForm("<think>secret</think>", for: "x", language: "en", defaults: defaults))
        XCTAssertTrue(SpeechFrontend.setSpokenForm("jay", for: "Bee", language: "en", defaults: defaults))
        let restored = try XCTUnwrap(UserDefaults(suiteName: domain))
        XCTAssertEqual(SpeechFrontend.normalizedText("日向市、日向", language: "ja", defaults: restored), "ひゅうがし、ひなた")
        XCTAssertEqual(SpeechFrontend.normalizedText("Bee Beef", language: "en", defaults: restored), "jay Beef")
        XCTAssertTrue(SpeechFrontend.setSpokenForm(nil, for: "Bee", language: "en", defaults: restored))
        XCTAssertEqual(SpeechFrontend.normalizedText("Bee", language: "en", defaults: defaults), "Bee")
    }

    func testKokoroFallbackPreservesReadingAndProvenance() {
        XCTAssertEqual(SpeechFrontend.hangulPhones("한국어"), "hankuɡʌ")
        XCTAssertEqual(SpeechFrontend.hangulPhones("국물"), "kuŋmul")
        let runs = SpeechFrontend().prepare("[whisper]コーヒー[/whisper] 한국어", language: "ja", defaults: defaults)
        XCTAssertTrue(runs.allSatisfy { $0.approximate && $0.language == "en-US" })
        let sounds = runs.map(\.phones).joined()
        XCTAssertTrue(sounds.contains("koːhiː"))
        XCTAssertTrue(sounds.contains("hankuɡʌ"))
    }
}

extension SpeechNormalizationTests {
    func testProgressiveHiddenBlocksAndActionsNeverLeak() {
        let message = "Hi! <think>Never read me! <analysis>Private.</analysis> Hidden?</think>" +
            " [action: Turn. Smile!] *smiles. Looks away!* 你好！ <tool_call>private payload."
        var segments = SpokenSegments()
        var snapshot = "", spoken = [String]()
        for c in message {
            snapshot.append(c)
            spoken += segments.take(snapshot, final: false)
        }
        spoken += segments.take(snapshot, final: true)
        XCTAssertEqual(spoken, ["Hi!", "你好！"])
        XCTAssertEqual(segments.consumed, message)
        XCTAssertTrue(segments.take(message, final: true).isEmpty)
        XCTAssertEqual(SpeechFrontend.sanitize("Hello [action: nods."), "Hello")
        XCTAssertEqual(SpeechFrontend.sanitize("這是我最**喜歡**的一句話。"), "這是我最喜歡的一句話。")
    }

    func testEmphasisSurvivesUntilProsodyExtraction() {
        var segmenter = SpokenSegments()
        let first = "[playful] **Great!** <emphasis>真的"
        XCTAssertTrue(segmenter.take(first, final: false).isEmpty)
        let phrases = segmenter.take(first + "！</emphasis>", final: true)
        XCTAssertEqual(phrases, ["**Great!** <emphasis>真的！</emphasis>"])
        XCTAssertEqual(phrases.map(SpeechFrontend.sanitize), ["Great! 真的！"])
    }

    func testHonorificsInitialsAndMathInIncrementalSpeech() {
        var segments = SpokenSegments()
        let first = "Dr. J. Lee works in the U.S. office. "
        XCTAssertEqual(segments.take(first, final: false), [first.trimmingCharacters(in: .whitespaces)])
        let second = "For x < 3, 2 * 4 > 7."
        XCTAssertEqual(segments.take(first + second, final: true), [second])
    }
}
