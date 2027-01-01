import UIKit
import MetalKit
import AVKit

/// A projection of the live call. Only VoiceConversation may start the microphone,
/// choose a destination, send text, or change the lifecycle of a call.
final class VoiceStage: UIView, UIGestureRecognizerDelegate {
    var onAction: ((VoiceStageAction) -> Void)?
    var onInteractivePull: ((UIGestureRecognizer.State, CGFloat, CGFloat) -> Void)?
    var usesExternalSharedAvatar: Bool = false {
        didSet {
            portrait.alpha = usesExternalSharedAvatar ? 0 : 1
            if usesExternalSharedAvatar { portrait.update(.ready, animated: false) }
        }
    }
    private var current: VoiceStageState?
    private let backdrop = CallBackdrop()
    private let surface = UIView()
    private let portrait = VoicePortrait()
    private let back = PressFeedbackButton()
    private let route = AVRoutePickerView()
    private let routeGlass = UIVisualEffectView(effect:glassMaterial(interactive:true))
    private let languages = PressFeedbackButton()
    var languageMenu:UIMenu? { didSet { languages.menu = languageMenu } }
    private let person = UIButton(type: .custom)
    private let elapsed = UILabel()
    private let caption = UITextView()
    private let notice = UITextView()
    private let audio = CallKey()
    private let microphone = CallKey()
    private let end = CallKey()
    private let extra = CallKey()
    /// Carries the call keys down the status side of an unfolded Duo.
    private let railGlass = UIVisualEffectView(effect:glassMaterial(interactive:false))
    private var compactMotion: Bool { UIAccessibility.isReduceMotionEnabled || ProcessInfo.processInfo.isLowPowerModeEnabled }
    private var entered = false
    private var thresholdCrossed = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        overrideUserInterfaceStyle = .dark
        backgroundColor = UIColor(white: 0.09, alpha: 1)
        addSubview(backdrop)
        addSubview(surface)
        railGlass.clipsToBounds = true
        railGlass.isHidden = true
        [portrait, person, elapsed, caption, notice, railGlass, audio, microphone, end, extra, back, languages, routeGlass].forEach(surface.addSubview)
        back.configuration = CallKey.style("chevron.down", size: 18)
        back.accessibilityLabel = L10n.string("accessibility.voice_stage.return_to_chat", table: .accessibility)
        back.accessibilityHint = L10n.string("accessibility.voice_stage.move_unsent_text_to_the", table: .accessibility)
        back.addAction(UIAction { [weak self] _ in self?.onAction?(.back) }, for: .touchUpInside)
        routeGlass.clipsToBounds = true
        routeGlass.layer.cornerRadius = 22
        route.tintColor = .white
        route.activeTintColor = .systemMint
        route.accessibilityLabel = L10n.string("accessibility.voice_stage.audio_output", table: .accessibility)
        routeGlass.contentView.addSubview(route)
        languages.configuration = CallKey.style("globe",size:18)
        languages.accessibilityIdentifier = "voice.languages"
        languages.accessibilityLabel = L10n.string("accessibility.voice_stage.languages_and_voices", table: .accessibility)
        languages.showsMenuAsPrimaryAction = true
        person.unfold { [weak self] in self?.current?.canSelect == true ? self?.recipientMenu() : nil }
        person.accessibilityIdentifier = "voice.recipient"
        elapsed.adjustsFontSizeToFitWidth = true
        elapsed.minimumScaleFactor = 0.75
        elapsed.textAlignment = .center
        elapsed.textColor = UIColor.white.withAlphaComponent(0.92)
        elapsed.accessibilityLabel = L10n.string("accessibility.voice_stage.voice_session_time", table: .accessibility)
        elapsed.accessibilityTraits.insert(.updatesFrequently)
        for display in [caption, notice] {
            display.isEditable = false
            display.isSelectable = display === caption
            display.textColor = .white
            display.backgroundColor = .clear
            display.textAlignment = .center
            display.indicatorStyle = .white
            display.contentInsetAdjustmentBehavior = .never
            display.textContainerInset = .zero
            display.textContainer.lineFragmentPadding = 0
            display.adjustsFontForContentSizeCategory = true
            display.isHidden = true
        }
        caption.font = .face(forTextStyle: .title3)
        notice.font = .face(forTextStyle: .subheadline)
        end.configure("phone.down.fill", L10n.string("voice.voice_stage.end", table: .voice), fill: .systemRed)
        end.action = { [weak self] in self?.onAction?(.end) }
        audio.action = { [weak self] in self?.onAction?(.audio) }
        microphone.action = { [weak self] in self?.onAction?(.microphone) }
        let pull = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        pull.delegate = self
        surface.addGestureRecognizer(pull)
        let center = NotificationCenter.default
        for name in [UIAccessibility.reduceMotionStatusDidChangeNotification, .NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification, UIApplication.didBecomeActiveNotification, UIApplication.didEnterBackgroundNotification] {
            center.addObserver(self, selector: #selector(refreshMotion), name: name, object: nil)
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (stage: VoiceStage, _: UITraitCollection) in
            stage.updateType()
        }
        updateType()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateType() {
        let metrics = UIFontMetrics(forTextStyle: .title1)
        var appearance = person.configuration ?? UIButton.Configuration.plain().typed
        let type = metrics.scaledFont(for: .face(ofSize: 32, weight: .semibold), maximumPointSize: 46)
        appearance.titleTextAttributesTransformer = .init { incoming in
            var attributes = incoming
            attributes.font = type
            return attributes
        }
        appearance.imagePadding = 6
        appearance.imagePlacement = .trailing
        appearance.baseForegroundColor = .white
        appearance.contentInsets = .zero
        appearance.titleLineBreakMode = .byTruncatingTail
        person.configuration = appearance
        elapsed.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .digits(ofSize: 19, weight: .regular), maximumPointSize: 30)
        setNeedsLayout()
    }

