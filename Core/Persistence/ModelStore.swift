import CryptoKit
import Foundation

/// Downloads model packs from R2. Every part is checked against the SHA-256 in
/// the app's manifest before it is used. Finished parts survive a lost
/// connection or a closed app, so the next attempt continues from there.
@MainActor final class ModelStore {
    static let shared = ModelStore()

    enum Problem: Error, Equatable {
        /// Only a metered network is available. The value is what is left to download.
        case metered(Int64)
        case storage(Int64)
        case offline
        case failed
    }

    private let files: ModelFiles
    private let session: URLSession
    private let staging: URL
    private var foreground = 0
    private var queued: [ModelPack] = []
    private var background: Task<Void, Never>?
    private var busy = false
    private var complete: Set<ModelPack> = []
    private var rested: [ModelPack: Date] = [:]

    init(files: ModelFiles = .shared, configuration: URLSessionConfiguration = .ephemeral) {
        self.files = files
        configuration.timeoutIntervalForRequest = 45
        configuration.urlCache = nil
        configuration.httpMaximumConnectionsPerHost = 6
        session = .guarded(configuration)
        staging = files.root.appending(path: "staging", directoryHint: .isDirectory)
        files.onMissing { pack in Task { @MainActor [weak self] in self?.need(pack) } }
        Task.detached(priority: .background) { files.prune() }
    }

    /// Cheap enough to ask while drawing: each pack is checked on disk until it is complete.
    func isInstalled(_ packs: [ModelPack]) -> Bool {
        for pack in packs where !complete.contains(pack) {
            guard files.isInstalled(pack) else { return false }
            complete.insert(pack)
        }
        return true
    }

    /// For a visible wait. Pauses background work until it is done.
    func install(_ packs: [ModelPack], metered: Bool = false, progress: @escaping (Double) -> Void = { _ in }) async throws {
        guard !isInstalled(packs) else { return progress(1) }
        foreground += 1
        background?.cancel()
        defer { foreground -= 1; pump() }
        while busy {
            try await Task.sleep(for: .milliseconds(80))
        }
        // After an interruption, continue the ring from what is already here.
        let open = packs.filter { !isInstalled([$0]) }
        let whole = open.flatMap { files.manifest?.packs[$0.rawValue] ?? [] }.reduce(0) { $0 + $1.size }
        let start = 1 - Double(files.pending(open).reduce(0) { $0 + $1.size }) / Double(max(1, whole))
        try await download(open, metered: metered) { progress(start + (1 - start) * $0) }
    }

    /// Fetches a pack quietly on an unmetered network. The caller keeps using its fallback.
    func need(_ pack: ModelPack) {
        guard !queued.contains(pack), !isInstalled([pack]),
              rested[pack].map({ $0.timeIntervalSinceNow < -60 }) ?? true else { return }
        queued.append(pack)
        pump()
    }

    private func pump() {
        guard foreground == 0, background == nil, let pack = queued.first else { return }
        background = Task {
            do {
                try await download([pack], metered: false) { _ in }
                queued.removeAll { $0 == pack }
            } catch {
                // A visible download took over. Otherwise wait for the next request.
                if foreground == 0 { queued.removeAll { $0 == pack }; rested[pack] = .now }
            }
            background = nil
            pump()
        }
    }

    // MARK: Transfer

