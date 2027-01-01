import UIKit
import CoreImage
import AVFoundation

/// Camera Control has no raw swipe API. Register only a discrete control.
/// Never attach an audio/video input or change the app's audio session.
private final class EffortControlSession:NSObject,AVCaptureSessionControlsDelegate,@unchecked Sendable {
    private let queue = DispatchQueue(label:"si.veloxity.effort.controls",qos:.userInitiated)
    private let session = AVCaptureSession()
    private var picker:AVCaptureIndexPicker?
    func configure(title:String,choices:[String],index:Int,action:@escaping @MainActor @Sendable (Int)->Void) {
        queue.async { [self] in
            guard session.supportsControls,session.maxControlsCount > 0 else { return }
            let next = AVCaptureIndexPicker(title,symbolName:"waveform",localizedIndexTitles:choices)
            next.selectedIndex = index
            next.setActionQueue(queue) { [weak self,weak next] i in
                guard let next,self?.picker === next,choices.indices.contains(i) else { return }
                DispatchQueue.main.async { action(i) }
            }
            session.beginConfiguration()
            session.automaticallyConfiguresApplicationAudioSession = false
            if let picker { session.removeControl(picker); self.picker = nil }
            if session.canAddControl(next) {
                session.setControlsDelegate(self,queue:queue)
                session.addControl(next)
                picker = next
            }
            session.commitConfiguration()
            if picker != nil && !session.isRunning { session.startRunning() }
        }
    }
    func reflect(_ index:Int) {
        queue.async { [self] in
            if let picker,picker.selectedIndex != index { picker.selectedIndex = index }
        }
    }
    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
            if let picker {
                session.removeControl(picker)
                session.setControlsDelegate(nil,queue:nil)
                self.picker = nil
            }
        }
    }
    func sessionControlsDidBecomeActive(_ session:AVCaptureSession) {}
    func sessionControlsDidBecomeInactive(_ session:AVCaptureSession) {}
    func sessionControlsWillEnterFullscreenAppearance(_ session:AVCaptureSession) {}
    func sessionControlsWillExitFullscreenAppearance(_ session:AVCaptureSession) {}
}


@MainActor private func configureEffortShell(_ view:UIVisualEffectView) {
    view.backgroundColor = .clear
    if UIAccessibility.isReduceTransparencyEnabled {
        view.effect = nil
        view.backgroundColor = .systemGray5
    } else if #available(iOS 26,*) {
        let glass = UIGlassEffect(style:.regular)
        glass.tintColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(white:0.17,alpha:0.22) : UIColor(white:0.14,alpha:0.14)
        }
        view.effect = glass
    } else {
        view.effect = UIBlurEffect(style:.systemChromeMaterial)
    }
}

