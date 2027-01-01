// Draws every icon of Veloxity as a symbol set: swiftc -O draw.swift -o draw && ./draw icons.txt <Icons.xcassets> <names…|@file>
import AppKit

let words = CommandLine.arguments
struct Op { let kind:Character; let text:String }
var icons:[String:[Op]] = [:]
for line in try! String(contentsOfFile:words[1],encoding:.utf8).split(separator:"\n") where !line.hasPrefix("#") {
    guard let cut = line.range(of:" = ") else { continue }
    icons[String(line[..<cut.lowerBound])] = line[cut.upperBound...].components(separatedBy:" | ").map { let part = $0.trimmingCharacters(in:.whitespaces); return Op(kind:part.first!,text:String(part.dropFirst(2))) }
}

// MARK: Paths

func path(_ text:String) -> CGPath {
    let out = CGMutablePath(); let c = Array(text.utf8); var i = 0, now = CGPoint.zero, begin = CGPoint.zero, last:CGPoint? = nil, order:UInt8 = 0, before:UInt8 = 0
    func skip() { while i < c.count, c[i] == 32 || c[i] == 44 || c[i] == 9 { i += 1 } }
    func num() -> CGFloat {
        skip(); let from = i; var dot = false
        if c[i] == 45 || c[i] == 43 { i += 1 }
        while i < c.count { let k = c[i]; if (48...57).contains(k) { i += 1 } else if k == 46, !dot { dot = true; i += 1 } else if k == 101 { i += 1; if c[i] == 45 { i += 1 } } else { break } }
        guard let n = Double(String(decoding:c[from..<i],as:UTF8.self)) else { fatalError("bad path: \(text) at \(from)") }
        return n
    }
    func flag() -> Bool { skip(); defer { i += 1 }; return c[i] == 49 }
    func at(_ low:Bool) -> CGPoint { let x = num(), y = num(); return low ? CGPoint(x:now.x+x,y:now.y+y) : CGPoint(x:x,y:y) }
    while true {
        skip(); guard i < c.count else { break }
        if (65...90).contains(c[i]) || (97...122).contains(c[i]) { order = c[i]; i += 1 } else if order == 77 { order = 76 } else if order == 109 { order = 108 }
        let low = order >= 97, big = Character(UnicodeScalar(low ? order-32 : order)); var hold:CGPoint? = nil
        switch big {
        case "M": now = at(low); begin = now; out.move(to:now)
        case "L": now = at(low); out.addLine(to:now)
        case "H": let x = num(); now.x = low ? now.x+x : x; out.addLine(to:now)
        case "V": let y = num(); now.y = low ? now.y+y : y; out.addLine(to:now)
        case "C": let a = at(low), b = at(low), p = at(low); out.addCurve(to:p,control1:a,control2:b); hold = b; now = p
        case "S": let a = (before == 67 || before == 83) && last != nil ? CGPoint(x:2*now.x-last!.x,y:2*now.y-last!.y) : now; let b = at(low), p = at(low); out.addCurve(to:p,control1:a,control2:b); hold = b; now = p
        case "Q": let a = at(low), p = at(low); out.addQuadCurve(to:p,control:a); hold = a; now = p
        case "T": let a = (before == 81 || before == 84) && last != nil ? CGPoint(x:2*now.x-last!.x,y:2*now.y-last!.y) : now; let p = at(low); out.addQuadCurve(to:p,control:a); hold = a; now = p
        case "Z": out.closeSubpath(); now = begin
        case "O": let p = at(false), r = num(); out.addEllipse(in:CGRect(x:p.x-r,y:p.y-r,width:2*r,height:2*r))
        case "E": let p = at(false), x = num(), y = num(); out.addEllipse(in:CGRect(x:p.x-x,y:p.y-y,width:2*x,height:2*y))
        case "R": let p = at(false), w = num(), h = num(), r = num(); out.addRoundedRect(in:CGRect(x:p.x,y:p.y,width:w,height:h),cornerWidth:min(r,w/2,h/2),cornerHeight:min(r,w/2,h/2))
        case "A":
            var rx = abs(num()), ry = abs(num()); let turn = num() * .pi/180, large = flag(), sweep = flag(), p = at(low)
            let dx = (now.x-p.x)/2, dy = (now.y-p.y)/2, x = cos(turn)*dx+sin(turn)*dy, y = -sin(turn)*dx+cos(turn)*dy
            let grow = x*x/(rx*rx)+y*y/(ry*ry); if grow > 1 { rx *= sqrt(grow); ry *= sqrt(grow) }
            let k = (large == sweep ? -1 : 1) * sqrt(max(0,(rx*rx*ry*ry-rx*rx*y*y-ry*ry*x*x)/(rx*rx*y*y+ry*ry*x*x)))
            let ox = k*rx*y/ry, oy = -k*ry*x/rx, cx = cos(turn)*ox-sin(turn)*oy+(now.x+p.x)/2, cy = sin(turn)*ox+cos(turn)*oy+(now.y+p.y)/2
            let a = atan2((y-oy)/ry,(x-ox)/rx); var d = atan2((-y-oy)/ry,(-x-ox)/rx)-a
            if sweep, d < 0 { d += 2 * .pi } else if !sweep, d > 0 { d -= 2 * .pi }
            out.addRelativeArc(center:.zero,radius:1,startAngle:a,delta:d,transform:CGAffineTransform(translationX:cx,y:cy).rotated(by:turn).scaledBy(x:rx,y:ry)); now = p
        default: fatalError("unknown letter \(big) in \(text)")
        }
        last = hold; before = low ? order-32 : order
        if big == "Z" { order = 0 }
    }
    return out
}
func ops(_ name:String) -> [Op]? {
    if let own = icons[name] { return own }
    func base(_ end:String) -> String? { name.hasSuffix(end) ? String(name.dropLast(end.count)) : nil }
    if let inner = base(".circle.fill"), ops(inner) != nil { return [Op(kind:"f",text:"O12 12 9.9"),Op(kind:"k",text:"\(inner) .6 4.8 4.8")] }
    if let inner = base(".square.fill"), ops(inner) != nil { return [Op(kind:"f",text:"R3 3 18 18 4.4"),Op(kind:"k",text:"\(inner) .6 4.8 4.8")] }
    if let inner = base(".circle"), ops(inner) != nil { return [Op(kind:"s",text:"O12 12 9"),Op(kind:"u",text:"\(inner) .56 5.28 5.28")] }
    if let inner = base(".square"), ops(inner) != nil { return [Op(kind:"s",text:"R4 4 16 16 3.6"),Op(kind:"u",text:"\(inner) .56 5.28 5.28")] }
    if let inner = base(".slash.fill"), ops(inner+".fill") != nil { return [Op(kind:"u",text:"\(inner).fill 1 0 0"),Op(kind:"c",text:"M4.6 3.4L20.6 19.4"),Op(kind:"s",text:"M3.6 3.6L20.4 20.4")] }
    if let inner = base(".slash"), ops(inner) != nil { return [Op(kind:"u",text:"\(inner) 1 0 0"),Op(kind:"c",text:"M4.9 3.1L20.9 19.1"),Op(kind:"s",text:"M3.6 3.6L20.4 20.4")] }
    if let inner = base(".fill"), var all = ops(inner).map(plain), all[0].kind == "s" {
        // The first closed line becomes the shape. What was drawn inside it is left open.
        let first = all.removeFirst(), pieces = split(first.text)
        return [Op(kind:"b",text:pieces[0])] + (pieces.count > 1 ? [Op(kind:"c",text:pieces[1...].joined())] : []) + all.map { Op(kind:$0.kind == "s" ? "c" : $0.kind == "f" ? "x" : $0.kind,text:$0.text) }
    }
    return nil
}
/// Another icon at full size, written out.
func plain(_ list:[Op]) -> [Op] {
    list.flatMap { op -> [Op] in
        guard op.kind == "u", op.text.hasSuffix(" 1 0 0"), let inner = ops(String(op.text.dropLast(6))) else { return [op] }
        return plain(inner)
    }
}
func split(_ text:String) -> [String] {
    var out:[String] = []
    for one in text { if out.isEmpty || "MOER".contains(one) { out.append("") }; out[out.count-1].append(one) }
    return out
}
func shape(_ list:[Op],_ width:CGFloat,_ move:CGAffineTransform = .identity) -> CGPath {
    var all:CGPath = CGMutablePath()
    func moved(_ p:CGPath) -> CGPath { var t = move; return p.copy(using:&t)! }
    func line(_ p:CGPath,_ w:CGFloat) -> CGPath { p.copy(strokingWithWidth:w,lineCap:.round,lineJoin:.round,miterLimit:4).normalized(using:.winding) }
    for op in list {
        switch op.kind {
        case "s": for piece in split(op.text) { all = all.union(line(moved(path(piece)),width),using:.winding) }
        case "t": all = all.union(line(moved(path(op.text)),0.8),using:.winding)
        case "f": all = all.union(moved(path(op.text)).normalized(using:.evenOdd),using:.winding)
        case "b": let p = moved(path(op.text)); all = all.union(p.normalized(using:.winding),using:.winding).union(line(p,width),using:.winding)
        case "c": for piece in split(op.text) { all = all.subtracting(line(moved(path(piece)),width),using:.winding) }
        case "x": all = all.subtracting(moved(path(op.text)),using:.winding)
        case "u","k":
            let p = op.text.split(separator:" ").map(String.init), k = Double(p[1])!, t = CGAffineTransform(a:k,b:0,c:0,d:k,tx:Double(p[2])!,ty:Double(p[3])!).concatenating(move)
            guard let inner = ops(p[0]) else { fatalError("no icon \(p[0])") }
            let part = shape(inner,k < 0.7 ? width*0.9 : width,t)
            all = op.kind == "u" ? all.union(part,using:.winding) : all.subtracting(part,using:.winding)
        default: fatalError("unknown \(op.kind)")
        }
    }
    return all
}
func svg(_ p:CGPath) -> String {
    var d = ""; func n(_ v:CGFloat) -> String { { var t = String(format:"%.2f",v); while t.hasSuffix("0") { t.removeLast() }; if t.hasSuffix(".") { t.removeLast() }; return t }() }
    p.applyWithBlock { e in let q = e.pointee.points
        switch e.pointee.type {
        case .moveToPoint: d += "M\(n(q[0].x)) \(n(q[0].y))"
        case .addLineToPoint: d += "L\(n(q[0].x)) \(n(q[0].y))"
        case .addQuadCurveToPoint: d += "Q\(n(q[0].x)) \(n(q[0].y)) \(n(q[1].x)) \(n(q[1].y))"
        case .addCurveToPoint: d += "C\(n(q[0].x)) \(n(q[0].y)) \(n(q[1].x)) \(n(q[1].y)) \(n(q[2].x)) \(n(q[2].y))"
        case .closeSubpath: d += "Z"
        @unknown default: break
        } }
    return d
}

