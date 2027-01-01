import Foundation
import llama

/// A two-leaf compressed radix tree. Edges are ranges in COW token arrays.
/// There is one live branch and one undo/alternate branch, never a second
/// allocation of the entire attention arena. A node is never shared by owners.
struct PrefixRadix {
    private(set) var live = [Int32]()
    private(set) var alternate = [Int32]()
    private var fork = 0

    static func prefix(_ a: [Int32], _ b: [Int32], from: Int = 0) -> Int {
        var i = from
        while i < a.count && i < b.count && a[i] == b[i] { i += 1 }
        return i
    }

    mutating func commit(_ tokens: [Int32], checkpoint: [Int32]) {
        live = tokens
        alternate = checkpoint
        fork = Self.prefix(tokens, checkpoint)
    }

    func matches(_ input: [Int32]) -> (live: Int, alternate: Int) {
        let n = Self.prefix(live, input)
        if n < fork { return (n,n) }
        return (n, n > fork ? fork : Self.prefix(alternate, input, from: fork))
    }
}

/// All mutations run on LocalEngine. Native memory is owned by the session, and
/// released explicitly before the parent model. Sequence 1 is never sampled.
final class InferenceSessionManager {
    private(set) var tree = PrefixRadix()
    private var checkpoint = [Int32]()
    let recurrent: Bool
    let window: Int
    let slots: Int
    init(model: OpaquePointer, context: OpaquePointer) {
        recurrent = llama_model_is_hybrid(model) || llama_model_is_recurrent(model)
        window = Int(llama_model_n_swa(model))
        slots = Int(llama_n_seq_max(context))
    }

    func commit(_ tokens: [Int32]) { tree.commit(tokens, checkpoint:checkpoint) }

    /// Before the model-specific assistant / thinking suffix. This is a full
    /// recurrent state boundary. Arbitrary SSM tails cannot be truncated.
    func boundary(for count: Int) -> Int? {
        guard recurrent, slots > 1, window == 0, count > 32 else { return nil }
        return count - 8
    }

    func save(_ ctx: OpaquePointer, tokens: [Int32]) {
        guard slots > 1, let memory = llama_get_memory(ctx),
              !tokens.isEmpty, llama_memory_seq_pos_max(memory,0) == tokens.count - 1 else { return }
        guard llama_memory_seq_rm(memory,1,-1,-1) else { return }
        checkpoint.removeAll()
        llama_memory_seq_cp(memory,0,1,0,-1)
        if llama_memory_seq_pos_max(memory,1) == tokens.count - 1 { checkpoint = tokens }
    }

    /// The on-device tool router asks a separate short question before the
    /// real answer. Temporarily use sequence 0 without including its private
    /// classification in either the dialogue or the persistent prefix.
    func beginAuxiliary(_ ctx: OpaquePointer, required: Int) -> Bool {
        guard slots > 1, window == 0, let memory = llama_get_memory(ctx) else { return false }
        if !recurrent && !tree.live.isEmpty { save(ctx,tokens:tree.live) }
        guard !checkpoint.isEmpty, checkpoint.count + required <= Int(llama_n_ctx(ctx)),
              llama_memory_seq_pos_max(memory,1) == checkpoint.count - 1 else { return false }
        return llama_memory_seq_rm(memory,0,-1,-1)
    }

    func finishAuxiliary(_ ctx: OpaquePointer) -> Bool {
        guard let memory = llama_get_memory(ctx), llama_memory_seq_rm(memory,0,-1,-1),
              !checkpoint.isEmpty, llama_memory_seq_pos_max(memory,1) == checkpoint.count - 1 else { return false }
        commit([])
        return true
    }

