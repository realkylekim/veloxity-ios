import Combine
import SwiftUI
import UIKit

/// Where the native look of a program hangs in its window: over the picture, above it, or as a question of the system.
@MainActor final class NativeMount:UIView {
    let state:NativeState
    /// The look has changed, and with it how much room the picture has.
    var turned:(()->Void)?
    private(set) var strip:CGFloat = 0
    /// The question is asked by the system, so the window itself stays out of the way.
    private(set) var quiet = false { didSet { if quiet != oldValue { turned?() } } }
    var covers:Bool { state.shows == .native }
    /// The point in the window of the program where one point on its screen lies.
    var here:((CGPoint)->CGPoint?)?
    private var page:UIHostingController<NativePage>?, row:UIHostingController<NativeRow>?, alert:KitAsk?, asked = false
    private var watch:Set<AnyCancellable> = [], last = CGPoint.zero, commands:[UIKeyCommand] = [], menu:String?, shown:KitMenu?

    struct NativeRow:View { let state:NativeState; var body:some View { NativeStrip(state:state).padding(.horizontal,4).frame(maxWidth:.infinity,maxHeight:.infinity).scrollEdgeEffectHidden().environment(\.firmGlass,true) } }

    init(_ state:NativeState) {
        self.state = state
        super.init(frame:.zero)
        accessibilityIdentifier = "native";
        state.turned = { [weak self] in self?.turn() }
        state.program.$contextMenu.receive(on:DispatchQueue.main).sink { [weak self] in self?.pop($0) }.store(in:&watch)
        state.objectWillChange.receive(on:DispatchQueue.main).sink { [weak self] in self?.learn(); self?.ask(); if let self, wanted != (row != nil) { tooled(); turned?() } }.store(in:&watch)
    }
    required init?(coder:NSCoder) { fatalError() }
    func end() { watch = []; state.end(); alert?.close(); shown?.close(); row?.view.removeFromSuperview(); removeFromSuperview() }

