import XCTest
@testable import Veloxity

final class RuntimeTests:XCTestCase {
    private let big:UInt64 = 4 << 30
    private func moment(_ change:(inout RuntimePlan.Moment)->Void = { _ in }) -> RuntimePlan.Moment {
        var now = RuntimePlan.Moment(ceiling:big,free:3 << 30,held:200 << 20); change(&now); return now
    }

    // MARK: How much Linux may take

    func testAutomaticIsFastOnlyWhileSomebodyUsesIt() {
        let plan = RuntimePlan()
        XCTAssertEqual(plan.rules(moment()).urgency,2)
        XCTAssertEqual(plan.rules(moment { $0.used = false }).urgency,1)
        XCTAssertEqual(plan.rules(moment()).frames,120)
        XCTAssertEqual(plan.rules(moment { $0.heat = .serious }).frames,30)
        XCTAssertLessThan(plan.rules(moment { $0.pressure = .elevated }).still,plan.rules(moment()).still)
    }
    /// A limit under what programs hold would end them for no reason of their own.
    func testTheLimitIsNeverBelowWhatIsHeld() {
        for mode in RuntimePlan.Mode.allCases {
            var plan = RuntimePlan(mode); plan.memory = 256
            let rules = plan.rules(moment { $0.held = 3 << 30; $0.free = 100 << 20; $0.pressure = .critical })
            XCTAssertGreaterThan(rules.memory,3 << 30,"\(mode)")
        }
    }
    func testAModelInMemoryLeavesLessForLinux() {
        let plan = RuntimePlan(.performance)
        XCTAssertLessThan(plan.rules(moment { $0.free = 600 << 20 }).memory,plan.rules(moment()).memory)
    }
    func testAComputerIsDescribedForPeople() {
        var one = Computer(kind:.linux); one.system = "Dot OS 1.0.0, made of Alpine Linux (i686, emulated, 32-bit). Installed: apk, git. Add more with apk."
        let text = ComputerText.system(one); XCTAssertTrue(text.contains("Dot OS 1.0.0") && text.contains("i686")); XCTAssertFalse(text.contains("emulated") || text.contains("apk"))
        one.system = ""; XCTAssertEqual(ComputerText.system(one),"")
    }
    func testNothingFreeMeansTheSystemDidNotSay() {
        func now(_ free:UInt64) -> MemorySnapshot { .init(timestamp:Date(),physicalMemoryBytes:8 << 30,availableHeadroomBytes:free,physicalFootprintBytes:1 << 30,virtualSizeBytes:0,gpuRecommendedWorkingSetBytes:0,gpuCurrentAllocatedBytes:0,kernelPressure:.normal,thermalState:.nominal,lowPowerMode:false) }
        XCTAssertEqual(RuntimeKeeper.free(now(0)),3 << 30); XCTAssertEqual(RuntimeKeeper.free(now(5)),5)
    }
    func testWithoutAKnownCeilingThereIsNoLimit() { XCTAssertEqual(RuntimePlan().rules(.init()).memory,0) }
    func testCustomKeepsToItsBounds() {
        var plan = RuntimePlan(.custom); plan.frames = 500; plan.still = 1
        XCTAssertEqual(plan.rules(moment()).frames,120); XCTAssertEqual(plan.rules(moment()).still,10)
    }
    func testAPlanIsKeptAndAnOldOneIsRead() throws {
        let store = UserDefaults(suiteName:"runtime.tests")!; defer { store.removePersistentDomain(forName:"runtime.tests") }
        XCTAssertEqual(RuntimePlan.load(store),RuntimePlan())
        var plan = RuntimePlan(.custom); plan.memory = 1024; plan.save(store)
        XCTAssertEqual(RuntimePlan.load(store),plan)
        XCTAssertEqual(try JSONDecoder().decode(RuntimePlan.self,from:Data(#"{"mode":"later","frames":30}"#.utf8)).mode,.automatic)
    }

    // MARK: Ways to run

    func testOnlyHonestWaysAreOpen() {
        XCTAssertEqual(Set(RuntimeBackend.all.filter(\.open).map(\.kind)),[.interpreted,.remote])
        XCTAssertEqual(RuntimeBackend.of(Computer(kind:.linux)).kind,.interpreted)
        XCTAssertEqual(RuntimeBackend.of(Computer(kind:.ssh)).kind,.remote)
    }
    func testAProgramSaysWhatItIsMadeFor() {
        func file(_ wide:UInt8,_ code:UInt8) -> Data { Data([0x7F,0x45,0x4C,0x46,wide,1,1,0] + [UInt8](repeating:0,count:8) + [2,0,code,0]) }
        XCTAssertEqual(RuntimeBackend.machine(file(1,3)),"i686"); XCTAssertEqual(RuntimeBackend.machine(file(2,62)),"x86_64"); XCTAssertEqual(RuntimeBackend.machine(file(2,183)),"aarch64")
        XCTAssertNil(RuntimeBackend.machine(Data("#!/bin/sh\necho hello there".utf8))); XCTAssertNil(RuntimeBackend.machine(Data([0x7F,0x45])))
    }
    func testThreadsOfLinuxAreTold() {
        XCTAssertTrue(RuntimeMeter.isGuest("python3-42")); XCTAssertTrue(RuntimeMeter.isGuest("a-b-7"))
        XCTAssertFalse(RuntimeMeter.isGuest("com.apple.uikit.eventfetch-thread")); XCTAssertFalse(RuntimeMeter.isGuest("")); XCTAssertFalse(RuntimeMeter.isGuest("x-"))
    }

    // MARK: What changed in a picture

    func testFarPiecesStayApartAndNearOnesJoin() {
        var one = ScreenDamage(); one.add(CGRect(x:0,y:0,width:10,height:20)); one.add(CGRect(x:900,y:700,width:60,height:20))
        XCTAssertEqual(one.parts.count,2)
        one.add(CGRect(x:10,y:0,width:10,height:20)); XCTAssertEqual(one.parts.count,2)
    }
    func testNothingIsLostWhenThereAreMany() {
        var one = ScreenDamage(), all:[CGRect] = []
        for at in 0..<60 { let part = CGRect(x:(at * 397) % 1900,y:(at * 211) % 1000,width:30,height:30); all.append(part); one.add(part) }
        XCTAssertLessThanOrEqual(one.parts.count,ScreenDamage.most)
        for part in all { XCTAssertTrue(one.parts.contains { $0.contains(part) }) }
    }
    func testPiecesStayInsideThePicture() {
        var one = ScreenDamage(); one.add(CGRect(x:-10,y:-10,width:20,height:20)); one.add(CGRect(x:5000,y:0,width:10,height:10))
        XCTAssertEqual(one.inside(CGSize(width:100,height:100)),[CGRect(x:0,y:0,width:10,height:10)])
        XCTAssertEqual(ScreenDamage.all.inside(CGSize(width:100,height:50)),[CGRect(x:0,y:0,width:100,height:50)])
        XCTAssertTrue(ScreenDamage.all.inside(.zero).isEmpty)
        one.add(.infinite); XCTAssertTrue(one.whole)
    }

    func testADesktopIsNotPutUpAgainForever() {
        let now = Date()
        XCTAssertEqual(SessionFalls.recent([now - 500,now - 61,now - 30,now],now:now),[now - 30,now])
        XCTAssertGreaterThan(SessionFalls.recent([now - 9,now - 6,now - 3,now],now:now).count,SessionFalls.most)
    }
}