// MARK: The symbol template

let weights:[(String,CGFloat)] = [("Ultralight",0.55),("Thin",0.85),("Light",1.3),("Regular",1.72),("Medium",2.0),("Semibold",2.3),("Bold",2.6),("Heavy",2.95),("Black",3.3)]
let sizes:[(String,CGFloat,CGFloat,CGFloat)] = [("S",3.95,696,1.07),("M",5,1126,1),("L",6.4,1556,0.94)]
func symbol(_ list:[Op]) -> String {
    var guides = "", drawings = ""
    for (size,scale,base,thick) in sizes {
        guides += "<g id=\"H-reference-\(size)\"/><line id=\"Baseline-\(size)\" style=\"fill:none;stroke:#27AAE1;opacity:1;stroke-width:0.5;\" x1=\"263\" x2=\"3036\" y1=\"\(base)\" y2=\"\(base)\"/><line id=\"Capline-\(size)\" style=\"fill:none;stroke:#27AAE1;opacity:1;stroke-width:0.5;\" x1=\"263\" x2=\"3036\" y1=\"\(base-70.459)\" y2=\"\(base-70.459)\"/>\n"
        for (index,(weight,width)) in weights.enumerated() {
            let drawn = shape(list,width*thick), box = drawn.isEmpty ? CGRect(x:0,y:0,width:24,height:24) : drawn.boundingBoxOfPath
            var fit = CGAffineTransform(a:scale,b:0,c:0,d:scale,tx:-box.minX*scale,ty:-12*scale-35.23)
            // Icons that fill the grid are all as wide as each other, so they stand in line under one another.
            let left = 400 + CGFloat(index)*300, side = box.width < 13 ? scale*0.9 : max(scale*0.4,(22.4-box.width)/2*scale)
            drawings += "<g id=\"\(weight)-\(size)\" transform=\"matrix(1 0 0 1 \(left) \(base))\"><path d=\"\(svg(drawn.copy(using:&fit)!))\"/></g>\n"
            for (name,x) in [("left",left-side),("right",left+box.width*scale+side)] {
                guides += "<line id=\"\(name)-margin-\(weight)-\(size)\" style=\"fill:none;stroke:#00AEEF;stroke-width:0.5;opacity:1.0;\" x1=\"\(x)\" x2=\"\(x)\" y1=\"\(base-95.2)\" y2=\"\(base+24.1)\"/>\n"
            }
        }
    }
    return """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">
    <svg version="1.1" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="3300" height="2200">
    <g id="Notes"><rect height="2200" id="artboard" style="fill:white;opacity:1" width="3300" x="0" y="0"/><text id="template-version" style="stroke:none;fill:black;font-family:sans-serif;font-size:13;text-anchor:end;" transform="matrix(1 0 0 1 3036 1933)">Template v.3.0</text></g>
    <g id="Guides">
    \(guides)</g>
    <g id="Symbols">
    \(drawings)</g>
    </svg>
    """
}

