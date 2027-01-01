import Foundation
import CryptoKit
import UIKit
import Darwin

struct HubRepository: Codable, Sendable, Identifiable {
    struct Header: Codable, Sendable {
        let architecture: String?
        let context_length: Int?
        let total: Int64?
    }

    struct Metadata: Codable, Sendable {
        let license: String?
        let language: [String]
        let base_model: [String]
        let tags: [String]

        enum CodingKeys: CodingKey { case license, language, base_model, tags }

        init(from decoder: Decoder) throws {
            let data = try decoder.container(keyedBy: CodingKeys.self)
            func strings(_ key: CodingKeys) -> [String] {
                if let list = try? data.decode([String].self, forKey: key) { return list }
                return (try? data.decode(String.self, forKey: key)).map { [$0] } ?? []
            }
            let licenses = strings(.license)
            license = licenses.isEmpty ? nil : licenses.joined(separator: ", ")
            language = strings(.language)
            base_model = strings(.base_model)
            tags = strings(.tags)
        }
    }

    struct File: Codable, Sendable {
        struct LFS: Codable, Sendable { let sha256: String; let size: Int64 }
        let rfilename: String
        let lfs: LFS?
    }

    let id: String
    let sha: String?
    let gguf: Header?
    let siblings: [File]?
    let cardData: Metadata?
    let downloads: Int?
    private let labels: [String]?
    private let timestamp: String?
    private let pipeline: String?
    private let trendingScore: Double?
    private let owner: String?

    enum CodingKeys: String, CodingKey {
        case id, sha, gguf, siblings, cardData, downloads, trendingScore
        case labels = "tags", timestamp = "createdAt", pipeline = "pipeline_tag", owner = "author"
    }

    var author: String { owner ?? String(id.prefix(while: { $0 != "/" })) }
    var tags: [String] { Array(Set((labels ?? []) + (cardData?.tags ?? []) + [pipeline].compactMap { $0 })).sorted() }
    var languages: [String] { cardData?.language ?? [] }
    var trend: Double? { trendingScore }
    var mayRun: Bool {
        languageModelCandidate
            && (gguf?.architecture.map(LocalModel.supportedArchitectures.contains) ?? true)
            && (cardData?.license.map { LocalModel.supportedLicenses.contains($0.lowercased()) } ?? true)
    }

    var languageModelCandidate: Bool {
        guard let pipeline else { return true }
        return ["text-generation","image-text-to-text","any-to-any","text2text-generation","conversational"].contains(pipeline)
    }
    var parameters: Int64? { gguf?.total }
    var createdAt: Date? {
        guard let timestamp else { return nil }
        return (try? Date(timestamp, strategy: .iso8601.time(includingFractionalSeconds: true)))
            ?? (try? Date(timestamp, strategy: .iso8601))
    }
    private func marked(_ values: Set<String>) -> Bool {
        tags.contains { values.contains($0.lowercased()) }
    }
    var reasoning: Bool { marked(["reasoning", "thinking", "chain-of-thought", "cot"]) }
    var tools: Bool { marked(["tools", "tool-use", "function-calling", "tool-calling", "function_calling"]) }
    var vision: Bool {
        marked(["vision", "image-text-to-text", "image-to-text", "visual-question-answering", "vision-language", "vlm"])
            || siblings?.contains { $0.rfilename.lowercased().contains("mmproj") && $0.rfilename.lowercased().hasSuffix(".gguf") } == true
    }