    func restore(_ ctx: OpaquePointer, input: [Int32], output: Int) -> Int {
        guard let memory = llama_get_memory(ctx), !input.isEmpty else { return 0 }
        let match = tree.matches(input)
        let end = input.count - 1 // one fresh logit row
        let a = min(end,match.live)
        let b = min(end,match.alternate)
        func reset() -> Int {
            llama_memory_clear(memory,true)
            checkpoint.removeAll()
            return 0
        }
        let exactCheckpoint = b > 0 && b == checkpoint.count
        if recurrent {
            if a == tree.live.count && a > 0 && llama_memory_seq_pos_max(memory,0) == a - 1 { return a }
            guard exactCheckpoint, window == 0, llama_memory_seq_pos_max(memory,1) == b - 1,
                  llama_memory_seq_rm(memory,0,-1,-1) else { return reset() }
            llama_memory_seq_cp(memory,1,0,0,-1)
            return llama_memory_seq_pos_max(memory,0) == b - 1 ? b : reset()
        }

        var same = a
        if b > a, slots > 1, llama_memory_seq_pos_max(memory,1) == checkpoint.count - 1 {
            guard llama_memory_seq_rm(memory,0,-1,-1) else { return reset() }
            llama_memory_seq_cp(memory,1,0,0,Int32(b))
            same = b
        } else if slots > 1, a > 0, tree.live.count > a, match.live < tree.live.count,
                  tree.live.count - a + input.count + output <= Int(llama_n_ctx(ctx)) {
            save(ctx, tokens:tree.live)
        }
        guard same > 0, llama_memory_seq_rm(memory,0,Int32(same),-1),
              llama_memory_seq_pos_max(memory,0) == same - 1,
              llama_memory_seq_pos_min(memory,0) <= max(0,same-window) else { return reset() }
        // Capacity in a unified KV arena is global. Evict the spare branch
        // before it could shorten the live sequence or cause a failed decode.
        if !checkpoint.isEmpty && checkpoint.count + input.count + output > Int(llama_n_ctx(ctx)) {
            guard llama_memory_seq_rm(memory,1,-1,-1) else { return reset() }
            checkpoint.removeAll()
        }
        return same
    }
}

/// Lookup uses a deterministic draft (a point mass). Sampling the *target*
/// once, in order, accepts with p(d). Conditional on a mismatch the sampled
/// token already has distribution p(x)/(1-p(d)), x != d. No speculative draw
/// ever mutates RNG, grammar, penalties, Mirostat or streaming state.
struct PromptLookup {
    private struct Gram: Hashable {
        let a,b,c: Int32
    }
    private var tokens: [Int32]
    private var last: [Gram:Int] = [:]
    private var previous = [Int]()
    private var length = 3
    private(set) var proposed = 0
    private(set) var accepted = 0
    private(set) var batches = 0
    private(set) var rejected = 0
    private(set) var disabled = false
    let maximum: Int

    init(prompt: [Int32], maximum: Int) {
        self.maximum = maximum
        tokens = []
        tokens.reserveCapacity(prompt.count + 256)
        previous.reserveCapacity(prompt.count + 256)
        guard maximum > 0 else { disabled = true; return }
        for token in prompt { _ = append(token) }
    }

    private mutating func append(_ token: Int32) -> Int {
        tokens.append(token)
        let i = tokens.count - 1
        var prior = -1
        if i >= 2 {
            let g = Gram(a:tokens[i-2],b:tokens[i-1],c:token)
            prior = last.updateValue(i,forKey:g) ?? -1
        }
        previous.append(prior)
        return prior
    }

    mutating func observe(_ token: Int32, room: Int, propose: Bool) -> [Int32] {
        guard !disabled else { return [] }
        var i = append(token)
        guard propose, room >= 2 else { return [] }
        var best = 0, start = 0
        for _ in 0..<6 {
            guard i >= 2 else { break }
            let tail = tokens.count - 1
            var n = 3
            while n <= i && n < 32 && tokens[i-n] == tokens[tail-n] { n += 1 }
            if n > best && tail-i >= 2 { best = n; start = i+1 }
            i = previous[i]
        }
        guard best >= 4 else { return [] }
        let count = min(length, maximum, room, tokens.count - start)
        guard count >= 2 else { return [] }
        proposed += count
        batches += 1
        return Array(tokens[start..<(start + count)])
    }
    mutating func accept(last: Bool) {
        accepted += 1
        if last { length = min(maximum,length+1) }
    }
    mutating func reject() {
        rejected += 1
        length = max(2,length-1)
        if batches >= 3 && accepted*2 < proposed { disabled = true }
    }
    mutating func evaluate(cost: Double, baseline: Double) {
        if batches >= 3 && baseline > 0 && cost >= baseline * Double(batches+accepted) { disabled = true }
    }
}
