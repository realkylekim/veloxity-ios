import Foundation

struct AILabelled:Sendable {
    var request:AIRequest
    var labels:[[[AIDatum]]]
    var additional:Set<AIDatum>
    init(_ request:AIRequest,labels:[[[AIDatum]]] = [],additional:Set<AIDatum> = []) {
        self.request = request; self.labels = labels; self.additional = additional
    }
    struct Part:Sendable,Hashable {
        var message:Int, part:Int, kinds:Set<AIDatum>
    }
    var parts:[Part] {
        var all:[Part] = []
        var global = additional
        if !request.system.isEmpty || !request.tools.isEmpty || request.messages.isEmpty { global.insert(.conversation) }
        for (i,m) in request.messages.enumerated() {
            for (j,p) in m.parts.enumerated() {
                var kinds:Set<AIDatum> = [.conversation]
                if labels.indices.contains(i), labels[i].indices.contains(j) { kinds.formUnion(labels[i][j]) }
                func add(_ media:AIMedia) {
                    switch media.kind {
                    case .audio: kinds.insert(.audio)
                    case .document: kinds.insert(.documents)
                    case .video,.image: kinds.insert(.photos)
                    }
                }
                if case .media(let media) = p { add(media) }
                if case .result(let result) = p, result.name != AIToolShelf.name { kinds.insert(.toolResults); result.media.forEach(add) }
                all.append(Part(message:i,part:j,kinds:kinds))
            }
        }
        global.formUnion(Set(labels.flatMap { $0.flatMap { $0 } }).subtracting(all.flatMap(\.kinds)))
        if !global.isEmpty { all.append(Part(message:-1,part:-1,kinds:global)) }
        return all
    }
    var kinds:Set<AIDatum> { Set(parts.flatMap(\.kinds)) }
    var counts:[AIDatum:Int] {
        parts.reduce(into:[:]) { d,part in for k in part.kinds { d[k,default:0] += 1 } }
    }
    mutating func replace(_ messages:[AIMessage]) {
        additional = kinds; labels = []; request.messages = messages
    }
}
enum AIPrivacy {
    struct Question:Sendable {
        var provider:AIProvider, parts:[AILabelled.Part]
        var kinds:Set<AIDatum> { Set(parts.flatMap(\.kinds)) }
    }
    enum Decision:Sendable { case allowed, ask(Question), refused(AIFault.Kind) }
    struct Preview:Sendable {
        var provider:AIProvider, request:AIRequest, wire:URLRequest?
        var bytes:Int, tokens:Int, masked:Int, report:AIContext.Report
    }
    static func online(_ reach:AIReach,_ routing:AIRouting) -> Bool {
        !routing.offline || reach == .device || routing.allowNetwork && reach == .network
    }
    static func check(_ labelled:AILabelled,provider:AIProvider,routing:AIRouting) -> Decision {
        guard online(provider.reach,routing) else { return .refused(.offline) }
        var questions:[AILabelled.Part] = []
        for var part in labelled.parts {
            if part.kinds.contains(where:{ provider.grants.answer($0) == .never }) { return .refused(.notAllowed) }
            part.kinds = part.kinds.filter { provider.grants.answer($0) == .ask }
            if !part.kinds.isEmpty { questions.append(part) }
        }
        return questions.isEmpty ? .allowed : .ask(Question(provider:provider,parts:questions))
    }
}

actor AIJournal {
    struct Entry:Codable,Sendable {
        var date:Date, provider:UUID, model:String, task:AITask, counts:[AIDatum:Int], masked:Int
        /// Kinds of details the shield covered, and how many. Never the words. Missing in older entries.
        var covered:[ShieldKind:Int]?
        var shielded:[ShieldKind:Int] { covered ?? [:] }
    }
    private let file:AIFile
    private(set) var entries:[Entry]
    init(folder:URL = AIFile.root) throws {
        let file = try AIFile(folder,"access.json")
        self.file = file; entries = Array(try file.load([Entry]()).suffix(5000))
    }
    func record(_ entry:Entry) throws { try append([entry]) }
    func append(_ batch:[Entry]) throws {
        let next = Array((entries + batch).suffix(5000))
        try file.save(next); entries = next
    }
    func export() throws -> Data { try JSONEncoder().encode(entries) }
    func clear() throws { try file.save([Entry]()); entries = [] }
}
