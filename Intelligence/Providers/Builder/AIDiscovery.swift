import Foundation
import Network

struct AINearby:Sendable,Hashable {
    var name:String, host:String, port:Int, kind:String
    var needsKey:Bool?, models:Int?, load:Double?
    var lost = false
}

struct AIDiscovery:Sendable {
    let transport:any AITransport
    static let types = ["_ollama._tcp","_lmstudio._tcp","_openai._tcp","_veloxity-ai._tcp","_http._tcp"]
    static let ports = Set(AICatalogue.all.filter(\.local).compactMap(\.port)).sorted()

    func authorised(_ addresses:[String]) throws -> AsyncStream<AINearby> {
        var targets:[String] = []
        for address in addresses {
            guard !address.contains("/"),!address.contains("*"),!address.contains("%"),
                  let c = try? AIBuilderHTTP.address("http://"+address),c.path.isEmpty,
                  AIReach("http://"+address) != .internet,let h = c.host else { throw AIBuilderHTTP.denied }
            for port in c.port.map({[$0]}) ?? Self.ports {
                targets.append("http://\(h):\(port)")
            }
        }
        let urls = Array(Set(targets)).sorted()
        return AsyncStream(bufferingPolicy:.bufferingNewest(128)) { output in
            let task = Task {
                var settings = AINetwork(); settings.timeout = 1.5; settings.retries = 0; settings.plain = true
                let detector = AIProbe(transport:transport,network:settings)
                for url in urls {
                    if Task.isCancelled { break }
                    guard let plan = try? detector.plan(url),let port = URL(string:url)?.port,
                          let report = try? await detector.run(plan,confirmedHost:plan.host) else { continue }
                    if let p = report.provider {
                        let listed = report.findings.contains { $0.result == .success && $0.step.hasSuffix("models") || $0.step == "/api/tags" && $0.result == .success }
                        output.yield(.init(name:p.name,host:plan.host,port:port,kind:p.service == "other" ? p.dialect.rawValue : p.service,
                                           needsKey:report.needsKey,models:listed ? report.models.count : nil,load:report.load))
                    } else if report.needsKey == true {
                        output.yield(.init(name:plan.host,host:plan.host,port:port,kind:"unknown",needsKey:true))
                    }
                }
                output.finish()
            }
            output.onTermination = { _ in task.cancel() }
        }
    }

    func browse() -> AsyncStream<AINearby> {
        AsyncStream(bufferingPolicy:.bufferingNewest(128)) { output in
            let tasks = Self.types.map { type in
                Task {
                    let browser = NWBrowser(for:.bonjourWithTXTRecord(type:type,domain:"local."),using:.tcp)
                    let (changes,continuation) = AsyncStream<Set<NWBrowser.Result>>.makeStream(bufferingPolicy:.bufferingNewest(1))
                    browser.browseResultsChangedHandler = { set,_ in continuation.yield(set) }
                    browser.stateUpdateHandler = { state in
                        switch state { case .failed,.cancelled: continuation.finish(); default: break }
                    }
                    browser.start(queue:DispatchQueue(label:"ai.builder.bonjour"))
                    defer { browser.cancel(); continuation.finish() }
                    var active:[NWEndpoint:AINearby] = [:]
                    for await set in changes {
                        let current = Set(set.map(\.endpoint))
                        for (ep,var old) in active where !current.contains(ep) {
                            old.lost = true; output.yield(old); active.removeValue(forKey:ep)
                        }
                        for result in set {
                            if Task.isCancelled { return }
                            let ep = result.endpoint
                            guard case .service(let name,_,_,_) = ep else { continue }
                            if type == "_http._tcp" && !["ollama","lm studio","lmstudio","openai","veloxity","llama.cpp","localai","vllm","koboldcpp","sglang","litellm"].contains(where:name.lowercased().contains) { continue }
                            var fields:[String:String] = [:]
                            if case .bonjour(let txt) = result.metadata { fields = txt.dictionary }
                            var item:AINearby
                            if let existing = active[ep] { item = existing }
                            else {
                                let resolved = await AIBuilderConnection.inspect(ep)
                                guard case .hostPort(let host,let port) = resolved.endpoint else { continue }
                                let h = String(describing:host).components(separatedBy:"%")[0]
                                let address = h.contains(":") ? "[\(h)]" : h
                                guard AIReach("http://"+address) != .internet else { continue }
                                item = .init(name:name,host:address,port:Int(port.rawValue),kind:String(type.dropFirst().dropLast(5)))
                            }
                            item.needsKey = fields["auth"].flatMap { ["1","true","required"].contains($0) ? true : ["0","false","none"].contains($0) ? false : nil }
                            item.models = fields["models"].flatMap(Int.init)
                            item.load = fields["load"].flatMap(Double.init)
                            if active[ep] != item { active[ep] = item; output.yield(item) }
                        }
                    }
                }
            }
            let completion = Task { for task in tasks { await task.value }; output.finish() }
            output.onTermination = { _ in tasks.forEach { $0.cancel() }; completion.cancel() }
        }
    }
}
