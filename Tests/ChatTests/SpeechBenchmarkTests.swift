import AVFoundation
import CryptoKit
import NaturalLanguage
import os
import UIKit
import XCTest
@testable import Veloxity

// Keep the denominator across the whole corpus. Dropped utterances count as deletions.
private struct SpeechErrors: Encodable {
    var edits = 0
    var units = 0
    var rate: Double? { units > 0 ? Double(edits) / Double(units) : nil }

    mutating func add<T: Equatable>(_ reference: [T], _ result: [T]) {
        var row = Array(0...result.count)
        for (i, a) in reference.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, b) in result.enumerated() {
                let above = row[j + 1]
                row[j + 1] = min(row[j] + 1, above + 1, diagonal + (a == b ? 0 : 1))
                diagonal = above
            }
        }
        edits += row[result.count]
        units += reference.count
    }
}

private struct TranscriptScores: Encodable {
    private(set) var count = 0
    private(set) var words = SpeechErrors()
    private(set) var characters = SpeechErrors()
    private(set) var wer: Double?
    private(set) var cer: Double?

    // Keep scripts distinct. Whitespace segmentation is not a useful word metric for Han or kana.
    static func tokens(_ text: String) -> [Substring] {
        text.precomposedStringWithCanonicalMapping.lowercased().split { !$0.isLetter && !$0.isNumber }
    }

    /// Split scripts before asking the Traditional Chinese tokenizer for
    /// boundaries. A mixed identifier abutting Han must not swallow words.
    static func mandarinWords(_ tokens: [Substring]) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.traditionalChinese)
        var words: [String] = []
        for token in tokens {
            func han(_ c: Character) -> Bool { c.unicodeScalars.first?.properties.isIdeographic == true }
            var start = token.startIndex
            while start < token.endIndex {
                let isHan = han(token[start])
                var end = token.index(after: start)
                while end < token.endIndex, han(token[end]) == isHan { token.formIndex(after: &end) }
                let run = String(token[start..<end])
                start = end
                if !isHan {
                    words.append(run)
                    continue
                }
                tokenizer.string = run
                var cursor = run.startIndex
                for range in tokenizer.tokens(for: run.startIndex..<run.endIndex) {
                    // Retain unknown ideographs omitted by the OS dictionary.
                    words.append(contentsOf: run[cursor..<range.lowerBound].map(String.init))
                    words.append(String(run[range]))
                    cursor = range.upperBound
                }
                words.append(contentsOf: run[cursor...].map(String.init))
            }
        }
        return words
    }

    mutating func add(_ reference: String, _ result: String, language: String) {
        let a = Self.tokens(reference), b = Self.tokens(result)
        characters.add(Array(a.joined()), Array(b.joined()))
        if language.hasPrefix("zh") || language == "mixed" {
            words.add(Self.mandarinWords(a), Self.mandarinWords(b))
        } else if language.hasPrefix("en") || language.hasPrefix("ko") {
            words.add(a, b)
        }
        count += 1
        wer = words.rate
        cer = characters.rate
    }
}

private struct RecognitionScores: Encodable {
    struct Trial: Encodable {
        let pair: Int
        let first: Bool
        let language, model: String
        let samples: Int
        let seconds, rtf: Double
        let empty: Bool
    }
    var trials: [Trial] = []
    var overall = TranscriptScores()
    var languages: [String: TranscriptScores] = [:]
    var audioSeconds = 0.0
    var recognitionSeconds = 0.0
    var overallRTF: Double?
    var latency: TuningSummary?
    var rtf: TuningSummary?

    mutating func add(_ event: WhisperStream.Event, reference: String, language: String,
                      pair: Int, first: Bool, samples: Int, elapsed: Double) {
        let duration = Double(samples) / 16_000
        trials.append(.init(pair: pair, first: first, language: language, model: event.model,
                            samples: samples, seconds: elapsed, rtf: elapsed / duration, empty: event.text.isEmpty))
        overall.add(reference, event.text, language: language)
        languages[language, default: .init()].add(reference, event.text, language: language)
        audioSeconds += duration
        recognitionSeconds += elapsed
        overallRTF = recognitionSeconds / audioSeconds
    }
}

private struct AffectScores {
    struct Summary: Encodable {
        let labeled, classified, modelRuns: Int
        let support: [String: Int]
        let macroF1: Double
        let ece, brier: Double?
    }

    private var support = [String: Int]()
    private var predictions = [String: Int]()
    private var correct = [String: Int]()
    private var bins = Array(repeating: (n: 0, hits: 0, confidence: 0.0), count: 10)
    private var squaredError = 0.0
    private var modelRuns = 0

