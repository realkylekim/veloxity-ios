import Foundation
import NaturalLanguage

/// Build with the matching Meaning.swift and PageReading.swift. See docs/inference-retrieval.md.
/// The baseline snapshots lack RetrievalCache, so use -D ORIGINAL with those files only.
@main
struct RetrievalBenchmark {
    static func main() async throws {
        let query = "What affects the orbit and fuel consumption of a space telescope?"
        var paragraphs = (1...24).map {
            "Field note \($0): Space telescope observations require a stable orbit. Mission engineers evaluated the fuel consumption of four candidate orbit corrections during commissioning and selected maneuver \($0)."
        }
        guard let model = NLContextualEmbedding(language:.english), model.hasAvailableAssets,
              await Meaning.shared.vector(query) != nil else {
            throw NSError(domain:"RetrievalBenchmark",code:1,userInfo:[NSLocalizedDescriptionKey:"Install English Natural Language embedding assets to measure semantic retrieval."])
        }
        var times:[Double] = [], hits:[Int] = []
        #if ORIGINAL
        let mode = "original"
        #else
        let shared = !CommandLine.arguments.contains("--fresh")
        let mode = shared ? "answer" : "fresh"
        let owner = RetrievalCache()
        #endif
        var predictions = 0, parsed = 0, reused = 0, vectors = 0
        for index in 0..<20 {
            if index == 10 { paragraphs[5] += " Orbit correction saved fuel." }
            let start = ProcessInfo.processInfo.systemUptime
            #if ORIGINAL
            let result = await Passages.rank(paragraphs,for:query,most:6)
            #else
            let cache = shared ? owner : RetrievalCache()
            let result = await Passages.rank(paragraphs,for:query,most:6,cache:cache)
            #endif
            times.append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
            hits.append(result.first?.index ?? -1)
            #if !ORIGINAL
            if !shared || index == 19 {
                let counts = cache.statistics
                predictions += counts.predictions
                parsed += counts.parsed
                reused += counts.reusedBags
                vectors += counts.reusedVectors
            }
            #endif
        }
        var output:[String:Any] = [
            "model":model.modelIdentifier, "revision":model.revision, "dimensions":model.dimension, "mode":mode,
            "total_ms":times.reduce(0,+), "first_ms":times[0], "edited_ms":times[10],
            "warm_median_ms":times.enumerated().filter { ![0,10].contains($0.offset) }.map(\.element).sorted()[9],
            "best_indices":hits
        ]
        #if !ORIGINAL
        output["encoded"] = predictions
        output["parsed"] = parsed
        output["reused_bags"] = reused
        output["reused_vectors"] = vectors
        #endif
        print(String(decoding:try JSONSerialization.data(withJSONObject:output,options:.sortedKeys),as:UTF8.self))
        await Meaning.shared.release()
    }
}
