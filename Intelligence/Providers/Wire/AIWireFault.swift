import Foundation

enum AIWireFault {
    static let cancelled = AIFault(.cancelled,"Request cancelled.")
    static let denied = AIFault(.notAllowed,"Connection refused by network policy.")
    static func clean(_ error:Error) -> AIFault {
        if Task.isCancelled || error is CancellationError { return cancelled }
        if let fault = error as? AIFault { return fault }
        switch (error as? URLError)?.code {
        case .cancelled: return cancelled
        case .timedOut: return AIFault(.timeout,"Connection timed out.")
        case .notConnectedToInternet,.cannotFindHost,.cannotConnectToHost,.dnsLookupFailed:
            return AIFault(.offline,"Cannot reach the service.")
        case .secureConnectionFailed,.serverCertificateUntrusted,.serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot,.serverCertificateNotYetValid,.appTransportSecurityRequiresSecureConnection: return denied
        case .badURL,.unsupportedURL: return AIFault(.setup,"Invalid service address.",field:"base")
        default: return AIWireLimit.interrupted
        }
    }
    static func delay(_ response:HTTPURLResponse, now:Date = Date()) -> Double? {
        func seconds(_ v:String?,_ factor:Double) -> Double? {
            guard let v, let n = Double(v), n.isFinite, n >= 0 else { return nil }
            return n / factor
        }
        if let ms = seconds(response.value(forHTTPHeaderField:"retry-after-ms"),1000) { return ms }
        guard let raw = response.value(forHTTPHeaderField:"Retry-After") else { return nil }
        if let n = seconds(raw,1) { return n }
        let f = DateFormatter()
        f.locale = Locale(identifier:"en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT:0)
        for format in ["EEE',' dd MMM yyyy HH:mm:ss zzz","EEEE',' dd-MMM-yy HH:mm:ss zzz","EEE MMM d HH:mm:ss yyyy"] {
            f.dateFormat = format
            if let d = f.date(from:raw) { return max(0,d.timeIntervalSince(now)) }
        }
        return nil
    }
    static let optional:Set<String> = ["stream_options","temperature","top_p","stop","reasoning_effort","reasoning",
        "thinking","frequency_penalty","presence_penalty","seed","logprobs","top_logprobs","parallel_tool_calls",
        "verbosity","service_tier","user","metadata","prediction","prompt_cache_key","chat_template_kwargs","min_p","top_k"]
    static func service(_ json:AIJSON?, response:HTTPURLResponse? = nil) -> AIFault {
        let e = json?["error"]?.object == nil ? json : json?["error"]
        let status = response?.statusCode ?? e?["status"]?.int ?? e?["code"]?.int
        let codes = [e?["code"],e?["type"],e?["innererror"]?["code"],e?["error_code"],e?["error"],e].compactMap { $0?.text?.lowercased() }
        var kind:AIFault.Kind
        switch status ?? 0 {
        case 401: kind = .credentials
        case 402: kind = .overBudget
        case 403: kind = .forbidden
        case 404,410: kind = .missing
        case 408,504: kind = .timeout
        case 413: kind = .tooLong
        case 429,503: kind = .busy
        case 500...599: kind = .down
        case 300...399: kind = .notAllowed
        default: kind = .rejected
        }
        for code in codes {
            switch code {
            case "context_length_exceeded","context_window_exceeded","context_length_error","max_tokens_exceeded","prompt_too_long","string_above_max_length": kind = .tooLong
            case "content_filter","content_policy_violation","responsibleaipolicyviolation","safety_violation","content_filtered": kind = .filtered
            case "invalid_api_key","invalid_key","authentication_error","invalid_token","unauthorized","incorrect_api_key": kind = .credentials
            case "insufficient_quota","billing_hard_limit_reached","quota_exceeded","insufficient_credits","exceeded_quota": kind = .overBudget
            case "model_not_found","unknown_model","deploymentnotfound","invalid_model","model_not_available": kind = .missing
            case "rate_limit_exceeded","rate_limit_error","overloaded_error","too_many_requests": kind = .busy
            case "server_error","internal_server_error": kind = .down
            default: continue
            }
            break
        }
        var field:String?
        if kind == .rejected, status == 400 || status == 422 {
            let detail = json?["detail"]?[0]
            let param = e?["param"]?.text ?? e?["parameter"]?.text ?? e?["error_param"]?.text ?? detail?["loc"]?.list?.last?.text
            if let key = param?.split(separator:".").first.map(String.init), optional.contains(key) { field = key }
            else if param == nil, let message = e?["message"]?.text ?? e?["error"]?.text ?? e?.text ?? detail?["msg"]?.text {
                let words = message.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "_" }
                let matches = optional.intersection(words.map(String.init))
                if matches.count == 1 { field = matches.first }
            }
        }
        return AIFault(kind,"The service declined the request.",status:status,wait:response.flatMap { delay($0) },field:field)
    }
}

enum AIRetry {
    static func pause(_ fault:AIFault, attempt:Int, retries:Int) async throws {
        guard fault.passes, attempt < retries else { throw fault }
        var seconds = max(fault.wait ?? 0,Double.random(in:0...min(30,0.5 * pow(2,Double(min(attempt,10))))))
        while seconds > 0 {
            let step = min(3600,seconds)
            do { try await Task.sleep(for:.seconds(step)) } catch { throw AIWireFault.cancelled }
            seconds -= step
        }
    }
    static func run<T:Sendable>(_ network:AINetwork,_ action:@Sendable () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            if Task.isCancelled { throw AIWireFault.cancelled }
            do { return try await action() }
            catch {
                try await pause(AIWireFault.clean(error),attempt:attempt,retries:network.retries)
                attempt += 1
            }
        }
    }
    typealias Events = AsyncThrowingStream<AIEvent,Error>
    static func stream(_ network:AINetwork,_ make:@escaping @Sendable () async throws -> Events) -> Events {
        let cursor = Cursor(network:network,make:make)
        return Events(unfolding:{ try await cursor.next() })
    }
    private actor Cursor {
        let network:AINetwork, make:@Sendable () async throws -> Events
        var iterator:Events.Iterator?, emitted = false, busy = false, ended = false
        init(network:AINetwork,make:@escaping @Sendable () async throws -> Events) { self.network = network; self.make = make }
        func next() async throws -> AIEvent? {
            guard !busy else { throw AIWireLimit.invalid }
            guard !ended else { return nil }
            busy = true
            defer { busy = false }
            var attempt = 0
            while true {
                do {
                    try Task.checkCancellation()
                    if iterator == nil { iterator = try await make().makeAsyncIterator() }
                    guard var it = iterator else { throw AIWireLimit.interrupted }
                    iterator = nil
                    guard let event = try await it.next(isolation:self) else { throw AIWireLimit.interrupted }
                    try Task.checkCancellation()
                    emitted = true
                    if case .stop = event { ended = true } else { iterator = it }
                    return event
                } catch {
                    iterator = nil
                    let fault = AIWireFault.clean(error)
                    try await pause(fault,attempt:attempt,retries:emitted ? 0 : network.retries)
                    attempt += 1
                }
            }
        }
    }
}
