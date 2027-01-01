import Foundation
import XCTest
@testable import Veloxity

/// Offline provider test. No playback route, microphone, network or user text.
/// Put "short", "full", or a case name in the app's tmp/xy-run-zonos file.
/// Simulator also accepts /tmp/xyInk/xy-run-zonos. WAVs go to tmp/ZonosVoice.
final class ZonosVoiceTests: XCTestCase {
    private struct Utterance: Sendable {
        let name, locale, text: String
        let feeling: String
        init(_ name: String, _ locale: String, _ text: String, _ feeling: String) {
            self.name = name
            self.locale = locale
            self.text = text
            self.feeling = feeling
        }

        func stream() -> AsyncThrowingStream<SpeechChunk, Error> {
            let id = "xythera-test-speaker"
            let dna = VoiceDNA(identity: id, personality: .init(tone: .warm, neuralVoice: 0), genome: nil)
            var context = SpeechContext(emotion: feeling, intensity: 0.65, identity: id)
            context.quality = name == "compact" ? .lightweight : .expressive
            return ExpressiveVoice.shared.stream(text, language: locale, dna: dna, speed: 1, context: context)
        }
    }

    func testSilentAvatarMessageDoesNotOpenEitherSynthesizer() async throws {
        let dna = VoiceDNA(identity: "companion.test", personality: nil, genome: nil)
        for mode in [SpeechQuality.expressive, .lightweight, .adaptive] {
            let context = SpeechContext(quality: mode, avatar: true)
            let stream = ExpressiveVoice.shared.stream("🥹 💛 🇹🇼 1️⃣", language: "zh-TW", dna: dna, speed: 1, context: context)
            for try await _ in stream { XCTFail("Unexpected audio in " + mode.rawValue) }
        }
    }

    private func request(_ text: String, language: String = "zh-TW", emotion: String = "excited") -> ZonosRequest {
        let dna = VoiceDNA(identity: "zonos.request.test", personality: nil, genome: nil)
        var engine = ProsodyIntelligenceEngine()
        let plan = engine.plan(text: text, dna: dna, speed: 1, context: .init(emotion: emotion, intensity: 1),
                               final: true, now: 0)
        return ZonosRequest(plan: plan, language: language, dna: dna)
    }

    private func decoded(_ request: ZonosRequest) throws -> ZonosRequest.Options {
        try JSONDecoder().decode(ZonosRequest.Options.self, from: Data(request.encodedOptions().utf8))
    }

    func testMandarinCheckpointIncludesTheReleasePhonemeRows() throws {
        XCTAssertTrue(ZonosMandarinCheckpoint.bundled)
        let other = try XCTUnwrap(ModelFiles.shared.url("Models/steer.gguf"))
        XCTAssertFalse(ZonosMandarinCheckpoint.matches(other))
    }

    func testTaiwanMandarinCannotInjectUnverifiedPronunciations() throws {
        for raw in ["\u{E000}ni²¹⁴\u{E001}", "\u{E000}ni", "字\u{E001}", "\u{E003}", "ㄅㄛˊ", "˙ㄉㄜ", "t͡ɕi˥"] {
            let item = request("請讀出" + raw)
            XCTAssertFalse(ZonosRequest.accepts(item.plan.text, language: item.language))
            XCTAssertThrowsError(try item.encodedOptions())
        }
        let short = request("你好！")
        XCTAssertEqual(short.plan.text, "你好！")
        XCTAssertEqual(try decoded(short).language, "zh") // _zh LACI heads, cmn short-text registry
    }

