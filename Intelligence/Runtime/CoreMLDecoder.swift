import Foundation
import CoreML
import CryptoKit
import os

enum CoreMLDecoderError: Error {
    case invalidPackage, incompatibleModel, invalidPosition, invalidPrediction, previousVersionUnavailable
    case insufficientMemory
}

/// One explicitly imported ML Program, paired with a verified tokenizer/template by SHA-256.
/// Manifest hashes detect corruption. They do not authenticate the publisher.
struct CoreMLArtifact: Sendable {
    private struct Manifest: Decodable, Sendable {
        let schema, context, batch, vocabSize, layers, kvHeads, headDim: Int
        let gguf, architecture, precision: String
        let files: [String:String]
    }

    private struct Versions: Codable {
        let current: String
        let previous: String?
    }

    private static let files: Set<String> = [
        "Decoder.mlpackage/Manifest.json",
        "Decoder.mlpackage/Data/com.apple.CoreML/model.mlmodel",
        "Decoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin"
    ]
    private static var fileManager: FileManager { .default }
    private static let mutation = NSLock()
    // Do not hold a lock over network, hashing, or compilation. A mutation
    // supersedes unfinished work for the same model, including a first download
    // whose GGUF was removed before any package had been installed.
    private static let revisions = OSAllocatedUnfairLock(initialState: [String: UInt64]())
    private static func revision(_ digest: String) -> UInt64 {
        revisions.withLock { $0[digest] ?? 0 }
    }
    private static func didChange(_ digest: String) {
        revisions.withLock { $0[digest, default: 0] &+= 1 }
    }
    private let manifest: Manifest
    let id: String
    let bytes: Int64
    var context: Int { manifest.context }
    var batch: Int { manifest.batch }
    var vocabSize: Int { manifest.vocabSize }
    var stateBytes: Int64 { Int64(manifest.layers * manifest.kvHeads * context * manifest.headDim) * 4 }
    var compiled: Bool { Self.fileManager.fileExists(atPath: compiledURL.path) }
    var hasPrevious: Bool { Self.versions(for: manifest.gguf)?.previous != nil }

    private static func valid(_ digest: String) -> Bool {
        digest.utf8.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func base(_ digest: String) -> URL {
        URL.applicationSupportDirectory.appending(path: "LocalModels/CoreML").appending(path: digest)
    }
    private static func cache(_ digest: String) -> URL {
        URL.cachesDirectory.appending(path: "VeloxityCoreML").appending(path: digest)
    }
    private var directory: URL { Self.base(manifest.gguf).appending(path: id) }
    private var compiledURL: URL {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return Self.cache(manifest.gguf).appending(path: id)
            .appending(path: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion).mlmodelc")
    }
    private static func versions(for digest: String) -> Versions? {
        guard valid(digest), let data = try? Data(contentsOf: base(digest).appending(path: "versions.json")),
              let pair = try? JSONDecoder().decode(Versions.self, from: data), valid(pair.current),
              pair.previous.map(valid) ?? true else { return nil }
        return pair
    }
    private static func parse(_ data: Data, for digest: String) throws -> Manifest {
        let m = try JSONDecoder().decode(Manifest.self, from: data)
        guard m.schema == 1, valid(digest), m.gguf == digest,
              ["llama","qwen2","qwen3"].contains(m.architecture), m.precision == "fp16",
              (512...131072).contains(m.context), (2...min(m.context,1024)).contains(m.batch),
              (2...1_048_576).contains(m.vocabSize), (1...256).contains(m.layers),
              (1...256).contains(m.kvHeads), (2...1024).contains(m.headDim),
              Set(m.files.keys) == files, m.files.values.allSatisfy(valid) else {
            throw CoreMLDecoderError.invalidPackage
        }
        return m
    }
    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
    private static func limit(for path: String) -> Int64 {
        if path.hasSuffix(".bin") { return 32 << 30 }
        return path.hasSuffix(".json") ? 1 << 20 : 128 << 20
    }
    private static func checkedSize(_ url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= limit(for: url.lastPathComponent) else {
            throw CoreMLDecoderError.invalidPackage
        }
        return Int64(size)
    }
    private static func read(_ root: URL, for digest: String) throws -> Self {
        let url = root.appending(path: "manifest.json")
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw CoreMLDecoderError.invalidPackage
        }
        var total = try checkedSize(url)
        let data = try Data(contentsOf: url)
        let m = try parse(data, for: digest)
        for path in files {
            total += try checkedSize(root.appending(path: path))
        }
        return Self(manifest: m, id: hex(SHA256.hash(data: data)), bytes: total)
    }
    static func installed(for digest: String) -> Self? {
        guard let version = versions(for: digest)?.current,
              let item = try? read(base(digest).appending(path: version), for: digest),
              version == item.id else { return nil }
        return item
    }

