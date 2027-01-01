import XCTest

final class HomeTests: XCTestCase {
    override func setUp() {
        super.setUp()
        XCUIDevice.shared.orientation = .portrait
    }

    func testHubNavigationAndSearch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-debug-model-hub","-AppleLanguages","(en)"]
        app.launch()
        // Simulator can restore the ordinary home scene during installation,
        // before launching with this test's deep-link arguments.
        if app.buttons["temporary-chat"].firstMatch.waitForExistence(timeout:1) {
            app.terminate()
            app.launch()
        }
        let field = app.textFields["models.search"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout:8))
        for id in ["hub.source.magnet","hub.source.starmesh"] {
            let source = app.buttons[id].firstMatch
            XCTAssertTrue(source.waitForExistence(timeout:4))
            XCTAssertTrue(source.isHittable)
        }
        capture(app,"Get")
        for name in ["Downloads","On this","Get"] {
            let item = app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@",name)).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout:5))
            item.tap()
            capture(app,name+" tab")
        }
        XCTAssertTrue(field.waitForExistence(timeout:5))
        field.tap()
        field.typeText("local model")
        XCTAssertEqual(field.value as? String,"local model")
        capture(app,"Focused")
    }

    private func openStarMesh() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-welcomeCompleted","YES","-AppleLanguages","(en)"]
        app.launch()
        let sidebar = app.buttons["Hide sidebar"].firstMatch
        let tools = UIDevice.current.userInterfaceIdiom == .pad ? app.cells["Tools"].firstMatch : app.buttons["Tools"].firstMatch
        XCTAssertTrue(tools.waitForExistence(timeout:15))
        if !sidebar.exists { tools.tap() }
        let mesh = sidebar.exists ? app.cells["StarMesh"].firstMatch : app.buttons["StarMesh"].firstMatch
        XCTAssertTrue(mesh.waitForExistence(timeout:5))
        if !mesh.isHittable { app.swipeUp() }
        mesh.tap()
        XCTAssertTrue(app.buttons["Ask"].firstMatch.waitForExistence(timeout:10))
        return app
    }

    func testMeshAskLayout() throws {
        let app = openStarMesh()
        capture(app,"Nearby")
        app.buttons["Ask"].firstMatch.tap()
        let disclosure = app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@", "owner can read")).firstMatch
        let noModel = app.staticTexts["Nobody nearby lends a model"].firstMatch
        let choose = app.buttons["Choose a model"].firstMatch
        XCTAssertTrue(disclosure.waitForExistence(timeout:4) || noModel.exists || choose.exists)
        capture(app,"Ask nearby")
        if disclosure.exists {
            let window = app.windows.firstMatch.frame
            XCTAssertTrue(window.contains(disclosure.frame))
            let composer = app.descendants(matching:.any)["meshComposer"].firstMatch
            XCTAssertTrue(composer.waitForExistence(timeout:3))
            XCTAssertLessThan(composer.frame.height, window.height * 0.25)
            XCTAssertLessThan(disclosure.frame.maxY,composer.frame.minY)
            let privacy = app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@", "Only chat text")).firstMatch
            if privacy.exists { XCTAssertLessThan(privacy.frame.maxY,composer.frame.minY) }
        }
    }

    /// Requires a phone with StarMesh background activity already enabled.
    /// Do not request location or change the participant's settings in a test.
    func testMeshDynamicIsland() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let app = openStarMesh()
        let size = app.windows.firstMatch.frame.size
        try XCTSkipUnless(size.height > size.width)
        let board = XCUIApplication(bundleIdentifier:"com.apple.springboard")
        XCUIDevice.shared.press(.home)
        defer { app.activate() }
        XCTAssertTrue(board.wait(for:.runningForeground,timeout:6))
        func screen(_ name:String) {
            let attachment = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        Thread.sleep(forTimeInterval:1)
        screen("Compact activity")
        // iOS can move StarMesh to the detached minimal bubble when
        // another activity occupies the primary island. Follow its real frame.
        let label = NSPredicate(format:"label CONTAINS[c] 'device' OR label BEGINSWITH 'Paused' OR label CONTAINS[c] 'nearby' OR label == 'StarMesh'")
        let candidates = board.descendants(matching:.any).matching(label)
        try XCTSkipUnless(candidates.firstMatch.waitForExistence(timeout:3),"No active StarMesh status exposed by SpringBoard")
        let indicator = try XCTUnwrap(candidates.allElementsBoundByIndex.first { $0.frame.midY < 65 })
        let point = indicator.frame
        board.coordinate(withNormalizedOffset:.zero)
            .withOffset(CGVector(dx:point.midX,dy:point.midY)).press(forDuration:0.85)
        Thread.sleep(forTimeInterval:0.65)
        screen("Expanded activity")
        let expanded = candidates.allElementsBoundByIndex.first { $0.frame.minY > 50 && $0.frame.maxY < 260 && $0.label != "StarMesh" }
        XCTAssertNotNil(expanded,"The status must appear below the camera")
    }

    func testStationKitNavigation() throws {
        let app = openStarMesh()
        let tools = app.buttons["Tools"].firstMatch
        let stations = app.buttons["Stations"].firstMatch
        XCTAssertTrue(stations.waitForExistence(timeout:10))
        capture(app,"Mesh")
        let shelf = app.buttons["Shelf"].firstMatch
        let rail = app.buttons["mesh.back"].firstMatch
        let back = rail.exists ? rail : app.buttons["Back"].firstMatch
        if shelf.exists {
            shelf.tap()
            XCTAssertTrue(back.waitForExistence(timeout:5))
            if rail.exists { XCTAssertEqual(back.frame.midX,tools.frame.midX,accuracy:3) }
            capture(app,"Shelf")
            back.tap()
            XCTAssertTrue(stations.waitForExistence(timeout:5))
        }
        stations.tap()
        let setup = app.buttons["Set up a station"].firstMatch
        XCTAssertTrue(setup.waitForExistence(timeout:5))
        if !setup.isHittable { app.swipeUp() }
        setup.tap()
        let kit = app.buttons["Send the tool"].firstMatch
        XCTAssertTrue(kit.waitForExistence(timeout:6))
        let pane = app.scrollViews.allElementsBoundByIndex.first { $0.frame.contains(CGPoint(x:kit.frame.midX,y:$0.frame.midY)) }
        for _ in 0..<3 where !kit.isHittable {
            let area = pane ?? app.windows.firstMatch
            area.coordinate(withNormalizedOffset:CGVector(dx:0.65,dy:0.82)).press(forDuration:0.05,
                thenDragTo:area.coordinate(withNormalizedOffset:CGVector(dx:0.65,dy:0.32)))
        }
        XCTAssertTrue(kit.isEnabled && kit.isHittable)
        capture(app,"Station kit")
        kit.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].firstMatch.waitForExistence(timeout:4)
            || app.buttons["Copy"].firstMatch.exists || app.staticTexts["StarMesh Station"].firstMatch.exists)
        capture(app,"Station export")
    }

    func testPluginDesks() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-welcomeCompleted","YES","-inferencePolicy","onDeviceOnly","-AppleLanguages","(en)"]
        app.launch()
        let tools = UIDevice.current.userInterfaceIdiom == .pad ? app.cells["Tools"].firstMatch : app.buttons["Tools"].firstMatch
        XCTAssertTrue(tools.waitForExistence(timeout:15))
        tools.tap()
        let plugins = app.buttons["Plugins"].firstMatch
        XCTAssertTrue(plugins.waitForExistence(timeout:5))
        plugins.tap()
        for (name,kind) in [("Create image","image"),("Deep research","research"),("Search","search"),("Study","study")] {
            let item = app.staticTexts[name].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout:7),name)
            item.tap()
            let field = app.textViews["plugin-input"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout:5),name)
            let example = app.buttons["plugin.sample." + kind + "1"].firstMatch
            XCTAssertTrue(example.waitForExistence(timeout:5))
            capture(app,kind)
            let sample = example.label
            example.tap()
            XCTAssertEqual(field.value as? String,sample)
            app.buttons["Close"].firstMatch.tap()
            XCTAssertTrue(field.waitForNonExistence(timeout:5))
        }
        app.staticTexts["Skills"].firstMatch.tap()
        let filter = app.buttons["skills.installed"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout:6))
        capture(app,"Skills market")
        filter.tap()
        XCTAssertTrue(filter.isSelected)
        filter.tap()
        XCTAssertFalse(filter.isSelected)
    }

    func testHubRemoteVariantAndStudio() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-debug-model-hub","-AppleLanguages","(en)"]
        app.launch()
        let field = app.textFields["models.search"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout:8))
        field.tap()
        field.typeText("https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF\n")
        let result = app.buttons["hub.repo.bartowski/SmolLM2-135M-Instruct-GGUF"].firstMatch
        guard result.waitForExistence(timeout:20) else {
            capture(app,"Catalog connection")
            XCTFail("Unable to resolve repository URL")
            return
        }
        capture(app,"Search")
        result.tap()
        let variant = app.buttons["variant.Q4_K_M"].firstMatch
        let resolved = variant.waitForExistence(timeout:15)
        capture(app,"Variants")
        XCTAssertTrue(resolved)
        variant.tap()
        XCTAssertTrue(app.buttons["studio.tab.3"].firstMatch.waitForExistence(timeout:6))
        capture(app,"Studio")
        if app.frame.width >= 740 {
            app.buttons["studio.tab.2"].firstMatch.tap()
            for x in [0.22,0.67] {
                let start = app.coordinate(withNormalizedOffset:CGVector(dx:x,dy:0.76))
                let end = app.coordinate(withNormalizedOffset:CGVector(dx:x,dy:0.26))
                start.press(forDuration:0.05,thenDragTo:end)
            }
            capture(app,"WideStudio")
        }
    }

    func testDestinationsAndBotChat() throws {
        let server = try LocalChatServer(); let ready = expectation(description:"Server ready")
        server.start(ready); wait(for:[ready],timeout:5); defer { server.listener.cancel() }
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages", "(en)"]
        app.launchEnvironment["VELOXITY_PRODUCTION"] = "false"
        app.launchEnvironment["VELOXITY_LOCAL_PORT"] = String(try XCTUnwrap(server.listener.port).rawValue)
        app.launchArguments += ["-welcomeCompleted","YES"]
        app.launch()
        let height = app.otherElements["homeComposer"].frame.height
        for page in ["Chat","Dot","Tools"] {
            app.buttons[page].tap()
            switch page {
            case "Chat": XCTAssertTrue(app.buttons["Write a message"].exists)
            case "Dot":
                XCTAssertTrue(app.staticTexts["Say hello to Dot"].waitForExistence(timeout:6))
                app.textViews["nativeDraft"].tap()
                app.textViews["nativeDraft"].typeText("Hello Bot")
                app.buttons["Send message"].tap()
                XCTAssertTrue(app.staticTexts["Your draft arrived in the native workspace."].waitForExistence(timeout:6))
            default:
                XCTAssertEqual(app.descendants(matching:.any)["toolSearch"].firstMatch.frame.height,height,accuracy:1)
                XCTAssertTrue(app.buttons["Files"].exists)
                XCTAssertTrue(app.buttons["Subagents"].exists)
            }
            let shot = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
            shot.name = page
            shot.lifetime = .keepAlways
            add(shot)
        }
        app.buttons["Dot"].tap()
        XCTAssertTrue(app.staticTexts["Hello Bot"].waitForExistence(timeout:5))
        app.buttons["Conversations"].tap()
        XCTAssertTrue(app.buttons["drawer-new"].waitForExistence(timeout:5))
        capture(app,"Bot history")
    }

    func testWorkModeSurvivesReopeningAtMedium() {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)"]
        app.launchArguments += ["-welcomeCompleted","YES","-display.startPage","Home"]
        app.launch()
        let write = app.buttons["Write a message"]
        capture(app,"EffortStart")
        XCTAssertTrue(write.waitForExistence(timeout:8))
        write.tap()
        if !app.buttons["Effort"].waitForExistence(timeout:3), write.isHittable { write.tap() }
        XCTAssertTrue(app.buttons["Effort"].waitForExistence(timeout:5))
        app.buttons["Effort"].tap()
        app.buttons["Work"].tap()
        let rail = app.descendants(matching:.any)["effortTrack"]
        rail.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
        XCTAssertEqual(rail.value as? String,"Medium")
        app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.28)).tap()
        app.buttons["Effort"].tap()
        capture(app,"01 Reopened effort")
        XCTAssertEqual(rail.value as? String,"Medium")
        XCTAssertTrue(app.buttons["Work"].isSelected)
    }

    func testCompanionPhysicalDrag() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-debug-companion", "-companion-character", "lumine",
                               "-companion-conversation", "-companion-touch-proof",
                               "-AppleLanguages", "(en)"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "1"
        app.launch()
        let attach = app.buttons["companion.attach"].firstMatch
        let camera = app.buttons["companion.camera"].firstMatch
        let photos = app.buttons["companion.photos"].firstMatch
        XCTAssertTrue(attach.waitForExistence(timeout: 15))
        XCTAssertTrue(app.activityIndicators.firstMatch.waitForNonExistence(timeout: 15))
        XCTAssertTrue(attach.isHittable)
        capture(app, "Companion before stage drag")

        // Use the actual stage in the default portrait framing, including its gesture recognizers.
        let face = app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.305))
        let fringe = app.coordinate(withNormalizedOffset: CGVector(dx: 0.58, dy: 0.215))
        let crown = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.20))
        face.press(forDuration: 0.38, thenDragTo: fringe, withVelocity: .slow, thenHoldForDuration: 0.25)
        fringe.press(forDuration: 0.38, thenDragTo: crown, withVelocity: .slow, thenHoldForDuration: 0.25)
        capture(app, "Companion after stage drag")

        XCTAssertFalse(camera.exists)
        attach.tap()
        XCTAssertTrue(camera.waitForExistence(timeout: 5))
        XCTAssertTrue(camera.isHittable && photos.isHittable)
        capture(app, "Companion attachments after stage drag")
        attach.tap()
        XCTAssertTrue(camera.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.textFields["companion.text"].firstMatch.isHittable)
    }

    func testCompanionOverviewKeepsTheLiveSession() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-debug-companion", "-companion-character", "lumine",
                               "-companion-conversation", "-AppleLanguages", "(en)"]
        app.launch()
        // Simulator can restore the ordinary home scene during installation,
        // before launching with this test's deep-link arguments.
        if app.buttons["temporary-chat"].firstMatch.waitForExistence(timeout:1) {
            app.terminate()
            app.launch()
        }
        let avatar = app.buttons["companion.overview.open"].firstMatch
        let field = app.textFields["companion.text"].firstMatch
        XCTAssertTrue(avatar.waitForExistence(timeout: 20))
        XCTAssertTrue(app.activityIndicators.firstMatch.waitForNonExistence(timeout: 15))
        let loading = app.descendants(matching: .any)["companion.loading"].firstMatch
        XCTAssertTrue(loading.waitForNonExistence(timeout: 20))
        let talk = app.buttons["companion.talk"].firstMatch
        let stage = app.windows.firstMatch.frame
        XCTAssertTrue(talk.isHittable)
        XCTAssertTrue(stage.contains(talk.frame), "Window \(stage), microphone \(talk.frame)")
        let framing = app.buttons["companion.framing"].firstMatch
        XCTAssertTrue(framing.waitForExistence(timeout: 5))
        framing.tap()
        let medium = app.buttons["companion.shot.medium"].firstMatch
        XCTAssertTrue(medium.waitForExistence(timeout: 4))
        capture(app, "Companion framing")
        for shot in ["portrait", "waist", "medium", "full"] {
            let option = app.buttons["companion.shot." + shot].firstMatch
            XCTAssertTrue(option.isHittable)
            XCTAssertTrue(stage.contains(option.frame), "Window \(stage), option \(option.frame)")
            XCTAssertFalse(framing.frame.intersects(option.frame), "Trigger \(framing.frame), option \(option.frame)")
            XCTAssertGreaterThan(option.frame.width, 52)
        }
        medium.tap()
        XCTAssertTrue(medium.waitForNonExistence(timeout: 4))
        if stage.width >= 700 {
            let settings = app.buttons["companion.settings"].firstMatch
            let leftEdge = min(settings.frame.minX, avatar.frame.minX)
            settings.tap()
            let graphics = app.buttons["companion.graphics.open"].firstMatch
            XCTAssertTrue(graphics.waitForExistence(timeout: 4))
            for item in ["companion.graphics.open", "companion.appearance", "companion.messages"] {
                let row = app.buttons[item].firstMatch
                XCTAssertTrue(row.isHittable)
                XCTAssertLessThan(row.frame.maxX, leftEdge)
            }
            capture(app, "Companion settings beside rail")
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
            XCTAssertTrue(graphics.waitForNonExistence(timeout: 4))
        }
        field.tap(); field.typeText("Still here")
        avatar.tap()
        let profile = app.buttons["companion.overview.profile"].firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 6))
        // A returning companion can already have an entry on this device.
        let diary = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR identifier BEGINSWITH %@",
            "companion.diary.empty", "companion.diary.card."
        )).firstMatch
        XCTAssertTrue(diary.waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 0.8)
        capture(app, "Overview live")
        profile.tap()
        let page = app.scrollViews["companion.profile"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.8)
        capture(app, "Profile live")
        // On the split layout only the reading column scrolls.
        page.swipeUp()
        let back = app.buttons["companion.overview.back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 3) && back.isHittable)
        capture(app, "Profile scrolled live")
        back.tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 5))
        back.tap()
        XCTAssertTrue(avatar.waitForExistence(timeout: 6) && avatar.isHittable)
        XCTAssertTrue(avatar.label.contains("Lumine"))
        XCTAssertEqual(field.value as? String, "Still here")
        Thread.sleep(forTimeInterval: 0.8)
        capture(app, "Companion after overview")
        avatar.tap()
        app.buttons["companion.overview.more"].firstMatch.tap()
        // SwiftUI's system Menu can expose its two actions as unlabeled
        // collection cells on iOS 26. The second opens the character chooser.
        let choose = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "companion.overview.characters", "Choose a character"
        )).firstMatch
        if choose.waitForExistence(timeout: 2) {
            choose.tap()
        } else {
            let rows = app.collectionViews.cells
            XCTAssertEqual(rows.count, 2)
            rows.element(boundBy: 1).tap()
        }
        XCTAssertTrue(profile.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["companion.pick.lumine"].firstMatch.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        capture(app, "Chooser from overview")
    }

    func testCompanionEffectInspector() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-debug-companion", "-companion-character", "ribbon",
                               "-companion-conversation", "-AppleLanguages", "(en)"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "1"
        app.launch()
        func tap(_ id: String) {
            let button = app.buttons["companion." + id].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 15), id)
            button.tap()
        }
        tap("settings")
        tap("graphics.open")
        tap("graphics.page.effects")
        let slider = app.sliders["companion.graphics.effects.density"].firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        let pane = app.descendants(matching: .any)["companion.graphics.panel"].firstMatch
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Emotion Effects"
        attachment.lifetime = .keepAlways
        add(attachment)
        #if DEBUG
        let expand = app.buttons["companion.graphics.effects.preview"].firstMatch
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        if !expand.isHittable { pane.swipeUp() }
        expand.tap()
        let transition = app.buttons["companion.graphics.effects.transition"].firstMatch
        XCTAssertTrue(transition.waitForExistence(timeout: 5))
        let replay = app.buttons["companion.graphics.effects.replay"].firstMatch
        XCTAssertTrue(replay.waitForExistence(timeout: 5))
        if !replay.isHittable { pane.swipeUp() }
        replay.tap()
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "Emotion Preview"
        preview.lifetime = .keepAlways
        add(preview)
        #endif
        tap("graphics.done")
        XCTAssertTrue(app.textFields["companion.text"].waitForExistence(timeout: 4))
    }

    func testCompanionAttachmentMenu() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-debug-companion", "-companion-character", "lumine",
                               "-companion-conversation", "-AppleLanguages", "(en)"]
        app.launchEnvironment["MTL_DEBUG_LAYER"] = "1"
        app.launch()
        let attach = app.buttons["companion.attach"].firstMatch
        let camera = app.buttons["companion.camera"].firstMatch
        let photos = app.buttons["companion.photos"].firstMatch
        let field = app.textFields["companion.text"].firstMatch
        let talk = app.buttons["companion.talk"].firstMatch
        let send = app.buttons["companion.send"].firstMatch
        XCTAssertTrue(attach.waitForExistence(timeout: 15))
        XCTAssertTrue(attach.isHittable)
        XCTAssertFalse(camera.exists)
        XCTAssertTrue(talk.isHittable)
        XCTAssertFalse(send.exists)
        let lens = talk.frame
        XCTAssertEqual(lens.height, 52, accuracy: 1)
        XCTAssertEqual(lens.width, lens.height, accuracy: 1)
        let addCenter = attach.frame.midX
        let initialHeight = attach.frame.height
        let closedField = field.frame
        capture(app, "Companion closed composer")
        attach.tap()
        let opened = camera.waitForExistence(timeout: 5)
        capture(app, "Companion attachment menu")
        XCTAssertTrue(opened)
        XCTAssertTrue(camera.isHittable && photos.isHittable)
        XCTAssertGreaterThanOrEqual(camera.frame.height, 44)
        XCTAssertGreaterThanOrEqual(photos.frame.height, 44)
        XCTAssertFalse(camera.frame.intersects(photos.frame))
        // Leave enough space for the menu and input to remain separate glass surfaces.
        XCTAssertGreaterThanOrEqual(attach.frame.minY - max(camera.frame.maxY, photos.frame.maxY), 8)
        XCTAssertEqual(camera.frame.minX, attach.frame.minX, accuracy: 1)
        XCTAssertEqual(talk.frame.midX, lens.midX, accuracy: 1)
        XCTAssertEqual(talk.frame.midY, lens.midY, accuracy: 1)
        XCTAssertEqual(field.frame.maxX, closedField.maxX, accuracy: 1)
        XCTAssertGreaterThan(field.frame.minX, closedField.minX)
        XCTAssertEqual(attach.frame.height, initialHeight, accuracy: 1)
        XCTAssertEqual(attach.frame.midX, addCenter, accuracy: 1)
        attach.tap()
        XCTAssertTrue(photos.waitForNonExistence(timeout: 4))
        XCTAssertFalse(camera.exists)
        XCTAssertEqual(field.frame.minX, closedField.minX, accuracy: 1)
        field.tap()
        attach.tap()
        XCTAssertTrue(photos.waitForExistence(timeout: 5))
        XCTAssertTrue(camera.isHittable && photos.isHittable)
        field.tap()
        XCTAssertTrue(camera.waitForNonExistence(timeout: 4))
        XCTAssertTrue(field.isHittable)
        field.typeText("x")
        XCTAssertTrue(send.waitForExistence(timeout: 4))
        XCTAssertTrue(send.isHittable)
        XCTAssertFalse(talk.exists)
        XCTAssertEqual(send.frame.height, lens.height, accuracy: 1)
        XCTAssertEqual(send.frame.midX, lens.midX, accuracy: 1)
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(talk.waitForExistence(timeout: 4))
        XCTAssertFalse(send.exists)
    }

    func testComposerEffortAndAttachmentMenu() {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)"]
        app.launchArguments += ["-welcomeCompleted","YES"]
        app.launch()
        let write = app.buttons["Write a message"].firstMatch
        XCTAssertTrue(write.wait(for:\.isHittable,toEqual:true,timeout:12))
        write.tap()
        let draft = app.textViews["nativeDraft"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout:6))
        draft.tap()
        if app.keys["t"].exists {
            for letter in ["t","e","x","t"] { app.keys[letter].tap() }
        } else {
            draft.typeText("text")
        }
        _ = app.keyboards.firstMatch.waitForExistence(timeout:2)
        capture(app,"Composer")
        app.buttons["Effort"].tap()
        app.buttons["Work"].tap()
        let slider = app.descendants(matching:.any)["effortTrack"]
        slider.coordinate(withNormalizedOffset:CGVector(dx:0.9,dy:0.5)).tap()
        XCTAssertEqual(slider.value as? String,"Ultra")
        capture(app,"Work effort")
        app.buttons["Chat"].firstMatch.tap()
        capture(app,"Chat effort")
        app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.28)).tap()
        XCTAssertEqual(app.textViews["nativeDraft"].value as? String,"text")
        let composerFrame = app.otherElements["homeComposer"].frame
        let composerHeight = composerFrame.height
        let headerBottom = app.buttons["temporary-chat"].firstMatch.frame.maxY
        app.buttons["Workspace tools"].tap()
        if composerFrame.minY - headerBottom >= 260 {
            XCTAssertGreaterThan(app.buttons["Camera"].firstMatch.frame.minY,headerBottom)
        }
        XCTAssertLessThanOrEqual(app.buttons["Plugins"].firstMatch.frame.maxY,composerFrame.minY)
        for name in ["Camera","Photos","Files","Plugins"] { XCTAssertTrue(app.buttons[name].firstMatch.exists) }
        if app.keyboards.firstMatch.exists, app.keyboards.firstMatch.frame.minY < app.frame.maxY {
            XCTAssertLessThanOrEqual(app.buttons["Plugins"].firstMatch.frame.maxY, app.keyboards.firstMatch.frame.minY+2)
        }
        capture(app,"Media menu")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertEqual(app.otherElements["homeComposer"].frame.height,composerHeight,accuracy:1)
        app.buttons["Workspace tools"].tap()
        app.buttons["Photos"].firstMatch.tap()
        // The picker grows out of the menu, so it goes back rather than closing.
        XCTAssertTrue(app.buttons["mediaBack"].firstMatch.waitForExistence(timeout:5))
    }

    func testLeftSwipeNeverRevealsSidebar() {
        let app = XCUIApplication()
        app.launchEnvironment["VELOXITY_PRODUCTION"] = "false"
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-welcomeCompleted","YES","-display.startPage","Home"]
        app.launch()
        XCTAssertTrue(app.buttons["Conversations"].firstMatch.waitForExistence(timeout:8))
        let left = app.coordinate(withNormalizedOffset:CGVector(dx:0.10,dy:0.46))
        let right = app.coordinate(withNormalizedOffset:CGVector(dx:0.90,dy:0.46))
        let item = app.buttons["drawer-Tools"].firstMatch
        right.press(forDuration:0.12,thenDragTo:left)
        XCTAssertFalse(item.waitForExistence(timeout:2))
        app.coordinate(withNormalizedOffset:CGVector(dx:0.995,dy:0.46)).press(forDuration:0.12,thenDragTo:left)
        XCTAssertFalse(item.waitForExistence(timeout:2))
        // The explicit button and the swipe to close are unchanged.
        app.buttons["Conversations"].firstMatch.tap()
        XCTAssertTrue(item.waitForExistence(timeout:5))
        right.press(forDuration:0.12,thenDragTo:left)
        XCTAssertTrue(item.waitForNonExistence(timeout:5))
    }

    /// The transcript must dissolve behind the composer and tabs, in both appearances.
    func testConversationBlursBehindHomeControls() throws { try homeBlur("Dark") }
    func testLightConversationBlursBehindHomeControls() throws { try homeBlur("Light") }

    private func homeBlur(_ appearance:String) throws {
        let server = try LocalChatServer(); let ready = expectation(description:"Loopback ready")
        server.start(ready); wait(for:[ready],timeout:5); defer { server.listener.cancel() }
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-welcomeCompleted","YES","-display.startPage","Home","-display.appearance",appearance]
        app.launchEnvironment["VELOXITY_PRODUCTION"] = "false"
        app.launchEnvironment["VELOXITY_LOCAL_PORT"] = String(try XCTUnwrap(server.listener.port).rawValue)
        app.launch()
        app.buttons["Write a message"].tap()
        let line = "The lanterns along the river were lit one by one while we talked about the long way home. "
        app.textViews["nativeDraft"].typeText(String(repeating:line,count:13))
        app.buttons["Send message"].tap()
        let tools = app.buttons["Tools"].firstMatch
        XCTAssertTrue(app.textViews["chat-answer"].firstMatch.waitForExistence(timeout:12))
        XCTAssertTrue(tools.waitForExistence(timeout:8))
        let before = tools.frame
        app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.35))
            .press(forDuration:0.05,thenDragTo:app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.62)))
        capture(app,"Home blur \(appearance)")
        XCTAssertEqual(tools.frame,before)
        XCTAssertTrue(tools.isHittable)
        tools.tap()
        XCTAssertTrue(app.buttons["Files"].waitForExistence(timeout:5))
        Thread.sleep(forTimeInterval:0.6)
        capture(app,"Tools blur \(appearance)")
    }

    func testEdgePanRevealsSidebar() {
        let app = XCUIApplication()
        app.launchEnvironment["VELOXITY_PRODUCTION"] = "false"
        app.launchArguments = ["-local-models","-AppleLanguages","(en)"]
        app.launchArguments += ["-welcomeCompleted","YES"]
        app.launch()
        let from = app.coordinate(withNormalizedOffset:CGVector(dx:0.09,dy:0.46))
        let middle = app.coordinate(withNormalizedOffset:CGVector(dx:0.2,dy:0.46))
        from.press(forDuration:0.12,thenDragTo:middle,withVelocity:.slow,thenHoldForDuration:0.45)
        XCTAssertFalse(app.buttons["drawer-Tools"].exists)
        from.press(forDuration:0.12,thenDragTo:app.coordinate(withNormalizedOffset:CGVector(dx:0.84,dy:0.46)))
        XCTAssertTrue(app.buttons["drawer-Tools"].waitForExistence(timeout:5))
        capture(app,"Sidebar")
        app.buttons["drawer-Tools"].tap()
        XCTAssertTrue(app.buttons["Subagents"].waitForExistence(timeout:5))
        app.descendants(matching:.any)["toolSearch"].firstMatch.tap()
        app.descendants(matching:.any)["toolSearch"].firstMatch.typeText("files")
        XCTAssertTrue(app.buttons["Files"].exists)
        XCTAssertFalse(app.buttons["Subagents"].exists)
        app.descendants(matching:.any)["toolSearch"].firstMatch.typeText("zzz")
        XCTAssertTrue(app.staticTexts["No matching tools"].exists)
    }

    private func capture(_ app:XCUIApplication,_ name:String) {
        let attachment = XCTAttachment(screenshot:app.windows.firstMatch.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    /// Runs against the signed-in local Console session without launching another service.
    func testCompactTabComposerAlignment() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)"]
        app.launchEnvironment["VELOXITY_PRODUCTION"] = "false"
        app.launchArguments += ["-welcomeCompleted","YES"]
        app.launch()
        let home = app.otherElements["homeComposer"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout:6))
        let reference = home.frame
        XCTAssertGreaterThan(reference.height,0)
        func verify(_ field:XCUIElement) {
            XCTAssertTrue(field.waitForExistence(timeout:8))
            let frame = field.frame
            XCTAssertEqual(frame.minX,reference.minX,accuracy:0.5)
            XCTAssertEqual(frame.minY,reference.minY,accuracy:0.5)
            XCTAssertEqual(frame.width,reference.width,accuracy:0.5)
            XCTAssertEqual(frame.height,reference.height,accuracy:0.5)
        }
        let sidebar = app.collectionViews.staticTexts
        let newChat = app.buttons["sidebar-new"].firstMatch
        let wide = newChat.exists
        let editor = app.textViews["nativeDraft"].firstMatch
        let tools = app.descendants(matching:.any)["toolSearch"].firstMatch
        func verifyEditor() {
            XCTAssertTrue(editor.waitForExistence(timeout:5))
            let effort = app.buttons["Effort"].firstMatch
            XCTAssertTrue(effort.waitForExistence(timeout:5))
            XCTAssertGreaterThan(home.frame.height,reference.height)
            XCTAssertGreaterThan(editor.frame.height,0)
            XCTAssertLessThanOrEqual(editor.frame.maxY,effort.frame.minY + 0.5)
            app.buttons["Back"].firstMatch.tap()
            verify(home)
        }
        app.buttons["Write a message"].firstMatch.tap()
        verifyEditor()
        for _ in 0..<2 {
            (wide ? sidebar["Dot"] : app.buttons["Dot"]).firstMatch.tap()
            XCTAssertTrue(editor.waitForExistence(timeout:8))
            verify(app.otherElements["dotComposer"].firstMatch)
            capture(app,"Dot")
            if wide { editor.tap() }
            (wide ? sidebar["Tools"] : app.buttons["Tools"]).firstMatch.tap()
            verify(tools)
            capture(app,"Tools")
            if wide {
                tools.tap()
                sidebar["Dot"].firstMatch.tap()
                verify(app.otherElements["dotComposer"].firstMatch)
                newChat.tap()
                verifyEditor()
            } else {
                app.buttons["Chat"].firstMatch.tap()
                verify(home)
            }
            capture(app,"Chat")
        }
    }

    func testDraggingLensSelectsTools() {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages", "(en)"]
        app.launchArguments += ["-welcomeCompleted","YES"]
        app.launch()
        let center = CGVector(dx:0.5, dy:0.5)
        app.buttons["Chat"].coordinate(withNormalizedOffset:center).press(forDuration:0.15,
            thenDragTo:app.buttons["Tools"].coordinate(withNormalizedOffset:center))
        XCTAssertTrue(app.buttons["Files"].waitForExistence(timeout:5))
    }

    func testDraftSurvivesClosingTheEditor() {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages", "(en)"]
        app.launchArguments += ["-welcomeCompleted","YES"]
        app.launch()
        app.buttons["Tools"].tap()
        XCTAssertTrue(app.buttons["Files"].waitForExistence(timeout:5))
        for oldCard in ["Think through an idea","Turn notes into a plan","Open workspace"] {
            XCTAssertFalse(app.buttons[oldCard].exists)
        }
        app.buttons["Chat"].firstMatch.tap()
        app.buttons["Write a message"].tap()
        let draft = app.textViews["nativeDraft"]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        let original="Help me think through this idea: glaciers"
        draft.tap()
        draft.typeText(original)
        XCTAssertEqual(draft.value as? String,original)
        app.buttons["Back"].tap()
        app.buttons["Write a message"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.value as? String,original)
    }
}

