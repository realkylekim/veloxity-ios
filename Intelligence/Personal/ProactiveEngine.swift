import CoreLocation
import EventKit
import Foundation
import UserNotifications

/// Something worth saying before being asked.
struct Nudge:Equatable,Sendable {
    enum Kind:String,Codable,CaseIterable,Sendable { case meeting, late, clash, task, trip, weather, goal, birthday, found, habit, plan, morning, evening, weekly }
    var kind:Kind
    /// The same thing always has the same key, so it is said once.
    var key:String
    var text:String
    /// From 0 to 1: what is lost when it is not said.
    var weight:Double
    /// When it is of use.
    var at:Date
    /// After this it is of no use.
    var until:Date
}

/// Decides whether to speak. Pure, so the rules can be tested.
struct NudgeRules:Sendable {
    struct Moment:Sendable {
        var now:Date
        var busy = false
        /// Sent already today.
        var today = 0
        var last:Date?
        var said:[String:Date] = [:]
        /// How the person met each kind: opened minus ignored.
        var liking:[String:Int] = [:]
        var quiet = false
    }
    var ahead:PersonalSettings.Ahead

    /// What it costs to interrupt, from 0 to 1.
    func cost(_ moment:Moment) -> Double {
        var cost = 0.25 + Double(moment.today) * 0.12
        if moment.busy { cost += 0.3 }
        if let last = moment.last { cost += max(0,0.25 - moment.now.timeIntervalSince(last) / 3600 * 0.06) }
        return cost - Double(ahead.reach - 1) * 0.12
    }
    func value(_ nudge:Nudge,_ moment:Moment) -> Double {
        // Ignored kinds fade, opened kinds grow, both within limits.
        nudge.weight * min(1.25,max(0.5,1 + Double(moment.liking[nudge.kind.rawValue] ?? 0) * 0.06))
    }
    func allows(_ kind:Nudge.Kind) -> Bool {
        switch kind {
        case .morning: ahead.morning
        case .evening: ahead.evening
        case .weekly: ahead.weekly
        case .task,.meeting,.birthday: ahead.reminders
        case .plan,.clash,.late: ahead.planning
        case .trip,.weather,.goal,.found,.habit: ahead.suggestions
        }
    }
    /// The one thing to say now, or nothing.
    func choose(_ list:[Nudge],_ moment:Moment) -> Nudge? {
        guard ahead.on, !moment.quiet else { return nil }
        let cost = cost(moment)
        return list.filter { nudge in
            allows(nudge.kind) && nudge.at <= moment.now && nudge.until > moment.now && moment.said[nudge.key] == nil && (moment.today < ahead.daily || nudge.weight >= 0.95)
        }.map { ($0,value($0,moment)) }.filter { $0.1 > cost }.max { $0.1 < $1.1 }?.0
    }
}

/// Looks ahead with what is allowed, and says little. Digests are written from facts, never from a guess about them.
@MainActor final class ProactiveEngine {
    static let shared = ProactiveEngine()
    nonisolated static let prefix = "dot.ahead."
    private struct Past:Codable { var said:[String:Date] = [:]; var liking:[String:Int] = [:]; var sent:[Date] = []; var open:[String:String] = [:]; var told:[String:String]? = [:] }
    private static let key = "personal.ahead"
    private var past = UserDefaults.standard.data(forKey:key).flatMap { try? JSONDecoder().decode(Past.self,from:$0) } ?? Past()
    private var looking = false
    private var looked = Date.distantPast
    /// What was just opened, so "yes, do that" is understood.
    private var recent:(words:String,at:Date)?
    var context:String? { recent.flatMap { -$0.at.timeIntervalSinceNow < 1800 ? "You sent the person this notice, and they opened it: " + $0.words : nil } }
    /// Makes the notification look like the Dot. Set by the app.
    var dress:(@MainActor (String) -> UNNotificationContent)?

