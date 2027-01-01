import Foundation

/// How far the assistant may go on the web.
enum BrowserMode:String,Codable,CaseIterable,Sendable,Comparable {
    case disabled, ask, read, interactive, autonomous
    static func < (a:Self,b:Self) -> Bool { allCases.firstIndex(of:a)! < allCases.firstIndex(of:b)! }
}

enum BrowserEngine:String,Codable,CaseIterable,Sendable {
    case google, duckduckgo, duckduckgoHTML, duckduckgoOnion, startpage, startpageOnion
    /// Engines of older versions are read as DuckDuckGo.
    init(from decoder:Decoder) throws { self = Self(rawValue:try decoder.singleValueContainer().decode(String.self)) ?? .duckduckgo }
    var name:String { switch self { case .google: "Google"; case .duckduckgo: "DuckDuckGo"; case .duckduckgoHTML: "DuckDuckGo HTML"; case .duckduckgoOnion: "DuckDuckGo (.onion)"; case .startpage: "Startpage"; case .startpageOnion: "Startpage (.onion)" } }
    /// The results page. The words go straight into its address.
    private var place:(base:String,key:String) {
        switch self {
        case .google: ("https://www.google.com/search","q")
        case .duckduckgo: ("https://duckduckgo.com/","q")
        case .duckduckgoHTML: ("https://html.duckduckgo.com/html/","q")
        case .duckduckgoOnion: ("https://duckduckgogg42xjoc72x3sjasowoarfbgcmvfimaftt6twagswzczad.onion/","q")
        case .startpage: ("https://www.startpage.com/sp/search","query")
        case .startpageOnion: ("http://startpagel6srwcjlue4zgq3zevrujfaow726kjytqbbjyrswwmjzcqd.onion/sp/search","query")
        }
    }
    var home:URL { URL(string:place.base)! }
    func address(for words:String) -> URL {
        var parts = URLComponents(string:place.base)!
        // A plus means a space to a search page, so a real plus is written out.
        parts.percentEncodedQuery = place.key + "=" + (words.addingPercentEncoding(withAllowedCharacters:.alphanumerics.union(.init(charactersIn:"-._~"))) ?? "")
        return parts.url!
    }
    /// Only reachable inside Tor.
    var onion:Bool { self == .duckduckgoOnion || self == .startpageOnion }
    /// What to try after this one. A search that began in Tor stays there.
    func others(tor:Bool) -> [Self] { (tor ? [.duckduckgoOnion,.duckduckgoHTML,.startpageOnion] : [.duckduckgoHTML,.duckduckgo,.startpage]).filter { $0 != self } }
}

struct BrowserSettings:Codable,Equatable,Sendable {
    enum Downloads:String,Codable,CaseIterable,Sendable { case never, ask, allow }
    var mode = BrowserMode.ask
    /// Sites the assistant may work on without asking, in autonomous mode.
    var allow:[String] = []
    var block:[String] = []
    /// Nothing outside the allowed sites is opened.
    var onlyAllowed = false
    /// Nothing about where it went is kept.
    var secret = false
    /// Keeps cookies between answers. Off means every answer starts with an empty browser.
    var keeps = false
    var cookies = true
    var scripts = true
    var scriptless:[String] = []
    /// Advertising and trackers are blocked.
    var shield = true
    /// Cookie notices, pop-ups and other nuisances are hidden.
    var calm = true
    /// Sites that load as they are.
    var unshielded:[String] = []
    var downloads = Downloads.ask
    var engine = BrowserEngine.duckduckgo
    /// Every page goes through Tor. An onion engine needs it anyway.
    var tor = false
    /// A lower limit for one Dot. No entry follows the general one.
    var dots:[String:BrowserMode] = [:]
    var seconds = 300
    var steps = 40

    var throughTor:Bool { tor || engine.onion }

    init() {}
    /// Settings saved before an entry existed keep everything else.
    init(from decoder:Decoder) throws {
        let box = try decoder.container(keyedBy:CodingKeys.self)
        func get<T:Decodable>(_ key:CodingKeys,_ old:T) -> T { (try? box.decodeIfPresent(T.self,forKey:key)) ?? old }
        mode = get(.mode,mode); allow = get(.allow,allow); block = get(.block,block); onlyAllowed = get(.onlyAllowed,onlyAllowed)
        secret = get(.secret,secret); keeps = get(.keeps,keeps); cookies = get(.cookies,cookies); scripts = get(.scripts,scripts)
        scriptless = get(.scriptless,scriptless); downloads = get(.downloads,downloads); engine = get(.engine,engine); tor = get(.tor,tor)
        shield = get(.shield,shield); calm = get(.calm,calm); unshielded = get(.unshielded,unshielded)
        dots = get(.dots,dots); seconds = get(.seconds,seconds); steps = get(.steps,steps)
    }
    static let key = "browser.settings"
    static func load(_ store:UserDefaults = .standard) -> Self { store.data(forKey:key).flatMap { try? JSONDecoder().decode(Self.self,from:$0) } ?? Self() }
    func save(_ store:UserDefaults = .standard) { store.set(try? JSONEncoder().encode(self),forKey:Self.key) }
    static func edit(_ change:(inout Self)->Void) { var now = load(); change(&now); now.save(); NotificationCenter.default.post(name:.browserChanged,object:nil) }

    func mode(for agent:String) -> BrowserMode { min(mode,dots[agent] ?? .autonomous) }
    func allows(_ url:URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return url.absoluteString == "about:blank" }
        if Wall.shared.refuses(host) { return false }
        if block.contains(where:{ Self.covers($0,host) }) { return false }
        return !onlyAllowed || allow.contains { Self.covers($0,host) } || Self.covers(engine.home.host()!,host)
    }
    func trusts(_ url:URL?) -> Bool { url?.host().map { host in allow.contains { Self.covers($0,host.lowercased()) } } ?? false }
    func runsScripts(_ url:URL) -> Bool { scripts && !(url.host().map { host in scriptless.contains { Self.covers($0,host.lowercased()) } } ?? false) }
    /// A site covers the names under it, and never a name that only ends the same.
    static func covers(_ site:String,_ host:String) -> Bool { let site = clean(site) ?? site; return host == site || host.hasSuffix("." + site) }
    /// What someone typed, reduced to the name of the site.
    static func clean(_ text:String) -> String? {
        var text = text.trimmingCharacters(in:.whitespaces).lowercased()
        if !text.contains("://") { text = "https://" + text }
        guard let host = URL(string:text)?.host(), host.contains("."), !host.hasSuffix(".") else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
extension Notification.Name { static let browserChanged = Notification.Name("browser.changed") }

/// Where the assistant went. Kept on this device only.
struct BrowserVisit:Codable,Identifiable,Equatable,Sendable {
    var id = UUID()
    var title:String, url:String
    var at = Date()
    private static var file:URL { URL.applicationSupportDirectory.appending(path:"browser-visits.json") }
    private static let line = NSLock()
    static func all() -> [Self] { line.withLock { (try? Data(contentsOf:file)).flatMap { try? JSONDecoder().decode([Self].self,from:$0) } ?? [] } }
    static func add(_ visit:Self) {
        var list = all()
        if list.first?.url == visit.url { return }
        list.insert(visit,at:0)
        line.withLock { try? JSONEncoder().encode(Array(list.prefix(500))).write(to:file,options:[.atomic,.completeFileProtection]) }
    }
    static func erase() { line.withLock { try? FileManager.default.removeItem(at:file) } }
}
