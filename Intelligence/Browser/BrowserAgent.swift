import Combine
import UIKit
import WebKit

/// The assistant's own browser. It is a real one: every address is loaded, every press lands on the page that is shown,
/// and what the person sees is what is happening. It shares nothing with Safari.
@MainActor final class BrowserAgent:ObservableObject {
    static let shared = BrowserAgent()

    enum Phase:Equatable { case idle, working, paused, person(String) }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var tabs:[BrowserPage] = []
    @Published private(set) var current:BrowserPage?
    /// What it is doing now, in the person's words.
    @Published private(set) var doing = ""
    /// Where the pointer is, in the page's own points, and when it last pressed.
    @Published private(set) var pointer:CGPoint?
    @Published private(set) var presses = 0
    @Published private(set) var typing = false
    /// Every page opened for this answer, in order.
    @Published private(set) var trail:[BrowserVisit] = []
    /// Set by the app. It shows the question and returns the answer.
    var ask:(@MainActor (AgentPreview,Bool) async -> PersonalIntelligence.Answer)?

    private(set) var settings = BrowserSettings()
    private(set) var agent = PersonalSettings.main
    private var store:WKWebsiteDataStore?
    private var next = 1, steps = 0
    /// The name of this answer's way through Tor.
    private var path = ""
    private var started = ContinuousClock.now, held = Duration.zero
    private var agreed = false, stopped = false, awake = true
    /// Pages live here while nobody looks at them. WebKit rests pages that are not in a window.
    private let shelf = UIView(frame:CGRect(x:0,y:0,width:402,height:760))
    private var ending:Task<Void,Never>?

    private init() {
        shelf.isUserInteractionEnabled = false
        shelf.accessibilityElementsHidden = true
        let center = NotificationCenter.default
        center.addObserver(forName:UIApplication.didEnterBackgroundNotification,object:nil,queue:.main) { [weak self] _ in MainActor.assumeIsolated { self?.awake = false } }
        center.addObserver(forName:UIApplication.willEnterForegroundNotification,object:nil,queue:.main) { [weak self] _ in MainActor.assumeIsolated { self?.awake = true } }
        center.addObserver(forName:UIApplication.didReceiveMemoryWarningNotification,object:nil,queue:.main) { [weak self] _ in MainActor.assumeIsolated { self?.slim() } }
    }

    // MARK: One answer

    /// Notes who is about to use it. Nothing opens yet.
    func prepare(for agent:String) { if phase == .idle { self.agent = agent; agreed = false; stopped = false; trail = [] } }
    /// Called before the first page of an answer.
    func begin(for agent:String) {
        ending?.cancel()
        guard phase == .idle, !stopped else { return }
        let had = settings.throughTor
        settings = .load()
        // Pages from before must not carry over between Tor and the open web.
        if had != settings.throughTor { clear() }
        self.agent = agent
        steps = 0; held = .zero
        started = .now
        phase = .working
    }
    /// Called when the answer is written. The pages stay a moment, so a follow-up can go on from them.
    func finish() {
        guard phase != .idle else { return }
        phase = .idle
        doing = ""; pointer = nil; typing = false
        ending?.cancel()
        ending = Task { [weak self] in
            try? await Task.sleep(for:.seconds(90))
            guard !Task.isCancelled else { return }
            self?.clear()
        }
    }
    private func clear() {
        for tab in tabs { tab.close() }
        tabs = []; current = nil; store = nil
        shelf.removeFromSuperview()
    }
    private func slim() {
        for tab in tabs where tab !== current { tab.close() }
        tabs.removeAll { $0 !== current }
        if phase == .idle { clear() }
    }

    // MARK: The person's controls

    func pause() { if phase == .working { phase = .paused; mark() } }
    func resume() { guard phase != .idle, phase != .working else { return }; unmark(); current?.view.isUserInteractionEnabled = false; phase = .working }
    func stop() {
        guard phase != .idle else { return }
        stopped = true
        for tab in tabs { tab.view.stopLoading(); tab.view.isUserInteractionEnabled = false }
        phase = .working
        finish()
    }
    /// The person uses the page. Whatever they do there is theirs, and nothing they type is read.
    func takeOver(_ why:String = "") { guard phase != .idle else { return }; mark(); pointer = nil; phase = .person(why); current?.view.isUserInteractionEnabled = true }
    private var since:ContinuousClock.Instant?
    private func mark() { if since == nil { since = .now } }
    private func unmark() { if let since { held += .now - since }; since = nil }

