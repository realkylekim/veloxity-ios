import UIKit

/// What lies over the windows while all of them are shown: a search, the desktops, and the names. The windows below are the
/// real ones, only moved, so this view knows no picture of them but where they are.
final class SeamViews:UIView,UITextFieldDelegate {
    enum Deed { case pick(UInt32?), close(UInt32), move(UInt32,Int), hold(UInt32,CGPoint,CGFloat), rest, search, go(Int), add, copy(Int), shift(Int,Int), name(Int,String), paint(Int), drop(Int) }
    struct One:Equatable { let id:UInt32, title:String, image:UIImage?, slot:CGRect, front:Bool }
    var act:((Deed)->Void)?, on = false
    var words:String { (field.text ?? "").trimmingCharacters(in:.whitespaces) }
    /// Below this the windows begin.
    var top:CGFloat { 128 }
    private var ones:[One] = [], marks:[UInt32:Mark] = [:], desks:[Desk] = [], chosen:UInt32?, asked:UInt32 = 0
    private let blur = SoftBlurView(edge:.top), strip = UIScrollView(), search = UIVisualEffectView(effect:glassMaterial(interactive:true)), field = UITextField(), lens = UIImageView(image:glyph("magnifyingglass",withConfiguration:UIImage.SymbolConfiguration(pointSize:15,weight:.medium))), plus = ComputerHelm.icon("plus"), ring = UIView()

