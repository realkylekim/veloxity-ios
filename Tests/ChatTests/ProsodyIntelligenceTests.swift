import XCTest
@testable import Veloxity

final class ProsodyIntelligenceTests: XCTestCase {
    private typealias Engine = ProsodyIntelligenceEngine
    private let dna = VoiceDNA(identity: "studio", personality: nil, genome: nil)

    private func fresh(_ text: String, _ context: SpeechContext = .init(), speed: Float = 1,
                       relationship: Float = 0, emphasis: [String] = []) -> Engine.Plan {
        var engine = Engine()
        return engine.plan(text: text, dna: dna, speed: speed, context: context, final: true,
                           relationship: relationship, emphasis: emphasis, now: 0)
    }

    func testDistinctAffectUsesOnlyNativeHiddenDirections() throws {
        let allowed: Set<String> = [
            "mood.valence", "mood.arousal", "mood.dominance", "mood.articulation", "mood.loudness",
            "emotions.confused", "emotions.sad", "emotions.serene", "delivery.conversational",
            "delivery.tempo", "delivery.pitch", "delivery.whisper", "expressive.expressive", "emphasis_nv_nodur.emphasis"
        ]
        var deliveries = Set<[String: Float]>()
        for style in Engine.Style.allCases {
            let plan = fresh("We're here. Shall we go?", .init(emotion: style.rawValue, intensity: 1))
            XCTAssertEqual(plan.style, style)
            deliveries.insert(plan.controls)
            for controls in [plan.controls] + plan.spans.map(\.controls) {
                XCTAssertTrue(Set(controls.keys).isSubset(of: allowed))
                XCTAssertTrue(controls.values.allSatisfy { $0.isFinite && abs($0) <= 4 })
            }
            XCTAssertTrue((-29 ... -16).contains(plan.loudness))
            XCTAssertTrue((6.55 ... 29.25).contains(plan.nativeRate))
            XCTAssertEqual(try JSONDecoder().decode([Engine.Span].self, from: JSONEncoder().encode(plan.spans)), plan.spans)
        }
        XCTAssertEqual(deliveries.count, Engine.Style.allCases.count)
        XCTAssertGreaterThanOrEqual(deliveries.count, 13)
    }

    func testScalarSpansMatchSpokenTextAndDoNotOverlap() {
        let mixed = fresh("<think>private</think>[emotion:happy] 你看 👩🏽‍💻 café and **café**! また明日？")
        XCTAssertFalse(mixed.text.contains("private"))
        XCTAssertFalse(mixed.text.contains("emotion"))
        XCTAssertFalse(mixed.text.contains("*"))
        let scalars = Array(mixed.text.unicodeScalars)
        var cursor = 0
        var accents = [Int]()
        for span in mixed.spans {
            XCTAssertGreaterThanOrEqual(span.start, cursor)
            XCTAssertGreaterThan(span.end, span.start)
            XCTAssertLessThanOrEqual(span.end, scalars.count)
            cursor = span.end
            if (span.controls["emphasis_nv_nodur.emphasis"] ?? 0) > 3 {
                accents.append(span.start)
            }
        }
        XCTAssertEqual(accents, [String(mixed.text.prefix { $0 != "!" }).unicodeScalars.count - 4])
        XCTAssertEqual(mixed.ending, .rising)
        XCTAssertGreaterThan(mixed.spanRate, fresh("Good morning.").spanRate)
        let explicit = fresh("Good morning.", emphasis: ["Good", "DO NOT SAY THIS"])
        XCTAssertEqual(explicit.text, "Good morning.")
        XCTAssertGreaterThan(explicit.spans.first?.controls["emphasis_nv_nodur.emphasis"] ?? 0, 3)
        let hidden = fresh("<gesture>nod</gesture> [pause]")
        XCTAssertTrue(hidden.text.isEmpty)
        XCTAssertTrue(hidden.spans.isEmpty)
        XCTAssertEqual(hidden.pause, 0)
    }

