import Foundation

/// What is said, in one form for every service. An adapter turns it into the words of its own service and back.
struct AIMessage:Hashable,Sendable,Codable {
    enum Role:String,Sendable,Codable { case user, assistant, tool }
    var role:Role
    var parts:[AIPart]
    init(_ role:Role,_ parts:[AIPart]) { self.role = role; self.parts = parts }
    init(_ role:Role,_ text:String) { self.init(role,[.text(text)]) }
    var text:String { parts.compactMap { if case .text(let v) = $0 { v } else { nil } }.joined() }
}

enum AIPart:Hashable,Sendable,Codable {
    case text(String)
    case media(AIMedia)
    case call(AIToolCall)
    case result(AIToolResult)
    /// Thinking that a service wants back unchanged in the next round. `sealed` is opaque and belongs to `service`; no other service gets it.
    case thinking(text:String,sealed:AIJSON?,service:String)
}
struct AIMedia:Hashable,Sendable,Codable {
    enum Kind:String,Sendable,Codable { case image, audio, video, document }
    var kind:Kind, mime:String, data:Data, name:String?
    init(_ kind:Kind,_ mime:String,_ data:Data,name:String? = nil) { self.kind = kind; self.mime = mime; self.data = data; self.name = name }
}
struct AIToolSpec:Hashable,Sendable { var name:String, about:String, schema:AIJSON }
struct AIToolCall:Hashable,Sendable,Codable {
    var id:String, name:String
    /// Always an object. What could not be read is an empty object and `broken` holds the raw text.
    var arguments:AIJSON
    var broken:String?
    /// What the service wants back with the call, such as a thought signature. Opaque, see `AIPart.thinking`.
    var sealed:AIJSON?
    init(id:String,name:String,arguments:AIJSON,broken:String? = nil,sealed:AIJSON? = nil) { self.id = id; self.name = name; self.arguments = arguments; self.broken = broken; self.sealed = sealed }
}
struct AIToolResult:Hashable,Sendable,Codable { var id:String, name:String, text:String, failed = false, media:[AIMedia] = [] }

struct AIRequest:Sendable {
    enum Choice:Hashable,Sendable { case auto, none, required, only(String) }
    enum Effort:String,Sendable,Codable,CaseIterable { case auto, off, low, medium, high }
    var model:String
    var system = ""
    var messages:[AIMessage] = []
    var tools:[AIToolSpec] = []
    var choice = Choice.auto
    /// The answer must follow this JSON schema.
    var schema:AIJSON?, schemaName = "answer"
    var effort = Effort.auto
    var limit:Int?
    var temperature:Double?, topP:Double?, stops:[String] = []
    /// The service's own search. Only sent where the model has it.
    var searches = false
    var streams = true
    /// What this service alone understands. Joined over the finished body.
    var extra:AIJSON = [:]
    init(model:String,system:String = "",messages:[AIMessage] = []) { self.model = model; self.system = system; self.messages = messages }
}

struct AIUsage:Hashable,Sendable,Codable {
    /// Everything read, the cached part included. Services that leave the cached part out get it added here.
    var input = 0, output = 0, cached = 0, cacheWritten = 0, thinking = 0
    /// What the service itself says it cost, in US dollars.
    var billed:Double?
    var isEmpty:Bool { input == 0 && output == 0 }
}
enum AIStop:Hashable,Sendable { case done, tools, length, filtered, other(String) }
enum AIEvent:Sendable {
    case text(String)
    case thinking(String)
    /// Complete, with arguments. Pieces are put together by the adapter.
    case call(AIToolCall)
    case media(AIMedia)
    case source(url:String,title:String?)
    /// The newest state, not a difference.
    case usage(AIUsage)
    /// Thinking to be sent back in the next round, whole.
    case kept(AIPart)
    /// Always last. A stream that ends without it broke off.
    case stop(AIStop)
}
struct AIAnswer:Sendable {
    var text = "", thinking = "", calls:[AIToolCall] = [], media:[AIMedia] = [], sources:[(url:String,title:String?)] = [], usage = AIUsage(), kept:[AIPart] = [], stop:AIStop?
    /// As the message that goes into the next round.
    var message:AIMessage { AIMessage(.assistant,kept + (text.isEmpty ? [] : [.text(text)]) + media.map(AIPart.media) + calls.map(AIPart.call)) }
    mutating func add(_ event:AIEvent) {
        switch event {
        case .text(let v): text += v; case .thinking(let v): thinking += v; case .call(let v): calls.append(v); case .media(let v): media.append(v)
        case .source(let url,let title): if !sources.contains(where:{ $0.url == url }) { sources.append((url,title)) }
        case .usage(let v): usage = v; case .kept(let v): kept.append(v); case .stop(let v): stop = v
        }
    }
}

/// Why a service could not answer. Never holds what the service wrote back, since some repeat the key.
struct AIFault:Error,Hashable,Sendable {
    enum Kind:String,Sendable,Codable {
        case shielded, setup, credentials, forbidden, missing, rejected, tooLong, busy, down, offline, timeout, interrupted, unreadable, unsupported, filtered, notAllowed, overBudget, cancelled
    }
    var kind:Kind
    var status:Int?
    /// Seconds the service asks to wait.
    var wait:Double?
    /// English, short, written by us. For the diagnosis page and the log.
    var note:String
    /// The name of the field that is wrong, for `setup`.
    var field:String?
    /// The person said no. Nobody else is to blame, and nothing is wrong.
    var declined = false
    init(_ kind:Kind,_ note:String,status:Int? = nil,wait:Double? = nil,field:String? = nil) { self.kind = kind; self.note = note; self.status = status; self.wait = wait; self.field = field }
    static func kept(_ note:String) -> AIFault { var fault = AIFault(.notAllowed,note); fault.declined = true; return fault }
    /// Worth another try, here or elsewhere, as long as nothing was shown yet.
    var passes:Bool { [.busy,.down,.offline,.timeout,.interrupted].contains(kind) }
}
