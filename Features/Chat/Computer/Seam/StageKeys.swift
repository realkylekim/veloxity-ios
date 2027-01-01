import SwiftUI
import UIKit

/// What keys and several fingers do with the windows of a computer. Everything can be changed, and nothing of it takes away a
/// gesture of the system or a key a program on the computer is likely to want: all of them begin with control and option.
enum StageAct:String,Codable,CaseIterable,Identifiable {
    case next, last, side, stage, overview, deskNext, deskLast, full, first, second
    var id:String { rawValue }
    var title:String { switch self { case .next: "Next workspace"; case .last: "Last workspace"; case .side: "Show the workspaces at the side"; case .stage: "Stage Manager"; case .overview: "All windows"; case .deskNext: "Next desktop"; case .deskLast: "Last desktop"; case .full: "Full screen"; case .first: "Left half"; case .second: "Right half" } }
    fileprivate var usual:String {
        let key = switch self { case .next: "tab"; case .last: "`"; case .side: "down"; case .stage: "s"; case .overview: "up"; case .deskNext: "right"; case .deskLast: "left"; case .full: "f"; case .first: "["; case .second: "]" }
        return "ctrl+alt+" + key
    }
}
enum StageHand:String,Codable,CaseIterable,Identifiable {
    case left, right, up, down
    var id:String { rawValue }
    var title:String { switch self { case .left: "Three fingers to the left"; case .right: "Three fingers to the right"; case .up: "Three fingers up"; case .down: "Three fingers down" } }
    fileprivate var usual:StageAct? { switch self { case .left: .next; case .right: .last; case .up: .overview; case .down: .side } }
}
struct StageKeys:Codable,Equatable {
    private var keys:[String:String] = [:], hands:[String:String] = [:]
    static let changed = Notification.Name("xythera.computer.stagekeys")
    /// An empty one was taken away on purpose.
    func key(_ act:StageAct) -> String { keys[act.rawValue] ?? act.usual }
    func act(_ hand:StageHand) -> StageAct? { hands[hand.rawValue].map(StageAct.init) ?? hand.usual }
    func act(_ key:String) -> StageAct? { key.isEmpty ? nil : StageAct.allCases.first { self.key($0) == key } }
    mutating func set(_ act:StageAct,_ key:String) { keys[act.rawValue] = key == act.usual ? nil : key }
    mutating func set(_ hand:StageHand,_ act:StageAct?) { hands[hand.rawValue] = act == hand.usual ? nil : act?.rawValue ?? "" }
    /// "ctrl+alt+x", always in this order.
    static func name(_ key:String,_ held:UIKeyModifierFlags) -> String { ([(UIKeyModifierFlags.control,"ctrl"),(.alternate,"alt"),(.shift,"shift"),(.command,"super")].filter { held.contains($0.0) }.map(\.1) + [key]).joined(separator:"+") }
    enum Doubt:Equatable { case bare, system, taken(StageAct) }
    /// Why a combination cannot be used. The system keeps some of them, and one without a held key would be missing in every text.
    func doubt(_ key:String,for act:StageAct) -> Doubt? {
        let parts = key.split(separator:"+",omittingEmptySubsequences:false).map(String.init), held = Set(parts.dropLast())
        guard held.contains("ctrl") || held.contains("alt") || held.contains("super") else { return .bare }
        if held.contains("super"), !held.contains("ctrl"), ["tab","space"," ","h","q","`","escape"].contains(parts.last ?? "") || held.contains("shift") && ["3","4","5"].contains(parts.last ?? "") { return .system }
        // Control and one letter is how a terminal is spoken to.
        if held == ["ctrl"] { return .bare }
        if let other = self.act(key), other != act { return .taken(other) }
        return nil
    }
    static func words(_ key:String) -> String {
        let signs = ["ctrl":"⌃","alt":"⌥","shift":"⇧","super":"⌘","left":"←","right":"→","up":"↑","down":"↓","tab":"⇥","enter":"⏎","escape":"⎋","backspace":"⌫","space":"␣"," ":"␣"]
        return key.split(separator:"+",omittingEmptySubsequences:false).map { signs[String($0)] ?? String($0).uppercased() }.joined()
    }
    private static let place = "computer.stage.keys"
    @MainActor static var now:StageKeys = UserDefaults.standard.data(forKey:place).flatMap { try? JSONDecoder().decode(StageKeys.self,from:$0) } ?? StageKeys() { didSet { guard now != oldValue else { return }; if let data = try? JSONEncoder().encode(now) { UserDefaults.standard.set(data,forKey:place) }; UIMenuSystem.main.setNeedsRebuild() } }
}

