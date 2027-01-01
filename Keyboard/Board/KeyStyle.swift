import UIKit

/// Sizes and colours of the keys. They follow the system keyboard, so a thumb finds everything where it was.
struct KeyMetrics:Equatable {
    var width:CGFloat = 390
    var pad = false
    var landscape = false
    var rows = 4
    var gap:CGFloat { pad ? 11 : 6 }
    var side:CGFloat { pad ? 6 : 4 }
    /// One row, with the space under it.
    var pitch:CGFloat {
        let usual:CGFloat = pad ? (landscape ? 74 : 63) : landscape ? 39 : 54
        // A fifth row costs height, so each one gives some back.
        return rows > 4 ? usual * (pad ? 0.88 : landscape ? 0.86 : 0.89) : usual
    }
    var spacing:CGFloat { pad ? 9 : landscape ? 6 : rows > 4 ? 8 : 10 }
    var bar:CGFloat { pad ? 52 : landscape ? 38 : 46 }
    var radius:CGFloat { pad ? 14 : landscape ? 12 : 16 }
    var letter:CGFloat { pad ? 26 : landscape ? 22 : 26 }
    /// Nothing hangs under the last row: the space there belongs to the phone.
    var keys:CGFloat { CGFloat(rows) * pitch - spacing + 3 }
    var height:CGFloat { bar + keys }
}

/// Letters stand on the keyboard itself. Only the two keys that carry a word have a ground, and a finger brings its own.
enum KeyInk {
    static func pair(_ light:UIColor,_ dark:UIColor) -> UIColor { UIColor { $0.userInterfaceStyle == .dark ? dark : light } }
    static let letter = pair(.white,UIColor(white:1,alpha:0.20))
    static let letterLow = pair(UIColor(red:0.985,green:0.982,blue:0.978,alpha:1),UIColor(white:1,alpha:0.155))
    static let action = pair(UIColor(red:0.985,green:0.975,blue:0.965,alpha:0.50),UIColor(white:1,alpha:0.095))
    static let actionLow = pair(UIColor(red:0.96,green:0.95,blue:0.94,alpha:0.44),UIColor(white:1,alpha:0.065))
    static let pressed = pair(UIColor(red:0.87,green:0.86,blue:0.85,alpha:1),UIColor(white:1,alpha:0.34))
    static let text = pair(UIColor(red:0.075,green:0.07,blue:0.065,alpha:1),.white)
    static let quiet = pair(UIColor(red:0.10,green:0.085,blue:0.07,alpha:0.66),UIColor(white:1,alpha:0.68))
    static let line = pair(UIColor(white:0,alpha:0.13),UIColor(white:1,alpha:0.15))
    static let balloon = pair(.white,UIColor(red:0.36,green:0.355,blue:0.35,alpha:1))
    static let shade = pair(UIColor(red:0.36,green:0.32,blue:0.28,alpha:0.30),UIColor(white:0,alpha:0.44))
    /// The return key when it does something, and the main answer button.
    static let strong = pair(UIColor(red:0.13,green:0.12,blue:0.11,alpha:1),UIColor(white:0.96,alpha:1))
    static let onStrong = pair(.white,UIColor(red:0.09,green:0.085,blue:0.08,alpha:1))
    /// The colour of the needle, for the line a finger draws and the cursor.
    static let accent = UIColor(red:0xEB / 255,green:0x5F / 255,blue:0x36 / 255,alpha:1)
    static let accentText = pair(UIColor(red:0.70,green:0.25,blue:0.10,alpha:1),UIColor(red:0.98,green:0.60,blue:0.44,alpha:1))
}

/// One key and what it does.
struct Key:Equatable {
    enum Role:Equatable { case type, shift, delete, space, enter, page(KeyPage), globe, language, dismiss, hand, modify }
    var role = Role.type
    /// What it types, and usually what it shows.
    var text = ""
    var label:String? = nil
    var hint:String? = nil
    var glyph:KeyGlyph? = nil
    /// Kana for a flick left, up, right and down.
    var flick:[String] = []
    /// In columns.
    var width:CGFloat = 1
    var tall = false
    var isLetter:Bool { role == .type }
}
enum KeyPage:Equatable { case letters, symbols, more, emoji, clips, numbers }
enum ShiftState { case off, once, locked }

