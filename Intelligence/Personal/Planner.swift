import Foundation

/// Finds room for work in a real calendar. It never overlaps what is fixed, leaves time to travel, eat and rest, and
/// says what does not fit instead of squeezing it in.
enum Planner {
    struct Work:Codable,Equatable,Identifiable,Sendable {
        var id:String
        var title:String
        var minutes:Int
        var due:Date?
        var earliest:Date?
        var after:[String] = []
        /// 1 matters most.
        var priority = 2
        var deep = false
        /// Minutes needed before it can start, such as packing or travelling.
        var prepare = 0
    }
    struct Busy:Codable,Equatable,Sendable {
        var id = ""
        var title = ""
        var start:Date
        var end:Date
        /// Minutes to get there and away.
        var before = 0
        var after = 0
        var held:Range<Date> { start.addingTimeInterval(Double(-before) * 60)..<max(end.addingTimeInterval(Double(after) * 60),start.addingTimeInterval(60)) }
    }
    struct Habits:Codable,Equatable,Sendable {
        /// Minutes after midnight.
        var wake = 9 * 60, rest = 18 * 60
        var meals = [12 * 60 ..< 13 * 60]
        var gap = 10
        /// The longest stretch without a break, and the most planned work in a day.
        var stretch = 90, daily = 300
        /// When thinking comes easiest.
        var best = 9 * 60 ..< 12 * 60
        /// Weekday numbers as Calendar counts them.
        var off:Set<Int> = [1,7]
        /// A short night or a hard week means less.
        mutating func ease(sleep hours:Double?) {
            guard let hours, hours < 6 else { return }
            daily = Int(Double(daily) * (hours < 5 ? 0.6 : 0.75))
            stretch = min(stretch,60)
        }
    }
    struct Slot:Codable,Equatable,Identifiable,Sendable {
        var id = UUID()
        var work:String
        var title:String
        var start:Date
        var end:Date
        var part:Int
        var parts:Int
        /// The calendar event made for it.
        var event:String?
    }
    struct Missed:Codable,Equatable,Sendable { var work:String; var title:String; var minutes:Int; var reason:Reason }
    enum Reason:String,Codable,Sendable {
        case noRoom = "no free time before it is due", late = "due date already passed", waits = "waits for something that does not fit", circle = "the order goes round in a circle"
    }
    struct Result:Codable,Equatable,Sendable { var slots:[Slot] = []; var missed:[Missed] = [] }

    /// The latest moment each piece can end so that everything after it still makes its own date.
    static func limits(_ list:[Work]) -> [String:Date] {
        var limit = Dictionary(list.compactMap { work in work.due.map { (work.id,$0) } },uniquingKeysWith:min)
        for _ in list {
            for work in list {
                guard let end = limit[work.id] else { continue }
                let start = end.addingTimeInterval(Double(-(work.minutes + work.prepare)) * 60)
                for earlier in work.after { limit[earlier] = min(limit[earlier] ?? start,start) }
            }
        }
        return limit
    }

