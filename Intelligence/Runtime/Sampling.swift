import Foundation
import llama

enum SamplingStage: String, Codable, CaseIterable, Sendable {
    case topK, topP, minP, penalties, dry, typical, xtc, sigma, temperature
}

/// Only controls actually wired to this build. Foundation Models and arbitrary
/// remote providers have no reproducible chain or per-token observations here.
enum SamplingBackend: String, Codable, Sendable {
    case llama, foundationModels, remote
    enum Control: String, CaseIterable, Sendable {
        case temperature, dynamicTemperature, topK, topP, minP, typicalP, xtc, sigma
        case mirostat, mirostatV2, adaptiveP, adaptive, seed, maximumTokens, minimumTokens
        case repetition, frequency, presence, repetitionWindow, dry, breakers, logitBias, eosBias
        case grammar, stop, order, trace, greedy
        case etaSampling, epsilonSampling, topA, tailFree, lengthPenalty, noRepeatNgram
    }

    func supports(_ control: Control) -> Bool {
        switch self {
        case .llama:
            switch control {
            case .etaSampling, .epsilonSampling, .topA, .tailFree, .lengthPenalty, .noRepeatNgram: false
            default: true
            }
        case .foundationModels: control == .maximumTokens || control == .greedy
        case .remote: false
        }
    }

    var allowsSearch: Bool { supports(.seed) && supports(.order) }
}

struct SamplingPolicy: Codable, Equatable, Sendable {
    static let orders: [[SamplingStage]] = [
        [.topK, .topP, .minP, .penalties, .dry, .typical, .xtc, .sigma, .temperature],
        [.penalties, .dry, .topK, .temperature, .minP, .topP, .typical, .xtc, .sigma],
        [.temperature, .topK, .minP, .topP, .typical, .xtc, .sigma, .penalties, .dry],
        [.topK, .penalties, .dry, .minP, .typical, .topP, .xtc, .sigma, .temperature]
    ]
    var order = orders[0]
    var adaptive = false
    var frequency = 0.0, presence = 0.0
    var repetitionWindow = 0 // preserve the response-dependent legacy window
    var dryMultiplier = 0.0, dryBase = 1.75
    var dryAllowedLength = 2, dryWindow = 512
    var breakers = ["\n", ":", "\"", "*"]
    var typicalP = 1.0, xtcProbability = 0.0, xtcThreshold = 0.1, sigma = 0.0
    var temperatureDelta = 0.0, temperatureExponent = 1.0
    var mirostat = 0, tau = 5.0, eta = 0.1
    var adaptivePTarget = -1.0, adaptivePDecay = 0.9
    var minimumTokens = 0
    var stop: [String] = []
    var grammar = ""
    var bias: [Int32:Float] = [:]
    var eosBias = 0.0

    enum Invalid: Error, Equatable {
        case range, duplicateStage, dependency, incompatible, vocabulary, emptyCandidates
    }

    func validate(_ tuning: RuntimeTuning) throws {
        guard (0...2).contains(tuning.temperature), (1...200).contains(tuning.topK),
              (0.01...1).contains(tuning.topP), (0...1).contains(tuning.minP),
              (1...2).contains(tuning.repetition), (-1...Int(Int32.max)).contains(tuning.seed),
              (-2...2).contains(frequency), (-2...2).contains(presence), (0...8192).contains(repetitionWindow),
              (0...4).contains(dryMultiplier), (1...4).contains(dryBase),
              (1...32).contains(dryAllowedLength), (1...8192).contains(dryWindow),
              (0.01...1).contains(typicalP), (0...1).contains(xtcProbability), (0...0.5).contains(xtcThreshold),
              (0...10).contains(sigma), (0...1).contains(temperatureDelta),
              temperatureDelta <= min(tuning.temperature, 2 - tuning.temperature) + 1e-10,
              (0.1...5).contains(temperatureExponent), (0...2).contains(mirostat),
              (0.1...10).contains(tau), (0.001...1).contains(eta),
              adaptivePTarget == -1 || (0...1).contains(adaptivePTarget), (0...0.999).contains(adaptivePDecay),
              minimumTokens >= 0, minimumTokens < tuning.maxOutput,
              (-100...100).contains(eosBias), bias.count <= 1024,
              bias.allSatisfy({ $0.key >= 0 && (-100...100).contains($0.value) }),
              grammar.utf8.count <= 16384, !grammar.utf8.contains(0),
              stop.count <= 32, breakers.count <= 64,
              (stop + breakers).allSatisfy({ !$0.isEmpty && $0.utf8.count <= 256 && !$0.utf8.contains(0) })
        else { throw Invalid.range }
        let stages = Set(order)
        guard stages.count == order.count else { throw Invalid.duplicateStage }
        guard stages.contains(.temperature),
              dryMultiplier == 0 || (stages.contains(.dry) && dryWindow > dryAllowedLength),
              (frequency == 0 && presence == 0 && tuning.repetition == 1) || stages.contains(.penalties),
              typicalP == 1 || stages.contains(.typical),
              xtcProbability == 0 || stages.contains(.xtc),
              sigma == 0 || stages.contains(.sigma)
        else { throw Invalid.dependency }
        if mirostat != 0 {
            guard stages.isDisjoint(with: [.topK,.topP,.minP,.typical,.xtc,.sigma]),
                  adaptivePTarget < 0, !adaptive, grammar.isEmpty, tuning.temperature > 0
            else { throw Invalid.incompatible }
        }
        if adaptive || adaptivePTarget >= 0 {
            guard grammar.isEmpty, temperatureDelta == 0, tuning.temperature > 0,
                  !(adaptive && adaptivePTarget >= 0) else { throw Invalid.incompatible }
        }
        if !grammar.isEmpty && (minimumTokens > 0 || !stop.isEmpty || xtcProbability > 0) {
            throw Invalid.incompatible
        }
    }
}

