import Foundation

enum StageTools {
    private static let personChooses = "The person chooses what they look at while they have the computer."
    private static let actions = ["list","turn_on","turn_off","make","add","take","name","layout","pin","keep","show","sort","own"]
    private static let layouts = ["free","side","stack","thirds","quarters","main","centre","cascade","custom"]

    private static func action(_ input:AgentArguments) -> String {
        input["action"]?.lowercased() ?? (input.raw["action"] == nil ? "list" : "")
    }

    static func effect(_ input:AgentArguments) -> ShellWords.Effect {
        action(input) == "list" ? .looks : .changes
    }

    /// Numbers refer to the list as printed, starting at one. Never guess between two titles.
    private static func resolve(_ value:String?,_ views:[StageView]) throws -> UUID {
        if let value {
            if let n = Int(value), n > 0, n <= views.count { return views[n - 1].id }
            if let id = UUID(uuidString:value), views.contains(where:{ $0.id == id }) { return id }
            let matches = views.filter { $0.title.caseInsensitiveCompare(value) == .orderedSame }
            if matches.count == 1 { return matches[0].id }
            if matches.count > 1 { throw AgentProblem("Several workspaces have that title. Give a number or id. " + present(views)) }
        }
        throw AgentProblem("Give a workspace by number, id or unique title. " + present(views))
    }

    private static func present(_ views:[StageView]) -> String {
        if views.isEmpty { return "There are no workspaces." }
        return views.enumerated().map { "\($0.offset + 1) \($0.element.title) (\($0.element.id))" }.joined(separator:", ")
    }

    /// A list has no order to carry out.
    static func parse(_ input:AgentArguments,_ views:[StageView],person:Bool = false) throws -> StageOrder? {
        func workspace() throws -> UUID { try resolve(input["workspace"],views) }
        func window(_ raw:Any?) throws -> UInt32 {
            if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
               let id = UInt32(exactly:number.doubleValue), id > 0 { return id }
            if let text = raw as? String, let id = UInt32(text.trimmingCharacters(in:.whitespaces)), id > 0 { return id }
            throw AgentProblem("Give a positive window number from system_look with windows.")
        }
        func windows() throws -> [UInt32] {
            guard let raw = input.raw["windows"] ?? input.raw["window"] else { throw AgentProblem("Give the window numbers.") }
            let values:[Any]
            if let text = raw as? String { values = text.split(whereSeparator:{ $0.isWhitespace || $0 == "," }).map(String.init) }
            else { values = raw as? [Any] ?? [raw] }
            guard !values.isEmpty else { throw AgentProblem("Give at least one window number.") }
            var known = Set<UInt32>()
            return try values.map(window).filter { known.insert($0).inserted }
        }
        func on() throws -> Bool {
            if input.raw["on"] == nil { return true }
            switch input["on"]?.lowercased() {
            case "1","true": return true
            case "0","false": return false
            default: throw AgentProblem("Give true or false for on.")
            }
        }
        let name = input["name"] ?? ""
        switch action(input) {
        case "list": return nil
        case "turn_on": return .turnOn
        case "turn_off": return .turnOff
        case "make": return .make(windows:try windows(),name:name)
        case "own": return .own(windows:try windows(),name:name)
        case "add": return .add(try window(input.raw["window"]),to:try workspace())
        case "take": return .take(try window(input.raw["window"]))
        case "name":
            guard !name.isEmpty else { throw AgentProblem("Give the new name.") }
            return .name(try workspace(),name)
        case "layout":
            guard let layout = input["layout"]?.lowercased(), layouts.contains(layout) else {
                throw AgentProblem("Choose a layout from " + layouts.joined(separator:", ") + ".")
            }
            return .layout(try workspace(),layout)
        case "pin": return .pin(try workspace(),try on())
        case "keep": return .keep(try workspace(),try on())
        case "show":
            guard !person else { throw AgentProblem(personChooses) }
            return .show(try workspace())
        case "sort": return .sort
        default: throw AgentProblem("Choose an action from " + actions.joined(separator:", ") + ".")
        }
    }

    private static func list(_ views:[StageView],on:Bool) -> String {
        var lines = ["Stage Manager is " + (on ? "on." : "off.")]
        if views.isEmpty { lines.append("No workspaces.") }
        for (i,v) in views.enumerated() {
            var tags = [v.layout]
            if v.current { tags.append("current") }
            if v.kept { tags.append("kept") }
            if v.pinned { tags.append("pinned") }
            if let dot = v.dot { tags.append("Dot " + dot) }
            let windows = v.windows.map { "\($0.number) \($0.program) \($0.title)" }
            lines.append("\(i + 1) \(v.title) (\(v.id)) " + tags.joined(separator:", ") + " — " + windows.joined(separator:", "))
        }
        return lines.joined(separator:"\n")
    }

    /// A failed order can name a window too. Record the failure before returning its words as untrusted.
    private struct DeskError:Error { let reply:AgentOutcome }

    @MainActor static func tool(_ agent:String) -> AgentTool {
        let work = ComputerAgent.shared, line = ComputerTools.say("Managing workspaces")
        return ComputerTools.tool("workspaces","List or arrange workspaces. Use own to group your windows without switching the person's workspace.",[
            .init("action",.choice(actions),"list by default"),
            .init("workspace",.text,"number in the list, id or unique title"),
            .init("windows",.texts,"window numbers for make or own"),
            .init("window",.number,"window number for add or take"),
            .init("name",.text,"title for make, own or name"),
            .init("layout",.choice(layouts),"how to arrange the windows"),
            .init("on",.flag,"pin or keep, true by default"),ComputerTools.which
        ],line) { input in
            let action = action(input), computer = try work.pick(input["computer"],for:agent,needs:.screen)
            // List and own need no input. Show must see who has the screen before waiting could hide that fact.
            let hands = !["list","own","show"].contains(action)
            let held = action == "show" && work.sessions.contains { $0.id == computer.id && $0.hands == ComputerAgent.person }
            do {
                return try await work.act(agent,computer.id.uuidString,needs:hands ? .screen : nil,tool:"workspaces",line:line,effect:effect(input),detail:input.json) { session,_ in
                    if action == "show", held || session.hands == ComputerAgent.person { throw ComputerAgent.Refusal(text:personChooses) }
                    guard session.id == computer.id, session.link.abilities.contains(.screen), let desk = StageDesks[session.id] else {
                        throw AgentProblem("Open this computer with its windows shown separately to use workspaces.")
                    }
                    if action == "show", let other = session.hands, other != agent { throw AgentProblem("Another Dot is using this screen. Try later.") }
                    return try perform(input,desk,session,agent)
                }
            } catch let issue as DeskError { return issue.reply }
        }
    }

    @MainActor private static func perform(_ input:AgentArguments,_ desk:any StageDesk,_ session:ComputerSession,_ agent:String) throws -> AgentOutcome {
        let views = desk.stageViews()
        do {
            let order = try parse(input,views,person:session.hands == ComputerAgent.person)
            let text = try order.map { try desk.stageDo($0,agent:agent) } ?? list(views,on:desk.stageOn)
            return ComputerTools.seen(ComputerTools.cut(text,7000),session)
        } catch let problem as AgentProblem {
            throw DeskError(reply:ComputerTools.seen(ComputerTools.cut(problem.text,7000),session))
        }
    }
}
