import XCTest
@testable import Veloxity

final class YunaDialogueTests: XCTestCase {
    func testStructuredResponseSeparatesDialogueFromActingAndPrivateTokens() throws {
        XCTAssertNoThrow(try YunaHistory.responseSchema(speaking: nil))
        let result = try XCTUnwrap(YunaDialogue.parse("""
        <think>draft</think>
        ```json
        {"emotion":"surprised","intensity":0.72,"speech":"真的嗎？ <thought>hide</thought>Wow!","aside":"silently"}
        ```<|im_end|>
        """))
        XCTAssertEqual(result.expression.rawValue, "surprised")
        XCTAssertEqual(result.intensity, 0.72, accuracy: 0.001)
        XCTAssertEqual(result.speech, "真的嗎？ Wow!")
    }

    func testPlainAndLegacyRepliesRemainSpeakable() throws {
        let legacy = try XCTUnwrap(YunaDialogue.parse("[concerned]\nTake a breath."))
        XCTAssertEqual(legacy.expression.rawValue, "concerned")
        XCTAssertEqual(legacy.speech, "Take a breath.")
        let plain = try XCTUnwrap(YunaDialogue.parse("Hi there!"))
        XCTAssertEqual(plain.speech, "Hi there!")
        XCTAssertEqual(plain.expression.rawValue, "calm")
    }

    func testIncompleteOrPrivateOutputDoesNotReachSpeech() {
        for raw in [
            #"{"emotion":"amused","speech":"oops"#,
            #"{"emotion":"amused","speech":""}"#,
            "emotion: calm\nspeech: leaked",
            "<think>private", "[warm]", "draft</think>",
            #"{"speech":"\u003cthink\u003eprivate"}"#
        ] {
            XCTAssertNil(YunaDialogue.parse(raw), raw)
        }
    }

    func testVisemesFollowUnevenDurationsAndCanSeekBackwards() throws {
        let track = try XCTUnwrap(YunaVisemeTrack(phones: ["", "ㄇ", "ㄚ", "1", "", "f"],
                                                  frames: [1, 1, 3, 1, 2, 2], duration: 1))
        XCTAssertTrue(track.sample(at: 0.05).isEmpty)
        XCTAssertGreaterThan(track.sample(at: 0.15)["V_Explosive", default: 0], 0.9)
        XCTAssertGreaterThan(track.sample(at: 0.55)["V_Open", default: 0], 0.5)
        XCTAssertTrue(track.sample(at: 0.7).isEmpty)
        XCTAssertGreaterThan(track.sample(at: 0.9)["V_Dental_Lip", default: 0], 0.6)
        XCTAssertTrue(track.sample(at: 1).isEmpty)
        XCTAssertGreaterThan(track.sample(at: 0.4)["V_Open", default: 0], 0.5)
    }

    func testCoarticulationBlendsNeighborsWithoutObscuringLipSeal() throws {
        let track = try XCTUnwrap(YunaVisemeTrack(phones: ["i", "u", "b", "ɑ"],
                                                  frames: [2, 2, 1, 3], duration: 0.8))
        let transition = track.sample(at: 0.19)
        XCTAssertGreaterThan(transition["V_Wide", default: 0], 0.1)
        XCTAssertGreaterThan(transition["V_Tight_O", default: 0], 0.05)
        let closure = track.sample(at: 0.45)
        XCTAssertGreaterThan(closure["V_Explosive", default: 0], 0.9)
        XCTAssertEqual(closure["V_Open", default: 0], 0)
        for instant in stride(from: 0.0, through: 0.8, by: 0.001) {
            XCTAssertTrue(track.sample(at: instant).values.allSatisfy { (0...1).contains($0) })
        }
    }

    func testMandarinFinalsAndEnglishStressDoNotCreateFalseClosures() throws {
        for phone in "ㄭ十月压言阳要阴应用又中穵外万王为文瓮我元云" {
            let track = try XCTUnwrap(YunaVisemeTrack(phones: [String(phone), "3"], frames: [1, 1], duration: 0.4))
            XCTAssertFalse(track.sample(at: 0.1).isEmpty, String(phone))
            XCTAssertFalse(track.sample(at: 0.3).isEmpty, String(phone))
        }
        let track = try XCTUnwrap(YunaVisemeTrack(phones: ["ˈ", "i", "θ"], frames: [1, 1, 1], duration: 0.3))
        XCTAssertGreaterThan(track.sample(at: 0.05)["V_Wide", default: 0], 0.25)
        XCTAssertGreaterThan(track.sample(at: 0.25)["V_Tongue_Out", default: 0], 0.3)
    }