    // Unknown is a false negative. Score confidence and the multiclass distribution on
    // non-abstentions only, with their coverage reported alongside the metrics.
    mutating func add(label: SpeechEmotion, prediction: SpeechEmotion,
                      distribution: [SpeechEmotion: Double], usedModel: Bool) {
        support[label.rawValue, default: 0] += 1
        if usedModel { modelRuns += 1 }
        guard prediction != .unknown else { return }
        predictions[prediction.rawValue, default: 0] += 1
        let hit = prediction == label ? 1 : 0
        correct[label.rawValue, default: 0] += hit
        // Use the probability of the chosen class, not the acoustic reliability weight.
        let confidence = distribution[prediction, default: 0]
        let bin = min(9, Int(confidence * 10))
        bins[bin].n += 1
        bins[bin].hits += hit
        bins[bin].confidence += confidence
        for emotion in SpeechEmotion.allCases {
            let delta = distribution[emotion, default: 0] - (label == emotion ? 1 : 0)
            squaredError += delta * delta
        }
    }

    var summary: Summary? {
        guard !support.isEmpty else { return nil }
        let classified = predictions.values.reduce(0, +)
        let sum = support.reduce(0.0) { value, entry in
            let tp = correct[entry.key, default: 0]
            return value + 2 * Double(tp) / Double(entry.value + predictions[entry.key, default: 0])
        }
        let calibration = bins.reduce(0.0) { $0 + abs(Double($1.hits) - $1.confidence) }
        return Summary(labeled: support.values.reduce(0, +), classified: classified,
                       modelRuns: modelRuns, support: support, macroF1: sum / Double(support.count),
                       ece: classified > 0 ? calibration / Double(classified) : nil,
                       brier: classified > 0 ? squaredError / Double(classified) : nil)
    }
}

private struct SpeechTurn: Encodable {
    let language: String
    let model: String
    let audioSeconds: Double
    let approximate: Bool?
    let firstPCMSeconds, synthesisRTF: Double?
    let recognitionRTF: Double
}

private struct SpeechReport: Encodable {
    struct Battery: Encodable {
        let state: Int
        let level: Float?

        @MainActor init() {
            state = UIDevice.current.batteryState.rawValue
            let reading = UIDevice.current.batteryLevel
            level = reading < 0 ? nil : reading
        }
    }

    let source: String
    let system = ProcessInfo.processInfo.operatingSystemVersionString
    let deviceRAMBytes = ProcessInfo.processInfo.physicalMemory
    var turns: [SpeechTurn] = []
    var languages: [String: TranscriptScores] = [:]
    var recognizers: [String: RecognitionScores] = [:]
    var affect: AffectScores.Summary?
    var onset, synthesisRTF, recognitionRTF: TuningSummary?
    var seconds = 0.0
    var batteryStart, batteryEnd: Battery?
    var startingBytes: UInt64 = 0, endingBytes: UInt64 = 0, sampledPeakBytes: UInt64 = 0
    var worstThermalState = 0
    var lowPowerModeObserved = false
    var chunks = 0
    var alignedChunks = 0
    var approximateChunks = 0
    var interrupted = 0
    var attempts = 0
    var interruptionSuccessRate: Double?
    var playbackStartSeconds: [Double] = []
    var stopSeconds: [Double] = []

    mutating func sample() {
        let snapshot = MemoryGovernor.shared.snapshot()
        endingBytes = snapshot.physicalFootprintBytes
        sampledPeakBytes = max(sampledPeakBytes, endingBytes)
        worstThermalState = max(worstThermalState, snapshot.thermalState.rawValue)
        lowPowerModeObserved = lowPowerModeObserved || snapshot.lowPowerMode
    }
}

private struct SpeechFixture: Decodable {
    let file, language, text: String
    let emotion: String?

    func load(from directory: URL) throws -> [Float] {
        // Neither filenames nor transcription strings belong in test attachments or failures.
        let url = directory.appendingPathComponent(file).resolvingSymlinksInPath()
        guard !file.contains("/"), url.pathExtension.lowercased() == "wav",
              url.deletingLastPathComponent().path == directory.resolvingSymlinksInPath().path,
              ["en-US", "zh-TW", "zh-Hant", "zh-Hant-TW", "mixed", "ja-JP", "ko-KR"].contains(language),
              !TranscriptScores.tokens(text).isEmpty, text.count <= 4096,
              let reader = try? AVAudioFile(forReading: url),
              reader.processingFormat.channelCount == 1, reader.processingFormat.sampleRate == 16_000,
              (1...960_000).contains(reader.length),
              let pcm = AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: AVAudioFrameCount(reader.length)),
              (try? reader.read(into: pcm)) != nil, pcm.frameLength == reader.length,
              let data = pcm.floatChannelData?[0] else { throw SpeechTestFailure.invalidFixture }
        let samples = Array(UnsafeBufferPointer(start: data, count: Int(pcm.frameLength)))
        guard samples.allSatisfy(\.isFinite) else { throw SpeechTestFailure.invalidFixture }
        return samples
    }
}

private enum SpeechTestFailure: Error {
    case invalidFixture, missingAudio, invalidDistribution, recognitionTimeout, recognitionFailed
}

/// No downloads, microphone access, transcripts, or audio attachments. Benchmark-only
/// runs need a physical device. SPEECH_BENCHMARK=1 includes brief audible playback.
@MainActor final class SpeechBenchmarkTests: XCTestCase {
    private let environment = ProcessInfo.processInfo.environment
    private var report = SpeechReport(source: "synthetic")
    private let dna = VoiceDNA(identity: "Dot", personality: .init(neuralVoice: 0), genome: nil)
    private let english = "The sun is shining and the sky is blue."