    static func top() -> UIViewController? { var top = UIApplication.shared.homeWindow?.rootViewController; while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }; return top }

    // MARK: Its look

    private func turn() {
        let still = UIAccessibility.isReduceMotionEnabled
        tooled()
        if covers, page == nil {
            let made = UIHostingController(rootView:NativePage(state:state)); made.view.backgroundColor = TideTheme.floating.color; page = made
            // The window already keeps clear of the bars and the keys. While it stands small at the side the system measures wrongly,
            // and what it blurs and pushes up there would still be blurred when it is back.
            made.safeAreaRegions = []
            insertSubview(made.view,at:0); setNeedsLayout(); layoutIfNeeded()
            made.view.alpha = 0; UIView.animate(withDuration:still ? 0 : 0.2,delay:0,options:.curveEaseOut) { made.view.alpha = 1 }
        } else if !covers, let old = page { page = nil; UIView.animate(withDuration:0.15,animations:{ old.view.alpha = 0 }) { _ in old.view.removeFromSuperview() } }
        setNeedsLayout(); learn(); ask(); turned?()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        page?.view.frame = bounds; if row?.view.superview === self { row?.view.frame = CGRect(x:0,y:0,width:bounds.width,height:strip) }
        state.room(bounds.size)
    }
    override func hitTest(_ point:CGPoint,with event:UIEvent?) -> UIView? {
        guard covers || point.y < strip else { last = point; return nil }
        last = point
        guard let hit = super.hitTest(point,with:event) else { return nil }
        return hit === self ? page?.view ?? nil : hit
    }

    // MARK: The tools, in the head of the window where that has the room

    /// The head of the window, which gives its middle away.
    weak var head:UIView? { didSet { if head !== oldValue { tooled(); turned?() } } }
    private var wanted:Bool { !state.dialog && (state.shows == .hybrid || state.shows == .native && (state.role == .files || !state.bars.isEmpty || !state.plan.toolbar.isEmpty)) }
    /// Nothing but its menus: they fit into the head of a small window too.
    var slim:Bool { !state.dialog && state.shows == .native && state.role != .files && state.plan.toolbar.isEmpty && state.plan.find.isEmpty && !state.bars.isEmpty && !state.editing }
    /// Keys need a certain room to be keys for a finger.
    var wants:CGSize { guard state.shows == .native, let pad = state.plan.pads.first(where:\.isPad) else { return .zero }; return CGSize(width:max(280,CGFloat(pad.columns) * 60 + 24),height:CGFloat(pad.rows) * 52 + 190) }
    var tools:UIView? { head != nil && row?.view.superview === head ? row?.view : nil }
    private func tooled() {
        let inside = head != nil && wanted; strip = state.shows == .hybrid && !state.dialog && !inside ? 48 : 0
        if state.headed != inside { state.headed = inside }
        guard inside || strip > 0 else { row?.view.removeFromSuperview(); row = nil; return }
        let made = row ?? UIHostingController(rootView:NativeRow(state:state)); made.safeAreaRegions = []; row = made
        // In a row of its own nothing else lies behind it.
        made.view.backgroundColor = inside ? .clear : TideTheme.floating.color
        let home:UIView = inside ? head! : self; if made.view.superview !== home { made.view.removeFromSuperview(); home.addSubview(made.view); home.setNeedsLayout(); setNeedsLayout() }
    }

    /// Somebody writes in one of its fields.
    var writes:Bool { func holds(_ view:UIView) -> Bool { view.isFirstResponder || view.subviews.contains(where:holds) }; return page.map { holds($0.view) } ?? false || row.map { holds($0.view) } ?? false }

    // MARK: Menus that the program opens by itself

    private func pop(_ next:NativeProgram.ContextMenu?) {
        guard let next else { menu = nil; shown?.close(); shown = nil; return }
        guard next.id != menu else { return }
        menu = next.id
        // A list that asked for it shows it itself.
        guard !state.asking, window != nil else { return }
        let at = covers ? last : here?(next.at) ?? last
        shown = KitMenu.open(self,CGRect(x:min(bounds.width - 2,max(0,at.x)),y:min(bounds.height - 2,max(0,at.y)),width:2,height:2),ended:{ [weak state] in state?.closeMenu() }) { [weak state] in state.map(NativeMenus.popup) ?? KitPage() }
    }

    // MARK: Questions

    private struct Question { let title:String, text:String }
    /// Only words and at most three answers: that is what an alert is for.
    private var question:Question? {
        let plan = state.plan, all = plan.sidebar + plan.content + plan.detail
        guard state.dialog, covers, (1...3).contains(plan.actions.count), plan.menus.isEmpty, plan.toolbar.isEmpty else { return nil }
        var words:[PartNode] = []
        for id in all { guard let node = state[id] else { continue }; switch node.kind { case .label: words.append(node); case .image,.frame,.separator: break; default: return nil } }
        let texts = words.map { $0.text.isEmpty ? $0.name : $0.text }.filter { !$0.isEmpty }
        guard !texts.isEmpty, texts.reduce(0,{ $0 + $1.count }) < 500 else { return nil }
        return texts.count == 1 ? Question(title:"",text:texts[0]) : Question(title:texts[0],text:texts.dropFirst().joined(separator:"\n"))
    }
    private func ask() {
        guard !asked, let question, window != nil, superview?.superview?.isHidden != true, let window else { return }
        asked = true; quiet = true
        let all = state.plan.actions.sorted { ($0.isDefault ? 0 : $0.cancel ? 2 : 1) < ($1.isDefault ? 0 : $1.cancel ? 2 : 1) }
        let answers = all.compactMap { act in state[act.id].map { node in
            KitAsk.Answer(title:CommandSense.title(node.name.isEmpty ? node.tip : node.name),look:act.destructive ? .danger : act.isDefault ? .main : .soft,off:node.off) { [weak self] in
                guard let self else { return }
                state.program.press(act.id); alert = nil
                // The program wants to know more after all, so its window comes back.
                DispatchQueue.main.asyncAfter(deadline:.now() + 1.2) { [weak self] in self?.quiet = false }
            }
        } }
        // The controls of the computer stay above what a program asks.
        let helm = sequence(first:self as UIView,next:\.superview).lazy.compactMap { $0.subviews.first { $0 is ComputerHelm } }.first, host:UIView = helm?.superview ?? window
        alert = KitAsk.open(host,title:question.title.isEmpty ? state.program.tree.roots.first.flatMap { state[$0]?.name } ?? "" : question.title,text:question.text,answers:answers,escape:all.firstIndex(where:\.cancel),over:superview.map { $0.convert($0.bounds,to:host) },waits:{ [weak self, weak host] in
            // The window it belongs to, and the one that belongs to in turn.
            guard let self, let host, let field = sequence(first:self as UIView,next:\.superview).first(where:{ $0 is SeamField }) as? SeamField else { return [] }
            var frames:[CGRect] = [], next = field.windows.values.first { self.isDescendant(of:$0) }?.info.over ?? 0
            while next != 0, frames.count < 8, let one = field.windows[next] { if !one.isHidden { frames.append(one.convert(one.bounds,to:host)) }; next = one.info.over }
            return frames
        },under:helm,style:traitCollection.userInterfaceStyle)
    }

    // MARK: Keys

    /// The keys of the program's own menus work while one writes here, with the command key where it has the control key.
    override var keyCommands:[UIKeyCommand]? { covers ? commands : nil }
    private func learn() {
        guard covers else { commands = []; return }
        var used:Set<String> = []
        // The keys somebody chose come first, and take the place of those the program had.
        let own = state.taste.keys.compactMap { key,keys -> UIKeyCommand? in guard let id = state.id(key), let node = state[id], let (input,flags) = NativeMenus.command(keys), used.insert(keys.lowercased()).inserted else { return nil }; return UIKeyCommand(title:state.title(node),action:#selector(hit(_:)),input:input,modifierFlags:flags,propertyList:id) }
        commands = own + state.program.tree.visible.compactMap { node in
            guard node.kind == .item, !node.keys.isEmpty, !node.off, used.insert(node.keys.lowercased()).inserted, let (input,flags) = NativeMenus.command(node.keys) else { return nil }
            return UIKeyCommand(title:CommandSense.title(node.name),action:#selector(hit(_:)),input:input,modifierFlags:flags,propertyList:node.id)
        }
    }
    @objc private func hit(_ key:UIKeyCommand) { if let id = key.propertyList as? String { state.program.press(id) } }
}

/// The windows of a computer and what they are made of find each other here.
extension SeamField {
    func listen() {
        guard let session, session.link is LinuxLink, screen != nil else { return }
        Task { [weak self,weak session] in
            // The windows come first. What they are made of can follow.
            try? await Task.sleep(for:.milliseconds(400))
            guard let session, let link = await session.part(), let self, self.session === session, screen != nil else { return }
            natives = link.$programs.receive(on:DispatchQueue.main).sink { [weak self,weak link] all in guard let self, let link else { return }; match(all,link) }
        }
    }
    func match(_ all:[UInt32:NativeProgram],_ link:NativeLink) {
        for one in windows.values {
            let program = all[one.id]
            if let mount = one.mount { if mount.state.program !== program { one.mount = nil; mount.end(); settle(one) } }
            guard one.mount == nil, let program, program.kit != .none, !one.info.splash, let session else { continue }
            let state = NativeState(program,link,computer:session.id,name:self.program(one.info)?.id ?? key(one.info),dialog:own(one.info))
            state.session = session
            let mount = NativeMount(state); one.mount = mount
            mount.turned = { [weak self,weak one] in if let self, let one { settle(one) } }
            mount.here = { [weak one] at in guard let one else { return nil }; return CGPoint(x:(at.x - one.info.frame.minX) / one.each,y:(at.y - one.info.frame.minY) / one.each + one.mount!.strip) }
            bend(one)
        }
    }
    private func settle(_ one:SeamWindow) { one.setNeedsLayout(); lay(one,true); dress(); see(); changed?() }
    /// A window that lies across the fold has something else on each side of it.
    func bend(_ one:SeamWindow) {
        guard let mount = one.mount else { return }
        guard let fold, one.content.intersects(fold) else { mount.state.fold = .none; return }
        mount.state.fold = fold.height > fold.width ? .book(x:fold.midX - one.content.minX) : .desk(y:fold.midY - one.content.minY)
    }
    /// The controls at the lower edge of a window leave the place free where the grip lies.
    func dodge(_ one:SeamWindow) {
        guard let state = one.mount?.state else { return }
        let low = CGRect(x:one.content.minX,y:one.content.maxY - 80,width:one.content.width,height:80), over = low.intersection(knob.insetBy(dx:-8,dy:-4)); var next = NativeState.Clear()
        if knob.width > 0, !over.isNull, one.content.width > 300 {
            let last = knob.midX > low.midX, room = last ? low.maxX - knob.minX : knob.maxX - low.minX
            if last != (effectiveUserInterfaceLayoutDirection == .rightToLeft) { next.trailing = room } else { next.leading = room }
        }
        if state.clear != next { state.clear = next }
    }
    /// A dialog as a sheet: at the bottom of a phone, in the middle of a larger screen.
    func sheet(_ one:SeamWindow) -> CGRect? {
        guard let mount = one.mount, mount.covers, own(one.info) else { return nil }
        let room = plan.room, low = room.width < 640, chooser = mount.state.chooser != nil
        let high = min(room.height * (low ? 0.88 : 0.9),chooser ? 640 : max(220,one.info.frame.height / max(1,one.each) * 1.3 + 90)), wide = low ? room.width : min(560,room.width - 40)
        return CGRect(x:room.midX - wide / 2,y:low ? room.maxY - high : room.midY - high / 2,width:wide,height:high)
    }
    /// The ways an app can look, for the menu of its window.
    func looks(_ one:SeamWindow) -> [SeamArrange.Look] {
        guard let state = one.mount?.state else { return [] }
        return [(NativeMode.automatic,"Automatic"),(.native,"Native"),(.hybrid,"Mixed"),(.original,"Original")].map { mode,name in .init(title:ComputerAgent.say(name),on:state.mode == mode) { TouchFeedback.shared.play(.settle); state.mode = mode } }
    }
}
