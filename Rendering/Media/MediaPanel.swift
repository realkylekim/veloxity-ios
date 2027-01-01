import UIKit
import AVFoundation
import AVKit
import PhotosUI
import UniformTypeIdentifiers

/// The camera and the photo picker, inside the container that opened them.
/// The attachment menu's glass grows into this panel and Back folds it again.
/// Photos come from the system's out-of-process picker: the app never asks for
/// the library and only receives what the person chose.
final class MediaPanel: UIViewController {
    nonisolated static let fileLimit = 8 * 1024 * 1024
    enum Mode { case camera, photos }

    /// The menu this panel grows out of.
    struct Origin {
        /// In window coordinates, read again when the panel folds back.
        let frame: () -> CGRect?
        let radius: CGFloat
        /// Hides the menu while the panel stands in for it.
        let cover: (Bool) -> Void
    }
    private var origin: Origin?
    private var folded = true
    private var startFrame: CGRect?
    private var targetFrame = CGRect.zero
    private var targetRadius: CGFloat = 0
    /// Laid out at full size from the start, so nothing reflows mid-morph.
    private let content = UIView()
    /// Runs once after the panel has gone, whatever closed it.
    var onClose: (() -> Void)?
    weak var effortHost:EffortCameraHost?
    private var hardwareShutter:AVCaptureEventInteraction?
    private var cameraAccess:Task<Void,Never>?
    private var minimizedControls:[UIView] = []
    private let mode: Mode
    private let limit: Int
    private let back: (() -> Void)?
    private let receive: ([DraftFile]) -> Void
    private let panel = UIView()
    private var picker: PHPickerViewController?
    private var chosen: [PHPickerResult] = []
    private var transfer: PhotoImport?
    private var camera: CameraEngine?
    private var preview: AVCaptureVideoPreviewLayer?
    private var scanning = false
    private var flashOn = false
    private let spinner = UIActivityIndicatorView(style:.large)
    private let notice = UILabel()
    private let backButton = PressFeedbackButton(type:.custom)
    private let outside = UIButton(type:.custom)
    private let controlsToggle = PressFeedbackButton(type:.custom)
    private var controlsExpanded = false
    private var cameraControls:[UIButton] { [flip,flash,scan] }
    private let expand = PressFeedbackButton(type:.custom)
    private let add = PressFeedbackButton(type:.custom)
    private let settings = PressFeedbackButton(type:.custom)
    private let flip = PressFeedbackButton(type:.custom)
    private let scan = PressFeedbackButton(type:.custom)
    private let flash = PressFeedbackButton(type:.custom)
    private let shutter = PressFeedbackButton(type:.custom)
    private var leaving = false

