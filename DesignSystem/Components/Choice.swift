import SwiftUI
import UIKit

// One value out of several. Beside the value runs a short rail with a bead on it: high up for the first option, at the foot
// for the last. Touched, the rail grows into the edge of the list, and the bead slides along it to whatever the finger is on.

/// The rail and its bead.
struct ChoiceMark:View {
    let count:Int, at:Int?
    static let size = CGSize(width:5,height:18), bead:CGFloat = 8
    var body:some View {
        ZStack(alignment:.top) {
            Capsule().fill(SheetKit.ink.opacity(0.20)).frame(width:2.5,height:Self.size.height)
            if let at { Capsule().fill(SheetKit.tint).frame(width:5,height:Self.bead).offset(y:Self.top(count,at)) }
        }.frame(width:Self.size.width,height:Self.size.height,alignment:.top).animation(.spring(response:0.32,dampingFraction:0.72),value:at).accessibilityHidden(true)
    }
    /// How far down the bead is.
    static func top(_ count:Int,_ at:Int) -> CGFloat { count < 2 ? (size.height - bead) / 2 : (size.height - bead) * CGFloat(min(max(at,0),count - 1)) / CGFloat(count - 1) }
    static func image(_ count:Int,_ at:Int?) -> UIImage {
        func draw(_ style:UIUserInterfaceStyle) -> UIImage {
            let traits = UITraitCollection(userInterfaceStyle:style)
            return UIGraphicsImageRenderer(size:size).image { _ in
                TideTheme.ink.color.withAlphaComponent(0.2).resolvedColor(with:traits).setFill()
                UIBezierPath(roundedRect:CGRect(x:1.25,y:0,width:2.5,height:size.height),cornerRadius:1.25).fill()
                guard let at else { return }
                TideTheme.controlAccent.color.resolvedColor(with:traits).setFill()
                UIBezierPath(roundedRect:CGRect(x:0,y:top(count,at),width:5,height:bead),cornerRadius:2.5).fill()
            }
        }
        let image = draw(.light); image.imageAsset?.register(draw(.dark),with:UITraitCollection(userInterfaceStyle:.dark)); return image.withRenderingMode(.alwaysOriginal)
    }
    static func image(_ menu:UIMenu) -> UIImage { let rows = menu.rows; return image(rows.count,rows.firstIndex { $0.act.state == .on }) }
}