import Network

/// Local HTTP fixture for the app process. Responses use the chat project's public wire format.
private final class LocalChatServer {
    var signedOut = false
    var failNextLogin = false
    var failureDelay:Double = 0
    let listener:NWListener
    let queue = DispatchQueue(label:"chat.ui.fixture")
    init() throws {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        listener = try NWListener(using:params)
    }
    func start(_ ready:XCTestExpectation) {
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.start(queue:queue); receive(c,buffer:Data())
        }
        listener.start(queue:queue)
    }
    func receive(_ c:NWConnection,buffer:Data) {
        c.receive(minimumIncompleteLength:1,maximumLength:65536){ part,_,done,_ in
            let bytes = buffer+(part ?? Data())
            guard let end = bytes.range(of:Data("\r\n\r\n".utf8)) else { if !done { self.receive(c,buffer:bytes) }; return }
            let head = String(decoding:bytes[..<end.lowerBound],as:UTF8.self)
            let length = head.components(separatedBy:"\r\n").first{$0.lowercased().hasPrefix("content-length:")}.flatMap{Int($0.dropFirst(15).trimmingCharacters(in:.whitespaces))} ?? 0
            if bytes.count-end.upperBound < length && !done { self.receive(c,buffer:bytes); return }
            let path = head.split(separator:" ").dropFirst().first ?? ""
            let payload:String,contentType:String
            if path == "/api/v1/chat/completions" {
                contentType = "text/event-stream"
                payload = "data: {\"choices\":[{\"delta\":{\"content\":\"Your draft arrived in the native workspace.\"}}]}\n\ndata: [DONE]\n\n"
            } else {
                contentType = "application/json"
                switch path {
                case "/api/v1/auth/me": payload = "{\"id\":\"\(self.account)\",\"name\":\"Test user\",\"locale\":\"en\",\"email\":\"test@example.org\"}"
                case "/api/v1/files": payload = #"{"items":[{"id":"folder","name":"Documents","kind":"folder"},{"id":"report","name":"Report.txt","mediaType":"text/plain"}]}"#
                case "/api/v1/files?parent=folder": payload = #"{"items":[],"crumbs":[{"name":"Documents"}]}"#
                case "/api/v1/chat/agents/room": payload = #"{"tasks":[{"name":"Research","doing":"Reading notes"}],"lines":[{"text":"Ready for review","name":"Research"}]}"#
                case "/api/v1/connectors": payload = #"{"personal":[{"id":"drive","provider":"drive","title":"Drive","status":"connected"}]}"#
                case "/api/v1/skills": payload = #"{"skills":[{"id":"test","name":"Writing","description":"Polish a draft"}]}"#
                case "/api/v1/account/subscription": payload = #"{"subscription":{"name":"Plus"},"invoices":[{"number":"Receipt 1","status":"Paid"}]}"#
                case "/api/v1/vault": payload = #"{"e2eeEnabled":true,"storageMode":"sealed"}"#
                default: payload = "{}"
                }
            }
            let fail = path == "/api/v1/auth/me" && self.failNextLogin
            if fail { self.failNextLogin = false }
            let result = fail ? "503 Unavailable" : self.signedOut && path == "/api/v1/auth/me" ? "401 Unauthorized" : "200 OK"
            let response = "HTTP/1.1 \(result)\r\nContent-Type: \(contentType)\r\nContent-Length: \(payload.utf8.count)\r\nConnection: close\r\n\r\n"+payload
            self.queue.asyncAfter(deadline:.now() + (fail ? self.failureDelay : 0)) {
                c.send(content:Data(response.utf8),completion:.contentProcessed{ _ in c.cancel() })
            }
        }
    }
    let account = UUID().uuidString
}

