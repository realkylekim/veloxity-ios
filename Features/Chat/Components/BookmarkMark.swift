import UIKit

/// A saved reply wears a small ribbon of its own. The first time, the ribbon
/// drops in, fills and throws a few sparks; afterwards it simply stays there.
final class BookmarkMark: UIView {
    /// Turns bookmarked a moment ago, which have not been celebrated yet.
    static var fresh = Set<UUID>()

    private let glass = UIVisualEffectView(effect: nil)
    private let outline = UIImageView()
    private let filled = UIImageView()
    private let reveal = CALayer()
    private let halo = CAGradientLayer()
    let turn: UUID
    private static let gold = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 1, green: 0.80, blue: 0.38, alpha: 1) : UIColor(red: 0.80, green: 0.50, blue: 0.04, alpha: 1) }

    init(_ turn: UUID, action: @escaping () -> Void) {
        self.turn = turn
        super.init(frame: .zero)
        if #available(iOS 26, *), !UIAccessibility.isReduceTransparencyEnabled {
            let effect = UIGlassEffect(style: .regular)
            effect.tintColor = Self.gold.withAlphaComponent(0.16)
            effect.isInteractive = true
            glass.effect = effect
            glass.cornerConfiguration = .capsule()
        } else {
            glass.backgroundColor = .secondarySystemFill
            glass.layer.cornerRadius = 15
            glass.clipsToBounds = true
        }
        halo.type = .radial
        halo.startPoint = CGPoint(x: 0.5, y: 0.5)
        halo.endPoint = CGPoint(x: 1, y: 1)
        halo.opacity = 0
        layer.addSublayer(halo)
        install(glass)
        let config = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        outline.image = UIImage(icon: "bookmark", withConfiguration: config)
        filled.image = UIImage(icon: "bookmark.fill", withConfiguration: config)
        for view in [outline, filled] {
            view.tintColor = Self.gold
            view.contentMode = .center
            glass.contentView.install(view)
            NSLayoutConstraint.activate([view.centerXAnchor.constraint(equalTo: glass.contentView.centerXAnchor),
                                         view.centerYAnchor.constraint(equalTo: glass.contentView.centerYAnchor)])
        }
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor), glass.centerYAnchor.constraint(equalTo: centerYAnchor),
            glass.widthAnchor.constraint(equalToConstant: 44), glass.heightAnchor.constraint(equalToConstant: 30),
            heightAnchor.constraint(equalToConstant: 40), widthAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        addGestureRecognizer(BookmarkTap { [weak self] in
            guard let self else { return }
            IconMotion.swing.play(on: filled)
            action()
        })
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = L10n.string("chat.transcript.bookmarked", table: .chat)
        accessibilityHint = L10n.string("Remove bookmark", table: .common)
        accessibilityIdentifier = "bookmark-mark"
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        halo.colors = [Self.gold.resolvedColor(with: traitCollection).withAlphaComponent(0.55).cgColor, UIColor.clear.cgColor]
        halo.frame = glass.frame.insetBy(dx: -30, dy: -36)
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, Self.fresh.contains(turn) else { return }
        // Rows can be rebuilt twice in one pass. Only the one that stays plays.
        DispatchQueue.main.async { [weak self] in
            guard let self, window != nil, Self.fresh.remove(turn) != nil else { return }
            layoutIfNeeded()
            celebrate()
        }
    }

    func leave(_ done: @escaping () -> Void) {
        isUserInteractionEnabled = false
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0.12 : 0.2, delay: 0, options: .curveEaseIn, animations: {
            self.glass.alpha = 0
            if !UIAccessibility.isReduceMotionEnabled {
                self.filled.transform = CGAffineTransform(translationX: 0, y: -10)
                self.outline.transform = CGAffineTransform(translationX: 0, y: -10)
                self.glass.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
            }
        }, completion: { _ in done() })
    }

    private func celebrate() {
        guard !UIAccessibility.isReduceMotionEnabled else {
            alpha = 0
            UIView.animate(withDuration: 0.2) { self.alpha = 1 }
            return
        }
        // The badge opens from a point of glass.
        glass.transform = CGAffineTransform(scaleX: 0.3, y: 0.3)
        glass.alpha = 0
        UIView.animate(springDuration: 0.46, bounce: 0.34) { self.glass.transform = .identity; self.glass.alpha = 1 }
        // The ribbon falls into place, then fills from the top like dye.
        for view in [outline, filled] {
            view.transform = CGAffineTransform(translationX: 0, y: -13).scaledBy(x: 0.86, y: 1.14)
            UIView.animate(springDuration: 0.5, bounce: 0.46, delay: 0.06) { view.transform = .identity }
        }
        reveal.backgroundColor = UIColor.black.cgColor
        reveal.anchorPoint = CGPoint(x: 0.5, y: 0)
        let size = filled.intrinsicContentSize
        reveal.frame = CGRect(x: -4, y: -4, width: size.width + 8, height: size.height + 8)
        filled.layer.mask = reveal
        let fill = CABasicAnimation(keyPath: "transform.scale.y")
        fill.fromValue = 0
        fill.toValue = 1
        fill.duration = 0.3
        fill.beginTime = CACurrentMediaTime() + 0.24
        fill.fillMode = .backwards
        fill.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0, 0.2, 1)
        reveal.add(fill, forKey: "fill")
        let glow = CAKeyframeAnimation(keyPath: "opacity")
        glow.values = [0, 0, 0.9, 0]
        glow.keyTimes = [0, 0.28, 0.5, 1]
        glow.duration = 1
        halo.add(glow, forKey: "glow")
        let center = CGPoint(x: glass.frame.midX, y: glass.frame.midY)
        for i in 0..<7 {
            let spark = CALayer()
            let wide = i.isMultiple(of: 2) ? 3.4 : 2.2
            spark.bounds = CGRect(x: 0, y: 0, width: wide, height: wide)
            spark.cornerRadius = wide / 2
            spark.backgroundColor = Self.gold.resolvedColor(with: traitCollection).cgColor
            spark.position = center
            spark.opacity = 0
            layer.addSublayer(spark)
            let angle = -.pi * (0.08 + 0.84 * Double(i) / 6), reach = 26.0 + Double((i * 5) % 11)
            let path = CGMutablePath()
            path.move(to: center)
            path.addQuadCurve(to: CGPoint(x: center.x + cos(angle) * reach * 1.15, y: center.y + sin(angle) * reach * 0.7 + 9),
                              control: CGPoint(x: center.x + cos(angle) * reach * 0.7, y: center.y + sin(angle) * reach))
            let fly = CAKeyframeAnimation(keyPath: "position")
            fly.path = path
            fly.calculationMode = .cubicPaced
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 1, 0]
            fade.keyTimes = [0, 0.1, 0.5, 1]
            let shrink = CABasicAnimation(keyPath: "transform.scale")
            shrink.toValue = 0.2
            let group = CAAnimationGroup()
            group.animations = [fly, fade, shrink]
            group.duration = 0.62
            group.beginTime = CACurrentMediaTime() + 0.36
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            CATransaction.begin()
            CATransaction.setCompletionBlock { spark.removeFromSuperlayer() }
            spark.add(group, forKey: "spark")
            CATransaction.commit()
        }
    }
}

private final class BookmarkTap: UITapGestureRecognizer {
    private let run: () -> Void
    init(_ run: @escaping () -> Void) {
        self.run = run
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(fire))
    }
    @objc private func fire() { run() }
}
