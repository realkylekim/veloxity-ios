import Foundation
import os
import XCTest
@testable import Veloxity

// Hand-labelled surface readings in Taiwan Mandarin, one per Han character.
// Latin spans are exercised by the synthesizer but never enter the tone denominator.
private struct TaiwanLine {
    enum Topic: String, CaseIterable { case polyphone, tone, particle, affect, mixed, technical, dialogue }
    let topic: Topic
    let text: String
    let gold: [String]
    let emotion: String?

    init(_ topic: Topic, _ text: String, _ sounds: String, _ emotion: String? = nil) {
        self.topic = topic
        self.text = text
        self.gold = sounds.split(separator: " ").map(String.init)
        self.emotion = emotion
    }

    static let corpus: [Self] = [
        .init(.polyphone, "銀行行長明天出發。", "yin2 hang2 hang2 zhang3 ming2 tian1 chu1 fa1"),
        .init(.polyphone, "他提著行李，走進銀行。", "ta1 ti2 zhe5 xing2 li3 zou3 jin4 yin2 hang2"),
        .init(.polyphone, "我還沒還書。", "wo3 hai2 mei2 huan2 shu1"),
        .init(.polyphone, "聽音樂讓人快樂。", "ting1 yin1 yue4 rang4 ren2 kuai4 le4"),
        .init(.polyphone, "重慶的行程很重要。", "chong2 qing4 de5 xing2 cheng2 hen3 zhong4 yao4"),
        .init(.polyphone, "我得先取得許可。", "wo2 dei3 xian1 qu3 de2 xu2 ke3"),
        .init(.tone, "媽、麻、馬、罵、嗎？", "ma1 ma2 ma3 ma4 ma5"),
        .init(.tone, "小老虎，展覽館。", "xiao3 lao2 hu3 zhan2 lan2 guan3"),
        .init(.tone, "第一個，上了一堂課。", "di4 yi1 ge4 shang4 le5 yi4 tang2 ke4"),
        .init(.tone, "不對，不行，再看一看。", "bu2 dui4 bu4 xing2 zai4 kan4 yi5 kan4"),
        .init(.particle, "你好嗎？我呢？", "ni2 hao3 ma5 wo3 ne5"),
        .init(.particle, "好了啦，出發吧！", "hao3 le5 la5 chu1 fa1 ba5"),
        .init(.particle, "你看嘛，真的耶！", "ni3 kan4 ma5 zhen1 de5 ye2"),
        .init(.affect, "太棒了！終於成功了！", "tai4 bang4 le5 zhong1 yu2 cheng2 gong1 le5", "happy"),
        .init(.affect, "沒關係，我在這裡。", "mei2 guan1 xi4 wo3 zai4 zhe4 li3", "concerned"),
        .init(.affect, "真的嗎？我好驚訝！", "zhen1 de5 ma5 wo2 hao3 jing1 ya4", "surprised"),
        .init(.affect, "我有點難過。", "wo3 you2 dian3 nan2 guo4", "sad"),
        .init(.mixed, "明天的 meeting 改到下午。", "ming2 tian1 de5 gai3 dao4 xia4 wu3"),
        .init(.mixed, "這份 code review 通過了。", "zhe4 fen4 tong1 guo4 le5"),
        .init(.mixed, "請打開 Wi-Fi 再試一次。", "qing2 da3 kai1 zai4 shi4 yi2 ci4"),
        .init(.technical, "半導體製程與晶圓良率。", "ban4 dao2 ti3 zhi4 cheng2 yu3 jing1 yuan2 liang2 lv4"),
        .init(.technical, "資料庫索引，記憶體頻寬。", "zi1 liao4 ku4 suo2 yin3 ji4 yi4 ti3 pin2 kuan1"),
        .init(.technical, "語音辨識，語音合成。", "yu3 yin1 bian4 shi4 yu3 yin1 he2 cheng2"),
        .init(.technical, "垃圾車經過臺北車站。", "le4 se4 che1 jing1 guo4 tai2 bei3 che1 zhan4"),
        .init(.dialogue, "明天要去哪裡？你想搭捷運嗎？", "ming2 tian1 yao4 qu4 na2 li3 ni2 xiang3 da1 jie2 yun4 ma5"),
        .init(.dialogue, "我想去淡水。先去銀行，還要還書。", "wo2 xiang3 qu4 dan4 shui3 xian1 qu4 yin2 hang2 hai2 yao4 huan2 shu1"),
        .init(.dialogue, "那就早點出門吧！記得帶雨傘。", "na4 jiu4 zao2 dian3 chu1 men2 ba5 ji4 de2 dai4 yu2 san3"),
        .init(.dialogue, "好啊！我們明天在車站見。", "hao3 a5 wo3 men5 ming2 tian1 zai4 che1 zhan4 jian4", "happy")
    ]

