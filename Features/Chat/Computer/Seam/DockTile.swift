import UIKit

/// One thing on the dock, its reflection in the glass, and the light that says whether it is open.
final class DockTile:PressFeedbackButton,UIDragInteractionDelegate {
    /// The picture with its shadow and a little air to its neighbours.
    static let side:CGFloat = 56
    var item:SeamBar.Item { didSet { if item != oldValue { dress(oldValue) } } }
    var spot = DockSpring(0), show = DockSpring(1), born = true
    private let picture = UIImageView(), lamp = UIImageView(image:DockShelf.lamp), badge = UIImageView()
    /// Lies in the glass, not in here.
    let mirror = UIImageView()
    var scale:CGFloat = 1
    private var side = SeamBar.Side.bottom, unit:CGFloat = 56
    var thick = SeamBar.thick
    private weak var bar:SeamBar?
    private var call:KitMenuCall?

    init(_ item:SeamBar.Item,_ bar:SeamBar) {
        self.item = item; self.bar = bar
        super.init(frame:.zero)
        picture.contentMode = .scaleAspectFit; picture.isUserInteractionEnabled = false; picture.layer.minificationFilter = .trilinear; picture.layer.allowsEdgeAntialiasing = true
        lamp.isUserInteractionEnabled = false; mirror.isUserInteractionEnabled = false
        badge.contentMode = .scaleAspectFit; badge.isUserInteractionEnabled = false; picture.addSubview(badge)
        addSubview(picture); addSubview(lamp); dress(nil)
        guard !item.system else { return }
        let call = KitMenuCall(self); call.tailed = true; self.call = call
        call.ask = { [weak self] _ in guard let self, let menu = self.bar?.menu else { return nil }; let item = self.item; return (picture.frame,{ menu(item) }) }
        guard !item.mini else { return }
        let drag = UIDragInteraction(delegate:self); drag.isEnabled = true; addInteraction(drag)
    }
    required init?(coder:NSCoder) { fatalError() }
    private func dress(_ old:SeamBar.Item?) {
        if let image = item.image, image !== picture.image {
            if picture.image != nil, window != nil { UIView.transition(with:picture,duration:0.18,options:[.transitionCrossDissolve,.allowUserInteraction]) { self.picture.image = image } } else { picture.image = image }
        }
        if mirrored !== item.image { mirrored = item.image; mirror.image = item.image.map(DockShelf.mirror) }
        badge.image = item.badge; badge.isHidden = !item.mini
        picture.layer.shadowOpacity = item.mini ? 0.3 : 0; picture.layer.shadowRadius = 4; picture.layer.shadowOffset = CGSize(width:0,height:2)
        accessibilityLabel = item.name; accessibilityTraits = item.front ? [.button,.selected] : .button
        accessibilityValue = item.mini ? ComputerAgent.say("Put away") : item.windows.isEmpty || item.system ? nil : ComputerAgent.say("Open now")
        accessibilityIdentifier = ["=launcher":"seam.all","=windows":"seam.views","=keyboard":"seam.keys","=trash":"seam.trash"][item.id]
        guard let old, window != nil, !UIAccessibility.isReduceMotionEnabled else { mark(); return }
        if old.windows.count != item.windows.count || old.front != item.front { UIView.animate(withDuration:0.34,delay:0,usingSpringWithDamping:0.72,initialSpringVelocity:0,options:[.beginFromCurrentState,.allowUserInteraction]) { self.mark() } }
    }
    private weak var mirrored:UIImage?
    /// Whatever runs has a light in the edge of the glass before it. The one in front shines, the others glow.
    private func mark() {
        let on = !item.windows.isEmpty && !item.mini && !item.system, edge = thick / 2 - 2
        lamp.alpha = on ? item.front ? 1 : 0.62 : 0; let turn = side == .bottom ? CGAffineTransform.identity : CGAffineTransform(rotationAngle:.pi / 2), large = on ? item.front ? 1.12 : 0.86 : 0.2; lamp.transform = turn.scaledBy(x:large,y:large)
        lamp.center = CGPoint(x:bounds.midX + (side == .bottom ? 0 : side == .left ? -edge : edge),y:bounds.midY + (side == .bottom ? edge : 0))
    }
    /// The middle of the picture at rest, and how far it reaches up now, in the row.
    private(set) var middle:CGFloat = 0, over:CGFloat = 0
    /// The dock says where it lies and how large it is. It grows away from the edge it stands on.
    func set(_ centre:CGPoint,_ unit:CGFloat,_ wide:CGFloat,_ size:CGFloat,_ side:SeamBar.Side) {
        let flat = side == .bottom, own = flat ? CGSize(width:unit * wide,height:thick) : CGSize(width:thick,height:unit * wide), turned = side != self.side
        self.side = side; self.unit = unit
        if bounds.size != own || turned { bounds.size = own; mark() }
        center = centre
        let full = Self.side * unit / 56, up = max(0,size - 1) * full / 2
        // Everything stands on the same line of the glass and grows up from there.
        let line = thick - DockShelf.stand * scale, half = full * size * 0.4375
        middle = line - full * 0.4375; over = line - full * size * 0.9
        if picture.bounds.width != full { picture.bounds.size = CGSize(width:full,height:full) }
        if item.mini { let small = full * 0.42; badge.frame = CGRect(x:full * 0.94 - small,y:full * 0.86 - small,width:small,height:small) }
        picture.center = CGPoint(x:bounds.midX + (side == .left ? up + 2.5 : side == .right ? -up - 2.5 : 0),y:flat ? line - half : bounds.midY)
        picture.transform = CGAffineTransform(scaleX:size,y:size)
        mirror.isHidden = !flat
        if flat { if mirror.bounds.width != full { mirror.bounds.size = CGSize(width:full,height:full) }; mirror.center = CGPoint(x:centre.x,y:line + half - 1); mirror.transform = picture.transform }
    }
    /// It jumps while its program starts, each time a little softer, and lands with weight.
    func wait(_ on:Bool,_ side:SeamBar.Side) {
        for one in [picture,mirror] { one.layer.removeAnimation(forKey:"wait") }
        guard on else { return }
        if UIAccessibility.isReduceMotionEnabled {
            let one = CABasicAnimation(keyPath:"opacity"); one.fromValue = 1; one.toValue = 0.4; one.duration = 0.7; one.autoreverses = true; one.repeatCount = .infinity; one.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
            picture.layer.add(one,forKey:"wait"); return
        }
        let high:[CGFloat] = [20,8], out = CAMediaTimingFunction(controlPoints:0.2,0.7,0.4,1), back = CAMediaTimingFunction(controlPoints:0.6,0,0.8,0.3)
        let hop = CAKeyframeAnimation(keyPath:side == .bottom ? "position.y" : "position.x"), sign:CGFloat = side == .left ? 1 : -1
        hop.isAdditive = true; hop.values = [0,high[0] * sign,0,high[1] * sign,0,0]; hop.keyTimes = [0,0.24,0.48,0.62,0.76,1]; hop.timingFunctions = [out,back,out,back,CAMediaTimingFunction(name:.linear)]
        hop.duration = 1.05; hop.repeatCount = .infinity
        picture.layer.add(hop,forKey:"wait")
        if side == .bottom, let down = hop.copy() as? CAKeyframeAnimation { down.values = [0,-high[0] * sign,0,-high[1] * sign,0,0]; mirror.layer.add(down,forKey:"wait") }
    }
    /// Only the picture is lifted, in its own outline.
    private var lifted:UITargetedPreview { let look = UIPreviewParameters(); look.backgroundColor = .clear; look.shadowPath = UIBezierPath(); return UITargetedPreview(view:picture,parameters:look) }
    func dragInteraction(_ interaction:UIDragInteraction,itemsForBeginning session:any UIDragSession) -> [UIDragItem] {
        // What is not kept here gets a place of its own by being put there.
        let one = UIDragItem(itemProvider:NSItemProvider()); one.localObject = item; return [one]
    }
    func dragInteraction(_ interaction:UIDragInteraction,previewForLifting item:UIDragItem,session:any UIDragSession) -> UITargetedDragPreview? { guard window != nil else { return nil }; let from = lifted; let look = UIDragPreviewParameters(); look.backgroundColor = .clear; look.shadowPath = UIBezierPath(); return UITargetedDragPreview(view:picture,parameters:look) }
    func dragInteraction(_ interaction:UIDragInteraction,sessionWillBegin session:any UIDragSession) { KitMenu.now?.close(); bar?.lift(item) }
    func dragInteraction(_ interaction:UIDragInteraction,session:any UIDragSession,didEndWith operation:UIDropOperation) { bar?.drop() }
    func dragInteraction(_ interaction:UIDragInteraction,sessionIsRestrictedToDraggingApplication session:any UIDragSession) -> Bool { true }
}

