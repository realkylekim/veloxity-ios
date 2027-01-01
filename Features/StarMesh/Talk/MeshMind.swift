import Foundation

/// Asking the model on another device, and answering for others.
enum MeshMindWord:Codable,Sendable {
    struct Turn:Codable,Sendable,Equatable { let mine:Bool, text:String }
    case ask(String,rules:String,turns:[Turn],limit:Int)
    case line(String,Int)
    case text(String,at:Int,String)
    case done(String,text:String,model:String,tokens:Int,seconds:Double)
    case no(String,Refusal)
    case stop(String)
    enum Refusal:String,Codable,Sendable,Error { case off, people, busy, tired, spent, failed, gone }
}

/// Lets one stranger's question after the other use the model here, within what the owner allows.
@MainActor final class MeshHost {
    struct Rules { var open = false, minutes = 20 }
    typealias Run = @Sendable (_ rules:String,_ turns:[MeshMindWord.Turn],_ limit:Int,_ update:@escaping @Sendable (String) async -> Void) async throws -> (String,Int,Double,String)
    private struct Job { let id:String, from:MeshAddress, rules:String, turns:[MeshMindWord.Turn], limit:Int }
    private var line:[Job] = [], now:(id:String,from:MeshAddress,task:Task<Void,Never>)?
    private let send:@MainActor (MeshMindWord,MeshAddress) async -> Bool, run:Run
    /// Why this device does not answer now, if it does not.
    var closed:() -> MeshMindWord.Refusal? = { .off }
    var spent:(Double)->Void = { _ in }
    var working:Bool { now != nil }
    var changed:()->Void = {}
    init(send:@escaping @MainActor (MeshMindWord,MeshAddress) async -> Bool,run:@escaping Run) { self.send = send; self.run = run }

    func take(_ word:MeshMindWord,from address:MeshAddress,allowed:Bool) {
        switch word {
        case .ask(let id,let rules,let turns,let limit):
            let size = rules.utf8.count + turns.reduce(0) { $0 + $1.text.utf8.count }
            let no:MeshMindWord.Refusal? = closed() ?? (!allowed ? .people : line.count >= 4 || line.contains { $0.from == address } || now?.from == address ? .busy : id.count > 64 || size > 48_000 || turns.isEmpty ? .failed : nil)
            if let no { Task { _ = await send(.no(id,no),address) }; return }
            line.append(Job(id:id,from:address,rules:rules,turns:turns,limit:min(1024,max(16,limit))))
            if now != nil { let place = line.count; Task { _ = await send(.line(id,place),address) } }
            next()
        case .stop(let id):
            line.removeAll { $0.id == id && $0.from == address }
            if now?.id == id, now?.from == address { now?.task.cancel() }
        default: break
        }
    }
    func halt() { let jobs = line; line = []; now?.task.cancel(); for job in jobs { Task { _ = await send(.no(job.id,.gone),job.from) } } }
    private func next() {
        guard now == nil, !line.isEmpty else { return }
        let job = line.removeFirst()
        now = (job.id,job.from,Task { [weak self] in await self?.work(job) })
        changed()
    }
    private func work(_ job:Job) async {
        let began = Date()
        let said = MeshSaid()
        do {
            let send = send
            let out = try await run(job.rules,job.turns,job.limit) { text in
                guard let (at,more) = await said.next(text) else { return }
                if !(await send(.text(job.id,at:at,more),job.from)) { withUnsafeCurrentTask { $0?.cancel() } }
            }
            try Task.checkCancellation()
            _ = await send(.done(job.id,text:out.0,model:out.3,tokens:out.1,seconds:out.2),job.from)
        } catch { _ = await send(.no(job.id,closed() ?? (error is CancellationError ? .gone : .failed)),job.from) }
        spent(Date().timeIntervalSince(began))
        now = nil; changed(); next()
    }
}
/// Sends only what is new, a few times a second.
private actor MeshSaid {
    private var text = "", at = ContinuousClock.now - .seconds(1)
    func next(_ now:String) -> (Int,String)? {
        guard now.count > text.count, at.duration(to:.now) > .milliseconds(180) else { return nil }
        let start = now.hasPrefix(text) ? text.count : 0
        text = now; at = .now
        return (start,String(now.dropFirst(start)))
    }
}

/// The side that asks.
@MainActor final class MeshAsker {
    private struct Open { let from:MeshAddress, next:CheckedContinuation<MeshMindAnswer,any Error>, update:@MainActor (String,Int?)->Void; var text = "", at = ContinuousClock.now }
    private var open:[String:Open] = [:]
    private let send:@MainActor (MeshMindWord,MeshAddress) async -> Bool
    init(send:@escaping @MainActor (MeshMindWord,MeshAddress) async -> Bool) { self.send = send }
    func ask(_ address:MeshAddress,rules:String,turns:[MeshMindWord.Turn],limit:Int,patience:Duration = .seconds(90),update:@escaping @MainActor (_ text:String,_ place:Int?)->Void) async throws -> MeshMindAnswer {
        let id = MeshCode.random(12).hex
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { next in
                open[id] = Open(from:address,next:next,update:update)
                Task { if !(await send(.ask(id,rules:rules,turns:turns,limit:limit),address)) { end(id,.failure(MeshMindWord.Refusal.gone)) } }
                Task { while let one = open[id] { if one.at.duration(to:.now) > patience { end(id,.failure(MeshMindWord.Refusal.gone)); return }; try? await Task.sleep(for:.seconds(1)) } }
            }
        } onCancel:{ Task { @MainActor in self.end(id,.failure(CancellationError())); _ = await self.send(.stop(id),address) } }
    }
    private func end(_ id:String,_ result:Result<MeshMindAnswer,any Error>) { open.removeValue(forKey:id)?.next.resume(with:result) }
    /// Nobody waits for a device that has gone.
    func lost(_ gone:(MeshAddress)->Bool) { for (id,one) in open where gone(one.from) { end(id,.failure(MeshMindWord.Refusal.gone)) } }
    func take(_ word:MeshMindWord,from address:MeshAddress) {
        func mine(_ id:String) -> Bool { open[id]?.from == address }
        switch word {
        case .line(let id,let place) where mine(id): open[id]!.at = .now; open[id]!.update("",place)
        case .text(let id,let at,let more) where mine(id):
            open[id]!.at = .now
            // A gap is closed by the whole answer at the end.
            guard at <= open[id]!.text.count, open[id]!.text.count < 60_000 else { return }
            open[id]!.text = String(open[id]!.text.prefix(at)) + more; open[id]!.update(open[id]!.text,nil)
        case .done(let id,let text,let model,let tokens,let seconds) where mine(id): end(id,.success(MeshMindAnswer(text:String(text.prefix(60_000)),model:String(model.prefix(120)),tokens:tokens,seconds:seconds)))
        case .no(let id,let why) where mine(id): end(id,.failure(why))
        default: break
        }
    }
}
struct MeshMindAnswer:Sendable { let text:String, model:String, tokens:Int, seconds:Double }
