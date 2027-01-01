import Accelerate
import CryptoKit
import Foundation
import NaturalLanguage
import os

/// Owned by one evidence desk or one authorized indexing pass. No user input,
/// digest, vector, or ranking is kept in the process-wide model registry.
final class RetrievalCache:Sendable {
    struct Statistics:Sendable {
        var parsed = 0, reusedBags = 0, predictions = 0, reusedVectors = 0
    }
    struct Bag:Sendable {
        var frequencies:[String:Int] = [:]
        var count = 0
        init(_ text:String) {
            for term in Passages.terms(text) { frequencies[term,default:0] += 1; count += 1 }
        }
    }
    private struct State:Sendable {
        var bags:[Data:Bag] = [:]
        var vectors:[Data:Sense] = [:]
        var languages:[Data:NLLanguage] = [:]
        var cost = 0
        var statistics = Statistics()
    }
    private let state = OSAllocatedUnfairLock(initialState:State())
    var statistics:Statistics { state.withLock { $0.statistics } }

    static func fingerprint(_ text:String) -> Data {
        if let hash = text.utf8.withContiguousStorageIfAvailable({ Data(SHA256.hash(data:UnsafeRawBufferPointer($0))) }) {
            return hash
        }
        return Data(SHA256.hash(data:Data(text.utf8)))
    }

    func bag(_ text:String) -> Bag {
        let key = Self.fingerprint(text)
        if let hit = state.withLock({ state -> Bag? in
            guard let hit = state.bags[key] else { return nil }
            state.statistics.reusedBags += 1
            return hit
        }) { return hit }
        let bag = Bag(text)
        let cost = text.utf8.count + 96 * bag.frequencies.count
        state.withLock { state in
            state.statistics.parsed += 1
            guard cost <= 2_097_152 else { return }
            if state.bags.count >= 512 || state.cost + cost > 2_097_152 {
                state.bags.removeAll(keepingCapacity:true)
                state.cost = 0
            }
            if state.bags.updateValue(bag,forKey:key) == nil { state.cost += cost }
        }
        return bag
    }

    fileprivate func language(_ key:Data) -> NLLanguage? { state.withLock { $0.languages[key] } }
    fileprivate func vector(_ key:Data,model:String) -> Sense? {
        state.withLock {
            guard let hit = $0.vectors[key], hit.model == model else { return nil }
            $0.statistics.reusedVectors += 1
            return hit
        }
    }
    fileprivate func keep(_ sense:Sense,language:NLLanguage,computed:Bool) {
        guard let key = sense.input else { return }
        state.withLock {
            if $0.vectors.count >= 512 {
                $0.vectors.removeAll(keepingCapacity:true)
                $0.languages.removeAll(keepingCapacity:true)
            }
            $0.vectors[key] = sense
            $0.languages[key] = language
            if computed { $0.statistics.predictions += 1 } else { $0.statistics.reusedVectors += 1 }
        }
    }
}

