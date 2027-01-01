import CryptoKit
import Foundation
import XCTest
import llama
@testable import Veloxity

final class ExtendedMemoryTests: XCTestCase {
    func testMetalFusionCountersRequireAnOptInAndMonotonicSnapshot() {
        XCTAssertNil(MetalFusionProbe(enabled:false))
        #if targetEnvironment(simulator)
        XCTAssertNil(MetalFusionProbe(enabled:true))
        #endif
        let prior:[String:UInt64] = ["Norm":10,"MoE":4]
        XCTAssertEqual(MetalFusionProbe.difference(from:prior,to:["Norm":13,"MoE":4]),["Norm":3])
        XCTAssertEqual(MetalFusionProbe.difference(from:prior,to:prior),[:])
        XCTAssertNil(MetalFusionProbe.difference(from:prior,to:["Norm":9,"MoE":4]))
        XCTAssertNil(MetalFusionProbe.difference(from:prior,to:["Norm":13]))
    }

    func testPagedAttention() throws {
        // Odd vector sizes and a chunk crossing several pages exercise Q4
        // packing, GQA, the causal mask and partial terminal pages together.
        let dim = 7, kv = 3, group = 2, count = 17
        let width = dim * kv, qWidth = width * group
        let keys = (0..<(count * width)).map { sinf(Float($0) * 0.17) }
        let values = (0..<(count * width)).map { cosf(Float($0) * 0.21) }
        let queries = (0..<(count * qWidth)).map { sinf(Float($0) * 0.13) }
        let scale: Float = 1 / sqrt(Float(dim))
        var exact = [Float](repeating: 0, count: queries.count)
        for token in 0..<count {
            for h in 0..<(kv * group) {
                let q = token * qWidth + h * dim, k = h / group * dim
                var scores: [Float] = []
                for row in 0...token {
                    var dot: Float = 0
                    for j in 0..<dim { dot += queries[q+j] * keys[row*width+k+j] }
                    scores.append(dot * scale)
                }
                let maxScore = try XCTUnwrap(scores.max())
                let weights = scores.map { expf($0 - maxScore) }
                let total = weights.reduce(0, +)
                for row in 0...token {
                    for j in 0..<dim { exact[q+j] += weights[row] * values[row*width+k+j] / total }
                }
            }
        }
        for p: ExtendedMemorySettings.Precision in [.f16, .q8, .q4] {
            let budget = 4 * 2 * (p == .f16 ? 42 : p == .q8 ? 23 : 13)
            let cache = try PagedKVCache(layers: 1, kvHeads: kv, headDim: dim, blockSize: 4,
                                         hotBytes: budget, maxTokens: count, precision: p)
            for i in 0..<count {
                let rows = (i*width)..<((i+1)*width)
                try cache.append(layer: 0, position: i, key: Array(keys[rows]), value: Array(values[rows]))
            }
            let output = try cache.attention(layer: 0, position: 0, query: queries, scale: scale, count: count)
            XCTAssertEqual(output.count, exact.count)
            let tolerance: Float = p == .f16 ? 0.002 : p == .q8 ? 0.018 : 0.22
            XCTAssertLessThan(zip(output, exact).map { abs($0 - $1) }.max() ?? .infinity, tolerance)
            XCTAssertEqual(cache.metrics.misses, 4)
            XCTAssertEqual(cache.metrics.evictions, 4)
            XCTAssertEqual(cache.metrics.bytesWritten, 4 * (budget + 28))
            XCTAssertEqual(cache.metrics.bytesRead, cache.metrics.bytesWritten)
            XCTAssertEqual(cache.metrics.peakHotBytes, budget)
            for i in 0..<count {
                let range = (i*qWidth)..<((i+1)*qWidth)
                let single = try cache.attention(layer: 0, position: i, query: Array(queries[range]), scale: scale)
                XCTAssertLessThan(zip(output[range], single).map { abs($0 - $1) }.max() ?? .infinity, 0.00002)
            }
            XCTAssertEqual(cache.metrics.bytesWritten, cache.metrics.coldBytes)
        }
    }

