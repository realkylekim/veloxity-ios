import UIKit

/// Where the groups stand at the side. Only numbers, so that it can be tested.
struct StageRack {
    struct Slot:Equatable { var frame:CGRect, share:CGFloat }
    /// The strip at the side, in the coordinates of the field.
    var strip:CGRect, low = false
    static let gap:CGFloat = 30
    static func wide(_ room:CGRect) -> CGFloat { room.width >= 1000 ? 196 : room.width >= 700 ? 164 : 132 }
    /// `unions` are the places the windows of each group take together. All of them keep their proportions.
    func slots(_ unions:[CGRect],fan:Int? = nil,members:[Int] = [],scroll:CGFloat = 0) -> (slots:[Slot],high:CGFloat) {
        guard !unions.isEmpty else { return ([],0) }
        let wide = strip.width - 30, seen = CGFloat(min(unions.count,5)), tall = max(58,min(150,(strip.height - 24) / max(3,seen) - Self.gap))
        var out:[Slot] = []
        for (n,one) in unions.enumerated() {
            if fan == n { out.append(Slot(frame:CGRect(x:0,y:0,width:wide,height:CGFloat(members[n]) * (tall * 0.8 + 14) - 14),share:0)); continue }
            let share = min(wide / max(1,one.width),tall / max(1,one.height))
            out.append(Slot(frame:CGRect(x:0,y:0,width:one.width * share,height:one.height * share),share:share))
        }
        let high = out.reduce(-Self.gap) { $0 + $1.frame.height + Self.gap }
        // On a phone they stand where a thumb gets to. Elsewhere in the middle.
        var y = high > strip.height - 24 ? strip.minY + 12 - scroll : low ? strip.maxY - high - 34 : strip.midY - high / 2 - 8
        for n in out.indices { out[n].frame.origin = CGPoint(x:strip.midX - out[n].frame.width / 2,y:y); y += out[n].frame.height + Self.gap }
        return (out,high)
    }
}

extension UIView {
    /// Something new must not grow out of nothing because it was made while others move.
    static func performWithoutAnimationValue<T>(_ make:()->T) -> T { var made:T!; performWithoutAnimation { made = make() }; return made }
}

/// What lies over the windows at the side: the signs of their programs, their names, and the hands on them. The windows
/// themselves are the real ones, made small. There is no plate behind them and no frame around them.
final class StageShelf:UIView,UIGestureRecognizerDelegate {
    enum Deed { case pick(UUID), whole(UUID), window(UInt32), join(UUID,CGPoint), carry(UUID,CGPoint), back, shift(UUID,Int), hover(UUID?), scroll(CGFloat), leave }
    struct Card:Equatable { let id:UUID, name:String, icons:[UIImage], count:Int, asks:Bool, works:Bool, frame:CGRect, parts:[Part] }
    struct Part:Equatable { let id:UInt32, frame:CGRect, name:String }
    var act:((Deed)->Void)?, menu:((UUID)->KitPage)?, menued:((UUID?)->Void)?
    /// Over the windows instead of beside them, so a touch next to it puts it away.
    var over = false
    var inner:CGFloat = 1
    private(set) var cards:[Card] = []
    private var tags:[UUID:Tag] = [:], held:(id:UUID,from:CGPoint,out:Bool)?, call:KitMenuCall?, room = CGRect.zero, rolls = false
    private(set) var hovered:UUID?