    // Preserve a conversation across separate stream calls, then request one
    // long, multi-sentence reply to exercise the phrase and buffer boundaries.
    static let streaming = corpus + [
        Self(.dialogue,
             "明天早上九點，我在捷運站的出口等你。銀行就在對面，可以先過去辦事，再沿著河岸走到圖書館。" +
             "還完書，如果雨停了，我們就搭車去淡水，在老街吃午餐。要是還在下雨，就到車站附近那家咖啡店坐坐，好嗎？",
             "ming2 tian1 zao3 shang4 jiu2 dian3 wo3 zai4 jie2 yun4 zhan4 de5 chu1 kou3 deng2 ni3 " +
             "yin2 hang2 jiu4 zai4 dui4 mian4 ke2 yi3 xian1 guo4 qu4 ban4 shi4 zai4 yan2 zhe5 he2 an4 zou3 dao4 tu2 shu1 guan3 " +
             "huan2 wan2 shu1 ru2 guo2 yu3 ting2 le5 wo3 men5 jiu4 da1 che1 qu4 dan4 shui3 zai4 lao3 jie1 chi1 wu3 can1 " +
             "yao4 shi4 hai2 zai4 xia4 yu3 jiu4 dao4 che1 zhan4 fu4 jin4 na4 jia1 ka1 fei1 dian4 zuo4 zuo4 hao3 ma5")
    ]
}

private struct ReadingScore: Encodable {
    private(set) var syllables = 0, missing = 0, modelSelections = 0
    private(set) var readingErrors = 0, toneErrors = 0
    private(set) var readingErrorRate = 0.0, toneErrorRate = 0.0

    mutating func add(gold: String, result: String?, model: Bool = false) {
        syllables += 1
        if result == nil { missing += 1 }
        if model { modelSelections += 1 }
        if result != gold { readingErrors += 1 }
        if result?.last != gold.last { toneErrors += 1 }
        readingErrorRate = Double(readingErrors) / Double(syllables)
        toneErrorRate = Double(toneErrors) / Double(syllables)
    }
}

private struct TaiwanTake: Codable {
    let id: UUID
    let line: Int
    let category, requestedEngine, provider: String
    let firstRequest: Bool
    let ttfaSeconds, generatedSeconds, audioSeconds, rtf: Double
    let chunks: Int
    // A virtual zero-buffer player starts when the first PCM arrives.
    let bufferDeficitSeconds: Double
    let startBytes, sampledPeakBytes: UInt64
    let worstThermalState: Int
    let lowPower: Bool
}

private struct TaiwanRun: Codable {
    struct Summary: Codable {
        let firstPCM, rtf: TuningSummary?
        let aggregateRTF: Double
        let sampledPeakBytes: UInt64
    }
    let id: UUID
    let simulator: Bool
    let system: String
    var exclusions: [String: [Int]] = [:]
    var takes: [TaiwanTake] = []
    var matchingWarmCases: [String: Summary] = [:]

