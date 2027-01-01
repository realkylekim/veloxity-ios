import UIKit
import WidgetKit

/// Copies titles and task states to the widgets. Locked, archived and deleted
/// chats stay out, temporary ones were never stored, and signing out empties it.
@MainActor final class DeskPublisher {
    static let shared = DeskPublisher()
    private var next: Task<Void, Never>?
    private var owner: String?

    private var started = false
    /// One set of observers serves every window.
    func start() {
        guard !started else { return }
        started = true
        for name in [CrewDesk.changed, ProjectDesk.changed, ChatArchive.stored] {
            NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: name, object: nil)
        }
        // Tasks that were cut off go on without a visit to their page.
        Task {
            guard let id = try? await HybridRuntime.archiveID(ChatAPI()) else { return }
            try? CrewDesk.shared.connect(id)
        }
    }
    /// Answers save often while they arrive. One copy a little later is enough.
    @objc private nonisolated func refresh() {
        Task { @MainActor in
            next?.cancel()
            next = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.publish()
            }
        }
    }
    private func publish() {
        guard let account = CrewDesk.shared.owner ?? ProjectDesk.shared.owner else {
            // Signed out, as opposed to not signed in yet.
            if owner != nil, DeskSnapshot().save() { WidgetCenter.shared.reloadAllTimelines() }
            owner = nil
            return
        }
        owner = account
        guard let archive = try? ChatArchive(user: account) else { return }
        if Self.snapshot(threads: archive.threads, crew: CrewDesk.shared.runs, projects: ProjectDesk.shared.projects).save() {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
    static func snapshot(threads: [LocalThread], crew: [CrewRun], projects: [Project]) -> DeskSnapshot {
        let open = threads.filter { $0.bot != true && !$0.belongsToDesk && $0.deleted == nil && $0.locked != true && $0.archived != true && !$0.turns.isEmpty }
            .sorted { $0.pinned == $1.pinned ? $0.updated > $1.updated : $0.pinned }
        func state(_ value: Project.Errand.State) -> DeskSnapshot.Work.State { .init(rawValue: value.rawValue) ?? .stopped }
        var work = crew.map { DeskSnapshot.Work(id: $0.id.uuidString, title: $0.title, who: $0.member, state: state($0.state), date: $0.finished ?? $0.created, thread: $0.thread.uuidString) }
        for project in projects {
            work += project.errands.map { .init(id: $0.id.uuidString, title: $0.title, who: project.name, state: state($0.state), date: $0.created, thread: $0.thread.uuidString) }
        }
        work.sort { $0.isOpen == $1.isOpen ? $0.date > $1.date : $0.isOpen }
        return DeskSnapshot(work: Array(work.prefix(8)), chats: open.prefix(8).map { .init(id: $0.id.uuidString, title: $0.title, pinned: $0.pinned) })
    }
}