    func testMissingOrInvalidTimingNeverFabricatesArticulation() {
        XCTAssertNil(YunaVisemeTrack(phones: ["ɑ"], frames: [], duration: 1))
        XCTAssertNil(YunaVisemeTrack(phones: ["ɑ"], frames: [0], duration: 1))
        XCTAssertNil(YunaVisemeTrack(phones: ["ɑ", "m"], frames: [2, -1], duration: 1))
        XCTAssertNil(YunaVisemeTrack(phones: ["ɑ"], frames: [Int64.max], duration: 1))
        XCTAssertNil(YunaVisemeTrack(phones: ["ɑ"], frames: [1], duration: .nan))
        XCTAssertNil(YunaVisemeTrack(phones: [""], frames: [24_000], duration: 1))
    }

    func testDotStyleScalesDeliveryWithoutOverridingSpecificEmotion() throws {
        var genome = DotGenome(randomized: false)
        genome[0] = 99
        let reserved = YunaPersona(personality: .init(tone: .calm, expressivity: 0), genome: nil)
        let vivid = YunaPersona(personality: .init(tone: .warm, expressivity: 4), genome: genome)
        let raw = #"{"emotion":"sad","intensity":0.65,"speech":"I am here."}"#
        let soft = try XCTUnwrap(YunaDialogue.parse(raw, persona: reserved))
        let strong = try XCTUnwrap(YunaDialogue.parse(raw, persona: vivid))
        XCTAssertEqual(strong.expression.rawValue, "sad")
        XCTAssertGreaterThan(strong.intensity, soft.intensity)
        XCTAssertEqual(soft.speech, strong.speech)
        // The Dot scales movement. It never rewrites who the character is.
        XCTAssertEqual(vivid.instructions, reserved.instructions)
        let fallback = try XCTUnwrap(YunaDialogue.parse("[unknown] Hi", persona: vivid))
        XCTAssertEqual(fallback.expression.rawValue, "warm")
        XCTAssertEqual(fallback.speech, "Hi")
        XCTAssertEqual(YunaDialogue.parse("Hi", persona: YunaPersona(personality: nil, genome: genome))?.expression.rawValue,
                       "curious")
    }

    func testHistoryKeepsOnlyCompletedExchangesAndUsesLocalEngineRoles() throws {
        var history = YunaHistory()
        for n in 0..<5 {
            let line = try XCTUnwrap(YunaDialogue.parse("[warm] 回覆\(n)"))
            history.append(user: "問題\(n)", reply: line)
        }
        XCTAssertEqual(history.local, ["User: 問題1", "Assistant: 回覆一", "User: 問題2", "Assistant: 回覆二",
                                       "User: 問題3", "Assistant: 回覆三", "User: 問題4", "Assistant: 回覆四"])
    }
}

extension YunaDialogueTests {
    func testOrdinarySpeechHasMeaningWithoutVisualEffects() throws {
        let examples: [(String, MotionPhrase)] = [
            ("晚安。", .greeting), ("What's your plan?", .question), ("你想去哪裡？", .question),
            ("我同意。", .agreement), ("Exactly!", .agreement), ("我不同意。", .denial), ("Not really.", .denial),
            ("嗯。", .agreement), ("對。", .agreement), ("No problem!", .agreement), ("不。", .denial),
            ("舉例來說。", .explanation), ("The reason is simple.", .explanation),
            ("我開玩笑的。", .joke), ("Just kidding!", .joke), ("讓我想一下。", .thinking),
            ("I'll think about it.", .thinking), ("週三下午三點。", .answer), ("It's Wednesday.", .answer),
            ("我好難過", .support), ("I passed!", .celebration)
        ]
        for (text, role) in examples {
            let line = try XCTUnwrap(YunaDialogue(speech: text, emotion: "calm", intensity: 0.2,
                                                   persona: .init(), noEffect: true))
            XCTAssertEqual(MotionPhrase.classify(line.speech), role, text)
            XCTAssertTrue(line.emotionIntent.noEffect)
            XCTAssertTrue(line.motion.isEmpty)
            XCTAssertTrue(role.suggestions.contains { $0.region == .head || $0.region == .face || $0.region == .gaze })
            XCTAssertFalse(role.suggestions.contains { $0.intimate })
        }
        XCTAssertEqual(MotionListenerIntent.infer(from: "我不同意"), .neutral)
        XCTAssertEqual(MotionListenerIntent.infer(from: "I did not win"), .neutral)
        XCTAssertEqual(MotionListenerIntent.infer(from: "I am not worried"), .neutral)
        XCTAssertEqual(MotionPhrase.clauses("我同意所以我們可以先搭車"), [.agreement, .explanation])
        XCTAssertEqual(MotionPhrase.clauses("That works because it saves time"), [.answer, .explanation])
    }

