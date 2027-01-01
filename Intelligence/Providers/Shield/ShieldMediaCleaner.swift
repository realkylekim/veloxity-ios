import Foundation

struct ShieldMediaCleaner:ShieldMedia {
    var hear:(@Sendable (Data,String) async -> String?)? = nil

    func clean(_ media:AIMedia,_ job:ShieldMediaJob) async -> ShieldMediaResult {
        switch media.kind {
        case .video: return .unsafe(.video)
        case .audio:
            guard !media.data.isEmpty, let heard = await hear?(media.data,media.mime),
                  !heard.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return .unsafe(.audio) }
            return .text("[Transcript]\n" + heard,counts:[:])
        case .document:
            guard let text = try? ShieldDocument.read(media) else { return .unsafe(.document) }
            // Text goes through the engine once, with the conversation's replacement map.
            return .text(text,counts:[:])
        case .image:
            return (try? ShieldPicture.clean(media.data,job)) ?? .unsafe(.picture)
        }
    }
}

enum ShieldReadError:Error { case unreadable }