    /// Hash only on import or cold compilation. A token step performs no filesystem I/O.
    private func verifyFiles(in root: URL) throws {
        for (file, expected) in manifest.files {
            let handle = try FileHandle(forReadingFrom: root.appending(path: file))
            defer { try? handle.close() }
            var hasher = SHA256()
            while let block = try handle.read(upToCount: 1 << 20), !block.isEmpty {
                try Task.checkCancellation()
                hasher.update(data: block)
            }
            guard Self.hex(hasher.finalize()) == expected else { throw CoreMLDecoderError.invalidPackage }
        }
        struct Package: Decodable {
            struct Item: Decodable { let path: String }
            let rootModelIdentifier: String
            let itemInfoEntries: [String:Item]
        }
        let data = try Data(contentsOf: root.appending(path: "Decoder.mlpackage/Manifest.json"))
        let p = try JSONDecoder().decode(Package.self, from: data)
        guard p.itemInfoEntries.count == 2,
              p.itemInfoEntries[p.rootModelIdentifier]?.path == "com.apple.CoreML/model.mlmodel",
              p.itemInfoEntries.values.contains(where: { $0.path == "com.apple.CoreML/weights" }) else {
            throw CoreMLDecoderError.invalidPackage
        }
    }

    @discardableResult static func install(from directory: URL, for digest: String) async throws -> Self {
        try installFiles(from: directory, for: digest, expected: revision(digest), downloadPin: nil)
    }

