import CryptoKit
import Foundation
import Synchronization

final class PrivacyShield:Sendable {
    let book:ShieldBook, vault:ShieldVault
    let naming:(any ShieldNaming)?, known:@Sendable () async -> [ShieldKnown], keep:@Sendable () -> Set<String>
    let reader:(@Sendable (String) async -> [ShieldFinding])?, media:(any ShieldMedia)?
    init(folder:URL,store:any ShieldKeyStore = AIVault(),now:@escaping AIClock = { Date() },
         naming:(any ShieldNaming)? = nil,known:@escaping @Sendable () async -> [ShieldKnown] = { [] },
         keep:@escaping @Sendable () -> Set<String> = { [] },
         reader:(@Sendable (String) async -> [ShieldFinding])? = nil,media:(any ShieldMedia)? = nil) throws {
        vault = try ShieldVault(folder:folder,store:store,now:now); book = vault.book
        self.naming = naming; self.known = known; self.keep = keep; self.reader = reader; self.media = media
    }
    struct Plan:Sendable {
        var request:AIRequest, session:ShieldSession, scope:ShieldScope, receipt:ShieldReceipt, operation:AIEngine.Operation
    }
    private struct ExtraNames:ShieldNaming {
        var base:(any ShieldNaming)?, hits:[String:[ShieldFinding]]
        func names(in text:String) -> [ShieldFinding] { (base?.names(in:text) ?? []) + (hits[text] ?? []) }
    }
    private func read(_ request:AIRequest) async -> (any ShieldNaming)? {
        guard let reader else { return naming }
        // A task group would wait at scope exit for a non-cooperative model.
        let pair = AsyncStream<[String:[ShieldFinding]]>.makeStream()
        let work = Task {
            var hits:[String:[ShieldFinding]] = [:]
            for s in ShieldSession.texts(request) where !s.isEmpty && hits[s] == nil {
                if Task.isCancelled { return }
                hits[s] = await reader(s).filter { hit in
                    hit.range.lowerBound >= 0 && hit.range.upperBound <= s.utf16.count && !hit.range.isEmpty &&
                        Range(NSRange(hit.range),in:s) != nil
                }
            }
            pair.continuation.yield(hits); pair.continuation.finish()
        }
        let timer = Task {
            try? await Task.sleep(for:.seconds(3)); pair.continuation.finish()
        }
        defer { work.cancel(); timer.cancel(); pair.continuation.finish() }
        for await hits in pair.stream { return ExtraNames(base:naming,hits:hits) }
        return naming
    }
    private struct Seen:Hashable,Sendable { var provider:UUID, place:UUID?, reason:ShieldReason, what:Data? }
    private let agreed = Mutex<Set<Seen>>([])
    private static let blocked = AIFault(.shielded,"Privacy Shield blocked this destination.")
    private func allowed(_ reason:ShieldReason,_ p:AIProvider,_ ask:AIAsk,_ s:ShieldSession,_ what:Data? = nil) async throws -> Bool {
        if s.mode == .localOnly { return false }
        if book.snapshot.allowed[p.id]?.contains(reason) == true { return true }
        let question = ShieldQuestion(provider:p,reason:reason,counts:s.counts,items:s.items)
        // A yes is for this picture, recording or question and this conversation. The same thing comes along again with
        // every further message, and is not asked about twice. The next one is. Reading aloud goes sentence by sentence,
        // so there a yes is for the whole conversation.
        let key = Seen(provider:p.id,place:ask.place,reason:reason,what:what)
        if let what, !what.isEmpty, agreed.withLock({ $0.contains(key) }) { return true }
        guard await ask.unsafe?(question) == true else { return false }
        if let what, !what.isEmpty { agreed.withLock { _ = $0.insert(key) } }
        return true
    }
    func prepare(_ input:AIRequest,_ p:AIProvider,_ ask:AIAsk,_ op:AIEngine.Operation,
                 previous:ShieldSession.Mapping?,now:Date) async throws -> Plan {
        let settings = book.snapshot
        let mode = p.grants.masks ? settings.mode(provider:p.id,dot:ask.dot,conversation:ask.place) : .off
        let embedding:Bool
        if case .embed = op { embedding = true } else { embedding = false }
        let scope = ShieldScope(conversation:ask.place,dot:embedding && ask.place == nil ? nil : ask.dot,
                                provider:p.id,fleeting:ask.fleeting)
        let known = mode == .off ? [] : await known()
        let tagger = mode == .strict ? await read(input) : naming
        let exclusions = keep()
        var s = ShieldSession(mode:mode,kinds:settings.kinds,words:settings.words,known:known,keep:exclusions,
                              names:tagger,mapping:previous ?? .init())
        s.restores = settings.restores; s.own = ask.own
        let job = ShieldMediaJob(mode:mode,find:{ text in
            ShieldDetector().find(text,mode:mode,kinds:settings.kinds,words:settings.words,known:known,keep:exclusions,names:tagger)
        },faces:mode == .strict || mode == .localOnly)
        var request = input, changed = 0, held = 0
        // A service that writes speech down has to hear it. That is asked once in a conversation, not with every sentence.
        var listens = false
        if case .hear = op { listens = true }
        func clean(_ m:AIMedia) async throws -> AIPart {
            if mode == .off { return .media(m) }
            let reason:ShieldReason = m.kind == .audio ? .audio : m.kind == .video ? .video : m.kind == .image ? .picture : .document
            switch await media?.clean(m,job) ?? .unsafe(reason) {
            case .clean(let safe,let did,let counts):
                if did { changed += 1 }
                s.counts.merge(counts,uniquingKeysWith:+); return .media(safe)
            case .text(let text,let counts):
                held += 1; s.counts.merge(counts,uniquingKeysWith:+); return .text(text)
            case .unsafe(let reason):
                guard try await allowed(reason,p,ask,s,listens ? Data("heard".utf8) : Data(SHA256.hash(data:m.data))) else { throw Self.blocked }
                return .media(m)
            }
        }
        for i in request.messages.indices {
            for j in request.messages[i].parts.indices {
                switch request.messages[i].parts[j] {
                case .media(let m): request.messages[i].parts[j] = try await clean(m)
                case .result(var r):
                    let original = r.media; r.media = []
                    for m in original {
                        switch try await clean(m) {
                        case .media(let safe): r.media.append(safe)
                        case .text(let t): r.text += "\n"+t
                        default: break
                        }
                    }
                    request.messages[i].parts[j] = .result(r)
                default: break
                }
            }
        }
        // Auxiliary adapters take one option outside AIRequest. Include it in the same atomic mapping.
        var operation = op
        switch op {
        case .speak(let option),.draw(.some(let option)),.hear(.some(let option)): request.stops.append(option)
        default: break
        }
        var (covered,session) = try await vault.cover(request,scope:scope,session:s,embedding:embedding)
        if covered.stops.count > input.stops.count {
            let safe = covered.stops.removeLast()
            switch op {
            case .speak: operation = .speak(safe)
            case .draw: operation = .draw(safe)
            case .hear: operation = .hear(safe)
            default: break
            }
        }
        if mode == .localOnly && (session.count > 0 || held+changed > 0) { throw Self.blocked }
        var reason:ShieldReason?
        switch op {
        // What is said aloud cannot be turned back. A picture or film is made from the covered words, which is enough.
        case .speak: reason = .spoken
        default: break
        }
        if let reason, session.count > 0 {
            if try await allowed(reason,p,ask,session,Data("aloud".utf8)) {
                var credentials = ShieldSession(mode:.off,mapping:session.mapping)
                // The consent covers only the words that will be rendered, never file names or metadata.
                if let first = request.messages.first?.parts.first, case .text(let prompt) = first {
                    covered.messages[0].parts[0] = .text(credentials.preview(prompt).text)
                }
            } else if reason == .spoken { throw Self.blocked }
        }
        if mode == .strict, session.counts[.date] != nil || session.counts[.birthday] != nil {
            let prompt = request.messages.last?.text.lowercased() ?? ""
            // Every date is moved by the same number of days, so order and distance stay right. Only an age, a day of the
            // week or a holiday needs the date itself. Without a yes the moved dates go out.
            if prompt.range(of:#"how old|\bage\b|week ?day|day of the week|zodiac|holiday|幾歲|几岁|年齡|年龄|星期幾|星期几|禮拜幾|星座|曜日|何歳|요일|몇 살|quel jour|quel âge|welcher (?:wochen)?tag|wie alt|qué día|cuántos años|che giorno|quanti anni|que dia|quantos anos|welke dag|hoe oud|أي يوم|كم عمر|איזה יום|בן כמה"#,options:.regularExpression) != nil,
               try await allowed(.dates,p,ask,session) {
                var open = ShieldSession(mode:.custom,kinds:Set(ShieldKind.allCases).subtracting([.date,.birthday]),words:settings.words,known:known,keep:exclusions,
                                         names:tagger,mapping:session.mapping)
                open.restores = settings.restores; open.own = ask.own
                (covered,session) = try await vault.cover(request,scope:scope,session:open,embedding:embedding)
                session.mode = mode
            }
        }
        let receipt = ShieldReceipt(date:now,provider:p.id,model:input.model,mode:mode,counts:session.counts,
                                    sent:covered.messages.last(where:{ $0.role == .user })?.text ?? "",instruction:covered.system,
                                    changedMedia:changed,heldMedia:held)
        return Plan(request:covered,session:session,scope:scope,receipt:receipt,operation:operation)
    }
}
