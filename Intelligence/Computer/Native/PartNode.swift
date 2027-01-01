import CoreGraphics
import Foundation

// A malformed offset must not default to zero, nor a bad flag enable editing.
extension DotValue {
    func partInt(_ range:ClosedRange<Int> = 0...2_147_483_647) -> Int? {
        guard case .number(let n) = self, let i = Int(exactly:n), range.contains(i) else { return nil }
        return i
    }
    func partString(_ limit:Int,empty:Bool = true) -> String? {
        guard case .text(let s) = self, s.utf8.count <= limit, empty || !s.isEmpty, !s.utf8.contains(0) else { return nil }
        return s
    }
    var partID:String? { partString(256,empty:false) }
    var partNumber:Double? { if case .number(let n) = self, n.isFinite { n } else { nil } }
    func partArray<T>(_ limit:Int,_ read:(DotValue)->T?) -> [T]? {
        guard case .list(let items) = self, items.count <= limit else { return nil }
        var all:[T] = []
        for item in items { guard let one = read(item) else { return nil }; all.append(one) }
        return all
    }
    func partFlags(_ names:String...) -> Bool {
        guard case .object(let fields) = self else { return false }
        for key in names where fields[key] != nil { guard case .flag = self[key] else { return false } }
        return true
    }
}

struct PartColumn:Equatable,Sendable {
    enum Kind:String,Sendable { case text, icon, check, progress }
    let name:String, kind:Kind, edit:Bool
    init?(_ value:DotValue) {
        guard let name = value["name"].partString(4096), let kind = Kind(rawValue:value["kind"].string),
              value.partFlags("edit") else { return nil }
        self.name = name; self.kind = kind; edit = value["edit"].isOn
    }
}

struct PartRow:Identifiable,Equatable,Sendable {
    var id:String { key }
    let key:String, cells:[String], icon:String, on:Bool, deep:Int, kids:Bool, open:Bool, check:Bool?, v:Double?
    init?(_ value:DotValue) {
        guard case .object(let fields) = value, let key = value["k"].partString(1024,empty:false),
              let cells = value["c"].partArray(128,{ $0.partString(65_536) }),
              let icon = (fields["icon"] ?? "").partString(1024), let deep = (fields["deep"] ?? 0).partInt(0...6000),
              value.partFlags("on","kids","open","check"), fields["v"] == nil || value["v"].partNumber != nil else { return nil }
        self.key = key; self.cells = cells; self.icon = icon; self.deep = deep
        on = value["on"].isOn; kids = value["kids"].isOn; open = value["open"].isOn
        check = fields["check"]?.isOn; v = value["v"].partNumber
    }
}

struct PartNode:Identifiable,Equatable,Sendable {
    enum Kind:String,Sendable {
        case window, box, grid, frame, scroll, split, expander, sidebar, label, image, button, toggle, check, radio
        case `switch`, link, entry, search, spin, slider, progress, busy, combo, text, menubar, menu, item, separator
        case toolbar, tabs, page, list, table, tree, icons, status, date, color, font, file, picture, canvas, terminal, other
        var isList:Bool { [.list,.table,.tree,.icons].contains(self) }
        var isField:Bool { [.entry,.search,.spin,.slider,.combo,.switch,.check,.radio,.date,.color,.font,.file].contains(self) }
        var isPressable:Bool {
            isField || isList || [.button,.toggle,.link,.item,.expander,.tabs,.page,.text,.menu].contains(self)
        }
    }
    enum Side:String,Sendable { case row, column }

    let id:String, parent:String?, at:Int, kind:Kind
    let name:String, tip:String, icon:String, text:String, hint:String, v:DotValue
    let least:Double?, most:Double?, step:Double?, digits:Int?
    let off:Bool, hidden:Bool, focus:Bool, secret:Bool, edit:Bool, isDefault:Bool, danger:Bool
    let keys:String, opts:[String], n:Int?, group:String?, cols:[PartColumn], total:Int?, tree:Bool, many:Bool
    let side:Side?, rect:CGRect?, submenu:Bool, filled:Bool, bold:Bool, wrap:Bool, level:Int?

    init?(_ value:DotValue) {
        guard case .object(let fields) = value, let id = value["id"].partID,
              let raw = value["kind"].partString(128,empty:false), let at = value["at"].partInt(),
              value.partFlags("off","hidden","focus","secret","edit","default","danger","tree","many","submenu","filled","bold","wrap"),
              let name = (fields["name"] ?? "").partString(16_384), let tip = (fields["tip"] ?? "").partString(16_384),
              let icon = (fields["icon"] ?? "").partString(1024), let text = (fields["text"] ?? "").partString(1_600_000),
              let hint = (fields["hint"] ?? "").partString(16_384), let keys = (fields["keys"] ?? "").partString(512),
              let opts = (fields["opts"] ?? []).partArray(6000,{ $0.partString(16_384) }),
              let cols = (fields["cols"] ?? []).partArray(128,PartColumn.init) else { return nil }
        self.id = id; self.at = at; kind = Kind(rawValue:raw) ?? .other
        parent = value["in"].partID; group = value["group"].partID
        self.name = name; self.tip = tip; self.icon = icon; self.text = text; self.hint = hint
        self.keys = keys; self.opts = opts; self.cols = cols
        least = value["least"].partNumber; most = value["most"].partNumber; step = value["step"].partNumber
        digits = value["digits"].partInt(0...64); level = value["level"].partInt(0...6000)
        total = value["total"].partInt(); n = value["n"].partInt(-1...2_147_483_647)
        side = Side(rawValue:value["side"].string)
        guard fields["in"] == nil || parent != nil, fields["group"] == nil || group != nil,
              fields["least"] == nil || least != nil, fields["most"] == nil || most != nil,
              fields["step"] == nil || (step ?? 0) > 0, fields["digits"] == nil || digits != nil,
              fields["level"] == nil || level != nil, fields["total"] == nil || total != nil,
              fields["n"] == nil || n != nil, fields["side"] == nil || side != nil else { return nil }
        if let least, let most, least > most { return nil }
        if let n, !opts.isEmpty, n >= opts.count { return nil }
        v = value["v"]
        if fields["v"] != nil {
            switch v {
            case .flag: break
            case .number(let number) where number.isFinite: break
            case .text where v.partString(1_600_000) != nil: break
            default: return nil
            }
        }
        if let box = fields["rect"] {
            guard let b = box.partArray(4,{ $0.partNumber }), b.count == 4, b.allSatisfy({ abs($0) <= 16_777_216 }),
                  b[2] >= 0, b[3] >= 0 else { return nil }
            rect = CGRect(x:b[0],y:b[1],width:b[2],height:b[3])
        } else { rect = nil }
        off = value["off"].isOn; hidden = value["hidden"].isOn; focus = value["focus"].isOn
        secret = value["secret"].isOn; edit = value["edit"] != false; isDefault = value["default"].isOn
        danger = value["danger"].isOn; tree = value["tree"].isOn; many = value["many"].isOn
        submenu = value["submenu"].isOn; filled = value["filled"].isOn; bold = value["bold"].isOn; wrap = value["wrap"].isOn
    }
}
