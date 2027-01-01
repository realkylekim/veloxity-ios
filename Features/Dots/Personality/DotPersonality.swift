import UIKit
import AVFoundation

/// Only language from this fixed vocabulary may enter the model instruction.
/// Character names, colours and other display preferences never go to the API.
struct DotPersonality:Codable, Equatable {
    enum Tone:String, Codable, CaseIterable {
        case calm, warm, playful, balanced, curious, precise, direct
        var name:String {
            switch self {
            case .calm: L10n.string("dots.dot_personality.calm", table: .dots)
            case .warm: L10n.string("dots.dot_personality.warm", table: .dots)
            case .playful: L10n.string("dots.dot_personality.playful", table: .dots)
            case .balanced: L10n.string("dots.dot_personality.balanced", table: .dots)
            case .curious: L10n.string("dots.dot_personality.curious", table: .dots)
            case .precise: L10n.string("dots.dot_personality.precise", table: .dots)
            case .direct: L10n.string("dots.dot_personality.direct", table: .dots)
            }
        }
        var color:UIColor {
            switch self {
            case .calm: TideTheme.Pigment("4DA43B","80DB56").color
            case .warm: TideTheme.Pigment("DEA32F","F3C959").color
            case .playful: TideTheme.Pigment("DE6829","F58948").color
            case .balanced: TideTheme.Pigment("D53F50","F3636A").color
            case .curious: TideTheme.Pigment("BE40BD","D360CE").color
            case .precise: TideTheme.Pigment("6854D6","8273F5").color
            case .direct: TideTheme.Pigment("3177CA","67ABE6").color
            }
        }
    }

    var tone:Tone = .balanced
    var detail = 2
    var expressivity = 2
    var neuralVoice:Int?
    static let levels = 0...4
    var shortLabel:String? {
        tone == .balanced ? nil : tone.rawValue
    }
}

/// A live portrait with slow liquid contours. Core Animation does the interpolation;
/// there is no per-frame timer or Swift redraw while the editor is open.
private final class PersonaAura:UIView {
    private let portrait = DotPortrait()
    private let light = CAGradientLayer()
    private let rings = (0..<4).map { _ in CAShapeLayer() }
    private let motes = CAShapeLayer()
    private var style = DotPersonality()