    func testScoringPreservesScriptsAndCountsMissingSpeech() throws {
        var transcript = TranscriptScores()
        transcript.add("One, two three!", "one TWO", language: "en-US")
        transcript.add("four", "", language: "en-US")
        XCTAssertEqual(transcript.wer, 0.5)
        var chinese = TranscriptScores()
        chinese.add("這是臺灣。", "這是台灣！", language: "zh-Hant")
        XCTAssertEqual(chinese.cer, 0.25)
        XCTAssertGreaterThan(chinese.words.units, 1)
        XCTAssertGreaterThan(try XCTUnwrap(chinese.wer), 0)
        let mixed = TranscriptScores.mandarinWords(TranscriptScores.tokens("早上搭捷運去臺北，meeting改到下午three。"))
        XCTAssertEqual(mixed.joined(), "早上搭捷運去臺北meeting改到下午three")
        XCTAssertTrue(mixed.contains("meeting") && mixed.contains("three"))
        var dropped = TranscriptScores()
        dropped.add("明天早上搭捷運。", "", language: "zh-TW")
        XCTAssertEqual(dropped.wer, 1)
        XCTAssertEqual(dropped.cer, 1)
        var scores = AffectScores()
        XCTAssertNil(scores.summary)
        scores.add(label: .happy, prediction: .happy,
                   distribution: [.happy: 0.8, .sad: 0.2], usedModel: false)
        scores.add(label: .sad, prediction: .happy,
                   distribution: [.happy: 0.8, .sad: 0.2], usedModel: false)
        scores.add(label: .sad, prediction: .unknown, distribution: [:], usedModel: false)
        let summary = try XCTUnwrap(scores.summary)
        XCTAssertEqual(summary.macroF1, 1.0 / 3, accuracy: 1e-8)
        XCTAssertEqual(summary.classified, 2)
        XCTAssertEqual(summary.labeled, 3)
        XCTAssertEqual(try XCTUnwrap(summary.ece), 0.3, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(summary.brier), 0.68, accuracy: 1e-8)
    }

