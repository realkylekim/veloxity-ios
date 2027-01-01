import CoreLocation
import EventKit
import Foundation

/// The calendar and reminders. iOS gives reading and writing together, so the app's own limits are checked before any
/// call that changes something.
final class CalendarSource:PersonalProvider,@unchecked Sendable {
    static let shared = CalendarSource()
    let source = PersonalSource.calendar
    let store = EKEventStore()

    static func grant(_ status:EKAuthorizationStatus) -> PersonalGrant {
        switch status {
        case .fullAccess: .granted
        case .writeOnly: .limited
        case .notDetermined: .notAsked
        default: .refused
        }
    }
    func grant() async -> PersonalGrant { Self.grant(EKEventStore.authorizationStatus(for:.event)) }
    func ask() async -> PersonalGrant {
        _ = try? await store.requestFullAccessToEvents()
        store.reset()
        return await grant()
    }

    func events(from:Date,to:Date,matching text:String? = nil) throws -> [EKEvent] {
        guard EKEventStore.authorizationStatus(for:.event) == .fullAccess else { throw AgentProblem.closed("the calendar") }
        // EventKit answers for four years at most.
        let end = min(to,from.addingTimeInterval(3 * 366 * 86400))
        return store.events(matching:store.predicateForEvents(withStart:from,end:end,calendars:nil))
            .filter { event in text.map { word in [event.title,event.location,event.notes].compactMap { $0 }.contains { $0.localizedStandardContains(word) } } ?? true }
            .sorted { $0.startDate < $1.startDate }
    }
    func event(_ id:String) -> EKEvent? { store.event(withIdentifier:id) }

    /// Events that hold time. Free and declined ones do not.
    static func busy(_ list:[EKEvent],travel:[String:Int] = [:]) -> [Planner.Busy] {
        list.filter { !$0.isAllDay && $0.availability != .free && $0.status != .canceled && $0.attendees?.first(where:\.isCurrentUser)?.participantStatus != .declined }
            .map { .init(id:$0.eventIdentifier ?? "",title:$0.title ?? "",start:$0.startDate,end:$0.endDate,before:travel[$0.eventIdentifier ?? ""] ?? 0) }
    }
    static func line(_ event:EKEvent) -> String {
        var parts = ["id=" + (event.eventIdentifier ?? "")]
        parts.append(event.isAllDay ? AgentClock.text(event.startDate,day:true) + " all day" : AgentClock.text(event.startDate) + " to " + AgentClock.text(event.endDate))
        parts.append(event.title ?? "")
        if let place = event.location, !place.isEmpty { parts.append("at " + place) }
        if event.hasRecurrenceRules { parts.append("repeats") }
        if let others = event.attendees?.filter({ !$0.isCurrentUser }), !others.isEmpty { parts.append("with " + others.prefix(6).compactMap(\.name).joined(separator:", ")) }
        if let zone = event.timeZone, zone.secondsFromGMT(for:event.startDate) != TimeZone.current.secondsFromGMT(for:event.startDate) { parts.append("zone " + zone.identifier) }
        if let notes = event.notes?.prefix(160), !notes.isEmpty { parts.append("notes: " + notes.replacingOccurrences(of:"\n",with:" ")) }
        return parts.joined(separator:" | ")
    }