/// Written like a `Picker`: the options are its content, each with a `tag`.
struct Choice<Value:Hashable,Content:View>:View {
    let title:String
    @Binding var selection:Value
    /// The title stands in front, as in a form.
    var named = false
    @ViewBuilder let content:Content
    init(_ title:String,selection:Binding<Value>,named:Bool = false,@ViewBuilder content:()->Content) { self.title = title; _selection = selection; self.named = named; self.content = content() }
    var body:some View {
        if named { HStack(spacing:14) { Text(title).frame(maxWidth:.infinity,alignment:.leading); chip } } else { chip }
    }
    private var chip:some View {
        Group(subviews:content) { rows in
            let at = rows.firstIndex { $0.containerValues.tag(for:Value.self) == selection }
            HStack(spacing:9) {
                Group { if let at { rows[at] } else { Text(verbatim:"") } }.font(.face(.callout,.medium)).foregroundStyle(SheetKit.ink).lineLimit(1).truncationMode(.tail)
                ChoiceMark(count:rows.count,at:at)
            }.padding(.leading,14).padding(.trailing,12).frame(minHeight:36).background(SheetKit.ink.opacity(0.075),in:Capsule())
        }.modifier(Unfolds(title:title,selection:$selection,content:content))
    }
}
extension View {
    /// Any view can be the closed form of a choice.
    func unfolds<Value:Hashable,Content:View>(_ title:String,selection:Binding<Value>,@ViewBuilder content:()->Content) -> some View { modifier(Unfolds(title:title,selection:selection,content:content())) }
}
struct Unfolds<Value:Hashable,Options:View>:ViewModifier {
    let title:String
    @Binding var selection:Value
    let content:Options
    @State private var out = false
    @State private var place = ChoicePlace()
    @Environment(\.isEnabled) private var enabled
    func body(content page:Content) -> some View {
        page.opacity(out ? 0 : enabled ? 1 : 0.4).contentShape(Rectangle()).accessibilityElement(children:.combine).accessibilityLabel { label in if !title.isEmpty { Text(title) }; label }.accessibilityAddTraits(.isButton).accessibilityAction { open() }
            .overlay { if enabled { ChoiceTouch(place:place,open:open).accessibilityHidden(true) } }
    }
    @discardableResult private func open() -> ChoiceStage? {
        guard let view = place.view else { return nil }
        let kept = $selection
        return ChoiceStage.present(from:view,area:{ [weak view] in view.map { $0.convert($0.bounds,to:nil) } }) { stage in
            ChoiceBoard(stage:stage,content:content.font(.face(.body)),first:{ rows in rows.firstIndex { $0.containerValues.tag(for:Value.self) == kept.wrappedValue } },pick:{ rows,at in if let next = rows[at].containerValues.tag(for:Value.self), next != kept.wrappedValue { kept.wrappedValue = next } })
        } changed:{ out in withAnimation(.easeOut(duration:out ? 0.1 : 0.12)) { self.out = out } }
    }
}
final class ChoicePlace { weak var view:UIView? }
/// A touch opens the list. A finger that stays goes straight on into it.
private struct ChoiceTouch:UIViewRepresentable {
    let place:ChoicePlace, open:()->ChoiceStage?
    func makeCoordinator() -> ChoiceHold { ChoiceHold() }
    func makeUIView(context:Context) -> UIView { let view = UIView(); view.isAccessibilityElement = false; context.coordinator.join(view); place.view = view; return view }
    func updateUIView(_ view:UIView,context:Context) { place.view = view; context.coordinator.open = open }
}
@MainActor final class ChoiceHold:NSObject {
    var open:()->ChoiceStage? = { nil }
    private weak var stage:ChoiceStage?
    func join(_ view:UIView,tap:Bool = true) {
        if tap { view.addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(tapped))) }
        let press = UILongPressGestureRecognizer(target:self,action:#selector(held(_:))); press.minimumPressDuration = 0.18; view.addGestureRecognizer(press)
    }
    @objc private func tapped() { stage = open() }
    @objc private func held(_ press:UILongPressGestureRecognizer) {
        if press.state == .began { stage = open() } else { stage?.track(press.location(in:nil),press.state) }
    }
}

/// Stands over the whole window while a list is open.
@MainActor @Observable final class ChoiceStage {
    var from = CGRect.zero
    var room = CGRect.zero
    var open = false
    var hover:Int?
    var chosen:Int?
    @ObservationIgnored var rows:[Int:CGRect] = [:]
    @ObservationIgnored var enabled:(Int)->Bool = { _ in true }
    @ObservationIgnored var take:(Int)->Void = { _ in }
    @ObservationIgnored private var host:UIViewController?
    @ObservationIgnored private var area:()->CGRect? = { nil }
    @ObservationIgnored private var changed:(Bool)->Void = { _ in }
    @ObservationIgnored private var start:CGPoint?
    @ObservationIgnored private var leaving = false
    @ObservationIgnored private static weak var live:ChoiceStage?
    /// It lives as long as its view is on screen.
    @discardableResult static func present<V:View>(from view:UIView,area:@escaping ()->CGRect?,@ViewBuilder board:(ChoiceStage)->V,changed:@escaping (Bool)->Void) -> ChoiceStage? {
        guard live == nil, let window = view.window, let box = area() else { return nil }
        window.endEditing(true)
        let stage = ChoiceStage(); stage.from = box; stage.area = area; stage.changed = changed
        stage.room = window.bounds.inset(by:window.safeAreaInsets).insetBy(dx:10,dy:6)
        let host = UIHostingController(rootView:board(stage).tint(SheetKit.tint).typed()); host.safeAreaRegions = []; host.view.backgroundColor = .clear; host.view.frame = window.bounds; host.view.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        host.overrideUserInterfaceStyle = view.traitCollection.userInterfaceStyle; host.view.accessibilityViewIsModal = true
        stage.host = host; live = stage; window.addSubview(host.view); TouchFeedback.shared.play(.expand); changed(true)
        return stage
    }
    func track(_ at:CGPoint,_ state:UIGestureRecognizer.State) {
        guard open, !leaving else { return }
        if start == nil { start = at }
        let moved = hypot(at.x - start!.x,at.y - start!.y) > 12, row = rows.first { $0.value.insetBy(dx:-14,dy:0).contains(at) }.map(\.key).flatMap { enabled($0) ? $0 : nil }
        if state == .ended { if moved { if let row { choose(row) } else { close() } } } else if moved { point(row) }
    }
    func point(_ row:Int?) { guard row != hover else { return }; hover = row; if row != nil { TouchFeedback.shared.play(.detent) } }
    func choose(_ row:Int) {
        guard !leaving, enabled(row) else { return }
        hover = row; chosen = row; take(row); TouchFeedback.shared.play(.confirm)
        // The page writes the new value first, so that the list folds into the place it has now.
        DispatchQueue.main.async { self.close(false) }
    }
    func close(_ sound:Bool = true) {
        guard !leaving else { return }
        leaving = true; if sound { hover = nil; TouchFeedback.shared.play(.retract) }
        if let box = area() { from = box }
        let still = UIAccessibility.isReduceMotionEnabled
        withAnimation(still ? .easeOut(duration:0.14) : .spring(response:0.30,dampingFraction:0.92)) { open = false }
        DispatchQueue.main.asyncAfter(deadline:.now() + (still ? 0.1 : 0.20)) { [self] in
            changed(false)
            UIView.animate(withDuration:0.12) { self.host?.view.alpha = 0 } completion:{ _ in self.host?.view.removeFromSuperview(); self.host = nil; Self.live = nil; UIAccessibility.post(notification:.layoutChanged,argument:nil) }
        }
    }
}

