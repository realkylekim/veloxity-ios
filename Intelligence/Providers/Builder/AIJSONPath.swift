import Foundation

enum AIField:Sendable {
    case number, text, base64, lower, first, join(String), date

    fileprivate func apply(_ items:[AIJSON]) throws -> [AIJSON] {
        let values = items.count == 1 ? items.first?.list ?? items : items
        switch self {
        case .first: return Array(values.prefix(1))
        case .join(let sep):
            guard values.count * sep.utf8.count <= 8 << 20 else { throw AIJSONPath.limit }
            return [.text(values.map { $0.text ?? $0.string }.joined(separator:sep))]
        default: break
        }
        return items.compactMap { v in
            switch self {
            case .number:
                guard let n = v.double, n.isFinite else { return nil }
                return Int(exactly:n).map(AIJSON.int) ?? .number(n)
            case .text: return .text(v.text ?? v.string)
            case .base64: return .text(Data((v.text ?? v.string).utf8).base64EncodedString())
            case .lower: return v.text.map { .text($0.lowercased()) }
            case .date:
                if let s = v.text, let d = (try? Date(s,strategy:.iso8601)) ??
                    (try? Date(s,strategy:.iso8601.time(includingFractionalSeconds:true))) {
                    return .number(d.timeIntervalSince1970)
                }
                guard let n = v.double, abs(n) < 253402300800 else { return nil }
                return .text(Date(timeIntervalSince1970:n).ISO8601Format())
            default: return nil
            }
        }
    }
}

struct AIJSONPath:Sendable {
    fileprivate static let limit = AIFault(.tooLong,"Mapping work limit reached.")
    private static let syntax = AIFault(.setup,"Invalid JSON path.")
    private enum Step:Sendable {
        case name(String), index(Int), slice(Int?,Int?,Int), all, filter(Test), descend
    }
    private indirect enum Test:Sendable {
        case compare([Step],String,AIJSON), and(Test,Test), or(Test,Test)
        func matches(_ item:AIJSON,_ work:inout Int) throws -> Bool {
            work -= 1
            guard work >= 0 else { throw limit }
            switch self {
            case .and(let l,let r): return try l.matches(item,&work) && r.matches(item,&work)
            case .or(let l,let r): return try l.matches(item,&work) || r.matches(item,&work)
            case .compare(let path,let op,let value):
                var v = item
                for step in path {
                    work -= 1
                    guard work >= 0 else { throw limit }
                    switch step {
                    case .name(let k): guard let x = v[k] else { return false }; v = x
                    case .index(let i): guard let x = v[i < 0 ? (v.list?.count ?? 0)+i : i] else { return false }; v = x
                    default: return false
                    }
                }
                if op.isEmpty { return true }
                let equal = v == value || (v.text == nil && value.text == nil && v.double != nil && v.double == value.double)
                if op == "==" { return equal }
                if op == "!=" { return !equal }
                if let a = v.text, let b = value.text { return op == "<" ? a < b : a > b }
                guard v.text == nil, value.text == nil, let a = v.double, let b = value.double else { return false }
                return op == "<" ? a < b : a > b
            }
        }
    }
    private let steps:[Step], fields:[AIField]
    let path:String
    init(_ path:String) throws {
        guard path.utf8.count <= 4096 else { throw Self.limit }
        self.path = path
        var p = Parser(s:path[...])
        (steps,fields) = try p.parse()
    }
    func read(_ root:AIJSON) throws -> [AIJSON] {
        var work = 300_000, results:[AIJSON] = [], size = 0
        func charge(_ n:Int = 1) throws {
            work -= n
            guard work >= 0 else { throw Self.limit }
        }
        func count(_ v:AIJSON) throws {
            try charge()
            size += (v.text?.utf8.count ?? 0) + 1
            guard size <= 64 << 20 else { throw Self.limit }
            if let a = v.list { for x in a { try count(x) } }
            if let d = v.object { for (k,x) in d { size += k.utf8.count; try count(x) } }
        }
        func visit(_ v:AIJSON,_ pos:Int,_ depth:Int) throws {
            try charge()
            guard depth <= 192 else { throw Self.limit }
            if pos == steps.count { try count(v); results.append(v); return }
            func next(_ x:AIJSON?) throws { if let x { try visit(x,pos+1,depth+1) } }
            switch steps[pos] {
            case .name(let key): try next(v[key])
            case .index(let i): if let a = v.list { try next(v[i < 0 ? a.count+i : i]) }
            case .slice(let start,let end,let by):
                guard let a = v.list else { return }
                func bound(_ n:Int?,_ def:Int) -> Int {
                    guard let n else { return def }
                    return min(by > 0 ? a.count : a.count-1,max(by > 0 ? 0 : -1,n < 0 ? a.count+n : n))
                }
                var i = bound(start,by > 0 ? 0 : a.count-1)
                let last = bound(end,by > 0 ? a.count : -1)
                while by > 0 ? i < last : i > last {
                    try next(a[i])
                    let (j,overflow) = i.addingReportingOverflow(by)
                    if overflow { break }
                    i = j
                }
            case .all,.descend,.filter:
                let step = steps[pos]
                if case .descend = step { try next(v) }
                func child(_ x:AIJSON) throws {
                    switch step {
                    case .descend: try visit(x,pos,depth+1)
                    case .filter(let t): if try t.matches(x,&work) { try next(x) }
                    default: try next(x)
                    }
                }
                if let a = v.list { for x in a { try child(x) } }
                if let d = v.object { try charge(d.count); for k in d.keys.sorted() { try child(d[k]!) } }
            }
        }
        try visit(root,0,0)
        for field in fields {
            guard size <= 8 << 20 else { throw Self.limit }
            results = try field.apply(results)
            size = 0
            for result in results { try count(result) }
        }
        return results
    }