    func testListenerRevisionsFollowNewClausesAndIgnoreASRReplays() {
        var input = MotionListeningTurn()
        var state = MotionContext()
        for sentence in ["我", "我同意", "我同意", "我同意。"] {
            input.observe(sentence, final: false, context: &state)
        }
        XCTAssertEqual(state.listenerRevision, 1)
        XCTAssertEqual(state.phrase, .agreement)
        input.observe("我同意。你呢？", final: false, context: &state)
        input.observe("我同意。你呢？", final: true, context: &state)
        XCTAssertEqual(state.listenerRevision, 2)
        XCTAssertEqual(state.phrase, .question)
        input.observe("真的嗎？你呢？", final: true, context: &state)
        XCTAssertEqual(state.phraseRevision, 3)
        input.observe("我們下週約在車站碰面", final: true, context: &state)
        XCTAssertEqual(state.phrase, .answer)
        XCTAssertEqual(state.phraseRevision, 4)
        input.observe("真的我同意", final: false, context: &state)
        input.observe("真的，我同意。", final: true, context: &state)
        XCTAssertEqual(state.phraseRevision, 5, "Punctuation-only revisions must not repeat an acknowledgement")
    }

    func testSpeechClausesFollowAudibleBreaksAcrossPacketsAndSeeks() throws {
        var track = YunaSpeechTrack(sampleRate: 1_000)
        let text = "沒錯。原因是溫度上升了 1.2 度。你覺得呢？"
        let voiced = [Float](repeating: 0.022, count: 450)
        let pause = [Float](repeating: 0, count: 120)
        track.append(pause + voiced + pause.prefix(50), phones: nil, emotion: "calm", intensity: 0.1,
                     endsPhrase: false, text: text)
        track.append(Array(pause.suffix(70)) + voiced + pause + voiced, phones: nil, emotion: "calm", intensity: 0.1)
        XCTAssertNil(track.sample(at: 0.05)?.phrase)
        let first = try XCTUnwrap(track.sample(at: 0.25))
        let second = try XCTUnwrap(track.sample(at: 0.8))
        let third = try XCTUnwrap(track.sample(at: 1.35))
        XCTAssertEqual([first.phrase, second.phrase, third.phrase], [.agreement, .explanation, .question])
        XCTAssertLessThan(first.phraseRevision, second.phraseRevision)
        XCTAssertLessThan(second.phraseRevision, third.phraseRevision)
        XCTAssertEqual(track.sample(at: 0.3)?.phraseRevision, first.phraseRevision)
        track.append(voiced, phones: nil, emotion: "warm", intensity: 0.8, text: "我同意", allowsMotion: false)
        XCTAssertNil(track.sample(at: 1.9)?.phrase)
    }

    func testCodecBoundariesAndHeldVoiceCannotManufactureNewClauses() throws {
        var track = YunaSpeechTrack(sampleRate: 1_000)
        for n in 0..<8 {
            track.append(Array(repeating: 0.05, count: 240), phones: nil, emotion: "calm", intensity: 0.3,
                         endsPhrase: n == 7, text: n == 0 ? "你好！你覺得呢？" : "")
        }
        let late = try XCTUnwrap(track.sample(at: 1.85))
        XCTAssertEqual(late.phrase, .greeting)
        XCTAssertEqual(late.phraseRevision, 1)
    }