    /// Every step passes here. It waits while the person holds the page, and ends when the limits are reached.
    private func gate(_ doing:String) async throws {
        while !awake || phase == .paused || { if case .person = phase { true } else { false } }() { try Task.checkCancellation(); if stopped { break }; try await Task.sleep(for:.milliseconds(120)) }
        try Task.checkCancellation()
        guard !stopped else { throw AgentProblem("The person stopped the browser. Answer with what was already read.") }
        guard phase == .working else { throw AgentProblem("The browser is not open.") }
        steps += 1
        guard steps <= settings.steps else { throw AgentProblem("The limit of \(settings.steps) steps is reached. Answer with what was read.") }
        guard .now - started - held < .seconds(settings.seconds) else { throw AgentProblem("The time for browsing is used up. Answer with what was read.") }
        self.doing = doing
    }
    /// Asks once for each answer when the person wants to be asked.
    func enter(_ line:String) async throws {
        try await permit(line)
        // Every page goes out through the gate on this device.
        guard await NetGate.shared.open() else { throw AgentProblem("The browser could not start its connection. Try again.") }
        store?.proxyConfigurations = NetGate.shared.proxies(for:path,tor:settings.throughTor)
        guard settings.throughTor, TorLink.shared.phase != .ready else { return }
        // The page is there while Tor connects, so the wait can be seen.
        if current == nil { try tab() }
        doing = Self.say("Connecting to Tor")
        try await TorLink.shared.connect { [weak self] part in self?.doing = Self.say("Connecting to Tor, %@",L10n.percent(Double(part) / 100)) }
        store?.proxyConfigurations = NetGate.shared.proxies(for:path,tor:true)
    }
    private func permit(_ line:String) async throws {
        let mode = BrowserSettings.load().mode(for:agent)
        guard mode != .disabled else { throw AgentProblem("The person has turned browsing off. They can turn it on in Settings, Intelligence, Browsing.") }
        if mode == .ask, !agreed {
            let preview = AgentPreview(title:Self.say("Look this up on the web?"),lines:[.init(icon:"globe",text:line,detail:Self.say("It opens in a separate browser inside Veloxity."))],confirm:Self.say("Browse"),always:Self.say("Always allow searching and reading"))
            mark()
            let answer = await ask?(preview,true) ?? .no
            unmark()
            switch answer {
            case .no: throw AgentProblem("The person said no to browsing. Answer without it, and say that you did not look.")
            case .yes: agreed = true
            case .always: BrowserSettings.edit { $0.mode = .read }; settings.mode = .read
            }
        }
    }
    /// What it may do now. Asking first allows the same as reading.
    private var mode:BrowserMode { max(.read,BrowserSettings.load().mode(for:agent)) }
    private func confirm(_ title:String,_ lines:[AgentPreview.Line],_ button:String,caution:String = "",destructive:Bool = false) async throws {
        mark()
        let answer = await ask?(AgentPreview(title:title,lines:lines,caution:caution,confirm:button,destructive:destructive),false) ?? .no
        unmark()
        guard answer != .no else { throw AgentProblem("The person said no. Nothing was pressed. Do not try another way.") }
    }
    /// Hands the page over and waits until it is given back.
    private func hand(_ why:String) async throws {
        takeOver(why)
        TouchSignal.ask()
        let end = ContinuousClock.now + .seconds(420)
        while case .person = phase { try await Task.sleep(for:.milliseconds(200)); if .now > end { resume(); throw AgentProblem("The person did not do this step. Go on without it.") } }
        guard !stopped else { throw AgentProblem("The person stopped the browser.") }
        try await current?.settle(8)
    }

    // MARK: Tabs

