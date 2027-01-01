import Foundation

enum AIAbility:String,Codable,CaseIterable,Sendable {
    case text, reasoning, vision, imageMaking, imageEditing, hearing, transcription, speech, realtime, videoMaking, videoSeeing, embeddings, reranking, reading, translation
    case tools, parallelTools, structured, computer, webSearch, code, mixedOutput, caching, streaming
}
/// Whether a model can do something, and how that is known. What nobody said is `unknown`, never a guess from its name.
struct AIFact:Codable,Hashable,Sendable {
    enum Answer:String,Codable,Sendable { case yes, no, unknown }
    /// Later ones win.
    enum Source:Int,Codable,Sendable,Comparable { case none, service, tested, person; static func < (a:Self,b:Self) -> Bool { a.rawValue < b.rawValue } }
    var answer = Answer.unknown, source = Source.none
    static let unknown = AIFact()
}
/// US dollars for a million tokens.
struct AIPrice:Codable,Hashable,Sendable { var input:Double, output:Double, cached:Double?, cacheWritten:Double?; var source = AIFact.Source.service }

struct AIModel:Codable,Hashable,Sendable,Identifiable {
    /// What the service calls it.
    var name:String
    var title:String?
    var provider:UUID
    var facts:[AIAbility:AIFact] = [:]
    var context:Int?, limit:Int?
    var price:AIPrice?
    var efforts:[AIRequest.Effort]?
    var seen:Date?
    /// Written in by hand, not listed by the service.
    var own = false
    var id:AIModelID { AIModelID(provider:provider,name:name) }
    func can(_ ability:AIAbility) -> AIFact { facts[ability] ?? .unknown }
    init(name:String,title:String? = nil,provider:UUID) { self.name = name; self.title = title; self.provider = provider }
}
struct AIModelID:Codable,Hashable,Sendable { var provider:UUID, name:String }

/// The way a service talks. Each has an adapter of its own.
enum AIDialect:String,Codable,CaseIterable,Sendable {
    case openAIChat, openAIResponses, anthropic, gemini, ollama, cohere, bedrock, replicate, huggingFace, cloudflare
    /// Described by the person, see `AICustom`.
    case custom
}

/// A service the person has connected. It holds no secret: those are in the vault under `id`.
struct AIProvider:Codable,Hashable,Sendable,Identifiable {
    var id = UUID()
    var name = ""
    /// The entry in the catalogue it was made from, such as "openai", or "other".
    var service = "other"
    var icon:String?
    var base = ""
    var dialect = AIDialect.openAIChat
    var auth = AIAuth.bearer
    /// Not secret. Secret ones are in the vault.
    var headers:[String:String] = [:], query:[String:String] = [:]
    /// What a few services need besides an address: "region", "project", "deployment", "apiVersion", "account".
    var place:[String:String] = [:]
    var network = AINetwork()
    var custom:AICustom?
    var grants = AIGrants()
    /// Written in by hand or corrected by hand. Wins over what the service lists.
    var models:[AIModel] = []
    /// Joined into the body of every conversation request, and the effort where a question names none.
    var extra:AIJSON?, effort:AIRequest.Effort?
    var isOn = true
    /// On this device, in this network, or out there. Decided from the address, see `AIReach`.
    var reach:AIReach { AIReach(base) }
}
enum AIReach:String,Codable,Sendable {
    case device, network, internet
    init(_ address:String) {
        guard let host = URL(string:address)?.host()?.lowercased().trimmingCharacters(in:CharacterSet(charactersIn:"[]")) else { self = .internet; return }
        if ["localhost","127.0.0.1","::1"].contains(host) { self = .device; return }
        let parts = host.split(separator:".").compactMap { UInt8($0) }
        if parts.count == 4, host.split(separator:".").count == 4 {
            self = parts[0] == 127 ? .device : parts[0] == 10 || parts[0] == 192 && parts[1] == 168 || parts[0] == 172 && (16...31).contains(parts[1]) || parts[0] == 169 && parts[1] == 254 || parts[0] == 100 && (64...127).contains(parts[1]) ? .network : .internet; return
        }
        if host.contains(":") { self = host.hasPrefix("fe80") || host.hasPrefix("fc") || host.hasPrefix("fd") ? .network : .internet; return }
        self = host.hasSuffix(".local") || host.hasSuffix(".home.arpa") || !host.contains(".") ? .network : .internet
    }
}
enum AIAuth:Hashable,Sendable,Codable {
    case none, bearer, basic
    /// The key goes into this header, after `prefix`.
    case header(name:String,prefix:String)
    case query(name:String)
    case oauth(AIOAuth)
    /// AWS Signature Version 4. The secret holds access key, secret key and maybe a session token.
    case aws
    /// A Google service account. The secret holds its JSON.
    case google
}
struct AIOAuth:Codable,Hashable,Sendable { var authorize:String, token:String, client:String, scopes:[String] = [], redirect:String, audience:String?; var device:String? }
struct AINetwork:Codable,Hashable,Sendable {
    /// Seconds without a byte.
    var timeout = 90.0
    var retries = 2
    /// Requests in a minute. Nothing means no limit of ours.
    var pace:Int?
    var parallel = 4
    var proxy:String?
    /// SHA-256 of the public key of the server, base64. When there is one nothing else is trusted.
    var pin:String?
    /// Plain http is only for this device and the own network, and only when the person allowed it.
    var plain = false
}
/// Kinds of personal things. Each service has its own answer for each.
enum AIDatum:String,Codable,CaseIterable,Sendable { case conversation, photos, documents, location, health, memories, toolResults, audio }
struct AIGrants:Codable,Hashable,Sendable {
    enum Answer:String,Codable,Sendable { case allow, ask, never }
    var answers:[AIDatum:Answer] = [.conversation:.allow]
    /// Card numbers, keys, addresses and the like are covered before anything leaves.
    var masks = true
    var previews = false
    func answer(_ datum:AIDatum) -> Answer { answers[datum] ?? .ask }
}
/// What is secret about one service. Several, when somebody has several accounts there.
struct AISecret:Codable,Hashable,Sendable,Identifiable {
    var id = UUID()
    var label = ""
    /// Key, token, password, JSON of a service account; which one depends on `AIAuth`.
    var key = "", user = "", extra = ""
    var headers:[String:String] = [:]
    var refresh:String?, expires:Date?
    var added = Date()
    var isOn = true
}
