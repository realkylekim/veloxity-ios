import CryptoKit
import Foundation
import XCTest
import llama
@testable import Veloxity

final class PrefixCacheTests: XCTestCase {
    private let digest = "ca59ca7f13d0e15a8cfa77bd17e65d24f6844b554a7b6c12e07a5f89ff76844e"

    private func fixture() throws -> URL {
        var file = URL.temporaryDirectory.appending(path: "qwen-stream.gguf")
        #if targetEnvironment(simulator)
        if !FileManager.default.fileExists(atPath: file.path) {
            file = URL(fileURLWithPath: "/tmp/xyInk/qwen-stream.gguf")
        }
        #else
        guard ProcessInfo.processInfo.environment["XYTHERA_PREFIX_DEVICE_TEST"] == "1" else {
            throw XCTSkip("Prefix lifecycle requires an explicitly opted-in test device.")
        }
        #endif
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw XCTSkip("Supply Qwen2.5-0.5B-Instruct-Q8_0 as qwen-stream.gguf.")
        }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var hash = SHA256()
        while let data = try input.read(upToCount: 1 << 20), !data.isEmpty { hash.update(data: data) }
        let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
        return try XCTUnwrap(actual == digest ? file : nil, "Unexpected GGUF digest")
    }

    private func decode(_ ids: ArraySlice<Int32>, into ctx: OpaquePointer) throws {
        let batch = try XCTUnwrap(llama_batch_ext_init(ctx))
        defer { llama_batch_ext_free(batch) }
        llama_batch_ext_clear(batch)
        var position = Int32(ids.startIndex)
        for token in ids {
            let row = llama_batch_ext_add_token(batch, 0, token)
            guard row >= 0 else { throw PagedKVCache.Failure.invalidInput }
            llama_batch_ext_set_pos(batch, row, &position)
            position += 1
        }
        llama_batch_ext_set_output_logits(batch, Int32(ids.count - 1), true)
        guard llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) == 0 else {
            throw PagedKVCache.Failure.invalidInput
        }
        llama_synchronize(ctx)
        let memory = try XCTUnwrap(llama_get_memory(ctx))
        XCTAssertEqual(llama_memory_seq_pos_min(memory, 0), 0)
        XCTAssertEqual(llama_memory_seq_pos_max(memory, 0), position - 1)
    }

    func testQwenPrefixLifecycle() throws {
        let file = try fixture()
        // The production quota is shared. Even pruning expired entries is not
        // appropriate when an existing installation has data in this folder.
        let folder = URL.cachesDirectory.appending(path: "LocalPrefix", directoryHint: .isDirectory)
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.path), try !fm.contentsOfDirectory(atPath: folder.path).isEmpty {
            throw XCTSkip("Use an isolated test installation without existing prefix files.")
        }
        llama_backend_init()
        var mp = llama_model_default_params()
        mp.n_gpu_layers = 0
        mp.load_mode = LLAMA_LOAD_MODE_MMAP
        let model = try XCTUnwrap(llama_model_load_from_file(file.path, mp))
        defer { llama_model_free(model) }
        let vocab = try XCTUnwrap(llama_model_get_vocab(model))
        let input = "<|im_start|>user\n" + String(repeating: "Count the red, blue and green cards on the table. ", count: 16)
        var tokens = [Int32](repeating: 0, count: 512)
        let count = llama_tokenize(vocab, input, Int32(input.utf8.count), &tokens, 512, true, true)
        guard (152...512).contains(count) else { return XCTFail("Unexpected token count: \(count)") }
        tokens = Array(tokens.prefix(152))
        var cp = llama_context_default_params()
        cp.n_ctx = 512
        cp.n_batch = 128
        cp.n_ubatch = 128
        cp.n_threads = 4
        cp.n_threads_batch = 4
        cp.op_offload = false
        cp.offload_kqv = false
        cp.type_k = GGML_TYPE_F16
        cp.type_v = GGML_TYPE_F16
        let tuning = RuntimeTuning(context: 512, gpuLayers: 0, threads: 4, batch: 128)
        let layers = Int(llama_model_n_layer(model))
        let width = Int(llama_model_n_embd(model) / llama_model_n_head(model))
        let elements = layers * Int(llama_model_n_head_kv(model)) * width
        let shape = RuntimeTuning.CacheShape(layers: layers, keysPerToken: elements,
                                            valuesPerToken: elements, supportsQ8: true)
        let scope = UUID().uuidString
        // Use only a process-local override. Restoring the saved settings via
        // the production setter would purge other cache namespaces.
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let previous = defaults.volatileDomain(forName: domain)
        let saved = ExtendedMemorySettings.current
        var overlay = previous
        var settings = saved
        settings.diskMiB = 128
        settings.persistentPrefix = true
        overlay["local.extendedMemory.v1"] = try JSONEncoder().encode(settings)
        defaults.setVolatileDomain(overlay, forName: domain)
        defer {
            PrefixCache.purge(scope: scope)
            defaults.setVolatileDomain(previous, forName: domain)
            XCTAssertEqual(ExtendedMemorySettings.current, saved)
        }
        XCTAssertEqual(ExtendedMemorySettings.current, settings)
        func cache(_ scope: String?, _ ids: [Int32], precision: String = "f16") -> PrefixCache? {
            PrefixCache(scope: scope, modelDigest: digest, tuning: tuning, shape: shape,
                        tokens: ids, budgetBytes: settings.prefixLimit, precision: precision)
        }
        func suffix(_ ctx: OpaquePointer) throws -> [Float] {
            try decode(tokens[128...], into: ctx)
            let ptr = try XCTUnwrap(llama_get_logits_ith(ctx, -1))
            let row = Array(UnsafeBufferPointer(start: ptr, count: Int(llama_vocab_n_tokens(vocab))))
            XCTAssertTrue(row.allSatisfy(\.isFinite))
            return row
        }
        XCTAssertNil(cache(nil, tokens))
        XCTAssertNil(cache(scope, Array(tokens.prefix(128))))
        let writer = try XCTUnwrap(cache(scope, tokens))
        XCTAssertEqual(writer.checkpoint, 128)
        let cold: [Float]
        do {
            let ctx = try XCTUnwrap(llama_init_from_model(model, cp))
            defer { llama_free(ctx) }
            XCTAssertEqual(writer.restore(ctx), 0)
            XCTAssertFalse(writer.save(ctx))
            try decode(tokens[..<128], into: ctx)
            guard writer.save(ctx), writer.writtenBytes > 28 else {
                return XCTFail("Could not save the test checkpoint")
            }
            cold = try suffix(ctx)
        }
        let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        let entry = try XCTUnwrap(files.count == 1 ? files.first : nil)
        XCTAssertFalse(entry.lastPathComponent.contains(scope))
        guard try entry.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(writer.writtenBytes) else {
            return XCTFail("Cannot identify the test namespace")
        }
        do {
            let ctx = try XCTUnwrap(llama_init_from_model(model, cp))
            defer { llama_free(ctx) }
            let memory = try XCTUnwrap(llama_get_memory(ctx))
            var unrelated = tokens
            unrelated[42] ^= 1
            for miss in [cache(UUID().uuidString, tokens), cache(scope, unrelated), cache(scope, tokens, precision: "q8")] {
                let candidate = try XCTUnwrap(miss)
                XCTAssertEqual(candidate.restore(ctx), 0)
                XCTAssertEqual(candidate.readBytes, 0)
                XCTAssertEqual(llama_memory_seq_pos_max(memory, 0), -1)
            }
            let reader = try XCTUnwrap(cache(scope, tokens))
            let recovered = reader.restore(ctx)
            guard recovered == 128 else { return XCTFail("Restored \(recovered) tokens instead of 128") }
            XCTAssertEqual(llama_memory_seq_pos_min(memory, 0), 0)
            XCTAssertEqual(llama_memory_seq_pos_max(memory, 0), 127)
            XCTAssertEqual(reader.readBytes, writer.writtenBytes)
            XCTAssertFalse(reader.save(ctx))
            XCTAssertEqual(reader.writtenBytes, 0)
            let hot = try suffix(ctx)
            let delta = zip(hot,cold).reduce(Float.zero) { max($0,abs($1.0 - $1.1)) }
            print("Prefix lifecycle: 128 tokens, \(reader.readBytes) bytes, max logits delta \(delta)")
            XCTAssertLessThan(delta, 0.0001)
            XCTAssertEqual(hot.firstIndex(of: try XCTUnwrap(hot.max())), cold.firstIndex(of: try XCTUnwrap(cold.max())))
        }
        // A torn/corrupted envelope must be rejected before touching llama.
        var damaged = try Data(contentsOf: entry)
        damaged[damaged.count / 2] ^= 1
        try damaged.write(to: entry, options: [.atomic, .completeFileProtection])
        let ctx = try XCTUnwrap(llama_init_from_model(model, cp))
        defer { llama_free(ctx) }
        let memory = try XCTUnwrap(llama_get_memory(ctx))
        let repair = try XCTUnwrap(cache(scope, tokens))
        XCTAssertEqual(repair.restore(ctx), 0)
        XCTAssertEqual(repair.readBytes, writer.writtenBytes)
        XCTAssertFalse(fm.fileExists(atPath: entry.path))
        XCTAssertEqual(llama_memory_seq_pos_max(memory, 0), -1)
        try decode(tokens[..<128], into: ctx)
        XCTAssertTrue(repair.save(ctx))
        llama_memory_clear(memory, true)
        XCTAssertEqual(try XCTUnwrap(cache(scope, tokens)).restore(ctx), 128)
        PrefixCache.purge(scope: scope)
        XCTAssertFalse(fm.fileExists(atPath: entry.path))
        XCTAssertFalse(repair.save(ctx), "A stale writer must not recreate a deleted conversation")
        llama_memory_clear(memory, true)
        XCTAssertEqual(try XCTUnwrap(cache(scope, tokens)).restore(ctx), 0)
    }
}