    init() {
        super.init(frame:.zero)
        accessibilityIdentifier = "stage.shelf"
        let one = UITapGestureRecognizer(target:self,action:#selector(tap(_:))), two = UITapGestureRecognizer(target:self,action:#selector(twice(_:))), pan = UIPanGestureRecognizer(target:self,action:#selector(drag(_:)))
        // A switch must not wait for a second tap that hardly ever comes. The first one opens the group, the second one enlarges.
        two.numberOfTapsRequired = 2; two.delegate = self; one.delegate = self; pan.maximumNumberOfTouches = 1; pan.allowedScrollTypesMask = .all
        for each in [one,two,pan] { addGestureRecognizer(each) }
        addGestureRecognizer(UIHoverGestureRecognizer(target:self,action:#selector(hover(_:))))
        let made = KitMenuCall(self); made.ask = { [weak self] at in guard let self, let card = card(at) else { return nil }; menued?(card.id); return (tags[card.id]?.frame.union(card.frame) ?? card.frame,{ self.menu?(card.id) ?? KitPage() }) }
        made.ended = { [weak self] in self?.menued?(nil) }; made.sided = true; call = made
    }
    required init?(coder:NSCoder) { fatalError() }
    func gestureRecognizer(_ one:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool { one is UITapGestureRecognizer && other is UITapGestureRecognizer }

    func fill(_ next:[Card],_ room:CGRect,rolls:Bool) {
        self.room = room; self.rolls = rolls
        guard next != cards else { return }
        cards = next
        for (id,tag) in tags where !next.contains(where:{ $0.id == id }) { tags[id] = nil; UIView.animate(withDuration:0.16,animations:{ tag.alpha = 0 }) { _ in tag.removeFromSuperview() } }
        for card in next {
            let tag = tags[card.id] ?? { let made = UIView.performWithoutAnimationValue { let one = Tag(); one.alpha = 0; one.set(card,inner:inner,named:false); return one }; tags[card.id] = made; addSubview(made); return made }()
            tag.set(card,inner:inner,named:over || hovered == card.id)
            tag.tapped = { [weak self] in self?.act?(.pick(card.id)) }
            tag.accessibilityCustomActions = [UIAccessibilityCustomAction(name:ComputerAgent.say("Add to this workspace")) { [weak self] _ in self?.act?(.join(card.id,.zero)); return true },
                UIAccessibilityCustomAction(name:ComputerAgent.say("More")) { [weak self] _ in guard let self else { return false }; KitMenu.open(self,card.frame) { self.menu?(card.id) ?? KitPage() }; return true }]
        }
        accessibilityElements = next.compactMap { tags[$0.id] }
    }
    /// The signs go with the windows they belong to.
    func seat(_ id:UUID,_ pose:StagePose,_ size:CGSize) { UIView.performWithoutAnimation { tags[id]?.seat(pose,size,inner) } }
    func tag(_ id:UUID) -> UIView? { tags[id] }
    func name(_ id:UUID?) { hovered = id; for card in cards { tags[card.id]?.set(card,inner:inner,named:over || id == card.id) } }

    // MARK: Hands, a pointer and a Pencil

    func card(_ at:CGPoint) -> Card? { cards.first { $0.frame.insetBy(dx:-12,dy:-14).contains(at) } }
    @objc private func tap(_ tap:UITapGestureRecognizer) {
        let at = tap.location(in:self)
        // The second of two taps is about the group that just went, not about what came into its place.
        if let last, CACurrentMediaTime() - last.1 < 0.4 { return }
        guard let card = card(at) else { act?(.leave); return }
        if let part = card.parts.first(where:{ $0.frame.contains(at) }) { act?(.window(part.id)); return }
        last = (card.id,CACurrentMediaTime()); act?(.pick(card.id))
    }
    private var last:(UUID,CFTimeInterval)?
    @objc private func twice(_ tap:UITapGestureRecognizer) { if let last, CACurrentMediaTime() - last.1 < 0.6 { act?(.whole(last.0)) } }
    @objc private func drag(_ pan:UIPanGestureRecognizer) {
        let at = pan.location(in:self), by = pan.translation(in:self)
        switch pan.state {
        case .began: let from = CGPoint(x:at.x - by.x,y:at.y - by.y); held = pan.numberOfTouches == 0 ? nil : card(from).map { ($0.id,from,false) }
        case .changed:
            guard var now = held else { act?(.scroll(pan.translation(in:self).y)); pan.setTranslation(.zero,in:self); return }
            // Towards the room it is taken out. Along the side it changes its place, or the row rolls when it is longer than the side.
            if !now.out, by.x * inner > 18, abs(by.x) > abs(by.y) * 0.7 || !room.contains(CGPoint(x:at.x,y:room.midY)) { now.out = true; held = now; TouchFeedback.shared.play(.detent) }
            if now.out { act?(.carry(now.id,at)); return }
            if rolls { act?(.scroll(by.y)); pan.setTranslation(CGPoint(x:by.x,y:0),in:self); return }
            guard let mine = cards.firstIndex(where:{ $0.id == now.id }), abs(by.y) > 14 else { return }
            let to = cards.firstIndex { at.y < $0.frame.maxY + StageRack.gap / 2 } ?? cards.count - 1
            if to != mine { TouchFeedback.shared.play(.traitTick); act?(.shift(now.id,to)) }
        default:
            guard let now = held else { return }; held = nil
            if now.out, pan.state == .ended, !room.contains(CGPoint(x:at.x,y:room.midY)) { act?(.join(now.id,at)) } else { act?(.back) }
        }
    }
    @objc private func hover(_ hover:UIHoverGestureRecognizer) {
        let next = hover.state == .began || hover.state == .changed ? card(hover.location(in:self))?.id : nil
        guard next != hovered else { return }
        name(next); act?(.hover(next))
    }
    override func hitTest(_ point:CGPoint,with event:UIEvent?) -> UIView? { isHidden || alpha < 0.01 ? nil : over || card(point) != nil || (last.map { CACurrentMediaTime() - $0.1 < 0.35 } ?? false) ? self : nil }

    /// The signs of the programs in a group and, when asked for, its name.
    private final class Tag:UIView {
        var tapped:(()->Void)?
        private var views:[UIImageView] = [], label = UILabel(), dot = UIView(), shown = false, placed:(StagePose,CGSize,CGFloat)?
        init() {
            super.init(frame:.zero); isUserInteractionEnabled = false; isAccessibilityElement = true; accessibilityTraits = .button
            label.font = .face(forTextStyle:.footnote); label.textColor = .white; label.alpha = 0; label.lineBreakMode = .byTruncatingTail
            label.layer.shadowColor = UIColor.black.cgColor; label.layer.shadowOpacity = 0.7; label.layer.shadowRadius = 4; label.layer.shadowOffset = .zero
            dot.backgroundColor = TideTheme.controlAccent.color; dot.layer.cornerRadius = 4.5; dot.isHidden = true
            addSubview(label); addSubview(dot)
        }
        required init?(coder:NSCoder) { fatalError() }
        override func accessibilityActivate() -> Bool { tapped?(); return true }
        func set(_ card:Card,inner:CGFloat,named:Bool) {
            let pictures = Array(card.icons.prefix(3)), more = views.count != pictures.count
            while views.count > pictures.count { views.removeLast().removeFromSuperview() }
            while views.count < pictures.count { let one = UIImageView(); one.contentMode = .scaleAspectFit; one.layer.shadowColor = UIColor.black.cgColor; one.layer.shadowOpacity = 0.35; one.layer.shadowRadius = 4; one.layer.shadowOffset = CGSize(width:0,height:2); insertSubview(one,at:0); views.append(one) }
            for (view,image) in zip(views,pictures) where view.image !== image { view.image = image }
            // A sign that comes later finds its place at once, also when nothing moves any more.
            if more, let placed { UIView.performWithoutAnimation { seat(placed.0,placed.1,placed.2) } }
            label.text = card.name; label.textAlignment = inner > 0 ? .left : .right; dot.isHidden = !card.asks && !card.works
            accessibilityLabel = card.name; accessibilityValue = [card.count > 1 ? ComputerAgent.say("%lld windows",card.count) : "",card.works ? ComputerAgent.say("A Dot works here") : card.asks ? ComputerAgent.say("Something new") : ""].filter { !$0.isEmpty }.joined(separator:", ")
            if card.works, dot.layer.animation(forKey:"beat") == nil, !UIAccessibility.isReduceMotionEnabled { let beat = CABasicAnimation(keyPath:"opacity"); beat.fromValue = 1; beat.toValue = 0.35; beat.duration = 0.9; beat.autoreverses = true; beat.repeatCount = .infinity; dot.layer.add(beat,forKey:"beat") } else if !card.works { dot.layer.removeAnimation(forKey:"beat") }
            if named != shown { shown = named; UIView.animate(withDuration:0.18) { self.label.alpha = named ? 1 : 0 } }
        }
        func seat(_ pose:StagePose,_ size:CGSize,_ inner:CGFloat) {
            placed = (pose,size,inner)
            let big = size.width * pose.share, tall = size.height * pose.share, side:CGFloat = 30
            alpha = pose.alpha; bounds.size = CGSize(width:max(big,96),height:tall + 40); center = CGPoint(x:pose.x,y:pose.y + 20)
            // At the outer lower corner, half over the edge, where they cover the least of the window.
            let left = (bounds.width - big) / 2, from = inner > 0 ? left - 6 : left + big + 6 - side
            for (n,one) in views.enumerated() { one.frame = CGRect(x:from + CGFloat(n) * 19 * inner,y:tall - side + 11,width:side,height:side); one.layer.zPosition = CGFloat(-n) }
            dot.frame = CGRect(x:inner > 0 ? left + big - 5 : left - 4,y:-4,width:9,height:9)
            let after = CGFloat(max(0,views.count - 1)) * 19 + side + 2
            label.frame = CGRect(x:inner > 0 ? left + after : left + big - after - (bounds.width - after),y:tall + 1,width:bounds.width - after,height:18)
        }
    }
}