    func render(_ state: VoiceStageState) {
        let old = current
        current = state
        if old?.selectedID != state.selectedID || old == nil || old?.portrait !== state.portrait {
            let dot = state.selectedID.flatMap { id in state.dots.first { $0.id == id } }
            var identity = dot?.character ?? BotProfile.current
            if let dot { identity.dna = dot.dna }
            portrait.prepare(identity)
        }
        if old?.phase != state.phase {
            portrait.apply(phase: state.phase)
        }
        if old?.elapsed != state.elapsed || old?.phase != state.phase {
            let status: String
            switch state.phase {
            case .preparing: status = L10n.string("voice.voice_stage.preparing", table: .voice)
            case .listening: status = L10n.string("voice.widget.phase.listening", table: .voice)
            case .thinking: status = L10n.string("voice.voice_stage.thinking", table: .voice)
            case .speaking: status = L10n.string("voice.voice_stage.speaking", table: .voice)
            case .paused: status = L10n.string("voice.voice_stage.paused", table: .voice)
            default: status = ""
            }
            elapsed.text = [status, state.elapsed].filter { !$0.isEmpty }.joined(separator: " · ")
            elapsed.accessibilityValue = elapsed.text
        }
        let newRecipient = old?.selectedID != state.selectedID || old?.title != state.title
        if newRecipient || old?.canSelect != state.canSelect {
            person.configuration?.title = state.title
            person.configuration?.image = state.canSelect ? UIImage(icon: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)) : nil
            person.accessibilityLabel = state.title
            person.accessibilityHint = state.canSelect ? L10n.string("accessibility.voice_stage.choose_a_dot", table: .accessibility) : nil
            person.accessibilityTraits = state.canSelect ? .button : .header
            person.isUserInteractionEnabled = state.canSelect
            if newRecipient { portrait.setImage(state.portrait, animated: old != nil && !compactMotion) }
        }
        if old?.audioEnabled != state.audioEnabled {
            audio.configure(state.audioEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill",
                            state.audioEnabled ? L10n.string("voice.voice_stage.audio", table: .voice) : L10n.string("voice.voice_stage.audio_off", table: .voice),
                            fill: state.audioEnabled ? .white : nil)
            audio.accessibilityHint = L10n.string("accessibility.voice_stage.toggle_spoken_replies", table: .accessibility)
        }
        if old?.phase != state.phase || old?.continuous != state.continuous || old?.canSpeak != state.canSpeak || old?.canSend != state.canSend || old?.needsModel != state.needsModel || old?.needsSettings != state.needsSettings {
            configureActions(state)
            refreshMotion()
        }
        let changed = old?.caption != state.caption
        if changed {
            caption.text = state.caption
            caption.isHidden = state.caption.isEmpty
        }
        if old?.prompt != state.prompt {
            notice.text = state.prompt
            notice.isHidden = state.prompt.isEmpty
            notice.setContentOffset(.zero, animated: false)
            if state.phase == .failed || state.phase == .blocked {
                UIAccessibility.post(notification: .announcement, argument: state.prompt)
            }
        }
        guard changed || newRecipient || old?.prompt != state.prompt || old?.phase != state.phase ||
                old?.canSelect != state.canSelect || old?.needsSettings != state.needsSettings else { return }
        setNeedsLayout()
        if window != nil, old != nil, !compactMotion, newRecipient || old?.phase != state.phase || old?.caption.isEmpty != state.caption.isEmpty {
            UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.92, initialSpringVelocity: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) { self.layoutIfNeeded() }
        }
        if changed {
            if state.phase == .listening, !state.caption.isEmpty, !caption.isTracking, !caption.isDecelerating {
                layoutIfNeeded()
                caption.scrollRangeToVisible(NSRange(location: state.caption.utf16.count, length: 0))
            } else if state.phase != .listening {
                caption.setContentOffset(.zero, animated: false)
            }
        }
    }

    private func recipientMenu() -> UIMenu {
        // Resolve when opened, not on the elapsed-time tick or while receiving speech.
            guard let state = current, state.canSelect else { return UIMenu() }
            var choices: [UIMenuElement] = [UIAction(title: L10n.string("voice.voice_stage.current_chat", table: .voice), image: UIImage(icon: "bubble.left"),
                                                       state: state.selectedID == nil ? .on : .off) { [weak self] _ in self?.onAction?(.select(nil)) }]
            for dot in state.dots {
                let id = dot.id
                choices.append(UIAction(title: dot.name, image: dot.portrait(30), attributes: dot.enabled ? [] : .disabled,
                                        state: state.selectedID == id ? .on : .off) { [weak self] _ in self?.onAction?(.select(id)) })
            }
            let refresh = UIAction(title: state.loadingDots ? L10n.string("voice.voice_stage.loading", table: .voice) : L10n.string("voice.voice_stage.refresh_dots", table: .voice),
                                   image: UIImage(icon: "arrow.clockwise"), attributes: state.loadingDots ? .disabled : []) { [weak self] _ in
                self?.onAction?(.reloadDots)
            }
            return UIMenu(children: [UIMenu(options: .displayInline, children: choices), refresh])
    }

    private func configureActions(_ state: VoiceStageState) {
        languages.isEnabled = [.ready,.failed,.paused].contains(state.phase)
        let live = state.phase == .listening || state.phase == .preparing
        let review = state.phase == .reviewing
        let waiting = state.phase == .thinking || state.phase == .speaking
        microphone.configure(live ? "mic.slash.fill" : "mic.fill", live ? L10n.string("voice.voice_stage.mute", table: .voice) : L10n.string("voice.voice_stage.speak", table: .voice), fill: live ? .white : nil)
        if state.needsModel { microphone.configure("cpu",L10n.string("voice.voice_stage.choose_model", table: .voice)) }
        microphone.isEnabled = state.canSpeak || live
        extra.isHidden = false
        extra.isEnabled = true
        if state.needsSettings {
            extra.configure("gearshape", L10n.string("voice.voice_stage.settings", table: .voice))
            extra.action = { [weak self] in self?.onAction?(.settings) }
        } else if review {
            extra.configure("trash", L10n.string("voice.voice_stage.discard", table: .voice))
            extra.action = { [weak self] in self?.onAction?(.discard) }
            microphone.configure("arrow.up", L10n.string("voice.voice_stage.send_message", table: .voice), fill: .white)
            microphone.isEnabled = state.canSend
            microphone.action = { [weak self] in self?.onAction?(.send) }
            return
        } else if waiting {
            extra.configure("stop.fill", L10n.string("voice.voice_stage.stop", table: .voice))
            extra.action = { [weak self] in self?.onAction?(.interrupt) }
        } else {
            extra.isHidden = true
        }
        microphone.action = { [weak self] in self?.onAction?(.microphone) }
    }

    func avatarSlotFrame(in targetView: UIView) -> CGRect {
        let baseFrame = portrait.frame
        guard baseFrame.width > 1, baseFrame.height > 1 else {
            let side = min(220, bounds.width * 0.56)
            return convert(CGRect(x: bounds.midX - side * 0.5, y: bounds.midY - side * 0.72, width: side, height: side), to: targetView)
        }
        return convert(baseFrame, to: targetView)
    }

    func applyTransitionState(backdropAlpha: CGFloat, chromeAlpha: CGFloat, morphProgress: CGFloat) {
        backdrop.alpha = backdropAlpha
        backgroundColor = UIColor(white: 0.09, alpha: backdropAlpha)
        surface.alpha = chromeAlpha
        let chromeScale = 1.0 - 0.055 * (1.0 - chromeAlpha)
        surface.transform = chromeAlpha >= 0.999 ? .identity : CGAffineTransform(scaleX: chromeScale, y: chromeScale)
    }

    func speechBoundary() {
        if !usesExternalSharedAvatar { portrait.speechBoundary() }
    }

    func updateLevel(_ level: CGFloat,pitch:CGFloat = 0) {
        guard !usesExternalSharedAvatar, current?.phase == .listening || current?.phase == .speaking, !compactMotion else { return }
        portrait.updateLevel(level,pitch:pitch)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refreshMotion()
        guard window != nil, !entered else { return }
        entered = true
        guard !compactMotion else { return }
        for (index, control) in [audio, microphone, end].enumerated() {
            control.alpha = 0
            control.transform = CGAffineTransform(translationX: 0, y: 25).scaledBy(x: 0.84, y: 0.84)
            UIView.animate(withDuration: 0.48, delay: 0.09 + Double(index) * 0.045, usingSpringWithDamping: 0.82,
                           initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                control.transform = .identity
                control.alpha = control.isEnabled ? 1 : 0.50
            }
        }
    }

    @objc private func refreshMotion() {
        guard let current else { return }
        let animate = window != nil && !compactMotion && !VoiceLanguages.constrained && UIApplication.shared.applicationState == .active
        backdrop.update(current.phase, animated: animate)
        portrait.update(current.phase, animated: animate && !usesExternalSharedAvatar)
    }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: self)
        return velocity.y > abs(velocity.x)
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let view = touch.view else { return false }
        return ![person, back, routeGlass, languages, audio, microphone, end, extra, caption, notice].contains { view === $0 || view.isDescendant(of: $0) }
    }

    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
        let translationY = gesture.translation(in: self).y
        let speed = gesture.velocity(in: self).y
        if let onInteractivePull {
            onInteractivePull(gesture.state, translationY, speed)
            return
        }
        let distance = max(0, translationY)
        let limit = min(142, bounds.height * 0.18)
        switch gesture.state {
        case .began: thresholdCrossed = false
        case .changed:
            if !thresholdCrossed && distance > limit {
                thresholdCrossed = true
                TouchFeedback.shared.play(.detent, velocity: speed, distance: distance)
            } else if distance < limit * 0.75 { thresholdCrossed = false }
            let progress = min(1, distance / max(limit, 1))
            if compactMotion { surface.alpha = 1 - progress * 0.12 }
            else {
                let scale = 1 - progress * 0.06
                surface.transform = CGAffineTransform(translationX: 0, y: distance * 0.56).scaledBy(x: scale, y: scale)
            }
        case .ended where distance > limit || (speed > 900 && distance > 24):
            onAction?(.back)
        case .cancelled, .failed, .ended:
            UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.89, initialSpringVelocity: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.surface.transform = .identity
                self.surface.alpha = 1
            }
        default: break
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backdrop.frame = bounds
        surface.bounds = bounds
        surface.center = CGPoint(x: bounds.midX, y: bounds.midY)
        // Duo's camera strip is asymmetric. Every group shares the usable midpoint.
        let safe = safeAreaLayoutGuide.layoutFrame
        guard safe.width > 0, safe.height > 0 else { return }
        let gutter = min(36, max(16, safe.width * 0.045))
        let area = safe.insetBy(dx: gutter, dy: min(20, max(12, safe.height * 0.014)))
        let rail = DuoActionRail.media(in: self)
        let narrow = area.height < 455
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let leading = rtl ? area.maxX - 44 : area.minX
        let trailing = rtl ? area.minX : area.maxX - 44
        back.frame = CGRect(x: leading, y: area.minY, width: 44, height: 44)
        let headerBottom = back.frame.maxY
        routeGlass.frame = back.frame.offsetBy(dx:rtl ? -54 : 54,dy:0)
        route.frame = routeGlass.bounds
        languages.frame = CGRect(x: trailing, y: area.minY, width: 44, height: 44)
        if let rail {
            languages.frame = rail.buttonFrame(0)
            routeGlass.frame = rail.buttonFrame(1)
        }
        let buttons = extra.isHidden ? [audio, microphone, end] : [audio, extra, microphone, end]
        let labelHeight = min(31, ceil(audio.labelHeight))
        let stride = min(narrow ? 94 : 112, area.width / CGFloat(buttons.count))
        let diameter = min(narrow ? 54 : 70, max(44, stride - 12))
        let buttonHeight = diameter + labelHeight + 7
        var keyTop = area.maxY - buttonHeight - (narrow ? 0 : min(32, area.height * 0.035))
        let gap = DuoActionRail.spacing
        let step = TideTheme.hit
        let discSize = step - gap
        let toolWidth = discSize + 2 * gap
        let toolHeight = CGFloat(buttons.count) * step + gap
        railGlass.isHidden = true
        if let rail, rail.bottom - toolHeight - step - 2 * gap >= rail.buttonFrame(1).maxY {
            keyTop = area.maxY
            let tool = CGRect(x: rail.centerX - toolWidth / 2, y: rail.bottom - toolHeight,
                              width: toolWidth, height: toolHeight)
            back.frame = CGRect(x: rail.centerX - step / 2, y: tool.minY - gap - step,
                                width: step, height: step)
            railGlass.isHidden = false
            railGlass.frame = tool
            railGlass.layer.cornerRadius = toolWidth / 2
            for (i, key) in buttons.enumerated() {
                key.bare = true
                key.diameter = discSize
                key.bounds.size = CGSize(width: toolWidth, height: step)
                key.center = CGPoint(x: tool.midX, y: tool.minY + gap + discSize / 2 + CGFloat(i) * step)
            }
        } else { for (i, key) in buttons.enumerated() {
            let position = CGFloat(i) + 0.5 - CGFloat(buttons.count) * 0.5
            key.center = CGPoint(x: area.midX + position * stride * (rtl ? -1 : 1), y: keyTop + buttonHeight * 0.5)
            key.bounds.size = CGSize(width: stride, height: buttonHeight)
            key.diameter = diameter
            key.bare = false
        } }
        // Only a transcript warrants a second column. A short privacy notice
        // alone must never push the caller into one half of an unfolded phone.
        // Half open, the face keeps one page and the words the other, so
        // neither is drawn across the crease.
        var fold: CGRect?
        if #available(iOS 27.1, *) { fold = reservedRegions(kind: .division).first?.frame }
        let book = fold.flatMap { $0.height > $0.width && area.minX < $0.minX && $0.maxX < area.maxX ? $0 : nil }
        let desk = fold.flatMap { $0.width > $0.height && headerBottom < $0.minY && $0.maxY < area.maxY ? $0 : nil }
        let split = !caption.isHidden && area.width >= 520 && area.width > area.height && desk == nil
        let useHeader = narrow && !split
        let top = useHeader ? area.minY : headerBottom + (narrow ? 0 : 8)
        let bottom = keyTop - (narrow ? 8 : 20)
        let height = max(1, bottom - top)
        let width = min(split || book != nil ? area.width * 0.5 - (book == nil ? 0 : 24) : area.width, 530)
        let first = book.map { (area.minX + $0.minX) / 2 }, second = book.map { ($0.maxX + area.maxX) / 2 }
        let detailX = (rtl ? first : second) ?? area.midX + (split ? (rtl ? -1 : 1) * area.width * 0.225 : 0)
        let identityX = (rtl ? second : first) ?? area.midX - (split ? (rtl ? -1 : 1) * area.width * 0.275 : 0)
        let line = max(44, ceil(person.titleLabel?.font.lineHeight ?? 40))
        let clock = ceil(elapsed.font.lineHeight) + 3
        let titleHeight = line + clock
        let roomForNotice = split ? height * 0.45 : max(0, height - titleHeight - (caption.isHidden ? 16 : 76))
        let promptHeight = notice.isHidden ? 0 : min(roomForNotice, height * (caption.isHidden ? 0.60 : 0.32),
                                                   ceil(notice.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height) + 2)
        let noticeY = bottom - promptHeight
        notice.frame = CGRect(x: detailX - width * 0.5, y: noticeY, width: width, height: promptHeight)
        let detailEnd = noticeY - (notice.isHidden ? 0 : 12)
        let detailStart = desk.map { $0.maxY + 12 } ?? (split ? top : detailEnd - (caption.isHidden ? 0 : max(44, height * 0.38)))
        let room = desk.map { $0.minY - 8 - top } ?? (split ? height : max(0, detailStart - top - (caption.isHidden ? 0 : 12)))
        let space = room - titleHeight
        let diameterLimit = min(266, area.width * (split ? 0.36 : 0.61))
        let size = max(0, min(diameterLimit, space * (caption.isHidden ? 0.72 : 0.86)))
        let showImage = size >= 50
        let portraitSize = showImage ? size : 0
        let separation = showImage ? min(22, max(5, space * 0.05)) : 0
        let unit = portraitSize + separation + titleHeight
        let startY = top + max(0, room - unit) * (split ? 0.5 : 0.41)
        portrait.isHidden = !showImage
        portrait.bounds.size = CGSize(width: portraitSize, height: portraitSize)
        portrait.center = CGPoint(x: identityX, y: startY + portraitSize * 0.5)
        let titleWidth = min(split ? area.width * 0.39 : area.width - (useHeader ? 210 : 0), 460)
        let titleY = startY + portraitSize + separation
        person.frame = CGRect(x: identityX - titleWidth * 0.5, y: titleY, width: titleWidth, height: line)
        elapsed.frame = CGRect(x: identityX - titleWidth * 0.5, y: titleY + line, width: titleWidth, height: clock)
        let bodyStart = split ? detailStart : max(elapsed.frame.maxY + 10, detailStart)
        let bodyHeight = max(0, detailEnd - bodyStart)
        if !caption.isHidden {
            let available = CGSize(width: width, height: .greatestFiniteMagnitude)
            let body = min(bodyHeight, ceil(caption.sizeThatFits(available).height) + 2)
            caption.frame = CGRect(x: detailX - width * 0.5, y: bodyStart + (bodyHeight - body) * 0.44, width: width, height: body)
        }
    }
}