/// Geometry measured in the reference: 282 x 60 shell, 10 inset, 40 fill,
/// 32 thumb and 10 stop marks. One scale factor keeps the circle and the
/// rounded end of the fill concentric at every position, including RTL.
private final class EffortTrack:UIControl {
    private let lens = UIVisualEffectView()
    private let fill = UIView()
    private let thumb = UIView()
    private let stops = (0...4).map { _ in UIView() }
    private let labels = (0...4).map { _ in UILabel() }
    private var position:CGFloat = 0
    private var original:CGFloat = 0
    private var previousVelocity:CGFloat = 0
    private var lastTime:TimeInterval?
    private var edge = 0
    private var count = 3
    private static let aspect:CGFloat = 282/60
    static func height(for width:CGFloat)->CGFloat { max(0,width-16)/aspect + 30 }
    private var height:CGFloat { min(max(0,bounds.height-30),max(0,bounds.width-16)/Self.aspect) }
    private var margin:CGFloat { (bounds.width-height*Self.aspect+height)/2 }
    private var span:CGFloat { max(1,bounds.width-2*margin) }
    private var rtl:Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }
    var index:Int { Int(position.rounded()) }
    var changed:((Int)->Void)?

    override init(frame:CGRect) {
        super.init(frame:frame)
        lens.clipsToBounds = true
        lens.isUserInteractionEnabled = false
        addSubview(lens)
        fill.backgroundColor = UIColor(red:0,green:0.66,blue:0.99,alpha:1)
        thumb.backgroundColor = .white
        thumb.layer.shadowRadius = 1.5
        thumb.layer.shadowOpacity = 0.10
        thumb.layer.shadowOffset = CGSize(width:0,height:1)
        for item in [fill] + stops + [thumb] {
            item.isUserInteractionEnabled = false
            addSubview(item)
        }
        for label in labels {
            label.font = UIFontMetrics(forTextStyle:.caption1).scaledFont(for:.face(ofSize:13,weight:.medium),maximumPointSize:18)
            label.adjustsFontForContentSizeCategory = true
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.74
            label.textAlignment = .center
            addSubview(label)
        }
        isAccessibilityElement = true
        accessibilityIdentifier = "effortTrack"
        accessibilityTraits = .adjustable
        accessibilityLabel = L10n.string("accessibility.effort_panel.effort", table: .accessibility)
        NotificationCenter.default.addObserver(self,selector:#selector(material),name:UIAccessibility.reduceTransparencyStatusDidChangeNotification,object:nil)
        material()
    }
    required init?(coder:NSCoder) { fatalError() }
    @objc private func material() { configureEffortShell(lens) }
    func configure(titles:[String],index:Int) {
        count = titles.count
        position = CGFloat(index)
        for (i,label) in labels.enumerated() {
            label.isHidden = i >= count
            stops[i].isHidden = i >= count
            label.text = titles.indices.contains(i) ? titles[i] : nil
        }
        setNeedsLayout()
        changed?(index)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let h = height, scale = h/60
        let d = scale*32, band = scale*40
        let shellWidth = h*Self.aspect
        lens.frame = CGRect(x:bounds.midX-shellWidth/2,y:0,width:shellWidth,height:h)
        lens.layer.cornerRadius = h/2
        func x(_ value:CGFloat)->CGFloat {
            let progress = value/CGFloat(count-1)
            return margin+(rtl ? 1-progress : progress)*span
        }
        let center = x(position)
        let origin = x(0)
        fill.frame = CGRect(x:min(center,origin)-band/2,y:(h-band)/2,width:abs(center-origin)+band,height:band)
        fill.layer.cornerRadius = band/2
        thumb.bounds.size = CGSize(width:d,height:d)
        thumb.center = CGPoint(x:center,y:h/2)
        thumb.layer.cornerRadius = d/2
        let width = min(2*margin,span/CGFloat(count-1)-2)
        let light = UIColor { $0.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.30) : UIColor.black.withAlphaComponent(0.18) }
        for i in 0..<count {
            let mark = stops[i]
            mark.bounds.size = CGSize(width:10*scale,height:10*scale)
            mark.center = CGPoint(x:x(CGFloat(i)),y:h/2)
            mark.layer.cornerRadius = 5*scale
            mark.backgroundColor = CGFloat(i) <= position ? UIColor(red:0.08,green:0.8,blue:1,alpha:0.64) : light
            let label = labels[i]
            label.bounds.size = CGSize(width:max(1,width),height:28)
            label.center = CGPoint(x:mark.center.x,y:h+18)
            label.textColor = index == i ? TideTheme.ink.color : .label.withAlphaComponent(0.74)
        }
    }
    private func set(_ raw:CGFloat,velocity:CGFloat,at time:TimeInterval) {
        let old = index
        let last = CGFloat(count-1)
        position = min(last,max(0,raw))
        let dt = CGFloat(max(1.0/240,time-(lastTime ?? time)))
        let nextEdge = raw < -0.20 ? -1 : raw > last+0.20 ? 1 : 0
        if old != index {
            TouchFeedback.shared.play(index > old ? .effortUp : .effortDown,velocity:velocity,
                                      distance:abs(position-original)*span/last,acceleration:(velocity-previousVelocity)/dt)
            changed?(index)
        } else if edge == 0 && nextEdge != 0 && lastTime != nil {
            TouchFeedback.shared.play(.effortLimit,velocity:velocity,distance:abs(raw-position)*span/last)
        }
        edge = nextEdge
        previousVelocity = velocity
        lastTime = time
        setNeedsLayout()
    }
    private func begin() {
        original = position
        lastTime = nil
        previousVelocity = 0
        edge = 0
        TouchFeedback.shared.prepare()
    }
    private func move(_ touch:UITouch) {
        let p = (touch.location(in:self).x-margin)/span
        let delta = touch.location(in:self).x-touch.previousLocation(in:self).x
        let velocity = lastTime.map { delta/CGFloat(max(1.0/240,touch.timestamp-$0)) } ?? 0
        set((rtl ? 1-p : p)*CGFloat(count-1),velocity:velocity,at:touch.timestamp)
    }
    override func beginTracking(_ touch:UITouch,with event:UIEvent?)->Bool { begin(); move(touch); return true }
    override func continueTracking(_ touch:UITouch,with event:UIEvent?)->Bool { move(touch); return true }
    override func endTracking(_ touch:UITouch?,with event:UIEvent?) {
        if let touch { move(touch) }
        snap(index)
    }
    override func cancelTracking(with event:UIEvent?) { snap(Int(original.rounded())) }
    func scrub(_ gesture:UIPanGestureRecognizer) {
        if gesture.state == .began { begin() }
        let delta = gesture.translation(in:window).x
        let unit = max(48,min(74,span/CGFloat(count-1)))
        set(original+(rtl ? -delta : delta)/unit,velocity:gesture.velocity(in:window).x,at:CACurrentMediaTime())
        if gesture.state == .ended { snap(index) }
        if gesture.state == .cancelled { snap(Int(original.rounded())) }
    }
    func snap(_ value:Int) {
        position = CGFloat(max(0,min(count-1,value)))
        changed?(index)
        setNeedsLayout()
        UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0 : 0.3,delay:0,
                       usingSpringWithDamping:0.80,initialSpringVelocity:0,options:[.beginFromCurrentState,.allowUserInteraction]) {
            self.layoutIfNeeded()
        }
    }
    override func accessibilityIncrement() { snap(index+1) }
    override func accessibilityDecrement() { snap(index-1) }
}

