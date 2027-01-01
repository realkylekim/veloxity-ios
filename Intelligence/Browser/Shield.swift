import Foundation
import WebKit

/// Keeps advertising, trackers and nuisances out of the pages of the built-in browser. WebKit applies the rules itself,
/// before anything is asked from the network, and tells nobody what it blocked.
@MainActor final class Shield {
    static let shared = Shield()
    enum Part:String,CaseIterable {
        case secure, easylist, easyprivacy, annoyance = "fanboy-annoyance", ads = "easylist-hide", trackers = "easyprivacy-hide", nuisances = "fanboy-annoyance-hide"
        /// Asked for by which setting. The first part always applies.
        func applies(_ set:BrowserSettings) -> Bool {
            switch self { case .secure: true; case .easylist,.easyprivacy,.ads,.trackers: set.shield; case .annoyance,.nuisances: set.calm }
        }
    }
    private var ready:[Part:WKContentRuleList] = [:]
    private var work:[Part:Task<WKContentRuleList?,Never>] = [:]

    static let versions:[String:String] = Bundle.main.url(forResource:"versions",withExtension:"json").flatMap { try? Data(contentsOf:$0) }.flatMap { try? JSONDecoder().decode([String:String].self,from:$0) } ?? [:]
    /// The day of the lists, as their makers wrote it.
    static var day:Date? {
        guard let text = versions["easylist"]?.prefix(8), text.count == 8 else { return nil }
        return try? Date(String(text),strategy:Date.ParseStrategy(format:"\(year:.defaultDigits)\(month:.twoDigits)\(day:.twoDigits)",locale:Locale(identifier:"en_US_POSIX"),timeZone:.gmt))
    }

    /// An address without encryption is asked for with it. Hidden services have their own.
    nonisolated static let secure = #"[{"trigger":{"url-filter":"^http://"},"action":{"type":"make-https"}},{"trigger":{"url-filter":"^http://[^/:]+\\.onion[:/]"},"action":{"type":"ignore-previous-rules"}}]"#
    nonisolated private static func text(_ part:String) -> String? {
        if part == Part.secure.rawValue { return secure }
        guard let url = Bundle.main.url(forResource:part,withExtension:"rules"), let packed = try? NSData(contentsOf:url), let data = try? packed.decompressed(using:.zlib) else { return nil }
        return String(decoding:data as Data,as:UTF8.self)
    }
    /// Compiled once for each version of the lists. WebKit keeps the result.
    func list(_ part:Part) async -> WKContentRuleList? {
        if let done = ready[part] { return done }
        let job = work[part] ?? Task {
            guard let store = WKContentRuleListStore.default() else { return nil }
            let name = "vx.\(part.rawValue).\(Self.versions[part.rawValue.replacingOccurrences(of:"-hide",with:"")] ?? "1").2"
            if let old = try? await store.contentRuleList(forIdentifier:name) { return old }
            guard let text = await Task.detached(priority:.utility,operation:{ Self.text(part.rawValue) }).value else { return nil }
            do { return try await store.compileContentRuleList(forIdentifier:name,encodedContentRuleList:text) } catch { assertionFailure("\(part): \(error)"); return nil }
        }
        work[part] = job
        let made = await job.value
        ready[part] = made; work[part] = nil
        return made
    }
    /// Makes the lists before they are needed, and drops those of older versions.
    func prepare() async {
        for part in Part.allCases { _ = await list(part) }
        guard ready.count == Part.allCases.count, let store = WKContentRuleListStore.default() else { return }
        let now = Set(ready.values.compactMap(\.identifier))
        for old in await store.availableIdentifiers() ?? [] where old.hasPrefix("vx.") && !now.contains(old) { try? await store.removeContentRuleList(forIdentifier:old) }
    }
    /// Puts the right rules on a page before it opens an address.
    func cover(_ page:WKUserContentController,for url:URL?,settings:BrowserSettings) async {
        let spared = url?.host().map { host in settings.unshielded.contains { BrowserSettings.covers($0,host.lowercased()) } } ?? false
        var wanted:[WKContentRuleList] = []
        for part in Part.allCases where part.applies(settings) && (part == .secure || !spared) { if let one = await list(part) { wanted.append(one) } }
        page.removeAllContentRuleLists()
        wanted.forEach(page.add)
    }
}