/// A single accessibility target includes the action caption and the glass disc.
private final class CallKey: UIControl {
    var action: (() -> Void)?
    var diameter: CGFloat = 70 { didSet { if oldValue != diameter { setNeedsLayout() } } }
    var labelHeight: CGFloat { title.font.lineHeight }
    /// On the rail a key is its icon alone. VoiceOver still reads its name.
    var bare = false {
        didSet {
            guard bare != oldValue else { return }
            title.isHidden = bare
            updateDisc()
            setNeedsLayout()
        }
    }
    private var discStyle: (symbol: String, fill: UIColor?)?
    private let disc = UIButton(type: .custom)
    private let railIcon = UIImageView()
    private let title = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .button
        disc.isUserInteractionEnabled = false
        disc.isAccessibilityElement = false
        title.textAlignment = .center
        title.textColor = .white
        title.font = .face(forTextStyle: .footnote)
        title.adjustsFontForContentSizeCategory = true
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.58
        addSubview(disc)
        railIcon.contentMode = .scaleAspectFit
        railIcon.isAccessibilityElement = false
        disc.addSubview(railIcon)
        addSubview(title)
        addAction(UIAction { [weak self] _ in self?.action?() }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { fatalError() }

    static func style(_ symbol: String, size: CGFloat, fill: UIColor? = nil) -> UIButton.Configuration {
        var style = UIButton.Configuration.tideGlass(primary: fill != nil)
        let tint: UIColor = fill == .white ? UIColor(white: 0.10, alpha: 1) : .white
        style.cornerStyle = .capsule
        style.contentInsets = .zero
        style.baseForegroundColor = tint
        style.imageColorTransformer = .init { _ in tint }
        style.image = UIImage(icon: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold))
        if let fill { style.baseBackgroundColor = fill }
        return style
    }