    init(profile:BotProfile) {
        super.init(frame:.zero)
        isUserInteractionEnabled = false
        light.type = .radial
        light.startPoint = CGPoint(x:0.5,y:0.5)
        light.endPoint = CGPoint(x:1,y:1)
        light.locations = [0,0.24,0.39,0.68,1]
        layer.addSublayer(light)
        for ring in rings {
            ring.fillColor = nil
            ring.lineWidth = 0.85
            layer.addSublayer(ring)
        }
        layer.addSublayer(motes)
        portrait.contentMode = .scaleAspectFit
        portrait.display(profile,size:172)
        addSubview(portrait)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v:PersonaAura,_) in v.setNeedsLayout() }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if window != nil {
            for event in [UIAccessibility.reduceMotionStatusDidChangeNotification,UIApplication.didBecomeActiveNotification,
                          UIApplication.didEnterBackgroundNotification,Notification.Name.NSProcessInfoPowerStateDidChange] {
                NotificationCenter.default.addObserver(self,selector:#selector(updateMotion),name:event,object:nil)
            }
        }
        updateMotion()
    }
    func apply(_ newStyle:DotPersonality) {
        style = newStyle
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(bounds.width,bounds.height)
        guard side > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let area = CGRect(x:bounds.midX-side/2,y:bounds.midY-side/2,width:side,height:side)
        let dark = traitCollection.userInterfaceStyle == .dark
        let glow = style.tone.color.resolvedColor(with:traitCollection)
        let ink = dark ? UIColor.white : glow
        light.frame = area
        light.colors = [UIColor.white.cgColor,UIColor.white.withAlphaComponent(0.9).cgColor,
                        glow.withAlphaComponent(0.46).cgColor,ink.withAlphaComponent(0.10).cgColor,glow.withAlphaComponent(0).cgColor]
        portrait.frame = area.insetBy(dx:side*0.323,dy:side*0.323)
        for (index,ring) in rings.enumerated() {
            ring.bounds = CGRect(origin:.zero,size:area.size)
            ring.position = CGPoint(x:bounds.midX,y:bounds.midY)
            ring.strokeColor = ink.withAlphaComponent(0.16 - 0.04*CGFloat(index)).cgColor
            let path = UIBezierPath()
            for step in 0..<180 {
                let phase = CGFloat(step) * .pi/90
                let wobble = 0.012 + CGFloat(style.expressivity)*0.004
                let radius = side * (0.238 + CGFloat(index)*0.066 + wobble * cos(phase*6) + 0.01*sin(phase*3))
                let point = CGPoint(x:side/2 + cos(phase)*radius,y:side/2 + sin(phase)*radius)
                if step == 0 { path.move(to:point) } else { path.addLine(to:point) }
            }
            path.close()
            ring.path = path.cgPath
        }
        motes.bounds = CGRect(origin:.zero,size:area.size)
        motes.position = CGPoint(x:bounds.midX,y:bounds.midY)
        motes.fillColor = ink.withAlphaComponent(0.64).cgColor
        let dots = CGMutablePath()
        for i in 0..<(32+style.detail*6) {
            let angle = CGFloat(i)*2.39996
            let r = side*(0.19 + 0.17*abs(cos(angle*3.7)))
            let d = 0.9 + 1.4*abs(sin(angle*1.3))
            dots.addEllipse(in:CGRect(x:side/2+r*cos(angle),y:side/2+r*sin(angle),width:d,height:d))
        }
        motes.path = dots
        updateMotion()
    }
    @objc private func updateMotion() {
        let animate = window != nil && !UIAccessibility.isReduceMotionEnabled &&
            !ProcessInfo.processInfo.isLowPowerModeEnabled && UIApplication.shared.applicationState != .background
        for (index,layer) in (rings+[motes]).enumerated() {
            guard animate else { layer.removeAllAnimations(); continue }
            if layer.animation(forKey:"flow") == nil {
                let rotation = CABasicAnimation(keyPath:"transform.rotation")
                rotation.fromValue = 0
                rotation.toValue = (index % 2 == 0 ? 2.0 : -2.0)*Double.pi
                rotation.duration = 35+Double(index)*8
                rotation.repeatCount = .infinity
                layer.add(rotation,forKey:"flow")
            }
        }
    }
}

private final class TraitSlider:UISlider {
    private let dots = (0...4).map { _ in CALayer() }
    let names:[String]
    var changed:((Int)->Void)?
    init(_ title:String, id:String, names:[String]) {
        self.names = names
        super.init(frame:.zero)
        minimumValue = 0
        maximumValue = Float(DotPersonality.levels.upperBound)
        accessibilityLabel = title
        accessibilityIdentifier = "dot."+id
        heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
        for dot in dots {
            dot.bounds = CGRect(x:0,y:0,width:3,height:3)
            dot.cornerRadius = 1.5
            layer.addSublayer(dot)
        }
        addAction(UIAction { [weak self] _ in
            guard let self else { return }
            changed?(Int(value.rounded()))
        },for:.valueChanged)
        addAction(UIAction { [weak self] _ in
            guard let self else { return }
            setValue(value.rounded(),animated:!UIAccessibility.isReduceMotionEnabled)
        },for:[.touchUpInside,.touchUpOutside,.touchCancel])
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        for (index,dot) in dots.enumerated() {
            dot.backgroundColor = UIColor.secondaryLabel.resolvedColor(with:traitCollection).cgColor
            let rect = thumbRect(forBounds:bounds,trackRect:trackRect(forBounds:bounds),value:Float(index))
            dot.position = CGPoint(x:rect.midX,y:bounds.maxY-3)
        }
    }
    func display(_ selected:Int, color:UIColor) {
        minimumTrackTintColor = color
        if !isTracking { value = Float(selected) }
        accessibilityValue = names[selected]
    }
    override func accessibilityIncrement() { step(1) }
    override func accessibilityDecrement() { step(-1) }
    private func step(_ delta:Int) {
        value = min(maximumValue,max(0,value.rounded()+Float(delta)))
        sendActions(for:.valueChanged)
    }
}

