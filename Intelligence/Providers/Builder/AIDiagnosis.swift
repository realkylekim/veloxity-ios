import Foundation
import Network

enum AIBuilderConnection {
    struct Info:Sendable {
        var endpoint:NWEndpoint?
        var report:NWConnection.EstablishmentReport?
        var cause:String
    }
    static func inspect(_ endpoint:NWEndpoint,tls:Bool = false,timeout:Double = 2) async -> Info {
        let connection = NWConnection(to:endpoint,using:tls ? .tls : .tcp)
        let queue = DispatchQueue(label:"ai.builder.connection")
        let (stream,continuation) = AsyncStream<Info>.makeStream(bufferingPolicy:.bufferingOldest(1))
        @Sendable func complete(_ info:Info) {
            continuation.yield(info); continuation.finish()
        }
        let timer = DispatchSource.makeTimerSource(queue:queue)
        timer.schedule(deadline:.now()+timeout)
        timer.setEventHandler { complete(.init(cause:"timeout")) }
        connection.stateUpdateHandler = { [weak connection] state in
            switch state {
            case .ready:
                let remote = connection?.currentPath?.remoteEndpoint
                connection?.requestEstablishmentReport(queue:queue) { report in
                    complete(.init(endpoint:remote,report:report,cause:"ready"))
                }
            case .waiting(let e),.failed(let e):
                switch e {
                case .dns: complete(.init(cause:"dns"))
                case .tls: complete(.init(cause:"tls"))
                default: complete(.init(cause:"tcp"))
                }
            case .cancelled: complete(.init(cause:"cancelled"))
            default: break
            }
        }
        timer.resume(); connection.start(queue:queue)
        defer { timer.cancel(); connection.cancel(); continuation.finish() }
        for await v in stream { return v }
        return .init(cause:"cancelled")
    }
}

struct AIDiagnosis:Sendable {
    let line:AILine
    func preview(_ r:AIRequest) throws -> URLRequest { try AIAdapters.of(line.provider.dialect).preview(r,line) }
    func run(model:String? = nil) async throws -> [AIFinding] {
        let p = line.provider
        var results:[AIFinding] = []
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        var start = now()
        func add(_ step:String,_ result:AIFinding.Result,_ code:String,_ seconds:Double? = nil) {
            results.append(.init(step,result,seconds ?? now()-start,code))
        }
        let c:URLComponents
        do {
            try AIBuilderHTTP.validate(p)
            c = try AIBuilderHTTP.address(p.base)
            add("address",.success,p.reach.rawValue)
        } catch {
            add("address",.failure,AIBuilderHTTP.safe(error).kind.rawValue)
            for step in ["dns","tcp","tls","time","auth","list","firstToken","answer"] { add(step,.skipped,"address",0) }
            return results
        }
        let tls = ["https","wss"].contains(c.scheme?.lowercased())
        if p.network.proxy == nil,p.network.pin == nil,let host = c.host,let port = NWEndpoint.Port(rawValue:UInt16(c.port ?? (tls ? 443 : 80))) {
            start = now()
            let ep = NWEndpoint.hostPort(host:.init(host.trimmingCharacters(in:CharacterSet(charactersIn:"[]"))),port:port)
            let info = await AIBuilderConnection.inspect(ep,tls:tls,timeout:min(10,p.network.timeout))
            try Task.checkCancellation()
            let report = info.report
            let dns = report?.resolutions.reduce(0) { $0+$1.duration }
            let tcpTime = report?.handshakes.first { $0.definition == NWProtocolTCP.definition }?.handshakeDuration
            let tlsTime = report?.handshakes.first { $0.definition == NWProtocolTLS.definition }?.handshakeDuration
            for (step,duration) in [("dns",dns),("tcp",tcpTime),("tls",tlsTime)] {
                if step == "tls" && !tls { add(step,.skipped,"plain",0) }
                else if let duration { add(step,.success,"ready",duration) }
                else if info.cause == "ready" { add(step,.success,"noTiming",0) }
                else { add(step,info.cause == step ? .failure : .inconclusive,info.cause) }
            }
        } else { for step in ["dns","tcp","tls"] { add(step,.skipped,"transportPolicy",0) } }
        if let path = AICatalogue.entry(p.service)?.check {
            start = now()
            do {
                let r = try await AICustomAuth.signed(AIBuilderHTTP.request(p,path),line)
                let (_,response) = try await line.transport.send(r,p)
                try AIBuilderHTTP.check(r,response)
                if let header = response.value(forHTTPHeaderField:"Date") {
                    let formatter = DateFormatter()
                    formatter.locale = Locale(identifier:"en_US_POSIX")
                    formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
                    if let date = formatter.date(from:header) {
                        let skew = abs(date.timeIntervalSinceNow)
                        add("time",skew > 300 ? .failure : .success,skew > 300 ? "clockSkew" : "inSync")
                    } else { add("time",.inconclusive,"dateFormat") }
                } else { add("time",.inconclusive,"noDate") }
                add("auth",p.auth == .none ? .skipped : .success,p.auth == .none ? "none" : "accepted")
            } catch {
                try Task.checkCancellation()
                add("time",.inconclusive,"noDate"); add("auth",.failure,AIBuilderHTTP.safe(error).kind.rawValue)
            }
        } else {
            add("time",.skipped,"noCheck",0); add("auth",.inconclusive,"noCheck",0)
        }
        start = now()
        do {
            let models = try await AIAdapters.of(p.dialect).models(line)
            add("list",.success,models.isEmpty ? "empty" : "listed")
        } catch { try Task.checkCancellation(); add("list",.failure,AIBuilderHTTP.safe(error).kind.rawValue) }
        guard let model else {
            add("firstToken",.skipped,"optIn",0); add("answer",.skipped,"optIn",0)
            return results
        }
        var request = AIRequest(model:model,messages:[.init(.user,"Reply OK.")])
        request.limit = 12
        start = now()
        var first = false, stopped = false
        do {
            for try await event in try AIAdapters.of(p.dialect).stream(request,line) {
                try Task.checkCancellation()
                if case .text(let t) = event,!t.isEmpty,!first { first = true; add("firstToken",.success,"text") }
                if case .stop = event { stopped = true }
            }
            if !first { add("firstToken",.inconclusive,"empty") }
            add("answer",stopped ? .success : .failure,stopped ? "complete" : "interrupted")
        } catch {
            try Task.checkCancellation()
            let code = AIBuilderHTTP.safe(error).kind.rawValue
            if !first { add("firstToken",.failure,code) }
            add("answer",.failure,code)
        }
        return results
    }
}