/// Works out which keys a page has. It knows languages only through their layout.
@MainActor enum KeyPlan {
    struct Row { var keys:[Key]; var indent:CGFloat = 0 }
    struct Context {
        var mode:KeyboardMode
        var page = KeyPage.letters
        var shift = ShiftState.off
        var keyboard = UIKeyboardType.default
        var enter = UIReturnKeyType.default
        var numberRow = false
        var globe = false
        var languages = 1
        var pad = false
    }
    static func columns(_ c:Context) -> CGFloat {
        if c.page == .numbers { return 3 }
        if c.mode.input.engine == .kana, c.page == .letters { return 5 }
        let widest = c.page == .letters ? (c.mode.input.rows ?? []).map(\.count).max() ?? 10 : 10
        return CGFloat(max(10,widest)) + (c.pad ? 1 : 0)
    }
    static func rows(_ c:Context) -> [Row] {
        switch c.page {
        case .numbers: return numbers(c)
        case .symbols, .more: return symbols(c)
        default: return c.mode.input.engine == .kana ? kana(c) : letters(c)
        }
    }
    private static func bottom(_ c:Context,_ columns:CGFloat) -> Row {
        // The language key shows what is typed now: a tap goes on to the next one, a hold lists them all.
        let several = c.languages > 1
        var keys:[Key] = [Key(role:.page(c.page == .letters ? .symbols : .letters),label:c.page == .letters ? "123" : home(c.mode),width:columns * (several ? 0.135 : 0.15))]
        if c.globe { keys.append(Key(role:.globe,glyph:.globe,width:columns * 0.105)) }
        if several { keys.append(Key(role:.language,label:c.mode.badge,width:columns * 0.115)) }
        // An address has no use for a face, and its own marks need the room.
        if ![.URL,.emailAddress].contains(c.keyboard) || c.page != .letters { keys.append(Key(role:.page(.emoji),glyph:.face,width:columns * 0.115)) }
        var tail:[Key] = []
        switch c.keyboard {
        case .emailAddress where c.page == .letters: tail = [Key(text:"@",width:columns * 0.1),Key(text:".",width:columns * 0.1)]
        case .URL where c.page == .letters: tail = [Key(text:".",width:columns * 0.09),Key(text:"/",width:columns * 0.09),Key(text:".com",width:columns * 0.13)]
        case .twitter where c.page == .letters: tail = [Key(text:"@",width:columns * 0.1),Key(text:"#",width:columns * 0.1)]
        default: if c.page == .letters, c.mode.isDense, let stop = c.mode.layout.stops.first { tail = [Key(text:String(stop),width:columns * 0.1)] }
        }
        tail.append(Key(role:.enter,width:columns * (several ? 0.2 : 0.22)))
        if c.pad { tail.append(Key(role:.dismiss,glyph:.hide,width:columns * 0.105)) }
        let used = (keys + tail).reduce(0) { $0 + $1.width }
        keys.append(Key(role:.space,text:" ",label:c.mode.short,width:columns - used))
        return Row(keys:keys + tail)
    }
    private static func home(_ mode:KeyboardMode) -> String {
        switch mode.input.engine { case .bopomofo: "ㄅㄆㄇ"; case .kana, .romaji: "あいう"; case .hangul: "가"; case .cangjie: "倉頡"; case .quick: "速成"
        default: mode.language == "ar" ? "أبج" : mode.language == "he" ? "אבג" : "ABC" }
    }
    private static func letters(_ c:Context) -> [Row] {
        let input = c.mode.input, source = input.rows ?? [], columns = columns(c)
        let upper = c.shift != .off
        let locale = Locale(identifier:c.mode.region)
        let cased = source.joined().contains { $0.isCased } && ![.cangjie,.quick].contains(input.engine)
        let shifts = cased || input.shifted != nil
        var rows:[Row] = c.numberRow ? [Row(keys:c.mode.digits.map { Key(text:String($0)) })] : []
        for (index,row) in source.enumerated() {
            var keys = row.map { letter -> Key in
                let text = String(letter)
                if let radical = LetterComposition.radicals[letter], [.cangjie,.quick].contains(input.engine) { return Key(text:text,label:String(radical),hint:text.uppercased()) }
                if upper, let other = input.shifted?[text] { return Key(text:other) }
                return Key(text:upper && cased ? text.uppercased(with:locale) : text)
            }
            let last = index == source.count - 1
            if last {
                let free = columns - CGFloat(keys.count)
                if shifts {
                    let side = max(1,free / 2)
                    keys.insert(Key(role:.shift,width:side),at:0)
                    keys.append(c.pad ? Key(role:.shift,width:side) : Key(role:.delete,glyph:.delete,width:side))
                } else if !c.pad { keys.append(Key(role:.delete,glyph:.delete,width:min(1.6,max(1,free)))) }
            }
            if c.pad, index == 0 { keys.append(Key(role:.delete,glyph:.delete,width:columns - CGFloat(keys.count))) }
            let used = keys.reduce(0) { $0 + $1.width }
            rows.append(Row(keys:keys,indent:(columns - used) / 2))
        }
        return rows + [bottom(c,columns)]
    }
    private static func symbols(_ c:Context) -> [Row] {
        let set = c.mode.layout.symbols, columns = columns(c)
        let more = c.page == .more
        func row(_ text:String) -> Row { Row(keys:text.map { Key(text:String($0)) },indent:max(0,(columns - CGFloat(text.count)) / 2)) }
        let last = (more ? set.more : set.symbols).last ?? ".,?!'"
        let wide = (columns - 2.8) / CGFloat(max(1,last.count))
        let third = Row(keys:[Key(role:.page(more ? .symbols : .more),label:more ? "123" : "#+=",width:1.4)] + last.map { Key(text:String($0),width:wide) } + [Key(role:.delete,glyph:.delete,width:1.4)])
        return (more ? set.more.dropLast().map(row) : [row(c.mode.digits),row(set.symbols[0])]) + [third,bottom(c,columns)]
    }
    private static func kana(_ c:Context) -> [Row] {
        let pad = c.mode.input.flick ?? []
        var left = [Key(role:.page(.symbols),label:"123"),Key(role:.page(.emoji),label:"絵文字"),
                    c.languages > 1 ? Key(role:.language,label:c.mode.badge) : Key(role:.page(.clips),label:"定型文"),
                    c.globe ? Key(role:.globe,glyph:.globe) : Key(role:.dismiss,glyph:.hide)]
        let right = [Key(role:.delete,glyph:.delete),Key(role:.space,text:" ",label:"空白"),Key(role:.enter,tall:true)]
        return (0..<4).map { index in
            let middle = (pad.indices.contains(index) ? pad[index] : []).map { group -> Key in
                if group.hasPrefix("゛") { return Key(role:.modify,text:"゛゜小",label:"゛゜小") }
                let parts = group.map(String.init)
                return Key(text:parts[0],label:parts[0] == "、" ? "、。?!" : parts[0],flick:Array(parts.dropFirst()))
            }
            return Row(keys:[left.removeFirst()] + middle + (index < 3 ? [right[index]] : []))
        }
    }
    private static func numbers(_ c:Context) -> [Row] {
        let special = c.keyboard == .decimalPad ? (Locale.current.decimalSeparator ?? ".") : c.keyboard == .phonePad ? "+" : ""
        let digits = Array(c.mode.region.hasPrefix("ar") ? c.mode.digits : "1234567890").map(String.init)
        var rows = stride(from:0,to:9,by:3).map { at in Row(keys:digits[at..<at + 3].map { Key(text:$0) }) }
        rows.append(Row(keys:[special.isEmpty ? (c.globe ? Key(role:.globe,glyph:.globe) : Key(role:.dismiss,glyph:.hide)) : Key(text:special),Key(text:digits[9]),Key(role:.delete,glyph:.delete)]))
        return rows
    }
}
