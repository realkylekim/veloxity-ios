import Foundation

/// The libraries on the device as tools. None of them uses a network.
enum KnowledgeTools {
    static func say(_ key:String,_ values:CVarArg...) -> String { BrowserAgent.say(key,values) }
    private static func shelf() throws -> [KnowledgeLibrary] {
        let ready = KnowledgeShelf.shared.ready
        guard !ready.isEmpty else { throw AgentProblem("No library is installed.") }
        return ready
    }
    @MainActor static func list(_ hits:[KnowledgeSearch.Hit],_ desk:EvidenceDesk) -> String {
        hits.isEmpty ? "The libraries have nothing on this. Try the usual name of the thing, or search the web." : "Read the best before you answer.\n" + hits.map { "[\(desk.offer($0.library,$0.path,$0.title))] \($0.title) — \($0.library.title), \($0.library.languageName): \($0.lead.prefix(200))" }.joined(separator:"\n")
    }
    @MainActor static func read(_ desk:EvidenceDesk,_ input:AgentArguments,room:Int = 6400) async throws -> AgentOutcome {
        var place:(KnowledgeLibrary,String)?
        if let id = input["id"] { place = desk.option(id)?.article }
        if place == nil, let title = input["title"] ?? input["id"] { place = await KnowledgeSearch.find(title,in:try shelf(),most:1,cache:desk.retrieval).first.map { ($0.library,$0.path) } }
        guard let (library,path) = place else { throw AgentProblem("There is no such article. Use knowledge_search.") }
        let article = try await Task.detached { try KnowledgeSearch.read(library,path) }.value
        let brief = await Passages.brief(article.text.parts,for:input["about"] ?? desk.question,room:room,cache:desk.retrieval)
        let source = desk.keep(library,article.path,article.title,article.text.parts,passage:brief.best)
        return AgentOutcome(text:EvidenceDesk.head(source) + "\n" + brief.text,cites:[source],foreign:true)
    }
    private static func pick(_ desk:EvidenceDesk,_ input:AgentArguments) async throws -> (KnowledgeLibrary,String) {
        if let id = input["id"], let place = await desk.option(id)?.article { return place }
        guard let title = input["title"] ?? input["id"], let hit = await KnowledgeSearch.find(title,in:try shelf(),most:1,cache:desk.retrieval).first else { throw AgentProblem("There is no such article. Use knowledge_search.") }
        return (hit.library,hit.path)
    }

