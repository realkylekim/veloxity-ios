import XCTest
@testable import Veloxity

final class SeamLayoutTests:XCTestCase {
    private struct Samples:RandomNumberGenerator {
        var seed:UInt64 = 7823
        mutating func next() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed }
        mutating func number(_ max:CGFloat) -> CGFloat { CGFloat.random(in:0...max,using:&self) }
        mutating func room(_ i:Int) -> CGRect {
            let w:CGFloat = i == 0 ? 320 : i == 1 ? 3840 : 320 + number(i % 3 == 0 ? 120 : 3520)
            return CGRect(x:number(320) - 160,y:number(240) - 120,width:w,height:320 + number(i % 3 == 1 ? 240 : 1840))
        }
    }

    func testWindowsStayReachableAcrossRoomSizes() {
        var samples = Samples()
        for i in 0..<3000 {
            let room = samples.room(i), plan = SeamPlan(room:room)
            var frames = [CGRect]()
            for _ in 0..<Int.random(in:1...14,using:&samples) {
                let frame = CGRect(x:samples.number(10000) - 5000,y:samples.number(10000) - 5000,width:20 + samples.number(4000),height:10 + samples.number(2500))
                for rtl in [true,false] {
                    let kept = plan.keep(frame,rtl:rtl), width = min(120,kept.width)
                    let grip = CGRect(x:rtl ? kept.minX : kept.maxX - width,y:kept.minY,width:width,height:40)
                    XCTAssertTrue(room.insetBy(dx:-1e-7,dy:-1e-7).contains(grip),"\(room) \(grip)")
                    XCTAssertGreaterThanOrEqual(kept.minY,room.minY)
                    XCTAssertEqual(plan.keep(kept,rtl:rtl),kept)
                }
                frames.append(plan.keep(frame))
            }
            let out = plan.tidy(frames)
            XCTAssertEqual(out.count,frames.count)
            let fits = Int(room.width / 200) * Int(room.height / 160) >= frames.count
            for (j,one) in out.enumerated() {
                XCTAssertTrue(room.contains(one),"\(room) \(one)")
                let grip = CGRect(x:one.minX,y:one.minY,width:44,height:40).insetBy(dx:1e-7,dy:1e-7)
                XCTAssertFalse(out[(j + 1)...].contains { grip.intersects($0) })
                if fits { XCTAssertFalse(out[(j + 1)...].contains { one.intersects($0) },"\(out)") }
            }
            let others = i.isMultiple(of:2) ? out : frames
            let next = plan.fresh(CGSize(width:samples.number(4000),height:samples.number(2500)),among:others)
            XCTAssertTrue(room.contains(next),"\(room) \(next)")
            XCTAssertFalse(others.contains { $0.origin == next.origin })
        }
    }

    func testKeepIncludesTheTrailingButtons() {
        let plan = SeamPlan(room:CGRect(x:60,y:50,width:800,height:600))
        for rtl in [true,false] {
            for x:CGFloat in [-2000,2000] {
                let frame = CGRect(x:x,y:3000,width:450,height:300)
                let kept = plan.frame(.free(frame),rtl:rtl)
                XCTAssertEqual(kept.maxY - kept.height,plan.room.maxY - SeamPlan.bar)
                XCTAssertTrue(plan.room.contains(CGRect(x:rtl ? kept.minX : kept.maxX - 122,y:kept.minY,width:122,height:40)))
                XCTAssertEqual(kept.width,frame.width)
            }
        }
    }

    func testFirstWindowAndMatchingNeighbour() {
        let plan = SeamPlan(room:CGRect(x:60,y:40,width:1000,height:700))
        let content = CGSize(width:440,height:380), first = plan.fresh(content,among:[])
        XCTAssertEqual(first.size,CGSize(width:440,height:380 + SeamPlan.bar))
        let next = plan.fresh(content,among:[first])
        XCTAssertEqual(next.minX - first.maxX,6)
        XCTAssertEqual(next.minY,first.minY)
        XCTAssertTrue(plan.room.insetBy(dx:12,dy:12).contains(first.union(next)))
        let large = plan.fresh(CGSize(width:4000,height:2500),among:[])
        XCTAssertEqual(large.width,720); XCTAssertEqual(large.height,504)
        XCTAssertEqual(large.midX,plan.room.midX); XCTAssertLessThan(large.midY,plan.room.midY)
        let left = CGRect(x:72,y:52,width:300,height:676), right = left.offsetBy(dx:676,dy:0)
        let middle = plan.fresh(CGSize(width:320,height:290),among:[left,right])
        XCTAssertFalse(middle.intersects(left)); XCTAssertFalse(middle.intersects(right))
    }

    func testFreshPreservesTheExposedPartOfEachTitle() {
        let plan = SeamPlan(room:CGRect(x:0,y:0,width:320,height:480))
        let back = CGRect(x:12,y:12,width:296,height:440), front = CGRect(x:56,y:12,width:252,height:240)
        let next = plan.fresh(CGSize(width:600,height:600),among:[back,front])
        XCTAssertGreaterThanOrEqual(next.minY,52)
        var frames = [CGRect]()
        for _ in 0..<24 {
            let one = plan.fresh(CGSize(width:900,height:900),among:frames)
            XCTAssertFalse(frames.contains { $0.origin == one.origin })
            XCTAssertTrue(plan.room.contains(one))
            frames.append(one)
        }
    }

    /// A keyboard takes the lower half away. What one types into has to stay above it.
    func testAWindowInSightStaysInSightInALowRoom() {
        var plan = SeamPlan(); plan.whole = CGRect(x:0,y:0,width:940,height:820); plan.room = plan.whole
        let low = plan.inside(CGRect(x:330,y:600,width:570,height:340))
        XCTAssertEqual(low,CGRect(x:330,y:480,width:570,height:340))
        let tall = CGRect(x:0,y:0,width:940,height:1140), under = CGRect(x:330,y:824,width:570,height:320)
        XCTAssertTrue(SeamPlan.seen(under,in:tall),"Four points under the row of programs are nothing")
        XCTAssertFalse(SeamPlan.seen(under.offsetBy(dx:0,dy:200),in:tall))
        XCTAssertEqual(SeamPlan.carry(under,tall,plan.room).maxY,plan.room.maxY,accuracy:0.5)
        plan.room = CGRect(x:0,y:0,width:500,height:200)
        XCTAssertEqual(plan.inside(CGRect(x:330,y:600,width:570,height:340)),plan.room)
    }
    func testARememberedPlaceDoesNotHideWhatIsOpen() {
        let plan = SeamPlan(room:CGRect(x:12,y:30,width:928,height:1130)), there = CGRect(x:86,y:351,width:590,height:485), old = CGRect(x:108,y:281,width:590,height:818)
        guard case .free(let next) = plan.again(.free(old),among:[there]) else { return XCTFail() }
        let hidden = { (one:CGRect) in one.intersection(there).width * one.intersection(there).height }
        XCTAssertLessThan(hidden(next),hidden(old) * 0.7); XCTAssertEqual(next.width,old.width)
        XCTAssertEqual(plan.again(.free(old),among:[]),.free(old)); XCTAssertEqual(plan.again(.left,among:[there]),.left)
    }

    func testGripWinsOverTheMargin() {
        let plan = SeamPlan(room:CGRect(x:0,y:0,width:320,height:320))
        let back = CGRect(x:76,y:140,width:200,height:180), front = CGRect(x:120,y:20,width:200,height:180)
        let next = plan.fresh(plan.room.size,among:[back,front])
        XCTAssertEqual(next.minX,120); XCTAssertEqual(next.maxX,320)
        XCTAssertGreaterThanOrEqual(next.minY,60)
    }

    func testTidyHandlesExactFitsAndCrowdedCascades() {
        let frames = Array(repeating:CGRect(x:0,y:0,width:420,height:350),count:4)
        let exact = SeamPlan(room:CGRect(x:0,y:0,width:400,height:320)).tidy(frames)
        for (i,one) in exact.enumerated() {
            XCTAssertEqual(one.size,CGSize(width:200,height:160))
            XCTAssertFalse(exact[(i + 1)...].contains { one.intersects($0) })
        }
        let phone = SeamPlan(room:CGRect(x:0,y:0,width:320,height:320))
        XCTAssertTrue(phone.tidy([]).isEmpty)
        let pile = phone.tidy(Array(repeating:frames[0],count:20))
        for (i,one) in pile.enumerated() {
            let grip = CGRect(x:one.minX,y:one.minY,width:44,height:40)
            XCTAssertTrue(phone.room.contains(grip))
            XCTAssertFalse(pile[(i + 1)...].contains { grip.intersects($0) })
        }
    }

    func testFractionalOriginsWithNoRoomForGutters() {
        for i in 0..<200 {
            let columns = i % 8 + 1, rows = i % 5 + 1
            let room = CGRect(x:CGFloat(i) / 7,y:CGFloat(i) / 13,width:CGFloat(columns * 200) + CGFloat(i) / 5,height:CGFloat(rows * 160))
            let out = SeamPlan(room:room).tidy(Array(repeating:room,count:columns * rows))
            for (at,one) in out.enumerated() {
                XCTAssertTrue(room.contains(one))
                XCTAssertFalse(out[(at + 1)...].contains { one.intersects($0) })
            }
        }
    }

    func testFoldSeparatesOpenAndTidiedWindows() {
        for hinge in [CGRect(x:390,y:0,width:20,height:760),CGRect(x:0,y:350,width:1080,height:18)] {
            let plan = SeamPlan(room:CGRect(x:0,y:0,width:1080,height:760),fold:hinge)
            let first = plan.fresh(plan.room.size,among:[]), next = plan.fresh(plan.room.size,among:[first])
            XCTAssertFalse(first.intersects(next))
            let frames = [first,next,first,next,first]
            for one in frames + plan.tidy(frames) {
                XCTAssertFalse(hinge.intersects(one)); XCTAssertTrue(plan.room.contains(one))
            }
        }
    }
}