    private static func installFiles(from directory: URL, for digest: String,
                                     expected: UInt64, downloadPin: String?) throws -> Self {
        guard directory.isFileURL, valid(digest) else { throw CoreMLDecoderError.invalidPackage }
        guard expected == revision(digest) else { throw CancellationError() }
        let item = try read(directory, for: digest)
        guard downloadPin == nil || item.id == downloadPin else { throw CoreMLDecoderError.invalidPackage }
        let root = base(digest)
        let staging = root.appending(path: UUID().uuidString)
        defer { try? fileManager.removeItem(at: staging) }
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        var excluded = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try excluded.setResourceValues(values)
        // Copy only known files. Reject symlinks throughout the source tree.
        for path in files.union(["manifest.json"]) {
            try Task.checkCancellation()
            var source = directory
            for part in path.split(separator: "/") {
                source.append(path: String(part))
                guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    throw CoreMLDecoderError.invalidPackage
                }
            }
            let destination = staging.appending(path: path)
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if downloadPin != nil {
                // Already private temporary downloads. Avoid duplicating the weight file.
                try fileManager.moveItem(at: source, to: destination)
            } else {
                try fileManager.copyItem(at: source, to: destination)
            }
        }
        guard try read(staging, for: digest).id == item.id else { throw CoreMLDecoderError.invalidPackage }
        try item.verifyFiles(in: staging)
        let existing = fileManager.fileExists(atPath: item.directory.path)
        if existing {
            guard try read(item.directory, for: digest).id == item.id else { throw CoreMLDecoderError.invalidPackage }
            try item.verifyFiles(in: item.directory)
        }
        try mutation.withLock {
            try Task.checkCancellation()
            guard expected == revision(digest) else { throw CancellationError() }
            let old = versions(for: digest)
            if !existing {
                try fileManager.moveItem(at: staging, to: item.directory)
            }
            if old?.current == item.id { return }
            do {
                try JSONEncoder().encode(Versions(current: item.id, previous: old?.current))
                    .write(to: root.appending(path: "versions.json"), options: .atomic)
            } catch {
                if !existing { try? fileManager.removeItem(at: item.directory) }
                throw error
            }
            didChange(digest)
            if let stale = old?.previous, stale != item.id, stale != old?.current {
                try? fileManager.removeItem(at: root.appending(path: stale))
                try? fileManager.removeItem(at: cache(digest).appending(path: stale))
            }
        }
        return item
    }

    static func remove(for digest: String) throws {
        guard valid(digest) else { throw CoreMLDecoderError.invalidPackage }
        try mutation.withLock {
            didChange(digest)
            for folder in [base(digest), cache(digest)] where fileManager.fileExists(atPath: folder.path) {
                try fileManager.removeItem(at: folder)
            }
        }
    }

    static func rollback(for digest: String) throws {
        try mutation.withLock {
            guard let versions = versions(for: digest), let previous = versions.previous,
                  try read(base(digest).appending(path: previous), for: digest).id == previous else {
                throw CoreMLDecoderError.previousVersionUnavailable
            }
            try JSONEncoder().encode(Versions(current: previous, previous: versions.current))
                .write(to: base(digest).appending(path: "versions.json"), options: .atomic)
            didChange(digest)
        }
    }

    fileprivate func requireCurrent() throws {
        guard Self.installed(for: manifest.gguf)?.id == id else { throw CancellationError() }
    }

    @discardableResult func compile() async throws -> URL {
        try Task.checkCancellation()
        try requireCurrent()
        if compiled { return compiledURL }
        try verifyFiles(in: directory)
        let temp = try await MLModel.compileModel(at: directory.appending(path: "Decoder.mlpackage"))
        defer { try? Self.fileManager.removeItem(at: temp) }
        return try Self.mutation.withLock {
            try Task.checkCancellation()
            guard Self.installed(for: manifest.gguf)?.id == id else { throw CoreMLDecoderError.invalidPackage }
            if !compiled {
                try Self.fileManager.createDirectory(at: compiledURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.fileManager.moveItem(at: temp, to: compiledURL)
            }
            return compiledURL
        }
    }

    fileprivate func validate(_ description: MLModelDescription) throws {
        let inputs = description.inputDescriptionsByName
        let outputs = description.outputDescriptionsByName
        let state = description.stateDescriptionsByName
        let metadata = description.metadata[.creatorDefinedKey] as? [String:String]
        func supports(_ name: String, dimensions: [Int]) -> Bool {
            guard let spec = inputs[name]?.multiArrayConstraint?.shapeConstraint,
                  spec.type == .range, spec.sizeRangeForDimension.count == dimensions.count else { return false }
            return zip(spec.sizeRangeForDimension, dimensions).allSatisfy { value, maximum in
                let range = value.rangeValue
                return NSLocationInRange(1, range) && NSLocationInRange(maximum, range)
            }
        }
        guard metadata?["org.xythera.veloxity.gguf"] == manifest.gguf,
              supports("inputIds", dimensions: [1, batch]),
              supports("causalMask", dimensions: [1, 1, batch, context]),
              inputs.count == 2, outputs.count == 1, state.count == 2 * manifest.layers,
              inputs["inputIds"]?.multiArrayConstraint?.dataType == .int32,
              inputs["causalMask"]?.multiArrayConstraint?.dataType == .float16,
              outputs["logits"]?.multiArrayConstraint?.dataType == .float32 else {
            throw CoreMLDecoderError.incompatibleModel
        }
        for i in 0..<manifest.layers {
            for name in ["key\(i)", "value\(i)"] {
                guard let spec = state[name]?.stateConstraint, spec.dataType == .float16,
                      spec.bufferShape == [1, manifest.kvHeads, context, manifest.headDim] else {
                    throw CoreMLDecoderError.incompatibleModel
                }
            }
        }
    }
}

