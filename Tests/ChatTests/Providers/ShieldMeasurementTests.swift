import XCTest
@testable import Veloxity

final class ShieldMeasurementTests:XCTestCase {
    struct Score {
        var tp = 0, fp = 0, fn = 0
        func rate(_ total:Int) -> String { total == 0 ? "n/a" : String(format:"%.4f",Double(tp)/Double(total)) }
        var report:String { "\(tp) \(fp) \(fn) \(rate(tp+fp)) \(rate(tp+fn))" }
    }
    static func rows(_ held:Bool) throws -> [(String,String,Set<ShieldFinding>)] {
        let pattern = try NSRegularExpression(pattern:#"\[([a-z]+):([^\]]+)\]"#)
        var rows:[(String,String,Set<ShieldFinding>)] = [], lang = "", i = 0
        for line in ShieldCorpus.rows.split(separator:"\n").map(String.init) {
            if line.first == "#" { lang = String(line.dropFirst()); i = 0; continue }
            i += 1
            if (i%3 == 0) != held { continue }
            let ns = line as NSString
            var text = "", start = 0, spans = Set<ShieldFinding>()
            for m in pattern.matches(in:line,range:NSRange(location:0,length:ns.length)) {
                text += ns.substring(with:NSRange(start..<m.range.location))
                let from = text.utf16.count, kind = try XCTUnwrap(ShieldKind(rawValue:ns.substring(with:m.range(at:1))))
                text += ns.substring(with:m.range(at:2)); start = NSMaxRange(m.range)
                spans.insert(.init(kind:kind,range:from..<text.utf16.count))
            }
            text += ns.substring(from:start)
            XCTAssertFalse(text.contains("["))
            rows.append((lang,text,spans))
        }
        return rows
    }
    func measure(_ held:Bool) throws {
        let rows = try Self.rows(held)
        XCTAssertEqual(rows.count,held ? 130 : 260)
        var results = Dictionary(uniqueKeysWithValues:ShieldKind.allCases.map { ($0.rawValue,Score()) })
        for (lang,text,want) in rows {
            let got = Set(ShieldDetector().find(text))
            if !held && got != want { print("DIFF",lang,text,got.map { "\($0.kind)="+(text as NSString).substring(with:NSRange($0.range)) }) }
            for item in want.union(got) {
                for key in [lang,item.kind.rawValue,"total"] {
                    if !got.contains(item) { results[key,default:Score()].fn += 1 }
                    else if !want.contains(item) { results[key,default:Score()].fp += 1 }
                    else { results[key,default:Score()].tp += 1 }
                }
            }
        }
        print("split group TP FP FN precision recall")
        for key in results.keys.sorted() { print(held ? "held" : "dev",key,results[key,default:Score()].report) }
    }
    func testDevelopment() throws { try measure(false) }
    func testHeldOut() throws { try measure(true) }
    func testTiming() throws {
        for size in [1024,10240,102400] {
            let sentence = "Please tell my friend Elian Moss to use mist@river.example for the booking on 2027-01-30. "
            let data = String(String(repeating:sentence,count:size/sentence.count+1).prefix(size))
            let clock = ContinuousClock()
            var n = 0
            let cold = clock.measure { n = ShieldDetector().find(data).count }
            let warm = clock.measure { n = ShieldDetector().find(data).count }
            print("detection",size,"bytes",n,"hits",cold,"cached",warm)
            XCTAssertGreaterThan(n,0)
        }
        var s = ShieldSession()
        let fake = s.preview("reply to mail@river.example").text
        let sample = String(String(repeating:fake+" and send a summary. ",count:30000).prefix(1_000_000))
        XCTAssertEqual(sample.utf8.count,1_000_000)
        var stream = ShieldRestorer(s), bytes = 0
        let time = try ContinuousClock().measure {
            var rest = sample[...]
            while !rest.isEmpty {
                let chunk = rest.prefix(128)
                bytes += try stream.feed(String(chunk)).utf8.count
                rest = rest[chunk.endIndex...]
            }
            bytes += stream.finish().utf8.count
        }
        print("stream seconds per decimal MB",time,"output bytes",bytes)
    }
}
