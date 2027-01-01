import XCTest

@MainActor final class CarouselTests: XCTestCase {
    let app = XCUIApplication()
    func capture(_ name: String) {
        Thread.sleep(forTimeInterval:0.6)
        let file = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        file.name = name; file.lifetime = .keepAlways; add(file)
        let tree = XCTAttachment(string:app.debugDescription)
        tree.name = name; tree.lifetime = .keepAlways; add(tree)
    }

    func testCrownAndConversation() throws {
        continueAfterFailure = false
        app.launch()
        let center = app.buttons["dot.center"].firstMatch
        if !center.waitForExistence(timeout:12) { capture("00 Launch"); XCTFail("Expected a paired phone with a Dot"); return }
        print("START_RAIL_MOVIE")
        capture("01 Roster")
        let first = center.label
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.24)
        Thread.sleep(forTimeInterval:0.65)
        capture("02 Crown")
        XCTAssertNotEqual(first,center.label,"Paired QA requires two named Dots")
        XCUIDevice.shared.rotateDigitalCrown(delta: -0.24)
        capture("02 Reverse")
        XCTAssertEqual(first, center.label)
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.24)
        capture("02 Restore")
        XCTAssertNotEqual(first,center.label)
        center.tap()
        capture("03 Dot")
        app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.76)).press(forDuration:0.14,thenDragTo:app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.39)),withVelocity:.slow,thenHoldForDuration:0.24)
        capture("04 Timeline")
        let message = app.buttons.matching(identifier:"dot.message").firstMatch
        XCTAssertTrue(message.waitForExistence(timeout:5))
        XCTAssertFalse(message.label.contains("**Role:**"))
        if message.exists {
            message.tap()
            Thread.sleep(forTimeInterval:2)
            capture("05 Message")
            let disclosure = app.buttons["dot.timeline"].firstMatch
            XCTAssertTrue(disclosure.waitForExistence(timeout:6) && disclosure.isHittable)
            disclosure.tap()
            capture("05 Events")
            disclosure.tap()
            app.swipeUp()
            capture("06 Read")
        }
    }

    func testGestureAndHealth() {
        continueAfterFailure = false
        app.launch()
        let center = app.buttons["dot.center"].firstMatch
        XCTAssertTrue(center.waitForExistence(timeout:15))
        let first = center.label
        let a = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.64))
        let b = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.24))
        a.press(forDuration:0.13,thenDragTo:b,withVelocity:70,thenHoldForDuration:0.25)
        capture("10 Gesture")
        XCTAssertNotEqual(first,center.label)
        app.buttons["ellipsis"].firstMatch.tap()
        capture("11 Options")
        app.buttons["Health"].firstMatch.tap()
        Thread.sleep(forTimeInterval:1)
        capture("12 Water")
        app.swipeUp()
        capture("13 Energy")
    }
}