    @discardableResult func add(_ title:String,_ start:Date,_ end:Date,allDay:Bool = false,place:String? = nil,notes:String? = nil,rule:EKRecurrenceRule? = nil,alert:Int? = nil) throws -> EKEvent {
        guard let calendar = store.defaultCalendarForNewEvents else { throw AgentProblem("There is no calendar that accepts new events.") }
        let event = EKEvent(eventStore:store)
        event.title = title; event.startDate = start; event.endDate = max(end,start.addingTimeInterval(allDay ? 0 : 300)); event.isAllDay = allDay
        event.location = place; event.notes = notes; event.calendar = calendar
        if let rule { event.addRecurrenceRule(rule) }
        if let alert { event.addAlarm(EKAlarm(relativeOffset:Double(-alert) * 60)) }
        try store.save(event,span:.thisEvent,commit:true)
        // Read back what was really stored.
        guard let id = event.eventIdentifier, let kept = store.event(withIdentifier:id), kept.title == title else { throw AgentProblem("The calendar did not keep the event.") }
        PersonalOwn.add(id)
        return kept
    }
    static func rule(_ text:String?,every:Int = 1,until:Date? = nil) -> EKRecurrenceRule? {
        let kind:EKRecurrenceFrequency
        switch text {
        case "daily","weekdays": kind = text == "daily" ? .daily : .weekly
        case "weekly": kind = .weekly
        case "monthly": kind = .monthly
        case "yearly": kind = .yearly
        default: return nil
        }
        let days = text == "weekdays" ? [EKWeekday.monday,.tuesday,.wednesday,.thursday,.friday].map { EKRecurrenceDayOfWeek($0) } : nil
        return EKRecurrenceRule(recurrenceWith:kind,interval:max(1,every),daysOfTheWeek:days,daysOfTheMonth:nil,monthsOfTheYear:nil,weeksOfTheYear:nil,daysOfTheYear:nil,setPositions:nil,
                                end:until.map { EKRecurrenceEnd(end:$0) })
    }

    func facts() async throws -> [PersonalFact] {
        let now = Date()
        return try events(from:now.addingTimeInterval(-60 * 86400),to:now.addingTimeInterval(120 * 86400)).prefix(1500).compactMap { event in
            guard let id = event.eventIdentifier else { return nil }
            var fact = PersonalFact(id:"event-\(id)-\(Int(event.startDate.timeIntervalSince1970))",kind:.event,title:event.title ?? "",detail:String((event.notes ?? "").prefix(400)),source:.calendar)
            fact.made = event.creationDate ?? now; fact.changed = event.lastModifiedDate ?? now
            fact.starts = event.startDate; fact.ends = event.endDate; fact.ref = id
            fact.people = event.attendees?.filter { !$0.isCurrentUser }.compactMap(\.name) ?? []
            if let spot = event.structuredLocation?.geoLocation?.coordinate { fact.spot = .init(name:event.location ?? "",latitude:spot.latitude,longitude:spot.longitude) }
            else if let place = event.location, !place.isEmpty { fact.tags.append(place) }
            if event.birthdayContactIdentifier != nil { fact.tags.append("birthday") }
            return fact
        }
    }
}

/// Remembers which events and reminders the assistant made, so unattended changes can stay with those.
enum PersonalOwn {
    private static let key = "personal.own"
    static func add(_ id:String) { UserDefaults.standard.set(Array(([id] + all).prefix(500)),forKey:key) }
    static func has(_ id:String?) -> Bool { id.map(all.contains) ?? false }
    private static var all:[String] { UserDefaults.standard.stringArray(forKey:key) ?? [] }
    static func erase() { UserDefaults.standard.removeObject(forKey:key) }
}

