import SwiftUI
import UIKit

/// The lower half of a device that stands like a laptop: keys, a trackpad, or a second look at the computer.
final class ComputerDeck:UIView {
    var safe = UIEdgeInsets.zero { didSet { if safe != oldValue { setNeedsLayout() } } }
    private weak var panel:ComputerPanel?
    private(set) var kind:DeckKind?
    private let bar = UIStackView(), keys = DeckKeys(), pad = UIView(), touch = ScreenHands(), terminal = TerminalView()
    private var picks:[DeckKind:KeyCap] = [:], files:UIHostingController<AnyView>?, line:ComputerTerminal?

    init(_ panel:ComputerPanel) {
        self.panel = panel
        super.init(frame:.zero)
        overrideUserInterfaceStyle = .dark; backgroundColor = UIColor(white:0.085,alpha:1); accessibilityIdentifier = "deck"
        bar.spacing = 6; bar.distribution = .fillEqually; bar.semanticContentAttribute = .forceLeftToRight
        for one in DeckKind.allCases {
            let cap = KeyCap(one.icon,icon:true); cap.accessibilityLabel = ComputerAgent.say(one.title); cap.accessibilityIdentifier = "deck." + one.rawValue
            cap.press = { [weak panel] in panel?.deck(one) }; picks[one] = cap; bar.addArrangedSubview(cap)
        }
        let find = KeyCap("command",icon:true); find.accessibilityLabel = ComputerAgent.say("Ask or search"); find.press = { [weak panel] in panel?.palette() }; bar.addArrangedSubview(find)
        let system = KeyCap("globe",icon:true); system.accessibilityLabel = ComputerAgent.say("The keyboard of this device"); system.press = { [weak panel] in panel?.type() }; bar.addArrangedSubview(system)
        pad.backgroundColor = UIColor(white:0.14,alpha:1); pad.layer.cornerRadius = 18; pad.layer.cornerCurve = .continuous
        touch.accessibilityLabel = ComputerAgent.say("Trackpad"); touch.fixed = .trackpad; pad.addSubview(touch)
        for view in [bar,keys,pad,terminal] as [UIView] { addSubview(view) }
        terminal.layer.cornerRadius = 14; terminal.clipsToBounds = true
        // Both move the same pointer.
        touch.twin = panel.hands; panel.hands.twin = touch
        touch.pixels = panel.hands.pixels; touch.moved = panel.hands.moved
        keys.held = panel.hands.keys
        keys.act = { [weak self] key in self?.type(key) }
        keys.watch()
    }
    required init?(coder:NSCoder) { fatalError() }
    private func type(_ key:String) {
        guard kind == .terminal, let line else { panel?.hands.send(key); return }
        let more = keys.held?.names ?? [], name = (more + [key == "\n" ? "enter" : key]).joined(separator:"+")
        keys.held?.used()
        let bytes = more.filter { $0 != "shift" }.isEmpty && key.count == 1 ? Data(key.utf8) : TerminalKeys.bytes(name,application:line.grid.arrowsApplication)
        if let bytes { Task { try? await line.type(bytes) } }
    }
    func set(_ next:DeckKind) {
        for (one,cap) in picks { cap.lit = one == next }
        // The hands of the panel say what there is to press.
        touch.target = panel?.hands.target ?? .none
        if let size = panel?.session?.screen?.size { touch.start(on:size) }
        guard next != kind else { return }
        let last = kind; kind = next
        if next == .terminal { open() } else { terminal.show(nil) }
        if next == .files, let session = panel?.session, session.link.abilities.contains(.files) {
            let made = UIHostingController(rootView:AnyView(ComputerFiles(session:session))); made.overrideUserInterfaceStyle = .dark; made.safeAreaRegions = []; files = made; made.view.layer.cornerRadius = 18; made.view.clipsToBounds = true; addSubview(made.view)
        } else { files?.view.removeFromSuperview(); files = nil }
        layout()
        guard last != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let fade = CATransition(); fade.duration = 0.18; layer.add(fade,forKey:"kind")
    }
    private func open() {
        guard let session = panel?.session else { return }
        if let one = session.terminals.last(where:{ $0.live && $0.status == nil }) { line = one; terminal.fits = true; terminal.show(one); return }
        guard session.link.abilities.contains(.terminal) else { return }
        Task { [weak self] in if let one = try? await ShellTools.open("",session,ComputerAgent.person,title:ComputerAgent.say("Terminal")) { self?.line = one; self?.terminal.fits = true; self?.terminal.show(one) } }
    }
    override func layoutSubviews() { super.layoutSubviews(); layout() }
    private func layout() {
        let room = bounds.inset(by:safe), gap:CGFloat = 6
        guard room.width > 100, room.height > 100, let kind else { return }
        bar.frame = CGRect(x:room.minX,y:room.minY,width:room.width,height:38)
        let below = CGRect(x:room.minX,y:bar.frame.maxY + gap,width:room.width,height:room.height - 38 - gap)
        keys.isHidden = kind == .pad || kind == .files || kind == .chat; pad.isHidden = kind != .both && kind != .pad; terminal.isHidden = kind != .terminal
        switch kind {
        case .both:
            // Wide enough, the trackpad lies beside the keys as on a desk, otherwise below them as on a laptop.
            let high = min(below.height * 0.62,5 * 54)
            keys.frame = CGRect(x:below.minX,y:below.minY,width:below.width,height:high)
            let wide = min(below.width,max(300,below.width * 0.62)); pad.frame = CGRect(x:below.midX - wide / 2,y:below.minY + high + gap,width:wide,height:below.height - high - gap)
        case .keys: keys.frame = below
        case .pad: pad.frame = below
        case .terminal: let high = min(below.height * 0.56,5 * 48); terminal.frame = CGRect(x:below.minX,y:below.minY,width:below.width,height:below.height - high - gap); keys.frame = CGRect(x:below.minX,y:below.maxY - high,width:below.width,height:high)
        case .files: files?.view.frame = below
        case .chat: break
        }
        touch.frame = pad.bounds
    }
}