    private var lineage: String {
        ([cardData?.base_model.first, id].compactMap { $0 }.map { String($0.split(separator: "/").last ?? "") }
            + tags + [gguf?.architecture ?? ""]).joined(separator: " ").lowercased()
    }
    var family: String {
        let text = lineage
        for name in ["SmolLM", "DeepSeek", "Qwen", "Llama", "Gemma", "Mistral", "Mixtral", "Phi", "Granite", "Falcon", "GPT-OSS"] {
            if text.contains(name.lowercased()) { return name }
        }
        return gguf?.architecture ?? "Other"
    }
    var generation: String {
        let text = lineage
        let prefix = NSRegularExpression.escapedPattern(for: family.lowercased())
        guard let range = text.range(of: prefix + #"[-_. ]?v?\d+(?:\.\d+)?(?![\d.bm])"#, options: .regularExpression) else { return family }
        return family + " " + text[range].dropFirst(family.count).drop(while: { !$0.isNumber })
    }
    var derivation: String {
        let text = lineage
        for (word, label) in [("uncensored", "Uncensored"), ("abliterat", "Abliterated"), ("distill", "Distilled"),
                              ("merge", "Merged"), ("finetune", "Fine-tuned"), ("fine-tun", "Fine-tuned"),
                              ("instruct", "Instruct"), ("-base", "Base")] where text.contains(word) { return label }
        return "Other"
    }
    var containers: [String] {
        let files = (siblings ?? []).map { $0.rfilename.lowercased() }
        var result = [String]()
        if files.contains(where: { $0.hasSuffix(".gguf") }) { result.append("GGUF") }
        if files.contains(where: { $0.hasSuffix(".safetensors") }) { result.append("Safetensors") }
        if marked(["mlx", "mlx-lm"]) { result.append("MLX") }
        if files.contains(where: Self.isLoRA) { result.append("LoRA") }
        return result
    }

    static func isLoRA(_ name: String) -> Bool {
        name.range(of: #"(?i)(?:^|[./_-])(?:lora|adapter)(?:[./_-]|$)"#, options: .regularExpression) != nil
    }

    static func auxiliary(_ path:String) -> Bool {
        let stem = path.lowercased()
        return isLoRA(path) || stem.range(of: #"(?:^|[./_-])(?:mtp|draft|speculator|projector|imatrix|tokenizer|vocab|clip|embedding|encoder|decoder|vae|controlnet|part\d+|\d+-of-\d+)(?:[./_-]|$)"#,options:.regularExpression) != nil
    }
    var formats: [String] {
        Array(Set((siblings ?? []).compactMap { item -> String? in
            guard Self.validFile(item.rfilename), !Self.auxiliary(item.rfilename), !item.rfilename.lowercased().contains("mmproj") else { return nil }
            return LocalModel.quantization(item.rfilename)
        })).sorted()
    }

    static func repositoryID(_ raw: String) -> String? {
        var id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.contains("://") {
            guard let parts = URLComponents(string: id), ModelSource.knows(parts), parts.user == nil, parts.password == nil,
                  parts.query == nil, parts.fragment == nil else { return nil }
            id = String(parts.percentEncodedPath.dropFirst())
            if id.hasSuffix("/") { id.removeLast() }
        }
        let pieces = id.split(separator: "/", omittingEmptySubsequences: false)
        guard pieces.count == 2, pieces.allSatisfy({ component in
            !component.isEmpty && component.utf8.count <= 96 && !component.contains("..") && !component.contains("--")
                && component.range(of: #"^[A-Za-z0-9_](?:[A-Za-z0-9._-]*[A-Za-z0-9_])?\z"#, options: .regularExpression) != nil
        }) else { return nil }
        return id
    }

    static func validFile(_ name: String) -> Bool {
        name.lowercased().hasSuffix(".gguf") && !name.contains("\\") && !name.contains("%")
            && name.rangeOfCharacter(from: .controlCharacters) == nil
            && name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    var variants: [LocalModel] {
        guard Self.repositoryID(id) == id, let sha, sha.range(of: #"^[a-f0-9]{40}\z"#, options: .regularExpression) != nil else { return [] }
        var seen = Set<String>()
        return (siblings ?? []).compactMap { item -> LocalModel? in
            let name = item.rfilename
            guard Self.validFile(name), !Self.auxiliary(name),
                  let meta = item.lfs, meta.size > 0, meta.size < Int64.max - 256_000_000,
                  meta.sha256.range(of: #"^[a-f0-9]{64}\z"#, options: .regularExpression) != nil else { return nil }
            return LocalModel(repo: id, revision: sha, file: name, digest: meta.sha256, size: meta.size,
                architecture: gguf?.architecture ?? "unknown", license: cardData?.license ?? "unknown", context: gguf?.context_length,
                parameterTotal: gguf?.total)
        }.sorted {
            if $0.size != $1.size { return $0.size < $1.size }
            if $0.priority != $1.priority { return $0.priority < $1.priority }
            if ($0.quant == "Q4_K_M") != ($1.quant == "Q4_K_M") { return $0.quant == "Q4_K_M" }
            return $0.file < $1.file
        }.filter { seen.insert($0.digest).inserted }
    }

    static func fetch(_ repo: String, refresh: Bool = false) async throws -> Self {
        try await HubCatalog.shared.repository(repo, refresh: refresh)
    }
}

struct LocalModel:Codable,Sendable,Equatable {
    let repo,revision,file,digest:String
    let size:Int64
    let architecture,license:String
    let context:Int?
    var parameterTotal:Int64? = nil
    /// Where a model came from that is not from the catalogue: a file, or a magnet link.
    var origin:String? = nil
    static let directory = URL.applicationSupportDirectory.appendingPathComponent("LocalModels",isDirectory:true)
    var url:URL { Self.directory.appendingPathComponent(digest+".gguf") }
    var integrityKey:String { "local.integrity."+digest }
    var invalid:Bool { UserDefaults.standard.integer(forKey:integrityKey) < 0 }
    var verified:Bool { UserDefaults.standard.integer(forKey:integrityKey) > 0 }
    var download:URL { ModelSource.current.appendingPathComponent(repo).appendingPathComponent("resolve").appendingPathComponent(revision).appendingPathComponent(file) }
    var name:String { String(repo.split(separator:"/").last ?? "") }
    var quant:String { Self.quantization(file) ?? "Unknown" }
    static func quantization(_ file:String) -> String? {
        let stem = String(file.dropLast(5)).uppercased()
        guard let range = stem.range(of:#"(?:I?Q[0-9][A-Z0-9_]*|BF16|F16|F32)(?=$|[.-])"#,options:.regularExpression) else { return nil }
        return String(stem[range])
    }
    var adapter:Bool { file.lowercased().contains("mmproj") }
    var vision:Self? {
        Self.installed.first { $0.adapter && !$0.invalid && $0.repo == repo && $0.revision == revision && $0.issue == nil && FileManager.default.fileExists(atPath:$0.url.path) }
    }
    var priority:Int { issue != nil ? 3 : adapter ? 2 : quant == "Q4_K_M" ? 0 : 1 }
    static let supportedArchitectures: Set<String> = ["llama","qwen2","qwen3","qwen35","gemma3","phi3","smollm3","qwen2moe","qwen3moe"]
    static let supportedLicenses: Set<String> = ["apache-2.0","mit","bsd-3-clause","cc-by-4.0","cc0-1.0"]
    // The Hub header is repository-wide, not a per-file tensor inventory.
    // Reject implausible bit densities, never infer missing bytes from a name.
    var inconsistentWeight: Bool {
        guard !adapter, let count = parameterTotal, count > 0 else { return false }
        let bits:Double
        switch quant {
        case "BF16","F16": bits = 16
        case "F32": bits = 32
        default:
            guard let digit = quant.first(where: \.isNumber)?.wholeNumberValue else { return false }
            bits = Double(digit)
        }
        let observed = Double(size) * 8 / Double(count)
        return observed < bits * 0.75 || observed > max(bits * 2, 10)
    }
    var issue:String? {
        if HubRepository.auxiliary(file) || inconsistentWeight { return "Unverified GGUF · " + file }
        if adapter && !["qwen35","gemma3"].contains(architecture) { return "Unsupported vision adapter" }
        guard Self.supportedArchitectures.contains(architecture) else { return "Unsupported architecture · " + architecture }
        // Whoever brings a file of their own answers for its licence.
        guard origin != nil || Self.supportedLicenses.contains(license.lowercased()) else { return "License requires review · " + license }
        guard ["Q4_K_M","Q4_K_S","Q4_0","Q4_1","Q5_K_M","Q5_K_S","Q6_K","Q8_0","Q3_K_M","Q2_K","IQ4_XS","IQ4_NL","BF16","F16","F32"].contains(quant) else { return "Unsupported quantization" }
        return nil
    }
    func estimate(_ d:DeviceProfile)->Int64 {
        max(d.estimate(size),report?.memoryDelta ?? 0)
    }
    func grade(_ d:DeviceProfile,installed:Bool)->String {
        guard issue == nil else { return "Incompatible" }
        let decision = ExtendedMemory.assess(size:size,architecture:architecture,url:installed ? url : nil,profile:d)
        if decision.route == .assisted && !adapter {
            guard installed, verified, let report, report.machine == d.hardware,
                  report.storageMetrics?.route == .assisted else { return "Unverified" }
            return report.tokens > 0 && report.truncated != true && report.thermal != "Critical" &&
                report.thermal != "Serious" ? "Compatible" : "Limited"
        }
        guard estimate(d) < d.physical else { return "Incompatible" }
        guard decision.route == .native else { return "Limited" }
        if report?.storageMetrics?.route == .assisted { return "Unverified" }
        guard d.fits(size),d.available == 0 || estimate(d) < d.available,d.thermal.rawValue < 2,installed || d.storage > size + 256_000_000 else { return "Limited" }
        guard let report, report.machine == d.hardware else { return "Unverified" }
        guard report.thermal != "Critical",report.thermal != "Serious" else { return "Limited" }
        guard report.speed != nil else { return "Compatible" }
        return estimate(d) < d.physical/3 && d.thermal == .nominal ? "Recommended" : "Compatible"
    }
    var report:LocalRun? {
        guard let data = UserDefaults.standard.data(forKey:"bench."+digest) else { return nil }
        return try? JSONDecoder().decode(LocalRun.self,from:data)
    }
    func record(_ run:LocalRun) {
        UserDefaults.standard.set(try? JSONEncoder().encode(run),forKey:"bench."+digest)
    }
    static var enabled:Bool { UserDefaults.standard.bool(forKey:"independentLocalMode") }
    // Retain the existing on-disk schema, URLs, selection and integrity keys.
    // Content hashes identify downloads. A changed revision with a new hash
    // must not evict a user's previous working model.
    static func uniqueInstallations(_ records: [Self]) -> [Self] {
        var seen = Set<String>()
        return records.filter { seen.insert($0.digest).inserted }
    }

    static var installed:[Self] {
        get {
            guard let data = UserDefaults.standard.data(forKey: "local.models"),
                  let models = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
            return uniqueInstallations(models)
        }
        set {
            guard let data = try? JSONEncoder().encode(uniqueInstallations(newValue)) else { return }
            UserDefaults.standard.set(data, forKey: "local.models")
        }
    }
    static var selected:Self? {
        get {
            guard let key = UserDefaults.standard.string(forKey:"local.selected") else { return nil }
            return installed.first { $0.digest == key && !$0.invalid && !$0.adapter && $0.issue == nil && FileManager.default.fileExists(atPath:$0.url.path) }
        }
        set {
            UserDefaults.standard.set(newValue?.digest,forKey:"local.selected")
            Task(priority:.utility) { await LocalEngine.shared.prepareSelection() }
        }
    }
    func verify(_ file:URL) throws {
        guard try file.resourceValues(forKeys:[.fileSizeKey]).fileSize == Int(size) else { throw LocalFailure("Incomplete download.") }
        let handle = try FileHandle(forReadingFrom:file)
        defer { try? handle.close() }
        guard try handle.read(upToCount:4) == Data("GGUF".utf8) else { throw LocalFailure("Not a GGUF file.") }
        try handle.seek(toOffset:0)
        var hash = SHA256()
        while let block = try handle.read(upToCount:1<<20), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data:block)
        }
        guard hash.finalize().map({String(format:"%02x",$0)}).joined() == digest else { throw LocalFailure("Checksum mismatch. Download again.") }
    }
}

/// Only successive URLSession byte counts contribute to throughput. In particular,
/// bytes already on disk at resume time aren't part of the first sample.
struct ModelTransferRate {
    static let freshness: Duration = .seconds(5)
    private var baseline: (bytes: Int64, time: ContinuousClock.Instant)?
    private var latest: Int64 = 0
    private(set) var bytesPerSecond: Double?

    func remainingSeconds(size: Int64) -> TimeInterval? {
        guard let bytesPerSecond, size > latest else { return nil }
        return Double(size - latest) / bytesPerSecond
    }

    /// Returns true when the displayed rate needs refreshing.
    mutating func sample(bytes: Int64, at now: ContinuousClock.Instant = .now) -> Bool {
        let hadRate = bytesPerSecond != nil
        guard let baseline, bytes >= latest, now >= baseline.time,
              now - baseline.time < Self.freshness else {
            self = Self()
            if bytes >= 0 {
                self.baseline = (bytes, now)
                latest = bytes
            }
            return hadRate
        }
        latest = bytes
        let elapsed = now - baseline.time
        guard elapsed >= .seconds(1), bytes > baseline.bytes else { return false }
        let parts = elapsed.components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        bytesPerSecond = Double(bytes - baseline.bytes) / seconds
        self.baseline = (bytes, now)
        return true
    }
}

struct ModelDownloadReceipt: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let repo, file, revision, digest: String
    let size: Int64
    let completedAt: Date
    let previousDigest, previousRevision: String?

    private static let key = "local.downloadReceipts"
    private static let limit = 20

    static func recent(in defaults: UserDefaults = .standard) -> [Self] {
        guard let data = defaults.data(forKey: key),
              let history = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        return Array(history.prefix(limit))
    }

    static func record(_ model: LocalModel, installed: [LocalModel], in defaults: UserDefaults = .standard) {
        let previous = installed.contains { $0.digest == model.digest } ? nil : installed.last {
            $0.repo == model.repo && $0.file == model.file
        }
        let receipt = Self(id: UUID(), repo: model.repo, file: model.file, revision: model.revision,
                           digest: model.digest, size: model.size, completedAt: Date(),
                           previousDigest: previous?.digest, previousRevision: previous?.revision)
        let history = [receipt] + recent(in: defaults).prefix(limit - 1)
        if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: key) }
    }
}

// MARK: - Parallel Multi-Thread Range Transfer State (16 Concurrent Streams Default)

private struct TransferChunk: Codable, Sendable {
    let index: Int
    let start: Int64
    let end: Int64
    var written: Int64

    var length: Int64 { max(0, end - start + 1) }
    var remaining: Int64 { max(0, length - written) }
    var currentOffset: Int64 { start + written }
    var isComplete: Bool { written >= length }
}

private struct TransferManifest: Codable, Sendable {
    let digest: String
    let totalSize: Int64
    var chunks: [TransferChunk]

    var totalWritten: Int64 {
        chunks.reduce(0) { $0 + $1.written }
    }

    static func create(digest: String, totalSize: Int64, threads: Int) -> Self {
        let count = max(1, min(threads, Int(totalSize / 1_048_576)))
        let base = totalSize / Int64(count)
        let rem = totalSize % Int64(count)
        var list = [TransferChunk]()
        list.reserveCapacity(count)
        var cursor: Int64 = 0
        for i in 0..<count {
            let len = base + (Int64(i) < rem ? 1 : 0)
            let end = cursor + len - 1
            list.append(TransferChunk(index: i, start: cursor, end: end, written: 0))
            cursor = end + 1
        }
        return Self(digest: digest, totalSize: totalSize, chunks: list)
    }
}

private actor ParallelTransferCoordinator {
    private var manifest: TransferManifest
    private let manifestURL: URL
    private var lastSavedAt: ContinuousClock.Instant = .now
    private var lastReportedAt: ContinuousClock.Instant = .now
    private let onProgress: @Sendable (Int64, Double) -> Void

    init(manifest: TransferManifest, manifestURL: URL, onProgress: @escaping @Sendable (Int64, Double) -> Void) {
        self.manifest = manifest
        self.manifestURL = manifestURL
        self.onProgress = onProgress
    }

    func record(chunkIndex: Int, delta: Int64) {
        guard chunkIndex >= 0, chunkIndex < manifest.chunks.count else { return }
        manifest.chunks[chunkIndex].written = min(
            manifest.chunks[chunkIndex].length,
            manifest.chunks[chunkIndex].written + delta
        )
        let now = ContinuousClock.now
        if now - lastReportedAt >= .milliseconds(90) {
            lastReportedAt = now
            let written = manifest.totalWritten
            let fraction = manifest.totalSize > 0 ? Double(written) / Double(manifest.totalSize) : 0
            onProgress(written, min(1, max(0, fraction)))
        }
        if now - lastSavedAt >= .seconds(1.5) {
            lastSavedAt = now
            persist()
        }
    }

    func persist() {
        if let data = try? JSONEncoder().encode(manifest) {
            try? data.write(to: manifestURL, options: .atomic)
        }
    }

    func snapshot() -> TransferManifest { manifest }
}

@MainActor final class ModelTransfers:NSObject,URLSessionDownloadDelegate {
    static let shared = ModelTransfers()
    static let identifier = "xythera.chat.models.v1"
    static let changed = Notification.Name("local.transfer")
    /// Default concurrent HTTP range worker threads for high-speed model downloads.
    static let defaultThreadCount = 16

    var completion:(()->Void)?
    private var active:URLSessionDownloadTask?
    private var parallelTask: Task<Void, Never>?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var pausing = false
    private var rate = ModelTransferRate()
    private var rateExpiration: Task<Void, Never>?
    private(set) var activeThreads: Int = 0
    private(set) var downloadedBytes: Int64 = 0

    var bytesPerSecond: Double? { rate.bytesPerSecond }
    var remainingSeconds: TimeInterval? { record.flatMap { rate.remainingSeconds(size: $0.size) } }
    var recentDownloads: [ModelDownloadReceipt] { ModelDownloadReceipt.recent() }
    var canPause: Bool { (active != nil || parallelTask != nil) && !pausing && !reconnecting }
    var canResume: Bool {
        guard record != nil, !running else { return false }
        if let manifest = loadParallelManifest(), manifest.digest == record?.digest, manifest.totalWritten > 0,
           FileManager.default.fileExists(atPath: parallelPartURL.path) {
            return true
        }
        if let size = try? partial.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 {
            return true
        }
        return false
    }
    private var record:LocalModel? {
        didSet { UserDefaults.standard.set(record.flatMap{try? JSONEncoder().encode($0)},forKey:"local.transfer") }
    }
    var current:LocalModel? { record }
    private(set) var progress:Double = 0
    private(set) var verifying = false
    private(set) var error:String?
    private var reconnecting = false
    var running:Bool { active != nil || parallelTask != nil || verifying || reconnecting }

    private lazy var session:URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier:Self.identifier)
        config.sessionSendsLaunchEvents = true
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.isDiscretionary = false
        return URLSession(configuration:config,delegate:self,delegateQueue:.main)
    }()

    private lazy var parallelSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = Self.defaultThreadCount
        config.timeoutIntervalForRequest = 35
        config.timeoutIntervalForResource = 60 * 60 * 6
        config.waitsForConnectivity = true
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return .guarded(config)
    }()

