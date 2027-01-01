import Combine
import GameController
import SwiftUI
import UIKit

/// One control of a program for the views that show it. Only the views of what changed are drawn again.
@MainActor final class NativeBox:ObservableObject { @Published private(set) var count = 0; fileprivate func news() { count += 1 } }

/// A window of a program, on its way to being shown with the controls of this device: what it is made of, how much of that
/// is understood, and where everything goes on a screen of this size.
@MainActor final class NativeState:ObservableObject {
    let program:NativeProgram, computer:UUID, name:String
    weak var link:NativeLink?, session:ComputerSession?
    let dialog:Bool
    /// What kind of program it is. It is known by its name, or by what it is made of once that is there.
    @Published private(set) var profile:ProgramProfile
    var role:ProgramKnowledge.Role? { profile.role }
    /// How somebody wants its controls.
    @Published var taste:ControlTaste { didSet { guard taste != oldValue else { return }; TasteStore.shared.save(taste,computer,name); names = nil; soon(0) } }
    /// Its controls are being arranged and do nothing else.
    @Published var editing = false
    @Published private(set) var measure = KitMeasure()
    /// The tools stand in the head of its window.
    @Published var headed = false
    struct Clear:Equatable { var leading:CGFloat = 0, trailing:CGFloat = 0 }
    /// Room at the lower corners that somebody else needs.
    @Published var clear = Clear()
    /// The files of the computer, for a program that shows files.
    private(set) lazy var files:FilesModel? = role == .files && !dialog ? session.flatMap { FilesDesk.can($0) ? FilesModel(self,$0) : nil } : nil
    private var names:(count:Int,keys:[String:String],ids:[String:String])?, shape = 0
    @Published private(set) var plan = NativePlan()
    @Published private(set) var shows = NativeChoice.Presentation.original
    /// Why it is shown the way it is.
    private(set) var reason = ""
    /// The switch of an editor for the numbers of its lines.
    @Published private(set) var numbered:String?
    @Published var level = NativePlan.Level.content
    var mode:NativeMode { didSet { guard mode != oldValue else { return }; NativeTaste.save(mode,computer,name); wait = nil; fixed = true; begin(); soon() } }
    private(set) var report = CapabilityDetector.Report()
    private(set) var size = CGSize.zero
    var fold = NativeFold.none { didSet { if fold != oldValue { soon() } } }
    /// The way it is shown has changed.
    var turned:(()->Void)?
    private var boxes:[String:NativeBox] = [:], watch:Set<AnyCancellable> = [], queued = false, wait:Date?, open = false, fixed = false

    init(_ program:NativeProgram,_ link:NativeLink,computer:UUID,name:String,dialog:Bool) {
        self.program = program; self.link = link; self.computer = computer; self.name = name; self.dialog = dialog
        profile = ProgramProfile(role:ProgramKnowledge.role(program.program) ?? ProgramKnowledge.role(name)); taste = TasteStore.shared.load(computer,name)
        mode = NativeTaste.load(computer,name)
        program.changedIDs.sink { [weak self] ids in
            guard let self else { return }
            for id in ids { boxes[id]?.news() }
            // Which page is in front and what the status says is not a matter of one control.
            if ids.contains(where:{ [.tabs,.status].contains(program.tree[$0]?.kind) }) { objectWillChange.send() }
            soon()
        }.store(in:&watch)
        begin()
    }
    /// Nobody looks into a program whose own picture is wanted.
    private func begin() {
        let next = mode != .original
        guard next != open else { return }
        open = next; next ? program.open() : program.leave()
    }
    func end() { if role == .files, session != nil { files?.end() }; watch = []; if open { program.leave() }; if shows == .hybrid { program.bare(false) } }
    func box(_ id:String) -> NativeBox { if let box = boxes[id] { return box }; let made = NativeBox(); boxes[id] = made; return made }
    subscript(_ id:String) -> PartNode? { program.contextMenu?.tree[id] ?? program.tree[id] }
    /// Items of a menu that was called up are in a small tree of their own.
    func tree(_ id:String) -> PartTree { if let menu = program.contextMenu?.tree, menu[id] != nil { return menu }; return program.tree }
    /// This menu was asked for by one of our lists, which shows it itself.
    var asking = false
    func closeMenu() { DispatchQueue.main.asyncAfter(deadline:.now() + 0.3) { [weak self] in self?.asking = false; self?.program.closeMenu() } }