    // Compare the same warm utterances. Fallback audio is recorded but cannot
    // be counted as a successful run of the requested model.
    mutating func summarize(_ engines: [String]) {
        let warm = takes.filter { !$0.firstRequest && $0.requestedEngine == $0.provider }
        let common = Dictionary(grouping: warm, by: \.line).filter {
            Set($0.value.map(\.provider)) == Set(engines)
        }.keys
        for engine in engines {
            let rows = warm.filter { $0.provider == engine && common.contains($0.line) }
            guard !rows.isEmpty else { continue }
            let audio = rows.reduce(0) { $0 + $1.audioSeconds }
            let generated = rows.reduce(0) { $0 + $1.generatedSeconds }
            matchingWarmCases[engine] = Summary(firstPCM: TuningAnalysis.summary(rows.map(\.ttfaSeconds)),
                                                rtf: TuningAnalysis.summary(rows.map(\.rtf)),
                                                aggregateRTF: generated / audio,
                                                sampledPeakBytes: rows.map(\.sampledPeakBytes).max() ?? 0)
        }
    }
}

private struct TaiwanPair: Codable {
    let id: UUID
    let a, b: UUID
}

private enum TaiwanFailure: Error { case missingAudio, invalidReview, invalidMeasurement }

/// TAIWAN_TTS_BENCHMARK=1 renders fixed synthetic prompts without playback.
/// TAIWAN_TTS_ZONOS=1 includes the expressive path. TAIWAN_TTS_BLIND=1
/// explicitly retains randomized A/B WAVs in the local listener directory.
/// Only aggregate metrics and synthetic fixture IDs enter XCTest attachments.
@MainActor final class TaiwanVoiceBenchmarkTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private let root = URL.cachesDirectory.appendingPathComponent("TaiwanVoiceBenchmark", isDirectory: true)
    private let signposts = OSSignposter(subsystem: "Veloxity", category: "TaiwanVoiceBenchmark")
    private let dna = VoiceDNA(identity: "Dot", personality: .init(neuralVoice: 0), genome: nil)

    private func attach<T: Encodable>(_ value: T, _ name: String) throws {
        let item = XCTAttachment(data: try JSONEncoder().encode(value), uniformTypeIdentifier: "public.json")
        item.name = name + ".json"
        item.lifetime = .keepAlways
        add(item)
    }

    func testMissingAndWrongReadingCountAgainstEveryGoldSyllable() {
        var score = ReadingScore()
        score.add(gold: "yin2", result: "yin2")
        score.add(gold: "hang2", result: "xing2")
        score.add(gold: "bu2", result: "bu4")
        score.add(gold: "ma5", result: nil)
        XCTAssertEqual(score.toneErrorRate, 0.5)
        XCTAssertEqual(score.readingErrorRate, 0.75)
        XCTAssertEqual(score.missing, 1)
    }

    func testFrontendReadingAndToneComparison() throws {
        let words = try XCTUnwrap(Bundle.main.url(forResource: "mcbopomofo", withExtension: "tsv", subdirectory: "Mandarin"))
        let singles = try XCTUnwrap(Bundle.main.url(forResource: "MONOPHONIC_CHARS", withExtension: "txt", subdirectory: "Mandarin"))
        let regional = MandarinSpeechFrontend(lexiconURL: nil, predict: { _, _ in [:] })
        let dictionary = MandarinSpeechFrontend(lexiconURL: words, monophonesURL: singles, predict: { _, _ in [:] })
        var reports = [String: [String: ReadingScore]]()
        XCTAssertEqual(Set(TaiwanLine.corpus.map(\.topic)), Set(TaiwanLine.Topic.allCases))
        for line in TaiwanLine.streaming {
            let hanCount = line.text.unicodeScalars.filter { $0.properties.isIdeographic }.count
            XCTAssertEqual(hanCount, line.gold.count, line.text)
            for sound in line.gold { XCTAssertNotNil(MandarinSpeechFrontend.zhuyin(sound), sound) }
        }
        for (name, front) in [("regionalAndRules", regional), ("lexiconAndRules", dictionary),
                              ("configured", MandarinSpeechFrontend.shared)] {
            var scores = [String: ReadingScore]()
            for line in TaiwanLine.streaming {
                let readings = front.readings(line.text)
                XCTAssertEqual(readings.map(\.text).joined(), line.text)
                let han = readings.filter { $0.text.unicodeScalars.first?.properties.isIdeographic == true }
                XCTAssertEqual(han.count, line.gold.count, line.text)
                for (i, sound) in line.gold.enumerated() {
                    let reading = han.indices.contains(i) ? han[i] : nil
                    if sound != reading?.pinyin {
                        print("TAIWAN_MISMATCH", name, line.topic.rawValue, i, reading?.text ?? "_",
                              sound, reading?.pinyin ?? "_")
                    }
                    for key in ["all", line.topic.rawValue] {
                        scores[key, default: .init()].add(gold: sound, result: reading?.pinyin, model: reading?.source == .model)
                    }
                }
            }
            reports[name] = scores
            let all = try XCTUnwrap(scores["all"])
            print("TAIWAN_PRE_SYNTHESIS", name, "syllables", all.syllables, "reading_errors", all.readingErrors,
                  "tone_errors", all.toneErrors, "model_selections", all.modelSelections)
        }
        try attach(reports, "taiwan-pre-synthesis-pronunciation")
    }

    private func render(_ line: TaiwanLine, index: Int, first: Bool, voice: any SpeechSynthesizing,
                        name: String, continuity: SpeechContinuity, output: URL?) async throws -> TaiwanTake {
        let id = UUID()
        let snapshot = MemoryGovernor.shared.snapshot()
        let monitor = Task.detached(priority: .utility) {
            var peak = snapshot.physicalFootprintBytes
            var thermal = snapshot.thermalState.rawValue
            while !Task.isCancelled {
                let point = MemoryGovernor.shared.snapshot()
                peak = max(peak, point.physicalFootprintBytes)
                thermal = max(thermal, point.thermalState.rawValue)
                do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
            }
            return (peak, thermal)
        }
        defer { monitor.cancel() }
        var context = SpeechContext(emotion: line.emotion)
        context.continuity = continuity
        if name == "zonos" { context.quality = .expressive }
        let token = signposts.beginInterval("TaiwanTTS", id: signposts.makeSignpostID(),
                                            "\(id.uuidString, privacy: .public) \(name, privacy: .public)")
        var ended = false
        defer { if !ended { signposts.endInterval("TaiwanTTS", token) } }
        let clock = ProcessInfo.processInfo
        let start = clock.systemUptime
        var onset: Double?, ready = 0.0, deficit = 0.0, frames = 0, chunks = 0
        var providers = Set<String>(), audible = false
        var pcm = Data()
        for try await chunk in voice.stream(line.text, language: "zh-TW", dna: dna, speed: 1, context: context) {
            let arrival = clock.systemUptime - start
            guard !chunk.samples.isEmpty else { throw TaiwanFailure.missingAudio }
            if onset == nil { onset = arrival } else { deficit += max(0, arrival - ready) }
            ready = max(ready, arrival) + Double(chunk.samples.count) / Double(SpeechChunk.sampleRate)
            frames += chunk.samples.count
            chunks += 1
            providers.insert(String(describing: chunk.provider))
            if !audible { audible = chunk.samples.contains { $0.magnitude > 100 } }
            if output != nil { chunk.samples.withUnsafeBytes { pcm.append(contentsOf: $0) } }
        }
        let elapsed = clock.systemUptime - start
        signposts.endInterval("TaiwanTTS", token)
        ended = true
        monitor.cancel()
        let measured = await monitor.value
        let last = MemoryGovernor.shared.snapshot()
        guard let onset, audible else { throw TaiwanFailure.missingAudio }
        if index == TaiwanLine.streaming.count - 1 { XCTAssertGreaterThan(chunks, 1) }
        if let output { try wav(pcm).write(to: output.appendingPathComponent(id.uuidString + ".wav"), options: .atomic) }
        let seconds = Double(frames) / Double(SpeechChunk.sampleRate)
        return TaiwanTake(id: id, line: index, category: line.topic.rawValue, requestedEngine: name,
                          provider: providers.sorted().joined(separator: "+"), firstRequest: first,
                          ttfaSeconds: onset, generatedSeconds: elapsed, audioSeconds: seconds, rtf: elapsed / seconds,
                          chunks: chunks, bufferDeficitSeconds: deficit, startBytes: snapshot.physicalFootprintBytes,
                          sampledPeakBytes: max(measured.0, last.physicalFootprintBytes),
                          worstThermalState: max(measured.1, last.thermalState.rawValue),
                          lowPower: snapshot.lowPowerMode || last.lowPowerMode)
    }

    private func unload() async {
        await NeuralVoice.shared.unloadNow()
        await PrimeTTS.shared.unloadNow()
        ExpressiveVoice.shared.unload(interrupt: true)
        MandarinG2PW.shared.unload()
    }

    func testTaiwanVoiceStreamingBenchmark() async throws {
        guard env["TAIWAN_TTS_BENCHMARK"] == "1" else { throw XCTSkip("Opt-in Taiwan Mandarin TTS benchmark") }
        #if targetEnvironment(simulator)
        let simulator = true
        #else
        let simulator = false
        #endif
        var engines: [(String, any SpeechSynthesizing)] = [("kokoro", NeuralVoice.shared)]
        if PrimeTTS.isInstalled { engines.append(("primeTTS", PrimeTTS.shared)) }
        if env["TAIWAN_TTS_ZONOS"] == "1" { engines.append(("zonos", ExpressiveVoice.shared)) }
        let blind = env["TAIWAN_TTS_BLIND"] == "1"
        if blind && engines.count < 2 { throw XCTSkip("Two installed voices required for blind pairs") }
        let disk = FileManager.default
        var run = TaiwanRun(id: UUID(), simulator: simulator, system: ProcessInfo.processInfo.operatingSystemVersionString)
        let folder = root.appendingPathComponent(run.id.uuidString, isDirectory: true)
        try disk.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appendingPathComponent("staging", isDirectory: true)
        if blind { try disk.createDirectory(at: staging, withIntermediateDirectories: true) }
        defer { if blind { try? disk.removeItem(at: staging) } }
        executionTimeAllowance = 900
        let lines = TaiwanLine.streaming
        for (name, voice) in engines {
            await unload()
            let dialogue = SpeechContinuity()
            var first = true
            do {
                for (i, line) in lines.enumerated() {
                    if name == "primeTTS" && !PrimeTTS.isSupported(line.text, language: "zh-TW") {
                        run.exclusions[name, default: []].append(i)
                        continue
                    }
                    let row = try await render(line, index: i, first: first, voice: voice, name: name,
                                               continuity: line.topic == .dialogue ? dialogue : .init(),
                                               output: blind ? staging : nil)
                    run.takes.append(row)
                    first = false
                }
                XCTAssertTrue(run.takes.contains { $0.provider == name && $0.requestedEngine == name },
                              "No native audio from \(name). Fallback excluded from comparisons.")
            } catch {
                await unload()
                try attach(run, "taiwan-tts-incomplete")
                throw error
            }
        }
        await unload()
        run.summarize(engines.map { $0.0 })
        for (name, summary) in run.matchingWarmCases {
            print("TAIWAN_TTS", name, "warm_cases", summary.firstPCM?.count ?? 0,
                  "ttfa_median_s", summary.firstPCM?.median ?? 0, "rtf", summary.aggregateRTF,
                  "peak_bytes", summary.sampledPeakBytes)
        }
        XCTAssertFalse(run.matchingWarmCases.isEmpty)
        try JSONEncoder().encode(run).write(to: folder.appendingPathComponent("run.json"), options: .atomic)
        try attach(run, "taiwan-tts")
        if blind { try exportPairs(run: run, folder: folder, staging: staging) }
        print("TAIWAN_TTS_RUN", run.id.uuidString)
    }

    // No audio metadata, file names or directory names identify the engine.
    private func wav(_ pcm: Data) -> Data {
        var result = Data("RIFF".utf8)
        func write<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { result.append(contentsOf: $0) }
        }
        write(UInt32(36 + pcm.count))
        result.append(contentsOf: "WAVEfmt ".utf8)
        write(UInt32(16))
        write(UInt16(1))
        write(UInt16(1))
        write(UInt32(SpeechChunk.sampleRate))
        write(UInt32(2 * SpeechChunk.sampleRate))
        write(UInt16(2))
        write(UInt16(16))
        result.append(contentsOf: "data".utf8)
        write(UInt32(pcm.count))
        result.append(pcm)
        return result
    }

    private func exportPairs(run: TaiwanRun, folder: URL, staging: URL) throws {
        let listeners = folder.appendingPathComponent("listeners", isDirectory: true)
        let disk = FileManager.default
        try disk.createDirectory(at: listeners, withIntermediateDirectories: true)
        let eligible = run.takes.filter { $0.provider == $0.requestedEngine }
        struct Prompt: Encodable { let pair: UUID, text: String, emotion: String? }
        var pairs = [TaiwanPair](), prompts = [Prompt]()
        var referenceFirst = [String: Bool]()
        for rows in Dictionary(grouping: eligible, by: \.line).values {
            guard let reference = rows.first(where: { $0.provider == "kokoro" }) else { continue }
            for other in rows where other.provider != reference.provider {
                let first = referenceFirst[other.provider] ?? Bool.random()
                referenceFirst[other.provider] = !first
                let (a, b) = first ? (reference, other) : (other, reference)
                let pair = TaiwanPair(id: UUID(), a: a.id, b: b.id)
                for (side, row) in [("A", a), ("B", b)] {
                    let source = staging.appendingPathComponent(row.id.uuidString + ".wav")
                    let target = listeners.appendingPathComponent(pair.id.uuidString + "-" + side + ".wav")
                    // Strip the original generation timestamp as well.
                    try Data(contentsOf: source).write(to: target, options: .atomic)
                }
                pairs.append(pair)
                let line = TaiwanLine.streaming[a.line]
                prompts.append(Prompt(pair: pair.id, text: line.text, emotion: line.emotion))
            }
        }
        XCTAssertFalse(pairs.isEmpty)
        try JSONEncoder().encode(pairs).write(to: folder.appendingPathComponent("private-key.json"), options: .atomic)
        try JSONEncoder().encode(prompts.shuffled()).write(to: listeners.appendingPathComponent("prompts.json"), options: .atomic)
    }

    // TAIWAN_TTS_SCORE=<run UUID> imports external observations from
    // Library/Caches/TaiwanVoiceBenchmark/<run UUID>/. Share only listeners/.
    // ratings.json: [{"listener":"<anonymous UUID>","pair":"<UUID>","choice":"A"|"B"|"tie"}]
    // Optional tonesA / tonesB are listener transcriptions of the actual audio.
    // Use one tone digit per Han character, 5 for neutral and 0 for a deletion.
    // power.json: [{"take":"<UUID>","joules":number}] measured over the named
    // TaiwanTTS signpost on a physical device. Battery percentages are not watts.
    func testScoreTaiwanListenerAndPowerMeasurements() throws {
        struct Vote: Decodable {
            enum Choice: String, Decodable { case A, B, tie }
            let listener, pair: UUID
            let choice: Choice
            let tonesA, tonesB: String?
        }
        struct Energy: Decodable { let take: UUID, joules: Double }
        struct Score: Encodable {
            var wins = 0, losses = 0, ties = 0, listeners = 0, measuredTakes = 0
            var transcribedSyllables = 0, listenerToneErrors = 0
            var listenerToneErrorRate: Double?
            var joules = 0.0, measuredSeconds = 0.0, measuredAudioSeconds = 0.0
            var meanWatts: Double?, joulesPerAudioSecond: Double?
        }
        guard let raw = env["TAIWAN_TTS_SCORE"] else { throw XCTSkip("Requires real listener votes or power traces") }
        let id = try XCTUnwrap(UUID(uuidString: raw))
        let folder = root.appendingPathComponent(id.uuidString)
        func read<T: Decodable>(_ name: String) throws -> T {
            try JSONDecoder().decode(T.self, from: Data(contentsOf: folder.appendingPathComponent(name)))
        }
        let run: TaiwanRun = try read("run.json")
        XCTAssertEqual(run.id, id)
        let takes = run.takes.filter { $0.provider == $0.requestedEngine }
        var scores = [String: Score]()
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent("ratings.json").path) {
            let pairs: [TaiwanPair] = try read("private-key.json")
            let votes: [Vote] = try read("ratings.json")
            var seen = [UUID: Set<UUID>]()
            var listeners = [String: Set<UUID>]()
            for vote in votes {
                guard seen[vote.listener, default: []].insert(vote.pair).inserted,
                      let pair = pairs.first(where: { $0.id == vote.pair }),
                      let a = takes.first(where: { $0.id == pair.a }),
                      let b = takes.first(where: { $0.id == pair.b }),
                      a.line == b.line, a.provider != b.provider,
                      TaiwanLine.streaming.indices.contains(a.line) else { throw TaiwanFailure.invalidReview }
                for (take, tones) in [(a, vote.tonesA), (b, vote.tonesB)] {
                    listeners[take.provider, default: []].insert(vote.listener)
                    guard let tones else { continue }
                    let gold = TaiwanLine.streaming[take.line].gold
                    guard tones.count == gold.count, tones.allSatisfy({ "012345".contains($0) }) else {
                        throw TaiwanFailure.invalidReview
                    }
                    var score = scores[take.provider, default: .init()]
                    score.transcribedSyllables += gold.count
                    score.listenerToneErrors += zip(gold, tones).filter { $0.0.last != $0.1 }.count
                    score.listenerToneErrorRate = Double(score.listenerToneErrors) / Double(score.transcribedSyllables)
                    scores[take.provider] = score
                }
                if vote.choice == .tie {
                    scores[a.provider, default: .init()].ties += 1
                    scores[b.provider, default: .init()].ties += 1
                } else {
                    scores[vote.choice == .A ? a.provider : b.provider, default: .init()].wins += 1
                    scores[vote.choice == .A ? b.provider : a.provider, default: .init()].losses += 1
                }
            }
            for (engine, participants) in listeners { scores[engine]?.listeners = participants.count }
        }
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent("power.json").path) {
            let readings: [Energy] = try read("power.json")
            var seen = Set<UUID>()
            for m in readings {
                guard !run.simulator, seen.insert(m.take).inserted, m.joules > 0, m.joules.isFinite,
                      let take = takes.first(where: { $0.id == m.take }) else { throw TaiwanFailure.invalidMeasurement }
                var score = scores[take.provider, default: .init()]
                score.measuredTakes += 1
                score.joules += m.joules
                score.measuredSeconds += take.generatedSeconds
                score.measuredAudioSeconds += take.audioSeconds
                score.meanWatts = score.joules / score.measuredSeconds
                score.joulesPerAudioSecond = score.joules / score.measuredAudioSeconds
                scores[take.provider] = score
            }
        }
        XCTAssertFalse(scores.isEmpty, "Supply votes or power measurements for this run")
        try attach(scores, "taiwan-external-observations")
    }
}
