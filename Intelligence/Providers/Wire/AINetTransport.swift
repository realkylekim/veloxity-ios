import Foundation
import Network
import Security

/// The app's own rules for every line: which hosts are refused, and which certificates count.
enum AINetGuard {
    nonisolated(unsafe) static var allows:@Sendable (URL) -> Bool = { _ in true }
    /// True when a chain that the system accepts may be used.
    nonisolated(unsafe) static var trusts:@Sendable (SecTrust,String) async -> Bool = { _,_ in true }
}

final class AINetTransport:AITransport {
    typealias Proxies = @Sendable (AIProvider) async throws -> [ProxyConfiguration]
    private let pool = Pool(), proxies:Proxies
    init(proxies:@escaping Proxies = { _ in [] }) { self.proxies = proxies }

    private actor Pool {
        struct Key:Hashable { let id:UUID, network:AINetwork, base:String }
        var entries = [Key:AINetSession]()
        func get(_ p:AIProvider, extra:[ProxyConfiguration]) throws -> AINetSession {
            let key = Key(id:p.id,network:p.network,base:p.base)
            let old = entries[key]
            if let old, old.extra.elementsEqual(extra,by:{ $0._nw === $1._nw }) { return old }
            let box = try AINetSession(p,extra,old?.gate ?? AINetGate(p.network))
            entries[key] = box
            return box
        }
    }
    private func prepare(_ r:URLRequest,_ p:AIProvider) async throws -> (URLRequest,AINetSession) {
        let destination = try AINetPolicy.destination(r,p)
        guard let url = r.url, AINetGuard.allows(url) else { throw AIWireFault.denied }
        guard r.value(forHTTPHeaderField:"Host") == nil,
              r.value(forHTTPHeaderField:"Proxy-Authorization") == nil else { throw AIWireFault.denied }
        guard p.network.timeout.isFinite, p.network.timeout > 0, p.network.timeout < Double(Int.max) else {
            throw AIFault(.setup,"Invalid idle timeout.",field:"timeout")
        }
        var request = r
        request.timeoutInterval = max(0.01,p.network.timeout)
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let extra:[ProxyConfiguration]
        do { extra = try await proxies(p) }
        catch { throw Task.isCancelled ? AIWireFault.cancelled : AIWireFault.denied }
        let box = try await pool.get(destination,extra:extra)
        do { try await box.gate.acquire() } catch { throw AIWireFault.clean(error) }
        return (request,box)
    }
    func open(_ request:URLRequest,_ provider:AIProvider) async throws -> (AsyncThrowingStream<Data,Error>,HTTPURLResponse) {
        guard ["http","https"].contains(request.url?.scheme?.lowercased()) else { throw AIWireFault.denied }
        let (r,box) = try await prepare(request,provider)
        let task = box.session.dataTask(with:r)
        let body = AINetBody(task,box)
        let response = try await body.start()
        guard (200..<300).contains(response.statusCode) else {
            var data = Data()
            defer { body.cancel() }
            do {
                while let part = try await body.next(), data.count + part.count <= AIWireLimit.event { data.append(part) }
            } catch { if Task.isCancelled { throw AIWireFault.cancelled } }
            var json = try? AIJSON(data:data)
            if json == nil, [400,422].contains(response.statusCode) {
                json = .text(String(decoding:data.prefix(16384),as:UTF8.self))
            }
            throw AIWireFault.service(json,response:response)
        }
        return (AsyncThrowingStream(unfolding:{ try await body.next() }),response)
    }
    func send(_ request:URLRequest,_ provider:AIProvider) async throws -> (Data,HTTPURLResponse) {
        let (stream,response) = try await open(request,provider)
        var data = Data()
        for try await part in stream { data.append(part) }
        if Task.isCancelled { throw AIWireFault.cancelled }
        return (data,response)
    }
    func socket(_ request:URLRequest,_ provider:AIProvider) async throws -> any AISocket {
        guard ["ws","wss"].contains(request.url?.scheme?.lowercased()) else { throw AIWireFault.denied }
        let (r,box) = try await prepare(request,provider)
        let task = box.session.webSocketTask(with:r)
        task.maximumMessageSize = AIWireLimit.event
        let body = AINetBody(task,box)
        _ = try await body.start()
        return AINetSocket(task,body,timeout:r.timeoutInterval)
    }
}