    private struct Parser {
        var s:Substring
        mutating func space() { while s.first?.isWhitespace == true { s.removeFirst() } }
        mutating func take(_ t:String) -> Bool {
            space()
            guard s.hasPrefix(t) else { return false }
            s.removeFirst(t.count); return true
        }
        mutating func need(_ t:String) throws { guard take(t) else { throw syntax } }
        mutating func word() throws -> String {
            space()
            let name = s.prefix { $0.isLetter || $0.isNumber || "_-".contains($0) }
            guard !name.isEmpty else { throw syntax }
            s = s.dropFirst(name.count)
            return String(name)
        }
        mutating func quoted() throws -> String {
            space()
            guard let q = s.popFirst(), q == "'" || q == "\"" else { throw syntax }
            var out = ""
            while let c = s.popFirst() {
                if c == q { return out }
                if c == "\\" {
                    guard let e = s.popFirst() else { throw syntax }
                    out.append(e == "n" ? "\n" : e == "t" ? "\t" : e == "r" ? "\r" : e)
                } else { out.append(c) }
            }
            throw syntax
        }
        mutating func integer() throws -> Int? {
            space()
            guard s.first == "-" || s.first?.isNumber == true else { return nil }
            guard let i = Int(try word()) else { throw syntax }
            return i
        }
        mutating func bracket(_ simple:Bool = false) throws -> Step {
            let step:Step
            space()
            if s.first == "'" || s.first == "\"" { step = .name(try quoted()) }
            else if !simple && take("*") { step = .all }
            else if !simple && take("?") { step = .filter(try expression(0)) }
            else {
                let a = try integer()
                if !simple && take(":") {
                    let b = try integer()
                    let stride = take(":") ? try integer() ?? 1 : 1
                    guard stride != 0 else { throw syntax }
                    step = .slice(a,b,stride)
                } else if let a { step = .index(a) } else { throw syntax }
            }
            try need("]")
            return step
        }
        mutating func expression(_ depth:Int) throws -> Test {
            guard depth < 24 else { throw limit }
            var test = try conjunction(depth)
            while take("||") { test = .or(test,try conjunction(depth)) }
            return test
        }
        mutating func conjunction(_ depth:Int) throws -> Test {
            var t = try atom(depth)
            while take("&&") { t = .and(t,try atom(depth)) }
            return t
        }
        mutating func atom(_ depth:Int) throws -> Test {
            if take("(") { let t = try expression(depth+1); try need(")"); return t }
            try need("@")
            var keys:[Step] = []
            while true {
                if take(".") { keys.append(.name(try word())) }
                else if take("[") { keys.append(try bracket(true)) }
                else { break }
            }
            for op in ["==","!=","<",">"] where take(op) {
                space()
                if s.first == "'" || s.first == "\"" { return .compare(keys,op,.text(try quoted())) }
                let raw = s.prefix { !$0.isWhitespace && !")&|]".contains($0) }
                guard let v = AIJSON(String(raw)), v.object == nil, v.list == nil else { throw syntax }
                s = s.dropFirst(raw.count)
                return .compare(keys,op,v)
            }
            return .compare(keys,"",.null)
        }
        mutating func parse() throws -> ([Step],[AIField]) {
            var steps:[Step] = [], fields:[AIField] = []
            let rooted = take("$")
            space()
            while !s.isEmpty && s.first != "|" {
                guard steps.count < 96 else { throw limit }
                if take("..") { steps.append(.descend) }
                else if take("[") { steps.append(try bracket()); space(); continue }
                else if !take(".") && (rooted || !steps.isEmpty) { throw syntax }
                if take("[") { steps.append(try bracket()) }
                else if take("*") { steps.append(.all) }
                else { steps.append(.name(try word())) }
                space()
            }
            guard rooted || !steps.isEmpty else { throw syntax }
            while take("|") {
                guard fields.count < 8 else { throw limit }
                switch try word() {
                case "number": fields.append(.number)
                case "text": fields.append(.text)
                case "lower": fields.append(.lower)
                case "first": fields.append(.first)
                case "base64": fields.append(.base64)
                case "date": fields.append(.date)
                case "join": try need(":"); fields.append(.join(try quoted()))
                default: throw syntax
                }
            }
            guard s.isEmpty else { throw syntax }
            return (steps,fields)
        }
    }
}
