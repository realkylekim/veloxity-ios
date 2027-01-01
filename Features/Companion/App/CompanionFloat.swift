import SwiftUI
import UIKit

/// What the window and the live page tell each other. The page outlives every
/// change of size, so neither ever rebuilds the other.
@MainActor final class CompanionScreen {
    var floating = false { didSet { if floating != oldValue { changed(floating) } } }
    /// Set by the page.
    var changed: (Bool) -> Void = { _ in }
    /// Set by the page. Stops listening and speaking and closes the diary day.
    var finish: () -> Void = {}
    /// Set by the page. What the small window can say and do for her.
    enum Voice { case quiet, listening, thinking, speaking }
    var voice = Voice.quiet { didSet { if voice != oldValue { voiceChanged() } } }
    var voiceChanged: () -> Void = {}
    var talk: () -> Void = {}
    var level: () -> Double = { 0 }
    /// The status side of an unfolded Duo, measured by the window.
    var rail: CompanionRail? { didSet { if rail != oldValue { railChanged(rail) } } }
    var railChanged: (CompanionRail?) -> Void = { _ in }
    /// Set by the page. False while a sheet or an unsaved edit needs the screen.
    var canFloat: () -> Bool = { false }
}

/// Keeps the companion above the rest of the app, either filling the screen or
/// as a small window in a corner. The page is never moved between hierarchies:
/// the same view is scaled and cropped, so its Metal layer stays alive.
@MainActor final class CompanionFloat {
    static let shared = CompanionFloat()

    private var window: PassthroughWindow?
    private var room: CompanionRoom?
    private weak var previous: UIWindow?

    var isShown: Bool { room != nil }
    var isFloating: Bool { room?.floating == true }
    /// Where the small window is, for others to keep clear of it.
    var smallFrame: CGRect? { room.flatMap { $0.floating ? $0.cardFrame : nil } }

    func present(_ page: UIViewController, screen: CompanionScreen, over presenter: UIViewController) {
        guard room == nil, let scene = presenter.viewIfLoaded?.window?.windowScene else { return }
        previous = presenter.view.window
        let window = PassthroughWindow(windowScene: scene)
        // Above the app and its sheets, below the launch curtain and alerts.
        window.windowLevel = .normal + 0.25
        window.backgroundColor = .clear
        let room = CompanionRoom(page: page, screen: screen, below: previous)
        room.didFloat = { [weak self] in self?.returnKeyboard() }
        room.didRestore = { [weak window] in window?.makeKey() }
        room.didEnd = { [weak self] in self?.tearDown() }
        window.rootViewController = room
        window.room = room
        self.window = window
        self.room = room
        presenter.view.window?.endEditing(true)
        window.makeKeyAndVisible()
        room.arrive()
    }

    func minimise() { room?.float() }
    func restore() { room?.restore() }
    func end() { room?.end() }

    private func returnKeyboard() {
        guard window?.isKeyWindow == true else { return }
        previous?.makeKey()
    }

    private func tearDown() {
        returnKeyboard()
        window?.isHidden = true
        window?.rootViewController = nil
        window?.windowScene = nil
        window = nil
        room = nil
    }
}

private final class PassthroughWindow: UIWindow {
    weak var room: CompanionRoom?
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let room, room.floating, room.presentedViewController == nil else { return super.hitTest(point, with: event) }
        return room.contains(point) ? super.hitTest(point, with: event) : nil
    }
}

/// One rounded card that is either the whole screen or a corner of it.
final class CompanionRoom: UIViewController, UIGestureRecognizerDelegate {
    enum Corner: CaseIterable { case topLeading, topTrailing, bottomLeading, bottomTrailing }

    var didFloat: () -> Void = {}
    var didRestore: () -> Void = {}
    var didEnd: () -> Void = {}

    private let page: UIViewController
    private let screen: CompanionScreen
    private weak var below: UIWindow?
    /// Carries the shadow. The clip inside carries the corners.
    private let card = UIView()
    private let clip = UIView()
    /// One line around her. It is quiet until someone speaks.
    private let rim = CAShapeLayer()
    private let shade = UIView()
    private let word = UILabel()
    private let close = UIButton(type: .custom)
    private let expand = UIButton(type: .custom)
    private let talk = UIButton(type: .custom)
    private let grip = UIView()
    private var keys: [UIView] { [close, expand, talk] }
    private var corner = Corner.bottomTrailing
    /// Slid under the edge of the display. She goes on listening and speaking.
    private var tucked = false
    private var showing = false
    private var hiding: Task<Void, Never>?
    private var pinched: CGFloat?
    private var clock: CADisplayLink?
    private var loudness: CGFloat = 0
    private var keyboard: CGFloat = 0
    private var morph: UIViewPropertyAnimator?
    private var pulling = false
    private(set) var floating = false
    private var ending = false