    func testTaiwanMandarinSteersWordsWithoutReplacingTones() throws {
        let line = "𠀀 👩🏽‍💻 我在**銀行**工作，你還要重新排隊嗎？"
        let plain = line.replacingOccurrences(of: "**", with: "")
        let accent = try XCTUnwrap(plain.range(of: "銀行"))
        let start = plain[..<accent.lowerBound].unicodeScalars.count
        var deliveries = Set<[String: Float]>()
        for style in ProsodyIntelligenceEngine.Style.allCases {
            let item = request(line, emotion: style.rawValue)
            let options = try decoded(item)
            XCTAssertEqual(item.plan.text, plain)
            XCTAssertEqual(options.rate, item.plan.nativeRate)
            XCTAssertEqual(options.spanRate, item.plan.spanRate)
            XCTAssertEqual(options.seed, item.dna.signature &+ VoiceDNA.hash(plain))
            deliveries.insert(options.controls)
            let prohibited = Set(["delivery.pitch", "delivery.whisper", "expressive.expressive",
                                  "emphasis_nv_nodur.emphasis"])
            XCTAssertTrue(prohibited.isDisjoint(with: options.controls.keys))
            var end = 0
            for span in options.spans {
                XCTAssertGreaterThanOrEqual(span.start, end)
                XCTAssertGreaterThan(span.end, span.start)
                XCTAssertLessThanOrEqual(span.end, plain.unicodeScalars.count)
                XCTAssertTrue(prohibited.isDisjoint(with: span.controls.keys))
                end = span.end
            }
            let focus = try XCTUnwrap(options.spans.first { ($0.start..<$0.end).contains(start) })
            XCTAssertGreaterThan(focus.controls["mood.articulation"] ?? 0, 0)
            XCTAssertGreaterThan(focus.controls["mood.loudness"] ?? 0, 0)
        }
        XCTAssertGreaterThan(deliveries.count, 1)
    }

    func testOtherLanguagesKeepTheirOriginalControlsAndSpans() throws {
        for (language, text) in [("en-US", "Is **this** your café?"), ("ja-JP", "銀行の**場所**は？"),
                                 ("ko-KR", "기억해요?"), ("zh-CN", "去银行吗？")] {
            let item = request(text, language: language)
            let options = try decoded(item)
            XCTAssertEqual(options.language, String(language.prefix(2)))
            XCTAssertEqual(options.controls, item.plan.controls)
            XCTAssertEqual(options.spans, item.plan.spans)
        }
    }

    func testTaiwanCodeSwitchKeepsEnglishLocalEmphasis() throws {
        let item = request("明天一起喝 **coffee** 好嗎？")
        let options = try decoded(item)
        let focus = try XCTUnwrap(item.plan.spans.first { ($0.controls["emphasis_nv_nodur.emphasis"] ?? 0) > 3 })
        XCTAssertTrue(options.spans.contains(focus))
        XCTAssertTrue(options.spans.contains { $0.controls["delivery.tempo"] != nil && $0.controls["delivery.pitch"] == nil })
    }

