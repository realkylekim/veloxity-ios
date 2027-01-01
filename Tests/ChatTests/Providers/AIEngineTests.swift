import XCTest
@testable import Veloxity

final class AIEngineTests:AIEngineCase {
    func testFailoverAndKeys() async throws {
        var p = provider("one"); p.auth = .bearer
        let q = provider("two")
        try await engine.registry.put(p); try await engine.registry.put(q)
        try vault.replace(p.id,with:[AISecret(key:"wrong"),AISecret(key:"right")])
        let calls = AICapture<[String]>([])
        AIAdapters.all[.custom] = AIFakeAdapter { r,line in
            calls.change { $0.append(r.model) }
            if line.secret.key == "wrong" { throw AIFault(.credentials,"Denied.") }
            if r.model == "one" { throw AIFault(.down,"Down.") }
            return [.text("ok"),.usage(AIUsage(input:3,output:1,billed:0.02)),.stop(.done)]
        }
        let a = try await answer(ask([.model(p.models[0].id),.model(q.models[0].id)]))
        XCTAssertEqual(calls.value,["one","one","two"]); XCTAssertEqual(a.text,"ok")
        let stats = try await engine.usage.query()
        XCTAssertEqual(stats[0].count,3); XCTAssertEqual(stats[0].errors,2); XCTAssertEqual(stats[0].reported,0.02)
        let keys = try await engine.usage.query(by:[.account])
        XCTAssertEqual(keys.count,3)
    }
    func testNoReplayAndContinuation() async throws {
        let p = provider("one"), q = provider("two")
        try await engine.registry.put(p); try await engine.registry.put(q)
        let calls = AICapture(0)
        AIAdapters.all[.custom] = AIFakeAdapter { r,_ in
            calls.change { $0 += 1 }
            if r.messages.count > 1 {
                XCTAssertEqual(r.model,"one"); XCTAssertEqual(r.messages[1].text,"hello world")
                return [.text("wo"),.text("rld again"),.stop(.done)]
            }
            return [.text("hello world")]
        }
        var a = ask([.model(p.models[0].id),.model(q.models[0].id)])
        await failure(.interrupted) { _ = try await self.answer(a) }
        XCTAssertEqual(calls.value,1)
        a.resume = true
        let continued = try await answer(a)
        XCTAssertEqual(continued.text,"hello world again"); XCTAssertEqual(calls.value,3)
        AIAdapters.all[.custom] = AIFakeAdapter { _,_ in
            calls.change { $0 += 1 }
            return [.text("before"),.call(.init(id:"i",name:"tool",arguments:[:]))]
        }
        await failure(.interrupted) { _ = try await self.answer(a) }
        XCTAssertEqual(calls.value,4)
    }
    func testDemandAndCancellation() async throws {
        let count = AICapture(0)
        let waiting = expectation(description:"reading"), cancelled = expectation(description:"cancelled")
        var a = ask([.device])
        a.device = { _ in
            AIEventPipe.stream { send in
                count.change { $0 += 1 }; try await send(.text("one"))
                count.change { $0 += 1 }; waiting.fulfill()
                defer { cancelled.fulfill() }
                try await Task.sleep(for:.seconds(10))
            }
        }
        let stream = engine.stream(a)
        try await Task.sleep(for:.milliseconds(10)); XCTAssertEqual(count.value,0)
        let consumer = Task {
            var iterator = stream.makeAsyncIterator()
            _ = try await iterator.next()
            try await Task.sleep(for:.milliseconds(40))
            XCTAssertEqual(count.value,1)
            _ = try await iterator.next()
        }
        await fulfillment(of:[waiting],timeout:2)
        consumer.cancel()
        await fulfillment(of:[cancelled],timeout:1)
        _ = await consumer.result
        let stats = try await engine.usage.query(by:[.fault])
        XCTAssertEqual(stats.first?.keys[.fault],"cancelled")
    }
    func testCaps() throws {
        var state = AIEventState()
        XCTAssertThrowsError(try state.check(.text(String(repeating:"x",count:(8 << 20)+1)),out:false))
        state.size = 64 << 20
        XCTAssertThrowsError(try state.check(.text("x"),out:false))
    }
    func testAuxiliaryOperations() async throws {
        let p = provider()
        try await engine.registry.put(p)
        var a = ask([.model(p.models[0].id)])
        let audio = AIMedia(.audio,"audio/wav",Data("hello".utf8))
        await failure(.notAllowed) { _ = try await self.engine.hear(audio,a) }
        a.permission = { _ in true }
        let v = try await engine.embed(["abc","hi"],a)
        XCTAssertEqual(v.vectors,[[3],[2]])
        let order = try await engine.rerank("a",["b"],a)
        XCTAssertEqual(order.first?.index,0)
        let spoken = try await engine.speak("hello",voice:"fixture",a)
        XCTAssertEqual(spoken,audio)
        a.unsafe = { $0.reason == .audio }
        let transcript = try await engine.hear(audio,a)
        XCTAssertEqual(transcript,"hello")
        let image = try await engine.draw("draw",a)
        XCTAssertEqual(image.first?.kind,.image)
        let progress = AICapture(0.0)
        let film = try await engine.film("film",a) { value in progress.change { $0 = value } }
        XCTAssertEqual(film.kind,.video); XCTAssertEqual(progress.value,1)
        let stats = try await engine.usage.query(by:[.task])
        XCTAssertEqual(stats.count,6)
        a.labelled.additional = [.memories]; a.permission = nil
        await failure(.notAllowed) { _ = try await self.engine.embed(["private"],a) }
    }
}
