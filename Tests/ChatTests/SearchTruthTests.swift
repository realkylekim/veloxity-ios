import WebKit
import XCTest
@testable import Veloxity

/// A search that finds nothing must never end in an answer that sounds checked.
@MainActor final class SearchTruthTests:XCTestCase {
    private struct Door:AgentWarden {
        func access(_ tool:AgentTool) async -> AgentAccess { .read }
        func approve(_ tool:AgentTool,_ preview:AgentPreview) async -> Bool { true }
        func disclose(_ tool:AgentTool,_ outcome:AgentOutcome,to reader:AgentReader) async -> Bool { true }
        func mayRunAlone(_ tool:AgentTool,_ arguments:AgentArguments) async -> Bool { true }
        func record(_ tool:AgentTool,_ outcome:AgentOutcome?,reader:AgentReader,changed:Bool) async {}
        func progress(_ text:String?) async {}
    }
    private func results(_ body:String,asking words:String) async throws -> [String] {
        let view = WKWebView(frame:CGRect(x:0,y:0,width:390,height:800))
        let window = UIWindow(frame:view.frame)
        window.addSubview(view); window.isHidden = false
        view.loadHTMLString("<!doctype html><body>\(body)</body>",baseURL:BrowserEngine.duckduckgo.address(for:words))
        while view.isLoading { try await Task.sleep(for:.milliseconds(40)) }
        _ = try await view.callAsyncJavaScript(BrowserPage.script + "; return 1",contentWorld:.defaultClient)
        let found = try await view.callAsyncJavaScript("return vx.results().map(r => r.href)",contentWorld:.defaultClient) as? [String]
        return found ?? []
    }
    private let promo = "<div><a href='https://apps.apple.com/app/duckduckgo-private-browser/id663592361'><h2>DuckDuckGo Private Browser</h2></a><p>Get the app</p></div><div><a href='https://duck.ai/'><h2>Private AI chat for everyone</h2></a></div>"
    private let real = "<div><a href='https://science.nasa.gov/mission/webb/'><h2>Webb has fuel for more than twenty years</h2></a><p>James Webb telescope fuel</p></div>"

    func testTheEnginesOwnLinksAreNotResults() async throws {
        let found = try await results(promo + real,asking:"james webb telescope fuel")
        XCTAssertEqual(found,["https://science.nasa.gov/mission/webb/"])
        // Unless that is the question.
        let asked = try await results(promo,asking:"duckduckgo app for iphone")
        XCTAssertTrue(asked.contains { $0.contains("apps.apple.com") })
    }
    func testStrayLinksDoNotPassForResults() {
        func result(_ title:String,_ href:String) -> BrowserAgent.Result { .init(ref:"e1",title:title,href:href,host:"",text:"") }
        let kept = BrowserAgent.about("when does the james webb telescope run out of fuel",[result("Get our browser today","https://apps.apple.com/app/id1"),result("Webb Telescope: years of fuel left","https://example.org/a")])
        XCTAssertEqual(kept.map(\.href),["https://example.org/a"])
    }

