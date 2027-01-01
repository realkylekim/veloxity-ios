import Foundation
#if canImport(llama)
import llama

/// One buffer per generation. A custom vocabulary can contain pieces larger than
/// 4 KiB. llama_token_to_piece reports the required capacity as a negative size.
struct TokenPieceBuffer {
    private var storage = [CChar](repeating: 0, count: 4096)

    mutating func append(vocab: OpaquePointer, token: Int32, to stream: inout TokenStream) throws {
        var size = llama_token_to_piece(vocab, token, &storage, Int32(storage.count), 0, false)
        if size < 0, size != .min, -size > storage.count {
            storage = [CChar](repeating: 0, count: Int(-size))
            size = llama_token_to_piece(vocab, token, &storage, Int32(storage.count), 0, false)
        }
        guard size >= 0, Int(size) <= storage.count else { throw LocalFailure("Invalid model output.") }
        // ggml vocabularies can mark reasoning delimiters as CONTROL, in
        // which case token_to_piece(special: false) yields an empty piece.
        if size == 0, llama_vocab_is_control(vocab, token), let text = llama_vocab_get_text(vocab, token) {
            stream.appendControl(String(cString: text))
            return
        }
        storage.withUnsafeBytes { stream.append(UnsafeRawBufferPointer(rebasing: $0.prefix(Int(size)))) }
    }
}
#endif

/// Byte-oriented Aho–Corasick matcher. A state's trie path is also the suffix
/// withheld from downstream consumers. No per-piece Data or sliding window.
private struct StopTable {
    struct Node {
        var next = [UInt8: Int]()
        var failure = 0
        var match = 0
        let pattern: Int
        let depth: Int
    }
    static let defaults = ["<|im_end|>", "<|eot_id|>", "<end_of_turn>", "</s>", "<|endoftext|>"]
    static let standard = StopTable([])
    let patterns: [[UInt8]]
    private(set) var nodes = [Node(pattern: 0, depth: 0)]

    init(_ custom: [String]) {
        patterns = (Self.defaults + custom).map { Array($0.utf8) }
        for (id, pattern) in patterns.enumerated() where !pattern.isEmpty {
            var here = 0
            for byte in pattern {
                if let child = nodes[here].next[byte] {
                    here = child
                } else {
                    let child = nodes.count
                    nodes[here].next[byte] = child
                    nodes.append(Node(pattern: id, depth: nodes[here].depth + 1))
                    here = child
                }
            }
            nodes[here].match = pattern.count
        }
        var queue = Array(nodes[0].next.values)
        var index = 0
        while index < queue.count {
            let here = queue[index]
            index += 1
            for (byte, child) in nodes[here].next {
                let fallback = advance(nodes[here].failure, byte)
                nodes[child].failure = fallback
                nodes[child].match = max(nodes[child].match, nodes[fallback].match)
                queue.append(child)
            }
        }
    }

    func advance(_ state: Int, _ byte: UInt8) -> Int {
        var node = state
        while true {
            if let child = nodes[node].next[byte] { return child }
            if node == 0 { return 0 }
            node = nodes[node].failure
        }
    }
}

/// Private to one request. A snapshot contains only public text. An agent can
/// receive its tool protocol once, via finish(), without streaming its arguments.
struct TokenStream {
    typealias OnDelta = @MainActor @Sendable (Delta) -> Void

    enum Delta: Equatable, Sendable {
        case append(String)
        case replace(String)
    }

    private let table: StopTable
    private let toolCalls: Bool
    private var state = 0
    private(set) var stopped = false
    private var finished = false
    private var reasoningDepth: Int
    private var tool = [UInt8]()
    private var answer = ""
    private var pending = [UInt8]()
    private var ready = 0
    private var reset = false
    private var partial = [UInt8]()
    private var scalarLength = 0
    var inReasoning: Bool { reasoningDepth > 0 }
    var hasVisibleText: Bool { ready > 0 || !answer.isEmpty }
    var hasChanges: Bool { ready > 0 || reset }

    init(stops: [String] = [], opensReasoning: Bool = false, toolCalls: Bool = false) {
        table = stops.isEmpty ? .standard : StopTable(stops)
        reasoningDepth = opensReasoning ? 1 : 0
        self.toolCalls = toolCalls
        partial.reserveCapacity(4)
        pending.reserveCapacity(128)
    }

    mutating func appendControl(_ spelling: String) {
        // Never expose arbitrary special tokens as user text.
        switch spelling.lowercased() {
        case "<think>", "</think>", "<thought>", "</thought>":
            append(spelling.utf8)
        case "<tool_call>" where toolCalls:
            append(spelling.utf8)
        default:
            if table.patterns.contains(where: { $0.elementsEqual(spelling.utf8) }) { append(spelling.utf8) }
        }
    }

    mutating func append<Bytes: Collection>(_ bytes: Bytes) where Bytes.Element == UInt8 {
        if bytes.withContiguousStorageIfAvailable({ append(UnsafeRawBufferPointer($0)) }) == nil {
            Array(bytes).withUnsafeBytes { append($0) }
        }
    }

    // Keep the decoding loop concrete even in non-whole-module builds.
    mutating func append(_ bytes: UnsafeRawBufferPointer) {
        guard !stopped, !finished else { return }
        for byte in bytes {
            let old = state
            state = table.advance(old, byte)
            if old == 0, state == 0 {
                consume(byte)
                continue
            }
            let next = table.nodes[state]
            let held = next.match > 0 ? next.match : next.depth
            let prior = table.nodes[old]
            let released = prior.depth + 1 - held
            if released > 0 {
                for b in table.patterns[prior.pattern].prefix(min(prior.depth, released)) { consume(b) }
                if held == 0 { consume(byte) }
            }
            if next.match > 0 {
                stopped = true
                state = 0
                return
            }
        }
    }

