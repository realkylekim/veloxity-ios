import XCTest
@testable import Veloxity

/// Dialogue examples belong here. None of this text may reach a prompt.
@MainActor final class CompanionIdentityTests: XCTestCase {
    private static let servicePhrases = ["help you", "assist", "what can i do for you", "what brings you", "how may i", "anything i can do",
        "幫你什麼", "幫您", "為你服務", "為您", "需要幫忙", "有什麼可以", "需要什麼幫助", "想聊什麼", "想聊些什麼"]
    private static let moments: [(said: String, zh: Bool)] = [
        ("hey", false), ("I'm back.", false), ("Long day.", false), ("I burned the rice again.", false),
        ("嗨", true), ("我回來了", true), ("今天好累", true), ("你剛剛在幹嘛？", true),
        ("Can you help me with something?", false), ("I got the job!", false), ("What do you like?", false),
        ("幫我想晚餐吃什麼", true), ("我今天升職了！", true), ("今天 meeting 開到八點", true)]

    private func persona(_ look: CompanionCharacter, dot: DotPersonality? = nil) -> YunaPersona {
        var persona = YunaPersona(personality: dot, genome: nil)
        persona.name = look.name
        persona.identity = look.persona
        return persona
    }

    func testTheDotCannotRewriteTheCharacter() {
        let playful = persona(.lumine, dot: .init(tone: .playful, expressivity: 4)), precise = persona(.lumine, dot: .init(tone: .precise, expressivity: 0))
        XCTAssertEqual(playful.instructions, precise.instructions)
        XCTAssertGreaterThan(playful.gain, precise.gain)
    }