/// The label stays fixed. Two copies of a single color ramp move behind its
/// letterforms, so one period ends on exactly the same pixels it starts with.
private final class EffortTitle: UIView {
    enum Tone { case standard, pro, ultra }
    private let letters = UILabel()
    private let light = CAGradientLayer()
    private var tone: Tone = .standard
    private var period: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        letters.textAlignment = .center
        letters.adjustsFontSizeToFitWidth = true
        letters.minimumScaleFactor = 0.74
        letters.textColor = .white
        mask = letters
        light.startPoint = CGPoint(x: 0, y: 0.5)
        light.endPoint = CGPoint(x: 1, y: 0.5)
        layer.addSublayer(light)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) {
            (title: EffortTitle, _: UITraitCollection) in title.setNeedsLayout()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(updateMotion),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, tone: Tone) {
        guard letters.text != text || self.tone != tone else { return }
        if window != nil && !UIAccessibility.isReduceMotionEnabled {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.14
            layer.add(transition, forKey: "effort.title")
        }
        letters.text = text
        self.tone = tone
        setNeedsLayout()
    }

    private var colors: [CGColor] {
        let dark = traitCollection.userInterfaceStyle == .dark
        let ramp: [Int]
        switch tone {
        case .standard:
            ramp = dark ? [0x8AD4FF] : [0x005CA6]
        case .pro:
            ramp = dark ? [0x88B7FF, 0x5CDBFF, 0xB1FFF3, 0xF0FFFF, 0x7FE6FB, 0x7BC4FF]
                        : [0x2143AD, 0x0064AC, 0x00777C, 0x00888C, 0x006C9E, 0x174CC0]
        case .ultra:
            ramp = dark ? [0xC49AFF, 0xFF9DDD, 0xFFCFAC, 0xFFF5E5, 0xFFB3E4, 0xDC93FE]
                        : [0x6128B8, 0x9E2597, 0xBE316C, 0xC04B25, 0xAD297F, 0x8028C1]
        }
        return (ramp + ramp + [ramp[0]]).map { rgb in
            UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1).cgColor
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        letters.font = UIFontMetrics(forTextStyle: .title2).scaledFont(
            for: .face(ofSize: 23, weight: .semibold), maximumPointSize: 32, compatibleWith: traitCollection)
        let width = min(bounds.width, ceil(letters.intrinsicContentSize.width) + 4)
        let nextPeriod = width * 1.28
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        letters.frame = CGRect(x: bounds.midX - width / 2, y: 0, width: width, height: bounds.height)
        light.frame = CGRect(x: bounds.midX - nextPeriod * 1.5, y: 0, width: nextPeriod * 2, height: bounds.height)
        light.colors = colors
        CATransaction.commit()
        if period != nextPeriod {
            period = nextPeriod
            light.removeAnimation(forKey: "flow")
        }
        updateMotion()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateMotion()
    }

    @objc private func updateMotion() {
        guard window != nil, period > 0, tone != .standard, !UIAccessibility.isReduceMotionEnabled else {
            light.removeAnimation(forKey: "flow")
            return
        }
        guard light.animation(forKey: "flow") == nil else { return }
        let flow = CABasicAnimation(keyPath: "transform.translation.x")
        flow.fromValue = 0
        flow.toValue = period
        flow.duration = 2.4
        flow.timingFunction = CAMediaTimingFunction(name: .linear)
        flow.repeatCount = .infinity
        light.add(flow, forKey: "flow")
    }
}

