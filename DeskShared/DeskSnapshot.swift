import Foundation

/// The little the Home Screen needs: titles and states, never what was said.
/// It stays in the app group on this device.
nonisolated struct DeskSnapshot: Codable, Equatable {
    struct Work: Codable, Equatable, Identifiable {
        enum State: String, Codable { case waiting, running, done, failed, stopped }
        var id: String
        var title: String
        var who: String
        var state: State
        var date: Date
        /// The thread to open.
        var thread: String
        var isOpen: Bool { state == .waiting || state == .running }
    }
    struct Chat: Codable, Equatable, Identifiable {
        var id: String
        var title: String
        var pinned: Bool
    }
    var work: [Work] = []
    var chats: [Chat] = []

    var open: Int { work.filter(\.isOpen).count }

    static let key = "desk.snapshot"
    static func load() -> DeskSnapshot {
        guard let data = OxygenStore.defaults.data(forKey: key) else { return DeskSnapshot() }
        return (try? JSONDecoder().decode(DeskSnapshot.self, from: data)) ?? DeskSnapshot()
    }
    /// False when nothing changed, so the widgets need no refresh.
    @discardableResult func save() -> Bool {
        guard self != Self.load(), let data = try? JSONEncoder().encode(self) else { return false }
        OxygenStore.defaults.set(data, forKey: Self.key)
        return true
    }
}

/// Everything outside the app that can open a place inside it.
nonisolated enum DeskLink: Equatable {
    case health, chat, voice, crew, projects, thread(UUID)
    /// StarMesh, or one conversation in it. An address from outside only reaches the first.
    case mesh(String?)

    var url: URL {
        switch self {
        case .health: URL(string: "veloxity://health")!
        case .chat: URL(string: "veloxity://chat")!
        case .voice: URL(string: "veloxity://voice")!
        case .crew: URL(string: "veloxity://crew")!
        case .projects: URL(string: "veloxity://projects")!
        case .mesh: URL(string: "veloxity://starmesh")!
        case .thread(let id): URL(string: "veloxity://thread/" + id.uuidString)!
        }
    }
    init?(_ url: URL) {
        let text = url.absoluteString
        if let plain = [DeskLink.health, .chat, .voice, .crew, .projects, .mesh(nil)].first(where: { $0.url.absoluteString == text }) { self = plain; return }
        let mark = "veloxity://thread/"
        guard text.hasPrefix(mark), let id = UUID(uuidString: String(text.dropFirst(mark.count))) else { return nil }
        self = .thread(id)
    }
}
