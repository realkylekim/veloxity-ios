import UIKit
import XCTest
@testable import Veloxity

@MainActor final class PhotoGuidanceTests: XCTestCase {
    func testCompanionRouteSwitchPreservesUnsentDraft() {
        let model = CompanionExperience(remote: { _, _, _, _, _ in
            XCTFail("Switching must not send a request")
            return ""
        })
        model.prompt = "  What is this?  "
        model.photo = Data([0xFF, 0xD8])
        model.switchRoute()
        XCTAssertTrue(model.online)
        XCTAssertEqual(model.prompt, "  What is this?  ")
        XCTAssertEqual(model.photo, Data([0xFF, 0xD8]))
        model.switchRoute()
        XCTAssertFalse(model.online)
        XCTAssertEqual(model.prompt, "  What is this?  ")
        XCTAssertEqual(model.photo, Data([0xFF, 0xD8]))
    }
}

extension PhotoGuidanceTests {
    func testPhotoPreflightDoesNotConsumeChatOrDot() {
        let defaults = UserDefaults.standard
        let keys = ["independentLocalMode", "local.selected", CustomProvider.selection]
        let old = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, old) { defaults.set(value, forKey: key) } }
        defaults.set(true, forKey: "independentLocalMode")
        defaults.removeObject(forKey: "local.selected")
        defaults.removeObject(forKey: CustomProvider.selection)
        for dot in [false, true] {
            let workspace = NativeWorkspace()
            workspace.botMode = dot
            workspace.loadViewIfNeeded()
            workspace.archive = .temporary(user: HybridRuntime.deviceSpace)
            workspace.thread = LocalThread(title: "Draft", turns: [.init(role: "assistant", content: "Earlier")], bot: dot)
            let previous = workspace.thread?.id
            let photo = DraftFile(name: "a.jpg", mime: "image/jpeg", bytes: Data([1, 2]))
            workspace.dock.textView.text = "  hello  "
            workspace.draftFiles = [photo]
            workspace.sendOrStop()
            XCTAssertEqual(workspace.thread?.id, previous)
            XCTAssertEqual(workspace.thread?.turns.map(\.content), ["Earlier"])
            XCTAssertEqual(workspace.dock.textView.text, "  hello  ")
            XCTAssertEqual(workspace.draftFiles.map(\.id), [photo.id])
            XCTAssertNil(workspace.streamTask)
            workspace.streamTask?.cancel()
        }
    }
}

extension PhotoGuidanceTests {
    private func file(_ digest: String, projector: Bool = false, revision: String = "a") -> LocalModel {
        LocalModel(repo: "test/Small-GGUF", revision: String(repeating: revision, count: 40),
                   file: projector ? "mmproj-F16.gguf" : "Small-Q4_K_M.gguf",
                   digest: String(repeating: digest, count: 64), size: projector ? 200_000_000 : 600_000_000,
                   architecture: "qwen35", license: "apache-2.0", context: 8192)
    }

    func testOnlyMatchingProjectorIsOfferedAndCounted() throws {
        let base = file("1"), lens = file("2", projector: true)
        let wrong = file("3", projector: true, revision: "b")
        XCTAssertTrue(PhotoPair.options(installed: [base, wrong], variants: [], preferred: base).isEmpty)
        let pair = try XCTUnwrap(PhotoPair.options(installed: [base], variants: [base, wrong, lens], preferred: base).first)
        XCTAssertEqual(pair.name, "Small")
        XCTAssertEqual(pair.missing(from: [base]), [lens])
        XCTAssertEqual(pair.fit(installed: []).download, 800_000_000)
        XCTAssertEqual(pair.fit(installed: [base]).download, 200_000_000)
        XCTAssertGreaterThan(pair.fit(installed: [base]).memory, 800_000_000)
        XCTAssertEqual(pair.fit(installed: [base, lens]).download, 0)
        XCTAssertFalse(PhotoModel.Scope.device.permits(.local(pair), count: 4))
    }

    func testOneScopeNeverPermitsAnother() {
        XCTAssertFalse(PhotoModel.Scope.device.permits(.cloud, count: 1))
        XCTAssertFalse(PhotoModel.Scope.cloud.permits(.apple, count: 1))
    }
}

extension PhotoGuidanceTests {
    func testPickerPresentsOneSheetAndDismissalKeepsSelection() async throws {
        let defaults = UserDefaults.standard
        let prior = defaults.object(forKey: "independentLocalMode")
        let model = defaults.object(forKey: "local.selected")
        defaults.set(true, forKey: "independentLocalMode")
        defaults.removeObject(forKey: "local.selected")
        defer {
            defaults.set(prior, forKey: "independentLocalMode")
            defaults.set(model, forKey: "local.selected")
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; window.rootViewController = nil }
        let room = NativeWorkspace()
        window.rootViewController = room
        window.isHidden = false
        room.loadViewIfNeeded()
        room.archive = .temporary(user: HybridRuntime.deviceSpace)
        room.thread = LocalThread(title: "Walk", turns: [.init(role: "assistant", content: "Where did you go?")])
        room.showChat()
        room.dock.textView.text = "Can you tell where this is?"
        let bytes = try XCTUnwrap(UIImage(systemName: "mountain.2.fill")?.withTintColor(.systemTeal).pngData())
        let photos = ["view.png", "park.png"].map { DraftFile(name: $0, mime: "image/png", bytes: bytes) }
        photos.forEach { room.media.receive?($0) }
        for _ in 0..<40 where room.presentedViewController == nil { try await Task.sleep(for: .milliseconds(25)) }
        let sheet = try XCTUnwrap(room.presentedViewController)
        XCTAssertNil(sheet.presentedViewController)
        try await Task.sleep(for: .milliseconds(720))
        func capture(_ name: String) {
            let shot = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            })
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        window.overrideUserInterfaceStyle = .dark
        try await Task.sleep(for: .milliseconds(350))
        capture("PhotoGuideDark")
        window.overrideUserInterfaceStyle = .light
        try await Task.sleep(for: .milliseconds(350))
        capture("PhotoGuideLight")
        sheet.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
        sheet.sheetPresentationController?.selectedDetentIdentifier = .large
        try await Task.sleep(for: .milliseconds(440))
        capture("PhotoGuideLarge")
        sheet.dismiss(animated: false)
        XCTAssertEqual(room.draftFiles.map(\.id), photos.map(\.id))
        XCTAssertEqual(room.dock.textView.text, "Can you tell where this is?")
        XCTAssertEqual(room.thread?.turns.count, 1)
    }

    func testCatalogSupportsOfflinePlanning() {
        let pairs = PhotoPair.options(installed: [], variants: PhotoPair.catalog, preferred: nil)
        XCTAssertEqual(pairs.count, 2)
        XCTAssertEqual(pairs.map { $0.fit(installed: []).download }, [737_504_352, 1_949_063_104])
        for item in PhotoPair.catalog {
            XCTAssertNil(item.issue)
            XCTAssertEqual(item.digest.count, 64)
            XCTAssertEqual(item.revision.count, 40)
        }
    }
}