/// Owned by LocalEngine's exclusive generation lease. All stateful predictions
/// on one decoder must be serialized, including across suspension points.
final class CoreMLDecoder {
    let artifact: CoreMLArtifact
    let units: MLComputeUnits
    let planned: String?
    private let model: MLModel
    private var state: MLState?
    var hasState: Bool { state != nil }
    private(set) var position = 0
    private var options: MLPredictionOptions?
    private var inputIds: MLMultiArray?
    private var pendingScores: MLMultiArray?
    private var maskStorage: MaskStorage?

    /// Budget the input, a growing FP16 mask, logits and a replacement output
    /// when Core ML can't use outputBackings. The graph allowance is an estimate,
    /// not a bound on the compiler's or any compute device's private allocations.
    static func scratchBytes(_ artifact: CoreMLArtifact) -> Int64 {
        let inputs = Int64(artifact.batch * MemoryLayout<Int32>.stride)
        let mask = Int64(artifact.batch * artifact.context * MemoryLayout<Float16>.stride)
        let logits = Int64(artifact.vocabSize * MemoryLayout<Float>.stride)
        return inputs + 2 * mask + 2 * logits + max(64 << 20, artifact.bytes / 6)
    }

    private static func requireHeadroom(_ bytes: Int64) throws {
        #if os(iOS) && !targetEnvironment(simulator)
        let governor = MemoryGovernor.shared
        let snapshot = governor.snapshot()
        let reserve = governor.dynamicSafetyReserveBytes(for: snapshot)
        let available = snapshot.availableHeadroomBytes
        guard !governor.shouldAbortActiveGeneration(snapshot: snapshot),
              available > reserve, available - reserve >= UInt64(bytes) else {
            throw CoreMLDecoderError.insufficientMemory
        }
        #else
        // Simulator process limits may report tiny or zero live headroom.
        guard UInt64(bytes) <= ProcessInfo.processInfo.physicalMemory / 2 else {
            throw CoreMLDecoderError.insufficientMemory
        }
        #endif
    }

    /// Shape changes on every step. Keep the same page-aligned backing and create
    /// just a view for each shape. A single query always uses a zero mask.
    private final class MaskStorage {
        let pointer: UnsafeMutablePointer<Float16>
        let capacity: Int
        var zeroPrefix: Int
        init(capacity: Int) throws {
            self.capacity = capacity
            self.zeroPrefix = capacity
            var allocation: UnsafeMutableRawPointer?
            guard posix_memalign(&allocation, Int(getpagesize()), capacity * MemoryLayout<Float16>.stride) == 0,
                  let allocation else { throw CoreMLDecoderError.insufficientMemory }
            pointer = allocation.bindMemory(to: Float16.self, capacity: capacity)
            pointer.initialize(repeating: 0, count: capacity)
        }
        deinit {
            pointer.deinitialize(count: capacity)
            free(pointer)
        }
        func view(rows: Int, end: Int) throws -> MLMultiArray {
            let count = rows * end
            if zeroPrefix < count { pointer.advanced(by: zeroPrefix).update(repeating: 0, count: count - zeroPrefix) }
            if rows > 1 {
                for row in 0..<(rows-1) {
                    let hidden = rows - row - 1
                    pointer.advanced(by: (row+1)*end-hidden).update(repeating: -65504, count: hidden)
                }
                zeroPrefix = end - rows + 1
            } else {
                zeroPrefix = max(zeroPrefix, end)
            }
            return try MLMultiArray(dataPointer: pointer,
                shape: [1,1,NSNumber(value: rows),NSNumber(value: end)], dataType: .float16,
                strides: [NSNumber(value: count),NSNumber(value: count),NSNumber(value: end),1],
                deallocator: { [self] _ in withExtendedLifetime(self) {} })
        }
    }