    func testMetadataSurvivesNormalizationWithoutChangingSpokenText() {
        let source = "這是我最**喜歡**的一句話。"
        let marks = Engine.emphasis(in: source)
        XCTAssertEqual(marks, ["喜歡"])
        let marked = "<think>**hidden**</think> __focus__ on <emphasis level='strong'>this</emphasis>."
        XCTAssertEqual(Engine.emphasis(in: marked), ["focus", "this"])
        XCTAssertEqual(Engine.emphasis(in: "<think>**keep**</think> keep"), [])
        let spoken = Engine.spokenText(source)
        XCTAssertEqual(spoken, "這是我最喜歡的一句話。")
        var context = SpeechContext(emotion: "tender", pauseOverride: 1.2)
        context.emphasis = marks
        context.relationship = 1
        context.finalPhrase = false
        let delivered = fresh(spoken, context)
        XCTAssertEqual(delivered.text, spoken)
        XCTAssertLessThan(delivered.pause, 1.2)
        XCTAssertGreaterThan(delivered.whisper, fresh(spoken, .init(emotion: "tender")).whisper)
        XCTAssertTrue(delivered.spans.contains { ($0.controls["emphasis_nv_nodur.emphasis"] ?? 0) > 3 })
    }

    func testEmotionContinuityExpiresAndResetsBetweenSpeakers() {
        var engine = Engine()
        func take(_ emotion: String, _ time: Double, _ owner: String = "A") -> Engine.Plan {
            engine.plan(text: "Hello.", dna: dna, speed: 1,
                        context: .init(emotion: emotion, intensity: 1, identity: owner), final: true, now: time)
        }
        let excited = take("excited", 0)
        let continuation = take("neutral", 0.20)
        let settling = take("neutral", 1.0)
        let calm = take("neutral", 16)
        XCTAssertGreaterThan(excited.rate, continuation.rate)
        XCTAssertGreaterThan(continuation.rate, settling.rate)
        XCTAssertGreaterThan(settling.rate, calm.rate)
        _ = take("tired", 16.2)
        XCTAssertEqual(take("neutral", 16.3, "B").rate, calm.rate)
        _ = take("hurt", 17)
        engine.reset()
        XCTAssertEqual(take("neutral", 17.1).controls, calm.controls)
    }

    func testUncertainOrExpiredCuesDoNotOverrideIntent() {
        var signal = AudioIntelligenceContext.unknown
        signal.speechDuration = 0.8
        signal.confidence = 0.12
        signal.emotion = .fearful
        signal.arousal = 0.9
        signal.wordRate = 4.7
        let clean = fresh("All right.")
        XCTAssertEqual(fresh("All right.", .init(audio: signal)).controls, clean.controls)
        signal.confidence = 0.8
        let comfort = fresh("All right.", .init(audio: signal))
        XCTAssertEqual(comfort.intent, .reassurance)
        XCTAssertLessThan(comfort.rate, clean.rate)
        XCTAssertGreaterThan(comfort.pause, clean.pause)
        signal.silence = 4
        XCTAssertEqual(fresh("All right.", .init(audio: signal)).rate, clean.rate)
        signal.silence = 0
        signal.emotion = .unknown
        XCTAssertEqual(fresh("All right.", .init(audio: signal)).controls, clean.controls)
    }

    func testEndingPauseWhisperAndRateLimits() {
        let question = fresh("「真的嗎？」")
        let answer = fresh("「真的。」")
        XCTAssertEqual(question.intent, .question)
        XCTAssertGreaterThan(question.spans.last?.controls["delivery.pitch"] ?? 0, 0)
        XCTAssertLessThan(answer.spans.last?.controls["delivery.pitch"] ?? 0, 0)
        XCTAssertGreaterThan(fresh("真的……").pause, question.pause)
        let close = fresh("Here.", .init(emotion: "tender"), relationship: 0.95)
        XCTAssertGreaterThan(close.whisper, fresh("Here.", .init(emotion: "tender")).whisper)
        let hush = fresh("Here.", .init(emotion: "whisper", intensity: 1, pauseOverride: 0.39))
        XCTAssertGreaterThan(hush.whisper, close.whisper)
        XCTAssertLessThan(hush.loudness, close.loudness)
        XCTAssertEqual(hush.pause, 0.39)
        let unexpected = fresh("OK.", .init(intensity: .nan, pauseOverride: .infinity), speed: .infinity, relationship: .nan)
        XCTAssertTrue(unexpected.rate.isFinite && unexpected.pause.isFinite && unexpected.loudness.isFinite)
        XCTAssertLessThanOrEqual(fresh("Done.", speed: 90).rate, 1.45)
        XCTAssertLessThanOrEqual(fresh(String(repeating: "Hello, world! ", count: 80)).spans.count, 32)
    }
}

