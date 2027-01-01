import GameController
import UIKit

/// What the lower half of a device that stands like a laptop is used for.
enum DeckKind:String,CaseIterable {
    case both, keys, pad, chat, terminal, files
    var title:String { switch self { case .both: "Keyboard and trackpad"; case .keys: "Keyboard"; case .pad: "Trackpad"; case .chat: "Conversation"; case .terminal: "Terminal"; case .files: "Files" } }
    var icon:String { switch self { case .both: "macwindow"; case .keys: "keyboard"; case .pad: "hand.draw"; case .chat: "bubble.left"; case .terminal: "terminal"; case .files: "folder" } }
}

/// How a computer uses a device that folds. The computer, its windows and what is typed never notice: only frames change.
extension ComputerPanel {
    /// Where the fold is while it is bent, in the coordinates of whatever this lies on.
    var crease:CGRect? {
        guard !own, #available(iOS 27.1,*), let window = superview as? UIWindow, window.rootViewController is DuoWorkspace else { return nil }
        return window.reservedRegions(kind:.division).first { $0.frame.intersects(window.bounds) }?.frame
    }
    var posture:FoldLayout {
        guard let window = superview, !own else { return .phone }
        return FoldLayout.resolve(usable:window.bounds.inset(by:window.safeAreaInsets).size,division:crease,compact:window.traitCollection.horizontalSizeClass == .compact,minimumColumn:320)
    }
    /// The part of the device the computer has when it is as large as it gets.
    var ground_:CGRect {
        guard let window = superview else { return .zero }
        // A preview that has one half leaves the other to whatever is there.
        if !own, let left = PreviewStage.shared.rest { return left }
        let all = window.bounds, second = ComputerStage.shared.second != nil
        switch posture {
        case .book:
            guard let crease, second || !fold.spans else { return all }
            return fold.right ? CGRect(x:crease.maxX,y:0,width:all.width - crease.maxX,height:all.height) : CGRect(x:0,y:0,width:crease.minX,height:all.height)
        case .desk:
            guard let crease, deckKind == .chat, !typesForReal else { return all }
            return CGRect(x:0,y:0,width:all.width,height:crease.minY)
        case .spread where second: return CGRect(x:fold.right ? all.midX + 1 : 0,y:0,width:all.width / 2 - 1,height:all.height)
        default: return all
        }
    }
    /// The half that is left for the app itself, or for a second computer.
    var rest_:CGRect? {
        guard let window = superview, level == .full, !PreviewStage.shared.halves else { return nil }
        let mine = ground_, all = window.bounds
        guard mine != all else { return nil }
        if posture == .desk { return CGRect(x:0,y:crease?.maxY ?? mine.maxY,width:all.width,height:all.height - (crease?.maxY ?? mine.maxY)) }
        return fold.right ? CGRect(x:0,y:0,width:(crease?.minX ?? mine.minX - 2),height:all.height) : CGRect(x:crease?.maxX ?? mine.maxX + 2,y:0,width:all.width - (crease?.maxX ?? mine.maxX + 2),height:all.height)
    }
    /// With a real keyboard nobody needs one of glass, so the lower half is free for windows.
    var typesForReal:Bool { GCKeyboard.coalesced != nil }
    var deckKind:DeckKind { fold.kind }
    var hasDeck:Bool { level == .full && posture == .desk && deckKind != .chat && !typesForReal && phase == .person && crease != nil }

    /// Asked in every frame, because a fold is a movement and not an event.
    func refold() {
        let now = PanelFold.Seen(posture:posture,crease:crease,ground:ground_,deck:hasDeck,real:typesForReal,level:level)
        guard now != fold.seen else { return }
        let first = fold.seen == nil; fold.seen = now
        seatDeck()
        NotificationCenter.default.post(name:ComputerStage.moved,object:nil)
        ComputerStage.shared.seatSecond()
        if !first { arrangeAgain() }
    }
    private func seatDeck() {
        guard hasDeck, let crease, let window = superview else {
            if let deck = fold.deck { fold.deck = nil; UIView.animate(withDuration:still ? 0 : 0.22,animations:{ deck.alpha = 0; deck.transform = CGAffineTransform(translationX:0,y:40) }) { _ in deck.removeFromSuperview() } }
            return
        }
        let deck = fold.deck ?? {
            let made = ComputerDeck(self); fold.deck = made; made.alpha = 0; insertSubview(made,belowSubview:shade)
            if hands.isFirstResponder { _ = hands.resignFirstResponder() }
            UIView.animate(withDuration:still ? 0 : 0.28) { made.alpha = 1 }
            return made
        }()
        deck.frame = CGRect(x:0,y:crease.maxY,width:window.bounds.width,height:window.bounds.height - crease.maxY)
        deck.safe = UIEdgeInsets(top:6,left:max(6,window.safeAreaInsets.left),bottom:max(8,window.safeAreaInsets.bottom),right:max(6,window.safeAreaInsets.right))
        deck.set(deckKind)
    }
    func deck(_ kind:DeckKind) { fold.kind = kind; UserDefaults.standard.set(kind.rawValue,forKey:"computer.deck"); TouchFeedback.shared.play(.tab); refold(); fold.deck?.set(kind) }
    /// How much of the panel the deck takes from below, so that everything else stands above the fold.
    var deckHigh:CGFloat { guard hasDeck, let crease, let window = superview else { return 0 }; return window.bounds.height - crease.minY }

