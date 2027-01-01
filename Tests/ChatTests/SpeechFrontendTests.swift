import Foundation
import XCTest
@testable import Veloxity

final class SpeechFrontendTests: XCTestCase {
    private let frontend = SpeechFrontend()
    private let domain = "SpeechFrontendTests." + UUID().uuidString
    private lazy var defaults = UserDefaults(suiteName: domain)!

    override func tearDown() {
        defaults.removePersistentDomain(forName: domain)
        super.tearDown()
    }

    private func runs(_ source: String, _ language: String = "en-US", limit: Int = 480) -> [SpeechFrontend.Run] {
        frontend.prepare(source, language: language, maxPhones: limit, defaults: defaults)
    }

    func testTaiwanCompoundReadingsAndConnectedTones() {
        let sounds = runs("你好，銀行行長說音樂快樂垃圾重慶重量", "zh-TW").map(\.phones).joined()
        XCTAssertTrue(sounds.hasPrefix("ㄋㄧ2ㄏㄠ3"))
        XCTAssertTrue(sounds.contains("阴2ㄏㄤ2ㄏㄤ2ㄓㄤ3"))
        XCTAssertTrue(sounds.contains("阴1月4ㄎ外4ㄌㄜ4"))
        XCTAssertTrue(sounds.contains("ㄌㄜ4ㄙㄜ4"))
        XCTAssertTrue(sounds.contains("ㄔ中2ㄑ应4ㄓ中4ㄌ阳4"))
        XCTAssertEqual(runs("不對", "zh-TW").first?.phones, "ㄅㄨ2ㄉ为4")
    }

    func testScriptSwitchesKeepBothLexiconsAndPunctuation() {
        let result = runs("臺灣，Hello API 世界！", "zh-TW")
        XCTAssertEqual(result.map(\.language), ["zh-TW", "en-US", "zh-TW"])
        XCTAssertEqual(result.map(\.text), ["臺灣,", "Hello API", "世界!"])
        XCTAssertEqual(result.dropFirst().first?.phones, "həlˈO A pi I")
        XCTAssertEqual(runs("NASA").first?.phones, "nˈæsə")
        XCTAssertEqual(runs("U.S.A.").first?.phones, "ju ɛs A")
    }

    func testTaiwanAcousticsPreserveWordBoundariesAndEnglishStress() throws {
        let text = "銀行行長，Hello API 世界！"
        let mixed = frontend.prepare(text, language: "zh-Hant-TW", defaults: defaults, taiwanVoice: true)
        XCTAssertEqual(mixed.map(\.language), ["zh-TW"])
        let run = try XCTUnwrap(mixed.first)
        XCTAssertEqual(run.text, "銀行行長, Hello API 世界!")
        XCTAssertTrue(run.phones.hasPrefix("阴2ㄏㄤ2/ㄏㄤ2ㄓㄤ3, həlˈO A pi I "))
        XCTAssertEqual(run.ids.count, run.phones.unicodeScalars.count + 2)
        XCTAssertEqual(run.ids[6], 7)  // Mandarin word boundary
        XCTAssertTrue(run.ids.contains(156))  // English primary stress
        XCTAssertEqual(frontend.prepare("Hello API", language: "zh-TW", defaults: defaults,
                                        taiwanVoice: true).first?.language, "en-US")
        XCTAssertEqual(frontend.prepare(text, language: "en-US", defaults: defaults,
                                        taiwanVoice: true).first?.ids, run.ids)
        for language in ["zh-CN", "zh-Hans", "zh-HK", "ja-JP", "ko-KR"] {
            let other = frontend.prepare(text, language: language, defaults: defaults, taiwanVoice: true)
            XCTAssertEqual(other.map(\.ids), runs(text, language).map(\.ids), language)
        }
    }