final class EffortPanel:UIViewController {
    private let rail = EffortTrack()
    private var hardware:EffortControlSession?
    @objc private func stopHardware() { hardware?.stop(); hardware = nil }
    @objc private func startHardware() {
        guard parent != nil,view.window != nil,view.isUserInteractionEnabled,traitCollection.userInterfaceIdiom == .phone,
              view.window?.windowScene?.activationState == .foregroundActive else { return }
        let session = hardware ?? EffortControlSession()
        hardware = session
        let mode = work
        session.configure(title:L10n.string("chat.effort_panel.effort", table: .chat),choices:ids.map { Self.name($0,work:mode) },index:rail.index) { [weak self,weak session] i in
            guard let self,let session,hardware === session,work == mode,ids.indices.contains(i),
                  !rail.isTracking,i != rail.index else { return }
            rail.snap(i)
        }
    }
    private let hint = UILabel()
    private let buttons = GlassModeControl(identifierPrefix:"effort.mode")
    private let titleGroup = EffortTitle()
    private let done = PressFeedbackButton(type:.custom)
    private let outside = UIButton(type:.custom)
    /// Which model answers, when the person brought their own.
    private let brain = PressFeedbackButton(type:.custom)
    /// A view, not a layout guide: only a view that changes size makes the panel lay out again.
    private let availableSpace = UIView()
    private let backdrop = UIImageView()
    private let backdropFade = CAGradientLayer()
    private var backdropTask:Task<Void,Never>?
    private var opening = true
    private var needsBackdrop = false
    private let sheet = UIVisualEffectView(effect:glassMaterial())
    private weak var restoreFocus:UIView?
    private var covered:[UIView] = []
    private var work:Bool
    private var selected:String
    private var lastWorkChoice:String?
    private var access:Task<Void,Never>?
    private var paid = false
    private let onSelect:(String,Bool)->Void

