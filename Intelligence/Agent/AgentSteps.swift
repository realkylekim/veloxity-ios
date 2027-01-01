import Foundation
import NaturalLanguage

/// Tool use for models that run on the phone. A small model fills in one short form well and a page of tool descriptions
/// badly, so it is asked one small question at a time: what kind of help the message needs, which tool, and then the
/// fields of that tool alone. Every result still comes from the same tools and passes the same checks.
struct AgentSteps:Sendable {
    /// Instruction, prompt, most tokens, and what ends it. Always the likeliest answer, never a creative one.
    typealias Ask = @Sendable (_ instruction:String,_ prompt:String,_ limit:Int,_ stops:[String]) async throws -> String
    enum Need:String,CaseIterable { case talk, own, fact, web, computer }
    struct Step:Sendable { let tool:String, arguments:AgentArguments, result:String }

    let session:AgentSession
    let request:String
    /// The last few lines of the conversation, so "move it to Monday" has something to stand on.
    let before:[String]
    let ask:Ask

    /// What was done, and whether the message asked for something only the web has.
    func run() async throws -> (steps:[Step],live:Bool) {
        let need = try await kind()
        return (try await steps(need),need == .web)
    }
    private func steps(_ kind:Need) async throws -> [Step] {
        var need = kind
        let tools = Dictionary(grouping:session.few,by:Self.need)
        // Without a library an open question goes to the web, and the other way round.
        if need == .fact, tools[.fact] == nil { need = .web }
        if need == .web, tools[.web] == nil { need = tools[.fact] == nil ? .talk : .fact }
        guard need != .talk, let mine = tools[need], !mine.isEmpty else { return [] }
        guard need != .own else { return try await act(mine) }
        guard need != .computer else { return try await act(mine,most:10) }
        guard let lead = mine.first(where:{ $0.leads }) else { return [] }
        var steps = try await look(lead,mine)
        // The offline library may not have it. Then the web is asked, when that is allowed.
        if need == .fact, let web = tools[.web], let search = web.first(where:{ $0.leads }), try await !enough(steps) { steps += try await look(search,web) }
        return steps
    }

    static func need(_ tool:AgentTool) -> Need { switch tool.source { case "web": .web; case "knowledge": .fact; case "computer": .computer; default: .own } }

    // MARK: Which kind of help

    static let sorting = """
    Sort a message by what is needed to answer it. Reply with one word.
    talk: nothing needs looking up. Greetings, feelings, opinions, advice, translation, sums, writing.
    own: the person's own calendar, reminders, plans, photos, contacts, music, home or notes, to read or change them.
    fact: a fact an encyclopedia has. Who, what, when, where, how something works, medicine, history, science, places.
    web: anything recent or for sale, prices, news, results, weather, comparing products, or a site to open or use.
    """ + [("good evening","talk"),("translate this into French","talk"),("write me a short poem","talk"),("I had a bad day at work","talk"),("what is 12 times 9","talk"),
           ("move my 3 o'clock to Monday","own"),("what is on my list","own"),("put on some music","own"),("when was my last trip","own"),
           ("who painted the Mona Lisa","fact"),("黑洞是怎麼形成的","fact"),("can I take these two pills together","fact"),
           ("who won yesterday","web"),("明天會颳風嗎","web"),("幫我比較兩款耳機","web"),("go to example.com and find their address","web")]
        .map { "\nMessage: \"\($0.0)\"\nNeeds: \($0.1)" }.joined()

    /// Only there when the person has a computer for it.
    static let working = "\ncomputer: running a program, script or command, making or changing a file, a server, a real calculation with data, or anything on a computer." + [("write a python script that renames my photos and run it","computer"),("幫我把這份資料做成 CSV 檔","computer"),("is my server still up","computer")].map { "\nMessage: \"\($0.0)\"\nNeeds: \($0.1)" }.joined()