extension HomeTests {
    func testBotServerRecovery() throws {
        let server = try LocalChatServer(); server.failNextLogin = true; server.failureDelay = 2
        let ready = expectation(description:"Server ready")
        server.start(ready); wait(for:[ready],timeout:5); defer { server.listener.cancel() }
        let app = XCUIApplication(); app.launchArguments = ["-local-models","-AppleLanguages","(en)"]
        app.launchEnvironment["VELOXITY_PRODUCTION"] = "false"
        app.launchEnvironment["VELOXITY_LOCAL_PORT"] = String(try XCTUnwrap(server.listener.port).rawValue)
        app.launchArguments += ["-welcomeCompleted","YES"]
        app.launch(); app.buttons["Dot"].tap()
        XCTAssertTrue(app.staticTexts["Loading…"].exists)
        capture(app,"Loading")
        XCTAssertTrue(app.staticTexts["Server unavailable"].waitForExistence(timeout:5))
        capture(app,"Server unavailable")
        app.buttons["Retry"].tap()
        XCTAssertTrue(app.staticTexts["Say hello to Dot"].waitForExistence(timeout:5))
        capture(app,"Empty Bot")
    }
    func testNativeSendAndStream() throws {
        let server = try LocalChatServer(); let ready = expectation(description:"Loopback ready")
        server.start(ready); wait(for:[ready],timeout:5); defer { server.listener.cancel() }
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)"]
        app.launchEnvironment["VELOXITY_PRODUCTION"] = "false"
        app.launchEnvironment["VELOXITY_LOCAL_PORT"] = String(try XCTUnwrap(server.listener.port).rawValue)
        app.launchArguments += ["-welcomeCompleted","YES"]
        app.launch()
        app.buttons["Write a message"].tap()
        app.textViews["nativeDraft"].typeText("Check my draft")
        app.buttons["Send message"].tap()
        XCTAssertTrue(app.buttons["Conversation"].waitForExistence(timeout:8))
        XCTAssertTrue(app.buttons["Tools"].firstMatch.waitForExistence(timeout:5))
        let answer = app.textViews["chat-answer"].firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout:8))
        XCTAssertEqual(answer.value as? String,"Your draft arrived in the native workspace.")
        capture(app,"Workspace")
        answer.press(forDuration:0.85)
        capture(app,"Selected answer")
        XCTAssertTrue(app.menuItems["Copy"].firstMatch.waitForExistence(timeout:3))
        app.menuItems["Copy"].firstMatch.tap()
        app.buttons["Conversations"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Check my draft"].firstMatch.waitForExistence(timeout:5))
    }
}

extension HomeTests {
    private func launch(_ server:LocalChatServer, chinese:Bool = false) throws -> XCUIApplication {
        continueAfterFailure = false
        let ready = expectation(description:"Loopback ready")
        server.start(ready)
        wait(for:[ready],timeout:5)
        addTeardownBlock { server.listener.cancel() }
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages",chinese ? "(zh-Hant)" : "(en)","-AppleLocale",chinese ? "zh_TW" : "en_US"]
        app.launchEnvironment["VELOXITY_PRODUCTION"] = "false"
        app.launchEnvironment["VELOXITY_LOCAL_PORT"] = String(try XCTUnwrap(server.listener.port).rawValue)
        app.launchArguments += ["-welcomeCompleted","YES","-display.startPage","Home","-inferencePolicy","cloudOnly","-independentLocalMode","NO"]
        app.launch()
        return app
    }

    func testAccountAndRooms() throws {
        let app = try launch(LocalChatServer())
        func row(_ title:String) {
            let element = app.staticTexts[title].firstMatch
            XCTAssertTrue(element.waitForExistence(timeout:5),title)
            element.tap()
        }
        func room(_ title:String,_ item:String) {
            app.buttons.matching(identifier:title).allElementsBoundByIndex.last!.tap()
            XCTAssertTrue(app.staticTexts[item].firstMatch.waitForExistence(timeout:5),title)
            capture(app,title)
        }
        func cancel() {
            if app.buttons["Cancel"].firstMatch.exists { app.buttons["Cancel"].firstMatch.tap() }
            else { app.coordinate(withNormalizedOffset:CGVector(dx:0.8,dy:0.7)).tap() }
        }
        app.buttons["Conversations"].firstMatch.tap()
        let drawerSettings = app.buttons["drawer-settings"].firstMatch
        XCTAssertTrue(drawerSettings.waitForExistence(timeout:3))
        drawerSettings.tap()
        row("Subscription")
        capture(app,"Subscription")
        row("Cancel renewal")
        capture(app,"Renewal confirmation")
        cancel()
        app.buttons["Account"].tap()
        row("Preferences")
        capture(app,"Preferences")
        row("Reply style")
        capture(app,"Styles")
        app.buttons["Tutor"].tap()
        XCTAssertTrue(app.staticTexts["Tutor"].waitForExistence(timeout:4))
        for name in ["Instructions","Saved memory"] {
            row(name)
            app.textFields.firstMatch.typeText("A short note")
            app.buttons["Done"].tap()
        }
        for name in ["Use saved memory","Follow replies","Show reply costs","Format Markdown"] { row(name) }
        capture(app,"Updated preferences")
        app.buttons["Account"].tap()
        capture(app,"Account")
        row("Language")
        capture(app,"Language")
        cancel()
        row("Sign out")
        capture(app,"Sign out")
        cancel()
        app.buttons["Back"].tap()
        app.buttons["Tools"].tap()
        room("Files","Documents")
        app.buttons["Folder"].tap()
        capture(app,"Create folder")
        cancel()
        row("Documents")
        capture(app,"Subfolder")
        row("Parent folder")
        app.buttons["Search"].tap()
        app.textFields.firstMatch.typeText("missing")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["No matches"].waitForExistence(timeout:4))
        capture(app,"File search")
        app.buttons["Back"].tap()
        room("Subagents","Research")
        app.buttons["Refresh"].tap()
        app.buttons["Message"].tap()
        capture(app,"Agent message")
        cancel()
        app.buttons["Back"].tap()
        room("Plugins","Drive")
        row("Drive")
        capture(app,"Access token")
        cancel()
        app.buttons["Skills"].tap()
        row("Add skill")
        capture(app,"New skill")
        cancel()
        row("Writing")
        capture(app,"Skills")
        app.buttons["Back"].tap()
        room("Vault","Usage")
        row("Personalization")
        app.buttons["Back"].tap()
        room("Conversations","No conversations yet.")
        app.buttons["Trash"].tap()
        capture(app,"Trash")
        app.buttons["New"].tap()
        XCTAssertTrue(app.buttons["Conversation"].waitForExistence(timeout:4))
        capture(app,"New conversation")
        app.buttons["Conversation"].tap()
        capture(app,"Conversation menu")
        cancel()
        app.buttons["Back"].tap()
        app.buttons["Open workspace"].tap()
        XCTAssertTrue(app.staticTexts["Start a conversation"].waitForExistence(timeout:4))
    }

    func testSignInChoices() throws {
        let server = try LocalChatServer()
        server.signedOut = true
        let app = try launch(server)
        app.buttons["Conversations"].firstMatch.tap()
        let drawerSettings = app.buttons["drawer-settings"].firstMatch
        XCTAssertTrue(drawerSettings.waitForExistence(timeout:3))
        drawerSettings.tap()
        capture(app,"AccountSettings")
        XCTAssertTrue(app.staticTexts["Account"].firstMatch.waitForExistence(timeout:5))
        app.staticTexts["Account"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching:.any)["signin.local"].waitForExistence(timeout:4))
        capture(app,"Sign in")
        for provider in ["google","microsoft","apple","email"] {
            XCTAssertTrue(app.buttons["signin-"+provider].waitForExistence(timeout:2))
        }
        XCTAssertEqual(app.secureTextFields.count,0)
        app.buttons["dismissSignIn"].tap()
        XCTAssertTrue(app.staticTexts["Account"].firstMatch.waitForExistence(timeout:3))
    }

    func testLocalizedLayout() throws {
        let app = try launch(LocalChatServer(),chinese:true)
        XCTAssertLessThan(app.frame.width,app.frame.height)
        capture(app,"首頁")
        app.buttons["工具"].tap()
        capture(app,"工具")
        app.buttons["Files"].tap()
        XCTAssertTrue(app.buttons["上傳"].waitForExistence(timeout:5))
        capture(app,"檔案")
        app.buttons["返回"].tap()
        app.buttons["Dot"].tap()
        XCTAssertTrue(app.staticTexts["和 Dot 打聲招呼"].waitForExistence(timeout:5))
        capture(app,"助手")
        app.buttons["對話"].tap()
        app.buttons["撰寫訊息"].tap()
        let draft = app.textViews["nativeDraft"]
        draft.typeText("Testing dynamic type")
        capture(app,"輸入")
        XCUIDevice.shared.orientation = .landscapeLeft
        let rotated = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in app.frame.width > app.frame.height },object:app)
        wait(for:[rotated],timeout:5)
        defer { XCUIDevice.shared.orientation = .portrait }
        capture(app,"Landscape")
        app.buttons["工作區工具"].tap()
        capture(app,"Landscape media")
        app.buttons["關閉"].tap()
        app.buttons["思考強度"].tap()
        capture(app,"Landscape effort")
    }
}

