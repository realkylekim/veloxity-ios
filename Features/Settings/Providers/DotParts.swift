import SwiftUI

/// A Dot with the models it is made of around it. Each place takes another one: touch it and choose.
struct DotParts:View {
    struct Part:Identifiable { let id:Int, title:String, icon:String, place:AIPlace?, choose:()->Void }
    let portrait:UIImage
    let parts:[Part]
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo:.footnote) private var words:CGFloat = 46
    var body:some View {
        if type.isAccessibilitySize {
            Plate { ForEach(parts) { part in
                if part.id > 0 { PlateLine(inset:54) }
                RoomRow(title:part.title,detail:name(part),action:part.choose) { mark(part,26) }
            } }
        } else {
            ZStack {
                Wires(count:parts.count).stroke(SheetKit.ink.opacity(0.13),style:.init(lineWidth:1.5,lineCap:.round)).accessibilityHidden(true)
                Image(uiImage:portrait).resizable().scaledToFit().frame(width:104,height:104).accessibilityHidden(true)
                GeometryReader { box in
                    ForEach(parts) { part in
                        let at = Wires.point(part.id,of:parts.count,in:box.size)
                        slot(part).position(x:at.x,y:at.y + words / 2)
                    }
                }
            }
            .frame(height:258 + words).frame(maxWidth:520).frame(maxWidth:.infinity)
        }
    }
    private func name(_ part:Part) -> String { part.place.map { AIHub.shared.title($0) } ?? aiText(part.id == 0 ? "Choose a model" : "Same as thinking") }
    @ViewBuilder private func mark(_ part:Part,_ size:CGFloat) -> some View {
        if let place = part.place { PlaceMark(place:place,size:size) } else { Mark(name:part.id == 0 ? "plus" : part.icon,size:size * 0.86).foregroundStyle(SheetKit.soft) }
    }
    private func slot(_ part:Part) -> some View {
        Button(action:part.choose) {
            VStack(spacing:7) {
                mark(part,28).id(part.place)
                    .transition(still ? .opacity : .scale(scale:0.5).combined(with:.opacity))
                    .frame(width:62,height:62)
                    .modifier(SlotGlass(empty:part.place == nil))
                VStack(spacing:1) {
                    Text(part.title).font(.face(.footnote,.medium))
                    Text(name(part)).font(.face(.caption)).foregroundStyle(SheetKit.soft).lineLimit(1).truncationMode(.middle)
                }.frame(width:132,height:words,alignment:.top)
            }.contentShape(Rectangle())
        }
        .buttonStyle(SlotPress()).animation(still ? nil : .spring(response:0.36,dampingFraction:0.68),value:part.place)
        .accessibilityElement(children:.ignore).accessibilityLabel(part.title).accessibilityValue(name(part)).accessibilityAddTraits(.isButton)
    }
}
private struct SlotGlass:ViewModifier {
    let empty:Bool
    func body(content:Content) -> some View {
        if empty { content.background { Circle().fill(SheetKit.paper) }.overlay { Circle().strokeBorder(SheetKit.ink.opacity(0.24),style:.init(lineWidth:1.5,dash:[4,5])) } }
        else { content.background { Circle().fill(SheetKit.plate) }.modifier(GlassShape(shape:Circle())) }
    }
}
private struct SlotPress:ButtonStyle {
    func makeBody(configuration:Configuration) -> some View { configuration.label.scaleEffect(configuration.isPressed ? 0.95 : 1).animation(.spring(response:0.22,dampingFraction:0.7),value:configuration.isPressed) }
}
/// Lines from the Dot in the middle to each of its places. They end at the rim, not under it.
private struct Wires:Shape {
    let count:Int
    static func point(_ at:Int,of count:Int,in size:CGSize) -> CGPoint {
        let left = at % 2 == 0, rows = max(1,(count + 1) / 2), row = at / 2, words:CGFloat = 46
        let x = min(size.width / 2 - 66,186)
        return CGPoint(x:size.width / 2 + (left ? -x : x),y:44 + (size.height - words - 88) * (rows == 1 ? 0.5 : CGFloat(row) / CGFloat(rows - 1)))
    }
    func path(in rect:CGRect) -> Path {
        var path = Path(); let middle = CGPoint(x:rect.midX,y:rect.midY)
        for i in 0..<count {
            let end = Self.point(i,of:count,in:rect.size), dx = end.x - middle.x, dy = end.y - middle.y, far = hypot(dx,dy)
            guard far > 100 else { continue }
            let side:CGFloat = dx < 0 ? -1 : 1
            path.move(to:CGPoint(x:middle.x + side * 46,y:middle.y + dy / far * 34))
            path.addCurve(to:CGPoint(x:end.x - side * 36,y:end.y),control1:CGPoint(x:middle.x + side * 78,y:middle.y + dy / far * 34),control2:CGPoint(x:end.x - side * 66,y:end.y))
        }
        return path
    }
}
