import Foundation
import Security

/// Sign in with ChatGPT, spending the person's own plan.
/// https://developers.openai.com/siwc/token-sharing-open-source/sign-in
struct ChatGPTPlan: CompanionSubscription {
    let service = CompanionService.chatGPT
    var transport = CompanionTransport()

    private static let authorize = "https://auth.openai.com/api/accounts/authorize"
    private static let token = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    private static let discovery = URL(string: "https://auth.openai.com/.well-known/openid-configuration")!
    private static let keys = URL(string: "https://auth.openai.com/.well-known/jwks.json")!
    private static let resource = "https://api.openai.com/v1"
    private static let permission = "chatgpt.tokens.use.direct"
    private static let scope = "openid profile email offline_access resource.invoke " + permission
    static let dynamicClient = "dynamic_agent_client"

    /// OpenAI opens plan usage to open-source and approved apps. A release
    /// build needs the client that OpenAI approved. Development builds use the
    /// documented per-user registration.
    static var clientID: String? {
        if let value = Bundle.main.object(forInfoDictionaryKey: "CompanionChatGPTClient") as? String, !value.isEmpty { return value }
        #if DEBUG
        return dynamicClient
        #else
        return nil
        #endif
    }
    /// Opaque, per install. It identifies a device to OpenAI, never a person.
    private static var host: String {
        let key = "companion.account.host"
        if let value = UserDefaults.standard.string(forKey: key) { return value }
        let value = "urn:uuid:" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(value, forKey: key)
        return value
    }

    @MainActor func signIn(previous: CompanionGrant?, browser: any CompanionBrowser) async throws -> CompanionGrant {
        guard let configured = Self.clientID else { throw CompanionAccountError.unavailable }
        let pkce = CompanionPKCE(), state = CompanionPKCE.random(24), nonce = CompanionPKCE.random(24)
        let returning = previous?.client
        var redirect = ""
        let answer = try await browser.authorize(path: "/auth/callback") { address in
            redirect = address
            var page = URLComponents(string: Self.authorize)!
            var query = ["client_id": returning ?? configured, "ext_agent_host_id": Self.host, "response_type": "code",
                         "redirect_uri": address, "scope": Self.scope, "resource": Self.resource, "state": state, "nonce": nonce,
                         "code_challenge": pkce.challenge, "code_challenge_method": "S256"]
            if returning == nil { query["agent_name_hint"] = "Veloxity Companion" }
            if returning != nil, let hint = previous?.identity { query["id_token_hint"] = hint }
            page.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            return page.url!
        }
        guard answer["state"] == state else { throw CompanionAccountError.failed }
        if answer["error"] != nil { throw answer["error"] == "access_denied" ? CompanionAccountError.declined : .failed }
        guard let code = answer["code"], let client = returning ?? answer["client_id"] ?? (configured == Self.dynamicClient ? nil : configured) else {
            throw CompanionAccountError.failed
        }
        let (status, body) = try await transport.object(CompanionTransport.form(Self.token, [
            "grant_type": "authorization_code", "client_id": client, "code": code, "redirect_uri": redirect,
            "code_verifier": pkce.verifier, "resource": Self.resource]))
        guard status == 200, let identity = body["id_token"] as? String else { throw CompanionAccountError.failed }
        let claims = try await verified(identity, client: client, nonce: nonce)
        // A valid identity alone is a sign-in, not permission to use the plan.
        guard let granted = body["scope"] as? String, granted.split(separator: " ").contains(Substring(Self.permission)) else {
            throw CompanionAccountError.declined
        }
        var grant = try Self.grant(body, client: client, keeping: nil)
        grant.subject = claims["sub"] as? String
        grant.label = claims["email"] as? String
        if let old = previous?.subject, old != grant.subject { throw CompanionAccountError.failed }
        return grant
    }

    private static func grant(_ body: [String: Any], client: String, keeping old: CompanionGrant?) throws -> CompanionGrant {
        guard let access = body["access_token"] as? String else { throw CompanionAccountError.failed }
        return .init(access: access, refresh: body["refresh_token"] as? String ?? old?.refresh,
                     identity: body["id_token"] as? String ?? old?.identity, client: client, subject: old?.subject, label: old?.label,
                     expires: (body["expires_in"] as? Double).map { Date.now.addingTimeInterval($0) })
    }

    func renew(_ grant: CompanionGrant) async throws -> CompanionGrant {
        guard let refresh = grant.refresh else { throw CompanionAccountError.signInAgain }
        let (status, body) = try await transport.object(CompanionTransport.form(Self.token, [
            "grant_type": "refresh_token", "client_id": grant.client, "refresh_token": refresh, "resource": Self.resource]))
        if status == 200 { return try Self.grant(body, client: grant.client, keeping: grant) }
        throw (400..<500).contains(status) && status != 429 ? CompanionAccountError.signInAgain : .unavailable
    }

    func models(_ grant: CompanionGrant) async throws -> [CompanionModelChoice] {
        let (status, body) = try await transport.object(CompanionTransport.json(URL(string: Self.resource + "/models")!, token: grant.access))
        guard status == 200 else { throw Self.failure(status, body) }
        return (body["models"] as? [[String: Any]] ?? []).compactMap { item in
            guard item["visibility"] as? String == "list", let slug = item["slug"] as? String else { return nil }
            return .init(id: slug, name: item["display_name"] as? String ?? slug)
        }
    }