extension HomeTests {
    func testConversationManagement() throws {
        let app = try launch(LocalChatServer())
        app.buttons["Tools"].tap()
        app.buttons["Open workspace"].tap()
        let draft = app.textViews["nativeDraft"]
        XCTAssertTrue(draft.waitForExistence(timeout:5))
        draft.tap()
        draft.typeText("A travel plan")
        app.buttons["Send message"].tap()
        let answer = app.tables.staticTexts["Your draft arrived in the native workspace."]
        XCTAssertTrue(answer.waitForExistence(timeout:5))
        answer.press(forDuration:0.8)
        capture(app,"Response actions")
        app.buttons["Bookmark"].firstMatch.tap()
        for name in ["Bookmarks","Timeline","Instructions","Memory","Project","Search"] {
            app.buttons["Conversation"].tap()
            app.buttons[name].firstMatch.tap()
            XCTAssertTrue(app.buttons["Cancel"].firstMatch.waitForExistence(timeout:4))
            capture(app,"Conversation "+name)
            if name == "Bookmarks" || name == "Timeline" {
                app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@", "2 ")).firstMatch.tap()
            } else { app.buttons["Cancel"].firstMatch.tap() }
        }
        app.buttons["History"].tap()
        let item = app.tables.staticTexts["A travel plan"]
        XCTAssertTrue(item.waitForExistence(timeout:5))
        item.press(forDuration:0.8)
        capture(app,"History actions")
        app.buttons["Pin"].firstMatch.tap()
        item.press(forDuration:0.8)
        app.buttons["Move to Trash"].firstMatch.tap()
        app.buttons["Trash"].tap()
        XCTAssertTrue(item.waitForExistence(timeout:5))
        capture(app,"Deleted")
        item.tap()
        app.buttons["room-Conversations"].tap()
        XCTAssertTrue(item.waitForExistence(timeout:5))
        item.tap()
        XCTAssertTrue(answer.waitForExistence(timeout:5))
        capture(app,"Restored")
    }
}

extension HomeTests {
    /// Hiding the column widens the page. It must not turn it into the phone layout.
    func testHidingTheSidebarOnlyRecentresThePage() throws {
        let app = try launch(LocalChatServer())
        let hide = app.buttons["Hide sidebar"].firstMatch
        try XCTSkipUnless(hide.waitForExistence(timeout:6),"Requires a sidebar column")
        let composer = app.otherElements["homeComposer"].firstMatch
        let ghost = app.buttons["temporary-chat"].firstMatch
        let before = composer.frame, corner = ghost.frame
        let tabs = app.buttons.matching(identifier:"Tools").allElementsBoundByIndex.filter(\.isHittable).count
        hide.tap()
        let show = app.buttons["Show sidebar"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout:4))
        XCTAssertTrue(hide.waitForNonExistence(timeout:4))
        capture(app,"Sidebar hidden")
        XCTAssertEqual(composer.frame.minY,before.minY,accuracy:0.5)
        XCTAssertEqual(composer.frame.height,before.height,accuracy:0.5)
        XCTAssertEqual(ghost.frame.midX,corner.midX,accuracy:0.5)
        XCTAssertEqual(ghost.frame.midY,corner.midY,accuracy:0.5)
        XCTAssertTrue(app.buttons["Work"].firstMatch.isHittable)
        XCTAssertEqual(app.buttons.matching(identifier:"Tools").allElementsBoundByIndex.filter(\.isHittable).count,tabs)
        show.tap()
        XCTAssertTrue(hide.waitForExistence(timeout:4))
        XCTAssertEqual(app.buttons.matching(identifier:"Hide sidebar").allElementsBoundByIndex.filter(\.isHittable).count,1)
        XCTAssertFalse(show.exists)
        XCTAssertEqual(composer.frame.minX,before.minX,accuracy:0.5)
        XCTAssertEqual(composer.frame.width,before.width,accuracy:0.5)
    }

    func testDrawerAndMediaRoutes() throws {
        let app = try launch(LocalChatServer())
        app.buttons["Conversations"].tap()
        app.buttons["Search conversations"].tap()
        let search = app.textFields.firstMatch
        search.typeText("nonexistent")
        capture(app,"Search")
        app.descendants(matching:.any).matching(NSPredicate(format:"label BEGINSWITH %@","New chat")).firstMatch.tap()
        let draft = app.textViews["nativeDraft"]
        XCTAssertTrue(draft.waitForExistence(timeout:4))
        app.buttons["Workspace tools"].tap()
        app.buttons["Camera"].tap()
        let camera = app.buttons["PhotoCapture"]
        if camera.waitForExistence(timeout:3) {
            capture(app,"Camera")
            app.buttons["DismissButton"].tap()
            XCTAssertTrue(camera.waitForNonExistence(timeout:4))
        } else {
            XCTAssertTrue(app.staticTexts["Camera unavailable"].waitForExistence(timeout:4))
            capture(app,"Camera unavailable")
            app.buttons["OK"].tap()
        }
        app.buttons["Workspace tools"].tap()
        app.buttons["Files"].tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout:6))
        capture(app,"File picker")
        cancel.tap()
        app.buttons["Workspace tools"].tap()
        app.buttons["Plugins"].tap()
        XCTAssertTrue(app.staticTexts["Drive"].waitForExistence(timeout:4))
        app.buttons["Back"].tap()
        app.buttons["Back"].tap()
        app.buttons["Dot"].tap()
        XCTAssertTrue(app.staticTexts["Say hello to Dot"].waitForExistence(timeout:5))
        app.buttons["Bot options"].tap()
        capture(app,"Bot options")
        app.buttons["Effort"].firstMatch.tap()
        let rail = app.descendants(matching:.any)["effortTrack"].firstMatch
        XCTAssertTrue(rail.waitForExistence(timeout:5))
        let start = rail.coordinate(withNormalizedOffset:CGVector(dx:0.1,dy:0.5))
        start.press(forDuration:0.1,thenDragTo:rail.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)))
        capture(app,"Bot effort")
        app.buttons["Done"].firstMatch.coordinate(withNormalizedOffset:CGVector(dx:0.3,dy:0.25)).tap()
        XCTAssertFalse(rail.exists)
    }
}

/// Uses the installed app's normal authentication flow and the local Console.
/// No content is sent, and no test server or model request is needed.
@MainActor final class DuoNavigationTests: XCTestCase {
    func testDuoComposerAlignment() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-welcomeCompleted","YES","-inferencePolicy","onDeviceOnly","-display.startPage","Home"]
        app.launch()
        let tools = app.toolbars.buttons["Tools"].firstMatch
        let chat = app.toolbars.buttons["Chat"].firstMatch
        let dot = app.toolbars.buttons["Dot"].firstMatch
        try XCTSkipUnless(tools.waitForExistence(timeout:6) && tools.frame.midY > chat.frame.midY,"Requires Duo")
        chat.tap()
        let home = app.otherElements["homeComposer"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout:5))
        let homeFrame = home.frame
        let target = tools.frame.maxY
        let temporary = app.buttons["temporary-chat"].firstMatch
        temporary.tap()
        let close = app.buttons["End incognito chat"].firstMatch
        let privateInput = app.otherElements["temporaryComposer"].firstMatch
        XCTAssertTrue(privateInput.waitForExistence(timeout:4))
        XCTAssertEqual(privateInput.frame.width,homeFrame.width,accuracy:0.5)
        XCTAssertEqual(privateInput.frame.minX,homeFrame.minX,accuracy:0.5)
        XCTAssertEqual(privateInput.frame.maxY,homeFrame.maxY,accuracy:0.5)
        XCTAssertEqual(close.frame.midX,tools.frame.midX,accuracy:2)
        XCTAssertEqual(privateInput.frame.maxY,target,accuracy:2)
        XCTAssertEqual(privateInput.frame.height,44,accuracy:1)
        close.tap()
        XCTAssertTrue(privateInput.waitForNonExistence(timeout:4))
        app.buttons["Write a message"].firstMatch.tap()
        let keyboard = app.keyboards.firstMatch
        try XCTSkipUnless(keyboard.waitForExistence(timeout:4),"Requires software keyboard")
        let gap = keyboard.frame.minY - home.frame.maxY
        dot.tap()
        let draft = app.textViews["nativeDraft"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout:5))
        draft.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout:4))
        let dotGap = keyboard.frame.minY - app.otherElements["dotComposer"].firstMatch.frame.maxY
        print("Duo keyboard clearance",gap,dotGap)
        XCTAssertGreaterThanOrEqual(gap,8)
        XCTAssertEqual(gap,dotGap,accuracy:1)
        chat.tap()
    }

    func testDuoDetailRail() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-welcomeCompleted","YES","-inferencePolicy","onDeviceOnly"]
        app.launch()
        let tools = app.toolbars.buttons["Tools"].firstMatch
        try XCTSkipUnless(tools.waitForExistence(timeout:5) && tools.frame.midY > app.toolbars.buttons["Chat"].firstMatch.frame.midY, "Requires Duo rail")
        func check(_ name:String) {
            let shot = XCTAttachment(screenshot:app.windows.firstMatch.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        app.toolbars.buttons["Chat"].firstMatch.tap()
        let composer = app.otherElements["homeComposer"].firstMatch
        let compose = app.buttons["sidebar-new"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout:4))
        check("DuoHome")
        if compose.exists {
            XCTAssertEqual(compose.frame.maxY, composer.frame.maxY, accuracy:3)
            XCTAssertEqual(composer.frame.height,56,accuracy:1)
            XCTAssertEqual(composer.frame.maxY, tools.frame.maxY, accuracy:2)
            let profile = try XCTUnwrap(app.buttons.matching(identifier:"Settings").allElementsBoundByIndex.min { $0.frame.midX < $1.frame.midX })
            XCTAssertEqual(profile.frame.maxY,tools.frame.maxY,accuracy:2)
        }
        tools.tap()
        check("Tools")
        let plugins = app.buttons["Plugins"].firstMatch
        XCTAssertTrue(plugins.waitForExistence(timeout:4))
        plugins.tap()
        let back = app.buttons["Back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout:4))
        check("Plugins")
        XCTAssertEqual(back.frame.midX,tools.frame.midX,accuracy:2)
        back.tap()
        let settings = try XCTUnwrap(app.buttons.matching(identifier:"Settings").allElementsBoundByIndex.max { $0.frame.midX < $1.frame.midX })
        settings.tap()
        check("Settings")
        let preferences = app.staticTexts["Preferences"].firstMatch
        XCTAssertTrue(preferences.waitForExistence(timeout:5))
        preferences.tap()
        XCTAssertTrue(back.waitForExistence(timeout:4))
        check("Preferences")
        XCTAssertEqual(back.frame.midX,tools.frame.midX,accuracy:2)
        back.tap()
        let close = app.buttons["Close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout:4))
        XCTAssertEqual(close.frame.midX,tools.frame.midX,accuracy:2)
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout:4))
        XCTAssertTrue(tools.isHittable)
    }

    func testNativeRailAndSidebar() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-AppleLocale","en_US","-inferencePolicy","onDeviceOnly"]
        app.launchEnvironment["VELOXITY_PRODUCTION"] = "false"
        app.launch()
        let welcome = app.buttons["welcome-skip"]
        if welcome.waitForExistence(timeout:2) { welcome.tap() }

        let tabs = app.toolbars.buttons
        let chat = tabs["Chat"].firstMatch
        let tools = tabs["Tools"].firstMatch
        let dot = tabs["Dot"].firstMatch
        try XCTSkipUnless(chat.waitForExistence(timeout:3) && dot.exists && tools.exists &&
                          chat.frame.midY < dot.frame.midY && dot.frame.midY < tools.frame.midY,
                          "Requires a vertical system tab bar.")
        let axis = chat.frame.midX
        func rail(_ button:XCUIElement, file:StaticString = #filePath, line:UInt = #line) {
            XCTAssertTrue(button.waitForExistence(timeout:4),file:file,line:line)
            XCTAssertTrue(button.isHittable,file:file,line:line)
            XCTAssertEqual(button.frame.midX,axis,accuracy:1,file:file,line:line)
        }
        func settings() throws -> XCUIElement {
            try XCTUnwrap(app.buttons.matching(identifier:"Settings").allElementsBoundByIndex.max {
                $0.frame.midX < $1.frame.midX
            })
        }

        chat.tap()
        let temporary = app.buttons["temporary-chat"]
        rail(temporary)
        XCTAssertFalse(app.buttons.matching(identifier:"Settings").allElementsBoundByIndex.contains {
            $0.isHittable && abs($0.frame.midX - axis) < 1
        })
        let top = temporary.frame.minY
        let composer = app.otherElements["homeComposer"].firstMatch
        let initialWidth = composer.frame.width
        if app.buttons["sidebar-new"].exists {
            let links = app.collectionViews.staticTexts
            XCTAssertTrue(links["Scheduled"].firstMatch.exists)
            for destination in ["Dot","Tools","Customize Dot"] {
                XCTAssertFalse(links[destination].firstMatch.exists, destination)
            }
        }

        app.buttons["Write a message"].firstMatch.tap()
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists && chat.frame.minY - top < 2 * 44 + 8 {
            XCTAssertTrue(temporary.isHittable)
            XCTAssertLessThan(temporary.frame.maxX,chat.frame.minX)
        } else {
            rail(temporary)
        }
        for tab in [chat,dot,tools] {
            rail(tab)
            if keyboard.exists { XCTAssertLessThanOrEqual(tab.frame.maxY,keyboard.frame.minY) }
        }
        let arrow = app.buttons["collapse-draft"]
        // On the cover, the keyboard can leave less than one hit target
        // between the status region and the first tab. Require a single
        // accessible dismissal in the header only when it cannot fit.
        if keyboard.exists && chat.frame.minY - top < 44 {
            XCTAssertFalse(arrow.exists)
            let back = app.buttons["Back"]
            XCTAssertEqual(app.buttons.matching(identifier:"Back").count,1)
            XCTAssertTrue(back.isHittable)
            XCTAssertGreaterThanOrEqual(back.frame.height,44)
            XCTAssertEqual(back.frame.midY,temporary.frame.midY,accuracy:1)
            XCTAssertLessThan(back.frame.maxX,temporary.frame.minX)
            back.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout:3))
        } else {
            rail(arrow)
            XCTAssertGreaterThan(arrow.frame.minY, temporary.frame.maxY)
            XCTAssertLessThan(arrow.frame.maxY,chat.frame.minY)
            arrow.tap()
            XCTAssertTrue(arrow.waitForNonExistence(timeout:3))
        }
        XCTAssertEqual(composer.frame.width,initialWidth,accuracy:1)

        tools.tap()
        // An open sidebar already has Settings. The rail offers it otherwise.
        if !app.buttons["sidebar-new"].exists {
            let options = try settings()
            rail(options)
            XCTAssertEqual(options.frame.minY,top,accuracy:1)
        }
        XCTAssertFalse(app.buttons["Customize Dot"].firstMatch.exists)
        let prompts = app.buttons["Prompts"].firstMatch
        XCTAssertTrue(prompts.waitForExistence(timeout:4))
        prompts.tap()
        XCTAssertTrue(app.buttons["prompt-new"].firstMatch.waitForExistence(timeout:4))
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["prompt-new"].firstMatch.waitForNonExistence(timeout:4))
        app.buttons["Files"].firstMatch.tap()
        rail(app.buttons["files.sort"].firstMatch)
        let files = app.buttons["Back"].firstMatch
        rail(files)
        files.tap()
        try settings().tap()
        let close = app.buttons["Close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout:4))
        XCTAssertLessThan(close.frame.maxX,axis)
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout:4))
        chat.tap()
        rail(temporary)

        dot.tap()
        let dismiss = app.buttons["dismissSignIn"].firstMatch
        if dismiss.waitForExistence(timeout:3) {
            dismiss.tap()
        } else {
            let studio = app.buttons["Dot Studio"].firstMatch
            let voice = app.buttons["Voice conversation"].firstMatch
            rail(voice)
            XCTAssertFalse(studio.exists)
            XCTAssertEqual(voice.frame.minY,top,accuracy:1)
            chat.tap()
        }
        rail(temporary)
        XCTAssertEqual(composer.frame.width,initialWidth,accuracy:1)
    }
}

