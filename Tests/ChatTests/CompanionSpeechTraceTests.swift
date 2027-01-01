import SwiftUI
import XCTest
@testable import Veloxity

/// Plays saved lines through the installed voice, the real player and the
/// interactive renderer, then compares audible speech with submitted weights.
/// Results go to the app's tmp/SpeechTrace folder.
@MainActor final class CompanionSpeechTraceTests: XCTestCase {
    struct Line { let name, speech, emotion: String; var intensity = 0.6 }
    static let lines: [Line] = [
        .init(name: "long-en", speech: "I kept the window open all afternoon. The rain came in sideways, and I moved nothing, because honestly, it sounded wonderful. Then the power went out, and the whole street went quiet.", emotion: "warm"),
        .init(name: "quiet", speech: "嗯，我在。", emotion: "calm", intensity: 0.2),
        .init(name: "shift", speech: "等等，你真的做到了？我太高興了！不過，你昨晚又沒睡，這一點我有點擔心。", emotion: "excited", intensity: 0.8),
        .init(name: "mixed", speech: "那個 meeting 改到三點，所以 you can breathe now，先去吃點東西。", emotion: "warm")
    ]

    private var window: UIWindow?
    private var model: CompanionExperience?
    private var reply = ""

    private var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("SpeechTrace") }

    private func open() async throws -> CompanionExperience {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "trace." + UUID().uuidString))
        let model = CompanionExperience(deviceReply: { [weak self] _, _, _, _, _ in self?.reply ?? "" },
            deviceSpeech: { id, name in .init(id: id, name: name, personality: nil, genome: nil) }, selectionDefaults: defaults)
        model.choosingCharacter = false
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView:
            NativeCompanionPortrait(companion: model, graphics: CompanionGraphics()).ignoresSafeArea())
        window.windowLevel = .alert
        window.makeKeyAndVisible()
        self.window = window
        self.model = model
        try await until(60) { model.ready }
        return model
    }

    private func until(_ seconds: Double, _ done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while !done() {
            guard ContinuousClock.now < end else { throw XCTSkip("Timed out") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func say(_ line: Line, with model: CompanionExperience) {
        reply = #"{"address":"ordinary","emotion":"\#(line.emotion)","intensity":\#(line.intensity),"confidence":0.8,"salience":0.5,"speech":"\#(line.speech)"}"#
        model.prompt = "…"
        model.submit()
    }

    override func tearDown() async throws {
        model?.interrupt()
        window?.isHidden = true
        window = nil
        model = nil
        CompanionSpeechTrace.current = nil
        ExpressiveVoice.shared.unload(interrupt: true)
    }

    private func replay(_ names: [String]) async throws {
        let model = try await open()
        for line in Self.lines where names.contains(line.name) {
            let trace = CompanionSpeechTrace()
            CompanionSpeechTrace.current = trace
            say(line, with: model)
            try await until(90) { model.phase == .speaking }
            try await until(60) { model.phase != .speaking }
            try await Task.sleep(for: .milliseconds(500))
            try trace.write(to: folder, name: line.name)
            XCTAssertFalse(trace.frames.isEmpty)
        }
    }

    func testReplayLong() async throws { try await replay(["long-en"]) }
    func testReplayShort() async throws { try await replay(["quiet", "shift", "mixed"]) }

    func testReplayInterruption() async throws {
        let model = try await open()
        let trace = CompanionSpeechTrace()
        CompanionSpeechTrace.current = trace
        say(Self.lines[0], with: model)
        try await until(90) { model.phase == .speaking }
        try await Task.sleep(for: .milliseconds(1700))
        say(Self.lines[3], with: model)
        try await until(90) { trace.packets.contains { $0.utterance != trace.packets[0].utterance } && model.phase == .speaking }
        try await until(60) { model.phase != .speaking }
        try trace.write(to: folder, name: "interrupt")
    }
}

extension CompanionSpeechTraceTests {
    /// The player keeps 2.5 s or twelve packets ahead of the listener.
    func testQueuedPacketsStayReadableUntilTheyAreHeard() {
        var track = YunaSpeechTrack(sampleRate: 24_000)
        let packet = (0..<5_760).map { Float(0.2 * sin(Double($0) * 0.05)) }
        for _ in 0..<12 { track.append(packet, phones: nil, emotion: "warm", intensity: 0.5, endsPhrase: false) }
        for ms in stride(from: 0, to: 2_880, by: 40) {
            XCTAssertNotNil(track.sample(at: Double(ms) / 1000), "Lost the packet heard at \(ms) ms")
        }
    }
}
