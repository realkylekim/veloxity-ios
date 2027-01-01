import EventKit
import Foundation
import MapKit

extension PersonalTools {
    /// Travel before each event that has a place, when the map and location are open.
    static func travel(_ events:[EKEvent],_ open:Set<PersonalSource>) async -> [String:Int] {
        guard open.contains(.maps) else { return [:] }
        var minutes:[String:Int] = [:], last:(end:Date,item:MKMapItem)?
        for event in events.filter({ !$0.isAllDay }).prefix(12) {
            guard let place = event.location, !place.isEmpty, place.range(of:"http",options:.caseInsensitive) == nil else { continue }
            let to:MKMapItem?
            if let spot = event.structuredLocation?.geoLocation?.coordinate { to = await MapSource.item(.init(name:place,latitude:spot.latitude,longitude:spot.longitude)) }
            else { to = try? await MapSource.find(place,limit:1).first }
            guard let to else { continue }
            // From the event before it on the same day, or from here for the first one today.
            var from:MKMapItem?
            if let last, Calendar.current.isDate(last.end,inSameDayAs:event.startDate) { from = last.item }
            else if open.contains(.location), Calendar.current.isDateInToday(event.startDate) { from = try? await MapSource.here() }
            if let from, let trip = try? await MapSource.trip(from:from,to:to,way:.drive,arrive:event.startDate), trip.minutes < 300 { minutes[event.eventIdentifier ?? ""] = trip.minutes }
            last = (event.endDate,to)
        }
        return minutes
    }
    static func habits(_ open:Set<PersonalSource>) async -> Planner.Habits {
        var habits = Planner.Habits()
        if open.contains(.health) { habits.ease(sleep:await HealthSource().lastNight()) }
        return habits
    }

    static func calendarRead(_ open:Set<PersonalSource>) -> AgentTool {
        AgentTool(name:"calendar_read",about:"Read the person's calendar: events with ids, clashes and tight travel, or free time.",fields:[
            .init("from",.text,"first day",needed:true),.init("to",.text,"last day",needed:true),
            .init("query",.text,"only events with these words"),.init("free_minutes",.number,"give this to get free stretches at least this long")
        ],source:"calendar",progress:say("Reading your calendar")) { input in
            guard let from = input.date("from"), let to = end(input,"to"), to > from else { throw AgentProblem("Give from and to as dates.") }
            let events = try CalendarSource.shared.events(from:from,to:to,matching:input["query"]), minutes = await travel(events,open)
            let busy = CalendarSource.busy(events,travel:minutes)
            if let least = input.number("free_minutes") {
                let free = Planner.free(busy,from:max(from,Date()),to:to,least:max(5,Int(least)),habits:await habits(open))
                return AgentOutcome(text:free.isEmpty ? "No free stretch that long in working hours." : "Free:\n" + free.prefix(20).map { AgentClock.text($0.lowerBound) + " to " + AgentClock.text($0.upperBound) }.joined(separator:"\n"),count:events.count)
            }
            var text = events.isEmpty ? "No events." : events.prefix(60).map { event in CalendarSource.line(event) + (minutes[event.eventIdentifier ?? ""].map { " | \($0) min to get there" } ?? "") }.joined(separator:"\n")
            let clashes = Planner.clashes(busy)
            if !clashes.isEmpty { text += "\nProblems:\n" + clashes.map { clash in
                clash.travel ? "\(clash.first.title) to \(clash.second.title): \(clash.short) min too short to travel" : "\(clash.first.title) and \(clash.second.title) overlap by \(clash.short) min"
            }.joined(separator:"\n") }
            return AgentOutcome(text:text,count:events.count,foreign:events.contains { $0.hasAttendees || !($0.notes ?? "").isEmpty })
        }
    }

