import XCTest
@testable import Veloxity

final class AIRouterTests:AIEngineCase {
    func testRandomizedReachAndGrants() async throws {
        let lan = provider("lan","192.168.0.8"), remote = provider("remote")
        for p in [lan,remote] { try await engine.registry.put(p) }
        let choices:[AIPlace] = [.device,.model(lan.models[0].id),.model(remote.models[0].id),.cloud]
        var seed:UInt64 = 7921
        func random(_ bound:Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % bound
        }
        for _ in 0..<256 {
            var cfg = AIRouting(), a = ask(choices)
            a.task = AITask.allCases[random(AITask.allCases.count)]
            a.device = { _ in AIFakeAdapter.events([]) }; a.cloud = a.device
            let local = random(2) == 1
            a.origin = local ? .device : .network
            let sensitive = random(2) == 1
            if sensitive { a.labelled.additional = [.memories] }
            cfg.mode = AIRouteMode.allCases[random(AIRouteMode.allCases.count)]
            if random(2) == 1 { cfg.mayLeave = [a.task] }
            cfg.offline = random(2) == 1; cfg.allowNetwork = random(2) == 1
            cfg.choices[a.task] = Array(choices.reversed())
            if random(2) == 1 { a.chain = nil }
            try await engine.registry.configure(cfg)
            let route = try await engine.router.route(a)
            for e in route.chain {
                let reach = a.target(e.place,engine.registry.snapshot.value)!.0.reach
                if reach != .device {
                    XCTAssertFalse(sensitive)
                    if local || reach == .internet || a.chain?.first == .device {
                        XCTAssertTrue(cfg.mayLeave.contains(a.task))
                        XCTAssertNotEqual(cfg.mode,.privacyFirst); XCTAssertFalse(cfg.offline)
                    }
                    if cfg.offline { XCTAssertTrue(cfg.allowNetwork); XCTAssertEqual(reach,.network) }
                }
            }
        }
    }
    func testStoredDeviceOriginAndExplicitFallback() async throws {
        let p = provider()
        try await engine.registry.put(p)
        var a = ask([.device,.model(p.models[0].id)]); a.conversation = UUID()
        a.device = { _ in AIFakeAdapter.events([.text("device"),.stop(.done)]) }
        _ = try await answer(a)
        a.chain = [.model(p.models[0].id)]
        await failure(.notAllowed) { _ = try await self.answer(a) }
        var routing = AIRouting(); routing.mayLeave = [.chat]
        try await engine.registry.configure(routing)
        let cloud = try await answer(a); XCTAssertEqual(cloud.text,"Hi")
        routing.mode = .privacyFirst; try await engine.registry.configure(routing)
        await failure(.notAllowed) { _ = try await self.answer(a) }
    }
    func testRulesOverridesAndOrder() async throws {
        let p = provider("p",price:3), q = provider("q",price:1)
        try await engine.registry.put(p); try await engine.registry.put(q)
        let x = AIPlace.model(p.models[0].id), y = AIPlace.model(q.models[0].id)
        var a = ask([]); a.chain = nil; a.dot = UUID()
        var cfg = AIRouting(); cfg.choices[.chat] = [x]
        cfg.dots[a.dot!] = AIDotModels(main:y,spare:x)
        try await engine.registry.configure(cfg)
        let dot = try await engine.router.route(a)
        XCTAssertEqual(dot.chain.map(\.place),[y,x]); XCTAssertEqual(dot.chain.first?.reason,.dot)
        // A model nobody chose or vouched for is never picked by itself.
        a.dot = nil; cfg.mode = .cost
        try await engine.registry.configure(cfg)
        let unknown = try await engine.router.route(a)
        XCTAssertEqual(unknown.chain.map(\.place),[x])
        try await engine.registry.mark(q.models[0].id,favourite:true)
        try await engine.registry.configure(cfg)
        let byCost = try await engine.router.route(a)
        XCTAssertEqual(byCost.chain.first?.place,y)
        cfg.mode = .rules; a.dot = UUID()
        a.environment = .init(lowBattery:true,wifi:true,language:"en",hour:23)
        cfg.rules = [.init(task:.chat,dot:a.dot,pictures:false,length:1...100,labels:[.conversation],
                           lowBattery:true,wifi:true,startHour:22,endHour:2,costOver:0,language:"en",places:[x,y],action:.balance)]
        try await engine.health.begin(x.id)
        try await engine.registry.configure(cfg)
        let balanced = try await engine.router.route(a)
        XCTAssertEqual(balanced.chain.first?.place,y); XCTAssertEqual(balanced.chain.first?.reason,.rule)
        cfg.rules[0].action = .parallel; try await engine.registry.configure(cfg)
        let parallel = try await answer(a)
        XCTAssertEqual(parallel.text,"HiHi")
    }
    func testTasksFallBackToTheChatModel() async throws {
        let p = provider("p"), q = provider("q")
        try await engine.registry.put(p); try await engine.registry.put(q)
        let x = AIPlace.model(p.models[0].id), y = AIPlace.model(q.models[0].id)
        var cfg = AIRouting(); cfg.choices = [.chat:[x],.research:[y]]
        try await engine.registry.configure(cfg)
        var a = ask([]); a.chain = nil
        for (task,want) in [(AITask.chat,[x]),(.research,[y,x]),(.coding,[x]),(.companion,[x]),(.computer,[x]),(.memory,[x]),(.embeddings,[]),(.speech,[])] {
            a.task = task
            let route = try await engine.router.route(a)
            XCTAssertEqual(route.chain.map(\.place),want,task.rawValue)
        }
    }
    func testUnavailableLocalPreferenceAndRemoteRetry() async throws {
        let p = provider("one"), q = provider("two")
        try await engine.registry.put(p); try await engine.registry.put(q)
        let x = AIPlace.model(p.models[0].id), y = AIPlace.model(q.models[0].id)
        var cfg = AIRouting()
        cfg.choices[.chat] = [.device,x]
        var a = ask([]); a.chain = nil
        for mode in [AIRouteMode.localFirst,.cloudFirst,.privacyFirst,.manual,.cost,.performance] {
            cfg.mode = mode; try await engine.registry.configure(cfg)
            await failure(.notAllowed) { _ = try await self.answer(a) }
        }
        cfg.mode = .automatic; cfg.choices = [:]; try await engine.registry.configure(cfg)
        let names = AICapture<[String]>([])
        AIAdapters.all[.custom] = AIFakeAdapter { request,_ in
            names.change { $0.append(request.model) }; throw AIFault(.down,"Down.")
        }
        a.chain = [x,.device,y]
        a.device = { _ in AIEventPipe.stream { _ in throw AIFault(.down,"Down.") } }
        await failure(.notAllowed) { _ = try await self.answer(a) }
        XCTAssertEqual(names.value,["one"])
    }
    func testExclusions() async throws {
        var p = provider()
        let a = ask([.model(p.models[0].id)])
        p.models[0].facts[.text] = .init(answer:.no,source:.person)
        try await engine.registry.put(p)
        let bad = try await engine.router.route(a)
        XCTAssertEqual(bad.excluded.first?.reason,.missingAbility)
        p.models[0].facts = [:]; p.models[0].context = 2
        try await engine.registry.put(p)
        await failure(.tooLong) { _ = try await self.answer(a) }
        p.models[0].context = 200
        try await engine.registry.put(p)
        var cfg = AIRouting(); cfg.offline = true
        try await engine.registry.configure(cfg)
        await failure(.offline) { _ = try await self.answer(a) }
    }
}