    private var partial:URL { LocalModel.directory.appendingPathComponent("resume") }
    private var staged:URL { LocalModel.directory.appendingPathComponent("verifying") }
    private var parallelPartURL: URL { LocalModel.directory.appendingPathComponent("transfer.part") }
    private var parallelManifestURL: URL { LocalModel.directory.appendingPathComponent("transfer.chunks.json") }
    private static let resumeProgressKey = "local.transfer.resumeProgress"

    private func loadParallelManifest() -> TransferManifest? {
        guard let data = try? Data(contentsOf: parallelManifestURL) else { return nil }
        return try? JSONDecoder().decode(TransferManifest.self, from: data)
    }

    private func clearParallelFiles() {
        try? FileManager.default.removeItem(at: parallelPartURL)
        try? FileManager.default.removeItem(at: parallelManifestURL)
    }

    private func endBackgroundProtection() {
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }

    // URLSession owns the opaque resume data. A display checkpoint is only
    // meaningful while the matching resume file exists.
    private func saveResumeData(_ data: Data?) {
        guard let data, !data.isEmpty else {
            clearResumeData()
            progress = 0
            return
        }
        do {
            try data.write(to: partial, options: .atomic)
            UserDefaults.standard.set(progress, forKey: Self.resumeProgressKey)
        } catch {
            clearResumeData()
            progress = 0
            self.error = error.localizedDescription
        }
    }

