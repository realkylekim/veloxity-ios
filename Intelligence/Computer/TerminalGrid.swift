import Foundation

/// What a terminal shows: the letters a program drew, with their colours, and the lines that went by. It understands the
/// sequences that xterm-256color programs send, so editors, pagers and monitors look the way they should.
struct TerminalGrid:Sendable {
    /// 0...255 as in xterm, or a colour of its own with the high bit set. -1 is the usual one.
    struct Style:Equatable,Sendable { var ink:Int32 = -1, paper:Int32 = -1; var bold = false, faint = false, italic = false, under = false, turned = false, hidden = false, struck = false }
    /// A wide letter takes two cells. The second one is empty.
    struct Cell:Equatable,Sendable { var letter:Character = " ", style = Style(), wide = false, tail = false }
    typealias Row = [Cell]

    private(set) var rows:Int, columns:Int
    private(set) var screen:[Row]
    private(set) var past:[Row] = []
    /// Lines that were dropped from the start of `past`.
    private(set) var forgotten = 0
    private(set) var x = 0, y = 0, shows = true, title = ""
    /// Programs that take the whole screen use a second one, which leaves nothing behind.
    private(set) var apart = false
    private(set) var arrowsApplication = false, bracketed = false
    /// What the terminal has to answer to the program.
    private(set) var answers = Data()
    private var style = Style(), top = 0, bottom:Int, saved = (x:0,y:0,style:Style()), other:(screen:[Row],x:Int,y:Int)?
    private var wraps = true, pending = false, inserts = false, origin = false, lines = false, last:Character = " "
    private var bytes = [UInt8](), state = State.text, code = "", tail = ""
    private enum State { case text, escape, control, words, wordsEscape, set }
    static let most = 2000

    init(rows:Int = 24,columns:Int = 80) {
        self.rows = max(2,rows); self.columns = max(2,columns); bottom = self.rows - 1
        screen = Array(repeating:Array(repeating:Cell(),count:self.columns),count:self.rows)
    }
    mutating func takeAnswers() -> Data { defer { answers = Data() }; return answers }

    mutating func resize(rows new:Int,columns wide:Int) {
        let new = max(2,new), wide = max(2,wide)
        guard new != rows || wide != columns else { return }
        func fit(_ row:Row) -> Row { row.count >= wide ? Array(row.prefix(wide)) : row + Array(repeating:Cell(),count:wide - row.count) }
        screen = screen.map(fit)
        if new < screen.count {
            // Lines above the cursor go into the past, empty ones below it just go.
            while screen.count > new, screen.count - 1 > y, screen.last!.allSatisfy({ $0 == Cell() }) { screen.removeLast() }
            while screen.count > new { let line = screen.removeFirst(); if !apart { keep(line) }; y = max(0,y - 1) }
        } else {
            while screen.count < new, !apart, !past.isEmpty { screen.insert(fit(past.removeLast()),at:0); y += 1 }
            while screen.count < new { screen.append(Array(repeating:Cell(),count:wide)) }
        }
        rows = new; columns = wide; top = 0; bottom = new - 1; x = min(x,wide - 1); y = min(y,new - 1); pending = false
        if var under = other {
            under.screen = under.screen.map(fit)
            while under.screen.count > new { under.screen.removeFirst() }
            while under.screen.count < new { under.screen.append(Array(repeating:Cell(),count:wide)) }
            other = (under.screen,min(under.x,wide - 1),min(under.y,new - 1))
        }
    }

