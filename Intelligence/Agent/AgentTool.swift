import Foundation

/// One ability the assistant can call. Every engine (Apple's model, a local model, a provider, the cloud, the
/// keyboard) is given the same description and every call goes through the same checks.
struct AgentTool:Sendable {
    let name:String
    /// Written for the model, in English.
    let about:String
    let fields:[Field]
    /// The kind of personal data it touches. Nil for tools that need none.
    var source:String? = nil
    /// Written for the person, already in their language.
    let progress:String
    var risk:@Sendable (AgentArguments) -> Risk = { _ in .read }
    /// What will change, in the person's words. Asked for before anything is changed.
    var preview:@Sendable (AgentArguments) async -> AgentPreview? = { _ in nil }
    /// Why the arguments cannot be used, in words the model can act on.
    var check:@Sendable (AgentArguments) -> String? = { _ in nil }
    /// The words that would leave the device, for tools that go online.
    var sends:@Sendable (AgentArguments) -> String? = { _ in nil }
    /// Starts a search, or reads one thing the search found by its id.
    var leads = false, reads = false
    let run:@Sendable (AgentArguments) async throws -> AgentOutcome

    enum Risk:Int,Sendable,Comparable {
        /// Only looks.
        case read
        /// Adds or adjusts one thing that is easy to undo.
        case low
        /// Deletes, changes many things, or involves other people.
        case guarded
        static func < (a:Self,b:Self) -> Bool { a.rawValue < b.rawValue }
    }

    struct Field:Sendable {
        indirect enum Kind:Sendable { case text, number, flag, choice([String]), list([Field]), texts }
        let name:String
        let kind:Kind
        let note:String
        var needed = false
        init(_ name:String,_ kind:Kind = .text,_ note:String,needed:Bool = false) { self.name = name; self.kind = kind; self.note = note; self.needed = needed }

        var schema:[String:Any] {
            var value:[String:Any] = switch kind {
            case .text: ["type":"string"]
            case .number: ["type":"number"]
            case .flag: ["type":"boolean"]
            case .choice(let options): ["type":"string","enum":options]
            case .texts: ["type":"array","items":["type":"string"]]
            case .list(let fields): ["type":"array","items":Self.object(fields)]
            }
            value["description"] = note
            return value
        }
        static func object(_ fields:[Field]) -> [String:Any] {
            ["type":"object","properties":Dictionary(uniqueKeysWithValues:fields.map { ($0.name,$0.schema) }),"required":fields.filter(\.needed).map(\.name)]
        }
        /// The short form for small models: name, what it holds, and a mark when it can be left out.
        var brief:String {
            let body = switch kind {
            case .text: "string"
            case .number: "number"
            case .flag: "bool"
            case .choice(let options): options.joined(separator:"|")
            case .texts: "[string]"
            case .list(let fields): "[{" + fields.map(\.brief).joined(separator:", ") + "}]"
            }
            return name + (needed ? "" : "?") + ": " + body + (note.isEmpty ? "" : " (" + note + ")")
        }
    }
    var schema:[String:Any] { Field.object(fields) }
}

struct AgentPreview:Sendable,Equatable {
    struct Line:Sendable,Equatable { var icon = ""; var text:String; var detail = "" }
    var title:String
    var lines:[Line]
    /// Why a second look is needed, when it is.
    var caution = ""
    var confirm:String
    var destructive = false
    /// What the card in the conversation says once it is done.
    var done = ""
    /// A third choice that settles it for good.
    var always:String?
}

struct AgentOutcome:Sendable {
    /// Goes to the model.
    var text:String
    /// How many personal items the text holds.
    var count = 0
    /// The same by kind of data, when a tool reads several.
    var sources:[String:Int] = [:]
    /// The card for a change, when the tool knows more than its preview did.
    var act:TurnAct?
    /// What was read, so the answer can point at it.
    var cites:[TurnSource] = []
    /// Words written by someone else, or read from a picture or file. They can never ask for anything.
    var foreign = false
}

/// A problem the model can read and act on.
struct AgentProblem:LocalizedError { let text:String; init(_ text:String) { self.text = text }; var errorDescription:String? { text } }

/// What the model sent. Values are read leniently because small models get types wrong.
struct AgentArguments:@unchecked Sendable {
    let raw:[String:Any]
    init(_ raw:[String:Any]) { self.raw = raw }
    init?(json:String) {
        guard let data = json.data(using:.utf8), let value = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { return nil }
        raw = value
    }
    subscript(_ key:String) -> String? {
        let text = (raw[key] as? String ?? (raw[key] as? NSNumber)?.stringValue)?.trimmingCharacters(in:.whitespacesAndNewlines)
        return text?.isEmpty == false && text != "null" ? text : nil
    }
    func number(_ key:String) -> Double? { (raw[key] as? NSNumber)?.doubleValue ?? (raw[key] as? String).flatMap(Double.init) }
    func flag(_ key:String) -> Bool { raw[key] as? Bool ?? ((raw[key] as? String)?.lowercased() == "true") }
    func texts(_ key:String) -> [String] { raw[key] as? [String] ?? (self[key].map { [$0] } ?? []) }
    func list(_ key:String) -> [Self] { (raw[key] as? [[String:Any]] ?? (raw[key] as? [String:Any]).map { [$0] } ?? []).map(Self.init) }
    func date(_ key:String,zone:TimeZone = .current) -> Date? { self[key].flatMap { AgentClock.date($0,zone:zone) } }
    var json:String {
        guard JSONSerialization.isValidJSONObject(raw), let data = try? JSONSerialization.data(withJSONObject:raw,options:[.sortedKeys]) else { return "{}" }
        return String(decoding:data,as:UTF8.self)
    }
    var isEmpty:Bool { raw.isEmpty }
}

/// Dates as the model writes and reads them: local time, with the zone given once.
enum AgentClock {
    static func date(_ text:String,zone:TimeZone = .current) -> Date? {
        let text = text.trimmingCharacters(in:.whitespaces)
        let iso = ISO8601DateFormatter()
        for options in [[.withInternetDateTime,.withFractionalSeconds],[.withInternetDateTime]] as [ISO8601DateFormatter.Options] {
            iso.formatOptions = options
            if let date = iso.date(from:text) { return date }
        }
        let form = DateFormatter()
        form.locale = Locale(identifier:"en_US_POSIX")
        form.calendar = Calendar(identifier:.gregorian)
        form.timeZone = zone
        for pattern in ["yyyy-MM-dd'T'HH:mm:ss","yyyy-MM-dd'T'HH:mm","yyyy-MM-dd HH:mm:ss","yyyy-MM-dd HH:mm","yyyy-MM-dd"] {
            form.dateFormat = pattern
            if let date = form.date(from:text) { return date }
        }
        return nil
    }
    /// The coming week by name, so nobody has to count days.
    static func days(_ from:Date = Date()) -> String { "coming days: " + (1...7).compactMap { Calendar.current.date(byAdding:.day,value:$0,to:from) }.map { text($0,day:true) }.joined(separator:", ") }
    static func isDay(_ text:String?) -> Bool { text?.count == 10 }
    static func text(_ date:Date,zone:TimeZone = .current,day:Bool = false) -> String {
        let form = DateFormatter()
        form.locale = Locale(identifier:"en_US_POSIX")
        form.calendar = Calendar(identifier:.gregorian)
        form.timeZone = zone
        form.dateFormat = day ? "yyyy-MM-dd EEE" : "yyyy-MM-dd EEE HH:mm"
        return form.string(from:date)
    }
}