struct ChoiceBoard<Content:View>:View {
    let stage:ChoiceStage, content:Content
    var first:(SubviewsCollection)->Int?, pick:(SubviewsCollection,Int)->Void, enabled:(Int)->Bool = { _ in true }, heads:[Int:String] = [:], lit:((Int)->Bool)? = nil
    @State private var natural = CGFloat.zero
    @ScaledMetric(relativeTo:.body) private var tall:CGFloat = 48
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var still
    private let pad:CGFloat = 7
    var body:some View {
        Group(subviews:content) { rows in
            let at = stage.chosen ?? first(rows)
            ZStack(alignment:.topLeading) {
                Color.clear.contentShape(Rectangle()).onTapGesture { stage.close() }.accessibilityLabel(L10n.string("Close",table:.common)).accessibilityAddTraits(.isButton)
                VStack { ForEach(rows) { $0.lineLimit(1).fixedSize() } }.hidden().accessibilityHidden(true).onGeometryChange(for:CGFloat.self) { $0.size.width } action:{ if natural == 0 { natural = $0; unfold(rows) } }.frame(width:0,height:0,alignment:.topLeading)
                if natural > 0 { panel(rows,at) }
            }.environment(\.layoutDirection,.leftToRight).accessibilityAction(.escape) { stage.close() }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).ignoresSafeArea()
    }
    private func unfold(_ rows:SubviewsCollection) {
        stage.enabled = enabled; stage.take = { pick(rows,$0) }
        DispatchQueue.main.async { withAnimation(still ? .easeOut(duration:0.14) : .spring(response:0.40,dampingFraction:0.80)) { stage.open = true }; UIAccessibility.post(notification:.screenChanged,argument:nil) }
    }
    private func tops(_ count:Int) -> [CGFloat] { var y = pad, out:[CGFloat] = []; for i in 0..<count { if heads[i] != nil { y += 32 }; out.append(y); y += tall }; return out + [y + pad] }
    private func panel(_ rows:SubviewsCollection,_ at:Int?) -> some View {
        let tops = tops(rows.count), room = stage.room, from = stage.from, wide = min(room.width,max(min(natural,310) + 76,from.width + 14,176)), high = min(room.height,tops.last!), long = tops.last! > high
        let mid = (at.map { tops[$0] } ?? pad) + tall / 2, x = min(room.maxX - wide,max(room.minX,from.midX > room.midX ? from.maxX + 7 - wide : from.minX - 7)), y = long ? room.minY : min(room.maxY - high,max(room.minY,from.midY - mid))
        let box = stage.open || still ? CGRect(x:x,y:y,width:wide,height:high) : from, shape = RoundedRectangle(cornerRadius:stage.open || still ? 26 : min(26,from.height / 2),style:.continuous)
        return Group {
            if long { ScrollViewReader { reader in ScrollView { list(rows,at,tops) }.scrollEdgeEffectStyle(.soft,for:.vertical).onAppear { if let at { reader.scrollTo(at,anchor:.center) } } } } else { list(rows,at,tops) }
        }
        .environment(\.layoutDirection,direction).frame(width:wide,height:high,alignment:.top)
        .offset(x:x - box.minX,y:y - box.minY + (stage.open || long || still ? 0 : from.midY - y - mid))
        .frame(width:box.width,height:box.height,alignment:.topLeading).clipShape(shape).contentShape(shape)
        .glassEffect(.regular.tint(SheetKit.plate.opacity(0.62)),in:shape).shadow(color:.black.opacity(stage.open ? 0.22 : 0),radius:26,y:12)
        .opacity(stage.open || !still ? 1 : 0).offset(x:box.minX,y:box.minY)
        .gesture(DragGesture(minimumDistance:0,coordinateSpace:.global).onChanged { stage.point(row($0.location)) }.onEnded { if let row = row($0.location) { stage.choose(row) } else { stage.point(nil) } },isEnabled:!long)
    }
    /// The bead rides beside the row under the finger. Where several rows can be on at once, each has its own.
    private func rail(_ count:Int,_ at:Int?,_ tops:[CGFloat]) -> some View {
        let long:CGFloat = 22, many = lit.map { lit in (0..<count).filter(lit) } ?? [], spots = many.count > 1 ? many : (stage.hover ?? at).map { [$0] } ?? []
        return ZStack(alignment:.topLeading) {
            Capsule().fill(SheetKit.ink.opacity(0.13)).frame(width:2.5,height:tops[count - 1] - tops[0] + long).offset(x:1.25,y:tops[0] + (tall - long) / 2)
            ForEach(Array(spots.enumerated()),id:\.offset) { _,row in Capsule().fill(SheetKit.tint).frame(width:5,height:long).offset(y:tops[row] + (tall - long) / 2).animation(still ? nil : .spring(response:0.30,dampingFraction:0.68),value:row) }
        }.frame(width:5,alignment:.topLeading).frame(maxWidth:.infinity,alignment:.topTrailing).padding(.trailing,pad + 15).opacity(stage.open ? 1 : 0).allowsHitTesting(false).accessibilityHidden(true)
    }
    private func row(_ at:CGPoint) -> Int? { stage.rows.first { $0.value.contains(at) }.map(\.key).flatMap { enabled($0) ? $0 : nil } }
    private func list(_ rows:SubviewsCollection,_ at:Int?,_ tops:[CGFloat]) -> some View {
        ZStack(alignment:.topLeading) {
            if let on = stage.hover ?? at { RoundedRectangle(cornerRadius:19,style:.continuous).fill(SheetKit.ink.opacity(0.10)).frame(height:tall).padding(.horizontal,pad).offset(y:tops[on]).animation(still ? nil : .spring(response:0.26,dampingFraction:0.76),value:on).opacity(stage.open ? 1 : 0) }
            if rows.count > 1 { rail(rows.count,at,tops) }
            ForEach(Array(heads),id:\.key) { i,name in Text(name).font(.face(.footnote)).foregroundStyle(SheetKit.soft).lineLimit(1).padding(.horizontal,22).frame(height:30).offset(y:tops[i] - 30).opacity(stage.open ? 1 : 0) }
            VStack(spacing:0) {
                ForEach(0..<rows.count,id:\.self) { i in
                    let on = lit?(i) ?? (i == at)
                    HStack(spacing:12) {
                        rows[i].labelStyle(ChoiceLabel()).fontWeight(on ? .medium : .regular).foregroundStyle(SheetKit.ink).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth:.infinity,alignment:.leading)
                    }
                    .padding(.leading,pad + 15).padding(.trailing,pad + 32).frame(height:tall).opacity(!stage.open && i != at ? 0 : enabled(i) ? 1 : 0.4).contentShape(Rectangle())
                    .onGeometryChange(for:CGRect.self) { $0.frame(in:.global) } action:{ stage.rows[i] = $0 }
                    .onTapGesture { stage.choose(i) }.accessibilityElement(children:.combine).accessibilityAddTraits(on ? [.isButton,.isSelected] : .isButton).accessibilityAction { stage.choose(i) }
                    .padding(.top,heads[i] == nil ? 0 : 32).id(i)
                }
            }.padding(.vertical,pad)
        }
    }
}
private struct ChoiceLabel:LabelStyle { func makeBody(configuration:Configuration) -> some View { HStack(spacing:11) { configuration.icon.frame(width:22); configuration.title } } }