struct SamplingTrace: Codable, Sendable, Equatable {
    struct Candidate: Codable, Sendable, Equatable {
        let id: Int32
        let probability: Double
    }
    let tokenIndex: Int
    let stage: String
    let count: Int
    let entropy: Double
    let topProbability: Double
    let retainedMass: Double
    let margin: Double
    let token: Int32?
    let logProbability: Double?
    let temperature: Double
    let top: [Candidate]
    var effectiveCandidates: Double { exp(entropy) }
    var normalizedEntropy: Double { count > 1 ? entropy / log(Double(count)) : 0 }
}

/// Experimental closed loop. Entropy is measured *at* the temperature stage.
/// A new decision is allowed once every eight tokens, with hysteresis and a
/// low-pass transition. Generated history is request-local and bounded.
struct SamplingFeedback {
    private var recent: [Int32] = []
    private var mode = 0
    private var adjusted: Double?
    private var lastChange = -8

    mutating func accept(_ token: Int32) {
        recent.append(token)
        if recent.count > 64 { recent.removeFirst() }
    }

    var recurring: Bool {
        guard recent.count >= 6 else { return false }
        let tail = recent.suffix(3)
        return (0...(recent.count-6)).contains { recent[$0..<($0+3)].elementsEqual(tail) }
    }

    mutating func temperature(base: Double, index: Int, entropy: Double, margin: Double) -> Double {
        guard entropy.isFinite, margin.isFinite, (0...1).contains(entropy), (0...1).contains(margin) else {
            mode = 0
            adjusted = nil
            return base
        }
        if index - lastChange >= 8 {
            let next: Int
            if recurring || (entropy < 0.12 && margin > 0.8) { next = 1 }
            else if entropy > 0.82 && margin < 0.1 { next = -1 }
            else if entropy > 0.22 && entropy < 0.72 { next = 0 }
            else { next = mode }
            if next != mode { mode = next; lastChange = index }
        }
        let target = min(2,base * (1 + Double(mode) * 0.12))
        let value = (adjusted ?? base) * 0.75 + target * 0.25
        adjusted = value
        return value
    }
}

/// Numerical observations never change llama's probability cache, order or logits.
private struct StageDistribution {
    let count: Int, entropy: Double, maximum: Double, denominator: Double
    let top: [SamplingTrace.Candidate]
    var margin: Double { (top.first?.probability ?? 0) - (top.dropFirst().first?.probability ?? 0) }

