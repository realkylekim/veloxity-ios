import SwiftUI
import UIKit

/// One family of drawings for empty pages and tools: a cut-paper shape in the
/// house colour with a loose ink drawing over it.
final class InkSketch:UIView {
    enum Kind:CaseIterable { case chats, archive, trash, models, download, updates, image, research, search, study, skills, plug, page
        case clock, phone, journal, meal, chart, star, people, tasks, drive, keyboard, offline }
    private let kind:Kind

    init(_ kind:Kind,side:CGFloat) {
        self.kind = kind
        super.init(frame:CGRect(x:0,y:0,width:side,height:side))
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        contentMode = .redraw
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant:side),heightAnchor.constraint(equalToConstant:side)])
        registerForTraitChanges([UITraitUserInterfaceStyle.self,TideTheme.AccentTrait.self]) { (view:InkSketch,_:UITraitCollection) in view.setNeedsDisplay() }
    }
    required init?(coder:NSCoder) { fatalError() }

    static func kind(for symbol:String) -> Kind? {
        func has(_ parts:String...) -> Bool { parts.contains { symbol.contains($0) } }
        if has("bubble") { return .chats }
        if has("icloud.slash","wifi.slash") { return .offline }
        if has("magnifyingglass") { return .search }
        if has("archivebox") { return .archive }
        if has("trash") { return .trash }
        if has("star","heart","pin") { return .star }
        if has("clock","calendar","timer","bell") { return .clock }
        if has("phone") { return .phone }
        if has("externaldrive","internaldrive","icloud") { return .drive }
        if has("fork.knife","cup","drop") { return .meal }
        if has("chart","waveform.path","figure") { return .chart }
        if has("person") { return .people }
        if has("checklist","list.bullet") { return .tasks }
        if has("photo","camera") { return .image }
        if has("journal","book","note") { return .journal }
        if has("keyboard") { return .keyboard }
        if has("puzzlepiece","link","wifi") { return .plug }
        if has("doc","folder","tray","square.and.arrow") { return .page }
        return symbol == "bot" ? .chats : nil
    }

    override func draw(_ rect:CGRect) {
        guard let c = UIGraphicsGetCurrentContext() else { return }
        let unit = min(bounds.width,bounds.height) / 100
        c.scaleBy(x:unit,y:unit)
        let accent = TideTheme.controlAccent.color.resolvedColor(with:traitCollection)
        let dark = traitCollection.userInterfaceStyle == .dark
        accent.withAlphaComponent(dark ? 0.92 : 0.85).setFill()
        Self.cutout(turn:CGFloat(Kind.allCases.firstIndex(of:kind) ?? 0) * 0.83).fill()
        // The ink stays readable on the colour in either appearance.
        let ink = dark ? UIColor(white:0.98,alpha:1) : UIColor(white:0.10,alpha:1)
        let paper = dark ? UIColor(white:0.12,alpha:1) : UIColor.white
        ink.setStroke()
        for part in Self.parts(kind) {
            if part.filled { paper.setFill(); part.path.fill() }
            if part.solid { ink.setFill(); part.path.fill(); continue }
            part.path.lineWidth = 3.4
            part.path.lineCapStyle = .round
            part.path.lineJoinStyle = .round
            part.path.stroke()
        }
    }

    /// An uneven round shape, as if cut by hand. Each drawing turns it.
    private static func cutout(turn:CGFloat) -> UIBezierPath {
        let radii:[CGFloat] = [42,37,43,39,35,43,38,40]
        let points = radii.enumerated().map { index,radius in
            let angle = turn + CGFloat(index) / CGFloat(radii.count) * .pi * 2
            return CGPoint(x:50 + cos(angle) * radius,y:51 + sin(angle) * radius)
        }
        let path = UIBezierPath()
        let count = points.count
        path.move(to:points[0])
        for i in 0..<count {
            let a = points[(i + count - 1) % count], b = points[i], c = points[(i + 1) % count], d = points[(i + 2) % count]
            path.addCurve(to:c,controlPoint1:CGPoint(x:b.x + (c.x - a.x) / 6,y:b.y + (c.y - a.y) / 6),
                          controlPoint2:CGPoint(x:c.x - (d.x - b.x) / 6,y:c.y - (d.y - b.y) / 6))
        }
        path.close()
        return path
    }

    private struct Part {
        let path:UIBezierPath
        var filled = false
        var solid = false
    }
    private static func line(_ points:(CGFloat,CGFloat)...,closed:Bool = false) -> UIBezierPath {
        let path = UIBezierPath()
        for (index,point) in points.enumerated() {
            let p = CGPoint(x:point.0,y:point.1)
            index == 0 ? path.move(to:p) : path.addLine(to:p)
        }
        if closed { path.close() }
        return path
    }
    /// `(x, y)` ends and the control point that bends each stretch between them.
    private static func curve(_ start:(CGFloat,CGFloat),_ bends:((CGFloat,CGFloat),(CGFloat,CGFloat))...,closed:Bool = false) -> UIBezierPath {
        let path = UIBezierPath()
        path.move(to:CGPoint(x:start.0,y:start.1))
        for (control,end) in bends { path.addQuadCurve(to:CGPoint(x:end.0,y:end.1),controlPoint:CGPoint(x:control.0,y:control.1)) }
        if closed { path.close() }
        return path
    }
    private static func dot(_ x:CGFloat,_ y:CGFloat,_ radius:CGFloat = 2.6) -> Part {
        Part(path:UIBezierPath(ovalIn:CGRect(x:x - radius,y:y - radius,width:radius * 2,height:radius * 2)),solid:true)
    }

    private static func parts(_ kind:Kind) -> [Part] {
        switch kind {
        case .chats:
            return [Part(path:curve((22,34),((23,22),(43,23)),((66,22),(65,38)),((67,55),(45,54)),((40,54),(35,54)),((31,60),(24,62)),((28,56),(27,52)),((20,48),(22,34)),closed:true),filled:true),
                    Part(path:curve((45,57),((47,45),(63,46)),((82,46),(80,59)),((80,68),(75,70)),((75,76),(79,80)),((70,80),(66,74)),((44,75),(45,57)),closed:true),filled:true),
                    dot(55,60),dot(63,60.5),dot(71,60)]
        case .archive:
            return [Part(path:line((28,45),(30,75),(71,74),(72,45),closed:true),filled:true),
                    Part(path:line((22,31),(78,30),(77,45),(23,46),closed:true),filled:true),
                    Part(path:curve((42,56),((50,59),(58,55))))]
        case .trash:
            return [Part(path:line((32,38),(37,77),(63,76),(68,37),closed:true),filled:true),
                    Part(path:curve((25,37),((50,34),(75,36)))),
                    Part(path:curve((42,34),((43,25),(51,25)),((58,25),(58,34)))),
                    Part(path:line((45,47),(46.5,67))),Part(path:line((56,46),(54.5,67)))]
        case .models:
            return [Part(path:line((22,64),(50,50),(78,63),(51,78),closed:true),filled:true),
                    Part(path:line((22,50),(50,36),(78,49),(51,64),closed:true),filled:true),
                    Part(path:line((22,36),(50,22),(78,35),(51,50),closed:true),filled:true)]
        case .download:
            return [Part(path:curve((23,56),((23,76),(28,77)),((50,79),(73,76)),((78,74),(77,56)),((66,57),(64,57)),((61,66),(50,66)),((39,66),(36,57)),((30,56),(23,56)),closed:true),filled:true),
                    Part(path:curve((50,20),((52,34),(50,53)))),Part(path:line((38,42),(50,54),(62,41)))]
        case .updates:
            return [Part(path:UIBezierPath(ovalIn:CGRect(x:27,y:28,width:47,height:46)),filled:true),
                    Part(path:curve((38,49),((41,38),(52,39)),((58,40),(61,45)))),Part(path:line((62,36),(62,46),(52,46))),
                    Part(path:curve((63,54),((59,65),(49,64)),((42,63),(39,58)))),Part(path:line((38,67),(38,57),(48,57)))]
        case .image:
            return [Part(path:line((22,28),(77,26),(79,72),(23,74),closed:true),filled:true),
                    Part(path:UIBezierPath(ovalIn:CGRect(x:58,y:34,width:11,height:11))),
                    Part(path:curve((23,65),((32,46),(39,48)),((46,51),(53,66)))),Part(path:curve((49,58),((59,48),(66,55)),((72,60),(78,66))))]
        case .research:
            return [Part(path:line((49,54),(36,80))),Part(path:line((51,54),(64,79))),Part(path:line((50,54),(50,74))),
                    Part(path:line((21,49),(63,29),(70,45),(28,60),closed:true),filled:true),
                    Part(path:line((63,26),(74,21),(83,41),(71,47),closed:true),filled:true),dot(30,27,2.2),dot(41,20,1.7)]
        case .search:
            return [Part(path:line((59,60),(77,79))),
                    Part(path:UIBezierPath(ovalIn:CGRect(x:23,y:22,width:43,height:43)),filled:true),
                    Part(path:curve((33,42),((34,33),(43,32))))]
        case .study:
            return [Part(path:curve((50,34),((38,25),(20,29)),((20,50),(21,70)),((38,66),(50,75)),closed:true),filled:true),
                    Part(path:curve((50,34),((62,24),(80,28)),((81,50),(80,69)),((63,65),(50,75)),closed:true),filled:true),
                    Part(path:curve((29,42),((36,41),(42,45)))),Part(path:curve((29,53),((36,52),(42,56)))),
                    Part(path:curve((58,44),((64,41),(71,41)))),Part(path:curve((58,55),((64,52),(71,52))))]
        case .skills:
            return [Part(path:line((24,26),(45,25),(46,46),(25,47),closed:true),filled:true),
                    Part(path:UIBezierPath(ovalIn:CGRect(x:54,y:24,width:23,height:23)),filled:true),
                    Part(path:line((35,54),(47,76),(23,76),closed:true),filled:true),
                    Part(path:curve((66,54),((67,66),(66,77)))),Part(path:curve((54.5,66),((66,65),(77.5,65))))]
        case .plug:
            return [Part(path:curve((50,64),((51,74),(43,77)),((34,80),(26,77)))),
                    Part(path:line((41,22),(41,36))),Part(path:line((60,21),(60,36))),
                    Part(path:curve((31,36),((51,34),(70,35)),((72,62),(51,64)),((30,63),(31,36)),closed:true),filled:true)]
        case .page:
            return [Part(path:line((31,20),(58,19),(71,34),(70,79),(32,80),closed:true),filled:true),
                    Part(path:line((57,20),(57,35),(70,35))),Part(path:curve((41,49),((50,48),(60,49)))),Part(path:curve((41,61),((48,60),(54,61))))]
        case .clock:
            return [Part(path:curve((31,30),((24,22),(20,31)))),Part(path:curve((69,29),((77,22),(80,31)))),
                    Part(path:UIBezierPath(ovalIn:CGRect(x:25,y:26,width:50,height:49)),filled:true),
                    Part(path:line((50,37),(50.5,51),(61,57))),
                    Part(path:line((35,71),(30,79))),Part(path:line((65,71),(71,79)))]
        case .phone:
            return [Part(path:curve((29,26),((36,19),(41,29)),((47,38),(39,43)),((44,55),(56,61)),((62,53),(70,59)),((80,65),(73,72)),((63,81),(46,67)),((25,49),(29,26)),closed:true),filled:true),
                    Part(path:curve((56,31),((66,33),(68,44)))),Part(path:curve((59,20),((76,23),(79,42))))]
        case .journal:
            return [Part(path:line((30,22),(67,21),(68,78),(31,79),closed:true),filled:true),
                    Part(path:line((39,22),(40,79))),
                    Part(path:curve((48,36),((54,35),(60,36)))),Part(path:curve((48,46),((53,45),(57,46)))),
                    Part(path:line((79,40),(60,66),(57,75),(66,70),(85,45),closed:true),filled:true)]
        case .meal:
            return [Part(path:curve((22,49),((50,46),(78,49)),((77,73),(58,77)),((50,78),(42,77)),((23,73),(22,49)),closed:true),filled:true),
                    Part(path:curve((38,40),((33,34),(38,29)),((43,25),(39,19)))),Part(path:curve((51,39),((46,33),(51,28)),((56,24),(52,18)))),
                    Part(path:curve((64,40),((59,34),(64,29)),((69,25),(65,20))))]
        case .chart:
            return [Part(path:line((25,22),(26,77),(80,76))),
                    Part(path:curve((33,64),((41,45),(48,52)),((56,60),(62,42)),((66,32),(76,29)))),
                    Part(path:UIBezierPath(ovalIn:CGRect(x:43,y:47,width:9,height:9)),filled:true),
                    Part(path:UIBezierPath(ovalIn:CGRect(x:71,y:25,width:9,height:9)),filled:true)]
        case .star:
            return [Part(path:line((50,19),(59,40),(81,42),(64,56),(70,78),(50,66),(31,79),(36,57),(19,43),(41,40),closed:true),filled:true)]
        case .people:
            return [Part(path:curve((49,75),((48,54),(63,53)),((79,54),(80,74)),closed:true),filled:true),
                    Part(path:UIBezierPath(ovalIn:CGRect(x:55,y:31,width:18,height:19)),filled:true),
                    Part(path:curve((20,78),((19,54),(38,53)),((57,54),(57,78)),closed:true),filled:true),
                    Part(path:UIBezierPath(ovalIn:CGRect(x:27,y:25,width:22,height:23)),filled:true)]
        case .tasks:
            return [Part(path:line((26,24),(75,22),(76,77),(27,78),closed:true),filled:true),
                    Part(path:line((34,39),(38,43),(45,34))),Part(path:curve((52,39),((60,38),(67,39)))),
                    Part(path:line((34,58),(38,62),(45,53))),Part(path:curve((52,58),((59,57),(64,58))))]
        case .drive:
            return [Part(path:line((30,28),(70,27),(80,54),(79,75),(22,76),(21,55),closed:true),filled:true),
                    Part(path:curve((21,55),((50,53),(80,54)))),dot(68,65),dot(59,65.3),Part(path:line((31,66),(44,65)))]
        case .offline:
            // A cloud out of reach, and the string that let go of it.
            return [Part(path:curve((29,55),((16,54),(17,43)),((19,33),(31,35)),((34,20),(49,22)),((62,23),(64,34)),((80,32),(82,44)),((82,55),(69,56)),((50,57),(29,55)),closed:true),filled:true),
                    Part(path:curve((49,56),((52,62),(47,66)))),Part(path:curve((40,83),((53,84),(52,76)),((50,71),(44,74)))),
                    Part(path:line((60,68),(66,72))),Part(path:line((37,66),(31,70)))]
        case .keyboard:
            return [Part(path:line((18,33),(82,31),(83,70),(19,71),closed:true),filled:true),
                    dot(29,43),dot(40,43),dot(51,42.5),dot(62,42.5),dot(73,42),dot(34,52),dot(45,52),dot(56,51.5),dot(67,51.5),
                    Part(path:curve((35,62),((50,61),(66,61.5))))]
        }
    }
}

struct InkDrawing:UIViewRepresentable {
    let kind:InkSketch.Kind
    let side:CGFloat
    func makeUIView(context:Context) -> InkSketch { InkSketch(kind,side:side) }
    func updateUIView(_ view:InkSketch,context:Context) {}
    func sizeThatFits(_ proposal:ProposedViewSize,uiView:InkSketch,context:Context) -> CGSize? { CGSize(width:side,height:side) }
}
