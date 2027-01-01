import Foundation

struct ShieldFinding:Hashable,Sendable {
    var kind:ShieldKind, range:Range<Int>
    /// The words themselves, and how sure the finder is.
    var text = "", sureness = 1.0
    init(range:Range<Int>,kind:ShieldKind,text:String,sureness:Double) { self.kind = kind; self.range = range; self.text = text; self.sureness = sureness }
    init(kind:ShieldKind,range:Range<Int>) { self.kind = kind; self.range = range }
    init(kind:ShieldKind,range:NSRange) {
        let (end,overflow) = range.location.addingReportingOverflow(range.length)
        self.init(kind:kind,range:overflow || range.location < 0 || range.length <= 0 ? 0..<0 : range.location..<end)
    }
}
protocol ShieldNaming:Sendable { func names(in text:String) -> [ShieldFinding] }
protocol ShieldMedia:Sendable {
    func clean(_ media:AIMedia,_ job:ShieldMediaJob) async -> ShieldMediaResult
}
struct ShieldMediaJob:Sendable {
    var mode:ShieldMode, find:@Sendable (String)->[ShieldFinding], faces:Bool
}
enum ShieldMediaResult:Sendable {
    case clean(AIMedia, changed:Bool, counts:[ShieldKind:Int])
    case text(String, counts:[ShieldKind:Int])
    case unsafe(ShieldReason)
}
