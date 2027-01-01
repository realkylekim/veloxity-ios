import SwiftUI

/// Words of the shield, and names for what it knows.
enum ShieldWords {
    static func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.providers) : L10n.filled(key,table:.providers,values) }
    private static let scenes = [("Your words","A message with a few private things in it, as anyone would write it."),
        ("Found on this device","Names, numbers and addresses are recognised here. Nothing has left yet."),
        ("Exchanged","Something of the same kind takes each one’s place. What is true stays in the shield on this device."),
        ("Sent","The service gets a message that reads naturally and doesn’t name you."),
        ("Answered","It answers with the stand-ins. On the way back each one becomes what you wrote."),
        ("Yours again","You read the answer as if nothing had happened. The shield stays beside your message.")]
    static func scene(_ i:Int,note:Bool = false) -> String { say(note ? scenes[i].1 : scenes[i].0) }
    static func list(_ words:[String]) -> String { words.formatted(.list(type:.and).locale(AppLocalePreferences.shared.formattingLocale)) }
}
extension ShieldKind {
    var title:String {
        switch self {
        case .person: ShieldWords.say("Names of people"); case .organization: ShieldWords.say("Companies and schools"); case .project: ShieldWords.say("Projects and code names")
        case .email: ShieldWords.say("Email addresses"); case .phone: ShieldWords.say("Phone numbers"); case .address: ShieldWords.say("Street addresses"); case .coordinates: ShieldWords.say("Exact locations")
        case .host: ShieldWords.say("Internal servers"); case .ip: ShieldWords.say("Network addresses"); case .device: ShieldWords.say("Device identifiers")
        case .identity: ShieldWords.say("ID, passport and licence numbers"); case .bank: ShieldWords.say("Bank accounts"); case .card: ShieldWords.say("Payment cards"); case .credential: ShieldWords.say("Passwords and keys")
        case .health: ShieldWords.say("Patient numbers"); case .birthday: ShieldWords.say("Birthdays"); case .date: ShieldWords.say("Dates"); case .custom: ShieldWords.say("Your own words")
        }
    }
    var icon:String {
        switch self {
        case .person: "person"; case .organization: "building.2"; case .project: "blocks"; case .email: "envelope"; case .phone: "phone"; case .address: "house"; case .coordinates: "location"
        case .host: "server.rack"; case .ip: "network"; case .device: "iphone"; case .identity: "person.text.rectangle"; case .bank: "building.columns"; case .card: "creditcard"; case .credential: "key"
        case .health: "heart"; case .birthday: "gift"; case .date: "calendar"; case .custom: "character"
        }
    }
}
extension ShieldMode {
    var title:String { switch self { case .off: ShieldWords.say("Off"); case .automatic: ShieldWords.say("Automatic"); case .strict: ShieldWords.say("Strict"); case .custom: ShieldWords.say("My choice"); case .localOnly: ShieldWords.say("Stay on this device") } }
    var note:String {
        switch self {
        case .off: ShieldWords.say("Your words go out as you wrote them. Only passwords and keys are still covered.")
        case .automatic: ShieldWords.say("Private things are exchanged. Public names, dates and amounts stay, so answers stay right.")
        case .strict: ShieldWords.say("Exchanges more, even unfamiliar words that might be names. What can’t be made safe isn’t sent. Something can still slip through.")
        case .custom: ShieldWords.say("Exactly the kinds of details you pick.")
        case .localOnly: ShieldWords.say("A message with private things in it is answered by a model on this device, or not at all.")
        }
    }
}

