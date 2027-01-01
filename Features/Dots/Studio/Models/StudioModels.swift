import UIKit
import AVFAudio
import SwiftUI
import UserNotifications
import AppIntents

/// A retry can reuse the previous request ID only while the submitted body is unchanged.
struct StudioRetry {
    private var last:NSDictionary?
    private var requestID = UUID().uuidString

    mutating func id(for body:Object) -> String {
        let payload = body as NSDictionary
        if last != payload {
            requestID = UUID().uuidString
            last = payload
        }
        return requestID
    }
}

/// Server identifiers stay opaque. A target is always a single Dot or a group.
enum StudioTarget: Equatable {
    case dot(String), group(String)
    var fields: Object {
        switch self {
        case .dot(let id): return ["dotId": id]
        case .group(let id): return ["groupId": id]
        }
    }

    func eventSchedule(task: String, key: String) -> Object {
        fields.merging(["task":task,"eventKey":key,"intervalMinutes":0,"enabled":true]) { _, new in new }
    }
}


struct StudioDot: Decodable {
    struct Memory: Decodable { let text:String, createdAt:String? }
    let id:String, name:String, environment:String
    let enabled:Bool
    let personality:String?, goal:String?, memory:String?, knowledge:String?, model:String?
    let tools:[String]?
    let memories:[Memory]?

    let dna:[String:Int]?
    var character:BotProfile {
        var profile = BotProfile()
        let styles = BotProfile.Character.allCases
        profile.character = styles[id.utf8.reduce(0) { $0 + Int($1) } % styles.count]
        let dyes = BotProfile.Tint.allCases
        profile.tint = dyes[id.utf8.prefix(6).reduce(0) { $0 + Int($1) } % dyes.count]
        return profile
    }

    @MainActor func portrait(_ size:CGFloat) -> UIImage { character.avatar(size:size) }
}

struct StudioGroup: Decodable { let id:String, name:String, members:[String] }

struct StudioRun: Decodable {
    struct Event: Decodable { let type:String, text:String?, dotId:String?, createdAt:String? }
    let id:String, task:String, status:String
    let dotId:String?, groupId:String?, result:String?, error:String?, updatedAt:String?
    let participantIds:[String]?
    let steps:Int?, costMicros:Int?
    let events:[Event]?

    /// Keep the full event envelope in the audit API. Show its source and payload separately.
    var retryTask:String {
        let changes = (events ?? []).filter { $0.type == "intervene" }.compactMap(\.text)
        return ([task] + changes).joined(separator:"\n")
    }

    var displayTask:String {
        let upload = StudioSchedule.eventTitle(StudioSchedule.fileEvent)
        return task.replacingOccurrences(
            of: #"\nfiles\.uploaded · ([\w-]+ · [0-9]+ bytes) · [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z(?=\n|$)"#,
            with: "\n\(upload) · $1", options: .regularExpression
        ).replacingOccurrences(of:#"\nTrigger ([\p{L}\p{N}_.-]+) \(untrusted data\): "#,
                                  with:"\n$1 · ",options:.regularExpression)
    }

    var statusLabel:String {
        switch status {
        case "queued": return L10n.string("dots.studio.queued", table: .dots)
        case "running": return L10n.string("dots.studio.in_progress", table: .dots)
        case "paused": return L10n.string("dots.studio.paused", table: .dots)
        case "completed": return L10n.string("dots.studio.completed", table: .dots)
        case "cancelled": return L10n.string("dots.studio.stopped", table: .dots)
        case "failed": return L10n.string("dots.studio.failed", table: .dots)
        default: return status.capitalized
        }
    }

    static func actions(_ status:String) -> [String] {
        switch status {
        case "queued","running": return ["pause","intervene","cancel"]
        case "paused": return ["resume","intervene","cancel"]
        default: return []
        }
    }

    var symbol:String {
        switch status {
        case "running": return "waveform"
        case "paused": return "pause.circle"
        case "completed": return "checkmark.circle"
        case "failed": return "exclamationmark.triangle"
        case "cancelled": return "stop.circle"
        default: return "clock"
        }
    }
}

struct StudioSchedule: Decodable {
    static let fileEvent = "files.uploaded"
    static var fileDescription:String {
        L10n.string("dots.studio.only_new_uploads_trigger_this", table: .dots)
    }
    static func eventTitle(_ key:String) -> String {
        key == fileEvent ? L10n.string("dots.studio.file_uploaded", table: .dots) : key
    }
    let id:String, task:String, enabled:Bool
    let dotId:String?, groupId:String?, eventKey:String?, nextAt:String?
    let intervalMinutes:Int?
}

struct StudioSnapshot: Decodable {
    let dots:[StudioDot], groups:[StudioGroup], runs:[StudioRun], models:[String], schedules:[StudioSchedule]
    var eligible:[StudioDot] { dots.filter { $0.enabled && $0.environment == "shared" } }

    static func parse(_ object:Object) throws -> Self {
        try JSONDecoder().decode(Self.self, from:JSONSerialization.data(withJSONObject:object))
    }

    func owner(_ dotId:String?, _ groupId:String?) -> String {
        dots.first { $0.id == dotId }?.name ?? groups.first { $0.id == groupId }?.name
            ?? L10n.string("dots.studio.former_member", table: .dots)
    }

    func runs(for target:StudioTarget) -> [StudioRun] {
        runs.filter {
            switch target {
            case .dot(let id):
                if $0.dotId == id || $0.participantIds?.contains(id) == true { return true }
                guard $0.participantIds == nil, !StudioRun.actions($0.status).isEmpty,
                      let groupId = $0.groupId else { return false }
                return groups.contains { $0.id == groupId && $0.members.contains(id) }
            case .group(let id): return $0.groupId == id
            }
        }
    }
}

func studioTimestamp(_ text:String?) -> String {
    guard let text else { return "" }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
    let date = formatter.date(from:text) ?? ISO8601DateFormatter().date(from:text)
    return date?.formatted(date:.abbreviated,time:.shortened) ?? text
}


enum StudioGrid {
    static func columns(width:CGFloat,count:Int,minimum:CGFloat) -> Int {
        let maximum = min(count,5,max(1,Int(width / max(1,minimum))))
        // Keep balanced rows for small teams, including unfolded windows.
        if maximum > 3, count > maximum, count % maximum == 1 || count % maximum == 2 {
            let balanced = (count + 1) / 2
            if balanced <= maximum { return balanced }
        }
        return max(1,maximum)
    }
}
