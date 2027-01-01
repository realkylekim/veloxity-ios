import XCTest

@MainActor
final class TuningLabUITests: XCTestCase {
    private func shot(_ name:String) {
        let attachment = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func enterStudio() throws -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-debug-model-hub", "-AppleLanguages", "(en)"]
        app.launch()
        let installed = app.descendants(matching:.any)["On this iPhone"].firstMatch
        XCTAssertTrue(installed.waitForExistence(timeout:10))
        installed.tap()
        let search = app.textFields["hub.library.search"].firstMatch
        if search.waitForExistence(timeout:2) {
            search.tap()
            search.typeText("SmolLM")
        }
        let query = NSPredicate(format:"identifier BEGINSWITH %@ AND label CONTAINS[c] %@", "hub.installed.", "SmolLM")
        let model = app.buttons.matching(query).firstMatch
        if !model.waitForExistence(timeout:2) || !model.isHittable { app.swipeUp() }
        if !model.waitForExistence(timeout:4) {
            shot("Local library")
            throw XCTSkip("Requires the locally installed SmolLM model on the simulator.")
        }
        model.tap()
        let runtime = app.buttons["studio.tab.2"].firstMatch
        XCTAssertTrue(runtime.waitForExistence(timeout:7))
        runtime.tap()
        return app
    }

    func testDeviceInferenceSettings() throws {
        let app = try enterStudio()
        let settings = app.buttons["studio.inference"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:6))
        if !settings.isHittable { app.swipeUp() }
        settings.tap()
        let picker = app.descendants(matching:.any)["inference.backend"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout:5))
        shot("Device inference settings")
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout:4))
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(settings.waitForExistence(timeout:5))
    }

    private func enter() throws -> XCUIApplication {
        let app = try enterStudio()
        let lab = app.buttons["studio.tuning.lab"].firstMatch
        XCTAssertTrue(lab.waitForExistence(timeout:6))
        XCTAssertTrue(lab.isEnabled)
        shot("Runtime workspace")
        lab.tap()
        XCTAssertTrue(app.buttons["tuning.start"].firstMatch.waitForExistence(timeout:5))
        return app
    }

    func testInferenceTuningLab() throws {
        let app = try enter()
        shot("Search plan")
        let panes = app.segmentedControls.firstMatch
        XCTAssertTrue(panes.buttons["Sampling"].waitForExistence(timeout:5))
        let paired = app.switches["tuning.paired"].firstMatch
        XCTAssertTrue(paired.waitForExistence(timeout:4))
        paired.tap()
        let change = app.buttons["tuning.editPolicy"].firstMatch
        XCTAssertTrue(change.waitForExistence(timeout:4))
        XCTAssertFalse(app.buttons["tuning.start"].firstMatch.isEnabled)
        change.tap()
        XCTAssertTrue(app.buttons["tuning.save"].firstMatch.waitForExistence(timeout:5))
        shot("Sampling policy")
        app.buttons["Reorder stages"].firstMatch.tap()
        let move = app.buttons["tuning.move.topK.down"].firstMatch
        XCTAssertTrue(move.waitForExistence(timeout:4))
        move.tap()
        let topP = app.buttons["tuning.move.topP.down"].firstMatch
        XCTAssertTrue(topP.waitForExistence(timeout:3))
        XCTAssertLessThan(topP.frame.midY,move.frame.midY)
        shot("Reordered stages")
        panes.buttons["Search"].tap()
        XCTAssertTrue(app.buttons["tuning.start"].firstMatch.waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["tuning.start"].firstMatch.isEnabled)
        shot("Matched comparison")
        panes.buttons["Results"].tap()
        let selection = NSPredicate(format:"label IN %@", ["No experiments yet","History"])
        XCTAssertTrue(app.staticTexts.matching(selection).firstMatch.waitForExistence(timeout:5))
        shot("No selection")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["studio.tuning.lab"].firstMatch.waitForExistence(timeout:5))
    }

    // Explicit opt-in. Writes a real paused study and leaves all runtime profiles untouched.
    func testTuningLabRunAndPause() throws {
        let app = try enter()
        app.buttons["tuning.start"].firstMatch.tap()
        let pause = app.buttons["tuning.pause"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout:10))
        let observed = NSPredicate(format:"label MATCHES %@",".*[1-9][0-9]*.*")
        let progressed = XCTNSPredicateExpectation(predicate:observed,object:pause)
        XCTAssertEqual(XCTWaiter.wait(for:[progressed],timeout:25),.completed)
        shot("Live measurements")
        pause.tap()
        XCTAssertTrue(app.buttons["tuning.resume"].firstMatch.waitForExistence(timeout:10))
        shot("Saved checkpoint")
        let prepare = app.buttons["Prepare export"].firstMatch
        XCTAssertTrue(prepare.waitForExistence(timeout:5))
        prepare.tap()
        XCTAssertTrue(app.buttons["Share"].firstMatch.waitForExistence(timeout:5))
        shot("Export ready")
    }
}