/// What the pages show and change. The engine keeps it; this only mirrors it.
@MainActor @Observable final class ShieldStore {
    static let shared = ShieldStore()
    static let covered = Notification.Name("PrivacyShield.covered")
    private(set) var settings = ShieldSettings()
    /// What last went out from each conversation that has been open.
    private(set) var receipts:[UUID:[ShieldReceipt]] = [:]
    private init() { read() }
    var shield:PrivacyShield? { try? AIHub.shared.engine().shield }
    func read() { if let shield { settings = shield.book.snapshot } }
    func change(_ body:@escaping (inout ShieldSettings)->Void) {
        do { try shield?.book.change(body); read(); TouchFeedback.shared.play(.settle) } catch { ProviderStore.shared.fault = ProviderStore.words(error) }
    }
    func add(_ receipt:ShieldReceipt,to conversation:UUID) {
        receipts[conversation,default:[]].append(receipt)
        NotificationCenter.default.post(name:Self.covered,object:nil,userInfo:["conversation":conversation])
    }
    func load(_ conversation:UUID) async {
        guard receipts[conversation] == nil, let shield, case let kept = await shield.vault.receipts(conversation:conversation), !kept.isEmpty else { return }
        receipts[conversation] = kept
        NotificationCenter.default.post(name:Self.covered,object:nil,userInfo:["conversation":conversation])
    }
    /// The conversation is gone, and with it everything that could turn stand-ins back.
    static func forget(_ conversation:UUID) { AIHub.forgetShield(conversation); shared.receipts[conversation] = nil }
    func clear() { ProviderStore.shared.act { try await self.shield?.vault.clear(); self.receipts = [:]; self.read(); TouchFeedback.shared.play(.success) } }
}

/// The real engine at work on words that are typed for trying it out. Nothing of it is kept or sent.
struct ShieldStudio:Sendable {
    var session:ShieldSession
    init(_ mode:ShieldMode,known:[ShieldKnown] = []) {
        session = ShieldSession(mode:mode,known:known); session.names = (try? AIHub.shared.engine())?.shield.naming
    }
    /// The answer comes back in small pieces, cut anywhere, as from a real service.
    func bring(_ text:String,piece:Int = 3,_ each:(String)->Void) {
        var stream = ShieldRestorer(session), rest = text[...]
        while !rest.isEmpty { let part = rest.prefix(piece); rest = rest.dropFirst(piece); if let s = try? stream.feed(String(part)), !s.isEmpty { each(s) } }
        let last = stream.finish(); if !last.isEmpty { each(last) }
    }
    static func script() -> ShieldScript {
        let company = ShieldWords.say("Halden Works")
        var studio = ShieldStudio(.automatic,known:[ShieldKnown(text:company,kind:.organization)])
        let message = studio.session.preview(ShieldWords.say("Hi, my name is Daniel Chen and I work at Halden Works. Please call me at +1 202-555-0112 or write to daniel@halden.example."))
        // The answer is written with what the service was given. Only the engine can tell what each of them stands for.
        func given(_ kind:ShieldKind) -> String { message.spans.first { $0.kind == kind }?.instead ?? "" }
        let sent = ShieldWords.say("Thanks, %1$@. I’ll call %2$@ tomorrow and send the notes for %3$@ to %4$@.",given(.person),given(.phone),given(.organization),given(.email))
        return ShieldScript(message:message,answer:studio.answer(sent,message.spans))
    }
    /// Pairs what the service wrote with what is read here.
    func answer(_ sent:String,_ known:[ShieldSpan]) -> ShieldResult {
        var out = "", spans:[ShieldSpan] = [], at = sent.startIndex
        while at < sent.endIndex {
            if let one = known.filter({ !$0.instead.isEmpty && sent[at...].hasPrefix($0.instead) }).max(by:{ $0.instead.count < $1.instead.count }), let true_ = try? session.restore(one.instead), true_ != one.instead {
                let to = sent.utf16.distance(from:sent.startIndex,to:at), from = out.utf16.count
                out += true_; spans.append(ShieldSpan(kind:one.kind,original:true_,instead:one.instead,from:from..<out.utf16.count,to:to..<to + one.instead.utf16.count))
                at = sent.index(at,offsetBy:one.instead.count)
            } else { out.append(sent[at]); at = sent.index(after:at) }
        }
        return ShieldResult(original:out,text:sent,spans:spans)
    }
}