final class SeamMotionTests:XCTestCase {
    private let plan = SeamPlan(room:CGRect(x:20,y:40,width:1000,height:700))
    private let frame = CGRect(x:200,y:160,width:300,height:240)

    func testRubberHasDiminishingTravelAndRespectsTheGrab() {
        let pull = SeamPlan.Pull(plan)
        XCTAssertEqual(pull.rubber(frame),frame)
        let edge = CGRect(origin:plan.room.origin,size:frame.size)
        func travel(_ by:CGFloat) -> CGFloat { edge.minX - pull.rubber(edge.offsetBy(dx:-by,dy:0)).minX }
        XCTAssertGreaterThan(travel(100),0); XCTAssertLessThan(travel(100),100)
        XCTAssertGreaterThan(travel(200),travel(100)); XCTAssertLessThan(travel(200),2 * travel(100))
        let outside = edge.offsetBy(dx:-100,dy:0)
        XCTAssertEqual(pull.rubber(outside,from:outside),outside)
    }

    func testMagnetAlignsOnBothAxesAndLetsGo() {
        let other = CGRect(x:510,y:164,width:100,height:160)
        var pull = SeamPlan.Pull(plan)
        let one = pull.magnet(frame,[other])
        XCTAssertEqual(one.frame.maxX,other.minX - 6); XCTAssertEqual(one.frame.minY,other.minY)
        XCTAssertEqual(one.lines,[.init(vertical:true,at:504),.init(vertical:false,at:164)])
        let drift = one.frame.offsetBy(dx:11,dy:11)
        XCTAssertEqual(plan.magnet(drift,[other]).frame,drift)
        XCTAssertEqual(pull.magnet(drift,[other]).frame,one.frame)
        let away = one.frame.offsetBy(dx:13,dy:13)
        XCTAssertEqual(pull.magnet(away,[other]).frame,away)
        _ = pull.magnet(frame,[other])
        XCTAssertTrue(pull.magnet(frame,[]).lines.isEmpty)
        let centre = plan.magnet(CGRect(x:373,y:276,width:300,height:240),[])
        XCTAssertEqual(centre.frame.midX,plan.room.midX); XCTAssertEqual(centre.frame.midY,plan.room.midY)
        let bottom = plan.magnet(CGRect(x:715,y:495,width:300,height:240),[])
        XCTAssertEqual(bottom.frame.maxX,plan.room.maxX); XCTAssertEqual(bottom.frame.maxY,plan.room.maxY)
    }