    func testTaiwanCorrectionsAreLocalAndPreserveAcousticFallback() throws {
        let languages = ["ja-JP", "ko-KR", "zh-CN", "zh-Hans", "zh-HK", "en-US"]
        let baseline = languages.map { runs("行", $0).map(\.ids) }
        XCTAssertTrue(SpeechFrontend.setPronunciation("ㄇㄚˇ", for: "行", language: "zh-TW", defaults: defaults))
        XCTAssertEqual(runs("行", "cmn-Hant-TW").first?.phones, "ㄇㄚ3")
        XCTAssertEqual(languages.map { runs("行", $0).map(\.ids) }, baseline)
        XCTAssertFalse(SpeechFrontend.setPronunciation("ma3", for: "行人", language: "zh", defaults: defaults))
        XCTAssertTrue(SpeechFrontend.setPronunciation("ㄝˋ", for: "誒", language: "zh", defaults: defaults))
        XCTAssertEqual(runs("誒", "zh-Hant").first?.phones, "ㄝ4")
        XCTAssertTrue(SpeechFrontend.setPronunciation("ㄧㄞˊ", for: "崖", language: "zh", defaults: defaults))
        let fallback = try XCTUnwrap(runs("崖", "zh_TW").first)
        XCTAssertEqual(fallback.phones, "压2")
        XCTAssertTrue(fallback.approximate)
    }

    func testMixedEnglishOverrideUsesTheMandarinBankOnlyForBilingualSpeech() throws {
        XCTAssertTrue(SpeechFrontend.setPronunciation("/bɚ/", for: "Bee", language: "en-US", defaults: defaults))
        let plain = frontend.prepare("Bee Beef", language: "en-US", defaults: defaults, taiwanVoice: true)
        XCTAssertEqual(plain.map(\.language), ["en-US"])
        XCTAssertEqual(plain.first?.phones, "bɚ bˈif")
        let mixed = frontend.prepare("你好 Bee Beef", language: "zh-TW", defaults: defaults, taiwanVoice: true)
        XCTAssertEqual(mixed.map(\.language), ["zh-TW"])
        XCTAssertEqual(mixed.first?.phones, "ㄋㄧ2ㄏㄠ3 bəɹ bˈif")
    }

    func testTaiwanAcousticLimitsDoNotSplitSyllablesOrEmitDanglingSeparators() {
        let text = String(repeating: "銀行行長 Hello 音樂", count: 5)
        let small = frontend.prepare(text, language: "zh-TW", maxPhones: 11, defaults: defaults, taiwanVoice: true)
        XCTAssertGreaterThan(small.count, 5)
        for run in small {
            XCTAssertEqual(run.language, "zh-TW")
            XCTAssertLessThanOrEqual(run.ids.count, 13)
            XCTAssertEqual(run.ids.first, 0)
            XCTAssertEqual(run.ids.last, 0)
            XCTAssertFalse(run.phones.hasPrefix("/") || run.phones.hasSuffix("/"))
            XCTAssertFalse(run.phones.first?.isNumber == true)
        }
        XCTAssertEqual(small.map(\.text).joined().filter { !$0.isWhitespace }, text.filter { !$0.isWhitespace })
    }

    func testEnglishPartsOfSpeechChangeStress() throws {
        let phones = try XCTUnwrap(runs("Please record this record.").first?.phones)
        XCTAssertTrue(phones.contains("ɹəkˈɔɹd"))
        XCTAssertTrue(phones.contains("ɹˈɛkəɹd"))
    }

    func testEnglishModalsPronounsAndDeterminersSelectInflection() throws {
        let phones = try XCTUnwrap(runs("We will present a present. I object to that object.").first?.phones)
        XCTAssertTrue(phones.contains("pɹizˈɛnt"))
        XCTAssertTrue(phones.contains("pɹˈɛzᵊnt"))
        XCTAssertTrue(phones.contains("əbʤˈɛkt"))
        XCTAssertTrue(phones.contains("ˈɑbʤəkt"))
    }

