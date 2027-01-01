import UIKit

/// The head of the About page. The mark keeps count when it is tapped: each
/// tap in a row is one Mach faster, and at Mach 5 it leaves the page. The
/// ghost keeps its place until it returns. Holding the mark calls the ghost
/// straight away.
final class AboutHero:UITableViewCell {
    private let mark = NeedleMark(side:84)
    private let ghost = UIImageView(image:GhostMark.solid(60))
    private let version = UILabel()
    private let release:String
    private var speed = 0
    private var away = false
    private var rest:Task<Void,Never>?

    init(version release:String) {
        self.release = release
        super.init(style:.default,reuseIdentifier:nil)
        backgroundColor = .clear
        selectionStyle = .none
        let stage = UIView()
        stage.isAccessibilityElement = true
        stage.accessibilityIdentifier = "about.mark"
        stage.accessibilityLabel = "Veloxity"
        stage.accessibilityTraits = .button
        stage.install(ghost)
        stage.install(mark)
        ghost.tintColor = TideTheme.ghost.color
        ghost.alpha = 0
        let name = UILabel()
        name.text = "Veloxity"
        name.font = TideTheme.serif(34,.regular,.largeTitle)
        name.textColor = TideTheme.ink.color
        name.adjustsFontForContentSizeCategory = true
        version.text = release
        version.font = UIFont.face(forTextStyle:.subheadline)
        version.textColor = TideTheme.secondary.color
        version.adjustsFontForContentSizeCategory = true
        version.accessibilityIdentifier = "about.version"
        let column = UIStackView(arrangedSubviews:[stage,name,version])
        column.axis = .vertical
        column.alignment = .center
        column.spacing = 4
        column.setCustomSpacing(18,after:stage)
        contentView.install(column)
        NSLayoutConstraint.activate([
            stage.widthAnchor.constraint(equalToConstant:120),stage.heightAnchor.constraint(equalToConstant:100),
            mark.centerXAnchor.constraint(equalTo:stage.centerXAnchor),mark.centerYAnchor.constraint(equalTo:stage.centerYAnchor),
            ghost.centerXAnchor.constraint(equalTo:stage.centerXAnchor),ghost.centerYAnchor.constraint(equalTo:stage.centerYAnchor),
            column.centerXAnchor.constraint(equalTo:contentView.centerXAnchor),
            column.topAnchor.constraint(equalTo:contentView.topAnchor,constant:28),
            column.bottomAnchor.constraint(equalTo:contentView.bottomAnchor,constant:-32)
        ])
        stage.addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(accelerate)))
        stage.addGestureRecognizer(UILongPressGestureRecognizer(target:self,action:#selector(call(_:))))
    }
    required init?(coder:NSCoder) { fatalError() }
    deinit { rest?.cancel() }

    @objc private func accelerate() {
        guard !away else { return }
        speed += 1
        TouchFeedback.shared.play(speed < 5 ? .expand : .confirm)
        version.text = speed == 1 ? release : "Mach \(speed)"
        rest?.cancel()
        if speed == 5 { leave(); return }
        if !UIAccessibility.isReduceMotionEnabled { mark.rush(speed) }
        rest = Task { [weak self] in
            try? await Task.sleep(for:.seconds(1.4))
            guard !Task.isCancelled else { return }
            self?.settle()
        }
    }
    @objc private func call(_ press:UILongPressGestureRecognizer) {
        guard press.state == .began, !away else { return }
        rest?.cancel()
        TouchFeedback.shared.play(.confirm)
        leave()
    }
    private func settle() {
        speed = 0
        UIView.transition(with:version,duration:0.2,options:.transitionCrossDissolve) { self.version.text = self.release }
    }

    private func leave() {
        away = true
        let reduced = UIAccessibility.isReduceMotionEnabled
        let distance = max(bounds.width,window?.bounds.width ?? bounds.width)
        if !reduced { wind(distance) }
        UIView.animate(withDuration:0.34,delay:0,options:.curveEaseIn) {
            self.mark.alpha = 0
            // The slices of the mark lean up and to the right. It leaves that way.
            if !reduced { self.mark.transform = CGAffineTransform(translationX:distance * 0.6,y:-distance * 0.33) }
        }
        UIView.animate(withDuration:0.12,delay:0.36) { self.ghost.alpha = 1 }
        DispatchQueue.main.asyncAfter(deadline:.now() + 0.36) { [weak self] in
            guard let self, away else { return }
            GhostMark.jiggle(ghost,from:CGPoint(x:0,y:34))
        }
        if !reduced {
            let sway = CAKeyframeAnimation(keyPath:"transform.rotation.z")
            sway.values = [0,-0.2,0.18,-0.14,0.1,0]
            sway.duration = 1.3
            sway.beginTime = CACurrentMediaTime() + 1.3
            ghost.layer.add(sway,forKey:"wave")
        }
        rest = Task { [weak self] in
            try? await Task.sleep(for:.seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.arrive(distance,reduced)
        }
    }
    private func arrive(_ distance:CGFloat,_ reduced:Bool) {
        if !reduced { mark.transform = CGAffineTransform(translationX:-distance * 0.6,y:distance * 0.33) }
        UIView.animate(withDuration:0.26,delay:reduced ? 0 : 0.14,options:.curveEaseIn) {
            self.ghost.alpha = 0
            if !reduced { self.ghost.transform = CGAffineTransform(translationX:44,y:-30).rotated(by:0.5) }
        }
        UIView.animate(withDuration:0.62,delay:0,usingSpringWithDamping:0.7,initialSpringVelocity:0,options:.allowUserInteraction) {
            self.mark.alpha = 1
            self.mark.transform = .identity
        } completion:{ _ in
            self.away = false
            self.settle()
        }
    }
    /// A gust that follows the mark across the page.
    private func wind(_ distance:CGFloat) {
        let origin = CGPoint(x:contentView.bounds.midX,y:78)
        let color = TideTheme.controlAccent.color.resolvedColor(with:traitCollection)
        for index in 0..<16 {
            let length = CGFloat.random(in:36...120)
            let streak = CALayer()
            streak.bounds = CGRect(x:0,y:0,width:length,height:CGFloat.random(in:2...5))
            streak.cornerRadius = streak.bounds.height / 2
            streak.backgroundColor = color.withAlphaComponent(.random(in:0.25...0.8)).cgColor
            streak.setAffineTransform(CGAffineTransform(rotationAngle:-0.5))
            let drift = CGFloat.random(in:-120...120)
            let start = CGPoint(x:origin.x - distance * 0.62 + drift * 0.48,y:origin.y + distance * 0.34 + drift * 0.88)
            let end = CGPoint(x:start.x + distance * 1.4,y:start.y - distance * 0.765)
            streak.position = end
            streak.opacity = 0
            contentView.layer.addSublayer(streak)
            let run = CABasicAnimation(keyPath:"position")
            run.fromValue = start
            run.toValue = end
            let show = CAKeyframeAnimation(keyPath:"opacity")
            show.values = [0,1,1,0]
            show.keyTimes = [0,0.15,0.7,1]
            let group = CAAnimationGroup()
            group.animations = [run,show]
            group.duration = .random(in:0.42...0.7)
            group.beginTime = CACurrentMediaTime() + Double(index) * 0.018
            group.timingFunction = CAMediaTimingFunction(name:.easeIn)
            CATransaction.begin()
            CATransaction.setCompletionBlock { streak.removeFromSuperlayer() }
            streak.add(group,forKey:"gust")
            CATransaction.commit()
        }
    }
}
