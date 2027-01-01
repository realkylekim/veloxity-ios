import SwiftUI

/// One thing on the shelf, as a book with its cover to the front.
struct ShelfThing:Identifiable,Equatable {
    let id:String, title:String, by:String, kind:MeshParcel.Kind, bytes:Int64
    /// How much of it is here, while it is on its way.
    var part:Double?
    var stuck = false
    /// Across the corner: what is new about it here.
    var ribbon:String?
    /// The checksum of what is inside. Missing while it is still being counted; the cover is bare until then.
    var sum:Data?
    /// The name as people say it, and what else the file name tells.
    var words:(head:String,rest:String) {
        guard kind != .library else { return (title,"") }
        var all = title.split(whereSeparator:{ "-_ ".contains($0) }).map(String.init); guard !all.isEmpty else { return (title,"") }
        var head = all.removeFirst(); while head.count < 4, !all.isEmpty { head += " " + all.removeFirst() }
        return (head,all.joined(separator:" "))
    }
}
/// The wood of the case. By day it is maple, by night the same boards are stained dark and the lamp is low.
struct ShelfWoods {
    let low:Color, high:Color, lip:[Color], under:Color, wall:Color, carved:Color, edge:Color, press:[Color]
    static func hex(_ c:UInt32) -> Color { Color(red:Double(c >> 16) / 255,green:Double(c >> 8 & 255) / 255,blue:Double(c & 255) / 255) }
    static let day = Self(low:hex(0xB98443),high:hex(0xDFB06A),lip:[hex(0xF3D3A0),hex(0xE2BA82),hex(0xC9A06A)],under:hex(0x3F2006),wall:hex(0x5E3413),carved:hex(0x552A08),edge:hex(0xFFE9C2),press:[hex(0xB07A3C),hex(0xCE9A58)])
    static let night = Self(low:hex(0x2B1D15),high:hex(0x49342A),lip:[hex(0x8A6A54),hex(0x65493A),hex(0x4A3529)],under:hex(0x080402),wall:hex(0x0D0705),carved:hex(0xD8BD9C),edge:hex(0x000000),press:[hex(0x241811),hex(0x3E2C22)])
}
enum ShelfTone { static let ink = Color(red:0.16,green:0.12,blue:0.09) }