    func testCoastMagnetKeepAndHardThrows() {
        XCTAssertEqual(plan.land(frame,CGPoint(x:600,y:0)).minX,299.4,accuracy:0.001)
        let neighbour = CGRect(x:607,y:400,width:260,height:200)
        XCTAssertEqual(plan.land(frame,CGPoint(x:600,y:0),[neighbour]).maxX,601)
        XCTAssertEqual(plan.land(frame,CGPoint(x:50000,y:0)).minX,560)
        XCTAssertEqual(plan.land(frame,CGPoint(x:0,y:-3500)).minY,40)
        XCTAssertNil(plan.throwSpot(frame,CGPoint(x:-1000,y:0)))
        XCTAssertNil(plan.throwSpot(frame,CGPoint(x:2000,y:0)))
        XCTAssertNil(plan.throwSpot(frame,CGPoint(x:-2000,y:-2000)))
        XCTAssertEqual(plan.throwSpot(frame,CGPoint(x:-1600,y:100)),.left)
        XCTAssertEqual(plan.throwSpot(frame.offsetBy(dx:400,dy:0),CGPoint(x:1600,y:0)),.right)
        XCTAssertEqual(plan.throwSpot(frame,CGPoint(x:0,y:-1600)),.top)
        XCTAssertEqual(plan.throwSpot(frame.offsetBy(dx:0,dy:170),CGPoint(x:0,y:1600)),.bottom)
    }

