import Foundation
import WebKit

/// The pages that are open, and the servers behind them. A page stays when its server stops, and comes back with it.
@MainActor final class PreviewDesk:ObservableObject {
    static let shared = PreviewDesk()
    @Published private(set) var pages:[PreviewPage] = []
    @Published var current:UUID?
    /// How each server was started, so that it can be started the same way again.
    struct Recipe:Equatable { var words:[String], folder:String }
    private var recipes:[LocalServer.ID:Recipe] = [:]
    /// Brings a page before the eyes of the person. True when the person asked for it.
    var show:((PreviewPage,Bool)->Void)?
    /// A new server is there, and nobody has looked at it yet.
    @Published private(set) var fresh:LocalServer?
    var page:PreviewPage? { pages.first { $0.id == current } }
    func pages(in place:UUID?) -> [PreviewPage] { pages.filter { $0.place == place } }

    func start() {
        LocalServers.shared.arrived = { [weak self] server in self?.came(server) }
        LocalServers.shared.returned = { [weak self] server in self?.came(server); for page in self?.pages(of:server) ?? [] { page.returned() } }
    }
    private func pages(of server:LocalServer) -> [PreviewPage] { pages.filter { $0.computer == server.computer && $0.port == server.port } }
    private func came(_ server:LocalServer) {
        if pages(of:server).isEmpty { fresh = server; Task { [weak self] in try? await Task.sleep(for:.seconds(14)); if self?.fresh?.id == server.id { self?.fresh = nil } } }
        guard server.pid > 0, let link = linux(server.computer) else { return }
        Task { [weak self] in
            guard let said = try? await link.run("tr '\\0' '\\n' </proc/\(server.pid)/cmdline; echo; echo //; readlink /proc/\(server.pid)/cwd",input:nil,seconds:10,heard:{ _,_ in }) else { return }
            let parts = said.text.components(separatedBy:"\n//\n"), words = parts[0].split(separator:"\n").map(String.init)
            guard parts.count == 2, !words.isEmpty else { return }
            self?.recipes[server.id] = Recipe(words:words,folder:parts[1].trimmingCharacters(in:.whitespacesAndNewlines))
        }
    }
    func seen(_ server:LocalServer? = nil) { if server == nil || fresh?.id == server?.id { fresh = nil } }
    private func linux(_ id:UUID) -> LinuxLink? { ComputerAgent.shared.session(id)?.link as? LinuxLink }

    // MARK: Pages

    /// A page of the same server is taken again. Nobody wants a new tab for every look.
    @discardableResult func open(_ url:URL,on computer:UUID,new:Bool = false,person:Bool = true,place:UUID? = nil) -> PreviewPage {
        if fresh?.port == url.port { fresh = nil }
        if !new, let there = pages.last(where:{ $0.computer == computer && $0.port == (url.port ?? 80) && $0.url.scheme == url.scheme }) {
            if there.url != url || there.fault != nil { there.go(url) }
            current = there.id; show?(there,person); return there
        }
        let page = PreviewPage(url,computer); page.place = place; add(page); page.go(url); show?(page,person); return page
    }
    func child(of parent:PreviewPage,_ set:WKWebViewConfiguration,_ url:URL) -> WKWebView {
        let page = PreviewPage(url,parent.computer,set); page.place = parent.place; page.size = parent.size; add(page); show?(page,true); return page.view
    }
    private func add(_ page:PreviewPage) {
        page.closes = { [weak self,weak page] in if let page { self?.close(page) } }
        pages.append(page); current = page.id
        // Eight pages are a lot for one device. The oldest that nobody looks at goes.
        if pages.count > 8, let old = pages.first(where:{ $0.id != page.id && $0.view.window == nil }) { close(old) }
    }
    func close(_ page:PreviewPage) {
        page.end(); pages.removeAll { $0.id == page.id }
        if current == page.id { current = pages(in:page.place).last?.id ?? pages.last?.id }
    }
    func forget(_ computer:UUID) { for page in pages where page.computer == computer { page.lost(L10n.string("The computer is closed.",table:.computer)) }; if fresh?.computer == computer { fresh = nil }; recipes = recipes.filter { $0.key.computer != computer } }

    /// With the computer goes what its websites kept here: cookies, storage and caches.
    func erase(_ computer:UUID) async {
        for page in pages where page.computer == computer { close(page) }
        // A store can only go once no page holds it any more.
        for _ in 0..<4 { do { try await WKWebsiteDataStore.remove(forIdentifier:computer); return } catch { try? await Task.sleep(for:.milliseconds(400)) } }
    }

    // MARK: Servers

    func server(of page:PreviewPage) -> LocalServer? { LocalServers.shared.servers(of:page.computer).first { $0.port == page.port } }
    func canRestart(_ server:LocalServer) -> Bool { recipes[server.id] != nil && linux(server.computer) != nil }
    func stop(_ server:LocalServer) async throws {
        guard let link = linux(server.computer), server.pid > 1 else { throw AgentProblem("This server cannot be stopped from here.") }
        _ = try await link.run("kill \(server.pid) 2>/dev/null; for i in 1 2 3 4 5 6 7 8; do kill -0 \(server.pid) 2>/dev/null || exit 0; sleep 0.25; done; kill -9 \(server.pid) 2>/dev/null; true",input:nil,seconds:10,heard:{ _,_ in })
    }
    /// The same words in the same folder, in a terminal where its output can be read.
    @discardableResult func restart(_ server:LocalServer) async throws -> ComputerTerminal {
        guard let recipe = recipes[server.id], let session = ComputerAgent.shared.session(server.computer) else { throw AgentProblem("It is not known how this server was started.") }
        if server.state != .stopped { try await stop(server) }
        return try await ShellTools.open("cd " + ShellWords.quote(recipe.folder) + " && exec " + recipe.words.map(ShellWords.quote).joined(separator:" "),session,ComputerAgent.person,title:server.title.isEmpty ? server.kind.displayName : server.title)
    }
}
