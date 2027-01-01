import CryptoKit
import SwiftUI
import XCTest
@testable import Veloxity

final class ModelStoreTests: XCTestCase {
    private final class Server: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var bodies: [String: Data] = [:]
        nonisolated(unsafe) static var failure: URLError?
        nonisolated(unsafe) static var requested: [String] = []
        static let lock = NSLock()
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let key = request.url!.lastPathComponent
            let (body, failure) = Self.lock.withLock { Self.requested.append(key); return (Self.bodies[key], Self.failure) }
            if let failure { client?.urlProtocol(self, didFailWithError: failure); return }
            let response = HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body ?? Data())
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private var root: URL!
    private let first = Data(repeating: 1, count: 4000), second = Data(repeating: 2, count: 900)

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appending(path: "models-" + UUID().uuidString)
        Server.failure = nil
        Server.requested = []
        Server.bodies = [digest(first): first, digest(second): second]
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private func files() -> ModelFiles {
        func part(_ data: Data) -> ModelManifest.Part { .init(sha256: digest(data), size: Int64(data.count)) }
        return ModelFiles(root: root, manifest: .init(base: URL(string: "https://models.test/")!, packs: [
            "companion": [.init(path: "T/joined.bin", size: 4900, parts: [part(first), part(second)])],
            "lumine": [.init(path: "T/one/a.bin", size: 900, parts: [part(second)]),
                       .init(path: "T/one/b.bin", size: 900, parts: [part(second)])]]), source: false)
    }

    @MainActor private func store(_ files: ModelFiles) -> ModelStore {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Server.self]
        return ModelStore(files: files, configuration: configuration)
    }

    @MainActor func testDownloadsJoinsAndResolves() async throws {
        let files = files(), store = store(files)
        XCTAssertNil(files.url("T/joined.bin", request: false))
        var last = 0.0
        try await store.install([.companion, .lumine]) { last = $0 }
        XCTAssertEqual(last, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files.url("T/joined.bin"))), first + second)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files.url("T/one")).appending(path: "b.bin")), second)
        // The shared part is fetched once, and nothing is left in staging.
        XCTAssertEqual(Server.requested.sorted(), [digest(first), digest(second)].sorted())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "staging").path), [])
        XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        // A new launch reads the receipts instead of downloading again.
        XCTAssertTrue(self.files().isInstalled(.companion))
    }

    @MainActor func testDamagedPartIsNeverInstalled() async throws {
        Server.bodies[digest(second)] = Data(repeating: 9, count: 900)
        let files = files(), store = store(files)
        do { try await store.install([.lumine]); XCTFail("accepted a damaged part") }
        catch { XCTAssertEqual(error as? ModelStore.Problem, .failed) }
        XCTAssertNil(files.url("T/one", request: false))
        XCTAssertFalse(files.isInstalled(.lumine))
    }

    @MainActor func testLostConnectionKeepsFinishedParts() async throws {
        Server.bodies[digest(second)] = nil
        let files = files(), store = store(files)
        do { try await store.install([.companion]); XCTFail() } catch { XCTAssertEqual(error as? ModelStore.Problem, .failed) }
        XCTAssertFalse(files.isInstalled(.companion))
        Server.lock.withLock { Server.bodies[digest(second)] = second; Server.requested = [] }
        try await store.install([.companion])
        XCTAssertEqual(Server.requested, [digest(second)])
        XCTAssertTrue(files.isInstalled(.companion))
    }

    @MainActor func testCancellingLeavesNothingInstalled() async throws {
        let files = files(), store = store(files)
        let task = Task { try await store.install([.companion]) }
        task.cancel()
        do { try await task.value; XCTFail() } catch {}
        XCTAssertFalse(files.isInstalled(.companion))
        try await store.install([.companion])
        XCTAssertTrue(files.isInstalled(.companion))
    }

    @MainActor func testLoadingProblemsFitTheScreen() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for (name, problem, raised) in [("cellular", ModelStore.Problem.metered(1_770_000_000), false), ("storage", .storage(2_400_000_000), false),
                                       ("offline", .offline, true), ("failed", .failed, true)] {
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: CompanionLoading(look: .lumine, packs: [.lumine], raised: raised, onReady: {}, problem: problem)
                .environment(\.colorScheme, .dark))
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            try await Task.sleep(for: .milliseconds(900))
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            let attachment = XCTAttachment(image: image)
            attachment.name = "Loading " + name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testReceiptFromAnotherVersionIsIgnored() throws {
        let files = files(), file = try XCTUnwrap(files.manifest?.packs["lumine"]?.first)
        let url = root.appending(path: file.path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try second.write(to: url)
        XCTAssertNil(files.url(file.path, request: false))
        try JSONEncoder().encode([file.path: "older"]).write(to: root.appending(path: "receipts.json"))
        XCTAssertNil(self.files().url(file.path, request: false))
        try files.confirm(file)
        XCTAssertNotNil(self.files().url(file.path, request: false))
    }

    func testShippedManifestCoversEveryCharacterAndBundleHasNoWeights() throws {
        let manifest = try XCTUnwrap(ModelFiles.shared.manifest)
        XCTAssertEqual(manifest.base.scheme, "https")
        for pack in ModelPack.allCases {
            let files = try XCTUnwrap(manifest.packs[pack.rawValue], pack.rawValue)
            XCTAssertFalse(files.isEmpty)
            for file in files {
                XCTAssertEqual(file.parts.reduce(0) { $0 + $1.size }, file.size)
                XCTAssertFalse(file.path.contains(".."))
            }
        }
        for look in CompanionCharacter.allCases { XCTAssertNotNil(manifest.packs[look.pack.rawValue]) }
        let resources = try XCTUnwrap(Bundle.main.resourceURL)
        let items = try XCTUnwrap(FileManager.default.enumerator(at: resources, includingPropertiesForKeys: nil))
        let weights = items.compactMap { ($0 as? URL)?.lastPathComponent }.filter {
            [".onnx", ".gguf", ".ktx", ".npy", ".mlmodelc"].contains(where: $0.hasSuffix) || $0 == "CompanionWhisper.bin"
        }
        XCTAssertEqual(weights, [])
        // The roster and first-use screen still work before any download.
        for look in CompanionCharacter.allCases {
            XCTAssertTrue(FileManager.default.fileExists(atPath: look.manifest(in: resources.appending(path: "CompanionAssets")).path))
            XCTAssertNotNil(CompanionStill.load(look, .hero))
        }
    }
}