/// NaturalLanguage exposes one string per prediction. Batching here removes
/// actor hops, coalesces identical inputs, and serializes access to a single
/// loaded model per identifier. It does not assume a particular compute device.
actor Meaning {
    static let shared = Meaning()
    private static let signposter = OSSignposter(subsystem:"si.veloxity",category:"Retrieval")
    private var models:[String:NLContextualEmbedding] = [:]
    private var identifiers:[NLLanguage:String] = [:]
    private var requested = Set<String>()
    private var loaded = Set<String>()
    private var failedLoads = Set<String>()

    private func model(_ language:NLLanguage) -> NLContextualEmbedding? {
        if let id = identifiers[language], let ready = models[id] { return ready }
        guard let found = NLContextualEmbedding(language:language) else { return nil }
        let id = found.modelIdentifier
        identifiers[language] = id
        if let ready = models[id] { return ready }
        models[id] = found
        return found
    }

    private func prepare(_ found:NLContextualEmbedding) -> Bool {
        let id = found.modelIdentifier
        if loaded.contains(id) { return true }
        guard !failedLoads.contains(id) else { return false }
        if !found.hasAvailableAssets {
            // Recheck availability next time. Assets can arrive after the first search.
            if requested.insert(id).inserted { found.requestAssets { _,_ in } }
            return false
        }
        do { try found.load() } catch {
            // Avoid repeated failed loads for every paragraph in the same pass.
            failedLoads.insert(id)
            return false
        }
        loaded.insert(id)
        return true
    }

    private static func fingerprint(_ model:NLContextualEmbedding) -> String {
        "\(model.modelIdentifier)/\(model.revision)/\(model.dimension)/\(model.maximumSequenceLength)/sum-v1"
    }

    /// Check distinct persisted model signatures without loading classifier weights.
    func staleModels(_ versions:Set<String>) -> Set<String> {
        versions.filter { version in
            guard let identifier = version.split(separator:"/").first,
                  let previous = NLContextualEmbedding(modelIdentifier:String(identifier)),
                  let language = previous.languages.first, let current = model(language) else { return true }
            return version != Self.fingerprint(current)
        }
    }

    nonisolated static func input(_ raw:String) -> String {
        String(raw.prefix(600)).trimmingCharacters(in:.whitespacesAndNewlines)
    }

    func vector(_ raw:String,cache:RetrievalCache? = nil,previous:Sense? = nil) -> Sense? {
        let text = Self.input(raw)
        guard !Task.isCancelled, !text.isEmpty else { return nil }
        let key = RetrievalCache.fingerprint(text)
        guard let language = cache?.language(key) ?? NLLanguageRecognizer.dominantLanguage(for:text),
              let model = model(language) else { return nil }
        let revision = Self.fingerprint(model)
        if let value = cache?.vector(key,model:revision) { return value }
        if let previous, previous.input == key, previous.model == revision, previous.bytes.count == model.dimension {
            cache?.keep(previous,language:language,computed:false)
            return previous
        }
        // A matching persisted vector needs metadata only. Loading an embedding
        // model is unnecessary for a sync in which nothing changed.
        guard prepare(model) else { return nil }
        let interval = Self.signposter.beginInterval("Embedding",id:Self.signposter.makeSignpostID())
        defer { Self.signposter.endInterval("Embedding",interval) }
        guard let result = try? model.embeddingResult(for:text,language:language) else { return nil }
        var sum = [Float](repeating:0,count:model.dimension), count = 0
        result.enumerateTokenVectors(in:text.startIndex..<text.endIndex) { vector,_ in
            for index in 0..<min(sum.count,vector.count) { sum[index] += Float(vector[index]) }
            count += 1
            return !Task.isCancelled
        }
        guard !Task.isCancelled, count > 0, let value = Sense(model:revision,values:sum,input:key) else { return nil }
        cache?.keep(value,language:language,computed:true)
        return value
    }

    /// Return one result per input, preserving positions even for unavailable languages.
    /// Short bounded groups let foreground retrieval use the model between index batches.
    nonisolated func vectors(_ texts:[String],cache:RetrievalCache,previous:[Sense?] = []) async -> [Sense?] {
        #if os(iOS)
        let workload = ComputeResourceCoordinator.shared.begin(.embedding)
        defer { withExtendedLifetime(workload) {} }
        #endif
        var result = [Sense?](repeating:nil,count:texts.count)
        for start in stride(from:0,to:texts.count,by:8) {
            guard !Task.isCancelled else { break }
            let slice = texts[start..<min(start + 8,texts.count)]
            let batch = await encode(slice,cache:cache,previous:previous)
            result.replaceSubrange(slice.indices,with:batch)
        }
        return result
    }
    private func encode(_ texts:ArraySlice<String>,cache:RetrievalCache,previous:[Sense?]) -> [Sense?] {
        texts.indices.map { i in
            autoreleasepool { vector(texts[i],cache:cache,previous:i < previous.count ? previous[i] : nil) }
        }
    }
    func release() {
        for id in loaded { models[id]?.unload() }
        loaded.removeAll(); failedLoads.removeAll()
        models.removeAll(); identifiers.removeAll(); requested.removeAll()
    }
}

/// A vector kept in one byte for each number.
struct Sense:Codable,Equatable,Sendable {
    let model:String
    let bytes:Data
    /// Optional for legacy shelves. They are refreshed on the next authorized sync.
    let input:Data?
    init?(model:String,values:[Float],input:Data? = nil) {
        self.input = input
        let length = sqrt(vDSP.sumOfSquares(values))
        guard length.isFinite, length > 0 else { return nil }
        self.model = model
        bytes = Data(values.map { UInt8(bitPattern:Int8(max(-127,min(127,($0 / length * 508).rounded())))) })
    }
    /// 1 for the same sense, 0 when unrelated or not comparable.
    func near(_ other:Self) -> Double {
        guard model == other.model, bytes.count == other.bytes.count else { return 0 }
        var dot = 0, a = 0, b = 0
        bytes.withUnsafeBytes { one in
            other.bytes.withUnsafeBytes { two in
                for index in 0..<one.count {
                    let x = Int(Int8(bitPattern:one[index])), y = Int(Int8(bitPattern:two[index]))
                    dot += x * y; a += x * x; b += y * y
                }
            }
        }
        return a > 0 && b > 0 ? max(0,Double(dot) / (Double(a).squareRoot() * Double(b).squareRoot())) : 0
    }
}
