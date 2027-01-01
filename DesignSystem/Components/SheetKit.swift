import SwiftUI
import UIKit

/// The parts every sheet in the app is made of: one way to close, a title in the middle, and plates whose corners
/// follow the sheet's.
enum SheetKit {
    static let ink = Color(uiColor:TideTheme.ink.color), soft = Color(uiColor:TideTheme.secondary.color)
    static let paper = Color(uiColor:TideTheme.paper.color), plate = Color(uiColor:TideTheme.floating.color)
    static let line = Color(uiColor:TideTheme.line.color), tint = Color(uiColor:TideTheme.controlAccent.color)
    static let onTint = Color(uiColor:TideTheme.onAccent)
    static let corner:CGFloat = 24

    @MainActor static func host<V:View>(_ view:V,tall:Bool = true,short:Bool = false) -> UIHostingController<V> {
        let page = UIHostingController(rootView:view)
        page.view.backgroundColor = TideTheme.paper.color
        page.modalPresentationStyle = .formSheet
        page.preferredContentSize = CGSize(width:572,height:660)
        page.sheetPresentationController?.detents = short ? [.medium()] : tall ? [.large()] : [.medium(),.large()]
        page.sheetPresentationController?.prefersGrabberVisible = !tall || short
        return page
    }
}

/// The app's own drawing for a name, falling back to the system's.
struct Mark:View {
    let name:String
    var size:CGFloat = 20
    var body:some View {
        if let image = glyph(name,withConfiguration:UIImage.SymbolConfiguration(pointSize:size * 0.86,weight:.regular)) {
            Image(uiImage:image).renderingMode(.template).resizable().scaledToFit().frame(width:size,height:size).accessibilityHidden(true)
        }
    }
}

struct SheetPage<Content:View>:View {
    let title:String
    var done:String? = nil
    var ready = true
    var commit:(()->Void)? = nil
    let close:()->Void
    @ViewBuilder let content:Content
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:22) { content }
                .padding(.horizontal,20).padding(.top,8).padding(.bottom,36)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge:.top,spacing:0) {
            ZStack {
                Text(title).font(.face(.headline)).foregroundStyle(SheetKit.ink).lineLimit(1).padding(.horizontal,72).accessibilityAddTraits(.isHeader)
                HStack {
                    RoundGlass("xmark",label:L10n.string("Close",table:.common),action:close)
                    Spacer()
                    if let done, let commit {
                        RoundGlass("check",label:done,filled:true,action:commit).disabled(!ready).opacity(ready ? 1 : 0.4)
                    }
                }
            }
            .padding(.horizontal,18).padding(.top,18).padding(.bottom,10)
        }
        .background(SheetKit.paper)
        .foregroundStyle(SheetKit.ink)
        .tint(SheetKit.tint)
    }
}

struct RoundGlass:View {
    let icon:String, label:String
    var filled = false
    let action:()->Void
    init(_ icon:String,label:String,filled:Bool = false,action:@escaping ()->Void) {
        self.icon = icon; self.label = label; self.filled = filled; self.action = action
    }
    var body:some View {
        Button(action:action) {
            Mark(name:icon,size:19).frame(width:44,height:44).foregroundStyle(filled ? SheetKit.onTint : SheetKit.ink)
        }
        .modifier(GlassShape(shape:Circle(),tint:filled ? SheetKit.tint : nil))
        .accessibilityLabel(label)
    }
}

/// Liquid glass where the system has it, a plain plate where it does not.
extension EnvironmentValues {
    /// Glass that keeps its shape. SwiftUI works out where its glass is through everything around it. In something that is turned in
    /// space as a whole that goes wrong, and the glass comes out stretched. This one simply fills what it is behind.
    @Entry var firmGlass = false
}

struct GlassShape<S:Shape>:ViewModifier {
    let shape:S
    var tint:Color? = nil
    @Environment(\.firmGlass) private var firm
    @Environment(\.accessibilityReduceTransparency) private var solid
    func body(content:Content) -> some View {
        if firm, tint == nil, !solid { content.background { FirmGlass(corner:(shape as? RoundedRectangle)?.cornerSize.width) } }
        else if firm { content.background(tint ?? SheetKit.plate,in:shape) }
        else if #available(iOS 26,*) { content.glassEffect(.regular.tint(tint).interactive(),in:shape) }
        else { content.background(tint ?? SheetKit.plate,in:shape) }
    }
}

private struct FirmGlass:UIViewRepresentable {
    let corner:CGFloat?
    func makeUIView(context:Context) -> Glass { Glass(effect:glassMaterial()) }
    func updateUIView(_ view:Glass,context:Context) { view.corner = corner; view.setNeedsLayout() }
    final class Glass:UIVisualEffectView {
        var corner:CGFloat?
        override init(effect:UIVisualEffect?) { super.init(effect:effect); isUserInteractionEnabled = false }
        required init?(coder:NSCoder) { fatalError() }
        override func layoutSubviews() { super.layoutSubviews(); roundGlass(corner ?? min(bounds.width,bounds.height) / 2) }
    }
}

