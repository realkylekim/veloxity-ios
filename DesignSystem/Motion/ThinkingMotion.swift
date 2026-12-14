import UIKit

/// Only the pending turn owns a display link. Use the animation clock rather
/// than a per-cell frame counter so stream metadata can reload a row seamlessly.
final class ThinkingMotion: UIStackView {
    private let light = CAGradientLayer()
    private let title: UILabel
    private let field: ThinkingField
    private let ultra:Bool

    init(ultra: Bool) {
        self.ultra = ultra
        title = label(ultra ? L10n.string("common.thinking_motion.calculating", table: .common) : L10n.string("Thinking", table: .common), .caption)
        title.font = UIFontMetrics(forTextStyle:.body).scaledFont(for:.systemFont(ofSize:ultra ? 17 : 16,weight:ultra ? .regular : .medium))
        title.accessibilityLabel = L10n.string(ultra ? "Ultra Thinking…" : "Thinking…", table: .common)
        title.textColor = .white
        field = ThinkingField(ultra: ultra)
        super.init(frame: .zero)
        spacing = ultra ? 4 : 10
        // The lamp needs a dark substrate even in light appearance.
        backgroundColor = ultra ? UIColor(white:0.070,alpha:1) : .black
        layer.cornerCurve = .continuous
        isLayoutMarginsRelativeArrangement = true
        directionalLayoutMargins = .init(top:ultra ? 4 : 6,leading:ultra ? 6 : 12,bottom:ultra ? 4 : 6,trailing:ultra ? 20 : 24)
        setContentHuggingPriority(.required,for:.horizontal)
        alignment = .center
        addArrangedSubview(field)
        addArrangedSubview(title)
        title.accessibilityIdentifier = ultra ? "thinking-ultra" : "thinking-standard"
        let base = UIColor.black.withAlphaComponent(ultra ? 0.29 : 0.55).cgColor
        light.colors = [base, base, UIColor.black.cgColor, base, base]
        light.startPoint = CGPoint(x: 0, y: 0.5)
        light.endPoint = CGPoint(x: 1, y: 0.5)
        for name in [UIAccessibility.reduceMotionStatusDidChangeNotification,
                     UIApplication.didBecomeActiveNotification, UIApplication.willResignActiveNotification,
                     Notification.Name.NSProcessInfoPowerStateDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(updateMotion), name: name, object: nil)
        }
        registerForTraitChanges([UITraitAccessibilityContrast.self]) { (row: ThinkingMotion, _) in
            row.updateMotion()
        }
    }

    required init(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.cornerRadius = ultra ? 18 : bounds.height/2
        light.frame = title.bounds
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateMotion()
    }

    @objc private func updateMotion(_ event: Notification? = nil) {
        light.removeAllAnimations()
        title.layer.mask = nil
        field.stop()
        guard window != nil, event?.name != UIApplication.willResignActiveNotification,
              UIApplication.shared.applicationState == .active,
              !UIAccessibility.isReduceMotionEnabled, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        field.start()
        guard traitCollection.accessibilityContrast != .high else { return }
        let sweep = CABasicAnimation(keyPath: "locations")
        sweep.fromValue = [-0.8,-0.58,-0.3,-0.02,1]
        sweep.toValue = [0,1.02,1.3,1.58,1.8]
        sweep.duration = ultra ? 1.5 : 1.45
        sweep.repeatCount = .infinity
        sweep.beginTime = CACurrentMediaTime() - CACurrentMediaTime().truncatingRemainder(dividingBy: sweep.duration)
        title.layer.mask = light
        light.add(sweep, forKey: "sweep")
    }
}

private final class ThinkingField: UIView {
    private let ultra: Bool
    private var clock: CADisplayLink?
    private var phase = 0.0

