import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Whoever takes what is said over the picture of a computer.
@MainActor protocol ComputerListener:UIViewController { func tell(_ text:String) async -> Bool }
extension NativeWorkspace:ComputerListener {}

/// What the control of a computer does, and what its panel offers for the kind of computer that is shown.
extension ComputerPanel {
    func reach() {
        // A touch beside the panel only puts it away. It never reaches the computer.
        shade.isHidden = true; shade.accessibilityElementsHidden = true
        shade.addAction(UIAction { [weak self] _ in self?.helm.show(.grip) },for:.touchDown)
        helm.turned = { [weak self] face in self?.shade.isHidden = face != .panel && face != .tell; self?.setNeedsLayout() }
        helm.offer = { [weak self] in self?.parts() ?? [] }
        // Menus end above the keyboard, and above the row that is all there is with a real one.
        KitMenu.floor = { [weak self] window in guard let self, window === self.window, level == .full else { return 0 }; return max(board,hands.rowHigh) }
        helm.act = { [weak self] deed in
            guard let self else { return }
            switch deed {
            case .take: take()
            case .back:
                _ = hands.resignFirstResponder()
                if own { give() } else if agent.busy { give() } else { give(); end() }
            case .pause: agent.pause()
            case .resume: give()
            case .stop: end()
            case .keys: type()
            case .windows: field.overview(!field.views.on)
            case .small: if own { ComputerScenes.home(self) } else { go(.float) }
            }
        }
    }
    /// Who has this computer. In the app itself that is the same for all of them. A window of its own only asks about its own.
    var phase:ComputerAgent.Phase {
        guard own else { return agent.phase }
        guard let session, session.state == .on else { return .idle }
        if session.hands == ComputerAgent.person { return .person }
        if agent.phase == .paused { return .paused }
        return session.hands != nil || agent.phase == .working && agent.current == session.id ? .working : .idle
    }
    func take() { if own { if let session { agent.hold(session.id); show(session) } } else { agent.takeOver(session?.id) } }
    func give() { if own { if agent.phase == .paused { agent.resume() }; if let session { agent.release(session.id); show(session) } } else { agent.resume() } }
    func end() { if own { ComputerScenes.close(self) } else { ComputerStage.shared.close() } }
    /// The conversation below, if there is one. Under a page of settings nobody would see what became of the words.
    var room_:(any ComputerListener)? {
        var one:UIResponder? = input
        // A window of its own has no conversation. The one in the app is meant then.
        if one == nil, let window = own ? UIApplication.shared.homeWindow : window, window.rootViewController?.presentedViewController == nil { one = Self.find(GlassInput.self,window) }
        while let now = one { if let found = now as? any ComputerListener { return found }; one = now.next }
        return nil
    }
    func tell(_ text:String) async -> Bool {
        guard let room = room_ else { return false }
        // Asked to do something, the Dot gets its hands back.
        if phase == .person || phase == .paused { give() }
        return await room.tell(text)
    }
    private var top:UIViewController? {
        guard var top = window?.rootViewController else { return nil }
        while let next = top.presentedViewController { top = next }
        return top
    }

    // MARK: The panel