extension ProsodyIntelligenceTests {
    private func convert(_ input: [Float], packet: Int) -> [Int16] {
        var converter = SpeechResampler()
        var output = [Int16]()
        input.withUnsafeBufferPointer { source in
            var index = 0
            while index < source.count {
                let end = min(source.count, index + packet)
                output.append(contentsOf: converter.process(UnsafeBufferPointer(rebasing: source[index..<end]), final: false))
                index = end
            }
        }
        let empty = UnsafeBufferPointer<Float>(start: nil, count: 0)
        output += converter.process(empty, final: true)
        XCTAssertTrue(converter.process(empty, final: true).isEmpty)
        return output
    }

    func testResamplerDurationAndPacketIndependence() {
        let input = (0..<44_189).map { Float(0.61 * sin(2 * Double.pi * 887 * Double($0) / 44_100)) }
        let whole = input.withUnsafeBufferPointer { buffer in
            var converter = SpeechResampler()
            return converter.process(buffer, final: true)
        }
        XCTAssertEqual(whole.count, (input.count * 80 + 73) / 147)
        for packet in [1, 79, 147, 512, 2940, 4097] {
            let sectioned = convert(input, packet: packet)
            XCTAssertEqual(sectioned.count, whole.count)
            // Hardware may reduce a dot product in a different SIMD order at an
            // unaligned address. Allow one LSB, never a shifted or dropped sample.
            XCTAssertTrue(zip(whole, sectioned).allSatisfy { abs(Int($0.0) - Int($0.1)) <= 1 })
        }
        for length in [0, 1, 2, 7, 79, 80, 81, 146, 147, 148, 293, 294, 295] {
            let pcm = convert([Float](repeating: 0.25, count: length), packet: 3)
            XCTAssertEqual(pcm.count, (length * 80 + 73) / 147)
            XCTAssertTrue(pcm.allSatisfy { $0 == 8192 })
        }
    }

    func testResamplerRejectsAliasingAndNonfiniteSamples() {
        func rms(_ hz: Double) -> Double {
            let tone = (0..<11_025).map { Float(0.8 * sin(2 * Double.pi * hz * Double($0) / 44_100)) }
            let pcm = convert(tone, packet: 337).dropFirst(120).dropLast(120)
            let energy = pcm.reduce(0.0) { $0 + Double($1) * Double($1) }
            return (energy / Double(pcm.count)).squareRoot() / 32_768
        }
        XCTAssertEqual(rms(1000), 0.8 / sqrt(2), accuracy: 0.002)
        XCTAssertEqual(rms(9800), 0.8 / sqrt(2), accuracy: 0.002)
        for hz: Double in [12_100, 16_500, 20_500] { XCTAssertLessThan(rms(hz), 0.0002) }
        let corrupt = Array(repeating: [Float.nan, .infinity, -.infinity], count: 147).flatMap { $0 }
        XCTAssertEqual(convert(corrupt, packet: 13), [Int16](repeating: 0, count: 240))
        let clipped = convert([Float](repeating: .greatestFiniteMagnitude, count: 441), packet: 138)
        XCTAssertTrue(clipped.allSatisfy { $0 == .max })
    }
}

extension ProsodyIntelligenceTests {
    private typealias Vocal = ContextualVocalExpressionPlanner

    private func avatar(_ input: Vocal.Input, relationship: Float = 0.5,
                        intent: SpeechContext.Intent = .conversation) -> SpeechContext {
        var context = SpeechContext(intensity: 1, intent: intent)
        context.avatar = true
        context.relationship = relationship
        context.vocal = input
        return context
    }