    private init(artifact: CoreMLArtifact, units: MLComputeUnits, planned: String?, model: MLModel) {
        self.artifact = artifact
        self.units = units
        self.planned = planned
        self.model = model
    }

    private static func configuration(_ units: MLComputeUnits) -> MLModelConfiguration {
        let config = MLModelConfiguration()
        config.computeUnits = units
        var hints = MLOptimizationHints()
        hints.reshapeFrequency = .frequent
        hints.specializationStrategy = .fastPrediction
        config.optimizationHints = hints
        return config
    }

    private static func planKey(_ artifact: CoreMLArtifact, units: MLComputeUnits) -> String {
        var hardware = utsname()
        uname(&hardware)
        let machine = withUnsafePointer(to: &hardware.machine) {
            String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
        }
        return "inference.plan.v1.\(machine).\(ProcessInfo.processInfo.operatingSystemVersionString).\(artifact.id).\(units.rawValue)"
    }

    static func load(_ artifact: CoreMLArtifact, units: MLComputeUnits) async throws -> CoreMLDecoder {
        let url = try await artifact.compile()
        let config = configuration(units)
        try Task.checkCancellation()
        let model = try await MLModel.load(contentsOf: url, configuration: config)
        try artifact.requireCurrent()
        try artifact.validate(model.modelDescription)
        try Task.checkCancellation()
        try requireHeadroom(artifact.stateBytes + scratchBytes(artifact))
        let planned = UserDefaults.standard.string(forKey: planKey(artifact, units: units))
        return CoreMLDecoder(artifact: artifact, units: units, planned: planned, model: model)
    }

