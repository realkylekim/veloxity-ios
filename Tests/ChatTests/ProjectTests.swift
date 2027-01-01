import XCTest
@testable import Veloxity

@MainActor final class ProjectTests:XCTestCase {
    private var base:URL!
    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("projects-" + UUID().uuidString)
        try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at:base) }

    private func store() throws -> ChatArchive { try ChatArchive(user:"tester",base:base) }
    private func until(_ condition:@MainActor () -> Bool,file:StaticString = #filePath,line:UInt = #line) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTFail("Timed out",file:file,line:line)
    }

    func testTheLeadsAnswerSeparatesWordsFromTasks() {
        let brief = ProjectBrief("On it.\n\n**TASK:** Compare venues | List three venues.\nInclude prices.\n2. TASK: Draft invite\n- TASK: ")
        XCTAssertEqual(brief.words,"On it.")
        XCTAssertEqual(brief.jobs,[.init(title:"Compare venues",brief:"List three venues.\nInclude prices."),.init(title:"Draft invite",brief:"Draft invite")])
        XCTAssertTrue(ProjectBrief("Just an answer about a TASK: here.").jobs.isEmpty)
        XCTAssertEqual(ProjectBrief((1...9).map { "TASK: \($0)a | b" }.joined(separator:"\n")).jobs.count,ProjectBrief.most)
    }
    func testAnUnfinishedTaskLineIsNeverShown() {
        let whole = "Sure.\nTASK: Plan | Do it"
        for end in 0...whole.count {
            let shown = ProjectBrief.shown(String(whole.prefix(end)))
            XCTAssertTrue("Sure.".hasPrefix(shown),shown)
        }
        XCTAssertEqual(ProjectBrief.shown("The plan"),"The plan")
    }
    func testRequestsStartWithThePersonAndAlternate() {
        let turns = [("assistant","Hi"),("user","A"),("assistant","B"),("assistant","C"),("user","D")].map { LocalTurn(role:$0.0,content:$0.1) }
        let result = ProjectDesk.alternating(turns)
        XCTAssertEqual(result.map(\.role),["user","assistant","user"])
        XCTAssertEqual(result[1].content,"B\n\nC")
    }

    func testWorkRunsInItsOwnThreadsAndReportsBackWhenTheRoomIsQuiet() async throws {
        var running = 0, peak = 0
        let desk = ProjectDesk(base:base,width:{ 2 }) { thread,_,_,_,_ in
            if thread.desk == LocalThread.leadRole { return .init(text:"Starting.\nTASK: One | a\nTASK: Two | b\nTASK: Three | c") }
            running += 1; peak = max(peak,running)
            try await Task.sleep(for:.milliseconds(40))
            running -= 1
            if thread.title == "Two" { throw ChatFault(status:0,message:"No luck") }
            return .init(text:"Finished \(thread.title).")
        }
        try desk.connect("tester")
        let project = try desk.create(Project(name:" Launch "),greeting:"Sam")
        XCTAssertEqual(project.name,"Launch")
        let lead = try XCTUnwrap(project.lead)
        var thread = try XCTUnwrap(store().threads.first { $0.id == lead })
        XCTAssertEqual(thread.turns.count,2)
        XCTAssertTrue(ThreadLink.visible(try store().threads).isEmpty)
        thread.turns.append(LocalTurn(role:"user",content:"Go"))
        desk.hold(lead,true)
        let answer = try await desk.reply(in:project.id,thread:thread,personal:"",effort:"auto") { _ in }
        XCTAssertEqual(answer.text,"Starting.")
        XCTAssertEqual(answer.errands.count,3)
        try await until { desk.project(project.id)?.open == 0 }
        XCTAssertEqual(peak,2)
        XCTAssertEqual(desk.project(project.id)?.errands.map(\.state),[.done,.failed,.done])
        XCTAssertEqual(try store().threads.first { $0.id == lead }?.turns.count,2,"Results wait for the answer")
        desk.hold(lead,false)
        try await until { desk.project(project.id)?.unread == true }
        try await until { (try? self.store().threads.first { $0.id == lead }?.turns.count) == 5 }
        let one = try XCTUnwrap(desk.project(project.id)?.errands.first)
        XCTAssertEqual(try store().threads.first { $0.id == one.thread }?.turns.map(\.content),["a","Finished One."])
        desk.retry(try XCTUnwrap(desk.project(project.id)).errands[1].id)
        XCTAssertEqual(desk.project(project.id)?.open,1)
        try await until { desk.project(project.id)?.open == 0 }
    }
    func testInterruptedWorkContinuesAndStoppedWorkStays() async throws {
        let first = ProjectDesk(base:base,width:{ 1 }) { thread,_,_,_,_ in
            if thread.desk == LocalThread.leadRole { return .init(text:"TASK: One | a\nTASK: Two | b") }
            try await Task.sleep(for:.seconds(60))
            return .init(text:"never")
        }
        try first.connect("tester")
        let project = try first.create(Project(name:"Trip"),greeting:nil)
        var thread = try XCTUnwrap(store().threads.first { $0.id == project.lead })
        thread.turns.append(LocalTurn(role:"user",content:"Go"))
        let answer = try await first.reply(in:project.id,thread:thread,personal:"",effort:"auto") { _ in }
        XCTAssertFalse(answer.text.isEmpty)
        first.stop(answer.errands[1])
        first.disconnect()
        let second = ProjectDesk(base:base,width:{ 1 }) { _,_,_,_,_ in .init(text:"Done now.") }
        try second.connect("tester")
        try await until { second.project(project.id)?.open == 0 }
        XCTAssertEqual(second.project(project.id)?.errands.map(\.state),[.done,.stopped])
    }
    func testNamesStayInStepWithTheLibraryAndDeletingKeepsFiledChats() throws {
        let archive = try store()
        try LibraryIndex(projects:["Ideas"]).save(in:archive)
        var chat = LocalThread(title:"Chat"); chat.project = "Ideas"
        try archive.store(chat)
        let desk = ProjectDesk(base:base,width:{ 1 }) { _,_,_,_,_ in .init(text:"") }
        try desk.connect("tester")
        let found = try XCTUnwrap(desk.projects.first)
        XCTAssertEqual(found.name,"Ideas")
        XCTAssertNotNil(desk.objection(to:"ideas"))
        XCTAssertThrowsError(try desk.create(Project(name:"IDEAS"),greeting:nil))
        let lead = try desk.lead(of:found.id)
        XCTAssertEqual(try desk.lead(of:found.id),lead)
        var draft = found; draft.name = "Plans"
        try desk.edit(found.id,to:draft,files:[:])
        XCTAssertEqual(try LibraryIndex.load(in:store()).projects,["Plans"])
        XCTAssertTrue(try store().threads.allSatisfy { $0.project == "Plans" })
        XCTAssertEqual(desk.chats(in:found.id).map(\.title),["Chat"])
        try desk.delete(found.id)
        XCTAssertTrue(desk.projects.isEmpty)
        XCTAssertTrue(try LibraryIndex.load(in:store()).projects.isEmpty)
        let threads = try store().threads
        XCTAssertNil(threads.first { $0.id == chat.id }?.deleted)
        XCTAssertNotNil(threads.first { $0.id == lead }?.deleted)
    }
}
