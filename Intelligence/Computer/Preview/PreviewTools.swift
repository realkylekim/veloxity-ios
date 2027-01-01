import CoreGraphics
import Foundation

/// A web page that is being made, for whoever makes it: open it, read what it says about itself, use it, measure it at
/// every width, and look again after a change. It is the same page the person watches.
@MainActor enum PreviewTools {
    private static func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.computer) : L10n.filled(key,table:.computer,values) }
    private static var desk:PreviewDesk { .shared }
    private static let acts = ["click","type","clear","choose","check","hover","focus","press","scroll","submit"]

    /// What the page did since it was loaded, short enough to read after every step.
    private static func state(_ page:PreviewPage,all:Bool = false) -> String {
        if let fault = page.fault { return "The page did not load: \(fault). Read the terminal of its server." }
        let said = page.record.summary(errorsOnly:!all)
        return "\(page.title.isEmpty ? "Untitled" : page.title) at \(page.short), \(Int(page.view.bounds.width))x\(Int(page.view.bounds.height)).\n" + (said.isEmpty ? all ? "The page said nothing." : "No errors in the console, no failed requests." : (all ? "" : "Problems:\n") + said)
    }
    private static func number(_ value:Any?) -> Int { (value as? NSNumber).map { Int($0.doubleValue.rounded()) } ?? 0 }
    private static func row(_ one:[String:Any]) -> String {
        let rect = one["rect"] as? [String:Any] ?? [:], state = (one["state"] as? [String:Any] ?? [:]).filter { ($0.value as? Bool) != false }.map { ($0.value as? Bool) == true ? $0.key : "\($0.key)=\($0.value)" }.sorted()
        let value = one["value"] as? String ?? ""
        return "[\(number(one["ref"]))] \(one["role"] as? String ?? "") \"\((one["name"] as? String ?? "").prefix(120))\"" + (value.isEmpty ? "" : " value \"\(value.prefix(80))\"") + (state.isEmpty ? "" : " " + state.joined(separator:" ")) + " at \(number(rect["x"])),\(number(rect["y"])) \(number(rect["width"]))x\(number(rect["height"]))"
    }
    private static func faults(_ page:PreviewPage) async throws -> String {
        let found = try await page.ask(PageScript.check) as? [[String:Any]] ?? []
        guard !found.isEmpty else { return "no measurable faults" }
        // The same fault in fifty rows of a list is one fault.
        var count:[String:Int] = [:], first:[(String,String)] = []
        for one in found {
            let kind = one["kind"] as? String ?? "?"; count[kind,default:0] += 1
            if count[kind]! <= 3 { let rect = one["rect"] as? [String:Any] ?? [:]; first.append((kind,"[\(number(one["ref"]))] <\(one["tag"] as? String ?? "")> \(number(rect["width"]))x\(number(rect["height"])) at \(number(rect["x"])),\(number(rect["y"]))" + (one["pixels"].map { ", \(number($0)) px too wide" } ?? "") + (one["ratio"].map { ", contrast \($0)" } ?? ""))) }
        }
        return count.keys.sorted().map { kind in "\(kind) ×\(count[kind]!): " + first.filter { $0.0 == kind }.map(\.1).joined(separator:"; ") }.joined(separator:"\n")
    }

    static func all(_ agent:String) -> [AgentTool] {
        let work = ComputerAgent.shared, which = ComputerTools.which, port = AgentTool.Field("port",.number,"the port of the page, or nothing for the one that is open")
        func run(_ tool:String,_ line:String,_ input:AgentArguments,_ effect:ShellWords.Effect = .looks,_ body:@escaping (ComputerSession) async throws -> String) async throws -> AgentOutcome {
            try await work.act(agent,input["computer"],needs:.packages,tool:tool,line:line,effect:effect,detail:[input["address"],input["act"],input["text"]].compactMap { $0 }.joined(separator:" ")) { session,_ in
                guard session.link is LinuxLink else { throw AgentProblem("Pages can only be previewed from the Linux on this device.") }
                return ComputerTools.seen(try await body(session),session)
            }
        }
        func page(_ session:ComputerSession,_ input:AgentArguments) throws -> PreviewPage {
            let mine = desk.pages.filter { $0.computer == session.id }
            if let port = input.number("port") { if let one = mine.last(where:{ $0.port == Int(port) }) { return one }; throw AgentProblem("No page of port \(Int(port)) is open. Use preview_open.") }
            guard let one = mine.first(where:{ $0.id == desk.current }) ?? mine.last else { throw AgentProblem("No page is open. Use preview_open.") }; return one
        }
        return [
            ComputerTools.tool("preview_servers","The web servers that run on the Linux on this device, with their ports. Start one with a terminal that stays open (npm run dev, python3 -m http.server, flask run), then look here.",[which],say("Looking for servers")) { input in
                try await run("preview_servers",say("Looking for servers"),input) { session in
                    let all = LocalServers.shared.servers(of:session.id)
                    return all.isEmpty ? "None is running. A server that was only just started may need some seconds, this computer is slow." : all.map { "port \($0.port): \($0.kind.displayName) \"\($0.title)\", \($0.state), \($0.address.absoluteString)" }.joined(separator:"\n")
                }
            },
            ComputerTools.tool("preview_open","Open a page of a server on this Linux, where the person sees it live. Answers with its errors. While making a page work in this circle: write code, start the server, preview_open, preview_look, preview_act, preview_check at every size, fix, preview_reload, until nothing is wrong.",[.init("address",.text,"such as localhost:5173/about, or only the port",needed:true),which],say("Opening the preview")) { input in
                try await run("preview_open",say("Opening the preview"),input) { session in
                    guard let url = PreviewPage.address(input["address"] ?? "",on:desk.page?.url ?? URL(string:"http://localhost/")!) else { throw AgentProblem("Only addresses of this computer can be opened here, such as localhost:3000.") }
                    let page = desk.open(url,on:session.id,person:false); try await page.settle(60); return state(page)
                }
            },
            ComputerTools.tool("preview_look","What is on the page: headings, texts and controls with a [ref], their place and size, and with read also the words as they are really drawn.",[.init("most",.number,"how many elements, 120 unless given"),.init("read",.flag,"also read the picture of the page"),port,which],say("Looking at the page")) { input in
                try await run("preview_look",say("Looking at the page"),input) { session in
                    let page = try page(session,input), rows = try await page.ask(PageScript.tree,["max":Int(input.number("most") ?? 120)]) as? [[String:Any]] ?? []
                    var text = state(page) + "\n" + (rows.isEmpty ? "The page is empty. Nothing was drawn." : rows.map(row).joined(separator:"\n"))
                    if input.flag("read"), let picture = await page.picture()?.cgImage {
                        let seen = await PageEyes.read(picture,size:page.view.bounds.size); text += "\nDrawn on the screen:\n" + (seen.isEmpty ? "no words" : seen.map { "\(Int($0.at.x)),\(Int($0.at.y)) \($0.text)" }.joined(separator:"\n"))
                    }
                    return text
                }
            },
            ComputerTools.tool("preview_act","Use the page as a person would and see what came of it.",[.init("ref",.number,"the [number] from preview_look",needed:true),.init("act",.choice(acts),"what to do",needed:true),.init("text",.text,"for type the text, for choose the option, for press the key such as Enter, for check true or false, for scroll up or down"),port,which],say("Trying the page")) { input in
                try await run("preview_act",say("Trying the page"),input,.changes) { session in
                    let page = try page(session,input)
                    guard let ref = input.number("ref"), let act = input["act"], acts.contains(act) else { throw AgentProblem("Give a ref and one of: " + acts.joined(separator:", ")) }
                    let before = page.url, answer = try await page.ask(PageScript.act,["ref":Int(ref),"what":act,"text":input["text"] ?? ""]) as? [String:Any] ?? [:]
                    guard answer["ok"] as? Bool == true else { let cover = (answer["cover"] as? [String:Any]).map(row); throw AgentProblem((answer["reason"] as? String ?? "It did not work.") + (cover.map { " It is under: " + $0 } ?? "")) }
                    try await page.settle(20)
                    return "Done. " + ((answer["element"] as? [String:Any]).map { row($0) + "\n" } ?? "") + (before == page.url ? "" : "The page went to \(page.short).\n") + state(page)
                }
            },
            ComputerTools.tool("preview_console","Everything the page wrote, every request with its status and time, its sockets and how fast it loaded.",[port,which],say("Reading the console")) { input in
                try await run("preview_console",say("Reading the console"),input) { session in state(try page(session,input),all:true) }
            },
            ComputerTools.tool("preview_check","Measures the layout: content wider than the screen, text that is cut off, controls that cover each other or are too small, missing pictures, poor contrast. At every size that is asked for.",[.init("sizes",.texts,"any of phone, tablet, desktop, or a width such as 600 or 600x900. Phone, tablet and desktop unless given"),port,which],say("Checking the layout")) { input in
                try await run("preview_check",say("Checking the layout"),input) { session in
                    let page = try page(session,input), words = (input.raw["sizes"] as? [Any])?.map { "\($0)" } ?? input["sizes"].map { $0.split(whereSeparator:{ ", ".contains($0) }).map(String.init) } ?? ["phone","tablet","desktop"], old = page.size
                    var parts:[String] = []
                    defer { page.size = old }
                    for word in words.prefix(6) {
                        guard let size = PreviewSize(word:word) else { throw AgentProblem("\(word) is not a size. Use phone, tablet, desktop or a width from 240 to 2560.") }
                        page.size = size; if size == .desktop || old == .desktop { try await page.settle(30) } else { try await Task.sleep(for:.milliseconds(450)) }
                        parts.append("\(word), \(Int(page.view.bounds.width)) wide: " + (try await faults(page)))
                    }
                    return parts.joined(separator:"\n") + "\n" + state(page)
                }
            },
            ComputerTools.tool("preview_inspect","One element with its box, its styles and what it lies in, to find out why it looks as it does.",[.init("ref",.number,"the [number] from preview_look or preview_check",needed:true),port,which],say("Looking at an element")) { input in
                try await run("preview_inspect",say("Looking at an element"),input) { session in
                    let page = try page(session,input), facts = try await page.ask(PageScript.inspect,["ref":Int(input.number("ref") ?? 0)]) as? [String:Any] ?? [:]
                    guard facts["ok"] as? Bool != false, !facts.isEmpty else { throw AgentProblem("That element is no longer there. Look again with preview_look.") }
                    await page.choose(Int(input.number("ref") ?? 0))
                    return ComputerTools.cut(String(decoding:(try? JSONSerialization.data(withJSONObject:facts,options:[.sortedKeys])) ?? Data(),as:UTF8.self),3600)
                }
            },
            ComputerTools.tool("preview_reload","Load the page again after a change, and optionally at another size. With a server that updates itself this is rarely needed.",[.init("size",.text,"phone, tablet, desktop, fit, or a width"),port,which],say("Reloading the page")) { input in
                try await run("preview_reload",say("Reloading the page"),input) { session in
                    let page = try page(session,input)
                    if let word = input["size"] { guard let size = PreviewSize(word:word) else { throw AgentProblem("\(word) is not a size.") }; page.size = size }
                    page.reload(); try await page.settle(60); return state(page)
                }
            }
        ]
    }
}
