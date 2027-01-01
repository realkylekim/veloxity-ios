import SwiftUI
import UIKit

/// Every program there is, under the thumb: the search lies at the bottom, and what is used most comes first.
struct SeamLauncher:View {
    @ObservedObject var session:ComputerSession
    @State var shelf:SeamShelf
    let open:(String)->Void, keep:(SeamShelf)->Void, close:()->Void, dress:(SeamProgram)->Void
    @State private var text = ""
    /// Counts up when pictures got ready, so that the grid asks for them again.
    @State private var drawn = 0
    @FocusState private var writing:Bool
    @Environment(\.accessibilityReduceMotion) private var still
    private func say(_ key:String) -> String { ComputerAgent.say(key) }
    private var found:[SeamProgram] { SeamProgram.search(session.programs,text) }
    /// Windows gives no list, but opens what is asked for by name.
    private var named:Bool { session.link is WindowsLink && !typed.isEmpty }
    private var typed:String { text.trimmingCharacters(in:.whitespaces) }
    private func some(_ ids:[String]) -> [SeamProgram] { ids.compactMap { id in session.programs.first { $0.id == id } } }

    var body:some View {
        VStack(spacing:0) {
            ScrollView {
                LazyVStack(alignment:.leading,spacing:18) {
                    if session.programs.isEmpty { ProgressView().frame(maxWidth:.infinity).padding(.vertical,40) }
                    else if !text.isEmpty {
                        if found.isEmpty, named {
                            Button { open(typed) } label:{ Text(verbatim:ComputerAgent.say("Open “%@”",typed)).font(.face(.body)).frame(maxWidth:.infinity,minHeight:52).background(Color(uiColor:TideTheme.ink.color).opacity(0.1),in:RoundedRectangle(cornerRadius:16,style:.continuous)) }.buttonStyle(Press())
                        } else if found.isEmpty { Text(verbatim:ComputerAgent.say("No app is called “%@”.",text)).font(.face(.subheadline)).foregroundStyle(Color(uiColor:TideTheme.secondary.color)).frame(maxWidth:.infinity).padding(.vertical,32) } else { grid(found) }
                    } else {
                        // A few programs need no order, they are all seen at once. What was opened last comes first.
                        if session.programs.count <= 12 { let first = some(shelf.loved + shelf.recent.filter { !shelf.loved.contains($0) }); grid(first + session.programs.filter { one in !first.contains { $0.id == one.id } }) } else {
                        part("Opened last",some(shelf.recent)); part("Favourites",some(shelf.loved))
                        ForEach(SeamProgram.Group.allCases,id:\.self) { group in part(nil,session.programs.filter { $0.group == group },SeamText.name(group)) }
                        }
                    }
                }.padding(.horizontal,16).padding(.vertical,18)
            }.scrollDismissesKeyboard(.interactively)
            HStack(spacing:10) {
                Image(icon:"magnifyingglass").foregroundStyle(Color(uiColor:TideTheme.secondary.color))
                TextField(say("Search apps"),text:$text).font(.face(.body)).focused($writing).submitLabel(.go).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .onSubmit { if text.isEmpty { return }; if let one = found.first { open(one.id) } else if named { open(typed) } }.accessibilityIdentifier("seam.search")
                Button { if text.isEmpty { close() } else { text = "" } } label:{ Image(icon:"xmark").frame(width:44,height:44).contentShape(Rectangle()) }.accessibilityLabel(L10n.string(text.isEmpty ? "Close" : "Clear",table:.common))
            }.padding(.leading,16).padding(.trailing,4).frame(minHeight:52).background(Color(uiColor:TideTheme.ink.color).opacity(0.07),in:Capsule()).padding(12)
        }
        .foregroundStyle(Color(uiColor:TideTheme.ink.color))
        .onReceive(NotificationCenter.default.publisher(for:SeamIcon.ready)) { _ in drawn += 1 }
    }
    @ViewBuilder private func part(_ key:String?,_ list:[SeamProgram],_ title:String = "") -> some View {
        if !list.isEmpty {
            VStack(alignment:.leading,spacing:10) {
                Text(verbatim:key.map(say) ?? title).font(.face(.footnote)).foregroundStyle(Color(uiColor:TideTheme.secondary.color)).accessibilityAddTraits(.isHeader)
                grid(list)
            }
        }
    }
    private func grid(_ list:[SeamProgram]) -> some View {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:76,maximum:110),spacing:8,alignment:.top)],spacing:12) {
            ForEach(list) { one in let _ = drawn
                Button { open(one.id) } label:{
                    VStack(spacing:3) {
                        Group { if let image = SeamIcon.image(one,session.id) { Image(uiImage:image).resizable().interpolation(.high).scaledToFit() } else { Color.clear } }.frame(width:64,height:64)
                        Text(verbatim:one.name).font(.face(.caption)).lineLimit(2).multilineTextAlignment(.center)
                    }.frame(maxWidth:.infinity,minHeight:98,alignment:.top).contentShape(Rectangle())
                }
                .buttonStyle(Press())
                .accessibilityHint(one.about.isEmpty ? one.kind : one.about)
                .contextMenu {
                    let loved = shelf.loved.contains(one.id), pinned = shelf.row(session.programs).contains { $0.id == one.id }
                    Button { shelf.love(one.id,!loved); keep(shelf) } label:{ Label { Text(verbatim:say(loved ? "Remove from favourites" : "Add to favourites")) } icon:{ Image(icon:loved ? "star.slash" : "star") } }
                    Button { shelf.pin(one.id,!pinned,session.programs); keep(shelf) } label:{ Label { Text(verbatim:say(pinned ? "Remove from the bar" : "Keep in the bar")) } icon:{ Image(icon:pinned ? "pin.slash" : "pin") } }
                    Button { dress(one) } label:{ Label { Text(verbatim:say("Change the icon")) } icon:{ Image(icon:"paintbrush") } }
                }
            }
        }
    }
    private struct Press:ButtonStyle { func makeBody(configuration:Configuration) -> some View { configuration.label.scaleEffect(configuration.isPressed ? 0.94 : 1).animation(.easeOut(duration:0.12),value:configuration.isPressed) } }
}

