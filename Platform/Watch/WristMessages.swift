import Foundation

// Only these values cross the paired device link. No cookies, model or tool state.
struct WristDot: Codable, Identifiable {
    let id:String
    let name:String
    let enabled:Bool
    var portrait:Data?
}

struct WristMessage: Codable, Identifiable {
    let id:String
    let dot:String
    let text:String
    let status:String
    let date:Date?
    var preview:String?
    var steps:Int?

    var control:String? {
        guard dot != "local" else { return nil }
        switch status {
        case "queued", "running": return "pause"
        case "paused": return "resume"
        default: return nil
        }
    }
}

struct WristEvent: Codable {
    let type:String
    let date:Date?
    // Only explicit discoveries have a body. Keep raw prompts and audit data off the watch.
    let text:String?
}

/// A task on the phone's desk. Its answer is read separately, page by page.
struct WristTask: Codable, Identifiable, Equatable {
    let id:String
    let title:String
    let who:String
    let state:String
    var line:String?
    let date:Date

    var isOpen:Bool { state == "waiting" || state == "running" }
}

enum WristRequest: Codable {
    case desk
    case hand(String,UUID)
    case answer(String,Int)
    case act(String,String)
    case follow(String,String,UUID)
    case inbox
    case portrait(String)
    case activity(String,String)
    case control(String,String,String)
    case transcribe(Data,String)
    case read(String,String,Int)
    case send(String,String,UUID)

    // A 16-second AAC clip can occupy 57 KB. Avoid JSON's base64 expansion.
    func encoded() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(self)
    }
    static func decode(_ data:Data) throws -> Self {
        if data.starts(with:Data("bplist".utf8)) { return try PropertyListDecoder().decode(Self.self,from:data) }
        return try JSONDecoder().decode(Self.self,from:data)
    }

    func instruction(in dots:[WristDot]) -> (dot:WristDot,text:String,key:UUID)? {
        guard case let .send(id,raw,key) = self,
              let dot = dots.first(where:{ $0.id == id && $0.enabled }) else { return nil }
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty, text.utf16.count <= 3000 else { return nil }
        return (dot,text,key)
    }
}

struct WristReply: Codable {
    var dots:[WristDot] = []
    var messages:[WristMessage] = []
    var events:[WristEvent]?
    var tasks:[WristTask]?
    /// The model on the phone only works while Veloxity is open there.
    var held:Bool?
    var receipt:String?
    var text:String?
    var next:Int?
    var error:String?

    static func page(_ text:String,offset:Int) -> Self {
        guard offset >= 0, let start = text.index(text.startIndex,offsetBy:offset,limitedBy:text.endIndex)
        else { return .init(error:"missing") }
        // One grapheme can contain thousands of scalars. Bound both visible length
        // and bytes, leaving room even for six-byte JSON control escapes.
        var end = start, count = 0, bytes = 0
        while end < text.endIndex && count < 2000 {
            let next = text.index(after:end)
            bytes += text[end..<next].utf8.count
            guard bytes < 9600 else { break }
            end = next
            count += 1
        }
        guard count > 0 || end == text.endIndex else { return .init(error:"size") }
        return .init(text:String(text[start..<end]),next:end < text.endIndex ? offset + count : nil)
    }
}
