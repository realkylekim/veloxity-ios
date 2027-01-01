import UIKit
import UniformTypeIdentifiers

/// Pictures on the pasteboard, for the composer. They arrive as the files they were copied as, so a GIF still moves.
@MainActor enum PastedMedia {
    private static let kinds:[UTType] = [.gif,.png,.jpeg,.heic,.webP,.tiff]

    /// Copied words stay words, also when a picture of them was copied along.
    static func waiting(_ board:UIPasteboard = .general) -> Bool { board.contains(pasteboardTypes:kinds.map(\.identifier)) && !board.hasStrings }

    static func kind(_ provider:NSItemProvider) -> UTType? {
        let offered = provider.registeredTypeIdentifiers
        return kinds.first { offered.contains($0.identifier) }
    }
    static func read(_ providers:[NSItemProvider],receive:@escaping @MainActor (DraftFile)->Void) {
        Task {
            for provider in providers {
                guard let type = kind(provider), let data = await load(provider,type), !data.isEmpty else { continue }
                let ending = type.preferredFilenameExtension ?? "jpg"
                receive(DraftFile(name:(type == .gif ? "GIF." : "Photo.") + ending,mime:type.preferredMIMEType ?? "image/jpeg",bytes:data))
            }
        }
    }
    private static func load(_ provider:NSItemProvider,_ type:UTType) async -> Data? {
        await withCheckedContinuation { done in
            _ = provider.loadDataRepresentation(for:type) { data,_ in done.resume(returning:data) }
        }
    }
}
