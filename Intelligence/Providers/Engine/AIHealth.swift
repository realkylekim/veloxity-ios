import Foundation

actor AIHealth {
    enum Circuit:Sendable { case closed, open, halfOpen }
    struct Status:Sendable {
        var latency:Double?, failureRate = 0.0, active = 0, circuit = Circuit.closed
        var busyUntil:Date?, retry:Date?, failures = 0, openings = 0
        var available:Bool { circuit != .open && (circuit != .halfOpen || active == 0) && busyUntil == nil }
    }
    private let clock:AIClock, threshold:Int, pause:Double
    private var states:[AIModelID:Status] = [:]
    init(threshold:Int = 3,pause:Double = 10,now:@escaping AIClock = { Date() }) {
        self.threshold = threshold; self.pause = pause; clock = now
    }
    func status(_ id:AIModelID) -> Status {
        var s = states[id] ?? Status()
        if let retry = s.retry, retry <= clock() { s.circuit = .halfOpen }
        if let until = s.busyUntil, until <= clock() { s.busyUntil = nil }
        return s
    }
    func begin(_ id:AIModelID,parallel:Int = .max) throws {
        var s = status(id)
        guard s.available && s.active < parallel else { throw AIFault(.busy,"Model busy.") }
        s.active += 1; states[id] = s
    }
    func end(_ id:AIModelID,latency:Double,fault:AIFault? = nil) {
        var s = status(id)
        s.active = max(0,s.active-1)
        defer { states[id] = s }
        if fault?.kind == .cancelled { return }
        s.latency = (s.latency ?? latency)*0.75 + latency*0.25
        s.failureRate = s.failureRate*0.8 + (fault == nil ? 0 : 0.2)
        if let fault {
            guard fault.passes else { return }
            if fault.kind == .busy || fault.wait != nil { s.busyUntil = clock().addingTimeInterval(fault.wait ?? 1) }
            s.failures += 1
            if s.failures >= threshold || s.circuit == .halfOpen {
                s.retry = clock().addingTimeInterval(min(3600,pause * pow(2,Double(min(s.openings,12)))))
                s.openings += 1; s.circuit = .open
            }
        } else {
            s.retry = nil; s.openings = 0; s.failures = 0; s.circuit = .closed
        }
    }
}
enum AIBalance {
    static func leastLoaded(_ entries:[AIRoute.Entry]) -> [AIRoute.Entry] {
        entries.sorted { $0.load < $1.load }
    }
}
