import UIKit

extension Project.Errand.State {
    var words:String {
        switch self {
        case .waiting: L10n.string("Waiting",table:.common)
        case .running: L10n.string("Working",table:.common)
        case .done: L10n.string("Done",table:.common)
        case .failed: L10n.string("Didn’t finish",table:.common)
        case .stopped: L10n.string("Stopped",table:.common)
        }
    }
}

/// The state of a task: a ring that turns while work is going on, then a mark.
final class ErrandMark:UIView {
    private let ring = CAShapeLayer()
    private let symbol = UIImageView()
    var state = Project.Errand.State.waiting { didSet { paint() } }

    init(_ state:Project.Errand.State,side:CGFloat = 20) {
        super.init(frame:.zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        layer.addSublayer(ring)
        ring.fillColor = nil
        ring.lineWidth = 1.75
        ring.lineCap = .round
        symbol.contentMode = .scaleAspectFit
        install(symbol)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant:side),heightAnchor.constraint(equalToConstant:side),
            symbol.centerXAnchor.constraint(equalTo:centerXAnchor),symbol.centerYAnchor.constraint(equalTo:centerYAnchor)
        ])
        self.state = state
        paint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (mark:ErrandMark,_:UITraitCollection) in mark.paint() }
    }
    required init?(coder:NSCoder) { fatalError() }

    private func paint() {
        let name:String?, color:UIColor
        switch state {
        case .waiting,.running: name = nil; color = TideTheme.secondary.color
        case .done: name = "checkmark.circle.fill"; color = TideTheme.AccentChoice.jade.pigment.color
        case .failed: name = "exclamationmark.circle.fill"; color = .systemRed
        case .stopped: name = "stop.circle"; color = TideTheme.secondary.color
        }
        symbol.image = name.flatMap { UIImage(icon:$0,withConfiguration:UIImage.SymbolConfiguration(pointSize:17,weight:.regular)) }
        symbol.tintColor = color
        ring.isHidden = name != nil
        ring.strokeColor = color.resolvedColor(with:traitCollection).cgColor
        ring.lineDashPattern = state == .waiting ? [1.5,3.6] : nil
        spin()
    }
    private func spin() {
        ring.removeAnimation(forKey:"turn")
        guard state == .running, window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let turn = CABasicAnimation(keyPath:"transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = 2 * CGFloat.pi
        turn.duration = 1.1
        turn.repeatCount = .infinity
        ring.add(turn,forKey:"turn")
    }
    override func didMoveToWindow() { super.didMoveToWindow(); spin() }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.bounds = bounds
        ring.position = CGPoint(x:bounds.midX,y:bounds.midY)
        ring.path = UIBezierPath(arcCenter:CGPoint(x:bounds.midX,y:bounds.midY),radius:bounds.width / 2 - 2,startAngle:0,
                                 endAngle:state == .running ? .pi * 1.4 : .pi * 2,clockwise:true).cgPath
        CATransaction.commit()
    }
}

/// The tasks a message handed out, right under its bubble. Each opens its thread.
final class ErrandChips:UIStackView {
    init(_ errands:[Project.Errand],open:@escaping (UUID)->Void) {
        super.init(frame:.zero)
        axis = .vertical
        alignment = .leading
        spacing = 4
        for errand in errands {
            let chip = PressFeedbackButton(type:.custom)
            let mark = ErrandMark(errand.state)
            let title = UILabel()
            title.text = errand.title
            title.font = .face(forTextStyle:.subheadline)
            title.adjustsFontForContentSizeCategory = true
            title.textColor = TideTheme.ink.color
            title.numberOfLines = 1
            let arrow = UIImageView(image:UIImage(icon:"chevron.forward",withConfiguration:UIImage.SymbolConfiguration(pointSize:11,weight:.semibold)))
            arrow.tintColor = TideTheme.secondary.color
            arrow.setContentCompressionResistancePriority(.required,for:.horizontal)
            let line = UIStackView(arrangedSubviews:[mark,title,arrow])
            line.isUserInteractionEnabled = false
            line.alignment = .center
            line.spacing = 9
            chip.install(line)
            chip.backgroundColor = TideTheme.floating.color
            chip.layer.cornerCurve = .continuous
            chip.layer.cornerRadius = 20
            chip.accessibilityLabel = errand.title
            chip.accessibilityValue = errand.state.words
            chip.accessibilityIdentifier = "errand"
            chip.addAction(UIAction { _ in open(errand.id) },for:.touchUpInside)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo:chip.leadingAnchor,constant:12),
                line.trailingAnchor.constraint(equalTo:chip.trailingAnchor,constant:-14),
                line.topAnchor.constraint(equalTo:chip.topAnchor,constant:10),
                line.bottomAnchor.constraint(equalTo:chip.bottomAnchor,constant:-10),
                chip.heightAnchor.constraint(greaterThanOrEqualToConstant:TideTheme.hit)
            ])
            addArrangedSubview(chip)
        }
    }
    required init(coder:NSCoder) { fatalError() }
}
