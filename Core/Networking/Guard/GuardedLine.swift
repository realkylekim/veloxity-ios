import Foundation

/// Watches a session of the app: no refused host, no plain text, no bad or Chinese certificate.
class GuardedLine:NSObject,URLSessionTaskDelegate,@unchecked Sendable {
    func urlSession(_ session:URLSession,didCreateTask task:URLSessionTask) {
        guard let url = task.originalRequest?.url, !Self.allows(url) else { return }
        Refusals.shared.note(url.host() ?? "",Wall.shared.refuses(url) ? .wall : .plain)
        task.cancel()
    }
    func urlSession(_ session:URLSession,didReceive challenge:URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition,URLCredential?) { await Self.answer(challenge) }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest) async -> URLRequest? { Self.follow(request) }

    /// The rules every session shares, also those with a delegate of their own.
    static func allows(_ url:URL) -> Bool {
        guard ["http","ws"].contains(url.scheme?.lowercased() ?? "") else { return !Wall.shared.refuses(url) }
        return isHere(url.host() ?? "")
    }
    static func follow(_ request:URLRequest) -> URLRequest? { request.url.map(allows) == true ? request : nil }
    static func answer(_ challenge:URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition,URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling,nil) }
        let host = challenge.protectionSpace.host
        switch await Certificates.judge(trust) {
        case .fine: return (.performDefaultHandling,nil)
        case .broken: Refusals.shared.note(host,.certificate)
        case .chinese(let name): Refusals.shared.note(host,.authority(name))
        }
        return (.cancelAuthenticationChallenge,nil)
    }
    /// This device itself, and a hidden service, which is protected all the way by Tor.
    static func isHere(_ host:String) -> Bool { let host = Wall.plain(host); return ["localhost","127.0.0.1","::1"].contains(host) || host.hasSuffix(".onion") }
}
/// For requests that carry a key. They never follow a redirect.
final class StillLine:GuardedLine,@unchecked Sendable {
    override func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest) async -> URLRequest? { nil }
}

extension URLSession {
    private static let watch = GuardedLine()
    /// Takes the place of `shared`: the same cookies and cache, with every certificate checked.
    static let guarded = URLSession(configuration:.default,delegate:watch,delegateQueue:nil)
    static func guarded(_ set:URLSessionConfiguration) -> URLSession { URLSession(configuration:set,delegate:watch,delegateQueue:nil) }
}

/// What a refused connection was refused for, kept for a moment so that a page can say it.
final class Refusals:@unchecked Sendable {
    enum Reason:Equatable, Sendable { case wall, plain, certificate, authority(String) }
    static let shared = Refusals()
    private let lock = NSLock()
    private var list:[String:(Reason,Date)] = [:]
    func note(_ host:String,_ reason:Reason) {
        lock.withLock {
            if list.count > 400 { list = list.filter { $0.value.1.timeIntervalSinceNow > -120 } }
            list[Wall.plain(host)] = (reason,.now)
        }
    }
    func reason(_ host:String?) -> Reason? {
        guard let host else { return nil }
        if Wall.shared.refuses(host) { return .wall }
        return lock.withLock { list[Wall.plain(host)].flatMap { $0.1.timeIntervalSinceNow > -120 ? $0.0 : nil } }
    }
}