private final class AINetSession:Sendable {
    let session:URLSession, gate:AINetGate, delegate:AINetDelegate, extra:[ProxyConfiguration]
    init(_ p:AIProvider,_ extra:[ProxyConfiguration],_ gate:AINetGate) throws {
        self.gate = gate
        self.extra = extra
        delegate = try AINetDelegate(p)
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCredentialStorage = nil
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = max(p.network.timeout,0.01)
        c.httpMaximumConnectionsPerHost = max(p.network.parallel,1)
        var proxies = extra
        if let raw = p.network.proxy, !raw.isEmpty { proxies.append(try AINetPolicy.proxy(raw)) }
        c.proxyConfigurations = proxies
        session = URLSession(configuration:c,delegate:delegate,delegateQueue:nil)
    }
    deinit { session.finishTasksAndInvalidate() }
}

private final class AINetDelegate:NSObject,URLSessionDataDelegate,URLSessionWebSocketDelegate,@unchecked Sendable {
    private struct Entry { weak var body:AINetBody? }
    private let lock = NSLock(), provider:AIProvider, pin:Data?
    private var entries = [Int:Entry]()
    init(_ p:AIProvider) throws { provider = p; pin = try p.network.pin.map(AINetPolicy.pin) }
    func attach(_ body:AINetBody?,_ task:URLSessionTask) {
        lock.withLock { entries[task.taskIdentifier] = body.map { Entry(body:$0) } }
    }
    private func lookup(_ task:URLSessionTask) -> AINetBody? { lock.withLock { entries[task.taskIdentifier]?.body } }
    func urlSession(_ session:URLSession,didReceive challenge:URLAuthenticationChallenge,
                    completionHandler:@escaping @Sendable (URLSession.AuthChallengeDisposition,URLCredential?)->Void) {
        let space = challenge.protectionSpace, pin = pin
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, !space.isProxy(), let trust = space.serverTrust else {
            completionHandler(.performDefaultHandling,nil); return
        }
        let handed = AINetTrust(trust), host = space.host
        Task {
            let near = AIReach("https://" + host) != .internet && pin != nil
            guard near ? true : await AINetGuard.trusts(handed.value,host) else { completionHandler(.cancelAuthenticationChallenge,nil); return }
            guard let pin else { completionHandler(.performDefaultHandling,nil); return }
            // A server at home may have made its own certificate. Its key was checked by the person instead.
            guard near || SecTrustEvaluateWithError(handed.value,nil),
                  let chain = SecTrustCopyCertificateChain(handed.value) as? [SecCertificate],
                  let leaf = chain.first, AINetPolicy.digest(SecCertificateCopyData(leaf) as Data) == pin else {
                completionHandler(.cancelAuthenticationChallenge,nil); return
            }
            completionHandler(.useCredential,URLCredential(trust:handed.value))
        }
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping @Sendable (URLRequest?) -> Void) {
        let secure = ["https","wss"]
        guard AINetPolicy.allows(request.url,provider),
              !secure.contains(response.url?.scheme ?? "") || secure.contains(request.url?.scheme ?? "") else {
            lookup(task)?.fail(AIWireFault.denied)
            completionHandler(nil); return
        }
        completionHandler(request)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,
                    completionHandler:@escaping @Sendable (URLSession.ResponseDisposition)->Void) {
        guard let http = response as? HTTPURLResponse, let body = lookup(dataTask) else { completionHandler(.cancel); return }
        body.ready(http)
        completionHandler(.allow)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) { lookup(dataTask)?.put(data) }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        lookup(task)?.finish(error.map(AIWireFault.clean))
    }
    func urlSession(_ session:URLSession,webSocketTask task:URLSessionWebSocketTask,didOpenWithProtocol protocol:String?) {
        if let http = task.response as? HTTPURLResponse { lookup(task)?.ready(http) }
        else { lookup(task)?.fail(AIWireLimit.interrupted) }
    }
    func urlSession(_ session:URLSession,webSocketTask:URLSessionWebSocketTask,didCloseWith closeCode:URLSessionWebSocketTask.CloseCode,reason:Data?) {
        lookup(webSocketTask)?.finish(closeCode == .normalClosure ? nil : AIWireLimit.interrupted)
    }
}