    private func kind() async throws -> Need {
        let said = String(request.prefix(600)).replacingOccurrences(of:"\n",with:" ")
        let works = session.tools.contains { $0.source == "computer" }
        let word = try await ask(works ? Self.sorting.replacingOccurrences(of:"\nMessage: \"good evening\"",with:Self.working + "\nMessage: \"good evening\"") : Self.sorting,"Message: \"\(said)\"\nNeeds:",4,["\n"]).lowercased()
        return Need.allCases.first { word.contains($0.rawValue) } ?? .talk
    }

    // MARK: Looking something up

    /// Search, open what looks best, and stop as soon as the answer is there. The search is worded again when it finds nothing.
    private func look(_ search:AgentTool,_ tools:[AgentTool]) async throws -> [Step] {
        var steps:[Step] = []
        // An address in the message is where to go.
        if search.source == "web", let open = tools.first(where:{ $0.name == "browser_open" }), let place = Self.address(request) {
            steps.append(await call(open,["url":place]))
            if let read = tools.first(where:{ $0.name == "browser_read" }) { steps.append(await call(read,["about":request])) }
            return steps
        }
        var tried:[String] = []
        for round in 0..<2 {
            try Task.checkCancellation()
            let words = try await query(tried,search.source == "web")
            guard !words.isEmpty, !tried.contains(words) else { break }
            tried.append(words)
            let found = await call(search,["query":words])
            steps.append(found)
            if Self.refused(found) { return steps }
            // At higher effort the browser tool opens several real pages in one pass.
            if session.minimumSources > 0, search.name == "browser_search" {
                if round == 0, try await enough([found]) { break }
                continue
            }
            guard let read = tools.first(where:{ $0.reads }), !Self.options(found.result).isEmpty else { if round == 0 { continue } else { break } }
            let offered = Self.options(found.result), picked = try await choose(offered)
            var got = [Step]()
            // When the best ones cannot be read, the next ones may.
            for (place,id) in (picked + offered.map(\.id).filter { !picked.contains($0) }).prefix(5).enumerated() {
                if place >= picked.count, got.contains(where:Self.held) {
                    if session.minimumSources == 0 { break }
                    if await ResearchGoal.count(session.cites) >= session.minimumSources { break }
                }
                try Task.checkCancellation()
                let step = await call(read,["id":id,"about":request])
                got.append(step)
                if Self.refused(step) { return steps + got }
            }
            steps += got
            // Reading something is not the same as finding the answer.
            if round == 0, try await enough(got) { break }
        }
        return steps
    }
    /// Reflects on what was read before going further.
    private func enough(_ steps:[Step]) async throws -> Bool {
        let read = steps.filter { $0.result.contains("Source [") }
        guard !read.isEmpty else { return false }
        if session.minimumSources > 0, await ResearchGoal.count(session.cites) < session.minimumSources { return false }
        let answer = try await ask("Does the text hold the answer to the question? Reply yes or no.","Question: \(request.prefix(400))\nText:\n\(read.map { String($0.result.prefix(2200)) }.joined(separator:"\n"))\nAnswer:",3,["\n"])
        return !answer.lowercased().contains("no")
    }
    private func query(_ tried:[String],_ web:Bool) async throws -> String {
        let rules = "Write what someone would type to look this up in \(web ? "a search engine" : "an encyclopedia"). Only the words to search for, in the language of the message, at most 8 words. Today is \(AgentClock.text(Date(),day:true))."
            + (tried.isEmpty ? "" : " These found nothing useful, so use other words: " + tried.joined(separator:"; "))
        let words = try await ask(rules,context + "Message: \"\(request.prefix(600))\"\nSearch:",32,["\n"])
        return words.trimmingCharacters(in:CharacterSet(charactersIn:" \"“”「」\n")).replacingOccurrences(of:"Search:",with:"")
    }
    /// The ids of a numbered list a search returned, with their titles.
    static func options(_ text:String) -> [(id:String,title:String)] {
        text.matches(of:/(?m)^\[([^\]\s]{1,24})\] (.+)$/).map { (String($0.1),String($0.2.prefix(180))) }
    }
    private func choose(_ options:[(id:String,title:String)]) async throws -> [String] {
        let listed = options.prefix(8)
        let list = listed.enumerated().map { "\($0.offset + 1). \($0.element.title)" }.joined(separator:"\n")
        let answer = try await ask("Pick the results that answer the message best. Prefer official sites and the source itself. Reply with at most two numbers, best first, and nothing else.","Message: \"\(request.prefix(400))\"\nResults:\n\(list)\nNumbers:",8,["\n"])
        let picked = answer.matches(of:/\d+/).compactMap { Int($0.0) }.filter { $0 > 0 && $0 <= listed.count }
        return (picked.isEmpty ? [1] : Array(picked.prefix(2))).map { listed[listed.startIndex + $0 - 1].id }
    }
    static func address(_ text:String) -> String? {
        guard let finder = try? NSDataDetector(types:NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let link = finder.firstMatch(in:text,range:NSRange(text.startIndex...,in:text))?.url
        return link.flatMap { ["http","https"].contains($0.scheme) ? $0.absoluteString : nil }
    }

    // MARK: Doing something

    private func act(_ tools:[AgentTool],most:Int = 4) async throws -> [Step] {
        var steps:[Step] = []
        for _ in 0..<most {
            try Task.checkCancellation()
            guard let tool = try await pick(tools,steps), let arguments = try await fill(tool,steps) else { break }
            // The same call again means there is nothing new to do.
            if steps.contains(where:{ $0.tool == tool.name && $0.arguments.json == arguments.json }) { break }
            let step = await call(tool,arguments.raw)
            steps.append(step)
            if tool.risk(arguments) > .read, await !session.fellShort { break }
            if await session.stuck || step.result.contains("said no") { break }
        }
        return steps
    }
    private func pick(_ tools:[AgentTool],_ steps:[Step]) async throws -> AgentTool? {
        let rules = "You decide which tool an assistant uses next. Reply with one name from the list and nothing else.\n"
            + tools.map { "- \($0.name): \($0.gist)" }.joined(separator:"\n") + "\n- none: what was done already answers the message."
        let name = try await ask(rules,context + "Message: \(request.prefix(800))\n\(done(steps))Name:",14,["\n"])
        return tools.filter { name.contains($0.name) }.max { $0.name.count < $1.name.count }
    }
    private func fill(_ tool:AgentTool,_ steps:[Step]) async throws -> AgentArguments? {
        guard !tool.fields.isEmpty else { return AgentArguments([:]) }
        let rules = """
        Fill in the form for one tool. Write one JSON object with only the fields that have a value.
        Take every value from the message or from what was done. When it is not said, leave the field out.
        Dates: yyyy-MM-dd HH:mm
        Tool \(tool.name): \(tool.about)
        """ + "\n" + tool.fields.map { "- " + $0.brief }.joined(separator:"\n")
        let written = try await ask(rules,"Now: \(AgentClock.text(Date())), \(AgentClock.days())\n\(Self.times(request))\(context)Message: \(request.prefix(1500))\n\(done(steps))JSON:",420,[])
        guard let start = written.firstIndex(of:"{"), var values = AgentArguments(json:AgentScript.balanced(String(written[start...])))?.raw else { return nil }
        // Some answers wrap the form in the name of the tool.
        if values.count == 1, let inner = values[tool.name] as? [String:Any] { values = inner }
        return AgentArguments(Self.said(values,tool.fields))
    }
    /// Empty fields and fields that do not exist are not answers.
    private static func said(_ values:[String:Any],_ fields:[AgentTool.Field]) -> [String:Any] {
        values.filter { key,value in
            guard let field = fields.first(where:{ $0.name == key }), !(value is NSNull) else { return false }
            if let text = value as? String {
                let text = text.trimmingCharacters(in:.whitespaces).lowercased()
                if text.isEmpty || ["null","none","n/a"].contains(text) { return false }
                if case .choice(let options) = field.kind { return options.contains(text) }
            }
            if let list = value as? [Any] { return !list.isEmpty }
            if case .flag = field.kind, !field.needed { return value as? Bool == true }
            return true
        }
    }
    /// The dates in a message, worked out by the phone. Small models count days badly.
    static func times(_ text:String) -> String {
        guard let finder = try? NSDataDetector(types:NSTextCheckingResult.CheckingType.date.rawValue) else { return "" }
        let found = finder.matches(in:text,range:NSRange(text.startIndex...,in:text)).prefix(3).compactMap { match -> String? in
            guard var date = match.date, let range = Range(match.range,in:text) else { return nil }
            // "Friday" said on a Friday evening can come back as this morning.
            if date < Date().addingTimeInterval(-3600), date > Date().addingTimeInterval(-7 * 86400) { date = Calendar.current.date(byAdding:.day,value:7,to:date) ?? date }
            return "“\(text[range])” is \(AgentClock.text(date))" + (match.duration > 0 ? " to " + AgentClock.text(date.addingTimeInterval(match.duration)) : "")
        }
        return found.isEmpty ? "" : "In the message, " + found.joined(separator:"; ") + "\n"
    }

    // MARK: Shared

    private var context:String { before.isEmpty ? "" : "Before this:\n" + before.map { String($0.prefix(300)) }.joined(separator:"\n") + "\n" }
    private func done(_ steps:[Step]) -> String { steps.isEmpty ? "" : "Already done:\n" + steps.map { "\($0.tool): \($0.result.prefix(1400))" }.joined(separator:"\n") + "\n" }
    private func call(_ tool:AgentTool,_ raw:[String:Any]) async -> Step {
        let values = AgentArguments(raw.filter { key,_ in tool.fields.contains { $0.name == key } })
        return Step(tool:tool.name,arguments:values,result:await session.call(tool.name,values))
    }

    /// What the model answers from. Only results, and plain words about what they are worth.
    static func evidence(_ steps:[Step],cited:Bool,request:String) -> String {
        guard !steps.isEmpty else { return "" }
        if empty(steps) { return "\n\nThis was looked up just now, but no page about it could be read. Answer from what you know, in \(language(request)), in a few sentences. Leave out what you are not sure of. Do not talk about yourself or about access to the internet." }
        let read = steps.filter { $0.result.contains("Source [") }, steps = read.isEmpty ? steps : read
        let room = max(900,7600 / steps.count)
        return "\n\nThis was just done or looked up for the message above. Only items marked web came from live pages. Offline library articles are from the named edition:\n" + steps.map { "<result tool=\"\($0.tool)\">\n\($0.result.prefix(room))\n</result>" }.joined(separator:"\n")
            + "\nAnswer the message from these results, in \(language(request)). Begin with the answer itself, in the first sentence; never begin with \"Based on\". Copy numbers, dates and years exactly, and do not mix up a plan with what was found. Say only what they show, and say so when they do not hold the answer. Never say that you cannot browse or have no current information. Do not mention tools or results as such."
            + (cited ? " After each fact, write the number of its source in square brackets, such as [1]." : "")
    }
}

