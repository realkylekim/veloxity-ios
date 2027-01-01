import Foundation

/// The browser as tools. Each one checks what it may do, does it, and reports how the page is afterwards.
enum BrowserTools {
    static func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.web) : L10n.filled(key,table:.web,values) }
    private typealias Field = AgentTool.Field
    private static let ref = Field("ref",.text,"the ref of an element from browser_snapshot, such as e12"), label = Field("text",.text,"words on the element, when there is no ref")
    private static func outcome(_ text:String) -> AgentOutcome { AgentOutcome(text:text,foreign:true) }
    @MainActor private static var browser:BrowserAgent { .shared }

    /// Opens what a search offered, or an address, and reads it.
    @MainActor static func read(_ desk:EvidenceDesk,_ input:AgentArguments,room:Int = 6400) async throws -> AgentOutcome {
        let about = input["about"] ?? desk.question
        var page:BrowserPage?
        if let id = input["id"] ?? input["ref"].flatMap({ desk.option($0) == nil ? nil : $0 }) {
            guard let (result,from) = desk.option(id)?.result else { throw AgentProblem("There is no result \(id).") }
            page = try await browser.follow(result,from:from,front:true)
        } else if let url = input["url"] { page = try await browser.open(url) }
        guard let page = page ?? browser.current else { throw AgentProblem("No page is open.") }
        return try await digest(try await browser.read(page),desk,about,room:room)
    }
    @MainActor static func digest(_ reading:PageReading,_ desk:EvidenceDesk,_ about:String,room:Int) async throws -> AgentOutcome {
        let brief = await Passages.brief(reading.parts,for:about,room:room,cache:desk.retrieval)
        let source = desk.keep(reading,passage:brief.best)
        var text = EvidenceDesk.head(source) + (reading.author.isEmpty ? "" : ", by " + reading.author) + "\n" + brief.text
        if !reading.more.isEmpty { text += "\nMore of it: " + reading.more.map { "[\($0.ref)] \($0.name)" }.joined(separator:", ") }
        let links = await Passages.rank(reading.links.map(\.name),for:about,most:6,cache:desk.retrieval).filter { $0.score > 0.5 }
        if !links.isEmpty { text += "\nLinks on it: " + links.map { "[\(reading.links[$0.index].ref)] \($0.text)" }.joined(separator:", ") }
        return AgentOutcome(text:text,cites:[source],foreign:true)
    }
    @MainActor static func search(_ desk:EvidenceDesk,_ words:String,front:Bool = true,own:Bool = false) async throws -> String {
        let (page,results) = try await browser.search(words,front:front,own:own)
        guard !results.isEmpty else { throw AgentProblem("The search found nothing. Use other words.") }
        // The source itself is worth more than a page about it.
        return "Results for “\(words)”. Read the best before you answer; these lines are not a source.\n" + results.map { "[\(desk.offer($0,on:page))] \($0.title) — \($0.host): \($0.text)" }.joined(separator:"\n")
    }

    static func all(_ desk:EvidenceDesk,interactive:Bool,minimum:Int = 0) -> [AgentTool] {
        let web = "web"
        func tool(_ name:String,_ about:String,_ fields:[AgentTool.Field],_ progress:String,sends:@escaping @Sendable (AgentArguments)->String? = { _ in nil },run:@escaping @Sendable (AgentArguments) async throws -> AgentOutcome) -> AgentTool {
            AgentTool(name:name,about:about,fields:fields,source:web,progress:progress,sends:sends,run:run)
        }
        let description = minimum > 0 ? "Search the web and academic papers in parallel. Opens and reads at least \(minimum) sources when available. Use other words if coverage is short." : "Search the web with a real search engine, for anything recent, for sale, or not in an encyclopedia. Then open the best results with browser_read. Search again with other words when it is not enough."
        var search = tool("browser_search",description,[.init("query",.text,"words to search for, without private details",needed:true)],say("Searching the web"),sends:{ $0["query"] }) { input in
            guard let words = input["query"] else { throw AgentProblem("Give words to search for.") }
            if minimum > 0 { return try await ResearchTools.gather([words],desk:desk,web:true,books:false,each:minimum,minimum:minimum) }
            return outcome(try await Self.search(desk,words))
        }
        search.leads = true
        var read = tool("browser_read","Read the text of a page with its date and author. Give the id of a search result, or an address, or nothing for the page that is open. Only what was read this way may be cited, with its number.",[.init("id",.text,"a search result, such as r2"),.init("url",.text,"an address"),.init("about",.text,"what to look for in it")],say("Reading a page"),sends:{ $0["url"] }) { input in try await Self.read(desk,input) }
        read.reads = true
        var tools = [
            search,read,
            tool("browser_open","Open a web address and see what is on the page.",[.init("url",.text,"the address",needed:true),.init("new_tab",.flag,"keep the current page open")],say("Opening a page"),sends:{ $0["url"] }) { input in _ = try await browser.open(input["url"]!,newTab:input.flag("new_tab")); return outcome(try await browser.snapshot()) },
            tool("browser_snapshot","See the page as a list of its elements with refs, what is open and how far it is scrolled. Refs from an older snapshot may be gone.",[.init("most",.number,"how many elements, 60 unless given")],say("Looking at the page")) { input in outcome(try await browser.snapshot(Int(input.number("most") ?? 60))) },
            tool("browser_screenshot","See what is drawn on the page as words with their places, for maps, charts, canvases and pictures of text.",[],say("Looking at the page")) { _ in outcome(try await browser.look()) },
            tool("browser_click","Press an element. The answer tells what changed.",[ref,label,.init("x",.number,"place from browser_screenshot, only without a ref"),.init("y",.number,"place from browser_screenshot")],say("Pressing")) { input in
                let point = input.number("x").flatMap { x in input.number("y").map { CGPoint(x:x,y:$0) } }
                guard point != nil || input["ref"] != nil || input["text"] != nil else { throw AgentProblem("Give a ref, or the words on the element.") }
                return outcome(try await browser.click(ref:input["ref"] ?? "",text:input["text"] ?? "",at:input["ref"] == nil && input["text"] == nil ? point : nil))
            },
            tool("browser_type","Type into a field, in place of what is in it.",[ref,label,.init("value",.text,"what to type",needed:true),.init("enter",.flag,"press Enter after it")],say("Typing"),sends:{ $0["value"] }) { input in outcome(try await browser.type(input["value"]!,ref:input["ref"] ?? "",label:input["text"] ?? "",enter:input.flag("enter"))) },
            tool("browser_press","Press a key on the page.",[.init("key",.choice(["Enter","Escape","Tab","ArrowDown","ArrowUp","ArrowLeft","ArrowRight","PageDown","PageUp"]),"the key",needed:true)],say("Pressing a key")) { input in outcome(try await browser.press(input["key"]!)) },
            tool("browser_scroll","Scroll the page, or bring an element into view. More may load further down.",[.init("way",.choice(["down","up","top","bottom"]),"where to"),ref],say("Scrolling")) { input in outcome(try await browser.scroll(input["way"] ?? "down",ref:input["ref"] ?? "")) },
            tool("browser_select","Choose an entry of a menu.",[ref,label,.init("option",.text,"the entry",needed:true)],say("Choosing")) { input in outcome(try await browser.select(input["option"]!,ref:input["ref"] ?? "",label:input["text"] ?? "")) },
            tool("browser_find","Find words or elements on the page and get their refs.",[.init("text",.text,"what to find",needed:true)],say("Looking on the page")) { input in outcome(try await browser.find(input["text"]!)) },
            tool("browser_wait","Wait until words appear, or until the page has finished loading.",[.init("text",.text,"words to wait for"),.init("seconds",.number,"at most, 10 unless given")],say("Waiting for the page")) { input in outcome(try await browser.wait(input["text"] ?? "",seconds:input.number("seconds") ?? 10)) },
            tool("browser_back","Go back one page.",[],say("Going back")) { _ in _ = try await browser.back(); return outcome(try await browser.snapshot(40)) },
            tool("browser_forward","Go forward one page.",[],say("Going forward")) { _ in _ = try await browser.forward(); return outcome(try await browser.snapshot(40)) },
            tool("browser_reload","Load the page again.",[],say("Loading the page again")) { _ in _ = try await browser.reload(); return outcome(try await browser.snapshot(40)) },
            tool("browser_new_tab","Open another tab, with an address when there is one.",[.init("url",.text,"the address")],say("Opening a tab"),sends:{ $0["url"] }) { input in
                if let url = input["url"] { _ = try await browser.open(url,newTab:true); return outcome(try await browser.snapshot(40)) }
                await browser.begin(for:browser.agent); try await browser.enter(say("A new tab")); _ = try await browser.tab(); return outcome(await browser.list())
            },
            tool("browser_switch_tab","Go to another open tab.",[.init("tab",.number,"its number",needed:true)],say("Changing tabs")) { input in try await browser.pick(Int(input.number("tab") ?? 0)); return outcome(try await browser.snapshot(40)) },
            tool("browser_close_tab","Close a tab.",[.init("tab",.number,"its number, or none for the current one")],say("Closing a tab")) { input in try await browser.close(input.number("tab").map { Int($0) }); return outcome(await browser.list()) },
            tool("browser_extract","Collect the tables, lists of facts and published data of a page in a structured form.",[.init("fields",.texts,"names of details to look for")],say("Collecting details")) { input in outcome(try await browser.extract(input.texts("fields"))) },
            tool("browser_download","Save a file for the person, only when they asked for it. They are asked first.",[.init("url",.text,"address of the file"),ref],say("Downloading"),sends:{ $0["url"] }) { input in
                let file = try await browser.download(input["url"] ?? "",ref:input["ref"] ?? "")
                return AgentOutcome(text:"Saved as \(file.lastPathComponent).",act:TurnAct(source:"web",icon:"arrow.down.doc",title:say("Downloaded"),lines:[.init(text:file.lastPathComponent,detail:say("Saved in Files, in the Veloxity folder"))]),foreign:true)
            },
            tool("browser_stop","Stop browsing and close everything that is loading.",[],say("Stopping")) { _ in await browser.stop(); return AgentOutcome(text:"Stopped.") }
        ]
        if !interactive { tools.removeAll { ["browser_type","browser_select","browser_press"].contains($0.name) } }
        return tools
    }
}