let folder = URL(filePath:words[2]), files = FileManager.default
var names:[String] = words.dropFirst(3).flatMap { $0.hasPrefix("@") ? try! String(contentsOfFile:String($0.dropFirst()),encoding:.utf8).split(whereSeparator:\.isWhitespace).map(String.init) : [$0] }
let missing = names.filter { ops($0) == nil }
if !missing.isEmpty { print("not drawn:",missing.joined(separator:" ")) }
names.removeAll { missing.contains($0) }
if words[2].hasSuffix(".png") {
    // One sheet, to look at.
    let across = 16, cell = 72.0, down = (names.count+across-1)/across
    let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(cell)*across,pixelsHigh:Int(cell)*down,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:rep); let g = NSGraphicsContext.current!.cgContext
    g.setFillColor(.white); g.fill(CGRect(x:0,y:0,width:rep.pixelsWide,height:rep.pixelsHigh)); g.setFillColor(.black)
    for (i,name) in names.enumerated() {
        let x = Double(i%across)*cell, y = Double(rep.pixelsHigh) - Double(i/across)*cell
        g.saveGState(); g.translateBy(x:x+13,y:y-6); g.scaleBy(x:1.9,y:-1.9); g.addPath(shape(ops(name)!,1.75)); g.fillPath(); g.restoreGState()
        (name as NSString).draw(in:CGRect(x:x+1,y:y-cell+1,width:cell-2,height:18),withAttributes:[.font:NSFont.systemFont(ofSize:7)])
    }
    try! rep.representation(using:.png,properties:[:])!.write(to:folder)
} else {
    DispatchQueue.concurrentPerform(iterations:names.count) { i in
        let place = folder.appending(path:"vx.\(names[i]).symbolset"); try! files.createDirectory(at:place,withIntermediateDirectories:true)
        try! symbol(ops(names[i])!).write(to:place.appending(path:"symbol.svg"),atomically:true,encoding:.utf8)
        let turns = [".forward",".backward",".leading"].contains { names[i].contains($0) } || ["list.","text.align","text.justify","text.quote","return","rectangle.portrait.and.arrow.right","logout","chart.xyaxis","line.3.horizontal.decrease"].contains { names[i].hasPrefix($0) }
        try! "{\"info\":{\"author\":\"xcode\",\"version\":1},\"symbols\":[{\"filename\":\"symbol.svg\",\"idiom\":\"universal\"\(turns ? ",\"language-direction\":\"left-to-right\"" : "")}]}\n".write(to:place.appending(path:"Contents.json"),atomically:true,encoding:.utf8)
    }
}
print(names.count,"drawn")