    func testMultilingualFrontendContract() throws {
        // Cover every advertised language on the text front end, including
        // languages whose only native acoustic backend is Zonos.
        let samples = [
            "en":"I read the first record on June 8.", "ja":"東京で音楽を聴く。次は１２:３０です。",
            "ko":"한국어 세상! 2026-12-16 15%", "fr":"Bonjour, où vas-tu ?", "de":"Grüße aus Köln!",
            "es":"¿Qué hora es?", "it":"Oggi è giovedì.", "pt":"Amanhã vamos à praia.",
            "ar":"كيف حالك اليوم؟", "bn":"আজ কেমন আছো", "bg":"Добро утро", "cs":"Dobrý den",
            "da":"Hvor er du?", "nl":"Goedemorgen", "fi":"Hyvää huomenta", "ka":"დილა მშვიდობისა",
            "el":"Καλημέρα", "gu":"કેમ છો", "he":"בוקר טוב", "hi":"नमस्ते दुनिया",
            "hu":"Jó reggelt", "id":"Selamat pagi", "kn":"ಶುಭೋದಯ", "ms":"Selamat pagi",
            "ml":"സുപ്രഭാതം", "mr":"शुभ सकाळ", "no":"God morgen", "or":"ସୁପ୍ରଭାତ",
            "pl":"Dzień dobry", "pa":"ਸਤ ਸ੍ਰੀ ਅਕਾਲ", "ro":"Bună dimineața", "ru":"Доброе утро",
            "sk":"Dobré ráno", "sv":"God morgon", "tl":"Magandang umaga", "ta":"காலை வணக்கம்",
            "te":"శుభోదయం", "th":"สวัสดีตอนเช้า", "tr":"Günaydın", "uk":"Доброго ранку",
            "ur":"صبح بخیر", "vi":"Chào buổi sáng"
        ]
        let frontend = SpeechFrontend()
        let name = "MultilingualContract-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        // SHA-256 of normalized spans and, for Kokoro, phonemes and token IDs
        // captured before integrating the Mandarin pipeline on iOS Simulator.
        let baseline = [
            "ar": "ad5342f2b48ad6d2501de9c971c60d3aad01b448350d54e04e479f1c7afd4433",
            "bg": "ca9aac3a0a0f7b56bd575db58fc37aed8f907940bd5d5da08427f073c6d6ffac",
            "bn": "359a98217aad1fd9d36d8c59285188be79f71680cf141dc54b1311dd82769db1",
            "cs": "477bd2270b3497a81d61fc5acd6489a12eba4c0b3406f90e3df27b9a232ae056",
            "da": "b284e8d11a7cf29ffcd0beefbbaff0a94f83fdcf8bdfa85c9c5b2c1603baea3d",
            "de": "945c9275ce51957853fdcebfee84603a66423b39be23c884c9df7855db522cd7",
            "el": "691c6029fddf9bd64361833c93a288a9131e36f5fa2a6110ac514997c1a0c446",
            "en": "d494885d8288ef4f3d853cc77e12f253beb0bf3f06b1ed7870b6e81e5137e055",
            "es": "e70bb66269360e68a824914654543bf927de5e90a26665ca7eb37c8845879343",
            "fi": "31076d40e4b128cb14c1a4c2be10a9fb98e5e187043db6067e8e7794b790bd0d",
            "fr": "c528f37e6750b0e3f50da5420f3aeff7b72ce4ce080fba7baa7b88015633a803",
            "gu": "4b411b865e1f4837ddc6787662f3d6af5d3e1e21c89a168c734ae370f1a55acd",
            "he": "94aafc84b83b85a64440e9a356b66b75a21e24a7cb4a9b29b93ec63eafb6ec22",
            "hi": "3d48a0120544623f4458f6cd808e9fabb5faddc57cc8633d0fec67a4cb8769e1",
            "hu": "895f59dfd2c58e477b6ba3c6083262b7b54a3cbc2c2e8c4453574dc3a04667b7",
            "id": "72e8c1c5f603818939486c9f6c799bfb71e96edecc39dae8d48a45dce5c47b9e",
            "it": "48879d09adc1cb3b29c3aedc5ec047d06c1528adef155b0547d4581258b5c93a",
            "ja": "f3655be12bd321cb68b22df259c272ecb45887ffbbca19e1b107ed0bea787177",
            "ka": "a2eabbd1049d0e7883298508fd205d018fff5ed764ceb847d790ad3a973ca424",
            "kn": "20bc6472aaa668a94385d8b1cf55e1c1525e3ea1ec4f97b0137d0346deedf16a",
            "ko": "2aeab7dae552401b3cec64b4287b6d64b4e51bfe668383bdfd1a657a4b3ad40d",
            "ml": "50b473fed6d168e14079ce3c01571fdea5525534d3d651272b7704951e666111",
            "mr": "34ffab58c36fd33046e6081516e39aaff4cc7fcc1651a8a6044acbd206f929d8",
            "ms": "72e8c1c5f603818939486c9f6c799bfb71e96edecc39dae8d48a45dce5c47b9e",
            "nl": "eb7303a3afc6643b76e52d472a86b53cdd8cfb32381c144386ec2d37b88b193a",
            "no": "38a9f39819542cbd610315295a1576cdbac8d8fc3f147070c900ed0634d1bf25",
            "or": "5c79f300f314478b5d94506f71ddc439cedc399a9204969950208f0ef3e0555c",
            "pa": "a2b6aa4567d266bdd3d9044012239d4248efd83a61431ca2f65da1810f8754c1",
            "pl": "6c2cec50b75d5ca52d058051ba58ae01d10c12a4a159200aec2b5d42fa011998",
            "pt": "ec2dc102d773dd4981eddf151a5ef34f88f5d17ddcc304b843757fd104625ea8",
            "ro": "312529ae74a032d8fda93984247394cb50769f7749b900b921a243436b8cd330",
            "ru": "c4ba91291767db1491458f2b534115a44537f6845f90954c869fa6a8908cc2f9",
            "sk": "6489ec5ac9fdd388fe2f87dd67ea5f576cac1664e1a90d588f8fd797ca8091b8",
            "sv": "c4faf33d1decd78f94a76fd45eeb4d5b0e80e029adbd4b914651ea0ad75c65aa",
            "ta": "9a4ed6e08a536c874b89a6899ff2b3ec54b75b0c715499705b0761f8343b606a",
            "te": "f7ad164064d67185295ad07a37954b9202e38aa3367244b52bbc021ec9c7befd",
            "th": "c2b4ca9afede9a9bd70016f7f1fdf07c024fbd3204296e658970937c446ff0ac",
            "tl": "a255da80c7d4d2605d875600f4e52f9beb05326a484ca103d7edfb9b6caf8dbe",
            "tr": "a8ec79cd9125b991fc82609a047753f1796f1a2ed695f33052c5b4b19acdf586",
            "uk": "74113b719e8c04858cee44c5875298ff9e0d50cf11a4ede61d978a238254c41e",
            "ur": "94efb39ce1a3440c001d22d5455465cc411af994c7a82bd65794a2726bfe241d",
            "vi": "c0e962ae21d8da9db9bc5edf3f4b5584da5f28c1a5e21e2609cb8a71b344ba6d",
        ]
        XCTAssertEqual(Set(samples.keys), Set(baseline.keys))
        for language in samples.keys.sorted() {
            let line = samples[language]!
            let spans = SpeechFrontend.segments(line, language: language, defaults: defaults)
            XCTAssertFalse(spans.isEmpty, language)
            var result = spans.map { $0.language + "=" + $0.text }.joined(separator: "|")
            if ["en","ja","ko"].contains(language) {
                let runs = frontend.prepare(line, language: language, defaults: defaults)
                XCTAssertFalse(runs.isEmpty, language)
                for run in runs {
                    result += "|"+run.language+"|"+run.phones+"|"+String(describing: run.ids)
                }
            }
            let sha = SHA256.hash(data: Data(result.utf8)).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(sha, baseline[language], language)
        }
    }

