import UIKit

/// What is in a menu, laid out by what it needs: pictures of what is used all the time on top, then groups of lines. The names
/// decide how wide it is, and a very long one goes on in a second line instead of being cut off.
@MainActor final class KitMenuPage:UIScrollView {
    private var data = KitPage(), places:[(frame:CGRect,item:KitItem?,view:UIView)] = [], waits = false
    private let lens = UIView(), dots = KitDots(), backs:Bool, fade = CAGradientLayer()
    private(set) var full = CGSize(width:120,height:52), lit:Int?
    /// Nothing means the way back.
    var picked:((KitItem?)->Void)?
    var first:UIView? { places.first?.view }

    init(_ data:KitPage,back:Bool,waits:Bool,most:CGSize) {
        backs = back; super.init(frame:.zero)
        showsVerticalScrollIndicator = false; showsHorizontalScrollIndicator = false; contentInsetAdjustmentBehavior = .never; delaysContentTouches = false; alwaysBounceVertical = false
        lens.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.1); lens.layer.cornerCurve = .continuous; lens.alpha = 0; lens.isUserInteractionEnabled = false
        self.waits = waits; build(data,most)
        fade.colors = [UIColor.clear.cgColor,UIColor.black.cgColor,UIColor.black.cgColor,UIColor.clear.cgColor]
    }
    required init?(coder:NSCoder) { fatalError() }
    func show(_ next:KitPage,most:CGSize) { waits = false; lit = nil; build(next,most) }

    private func build(_ next:KitPage,_ most:CGSize) {
        data = next; for view in subviews { view.removeFromSuperview() }; places = []; lens.alpha = 0; addSubview(lens)
        guard !waits || backs else { full = CGSize(width:120,height:52); addSubview(dots); dots.frame = CGRect(origin:.zero,size:full); return }
        let side:CGFloat = 8, lines = next.groups.flatMap { $0 }, icons = lines.contains { $0.icon != nil || $0.picture != nil }
        let body = UIFont.face(forTextStyle:.subheadline), small = UIFont.face(forTextStyle:.footnote)
        func wide(_ text:String,_ font:UIFont) -> CGFloat { ceil((text as NSString).size(withAttributes:[.font:font]).width) }
        let start:CGFloat = icons ? 44 : 14
        let keys = lines.map { max($0.keys.isEmpty ? 0 : wide($0.keys,small) + 20,$0.page != nil ? 28 : 0,$0.mark == .on || $0.mark == .off ? 50 : $0.mark != .none ? 34 : 0) }.max() ?? 0
        var width = (zip(lines,lines.map { wide($0.title,body) }).map { start + $1 + ($0.keys.isEmpty && $0.page == nil && $0.mark == .none ? 14 : keys + 8) }.max() ?? 0) + side * 2
        width = max(width,CGFloat(next.quick.count) * 52 + side * 2,!next.title.isEmpty ? wide(next.title,body) + 90 : 0,waits ? 180 : 0)
        width = min(most.width,max(lines.isEmpty && next.quick.isEmpty ? 120 : 188,width)).rounded(.up)
        let right = effectiveUserInterfaceLayoutDirection == .rightToLeft
        var y = side
        func put(_ view:UIView,_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ parent:UIView? = nil) { let all = parent?.bounds.width ?? width; view.frame = CGRect(x:right ? all - x - w : x,y:y,width:w,height:h); (parent ?? self).addSubview(view) }
        func label(_ text:String,_ font:UIFont,_ color:UIColor) -> UILabel { let one = UILabel(); one.text = text; one.font = font; one.textColor = color; one.numberOfLines = 2; one.textAlignment = right ? .right : .left; return one }
        func image(_ name:String?,_ picture:UIImage?,_ size:CGFloat) -> UIImageView { let one = UIImageView(image:picture ?? name.flatMap { glyph($0,withConfiguration:UIImage.SymbolConfiguration(pointSize:size,weight:.regular)) }); one.contentMode = picture == nil ? .center : .scaleAspectFit; return one }
        func speak(_ view:UIView,_ item:KitItem) {
            view.isAccessibilityElement = true; view.accessibilityLabel = item.title; view.accessibilityValue = item.mark == .on ? ComputerAgent.say("On") : item.mark == .off ? ComputerAgent.say("Off") : nil; view.accessibilityHint = item.note
            view.accessibilityTraits = [.button]; if item.off { view.accessibilityTraits.insert(.notEnabled) }; if item.mark == .chosen { view.accessibilityTraits.insert(.selected) }
            view.accessibilityIdentifier = "kit.item"
        }
        if backs {
            let view = KitMenuLine(); put(view,side,y,width - side * 2,40)
            let arrow = image(right ? "chevron.right" : "chevron.left",nil,14); arrow.tintColor = TideTheme.secondary.color; put(arrow,4,0,28,40,view)
            put(label(next.title,.face(forTextStyle:.headline),TideTheme.ink.color),36,0,width - side * 2 - 44,40,view)
            view.isAccessibilityElement = true; view.accessibilityTraits = .button; view.accessibilityLabel = L10n.string("Back",table:.computer)
            place(view,nil); y += 44
        }
        if waits { put(dots,0,y,width,44); y += 44 }
        if !next.quick.isEmpty {
            let each = (width - side * 2) / CGFloat(next.quick.count)
            for (at,item) in next.quick.enumerated() {
                let view = KitMenuLine(); put(view,side + CGFloat(at) * each,y,each,58)
                let icon = image(item.icon,item.picture,19); icon.tintColor = item.danger ? .systemRed : TideTheme.ink.color; put(icon,0,6,each,26,view)
                let name = label(item.title,.face(forTextStyle:.caption2),TideTheme.secondary.color); name.textAlignment = .center; name.numberOfLines = 1; name.adjustsFontSizeToFitWidth = true; name.minimumScaleFactor = 0.75; put(name,2,34,each - 4,18,view)
                view.alpha = item.off ? 0.42 : 1; speak(view,item); place(view,item)
            }
            y += 62
        }
        for (at,group) in next.groups.filter({ !$0.isEmpty }).enumerated() {
            if at > 0 || !next.quick.isEmpty { let line = UIView(); line.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.07); put(line,side + 12,y + 4,width - side * 2 - 24,1); y += 9 }
            for item in group {
                let end:CGFloat = item.keys.isEmpty && item.page == nil && item.mark == .none ? 14 : keys + 8, room = width - side * 2 - start - end
                let title = label(item.title,body,item.danger ? .systemRed : TideTheme.ink.color), high = max(40,ceil(title.sizeThatFits(CGSize(width:room,height:200)).height) + 18), noted = item.off && item.note != nil
                let note = noted ? label(item.note!,.face(forTextStyle:.caption1),TideTheme.secondary.color) : nil, more = note.map { ceil($0.sizeThatFits(CGSize(width:width - side * 2 - start - 14,height:80)).height) + 4 } ?? 0
                let view = KitMenuLine(); put(view,side,y,width - side * 2,high + more)
                let icon = image(item.icon,item.picture,17); icon.tintColor = item.danger ? .systemRed : TideTheme.ink.color
                if icons { put(icon,10,0,24,high,view) }
                put(title,start,0,room,high,view); if let note { put(note,start,high - 8,width - side * 2 - start - 14,more,view) }
                let stop = width - side * 2
                if item.page != nil { let arrow = image(right ? "chevron.left" : "chevron.right",nil,12); arrow.tintColor = TideTheme.secondary.color; put(arrow,stop - 30,0,24,high,view) }
                else if item.mark == .on || item.mark == .off { let pill = KitPill(item.mark == .on,right); put(pill,stop - 38,(high - 18) / 2,30,18,view) }
                else if item.mark == .chosen { let check = image("checkmark",nil,14); check.tintColor = TideTheme.controlAccent.color; put(check,stop - 32,0,24,high,view) }
                else if !item.keys.isEmpty { let text = label(item.keys,small,TideTheme.secondary.color); text.textAlignment = right ? .left : .right; text.numberOfLines = 1
                    // The signs of the two delete keys are drawn far smaller than the others.
                    if item.keys.contains(where:{ "⌦⌫".contains($0) }), let font = text.font {
                        let signs = NSMutableAttributedString(string:item.keys,attributes:[.font:font,.foregroundColor:TideTheme.secondary.color])
                        for (at,sign) in Array(item.keys.utf16).enumerated() where sign == 0x2326 || sign == 0x232B { signs.addAttribute(.font,value:UIFont.systemFont(ofSize:font.pointSize + 2),range:NSRange(location:at,length:1)) }
                        text.attributedText = signs; text.textAlignment = right ? .left : .right
                    }
                    put(text,stop - keys - 4,0,keys - 6,high,view)
                }
                if item.off { title.textColor = TideTheme.secondary.color; icon.alpha = 0.55 }
                speak(view,item); place(view,item); y += high + more
            }
        }
        if let hint = next.hint {
            let text = label(hint,small,TideTheme.secondary.color); text.numberOfLines = 0; let high = ceil(text.sizeThatFits(CGSize(width:width - side * 2 - 28,height:200)).height)
            put(text,side + 14,y + 6,width - side * 2 - 28,high); y += high + 14
        } else if next.isEmpty, !waits { let text = label(ComputerAgent.say("Nothing here"),small,TideTheme.secondary.color); text.textAlignment = .center; put(text,side,y,width - side * 2,36); y += 36 }
        full = CGSize(width:width,height:min(most.height,y + side)); contentSize = CGSize(width:width,height:y + side)
    }
    private func place(_ view:UIView,_ item:KitItem?) { let at = places.count; places.append((view.frame,item,view)); (view as? KitMenuLine)?.act = { [weak self] in self?.press(at) } }
    override func layoutSubviews() {
        super.layoutSubviews()
        // Where it goes on, it fades out instead of being cut.
        let more = contentSize.height > bounds.height + 1
        layer.mask = more ? fade : nil
        if more {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            fade.frame = bounds; let part = min(0.2,28 / max(1,bounds.height)), top = contentOffset.y > 4 ? part : 0, low = contentOffset.y < contentSize.height - bounds.height - 4 ? part : 0
            fade.locations = [0,NSNumber(value:Double(top)),NSNumber(value:Double(1 - low)),1]; CATransaction.commit()
        }
    }

    // MARK: The lens

    func at(_ point:CGPoint) -> Int? { places.firstIndex { $0.frame.contains(point) } }
    func item(_ at:Int) -> KitItem? { places.indices.contains(at) ? places[at].item : nil }
    func press(_ at:Int) { if places.indices.contains(at) { picked?(places[at].item) } }
    /// Says whether it went somewhere else.
    @discardableResult func light(_ next:Int?) -> Bool {
        guard next != lit else { return false }
        let was = lit; lit = next
        guard let next else { UIView.animate(withDuration:0.14,delay:0,options:[.beginFromCurrentState,.allowUserInteraction]) { self.lens.alpha = 0 }; return true }
        let place = places[next], to = place.frame
        lens.layer.cornerRadius = 14
        if place.item?.off != true { TouchFeedback.shared.play(.traitTick) }
        if was == nil || UIAccessibility.isReduceMotionEnabled { lens.frame = to }
        UIView.animate(withDuration:0.26,delay:0,usingSpringWithDamping:0.82,initialSpringVelocity:0,options:[.beginFromCurrentState,.allowUserInteraction]) { self.lens.frame = to; self.lens.alpha = place.item?.off == true ? 0.45 : 1 }
        return true
    }
    func step(_ by:Int) {
        guard !places.isEmpty else { return }
        var at = lit ?? (by > 0 ? -1 : places.count)
        repeat { at += by } while places.indices.contains(at) && places[at].item?.off == true
        guard places.indices.contains(at) else { return }
        light(at); scrollRectToVisible(places[at].frame.insetBy(dx:0,dy:-20),animated:true)
    }
    /// It says no in a way that can be felt and seen.
    func explain(_ item:KitItem) {
        guard let view = places.first(where:{ $0.item?.id == item.id })?.view else { return }
        UIAccessibility.post(notification:.announcement,argument:item.note ?? item.title)
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let shake = CAKeyframeAnimation(keyPath:"transform.translation.x"); shake.values = [0,-5,4,-2,0]; shake.duration = 0.28; view.layer.add(shake,forKey:"no")
    }
}

