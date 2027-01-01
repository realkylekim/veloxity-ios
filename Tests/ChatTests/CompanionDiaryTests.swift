import AVFoundation
import Metal
import CryptoKit
import SwiftUI
import XCTest
@testable import Veloxity

@MainActor final class CompanionDiaryTests: XCTestCase {
    private var folder: URL!
    private let key = SymmetricKey(size: .bits256)
    private var taipei: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Asia/Taipei")!
        value.firstWeekday = 2
        return value
    }
    private func date(_ day: Int, _ hour: Int = 10, _ minute: Int = 0) -> Date {
        taipei.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "diary-" + UUID().uuidString)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func store(_ scope: String = "owner") -> CompanionDiaryStore {
        let store = CompanionDiaryStore(directory: folder, keyProvider: { [key] in key })
        store.bind(scope, temporary: false)
        return store
    }
    private func entry(_ c: CompanionCharacter, _ day: Int, _ title: String) -> CompanionDiaryEntry {
        .init(id: UUID(), character: c.id, day: CompanionDay.key(date(day), calendar: taipei), date: date(day),
              title: title, body: "I kept thinking about it on the way back.")
    }
    private func talk(_ writer: CompanionDiaryWriter, _ c: CompanionCharacter, _ day: Int, word: String = "piano") {
        for i in 0..<3 {
            writer.record(c, user: "I practised the \(word) again tonight, part \(i)", reply: "You sound tired but pleased.",
                          onDevice: true, date: date(day, 20, i))
        }
    }
    private func writer(_ store: CompanionDiaryStore, _ reply: @escaping CompanionDiaryWriter.Generate) -> CompanionDiaryWriter {
        let calendar = taipei
        return CompanionDiaryWriter(store: store, calendar: { calendar }, generator: { reply })
    }
    private let good = "Small hours\n\nI heard how stubborn they can be tonight. It made me smile more than I let on."

    // MARK: Counters

    func testCountersComeFromRealLocalDays() {
        let days: Set<String> = ["2026-12-15", "2026-12-16", "2026-12-17", "2026-12-19"]
        XCTAssertEqual(CompanionDay.together(days, now: date(19), calendar: taipei), 5)
        XCTAssertEqual(CompanionDay.streak(days, now: date(19), calendar: taipei), 1)
        XCTAssertEqual(CompanionDay.streak(days, now: date(18), calendar: taipei), 3, "yesterday keeps a streak alive")
        XCTAssertEqual(CompanionDay.streak(days, now: date(21), calendar: taipei), 0)
        XCTAssertEqual(CompanionDay.together([], now: date(19), calendar: taipei), 0)
        XCTAssertEqual(CompanionDay.streak([], now: date(19), calendar: taipei), 0)
        let week = CompanionDay.week(of: date(19), calendar: taipei).map { CompanionDay.key($0, calendar: taipei) }
        XCTAssertEqual(week.first, "2026-12-14"); XCTAssertEqual(week.last, "2026-12-20"); XCTAssertEqual(week.count, 7)
    }

    func testMidnightIsTheListenersMidnight() {
        XCTAssertEqual(CompanionDay.key(date(19, 23, 59), calendar: taipei), "2026-12-19")
        XCTAssertEqual(CompanionDay.key(date(20, 0, 1), calendar: taipei), "2026-12-20")
        var buddhist = Calendar(identifier: .buddhist); buddhist.timeZone = taipei.timeZone
        XCTAssertEqual(CompanionDay.key(date(19), calendar: buddhist), "2026-12-19")
    }

    // MARK: Storage

    func testAccountsNeverShareADiaryAndOutfitsAlwaysDo() throws {
        let first = store(), other = store("someone else")
        XCTAssertTrue(try first.add(entry(.lumine, 18, "Mine")))
        XCTAssertTrue(try other.add(entry(.lumine, 18, "Theirs")))
        first.noteInteractions([date(18)], with: .lumine, calendar: taipei)
        let reopened = store()
        XCTAssertEqual(reopened.entries(for: .lumine).map(\.title), ["Mine"])
        XCTAssertEqual(reopened.entries(for: .ribbon).map(\.title), ["Mine"], "an outfit is the same character")
        XCTAssertTrue(store("someone else").days(for: .lumine).isEmpty)
        reopened.clear(.lumine)
        XCTAssertTrue(store().entries(for: .lumine).isEmpty)
        XCTAssertEqual(store("someone else").entries(for: .lumine).count, 1)
    }

    func testAnotherAccountsFileCannotBeOpened() throws {
        try store().add(entry(.lumine, 18, "Secret"))
        let mine = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        try store("someone else").add(entry(.lumine, 18, "Other"))
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let theirs = try XCTUnwrap(files.first { $0.lastPathComponent != mine.lastPathComponent })
        XCTAssertNil(try Data(contentsOf: mine).range(of: Data("Secret".utf8)), "entries are encrypted")
        try FileManager.default.removeItem(at: theirs)
        try FileManager.default.copyItem(at: mine, to: theirs)
        XCTAssertTrue(store("someone else").entries(for: .lumine).isEmpty)
    }

    func testHeartsNotesAndMemoriesSurviveReopenAndReachHer() throws {
        let first = store(), page = entry(.lumine, 18, "Lantern night")
        try first.add(page)
        XCTAssertNil(first.keepsake(for: .lumine, input: "hi", brief: false))
        first.setHeart(true, on: page.id, for: .lumine)
        first.setNote("  I kept the lantern  ", on: page.id, for: .lumine)
        let cats = CompanionMemory(id: UUID(), text: "Two cats", words: "my two cats woke me up", date: date(17))
        let code = CompanionMemory(id: UUID(), text: "Late-night coder", words: "I code best at night", date: date(18))
        first.learn([cats, code, .init(id: UUID(), text: "two CATS", words: "", date: date(18))], about: .lumine)
        let second = store()
        XCTAssertEqual(second.entries(for: .lumine).first?.note, "I kept the lantern")
        XCTAssertEqual(second.entries(for: .lumine).first?.hearted, true)
        XCTAssertEqual(second.memories(for: .lumine).map(\.text), ["Late-night coder", "Two cats"])
        second.pin(true, memory: cats.id, for: .lumine)
        XCTAssertEqual(second.memories(for: .lumine).first?.id, cats.id)
        let kept = try XCTUnwrap(second.keepsake(for: .lumine, input: "hi", brief: false))
        XCTAssertTrue(kept.contains("I kept the lantern") && kept.contains("Late-night coder"))
        for _ in 0..<3 { second.noteWasOffered(to: .lumine) }
        XCTAssertFalse(try XCTUnwrap(second.keepsake(for: .lumine, input: "hi", brief: false)).contains("I kept the lantern"))
        second.forget(cats.id, for: .lumine)
        second.learn([cats], about: .lumine)
        XCTAssertEqual(second.memories(for: .lumine).map(\.text), ["Late-night coder"], "a deleted memory must not come back")
    }

    func testOlderVaultsAndEntriesStillDecode() throws {
        let raw = #"{"id":"6F1D2C2E-8C0B-4B43-9E2E-4B0B0F2F7A11","character":"lumine","day":"2026-12-18","date":0,"title":"A","body":"B"}"#
        let old = try JSONDecoder().decode(CompanionDiaryEntry.self, from: Data(raw.utf8))
        XCTAssertNil(old.feeling); XCTAssertNil(old.quote)
    }

    func testQuotesAndMemoriesNeedRealWords() {
        let turns: [CompanionDiaryWriter.Exchange] = [.init(user: "I always code after midnight, it is quiet then", reply: "Mm.", date: date(18)),
                                                      .init(user: "cilantro tastes like soap to me", reply: "Ha.", date: date(18))]
        let raw = """
        Mood: late night
        Line: I always code after midnight
        Remember: Late-night coder = I always code after midnight
        Remember: Hates cilantro = cilantro tastes like soap
        Remember: Has a dog = my dog is called Rex
        """
        let found = CompanionDiaryWriter.details(raw, turns: turns, hour: 23)
        XCTAssertEqual(found.mood, .lateNight)
        XCTAssertEqual(found.quote, "I always code after midnight")
        XCTAssertEqual(found.memories.map(\.text), ["Late-night coder", "Hates cilantro"])
        XCTAssertNotEqual(CompanionDiaryWriter.details(raw, turns: turns, hour: 14).mood, .lateNight, "moods agree with the clock")
        XCTAssertTrue(CompanionDiaryWriter.details("", turns: turns, hour: 14).memories.isEmpty)
    }

    func testOneEntryPerLocalDayAcrossReopen() throws {
        XCTAssertTrue(try store().add(entry(.lumine, 18, "First")))
        XCTAssertFalse(try store().add(entry(.lumine, 18, "Second")))
        XCTAssertTrue(try store().add(entry(.lumine, 19, "Next day")))
        XCTAssertEqual(store().entries(for: .lumine).map(\.title), ["Next day", "First"])
    }

    func testTemporaryChatLeavesNothing() async {
        let store = store(); store.bind("owner", temporary: true)
        let writer = writer(store) { [good] _, _ in good }
        talk(writer, .lumine, 18)
        await writer.write(.lumine)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    // MARK: Writing

    func testWritesOncePerDayFromThatCharactersTurns() async {
        var prompts = [String]()
        let store = store()
        let writer = writer(store) { [good] instruction, prompt in prompts.append(instruction + prompt); return good }
        talk(writer, .lumine, 18, word: "piano")
        await writer.write(.lumine)
        await writer.write(.lumine)
        XCTAssertEqual(prompts.count, 2, "one page and one closer look, then nothing more for that day")
        XCTAssertTrue(prompts[0].contains("piano"))
        XCTAssertEqual(store.entries(for: .lumine).first?.title, "Small hours")
        XCTAssertEqual(store.entries(for: .lumine).first?.day, "2026-12-18")
        XCTAssertEqual(store.days(for: .lumine), ["2026-12-18"])
    }

    func testOnlineTurnsCountAsADayButAreNeverReflectedOn() async {
        let store = store()
        let writer = writer(store) { _, _ in XCTFail("online text reached the local diary"); return "" }
        for i in 0..<6 {
            writer.record(.lumine, user: "A long online message number \(i)", reply: "Reply", onDevice: false, date: date(18, 9, i))
        }
        await writer.write(.lumine)
        XCTAssertEqual(store.days(for: .lumine), ["2026-12-18"])
        XCTAssertTrue(store.entries(for: .lumine).isEmpty)
    }

    func testShortTalkAndUnusableOutputLeaveNoEntry() async {
        let store = store()
        var calls = 0
        let writer = writer(store) { _, _ in calls += 1; return "<think>They want a diary" }
        writer.record(.lumine, user: "hi", reply: "Hey.", onDevice: true, date: date(18))
        await writer.write(.lumine)
        XCTAssertEqual(calls, 0)
        talk(writer, .lumine, 18)
        await writer.write(.lumine)
        XCTAssertEqual(calls, 2, "one retry, then give up")
        XCTAssertTrue(store.entries(for: .lumine).isEmpty)
    }

    func testClearingMemoryDuringWritingWins() async {
        let store = store()
        var writer: CompanionDiaryWriter!
        writer = self.writer(store) { [good] _, _ in writer?.clear(.lumine); return good }
        talk(writer, .lumine, 18)
        await writer.write(.lumine)
        XCTAssertTrue(store.entries(for: .lumine).isEmpty)
    }

    func testParserRejectsReasoningTranscriptsAndLabels() {
        let turns = [CompanionDiaryWriter.Exchange(user: "I practised the piano for an hour tonight", reply: "You must be proud of that.", date: .now)]
        func parse(_ text: String) -> String? { CompanionDiaryWriter.parse(text, turns: turns, name: "Lumine").map { $0.title + "|" + $0.body } }
        XCTAssertEqual(parse("**Late keys**\n\nI could hear the scales in how they talked."), "Late keys|I could hear the scales in how they talked.")
        XCTAssertEqual(parse("<think>plan the entry</think>Late keys\n\nI could hear the scales in how they talked."), "Late keys|I could hear the scales in how they talked.")
        XCTAssertEqual(parse("標題：晚安曲\n\n我聽得出來，今晚的練習讓這個人很開心。"), "晚安曲|我聽得出來，今晚的練習讓這個人很開心。")
        XCTAssertNil(parse("Late keys"))
        XCTAssertNil(parse("Late keys\nThey said: hello there\nI said: hello to you too"))
        XCTAssertNil(parse("Summary\nThe user talked about practising the piano tonight."))
        XCTAssertNil(parse("Late keys\nI practised the piano for an hour tonight. You must be proud of that."))
    }

    /// Browsing the overview and switching characters both keep each conversation.
    func testOverviewAndSwitchingKeepEachSession() async throws {
        var seen = [String: [String]]()
        let model = CompanionExperience(deviceReply: { _, input, history, _, _ in
            seen[input] = history
            return "I heard you."
        })
        func say(_ text: String) async throws {
            model.prompt = text
            model.submit()
            let deadline = ContinuousClock.now + .seconds(3)
            while seen[text] == nil || model.reply.isEmpty, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try await Task.sleep(for: .milliseconds(60))
        }
        model.choosingCharacter = true
        model.select(.lumine)
        model.choosingCharacter = false
        try await say("lantern question")
        let revision = model.revision
        model.prompt = "unsent"
        model.pauseListening()
        XCTAssertEqual(model.character, .lumine)
        XCTAssertEqual(model.revision, revision, "the stage must not reload")
        XCTAssertEqual(model.prompt, "unsent")
        try await say("second question")
        XCTAssertTrue(try XCTUnwrap(seen["second question"]).joined().contains("lantern question"))

        model.choosingCharacter = true
        model.select(.ribbon)
        model.choosingCharacter = false
        try await say("third question")
        let third = try XCTUnwrap(seen["third question"]).joined()
        XCTAssertTrue(third.contains("lantern question") && third.contains("second question"), "changing clothes keeps the conversation")
        model.interrupt()
    }

    // MARK: Screens

    func testShareTextContainsOnlyTheSelectedEntry() {
        let text = CompanionDiaryShare.text(entry(.lumine, 18, "Lantern night"), look: .lumine)
        XCTAssertTrue(text.contains("Lantern night") && text.contains("I kept thinking"))
        XCTAssertEqual(text.components(separatedBy: "\n").count, 4)
    }

    func testRelativeDayUsesWholeDays() {
        let late = CompanionDiaryEntry(id: UUID(), character: "lumine", day: "2026-12-18", date: date(18, 23, 50), title: "", body: "")
        let yesterday = CompanionOverview.relative(late, now: date(19, 0, 10), calendar: taipei)
        XCTAssertNotEqual(yesterday, CompanionOverview.relative(late, now: date(18, 23, 55), calendar: taipei))
    }

    /// Renders each page with a temporary diary so the layout can be reviewed.
    func testPageSnapshots() async throws {
        let store = store()
        let today = Date()
        func ago(_ n: Int) -> Date { Calendar.current.date(byAdding: .day, value: -n, to: today)! }
        store.noteInteractions([4, 3, 2, 0].map(ago), with: .lumine)
        let samples = [(2, "The long way home", "They said the rain had stopped, and asked for the long way home. I pretended to check the map. I already knew which road was slower."),
                       (3, "Piano, again", "The same eight bars, all evening. I could hear the exact moment they stopped being annoyed and started listening."),
                       (4, "A new name", "I told them about the third Captain. They laughed before I reached the end.")]
        for (n, title, body) in samples {
            try store.add(.init(id: UUID(), character: "lumine", day: CompanionDay.key(ago(n)), date: ago(n), title: title, body: body,
                                mood: CompanionMood.allCases[n].rawValue, quote: n == 2 ? "Can we take the long way home?" : nil))
        }
        let entries = store.entries(for: .lumine)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func shot(_ name: String, _ view: some View, offset: CGFloat = 0) async throws {
            let window = UIWindow(windowScene: scene)
            window.overrideUserInterfaceStyle = .dark
            window.rootViewController = UIHostingController(rootView: view)
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            try await Task.sleep(for: .milliseconds(1300))
            if offset > 0 {
                func tree(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(tree) }
                let scroll = tree(window).compactMap { $0 as? UIScrollView }.max { $0.contentSize.height < $1.contentSize.height }
                scroll?.setContentOffset(.init(x: 0, y: offset), animated: false)
                try await Task.sleep(for: .milliseconds(600))
            }
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            let attachment = XCTAttachment(image: image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        }
        try await shot("overview", CompanionOverview(look: .lumine, store: store))
        try await shot("overview-empty", CompanionOverview(look: .lumine, store: self.store("nobody")))
        for look in [CompanionCharacter.lumine, .ribbon] {
            for (i, y) in [0, 330, 1000].enumerated() {
                try await shot("profile-\(look.id)-\(i)", NavigationStack { CompanionProfilePage(look: look) }, offset: CGFloat(y))
            }
        }
        try await shot("diary", NavigationStack { CompanionDiaryPage(look: .lumine, store: store, selected: entries[1].id) })
        try await shot("share", CompanionDiaryShare(entry: entries[1], look: .lumine))
    }
}

extension CompanionDiaryTests {
    func testFilmTravelsThereAndBackAndHandsTheSpeakerBack() async throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let session = AVAudioSession.sharedInstance()
        let before = session.category
        let mode = session.mode, options = session.categoryOptions
        let film = CompanionFilm()
        defer { film.close() }
        var quieted = 0
        film.quiet = { quieted += 1 }
        film.prepare(.ribbon)
        XCTAssertEqual(film.isAvailable, CompanionFilm.url(for: .ribbon) != nil)
        film.prepare(.lumine)
        XCTAssertTrue(film.isAvailable)

        func step(_ dt: Float = 1 / 60) -> (portal: CompanionFilm.Portal, picture: MTLTexture?, owner: CVMetalTexture?)? {
            film.advance(dt, device: device, view: 0.46, heart: 0.26, fade: [0.29, 0.5], rise: 0, time: 1, reduced: false)
        }
        XCTAssertNil(step(), "Nothing is drawn until it is asked for")
        // Give the decoder its head start, as opening the page does.
        try await Task.sleep(for: .seconds(1))
        _ = step()
        film.play()
        XCTAssertEqual(quieted, 1)
        var peak: Float = 0, blank = 0
        var lastTime = -Double.infinity
        var changes = 0
        for _ in 0..<110 {
            let frame = try XCTUnwrap(step())
            peak = max(peak, frame.portal.state.y)
            if frame.picture != nil, let time = film.pictureTime {
                XCTAssertGreaterThanOrEqual(time, lastTime)
                if time > lastTime { changes += 1 }
                lastTime = time
            }
            if frame.portal.film.w > 0, frame.picture == nil { blank += 1 }
            try await Task.sleep(for: .milliseconds(16))
        }
        XCTAssertEqual(blank, 0, "The film never takes over without a picture")
        XCTAssertGreaterThan(changes, 3, "A single still is not playback")
        XCTAssertGreaterThan(lastTime, 0.3)
        XCTAssertGreaterThan(peak, 0.9)
        XCTAssertEqual(film.clock, 1)
        XCTAssertEqual(film.presence, 1)

        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertTrue(film.isPlaying, "Another player's ending is not ours")
        film.stop()
        XCTAssertFalse(film.isPlaying)
        var last: Float = 1, frames = 0
        while step() != nil, frames < 200 { XCTAssertLessThan(film.clock, last); last = film.clock; frames += 1 }
        XCTAssertEqual(Float(frames) / 60, CompanionFilm.closing, accuracy: 0.1)
        XCTAssertFalse(film.isOpen)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(session.category, before)

        film.play(); _ = step()
        try await Task.sleep(for: .milliseconds(200))
        film.cut()
        film.play(); _ = step(); film.cut()
        XCTAssertFalse(film.isOpen)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(session.category, before)
        XCTAssertEqual(session.mode, mode)
        XCTAssertEqual(session.categoryOptions, options)
        film.close()
        XCTAssertFalse(film.isAvailable)
        XCTAssertNil(step())
    }
}