    static let calendarChange = AgentTool(name:"calendar_change",about:"Create, move, edit or delete one calendar event. Read the calendar first to get an id and to avoid a clash.",fields:[
        .init("action",.choice(["create","update","delete"]),"what to do",needed:true),.init("id",.text,"event id, for update and delete"),
        .init("title",.text,"short name of the event, for create"),.init("start",.text,"start, for create"),.init("end",.text,"end"),.init("all_day",.flag,"only for a whole day"),
        .init("place",.text,"where, only if said"),.init("notes",.text,"only if said"),.init("repeat",.choice(["daily","weekdays","weekly","monthly","yearly"]),"only if it happens again and again"),
        .init("until",.text,"last date of a repeat"),.init("alert",.number,"minutes before, only if said"),.init("series",.flag,"change all later events of a repeat too"),.init("zone",.text,"time zone name when it is elsewhere, such as Asia/Tokyo")
    ],source:"calendar",progress:say("Changing your calendar"),risk:{ input in
        guard input["action"] != "delete", !input.flag("series") else { return .guarded }
        // Other people get a message when their event moves.
        if let id = input["id"], CalendarSource.shared.event(id)?.hasAttendees == true { return .guarded }
        return .low
    },preview:{ input in
        let zone = input["zone"].flatMap(TimeZone.init(identifier:)) ?? .current
        if input["action"] == "create" {
            guard let title = input["title"], let start = input.date("start",zone:zone) else { return nil }
            let stop = input.date("end",zone:zone) ?? start.addingTimeInterval(3600)
            var lines:[AgentPreview.Line] = [.init(icon:"calendar",text:title,detail:span(start,stop,allDay:input.flag("all_day")))]
            if let place = input["place"] { lines.append(.init(icon:"pin",text:place)) }
            if let every = input["repeat"] { lines.append(.init(icon:"retry",text:say("repeat." + every))) }
            let clash = (try? CalendarSource.shared.events(from:start,to:stop))?.filter { !$0.isAllDay && $0.availability != .free } ?? []
            return AgentPreview(title:say("Add to calendar"),lines:lines,caution:clash.first.map { say("Overlaps %@",$0.title ?? "") } ?? "",confirm:say("Add"),done:say("Added to calendar"))
        }
        guard let id = input["id"], let event = CalendarSource.shared.event(id) else { return nil }
        let others = event.hasAttendees ? say("Other people are invited. They may be told about this.") : ""
        if input["action"] == "delete" {
            return AgentPreview(title:say("Delete from calendar"),lines:[.init(icon:"trash",text:event.title ?? "",detail:span(event.startDate,event.endDate,allDay:event.isAllDay))],caution:others,confirm:say("Delete"),destructive:true,done:say("Deleted from calendar"))
        }
        let start = input.date("start",zone:zone) ?? event.startDate!, stop = input.date("end",zone:zone) ?? start.addingTimeInterval(event.endDate.timeIntervalSince(event.startDate))
        var lines:[AgentPreview.Line] = [.init(icon:"calendar",text:input["title"] ?? event.title ?? "",detail:span(start,stop,allDay:event.isAllDay))]
        if start != event.startDate || stop != event.endDate { lines.append(.init(icon:"clock",text:say("Was %@",span(event.startDate,event.endDate,allDay:event.isAllDay)))) }
        if let place = input["place"] { lines.append(.init(icon:"pin",text:place)) }
        return AgentPreview(title:say("Change event"),lines:lines,caution:others,confirm:say("Change"),done:say("Event changed"))
    },check:{ input in
        if input["action"] == "create" { return input["title"] == nil || input.date("start") == nil ? "A new event needs a title and a start, such as 2026-05-04 19:00." : nil }
        return input["id"] == nil ? "Read the calendar first, then give the id of the event." : nil
    }) { input in
        let source = CalendarSource.shared, zone = input["zone"].flatMap(TimeZone.init(identifier:)) ?? .current
        if input["action"] == "create" {
            guard let title = input["title"], let start = input.date("start",zone:zone) else { throw AgentProblem("An event needs a title and a start.") }
            let whole = input.flag("all_day") || AgentClock.isDay(input["start"]) && input["end"] == nil
            let event = try source.add(title,start,input.date("end",zone:zone) ?? start.addingTimeInterval(whole ? 0 : 3600),allDay:whole,place:input["place"],notes:input["notes"],
                                       rule:CalendarSource.rule(input["repeat"],until:end(input,"until")),alert:input.number("alert").map { Int($0) })
            await PersonalIndexer.shared.sync(.calendar)
            var act = TurnAct(source:"calendar",icon:"calendar",title:say("Added to calendar"),lines:[.init(text:title,detail:span(event.startDate,event.endDate,allDay:event.isAllDay))],
                              day:event.startDate,link:PersonalUndo.calendar(event.startDate),undo:event.eventIdentifier.map { ["do":"drop.event","id":$0] })
            if let place = input["place"] { act.lines.append(.init(text:place)) }
            return AgentOutcome(text:"Added: " + CalendarSource.line(event),act:act)
        }
        guard let id = input["id"], let event = source.event(id) else { throw AgentProblem("No event has that id. Read the calendar again.") }
        guard event.calendar.allowsContentModifications else { throw AgentProblem("That calendar cannot be changed.") }
        let span:EKSpan = input.flag("series") ? .futureEvents : .thisEvent
        if input["action"] == "delete" {
            let title = event.title ?? ""
            var act = TurnAct(source:"calendar",icon:"trash",title:say("Deleted from calendar"),lines:[.init(text:title,detail:PersonalTools.span(event.startDate,event.endDate,allDay:event.isAllDay))],day:event.startDate)
            // A repeat or an invitation cannot be made again exactly as it was.
            if !event.hasRecurrenceRules, !event.hasAttendees { act.undo = PersonalUndo.keep(event,"add.event") }
            try source.store.remove(event,span:span,commit:true)
            await PersonalIndexer.shared.sync(.calendar)
            return AgentOutcome(text:"Deleted " + title,act:act)
        }
        let length = event.endDate.timeIntervalSince(event.startDate), before = event.hasAttendees || input.flag("series") ? nil : PersonalUndo.keep(event,"set.event")
        if let title = input["title"] { event.title = title }
        if let start = input.date("start",zone:zone) { event.startDate = start; event.endDate = start.addingTimeInterval(length) }
        if let stop = input.date("end",zone:zone) { event.endDate = stop }
        if let place = input["place"] { event.location = place }
        if let notes = input["notes"] { event.notes = notes }
        if let rule = CalendarSource.rule(input["repeat"],until:end(input,"until")) { event.recurrenceRules = [rule] }
        guard event.endDate >= event.startDate else { event.reset(); throw AgentProblem("The end is before the start.") }
        do { try source.store.save(event,span:span,commit:true) } catch { event.reset(); throw error }
        await PersonalIndexer.shared.sync(.calendar)
        return AgentOutcome(text:"Changed: " + CalendarSource.line(event),act:TurnAct(source:"calendar",icon:"calendar",title:say("Event changed"),
            lines:[.init(text:event.title ?? "",detail:PersonalTools.span(event.startDate,event.endDate,allDay:event.isAllDay))],day:event.startDate,link:PersonalUndo.calendar(event.startDate),undo:before))
    }