    static let widths: [CGFloat] = [132, 168, 216]
    private static let widthKey = "companion.float.width"
    private var width = CompanionRoom.widths[0]
    private var floatSize: CGSize { CGSize(width: width, height: width * 1.5) }
    private var radius: CGFloat { 22 + width * 0.05 }
    private let margin: CGFloat = 14
    private let peek: CGFloat = 30

    init(page: UIViewController, screen: CompanionScreen, below: UIWindow?) {
        self.page = page
        self.screen = screen
        self.below = below
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        below?.rootViewController?.supportedInterfaceOrientations ?? super.supportedInterfaceOrientations
    }
    override var preferredStatusBarStyle: UIStatusBarStyle {
        floating ? (below?.traitCollection.userInterfaceStyle == .dark ? .lightContent : .darkContent) : .lightContent
    }
    private var reduced: Bool { UIAccessibility.isReduceMotionEnabled }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowRadius = 22
        card.layer.shadowOffset = CGSize(width: 0, height: 10)
        card.layer.shadowOpacity = 0
        clip.backgroundColor = .black
        clip.clipsToBounds = true
        clip.layer.cornerCurve = .continuous
        view.addSubview(card)
        card.addSubview(clip)

        addChild(page)
        page.view.backgroundColor = .black
        clip.addSubview(page.view)
        page.didMove(toParent: self)

        let kept = UserDefaults.standard.double(forKey: Self.widthKey)
        width = Self.widths.min { abs($0 - kept) < abs($1 - kept) } ?? Self.widths[0]
        rim.fillColor = nil
        rim.opacity = 0
        clip.layer.addSublayer(rim)

