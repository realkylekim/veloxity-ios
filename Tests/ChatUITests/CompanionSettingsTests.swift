import XCTest

/// Opens each settings destination from the real menu over one live scene.
/// Captures carry TEST_RUNNER_CAPTURE_TAG so a before and after can be paired.
@MainActor final class CompanionSettingsTests: XCTestCase {
    private var tag: String { ProcessInfo.processInfo.environment["CAPTURE_TAG"] ?? "now" }

    private func launch(_ extra: [String] = [], look: String = "lumine") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models", "-debug-companion", "-companion-character", look,
                               "-companion-conversation", "-companion.activeScope", "uitest"] + (extra.contains("-AppleLanguages") ? [] : ["-AppleLanguages", "(en)"]) + extra
        app.launch()
        XCTAssertTrue(app.buttons["companion.settings"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.activityIndicators.firstMatch.waitForNonExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 1.2)
        return app
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = tag + " " + name
        image.lifetime = .keepAlways
        add(image)
    }

    private func open(_ app: XCUIApplication, _ id: String) {
        app.buttons["companion.settings"].firstMatch.tap()
        let item = app.buttons[id].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 4), id)
        item.tap()
        Thread.sleep(forTimeInterval: 0.9)
    }

    private func back(_ app: XCUIApplication) {
        app.buttons["companion.page.back"].firstMatch.tap()
        XCTAssertTrue(app.buttons["companion.graphics.open"].firstMatch.waitForExistence(timeout: 4))
        Thread.sleep(forTimeInterval: 0.5)
    }

    /// The same capture pass for any language, text size or system setting.
    private func walk(_ extra: [String] = [], backdrop: String? = nil) {
        let app = launch(extra)
        app.buttons["companion.settings"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 0.6)
        if let backdrop {
            app.buttons["companion.graphics.open"].firstMatch.tap()
            let choice = app.buttons["companion.graphics.background." + backdrop].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 4))
            choice.tap()
            Thread.sleep(forTimeInterval: 1.5)
            back(app)
        }
        shot(app, "menu")
        for (name, id) in [("graphics", "companion.graphics.open"), ("appearance", "companion.appearance"),
                           ("messages", "companion.messages"), ("dictionary", "speech.lexicon.title"),
                           ("account", "companion.account.title")] {
            let row = app.buttons[id].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 4), id)
            if !row.isHittable { app.swipeUp() }
            row.tap()
            XCTAssertTrue(app.buttons["companion.page.back"].firstMatch.waitForExistence(timeout: 4), id)
            Thread.sleep(forTimeInterval: 0.7)
            shot(app, name)
            back(app)
        }
    }

    func testPagesOverADarkScene() { walk(backdrop: "halloween") }
    func testPagesOverABrightScene() { walk(backdrop: "mist") }
    func testPagesOverTheBlueHourScene() { walk(backdrop: "blueHour") }
    func testPagesInGerman() { walk(["-AppleLanguages", "(de)"]) }
    func testPagesInArabic() { walk(["-AppleLanguages", "(ar)"]) }
    func testPagesAtAccessibilitySize() {
        walk(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
    }

    func testMessageEditsNeedSaveOrCancel() {
        let app = launch()
        open(app, "companion.messages")
        let toggle = app.switches["companion.messages.enabled"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 4))
        if toggle.value as? String == "0" { toggle.switches.firstMatch.tap() }
        let save = app.buttons["companion.messages.save"].firstMatch
        Thread.sleep(forTimeInterval: 0.5)
        shot(app, "messages edited")
        // An unsaved page stays when the scene behind it is touched.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.14)).tap()
        XCTAssertTrue(save.exists && save.isEnabled)
        app.buttons["companion.messages.hours"].firstMatch.tap()
        Thread.sleep(forTimeInterval: 0.6)
        shot(app, "messages hours")
        back(app)
        app.buttons["companion.messages"].firstMatch.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 4))
        XCTAssertEqual(toggle.value as? String, "0", "Cancel must not keep the edit")
        XCTAssertFalse(save.isEnabled)
    }

    func testDictionaryAddsEditsAndDeletes() {
        let app = launch()
        open(app, "speech.lexicon.title")
        shot(app, "dictionary empty")
        app.buttons["speech.add"].firstMatch.tap()
        let term = app.textFields["speech.term"].firstMatch, reading = app.textFields["speech.reading"].firstMatch
        let save = app.buttons["speech.save"].firstMatch
        XCTAssertTrue(term.waitForExistence(timeout: 4))
        XCTAssertFalse(save.isEnabled)
        term.typeText("Xythera")
        Thread.sleep(forTimeInterval: 0.6)
        shot(app, "dictionary editor")
        reading.tap()
        reading.typeText("zih theer uh")
        XCTAssertTrue(save.isEnabled && save.isHittable && reading.isHittable)
        shot(app, "dictionary ready")
        save.tap()
        let entry = app.buttons["speech.entry.Xythera"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 4))
        Thread.sleep(forTimeInterval: 0.6)
        shot(app, "dictionary list")
        entry.tap()
        XCTAssertTrue(term.waitForExistence(timeout: 4))
        // A notation the pack cannot read is refused, and the saved form survives.
        app.buttons["speech.mode.phones"].firstMatch.tap()
        reading.tap()
        reading.typeText("12345")
        save.tap()
        XCTAssertTrue(app.staticTexts["speech.invalid"].firstMatch.waitForExistence(timeout: 4))
        shot(app, "dictionary invalid")
        app.buttons["companion.page.back"].firstMatch.tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 4))
        entry.tap()
        let delete = app.buttons["speech.delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 4))
        if !delete.isHittable { app.scrollViews.firstMatch.swipeUp() }
        delete.tap()
        XCTAssertTrue(entry.waitForNonExistence(timeout: 4))
    }
}
