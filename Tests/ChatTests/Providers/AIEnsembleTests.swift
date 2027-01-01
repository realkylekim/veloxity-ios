import XCTest
@testable import Veloxity

final class AIEnsembleTests:AIEngineCase {
    func testWorkflowsAndBlindRanking() async throws {
        let providers = [provider("alpha"),provider("beta"),provider("gamma")]
        for p in providers { try await engine.registry.put(p) }
        let places = providers.map { AIPlace.model($0.models[0].id) }
        AIAdapters.all[.custom] = AIFakeAdapter { r,_ in
            let prompt = r.messages.last?.text ?? ""
            if prompt.contains("Rank the other") {
                for p in providers { XCTAssertFalse(prompt.contains(p.name)) }
                XCTAssertTrue(prompt.contains("candidate"))
            }
            return [.text("answer"),.usage(.init(input:12,output:2,billed:0.1)),.stop(.done)]
        }
        let ensemble = AIEnsemble(engine)
        let cases:[(AIEnsemble.Mode,Int)] = [(.comparison,3),(.council(chair:places[2]),7),(.mixture(layers:2),6),(.review(returns:2),7),(.crossCheck,3)]
        for (mode,n) in cases {
            let ended = AICapture(0)
            let result = try await ensemble.run(mode,ask([]),members:places) { event in
                if case .ended(let member) = event {
                    XCTAssertEqual(member.cost,0.1); ended.change { $0 += 1 }
                }
            }
            XCTAssertEqual(ended.value,n); XCTAssertEqual(result.members.count,n)
            XCTAssertEqual(result.cost!,Double(n)*0.1,accuracy:0.0001)
        }
    }
    func testPartialFailureAndPreflight() async throws {
        let a = provider("a"), b = provider("b")
        try await engine.registry.put(a); try await engine.registry.put(b)
        let places = [AIPlace.model(a.models[0].id),.model(b.models[0].id)]
        let count = AICapture(0)
        AIAdapters.all[.custom] = AIFakeAdapter { r,_ in
            count.change { $0 += 1 }
            if r.model == "a" { throw AIFault(.down,"Unavailable.") }
            return [.text("survived"),.stop(.done)]
        }
        let ensemble = AIEnsemble(engine)
        try await engine.usage.configure([.init(period:.day,provider:nil,dot:nil,limit:0.0015)])
        await failure(.overBudget) { _ = try await ensemble.run(.comparison,self.ask([]),members:places) }
        XCTAssertEqual(count.value,0)
        try await engine.usage.configure([])
        let result = try await ensemble.run(.comparison,ask([]),members:places)
        XCTAssertEqual(result.final?.text,"survived"); XCTAssertEqual(result.members.first?.fault,.down)
    }
    func testDraftRequiresPermission() async throws {
        var a = ask([])
        a.device = { _ in AIFakeAdapter.events([.text("draft"),.stop(.done)]) }
        a.cloud = { r in
            XCTAssertTrue(r.messages.last!.text.contains("draft"))
            return AIFakeAdapter.events([.text("refined"),.stop(.done)])
        }
        let ensemble = AIEnsemble(engine)
        await failure(.notAllowed) { _ = try await ensemble.run(.refine,a,members:[]) }
        var cfg = AIRouting(); cfg.mayLeave = [.chat]; try await engine.registry.configure(cfg)
        let result = try await ensemble.run(.refine,a,members:[])
        XCTAssertEqual(result.final?.text,"refined")
        cfg.mode = .privacyFirst; try await engine.registry.configure(cfg)
        await failure(.notAllowed) { _ = try await ensemble.run(.refine,a,members:[]) }
    }
    func testCancelEnsemble() async throws {
        let began = expectation(description:"began")
        var a = ask([])
        a.device = { _ in AIEventPipe.stream { _ in began.fulfill(); try await Task.sleep(for:.seconds(10)) } }
        let ensemble = AIEnsemble(engine)
        let task = Task { try await ensemble.run(.comparison,a,members:[.device]) }
        await fulfillment(of:[began],timeout:2)
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
    }
}
