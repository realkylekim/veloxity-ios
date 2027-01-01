import SwiftUI

/// The gold seal of a notary, with the lines of this one chain pressed into it. A seal without a chain is still smooth.
struct ChainSeal:View {
    let id:Data?, name:String
    var ribbon = true
    var body:some View {
        GeometryReader { box in
            let size = min(box.size.width,box.size.height), gold = [ShelfWoods.hex(0xFFF1C4),ShelfWoods.hex(0xDDB25A),ShelfWoods.hex(0xA8752A),ShelfWoods.hex(0xF1D48C),ShelfWoods.hex(0xB98737)]
            ZStack(alignment:.top) {
                if ribbon { tail(-1,size); tail(1,size) }
                ZStack {
                    Teeth().fill(LinearGradient(colors:gold,startPoint:.topLeading,endPoint:.bottomTrailing)).shadow(color:.black.opacity(0.6),radius:size * 0.05,y:size * 0.035)
                    Teeth().stroke(ShelfWoods.hex(0x7A5219).opacity(0.7),lineWidth:0.7)
                    ring(0.87,size); ring(0.82,size)
                    if let id { pressed(Guilloche(seed:id),size * 0.80,0.5) } else { pressed(Rays(),size * 0.80,0.6) }
                    Circle().fill(RadialGradient(colors:[ShelfWoods.hex(0xEBC877),ShelfWoods.hex(0xC79A45)],center:.init(x:0.35,y:0.3),startRadius:0,endRadius:size * 0.28)).frame(width:size * 0.44,height:size * 0.44).overlay { Circle().strokeBorder(ShelfWoods.hex(0x7A5219).opacity(0.55),lineWidth:0.8) }.shadow(color:.white.opacity(0.5),radius:0,y:0.8)
                    Group { if name.isEmpty { Mark(name:id == nil ? "plus" : "blocks",size:size * 0.17) } else { Text(name).font(.face(size:size * 0.105,weight:.semibold,design:.serif)).multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.4).frame(width:size * 0.35,height:size * 0.34) } }.foregroundStyle(ShelfWoods.hex(0x5C3B0E)).shadow(color:.white.opacity(0.55),radius:0,y:1)
                    // The light of the room on foil.
                    AngularGradient(colors:[.white.opacity(0.45),.clear,.black.opacity(0.16),.clear,.white.opacity(0.34),.clear,.black.opacity(0.18),.clear,.white.opacity(0.45)],center:.center,angle:.degrees(-38)).blendMode(.softLight).mask { Teeth() }
                }.frame(width:size,height:size)
            }.frame(width:box.size.width,alignment:.top)
        }.accessibilityHidden(true)
    }
    private func ring(_ part:CGFloat,_ size:CGFloat) -> some View { ZStack { Circle().strokeBorder(.white.opacity(0.6),lineWidth:1).offset(y:1); Circle().strokeBorder(ShelfWoods.hex(0x7A5219).opacity(0.75),lineWidth:1) }.frame(width:size * part,height:size * part) }
    private func pressed(_ lines:some Shape,_ size:CGFloat,_ wide:CGFloat) -> some View { ZStack { lines.stroke(.white.opacity(0.55),lineWidth:wide).offset(y:0.8); lines.stroke(ShelfWoods.hex(0x6B4513).opacity(0.62),lineWidth:wide) }.frame(width:size,height:size) }
    private func tail(_ side:CGFloat,_ size:CGFloat) -> some View {
        Tail().fill(LinearGradient(colors:[ShelfWoods.hex(0x5E1318),ShelfWoods.hex(0xB12C31),ShelfWoods.hex(0x7D1B20)],startPoint:.leading,endPoint:.trailing)).overlay { LinearGradient(colors:[.black.opacity(0.6),.clear],startPoint:.top,endPoint:.init(x:0.5,y:0.6)).mask { Tail() } }.frame(width:size * 0.25,height:size * 0.58).shadow(color:.black.opacity(0.5),radius:5,y:4).rotationEffect(.degrees(Double(side) * -13),anchor:.top).offset(x:side * size * 0.10,y:size * 0.66)
    }
    private struct Tail:Shape { func path(in r:CGRect) -> Path { Path { $0.move(to:.init(x:r.minX,y:r.minY)); $0.addLine(to:.init(x:r.maxX,y:r.minY)); $0.addLine(to:.init(x:r.maxX,y:r.maxY)); $0.addLine(to:.init(x:r.midX,y:r.maxY - r.width * 0.38)); $0.addLine(to:.init(x:r.minX,y:r.maxY)); $0.closeSubpath() } } }
    private struct Teeth:Shape { func path(in r:CGRect) -> Path { Path { p in let n = 48, mid = CGPoint(x:r.midX,y:r.midY), big = min(r.width,r.height) / 2; for k in 0..<(n * 2) { let t = Double(k) / Double(n * 2) * .pi * 2, d = k % 2 == 0 ? big : big * 0.945, at = CGPoint(x:mid.x + cos(t) * d,y:mid.y + sin(t) * d); if k == 0 { p.move(to:at) } else { p.addLine(to:at) } }; p.closeSubpath() } } }
    private struct Rays:Shape { func path(in r:CGRect) -> Path { Path { p in let mid = CGPoint(x:r.midX,y:r.midY), big = min(r.width,r.height) / 2; for k in 0..<120 { let t = Double(k) / 120 * .pi * 2, a = big * 0.60, b = big * (k % 2 == 0 ? 0.96 : 0.90); p.move(to:.init(x:mid.x + cos(t) * a,y:mid.y + sin(t) * a)); p.addLine(to:.init(x:mid.x + cos(t) * b,y:mid.y + sin(t) * b)) } } } }
}
struct SealPress:ButtonStyle { func makeBody(configuration:Configuration) -> some View { configuration.label.scaleEffect(configuration.isPressed ? 0.965 : 1).animation(.spring(response:0.24,dampingFraction:0.6),value:configuration.isPressed) } }