/// A whole keyboard in the order of a laptop, with everything a computer needs and a phone has no place for.
final class DeckKeys:UIView {
    var act:((String)->Void)?
    weak var held:HeldKeys?
    private struct Key { let name:String, face:String, upper:String, wide:CGFloat }
    private static let rows:[[Key]] = {
        func one(_ low:String,_ up:String) -> Key { Key(name:low,face:low,upper:up,wide:1) }
        func named(_ name:String,_ face:String,_ wide:CGFloat) -> Key { Key(name:name,face:face,upper:"",wide:wide) }
        func letters(_ text:String) -> [Key] { text.map { one(String($0),String($0).uppercased()) } }
        return [[named("escape","esc",1)] + zip("1234567890-=","!@#$%^&*()_+").map { one(String($0),String($1)) } + [named("backspace","⌫",1.5)],
                [named("tab","tab",1.4)] + letters("qwertyuiop") + [one("[","{"),one("]","}"),one("\\","|")],
                [named("ctrl","ctrl",1.7)] + letters("asdfghjkl") + [one(";",":"),one("'","\""),named("enter","⏎",1.7)],
                [named("shift","⇧",2.1)] + letters("zxcvbnm") + [one(",","<"),one(".",">"),one("/","?"),named("up","↑",1),named("delete","del",1.3)],
                [named("super","⌘",1.4),named("alt","alt",1.4),one("`","~"),named("space","",5.4),named("home","home",1.2),named("left","←",1),named("down","↓",1),named("right","→",1),named("end","end",1.2)]]
    }()
    private var caps:[[(Key,KeyCap)]] = [], again:Timer?
    init() {
        super.init(frame:.zero)
        semanticContentAttribute = .forceLeftToRight
        caps = Self.rows.map { row in row.map { key in
            let cap = KeyCap(key.face,icon:false); addSubview(cap)
            if HeldKeys.all.contains(key.name) { cap.addAction(UIAction { [weak self] _ in TouchFeedback.shared.play(.detent); self?.held?.touch(key.name) },for:.touchDown) }
            else {
                // A key works when it goes down, as on every keyboard, and goes on for as long as it is held.
                cap.addAction(UIAction { [weak self] _ in self?.hit(key) },for:.touchDown)
                for event in [UIControl.Event.touchUpInside,.touchUpOutside,.touchCancel,.touchDragExit] { cap.addAction(UIAction { [weak self] _ in self?.again?.invalidate(); self?.again = nil },for:event) }
            }
            cap.accessibilityLabel = key.name
            return (key,cap)
        } }
    }
    required init?(coder:NSCoder) { fatalError() }
    private func hit(_ key:Key) {
        TouchFeedback.shared.play(.detent); send(key)
        again?.invalidate()
        again = Timer.scheduledTimer(withTimeInterval:0.42,repeats:false) { [weak self] _ in MainActor.assumeIsolated { self?.again = Timer.scheduledTimer(withTimeInterval:0.055,repeats:true) { [weak self] _ in MainActor.assumeIsolated { self?.send(key) } } } }
    }
    private func send(_ key:Key) {
        let names = held?.names ?? []
        // Shift alone makes another letter. Together with others it is part of a command.
        if key.upper.count == 1, names == ["shift"] { held?.used(); let was = held?.held["shift"]; if was != nil { held?.forget() }; act?(key.upper); if was == .locked { held?.touch("shift"); held?.touch("shift") }; return }
        act?(key.name == "space" ? " " : key.name == "enter" ? "\n" : key.name)
    }
    private var before:(()->Void)?
    func watch() { before = held?.changed; held?.changed = { [weak self] in self?.before?(); self?.paint() }; paint() }
    private func paint() {
        let up = held?.held["shift"] != nil
        for (key,cap) in caps.joined() { if HeldKeys.all.contains(key.name) { cap.hold = held?.held[key.name] } else if key.upper.count == 1 { cap.setTitle(up ? key.upper : key.face,for:.normal) } }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let gap:CGFloat = 5, high = (bounds.height - gap * CGFloat(caps.count - 1)) / CGFloat(caps.count)
        for (line,row) in caps.enumerated() {
            let all = row.reduce(0) { $0 + $1.0.wide }, one = (bounds.width - gap * CGFloat(row.count - 1)) / all
            var x:CGFloat = 0
            for (key,cap) in row { let wide = key.wide * one; cap.frame = CGRect(x:x,y:CGFloat(line) * (high + gap),width:wide,height:high); x += wide + gap }
        }
    }
}
