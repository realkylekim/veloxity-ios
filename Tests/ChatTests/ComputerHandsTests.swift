import XCTest
@testable import Veloxity

@MainActor final class ComputerHandsTests:XCTestCase {
    private let room = CGRect(x:10,y:70,width:400,height:800)

    func testThePointerIsSlowForSmallMovesAndFastForLongOnes() {
        XCTAssertEqual(HandMath.gain(0),0.85,accuracy:0.001)
        var last:CGFloat = 0
        for speed in stride(from:CGFloat(0),through:3000,by:50) { let now = HandMath.gain(speed); XCTAssertGreaterThanOrEqual(now,last); last = now }
        XCTAssertLessThan(HandMath.gain(100),1); XCTAssertGreaterThan(HandMath.gain(900),2)
        XCTAssertLessThanOrEqual(HandMath.gain(99999),2.96)
    }
    func testThePictureComesInOnlyNearAnEdge() {
        XCTAssertEqual(HandMath.edge(CGPoint(x:room.midX,y:room.midY),room),.zero)
        XCTAssertGreaterThan(HandMath.edge(CGPoint(x:room.minX + 5,y:room.midY),room).x,0)
        XCTAssertLessThan(HandMath.edge(CGPoint(x:room.maxX - 5,y:room.midY),room).x,0)
        XCTAssertLessThan(HandMath.edge(CGPoint(x:room.midX,y:room.maxY - 5),room).y,0)
        XCTAssertEqual(HandMath.edge(CGPoint(x:room.minX - 300,y:room.midY),room).x,620,accuracy:0.01)
    }
    func testThePictureFollowsAPointerThatWouldLeave() {
        let large = CGRect(x:-300,y:-300,width:1200,height:1600)
        XCTAssertEqual(HandMath.follow(CGPoint(x:room.midX,y:room.midY),large,in:room),.zero)
        let by = HandMath.follow(CGPoint(x:room.maxX + 40,y:room.midY),large,in:room)
        XCTAssertEqual(by.x,-96,accuracy:0.01); XCTAssertEqual(by.y,0)
        // What fits already is not moved.
        XCTAssertEqual(HandMath.follow(CGPoint(x:room.maxX,y:room.maxY),room,in:room),.zero)
    }
    func testTheControlStaysInTheRoomWhateverItsSize() {
        for right in [true,false] { for height in [CGFloat(0),0.5,1,3,-1] { for size in [CGSize(width:52,height:52),CGSize(width:320,height:52),CGSize(width:380,height:560),CGSize(width:900,height:1200)] {
            let frame = HelmPlace(right:right,height:height).frame(size,in:room)
            XCTAssertTrue(room.insetBy(dx:-0.01,dy:-0.01).contains(frame),"\(right) \(height) \(size) \(frame)")
            if size.width < room.width { XCTAssertEqual(right ? frame.maxX : frame.minX,right ? room.maxX : room.minX,accuracy:0.01) }
        } } }
    }
    func testTheControlGoesWhereItIsThrownAndRestsWhereItIsLeft() {
        XCTAssertFalse(HelmPlace.land(CGPoint(x:300,y:400),CGPoint(x:-1500,y:0),in:room).right)
        XCTAssertTrue(HelmPlace.land(CGPoint(x:120,y:400),CGPoint(x:1500,y:0),in:room).right)
        XCTAssertFalse(HelmPlace.land(CGPoint(x:120,y:400),.zero,in:room).right)
        let rest = HelmPlace.land(CGPoint(x:300,y:433),.zero,in:room)
        XCTAssertEqual(rest.frame(CGSize(width:52,height:52),in:room).midY,433,accuracy:0.5)
        XCTAssertEqual(HelmPlace.land(CGPoint(x:300,y:433),CGPoint(x:0,y:9000),in:room).height,1)
    }
    func testKeysHoldForOneThenLockThenLetGo() {
        let held = HeldKeys(); var news = 0; held.changed = { news += 1 }
        held.touch("ctrl"); XCTAssertEqual(held.held["ctrl"],.once)
        held.touch("shift"); held.touch("shift"); XCTAssertEqual(held.held["shift"],.locked)
        held.used(); XCTAssertEqual(held.names,["shift"])
        held.touch("shift"); XCTAssertTrue(held.names.isEmpty)
        held.touch("alt"); XCTAssertEqual(held.take().count,1); XCTAssertTrue(held.names.isEmpty)
        XCTAssertGreaterThan(news,4)
    }
    func testOwnShortcutsAreReadOrRefused() {
        XCTAssertEqual(OwnKeys.read("Ctrl + Alt + T"),"ctrl+alt+t")
        XCTAssertEqual(OwnKeys.read("ctrl-shift-escape"),"ctrl+shift+escape")
        for bad in ["","+","ctrl+ctrl","ctrl+nothing","a+b+c+d+e+f"] { XCTAssertNil(OwnKeys.read(bad),bad) }
    }
    func testAWordInTheMakingStaysHereUntilItIsFinished() {
        let hands = ScreenHands(); var shown:[String] = []
        hands.composing = { text,_ in shown.append(text) }
        hands.setMarkedText("ni",selectedRange:NSRange(location:2,length:0))
        XCTAssertEqual(hands.text(in:HandsRange(0,2)),"ni"); XCTAssertNotNil(hands.markedTextRange)
        hands.deleteBackward(); XCTAssertEqual(shown.last,"n")
        hands.insertText("你"); XCTAssertNil(hands.markedTextRange); XCTAssertEqual(shown.last,"")
        XCTAssertFalse(hands.commanding)
    }
    /// Keyboards that put words together say the letter of a command twice.
    func testTheLetterOfACommandDoesNotStartAWord() {
        let hands = ScreenHands(); let one = NSRange(location:1,length:0)
        hands.keys.touch("ctrl"); hands.setMarkedText("v",selectedRange:one)
        // Without a computer nothing is sent, so what was held is let go here.
        hands.keys.forget(); hands.setMarkedText("v",selectedRange:one)
        XCTAssertNil(hands.markedTextRange)
        hands.setMarkedText("n",selectedRange:one); XCTAssertNotNil(hands.markedTextRange)
    }
}
