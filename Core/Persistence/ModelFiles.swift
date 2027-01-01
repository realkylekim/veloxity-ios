import Foundation

/// Weights that arrive together. Scripts/Models/package.py defines the contents.
enum ModelPack: String, CaseIterable, Sendable {
    /// Motion and face, then recognition, the expressive voice, and read-aloud voices.
    case companion, listening, voice, speech, depth
    case lumine, ribbon
}

struct ModelManifest: Decodable, Sendable {
    struct Part: Decodable, Hashable, Sendable { let sha256: String; let size: Int64 }
    struct File: Decodable, Sendable {
        let path: String
        let size: Int64
        let parts: [Part]
        var digest: String { parts.map(\.sha256).joined(separator: ".") }
    }
    let base: URL
    let packs: [String: [File]]
}

/// Resolves a model by the path it used to have in the app bundle. A file only
/// counts as installed when its receipt matches the manifest of this build, so
/// an update never opens weights from an older one.
final class ModelFiles: @unchecked Sendable {
    static let shared = ModelFiles()

    let root: URL
    let manifest: ModelManifest?
    private let files: [String: ModelManifest.File]
    private let owners: [String: ModelPack]
    private let fromSource: Bool
    private let lock = NSLock()
    private var receipts: [String: String]
    /// Set by the store. Called when something asks for weights that are not here yet.
    private var missing: (@Sendable (ModelPack) -> Void)?

    init(root: URL = URL.applicationSupportDirectory.appending(path: "ModelFiles", directoryHint: .isDirectory),
         manifest: ModelManifest? = ModelFiles.bundled, source: Bool = ModelFiles.usesSource) {
        self.root = root
        fromSource = source
        self.manifest = manifest
        var files = [String: ModelManifest.File](), owners = [String: ModelPack]()
        for (name, items) in manifest?.packs ?? [:] {
            for item in items { files[item.path] = item; owners[item.path] = ModelPack(rawValue: name) }
        }
        self.files = files
        self.owners = owners
        let saved = try? Data(contentsOf: root.appending(path: "receipts.json"))
        receipts = saved.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    private static let bundled: ModelManifest? = Bundle.main.url(forResource: "ModelManifest", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(ModelManifest.self, from: $0) }

    /// A file, or a folder such as a compiled Core ML model. With `request`,
    /// asking for absent weights also starts their download in the background.
    func url(_ path: String, request: Bool = true) -> URL? {
        if fromSource, let source = Self.source(path) { return source }
        let wanted = files[path].map { [$0] } ?? files.values.filter { $0.path.hasPrefix(path + "/") }
        if !wanted.isEmpty, wanted.allSatisfy(isInstalled) { return root.appending(path: path) }
        if let bundle = Bundle.main.resourceURL?.appending(path: path), wanted.isEmpty || Self.hasBundledWeights,
           FileManager.default.fileExists(atPath: bundle.path) { return bundle }
        if request, let owner = wanted.first.flatMap({ owners[$0.path] }) { lock.withLock { missing }?(owner) }
        return nil
    }

    func isInstalled(_ pack: ModelPack) -> Bool { pending([pack]).isEmpty }

    func pending(_ packs: [ModelPack]) -> [ModelManifest.File] {
        guard let manifest, !fromSource else { return [] }
        return packs.flatMap { manifest.packs[$0.rawValue] ?? [] }.filter { !isInstalled($0) }
    }

    private func isInstalled(_ file: ModelManifest.File) -> Bool {
        lock.withLock { receipts[file.path] } == file.digest
            && FileManager.default.fileExists(atPath: root.appending(path: file.path).path)
    }

    func onMissing(_ action: @escaping @Sendable (ModelPack) -> Void) { lock.withLock { missing = action } }

    func confirm(_ file: ModelManifest.File) throws {
        try lock.withLock {
            receipts[file.path] = file.digest
            try JSONEncoder().encode(receipts).write(to: root.appending(path: "receipts.json"), options: .atomic)
        }
    }

    /// Deletes weights this build no longer lists.
    func prune() {
        guard manifest != nil else { return }
        let stale = lock.withLock { receipts.keys.filter { files[$0] == nil } }
        for path in stale {
            try? FileManager.default.removeItem(at: root.appending(path: path))
            lock.withLock { receipts[path] = nil }
        }
    }

    /// The standalone Companion project has no manifest and still bundles everything.
    private static let hasBundledWeights = bundled == nil

    // MARK: Development

    #if DEBUG && targetEnvironment(simulator)
    /// Simulator tests read the checkout's own weights instead of downloading them.
    static let usesSource: Bool = {
        let process = ProcessInfo.processInfo
        return process.environment["XCTestConfigurationFilePath"] != nil || process.arguments.contains("-local-models")
    }()
    private static let checkout = URL(filePath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    private static func source(_ path: String) -> URL? {
        let folders = ["CompanionAssets/": "Features/Companion/App/CompanionAssets/", "Models/": "Vendor/Zonos/Models/",
                       "Kokoro/": "Vendor/Kokoro/", "Mandarin/": "Vendor/Mandarin/", "PrimeTTS/": "Vendor/PrimeTTS/"]
        let match = folders.first { (path + "/").hasPrefix($0.key) }
        let local = match.map { $0.value + path.dropFirst($0.key.count) } ?? "Vendor/CoreML/" + path
        let url = checkout.appending(path: local)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
    #else
    static let usesSource = false
    private static func source(_ path: String) -> URL? { nil }
    #endif
}
