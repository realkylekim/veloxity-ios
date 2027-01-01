import Darwin
import Foundation

/// Single-consumer, read-only window over a verified GGUF. The two working
/// windows and the retained cache have independent, explicit byte budgets.
/// No mapping, Data copy, or tensor-sized allocation is needed for a large file.
nonisolated final class StreamedWeights: @unchecked Sendable {
    struct Range: Hashable, Sendable {
        let offset: UInt64
        let count: Int
        let expert: Bool

        init(offset: UInt64, count: Int, expert: Bool = false) {
            self.offset = offset
            self.count = count
            self.expert = expert
        }
    }

    struct Metrics: Sendable {
        var bytesRead = 0
        var bytesServed = 0
        var readCalls = 0
        var allocations = 0
        var cacheHits = 0
        var expertCacheHits = 0
        var prefetchHits = 0
        var evictions = 0
        // Owned weight payload only, independent of model metadata, decoder
        // activations, system file cache and the process memory footprint.
        var residentBytes = 0
        var peakBytes = 0
        var readSeconds = 0.0
        var waitSeconds = 0.0
        var uncachedIO = false
    }

    enum Failure: Error {
        case invalidBudget, invalidRange, oversizedBatch, busy, closed, truncated, allocation
    }

    private final class File: @unchecked Sendable {
        let fd: Int32
        let size: UInt64
        let uncached: Bool

        init(_ url: URL) throws {
            guard url.isFileURL else { throw Failure.invalidRange }
            let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { return -1 }
                return Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
            }
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            var info = stat()
            guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0 else {
                Darwin.close(descriptor)
                throw Failure.invalidRange
            }
            fd = descriptor
            size = UInt64(info.st_size)
            uncached = fcntl(descriptor, F_NOCACHE, 1) == 0
        }

        // An outstanding pread holds this object until it stops. Closing a
        // recycled descriptor from another thread could read the wrong file.
        deinit { Darwin.close(fd) }
    }

    private struct Span {
        var offset: UInt64
        var end: UInt64
        var destination: Int
    }

    private final class Storage {
        let address: UnsafeMutableRawPointer
        let size: Int

        init(_ size: Int) throws {
            var pointer: UnsafeMutableRawPointer?
            guard posix_memalign(&pointer, 64, size) == 0, let pointer else { throw Failure.allocation }
            address = pointer
            self.size = size
        }

        deinit { Darwin.free(address) }
    }

    /// A slot has one writer. Bytes and error are published only when its
    /// group completes. A borrowed slot is never recycled during the callback.
    private final class Page: @unchecked Sendable {
        let storage: Storage
        let spans: [Span]
        let expert: Bool
        let ready = DispatchGroup()
        var error: Error?
        private let lock = NSLock()
        private var cancelled = false

        init(_ ranges: [Range], limit: Int, reuse: Storage? = nil) throws {
            // Merge adjacent, duplicate and overlapping ranges. Holes are
            // skipped, so sparse expert routing does not read other experts.
            var spans = [Span]()
            var total = 0
            for range in ranges.sorted(by: { $0.offset < $1.offset }) {
                let end = range.offset + UInt64(range.count)
                if let last = spans.last, range.offset <= last.end {
                    if end > last.end {
                        total += Int(end - last.end)
                        spans[spans.count - 1].end = end
                    }
                } else {
                    spans.append(Span(offset: range.offset, end: end, destination: total))
                    total += range.count
                }
            }
            guard total <= limit else { throw Failure.oversizedBatch }
            if let reuse, reuse.size >= total { storage = reuse }
            else { storage = try Storage(total) }
            self.spans = spans
            expert = ranges.contains(where: \.expert)
            ready.enter()
        }

        func cancel() { lock.withLock { cancelled = true } }
        var isCancelled: Bool { lock.withLock { cancelled } }

        func locate(_ range: Range) -> Int? {
            var lo = 0, hi = spans.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if spans[mid].offset <= range.offset { lo = mid + 1 } else { hi = mid }
            }
            guard lo > 0 else { return nil }
            let span = spans[lo - 1]
            guard range.offset + UInt64(range.count) <= span.end else { return nil }
            return span.destination + Int(range.offset - span.offset)
        }

        func covers(_ ranges: [Range]) -> Bool {
            ranges.allSatisfy { locate($0) != nil }
        }

        func read(_ file: File, report: (Int, Int, Double) -> Void) {
            let start = DispatchTime.now().uptimeNanoseconds
            var calls = 0, bytes = 0
            defer {
                report(bytes, calls, StreamedWeights.elapsed(start))
                ready.leave()
            }
            do {
                for span in spans {
                    var offset = span.offset
                    while offset < span.end {
                        try Task.checkCancellation()
                        if lock.withLock({ cancelled }) { throw CancellationError() }
                        let target = storage.address + span.destination + Int(offset - span.offset)
                        // Give cancellation/pressure a checkpoint even on a large batch.
                        let length = min(Int(span.end - offset), 1 << 20)
                        let n = Darwin.pread(file.fd, target, length, off_t(offset))
                        calls += 1
                        if n < 0 {
                            if errno == EINTR { continue }
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                        guard n > 0 else { throw Failure.truncated }
                        offset += UInt64(n)
                        bytes += n
                    }
                }
            } catch { self.error = error }
        }
    }

    let fileSize: UInt64
    let maxBatchBytes: Int
    private let cacheBytes: Int
    private let io = DispatchQueue(label: "xythera.llm.weights.prefetch", qos: .userInitiated)
    // No disk I/O, wait, or decoder callback runs under this lock.
    private let lock = NSLock()
    private var file: File?
    private var current: Page?
    private var hint: Page?
    private var spare: Storage?
    private var reading = false
    private var discardAfterRead = false
    private var cache = [Page]()
    private var retained = 0
    private var budget: Int
    private var stats = Metrics()
    private var suppressHints = false
    #if os(iOS)
    private var responder: UUID?
    private var lastSample: UInt64 = 0
    #endif

    init(url: URL, cacheBytes: Int, maxBatchBytes: Int) throws {
        guard cacheBytes >= 0, maxBatchBytes > 0,
              maxBatchBytes <= (Int.max - cacheBytes) / 2 else { throw Failure.invalidBudget }
        let input = try File(url)
        file = input
        fileSize = input.size
        stats.uncachedIO = input.uncached
        self.maxBatchBytes = maxBatchBytes
        self.cacheBytes = cacheBytes
        budget = cacheBytes
        #if os(iOS)
        responder = MemoryGovernor.shared.registerResponder(name: "GGUF windows", priority: .cache) { [weak self] tier, _ in
            self?.adjust(tier)
        }
        #endif
    }

    deinit { close() }

    private static func elapsed(_ start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) * 1e-9
    }

    private func track() {
        let working = (current?.storage.size ?? 0) + (hint?.storage.size ?? 0)
        stats.residentBytes = retained + working + (spare?.size ?? 0)
        stats.peakBytes = max(stats.peakBytes, stats.residentBytes)
    }

    var metrics: Metrics { lock.withLock { stats } }

    private func validate(_ ranges: [Range], prefix: Bool) throws -> [Range] {
        guard !ranges.isEmpty, ranges.count <= 4096 else { throw Failure.invalidRange }
        var remaining = maxBatchBytes
        var selected = [Range]()
        for range in ranges {
            guard range.count > 0, range.offset < fileSize,
                  UInt64(range.count) <= fileSize - range.offset else { throw Failure.invalidRange }
            if !prefix && range.count > remaining { throw Failure.oversizedBatch }
            if remaining > 0 {
                let count = min(remaining, range.count)
                selected.append(Range(offset: range.offset, count: count, expert: range.expert))
                remaining -= count
            }
        }
        return selected
    }

    private func load(_ page: Page, from file: File) {
        page.read(file) { bytes, calls, seconds in
            lock.withLock {
                stats.bytesRead += bytes
                stats.readCalls += calls
                stats.readSeconds += seconds
            }
        }
    }

    // Reuse the alternate buffer when retiring equal-sized decoder tiles.
    // Drop undersized storage before allocating, including for the tail tile.
    private func makePage(_ requested: [Range]) throws -> Page {
        let count = requested.reduce(0) { $0 + $1.count }
        if spare?.size != count { spare = nil }
        let reusable = spare
        spare = nil
        let page = try Page(requested, limit: maxBatchBytes, reuse: reusable)
        if reusable == nil { stats.allocations += 1 }
        return page
    }

    func prefetch(_ range: Range) throws { try prefetch([range]) }

    /// Hints do not stack up behind slow storage. The first window of a larger
    /// request is read asynchronously, and can serve many smaller tiled reads.
    func prefetch(_ ranges: [Range]) throws {
        try Task.checkCancellation()
        let requested = try validate(ranges, prefix: true)
        try lock.withLock {
            guard let file else { throw Failure.closed }
            guard !suppressHints, !discardAfterRead, current?.covers(requested) != true,
                  hint?.covers(requested) != true, !cache.contains(where: { $0.covers(requested) }) else { return }
            if let old = hint, old.ready.wait(timeout: .now()) != .success { return }
            hint = nil
            defer { track() }
            let page = try makePage(requested)
            hint = page
            io.async { [weak self] in
                guard let self else { page.ready.leave(); return }
                self.load(page, from: file)
                self.lock.withLock {
                    if page.isCancelled && self.hint === page {
                        self.hint = nil
                        self.track()
                    }
                }
            }
        }
    }

    /// Leave a dense prefix resident instead of flushing the cache on every
    /// token's sequential scan. Routed experts can replace dense entries, then
    /// the least recently used experts. Promotion transfers storage, no copy.
    private func retire() -> Storage? {
        guard let page = current else { return nil }
        current = nil
        let size = page.storage.size
        guard size <= budget else { return page.storage }
        if page.expert {
            while retained + size > budget || cache.count >= 256 {
                evict(cache.firstIndex(where: { !$0.expert }) ?? 0)
            }
        }
        guard retained + size <= budget, cache.count < 256 else { return page.storage }
        retained += size
        cache.append(page)
        return nil
    }

    private func evict(_ index: Int) {
        retained -= cache.remove(at: index).storage.size
        stats.evictions += 1
    }

    private func acquire(_ requested: [Range]) throws -> (page: Page, source: File?) {
        try lock.withLock {
            guard let file else { throw Failure.closed }
            guard !reading else { throw Failure.busy }
            defer { track() }
            if let page = current, page.covers(requested) {
                reading = true
                stats.cacheHits += 1
                if requested.contains(where: \.expert) { stats.expertCacheHits += 1 }
                return (page, nil)
            }
            if let index = cache.lastIndex(where: { $0.covers(requested) }) {
                let page = cache.remove(at: index)
                cache.append(page)
                reading = true
                stats.cacheHits += 1
                if requested.contains(where: \.expert) { stats.expertCacheHits += 1 }
                return (page, nil)
            }
            if let page = hint, !page.isCancelled, page.covers(requested) {
                spare = retire()
                hint = nil
                current = page
                reading = true
                stats.prefetchHits += 1
                return (page, nil)
            }
            if let unused = retire() { spare = unused }
            let page = try makePage(requested)
            current = page
            reading = true
            return (page, file)
        }
    }

    func withBytes<T>(_ range: Range, _ body: (UnsafeRawBufferPointer) throws -> T) throws -> T {
        try withBytes([range]) { try body($0[0]) }
    }

    /// Pointers are borrowed for this call only, in the original request
    /// order. Byte ranges may be unaligned. Do not escape them to a GPU job.
    /// Calling prefetch from the callback overlaps the next read with compute.
    func withBytes<T>(_ ranges: [Range], _ body: ([UnsafeRawBufferPointer]) throws -> T) throws -> T {
        try Task.checkCancellation()
        let requested = try validate(ranges, prefix: false)
        #if os(iOS)
        samplePressure()
        #endif
        let start = DispatchTime.now().uptimeNanoseconds
        let (page, source) = try acquire(requested)
        var complete = false
        defer {
            lock.withLock {
                reading = false
                if !complete || discardAfterRead || file == nil || suppressHints { current = nil }
                discardAfterRead = false
                track()
            }
        }
        if let source { load(page, from: source) }
        while page.ready.wait(timeout: .now() + .milliseconds(10)) == .timedOut {
            if Task.isCancelled { page.cancel() }
        }
        if let error = page.error { throw error }
        try Task.checkCancellation()
        let bytes = try requested.map { range -> UnsafeRawBufferPointer in
            guard let offset = page.locate(range) else { throw Failure.invalidRange }
            return UnsafeRawBufferPointer(start: page.storage.address + offset, count: range.count)
        }
        try lock.withLock {
            guard file != nil else { throw Failure.closed }
            stats.waitSeconds += Self.elapsed(start)
            stats.bytesServed += requested.reduce(0) { $0 + $1.count }
            complete = true
        }
        return try withExtendedLifetime(page) { try body(bytes) }
    }

    #if os(iOS)
    private func samplePressure() {
        let now = DispatchTime.now().uptimeNanoseconds
        let due = lock.withLock {
            guard now >= lastSample, now - lastSample > 500_000_000 else { return false }
            lastSample = now
            return true
        }
        if due { adjust(MemoryGovernor.shared.snapshot().tier) }
    }

    private func adjust(_ tier: MemoryPressureTier) {
        lock.withLock {
            suppressHints = tier >= .warning
            budget = suppressHints ? 0 : tier == .elevated ? cacheBytes / 2 : cacheBytes
            while retained > budget { evict(0) }
            if suppressHints { discardIdle() }
            track()
        }
    }
    #endif

    private func discardIdle() {
        spare = nil
        if reading { discardAfterRead = true }
        else { current = nil }
        if let page = hint {
            if page.ready.wait(timeout: .now()) == .success { hint = nil }
            else { page.cancel() }
        }
    }

    func trim() {
        // An explicit trim drains any cancelled read before returning. The
        // governor's pressure callback above must never wait for storage.
        let pending = lock.withLock {
            while !cache.isEmpty { evict(cache.count - 1) }
            discardIdle()
            track()
            return hint
        }
        if let pending {
            pending.ready.wait()
            lock.withLock {
                if hint === pending { hint = nil }
                track()
            }
        }
    }

    func close() {
        #if os(iOS)
        let token = lock.withLock { let old = responder; responder = nil; return old }
        if let token { MemoryGovernor.shared.unregisterResponder(token) }
        #endif
        lock.withLock {
            file = nil
            current?.cancel()
            hint?.cancel()
            hint = nil
            spare = nil
            while !cache.isEmpty { evict(cache.count - 1) }
            if !reading { current = nil }
            track()
        }
    }
}
