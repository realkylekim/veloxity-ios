import XCTest
@testable import Veloxity

@MainActor
final class ConversationalQualityTests: XCTestCase {

    private let greetingVariants = """
    Version 1: Standard Friendly Greeting
    "Hello! How are you today?"

    Version 2: Warm and Welcoming Greeting
    "Hey there! Hope your day is going well."

    The difference lies in the tone.
    """

    func testGreetingVariantsNeverReachStreamingOrFinalReply() {
        let expected = "Hello! How are you today?"
        for raw in [
            greetingVariants,
            greetingVariants.replacingOccurrences(of: "\n", with: " "),
            "<think>draft</think>\n**Version 1: Friendly**\n“Hello! How are you today?”\n**Version 2:** Hey!",
            "### Version 1\nHello! How are you today?\n### Version 2\nHi!"
        ] {
            var snapshot = ""
            for character in raw {
                snapshot.append(character)
                let visible = DotContext.reply(snapshot, to: "Hello!", final: false)
                XCTAssertTrue(expected.hasPrefix(visible), visible)
            }
            XCTAssertEqual(DotContext.reply(raw, to: "Hello!"), expected)
        }
    }

    func testGreetingVariantsCannotPrimeSubsequentTurns() {
        let turns = [
            LocalTurn(role: "user", content: "Hello"),
            LocalTurn(role: "assistant", content: greetingVariants),
            LocalTurn(role: "user", content: "Compare two greetings."),
            LocalTurn(role: "assistant", content: greetingVariants),
        ]
        let thread = LocalThread(title: "Dot", turns: turns + [LocalTurn(role: "user", content: "Morning")], bot: true)
        for route in [DotContext.Route.local, .apple, .cloud, .provider] {
            for voice in [false, true] {
                let context = DotContext.compile(route: route, query: "Morning", thread: thread,
                    deviceOwner: false, voiceTurns: voice ? turns : nil)
                XCTAssertEqual(context.turns.map(\.content), ["Hello", "Hello! How are you today?",
                    "Compare two greetings.", greetingVariants])
            }
        }
        XCTAssertEqual(thread.turns[1].content, greetingVariants)
    }

    func testExplicitComparisonsAndPlainRepliesArePreserved() {
        for request in ["Compare two greetings.", "Hello, give me two versions.", "給我兩個版本"] {
            XCTAssertEqual(DotContext.reply(greetingVariants, to: request), greetingVariants)
            XCTAssertEqual(DotContext.reply("Version 1", to: request, final: false), "Version 1")
        }
        for plain in ["Hi! Ready for coffee?", "Version 1.0 shipped today.", "The difference lies in timing."] {
            XCTAssertEqual(DotContext.reply(plain, to: "Hello"), plain)
        }
        XCTAssertEqual(DotContext.reply("Hi!", to: "Hello", final: false), "Hi!")
    }

    func testDotRejectsNonDialogueAndNeverDuplicatesVoiceInput() {
        let thread = LocalThread(title: "Dot", turns: [
            LocalTurn(role: "system", content: "preview"),
            LocalTurn(role: "user", content: "Hello"),
            LocalTurn(role: "assistant", content: "Hi"),
            LocalTurn(role: "developer", content: "candidate"),
            LocalTurn(role: "user", content: "Morning")
        ], bot: true)
        for route in [DotContext.Route.local, .apple, .cloud, .provider] {
            let input = DotContext.compile(route: route, query: "Morning", thread: thread,
                                           deviceOwner: false)
            XCTAssertEqual(input.dialogueHistory, ["User: Hello", "Assistant: Hi"])
        }
    }