    private func clearResumeData() {
        try? FileManager.default.removeItem(at: partial)
        UserDefaults.standard.removeObject(forKey: Self.resumeProgressKey)
    }

    private override init() {
        record = try? JSONDecoder().decode(LocalModel.self,from:UserDefaults.standard.data(forKey:"local.transfer") ?? Data())
        super.init()
        do {
            var dir = LocalModel.directory
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            var options = URLResourceValues()
            options.isExcludedFromBackup = true
            try dir.setResourceValues(options)
        } catch { self.error = error.localizedDescription }
        if let record, let manifest = loadParallelManifest(), manifest.digest == record.digest,
           manifest.totalSize == record.size, FileManager.default.fileExists(atPath: parallelPartURL.path) {
            downloadedBytes = manifest.totalWritten
            progress = record.size > 0 ? min(1, max(0, Double(manifest.totalWritten) / Double(record.size))) : 0
        } else if canResume {
            let saved = UserDefaults.standard.double(forKey: Self.resumeProgressKey)
            if (0...1).contains(saved) { progress = saved }
        }
        if record != nil { reconnect() }
    }
    func reconnect() {
        guard !reconnecting else { return }
        reconnecting = true
        session.getAllTasks { tasks in
            Task { @MainActor in
                self.reconnecting = false
                if !self.verifying, let model = self.record {
                    let matches = tasks.filter { $0.taskDescription == model.digest && $0.state != .completed && $0.state != .canceling }
                    if self.active == nil, let task = matches.first as? URLSessionDownloadTask {
                        self.active = task
                        let received = task.countOfBytesReceived
                        if received > 0, received <= model.size {
                            self.progress = Double(received) / Double(model.size)
                        }
                    }
                    for duplicate in matches where duplicate !== self.active { duplicate.cancel() }
                    if self.active == nil && FileManager.default.fileExists(atPath:self.staged.path) { self.verify(model) }
                }
                self.notify()
            }
        }
    }
    func notify() { NotificationCenter.default.post(name:Self.changed,object:nil) }

