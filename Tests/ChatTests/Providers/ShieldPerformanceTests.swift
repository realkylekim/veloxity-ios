import XCTest
@testable import Veloxity

final class ShieldPerformanceTests:XCTestCase {
    func testFullDetection() throws {
        let tagger = try XCTUnwrap(ShieldTagger(model:shieldURL))
        let all = ShieldNamesTests()
        let corpus = try ShieldNamesTests.examples.split(separator:"@").map { group in
            try group.split(separator:"\n").dropFirst().map { try all.parse($0).0 }
        }
        let mix = (0..<28).flatMap { i in corpus.map { $0[i] } }.joined(separator:"\n")
        let templates = [
            ("latin","Can Anna Roberts meet me at 215 Sycamore Drive? We'll stop by the Oak Tree Foundation. "),
            ("mixed",mix),
            ("han","我明天要和李雅雯一起去東山醫院，回程把文件送到松江路26號3樓。\n"),
            ("numbers","Please tell my friend Sarah Woods to use mail@river.example for the booking on 2028-04-15. ")
        ]
        for (label,template) in templates {
            var body = ""
            while body.utf8.count < 10240 { body += template }
            var sample = ""
            for c in body {
                if sample.utf8.count+c.utf8.count > 10236 { break }
                sample.append(c)
            }
            sample += String(repeating:" ",count:10236-sample.utf8.count)
            var times = [Double]()
            for i in 0...11 {
                // Change the input before each measurement so the rules cache misses.
                let text = sample + String(format:"%04d",i)
                XCTAssertEqual(text.utf8.count,10240)
                let start = DispatchTime.now().uptimeNanoseconds
                let hits = ShieldDetector().find(text,names:tagger)
                let ms = Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
                XCTAssertFalse(hits.isEmpty)
                if i > 0 { times.append(ms) }
            }
            print("Full 10240 bytes",label,"median ms",times.sorted()[5],"max",times.max()!)
        }
        fflush(stdout)
    }
}
