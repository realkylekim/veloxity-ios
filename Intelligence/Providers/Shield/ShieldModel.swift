import Foundation

/// What is found in words before they leave, and what stands there instead. Nothing here leaves the device but the finished text.
enum ShieldKind:String,Codable,CaseIterable,Sendable {
    case person, organization, project, email, phone, address, coordinates, host, ip, device
    case identity, bank, card, credential, health, birthday, date, custom
}
/// `off` still covers credentials: a key that was typed by mistake helps no answer.
enum ShieldMode:String,Codable,CaseIterable,Sendable { case off, automatic, strict, custom, localOnly }

/// Something the person named themselves.
struct ShieldWord:Codable,Hashable,Sendable,Identifiable {
    var id = UUID()
    var text = "", kind = ShieldKind.custom
    /// `text` is a regular expression.
    var pattern = false
    /// Stands there instead. Empty means one is made up.
    var instead = ""
}
/// Someone or something known to be private, from the knowledge graph, the contacts or the names of the person's own things.
struct ShieldKnown:Hashable,Sendable { var text:String, kind:ShieldKind, aliases:[String] = [] }

/// What cannot be replaced without spoiling the answer, or cannot be made safe at all.
enum ShieldReason:String,Codable,CaseIterable,Sendable { case spoken, picture, video, audio, document, amounts, dates, place, outward }
struct ShieldQuestion:Sendable {
    var provider:AIProvider, reason:ShieldReason
    /// Kinds and how often. The words themselves are in `items`, for the eyes of the person alone.
    var counts:[ShieldKind:Int]
    var items:[String]
    /// The tool that wants the real words, for `outward`.
    var tool:String? = nil
}

struct ShieldSettings:Codable,Equatable,Sendable {
    var mode = ShieldMode.automatic
    /// Used by `custom`. The other modes choose for themselves.
    var kinds:Set<ShieldKind> = Set(ShieldKind.allCases)
    var words:[ShieldWord] = []
    var trusted:Set<UUID> = []
    var previews = false, restores = true
    var providers:[UUID:ShieldMode] = [:], dots:[UUID:ShieldMode] = [:], conversations:[UUID:ShieldMode] = [:]
    /// Reasons a service was given a lasting yes for.
    var allowed:[UUID:Set<ShieldReason>] = [:]
    /// Days a kept conversation keeps its mapping after it was last used.
    var days = 90
    /// The narrowest choice counts: conversation, Dot, service, everything. A trusted service is off unless something narrower says otherwise.
    func mode(provider:UUID?,dot:UUID?,conversation:UUID?) -> ShieldMode {
        if let conversation, let own = conversations[conversation] { return own }
        if let dot, let own = dots[dot] { return own }
        if let provider { if let own = providers[provider] { return own }; if trusted.contains(provider), mode != .localOnly { return .off } }
        return mode
    }
}

/// One replaced place, in UTF-16 units of the text before and after.
struct ShieldSpan:Codable,Hashable,Sendable { var kind:ShieldKind, original:String, instead:String, from:Range<Int>, to:Range<Int> }
struct ShieldResult:Sendable { var original:String, text:String, spans:[ShieldSpan] }

/// What went out, kept only on this device, encrypted, and with the conversation it belongs to.
struct ShieldReceipt:Codable,Identifiable,Sendable {
    var id = UUID()
    var date = Date()
    var provider:UUID
    var model:String
    var mode:ShieldMode
    var counts:[ShieldKind:Int]
    /// The newest words of the person and the instruction as they went out.
    var sent:String
    var instruction = ""
    /// Pictures and files: how many were changed, and how many were left out.
    var changedMedia = 0
    var heldMedia = 0
}
/// Which mapping belongs to a request.
struct ShieldScope:Hashable,Sendable {
    var conversation:UUID?
    var dot:UUID?
    var provider:UUID
    var fleeting = false
}