    func testSessionLifecycleAndBudgets() throws {
        let cache = try PagedKVCache(layers: 2, kvHeads: 1, headDim: 1, blockSize: 2,
                                     hotBytes: 16, maxTokens: 8, precision: .f16, diskBytes: 36)
        XCTAssertThrowsError(try cache.append(layer: 0, position: 1, key: [0], value: [1]))
        XCTAssertThrowsError(try cache.append(layer: 0, position: 0, key: [.nan], value: [1]))
        for layer in 0...1 {
            for i in 0...1 {
                try cache.append(layer: layer, position: i, key: [Float(i)], value: [Float(layer + i)])
            }
        }
        XCTAssertEqual(cache.metrics.bytesWritten, 0)
        try cache.trim()
        XCTAssertEqual(cache.metrics.coldBytes, 36)
        XCTAssertEqual(cache.metrics.hotBytes, 8)
        XCTAssertThrowsError(try cache.append(layer: 1, position: 2, key: [1], value: [2])) {
            guard case PagedKVCache.Failure.diskLimit = $0 else { return XCTFail("Expected disk limit") }
        }
        for layer in 0...1 {
            let result = try cache.attention(layer: layer, position: 1, query: [1000], scale: 1000)
            XCTAssertEqual(result, [Float(layer + 1)])
        }
        try cache.reset()
        XCTAssertEqual(cache.metrics.hotBytes, 0)
        XCTAssertEqual(cache.metrics.coldBytes, 0)
        XCTAssertThrowsError(try cache.attention(layer: 0, position: 0, query: [0], scale: 1))
        try cache.append(layer: 0, position: 0, key: [1], value: [3])
        XCTAssertEqual(try cache.attention(layer: 0, position: 0, query: [1], scale: 1), [3])
        cache.close()
        cache.close()
        XCTAssertThrowsError(try cache.reset())
    }

    /// Observe the native graph directly. GGML's top-k view can have a
    /// non-contiguous row stride. The router logits are a fallback if this
    /// backend folds the top-k node into the following gather operation.
    private final class RouteProbe {
        var selected = [[Int]]()
        var ranked = [[Int]]()

        static let callback: ggml_backend_sched_eval_callback = { node, ask, userData in
            guard let node, let userData, let rawName = ggml_get_name(node) else { return false }
            let name = String(cString: rawName).split(separator: "-").first
            let top = name == "ffn_moe_topk"
            guard top || name == "ffn_moe_logits" else { return false }
            if ask { return true }
            let tensor = node.pointee
            let columns = Int(tensor.ne.0)
            guard columns == (top ? 2 : 4), tensor.ne.1 > 0, tensor.nb.0 == 4 else { return true }
            let offset = (Int(tensor.ne.1) - 1) * tensor.nb.1
            guard offset + columns * 4 <= ggml_nbytes(node) else { return true }
            let state = Unmanaged<RouteProbe>.fromOpaque(userData).takeUnretainedValue()
            if top, tensor.type == GGML_TYPE_I32 {
                var ids = [Int32](repeating: 0, count: columns)
                ggml_backend_tensor_get(node, &ids, offset, columns * 4)
                state.selected.append(ids.map(Int.init))
            } else if !top, tensor.type == GGML_TYPE_F32 {
                var scores = [Float](repeating: 0, count: columns)
                ggml_backend_tensor_get(node, &scores, offset, columns * 4)
                state.ranked.append(Array(scores.indices.sorted { scores[$0] > scores[$1] }.prefix(2)))
            }
            return true
        }
    }

    private struct Trace {
        let prompt: [Int32]
        var greedy: [Int32] = []
        var routes: [[[Int]]] = []
        var logits: [[Float]] = []
        var first = 0.0, end = 0.0
        var peak = MemoryGovernor.shared.snapshot().physicalFootprintBytes
        mutating func observe(_ row: [Float], start: Double) throws {
            let best = try XCTUnwrap(row.indices.max { row[$0] < row[$1] })
            XCTAssertTrue(row.allSatisfy(\.isFinite))
            logits.append(row)
            greedy.append(Int32(best))
            end = ProcessInfo.processInfo.systemUptime - start
            if greedy.count == 1 { first = end }
            peak = max(peak, MemoryGovernor.shared.snapshot().physicalFootprintBytes)
        }
        var summary: String {
            let rate = Double(greedy.count - 1) / max(0.000001, end - first)
            return "prompt=\(prompt.count) greedy=\(greedy) first_s=\(first) tokens_s=\(rate) sampled_peak_bytes=\(peak)"
        }
    }