    func configure(_ symbol: String, _ name: String, fill: UIColor? = nil) {
        // A recognition callback may turn Mute into Send before touch-up.
        // Never apply an ongoing touch to a different action.
        if title.text != name && isTracking { cancelTracking(with: nil) }
        if title.text != nil, title.text != name, window != nil, !UIAccessibility.isReduceMotionEnabled {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.18
            layer.add(fade, forKey: "change")
        }
        accessibilityLabel = name
        title.text = name
        discStyle = (symbol, fill)
        updateDisc()
    }

    private func updateDisc() {
        guard let discStyle else { return }
        var configuration = Self.style(discStyle.symbol, size: 25, fill: discStyle.fill)
        // SF Symbols at the same point size have different intrinsic widths.
        railIcon.isHidden = !bare
        if bare {
            railIcon.image = configuration.image?.withRenderingMode(.alwaysTemplate)
            railIcon.tintColor = configuration.baseForegroundColor
            configuration.image = nil
        }
        disc.configuration = configuration
        disc.bringSubviewToFront(railIcon)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        disc.bounds.size = CGSize(width: diameter, height: diameter)
        if bare {
            railIcon.bounds.size = CGSize(width: 20, height: 20)
            railIcon.center = CGPoint(x: disc.bounds.midX, y: disc.bounds.midY)
        }
        disc.center = CGPoint(x: bounds.midX, y: bare ? bounds.midY : diameter * 0.5)
        title.frame = CGRect(x: 2, y: diameter + 7, width: bounds.width - 4, height: bounds.height - diameter - 7)
    }

