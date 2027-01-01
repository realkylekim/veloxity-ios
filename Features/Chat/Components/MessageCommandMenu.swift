import UIKit

/// Commands under a lifted message. One highlight belongs to the whole list and
/// travels between rows, whether the finger taps, slides in, or hovers.
final class MessageCommandMenu: UIView, IconManaged {
    private let glass = UIVisualEffectView(effect:glassMaterial())
    private let content = UIView()
    /// The page this list lies on. It is never cut, so the page scrolls instead.
    weak var page: UIScrollView?
    private let rows = UIStackView()
    private let pill = UIView()
    private var buttons: [UIButton] = []
    private var icons: [UIImageView] = []
    private let items: [PaletteItem]
    private let run: (PaletteItem) -> Void
    private(set) var highlighted: Int?
    private var sample: (point:CGPoint,time:CFTimeInterval)?
    private lazy var press = UILongPressGestureRecognizer(target:self,action:#selector(slide(_:)))

    init(_ items:[PaletteItem],run:@escaping (PaletteItem) -> Void) {
        self.items = items
        self.run = run
        super.init(frame:.zero)
        addSubview(glass)
        glass.clipsToBounds = true
        glass.layer.cornerCurve = .continuous
        if #available(iOS 26,*) { glass.cornerConfiguration = .uniformCorners(radius:26) }
        else { glass.layer.cornerRadius = 26 }
        glass.contentView.backgroundColor = TideTheme.button.color.withAlphaComponent(glass.effect == nil ? 1 : 0.5)
        glass.contentView.addSubview(content)
        pill.layer.cornerRadius = 20
        pill.layer.cornerCurve = .continuous
        pill.alpha = 0
        pill.isUserInteractionEnabled = false
        content.addSubview(pill)
        rows.axis = .vertical
        rows.isLayoutMarginsRelativeArrangement = true
        rows.directionalLayoutMargins = .init(top:6,leading:6,bottom:6,trailing:6)
        // The rows keep their own height. The glass around them is sized to match, and must never press on them.
        content.addSubview(rows)
        rows.translatesAutoresizingMaskIntoConstraints = false
        let far = rows.trailingAnchor.constraint(equalTo:content.trailingAnchor); far.priority = .init(999)
        NSLayoutConstraint.activate([rows.topAnchor.constraint(equalTo:content.topAnchor),rows.leadingAnchor.constraint(equalTo:content.leadingAnchor),far])
        for (index,item) in items.enumerated() { add(item,at:index) }
        press.minimumPressDuration = 0
        addGestureRecognizer(press)
        addGestureRecognizer(UIHoverGestureRecognizer(target:self,action:#selector(hover(_:))))
    }
    required init?(coder:NSCoder) { fatalError() }

    private func add(_ item:PaletteItem,at index:Int) {
        if item.destructive, index > 0 {
            let gap = UIView(), line = UIView()
            line.backgroundColor = .separator
            gap.install(line)
            rows.addArrangedSubview(gap)
            NSLayoutConstraint.activate([
                line.heightAnchor.constraint(equalToConstant:1 / max(1,traitCollection.displayScale)),
                line.leadingAnchor.constraint(equalTo:gap.leadingAnchor,constant:13),
                line.trailingAnchor.constraint(equalTo:gap.trailingAnchor,constant:-13),
                gap.heightAnchor.constraint(equalToConstant:9),
                line.centerYAnchor.constraint(equalTo:gap.centerYAnchor)
            ])
        }
        let button = UIButton(type:.custom)
        let title = UILabel()
        title.text = item.title
        title.font = .face(forTextStyle:.body)
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 2
        title.textColor = item.destructive ? .systemRed : TideTheme.ink.color
        let icon = UIImageView(image:MessageGlyph.image(item.icon))
        icon.contentMode = .center
        icon.tintColor = title.textColor
        button.install(title)
        button.install(icon)
        button.accessibilityLabel = item.title
        button.addAction(UIAction { [weak self] _ in self?.activate(index) },for:.touchUpInside)
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(greaterThanOrEqualToConstant:45),
            title.leadingAnchor.constraint(equalTo:button.leadingAnchor,constant:13),
            title.topAnchor.constraint(greaterThanOrEqualTo:button.topAnchor,constant:9),
            title.centerYAnchor.constraint(equalTo:button.centerYAnchor),
            title.trailingAnchor.constraint(equalTo:icon.leadingAnchor,constant:-12),
            icon.widthAnchor.constraint(equalToConstant:24),
            icon.trailingAnchor.constraint(equalTo:button.trailingAnchor,constant:-13),
            icon.centerYAnchor.constraint(equalTo:button.centerYAnchor)
        ])
        buttons.append(button)
        icons.append(icon)
        rows.addArrangedSubview(button)
    }

    func height(for width:CGFloat) -> CGFloat {
        ceil(rows.systemLayoutSizeFitting(CGSize(width:width,height:0),
            withHorizontalFittingPriority:.required,verticalFittingPriority:.fittingSizeLevel).height)
    }

    func place(_ frame:CGRect,leading:Bool) {
        bounds.size = frame.size
        center = CGPoint(x:frame.midX,y:frame.midY)
        glass.frame = bounds
        content.frame = bounds
        // A page that scrolls still needs its first drag; a short hold slides.
        press.minimumPressDuration = page?.isScrollEnabled == true ? 0.16 : 0
        content.layoutIfNeeded()
    }

    func unfold(from trailing:Bool) {
        let shift = bounds.width * 0.06 * (trailing ? 1 : -1)
        transform = CGAffineTransform(translationX:shift,y:-bounds.height*0.06).scaledBy(x:0.88,y:0.88)
    }

    func row(at point:CGPoint) -> Int? {
        guard bounds.contains(point) else { return nil }
        let inside = convert(point,to:rows)
        return buttons.firstIndex { button in
            let frame = button.frame
            return frame.minY <= inside.y && inside.y < frame.maxY
        }
    }

    /// Moves the highlight under `point`, or lets it go outside the list.
    func scrub(_ point:CGPoint?) {
        let next = point.flatMap(row(at:))
        let now = CACurrentMediaTime()
        let distance = point.flatMap { p in sample.map { hypot(p.x-$0.point.x,p.y-$0.point.y) } } ?? 0
        let speed = sample.map { distance / max(1/240,now-$0.time) } ?? 0
        sample = point.map { ($0,now) }
        guard next != highlighted else { return }
        let previous = highlighted
        highlighted = next
        if let next {
            TouchFeedback.shared.play(.detent,velocity:speed,distance:distance)
            IconMotion(items[next].icon)?.play(on:icons[next])
        }
        move(from:previous,to:next)
    }

    /// Runs the row under the finger. Outside the list nothing happens.
    @discardableResult func finish(at point:CGPoint) -> Bool {
        let target = row(at:point)
        guard let target, target == highlighted else { scrub(nil); return false }
        activate(target)
        return true
    }

    private func activate(_ index:Int) {
        guard items.indices.contains(index) else { return }
        isUserInteractionEnabled = false
        run(items[index])
    }

    private func move(from previous:Int?,to next:Int?) {
        let reduce = UIAccessibility.isReduceMotionEnabled
        guard let next else {
            UIView.animate(withDuration:reduce ? 0.1 : 0.22,delay:0,options:[.beginFromCurrentState,.allowUserInteraction,.curveEaseOut]) {
                self.pill.alpha = 0
                if !reduce { self.pill.transform = CGAffineTransform(scaleX:0.97,y:0.86) }
            }
            return
        }
        let target = buttons[next].frame
        let color: UIColor = items[next].destructive ? .systemRed.withAlphaComponent(0.16) : .secondarySystemFill
        func settle() {
            pill.bounds.size = target.size
            pill.center = CGPoint(x:target.midX,y:target.midY)
            pill.backgroundColor = color
        }
        guard let previous, pill.alpha > 0, !reduce else {
            UIView.performWithoutAnimation {
                pill.transform = .identity
                settle()
                if !reduce { pill.transform = CGAffineTransform(scaleX:0.97,y:0.9) }
            }
            UIView.animate(withDuration:0.16,delay:0,options:[.beginFromCurrentState,.allowUserInteraction,.curveEaseOut]) {
                self.pill.alpha = 1
                self.pill.transform = .identity
            }
            return
        }
        // Reach toward the new row first, then let the trailing edge catch up.
        let reach = min(1.22,1 + CGFloat(abs(next-previous))*0.12)
        UIView.animate(withDuration:0.34,delay:0,usingSpringWithDamping:0.74,initialSpringVelocity:0,options:[.beginFromCurrentState,.allowUserInteraction]) {
            settle()
        }
        UIView.animateKeyframes(withDuration:0.3,delay:0,options:[.beginFromCurrentState,.allowUserInteraction,.calculationModeCubic]) {
            UIView.addKeyframe(withRelativeStartTime:0,relativeDuration:0.34) { self.pill.transform = CGAffineTransform(scaleX:0.985,y:reach) }
            UIView.addKeyframe(withRelativeStartTime:0.34,relativeDuration:0.66) { self.pill.transform = .identity }
        }
    }

    @objc private func slide(_ gesture:UILongPressGestureRecognizer) {
        let point = gesture.location(in:self)
        switch gesture.state {
        case .began:
            if let page, page.isScrollEnabled {
                page.panGestureRecognizer.isEnabled = false
                page.panGestureRecognizer.isEnabled = true
            }
            scrub(point)
        case .changed:
            follow(point)
            scrub(point)
        case .ended: finish(at:point)
        default: scrub(nil)
        }
        if gesture.state != .began && gesture.state != .changed { sample = nil }
    }

    /// Holding near the end of the screen brings the next rows in.
    private func follow(_ point:CGPoint) {
        guard let page, page.isScrollEnabled, bounds.contains(point) else { return }
        let y = convert(point,to:page).y-page.contentOffset.y
        let end = page.contentSize.height+page.adjustedContentInset.bottom-page.bounds.height
        if y < page.adjustedContentInset.top+70 { page.contentOffset.y = max(-page.adjustedContentInset.top,page.contentOffset.y-5) }
        else if y > page.bounds.height-page.adjustedContentInset.bottom-30 { page.contentOffset.y = min(end,page.contentOffset.y+5) }
    }

    @objc private func hover(_ gesture:UIHoverGestureRecognizer) {
        scrub(gesture.state == .began || gesture.state == .changed ? gesture.location(in:self) : nil)
    }
}