private final class ToneButton:PressFeedbackButton {
    let tone:DotPersonality.Tone
    private let disk = UILabel()
    private let rim = UIView()
    init(_ tone:DotPersonality.Tone, number:Int) {
        self.tone = tone
        super.init(frame:.zero)
        accessibilityLabel = tone.name
        accessibilityIdentifier = "dot.tone."+tone.rawValue
        disk.textAlignment = .center
        disk.text = String(number)
        disk.clipsToBounds = true
        disk.font = .face(ofSize:17,weight:.bold)
        disk.backgroundColor = tone.color
        disk.layer.cornerRadius = 15
        rim.layer.cornerRadius = 20
        rim.layer.borderWidth = 2
        for (control,size) in [(rim,40.0),(disk,30.0)] {
            control.isUserInteractionEnabled = false
            install(control)
            NSLayoutConstraint.activate([
                control.centerXAnchor.constraint(equalTo:centerXAnchor),control.centerYAnchor.constraint(equalTo:centerYAnchor),
                control.widthAnchor.constraint(equalToConstant:size),control.heightAnchor.constraint(equalToConstant:size)
            ])
        }
        widthAnchor.constraint(greaterThanOrEqualToConstant:TideTheme.hit).isActive = true
        heightAnchor.constraint(equalToConstant:TideTheme.hit).isActive = true
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        rim.layer.borderColor = tone.color.resolvedColor(with:traitCollection).cgColor
        rim.isHidden = !isSelected
        let lightInk = traitCollection.userInterfaceStyle == .light && [.precise,.direct].contains(tone)
        disk.textColor = isSelected ? (lightInk ? .white : .black) : .clear
    }
    override var isSelected:Bool {
        didSet {
            accessibilityTraits = isSelected ? [.button,.selected] : .button
            setNeedsLayout()
        }
    }
}

final class DotPersonalityController:UIViewController,UIGestureRecognizerDelegate {
    private let aura:PersonaAura
    private let controls = UIStackView()
    private let content = UIStackView()
    private let scroll = UIScrollView()
    private let chooser = PressFeedbackButton()
    private let voiceMenu = PressFeedbackButton()
    private let audition = PressFeedbackButton()
    private let preview = VoicePlayback()
    private let signature:String
    private let dna:DotGenome?
    private var previewing = false
    private var auditionTask:Task<Void,Never>?
    private var voiceChoices:[String] {
        [L10n.string("dots.dot_personality.automatic", table: .dots),"Maple","Cedar"]
    }
    private let swatches = UIStackView()
    private lazy var reset = GlyphButton("arrow.counterclockwise",L10n.string("dots.dot_personality.reset_personality", table: .dots)) { [weak self] in
        self?.change(DotPersonality())
    }
    private lazy var back = GlyphButton("chevron.backward",L10n.string("dots.dot_personality.back", table: .dots)) { [weak self] in self?.done() }
    private var prompt:DotPersonality
    private var finish:((DotPersonality?)->Void)?
    private lazy var detail = TraitSlider(L10n.string("dots.dot_personality.detail", table: .dots),id:"detail",names:[
        L10n.string("dots.dot_personality.minimal", table: .dots),L10n.string("dots.dot_personality.brief", table: .dots),L10n.string("dots.dot_personality.adaptive", table: .dots),L10n.string("dots.dot_personality.detailed", table: .dots),L10n.string("dots.dot_personality.in_depth", table: .dots)])
    private lazy var expressive = TraitSlider(L10n.string("dots.dot_personality.expressivity", table: .dots),id:"expressivity",names:[
        L10n.string("dots.dot_personality.neutral", table: .dots),L10n.string("dots.dot_personality.reserved", table: .dots),L10n.string("dots.dot_personality.natural", table: .dots),L10n.string("dots.dot_personality.vivid", table: .dots),L10n.string("dots.dot_personality.lively", table: .dots)])
    private var topClearance:NSLayoutConstraint!
    private var bottomClearance:NSLayoutConstraint!
    private var profileWidth:NSLayoutConstraint!
    private var auraWidth:NSLayoutConstraint!
    private var chrome:DuoHeader!
    private let row = UIStackView()
    private var captions:[UIStackView] = []
    private let labels = [label("",.caption,color:TideTheme.reply),label("",.caption,color:TideTheme.reply)]