    func testMoodChangesTheTurnAndNotTheIdentity() throws {
        for look in [CompanionCharacter.lumine] {
            var history = YunaHistory()
            var calm = persona(look), sad = persona(look)
            history.append(user: "…", reply: try XCTUnwrap(YunaDialogue.parse(#"{"emotion":"joy","speech":"Good."}"#)))
            calm.turnDirection = history.direction(for: "a")
            history.append(user: "…", reply: try XCTUnwrap(YunaDialogue.parse(#"{"emotion":"sadness","speech":"Oh."}"#)))
            sad.turnDirection = history.direction(for: "a")
            XCTAssertNotEqual(calm.instructions, sad.instructions)
            for text in [calm.instructions, sad.instructions] { XCTAssertTrue(text.contains(look.persona.prompt(asked: false))) }
        }
        XCTAssertEqual(CompanionCharacter.ribbon.persona, .lumine)
    }

    func testFirstLaunchHasNoInventedPastAndNoServiceRole() {
        var first = persona(.lumine)
        first.turnDirection = YunaHistory().direction(for: "hey")
        XCTAssertTrue(first.instructions.contains("no memories together"))
        let text = first.localInstructions.lowercased()
        for phrase in Self.servicePhrases + ["assistant", "helpful"] { XCTAssertFalse(text.contains(phrase), phrase) }
        for line in Self.moments.map(\.said) where line.count > 4 { XCTAssertFalse(first.instructions.contains(line)) }
        XCTAssertNil(first.identity!.prompt(asked: true).rangeOfCharacter(from: CharacterSet(charactersIn: "\"“”「」")), "A quoted line becomes a catchphrase")
    }

    func testHerOwnStoryOnlyComesUpWhenAsked() {
        let her = CompanionIdentity.lumine
        for line in ["我回來了", "今天好累", "I got the job!", "幫我想晚餐吃什麼",
                     "Can you help me cook?", "Do you know where Paris is?", "How do you make tea?",
                     "你會不會煮麵？", "你覺得我該怎麼做？", "你可以告訴我哪裡有咖啡嗎？"] {
            XCTAssertFalse(YunaPersona.asksAbout(line), line)
        }
        for line in ["你平常喜歡做什麼？", "Do you like cats?", "tell me about yourself", "妳來自哪裡",
                     "What were you up to?", "Where are you from?", "你剛剛在幹嘛？", "What’s your favorite book?"] {
            XCTAssertTrue(YunaPersona.asksAbout(line), line)
        }
        var speaker = persona(.lumine)
        for part in [her.nature, her.tastes, her.facts] { XCTAssertFalse(speaker.localInstructions.contains(part)) }
        XCTAssertTrue(speaker.localInstructions.contains(CompanionIdentity.unsaid))
        speaker.asked = true
        for part in [her.nature, her.tastes, her.facts] { XCTAssertTrue(speaker.localInstructions.contains(part)) }
    }

    func testTheSmallModelGetsMannersWithoutABiography() throws {
        var speaker = persona(.lumine)
        speaker.turnDirection = YunaHistory().direction(for: "hey")
        let plain = speaker.simpleInstructions(for: "我回來了")
        XCTAssertTrue(plain.contains(CompanionIdentity.lumine.manner))
        XCTAssertTrue(plain.contains("Traditional Chinese"))
        for part in [CompanionIdentity.lumine.facts, CompanionIdentity.lumine.tastes] { XCTAssertFalse(plain.contains(part)) }
        XCTAssertTrue(speaker.simpleInstructions(for: "What do you like?").contains(CompanionIdentity.lumine.tastes))
        XCTAssertTrue(speaker.simpleInstructions(for: "我回来了").contains("Simplified Chinese"))
        XCTAssertTrue(speaker.simpleInstructions(for: "今天 meeting 開到八點").contains("English words they mix in"))
        let line = try XCTUnwrap(YunaHistory.line(#"{"address":"ordinary","purpose":"answer","emotion":"fatigue","strength":"slight","speech":"Me too."}"#, persona: speaker))
        XCTAssertEqual(line.speech, "Me too.")
        XCTAssertLessThan(line.intensity, 0.5)
        XCTAssertEqual(YunaHistory.line(#"{"emotion":"fatigue","strength":"clear","speech":"聽起來很累。」}  ```text:"}"#, persona: speaker)?.speech, "聽起來很累。")
        XCTAssertFalse(plain.contains(speaker.name))
        XCTAssertTrue(speaker.simpleInstructions(for: "What's your name?").contains(speaker.name))
        XCTAssertTrue(YunaPersona.asksName("你叫什麼名字？"))
        XCTAssertFalse(YunaPersona.asksName("幫我的貓想名字"))
    }

    /// Opt-in: asks the installed on-device model. TEST_RUNNER_COMPANION_REPLIES=1
    func testRealRepliesStayInCharacter() async throws {
        guard ProcessInfo.processInfo.environment["COMPANION_REPLIES"] == "1" else { throw XCTSkip("Model replies are opt-in") }
        // The simulator has no system model. Export the same prompts for the Mac's.
        if let path = ProcessInfo.processInfo.environment["COMPANION_PROMPTS"] {
            let rows = [CompanionCharacter.lumine].flatMap { look in
                Self.moments.map { moment -> [String: String] in
                    var speaker = persona(look)
                    speaker.turnDirection = YunaHistory().direction(for: moment.said)
                    return ["name": look.name, "said": moment.said, "prompt": speaker.simpleInstructions(for: moment.said),
                            "tongue": CompanionSpokenText.tongue(of: moment.said) ?? ""]
                }
            }
            return try JSONSerialization.data(withJSONObject: rows).write(to: URL(filePath: path))
        }
        let routes = CompanionRoutes()
        guard routes.guided || routes.local != nil else { throw XCTSkip("No on-device model") }
        var openers: [String: Int] = [:]
        for look in [CompanionCharacter.lumine] {
            for moment in Self.moments {
                var speaker = persona(look)
                speaker.turnDirection = YunaHistory().direction(for: moment.said)
                let line: YunaDialogue
                if routes.guided {
                    line = try await { let l = try await YunaHistory().respond(to: moment.said, persona: speaker); return try XCTUnwrap(l) }()
                } else {
                    let raw = try await routes.local!(speaker.localInstructions, moment.said, [], nil) { _ in }
                    line = try XCTUnwrap(YunaDialogue.parse(raw, persona: speaker), raw)
                }
                print("REPLY", look.name, "|", moment.said, "|", line.speech, "|", line.emotionIntent.emotion?.rawValue ?? line.expression.rawValue, line.intensity)
                for phrase in Self.servicePhrases { XCTAssertFalse(line.speech.lowercased().contains(phrase), line.speech) }
                openers[String(line.speech.prefix(6)), default: 0] += 1
            }
        }
        XCTAssertLessThan(openers.values.max() ?? 0, 5, "Replies share one opener: \(openers)")
    }
}
