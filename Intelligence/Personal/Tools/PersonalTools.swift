import Foundation

/// Everything the assistant can do with personal data. Each kind of data brings its tools only while it is open, so a
/// closed kind is not even mentioned to the model.
enum PersonalTools {
    static func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.personal) : L10n.filled(key,table:.personal,values) }
    static func when(_ date:Date,day:Bool = false) -> String { L10n.date(date,dateStyle:.abbreviated,timeStyle:day ? .omitted : .shortened) }
    static func span(_ start:Date,_ end:Date,allDay:Bool = false) -> String {
        if allDay { return when(start,day:true) }
        return Calendar.current.isDate(start,inSameDayAs:end) ? when(start) + " – " + L10n.time(end) : when(start) + " – " + when(end)
    }

    static func all(_ settings:PersonalSettings,agent:String) -> [AgentTool] {
        let open = Set(settings.open(for:agent))
        var tools:[AgentTool] = []
        if open.contains(where:\.indexed) { tools.append(search(open.filter(\.indexed))) }
        if open.contains(.calendar) { tools += [calendarRead(open),calendarChange,plan(open),timeReview] }
        if open.contains(.reminders) { tools += [remindersRead,remindersChange] }
        if open.contains(.contacts) { tools.append(people) }
        if open.contains(.health) { tools.append(health) }
        if open.contains(.location) { tools.append(whereNow) }
        if open.contains(.motion) { tools.append(movement) }
        if open.contains(.weather) { tools.append(weather(open)) }
        if open.contains(.maps) { tools += [route(open),places(open)] }
        if open.contains(.photos) { tools.append(photos) }
        if open.contains(.music) { tools.append(music) }
        if open.contains(.home) { tools.append(home) }
        if open.contains(.memory) { tools += [goals,remember] }
        if open.contains(.notifications) { tools.append(notify) }
        return tools
    }
    /// One line of context: the time, the zone and nothing personal.
    static func setting(_ now:Date = Date()) -> String { "Now: \(AgentClock.text(now)), zone \(TimeZone.current.identifier)." }

    // MARK: Search

    static func line(_ fact:PersonalFact) -> String {
        var parts = [fact.kind.rawValue,fact.title]
        if let start = fact.starts { parts.append(AgentClock.text(start)) }
        if let place = fact.spot?.name, !place.isEmpty { parts.append("at " + place) }
        if !fact.people.isEmpty { parts.append("with " + fact.people.prefix(5).joined(separator:", ")) }
        if !fact.tags.isEmpty { parts.append("[" + fact.tags.prefix(8).joined(separator:", ") + "]") }
        let detail = fact.detail.replacingOccurrences(of:"\n",with:" ")
        if !detail.isEmpty, detail != fact.title { parts.append(String(detail.prefix(fact.kind == .document ? 900 : 260))) }
        parts.append("from " + fact.source.rawValue + (fact.standing == .guess ? ", a guess, not confirmed" : fact.standing == .preference ? ", a preference" : ""))
        return parts.joined(separator:" | ")
    }
    static func outcome(_ facts:[PersonalFact],empty:String = "Nothing was found.") -> AgentOutcome {
        guard !facts.isEmpty else { return AgentOutcome(text:empty) }
        return AgentOutcome(text:facts.map(line).joined(separator:"\n"),count:facts.count,sources:facts.reduce(into:[:]) { $0[$1.source.rawValue,default:0] += 1 },
                            foreign:facts.contains { [.photos,.documents,.calendar].contains($0.source) })
    }
    private static func search(_ open:Set<PersonalSource>) -> AgentTool {
        AgentTool(name:"search_personal",about:"Search the person's own \(open.map(\.rawValue).sorted().joined(separator:", ")) by meaning, with what is connected to each result. Use it first for anything about their life.",fields:[
            .init("query",.text,"what to look for",needed:true),
            .init("kinds",.texts,"any of person, place, event, task, goal, habit, preference, document, photo, memory"),
            .init("from",.text,"earliest date"),.init("to",.text,"latest date")
        ],progress:say("Looking through what you allowed")) { input in
            // Asked again here, because a kind can be turned off while an answer is written.
            let now = PersonalSettings.load(), sources = open.filter { now.chosen($0) != .disabled }
            var query = PersonalGraph.Query(text:input["query"] ?? "",kinds:Set(input.texts("kinds").compactMap(PersonalFact.Kind.init(rawValue:))),from:input.date("from"),to:end(input,"to"),limit:10,sources:Set(sources))
            var found = await PersonalGraph.shared.search(query).map(\.fact)
            if found.isEmpty, !query.kinds.isEmpty { query.kinds = []; found = await PersonalGraph.shared.search(query).map(\.fact) }
            var near:[PersonalFact] = []
            for fact in found.prefix(3) { near += await PersonalGraph.shared.neighbours(fact.id).filter { sources.contains($0.source) } }
            let known = Set(found.map(\.id))
            near = near.filter { !known.contains($0.id) }.reduce(into:[]) { list,fact in if !list.contains(where:{ $0.id == fact.id }) { list.append(fact) } }
            var result = outcome(found + near.prefix(5))
            if !near.isEmpty { result.text = found.map(line).joined(separator:"\n") + "\nConnected:\n" + near.prefix(5).map(line).joined(separator:"\n") }
            return result
        }
    }
    /// A plain day means until the end of it.
    static func end(_ input:AgentArguments,_ key:String) -> Date? {
        guard let date = input.date(key) else { return nil }
        return AgentClock.isDay(input[key]) ? Calendar.current.date(byAdding:.day,value:1,to:date) : date
    }

    // MARK: Photos and documents

    private static let photos = AgentTool(name:"photos",about:"Find the person's photos, screenshots and videos by what is in them, the words on them, date or kind of paper. Text on a picture can then be used for an event or a reminder.",fields:[
        .init("query",.text,"what is in it or written on it"),
        .init("kind",.choice(PhotoReader.Paper.allCases.map(\.rawValue) + ["screenshot","video"]),"kind of picture"),
        .init("from",.text,"earliest date"),.init("to",.text,"latest date")
    ],source:"photos",progress:say("Looking through your photos")) { input in
        let query = PersonalGraph.Query(text:input["query"] ?? "",kinds:[.photo],from:input.date("from"),to:end(input,"to"),tags:input["kind"].map { [$0] } ?? [],limit:8,sources:[.photos])
        let found = await PersonalGraph.shared.search(query).map(\.fact)
        let progress = await PersonalIndexer.shared.photos
        var result = outcome(found,empty:"No picture matches.")
        // The words on a picture may be what was asked for.
        if found.count <= 3, !found.isEmpty { result.text = found.map { line($0) + "\nText: " + $0.detail }.joined(separator:"\n") }
        if progress.done < progress.total { result.text += "\nOnly \(progress.done) of \(progress.total) pictures have been read so far." }
        return result
    }

    // MARK: Memory

    private static let goals = AgentTool(name:"goals",about:"The person's goals and habits. List them, start one, log progress, tick a step or finish one. Only start one the person asked for.",fields:[
        .init("action",.choice(["list","create","log","step","finish","delete"]),"what to do",needed:true),
        .init("goal",.text,"title or id"),.init("habit",.flag,"true for something regular"),
        .init("weekly",.number,"times a week, for a habit"),.init("target",.number,"amount to reach"),.init("unit",.text,"unit of the target"),
        .init("due",.text,"date"),.init("steps",.texts,"steps of a goal, or the step to tick"),.init("amount",.number,"amount to log"),.init("note",.text,"a few words")
    ],source:"memory",progress:say("Checking your goals"),risk:{ input in input["action"] == "list" ? .read : input["action"] == "delete" ? .guarded : .low },preview:{ input in
        let name = input["goal"] ?? "", found = await PersonalGoals.shared.find(name)
        switch input["action"] {
        case "create":
            guard !name.isEmpty else { return nil }
            return AgentPreview(title:input.flag("habit") ? say("Start a habit") : say("Set a goal"),lines:[.init(icon:"check",text:name,detail:input.date("due").map { when($0,day:true) } ?? "")] + input.texts("steps").prefix(12).map { .init(text:$0) },confirm:say("Save"),done:input.flag("habit") ? say("Habit started") : say("Goal set"))
        case "delete": return found.map { AgentPreview(title:say("Delete this goal"),lines:[.init(icon:"trash",text:$0.title)],confirm:say("Delete"),destructive:true,done:say("Goal deleted")) }
        case "finish": return found.map { AgentPreview(title:say("Mark as finished"),lines:[.init(icon:"check",text:$0.title)],confirm:say("Finish"),done:say("Marked as finished")) }
        default: return found.map { AgentPreview(title:say("Log progress"),lines:[.init(icon:"check",text:$0.title,detail:([input.number("amount").map { $0.formatted() },input["unit"],input["note"]] + input.texts("steps").map(Optional.init)).compactMap { $0 }.joined(separator:" "))],confirm:say("Save"),done:say("Progress logged")) }
        }
    }) { input in
        let store = PersonalGoals.shared
        if input["action"] == "list" {
            let list = await store.all()
            return AgentOutcome(text:list.isEmpty ? "No goals or habits yet." : list.map(\.line).joined(separator:"\n"),count:list.count)
        }
        if input["action"] == "create" {
            guard let title = input["goal"] else { throw AgentProblem("A goal needs a title.") }
            var goal = PersonalGoal(title:title,habit:input.flag("habit"))
            goal.target = input.number("target"); goal.unit = input["unit"] ?? ""; goal.due = input.date("due")
            goal.weekly = Int(min(21,max(1,input.number("weekly") ?? 7))); goal.steps = input.texts("steps").prefix(20).map { .init(title:$0) }
            try await store.keep(goal)
            return AgentOutcome(text:"Saved: " + goal.line)
        }
        guard var goal = await store.find(input["goal"] ?? "") else { throw AgentProblem("No goal matches. List them first.") }
        switch input["action"] {
        case "delete": try await store.drop(goal.id); return AgentOutcome(text:"Deleted " + goal.title)
        case "finish": goal.closed = true
        case "step":
            for name in input.texts("steps") { if let index = goal.steps.firstIndex(where:{ $0.title.localizedStandardContains(name) }) { goal.steps[index].done = true } }
        default: goal.log.append(.init(amount:input.number("amount") ?? 1,note:input["note"] ?? ""))
        }
        try await store.keep(goal)
        return AgentOutcome(text:"Saved: " + goal.line)
    }

    private static let remember = AgentTool(name:"remember",about:"Keep a lasting fact or preference the person stated about themselves. Never use it for a guess or for something read in a file.",fields:[
        .init("text",.text,"one short sentence in the person's language",needed:true),.init("kind",.choice(["memory","preference","boundary","commitment"]),"what it is")
    ],source:"memory",progress:say("Remembering"),risk:{ _ in .low },preview:{ input in
        input["text"].map { AgentPreview(title:say("Remember this"),lines:[.init(icon:"bookmark",text:$0)],confirm:say("Remember"),done:say("Remembered")) }
    }) { input in
        guard PersonalSettings.load().learns else { throw AgentProblem("The person turned off new memories.") }
        guard let text = input["text"], text.count < 600 else { throw AgentProblem("That is too long to remember.") }
        try await MainActor.run {
            guard try !CompanionJournal.list(CompanionRuntime.primary).contains(where:{ $0.text == text }) else { return }
            try CompanionJournal.remember(CompanionRuntime.primary,kind:input["kind"] ?? "memory",text:text)
        }
        await PersonalIndexer.shared.sync(.memory)
        return AgentOutcome(text:"Remembered.")
    }

    private static let notify = AgentTool(name:"notify",about:"Send the person one notification at a time in the future. For a task with a list use reminders instead.",fields:[
        .init("text",.text,"what it says, in the person's language",needed:true),.init("at",.text,"date and time",needed:true)
    ],source:"notifications",progress:say("Setting a notification"),risk:{ _ in .low },preview:{ input in
        guard let text = input["text"], let at = input.date("at") else { return nil }
        return AgentPreview(title:say("Notify me"),lines:[.init(icon:"clock",text:text,detail:when(at))],confirm:say("Set"),done:say("Notification set"))
    }) { input in
        guard let text = input["text"], let at = input.date("at"), at > Date() else { throw AgentProblem("The time has to be in the future.") }
        try await ProactiveEngine.notice(text,at:at,id:"ask-" + UUID().uuidString)
        return AgentOutcome(text:"It will arrive at " + AgentClock.text(at))
    }
}