// MARK: UIKit

private struct MenuRow { let act:UIAction; var head:String? }
private extension UIMenu {
    var rows:[MenuRow] {
        var out:[MenuRow] = []
        for one in children {
            if let act = one as? UIAction { if !act.attributes.contains(.hidden) { out.append(MenuRow(act:act)) } }
            else if let part = one as? UIMenu { var inner = part.rows; if !inner.isEmpty, !part.title.isEmpty, inner[0].head == nil { inner[0].head = part.title }; out += inner }
        }
        return out
    }
}
extension ChoiceStage {
    /// The same list for what is written as a menu.
    @discardableResult static func present(_ menu:UIMenu,from view:UIView,area:(()->CGRect)? = nil,done:@escaping ()->Void = {}) -> ChoiceStage? {
        let rows = menu.rows; guard !rows.isEmpty else { return nil }
        let heads = Dictionary(uniqueKeysWithValues:rows.indices.compactMap { i in rows[i].head.map { (i,$0) } })
        return present(from:view,area:{ [weak view] in view.map { $0.convert(area?() ?? $0.bounds,to:nil) } }) { stage in
            ChoiceBoard(stage:stage,content:ForEach(rows.indices,id:\.self) { i in
                let act = rows[i].act, words = VStack(alignment:.leading,spacing:1) { Text(verbatim:act.title); if let more = act.subtitle { Text(verbatim:more).font(.face(.caption)).foregroundStyle(SheetKit.soft) } }
                if let image = act.image { Label { words } icon:{ Image(uiImage:image).resizable().scaledToFit().frame(width:21,height:21) } } else { words }
            }.font(.face(.body)),first:{ _ in rows.firstIndex { $0.act.state == .on } },pick:{ _,at in
                if menu.options.contains(.singleSelection) { for (i,row) in rows.enumerated() { row.act.state = i == at ? .on : .off } }
                rows[at].act.performWithSender(view,target:nil); done()
            },enabled:{ !rows[$0].act.attributes.contains(.disabled) },heads:heads,lit:{ rows[$0].act.state == .on })
        } changed:{ _ in }
    }
}
@MainActor private final class ChoiceButton:NSObject {
    var menu:()->UIMenu? = { nil }, turning = false, area:(()->CGRect)?
    let hold = ChoiceHold()
    weak var button:UIButton?
    @objc func open() { _ = unfold() }
    func unfold() -> ChoiceStage? { guard let button, button.isEnabled, let menu = menu() else { return nil }; return ChoiceStage.present(menu,from:button,area:area) { [weak self] in self?.show(menu) } }
    func show(_ menu:UIMenu) {
        guard turning, let button else { return }
        let rows = menu.rows, at = rows.firstIndex { $0.act.state == .on }
        button.configuration?.title = at.map { rows[$0].act.title } ?? button.configuration?.title; button.accessibilityValue = button.configuration?.title
        button.mark(rows.count,at)
    }
    static var key:UInt8 = 0
}
extension UIButton {
    /// Opens the list of choices when pressed. With `turning` the button also carries the chosen title and the dots.
    func unfold(turning:Bool = false,area:(()->CGRect)? = nil,_ menu:@escaping ()->UIMenu?) {
        let kept = objc_getAssociatedObject(self,&ChoiceButton.key) as? ChoiceButton ?? {
            let made = ChoiceButton(); made.button = self; made.hold.open = { [weak made] in made?.unfold() }; made.hold.join(self,tap:false)
            addTarget(made,action:#selector(ChoiceButton.open),for:.primaryActionTriggered); objc_setAssociatedObject(self,&ChoiceButton.key,made,.OBJC_ASSOCIATION_RETAIN); return made
        }()
        kept.menu = menu; kept.turning = turning; kept.area = area
        if turning, let menu = menu() { kept.show(menu) }
    }
    func mark(_ count:Int,_ at:Int?) { configuration?.image = ChoiceMark.image(count,at); configuration?.imagePlacement = .trailing; configuration?.imagePadding = 9 }
}
