import Foundation

final class AIEngine:Sendable {
    let registry:AIProviderRegistry, models:AIModelRegistry, router:AIRouter, journal:AIJournal
    let shield:PrivacyShield
    let context:AIContext, health:AIHealth, usage:AIUsageBook
    let transport:any AITransport, now:AIClock
    init(folder:URL = AIFile.root,vault:AIVault = AIVault(),transport:any AITransport,
         now:@escaping AIClock = { Date() },shield:PrivacyShield? = nil) throws {
        self.shield = try shield ?? PrivacyShield(folder:folder,store:vault,now:now)
        self.transport = transport; self.now = now
        registry = try AIProviderRegistry(folder:folder,vault:vault,now:now)
        context = try AIContext(folder:folder); journal = try AIJournal(folder:folder)
        health = AIHealth(now:now); usage = try AIUsageBook(folder:folder,now:now)
        models = AIModelRegistry(registry,transport:transport,health:health,now:now)
        router = AIRouter(registry:registry,health:health,usage:usage,context:context)
    }
    func stream(_ asked:AIAsk) -> AsyncThrowingStream<AIEvent,Error> {
        AIEventPipe.stream { [self] emit in
            do { _ = try await run(asked,op:.chat,emit:emit) }
            catch { throw Self.fault(error) }
        }
    }
    static func fault(_ error:Error) -> AIFault {
        if Task.isCancelled || error is CancellationError { return AIFault(.cancelled,"Cancelled.") }
        if let fault = error as? AIFault {
            var clean = AIFault(fault.kind,"AI request failed.",status:fault.status,wait:fault.wait); clean.declined = fault.declined
            return clean
        }
        return AIFault(.interrupted,"Request interrupted.")
    }
    private struct Prepared {
        var provider:AIProvider, model:AIModel, request:AIRequest, mask:ShieldSession, plan:PrivacyShield.Plan?, textTools:Bool
        var adapter:(any AIAdapter)?, runner:AIAsk.Runner?, quote:AIUsageBook.Quote
    }
    private func prepare(_ ask:AIAsk,_ place:AIPlace,_ op:Operation,_ previous:ShieldSession.Mapping?) async throws -> Prepared {
        let state = registry.snapshot.value
        guard let (provider,m) = ask.target(place,state), provider.isOn else { throw AIFault(.missing,"Provider unavailable.") }
        var p = provider
        switch AIPrivacy.check(ask.labelled,provider:p,routing:state.routing) {
        case .refused(let kind): throw AIFault(kind,"Access denied.")
        case .ask(let q):
            guard await ask.permission?(q) == true else { throw AIFault(.notAllowed,"Access denied.") }
            // "Always" has just been written down. Only the answers may differ, and none of them may be a no.
            let after = registry.snapshot.value
            if let (now,same) = ask.target(place,after), now != p {
                var old = now; old.grants.answers = p.grants.answers
                guard old == p, same == m else { throw AIFault(.notAllowed,"Provider changed.") }
                if case .refused(let kind) = AIPrivacy.check(ask.labelled,provider:now,routing:after.routing) { throw AIFault(kind,"Access denied.") }
                p = now
            }
        case .allowed: break
        }
        var input = ask.labelled.request
        if case .chat = op {
            if let extra = p.extra?.object { input.extra = .object(extra.merging(input.extra.object ?? [:]) { $1 }) }
            if input.effort == .auto, let effort = p.effort { input.effort = effort }
        }
        if m.can(.streaming).answer == .no { input.streams = false }
        let textTools = ask.forceTextTools || ask.textTools && m.can(.tools).answer == .no
        var mask = ShieldSession(), plan:PrivacyShield.Plan?
        var fit = try await context.fit(input,to:m,service:p.service,previous:ask.previous,summarize:ask.summarize)
        if place != .device {
            let protected = try await shield.prepare(fit.request,p,ask,op,previous:previous,now:now())
            fit.request = protected.request; mask = protected.session; plan = protected
        }
        if textTools { fit.request = AILoop.textForm(fit.request) }
        if place != .device || textTools {
            fit.report.input = await context.estimate(fit.request,for:m.id)
            if let cap = m.context, fit.report.input > cap - fit.report.output { throw AIFault(.tooLong,"Summary too long.") }
        }
        let r = fit.request
        ask.didFit?(place,fit.report)
        let adapter:(any AIAdapter)?, runner:AIAsk.Runner?
        if case .model = place {
            adapter = try AIAdapters.of(p.dialect); runner = nil
        } else {
            adapter = ask.builtinAdapters[place]; runner = place == .device ? ask.device : ask.cloud
        }
        if case .chat = op {} else {
            guard adapter != nil, fit.report.media.isEmpty else { throw AIFault(.unsupported,"Operation unavailable.") }
        }
        if p.grants.previews || place != .device && shield.book.snapshot.previews || ask.preview != nil && !ask.previewsOnWish {
            var wire:URLRequest?
            if case .chat = op, let adapter, runner == nil {
                let dummy = AILine(provider:p,secret:AISecret(),transport:AIBoundTransport(base:transport,provider:p,snapshot:registry.snapshot))
                wire = try adapter.preview(r,dummy)
            }
            let bytes = try wire?.httpBody?.count ?? (JSONEncoder().encode(r.messages).count + r.system.utf8.count)
            let preview = AIPrivacy.Preview(provider:p,request:r,wire:wire,bytes:bytes,tokens:fit.report.input,masked:mask.count,report:fit.report)
            guard await ask.preview?(preview) == true else { throw AIFault.kept("Preview declined.") }
        }
        let quote = AIUsageBook.Quote(model:m.id,dot:ask.dot,cost:AICost.before(r,m,input:fit.report.input))
        return Prepared(provider:p,model:m,request:r,mask:mask,plan:plan,textTools:textTools,adapter:adapter,runner:runner,quote:quote)
    }
    func run(_ asked:AIAsk,op:Operation,emit:@escaping AIEventPipe.Emit) async throws -> Output {
        try Task.checkCancellation()
        let route = try await router.route(asked)
        guard !route.chain.isEmpty else { throw route.failure }
        var ask = asked
        ask.origin = route.origin
        if route.action == .parallel, case .chat = op {
            let result = try await AIEnsemble(self).run(.comparison,ask,members:route.chain.map(\.place),
                                                        progress:asked.parallelProgress ?? { _ in })
            var state = AIEventState()
            for member in result.members {
                guard let answer = member.answer else { continue }
                var tail = answer.text[...]
                while !tail.isEmpty {
                    let chunk = tail.prefix(1 << 20), event = AIEvent.text(String(chunk))
                    try state.check(event,out:true); try await emit(event)
                    tail = tail[chunk.endIndex...]
                }
            }
            try await emit(.stop(.done)); return .chat(.done)
        }
        var last = route.failure
        for entry in route.chain {
            let place = entry.place
            var tried:Set<UUID> = [], prior = "", consumed = 0
            var approved:Prepared?, previous:ShieldSession.Mapping?
            while true {
                try Task.checkCancellation()
                let plan:Prepared
                do {
                    if let approved { plan = approved } else { plan = try await prepare(ask,place,op,previous) }
                }
                catch {
                    last = Self.fault(error)
                    if !prior.isEmpty || last.kind == .cancelled || last.kind == .notAllowed { throw last }
                    break
                }
                let p = plan.provider, m = plan.model
                if !prior.isEmpty && !plan.request.messages.contains(where:{ $0.role == .assistant }) {
                    throw AIFault(.tooLong,"No room for the partial answer.")
                }
                if p.reach.level < (ask.origin?.level ?? 3) { ask.origin = p.reach }
                let hold:UUID
                do { hold = try await usage.reserve(plan.quote) }
                catch { last = Self.fault(error); if !prior.isEmpty { throw last }; break }
                let key:AISecret
                do {
                    key = try await registry.keys.next(p,excluding:tried)
                    let origin = try await usage.origin(ask.conversation,starting:ask.origin ?? p.reach)
                    let current = registry.snapshot.value
                    guard ask.target(place,current)?.0 == p,
                          AIRouter.permits(p.reach,from:origin,task:ask.task,routing:current.routing),
                          AIRouter.permits(p.reach,from:ask.origin,task:ask.task,routing:current.routing)
                    else { throw AIFault(.notAllowed,"Destination changed.") }
                    try Task.checkCancellation()
                    try await health.begin(m.id,parallel:p.network.parallel)
                } catch {
                    await usage.release(hold)
                    if tried.isEmpty { last = Self.fault(error) }
                    if !prior.isEmpty || Task.isCancelled { throw last }
                    break
                }
                let start = now(), line = AILine(provider:p,secret:key,transport:AIBoundTransport(base:transport,provider:p,snapshot:registry.snapshot))
                var state = AIEventState(), output:Output?, failure:AIFault?
                state.configure(plan.mask,provider:p,ask:ask,textTools:plan.textTools)
                state.prior = String(prior.suffix(8192)); state.delivered = consumed
                var call = AICall(date:start,model:m.id,dot:ask.dot,conversation:ask.conversation,task:ask.task)
                call.key = p.auth == .none ? nil : key.id
                do {
                    try await journal.record(.init(date:start,provider:p.id,model:m.name,task:ask.task,
                                                    counts:ask.labelled.counts,masked:plan.mask.count,covered:plan.plan?.receipt.counts))
                    try Task.checkCancellation()
                    let current = registry.snapshot.value
                    guard ask.target(place,current)?.0 == p,
                          AIRouter.permits(p.reach,from:ask.origin,task:ask.task,routing:current.routing)
                    else { throw AIFault(.notAllowed,"Destination changed.") }
                    if let protected = plan.plan {
                        let receipt = protected.receipt
                        try await shield.vault.record(receipt,scope:protected.scope)
                        ask.didShield?(receipt)
                    }
                    ask.didChoose?(place)
                    if case .chat = op {
                        let stream:AsyncThrowingStream<AIEvent,Error>
                        if let runner = plan.runner { stream = runner(plan.request) }
                        else if let adapter = plan.adapter { stream = adapter.stream(plan.request,line) }
                        else { throw AIFault(.unsupported,"Runner missing.") }
                        for try await event in stream {
                            try Task.checkCancellation()
                            try await state.accept(event,now:now(),emit:emit)
                            if case .stop(let stop) = event { output = .chat(stop); break }
                        }
                        if output == nil { throw AIFault(.interrupted,"Stream ended early.") }
                    } else if let adapter = plan.adapter {
                        output = try await invoke(plan.plan?.operation ?? op,plan.request,adapter,line,plan.mask)
                        if case .vectors(_,let u) = output { state.usage = u }
                    }
                    try Task.checkCancellation()
                } catch { failure = Self.fault(error) }
                call.seconds = max(0,now().timeIntervalSince(start)); call.ttft = state.first.map { $0.timeIntervalSince(start) }
                call.fault = failure?.kind; call.usage = state.usage
                if !state.usage.isEmpty { call.estimated = AICost.after(state.usage,m.price) }
                else if failure == nil || state.visible {
                    if case .chat = op, state.textOnly {
                        let input = await context.estimate(plan.request,for:m.id)
                        call.estimated = AICost.after(AIUsage(input:input,output:AIContext.tokens(state.answer)),m.price)
                    } else { call.estimated = plan.quote.cost }
                }
                if !state.usage.isEmpty { call.saving = AICost.saving(state.usage,m.price) }
                var rotate = false
                if let failure { rotate = await registry.keys.failed(key,for:p,fault:failure) }
                await health.end(m.id,latency:call.ttft ?? call.seconds,fault:rotate ? nil : failure)
                try await usage.record(call,reservation:hold)
                ask.didBook?(call)
                if case .chat = op, state.usage.input > 0 {
                    try? await context.calibrate(plan.request,for:m.id,reported:state.usage.input)
                }
                if let failure {
                    last = failure
                    if state.visible || !prior.isEmpty {
                        guard ask.resume, failure.kind == .interrupted, state.textOnly, !state.answer.isEmpty,
                              prior.isEmpty, ask.labelled.request.tools.isEmpty, ask.labelled.request.schema == nil else { throw failure }
                        approved = nil; previous = plan.mask.mapping; prior = state.answer; consumed = state.delivered
                        ask.resume = false; ask.previous = p.id
                        ask.labelled.request.messages += [AIMessage(.assistant,prior),AIMessage(.user,"Continue exactly where the answer stopped. Do not repeat it.")]
                        continue
                    }
                    if rotate { approved = plan; tried.insert(key.id); continue }
                    if failure.passes || [.credentials,.unsupported,.tooLong].contains(failure.kind) { break }
                    throw failure
                }
                guard let output else { throw Self.invalid }
                if case .model = place { try? await registry.mark(m.id) }
                if case .chat(let stop) = output {
                    if !state.usageSent && (!state.usage.isEmpty || state.usage.billed != nil) { try await emit(.usage(state.usage)) }
                    try await emit(.stop(stop))
                }
                return output
            }
        }
        throw last
    }
}
