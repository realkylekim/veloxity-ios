import Foundation

enum AIBuilderHTTP {
    static let invalid = AIFault(.setup,"Invalid service address or request field.")
    static let large = AIFault(.tooLong,"Response size limit reached.")
    static let unreadable = AIFault(.unreadable,"Unexpected response format.")
    static let denied = AIFault(.notAllowed,"Destination not allowed.")
    static func header(_ name:String,_ value:String) throws {
        guard !name.isEmpty, name.utf8.allSatisfy({ (33...126).contains($0) && !"()<>@,;:\\\"/[]?={} ".utf8.contains($0) }),
              !["host","content-length","connection","transfer-encoding","upgrade","proxy-authorization","te","trailer"].contains(name.lowercased()),
              !value.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else { throw invalid }
    }
    static func address(_ base:String) throws -> URLComponents {
        guard base.utf8.count <= 8192, !base.contains("\\"), let c = URLComponents(string:base),
              ["http","https","ws","wss"].contains(c.scheme?.lowercased()),let h = c.host,!h.isEmpty,
              c.user == nil,c.password == nil,c.fragment == nil,c.query == nil,
              (1...65535).contains(c.port ?? 443),c.url != nil else { throw invalid }
        return c
    }
    static func origin(_ url:URL?) -> String? {
        guard let url,let c = URLComponents(url:url,resolvingAgainstBaseURL:false),let h = c.host,
              c.user == nil,c.password == nil,let scheme = c.scheme?.lowercased() else { return nil }
        return "\(scheme):\(h.lowercased()):\(c.port ?? (["https","wss"].contains(scheme) ? 443 : 80))"
    }
    static func check(_ request:URLRequest,_ response:HTTPURLResponse) throws {
        guard origin(request.url) == origin(response.url) else { throw denied }
        guard (200..<300).contains(response.statusCode) else { throw AIFault(.rejected,"Request refused.",status:response.statusCode) }
    }
    static func validate(_ p:AIProvider) throws {
        let c = try address(p.base)
        if ["ws","http"].contains(c.scheme?.lowercased()), !p.network.plain || p.reach == .internet { throw denied }
    }
    static func request(_ p:AIProvider,_ path:String,_ method:String = "GET",_ headers:[String:String] = [:],socket:Bool = false) throws -> URLRequest {
        var c = try address(p.base)
        guard ["GET","POST","PUT","PATCH","DELETE","HEAD"].contains(method),!path.hasPrefix("//"),
              !path.contains("\\"),!path.contains("://"),!path.contains("#"),
              let part = URLComponents(string:path),part.scheme == nil,part.host == nil,
              !part.path.split(separator:"/").contains("..") else { throw invalid }
        if socket { c.scheme = ["https","wss"].contains(c.scheme?.lowercased()) ? "wss" : "ws" }
        if !path.isEmpty {
            if c.percentEncodedPath.hasSuffix("/") { c.percentEncodedPath.removeLast() }
            c.percentEncodedPath += (part.percentEncodedPath.hasPrefix("/") ? "" : "/") + part.percentEncodedPath
        }
        let q = (part.queryItems ?? []) + p.query.keys.sorted().map { URLQueryItem(name:$0,value:p.query[$0]) }
        if !q.isEmpty { c.queryItems = q }
        guard let url = c.url else { throw invalid }
        var r = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:p.network.timeout)
        r.httpShouldHandleCookies = false; r.httpMethod = method
        for fields in [p.headers,headers] {
            for (k,v) in fields { try header(k,v); r.setValue(v,forHTTPHeaderField:k) }
        }
        return r
    }
    static func json(_ bytes:Data) throws -> AIJSON {
        guard bytes.count <= 64 << 20 else { throw large }
        guard let v = try? AIJSON(data:bytes) else { throw unreadable }
        return v
    }
    static func safe(_ error:any Error) -> AIFault {
        if Task.isCancelled || error is CancellationError { return .init(.cancelled,"Request cancelled.") }
        if let f = error as? AIFault { return f }
        return .init((error as? URLError)?.code == .timedOut ? .timeout : .offline,"Connection failed.")
    }
}

enum AICustomAuth {
    static func apply(_ original:URLRequest,_ provider:AIProvider,_ secret:AISecret,preview:Bool = false) throws -> URLRequest {
        var request = original
        let key = preview ? "••••" : secret.key
        func set(_ name:String,_ value:String) throws {
            try AIBuilderHTTP.header(name,value)
            request.setValue(value,forHTTPHeaderField:name)
        }
        let empty = key.isEmpty && !(provider.auth == .basic && !secret.user.isEmpty)
        if !preview && provider.auth != .none && (!secret.isOn || empty) {
            throw AIFault(.credentials,"Credential required.")
        }
        if secret.isOn { for (name,value) in secret.headers { try set(name,preview ? "••••" : value) } }
        switch provider.auth {
        case .none: break
        case .bearer: try set("Authorization","Bearer " + key)
        case .basic: try set("Authorization","Basic " + (preview ? key : Data("\(secret.user):\(key)".utf8).base64EncodedString()))
        case .header(let name,let prefix): try set(name,prefix+key)
        case .query(let name):
            guard var c = request.url.flatMap({ URLComponents(url:$0,resolvingAgainstBaseURL:false) }),!name.isEmpty else { throw AIBuilderHTTP.invalid }
            c.queryItems = (c.queryItems ?? []).filter { $0.name != name } + [.init(name:name,value:key)]
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
            request.url = c.url
        case .aws,.google,.oauth:
            guard preview else { throw AIFault(.setup,"Connect the credential signer.") }
            try set("Authorization",key)
        }
        return request
    }
    private static func originMatches(_ request:URLRequest,_ base:URLComponents) -> Bool {
        AIBuilderHTTP.origin(request.url) == AIBuilderHTTP.origin(base.url) && request.url != nil
    }
    static func signed(_ request:URLRequest,_ line:AILine) async throws -> URLRequest {
        try AIBuilderHTTP.validate(line.provider)
        var base = try AIBuilderHTTP.address(line.provider.base)
        if request.url?.scheme == "ws" && base.scheme == "http" { base.scheme = "ws" }
        if request.url?.scheme == "wss" && base.scheme == "https" { base.scheme = "wss" }
        guard originMatches(request,base) else { throw AIBuilderHTTP.denied }
        let signed:URLRequest
        if let sign = AICustomAdapter.sign { signed = try await sign(request,line) }
        else { signed = try apply(request,line.provider,line.secret) }
        guard AIBuilderHTTP.origin(signed.url) == AIBuilderHTTP.origin(request.url),signed.url != nil else { throw AIBuilderHTTP.denied }
        try Task.checkCancellation()
        return signed
    }
}
