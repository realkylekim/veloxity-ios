import XCTest
@testable import Veloxity

final class AIRegistryTests:AIEngineCase {
    func testRotation() async throws {
        var p = provider(); p.auth = .bearer
        let keys = [AISecret(key:"off",isOn:false),AISecret(key:"first"),AISecret(key:"second")]
        try vault.replace(p.id,with:keys)
        XCTAssertFalse(String(reflecting:keys).contains("first"))
        let ring = engine.registry.keys
        let first = try await ring.next(p)
        XCTAssertEqual(first.id,keys[1].id)
        await ring.failed(first,for:p,fault:AIFault(.credentials,"Denied."))
        let second = try await ring.next(p)
        XCTAssertEqual(second.id,keys[2].id)
        await ring.failed(second,for:p,fault:AIFault(.busy,"Quota.",status:429,wait:120))
        await failure(.credentials) { _ = try await ring.next(p) }
        date.change { $0.addTimeInterval(61) }
        let recovered = try await ring.next(p)
        XCTAssertEqual(recovered.id,first.id)
        try vault.update(p.id) { $0[0].isOn = true }
        let enabled = try await ring.next(p)
        XCTAssertEqual(enabled.id,keys.first?.id)
    }
    func testRegistryReloadAndRemoval() async throws {
        let a = provider(), b = provider("b"), id = a.models[0].id
        let registry = engine.registry
        let changed = expectation(forNotification:AIProviderRegistry.changed,object:nil)
        try await registry.put(a)
        await fulfillment(of:[changed],timeout:1)
        try await registry.put(b,at:0); try await registry.enable(b.id,false)
        try vault.replace(a.id,with:[AISecret(key:"must-stay-in-vault")])
        try await registry.mark(id,favourite:true); try await registry.mark(id)
        var config = AIRouting(); config.choices[.chat] = [.model(id)]
        let dot = UUID()
        config.dots[dot] = AIDotModels(main:.model(id))
        try await registry.configure(config)
        let copy = try AIProviderRegistry(folder:folder,vault:vault)
        XCTAssertFalse(copy.snapshot.value.providers.first!.isOn)
        XCTAssertEqual(copy.snapshot.value.providers.last?.id,a.id)
        let path = folder.appendingPathComponent("providers.json")
        XCTAssertFalse(try String(contentsOf:path,encoding:.utf8).contains("must-stay-in-vault"))
        try await copy.remove(a.id)
        let s = copy.snapshot.value
        XCTAssertTrue(try vault.accounts(a.id).isEmpty); XCTAssertTrue(s.models(a.id).isEmpty)
        XCTAssertTrue(s.recents.isEmpty && s.favourites.isEmpty); XCTAssertEqual(s.routing.choices[.chat],[])
        XCTAssertNil(s.routing.dots[dot]?.main)
        try Data("broken".utf8).write(to:path)
        let recovered = try AIProviderRegistry(folder:folder,vault:vault)
        XCTAssertTrue(recovered.snapshot.value.providers.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:folder.path).contains { $0.contains(".broken-") })
    }
    func testBadConfiguration() async throws {
        var p = provider()
        p.headers["Authorization"] = "fixture"
        await failure(.setup) { try await self.engine.registry.put(p) }
        p.headers = [:]; p.base = "https://u:p@example.invalid"
        await failure(.setup) { try await self.engine.registry.put(p) }
        p.base = "https://example.invalid"; p.query["api_key"] = "fixture"
        await failure(.setup) { try await self.engine.registry.put(p) }
    }
    func testDiscoveryAndPicker() async throws {
        var p = provider()
        var listed = p.models[0]; listed.context = 123
        listed.facts[.vision] = .init(answer:.yes,source:.service)
        listed.facts[.code] = .init(answer:.no,source:.service)
        p.models[0].facts[.vision] = .init(answer:.no,source:.tested)
        p.models[0].facts[.code] = .init(answer:.yes,source:.person)
        p.models[0].price?.source = .tested
        try await engine.registry.put(p)
        AIAdapters.all[.custom] = AIFakeAdapter(catalogue:[listed])
        let m = try await engine.models.refresh(p.id)[0]
        XCTAssertEqual(m.can(.code).answer,.yes); XCTAssertEqual(m.can(.vision).answer,.no)
        XCTAssertEqual(m.price?.source,.service); XCTAssertEqual(m.context,123); XCTAssertNotNil(m.seen)
        AIAdapters.all[.custom] = AIFakeAdapter()
        let cached = try await engine.models.refresh(p.id)
        XCTAssertEqual(cached,[m])
        try await engine.registry.mark(m.id,favourite:true); try await engine.registry.mark(m.id)
        await engine.health.end(m.id,latency:1.2)
        let picks = await engine.models.search("Exam",abilities:[.code,.tools],showUnknown:true,favouritesOnly:true)
        XCTAssertEqual(picks.first?.recent,0); XCTAssertEqual(picks.first?.latency,1.2)
        let strict = await engine.models.search(abilities:[.tools])
        XCTAssertTrue(strict.isEmpty)
        var r = ask([]).labelled.request; r.searches = true
        r.messages[0].parts.append(.media(AIMedia(.image,"image/png",Data())))
        let missing = AICapabilities.missing(for:r,in:m)
        XCTAssertTrue(missing.no.contains(.vision)); XCTAssertTrue(missing.unknown.contains(.webSearch))
        let refreshed = try await engine.models.refresh(p.id,force:true)
        XCTAssertNil(refreshed.first?.price)
    }
    func testBreakerAndLoad() async throws {
        let id = provider().models[0].id, h = engine.health
        for _ in 0..<3 { await h.end(id,latency:2,fault:AIFault(.down,"Down.")) }
        let open = await h.status(id)
        XCTAssertEqual(open.circuit,.open); XCTAssertGreaterThan(open.failureRate,0)
        date.change { $0.addTimeInterval(11) }
        let half = await h.status(id)
        XCTAssertEqual(half.circuit,.halfOpen)
        try await h.begin(id)
        await failure(.busy) { try await h.begin(id) }
        await h.end(id,latency:1,fault:AIFault(.timeout,"Timeout."))
        date.change { $0.addTimeInterval(11) }
        let longer = await h.status(id)
        XCTAssertEqual(longer.circuit,.open)
        date.change { $0.addTimeInterval(10) }
        try await h.begin(id); await h.end(id,latency:1)
        let reset = await h.status(id)
        XCTAssertEqual(reset.circuit,.closed); XCTAssertLessThan(reset.latency!,2)
        await h.end(id,latency:1,fault:AIFault(.busy,"Busy.",wait:5))
        let busy = await h.status(id)
        XCTAssertNotNil(busy.busyUntil)
        XCTAssertEqual(AIBalance.leastLoaded([.init(place:.device,reason:.rule,load:2),.init(place:.cloud,reason:.rule)]).first?.place,.cloud)
    }
}
