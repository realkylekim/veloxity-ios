import AVFoundation
import XCTest
@testable import Veloxity

final class VoiceTurnTests: XCTestCase {
    func testEarlyClausesKeepNumbersAndCompleteWordsTogether() {
        var segments = SpokenSegments()
        let first = "I'd estimate 12,500.75 items, "
        XCTAssertEqual(segments.take(first, final: false), ["I'd estimate 12,500.75 items,"])
        XCTAssertTrue(segments.take(first + "and another 3.", final: false).isEmpty)
        let final = first + "and another 3.14 units."
        XCTAssertEqual(segments.take(final, final: true), ["and another 3.14 units."])
        XCTAssertEqual(segments.consumed, final)
        XCTAssertTrue(segments.take(final, final: true).isEmpty)
    }

    func testMixedScriptStreamsWithoutOmissions() {
        var segments = SpokenSegments()
        let message = "我先說今天的重點，接下來要確認 Swift 和 Wi-Fi 的發音。How are you? 很好！"
        var snapshot = ""
        var spoken: [String] = []
        for c in message {
            snapshot.append(c)
            spoken += segments.take(snapshot, final: false)
        }
        spoken += segments.take(snapshot, final: true)
        XCTAssertEqual(spoken.first, "我先說今天的重點，")
        XCTAssertEqual(spoken.joined().filter { !$0.isWhitespace }, message.filter { !$0.isWhitespace })
        XCTAssertEqual(segments.consumed, message)
    }

    func testRevisedSnapshotKeepsStableSentenceAndNewTail() {
        var segments = SpokenSegments()
        XCTAssertEqual(segments.take("One. Two. Thr", final: false), ["One.", "Two."])
        XCTAssertTrue(segments.take("One. Revised. Thre", final: false).isEmpty)
        XCTAssertEqual(segments.take("One. Revised. Three.", final: true), ["Revised.", "Three."])
    }

    func testInterruptionPairsDelayedWordsWithSpeechAndRejectsEchoes() {
        var gate = VoiceInterruption()
        gate.playing("The weather looks fantastic today.")
        gate.partial = "等一下"
        XCTAssertFalse(gate.allowsInterruption(echoCancelled: true, elapsed: 1, at: 1))
        var audio = AudioIntelligenceContext.unknown
        audio.snrDB = 20
        audio.recentSpeech = 0.25
        gate.observe(audio, at: 1)
        XCTAssertFalse(gate.allowsInterruption(echoCancelled: false, elapsed: 1, at: 1))
        XCTAssertFalse(gate.allowsInterruption(echoCancelled: true, elapsed: 0.1, at: 1))
        XCTAssertTrue(gate.allowsInterruption(echoCancelled: true, elapsed: 2, at: 2))
        XCTAssertFalse(gate.allowsInterruption(echoCancelled: true, elapsed: 4, at: 4))
        gate.partial = "weather looks fantastic"
        XCTAssertFalse(gate.allowsInterruption(echoCancelled: true, elapsed: 2, at: 2))
        gate.partial = "weather looks fantastik"
        XCTAssertFalse(gate.allowsInterruption(echoCancelled: true, elapsed: 2, at: 2))
    }

    func testHesitationKeepsMicrophoneOpenLongerThanCompletedQuestion() {
        var gate = VoiceEndpoint()
        gate.heard("因為", at: 1)
        XCTAssertFalse(gate.shouldFinish(level: 0, transcript: "因為", at: 2.6))
        gate.heard("是不是這樣？", at: 3)
        XCTAssertTrue(gate.shouldFinish(level: 0, transcript: "是不是這樣？", at: 4))
    }
}