struct Plate<Content:View>:View {
    var title:String? = nil
    var note:String? = nil
    @ViewBuilder let content:Content
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            if let title { Text(title).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).padding(.leading,16).accessibilityAddTraits(.isHeader) }
            VStack(spacing:0) { content }
                .frame(maxWidth:.infinity,alignment:.leading)
                .background(SheetKit.plate,in:RoundedRectangle(cornerRadius:SheetKit.corner,style:.continuous))
                .clipShape(RoundedRectangle(cornerRadius:SheetKit.corner,style:.continuous))
            if let note { Text(note).font(.face(.footnote)).foregroundStyle(SheetKit.soft).padding(.horizontal,16).fixedSize(horizontal:false,vertical:true) }
        }
    }
}

struct PlateLine:View {
    var inset:CGFloat = 16
    /// One pixel of this screen. A third of a point is nothing on a screen that has two for each.
    @Environment(\.displayScale) private var scale
    var body:some View { SheetKit.line.frame(height:1 / max(1,scale)).padding(.leading,inset) }
}

/// One row on a plate. `trailing` holds a switch, a value or a mark.
struct PlateRow<Trailing:View>:View {
    var icon:String? = nil
    var tint:Color? = nil
    let title:String
    var detail = ""
    var destructive = false
    var action:(()->Void)? = nil
    @ViewBuilder var trailing:Trailing
    var body:some View {
        if let action { Button(action:action) { row }.buttonStyle(PlatePress()) } else { row }
    }
    private var row:some View {
        HStack(spacing:14) {
            if let icon { Mark(name:icon).foregroundStyle(destructive ? Color.red : tint ?? SheetKit.ink).frame(width:24) }
            VStack(alignment:.leading,spacing:3) {
                Text(title).font(.face(.body)).foregroundStyle(destructive ? Color.red : SheetKit.ink).multilineTextAlignment(.leading)
                if !detail.isEmpty { Text(detail).font(.face(.footnote)).foregroundStyle(SheetKit.soft).multilineTextAlignment(.leading) }
            }
            .frame(maxWidth:.infinity,alignment:.leading)
            trailing
        }
        .padding(.horizontal,16).padding(.vertical,13).frame(minHeight:54).contentShape(Rectangle())
    }
}
extension PlateRow where Trailing == EmptyView {
    init(icon:String? = nil,tint:Color? = nil,title:String,detail:String = "",destructive:Bool = false,action:(()->Void)? = nil) {
        self.init(icon:icon,tint:tint,title:title,detail:detail,destructive:destructive,action:action) { EmptyView() }
    }
}
struct PlatePress:ButtonStyle {
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.background(SheetKit.ink.opacity(configuration.isPressed ? 0.06 : 0)).animation(.easeOut(duration:0.16),value:configuration.isPressed)
    }
}

/// The draggable glass tabs, for SwiftUI pages. They stand in the middle of the page.
struct TabsRow:View {
    let titles:[String]
    @Binding var index:Int
    var body:some View { TabsGlass(titles:titles,index:$index).frame(maxWidth:.infinity) }
}
private struct TabsGlass:UIViewRepresentable {
    let titles:[String]
    @Binding var index:Int
    func makeCoordinator() -> Box { Box(self) }
    final class Box { var row:TabsGlass; init(_ row:TabsGlass) { self.row = row } }
    func makeUIView(context:Context) -> GlassTabs {
        let tabs = GlassTabs(titles)
        let box = context.coordinator
        tabs.changed = { index in withAnimation(.snappy(duration:0.28)) { box.row.index = index } }
        return tabs
    }
    func updateUIView(_ tabs:GlassTabs,context:Context) {
        context.coordinator.row = self
        if tabs.selected != index { tabs.select(index,animated:true) }
    }
    func sizeThatFits(_ proposal:ProposedViewSize,uiView:GlassTabs,context:Context) -> CGSize? {
        let size = uiView.intrinsicContentSize
        return CGSize(width:min(size.width,proposal.width ?? size.width),height:size.height)
    }
}

/// A search field with the lens level with its text.
struct SheetSearch:View {
    let hint:String
    @Binding var text:String
    var body:some View {
        HStack(spacing:9) {
            Mark(name:"magnifyingglass",size:19).foregroundStyle(SheetKit.soft)
            TextField(hint,text:$text).font(.face(.body)).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.done)
            if !text.isEmpty {
                Button { text = "" } label:{ Mark(name:"xmark",size:15).foregroundStyle(SheetKit.soft).frame(width:32,height:44) }
                    .accessibilityLabel(L10n.string("Remove",table:.common))
            }
        }
        .padding(.leading,16).padding(.trailing,text.isEmpty ? 16 : 6).frame(minHeight:46)
        .background(SheetKit.plate,in:Capsule())
    }
}

/// A multi-line field that grows with what is in it.
struct SheetEditor:View {
    let hint:String
    @Binding var text:String
    var least:CGFloat = 120
    var limit = 4000
    @FocusState private var here:Bool
    var body:some View {
        // The whole plate is the field, not only the lines of text in it.
        TextField(hint,text:$text,axis:.vertical).font(.face(.body)).lineLimit(1...40).focused($here)
            .padding(16).frame(maxWidth:.infinity,minHeight:least,alignment:.topLeading).contentShape(Rectangle()).onTapGesture { here = true }
            .onChange(of:text) { _,new in if new.count > limit { text = String(new.prefix(limit)) } }
    }
}