    func testMultilingualKokoroAndWhisper() async throws {
        try await measureSpeech(source: "language-isolation") {
            try await roundTrip(english, language: "en-US")
            try await roundTrip("東京で音楽を聴く。", language: "ja-JP")
            try await roundTrip("한국어 세상! 오늘도 반가워요.", language: "ko-KR")
        }
    }

    func testBundledSpeechRoundTrip() async throws {
        try await measureSpeech(source: "synthetic") {
            try await roundTrip(english, language: "en-US")
            let errors = try XCTUnwrap(report.languages["en-US"]?.wer)
            XCTAssertLessThan(errors, 1, "No recognizable overlap in Kokoro → Whisper round trip")
        }
    }

    func testTaiwanAvatarVoicesRoundTrip() async throws {
        guard ProcessInfo.processInfo.environment["TAIWAN_TTS_BENCHMARK"] == "1" else {
            throw XCTSkip("Requires opt-in to run both acoustic engines")
        }
        guard PrimeTTS.isInstalled, ZonosMandarinCheckpoint.bundled else { throw XCTSkip("Requires both models") }
        let mandarin = "今天早上，我們搭捷運去臺北車站。"
        let mixed = "明天的 meeting 改到下午 three o'clock。"
        await NeuralVoice.shared.unloadNow()
        try await measureSpeech(source: "primeSynthetic") {
            try await roundTrip(mandarin, language: "zh-TW", emotion: "gentle", using: .primeTTS, avatar: true)
        }
        await PrimeTTS.shared.unloadNow()
        try await measureSpeech(source: "expressiveSynthetic") {
            try await roundTrip(mixed, language: "mixed", emotion: "gentle", using: .zonos, avatar: true)
            try await roundTrip(mandarin, language: "zh-TW", emotion: "gentle", using: .zonos, avatar: true)
        }
        ExpressiveVoice.shared.unload(interrupt: false)
    }

    func testMandarinAndCodeSwitchRoundTrip() async throws {
        try await measureSpeech(source: "bilingual") {
            try await roundTrip("今天早上，我們搭捷運去臺北車站。", language: "zh-TW")
            try await roundTrip("明天的 meeting 改到下午 three o'clock。", language: "mixed")
            XCTAssertEqual(report.turns.count, 2)
            XCTAssertGreaterThanOrEqual(report.chunks, report.turns.count)
            XCTAssertEqual(report.alignedChunks, report.chunks)
        }
    }

    /// Both production decoders receive the exact same normalized 16 kHz
    /// samples. The timer excludes loading the recording, TTS and resampling.
    /// Only timing, model identity and aggregate errors enter the attachment.
    func testMandarinBlackBearVersusWhisperSamePCM() async throws {
        try XCTSkipUnless(BlackBearASR.isInstalled, "Requires the authorized BlackBear INT8 package.")
        try XCTSkipUnless(WhisperStream.isAvailable, "Requires an installed multilingual Whisper model.")
        let recorded = environment["SPEECH_CORPUS"] == "1"
        if recorded { try requireDevice("SPEECH_CORPUS") }
        try await measureSpeech(source: recorded ? "mandarin-asr-corpus" : "mandarin-asr-synthetic") {
            if recorded {
                let (directory, rows) = try recordings()
                let eligible = rows.filter { ["zh-TW", "zh-Hant", "zh-Hant-TW", "mixed"].contains($0.language) }
                guard !eligible.isEmpty else { throw SpeechTestFailure.invalidFixture }
                for (pair, row) in eligible.enumerated() {
                    let samples = try row.load(from: directory)
                    try await compare(samples, reference: row.text, language: row.language, pair: pair)
                }
            } else {
                let lines = [
                    ("zh-TW", "今天早上，我們搭捷運去臺北車站。"),
                    ("zh-TW", "麻煩幫我查一下高鐵下一班車的時間。"),
                    ("zh-TW", "這家銀行今天有營業嗎？"),
                    ("mixed", "明天的 meeting 改到下午 three o'clock。")
                ]
                for (pair, item) in lines.enumerated() {
                    let speech = try await synthesize(item.1, language: item.0, emotion: nil)
                    let capture = OSAllocatedUnfairLock(initialState: [Float]?.some([]))
                    let input = try XCTUnwrap(WhisperStream.Input(format: speech.buffer.format, onSamples: { frames in
                        capture.withLock { $0?.append(contentsOf: frames) }
                    }, onFailure: { capture.withLock { $0 = nil } }))
                    input.append(speech.buffer)
                    input.finish()
                    let samples = try XCTUnwrap(capture.withLock { $0 })
                    try await compare(samples, reference: item.1, language: item.0, pair: pair)
                }
            }
            let whisper = try XCTUnwrap(report.recognizers[WhisperStream.Engine.whisper.rawValue])
            let blackBear = try XCTUnwrap(report.recognizers[WhisperStream.Engine.blackBear.rawValue])
            XCTAssertEqual(whisper.trials.map(\.samples), blackBear.trials.map(\.samples))
            for engine in [whisper, blackBear] {
                XCTAssertTrue(engine.trials.contains { !$0.model.isEmpty })
                XCTAssertNotNil(engine.overall.cer)
                XCTAssertNotNil(engine.overall.wer)
            }
        }
    }