// MARK: Keys and fingers on a panel

extension ComputerPanel {
    func stageHands() {
        let edges = [UIRectEdge.left,.right].map { edge -> UIScreenEdgePanGestureRecognizer in let one = UIScreenEdgePanGestureRecognizer(target:self,action:#selector(stageEdge(_:))); one.edges = edge; one.delegate = fromEdge; addGestureRecognizer(one); return one }
        fromEdge.wants = { [weak self] one in guard let self, self.stages else { return false }; return edges.firstIndex(where:{ $0 === one }).map { self.field.staged && ($0 == 0) == (self.field.inwards > 0) && !self.field.beside_ } ?? true }
        let three = UIPanGestureRecognizer(target:self,action:#selector(stageThree(_:))); three.minimumNumberOfTouches = 3; three.maximumNumberOfTouches = 3; three.delegate = fromEdge; addGestureRecognizer(three)
        hands.dragged = { [weak self] at in guard let self else { return }; field.hovers(at.map { self.field.convert($0,from:self.hands) }) }
        field.stage.follows = { [weak self] in self?.session?.hands.map { $0 != ComputerAgent.person } ?? false }
        field.stage.beside = { [weak self] in self?.session?.hands == ComputerAgent.person && ComputerAgent.shared.busy }
    }
    private var stages:Bool { seamed && level == .full && !field.solo && phase == .person }
    func stage(_ act:StageAct) {
        guard stages else { return }
        switch act {
        case .next: field.stageStep(1)
        case .last: field.stageStep(-1)
        case .side: if field.staged { field.beside_ ? field.stageShow(.hidden) : field.reveal(!field.stage.called) } else { field.stageTurn(true) }
        case .stage: field.stageTurn(!field.staged)
        case .overview: field.overview(!field.views.on)
        case .deskNext: field.go(field.spaces.current + 1)
        case .deskLast: field.go(field.spaces.current - 1)
        case .full: if let one = field.windows[field.front] { field.act(one,.flip) }
        case .first,.second: if let one = field.windows[field.front] { field.act(one,.spot(field.plan(of:one).halves[act == .first ? 0 : 1])) }
        }
    }
    @objc private func stageEdge(_ pan:UIScreenEdgePanGestureRecognizer) {
        guard stages, field.staged, pan.state == .began || pan.state == .ended else { return }
        let left = pan.edges == .left
        guard left == (field.inwards > 0) else { return }
        if pan.state == .began { field.reveal(true) } else if pan.velocity(in:self).x * (left ? 1 : -1) < -200 { field.reveal(false) }
    }
    @objc private func stageThree(_ pan:UIPanGestureRecognizer) {
        guard stages, pan.state == .ended else { return }
        let by = pan.translation(in:self), speed = pan.velocity(in:self), x = by.x + speed.x * 0.08, y = by.y + speed.y * 0.08
        guard max(abs(x),abs(y)) > 60 else { return }
        let hand:StageHand = abs(x) > abs(y) ? x < 0 ? .left : .right : y < 0 ? .up : .down
        if let act = StageKeys.now.act(hand) { stage(act) }
    }
    func stageKeys() { IconSheet.top(self)?.present(SheetKit.host(StageKeysSheet()),animated:true) }
}
/// Several fingers and the edge come before what one finger does on the computer.
final class StageFirst:NSObject,UIGestureRecognizerDelegate {
    /// Only where the side can come from.
    var wants:((UIGestureRecognizer)->Bool)?
    func gestureRecognizerShouldBegin(_ one:UIGestureRecognizer) -> Bool { wants?(one) ?? true }
    func gestureRecognizer(_ one:UIGestureRecognizer,shouldBeRequiredToFailBy other:UIGestureRecognizer) -> Bool { one is UIScreenEdgePanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer) && other is UIPanGestureRecognizer }
}

// MARK: The sheet

struct StageKeysSheet:View {
    @State private var keys = StageKeys.now
    @State private var asks:StageAct?
    @State private var fault = ""
    @Environment(\.dismiss) private var dismiss
    private func say(_ key:String) -> String { ComputerAgent.say(key) }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:26) {
                    part("With a keyboard") {
                        ForEach(StageAct.allCases) { act in
                            Button { fault = ""; withAnimation(.easeOut(duration:0.16)) { asks = asks == act ? nil : act } } label:{
                                row(act.title) { Text(verbatim:asks == act ? say("Press the new keys") : keys.key(act).isEmpty ? say("None") : StageKeys.words(keys.key(act))).foregroundStyle(asks == act ? SheetKit.tint : SheetKit.soft).monospacedDigit() }
                            }.buttonStyle(.plain)
                            if asks == act {
                                HStack(spacing:14) {
                                    Text(verbatim:fault.isEmpty ? say("Hold control, option or command and press a key.") : fault).font(.face(.footnote)).foregroundStyle(fault.isEmpty ? SheetKit.soft : SheetKit.tint)
                                    Spacer(minLength:8)
                                    Button { keys.set(act,""); asks = nil } label:{ Text(verbatim:say("Take away")).font(.face(.footnote)).foregroundStyle(SheetKit.ink) }.buttonStyle(.plain)
                                }.padding(.horizontal,18).padding(.bottom,12).background { KeyCatcher { take($0,act) }.frame(width:1,height:1).opacity(0.01) }.transition(.opacity)
                            }
                            if act != StageAct.allCases.last { SheetKit.line.frame(height:0.5).padding(.leading,18) }
                        }
                    }
                    part("With three fingers") {
                        ForEach(StageHand.allCases) { hand in
                            KitMenuButton(name:say(hand.title),load:{ KitPage(groups:[StageAct.allCases.map { act in KitItem(title:say(act.title),mark:keys.act(hand) == act ? .chosen : .none) { keys.set(hand,act) } },[KitItem(title:say("Nothing"),mark:keys.act(hand) == nil ? .chosen : .none) { keys.set(hand,nil) }]]) }) {
                                row(hand.title) { Text(verbatim:say(keys.act(hand)?.title ?? "Nothing")).foregroundStyle(SheetKit.soft).lineLimit(1) }
                            }
                            if hand != StageHand.allCases.last { SheetKit.line.frame(height:0.5).padding(.leading,18) }
                        }
                    }
                    if keys != StageKeys() { Button { withAnimation(.easeOut(duration:0.18)) { keys = StageKeys(); asks = nil } } label:{ Text(verbatim:say("As it was at first")).font(.face(.body)).foregroundStyle(SheetKit.tint).frame(maxWidth:.infinity,minHeight:48) }.buttonStyle(.plain) }
                }.padding(.horizontal,20).padding(.vertical,12).frame(maxWidth:620).frame(maxWidth:.infinity)
            }
            .background(SheetKit.paper.ignoresSafeArea())
            .navigationTitle(say("Shortcuts and gestures")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button { dismiss() } label:{ Image(icon:"xmark") }.accessibilityLabel(L10n.string("Close",table:.common)) } }
        }
        .onChange(of:keys) { _,next in StageKeys.now = next; TouchFeedback.shared.play(.detent) }
    }
    private func part<V:View>(_ title:String,@ViewBuilder _ rows:()->V) -> some View {
        VStack(alignment:.leading,spacing:8) {
            Text(verbatim:say(title)).font(.face(.footnote)).foregroundStyle(SheetKit.soft).padding(.leading,18)
            VStack(spacing:0) { rows() }.background(SheetKit.plate,in:RoundedRectangle(cornerRadius:SheetKit.corner,style:.continuous))
        }
    }
    private func row<V:View>(_ title:String,@ViewBuilder _ end:()->V) -> some View {
        HStack(spacing:12) { Text(verbatim:say(title)).foregroundStyle(SheetKit.ink).multilineTextAlignment(.leading); Spacer(minLength:12); end() }.font(.face(.body)).padding(.horizontal,18).padding(.vertical,13).frame(minHeight:48).contentShape(Rectangle())
    }
    private func take(_ key:String,_ act:StageAct) {
        switch keys.doubt(key,for:act) {
        case .bare: fault = say("Hold control, option or command and press a key.")
        case .system: fault = say("The system uses these keys itself.")
        case .taken(let other): fault = ComputerAgent.say("Already used for “%@”.",say(other.title))
        case nil: keys.set(act,key); withAnimation(.easeOut(duration:0.16)) { asks = nil }
        }
    }
}
/// Listens to a real keyboard for the next combination.
private struct KeyCatcher:UIViewRepresentable {
    let took:(String)->Void
    func makeUIView(context:Context) -> Ear { let one = Ear(); one.took = took; DispatchQueue.main.async { _ = one.becomeFirstResponder() }; return one }
    func updateUIView(_ one:Ear,context:Context) { one.took = took }
    final class Ear:UIView {
        var took:((String)->Void)?
        override var canBecomeFirstResponder:Bool { true }
        override func pressesBegan(_ presses:Set<UIPress>,with event:UIPressesEvent?) {
            for key in presses.compactMap(\.key) { if let name = ScreenHands.special[key.keyCode] ?? key.charactersIgnoringModifiers.first.map({ String($0).lowercased() }) { took?(StageKeys.name(name,key.modifierFlags)) } }
        }
    }
}