    /// Commit only complete scalars, leaving trailing whitespace pending until
    /// it is known to be inside the reply. A stray closing tag resets the draft.
    mutating func takeDelta() -> Delta? {
        guard hasChanges else { return nil }
        let text = String(decoding: pending.prefix(ready), as: UTF8.self)
        if ready == pending.count { pending.removeAll(keepingCapacity: true) }
        else { pending.removeFirst(ready) }
        ready = 0
        answer.append(text)
        defer { reset = false }
        return reset ? .replace(text) : .append(text)
    }

    mutating func snapshot() -> String {
        _ = takeDelta()
        return answer
    }

    mutating func finish() -> String {
        if !finished {
            finished = true
            // An incomplete custom stop at EOS is ordinary output.
            let node = table.nodes[state]
            for byte in table.patterns[node.pattern].prefix(node.depth) { consume(byte) }
            state = 0
            if !tag.isEmpty, !inReasoning { flushTag() }
            if !partial.isEmpty { flushScalar() }
        }
        let text = snapshot()
        guard !tool.isEmpty else { return text }
        return text + String(decoding: pending, as: UTF8.self)
            + String(decoding: tool, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Protocol tags

    private enum Tag { case opening, closing, control, call }
    private static let markers: [([UInt8], Tag)] = {
        var markers: [(String, Tag)] = [("<think", .opening), ("<thought", .opening),
                                        ("</think>", .closing), ("</thought>", .closing),
                                        ("<tool_call>", .call)]
        for name in ["im_start", "im_end", "end_of_turn", "start_of_turn", "eot_id", "endoftext"] {
            for prefix in ["<|", "<", "</"] { markers.append((prefix + name, .control)) }
        }
        return markers.map { (Array($0.0.utf8), $0.1) }
    }()
    private var tag = [UInt8]()
    private var attribute: Tag?

    private mutating func consume(_ byte: UInt8) {
        if !tool.isEmpty {
            tool.append(byte)
            return
        }
        if let attribute {
            if byte == 62 {
                if attribute == .opening { reasoningDepth += 1 }
                self.attribute = nil
            }
            return
        }
        if byte == 60 {
            if !tag.isEmpty { flushTag() }
            tag.append(byte)
            return
        }
        guard !tag.isEmpty else {
            if !inReasoning { emit(byte) }
            return
        }
        tag.append(byte)
        for (label, kind) in Self.markers {
            if kind == .call, !toolCalls { continue }
            guard tag.count <= label.count + (kind == .opening ? 1 : 0) else { continue }
            let matches = zip(tag, label).allSatisfy { a, b in
                a == b || (a >= 65 && a <= 90 && a + 32 == b)
            }
            guard matches else { continue }
            switch kind {
            case .opening:
                guard tag.count > label.count else { return }
                // A word like <thinking> is prose, not a protocol opener.
                if byte == 95 || (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) { continue }
                if byte == 62 { reasoningDepth += 1 }
                else { attribute = .opening }
            case .control:
                guard tag.count == label.count else { return }
                attribute = .control
            case .closing:
                guard tag.count == label.count else { return }
                if inReasoning { reasoningDepth -= 1 }
                else {
                    // Some templates imply the opener. Match the existing final
                    // sanitization if an unexpected close is received.
                    reset = reset || !answer.isEmpty
                    answer.removeAll(keepingCapacity: true)
                    pending.removeAll(keepingCapacity: true)
                    partial.removeAll(keepingCapacity: true)
                    ready = 0
                }
            case .call:
                guard tag.count == label.count else { return }
                if !inReasoning { tool.append(contentsOf: label) }
            }
            tag.removeAll(keepingCapacity: true)
            return
        }
        flushTag()
    }

    private mutating func flushTag() {
        if !inReasoning { for byte in tag { emit(byte) } }
        tag.removeAll(keepingCapacity: true)
    }

    // MARK: Piece boundaries

    private mutating func emit(_ byte: UInt8) {
        if !partial.isEmpty {
            if byte & 0xc0 == 0x80 {
                partial.append(byte)
                if partial.count == scalarLength { flushScalar() }
                return
            }
            flushScalar()
        }
        if byte < 128 {
            let space = byte == 32 || (9...13).contains(byte)
            if space && !hasVisibleText { return }
            pending.append(byte)
            if !space { ready = pending.count }
            return
        }
        scalarLength = byte < 0xc2 || byte > 0xf4 ? 1 : byte < 0xe0 ? 2 : byte < 0xf0 ? 3 : 4
        partial.append(byte)
        if scalarLength == 1 { flushScalar() }
    }

    /// The standard library handles overlong encodings, surrogates and
    /// truncated scalars exactly as String(decoding:as:) does at EOS.
    private mutating func flushScalar() {
        partial.withUnsafeBufferPointer { bytes in
            var input = bytes.makeIterator()
            var decoder = UTF8()
            while true {
                switch decoder.decode(&input) {
                case .scalarValue(let scalar):
                    // Foundation's whitespace set also includes zero-width space.
                    let space = scalar.properties.isWhitespace || scalar.value == 0x200B
                    if space && !hasVisibleText { continue }
                    for byte in scalar.utf8 { pending.append(byte) }
                    if !space { ready = pending.count }
                case .error:
                    for byte in "�".utf8 { pending.append(byte) }
                    ready = pending.count
                case .emptyInput:
                    return
                }
            }
        }
        partial.removeAll(keepingCapacity: true)
    }
}
