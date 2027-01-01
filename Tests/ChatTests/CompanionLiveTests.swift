import XCTest
@testable import Veloxity

@MainActor final class CompanionLiveTests: XCTestCase {
    private final class Vault: CompanionVault {
        func read() -> Data? { nil }
        func write(_ data: Data?) -> Bool { true }
    }
    private final class Seen { var remote: [(String, Data?)] = [], device: [(String, String)] = [] }

    private func wait(_ text: String, _ check: () -> Bool) async {
        for _ in 0..<400 { if check() { return }; try? await Task.sleep(for: .milliseconds(10)) }
        XCTFail(text)
    }

    private func session(_ seen: Seen, failure: URLError.Code? = nil) -> (CompanionExperience, CompanionLive) {
        CompanionExperience.accountStore = CompanionAccounts(store: Vault())
        defer { CompanionExperience.accountStore = nil }
        let m = CompanionExperience(persona: .init(), deviceReply: { instruction, text, _, _, _ in
            seen.device.append((instruction, text)); return "I am here."
        }, remote: { _, text, _, image, _ in
            seen.remote.append((text, image))
            if let failure { throw URLError(failure) }
            return "I see it."
        }, localAllowed: true)
        let live = CompanionLive()
        live.companion = m
        return (m, live)
    }

    func testAHardPictureNeverHoldsUpTheAnswer() async {
        let start = Date()
        _ = await CompanionGlance.words(for: picture, within: 0.2)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
    }

    private var picture: Data {
        UIGraphicsImageRenderer(size: CGSize(width: 200, height: 200)).jpegData(withCompressionQuality: 0.6) { context in
            UIColor.orange.setFill(); context.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
        }
    }

    func testALostConnectionCarriesTheSameWordsOnOffline() async {
        let seen = Seen(), (m, live) = session(seen, failure: .notConnectedToInternet)
        live.open()
        defer { live.close() }
        m.move(toOnline: true)
        live.camera.show(picture)
        XCTAssertTrue(m.online)
        m.prompt = "What is this?"
        m.submit()
        await wait("device answers") { !seen.device.isEmpty }
        XCTAssertEqual(seen.device.first?.1, "What is this?")
        XCTAssertFalse(m.online)
        XCTAssertTrue(live.isOpen, "The call must not end")
        XCTAssertNotNil(live.notice)
        XCTAssertNil(m.photo, "A frame is never kept as a draft")
        // When the network returns, so does the mode the person chose.
        live.network(false)
        m.interrupt()
        live.network(true)
        XCTAssertTrue(m.online)
    }

    func testChoosingOfflineStaysOfflineWhenTheNetworkReturns() {
        let seen = Seen(), (m, live) = session(seen)
        live.open()
        defer { live.close() }
        m.move(toOnline: true)
        live.switchMode()
        XCTAssertFalse(m.online)
        live.network(false); live.network(true)
        XCTAssertFalse(m.online)
        // Going online shares the camera, so it waits for a yes.
        live.goOnline()
        XCTAssertTrue(m.online)
    }

    func testOfflineSightStaysWithOneTurn() async {
        let seen = Seen(), (m, live) = session(seen)
        live.open()
        live.camera.show(picture)
        m.prompt = "Look"
        m.submit()
        await wait("device answers") { !seen.device.isEmpty }
        XCTAssertTrue(seen.remote.isEmpty)
        m.interrupt()
        live.close()
        XCTAssertNil(m.live)
        m.prompt = "And now?"
        m.submit()
        await wait("second") { seen.device.count == 2 }
        XCTAssertFalse(seen.device[1].0.contains(YunaPersona.seeing))
        m.interrupt()
    }

    func testPausingStopsSightAndSound() {
        let (m, live) = session(Seen())
        live.open()
        live.togglePause()
        XCTAssertTrue(live.paused)
        XCTAssertFalse(live.running || m.active)
        live.leave()
        XCTAssertTrue(live.paused, "Leaving the app must not resume a paused call")
        live.close()
        XCTAssertEqual(m.bond.shot, .stage)
    }

    func testNothingInTheLiveCameraWritesAFile() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Features/Companion/App/CompanionLive.swift"), encoding: .utf8)
        for word in ["write(", "FileManager", "PHPhotoLibrary", "temporaryDirectory", "UserDefaults"] { XCTAssertFalse(source.contains(word), word) }
    }
}
