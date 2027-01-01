import Foundation

/// Something the person is working towards, or wants to do regularly. Only made when they say so.
struct PersonalGoal:Codable,Identifiable,Equatable,Sendable {
    struct Step:Codable,Equatable,Sendable { var title:String; var done = false }
    struct Entry:Codable,Equatable,Sendable { var at = Date(); var amount = 1.0; var note = "" }
    var id = UUID()
    var title:String
    var habit = false
    var area = ""
    var target:Double?
    var unit = ""
    var due:Date?
    /// For a habit: how many times a week.
    var weekly = 7
    var steps:[Step] = []
    var log:[Entry] = []
    var made = Date()
    var closed = false

    var touched:Date { log.map(\.at).max() ?? made }
    /// Days in a row, counting today only once it is done.
    func streak(_ now:Date = Date(),_ calendar:Calendar = .current) -> Int {
        let days = Set(log.map { calendar.startOfDay(for:$0.at) })
        var day = calendar.startOfDay(for:now), count = 0
        if !days.contains(day) { day = calendar.date(byAdding:.day,value:-1,to:day)! }
        while days.contains(day) { count += 1; day = calendar.date(byAdding:.day,value:-1,to:day)! }
        return count
    }
    var line:String {
        var parts = ["id=" + id.uuidString,habit ? "habit" : "goal",title]
        if habit { parts += ["\(weekly) times a week","done \(log.filter { $0.at > Date().addingTimeInterval(-7 * 86400) }.count) times in the last 7 days","streak \(streak()) days"] }
        else {
            let sum = log.reduce(0) { $0 + $1.amount }
            if let target { parts.append("\(sum.formatted()) of \(target.formatted()) \(unit)") } else if !log.isEmpty { parts.append("\(log.count) updates") }
            if !steps.isEmpty { parts.append("steps: " + steps.map { ($0.done ? "[x] " : "[ ] ") + $0.title }.joined(separator:"; ")) }
        }
        if let due { parts.append("due " + AgentClock.text(due,day:true)) }
        parts.append(closed ? "finished" : "last touched " + AgentClock.text(touched,day:true))
        return parts.joined(separator:" | ")
    }
    var fact:PersonalFact {
        var fact = PersonalFact(id:"own-goal-" + id.uuidString,kind:habit ? .habit : .goal,title:title,detail:steps.map(\.title).joined(separator:", "),source:.memory)
        fact.made = made; fact.changed = touched; fact.starts = due; fact.done = closed; fact.tags = area.isEmpty ? [] : [area]
        return fact
    }
}
actor PersonalGoals {
    static let shared = PersonalGoals(box:.shared,graph:.shared)
    private let box:PersonalBox, graph:PersonalGraph
    private var list:[PersonalGoal]?
    init(box:PersonalBox,graph:PersonalGraph) { self.box = box; self.graph = graph }
    func all() -> [PersonalGoal] {
        if let list { return list }
        let kept = (try? box.read([PersonalGoal].self,"goals")) ?? []
        list = kept
        return kept
    }
    func find(_ text:String) -> PersonalGoal? {
        all().first { $0.id.uuidString == text } ?? all().first { $0.title.localizedCaseInsensitiveCompare(text) == .orderedSame } ?? all().first { !$0.closed && $0.title.localizedStandardContains(text) }
    }
    func keep(_ goal:PersonalGoal) async throws {
        var next = all()
        if let index = next.firstIndex(where:{ $0.id == goal.id }) { next[index] = goal } else { next.insert(goal,at:0) }
        try box.write(next,"goals")
        list = next
        await graph.put([goal.fact])
        await graph.save()
    }
    func drop(_ id:UUID) async throws {
        let next = all().filter { $0.id != id }
        try box.write(next,"goals")
        list = next
        await graph.remove(["own-goal-" + id.uuidString])
        await graph.save()
    }
    func erase() { list = []; box.remove("goals") }
}
