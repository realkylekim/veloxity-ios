import UIKit

/// The text in the keyboard's own line. The keys type into it while it is open.
@MainActor final class LineField:TextTarget {
    private(set) var text = ""
    private var caret = 0
    private var marked = ""
    var onChange:(()->Void)?
    var before:String { String(text.prefix(caret)) }
    var after:String { String(text.dropFirst(caret)) }
    var selected:String { "" }
    var capitals:UITextAutocapitalizationType { .sentences }
    var corrects:Bool { true }
    /// What is asked here is not somebody's own writing, so nothing is learned from it.
    var sensitive:Bool { true }
    var shown:(before:String,marked:String,after:String) { (before,marked,after) }
    func set(_ value:String) { text = value; caret = value.count; marked = ""; onChange?() }
    func insert(_ more:String) {
        marked = ""
        text = before + more + after
        caret += more.count
        onChange?()
    }
    func deleteBackward() {
        guard caret > 0 else { return }
        text = String(text.prefix(caret - 1)) + after
        caret -= 1
        onChange?()
    }
    func mark(_ value:String) { marked = value; onChange?() }
    func unmark() { let value = marked; marked = ""; if value.isEmpty { onChange?() } else { insert(value) } }
    func move(_ offset:Int) { caret = min(text.count,max(0,caret + offset)); onChange?() }
}

/// The one surface of the keyboard. At rest it is the disc under the needle. Pulled open it is a line to write in, and it
/// grows down over the keys when there is an answer to read.
final class Surface:UIView {
    private let light = CAGradientLayer(), glow = CAGradientLayer(), ring = CAShapeLayer()
    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled = false
        layer.cornerCurve = .continuous
        layer.shadowOffset = CGSize(width:0,height:1)
        layer.shadowRadius = 0.4
        ring.fillColor = nil
        ring.strokeColor = UIColor.black.cgColor
        ring.lineWidth = 1.6
        glow.startPoint = CGPoint(x:0,y:0.5)
        glow.endPoint = CGPoint(x:1,y:0.5)
        glow.colors = [UIColor.clear.cgColor,KeyInk.accent.withAlphaComponent(0.9).cgColor,UIColor.clear.cgColor]
        glow.locations = [-0.4,-0.2,0]
        glow.mask = ring
        glow.opacity = 0
        layer.addSublayer(glow)
        paint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self,UITraitAccessibilityContrast.self]) { (view:Surface,_:UITraitCollection) in view.paint() }
    }
    required init?(coder:NSCoder) { fatalError() }
    private func paint() {
        backgroundColor = KeyInk.letter
        layer.borderWidth = traitCollection.accessibilityContrast == .high ? 1 : 0
        layer.borderColor = KeyInk.quiet.resolvedColor(with:traitCollection).cgColor
        layer.shadowColor = KeyInk.shade.resolvedColor(with:traitCollection).cgColor
        // A clear surface would show its own shadow from behind.
        layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0 : 1
    }
    func shape(_ frame:CGRect,_ radius:CGFloat) { self.frame = frame; layer.cornerRadius = radius }
    override func layoutSubviews() {
        super.layoutSubviews()
        glow.frame = bounds
        ring.path = UIBezierPath(roundedRect:bounds.insetBy(dx:0.8,dy:0.8),cornerRadius:max(0,layer.cornerRadius - 0.8)).cgPath
    }
    /// A light goes round the edge while something is being worked out.
    var thinking = false {
        didSet {
            guard thinking != oldValue else { return }
            glow.removeAnimation(forKey:"think")
            CATransaction.begin(); CATransaction.setAnimationDuration(0.3); glow.opacity = thinking ? 1 : 0; CATransaction.commit()
            guard thinking else { return }
            let move:CABasicAnimation
            if KeyMotion.still { glow.locations = [0,0.5,1]; move = CABasicAnimation(keyPath:"opacity"); move.fromValue = 0.35; move.toValue = 0.8; move.autoreverses = true }
            else { move = CABasicAnimation(keyPath:"locations"); move.fromValue = [-0.5,-0.25,0]; move.toValue = [1,1.25,1.5] }
            move.duration = KeyMotion.still ? 1.2 : 1.7
            move.repeatCount = .infinity
            move.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
            glow.add(move,forKey:"think")
        }
    }
}