        shade.backgroundColor = UIColor(white: 0, alpha: 0.34)
        shade.isUserInteractionEnabled = false
        shade.alpha = 0
        clip.addSubview(shade)
        word.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .face(ofSize: 13, weight: .medium), maximumPointSize: 17)
        word.textColor = .white
        word.textAlignment = .center
        word.adjustsFontSizeToFitWidth = true
        word.minimumScaleFactor = 0.7
        word.layer.shadowOpacity = 0.7
        word.layer.shadowRadius = 4
        word.layer.shadowOffset = .zero
        word.isAccessibilityElement = false
        word.alpha = 0
        clip.addSubview(word)
        grip.backgroundColor = .white
        grip.layer.cornerRadius = 2
        grip.alpha = 0
        grip.isUserInteractionEnabled = false
        clip.addSubview(grip)

        style(close, "xmark", 13, companionText("companion.float.close")) { [weak self] in self?.end() }
        style(expand, "arrow.up.left.and.arrow.down.right", 13, companionText("companion.float.hint")) { [weak self] in self?.restore() }
        style(talk, "mic.fill", 18, companionText("companion.startTalking")) { [weak self] in
            self?.screen.talk()
            self?.reveal()
        }
        close.accessibilityIdentifier = "companion.float.close"
        expand.accessibilityIdentifier = "companion.float.expand"
        talk.accessibilityIdentifier = "companion.float.talk"
        for key in keys { key.alpha = 0; key.isHidden = true; card.addSubview(key) }
        screen.voiceChanged = { [weak self] in self?.showVoice() }

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let drag = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        let pull = UIPanGestureRecognizer(target: self, action: #selector(pulled(_:)))
        let twice = UITapGestureRecognizer(target: self, action: #selector(enlarged))
        twice.numberOfTapsRequired = 2
        tap.require(toFail: twice)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        for (gesture, name) in [(tap, "tap"), (twice, "twice"), (pinch, "pinch"), (drag, "drag"), (pull, "pull")] as [(UIGestureRecognizer, String)] {
            gesture.name = name
            gesture.delegate = self
            card.addGestureRecognizer(gesture)
        }
        pull.maximumNumberOfTouches = 1
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoved(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        screen.rail = DuoActionRail.media(in: view, host: below?.rootViewController).map { CompanionRail(centerX: $0.centerX, top: $0.top) }
        guard morph == nil, !pulling, !ending else { return }
        place()
    }

    // MARK: Controls

    private func style(_ key: UIButton, _ symbol: String, _ size: CGFloat, _ name: String, _ act: @escaping () -> Void) {
        var look = UIButton.Configuration.glass().typed
        look.image = UIImage(icon: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold))
        look.baseForegroundColor = .white
        look.cornerStyle = .capsule
        look.contentInsets = .zero
        key.configuration = look
        key.accessibilityLabel = name
        key.addAction(UIAction { _ in act() }, for: .touchUpInside)
    }

    /// The controls stay away from her until the window is touched.
    private func reveal(_ on: Bool = true) {
        hiding?.cancel()
        let on = on && floating && !tucked
        if on != showing {
            showing = on
            if on { keys.forEach { $0.isHidden = false } }
            UIView.animate(withDuration: reduced ? 0.12 : on ? 0.2 : 0.26, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.keys.forEach { $0.alpha = on ? 1 : 0 }
                self.shade.alpha = on ? 1 : 0
                self.word.alpha = on || self.word.text?.isEmpty != false ? 0 : 1
            } completion: { [weak self] _ in
                guard let self, !showing else { return }
                keys.forEach { $0.isHidden = true }
            }
        }
        guard on, !UIAccessibility.isSwitchControlRunning else { return }
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.reveal(false)
        }
    }

    private func showVoice() {
        let live = screen.voice != .quiet
        let symbol: String, name: String
        switch screen.voice {
        case .quiet: (symbol, name) = ("mic.fill", "companion.startTalking")
        case .listening: (symbol, name) = ("mic.slash.fill", "companion.mute")
        case .thinking, .speaking: (symbol, name) = ("stop.fill", "companion.stop")
        }
        talk.configuration?.image = UIImage(icon: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold))
        talk.accessibilityLabel = companionText(name)
        switch screen.voice {
        case .quiet: word.text = nil
        case .listening: word.text = companionText("companion.listening")
        case .thinking: word.text = companionText("companion.thinking")
        case .speaking: word.text = companionText("companion.speaking")
        }
        clip.accessibilityValue = word.text
        UIView.animate(withDuration: 0.2) { self.word.alpha = live && self.floating && !self.showing && !self.tucked ? 1 : 0 }
        let warm = screen.voice == .listening
        rim.strokeColor = (warm ? TideTheme.speaking.1.color : UIColor.white).resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark)).cgColor
        clock?.invalidate()
        clock = nil
        loudness = 0
        glow()
        guard floating, warm || screen.voice == .speaking, !reduced else { return }
        let link = CADisplayLink(target: self, selector: #selector(pulse))
        link.preferredFrameRateRange = .init(minimum: 20, maximum: 60, preferred: 30)
        link.add(to: .main, forMode: .common)
        clock = link
    }

    @objc private func pulse() {
        let next = CGFloat(min(1, max(0, screen.level())))
        loudness += (next - loudness) * (next > loudness ? 0.5 : 0.18)
        glow()
    }

    private func glow() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let live = screen.voice == .listening || screen.voice == .speaking
        rim.lineWidth = live ? 3 + loudness * 7 : 1.5
        rim.opacity = !floating ? 0 : live ? Float(0.62 + loudness * 0.38) : 0.26
        CATransaction.commit()
    }

    // MARK: Layout

    var cardFrame: CGRect { card.frame }
    func contains(_ point: CGPoint) -> Bool {
        card.frame.insetBy(dx: -4, dy: -4).contains(view.convert(point, from: nil))
    }

    private var rest: CGRect {
        guard floating else { return view.bounds }
        var frame = CGRect(origin: origin(of: corner), size: floatSize)
        if tucked { frame.origin.x = onLeft ? peek - frame.width : view.bounds.width - peek }
        return frame
    }

    /// Whether her corner is on the physical left.
    private var onLeft: Bool {
        (corner == .topLeading || corner == .bottomLeading) != (view.effectiveUserInterfaceLayoutDirection == .rightToLeft)
    }

    private func origin(of corner: Corner) -> CGPoint {
        let safe = view.safeAreaInsets, size = floatSize
        let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let leading = corner == .topLeading || corner == .bottomLeading
        let left = safe.left + margin, right = view.bounds.width - safe.right - margin - size.width
        let top = safe.top + 58
        // Clear of the composer and tab bar, or of the keyboard when it is up.
        let bottom = view.bounds.height - max(safe.bottom + 124, keyboard + 74) - size.height
        return CGPoint(x: leading != rtl ? left : right, y: corner == .topLeading || corner == .topTrailing ? top : max(top, bottom))
    }

    /// Puts the card at `frame` with the full-size page scaled to cover it.
    private func place(_ frame: CGRect? = nil, radius: CGFloat? = nil) {
        let frame = frame ?? rest, full = view.bounds.size
        guard full.width > 0, frame.width > 0 else { return }
        card.bounds = CGRect(origin: .zero, size: frame.size)
        card.center = CGPoint(x: frame.midX, y: frame.midY)
        clip.frame = card.bounds
        let size = CGSize(width: full.width, height: full.height)
        if page.view.bounds.size != size { page.view.bounds = CGRect(origin: .zero, size: size) }
        let scale = max(frame.width / full.width, frame.height / full.height)
        page.view.transform = CGAffineTransform(scaleX: scale, y: scale)
        // A short card keeps her face, so the crop comes off the bottom.
        let spare = full.height * scale - frame.height
        page.view.center = CGPoint(x: frame.width / 2, y: full.height * scale / 2 - spare * 0.06)
        clip.layer.cornerRadius = radius ?? (floating ? self.radius : 0)
        card.layer.shadowOpacity = floating ? 0.42 : 0
        shade.frame = clip.bounds
        close.frame = CGRect(x: 6, y: 6, width: 44, height: 44).insetBy(dx: 3, dy: 3)
        expand.frame = CGRect(x: frame.width - 50, y: 6, width: 44, height: 44).insetBy(dx: 3, dy: 3)
        talk.frame = CGRect(x: frame.width / 2 - 26, y: frame.height - 64, width: 52, height: 52)
        word.frame = CGRect(x: 10, y: frame.height - 32, width: frame.width - 20, height: 20)
        grip.frame = CGRect(x: onLeft ? frame.width - 17 : 13, y: frame.height / 2 - 20, width: 4, height: 40)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rim.frame = clip.bounds
        rim.path = UIBezierPath(roundedRect: clip.bounds, cornerRadius: clip.layer.cornerRadius).cgPath
        CATransaction.commit()
    }

    private func settle(velocity: CGVector = .zero, bounce: CGFloat = 0.14, duration: TimeInterval = 0.5, then: (() -> Void)? = nil) {
        morph?.stopAnimation(true)
        let animator: UIViewPropertyAnimator
        if reduced { animator = UIViewPropertyAnimator(duration: 0.2, curve: .easeOut) }
        else {
            let spring = UISpringTimingParameters(mass: 1, stiffness: pow(2 * .pi / duration, 2), damping: 4 * .pi * (1 - bounce) / duration, initialVelocity: velocity)
            animator = UIViewPropertyAnimator(duration: duration, timingParameters: spring)
        }
        animator.isInterruptible = true
        animator.addAnimations { self.place() }
        animator.addCompletion { [weak self] _ in
            guard let self, morph === animator else { return }
            morph = nil
            then?()
        }
        morph = animator
        animator.startAnimation()
    }

    // MARK: States

    func arrive() {
        view.layoutIfNeeded()
        place()
        if reduced {
            card.alpha = 0
            UIView.animate(withDuration: 0.2) { self.card.alpha = 1 }
            return
        }
        card.transform = CGAffineTransform(translationX: 0, y: view.bounds.height)
        UIView.animate(springDuration: 0.48, bounce: 0) { self.card.transform = .identity }
    }

    func float(velocity: CGVector = .zero) {
        guard !floating, !ending, presentedViewController == nil, page.presentedViewController == nil else { return }
        guard screen.canFloat() else { end(); return }
        view.endEditing(true)
        floating = true
        screen.floating = true
        page.view.isUserInteractionEnabled = false
        tucked = false
        card.accessibilityLabel = companionText("companion.float.label")
        TouchFeedback.shared.play(.retract)
        settle(velocity: velocity)
        showVoice()
        // Shown once on arrival, so nobody has to guess what a tap does.
        reveal()
        setNeedsStatusBarAppearanceUpdate()
        describe()
        didFloat()
    }

    func restore() {
        guard floating, !ending else { return }
        reveal(false)
        floating = false
        tucked = false
        grip.alpha = 0
        screen.floating = false
        showVoice()
        TouchFeedback.shared.play(.expand)
        settle(bounce: 0.04, duration: 0.46) { [weak self] in self?.page.view.isUserInteractionEnabled = true }
        setNeedsStatusBarAppearanceUpdate()
        describe()
        didRestore()
    }

    /// Ends the conversation as well as the window.
    func end() {
        guard !ending else { return }
        ending = true
        hiding?.cancel()
        clock?.invalidate()
        clock = nil
        screen.finish()
        morph?.stopAnimation(true)
        morph = nil
        let finish = { [weak self] in
            guard let self else { return }
            page.willMove(toParent: nil)
            page.view.removeFromSuperview()
            page.removeFromParent()
            didEnd()
        }
        if floating {
            TouchFeedback.shared.play(.retract)
            UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseIn, animations: {
                self.card.alpha = 0
                if !self.reduced { self.card.transform = CGAffineTransform(scaleX: 0.8, y: 0.8) }
            }, completion: { _ in finish() })
        } else {
            UIView.animate(withDuration: reduced ? 0.18 : 0.34, delay: 0, options: .curveEaseInOut, animations: {
                if self.reduced { self.card.alpha = 0 }
                else { self.card.transform = CGAffineTransform(translationX: 0, y: self.view.bounds.height) }
            }, completion: { _ in finish() })
        }
    }

    private func describe() {
        page.view.accessibilityElementsHidden = floating
        clip.isAccessibilityElement = floating
        clip.accessibilityTraits = .button
        clip.accessibilityLabel = companionText("companion.float.label")
        clip.accessibilityHint = companionText("companion.float.hint")
        clip.accessibilityIdentifier = "companion.float"
        clip.accessibilityCustomActions = floating ? [
            UIAccessibilityCustomAction(name: companionText("companion.float.move")) { [weak self] _ in
                guard let self else { return false }
                let all = Corner.allCases
                corner = all[(all.firstIndex(of: corner)! + 1) % all.count]
                settle()
                return true
            },
            UIAccessibilityCustomAction(name: companionText("companion.startTalking")) { [weak self] _ in self?.screen.talk(); return true },
            UIAccessibilityCustomAction(name: companionText("companion.float.close")) { [weak self] _ in self?.end(); return true }
        ] : nil
        UIAccessibility.post(notification: .screenChanged, argument: floating ? nil : page.view)
    }

    // MARK: Gestures

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard !ending else { return false }
        guard gesture.name == "pull" else { return floating }
        guard !floating, let pan = gesture as? UIPanGestureRecognizer, presentedViewController == nil,
              page.presentedViewController == nil, screen.canFloat() else { return false }
        // The strip with the title and the buttons pulls the whole page down.
        let speed = pan.velocity(in: view), start = pan.location(in: view).y - pan.translation(in: view).y
        return start < view.safeAreaInsets.top + 64 && speed.y > 0 && speed.y > abs(speed.x) * 1.4
    }
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        keys.allSatisfy { touch.view?.isDescendant(of: $0) != true }
    }
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        gesture.name == "pull" && other is UIPanGestureRecognizer && other.view?.isDescendant(of: page.view) == true
    }

    @objc private func tapped() {
        if tucked { tuck(false) }
        else if UIAccessibility.isVoiceOverRunning { restore() }
        else { reveal(!showing) }
    }

    @objc private func enlarged() {
        if tucked { tuck(false) } else { restore() }
    }

    private func tuck(_ on: Bool, velocity: CGVector = .zero) {
        tucked = on
        reveal(!on)
        TouchFeedback.shared.play(on ? .retract : .expand)
        settle(velocity: velocity, bounce: on ? 0 : 0.18, duration: 0.42)
        UIView.animate(withDuration: 0.2) {
            self.grip.alpha = on ? 0.9 : 0
            self.word.alpha = on ? 0 : self.word.alpha
        }
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        guard !tucked else { return }
        switch pinch.state {
        case .began:
            hold()
            reveal(false)
            pinched = width
        case .changed:
            guard let start = pinched else { return }
            let low = Self.widths[0], high = Self.widths[2], raw = start * pinch.scale
            // Past either end it gives a little and pulls back.
            width = raw < low ? low - (low - raw) * 0.25 : raw > high ? high + (raw - high) * 0.25 : raw
            let middle = card.center
            place(CGRect(x: middle.x - width / 2, y: middle.y - width * 0.75, width: width, height: width * 1.5))
        case .ended, .cancelled, .failed:
            guard pinched != nil else { return }
            pinched = nil
            pulling = false
            width = Self.widths.min { abs($0 - width) < abs($1 - width) } ?? width
            UserDefaults.standard.set(Double(width), forKey: Self.widthKey)
            TouchFeedback.shared.play(.detent)
            settle(bounce: 0.18)
        default: break
        }
    }

    /// Takes the window from wherever its last movement has brought it.
    private func hold() {
        if let shown = card.layer.presentation() {
            morph?.stopAnimation(true)
            morph = nil
            let size = floatSize
            place(CGRect(origin: CGPoint(x: shown.position.x - size.width / 2, y: shown.position.y - size.height / 2), size: size))
        }
        pulling = true
    }

    @objc private func dragged(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            hold()
            reveal(false)
            if tucked { UIView.animate(withDuration: 0.16) { self.grip.alpha = 0 } }
        case .changed:
            let move = pan.translation(in: view)
            card.center = CGPoint(x: card.center.x + move.x, y: card.center.y + move.y)
            pan.setTranslation(.zero, in: view)
        case .ended, .cancelled:
            guard pinched == nil else { return }
            pulling = false
            let speed = pan.velocity(in: view)
            // Where a scroll at this speed would have come to rest.
            let reach = UIScrollView.DecelerationRate.fast.rawValue
            let glide = { (v: CGFloat) in v / 1000 * reach / (1 - reach) }
            let end = CGPoint(x: card.center.x + glide(speed.x), y: card.center.y + glide(speed.y))
            let size = floatSize, half = CGPoint(x: size.width / 2, y: size.height / 2)
            let distance = { (c: Corner) -> CGFloat in
                let o = self.origin(of: c)
                return hypot(o.x + half.x - end.x, o.y + half.y - end.y)
            }
            let next = Corner.allCases.min { distance($0) < distance($1) } ?? corner
            if next != corner { TouchFeedback.shared.play(.detent) }
            corner = next
            // Half out of sight means out of the way, not goodbye.
            let out = min(card.center.x, view.bounds.width - card.center.x)
            let leaving = out < size.width * 0.12 || (out < size.width * 0.62 && (end.x < -40 || end.x > view.bounds.width + 40))
            if pan.state == .ended, leaving { tuck(true); return }
            if tucked { tucked = false; UIView.animate(withDuration: 0.2) { self.grip.alpha = 0 } }
            showVoice()
            let goal = origin(of: corner)
            let dx = goal.x + half.x - card.center.x, dy = goal.y + half.y - card.center.y
            settle(velocity: CGVector(dx: abs(dx) > 1 ? (speed.x / dx).clamped(to: -24...24) : 0, dy: abs(dy) > 1 ? (speed.y / dy).clamped(to: -24...24) : 0), bounce: 0.2)
        default: break
        }
    }

    @objc private func pulled(_ pan: UIPanGestureRecognizer) {
        let move = pan.translation(in: view)
        let amount = max(0, move.y) / view.bounds.height
        switch pan.state {
        case .began, .changed:
            pulling = true
            let scale = 1 - min(0.46, amount * 0.72)
            let size = CGSize(width: view.bounds.width * scale, height: view.bounds.height * scale)
            let x = (view.bounds.width - size.width) / 2 + move.x * 0.7
            place(CGRect(origin: CGPoint(x: x, y: max(0, move.y) * 0.86), size: size), radius: 46 * min(1, amount * 12))
        case .ended, .cancelled:
            pulling = false
            if pan.state == .ended, amount > 0.17 || pan.velocity(in: view).y > 900 {
                corner = card.center.x < view.bounds.midX - 30 ? .bottomLeading : .bottomTrailing
                if view.effectiveUserInterfaceLayoutDirection == .rightToLeft { corner = corner == .bottomLeading ? .bottomTrailing : .bottomLeading }
                float()
            } else { settle(bounce: 0.05, duration: 0.36) }
        default: break
        }
    }

    @objc private func keyboardMoved(_ note: Notification) {
        guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        keyboard = max(0, view.bounds.height - view.convert(frame, from: nil).minY)
        if floating, !pulling, !ending { settle(bounce: 0) }
    }
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat { Swift.min(range.upperBound, Swift.max(range.lowerBound, self)) }
}
