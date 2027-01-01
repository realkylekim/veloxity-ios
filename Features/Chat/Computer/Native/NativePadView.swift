import SwiftUI

/// Keys in rows and columns, or a few buttons beside each other. They fill the room there is and stay large enough for a finger.
struct NativePadView:View {
    let state:NativeState, pad:NativePad
    var body:some View {
        if pad.isPad {
            GeometryReader { box in
                ScrollView {
                    let gap:CGFloat = box.size.width < 420 ? 8 : 10, high = max(38,min(96,(box.size.height - 16 - gap * CGFloat(pad.rows - 1)) / CGFloat(pad.rows)))
                    Board(pad:pad,gap:gap,high:high) { ForEach(pad.keys,id:\.id) { NativeKey(state:state,id:$0.id,large:true) } }.padding(.horizontal,12).padding(.vertical,8).frame(maxWidth:min(760,CGFloat(pad.columns) * 150 + 24)).frame(maxWidth:.infinity)
                }.scrollBounceBehavior(.basedOnSize).defaultScrollAnchor(.bottom)
            }.accessibilityElement(children:.contain).accessibilityIdentifier("native.pad")
        } else {
            Board(pad:pad,gap:8,high:max(state.measure.touch,46)) { ForEach(pad.keys,id:\.id) { NativeKey(state:state,id:$0.id,large:false) } }.frame(maxWidth:min(680,CGFloat(pad.columns) * 220))
        }
    }
    /// Each key in the cells it has in the program. A key as high as two rows stays as high as two rows.
    private struct Board:Layout {
        let pad:NativePad, gap:CGFloat, high:CGFloat
        func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) -> CGSize { CGSize(width:proposal.replacingUnspecifiedDimensions(by:CGSize(width:320,height:0)).width,height:CGFloat(pad.rows) * (high + gap) - gap) }
        func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) {
            let wide = (bounds.width - gap * CGFloat(pad.columns - 1)) / CGFloat(pad.columns)
            for (key,view) in zip(pad.keys,subviews) {
                let size = CGSize(width:CGFloat(key.wide) * (wide + gap) - gap,height:CGFloat(key.high) * (high + gap) - gap)
                view.place(at:CGPoint(x:bounds.minX + CGFloat(key.column) * (wide + gap),y:bounds.minY + CGFloat(key.row) * (high + gap)),anchor:.topLeading,proposal:ProposedViewSize(size))
            }
        }
    }
}

private struct NativeKey:View {
    let state:NativeState, id:String, large:Bool
    @ObservedObject private var box:NativeBox
    init(state:NativeState,id:String,large:Bool) { self.state = state; self.id = id; self.large = large; box = state.box(id) }
    var body:some View {
        if let node = state[id] {
            let name = [node.name,node.text].first { !$0.isEmpty } ?? "", said = name.isEmpty ? node.tip : name, face = KeyFace.text(name), digit = KeyFace.isDigit(name)
            let main = node.isDefault || name.trimmingCharacters(in:.whitespaces) == "=", held = node.kind == .toggle && state.program.value(id).isOn
            Button { TouchFeedback.shared.play(large ? .detent : .confirm); state.program.press(id) } label:{
                Group {
                    if face == "⌫" { Mark(name:"delete.left",size:24) }
                    else if name.isEmpty, let icon = state.icon(node) { Mark(name:icon,size:large ? 24 : 19) }
                    else { Text(face).font(.face(large && face.count < 3 ? .title2 : large ? .body : .headline,design:.rounded)).monospacedDigit().lineLimit(large ? 1 : 2).minimumScaleFactor(0.6).multilineTextAlignment(.center) }
                }.padding(.horizontal,6).frame(maxWidth:.infinity,maxHeight:.infinity).foregroundStyle(node.danger ? Color.red : main || held ? SheetKit.onTint : digit || !large ? SheetKit.ink : SheetKit.tint)
                    .background(main || held ? AnyShapeStyle(SheetKit.tint) : AnyShapeStyle(SheetKit.ink.opacity(digit ? 0.1 : 0.05)),in:RoundedRectangle(cornerRadius:large ? 20 : 23,style:.continuous)).contentShape(Rectangle())
            }.buttonStyle(KitPressing()).disabled(node.off).opacity(node.off ? 0.4 : 1).modifier(KitTip(text:node.tip == said ? "" : node.tip)).accessibilityLabel(face == "⌫" ? L10n.string("Delete",table:.common) : name.isEmpty ? said : face).accessibilityAddTraits(held ? .isSelected : [])
        }
    }
}

/// What a calculator shows: one line that is as large as it can be, and can be taken along.
struct NativeReading:View {
    let state:NativeState, id:String
    @ObservedObject private var box:NativeBox
    init(state:NativeState,id:String) { self.state = state; self.id = id; box = state.box(id) }
    var body:some View {
        let lines = (state.program.texts[id]?.text ?? "").split(separator:"\n").map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
        VStack(alignment:.trailing,spacing:4) {
            ForEach(Array(lines.dropFirst().enumerated()),id:\.offset) { Text($0.element).font(.face(.footnote)).foregroundStyle(SheetKit.soft).lineLimit(1) }
            Text(lines.first ?? "").font(.face(.largeTitle,design:.rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.4).textSelection(.enabled).contentTransition(.identity)
        }.frame(maxWidth:.infinity,minHeight:60,alignment:.bottomTrailing).padding(.horizontal,8).environment(\.layoutDirection,.leftToRight)
            .accessibilityElement(children:.combine).accessibilityAddTraits(.updatesFrequently).accessibilityIdentifier("native.reading")
    }
}