    // MARK: Reminders

    static let remindersRead = AgentTool(name:"reminders_read",about:"Read the person's reminders with ids, due dates and priority.",fields:[
        .init("show",.choice(["open","overdue","done"]),"which ones"),.init("query",.text,"only those with these words"),.init("to",.text,"due no later than")
    ],source:"reminders",progress:say("Reading your reminders")) { input in
        var items = try await ReminderSource().items(done:input["show"] == "done")
        if input["show"] == "overdue" { items = items.filter { item in item.due.map { $0 < (item.dayOnly ? Calendar.current.startOfDay(for:Date()) : Date()) } ?? false } }
        if let last = end(input,"to") { items = items.filter { ($0.due ?? .distantFuture) <= last } }
        if let words = input["query"] { items = items.filter { ($0.title + " " + $0.notes + " " + $0.list).localizedStandardContains(words) } }
        let rest = max(0,items.count - 50)
        return AgentOutcome(text:items.isEmpty ? "None." : items.prefix(50).map(\.line).joined(separator:"\n") + (rest > 0 ? "\n\(rest) more" : ""),count:items.count)
    }
    static let remindersChange = AgentTool(name:"reminders_change",about:"Create one or more reminders, or edit, complete or delete one. Split a big task into several small items when asked.",fields:[
        .init("action",.choice(["create","update","complete","delete"]),"what to do",needed:true),.init("id",.text,"reminder id, for all but create"),
        .init("items",.list([.init("title",.text,"short",needed:true),.init("due",.text,"date, with a time to be alerted"),.init("notes",.text,"notes"),.init("priority",.choice(["high","medium","low"]),"priority"),
                             .init("repeat",.choice(["daily","weekdays","weekly","monthly","yearly"]),"how often")]),"what to create, or the new values"),
        .init("list",.text,"name of a list")
    ],source:"reminders",progress:say("Changing your reminders"),risk:{ input in input["action"] == "delete" || input.list("items").count > 5 ? .guarded : .low },preview:{ input in
        func line(_ item:AgentArguments) -> AgentPreview.Line {
            .init(icon:"check",text:item["title"] ?? "",detail:[item.date("due").map { when($0,day:AgentClock.isDay(item["due"])) },item["repeat"].map { say("repeat." + $0) }].compactMap { $0 }.joined(separator:", "))
        }
        if input["action"] == "create" {
            let items = input.list("items").filter { $0["title"] != nil }
            return items.isEmpty ? nil : AgentPreview(title:items.count == 1 ? say("Add a reminder") : say("Add %lld reminders",items.count),lines:items.prefix(20).map(line),confirm:say("Add"),done:items.count == 1 ? say("Reminder added") : say("%lld reminders added",items.count))
        }
        guard let item = input["id"].flatMap({ ReminderSource().find($0) }).map(ReminderSource.Item.init) else { return nil }
        let now = AgentPreview.Line(icon:"check",text:item.title,detail:item.due.map { when($0,day:item.dayOnly) } ?? "")
        switch input["action"] {
        case "delete": return AgentPreview(title:say("Delete reminder"),lines:[now],confirm:say("Delete"),destructive:true,done:say("Reminder deleted"))
        case "complete": return AgentPreview(title:say("Mark as finished"),lines:[now],confirm:say("Finish"),done:say("Marked as finished"))
        default: return input.list("items").first.map { AgentPreview(title:say("Change reminder"),lines:[now,line($0)],confirm:say("Change"),done:say("Reminder changed")) }
        }
    }) { input in
        let source = ReminderSource()
        guard await source.grant().usable else { throw AgentProblem.closed("reminders") }
        func priority(_ text:String?) -> Int { text == "high" ? 1 : text == "medium" ? 5 : text == "low" ? 9 : 0 }
        if input["action"] == "create" {
            var made:[String] = [], failed:[String] = [], ids:[String] = [], cards:[TurnAct.Line] = []
            for item in input.list("items").prefix(20) {
                guard let title = item["title"] else { continue }
                do {
                    let new = try source.add(title,due:item.date("due"),dayOnly:AgentClock.isDay(item["due"]),notes:item["notes"],priority:priority(item["priority"]),rule:CalendarSource.rule(item["repeat"]),list:input["list"])
                    made.append(new.line); ids.append(new.id)
                    cards.append(.init(text:title,detail:item.date("due").map { when($0,day:AgentClock.isDay(item["due"])) } ?? ""))
                } catch { failed.append(title + ": " + error.localizedDescription) }
            }
            guard !made.isEmpty else { throw AgentProblem(failed.first ?? "There was nothing to add.") }
            await PersonalIndexer.shared.sync(.reminders)
            return AgentOutcome(text:"Added:\n" + made.joined(separator:"\n") + (failed.isEmpty ? "" : "\nNot added:\n" + failed.joined(separator:"\n")),
                act:TurnAct(source:"reminders",icon:"check",title:made.count == 1 ? say("Reminder added") : say("%lld reminders added",made.count),lines:cards,link:"x-apple-reminderkit://",undo:["do":"drop.reminders","id":ids.joined(separator:"\n")]))
        }
        guard let id = input["id"], let reminder = source.find(id) else { throw AgentProblem("No reminder has that id. Read them again.") }
        let store = CalendarSource.shared.store
        switch input["action"] {
        case "delete": try store.remove(reminder,commit:true); await PersonalIndexer.shared.sync(.reminders); return AgentOutcome(text:"Deleted.")
        case "complete": reminder.isCompleted = true
        default:
            guard let item = input.list("items").first else { throw AgentProblem("Give the new values in items.") }
            if let title = item["title"] { reminder.title = title }
            if let notes = item["notes"] { reminder.notes = notes }
            if let due = item.date("due") { source.set(reminder,due:due,dayOnly:AgentClock.isDay(item["due"])) }
            if item["priority"] != nil { reminder.priority = priority(item["priority"]) }
            if let rule = CalendarSource.rule(item["repeat"]) { reminder.recurrenceRules?.forEach(reminder.removeRecurrenceRule); reminder.addRecurrenceRule(rule) }
        }
        try store.save(reminder,commit:true)
        await PersonalIndexer.shared.sync(.reminders)
        let done = input["action"] == "complete"
        return AgentOutcome(text:"Saved: " + ReminderSource.Item(reminder).line,act:TurnAct(source:"reminders",icon:"check",title:done ? say("Marked as finished") : say("Reminder changed"),
            lines:[.init(text:reminder.title)],link:"x-apple-reminderkit://",undo:done ? ["do":"open.reminder","id":id] : nil))
    }