    init(_ array: llama_token_data_array, limit: Int = 5) throws {
        guard let data = array.data, array.size > 0 else { throw SamplingPolicy.Invalid.emptyCandidates }
        let values = UnsafeBufferPointer(start:data, count:array.size)
        var count = 0
        var best: [(Int32,Float)] = []
        for value in values where value.logit.isFinite {
            count += 1
            if best.count == limit && best[limit-1].1 >= value.logit { continue }
            let rank = best.firstIndex { $0.1 < value.logit } ?? best.count
            best.insert((value.id,value.logit),at:rank)
            if best.count > limit { best.removeLast() }
        }
        guard let first = best.first else { throw SamplingPolicy.Invalid.emptyCandidates }
        let maximum = Double(first.1)
        var sum = 0.0, weighted = 0.0
        for value in values where value.logit.isFinite {
            let shifted = Double(value.logit) - maximum
            let weight = exp(shifted)
            sum += weight
            weighted += shifted * weight
        }
        self.count = count
        self.maximum = maximum
        denominator = sum
        entropy = max(0,log(sum) - weighted / sum)
        top = best.map { .init(id:$0.0, probability:exp(Double($0.1)-maximum)/sum) }
    }
}

private final class AdaptiveTemperature {
    var feedback = SamplingFeedback()
    let base: Double
    var index = 0
    var adjusted: Double
    private var last: (entropy:Double,margin:Double)?
    init(_ base: Double) { self.base = base; adjusted = base }

    func apply(_ array: llama_token_data_array) {
        guard let data = array.data else { return }
        // Sample the signal less frequently on an untruncated vocabulary.
        if array.size <= 256 || index % 8 == 0 {
            if let stats = try? StageDistribution(array,limit:2), stats.count > 1 {
                last = (min(1,stats.entropy / log(Double(stats.count))), stats.margin)
            } else { last = nil }
        }
        adjusted = feedback.temperature(base:base,index:index,entropy:last?.entropy ?? .nan,margin:last?.margin ?? .nan)
        for i in 0..<array.size { data[i].logit /= Float(adjusted) }
    }

    // The sampler is request-scoped. The owning pipeline retains both context
    // and interface until the native chain has been freed.
    let interface = UnsafeMutablePointer<llama_sampler_i>.allocate(capacity:1)
    func make() -> UnsafeMutablePointer<llama_sampler>? {
        var methods = llama_sampler_i()
        methods.apply = { sampler, array in
            guard let opaque = sampler?.pointee.ctx, let array else { return }
            Unmanaged<AdaptiveTemperature>.fromOpaque(opaque).takeUnretainedValue().apply(array.pointee)
        }
        methods.accept = { sampler, token in
            guard let opaque = sampler?.pointee.ctx else { return }
            let context = Unmanaged<AdaptiveTemperature>.fromOpaque(opaque).takeUnretainedValue()
            context.feedback.accept(token)
            context.index += 1
        }
        interface.initialize(to:methods)
        return llama_sampler_init(interface, Unmanaged.passUnretained(self).toOpaque())
    }
    deinit { interface.deallocate() }
}

/// A single native chain per request. Full-vocabulary snapshots are opt-in.
/// The normal path calls the original llama sampler directly.
final class SamplingPipeline {
    private typealias Native = UnsafeMutablePointer<llama_sampler>
    private let chain: Native
    private var names: [String] = []
    private let vocabSize: Int32
    private var temperature: Double
    private var adaptive: AdaptiveTemperature?
    private var endTokens: [Int32] = []
    private let minimum: Int
    private let tracing: Bool
    private let constrained: Bool
    private var scratch: [llama_token_data] = []
    private(set) var traces: [SamplingTrace] = []

    private func add(_ sampler:Native?, _ name:String) throws {
        guard let sampler else { throw LocalFailure("Sampler unavailable.") }
        llama_sampler_chain_add(chain,sampler)
        names.append(name)
    }