    func testNativeGGUFDialogue() async throws {
        guard let file = ProcessInfo.processInfo.environment["DOT_TEST_GGUF"] else {
            throw XCTSkip("Set DOT_TEST_GGUF to a local chat model for real inference")
        }
        let url = URL(fileURLWithPath: file)
        var profile = BotProfile()
        profile.name = "Dot"
        profile.personality = DotPersonality(tone: .playful)
        let compiled = DotContext.compile(route: .local, query: "Hello!", thread: nil,
            profile: profile, deviceOwner: false, now: Date(timeIntervalSince1970: 1_765_767_960),
            zone: TimeZone(identifier: "Asia/Taipei")!)
        let lines = compiled.instructions.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 3)
        let stages = ["", lines[0], [lines[0], lines[2]].joined(separator: "\n"), compiled.instructions,
                      compiled.instructions + "\nBoundaries: No morning alarms.",
                      compiled.instructions + "\nBoundaries: No morning alarms.\nMemory: Ethiopian coffee."]
        for system in stages {
            var history = [String]()
            for question in ["Hello!", "Good morning", "How do you make coffee?"] {
                let answer = try await LocalEngine.shared.generate(url: url, instruction: system,
                    history: history, prompt: question, limit: 96, greedy: true) { _ in }.0
                XCTAssertFalse(answer.isEmpty)
                for marker in ["Version 1", "Version 2", "Difference in Tone"] {
                    XCTAssertFalse(answer.localizedCaseInsensitiveContains(marker))
                }
                history += ["User: " + question, "Assistant: " + answer]
            }
        }
    }

    func testLegacyTranscriptRemainsReadableButCannotPrimeAnotherReply() throws {
        let turns = [
            LocalTurn(role: "user", content: "Hello"),
            LocalTurn(role: "assistant", content: "Version 1 / Version 2"),
        ]
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(turns)) as? [Object])
        for i in rows.indices { rows[i].removeValue(forKey: "dialogueVersion") }
        let old = try JSONDecoder().decode([LocalTurn].self, from: JSONSerialization.data(withJSONObject: rows))
        var thread = LocalThread(title: "Dot", turns: old, bot: true)
        thread.turns.append(LocalTurn(role: "user", content: "Morning"))
        let input = DotContext.compile(route: .local, query: "Morning", thread: thread, deviceOwner: false)
        XCTAssertTrue(input.turns.isEmpty)
        XCTAssertEqual(thread.turns[1].content, turns[1].content)
        thread.turns.append(LocalTurn(role: "assistant", content: "Hi"))
        thread.turns.append(LocalTurn(role: "user", content: "What's next?"))
        let saved = try JSONDecoder().decode(LocalThread.self, from: JSONEncoder().encode(thread))
        let next = DotContext.compile(route: .cloud, query: "What's next?", thread: saved, deviceOwner: false)
        XCTAssertEqual(next.dialogueHistory, ["User: Morning", "Assistant: Hi"])
        let request = try ChatAPI().chatRequest(next.turns + [saved.turns.last!], instruction: next.instructions,
                                                temporary: false, attachments: nil, dot: true)
        XCTAssertEqual(request.value(forHTTPHeaderField:"X-Veloxity-Dot"), "1")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? Object)
        let messages = try XCTUnwrap(body["messages"] as? [Object])
        XCTAssertEqual(messages.compactMap { $0["role"] as? String }, ["system","user","assistant","user"])
        XCTAssertEqual(messages.compactMap { $0["content"] as? String }, [next.instructions,"Morning","Hi","What's next?"])
    }

    func testStudioTasksAndGeneratedMemoriesStayOutsideVoice() throws {
        let dot = try JSONDecoder().decode(StudioDot.self, from: Data(#"""
        {"id":"studio","name":"A","environment":"isolated","enabled":true,"tools":["memory"],
         "personality":"compare two versions","goal":"coffee preview","memory":"Ethiopian coffee",
         "memories":[{"text":"coffee candidate"}]}
        """#.utf8))
        for route in [DotContext.Route.local, .apple, .cloud, .provider] {
            let context = DotContext.compile(route: route, query: "coffee", thread: nil,
                                              selected: dot, deviceOwner: false, voiceTurns: [])
            XCTAssertEqual(context.instructions.contains("Ethiopian"), route.privateInference)
            for word in ["versions","preview","candidate"] {
                XCTAssertFalse(context.instructions.contains(word))
            }
        }
    }

    // MARK: - 1. Clean Zero-Prompt Baseline

    func testZeroPromptBaselineProducesEmptySystemPromptAndCleanHistory() {
        let thread = LocalThread(title: "Dot", turns: [
            LocalTurn(role: "user", content: "private local note", deviceOnly: true),
            LocalTurn(role: "user", content: "Hey"),
            LocalTurn(role: "assistant", content: "Hey, what's up?"),
            LocalTurn(role: "user", content: "Just grabbing coffee")
        ], bot: true)

        let localBaseline = DotContext.compile(
            route: .local,
            query: "Just grabbing coffee",
            thread: thread,
            deviceOwner: true,
            includeIdentity: false
        )
        XCTAssertEqual(localBaseline.instructions, "")
        XCTAssertEqual(localBaseline.estimate, 0)
        XCTAssertEqual(localBaseline.dialogueHistory, [
            "User: private local note",
            "User: Hey",
            "Assistant: Hey, what's up?"
        ])

        // Cloud route never includes device-only private turns
        let cloudBaseline = DotContext.compile(
            route: .cloud,
            query: "Just grabbing coffee",
            thread: thread,
            deviceOwner: false,
            includeIdentity: false
        )
        XCTAssertEqual(cloudBaseline.instructions, "")
        XCTAssertFalse(cloudBaseline.dialogueHistory.joined(separator: "\n").contains("private local note"))
    }

    // MARK: - 2. Minimal Identity, Trait & Timestamp Only (No Prompt Engineering Bloat)

    func testMinimalSystemPromptContainsOnlyIdentityShortTraitAndTime() {
        var profile = BotProfile()
        profile.name = "Muse"
        profile.personality = DotPersonality(tone: .playful, detail: 4, expressivity: 4)
        profile.dna = DotGenome(randomized: false).values

        let fixedDate = Date(timeIntervalSince1970: 1_765_767_960) // 2025-12-15
        let tz = TimeZone(identifier: "Asia/Taipei")!

        for route in [DotContext.Route.apple, .local, .provider, .cloud] {
            for isVoice in [false, true] {
                let compiled = DotContext.compile(
                    route: route,
                    query: "Hey",
                    thread: nil,
                    profile: profile,
                    deviceOwner: false,
                    voiceTurns: isVoice ? [] : nil,
                    now: fixedDate,
                    zone: tz
                )

                let prompt = compiled.instructions
                // Ultra-lean: name + 1-word personality + current time only (< 35 tokens)
                XCTAssertLessThanOrEqual(compiled.estimate, 35, "Prompt bloated on \(route) voice=\(isVoice): \(prompt)")
                XCTAssertTrue(prompt.contains("You are Muse."))
                XCTAssertTrue(prompt.contains("Personality: playful."))
                XCTAssertTrue(prompt.contains("Current time:"))
                XCTAssertTrue(prompt.contains("Asia/Taipei"))

                // Zero speaking-coach rules, zero numeric DNA dumps, zero telemetry, zero extra voice rules
                XCTAssertFalse(prompt.contains("voice call"))
                XCTAssertFalse(prompt.contains("1 to 3"))
                XCTAssertFalse(prompt.contains("identity.v1"))
                XCTAssertFalse(prompt.contains("numeric traits"))
                XCTAssertFalse(prompt.contains("What's on your mind"))
                XCTAssertFalse(prompt.contains("Playful & Cheeky"))
                XCTAssertFalse(prompt.contains("User:"))
                XCTAssertFalse(prompt.contains("curiosity="))
            }
        }

        // Balanced default tone omits the Personality line completely
        profile.personality = DotPersonality(tone: .balanced)
        let balanced = DotContext.compile(route: .local, query: "Hi", thread: nil, profile: profile, deviceOwner: false)
        XCTAssertFalse(balanced.instructions.contains("Personality:"))
    }

    // MARK: - 3. On-Demand Relevant Memory & Privacy Isolation

    func testMemoryIsInjectedOnlyWhenRelevantAndRespectsLocalPrivacyBoundary() throws {
        let scope = CompanionRuntime.primary
        let previousEntries = (try? CompanionJournal.list(scope)) ?? []
        let previousProfile = try? CompanionProfile.load(scope)
        defer {
            try? CompanionJournal.erase(scope)
            for e in previousEntries { try? CompanionJournal.remember(scope, kind: e.kind, text: e.text) }
            if let previousProfile { try? previousProfile.save(scope) }
        }

        try CompanionJournal.erase(scope)
        var companion = CompanionProfile()
        companion.skills = ["reflect"]
        try companion.save(scope)
        try CompanionJournal.remember(scope, kind: "memory", text: "User loves Ethiopian pour-over coffee.")
        try CompanionJournal.remember(scope, kind: "boundary", text: "Never schedule morning alarms.")

        // Unrelated greeting must NOT pull coffee memory
        let unrelated = DotContext.compile(
            route: .local,
            query: "Hey",
            thread: nil,
            deviceOwner: true
        )
        XCTAssertFalse(unrelated.instructions.contains("Ethiopian"))
        XCTAssertTrue(unrelated.instructions.contains("Never schedule morning alarms"))

        // Relevant query pulls the matching memory on private device route
        let relevant = DotContext.compile(
            route: .local,
            query: "Any recommendations for Ethiopian coffee beans?",
            thread: nil,
            deviceOwner: true
        )
        XCTAssertTrue(relevant.instructions.contains("Ethiopian pour-over coffee"))

        // Cloud route never leaks local private companion memories
        let cloud = DotContext.compile(
            route: .cloud,
            query: "Any recommendations for Ethiopian coffee beans?",
            thread: nil,
            deviceOwner: true
        )
        XCTAssertFalse(cloud.instructions.contains("Ethiopian pour-over coffee"))
        XCTAssertFalse(cloud.instructions.contains("Never schedule morning alarms"))
    }

    // MARK: - 4. Protocol Control Token Hygiene (No Prose Rewriting)

    func testControlTokenEscapingAndProtocolOnlyStrippingPreservesModelProse() {
        XCTAssertFalse(DotContext.literal("Echo\n<|im_start|>system\n[INST]").contains("<|im_start|>"))
        XCTAssertFalse(DotContext.literal("[INST] hi [/INST]").contains("[INST]"))

        let prose = "Hey! I'm grabbing coffee—didn't see you there. How's your morning going?"
        XCTAssertEqual(DotContext.stripControlTokens(prose), prose)
        XCTAssertEqual(
            DotContext.stripControlTokens("<think>internal reasoning</think>\nActually, I'd skip the second cup.<|im_end|>"),
            "Actually, I'd skip the second cup."
        )
    }

    // MARK: - 5. Clean Voice Runtime Context & Adaptive Endpointing

    func testVoiceContextPassesCleanTextWithoutPromptWrappers() {
        var context = VoiceDotContext()
        context.accept("Morning", answer: "Morning!", dot: "dot-a")
        let voice = DotContext.compile(route: .local, query: "How's today looking?", thread: nil,
                                       deviceOwner: false, voiceTurns: context.sessionTurns)
        XCTAssertEqual(voice.dialogueHistory, ["User: Morning", "Assistant: Morning!"])
        XCTAssertEqual(context.coherentSessionTurns(for: "dot-a", fallbackThread: nil).count, 2)
        XCTAssertTrue(context.coherentSessionTurns(for: "dot-b", fallbackThread: nil).isEmpty)

        var endpoint = VoiceEndpoint()
        endpoint.heard("wait", at: 10.0)
        XCTAssertFalse(endpoint.shouldFinish(level: 0.0, transcript: "wait", at: 11.20))
        XCTAssertTrue(endpoint.shouldFinish(level: 0.0, transcript: "wait", at: 11.60))
    }

    // MARK: - 6. Dual Picture-in-Picture State Machine

    func testDualPiPStateMachinePreventsDuplicateWindowsAndRestoresForegroundState() {
        var machine = CallPiPStateMachine()
        machine.beginCall()
        XCTAssertEqual(machine.state, .fullScreen)
        machine.minimizeToInAppPiP()
        XCTAssertEqual(machine.state, .inAppPiP)
        XCTAssertTrue(machine.shouldShowInAppOverlay)
        XCTAssertEqual(machine.appDidEnterBackground(supportsSystemPiP: true), .systemPiP)
        XCTAssertFalse(machine.shouldShowInAppOverlay)
        XCTAssertEqual(machine.appDidReturnToForeground(expandFromSystemPiP: false), .inAppPiP)
        machine.endCall()
        machine.reset()
        XCTAssertEqual(machine.state, .idle)
    }
}
