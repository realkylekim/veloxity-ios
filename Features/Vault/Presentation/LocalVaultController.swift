import UIKit
import ImageIO
import UniformTypeIdentifiers
import CryptoKit
import LocalAuthentication

extension HomeController {
    // The direct path skips account discovery and the cloud vault entirely.
    func installOfflineVaultShortcut(_ tile:UIButton) {
        tile.addGestureRecognizer(UILongPressGestureRecognizer(target:self,action:#selector(openOfflineVault(_:))))
        tile.accessibilityHint = L10n.string("accessibility.local_vault.hold_to_open_the_offline", table: .accessibility)
        tile.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name:L10n.string("vault.local_vault.open_offline_vault", table: .vault)) { [weak self] _ in
                guard let self,presentedViewController == nil else { return false }
                present(LocalVaultController.navigation(),animated:true)
                return true
            }
        ]
    }

    @objc private func openOfflineVault(_ press:UILongPressGestureRecognizer) {
        guard press.state == .began, presentedViewController == nil else { return }
        TouchFeedback.shared.play(.expand)
        present(LocalVaultController.navigation(),animated:true)
    }
}

extension NativeWorkspace {
    func offlineVaultRow() -> Row {
        Row(title:L10n.string("vault.local_vault.offline_vault", table: .vault),detail:L10n.string("vault.local_vault.encrypted_files_on_this_device", table: .vault),action:{ [weak self] in
            self?.present(LocalVaultController.navigation(),animated:true)
        })
    }
}

/// A radial wash behind the controls gives the glass a surface to refract.
/// The dial markings stay in the hero region, away from readable content.
private final class VaultLight:UIView {
    private let light = CAGradientLayer()
    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled = false
        light.type = .radial
        light.startPoint = CGPoint(x:0.5,y:0.38)
        light.endPoint = CGPoint(x:1,y:0.91)
        layer.addSublayer(light)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view:VaultLight, _:UITraitCollection) in
            view.setNeedsLayout()
        }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateAmbientMotion()
    }
    override var isHidden: Bool {
        didSet { updateAmbientMotion() }
    }
    private func updateAmbientMotion() {
        let shouldAnimate = window != nil && !isHidden && !UIAccessibility.isReduceMotionEnabled
        guard shouldAnimate else {
            light.removeAnimation(forKey: "vault.ambientBreathe")
            light.removeAnimation(forKey: "vault.ambientGlow")
            return
        }
        if light.animation(forKey: "vault.ambientBreathe") == nil {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.95
            scale.toValue = 1.05
            scale.duration = 5.2
            scale.autoreverses = true
            scale.repeatCount = .infinity
            scale.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            light.add(scale, forKey: "vault.ambientBreathe")

            let glow = CABasicAnimation(keyPath: "opacity")
            glow.fromValue = 0.80
            glow.toValue = 1.0
            glow.duration = 4.4
            glow.autoreverses = true
            glow.repeatCount = .infinity
            glow.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            light.add(glow, forKey: "vault.ambientGlow")
        }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let dark = traitCollection.userInterfaceStyle == .dark
        let radius = max(380,min(bounds.width,620))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        light.frame = CGRect(x:bounds.midX-radius,y:-radius*0.44,width:2*radius,height:2*radius)
        light.colors = [
            UIColor(red:0.04,green:0.82,blue:0.72,alpha:dark ? 0.39 : 0.25).cgColor,
            UIColor(red:0.05,green:0.46,blue:0.58,alpha:dark ? 0.2 : 0.12).cgColor,
            UIColor.clear.cgColor
        ]
        light.locations = [0,0.5,1]
        CATransaction.commit()
    }
}

private final class VaultDial:UIView {
    private let dial = UIVisualEffectView(effect:glassMaterial())
    private let art = UIImageView(image:ToolArtwork.vault.image(size:50))
    private let ring = CAShapeLayer()
    private let progressRing = CAShapeLayer()
    private var dialAngle: CGFloat = 0
    private var lastReady = false