    /// Preferred operation counts from the plan. These are neither hardware
    /// utilization percentages nor evidence that the predicted placement ran.
    static func inspect(_ artifact: CoreMLArtifact, units: MLComputeUnits, report: URL? = nil) async throws -> String? {
        let cacheKey = planKey(artifact, units: units)
        if report == nil, let saved = UserDefaults.standard.string(forKey: cacheKey) { return saved }
        let url = try await artifact.compile()
        let plan = try await MLComputePlan.load(contentsOf: url, configuration: configuration(units))
        try Task.checkCancellation()
        guard case let .program(program) = plan.modelStructure, let main = program.functions["main"] else { return nil }
        struct Bucket: Codable {
            let operation: String
            let preferred: String
            let supported: [String]
            var count = 0
            var costEstimates = 0
            var relativeCostSum = 0.0
        }
        struct Plan: Codable {
            let model, os: String
            let requestedUnits: Int
            let operations: [Bucket]
            let crossDeviceInputEdges: [String:Int]
        }
        func name(_ device: MLComputeDevice) -> String {
            switch device {
            case .cpu: return "CPU"
            case .gpu: return "GPU"
            case .neuralEngine: return "ANE"
            @unknown default: return "?"
            }
        }
        var counts: [String:Int] = [:]
        var buckets: [String:Bucket] = [:]
        var assigned: [String:String] = [:]
        var edges: [String:Int] = [:]
        func visit(_ block: MLModelStructure.Program.Block) {
            for op in block.operations {
                let usage = plan.deviceUsage(for: op)
                let preferred = usage.map { name($0.preferred) } ?? "?"
                if usage != nil { counts[preferred, default: 0] += 1 }
                if report != nil {
                    let supported = usage?.supported.map(name).sorted() ?? []
                    let key = ([op.operatorName, preferred] + supported).joined(separator: "/")
                    var bucket = buckets[key] ?? Bucket(operation: op.operatorName, preferred: preferred, supported: supported)
                    bucket.count += 1
                    if let cost = plan.estimatedCost(of: op)?.weight, cost.isFinite {
                        bucket.costEstimates += 1
                        bucket.relativeCostSum += cost
                    }
                    buckets[key] = bucket
                    // Model-structure edges are hints, not measured transfers.
                    if preferred != "?" {
                        for input in op.inputs.values {
                            for binding in input.bindings {
                                if case let .name(key) = binding, let source = assigned[key], source != preferred {
                                    edges[source + "→" + preferred, default: 0] += 1
                                }
                            }
                        }
                        for output in op.outputs { assigned[output.name] = preferred }
                    }
                }
                for nested in op.blocks { visit(nested) }
            }
        }
        visit(main.block)
        if let report {
            let details = Plan(model: artifact.id, os: ProcessInfo.processInfo.operatingSystemVersionString,
                               requestedUnits: units.rawValue, operations: buckets.sorted { $0.key < $1.key }.map(\.value),
                               crossDeviceInputEdges: edges)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(details).write(to: report, options: .atomic)
        }
        guard !counts.isEmpty else { return nil }
        let summary = counts.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }.joined(separator: " · ")
        UserDefaults.standard.set(summary, forKey: cacheKey)
        return summary
    }

    func reset() {
        position = 0
        pendingScores = nil
        options = nil
        inputIds = nil
        maskStorage = nil
        state = nil
    }

    /// Every layer overwrites the new span and slices exactly [:end]. No stale
    /// tail can be read. Replace MLState entirely when changing privacy scopes.
    func rewind(to target: Int) throws {
        guard target >= 0, target <= position else { throw CoreMLDecoderError.invalidPosition }
        position = target
        pendingScores = nil
    }

    /// Only callers needing a retained snapshot pay for copying vocabulary logits.
    func decode(_ tokens: [Int32], position start: Int, logits: Bool) async throws -> [Float] {
        try await advance(tokens[...], position: start, logits: logits)
        return logits ? try withLogits { Array($0) } : []
    }

    /// The logits remain valid only until the next advance, rewind or reset.
    func withLogits<T>(_ body: (UnsafeBufferPointer<Float>) throws -> T) throws -> T {
        guard let output = pendingScores else { throw CoreMLDecoderError.invalidPosition }
        return try output.withUnsafeBufferPointer(ofType: Float.self) { buffer in
            guard buffer.count >= artifact.vocabSize else { throw CoreMLDecoderError.invalidPrediction }
            return try body(UnsafeBufferPointer(rebasing: buffer.prefix(artifact.vocabSize)))
        }
    }

    func advance(_ tokens: ArraySlice<Int32>, position start: Int, logits: Bool) async throws {
        guard start == position, !tokens.isEmpty, tokens.count <= artifact.context - position,
              tokens.allSatisfy({ $0 >= 0 && Int($0) < artifact.vocabSize }) else {
            throw CoreMLDecoderError.invalidPosition
        }
        try Task.checkCancellation()
        // Allocate lazily. A reset releases the previous state before creating
        // another and the idle model need not retain private prompt contents.
        pendingScores = nil
        var offset = 0
        do {
            if state == nil {
                // The model may have been prewarmed long before the first token.
                // Check again after any suspension or privacy-scope reset.
                try Self.requireHeadroom(artifact.stateBytes + Self.scratchBytes(artifact))
                let backing = try MLMultiArray(shape: [1, 1, NSNumber(value: artifact.vocabSize)], dataType: .float32)
                let nextOptions = MLPredictionOptions()
                nextOptions.outputBackings = ["logits": backing]
                options = nextOptions
                state = model.makeState()
            }
            guard let state, let options else { throw CoreMLDecoderError.invalidPrediction }
            while offset < tokens.count {
                try Task.checkCancellation()
                let count = min(artifact.batch, tokens.count - offset)
                let end = position + count
                if inputIds?.count != count {
                    inputIds = try MLMultiArray(shape: [1, NSNumber(value: count)], dataType: .int32)
                }
                if (maskStorage?.capacity ?? 0) < count * end {
                    let previous = maskStorage?.capacity ?? 0
                    let next = max(artifact.context, count * end, previous + previous / 2)
                    let capacity = min(next, artifact.batch * artifact.context)
                    try Self.requireHeadroom(Int64(capacity * MemoryLayout<Float16>.stride))
                    maskStorage = try MaskStorage(capacity: capacity)
                }
                guard let inputIds, let maskStorage else { throw CoreMLDecoderError.invalidPrediction }
                inputIds.withUnsafeMutableBufferPointer(ofType: Int32.self) { buffer, _ in
                    tokens.withUnsafeBufferPointer { tokenBuffer in
                        buffer.baseAddress!.update(from: tokenBuffer.baseAddress!.advanced(by: offset), count: count)
                    }
                }
                let mask = try maskStorage.view(rows: count, end: end)
                let features = try MLDictionaryFeatureProvider(dictionary: ["inputIds": inputIds, "causalMask": mask])
                let prediction = try await model.prediction(from: features, using: state, options: options)
                try Task.checkCancellation()
                position = end
                offset += count
                if offset == tokens.count && logits {
                    guard let output = prediction.featureValue(for: "logits")?.multiArrayValue,
                          output.count == artifact.vocabSize, output.dataType == .float32,
                          output.shape.last?.intValue == artifact.vocabSize,
                          output.strides.last?.intValue == 1 else { throw CoreMLDecoderError.invalidPrediction }
                    pendingScores = output
                }
            }
        } catch {
            // An interrupted execution may have partially written a state buffer.
            reset()
            throw error
        }
    }
}