// The session holds only a weak reference. Dropping the pull stream also drops the task lease.
private final class AINetBody:@unchecked Sendable {
    private let lock = NSLock(), task:URLSessionTask, box:AINetSession
    private var head:CheckedContinuation<HTTPURLResponse,Error>?, reader:CheckedContinuation<Data?,Error>?
    private var pending = Data(), total = 0, suspended = false, done = false, failure:AIFault?
    var fault:AIFault? { lock.withLock { failure } }
    init(_ task:URLSessionTask,_ box:AINetSession) {
        self.task = task
        self.box = box
        box.delegate.attach(self,task)
    }
    deinit { cancel() }
    func start() async throws -> HTTPURLResponse {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                lock.withLock {
                    if done { c.resume(throwing:failure ?? AIWireFault.cancelled) }
                    else { head = c; task.resume() }
                }
            }
        } onCancel: { self.cancel() }
    }
    func ready(_ response:HTTPURLResponse) {
        lock.withLock { head?.resume(returning:response); head = nil }
    }
    func put(_ data:Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        guard !done else { lock.unlock(); return }
        total += data.count
        if total > AIWireLimit.answer || pending.count + data.count > AIWireLimit.event {
            lock.unlock()
            fail(AIFault(.tooLong,"Response exceeded the size limit."))
            return
        }
        if !suspended { task.suspend(); suspended = true }
        if let reader { self.reader = nil; reader.resume(returning:data) }
        else { pending.append(data) }
        lock.unlock()
    }
    func next() async throws -> Data? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                lock.withLock {
                    if Task.isCancelled { c.resume(throwing:AIWireFault.cancelled) }
                    else if !pending.isEmpty { c.resume(returning:pending); pending = Data() }
                    else if let failure { c.resume(throwing:failure) }
                    else if done { c.resume(returning:nil) }
                    else if reader != nil { c.resume(throwing:AIWireLimit.invalid) }
                    else {
                        reader = c
                        if suspended { suspended = false; task.resume() }
                    }
                }
            }
        } onCancel: { self.cancel() }
    }
    func finish(_ error:AIFault?) {
        lock.lock()
        guard !done else { lock.unlock(); return }
        done = true
        failure = error
        let h = head, r = reader
        head = nil; reader = nil
        lock.unlock()
        box.delegate.attach(nil,task)
        Task { [gate = box.gate] in await gate.release() }
        if let h {
            if let http = task.response as? HTTPURLResponse, http.statusCode >= 400 {
                h.resume(throwing:AIWireFault.service(nil,response:http))
            } else { h.resume(throwing:error ?? AIWireLimit.interrupted) }
        }
        if let error { r?.resume(throwing:error) } else { r?.resume(returning:nil) }
    }
    func fail(_ fault:AIFault) { finish(fault); task.cancel() }
    func cancel() { fail(AIWireFault.cancelled) }
}

private final class AINetSocket:AISocket {
    private let task:URLSessionWebSocketTask, body:AINetBody, timeout:Double
    init(_ task:URLSessionWebSocketTask,_ body:AINetBody,timeout:Double) { self.task = task; self.body = body; self.timeout = timeout }
    func send(_ data:Data,text:Bool) async throws {
        try AIWireLimit.check(data.count)
        do {
            try await withTaskCancellationHandler {
                try await task.send(text ? .string(String(decoding:data,as:UTF8.self)) : .data(data))
            } onCancel: { self.body.cancel() }
        } catch { body.cancel(); throw AIWireFault.clean(error) }
    }
    func receive() async throws -> Data? {
        let watchdog = Task { [body,timeout] in
            do { try await Task.sleep(for:.seconds(timeout)) } catch { return }
            body.fail(AIFault(.timeout,"Socket timed out."))
        }
        defer { watchdog.cancel() }
        do {
            let message = try await withTaskCancellationHandler { try await task.receive() } onCancel: { self.body.cancel() }
            switch message {
            case .data(let data): return data
            case .string(let text): return Data(text.utf8)
            @unknown default: throw AIWireLimit.invalid
            }
        } catch {
            body.cancel()
            if task.closeCode == .normalClosure { return nil }
            if let fault = body.fault, fault.kind == .timeout { throw fault }
            throw AIWireFault.clean(error)
        }
    }
    func close() async { task.cancel(with:.normalClosure,reason:nil); body.cancel() }
}

private struct AINetTrust:@unchecked Sendable { let value:SecTrust; init(_ value:SecTrust) { self.value = value } }