/// The glass the launcher comes up on. It grows out of the row it belongs to.
final class SeamDrawer:UIView {
    private let glass = UIVisualEffectView(effect:glassMaterial()), shade = UIControl()
    private var host:UIHostingController<SeamLauncher>?
    private(set) var on = false
    var closed:(()->Void)?
    /// Nobody asked for it, it came up because nothing was open.
    var offered = false
    /// What it covers does not shine through its glass.
    weak var under:UIView?
    /// Free room above the bottom edge or the keyboard.
    var area = CGRect.zero { didSet { if area != oldValue, on { UIView.animate(withDuration:0.26,delay:0,options:[.beginFromCurrentState,.curveEaseOut]) { self.seat() } } } }
    init() {
        super.init(frame:.zero)
        overrideUserInterfaceStyle = .dark; isHidden = true; accessibilityViewIsModal = true
        shade.backgroundColor = UIColor.black.withAlphaComponent(0.35); shade.isAccessibilityElement = false
        shade.addAction(UIAction { [weak self] _ in self?.close() },for:.touchUpInside)
        glass.contentView.clipsToBounds = true; glass.contentView.layer.cornerCurve = .continuous; glass.contentView.layer.cornerRadius = 28; glass.roundGlass(28)
        if UIAccessibility.isReduceTransparencyEnabled { glass.contentView.backgroundColor = TideTheme.floating.color }
        addSubview(shade); addSubview(glass)
    }
    required init?(coder:NSCoder) { fatalError() }
    private var many = 0
    /// With a few programs it is only as high as they need.
    private func few(_ wide:CGFloat) -> CGFloat { guard many > 0, many <= 12 else { return .infinity }; let across = max(1,Int((wide - 24) / 84)); return CGFloat((many + across - 1) / across) * 110 + 104 }
    private func seat() { shade.frame = bounds; let wide = min(560,area.width - 16), high = min(620,area.height * 0.82,few(wide)); glass.bounds = CGRect(x:0,y:0,width:wide,height:max(160,high)); glass.center = CGPoint(x:area.midX,y:area.maxY - glass.bounds.height / 2 - 8); host?.view.frame = glass.bounds }
    override func layoutSubviews() { super.layoutSubviews(); if glass.transform == .identity { seat() } }
    func open(_ session:ComputerSession,_ shelf:SeamShelf,_ start:@escaping (String)->Void,_ keep:@escaping (SeamShelf)->Void) {
        guard !on else { return }
        on = true; isHidden = false; many = session.programs.count
        UIView.animate(withDuration:0.16) { self.under?.alpha = 0 }
        let made = UIHostingController(rootView:SeamLauncher(session:session,shelf:shelf,open:{ [weak self] id in TouchFeedback.shared.play(.confirm); self?.close(); start(id) },keep:keep,close:{ [weak self] in self?.close() },dress:{ [weak self] one in IconSheet.show(one,session.id,from:self) }))
        made.view.backgroundColor = .clear; made.safeAreaRegions = []
        host?.view.removeFromSuperview(); host = made; glass.contentView.addSubview(made.view)
        glass.transform = .identity; seat()
        shade.alpha = 0; glass.alpha = 0
        if !UIAccessibility.isReduceMotionEnabled { glass.transform = CGAffineTransform(translationX:0,y:glass.bounds.height * 0.24).scaledBy(x:0.94,y:0.94) }
        UIView.animate(withDuration:0.34,delay:0,usingSpringWithDamping:0.9,initialSpringVelocity:0,options:[.allowUserInteraction]) { self.shade.alpha = 1; self.glass.alpha = 1; self.glass.transform = .identity }
        UIAccessibility.post(notification:.screenChanged,argument:made.view)
    }
    func close() {
        guard on else { return }
        on = false; offered = false; endEditing(true); closed?()
        UIView.animate(withDuration:0.2) { self.under?.alpha = 1 }
        UIView.animate(withDuration:0.18,delay:0,options:[.beginFromCurrentState,.curveEaseOut]) { self.shade.alpha = 0; self.glass.alpha = 0; if !UIAccessibility.isReduceMotionEnabled { self.glass.transform = CGAffineTransform(translationX:0,y:40) } } completion:{ _ in guard !self.on else { return }; self.isHidden = true; self.glass.transform = .identity; self.host?.view.removeFromSuperview(); self.host = nil }
    }
    override func accessibilityPerformEscape() -> Bool { close(); return true }
}