    init() {
        super.init(frame:.zero)
        isUserInteractionEnabled = false
        heightAnchor.constraint(equalToConstant:96).isActive = true
        dial.layer.cornerRadius = 44
        dial.clipsToBounds = true
        if UIAccessibility.isReduceTransparencyEnabled { dial.backgroundColor = TideTheme.button.color }
        install(dial)
        dial.contentView.install(art)
        NSLayoutConstraint.activate([
            dial.widthAnchor.constraint(equalToConstant:88),
            dial.heightAnchor.constraint(equalToConstant:88),
            dial.centerXAnchor.constraint(equalTo:centerXAnchor),
            dial.centerYAnchor.constraint(equalTo:centerYAnchor),
            art.centerXAnchor.constraint(equalTo:dial.contentView.centerXAnchor),
            art.centerYAnchor.constraint(equalTo:dial.contentView.centerYAnchor)
        ])
        let ticks = UIBezierPath()
        for index in 0..<48 {
            let angle = CGFloat(index) * .pi / 24
            let start:CGFloat = index.isMultiple(of:4) ? 31 : 35
            ticks.move(to:CGPoint(x:44+start*cos(angle),y:44+start*sin(angle)))
            ticks.addLine(to:CGPoint(x:44+38*cos(angle),y:44+38*sin(angle)))
        }
        ring.frame = CGRect(x:0,y:0,width:88,height:88)
        ring.path = ticks.cgPath
        ring.lineCap = .round
        ring.lineWidth = 1.1
        ring.strokeColor = UIColor.systemGray.withAlphaComponent(0.72).cgColor
        dial.contentView.layer.addSublayer(ring)

        let arc = UIBezierPath(arcCenter:CGPoint(x:44,y:44),radius:41,startAngle:-.pi/2,endAngle:3 * .pi / 2,clockwise:true)
        progressRing.frame = CGRect(x:0,y:0,width:88,height:88)
        progressRing.path = arc.cgPath
        progressRing.fillColor = UIColor.clear.cgColor
        progressRing.strokeColor = TideTheme.controlAccent.color.cgColor
        progressRing.lineWidth = 2.0
        progressRing.lineCap = .round
        progressRing.strokeEnd = 0
        dial.contentView.layer.addSublayer(progressRing)
    }
    required init?(coder:NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        if ring.animation(forKey: "vault.dialDrift") == nil {
            let drift = CABasicAnimation(keyPath: "transform.rotation.z")
            drift.byValue = Double.pi * 2
            drift.duration = 72
            drift.repeatCount = .infinity
            drift.isAdditive = true
            ring.add(drift, forKey: "vault.dialDrift")
        }
        // Subtle entrance pop for the emblem & dial.
        dial.transform = CGAffineTransform(scaleX: 0.90, y: 0.90)
        dial.alpha = 0
        UIView.animate(withDuration: 0.42, delay: 0.02, usingSpringWithDamping: 0.76, initialSpringVelocity: 0.4, options: [.allowUserInteraction]) {
            self.dial.transform = .identity
            self.dial.alpha = 1
        }
    }

    func updateProgress(_ progress: CGFloat, ready: Bool, delta: Int) {
        let clamped = min(max(0, progress), 1)
        let ringColor = ready ? UIColor.systemGreen.cgColor : TideTheme.controlAccent.color.cgColor
        if UIAccessibility.isReduceMotionEnabled {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            progressRing.strokeEnd = clamped
            progressRing.strokeColor = ringColor
            CATransaction.commit()
            lastReady = ready
            return
        }
        let stroke = CABasicAnimation(keyPath: "strokeEnd")
        stroke.fromValue = progressRing.presentation()?.strokeEnd ?? progressRing.strokeEnd
        stroke.toValue = clamped
        stroke.duration = 0.22
        stroke.timingFunction = CAMediaTimingFunction(name: .easeOut)
        progressRing.strokeEnd = clamped
        progressRing.strokeColor = ringColor
        progressRing.add(stroke, forKey: "vault.progress")

        if delta != 0 {
            dialAngle += CGFloat(delta) * 0.14
            let rotate = CASpringAnimation(keyPath: "transform.rotation.z")
            rotate.fromValue = (ring.presentation()?.value(forKeyPath: "transform.rotation.z") as? CGFloat) ?? dialAngle
            rotate.toValue = dialAngle
            rotate.damping = 14
            rotate.stiffness = 220
            rotate.duration = rotate.settlingDuration
            ring.setAffineTransform(CGAffineTransform(rotationAngle: dialAngle))
            ring.add(rotate, forKey: "vault.nudge")
        }

        if ready && !lastReady {
            UIView.animate(withDuration: 0.20, delay: 0, usingSpringWithDamping: 0.55, initialSpringVelocity: 0.8, options: [.allowUserInteraction]) {
                self.dial.transform = CGAffineTransform(scaleX: 1.07, y: 1.07)
            } completion: { _ in
                UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.72, initialSpringVelocity: 0.2, options: [.allowUserInteraction]) {
                    self.dial.transform = .identity
                }
            }
        }
        lastReady = ready
    }
}

final class LocalVaultController:UIViewController, UIDocumentPickerDelegate {
    private enum Pick { case vera, keyfile, add, header, container, export(Int), backup(Bool) }
    private let store:LocalVault = {
        #if DEBUG
        if let run = ProcessInfo.processInfo.environment["VELOXITY_VAULT_UI_TEST"].flatMap(UUID.init(uuidString:)) {
            return LocalVault(folder:URL.temporaryDirectory.appending(path:run.uuidString))
        }
        #endif
        return LocalVault()
    }()
    private let wash = VaultLight()
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private let password = UITextField(), confirm = UITextField(), pim = UITextField()
    private var digest:Data?
    private var restoring:Data?
    private var importing:Data?
    private var veraMode = false
    private var veraURL:URL?
    private var volumeTask:Task<[LocalVault.Item], Error>?
    private var picker:Pick?
    private var changing = false, readOnly = false, expanded = false
    private var selected:Int?
    private var epoch = UUID()
    private var timer:Timer?
    private var auth:LAContext?
    private weak var submit:UIButton?
    private weak var dialView:VaultDial?
    private weak var credentialsCard:UIView?
    private var previousPasswordCount = 0
    private var submitWasEnabled = false
    private let message = UILabel()
    private let mismatch = UILabel()
    private let curtain = UIView()