    static func options(work:Bool) -> [String] {
        work ? ["auto","fast","medium","high","ultra"] : ["auto","medium","high"]
    }
    static func name(_ key:String,work:Bool = false) -> String {
        if work && key == "high" { return L10n.string("chat.effort_panel.pro", table: .chat) }
        return L10n.string(["auto":"Auto","fast":"Fast","medium":"Medium","high":"Max","ultra":"Ultra"][key] ?? "Auto", table: .common)
    }
    static func isPaid(_ id:String)->Bool { id == "high" || id == "ultra" }
    private var ids:[String] { Self.options(work:work) }
    private var restricted:Bool { !paid && Self.isPaid(selected) }
    init(selected:String,workMode:Bool,onSelect:@escaping(String,Bool)->Void) {
        self.selected = selected
        self.onSelect = onSelect
        work = workMode || ["fast","ultra"].contains(selected)
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityViewIsModal = true
        // A newly mounted child can receive its first keyboard frame after
        // presentation. Participate in layout for every interactive change.
        availableSpace.isUserInteractionEnabled = false
        availableSpace.isAccessibilityElement = false
        availableSpace.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(availableSpace)
        NSLayoutConstraint.activate([
            availableSpace.topAnchor.constraint(equalTo:view.topAnchor),
            availableSpace.leadingAnchor.constraint(equalTo:view.leadingAnchor),
            availableSpace.trailingAnchor.constraint(equalTo:view.trailingAnchor)
        ])
        // Let the live, full-resolution scene show through the shallow end of the blur.
        backdropFade.colors = [UIColor.clear.cgColor, UIColor.black.cgColor]
        backdropFade.locations = [0.28, 0.55]
        backdrop.layer.mask = backdropFade
        backdrop.isUserInteractionEnabled = false
        view.addSubview(backdrop)
        outside.accessibilityLabel = L10n.string("accessibility.effort_panel.done", table: .accessibility)
        outside.addAction(UIAction { [weak self] _ in self?.close() },for:.touchUpInside)
        view.addSubview(outside)
        view.addSubview(sheet)
        sheet.layer.cornerRadius = 34
        sheet.layer.cornerCurve = .continuous
        sheet.clipsToBounds = true
        NotificationCenter.default.addObserver(self,selector:#selector(transparencyChanged),
            name:UIAccessibility.reduceTransparencyStatusDidChangeNotification,object:nil)
        sheet.backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? TideTheme.paper.color : .clear
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (panel:EffortPanel, _:UITraitCollection) in
            panel.refreshBackdrop()
        }
        let content = sheet.contentView
        content.addSubview(buttons)
        buttons.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            setMode(buttons.selectedSegmentIndex == 1,animated:true)
        },for:.valueChanged)
        var config = UIButton.Configuration.tideGlass(primary:true)
        config.image = UIImage(icon:"checkmark",withConfiguration:UIImage.SymbolConfiguration(pointSize:17,weight:.semibold))
        config.baseBackgroundColor = TideTheme.controlAccent.color
        config.baseForegroundColor = TideTheme.onAccent
        config.cornerStyle = .capsule
        config.contentInsets = .zero
        done.configuration = config
        done.accessibilityLabel = L10n.string("accessibility.effort_panel.done", table: .accessibility)
        done.accessibilityIdentifier = "effort.confirm"
        done.addAction(UIAction { [weak self] _ in self?.close() },for:.touchUpInside)
        content.addSubview(done)
        brain.isHidden = !AIHub.shared.state.providers.contains(where:\.isOn)
        let place = CustomProvider.active ? AIHub.shared.state.routing.choices[.chat]?.first : nil
        var plain = UIButton.Configuration.plain()
        plain.attributedTitle = AttributedString(place.map { AIHub.shared.title($0) } ?? aiText("Choose a model"),attributes:.init([.font:UIFontMetrics(forTextStyle:.callout).scaledFont(for:.face(ofSize:15,weight:.medium),maximumPointSize:22)]))
        plain.titleLineBreakMode = .byTruncatingMiddle
        plain.image = UIImage(icon:"chevron.up.chevron.down",withConfiguration:UIImage.SymbolConfiguration(pointSize:11,weight:.semibold)); plain.imagePlacement = .trailing; plain.imagePadding = 7
        plain.baseForegroundColor = .label; plain.background.backgroundColor = .label.withAlphaComponent(0.06); plain.cornerStyle = .capsule
        brain.configuration = plain
        brain.accessibilityHint = aiText("Who answers"); brain.accessibilityIdentifier = "effort.model"
        brain.addAction(UIAction { [weak self] _ in
            guard let self, let room = parent else { return }
            close(); ProvidersRoom.pick(room)
        },for:.touchUpInside)
        content.addSubview(brain)
        hint.text = L10n.string("chat.effort_panel.this_effort_level_requires_a", table: .chat)
        hint.textAlignment = .center
        hint.textColor = .label.withAlphaComponent(0.74)
        hint.numberOfLines = 0
        hint.font = UIFontMetrics(forTextStyle:.footnote).scaledFont(for:.face(ofSize:14),maximumPointSize:20)
        hint.adjustsFontForContentSizeCategory = true
        for item in [titleGroup,hint,rail] { content.addSubview(item) }
        rail.changed = { [weak self] index in self?.updateChoice(index) }
        setMode(work,animated:false)
        NotificationCenter.default.addObserver(self,selector:#selector(stopHardware),name:UIApplication.willResignActiveNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(startHardware),name:UIApplication.didBecomeActiveNotification,object:nil)
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let spacing = workspaceSpacing
        let bottom = min(safe.maxY,availableSpace.frame.maxY) - max(10,spacing.bottom)
        let width = min(462,max(0,safe.width - 2*spacing.composer))
        let hintWidth = max(1,width-32)
        let hintHeight = restricted ? ceil(hint.sizeThatFits(CGSize(width:hintWidth,height:.greatestFiniteMagnitude)).height)+7 : 0
        let available = max(0,bottom-safe.minY-6)
        let railWidth = max(0,width-20)
        let requestedRail = EffortTrack.height(for:railWidth)
        let below:CGFloat = brain.isHidden ? 0 : 50
        let height = min(142+requestedRail+hintHeight+below,available)
        let compact = height < 132+requestedRail+hintHeight+below
        let railHeight = min(requestedRail,max(74,height-hintHeight-below-(compact ? 110:142)))
        let visible = viewport(in:view,keyboard:availableSpace.frame.maxY)
        if visible != backdrop.frame {
            sizeBackdrop(visible)
            refreshBackdrop()
        }
        outside.frame = view.bounds
        sheet.bounds.size = CGSize(width:width,height:height)
        sheet.center = CGPoint(x:safe.midX,y:bottom-height/2)
        let pad = compact ? 12.0 : 18.0
        buttons.frame = CGRect(x:pad,y:pad,width:min(198,max(0,width-2*pad-56)),height:44)
        done.frame = CGRect(x:width-pad-44,y:pad,width:44,height:44)
        rail.frame = CGRect(x:10,y:height-hintHeight-railHeight-pad-below,width:railWidth,height:railHeight)
        hint.frame = CGRect(x:16,y:rail.frame.maxY+7,width:hintWidth,height:max(0,hintHeight-7))
        brain.frame = CGRect(x:16,y:height-pad-40,width:hintWidth,height:44)
        let mid = (buttons.frame.maxY + rail.frame.minY)/2
        titleGroup.frame = CGRect(x: 16, y: mid - 21, width: max(0, width - 32), height: 42)
    }
    private func setMode(_ value:Bool,animated:Bool) {
        if animated && work == value { return }
        buttons.selectedSegmentIndex = value ? 1 : 0
        if work && !value { lastWorkChoice = selected }
        if !work && value,let lastWorkChoice { selected = lastWorkChoice }
        stopHardware()
        work = value
        rail.configure(titles:ids.map { Self.name($0,work:work) },index:ids.firstIndex(of:selected) ?? 0)
        startHardware()
    }
    private func updateChoice(_ index:Int) {
        hardware?.reflect(index)
        selected = ids[index]
        let next = Self.name(selected,work:work)
        let tone: EffortTitle.Tone = !work ? .standard : selected == "high" ? .pro : selected == "ultra" ? .ultra : .standard
        titleGroup.show(next, tone: tone)
        let changesHeight = hint.isHidden == restricted
        hint.isHidden = !restricted
        view.accessibilityElements = restricted ? [buttons,rail,hint,brain,done,outside] : [buttons,rail,brain,done,outside]
        done.isEnabled = !restricted
        rail.accessibilityValue = next
        rail.accessibilityHint = restricted ? hint.text : nil
        if changesHeight {
            view.setNeedsLayout()
            if !opening && view.window != nil { settle() }
        }
    }
    private func settle() {
        UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0 : 0.28,delay:0,
                       usingSpringWithDamping:0.86,initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState]) {
            self.view.layoutIfNeeded()
        }
    }

    private weak var room:NativeWorkspace?
    func show(over parent:UIViewController) {
        let stage = parent.outermost
        guard !stage.children.contains(where:{ $0 is EffortPanel }) else { return }
        room = parent as? NativeWorkspace
        if parent.traitCollection.verticalSizeClass == .compact {
            restoreFocus = parent.view.activeEditor
            restoreFocus?.resignFirstResponder()
        }
        if CustomProvider.active || (LocalModel.enabled && LocalModel.selected != nil) { paid = true }
        else if let workspace = parent as? NativeWorkspace { paid = workspace.canUsePaidEffort }
        else if !HybridRuntime.requiresDevice {
            access = Task { [weak self] in
                guard let user = try? await ChatAPI().json("auth/me"), !Task.isCancelled,let self else { return }
                let allowed = NativeWorkspace.hasPaidEffort(user)
                guard paid != allowed else { return }
                paid = allowed
                if !opening && Self.isPaid(selected) { updateChoice(rail.index) }
            }
        }
        // Read the last committed frame before mounting the glass. A screen-update
        // fence here would flush the spring and briefly hide the live sheet.
        let visible = viewport(in:stage.view,keyboard:stage.view.keyboardLayoutGuide.layoutFrame.minY)
        sizeBackdrop(visible)
        if restoreFocus == nil, !UIAccessibility.isReduceTransparencyEnabled,
           let input = capture(stage.view, rect:visible, afterUpdates:false) {
            blur(input)
        } else { needsBackdrop = true }
        covered = stage.view.subviews.filter { !$0.accessibilityElementsHidden }
        covered.forEach { $0.accessibilityElementsHidden = true }
        stage.addChild(self)
        stage.view.install(view)
        view.pinEdges(to:stage.view)
        // A view mounted while the keyboard rises is not told how high it is. The page below was there before.
        availableSpace.bottomAnchor.constraint(equalTo:parent.view.keyboardLayoutGuide.topAnchor).isActive = true
        didMove(toParent:stage)
        startHardware()
        room?.menuVisibility(self,visible:true)
        stage.view.layoutIfNeeded()
        TouchFeedback.shared.play(.expand)
        let reduced = UIAccessibility.isReduceMotionEnabled
        sheet.alpha = 0
        if !reduced { sheet.transform = CGAffineTransform(translationX:0,y:32).scaledBy(x:0.97,y:0.97) }
        UIView.animate(withDuration:reduced ? 0.14 : 0.36,delay:0,usingSpringWithDamping:0.86,initialSpringVelocity:0,
                       options:[.allowUserInteraction,.beginFromCurrentState]) {
            self.sheet.alpha = 1
            self.sheet.transform = .identity
        } completion: { _ in
            self.opening = false
            guard self.parent != nil, self.view.isUserInteractionEnabled else { return }
            if self.needsBackdrop { self.refreshBackdrop() }
            if self.hint.isHidden == self.restricted { self.updateChoice(self.rail.index) }
        }
        UIAccessibility.post(notification:.screenChanged,argument:rail)
    }
    func scrub(_ gesture:UIPanGestureRecognizer) {
        rail.scrub(gesture)
        if gesture.state == .ended && !restricted { close() }
        if gesture.state == .cancelled { close(commit:false) }
    }
    override func willMove(toParent parent:UIViewController?) {
        if parent == nil {
            stopHardware()
            covered.forEach { $0.accessibilityElementsHidden = false }
            covered.removeAll()
            backdropTask?.cancel()
            access?.cancel()
        }
        super.willMove(toParent:parent)
    }
    override func accessibilityPerformEscape()->Bool { close(commit:false); return true }
    private func close(commit:Bool = true) {
        guard view.isUserInteractionEnabled else { return }
        view.isUserInteractionEnabled = false
        stopHardware()
        backdropTask?.cancel()
        access?.cancel()
        if commit && !restricted {
            TouchFeedback.shared.play(work && selected == "high" ? .pro : .confirm)
            onSelect(selected,work)
        } else { TouchFeedback.shared.play(.retract) }
        UIView.animate(withDuration:TideTheme.reducedTransition,delay:0,options:[.beginFromCurrentState,.curveEaseOut],animations:{
            self.backdrop.alpha = 0
            self.sheet.alpha = 0
            if !UIAccessibility.isReduceMotionEnabled { self.sheet.transform = CGAffineTransform(translationX:0,y:18) }
        }) { _ in
            self.room?.menuVisibility(self,visible:false)
            self.willMove(toParent:nil)
            self.view.removeFromSuperview()
            self.removeFromParent()
            self.restoreFocus?.becomeFirstResponder()
        }
    }

    @objc private func transparencyChanged() {
        sheet.effect = glassMaterial()
        sheet.backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? TideTheme.paper.color : .clear
        refreshBackdrop()
    }

    private func viewport(in surface:UIView,keyboard:CGFloat) -> CGRect {
        // A hidden keyboard's guide may end at the safe edge. Include the home indicator.
        let bottom = keyboard < surface.safeAreaLayoutGuide.layoutFrame.maxY ? keyboard : surface.bounds.maxY
        return CGRect(x:0,y:0,width:surface.bounds.width,height:max(0,bottom-surface.bounds.minY)).integral
    }

    private func sizeBackdrop(_ frame:CGRect) {
        backdrop.frame = frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdropFade.frame = backdrop.bounds
        CATransaction.commit()
    }

    private func capture(_ surface:UIView, rect:CGRect, afterUpdates:Bool) -> CGImage? {
        guard surface.window != nil, !rect.isEmpty else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        var captured = false
        let snapshot = UIGraphicsImageRenderer(bounds:rect,format:format).image { _ in
            captured = surface.drawHierarchy(in:surface.bounds,afterScreenUpdates:afterUpdates)
        }
        return captured ? snapshot.cgImage : nil
    }

    // Resizing, keyboard and appearance changes can arrive during presentation.
    // Coalesce them until both the spring and viewport have settled.
    private func refreshBackdrop() {
        backdropTask?.cancel()
        backdrop.image = nil
        guard !UIAccessibility.isReduceTransparencyEnabled, !backdrop.bounds.isEmpty,
              view.isUserInteractionEnabled else { return }
        needsBackdrop = opening
        guard !opening else { return }
        backdropTask = Task { [weak self] in
            try? await Task.sleep(for:.milliseconds(90))
            guard !Task.isCancelled, let self, let surface = parent?.view else { return }
            let viewport = backdrop.convert(backdrop.bounds,to:surface)
            sheet.isHidden = true
            defer { sheet.isHidden = false }
            guard let input = capture(surface,rect:viewport,afterUpdates:true), !Task.isCancelled else { return }
            blur(input)
        }
    }

    private func blur(_ input:CGImage) {
        backdropTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority:.userInitiated) { Self.blurredPixels(input) }.value
            guard let result, !Task.isCancelled, let self else { return }
            backdrop.alpha = 0
            backdrop.image = UIImage(cgImage:result)
            UIView.animate(withDuration:TideTheme.reducedTransition,delay:0,
                           options:[.allowUserInteraction,.beginFromCurrentState,.curveEaseOut]) {
                self.backdrop.alpha = 1
            }
        }
    }

    nonisolated private static let context = CIContext(options:[.cacheIntermediates:false])
    nonisolated static func blurredPixels(_ input:CGImage) -> CGImage? {
        let source = CIImage(cgImage:input), area = source.extent
        // Core Image starts at the lower left. White applies the full six-point radius.
        guard let gradient = CIFilter(name:"CISmoothLinearGradient",parameters:[
            "inputPoint0":CIVector(x:0,y:0), "inputColor0":CIColor.white,
            "inputPoint1":CIVector(x:0,y:area.height*0.72), "inputColor1":CIColor.black
        ])?.outputImage else { return nil }
        let output = source.clampedToExtent().applyingFilter("CIMaskedVariableBlur",parameters:[
            "inputMask":gradient.cropped(to:area), "inputRadius":6.0])
        return context.createCGImage(output.cropped(to:area),from:area)
    }
}
@MainActor protocol EffortCameraHost: AnyObject {
    var cameraEffort:(String,Bool) { get }
    func setCameraEffort(_ value:String,work:Bool)
}