    func testQuietNoEffectReplyCanMoveMoreThanOnceWithoutModelCues() throws {
        let text = "我同意你的看法。舉例來說我們可以先搭車。你覺得這樣如何？"
        let reply = try XCTUnwrap(YunaDialogue(speech: text, emotion: "calm", intensity: 0.12,
                                                persona: .init(), noEffect: true))
        var track = YunaSpeechTrack(sampleRate: 1_000)
        let spoken = [Float](repeating: 0.018, count: 2220) + [Float](repeating: 0, count: 180)
        track.append(spoken + spoken + spoken, phones: nil, emotion: "calm", intensity: reply.intensity,
                     text: reply.speech)
        for fps in [24, 60] {
            var motion = MotionDirector(seed: 17)
            var effects = EmotionEffectDirector()
            var context = MotionContext()
            var roles = Set<MotionPhrase>()
            for frame in 0..<(7 * fps) {
                let sample = try XCTUnwrap(track.sample(at: Double(frame) / Double(fps)))
                context.beat = sample.beat
                context.phrase = sample.phrase
                context.phraseRevision = sample.phraseRevision
                let dt = 1 / Float(fps)
                let visuals = effects.advance(dt: dt, phase: "speaking", emotion: sample.emotion, intensity: sample.intensity,
                                              context: context, settings: .init(), reduced: false, selecting: false,
                                              intent: reply.emotionIntent)
                XCTAssertTrue(visuals.isEmpty)
                let strokes = motion.advance(dt: dt, phase: "speaking", emotion: sample.emotion,
                                              strength: sample.intensity, level: sample.beat.level, context: context, reduced: false)
                if let role = sample.phrase, strokes.contains(where: { $0.weight > 0.15 && role.suggestions.contains($0.action) }) {
                    roles.insert(role)
                }
            }
            XCTAssertGreaterThanOrEqual(roles.count, 2, "A quiet reply should support more than its opening gesture at \(fps) Hz")
        }
    }
}

extension YunaDialogueTests {
    func testLegacyExpressionRequiresIndependentContextAndRespectsExplicitOptOut() throws {
        var context = MotionContext()
        context.style = .lively
        var legacy = try XCTUnwrap(YunaDialogue.parse("Just kidding!")).emotionIntent
        legacy.contextualize(context, recentTouch: false)
        XCTAssertTrue(legacy.noEffect)
        context.phrase = .joke
        legacy.contextualize(context, recentTouch: false)
        XCTAssertFalse(legacy.noEffect)
        XCTAssertEqual(legacy.emotion, .playful)
        for raw in [
            #"{"emotion":"playful","intensity":0.6,"confidence":0.84,"salience":0.71,"noEffect":true,"speech":"Just kidding!"}"#,
            #"{"emotion":"playful","intensity":0.6,"confidence":"high","salience":0.71,"noEffect":false,"speech":"Just kidding!"}"#,
            #"{"emotion":"playful","intensity":"bad","speech":"Just kidding!"}"#,
            #"{"emotion":"unknown","speech":"Just kidding!"}"#,
            #"{"emotion":"playful","intensity":0.6,"salience":0.71,"speech":"Just kidding!"}"#
        ] {
            var intent = try XCTUnwrap(YunaDialogue.parse(raw)).emotionIntent
            intent.contextualize(context, recentTouch: true)
            XCTAssertTrue(intent.noEffect, raw)
        }
        let quiet = try XCTUnwrap(YunaDialogue.parse(
            #"{"emotion":"playful","intensity":0.6,"confidence":0.84,"salience":0.71,"noEffect":true,"speech":"Just kidding!"}"#
        ))
        XCTAssertEqual(quiet.expression, .amused)
        XCTAssertEqual(quiet.emotionIntent.confidence, 0.84, accuracy: 0.001)
        XCTAssertEqual(quiet.intensity, 0.6, accuracy: 0.001)
    }