    init(ultra: Bool) {
        self.ultra = ultra
        super.init(frame: .zero)
        isOpaque = false
        isUserInteractionEnabled = false
        let size: CGFloat = ultra ? 60 : 36
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size)
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (field: ThinkingField, _) in field.setNeedsDisplay() }
    }

    required init?(coder: NSCoder) { fatalError() }

    func start() {
        phase = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = .init(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        clock = link
    }

    func stop() {
        clock?.invalidate()
        clock = nil
        phase = 0
        setNeedsDisplay()
    }

    @objc private func tick(_ link: CADisplayLink) {
        phase = link.targetTimestamp
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.translateBy(x: bounds.midX, y: bounds.midY)
        if ultra { drawSphere(context) } else { drawMatrix(context) }
    }

    // A fixed nine-by-nine array. The two short arcs converge at the
    // poles and spread across the flanks. Only the diodes change luminance.
    private func drawMatrix(_ c:CGContext) {
        let angle = phase * (2 * .pi / 1.45)
        let focal = sin(angle) * 3.9
        let side = abs(cos(angle))
        for row in -4...4 {
            for col in -4...4 {
                let x = Double(col), y = Double(row)
                let radius = hypot(x,y)
                let radial = max(0,abs(radius-3.7)-0.22)
                let yOffset = (y-focal*(1 - 0.038*x*x))/(0.84+0.66*side)
                let energy = exp(-1.52*radial*radial - 0.65*yOffset*yOffset - 0.096*x*x*pow(1-side,2))
                let signal = radius == 0 ? 0.24+pow(side,12)*0.76 : energy
                let hot = min(1,pow(signal,2)*2.8)
                let mid = min(1,signal*2.6)
                let center = CGPoint(x:x*4,y:y*4)
                if mid > 0.25 {
                    c.setFillColor(red:0.58,green:0.26,blue:1,alpha:0.11*mid)
                    c.fillEllipse(in:CGRect(x:center.x-3.35,y:center.y-3.35,width:6.7,height:6.7))
                }
                c.setFillColor(red:0.09+0.43*mid+0.48*hot,green:0.061+0.21*mid+0.71*hot,
                               blue:0.14+0.86*mid,alpha:1)
                let d = 1.53+hot*0.13
                c.fillEllipse(in:CGRect(x:center.x-d,y:center.y-d,width:d*2,height:d*2))
            }
        }
    }

    private static let seeds = (0..<1272).map { index -> (Double,Double,Double,Double) in
        let i = Double(index)
        return (i*2.399963, (i*0.754877666).truncatingRemainder(dividingBy:1),
                (i*0.38196601).truncatingRemainder(dividingBy:1), sin(i*12.9898))
    }

    // Three depth ranges: overexposed central cluster, short radial flight
    // and a rotating spherical shell. Draw small additive glints in batches.
    private func drawSphere(_ c:CGContext) {
        let t = phase
        let pulse = 0.42*sin(t*4.4)+0.26*cos(t*6.3)
        let stops:[CGColor] = [UIColor.white.cgColor,UIColor(white:1,alpha:0.97).cgColor,
             UIColor(red:0.65,green:0.81,blue:1,alpha:0.57).cgColor,
             UIColor(red:0.52,green:0.72,blue:1,alpha:0.17).cgColor,
             UIColor(red:0.7,green:0.84,blue:1,alpha:0).cgColor]
        if let glow = CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:stops as CFArray,locations:[0,0.135,0.26,0.58,1]) {
            c.drawRadialGradient(glow,startCenter:.zero,startRadius:0,endCenter:.zero,endRadius:31+pulse*2,options:[])
        }
        c.setBlendMode(.plusLighter)
        c.setLineCap(.round)
        for band in 0..<4 {
            let path = CGMutablePath()
            for i in stride(from:band,to:Self.seeds.count,by:4) {
                let (a,offset,h,drift) = Self.seeds[i]
                let phase = (offset + t*(0.55+h*0.42)).truncatingRemainder(dividingBy:1)
                let phi = a + t*(0.27 + drift*0.12)
                let dx = cos(phi), dy = sin(phi)
                let radius:Double
                if i < 600 {
                    radius = (21.5+1.4*drift)*sqrt(1-pow(2*h-1,2))
                } else if i < 920 {
                    radius = (9.7 + pulse) * pow(phase,0.74)
                } else { radius = 2.0 + 19.2*phase }
                let glint = 0.5 + 0.5*sin(t*(5.3+drift)+a)
                if glint < 0.19 { continue }
                let len = min(radius,0.23 + (i < 600 ? 1.7 : 3.4)*pow(glint,4))
                path.move(to:CGPoint(x:dx*(radius-len),y:dy*(radius-len)))
                path.addLine(to:CGPoint(x:dx*radius,y:dy*radius))
            }
            let k = CGFloat(band+1)/4
            c.addPath(path)
            c.setLineWidth(1.7)
            c.setStrokeColor(red:0.49,green:0.74,blue:1,alpha:0.15*k)
            c.strokePath()
            c.addPath(path)
            c.setLineWidth(0.27 + 0.55*k)
            c.setStrokeColor(red:0.76,green:0.88,blue:1,alpha:0.78*k)
            c.strokePath()
        }
    }
}
