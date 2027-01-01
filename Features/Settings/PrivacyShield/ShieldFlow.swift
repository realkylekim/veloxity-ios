import SwiftUI

/// One word of a message, or one private thing in it together with what stands there instead.
struct ShieldPiece:Identifiable,Equatable {
    var id:Int
    var text:String, instead:String?
    var kind:ShieldKind?
    /// Which finding, counted through the message.
    var mark:Int?
    /// Space that follows it.
    var gap = false, breaks = false
    /// A comma or full stop. It never begins a line.
    var clings:Bool { kind == nil && (text.first.map { ",.;:!?)]}”»%，。、！？：；」』）،؛؟".contains($0) } ?? false) }
    var rolls:Bool { kind != nil && text.contains(where:\.isNumber) }
}

/// Where the words of a message stand. Lines are broken for the longer of both versions, so that nothing jumps to
/// another line when words are exchanged. Within a line things only move aside.
struct ShieldFlow {
    struct Spot { var piece:ShieldPiece, x:CGFloat, y:CGFloat, before:CGFloat, after:CGFloat, wide:CGFloat }
    struct Line { var pieces:[(piece:ShieldPiece,before:CGFloat,after:CGFloat)] = [] }
    let font:UIFont, right:Bool, width:CGFloat, space:CGFloat, high:CGFloat
    private(set) var lines:[Line] = []
    var height:CGFloat { CGFloat(lines.count) * high }

    init(_ pieces:[ShieldPiece],font:UIFont,width:CGFloat,right:Bool) {
        self.font = font; self.right = right; self.width = width
        high = ceil(font.lineHeight * 1.28); space = Self.measure(" ",font)
        var line = Line(), x:CGFloat = 0
        for piece in pieces {
            let a = Self.measure(piece.text,font), b = piece.instead.map { Self.measure($0,font) } ?? a, w = max(a,b)
            if x > 0, x + w > width {
                var next = Line()
                if piece.clings, line.pieces.count > 1, let last = line.pieces.last, !last.piece.gap { line.pieces.removeLast(); next.pieces = [last]; x = max(last.before,last.after) } else { x = 0 }
                lines.append(line); line = next
            }
            line.pieces.append((piece,a,b)); x += w + (piece.gap ? space : 0)
            if piece.breaks { lines.append(line); line = Line(); x = 0 }
        }
        if !line.pieces.isEmpty { lines.append(line) }
    }
    static func measure(_ text:String,_ font:UIFont) -> CGFloat { ceil((text as NSString).size(withAttributes:[.font:font]).width * 2) / 2 }

    /// `changed` says for every finding how far it has been exchanged.
    /// With `steady` every word keeps the room of its longer version, so both versions lie exactly on each other.
    func spots(steady:Bool = false,_ changed:(Int)->Double) -> [Spot] {
        var all:[Spot] = []
        for (row,line) in lines.enumerated() {
            var x:CGFloat = 0
            for one in line.pieces {
                let q = one.piece.mark.map(changed) ?? 0, w = steady ? max(one.before,one.after) : one.before + (one.after - one.before) * q
                all.append(Spot(piece:one.piece,x:right ? width - x - w : x,y:CGFloat(row) * high,before:one.before,after:one.after,wide:w))
                x += w + (one.piece.gap ? space : 0)
            }
        }
        return all
    }

    /// Cuts a message into words. Scripts without spaces may break after any character.
    static func pieces(_ text:String,_ spans:[ShieldSpan]) -> [ShieldPiece] {
        var all:[ShieldPiece] = []
        func plain(_ part:String) {
            var word = ""
            func end(_ gap:Bool = false,_ breaks:Bool = false) {
                if word.isEmpty { if !all.isEmpty { if gap { all[all.count - 1].gap = true }; if breaks { all[all.count - 1].breaks = true } }; return }
                all.append(ShieldPiece(id:all.count,text:word,instead:"",gap:gap,breaks:breaks)); word = ""
            }
            for c in part {
                if c == "\n" { end(false,true) }
                else if c == " " { end(true) }
                else if c.unicodeScalars.contains(where:{ (0x2E80...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) || $0.value >= 0x20000 && $0.value < 0x30000 }) {
                    // A full stop never begins a line.
                    if "，。、！？：；」』）".contains(c) { if word.isEmpty, let last = all.indices.last, all[last].kind == nil, !all[last].gap { all[last].text.append(c) } else { word.append(c); end() } }
                    else { end(); word.append(c); if !"「『（".contains(c) { end() } }
                } else { word.append(c) }
            }
            end()
        }
        let whole = text as NSString; var at = 0
        for (i,span) in spans.sorted(by:{ $0.from.lowerBound < $1.from.lowerBound }).enumerated() where span.from.lowerBound >= at && span.from.upperBound <= whole.length {
            plain(whole.substring(with:NSRange(location:at,length:span.from.lowerBound - at)))
            all.append(ShieldPiece(id:all.count,text:span.original,instead:span.instead,kind:span.kind,mark:i)); at = span.from.upperBound
        }
        plain(whole.substring(from:at)); return all
    }
}