    /// Two results; `readable` says which of them open.
    private func work(readable:Set<String>) async throws -> (steps:[AgentSteps.Step],live:Bool) {
        var search = AgentTool(name:"browser_search",about:"Search.",fields:[.init("query",.text,"words",needed:true)],source:"web",progress:"") { _ in AgentOutcome(text:"Results\n[r1] One — a.org: x\n[r2] Two — b.org: y\n[r3] Three — c.org: z") }
        search.leads = true
        var read = AgentTool(name:"browser_read",about:"Read.",fields:[.init("id",.text,"id"),.init("about",.text,"about")],source:"web",progress:"") { input in
            guard readable.contains(input["id"] ?? "") else { throw NSError(domain:"page",code:1) }
            return AgentOutcome(text:"Source [1] (web): text")
        }
        read.reads = true
        return try await AgentSteps(session:AgentSession([search,read],warden:Door()),request:"Search the web: when does Webb run out of fuel?",before:[]) { rules,_,_,_ in
            if rules.hasPrefix("Sort") { return "web" }
            if rules.hasPrefix("Pick") { return "1" }
            return rules.hasPrefix("Does") ? "yes" : "webb fuel"
        }.run()
    }
    func testTheNextResultIsReadWhenTheBestOneFails() async throws {
        let done = try await work(readable:["r2"])
        XCTAssertEqual(done.steps.filter { $0.tool == "browser_read" }.count,2)
        XCTAssertTrue(done.steps.contains(where:AgentSteps.held))
        XCTAssertFalse(AgentSteps.empty(done.steps))
        XCTAssertTrue(done.live)
    }
    func testNothingReadIsSaidPlainly() async throws {
        let done = try await work(readable:[])
        XCTAssertTrue(done.live && AgentSteps.empty(done.steps))
        XCTAssertTrue(AgentSteps.evidence(done.steps,cited:false,request:"x").contains("no page about it could be read"))
        XCTAssertFalse(L10nAgent.unread.isEmpty)
    }
    func testDatesFromPages() {
        XCTAssertEqual(PageReading.day("4000000000"),"")
        XCTAssertEqual(PageReading.day("1700000000"),"2023-11-14")
        XCTAssertEqual(PageReading.day("1700000000000"),"2023-11-14")
        XCTAssertEqual(PageReading.day("2005-03-28T10:00:00Z"),"2005-03-28")
        XCTAssertEqual(PageReading.day(nil),"")
    }
    func testPassagesReadLikeQuotes() {
        XCTAssertEqual(SourceList.words("- Fushimi Inari Taisha\n- Official website"),"Fushimi Inari Taisha Official website")
        XCTAssertNil(SourceList.words("(Picture: a map of Kyoto)"))
    }
    func testAcademicScopeOnlyForHighEffortCloudSearch() {
        let query = "orbital debris"
        XCTAssertTrue(ResearchGoal.cloudQuery(query,kind:"search",minimum:2).contains("academic"))
        XCTAssertEqual(ResearchGoal.cloudQuery(query,kind:"research",minimum:5),query)
        XCTAssertEqual(ResearchGoal.cloudQuery(query,kind:"search",minimum:0),query)
        let direct = "Read https://example.com"
        XCTAssertEqual(ResearchGoal.cloudQuery(direct,kind:"search",minimum:2),direct)
        let limit = String(repeating:"a",count:3000)
        XCTAssertEqual(ResearchGoal.cloudQuery(limit,kind:"search",minimum:2),limit)
        let wide = String(repeating:"wide ",count:80)
        XCTAssertTrue(ResearchGoal.cloudQuery(wide,kind:"search",minimum:2).prefix(170).contains("academic"))
    }

    func testResearchTargetsAndDistinctEvidence() {
        XCTAssertEqual(ResearchGoal.minimum(effort:"auto"),0)
        for effort in ["pro","high","ultra"] {
            XCTAssertEqual(ResearchGoal.minimum(effort:effort),2)
            XCTAssertEqual(ResearchGoal.minimum(effort:effort,kind:"research"),5)
        }
        let links = ["https://EXAMPLE.org/article?utm_source=web#section","https://example.org/article",
                     "https://example.org/article?fbclid=3","https://example.org/article?part=2",
                     "https://user@example.org/x","file:///private/a","https://example.org/article#part"]
        let unique = Set(links.compactMap(ResearchGoal.address))
        XCTAssertEqual(unique.count,2)
        XCTAssertNotNil(ResearchGoal.notice(found:unique.count,minimum:5))
        XCTAssertNil(ResearchGoal.notice(found:unique.count,minimum:2))
        let cloud:Object = ["text":"Result [1]","sources":links.enumerated().map { ["id":$0.offset+1,"url":$0.element,"excerpt":"Read material"] as Object }]
        XCTAssertEqual(ResearchGoal.cloudCount(cloud),2)
        XCTAssertEqual(ResearchGoal.cloudCount(["sources":[["url":"https://example.org/a","id":1,"excerpt":" "]]]),0)
    }
    func testScholarlyResultsInterleaveWithIndependentSites() {
        func result(_ href:String) -> BrowserAgent.Result { .init(ref:"e",title:"Webb fuel",href:href,host:URL(string:href)!.host()!,text:"") }
        let web = ["https://nasa.gov/a","https://nasa.gov/b","https://esa.int/c","https://nasa.gov/a#1"].map(result)
        let papers = ["https://arxiv.org/abs/1204.3456","https://arxiv.org.example.org/abs/1204.3456","https://pubmed.ncbi.nlm.nih.gov/234/"].map(result)
        let picks = ResearchTools.candidates(query:"Webb fuel",web:web,papers:papers)
        XCTAssertEqual(picks.count,5)
        XCTAssertEqual(Set(picks.prefix(4).map(\.host)),["nasa.gov","esa.int","arxiv.org","pubmed.ncbi.nlm.nih.gov"])
        XCTAssertTrue(ResearchTools.scholarly(picks[0].href))
    }
    func testDeepResearchReadsPastFailuresRedirectsAndMirrors() async throws {
        let desk = EvidenceDesk("Webb fuel")
        let found = (1...9).map { BrowserAgent.Result(ref:"e\($0)",title:"Webb fuel",href:"https://science\($0).org/news",host:"science\($0).org",text:"") }
        let pages = try await ResearchTools.readCandidates(found,query:desk.question,desk:desk,goal:5) { result,_ in
            if result.ref == "e1" { throw URLError(.badServerResponse) }
            let address = result.ref == "e3" ? found[1].href + "#redirect" : result.href
            let name = result.ref == "e4" ? "e2" : result.ref
            let content = result.ref == "e5" ? "Accept cookies" : "Webb fuel reserves are expected to last for more than twenty years at the current rate. \(name)"
            return PageReading(url:URL(string:address)!,title:name,site:result.host,parts:[content])
        }
        XCTAssertEqual(pages.count,5)
        XCTAssertEqual(desk.read.count,5)
        XCTAssertEqual(Set(desk.read.map(\.source.title)),["e2","e6","e7","e8","e9"])
        XCTAssertEqual(desk.read.map(\.source.id),[1,2,3,4,5])
    }
    func testHighEffortSearchExpandsWhenFirstQueryHasOnlyOneSource() async throws {
        var search = AgentTool(name:"browser_search",about:"Read two sources.",fields:[.init("query",.text,"words",needed:true)],source:"web",progress:"") { args in
            let n = args["query"] == "webb fuel" ? 1 : 2
            let source = TurnSource(id:n,kind:.web,title:"Fuel",origin:"Site",place:"https://science\(n).org/webb",passage:"Passage")
            return AgentOutcome(text:EvidenceDesk.head(source),cites:[source])
        }
        search.leads = true
        let session = AgentSession([search],warden:Door(),minimumSources:2)
        let done = try await AgentSteps(session:session,request:"How much Webb fuel is left?",before:[]) { rules,_,_,_ in
            if rules.hasPrefix("Sort") { return "web" }
            if rules.hasPrefix("Does") { return "yes" }
            return rules.contains("other words") ? "webb mission lifetime" : "webb fuel"
        }.run()
        XCTAssertEqual(done.steps.map(\.tool),["browser_search","browser_search"])
        let warning = await session.researchNotice
        XCTAssertNil(warning)
    }
    func testLinkedPagesStaySeparateFromOrdinarySearch() throws {
        let links = ResearchTools.requestedPages("Read https://example.org/paper and https://example.org/paper#intro")
        XCTAssertEqual(links,["https://example.org/paper"])
        XCTAssertTrue(ResearchTools.requestedPages("How do galaxies form?").isEmpty)
        let input = CustomProvider.Prompt(instruction:"",text:"evidence",mode:"research",grounded:true)
        XCTAssertEqual(input.task,.research)
        XCTAssertFalse(input.web)
    }

