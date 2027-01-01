import Foundation

/// Any JSON value. Numbers keep whether they were whole, because some services reject 4096.0 where they want 4096.
indirect enum AIJSON:Hashable,Sendable,Codable,ExpressibleByStringLiteral,ExpressibleByIntegerLiteral,ExpressibleByFloatLiteral,ExpressibleByBooleanLiteral,ExpressibleByArrayLiteral,ExpressibleByDictionaryLiteral {
    case null, bool(Bool), int(Int), number(Double), text(String), list([AIJSON]), object([String:AIJSON])

    init(stringLiteral value:String) { self = .text(value) }
    init(integerLiteral value:Int) { self = .int(value) }
    init(floatLiteral value:Double) { self = .number(value) }
    init(booleanLiteral value:Bool) { self = .bool(value) }
    init(arrayLiteral elements:AIJSON...) { self = .list(elements) }
    init(dictionaryLiteral elements:(String,AIJSON)...) { self = .object(Dictionary(elements) { $1 }) }

    init(from decoder:any Decoder) throws {
        let box = try decoder.singleValueContainer()
        if box.decodeNil() { self = .null } else if let v = try? box.decode(Bool.self) { self = .bool(v) } else if let v = try? box.decode(Int.self) { self = .int(v) }
        else if let v = try? box.decode(Double.self) { self = .number(v) } else if let v = try? box.decode(String.self) { self = .text(v) }
        else if let v = try? box.decode([AIJSON].self) { self = .list(v) } else { self = .object(try box.decode([String:AIJSON].self)) }
    }
    func encode(to encoder:any Encoder) throws {
        var box = encoder.singleValueContainer()
        switch self {
        case .null: try box.encodeNil(); case .bool(let v): try box.encode(v); case .int(let v): try box.encode(v); case .number(let v): try box.encode(v)
        case .text(let v): try box.encode(v); case .list(let v): try box.encode(v); case .object(let v): try box.encode(v)
        }
    }

    init(data:Data) throws { self = try JSONDecoder().decode(AIJSON.self,from:data) }
    init?(_ raw:String) { guard let made = try? AIJSON(data:Data(raw.utf8)) else { return nil }; self = made }
    /// From what JSONSerialization gives.
    init?(any value:Any) {
        switch value {
        case is NSNull: self = .null
        case let v as NSNumber where CFGetTypeID(v) == CFBooleanGetTypeID(): self = .bool(v.boolValue)
        case let v as NSNumber: if let whole = Int(exactly:v.doubleValue), !CFNumberIsFloatType(v) { self = .int(whole) } else { self = .number(v.doubleValue) }
        case let v as String: self = .text(v)
        case let v as [Any]: self = .list(v.compactMap { AIJSON(any:$0) })
        case let v as [String:Any]: self = .object(v.compactMapValues { AIJSON(any:$0) })
        default: return nil
        }
    }
    var any:Any {
        switch self {
        case .null: NSNull(); case .bool(let v): v; case .int(let v): v; case .number(let v): v; case .text(let v): v
        case .list(let v): v.map(\.any); case .object(let v): v.mapValues(\.any)
        }
    }
    /// Keys in order, so the same request is the same bytes and a prompt cache can hit.
    var data:Data { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]; return (try? e.encode(self)) ?? Data("null".utf8) }
    var string:String { String(decoding:data,as:UTF8.self) }

    var text:String? { if case .text(let v) = self { v } else { nil } }
    var int:Int? { switch self { case .int(let v): v; case .number(let v): Int(exactly:v); case .text(let v): Int(v); default: nil } }
    var double:Double? { switch self { case .int(let v): Double(v); case .number(let v): v; case .text(let v): Double(v); default: nil } }
    var bool:Bool? { if case .bool(let v) = self { v } else { nil } }
    var list:[AIJSON]? { if case .list(let v) = self { v } else { nil } }
    var object:[String:AIJSON]? { if case .object(let v) = self { v } else { nil } }
    var isNull:Bool { self == .null }
    subscript(_ key:String) -> AIJSON? { get { object?[key] } set { guard case .object(var all) = self else { return }; all[key] = newValue; self = .object(all) } }
    subscript(_ index:Int) -> AIJSON? { guard let list, list.indices.contains(index) else { return nil }; return list[index] }
    /// The other value wins, objects are joined deeply.
    func merged(_ other:AIJSON) -> AIJSON {
        guard case .object(let a) = self, case .object(let b) = other else { return other }
        return .object(a.merging(b) { $0.merged($1) })
    }
}