@MainActor final class EntryTests: XCTestCase {
    func testWelcomeStepsAndFirstLaunchOnly() {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-AppleLocale","en_SG","-welcomeCompleted","NO"]
        app.launch()
        let onward = app.buttons["welcome-continue"]
        XCTAssertTrue(onward.waitForExistence(timeout:8))
        XCTAssertTrue(app.buttons["welcome-skip"].isHittable)
        for page in 0..<4 {
            Thread.sleep(forTimeInterval:1.2)
            let shot = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
            shot.name = "Welcome \(page + 1)"
            shot.lifetime = .keepAlways
            add(shot)
            XCTAssertTrue(onward.isHittable)
            onward.tap()
        }
        XCTAssertTrue(onward.waitForNonExistence(timeout:4))
        app.terminate()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-AppleLocale","en_SG"]
        app.launch()
        XCTAssertFalse(onward.waitForExistence(timeout:2))
        XCTAssertFalse(app.staticTexts["region-unavailable"].exists)
    }

    func testRegionalRestrictionRechecksAfterSettingsChange() {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(zh-Hant)","-AppleLocale","zh_CN","-welcomeCompleted","YES"]
        app.launch()
        let notice = app.staticTexts["region-unavailable"]
        XCTAssertTrue(notice.waitForExistence(timeout:6))
        app.buttons["重新檢查"].tap()
        XCTAssertTrue(notice.exists)
        app.terminate()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-AppleLocale","en_SG","-welcomeCompleted","YES"]
        app.launch()
        XCTAssertTrue(notice.waitForNonExistence(timeout:6))
        XCTAssertTrue(app.descendants(matching:.any)["Tools"].firstMatch.waitForExistence(timeout:6))
    }
}

/// Requires a signed-in Console account. No reminder or project is created.
@MainActor
final class ToolShellTests: XCTestCase {
    func testDotAndToolHeaderPositions() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-welcomeCompleted","YES"]
        app.launch()
        try XCTSkipIf(app.buttons["sidebar-new"].firstMatch.exists, "Compact phone navigation only")
        app.buttons["Dot"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Voice conversation"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Dot Studio"].firstMatch.exists)
        app.buttons["Tools"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Dot Studio"].firstMatch.waitForExistence(timeout:5))
        let origin = app.buttons["Conversations"].firstMatch.frame
        for page in ["Subagents","Files","Scheduled","Health"] {
            app.buttons[page].firstMatch.tap()
            let close = app.buttons[page == "Health" ? "health.close" : "Back"].firstMatch
            XCTAssertTrue(close.waitForExistence(timeout:5))
            XCTAssertEqual(close.frame, origin, page)
            close.tap()
        }
    }

    func testSharedSearchAndPersistentTabs() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-welcomeCompleted","YES","-inferencePolicy","onDeviceOnly","-display.startPage","Home"]
        app.launch()
        try XCTSkipIf(app.buttons["sidebar-new"].firstMatch.exists, "Compact phone navigation only")
        let tools = app.buttons["Tools"].firstMatch
        XCTAssertTrue(tools.waitForExistence(timeout:8))
        tools.tap()
        let search = app.descendants(matching:.any)["toolSearch"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout:4))
        let artwork = XCTAttachment(screenshot:app.screenshot())
        artwork.name = "Conversations tool"
        artwork.lifetime = .keepAlways
        add(artwork)
        let reference = search.frame
        let tab = tools.frame
        for (title,hint) in [("Scheduled","Search tasks"),("Projects","Search projects")] {
            let item = app.buttons[title].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout:4))
            item.tap()
            let back = app.buttons["Back"].firstMatch
            XCTAssertTrue(back.waitForExistence(timeout:8))
            XCTAssertTrue(search.exists)
            XCTAssertEqual(search.placeholderValue,hint)
            XCTAssertEqual(search.frame,reference)
            XCTAssertEqual(tools.frame,tab)
            XCTAssertTrue(tools.isHittable)
            if title == "Projects" { tools.tap() } else { back.tap() }
            XCTAssertTrue(item.waitForExistence(timeout:4))
            XCTAssertEqual(search.placeholderValue,"Search tools")
            XCTAssertEqual(search.frame,reference)
        }
        app.buttons["Scheduled"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Back"].firstMatch.waitForExistence(timeout:8))
        app.buttons["Chat"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Write a message"].firstMatch.waitForExistence(timeout:4))
    }
}

@MainActor final class DrawerMediaCheck: XCTestCase {
    func testDrawerAndRecents() {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-AppleLocale","en_US","-welcomeCompleted","YES"]
        app.launch()
        func capture(_ name:String) {
            Thread.sleep(forTimeInterval:0.85)
            let a = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
            a.name = name
            a.lifetime = .keepAlways
            add(a)
        }
        let first = app.buttons["Conversations"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout:8))
        first.tap()
        capture("Drawer")
        XCTAssertFalse(app.staticTexts["No conversations yet."].exists)
        app.buttons["drawer-Chat"].firstMatch.tap()
        app.buttons["Workspace tools"].firstMatch.tap()
        app.buttons["Photos"].firstMatch.tap()
        capture("Recent")
        if app.buttons["All Photos"].firstMatch.exists {
            app.buttons["All Photos"].firstMatch.tap()
            XCTAssertTrue(app.buttons["Recents"].firstMatch.waitForExistence(timeout:3))
            app.buttons["Recents"].firstMatch.tap()
            XCTAssertTrue(app.buttons["All Photos"].firstMatch.waitForExistence(timeout:3))
        }
    }
}

@MainActor final class HealthFeedbackNavigationTests: XCTestCase {
    func testHealthFirstVisit() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-debug-health","-journal-in-memory","-welcomeCompleted","YES","-AppleLanguages","(en)"]
        if UIDevice.current.userInterfaceIdiom == .pad { app.launchArguments.append("-debug-light") }
        app.launch()
        // Simulator can restore the ordinary home scene during installation,
        // before launching with this test's deep-link arguments.
        if app.buttons["temporary-chat"].firstMatch.waitForExistence(timeout:1) {
            app.terminate()
            app.launch()
        }
        func capture(_ name:String) {
            let attachment = XCTAttachment(screenshot:app.windows.firstMatch.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        let open = app.buttons["Open journal"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout:8))
        capture("Intro")
        open.tap()
        let write = app.buttons["health.log.write"].firstMatch
        XCTAssertTrue(write.waitForExistence(timeout:5))
        let close = app.buttons["health.close"].firstMatch
        let settings = app.buttons["health.settings"].firstMatch
        XCTAssertTrue(close.isHittable && settings.isHittable)
        XCTAssertFalse(close.frame.intersects(settings.frame))
        let window = app.windows.firstMatch.frame
        let settingsFrame = settings.frame
        capture("Today")
        for action in ["camera", "photos", "write"] {
            let button = app.buttons["health.log." + action].firstMatch
            XCTAssertTrue(button.isHittable && window.contains(button.frame))
        }
        XCTAssertTrue(app.buttons["health.energy"].firstMatch.isHittable)
        let compose = app.buttons["sidebar-new"].firstMatch
        for name in ["today", "water", "meals", "places"] {
            let button = app.buttons["health.tab." + name].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 4) && button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            XCTAssertTrue(window.contains(button.frame))
            if compose.exists && compose.isHittable && compose.frame.midY > window.midY {
                XCTAssertEqual(button.frame.midY, compose.frame.midY, accuracy: 2)
            }
        }
        func selectTab(_ name: String) {
            let custom = app.buttons["health.tab." + name.lowercased()].firstMatch
            custom.tap()
            XCTAssertTrue(custom.isSelected)
        }
        selectTab("Water")
        let pour = app.buttons["health.water.pour"].firstMatch
        XCTAssertTrue(pour.waitForExistence(timeout: 5))
        let preset = app.buttons["health.water.size.350"].firstMatch
        XCTAssertTrue(preset.waitForExistence(timeout: 5))
        preset.tap()
        XCTAssertTrue(preset.isSelected)
        XCTAssertTrue(pour.label.contains("350"))
        capture("Water preview")
        selectTab("Meals")
        let breakfast = app.buttons["health.meals.breakfast"].firstMatch
        XCTAssertTrue(breakfast.waitForExistence(timeout: 5))
        capture("Meals")
        selectTab("Places")
        let locate = app.buttons["health.places.locate"].firstMatch
        XCTAssertTrue(locate.waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["Search this area"].firstMatch.exists)
        capture("Places")
        XCTAssertTrue(locate.isHittable)
        XCTAssertFalse(close.frame.intersects(locate.frame))
        XCTAssertEqual(locate.frame.midX, settingsFrame.midX, accuracy: 3)
        XCTAssertEqual(locate.frame.midY, settingsFrame.midY, accuracy: 3)
        if close.frame.midX > window.maxX - 110 {
            XCTAssertEqual(locate.frame.midX, close.frame.midX, accuracy: 3)
            XCTAssertGreaterThan(locate.frame.minY, close.frame.maxY)
        }
        selectTab("Today")
        write.tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout:6))
        capture("Write")
        cancel.tap()
        app.buttons["health.energy"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout:5))
        capture("Trends")
    }

    func testHealthNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-welcomeCompleted","YES"]
        app.launch()
        try XCTSkipIf(app.buttons["sidebar-new"].firstMatch.exists, "Compact phone navigation only")
        app.buttons["Tools"].firstMatch.tap()
        let health = app.buttons["Health"].firstMatch
        XCTAssertTrue(health.waitForExistence(timeout:5))
        health.tap()
        XCTAssertTrue(app.buttons["health.close"].firstMatch.waitForExistence(timeout:5))
        func capture(_ name:String) {
            Thread.sleep(forTimeInterval:0.8)
            let a = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
            a.name = name
            a.lifetime = .keepAlways
            add(a)
        }
        capture("Health")
        let settings = app.buttons["health.settings"].firstMatch
        let open = app.buttons["Open journal"].firstMatch
        if open.exists { open.tap() }
        XCTAssertTrue(settings.waitForExistence(timeout:5))
        for page in ["Water","Meals","Places","Meals","Today"] {
            app.buttons["health.tab." + page.lowercased()].firstMatch.tap()
            capture(page)
        }
        settings.tap()
        app.buttons["Edit"].firstMatch.tap()
        capture("HealthDetails")
        app.buttons["health.details.close"].firstMatch.tap()
        app.buttons["health.settings.close"].firstMatch.tap()
    }
}

@MainActor final class IntelligenceNavigationTests:XCTestCase {
    func capture(_ name:String) {
        Thread.sleep(forTimeInterval:0.55)
        let shot = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
    func settings()->XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-AppleLocale","en_US","-welcomeCompleted","YES"]
        app.launch()
        app.buttons["Conversations"].firstMatch.tap()
        app.buttons["drawer-settings"].firstMatch.tap()
        _ = app.descendants(matching:.any)["General"].firstMatch.waitForExistence(timeout:9)
        capture("Settings")
        return app
    }
    func testSettingsEntry() { _ = settings() }
    func testSelection() throws {
        let app = settings()
        let item = app.descendants(matching:.any)["intelligence-policy"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout:4))
        item.tap()
        let choices = ["automatic","onDeviceOnly","cloudOnly"].map { app.descendants(matching:.any)["intelligence-"+$0].firstMatch }
        XCTAssertTrue(choices[0].waitForExistence(timeout:5))
        let previous = try XCTUnwrap(choices.first { $0.isSelected })
        defer { previous.tap() }
        for (i,choice) in choices.enumerated() {
            choice.tap()
            capture("Policy-\(i)")
            XCTAssertTrue(choice.isSelected)
            XCTAssertEqual(choices.filter(\.isSelected).count,1)
        }
    }
    func testDeviceDot() {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-AppleLocale","en_US","-welcomeCompleted","YES","-inferencePolicy","onDeviceOnly"]
        app.launch()
        app.buttons["Dot"].firstMatch.tap()
        XCTAssertTrue(app.textViews["nativeDraft"].firstMatch.waitForExistence(timeout:5))
        XCTAssertFalse(app.staticTexts["On-device conversation"].exists)
        capture("LocalDot")
        XCTAssertFalse(app.buttons["Sign in"].exists)
    }
}

extension IntelligenceNavigationTests {
    func testLocalTemporaryChat() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-AppleLocale","en_US","-welcomeCompleted","YES","-inferencePolicy","onDeviceOnly"]
        app.launch()
        app.buttons["temporary-chat"].firstMatch.tap()
        capture("PrivateIntro")
        app.buttons["Write a message"].firstMatch.tap()
        let draft=app.textViews["temporaryDraft"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout:14))
        draft.tap()
        draft.typeText("What is the capital of France?")
        app.buttons["Send message"].firstMatch.tap()
        #if targetEnvironment(simulator)
        let reply=app.staticTexts["Apple Intelligence is unavailable in Simulator."].firstMatch
        #else
        let reply=app.staticTexts.matching(NSPredicate(format:"label CONTAINS[c] %@", "Paris")).firstMatch
        #endif
        let answered=reply.waitForExistence(timeout:15)
        XCTAssertTrue(app.staticTexts["What is the capital of France?"].firstMatch.exists)
        capture("Temporary")
        XCTAssertTrue(answered)
    }
}

extension IntelligenceNavigationTests {
    func testDeviceSettingsAndStudy() {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-AppleLocale","en_US","-welcomeCompleted","YES","-inferencePolicy","onDeviceOnly"]
        app.launch()
        app.buttons["Conversations"].firstMatch.tap()
        app.buttons["drawer-settings"].firstMatch.tap()
        let item=app.descendants(matching:.any)["intelligence-policy"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout:5))
        capture("OfflineSettings")
        XCTAssertFalse(app.buttons["Sign in"].exists)
        item.tap()
        XCTAssertTrue(app.descendants(matching:.any)["intelligence-onDeviceOnly"].firstMatch.waitForExistence(timeout:4))
        capture("OfflinePolicy")
        app.terminate()
        app.launch()
        app.buttons["Write a message"].firstMatch.tap()
        let field=app.textViews["nativeDraft"].firstMatch
        field.tap()
        field.typeText("@study")
        let study=app.descendants(matching:.any)["command-plugin-study"].firstMatch
        XCTAssertTrue(study.waitForExistence(timeout:4))
        study.tap()
        XCTAssertTrue(app.staticTexts["On-device practice"].firstMatch.waitForExistence(timeout:5))
        capture("DeviceStudy")
    }
}