extension VoiceTurnTests {
    @MainActor func testReusedMicrophoneBuffersAreDrainedBeforeFinalizingBothConsumers() async throws {
        let final = expectation(description: "A single decoded voice turn")
        final.assertForOverFulfill = true
        let stream = WhisperStream(decoder: { _, _, _, _ in .init(text: "說完了。") }) { event in
            if event.isFinal {
                XCTAssertNil(event.failure)
                XCTAssertEqual(event.text, "說完了。")
                final.fulfill()
            }
        }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let input = try XCTUnwrap(VoiceTurnInput(format: format, apple: nil, whisper: stream))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
        buffer.frameLength = buffer.frameCapacity
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        // Reuse exactly one 20 ms buffer as the tap does, ending with one second of silence.
        for i in 0..<100 {
            for j in 0..<Int(buffer.frameLength) {
                let t = Double(i) / 50 + Double(j) / 48_000
                channel[j] = i >= 50 ? 0 : Float(0.25 * sin(t * 2 * .pi * 180))
            }
            input.append(buffer)
        }
        input.finish()
        await fulfillment(of: [final], timeout: 5)
        let result = input.analysis.snapshot(transcript: "說完了。")
        XCTAssertEqual(result.speechDuration, 0.96, accuracy: 0.06)
        XCTAssertEqual(result.silence, 1, accuracy: 0.06)
        XCTAssertTrue(result.shouldFinish)
    }
}

extension VoiceTurnTests {
    @MainActor func testPrivateVoiceHandoffSeparatesRoutesCharactersAndDots() {
        let memory = VoiceDialogue()
        memory.append("Question", "Answer", from: .voice, via: .device)
        memory.append("Second", "Reply", from: .avatar("a"), via: .device)
        XCTAssertEqual(memory.turns(for: .voice, via: .device).map(\.content), ["Question","Answer","Second","Reply"])
        XCTAssertEqual(memory.turns(for: .avatar("b"), via: .device).map(\.content), ["Question","Answer"])
        XCTAssertTrue(memory.turns(for: .voice, via: .cloud).isEmpty)
        XCTAssertTrue(memory.turns(for: .dot("a"), via: .device).isEmpty)
        memory.append("Remote", "Only", from: .avatar("a"), via: .provider("1"))
        XCTAssertTrue(memory.turns(for: .voice, via: .provider("2")).isEmpty)
        XCTAssertEqual(memory.turns(for: .voice, via: .provider("1")).count, 2)
        for i in 0..<25 { memory.append("Q\(i)", "A\(i)", from: .voice, via: .device) }
        XCTAssertEqual(memory.turns(for: .voice, via: .device).count, 12)
        XCTAssertEqual(memory.turns(for: .voice, via: .device).last?.content, "A24")
        memory.clear()
        XCTAssertTrue(memory.turns(for: .voice, via: .device).isEmpty)
    }

    @MainActor func testLiveCallCannotLoseItsRouteToAnotherClient() {
        let service = VoiceIntelligenceEngine()
        let call = service.makeSession()
        let other = service.makeSession()
        XCTAssertTrue(call.acquire())
        XCTAssertTrue(call.acquire())
        XCTAssertFalse(other.acquire())
        other.cancel()
        XCTAssertTrue(call.isOwner)
        call.cancel()
        XCTAssertTrue(other.acquire())
        call.cancel()
        XCTAssertTrue(other.isOwner)
        other.cancel()
    }

    @MainActor func testSpeechProfilePreservesIdentityAndTentativeAffect() {
        var audio = AudioIntelligenceContext.unknown
        audio.confidence = 0.76
        audio.emotion = .sad
        let profile = VoiceIntelligenceEngine.Speaker(id: "one", name: "One", personality: nil, genome: nil)
        let context = profile.delivery(question: "How?", audio: audio)
        XCTAssertEqual(context.emotion, "concerned")
        XCTAssertEqual(context.identity, "one")
        XCTAssertEqual(context.audio, audio)
        XCTAssertNil(profile.delivery(question: "", audio: .unknown).emotion)
        XCTAssertEqual(profile.delivery(question: "", audio: audio, emotion: "amused").emotion, "amused")
    }

    @MainActor func testInvalidationAndRouteChangeCannotReuseOldUtterances() {
        let workspace = NativeWorkspace()
        let oldSession = workspace.voiceDialogue
        oldSession.append("Private", "Answer", from: .voice, via: .device)
        workspace.generation = UUID()
        XCTAssertTrue(oldSession.turns(for: .voice, via: .device).isEmpty)
        let next = workspace.voiceDialogue
        XCTAssertFalse(oldSession === next)
        XCTAssertTrue(next.turns(for: .voice, via: .device).isEmpty)
        XCTAssertTrue(oldSession.turns(for: .voice, via: .device).isEmpty)
        next.append("Turn", "Answer", from: .voice, via: .cloud)
        workspace.temporary.toggle()
        XCTAssertTrue(next.turns(for: .voice, via: .cloud).isEmpty)
        XCTAssertTrue(workspace.voiceDialogue.turns(for: .voice, via: .cloud).isEmpty)
    }

