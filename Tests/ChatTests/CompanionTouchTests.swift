import XCTest
import simd
@testable import Veloxity

@MainActor final class CompanionTouchTests: XCTestCase {
    private typealias Perception = CompanionTouchPerceptionEngine
    private let size = SIMD2<Float>(400,800)

    private func send(_ engine: Perception, _ phase: Perception.Phase, _ time: Double,
                      x: Float = 100, id: Int = 1, force: Float? = nil, radius: Float = 10) {
        engine.input(id: id, phase: phase, point: SIMD2(x,300)/size, size: size, time: time,
                     force: force, radius: radius)
    }

    private func frame(_ engine: Perception, _ time: Double, reduced: Bool = false) -> [Perception.Contact] {
        engine.advance(time: time, size: size, query: nil, phase: "idle", personality: .init(), reduced: reduced)
    }

    func testTapBetweenFramesAndSpatialDoubleTap() {
        let e = Perception()
        send(e,.began,0)
        send(e,.ended,0.065)
        XCTAssertEqual(frame(e,0.07).first?.gesture,.tap)
        send(e,.began,0.14,id:2)
        send(e,.ended,0.21,x:105,id:2)
        XCTAssertEqual(frame(e,0.22).last?.gesture,.doubleTap)
        send(e,.began,0.25,x:200,id:3)
        send(e,.ended,0.33,x:200,id:3)
        XCTAssertEqual(frame(e,0.34).last?.gesture,.tap)
        XCTAssertTrue(frame(e,1).isEmpty)
    }

    func testNoPressureImpersonationAndSustainedHold() {
        let e = Perception()
        send(e,.began,0,force:.nan)
        let start = frame(e,0).first!
        XCTAssertNil(start.force)
        let press = frame(e,0.62).first!
        XCTAssertEqual(press.gesture,.longPress)
        XCTAssertNil(press.force)
        XCTAssertGreaterThan(press.strength,start.strength)
        XCTAssertEqual(frame(e,1.6).first?.gesture,.hold)
        send(e,.ended,1.7)
        let end = frame(e,1.8).first!
        XCTAssertFalse(end.active)
        XCTAssertEqual(frame(e,1.85).first?.gesture,.release)
        XCTAssertTrue(frame(e,2.2).isEmpty)
    }

    func testPokeAndPushAreDistinct() {
        let e = Perception()
        send(e,.began,0,force:0.91)
        send(e,.ended,0.09,force:0)
        XCTAssertEqual(frame(e,0.10).first?.gesture,.poke)
        send(e,.began,1)
        send(e,.moved,1.25,radius:21)
        let push = frame(e,1.26).first!
        XCTAssertEqual(push.gesture,.push)
        XCTAssertNil(push.force)
        XCTAssertLessThan(push.confidence,1)
        send(e,.cancelled,1.3)
        XCTAssertTrue(frame(e,1.32).isEmpty)
    }

    func testSlideAndAnchoredDrag() {
        let e = Perception()
        send(e,.began,0)
        send(e,.moved,0.08,x:124)
        let stroke = frame(e,0.09).first!
        XCTAssertEqual(stroke.gesture,.stroke)
        XCTAssertGreaterThan(stroke.velocity.x,0)
        XCTAssertGreaterThan(stroke.stretch,1)
        XCTAssertEqual(frame(e,0.4).first?.stretch ?? 0,1,accuracy:0.01)
        e.reset()
        send(e,.began,1)
        send(e,.moved,1.6,x:140)
        XCTAssertEqual(frame(e,1.61).first?.gesture,.drag)
        XCTAssertEqual(frame(e,1.62,reduced:true).first?.stretch,1)
    }

    func testDetachedAndCancelledInputsDoNotTriggerResponses() {
        let e = Perception()
        e.react = { _ in XCTFail("No surface was touched") }
        send(e,.began,0)
        send(e,.began,0.03,x:140,id:2)
        let contacts = frame(e,0.04)
        XCTAssertEqual(contacts.count,2)
        XCTAssertTrue(contacts.allSatisfy { $0.gesture == .multiTouch })
        send(e,.cancelled,0.10,id:2)
        XCTAssertEqual(frame(e,0.11).count,1)
        XCTAssertNil(e.hint)
        XCTAssertNil(e.gaze)
        XCTAssertEqual(e.blink,0)
        XCTAssertEqual(e.smile,0)
        e.enabled = false
        send(e,.began,0.12)
        XCTAssertTrue(frame(e,0.13).isEmpty)
    }

