import EventKit
import Foundation

/// Puts back what a tool changed, when the person asks for it on the card. It never runs on its own.
enum PersonalUndo {
    static func calendar(_ day:Date) -> String { "calshow:\(Int(day.timeIntervalSinceReferenceDate))" }

    /// What an event was before it was changed or deleted.
    static func keep(_ event:EKEvent,_ act:String) -> [String:String] {
        var old = ["do":act,"id":event.eventIdentifier ?? "","title":event.title ?? "","start":"\(event.startDate.timeIntervalSince1970)","end":"\(event.endDate.timeIntervalSince1970)","day":event.isAllDay ? "1" : ""]
        old["place"] = event.location
        old["notes"] = event.notes
        old["calendar"] = event.calendar?.calendarIdentifier
        return old
    }
    static func run(_ act:TurnAct) async -> Bool {
        guard let undo = act.undo, act.state == .done, let kind = undo["do"] else { return false }
        let store = CalendarSource.shared.store
        do {
            switch kind {
            case "drop.event":
                guard let event = CalendarSource.shared.event(undo["id"] ?? "") else { return false }
                try store.remove(event,span:.futureEvents,commit:true)
            case "add.event","set.event":
                let event:EKEvent
                if kind == "set.event" { guard let found = CalendarSource.shared.event(undo["id"] ?? "") else { return false }; event = found }
                else { event = EKEvent(eventStore:store); event.calendar = undo["calendar"].flatMap(store.calendar(withIdentifier:)) ?? store.defaultCalendarForNewEvents }
                guard let start = undo["start"].flatMap(Double.init), let end = undo["end"].flatMap(Double.init) else { return false }
                event.title = undo["title"]
                event.isAllDay = undo["day"] == "1"
                event.startDate = Date(timeIntervalSince1970:start)
                event.endDate = Date(timeIntervalSince1970:end)
                event.location = undo["place"]
                event.notes = undo["notes"]
                try store.save(event,span:.thisEvent,commit:true)
            case "drop.reminders":
                let found = (undo["id"] ?? "").split(separator:"\n").compactMap { ReminderSource().find(String($0)) }
                guard !found.isEmpty else { return false }
                for reminder in found { try store.remove(reminder,commit:false) }
                try store.commit()
            case "open.reminder":
                guard let reminder = ReminderSource().find(undo["id"] ?? "") else { return false }
                reminder.isCompleted = false
                try store.save(reminder,commit:true)
            default: return false
            }
        } catch { store.reset(); return false }
        await PersonalIndexer.shared.sync(kind.hasSuffix("event") ? .calendar : .reminders)
        return true
    }
}
