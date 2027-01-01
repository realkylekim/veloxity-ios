// Host-only rendering microbenchmark. The final document still uses the full parser.
// swiftc -O -whole-module-optimization -enable-bare-slash-regex Core/Localization/Localization.swift Rendering/Markdown/{MessageMarkdown,MarkdownPlans,MarkdownSource}.swift Scripts/inference/stream_markdown_benchmark.swift -o /tmp/veloxity-markdown
import Foundation

@main
private enum MarkdownBenchmark {
    static func main() {
        let repeats = max(1, CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 5)
        var source = ""
        var snapshots = [String]()
        for index in 0..<32 {
            for part in ["A **short** paragraph with emphasis.", " 測試第 \(index + 1) 段的文字。", " 👩🏽‍💻 " + String(repeating: "漢字 ", count: 8), "Final *word*.\n\n"] {
                source.append(part)
                if source.utf8.count > 1024 { snapshots.append(source) }
            }
        }
        var renderer = MessageMarkdown.Stream()
        for snapshot in snapshots {
            precondition(renderer.render(snapshot) == MessageMarkdown.render(snapshot, cacheable: false))
        }
        func median(incremental: Bool) -> Double {
            var samples = [Double]()
            for _ in 0..<repeats {
                var renderer = MessageMarkdown.Stream()
                let start = DispatchTime.now().uptimeNanoseconds
                var runs = 0
                for snapshot in snapshots {
                    let text = incremental ? renderer.render(snapshot) : MessageMarkdown.render(snapshot, cacheable: false)
                    runs += text.runs.count
                }
                precondition(runs > 0)
                samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            }
            return samples.sorted()[repeats / 2]
        }
        print("bytes=\(source.utf8.count) snapshots=\(snapshots.count) samples=\(repeats) full_ms=\(median(incremental:false)) incremental_ms=\(median(incremental:true))")
    }
}