    /// Generate the reference before opening the streaming runtime so its
    /// mapped weights do not count against the streamed footprint.
    private func native(_ file: URL, direct: [Int32]? = nil) throws -> Trace {
        llama_backend_init()
        var mp = llama_model_default_params()
        mp.n_gpu_layers = 0
        mp.load_mode = LLAMA_LOAD_MODE_MMAP
        let model = try XCTUnwrap(llama_model_load_from_file(file.path, mp))
        defer { llama_model_free(model) }
        let vocab = try XCTUnwrap(llama_model_get_vocab(model))
        var cp = llama_context_default_params()
        cp.n_ctx = 512
        cp.n_batch = 128
        cp.n_ubatch = 128
        cp.n_threads = 4
        cp.n_threads_batch = 4
        cp.offload_kqv = false
        cp.op_offload = false
        cp.type_k = GGML_TYPE_F16
        cp.type_v = GGML_TYPE_F16
        let probe = RouteProbe()
        if direct != nil {
            cp.cb_eval = RouteProbe.callback
            cp.cb_eval_user_data = Unmanaged.passUnretained(probe).toOpaque()
        }
        defer { withExtendedLifetime(probe) {} }
        let ctx = try XCTUnwrap(llama_init_from_model(model, cp))
        defer { llama_free(ctx) }
        var trace: Trace
        if let direct {
            trace = Trace(prompt: direct)
        } else {
            let input = "<|im_start|>user\nCount to ten, separated by commas.<|im_end|>\n<|im_start|>assistant\n1, 2,"
            var ids = [Int32](repeating: 0, count: 128)
            let n = llama_tokenize(vocab, input, Int32(input.utf8.count), &ids, 128, true, true)
            guard n > 8, n <= 128 else { throw PagedKVCache.Failure.invalidInput }
            trace = Trace(prompt: Array(ids.prefix(Int(n))))
        }
        let buffer = try XCTUnwrap(llama_batch_ext_init(ctx))
        defer { llama_batch_ext_free(buffer) }
        var pos: Int32 = 0
        let start = ProcessInfo.processInfo.systemUptime
        for _ in 0...6 {
            let tokens = trace.greedy.last.map { [$0] } ?? trace.prompt
            llama_batch_ext_clear(buffer)
            for token in tokens {
                let index = llama_batch_ext_add_token(buffer, 0, token)
                guard index >= 0 else { throw PagedKVCache.Failure.invalidInput }
                llama_batch_ext_set_pos(buffer, index, &pos)
                pos += 1
            }
            llama_batch_ext_set_output_logits(buffer, Int32(tokens.count - 1), true)
            probe.selected.removeAll()
            probe.ranked.removeAll()
            guard llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, buffer) == 0 else {
                throw PagedKVCache.Failure.invalidInput
            }
            let ptr = try XCTUnwrap(llama_get_logits_ith(ctx, -1))
            let row = Array(UnsafeBufferPointer(start: ptr, count: Int(llama_vocab_n_tokens(vocab))))
            try trace.observe(row, start: start)
            if direct != nil {
                let routes = probe.selected.count == 2 ? probe.selected : probe.ranked
                XCTAssertEqual(routes.count, 2, "Expected both native MoE routing layers")
                trace.routes.append(routes)
            }
        }
        return trace
    }

    private func fixture(_ name: String) throws -> URL {
        let local = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: local.path) { return local }
        #if targetEnvironment(simulator)
        let shared = URL(fileURLWithPath: "/tmp/xyInk").appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: shared.path) { return shared }
        #endif
        throw XCTSkip("Place \(name) in the app's temporary directory for the optional GGUF comparison.")
    }

    private func digest(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Deterministic two-layer synthetic graph. This measures routing and
    /// arithmetic, not language quality or large expert working sets.
    /// Generate with scripts/inference/make_moe_fixture.py before running.
    func testQwenMoEParity() throws {
        let file = try fixture("qwen3moe-fixture.gguf")
        guard try digest(file) == "a3dd19c57416542e68514d5bf19220eed7ba28c9031b1c527831e50577448477" else {
            return XCTFail("Synthetic GGUF fixture SHA-256 mismatch")
        }
        let reference = try native(file, direct: [65, 42, 75, 120, 0, 77, 42, 112, 97, 114, 105, 116, 121])
        // Independently evaluated with a dense FP32 reference and FP16 KV.
        XCTAssertEqual(reference.greedy, [61, 33, 61, 33, 33, 33, 61])
        try verify(file, reference: reference, hot: 1024, weights: 2 << 20)
    }

    func testQwenStreamedParity() throws {
        let file = try fixture("qwen-stream.gguf")
        guard try digest(file) == "ca59ca7f13d0e15a8cfa77bd17e65d24f6844b554a7b6c12e07a5f89ff76844e" else {
            return XCTFail("Test fixture SHA-256 mismatch")
        }
        try verify(file, reference: native(file), hot: 96 << 10, weights: 32 << 20)
    }

    private func verify(_ file: URL, reference: Trace, hot: Int, weights: Int) throws {
        let decoder = try StreamedDecoder(url: file, maxTokens: 512, weightCacheBytes: weights,
                                          hotKVBytes: hot, precision: .f16, diskBytes: 16 << 20)
        defer { decoder.close() }
        var trace = Trace(prompt: reference.prompt)
        let start = ProcessInfo.processInfo.systemUptime
        try trace.observe(decoder.decode(trace.prompt, position: 0), start: start)
        if !reference.routes.isEmpty { trace.routes.append(decoder.expertRoutes) }
        // Teacher-force the same native greedy prefix so a near tie cannot
        // turn subsequent comparisons into tests of two different prompts.
        for (i, token) in reference.greedy.dropLast().enumerated() {
            try trace.observe(decoder.decode(token, position: reference.prompt.count + i), start: start)
            if !reference.routes.isEmpty { trace.routes.append(decoder.expertRoutes) }
        }
        var cosines: [Double] = []
        for (lhs, rhs) in zip(trace.logits, reference.logits) {
            XCTAssertEqual(lhs.count, rhs.count)
            var dot = 0.0, l2 = 0.0, r2 = 0.0
            for (a, b) in zip(lhs, rhs) {
                dot += Double(a) * Double(b)
                l2 += Double(a) * Double(a)
                r2 += Double(b) * Double(b)
            }
            cosines.append(dot / sqrt(l2 * r2))
        }
        let kv = decoder.kv.metrics
        var report = "native \(reference.summary)\nstreamed \(trace.summary)\ncosines=\(cosines)\nkv=\(kv)\nweights=\(decoder.weights.metrics)"
        let reads = decoder.weights.metrics
        report += "\nread_s=\(kv.readSeconds + reads.readSeconds) cache_hits=\(reads.cacheHits) prefetch_hits=\(reads.prefetchHits)"
        if !reference.routes.isEmpty {
            report += "\nnative_routes=\(reference.routes) streamed_routes=\(trace.routes)"
            report += "\nselections=\(decoder.expertSelections) expert_projections=\(decoder.expertProjections)"
            report += " expert_cache_hits=\(reads.expertCacheHits)"
            XCTAssertEqual(trace.routes, reference.routes)
            XCTAssertEqual(trace.greedy, reference.greedy)
            XCTAssertEqual(decoder.expertSelections, (reference.prompt.count + reference.greedy.count - 1) * 2 * 2)
            XCTAssertGreaterThan(decoder.expertProjections, 0)
            XCTAssertLessThan(decoder.expertProjections, decoder.expertSelections)
            XCTAssertGreaterThan(reads.expertCacheHits, 0)
        }
        print(report)
        let attachment = XCTAttachment(string: report)
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertGreaterThan(cosines.min() ?? 0, 0.98)
        XCTAssertGreaterThanOrEqual(zip(trace.greedy, reference.greedy).filter { $0 == $1 }.count, 5)
        XCTAssertGreaterThan(kv.misses, 0)
        XCTAssertGreaterThan(kv.bytesRead, 0)
        XCTAssertLessThanOrEqual(kv.peakHotBytes, hot)
    }
}