    func testVocalStylesDependOnEvidenceAndStayWithinModelLimits() throws {
        let sentence = "I have some **news**, and I want to share it with you."
        var heard = Set<Vocal.Style>()
        for style in Vocal.Style.allCases {
            let close = style == .intimate || style == .flirting
            let context = avatar(.init(emotion: style.rawValue, salience: 0.92, affection: close ? 1 : 0,
                                       direct: close, interaction: close ? 1 : 0), relationship: close ? 1 : 0.4)
            let plan = fresh(sentence, context)
            let line = try XCTUnwrap(plan.expression)
            XCTAssertEqual(line.style, style)
            heard.insert(line.style)
            XCTAssertGreaterThan(line.duration, 0)
            XCTAssertTrue((0.85...1.10).contains(line.gain))
            XCTAssertEqual(line.beats.last?.pause, plan.pause)
            XCTAssertEqual(line.beats.last?.endPhase, 1)
            XCTAssertTrue(line.beats.dropLast().contains { $0.pause > 0 })
            XCTAssertTrue(zip(line.beats, line.beats.dropFirst()).allSatisfy {
                $0.end <= $1.start && $0.phase < $0.endPhase && $0.endPhase < $1.phase
            })
            for beat in line.beats {
                XCTAssertTrue((0.82...1.14).contains(beat.point.gain))
                XCTAssertTrue((0.88...1.12).contains(beat.point.tempo))
                XCTAssertTrue((0...1).contains(beat.point.breath))
                XCTAssertTrue((-1...1).contains(beat.point.lift))
                XCTAssertEqual(line.sample(at: beat.phase), beat.point)
            }
            XCTAssertTrue(plan.spans.allSatisfy { $0.controls.values.allSatisfy { $0.isFinite && abs($0) <= 4 } })
            let marked = try XCTUnwrap(line.beats.first { $0.point.emphasis > 0.9 })
            let indices = Array(plan.text.unicodeScalars)[marked.start..<marked.end]
            XCTAssertEqual(String(String.UnicodeScalarView(indices)), "news")
            XCTAssertTrue(plan.spans.contains { $0.start == marked.start && $0.end == marked.end })
        }
        XCTAssertEqual(heard.count, Vocal.Style.allCases.count)
    }

    func testConversationCanBeBrightAndQuietOrSharpAndClipped() throws {
        let words = "I was thinking… can I tell you something?"
        let gentle = fresh(words, avatar(.init(emotion: "sweet", valence: 0.75, salience: 1, affection: 0.7)))
        let shy = fresh(words, avatar(.init(emotion: "shy", salience: 1, style: "shy")))
        let angry = fresh(words, avatar(.init(emotion: "anger", valence: -0.8, arousal: 0.75, salience: 1)))
        let soft = try XCTUnwrap(gentle.expression)
        let tense = try XCTUnwrap(angry.expression)
        XCTAssertGreaterThan(gentle.breath, angry.breath)
        XCTAssertGreaterThan(soft.sample(at: 0.4).brightness, 0)
        XCTAssertLessThan(soft.gain, tense.gain)
        XCTAssertLessThan(shy.rate, angry.rate)
        XCTAssertGreaterThan(shy.pause, angry.pause)
        XCTAssertGreaterThan(shy.expression?.beats.first?.pause ?? 0, 0)
        XCTAssertGreaterThan(angry.controls["mood.articulation"] ?? 0, gentle.controls["mood.articulation"] ?? 0)
        XCTAssertGreaterThan(tense.sample(at: 0).gain, tense.sample(at: 1).gain)
        XCTAssertGreaterThan(soft.sample(at: 1).breath, soft.sample(at: 0).breath)
        let short = try XCTUnwrap(fresh("好。", avatar(.init(emotion: "shy", salience: 1))).expression)
        XCTAssertEqual(short.beats.count, 1)
        XCTAssertLessThan(short.sample(at: 0).gain, short.sample(at: 0.5).gain)
        XCTAssertLessThan(short.sample(at: 1).gain, short.sample(at: 0.5).gain)
    }

