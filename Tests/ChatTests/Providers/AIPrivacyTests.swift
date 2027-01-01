import XCTest
@testable import Veloxity

final class AIPrivacyTests:AIEngineCase {
    func testMasks() throws {
        let values = ["a+b@example.com","4111 1111 1111 1111","GB82 WEST 1234 5698 7654 32",
                      "A123456789","11010519491231002X","123-45-6789","1234 5678 9012","900101-1234567",
                      "+1 (415) 555-0123","25.03301, 121.56540","sk-testvalue1234","Zp7QaKs3w9BegMjO0D7Uk5YvC",
                      "-----BEGIN RSA PRIVATE KEY-----\nabc\n-----END RSA PRIVATE KEY-----"]
        for (i,value) in values.enumerated() {
            var mask = ShieldSession()
            let covered = mask.preview(value).text
            XCTAssertNotEqual(covered,value,"sample \(i)")
            XCTAssertEqual(try mask.restore(covered),value)
            XCTAssertEqual(mask.preview(value).text,covered)
        }
        for label in ["password","密碼","密码","パスワード","비밀번호","mot de passe","Passwort","contraseña","password","senha","wachtwoord","كلمة المرور","סיסמה"] {
            var mask = ShieldSession()
            let covered = mask.preview(label + ": sample")
            XCTAssertEqual(covered.spans.map(\.kind),[.credential])
            XCTAssertEqual(covered.spans.first?.original,"sample")
            XCTAssertEqual(try mask.restore(covered.text),label + ": sample")
        }
        XCTAssertFalse(AIMask.iban("GB83 WEST 1234 5698 7654 32"))
        XCTAssertFalse(AIMask.luhn("4111111111111112"))
    }
    /// "Always" is written into the provider while the question is still on its way. It must arrive.
    func testAlwaysAllowsThisQuestionToo() async throws {
        let p = provider(), engine = engine!
        try await engine.registry.put(p)
        var a = ask([.model(p.models[0].id)],"Hello"); a.labelled.additional = [.photos]
        a.permission = { q in var now = q.provider; now.grants.answers[.photos] = .allow; try? await engine.registry.put(now); return true }
        let said = try await answer(a); XCTAssertEqual(said.text,"Hello")
        // Anything else that changed meanwhile was never agreed to.
        try await engine.registry.put(p)
        a.permission = { q in var now = q.provider; now.grants.answers[.photos] = .allow; now.base = "https://elsewhere.invalid"; try? await engine.registry.put(now); return true }
        await failure(.notAllowed) { _ = try await self.answer(a) }
        try await engine.registry.put(p)
        a.permission = { q in var now = q.provider; now.grants.answers[.photos] = .never; try? await engine.registry.put(now); return true }
        await failure(.notAllowed) { _ = try await self.answer(a) }
    }
    /// The list of tools comes from the app itself. Only what a tool found is worth a question.
    func testAListOfToolsIsNoResult() {
        func kinds(_ name:String) -> Set<AIDatum> {
            AILabelled(AIRequest(model:"m",messages:[AIMessage(.tool,[.result(AIToolResult(id:"1",name:name,text:"x"))])])).parts.reduce(into:[]) { $0.formUnion($1.kinds) }
        }
        XCTAssertFalse(kinds(AIToolShelf.name).contains(.toolResults))
        XCTAssertTrue(kinds("reminders_read").contains(.toolResults))
    }
    func testLeavesDatesAndSentences() {
        var mask = ShieldSession()
        for plain in ["Now: 2026-12-27 Sun 15:28, coming days: 2026-12-27 Sun, 2026-12-28 Mon","2027/1/5","type the saved password for this computer","reset password and email","computer_get_capabilities"] { XCTAssertEqual(mask.preview(plain).text,plain) }
        XCTAssertEqual(mask.count,0)
        for (phrase,secret) in [("my password is swordfish","swordfish"),("password hunter2","hunter2"),("密碼是 abc123","abc123")] {
            let covered = mask.preview(phrase)
            XCTAssertEqual(covered.spans.first?.kind,.credential)
            XCTAssertEqual(covered.spans.first?.original,secret)
            XCTAssertFalse(covered.text.contains(secret))
        }
        for number in ["2025550143","202-555-0143","+44 20 7946 0958","0912-345-678","2055-0143-22"] {
            var one = ShieldSession()
            let covered = one.preview(number)
            XCTAssertEqual(covered.spans.map(\.kind),[.phone],number)
            XCTAssertEqual(covered.spans.first?.original,number)
            XCTAssertNotEqual(covered.text,number)
        }
    }
    func testSplitAndToolRestoration() async throws {
        let p = provider()
        try await engine.registry.put(p)
        AIAdapters.all[.custom] = AIFakeAdapter { request,_ in
            let fake = request.messages[0].text
            XCTAssertTrue(fake.hasSuffix(".example")); XCTAssertNotEqual(fake,"test@example.org")
            return [.text(String(fake.prefix(3))),.thinking(String(fake.prefix(4))),.text(String(fake.dropFirst(3))),.thinking(String(fake.dropFirst(4))),
                    .call(.init(id:"t",name:"read",arguments:["list":[.text(fake)]])),.stop(.tools)]
        }
        var input = ask([.model(p.models[0].id)],"test@example.org")
        input.labelled.request.tools = [.init(name:"read",about:"Read",schema:[:])]
        input.outward = []
        let a = try await answer(input)
        XCTAssertEqual(a.text,"test@example.org"); XCTAssertEqual(a.thinking,a.text)
        XCTAssertEqual(a.calls.first?.arguments["list"]?[0]?.text,a.text)
        let export = try await engine.journal.export()
        XCTAssertFalse(String(decoding:export,as:UTF8.self).contains(a.text))
    }
    func testLabelsApprovalAndPreview() async throws {
        var p = provider(); p.grants.previews = true
        try await engine.registry.put(p)
        var a = ask([.model(p.models[0].id)],"test@example.org")
        a.labelled.labels = [[[.health,.memories]]]
        a.permission = { q in
            XCTAssertEqual(q.kinds,[.health,.memories]); XCTAssertEqual(q.parts.first?.part,0); return true
        }
        await failure(.notAllowed) { _ = try await self.answer(a) }
        a.preview = { v in
            XCTAssertEqual(v.masked,1); XCTAssertEqual(v.bytes,v.wire?.httpBody?.count)
            XCTAssertGreaterThan(v.tokens,0); XCTAssertTrue(v.request.messages.first?.text.hasSuffix(".example") == true)
            return true
        }
        _ = try await answer(a)
        p.grants.answers[.memories] = .never; try await engine.registry.put(p)
        await failure(.notAllowed) { _ = try await self.answer(a) }
        let stats = try await engine.usage.query()
        XCTAssertEqual(stats.first?.count,1)
    }
    func testLiteralPlaceholderAndBoundedRestoration() throws {
        var r = AIRequest(model:"",system:"user@example.org",messages:[AIMessage(.user,"⟦email 1⟧")])
        r.extra = ["password":"short"]
        var mask = ShieldSession()
        let request = mask.cover(r)
        XCTAssertTrue(request.system.hasSuffix(".example")); XCTAssertNotEqual(request.system,r.system)
        XCTAssertNotEqual(request.extra["password"],"short"); XCTAssertEqual(try mask.restore(request.extra["password"]?.text ?? ""),"short")
        XCTAssertEqual(try mask.restore("⟦email 1⟧"),"⟦email 1⟧")
        XCTAssertThrowsError(try mask.restore(request.system,limit:14))
        XCTAssertFalse(mask.preview("Authorization: Bearer abcdefgh").text.contains("abcdefgh"))
    }
    func testRing() async throws {
        let id = UUID()
        try await engine.journal.append((0...5000).map { .init(date:Date(),provider:id,model:"a",task:.chat,counts:[:],masked:$0) })
        let copy = try AIJournal(folder:folder)
        let entries = try await JSONDecoder().decode([AIJournal.Entry].self,from:copy.export())
        XCTAssertEqual(entries.count,5000); XCTAssertEqual(entries.first?.masked,1)
        try await copy.clear()
        let cleared = try await copy.export()
        XCTAssertEqual(cleared,Data("[]".utf8))
    }
    func testContextPairsAndSwitch() async throws {
        var m = provider().models[0]
        m.facts[.vision] = AIFact(answer:.no,source:.person)
        let call = AIToolCall(id:"id",name:"lookup",arguments:[:],sealed:"opaque")
        let result = AIToolResult(id:"id",name:"lookup",text:"result")
        let other = AIPart.thinking(text:"secret",sealed:"opaque",service:"elsewhere")
        var r = AIRequest(model:"old",system:"Keep",messages:[
            AIMessage(.tool,[.result(result)]),AIMessage(.user,String(repeating:"history ",count:100)),
            AIMessage(.assistant,[other,.call(call)]),AIMessage(.tool,[.result(result)]),
            AIMessage(.user,[.media(AIMedia(.image,"image/png",Data()))]),AIMessage(.user,"newest")])
        r.limit = 12; r.extra = ["old":true]; m.context = 100
        let fit = try await engine.context.fit(r,to:m,service:"here",previous:UUID(),summarize:{ _ in "Short" })
        XCTAssertEqual(fit.report.orphans,1); XCTAssertEqual(fit.report.thinking,1)
        XCTAssertEqual(fit.report.media,[.image]); XCTAssertTrue(fit.report.summarized)
        XCTAssertEqual(fit.request.messages.map(\.role),[.user,.assistant,.tool,.user])
        XCTAssertTrue(fit.request.messages.last!.text.contains("newest")); XCTAssertEqual(fit.request.extra,[:])
        if case .call(let c) = fit.request.messages[1].parts[0] { XCTAssertNil(c.sealed) } else { XCTFail() }
        XCTAssertTrue(fit.request.system.hasPrefix("Keep")); XCTAssertLessThanOrEqual(fit.report.input+fit.report.output,100)
        m.context = 40
        let small = try await engine.context.fit(r,to:m,service:"here")
        XCTAssertFalse(small.request.messages.contains { $0.role == .tool || $0.role == .assistant })
        m.context = 10
        await failure(.tooLong) { _ = try await self.engine.context.fit(r,to:m,service:"here") }
    }
    func testScriptAndCalibration() async throws {
        XCTAssertGreaterThan(AIContext.tokens("中文測試"),AIContext.tokens("abcd"))
        XCTAssertGreaterThan(AIContext.tokens("let n = 1;"),AIContext.tokens("plain text"))
        let id = provider().models[0].id, r = ask([],"hello").labelled.request
        let before = AIContext.estimate(r)
        try await engine.context.calibrate(r,for:id,reported:before*2)
        let after = try await AIContext(folder:folder).estimate(r,for:id)
        XCTAssertGreaterThan(after,before)
    }
}
