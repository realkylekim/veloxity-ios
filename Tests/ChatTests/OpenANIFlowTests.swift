import XCTest
@testable import Veloxity

final class OpenANIFlowTests: XCTestCase {
    func testEulerUsesSamePointForBothGuidancePasses() throws {
        var calls: [Float] = []
        let x = try OpenANIFlow.integrate(noise: [0], audio: true, style: true) { x, t, pass in
            calls.append(t)
            return [x[0] + (pass == .conditioned ? 2 : pass == .free ? 0 : 1)]
        }
        XCTAssertEqual(calls, [0,0,0,0.25,0.25,0.25,0.5,0.5,0.5,0.75,0.75,0.75])
        // dx/dt = x + 4 after audio then style guidance.
        XCTAssertEqual(x[0], 4 * (pow(Float(1.25), 4) - 1), accuracy: 1e-5)
    }

    func testEulerRejectsNonfiniteOrWrongSizedVelocity() {
        for invalid: [Float] in [[.nan], [], [1,2]] {
            XCTAssertThrowsError(try OpenANIFlow.integrate(noise: [0], audio: false, style: false) { _,_,_ in invalid })
        }
    }

    func testSteeringHysteresisAndLocalHeading() {
        var steering = OpenANISteering()
        XCTAssertEqual(steering.command([0.68, 0, 0]), [0, 0, 0, 0, 0])
        let result = steering.command([1, 0, .pi/2])
        XCTAssertEqual(result[0], 0, accuracy: 0.00001)
        XCTAssertEqual(result[1], -2 / 2.4, accuracy: 0.00001)
        XCTAssertEqual(result[2], -0.681, accuracy: 0.00001)
        XCTAssertEqual(steering.command([0.61, 0, .pi/9]).suffix(2), [1, 1])
        XCTAssertEqual(steering.command([0.59, 0, .pi/18]).suffix(2), [0, 0])
    }

    func testGeneratedNoiseIsRepeatableAndFinite() {
        var a = OpenANINoise(seed: 120), b = OpenANINoise(seed: 120)
        let first = a.normal(624)
        XCTAssertEqual(first, b.normal(624))
        XCTAssertNotEqual(first, a.normal(624))
        XCTAssertTrue(first.allSatisfy(\.isFinite))
    }
}