    private func shelve(_ page:BrowserPage) {
        if shelf.superview == nil, let window = UIApplication.shared.homeWindow { window.insertSubview(shelf,at:0) }
        if page.view.superview == nil { shelf.addSubview(page.view); page.view.frame = shelf.bounds }
    }
    /// Gives the page back after it was shown somewhere.
    func reshelve(_ page:BrowserPage) { page.view.removeFromSuperview(); page.view.transform = .identity; if tabs.contains(where:{ $0 === page }) { shelve(page) } }
    @discardableResult func tab(front:Bool = true) throws -> BrowserPage {
        if tabs.count >= 5 {
            guard let old = tabs.first(where:{ $0 !== current }) else { throw AgentProblem("Too many tabs are open.") }
            close(old)
        }
        let kept = store ?? (settings.keeps && !settings.secret && !settings.throughTor ? Self.kept : .nonPersistent())
        if store == nil { path = UUID().uuidString; kept.proxyConfigurations = NetGate.shared.proxies(for:path,tor:settings.throughTor) }
        store = kept
        kept.httpCookieStore.setCookiePolicy(settings.cookies ? .allow : .disallow)
        return add(BrowserPage(id:next,configuration:BrowserPage.configuration(kept,tor:settings.throughTor)),front:front)
    }
    private func add(_ page:BrowserPage,front:Bool) -> BrowserPage {
        next += 1
        page.permits = { [weak self] url in
            guard let self else { return "The browser is closed." }
            if Wall.shared.refuses(url) { return BrowserPage.reason(url.host()) }
            return settings.allows(url) ? nil : "The person does not allow this site (\(url.host() ?? "")). Use another source."
        }
        page.settings = { [weak self] in self?.settings ?? .load() }
        page.runsScripts = { [weak self] in self?.settings.runsScripts($0) ?? true }
        page.asks = { [weak self] text in
            guard let self, phase != .idle else { return false }
            if case .person = phase { return true }
            return (try? await confirm(Self.say("The page asks"),[.init(icon:"globe",text:text,detail:page.url?.host() ?? "")],Self.say("OK"))) != nil
        }
        page.keeps = { [weak self] name,from,size in await self?.keep(name,from,size) }
        page.opened = { [weak self] configuration,request in
            guard let self, tabs.count < 5 else { return nil }
            // A new window belongs to the same session.
            let child = add(BrowserPage(id:next,configuration:configuration),front:true)
            return child.view
        }
        tabs.append(page)
        shelve(page)
        if front || current == nil { current = page; pointer = nil }
        return page
    }
    static let storeID = UUID(uuidString:"6B0F3C1E-7E0B-4B53-9C62-3A0D7E1C2F55")!
    static var kept:WKWebsiteDataStore { WKWebsiteDataStore(forIdentifier:storeID) }
    func pick(_ id:Int) throws { guard let tab = tabs.first(where:{ $0.id == id }) else { throw AgentProblem("There is no tab \(id). " + list()) }; current = tab; pointer = nil }
    func close(_ id:Int?) throws { guard let tab = id == nil ? current : tabs.first(where:{ $0.id == id }) else { throw AgentProblem("There is no such tab. " + list()) }; close(tab) }
    private func close(_ tab:BrowserPage) { tabs.removeAll { $0 === tab }; tab.close(); if current === tab { current = tabs.last; pointer = nil } }
    func list() -> String { tabs.isEmpty ? "No tabs are open." : "Tabs: " + tabs.map { "\($0 === current ? "*" : "")\($0.id) \($0.title.prefix(60)) (\($0.url?.host() ?? "blank"))" }.joined(separator:"; ") }
    private func page() throws -> BrowserPage { guard let current else { throw AgentProblem("No page is open. Use browser_search or browser_open first.") }; return current }

    private func note(_ page:BrowserPage) {
        guard let url = page.url, trail.last?.url != url.absoluteString else { return }
        let visit = BrowserVisit(title:page.title.isEmpty ? url.host() ?? "" : page.title,url:url.absoluteString)
        trail.append(visit)
        if !settings.secret { BrowserVisit.add(visit) }
    }

    // MARK: Going somewhere