    static func navigation() -> UIViewController {
        let nav = UINavigationController(rootViewController:LocalVaultController())
        nav.view.tintColor = TideTheme.controlAccent.color
        return nav.asPage()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TideTheme.paper.color
        navigationItem.leftBarButtonItem = UIBarButtonItem(image:UIImage(icon:"chevron.backward"),primaryAction:UIAction { [weak self] _ in
            self?.lock()
            self?.dismiss(animated:true)
        })
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        view.install(wash)
        wash.pinEdges(to:view)
        view.install(scroll)
        scroll.tidePageEdges()
        scroll.install(stack)
        stack.axis = .vertical
        stack.spacing = 10
        let content = scroll.contentLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo:view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo:view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo:view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo:view.keyboardLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:22),
            stack.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-22),
            stack.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor,constant:-44),
            stack.topAnchor.constraint(equalTo:content.topAnchor,constant:8),
            stack.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-28)
        ])
        scroll.keyboardDismissMode = .interactive
        curtain.backgroundColor = view.backgroundColor
        curtain.isHidden = true
        view.install(curtain)
        curtain.pinEdges(to:view)
        for (field,name,id) in [(password,L10n.string("vault.local_vault.password", table: .vault),"localPassword"),
                                (confirm,L10n.string("vault.local_vault.confirm_password", table: .vault),"localConfirm"),
                                (pim,L10n.string("vault.local_vault.pim_1_10_default_1", table: .vault),"localPIM")] {
            field.isSecureTextEntry = true
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.textContentType = .oneTimeCode
            field.attributedPlaceholder = NSAttributedString(string:name,attributes:[.foregroundColor:TideTheme.secondary.color])
            field.accessibilityLabel = name
            field.accessibilityIdentifier = id
            field.font = .face(forTextStyle:.body)
            field.adjustsFontForContentSizeCategory = true
            field.backgroundColor = .clear
            field.heightAnchor.constraint(greaterThanOrEqualToConstant:54).isActive = true
            field.addTarget(self,action:#selector(validateForm),for:.editingChanged)
            field.addAction(UIAction { [weak self,weak field] _ in
                guard let self,let field else { return }
                scroll.scrollRectToVisible(field.convert(field.bounds,to:scroll).insetBy(dx:0,dy:-12),animated:true)
            },for:.editingDidBegin)
        }
        mismatch.font = .face(forTextStyle:.footnote)
        mismatch.textColor = .systemRed
        mismatch.numberOfLines = 0
        mismatch.adjustsFontForContentSizeCategory = true
        mismatch.accessibilityIdentifier = "localMismatch"
        mismatch.text = L10n.string("vault.local_vault.passwords_don_t_match_re", table: .vault)
        mismatch.isHidden = true
        confirm.addTarget(self,action:#selector(validateForm),for:.editingDidEnd)
        pim.keyboardType = .numberPad
        let center = NotificationCenter.default
        center.addObserver(self,selector:#selector(cover),name:UIApplication.willResignActiveNotification,object:nil)
        center.addObserver(self,selector:#selector(uncover),name:UIApplication.didBecomeActiveNotification,object:nil)
        for name in [UIApplication.didEnterBackgroundNotification,UIApplication.protectedDataWillBecomeUnavailableNotification] {
            center.addObserver(self,selector:#selector(lock),name:name,object:nil)
        }
        registerForTraitChanges([UITraitSceneCaptureState.self]) { (owner:LocalVaultController, _:UITraitCollection) in
            if owner.traitCollection.sceneCaptureState == .active { owner.lock(); owner.cover() }
            else { owner.uncover() }
        }
        render()
    }

    override func viewIsAppearing(_ animated:Bool) {
        super.viewIsAppearing(animated)
        if traitCollection.sceneCaptureState == .active { lock(); cover() }
    }

    override func viewDidDisappear(_ animated:Bool) {
        super.viewDidDisappear(animated)
        if navigationController?.isBeingDismissed == true || presentingViewController == nil { lock() }
    }

    @objc private func cover() { curtain.isHidden = false }
    @objc private func uncover() { curtain.isHidden = traitCollection.sceneCaptureState != .active }

    private func resetTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval:120,repeats:false) { [weak self] _ in
            MainActor.assumeIsolated { self?.lock() }
        }
    }
    private func clearInputs() {
        password.text = nil
        confirm.text = nil
        pim.text = nil
        digest?.wipeVaultBytes()
        digest = nil
        veraMode = false
        veraURL = nil
        restoring = nil
        importing = nil
        expanded = false
        changing = false
        readOnly = false
    }
    @objc private func lock() {
        epoch = UUID()
        auth?.invalidate()
        auth = nil
        timer?.invalidate()
        picker = nil
        volumeTask?.cancel()
        volumeTask = nil
        selected = nil
        view.endEditing(true)
        for child in outermost.children where child is ActionPalette {
            child.willMove(toParent:nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
        clearInputs()
        store.lock()
        render()
    }

    @discardableResult private func line(_ value:String, _ style:UIFont.TextStyle = .subheadline, centered:Bool = false) -> UILabel {
        let label = UILabel()
        label.text = value
        label.textColor = style == .subheadline || style == .footnote ? TideTheme.secondary.color : TideTheme.ink.color
        label.numberOfLines = 0
        label.font = style == .title2 ? UIFontMetrics(forTextStyle:style).scaledFont(for:.face(ofSize:23,weight:.bold)) : .face(forTextStyle:style)
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = centered ? .center : .natural
        stack.addArrangedSubview(label)
        return label
    }
    @discardableResult private func row(_ title:String,_ icon:String,primary:Bool = false,danger:Bool = false,
                                       action:@escaping (LocalVaultController)->Void) -> UIButton {
        var c = primary ? UIButton.Configuration.tideGlass(primary:true) : .plain().typed
        c.image = UIImage(icon:icon)
        c.imagePadding = primary ? 12 : max(8,36 - (c.image?.size.width ?? 0))
        c.title = title
        c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .face(forTextStyle:primary ? .headline : .body)
            return out
        }
        c.baseForegroundColor = danger ? .systemRed : primary ? TideTheme.onAccent : TideTheme.ink.color
        if primary {
            c.baseBackgroundColor = TideTheme.controlAccent.color
            c.cornerStyle = .capsule
        }
        c.contentInsets = .init(top:10,leading:12,bottom:10,trailing:12)
        let b = PressFeedbackButton(configuration:c,primaryAction:UIAction { [weak self] _ in
            guard let self else { return }
            resetTimer()
            action(self)
        })
        if primary {
            b.tintColor = TideTheme.controlAccent.color
            b.configurationUpdateHandler = { button in
                guard let previous = button.configuration else { return }
                var next = UIButton.Configuration.tideGlass(primary:button.isEnabled)
                next.title = previous.title
                next.image = previous.image
                next.imagePadding = 10
                next.titleTextAttributesTransformer = previous.titleTextAttributesTransformer
                next.showsActivityIndicator = previous.showsActivityIndicator
                next.baseForegroundColor = button.isEnabled ? TideTheme.onAccent : TideTheme.secondary.color
                if button.isEnabled { next.baseBackgroundColor = TideTheme.controlAccent.color }
                button.configuration = next
            }
        }
        b.contentHorizontalAlignment = primary ? .center : .leading
        b.heightAnchor.constraint(greaterThanOrEqualToConstant:primary ? 48 : 44).isActive = true
        b.titleLabel?.numberOfLines = 0
        stack.addArrangedSubview(b)
        return b
    }

    /// One continuous optical surface, with hairlines aligned to the text.
    private func credentials(_ fields:[UITextField]) {
        let surface = UIVisualEffectView(effect:glassMaterial())
        surface.layer.cornerCurve = .continuous
        surface.layer.cornerRadius = 26
        surface.clipsToBounds = true
        if UIAccessibility.isReduceTransparencyEnabled { surface.backgroundColor = TideTheme.button.color }
        let group = UIStackView()
        group.axis = .vertical
        group.isLayoutMarginsRelativeArrangement = true
        group.directionalLayoutMargins = .init(top:2,leading:18,bottom:2,trailing:18)
        surface.contentView.install(group)
        group.pinEdges(to:surface.contentView)
        for (i,field) in fields.enumerated() {
            if i > 0 {
                let inset = UIView()
                inset.heightAnchor.constraint(equalToConstant:1/traitCollection.displayScale).isActive = true
                let divider = UIView()
                divider.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.18)
                inset.install(divider)
                NSLayoutConstraint.activate([
                    divider.leadingAnchor.constraint(equalTo:inset.leadingAnchor,constant:38),
                    divider.trailingAnchor.constraint(equalTo:inset.trailingAnchor),
                    divider.topAnchor.constraint(equalTo:inset.topAnchor),
                    divider.bottomAnchor.constraint(equalTo:inset.bottomAnchor)
                ])
                group.addArrangedSubview(inset)
            }
            let icon = field === password ? "lock" : field === confirm ? "checkmark.shield" : "number"
            let symbol = UIImageView(image:UIImage(icon:icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:18,weight:.medium)))
            symbol.contentMode = .center
            symbol.tintColor = TideTheme.reply.color
            symbol.widthAnchor.constraint(equalToConstant:24).isActive = true
            let pair = UIStackView(arrangedSubviews:[symbol,field])
            pair.spacing = 14
            pair.alignment = .center
            group.addArrangedSubview(pair)
            if field === confirm {
                group.addArrangedSubview(mismatch)
                group.setCustomSpacing(12,after:mismatch)
            }
        }
        stack.addArrangedSubview(surface)
        credentialsCard = surface
    }

    private func animateStackEntrance() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let items = stack.arrangedSubviews.filter { !$0.isHidden && !($0 is VaultDial) }
        for (idx, item) in items.enumerated() {
            item.alpha = 0
            item.transform = CGAffineTransform(translationX: 0, y: 12)
            let delay = Double(min(idx, 6)) * 0.028
            UIView.animate(
                withDuration: 0.36,
                delay: delay,
                usingSpringWithDamping: 0.86,
                initialSpringVelocity: 0.25,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                item.alpha = 1
                item.transform = .identity
            }
        }
    }

    private func render() {
        [password,confirm,pim,mismatch].forEach { $0.removeFromSuperview() }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        stack.isUserInteractionEnabled = true
        dialView = nil
        credentialsCard = nil
        previousPasswordCount = (password.text ?? "").count
        submitWasEnabled = false
        scroll.setContentOffset(.zero,animated:false)
        navigationItem.title = L10n.string("vault.local_vault.offline_vault", table: .vault)
        message.numberOfLines = 0
        message.font = .face(forTextStyle:.footnote)
        message.adjustsFontForContentSizeCategory = true
        message.textColor = .systemRed
        message.isHidden = true
        stack.addArrangedSubview(message)
        wash.isHidden = (store.mounted && !changing) || UIAccessibility.isReduceTransparencyEnabled
        if !store.mounted {
            let info = UIBarButtonItem(image:UIImage(icon:"info.circle"),primaryAction:UIAction { [weak self] _ in self?.details() })
            info.accessibilityLabel = L10n.string("accessibility.local_vault.format_and_limitations", table: .accessibility)
            navigationItem.rightBarButtonItem = info
        }
        if store.mounted && navigationItem.rightBarButtonItem?.accessibilityIdentifier != "localLock" {
            let button = UIBarButtonItem(image:UIImage(icon:"lock.fill"),primaryAction:UIAction { [weak self] _ in self?.lock() })
            button.accessibilityLabel = L10n.string("accessibility.local_vault.lock_and_unmount", table: .accessibility)
            button.accessibilityIdentifier = "localLock"
            navigationItem.rightBarButtonItem = button
        }
        if store.mounted && !changing { contents(); animateStackEntrance(); return }
        let dial = VaultDial()
        dialView = dial
        stack.addArrangedSubview(dial)
        let pimHint = veraMode ? L10n.string("vault.local_vault.pim_0_2048_default_0", table: .vault) : L10n.string("vault.local_vault.pim_1_10_default_1", table: .vault)
        pim.attributedPlaceholder = NSAttributedString(string:pimHint,attributes:[.foregroundColor:TideTheme.secondary.color])
        pim.accessibilityLabel = pimHint
        if veraMode {
            line(L10n.string("vault.local_vault.open_veracrypt_volume", table: .vault),.title2,centered:true).accessibilityTraits = .header
            line(L10n.string("vault.local_vault.read_only_pbkdf2_sha512_fat12", table: .vault),centered:true)
            row(veraURL?.lastPathComponent ?? L10n.string("vault.local_vault.choose_a_container_hc", table: .vault),"doc.badge.plus") { $0.pick(.vera) }
            credentials([password,pim])
            line(L10n.string("vault.local_vault.password_only_up_to_128", table: .vault),.footnote)
            submit = row(L10n.string("vault.local_vault.mount_read_only", table: .vault),"lock.open",primary:true) { $0.authenticate() }
            submit?.accessibilityIdentifier = "localSubmit"
            validateForm()
            row(L10n.string("vault.local_vault.cancel", table: .vault),"xmark") { $0.clearInputs(); $0.render() }.accessibilityIdentifier = "cancelVolume"
            return
        }
        let creating = !store.exists && importing == nil
        let title = changing ? L10n.string("vault.local_vault.change_password", table: .vault) : restoring != nil ? L10n.string("vault.local_vault.restore_header", table: .vault) :
            importing != nil ? L10n.string("vault.local_vault.import_vault", table: .vault) : creating ? L10n.string("vault.local_vault.create_a_vault", table: .vault) : L10n.string("vault.local_vault.unlock_vault", table: .vault)
        let heading = line(title,.title2,centered:true)
        heading.font = UIFontMetrics(forTextStyle:.title1).scaledFont(for:.face(ofSize:28,weight:.bold))
        heading.accessibilityTraits = .header
        stack.setCustomSpacing(6,after:heading)
        let explanation = changing ? L10n.string("vault.local_vault.a_new_key_replaces_the", table: .vault) :
            creating ? L10n.string("vault.local_vault.use_at_least_16_characters", table: .vault) :
            L10n.string("vault.local_vault.use_the_same_password_pim", table: .vault)
        let note = line(explanation,centered:true)
        stack.setCustomSpacing(22,after:note)
        var fields = [password]
        if creating || changing { fields.append(confirm) }
        if expanded { fields.append(pim) }
        credentials(fields)
        if expanded {
            row(digest == nil ? L10n.string("vault.local_vault.choose_a_keyfile", table: .vault) : L10n.string("vault.local_vault.remove_keyfile", table: .vault),digest == nil ? "key" : "key.fill") { owner in
                if owner.digest != nil { owner.digest?.wipeVaultBytes(); owner.digest = nil; owner.render() }
                else { owner.pick(.keyfile) }
            }
            let hint = line(L10n.string("vault.local_vault.each_pim_step_adds_3", table: .vault),.footnote)
            stack.setCustomSpacing(20,after:hint)
        } else {
            row(L10n.string("vault.local_vault.pim_and_keyfile", table: .vault),"slider.horizontal.3") { owner in
                owner.expanded = true
                owner.render()
                if !UIAccessibility.isReduceMotionEnabled {
                    let fade = CATransition()
                    fade.type = .fade
                    fade.duration = 0.2
                    owner.stack.layer.add(fade,forKey:"vault.options")
                }
                UIAccessibility.post(notification:.layoutChanged,argument:owner.pim)
            }.accessibilityIdentifier = "localAdvanced"
        }
        if !creating && !changing && restoring == nil && importing == nil {
            let check = row(L10n.string("vault.local_vault.read_only_mount", table: .vault),readOnly ? "checkmark.square.fill" : "square") { $0.readOnly.toggle(); $0.render() }
            if readOnly { check.accessibilityTraits.insert(.selected) }
        }
        submit = row(title,creating ? "lock.fill" : "lock.open",primary:true) { $0.authenticate() }
        if let submit { stack.setCustomSpacing(22,after:submit) }
        submit?.accessibilityIdentifier = "localSubmit"
        validateForm()
        if changing || restoring != nil || importing != nil {
            row(L10n.string("vault.local_vault.cancel", table: .vault),"xmark") { $0.clearInputs(); $0.render() }
        } else if creating {
            row(L10n.string("vault.local_vault.import_encrypted_vault", table: .vault),"square.and.arrow.down") { $0.pick(.container) }
        } else {
            if store.enrolled { row(L10n.string("vault.local_vault.use_biometrics", table: .vault),"faceid") { $0.authenticate(device:true) } }
            row(L10n.string("vault.local_vault.restore_header", table: .vault),"arrow.counterclockwise") { $0.pick(.header) }
        }
        if !changing && restoring == nil && importing == nil {
            row(L10n.string("vault.local_vault.open_veracrypt_volume", table: .vault),"externaldrive") {
                $0.clearInputs()
                $0.veraMode = true
                $0.render()
            }.accessibilityIdentifier = "openVeraVolume"
        }
        animateStackEntrance()
    }

    private func details() {
        ActionPalette(L10n.string("vault.local_vault.veloxity_vlv1", table: .vault),detail:L10n.string("vault.local_vault.one_local_container_32_mib", table: .vault)).show(in:self)
    }

    private var factor:Int { pim.text?.isEmpty != false ? (veraMode ? 0 : 1) : Int(pim.text ?? "") ?? -1 }
    @objc private func validateForm() {
        let value = password.text ?? ""
        let charDelta = value.count - previousPasswordCount
        previousPasswordCount = value.count
        if veraMode {
            let enabled = veraURL != nil && (1...128).contains(value.utf8.count) && (0...2048).contains(factor)
            submit?.isEnabled = enabled
            dialView?.updateProgress(min(1, CGFloat(value.count) / 16.0), ready: enabled, delta: charDelta)
            submitWasEnabled = enabled
            return
        }
        let repeated = confirm.text ?? ""
        let matches = confirm.superview == nil || value.utf8.elementsEqual(repeated.utf8)
        let showMismatch = !matches && !repeated.isEmpty &&
            (!confirm.isFirstResponder || !value.utf8.starts(with:repeated.utf8))
        let changed = mismatch.isHidden == showMismatch
        mismatch.isHidden = !showMismatch
        confirm.accessibilityHint = showMismatch ? mismatch.text : nil
        let enabled = (16...1024).contains(value.utf8.count) && value.count >= 16 &&
            matches && (1...10).contains(factor)
        submit?.isEnabled = enabled
        dialView?.updateProgress(min(1, CGFloat(value.count) / 16.0), ready: enabled, delta: charDelta)
        if enabled && !submitWasEnabled, let submit, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.62, initialSpringVelocity: 0.7, options: [.allowUserInteraction]) {
                submit.transform = CGAffineTransform(scaleX: 1.03, y: 1.03)
            } completion: { _ in
                UIView.animate(withDuration: 0.24, delay: 0, options: [.allowUserInteraction, .curveEaseOut]) {
                    submit.transform = .identity
                }
            }
        }
        submitWasEnabled = enabled
        guard changed,showMismatch else { return }
        view.layoutIfNeeded()
        scroll.scrollRectToVisible(mismatch.convert(mismatch.bounds,to:scroll).insetBy(dx:0,dy:-12),
                                   animated:!UIAccessibility.isReduceMotionEnabled)
        UIAccessibility.post(notification:.announcement,argument:mismatch.text)
    }

    private func authenticate(device:Bool = false) {
        let ticket = epoch
        let secret = password.text ?? "", factor = self.factor, file = digest
        let writing = changing || (!store.exists && importing == nil)
        let restore = restoring, imported = importing, mode = readOnly
        view.endEditing(true)
        password.text = nil
        confirm.text = nil
        submit?.configuration?.showsActivityIndicator = true
        stack.isUserInteractionEnabled = false
        message.isHidden = true
        Task {
            do {
                guard ticket == epoch else { return }
                if veraMode {
                    guard let url = veraURL else { throw LocalVault.Issue.invalid }
                    let task = Task.detached(priority:.userInitiated) {
                        try Task.checkCancellation()
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        var entries = try VeraVolume.read(url:url,password:secret,pim:factor)
                        if Task.isCancelled {
                            for i in entries.indices { entries[i].bytes.wipeVaultBytes() }
                            throw CancellationError()
                        }
                        return entries
                    }
                    volumeTask = task
                    defer { if ticket == epoch { volumeTask = nil } }
                    let entries = try await task.value
                    guard ticket == epoch else { return }
                    try store.mountExternal(entries)
                } else if device {
                    let context = LAContext()
                    context.localizedReason = L10n.string("vault.local_vault.unlock_your_offline_vault", table: .vault)
                    auth = context
                    defer { context.invalidate(); auth = nil }
                    let blob = try LocalVault.read(store.biometric,limit:1024)
                    let key = try await Task.detached { try LocalVault.deviceKey(blob:blob,context:context) }.value
                    guard ticket == epoch else { return }
                    try store.mountDevice(key,readOnly:mode)
                } else {
                    let salt:Data
                    if writing { salt = try VaultFormat.random(16) }
                    else {
                        let header = try restore ?? Data((imported ?? LocalVault.read(store.file)).prefix(LocalVault.headerLength))
                        salt = try LocalVault.salt(header)
                    }
                    let key = try await Task.detached(priority:.userInitiated) {
                        try LocalVault.derive(secret,pim:factor,keyfile:file,salt:salt)
                    }.value
                    guard ticket == epoch else { return }
                    if writing { try store.setPassword(wrapping:key,salt:salt) }
                    else { try store.mount(wrapping:key,readOnly:mode,restore:restore,importing:imported) }
                }
                clearInputs()
                resetTimer()
                render()
            } catch {
                guard ticket == epoch else { return }
                render()
                showError(error)
            }
        }
    }

    private func showError(_ error:Error) {
        if let card = credentialsCard, !UIAccessibility.isReduceMotionEnabled {
            let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
            shake.values = [-9, 9, -6, 6, -3, 0]
            shake.duration = 0.36
            shake.timingFunction = CAMediaTimingFunction(name: .easeOut)
            card.layer.add(shake, forKey: "vault.errorShake")
        }
        if veraMode {
            message.text = L10n.string("vault.local_vault.check_the_volume_format_password", table: .vault)
        } else {
            switch error {
            case LocalVault.Issue.unavailable: message.text = L10n.string("vault.local_vault.device_protection_unavailable_try_your", table: .vault)
            case LocalVault.Issue.tooLarge: message.text = L10n.string("vault.local_vault.this_file_exceeds_the_remaining", table: .vault)
            case is CocoaError: message.text = L10n.string("vault.local_vault.can_t_access_this_file", table: .vault)
            case LocalVault.Issue.stale: message.text = L10n.string("vault.local_vault.the_vault_changed_lock_it", table: .vault)
            default: message.text = L10n.string("vault.local_vault.check_the_password_pim_keyfile", table: .vault)
            }
        }
        message.textColor = .systemRed
        message.isHidden = false
        scroll.setContentOffset(.zero,animated:true)
        UIAccessibility.post(notification:.announcement,argument:message.text)
    }

    private func contents() {
        if let selected,store.items.indices.contains(selected) {
            let item = store.items[selected]
            row(L10n.string("vault.local_vault.all_files", table: .vault),"chevron.left") { $0.selected = nil; $0.render() }
            line(item.name,.title2).accessibilityTraits = .header
            line(ByteCountFormatter.string(fromByteCount:Int64(item.bytes.count),countStyle:.file))
            if item.bytes.count <= 64*1024, let value = String(data:item.bytes,encoding:.utf8) {
                line(value,.body)
            } else if ["png","jpg","jpeg","heic"].contains((item.name as NSString).pathExtension.lowercased()),
                      let source = CGImageSourceCreateWithData(item.bytes as CFData,nil),
                      let thumb = CGImageSourceCreateThumbnailAtIndex(source,0,[
                        kCGImageSourceCreateThumbnailFromImageAlways:true,
                        kCGImageSourceCreateThumbnailWithTransform:true,
                        kCGImageSourceThumbnailMaxPixelSize:1024] as CFDictionary) {
                let image = UIImageView(image:UIImage(cgImage:thumb))
                image.contentMode = .scaleAspectFit
                image.heightAnchor.constraint(equalToConstant:260).isActive = true
                stack.addArrangedSubview(image)
            }
            row(L10n.string("vault.local_vault.export_decrypted_copy", table: .vault),"square.and.arrow.up") { owner in
                owner.ask(L10n.string("vault.local_vault.export_readable_copy", table: .vault),
                          L10n.string("vault.local_vault.export_readable_copy_detail", table: .vault),
                          L10n.string("vault.local_vault.choose_folder", table: .vault)) { $0.pick(.export(selected)) }
            }
            if !store.readOnly {
                row(L10n.string("vault.local_vault.delete_file", table: .vault),"trash",danger:true) { owner in
                    owner.ask(L10n.string("vault.local_vault.delete_this_file", table: .vault),item.name,L10n.string("vault.local_vault.delete_permanently", table: .vault),destructive:true) {
                        try $0.store.remove(selected)
                        $0.selected = nil
                        $0.render()
                    }
                }
            }
            return
        }
        line(store.readOnly ? L10n.string("vault.local_vault.read_only", table: .vault) : L10n.string("vault.local_vault.private_files", table: .vault),.title2).accessibilityTraits = .header
        let bytes = Int64(store.items.reduce(0) { $0 + $1.bytes.count })
        line(ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file) + L10n.string("vault.local_vault.locks_after_2_minutes_or", table: .vault))
        if !store.readOnly {
            row(L10n.string("vault.local_vault.import_file", table: .vault),"square.and.arrow.down",primary:true) { $0.pick(.add) }
            row(L10n.string("vault.local_vault.new_private_note", table: .vault),"square.and.pencil") { $0.newNote() }
        }
        if store.items.isEmpty && !store.external {
            stack.addArrangedSubview(InkNote(.page,L10n.string("vault.library.no_files_yet", table: .vault),L10n.string("vault.local_vault.imported_originals_stay_in_their", table: .vault)))
        }
        for (index,item) in store.items.enumerated() {
            row(item.name,"doc") { $0.selected = index; $0.render() }
        }
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(26,after:last) }
        if store.external {
            if store.items.isEmpty { stack.addArrangedSubview(InkNote(.page,L10n.string("vault.local_vault.no_files_found", table: .vault))) }
            line(L10n.string("vault.local_vault.veracrypt_read_only_lock_to", table: .vault),.footnote)
            return
        }
        line(L10n.string("vault.local_vault.security_and_backups", table: .vault),.headline).accessibilityTraits = .header
        row(L10n.string("vault.local_vault.back_up_encrypted_vault", table: .vault),"externaldrive") { $0.pick(.backup(false)) }
        row(L10n.string("vault.local_vault.back_up_header_only", table: .vault),"key") { $0.pick(.backup(true)) }
        if !store.readOnly {
            row(L10n.string("vault.local_vault.change_password_and_keyfile", table: .vault),"lock.rotation") { $0.changing = true; $0.render() }
            if store.enrolled {
                row(L10n.string("vault.local_vault.disable_biometric_unlock", table: .vault),"faceid") { owner in
                    do { try owner.store.disableBiometrics(); owner.render() } catch { owner.showError(error) }
                }
            } else if SecureEnclave.isAvailable {
                row(L10n.string("vault.local_vault.enable_biometric_unlock", table: .vault),"faceid") { owner in
                    owner.ask(L10n.string("vault.local_vault.enable_biometric_unlock_confirm", table: .vault),
                              L10n.string("vault.local_vault.enable_biometric_unlock_detail", table: .vault),
                              L10n.string("vault.local_vault.enable", table: .vault)) { try $0.store.enableBiometrics(); $0.render() }
                }
            }
        }
        line(L10n.string("vault.local_vault.a_header_backup_repairs_the", table: .vault),.footnote)
    }

    private func ask(_ title:String,_ detail:String,_ action:String,destructive:Bool = false,perform:@escaping (LocalVaultController)throws -> Void) {
        let ticket = epoch
        ActionPalette(title,detail:detail).show(in:self,submit:action,destructive:destructive) { [weak self] _ in
            guard let self, ticket == epoch,store.mounted else { return }
            do { try perform(self) } catch { showError(error) }
        }
    }

    private func newNote() {
        let ticket = epoch
        let note = ActionPalette(L10n.string("vault.local_vault.private_note", table: .vault))
        let name = note.field(L10n.string("vault.local_vault.name", table: .vault),secure:true)
        name.textContentType = .oneTimeCode
        let body = note.field(L10n.string("vault.local_vault.note", table: .vault),secure:true)
        name.spellCheckingType = .no
        body.textContentType = .oneTimeCode
        note.canSubmit = { !$0[0].isEmpty && !$0[0].contains("/") && !$0[1].isEmpty }
        note.show(in:self,submit:L10n.string("vault.local_vault.save_note", table: .vault)) { [weak self] values in
            name.text = nil
            body.text = nil
            guard let self, ticket == epoch,store.mounted else { return }
            do {
                try store.add(.init(name:values[0]+".txt",bytes:Data(values[1].utf8)))
                render()
            } catch { showError(error) }
        }
    }

    private func pick(_ kind:Pick) {
        picker = kind
        let type:UTType
        switch kind {
        case .export,.backup: type = .folder
        default: type = .data
        }
        let panel = UIDocumentPickerViewController(forOpeningContentTypes:[type],asCopy:false)
        panel.delegate = self
        present(panel,animated:true)
    }

    func documentPickerWasCancelled(_ controller:UIDocumentPickerViewController) { picker = nil }

    func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]) {
        guard let kind = picker,let url = urls.first else { return }
        picker = nil
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            switch kind {
            case .vera: veraURL = url
            case .header: restoring = try LocalVault.read(url,limit:LocalVault.headerLength)
            case .container: importing = try LocalVault.read(url)
            case .keyfile:
                var data = try LocalVault.read(url,limit:LocalVault.capacity)
                defer { data.wipeVaultBytes() }
                guard !data.isEmpty else { throw LocalVault.Issue.invalid }
                digest = Data(SHA512.hash(data:data))
            case .add:
                try store.add(.init(name:url.lastPathComponent,bytes:LocalVault.read(url,limit:LocalVault.capacity)))
            case let .export(i):
                guard store.items.indices.contains(i) else { throw LocalVault.Issue.invalid }
                let item = store.items[i]
                try item.bytes.write(to:item.exportURL(in:url),options:[.withoutOverwriting,.completeFileProtection])
            case let .backup(headerOnly):
                let name = "Vault-" + UUID().uuidString.prefix(8) + (headerOnly ? ".vlh" : ".vlv")
                try store.backup(headerOnly:headerOnly).write(to:url.appendingPathComponent(name),options:[.withoutOverwriting,.completeFileProtection])
            }
            render()
            switch kind {
            case .backup,.export:
                message.textColor = TideTheme.reply.color
                message.text = L10n.string("vault.local_vault.saved_in", table: .vault) + url.lastPathComponent
                message.isHidden = false
                UIAccessibility.post(notification:.announcement,argument:message.text)
            default: break
            }
        } catch { showError(error) }
    }
}
