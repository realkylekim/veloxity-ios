import XCTest
@testable import Veloxity

/// Explicit opt-in only. Does not install or activate the comparison weights.
final class TuningBaselineTests: XCTestCase {
    func testReferencePair() async throws {
        guard let repo = ProcessInfo.processInfo.environment["TUNING_PAIR"] else { throw XCTSkip("Supply a public GGUF repository for reference comparison.") }
        let repository = try await HubRepository.fetch(repo)
        for quant in ["Q3_K_M","Q4_K_M"] {
            let model = try XCTUnwrap(repository.variants.first { $0.quant == quant && $0.issue == nil && !$0.adapter && $0.size < 2_000_000_000 })
            let file = URL.cachesDirectory.appendingPathComponent(model.digest + ".gguf")
            if !FileManager.default.fileExists(atPath:file.path) {
                let (temporary,response) = try await URLSession(configuration:.ephemeral).download(from:model.download)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode,200)
                try model.verify(temporary)
                try FileManager.default.moveItem(at:temporary,to:file)
            }
            try model.verify(file)
            try JSONEncoder().encode(model).write(to:file.appendingPathExtension("json"),options:.atomic)
        }
    }
}
