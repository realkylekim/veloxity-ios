import CoreMotion
import UIKit

/// The first thing a new person sees. One heap of small blades builds each picture and becomes the next one under the
/// finger that swipes. The words stay still and short.
@MainActor final class Welcome: UIViewController, UIGestureRecognizerDelegate {
    var proceed: (() -> Void)?
    private static let pages = ["meet","private","search","ready"]
    private let field = FilingField(poses:[(0.06,-0.22,0),(0.05,-0.5,0),(0.36,1.9,0.26),(0,0,0)])
    private let words = UIView()
    private let onward = PressFeedbackButton(type:.custom)
    private let skip = PressFeedbackButton(type:.system)
    private let steps = StepBlades(count:4)
    private var columns:[UIStackView] = []
    private var page = 0
    private var place:CGFloat = 0 { didSet { move() } }
    private var glide:CADisplayLink?
    private var goal:CGFloat = 0, pace:CGFloat = 0, held:CGFloat?
    private var started = false, leaving = false
    private let motion = CMMotionManager()
    private var level:CMAttitude?
    private var still:Bool { UIAccessibility.isReduceMotionEnabled }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TideTheme.paper.color
        if let field {
            view.addSubview(field)
            fill()
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (page:Welcome,_) in page.fill() }
        }
        view.addSubview(words)
        words.isUserInteractionEnabled = false
        for name in Self.pages {
            let title = UILabel(), body = UILabel()
            title.text = L10n.string("welcome.\(name).title",table:.common)
            title.font = UIFontMetrics(forTextStyle:.title1).scaledFont(for:Typeface.heading.font(33,.medium),maximumPointSize:52)
            title.textColor = TideTheme.ink.color
            title.accessibilityTraits = .header
            body.text = L10n.string("welcome.\(name).body",table:.common)
            body.font = UIFontMetrics(forTextStyle:.body).scaledFont(for:.face(ofSize:17,weight:.regular),maximumPointSize:30)
            body.textColor = TideTheme.reply.color
            for label in [title,body] { label.numberOfLines = 0; label.textAlignment = .center; label.adjustsFontForContentSizeCategory = true; label.lineBreakStrategy = .hangulWordPriority }
            let column = UIStackView(arrangedSubviews:[title,body])
            column.axis = .vertical
            column.spacing = 10
            columns.append(column)
            words.addSubview(column)
        }
        var look = UIButton.Configuration.filled().typed
        look.baseBackgroundColor = TideTheme.ink.color
        look.baseForegroundColor = TideTheme.paper.color
        look.cornerStyle = .capsule
        look.titleTextAttributesTransformer = .init { old in
            var new = old
            new.font = UIFontMetrics.default.scaledFont(for:.face(ofSize:18,weight:.semibold),maximumPointSize:28)
            return new
        }
        onward.configuration = look
        onward.accessibilityIdentifier = "welcome-continue"
        onward.addAction(UIAction { [weak self] _ in self?.forward() },for:.touchUpInside)
        view.addSubview(onward)
        var quiet = UIButton.Configuration.plain().typed
        quiet.title = L10n.string("welcome.skip",table:.common)
        quiet.baseForegroundColor = TideTheme.secondary.color
        quiet.contentInsets = .init(top:12,leading:14,bottom:12,trailing:14)
        skip.configuration = quiet
        skip.accessibilityIdentifier = "welcome-skip"
        skip.addAction(UIAction { [weak self] _ in self?.exit() },for:.touchUpInside)
        view.addSubview(skip)
        view.addSubview(steps)
        steps.isAccessibilityElement = true
        steps.accessibilityTraits = .adjustable
        steps.accessibilityIdentifier = "welcome-steps"
        steps.changed = { [weak self] by in self.map { $0.go(to:$0.page + by) } }
        let swipe = UIPanGestureRecognizer(target:self,action:#selector(drag(_:)))
        swipe.delegate = self
        view.addGestureRecognizer(swipe)
        let touch = UILongPressGestureRecognizer(target:self,action:#selector(stir(_:)))
        touch.minimumPressDuration = 0
        touch.cancelsTouchesInView = false
        touch.delegate = self
        view.addGestureRecognizer(touch)
        settle()
        move()
    }
    deinit { glide?.invalidate() }

    private func fill() {
        var pictures = WelcomePictures(traitCollection)
        field?.set(pictures.all())
    }

    // MARK: Room

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame.insetBy(dx:22,dy:10)
        guard safe.width > 0, safe.height > 0 else { return }
        var art = safe, copy = safe
        var split = safe.width > safe.height * 1.14
        // An open book keeps the picture on one leaf and the words on the other.
        if #available(iOS 27.1,*), let hinge = view.reservedRegions(kind:.division).first(where:{ $0.frame.intersects(safe) })?.frame {
            split = true
            if hinge.height > hinge.width {
                art.size.width = hinge.minX - safe.minX - 12
                copy.origin.x = hinge.maxX + 12; copy.size.width = safe.maxX - copy.minX
            } else {
                art.size.height = hinge.minY - safe.minY - 12
                copy.origin.y = hinge.maxY + 12; copy.size.height = safe.maxY - copy.minY
            }
        } else if split {
            art.size.width = safe.width / 2 - 12
            copy.origin.x = safe.midX + 12; copy.size.width = safe.maxX - copy.minX
        }
        field?.frame = view.bounds
        let skipSize = skip.sizeThatFits(safe.size), rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        skip.frame = CGRect(x:rtl ? safe.minX - 14 : safe.maxX - skipSize.width + 14,y:safe.minY - 2,width:skipSize.width,height:max(44,skipSize.height))
        let width = min(420,copy.width), high = max(56,min(84,onward.sizeThatFits(CGSize(width:width,height:200)).height))
        let tallest = min(copy.height * (split ? 0.6 : 0.42),columns.map { $0.systemLayoutSizeFitting(CGSize(width:width,height:0),withHorizontalFittingPriority:.required,verticalFittingPriority:.fittingSizeLevel).height }.max() ?? 0)
        let block = tallest + 26 + 24 + 22 + high, bottom = split ? copy.midY + block / 2 : copy.maxY - 6
        onward.frame = CGRect(x:copy.midX - width / 2,y:bottom - high,width:width,height:high)
        steps.frame = CGRect(x:copy.midX - 60,y:onward.frame.minY - 22 - 24,width:120,height:24)
        words.frame = CGRect(x:copy.midX - width / 2,y:steps.frame.minY - 26 - tallest,width:width,height:tallest)
        for column in columns {
            column.bounds = CGRect(x:0,y:0,width:width,height:tallest)
            let need = column.systemLayoutSizeFitting(CGSize(width:width,height:0),withHorizontalFittingPriority:.required,verticalFittingPriority:.fittingSizeLevel).height
            column.bounds.size.height = min(need,tallest)
        }
        let room = split ? art : CGRect(x:art.minX,y:skip.frame.maxY,width:art.width,height:words.frame.minY - skip.frame.maxY - 20)
        field?.heart = CGPoint(x:room.midX,y:room.midY)
        field?.reach = max(60,min(room.width * 0.52,room.height * 0.43,320))
        field?.room = split ? -100...10_000 : (skip.frame.maxY - 26)...(words.frame.minY - 4)
        move()
    }
    private func move() {
        field?.page = min(3,max(0,place))
        let way:CGFloat = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        for (index,column) in columns.enumerated() {
            let off = CGFloat(index) - place
            // The words pass faster than the picture changes, so two are never on top of each other.
            column.alpha = max(0,1 - abs(off) * 2.4)
            column.center = CGPoint(x:words.bounds.midX + (still ? 0 : off * 90 * way),y:column.bounds.height / 2)
            column.accessibilityElementsHidden = index != page
        }
        steps.place = place
    }
    private func settle() {
        onward.configuration?.title = L10n.string(page == 3 ? "Let’s go" : "welcome.continue",table:.common)
        skip.isUserInteractionEnabled = page < 3
        UIView.animate(withDuration:0.2) { self.skip.alpha = self.page < 3 ? 1 : 0 }
        skip.isAccessibilityElement = page < 3
        steps.accessibilityValue = L10n.number(page + 1) + " / " + L10n.number(4)
    }

    // MARK: From one to the next

    private func forward() { if page == 3 { exit() } else { go(to:page + 1) } }
    private func go(to index:Int,pace start:CGFloat = 0) {
        let index = min(3,max(0,index)), changed = index != page
        page = index
        goal = CGFloat(index)
        if changed { TouchFeedback.shared.play(.detent); settle(); UIAccessibility.post(notification:.screenChanged,argument:columns[index].arrangedSubviews.first) }
        guard !still else {
            UIView.transition(with:view,duration:0.3,options:.transitionCrossDissolve) { self.place = self.goal }
            return
        }
        pace = start
        guard glide == nil else { return }
        let link = CADisplayLink(target:self,selector:#selector(tick(_:)))
        link.add(to:.main,forMode:.common)
        glide = link
    }
    @objc private func tick(_ link:CADisplayLink) {
        let step = min(1 / 30,CGFloat(link.targetTimestamp - link.timestamp))
        pace += ((goal - place) * 26 - pace * 9.6) * step
        place += pace * step
        if abs(goal - place) < 0.001, abs(pace) < 0.01 { place = goal; stop() }
    }
    private func stop() { glide?.invalidate(); glide = nil }
    @objc private func drag(_ pan:UIPanGestureRecognizer) {
        let way:CGFloat = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? 1 : -1, wide = max(1,min(view.bounds.width,560))
        switch pan.state {
        case .began: stop(); held = place
        case .changed:
            guard let held, !still else { return }
            let to = held + pan.translation(in:view).x / wide * way
            place = to < 0 ? to * 0.3 : to > 3 ? 3 + (to - 3) * 0.3 : to
        case .ended,.cancelled,.failed:
            guard let held else { return }
            self.held = nil
            let speed = pan.velocity(in:view).x / wide * way, moved = still ? pan.translation(in:view).x / wide * way : place - held
            go(to:abs(speed) > 0.7 ? page + (speed > 0 ? 1 : -1) : abs(moved) > 0.4 ? page + (moved > 0 ? 1 : -1) : page,pace:speed)
        default: break
        }
    }
    @objc private func stir(_ touch:UIGestureRecognizer) {
        let done = touch.state == .ended || touch.state == .cancelled || touch.state == .failed
        field?.touch(done ? nil : touch.location(in:field))
    }
    func gestureRecognizer(_ one:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool { true }
    func gestureRecognizer(_ gesture:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool { !(touch.view is UIControl) }
    func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer else { return true }
        let speed = pan.velocity(in:view)
        return abs(speed.x) > abs(speed.y)
    }

    // MARK: Coming and going

    override func viewDidAppear(_ animated:Bool) {
        super.viewDidAppear(animated)
        // Tilting the phone tilts the picture a little.
        if !still, motion.isDeviceMotionAvailable {
            motion.deviceMotionUpdateInterval = 1 / 30
            motion.startDeviceMotionUpdates(to:.main) { [weak self] sample,_ in
                guard let self, let now = sample?.attitude else { return }
                if level == nil { level = now.copy() as? CMAttitude }
                if let level { now.multiply(byInverseOf:level) }
                field?.lean = CGPoint(x:max(-1,min(1,now.roll)),y:max(-1,min(1,now.pitch)))
            }
        }
        guard !started else { return }
        started = true
        // An interrupted first visit still counts once the guide was visible.
        UserDefaults.standard.set(true,forKey:"welcomeCompleted")
        guard !still else { return }
        for (index,part) in [words,steps,onward].enumerated() {
            part.alpha = 0
            UIView.animate(withDuration:0.5,delay:0.75 + Double(index) * 0.1,options:[.curveEaseOut,.allowUserInteraction]) { part.alpha = 1 }
        }
    }
    override func viewDidDisappear(_ animated:Bool) {
        super.viewDidDisappear(animated)
        motion.stopDeviceMotionUpdates()
        stop()
    }
    private func exit() {
        guard !leaving else { return }
        leaving = true
        view.isUserInteractionEnabled = false
        TouchFeedback.shared.play(.expand)
        stop()
        if !still { field?.leave() }
        UIView.animate(withDuration:still ? 0.15 : 0.3,delay:0,options:.curveEaseIn) { for part in [self.words,self.steps,self.onward,self.skip] { part.alpha = 0 } }
        UIView.animate(withDuration:still ? 0.2 : 0.42,delay:still ? 0 : 0.2,options:.curveEaseIn) { self.view.alpha = 0 } completion: { _ in self.proceed?() }
    }
}

/// Four blades instead of dots. The one for this page stands up and takes the colour.
private final class StepBlades: UIView {
    var changed:((Int)->Void)?
    var place:CGFloat = 0 { didSet { arrange() } }
    private let blades:[CALayer]
    init(count:Int) {
        blades = (0..<count).map { _ in CALayer() }
        super.init(frame:.zero)
        blades.forEach { $0.cornerCurve = .continuous; layer.addSublayer($0) }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view:StepBlades,_) in view.arrange() }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() { super.layoutSubviews(); arrange() }
    private func arrange() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        for (index,blade) in blades.enumerated() {
            let near = max(0,1 - abs(CGFloat(index) - place)), x = (CGFloat(index) - CGFloat(blades.count - 1) / 2) * 20 * (rtl ? -1 : 1)
            blade.bounds = CGRect(x:0,y:0,width:5,height:10 + near * 10)
            blade.cornerRadius = 2.5
            blade.position = CGPoint(x:bounds.midX + x,y:bounds.midY)
            blade.setAffineTransform(CGAffineTransform(rotationAngle:(CGFloat(index) - place) * 0.24 * (rtl ? -1 : 1)))
            blade.backgroundColor = (near > 0.5 ? TideTheme.controlAccent.color : TideTheme.tertiary.color).resolvedColor(with:traitCollection).cgColor
        }
        CATransaction.commit()
    }
    override func accessibilityIncrement() { changed?(1) }
    override func accessibilityDecrement() { changed?(-1) }
}
