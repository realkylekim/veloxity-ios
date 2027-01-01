import CryptoKit
import Foundation

/// The services people ask to bring. Only those whose official terms let
/// another app spend a personal plan have an implementation. The rest state
/// the reason, so nobody signs in to something that cannot answer.
enum CompanionService: String, CaseIterable, Codable, Identifiable, Sendable {
    case chatGPT, poe, claude, gemini, grok, copilot, perplexity, mistral
    var id: String { rawValue }

    var name: String {
        switch self {
        case .chatGPT: "ChatGPT"
        case .poe: "Poe"
        case .claude: "Claude"
        case .gemini: "Gemini"
        case .grok: "Grok"
        case .copilot: "Microsoft Copilot"
        case .perplexity: "Perplexity"
        case .mistral: "Mistral Le Chat"
        }
    }

    enum Access: Equatable { case ready, unregistered, forbidden, partners, workLicense, separatePlan }

    var access: Access {
        switch self {
        case .chatGPT: ChatGPTPlan.clientID == nil ? .unregistered : .ready
        case .poe: PoePlan.clientID == nil ? .unregistered : .ready
        // https://code.claude.com/docs/en/legal-and-compliance and the
        // gemini-cli terms both rule out consumer plans in other apps.
        case .claude, .gemini: .forbidden
        case .grok: .partners
        case .copilot: .workLicense
        case .perplexity, .mistral: .separatePlan
        }
    }

    var plan: (any CompanionSubscription)? {
        guard access == .ready else { return nil }
        switch self {
        case .chatGPT: return ChatGPTPlan()
        case .poe: return PoePlan()
        default: return nil
        }
    }
    var usagePage: URL? {
        switch self {
        case .chatGPT: URL(string: "https://chatgpt.com/settings/usage")
        case .poe: URL(string: "https://poe.com/settings")
        default: nil
        }
    }
}

struct CompanionModelChoice: Codable, Equatable, Identifiable, Sendable {
    let id, name: String
}

/// Lives in the Keychain only. Never log, copy or send this anywhere but its issuer.
struct CompanionGrant: Codable, Equatable, Sendable {
    var access: String
    var refresh: String?
    var identity: String?
    var client: String
    var subject: String?
    var label: String?
    var expires: Date?
    func expired(at now: Date = .now) -> Bool { expires.map { $0.timeIntervalSince(now) < 90 } ?? false }
}

struct CompanionTurn: Sendable {
    let model, instruction: String
    let history: [String]
    let text: String
    let image: Data?
}

enum CompanionAccountError: Error, Equatable {
    case cancelled, declined, signInAgain, notIncluded, limitReached, unavailable, failed
}

/// One provider's sign-in and inference. Implementations hold no state: the
/// store owns the grant, so disconnecting cannot leave a second copy behind.
protocol CompanionSubscription: Sendable {
    var service: CompanionService { get }
    /// `previous` carries the issued client for a returning account.
    @MainActor func signIn(previous: CompanionGrant?, browser: any CompanionBrowser) async throws -> CompanionGrant
    /// What this account can use right now. An empty list means it includes nothing.
    func models(_ grant: CompanionGrant) async throws -> [CompanionModelChoice]
    func reply(_ turn: CompanionTurn, grant: CompanionGrant, progress: @escaping @Sendable (String) async -> Void) async throws -> String
    func renew(_ grant: CompanionGrant) async throws -> CompanionGrant
    /// Returns false when the provider did not confirm the sign-out.
    func revoke(_ grant: CompanionGrant) async -> Bool
}

struct CompanionPKCE: Sendable {
    let verifier = Self.random(48)
    var challenge: String { Data(SHA256.hash(data: Data(verifier.utf8))).base64URL }
    static func random(_ count: Int) -> String {
        Data((0..<count).map { _ in UInt8.random(in: .min ... .max) }).base64URL
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    init?(base64URL text: String) {
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
    }
}

/// Shared transport. No cookies, cache or redirects that could carry a token
/// to another host.
struct CompanionTransport: Sendable {
    var session = URLSession(configuration: Self.configuration, delegate: StillLine(), delegateQueue: nil)
    static var configuration: URLSessionConfiguration {
        let value = URLSessionConfiguration.ephemeral
        value.httpShouldSetCookies = false
        value.urlCache = nil
        value.timeoutIntervalForRequest = 60
        return value
    }
    static func form(_ url: URL, _ fields: [String: String]) -> URLRequest {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.sorted { $0.key < $1.key }.map {
            $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&").utf8)
        return request
    }

    static func json(_ url: URL, token: String, body: [String: Any]? = nil) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    func object(_ request: URLRequest) async throws -> (status: Int, body: [String: Any]) {
        let (data, response) = try await session.data(for: request)
        let value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, value)
    }

    /// Server-sent events, one decoded `data:` object at a time.
    func events(_ request: URLRequest, failure: (Int, [String: Any]) -> CompanionAccountError,
                handle: ([String: Any]) async throws -> Void) async throws {
        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var data = Data()
            for try await byte in bytes { data.append(byte); if data.count > 65_536 { break } }
            throw failure(status, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
        }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let text = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if text == "[DONE]" { break }
            if let event = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] { try await handle(event) }
        }
    }
}

extension CompanionTurn {
    /// `YunaHistory.local` alternates prefixed user and assistant lines.
    var exchanges: [(role: String, text: String)] {
        history.enumerated().map { i, entry in
            let user = i.isMultiple(of: 2)
            return (user ? "user" : "assistant", String(entry.dropFirst(user ? 6 : 11)))
        }
    }
}