    private func compare(_ samples: [Float], reference: String, language: String, pair: Int) async throws {
        guard !samples.isEmpty, samples.allSatisfy(\.isFinite) else { throw SpeechTestFailure.missingAudio }
        // Alternate the first engine to spread cold-cache and thermal effects.
        let order: [WhisperStream.Engine] = pair.isMultiple(of: 2) ? [.whisper, .blackBear] : [.blackBear, .whisper]
        for (index, engine) in order.enumerated() {
            let start = CACurrentMediaTime()
            let event = try await recognize(language: "zh-TW", engine: engine) { $0.append(samples) }
            let elapsed = CACurrentMediaTime() - start
            // The endpoint detector can drop an entire utterance. In that
            // case both denominators still include the missing reference.
            if !event.model.isEmpty || !event.text.isEmpty {
                guard !event.model.isEmpty, (event.model == BlackBearASR.name) == (engine == .blackBear) else {
                    throw SpeechTestFailure.recognitionFailed
                }
            }
            report.recognizers[engine.rawValue, default: .init()].add(event, reference: reference,
                language: language, pair: pair, first: index == 0, samples: samples.count, elapsed: elapsed)
            report.sample()
        }
    }

    func testDeviceSpeechAndPlaybackInterruption() async throws {
        try requireDevice("SPEECH_BENCHMARK")
        try await measureSpeech(source: "synthetic") {
            await NeuralVoice.shared.unloadNow()
            try await roundTrip(english, language: "en-US")
            try await roundTrip("今天早上，我們搭捷運去臺北車站。", language: "zh-TW")
            try await roundTrip("好開心！今天終於能跟你一起看海了。", language: "zh-Hant", emotion: "happy")
            try await roundTrip("明天的 meeting 改到下午 three o'clock。", language: "mixed")
            // These use approximate romanized readings from the bundled English voice.
            try await roundTrip("おはようございます。きょうはいいてんきですね。", language: "ja-JP")
            try await roundTrip("안녕하세요. 오늘 날씨가 정말 좋아요.", language: "ko-KR")
            let long = String(repeating: "We can walk together. Take your time and enjoy the view. ", count: 4)
            try await roundTrip(long, language: "en-US")
            for _ in 0..<3 { try await interruptPlayback(long) }
            XCTAssertEqual(report.interrupted, report.attempts)
        }
    }

    /// A sustained loop of inference turns, paced by generated speech duration. This
    /// exercises model reuse and thermal pressure without starting an actual phone call.
    func testDeviceSustainedConversation() async throws {
        guard let value = environment["SPEECH_SOAK_SECONDS"] else { throw XCTSkip("Opt-in device soak") }
        try requireDevice("SPEECH_BENCHMARK")
        let duration = try XCTUnwrap(Int(value))
        guard (1...86_400).contains(duration) else { return XCTFail("Invalid soak duration") }
        executionTimeAllowance = TimeInterval(duration + 240)
        try await measureSpeech(source: "synthetic-soak") {
            let start = CACurrentMediaTime()
            repeat {
                guard report.worstThermalState < ProcessInfo.ThermalState.serious.rawValue else {
                    return XCTFail("Stopped sustained run due to thermal pressure")
                }
                let before = CACurrentMediaTime()
                if report.turns.count.isMultiple(of: 2) {
                    try await roundTrip(english, language: "en-US")
                } else {
                    try await roundTrip("我們慢慢走，沿路可以看看風景。", language: "zh-TW")
                }
                let audioSeconds = try XCTUnwrap(report.turns.last?.audioSeconds)
                let remaining = max(0, audioSeconds - (CACurrentMediaTime() - before))
                try await Task.sleep(for: .seconds(remaining))
            } while CACurrentMediaTime() - start < Double(duration)
        }
    }

    /// SPEECH_CORPUS=1 reads Library/Caches/SpeechBenchmark/manifest.json, an array of
    /// {"file":"001.wav","language":"zh-TW","text":"你好","emotion":"happy"}.
    /// Emotion is optional. Store 16 kHz mono WAVs (≤60 s) beside the manifest.
    func testDeviceLabeledRecordings() async throws {
        try requireDevice("SPEECH_CORPUS")
        let (directory, rows) = try recordings()
        try await measureSpeech(source: "recordings") {
            var affect = AffectScores()
            for row in rows {
                let samples = try row.load(from: directory)
                let start = CACurrentMediaTime()
                let event = try await recognize(language: row.language) { $0.append(samples) }
                let seconds = Double(samples.count) / 16_000
                report.turns.append(.init(language: row.language, model: event.model, audioSeconds: seconds,
                                          approximate: nil, firstPCMSeconds: nil, synthesisRTF: nil,
                                          recognitionRTF: (CACurrentMediaTime() - start) / seconds))
                report.languages[row.language, default: .init()].add(row.text, event.text, language: row.language)
                if let raw = row.emotion {
                    guard let label = SpeechEmotion(rawValue: raw), label != .unknown else {
                        throw SpeechTestFailure.invalidFixture
                    }
                    let result = try await Self.replay(samples, transcript: event.text)
                    guard result.confidence.isFinite, (0...1).contains(result.confidence),
                          result.distribution.values.allSatisfy({ (0...1).contains($0) }),
                          abs(result.distribution.values.reduce(0,+) - 1) < 0.001 else {
                        throw SpeechTestFailure.invalidDistribution
                    }
                    affect.add(label: label, prediction: result.emotion,
                               distribution: result.distribution, usedModel: result.usedModel)
                    report.affect = affect.summary
                }
            }
        }
    }