/// One lamp for each keeper of a chain, around its seal. Those that were heard within the last minute are lit.
struct KeeperLights<Seal:View>:View {
    let one:ChainRoom.Chain, mine:Data
    @ViewBuilder let seal:Seal
    var body:some View {
        TimelineView(.periodic(from:.now,by:10)) { time in
            let lit = one.genesis.keepers.map { $0 == mine || one.keepers[$0].map { time.date.timeIntervalSince($0) < 60 } == true }
            seal.padding(22).background { Canvas { pen,size in
                let mid = CGPoint(x:size.width / 2,y:size.height / 2), far = min(size.width,size.height) / 2 - 9
                pen.stroke(Path(ellipseIn:.init(x:mid.x - far,y:mid.y - far,width:far * 2,height:far * 2)),with:.color(Night.line),lineWidth:1)
                for (n,on) in lit.enumerated() { let a = Double(n) / Double(lit.count) * .pi * 2 - .pi / 2; Night.lamp(pen,.init(x:mid.x + cos(a) * far,y:mid.y + sin(a) * far),0.72,strength:on ? 1 : 0.28,flat:1,ring:!on) }
            }.padding(-14).padding(14) }.accessibilityElement(children:.ignore).accessibilityLabel(meshText("%1$lld of %2$lld keepers are here",lit.count(where:\.self),lit.count))
        }
    }
}
/// The last blocks as lights on one thread. What is final burns; what can still change is only an open ring on a broken line.
struct ChainLights:View {
    let book:ChainBook
    var body:some View {
        let blocks = book.line.suffix(24).compactMap { book.heads[$0] }
        ScrollView(.horizontal) { HStack(spacing:0) {
            ForEach(blocks,id:\.id) { head in
                let sure = head.height <= book.settled.height, first = head.id == blocks.first?.id, last = head.id == blocks.last?.id, next = head.height < book.settled.height
                VStack(spacing:2) {
                    Canvas { pen,size in
                        let y = size.height / 2, x = size.width / 2
                        func part(_ a:CGFloat,_ b:CGFloat,_ lit:Bool) { var path = Path(); path.move(to:.init(x:a,y:y)); path.addLine(to:.init(x:b,y:y)); if lit { Night.thread(pen,path,lit:true) } else { pen.stroke(path,with:.color(Night.warm.opacity(0.35)),style:.init(lineWidth:1.2,dash:[3,4])) } }
                        if !first { part(0,sure ? x : x - 8,sure) }; if !last { part(sure ? x : x + 8,size.width,next) }
                        if sure { Night.lamp(pen,.init(x:x,y:y),0.95,flat:1,ring:false) } else { pen.stroke(Path(ellipseIn:.init(x:x - 7,y:y - 7,width:14,height:14)),with:.color(Night.warm.opacity(0.6)),lineWidth:1.4) }
                    }.frame(width:66,height:48)
                    Text(Int(head.height),format:.number).font(.face(size:15,weight:.semibold)).monospacedDigit().foregroundStyle(sure ? Night.warm : Night.soft)
                    let many = book.entries(head.id)?.count ?? 0
                    Text(head.height == 0 ? meshText("Start") : many == 1 ? meshText("1 entry") : meshText("%lld entries",many)).font(.face(size:11.5)).foregroundStyle(Night.soft).lineLimit(1).minimumScaleFactor(0.7)
                }.frame(width:66).accessibilityElement(children:.ignore).accessibilityLabel(meshText("Block %lld",Int(head.height))).accessibilityValue(sure ? meshText("Final") : meshText("In a block, can still change"))
            }
        } }.scrollIndicators(.hidden).defaultScrollAnchor(.trailing).defaultScrollAnchor(.leading,for:.alignment)
    }
}