    private func resetRate() {
        rateExpiration?.cancel()
        rateExpiration = nil
        rate = ModelTransferRate()
    }

    private func updateRate(_ bytes: Int64) -> Bool {
        guard rate.sample(bytes: bytes) else { return false }
        rateExpiration?.cancel()
        if rate.bytesPerSecond != nil {
            rateExpiration = Task { [weak self] in
                try? await Task.sleep(for: ModelTransferRate.freshness)
                guard !Task.isCancelled else { return }
                self?.resetRate()
                self?.notify()
            }
        }
        return true
    }

    func start(_ model:LocalModel) {
        guard !running, model.issue == nil, record == nil || record?.digest == model.digest,
              HubRepository.repositoryID(model.repo) == model.repo, HubRepository.validFile(model.file),
              model.revision.range(of: #"^[a-f0-9]{40}\z"#, options: .regularExpression) != nil,
              model.digest.range(of: #"^[a-f0-9]{64}\z"#, options: .regularExpression) != nil,
              model.size > 0, model.size < Int64.max - 256_000_000 else { return }
        if model.verified, LocalModel.installed.contains(where: { $0.digest == model.digest }),
           let size = try? model.url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == model.size {
            if record?.digest == model.digest { discard() }
            return
        }
        resetRate()
        if record == nil {
            clearResumeData()
            clearParallelFiles()
        }
        record = model
        let existingPartSize = (try? parallelPartURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let requiredFree = max(0, model.size - existingPartSize) + 256_000_000
        guard DeviceProfile().storage > requiredFree else {
            error = L10n.string("common.local.not_enough_storage", table: .common)
            notify()
            return
        }
        error = nil

        // If a legacy single-stream URLSession resume file exists (and no parallel manifest), resume it cleanly.
        if loadParallelManifest() == nil, let data = try? Data(contentsOf: partial), !data.isEmpty {
            startSingleStream(model, resumeData: data)
            return
        }

        // Default: high-speed 16-thread parallel ranged chunked download for files >= 4 MB.
        if model.size >= 4_194_304 {
            startParallel(model, threads: Self.defaultThreadCount)
        } else {
            startSingleStream(model, resumeData: nil)
        }
    }

    private func startSingleStream(_ model: LocalModel, resumeData: Data?) {
        activeThreads = 1
        if let resumeData {
            active = session.downloadTask(withResumeData: resumeData)
        } else {
            progress = 0
            downloadedBytes = 0
            active = session.downloadTask(with: model.download)
        }
        clearResumeData()
        active?.taskDescription = model.digest
        active?.resume()
        notify()
    }

    private func startParallel(_ model: LocalModel, threads: Int) {
        let partURL = parallelPartURL
        let manifestURL = parallelManifestURL
        let stagedURL = staged
        let session = parallelSession

        var initialManifest: TransferManifest
        if let existing = loadParallelManifest(),
           existing.digest == model.digest,
           existing.totalSize == model.size,
           FileManager.default.fileExists(atPath: partURL.path) {
            initialManifest = existing
        } else {
            clearParallelFiles()
            initialManifest = TransferManifest.create(digest: model.digest, totalSize: model.size, threads: threads)
            if let data = try? JSONEncoder().encode(initialManifest) {
                try? data.write(to: manifestURL, options: .atomic)
            }
        }

        downloadedBytes = initialManifest.totalWritten
        progress = model.size > 0 ? min(1, max(0, Double(initialManifest.totalWritten) / Double(model.size))) : 0
        activeThreads = initialManifest.chunks.count

        endBackgroundProtection()
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "ModelParallelDownload") { [weak self] in
            Task { @MainActor in
                self?.pause()
            }
        }

        let coordinator = ParallelTransferCoordinator(manifest: initialManifest, manifestURL: manifestURL) { [weak self] written, fraction in
            Task { @MainActor [weak self] in
                guard let self, self.record?.digest == model.digest, self.parallelTask != nil, !self.pausing else { return }
                self.downloadedBytes = written
                let refreshed = self.updateRate(written)
                if refreshed || abs(fraction - self.progress) >= 0.005 || fraction >= 1 {
                    self.progress = fraction
                    self.notify()
                }
            }
        }

        parallelTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                // 1. Probe Range support and resolve final CDN URL once for all 16 threads.
                var probeReq = URLRequest(url: model.download)
                probeReq.setValue("bytes=0-0", forHTTPHeaderField: "Range")
                let (_, probeResp) = try await session.data(for: probeReq)
                try Task.checkCancellation()
                guard let http = probeResp as? HTTPURLResponse, http.statusCode == 206, let resolvedURL = http.url else {
                    await MainActor.run { [weak self] in
                        guard let self, self.record?.digest == model.digest else { return }
                        self.parallelTask = nil
                        self.endBackgroundProtection()
                        self.clearParallelFiles()
                        self.startSingleStream(model, resumeData: nil)
                    }
                    return
                }

                // 2. Open and pre-allocate staging part file for lock-free positional pwrite across 16 threads.
                let fd = Darwin.open(partURL.path, O_RDWR | O_CREAT, S_IRUSR | S_IWUSR)
                guard fd >= 0 else { throw LocalFailure("Unable to open local transfer file.") }
                defer { Darwin.close(fd) }
                if ftruncate(fd, off_t(model.size)) != 0 {
                    throw LocalFailure("Unable to allocate local transfer space.")
                }

                // 3. Download all 16 byte ranges concurrently.
                let plan = await coordinator.snapshot()
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for chunk in plan.chunks where !chunk.isComplete {
                        group.addTask {
                            try await Self.downloadChunk(
                                fd: fd,
                                url: resolvedURL,
                                initialChunk: chunk,
                                session: session,
                                coordinator: coordinator
                            )
                        }
                    }
                    try await group.waitForAll()
                }

                try Task.checkCancellation()
                await coordinator.persist()

                // 4. Move completed file atomically to staging and verify SHA-256.
                try? FileManager.default.removeItem(at: stagedURL)
                try FileManager.default.moveItem(at: partURL, to: stagedURL)
                try? FileManager.default.removeItem(at: manifestURL)

                await MainActor.run { [weak self] in
                    guard let self, self.record?.digest == model.digest else { return }
                    self.parallelTask = nil
                    self.activeThreads = 0
                    self.endBackgroundProtection()
                    self.verify(model)
                }
            } catch is CancellationError {
                await coordinator.persist()
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.parallelTask = nil
                    self.activeThreads = 0
                    self.pausing = false
                    self.endBackgroundProtection()
                    self.notify()
                }
            } catch {
                await coordinator.persist()
                await MainActor.run { [weak self] in
                    guard let self, self.record?.digest == model.digest else { return }
                    self.parallelTask = nil
                    self.activeThreads = 0
                    self.pausing = false
                    self.resetRate()
                    self.endBackgroundProtection()
                    self.error = error.localizedDescription
                    self.notify()
                }
            }
        }
        notify()
    }

    private nonisolated static func downloadChunk(
        fd: Int32,
        url: URL,
        initialChunk: TransferChunk,
        session: URLSession,
        coordinator: ParallelTransferCoordinator
    ) async throws {
        var written = initialChunk.written
        let maxAttempts = 4
        var attempt = 0

        while written < initialChunk.length {
            try Task.checkCancellation()
            let startOffset = initialChunk.start + written
            var req = URLRequest(url: url)
            req.setValue("bytes=\(startOffset)-\(initialChunk.end)", forHTTPHeaderField: "Range")

            do {
                let bytesAdded = try await streamRangeToDisk(
                    fd: fd,
                    request: req,
                    startOffset: startOffset,
                    expectedRemaining: initialChunk.length - written,
                    chunkIndex: initialChunk.index,
                    session: session,
                    coordinator: coordinator
                )
                written += bytesAdded
                attempt = 0
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                attempt += 1
                if attempt >= maxAttempts { throw error }
                try await Task.sleep(for: .milliseconds(450 * attempt * attempt))
            }
        }
    }

    /// Streams a byte range straight from URLSessionDataTask kernel buffers into POSIX `pwrite` with zero per-byte overhead.
    private nonisolated static func streamRangeToDisk(
        fd: Int32,
        request: URLRequest,
        startOffset: Int64,
        expectedRemaining: Int64,
        chunkIndex: Int,
        session: URLSession,
        coordinator: ParallelTransferCoordinator
    ) async throws -> Int64 {
        final class RangeStreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
            let fd: Int32
            let chunkIndex: Int
            let expectedRemaining: Int64
            let coordinator: ParallelTransferCoordinator
            var writeCursor: Int64
            var writtenTotal: Int64 = 0
            var pendingReport: Int64 = 0
            var streamError: Error?
            var continuation: CheckedContinuation<Int64, Error>?

            init(fd: Int32, startOffset: Int64, expectedRemaining: Int64, chunkIndex: Int, coordinator: ParallelTransferCoordinator) {
                self.fd = fd
                self.writeCursor = startOffset
                self.expectedRemaining = expectedRemaining
                self.chunkIndex = chunkIndex
                self.coordinator = coordinator
            }

            func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
                guard let http = response as? HTTPURLResponse,
                      http.statusCode == 206 || (http.statusCode == 200 && writeCursor == 0) else {
                    streamError = URLError(.badServerResponse)
                    completionHandler(.cancel)
                    return
                }
                completionHandler(.allow)
            }

            func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
                guard streamError == nil, !data.isEmpty else { return }
                let allowed = Int(min(Int64(data.count), max(0, expectedRemaining - writtenTotal)))
                guard allowed > 0 else { return }
                do {
                    try data.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        var offsetInBuf = 0
                        while offsetInBuf < allowed {
                            let n = Darwin.pwrite(fd, base.advanced(by: offsetInBuf), allowed - offsetInBuf, off_t(writeCursor + Int64(offsetInBuf)))
                            if n < 0 {
                                if errno == EINTR { continue }
                                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                            }
                            offsetInBuf += n
                        }
                    }
                    writeCursor += Int64(allowed)
                    writtenTotal += Int64(allowed)
                    pendingReport += Int64(allowed)
                    if pendingReport >= 131_072 {
                        let delta = pendingReport
                        pendingReport = 0
                        let coord = coordinator
                        let idx = chunkIndex
                        Task.detached(priority: .utility) { await coord.record(chunkIndex: idx, delta: delta) }
                    }
                } catch {
                    streamError = error
                    dataTask.cancel()
                }
            }

            func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
                if pendingReport > 0 {
                    let delta = pendingReport
                    pendingReport = 0
                    let coord = coordinator
                    let idx = chunkIndex
                    Task.detached(priority: .utility) { await coord.record(chunkIndex: idx, delta: delta) }
                }
                guard let cont = continuation else { return }
                continuation = nil
                if let streamError {
                    cont.resume(throwing: streamError)
                } else if let error {
                    if (error as NSError).code == NSURLErrorCancelled {
                        cont.resume(throwing: CancellationError())
                    } else {
                        cont.resume(throwing: error)
                    }
                } else {
                    cont.resume(returning: writtenTotal)
                }
            }
        }

        let delegate = RangeStreamDelegate(
            fd: fd,
            startOffset: startOffset,
            expectedRemaining: expectedRemaining,
            chunkIndex: chunkIndex,
            coordinator: coordinator
        )
        let task = session.dataTask(with: request)
        task.delegate = delegate

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                delegate.continuation = cont
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func pause() {
        guard canPause else { return }
        if let pTask = parallelTask {
            pausing = true
            resetRate()
            notify()
            pTask.cancel()
            return
        }
        guard let task = active else { return }
        pausing = true
        resetRate()
        notify()
        task.cancel { data in
            Task { @MainActor in
                guard self.active === task else { return }
                self.saveResumeData(data)
                self.pausing = false
                self.active = nil
                self.activeThreads = 0
                self.notify()
            }
        }
    }

    func discard() {
        guard !verifying, !reconnecting else { return }
        parallelTask?.cancel()
        parallelTask = nil
        active?.cancel()
        active = nil
        activeThreads = 0
        downloadedBytes = 0
        pausing = false
        endBackgroundProtection()
        resetRate()
        record = nil
        error = nil
        progress = 0
        clearResumeData()
        clearParallelFiles()
        notify()
    }
    // Background delegates can arrive before getAllTasks returns. Bind the first
    // matching task and ignore late callbacks from cancelled attempts.
    private func model(for task: URLSessionTask) -> LocalModel? {
        guard !verifying, !pausing, let record, task.taskDescription == record.digest else { return nil }
        if active == nil, reconnecting { active = task as? URLSessionDownloadTask }
        return active === task ? record : nil
    }

    nonisolated func urlSession(_ session:URLSession,didReceive challenge:URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition,URLCredential?) { await GuardedLine.answer(challenge) }
    nonisolated func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest) async -> URLRequest? { GuardedLine.follow(request) }
    nonisolated func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
        MainActor.assumeIsolated {
            guard model(for: task) != nil else { return }
            resetRate()
            notify()
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didResumeAtOffset fileOffset: Int64, expectedTotalBytes: Int64) {
        MainActor.assumeIsolated {
            guard let model = model(for: downloadTask) else { return }
            resetRate()
            progress = (0...model.size).contains(fileOffset) ? Double(fileOffset) / Double(model.size) : 0
            notify()
        }
    }

    nonisolated func urlSession(_ session:URLSession,downloadTask:URLSessionDownloadTask,didWriteData bytesWritten:Int64,totalBytesWritten:Int64,totalBytesExpectedToWrite:Int64) {
        MainActor.assumeIsolated {
            guard let model = model(for: downloadTask) else { return }
            if totalBytesWritten < 0 || totalBytesWritten > model.size {
                downloadTask.cancel()
                active = nil
                resetRate()
                progress = 0
                error = L10n.string("common.local.unexpected_download_size", table: .common)
                notify()
                return
            }
            let fraction = Double(totalBytesWritten)/Double(model.size)
            let refreshed = updateRate(totalBytesWritten)
            if refreshed || abs(fraction-progress) >= 0.01 || fraction == 1 { progress = fraction; notify() }
        }
    }
    nonisolated func urlSession(_ session:URLSession,downloadTask:URLSessionDownloadTask,didFinishDownloadingTo location:URL) {
        MainActor.assumeIsolated {
            guard let model = model(for: downloadTask) else { return }
            active = nil
            resetRate()
            do {
                guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200 || response.statusCode == 206 else { throw URLError(.badServerResponse) }
                try FileManager.default.moveItem(at:location,to:staged)
                verify(model)
            } catch { progress = 0; self.error = error.localizedDescription; notify() }
        }
    }
    private func verify(_ model:LocalModel) {
        resetRate()
        progress = 1
        verifying = true
        notify()
        let file = staged
        Task {
            defer { verifying = false; notify(); finishEvents() }
            do {
                try await Task.detached(priority:.utility) { try model.verify(file) }.value
                if FileManager.default.fileExists(atPath:model.url.path) {
                    _ = try FileManager.default.replaceItemAt(model.url,withItemAt:file)
                } else { try FileManager.default.moveItem(at:file,to:model.url) }
                UserDefaults.standard.set(1,forKey:model.integrityKey)
                let installed = LocalModel.installed
                LocalModel.installed = installed.filter{$0.digest != model.digest} + [model]
                ModelDownloadReceipt.record(model, installed: installed)
                record = nil
                progress = 0
                TouchFeedback.shared.play(.confirm)
            } catch {
                try? FileManager.default.removeItem(at:file)
                progress = 0
                self.error = error.localizedDescription
            }
        }
    }
    nonisolated func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        guard let error else { return }
        MainActor.assumeIsolated {
            guard model(for: task) != nil else { return }
            active = nil
            resetRate()
            saveResumeData((error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data)
            self.error = error.localizedDescription
            notify()
        }
    }
    private var delivered = false
    private func finishEvents() {
        guard delivered,!verifying, let completion else { return }
        delivered = false
        self.completion = nil
        completion()
    }
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session:URLSession) {
        MainActor.assumeIsolated { delivered = true; finishEvents() }
    }
}
