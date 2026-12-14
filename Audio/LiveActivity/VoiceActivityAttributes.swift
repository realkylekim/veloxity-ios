import ActivityKit
import Foundation

/// This is the entire payload available outside the app. No transcripts,
/// user names, chat identifiers or microphone samples leave the conversation.
struct VoiceActivityAttributes: ActivityAttributes {
    let startedAt: Date
    enum ContentState: String, Codable, Hashable {
        case ready, listening, reviewing, replying, paused, ended
    }
}
