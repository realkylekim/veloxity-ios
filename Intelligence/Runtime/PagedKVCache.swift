import Accelerate
import CryptoKit
import Darwin
import Foundation

/// Owned by a single serial decoder. Only the newest pages are resident.
/// A full attention scan never promotes a cold page or rewrites it on a miss.
nonisolated final class PagedKVCache {
    enum Failure: Error {
        case invalidConfiguration, invalidInput, contextLimit, diskLimit, invalidPage, closed
    }

    struct Metrics: Sendable {
        var hotBytes = 0, peakHotBytes = 0, coldBytes = 0
        var bytesRead = 0, bytesWritten = 0, evictions = 0
        var hits = 0, misses = 0
        var readSeconds = 0.0, writeSeconds = 0.0
    }

    private final class Page {
        var bytes: Data
        init(size: Int) { bytes = Data(count: size) }
    }

    private final class Layer {
        var count = 0
        var hot: [Int: Page] = [:]
        // Offsets, not file handles or plaintext, in monotonically increasing page order.
        var cold: [Int] = []
    }

    private let layers: [Layer]
    private let kvHeads, headDim, width, vectorBytes, pageBytes, hotPages, diskBytes, maxTokens: Int
    private let precision: ExtendedMemorySettings.Precision
    let blockSize: Int
    private(set) var metrics = Metrics()
    private var secret: SymmetricKey? = SymmetricKey(size: .bits256)
    private var fd: Int32 = -1

    init(layers: Int, kvHeads: Int, headDim: Int, blockSize: Int = 128,
         hotBytes: Int, maxTokens: Int, precision: ExtendedMemorySettings.Precision = .q8,
         diskBytes: Int = 1 << 30) throws {
        guard (1...2048).contains(layers), (1...2048).contains(kvHeads),
              (1...8192).contains(headDim), headDim * kvHeads <= 65536,
              blockSize > 0, hotBytes > 0, diskBytes >= 0, (1...Int(Int32.max)).contains(maxTokens)
        else { throw Failure.invalidConfiguration }
        self.kvHeads = kvHeads
        self.headDim = headDim
        width = headDim * kvHeads
        self.precision = precision
        self.diskBytes = diskBytes
        self.maxTokens = maxTokens
        let scales = 2 * ((width + 31) / 32)
        switch precision {
        case .f16: vectorBytes = 2 * width
        case .q8: vectorBytes = scales + width
        case .q4: vectorBytes = scales + (width + 1) / 2
        }
        // Always leave room for one active append page per layer. Limit the
        // transient decoded tile to 4 MiB even for unusually wide heads.
        let rows = min(blockSize, 128, maxTokens, 524288 / width, hotBytes / layers / (2 * vectorBytes))
        guard rows > 0 else { throw Failure.invalidConfiguration }
        self.blockSize = rows
        pageBytes = rows * 2 * vectorBytes
        hotPages = hotBytes / layers / pageBytes
        self.layers = (0..<layers).map { _ in Layer() }
    }

    deinit { close() }

    func close() {
        secret = nil
        if fd >= 0 { _ = Darwin.close(fd); fd = -1 }
        for layer in layers {
            layer.hot.removeAll()
            layer.cold.removeAll()
            layer.count = 0
        }
        metrics.hotBytes = 0
        metrics.coldBytes = 0
    }

    func reset() throws {
        guard secret != nil else { throw Failure.closed }
        close()
        secret = SymmetricKey(size: .bits256)
        metrics = Metrics()
    }

    /// On memory pressure, flush complete pages only. Never spill a mutable
    /// tail or keep a dirty copy of an already written block.
    func trim() throws {
        guard secret != nil else { throw Failure.closed }
        for (index, layer) in layers.enumerated() {
            while layer.cold.count < layer.count / blockSize {
                guard sealedBytes <= diskBytes - metrics.coldBytes else { return }
                try evict(index)
            }
        }
    }

    func append(layer index: Int, position: Int, key: [Float], value: [Float]) throws {
        guard secret != nil else { throw Failure.closed }
        guard position < maxTokens else { throw Failure.contextLimit }
        guard layers.indices.contains(index), position == layers[index].count,
              key.count == width, value.count == width,
              key.allSatisfy({ abs($0) <= 65504 }), value.allSatisfy({ abs($0) <= 65504 })
        else { throw Failure.invalidInput }
        let layer = layers[index], number = position / blockSize
        let row = position % blockSize
        if row == 0 {
            if layer.hot.count >= hotPages { try evict(index) }
            layer.hot[number] = Page(size: pageBytes)
            metrics.hotBytes += pageBytes
            metrics.peakHotBytes = max(metrics.peakHotBytes, metrics.hotBytes)
        }
        guard let page = layer.hot[number] else { throw Failure.invalidPage }
        page.bytes.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            let offset = row * 2 * vectorBytes
            pack(key, raw, offset)
            pack(value, raw, offset + vectorBytes)
        }
        layer.count += 1
    }

    /// Process one decode token or an entire causal prefill chunk. Position
    /// is the first row of the chunk. Read and decrypt each cold page once.
    func attention(layer index: Int, position: Int, query: [Float], scale: Float, count: Int = 1) throws -> [Float] {
        guard secret != nil else { throw Failure.closed }
        guard layers.indices.contains(index), (1...64).contains(count),
              position >= 0, position <= layers[index].count - count,
              !query.isEmpty, query.count % (width * count) == 0, query.count <= 1 << 23,
              query.count / headDim / count <= 4096, query.allSatisfy(\.isFinite), scale.isFinite
        else { throw Failure.invalidInput }
        let heads = query.count / headDim, group = heads / kvHeads / count
        let layer = layers[index], last = (position + count - 1) / blockSize
        let capacity = min(position + count, blockSize)
        let groupRows = group * count
        let queries = reorder(query, count: count, group: group, toHeadMajor: true)
        var tile = [Float](repeating: 0, count: capacity * 2 * width)
        var logits = [Float](repeating: 0, count: min(8192, groupRows) * capacity)
        var peaks = [Float](repeating: -.infinity, count: heads)
        var totals = [Float](repeating: 0, count: heads)
        var output = [Float](repeating: 0, count: query.count)
        for number in 0...last {
            try Task.checkCancellation()
            let offset = position - number * blockSize
            let rows = min(blockSize, offset + count)
            let bytes: Data
            if let page = layer.hot[number] {
                bytes = page.bytes
                metrics.hits += 1
            } else {
                bytes = try load(index, number)
                metrics.misses += 1
            }
            bytes.withUnsafeBytes { raw in unpack(raw, rows * 2, &tile) }
            try tile.withUnsafeBufferPointer { kv in
                try queries.withUnsafeBufferPointer { q in
                    try output.withUnsafeMutableBufferPointer { out in
                        try logits.withUnsafeMutableBufferPointer { scores in
                            for h in 0..<kvHeads {
                                for first in stride(from: 0, to: groupRows, by: 8192) {
                                    let start = h * groupRows + first
                                    try accumulate(k: kv.baseAddress! + h * headDim,
                                                   q: q.baseAddress! + start * headDim,
                                                   dst: out.baseAddress! + start * headDim,
                                                   s: scores.baseAddress!, rows: rows,
                                                   batch: min(8192, groupRows - first),
                                                   scale: scale, offset: offset, start: start,
                                                   first: first, group: group, peaks: &peaks, totals: &totals)
                                }
                            }
                        }
                    }
                }
            }
        }
        try output.withUnsafeMutableBufferPointer { out in
            for h in 0..<heads {
                guard totals[h].isFinite, totals[h] > 0 else { throw Failure.invalidInput }
                let result = out.baseAddress! + h * headDim
                var inv = 1 / totals[h]
                vDSP_vsmul(result, 1, &inv, result, 1, vDSP_Length(headDim))
            }
        }
        return reorder(output, count: count, group: group, toHeadMajor: false)
    }

    // [token, kvHead, group, dim] ↔ [kvHead, token, group, dim]. Each
    // contiguous matrix of queries can then share the same tile of K and V.
    private func reorder(_ input: [Float], count: Int, group: Int, toHeadMajor: Bool) -> [Float] {
        guard count > 1, kvHeads > 1 else { return input }
        let stride = group * headDim
        var result = [Float](repeating: 0, count: input.count)
        input.withUnsafeBufferPointer { source in
            result.withUnsafeMutableBufferPointer { target in
                for t in 0..<count {
                    for h in 0..<kvHeads {
                        let a = (t * kvHeads + h) * stride, b = (h * count + t) * stride
                        let dst = target.baseAddress! + (toHeadMajor ? b : a)
                        dst.update(from: source.baseAddress! + (toHeadMajor ? a : b), count: stride)
                    }
                }
            }
        }
        return result
    }

    /// Online softmax. Rescale the running numerator and denominator when
    /// the current block raises the peak. Exclude future rows before max().
    private func accumulate(k: UnsafePointer<Float>, q: UnsafePointer<Float>, dst: UnsafeMutablePointer<Float>,
                            s: UnsafeMutablePointer<Float>, rows: Int, batch: Int, scale: Float,
                            offset: Int, start: Int, first: Int, group: Int,
                            peaks: inout [Float], totals: inout [Float]) throws {
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans,
                    Int32(batch), Int32(rows), Int32(headDim), scale, q, Int32(headDim),
                    k, Int32(width * 2), 0, s, Int32(rows))
        for j in 0..<batch {
            let head = start + j, row = s + j * rows
            let visible = min(rows, max(0, offset + (first + j) / group + 1))
            if visible < rows { vDSP_vclr(row + visible, 1, vDSP_Length(rows - visible)) }
            guard visible > 0 else { continue }
            let n = vDSP_Length(visible)
            var peak: Float = 0
            vDSP_maxv(row, 1, &peak, n)
            guard peak.isFinite else { throw Failure.invalidInput }
            peak = max(peaks[head], peak)
            var factor = expf(peaks[head] - peak)
            var shift = -peak, count = Int32(visible)
            peaks[head] = peak
            vDSP_vsadd(row, 1, &shift, row, 1, n)
            vvexpf(row, row, &count)
            var sum: Float = 0
            vDSP_sve(row, 1, &sum, n)
            totals[head] = totals[head] * factor + sum
            let partial = dst + j * headDim
            vDSP_vsmul(partial, 1, &factor, partial, 1, vDSP_Length(headDim))
        }
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans,
                    Int32(batch), Int32(headDim), Int32(rows), 1, s, Int32(rows),
                    k + width, Int32(width * 2), 1, dst, Int32(headDim))
    }

    // MARK: - Same representation at both tiers

    /// Each 32-element group stores its maximum magnitude as FP16 followed
    /// by signed, biased samples. K and V have independent scales.
    private func pack(_ x: [Float], _ raw: UnsafeMutableRawBufferPointer, _ offset: Int) {
        if precision == .f16 {
            for i in x.indices { raw.storeBytes(of: Float16(x[i]), toByteOffset: offset + i * 2, as: Float16.self) }
            return
        }
        let q8 = precision == .q8, limit = q8 ? 127 : 7
        var cursor = offset
        for begin in stride(from: 0, to: width, by: 32) {
            let end = min(width, begin + 32)
            var peak: Float = 0
            for i in begin..<end { peak = max(peak, abs(x[i])) }
            raw.storeBytes(of: Float16(peak), toByteOffset: cursor, as: Float16.self)
            cursor += 2
            let factor = peak >= Float(Float16.leastNonzeroMagnitude) * 0.5 ? Float(limit) / peak : 0
            for i in begin..<end {
                let q = UInt8(Int((x[i] * factor).rounded()) + limit + 1)
                if q8 {
                    raw[cursor] = q
                    cursor += 1
                } else if i & 1 == 0 {
                    raw[cursor] = q
                } else {
                    raw[cursor] |= q << 4
                    cursor += 1
                }
            }
        }
    }

    private func unpack(_ bytes: UnsafeRawBufferPointer, _ vectors: Int, _ target: inout [Float]) {
        if precision == .f16 {
            for i in 0..<(vectors * width) {
                target[i] = Float(bytes.loadUnaligned(fromByteOffset: 2 * i, as: Float16.self))
            }
            return
        }
        let q8 = precision == .q8, limit: Float = q8 ? 127 : 7
        for v in 0..<vectors {
            var cursor = v * vectorBytes
            for begin in stride(from: 0, to: width, by: 32) {
                let count = min(32, width - begin)
                let scale = Float(bytes.loadUnaligned(fromByteOffset: cursor, as: Float16.self)) / limit
                cursor += 2
                let out = v * width + begin
                if q8 {
                    for i in 0..<count { target[out+i] = (Float(bytes[cursor+i]) - 128) * scale }
                    cursor += count
                } else {
                    for i in 0..<count {
                        let pair = bytes[cursor + i / 2]
                        target[out+i] = (Float(i & 1 == 0 ? pair & 15 : pair >> 4) - 8) * scale
                    }
                    cursor += (count + 1) / 2
                }
            }
        }
    }

    // MARK: - Session-only authenticated spill

    private var sealedBytes: Int { pageBytes + 12 + 16 } // GCM nonce and tag

    private func openScratch() throws {
        guard fd < 0 else { return }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        let file = Darwin.open(path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // No directory entry survives to be backed up, reused or left behind
        // after a process kill. Never write until unlink succeeds.
        guard Darwin.unlink(path) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            _ = Darwin.close(file)
            throw error
        }
        _ = fcntl(file, F_NOCACHE, 1)
        fd = file
    }

    private func identity(_ layer: Int, _ number: Int) -> Data {
        withUnsafeBytes(of: UInt64(layer) << 32 | UInt64(number)) { Data($0) }
    }

    private func evict(_ index: Int) throws {
        try Task.checkCancellation()
        let layer = layers[index], number = layer.cold.count
        guard let secret, let page = layer.hot[number], layer.count / blockSize > number
        else { throw Failure.invalidPage }
        guard sealedBytes <= diskBytes - metrics.coldBytes else { throw Failure.diskLimit }
        try openScratch()
        let box = try AES.GCM.seal(page.bytes, using: secret, authenticating: identity(index, number))
        guard let record = box.combined, record.count == sealedBytes else { throw Failure.invalidPage }
        let offset = metrics.coldBytes
        try record.withUnsafeBytes { bytes in
            let start = DispatchTime.now().uptimeNanoseconds
            defer { metrics.writeSeconds += Double(DispatchTime.now().uptimeNanoseconds - start) * 1e-9 }
            var done = 0
            while done < bytes.count {
                let n = pwrite(fd, bytes.baseAddress! + done, bytes.count - done, off_t(offset + done))
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                done += n
                metrics.bytesWritten += n
            }
        }
        layer.cold.append(offset)
        layer.hot.removeValue(forKey: number)
        metrics.coldBytes += sealedBytes
        metrics.hotBytes -= pageBytes
        metrics.evictions += 1
    }

    private func load(_ index: Int, _ number: Int) throws -> Data {
        let layer = layers[index]
        guard let secret, fd >= 0, layer.cold.indices.contains(number) else { throw Failure.invalidPage }
        let offset = layer.cold[number]
        var record = Data(count: sealedBytes)
        try record.withUnsafeMutableBytes { bytes in
            let start = DispatchTime.now().uptimeNanoseconds
            defer { metrics.readSeconds += Double(DispatchTime.now().uptimeNanoseconds - start) * 1e-9 }
            var done = 0
            while done < bytes.count {
                let n = pread(fd, bytes.baseAddress! + done, bytes.count - done, off_t(offset + done))
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw Failure.invalidPage }
                done += n
                metrics.bytesRead += n
            }
        }
        let box = try AES.GCM.SealedBox(combined: record)
        return try AES.GCM.open(box, using: secret, authenticating: identity(index, number))
    }
}