    // MARK: Planning

    /// The plan is worked out by the engine, never by the model, so it can always be carried out.
    static func plan(_ open:Set<PersonalSource>) -> AgentTool {
        AgentTool(name:"plan",about:"Find real times for work around the calendar, meals, travel, rest and due dates, for a day, a week or longer. Nothing is written unless save is true, which adds it to the calendar. Use refit with a plan id after the calendar changed.",fields:[
            .init("action",.choice(["make","list","refit","delete"]),"what to do",needed:true),.init("id",.text,"plan id"),.init("title",.text,"name of the plan"),
            .init("tasks",.list([.init("title",.text,"short",needed:true),.init("minutes",.number,"honest estimate",needed:true),.init("due",.text,"date"),.init("earliest",.text,"not before"),
                                 .init("after",.texts,"titles that must be finished first"),.init("priority",.number,"1 first, 3 last"),.init("focus",.flag,"needs concentration"),.init("prepare",.number,"minutes to get ready or get there")]),"the pieces of work"),
            .init("from",.text,"first day"),.init("to",.text,"last day"),
            .init("day_start",.text,"HH:mm"),.init("day_end",.text,"HH:mm"),.init("weekends",.flag,"may use days off"),.init("save",.flag,"add it to the calendar"),.init("goal",.text,"the goal it serves")
        ],source:"calendar",progress:say("Planning around your calendar"),risk:{ input in
            // A plan writes several events at once.
            input.flag("save") || input["action"] == "delete" ? .guarded : .read
        },preview:{ input in
            if input["action"] == "delete" {
                guard let plan = await PersonalPlans.shared.all().first(where:{ $0.id.uuidString == input["id"] }) else { return nil }
                return AgentPreview(title:say("Delete this plan"),lines:plan.slots.filter { $0.end > Date() }.prefix(20).map { .init(icon:"trash",text:$0.title,detail:span($0.start,$0.end)) },confirm:say("Delete"),destructive:true,done:say("Plan deleted"))
            }
            guard let draft = try? await draft(input,open) else { return nil }
            guard !draft.result.slots.isEmpty else { return nil }
            let left = draft.result.missed.map(\.title)
            return AgentPreview(title:say("Add %lld blocks to calendar",draft.result.slots.filter { $0.event == nil && $0.end > Date() }.count),
                                lines:draft.result.slots.filter { $0.event == nil && $0.end > Date() }.prefix(30).map { .init(icon:"calendar",text:$0.title + ($0.parts > 1 ? " \($0.part)/\($0.parts)" : ""),detail:span($0.start,$0.end)) },
                                caution:left.isEmpty ? "" : say("No room for %@",left.joined(separator:", ")),confirm:say("Add"),done:say("Plan added to calendar"))
        }) { input in
            let plans = PersonalPlans.shared, source = CalendarSource.shared
            if input["action"] == "list" {
                let list = await plans.all()
                return AgentOutcome(text:list.isEmpty ? "No plans yet." : list.map { "id=\($0.id.uuidString) | \($0.title) | until \(AgentClock.text($0.ends,day:true)) | \($0.slots.count) blocks" }.joined(separator:"\n"),count:list.count)
            }
            if input["action"] == "delete" {
                guard let plan = await plans.all().first(where:{ $0.id.uuidString == input["id"] }) else { throw AgentProblem("No plan has that id.") }
                for id in plan.slots.filter({ $0.end > Date() }).compactMap(\.event) where PersonalOwn.has(id) { if let event = source.event(id) { try? source.store.remove(event,span:.thisEvent,commit:false) } }
                try source.store.commit()
                await plans.drop(plan.id)
                return AgentOutcome(text:"The plan and its coming events are gone.")
            }
            var draft = try await draft(input,open)
            if input.flag("save") {
                // Events of the old version that no longer hold are replaced.
                let kept = Set(draft.result.slots.compactMap(\.event))
                for id in draft.old where !kept.contains(id) && PersonalOwn.has(id) { if let event = source.event(id) { try source.store.remove(event,span:.thisEvent,commit:true) } }
                for index in draft.result.slots.indices where draft.result.slots[index].event == nil && draft.result.slots[index].end > Date() {
                    let slot = draft.result.slots[index]
                    draft.result.slots[index].event = try source.add(slot.title + (slot.parts > 1 ? " \(slot.part)/\(slot.parts)" : ""),slot.start,slot.end,notes:draft.title).eventIdentifier
                }
                await plans.keep(PersonalPlan(id:draft.id ?? UUID(),title:draft.title,ends:draft.end,work:draft.work,slots:draft.result.slots,goal:input["goal"]))
                await PersonalIndexer.shared.sync(.calendar)
            }
            var text = draft.result.slots.map { AgentClock.text($0.start) + " to " + String(AgentClock.text($0.end).suffix(5)) + " | " + $0.title + ($0.parts > 1 ? " part \($0.part) of \($0.parts)" : "") }.joined(separator:"\n")
            if text.isEmpty { text = "Nothing fits." }
            if !draft.result.missed.isEmpty { text += "\nDoes not fit:\n" + draft.result.missed.map { $0.title + ": " + $0.reason.rawValue }.joined(separator:"\n") }
            if let sleep = draft.sleep, sleep < 6 { text += "\nMade lighter because last night was \(sleep.formatted(.number.precision(.fractionLength(1)))) hours." }
            return AgentOutcome(text:text + (input.flag("save") ? "\nSaved to the calendar." : "\nThis is only a proposal. Nothing was saved."),count:draft.result.slots.count)
        }
    }
    private struct Draft { var id:UUID?; var title:String; var work:[Planner.Work]; var result:Planner.Result; var end:Date; var old:[String]; var sleep:Double? }
    private static func draft(_ input:AgentArguments,_ open:Set<PersonalSource>) async throws -> Draft {
        let now = Date(), source = CalendarSource.shared, live = PersonalSettings.load()
        let open = open.filter { live.chosen($0) != .disabled }
        var habits = Planner.Habits()
        let sleep = open.contains(.health) ? await HealthSource().lastNight() : nil
        if let clock = minute(input["day_start"]) { habits.wake = clock }
        if let clock = minute(input["day_end"]), clock > habits.wake { habits.rest = clock }
        if input.flag("weekends") { habits.off = [] }
        habits.ease(sleep:sleep)
        if input["action"] == "refit" {
            guard let plan = await PersonalPlans.shared.all().first(where:{ $0.id.uuidString == input["id"] }) else { throw AgentProblem("No plan has that id.") }
            let events = try source.events(from:now.addingTimeInterval(-86400),to:plan.ends)
            // The person may have moved or removed a block in the calendar. That is their choice.
            let slots = plan.slots.compactMap { slot -> Planner.Slot? in
                guard let id = slot.event else { return slot }
                guard let event = source.event(id) else { return slot.end < now ? slot : nil }
                var slot = slot; slot.start = event.startDate; slot.end = event.endDate; return slot
            }
            let result = Planner.refit(slots,work:plan.work,around:CalendarSource.busy(events,travel:await travel(events,open)),from:now,to:plan.ends,habits:habits)
            return Draft(id:plan.id,title:plan.title,work:plan.work,result:result,end:plan.ends,old:plan.slots.filter { $0.end > now }.compactMap(\.event),sleep:sleep)
        }
        let items = input.list("tasks").filter { $0["title"] != nil }
        guard !items.isEmpty else { throw AgentProblem("Give the tasks with honest minutes.") }
        let titles = items.map { $0["title"]! }
        let work = items.prefix(30).enumerated().map { index,item in
            Planner.Work(id:"\(index)",title:titles[index],minutes:Int(min(2400,max(5,item.number("minutes") ?? 45))),due:end(item,"due"),earliest:item.date("earliest"),
                         after:item.texts("after").compactMap { name in titles.firstIndex { $0.localizedCaseInsensitiveCompare(name) == .orderedSame } }.filter { $0 != index }.map(String.init),
                         priority:Int(item.number("priority") ?? 2),deep:item.flag("focus"),prepare:Int(min(480,max(0,item.number("prepare") ?? 0))))
        }
        let from = max(now,input.date("from") ?? now), last = end(input,"to") ?? work.compactMap(\.due).max() ?? from.addingTimeInterval(7 * 86400)
        guard last > from else { throw AgentProblem("The last day is in the past.") }
        let events = try source.events(from:from.addingTimeInterval(-86400),to:last)
        return Draft(id:nil,title:input["title"] ?? input["goal"] ?? titles[0],work:work,result:Planner.plan(work,around:CalendarSource.busy(events,travel:await travel(events,open)),from:from,to:last,habits:habits),end:last,old:[],sleep:sleep)
    }
    private static func minute(_ text:String?) -> Int? {
        guard let parts = text?.split(separator:":").compactMap({ Int($0) }), let hour = parts.first, (0...23).contains(hour) else { return nil }
        return hour * 60 + (parts.count > 1 ? min(59,max(0,parts[1])) : 0)
    }

