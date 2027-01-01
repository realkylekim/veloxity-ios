import Accelerate
import Foundation
import llama

/// Single-sequence CPU evaluator. LocalEngine owns it exclusively. Only GGUF
/// metadata, bounded activation tiles and the active KV pages live in RAM.
/// Tokenization, sampling, templates and stop conditions stay in LocalEngine.
nonisolated final class StreamedDecoder {
    enum Failure: Error {
        case unsupported, malformed, invalidBudget, invalidPosition, numerical, closed
    }

    struct Metadata {
        let architecture: String
        let contextLength, vocabSize, layerCount, kvHeads, headDim, heads, width, ffn, maxRowBytes: Int
        let expertCount, expertsUsed: Int
    }

    private struct Tensor {
        let type: ggml_type
        let columns, rows, stride: Int
        let start: UInt64
        let planes: Int
        let expert: Bool

        /// GGUF stores the experts as planes after the two matrix axes.
        /// One slice inherits the original quantized row stride.
        func slice(_ id: Int) throws -> Tensor {
            guard expert, (0..<planes).contains(id) else { throw Failure.malformed }
            return Tensor(type: type, columns: columns, rows: rows, stride: stride,
                          start: start + UInt64(id * rows * stride), planes: 1, expert: true)
        }

        func range(_ first: Int, _ count: Int) -> StreamedWeights.Range {
            .init(offset: start + UInt64(first * stride), count: count * stride, expert: expert)
        }
    }

    private struct Layer {
        let inputNorm, q, k, v, output, postNorm, gate, up, down: Tensor
        let qBias, kBias, vBias, qNorm, kNorm, router: Tensor?
    }

    private struct Layout {
        let info: Metadata
        let blocks: [Layer]
        let embedding, finalNorm, output: Tensor
        let ropeFactors: Tensor?
        let epsilon, base: Float

        static func load(_ url: URL) throws -> Layout {
            guard url.isFileURL,
                  let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size >= 32,
                  let gg = gguf_init_from_file(url.path, gguf_init_params(no_alloc: true, ctx: nil))
            else { throw Failure.malformed }
            defer { gguf_free(gg) }
            let id = gguf_find_key(gg, "general.architecture")
            guard id >= 0, gguf_get_kv_type(gg, id) == GGUF_TYPE_STRING,
                  let name = gguf_get_val_str(gg, id) else { throw Failure.malformed }
            let arch = String(cString: name)
            guard ["llama", "qwen2", "qwen3", "qwen3moe"].contains(arch) else { throw Failure.unsupported }
            let routed = arch == "qwen3moe"
            let qkNorm = arch == "qwen3" || routed
            func key(_ suffix: String) -> Int64 { gguf_find_key(gg, arch + "." + suffix) }
            func number(_ suffix: String, fallback: Int? = nil) throws -> Int {
                let i = key(suffix)
                if i < 0, let fallback { return fallback }
                guard i >= 0, gguf_get_kv_type(gg, i) == GGUF_TYPE_UINT32 else { throw Failure.malformed }
                return Int(gguf_get_val_u32(gg, i))
            }
            func real(_ suffix: String, fallback: Float) throws -> Float {
                let i = key(suffix)
                if i < 0 { return fallback }
                guard gguf_get_kv_type(gg, i) == GGUF_TYPE_FLOAT32 else { throw Failure.malformed }
                let value = gguf_get_val_f32(gg, i)
                guard value.isFinite, value > 0 else { throw Failure.malformed }
                return value
            }
            // Fail closed on variants whose attention mathematics differ.
            let scaling = key("rope.scaling.type")
            if scaling >= 0 {
                guard gguf_get_kv_type(gg, scaling) == GGUF_TYPE_STRING,
                      String(cString: gguf_get_val_str(gg, scaling)) == "none" else { throw Failure.unsupported }
            }
            for unsupported in ["attention.sliding_window", "attention.scale", "attention.logit_softcapping",
                                "final_logit_softcapping", "rope.scale_linear",
                                "residual_scale", "embedding_scale", "logit_scale"] where key(unsupported) >= 0 {
                throw Failure.unsupported
            }
            if key("attention.causal") >= 0 {
                let causal = key("attention.causal")
                guard gguf_get_kv_type(gg, causal) == GGUF_TYPE_BOOL,
                      gguf_get_val_bool(gg, causal) else { throw Failure.unsupported }
            }
            let n = try number("block_count")
            let length = try number("context_length")
            let width = try number("embedding_length")
            let expertCount = try number("expert_count", fallback: 0)
            let expertsUsed = try number("expert_used_count", fallback: 0)
            let ffn: Int
            if routed {
                // Qwen3MoE uses normalized top-k softmax at every layer. Do
                // not silently interpret a grouped/shared or sigmoid router.
                guard (2...512).contains(expertCount), (1...min(32, expertCount)).contains(expertsUsed),
                      try number("expert_gating_func", fallback: 1) == 1,
                      try real("expert_weights_scale", fallback: 1) == 1 else { throw Failure.unsupported }
                let norm = key("expert_weights_norm")
                if norm >= 0 {
                    guard gguf_get_kv_type(gg, norm) == GGUF_TYPE_BOOL,
                          gguf_get_val_bool(gg, norm) else { throw Failure.unsupported }
                }
                for variant in ["leading_dense_block_count", "expert_shared_count", "expert_group_count",
                                "expert_group_used_count", "expert_latent_length", "expert_shared_feed_forward_length",
                                "expert_chunk_feed_forward_length"] {
                    guard try number(variant, fallback: 0) == 0 else { throw Failure.unsupported }
                }
                ffn = try number("expert_feed_forward_length")
            } else {
                guard expertCount == 0, expertsUsed == 0 else { throw Failure.unsupported }
                ffn = try number("feed_forward_length")
            }
            let heads = try number("attention.head_count")
            let kv = try number("attention.head_count_kv", fallback: heads)
            guard (1...256).contains(n), (1...16_777_216).contains(length),
                  (1...32768).contains(width), (1...131072).contains(ffn),
                  (1...256).contains(heads), (1...heads).contains(kv), heads % kv == 0
            else { throw Failure.unsupported }
            let dim = try number("attention.key_length", fallback: width / heads)
            guard (2...512).contains(dim), dim.isMultiple(of: 2), dim * kv <= 65536,
                  key("attention.key_length") >= 0 || width.isMultiple(of: heads),
                  try number("attention.value_length", fallback: dim) == dim,
                  try number("rope.dimension_count", fallback: dim) == dim else { throw Failure.unsupported }
            let data = gguf_get_data_offset(gg)
            guard data > 0, data < size else { throw Failure.malformed }
            var used = Set<Int64>()
            var maxRow = 0
            func tensor(_ name: String, _ columns: Int, _ rows: Int = 1, planes: Int = 1) throws -> Tensor {
                let i = gguf_find_tensor(gg, name)
                guard i >= 0, let dims = gguf_get_tensor_ne(gg, i),
                      dims[0] == columns, dims[1] == rows, dims[2] == planes, dims[3] == 1
                else { throw Failure.unsupported }
                let type = gguf_get_tensor_type(gg, i)
                guard let traits = ggml_get_type_traits(type), traits.pointee.blck_size > 0,
                      columns.isMultiple(of: Int(traits.pointee.blck_size)),
                      type == GGML_TYPE_F32 || traits.pointee.to_float != nil else { throw Failure.unsupported }
                let stride = ggml_row_size(type, Int64(columns))
                let bytes = gguf_get_tensor_size(gg, i)
                let offset = gguf_get_tensor_offset(gg, i)
                guard stride > 0, bytes == stride * rows * planes, offset >= 0, offset <= size - data,
                      bytes <= size - data - offset else { throw Failure.malformed }
                used.insert(i)
                maxRow = max(maxRow, stride)
                return Tensor(type: type, columns: columns, rows: rows, stride: stride, start: UInt64(data + offset),
                              planes: planes, expert: planes > 1)
            }
            let embeddingID = gguf_find_tensor(gg, "token_embd.weight")
            guard embeddingID >= 0, let dims = gguf_get_tensor_ne(gg, embeddingID),
                  (1...1_048_576).contains(dims[1]) else { throw Failure.malformed }
            let vocab = Int(dims[1])
            let tokens = gguf_find_key(gg, "tokenizer.ggml.tokens")
            guard tokens >= 0, gguf_get_kv_type(gg, tokens) == GGUF_TYPE_ARRAY,
                  gguf_get_arr_type(gg, tokens) == GGUF_TYPE_STRING,
                  gguf_get_arr_n(gg, tokens) == vocab,
                  try number("vocab_size", fallback: vocab) == vocab else { throw Failure.unsupported }
            let embedding = try tensor("token_embd.weight", width, vocab)
            let finalNorm = try tensor("output_norm.weight", width)
            let output = gguf_find_tensor(gg, "output.weight") < 0 ? embedding : try tensor("output.weight", width, vocab)
            let factors = gguf_find_tensor(gg, "rope_freqs.weight") < 0 ? nil : try tensor("rope_freqs.weight", dim / 2)
            let q = heads * dim, k = kv * dim
            var blocks: [Layer] = []
            for index in 0..<n {
                let prefix = "blk.\(index)."
                func matrix(_ field: String, _ input: Int, _ output: Int = 1) throws -> Tensor {
                    try tensor(prefix + field + ".weight", input, output)
                }
                func bias(_ field: String, _ count: Int) throws -> Tensor? {
                    let name = prefix + field + ".bias"
                    return gguf_find_tensor(gg, name) < 0 ? nil : try tensor(name, count)
                }
                func feed(_ field: String, _ input: Int, _ output: Int) throws -> Tensor {
                    if !routed { return try matrix(field, input, output) }
                    return try tensor(prefix + field + "_exps.weight", input, output, planes: expertCount)
                }
                blocks.append(try Layer(
                    inputNorm: matrix("attn_norm", width), q: matrix("attn_q", width, q),
                    k: matrix("attn_k", width, k), v: matrix("attn_v", width, k),
                    output: matrix("attn_output", q, width), postNorm: matrix("ffn_norm", width),
                    gate: feed("ffn_gate", width, ffn), up: feed("ffn_up", width, ffn),
                    down: feed("ffn_down", ffn, width), qBias: bias("attn_q", q),
                    kBias: bias("attn_k", k), vBias: bias("attn_v", k),
                    qNorm: qkNorm ? matrix("attn_q_norm", dim) : nil,
                    kNorm: qkNorm ? matrix("attn_k_norm", dim) : nil,
                    router: routed ? matrix("ffn_gate_inp", width, expertCount) : nil))
            }
            guard used.count == gguf_get_n_tensors(gg) else { throw Failure.unsupported }
            let info = Metadata(architecture: arch, contextLength: length, vocabSize: vocab,
                                layerCount: n, kvHeads: kv, headDim: dim, heads: heads,
                                width: width, ffn: ffn, maxRowBytes: maxRow,
                                expertCount: expertCount, expertsUsed: expertsUsed)
            return try Layout(info: info, blocks: blocks, embedding: embedding, finalNorm: finalNorm,
                              output: output, ropeFactors: factors,
                              epsilon: real("attention.layer_norm_rms_epsilon", fallback: 1e-5),
                              base: real("rope.freq_base", fallback: 10_000))
        }
    }

    static func inspect(_ url: URL) throws -> Metadata { try Layout.load(url).info }
    static func supports(_ url: URL) -> Bool { (try? inspect(url)) != nil }

    private let layout: Layout
    private let tileBytes, limit, chunk: Int
    private var position = 0
    private var needsReset = false
    private var closed = false
    // Last token only. No prompt-length routing log is kept.
    private(set) var expertRoutes: [[Int]] = []
    private(set) var expertSelections = 0
    private(set) var expertProjections = 0
    let weights: StreamedWeights
    let kv: PagedKVCache
    var architecture: String { layout.info.architecture }
    var contextLength: Int { layout.info.contextLength }
    var layerCount: Int { layout.info.layerCount }
    var vocabSize: Int { layout.info.vocabSize }
    var kvHeads: Int { layout.info.kvHeads }
    var headDim: Int { layout.info.headDim }

    init(url: URL, maxTokens: Int, weightCacheBytes: Int, hotKVBytes: Int,
         maxBatchBytes: Int = 1_048_576, precision: ExtendedMemorySettings.Precision = .q8,
         diskBytes: Int = 1 << 30) throws {
        let model = try Layout.load(url)
        let m = model.info
        guard maxTokens > 0, maxTokens <= m.contextLength, maxBatchBytes >= m.maxRowBytes else {
            throw Failure.invalidBudget
        }
        ggml_cpu_init()
        layout = model
        limit = maxTokens
        tileBytes = min(4 << 20, maxBatchBytes)
        // Bound simultaneous activations independently of total prompt length.
        chunk = max(1, min(64, (16 << 20) / (4 * (4*m.width + 3*m.ffn + 4*m.heads*m.headDim))))
        weights = try StreamedWeights(url: url, cacheBytes: weightCacheBytes, maxBatchBytes: maxBatchBytes)
        kv = try PagedKVCache(layers: m.layerCount, kvHeads: m.kvHeads, headDim: m.headDim,
                              hotBytes: hotKVBytes, maxTokens: maxTokens, precision: precision, diskBytes: diskBytes)
    }

    func reset() throws {
        guard !closed else { throw Failure.closed }
        try kv.reset()
        position = 0
        expertRoutes = []
        expertSelections = 0
        expertProjections = 0
        needsReset = false
    }

    func trim() {
        guard !closed else { return }
        weights.trim()
        try? kv.trim()
    }

    func close() {
        guard !closed else { return }
        closed = true
        expertRoutes = []
        kv.close()
        weights.close()
    }

    deinit { close() }

    func decode(_ token: Int32, position: Int, logits: Bool = true) throws -> [Float] {
        try decode([token], position: position, logits: logits)
    }

    /// Commit in token order. A partially written layer must be reset on error.
    func decode(_ tokens: [Int32], position: Int, logits: Bool = true) throws -> [Float] {
        guard !closed else { throw Failure.closed }
        guard !needsReset, !tokens.isEmpty, self.position == position, tokens.count <= limit - position,
              tokens.allSatisfy({ $0 >= 0 && Int($0) < vocabSize }) else { throw Failure.invalidPosition }
        do {
            var result: [Float] = []
            for start in stride(from: 0, to: tokens.count, by: chunk) {
                let end = min(start + chunk, tokens.count)
                result = try evaluate(tokens[start..<end], logits: logits && end == tokens.count)
                self.position += end - start
            }
            return result
        } catch {
            needsReset = true
            throw error
        }
    }

    private func row(_ tensor: Tensor, _ index: Int = 0) throws -> [Float] {
        try weights.withBytes(tensor.range(index, 1)) { data in
            var out = [Float](repeating: 0, count: tensor.columns)
            try out.withUnsafeMutableBufferPointer { target in
                try Self.expand(data, tensor.type, into: target)
            }
            guard out.allSatisfy(\.isFinite) else { throw Failure.numerical }
            return out
        }
    }

    private static func expand(_ src: UnsafeRawBufferPointer, _ type: ggml_type,
                               into dst: UnsafeMutableBufferPointer<Float>) throws {
        guard let input = src.baseAddress, let output = dst.baseAddress else { throw Failure.malformed }
        if type == GGML_TYPE_F32 {
            guard src.count == dst.count * 4 else { throw Failure.malformed }
            UnsafeMutableRawPointer(output).copyMemory(from: input, byteCount: src.count)
        } else {
            guard let convert = ggml_get_type_traits(type)?.pointee.to_float else { throw Failure.unsupported }
            convert(input, output, Int64(dst.count))
        }
    }

    /// X is [tokens, columns] and each contiguous GGUF row is an output
    /// channel. Quantize activations once per projection using ggml's paired
    /// CPU type, then consume each weight tile for the entire prefill batch.
    private func project(_ tensor: Tensor, _ x: [Float], bias: Tensor? = nil,
                         nextProjection: Tensor? = nil) throws -> [Float] {
        let n = tensor.columns, m = tensor.rows, batch = x.count / n
        guard tensor.planes == 1, batch > 0, batch * n == x.count, x.allSatisfy(\.isFinite) else { throw Failure.numerical }
        var out = [Float](repeating: 0, count: batch * m)
        let traits = ggml_get_type_traits_cpu(tensor.type)?.pointee
        let paired = traits?.vec_dot_type ?? GGML_TYPE_F32
        let convert = ggml_get_type_traits_cpu(paired)?.pointee.from_float
        let fast = tensor.type != GGML_TYPE_F32 && traits?.vec_dot != nil && convert != nil
            && ggml_blck_size(paired) > 0 && n.isMultiple(of: Int(ggml_blck_size(paired)))
        let packedStride = fast ? ggml_row_size(paired, Int64(n)) : 0
        var packed = [UInt64](repeating: 0, count: (batch * packedStride + 7) / 8)
        if fast, let convert {
            packed.withUnsafeMutableBytes { storage in
                x.withUnsafeBufferPointer { source in
                    for t in 0..<batch {
                        convert(source.baseAddress! + t * n, storage.baseAddress! + t * packedStride, Int64(n))
                    }
                }
            }
        }
        // Bound temporary expansion for F32 and types without a paired CPU dot.
        let rows = max(1, min(tileBytes / tensor.stride, fast ? m : (1 << 20) / n))
        var expanded = [Float](repeating: 0, count: fast ? 0 : min(rows, m) * n)
        for first in stride(from: 0, to: m, by: rows) {
            try Task.checkCancellation()
            let count = min(rows, m - first)
            try weights.withBytes(tensor.range(first, count)) { data in
                guard data.count == count * tensor.stride, let src = data.baseAddress else { throw Failure.malformed }
                let next = first + count
                if next < m {
                    try weights.prefetch(tensor.range(next, min(rows, m-next)))
                } else if let nextProjection, nextProjection.planes == 1 {
                    // Smaller layers fit in one tile. Read the next projection
                    // while dot products or attention consume this one.
                    let prefix = min(nextProjection.rows, tileBytes / nextProjection.stride)
                    try weights.prefetch(nextProjection.range(0, prefix))
                }
                if fast, let dot = traits?.vec_dot {
                    packed.withUnsafeBytes { rhs in
                        out.withUnsafeMutableBufferPointer { dst in
                            for r in 0..<count {
                                let left = src + r * tensor.stride
                                for t in 0..<batch {
                                    dot(Int32(n), dst.baseAddress! + t*m + first + r, 0, left, 0,
                                        rhs.baseAddress! + t*packedStride, 0, 1)
                                }
                            }
                        }
                    }
                } else {
                    try expanded.withUnsafeMutableBufferPointer { buffer in
                        try Self.expand(data, tensor.type, into: .init(rebasing: buffer[..<(count*n)]))
                        out.withUnsafeMutableBufferPointer { target in
                            cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans,
                                        Int32(batch), Int32(count), Int32(n), 1,
                                        x, Int32(n), buffer.baseAddress!, Int32(n), 0,
                                        target.baseAddress! + first, Int32(m))
                        }
                    }
                }
            }
        }
        if let bias {
            let b = try row(bias)
            for t in 0..<batch {
                for j in 0..<m { out[t*m+j] += b[j] }
            }
        }
        return out
    }

    private func norm(_ x: [Float], _ tensor: Tensor) throws -> [Float] {
        let w = try row(tensor)
        let width = tensor.columns
        var y = [Float](repeating: 0, count: x.count)
        x.withUnsafeBufferPointer { source in
            y.withUnsafeMutableBufferPointer { target in
                for i in stride(from: 0, to: x.count, by: width) {
                    let input = source.baseAddress! + i, output = target.baseAddress! + i
                    var sum: Float = 0
                    vDSP_svesq(input, 1, &sum, vDSP_Length(width))
                    var scale = 1 / sqrt(sum / Float(width) + layout.epsilon)
                    vDSP_vsmul(input, 1, &scale, output, 1, vDSP_Length(width))
                    vDSP_vmul(output, 1, w, 1, output, 1, vDSP_Length(width))
                }
            }
        }
        return y
    }

    private func phases(count: Int) throws -> [SIMD2<Float>] {
        let half = headDim / 2
        let factors = try layout.ropeFactors.map { try row($0) }
        var values = [SIMD2<Float>](repeating: .zero, count: count * half)
        for j in 0..<half {
            let factor = factors?[j] ?? 1
            guard factor > 0 else { throw Failure.malformed }
            let frequency = pow(layout.base, -Float(j) / Float(half)) / factor
            for i in 0..<count {
                let angle = Float(position+i) * frequency
                values[i*half+j] = SIMD2(cos(angle), sin(angle))
            }
        }
        return values
    }

    private func rotate(_ x: inout [Float], heads: Int, phases: [SIMD2<Float>]) {
        // llama GGUF uses adjacent pairs. Qwen uses the split-half NeoX layout.
        let half = headDim / 2
        let stride = architecture == "llama" ? 2 : 1
        let delta = stride == 2 ? 1 : half
        for head in 0..<(x.count / headDim) {
            let phase = head / heads * half
            for j in 0..<half {
                let a = head * headDim + j * stride, b = a + delta
                let value = phases[phase+j], u = x[a], v = x[b]
                x[a] = u * value.x - v * value.y
                x[b] = u * value.y + v * value.x
            }
        }
    }

    private func attention(_ layer: Layer, _ index: Int, input: [Float],
                           phases: [SIMD2<Float>]) throws -> [Float] {
        let m = layout.info
        let normalized = try norm(input, layer.inputNorm)
        var q = try project(layer.q, normalized, bias: layer.qBias, nextProjection: layer.k)
        var k = try project(layer.k, normalized, bias: layer.kBias, nextProjection: layer.v)
        let v = try project(layer.v, normalized, bias: layer.vBias, nextProjection: layer.output)
        if let weight = layer.qNorm { q = try norm(q, weight) }
        if let weight = layer.kNorm { k = try norm(k, weight) }
        rotate(&q, heads: m.heads, phases: phases)
        rotate(&k, heads: m.kvHeads, phases: phases)
        let width = m.heads * headDim, keyWidth = m.kvHeads * headDim
        let scale = 1 / sqrt(Float(headDim))
        let count = q.count / width
        for t in 0..<count {
            try Task.checkCancellation()
            let slice = (t * keyWidth)..<((t+1) * keyWidth)
            try kv.append(layer: index, position: position+t, key: Array(k[slice]), value: Array(v[slice]))
        }
        // The causal mask is per query row. A prefill batch can now reuse a
        // decrypted KV tile for all of its positions without reading ahead.
        let attended = try kv.attention(layer: index, position: position, query: q, scale: scale, count: count)
        guard attended.count == q.count else { throw Failure.malformed }
        return try project(layer.output, attended, nextProjection: layer.router ?? layer.gate)
    }

    private func swiglu(_ h: [Float], gate: Tensor, up: Tensor, down: Tensor,
                        next: Tensor? = nil) throws -> [Float] {
        var gated = try project(gate, h, nextProjection: up)
        let values = try project(up, h, nextProjection: down)
        for i in gated.indices {
            let x = gated[i]
            gated[i] = (x / (1 + exp(-x))) * values[i]
        }
        return try project(down, gated, nextProjection: next)
    }

    private func feedForward(_ layer: Layer, _ x: [Float]) throws -> [Float] {
        let h = try norm(x, layer.postNorm)
        guard let router = layer.router else {
            return try swiglu(h, gate: layer.gate, up: layer.up, down: layer.down)
        }
        let scores = try project(router, h)
        guard scores.allSatisfy(\.isFinite) else { throw Failure.numerical }
        let width = router.columns, batch = h.count / width, k = layout.info.expertsUsed
        typealias Entry = (token: Int, weight: Float)
        var buckets = [[Entry]](repeating: [], count: router.rows)
        // Selecting the top logits and evaluating a stable softmax on those
        // entries is equivalent to renormalizing the selected probabilities.
        for token in 0..<batch {
            let start = token * router.rows
            let ids = (0..<router.rows).sorted { a, b in
                let lhs = scores[start + a], rhs = scores[start + b]
                return lhs == rhs ? a < b : lhs > rhs
            }.prefix(k)
            let peak = scores[start + ids[0]]
            let mass = ids.map { expf(scores[start + $0] - peak) }
            let sum = mass.reduce(0, +)
            for (id, value) in zip(ids, mass) { buckets[id].append((token, value / sum)) }
            if token == batch - 1 { expertRoutes.append(Array(ids)) }
        }
        // Each selected expert sees only its own tokens. Share the same tile
        // across those positions, retaining one expert's activations at a time.
        let active = buckets.indices.filter { !buckets[$0].isEmpty }
        var output = [Float](repeating: 0, count: h.count)
        for (j, id) in active.enumerated() {
            try Task.checkCancellation()
            let entries = buckets[id]
            var selected: [Float] = []
            selected.reserveCapacity(width * entries.count)
            for entry in entries {
                let base = entry.token * width
                selected.append(contentsOf: h[base..<(base + width)])
            }
            let next = j + 1 < active.count ? try layer.gate.slice(active[j+1]) : nil
            let values = try swiglu(selected, gate: layer.gate.slice(id), up: layer.up.slice(id),
                                    down: layer.down.slice(id), next: next)
            for (row, entry) in entries.enumerated() {
                let dst = entry.token * width, src = row * width
                for c in 0..<width { output[dst + c] += values[src + c] * entry.weight }
            }
        }
        expertSelections += batch * k
        expertProjections += active.count
        return output
    }

    private func evaluate(_ tokens: ArraySlice<Int32>, logits: Bool) throws -> [Float] {
        try Task.checkCancellation()
        expertRoutes.removeAll(keepingCapacity: true)
        let angles = try phases(count: tokens.count)
        var x: [Float] = []
        x.reserveCapacity(tokens.count * layout.info.width)
        for token in tokens { x.append(contentsOf: try row(layout.embedding, Int(token))) }
        for (i, layer) in layout.blocks.enumerated() {
            let attn = try attention(layer, i, input: x, phases: angles)
            for j in x.indices { x[j] += attn[j] }
            let residual = try feedForward(layer, x)
            for j in x.indices { x[j] += residual[j] }
        }
        guard logits else { return [] }
        let final = try norm(Array(x.suffix(layout.info.width)), layout.finalNorm)
        let result = try project(layout.output, final)
        guard result.allSatisfy(\.isFinite) else { throw Failure.numerical }
        return result
    }
}
