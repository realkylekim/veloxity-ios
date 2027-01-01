import UIKit

/// The needle of a speedometer, caught as it sweeps from rest to full speed.
/// With the two places it has just left it draws a V. The app icon is the
/// same drawing, see `TideMark.icon`.
final class NeedleMark:UIView {
    // Direction, length and strength of each place, on the icon's own scale.
    private static let places:[(angle:CGFloat,length:CGFloat,strength:Float)] =
        [(-0.6283,400,0.32),(0,455,0.58),(0.6283,500,1)]
    private static let board:CGFloat = 760
    private let blades = places.map { _ in CAShapeLayer() }
    private var arrived = false

    init(side:CGFloat) {
        super.init(frame:.zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        let unit = side / Self.board
        for (blade,place) in zip(blades,Self.places) {
            blade.path = Self.outline(length:place.length * unit,base:40 * unit,tip:112 * unit)
            blade.opacity = place.strength
            blade.setAffineTransform(CGAffineTransform(rotationAngle:place.angle))
            layer.addSublayer(blade)
        }
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant:side),heightAnchor.constraint(equalToConstant:side)])
    }
    required init?(coder:NSCoder) { fatalError() }

    /// Points up from the pivot at zero and widens towards its round tip.
    private static func outline(length:CGFloat,base:CGFloat,tip:CGFloat) -> CGPath {
        let slope = asin((tip - base) / length)
        let path = UIBezierPath()
        path.addArc(withCenter:CGPoint(x:0,y:-length),radius:tip,startAngle:.pi - slope,endAngle:slope,clockwise:true)
        path.addArc(withCenter:.zero,radius:base,startAngle:slope,endAngle:.pi - slope,clockwise:true)
        path.close()
        return path.cgPath
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let unit = bounds.width / Self.board
        let color = UIColor(red:0xEB / 255,green:0x5F / 255,blue:0x36 / 255,alpha:1).cgColor
        for blade in blades {
            blade.position = CGPoint(x:bounds.midX - 47 * unit,y:bounds.midY + 263 * unit)
            blade.fillColor = color
        }
        CATransaction.commit()
    }
    /// The needle kicks back and swings past its mark, further at every speed.
    func rush(_ speed:Int) {
        for (index,blade) in blades.enumerated() {
            let swing = CAKeyframeAnimation(keyPath:"transform.rotation.z")
            let reach = CGFloat(0.10 + Double(speed) * 0.07) * CGFloat(index + 1) / 3
            swing.isAdditive = true
            swing.values = [0,-reach * 1.4,reach,-reach * 0.3,0]
            swing.keyTimes = [0,0.28,0.58,0.8,1]
            swing.duration = max(0.3,0.52 - Double(speed) * 0.05)
            blade.add(swing,forKey:"rush")
        }
    }
    /// Swings back and forth while something is being worked out.
    func sweep(_ on:Bool) {
        guard on != sweeping else { return }
        sweeping = on
        for (index,blade) in blades.enumerated() {
            blade.removeAnimation(forKey:"sweep")
            guard on else { continue }
            let swing = CABasicAnimation(keyPath:UIAccessibility.isReduceMotionEnabled ? "opacity" : "transform.rotation.z")
            if UIAccessibility.isReduceMotionEnabled { swing.fromValue = Self.places[index].strength; swing.toValue = 0.2 }
            else { swing.fromValue = Self.places[0].angle; swing.toValue = Self.places[2].angle }
            swing.duration = 0.62
            swing.beginTime = CACurrentMediaTime() - Double(index) * 0.09
            swing.autoreverses = true
            swing.repeatCount = .infinity
            swing.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
            blade.add(swing,forKey:"sweep")
        }
    }
    private var sweeping = false
    /// The needle leaves its rest once and lets the other two fall behind.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !arrived else { return }
        arrived = true
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let rest = Self.places[0].angle
        for (blade,place) in zip(blades,Self.places) {
            let sweep = CASpringAnimation(keyPath:"transform.rotation.z")
            sweep.fromValue = rest
            sweep.toValue = place.angle
            sweep.damping = 15
            sweep.stiffness = 120
            sweep.duration = sweep.settlingDuration
            let fade = CABasicAnimation(keyPath:"opacity")
            fade.fromValue = 0
            fade.toValue = place.strength
            fade.duration = 0.25
            blade.add(sweep,forKey:"arrive")
            blade.add(fade,forKey:"appear")
        }
    }
}
