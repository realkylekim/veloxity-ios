import Foundation

/// A key, with its name in the two languages that screens speak: X11 for VNC and scan codes for Windows.
struct ScreenKey:Equatable,Sendable {
    let symbol:UInt32, code:UInt32
    static let shift = Self(symbol:0xffe1,code:0x2a)

    private static let named:[String:Self] = {
        var all:[String:Self] = [:]
        func add(_ names:String,_ symbol:UInt32,_ code:UInt32) { for name in names.split(separator:" ") { all[String(name)] = Self(symbol:symbol,code:code) } }
        add("enter return",0xff0d,0x1c); add("tab",0xff09,0x0f); add("escape esc",0xff1b,0x01); add("backspace back",0xff08,0x0e); add("space",0x20,0x39)
        add("delete del forward_delete",0xffff,0x153); add("insert ins",0xff63,0x152); add("home",0xff50,0x147); add("end",0xff57,0x14f)
        add("pageup page_up pgup",0xff55,0x149); add("pagedown page_down pgdn",0xff56,0x151)
        add("left arrowleft",0xff51,0x14b); add("up arrowup",0xff52,0x148); add("right arrowright",0xff53,0x14d); add("down arrowdown",0xff54,0x150)
        add("ctrl control",0xffe3,0x1d); add("shift",0xffe1,0x2a); add("alt option opt",0xffe9,0x38); add("altgr",0xfe03,0x138)
        // On a Mac behind VNC the command key listens to the left one of these.
        add("super win windows meta cmd command",0xffeb,0x15b); add("menu contextmenu",0xff67,0x15d)
        add("capslock caps_lock",0xffe5,0x3a); add("numlock",0xff7f,0x45); add("scrolllock",0xff14,0x46); add("printscreen print",0xff61,0x137); add("pause",0xff13,0x46)
        for n in 1...10 { add("f\(n)",0xffbd + UInt32(n),0x3a + UInt32(n)) }
        add("f11",0xffc8,0x57); add("f12",0xffc9,0x58)
        for (row,start) in [("1234567890-=",0x02),("qwertyuiop[]",0x10),("asdfghjkl;'`",0x1e),("zxcvbnm,./",0x2c)] as [(String,UInt32)] {
            for (at,letter) in row.unicodeScalars.enumerated() { all[String(letter)] = Self(symbol:letter.value,code:start + UInt32(at)) }
        }
        all["\\"] = Self(symbol:0x5c,code:0x2b); all["plus"] = Self(symbol:0x2b,code:0x0d); all["minus"] = all["-"]
        return all
    }()
    static func named(_ name:String) -> Self? {
        let name = name.lowercased()
        if let key = named[name] { return key }
        guard name.count == 1, let scalar = name.unicodeScalars.first else { return nil }
        return Self(symbol:symbol(scalar),code:0)
    }
    /// "ctrl+shift+t" as keys to hold, in order.
    static func combination(_ text:String) -> [Self]? {
        let text = text.trimmingCharacters(in:.whitespaces)
        if let one = named(text), text.count == 1 || !text.contains(where:{ $0 == "+" || $0 == "-" }) { return [one] }
        let parts = text.split(whereSeparator:{ $0 == "+" || $0 == " " }).map(String.init)
        let keys = (parts.count == 1 && text.contains("-") ? text.split(separator:"-").map(String.init) : parts).map(named)
        return keys.isEmpty || keys.contains(nil) ? nil : keys.compactMap { $0 }
    }
    static func symbol(_ scalar:Unicode.Scalar) -> UInt32 { (0x20...0x7e).contains(scalar.value) || (0xa0...0xff).contains(scalar.value) ? scalar.value : 0x0100_0000 | scalar.value }
    static func control(_ letter:Character) -> Self? { switch letter { case "\n","\r","\r\n": named["enter"]; case "\t": named["tab"]; case "\u{8}","\u{7f}": named["backspace"]; case "\u{1b}": named["escape"]; default: nil } }
    static func shifted(_ letter:Character) -> Bool { letter.isASCII && (letter.isUppercase || "~!@#$%^&*()_+{}|:\"<>?".contains(letter)) }
}