    mutating func feed(_ data:Data) {
        for byte in data { step(byte) }
    }
    /// The words on screen, without empty ends.
    var text:String { Self.words(screen) }
    /// The last lines that went by, and the screen.
    func text(last count:Int) -> String { Self.words(Array((past + screen).suffix(count))) }
    private static func words(_ rows:[Row]) -> String {
        var all = rows.map { row in String(row.filter { !$0.tail }.map(\.letter)).replacingOccurrences(of:#"\s+$"#,with:"",options:.regularExpression) }
        while all.last?.isEmpty == true { all.removeLast() }
        return all.joined(separator:"\n")
    }

    // MARK: Reading

    private mutating func step(_ byte:UInt8) {
        switch state {
        case .text:
            if byte >= 0x80 { gather(byte); return }
            if !bytes.isEmpty { bytes = []; put("\u{fffd}") }
            if byte == 0x1b { state = .escape; code = ""; tail = "" } else if byte < 0x20 || byte == 0x7f { control(byte) } else { put(Character(UnicodeScalar(byte))) }
        case .escape:
            switch byte {
            case 0x5b: state = .control; code = ""
            case 0x5d,0x50,0x58,0x5e,0x5f: state = .words; code = byte == 0x5d ? "" : "\u{0}"
            case 0x28,0x29,0x2a,0x2b,0x23,0x25,0x20: state = .set; code = String(UnicodeScalar(byte))
            default: state = .text; escape(byte)
            }
        case .set:
            state = .text
            if code == "(" { lines = byte == 0x30 }
        case .control:
            if byte >= 0x40, byte <= 0x7e { state = .text; run(UnicodeScalar(byte)) }
            else if byte == 0x1b { state = .escape }
            else if byte < 0x20 { control(byte) }
            else if code.count < 128 { code.append(Character(UnicodeScalar(byte))) }
        case .words:
            if byte == 0x07 { state = .text; told() } else if byte == 0x1b { state = .wordsEscape } else if code.utf8.count < 2000 { if byte < 0x80 { code.append(Character(UnicodeScalar(byte))) } else { bytes.append(byte); if let text = String(bytes:bytes,encoding:.utf8) { code += text; bytes = [] } else if bytes.count > 4 { bytes = [] } } }
        case .wordsEscape:
            bytes = []
            if byte == 0x5c { state = .text; told() } else { state = .escape; step(byte) }
        }
    }
    private mutating func gather(_ byte:UInt8) {
        if byte & 0xc0 == 0xc0, !bytes.isEmpty { bytes = []; put("\u{fffd}") }
        bytes.append(byte)
        let first = bytes[0], need = first >= 0xf0 ? 4 : first >= 0xe0 ? 3 : first >= 0xc0 ? 2 : 1
        guard bytes.count >= need else { return }
        let text = String(decoding:bytes,as:UTF8.self)
        bytes = []
        for scalar in text.unicodeScalars { add(scalar) }
    }
    private mutating func told() {
        guard let cut = code.firstIndex(of:";"), let kind = Int(code[..<cut]), kind == 0 || kind == 2 else { return }
        title = String(code[code.index(after:cut)...].prefix(120))
    }

    // MARK: Writing

    private mutating func add(_ scalar:Unicode.Scalar) {
        // Marks and joiners belong to the letter before.
        if scalar.properties.isGraphemeExtend || scalar.value == 0x200d || (0x1f3fb...0x1f3ff).contains(scalar.value) || joins {
            let at = pending ? x : max(0,x - 1), place = screen[y][at].tail ? max(0,at - 1) : at
            var merged = String(screen[y][place].letter); merged.unicodeScalars.append(scalar)
            if merged.count == 1 { screen[y][place].letter = Character(merged); return }
        }
        put(Character(scalar))
    }
    private var joins:Bool { let at = pending ? x : max(0,x - 1), place = screen[y][at].tail ? max(0,at - 1) : at; return screen[y][place].letter.unicodeScalars.last?.value == 0x200d }
    static func wide(_ letter:Character) -> Bool {
        guard let v = letter.unicodeScalars.first?.value, v >= 0x1100 else { return false }
        return v <= 0x115f || (0x2e80...0x303e).contains(v) || (0x3041...0x33ff).contains(v) || (0x3400...0x4dbf).contains(v) || (0x4e00...0x9fff).contains(v) || (0xa000...0xa4cf).contains(v) || (0xac00...0xd7a3).contains(v) || (0xf900...0xfaff).contains(v) || (0xfe30...0xfe6f).contains(v) || (0xff00...0xff60).contains(v) || (0xffe0...0xffe6).contains(v) || (0x1f300...0x1f64f).contains(v) || (0x1f680...0x1f6ff).contains(v) || (0x1f900...0x1faff).contains(v) || (0x20000...0x3fffd).contains(v)
    }
    private static let drawn:[Character:Character] = ["j":"┘","k":"┐","l":"┌","m":"└","n":"┼","q":"─","t":"├","u":"┤","v":"┴","w":"┬","x":"│","a":"▒","`":"◆","f":"°","g":"±","~":"·","o":"⎺","s":"⎽","0":"█","y":"≤","z":"≥"]
    private mutating func put(_ letter:Character) {
        let letter = lines ? Self.drawn[letter] ?? letter : letter, wide = Self.wide(letter), need = wide ? 2 : 1
        last = letter
        if pending || x + need > columns { if wraps { x = 0; down() } else { x = columns - need }; pending = false }
        if inserts { screen[y].insert(contentsOf:Array(repeating:Cell(style:blank),count:need),at:x); screen[y].removeLast(need) }
        part(x)
        if wide { part(x + 1) }
        screen[y][x] = Cell(letter:letter,style:style,wide:wide)
        if wide { screen[y][x + 1] = Cell(style:style,tail:true) }
        x += need
        if x >= columns { x = columns - 1; pending = true }
    }
    /// Half of a wide letter cannot stay when the other half is written over.
    private mutating func part(_ at:Int) {
        if screen[y][at].tail, at > 0 { screen[y][at - 1] = Cell(style:screen[y][at - 1].style) }
        if screen[y][at].wide, at + 1 < columns { screen[y][at + 1] = Cell(style:screen[y][at + 1].style) }
    }
    /// Erased places keep the paper of the moment.
    private var blank:Style { Style(paper:style.paper) }
    private var empty:Row { Array(repeating:Cell(style:blank),count:columns) }
    private mutating func keep(_ row:Row) { past.append(row); if past.count > Self.most + 200 { past.removeFirst(200); forgotten += 200 } }
    private mutating func up(_ count:Int = 1) {
        for _ in 0..<min(count,bottom - top + 1) {
            let line = screen.remove(at:top)
            if top == 0, !apart { keep(line) }
            screen.insert(empty,at:bottom)
        }
    }
    private mutating func back(_ count:Int = 1) { for _ in 0..<min(count,bottom - top + 1) { screen.remove(at:bottom); screen.insert(empty,at:top) } }
    private mutating func down() { if y == bottom { up() } else if y < rows - 1 { y += 1 } }
    private mutating func control(_ byte:UInt8) {
        switch byte {
        case 8: if pending { pending = false } else { x = max(0,x - 1) }
        case 9: x = min(columns - 1,(x / 8 + 1) * 8)
        case 10,11,12: pending = false; down()
        case 13: x = 0; pending = false
        case 14: lines = true
        case 15: lines = false
        default: break
        }
    }
    private mutating func escape(_ byte:UInt8) {
        switch byte {
        case 0x37: saved = (x,y,style)
        case 0x38: (x,y,style) = (min(saved.x,columns - 1),min(saved.y,rows - 1),saved.style); pending = false
        case 0x44: down()
        case 0x45: x = 0; down()
        case 0x4d: if y == top { back() } else { y = max(0,y - 1) }
        case 0x63: let kept = past, lost = forgotten; self = Self(rows:rows,columns:columns); past = kept; forgotten = lost
        default: break
        }
    }
    private mutating func erase(_ row:Int,_ range:Range<Int>) { for at in range where at < columns { screen[row][at] = Cell(style:blank) } }
    private mutating func run(_ end:Unicode.Scalar) {
        let mark = code.first.flatMap { "?>=!".contains($0) ? $0 : nil }, body = mark == nil ? code : String(code.dropFirst())
        let plain = body.filter { $0.isNumber || $0 == ";" || $0 == ":" }
        let numbers = plain.split(separator:";",omittingEmptySubsequences:false).map { Int($0.split(separator:":").first ?? "") ?? 0 }
        func n(_ at:Int,_ usual:Int = 1) -> Int { numbers.indices.contains(at) && numbers[at] > 0 ? min(numbers[at],9999) : usual }
        if mark == "?" { if end == "h" || end == "l" { for number in numbers { mode(number,end == "h") } }; if end == "n", n(0) == 6 { answers += Data("\u{1b}[?\(y + 1);\(x + 1)R".utf8) }; return }
        if mark == ">" { if end == "c" { answers += Data("\u{1b}[>0;276;0c".utf8) }; return }
        guard mark == nil, !body.contains(where:{ $0 == "$" || $0 == "\"" || $0 == "'" || $0 == " " }) else { return }
        if end != "m" { pending = false }
        let floor = origin ? top : 0
        switch end {
        case "A": y = max(y >= top ? top : 0,y - n(0))
        case "B","e": y = min(y <= bottom ? bottom : rows - 1,y + n(0))
        case "C","a": x = min(columns - 1,x + n(0))
        case "D": x = max(0,x - n(0))
        case "E": x = 0; y = min(rows - 1,y + n(0))
        case "F": x = 0; y = max(0,y - n(0))
        case "G","`": x = min(columns,n(0)) - 1
        case "H","f": y = min(rows - 1,floor + n(0) - 1); x = min(columns,n(1)) - 1
        case "d": y = min(rows - 1,floor + n(0) - 1)
        case "J":
            switch n(0,0) {
            case 0: erase(y,x..<columns); for row in (y + 1)..<max(y + 1,rows) { screen[row] = empty }
            case 1: erase(y,0..<(x + 1)); for row in 0..<y { screen[row] = empty }
            case 3: forgotten += past.count; past = []
            default:
                // Cleared, not lost: what was there can still be scrolled to.
                if !apart { var full = screen; while full.last?.allSatisfy({ $0.letter == " " }) == true { full.removeLast() }; for row in full { keep(row) } }
                for row in 0..<rows { screen[row] = empty }
            }
        case "K": switch n(0,0) { case 0: erase(y,x..<columns); case 1: erase(y,0..<(x + 1)); default: erase(y,0..<columns) }
        case "L": if y >= top, y <= bottom { for _ in 0..<min(n(0),bottom - y + 1) { screen.remove(at:bottom); screen.insert(empty,at:y) } }
        case "M": if y >= top, y <= bottom { for _ in 0..<min(n(0),bottom - y + 1) { screen.remove(at:y); screen.insert(empty,at:bottom) } }
        case "P": let count = min(n(0),columns - x); screen[y].removeSubrange(x..<(x + count)); screen[y] += Array(repeating:Cell(style:blank),count:count)
        case "@": let count = min(n(0),columns - x); screen[y].insert(contentsOf:Array(repeating:Cell(style:blank),count:count),at:x); screen[y].removeLast(count)
        case "X": erase(y,x..<min(columns,x + n(0)))
        case "S": up(n(0))
        case "T": back(n(0))
        case "b": let letter = last; for _ in 0..<min(n(0),columns * rows) { put(letter) }
        case "r": top = min(n(0),rows) - 1; bottom = min(n(1,rows),rows) - 1; if top >= bottom { top = 0; bottom = rows - 1 }; x = 0; y = origin ? top : 0
        case "s": saved = (x,y,style)
        case "u": (x,y,style) = (min(saved.x,columns - 1),min(saved.y,rows - 1),saved.style)
        case "h","l": if numbers.contains(4) { inserts = end == "h" }
        case "n": if n(0) == 6 { answers += Data("\u{1b}[\(y + 1);\(x + 1)R".utf8) } else if n(0) == 5 { answers += Data("\u{1b}[0n".utf8) }
        case "c": answers += Data("\u{1b}[?62;22c".utf8)
        case "m": paint(plain)
        default: break
        }
    }
    private mutating func mode(_ number:Int,_ on:Bool) {
        switch number {
        case 1: arrowsApplication = on
        case 6: origin = on; x = 0; y = on ? top : 0
        case 7: wraps = on
        case 25: shows = on
        case 2004: bracketed = on
        case 47,1047,1049:
            guard on != apart else { return }
            if on { other = (screen,x,y); if number == 1049 { saved = (x,y,style) }; screen = Array(repeating:Array(repeating:Cell(),count:columns),count:rows); apart = true }
            else { if let under = other { screen = under.screen; x = under.x; y = under.y }; other = nil; apart = false; if number == 1049 { style = saved.style } }
            top = 0; bottom = rows - 1; pending = false
        default: break
        }
    }
    private mutating func paint(_ text:String) {
        // Both 38;2;r;g;b and 38:2::r:g:b are in use.
        var parts = text.split(separator:";",omittingEmptySubsequences:false).flatMap { part -> [Int] in
            let inner = part.split(separator:":",omittingEmptySubsequences:false).map { Int($0) ?? 0 }
            return inner.count == 6 && inner[1] == 2 ? [inner[0],2,inner[3],inner[4],inner[5]] : inner.isEmpty ? [0] : inner
        }[...]
        if parts.isEmpty { parts = [0] }
        while let code = parts.popFirst() {
            switch code {
            case 0: style = Style()
            case 1: style.bold = true
            case 2: style.faint = true
            case 3: style.italic = true
            case 4: style.under = true
            case 7: style.turned = true
            case 8: style.hidden = true
            case 9: style.struck = true
            case 21,22: style.bold = false; style.faint = false
            case 23: style.italic = false
            case 24: style.under = false
            case 27: style.turned = false
            case 28: style.hidden = false
            case 29: style.struck = false
            case 30...37: style.ink = Int32(code - 30)
            case 39: style.ink = -1
            case 40...47: style.paper = Int32(code - 40)
            case 49: style.paper = -1
            case 90...97: style.ink = Int32(code - 82)
            case 100...107: style.paper = Int32(code - 92)
            case 38,48:
                var colour:Int32?
                if parts.first == 5, parts.count >= 2 { parts.removeFirst(); colour = Int32(max(0,min(255,parts.removeFirst()))) }
                else if parts.first == 2, parts.count >= 4 { parts.removeFirst(); let rgb = parts.prefix(3).map { Int32(max(0,min(255,$0))) }; parts.removeFirst(3); colour = 0x0100_0000 | rgb[0] << 16 | rgb[1] << 8 | rgb[2] }
                if let colour { if code == 38 { style.ink = colour } else { style.paper = colour } }
            default: break
            }
        }
    }
    /// Red, green and blue of a colour number.
    static func rgb(_ colour:Int32) -> (UInt8,UInt8,UInt8)? {
        if colour < 0 { return nil }
        if colour >= 0x0100_0000 { return (UInt8(colour >> 16 & 255),UInt8(colour >> 8 & 255),UInt8(colour & 255)) }
        let base:[(UInt8,UInt8,UInt8)] = [(46,52,64),(222,80,84),(96,180,92),(214,168,62),(86,140,226),(178,110,206),(66,176,188),(208,212,218),(110,118,132),(240,112,112),(130,208,118),(236,196,96),(122,170,244),(206,144,232),(104,206,214),(244,246,248)]
        if colour < 16 { return base[Int(colour)] }
        if colour >= 232 { let grey = UInt8(8 + (colour - 232) * 10); return (grey,grey,grey) }
        func level(_ n:Int32) -> UInt8 { n == 0 ? 0 : UInt8(55 + n * 40) }
        let n = colour - 16
        return (level(n / 36),level(n / 6 % 6),level(n % 6))
    }
}