    func testRejectsInvalidAndStaleSamplesAndBoundsWork() {
        let e = Perception()
        send(e,.began,0,x:.nan)
        send(e,.began,.infinity)
        XCTAssertTrue(frame(e,0).isEmpty)
        send(e,.began,1)
        send(e,.moved,1.01,x:110)
        send(e,.moved,1.001,x:350)
        XCTAssertEqual(frame(e,1.02).first?.point.x,110/400 as Float)
        for id in 2...50 { send(e,.began,1.05,id:id) }
        XCTAssertLessThanOrEqual(frame(e,1.06).count,Perception.limit)
        e.reset()
        XCTAssertTrue(frame(e,1.07).isEmpty)
    }

    private final class Surface: CompanionTouchSurface {
        var time: Double? = 0
        let anchor = CompanionSurfaceQuery.Anchor(mesh:UUID(),triangle:3,barycentric:[0.2,0.3,0.5])
        var visible = true
        var body = CompanionBodyRegion.hair
        private var locations: [SIMD2<Float>] = []
        var point: SIMD2<Float> {
            get { locations[0] }
            set { locations[0] = newValue }
        }
        var picks: Int { locations.count }

        func hit(_ p: SIMD2<Float>) -> CompanionSurfaceQuery.Hit? {
            let id = CompanionSurfaceQuery.Anchor(mesh: anchor.mesh, triangle: anchor.triangle + picks,
                                                  barycentric: anchor.barycentric)
            locations.append(p)
            return track(id)
        }

        func track(_ id: CompanionSurfaceQuery.Anchor) -> CompanionSurfaceQuery.Hit? {
            let index = id.triangle - anchor.triangle
            guard visible, id.mesh == anchor.mesh, locations.indices.contains(index), let time else { return nil }
            let point = locations[index]
            return .init(anchor:id,body:body,position:[0,0,0],normal:[0,0,1],screen:point,uv:.zero,
                         depth:1,vertices:[2,3,4],material:"Test",kind:1,layer:2,region:0,
                         weights:[1:1],guideWeights:[:],guidePosition:[:],joint:1,jointName:"Test",time:time)
        }
    }

    func testConcurrentStrokesFollowBothFingersWithoutTriggeringActions() {
        let engine = Perception()
        engine.haptics = false
        engine.react = { _ in XCTFail("Multiple fingers must not launch an action") }
        let surface = Surface()
        func draw(_ t: Double) -> [Perception.Contact] {
            engine.advance(time:t,size:size,query:surface,phase:"idle",personality:.init(),reduced:false)
        }
        send(engine,.began,0,x:105)
        send(engine,.began,0,x:170,id:2)
        XCTAssertEqual(draw(0).count,2)
        for i in 1...6 {
            let t = Double(i) / 10
            send(engine,.moved,t,x:105 + 18 * Float(i))
            send(engine,.moved,t,x:170 + 17 * Float(i),id:2)
            let contacts = draw(t)
            XCTAssertEqual(contacts.count,2)
            for contact in contacts {
                XCTAssertEqual(contact.gesture,.multiTouch)
                XCTAssertEqual(contact.hit?.screen,contact.point)
                XCTAssertEqual(contact.drag,.zero)
            }
        }
        XCTAssertEqual(surface.picks,14)
        send(engine,.ended,0.61,x:272,id:2)
        send(engine,.moved,0.62,x:245)
        let one = draw(0.63)
        XCTAssertEqual(one.first?.hit?.screen,one.first?.point)
        XCTAssertEqual(surface.picks,15)
        XCTAssertNil(engine.hint)
    }

    func testHeldFingerKeepsAnchorWhileSecondFingerSlides() throws {
        let engine = Perception()
        engine.haptics = false
        let surface = Surface()
        func draw(_ t: Double) -> [Perception.Contact] {
            engine.advance(time:t,size:size,query:surface,phase:"idle",personality:.init(),reduced:false)
        }
        send(engine,.began,0,x:100)
        let held = try XCTUnwrap(draw(0).first?.hit?.anchor)
        send(engine,.began,0.42,x:145,id:2)
        XCTAssertEqual(draw(0.42).count,2)
        send(engine,.moved,0.48,x:125)
        send(engine,.moved,0.48,x:175,id:2)
        let contacts = draw(0.49)
        XCTAssertEqual(contacts.first?.hit?.anchor,held)
        XCTAssertGreaterThan(try XCTUnwrap(contacts.first?.drag.x),0)
        XCTAssertEqual(contacts.last?.hit?.screen,contacts.last?.point)
        XCTAssertEqual(contacts.last?.drag,.zero)
        XCTAssertEqual(surface.picks,3)
    }

