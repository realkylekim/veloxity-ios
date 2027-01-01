import Foundation

/// The Linux on this device from the inside. The service in it answers in a few words what a picture of the screen would
/// need thousands for, and what it changes can be undone.
@MainActor enum SystemTools {
    private static func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.computer) : L10n.filled(key,table:.computer,values) }
    private static let topics = ["overview","system","load","processes","services","installed","find_package","package","updates","settings","changes","log","windows","programs"]
    private static let actions = ["install","remove","update_all","pin","repair","start_service","stop_service","service_at_start","name","time_zone","language","variable","dns","proxy","ssh","schedule","unschedule","undo","theme","desktop_size"]

    static func all(_ agent:String) -> [AgentTool] {
        let work = ComputerAgent.shared, which = ComputerTools.which
        func inside(_ session:ComputerSession) throws -> DotAgent {
            guard let inside = (session.link as? LinuxLink)?.agent else { throw AgentProblem("This only works on the Linux on this device. Use the terminal for this computer.") }
            return inside
        }
        func window(_ session:ComputerSession) async throws -> DotAgent { let inside = try inside(session); _ = try await session.show(); return inside }
        let beside:@MainActor (ComputerSession) async throws -> Bool = { session in
            session.link is LinuxLink && !StageAccess.owned(session,agent).isEmpty
        }
        func partCall(_ session:ComputerSession,_ method:String,_ params:[String:DotValue]) async throws -> DotValue {
            if session.hands == agent {
                let guest = try await window(session)
                guard session.hands == agent else { throw AgentProblem("The screen changed hands. Try again.") }
                return try await guest.call("ui." + method,.object(params))
            }
            let guest = try inside(session)
            return try await work.track { @MainActor in
                try Task.checkCancellation()
                let ids = StageAccess.owned(session,agent)
                guard session.hands == ComputerAgent.person, !ids.isEmpty else { throw AgentProblem("Your workspace changed. Read it again.") }
                var scoped = params
                scoped["only"] = .list(ids.map { .number(Double($0)) })
                // Older guests must refuse the method instead of ignoring the restriction.
                let reply = try await guest.call("ui.only." + method,.object(scoped))
                if method == "tree" {
                    let live = Set(StageAccess.owned(session,agent)).intersection(ids)
                    guard reply["parts"].items.allSatisfy({ part in
                        UInt32(exactly:part["window"].double).map(live.contains) == true
                    }) else { throw AgentProblem("A window left your workspace. Read it again.") }
                }
                return reply
            }
        }
        return [
            StageTools.tool(agent),
            ComputerTools.tool("system_look","Facts about the Linux on this device, short and exact. Start with overview.",[.init("topic",.choice(topics),"what to look at",needed:true),.init("text",.text,"for find_package and package: a name. For log: messages, packages, desktop or changes. For programs: words to search for"),which],say("Checking the computer")) { input in
                let topic = input["topic"] ?? "overview", text = input["text"] ?? ""
                return try await work.act(agent,input["computer"],needs:.packages,tool:"system_look",line:say("Checking the computer"),effect:.looks,detail:"") { session,_ in
                    let inside = try inside(session)
                    if topic == "programs" {
                        guard let linux = session.link as? LinuxLink, linux.abilities.contains(.screen) else { throw AgentProblem("This Linux has no desktop, so it has no programs with a window. The person can add one in Settings, Intelligence, Computer.") }
                        let all = try await linux.programs("en")
                        let found = text.isEmpty ? all : SeamProgram.search(all,text)
                        return ComputerTools.seen(found.isEmpty ? "None." : "Programs with a window. Open one with window_arrange.\n" + found.prefix(120).map { "\($0.id): \($0.name)" + ($0.about.isEmpty ? "" : ", " + $0.about) }.joined(separator:"\n"),session)
                    }
                    let (method,params):(String,DotValue) = switch topic {
                    case "system": ("system.info",[:]); case "load": ("system.stats",[:]); case "processes": ("process.list",[:]); case "services": ("service.list",[:]); case "installed": ("package.list",[:])
                    case "find_package": ("package.search",["text":.text(text)]); case "package": ("package.about",["name":.text(text)]); case "updates": ("package.updates",[:]); case "settings": ("system.settings",[:])
                    case "changes": ("undo.list",[:]); case "log": ("system.log",["source":.text(text.isEmpty ? "messages" : text),"lines":80]); case "windows": ("window.list",[:]); default: ("system.context",[:]) }
                    return ComputerTools.seen(ComputerTools.cut(short(topic,try await inside.call(method,params,seconds:90)),6000),session)
                }
            },
            ComputerTools.tool("system_change","Change one thing in the Linux on this device. A copy of what was before is kept, and undo brings it back.",[
                .init("action",.choice(actions),"what to do",needed:true),.init("name",.text,"the package (several with spaces), service, variable, time zone, language, computer name, theme (dark or light), or the id for undo"),
                .init("value",.text,"the value of the variable, the servers for dns, the address for proxy, the command for schedule, 1280x800 for desktop_size"),.init("when",.text,"for schedule: five fields as in cron"),.init("on",.flag,"for pin and service_at_start"),which],say("Changing the system")) { input in
                let (method,params,effect) = try change(input)
                var detail = [input["action"]?.replacingOccurrences(of:"_",with:" "),input["name"],input["value"],input["when"]].compactMap { $0 }.joined(separator:" ")
                // The person sees the lines that change before they say yes.
                if ["set","cron"].contains(method.components(separatedBy:".")[0]) {
                    let seen = try await work.act(agent,input["computer"],needs:.packages,tool:"system_look",line:say("Checking the computer"),effect:.looks,detail:"") { session,_ in try await inside(session).call(method,.object(params.merging(["preview":true]) { $1 }),seconds:60)["preview"].items }
                    guard !seen.isEmpty else { return AgentOutcome(text:"It is like that already. Nothing was changed.") }
                    detail += "\n" + seen.map { $0["path"].string + "\n" + lines($0) }.joined(separator:"\n")
                }
                return try await work.act(agent,input["computer"],needs:.packages,tool:"system_change",line:say("Changing the system"),effect:effect,detail:detail) { session,_ in
                    let inside = method == "display.size" ? try await window(session) : try inside(session)
                    let done = try await work.track { try await inside.call(method,.object(params),seconds:1200) }
                    let steps = done["steps"].items.prefix(40).map { "\($0["does"].string) \($0["name"].string) \($0["version"].string)" }.joined(separator:", ")
                    return ComputerTools.seen("Done." + (steps.isEmpty ? "" : " " + steps) + (done["undo"].string.isEmpty ? "" : " Undo it with the id \(done["undo"].string)."),session)
                }
            },
            ComputerTools.tool("window_read","The buttons, fields, menus and texts of the open programs on the Linux on this device, each with an id. Exact and much cheaper than looking at the screen.",[.init("program",.text,"only this program"),.init("find",.text,"only parts with this in their name"),which],say("Reading a window")) { input in
                try await work.act(agent,input["computer"],needs:.screen,tool:"window_read",line:say("Reading a window"),effect:.looks,detail:input["program"] ?? "",beside:beside) { session,_ in
                    let seen = try await partCall(session,"tree",["app":.text(input["program"] ?? ""),"name":.text(input["find"] ?? "")])
                    let rows = seen["parts"].items.map(part)
                    return ComputerTools.seen(rows.isEmpty ? "Nothing readable. The program may not say what it shows. Use computer_observe." : ComputerTools.cut(rows.joined(separator:"\n"),7000) + (seen["more"].isOn ? "\nThere is more. Narrow it with find." : ""),session)
                }
            },
            ComputerTools.tool("window_use","Press a part of a program, or write into a field, by its id from window_read. Read again afterwards to check.",[.init("id",.text,"the id",needed:true),.init("text",.text,"what the field should hold. Leave it out to press"),which],say("Using a window")) { input in
                let id = input["id"] ?? "", text = input.raw["text"] as? String
                return try await work.act(agent,input["computer"],needs:.screen,tool:"window_use",line:say("Using a window"),effect:.changes,detail:text ?? id,beside:beside) { session,_ in
                    if let text { _ = try await partCall(session,"write",["id":.text(id),"text":.text(text)]) }
                    else { _ = try await partCall(session,"press",["id":.text(id)]) }
                    return AgentOutcome(text:text == nil ? "Pressed." : "Written.")
                }
            },
            ComputerTools.tool("window_arrange","Open a program, or show, hide, enlarge or close a window on the Linux on this device, or on Windows while its apps are shown one by one.",[.init("action",.choice(["open","show","hide","large","normal","close"]),"what to do",needed:true),.init("target",.text,"the program to open, by its id from system_look with programs (on Windows its name, like notepad.exe), or the number of the window",needed:true),which],say("Arranging windows")) { input in
                let action = input["action"] ?? "show", target = input["target"] ?? ""
                return try await work.act(agent,input["computer"],needs:.screen,tool:"window_arrange",line:say("Arranging windows"),effect:.changes,detail:action + " " + target) { session,_ in
                    if session.link is WindowsLink {
                        guard let seam = try await session.show() as? SeamScreen else { throw AgentProblem("Windows shows its whole desktop now. Use computer_act there.") }
                        if action == "open" { try await session.start(target) } else {
                            guard let id = UInt32(target), seam.windows.contains(where:{ $0.id == id }) else { throw AgentProblem("There is no such window. They are: " + seam.windows.filter { !$0.pops }.map { "\($0.id) \($0.title)" }.joined(separator:"; ")) }
                            seam.act(action == "normal" ? "large" : action,id,["on":.flag(action == "large")])
                        }
                        try await Task.sleep(for:.seconds(action == "open" ? 2.5 : 0.8))
                        return ComputerTools.seen("Asked for. Windows: " + seam.windows.filter { !$0.pops }.map { "\($0.id) \($0.title)" + ($0.hidden ? " (put away)" : "") }.joined(separator:"; "),session)
                    }
                    let inside = try await window(session)
                    if action == "open" { try await inside.call("app.open",["name":.text(target)]); try await Task.sleep(for:.seconds(1.5)) } else {
                        guard let id = Double(target) else { throw AgentProblem("Give the number of the window. system_look with windows lists them.") }
                        try await inside.call(action == "large" || action == "normal" ? "window.large" : "window." + action,["id":.number(id),"on":.flag(action == "large")])
                    }
                    return ComputerTools.seen("Done. Windows: " + (try await inside.call("window.list")).line,session)
                }
            }
        ]
    }
    /// Each word for the model stands for one call with the right names.
    static func change(_ input:AgentArguments) throws -> (String,[String:DotValue],ShellWords.Effect) {
        let name = input["name"] ?? "", value = input["value"] ?? "", names = DotValue.list(name.split(separator:" ").map { .text(String($0)) }), on = DotValue.flag(input.raw["on"] == nil || input.flag("on"))
        func need(_ text:String,_ what:String) throws { if text.isEmpty { throw AgentProblem("Give the \(what).") } }
        switch input["action"] ?? "" {
        case "install": try need(name,"name of the package"); return ("package.add",["names":names],.changes)
        case "remove": try need(name,"name of the package"); return ("package.remove",["names":names],.destroys)
        case "update_all": return ("package.upgrade",[:],.destroys)
        case "pin": try need(name,"name of the package"); return ("package.pin",["name":.text(name),"on":on],.changes)
        case "repair": return ("repair.run",[:],.destroys)
        case "start_service": try need(name,"name of the service"); return ("service.start",["name":.text(name)],.changes)
        case "stop_service": try need(name,"name of the service"); return ("service.stop",["name":.text(name)],.changes)
        case "service_at_start": try need(name,"name of the service"); return (on.isOn ? "service.enable" : "service.disable",["name":.text(name)],.destroys)
        case "name": try need(name,"new name"); return ("set.hostname",["name":.text(name)],.destroys)
        case "time_zone": try need(name,"time zone, such as Asia/Taipei"); return ("set.timezone",["zone":.text(name)],.destroys)
        case "language": try need(name,"language, such as C.UTF-8"); return ("set.language",["language":.text(name)],.destroys)
        case "variable": try need(name,"name of the variable"); return ("set.environment",value.isEmpty ? ["name":.text(name)] : ["name":.text(name),"value":.text(value)],.destroys)
        case "dns": return ("set.dns",["servers":.list(value.split(whereSeparator:{ " ,;".contains($0) }).map { .text(String($0)) })],.destroys)
        case "proxy": return ("set.proxy",["address":.text(value)],.destroys)
        // Only for this device and only with a key. Opening it to others stays with the person.
        case "ssh": return ("set.ssh",["port":.number(Double(Int(value) ?? 2222)),"password":false,"network":false],.destroys)
        case "schedule": try need(value,"command"); try need(input["when"] ?? "","time, five fields as in cron"); return ("cron.add",["when":.text(input["when"] ?? ""),"command":.text(value)],.destroys)
        case "unschedule": try need(value,"command"); return ("cron.remove",["when":.text(input["when"] ?? ""),"command":.text(value)],.destroys)
        case "undo": try need(name,"id of the change"); return ("undo.apply",["id":.text(name)],.destroys)
        case "theme": return ("display.theme",["theme":.text(name == "light" ? "light" : "dark")],.changes)
        case "desktop_size":
            let size = value.lowercased().split(whereSeparator:{ "x×".contains($0) }).compactMap { Double($0.trimmingCharacters(in:.whitespaces)) }
            guard size.count == 2 else { throw AgentProblem("Give the size, such as 1280x800.") }
            return ("display.size",["width":.number(size[0]),"height":.number(size[1])],.changes)
        default: throw AgentProblem("Known actions: " + actions.joined(separator:", ") + ".")
        }
    }
    private static func lines(_ file:DotValue) -> String {
        let old = file["before"].string.components(separatedBy:"\n"), new = file["after"].string.components(separatedBy:"\n")
        return new.difference(from:old).prefix(12).map { switch $0 { case .remove(_,let text,_): "− " + text; case .insert(_,let text,_): "+ " + text } }.joined(separator:"\n")
    }
    private static func part(_ one:DotValue) -> String {
        var words = [one["id"].string,one["role"].string]
        if !one["window"].isNone { words.append("window \(one["window"].int)") }
        if !one["name"].string.isEmpty { words.append("\"\(one["name"].string)\"") }
        if !one["text"].string.isEmpty { words.append("holds: \(one["text"].string)") }
        if !one["is"].strings.isEmpty { words.append("(" + one["is"].strings.joined(separator:", ") + ")") }
        if one["off"].isOn { words.append("(off)") }
        return words.joined(separator:" ")
    }
    /// Lists lose what a model has no use for.
    static func short(_ topic:String,_ value:DotValue) -> String {
        switch topic {
        case "processes": value.items.sorted { $0["memory"].double > $1["memory"].double }.prefix(30).map { "\($0["pid"].int) \($0["name"].string) \(Int($0["memory"].double) >> 20) MB, \($0["command"].string.prefix(100))" }.joined(separator:"\n")
        case "services": value.items.filter { $0["running"].isOn || $0["boot"].isOn || ["dcron","sshd"].contains($0["name"].string) }.map { "\($0["name"].string): \($0["running"].isOn ? "running" : "stopped")\($0["boot"].isOn ? ", starts with the system" : "")" }.joined(separator:"\n")
        case "installed": value.items.filter { $0["chosen"].isOn }.map { "\($0["name"].string) \($0["version"].string)" }.joined(separator:", ")
        case "find_package": value.items.isEmpty ? "Nothing was found." : value.items.prefix(25).map { "\($0["name"].string) \($0["version"].string): \($0["description"].string)" }.joined(separator:"\n")
        case "updates": value.items.isEmpty ? "Everything is up to date." : value.items.map { "\($0["name"].string) \($0["version"].string)" }.joined(separator:", ")
        case "changes": value.items.isEmpty ? "Nothing was changed yet." : value.items.prefix(20).map { "\($0["id"].string) \(AgentClock.text(Date(timeIntervalSince1970:$0["at"].double))) \($0["label"].string)" }.joined(separator:"\n")
        case "log": value.string.isEmpty ? "The log is empty." : value.string
        case "settings":
            // Users and groups of the system itself fill pages and say nothing.
            { if case .object(var all) = value { all["groups"] = nil; all["hosts"] = nil; return DotValue.object(all).line }; return value.line }()
        default: value.line
        }
    }
}