@MainActor final class InlineConversationTests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-AppleLocale","en_US","-welcomeCompleted","YES","-inferencePolicy","onDeviceOnly","-display.startPage","Home"]
        app.launch()
        return app
    }
    private func capture(_ name:String) {
        Thread.sleep(forTimeInterval:0.45)
        let shot = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
    func testMessageRemovalKeepsFollowingTurn() {
        let app = launch()
        app.buttons["Dot"].firstMatch.tap()
        let draft = app.textViews["nativeDraft"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout:8))
        let prefix = String(UUID().uuidString.prefix(4))
        let messages = ["Garden ", "River ", "Return "].map { $0+prefix }
        for prompt in messages {
            draft.tap()
            draft.typeText(prompt)
            let send = app.buttons["Send message"].firstMatch
            XCTAssertTrue(send.waitForExistence(timeout:5))
            send.tap()
            XCTAssertTrue(app.staticTexts[prompt].firstMatch.waitForExistence(timeout:5))
            XCTAssertTrue(app.buttons["Stop reply"].firstMatch.waitForNonExistence(timeout:15))
        }
        let target = app.staticTexts[messages[1]].firstMatch
        capture("Before removal")
        target.press(forDuration:0.7)
        let remove = app.buttons["Delete"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout:3))
        remove.tap()
        let confirm = app.alerts.buttons["Delete"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout:3))
        confirm.tap()
        XCTAssertTrue(target.waitForNonExistence(timeout:4))
        capture("After removal")
        XCTAssertTrue(app.staticTexts[messages[2]].firstMatch.exists)
        XCTAssertTrue(app.staticTexts[messages[0]].firstMatch.exists)
    }
    func testSendTransition() {
        let app = launch()
        app.buttons["Dot"].firstMatch.tap()
        let draft = app.textViews["nativeDraft"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout:12))
        draft.tap()
        let token = String(UUID().uuidString.prefix(4))
        for message in ["One " + token, "Morning " + token + "\nAcross the bridge", "Home " + token] {
            draft.typeText(message)
            app.buttons["Send message"].firstMatch.tap()
            let parts = message.components(separatedBy:"\n")
            let label = app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@ AND label ENDSWITH %@",parts.first!,parts.last!)).firstMatch
            XCTAssertTrue(label.waitForExistence(timeout:3))
            XCTAssertLessThan(label.frame.maxY,draft.frame.minY)
        }
        capture("Landed")
    }

    func testMultilineDock() {
        let app = launch()
        app.buttons["Dot"].firstMatch.tap()
        let draft = app.textViews["nativeDraft"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout:14))
        draft.tap()
        draft.typeText("Morning walk")
        capture("Single")
        let singleHeight = draft.frame.height
        draft.typeText("\nAcross the bridge")
        capture("Multiple")
        XCTAssertGreaterThan(draft.frame.height,singleHeight + 10)
        let send = app.buttons["Send message"].firstMatch
        XCTAssertTrue(send.isHittable)
        XCTAssertEqual(send.frame.maxY,draft.frame.maxY,accuracy:2)
        draft.typeText(String(repeating:XCUIKeyboardKey.delete.rawValue,count:18))
        capture("Collapsed")
        XCTAssertEqual(draft.frame.height,singleHeight,accuracy:1)
        draft.typeText(String(repeating:"\nWord",count:8))
        capture("Long draft")
        XCTAssertTrue(send.isHittable)
    }
    func testDrawerEdges() {
        let app = launch()
        app.buttons["Conversations"].firstMatch.tap()
        capture("History top")
        app.swipeUp()
        capture("History scroll")
        let search = app.buttons["Search conversations"].firstMatch
        XCTAssertTrue(search.isHittable)
        search.tap()
        XCTAssertTrue(app.textFields["Search conversations"].firstMatch.waitForExistence(timeout:4))
        capture("History search")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(app.textFields["Search conversations"].firstMatch.waitForNonExistence(timeout:4))
        app.buttons["Conversations"].firstMatch.tap()
        XCTAssertTrue(app.buttons["drawer-new"].firstMatch.isHittable)
        capture("History closed search")
        app.swipeUp(velocity:.fast)
        app.swipeUp(velocity:.fast)
        capture("History end")
    }
    func testSettingsPanAndAppearance() {
        let app = launch()
        app.buttons["Conversations"].firstMatch.tap()
        app.buttons["drawer-settings"].firstMatch.tap()
        let general = app.descendants(matching:.any)["Appearance"].firstMatch
        XCTAssertTrue(general.waitForExistence(timeout:6))
        general.tap()
        let appearance = app.buttons["tile-System"].firstMatch
        guard appearance.waitForExistence(timeout:6) else { return XCTFail("No themes") }
        appearance.tap()
        capture("Appearance")
        func drag(_ distance:CGFloat) {
            let edge = app.coordinate(withNormalizedOffset:.init(dx:0.015,dy:0.52))
            let target = app.coordinate(withNormalizedOffset:.init(dx:distance,dy:0.52))
            edge.press(forDuration:0.09,thenDragTo:target,withVelocity:.slow,thenHoldForDuration:0.28)
        }
        drag(0.22)
        capture("Cancelled back")
        XCTAssertTrue(appearance.isHittable)
        drag(0.72)
        capture("Completed back")
        XCTAssertTrue(general.waitForExistence(timeout:4))
    }
    func testAzureAccent() {
        let app = launch()
        app.buttons["Conversations"].firstMatch.tap()
        app.buttons["drawer-settings"].firstMatch.tap()
        let page = app.descendants(matching:.any)["Appearance"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout:6))
        page.tap()
        let azure = app.buttons["Azure"].firstMatch
        guard azure.waitForExistence(timeout:3) else { return XCTFail("Missing Azure") }
        azure.tap()
        capture("Appearance Azure")
        XCTAssertTrue(app.buttons["White"].firstMatch.waitForExistence(timeout:3))
        app.buttons["White"].firstMatch.tap()
    }
    func testMissingOfflineWeightsBlockEntry() {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-welcomeCompleted","YES","-independentLocalMode","YES","-local.selected","missing-weights"]
        app.launch()
        let retry = app.buttons["Retry"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout:6))
        capture("Offline recovery")
        retry.tap()
        XCTAssertTrue(retry.waitForExistence(timeout:5))
        app.buttons["Local Model Hub"].firstMatch.tap()
        XCTAssertTrue(app.textFields["models.search"].firstMatch.waitForExistence(timeout:5))
    }

    func testLatestOfflineControls() throws {
        guard ProcessInfo.processInfo.environment["VX_LIVE_DOWNLOAD"] == "1" else { throw XCTSkip("Use an activated offline QA model") }
        let app = launch()
        app.buttons["Dot"].firstMatch.tap()
        let draft = app.textViews["nativeDraft"].firstMatch
        for prompt in ["Name the capital of France.","Name the capital of Japan."] {
            if !app.keyboards.firstMatch.exists { draft.tap() }
            draft.typeText(prompt)
            let send = app.buttons["Send message"].firstMatch
            XCTAssertTrue(send.waitForExistence(timeout:5))
            send.tap()
            XCTAssertTrue(app.buttons["Stop reply"].firstMatch.waitForNonExistence(timeout:30))
            XCTAssertTrue(app.buttons["replyCopy"].firstMatch.waitForExistence(timeout:20))
            capture("Reply controls "+String(prompt.suffix(6)))
            for id in ["replyCopy","replySpeak","replyShare","replyMore"] {
                XCTAssertEqual(app.buttons.matching(identifier:id).count,1)
            }
        }
    }

    func testDirectVoiceEntry() throws {
        guard ProcessInfo.processInfo.environment["VX_LIVE_DOWNLOAD"] == "1" else { throw XCTSkip("Use an activated offline QA model") }
        let app = launch()
        app.buttons["Dot"].firstMatch.tap()
        app.buttons["Voice conversation"].firstMatch.tap()
        XCTAssertTrue(app.buttons["voice.languages"].firstMatch.waitForExistence(timeout:6))
        XCTAssertFalse(app.alerts["Start hands-free voice?"].exists)
        capture("Direct hands free")
    }

    func testDotTransitions() {
        let app = launch()
        for _ in 0..<2 {
            app.buttons["Dot"].firstMatch.tap()
            XCTAssertTrue(app.buttons["dot-profile"].firstMatch.waitForExistence(timeout:6))
            capture("Dot present")
            app.buttons["Tools"].firstMatch.tap()
            XCTAssertTrue(app.buttons["dot-profile"].firstMatch.waitForNonExistence(timeout:4))
            capture("Dot gone")
        }
    }
    func testTimelineReveal() {
        let app = launch()
        app.buttons["Dot"].firstMatch.tap()
        let draft = app.textViews["nativeDraft"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout:10))
        let query = "Morning " + UUID().uuidString.prefix(4)
        draft.tap()
        draft.typeText(query)
        app.buttons["Send message"].firstMatch.tap()
        let row = app.staticTexts[query].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout:4))
        capture("Timeline")
        let start = row.coordinate(withNormalizedOffset:CGVector(dx:0.45,dy:0.5))
        let origin = row.frame
        start.press(forDuration:0.07,thenDragTo:start.withOffset(CGVector(dx:-144,dy:0)),withVelocity:.slow,thenHoldForDuration:1.8)
        capture("Returned")
        XCTAssertEqual(origin.minX,row.frame.minX,accuracy:1)
        XCTAssertFalse(app.buttons["reply.cancel"].exists)
        row.press(forDuration:0.75)
        capture("Backdrop")
    }
    func testAnimatedReactions() {
        let app = launch()
        app.buttons["Dot"].firstMatch.tap()
        let draft = app.textViews["nativeDraft"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout:14))
        draft.tap()
        let query = "Kyoto walk " + UUID().uuidString.prefix(5)
        draft.typeText(query)
        // A reply from the last launch may still be finishing.
        XCTAssertTrue(app.buttons["Send message"].firstMatch.waitForExistence(timeout:40))
        app.buttons["Send message"].firstMatch.tap()
        let latest = app.staticTexts[String(query)].firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout:4))
        latest.press(forDuration:0.65)
        let laugh = app.buttons["react-3"].firstMatch
        XCTAssertTrue(laugh.waitForExistence(timeout:3))
        capture("Reactions")
        laugh.press(forDuration:1.35)
        XCTAssertTrue(app.buttons["message-reaction-😂"].firstMatch.waitForExistence(timeout:3))
        capture("Reacted")
        let badge = app.cells.containing(.staticText,identifier:String(query)).firstMatch.buttons["message-reaction-😂"].firstMatch
        XCTAssertTrue(badge.waitForExistence(timeout:3))
        settle(badge)
        // A long reply can carry the message up behind the header.
        for _ in 0..<3 where !badge.isHittable { app.swipeDown(velocity:.slow) }
        badge.tap()
        XCTAssertTrue(badge.waitForNonExistence(timeout:3))
        capture("Removed")
    }
    /// Waits until an arriving reply has stopped moving the message.
    private func settle(_ element:XCUIElement) {
        var last = CGRect.null, still = 0
        for _ in 0..<40 where still < 5 {
            Thread.sleep(forTimeInterval:0.4)
            let now = element.exists ? element.frame : .null
            still = !now.isNull && now == last ? still+1 : 0
            last = now
        }
    }

    func testLongPressKeepsTheMessageAndScrubsItsMenu() {
        continueAfterFailure = false
        let app = launch()
        app.buttons["Dot"].firstMatch.tap()
        let draft = app.textViews["nativeDraft"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout:14))
        draft.tap()
        let mark = String(UUID().uuidString.prefix(5))
        let text = mark + " I walked all the way along the river this evening and the lanterns were already lit, so I stayed until the last boat left and then took the slow train home."
        draft.typeText(text)
        XCTAssertTrue(app.buttons["Send message"].firstMatch.waitForExistence(timeout:40))
        app.buttons["Send message"].firstMatch.tap()
        let message = app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@",mark)).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout:4))
        settle(message)
        capture("Sent")
        let original = message.frame
        // The reaction bar is there while Dot is still writing.
        message.press(forDuration:0.65)
        let lifted = app.textViews["lifted-message"].firstMatch
        XCTAssertTrue(lifted.waitForExistence(timeout:3))
        XCTAssertEqual(lifted.value as? String,text)
        XCTAssertTrue(app.buttons["react-0"].firstMatch.exists)
        capture("Lifted")
        XCTAssertEqual(lifted.frame.width,original.width,accuracy:4)
        XCTAssertEqual(lifted.frame.height,original.height,accuracy:4)
        // Part of the text can be selected while the menu is open.
        lifted.coordinate(withNormalizedOffset:CGVector(dx:0.3,dy:0.2)).doubleTap()
        capture("Selected")
        XCTAssertTrue(lifted.exists)
        // Dragging out of the menu releases nothing.
        let copy = app.buttons["Copy"].firstMatch, quote = app.buttons["Quote"].firstMatch
        XCTAssertTrue(copy.exists && quote.exists)
        let start = quote.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
        start.press(forDuration:0.25,thenDragTo:app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.985)),withVelocity:260,thenHoldForDuration:0.2)
        XCTAssertTrue(lifted.exists)
        // Sliding to another row runs the row under the finger.
        start.press(forDuration:0.25,thenDragTo:copy.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)),withVelocity:160,thenHoldForDuration:0.5)
        XCTAssertTrue(lifted.waitForNonExistence(timeout:3))
        capture("Closed")
    }

    func testAttachmentMenuMorphsIntoPhotosAndCamera() {
        continueAfterFailure = false
        let app = launch()
        app.buttons["Write a message"].firstMatch.tap()
        let tools = app.buttons["Workspace tools"].firstMatch
        XCTAssertTrue(tools.waitForExistence(timeout:8))
        tools.tap()
        let photos = app.buttons["Photos"].firstMatch, camera = app.buttons["Camera"].firstMatch
        XCTAssertTrue(photos.waitForExistence(timeout:4))
        capture("Menu")
        let row = photos.frame
        photos.tap()
        let back = app.buttons["mediaBack"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout:4))
        XCTAssertTrue(app.buttons["allPhotos"].firstMatch.exists)
        // The system picker runs in its own process and asks for nothing.
        XCTAssertFalse(XCUIApplication(bundleIdentifier:"com.apple.springboard").alerts.firstMatch.exists)
        let photo = app.images.matching(NSPredicate(format:"label BEGINSWITH 'Photo'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout:15))
        photo.tap()
        XCTAssertTrue(app.buttons["addMedia"].firstMatch.waitForExistence(timeout:5))
        capture("Photos")
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout:4))
        XCTAssertTrue(photos.waitForExistence(timeout:4))
        Thread.sleep(forTimeInterval:0.6)
        XCTAssertTrue(photos.isHittable)
        // The menu follows the composer down once the keyboard has gone.
        XCTAssertEqual(photos.frame.minX,row.minX,accuracy:2)
        XCTAssertGreaterThanOrEqual(photos.frame.minY,row.minY-2)
        capture("Returned")
        camera.tap()
        XCTAssertTrue(app.buttons["PhotoCapture"].firstMatch.waitForExistence(timeout:4))
        capture("Camera")
        app.buttons["mediaBack"].firstMatch.tap()
        XCTAssertTrue(photos.waitForExistence(timeout:4))
        photos.tap()
        XCTAssertTrue(photo.waitForExistence(timeout:15))
        photo.tap()
        app.buttons["addMedia"].firstMatch.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout:8))
        XCTAssertFalse(photos.exists)
        capture("Attached")
    }

    func testVoicePersonality() {
        let app = launch()
        app.buttons["Dot"].firstMatch.tap()
        app.buttons["dot-profile"].firstMatch.tap()
        app.buttons["dot.activity.edit"].firstMatch.tap()
        app.buttons["Personality"].firstMatch.tap()
        XCTAssertTrue(app.buttons["dot.style"].firstMatch.waitForExistence(timeout:5))
        capture("Voice style")
        app.swipeUp()
        capture("Voice controls")
        app.buttons["dot.voice"].firstMatch.tap()
        app.buttons["Cedar"].firstMatch.tap()
        let preview = app.buttons["dot.audition"].firstMatch
        XCTAssertTrue(preview.wait(for:\.label,toEqual:"Stop preview",timeout:4))
        capture("Voice listening")
        XCTAssertTrue(preview.wait(for:\.label,toEqual:"Preview voice",timeout:12))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        app.sliders["dot.detail"].firstMatch.adjust(toNormalizedSliderPosition:0.95)
        XCTAssertTrue(preview.wait(for:\.label,toEqual:"Stop preview",timeout:4))
        preview.tap()
        XCTAssertTrue(preview.wait(for:\.label,toEqual:"Preview voice",timeout:3))
    }

    func testProfileMotion() {
        let app = launch()
        app.buttons["Dot"].firstMatch.tap()
        let profile = app.buttons["dot-profile"].firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout:6))
        profile.tap()
        let menu = app.buttons["dot.activity.menu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout:4))
        menu.tap()
        let start = app.coordinate(withNormalizedOffset:CGVector(dx:0.45,dy:0.72))
        start.tap()
        capture("Menu returned")
        let end = start.withOffset(CGVector(dx:0,dy:-120))
        start.press(forDuration:0.1,thenDragTo:end,withVelocity:55,thenHoldForDuration:0.4)
        // Short lists spring back on release. A downward swipe dismisses the zoom presentation.
        capture("Profile returned")
        XCTAssertTrue(menu.isHittable)
    }

    func testDotKeyboardAndActivity() {
        let app = launch()
        app.buttons["Dot"].firstMatch.tap()
        XCTAssertTrue(app.textViews["nativeDraft"].firstMatch.waitForExistence(timeout:5))
        XCTAssertFalse(app.staticTexts["On-device conversation"].exists)
        let draft = app.textViews["nativeDraft"].firstMatch
        draft.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout:2) { draft.tap() }
        capture("Keyboard")
        if app.keyboards.firstMatch.exists, app.keyboards.firstMatch.frame.minY < app.frame.maxY {
            let keyboard = app.keyboards.firstMatch.frame
            let composer = app.otherElements["dotComposer"].firstMatch.frame
            print("Dot keyboard frame",keyboard,"composer frame",composer)
            XCTAssertGreaterThanOrEqual(keyboard.minY-composer.maxY,12)
        }
        app.textViews["nativeDraft"].firstMatch.typeText("Plan a three-day walking trip in Kyoto.")
        app.buttons["Send message"].firstMatch.tap()
        _ = app.staticTexts["Reply interrupted"].firstMatch.waitForExistence(timeout:3)
        capture("DotMessage")
        app.buttons["dot-profile"].firstMatch.tap()
        capture("Activity")
        XCTAssertTrue(app.buttons["dot.activity.edit"].firstMatch.exists)
        app.buttons["dot.activity.filter"].firstMatch.tap()
        capture("Filter")
        app.descendants(matching:.any)["Bookmarks"].firstMatch.tap()
        capture("Filtered")
        app.buttons["dot.activity.close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["dot-profile"].firstMatch.waitForExistence(timeout:3))
        app.buttons["dot-profile"].firstMatch.tap()
        app.buttons["dot.activity.edit"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Personality"].firstMatch.waitForExistence(timeout:4))
        capture("Edit")
    }
    func testSendInHome() {
        let app = launch()
        app.buttons["Write a message"].firstMatch.tap()
        let field = app.textViews["nativeDraft"].firstMatch
        field.tap()
        let effort = app.buttons["Effort"].firstMatch
        if !effort.waitForExistence(timeout:3) { field.tap() }
        XCTAssertTrue(effort.waitForExistence(timeout:4))
        effort.tap()
        capture("Effort")
        app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.18)).tap()
        field.typeText("Compare alpine lakes and coastal lagoons.")
        app.buttons["Send message"].firstMatch.tap()
        _ = app.buttons["Conversation"].firstMatch.waitForExistence(timeout:5)
        capture("Sent")
        app.buttons["Conversation"].firstMatch.tap()
        capture("Menu")
        let newChat = app.descendants(matching:.any)["New chat"].firstMatch
        XCTAssertTrue(newChat.waitForExistence(timeout:3))
        newChat.tap()
        XCTAssertTrue(app.otherElements["homeComposer"].firstMatch.waitForExistence(timeout:4))
        app.buttons["Back"].firstMatch.tap()
        app.buttons["Conversations"].firstMatch.tap()
        let saved = app.buttons["Compare alpine lakes and coastal lagoons."].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout:5))
        capture("Drawer")
        saved.tap()
        XCTAssertTrue(app.buttons["Conversation"].firstMatch.waitForExistence(timeout:5))
        XCTAssertTrue(app.staticTexts["Compare alpine lakes and coastal lagoons."].firstMatch.waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["Tools"].firstMatch.isHittable)
        capture("Reload")
        app.buttons["Tools"].firstMatch.tap()
        app.buttons.matching(identifier:"Conversations").allElementsBoundByIndex.last?.tap()
        capture("History")
        app.tables.staticTexts["Compare alpine lakes and coastal lagoons."].firstMatch.tap()
        XCTAssertTrue(app.buttons["Tools"].firstMatch.waitForExistence(timeout:4))
        capture("Back")
        app.buttons["Conversation"].firstMatch.tap()
        app.buttons["More"].firstMatch.tap()
        capture("More")
        XCTAssertTrue(app.buttons["Instructions"].firstMatch.waitForExistence(timeout:2))
    }
    func testPluginAttachedInHome() {
        let app = launch()
        app.buttons["Write a message"].firstMatch.tap()
        let field = app.textViews["nativeDraft"].firstMatch
        field.typeText("@image")
        let item = app.descendants(matching:.any)["command-plugin-image"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout:4))
        item.tap()
        let token = app.buttons["composer.plugin"].firstMatch
        XCTAssertTrue(token.waitForExistence(timeout:3))
        field.typeText("draw a cat")
        capture("Plugin")
        token.tap()
        XCTAssertFalse(token.exists)
        XCTAssertEqual(field.value as? String,"draw a cat")
        field.typeText(" @image")
        item.tap()
        app.buttons["Send message"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Conversation"].firstMatch.waitForExistence(timeout:5))
        capture("PluginSent")
        app.buttons["Conversations"].firstMatch.tap()
        capture("Tint")
    }
    func testLongConversationEdges() {
        let app = launch()
        app.buttons["Write a message"].firstMatch.tap()
        let field = app.textViews["nativeDraft"].firstMatch
        field.tap()
        field.typeText(String(repeating:"Compare lakes, their depths, the weather and the trails that follow each shore. ",count:22))
        let send = app.buttons["Send message"].firstMatch
        guard send.waitForExistence(timeout:5) else { capture("MissingSend"); XCTFail("Missing send after typing"); return }
        send.tap()
        XCTAssertTrue(app.buttons["Conversation"].firstMatch.waitForExistence(timeout:4))
        capture("Tail")
        let window = app.windows.firstMatch
        let origin = window.coordinate(withNormalizedOffset:CGVector(dx:0.55,dy:0.32))
        origin.press(forDuration:0.12,thenDragTo:window.coordinate(withNormalizedOffset:CGVector(dx:0.55,dy:0.69)),withVelocity:.slow,thenHoldForDuration:0.2)
        capture("Scrolled")
        XCTAssertTrue(app.buttons["Latest message"].firstMatch.waitForExistence(timeout:3))
        app.buttons["Latest message"].firstMatch.tap()
    }
}

