import Combine
import Foundation
import Security

@MainActor final class LocalServers:ObservableObject {
    typealias ID = LocalServer.ID
    typealias Probe = @MainActor (URL) async -> Answer?
    struct Answer:Sendable {
        let status:Int
        var headers:[String:String] = [:], body = ""

        var site:Bool {
            if status == 426 || status == 101 { return false }
            guard status == 400 else { return true }
            let text = body.lowercased()
            return !text.contains("websocket") && !text.contains("upgrade required") && !text.contains("invalid upgrade") &&
                !headers.keys.contains { $0.lowercased() == "upgrade" || $0.lowercased().hasPrefix("sec-websocket-") }
        }
        var title:String {
            guard let start = body.range(of:#"(?i)<title(?:\s[^>]*)?>"#,options:.regularExpression),
                  let end = body[start.upperBound...].range(of:"</title>",options:.caseInsensitive) else { return "" }
            return body[start.upperBound..<end.lowerBound].prefix(512).split(whereSeparator:\.isWhitespace).joined(separator:" ")
                .replacingOccurrences(of:"&lt;",with:"<").replacingOccurrences(of:"&gt;",with:">")
                .replacingOccurrences(of:"&quot;",with:"\"").replacingOccurrences(of:"&#39;",with:"'")
                .replacingOccurrences(of:"&amp;",with:"&")
        }
    }

    static let shared = LocalServers()
    @Published private(set) var all:[LocalServer] = []
    var arrived:((LocalServer)->Void)?, returned:((LocalServer)->Void)?
    private let probe:Probe, now:()->Date, sleep:(TimeInterval) async throws -> Void
    private var ignored = Set<ID>(), listeners:[ID:LocalServer] = [:]
    private var jobs:[ID:Task<Void,Never>] = [:], expiry:[ID:Task<Void,Never>] = [:]
    private var busy = 0, waiting:[(ID,CheckedContinuation<Bool,Never>)] = []

    init(probe:@escaping Probe = { await Loopback.get($0) },now:@escaping ()->Date = Date.init,
         sleep:@escaping (TimeInterval) async throws -> Void = { try await Task.sleep(for:.seconds($0)) }) {
        self.probe = probe; self.now = now; self.sleep = sleep
    }
    func servers(of computer:UUID) -> [LocalServer] { all.filter { $0.computer == computer } }
    func ignore(port:Int,of computer:UUID) {
        let id = ID(computer:computer,port:port)
        ignored.insert(id); remove(id)
    }
    func forget(computer:UUID) {
        for id in Set(listeners.keys).union(all.map(\.id)) where id.computer == computer { remove(id) }
        ignored = ignored.filter { $0.computer != computer }
    }
    private func cancel(_ id:ID) {
        jobs.removeValue(forKey:id)?.cancel()
        if let index = waiting.firstIndex(where:{ $0.0 == id }) { waiting.remove(at:index).1.resume(returning:false) }
    }
    private func remove(_ id:ID) {
        cancel(id); expiry.removeValue(forKey:id)?.cancel()
        listeners[id] = nil; all.removeAll { $0.id == id }
    }
    func heard(computer:UUID,pid:Int,port:Int,open:Bool,program:String) {
        let id = ID(computer:computer,port:port)
        guard (1...65535).contains(port), !ignored.contains(id) else { return }
        if !open {
            guard let old = listeners[id], old.pid == pid || pid == 0 else { return }
            cancel(id); listeners[id] = nil
            guard let index = all.firstIndex(where:{ $0.id == id }) else { return }
            all[index].state = .stopped
            expire(id)
            return
        }
        let commands = LocalServer.commands(program), exe = commands.first ?? ""
        if exe == "xvnc" || exe.hasPrefix("sshd") || exe.hasPrefix("dbus") || exe.hasPrefix("dot-") ||
            (port == 9229 && ["node","nodejs"].contains(exe)) { remove(id); return }
        if let old = listeners[id], old.pid == pid, old.program == program { return }
        listeners[id] = LocalServer(computer:computer,port:port,pid:pid,program:program,since:now())
        if let index = all.firstIndex(where:{ $0.id == id }) { all[index].state = .starting }
        start(id,retry:true)
    }
    private func expire(_ id:ID) {
        expiry[id]?.cancel()
        expiry[id] = Task { [weak self,sleep] in
            do { try await sleep(600) } catch { return }
            guard !Task.isCancelled else { return }
            self?.remove(id)
        }
    }
    func check(_ id:ID) async {
        guard listeners[id] != nil || all.contains(where:{ $0.id == id }) else { return }
        start(id,retry:false)
        await jobs[id]?.value
    }
    private func start(_ id:ID,retry:Bool) {
        cancel(id)
        jobs[id] = Task { [weak self,now,sleep] in
            let start = now()
            for delay in retry ? [0.0,0.4,1,2,4,8,15] : [0.0] {
                let left = delay - now().timeIntervalSince(start)
                // Do not replay missed deadlines in a burst after a timeout.
                if delay > 0 && delay < 15 && left < 0 { continue }
                if left > 0 { do { try await sleep(left) } catch { return } }
                guard !Task.isCancelled, let self else { return }
                let done = await self.attempt(id)
                guard !Task.isCancelled else { return }
                if done { self.jobs[id] = nil; return }
            }
            guard let self, !Task.isCancelled else { return }
            self.jobs[id] = nil
            if let index = self.all.firstIndex(where:{ $0.id == id }) {
                self.all[index].state = self.expiry[id] == nil ? .failing(0) : .stopped
            }
        }
    }