    init() {
        super.init(frame:.zero)
        alpha = 0; accessibilityIdentifier = "seam.overview"
        field.font = .face(forTextStyle:.subheadline); field.textColor = TideTheme.ink.color; field.returnKeyType = .go; field.autocorrectionType = .no; field.autocapitalizationType = .none; field.clearButtonMode = .whileEditing; field.delegate = self
        field.attributedPlaceholder = NSAttributedString(string:ComputerAgent.say("Search windows"),attributes:[.foregroundColor:TideTheme.secondary.color]); field.accessibilityIdentifier = "seam.search"
        field.addAction(UIAction { [weak self] _ in self?.chosen = nil; self?.act?(.search) },for:.editingChanged)
        lens.tintColor = TideTheme.secondary.color; lens.contentMode = .center
        search.contentView.addSubview(lens); search.contentView.addSubview(field)
        strip.showsHorizontalScrollIndicator = false; strip.clipsToBounds = false
        ring.isUserInteractionEnabled = false; ring.layer.borderWidth = 3; ring.layer.borderColor = TideTheme.controlAccent.color.cgColor; ring.layer.cornerRadius = 14; ring.layer.cornerCurve = .continuous; ring.isHidden = true
        plus.accessibilityLabel = ComputerAgent.say("New desktop"); plus.accessibilityIdentifier = "seam.plus"; plus.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.12); plus.layer.cornerRadius = 10; plus.layer.cornerCurve = .continuous
        plus.addAction(UIAction { [weak self] _ in TouchFeedback.shared.play(.expand); self?.act?(.add) },for:.touchUpInside)
        for view in [blur,ring,strip,search] as [UIView] { addSubview(view) }
        strip.addSubview(plus)
        let tap = UITapGestureRecognizer(target:self,action:#selector(tap(_:))), pan = UIPanGestureRecognizer(target:self,action:#selector(drag(_:)))
        pan.maximumNumberOfTouches = 1; pan.delegate = only; tap.delegate = only; addGestureRecognizer(tap); addGestureRecognizer(pan)
        addGestureRecognizer(UIHoverGestureRecognizer(target:self,action:#selector(hover(_:))))
    }
    required init?(coder:NSCoder) { fatalError() }
    /// The strip and the search keep their own touches.
    private final class Only:NSObject,UIGestureRecognizerDelegate { func gestureRecognizer(_ one:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool { touch.view === one.view } }
    private let only = Only()
    func begin() { field.text = ""; chosen = nil; UIAccessibility.post(notification:.screenChanged,argument:search) }
    func end() { field.resignFirstResponder(); ring.isHidden = true }
    override func accessibilityPerformEscape() -> Bool { act?(.pick(nil)); return true }

    func fill(_ next:[One],_ spaces:SeamSpaces,_ sketches:[[(CGRect,UIImage?)]]) {
        ones = next
        for (id,mark) in marks where !next.contains(where:{ $0.id == id }) { mark.removeFromSuperview(); marks[id] = nil }
        for one in next {
            let mark = marks[one.id] ?? { let made = Mark(); insertSubview(made,belowSubview:strip); marks[one.id] = made; made.frame = one.slot; return made }()
            mark.set(one) { [weak self] in TouchFeedback.shared.play(.detent); self?.act?(.close(one.id)) } open:{ [weak self] in self?.act?(.pick(one.id)) }
            mark.frame = one.slot.insetBy(dx:-6,dy:0).union(CGRect(x:one.slot.midX - 60,y:one.slot.maxY,width:120,height:26))
            mark.inner = CGRect(x:one.slot.minX - mark.frame.minX,y:0,width:one.slot.width,height:one.slot.height)
        }
        for desk in desks { desk.removeFromSuperview() }
        desks = spaces.all.indices.map { at in
            let desk = Desk(spaces.title(at),spaces.all[at].paper,at == spaces.current,sketches.indices.contains(at) ? sketches[at] : [])
            desk.addAction(UIAction { [weak self] _ in self?.act?(.go(at)) },for:.touchUpInside)
            let call = KitMenuCall(desk); call.ask = { [weak self,weak desk] _ in guard let self, let desk else { return nil }; return (desk.bounds,{ self.menu(at,spaces) }) }; desk.call = call; strip.addSubview(desk); return desk
        }
        mark(); setNeedsLayout()
    }
    private func menu(_ at:Int,_ spaces:SeamSpaces) -> KitPage {
        func item(_ title:String,_ icon:String,danger:Bool = false,_ body:@escaping ()->Void) -> KitItem { KitItem(title:ComputerAgent.say(title),icon:icon,danger:danger,act:body) }
        let last = spaces.all.count - 1
        var order:[KitItem] = []
        if at > 0 { order.append(item("Move to the front","arrow.left") { [weak self] in self?.act?(.shift(at,at - 1)) }) }; if at < last { order.append(item("Move to the back","arrow.right") { [weak self] in self?.act?(.shift(at,at + 1)) }) }
        let first = [item("Rename","pencil") { [weak self] in self?.rename(at,spaces.all[at].name) },item("Duplicate","rectangle.on.rectangle") { [weak self] in self?.act?(.copy(at)) },item("Another background","paintbrush") { [weak self] in self?.act?(.paint(at)) }]
        return KitPage(groups:[first,order,last == 0 ? [] : [item("Remove the desktop","trash",danger:true) { [weak self] in self?.act?(.drop(at)) }]].filter { !$0.isEmpty })
    }
    private func rename(_ at:Int,_ name:String) {
        guard let window else { return }
        KitAsk.open(window,title:ComputerAgent.say("Rename"),text:"",field:name,answers:[.init(title:ComputerAgent.say("Save"),look:.main,said:{ [weak self] in self?.act?(.name(at,$0)) }),.init(title:L10n.string("Cancel",table:.common))],style:traitCollection.userInterfaceStyle)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let right = effectiveUserInterfaceLayoutDirection == .rightToLeft, wide = min(320,bounds.width - 32)
        blur.frame = CGRect(x:0,y:0,width:bounds.width,height:top + 30)
        search.frame = CGRect(x:(bounds.width - wide) / 2,y:2,width:wide,height:40); search.roundGlass(20)
        lens.frame = CGRect(x:right ? wide - 38 : 6,y:0,width:32,height:40); field.frame = CGRect(x:right ? 12 : 40,y:0,width:wide - 52,height:40)
        let each:CGFloat = 100, all = CGFloat(desks.count) * each + 48, start = max(12,(bounds.width - all) / 2)
        strip.frame = CGRect(x:0,y:50,width:bounds.width,height:74); strip.contentSize = CGSize(width:max(bounds.width,all + 24),height:74)
        func x(_ at:CGFloat,_ width:CGFloat) -> CGFloat { right ? strip.contentSize.width - at - width : at }
        for (at,desk) in desks.enumerated() { desk.frame = CGRect(x:x(start + CGFloat(at) * each,each - 10),y:0,width:each - 10,height:74) }
        plus.frame = CGRect(x:x(start + CGFloat(desks.count) * each,44),y:4,width:44,height:44)
    }

    // MARK: Hands, a pointer and keys

    private func one(_ at:CGPoint) -> One? { ones.last { $0.slot.insetBy(dx:-4,dy:-4).contains(at) } }
    private func desk(_ at:CGPoint) -> Int? { let inside = convert(at,to:strip); return inside.y < 90 ? desks.firstIndex { $0.frame.insetBy(dx:-5,dy:-10).contains(inside) } : nil }
    @objc private func tap(_ tap:UITapGestureRecognizer) { act?(.pick(one(tap.location(in:self))?.id)) }
    private var held:(one:One,from:CGPoint)?
    @objc private func drag(_ pan:UIPanGestureRecognizer) {
        let at = pan.location(in:self), by = pan.translation(in:self)
        switch pan.state {
        case .began: held = one(CGPoint(x:at.x - by.x,y:at.y - by.y)).map { ($0,CGPoint(x:$0.slot.midX,y:$0.slot.midY)) }; if held != nil { TouchFeedback.shared.play(.detent) }
        case .changed:
            guard let held else { return }
            // On its way to a desktop it gets as small as it will be there.
            let share = held.one.slot.width / max(1,own(held.one)), near = max(0.35,min(1,(at.y - 40) / max(1,held.from.y - 40)))
            marks[held.one.id]?.alpha = 0; ring.isHidden = true
            act?(.hold(held.one.id,CGPoint(x:held.from.x + by.x,y:held.from.y + by.y),share * near))
            let over = desk(at); for (n,desk) in desks.enumerated() { desk.lit = n == over }
        case .ended,.cancelled:
            guard let held else { return }
            self.held = nil; marks[held.one.id]?.alpha = 1
            for desk in desks { desk.lit = false }
            let speed = pan.velocity(in:self)
            if pan.state == .ended, let to = desk(at) { act?(.move(held.one.id,to)) }
            else if pan.state == .ended, speed.y < -1100, abs(speed.y) > abs(speed.x) * 1.6, at.y > top { act?(.close(held.one.id)); act?(.rest) }
            else { act?(.rest) }
        default: break
        }
    }
    /// How wide the window really is.
    var width:((UInt32)->CGFloat)?
    private func own(_ one:One) -> CGFloat { width?(one.id) ?? one.slot.width }
    @objc private func hover(_ hover:UIHoverGestureRecognizer) { chosen = hover.state == .ended ? nil : one(hover.location(in:self))?.id; mark() }
    private func mark() {
        guard let chosen, let one = ones.first(where:{ $0.id == chosen }) else { ring.isHidden = true; return }
        ring.isHidden = false; ring.frame = one.slot.insetBy(dx:-5,dy:-5)
    }
    /// The arrows go to the nearest window in that direction, enter opens it.
    func key(_ name:String) -> Bool {
        switch name {
        case "escape": act?(.pick(nil))
        case "enter": act?(.pick(chosen ?? ones.first(where:\.front)?.id ?? ones.last?.id))
        case "left","right","up","down":
            guard let now = ones.first(where:{ $0.id == chosen }) ?? ones.first(where:\.front) ?? ones.first else { return true }
            guard chosen != nil else { chosen = now.id; mark(); return true }
            let across = name == "left" || name == "right", sign:CGFloat = name == "left" || name == "up" ? -1 : 1
            func far(_ one:One) -> CGFloat? { let x = one.slot.midX - now.slot.midX, y = one.slot.midY - now.slot.midY, along = (across ? x : y) * sign; return one.id != now.id && along > 4 ? along + abs(across ? y : x) * 2 : nil }
            if let next = ones.filter({ far($0) != nil }).min(by:{ far($0)! < far($1)! }) { chosen = next.id; TouchFeedback.shared.play(.traitTick) }
            mark()
        default: return false
        }
        return true
    }
    func textFieldShouldReturn(_ field:UITextField) -> Bool { act?(.pick(chosen ?? ones.first?.id)); return true }

    /// The name below a window, and the way to close it.
    private final class Mark:UIView {
        var inner = CGRect.zero { didSet { setNeedsLayout() } }
        private let icon = UIImageView(), title = UILabel(), shut = ComputerHelm.icon("xmark"); private var close:(()->Void)?, open:(()->Void)?
        init() {
            super.init(frame:.zero)
            title.font = .face(forTextStyle:.footnote); title.textColor = TideTheme.ink.color; title.lineBreakMode = .byTruncatingMiddle; icon.contentMode = .scaleAspectFit
            shut.backgroundColor = UIColor.black.withAlphaComponent(0.6); shut.layer.cornerRadius = 14; shut.setImage(glyph("xmark",withConfiguration:UIImage.SymbolConfiguration(pointSize:11,weight:.bold)),for:.normal); shut.accessibilityLabel = L10n.string("Close",table:.common)
            shut.addAction(UIAction { [weak self] _ in self?.close?() },for:.touchUpInside)
            for view in [icon,title,shut] as [UIView] { addSubview(view) }
            title.isAccessibilityElement = true; title.accessibilityTraits = .button
        }
        required init?(coder:NSCoder) { fatalError() }
        func set(_ one:One,close:@escaping ()->Void,open:@escaping ()->Void) { icon.image = one.image; title.text = one.title; self.close = close; self.open = open; title.accessibilityLabel = one.title; title.accessibilityTraits = one.front ? [.button,.selected] : .button; setNeedsLayout() }
        override func layoutSubviews() {
            super.layoutSubviews()
            shut.frame = CGRect(x:inner.minX - 8,y:-8,width:28,height:28)
            let wide = min(title.intrinsicContentSize.width,bounds.width - 26), x = (bounds.width - wide - 22) / 2
            icon.frame = CGRect(x:x,y:inner.maxY + 6,width:18,height:18); title.frame = CGRect(x:x + 22,y:inner.maxY + 5,width:max(0,wide),height:20)
        }
        /// Only the cross takes a touch. The rest belongs to the window.
        override func hitTest(_ point:CGPoint,with event:UIEvent?) -> UIView? { shut.frame.insetBy(dx:-8,dy:-8).contains(point) ? shut : nil }
    }
    /// A desktop, drawn small from where its windows really lie.
    private final class Desk:PressFeedbackButton {
        var call:KitMenuCall?
        var lit = false { didSet { if lit != oldValue { box.layer.borderWidth = lit || now ? 2 : 0; UIView.animate(withDuration:0.16) { self.box.transform = self.lit ? CGAffineTransform(scaleX:1.08,y:1.08) : .identity } } } }
        private let box = SeamPaper(), name = UILabel(), now:Bool
        private var parts:[(CGRect,UIView)] = []
        init(_ title:String,_ tone:Int,_ now:Bool,_ sketch:[(CGRect,UIImage?)]) {
            self.now = now; super.init(frame:.zero)
            box.tone = tone; box.layer.cornerRadius = 10; box.layer.cornerCurve = .continuous; box.layer.borderColor = TideTheme.ink.color.cgColor; box.layer.borderWidth = now ? 2 : 0; addSubview(box)
            name.text = title; name.font = .face(forTextStyle:.caption1); name.textColor = now ? TideTheme.ink.color : TideTheme.secondary.color; name.textAlignment = .center; addSubview(name)
            for (frame,image) in sketch.prefix(8) { let view = UIImageView(image:image); view.contentMode = .center; view.contentMode = .scaleAspectFit; view.backgroundColor = UIColor(white:0.3,alpha:0.92); view.layer.cornerRadius = 3; view.layer.borderWidth = 0.5; view.layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor; box.addSubview(view); parts.append((frame,view)) }
            accessibilityLabel = title; accessibilityTraits = now ? [.button,.selected] : .button
        }
        required init?(coder:NSCoder) { fatalError() }
        override func layoutSubviews() {
            super.layoutSubviews()
            box.bounds.size = CGSize(width:bounds.width,height:52); box.center = CGPoint(x:bounds.midX,y:26); name.frame = CGRect(x:0,y:55,width:bounds.width,height:18)
            for (frame,view) in parts { view.frame = CGRect(x:frame.minX * box.bounds.width,y:frame.minY * 52,width:frame.width * box.bounds.width,height:frame.height * 52).insetBy(dx:1,dy:1) }
        }
    }
}