    override var isEnabled: Bool { didSet { alpha = isEnabled ? 1 : 0.50 } }
    override var isHighlighted: Bool {
        didSet {
            guard oldValue != isHighlighted else { return }
            if UIAccessibility.isReduceMotionEnabled { disc.alpha = isHighlighted ? 0.64 : 1; return }
            UIView.animate(withDuration: isHighlighted ? 0.10 : 0.29, delay: 0,
                           usingSpringWithDamping: isHighlighted ? 1 : 0.74, initialSpringVelocity: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.disc.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.91, y: 0.91) : .identity
            }
        }
    }
}

/// Call motion never opens the microphone or changes the audio route.
private final class VoicePortrait: UIView {
    private let face = UIImageView()
    private let aura = UIView()
    private let rim = VoiceSpectrum.make()
    private let waves = [CAShapeLayer(), CAShapeLayer()]
    private var moving = false
    private var active = false
    private var level: CGFloat = 0
    private var lastSize = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        addSubview(aura)
        if let rim { addSubview(rim) }
        addSubview(face)
        face.contentMode = .scaleAspectFit
        face.layer.shadowColor = UIColor.black.cgColor
        face.layer.shadowOpacity = 0.18
        face.layer.shadowOffset = CGSize(width: 0, height: 10)
        face.layer.shadowRadius = 16
        for (index, wave) in waves.enumerated() {
            wave.fillColor = UIColor.white.withAlphaComponent(index == 0 ? 0.13 : 0.21).cgColor
            aura.layer.addSublayer(wave)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func setImage(_ image: UIImage, animated: Bool) {
        if animated {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.24
            face.layer.add(fade, forKey: "recipient")
        }
        face.image = image
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastSize else { return }
        lastSize = bounds.size
        face.bounds.size = CGSize(width: bounds.width * 0.68, height: bounds.height * 0.68)
        face.center = CGPoint(x: bounds.midX, y: bounds.midY)
        rim?.frame = bounds
        aura.bounds = bounds
        aura.center = face.center
        animateWaves()
    }

    func update(_ phase: VoiceStageState.Phase, animated: Bool) {
        let energized = phase == .listening || phase == .speaking
        guard animated != moving || energized != active else { return }
        rim?.isPaused = !animated || !energized || VoiceLanguages.constrained
        rim?.isHidden = rim?.isPaused ?? true
        active = energized
        moving = animated
        runClock()
        updateLevel(0)
        animateWaves()
    }

    private var pitchBase:CGFloat = 0
    private var inflection:CGFloat = 0
    func updateLevel(_ fraction: CGFloat,pitch:CGFloat = 0) {
        if pitch > 0 {
            pitchBase = pitchBase == 0 ? pitch : 0.94*pitchBase + 0.06*pitch
            inflection += 0.28 * (max(-1,min(1,log2(pitch/pitchBase)*2)) - inflection)
        } else { inflection *= 0.75 }
        let input = min(1, max(0, fraction))
        level = input == 0 ? 0 : level + (input - level) * (input > level ? 0.54 : 0.28)
        rim?.energy = Float(level)
        lastLevel = CACurrentMediaTime()
    }

    private var lastLevel: Double = 0
    private var clock: CADisplayLink?
    private var poses: [UIImage] = []
    private var pose = 0
    private var blink = 0.0
    private var glance = 0.0
    private var direction = 1
    private var rate = 1.0
    private var curiosity = 0.5
    private var expressiveness = 0.5
    private var phase = VoiceStageState.Phase.ready
    private var stance = SIMD3<Double>.zero
    private var velocity = SIMD3<Double>.zero
    private var target = SIMD3<Double>.zero
    private var previous = 0.0
    private var syllable = 0.0

    func prepare(_ profile:BotProfile) {
        func trait(_ key:String) -> Double { Double(min(100,max(0,profile.dna?[key] ?? 50)))/100 }
        rate = 0.76 + trait("work")*0.44
        curiosity = trait("curiosity")
        expressiveness = (trait("communication")+trait("humor"))/2
        pose = 0
        poses = []
        if profile.character == .cloud {
            poses = (0...12).map { profile.avatar(size:146,pose:$0) }
        }
    }

    func apply(phase: VoiceStageState.Phase) {
        self.phase = phase
        switch phase {
        case .listening: target = [0.24, 0.38, 0.36]
        case .thinking: target = [-0.72, 0.23, -0.45]
        case .speaking, .reviewing: target = [0.0, 0.14, 0.10]
        default: target = .zero
        }
    }

    func speechBoundary() { syllable = CACurrentMediaTime() }

    private func runClock() {
        clock?.invalidate()
        clock = nil
        guard moving,window != nil else {
            face.transform = .identity
            if !poses.isEmpty { face.image = poses[0]; pose = 0 }
            return
        }
        previous = CACurrentMediaTime()
        blink = previous + Double.random(in:1.2...3.4)
        glance = previous + Double.random(in:0.7...2)
        let link = CADisplayLink(target:self,selector:#selector(frameStep))
        link.preferredFrameRateRange = .init(minimum:20,maximum:60,preferred:active ? 60 : 30)
        link.add(to:.main,forMode:.common)
        clock = link
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        runClock()
    }

    @objc private func frameStep(_ link:CADisplayLink) {
        let now = link.timestamp
        let dt = max(0,min(0.05,now-previous))
        previous = now
        let t = now*rate
        let breath = sin(t*1.41+0.45*sin(t*0.49))+0.21*sin(t*2.17)
        velocity += ((target-stance)*68 - velocity*15)*dt
        stance += velocity*dt
        let sound = phase == .listening || phase == .speaking ? Double(level)*exp(-max(0,now-lastLevel-0.09)*9) : 0
        let word = phase == .speaking ? exp(-max(0,now-syllable)*9) : 0
        let tilt = stance.x*(0.055+curiosity*0.055) + 0.018*sin(t*0.79)
        let lift = 2.7*breath + stance.y*(3+3*expressiveness) + sound*(1+Double(inflection)*1.6)
        let strain = 0.009*breath + 0.017*stance.z + 0.012*word
        face.transform = CGAffineTransform(translationX:sin(t*0.67)*1.8,y:-lift)
            .rotated(by:tilt).scaledBy(x:1-strain*0.65,y:1+strain)
        face.layer.shadowRadius = 15 + lift*0.45
        aura.transform = CGAffineTransform(rotationAngle:tilt*1.6).translatedBy(x:0,y:-lift*0.55)
        guard !poses.isEmpty else { return }
        var next = 0
        if now >= blink {
            let step = Int((now-blink)*30)
            if step < 5 { next = [10,11,12,11,10][step] }
            else { blink = now + Double.random(in:2.3...6.5)/rate }
        } else if now >= glance {
            let age = now-glance
            if age > 0.84 {
                direction = Bool.random() ? 1 : -1
                glance = now + Double.random(in:1.3...4.4)/(0.65+curiosity)
            } else if phase != .listening {
                let n = Int(min(1,min(age,0.84-age)*5) * 4)
                if n > 0 { next = n + ((phase == .thinking || direction < 0) ? 5 : 0) }
            }
        }
        if pose != next { pose = next; face.image = poses[next] }
    }

    private func animateWaves() {
        guard !bounds.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (i, wave) in waves.enumerated() {
            let radius = bounds.width * (i == 0 ? 0.46 : 0.405)
            let sign: CGFloat = i == 0 ? 1 : -1
            wave.frame = bounds
            wave.removeAnimation(forKey: "wave")
            wave.path = contour(radius, phase: CGFloat(i))
            guard moving else { continue }
            let animation = CAKeyframeAnimation(keyPath: "path")
            animation.values = (0...16).map { step in
                contour(radius, phase: CGFloat(i) + sign * CGFloat(step) * .pi / 8)
            }
            animation.duration = (active ? 2.4 : 7.2) + Double(i) * 0.75
            animation.repeatCount = .infinity
            wave.add(animation, forKey: "wave")
        }
    }

    private func contour(_ radius: CGFloat, phase: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let points = (0..<32).map { i -> CGPoint in
            let angle = CGFloat(i) * .pi / 16
            let offset = 0.056 * cos(3 * angle + phase) + 0.029 * sin(5 * angle - phase)
            let length = radius * (1 + offset)
            return CGPoint(x: bounds.midX + cos(angle) * length, y: bounds.midY + sin(angle) * length)
        }
        for index in points.indices {
            let a = points[index]
            let b = points[(index + 1) % points.count]
            let midpoint = CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
            if index == 0 { path.move(to: midpoint) }
            else { path.addQuadCurve(to: midpoint, control: a) }
        }
        path.addQuadCurve(to: CGPoint(x: (points[0].x + points[1].x) * 0.5, y: (points[0].y + points[1].y) * 0.5), control: points[0])
        path.closeSubpath()
        return path
    }
}

private final class CallBackdrop: UIView {
    private let wash = CAGradientLayer()
    private let light = CAGradientLayer()
    private var initialized = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        // The drifting light is larger than the viewport. Contain it during presentation and dismissal.
        clipsToBounds = true
        wash.startPoint = CGPoint(x: 0.20, y: 0)
        wash.endPoint = CGPoint(x: 0.69, y: 1)
        light.type = .radial
        light.startPoint = CGPoint(x: 0.5, y: 0.5)
        light.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(wash)
        layer.addSublayer(light)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wash.frame = bounds
        light.frame = CGRect(x: -0.27 * bounds.width, y: -0.26 * bounds.height, width: bounds.width * 1.7, height: bounds.height * 1.3)
        CATransaction.commit()
    }

    func update(_ phase: VoiceStageState.Phase, animated: Bool) {
        let palette: [String]
        switch phase {
        case .listening: palette = ["2B6775", "225978", "123C59", "54C590"]
        case .thinking, .speaking: palette = ["444F88", "584588", "282E58", "D684B7"]
        default: palette = ["40578E", "384B97", "202C65", "5FC1D7"]
        }
        let colors = palette.map { TideTheme.Pigment($0).color }
        CATransaction.begin()
        CATransaction.setDisableActions(!initialized || !animated)
        CATransaction.setAnimationDuration(0.72)
        wash.colors = colors.prefix(3).map(\.cgColor)
        light.colors = [colors[3].withAlphaComponent(0.52).cgColor, colors[3].withAlphaComponent(0).cgColor]
        CATransaction.commit()
        initialized = true
        if !animated {
            light.removeAnimation(forKey: "drift")
        } else if light.animation(forKey: "drift") == nil {
            let drift = CABasicAnimation(keyPath: "startPoint")
            drift.fromValue = CGPoint(x: 0.36, y: 0.38)
            drift.toValue = CGPoint(x: 0.64, y: 0.53)
            drift.duration = 8.5
            drift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            drift.autoreverses = true
            drift.repeatCount = .infinity
            light.add(drift, forKey: "drift")
        }
    }
}

/// A translucent interference ring around the existing portrait. The
/// render loop runs only during live speech. Core Animation is the fallback.
private final class VoiceSpectrum: MTKView {
    private var pipeline:MTLRenderPipelineState?
    private var queue:MTLCommandQueue?
    var energy:Float = 0