    init(_ mode:Mode, limit:Int, back:(()->Void)?, receive:@escaping ([DraftFile])->Void) {
        self.mode = mode
        self.limit = limit
        self.back = back
        self.receive = receive
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityViewIsModal = true
        outside.frame = view.bounds
        outside.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        outside.isAccessibilityElement = true
        outside.accessibilityLabel = L10n.string("accessibility.message_actions.cancel", table: .accessibility)
        outside.accessibilityIdentifier = mode == .camera ? "DismissButton":"Cancel"
        outside.addTarget(self,action:#selector(cancel),for:.touchUpInside)
        view.addSubview(outside)
        panel.overrideUserInterfaceStyle = .dark
        panel.clipsToBounds = true
        panel.layer.cornerCurve = .continuous
        panel.backgroundColor = UIColor(white:0.085,alpha:1)
        view.addSubview(panel)
        panel.addSubview(content)
        if mode == .photos {
            installPicker()
            button(expand,"allPhotos",nil,L10n.string("vault.media_panel.all_photos", table: .vault),#selector(openFullPicker))
            button(add,"addMedia",nil,L10n.string("vault.media_panel.add", table: .vault),#selector(importSelection),primary:true)
            add.isHidden = true
        } else {
            button(flip,"switchCamera","arrow.triangle.2.circlepath",L10n.string("vault.media_panel.switch_camera", table: .vault),#selector(switchLens))
            button(flash,"flash","bolt.slash.fill",L10n.string("vault.media_panel.flash", table: .vault),#selector(toggleFlash))
            button(scan,"scanText","text.viewfinder",L10n.string("vault.media_panel.scan_text", table: .vault),#selector(toggleScan))
            button(shutter,"PhotoCapture",nil,L10n.string("vault.media_panel.take_photo", table: .vault),#selector(capture))
            // Keep the full hit area, without the glass bezel or a second ring.
            shutter.configuration = .plain()
            shutter.backgroundColor = .clear
            let disk = UIView(frame:CGRect(x:7,y:7,width:52,height:52))
            disk.isUserInteractionEnabled = false
            disk.backgroundColor = .white
            disk.layer.cornerRadius = 26
            shutter.addSubview(disk)
            setCameraReady(false)
        }
        button(backButton,"mediaBack",back == nil ? "xmark":"chevron.backward",back == nil ? L10n.string("vault.media_panel.close", table: .vault):L10n.string("vault.depth_album.back", table: .vault),#selector(goBack))
        if mode == .camera {
            button(controlsToggle,"cameraTools","plus",controlsLabel,#selector(toggleControls))
            for control in cameraControls {
                control.alpha = 0
                control.isUserInteractionEnabled = false
                control.accessibilityElementsHidden = true
                control.isAccessibilityElement = false
            }
        }
        button(settings,"mediaSettings","gearshape",L10n.string("vault.media_panel.settings", table: .vault),#selector(openSettings))
        settings.configuration?.title = L10n.string("vault.media_panel.settings", table: .vault)
        settings.isHidden = true
        notice.font = UIFontMetrics.default.scaledFont(for:.face(ofSize:17,weight:.medium),maximumPointSize:24)
        notice.textColor = .white
        notice.numberOfLines = 0
        notice.textAlignment = .center
        notice.adjustsFontForContentSizeCategory = true
        content.addSubview(notice)
        content.addSubview(spinner)
        NotificationCenter.default.addObserver(self,selector:#selector(refresh),name:UIApplication.didBecomeActiveNotification,object:nil)
        refresh()
    }

    private func button(_ button:UIButton,_ id:String,_ icon:String?,_ title:String,_ action:Selector,primary:Bool = false) {
        var config = UIButton.Configuration.tideGlass(primary:primary)
        config.cornerStyle = .capsule
        config.baseBackgroundColor = primary ? TideTheme.controlAccent.color : .black.withAlphaComponent(0.55)
        config.baseForegroundColor = primary ? TideTheme.onAccent : .white
        if primary {
            config.imagePlacement = .trailing
            config.imageColorTransformer = UIConfigurationColorTransformer { _ in TideTheme.onAccent }
            button.tintColor = TideTheme.controlAccent.color
        }
        config.contentInsets = .zero
        config.imagePadding = 6
        if let icon {
            config.image = UIImage(icon:icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.medium))
        } else { config.title = title }
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { input in
            var output = input
            output.font = UIFontMetrics.default.scaledFont(for:.face(ofSize:17,weight:.semibold),maximumPointSize:21)
            return output
        }
        button.configuration = config
        button.accessibilityIdentifier = id
        button.accessibilityLabel = title
        button.addTarget(self,action:action,for:.touchUpInside)
        content.addSubview(button)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let bottom = view.bounds.height - max(12,view.safeAreaInsets.bottom * 0.48)
        let room = bottom - safe.minY - 8
        let landscape = safe.width > room
        let width = min(max(0,safe.width-24),560,landscape ? room*4/3:room)
        let edge:CGFloat = min(22,width*0.06)
        let bottomInset = mode == .photos ? max(edge,bottom-safe.maxY) : edge
        let height = landscape ? room : min(room,width*4/3)
        var controlHeight:CGFloat = 44
        if mode == .photos {
            let lineHeight = UIFont.face(forTextStyle:.body,compatibleWith:traitCollection).lineHeight
            controlHeight = max(44,min(58,ceil(lineHeight)+20))
        }
        targetFrame = CGRect(x:safe.midX-width/2,y:bottom-height,width:width,height:height)
        targetRadius = min(50,width*0.135)
        content.bounds.size = targetFrame.size
        shape()
        // The accessible cancel target must never overlap a photo thumbnail.
        outside.accessibilityFrame = UIAccessibility.convertToScreenCoordinates(CGRect(x:0,y:0,width:view.bounds.width,height:bottom-height),in:view)
        let y = height-bottomInset-controlHeight
        backButton.frame = CGRect(x:edge,y:y+(controlHeight-44)/2,width:44,height:44)
        if mode == .camera {
            controlsToggle.frame = CGRect(x:width-edge-44,y:y,width:44,height:44)
            preview?.frame = content.bounds
            let step = min(60,(y-edge)/3)
            for (i,b) in cameraControls.enumerated() {
                b.bounds.size = controlsToggle.bounds.size
                b.center = CGPoint(x:controlsToggle.center.x,y:controlsToggle.center.y-step*CGFloat(i+1))
                if !controlsExpanded && b.alpha == 0 && !UIAccessibility.isReduceMotionEnabled {
                    b.transform = CGAffineTransform(translationX: 0, y: step * CGFloat(i+1) * 0.52).scaledBy(x: 0.45, y: 0.45)
                }
            }
            shutter.frame = CGRect(x:width/2-33,y:y-11,width:66,height:66)
            updateRotation()
        } else {
            picker?.view.frame = content.bounds
            // The last row can scroll clear of the buttons floating over it.
            let clear = bottomInset+controlHeight+edge
            if picker?.additionalSafeAreaInsets.bottom != clear { picker?.additionalSafeAreaInsets.bottom = clear }
            let available = max(0,width-2*edge-54)
            let primaryWidth = min(max(84,add.intrinsicContentSize.width+28),max(44,(available-10)*0.5))
            let cap = max(0,available-(add.isHidden ? 0:primaryWidth+10))
            let w = min(cap,max(112,expand.intrinsicContentSize.width+36))
            expand.frame = CGRect(x:width-edge-w,y:y,width:w,height:controlHeight)
            add.frame = CGRect(x:edge+54,y:y,width:primaryWidth,height:controlHeight)
            for button in [expand,add] {
                button.titleLabel?.adjustsFontSizeToFitWidth = true
                button.titleLabel?.minimumScaleFactor = 0.72
            }
        }
        spinner.center = CGPoint(x:width/2,y:height/2)
        let mid = (height-62)/2
        let messageY = mode == .camera && settings.isHidden ? height / 2 - 54 : mid - 81
        notice.frame = CGRect(x:60,y:scanning ? 10:messageY,width:width-120,height:scanning ? 64:108)
        settings.frame = CGRect(x:(width-146)/2,y:mid+24,width:146,height:44)
    }

    private var controlsLabel:String {
        controlsExpanded ? L10n.string("vault.media_panel.hide_camera_controls", table: .vault) : L10n.string("vault.media_panel.show_camera_controls", table: .vault)
    }

    @objc private func toggleControls() {
        controlsExpanded.toggle()
        controlsToggle.accessibilityLabel = controlsLabel
        let reveal = controlsExpanded
        let reduced = UIAccessibility.isReduceMotionEnabled
        let options:UIView.AnimationOptions = [.beginFromCurrentState,.allowUserInteraction]
        UIView.animate(withDuration:reduced ? 0 : 0.28,delay:0,usingSpringWithDamping:0.83,
                       initialSpringVelocity:0,options:options) {
            self.controlsToggle.imageView?.transform = reveal ? CGAffineTransform(rotationAngle:.pi/4) : .identity
        }
        for (index,button) in cameraControls.enumerated() {
            button.isUserInteractionEnabled = reveal
            button.accessibilityElementsHidden = !reveal
            button.isAccessibilityElement = reveal
            let order = reveal ? index : cameraControls.count-1-index
            let distance = (controlsToggle.center.y-button.center.y)*0.52
            let folded = CGAffineTransform(translationX:0,y:distance).scaledBy(x:0.45,y:0.45)
            UIView.animate(withDuration:reduced ? 0.14 : reveal ? 0.36 : 0.22,
                           delay:reduced ? 0 : Double(order)*0.027,
                           usingSpringWithDamping:reveal ? 0.83 : 1,initialSpringVelocity:0,options:options) {
                button.alpha = reveal ? 1 : 0
                button.transform = reveal || reduced ? .identity : folded
            }
        }
    }

    @objc private func goBack() { finish(then:back) }
    @objc private func cancel() { finish() }
    override func accessibilityPerformEscape() -> Bool { cancel(); return true }
    private func finish(then:(()->Void)? = nil) {
        guard !leaving else { return }
        leaving = true
        cameraAccess?.cancel()
        hardwareShutter?.isEnabled = false
        transfer?.cancel()
        let returning = then != nil
        fold(intoMenu:returning) { [camera] in
            camera?.stop()
            then?()
            if !returning { self.onClose?() }
            self.onClose = nil
        }
    }
    private func deliver(_ files:[DraftFile]) {
        TouchFeedback.shared.play(.confirm)
        guard !leaving else { return }
        let done = onClose
        onClose = { [receive] in done?(); receive(files) }
        finish()
    }
    @objc private func openSettings() {
        if let url = URL(string:UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
    @objc private func refresh() {
        guard !leaving else { return }
        if mode == .camera { startCamera(); return }
    }

    private func configuration(_ inline:Bool) -> PHPickerConfiguration {
        // Naming the library yields stable identifiers for the selection.
        // It does not request, or need, permission to read that library.
        var setup = PHPickerConfiguration(photoLibrary:.shared())
        setup.filter = .any(of:[.images,.videos])
        setup.selectionLimit = limit
        setup.preferredAssetRepresentationMode = .current
        setup.preselectedAssetIdentifiers = chosen.compactMap(\.assetIdentifier)
        if inline {
            setup.selection = limit == 1 ? .continuous : .continuousAndOrdered
            setup.disabledCapabilities = [.search,.collectionNavigation,.selectionActions,.stagingArea]
            setup.edgesWithoutContentMargins = .all
        } else { setup.selection = limit == 1 ? .default : .ordered }
        return setup
    }

    private func installPicker() {
        if let picker {
            picker.willMove(toParent:nil)
            picker.view.removeFromSuperview()
            picker.removeFromParent()
        }
        let inline = PHPickerViewController(configuration:configuration(true))
        inline.delegate = self
        picker = inline
        addChild(inline)
        content.insertSubview(inline.view,at:0)
        inline.didMove(toParent:self)
        view.setNeedsLayout()
    }

    @objc private func openFullPicker() {
        guard transfer == nil, presentedViewController == nil else { return }
        TouchFeedback.shared.play(.expand)
        let full = PHPickerViewController(configuration:configuration(false))
        full.overrideUserInterfaceStyle = .dark
        full.delegate = self
        present(full,animated:true)
    }

    private func updateSelection(animated:Bool = false) {
        let count = chosen.count
        let appearing = add.isHidden && count > 0
        add.isHidden = count == 0
        if count > 0 {
            let font = UIFontMetrics(forTextStyle:.headline).scaledFont(for:.face(ofSize:19,weight:.medium),maximumPointSize:23)
            add.configuration?.image = UIImage(icon:"\(count).circle.fill",withConfiguration:UIImage.SymbolConfiguration(font:font))
            add.accessibilityValue = count.formatted()
        }
        view.setNeedsLayout()
        if animated && appearing {
            view.layoutIfNeeded()
            add.transform = CGAffineTransform(scaleX:0.8,y:0.8)
            UIView.animate(withDuration:0.28,delay:0,usingSpringWithDamping:0.84,initialSpringVelocity:0,
                           options:[.allowUserInteraction,.beginFromCurrentState]) { self.add.transform = .identity }
        }
    }
    private func cancelTransfer() {
        let previous = transfer
        transfer = nil
        previous?.cancel()
        spinner.stopAnimating()
        picker?.view.isUserInteractionEnabled = true
        add.isEnabled = true
    }
    @objc private func importSelection() {
        guard transfer == nil, !chosen.isEmpty else { return }
        spinner.startAnimating()
        picker?.view.isUserInteractionEnabled = false
        add.isEnabled = false
        let active = PhotoImport()
        transfer = active
        active.read(chosen[...]) { [weak self,weak active] files,message in
            guard let self,!leaving,let active,transfer === active else { return }
            transfer = nil
            spinner.stopAnimating()
            picker?.view.isUserInteractionEnabled = true
            add.isEnabled = true
            if let message { report(message) } else { deliver(files) }
        }
    }
    private func report(_ message:String) { ActionPalette(message).show(in:self,submit:"OK") { _ in } }

    private func startCamera() {
        guard AVCaptureDevice.default(for:.video) != nil else {
            notice.text = L10n.string("vault.media_panel.camera_unavailable", table: .vault)
            return
        }
        let status = AVCaptureDevice.authorizationStatus(for:.video)
        if status == .notDetermined {
            AVCaptureDevice.requestAccess(for:.video) { [weak self] _ in
                DispatchQueue.main.async { self?.refresh() }
            }
            return
        }
        guard status == .authorized else {
            cameraAccess?.cancel()
            hardwareShutter?.isEnabled = false
            camera?.stop()
            camera = nil
            preview?.removeFromSuperlayer()
            setCameraReady(false)
            notice.text = L10n.string("vault.media_panel.camera_access_is_off", table: .vault)
            settings.isHidden = status != .denied
            return
        }
        guard camera == nil else { return }
        settings.isHidden = true
        notice.text = nil
        let engine = CameraEngine()
        camera = engine
        configureCameraControl(engine)
        let layer = AVCaptureVideoPreviewLayer(session:engine.session)
        layer.videoGravity = .resizeAspectFill
        content.layer.insertSublayer(layer,at:0)
        preview = layer
        layer.frame = content.bounds
        configureLens(.back)
    }
    // Camera Control is scoped to this authorized, user-initiated capture session.
    // Its light press and slide present the native indexed control. Full press
    // remains the shutter, including when the app is scanning text.
    private func configureCameraControl(_ engine:CameraEngine) {
        if let hardwareShutter { view.removeInteraction(hardwareShutter) }
        let interaction = AVCaptureEventInteraction { [weak self] event in
            guard event.phase == .ended, let self, !leaving, shutter.isEnabled else { return }
            capture()
        }
        view.addInteraction(interaction)
        hardwareShutter = interaction
        guard engine.session.supportsControls, let effortHost else { return }
        cameraAccess = Task { [weak self,weak engine,weak effortHost] in
            let paid:Bool
            if let workspace = effortHost as? NativeWorkspace { paid = workspace.canUsePaidEffort }
            else if let user = try? await ChatAPI().json("auth/me") { paid = NativeWorkspace.hasPaidEffort(user) }
            else { paid = false }
            guard !Task.isCancelled, let self,let effortHost,let engine,!leaving,camera === engine else { return }
            let (current,work) = effortHost.cameraEffort
            let levels = EffortPanel.options(work:work).filter { paid || !EffortPanel.isPaid($0) }
            let control = AVCaptureIndexPicker(L10n.string("vault.media_panel.effort", table: .vault),symbolName:"waveform",
                    localizedIndexTitles:levels.map { EffortPanel.name($0,work:work) })
            engine.install(control,index:levels.firstIndex(of:current) ?? 0) { [weak self,weak effortHost] index in
                guard self?.leaving == false,levels.indices.contains(index) else { return }
                effortHost?.setCameraEffort(levels[index],work:work)
            } presentation:{ [weak self] fullscreen in
                guard let self,!leaving else { return }
                if fullscreen && minimizedControls.isEmpty {
                    minimizedControls = [backButton,controlsToggle,shutter,flip,scan,flash].filter { !$0.isHidden }
                    minimizedControls.forEach { $0.isHidden = true }
                } else if !fullscreen {
                    minimizedControls.forEach { $0.isHidden = false }
                    minimizedControls.removeAll()
                }
            }
        }
    }

    private var front = false
    private func configureLens(_ position:AVCaptureDevice.Position) {
        setCameraReady(false)
        spinner.startAnimating()
        camera?.configure(position) { [weak self] device in
            guard let self,!leaving else { return }
            spinner.stopAnimating()
            guard let device else {
                notice.text = L10n.string("vault.media_panel.camera_unavailable", table: .vault)
                return
            }
            front = device.position == .front
            setCameraReady(true)
            flash.isEnabled = device.hasFlash
            flip.isEnabled = CameraEngine.lens(front ? .back:.front) != nil
            if flashOn { toggleFlash() }
            updateRotation()
        }
    }
    private func setCameraReady(_ ready:Bool) {
        for button in [scan,flash,flip,shutter] { button.isEnabled = ready }
        shutter.alpha = ready ? 1:0.35
    }
    @objc private func switchLens() { configureLens(front ? .back:.front) }
    @objc private func toggleFlash() {
        flashOn.toggle()
        flash.configuration?.image = UIImage(icon:flashOn ? "bolt.fill":"bolt.slash.fill")
        flash.accessibilityTraits = flashOn ? [.button,.selected]:.button
    }
    @objc private func toggleScan() {
        scanning.toggle()
        view.setNeedsLayout()
        scan.configuration?.baseForegroundColor = scanning ? .systemYellow:.white
        scan.accessibilityTraits = scanning ? [.button,.selected]:.button
        shutter.accessibilityLabel = scanning ? scan.accessibilityLabel:L10n.string("accessibility.media_panel.take_photo", table: .accessibility)
        notice.text = scanning ? L10n.string("vault.media_panel.capture_text_as_a_file", table: .vault):nil
        notice.layer.shadowColor = UIColor.black.cgColor
        notice.layer.shadowOpacity = 1
        notice.layer.shadowOffset = .zero
        TouchFeedback.shared.play(.detent)
    }
    private var rotation:CGFloat {
        switch view.window?.windowScene?.effectiveGeometry.interfaceOrientation {
        case .landscapeRight: return front ? 180:0
        case .landscapeLeft: return front ? 0:180
        case .portraitUpsideDown: return 270
        default: return 90
        }
    }
    private func updateRotation() {
        if let connection = preview?.connection, connection.isVideoRotationAngleSupported(rotation) {
            connection.videoRotationAngle = rotation
        }
    }
    @objc private func capture() {
        spinner.startAnimating()
        shutter.isEnabled = false
        flip.isEnabled = false
        camera?.capture(angle:rotation,flash:flashOn,scan:scanning) { [weak self] file,error in
            guard let self,!leaving else { return }
            spinner.stopAnimating()
            shutter.isEnabled = true
            flip.isEnabled = CameraEngine.lens(front ? .back:.front) != nil
            if let file { deliver([file]) } else { report(error) }
        }
    }
}

// MARK: - Morph

extension MediaPanel {
    /// Grows out of the menu inside the same screen. Without a menu it rises.
    func open(in host:UIViewController,from origin:Origin?) {
        self.origin = origin
        // Read the menu before the keyboard starts to carry it away.
        let start = origin?.frame()
        host.view.window?.endEditing(true)
        host.addChild(self)
        view.frame = host.view.bounds
        view.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        host.view.addSubview(view)
        didMove(toParent:host)
        unfold(from:start)
    }

    /// For a sheet that leaves no room of its own to grow in.
    func rise(over host:UIViewController) {
        modalPresentationStyle = .overFullScreen
        host.view.window?.endEditing(true)
        host.present(self,animated:false) { self.unfold(from:nil) }
    }

    private var reduced: Bool { UIAccessibility.isReduceMotionEnabled }

    private func unfold(from start:CGRect?) {
        startFrame = start.map { view.convert($0,from:nil) }
        view.layoutIfNeeded()
        shape()
        content.alpha = 0
        let grows = startFrame != nil && !reduced
        panel.alpha = startFrame == nil && !reduced ? 1 : 0
        if reduced { folded = false; shape() }
        // The panel takes the menu's place before it starts to look different.
        UIView.animate(withDuration:grows ? 0.12 : 0.16,delay:0,options:[.curveEaseOut,.allowUserInteraction]) { self.panel.alpha = 1 } completion: { _ in
            if !self.leaving { self.origin?.cover(true) }
        }
        UIView.animate(withDuration:0.24,delay:grows ? 0.1 : 0,options:[.curveEaseOut,.allowUserInteraction]) { self.content.alpha = 1 }
        guard !reduced else { return }
        UIView.animate(withDuration:0.5,delay:0,usingSpringWithDamping:0.82,initialSpringVelocity:0.2,options:[.allowUserInteraction]) {
            self.folded = false
            self.shape()
        }
        UIAccessibility.post(notification:.screenChanged,argument:backButton)
    }

    private func fold(intoMenu:Bool,done:@escaping () -> Void) {
        view.isUserInteractionEnabled = false
        let finish = { [self] in
            // A child also reports the presenter of its ancestors. Dismissing
            // through that would close the whole screen underneath.
            if parent == nil { dismiss(animated:false,completion:done); return }
            willMove(toParent:nil)
            view.removeFromSuperview()
            removeFromParent()
            done()
        }
        let menu = intoMenu ? origin?.frame().map { view.convert($0,from:nil) } : nil
        guard !reduced, menu != nil || origin == nil else {
            // Cancelled, or delivered: leave the screen instead of the menu.
            if intoMenu { origin?.cover(false) }
            UIView.animate(withDuration:0.2,delay:0,options:[.curveEaseIn,.beginFromCurrentState]) {
                self.panel.alpha = 0
                if !self.reduced { self.panel.transform = CGAffineTransform(translationX:0,y:18).scaledBy(x:0.93,y:0.93) }
            } completion: { _ in finish() }
            return
        }
        startFrame = menu
        origin?.cover(false)
        UIView.animate(withDuration:0.14,delay:0,options:[.curveEaseOut,.beginFromCurrentState]) { self.content.alpha = 0 }
        if menu != nil {
            UIView.animate(withDuration:0.16,delay:0.2,options:[.curveEaseInOut]) { self.panel.alpha = 0 }
        }
        UIView.animate(withDuration:menu == nil ? 0.26 : 0.4,delay:0,usingSpringWithDamping:menu == nil ? 1 : 0.86,initialSpringVelocity:0,options:[.beginFromCurrentState]) {
            self.folded = true
            self.shape()
        } completion: { _ in finish() }
    }

    /// Writes the container for the current state. A layout pass during the
    /// morph repeats the same values, so it never interrupts the spring.
    private func shape() {
        let below = targetFrame.offsetBy(dx:0,dy:view.bounds.height-targetFrame.minY+8)
        let frame = folded ? startFrame ?? below : targetFrame
        panel.bounds.size = frame.size
        panel.center = CGPoint(x:frame.midX,y:frame.midY)
        panel.layer.cornerRadius = folded && startFrame != nil ? origin?.radius ?? targetRadius : targetRadius
        content.center = CGPoint(x:frame.width/2,y:frame.height/2)
        let scale: CGFloat = folded && startFrame != nil ? 0.94 : 1
        content.transform = CGAffineTransform(scaleX:scale,y:scale)
    }
}

extension MediaPanel: PHPickerViewControllerDelegate {
    func picker(_ picker:PHPickerViewController,didFinishPicking results:[PHPickerResult]) {
        guard !leaving else { return }
        guard picker === self.picker else {
            // The full picker. Cancel hands back what was already chosen.
            let changed = !results.isEmpty && results.compactMap(\.assetIdentifier) != chosen.compactMap(\.assetIdentifier)
            picker.dismiss(animated:true) { [weak self] in
                guard let self, changed, !leaving else { return }
                chosen = results
                installPicker()
                updateSelection()
                importSelection()
            }
            return
        }
        // Results arrive with every tap. Keep the providers of earlier picks:
        // preselected items return without one.
        let known = Dictionary(chosen.compactMap { item in item.assetIdentifier.map { ($0,item) } },uniquingKeysWith:{ first,_ in first })
        let next = results.map { $0.itemProvider.registeredTypeIdentifiers.isEmpty ? $0.assetIdentifier.flatMap { known[$0] } ?? $0 : $0 }
        if next.count != chosen.count { TouchFeedback.shared.play(next.count > chosen.count ? .photoAdd : .photoRemove) }
        if transfer != nil { cancelTransfer() }
        chosen = next
        updateSelection(animated:!UIAccessibility.isReduceMotionEnabled)
    }
}

/// Reads the chosen items one at a time, in the order they were picked.
private final class PhotoImport {
    private var progress: Progress?
    private var stopped = false
    private var files = [DraftFile]()
    func cancel() { stopped = true; progress?.cancel() }

    func read(_ items:ArraySlice<PHPickerResult>, done:@escaping ([DraftFile],String?) -> Void) {
        guard let item = items.first else { done(files,nil); return }
        let provider = item.itemProvider
        guard let id = provider.registeredTypeIdentifiers.first(where:{ name in
            UTType(name).map { $0.conforms(to:.image) || $0.conforms(to:.movie) } == true
        }), let type = UTType(id) else { done([],"Could not open file"); return }
        // A file, not bytes: an oversized video is refused before it is read.
        progress = provider.loadFileRepresentation(forTypeIdentifier:id) { [weak self] url,_ in
            var bytes: Data?
            var tooLarge = false
            if let url {
                let size = (try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
                tooLarge = size > MediaPanel.fileLimit
                if !tooLarge { bytes = try? Data(contentsOf:url) }
            }
            let name = url?.lastPathComponent
            DispatchQueue.main.async { [weak self,bytes,tooLarge] in
                guard let self, !stopped else { return }
                progress = nil
                guard !tooLarge else { done([],"Maximum file size is 8 MB"); return }
                guard let bytes, !bytes.isEmpty else { done([],"Could not open file"); return }
                files.append(DraftFile(name:name ?? "Photo."+(type.preferredFilenameExtension ?? "jpg"),
                                       mime:type.preferredMIMEType ?? "application/octet-stream",bytes:bytes))
                read(items.dropFirst(),done:done)
            }
        }
    }
}