    static func plan(_ list:[Work],around busy:[Busy],from now:Date,to end:Date,habits:Habits = Habits(),zone:TimeZone = .current) -> Result {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = zone
        let limit = limits(list)
        var held = busy.map(\.held), used:[Date:Int] = [:], finished:[String:Date] = [:], failed = Set<String>()
        var result = Result(), waiting = list
        while !waiting.isEmpty {
            // Ready pieces, the most pressing first.
            let ready = waiting.filter { work in !work.after.contains { id in waiting.contains { $0.id == id } } }
                .min { ((limit[$0.id] ?? .distantFuture),$0.priority,$0.title) < ((limit[$1.id] ?? .distantFuture),$1.priority,$1.title) }
            guard let work = ready else {
                result.missed += waiting.map { .init(work:$0.id,title:$0.title,minutes:$0.minutes,reason:.circle) }
                break
            }
            waiting.removeAll { $0.id == work.id }
            guard !work.after.contains(where:failed.contains) else {
                failed.insert(work.id)
                result.missed.append(.init(work:work.id,title:work.title,minutes:work.minutes,reason:.waits))
                continue
            }
            let last = min(end,limit[work.id] ?? end)
            guard last > now else {
                failed.insert(work.id)
                result.missed.append(.init(work:work.id,title:work.title,minutes:work.minutes,reason:.late))
                continue
            }
            var cursor = max(now,work.earliest ?? now,work.after.compactMap { finished[$0] }.max() ?? now)
            var pieces:[Range<Date>] = [], tryHeld = held, tryUsed = used
            let sizes = split(max(5,work.minutes),habits.stretch)
            for (index,size) in sizes.enumerated() {
                guard let spot = find(size,lead:index == 0 ? work.prepare : 0,from:cursor,to:last,deep:work.deep,held:tryHeld,used:tryUsed,habits:habits,calendar:calendar) else { break }
                pieces.append(spot)
                tryHeld.append(spot.lowerBound.addingTimeInterval(Double(-(index == 0 ? work.prepare : 0)) * 60)..<spot.upperBound.addingTimeInterval(Double(habits.gap) * 60))
                tryUsed[calendar.startOfDay(for:spot.lowerBound),default:0] += size
                cursor = spot.upperBound
            }
            // Half of a task is not a plan.
            guard pieces.count == sizes.count else {
                failed.insert(work.id)
                result.missed.append(.init(work:work.id,title:work.title,minutes:work.minutes,reason:.noRoom))
                continue
            }
            held = tryHeld; used = tryUsed
            finished[work.id] = pieces.last!.upperBound
            result.slots += pieces.enumerated().map { Slot(work:work.id,title:work.title,start:$1.lowerBound,end:$1.upperBound,part:$0 + 1,parts:pieces.count) }
        }
        result.slots.sort { $0.start < $1.start }
        return result
    }
    static func split(_ minutes:Int,_ stretch:Int) -> [Int] {
        guard minutes > stretch else { return [minutes] }
        let parts = Int((Double(minutes) / Double(stretch)).rounded(.up)), size = (minutes + parts - 1) / parts
        return (0..<parts).map { $0 == parts - 1 ? minutes - size * (parts - 1) : size }
    }
    /// The best start on the first day that has room.
    private static func find(_ minutes:Int,lead:Int,from:Date,to:Date,deep:Bool,held:[Range<Date>],used:[Date:Int],habits:Habits,calendar:Calendar) -> Range<Date>? {
        var day = calendar.startOfDay(for:from)
        while day < to {
            defer { day = calendar.date(byAdding:.day,value:1,to:day)! }
            guard !habits.off.contains(calendar.component(.weekday,from:day)), used[day,default:0] + minutes <= max(habits.daily,minutes) else { continue }
            var best:(start:Date,cost:Int)?
            for minute in stride(from:habits.wake,through:habits.rest - minutes,by:15) {
                // Clock time, so a change to summer time does not move the day.
                guard let start = calendar.date(bySettingHour:minute / 60,minute:minute % 60,second:0,of:day) else { continue }
                let end = start.addingTimeInterval(Double(minutes) * 60), open = start.addingTimeInterval(Double(-lead) * 60)
                guard open >= from, end <= to, !habits.meals.contains(where:{ minute < $0.upperBound && minute + minutes > $0.lowerBound }),
                      !held.contains(where:{ $0.lowerBound < end && $0.upperBound > open }) else { continue }
                let good = habits.best.contains(minute)
                let cost = (minute - habits.wake) + (deep == good ? 0 : 240)
                if best == nil || cost < best!.cost { best = (start,cost) }
            }
            if let best { return best.start..<best.start.addingTimeInterval(Double(minutes) * 60) }
        }
        return nil
    }

