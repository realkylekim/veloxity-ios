// Run from the project root with
// swiftc -O -whole-module-optimization -g Intelligence/Runtime/TokenStream.swift Scripts/inference/stream_benchmark.swift -o /tmp/veloxity-stream && /tmp/veloxity-stream
// For process-level allocation comparison, run the same binary twice using
// xcrun xctrace record --template Allocations --output before.trace --launch -- /tmp/veloxity-stream --before
// xcrun xctrace record --template Allocations --output after.trace --launch -- /tmp/veloxity-stream --after
// xcrun xctrace export --input before.trace --xpath '/trace-toc/run[@number="1"]/tracks/track[@name="Allocations"]/details/detail[@name="Statistics"]'
// Host parser microbenchmark. Feed the same UTF-8 bytes to both parsers and request a
// snapshot every four pieces. Excludes model execution, token_to_piece, rendering and I/O.
import Foundation

private enum Reference {
    // LocalEngine.visible and DotContext.stripControlTokens from the pre-refactor working tree.
    static let controls = try! NSRegularExpression(
        pattern: #"(?is)<(?:think|thought)\b[^>]*>.*?(?:</(?:think|thought)>|\z)|<(?:\||/?)(?:im_start|im_end|end_of_turn|start_of_turn|eot_id|endoftext)[^>]*>"#
    )
    static func strip(_ raw: String) -> String {
        controls.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..<raw.endIndex, in: raw),
                                         withTemplate: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func run(_ pieces: [[UInt8]]) -> (String, Int) {
        let stops = ["<|im_end|>", "<|eot_id|>", "<end_of_turn>", "</s>", "<|endoftext|>"]
        let patterns = stops.map { Data($0.utf8) }
        let reach = patterns.map(\.count).max() ?? 0
        func visible(_ raw: String) -> String {
            var value = raw
            for stop in stops {
                if let range = value.range(of: stop) { value = String(value[..<range.lowerBound]) }
            }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if let end = trimmed.range(of: "</think>") { return strip(String(trimmed[end.upperBound...])) }
            return trimmed.hasPrefix("<think>") || "<think>".hasPrefix(trimmed) ? "" : strip(value)
        }
        var bytes = Data(), total = 0
        for (index, piece) in pieces.enumerated() {
            bytes.append(contentsOf: piece)
            let fresh = bytes.suffix(reach + piece.count)
            if patterns.contains(where: { fresh.range(of: $0) != nil }) { break }
            if index % 4 == 0, let text = String(data: bytes, encoding: .utf8) {
                total += visible(text).utf8.count
            }
        }
        return (visible(String(decoding: bytes, as: UTF8.self)), total)
    }
}

@main
private enum Measure {
    #if !BASELINE_ONLY
    static func incremental(_ pieces: [[UInt8]]) -> (String, Int) {
        var output = TokenStream()
        var total = 0
        for (index, piece) in pieces.enumerated() {
            piece.withUnsafeBytes { output.append($0) }
            if output.stopped { break }
            if index % 4 == 0 { total += output.snapshot().utf8.count }
        }
        return (output.finish(), total)
    }
    #endif

    static func main() {
        let loops = max(1, CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 5)
        for count in [256, 1024, 2048] {
            let group = ["程式", "碼", "\n", "`return`", " ", "réponse", " 👩🏽‍💻", ". "].map { Array($0.utf8) }
            var pieces = (0..<count).map { group[$0 % group.count] }
            pieces[0] = Array("<think>hidden</think>程式".utf8)
            pieces += [Array("<|im_end|>discard".utf8)]
            #if !BASELINE_ONLY
            if let mode = CommandLine.arguments.dropFirst().first, ["--before", "--after"].contains(mode) {
                // Multiple requests keep the faster variant alive for the trace injector.
                let repeats = max(1, CommandLine.arguments.dropFirst(2).first.flatMap(Int.init) ?? 12)
                var checksum = 0
                for _ in 0..<repeats {
                    autoreleasepool {
                        let result = mode == "--before" ? Reference.run(pieces) : incremental(pieces)
                        checksum += result.0.utf8.count + result.1
                    }
                }
                print("pieces=\(count) requests=\(repeats) checksum=\(checksum)")
                continue
            }
            #endif
            let expected = Reference.run(pieces)
            func median(_ run: ([[UInt8]]) -> (String, Int)) -> Double {
                var timings: [Double] = []
                for _ in 0..<loops {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let result = run(pieces)
                    timings.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                    precondition(result == expected)
                }
                return timings.sorted()[loops / 2]
            }
            let before = median(Reference.run)
            print("pieces=\(count) bytes=\(expected.0.utf8.count) samples=\(loops) before_ms=\(before)", terminator: "")
            #if !BASELINE_ONLY
            precondition(incremental(pieces) == expected)
            print(" after_ms=\(median(incremental))", terminator: "")
            #endif
            print()
        }
    }
}