    func testMandarinNormsPreserveFractionsDecimalsAndDate() {
        let result = runs("日期 ２０２６-06-01，14:05，NT$1,234.50，15%，½，3²", "zh-TW").map(\.text).joined()
        XCTAssertTrue(result.contains("二零二六年六月一日"))
        XCTAssertTrue(result.contains("十四點零五分"))
        XCTAssertTrue(result.contains("新臺幣一千二百三十四點五零元"))
        XCTAssertTrue(result.contains("百分之十五"))
        XCTAssertTrue(result.contains("二分之一"))
        XCTAssertTrue(result.contains("三的二次方"))
    }

    func testEnglishCodeAndNumbers() {
        let text = runs("On 2026-06-01 12:30 $1,234.50 x_id == 2² + 09 ≥ 1.2.3").map(\.text).joined(separator: " ")
        XCTAssertTrue(text.contains("June first two thousand twenty six twelve thirty"))
        XCTAssertTrue(text.contains("one thousand two hundred thirty four point five zero dollars"))
        XCTAssertTrue(text.contains("x underscore id equals two to the power of two plus zero nine"))
        XCTAssertTrue(text.contains("greater than or equal to one dot two dot three"))
    }

    func testPersistentCorrectionsValidateAndRespectWordBoundaries() throws {
        XCTAssertTrue(SpeechFrontend.setPronunciation("/dʒeɪ/", for: "Bee", language: "en", defaults: defaults))
        XCTAssertFalse(SpeechFrontend.setPronunciation("🚫", for: "Bee", language: "en", defaults: defaults))
        let reloaded = try XCTUnwrap(UserDefaults(suiteName: domain))
        let spoken = SpeechFrontend().prepare("Bee Beef", language: "en-US", defaults: reloaded)
        XCTAssertEqual(spoken.first?.phones, "ʤA bˈif")
        XCTAssertTrue(SpeechFrontend.setPronunciation("xing2", for: "行", language: "zh", defaults: defaults))
        XCTAssertTrue(SpeechFrontend.setPronunciation("yín háng", for: "銀行", language: "zh", defaults: defaults))
        XCTAssertEqual(runs("銀行行", "zh").first?.phones, "阴2ㄏㄤ2ㄒ应2")
        XCTAssertFalse(SpeechFrontend.setPronunciation("invalid!", for: "行", language: "zh", defaults: defaults))
        XCTAssertTrue(SpeechFrontend.setPronunciation(nil, for: "Bee", language: "en", defaults: defaults))
        XCTAssertTrue(SpeechFrontend.pronunciations(language: "en", defaults: defaults).isEmpty)
    }

    func testUnsupportedScriptsAndNamesHaveAudibleFallback() {
        for (locale, text) in [("ja-JP","東京で音楽を聴く"), ("ko-KR","한국어 세상"), ("ar","العربية"),
                               ("en","🤖"), ("en","Flarquilox"), ("en","XytheraGPT")] {
            let result = runs(text, locale)
            XCTAssertFalse(result.isEmpty, text)
            XCTAssertTrue(result.allSatisfy { $0.approximate && $0.language == "en-US" && !$0.phones.isEmpty }, text)
        }
    }

    func testBoundedRunsPreserveTokensAndBothPads() throws {
        let input = String(repeating: "歡迎使用 Hello 42，", count: 12) + String(repeating: "Z", count: 160)
        let small = runs(input, "zh-TW", limit: 32)
        XCTAssertGreaterThan(small.count, 24)
        for run in small {
            XCTAssertEqual(run.ids.first, 0)
            XCTAssertEqual(run.ids.last, 0)
            XCTAssertEqual(run.ids.count, run.phones.unicodeScalars.count + 2)
            XCTAssertLessThanOrEqual(run.ids.count, 34)
            XCTAssertTrue(run.ids.dropFirst().dropLast().allSatisfy { $0 > 0 })
        }
        let compact: ([SpeechFrontend.Run]) -> String = { $0.map(\.phones).joined().filter { $0.isLetter || $0.isNumber } }
        XCTAssertEqual(compact(small), compact(runs(input, "zh-TW")))
        XCTAssertTrue(runs("    ").isEmpty)
        XCTAssertTrue(SpeechFrontend(folder: nil).prepare("hello", language: "en").isEmpty)
    }
}
