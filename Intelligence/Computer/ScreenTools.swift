import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The screen of a computer: what is on it, the pointer and the keyboard. Every action says what came of it.
@MainActor enum ScreenTools {
    private static func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.computer) : L10n.filled(key,table:.computer,values) }
    private static func row(_ word:ScreenEyes.Word) -> String { "[\(word.id)] \(Int(word.middle.x)),\(Int(word.middle.y)) \(word.text)" }

    /// Where one window lies. In a view of single windows its content is known here, otherwise the desktop is asked.
    private static func frame(_ input:AgentArguments,_ session:ComputerSession) async throws -> CGRect? {
        guard let number = input.number("window") else { return nil }
        let screen = try await session.show()
        if let seam = screen as? SeamScreen, let one = seam.windows.first(where:{ $0.id == UInt32(clamping:Int(number)) }) {
            if one.hidden { throw AgentProblem("That window is put away. Show it first with window_arrange.") }
            seam.act("show",one.id); try await Task.sleep(for:.milliseconds(250)); return one.frame
        }
        guard let inside = (session.link as? LinuxLink)?.agent else { throw AgentProblem("Single windows are only known on the Linux on this device.") }
        guard let one = try await inside.call("window.list").items.first(where:{ $0["id"].double == number }) else { throw AgentProblem("There is no such window. system_look with windows lists them.") }
        _ = try await inside.call("window.show",["id":.number(number)]); try await Task.sleep(for:.milliseconds(250))
        return CGRect(x:one["x"].double,y:one["y"].double,width:one["width"].double,height:one["height"].double)
    }
    private static func observe(_ session:ComputerSession,all:Bool,in area:CGRect? = nil) async throws -> String {
        let screen = try await session.show()
        await screen.news.settle(most:.seconds(all ? 3 : 2))
        guard let eyes = session.eyes else { throw ComputerFault.lost }
        let view = await eyes.look()
        if let area {
            let words = view.words.filter { area.contains($0.middle) }
            return "The window lies at \(Int(area.minX)),\(Int(area.minY)) and is \(Int(area.width))x\(Int(area.height)). Everything readable in it, as [number] x,y of its middle, and the text:\n" + (words.isEmpty ? "No words can be read." : words.prefix(220).map(row).joined(separator:"\n"))
        }
        if all { return "Screen \(Int(view.size.width))x\(Int(view.size.height)). Everything readable, as [number] x,y of its middle, and the text:\n" + (view.words.isEmpty ? "No words can be read." : view.words.prefix(220).map(row).joined(separator:"\n")) + (session.pointer.map { "\nThe pointer is at \(Int($0.x)),\(Int($0.y))." } ?? "") }
        var parts = [String]()
        if !view.fresh.isEmpty { parts.append("New on the screen:\n" + view.fresh.prefix(70).map(row).joined(separator:"\n") + (view.fresh.count > 70 ? "\n… \(view.fresh.count - 70) more, see computer_observe" : "")) }
        if !view.gone.isEmpty { parts.append("No longer there: " + view.gone.prefix(24).joined(separator:" | ")) }
        return parts.isEmpty ? "" : parts.joined(separator:"\n")
    }
    /// Does something and compares the screen before and after.
    private static func act(_ session:ComputerSession,_ body:(any ComputerScreen) async throws -> Void) async throws -> AgentOutcome {
        let screen = try await session.show()
        guard let eyes = session.eyes else { throw ComputerFault.lost }
        // Whatever moved on its own until now is not the effect of this.
        _ = await eyes.look()
        let before = ScreenEyes.glance(screen)
        try await body(screen)
        try await Task.sleep(for:.milliseconds(180))
        let changes = try await observe(session,all:false), share = ScreenEyes.difference(before,ScreenEyes.glance(screen))
        let words = changes.isEmpty ? (share == 0 ? "Nothing on the screen changed. It may have missed, or the program needs longer." : "\(max(1,Int(share * 100)))% of the picture changed, but no words.") : changes
        return ComputerTools.seen("Done. " + words,session)
    }
    /// A number from the last look, words on the screen, or a place.
    private static func place(_ input:AgentArguments,_ session:ComputerSession,_ x:String = "x",_ y:String = "y",_ item:String = "item") async throws -> CGPoint {
        let screen = try await session.show(), size = screen.size
        if let name = input[item] {
            guard let eyes = session.eyes else { throw ComputerFault.lost }
            if let number = Int(name.trimmingCharacters(in:CharacterSet(charactersIn:"[] "))), let word = await eyes.word(number) { return word.middle }
            let hits = await eyes.find(name)
            guard let first = hits.first else { throw AgentProblem("\"\(name.prefix(60))\" is not on the screen. Look with computer_observe.") }
            if hits.count > 1, hits[1].text.lowercased() == first.text.lowercased() { throw AgentProblem("That is there more than once. Give the number: " + hits.prefix(8).map(row).joined(separator:" ; ")) }
            return first.middle
        }
        guard let left = input.number(x), let top = input.number(y) else { throw AgentProblem("Give an item number from computer_observe, or \(x) and \(y).") }
        guard left >= 0, top >= 0, left < size.width, top < size.height else { throw AgentProblem("That is outside the screen of \(Int(size.width))x\(Int(size.height)).") }
        return CGPoint(x:left,y:top)
    }
    /// The pointer travels there, as a hand would move it, and the person can follow it.
    private static func glide(_ to:CGPoint,_ session:ComputerSession,_ screen:any ComputerScreen,_ buttons:ScreenButtons = []) async throws {
        let from = session.pointer ?? CGPoint(x:screen.size.width / 2,y:screen.size.height / 2), far = hypot(to.x - from.x,to.y - from.y), count = max(1,min(14,Int(far / 40)))
        session.pointer = to
        for step in 1...count {
            let t = Double(step) / Double(count), eased = 1 - pow(1 - t,3)
            screen.point(CGPoint(x:from.x + (to.x - from.x) * eased,y:from.y + (to.y - from.y) * eased),buttons)
            try await Task.sleep(for:.milliseconds(16))
        }
    }
    private static func click(_ input:AgentArguments,_ session:ComputerSession,_ button:ScreenButtons,_ times:Int) async throws -> AgentOutcome {
        let at = try await place(input,session)
        var held = [ScreenKey]()
        if let text = input["hold"] {
            guard let keys = ScreenKey.combination(text) else { throw AgentProblem("There is no key called \(text.prefix(30)).") }
            held = keys
        }
        return try await act(session) { screen in
            try await glide(at,session,screen)
            for key in held { screen.key(key,down:true) }
            defer { screen.point(at,[]); for key in held.reversed() { screen.key(key,down:false) } }
            for _ in 0..<times { screen.point(at,button); try await Task.sleep(for:.milliseconds(45)); screen.point(at,[]); try await Task.sleep(for:.milliseconds(70)) }
            session.presses += 1
        }
    }

    static func all(_ agent:String) -> [AgentTool] {
        let work = ComputerAgent.shared, which = ComputerTools.which
        let spot = [AgentTool.Field("item",.text,"a number from computer_observe, or the words on it"),.init("x",.number,"or a place"),.init("y",.number,"")], hold = AgentTool.Field("hold",.text,"keys to hold, such as ctrl")
        let window = AgentTool.Field("window",.number,"only this window, by its number from system_look with windows")
        let effect = AgentTool.Field("effect",.choice(["looks","changes","sends","destroys"]),"what it leads to at worst: moves around, changes something, sends, buys or posts something, or deletes or alters the system",needed:true)
        func tool(_ name:String,_ about:String,_ fields:[AgentTool.Field],_ line:String,_ usual:ShellWords.Effect? = nil,detail:@escaping @MainActor @Sendable (AgentArguments)->String = { _ in "" },_ run:@escaping @MainActor @Sendable (AgentArguments,ComputerSession) async throws -> AgentOutcome) -> AgentTool {
            ComputerTools.tool(name,about,fields + (usual == nil ? [effect] : []) + [which],line) { input in
                try await work.act(agent,input["computer"],needs:.screen,tool:name,line:line,effect:usual ?? ShellWords.Effect(word:input["effect"]) ?? .changes,detail:detail(input)) { session,_ in try await run(input,session) }
            }
        }
        let target:@MainActor @Sendable (AgentArguments)->String = { input in input["item"] ?? [input["x"],input["y"]].compactMap { $0 }.joined(separator:", ") }
        return [
            tool("computer_observe","Look at the screen of a computer. Gives everything readable with a number and a place. After an action only what changed is told, so look again when unsure.",[window],say("Looking at the screen"),.looks) { input,session in ComputerTools.seen(try await observe(session,all:true,in:try await frame(input,session)),session) },
            tool("computer_screenshot","Take a picture of the screen, or a part of it, and put it into the conversation for the person.",[window,.init("x",.number,"left edge of a part"),.init("y",.number,"top edge"),.init("width",.number,""),.init("height",.number,"")],say("Taking a picture of the screen"),.looks) { input,session in
                let screen = try await session.show()
                await screen.news.settle(most:.seconds(2))
                let single = try await frame(input,session)
                let part = single ?? input.number("width").flatMap { width in input.number("height").map { CGRect(x:input.number("x") ?? 0,y:input.number("y") ?? 0,width:width,height:$0) } }
                guard let image = screen.shot(part) else { throw AgentProblem("That part is outside the screen.") }
                let file = ComputerShare.place(say("Screen") + " " + AgentClock.text(Date()).suffix(5).replacingOccurrences(of:":",with:"-") + ".png")
                guard let target = CGImageDestinationCreateWithURL(file as CFURL,UTType.png.identifier as CFString,1,nil) else { throw AgentProblem("The picture could not be saved.") }
                CGImageDestinationAddImage(target,image,nil)
                guard CGImageDestinationFinalize(target) else { throw AgentProblem("The picture could not be saved.") }
                let size = Int64((try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0)
                return AgentOutcome(text:"The person sees the picture, \(image.width)x\(image.height). Use computer_observe to read the screen yourself.",act:FileTools.card(file,size))
            },
            tool("computer_click","Click on the screen.",spot + [hold],say("Clicking"),detail:target) { try await click($0,$1,.left,1) },
            tool("computer_double_click","Double-click on the screen, to open icons.",spot + [hold],say("Clicking"),detail:target) { try await click($0,$1,.left,2) },
            tool("computer_right_click","Right-click on the screen, for a menu.",spot + [hold],say("Clicking"),.looks,detail:target) { try await click($0,$1,.right,1) },
            tool("computer_drag","Press at one place, move, and let go at another.",spot + [.init("to_item",.text,"where to let go"),.init("to_x",.number,"or a place"),.init("to_y",.number,"")],say("Dragging"),detail:target) { input,session in
                let from = try await place(input,session), to = try await place(input,session,"to_x","to_y","to_item")
                return try await act(session) { screen in
                    try await glide(from,session,screen)
                    screen.point(from,.left)
                    defer { screen.point(to,[]) }
                    try await Task.sleep(for:.milliseconds(120))
                    try await glide(to,session,screen,.left)
                    try await Task.sleep(for:.milliseconds(120))
                    session.presses += 1
                }
            },
            tool("computer_scroll","Turn the wheel over a place.",[.init("down",.number,"steps down, negative for up",needed:true),.init("across",.number,"steps to the right")] + spot,say("Scrolling"),.looks) { input,session in
                let size = try await session.show().size
                let at = input["item"] == nil && input["x"] == nil ? session.pointer ?? CGPoint(x:size.width / 2,y:size.height / 2) : try await place(input,session)
                return try await act(session) { screen in
                    try await glide(at,session,screen)
                    screen.wheel(at,across:Int(max(-40,min(40,input.number("across") ?? 0))),down:Int(max(-40,min(40,input.number("down") ?? 0))))
                }
            },
            tool("computer_type","Type text where the cursor is. Click the field first.",[.init("text",.text,"the text"),.init("enter",.flag,"press Enter after it"),.init("password",.flag,"type the saved password of this computer; you never see it")],say("Typing"),detail:{ $0.flag("password") ? say("The saved password") : $0.raw["text"] as? String ?? "" }) { input,session in
                var text = input.raw["text"] as? String ?? ""
                if input.flag("password") {
                    guard let computer = ComputerBook.shared[session.id] else { throw ComputerFault.lost }
                    text = ComputerVault.load(computer.id).password
                    guard !text.isEmpty else { throw AgentProblem("No password is saved for this computer.") }
                    try await work.confirm(AgentPreview(title:say("Type the saved password on %@?",computer.name),lines:[.init(icon:"key",text:computer.name,detail:say("The model does not see it."))],confirm:say("Type it")))
                }
                guard !text.isEmpty || input.flag("enter") else { throw AgentProblem("Give some text.") }
                guard text.count <= 4000 else { throw AgentProblem("That is too long to type. Write it to a file instead.") }
                return try await act(session) { screen in
                    for letter in text { try Task.checkCancellation(); screen.letter(letter); try await Task.sleep(for:.milliseconds(text.count > 300 ? 4 : 14)) }
                    if input.flag("enter") { screen.letter("\n") }
                }
            },
            tool("computer_key_press","Press a key or a combination, such as enter, ctrl+s, alt+tab, cmd+space.",[.init("keys",.text,"the keys",needed:true),.init("times",.number,"how often")],say("Pressing keys"),detail:{ $0["keys"] ?? "" }) { input,session in
                guard let keys = ScreenKey.combination(input["keys"] ?? "") else { throw AgentProblem("There is no key called \((input["keys"] ?? "").prefix(40)).") }
                return try await act(session) { screen in
                    for _ in 0..<max(1,min(50,Int(input.number("times") ?? 1))) {
                        for key in keys { screen.key(key,down:true); try await Task.sleep(for:.milliseconds(18)) }
                        for key in keys.reversed() { screen.key(key,down:false) }
                        try await Task.sleep(for:.milliseconds(30))
                    }
                }
            },
            ComputerTools.tool("computer_close_screen","Close the desktop of the Linux on this device and go on with the terminal only. Saves much power.",[which],say("Closing the desktop")) { input in
                let computer = try work.pick(input["computer"],for:agent,needs:.screen)
                await work.session(computer.id)?.hide()
                return AgentOutcome(text:"The desktop is closed. The terminal goes on.")
            }
        ]
    }
}