    private func parts() -> [HelmPart] {
        guard let session else { return [] }
        let person = phase == .person, can = session.link.abilities, screen = source == .screen ? session.screen : nil
        var all:[HelmPart] = []
        if person, screen != nil {
            let ways = [(HandWay.touch,"Touch","hand.tap"),(.trackpad,"Trackpad","hand.draw"),(.fine,"Precise","scope")]
            all.append(.pick("",ways.map { way,title,icon in HelmItem(title:say(title),icon:icon,on:hands.way == way,closes:false) { [weak self] in
                guard let self else { return }
                hands.way = way
                if way == .fine { near(1.5) }
                show(session); helm.show(.panel)
            } },note:say(hands.way == .touch ? "Press where you point. Hold for the menu, hold and move to drag." : hands.way == .trackpad ? "Move the pointer from anywhere. Tap to press, two fingers to scroll." : "The pointer moves slowly and the picture is enlarged.")))
        }
        all += shapes(session); all += foldParts()
        // Where to look: the desktop and every terminal, and the ways to open another.
        var places:[HelmItem] = session.screen == nil ? [] : [HelmItem(title:say(session.seam == nil ? "Screen" : "Apps"),icon:"display",on:source == .screen) { [weak self] in self?.look(.screen) }]
        places += session.terminals.filter { $0.live || !$0.isEmpty }.map { one in HelmItem(title:title(one),icon:"terminal",on:source == .terminal(one.id)) { [weak self] in self?.look(.terminal(one.id)) } }
        if places.count > 1 { all.append(.chips(say("Shown"),places)) }
        if let screen, person, !seamed, windows.of == session.id, !windows.list.isEmpty {
            all.append(.chips(say("Open windows"),windows.list.map { one in HelmItem(title:one.title,icon:"macwindow",on:one.front) { [weak self] in self?.raise(one.id) } }))
            _ = screen
        }
        if screen != nil, !seamed { find() }

        // The web servers in it, each a press away from its page.
        if session.link is LinuxLink { all.append(.chips(say("Websites"),LocalServers.shared.servers(of:session.id).filter { $0.state != .stopped }.map { one in
            HelmItem(title:(one.title.isEmpty ? one.kind.displayName : one.title) + " " + String(one.port),icon:"eye") { PreviewDesk.shared.open(one.address,on:one.computer) }
        })) }

        var tiles:[HelmItem] = []
        func tile(_ name:String,_ icon:String,_ act:@escaping ()->Void) { tiles.append(HelmItem(title:say(name),icon:icon,act:act)) }
        if person, let screen, ClipWay.chosen.sends, UIPasteboard.general.hasStrings { tile("Paste","doc.on.clipboard") { [weak self] in if let text = UIPasteboard.general.string { self?.paste(text,screen) } } }
        if person, case .terminal(let id) = source, UIPasteboard.general.hasStrings, let one = session.terminals.first(where:{ $0.id == id && $0.live }) { tile("Paste","doc.on.clipboard") { if let text = UIPasteboard.general.string { Task { try? await one.type(Data(text.utf8)) } } } }
        if person, can.contains(.files) { tile("Files","folder") { [weak self] in self?.files() } }
        if person, can.contains(.terminal) { tile("New terminal","terminal") { [weak self] in Task { if let made = try? await ShellTools.open("",session,ComputerAgent.person,title:self?.say("Terminal") ?? "") { self?.look(.terminal(made.id)); self?.type() } } } }
        if session.screen == nil, session.picture == nil, can.contains(.screen) { tile("Open the desktop","display") { [weak self] in Task { _ = try? await session.show(); self?.look(.screen) } } }
        if person, !seamed, let screen, windows.of != session.id { _ = screen; tile("Next window","rectangle.on.rectangle") { [weak self] in self?.hands.send("alt+tab") } }
        if let screen, zoom > 1.02 { _ = screen; tile("Show all of it","viewfinder") { [weak self] in self?.view(1,.zero) } }
        if session.link is LinuxLink {
            tile("System","gearshape") { [weak self] in self?.system() }
            if !session.boxed, !own { tile("Snapshot","camera") { [weak self] in self?.keep() } }
        }
        if ComputerScenes.possible, !session.boxed, !own { tile("Open in its own window","macwindow") { ComputerScenes.open(session.id) } }
        if teaches { tile(teaching == nil ? "Show a Dot how" : "Done showing",teaching == nil ? "eyes" : "checkmark") { [weak self] in self?.teach() } }
        tile("Ask or search","magnifyingglass") { [weak self] in self?.palette() }
        all.append(.tiles(tiles))
        if person, session.screen != nil { all.append(clipParts()) }

        if person, !seamed, let screen {
            let now = screen.size, here = fitting, sizes = [(say("This device"),here),("1280 × 800",CGSize(width:1280,height:800)),("1920 × 1080",CGSize(width:1920,height:1080))]
            all.append(.pick(say("Size of the desktop"),sizes.map { name,size in HelmItem(title:name,icon:nil,on:abs(size.width - now.width) < 5 && abs(size.height - now.height) < 5,closes:false) { [weak self] in
                guard let self else { return }
                fits[session.id] = size == here
                if !screen.resize(width:Int(size.width),height:Int(size.height)) { news.show(say("This computer does not let its size be changed."),stays:false) }
                view(1,.zero); later(0.7) { [weak self] in if self?.helm.face == .panel { self?.helm.show(.panel) } }
            } },note:""))
        }
        let others = agent.sessions.filter { $0.id != session.id }.compactMap { other in ComputerBook.shared[other.id].map { book in HelmItem(title:book.name,icon:book.icon) { [weak self] in guard let self else { return }; if own { ComputerScenes.open(other.id); return }; agent.current = other.id; if person { agent.takeOver(other.id) } } } }
        all.append(.chips(say("Other computers"),others))
        return all
    }
    /// The desktop in the shape of what is free here, large enough to work with.
    private var fitting:CGSize {
        // Our own desktop is drawn for this. Others need more room before their windows fit.
        let size = canvasRoom.size, share = max(1,session?.link is LinuxLink ? 640 / max(1,min(size.width,wideSide)) : 800 / max(1,min(size.width,size.height)))
        return CGSize(width:Int(size.width * share) & ~3,height:Int(size.height * share) & ~3)
    }
    /// The shorter side of the device, whatever the keyboard leaves of it.
    private var wideSide:CGFloat { min(bounds.width,bounds.height) }
    /// The Linux on this device takes the shape of what it is seen on, also when that is turned.
    var takesShape:Bool { if let session, session.link is LinuxLink, fits[session.id] != false, session.screen != nil, source == .screen { true } else { false } }
    /// With the keyboard up it is as high as what is left, so its windows make room by themselves and nothing has to be moved.
    func refit() {
        fitted?.cancel()
        guard level == .full, phase == .person, takesShape, !seamed, let session else { return }
        let one = DispatchWorkItem { [weak self] in
            guard let self, level == .full, phase == .person, let screen = session.screen, canvasRoom.width > 100 else { return }
            let to = fitting
            if abs(to.width - screen.size.width) > 5 || abs(to.height - screen.size.height) > 5 { _ = screen.resize(width:Int(to.width),height:Int(to.height)); unzoom() }
        }
        fitted = one; DispatchQueue.main.asyncAfter(deadline:.now() + 0.3,execute:one)
    }
    private func unzoom() { if zoom != 1 { view(1,.zero) } }
    func later(_ seconds:Double = 0.12,_ body:@escaping ()->Void) { DispatchQueue.main.asyncAfter(deadline:.now() + seconds,execute:body) }

