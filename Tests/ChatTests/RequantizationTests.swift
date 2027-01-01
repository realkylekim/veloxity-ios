import CryptoKit
import Foundation
import XCTest
import llama
@testable import Veloxity

/// Opt-in controlled degradation from the same installed weight file.
/// This is a second quantization, never a substitute for an original FP16-to-Q3 comparison.
final class RequantizationTests: XCTestCase {
    func testRequantize() throws {
        guard let sourceID = ProcessInfo.processInfo.environment["TUNING_SOURCE"] else {
            throw XCTSkip("Set TUNING_SOURCE to an installed source weight SHA-256.")
        }
        let source = try XCTUnwrap(LocalModel.installed.first { $0.digest == sourceID })
        guard !source.adapter, !source.invalid, source.issue == nil, !source.quant.contains("Q3"),
              !source.quant.contains("Q2"), sourceID.range(of:#"^[0-9a-f]{64}\z"#,options:.regularExpression) != nil
        else { return XCTFail("Expected supported text weights above Q3 precision.") }
        try source.verify(source.url)
        let fm = FileManager.default
        let cache = URL.cachesDirectory
        let capacity = try XCTUnwrap(try cache.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage)
        guard capacity > source.size + 512_000_000, ProcessInfo.processInfo.thermalState.rawValue < 2 else {
            return XCTFail("Insufficient scratch space or thermal headroom for offline requantization.")
        }

        let temporary = cache.appendingPathComponent(UUID().uuidString + ".gguf")
        defer { try? fm.removeItem(at:temporary) }
        llama_backend_init()
        var params = llama_model_quantize_default_params()
        params.ftype = LLAMA_FTYPE_MOSTLY_Q3_K_M
        params.allow_requantize = true
        params.nthread = Int32(min(4,ProcessInfo.processInfo.activeProcessorCount))
        params.max_buf_size = 128 << 20
        params.abort_callback = { _ in ProcessInfo.processInfo.thermalState.rawValue >= 2 }
        let code = llama_model_quantize(source.url.path,temporary.path,&params)
        guard code == 0 else { return XCTFail("llama_model_quantize failed with code \(code).") }
        let info = try XCTUnwrap(gguf_init_from_file(temporary.path,gguf_init_params(no_alloc:true,ctx:nil)))
        defer { gguf_free(info) }
        let key = gguf_find_key(info,"general.file_type")
        guard key >= 0, gguf_get_kv_type(info,key) == GGUF_TYPE_UINT32,
              gguf_get_val_u32(info,key) == LLAMA_FTYPE_MOSTLY_Q3_K_M.rawValue,
              (0..<gguf_get_n_tensors(info)).contains(where:{ gguf_get_tensor_type(info,$0) == GGML_TYPE_Q3_K })
        else { return XCTFail("The derived GGUF lacks a Q3_K_M header or Q3_K tensors.") }

        let handle = try FileHandle(forReadingFrom:temporary)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let block = try handle.read(upToCount:1<<20), !block.isEmpty { hasher.update(data:block) }
        let digest = hasher.finalize().map { String(format:"%02x",$0) }.joined()
        let bytes = try XCTUnwrap(try temporary.resourceValues(forKeys:[.fileSizeKey]).fileSize)
        let result = LocalModel(repo:source.repo,revision:source.revision,
            file:"Requantized-Q3_K_M-from-\(source.quant)-\(sourceID).gguf",digest:digest,size:Int64(bytes),
            architecture:source.architecture,license:source.license,context:source.context,parameterTotal:source.parameterTotal)
        guard digest != sourceID, result.quant == "Q3_K_M" else { return XCTFail("Unexpected derived weight identity.") }
        let url = cache.appendingPathComponent(digest + ".gguf")
        if !fm.fileExists(atPath:url.path) { try fm.moveItem(at:temporary,to:url) }
        try result.verify(url)
        let descriptor = url.appendingPathExtension("json")
        if fm.fileExists(atPath:descriptor.path) {
            XCTAssertEqual(try JSONDecoder().decode(LocalModel.self,from:Data(contentsOf:descriptor)),result)
        } else {
            try JSONEncoder().encode(result).write(to:descriptor,options:.atomic)
        }
        print("Requantization source=\(sourceID) output=\(digest) size=\(bytes)")
    }
}