    private func download(_ packs: [ModelPack], metered: Bool, progress: @escaping (Double) -> Void) async throws {
        busy = true
        defer { busy = false }
        let wanted = files.pending(packs)
        guard let base = files.manifest?.base, !wanted.isEmpty else { return progress(1) }
        try prepareFolders()

        // Outfits share textures, so one part can belong to several files.
        var owners: [ModelManifest.Part: [Int]] = [:], order: [ModelManifest.Part] = []
        for (index, file) in wanted.enumerated() {
            for part in Set(file.parts) {
                if owners[part] == nil { order.append(part) }
                owners[part, default: []].append(index)
            }
        }
        var waiting = wanted.map { Set($0.parts).count }
        var uses = owners.mapValues(\.count)
        let total = order.reduce(0) { $0 + $1.size }
        let ready = order.filter(isStaged).reduce(Int64(0)) { $0 + $1.size }
        // The largest file exists twice for a moment while its parts are joined.
        let room = total - ready + (wanted.map(\.size).max() ?? 0) + 200_000_000
        if let free = try? files.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free > 0, free < room { throw Problem.storage(room - free) }

        let meter = Meter()
        let ticker = Task {
            while !Task.isCancelled {
                progress(min(0.999, Double(meter.bytes) / Double(max(1, total))))
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
        defer { ticker.cancel() }
        do {
            try await withThrowingTaskGroup(of: ModelManifest.Part.self) { group in
                var next = order.makeIterator()
                func feed() {
                    guard let part = next.next() else { return }
                    group.addTask {
                        try await self.fetch(part, from: base, metered: metered, meter: meter)
                        return part
                    }
                }
                for _ in 0..<5 { feed() }
                while let part = try await group.next() {
                    feed()
                    for index in owners[part] ?? [] {
                        waiting[index] -= 1
                        guard waiting[index] == 0 else { continue }
                        let file = wanted[index]
                        try await assemble(file)
                        for part in Set(file.parts) {
                            uses[part, default: 1] -= 1
                            if uses[part] == 0 { try? FileManager.default.removeItem(at: staged(part)) }
                        }
                    }
                }
            }
        } catch let error as URLError where error.networkUnavailableReason != nil {
            throw Problem.metered(max(0, total - meter.bytes))
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
                   .dnsLookupFailed].contains(error.code) ? Problem.offline : Problem.failed
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            throw Problem.storage(room)
        }
        progress(1)
    }

    private func fetch(_ part: ModelManifest.Part, from base: URL, metered: Bool, meter: Meter) async throws {
        if isStaged(part) { return meter.finish(part.size) }
        var request = URLRequest(url: base.appending(path: part.sha256))
        request.allowsExpensiveNetworkAccess = metered
        request.allowsConstrainedNetworkAccess = metered
        var attempt = 0
        while true {
            try Task.checkCancellation()
            let probe = Probe()
            meter.begin(probe)
            do {
                let (temporary, response) = try await session.download(for: request, delegate: probe)
                defer { try? FileManager.default.removeItem(at: temporary) }
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      try await Self.hash(temporary) == part.sha256 else { throw URLError(.badServerResponse) }
                try? FileManager.default.removeItem(at: staged(part))
                try FileManager.default.moveItem(at: temporary, to: staged(part))
                return meter.finish(part.size, replacing: probe)
            } catch {
                meter.drop(probe)
                let network = error as? URLError
                guard let network, network.code != .cancelled, network.networkUnavailableReason == nil, attempt < 3
                else { throw error }
                attempt += 1
                try await Task.sleep(for: .seconds(1 << attempt))
            }
        }
    }

    private func staged(_ part: ModelManifest.Part) -> URL { staging.appending(path: part.sha256) }

    private func isStaged(_ part: ModelManifest.Part) -> Bool {
        (try? staged(part).resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) == part.size
    }

    private func prepareFolders() throws {
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        // Downloaded again when needed, so it does not belong in a backup.
        var root = files.root, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
    }

    private func assemble(_ file: ModelManifest.File) async throws {
        let pieces = file.parts.map(staged), target = files.root.appending(path: file.path)
        let draft = staging.appending(path: UUID().uuidString)
        try await Task.detached(priority: .userInitiated) {
            let disk = FileManager.default
            defer { try? disk.removeItem(at: draft) }
            if pieces.count == 1 { try disk.copyItem(at: pieces[0], to: draft) }
            else {
                try Data().write(to: draft)
                let output = try FileHandle(forWritingTo: draft)
                defer { try? output.close() }
                for piece in pieces {
                    let input = try FileHandle(forReadingFrom: piece)
                    defer { try? input.close() }
                    while try autoreleasepool(invoking: {
                        guard let block = try input.read(upToCount: 4 << 20), !block.isEmpty else { return false }
                        try output.write(contentsOf: block)
                        return true
                    }) {}
                }
            }
            try disk.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? disk.removeItem(at: target)
            try disk.moveItem(at: draft, to: target)
        }.value
        try files.confirm(file)
    }

    private nonisolated static func hash(_ url: URL) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var digest = SHA256()
            while try autoreleasepool(invoking: {
                guard let block = try file.read(upToCount: 4 << 20), !block.isEmpty else { return false }
                digest.update(data: block)
                return true
            }) {}
            return digest.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    /// Keeps the running task so its byte count can be sampled.
    private final class Probe: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionTask?
        var bytes: Int64 { lock.withLock { task }?.countOfBytesReceived ?? 0 }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) { lock.withLock { self.task = task } }
    }

    private final class Meter: @unchecked Sendable {
        private let lock = NSLock()
        private var done: Int64 = 0
        private var live: [ObjectIdentifier: Probe] = [:]
        var bytes: Int64 {
            let (done, live) = lock.withLock { (self.done, Array(self.live.values)) }
            return live.reduce(done) { $0 + $1.bytes }
        }
        func begin(_ probe: Probe) { lock.withLock { live[ObjectIdentifier(probe)] = probe } }
        func drop(_ probe: Probe) { lock.withLock { live[ObjectIdentifier(probe)] = nil } }
        func finish(_ size: Int64, replacing probe: Probe? = nil) {
            lock.withLock {
                if let probe { live[ObjectIdentifier(probe)] = nil }
                done += size
            }
        }
    }
}
