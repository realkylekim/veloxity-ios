import Foundation

/// The command line, the programs that are installed, and what is running.
@MainActor enum ShellTools {
    private static func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.computer) : L10n.filled(key,table:.computer,values) }
    static let effect = AgentTool.Field("effect",.choice(["looks","changes","sends","destroys"]),"what it does at worst: only looks, changes something, sends something to others, or deletes or alters the system",needed:true)

    // MARK: Running one command

    struct Result { var run:ComputerRun, out:String, err:String, folder:String, seconds:Double }
    /// Unix shells start where the last command of this Dot ended. Windows starts anew each time.
    static func run(_ command:String,_ session:ComputerSession,_ agent:String,seconds:Double,shown:String? = nil,quiet:Bool = false) async throws -> Result {
        let link = session.link, unix = link is LinuxLink || (link as? ShellLink)?.unix == true, folder = session.folders[agent]
        var line = command
        if unix {
            let body = "trap 'printf \"\\036%s\" \"$PWD\" >&2' EXIT\n" + (folder.map { "cd " + ShellWords.quote($0) + " 2>/dev/null\n" } ?? "") + (link is LinuxLink ? LinuxDesktop.join + "\n" : "") + command
            // Any shell can start sh, and that one starts the person's own with everything it usually finds.
            line = link is LinuxLink ? body : "exec sh -c " + ShellWords.quote("case \"$SHELL\" in *bash|*zsh|*ksh) exec \"$SHELL\" -lc \"$0\";; *) exec sh -lc \"$0\";; esac") + " " + ShellWords.quote(body)
        }
        let log = quiet ? nil : session.log, secret = ComputerVault.load(session.id)
        log?.heard(Data("\u{1b}[1;36m\((folder as NSString?)?.lastPathComponent ?? "~") $\u{1b}[0m \(secret.hide(in:shown ?? command).replacingOccurrences(of:"\n",with:"\r\n"))\r\n".utf8))
        let start = ContinuousClock.now, once = line
        let run = try await ComputerAgent.shared.track { try await link.run(once,input:nil,seconds:seconds) { stream,data in
            guard let log else { return }
            var shown = data
            if stream == 2, let mark = shown.firstIndex(of:0x1e) { shown = Data(shown[..<mark]) }
            // Pipes only say "next line"; a terminal also has to go back to its start.
            var drawn = Data(capacity:shown.count + 16)
            for byte in shown { if byte == 10 { drawn.append(13) }; drawn.append(byte) }
            let piece = drawn
            Task { @MainActor in log.heard(piece) }
        } }
        var err = String(decoding:run.err,as:UTF8.self), place = folder ?? "~"
        if let mark = err.lastIndex(of:"\u{1e}") { let said = err[err.index(after:mark)...].trimmingCharacters(in:.whitespacesAndNewlines); if said.hasPrefix("/") { place = said; session.folders[agent] = said }; err = String(err[..<mark]) }
        let took = Double((.now - start) / .milliseconds(1)) / 1000
        log?.heard(Data((run.status == 0 ? "\r\n" : "\r\n\u{1b}[31m[\(run.status)]\u{1b}[0m\r\n").utf8))
        return Result(run:run,out:plain(run.text),err:plain(err),folder:place,seconds:took)
    }
    /// Without colours, and with progress bars as they looked at the end.
    static func plain(_ text:String) -> String {
        let text = text.replacingOccurrences(of:"\u{1b}\\[[0-9;?]*[ -/]*[@-~]|\u{1b}\\][^\u{7}\u{1b}]*(?:\u{7}|\u{1b}\\\\)|\u{1b}[()][A-Z0-9]",with:"",options:.regularExpression).replacingOccurrences(of:"\r\n",with:"\n")
        return text.contains("\r") ? text.split(separator:"\n",omittingEmptySubsequences:false).map { $0.split(separator:"\r").last.map(String.init) ?? "" }.joined(separator:"\n") : text
    }
    static func words(_ result:Result,_ session:ComputerSession) -> String {
        let whole = result.out + (result.err.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? "" : (result.out.isEmpty ? "" : "\n") + "[stderr]\n" + result.err)
        let head = (result.run.cut ? "Stopped after \(Int(result.seconds)) s because the time was up. For long work open a terminal." : "Exit code \(result.run.status)") + String(format:", %.1f s, folder ",result.seconds) + result.folder
        var text = head + "\n" + ComputerTools.cut(whole.trimmingCharacters(in:.newlines))
        if whole.count > 5200 { text += "\nAll of it: terminal_read_output with id \(session.keep(whole))." }
        return text
    }
    /// One command that a tool of ours needs, with its failure as a problem.
    static func quiet(_ command:String,_ session:ComputerSession,_ agent:String,seconds:Double = 60) async throws -> String {
        let result = try await run(command,session,agent,seconds:seconds,quiet:true)
        guard result.run.status == 0 else { throw AgentProblem(result.err.isEmpty ? "It ended with \(result.run.status). " + result.out.suffix(300) : String(result.err.suffix(400))) }
        return result.out
    }

    // MARK: Terminals that stay open

    private static func terminal(_ input:AgentArguments,_ session:ComputerSession) throws -> ComputerTerminal {
        let live = session.terminals.filter(\.live)
        guard let found = input["terminal"].flatMap({ id in live.first { $0.id == id } }) ?? (input["terminal"] == nil ? live.last : nil) else { throw AgentProblem(live.isEmpty ? "No terminal is open. Use terminal_open." : "There is no such terminal. Open: " + live.map(\.id).joined(separator:", ")) }
        return found
    }
    static func open(_ command:String,_ session:ComputerSession,_ agent:String,title:String = "") async throws -> ComputerTerminal {
        let number = (session.terminals.compactMap { Int($0.id.dropFirst()) }.max() ?? 0) + 1, terminal = ComputerTerminal("t\(number)",session.id,live:true)
        terminal.title = title.isEmpty ? command : title
        let unix = session.link is LinuxLink || (session.link as? ShellLink)?.unix == true
        let place = unix ? session.folders[agent].map { "cd " + ShellWords.quote($0) + " 2>/dev/null; " } ?? "" : ""
        let line = command.isEmpty ? (place.isEmpty ? "" : place + "exec ${SHELL:-/bin/sh} -l") : place + (session.link is LinuxLink ? LinuxDesktop.join : "") + command
        // The list only grows when it really opened.
        let shell = try await session.link.shell(line,rows:24,columns:80,heard:{ data in Task { @MainActor in terminal.heard(data) } },ended:{ status in Task { @MainActor in terminal.ended(status) } })
        terminal.opened(shell)
        session.terminals.append(terminal)
        // Closed ones make room.
        while session.terminals.filter(\.live).count > 6, let old = session.terminals.firstIndex(where:{ $0.live && $0.status != nil }) { session.terminals.remove(at:old) }
        return terminal
    }
    /// Gives a program time to answer: until it is quiet, or the time is up.
    private static func answer(_ terminal:ComputerTerminal,_ seconds:Double) async throws -> String {
        let end = ContinuousClock.now + .seconds(seconds)
        var last = terminal.grid.text, calm = 0
        while .now < end, terminal.status == nil, calm < 4 {
            try await Task.sleep(for:.milliseconds(150))
            let now = terminal.grid.text
            calm = now == last && !now.isEmpty ? calm + 1 : 0
            last = now
        }
        return terminal.news()
    }
    private static func told(_ terminal:ComputerTerminal,_ news:String) -> String { "Terminal \(terminal.id)" + (terminal.status.map { ", ended with \($0)" } ?? ", running") + "\n" + (news.isEmpty ? "Nothing new was written." : ComputerTools.cut(news)) }

    static func all(_ agent:String,_ can:Set<ComputerAbility>) -> [AgentTool] {
        let work = ComputerAgent.shared, which = ComputerTools.which, one = AgentTool.Field("terminal",.text,"its id, or nothing for the last one")
        func tool(_ name:String,_ about:String,_ fields:[AgentTool.Field],_ line:String,_ run:@escaping @MainActor @Sendable (AgentArguments) async throws -> AgentOutcome) -> AgentTool { ComputerTools.tool(name,about,fields,line,run) }
        func judged(_ input:AgentArguments,_ command:String) -> ShellWords.Effect { max(ShellWords.effect(command),ShellWords.Effect(word:input["effect"]) ?? .changes) }
        var tools = [
            tool("terminal_execute","Run a shell command or a whole script and get its output, errors and exit code. The folder is kept between calls. Use flags that need no answers, such as -y.",[.init("command",.text,"what to run",needed:true),effect,.init("seconds",.number,"most time, 120 unless given"),which],say("Running a command")) { input in
                let command = input.raw["command"] as? String ?? "", most = max(1,min(1800,input.number("seconds") ?? Double(ComputerSettings.load().seconds)))
                return try await work.act(agent,input["computer"],needs:.terminal,tool:"terminal_execute",line:say("Running a command"),effect:judged(input,command),detail:command) { session,_ in
                    ComputerTools.seen(words(try await run(command,session,agent,seconds:most),session),session)
                }
            },
            tool("terminal_open","Open a terminal that stays open, for servers, long work and programs that ask things. On a server, start tmux in it for work that has to outlive the connection.",[.init("command",.text,"a program, or nothing for a shell"),effect,which],say("Opening a terminal")) { input in
                let command = input.raw["command"] as? String ?? ""
                return try await work.act(agent,input["computer"],needs:.terminal,tool:"terminal_open",line:say("Opening a terminal"),effect:judged(input,command),detail:command) { session,_ in
                    let terminal = try await open(command,session,agent)
                    return ComputerTools.seen(told(terminal,try await answer(terminal,4)),session)
                }
            },
            tool("terminal_read_output","Read what a terminal wrote since the last time, or a long result by its id.",[one,.init("id",.text,"a result, such as out3"),.init("from",.number,"where to start in it, in characters"),.init("seconds",.number,"wait this long for more"),which],say("Reading the terminal")) { input in
                try await work.act(agent,input["computer"],needs:.terminal,tool:"terminal_read_output",line:say("Reading the terminal"),effect:.looks,detail:"") { session,_ in
                    if let id = input["id"] {
                        guard let text = session.outputs[id] else { throw AgentProblem("That result is no longer kept.") }
                        let from = max(0,Int(input.number("from") ?? 0)), piece = text.dropFirst(from).prefix(5200)
                        return ComputerTools.seen("Characters \(from) to \(from + piece.count) of \(text.count):\n" + piece,session)
                    }
                    let terminal = try terminal(input,session)
                    return ComputerTools.seen(told(terminal,try await answer(terminal,max(0.3,min(60,input.number("seconds") ?? 1)))),session)
                }
            },
            tool("terminal_send_input","Type into an open terminal. Enter is pressed after it unless you say otherwise.",[.init("text",.text,"what to type"),.init("key",.text,"a key instead, such as ctrl+d, up, tab or escape"),.init("enter",.flag,"false to not press enter"),.init("password",.flag,"type the saved password of this computer; you never see it"),effect,one,which],say("Typing in the terminal")) { input in
                let text = input.raw["text"] as? String ?? "", secret = input.flag("password")
                return try await work.act(agent,input["computer"],needs:.terminal,tool:"terminal_send_input",line:say("Typing in the terminal"),effect:judged(input,text),detail:secret ? say("The saved password") : text.isEmpty ? input["key"] ?? "" : text) { session,computer in
                    let terminal = try terminal(input,session)
                    var bytes = Data(text.utf8)
                    if secret {
                        let saved = ComputerVault.load(computer.id).password
                        guard !saved.isEmpty else { throw AgentProblem("No password is saved for this computer.") }
                        try await work.confirm(AgentPreview(title:say("Type the saved password on %@?",computer.name),lines:[.init(icon:"key",text:terminal.grid.text.split(separator:"\n").suffix(3).joined(separator:"\n"),detail:say("The model does not see it."))],confirm:say("Type it")))
                        bytes = Data(saved.utf8)
                    } else if let key = input["key"] {
                        guard let code = TerminalKeys.bytes(key,application:terminal.grid.arrowsApplication) else { throw AgentProblem("There is no key called \(key.prefix(30)).") }
                        bytes += code
                    }
                    let enter = input.raw["enter"] == nil ? input["key"] == nil : input.flag("enter")
                    if enter { bytes.append(13) }
                    _ = terminal.news()
                    try await terminal.type(bytes)
                    return ComputerTools.seen(told(terminal,try await answer(terminal,6)),session)
                }
            },
            tool("terminal_interrupt","Press Ctrl-C in a terminal.",[one,which],say("Stopping a program")) { input in
                try await work.act(agent,input["computer"],needs:.terminal,tool:"terminal_interrupt",line:say("Stopping a program"),effect:.looks,detail:"") { session,_ in
                    let terminal = try terminal(input,session)
                    try await terminal.type(Data([3]))
                    return ComputerTools.seen(told(terminal,try await answer(terminal,2)),session)
                }
            },
            tool("terminal_close","Close a terminal and end what runs in it.",[one,which],say("Closing a terminal")) { input in
                try await work.act(agent,input["computer"],needs:.terminal,tool:"terminal_close",line:say("Closing a terminal"),effect:.looks,detail:"") { session,_ in
                    let terminal = try terminal(input,session)
                    await terminal.close()
                    session.terminals.removeAll { $0 === terminal }
                    return AgentOutcome(text:"Terminal \(terminal.id) is closed.")
                }
            }
        ]
        if can.contains(.packages) { tools += programs(agent) }
        if can.contains(.processes) { tools += processes(agent) }
        return tools
    }

    // MARK: Programs

    private static func safe(_ name:String?) throws -> String {
        guard let name, !name.isEmpty, name.count < 120, !name.hasPrefix("-"), name.rangeOfCharacter(from:CharacterSet(charactersIn:"\n;|&`$<>\"'\\")) == nil else { throw AgentProblem("Give a plain name.") }
        return name
    }
    private static func programs(_ agent:String) -> [AgentTool] {
        let work = ComputerAgent.shared, which = ComputerTools.which, name = AgentTool.Field("name",.text,"its name",needed:true)
        return [
            ComputerTools.tool("application_list","Programs that are installed, or packages that could be, when you search.",[.init("search",.text,"part of a name"),which],say("Looking at the programs")) { input in
                let part = try input["search"].map(safe) ?? ""
                return try await work.act(agent,input["computer"],needs:.terminal,tool:"application_list",line:say("Looking at the programs"),effect:.looks,detail:part) { session,_ in
                    let filter = part.isEmpty ? "" : " | grep -i -- " + ShellWords.quote(part)
                    let command = "if [ -d /Applications ]; then ls /Applications ~/Applications 2>/dev/null\(filter); command -v brew >/dev/null && brew list -1 2>/dev/null\(filter); "
                        + "elif command -v apk >/dev/null; then echo Installed:; apk info 2>/dev/null\(filter) | sort | head -80; \(part.isEmpty ? "" : "echo Available:; apk search -- " + ShellWords.quote(part) + " 2>/dev/null | head -40; ")"
                        + "elif command -v dpkg-query >/dev/null; then dpkg-query -W -f '${Package}\\n'\(filter) | head -120; elif command -v rpm >/dev/null; then rpm -qa --qf '%{NAME}\\n'\(filter) | sort | head -120; elif command -v pacman >/dev/null; then pacman -Qq\(filter) | head -120; fi; "
                        + "ls /usr/share/applications 2>/dev/null | sed -n 's/\\.desktop$/ (has a window)/p'\(filter) | head -60; true"
                    return ComputerTools.seen(ComputerTools.cut(try await quiet(command,session,agent)),session)
                }
            },
            ComputerTools.tool("application_install","Install a package with the computer's own package manager.",[name,which],say("Installing a program")) { input in
                let words = try (input["name"] ?? "").split(separator:" ").map { try safe(String($0)) }.map(ShellWords.quote).joined(separator:" ")
                guard !words.isEmpty else { throw AgentProblem("Give the name of a package.") }
                return try await work.act(agent,input["computer"],needs:.packages,tool:"application_install",line:say("Installing a program"),effect:.changes,detail:say("Install %@",input["name"] ?? "")) { session,_ in
                    if let agent = (session.link as? LinuxLink)?.agent {
                        let done = try await work.track { try await agent.call("package.add",["names":.list((input["name"] ?? "").split(separator:" ").map { .text(String($0)) })],seconds:900) }
                        return AgentOutcome(text:"Installed: " + (done["steps"].items.isEmpty ? "it was already there." : done["steps"].items.prefix(40).map { "\($0["name"].string) \($0["version"].string)" }.joined(separator:", ")))
                    }
                    let root = "S=; [ \"$(id -u)\" = 0 ] || S='sudo -n'; "
                    let command = root + "if command -v apk >/dev/null; then $S apk add \(words) || { $S apk update && $S apk add \(words); }; elif command -v brew >/dev/null; then brew install \(words); elif command -v apt-get >/dev/null; then DEBIAN_FRONTEND=noninteractive $S apt-get install -y \(words); elif command -v dnf >/dev/null; then $S dnf install -y \(words); elif command -v pacman >/dev/null; then $S pacman -S --noconfirm \(words); else echo 'No package manager was found.' >&2; exit 1; fi"
                    return ComputerTools.seen(Self.words(try await run(command,session,agent,seconds:900,shown:"install " + (input["name"] ?? "")),session),session)
                }
            },
            ComputerTools.tool("application_launch","Start a program that has a window. Look at the screen afterwards.",[name,.init("open",.text,"a file or address to open with it"),which],say("Opening a program")) { input in
                let name = try safe(input["name"]), file = input["open"].map { " " + ShellWords.quote($0) } ?? ""
                return try await work.act(agent,input["computer"],needs:.terminal,tool:"application_launch",line:say("Opening a program"),effect:.changes,detail:say("Open %@",name)) { session,_ in
                    if session.link is LinuxLink { _ = try await session.show() }
                    let quoted = ShellWords.quote(name)
                    let command = "if [ \"$(uname)\" = Darwin ]; then open -a \(quoted)\(file); else [ -n \"$DISPLAY\" ] || export DISPLAY=:0; if [ -f /usr/share/applications/\(quoted).desktop ] && command -v gtk-launch >/dev/null; then nohup gtk-launch \(quoted)\(file) >/dev/null 2>&1 & else command -v \(quoted) >/dev/null || { echo 'There is no such program.' >&2; exit 1; }; nohup \(quoted)\(file) >/dev/null 2>&1 & fi; sleep 1; fi"
                    _ = try await quiet(command,session,agent)
                    return AgentOutcome(text:"\(name) was started. " + (session.screen == nil ? "This connection shows no screen." : "Use computer_observe to see it."))
                }
            },
            ComputerTools.tool("application_close","Ask a program to quit.",[name,which],say("Closing a program")) { input in
                let name = try safe(input["name"])
                return try await work.act(agent,input["computer"],needs:.terminal,tool:"application_close",line:say("Closing a program"),effect:.changes,detail:say("Close %@",name)) { session,_ in
                    let quoted = ShellWords.quote(name)
                    _ = try await quiet("if [ \"$(uname)\" = Darwin ]; then osascript -e " + ShellWords.quote("tell application \"\(name)\" to quit") + "; else pkill -x -- \(quoted) || killall -- \(quoted); fi",session,agent)
                    return AgentOutcome(text:"\(name) was asked to quit.")
                }
            }
        ]
    }
    private static func processes(_ agent:String) -> [AgentTool] {
        let work = ComputerAgent.shared, which = ComputerTools.which, pid = AgentTool.Field("pid",.number,"its number",needed:true)
        func number(_ input:AgentArguments) throws -> Int { guard let pid = input.number("pid"), pid > 1, pid < 100_000_000 else { throw AgentProblem("Give the number of a process.") }; return Int(pid) }
        return [
            ComputerTools.tool("process_list","What is running, the busiest first.",[.init("search",.text,"part of a name"),which],say("Looking at what is running")) { input in
                let part = try input["search"].map(safe) ?? ""
                return try await work.act(agent,input["computer"],needs:.processes,tool:"process_list",line:say("Looking at what is running"),effect:.looks,detail:part) { session,_ in
                    let filter = part.isEmpty ? "" : " | grep -i -- " + ShellWords.quote(part)
                    return ComputerTools.seen(ComputerTools.cut(try await quiet("(ps -Ao pid,user,pcpu,pmem,etime,args -r 2>/dev/null || ps -eo pid,user,pcpu,pmem,etime,args --sort=-pcpu 2>/dev/null || ps -o pid,user,time,args)\(filter) | cut -c1-160 | head -40",session,agent)),session)
                }
            },
            ComputerTools.tool("process_inspect","One process in detail: its parent, folder, memory and open files.",[pid,which],say("Looking at a program")) { input in
                let pid = try number(input)
                return try await work.act(agent,input["computer"],needs:.processes,tool:"process_inspect",line:say("Looking at a program"),effect:.looks,detail:"\(pid)") { session,_ in
                    ComputerTools.seen(ComputerTools.cut(try await quiet("if [ -r /proc/\(pid)/status ]; then tr '\\0' ' ' < /proc/\(pid)/cmdline; echo; head -20 /proc/\(pid)/status; ls -l /proc/\(pid)/cwd /proc/\(pid)/exe 2>/dev/null; else ps -p \(pid) -o pid,ppid,user,etime,rss,args; fi; command -v lsof >/dev/null && lsof -p \(pid) 2>/dev/null | head -20; true",session,agent)),session)
                }
            },
            ComputerTools.tool("process_terminate","End a process.",[pid,.init("force",.flag,"end it at once, without letting it finish"),which],say("Ending a program")) { input in
                let pid = try number(input), force = input.flag("force")
                return try await work.act(agent,input["computer"],needs:.processes,tool:"process_terminate",line:say("Ending a program"),effect:.destroys,detail:say("End process %@",String(pid))) { session,_ in
                    let left = try await quiet("kill \(force ? "-9 " : "")\(pid) || exit 1; n=0; while kill -0 \(pid) 2>/dev/null && [ $n -lt 20 ]; do sleep 0.2; n=$((n+1)); done; kill -0 \(pid) 2>/dev/null && echo alive; true",session,agent)
                    return AgentOutcome(text:left.contains("alive") ? "It is still running. Try force." : "Process \(pid) has ended.")
                }
            }
        ]
    }
}

