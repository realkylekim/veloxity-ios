import AuthenticationServices
import Network
import UIKit

/// Runs one provider page in the system browser and returns its callback query.
@MainActor protocol CompanionBrowser {
    /// `page` receives the exact redirect address that this attempt listens on.
    func authorize(path: String, page: (String) throws -> URL) async throws -> [String: String]
}

/// Both providers return to a loopback address, which only this device can
/// open. The listener accepts one matching request, then closes.
@MainActor final class CompanionLoopbackBrowser: NSObject, CompanionBrowser, ASWebAuthenticationPresentationContextProviding {
    private weak var window: UIWindow?
    private var session: ASWebAuthenticationSession?

    init(window: UIWindow?) { self.window = window }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window ?? ASPresentationAnchor() }

    func authorize(path: String, page: (String) throws -> URL) async throws -> [String: String] {
        let server = CompanionCallbackServer(path: path)
        let port = try await server.start()
        defer { server.stop(); session?.cancel(); session = nil }
        let url = try page("http://127.0.0.1:\(port)" + path)
        // The browser never sees an app scheme: it ends when the listener does.
        let browser = ASWebAuthenticationSession(url: url, callbackURLScheme: "veloxity-companion") { _, _ in server.cancel() }
        browser.presentationContextProvider = self
        browser.prefersEphemeralWebBrowserSession = false
        session = browser
        guard browser.start() else { throw CompanionAccountError.failed }
        return try await withTaskCancellationHandler { try await server.result() } onCancel: { server.cancel() }
    }
}

final class CompanionCallbackServer: @unchecked Sendable {
    private let path: String
    private let queue = DispatchQueue(label: "companion.callback")
    private var listener: NWListener?
    private var waiting: CheckedContinuation<[String: String], Error>?
    private var outcome: Result<[String: String], Error>?

    init(path: String) { self.path = path }

    func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] in self?.receive($0) }
        return try await withCheckedThrowingContinuation { ready in
            var pending: CheckedContinuation<UInt16, Error>? = ready
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: pending?.resume(returning: listener.port?.rawValue ?? 0); pending = nil
                case .failed, .cancelled: pending?.resume(throwing: CompanionAccountError.failed); pending = nil
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func result() async throws -> [String: String] {
        try await withCheckedThrowingContinuation { next in
            queue.async { [self] in
                if let outcome { next.resume(with: outcome) } else { waiting = next }
            }
        }
    }
    func cancel() { queue.async { [self] in finish(.failure(CompanionAccountError.cancelled)) } }
    func stop() { queue.async { [self] in listener?.cancel(); listener = nil } }

    private func finish(_ value: Result<[String: String], Error>) {
        guard outcome == nil else { return }
        outcome = value
        waiting?.resume(with: value)
        waiting = nil
    }

    private func receive(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, Data())
    }
    private func read(_ connection: NWConnection, _ head: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self else { connection.cancel(); return }
            let all = head + (data ?? Data())
            guard error == nil, all.count < 32_768 else { connection.cancel(); return }
            if all.range(of: Data("\r\n\r\n".utf8)) == nil && !done { self.read(connection, all); return }
            let query = Self.query(String(decoding: all, as: UTF8.self), path: self.path)
            let body = "<!doctype html><meta name=viewport content=\"width=device-width\"><title>Veloxity</title>"
            let answer = "HTTP/1.1 \(query == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: text/html; charset=utf-8\r\n"
                + "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
            connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in
                connection.cancel()
                if let query { self.queue.async { self.finish(.success(query)) } }
            })
        }
    }

    /// Only a GET for the registered path counts. A favicon or a probe does not.
    static func query(_ request: String, path: String) -> [String: String]? {
        let line = request.prefix { $0 != "\r" && $0 != "\n" && $0 != "\r\n" }.split(separator: " ")
        guard line.count == 3, line[0] == "GET", let parts = URLComponents(string: "http://127.0.0.1" + line[1]),
              parts.path == path, let items = parts.queryItems,
              items.contains(where: { $0.name == "code" || $0.name == "error" }) else { return nil }
        return Dictionary(items.compactMap { item in item.value.map { (item.name, $0) } }, uniquingKeysWith: { first, _ in first })
    }
}
