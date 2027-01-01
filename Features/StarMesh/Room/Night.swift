import SwiftUI

/// The night that the home page of StarMesh stands in, for the pages behind it. Nothing shines here for decoration: every
/// light is a device, a letter, a block or a person, and is as bright as what it stands for is alive.
enum Night {
    static let paper = Color(red:0.071,green:0.068,blue:0.071), ember = Color(red:0.97,green:0.50,blue:0.30), warm = Color(red:1,green:0.94,blue:0.89), soft = Color(red:1,green:0.94,blue:0.89).opacity(0.62), line = Color(red:1,green:0.94,blue:0.89).opacity(0.13)

    /// A lamp on the ground, as on the planet: a small bright core, a ring around it, and light that lies flat.
    static func lamp(_ pen:GraphicsContext,_ at:CGPoint,_ size:CGFloat = 1,tint:Color = ember,strength:Double = 1,flat:CGFloat = 0.36,ring:Bool = true) {
        var pen = pen; pen.blendMode = .plusLighter; pen.opacity = strength
        let wide = 34 * size
        pen.drawLayer { low in low.translateBy(x:at.x,y:at.y); low.scaleBy(x:1,y:flat); low.fill(Path(ellipseIn:.init(x:-wide,y:-wide,width:wide * 2,height:wide * 2)),with:.radialGradient(Gradient(colors:[tint.opacity(0.62),tint.opacity(0.16),.clear]),center:.zero,startRadius:0,endRadius:wide)); if ring { low.stroke(Path(ellipseIn:.init(x:-11 * size,y:-11 * size,width:22 * size,height:22 * size)),with:.color(tint.opacity(0.9)),lineWidth:1.3) } }
        pen.fill(Path(ellipseIn:.init(x:at.x - 11 * size,y:at.y - 11 * size,width:22 * size,height:22 * size)),with:.radialGradient(Gradient(colors:[warm.opacity(0.75),tint.opacity(0.22),.clear]),center:at,startRadius:0,endRadius:11 * size))
        pen.fill(Path(ellipseIn:.init(x:at.x - 2.7 * size,y:at.y - 2.7 * size,width:5.4 * size,height:5.4 * size)),with:.color(warm))
    }
    /// A thread of light. What runs along it is what was really sent.
    static func thread(_ pen:GraphicsContext,_ path:Path,lit:Bool) {
        var pen = pen; pen.blendMode = .plusLighter
        pen.stroke(path,with:.color(ember.opacity(lit ? 0.20 : 0.07)),style:.init(lineWidth:7,lineCap:.round)); pen.stroke(path,with:.color((lit ? warm : ember).opacity(lit ? 0.85 : 0.42)),style:.init(lineWidth:lit ? 1.5 : 1,lineCap:.round))
    }
    static func seed(_ id:String) -> Double { Double(MeshCode.hash(Data(id.utf8)).prefix(3).reduce(0) { $0 << 8 | Int($1) }) / 16_777_216 }
}
/// The one thing to do on a page.
struct NightButton:View {
    let title:String
    var quiet = false
    let action:()->Void
    @Environment(\.isEnabled) private var ready
    var body:some View {
        Button(action:action) { Text(title).font(.face(.body,.semibold)).foregroundStyle(quiet ? Night.warm : Color(red:0.10,green:0.05,blue:0.03)).lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal,20).frame(maxWidth:.infinity,minHeight:56).contentShape(Capsule()).background { if !quiet { Capsule().fill(Night.warm) } } }
            .buttonStyle(NightPress()).modifier(NightGlass(on:quiet)).opacity(ready ? 1 : 0.35)
    }
    private struct NightGlass:ViewModifier { let on:Bool; func body(content:Content) -> some View { if on { content.modifier(GlassShape(shape:Capsule())) } else { content } } }
}
struct NightPress:ButtonStyle { func makeBody(configuration:Configuration) -> some View { configuration.label.scaleEffect(configuration.isPressed ? 0.97 : 1).brightness(configuration.isPressed ? 0.06 : 0).animation(.spring(response:0.24,dampingFraction:0.65),value:configuration.isPressed) } }
/// Rows that lie on the night itself, kept apart by thin lines.
struct NightRows<Content:View>:View {
    var title = "", note = ""
    @ViewBuilder let content:Content
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            if !title.isEmpty { Text(title).font(.face(size:20,weight:.semibold)).foregroundStyle(Night.warm).padding(.bottom,6).accessibilityAddTraits(.isHeader) }
            VStack(spacing:0) { content }.padding(.horizontal,-16)
            if !note.isEmpty { Text(note).font(.face(.footnote)).foregroundStyle(Night.soft).padding(.top,8).fixedSize(horizontal:false,vertical:true) }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
/// A choice among a few steps: lamps on one line. The chosen one is lit, and where more means further, the way up to it as well.
struct NightScale<V:Hashable>:View {
    let title:String, options:[(V,String)]
    var grows = false
    @Binding var value:V
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.layoutDirection) private var direction
    private var at:Int { options.firstIndex { $0.0 == value } ?? 0 }
    private func set(_ n:Int) { let next = max(0,min(options.count - 1,n)); if next != at { value = options[next].0; TouchFeedback.shared.play(.detent) } }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(title).font(.face(.body)).foregroundStyle(Night.warm)
            GeometryReader { box in
                let part = box.size.width / CGFloat(options.count), x = { (n:Int) in part * (CGFloat(n) + 0.5) }
                ZStack(alignment:.topLeading) {
                    Path { $0.move(to:.init(x:x(0),y:14)); $0.addLine(to:.init(x:x(options.count - 1),y:14)) }.stroke(Night.line,lineWidth:1.5)
                    if grows { Path { $0.move(to:.init(x:x(0),y:14)); $0.addLine(to:.init(x:x(at),y:14)) }.stroke(Night.ember.opacity(0.9),lineWidth:1.5).shadow(color:Night.ember,radius:4) }
                    ForEach(options.indices,id:\.self) { n in
                        let lit = n == at
                        Circle().fill(lit ? Night.warm : grows && n < at ? Night.ember : Color(red:0.24,green:0.20,blue:0.19)).frame(width:lit ? 13 : 8,height:lit ? 13 : 8).shadow(color:lit ? Night.ember : .clear,radius:7).shadow(color:lit ? Night.ember : .clear,radius:14).position(x:x(n),y:14)
                        Text(options[n].1).font(.face(size:13,weight:lit ? .semibold : .regular)).foregroundStyle(lit ? Night.warm : Night.soft).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8).frame(width:part - 4,height:36,alignment:.top).position(x:x(n),y:50)
                    }
                }.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0).onChanged { let n = Int($0.location.x / part); set(n) })
            }.frame(height:68)
        }.animation(still ? nil : .spring(response:0.28,dampingFraction:0.74),value:at)
            .accessibilityElement(children:.ignore).accessibilityLabel(title).accessibilityValue(options[at].1).accessibilityAdjustableAction { set(at + ($0 == .increment ? 1 : -1)) }
    }
}