    init(profile:BotProfile,finish:@escaping (DotPersonality?)->Void) {
        self.finish = finish
        signature = profile.character.rawValue
        dna = DotGenome(profile.dna)
        prompt = profile.personality ?? DotPersonality()
        aura = PersonaAura(profile:profile)
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TideTheme.paper.color
        view.clipsToBounds = true
        view.accessibilityViewIsModal = true
        view.install(scroll)
        view.install(back)
        view.install(reset)
        scroll.pinEdges(to:view)
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.tideEdges(top:[back,reset],bottom:[])

        back.accessibilityIdentifier = "dot.back"
        reset.accessibilityIdentifier = "dot.reset"
        // The editor can start at a split divider, far from the display edge.
        // Reserve horizontal movement along its own leading margin only.
        let swipe = UIPanGestureRecognizer(target:self,action:#selector(drag(_:)))
        swipe.delegate = self
        swipe.maximumNumberOfTouches = 1
        view.addGestureRecognizer(swipe)
        scroll.panGestureRecognizer.require(toFail:swipe)
        let safe = view.safeAreaLayoutGuide
        chrome = DuoHeader(in:view,lead:back,trail:reset)
        scroll.install(content)
        content.alignment = .center
        content.addArrangedSubview(aura)
        content.addArrangedSubview(controls)
        controls.axis = .vertical
        controls.spacing = 20
        let title = label(L10n.string("dots.dot_personality.personality", table: .dots),.list,color:TideTheme.reply)
        row.alignment = .center
        row.spacing = 8
        row.addArrangedSubview(title)
        title.setContentHuggingPriority(.defaultLow,for:.horizontal)
        chooser.setContentHuggingPriority(.defaultHigh,for:.horizontal)
        chooser.setContentCompressionResistancePriority(.init(999),for:.horizontal)
        row.addArrangedSubview(chooser)
        controls.addArrangedSubview(row)
        chooser.accessibilityIdentifier = "dot.style"
        let band = UIScrollView()
        band.showsHorizontalScrollIndicator = false
        band.install(swatches)
        NSLayoutConstraint.activate([
            swatches.topAnchor.constraint(equalTo:band.contentLayoutGuide.topAnchor),
            swatches.bottomAnchor.constraint(equalTo:band.contentLayoutGuide.bottomAnchor),
            swatches.leadingAnchor.constraint(equalTo:band.contentLayoutGuide.leadingAnchor),
            swatches.trailingAnchor.constraint(equalTo:band.contentLayoutGuide.trailingAnchor)
        ])
        swatches.distribution = .fillEqually
        controls.addArrangedSubview(band)
        for (index,tone) in DotPersonality.Tone.allCases.enumerated() {
            let choice = ToneButton(tone,number:index+1)
            choice.addAction(UIAction { [weak self] _ in self?.setTone(tone) }, for:.touchUpInside)
            swatches.addArrangedSubview(choice)
        }
        for (index,slider) in [detail,expressive].enumerated() {
            let name = label(slider.accessibilityLabel ?? "",.list,color:TideTheme.reply)
            let line = UIStackView(arrangedSubviews:[name,labels[index]])
            name.setContentCompressionResistancePriority(.init(999),for:.horizontal)
            name.setContentHuggingPriority(.defaultHigh,for:.horizontal)
            labels[index].textAlignment = .right
            line.alignment = .center
            line.spacing = 8
            captions.append(line)
            controls.addArrangedSubview(line)
            controls.setCustomSpacing(0,after:line)
            controls.addArrangedSubview(slider)
            slider.changed = { [weak self] value in
                guard let self else { return }
                var next = prompt
                if index == 0 { next.detail = value } else { next.expressivity = value }
                change(next)
            }
        }
        let voiceLabel = label(L10n.string("dots.dot_personality.voice", table: .dots),.list,color:TideTheme.reply)
        let voiceRow = UIStackView(arrangedSubviews:[voiceLabel,voiceMenu,audition])
        voiceRow.alignment = .center
        voiceRow.spacing = 10
        voiceLabel.setContentHuggingPriority(.defaultLow,for:.horizontal)
        voiceMenu.accessibilityIdentifier = "dot.voice"
        voiceMenu.setContentHuggingPriority(.defaultHigh,for:.horizontal)
        audition.accessibilityIdentifier = "dot.audition"
        audition.addAction(UIAction { [weak self] _ in self?.listen() },for:.touchUpInside)
        NSLayoutConstraint.activate([
            voiceMenu.heightAnchor.constraint(greaterThanOrEqualToConstant:44),
            audition.widthAnchor.constraint(equalToConstant:44),
            audition.heightAnchor.constraint(equalToConstant:44)
        ])
        controls.addArrangedSubview(voiceRow)
        profileWidth = controls.widthAnchor.constraint(equalToConstant:320)
        auraWidth = aura.widthAnchor.constraint(equalToConstant:320)
        let align = content.centerYAnchor.constraint(equalTo:scroll.contentLayoutGuide.centerYAnchor)
        align.priority = .defaultHigh
        let height = scroll.contentLayoutGuide.heightAnchor.constraint(equalTo:scroll.frameLayoutGuide.heightAnchor)
        height.priority = .defaultLow
        let bandWidth = swatches.widthAnchor.constraint(equalTo:band.frameLayoutGuide.widthAnchor)
        bandWidth.priority = .init(999)
        topClearance = content.topAnchor.constraint(greaterThanOrEqualTo:scroll.contentLayoutGuide.topAnchor)
        bottomClearance = content.bottomAnchor.constraint(lessThanOrEqualTo:scroll.contentLayoutGuide.bottomAnchor)
        NSLayoutConstraint.activate([
                        scroll.contentLayoutGuide.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor),
            content.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            topClearance,bottomClearance,
            height,align,profileWidth,auraWidth,aura.heightAnchor.constraint(equalTo:aura.widthAnchor),
            band.heightAnchor.constraint(equalToConstant:44),bandWidth,
            chooser.heightAnchor.constraint(greaterThanOrEqualToConstant:TideTheme.hit)
        ])
        render()
    }
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let space = workspaceSpacing
        topClearance.constant = view.safeAreaInsets.top + space.top + TideTheme.hit + 8
        bottomClearance.constant = -(view.safeAreaInsets.bottom + max(space.bottom,24))
        chrome.top.constant = space.top
        chrome.start.constant = space.controls
        chrome.end.constant = -space.controls
        chrome.update(in:self,actions:2)
        let usable = view.safeAreaLayoutGuide.layoutFrame
        let accessible = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let inner = max(1,usable.width - 2*space.controls)
        // Keep all seven swatches visible and reserve a separate portrait
        // column whenever the remaining viewport is too short to stack them.
        let rowMinimum = CGFloat(DotPersonality.Tone.allCases.count) * TideTheme.hit
        let wide = !accessible && inner >= rowMinimum + 168 + 24 &&
            (usable.width > usable.height || inner > 790 || usable.height < 760)
        content.axis = wide ? .horizontal : .vertical
        content.spacing = wide ? 24 : 4
        profileWidth.constant = min(wide ? max(rowMinimum,inner*0.49) : inner,416)
        for line in [row]+captions {
            let natural = line.arrangedSubviews.reduce(CGFloat(8)) { $0 + max(0,$1.intrinsicContentSize.width) }
            let stack = accessible || natural > profileWidth.constant - 4
            line.axis = stack ? .vertical : .horizontal
            line.alignment = stack ? .leading : .center
            line.spacing = stack ? 4 : 8
        }
        auraWidth.constant = wide ? min(inner-profileWidth.constant-24,470) :
            min(usable.width,420,max(166,usable.height*0.415))
    }

    private func render() {
        let color = prompt.tone.color
        reset.isEnabled = prompt != DotPersonality()
        reset.alpha = reset.isEnabled ? 1 : 0.34
        aura.apply(prompt)
        var config = UIButton.Configuration.tideGlass()
        config.title = prompt.tone.name
        config.titleLineBreakMode = .byTruncatingTail
        config.image = ChoiceMark.image(DotPersonality.Tone.allCases.count,DotPersonality.Tone.allCases.firstIndex(of:prompt.tone))
        config.imagePlacement = .trailing
        config.imagePadding = 8
        config.baseForegroundColor = TideTheme.ink.color
        config.cornerStyle = .capsule
        chooser.configuration = config
        configureToneMenu()
        let index = min(2,max(0,(prompt.neuralVoice ?? -1) + 1))
        config.title = voiceChoices[index]
        config.image = ChoiceMark.image(voiceChoices.count,index)
        voiceMenu.configuration = config
        voiceMenu.accessibilityLabel = L10n.string("accessibility.dot_personality.voice", table: .accessibility)
        voiceMenu.accessibilityValue = config.title
        let voices = UIMenu(children:voiceChoices.enumerated().map { i,title in
            UIAction(title:title,state:i == index ? .on : .off) { [weak self] _ in
                guard let self else { return }
                var next = prompt
                next.neuralVoice = i == 0 ? nil : i - 1
                change(next)
            }
        })
        voiceMenu.unfold { voices }
        renderPreview()
        chooser.accessibilityLabel = L10n.string("accessibility.dot_personality.personality", table: .accessibility)
        chooser.accessibilityValue = prompt.tone.name
        detail.display(prompt.detail,color:color)
        expressive.display(prompt.expressivity,color:color)
        labels[0].text = detail.accessibilityValue
        labels[1].text = expressive.accessibilityValue
        for case let button as ToneButton in swatches.arrangedSubviews {
            button.isSelected = button.tone == prompt.tone
            if button.isSelected, let band = swatches.superview as? UIScrollView {
                band.scrollRectToVisible(button.frame,animated:false)
            }
        }
    }
    private func renderPreview() {
        var button = UIButton.Configuration.tideGlass()
        button.cornerStyle = .capsule
        button.image = UIImage(icon:previewing ? "stop.fill" : "play.fill",
                               withConfiguration:UIImage.SymbolConfiguration(pointSize:15,weight:.medium))
        button.baseForegroundColor = TideTheme.ink.color
        audition.configuration = button
        audition.accessibilityLabel = previewing ? L10n.string("accessibility.dot_personality.stop_preview", table: .accessibility) : L10n.string("accessibility.dot_personality.preview_voice", table: .accessibility)
    }

    private func listen() {
        auditionTask?.cancel()
        if previewing { stopPreview(); return }
        let voiceLang = AppLocalePreferences.shared.effectiveVoiceLanguage
        let sampleKey: String
        switch prompt.tone {
        case .calm: sampleKey = "dots.personality.audition.calm"
        case .warm: sampleKey = "dots.personality.audition.warm"
        case .playful: sampleKey = "dots.personality.audition.playful"
        case .balanced: sampleKey = "dots.personality.audition.balanced"
        case .curious: sampleKey = "dots.personality.audition.curious"
        case .precise: sampleKey = "dots.personality.audition.precise"
        case .direct: sampleKey = "dots.personality.audition.direct"
        }
        let voiceLocale = Locale(identifier: voiceLang)
        let baseSample = L10n.string(sampleKey, table: .dots, locale: voiceLocale)
        let extra = prompt.detail >= 3 ? " " + L10n.string("dots.personality.audition.extra_detail", table: .dots, locale: voiceLocale) : ""
        let line = AVSpeechUtterance(string: baseSample + extra)
        previewing = true
        renderPreview()
        preview.onEnd = { [weak self] _ in self?.stopPreview() }
        preview.onUnavailable = { [weak self] in
            self?.stopPreview()
            guard let self else { return }
            let warning = L10n.string("dots.personality.voice_preview_unavailable", table: .dots, defaultValue: "Voice preview unavailable")
            let alert = UIAlertController(title:warning,message:nil,preferredStyle:.alert)
            alert.addAction(UIAlertAction(title:L10n.string("common.ok", table: .common, defaultValue: "OK"),style:.default))
            present(alert,animated:true)
        }
        let voice = VoiceDNA(identity:signature,personality:prompt,genome:dna)
        preview.append(.init(line:line,language:voiceLang,dna:voice,speed:1,context:.init(intent:.preview, identity:signature)))
    }
    private func stopPreview() {
        auditionTask?.cancel()
        auditionTask = nil
        preview.cancel()
        previewing = false
        renderPreview()
    }
    override func viewWillDisappear(_ animated:Bool) {
        super.viewWillDisappear(animated)
        stopPreview()
    }
    private func change(_ next:DotPersonality) {
        guard next != prompt else { return }
        stopPreview()
        prompt = next
        TouchFeedback.shared.play(.detent)
        render()
        auditionTask = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(185)) } catch { return }
            guard let self, viewIfLoaded?.window != nil, !Task.isCancelled else { return }
            listen()
        }
    }
    private func configureToneMenu() {
        let items = DotPersonality.Tone.allCases.map { tone in
            UIAction(title:tone.name,state:tone == prompt.tone ? .on : .off) { [weak self] _ in self?.setTone(tone) }
        }
        let menu = UIMenu(title:L10n.string("dots.dot_personality.personality", table: .dots),options:.singleSelection,children:items)
        chooser.unfold { menu }
    }
    private func setTone(_ tone:DotPersonality.Tone) {
        var next = prompt
        next.tone = tone
        change(next)
    }
    func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer else { return false }
        let start = pan.location(in:view).x - pan.translation(in:view).x
        let speed = pan.velocity(in:view)
        return start < view.safeAreaInsets.left + TideTheme.hit && speed.x > abs(speed.y)*1.3
    }
    @objc private func drag(_ gesture:UIPanGestureRecognizer) {
        guard let canvas = view.superview else { return }
        let distance = min(view.bounds.width,max(0,gesture.translation(in:canvas).x))
        let velocity = max(0,gesture.velocity(in:canvas).x)
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        switch gesture.state {
        case .changed:
            if !reduceMotion { view.transform = CGAffineTransform(translationX:distance,y:0) }
        case .ended,.cancelled:
            let close = gesture.state == .ended && distance + velocity * 0.14 > view.bounds.width*0.36
            let goal = close ? view.bounds.width : 0
            UIView.animate(withDuration:reduceMotion ? 0 : 0.22,delay:0,options:[.curveEaseOut,.beginFromCurrentState]) {
                self.view.transform = CGAffineTransform(translationX:goal,y:0)
            } completion:{ _ in if close { self.done() } }
        default: break
        }
    }
    override func accessibilityPerformEscape() -> Bool { done(); return true }
    private func done() {
        stopPreview()
        let callback = finish
        finish = nil
        callback?(prompt == DotPersonality() ? nil : prompt)
    }
}
