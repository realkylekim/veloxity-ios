import Foundation

// MARK: - Language-Agnostic Structured Console API Error Protocol

/// Wire contract between Console API and iOS client.
/// The backend emits stable machine-readable `error_code`, optional `message_key`,
/// and typed `parameters` so the client ALWAYS renders user-facing text locally
/// from `Errors.xcstrings` instead of displaying raw backend English strings.
struct StructuredAPIErrorPayload: Codable, Equatable, Sendable {
    let errorCode: String
    let messageKey: String?
    let parameters: [String: String]?
    let diagnosticMessage: String?
    let requestId: String?

    enum CodingKeys: String, CodingKey {
        case errorCode = "error_code"
        case code
        case messageKey = "message_key"
        case parameters
        case params
        case diagnosticMessage = "diagnostic_message"
        case message
        case error
        case requestId = "request_id"
    }

    init(
        errorCode: String,
        messageKey: String? = nil,
        parameters: [String: String]? = nil,
        diagnosticMessage: String? = nil,
        requestId: String? = nil
    ) {
        self.errorCode = errorCode
        self.messageKey = messageKey
        self.parameters = parameters
        self.diagnosticMessage = diagnosticMessage
        self.requestId = requestId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawCode = try container.decodeIfPresent(String.self, forKey: .errorCode)
            ?? container.decodeIfPresent(String.self, forKey: .code)
            ?? "server.unknown"
        self.errorCode = rawCode
        self.messageKey = try container.decodeIfPresent(String.self, forKey: .messageKey)
        self.parameters = try container.decodeIfPresent([String: String].self, forKey: .parameters)
            ?? container.decodeIfPresent([String: String].self, forKey: .params)
        self.diagnosticMessage = try container.decodeIfPresent(String.self, forKey: .diagnosticMessage)
            ?? container.decodeIfPresent(String.self, forKey: .message)
            ?? container.decodeIfPresent(String.self, forKey: .error)
        self.requestId = try container.decodeIfPresent(String.self, forKey: .requestId)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(errorCode, forKey: .errorCode)
        try container.encodeIfPresent(messageKey, forKey: .messageKey)
        try container.encodeIfPresent(parameters, forKey: .parameters)
        try container.encodeIfPresent(diagnosticMessage, forKey: .diagnosticMessage)
        try container.encodeIfPresent(requestId, forKey: .requestId)
    }
}

/// Stable, language-agnostic API & domain error codes.
/// Business logic and telemetry inspect `code`; UI displays `LocalizedError.errorDescription`.
enum APIErrorCode: String, CaseIterable, Sendable {
    case authUnauthorized = "auth.unauthorized"
    case authSessionExpired = "auth.session_expired"
    case authForbidden = "auth.forbidden"
    case rateLimitExceeded = "rate_limit.exceeded"
    case quotaInsufficient = "quota.insufficient"
    case networkOffline = "network.offline"
    case networkTimeout = "network.timeout"
    case validationInvalidInput = "validation.invalid_input"
    case attachmentUnsupported = "attachment.unsupported"
    case attachmentTooMany = "attachment.too_many"
    case attachmentTooLarge = "attachment.too_large"
    case resourceNotFound = "resource.not_found"
    case checkpointConflict = "checkpoint.conflict"
    case serverUnavailable = "server.unavailable"
    case serverUnknown = "server.unknown"

    var localizationKey: String { "api.error.\(rawValue)" }

    static func resolve(code: String?, status: Int) -> APIErrorCode {
        if let code, let exact = APIErrorCode(rawValue: code.lowercased()) {
            return exact
        }
        switch status {
        case 401: return .authUnauthorized
        case 402: return .quotaInsufficient
        case 403: return .authForbidden
        case 404: return .resourceNotFound
        case 408: return .networkTimeout
        case 409: return .checkpointConflict
        case 413: return .attachmentTooLarge
        case 422: return .validationInvalidInput
        case 429: return .rateLimitExceeded
        case 502, 503, 504: return .serverUnavailable
        default: return .serverUnknown
        }
    }
}

/// Resolves a structured API error payload (or HTTP status fallback) to a localized user message
/// from `Errors.xcstrings`, completely decoupling diagnostic logs from user-facing localization.
enum APIErrorLocalizer {
    static func parse(data: Data, status: Int) -> StructuredAPIErrorPayload? {
        guard !data.isEmpty else { return nil }
        if let direct = try? JSONDecoder().decode(StructuredAPIErrorPayload.self, from: data) {
            return direct
        }
        // Support nested `{ "error": { "error_code": ..., "message_key": ..., "parameters": ... } }`
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let nested = obj["error"] as? [String: Any],
           let nestedData = try? JSONSerialization.data(withJSONObject: nested),
           let parsed = try? JSONDecoder().decode(StructuredAPIErrorPayload.self, from: nestedData) {
            return parsed
        }
        return nil
    }

    static func localizedMessage(
        code: String?,
        messageKey: String? = nil,
        parameters: [String: String]? = nil,
        status: Int,
        bundle: Bundle = .main,
        locale: Locale? = nil
    ) -> String {
        let resolvedCode = APIErrorCode.resolve(code: code, status: status)
        let key = (messageKey?.isEmpty == false ? messageKey! : resolvedCode.localizationKey)
        var template = L10n.string(
            key,
            table: .errors,
            defaultValue: defaultEnglishMessage(for: resolvedCode),
            bundle: bundle,
            locale: locale
        )
        // If custom messageKey was unknown in Errors.xcstrings, fall back to resolvedCode key.
        if template == key && key != resolvedCode.localizationKey {
            template = L10n.string(
                resolvedCode.localizationKey,
                table: .errors,
                defaultValue: defaultEnglishMessage(for: resolvedCode),
                bundle: bundle,
                locale: locale
            )
        }
        if let parameters, !parameters.isEmpty {
            for (paramKey, paramValue) in parameters {
                template = template.replacingOccurrences(of: "{\(paramKey)}", with: paramValue)
            }
        }
        return template
    }

    static func defaultEnglishMessage(for code: APIErrorCode) -> String {
        switch code {
        case .authUnauthorized: "Sign in to continue."
        case .authSessionExpired: "Your session has expired. Please sign in again."
        case .authForbidden: "You don’t have permission to perform this action."
        case .rateLimitExceeded: "Too many requests. Please wait a moment and try again."
        case .quotaInsufficient: "You have reached your current usage limit."
        case .networkOffline: "No internet connection. Local features remain available offline."
        case .networkTimeout: "The request timed out. Please try again."
        case .validationInvalidInput: "Please check the entered details and try again."
        case .attachmentUnsupported: "Attach a photo, a PDF under 3 MB, or a UTF-8 text file under 128 KB."
        case .attachmentTooMany: "Attach at most six files."
        case .attachmentTooLarge: "Send fewer files at once."
        case .resourceNotFound: "The requested item could not be found."
        case .checkpointConflict: "A sync conflict was detected. Your local history has been preserved."
        case .serverUnavailable: "The service is temporarily unavailable. Please try again shortly."
        case .serverUnknown: "Something went wrong. Please try again."
        }
    }
}