    // Release the slot between attempts so one slow service cannot hold up all later ports.
    private func acquire(_ id:ID) async -> Bool {
        if busy < 4 { busy += 1; return true }
        return await withCheckedContinuation { waiting.append((id,$0)) }
    }
    private func release() {
        if waiting.isEmpty { busy -= 1 } else { waiting.removeFirst().1.resume(returning:true) }
    }
    private func attempt(_ id:ID) async -> Bool {
        guard var server = listeners[id] ?? all.first(where:{ $0.id == id }), await acquire(id) else { return true }
        defer { release() }
        for scheme in ["http","https"] {
            server.scheme = scheme
            var fallback:Answer?
            for host in ["localhost","127.0.0.1"] {
                guard !Task.isCancelled else { return true }
                server.host = host
                let answer = await probe(server.address)
                guard !Task.isCancelled else { return true }
                // A host allowlist may reject localhost while accepting the numeric address.
                if host == "localhost", let answer, [400,403,421].contains(answer.status) {
                    fallback = answer; continue
                }
                guard var result = answer ?? fallback else { continue }
                if let fallback, answer == nil || result.status >= 400 {
                    result = fallback; server.host = "localhost"
                }
                // Some TLS servers return a plain HTTP explanation before closing.
                if scheme == "http", result.status == 400 {
                    let reason = result.body.lowercased()
                    if reason.contains("plain http request was sent to https") || reason.contains("http request to an https server") { break }
                }
                guard result.site else {
                    if expiry[id] != nil, let index = all.firstIndex(where:{ $0.id == id }) { all[index].state = .stopped }
                    else { all.removeAll { $0.id == id } }
                    return true
                }
                server.kind = LocalServer.recognise(program:server.program,headers:result.headers,body:result.body)
                server.title = result.title
                server.state = result.status >= 400 ? .failing(result.status) : .ready
                let back = expiry.removeValue(forKey:id)
                back?.cancel()
                if listeners[id] == nil { server.since = now() }
                listeners[id] = server
                if let index = all.firstIndex(where:{ $0.id == id }) {
                    all[index] = server
                    if back != nil { returned?(server) }
                } else { all.append(server); arrived?(server) }
                return true
            }
        }
        return false
    }
}

/// Only the fixed loopback addresses above can reach this session. A redirect is itself an answer.
private final class Loopback:NSObject,URLSessionTaskDelegate {
    @concurrent static func get(_ url:URL) async -> LocalServers.Answer? {
        guard !Task.isCancelled, url.host == "localhost" || url.host == "127.0.0.1" else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.httpCookieStorage = nil
        config.urlCredentialStorage = nil; config.urlCache = nil
        config.connectionProxyDictionary = ["HTTPEnable":0,"HTTPSEnable":0,"SOCKSEnable":0,"ProxyAutoConfigEnable":0,"ProxyAutoDiscoveryEnable":0]
        config.timeoutIntervalForResource = 8
        let session = URLSession(configuration:config,delegate:Loopback(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url:url,timeoutInterval:8)
        request.setValue("text/html",forHTTPHeaderField:"Accept")
        guard let (bytes,response) = try? await session.bytes(for:request), let http = response as? HTTPURLResponse else { return nil }
        var headers = [String:String](), data = Data()
        for (key,value) in http.allHeaderFields {
            if let name = key as? String, let text = value as? String { headers[name] = text }
        }
        if http.mimeType != "text/event-stream" {
            do {
                for try await byte in bytes {
                    data.append(byte)
                    if data.count == 65536 { break }
                }
            } catch { /* Even a partial response proves that this port speaks HTTP. */ }
        }
        return LocalServers.Answer(status:http.statusCode,headers:headers,body:String(decoding:data,as:UTF8.self))
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest) async -> URLRequest? { nil }
    func urlSession(_ session:URLSession,task:URLSessionTask,didReceive challenge:URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition,URLCredential?) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           space.host == "localhost" || space.host == "127.0.0.1", let trust = space.serverTrust {
            return (.useCredential,URLCredential(trust:trust))
        }
        return (.performDefaultHandling,nil)
    }
}