    init(vocab:OpaquePointer, effective:inout RuntimeTuning, greedy:Bool, trace:Bool) throws {
        let policy = effective.sampling ?? SamplingPolicy()
        try policy.validate(effective)
        vocabSize = llama_vocab_n_tokens(vocab)
        minimum = policy.minimumTokens
        tracing = trace
        constrained = !policy.grammar.isEmpty
        temperature = greedy ? 0 : effective.temperature
        guard let chain = llama_sampler_chain_init(llama_sampler_chain_default_params()) else {
            throw LocalFailure("Sampler unavailable.")
        }
        self.chain = chain
        var bias = policy.bias
        guard bias.keys.allSatisfy({ $0 < vocabSize }) else { throw SamplingPolicy.Invalid.vocabulary }
        if minimum > 0 || policy.eosBias != 0 {
            endTokens = (0..<vocabSize).filter { llama_vocab_is_eog(vocab,$0) }
            guard !endTokens.isEmpty else { throw SamplingPolicy.Invalid.vocabulary }
            for id in endTokens where policy.eosBias != 0 { bias[id,default:0] += Float(policy.eosBias) }
        }
        if !bias.isEmpty {
            let values = bias.sorted { $0.key < $1.key }.map { llama_logit_bias(token:$0.key,bias:$0.value) }
            try add(llama_sampler_init_logit_bias(vocabSize,Int32(values.count),values),"bias")
        }
        if constrained { try add(llama_sampler_init_grammar(vocab,policy.grammar,"root"),"grammar") }
        if greedy || temperature == 0 {
            effective.temperature = 0
            try add(llama_sampler_init_greedy(),"greedy")
            return
        }
        if effective.seed < 0 { effective.seed = Int.random(in:0...Int(Int32.max)) }
        let seed = UInt32(effective.seed)
        for stage in policy.order {
            let layer: Native?
            switch stage {
            case .topK: layer = llama_sampler_init_top_k(Int32(effective.topK))
            case .topP: layer = llama_sampler_init_top_p(Float(effective.topP),1)
            case .minP: layer = llama_sampler_init_min_p(Float(effective.minP),1)
            case .penalties:
                let window = policy.repetitionWindow == 0 ? min(64,max(32,effective.maxOutput)) : policy.repetitionWindow
                layer = llama_sampler_init_penalties(vocabSize,Int32(window),Float(effective.repetition),
                                                     Float(policy.frequency),Float(policy.presence))
            case .dry:
                guard policy.dryMultiplier > 0 else { continue }
                let strings = policy.breakers.map { strdup($0) }
                defer { strings.forEach { free($0) } }
                guard !strings.contains(where:{ $0 == nil }) else { throw LocalFailure("Sampler unavailable.") }
                var pointers = strings.map { UnsafePointer<CChar>($0) }
                layer = llama_sampler_init_dry(vocab,Float(policy.dryMultiplier),Float(policy.dryBase),
                                               Int32(policy.dryAllowedLength),Int32(policy.dryWindow),&pointers,strings.count)
            case .typical:
                guard policy.typicalP < 1 else { continue }
                layer = llama_sampler_init_typical(Float(policy.typicalP),1)
            case .xtc:
                guard policy.xtcProbability > 0 else { continue }
                layer = llama_sampler_init_xtc(Float(policy.xtcProbability),Float(policy.xtcThreshold),1,seed)
            case .sigma:
                guard policy.sigma > 0 else { continue }
                layer = llama_sampler_init_top_n_sigma(Float(policy.sigma))
            case .temperature:
                if policy.adaptive {
                    adaptive = AdaptiveTemperature(temperature)
                    layer = adaptive?.make()
                } else if policy.temperatureDelta > 0 {
                    layer = llama_sampler_init_temp_ext(Float(temperature),Float(policy.temperatureDelta),Float(policy.temperatureExponent))
                } else {
                    layer = llama_sampler_init_temp(Float(temperature))
                }
            }
            try add(layer,stage.rawValue)
        }
        if policy.mirostat == 1 {
            try add(llama_sampler_init_mirostat(vocabSize,seed,Float(policy.tau),Float(policy.eta),100),"mirostat")
        } else if policy.mirostat == 2 {
            try add(llama_sampler_init_mirostat_v2(seed,Float(policy.tau),Float(policy.eta)),"mirostatV2")
        } else if policy.adaptivePTarget >= 0 {
            try add(llama_sampler_init_adaptive_p(Float(policy.adaptivePTarget),Float(policy.adaptivePDecay),seed),"adaptiveP")
        } else {
            try add(llama_sampler_init_dist(seed),"distribution")
        }
    }

    deinit { llama_sampler_free(chain); projection?.deallocate() }

    // A terminal backend stage prunes the auxiliary graph outputs only after
    // a token has actually been selected. Otherwise llama.cpp's CPU suffix
    // still needs all the candidates. The chain owns the callback lifetime.
    private var projection: UnsafeMutablePointer<llama_sampler_i>?
    func attach(context: OpaquePointer) -> Bool {
        guard !tracing, !constrained, minimum == 0, projection == nil,
              names.allSatisfy({ ["bias","greedy","topK","minP","topP","temperature","distribution","penalties"].contains($0) }),
              adaptive == nil else { return false }
        let iface = UnsafeMutablePointer<llama_sampler_i>.allocate(capacity:1)
        var methods = llama_sampler_i()
        methods.name = { _ in
            let name: StaticString = "selected-token"
            return UnsafeRawPointer(name.utf8Start).assumingMemoryBound(to:CChar.self)
        }
        methods.apply = { _,_ in } // CPU sampling already selected the token.
        methods.backend_init = { _,_,_ in true }
        methods.backend_apply = { _,_,_,data in
            guard let data, data.pointee.sampled != nil else { return }
            data.pointee.logits = nil
            data.pointee.probs = nil
            data.pointee.candidates = nil
        }
        iface.initialize(to:methods)
        guard let terminal = llama_sampler_init(iface,nil) else { iface.deallocate(); return false }
        projection = iface
        llama_sampler_chain_add(chain,terminal)
        return llama_set_sampler(context,0,chain)
    }
    func detach(context: OpaquePointer) {
        _ = llama_set_sampler(context,0,nil)
    }