/// Shared Chat / Work selector. UIKit renders the traveling lens, including
/// the live backdrop, highlight and reduced-transparency fallback.
final class GlassModeControl:UIControl {
    private let shell = UIVisualEffectView()
    private let modes = UIStackView()
    private let lens = UIVisualEffectView()
    private var current = 0
    var selectedSegmentIndex:Int {
        get { current }
        set { select(newValue,notify:false) }
    }
    init(identifierPrefix:String) {
        super.init(frame:.zero)
        isAccessibilityElement = false
        shell.isUserInteractionEnabled = false
        shell.clipsToBounds = true
        addSubview(shell)
        lens.isUserInteractionEnabled = false
        lens.clipsToBounds = true
        addSubview(lens)
        modes.distribution = .fillEqually
        addSubview(modes)
        for (i,title) in ["Chat","Work"].enumerated() {
            let item = PressFeedbackButton(type:.custom)
            item.setTitle(L10n.string(title, table: .common),for:.normal)
            item.accessibilityIdentifier = identifierPrefix + (i == 0 ? ".chat" : ".work")
            item.titleLabel?.font = UIFontMetrics(forTextStyle:.callout).scaledFont(for:.face(ofSize:15,weight:.semibold),maximumPointSize:22)
            item.titleLabel?.adjustsFontForContentSizeCategory = true
            item.titleLabel?.adjustsFontSizeToFitWidth = true
            item.titleLabel?.minimumScaleFactor = 0.75
            item.addAction(UIAction { [weak self] _ in self?.select(i,notify:true) },for:.touchUpInside)
            modes.addArrangedSubview(item)
        }
        addGestureRecognizer(UIPanGestureRecognizer(target:self,action:#selector(drag(_:))))
        NotificationCenter.default.addObserver(self,selector:#selector(material),name:UIAccessibility.reduceTransparencyStatusDidChangeNotification,object:nil)
        material()
        paint()
    }
    required init?(coder:NSCoder) { fatalError() }
    @objc private func material() {
        configureEffortShell(shell)
        lens.backgroundColor = .clear
        if UIAccessibility.isReduceTransparencyEnabled {
            lens.effect = nil
            lens.backgroundColor = .secondarySystemGroupedBackground
        } else if #available(iOS 26,*) {
            let glass = UIGlassEffect(style:.regular)
            glass.isInteractive = true
            glass.tintColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white:1,alpha:0.22) : UIColor(white:1,alpha:0.56) }
            lens.effect = glass
        } else { lens.effect = UIBlurEffect(style:.systemMaterial) }
    }
    private var rtl:Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }
    private func paint() {
        for (i,item) in modes.arrangedSubviews.enumerated() {
            let active = i == current
            item.accessibilityTraits = active ? [.button,.selected] : .button
            (item as? UIButton)?.setTitleColor(active ? .label : .label.withAlphaComponent(0.74),for:.normal)
        }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        shell.frame = bounds
        shell.layer.cornerRadius = bounds.midY
        modes.frame = bounds
        lens.bounds.size = CGSize(width:max(0,bounds.midX-6),height:max(0,bounds.height-6))
        lens.layer.cornerRadius = lens.bounds.midY
        lens.center = CGPoint(x:bounds.width*(rtl != (current == 1) ? 0.75 : 0.25),y:bounds.midY)
    }
    private func select(_ value:Int,notify:Bool) {
        let previous = current
        current = value == 1 ? 1 : 0
        guard current != previous || !lens.transform.isIdentity else { return }
        paint()
        setNeedsLayout()
        UIView.animate(withDuration:window == nil || UIAccessibility.isReduceMotionEnabled ? 0 : 0.30,
                       delay:0,usingSpringWithDamping:0.86,initialSpringVelocity:0,
                       options:[.beginFromCurrentState,.allowUserInteraction]) {
            self.lens.transform = .identity
            self.layoutIfNeeded()
        }
        if notify && current != previous {
            TouchFeedback.shared.play(.tab)
            sendActions(for:.valueChanged)
        }
    }
    @objc private func drag(_ gesture:UIPanGestureRecognizer) {
        let x = gesture.location(in:self).x
        if gesture.state == .ended { select((x > bounds.midX) != rtl ? 1 : 0,notify:true) }
        else if gesture.state == .cancelled || gesture.state == .failed { select(current,notify:false) }
        else if !UIAccessibility.isReduceMotionEnabled {
            let target = min(bounds.width*0.75,max(bounds.width*0.25,x))
            lens.transform = CGAffineTransform(translationX:target-lens.center.x,y:0).scaledBy(x:1.04,y:1.04)
        }
    }
}