    func reply(_ turn: CompanionTurn, grant: CompanionGrant, progress: @escaping @Sendable (String) async -> Void) async throws -> String {
        var input: [[String: Any]] = turn.exchanges.map { ["role": $0.role, "content": $0.text] }
        if let image = turn.image {
            input.append(["role": "user", "content": [["type": "input_text", "text": turn.text],
                ["type": "input_image", "image_url": "data:image/jpeg;base64," + image.base64EncodedString()]]])
        } else { input.append(["role": "user", "content": turn.text]) }
        let request = try CompanionTransport.json(URL(string: Self.resource + "/responses")!, token: grant.access, body: [
            "model": turn.model, "instructions": turn.instruction, "input": input, "store": false, "stream": true])
        var text = "", finished = false
        try await transport.events(request, failure: Self.failure) { event in
            switch event["type"] as? String {
            case "response.output_text.delta":
                text += event["delta"] as? String ?? ""
                await progress(text)
            case "response.completed": finished = true
            case "response.failed", "error":
                throw Self.failure(0, event["response"] as? [String: Any] ?? event)
            case "response.incomplete": throw CompanionAccountError.failed
            default: break
            }
        }
        // A dropped connection is not a short answer.
        guard finished, !text.isEmpty else { throw CompanionAccountError.failed }
        return text
    }

    func revoke(_ grant: CompanionGrant) async -> Bool {
        guard let refresh = grant.refresh, let (_, page) = try? await transport.object(URLRequest(url: Self.discovery)),
              let address = (page["revocation_endpoint"] as? String).flatMap(URL.init(string:)),
              address.scheme == "https", address.host()?.hasSuffix("openai.com") == true else { return false }
        for attempt in 0..<2 {
            let answer = try? await transport.object(CompanionTransport.form(address, [
                "token": refresh, "token_type_hint": "refresh_token", "client_id": grant.client]))
            if answer?.status == 200 { return true }
            if let status = answer?.status, status < 500 { return false }
            if attempt == 0 { try? await Task.sleep(for: .milliseconds(600)) }
        }
        return false
    }

    static func failure(_ status: Int, _ body: [String: Any]) -> CompanionAccountError {
        let detail = body["error"] as? [String: Any] ?? body
        switch detail["code"] as? String ?? "" {
        case "subscription_sharing_usage_limit_exceeded": return .limitReached
        case "subscription_sharing_user_not_eligible", "subscription_sharing_route_not_supported": return .notIncluded
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable": return .unavailable
        case "subscription_sharing_invalid_user": return .signInAgain
        default: break
        }
        switch status {
        case 401: return .signInAgain
        case 403: return .notIncluded
        case 429: return .limitReached
        case 500...: return .unavailable
        default: return .failed
        }
    }

    // MARK: - Identity token

    private func verified(_ jwt: String, client: String, nonce: String) async throws -> [String: Any] {
        let (status, body) = try await transport.object(URLRequest(url: Self.keys))
        guard status == 200, let keys = body["keys"] as? [[String: Any]] else { throw CompanionAccountError.unavailable }
        return try Self.claims(jwt, keys: keys, client: client, nonce: nonce)
    }

    static func claims(_ jwt: String, keys: [[String: Any]], client: String, nonce: String, now: Date = .now) throws -> [String: Any] {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let head = Data(base64URL: parts[0]).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
              let claims = Data(base64URL: parts[1]).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
              let signature = Data(base64URL: parts[2]), head["alg"] as? String == "RS256",
              let entry = keys.first(where: { $0["kid"] as? String == head["kid"] as? String && $0["kty"] as? String == "RSA" }),
              let n = (entry["n"] as? String).flatMap(Data.init(base64URL:)), let e = (entry["e"] as? String).flatMap(Data.init(base64URL:)),
              let key = publicKey(n, e),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data((parts[0] + "." + parts[1]).utf8) as CFData,
                                    signature as CFData, nil) else { throw CompanionAccountError.failed }
        let audience = claims["aud"] as? [String] ?? (claims["aud"] as? String).map { [$0] } ?? []
        guard claims["iss"] as? String == "https://auth.openai.com", audience.contains(client), claims["nonce"] as? String == nonce,
              let expires = claims["exp"] as? Double, expires > now.timeIntervalSince1970 - 5,
              claims["sub"] is String else { throw CompanionAccountError.failed }
        return claims
    }

    private static func publicKey(_ n: Data, _ e: Data) -> SecKey? {
        func tagged(_ tag: UInt8, _ body: Data) -> Data {
            var size = body.count, length = [UInt8]()
            if size < 128 { length = [UInt8(size)] } else {
                while size > 0 { length.insert(UInt8(size & 255), at: 0); size >>= 8 }
                length.insert(0x80 | UInt8(length.count), at: 0)
            }
            return Data([tag] + length) + body
        }
        func integer(_ value: Data) -> Data { tagged(2, (value.first ?? 0) > 127 ? Data([0]) + value : value) }
        return SecKeyCreateWithData(tagged(0x30, integer(n) + integer(e)) as CFData, [
            kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil)
    }
}
