import Combine
import Foundation

/// An untrusted page can call the message handler directly, without going through the script.
@MainActor final class PageRecord:ObservableObject {
    struct Line:Identifiable,Equatable {
        let id = UUID()
        let level:String, text:String, source:String, line:Int, time:Double
        var count = 1
    }
    struct Request:Identifiable,Equatable {
        let id:String, method:String, url:String, status:Int, kind:String
        let sent:Int, received:Int, start:Double, duration:Double, failed:String
        let requestHeaders:[String:String], headers:[String:String], body:String
    }
    struct Fault:Identifiable,Equatable {
        let id = UUID()
        let message:String, stack:String, source:String, line:Int
    }
    struct Connection:Identifiable,Equatable {
        let id:String, kind:String, url:String, state:String, sent:Int, received:Int
    }
    struct Load:Equatable {
        var ttfb:Double?, firstPaint:Double?, firstContentfulPaint:Double?, largestContentfulPaint:Double?
        var layoutShift:Double?, domReady:Double?, load:Double?, transferred = 0, resources = 0
    }

    @Published private(set) var console = [Line]()
    @Published private(set) var requests = [Request]()
    @Published private(set) var errors = [Fault]()
    @Published private(set) var connections = [Connection]()
    @Published private(set) var load = Load()
    private let now:()->TimeInterval
    private var period:TimeInterval = -.infinity, remaining = 0, messages = 0

    init(now:@escaping ()->TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.now = now }

    func clear() {
        console = []; requests = []; errors = []; connections = []; load = Load()
        period = -.infinity
    }
    func take(_ body:Any) {
        let time = now()
        if time - period >= 1 { period = time; remaining = 240; messages = 30 }
        guard messages > 0, remaining > 0 else { return }
        messages -= 1
        guard let batch = body as? NSArray, (1...40).contains(batch.count) else { return }
        for value in batch.prefix(remaining) {
            remaining -= 1
            guard let object = value as? NSDictionary, object.count <= 20, let item = object as? [String:Any] else { continue }
            parse(Event(fields:item))
        }
    }
    private func parse(_ e:Event) {
        switch e.string("type",16) {
        case "console":
            guard let level = e.string("level",12), ["log","info","warn","error","debug","trace","assert","dir","table","group","time","count"].contains(level),
                  let text = e.string("text",4096), let source = e.string("source",2048,""),
                  let line = e.integer("line",0), let time = e.number("time",0) else { return }
            if let last = console.last, last.level == level, last.text == text, last.source == source, last.line == line {
                console[console.count-1].count = min(last.count+1,1_000_000)
            } else {
                console.append(Line(level:level,text:text,source:source,line:line,time:time))
                if console.count > 300 { console.removeFirst() }
            }
        case "error":
            guard let message = e.string("message",4096), !message.isEmpty, let stack = e.string("stack",8192,""),
                  let source = e.string("source",2048,""), let line = e.integer("line",0) else { return }
            errors.append(Fault(message:message,stack:stack,source:source,line:line))
            if errors.count > 80 { errors.removeFirst() }
        case "request":
            guard let id = e.string("id",80), !id.isEmpty, let method = e.string("method",32), !method.isEmpty,
                  let url = e.string("url",4096), !url.isEmpty, let status = e.integer("status"), status <= 599,
                  status == 0 || status >= 100, let kind = e.string("kind",16), ["fetch","xhr","beacon","resource"].contains(kind),
                  let sent = e.integer("sent",0), let received = e.integer("received",0),
                  let start = e.number("start"), let duration = e.number("duration"), let failed = e.string("failed",1024,""),
                  let outgoing = e.headers("requestHeaders"), let headers = e.headers("headers"),
                  let body = e.string("body",4096,"") else { return }
            let mime = headers["content-type"]?.lowercased().split(separator:";").first?.trimmingCharacters(in:.whitespaces) ?? ""
            let text = mime != "text/event-stream" && (mime.hasPrefix("text/") || mime.hasSuffix("json") ||
                mime.hasSuffix("xml") || mime.hasSuffix("javascript"))
            let request = Request(id:id,method:method,url:url,status:status,kind:kind,sent:sent,received:received,
                                  start:start,duration:duration,failed:failed,requestHeaders:outgoing,headers:headers,body:text ? body : "")
            if let index = requests.firstIndex(where:{ $0.id == id }) { requests[index] = request }
            else {
                requests.append(request)
                if requests.count > 160 { requests.removeFirst() }
            }
        case "connection":
            guard let id = e.string("id",80), !id.isEmpty, let url = e.string("url",4096), !url.isEmpty,
                  let kind = e.string("kind",16), ["websocket","eventsource"].contains(kind),
                  let state = e.string("state",16), ["connecting","open","closed","error"].contains(state),
                  let sent = e.integer("sent",0), let received = e.integer("received",0) else { return }
            let connection = Connection(id:id,kind:kind,url:url,state:state,sent:sent,received:received)
            if let index = connections.firstIndex(where:{ $0.id == id }) { connections[index] = connection }
            else {
                connections.append(connection)
                if connections.count > 48 { connections.removeFirst() }
            }
        case "load":
            var next = load
            for (key,path) in Self.metrics where e.fields[key] != nil {
                guard let number = e.number(key) else { return }
                next[keyPath:path] = number
            }
            guard let transferred = e.integer("transferred",next.transferred), let resources = e.integer("resources",next.resources) else { return }
            next.transferred = transferred; next.resources = resources; load = next
        default: break
        }
    }
    private static let metrics:[String:WritableKeyPath<Load,Double?>] = [
        "ttfb":\.ttfb,"firstPaint":\.firstPaint,"firstContentfulPaint":\.firstContentfulPaint,
        "largestContentfulPaint":\.largestContentfulPaint,"layoutShift":\.layoutShift,"domReady":\.domReady,"load":\.load
    ]