extension AgentSteps {
    static func held(_ step:Step) -> Bool { step.result.contains("Source [") }
    /// The person has not allowed it, or said no just now. That is for them to hear, not a fault.
    static func refused(_ step:Step) -> Bool { ["has not allowed","said no","did not want"].contains { step.result.contains($0) } }
    /// Something was looked up and not one page or article could be read.
    static func empty(_ steps:[Step]) -> Bool {
        let looked = steps.filter { $0.tool.hasPrefix("browser_") || $0.tool.hasPrefix("knowledge_") }
        return !looked.isEmpty && looked.count == steps.count && !steps.contains(where:held) && !steps.contains(where:refused)
    }
    /// Small models drift into another language unless it is named.
    static func language(_ text:String) -> String {
        let finder = NLLanguageRecognizer()
        finder.processString(text)
        guard let found = finder.dominantLanguage, found != .undetermined else { return "the person's language" }
        if found == .traditionalChinese { return "Traditional Chinese (繁體中文)" }
        if found == .simplifiedChinese { return "Simplified Chinese (简体中文)" }
        return Locale(identifier:"en").localizedString(forLanguageCode:found.rawValue) ?? "the person's language"
    }
}

extension AgentTool {
    /// The first sentence is enough to choose by.
    var gist:String { about.firstIndex(of:".").map { String(about[..<$0]) } ?? about }
}