    static let timeReview = AgentTool(name:"time_review",about:"How time was spent: hours by calendar and by event, the busiest day, meetings, and what was planned but not done.",fields:[
        .init("from",.text,"first day",needed:true),.init("to",.text,"last day",needed:true)
    ],source:"calendar",progress:say("Adding up your time")) { input in
        guard let from = input.date("from"), let to = end(input,"to"), to > from else { throw AgentProblem("Give from and to as dates.") }
        let events = try CalendarSource.shared.events(from:from,to:to).filter { !$0.isAllDay }
        return AgentOutcome(text:TimeReview.report(events.map { .init(title:$0.title ?? "",group:$0.calendar?.title ?? "",start:$0.startDate,end:$0.endDate,shared:$0.hasAttendees) },from:from,to:to),count:events.count)
    }
}

enum TimeReview {
    struct Block:Sendable { var title:String; var group:String; var start:Date; var end:Date; var shared:Bool }
    static func report(_ blocks:[Block],from:Date,to:Date,calendar:Calendar = .current) -> String {
        guard !blocks.isEmpty else { return "No timed events in that period." }
        func hours(_ list:[Block]) -> Double { list.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) } / 3600 }
        func text(_ value:Double) -> String { value.formatted(.number.locale(Locale(identifier:"en_US_POSIX")).precision(.fractionLength(0...1))) + " h" }
        func rank(_ groups:[String:[Block]]) -> String { groups.map { ($0.key,hours($0.value),$0.value.count) }.sorted { $0.1 > $1.1 }.prefix(8).map { "\($0.0): \(text($0.1)) in \($0.2)" }.joined(separator:"; ") }
        let days = Dictionary(grouping:blocks) { calendar.startOfDay(for:$0.start) }, busiest = days.max { hours($0.value) < hours($1.value) }!
        let span = max(1,calendar.dateComponents([.day],from:from,to:to).day ?? 1)
        // Short gaps between events are hard to use.
        var scraps = 0
        for list in days.values {
            let sorted = list.sorted { $0.start < $1.start }
            for (one,two) in zip(sorted,sorted.dropFirst()) { let gap = two.start.timeIntervalSince(one.end); if gap > 300, gap < 1800 { scraps += 1 } }
        }
        return ["Total \(text(hours(blocks))) in \(blocks.count) events over \(span) days, \(text(hours(blocks) / Double(span))) a day",
                "By calendar: " + rank(Dictionary(grouping:blocks,by:\.group)),"By event: " + rank(Dictionary(grouping:blocks,by:\.title)),
                "With other people: " + text(hours(blocks.filter(\.shared))),"Busiest: " + AgentClock.text(busiest.key,day:true) + ", " + text(hours(busiest.value)),
                "Gaps under half an hour: \(scraps)"].joined(separator:"\n")
    }
}
