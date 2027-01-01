import Foundation
import XCTest
@testable import Veloxity

final class MandarinFrontendTests: XCTestCase {
    private let offline = MandarinSpeechFrontend(lexiconURL: nil, predict: { _, _ in [:] })

    private func sounds(_ text: String, using front: MandarinSpeechFrontend? = nil,
                        overrides: [String: String] = [:]) -> String {
        (front ?? offline).readings(text, overrides: overrides).map { $0.pinyin ?? "_" }.joined(separator: " ")
    }

    func testRealG2PWContextAndBatchAlignment() throws {
        let folder = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("Mandarin"))
        guard ModelFiles.shared.url("Mandarin/g2pw_int8.onnx", request: false) != nil else {
            throw XCTSkip("Requires g2pW INT8")
        }
        let model = MandarinG2PW(folder: folder)
        defer { model.unload() }
        let sentence = "銀行行長去旅行，聽音樂很快樂。"
        let offsets = sentence.indices.enumerated().compactMap { i, offset in
            "行樂".contains(sentence[offset]) ? i : nil
        }
        let result = model.predict(sentence, positions: offsets)
        let actual = offsets.map { result[$0] ?? "_" }
        print("G2PW_REAL", actual)
        // The raw classifier sometimes generalizes 行 in 行長 to xing2.
        // Check batch order against individual inference, then enforce the
        // correct five contextual readings on the actual synthesis path.
        XCTAssertEqual(actual, offsets.map { model.predict(sentence, positions: [$0])[$0] ?? "_" })
        XCTAssertFalse(actual.contains("_"))
        XCTAssertEqual([actual[0], actual[2], actual[3], actual[4]], ["ㄏㄤ2", "ㄒㄧㄥ2", "ㄩㄝ4", "ㄌㄜ4"])
        let front = MandarinSpeechFrontend(lexiconURL: folder.appendingPathComponent("mcbopomofo.tsv"),
                                          monophonesURL: folder.appendingPathComponent("MONOPHONIC_CHARS.txt"),
                                          predict: { model.predict($0, positions: $1) })
        let normalized = front.readings(sentence)
        XCTAssertEqual(offsets.map { normalized[$0].pinyin }, ["hang2", "hang2", "xing2", "yue4", "le4"])
        XCTAssertEqual(front.readings("還完債再說").first?.pinyin, "huan2")
        XCTAssertEqual(front.readings("我還完全沒有頭緒")[1].pinyin, "hai2")
        XCTAssertTrue(model.predict("test", positions: [-1,0,5]).isEmpty)
    }

    func testTaiwanNotationAndContractions() {
        let input = "ㄓ ㄘˇ ㄧㄡˇ ㄨㄟˊ ㄏㄨㄟˋ ㄐㄩㄝˊ ㄒㄩㄣˊ ㄧㄥ ㄩㄥˇ ㄋㄩˇ ㄌㄩㄝˋ ㄉㄨㄣ4 ㄑㄧㄡ ㄦˊ ˙ㄉㄜ ㄇㄚ˙"
        XCTAssertEqual(MandarinSpeechFrontend.pinyin(input)?.joined(separator: " "),
                       "zhi1 ci3 you3 wei2 hui4 jue2 xun2 ying1 yong3 nv3 lve4 dun4 qiu1 er2 de5 ma5")
        XCTAssertEqual(MandarinSpeechFrontend.pinyin("yín-háng nǚ lüè nü3 lv4"), ["yin2","hang2","nv3","lve4","nv3","lv4"])
        XCTAssertEqual(MandarinSpeechFrontend.pinyin("yínháng tai2wan1"), ["yin2","hang2","tai2","wan1"])
        XCTAssertEqual(MandarinSpeechFrontend.pinyin("ㄋㄧˇㄏㄠˇ"), ["ni3", "hao3"])
        let numbered = ["zhi1","xi4","ni3","lv4","shi2","jun1","tian1","ye4","yin2","dun4","weng1","ma5","yai2"]
        XCTAssertEqual(numbered.compactMap(MandarinSpeechFrontend.zhuyin),
                       ["ㄓ1","ㄒㄧ4","ㄋㄧ3","ㄌㄩ4","ㄕ2","ㄐㄩㄣ1","ㄊㄧㄢ1","ㄧㄝ4","ㄧㄣ2","ㄉㄨㄣ4","ㄨㄥ1","ㄇㄚ5","ㄧㄞ2"])
        for bad in ["", "nope", "nǐ3", "taiwan", "ㄍㄌ", "ㄅ", "ㄇㄚˋˊ", "ㄐㄧㄠ9", "ni8", "??"] {
            XCTAssertNil(MandarinSpeechFrontend.pinyin(bad), bad)
        }
    }

    func testPackagedTaiwanLexiconAndProsodicBoundaries() throws {
        let dictionary = try XCTUnwrap(Bundle.main.url(forResource: "mcbopomofo", withExtension: "tsv", subdirectory: "Mandarin"))
        let monophones = try XCTUnwrap(Bundle.main.url(forResource: "MONOPHONIC_CHARS", withExtension: "txt", subdirectory: "Mandarin"))
        let front = MandarinSpeechFrontend(lexiconURL: dictionary, monophonesURL: monophones) { _, _ in [:] }
        let dictionaryWord = front.readings("品質")
        XCTAssertEqual(dictionaryWord.map(\.pinyin), ["pin3", "zhi2"])
        XCTAssertTrue(dictionaryWord.allSatisfy { $0.source == .lexicon && $0.wordRange == 0..<2 })
        XCTAssertEqual(sounds("垃圾車", using: front), "le4 se4 che1")
        XCTAssertEqual(sounds("一個人", using: front), "yi2 ge4 ren2")
        XCTAssertEqual(sounds("星期一我去", using: front), "xing1 qi2 yi1 wo3 qu4")
        XCTAssertEqual(sounds("小老虎你好嗎", using: front), "xiao3 lao2 hu3 ni2 hao3 ma5")
        XCTAssertEqual(sounds("我還沒還書", using: front), "wo3 hai2 mei2 huan2 shu1")
        XCTAssertEqual(sounds("一行字一行人", using: front), "yi4 hang2 zi4 yi4 xing2 ren2")
        XCTAssertEqual(sounds("銀行行長", using: front, overrides: ["銀行":"ㄧㄣˊ ㄒㄧㄥˊ"]), "yin2 xing2 hang2 zhang3")
    }

    func testBundledG2PWLabelsRoundTripThroughBothNotations() throws {
        var labels = Set<String>()
        for name in ["MONOPHONIC_CHARS", "POLYPHONIC_CHARS"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: "txt", subdirectory: "Mandarin"))
            for line in try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline) {
                let fields = line.split(separator: "\t")
                if fields.count == 2 { labels.insert(String(fields[1])) }
            }
        }
        XCTAssertFalse(labels.isEmpty)
        for label in labels {
            let syllables = try XCTUnwrap(MandarinSpeechFrontend.pinyin(label), label)
            XCTAssertEqual(syllables.count, 1, label)
            XCTAssertEqual(MandarinSpeechFrontend.zhuyin(syllables[0]), label)
        }
    }

    func testTaiwanPolyphonesWithoutDownloadedWeights() {
        XCTAssertEqual(sounds("銀行行長說音樂快樂垃圾重慶重量"),
                       "yin2 hang2 hang2 zhang3 shuo1 yin1 yue4 kuai4 le4 le4 se4 chong2 qing4 zhong4 liang4")
        XCTAssertEqual(sounds("你們還完錢"), "ni3 men5 huan2 wan2 qian2")
        XCTAssertEqual(sounds("我們", overrides: ["我們":"wo3 men2"]), "wo3 men2")
        XCTAssertEqual(sounds("我還沒還書"), "wo3 hai2 mei2 huan2 shu1")
        XCTAssertEqual(sounds("我得去取得許可"), "wo2 dei3 qu4 qu3 de2 xu2 ke3")
        XCTAssertEqual(sounds("看著他睡著了"), "kan4 zhe5 ta1 shui4 zhao2 le5")
        XCTAssertEqual(sounds("他跑得快嗎"), "ta1 pao3 de5 kuai4 ma5")
        XCTAssertEqual(sounds("第一行銀行行李"), "di4 yi1 hang2 yin2 hang2 xing2 li3")
    }

    func testProsodicDomainsParticlesAndToneSandhi() {
        XCTAssertEqual(sounds("你好嗎"), "ni2 hao3 ma5")
        XCTAssertEqual(sounds("小老虎"), "xiao3 lao2 hu3")
        XCTAssertEqual(sounds("展覽館"), "zhan2 lan2 guan3")
        XCTAssertEqual(sounds("你好，請坐"), "ni2 hao3 _ qing3 zuo4")
        XCTAssertEqual(sounds("不對不行"), "bu2 dui4 bu4 xing2")
        XCTAssertEqual(sounds("第一個一天一樣"), "di4 yi1 ge4 yi4 tian1 yi2 yang4")
        XCTAssertEqual(sounds("看一看好不好"), "kan4 yi5 kan4 hao3 bu5 hao3")
        XCTAssertEqual(sounds("一二三一月"), "yi1 er4 san1 yi1 yue4")
        XCTAssertEqual(sounds("了解地圖"), "liao2 jie3 di4 tu2")
    }

    func testUserCorrectionsOverrideWordAndModelIncludingTone() {
        let model = MandarinSpeechFrontend(lexiconURL: nil) { _, indices in
            Dictionary(uniqueKeysWithValues: indices.map { ($0, "ㄒㄧㄥ2") })
        }
        let custom = ["行":"hang2", "行長":"ㄒㄧㄥˊ ㄔㄤˊ", "你好":"ni3 hao3"]
        XCTAssertEqual(sounds("行長行你好", using: model, overrides: custom), "xing2 chang2 hang2 ni3 hao3")
        XCTAssertEqual(sounds("行", using: model), "xing2")
        XCTAssertEqual(sounds("銀行", using: model), "yin2 hang2")
        XCTAssertEqual(sounds("你", overrides: ["你":"junk"]), "ni3")
    }

    func testMappedLexiconScoresAlignmentAndUnknownCharacters() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let fixture = [
            "乙丙\tㄧˇ ㄅㄧㄥˇ\t-8", "甲\tㄐㄧㄚˋ\t-3", "甲乙\tㄐㄧㄚˇ ㄧˋ\t-2",
            "甲乙\tㄐㄧㄚˊ ㄧ\t-8", "甲乙丙\tㄐㄧㄚˊ ㄧ ㄅㄧㄥ\t-9", "丙\tㄅㄧㄥˊ\t-3",
            "龜\tㄐㄩㄣ\t-7"
        ].sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.joined(separator: "\n")
        try Data(fixture.utf8).write(to: url)
        let front = MandarinSpeechFrontend(lexiconURL: url) { _, _ in [:] }
        let result = front.readings("甲乙丙龜")
        XCTAssertEqual(result.map(\.pinyin), ["jia3","yi4","bing2","jun1"])
        XCTAssertEqual(result.map(\.wordRange), [0..<2, 0..<2, 2..<3, 3..<4])
        let unknown = front.readings("甲𰻞，乙")
        XCTAssertEqual(unknown.map(\.text).joined(), "甲𰻞，乙")
        XCTAssertNil(unknown[2].pinyin)
    }

    func testModelOnlyResolvesUncertainPositionsAndIgnoresInvalidLabels() {
        let model = MandarinSpeechFrontend(lexiconURL: nil) { text, positions in
            guard text == "銀行行", positions == [2] else { return [:] }
            return [0:"ㄩˊ", 2:"ㄏㄤ2", 3:"ㄅㄛ3"]
        }
        let result = model.readings("銀行行")
        XCTAssertEqual(result.map(\.pinyin), ["yin2", "hang2", "hang2"])
        XCTAssertEqual(result.last?.source, .model)
        let bad = MandarinSpeechFrontend(lexiconURL: nil) { _, _ in [0:"garbage"] }
        XCTAssertEqual(sounds("你", using: bad), "ni3")
    }
}