struct ReminderSource:PersonalProvider {
    let source = PersonalSource.reminders
    private var store:EKEventStore { CalendarSource.shared.store }
    func grant() async -> PersonalGrant { CalendarSource.grant(EKEventStore.authorizationStatus(for:.reminder)) }
    func ask() async -> PersonalGrant {
        _ = try? await store.requestFullAccessToReminders()
        store.reset()
        return await grant()
    }
    /// EKReminder belongs to one queue, so its values are copied out.
    struct Item:Sendable,Equatable {
        var id:String, title:String, notes:String, list:String, due:Date?, dayOnly:Bool, priority:Int, done:Bool, finished:Date?, repeats:Bool, made:Date?
        init(_ reminder:EKReminder) {
            id = reminder.calendarItemIdentifier; title = reminder.title ?? ""; notes = reminder.notes ?? ""; list = reminder.calendar?.title ?? ""
            due = reminder.dueDateComponents.flatMap { Calendar.current.date(from:$0) }; dayOnly = reminder.dueDateComponents?.hour == nil
            priority = reminder.priority; done = reminder.isCompleted; finished = reminder.completionDate; repeats = reminder.hasRecurrenceRules; made = reminder.creationDate
        }
        var line:String {
            ["id=" + id,done ? "done" : "open",title,due.map { "due " + AgentClock.text($0,day:dayOnly) },priority == 0 ? nil : priority < 5 ? "high priority" : priority == 5 ? "medium priority" : "low priority",
             repeats ? "repeats" : nil,"list " + list,notes.isEmpty ? nil : "notes: " + notes.prefix(140).replacingOccurrences(of:"\n",with:" ")].compactMap { $0 }.joined(separator:" | ")
        }
    }
    func items(done:Bool = false,since:Date? = nil) async throws -> [Item] {
        guard EKEventStore.authorizationStatus(for:.reminder) == .fullAccess else { throw AgentProblem.closed("reminders") }
        let predicate = done ? store.predicateForCompletedReminders(withCompletionDateStarting:since ?? Date().addingTimeInterval(-30 * 86400),ending:nil,calendars:nil)
            : store.predicateForIncompleteReminders(withDueDateStarting:nil,ending:nil,calendars:nil)
        return await withCheckedContinuation { next in
            store.fetchReminders(matching:predicate) { list in next.resume(returning:(list ?? []).map(Item.init)) }
        }.sorted { ($0.due ?? .distantFuture,$0.title) < ($1.due ?? .distantFuture,$1.title) }
    }
    func add(_ title:String,due:Date?,dayOnly:Bool,notes:String?,priority:Int,rule:EKRecurrenceRule?,list:String?) throws -> Item {
        let lists = store.calendars(for:.reminder)
        guard let home = list.flatMap({ name in lists.first { $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame } }) ?? store.defaultCalendarForNewReminders() else { throw AgentProblem("There is no list that accepts reminders.") }
        let reminder = EKReminder(eventStore:store)
        reminder.title = title; reminder.notes = notes; reminder.calendar = home; reminder.priority = priority
        set(reminder,due:due,dayOnly:dayOnly)
        if let rule {
            // A repeating reminder needs a first date.
            if reminder.dueDateComponents == nil { set(reminder,due:Date(),dayOnly:true) }
            reminder.addRecurrenceRule(rule)
        }
        try store.save(reminder,commit:true)
        guard let kept = store.calendarItem(withIdentifier:reminder.calendarItemIdentifier) as? EKReminder else { throw AgentProblem("Reminders did not keep it.") }
        PersonalOwn.add(kept.calendarItemIdentifier)
        return Item(kept)
    }
    func set(_ reminder:EKReminder,due:Date?,dayOnly:Bool) {
        reminder.alarms?.forEach(reminder.removeAlarm)
        guard let due else { reminder.dueDateComponents = nil; return }
        reminder.dueDateComponents = Calendar.current.dateComponents(dayOnly ? [.year,.month,.day] : [.year,.month,.day,.hour,.minute],from:due)
        if !dayOnly { reminder.addAlarm(EKAlarm(absoluteDate:due)) }
    }
    func find(_ id:String) -> EKReminder? { store.calendarItem(withIdentifier:id) as? EKReminder }

    func facts() async throws -> [PersonalFact] {
        try await (items() + items(done:true)).prefix(1200).map { item in
            var fact = PersonalFact(id:"task-" + item.id,kind:.task,title:item.title,detail:String(item.notes.prefix(300)),source:.reminders)
            fact.made = item.made ?? Date(); fact.starts = item.due; fact.done = item.done; fact.ref = item.id; fact.tags = [item.list]
            return fact
        }
    }
}
