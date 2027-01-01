import Foundation
import CryptoKit

struct AIOAuthFlow:Sendable {
    struct Authorization:Sendable {
        let url:URL, state:String, verifier:String
    }
    struct Device:Sendable {
        let code:String, userCode:String, verification:URL, complete:URL?, expires:Date, interval:Double
    }
    let config:AIOAuth
    init(_ config:AIOAuth) { self.config = config }

    static let rejected = AIFault(.credentials,"Authorization failed.")
    static func challenge(_ verifier:String) -> String {
        AISigner.base64(Data(SHA256.hash(data:Data(verifier.utf8))))
    }

    func begin() throws -> Authorization {
        let state = AISigner.base64(Data((0..<32).map { _ in UInt8.random(in:0...255) }))
        let verifier = AISigner.base64(Data((0..<48).map { _ in UInt8.random(in:0...255) }))
        guard var c = URLComponents(string:config.authorize), c.scheme == "https" || AIReach(config.authorize) == .device,
              c.host != nil, c.user == nil, c.password == nil else { throw AINative.denied }
        var fields = ["response_type":"code","client_id":config.client,"redirect_uri":config.redirect,
                      "code_challenge_method":"S256","code_challenge":Self.challenge(verifier),"state":state]
        if !config.scopes.isEmpty { fields["scope"] = config.scopes.joined(separator:" ") }
        fields["audience"] = config.audience
        c.queryItems = (c.queryItems ?? []).filter { fields[$0.name] == nil } + fields.map { URLQueryItem(name:$0.key,value:$0.value) }
        guard let url = c.url else { throw Self.rejected }
        return Authorization(url:url,state:state,verifier:verifier)
    }

    func exchange(_ callback:URL,_ auth:Authorization,_ line:AILine) async throws -> AISecret {
        guard let c = URLComponents(url:callback,resolvingAgainstBaseURL:false), let expected = URLComponents(string:config.redirect),
              c.scheme == expected.scheme, c.host == expected.host, c.port == expected.port, c.path == expected.path,
              c.user == nil, c.password == nil, let items = c.queryItems, !items.contains(where:{ $0.name == "error" }),
              (expected.queryItems ?? []).allSatisfy(items.contains),
              items.filter({ $0.name == "state" }).map(\.value) == [auth.state] else { throw Self.rejected }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes.first?.value, !code.isEmpty else { throw Self.rejected }
        return try await grant(["grant_type":"authorization_code","redirect_uri":config.redirect,
                                "code":code,"code_verifier":auth.verifier],line)
    }

    func refresh(_ line:AILine) async throws -> AISecret {
        guard let token = line.secret.refresh, !token.isEmpty else { throw Self.rejected }
        return try await grant(["grant_type":"refresh_token","refresh_token":token],line)
    }

    func device(_ line:AILine) async throws -> Device {
        guard let endpoint = config.device else { throw AIFault(.setup,"Missing device endpoint.") }
        var params = ["client_id":config.client]
        if !config.scopes.isEmpty { params["scope"] = config.scopes.joined(separator:" ") }
        params["audience"] = config.audience
        let j = try await Self.post(endpoint,params,line)
        guard let code = j["device_code"]?.text, let user = j["user_code"]?.text,
              let uri = j["verification_uri"]?.text, let url = URL(string:uri), url.scheme == "https",
              let seconds = j["expires_in"]?.int, seconds > 0 else { throw Self.rejected }
        let complete = j["verification_uri_complete"]?.text.flatMap { URL(string:$0) }
        return Device(code:code,userCode:user,verification:url,complete:AINative.same(complete,uri) ? complete : nil,
                      expires:Date().addingTimeInterval(Double(seconds)),interval:max(1,Double(j["interval"]?.int ?? 5)))
    }

    func poll(_ device:Device,_ line:AILine) async throws -> AISecret {
        var delay = device.interval
        while device.expires.timeIntervalSinceNow > delay {
            try await Task.sleep(for:.seconds(delay))
            do {
                return try await grant(["grant_type":"urn:ietf:params:oauth:grant-type:device_code","device_code":device.code],line)
            } catch let fault as AIFault {
                switch fault.field {
                case "authorization_pending": continue
                case "slow_down": delay += 5
                case nil where fault.status == 400 || fault.status == 429: delay = max(delay+5,fault.wait ?? 0)
                default: throw fault
                }
            }
        }
        throw Self.rejected
    }

    private func grant(_ params:[String:String],_ line:AILine) async throws -> AISecret {
        let response = try await Self.post(config.token,params.merging(["client_id":config.client]) { $1 },line)
        return try Self.tokens(response,line.secret)
    }

    static func tokens(_ j:AIJSON,_ original:AISecret) throws -> AISecret {
        guard let key = j["access_token"]?.text, !key.isEmpty else {
            switch j["error"]?.text {
            case "authorization_pending": throw AIFault(.busy,"Authorization pending.",field:"authorization_pending")
            case "slow_down": throw AIFault(.busy,"Reduce polling rate.",field:"slow_down")
            default: throw rejected
            }
        }
        var secret = original
        secret.key = key
        secret.refresh = j["refresh_token"]?.text ?? original.refresh
        secret.expires = j["expires_in"]?.int.map { Date().addingTimeInterval(Double($0)) }
        return secret
    }

    static func post(_ endpoint:String,_ params:[String:String],_ line:AILine) async throws -> AIJSON {
        guard let url = URL(string:endpoint), AINative.same(url,endpoint),
              url.scheme == "https" || (AIReach(endpoint) == .device && line.provider.network.plain) else { throw AINative.denied }
        var tokenLine = line
        tokenLine.provider.base = endpoint
        tokenLine.provider.auth = .none
        tokenLine.provider.headers = [:]
        tokenLine.provider.query = [:]
        tokenLine.secret = AISecret()
        var req = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData)
        req.httpShouldHandleCookies = false
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        req.httpBody = Data(params.map { AINative.escape($0.key)+"="+AINative.escape($0.value) }.sorted().joined(separator:"&").utf8)
        return try await AINative.json(AINative.send(req,tokenLine,sign:false).0)
    }
}