    static func all(_ desk:EvidenceDesk) -> [AgentTool] {
        let id = AgentTool.Field("id",.text,"an article from a search, such as k1"), title = AgentTool.Field("title",.text,"its title, when there is no id")
        func tool(_ name:String,_ about:String,_ fields:[AgentTool.Field],_ progress:String,_ run:@escaping @Sendable (AgentArguments) async throws -> AgentOutcome) -> AgentTool {
            AgentTool(name:name,about:about,fields:fields,source:"knowledge",progress:progress,run:run)
        }
        let looking = BrowserAgent.say("Looking in your libraries"), reading = BrowserAgent.say("Reading an article")
        var search = tool("knowledge_search","Look something up in the offline libraries, such as Wikipedia. Use it first for facts that do not change from day to day. It works without a network.",[.init("query",.text,"what to look up, as its usual name or a question",needed:true),.init("library",.text,"only in this one")],looking) { input in
            let some = try shelf().filter { library in input["library"].map { library.title.localizedCaseInsensitiveContains($0) } ?? true }
            return AgentOutcome(text:await list(await KnowledgeSearch.find(input["query"]!,in:some,cache:desk.retrieval),desk),foreign:true)
        }
        search.leads = true
        var read = tool("knowledge_read","Read an article. Only what was read this way may be cited, with its number.",[id,title,.init("about",.text,"what to look for in it")],reading) { input in try await Self.read(desk,input) }
        read.reads = true
        return [
            search,read,
            tool("knowledge_search_multiple","Look up several things at once.",[.init("queries",.texts,"up to five",needed:true)],looking) { input in
                let some = try shelf(), queries = Array(input.texts("queries").prefix(5))
                let found = await withTaskGroup(of:(Int,[KnowledgeSearch.Hit]).self) { group in
                    for (place,query) in queries.enumerated() { group.addTask { (place,await KnowledgeSearch.find(query,in:some,most:3,cache:desk.retrieval)) } }
                    return await group.reduce(into:[Int:[KnowledgeSearch.Hit]]()) { $0[$1.0] = $1.1 }
                }
                var text = ""
                for (place,query) in queries.enumerated() { text += "\(query):\n" + (await list(found[place] ?? [],desk)) + "\n" }
                return AgentOutcome(text:text,foreign:true)
            },
            tool("knowledge_semantic_search","Find articles by what they mean, for a description without the usual name.",[.init("description",.text,"what it is about",needed:true)],looking) { input in
                let words = input["description"]!, some = try shelf()
                // Wide first, then put in order by sense alone.
                let wide = await KnowledgeSearch.find(words,in:some,most:16,cache:desk.retrieval)
                guard let asked = await Meaning.shared.vector(words,cache:desk.retrieval) else { return AgentOutcome(text:await list(Array(wide.prefix(6)),desk),foreign:true) }
                let vectors = await Meaning.shared.vectors(wide.map { $0.title + ". " + $0.lead },cache:desk.retrieval)
                let near = zip(wide,vectors).map { ($0.0,$0.1?.near(asked) ?? 0) }
                return AgentOutcome(text:await list(near.sorted { $0.1 > $1.1 }.prefix(6).map(\.0),desk),foreign:true)
            },
            tool("knowledge_find_entity","Find the article about a person, place, work or thing by its name, and see its first lines.",[.init("name",.text,"the name",needed:true)],looking) { input in
                let name = input["name"]!, hits = await KnowledgeSearch.find(name,in:try shelf(),most:4,cache:desk.retrieval).filter { $0.title.localizedCaseInsensitiveContains(name) || name.localizedCaseInsensitiveContains($0.title) || $0.score > 7 }
                return AgentOutcome(text:hits.isEmpty ? "No article has that name." : await list(hits,desk),foreign:true)
            },
            tool("knowledge_related_articles","See the articles that an article links to.",[id,title],looking) { input in
                let (library,path) = try await pick(desk,input), links = try KnowledgeSearch.related(library,path)
                var lines = [String]()
                for link in links { lines.append("[\(await desk.offer(library,link.path,link.title))] \(link.title)") }
                return AgentOutcome(text:lines.isEmpty ? "It links to nothing in this library." : lines.joined(separator:"\n"),foreign:true)
            },
            tool("knowledge_get_sources","See what an article gives as its own sources.",[id,title],looking) { input in
                let (library,path) = try await pick(desk,input), archive = try KnowledgeShelf.shared.archive(library)
                guard let entry = archive.article(path) else { throw AgentProblem("There is no such article.") }
                let html = String(decoding:try archive.content(entry),as:UTF8.self)
                let list = html.matches(of:#/<li[^>]*id="cite_note[^"]*"[^>]*>([\s\S]*?)<\/li>/#).prefix(30).map { ArticleText("<p>" + $0.1 + "</p>",links:0).parts.joined(separator:" ") }.filter { !$0.isEmpty }
                return AgentOutcome(text:list.isEmpty ? "This edition leaves the list of sources out." : list.enumerated().map { "\($0.offset + 1). \($0.element.prefix(260))" }.joined(separator:"\n"),foreign:true)
            },
            tool("knowledge_verify","Check a statement against the offline libraries. It returns the passages that speak about it; judge them yourself.",[.init("claim",.text,"one statement",needed:true)],BrowserAgent.say("Checking a fact")) { input in
                let claim = input["claim"]!, hits = await KnowledgeSearch.find(claim,in:try shelf(),most:3,cache:desk.retrieval)
                var cites = [TurnSource]()
                for hit in hits { if let found = try? await KnowledgeTools.read(desk,AgentArguments(["id":await desk.offer(hit.library,hit.path,hit.title),"about":claim]),room:600) { cites += found.cites } }
                return AgentOutcome(text:await ResearchTools.weigh(claim,desk),cites:cites,foreign:true)
            },
            tool("knowledge_list_libraries","See which libraries are installed, with their language and edition.",[],looking) { _ in
                AgentOutcome(text:try shelf().map { "\($0.title): \($0.languageName), edition \($0.edition), \($0.articles) articles. \($0.about)" }.joined(separator:"\n"))
            },
            tool("knowledge_get_metadata","See who made a library, when, and under which licence.",[.init("library",.text,"its title",needed:true)],looking) { input in
                guard let library = try shelf().first(where:{ $0.title.localizedCaseInsensitiveContains(input["library"]!) }) else { throw AgentProblem("There is no such library.") }
                let archive = try KnowledgeShelf.shared.archive(library)
                return AgentOutcome(text:["Title","Description","Language","Date","Creator","Publisher","License","Source","Name","Flavour"].compactMap { name in archive.metadata(name).map { name + ": " + $0.prefix(300) } }.joined(separator:"\n"),foreign:true)
            }
        ]
    }
}