/// The name of what the pointer is on.
final class DockTip:UIView {
    private let words = UILabel()
    init() {
        super.init(frame:.zero)
        isUserInteractionEnabled = false; isAccessibilityElement = false; alpha = 0
        backgroundColor = UIColor(white:0.1,alpha:0.88); layer.cornerCurve = .continuous
        words.font = .face(forTextStyle:.footnote); words.textColor = .white; words.textAlignment = .center; addSubview(words)
    }
    required init?(coder:NSCoder) { fatalError() }
    func show(_ text:String,_ at:CGPoint,_ side:SeamBar.Side,within wide:CGFloat) {
        if words.text != text { words.text = text }
        let size = words.intrinsicContentSize, own = CGSize(width:min(240,size.width + 20),height:size.height + 10)
        bounds.size = own; layer.cornerRadius = own.height / 2; words.frame = bounds.insetBy(dx:10,dy:0)
        var x = side == .bottom ? at.x : side == .left ? at.x + own.width / 2 : at.x - own.width / 2
        if wide > own.width { x = min(wide - own.width / 2 - 4,max(own.width / 2 + 4,x)) }
        center = CGPoint(x:x,y:side == .bottom ? at.y - own.height / 2 + 8 : at.y); alpha = 1
    }
    func hide() { guard alpha > 0 else { return }; alpha = 0 }
}