/// Draws the letters of one word while it comes or goes. Digits roll like those of a counter, letters loosen one after the other.
struct ShieldGlyphs:TextRenderer {
    /// 0 is not there yet, 1 is there.
    var here:Double
    var leaves = false, rolls = false
    func draw(layout:Text.Layout,in context:inout GraphicsContext) {
        if here <= 0.001 { return }
        if here >= 0.999 { for line in layout { context.draw(line) }; return }
        for line in layout {
            let slices = line.flatMap { Array($0) }, n = Double(max(1,slices.count)), box = line.typographicBounds.rect
            var calm = context
            if rolls { calm.clip(to:Path(box.insetBy(dx:-4,dy:-1))) }
            for (i,slice) in slices.enumerated() {
                let spread = 0.55, q = min(1,max(0,here * (1 + spread) - spread * Double(i) / n)), e = q * q * (3 - 2 * q)
                if e <= 0 { continue }
                var one = calm; let r = slice.typographicBounds.rect
                if rolls {
                    one.translateBy(x:0,y:box.height * (1 - e) * (leaves ? -1 : 1))
                    if e < 1 { one.addFilter(.blur(radius:1.6 * sin(.pi * e))) }
                    one.opacity = min(1,e * 1.6)
                } else {
                    let scale = 0.86 + 0.14 * e
                    one.translateBy(x:r.midX * (1 - scale),y:r.midY * (1 - scale)); one.scaleBy(x:scale,y:scale)
                    one.addFilter(.blur(radius:(1 - e) * 7)); one.opacity = e * e
                }
                one.draw(slice)
            }
        }
    }
}

/// A word at its place, with what is laid over it when it was recognised.
struct ShieldWordView:View,Equatable {
    let spot:ShieldFlow.Spot, font:UIFont, high:CGFloat
    /// How far it has appeared, been recognised and been exchanged.
    var here:Double, seen:Double, changed:Double
    var colour:Color = SheetKit.ink
    static func == (a:Self,b:Self) -> Bool { a.spot.x == b.spot.x && a.spot.y == b.spot.y && a.spot.piece == b.spot.piece && a.here == b.here && a.seen == b.seen && a.changed == b.changed && a.high == b.high && a.spot.wide == b.spot.wide && a.colour == b.colour }
    var body:some View {
        ZStack(alignment:.leading) {
            if seen > 0 {
                // Drawn from the side where reading begins. It carries no outline: only the paper below it takes on colour.
                RoundedRectangle(cornerRadius:high * 0.24,style:.continuous).fill(SheetKit.tint.opacity(0.15 * min(1,seen * 1.4)))
                    .frame(width:(spot.wide + 8) * seen,height:high * 0.92).offset(x:-4)
            }
            if changed < 1 { word(spot.piece.text,here * (1 - changed),true) }
            if changed > 0, let instead = spot.piece.instead { word(instead,here * changed,false) }
        }.frame(width:spot.wide,height:high,alignment:.leading)
    }
    private func word(_ text:String,_ phase:Double,_ first:Bool) -> some View {
        Text(verbatim:text).font(Font(font as CTFont)).foregroundStyle(spot.piece.kind == nil ? colour : seen > 0.5 ? SheetKit.tint : colour).lineLimit(1).fixedSize()
            .textRenderer(ShieldGlyphs(here:phase,leaves:first && changed > 0,rolls:spot.piece.rolls && changed > 0))
    }
}