    func sample(context:OpaquePointer, index:Int, row:Int32 = -1) throws -> Int32 {
        let inspecting = tracing && index < 128
        if !inspecting && !constrained && index >= minimum {
            return llama_sampler_sample(chain,context,row)
        }
        guard let logits = llama_get_logits_ith(context,row) else { throw LocalFailure("Sampler unavailable.") }
        return try sample(logits:UnsafePointer(logits),index:index,inspecting:inspecting)
    }

    func sample(logits:UnsafeBufferPointer<Float>,index:Int) throws -> Int32 {
        guard logits.count == Int(vocabSize), let data = logits.baseAddress else { throw LocalFailure("Sampler unavailable.") }
        return try sample(logits:data,index:index,inspecting:tracing && index < 128)
    }

    func sample(logits:[Float],index:Int) throws -> Int32 {
        guard logits.count == Int(vocabSize) else { throw LocalFailure("Sampler unavailable.") }
        return try logits.withUnsafeBufferPointer { buffer in
            guard let data = buffer.baseAddress else { throw LocalFailure("Sampler unavailable.") }
            return try sample(logits:data,index:index,inspecting:tracing && index < 128)
        }
    }

    private func sample(logits:UnsafePointer<Float>,index:Int,inspecting:Bool) throws -> Int32 {
        if scratch.isEmpty { scratch = Array(repeating:llama_token_data(),count:Int(vocabSize)) }
        return try scratch.withUnsafeMutableBufferPointer { buffer in
            for i in buffer.indices { buffer[i] = .init(id:Int32(i),logit:logits[i],p:0) }
            var array = llama_token_data_array(data:buffer.baseAddress,size:buffer.count,selected:-1,sorted:false)
            let raw = inspecting ? try StageDistribution(array) : nil
            var rows = [SamplingTrace]()
            func record(_ name:String, stats:StageDistribution) {
                guard let data = array.data, let raw else { return }
                var mass = 0.0
                for i in 0..<array.size where data[i].logit.isFinite {
                    mass += exp(Double(logits[Int(data[i].id)])-raw.maximum)/raw.denominator
                }
                let picked = array.selected >= 0 && array.selected < array.size ? data[Int(array.selected)] : nil
                let logP = picked.map { Double($0.logit) - stats.maximum - log(stats.denominator) }
                rows.append(.init(tokenIndex:index,stage:name,count:stats.count,entropy:stats.entropy,
                                  topProbability:stats.top[0].probability,retainedMass:min(1,mass),
                                  margin:stats.margin,token:picked?.id,logProbability:logP,
                                  temperature:adaptive?.adjusted ?? temperature,top:stats.top))
            }
            if let raw { record("raw",stats:raw) }
            if index < minimum {
                for id in endTokens { buffer[Int(id)].logit = -.infinity }
                if inspecting { record("minimumTokens",stats:try StageDistribution(array)) }
            }
            for (i,name) in names.enumerated() {
                guard let layer = llama_sampler_chain_get(chain,Int32(i)) else { throw LocalFailure("Sampler unavailable.") }
                llama_sampler_apply(layer,&array)
                if inspecting { record(name,stats:try StageDistribution(array)) }
                else if name == "grammar" {
                    guard let data = array.data, (0..<array.size).contains(where:{ data[$0].logit.isFinite }) else {
                        throw SamplingPolicy.Invalid.emptyCandidates
                    }
                }
            }
            guard array.selected >= 0, array.selected < array.size, let data = array.data,
                  data[Int(array.selected)].logit.isFinite else { throw SamplingPolicy.Invalid.emptyCandidates }
            let token = data[Int(array.selected)].id
            llama_sampler_accept(chain,token)
            traces.append(contentsOf:rows)
            return token
        }
    }
}