struct WoodBoard:View {
    let woods:ShelfWoods
    var lying = false, seed = 1.0
    var body:some View { Rectangle().fill(.black).colorEffect(ShaderLibrary.shelfWood(.float(lying ? 1 : 0),.float(seed),.color(woods.low),.color(woods.high))).accessibilityHidden(true) }
}
/// Pressed into the wood: dark letters whose lower edge catches the light. On dark wood the letters are the light part.
struct Carved:ViewModifier {
    let woods:ShelfWoods, night:Bool
    func body(content:Content) -> some View { content.foregroundStyle(woods.carved).shadow(color:woods.edge.opacity(night ? 0.9 : 0.65),radius:0,y:night ? -1 : 1) }
}
/// A button let into the bar, as wide as what stands on it.
struct WoodButton<Face:View>:View {
    let woods:ShelfWoods, night:Bool, label:String, action:()->Void
    @ViewBuilder let face:Face
    var body:some View {
        Button(action:action) {
            face.font(.face(size:15,weight:.semibold)).foregroundStyle(night ? woods.carved : .white).shadow(color:.black.opacity(0.45),radius:0,y:-1).padding(.horizontal,12).frame(minWidth:42,minHeight:32)
                .background { let shape = RoundedRectangle(cornerRadius:7,style:.continuous)
                    shape.fill(LinearGradient(colors:woods.press,startPoint:.top,endPoint:.bottom).shadow(.inner(color:.black.opacity(0.42),radius:1.5,y:1))).overlay { shape.strokeBorder(.black.opacity(0.28),lineWidth:0.7) }.shadow(color:.white.opacity(night ? 0.10 : 0.45),radius:0,y:1) }
                .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }
}
/// A board to stand things on: a strip of its upper side, the bright front, and the shadow it throws on the wall below.
struct ShelfBoard:View {
    let woods:ShelfWoods, seed:Double
    static let depth:CGFloat = 9, thick:CGFloat = 13, wall:CGFloat = 13
    var body:some View {
        VStack(spacing:0) {
            ZStack { WoodBoard(woods:woods,lying:true,seed:seed); LinearGradient(colors:[woods.under.opacity(0.55),woods.under.opacity(0.18)],startPoint:.top,endPoint:.bottom) }
                .frame(height:Self.depth).clipShape(Slope())
            ZStack {
                LinearGradient(colors:woods.lip,startPoint:.top,endPoint:.bottom)
                WoodBoard(woods:woods,lying:true,seed:seed + 5).opacity(0.16).blendMode(.multiply)
            }.compositingGroup().frame(height:Self.thick).overlay(alignment:.top) { Rectangle().fill(.white.opacity(0.42)).frame(height:0.7) }.overlay(alignment:.bottom) { Rectangle().fill(woods.under.opacity(0.7)).frame(height:0.7) }
        }.accessibilityHidden(true)
    }
    /// It reaches the walls further back than in front.
    private struct Slope:Shape { func path(in r:CGRect) -> Path { Path { $0.move(to:.init(x:ShelfBoard.wall,y:0)); $0.addLine(to:.init(x:r.maxX - ShelfBoard.wall,y:0)); $0.addLine(to:.init(x:r.maxX - 3,y:r.maxY)); $0.addLine(to:.init(x:3,y:r.maxY)); $0.closeSubpath() } } }
}
/// The wall behind one row, with the light falling from above and the sides in shade.
struct ShelfWall:View {
    let woods:ShelfWoods, seed:Double
    var body:some View {
        ZStack {
            WoodBoard(woods:woods,seed:seed)
            LinearGradient(stops:[.init(color:woods.under.opacity(0.80),location:0),.init(color:woods.under.opacity(0.42),location:0.10),.init(color:woods.under.opacity(0.12),location:0.30),.init(color:.clear,location:0.55),.init(color:woods.under.opacity(0.16),location:1)],startPoint:.top,endPoint:.bottom)
            LinearGradient(stops:[.init(color:woods.under.opacity(0.42),location:0),.init(color:.clear,location:0.24),.init(color:.clear,location:0.76),.init(color:woods.under.opacity(0.42),location:1)],startPoint:.leading,endPoint:.trailing)
            HStack(spacing:0) { side(.leading,.trailing); Spacer(minLength:0); side(.trailing,.leading) }
        }.accessibilityHidden(true)
    }
    private func side(_ from:UnitPoint,_ to:UnitPoint) -> some View {
        ZStack { WoodBoard(woods:woods,seed:seed + 11); LinearGradient(colors:[woods.wall.opacity(0.62),woods.wall.opacity(0.9)],startPoint:from,endPoint:to); LinearGradient(colors:[woods.under.opacity(0.6),.clear],startPoint:.top,endPoint:.center) }.frame(width:ShelfBoard.wall)
            .overlay(alignment:from == .leading ? .trailing : .leading) { Rectangle().fill(woods.under.opacity(0.6)).frame(width:0.7) }
    }
}
/// A book bound by hand: cloth over the back, marbled paper over the boards, and a printed label. The paper is made from the
/// checksum of the contents, so the same thing has the same cover on every device and nothing else has it.
struct ShelfCover:View {
    let thing:ShelfThing, width:CGFloat, night:Bool
    var out = false
    @State private var paper:CGImage?
    @Environment(\.displayScale) private var scale
    private var recipe:CoverRecipe? { thing.sum.map(CoverRecipe.init) }
    static func tall(_ thing:ShelfThing,_ width:CGFloat) -> CGFloat { (width * (thing.kind == .lora ? 1.30 : [1.42,1.36,1.46,1.40][Int(thing.sum?.first ?? 0) % 4])).rounded() }
    var body:some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius:1.5,bottomLeadingRadius:1.5,bottomTrailingRadius:2.5,topTrailingRadius:2.5), tall = Self.tall(thing,width), recipe = recipe
        let cloth = recipe.map { Self.color($0.deep * 0.86) } ?? ShelfWoods.hex(0x8C8272)
        ZStack(alignment:.leading) {
            Group { if let paper { Image(decorative:paper,scale:scale).resizable() } else { ZStack { ShelfWoods.hex(0xCFC6B4); weave } } }
            HStack(spacing:0) {
                ZStack { cloth; weave }.frame(width:width * 0.145).shadow(color:.black.opacity(0.45),radius:1.2,x:0.8)
                label(recipe).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top).padding(.top,tall * 0.13)
            }
        }
        .frame(width:width,height:tall)
        .overlay { crease }.overlay { LinearGradient(colors:[.white.opacity(0.17),.clear,.black.opacity(0.13)],startPoint:.topLeading,endPoint:.bottomTrailing) }
        .overlay { if let part = thing.part { arriving(part) } }
        .overlay(alignment:.topTrailing) { if let ribbon = thing.ribbon { band(ribbon) } }
        .overlay { if night { Color.black.opacity(0.16) } }
        .clipShape(shape).overlay { shape.strokeBorder(.black.opacity(0.28),lineWidth:0.5) }
        .compositingGroup()
        .shadow(color:.black.opacity(night ? 0.8 : 0.5),radius:1.5,y:1).shadow(color:.black.opacity(night ? 0.7 : 0.42),radius:out ? 12 : 5,x:0,y:out ? 10 : 3)
        .scaleEffect(out ? 1.07 : 1,anchor:.bottom).offset(y:out ? -7 : 0)
        .task(id:thing.sum) {
            guard let sum = thing.sum else { paper = nil; return }
            let w = Int((width * scale).rounded()), h = Int((tall * scale).rounded())
            if let old = CoverPress.shared.ready(sum,w,h) { paper = old; return }
            let made = await CoverPress.shared.print(sum,w,h); withAnimation(.easeOut(duration:0.25)) { paper = made }
        }
    }
    private static func color(_ c:SIMD3<Float>) -> Color { Color(red:Double(c.x),green:Double(c.y),blue:Double(c.z)) }
    private var weave:some View {
        Canvas { pen,size in
            for n in stride(from:0.0,to:size.height,by:1.7) { pen.fill(Path(CGRect(x:0,y:n,width:size.width,height:0.6)),with:.color(.black.opacity(0.13))) }
            for n in stride(from:0.0,to:size.width,by:1.7) { pen.fill(Path(CGRect(x:n,y:0,width:0.6,height:size.height)),with:.color(.white.opacity(0.09))) }
        }
    }
    /// What it is called, and under it the checksum itself: sixty-four strokes, each as long as one half byte is large.
    private func label(_ recipe:CoverRecipe?) -> some View {
        let dark = recipe?.reversed == true, deep = recipe.map { Self.color($0.deep) } ?? ShelfTone.ink, ground = dark ? deep : ShelfWoods.hex(0xF7F1E3), ink = dark ? ShelfWoods.hex(0xF7F1E3) : (recipe.map { CoverRecipe.light($0.deep) > 0.34 } == true ? ShelfTone.ink : deep), words = thing.words
        return VStack(spacing:width * 0.022) {
            Text(words.head).font(.face(size:width * (thing.kind == .library ? 0.108 : 0.132),weight:.semibold,design:.serif)).multilineTextAlignment(.center).lineLimit(thing.kind == .library ? 4 : 2).minimumScaleFactor(0.6)
            if !words.rest.isEmpty { Text(words.rest).font(.face(size:width * 0.074,weight:.medium)).opacity(0.82).multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.8) }
            if let recipe { Strokes(lengths:recipe.strokes).fill(ink.opacity(0.9)).frame(height:width * 0.062).padding(.top,width * 0.012) }
            if thing.kind != .model, thing.kind != .library { Mark(name:MeshState.icon(thing.kind),size:width * 0.12).opacity(0.85) }
        }
        .foregroundStyle(ink).padding(.horizontal,width * 0.05).padding(.vertical,width * 0.05).frame(width:width * 0.70)
        .background { ground.overlay { Rectangle().strokeBorder(ink.opacity(0.55),lineWidth:0.6).padding(2) }.shadow(color:.black.opacity(0.45),radius:1.2,y:0.8) }
    }
    struct Strokes:Shape {
        let lengths:[Int]
        func path(in r:CGRect) -> Path { Path { path in let gap = r.width / CGFloat(max(1,lengths.count)); for (n,long) in lengths.enumerated() { let h = r.height * (0.10 + 0.90 * CGFloat(long) / 15); path.addRect(.init(x:r.minX + (CGFloat(n) + 0.22) * gap,y:r.minY,width:gap * 0.56,height:h)) } } }
    }
    /// Where the cover bends near the back of the book.
    private var crease:some View {
        HStack(spacing:0) { LinearGradient(stops:[.init(color:.black.opacity(0.26),location:0),.init(color:.white.opacity(0.26),location:0.20),.init(color:.white.opacity(0.04),location:0.5),.init(color:.black.opacity(0.26),location:0.68),.init(color:.white.opacity(0.16),location:0.84),.init(color:.clear,location:1)],startPoint:.leading,endPoint:.trailing).frame(width:9); Spacer(minLength:0) }
    }
    private func arriving(_ part:Double) -> some View {
        ZStack(alignment:.bottom) {
            Color.black.opacity(0.46)
            GeometryReader { box in
                ZStack(alignment:.leading) {
                    Capsule().fill(Color.black.opacity(0.6)); Capsule().strokeBorder(.white.opacity(0.85),lineWidth:1)
                    Capsule().fill(LinearGradient(colors:[ShelfWoods.hex(0x8EC1FF),ShelfWoods.hex(0x2A6BE0)],startPoint:.top,endPoint:.bottom)).padding(2).frame(width:max(10,box.size.width * part)).opacity(thing.stuck ? 0.45 : 1)
                }
            }.frame(height:10).padding(.horizontal,10).padding(.bottom,12)
        }
    }
    private func band(_ text:String) -> some View {
        Text(text).font(.face(size:width * 0.115,weight:.bold)).foregroundStyle(.white).shadow(color:.black.opacity(0.45),radius:0,y:-0.7).lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal,20)
            .frame(width:width * 0.92,height:width * 0.20).background(LinearGradient(colors:[ShelfWoods.hex(0x4C8DF2),ShelfWoods.hex(0x1B4FBF)],startPoint:.top,endPoint:.bottom)).overlay { VStack { Rectangle().frame(height:0.6); Spacer(); Rectangle().frame(height:0.6) }.foregroundStyle(.white.opacity(0.35)) }
            .shadow(color:.black.opacity(0.45),radius:2,y:1).rotationEffect(.degrees(45)).offset(x:width * 0.265,y:width * 0.155)
    }
}
