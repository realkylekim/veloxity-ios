import Foundation
import SQLite3

enum AICost {
    static func before(_ r:AIRequest,_ model:AIModel,input:Int? = nil) -> Double? {
        after(AIUsage(input:input ?? AIContext.estimate(r),output:AIContext.output(r,model)),model.price)
    }
    static func after(_ u:AIUsage,_ price:AIPrice?) -> Double? {
        guard let p = price, [.person,.service].contains(p.source),
              u.cached == 0 || p.cached != nil, u.cacheWritten == 0 || p.cacheWritten != nil,
              u.cached >= 0, u.cacheWritten >= 0, u.input >= u.cached, u.input-u.cached >= u.cacheWritten,
              u.output >= 0 else { return nil }
        let base = Double(u.input-u.cached-u.cacheWritten)*p.input + Double(u.output)*p.output
        let cache = Double(u.cached)*(p.cached ?? 0) + Double(u.cacheWritten)*(p.cacheWritten ?? 0)
        let total = (base + cache)/1e6
        return total.isFinite && total >= 0 ? total : nil
    }
    static func saving(_ u:AIUsage,_ price:AIPrice?) -> Double? {
        guard let p = price, let cost = after(u,p) else { return nil }
        return (Double(u.input)*p.input + Double(u.output)*p.output)/1e6 - cost
    }
}

struct AICall:Sendable {
    var date:Date, model:AIModelID, dot:UUID?, conversation:UUID?, task:AITask
    var usage = AIUsage(), estimated:Double?, saving:Double?, ttft:Double?, seconds:Double = 0
    var fault:AIFault.Kind?, key:UUID?
    var rate:Double? {
        let elapsed = seconds - (ttft ?? 0)
        return elapsed > 0 ? Double(usage.output)/elapsed : nil
    }
}

struct AIBudget:Sendable,Codable,Identifiable {
    enum Period:String,Codable,Sendable {
        case day, week, month
        func interval(_ date:Date) -> DateInterval {
            var calendar = Calendar(identifier:.iso8601); calendar.timeZone = .gmt
            return calendar.dateInterval(of:self == .day ? .day : self == .week ? .weekOfYear : .month,for:date)!
        }
    }
    var id = UUID()
    var period:Period, provider:UUID?, dot:UUID?, limit:Double
    var warnAt = 0.8, hard = true
    func matches(_ model:AIModelID,_ who:UUID?) -> Bool {
        (provider == nil || provider == model.provider) && (dot == nil || dot == who)
    }
}

private final class AISQL {
    let db:OpaquePointer
    static var failure:AIFault { AIFault(.setup,"Usage database unavailable.") }
    init(_ url:URL) throws {
        var ptr:OpaquePointer?
        guard sqlite3_open_v2(url.path,&ptr,SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,nil) == SQLITE_OK, let ptr else {
            sqlite3_close(ptr); throw Self.failure
        }
        db = ptr
        sqlite3_busy_timeout(db,3000)
        try execute("""
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=NORMAL;
        CREATE TABLE IF NOT EXISTS calls(
          time REAL, provider TEXT, model TEXT, dot TEXT, conversation TEXT, task TEXT,
          input INTEGER, output INTEGER, cached INTEGER, written INTEGER, thinking INTEGER,
          reported REAL, estimated REAL, saving REAL, ttft REAL, rate REAL, seconds REAL, fault TEXT, account TEXT);
        CREATE INDEX IF NOT EXISTS byTime ON calls(time);
        CREATE INDEX IF NOT EXISTS byProvider ON calls(provider,time);
        CREATE INDEX IF NOT EXISTS byDot ON calls(dot,time);
        CREATE TABLE IF NOT EXISTS origins(conversation TEXT PRIMARY KEY,reach TEXT NOT NULL);
        """)
    }
    deinit { sqlite3_close(db) }
    func execute(_ sql:String) throws {
        guard sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK else { throw Self.failure }
    }
    func statement<T>(_ sql:String,_ body:(OpaquePointer)throws->T) throws -> T {
        var stmt:OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil) == SQLITE_OK, let stmt else { throw Self.failure }
        defer { sqlite3_finalize(stmt) }
        return try body(stmt)
    }
    static func bind(_ s:OpaquePointer,_ i:Int32,_ value:String?) {
        if let value { sqlite3_bind_text(s,i,value,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self)) }
        else { sqlite3_bind_null(s,i) }
    }
    static func bind(_ s:OpaquePointer,_ i:Int32,_ value:Double?) {
        if let value { sqlite3_bind_double(s,i,value) } else { sqlite3_bind_null(s,i) }
    }
    static func number(_ s:OpaquePointer,_ i:Int32) -> Double? {
        sqlite3_column_type(s,i) == SQLITE_NULL ? nil : sqlite3_column_double(s,i)
    }
}

