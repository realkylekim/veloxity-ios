import CryptoKit
import Foundation

struct HubPage: Sendable {
    let items: [HubRepository]
    let next: URL?
    let stale: Bool
}

/// Only Hub metadata is cached. Downloading weights requires an explicit ModelTransfers request.
actor HubCatalog {
    static let shared = HubCatalog()
    static let cacheDirectory = URL.cachesDirectory.appendingPathComponent("HubCatalog-v1", isDirectory: true)
    private static var endpoint: URL { ModelSource.current.appending(path: "api/models") }
    /// The site that answered last. A mirror may pass the question on.
    private(set) var answered: String?
    private let session: URLSession
    private let directory: URL
    private var requests: [URL: Task<HubPage, Error>] = [:]
    private var nextStart = Date.distantPast
    private var retryAfter = Date.distantPast

    private struct Entry: Codable {
        let items: [HubRepository]
        let next: URL?
        let etag: String?
        var checked: Date
        func page(stale: Bool = false) -> HubPage { HubPage(items: items, next: next, stale: stale) }
    }

    init(session: URLSession? = nil, directory: URL = HubCatalog.cacheDirectory) {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        self.session = session ?? .guarded(config)
        self.directory = directory
    }

    func clearCache() {
        requests.values.forEach { $0.cancel() }
        try? FileManager.default.removeItem(at: directory)
    }

    func repository(_ raw: String, refresh: Bool = false) async throws -> HubRepository {
        guard let id = HubRepository.repositoryID(raw) else { throw URLError(.badURL) }
        let page = try await detail(id, refresh: refresh)
        if refresh && page.stale { throw URLError(.notConnectedToInternet) }
        guard let first = page.items.first else { throw LocalFailure("Repository unavailable or restricted.") }
        return first
    }

    private func detailURL(_ id: String) -> URL {
        Self.endpoint.appendingPathComponent(id).appending(queryItems: [.init(name: "blobs", value: "true")])
    }

    func cachedRepository(_ id: String) -> HubRepository? {
        guard HubRepository.repositoryID(id) == id, let data = try? Data(contentsOf: cacheFile(detailURL(id))) else { return nil }
        return (try? JSONDecoder().decode(Entry.self, from: data))?.items.first { $0.id == id }
    }

    private func detail(_ id: String, refresh: Bool) async throws -> HubPage {
        try await load(detailURL(id), repo: id, refresh: refresh)
    }

    func page(query: String, sort: String, cursor: URL? = nil, refresh: Bool = false) async throws -> HubPage {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ["trendingScore", "downloads", "createdAt"].contains(sort), text.utf8.count <= 512 else { throw URLError(.badURL) }
        if let id = HubRepository.repositoryID(text) {
            guard cursor == nil else { throw URLError(.badURL) }
            return try await detail(id, refresh: refresh)
        }
        guard !text.contains("/"), !text.contains("://") else { throw URLError(.badURL) }
        var params = [URLQueryItem(name: "filter", value: "gguf"), .init(name: "limit", value: "24"),
                      .init(name: "sort", value: sort), .init(name: "direction", value: "-1")]
        if text.hasPrefix("@") {
            guard text.count > 1 else { throw URLError(.badURL) }
            params.append(.init(name: "author", value: String(text.dropFirst())))
        } else if !text.isEmpty {
            params.append(.init(name: "search", value: text))
        }
        for field in ["author", "gguf", "tags", "cardData", "createdAt", "downloads", "trendingScore", "siblings", "sha", "pipeline_tag"] {
            params.append(.init(name: "expand", value: field))
        }
        if let cursor {
            // Never follow a Link URL verbatim. Carry only the opaque cursor to the fixed endpoint.
            guard let value = Self.token(cursor) else { throw URLError(.badURL) }
            params.append(.init(name: "cursor", value: value))
        }
        var components = URLComponents(url: Self.endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = params
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw URLError(.badURL) }
        return try await load(url, repo: nil, refresh: refresh)
    }

    private static func token(_ url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ModelSource.knows(parts), parts.path == "/api/models",
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              let value = parts.queryItems?.first(where: { $0.name == "cursor" })?.value,
              !value.isEmpty, value.utf8.count <= 4096 else { return nil }
        return value
    }

    private static func next(_ response: HTTPURLResponse) -> URL? {
        guard let header = response.value(forHTTPHeaderField: "Link") else { return nil }
        for link in header.split(separator: ",") where link.contains("rel=\"next\"") || link.contains("rel=next") {
            guard let start = link.firstIndex(of: "<"), let end = link.firstIndex(of: ">"), start < end,
                  let url = URL(string: String(link[link.index(after: start)..<end])), let cursor = token(url),
                  response.url.flatMap(token) != cursor else { continue }
            return url
        }
        return nil
    }

    private func cacheFile(_ url: URL) -> URL {
        directory.appendingPathComponent(SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined())
    }

    private func load(_ url: URL, repo: String?, refresh: Bool) async throws -> HubPage {
        try Task.checkCancellation()
        if let existing = requests[url] { return try await existing.value }
        let file = cacheFile(url)
        let cached = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }
        if let cached, !refresh, Date().timeIntervalSince(cached.checked) < 600 { return cached.page() }
        let task = Task {
            try await request(url, repo: repo, cached: cached, file: file)
        }
        requests[url] = task
        defer { requests[url] = nil }
        let result = try await task.value
        try Task.checkCancellation()
        return result
    }

    private func request(_ url: URL, repo: String?, cached: Entry?, file: URL) async throws -> HubPage {
        let start = max(nextStart, Date())
        nextStart = start.addingTimeInterval(0.25)
        try await Task.sleep(for: .seconds(max(0, start.timeIntervalSinceNow)))
        var request = URLRequest(url: url)
        request.setValue(cached?.etag, forHTTPHeaderField: "If-None-Match")
        let bytes: Data
        let response: URLResponse
        do {
            guard retryAfter <= Date() else { throw URLError(.resourceUnavailable) }
            (bytes, response) = try await session.data(for: request)
        } catch {
            try Task.checkCancellation()
            if let cached { return cached.page(stale: true) }
            throw error
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, ModelSource.expected(response.url, for: url) else {
            throw URLError(.badServerResponse)
        }
        answered = response.url?.host()
        var entry: Entry
        switch http.statusCode {
        case 304:
            guard let cached else { throw URLError(.badServerResponse) }
            entry = cached
            entry.checked = Date()
        case 200:
            guard bytes.count <= 16 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
            let items: [HubRepository]
            if let repo {
                let item = try JSONDecoder().decode(HubRepository.self, from: bytes)
                guard item.id.lowercased() == repo.lowercased(), HubRepository.repositoryID(item.id) == item.id else {
                    throw URLError(.badServerResponse)
                }
                items = [item]
            } else {
                var seen = Set<String>()
                items = try JSONDecoder().decode([Row].self, from: bytes).compactMap(\.item).filter {
                    HubRepository.repositoryID($0.id) == $0.id && seen.insert($0.id.lowercased()).inserted
                }
            }
            entry = Entry(items: items, next: repo == nil ? Self.next(http) : nil,
                          etag: http.value(forHTTPHeaderField: "ETag"), checked: Date())
        case 429, 500...599:
            if http.statusCode == 429 {
                let seconds = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 30
                retryAfter = Date().addingTimeInterval(min(3600, max(1, seconds)))
            }
            if let cached { return cached.page(stale: true) }
            throw URLError(.resourceUnavailable)
        default: throw LocalFailure("Repository unavailable or restricted.")
        }
        persist(entry, file: file)
        return entry.page()
    }

    private struct Row: Decodable {
        let item: HubRepository?
        init(from decoder: Decoder) throws { item = try? HubRepository(from: decoder) }
    }

    private func persist(_ entry: Entry, file: URL) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(entry).write(to: file, options: .atomic)
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
            let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
            let sorted = files.compactMap { url in (try? url.resourceValues(forKeys: keys)).map { (url, $0) } }
                .sorted { ($0.1.contentModificationDate ?? .distantPast) > ($1.1.contentModificationDate ?? .distantPast) }
            var bytes = 0
            for (index, pair) in sorted.enumerated() {
                bytes += pair.1.fileSize ?? 0
                if index >= 120 || bytes > 48 * 1024 * 1024 { try? fm.removeItem(at: pair.0) }
            }
        } catch { /* A read-only or full cache must not prevent online browsing. */ }
    }
}