extension CoreMLArtifact {
    /// No archive extraction, redirects, ambient credentials or executable
    /// compiled graphs. Only the three files produced by convert.py are read.
    private final class Transfer: NSObject, URLSessionDownloadDelegate {
        let limit: Int64
        init(limit: Int64) { self.limit = limit }
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            if totalBytesWritten > limit || totalBytesExpectedToWrite > limit {
                downloadTask.cancel()
            }
        }
        // The async URLSession API returns its temporary file to the caller.
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            if let bytes = try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > limit {
                downloadTask.cancel()
            }
        }
    }

    @discardableResult static func download(from root: URL, manifestSHA256: String,
                                            for digest: String) async throws -> Self {
        let pin = manifestSHA256.lowercased()
        guard valid(pin), valid(digest), root.scheme?.lowercased() == "https",
              root.host?.isEmpty == false, root.user == nil, root.password == nil,
              root.query == nil, root.fragment == nil else { throw CoreMLDecoderError.invalidPackage }
        try Task.checkCancellation()
        let expected = revision(digest)
        let temporary = fileManager.temporaryDirectory.appending(path: UUID().uuidString)
        try fileManager.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporary) }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 7200
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        func fetch(_ path: String, limit: Int64) async throws -> URL {
            try Task.checkCancellation()
            guard revision(digest) == expected else { throw CancellationError() }
            let source = root.appending(path: path)
            var request = URLRequest(url: source)
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let (location, response) = try await session.download(for: request, delegate: Transfer(limit: limit))
            defer { try? fileManager.removeItem(at: location) }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url == source, http.expectedContentLength <= limit,
                  let size = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size > 0, size <= limit else { throw CoreMLDecoderError.invalidPackage }
            let destination = temporary.appending(path: path)
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.moveItem(at: location, to: destination)
            return destination
        }
        let url = try await fetch("manifest.json", limit: 1 << 20)
        let data = try Data(contentsOf: url)
        guard hex(SHA256.hash(data: data)) == pin else { throw CoreMLDecoderError.invalidPackage }
        _ = try parse(data, for: digest)
        if let current = installed(for: digest), current.id == pin {
            try current.verifyFiles(in: current.directory)
            guard expected == revision(digest) else { throw CancellationError() }
            return current
        }
        for path in files.sorted(by: { limit(for: $0) < limit(for: $1) }) {
            var cap = limit(for: path)
            if path.hasSuffix(".bin") {
                let available = try temporary.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                    .volumeAvailableCapacityForImportantUsage
                cap = min(cap, max(0, (available ?? Int64.max) - (256 << 20)))
            }
            guard cap > 0 else { throw CocoaError(.fileWriteOutOfSpace) }
            _ = try await fetch(path, limit: cap)
        }
        return try installFiles(from: temporary, for: digest, expected: expected, downloadPin: pin)
    }
}