actor AIUsageBook {
    enum Group:String,CaseIterable,Sendable {
        case day, week, month, provider, model, dot, conversation, task, fault, account
        var sql:String {
            switch self {
            case .day: "date(time,'unixepoch')"
            case .week: "strftime('%G-W%V',time,'unixepoch')"
            case .month: "strftime('%Y-%m',time,'unixepoch')"
            default: rawValue
            }
        }
    }
    struct Stats:Sendable {
        var keys:[Group:String], count:Int, errors:Int, usage:AIUsage
        var reported:Double?, estimated:Double?, saving:Double?, ttft:Double?, rate:Double?, seconds:Double?, spent:Double?
        var cacheHit:Double { Double(usage.cached)/Double(max(1,usage.input)) }
        var errorRate:Double { Double(errors)/Double(max(1,count)) }
    }
    struct Quote:Sendable { var model:AIModelID, dot:UUID?, cost:Double? }
    struct Warning:Sendable { var budget:AIBudget, spent:Double }
    private let sql:AISQL, file:AIFile, now:AIClock
    private(set) var budgets:[AIBudget]
    private var holds:[UUID:Quote] = [:], warned:[UUID:Date] = [:]
    private var listeners:[UUID:AsyncStream<Warning>.Continuation] = [:]
    init(folder:URL = AIFile.root,now:@escaping AIClock = { Date() }) throws {
        let file = try AIFile(folder,"budgets.json"), url = try AIFile(folder,"usage.sqlite").url
        self.file = file; self.now = now; budgets = try file.load([AIBudget]())
        #if os(iOS)
        if !FileManager.default.fileExists(atPath:url.path) { try Data().write(to:url,options:.completeFileProtection) }
        #endif
        sql = try AISQL(url)
        #if os(macOS)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
        #endif
    }
    func origin(_ id:UUID?,starting reach:AIReach? = nil) throws -> AIReach? {
        guard let id else { return nil }
        if let reach {
            try sql.statement("INSERT OR IGNORE INTO origins VALUES (?,?)") { s in
                AISQL.bind(s,1,id.uuidString); AISQL.bind(s,2,reach.rawValue)
                guard sqlite3_step(s) == SQLITE_DONE else { throw AISQL.failure }
            }
        }
        return try sql.statement("SELECT reach FROM origins WHERE conversation=?") { s in
            AISQL.bind(s,1,id.uuidString)
            switch sqlite3_step(s) {
            case SQLITE_DONE: return nil
            case SQLITE_ROW: return AIReach(rawValue:String(cString:sqlite3_column_text(s,0))) ?? .device
            default: throw AISQL.failure
            }
        }
    }
    /// Only when the person said so.
    func move(_ id:UUID,to reach:AIReach) throws {
        try sql.statement("INSERT OR REPLACE INTO origins VALUES (?,?)") { s in
            AISQL.bind(s,1,id.uuidString); AISQL.bind(s,2,reach.rawValue)
            guard sqlite3_step(s) == SQLITE_DONE else { throw AISQL.failure }
        }
    }
    func configure(_ limits:[AIBudget]) throws {
        guard limits.allSatisfy({ $0.limit >= 0 && (0...1).contains($0.warnAt) }) else { throw AISQL.failure }
        try file.save(limits); budgets = limits; warned = [:]
    }
    func warnings() -> AsyncStream<Warning> {
        let id = UUID(), pair = AsyncStream<Warning>.makeStream(bufferingPolicy:.bufferingNewest(64))
        listeners[id] = pair.continuation
        pair.continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        return pair.stream
    }
    private func unsubscribe(_ id:UUID) { listeners[id] = nil }
    func check(_ quotes:[Quote]) throws {
        for b in budgets where b.hard {
            let matches = (quotes + Array(holds.values)).filter { b.matches($0.model,$0.dot) }
            if !quotes.contains(where:{ b.matches($0.model,$0.dot) }) { continue }
            let extra = matches.reduce(0.0) { $0 + ($1.cost ?? .infinity) }
            let spent = try spend(b)
            if spent >= b.limit || spent + extra > b.limit { throw AIFault(.overBudget,"Budget exceeded or price unknown.") }
        }
    }
    func reserve(_ quote:Quote) throws -> UUID {
        try check([quote]); let id = UUID(); holds[id] = quote; return id
    }
    func release(_ id:UUID) { holds[id] = nil }
    private func spend(_ b:AIBudget) throws -> Double {
        let range = b.period.interval(now())
        var query = "SELECT SUM(COALESCE(reported,estimated)) FROM calls WHERE time>=? AND time<?"
        if b.provider != nil { query += " AND provider=?" }
        if b.dot != nil { query += " AND dot=?" }
        return try sql.statement(query) { s in
            AISQL.bind(s,1,range.start.timeIntervalSince1970); AISQL.bind(s,2,range.end.timeIntervalSince1970)
            if let provider = b.provider { AISQL.bind(s,3,provider.uuidString) }
            if let dot = b.dot { AISQL.bind(s,b.provider == nil ? 3 : 4,dot.uuidString) }
            guard sqlite3_step(s) == SQLITE_ROW else { throw AISQL.failure }
            return sqlite3_column_double(s,0)
        }
    }
    func record(_ call:AICall,reservation:UUID? = nil) throws {
        defer { if let reservation { release(reservation) } }
        try append([call])
    }
    func append(_ calls:[AICall]) throws {
        try sql.execute("BEGIN IMMEDIATE")
        do {
            try sql.statement("INSERT INTO calls VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)") { s in
                for c in calls {
                    sqlite3_reset(s)
                    AISQL.bind(s,1,c.date.timeIntervalSince1970); AISQL.bind(s,2,c.model.provider.uuidString)
                    AISQL.bind(s,3,c.model.name); AISQL.bind(s,4,c.dot?.uuidString)
                    AISQL.bind(s,5,c.conversation?.uuidString); AISQL.bind(s,6,c.task.rawValue)
                    let u = c.usage
                    sqlite3_bind_int64(s,7,Int64(u.input)); sqlite3_bind_int64(s,8,Int64(u.output))
                    sqlite3_bind_int64(s,9,Int64(u.cached)); sqlite3_bind_int64(s,10,Int64(u.cacheWritten))
                    sqlite3_bind_int64(s,11,Int64(u.thinking))
                    AISQL.bind(s,12,u.billed); AISQL.bind(s,13,c.estimated); AISQL.bind(s,14,c.saving)
                    AISQL.bind(s,15,c.ttft); AISQL.bind(s,16,c.rate); AISQL.bind(s,17,c.seconds)
                    AISQL.bind(s,18,c.fault?.rawValue); AISQL.bind(s,19,c.key?.uuidString)
                    guard sqlite3_step(s) == SQLITE_DONE else { throw AISQL.failure }
                }
            }
            try sql.execute("COMMIT")
        } catch { try? sql.execute("ROLLBACK"); throw error }
        for b in budgets {
            let start = b.period.interval(now()).start
            guard warned[b.id] != start, calls.contains(where:{ b.matches($0.model,$0.dot) }) else { continue }
            let amount = try spend(b)
            if amount >= b.limit * b.warnAt {
                warned[b.id] = start
                for listener in listeners.values { listener.yield(Warning(budget:b,spent:amount)) }
            }
        }
    }
    func query(_ interval:DateInterval? = nil,by groups:[Group] = []) throws -> [Stats] {
        let columns = groups.map(\.sql).joined(separator:",")
        var q = """
        SELECT COUNT(*),COUNT(fault),SUM(input),SUM(output),SUM(cached),SUM(written),SUM(thinking),
        SUM(reported),SUM(estimated),SUM(saving),AVG(ttft),AVG(rate),AVG(seconds),SUM(COALESCE(reported,estimated))
        """
        q += (groups.isEmpty ? "" : ","+columns) + " FROM calls"
        if interval != nil { q += " WHERE time>=? AND time<?" }
        if !groups.isEmpty { q += " GROUP BY " + columns }
        return try sql.statement(q) { s in
            if let interval {
                AISQL.bind(s,1,interval.start.timeIntervalSince1970); AISQL.bind(s,2,interval.end.timeIntervalSince1970)
            }
            var result:[Stats] = []
            while true {
                let status = sqlite3_step(s)
                if status == SQLITE_DONE { return result }
                guard status == SQLITE_ROW else { throw AISQL.failure }
                func int(_ i:Int32) -> Int { Int(sqlite3_column_int64(s,i)) }
                func num(_ i:Int32) -> Double? { AISQL.number(s,i) }
                var keys:[Group:String] = [:]
                for (i,g) in groups.enumerated() {
                    if let ptr = sqlite3_column_text(s,Int32(i+14)) { keys[g] = String(cString:ptr) }
                }
                let usage = AIUsage(input:int(2),output:int(3),cached:int(4),cacheWritten:int(5),thinking:int(6),billed:num(7))
                result.append(Stats(keys:keys,count:int(0),errors:int(1),usage:usage,reported:num(7),estimated:num(8),
                                    saving:num(9),ttft:num(10),rate:num(11),seconds:num(12),spent:num(13)))
            }
        }
    }
}