    static func make() -> VoiceSpectrum? {
        guard let gpu = MTLCreateSystemDefaultDevice(), !VoiceLanguages.constrained else { return nil }
        let view = VoiceSpectrum(frame:.zero,device:gpu)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.isOpaque = false
        view.clearColor = MTLClearColorMake(0,0,0,0)
        view.preferredFramesPerSecond = 30
        view.isPaused = true
        view.queue = gpu.makeCommandQueue()
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct Point { float4 pos [[position]]; float2 uv; };
        vertex Point ringVertex(uint i [[vertex_id]]) {
            float2 uv = float2(i == 1 ? 3.0 : -1.0, i == 2 ? 3.0 : -1.0);
            return {float4(uv, 0, 1), uv};
        }
        fragment half4 ringFragment(Point p [[stage_in]], constant float2 &data [[buffer(0)]]) {
            float a = atan2(p.uv.y,p.uv.x), t = data.x, v = data.y;
            float ripple = sin(5*a + t*2) * cos(3*a - t);
            float r = length(p.uv) - .79 - (.025 + .105*v)*ripple;
            float alpha = (.20 + .58*v)*exp(-abs(r)*52.0);
            return half4(half3(.74, .93, 1.0)*half(alpha),half(alpha));
        }
        """
        gpu.makeLibrary(source:source,options:nil) { [weak view] library,_ in
            guard let library else { return }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name:"ringVertex")
            descriptor.fragmentFunction = library.makeFunction(name:"ringFragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            let state = try? gpu.makeRenderPipelineState(descriptor:descriptor)
            Task { @MainActor [weak view] in view?.pipeline = state }
        }
        return view
    }

    override func draw(_ rect:CGRect) {
        guard let pipeline, let buffer = queue?.makeCommandBuffer(), let pass = currentRenderPassDescriptor,
              let frame = currentDrawable, let encoder = buffer.makeRenderCommandEncoder(descriptor:pass) else { return }
        var data = SIMD2<Float>(Float(CACurrentMediaTime().truncatingRemainder(dividingBy:2 * .pi)),energy)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&data,length:MemoryLayout.size(ofValue:data),index:0)
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        encoder.endEncoding()
        buffer.present(frame)
        buffer.commit()
    }
}
