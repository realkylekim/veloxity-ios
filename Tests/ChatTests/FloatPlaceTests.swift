import XCTest
@testable import Veloxity

final class FloatPlaceTests:XCTestCase {
    private let phone = FloatRoom(screen:CGRect(x:0,y:0,width:420,height:912),area:CGRect(x:12,y:120,width:396,height:640),shape:0.625)
    private func middle(_ room:FloatRoom,_ x:CGFloat,_ y:CGFloat) -> CGRect { let size = room.size(room.usual); return CGRect(x:x - size.width / 2,y:y - size.height / 2,width:size.width,height:size.height) }

    func testItStartsAtTheLowerRight() {
        let frame = phone.frame(FloatRest())
        XCTAssertEqual(frame.maxX,phone.area.maxX,accuracy:0.01); XCTAssertEqual(frame.maxY,phone.area.maxY,accuracy:0.01)
        XCTAssertEqual(frame.height / frame.width,0.625,accuracy:0.001)
    }
    func testAThrowGoesToTheSideItWasThrownAt() {
        XCTAssertFalse(phone.land(middle(phone,300,400),CGPoint(x:-1500,y:0),FloatRest()).right)
        XCTAssertTrue(phone.land(middle(phone,120,400),CGPoint(x:1500,y:0),FloatRest()).right)
        // Without speed it is the nearer side.
        XCTAssertFalse(phone.land(middle(phone,150,400),.zero,FloatRest()).right)
        // A hard throw across the screen ends at the edge, it is not put away.
        XCTAssertFalse(phone.land(middle(phone,300,400),CGPoint(x:-5000,y:0),FloatRest()).stashed)
    }
    func testItRestsAnywhereAlongASideAndSnapsNearACorner() {
        let free = phone.land(middle(phone,300,430),.zero,FloatRest())
        XCTAssertEqual(phone.frame(free).midY,430,accuracy:0.5)
        XCTAssertEqual(phone.land(middle(phone,300,phone.area.minY + phone.size(phone.usual).height / 2 + 30),.zero,FloatRest()).away,0)
    }
    func testPushedOverTheSideItIsPutAway() {
        let rest = phone.land(middle(phone,390,400),CGPoint(x:600,y:0),FloatRest())
        XCTAssertTrue(rest.stashed && rest.right)
        XCTAssertGreaterThan(phone.frame(rest).minX,phone.screen.maxX)
        let left = phone.land(middle(phone,20,400),CGPoint(x:-600,y:0),FloatRest())
        XCTAssertTrue(left.stashed && !left.right); XCTAssertLessThan(phone.frame(left).maxX,0)
    }
    func testItKeepsClearOfOtherWindows() {
        let call = CGRect(x:276,y:560,width:132,height:198), frame = phone.frame(FloatRest(),avoiding:[call])
        XCTAssertFalse(frame.intersects(call)); XCTAssertTrue(phone.area.contains(frame))
    }
    func testItFitsWhenTheRoomGetsSmall() {
        // Keyboard, a turned phone, a narrow iPad window, a tall desktop.
        for (screen,area,shape) in [(CGSize(width:420,height:912),CGRect(x:12,y:120,width:396,height:300),0.625),(CGSize(width:912,height:420),CGRect(x:70,y:8,width:772,height:300),0.625),(CGSize(width:320,height:1000),CGRect(x:12,y:76,width:296,height:820),0.625),(CGSize(width:420,height:912),CGRect(x:12,y:120,width:396,height:640),2.1)] as [(CGSize,CGRect,CGFloat)] {
            let room = FloatRoom(screen:CGRect(origin:.zero,size:screen),area:area,shape:shape)
            for width in [nil,40,2000] as [CGFloat?] { var rest = FloatRest(); rest.width = width; rest.away = 5000; XCTAssertTrue(room.area.insetBy(dx:-0.01,dy:-0.01).contains(room.frame(rest)),"\(screen) \(shape)") }
            XCTAssertGreaterThan(room.large,room.usual * 0.99)
        }
    }
    func testTheSpringCanBeTurnedRoundAndKeepsItsSpeed() {
        var motion = PanelMotion()
        motion.tune(response:0.42,ratio:0.78)
        let here = PanelPose(frame:CGRect(x:0,y:0,width:200,height:125)), there = PanelPose(frame:CGRect(x:200,y:300,width:200,height:125),small:1)
        motion.snap(here); motion.aim(there)
        for _ in 0..<12 { motion.step(1 / 120) }
        let before = motion.pose.frame.midX
        motion.aim(here); motion.step(1 / 120)
        XCTAssertGreaterThan(motion.pose.frame.midX,before,"it goes on for a moment before it turns")
        for _ in 0..<240 where !motion.settled { motion.step(1 / 120) }
        XCTAssertTrue(motion.settled); XCTAssertTrue(motion.pose.near(here))
    }
}
