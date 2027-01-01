import CryptoKit
import Foundation

/// Taiwan Mandarin only. The language policy supplies unresolved grapheme
/// offsets after user corrections and trusted phrase matches. Missing or
/// uncertain predictions deliberately fall through to the local lexicon.
final class MandarinG2PW: @unchecked Sendable {
    static let shared = MandarinG2PW()
    private static let batchSize = 4
    private static let queryBudget = 24
    private static let modelDigest = "17336326863533531945c17b6085806b74cf7b9f302b896613e99cbe89266d9b"

    private let folder: URL?
    // All session access, including pressure-driven unload, owns this lock.
    private let lock = NSLock()
    private var vocabulary: Vocabulary?
    private var model: OpaquePointer?
    private var failed = false

    init(folder: URL? = Bundle.main.resourceURL?.appendingPathComponent("Mandarin", isDirectory: true)) {
        self.folder = folder
    }

    deinit { VXMandarinG2PWClose(model) }

    func unload() {
        lock.withLock {
            VXMandarinG2PWClose(model)
            model = nil
            vocabulary = nil
            failed = false
        }
    }

    func predict(_ text: String, positions: [Int]) -> [Int: String] {
        guard !positions.isEmpty, !Task.isCancelled, let folder else { return [:] }
        let source = Array(text)
        guard positions.contains(where: {
            source.indices.contains($0) && source[$0].unicodeScalars.first?.properties.isIdeographic == true
        }) else { return [:] }

        lock.lock()
        defer { lock.unlock() }
        guard !failed, !Task.isCancelled else { return [:] }
        let local = folder.appendingPathComponent("g2pw_int8.onnx")
        // Absent weights are not a failure. They can arrive later in the session.
        guard let path = FileManager.default.fileExists(atPath: local.path) ? local
            : ModelFiles.shared.url("Mandarin/g2pw_int8.onnx") else { return [:] }
        if vocabulary == nil {
            guard FileManager.default.isReadableFile(atPath: path.path),
                  let loaded = Vocabulary(folder: folder) else {
                failed = true
                return [:]
            }
            vocabulary = loaded
        }
        guard let vocabulary else { return [:] }
        // Coalesce repeated identical contexts within this call. No transcripts
        // or token sequences are held in the shared session between turns.
        var rows = [Query]()
        var offsets = [Query: [Int]]()
        for p in positions where source.indices.contains(p) {
            guard !Task.isCancelled else { return [:] }
            guard let row = vocabulary.query(source, at: p) else { continue }
            if offsets[row] == nil {
                if rows.count == Self.queryBudget { break }
                rows.append(row)
            }
            offsets[row, default: []].append(p)
        }
        guard !rows.isEmpty else { return [:] }
        if model == nil {
            guard Self.valid(path), let loaded = path.withUnsafeFileSystemRepresentation({
                VXMandarinG2PWOpen($0, vocabulary.labels.count)
            }) else {
                failed = true
                return [:]
            }
            model = loaded
        }
        var result: [Int: String] = [:]
        for i in stride(from: 0, to: rows.count, by: Self.batchSize) {
            guard !Task.isCancelled else { return [:] }
            let batch = rows[i..<min(i + Self.batchSize, rows.count)]
            guard let predictions = run(batch, vocabulary: vocabulary) else {
                // Avoid retrying a damaged or incompatible graph for every phrase.
                VXMandarinG2PWClose(model)
                model = nil
                failed = true
                return [:]
            }
            for (row, label) in zip(batch, predictions) {
                guard let label else { continue }
                for p in offsets[row] ?? [] { result[p] = label }
            }
        }
        return Task.isCancelled ? [:] : result
    }

    private static func valid(_ path: URL) -> Bool {
        guard let data = try? Data(contentsOf: path, options: .alwaysMapped),
              data.count == 159_708_997 else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == modelDigest
    }