    private func recordings() throws -> (URL, [SpeechFixture]) {
        let directory = URL.cachesDirectory.appendingPathComponent("SpeechBenchmark", isDirectory: true)
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
              let rows = try? JSONDecoder().decode([SpeechFixture].self, from: data),
              !rows.isEmpty, Set(rows.map(\.file)).count == rows.count else {
            throw SpeechTestFailure.invalidFixture
        }
        return (directory, rows)
    }

    /// Use microphone cadence so asynchronous SER can complete while the
    /// utterance is live. Include up to 400 ms of endpoint silence for a final
    /// prediction. Never wait for a slow model beyond that deadline.
    nonisolated private static func replay(_ samples: [Float], transcript: String) async throws -> AudioIntelligenceContext {
        let analyzer = AudioIntelligence()
        let clock = ContinuousClock()
        let start = clock.now
        var heard = AudioIntelligenceContext.unknown
        for offset in stride(from: 0, to: samples.count + 6_400, by: 320) {
            try Task.checkCancellation()
            let count = min(samples.count - offset, 320)
            if count <= 0, heard.silence >= 0.40 { break }
            try await clock.sleep(until: start.advanced(by: .milliseconds(offset / 16)))
            let frame = count > 0 ? Array(samples[offset..<(offset + count)]) : Array(repeating: Float(0), count: 320)
            heard = analyzer.ingest(frame)
        }
        return analyzer.snapshot(transcript: transcript)
    }

    private func requireDevice(_ key: String) throws {
        guard environment[key] == "1" else { throw XCTSkip("Enable \(key)=1 in the Test action") }
        #if targetEnvironment(simulator)
        throw XCTSkip("Physical device required for this benchmark")
        #endif
    }