private final class KitMenuLine:UIView {
    var act:(()->Void)?
    override func accessibilityActivate() -> Bool { act?(); return act != nil }
}
/// The small picture of a switch in a menu.
private final class KitPill:UIView {
    init(_ on:Bool,_ right:Bool) {
        super.init(frame:CGRect(x:0,y:0,width:30,height:18)); isUserInteractionEnabled = false
        backgroundColor = on ? TideTheme.controlAccent.color : TideTheme.ink.color.withAlphaComponent(0.18); layer.cornerRadius = 9
        let knob = UIView(frame:CGRect(x:on != right ? 14 : 2,y:2,width:14,height:14)); knob.backgroundColor = .white; knob.layer.cornerRadius = 7; addSubview(knob)
    }
    required init?(coder:NSCoder) { fatalError() }
}
/// Three drops that say that something is on its way.
final class KitDots:UIView {
    private let all = (0..<3).map { _ in CALayer() }
    override init(frame:CGRect) { super.init(frame:frame); isUserInteractionEnabled = false; for one in all { layer.addSublayer(one) } }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        for (at,one) in all.enumerated() { one.frame = CGRect(x:bounds.midX - 13 + CGFloat(at) * 10,y:bounds.midY - 3,width:6,height:6); one.cornerRadius = 3; one.backgroundColor = TideTheme.secondary.color.resolvedColor(with:traitCollection).cgColor
            let beat = CAKeyframeAnimation(keyPath:"opacity"); beat.values = [0.25,1,0.25]; beat.duration = 0.9; beat.beginTime = CACurrentMediaTime() + Double(at) * 0.15; beat.repeatCount = .infinity; beat.fillMode = .backwards; one.add(beat,forKey:"beat") }
    }
}