    func testCoverageWarningOnlyAfterLookup() async throws {
        let tool = AgentTool(name:"research_search",about:"Read sources.",fields:[],source:"web",progress:"") { _ in
            throw AgentProblem("No results")
        }
        let session = AgentSession([tool],warden:Door(),minimumSources:2)
        let none = await session.researchNotice
        XCTAssertNil(none)
        _ = await session.call("research_search",AgentArguments([:]))
        let missing = await session.researchNotice
        XCTAssertEqual(missing,ResearchGoal.notice(found:0,minimum:2))
        let cloud:Object = ["text":"Checked [1]","sources":[["url":"https://example.org/a","id":1,"excerpt":"An actual excerpt"] as Object]]
        let formatted = try NativeWorkspace.report(cloud,minimum:5)
        XCTAssertTrue(formatted.contains(try XCTUnwrap(ResearchGoal.notice(found:1,minimum:5))))
    }

    func testRetrievalIsLimitedToTheCurrentAnswerAndRecomputesOnlyChanges() async {
        let desk = EvidenceDesk("orbital telescope fuel consumption")
        let other = EvidenceDesk(desk.question)
        let parts = ["Orbit corrections save telescope fuel.", "Fuel consumption depends on the chosen orbit.", "軌道會影響太空望遠鏡的燃料消耗。"]
        let first = await Passages.rank(parts,for:desk.question,most:3,cache:desk.retrieval)
        XCTAssertEqual(Set(first.map(\.index)),[0,1,2])
        XCTAssertEqual(desk.retrieval.statistics.parsed,3)
        XCTAssertEqual(other.retrieval.statistics.parsed,0)
        XCTAssertEqual(other.retrieval.statistics.reusedVectors,0)
        let edited = [parts[2],parts[0],"Mission controllers selected a different orbit."]
        let second = await Passages.rank(edited,for:desk.question,most:3,cache:desk.retrieval)
        XCTAssertEqual(desk.retrieval.statistics.parsed,4)
        XCTAssertEqual(desk.retrieval.statistics.reusedBags,2)
        XCTAssertTrue(second.allSatisfy { $0.text == edited[$0.index] })
        _ = await Passages.rank(parts,for:other.question,most:3,cache:other.retrieval)
        XCTAssertEqual(other.retrieval.statistics.parsed,3)
        XCTAssertEqual(other.retrieval.statistics.reusedBags,0)
    }