    /// The fold as the windows see it: they can lie on both sides of it, and none across.
    func tellFold() {
        guard level == .full, seamed, let crease, !hasDeck, ground_ == superview?.bounds else { field.fold = nil; return }
        field.fold = crease.offsetBy(dx:-free.left,dy:-free.top)
    }
    func foldParts() -> [HelmPart] {
        guard level == .full, !own else { return [] }
        var all:[HelmPart] = [], second = ComputerStage.shared.second != nil
        func item(_ title:String,_ icon:String?,_ on:Bool,_ act:@escaping ()->Void) -> HelmItem { HelmItem(title:say(title),icon:icon,on:on,closes:true) { act() } }
        switch posture {
        case .book:
            all.append(.pick(say("Folded"),[item("One half",nil,!fold.spans || second) { [weak self] in self?.span(false) },item("Both halves",nil,fold.spans && !second) { [weak self] in self?.span(true) }],note:say(fold.spans ? "Windows lie on either side of the fold." : "The other half stays with the conversation.")))
            if !fold.spans || second { all.append(.tiles([HelmItem(title:say("Swap the halves"),icon:"arrow.left.arrow.right") { [weak self] in self?.swap() }])) }
        case .desk where !typesForReal:
            all.append(.chips(say("Lower half"),DeckKind.allCases.map { kind in item(kind.title,kind.icon,kind == deckKind) { [weak self] in self?.deck(kind) } }))
        default: break
        }
        if posture == .book || posture == .spread {
            if second { all.append(.tiles([HelmItem(title:say("Close the second computer"),icon:"xmark") { ComputerStage.shared.beside(nil) }])) }
            else {
                let others = ComputerBook.shared.all.filter { $0.id != session?.id }
                if !others.isEmpty { all.append(.chips(say("Beside this one"),others.map { book in HelmItem(title:book.name,icon:book.icon) { ComputerStage.shared.beside(book.id) } })) }
            }
        }
        second = false
        return all
    }
    private func span(_ on:Bool) { if on { ComputerStage.shared.beside(nil) }; fold.spans = on; UserDefaults.standard.set(on,forKey:"computer.fold.spans"); refold(); go(.full) }
    private func swap() { fold.right.toggle(); UserDefaults.standard.set(fold.right,forKey:"computer.fold.right"); TouchFeedback.shared.play(.settle); refold(); go(.full) }
}

/// What a panel remembers about the fold.
struct PanelFold {
    struct Seen:Equatable { var posture:FoldLayout, crease:CGRect?, ground:CGRect, deck:Bool, real:Bool, level:ComputerPanel.Level }
    var seen:Seen?
    var spans = UserDefaults.standard.bool(forKey:"computer.fold.spans"), right = UserDefaults.standard.bool(forKey:"computer.fold.right")
    var kind = UserDefaults.standard.string(forKey:"computer.deck").flatMap(DeckKind.init) ?? .both
    var deck:ComputerDeck?
}

extension ComputerStage {
    /// Which half the app itself keeps while a computer has the other one: 0 for the first, 1 for the second.
    var homeSide:Int? { guard let panel, panel.level == .full, panel.rest_ != nil else { return nil }; return panel.posture == .desk ? 1 : panel.fold.right ? 0 : 1 }
    /// Another computer in the other half. Both are held by the person, and both go on when the device is closed.
    func beside(_ id:UUID?) {
        if let old = second { second = nil; old.room.leave(); old.view.removeFromSuperview() }
        if let id, panel?.superview != nil {
            let made = ComputerSecond(); made.room.computer = id; second = made
            seatSecond()
        }
        panel?.refold(); panel?.go(.full)
    }
    func seatSecond() {
        guard let second, let panel, let window = panel.superview else { return }
        guard panel.level == .full, let half = panel.rest_ else { second.view.isHidden = true; return }
        second.view.isHidden = false
        if second.view.superview !== window { window.addSubview(second.view) }
        window.bringSubviewToFront(second.view); second.view.frame = half
    }
}
final class ComputerSecond:UINavigationController {
    let room = ComputerRoom()
    init() { super.init(nibName:nil,bundle:nil); viewControllers = [room]; overrideUserInterfaceStyle = .dark }
    required init?(coder:NSCoder) { fatalError() }
}