    private func run(_ rows: ArraySlice<Query>, vocabulary: Vocabulary) -> [String?]? {
        let width = rows.map { $0.tokens.count }.max() ?? 0
        let classCount = vocabulary.labels.count
        var ids = [Int64](repeating: 0, count: rows.count * width)
        let lengths = rows.map { Int64($0.tokens.count) }
        var characters = rows.map { $0.character }
        var positions = rows.map { $0.position }
        var masks = [Float](repeating: 0, count: rows.count * classCount)
        var probabilities = [Float](repeating: 0, count: masks.count)
        for (i, row) in rows.enumerated() {
            let start = i * width
            ids.replaceSubrange(start..<(start + row.tokens.count), with: row.tokens)
            for label in vocabulary.allowed[Int(row.character)] { masks[i * classCount + label] = 1 }
        }
        guard VXMandarinG2PWRun(model, rows.count, width, classCount, &ids, lengths, &characters,
                                &positions, &masks, &probabilities) == 1 else { return nil }
        return rows.enumerated().map { i, row -> String? in
            // g2pW already returns masked probabilities. A second softmax
            // would flatten a confident reading over all 1,305 classes.
            var winner: Int?
            var best: Float = 0, second: Float = 0
            for candidate in vocabulary.allowed[Int(row.character)] {
                let score = probabilities[i * classCount + candidate]
                guard score.isFinite && (0...1.001).contains(score) else { return nil }
                if score > best { second = best; best = score; winner = candidate }
                else { second = max(second, score) }
            }
            guard best >= 0.65, best - second >= 0.20, let winner else { return nil }
            return vocabulary.labels[winner]
        }
    }

    private struct Query: Hashable {
        var tokens: [Int64]
        var character: Int64
        var position: Int64
    }

    private struct Vocabulary {
        let bert: [String: Int64]
        let labels: [String]
        let characters: [UInt32: Int64]
        let allowed: [[Int]]

        init?(folder: URL) {
            guard let vocab = try? String(contentsOf: folder.appendingPathComponent("vocab.txt"), encoding: .utf8),
                  let table = try? String(contentsOf: folder.appendingPathComponent("POLYPHONIC_CHARS.txt"), encoding: .utf8)
            else { return nil }
            // U+2028 and U+2029 are actual BERT tokens. Split only on LF.
            var words = [String: Int64]()
            for (index, token) in vocab.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if !token.isEmpty { words[String(token)] = Int64(index) }
            }
            guard words["[PAD]"] == 0, words["[UNK]"] == 100, words["[CLS]"] == 101,
                  words["[SEP]"] == 102, words.values.max() == 21127 else { return nil }
            var byCharacter = [UInt32: Set<String>]()
            for line in table.split(separator: "\n") {
                let pair = line.split(separator: "\t")
                guard pair.count == 2, pair[0].unicodeScalars.count == 1,
                      let scalar = pair[0].unicodeScalars.first, let tone = pair[1].last,
                      ("1"..."5").contains(tone) else { return nil }
                byCharacter[scalar.value, default: []].insert(String(pair[1]))
            }
            // The exported classifier uses Python's Unicode scalar ordering,
            // independent of the UI locale and the original TSV row order.
            let chars = byCharacter.keys.sorted()
            let phonemes = Set(byCharacter.values.joined()).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            guard chars.count == 3582, phonemes.count == 1305 else { return nil }
            let index = Dictionary(uniqueKeysWithValues: phonemes.enumerated().map { ($0.element, $0.offset) })
            self.bert = words
            self.characters = Dictionary(uniqueKeysWithValues: chars.enumerated().map { ($0.element, Int64($0.offset)) })
            self.labels = phonemes
            self.allowed = chars.map { byCharacter[$0, default: []].compactMap { index[$0] }.sorted() }
        }

        func query(_ text: [Character], at p: Int) -> Query? {
            guard let code = text[p].unicodeScalars.first, let character = characters[code.value] else { return nil }
            let end = min(text.count, p + 16)
            var i = max(0, p - 16)
            var tokens: [Int64] = [101]
            var position: Int64 = 0
            while i < end {
                if i == p { position = Int64(tokens.count) }
                let c = text[i]
                if c.isASCII && (c.isLetter || c.isNumber) {
                    let start = i
                    repeat { i += 1 } while i < end && text[i].isASCII && (text[i].isLetter || text[i].isNumber)
                    tokens.append(contentsOf: wordPieces(text[start..<i]))
                } else {
                    if !c.isWhitespace { tokens.append(bert[String(c)] ?? 100) }
                    i += 1
                }
            }
            tokens.append(102)
            return Query(tokens: tokens, character: character, position: position)
        }

        private func wordPieces(_ word: ArraySlice<Character>) -> [Int64] {
            let letters = Array(String(word).lowercased())
            var pieces = [Int64]()
            var start = 0
            while start < letters.count {
                var end = letters.count
                while end > start {
                    let token = (start == 0 ? "" : "##") + String(letters[start..<end])
                    if let id = bert[token] { pieces.append(id); break }
                    end -= 1
                }
                guard end > start else { return [100] }
                start = end
            }
            return pieces
        }
    }
}