    func testRapportAloneAndQuotedWordsNeverTriggerFlirting() throws {
        let input = Vocal.Input(emotion: "teasing", salience: 0.95, affection: 1, direct: true, interaction: 1)
        let phrase = "Do you remember?"
        let close = avatar(input, relationship: 0.95)
        let distant = avatar(input, relationship: 0.05)
        XCTAssertEqual(fresh(phrase, close).expression?.style, .flirting)
        XCTAssertEqual(fresh(phrase, distant).expression?.style, .playful)
        XCTAssertNotEqual(fresh("Flirt with me!", avatar(.init(), relationship: 1)).expression?.style, .flirting)
        for purpose in [SpeechContext.Intent.reading, .explanation, .preview, .reassurance] {
            let plan = fresh(phrase, avatar(input, relationship: 1, intent: purpose))
            XCTAssertFalse([Vocal.Style.flirting, .playful, .intimate, .sweet].contains(try XCTUnwrap(plan.expression?.style)))
        }
        XCTAssertEqual(fresh("她說：「請記住這件事。」", close).expression?.style, .serious)
        var explicit = close
        explicit.vocal?.intent = "professional"
        XCTAssertEqual(fresh(phrase, explicit).expression?.style, .serious)
        var muted = close
        muted.vocal?.noEffect = false
        XCTAssertEqual(fresh(phrase, close).expression, fresh(phrase, muted).expression)
        muted.vocal?.confidence = 0
        XCTAssertNotEqual(fresh(phrase, muted).expression?.style, .flirting)
        var ordinary = close
        ordinary.avatar = false
        XCTAssertNil(fresh(phrase, ordinary).expression)
    }

    func testPersonalityInteractionAndListenerDynamicsShapeTheSameSentence() throws {
        let line = "We can go again, whenever you're ready."
        var context = avatar(.init(emotion: "neutral", style: "reserved"))
        let reserved = fresh(line, context)
        context.vocal?.style = "lively"
        let lively = fresh(line, context)
        XCTAssertEqual(reserved.expression?.style, .cool)
        XCTAssertEqual(lively.expression?.style, .playful)
        XCTAssertGreaterThan(lively.rate, reserved.rate)
        context.vocal?.direct = true
        context.vocal?.interaction = 1
        let engaged = fresh(line, context)
        XCTAssertNotEqual(lively.expression, engaged.expression)
        var listener = AudioIntelligenceContext.unknown
        listener.speechDuration = 2
        listener.emotion = .fearful
        listener.confidence = 0.92
        listener.pauseFraction = 0.32
        context.audio = listener
        let supporting = fresh(line, context)
        XCTAssertEqual(supporting.intent, .reassurance)
        XCTAssertEqual(supporting.expression?.style, .gentle)
        XCTAssertLessThan(supporting.rate, engaged.rate)
        XCTAssertGreaterThan(supporting.pause, engaged.pause)
        context.audio.silence = 5
        XCTAssertEqual(fresh(line, context).expression, engaged.expression)
    }

    func testVocalTimelineUsesSanitizedScalarOffsetsAndNeverDuplicatesPause() throws {
        var context = avatar(.init(emotion: "surprise", intent: "celebration", valence: .infinity,
                                   arousal: .nan, interaction: .nan))
        context.pauseOverride = 0.42
        let full = fresh("<think>secret</think>👩🏽‍💻 看看 **café**，這是什麼？", context)
        let line = try XCTUnwrap(full.expression)
        let marked = try XCTUnwrap(line.beats.first { $0.point.emphasis > 0.9 })
        let text = Array(full.text.unicodeScalars)[marked.start..<marked.end]
        XCTAssertEqual(String(String.UnicodeScalarView(text)), "café")
        XCTAssertEqual(line.beats.last?.pause, 0.42)
        XCTAssertEqual(line.sample(at: .nan), line.sample(at: 0))
        let left = line.slice(from: 0, to: marked.phase)
        let right = line.slice(from: marked.phase, to: 1)
        XCTAssertEqual(left.duration + right.duration, line.duration, accuracy: 1e-5)
        XCTAssertEqual(left.beats.last?.pause, 0)
        XCTAssertEqual(right.beats.first?.pause, marked.pause)
        XCTAssertEqual(left.sample(at: 1), right.sample(at: 0))
        for cut in [Float(0.1), 0.38, marked.endPhase, 0.87] {
            let leading = line.slice(from: 0, to: cut)
            let trailing = line.slice(from: cut, to: 1)
            XCTAssertEqual(leading.sample(at: 1), line.sample(at: cut))
            XCTAssertEqual(trailing.sample(at: 0), line.sample(at: cut))
        }
        XCTAssertTrue(line.slice(from: 1, to: 0).beats.isEmpty)
        XCTAssertNil(fresh("<think>silent</think>", context).expression)
    }
}