/// Keys as a terminal sends them.
enum TerminalKeys {
    static func bytes(_ name:String,application:Bool = false) -> Data? {
        let name = name.lowercased().replacingOccurrences(of:"-",with:"+")
        let arrow = application ? "\u{1b}O" : "\u{1b}["
        let fixed:[String:String] = ["enter":"\r","return":"\r","tab":"\t","escape":"\u{1b}","esc":"\u{1b}","backspace":"\u{7f}","space":" ","up":arrow + "A","down":arrow + "B","right":arrow + "C","left":arrow + "D","home":arrow + "H","end":arrow + "F","pageup":"\u{1b}[5~","pagedown":"\u{1b}[6~","insert":"\u{1b}[2~","delete":"\u{1b}[3~","shift+tab":"\u{1b}[Z",
                                     "f1":"\u{1b}OP","f2":"\u{1b}OQ","f3":"\u{1b}OR","f4":"\u{1b}OS","f5":"\u{1b}[15~","f6":"\u{1b}[17~","f7":"\u{1b}[18~","f8":"\u{1b}[19~","f9":"\u{1b}[20~","f10":"\u{1b}[21~","f11":"\u{1b}[23~","f12":"\u{1b}[24~"]
        if let text = fixed[name] { return Data(text.utf8) }
        if name.hasPrefix("ctrl+") || name.hasPrefix("control+"), let letter = name.split(separator:"+").last?.unicodeScalars.first, name.split(separator:"+").last?.count == 1 {
            if letter == " " || letter == "@" { return Data([0]) }
            guard (0x40...0x7f).contains(letter.value) else { return nil }
            return Data([UInt8(letter.value & 0x1f)])
        }
        if name.hasPrefix("alt+"), let rest = bytes(String(name.dropFirst(4))) ?? (name.count == 5 ? Data(name.suffix(1).utf8) : nil) { return Data([0x1b]) + rest }
        return name.count == 1 ? Data(name.utf8) : nil
    }
}