    /// Free stretches, for when the person only asks when they have time.
    static func free(_ busy:[Busy],from:Date,to:Date,least:Int,habits:Habits = Habits(),zone:TimeZone = .current) -> [Range<Date>] {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = zone
        var day = calendar.startOfDay(for:from), found:[Range<Date>] = []
        let held = busy.map(\.held).sorted { $0.lowerBound < $1.lowerBound }
        while day < to {
            if let opens = calendar.date(bySettingHour:habits.wake / 60,minute:habits.wake % 60,second:0,of:day),
               let shuts = calendar.date(bySettingHour:min(23,habits.rest / 60),minute:habits.rest % 60,second:0,of:day) {
                var cursor = max(opens,from)
                for span in held where span.upperBound > cursor && span.lowerBound < shuts {
                    if span.lowerBound.timeIntervalSince(cursor) >= Double(least) * 60 { found.append(cursor..<min(span.lowerBound,shuts)) }
                    cursor = max(cursor,span.upperBound)
                }
                if min(shuts,to).timeIntervalSince(cursor) >= Double(least) * 60 { found.append(cursor..<min(shuts,to)) }
            }
            day = calendar.date(byAdding:.day,value:1,to:day)!
        }
        return found
    }

    struct Clash:Equatable,Sendable { var first:Busy; var second:Busy; /// Minutes short.
        var short:Int; var travel:Bool }
    /// Events that overlap, or that leave too little time to get from one to the next.
    static func clashes(_ list:[Busy]) -> [Clash] {
        let sorted = list.sorted { $0.start < $1.start }
        var found:[Clash] = []
        for (index,one) in sorted.enumerated() {
            for two in sorted[(index + 1)...] {
                guard two.start < one.end.addingTimeInterval(6 * 3600) else { break }
                if two.start < one.end { found.append(Clash(first:one,second:two,short:Int(min(one.end,two.end).timeIntervalSince(two.start) / 60),travel:false)); continue }
                let gap = Int(two.start.timeIntervalSince(one.end) / 60)
                if two.before > gap { found.append(Clash(first:one,second:two,short:two.before - gap,travel:true)) }
                break
            }
        }
        return found
    }

    /// Keeps what still works and finds new times only for what no longer does.
    static func refit(_ slots:[Slot],work:[Work],around busy:[Busy],from now:Date,to end:Date,habits:Habits = Habits(),zone:TimeZone = .current) -> Result {
        let mine = Set(slots.compactMap(\.event)), others = busy.filter { !mine.contains($0.id) }
        let past = slots.filter { $0.end <= now }, open = slots.filter { $0.end > now }
        let broken = Set(open.filter { slot in others.contains { $0.held.lowerBound < slot.end && $0.held.upperBound > slot.start } }.map(\.work))
        // Work that depended on a moved piece moves as well, when it would now start too early.
        let kept = open.filter { !broken.contains($0.work) }
        let again = work.filter { broken.contains($0.id) }.map { piece in
            var piece = piece
            let done = past.filter { $0.work == piece.id }.reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start) / 60) }
            piece.minutes = max(5,piece.minutes - done)
            let before = (past + kept).filter { piece.after.contains($0.work) }.map(\.end).max()
            piece.earliest = [piece.earliest,before].compactMap { $0 }.max()
            piece.after = piece.after.filter(broken.contains)
            return piece
        }
        let fixed = others + kept.map { Busy(id:$0.event ?? "",title:$0.title,start:$0.start,end:$0.end) }
        var result = plan(again,around:fixed,from:now,to:end,habits:habits,zone:zone)
        result.slots = (past + kept + result.slots).sorted { $0.start < $1.start }
        return result
    }
}

/// A plan the assistant made, kept so it can follow changes in the calendar.
struct PersonalPlan:Codable,Identifiable,Equatable,Sendable {
    var id = UUID()
    var title:String
    var made = Date()
    var ends:Date
    var work:[Planner.Work]
    var slots:[Planner.Slot]
    var goal:String?
}
actor PersonalPlans {
    static let shared = PersonalPlans(box:.shared)
    private let box:PersonalBox
    private var list:[PersonalPlan]?
    init(box:PersonalBox) { self.box = box }
    func all() -> [PersonalPlan] {
        if let list { return list }
        let kept = (try? box.read([PersonalPlan].self,"plans")) ?? []
        list = kept
        return kept
    }
    func keep(_ plan:PersonalPlan) {
        list = Array(([plan] + all().filter { $0.id != plan.id }).prefix(40))
        try? box.write(list!,"plans")
    }
    func drop(_ id:UUID) { list = all().filter { $0.id != id }; try? box.write(list!,"plans") }
    func erase() { list = []; box.remove("plans") }
}