    func testVocalContourExcludesQuietTimeAndKeepsTheAccentAcrossCodecPackets() throws {
        let text = "你好！我開玩笑的。"
        let voice = Array(repeating: Int16(4_500), count: 9_600)
        let waveform = voice + Array(repeating: Int16(0), count: 4_800) + voice
        let dna = VoiceDNA(identity: "companion.test", personality: nil, genome: nil)
        let prosody = SpeechProsody(text: text, dna: dna, speed: 1, context: .init(), final: true)
        let timeline = ContextualVocalExpressionPlanner.Timeline(style: .playful, gain: 1, duration: 0.8, beats: [
            .init(start: 0, end: 2, phase: 0.25, endPhase: 0.50, pause: 0.20, point: .init(gain: 0.9)),
            .init(start: 3, end: 8, phase: 0.75, endPhase: 1, pause: 0, point: .init(gain: 1.09, emphasis: 0.92))
        ])
        var chunk = try XCTUnwrap(SpeechChunk(text: text, language: "zh-TW", approximate: true,
            prosody: prosody, waveform: waveform, tokens: [], durations: [], delivery: timeline))
        let pcm = chunk.samples.map { Float($0) / 32768 }
        var track = YunaSpeechTrack(sampleRate: SpeechChunk.sampleRate)
        track.append(chunk, pcm: pcm, phones: nil, emotion: "amused", intensity: 0.6)
        let early = try XCTUnwrap(track.sample(at: 0.20))
        let pause = try XCTUnwrap(track.sample(at: 0.53))
        let peak = try XCTUnwrap(track.sample(at: 0.80))
        XCTAssertEqual(try XCTUnwrap(early.accentDelay), 0.6, accuracy: 0.012)
        XCTAssertGreaterThan(peak.intensity, early.intensity)
        XCTAssertGreaterThan(peak.beat.emphasis, 0.9)
        XCTAssertEqual(pause.beat.level, 0)
        XCTAssertEqual(pause.beat.emphasis, 0)
        XCTAssertGreaterThan(pause.beat.breath, 0.8)

        var streamed = YunaSpeechTrack(sampleRate: SpeechChunk.sampleRate)
        chunk.endsPhrase = false
        streamed.append(chunk, pcm: Array(pcm.prefix(12_000)), phones: nil, emotion: "amused", intensity: 0.6)
        chunk.endsPhrase = true
        chunk.continuation = true
        streamed.append(chunk, pcm: Array(pcm.dropFirst(12_000)), phones: nil, emotion: "amused", intensity: 0.6)
        let late = try XCTUnwrap(streamed.sample(at: 0.80))
        XCTAssertEqual(late.beat.emphasis, peak.beat.emphasis, accuracy: 0.001)
        XCTAssertEqual(late.intensity, peak.intensity, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(late.tempo), 2.5, accuracy: 0.01)
        XCTAssertEqual(late.phrase, .joke)

        var source = CompanionEmotionSource()
        let reply = try XCTUnwrap(YunaDialogue(speech: text, emotion: "playful", intensity: 0.6, persona: .init(),
                                               confidence: 0.7, salience: 0.64, noEffect: false))
        source.prepare(reply.emotionIntent)
        source.hear(early)
        source.hear(pause)
        XCTAssertNil(source.current)
        source.hear(try XCTUnwrap(streamed.sample(at: 0.62)))
        let onset = try XCTUnwrap(source.current)
        XCTAssertEqual(try XCTUnwrap(onset.accentDelay), 0.18, accuracy: 0.012)
        for _ in 0..<6 { source.hear(late) }
        XCTAssertEqual(source.current?.id, onset.id)
        XCTAssertEqual(try XCTUnwrap(source.current?.voiceElapsed), 0.18, accuracy: 0.001)
        source.clear()
        source.hear(late)
        XCTAssertNil(source.current)
    }
}