    func testDeformedAnchorAndBoundedRelaxation() {
        let e = Perception()
        e.haptics = false
        let s = Surface()
        func draw(_ t: Double) -> Perception.Contact? {
            e.advance(time:t,size:size,query:s,phase:"idle",personality:.init(),reduced:false).first
        }
        send(e,.began,0)
        s.time = nil
        XCTAssertNil(draw(0)?.hit)
        s.time = 0.05
        XCTAssertEqual(draw(0.05)?.hit?.anchor,s.anchor)
        s.point.x = 0.28
        send(e,.moved,0.56,x:370)
        let drag = draw(0.57)!
        XCTAssertEqual(drag.center.x,0.28)
        XCTAssertEqual(drag.gesture,.drag)
        XCTAssertGreaterThan(drag.drag.x * size.x,40)
        XCTAssertLessThanOrEqual(drag.drag.x * size.x,48)
        XCTAssertEqual(s.picks,1)
        send(e,.ended,0.7,x:370)
        let release = draw(0.71)!
        s.point.x = 0.98
        let tail = draw(0.85)!
        XCTAssertGreaterThan(tail.drag.x,0)
        XCTAssertLessThan(tail.drag.x,release.drag.x)
        XCTAssertLessThan(tail.strength,release.strength)
        XCTAssertNil(draw(1.1))
    }

    func testStrokesPickFreshTrianglesWithoutReplayingActions() {
        let e = Perception()
        e.haptics = false
        let s = Surface()
        var actions: [MotionAction] = []
        e.react = { actions.append($0) }
        func draw(_ t: Double) {
            _ = e.advance(time:t,size:size,query:s,phase:"idle",personality:.init(),reduced:false)
        }
        send(e,.began,0)
        draw(0)
        XCTAssertGreaterThan(e.blink,0)
        for i in 1...5 {
            let t = Double(i)/20
            send(e,.moved,t,x:100+Float(i)*24)
            draw(t)
        }
        XCTAssertGreaterThan(s.picks,3)
        XCTAssertEqual(actions.count,1)
        XCTAssertNotNil(e.hint)
        XCTAssertNotNil(e.gaze)
        send(e,.ended,0.3,x:220)
        draw(0.3)
        draw(5)
        XCTAssertNil(e.hint)
        XCTAssertNil(e.gaze)
        send(e,.began,5.1)
        draw(5.1)
        send(e,.ended,5.2)
        draw(5.2)
        XCTAssertEqual(actions.count,2)
        XCTAssertNotEqual(actions.first,actions.last)
        e.allowsReactions = false
        XCTAssertNil(e.gaze)
        XCTAssertEqual(e.smile,0)
        XCTAssertEqual(e.blink,0)
    }

    func testNoCueDuringVoiceOrAcrossBoundaries() {
        let e = Perception()
        e.haptics = false
        let s = Surface()
        e.react = { _ in XCTFail("Touch must not interrupt a voice turn or override a boundary") }
        for phase in ["listening","speaking","thinking","idle"] {
            e.reset()
            e.allowsReactions = phase != "idle"
            send(e,.began,0)
            _ = e.advance(time:0.65,size:size,query:s,phase:phase,personality:.init(),reduced:false)
            XCTAssertNil(e.hint)
            XCTAssertEqual(e.smile,0)
        }
        e.reset()
        e.allowsReactions = true
        s.body = .waist
        send(e,.began,0)
        _ = e.advance(time:0.65,size:size,query:s,phase:"idle",personality:.init(),reduced:false)
        XCTAssertNil(e.gaze)
        XCTAssertNil(e.hint)
    }

    func testSecondTapRefinesContextWithoutReplayingMotion() {
        let e = Perception()
        e.haptics = false
        let s = Surface()
        var count = 0
        e.react = { _ in count += 1 }
        for i in 0..<2 {
            let time = Double(i) * 0.2
            send(e,.began,time,id:i)
            send(e,.ended,time+0.07,id:i)
            _ = e.advance(time:time+0.08,size:size,query:s,phase:"idle",personality:.init(),reduced:false)
        }
        XCTAssertEqual(count,1)
        XCTAssertEqual(e.hint?.contains("double tap"),true)
        XCTAssertEqual(e.hint?.contains("hair"),false)
        e.reset()
        XCTAssertNil(e.hint)
    }
}