extension OpenANIFlowTests {
    func testPurposeIsValidatedAndNeverSpoken() throws {
        let line = try XCTUnwrap(YunaDialogue.parse(#"{"purpose":"support","speech":"I am listening.","confidence":0.9,"intensity":0.2,"salience":0.8}"#))
        XCTAssertEqual(line.speech, "I am listening.")
        XCTAssertEqual(line.emotionIntent.phrase, .support)
        let malformed = try XCTUnwrap(YunaDialogue.parse(#"{"purpose":"turnLeft","speech":"I am listening."}"#))
        XCTAssertNotEqual(malformed.emotionIntent.phrase, .support)
        XCTAssertNil(YunaDialogue.parse("purpose: joke\nspeech: Test"))
    }

    func testConditionUsesCommandIDAndCancelsAtBoundary() {
        var c = MotionContext(style: .lively)
        var direction = OpenANIDirection()
        c.cue([.wave])
        direction.observe(c, intent: nil, mode: "speaking", dt: 0.03, frame: 29)
        XCTAssertEqual(direction.condition(at: 30, names: ["wave","wave-high"]).id, 0)
        direction.observe(c, intent: nil, mode: "speaking", dt: 0.03, frame: 30, command: .wave)
        XCTAssertEqual(direction.style, 18)
        let cmd = direction.condition(at: 18, names: ["wave","wave-high"])
        XCTAssertEqual(cmd.id, 2)
        XCTAssertEqual(cmd.cue, [-0.1,0.6])
        c.affection = .boundary
        direction.observe(c, intent: nil, mode: "listening", dt: 0.03, frame: 31)
        XCTAssertEqual(direction.style, 54)
        XCTAssertEqual(direction.condition(at: 32, names: ["wave","wave-high"]).id, 0)
    }

    @MainActor func testNoPackNeverYieldsGeneratedFrames() {
        let session = OpenANIPerformance(resources: nil)
        session.append([0.01, -0.01], sampleRate: 24000, endsPhrase: true)
        let pose = session.advance(dt: 0.016, playback: 0, phase: "speaking", context: .init(),
            intent: nil, garment: OpenANIGarment().values, active: true)
        XCTAssertNil(pose)
        XCTAssertEqual(session.generatedWindows, 0)
        XCTAssertFalse(session.generatedVoice)
    }

    @MainActor func testInstalledOpenANIPackRunsBothFlowsAndCancels() async throws {
        let url = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets/OpenANI/metadata.json"))
        let info = try JSONDecoder().decode(OpenANIMetadata.self, from: Data(contentsOf: url))
        try info.validate()
        XCTAssertEqual(info.bodyStyles, 84)
        XCTAssertEqual(info.faceChannels, OpenANIFace.channels)
        let session = OpenANIPerformance()
        let pcm = (0..<32000).map { Float(0.25 * sin(Double($0) * 0.0576)) }
        session.append(pcm, sampleRate: 24000, endsPhrase: true)
        func sample(_ time: Double?) -> OpenANIPose? {
            session.advance(dt: 1/60, playback: time, phase: time == nil ? "listening" : "speaking",
                context: .init(style: .lively), intent: nil, garment: OpenANIGarment().values, active: true)
        }
        let limit = ContinuousClock.now + .seconds(30)
        repeat {
            _ = sample(0)
            try await Task.sleep(for: .milliseconds(15))
        } while !session.generatedVoice && ContinuousClock.now < limit
        let pose = try XCTUnwrap(sample(0.1))
        XCTAssertEqual(pose.local.count, 61)
        XCTAssertEqual(pose.face.count, 52)
        XCTAssertTrue(pose.face.contains { $0 > 0 })
        session.endSpeech(interrupted: true)
        _ = sample(nil)
        XCTAssertFalse(session.generatedVoice)
    }
}

/// Scheduler fixture. Deliberately completes a cancelled job, as a Core ML
/// prediction can finish after the render owner has moved to the next turn.
private actor SuspendedWindowFixture: OpenANIInference {
    private var blocked: CheckedContinuation<Void, Never>?
    private(set) var commands: [Int] = []
    var waiting: Bool { blocked != nil }

    func releaseFirst() {
        blocked?.resume()
        blocked = nil
    }

    private var frame: [Float] {
        [0,0,0,0.93] + Array(repeating: [Float(1),0,0,0,1,0], count: 61).flatMap { $0 }
    }

    func load(_ folder: URL) -> OpenANIMetadata {
        OpenANIMetadata(version: 1, rest: Array(repeating: frame, count: 4).flatMap { $0 },
            offsets: .init(repeating: 0, count: 183), faceMean: .init(repeating: 0, count: 52),
            faceStd: .init(repeating: 1, count: 52), bodyStyles: 84, faceStyles: 84,
            gestures: ["wave"], faceChannels: OpenANIFace.channels,
            bodyMelMean: 0, bodyMelStd: 1, faceMelMean: 0, faceMelStd: 1)
    }

    func generate(_ request: OpenANIRequest, audio: OpenANIAudioBuffer) async -> OpenANIResult {
        commands.append(request.gesture)
        let first = commands.count == 1
        let window = audio.window(firstFrame: request.voiceFrame ?? 0)
        if first { await withCheckedContinuation { blocked = $0 } }
        let face: [Float] = (0..<12).flatMap { t in
            Array(repeating: first ? Float(0.95) : Float(t) * 0.05, count: 52)
        }
        return OpenANIResult(body: Array(repeating: frame, count: 12).flatMap { $0 }, face: face,
            voiced: window.faceActive, complete: window.complete, available: window.availableFrames)
    }
}

extension OpenANIFlowTests {
    @MainActor func testWithdrawingGestureWhileFirstPredictionIsPending() async throws {
        let fixture = SuspendedWindowFixture()
        let session = OpenANIPerformance(models: fixture)
        func tick(_ action: MotionAction?) {
            _ = session.advance(dt: 1/60, playback: nil, phase: "idle", context: .init(style: .shy),
                                intent: nil, garment: OpenANIGarment().values, active: true, command: action)
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await fixture.waiting) && ContinuousClock.now < deadline {
            tick(.wave)
            try await Task.sleep(for: .milliseconds(3))
        }
        tick(nil)
        await fixture.releaseFirst()
        while session.generatedWindows == 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(3))
        }
        let commands = await fixture.commands
        XCTAssertEqual(commands, [1, 0])
        XCTAssertEqual(session.generatedWindows, 1)
    }

    @MainActor func testInterruptedWindowCannotReplaceNewPlaybackOrAdvanceDuringUnderrun() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pack = base.appendingPathComponent("CompanionAssets/OpenANI")
        try FileManager.default.createDirectory(at: pack, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try Data("{}".utf8).write(to: pack.appendingPathComponent("metadata.json"))
        let fixture = SuspendedWindowFixture()
        let session = OpenANIPerformance(resources: base, models: fixture)
        let samples = Array(repeating: Float(0.12), count: 800 * 9)
        func read(_ t: Double?) -> OpenANIPose? {
            session.advance(dt: 1/60, playback: t, phase: "speaking", context: .init(),
                            intent: nil, garment: OpenANIGarment().values, active: true)
        }
        session.append(samples, sampleRate: 24000, endsPhrase: false)
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await fixture.waiting) && ContinuousClock.now < deadline {
            _ = read(0)
            try await Task.sleep(for: .milliseconds(3))
        }
        let started = await fixture.waiting
        XCTAssertTrue(started)
        session.endSpeech(interrupted: true)
        session.append(samples, sampleRate: 24000, endsPhrase: true)
        await fixture.releaseFirst()
        while !session.generatedVoice && ContinuousClock.now < deadline {
            _ = read(0)
            try await Task.sleep(for: .milliseconds(3))
        }
        let atHalfFrame = try XCTUnwrap(read(1/60))
        XCTAssertEqual(atHalfFrame.face[0], 0.025, accuracy: 1e-5)
        XCTAssertEqual(session.generatedWindows, 1)
        for _ in 0..<8 { _ = read(nil) }
        XCTAssertNil(read(nil))
        let resumed = try XCTUnwrap(read(2/30))
        XCTAssertEqual(resumed.face[0], 0.1, accuracy: 1e-5)
        XCTAssertEqual(session.generatedWindows, 1)
        session.endSpeech()
    }
}
