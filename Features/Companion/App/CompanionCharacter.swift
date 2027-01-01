import SwiftUI
import UIKit

/// Stable bundle identifiers. Appearance variants share a dialogue identity.
enum CompanionCharacter: String, CaseIterable, Identifiable, Sendable {
    case lumine, ribbon

    var id: String { rawValue }
    var identity: Self {
        switch self {
        case .lumine, .ribbon: .lumine
        }
    }

    func folder(in root: URL) -> URL {
        let bundled = root.appendingPathComponent("Characters/" + rawValue, isDirectory: true)
        guard root.standardizedFileURL == Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets").standardizedFileURL
        else { return bundled }
        // The bundle keeps the rig and art. Meshes and textures arrive with the character's pack.
        return ModelFiles.shared.url("CompanionAssets/Characters/" + rawValue, request: false) ?? bundled
    }
    func manifest(in root: URL) -> URL {
        folder(in: root).appendingPathComponent("Rig.json")
    }

    static let installed: [Self] = {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets") else { return [] }
        return allCases.filter { (try? YunaRig.read(root, character: $0)) != nil }
    }()
    static let roster = installed.filter { item in
        installed.first(where: { $0.identity == item.identity }) == item
    }.map(\.identity)

    var appearances: [Self] { Self.installed.filter { $0.identity == identity } }
    private static let choiceKey = "companion.lastChosen"
    private var preferenceKey: String { "companion.appearance." + identity.id }

    func preferred(in defaults: UserDefaults, available: [Self] = Self.installed) -> Self {
        if let id = defaults.string(forKey: preferenceKey),
           let look = Self(rawValue: id), look.identity == identity, available.contains(look) { return look }
        if available.contains(self) { return self }
        return available.first { $0.identity == identity } ?? identity
    }

    // Resolve the route and look together. Only the explicit confirmation
    // key can bypass the chooser, never a remembered outfit or a preview.
    static func startup(defaults: UserDefaults, available: [Self] = Self.installed,
                        arguments: [String] = ProcessInfo.processInfo.arguments) -> (character: Self, choosing: Bool) {
        #if DEBUG
        if let i = arguments.firstIndex(of: "-companion-character"), i + 1 < arguments.count,
           let specified = Self(rawValue: arguments[i + 1]), available.contains(specified) { return (specified, true) }
        #endif
        let saved = defaults.string(forKey: choiceKey)
        let identities = available.map(\.identity)
        let selected = initial(in: identities, saved: saved)
        if let saved, let previous = Self(rawValue: saved), previous.identity == selected,
           identities.contains(selected) {
            return (previous.preferred(in: defaults, available: available), false)
        }
        let first = available.contains(selected) ? selected : available.first { $0.identity == selected }
        return (first ?? .lumine, true)
    }

    static func initial(in available: [Self], saved: String?) -> Self {
        if let saved, let identity = Self(rawValue: saved)?.identity, available.contains(identity) {
            return identity
        }
        return available.contains(.lumine) ? .lumine : available.first ?? .lumine
    }

    func remember(in defaults: UserDefaults) {
        defaults.set(id, forKey: preferenceKey)
    }

    func confirmChoice(in defaults: UserDefaults) {
        remember(in: defaults)
        defaults.set(identity.id, forKey: Self.choiceKey)
    }

    @MainActor var name: String { companionText("companion." + identity.rawValue) }
    @MainActor var label: String {
        companionText("companion.look." + (self == identity ? "original" : rawValue))
    }
    @MainActor var intro: String { companionText("companion." + identity.rawValue + "Intro") }
    @MainActor var pick: String { String(format: companionText("companion.chooseName"), name) }

    @MainActor private static let thumbnails: [Self: UIImage] = {
        var images: [Self: UIImage] = [:]
        for item in installed {
            if let url = Bundle.main.url(forResource: item.rawValue, withExtension: "png",
                                         subdirectory: "CompanionAssets/Characters/Thumbnails"),
               let image = UIImage(contentsOfFile: url.path) { images[item] = image }
        }
        return images
    }()
    @MainActor var thumbnail: UIImage? { Self.thumbnails[self] }
}

/// Publishing a small crop must not invalidate the entire 3D view on every frame.
@MainActor final class CompanionPortraitFeed: ObservableObject {
    @Published var image: UIImage?
}

/// The active model supplies live frames. Other identities use short loops
/// rendered by the same pipeline, without keeping additional rigs resident.
struct CompanionAvatar: View {
    let look: CompanionCharacter
    let active: Bool
    let feed: CompanionPortraitFeed
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if active {
            LiveAvatar(feed: feed, fallback: look.thumbnail)
        } else if !reduced && phase == .active {
            IdleAvatar(look: look).id(look)
        } else {
            Self.still(look.thumbnail)
        }
    }

    @ViewBuilder static func still(_ image: UIImage?) -> some View {
        if let image { Image(uiImage: image).resizable().scaledToFill() }
        else { Image(icon: "person.crop.circle.fill").resizable().scaledToFit() }
    }

    private struct LiveAvatar: View {
        @ObservedObject var feed: CompanionPortraitFeed
        let fallback: UIImage?
        var body: some View { CompanionAvatar.still(feed.image ?? fallback) }
    }

    private struct IdleAvatar: View {
        let look: CompanionCharacter
        @State private var frames: [UIImage] = []
        @State private var start = Date()
        var body: some View {
            TimelineView(.animation(minimumInterval: 1.0 / 12, paused: frames.isEmpty)) { tick in
                let index = max(0, Int(tick.date.timeIntervalSince(start) * 12)) % max(1, frames.count)
                CompanionAvatar.still(frames.isEmpty ? look.thumbnail : frames[index])
            }.task(id: look.id) {
                let name = look.id
                let images = await Task.detached(priority: .utility) {
                    let directory = "CompanionAssets/Characters/Thumbnails/" + name
                    return (Bundle.main.urls(forResourcesWithExtension: "jpg", subdirectory: directory) ?? [])
                        .sorted { $0.lastPathComponent < $1.lastPathComponent }
                        .compactMap { UIImage(contentsOfFile: $0.path)?.preparingForDisplay() }
                }.value
                guard !Task.isCancelled else { return }
                frames = images
            }
        }
    }
}
