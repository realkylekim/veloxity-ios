import XCTest
@testable import Veloxity

final class AILoopTests:AIEngineCase {
    private let tool = AIToolSpec(name:"read",about:"Read a value",schema:[
        "type":"object","required":["info"],"additionalProperties":false,
        "properties":["info":["type":"array","items":["type":"integer","enum":[1,2]]]]
    ])
    private func call(_ id:String,_ n:AIJSON) -> AIToolCall {
        AIToolCall(id:id,name:"read",arguments:["info":.list([n])],sealed:"signature")
    }
    func testParallelSchemaAndKept() async throws {
        let p = provider()
        try await engine.registry.put(p)
        let one = call("one","1"), two = call("two",2), bad = call("bad",3)
        let kept = AIPart.thinking(text:"opaque",sealed:"signed",service:p.service)
        AIAdapters.all[.custom] = AIFakeAdapter { r,_ in
            if r.messages.count == 1 {
                return [.kept(kept),.call(one),.call(two),.call(bad),.call(.init(id:"unknown",name:"other",arguments:[:])),.stop(.tools)]
            }
            XCTAssertEqual(r.messages[1].parts.first,kept)
            if case .call(let c) = r.messages[1].parts[1] { XCTAssertEqual(c.sealed,"signature") } else { XCTFail() }
            XCTAssertEqual(r.messages.last?.role,.tool)
            return [.text("finished"),.stop(.done)]
        }
        let active = AICapture(0), peak = AICapture(0)
        var a = ask([.model(p.models[0].id)]); a.permission = { _ in true }
        let loop = AILoop(engine:engine,resultTokens:20,safeReads:["read"])
        let result = try await loop.run(a,tools:[tool]) { c in
            active.change { $0 += 1 }; peak.change { $0 = max($0,active.value) }
            try? await Task.sleep(for:.milliseconds(30))
            active.change { $0 -= 1 }
            XCTAssertNotNil(c.arguments["info"]?[0]?.int); XCTAssertNil(c.arguments["info"]?[0]?.text)
            return .init(id:c.id,name:c.name,text:String(repeating:"long ",count:200))
        }
        XCTAssertEqual(peak.value,2); XCTAssertEqual(result.answer.text,"finished")
        XCTAssertEqual(result.steps[0].results.map(\.failed),[false,false,true,true])
        XCTAssertLessThanOrEqual(AIContext.tokens(result.steps[0].results[0].text),20)
        XCTAssertThrowsError(try AILoop.validate([:],schema:tool.schema))
        XCTAssertThrowsError(try AILoop.validate(["info":["1"],"extra":true],schema:tool.schema))
    }
    func testRepeatAndRoundLimit() async throws {
        // A model that never stops asking still ends with words, and nothing runs without end.
        let c = call("fixed",1), asked = AICapture(0), ran = AICapture(0)
        var a = ask([.device])
        a.device = { r in
            asked.change { $0 += 1 }
            return AIFakeAdapter.events(r.choice == .none ? [.text("what I have"),.stop(.done)] : [.call(c),.stop(.tools)])
        }
        let repeated = try await AILoop(engine:engine).run(a,tools:[tool]) { ran.change { $0 += 1 }; return .init(id:$0.id,name:$0.name,text:"same") }
        XCTAssertEqual(repeated.answer.text,"what I have"); XCTAssertEqual(ran.value,4); XCTAssertEqual(asked.value,5)
        XCTAssertTrue(repeated.steps[2].results[0].text.contains("three times"))
        ran.change { $0 = 0 }
        let limited = try await AILoop(engine:engine,rounds:2).run(a,tools:[tool]) { ran.change { $0 += 1 }; return .init(id:$0.id,name:$0.name,text:String(ran.value)) }
        XCTAssertEqual(limited.answer.text,"what I have"); XCTAssertEqual(ran.value,2)
    }
    func testShelf() async throws {
        // Forty tools, two of them sent at first. The model opens a kind, or simply names what it has seen in the list.
        let empty:AIJSON = ["type":"object","properties":[:]]
        let many = (0..<20).flatMap { [AIToolSpec(name:"disk_\($0)",about:"Disk",schema:empty),AIToolSpec(name:"screen_\($0)",about:"Screen",schema:empty)] }
        let sent = AICapture<[[String]]>([]), ran = AICapture<[String]>([])
        var a = ask([.device])
        a.device = { r in
            sent.change { $0.append(r.tools.map(\.name)) }
            let events:[AIEvent] = switch sent.value.count {
            case 1: [.call(.init(id:"1",name:AIToolShelf.name,arguments:["kind":"disk"])),.stop(.tools)]
            case 2: [.call(.init(id:"2",name:"disk_7",arguments:[:])),.call(.init(id:"3",name:"screen_3",arguments:[:])),.call(.init(id:"4",name:"other_1",arguments:[:])),.stop(.tools)]
            default: [.text("done"),.stop(.done)]
            }
            return AIFakeAdapter.events(events)
        }
        var loop = AILoop(engine:engine); loop.everyday = ["disk_0","screen_0"]
        let result = try await loop.run(a,tools:many) { c in ran.change { $0.append(c.name) }; return .init(id:c.id,name:c.name,text:c.name) }
        XCTAssertEqual(sent.value.map(\.count),[3,22,40]); XCTAssertEqual(sent.value[0],["disk_0","screen_0",AIToolShelf.name])
        XCTAssertEqual(ran.value,["disk_7","screen_3"]); XCTAssertEqual(result.steps[1].results.map(\.failed),[false,false,true])
        // A short list is sent as it is.
        XCTAssertEqual(AIToolShelf(Array(many.prefix(24)),everyday:[]).specs.count,24)
    }
    func testPauseTakeOver() async throws {
        let control = AILoop.Control()
        await control.pause()
        let result = Task { try await control.check("abc") }
        await control.takeOver(.init(id:"abc",name:"read",text:"person"))
        let value = try await result.value
        XCTAssertEqual(value?.text,"person")
        await control.pause(); await control.resume()
        let empty = try await control.check("abc")
        XCTAssertNil(empty)
    }
    func testTakeoverInLoop() async throws {
        let c = call("personal",1), steps = AICapture(0)
        var a = ask([.device])
        a.device = { r in
            if r.messages.count == 1 { return AIFakeAdapter.events([.call(c),.stop(.tools)]) }
            if case .result(let v) = r.messages.last?.parts.first { XCTAssertEqual(v.text,"manual") } else { XCTFail() }
            return AIFakeAdapter.events([.text("ok"),.stop(.done)])
        }
        var loop = AILoop(engine:engine)
        loop.onCalls = { calls,control in
            await control.pause()
            await control.takeOver(.init(id:calls[0].id,name:"read",text:"manual"))
        }
        loop.onStep = { _ in steps.change { $0 += 1 } }
        _ = try await loop.run(a,tools:[tool]) { c in
            XCTFail("Tool should not execute")
            return .init(id:c.id,name:c.name,text:"")
        }
        XCTAssertEqual(steps.value,2)
    }
    func testWhatWasReadStaysWithOneService() async throws {
        var p = provider("one"), q = provider("two"); p.grants.answers[.toolResults] = .allow; q.grants.answers[.toolResults] = .allow
        try await engine.registry.put(p); try await engine.registry.put(q)
        let c = call("a",1), names = AICapture<[String]>([])
        AIAdapters.all[.custom] = AIFakeAdapter { r,_ in
            names.change { $0.append(r.model) }
            if r.messages.last?.role == .tool { throw AIFault(.down,"Down.") }
            return [.call(c),.stop(.tools)]
        }
        let a = ask([.model(p.models[0].id),.model(q.models[0].id)])
        await failure(.down) { _ = try await AILoop(engine:self.engine).run(a,tools:[self.tool]) { .init(id:$0.id,name:$0.name,text:"private") } }
        XCTAssertFalse(names.value.contains("two"))
    }
    func testAnotherModelTakesOver() async throws {
        var p = provider("one"), q = provider("two"); p.grants.answers[.toolResults] = .allow; q.grants.answers[.toolResults] = .allow
        q.grants.answers[.health] = .never
        try await engine.registry.put(p); try await engine.registry.put(q)
        let c = call("a",1), names = AICapture<[String]>([]), y = AIPlace.model(q.models[0].id)
        AIAdapters.all[.custom] = AIFakeAdapter { r,_ in
            names.change { $0.append(r.model) }
            return r.messages.last?.role == .tool ? [.text("done"),.stop(.done)] : [.call(c),.stop(.tools)]
        }
        var loop = AILoop(engine:engine); loop.redirect = { _ in (.computer,[y]) }
        let a = ask([.model(p.models[0].id)])
        let result = try await loop.run(a,tools:[tool]) { .init(id:$0.id,name:$0.name,text:"seen") }
        XCTAssertEqual(result.answer.text,"done"); XCTAssertEqual(names.value,["one","two","two"])
        // A result about health does not go to a service that may not have any.
        loop.about = { _ in [.health] }
        await failure(.notAllowed) { _ = try await loop.run(a,tools:[self.tool]) { .init(id:$0.id,name:$0.name,text:"seen") } }
    }
    func testTextFallback() async throws {
        for known in [true,false] {
            var p = provider()
            if known { p.models[0].facts[.tools] = .init(answer:.no,source:.person) }
            try await engine.registry.put(p)
            AIAdapters.all[.custom] = AIFakeAdapter { r,_ in
                if !r.tools.isEmpty {
                    XCTAssertFalse(known); throw AIFault(.rejected,"Bad tools.",status:400)
                }
                XCTAssertTrue(r.system.contains("parameters"))
                let value = r.messages[0].text.contains("result") ? "ok" :
                    #"{"tool":"read","arguments":{"info":[1]}}"#
                if r.messages.count > 1 { return [.text("ok"),.stop(.done)] }
                return [.text(value),.stop(.done)]
            }
            var a = ask([.model(p.models[0].id)]); a.permission = { _ in true }
            let result = try await AILoop(engine:engine).run(a,tools:[tool]) { .init(id:$0.id,name:$0.name,text:"yes") }
            XCTAssertEqual(result.answer.text,"ok"); XCTAssertEqual(result.steps.count,2)
        }
    }
}