    @MainActor func testCancelBeforePlaybackDoesNotDispatchStaleResponse() {
        let engine = VoiceIntelligenceEngine()
        let session = engine.makeSession()
        XCTAssertTrue(session.acquire())
        let profile = VoiceIntelligenceEngine.Speaker(id: "demo", name: "Demo", personality: nil, genome: nil)
        session.beginResponse(profile, question: "Test", audio: .unknown, monitor: false)
        var callbacks = 0
        session.onEnd = { callbacks += 1 }
        session.onChunk = { _ in callbacks += 1 }
        session.respond("not yet", final: false)
        XCTAssertFalse(session.speaking)
        session.cancel()
        session.respond("not yet.", final: true)
        XCTAssertFalse(session.isOwner)
        XCTAssertFalse(session.speaking)
        XCTAssertEqual(callbacks, 0)
    }
}

extension VoiceTurnTests {
    @MainActor func testChangingThreadImmediatelyRetiresAttachedClientHistory() {
        let workspace = NativeWorkspace()
        workspace.thread = LocalThread(title: "Original")
        let attached = workspace.voiceDialogue
        attached.append("Only here", "Yes", from: .avatar("a"), via: .device)
        workspace.thread?.title = "Renamed"
        XCTAssertTrue(workspace.voiceDialogue === attached)
        workspace.thread = LocalThread(title: "Another")
        XCTAssertTrue(attached.turns(for: .voice, via: .device).isEmpty)
        XCTAssertFalse(workspace.voiceDialogue === attached)
    }
}

private final class RecordingSpeechProvider: SpeechSynthesizing, @unchecked Sendable {
    private let lock = NSLock()
    private var deliveries: [(String, SpeechContext)] = []
    var requests: [(String, SpeechContext)] { lock.withLock { deliveries } }

    func stream(_ text: String, language: String, dna: VoiceDNA, speed: Float,
                context: SpeechContext) -> AsyncThrowingStream<SpeechChunk, Error> {
        lock.withLock { deliveries.append((text, context)) }
        // Complete without using a speaker or requiring an audio device.
        return AsyncThrowingStream { $0.finish() }
    }
}

extension VoiceTurnTests {
    @MainActor func testClientsShareOneProviderAndEmitEachStableSegmentOnce() async {
        let provider = RecordingSpeechProvider()
        let engine = VoiceIntelligenceEngine(provider: provider)
        let voice = engine.makeSession(), avatar = engine.makeSession()
        var finishes = 0
        var audio = AudioIntelligenceContext.unknown
        audio.confidence = 0.8
        audio.emotion = .sad
        let first = "I'd estimate 12,500.75 items, "
        let last = first + "and another 3.14 units."
        for (index, client) in [voice, avatar].enumerated() {
            let identity = index == 0 ? "voice" : "avatar"
            client.managed = true
            client.onEnd = { finishes += 1 }
            client.beginResponse(.init(id: identity, name: identity, personality: nil, genome: nil),
                                 question: "How many?", audio: index == 0 ? audio : .unknown, monitor: false)
            client.respond(first, final: false)
            for _ in 0..<100 where client.speaking { try? await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(finishes, index)
            XCTAssertEqual(provider.requests.count, 2 * index + 1)
            client.respond(first, final: false)
            client.respond(last, final: true)
            client.respond(last, final: true)
            for _ in 0..<100 where client.speaking { try? await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(finishes, index + 1)
            client.cancel()
        }
        let requests = provider.requests
        XCTAssertEqual(requests.map { $0.0 }, ["I'd estimate 12,500.75 items,", "and another 3.14 units.",
                                              "I'd estimate 12,500.75 items,", "and another 3.14 units."])
        XCTAssertEqual(requests.map { $0.1.identity }, ["voice", "voice", "avatar", "avatar"])
        XCTAssertEqual(requests.first?.1.emotion, "concerned")
        XCTAssertNil(requests.last?.1.emotion)
    }
}