    private func keep() { UserDefaults.standard.set(try? JSONEncoder().encode(past),forKey:Self.key) }
    func forget() { past = Past(); UserDefaults.standard.removeObject(forKey:Self.key) }
    static func clearNotices() {
        let center = UNUserNotificationCenter.current()
        Task {
            let waiting = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
            center.removePendingNotificationRequests(withIdentifiers:waiting)
        }
    }
    static func notice(_ text:String,at date:Date?,id:String) async throws {
        let content = shared.dress?(text) ?? { let plain = UNMutableNotificationContent(); plain.body = text; plain.sound = .default; return plain }()
        let trigger = date.map { UNCalendarNotificationTrigger(dateMatching:Calendar.current.dateComponents([.year,.month,.day,.hour,.minute,.second],from:$0),repeats:false) }
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:prefix + id,content:content,trigger:trigger))
    }
    /// Called when a notification is opened. That kind may then come a little sooner.
    func opened(_ id:String,words:String) {
        recent = (words,Date())
        guard let kind = past.open.removeValue(forKey:String(id.dropFirst(Self.prefix.count))) else { return }
        past.liking[kind] = min(6,(past.liking[kind] ?? 0) + 2)
        keep()
    }

    /// Runs when the app opens, when the calendar changes and when iOS gives a moment in the background.
    func look(background:Bool = false) async {
        let settings = PersonalSettings.load()
        guard settings.on, settings.ahead.on, !looking, background || -looked.timeIntervalSinceNow > 120 else { return }
        looking = true
        defer { looking = false; looked = Date() }
        let now = Date(), rules = NudgeRules(ahead:settings.ahead)
        past.said = past.said.filter { now.timeIntervalSince($0.value) < 21 * 86400 }
        // What was never opened in a day counts as ignored.
        for (id,kind) in past.open { if let at = past.said[id], now.timeIntervalSince(at) > 86400 { past.open[id] = nil; past.liking[kind] = max(-6,(past.liking[kind] ?? 0) - 1) } }
        past.sent = past.sent.filter { now.timeIntervalSince($0) < 86400 }
        await note(now)
        let open = Set(settings.open()), found = await gather(open,settings.ahead,now)
        let clock = Calendar.current.dateComponents([.hour,.minute],from:now), minute = clock.hour! * 60 + clock.minute!
        let events = open.contains(.calendar) ? (try? CalendarSource.shared.events(from:now,to:now.addingTimeInterval(60))) ?? [] : []
        let moment = NudgeRules.Moment(now:now,busy:!CalendarSource.busy(events).isEmpty,today:past.sent.filter { Calendar.current.isDate($0,inSameDayAs:now) }.count,last:past.sent.max(),said:past.said,liking:past.liking,quiet:settings.ahead.isQuiet(minute))
        if let nudge = rules.choose(found,moment) { await send(nudge,at:nil) }
        await prepare(found,rules,now)
        keep()
    }
    private func send(_ nudge:Nudge,at date:Date?) async {
        do { try await Self.notice(nudge.text,at:date,id:nudge.key) } catch { return }
        past.said[nudge.key] = date ?? Date()
        past.open[nudge.key] = nudge.kind.rawValue
        past.sent.append(date ?? Date())
        past.told = (past.told ?? [:]).merging([nudge.key:nudge.kind.rawValue + "|" + nudge.text]) { _,new in new }
        if date == nil { await note(Date()) }
    }
    /// Writes down only what has really been shown.
    private func note(_ now:Date) async {
        for (key,line) in past.told ?? [:] where (past.said[key] ?? .distantFuture) <= now {
            past.told?[key] = nil
            let parts = line.split(separator:"|",maxSplits:1).map(String.init)
            await PersonalAudit.shared.add(.init(source:.notifications,tool:"ahead",count:1,service:nil,changed:false,agent:PersonalSettings.main))
            if parts.count == 2 { await PersonalIntelligence.shared.journal?(parts[0],[parts[1]],key) }
        }
    }
    /// iOS decides when the app may run, so what has a known time is handed to iOS now.
    private func prepare(_ list:[Nudge],_ rules:NudgeRules,_ now:Date) async {
        let center = UNUserNotificationCenter.current()
        let waiting = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(Self.prefix) && !$0.hasPrefix(Self.prefix + "ask-") }
        // Rebuilt each time, so a cancelled meeting does not leave its notice behind.
        center.removePendingNotificationRequests(withIdentifiers:waiting)
        for id in waiting { let key = String(id.dropFirst(Self.prefix.count)); if (past.said[key] ?? .distantPast) > now { past.said[key] = nil; past.open[key] = nil; past.told?[key] = nil } }
        past.sent = past.sent.filter { $0 <= now }
        var days:[Date:Int] = Dictionary(grouping:past.sent) { Calendar.current.startOfDay(for:$0) }.mapValues(\.count)
        for nudge in list.filter({ $0.at > now && $0.at < now.addingTimeInterval(36 * 3600) && rules.allows($0.kind) && past.said[$0.key] == nil }).sorted(by:{ $0.weight > $1.weight }) {
            let day = Calendar.current.startOfDay(for:nudge.at), clock = Calendar.current.dateComponents([.hour,.minute],from:nudge.at)
            guard days[day,default:0] < rules.ahead.daily || nudge.weight >= 0.95, !rules.ahead.isQuiet(clock.hour! * 60 + clock.minute!) else { continue }
            var moment = NudgeRules.Moment(now:nudge.at,today:days[day,default:0],liking:past.liking)
            moment.last = past.sent.filter { $0 < nudge.at }.max()
            guard rules.value(nudge,moment) > rules.cost(moment) else { continue }
            await send(nudge,at:nudge.at)
            days[day,default:0] += 1
        }
    }

    // MARK: What is coming

    private func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.personal) : L10n.filled(key,table:.personal,values) }
    private func gather(_ open:Set<PersonalSource>,_ ahead:PersonalSettings.Ahead,_ now:Date) async -> [Nudge] {
        let calendar = Calendar.current, today = calendar.startOfDay(for:now)
        var list:[Nudge] = []
        var events:[EKEvent] = [], busy:[Planner.Busy] = [], tasks:[ReminderSource.Item] = [], hours:[WeatherSource.Hour] = []
        if open.contains(.calendar), let found = try? CalendarSource.shared.events(from:now,to:now.addingTimeInterval(8 * 86400)) {
            events = found
            let near = found.filter { $0.startDate < now.addingTimeInterval(36 * 3600) }, travel = await PersonalTools.travel(near,open)
            busy = CalendarSource.busy(near,travel:travel)
            for event in near where !event.isAllDay && event.startDate > now {
                let id = event.eventIdentifier ?? "", minutes = travel[id]
                let own = event.hasAlarms
                if let minutes, minutes > 5 {
                    let leave = event.startDate.addingTimeInterval(Double(-minutes - 10) * 60)
                    list.append(.init(kind:.late,key:"leave-\(id)-\(Int(event.startDate.timeIntervalSince1970))",text:say("Leave by %1$@ for %2$@. It takes about %3$lld minutes.",L10n.time(leave.addingTimeInterval(300)),event.title ?? "",minutes),weight:0.96,at:max(leave.addingTimeInterval(-900),now),until:event.startDate))
                } else if event.hasAttendees, !own {
                    // An event that already has an alert needs no second one.
                    list.append(.init(kind:.meeting,key:"meet-\(id)-\(Int(event.startDate.timeIntervalSince1970))",text:say("%1$@ starts at %2$@.",event.title ?? "",L10n.time(event.startDate)),weight:0.7,at:event.startDate.addingTimeInterval(-900),until:event.startDate))
                }
            }
            for clash in Planner.clashes(busy).prefix(3) {
                let text = clash.travel ? say("%1$@ ends too late to reach %2$@ on time.",clash.first.title,clash.second.title) : say("%1$@ and %2$@ overlap.",clash.first.title,clash.second.title)
                list.append(.init(kind:.clash,key:"clash-\(clash.first.id)-\(clash.second.id)-\(Int(clash.second.start.timeIntervalSince1970))",text:text,weight:0.8,at:max(now,clash.first.start.addingTimeInterval(-20 * 3600)),until:clash.first.start))
            }
            // A plan whose blocks no longer fit.
            for plan in await PersonalPlans.shared.all() where plan.ends > now {
                let hit = plan.slots.first { slot in slot.end > now && slot.event != nil && busy.contains { $0.id != slot.event && $0.start < slot.end && $0.end > slot.start } }
                if let hit { list.append(.init(kind:.plan,key:"plan-\(plan.id)-\(Int(hit.start.timeIntervalSince1970))",text:say("Something new is in the way of %@. Ask me to move it.",hit.title),weight:0.75,at:now,until:hit.start)) }
            }
        }
        if open.contains(.reminders), let found = try? await ReminderSource().items() {
            tasks = found
            for task in found where !task.dayOnly || task.priority == 1 {
                // Reminders alerts at the time itself. This is only for what needs a start.
                guard let due = task.due, due > now, due < now.addingTimeInterval(48 * 3600), task.priority > 0, task.priority < 5 else { continue }
                list.append(.init(kind:.task,key:"task-\(task.id)-\(Int(due.timeIntervalSince1970))",text:say("%1$@ is due %2$@.",task.title,PersonalTools.when(due,day:task.dayOnly)),weight:0.72,at:max(now,due.addingTimeInterval(-24 * 3600)),until:due))
            }
        }
        if open.contains(.contacts), let people = try? await ContactSource().people() {
            let last = calendar.date(byAdding:.day,value:3,to:today)!
            for person in people { for date in person.dates { if let next = person.next(date.date), next <= last {
                list.append(.init(kind:.birthday,key:"date-\(person.id)-\(Int(next.timeIntervalSince1970))",text:calendar.isDate(next,inSameDayAs:now) ? say("Today: %1$@, %2$@.",person.name,name(date.name)) : say("%1$@: %2$@ on %3$@.",person.name,name(date.name),PersonalTools.when(next,day:true)),
                                  weight:0.66,at:max(now,next.addingTimeInterval(9 * 3600 - 2 * 86400)),until:next.addingTimeInterval(20 * 3600)))
            } } }
        }
        let graph = PersonalGraph.shared
        if open.contains(.photos) {
            for fact in await graph.all([.task,.event],sources:[.photos]).filter({ $0.standing == .guess && ($0.starts ?? .distantPast) > now && $0.made > now.addingTimeInterval(-3 * 86400) }).prefix(3) {
                list.append(.init(kind:.found,key:"found-" + fact.id,text:say("A picture you saved mentions %1$@, %2$@. Want it in your calendar?",fact.title,PersonalTools.when(fact.starts!)),weight:0.6,at:now,until:fact.starts!))
            }
            for fact in await graph.all([.event],sources:[.photos]).filter({ $0.tags.contains { ["flight","hotel"].contains($0) } && ($0.starts ?? .distantPast) > now && $0.starts! < now.addingTimeInterval(36 * 3600) }).prefix(2) {
                list.append(.init(kind:.trip,key:"trip-" + fact.id,text:say("Your trip starts %@. Want a packing list or the way there?",PersonalTools.when(fact.starts!)),weight:0.78,at:max(now,fact.starts!.addingTimeInterval(-24 * 3600)),until:fact.starts!))
            }
        }
        if open.contains(.memory) {
            for goal in await PersonalGoals.shared.all() where !goal.closed {
                if goal.habit {
                    let week = goal.log.filter { $0.at > now.addingTimeInterval(-7 * 86400) }.count
                    if week < goal.weekly, goal.streak(now) > 1, !goal.log.contains(where:{ calendar.isDate($0.at,inSameDayAs:now) }) {
                        list.append(.init(kind:.habit,key:"habit-\(goal.id)-\(Int(today.timeIntervalSince1970))",text:say("%1$@: %2$lld days in a row. Today is still open.",goal.title,goal.streak(now)),weight:0.5,at:today.addingTimeInterval(19 * 3600),until:today.addingTimeInterval(22 * 3600)))
                    }
                } else if now.timeIntervalSince(goal.touched) > 10 * 86400 {
                    list.append(.init(kind:.goal,key:"goal-\(goal.id)-\(calendar.component(.weekOfYear,from:now))",text:say("%@ has been still for a while. Shall we plan one small step?",goal.title),weight:0.52,at:now,until:now.addingTimeInterval(3 * 86400)))
                }
            }
        }
        if open.contains(.weather), open.contains(.location), let place = try? await PlaceSource.Locator.shared.here(), let found = try? await WeatherSource.hours(place,from:now,to:now.addingTimeInterval(20 * 3600)) {
            hours = found
            for event in events where !event.isAllDay && !(event.location ?? "").isEmpty && event.startDate < now.addingTimeInterval(20 * 3600) && event.startDate > now {
                guard let hour = found.min(by:{ abs($0.at.timeIntervalSince(event.startDate)) < abs($1.at.timeIntervalSince(event.startDate)) }), hour.rain >= 0.6 else { continue }
                list.append(.init(kind:.weather,key:"rain-\(event.eventIdentifier ?? "")-\(Int(event.startDate.timeIntervalSince1970))",text:say("Rain is likely around %1$@. Take an umbrella to %2$@.",L10n.time(event.startDate),event.title ?? ""),weight:0.62,at:max(now,event.startDate.addingTimeInterval(-3 * 3600)),until:event.startDate))
                break
            }
        }
        list += digests(ahead,now,events,tasks,hours)
        return list
    }
    private func name(_ label:String) -> String { label == "birthday" ? say("birthday") : label }

    /// Morning, evening and weekly notes. Only what is known, in one short text.
    private func digests(_ ahead:PersonalSettings.Ahead,_ now:Date,_ events:[EKEvent],_ tasks:[ReminderSource.Item],_ hours:[WeatherSource.Hour]) -> [Nudge] {
        let calendar = Calendar.current, today = calendar.startOfDay(for:now)
        var list:[Nudge] = []
        for offset in 0...1 {
            guard let day = calendar.date(byAdding:.day,value:offset,to:today), let next = calendar.date(byAdding:.day,value:1,to:day) else { continue }
            let own = events.filter { $0.startDate >= day && $0.startDate < next }, due = tasks.filter { ($0.due ?? .distantFuture) < next }
            var words:[String] = []
            if let first = own.first(where:{ !$0.isAllDay }) { words.append(own.count == 1 ? say("One event: %1$@ at %2$@.",first.title ?? "",L10n.time(first.startDate)) : say("%1$lld events, first %2$@ at %3$@.",own.count,first.title ?? "",L10n.time(first.startDate))) }
            if !due.isEmpty { words.append(due.count == 1 ? say("Due: %@.",due[0].title) : say("%1$lld tasks due, starting with %2$@.",due.count,due[0].title)) }
            if offset == 0, let warm = hours.max(by:{ $0.celsius < $1.celsius }), let rain = hours.map(\.rain).max() {
                let heat = Measurement(value:warm.celsius,unit:UnitTemperature.celsius).formatted(.measurement(width:.abbreviated,usage:.weather,numberFormatStyle:.number.precision(.fractionLength(0))))
                words.append(rain >= 0.5 ? say("Up to %@, with rain.",heat) : say("Up to %@.",heat))
            }
            // An empty day needs no notice.
            if !words.isEmpty { list.append(.init(kind:.morning,key:"morning-\(Int(day.timeIntervalSince1970))",text:words.joined(separator:" "),weight:0.9,at:day.addingTimeInterval(Double(ahead.morningAt) * 60),until:day.addingTimeInterval(Double(ahead.morningAt) * 60 + 3 * 3600))) }
            let after = events.filter { $0.startDate >= next && $0.startDate < next.addingTimeInterval(86400) && !$0.isAllDay }, left = tasks.filter { ($0.due ?? .distantFuture) < next }
            var night:[String] = []
            if !left.isEmpty { night.append(left.count == 1 ? say("Still open: %@.",left[0].title) : say("%lld tasks are still open.",left.count)) }
            if let first = after.first { night.append(say("Tomorrow starts with %1$@ at %2$@.",first.title ?? "",L10n.time(first.startDate))) }
            if !night.isEmpty { list.append(.init(kind:.evening,key:"evening-\(Int(day.timeIntervalSince1970))",text:night.joined(separator:" "),weight:0.85,at:day.addingTimeInterval(Double(ahead.eveningAt) * 60),until:day.addingTimeInterval(Double(ahead.eveningAt) * 60 + 2 * 3600))) }
            if calendar.component(.weekday,from:day) == 1 {
                let week = events.filter { $0.startDate >= next && $0.startDate < next.addingTimeInterval(7 * 86400) }
                if !week.isEmpty || !tasks.isEmpty { list.append(.init(kind:.weekly,key:"week-\(Int(day.timeIntervalSince1970))",text:say("Next week: %1$lld events, and %2$lld open tasks. Ask me to plan it with you.",week.count,tasks.count),weight:0.85,at:day.addingTimeInterval(18 * 3600),until:day.addingTimeInterval(21 * 3600))) }
            }
        }
        return list
    }
}