    private struct Event {
        let fields:[String:Any]
        func string(_ key:String,_ limit:Int,_ fallback:String? = nil) -> String? {
            guard let raw = fields[key] else { return fallback }
            guard let text = raw as? String, text.utf8.count <= limit else { return nil }
            return text
        }
        func number(_ key:String,_ fallback:Double? = nil) -> Double? {
            guard let raw = fields[key] else { return fallback }
            guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
                  (0...9_007_199_254_740_991).contains(value.doubleValue) else { return nil }
            return value.doubleValue
        }
        func integer(_ key:String,_ fallback:Int? = nil) -> Int? {
            guard fields[key] != nil else { return fallback }
            return number(key).flatMap(Int.init(exactly:))
        }
        func headers(_ key:String) -> [String:String]? {
            guard let raw = fields[key] else { return [:] }
            guard let object = raw as? NSDictionary, object.count <= 32, let values = object as? [String:Any] else { return nil }
            var headers = [String:String](), bytes = 0
            for (name,value) in values {
                guard (1...96).contains(name.utf8.count), name.utf8.allSatisfy({ (33...126).contains($0) && $0 != 58 }) else { return nil }
                let key = name.lowercased()
                if ["cookie","cookie2","set-cookie","set-cookie2","authorization","proxy-authorization"].contains(key) { continue }
                guard let text = value as? String, text.utf8.count <= 1024, !text.utf8.contains(13), !text.utf8.contains(10) else { return nil }
                bytes += name.utf8.count + text.utf8.count
                guard bytes <= 8192 else { return nil }
                headers[key] = text
            }
            return headers
        }
    }

    /// Keep query tokens, headers and response bodies out of the model's context.
    func summary(errorsOnly:Bool) -> String {
        func brief(_ value:String) -> String {
            String(value.prefix(320)).replacingOccurrences(of:#"\?[^\s]+"#,with:"?…",options:.regularExpression)
                .replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression)
        }
        var lines = errors.suffix(6).map { "error \(brief($0.message)) \(brief($0.source)) \($0.line)" }
        let failed = requests.filter { !$0.failed.isEmpty || $0.status >= 400 }
        for r in (errorsOnly ? failed : requests).suffix(6) {
            lines.append("\(r.method) \(brief(r.url)) \(r.status) \(Int(r.duration)) ms \(brief(r.failed))")
        }
        for line in console.filter({ !errorsOnly || ["error","assert"].contains($0.level) }).suffix(8) {
            lines.append("\(line.level) \(brief(line.text))" + (line.count > 1 ? " ×\(line.count)" : ""))
        }
        if !errorsOnly {
            lines.append("\(load.resources) resources, \(load.transferred) bytes" + (load.load.map { ", loaded in \(Int($0)) ms" } ?? ""))
            for c in connections.suffix(4) { lines.append("\(c.kind) \(brief(c.url)) \(c.state) ↑\(c.sent) ↓\(c.received)") }
        }
        return String(lines.joined(separator:"\n").prefix(3000))
    }
}
