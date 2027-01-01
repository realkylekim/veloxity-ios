import Foundation

/// Sign in with Poe. Turns spend the points in the person's own plan.
/// https://creator.poe.com/docs/external-applications/oauth
struct PoePlan: CompanionSubscription {
    let service = CompanionService.poe
    var transport = CompanionTransport()
    var client = Self.clientID

    /// Issued to the app's owner at poe.com/api/clients. Not a secret.
    static var clientID: String? {
        (Bundle.main.object(forInfoDictionaryKey: "CompanionPoeClient") as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
    private static let base = "https://api.poe.com/v1"

    @MainActor func signIn(previous: CompanionGrant?, browser: any CompanionBrowser) async throws -> CompanionGrant {
        guard let client else { throw CompanionAccountError.unavailable }
        let pkce = CompanionPKCE(), state = CompanionPKCE.random(24)
        var redirect = ""
        let answer = try await browser.authorize(path: "/callback") { address in
            redirect = address
            var page = URLComponents(string: "https://poe.com/oauth/authorize")!
            page.queryItems = [.init(name: "client_id", value: client), .init(name: "redirect_uri", value: address),
                               .init(name: "response_type", value: "code"), .init(name: "scope", value: "apikey:create"),
                               .init(name: "code_challenge", value: pkce.challenge), .init(name: "code_challenge_method", value: "S256"),
                               .init(name: "state", value: state)]
            return page.url!
        }
        guard answer["state"] == state else { throw CompanionAccountError.failed }
        if answer["error"] != nil { throw answer["error"] == "access_denied" ? CompanionAccountError.declined : .failed }
        guard let code = answer["code"] else { throw CompanionAccountError.failed }
        let (status, body) = try await transport.object(CompanionTransport.form(URL(string: "https://api.poe.com/token")!, [
            "grant_type": "authorization_code", "client_id": client, "code": code, "redirect_uri": redirect, "code_verifier": pkce.verifier]))
        guard status == 200, let key = body["api_key"] as? String else { throw CompanionAccountError.failed }
        return .init(access: key, client: client, expires: (body["api_key_expires_in"] as? Double).map { Date.now.addingTimeInterval($0) })
    }

    /// Poe issues no refresh token. An expired connection asks for sign-in.
    func renew(_ grant: CompanionGrant) async throws -> CompanionGrant { throw CompanionAccountError.signInAgain }

    func models(_ grant: CompanionGrant) async throws -> [CompanionModelChoice] {
        let (status, body) = try await transport.object(CompanionTransport.json(URL(string: Self.base + "/models")!, token: grant.access))
        guard status == 200 else { throw Self.failure(status, body) }
        return (body["data"] as? [[String: Any]] ?? []).compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            // Image, video and audio bots cannot hold a conversation.
            if let kinds = (item["architecture"] as? [String: Any])?["output_modalities"] as? [String], !kinds.contains("text") { return nil }
            return .init(id: id, name: (item["metadata"] as? [String: Any])?["display_name"] as? String ?? id)
        }
    }

    func reply(_ turn: CompanionTurn, grant: CompanionGrant, progress: @escaping @Sendable (String) async -> Void) async throws -> String {
        var messages: [[String: Any]] = [["role": "system", "content": turn.instruction]]
        messages += turn.exchanges.map { ["role": $0.role, "content": $0.text] }
        if let image = turn.image {
            messages.append(["role": "user", "content": [["type": "text", "text": turn.text],
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + image.base64EncodedString()]]]])
        } else { messages.append(["role": "user", "content": turn.text]) }
        let request = try CompanionTransport.json(URL(string: Self.base + "/chat/completions")!, token: grant.access,
                                                  body: ["model": turn.model, "messages": messages, "stream": true])
        var text = "", finished = false
        try await transport.events(request, failure: Self.failure) { event in
            if event["error"] != nil { throw Self.failure(0, event) }
            let choice = (event["choices"] as? [[String: Any]])?.first
            if let delta = (choice?["delta"] as? [String: Any])?["content"] as? String, !delta.isEmpty {
                text += delta
                await progress(text)
            }
            if choice?["finish_reason"] is String { finished = true }
        }
        guard finished, !text.isEmpty else { throw CompanionAccountError.failed }
        return text
    }

    /// Poe documents no revocation endpoint. The person removes the key at poe.com/api/keys.
    func revoke(_ grant: CompanionGrant) async -> Bool { false }

    static func failure(_ status: Int, _ body: [String: Any]) -> CompanionAccountError {
        switch status {
        case 401: .signInAgain
        case 402: .limitReached
        case 403: .notIncluded
        case 429: .unavailable
        case 500...: .unavailable
        default: .failed
        }
    }
}
