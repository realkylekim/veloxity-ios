import XCTest
@testable import Veloxity

final class AIUsageTests:AIEngineCase {
    func testTwoHundredThousand() async throws {
        let m = provider().models[0], dot = UUID()
        let u = AIUsage(input:100,output:30,cached:30,cacheWritten:10,thinking:5,billed:0.1)
        var row = AICall(date:date.value,model:m.id,dot:dot,conversation:UUID(),task:.chat,usage:u,
                         estimated:0.09,saving:0.01,ttft:0.25,seconds:1.25,key:UUID())
        var batch = [AICall](repeating:row,count:10000)
        row.fault = .timeout; batch[0] = row
        let start = Date()
        for _ in 0..<20 { try await engine.usage.append(batch) }
        let inserted = Date()
        let stats = try await engine.usage.query(AIBudget.Period.month.interval(date.value),by:[.provider,.dot,.model,.day])
        let end = Date()
        let s = try XCTUnwrap(stats.first)
        XCTAssertEqual(s.count,200000); XCTAssertEqual(s.errors,20)
        XCTAssertEqual(s.cacheHit,0.3); XCTAssertEqual(s.errorRate,0.0001)
        XCTAssertEqual(s.usage.thinking,1_000_000); XCTAssertEqual(s.usage.cacheWritten,2_000_000)
        XCTAssertEqual(s.estimated!,18000,accuracy:0.001); XCTAssertEqual(s.reported!,20000,accuracy:0.001)
        XCTAssertEqual(s.saving!,2000,accuracy:0.001); XCTAssertEqual(s.rate,30)
        XCTAssertLessThan(inserted.timeIntervalSince(start),30); XCTAssertLessThan(end.timeIntervalSince(inserted),5)
        let grouped = try await engine.usage.query(by:[.week,.month,.task,.conversation,.fault,.account])
        XCTAssertEqual(grouped.count,2); XCTAssertNotNil(grouped.first?.keys[.week])
    }
    func testCostAndHolds() async throws {
        let m = provider().models[0]
        let u = AIUsage(input:100,output:20,cached:40,cacheWritten:20)
        XCTAssertNil(AICost.after(u,nil))
        XCTAssertNil(AICost.after(u,AIPrice(input:1,output:1,cached:nil,cacheWritten:nil)))
        XCTAssertEqual(AICost.after(u,m.price)!,0.0001,accuracy:1e-10)
        XCTAssertEqual(AICost.saving(u,m.price)!,0.00002,accuracy:1e-10)
        let usage = engine.usage, dot = UUID()
        for period in [AIBudget.Period.day,.week,.month] {
            try await usage.configure([.init(period:period,provider:m.provider,dot:dot,limit:1)])
            let q = AIUsageBook.Quote(model:m.id,dot:dot,cost:0.6)
            let token = try await usage.reserve(q)
            await failure(.overBudget) { try await usage.check([q]) }
            try await usage.check([.init(model:m.id,dot:UUID(),cost:2)])
            await usage.release(token)
            try await usage.check([q])
            await failure(.overBudget) { try await usage.check([.init(model:m.id,dot:dot,cost:nil)]) }
        }
        let warnings = await usage.warnings()
        try await usage.record(.init(date:date.value,model:m.id,dot:dot,conversation:nil,task:.chat,usage:.init(billed:0.9),estimated:0.5))
        var iterator = warnings.makeAsyncIterator()
        let warning = await iterator.next()
        XCTAssertEqual(warning?.spent,0.9)
        await failure(.overBudget) { try await usage.check([.init(model:m.id,dot:dot,cost:0.2)]) }
        date.change { $0.addTimeInterval(32*86400) }
        try await usage.check([.init(model:m.id,dot:dot,cost:0.2)])
    }
    func testHardAndSoft() async throws {
        let p = provider()
        try await engine.registry.put(p)
        let a = ask([.model(p.models[0].id)])
        try await engine.usage.configure([.init(period:.day,provider:nil,dot:nil,limit:0)])
        await failure(.overBudget) { _ = try await self.answer(a) }
        try await engine.usage.configure([.init(period:.day,provider:nil,dot:nil,limit:0,hard:false)])
        _ = try await answer(a)
        let stats = try await engine.usage.query()
        XCTAssertEqual(stats.first?.count,1)
    }
}