extension InlineConversationTests {
    func testFloatingToolEdges() {
        let app = launch()
        app.buttons["Tools"].firstMatch.tap()
        let tile = app.buttons["Scheduled"].firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout:6))
        XCTAssertFalse(app.buttons["Space"].exists)
        capture("Root")
        app.swipeUp()
        capture("Tools scrolled")
        tile.tap()
        XCTAssertTrue(app.buttons["Back"].firstMatch.waitForExistence(timeout:6))
        capture("Tasks footer")
        app.swipeUp()
        capture("Tasks scrolled")
        app.buttons["Back"].firstMatch.tap()
        let files = app.buttons["Files"].firstMatch
        if !files.waitForExistence(timeout:2) { app.swipeDown() }
        XCTAssertTrue(files.waitForExistence(timeout:12))
        if !files.isHittable { app.swipeDown() }
        files.tap()
        let all = app.segmentedControls.firstMatch.buttons["All"]
        XCTAssertTrue(all.waitForExistence(timeout:5))
        all.tap()
        XCTAssertTrue(all.isSelected)
        capture("Files top")
        app.swipeUp()
        capture("Files scroll")
        app.buttons["files.sort"].tap()
        let sort = app.buttons["File name"].firstMatch
        XCTAssertTrue(sort.waitForExistence(timeout:3))
        capture("Sort menu")
        sort.tap()
        XCTAssertFalse(sort.waitForExistence(timeout:0.4))
    }
    func testToolRootAndHistoryInsets() {
        let app = launch()
        app.buttons["Tools"].firstMatch.tap()
        let tile = app.buttons["Skills"].firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout:6))
        capture("Tool grid")
        let history = app.buttons.matching(identifier:"Conversations").allElementsBoundByIndex.last!
        history.tap()
        XCTAssertTrue(app.tables.firstMatch.waitForExistence(timeout:6))
        capture("Conversation list")
        app.tables.firstMatch.swipeUp()
        capture("History scrolled")
        let list = app.tables.firstMatch
        XCTAssertEqual(list.frame.maxY,app.frame.maxY,accuracy:1)
    }

    func testLocalTools() {
        let app = launch()
        app.buttons["Tools"].firstMatch.tap()
        for name in ["Subagents","Skills","Vault","Projects","Scheduled","Files"] {
            let tile = app.buttons[name].firstMatch
            if !tile.waitForExistence(timeout:3), app.buttons["Back"].firstMatch.isHittable {
                app.buttons["Back"].firstMatch.tap()
            }
            guard tile.waitForExistence(timeout:5) else { capture("Unavailable"+name); XCTFail(name); return }
            if !tile.isHittable { app.swipeUp() }
            tile.tap()
            let back = app.buttons["Back"].firstMatch
            guard back.waitForExistence(timeout:6) else { capture("Missing"+name); XCTFail(name); return }
            if name == "Skills" { XCTAssertTrue(app.staticTexts["Proofreader"].firstMatch.waitForExistence(timeout:5)) }
            if ["Projects","Scheduled"].contains(name) {
                let last = app.segmentedControls.firstMatch.buttons.allElementsBoundByIndex.last
                last?.tap()
                XCTAssertEqual(last?.isSelected,true)
            }
            capture("Device"+name)
            back.tap()
        }
    }
    func testLocalHub() throws {
        continueAfterFailure = false
        let app = launch()
        if app.buttons["Conversations"].firstMatch.exists {
            app.buttons["Conversations"].firstMatch.tap()
            app.buttons["drawer-settings"].firstMatch.tap()
        } else {
            app.buttons["Settings"].firstMatch.tap()
        }
        let hub = app.descendants(matching:.any)["Local Model Hub"].firstMatch
        XCTAssertTrue(hub.waitForExistence(timeout:5))
        hub.tap()
        let search = app.textFields["models.search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout:10))
        capture("Hub")
        XCTAssertTrue(app.tabBars.firstMatch.exists)
        guard ProcessInfo.processInfo.environment["VX_LIVE_DOWNLOAD"] == "1" else { return }
        search.tap()
        search.typeText("bartowski/SmolLM2-135M-Instruct-GGUF\n")
        let model = app.buttons["hub.repo.bartowski/SmolLM2-135M-Instruct-GGUF"].firstMatch
        XCTAssertTrue(model.waitForExistence(timeout:20))
        model.tap()
        let choice = app.buttons["variant.Q4_K_M"].firstMatch
        let ready = choice.waitForExistence(timeout:20)
        capture("Variants")
        guard ready else { XCTFail("No variants");return }
        choice.tap()
        capture("Model")
        let download = app.buttons["models.download"].firstMatch
        try XCTSkipUnless(download.waitForExistence(timeout:5), "Use a clean simulator for a fresh download")
        download.tap()
        capture("Download")
        let bench = app.buttons["models.benchmark"].firstMatch
        XCTAssertTrue(bench.waitForExistence(timeout:130))
        app.buttons["studio.tab.3"].firstMatch.tap()
        let verify = app.buttons["models.verify"].firstMatch
        if !verify.isHittable { app.swipeUp() }
        verify.tap()
        XCTAssertTrue(bench.waitForExistence(timeout:20))
        bench.tap()
        let activate = app.buttons["models.activate"].firstMatch
        let readyToUse = activate.waitForExistence(timeout:60)
        capture("Benchmark")
        XCTAssertTrue(readyToUse)
        activate.tap()
        XCTAssertTrue(activate.waitForNonExistence(timeout:5))
        app.terminate()
        app.launch()
        app.buttons["Dot"].firstMatch.tap()
        app.buttons["Voice conversation"].firstMatch.tap()
        XCTAssertTrue(app.buttons["voice.languages"].firstMatch.waitForExistence(timeout:6))
        XCTAssertFalse(app.alerts["Start hands-free voice?"].exists)
        capture("Hands free default")
    }
    func testQuoteAndJump() {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-AppleLocale","en_US","-welcomeCompleted","YES","-inferencePolicy","onDeviceOnly","-independentLocalMode","NO","-theme.accent","2E98FF","-display.startPage","Home"]
        app.launch()
        app.buttons["Dot"].firstMatch.tap()
        let draft = app.textViews["nativeDraft"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout:14))
        draft.tap()
        if let existing = draft.value as? String, !existing.isEmpty && existing != draft.placeholderValue && existing != "Message Dot" {
            draft.typeText(String(repeating:XCUIKeyboardKey.delete.rawValue,count:existing.count))
        }
        let query = "Kyoto " + UUID().uuidString.prefix(5)
        draft.typeText(query)
        app.buttons["Send message"].firstMatch.tap()
        let message = app.staticTexts[query].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout:4))
        message.press(forDuration:0.7)
        capture("Quote preview")
        app.buttons["Quote"].firstMatch.tap()
        XCTAssertTrue(app.buttons["reply.cancel"].firstMatch.waitForExistence(timeout:4))
        draft.typeText("Morning walk\nAcross the bridge")
        capture("ReplyDraft")
        app.buttons["Send message"].firstMatch.tap()
        let link = app.buttons.matching(identifier:"reply.source").matching(NSPredicate(format:"label CONTAINS %@",String(query))).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout:4))
        Thread.sleep(forTimeInterval:0.9)
        capture("ReplySent")
        link.tap()
        capture("ReplyJump")
    }
}

extension HomeTests {
    @MainActor func testOfflineVoiceControls() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-welcomeCompleted","YES","-inferencePolicy","onDeviceOnly","-independentLocalMode","NO"]
        app.launch()
        app.buttons["Dot"].firstMatch.tap()
        let voice = app.buttons["Voice conversation"].firstMatch
        capture(app,"Offline entry")
        XCTAssertTrue(voice.waitForExistence(timeout:8))
        guard voice.isHittable, voice.isEnabled else { XCTFail("Voice entry unavailable"); return }
        voice.tap()
        XCTAssertTrue(app.buttons["Hands-free"].waitForExistence(timeout:4))
        XCTAssertFalse(app.alerts["Start hands-free voice?"].exists)
        capture(app,"Voice ready")
        let languages = app.buttons["voice.languages"].firstMatch
        XCTAssertTrue(languages.isHittable)
        languages.tap()
        let auto = app.buttons["Automatic"].firstMatch
        XCTAssertTrue(auto.waitForExistence(timeout:8))
        capture(app,"Installed voice languages")
        let history = app.buttons["Call history"].firstMatch
        XCTAssertTrue(history.waitForExistence(timeout:5))
        history.tap()
        XCTAssertTrue(app.navigationBars["Calls"].waitForExistence(timeout:5))
        capture(app,"Offline call history")
        app.navigationBars["Calls"].buttons.matching(NSPredicate(format:"label ==[c] %@", "close")).firstMatch.tap()
        XCTAssertTrue(languages.waitForExistence(timeout:4))
        languages.tap()
        let models = app.buttons["Local Model Hub"].firstMatch
        XCTAssertTrue(models.waitForExistence(timeout:5))
        models.tap()
        XCTAssertTrue(app.navigationBars["Local Model Hub"].waitForExistence(timeout:5))
        capture(app,"Offline model selection")
        app.navigationBars.buttons.matching(NSPredicate(format:"label ==[c] %@", "close")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Hands-free"].waitForExistence(timeout:4))
        app.buttons["Hands-free"].tap()
        if app.navigationBars["Local Model Hub"].waitForExistence(timeout:2) {
            capture(app,"Model required")
            app.navigationBars.buttons.matching(NSPredicate(format:"label ==[c] %@", "close")).firstMatch.tap()
        } else {
            XCTAssertFalse(app.alerts["Start hands-free voice?"].exists)
        }
        app.buttons["End"].tap()
        XCTAssertTrue(voice.waitForExistence(timeout:4))
    }
}