    // MARK: Windows

    struct Windows { struct One { let id:DotValue, title:String, front:Bool }; var of:UUID?, list:[One] = [], asking = false }
    /// The agent of the Linux on this device knows its windows by name. Asked only when the panel opens.
    private func find() {
        guard let session, let agent = (session.link as? LinuxLink)?.agent, !windows.asking else { return }
        windows.asking = true
        Task {
            defer { windows.asking = false }
            guard let answer = try? await agent.call("window.list",seconds:4) else { return }
            let list = answer.items.compactMap { one -> Windows.One? in let title = one["title"].string; return title.isEmpty ? nil : .init(id:one["id"],title:title,front:one["active"].isOn) }
            let same = windows.of == session.id && windows.list.map(\.title) == list.map(\.title)
            windows.of = session.id; windows.list = list
            if !same, helm.face == .panel { helm.show(.panel) }
        }
    }
    private func raise(_ id:DotValue) { guard let agent = (session?.link as? LinuxLink)?.agent else { return }; Task { _ = try? await agent.call("window.show",["id":id]) } }

    // MARK: Pages that open from here

    func files() { guard let session, let top else { return }; top.present(UIHostingController(rootView:ComputerFiles(session:session)),animated:true) }
    func system() {
        guard let id = session?.id, let top else { return }
        top.present(UIHostingController(rootView:SystemSheet(id:id)),animated:true)
    }
    private func keep() {
        guard let session, let top, let computer = ComputerBook.shared[session.id] else { return }
        guard let host = top.view.window else { return }
        KitAsk.open(host,title:say("Take a snapshot?"),text:say("The computer restarts for it, so open programs end. What is not saved is lost."),answers:[.init(title:say("Keep and restart"),look:.main,act:{ [weak self] in
            guard let self else { return }
            let desktop = session.screen != nil, agent = agent
            ComputerStage.shared.between = true
            let picture = freeze()
            news.show(say("Taking a snapshot"),stays:true)
            Task {
                var fault:Error?
                do {
                    await agent.close(computer.id)
                    // Also when it could not be kept, the computer comes back.
                    do { _ = try await LinuxDisk.shared.snapshot(computer.id,name:Date().formatted(date:.abbreviated,time:.shortened)) } catch { fault = error }
                    let next = try await agent.connect(computer)
                    if desktop { _ = try await next.show() } else { _ = try await ShellTools.open("",next,ComputerAgent.person,title:ComputerAgent.say("Terminal")) }
                    agent.takeOver(computer.id)
                } catch { fault = fault ?? error }
                ComputerStage.shared.between = false
                self.thaw(picture)
                guard let fault else { TouchFeedback.shared.play(.success); return }
                if let host = self.top?.view.window { KitAsk.open(host,title:computer.name,text:ComputerText.fault(fault),answers:[.init(title:L10n.string("OK",table:.common),look:.main)],style:.dark) }
            }
        }),.init(title:L10n.string("Cancel",table:.common))],style:.dark)
    }
    /// The last picture stays, darker, so that it is clear that it rests and does not hang.
    private func freeze() -> UIView? {
        _ = hands.resignFirstResponder(); hands.target = .none
        helm.show(.grip); helm.isUserInteractionEnabled = false
        // What comes back takes the size it had.
        wasAwake = false
        guard let picture = stage.snapshotView(afterScreenUpdates:false) else { return nil }
        picture.frame = stage.bounds; picture.isUserInteractionEnabled = false
        stage.addSubview(picture)
        let dim = UIView(frame:picture.bounds); dim.backgroundColor = .black; dim.alpha = 0; picture.addSubview(dim)
        UIView.animate(withDuration:0.25) { dim.alpha = 0.5 }
        return picture
    }
    private func thaw(_ picture:UIView?) {
        helm.isUserInteractionEnabled = true
        UIView.animate(withDuration:0.3,delay:0.7) { picture?.alpha = 0 } completion:{ _ in picture?.removeFromSuperview() }
    }
}

