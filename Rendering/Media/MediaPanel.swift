import UIKit
import AVFoundation
import AVKit
import PhotosUI
import UniformTypeIdentifiers
import Vision

private let fileLimit = 8 * 1024 * 1024

final class MediaPanel: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
    enum Mode { case camera, photos }
    var choosePhotos:(()->Void)?
    weak var effortHost:EffortCameraHost?
    private var hardwareShutter:AVCaptureEventInteraction?
    private var cameraAccess:Task<Void,Never>?
    private var minimizedControls:[UIView] = []
    private let mode: Mode
    private let limit: Int
    private let back: (() -> Void)?
    private let receive: ([DraftFile]) -> Void
    private let panel = UIView()
    private let flow = UICollectionViewFlowLayout()
    private lazy var grid = UICollectionView(frame:.zero,collectionViewLayout:flow)
    private var fullLibrary: PHFetchResult<PHAsset>?
    private var recentPhotos: PHFetchResult<PHAsset>?
    private var assets: PHFetchResult<PHAsset>? { expanded ? fullLibrary : recentPhotos }
    private var selected = [PHAsset]()
    private var expanded = false
    private var transfer: MediaTransfer?
    private var camera: CameraEngine?
    private var preview: AVCaptureVideoPreviewLayer?
    private var scanning = false
    private var flashOn = false
    private let spinner = UIActivityIndicatorView(style:.large)
    private let notice = UILabel()
    private let backButton = PressFeedbackButton(type:.custom)
    private let outside = UIButton(type:.custom)
    private let controlsToggle = PressFeedbackButton(type:.custom)
    private var controlsExpanded = true
    private var cameraControls:[UIButton] { [flip,flash,scan] }
    private let expand = PressFeedbackButton(type:.custom)
    private let add = PressFeedbackButton(type:.custom)
    private let manage = PressFeedbackButton(type:.custom)
    private let settings = PressFeedbackButton(type:.custom)
    private let library = PressFeedbackButton(type:.custom)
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
        modalPresentationStyle = .overFullScreen
        transitioningDelegate = self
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
        if mode == .photos {
            flow.minimumInteritemSpacing = 1
            flow.minimumLineSpacing = 1
            grid.register(MediaTile.self,forCellWithReuseIdentifier:"tile")
            grid.contentInsetAdjustmentBehavior = .never
            grid.backgroundColor = .clear
            grid.dataSource = self
            grid.delegate = self
            grid.showsVerticalScrollIndicator = false
            panel.addSubview(grid)
            button(expand,"allPhotos",nil,L10n.string("vault.media_panel.all_photos", table: .vault),#selector(toggleSize))
            button(add,"addMedia",nil,L10n.string("vault.media_panel.add", table: .vault),#selector(importSelection),primary:true)
            button(manage,"manageAccess","photo.badge.plus",L10n.string("vault.media_panel.manage_access", table: .vault),#selector(editAccess))
            add.isHidden = true
            manage.isHidden = true
        } else {
            button(library,"choosePhotos","photo.on.rectangle",L10n.string("vault.media_panel.photos", table: .vault),#selector(showLibrary))
            library.configuration?.title = L10n.string("vault.media_panel.photos", table: .vault)
            library.isHidden = true
            button(flip,"switchCamera","arrow.triangle.2.circlepath",L10n.string("vault.media_panel.switch_camera", table: .vault),#selector(switchLens))
            button(flash,"flash","bolt.slash.fill",L10n.string("vault.media_panel.flash", table: .vault),#selector(toggleFlash))
            button(scan,"scanText","text.viewfinder",L10n.string("vault.media_panel.scan_text", table: .vault),#selector(toggleScan))
            button(shutter,"PhotoCapture",nil,L10n.string("vault.media_panel.take_photo", table: .vault),#selector(capture))
            shutter.configuration?.title = nil
            shutter.layer.borderWidth = 1
            shutter.layer.borderColor = UIColor.white.withAlphaComponent(0.65).cgColor
            shutter.layer.cornerRadius = 33
            let disk = UIView(frame:CGRect(x:7,y:7,width:52,height:52))
            disk.isUserInteractionEnabled = false
            disk.backgroundColor = .white
            disk.layer.cornerRadius = 26
            shutter.addSubview(disk)
            setCameraReady(false)
        }
        button(backButton,"mediaBack",back == nil ? "xmark":"chevron.backward",back == nil ? L10n.string("vault.media_panel.close", table: .vault):L10n.string("vault.depth_album.back", table: .vault),#selector(goBack))
        if mode == .camera {
            button(controlsToggle,"cameraTools","xmark",controlsLabel,#selector(toggleControls))
        }
        button(settings,"mediaSettings","gearshape",L10n.string("vault.media_panel.settings", table: .vault),#selector(openSettings))
        settings.configuration?.title = L10n.string("vault.media_panel.settings", table: .vault)
        settings.isHidden = true
        notice.font = UIFontMetrics.default.scaledFont(for:.systemFont(ofSize:17,weight:.medium),maximumPointSize:24)
        notice.textColor = .white
        notice.numberOfLines = 0
        notice.textAlignment = .center
        notice.adjustsFontForContentSizeCategory = true
        panel.addSubview(notice)
        panel.addSubview(spinner)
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
            config.image = UIImage(systemName:icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.medium))
        } else { config.title = title }
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { input in
            var output = input
            output.font = UIFontMetrics.default.scaledFont(for:.systemFont(ofSize:17,weight:.semibold),maximumPointSize:21)
            return output
        }
        button.configuration = config
        button.accessibilityIdentifier = id
        button.accessibilityLabel = title
        button.addTarget(self,action:action,for:.touchUpInside)
        panel.addSubview(button)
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
        let maximumHeight = expanded || landscape ? room:min(room,width*4/3)
        var height = maximumHeight
        var controlHeight:CGFloat = 44
        if mode == .photos {
            let columns = width > 480 ? 4:3
            let spacing = flow.minimumInteritemSpacing
            let scale = traitCollection.displayScale
            let side = floor((width+spacing)/CGFloat(columns)*scale)/scale-spacing
            let lineHeight = UIFont.preferredFont(forTextStyle:.body,compatibleWith:traitCollection).lineHeight
            controlHeight = max(44,min(58,ceil(lineHeight)+20))
            let footer = bottomInset+controlHeight+edge
            if grid.contentInset.bottom != footer { grid.contentInset.bottom = footer }
            if side > 0 {
                let itemSize = CGSize(width:side,height:side)
                if flow.itemSize != itemSize { flow.itemSize = itemSize }
                // Fit short libraries to their actual rows. Longer collections
                // scroll behind the controls with room to reveal the last row.
                let count = visibleAssetCount
                if count > 0 {
                    let rows = (count+columns-1)/columns
                    let content = CGFloat(rows)*side + CGFloat(rows-1)*flow.minimumLineSpacing
                    height = min(maximumHeight,content+footer)
                }
            }
        }
        // A safe-area or photo-library update may relayout this view partway
        // through dismissal. Writing frame would undo the in-flight translation.
        panel.bounds.size = CGSize(width:width,height:height)
        panel.center = CGPoint(x:safe.midX,y:bottom-height/2)
        panel.layer.cornerRadius = min(50,width*0.135)
        // The accessible cancel target must never overlap a photo thumbnail.
        outside.accessibilityFrame = UIAccessibility.convertToScreenCoordinates(CGRect(x:0,y:0,width:view.bounds.width,height:bottom-height),in:view)
        let y = height-bottomInset-controlHeight
        backButton.frame = CGRect(x:edge,y:y+(controlHeight-44)/2,width:44,height:44)
        if mode == .camera {
            controlsToggle.frame = CGRect(x:width-edge-44,y:y,width:44,height:44)
            preview?.frame = panel.bounds
            let step = min(60,(y-edge)/3)
            for (i,b) in cameraControls.enumerated() {
                b.bounds.size = controlsToggle.bounds.size
                b.center = CGPoint(x:controlsToggle.center.x,y:controlsToggle.center.y-step*CGFloat(i+1))
            }
            shutter.frame = CGRect(x:width/2-33,y:y-11,width:66,height:66)
            updateRotation()
        } else {
            grid.frame = panel.bounds
            let available = max(0,width-2*edge-54)
            let primaryWidth = min(max(84,add.intrinsicContentSize.width+28),max(44,(available-10)*0.5))
            let cap = max(0,available-(add.isHidden ? 0:primaryWidth+10))
            let w = min(cap,max(112,expand.intrinsicContentSize.width+36))
            expand.frame = CGRect(x:width-edge-w,y:y,width:w,height:controlHeight)
            manage.frame = CGRect(x:edge,y:edge,width:44,height:44)
            add.frame = CGRect(x:edge+54,y:y,width:primaryWidth,height:controlHeight)
            for button in [expand,add] {
                button.titleLabel?.adjustsFontSizeToFitWidth = true
                button.titleLabel?.minimumScaleFactor = 0.72
            }
        }
        spinner.center = CGPoint(x:width/2,y:height/2)
        let mid = (height-62)/2
        notice.frame = CGRect(x:60,y:scanning ? 10:mid-81,width:width-120,height:scanning ? 64:108)
        settings.frame = CGRect(x:(width-146)/2,y:mid+24,width:146,height:44)
        library.frame = settings.frame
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
            self.controlsToggle.imageView?.transform = reveal ? .identity : CGAffineTransform(rotationAngle:.pi/4)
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
        dismiss(animated:true) { [camera] in
            camera?.stop()
            then?()
        }
    }
    private func deliver(_ files:[DraftFile]) {
        TouchFeedback.shared.play(.confirm)
        finish { [receive] in receive(files) }
    }
    @objc private func showLibrary() { finish(then:choosePhotos) }
    @objc private func openSettings() {
        if let url = URL(string:UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
    @objc private func refresh() {
        guard !leaving else { return }
        if mode == .camera { startCamera(); return }
        let status = PHPhotoLibrary.authorizationStatus(for:.readWrite)
        expand.isHidden = true
        if status == .notDetermined {
            PHPhotoLibrary.requestAuthorization(for:.readWrite) { [weak self] _ in DispatchQueue.main.async { self?.refresh() } }
            return
        }
        let allowed = status == .authorized || status == .limited
        manage.isHidden = status != .limited
        settings.isHidden = allowed || status == .restricted
        grid.isHidden = !allowed
        guard allowed else {
            cancelTransfer()
            selected = []
            fullLibrary = nil
            recentPhotos = nil
            grid.reloadData()
            add.isHidden = true
            notice.text = L10n.string("vault.media_panel.allow_access_to_your_photos", table: .vault)
            return
        }
        fullLibrary = PHAsset.fetchAssets(with: Self.fetchOptions(expanded:true))
        recentPhotos = PHAsset.fetchAssets(with: Self.fetchOptions(expanded:false))
        let previousCount = selected.count
        selected.removeAll { fullLibrary?.index(of:$0) == NSNotFound }
        if selected.count != previousCount { cancelTransfer() }
        expand.isHidden = fullLibrary?.count == 0
        updateEmptyNotice()
        grid.reloadData()
        updateSelection()
    }
    @objc private func editAccess() {
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from:self) { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }
    }
    @objc private func toggleSize() {
        expanded.toggle()
        updateEmptyNotice()
        grid.setContentOffset(.zero, animated:false)
        TouchFeedback.shared.play(expanded ? .expand:.retract)
        let name = expanded ? L10n.string("vault.media_panel.recents", table: .vault):L10n.string("vault.media_panel.all_photos", table: .vault)
        expand.configuration?.title = name
        expand.accessibilityLabel = name
        grid.reloadData()
        view.setNeedsLayout()
        UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0:0.38,delay:0,usingSpringWithDamping:0.88,initialSpringVelocity:0,options:.beginFromCurrentState) {
            self.view.backgroundColor = self.expanded ? .black.withAlphaComponent(0.84):.clear
            self.view.layoutIfNeeded()
        }
    }
    private func updateEmptyNotice() {
        guard assets?.count == 0 else { notice.text = nil; return }
        notice.text = L10n.string(fullLibrary?.count == 0 ? "No photos or videos yet" : "No photos yet", table: .common)
    }

    static func fetchOptions(expanded: Bool) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key:"creationDate",ascending:false)]
        let types: [PHAssetMediaType] = expanded ? [.image, .video] : [.image]
        options.predicate = NSPredicate(format:"mediaType IN %@", types.map(\.rawValue))
        if !expanded { options.fetchLimit = 66 }
        return options
    }

    private var visibleAssetCount:Int { assets?.count ?? 0 }
    func collectionView(_ collectionView:UICollectionView,numberOfItemsInSection section:Int) -> Int {
        visibleAssetCount
    }
    func collectionView(_ collectionView:UICollectionView,cellForItemAt indexPath:IndexPath) -> UICollectionViewCell {
        let tile = collectionView.dequeueReusableCell(withReuseIdentifier:"tile",for:indexPath) as! MediaTile
        if let asset = assets?[indexPath.item] {
            tile.accessibilityIdentifier = "mediaItem.\(indexPath.item)"
            tile.configure(asset,side:flow.itemSize.width*traitCollection.displayScale)
            tile.mark(selected.firstIndex(of:asset))
        }
        return tile
    }
    func collectionView(_ collectionView:UICollectionView,didSelectItemAt indexPath:IndexPath) {
        grid.deselectItem(at:indexPath,animated:false)
        guard let asset = assets?[indexPath.item] else { return }
        if let index = selected.firstIndex(of:asset) {
            selected.remove(at:index)
            TouchFeedback.shared.play(.photoRemove)
        } else if selected.count < limit {
            selected.append(asset)
            TouchFeedback.shared.play(.photoAdd)
        } else {
            TouchFeedback.shared.play(.warning)
            report(String.localizedStringWithFormat(L10n.string("vault.media_panel.select_up_to_items", table: .vault),limit))
            return
        }
        updateSelection(animated:!UIAccessibility.isReduceMotionEnabled)
    }
    private func updateSelection(animated:Bool = false) {
        let count = selected.count
        let appearing = add.isHidden && count > 0
        add.isHidden = count == 0
        if count > 0 {
            let font = UIFontMetrics(forTextStyle:.headline).scaledFont(for:.systemFont(ofSize:19,weight:.medium),maximumPointSize:23)
            add.configuration?.image = UIImage(systemName:"\(count).circle.fill",withConfiguration:UIImage.SymbolConfiguration(font:font))
            add.accessibilityValue = count.formatted()
        }
        view.setNeedsLayout()
        if animated && appearing {
            view.layoutIfNeeded()
            add.transform = CGAffineTransform(scaleX:0.8,y:0.8)
            UIView.animate(withDuration:0.28,delay:0,usingSpringWithDamping:0.84,initialSpringVelocity:0,
                           options:[.allowUserInteraction,.beginFromCurrentState]) { self.add.transform = .identity }
        }
        for index in grid.indexPathsForVisibleItems {
            if let assets, index.item < assets.count {
                (grid.cellForItem(at:index) as? MediaTile)?.mark(selected.firstIndex(of:assets[index.item]),animated:animated)
            }
        }
    }
    private func cancelTransfer() {
        let previous = transfer
        transfer = nil
        previous?.cancel()
        spinner.stopAnimating()
        grid.isUserInteractionEnabled = true
        add.isEnabled = true
    }
    @objc private func importSelection() {
        guard transfer == nil else { return }
        spinner.startAnimating()
        grid.isUserInteractionEnabled = false
        add.isEnabled = false
        let active = MediaTransfer()
        transfer = active
        active.read(selected[...]) { [weak self,weak active] files,message in
            guard let self,!leaving,let active,transfer === active else { return }
            transfer = nil
            spinner.stopAnimating()
            grid.isUserInteractionEnabled = true
            add.isEnabled = true
            if let message { report(message) } else { deliver(files) }
        }
    }
    private func report(_ message:String) { ActionPalette(message).show(in:self,submit:"OK") { _ in } }

    private func startCamera() {
        guard AVCaptureDevice.default(for:.video) != nil else {
            notice.text = L10n.string("vault.media_panel.camera_unavailable", table: .vault)
            library.isHidden = false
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
            library.isHidden = true
            camera = nil
            preview?.removeFromSuperlayer()
            setCameraReady(false)
            notice.text = L10n.string("vault.media_panel.camera_access_is_off", table: .vault)
            settings.isHidden = status != .denied
            return
        }
        guard camera == nil else { return }
        settings.isHidden = true
        library.isHidden = true
        notice.text = nil
        let engine = CameraEngine()
        camera = engine
        configureCameraControl(engine)
        let layer = AVCaptureVideoPreviewLayer(session:engine.session)
        layer.videoGravity = .resizeAspectFill
        panel.layer.insertSublayer(layer,at:0)
        preview = layer
        layer.frame = panel.bounds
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
                library.isHidden = false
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
        flash.configuration?.image = UIImage(systemName:flashOn ? "bolt.fill":"bolt.slash.fill")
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

extension MediaPanel:UIViewControllerTransitioningDelegate {
    func animationController(forPresented presented:UIViewController,presenting:UIViewController,
                             source:UIViewController) -> UIViewControllerAnimatedTransitioning? {
        MediaRise(entering:true)
    }
    func animationController(forDismissed dismissed:UIViewController) -> UIViewControllerAnimatedTransitioning? {
        MediaRise(entering:false)
    }

    private final class MediaRise:NSObject,UIViewControllerAnimatedTransitioning {
        let entering:Bool
        init(entering:Bool) { self.entering = entering }
        func transitionDuration(using context:UIViewControllerContextTransitioning?) -> TimeInterval {
            UIAccessibility.isReduceMotionEnabled ? 0.16 : entering ? 0.45 : 0.26
        }
        func animateTransition(using context:UIViewControllerContextTransitioning) {
            guard let controller = context.viewController(forKey:entering ? .to : .from) as? MediaPanel,
                  let root = context.view(forKey:entering ? .to : .from) else {
                context.completeTransition(false)
                return
            }
            if entering {
                root.frame = context.finalFrame(for:controller)
                context.containerView.addSubview(root)
                root.layoutIfNeeded()
            }
            let panel = controller.panel
            let reduced = UIAccessibility.isReduceMotionEnabled
            let delta = root.bounds.maxY - panel.center.y + panel.bounds.height / 2
            let folded = CGAffineTransform(translationX:0,y:delta)
            let arriving = entering
            if arriving {
                if reduced { root.alpha = 0 }
                else { panel.transform = folded }
            }
            let changes = {
                if reduced { root.alpha = arriving ? 1 : 0 }
                else { panel.transform = arriving ? .identity : folded }
            }
            let finish: (Bool) -> Void = { _ in
                let cancelled = context.transitionWasCancelled
                if arriving == cancelled { root.removeFromSuperview() }
                panel.transform = .identity
                root.alpha = 1
                context.completeTransition(!cancelled)
            }
            if entering && !reduced {
                UIView.animate(withDuration:transitionDuration(using:context),delay:0,
                               usingSpringWithDamping:0.91,initialSpringVelocity:0,
                               options:.beginFromCurrentState, animations:changes,completion:finish)
            } else {
                UIView.animate(withDuration:transitionDuration(using:context),delay:0,
                               options:[.beginFromCurrentState,.curveEaseIn],animations:changes,completion:finish)
            }
        }
    }
}

private final class MediaTile: UICollectionViewCell {
    private let image = UIImageView()
    private var badge: UIVisualEffectView?
    private let ordinal = UILabel()
    private let duration = UILabel()
    private var id: String?
    private var request = PHInvalidImageRequestID
    override init(frame:CGRect) {
        super.init(frame:frame)
        isAccessibilityElement = true
        image.contentMode = .scaleAspectFill
        image.clipsToBounds = true
        contentView.addSubview(image)
        ordinal.font = UIFontMetrics(forTextStyle:.footnote).scaledFont(for:.monospacedDigitSystemFont(ofSize:14,weight:.bold),maximumPointSize:20)
        ordinal.adjustsFontForContentSizeCategory = true
        ordinal.textAlignment = .center
        ordinal.textColor = .white
        duration.backgroundColor = UIColor.black.withAlphaComponent(0.52)
        duration.layer.cornerRadius = 6
        duration.clipsToBounds = true
        duration.font = .monospacedDigitSystemFont(ofSize:13,weight:.semibold)
        duration.textAlignment = .center
        duration.textColor = .white
        contentView.addSubview(duration)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        image.frame = bounds
        if let badge {
            let side = max(28,ceil(ordinal.font.lineHeight)+10)
            badge.bounds.size = CGSize(width:side,height:side)
            // Keep the first row clear of the panel’s continuous top corners.
            let inset = min(12,bounds.width * 0.11)
            badge.center = CGPoint(x:bounds.width-inset-side/2,y:inset+side/2)
            if #unavailable(iOS 26) { badge.layer.cornerRadius = side/2 }
            ordinal.frame = badge.bounds
        }
        duration.frame = CGRect(x:bounds.width-66,y:bounds.height-26,width:60,height:20)
    }
    func configure(_ asset:PHAsset, side:CGFloat) {
        let manager = PHImageManager.default()
        manager.cancelImageRequest(request)
        id = asset.localIdentifier
        image.image = nil
        let video = asset.mediaType == .video
        duration.isHidden = !video
        duration.text = String(format:"%d:%02d",Int(asset.duration)/60,Int(asset.duration)%60)
        let name = video ? L10n.string("vault.media_panel.video", table: .vault):L10n.string("vault.media_panel.photo", table: .vault)
        accessibilityLabel = [name,asset.creationDate?.formatted(),video ? duration.text:nil].compactMap{$0}.joined(separator:", ")
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        request = manager.requestImage(for:asset,targetSize:CGSize(width:side,height:side),contentMode:.aspectFill,options:options) { [weak self] bitmap,_ in
            guard self?.id == asset.localIdentifier else { return }
            self?.image.image = bitmap ?? UIImage(systemName:"icloud.slash")
        }
    }
    func mark(_ index:Int?, animated:Bool = false) {
        let value = index.map { ($0+1).formatted() }
        accessibilityTraits = index == nil ? [.image,.button]:[.image,.button,.selected]
        accessibilityValue = value
        image.alpha = index == nil ? 1:0.84
        guard let value else {
            badge?.removeFromSuperview()
            badge = nil
            ordinal.text = nil
            return
        }
        guard ordinal.text != value else { return }
        ordinal.text = value
        // Limit live glass to selected thumbnails, even while scrolling large libraries.
        if badge == nil {
            let surface = UIVisualEffectView()
            surface.isUserInteractionEnabled = false
            if #available(iOS 26,*) { surface.cornerConfiguration = .capsule() }
            if #available(iOS 26,*), !UIAccessibility.isReduceTransparencyEnabled {
                let glass = UIGlassEffect(style:.regular)
                glass.tintColor = UIColor.black.withAlphaComponent(0.58)
                surface.effect = glass
            } else {
                surface.backgroundColor = .black
                surface.layer.borderWidth = 1
                surface.layer.borderColor = UIColor.white.cgColor
            }
            surface.contentView.addSubview(ordinal)
            contentView.addSubview(surface)
            badge = surface
            setNeedsLayout()
        }
        if animated, let badge {
            layoutIfNeeded()
            badge.transform = CGAffineTransform(scaleX:0.68,y:0.68)
            UIView.animate(withDuration:0.27,delay:0,usingSpringWithDamping:0.8,initialSpringVelocity:0,
                           options:[.allowUserInteraction,.beginFromCurrentState]) { badge.transform = .identity }
        }
    }
}

/// Import serially, keeping the user's selection order and bounding each iCloud resource.
private final class MediaTransfer {
    private var request: PHAssetResourceDataRequestID?
    private var stopped = false
    private var files = [DraftFile]()
    func cancel() {
        stopped = true
        if let request { PHAssetResourceManager.default().cancelDataRequest(request) }
    }
    func read(_ assets:ArraySlice<PHAsset>, done:@escaping ([DraftFile],String?)->Void) {
        guard let asset = assets.first else { done(files,nil); return }
        let resources = PHAssetResource.assetResources(for:asset)
        guard let resource = resources.first(where:{ [.fullSizePhoto,.fullSizeVideo].contains($0.type) }) ??
                resources.first(where:{ [.photo,.video].contains($0.type) }) else { done([], "Could not open file"); return }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        var data = Data()
        var tooLarge = false
        request = PHAssetResourceManager.default().requestData(for:resource,options:options,dataReceivedHandler:{ [weak self] part in
            if tooLarge { return }
            if data.count + part.count > fileLimit {
                tooLarge = true
                data.removeAll()
                DispatchQueue.main.async { [weak self] in
                    if let request = self?.request { PHAssetResourceManager.default().cancelDataRequest(request) }
                }
            } else { data.append(part) }
        },completionHandler:{ [weak self] error in
            DispatchQueue.main.async { [weak self,data,tooLarge] in
                guard let self,!stopped else { return }
                request = nil
                guard !tooLarge else { done([],"Maximum file size is 8 MB"); return }
                guard error == nil,!data.isEmpty else { done([],"Could not open file"); return }
                let mime = UTType(resource.uniformTypeIdentifier)?.preferredMIMEType ?? "application/octet-stream"
                files.append(DraftFile(name:resource.originalFilename,mime:mime,bytes:data))
                read(assets.dropFirst(),done:done)
            }
        })
    }
}

private final class CameraEngine: NSObject, AVCapturePhotoCaptureDelegate, AVCaptureSessionControlsDelegate {
    private var controlPresentation:((Bool)->Void)?
    func install(_ picker:AVCaptureIndexPicker,index:Int,selection:@escaping(Int)->Void,presentation:@escaping(Bool)->Void) {
        queue.async { [self] in
            guard session.supportsControls else { return }
            picker.setActionQueue(queue) { value in DispatchQueue.main.async { selection(value) } }
            picker.selectedIndex = index
            guard session.canAddControl(picker) else { return }
            controlPresentation = presentation
            session.beginConfiguration()
            session.setControlsDelegate(self,queue:queue)
            session.addControl(picker)
            session.commitConfiguration()
        }
    }
    func sessionControlsDidBecomeActive(_ session:AVCaptureSession) {}
    func sessionControlsWillEnterFullscreenAppearance(_ session:AVCaptureSession) { minimize(true) }
    func sessionControlsWillExitFullscreenAppearance(_ session:AVCaptureSession) { minimize(false) }
    func sessionControlsDidBecomeInactive(_ session:AVCaptureSession) { minimize(false) }
    private func minimize(_ active:Bool) {
        if let controlPresentation { DispatchQueue.main.async { controlPresentation(active) } }
    }
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label:"si.veloxity.chat.camera",qos:.userInitiated)
    private let output = AVCapturePhotoOutput()
    private var result: ((DraftFile?,String)->Void)?
    private var scanning = false
    static func lens(_ position:AVCaptureDevice.Position) -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera,for:.video,position:position)
    }
    func configure(_ position:AVCaptureDevice.Position,done:@escaping (AVCaptureDevice?)->Void) {
        queue.async { [self] in
            guard let device = Self.lens(position) ?? AVCaptureDevice.default(for:.video),
                  let input = try? AVCaptureDeviceInput(device:device) else {
                DispatchQueue.main.async { done(nil) }; return
            }
            session.beginConfiguration()
            session.sessionPreset = .photo
            let previous = session.inputs.first
            if let previous { session.removeInput(previous) }
            if session.canAddInput(input) { session.addInput(input) }
            else if let previous,session.canAddInput(previous) { session.addInput(previous) }
            if session.outputs.isEmpty, session.canAddOutput(output) { session.addOutput(output) }
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
            let active = session.isRunning && !session.outputs.isEmpty ? (session.inputs.first as? AVCaptureDeviceInput)?.device:nil
            DispatchQueue.main.async { done(active) }
        }
    }
    func stop() {
        queue.async { [self] in
            session.stopRunning()
            if controlPresentation != nil { session.setControlsDelegate(nil,queue:nil) }
            controlPresentation = nil
            result = nil
        }
    }
    func capture(angle:CGFloat,flash:Bool,scan:Bool,done:@escaping (DraftFile?,String)->Void) {
        queue.async { [self] in
            guard session.isRunning,let connection = output.connection(with:.video),connection.isActive else {
                DispatchQueue.main.async { done(nil,"Camera unavailable") }; return
            }
            if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
            let settings = AVCapturePhotoSettings(format:[AVVideoCodecKey:AVVideoCodecType.jpeg])
            if flash,output.supportedFlashModes.contains(.on) { settings.flashMode = .on }
            scanning = scan
            result = done
            output.capturePhoto(with:settings,delegate:self)
        }
    }
    func photoOutput(_ output:AVCapturePhotoOutput,didFinishProcessingPhoto photo:AVCapturePhoto,error:Error?) {
        queue.async { [self] in
            guard let done = result else { return }
            result = nil
            guard error == nil,let data = photo.fileDataRepresentation() else {
                DispatchQueue.main.async { done(nil,"Could not open file") }; return
            }
            if scanning {
                let request = VNRecognizeTextRequest()
                request.automaticallyDetectsLanguage = true
                do { try VNImageRequestHandler(data:data).perform([request]) }
                catch { DispatchQueue.main.async { done(nil,"Could not open file") }; return }
                let text = request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator:"\n") ?? ""
                DispatchQueue.main.async {
                    if text.isEmpty { done(nil,L10n.string("vault.media_panel.no_text_found", table: .vault)) }
                    else { done(DraftFile(name:"Scan.txt",mime:"text/plain",bytes:Data(text.utf8)),"") }
                }
            } else {
                DispatchQueue.main.async {
                    if data.count <= fileLimit { done(DraftFile(name:"Photo.jpg",mime:"image/jpeg",bytes:data),"") }
                    else { done(nil,"Maximum file size is 8 MB") }
                }
            }
        }
    }
    func photoOutput(_ output:AVCapturePhotoOutput,didFinishCaptureFor resolvedSettings:AVCaptureResolvedPhotoSettings,error:Error?) {
        if error != nil {
            queue.async { [self] in
                guard let done = result else { return }
                result = nil
                DispatchQueue.main.async { done(nil,"Could not open file") }
            }
        }
    }
}