extension InlineConversationTests {
    func testPersonalityOnly() {
        let app = launch()
        let tabs = app.descendants(matching:.any).matching(NSPredicate(format:"label == 'Dot'"))
        XCTAssertTrue(tabs.firstMatch.waitForExistence(timeout:6))
        guard let tab = tabs.allElementsBoundByIndex.first(where:{ $0.isHittable }) else {
            capture("TabUnavailable")
            XCTFail("Missing visible Dot tab")
            return
        }
        let profile = app.buttons["dot-profile"].firstMatch
        if !profile.exists { tab.tap() }
        XCTAssertTrue(profile.waitForExistence(timeout:6))
        capture("DotLanding")
        profile.tap()
        capture("ActivityPane")
        let calls = app.buttons["dot.calls"].firstMatch
        XCTAssertTrue(calls.waitForExistence(timeout:4))
        calls.tap()
        capture("Calls")
        // Duo moves this item into a side rail. The presenting pane also owns a Close button.
        let closeCalls = app.buttons.matching(NSPredicate(format:"label ==[c] %@", "close"))
        guard let hit = closeCalls.allElementsBoundByIndex.first(where:{ $0.isHittable }) else {
            XCTFail("Cannot dismiss call history"); return
        }
        hit.tap()
        let entrance = app.buttons["dot.traits"].firstMatch
        XCTAssertTrue(entrance.waitForExistence(timeout:5))
        entrance.tap()
        let shuffle = app.buttons["traits.shuffle"].firstMatch
        XCTAssertTrue(shuffle.waitForExistence(timeout:5))
        capture("Traits")
        let closeFrame = app.buttons["traits.cancel"].firstMatch.frame
        let saveFrame = app.buttons["traits.save"].firstMatch.frame
        XCTAssertEqual(closeFrame.width,closeFrame.height,accuracy:1)
        XCTAssertEqual(saveFrame.width,saveFrame.height,accuracy:1)
        let originalName = app.staticTexts["traits.signature"].firstMatch.label
        let audio = app.buttons["traits.sound"]
        audio.tap()
        XCTAssertEqual(audio.value as? String,"On")
        audio.tap()
        XCTAssertEqual(audio.value as? String,"Off")
        let slider = app.descendants(matching:.any)["trait.curiosity"].firstMatch
        let start = slider.value as? String
        let summary = app.staticTexts["traits.description"].firstMatch
        let height = summary.frame.height
        app.buttons["traits.lock"].tap()
        XCTAssertTrue(app.buttons["traits.lock"].isSelected)
        capture("Latched")
        shuffle.tap()
        Thread.sleep(forTimeInterval:0.7)
        capture("Shuffled")
        XCTAssertFalse(app.staticTexts["Cognition · Locked"].exists)
        XCTAssertEqual(app.buttons["traits.lock"].label,"Unlock for randomization")
        XCTAssertEqual(slider.value as? String,start)
        app.buttons["traits.lock"].tap()
        XCTAssertFalse(app.buttons["traits.lock"].isSelected)
        capture("Unlatched")
        slider.coordinate(withNormalizedOffset:CGVector(dx:0.25,dy:0.5)).press(forDuration:0.15,thenDragTo:slider.coordinate(withNormalizedOffset:CGVector(dx:0.8,dy:0.5)))
        capture("Adjusted")
        let adjusted = slider.value as? String
        XCTAssertTrue((75...88).contains(Int(adjusted ?? "") ?? -1))
        app.buttons["traits.undo"].tap()
        XCTAssertEqual(slider.value as? String,start)
        app.buttons["traits.redo"].tap()
        XCTAssertEqual(slider.value as? String,adjusted)
        app.buttons["traits.compare"].tap()
        capture("Compare")
        XCTAssertFalse(app.buttons["traits.save"].isEnabled)
        app.buttons["traits.compare"].tap()
        for i in 1...4 {
            app.buttons["traits.facet.\(i)"].tap()
            if i == 2 {
                app.buttons["traits.communication.2"].tap()
                app.buttons["traits.interest.0"].tap()
                XCTAssertTrue(app.buttons["traits.interest.0"].isSelected)
            } else if i == 4 {
                app.buttons["traits.work.2"].tap()
                XCTAssertTrue(app.buttons["traits.work.2"].isSelected)
            }
            XCTAssertEqual(summary.frame.height,height,accuracy:1)
            capture("Dimension-\(i)")
        }
        app.buttons["traits.restore"].tap()
        capture("Original")
        XCTAssertEqual(app.staticTexts["traits.signature"].firstMatch.label,originalName)
        XCTAssertFalse(app.buttons["traits.restore"].isEnabled)
        let from = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.71))
        let to = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.34))
        from.press(forDuration:0.08,thenDragTo:to)
        capture("Preview")
        let behavior = app.staticTexts["traits.behavior"].firstMatch
        XCTAssertLessThanOrEqual(behavior.frame.maxY,shuffle.frame.minY)
        app.buttons["traits.cancel"].firstMatch.tap()
        XCTAssertTrue(profile.waitForExistence(timeout:5))
    }
}

extension IntelligenceNavigationTests {
    private func providerPolicy() throws -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-AppleLocale","en_US","-welcomeCompleted","YES","-inferencePolicy","onDeviceOnly"]
        app.launch()
        if app.buttons["Settings"].firstMatch.waitForExistence(timeout:2) { app.buttons["Settings"].firstMatch.tap() }
        else {
            app.buttons["Conversations"].firstMatch.tap()
            app.buttons["drawer-settings"].firstMatch.tap()
        }
        let entry = app.descendants(matching:.any)["intelligence-policy"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout:6))
        entry.tap()
        XCTAssertTrue(app.descendants(matching:.any)["intelligence-onDeviceOnly"].firstMatch.waitForExistence(timeout:4))
        capture("Intelligence")
        return app
    }
    func testPolicyEntry() throws { _ = try providerPolicy() }
    func testProviderEditor() throws {
        let app = try providerPolicy()
        app.descendants(matching:.any)["intelligence-provider"].firstMatch.tap()
        let other = app.buttons["provider.service.other"].firstMatch
        XCTAssertTrue(other.waitForExistence(timeout:5))
        capture("Provider list")
        app.swipeUp()
        other.tap()
        let endpoint = app.textFields["provider.base"].firstMatch
        XCTAssertTrue(endpoint.waitForExistence(timeout:4))
        endpoint.tap()
        endpoint.typeText("http://example.invalid")
        app.buttons["provider.connect"].firstMatch.tap()
        let warning = app.descendants(matching:.any)["provider.error"].firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout:4))
        XCTAssertTrue(warning.label.contains("HTTPS"))
        capture("Validation")
        let name = "Test-"+String(UUID().uuidString.prefix(5))
        app.textFields["provider.name"].firstMatch.tap()
        app.textFields["provider.name"].firstMatch.typeText(name)
        endpoint.tap()
        endpoint.typeText(String(repeating:XCUIKeyboardKey.delete.rawValue,count:30)+"https://example.invalid/v1")
        app.buttons["provider.connect"].firstMatch.tap()
        let manual = app.buttons["provider.manual"].firstMatch
        XCTAssertTrue(manual.waitForExistence(timeout:20))
        capture("Unreachable")
        manual.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout:4))
        search.tap()
        search.typeText("test-model")
        app.buttons["provider.useTyped"].firstMatch.tap()
        let saved = app.buttons["provider.row."+name].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout:5))
        XCTAssertTrue(saved.isSelected)
        capture("Saved")
        app.buttons["provider.detail."+name].firstMatch.tap()
        XCTAssertTrue(app.buttons["provider.model"].firstMatch.waitForExistence(timeout:4))
        capture("Detail")
        app.buttons["provider.menu.reasoning"].firstMatch.tap()
        app.buttons["High"].firstMatch.tap()
        let delete = app.buttons["provider.delete"].firstMatch
        for _ in 0..<4 where !delete.isHittable { app.swipeUp() }
        capture("Detail end")
        delete.tap()
        app.alerts.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(saved.waitForNonExistence(timeout:5))
        XCTAssertFalse(app.buttons["provider.stop"].exists,"Deleting the connection in use turns it off.")
    }
}

extension IntelligenceNavigationTests {
    func testToolAndSettingsEdges() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-AppleLocale","en_US","-welcomeCompleted","YES","-inferencePolicy","onDeviceOnly",
                               "-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        let previous = XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = previous }
        let tools = app.cells["Tools"].firstMatch
        try XCTSkipUnless(tools.waitForExistence(timeout:5),"Requires the iPad sidebar.")
        let settings = app.buttons["Settings"].firstMatch
        settings.tap()
        XCTAssertTrue(app.descendants(matching:.any)["intelligence-policy"].firstMatch.waitForExistence(timeout:5))
        capture("Settings-top")
        func drag(_ from:CGFloat,_ to:CGFloat) {
            let start = app.coordinate(withNormalizedOffset:CGVector(dx:0.72,dy:from))
            let end = app.coordinate(withNormalizedOffset:CGVector(dx:0.72,dy:to))
            start.press(forDuration:0.1,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.45)
        }
        // The card is centred, so drag inside it.
        drag(0.55,0.35)
        capture("Settings-scroll")
        app.buttons["Close"].firstMatch.tap()
        tools.tap()
        XCTAssertTrue(app.buttons["Files"].firstMatch.waitForExistence(timeout:5))
        capture("Tools-top")
        drag(0.64,0.42)
        capture("Tools-scroll")
        let vault = app.buttons["Vault"].firstMatch
        for _ in 0..<4 where !vault.isHittable { drag(0.7,0.3) }
        vault.tap()
        capture("Vault-top")
        drag(0.64,0.41)
        capture("Vault-scroll")
        XCUIDevice.shared.orientation = .portrait
        capture("Vault-portrait")
    }
}

extension InlineConversationTests {
    func testLocalWriting() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-welcomeCompleted","YES","-AppleLanguages","(en)","-inferencePolicy","onDeviceOnly","-independentLocalMode","YES","-display.startPage","Home"]
        app.launch()
        app.buttons["Dot"].firstMatch.tap()
        let draft = app.textViews["nativeDraft"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout:8))
        draft.tap()
        draft.typeText("What is the capital of France?")
        app.buttons["Send message"].firstMatch.tap()
        let status = app.staticTexts.containing(NSPredicate(format:"label CONTAINS 'SmolLM2'")).firstMatch
        try XCTSkipUnless(status.waitForExistence(timeout:20),"Requires a selected SmolLM2 local model")
        capture("Local result")
        draft.tap()
        draft.typeText("I would like to visit ")
        Thread.sleep(forTimeInterval:2.8)
        capture("Local ghost")
        draft.typeText(" ")
        capture("Local accepted")
        let accepted = (draft.value as? String ?? "")
        XCTAssertTrue(accepted.hasPrefix("I would like to visit "))
        XCTAssertGreaterThan(accepted.trimmingCharacters(in:.whitespaces).count,"I would like to visit".count)
        XCTAssertTrue(app.buttons["Send message"].firstMatch.exists)
    }
}
extension IntelligenceNavigationTests {
    func testWritingPreferences() {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-AppleLocale","en_US","-welcomeCompleted","YES","-inferencePolicy","onDeviceOnly","-display.startPage","Home"]
        app.launch()
        app.buttons["Conversations"].firstMatch.tap()
        app.buttons["drawer-settings"].firstMatch.tap()
        let ai = app.descendants(matching:.any)["intelligence-policy"].firstMatch
        XCTAssertTrue(ai.waitForExistence(timeout:6))
        ai.tap()
        let title = app.descendants(matching:.any)["Automatic titles"].firstMatch
        if !title.isHittable { app.swipeUp() }
        capture("Writing settings")
        XCTAssertTrue(title.waitForExistence(timeout:4))
        title.tap();title.tap()
        let reply = app.descendants(matching:.any)["Inline replies"].firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout:4))
        reply.tap();capture("Writing off");reply.tap()
    }
}

extension IntelligenceNavigationTests {
    func testOfflineNotificationSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["-local-models","-AppleLanguages","(en)","-welcomeCompleted","YES","-inferencePolicy","onDeviceOnly","-display.startPage","Home"]
        app.launch()
        app.buttons["Conversations"].firstMatch.tap()
        app.buttons["drawer-settings"].firstMatch.tap()
        let row = app.descendants(matching:.any)["Notifications"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout:6))
        if !row.isHittable { app.swipeUp() }
        row.tap()
        XCTAssertTrue(app.descendants(matching:.any)["Scheduled"].firstMatch.waitForExistence(timeout:5))
        let notice = app.descendants(matching:.any)["Local Dot notifications"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout:4))
        XCTAssertFalse(app.staticTexts["Retry"].firstMatch.exists)
        capture("Device notifications")
    }
}

extension InlineConversationTests {
    func testCompanionSettings() {
        let app = launch()
        app.buttons["Dot"].firstMatch.tap()
        let profile = app.buttons["dot-profile"].firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout:6))
        capture("Dot clean")
        XCTAssertFalse(app.staticTexts["Reply interrupted"].exists)
        XCTAssertFalse(app.staticTexts["On-device conversation"].exists)
        profile.tap()
        app.buttons["dot.traits"].firstMatch.tap()
        let button = app.buttons["traits.companion"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout:5))
        app.swipeUp()
        capture("Companion entry")
        button.tap()
        let listen = app.switches["skill.listen"].firstMatch
        XCTAssertTrue(listen.waitForExistence(timeout:6))
        capture("Skills")
        let before = listen.value as? String
        listen.coordinate(withNormalizedOffset:CGVector(dx:0.91,dy:0.5)).tap()
        app.swipeUp()
        capture("Memories")
        let note = "Kyoto gardens " + UUID().uuidString.prefix(4)
        let field = app.descendants(matching:.any)["companion.draft"].firstMatch
        field.tap()
        field.typeText(String(note))
        app.buttons["companion.save"].firstMatch.tap()
        XCTAssertTrue(button.waitForExistence(timeout:5))
        button.tap()
        XCTAssertTrue(listen.waitForExistence(timeout:6))
        XCTAssertNotEqual(listen.value as? String,before)
        app.swipeUp()
        capture("Saved memory")
        let record = app.buttons.matching(NSPredicate(format:"label CONTAINS %@",String(note))).firstMatch
        XCTAssertTrue(record.waitForExistence(timeout:4))
        app.swipeDown()
        listen.coordinate(withNormalizedOffset:CGVector(dx:0.91,dy:0.5)).tap()
        app.buttons["companion.save"].firstMatch.tap()
    }
}

extension InlineConversationTests {
    func testSettingsSoftHeaders() {
        let app = launch()
        app.buttons["Conversations"].firstMatch.tap()
        app.buttons["drawer-settings"].firstMatch.tap()
        func row(_ name:String) {
            let item = app.descendants(matching:.any)[name].firstMatch
            for _ in 0..<3 where !item.isHittable { app.swipeUp() }
            XCTAssertTrue(item.waitForExistence(timeout:4))
            item.tap()
        }
        XCTAssertTrue(app.descendants(matching:.any)["intelligence-policy"].firstMatch.waitForExistence(timeout:6))
        app.swipeUp()
        capture("Settings scroll")
        app.swipeDown()
        row("Privacy and data")
        app.swipeUp()
        capture("Privacy scroll")
        row("Delete all conversations")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout:3))
        capture("Trash confirmation")
        let cancel = app.alerts.buttons["Cancel"]
        if cancel.exists { cancel.tap() } else { app.alerts.buttons["OK"].tap() }
        app.buttons["Back"].firstMatch.tap()
        row("Vault")
        app.swipeUp()
        capture("Vault scroll")
    }
}