/// One quiet line at the top that says whose turn it is, and goes away when it has been read.
final class HelmNews:UIView {
    private let glass = UIVisualEffectView(effect:glassMaterial()), label = UILabel()
    private var area = CGRect.zero, away:DispatchWorkItem?, on = false
    init() {
        super.init(frame:.zero)
        isUserInteractionEnabled = false; alpha = 0
        label.font = .face(forTextStyle:.footnote); label.textColor = TideTheme.ink.color; label.textAlignment = .center; label.lineBreakMode = .byTruncatingTail; label.adjustsFontForContentSizeCategory = true; label.maximumContentSizeCategory = .accessibilityMedium
        glass.contentView.clipsToBounds = true; glass.contentView.layer.cornerCurve = .continuous
        addSubview(glass); glass.contentView.addSubview(label)
    }
    required init?(coder:NSCoder) { fatalError() }
    func show(_ text:String,stays:Bool) {
        guard text != label.text || stays != on && stays else { return }
        let news = text != label.text
        label.text = text; on = stays
        away?.cancel()
        layout()
        guard !text.isEmpty else { fade(0); return }
        if news { UIAccessibility.post(notification:.announcement,argument:text) }
        fade(1)
        guard !stays else { return }
        let one = DispatchWorkItem { [weak self] in self?.fade(0) }
        away = one; DispatchQueue.main.asyncAfter(deadline:.now() + 3.2,execute:one)
    }
    private func fade(_ to:CGFloat) {
        let still = UIAccessibility.isReduceMotionEnabled
        UIView.animate(withDuration:to > 0 ? 0.26 : 0.2,delay:0,options:[.beginFromCurrentState,.curveEaseOut]) { self.alpha = to; self.transform = to > 0 || still ? .identity : CGAffineTransform(translationX:0,y:-10) }
    }
    func fit(_ next:CGRect) { if next != area { area = next; layout() } }
    private func layout() {
        let size = label.intrinsicContentSize, wide = min(area.width - 40,size.width + 30), high = max(32,size.height + 14)
        bounds.size = CGSize(width:max(0,wide),height:high); center = CGPoint(x:area.midX,y:area.minY + high / 2)
        glass.frame = bounds; label.frame = bounds.insetBy(dx:14,dy:0)
        glass.roundGlass(high / 2); glass.contentView.layer.cornerRadius = high / 2
        glass.contentView.backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? TideTheme.floating.color : .clear
    }
}

/// The settings of the Linux on this device over the computer itself, so nothing has to be left to change something.
struct SystemSheet:View {
    let id:UUID
    @State private var path:[SystemHome.Page] = []
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack(path:$path) {
            page { SystemHome(id:id) { path.append($0) } }
                .navigationTitle(ComputerAgent.say("System")).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button { dismiss() } label:{ Image(icon:"xmark") }.accessibilityLabel(L10n.string("Close",table:.common)) } }
                .navigationDestination(for:SystemHome.Page.self) { one in
                    page {
                        switch one {
                        case .packages: SystemPackages(id:id)
                        case .general, .network, .accounts, .look: SystemSettings(id:id,page:one)
                        default: SystemParts(id:id,page:one)
                        }
                    }.navigationTitle(one.title).navigationBarTitleDisplayMode(.inline)
                }
        }
    }
    private func page<V:View>(@ViewBuilder _ view:()->V) -> some View { ScrollView { view().padding(.horizontal,16).padding(.vertical,12).frame(maxWidth:720).frame(maxWidth:.infinity) }.background(SheetKit.paper.ignoresSafeArea()).tint(SheetKit.tint) }
}
