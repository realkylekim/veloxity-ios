import XCTest
@testable import Veloxity

/// Titles, skills, the crew, and what they show on the Home Screen and the wrist.
@MainActor final class DeskTests:XCTestCase {
    private var base:URL!
    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("desk-" + UUID().uuidString)
        try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at:base) }
    private func until(_ condition:@MainActor () -> Bool,file:StaticString = #filePath,line:UInt = #line) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTFail("Timed out",file:file,line:line)
    }

    // MARK: Titles

    private let baking:[ConversationTitles.Passage] = [
        .init(user:true,text:"hey"), .init(user:false,text:"Hello. What would you like to do?"),
        .init(user:true,text:"My sourdough starter smells like acetone"),
        .init(user:false,text:"A sourdough starter smells of acetone when it is hungry. Feed the starter more often."),
        .init(user:true,text:"How much rye flour for the starter?"), .init(user:false,text:"Use 20 g of rye flour each time you feed the starter."),
    ]
    func testATitleCoversTheWholeConversation() throws {
        let title = try XCTUnwrap(ConversationTitles.local(baking))
        XCTAssertTrue(title.localizedCaseInsensitiveContains("starter"),title)
        XCTAssertFalse(title.localizedCaseInsensitiveContains("hey"),title)
        let digest = try XCTUnwrap(ConversationTitles.digest(baking))
        XCTAssertTrue(digest.prompt.contains("rye flour"),"The model reads the latest turns too")
        XCTAssertTrue(ConversationTitles.drifted("Greeting",passages:baking,since:2))
        XCTAssertFalse(ConversationTitles.drifted("Sourdough starter",passages:baking,since:2))
    }
    func testLaterLooksAtATitleAreFurtherApart() {
        XCTAssertFalse(ConversationTitles.due(turns:1,named:nil))
        XCTAssertTrue(ConversationTitles.due(turns:2,named:nil))
        XCTAssertFalse(ConversationTitles.due(turns:4,named:2))
        XCTAssertTrue(ConversationTitles.due(turns:6,named:2))
        XCTAssertFalse(ConversationTitles.due(turns:24,named:20))
        XCTAssertTrue(ConversationTitles.due(turns:30,named:20))
    }
    func testATitleThatOnlyRepeatsTheOpeningIsRefused() {
        let talk:[ConversationTitles.Passage] = [.init(user:true,text:"Can you compare three tents for a winter hike in Norway"),.init(user:false,text:"Tents differ in weight.")]
        XCTAssertFalse(ConversationTitles.accepts("Can you compare three",for:talk))
        XCTAssertFalse(ConversationTitles.accepts("Quarterly revenue",for:talk))
        XCTAssertTrue(ConversationTitles.accepts("Winter tents for Norway",for:talk))
        XCTAssertEqual(ConversationTitles.provisional("Hi! Can you help me plan a garden party? There are 20 guests."),"Plan a garden party")
        XCTAssertEqual(ConversationTitles.provisional("請問可以幫我規劃京都三天行程嗎？"),"規劃京都三天行程")
    }

    // MARK: Skills

    func testLongSkillsOnlyJoinTheRequestsTheyFit() {
        let short = SkillRouter.Skill(name:"Tone",about:"House tone",body:"Write plainly.")
        let database = SkillRouter.Skill(name:"Postgres",about:"Checks schemas, indexes and queries for Postgres.",body:"Index rules. " + String(repeating:"Look at the query plan. ",count:60))
        let copy = SkillRouter.Skill(name:"Copywriting",about:"Writes page copy and headlines.",body:"Copy rules. " + String(repeating:"Lead with the promise. ",count:60))
        let query = SkillRouter.choose([short,database,copy],for:"Why is my Postgres query slow?",room:2600)
        XCTAssertTrue(query.contains { $0.contains("Write plainly.") })
        XCTAssertTrue(query.contains { $0.contains("Index rules.") })
        XCTAssertFalse(query.contains { $0.contains("Copy rules.") })
        XCTAssertLessThanOrEqual(query.joined().count,2800)
        XCTAssertEqual(SkillRouter.choose([database],for:"Good morning",room:2600),[])
    }
    func testTheShelfHasNoDuplicatesAndEverySkillNamesItsSource() {
        let shelf = SkillSource.catalog
        XCTAssertEqual(Set(shelf.map(\.slug)).count,shelf.count)
        XCTAssertGreaterThanOrEqual(shelf.filter(\.standsAlone).count,20)
        XCTAssertTrue(shelf.filter(\.popular).allSatisfy(\.standsAlone))
        for skill in shelf { XCTAssertFalse(skill.name.isEmpty); XCTAssertNotNil(UIImage(icon:skill.symbol),skill.symbol) }
    }

    // MARK: Crew

    private func desk(_ width:Int = 2,_ answer:@escaping @MainActor (LocalThread) async throws -> String) -> CrewDesk {
        CrewDesk(base:base,width:{ width }) { thread,_,_,_,_ in .init(text:try await answer(thread)) }
    }
    func testAListBecomesSeparateTasksAndEachFindsItsMember() async throws {
        let desk = desk { "Did it.\n\nHere: " + ($0.turns.first?.content ?? "") }
        try desk.connect("tester")
        let runs = try desk.hand("- Compare the prices of three phones\n- Write an email to my landlord",to:[],among:CrewMember.standing)
        XCTAssertEqual(runs.count,2)
        XCTAssertEqual(CrewDesk.split("One thing.\n- a\n- b").count,1,"Only a pure list is split")
        try await until { desk.runs.allSatisfy { $0.state == .done } }
        XCTAssertEqual(desk.runs.first?.line,"Did it.")
        XCTAssertTrue(ThreadLink.visible(try ChatArchive(user:"tester",base:base).threads).isEmpty,"Crew threads stay out of the chats")
        try desk.follow(runs[0].id,"Only the cheapest")
        try await until { desk.runs.allSatisfy { $0.state == .done } }
        XCTAssertEqual(try ChatArchive(user:"tester",base:base).threads.first { $0.id == runs[0].thread }?.turns.map(\.role),["user","assistant","user","assistant"])
    }
    func testStoppedFailedAndInterruptedTasks() async throws {
        var fail = true
        let first = desk(1) { thread in
            if thread.turns.first?.content == "Break" { if fail { throw ChatFault(status:0,message:"No luck") }; return "Fixed." }
            try await Task.sleep(for:.seconds(30)); return "Late."
        }
        try first.connect("tester")
        let broken = try XCTUnwrap(first.hand("Break",to:[],among:[]).first)
        try await until { first.runs.first?.state == .failed }
        fail = false
        first.retry(broken.id)
        try await until { first.runs.first?.state == .done }
        let slow = try XCTUnwrap(first.hand("Wait",to:[],among:[]).first)
        try await until { first.runs.first?.state == .running }
        first.disconnect()
        let second = desk(1) { _ in try await Task.sleep(for:.seconds(30)); return "" }
        try second.connect("tester")
        XCTAssertEqual(second.runs.first { $0.id == slow.id }?.isOpen,true,"An interrupted task goes on")
        try await until { second.runs.first?.state == .running }
        second.stop(slow.id)
        try await until { second.runs.first?.state == .stopped }
        second.disconnect()
    }

    // MARK: Home Screen

    func testTheHomeScreenGetsTitlesButNothingPrivate() {
        func thread(_ title:String,_ edit:(inout LocalThread) -> Void = { _ in }) -> LocalThread {
            var value = LocalThread(title:title,turns:[LocalTurn(role:"user",content:"secret words")]); edit(&value); return value
        }
        let snapshot = DeskPublisher.snapshot(threads:[thread("Open"),thread("Pinned") { $0.pinned = true },thread("Locked") { $0.locked = true },
            thread("Gone") { $0.deleted = Date() },thread("Archived") { $0.archived = true },thread("Dot") { $0.bot = true }],
            crew:[CrewRun(title:"Finished",member:"Writer",symbol:"x",kind:"writing",thread:UUID(),state:.done),CrewRun(title:"Busy",member:"Writer",symbol:"x",kind:"writing",thread:UUID(),state:.running)],projects:[])
        XCTAssertEqual(snapshot.chats.map(\.title),["Pinned","Open"])
        XCTAssertEqual(snapshot.work.map(\.title),["Busy","Finished"])
        XCTAssertEqual(snapshot.open,1)
        XCTAssertFalse(String(decoding:(try? JSONEncoder().encode(snapshot)) ?? Data(),as:UTF8.self).contains("secret"))
    }
    func testOnlyKnownLinksOpen() throws {
        let id = UUID()
        for link in [DeskLink.health,.chat,.voice,.crew,.projects,.thread(id)] { XCTAssertEqual(DeskLink(link.url),link) }
        for bad in ["veloxity://thread/","veloxity://thread/../x","veloxity://chat?text=hi","https://chat","veloxity://delete"] { XCTAssertNil(DeskLink(try XCTUnwrap(URL(string:bad))),bad) }
    }

    // MARK: Wrist

    func testATaskFromTheWristRunsOnceAndCanBeReadAndContinued() async throws {
        let desk = desk { "Answer to " + ($0.turns.last?.content ?? "") }
        func ask(_ request:WristRequest) async throws -> WristReply {
            await WristDesk.handle(try WristRequest.decode(request.encoded()),desk:desk) { "tester" }
        }
        let key = UUID()
        let sent = try await ask(.hand(" Plan dinner ",key))
        let id = try XCTUnwrap(sent.receipt)
        let again = try await ask(.hand("Plan dinner",key))
        XCTAssertEqual(again.receipt,id)
        XCTAssertEqual(desk.runs.count,1,"A repeated request is the same task")
        try await until { desk.runs.first?.state == .done }
        let page = try await ask(.answer(id,0))
        XCTAssertEqual(page.text,"Answer to Plan dinner")
        XCTAssertEqual(page.tasks?.first?.state,"done")
        let more = try await ask(.follow(id,"Vegetarian",UUID()))
        XCTAssertEqual(more.receipt,id)
        try await until { desk.runs.first?.state == .done }
        let next = try await ask(.answer(id,0))
        XCTAssertEqual(next.text,"Answer to Vegetarian")
        let empty = try await ask(.hand("  ",UUID())), stranger = try await ask(.answer(UUID().uuidString,0)), odd = try await ask(.act(id,"erase"))
        XCTAssertEqual([empty.error,stranger.error,odd.error],["invalid","missing","invalid"])
        let list = try await ask(.desk)
        XCTAssertLessThan(try JSONEncoder().encode(list).count,60_000)
    }

    // MARK: On-device model

    /// The next question in a conversation reads only what is new, and the answer
    /// is the one a fresh start gives.
    func testTheNextQuestionReusesTheConversation() async throws {
        guard let model = LocalModel.installed.filter({ $0.architecture == "llama" && $0.size < 400_000_000 }).min(by:{ $0.size < $1.size }) else { throw XCTSkip("Needs a small installed model") }
        let rules = "You are a helpful assistant. " + String(repeating:"Keep answers short and clear. ",count:40)
        func ask(_ history:[String],_ prompt:String,_ scope:String?) async throws -> (String,LocalRun) {
            try await LocalEngine.shared.generate(url:model.url,instruction:rules,history:history,prompt:prompt,limit:24,greedy:true,conversation:scope) { _ in }
        }
        let first = try await ask([],"Name a color.","one")
        let history = ["User: Name a color.","Assistant: " + first.0]
        let warm = try await ask(history,"Name an animal.","one")
        let other = try await ask(history,"Name an animal.","two")
        XCTAssertGreaterThan(warm.1.storageMetrics?.prefixTokens ?? 0,200)
        XCTAssertEqual(other.1.storageMetrics?.prefixTokens,0,"Another conversation starts from nothing")
        XCTAssertEqual(warm.0,other.0)
        XCTAssertLessThan(warm.1.prefillSeconds ?? 9,(other.1.prefillSeconds ?? 0) * 0.6)
        print("QA reuse",warm.1.storageMetrics?.prefixTokens ?? 0,"of",warm.1.promptTokens ?? 0,"warm",warm.1.prefillSeconds ?? 0,"cold",other.1.prefillSeconds ?? 0,"peak",warm.1.peakBytes ?? 0)
        await LocalEngine.shared.releaseWeights()
    }
}