extension YunaDialogueTests {
    func testCompanionOnlySpokenForms() throws {
        var p = YunaPersona()
        p.name = "Lumine"
        func line(_ input: String) -> String? { YunaDialogue.parse(input, persona: p)?.speech }
        XCTAssertEqual(line("## 建議\n**Lumine：**（歪頭）嗯，**真的**喔！<br>【害羞】"), "嗯，真的喔！")
        XCTAssertEqual(line("Lumine: *leans over* Hey, [look](https://example.org)!"), "Hey, look!")
        XCTAssertEqual(line("```swift\nprint(42)\n```\n<b>Hi!</b>"), "Hi!")
        XCTAssertEqual(line("我算算，$x^2 + 3 = 7$。"), "我算算，x平方加三等於七。")
        XCTAssertEqual(line(#"就是 \(\frac{1}{2}\)，懂了嗎？"#), "就是二分之一，懂了嗎？")
        XCTAssertEqual(line("約在2026-12-17，下午3:15，好嗎？"), "約在二零二六年十二月十七日，下午三點十五分，好嗎？")
        XCTAssertEqual(line("Try **25%** of 80!"), "Try twenty five percent of eighty!")
        XCTAssertEqual(line("It's 2 + 2 = 4."), "It's two plus two equals four.")
        XCTAssertEqual(line("嗯，<reasoning>secret</reasoning>明天吧！"), "嗯，明天吧！")
        XCTAssertNil(line("```python\nprint('hello')"))
        XCTAssertNil(line("| a | b |\n|---|---|\n| 1 | 2 |"))
        XCTAssertEqual(line("<|channel|>analysis<|message|>secret<|channel|>final<|message|>Hi!"), "Hi!")
        XCTAssertEqual(line("&lt;think&gt;secret&lt;/think&gt;好呀。"), "好呀。")
        XCTAssertEqual(line("AI 和 GPU 都用上了。"), "A I 和 G P U 都用上了。")
        XCTAssertEqual(line("x 的值是 2 * 3 * 4。"), "x 的值是二乘以三乘以四。")
        XCTAssertNil(line("<analysis>private <analysis>nested</analysis> secret</analysis>"))
    }
}

extension YunaDialogueTests {
    func testCompanionCaptionBoundariesAndPlainSpokenDialogue() throws {
        let line = try XCTUnwrap(YunaDialogue.parse("「今天風很大，記得帶外套。」"))
        XCTAssertEqual(line.speech, "今天風很大，記得帶外套。")
        XCTAssertEqual(YunaDialogue.parse("“I’m not sure.”")?.speech, "I’m not sure.")
        let source = "我有點想念那條街，尤其是轉角的那家小書店。其實那時候我每個禮拜都會去看看有沒有剛出版的書。"
        let cues = CompanionCaption.segments(source)
        XCTAssertEqual(cues.map(\.text).joined(), source)
        XCTAssertEqual(cues.first?.text, "我有點想念那條街，")
        XCTAssertTrue(cues.allSatisfy { $0.text.count <= 22 && !$0.text.isEmpty })
        let english = "I’m thinking about it, but I still haven’t figured out what to do next."
        XCTAssertEqual(CompanionCaption.segments(english).map(\.text).joined(separator: " "), english)
    }

    func testSubtitleFollowsPlayerSamplesAndVoicedPauses() throws {
        let text = "今天是星期天。明天才上班。"
        let dna = VoiceDNA(identity: "companion.test", personality: nil, genome: nil)
        let plan = SpeechContinuity().plan(text, dna: dna, speed: 1, context: .init(avatar: true))
        func packet(_ samples: Int, _ value: Int16, first: Bool = false, last: Bool = false) -> SpeechChunk {
            SpeechChunk(streaming: Array(repeating: value, count: samples), language: "zh-TW", plan: plan,
                        continuation: !first, terminal: last)
        }
        var track = YunaSpeechTrack(sampleRate: SpeechChunk.sampleRate)
        for chunk in [packet(2400, 0, first: true), packet(7200, 3600), packet(9600, 0), packet(16800, 3600, last: true)] {
            track.append(chunk, pcm: chunk.samples.map { Float($0) / 32768 }, phones: nil, emotion: "calm", intensity: 0.6)
        }
        XCTAssertNil(track.sample(at: 0.06)?.caption)
        for time in [0.18, 0.35, 0.45, 0.65, 0.65, 0.78] {
            XCTAssertEqual(track.sample(at: time)?.caption, "今天是星期天。")
        }
        XCTAssertEqual(track.sample(at: 1.46)?.caption, "明天才上班。")
        XCTAssertNil(track.sample(at: 1.51))
    }
}

extension YunaDialogueTests {
    func testTurnDirectionUsesMoodAndCadenceWithoutCopyingHistory() throws {
        var history = YunaHistory()
        XCTAssertEqual(history.direction(for: "語境"), CompanionIdentity.firstWords)
        let response = try XCTUnwrap(YunaDialogue.parse(#"{"emotion":"joy","speech":"你還想聽嗎？"}"#))
        history.append(user: "語境", reply: response)
        let direction = history.direction(for: "嗯")
        XCTAssertTrue(direction.contains("question"))
        XCTAssertTrue(direction.contains("joy"))
        XCTAssertFalse(direction.contains(response.speech))
        XCTAssertFalse(direction.contains("語境"))
    }
}
