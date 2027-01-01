import XCTest

@MainActor final class LocalVaultUITests:XCTestCase {
    private func capture(_ name:String) {
        Thread.sleep(forTimeInterval:0.5)
        let shot = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testDirectOfflineShortcut() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-AppleLocale","en_US","-welcomeCompleted","YES","-display.startPage","Home"]
        app.launchEnvironment["VELOXITY_VAULT_UI_TEST"] = UUID().uuidString
        app.launch()
        app.buttons["Tools"].firstMatch.tap()
        let tile = app.buttons["Vault"].firstMatch
        if !tile.isHittable { app.swipeUp() }
        tile.press(forDuration:0.8)
        let volume = app.buttons["openVeraVolume"].firstMatch
        XCTAssertTrue(volume.waitForExistence(timeout:5))
        volume.tap()
        let choose = app.buttons["Choose a container (.hc)"].firstMatch
        XCTAssertTrue(choose.waitForExistence(timeout:5))
        capture("10-direct")
    }

    func testOfflineRoundTrip() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-AppleLocale","en_US","-welcomeCompleted","YES","-inferencePolicy","onDeviceOnly","-display.startPage","Home"]
        app.launchEnvironment["VELOXITY_VAULT_UI_TEST"] = UUID().uuidString
        app.launch()
        app.buttons["Tools"].firstMatch.tap()
        let vault = app.buttons["Vault"].firstMatch
        if !vault.isHittable { app.swipeUp() }
        vault.tap()
        let local = app.staticTexts["Offline vault"].firstMatch
        XCTAssertTrue(local.waitForExistence(timeout:6))
        capture("01-panel")
        local.tap()
        let pass = app.secureTextFields["localPassword"].firstMatch
        let confirmation = app.secureTextFields["localConfirm"].firstMatch
        let submit = app.buttons["localSubmit"].firstMatch
        let lock = app.buttons["localLock"].firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout:6))
        capture("02-create")
        XCTAssertFalse(submit.isEnabled)
        app.buttons["openVeraVolume"].firstMatch.tap()
        XCTAssertTrue(app.buttons["cancelVolume"].firstMatch.waitForExistence(timeout:3))
        XCTAssertFalse(submit.isEnabled)
        capture("08-VeraCrypt")
        app.buttons["cancelVolume"].firstMatch.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout:3))
        app.buttons["localAdvanced"].firstMatch.tap()
        XCTAssertTrue(app.secureTextFields["localPIM"].firstMatch.waitForExistence(timeout:3))
        capture("12-advanced")
        let value = "localvaultfixture123"
        pass.tap()
        pass.typeText(value)
        confirmation.tap()
        confirmation.typeText(value + "x")
        let warning = app.staticTexts["localMismatch"].firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout:3))
        XCTAssertTrue(warning.label.contains("don’t match"))
        XCTAssertFalse(submit.isEnabled)
        capture("11-mismatch")
        confirmation.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertFalse(warning.exists)
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        XCTAssertTrue(lock.waitForExistence(timeout:8))
        capture("03-mounted")
        app.buttons["New private note"].firstMatch.tap()
        let name = app.secureTextFields["Name"].firstMatch
        name.tap()
        name.typeText("Receipt")
        let body = app.secureTextFields["Note"].firstMatch
        body.tap()
        body.typeText("offline content")
        app.buttons["paletteSubmit"].firstMatch.tap()
        let item = app.buttons["Receipt.txt"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout:5))
        capture("09-note-list")
        lock.tap()
        XCTAssertTrue(pass.waitForExistence(timeout:5))
        XCTAssertFalse(item.exists)
        capture("04-locked")
        app.buttons["Read-only mount"].firstMatch.tap()
        pass.tap()
        pass.typeText(value)
        submit.tap()
        XCTAssertTrue(item.waitForExistence(timeout:8))
        XCTAssertFalse(app.buttons["Import file"].exists)
        capture("05-readonly")
        item.tap()
        XCTAssertTrue(app.staticTexts["offline content"].firstMatch.waitForExistence(timeout:4))
        XCTAssertFalse(app.buttons["Delete file"].exists)
        capture("06-note")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval:1)
        app.activate()
        XCTAssertTrue(pass.waitForExistence(timeout:5))
        XCTAssertFalse(app.staticTexts["offline content"].exists)
        capture("07-return")
    }
}