    func testRetrievalBatchReusesOnlyMatchingContentAndModel() async throws {
        let cache = RetrievalCache()
        let note = "Engineers selected an orbit to conserve the telescope's fuel."
        let other = "Engineers selected an orbit to improve the telescope's visibility."
        let first = await Meaning.shared.vectors([note,note,""],cache:cache)
        XCTAssertEqual(first.count,3)
        XCTAssertNil(first[2])
        guard let initial = first[0] else { throw XCTSkip("The English contextual embedding assets are unavailable.") }
        XCTAssertEqual(first[1],initial)
        XCTAssertEqual(cache.statistics.predictions,1)
        XCTAssertEqual(cache.statistics.reusedVectors,1)
        let stale = try XCTUnwrap(Sense(model:"expired",values:Array(repeating:1,count:initial.bytes.count),input:initial.input))
        let pass = RetrievalCache()
        let current = await Meaning.shared.vectors([note,other],cache:pass,previous:[stale,initial])
        XCTAssertEqual(current.first ?? nil,initial)
        XCTAssertNotEqual(current[1]?.input,initial.input)
        XCTAssertEqual(pass.statistics.predictions,2)
        let replay = RetrievalCache()
        let reindexed = await Meaning.shared.vectors([other,note],cache:replay,previous:[current[1],initial])
        XCTAssertEqual(reindexed,[current[1],initial])
        XCTAssertEqual(replay.statistics.predictions,0)
        XCTAssertEqual(stale.near(initial),0)
    }

    func testCanonicalAddressesDeduplicateWithoutChangingActualCitation() throws {
        let desk = EvidenceDesk("orbital fuel")
        func keep(_ raw:String,_ words:String) throws -> TurnSource {
            let page = PageReading(url:try XCTUnwrap(URL(string:raw)),title:"Orbit",site:"example.org",parts:[words])
            return desk.keep(page,passage:words)
        }
        let first = try keep("https://EXAMPLE.org:443/plan?utm_source=paper#summary","Summary")
        let current = try keep("https://example.org/plan","Revised")
        XCTAssertEqual(first.id,current.id)
        XCTAssertEqual(desk.read.count,1)
        XCTAssertEqual(desk.read.first?.source.place,"https://example.org/plan")
        XCTAssertEqual(desk.read.first?.source.passage,"Revised")
        let distinct = try keep("https://example.org/plan?part=2","Other")
        XCTAssertNotEqual(current.id,distinct.id)
    }

    func testDocumentReuseRequiresCompleteContentAndParserMatch() throws {
        let digest = DocumentSource.fingerprint(Data("text".utf8),extension:"txt")
        XCTAssertNotEqual(digest,DocumentSource.fingerprint(Data("text".utf8),extension:"pdf"))
        XCTAssertNotEqual(digest,DocumentSource.fingerprint(Data("test".utf8),extension:"txt"))
        var a = PersonalFact(id:"doc-a",kind:.document,title:"report",detail:"first",source:.documents)
        a.chunk = .init(digest:digest,index:0,count:2)
        var b = PersonalFact(id:"doc-b",kind:.document,title:"report",detail:"last",source:.documents)
        b.chunk = .init(digest:digest,index:1,count:2)
        XCTAssertTrue(DocumentSource.priorParts([a,a]).isEmpty)
        XCTAssertEqual(DocumentSource.priorParts([b,a])[digest],["first","last"])
        b.source = .memory
        XCTAssertTrue(DocumentSource.priorParts([a,b]).isEmpty)
        let legacy = try JSONDecoder().decode(Sense.self,from:Data(#"{"model":"legacy","bytes":"AQI="}"#.utf8))
        XCTAssertNil(legacy.input)
    }

    func testRRFRewardsAgreementAndPreservesLexicalFallback() {
        XCTAssertEqual(Passages.fusedOrder(lexical:[1,7,8],semantic:[2,7]).first,7)
        XCTAssertEqual(Passages.fusedOrder(lexical:[8,2,1],semantic:[]),[8,2,1])
    }

    func testRetrievalCancellationDoesNotPopulateCaches() async {
        let cache = RetrievalCache()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await Passages.rank(["Space telescope orbit and fuel use."],for:"telescope",most:1,cache:cache)
        }
        let hits = await task.value
        XCTAssertTrue(hits.isEmpty)
        XCTAssertEqual(cache.statistics.parsed,0)
        XCTAssertEqual(cache.statistics.predictions,0)
    }
}