    private func measureSpeech(source: String, run: () async throws -> Void) async throws {
        report = SpeechReport(source: source)
        let device = UIDevice.current
        let previous = device.isBatteryMonitoringEnabled
        device.isBatteryMonitoringEnabled = true
        report.batteryStart = .init()
        report.sample()
        report.startingBytes = report.endingBytes
        let start = CACurrentMediaTime()
        let sampler = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                self.report.sample()
            }
        }
        defer {
            sampler.cancel()
            report.seconds = CACurrentMediaTime() - start
            report.sample()
            report.batteryEnd = .init()
            device.isBatteryMonitoringEnabled = previous
            report.onset = TuningAnalysis.summary(report.turns.compactMap(\.firstPCMSeconds))
            report.synthesisRTF = TuningAnalysis.summary(report.turns.compactMap(\.synthesisRTF))
            report.recognitionRTF = TuningAnalysis.summary(report.turns.map(\.recognitionRTF))
            for (name, scores) in report.recognizers {
                report.recognizers[name]?.latency = TuningAnalysis.summary(scores.trials.map(\.seconds))
                report.recognizers[name]?.rtf = TuningAnalysis.summary(scores.trials.map(\.rtf))
            }
            if report.attempts > 0 {
                report.interruptionSuccessRate = Double(report.interrupted) / Double(report.attempts)
            }
            if let json = try? JSONEncoder().encode(report) {
                let attachment = XCTAttachment(data: json, uniformTypeIdentifier: "public.json")
                attachment.name = "speech-\(source).json"
                attachment.lifetime = .keepAlways
                add(attachment)
            } else {
                XCTFail("Unable to encode speech metrics")
            }
        }
        try await run()
    }

    private func synthesize(_ reference: String, language: String, emotion: String?,
                            using provider: SpeechChunk.Provider = .kokoro,
                            avatar: Bool = false) async throws
        -> (buffer: AVAudioPCMBuffer, seconds: Double, first: Double, rtf: Double, approximate: Bool) {
        let locale = language == "mixed" ? "zh-TW" : language
        let start = CACurrentMediaTime()
        var firstPCM: TimeInterval?
        var approximate = false
        var pcm = [Int16]()
        let voice: any SpeechSynthesizing
        switch provider {
        case .kokoro: voice = NeuralVoice.shared
        case .primeTTS: voice = PrimeTTS.shared
        case .zonos: voice = ExpressiveVoice.shared
        }
        var context = SpeechContext(emotion: emotion)
        if provider == .zonos { context.quality = .expressive }
        if avatar {
            context.avatar = true
            context.vocal = .init(emotion: emotion, salience: 0.7, style: "graceful")
        }
        for try await chunk in voice.stream(reference, language: locale, dna: dna, speed: 1, context: context) {
            XCTAssertEqual(chunk.provider, provider, "Do not attribute fallback audio to a different model")
            if avatar { XCTAssertNotNil(chunk.delivery) }
            guard !chunk.samples.isEmpty else { throw SpeechTestFailure.missingAudio }
            if language == "mixed" { XCTAssertEqual(chunk.language, "zh-TW", "Lost the Mandarin speaker bank") }
            if firstPCM == nil { firstPCM = CACurrentMediaTime() - start }
            XCTAssertEqual(chunk.frames.count, chunk.phones.count)
            report.chunks += 1
            if chunk.approximate {
                approximate = true
                report.approximateChunks += 1
            }
            if provider == .kokoro { XCTAssertFalse(chunk.frames.isEmpty, "Missing Kokoro alignment") }
            if !chunk.frames.isEmpty {
                report.alignedChunks += 1
                XCTAssertEqual(chunk.frames.reduce(0, +), Int64(chunk.samples.count))
            }
            pcm.append(contentsOf: chunk.samples)
        }
        let synthesis = CACurrentMediaTime() - start
        let seconds = Double(pcm.count) / 24_000
        guard let firstPCM, pcm.contains(where: { $0 != 0 }),
              let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.count)),
              let destination = buffer.floatChannelData?[0] else { throw SpeechTestFailure.missingAudio }
        buffer.frameLength = buffer.frameCapacity
        for i in pcm.indices { destination[i] = Float(pcm[i]) / 32768 }
        return (buffer, seconds, firstPCM, synthesis / seconds, approximate)
    }

    private func roundTrip(_ reference: String, language: String, emotion: String? = nil,
                           using provider: SpeechChunk.Provider = .kokoro,
                           avatar: Bool = false) async throws {
        let speech = try await synthesize(reference, language: language, emotion: emotion, using: provider, avatar: avatar)
        let decoding = CACurrentMediaTime()
        let event = try await recognize(language: language) { stream in
            let input = try XCTUnwrap(WhisperStream.Input(format: speech.buffer.format, stream: stream))
            input.append(speech.buffer)
            input.finish()
        }
        let recognition = CACurrentMediaTime() - decoding
        if ["bilingual", "primeSynthetic", "expressiveSynthetic"].contains(report.source) {
            print("SYNTHETIC_TRANSCRIPT", language, provider, event.text)
        }
        XCTAssertFalse(event.model.isEmpty, "No Whisper model decoded the utterance")
        if language == "ko-KR" || language == "ja-JP" {
            XCTAssertTrue(speech.approximate)
        } else {
            XCTAssertFalse(event.text.isEmpty, "Empty transcription for synthesized speech")
        }
        report.turns.append(.init(language: language, model: event.model, audioSeconds: speech.seconds,
                                  approximate: speech.approximate, firstPCMSeconds: speech.first, synthesisRTF: speech.rtf,
                                  recognitionRTF: recognition / speech.seconds))
        report.languages[language, default: .init()].add(reference, event.text, language: language)
        report.sample()
    }

    private func recognize(language: String, engine: WhisperStream.Engine = .whisper,
                           feed: (WhisperStream) throws -> Void) async throws -> WhisperStream.Event {
        let (results, continuation) = AsyncStream<WhisperStream.Event>.makeStream()
        let stream = WhisperStream(languageHint: language == "mixed" ? nil : language, engine: engine) { event in
            if event.isFinal {
                continuation.yield(event)
                continuation.finish()
            }
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            continuation.finish()
        }
        defer {
            timeout.cancel()
            stream.cancel()
        }
        try feed(stream)
        stream.finish()
        for await event in results {
            guard event.failure == nil else { throw SpeechTestFailure.recognitionFailed }
            return event
        }
        throw SpeechTestFailure.recognitionTimeout
    }

    private func interruptPlayback(_ text: String) async throws {
        let player = VoicePlayback()
        defer { player.cancel() }
        report.attempts += 1
        let start = CACurrentMediaTime()
        var chunks = 0, completions = 0
        var failed = false
        player.onChunk = { _ in
            if chunks == 0 { self.report.playbackStartSeconds.append(CACurrentMediaTime() - start) }
            chunks += 1
        }
        player.onEnd = { _ in completions += 1 }
        player.onUnavailable = { failed = true }
        player.append(.init(line: AVSpeechUtterance(string: text), language: "en-US", dna: dna, speed: 1))
        // Allow the player clock to advance before cancelling a live utterance.
        while (chunks == 0 || player.currentTime < 0.05) && !failed && CACurrentMediaTime() - start < 30 {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard chunks > 0, player.audible, player.currentTime >= 0.05 else { return }
        let before = chunks
        let stop = CACurrentMediaTime()
        player.cancel()
        report.stopSeconds.append(CACurrentMediaTime() - stop)
        guard !player.audible else { return }
        try await Task.sleep(for: .milliseconds(500))
        if !failed, !player.audible, player.isEmpty, chunks == before, completions == 0 {
            report.interrupted += 1
        }
    }
}