    static func address(_ text:String) -> URL? {
        let text = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let url = URL(string:text.contains("://") ? text : "https://" + text), ["http","https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host(), host.contains(".") || host == "localhost" else { return nil }
        return url
    }
    @discardableResult func open(_ text:String,newTab:Bool = false,front:Bool = true) async throws -> BrowserPage {
        guard let url = Self.address(text) else { throw AgentProblem("That is not a web address.") }
        begin(for:agent)
        try await enter(url.absoluteString)
        try await gate(Self.say("Opening %@",url.host() ?? ""))
        let page = newTab || current == nil ? try tab(front:front) : current!
        try await page.open(url)
        note(page)
        try await human(page)
        return page
    }
    /// A test for people stops the assistant. It is never worked around.
    private func human(_ page:BrowserPage,wait:Bool = true) async throws {
        guard page.document == nil, let state = try? await page.state(), state["check"] as? Bool == true else { return }
        // Many of these look at the browser for a moment and then let it through.
        for _ in 0..<12 {
            try await Task.sleep(for:.milliseconds(700))
            if try await page.state()["check"] as? Bool != true { try await page.settle(8); return }
        }
        guard wait, page === current else { throw AgentProblem("The site asks for a check that only a person can do. Use another source.") }
        try await hand(Self.say("This site wants to know that you are a person."))
        if try await page.state()["check"] as? Bool == true { throw AgentProblem("The site still asks for a check that only a person can do. Use another source.") }
    }
    func back() async throws -> BrowserPage { try await move(Self.say("Going back")) { $0.canGoBack ? $0.goBack() : nil } }
    func forward() async throws -> BrowserPage { try await move(Self.say("Going forward")) { $0.canGoForward ? $0.goForward() : nil } }
    func reload() async throws -> BrowserPage { try await move(Self.say("Loading the page again")) { $0.reload() } }
    private func move(_ line:String,_ act:(WKWebView)->WKNavigation?) async throws -> BrowserPage {
        try await gate(line)
        let page = try page()
        guard act(page.view) != nil else { throw AgentProblem("There is no page in that direction.") }
        try await page.settle()
        note(page)
        return page
    }

    // MARK: Search

    struct Result:Sendable { let ref:String, title:String, href:String, host:String, text:String }
    func search(_ words:String,front:Bool = true,own:Bool = false) async throws -> (page:BrowserPage,results:[Result]) {
        begin(for:agent)
        try await enter(words)
        return try await results(words,front:front,own:own)
    }

    /// One permission decision and one protected browser session. Each query has its own tab.
    func research(_ words:String,papers:String) async throws -> (web:[Result],papers:[Result]) {
        begin(for:agent)
        try await enter(words)
        async let general = try? results(words,front:true,own:true)
        async let academic = try? results(papers,front:false,own:true)
        let (web,studies) = await (general,academic)
        try Task.checkCancellation()
        return (web?.results ?? [],studies?.results ?? [])
    }

    private func results(_ words:String,front:Bool,own:Bool) async throws -> (page:BrowserPage,results:[Result]) {
        // The person's own choice first. Another one is tried when it gives nothing or wants proof of a person.
        let engines = [settings.engine] + settings.engine.others(tor:settings.throughTor)
        var last:Error = AgentProblem("The search found nothing. Use other words.")
        for engine in engines.prefix(3) where settings.allows(engine.home) {
            do {
                let found = try await search(words,with:engine,front:front,own:own)
                if !found.results.isEmpty { return found }
            } catch is CancellationError { throw CancellationError() } catch { last = error }
            if stopped || phase == .idle { break }
        }
        throw last
    }
    private func search(_ words:String,with engine:BrowserEngine,front:Bool,own:Bool) async throws -> (page:BrowserPage,results:[Result]) {
        let page = own || current == nil ? try tab(front:front) : current!
        func check() async throws { if try await page.state()["check"] as? Bool == true { throw AgentProblem("\(engine.name) asks for a check that only a person can do.") } }
        try await gate(Self.say("Searching for “%@”",words))
        try await page.open(engine.address(for:words),seconds:settings.throughTor ? 45 : 15)
        try await check()
        var found = [Result]()
        // Results can arrive after the page itself.
        var still = 0
        for _ in 0..<28 {
            let before = found.count
            found = (try await page.run("return vx.results()") as? [[String:Any]] ?? []).map { Result(ref:$0["ref"] as? String ?? "",title:$0["title"] as? String ?? "",href:$0["href"] as? String ?? "",host:$0["host"] as? String ?? "",text:$0["text"] as? String ?? "") }
            still = found.count == before && before > 0 ? still + 1 : 0
            // A rare question can have one or two results. More would have come by now.
            if found.count > 2 || still > 8 { break }
            try await Task.sleep(for:.milliseconds(300))
        }
        // The first links on a page that is still loading are often not results at all.
        if found.count < 3 { found = Self.about(words,found) }
        note(page)
        return (page,found.filter { URL(string:$0.href).map(settings.allows) ?? false })
    }
    /// Only the results that share a word with what was searched for.
    static func about(_ words:String,_ results:[Result]) -> [Result] {
        let asked = Set(Passages.terms(words).filter { $0.count > 3 || !$0.allSatisfy(\.isASCII) })
        return asked.isEmpty ? results : results.filter { !asked.isDisjoint(with:Passages.terms($0.title + " " + $0.text + " " + $0.href)) }
    }
    /// Presses a result and gives the page it leads to. The results stay open behind it.
    func follow(_ result:Result,from page:BrowserPage,front:Bool) async throws -> BrowserPage {
        try await gate(Self.say("Opening %@",result.host))
        if front { current = page; try await aim(result.ref,on:page); presses += 1; try await Task.sleep(for:.milliseconds(160)) }
        return try await loadResult(result,front:front)
    }

    /// A saved result may outlive the search tab (the browser only keeps five tabs).
    func readResult(_ result:Result,front:Bool) async throws -> PageReading {
        try await gate(Self.say("Opening %@",result.host))
        let page = try await loadResult(result,front:front)
        return try await read(page)
    }
    private func loadResult(_ result:Result,front:Bool) async throws -> BrowserPage {
        guard let url = URL(string:result.href) else { throw AgentProblem("That result has no address.") }
        let tab = try tab(front:front)
        try await tab.open(url)
        note(tab)
        // There are other results, so nobody has to prove anything for this one.
        try await human(tab,wait:false)
        return tab
    }

    // MARK: Reading

    func read(_ page:BrowserPage,_ line:String? = nil) async throws -> PageReading {
        try await gate(line ?? Self.say("Reading %@",page.url?.host() ?? ""))
        if let file = page.document { return document(file) }
        // Text further down often loads only when it is reached.
        if page === current { pointer = nil }
        for _ in 0..<5 {
            guard let moved = try await page.run("return await vx.scroll('down')") as? [String:Any] else { break }
            if moved["end"] as? Bool == true || (moved["moved"] as? Int ?? 0) == 0 { break }
        }
        try await page.settle(3,quiet:250)
        guard let raw = try await page.run("return vx.read()") as? [String:Any], var reading = PageReading(raw) else { throw AgentProblem("The page has nothing to read.") }
        if reading.parts.joined().count < 80, let image = await page.picture()?.cgImage {
            // Some pages are only a picture of words.
            reading.parts += await PhotoReader.words(image)
        }
        guard !reading.parts.isEmpty else { throw AgentProblem("The page has nothing to read.") }
        return reading
    }
    private func document(_ file:(url:URL,text:[String],title:String)) -> PageReading {
        var parts = [String]()
        for (index,text) in file.text.enumerated() {
            let blocks = text.components(separatedBy:"\n\n").flatMap { block -> [String] in
                let lines = block.split(separator:"\n").joined(separator:" ").trimmingCharacters(in:.whitespaces)
                return stride(from:0,to:lines.count,by:900).map { String(lines.dropFirst($0).prefix(900)) }
            }.filter { !$0.isEmpty }
            if !blocks.isEmpty { parts.append("# Page \(index + 1)"); parts += blocks }
        }
        return PageReading(url:file.url,title:file.title,site:file.url.host() ?? "",parts:parts)
    }
    func reading() async throws -> PageReading { try await read(try page()) }
    func snapshot(_ most:Int = 60) async throws -> String {
        try await gate(Self.say("Looking at the page"))
        let page = try page()
        if let file = page.document { return "This is a document with \(file.text.count) pages: \(file.title). Use browser_read." }
        return try await describe(page,most)
    }
    private func describe(_ page:BrowserPage,_ most:Int) async throws -> String {
        guard let raw = try await page.run("return vx.snapshot(most)",["most":max(20,min(most,160))]) as? [String:Any] else { throw AgentProblem("The page is not ready.") }
        let items = (raw["items"] as? [[String:Any]] ?? []).map(PageItem.init)
        let y = raw["y"] as? Int ?? 0, height = max(1,raw["height"] as? Int ?? 1), view = raw["view"] as? Int ?? 1
        var lines = ["\(raw["title"] as? String ?? "") — \(raw["url"] as? String ?? "")","Seen: \(min(100,(y + view) * 100 / height))% of the page. " + list()]
        if let dialog = raw["dialog"] as? String, !dialog.isEmpty { lines.append("A dialog is open: " + dialog) }
        let near = items.filter(\.inView), far = items.filter { !$0.inView }
        if !near.isEmpty { lines.append("On screen:"); lines += near.map(\.line) }
        if !far.isEmpty { lines.append("Further on the page:"); lines += far.map(\.line) }
        if let hidden = raw["hidden"] as? Int, hidden > 0 { lines.append("\(hidden) more elements are not listed.") }
        return lines.joined(separator:"\n")
    }
    func find(_ text:String) async throws -> String {
        try await gate(Self.say("Looking for “%@”",text))
        let hits = try await page().run("return vx.seek(text)",["text":text]) as? [[String:Any]] ?? []
        guard !hits.isEmpty else { return "Not found on this page." }
        return hits.map { PageItem($0).line + (($0["role"] as? String) == "text" ? ": " + ($0["text"] as? String ?? "") : "") }.joined(separator:"\n")
    }
    /// The picture as words and places, for pages that draw what they do not say.
    func look() async throws -> String {
        try await gate(Self.say("Looking at the page"))
        let page = try page()
        guard let image = await page.picture(), let bitmap = image.cgImage else { throw AgentProblem("The page could not be drawn.") }
        let seen = await PageEyes.read(bitmap,size:page.view.bounds.size)
        return "What is drawn, with the middle of each piece as x,y:\n" + (seen.isEmpty ? "No words were recognised." : seen.map { "\(Int($0.at.x)),\(Int($0.at.y)) \($0.text)" }.joined(separator:"\n"))
    }
    func extract(_ fields:[String]) async throws -> String {
        try await gate(Self.say("Collecting details"))
        let raw = try await page().run("return vx.extract(fields)",["fields":fields]) as? [String:Any] ?? [:]
        guard let data = try? JSONSerialization.data(withJSONObject:raw,options:[.sortedKeys,.withoutEscapingSlashes]) else { throw AgentProblem("Nothing could be collected.") }
        return String(decoding:data,as:UTF8.self)
    }

    // MARK: Acting, and checking what came of it

    /// Moves the pointer onto an element, where it really is now.
    @discardableResult private func aim(_ ref:String,text:String = "",on page:BrowserPage) async throws -> PageItem {
        guard let raw = try await page.run("return await vx.locate(ref,text)",["ref":ref,"text":text]) as? [String:Any], raw["gone"] == nil else { throw AgentProblem("That element is no longer on the page. Take a new browser_snapshot.") }
        if page === current { await glide(CGPoint(x:raw["x"] as? Double ?? 0,y:raw["y"] as? Double ?? 0)) }
        if let cover = raw["hit"] as? String, !cover.isEmpty { throw AgentProblem("Something covers it: \(cover). Close that first.") }
        return PageItem(raw)
    }
    private func glide(_ point:CGPoint) async {
        let far = pointer.map { hypot($0.x - point.x,$0.y - point.y) } ?? 200
        pointer = point
        // The drawing takes this long, and the press comes after it.
        try? await Task.sleep(for:.milliseconds(UIAccessibility.isReduceMotionEnabled ? 40 : Int(180 + min(320,far * 0.5))))
    }
    private func write(_ text:String,into ref:String,on page:BrowserPage) async throws {
        typing = true
        defer { typing = false }
        let letters = Array(text), step = max(1,letters.count / 28)
        for end in stride(from:step,through:letters.count + step - 1,by:step) {
            try Task.checkCancellation()
            let last = end >= letters.count
            let ok = try await page.run("return vx.type(ref,value,last)",["ref":ref,"value":String(letters.prefix(end)),"last":last]) as? Bool
            guard ok == true || !last else { throw AgentProblem("The field did not take the text.") }
            try await Task.sleep(for:.milliseconds(page === current ? 34 : 4))
        }
    }
    /// Does one thing, then compares the page with how it was.
    private func act(_ page:BrowserPage,_ what:() async throws -> Void) async throws -> String {
        let before = try await page.state(), count = tabs.count
        try await what()
        try await page.settle(10,quiet:320)
        if tabs.count > count, let fresh = current { try await fresh.settle(15); note(fresh); return "It opened a new tab.\n" + (try await describe(fresh,40)) }
        if page.document != nil { note(page); return "It opened a document. Use browser_read." }
        let after = try await page.state()
        note(page)
        if before["url"] as? String != after["url"] as? String { try await human(page); return "It opened another page.\n" + (try await describe(page,40)) }
        let changed = (after["changes"] as? Int ?? 0) - (before["changes"] as? Int ?? 0)
        return (changed > 0 || before["y"] as? Int != after["y"] as? Int ? "The page changed." : "Nothing on the page changed. It may not have worked.") + "\n" + (try await describe(page,40))
    }
    private func clear(_ verdict:BrowserRules.Verdict,_ item:PageItem,_ page:BrowserPage) async throws {
        switch verdict {
        case .go: return
        case .no(let why): throw AgentProblem(why)
        case .person: try await hand(Self.say("Only you should fill this in."))
        case .ask(let reason):
            guard reason != .sign else { try await hand(Self.say("Sign in yourself, then hand the page back.")); throw AgentProblem("The person used the page. Take a new browser_snapshot and go on from there.") }
            try await confirm(Self.say("ask." + reason.rawValue),[.init(icon:"globe",text:item.name.isEmpty ? Self.say("Unnamed button") : item.name,detail:page.url?.host() ?? "")],Self.say("Press it"),caution:Self.say("This may have an effect outside this page."),destructive:reason == .delete)
        }
    }
    func click(ref:String,text:String,at point:CGPoint?) async throws -> String {
        try await gate(Self.say("Pressing"))
        let page = try page()
        var item:PageItem
        if let point {
            guard let raw = try await page.run("return vx.at(x,y)",["x":point.x,"y":point.y]) as? [String:Any], raw["gone"] == nil else { throw AgentProblem("Nothing is there.") }
            item = PageItem(raw)
            await glide(point)
        } else { item = try await aim(ref,text:text,on:page) }
        doing = item.name.isEmpty ? Self.say("Pressing") : Self.say("Pressing “%@”",String(item.name.prefix(40)))
        try await clear(BrowserRules.press(item,on:page.url,mode:mode,trusted:settings.trusts(page.url)),item,page)
        return try await act(page) {
            presses += 1
            guard try await page.run("return vx.click(ref)",["ref":item.ref]) as? Bool == true else { throw AgentProblem("That element is no longer on the page. Take a new browser_snapshot.") }
        }
    }
    func type(_ words:String,ref:String,label:String,enter:Bool) async throws -> String {
        try await gate(Self.say("Typing"))
        let page = try page(), item = try await aim(ref,text:label,on:page)
        try await clear(BrowserRules.type(item,mode:mode),item,page)
        if item.secret { return "The person filled it in. Take a new browser_snapshot." }
        return try await act(page) {
            try await write(words,into:item.ref,on:page)
            if enter {
                if item.form == "post" { try await clear(BrowserRules.press(submit(item),on:page.url,mode:mode,trusted:settings.trusts(page.url)),submit(item),page) }
                _ = try await page.run("return vx.key('Enter')")
            }
        }
    }
    private func submit(_ item:PageItem) -> PageItem { var item = item; item.submits = true; item.role = "button"; return item }
    func press(_ key:String) async throws -> String {
        try await gate(Self.say("Pressing “%@”",key))
        let page = try page()
        if ["Enter"," "].contains(key), let raw = try await page.run("const s=vx.state();return s.focus?await vx.locate(s.focus):null") as? [String:Any] {
            var item = PageItem(raw)
            if item.role == "field" { item = submit(item) }
            try await clear(BrowserRules.press(item,on:page.url,mode:mode,trusted:settings.trusts(page.url)),item,page)
        }
        return try await act(page) { _ = try await page.run("return vx.key(name)",["name":key]) }
    }
    func select(_ option:String,ref:String,label:String) async throws -> String {
        try await gate(Self.say("Choosing “%@”",option))
        let page = try page(), item = try await aim(ref,text:label,on:page)
        try await clear(BrowserRules.type(item,mode:mode),item,page)
        return try await act(page) { guard try await page.run("return vx.choose(ref,want)",["ref":item.ref,"want":option]) as? String != nil else { throw AgentProblem("There is no such choice. The choices are: " + item.options.joined(separator:", ")) } }
    }
    func scroll(_ way:String,ref:String) async throws -> String {
        try await gate(Self.say("Scrolling"))
        let page = try page()
        pointer = nil
        let moved = try await page.run("return await vx.scroll(way,ref)",["way":way,"ref":ref]) as? [String:Any] ?? [:]
        try await page.settle(4,quiet:250)
        return ((moved["moved"] as? Int ?? 1) == 0 ? "It cannot scroll further.\n" : "") + (try await describe(page,40))
    }
    func wait(_ text:String,seconds:Double) async throws -> String {
        try await gate(Self.say("Waiting for the page"))
        let page = try page(), end = ContinuousClock.now + .seconds(min(max(seconds,1),30))
        while .now < end {
            if text.isEmpty { try await page.settle(min(seconds,10)); return try await describe(page,40) }
            if let hits = try await page.run("return vx.seek(text).length",["text":text]) as? Int, hits > 0 { return "It is there.\n" + (try await describe(page,40)) }
            try await Task.sleep(for:.milliseconds(250))
        }
        throw AgentProblem("It did not appear.")
    }

    // MARK: Files

    static var folder:URL { URL.documentsDirectory.appending(path:"Downloads") }
    private func keep(_ name:String,_ from:URL?,_ size:Int64) async -> URL? {
        guard settings.downloads != .never else { return nil }
        if settings.downloads == .ask {
            let detail = [from?.host() ?? "",size > 0 ? size.formatted(.byteCount(style:.file)) : ""].filter { !$0.isEmpty }.joined(separator:", ")
            guard (try? await confirm(Self.say("Download this file?"),[.init(icon:"arrow.down.doc",text:name,detail:detail)],Self.say("Download"))) != nil else { return nil }
        }
        try? FileManager.default.createDirectory(at:Self.folder,withIntermediateDirectories:true)
        return Self.folder
    }
    func download(_ text:String,ref:String) async throws -> URL {
        guard settings.downloads != .never else { throw AgentProblem("The person does not allow downloads. They can change it in Settings, Intelligence, Browsing.") }
        try await gate(Self.say("Downloading"))
        let page = current == nil ? try tab() : current!
        var target = Self.address(text)
        if target == nil, !ref.isEmpty { target = URL(string:try await aim(ref,on:page).href) }
        guard let target, ["http","https"].contains(target.scheme ?? "") else { throw AgentProblem("Give the address of the file, or the ref of a link to it.") }
        if let no = page.permits(target) { throw AgentProblem(no) }
        var done:URL?
        page.wantsFile = true
        page.saved = { done = $0 }
        defer { page.wantsFile = false; page.saved = nil }
        let task = await page.view.startDownload(using:URLRequest(url:target))
        task.delegate = page
        while done == nil { try Task.checkCancellation(); if stopped { _ = await task.cancel(); throw AgentProblem("Stopped.") }; if let fault = page.fault { throw AgentProblem(fault) }; try await Task.sleep(for:.milliseconds(150)) }
        return done!
    }

    nonisolated static func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.web) : L10n.filled(key,table:.web,values) }
}
enum TouchSignal { @MainActor static func ask() { UINotificationFeedbackGenerator().notificationOccurred(.warning) } }