    var compact:Bool { size.width < 640 }
    private var large:Bool { UITraitCollection.current.preferredContentSizeCategory.isAccessibilityCategory }
    func room(_ next:CGSize) { guard abs(next.width - size.width) > 0.5 || abs(next.height - size.height) > 0.5 else { return }; size = next; soon(0) }

    /// The room its tools really have in the head of the window. What does not fit whole goes into the menu beside them.
    var line:CGFloat = 0 { didSet { if abs(line - oldValue) > 1 { soon() } } }
    private func fitting(_ ids:[String]) -> Int {
        var at:CGFloat = 0
        for (i,id) in ids.enumerated() {
            let size = key(id).flatMap { taste.sizes[$0] } ?? .regular, field = [PartNode.Kind.entry,.search,.combo,.label,.spin].contains(self[id]?.kind ?? .button)
            at += field ? 130 : max(40,measure.touch - 2) * (size == .small ? 0.86 : size == .large ? 2.2 : 1)
            if i > 0, self[id]?.group != self[ids[i - 1]]?.group { at += 8 }
            if at > line + 1 { return i }
        }
        return ids.count
    }
    private func soon(_ after:Double = 0.03) {
        guard !queued else { return }
        queued = true
        DispatchQueue.main.asyncAfter(deadline:.now() + after) { [weak self] in self?.queued = false; self?.think() }
    }
    private func think() {
        guard size.width > 40 else { return }
        guard mode != .original else { go(.original,"Keep the original window."); return }
        guard program.tree.count > 0 else { return }
        shape += 1; names = nil
        if profile.role == nil { let next = ProgramProfile.detect(program.tree,program:program.program); if next != profile { profile = next } }
        if role == .editor || role == .ide { let next = program.tree.visible.first { [.item,.check].contains($0.kind) && $0.v != .none && CommandSense.read($0) == .lineNumbers }?.id; if next != numbered { numbered = next } }
        sizeUp()
        report = CapabilityDetector.detect(program.tree,dialog:dialog,texts:program.texts)
        let input = GCMouse.current != nil ? NativeInput.pointer : .touch
        // The page for files does not need the forty controls of the program's own.
        var choice = dialog && chooser != nil ? NativeChoice(presentation:.native,reason:"Files have a page of their own.") : choose(mode,fit:report.fit,sizeClass:compact ? .compact : .regular,input:input,program:role == nil ? "" : program.program)
        // Nor does it matter that a narrow window of the program leaves some of them out: the files are read from the disk.
        if choice.presentation == .hybrid, mode != .hybrid, !dialog, files != nil { choice = NativeChoice(presentation:.native,reason:"Files have a page of their own.") }
        // While a window is being built it is incomplete for a moment. It does not flicker between two looks for that.
        if choice.presentation != shows, shows != .original || choice.presentation == .hybrid, !fixed {
            if let wait { if Date.now.timeIntervalSince(wait) < 0.7 { soon(0.2); return } } else { wait = .now; soon(0.3); return }
        }
        fixed = false
        wait = nil
        // Questions of a program are asked as sheets, also when its window keeps its own look.
        let shown = dialog && mode == .hybrid && report.fit == .whole ? .native : choice.presentation
        var next = AdaptiveLayoutEngine.plan(program.tree,size:size,sizeClass:compact ? .compact : .regular,accessibility:large,fold:fold,program:program.program,dialog:dialog,rows:program.rows,taste:taste)
        // In the head of the window the name and the buttons need their part of the line.
        if headed {
            let room = line > 0 ? max(1,fitting(next.toolbar)) : max(2,Int((size.width - 330 - (next.find.isEmpty ? 0 : 60)) / max(40,measure.touch)))
            if next.toolbar.count > room { next.overflow = Array(next.toolbar.dropFirst(room)) + next.overflow; next.toolbar = Array(next.toolbar.prefix(room)) }
        }
        if next != plan { plan = next; if case .stack(let levels) = next.navigation, !levels.contains(level) { level = .content } }
        if boxes.count > program.tree.count + 200 { boxes = boxes.filter { program.tree[$0.key] != nil } }
        go(shown,choice.reason)
    }
    private func go(_ next:NativeChoice.Presentation,_ why:String) {
        reason = why
        guard next != shows else { return }
        let was = shows; shows = next
        if was == .hybrid || next == .hybrid { program.bare(next == .hybrid) }
        turned?()
    }