    func testLiveVoice() async throws {
        var flag = URL.temporaryDirectory.appending(path: "xy-run-zonos")
        #if targetEnvironment(simulator)
        if !FileManager.default.fileExists(atPath: flag.path) { flag = URL(fileURLWithPath: "/tmp/xyInk/xy-run-zonos") }
        #endif
        guard FileManager.default.fileExists(atPath: flag.path) else { throw XCTSkip("Opt in with xy-run-zonos.") }
        let mode = try String(contentsOf: flag, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let directory = URL.temporaryDirectory.appending(path: "ZonosVoice", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cases = [
            Utterance("en", "en-US", "Welcome back. I saved you a seat by the window.", "warm"),
            Utterance("zh", "zh-TW", "午安，今天過得還好嗎？", "curious"),
            Utterance("mixed", "zh-TW", "我們明天一起去喝 coffee 好嗎？", "happy"),
            Utterance("ko", "ko-KR", "안녕하세요, 오늘 어땠어요?", "warm"),
            Utterance("soft", "zh-TW", "你真的記得我們第一次見面的地方嗎？", "tender"),
            Utterance("excited", "zh-TW", "你真的記得我們第一次見面的地方嗎？", "excited"),
            Utterance("compact", "en-US", "Welcome home.", "warm"),
            Utterance("ja", "ja-JP", "おはようございます。", "calm")
        ]
        if mode == "short" || mode.isEmpty {
            try await render(.init("short", "en-US", "Hello there.", "warm"), into: directory)
            return
        }
        guard mode == "full" || mode == "cancel" || cases.contains(where: { $0.name == mode }) else {
            return XCTFail("Unknown xy-run-zonos test selection")
        }
        for item in cases where mode == "full" || mode == item.name {
            try await render(item, into: directory)
        }
        if mode == "full" || mode == "cancel" {
            try await interrupt()
            // Detect a stale native job or a poisoned decoder on the next turn.
            try await render(.init("recovery", "en-US", "I'm here.", "calm"), into: directory)
        }
    }

    private func render(_ item: Utterance, into directory: URL) async throws {
        let initial = MemoryGovernor.shared.snapshot()
        let sampler = Task.detached(priority: .utility) {
            var peak = initial.physicalFootprintBytes
            while !Task.isCancelled {
                peak = max(peak, MemoryGovernor.shared.snapshot().physicalFootprintBytes)
                try? await Task.sleep(for: .milliseconds(100))
            }
            return peak
        }
        defer { sampler.cancel() }
        let rate = Double(SpeechChunk.sampleRate)
        let fallback = item.name == "compact"
        var chunks = 0, ended = true, continuations = 0
        var pcm: [Int16] = []
        var first: Double?, audible: Double?
        var playhead = 0.0, underrun = 0.0
        let start = ProcessInfo.processInfo.systemUptime
        for try await chunk in item.stream() {
            let arrived = ProcessInfo.processInfo.systemUptime - start
            if first == nil { first = arrived }
            XCTAssertEqual(chunk.provider, fallback ? .kokoro : .zonos, item.name)
            if fallback { XCTAssertEqual(chunk.provider, .kokoro) }
            XCTAssertFalse(chunk.samples.isEmpty)
            XCTAssertEqual(chunk.continuation, !ended)
            if chunk.continuation { continuations += 1 }
            ended = chunk.endsPhrase
            if chunks > 0 { underrun += max(0, arrived - playhead) }
            playhead = max(playhead, arrived)
            // Earliest audible sample on an ideal sink. Include leading PCM
            // silence and starvation, exclude unknown audio-route latency.
            if audible == nil, let offset = Self.onset(chunk.samples) {
                audible = playhead + Double(offset) / rate
            }
            playhead += chunk.duration
            pcm.append(contentsOf: chunk.samples)
            chunks += 1
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let final = MemoryGovernor.shared.snapshot()
        sampler.cancel()
        let peak = max(await sampler.value, final.physicalFootprintBytes)
        let duration = Double(pcm.count) / rate
        let ttfa = try XCTUnwrap(first)
        let onset = try XCTUnwrap(audible, "No audible PCM for " + item.name)
        XCTAssertGreaterThan(duration, item.name == "recovery" ? 0.42 : 0.08)
        XCTAssertTrue(ended)
        if item.name == "en" { XCTAssertGreaterThan(continuations, 0, "Expected incremental native packets") }
        let url = directory.appending(path: item.name + ".wav")
        try Self.wave(pcm).write(to: url, options: [.atomic, .completeFileProtection])
        let summary = "VOICE \(item.name) chunks=\(chunks) continuation=\(continuations) ttfa_s=\(ttfa) " +
            "audible_est_s=\(onset) pcm_s=\(duration) rtf=\(elapsed/duration) ideal_sink_stall_s=\(underrun) " +
            "peak_mib=\(Double(peak)/1048576) thermal=\(initial.thermalState.rawValue)->\(final.thermalState.rawValue) file=\(url.path)"
        print(summary)
        let attachment = XCTAttachment(string: summary)
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func interrupt() async throws {
        let item = Utterance("interrupt", "en-US", "Wait a moment, I was just about to open the window for you.", "warm")
        let reader = Task {
            var iterator = item.stream().makeAsyncIterator()
            let first = try await iterator.next()
            XCTAssertEqual(first?.provider, .zonos)
            XCTAssertEqual(first?.endsPhrase, false)
            let start = ProcessInfo.processInfo.systemUptime
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                let extra = try await iterator.next()
                XCTAssertNil(extra, "Cancelled synthesis emitted another packet")
            } catch is CancellationError {}
            return ProcessInfo.processInfo.systemUptime - start
        }
        let elapsed = try await reader.value
        print("VOICE cancel_to_reader_stop_s=\(elapsed)")
    }

    /// 10 ms RMS above -50 dBFS avoids counting numerical noise as speech.
    private static func onset(_ pcm: [Int16]) -> Int? {
        let width = SpeechChunk.sampleRate / 100
        for start in stride(from: 0, to: pcm.count, by: width) {
            let window = pcm[start..<min(pcm.count, start + width)]
            let power = window.reduce(0.0) { $0 + Double($1) * Double($1) }
            if power > Double(window.count) * 32768 * 32768 * 0.00001 { return start }
        }
        return nil
    }

    private static func wave(_ pcm: [Int16]) -> Data {
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let bytes = UInt32(pcm.count * 2)
        append(bytes + 36)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(SpeechChunk.sampleRate))
        append(UInt32(SpeechChunk.sampleRate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(bytes)
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}

extension ZonosVoiceTests {
    func testCompanionRegisterKeepsOneSpeakerAcrossEmotions() throws {
        let dna = VoiceDNA(identity: "companion.lumine", personality: nil, genome: nil)
        XCTAssertEqual(dna.pair, 0)
        XCTAssertEqual(VoiceDNA(identity: "companion.lumine", personality: .init(neuralVoice: 1), genome: nil).pair, 1)
        var rates = Set<Float>()
        var moods = Set<[String: Float]>()
        for cue in ["bashful", "sweet", "flirting", "excited"] {
            var c = SpeechContext(emotion: cue, intensity: 0.9, intent: .conversation, avatar: true)
            c.relationship = 1
            c.vocal = .init(emotion: cue, salience: 0.9, affection: cue == "flirting" ? 1 : 0, direct: true, interaction: 1)
            let plan = SpeechContinuity().plan("你真的還記得那天的事嗎？", dna: dna, speed: 1, context: c)
            let item = ZonosRequest(plan: plan, language: "zh-TW", dna: dna)
            let options = try decoded(item)
            XCTAssertEqual(item.embedding, CompanionDelivery.embedding)
            XCTAssertEqual(options.voiceColor, "", "No other speaker is blended in")
            XCTAssertEqual(options.mix, 0)
            XCTAssertEqual(plan.expression?.style.rawValue, cue)
            XCTAssertNil(options.controls["delivery.pitch"])
            XCTAssertEqual(options.controls["mandarin.cmn"], 1.2)
            let english = try decoded(ZonosRequest(plan: plan, language: "en-US", dna: dna))
            XCTAssertNotNil(english.controls)
            XCTAssertTrue(options.spans.allSatisfy { $0.controls["delivery.pitch"] == nil })
            rates.insert(options.rate)
            moods.insert(options.controls)
        }
        XCTAssertEqual(rates.count, 4)
        XCTAssertEqual(moods.count, 4)
    }
}

extension ZonosVoiceTests {
    func testCompanionDeliveryStaysInsideTheMeasuredRange() throws {
        // Doses past these lost words or turned into another speaker.
        let limits: [String: Float] = ["emotions.happy": 2, "emotions.sad": 4, "emotions.angry": 2, "emotions.surprised": 2,
                                       "emotions.serene": 2.5, "expressive.expressive": 2.5, "mood.valence": 1.5, "mandarin.cmn": 1.5]
        for style in CompanionDelivery.Style.allCases {
            for mandarin in [true, false] {
                let full = CompanionDelivery(style: style, intensity: 1, mandarin: mandarin).controls
                let slight = CompanionDelivery(style: style, intensity: .nan, mandarin: mandarin).controls
                for (key, value) in full { XCTAssertLessThanOrEqual(abs(value), limits[key] ?? 1.6, "\(style) \(key)") }
                XCTAssertEqual(Set(full.keys), Set(slight.keys))
                XCTAssertEqual(full["mandarin.cmn"] != nil, mandarin)
            }
        }
        let voice = try XCTUnwrap(Bundle.main.url(forResource: CompanionDelivery.embedding, withExtension: nil))
        XCTAssertEqual(try Data(contentsOf: voice).count, 896)
    }

    func testLocalCompanionMandarinDeliverySamples() async throws {
        let id = "companion.lumine"
        let dna = VoiceDNA(identity: id, personality: nil, genome: nil)
        addTeardownBlock { ExpressiveVoice.shared.unload(interrupt: true) }
        let text = "原來你還記得呀。"
        var lengths = Set<Int>()
        for cue in ["bashful", "sweet", "flirting", "excited"] {
            var c = SpeechContext(emotion: cue, intensity: 0.9, identity: id, quality: .lightweight, avatar: true)
            c.relationship = 1
            c.vocal = .init(emotion: cue, salience: 0.9, affection: cue == "flirting" ? 1 : 0, direct: true, interaction: 1)
            var pcm = [Int16]()
            for try await chunk in ExpressiveVoice.shared.stream(text, language: "zh-TW", dna: dna, speed: 1, context: c) {
                XCTAssertEqual(chunk.provider, .zonos)
                pcm.append(contentsOf: chunk.samples)
            }
            XCTAssertNotNil(Self.onset(pcm))
            XCTAssertGreaterThan(pcm.count, 12000)
            let clipped = pcm.filter { $0 == .max || $0 == .min }.count
            XCTAssertLessThan(clipped, max(1, pcm.count / 1000))
            print("Companion delivery", cue, pcm.count, "samples, clipped", clipped)
            lengths.insert(pcm.count)
            let sample = XCTAttachment(data: Self.wave(pcm), uniformTypeIdentifier: "com.microsoft.waveform-audio")
            sample.name = "Lumine-\(cue).wav"
            sample.lifetime = .keepAlways
            add(sample)
        }
        XCTAssertGreaterThan(lengths.count, 1)
    }
}

/// Opt-in A/B render for the Companion's default preset, through the same
/// request path the live character uses. Set COMPANION_VOICE_OUT to a folder.
extension ZonosVoiceTests {
    func testCompanionPresetAudition() async throws {
        guard let out = ProcessInfo.processInfo.environment["COMPANION_VOICE_OUT"] else {
            throw XCTSkip("Opt-in Companion voice render")
        }
        let folder = URL(filePath: out)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { ExpressiveVoice.shared.unload(interrupt: true) }
        let id = "companion.lumine"
        let dna = VoiceDNA(identity: id, personality: nil, genome: nil)
        let script: [(String, String, String, String)] = [
            ("excited", "太好了！我等這一天等好久了！", "You did it! I knew you would!", "happy"),
            ("warm", "慢慢來，不急，我就在這裡陪你。", "Take your time. I'm right here with you.", "warm"),
            ("sad", "對不起，我不知道你這麼難過。", "I'm so sorry. I didn't know it hurt that much.", "sad"),
            ("surprised", "等一下，你說的是真的嗎？", "Hold on, are you serious right now?", "surprised"),
            ("playful", "嘿嘿，你猜猜我今天做了什麼？", "Guess what I did today. Go on, guess.", "playful"),
            ("serious", "這件事很重要，你聽我說完。", "This matters, so please hear me out.", "calm"),
            ("neutral", "嗯，好啊。", "Yeah, sure.", "daily-short"),
            ("neutral", "你晚餐想吃什麼？我冰箱裡只剩雞蛋跟番茄。", "What do you feel like for dinner? All I have is eggs and tomatoes.", "daily-question"),
            ("neutral", "我剛剛本來要出門，結果，嗯，鑰匙又找不到了，最後發現它一直都在我口袋裡。",
             "I was about to head out, and then, well, I couldn't find my keys, and it turns out they were in my pocket the whole time.", "daily-long")]
        let lines = script.flatMap { [("zh-" + $0.3, "zh-TW", $0.1, $0.0), ("en-" + $0.3, "en-US", $0.2, $0.0)] }
        for (name, language, text, feeling) in lines {
            var context = SpeechContext(emotion: feeling, intensity: feeling == "neutral" ? 0.5 : 0.9, identity: id, avatar: true)
            context.vocal = .init(emotion: feeling, salience: 0.8, direct: true, interaction: 0.6)
            let plan = SpeechContinuity().plan(text, dna: dna, speed: 1, context: context)
            let request = ZonosRequest(plan: plan, language: language, dna: dna)
            let record = request.embedding + "\t" + (try request.encodedOptions()) + "\t" + plan.text
            try Data(record.utf8).write(to: folder.appending(path: name + ".txt"))
            context.continuity = SpeechContinuity()
            var pcm = [Int16]()
            for try await chunk in ExpressiveVoice.shared.stream(text, language: language, dna: dna, speed: 1, context: context) {
                XCTAssertEqual(chunk.provider, .zonos)
                pcm += chunk.samples
            }
            XCTAssertNotNil(Self.onset(pcm))
            try Self.wave(pcm).write(to: folder.appending(path: name + ".wav"))
        }
    }
}
