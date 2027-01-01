import Foundation
import Network
import CryptoKit
import Security

enum AINetPolicy {
    static func destination(_ request:URLRequest,_ provider:AIProvider) throws -> AIProvider {
        if allows(request.url,provider) { return provider }
        guard request.httpMethod == "POST", let url = request.url, url.scheme == "https",
              let host = url.host()?.lowercased(), url.user == nil, url.password == nil, url.fragment == nil
        else { throw AIWireFault.denied }
        let permitted:Bool
        switch provider.auth {
        case .oauth(let auth): permitted = URL(string:auth.token) == url
        case .google: permitted = url.absoluteString == "https://oauth2.googleapis.com/token"
        case .aws:
            let region = provider.place["region"] ?? ""
            let suffix = region.hasPrefix("cn-") ? "amazonaws.com.cn" : "amazonaws.com"
            let regional = !region.isEmpty && region.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
                && host == "sts.\(region).\(suffix)"
            permitted = (host == "sts.amazonaws.com" || regional) && url.port == nil && url.query == nil
                && ["","/"].contains(url.path)
        default: permitted = false
        }
        guard permitted else { throw AIWireFault.denied }
        var token = provider
        token.base = "https://" + host
        // A leaf pin for the inference host cannot authenticate a distinct token issuer.
        token.network.pin = nil
        return token
    }
    static func allows(_ url:URL?,_ p:AIProvider) -> Bool {
        guard let url, let base = URL(string:p.base), let host = url.host()?.lowercased(),
              !host.isEmpty, host == base.host()?.lowercased(), url.user == nil, url.password == nil,
              let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "https" || scheme == "wss" { return true }
        return (scheme == "http" || scheme == "ws") && ["http","ws"].contains(base.scheme?.lowercased() ?? "")
            && p.reach != .internet && p.network.plain && p.network.pin == nil
    }
    static func proxy(_ raw:String) throws -> ProxyConfiguration {
        let bad = AIFault(.setup,"Invalid proxy address.",field:"proxy")
        guard let url = URLComponents(string:raw), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              ["","/"].contains(url.path), let scheme = url.scheme?.lowercased(),
              let port = UInt16(exactly:url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : 1080)),
              port > 0, let endpointPort = NWEndpoint.Port(rawValue:port) else { throw bad }
        let endpoint = NWEndpoint.hostPort(host:NWEndpoint.Host(host),port:endpointPort)
        switch scheme {
        case "http","https": return ProxyConfiguration(httpCONNECTProxy:endpoint,tlsOptions:scheme == "https" ? .init() : nil)
        case "socks5": return ProxyConfiguration(socksv5Proxy:endpoint)
        default: throw bad
        }
    }
    static func pin(_ raw:String) throws -> Data {
        let s = raw.hasPrefix("sha256/") ? String(raw.dropFirst(7)) : raw
        guard let bytes = Data(base64Encoded:s), bytes.count == 32 else { throw AIFault(.setup,"Invalid public key pin.",field:"pin") }
        return bytes
    }
    // Hash the original DER SubjectPublicKeyInfo, including its algorithm parameters.
    static func digest(_ cert:Data) -> Data? {
        func tlv(_ input:Data,_ tag:UInt8? = nil) -> (body:Data,rest:Data)? {
            guard input.count >= 2, tag == nil || tag == input.first else { return nil }
            var rest = input.dropFirst()
            let first = Int(rest.removeFirst())
            var size = first
            if first >= 128 {
                let width = first - 128
                guard (1...4).contains(width), rest.count >= width else { return nil }
                size = rest.prefix(width).reduce(0) { $0 << 8 | Int($1) }
                rest = rest.dropFirst(width)
            }
            guard rest.count >= size else { return nil }
            return (rest.prefix(size),rest.dropFirst(size))
        }
        guard let outer = tlv(cert,48), var body = tlv(outer.body,48)?.body else { return nil }
        if body.first == 160 {
            guard let version = tlv(body) else { return nil }
            body = version.rest
        }
        for tag:UInt8 in [2,48,48,48,48] {
            guard let field = tlv(body,tag) else { return nil }
            body = field.rest
        }
        guard let key = tlv(body,48) else { return nil }
        return Data(SHA256.hash(data:body.prefix(body.count-key.rest.count)))
    }
}

actor AINetGate {
    private let parallel:Int, capacity:Double
    private var active = 0, tokens:Double, last = ContinuousClock.now
    private var queue = [(UUID,CheckedContinuation<Void,Error>)]()
    private var timer:Task<Void,Never>?
    init(_ network:AINetwork) {
        parallel = max(network.parallel,1)
        capacity = Double(max(network.pace ?? 0,0))
        tokens = capacity
    }
    func acquire() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                queue.append((id,continuation))
                drain()
            }
        } onCancel: { Task { await self.remove(id) } }
        if Task.isCancelled { release(); throw AIWireFault.cancelled }
    }
    func release() { active -= 1; drain() }
    private func remove(_ id:UUID) {
        if let i = queue.firstIndex(where:{ $0.0 == id }) {
            queue.remove(at:i).1.resume(throwing:AIWireFault.cancelled)
            drain()
        }
    }
    private func drain() {
        timer?.cancel()
        timer = nil
        let now = ContinuousClock.now, elapsed = (now-last).components
        last = now
        tokens = min(capacity,tokens+(Double(elapsed.seconds)+Double(elapsed.attoseconds)/1e18)*capacity/60)
        while !queue.isEmpty && active < parallel {
            if capacity > 0 {
                if tokens < 1 {
                    let wait = (1-tokens)*60/capacity
                    timer = Task { [weak self] in
                        do { try await Task.sleep(for:.seconds(wait)) } catch { return }
                        await self?.drain()
                    }
                    return
                }
                tokens -= 1
            }
            active += 1
            queue.removeFirst().1.resume()
        }
    }
}