    private func sizeUp() {
        let large = max(1,UIFontMetrics(forTextStyle:.body).scaledValue(for:100) / 100)
        let density = taste.density ?? SeamDensity.choose(size,textScale:large,pointer:GCMouse.current != nil,previous:shape > 1 ? measure.density : nil)
        let next = KitMeasure(density:density,touch:max(36,CGFloat(taste.touch))); if next != measure { measure = next }
    }

    // MARK: Names that stay

    /// Numbers of controls are new each time a program starts. What somebody chose is kept by what a control is.
    private func learn() -> (count:Int,keys:[String:String],ids:[String:String]) {
        if let names { return names }
        var keys:[String:String] = [:], ids:[String:String] = [:]
        keys = TasteStore.keys(program.tree.visible,program.tree); for (id,key) in keys where ids[key] == nil { ids[key] = id }
        let made = (shape,keys,ids); names = made; return made
    }
    func key(_ id:String) -> String? { if let key = learn().keys[id] { return key }; return self[id].flatMap { CommandSense.read($0)?.rawValue } }
    func id(_ key:String) -> String? { learn().ids[key] }
    /// What somebody calls it, and otherwise what the program calls it.
    func title(_ node:PartNode) -> String { if let key = key(node.id), let name = taste.names[key], !name.isEmpty { return name }; return CommandSense.title([node.name,node.tip,node.text].first { !$0.isEmpty } ?? "") }
    func icon(_ node:PartNode) -> String? { if let key = key(node.id), let icon = taste.icons[key] { return icon }; return CommandSense.read(node)?.glyph ?? NativeIcons.drawn(node.icon) }
    /// Presses the control that somebody gave to a gesture. Says whether there is one.
    @discardableResult func press(key:String?) -> Bool { guard let key, let id = id(key), let node = self[id], !node.off else { return false }; TouchFeedback.shared.play(.confirm); program.press(id); return true }
    /// A finger that stays does what somebody chose for it, once the thing below it is chosen.
    func press(hold ready:@autoclosure ()->Bool) -> Bool { guard let key = taste.hold, id(key) != nil, ready() else { return false }; Task { try? await Task.sleep(for:.milliseconds(180)); press(key:key) }; return true }
    /// How many things are chosen in its lists.
    var chosen:Int { program.rows.values.reduce(0) { $0 + $1.items.values.filter(\.on).count } }

    // MARK: What the pages of a notebook hide

    /// Whether something lies on a page that is not the one in front.
    func covered(_ id:String) -> Bool {
        var at = id
        for _ in 0..<64 {
            guard let up = program.tree.parent(of:at) else { return false }
            if up.kind == .tabs, let n = up.n, n >= 0 { let pages = program.tree.children(of:up.id); if let mine = pages.firstIndex(of:at), mine != n { return true } }
            at = up.id
        }
        return false
    }
    func inBar(_ id:String) -> Bool { var at = id; while let up = program.tree.parent(of:at) { if up.kind == .toolbar { return true }; at = up.id }; return false }
    var bars:[String] { program.tree.visible.filter { $0.kind == .menubar && !program.tree.children(of:$0.id).isEmpty }.map(\.id) }
    /// The item of the menus that has these keys.
    func item(_ keys:String) -> PartNode? { program.tree.visible.first { $0.kind == .item && !$0.off && $0.keys.lowercased() == keys } }
    /// A window for choosing a file. It has a page of its own instead of forty small controls.
    var chooser:PartNode? { program.tree.visible.first { $0.kind == .file && !program.tree.children(of:$0.id).isEmpty } }
}
