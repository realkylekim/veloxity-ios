import XCTest
@testable import Veloxity

final class SpeechAlignerTests: XCTestCase {
    /// Set by TEST_RUNNER_ALIGNMENT_PARITY to a folder holding audio and the
    /// segments train_alignment.py found in it.
    func testMatchesTheTrainedReference() throws {
        guard let path = ProcessInfo.processInfo.environment["ALIGNMENT_PARITY"], !path.isEmpty else { throw XCTSkip("Parity audio is opt-in") }
        struct Item: Decodable { let file: String; let phones: [String]; let segments: [[Double]]; let units: [String] }
        let folder = URL(fileURLWithPath: path), aligner = try XCTUnwrap(SpeechAligner.bundled)
        let items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: folder.appendingPathComponent("parity.json")))
        for item in items {
            let data = try Data(contentsOf: folder.appendingPathComponent(item.file))
            let pcm = data.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
            let units = SpeechAligner.units(item.phones)
            XCTAssertEqual(units, item.units)
            let clock = ContinuousClock.now
            let found = aligner.align(units, cepstra: aligner.cepstra(pcm), final: true).filter { $0.phone != "sil" }
            print("align", item.file, pcm.count / 24, "ms audio in", clock.duration(to: .now))
            XCTAssertEqual(found.count, item.segments.count)
            for (a, b) in zip(found, item.segments) { XCTAssertEqual(a.start, b[0], accuracy: 0.0101, "\(item.file) \(a.phone)") }
        }
    }

    func testStressAndToneJoinTheirVowel() {
        XCTAssertEqual(SpeechAligner.units(["", "h", "ˈ", "I", " ", ",", "ㄇ", "ㄚ", "1", ""]), ["sil", "h", "I", "sil", "ㄇ", "ㄚ", "sil"])
    }

    func testLipsStayWithTheVowelThroughTongueConsonants() throws {
        let track = try XCTUnwrap(YunaVisemeTrack(timed: [("ɑ", 0, 0.2), ("d", 0.2, 0.3), ("ɑ", 0.3, 0.5), ("p", 0.5, 0.6), ("u", 0.6, 0.8)]))
        XCTAssertGreaterThan(track.sample(at: 0.25)["V_Open"] ?? 0, 0.25)
        XCTAssertGreaterThan(track.sample(at: 0.55)["V_Explosive"] ?? 0, 0.95)
        XCTAssertGreaterThan(track.sample(at: 0.7)["V_Tight_O"] ?? 0, 0.7)
        XCTAssertEqual(track.sample(at: 0.7)["V_Open"] ?? 0, 0, accuracy: 0.01)
    }

    func testAnAudibleClosureSealsWhateverEarlierLayersAsked() {
        var lips = LipArticulation()
        for _ in 0..<20 {
            var morphs: [String: Float] = ["V_Open": 0.8, "Mouth_Lower_Down_L": 0.6, "Mouth_Corner_Pull_L": 0.5, "Brow_Down_L": 0.4]
            lips.compose(["V_Explosive": 1], effort: 1.2, dt: 1.0 / 60, into: &morphs)
            if lips.weight > 0.99 {
                XCTAssertLessThan(morphs["V_Open"]!, 0.02)
                XCTAssertEqual(morphs["V_Explosive"]!, 1, accuracy: 0.02)
                XCTAssertGreaterThan(morphs["Mouth_Corner_Pull_L"]!, 0.3)
                XCTAssertEqual(morphs["Brow_Down_L"]!, 0.4)
            }
        }
        XCTAssertGreaterThan(lips.weight, 0.99)
        var quiet: [String: Float] = [:]
        for _ in 0..<60 { quiet = ["V_Open": 0.2]; lips.compose(nil, effort: 1, dt: 1.0 / 60, into: &quiet) }
        XCTAssertEqual(quiet["V_Open"]!, 0.2, accuracy: 0.01)
    }
}

@MainActor final class CompanionLipSyncTests: XCTestCase {
    private func chunk(_ text: String, samples: Int, continuation: Bool = false, ends: Bool) -> SpeechChunk {
        var chunk = SpeechChunk(text: text, language: "en-US", approximate: false, prosody: SpeechProsody(text: text, dna: .init(identity: "lips", personality: nil, genome: nil), speed: 1, context: .init(), final: true),
            waveform: (0..<samples).map { Int16(9_000 * sin(Double($0) * 0.05)) }, tokens: [], durations: [])!
        chunk.continuation = continuation; chunk.endsPhrase = ends
        return chunk
    }

    func testLateAlignmentCannotReachTheNextTurn() async throws {
        let sync = CompanionLipSync()
        let old = chunk("Mama moved more mops", samples: 48_000, ends: true)
        sync.append(old, pcm: old.samples.map { Float($0) / 32768 }, at: 0)
        sync.reset()
        XCTAssertNil(sync.sample(at: 0.5))
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertNil(sync.sample(at: 0.5), "An alignment from the interrupted turn arrived")
        let next = chunk("Hello there", samples: 24_000, ends: true)
        sync.append(next, pcm: next.samples.map { Float($0) / 32768 }, at: 0)
        let end = ContinuousClock.now + .seconds(5)
        while sync.sample(at: 0.3) == nil, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(sync.sample(at: 0.3))
    }

    func testEveryScriptYieldsPhones() async throws {
        for (text, language) in [("今天開了三個 meeting，好累。", "zh-TW"), ("I told her 晚安 already.", "en-US"), ("ありがとう", "ja-JP"), ("고마워요", "ko-KR")] {
            let sync = CompanionLipSync()
            let part = SpeechChunk(text: text, language: language, approximate: false, prosody: SpeechProsody(text: text, dna: .init(identity: "lips", personality: nil, genome: nil), speed: 1, context: .init(), final: true),
                waveform: (0..<36_000).map { Int16(9_000 * sin(Double($0) * 0.05)) }, tokens: [], durations: [])!
            sync.append(part, pcm: part.samples.map { Float($0) / 32768 }, at: 0)
            let end = ContinuousClock.now + .seconds(5)
            while sync.sample(at: 0.4) == nil, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNotNil(sync.sample(at: 0.4), text)
        }
    }
}