    func testRetargetKeepsBothVelocities() {
        var spring = SeamPlan.Spring(frame,velocity:CGPoint(x:400,y:20))
        spring.target = plan.room
        XCTAssertTrue(spring.step(1.0 / 60))
        let now = spring.frame, speed = spring.velocity, growth = spring.sizeVelocity
        XCTAssertNotEqual(now,frame); XCTAssertNotEqual(growth,.zero)
        spring.target = plan.frame(.right)
        XCTAssertEqual(spring.frame,now); XCTAssertEqual(spring.velocity,speed); XCTAssertEqual(spring.sizeVelocity,growth)
        for _ in 0..<120 { spring.step(1.0 / 120) }
        XCTAssertEqual(spring.frame,spring.target); XCTAssertEqual(spring.velocity,.zero); XCTAssertFalse(spring.step(1.0 / 60))
        spring.target = frame; spring.snap(); XCTAssertEqual(spring.frame,frame)
    }
}

final class SeamScaleTests:XCTestCase {
    func testResolutionZoomAndHostAreIndependent() {
        let pixels = CGSize(width:1200,height:800)
        let a = SeamMeasure(guestPixels:pixels,guestWhole:2,host:2,zoom:100)
        let b = SeamMeasure(guestPixels:pixels,guestWhole:2,host:3,zoom:100)
        XCTAssertEqual(a.size,CGSize(width:600,height:400)); XCTAssertEqual(a.size,b.size)
        XCTAssertTrue(a.exact); XCTAssertFalse(b.exact)
        for whole in 1...3 {
            for host:CGFloat in [1,2,3] {
                for zoom in stride(from:60,through:300,by:5) {
                    let one = SeamMeasure(guestPixels:pixels,guestWhole:whole,host:host,zoom:zoom)
                    XCTAssertEqual(one.each,SeamScale.each(zoom,whole:whole),accuracy:1e-9)
                    let point = one.pixels(one.points(CGPoint(x:53,y:84)))
                    XCTAssertEqual(point.x,53,accuracy:1e-9); XCTAssertEqual(point.y,84,accuracy:1e-9)
                    XCTAssertEqual(one.pixels(one.size).width,1200,accuracy:1e-9)
                    let crisp = one.nearestCrisp(CGFloat(zoom))
                    XCTAssertTrue((60...300).contains(crisp))
                    XCTAssertTrue(SeamMeasure(guestPixels:pixels,guestWhole:whole,host:host,zoom:crisp).exact)
                }
            }
        }
        XCTAssertEqual(b.nearestCrisp(70),200.0 / 3,accuracy:1e-9)
        XCTAssertEqual(b.nearestCrisp(140),400.0 / 3,accuracy:1e-9)
    }

    func testDensityRemembersAndRespectsTouchSize() {
        typealias Density = ControlTaste.Density
        func choose(_ width:CGFloat,_ height:CGFloat = 700,_ was:Density? = nil) -> Density {
            SeamDensity.choose(CGSize(width:width,height:height),previous:was)
        }
        XCTAssertEqual(choose(410),.compact); XCTAssertEqual(choose(430,700,.compact),.compact)
        XCTAssertEqual(choose(410,700,.regular),.regular); XCTAssertEqual(choose(450,700,.compact),.regular)
        XCTAssertEqual(choose(1100,240),.compact); XCTAssertEqual(choose(1100),.expanded)
        XCTAssertEqual(choose(990,700,.expanded),.expanded); XCTAssertEqual(choose(1010,700,.regular),.regular)
        XCTAssertEqual(SeamDensity.choose(CGSize(width:980,height:700),pointer:true),.expanded)
        XCTAssertEqual(SeamDensity.choose(CGSize(width:500,height:700),textScale:1.5),.compact)
        var taste = ControlTaste(); taste.touch = 68
        for density in Density.allCases {
            let one = SeamDensity.metrics(density,taste:taste)
            XCTAssertGreaterThanOrEqual(one.touch,68); XCTAssertGreaterThanOrEqual(one.rowHeight,one.touch)
        }
        taste.density = .expanded
        XCTAssertEqual(SeamDensity.metrics(for:CGSize(width:320,height:320),taste:taste).density,.expanded)
    }
}
