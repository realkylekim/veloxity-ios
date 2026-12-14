import UIKit
import UniformTypeIdentifiers

/// The original attachment stays immutable, including after an explicit export to Photos.
final class PhotoLightbox: UIViewController, UIScrollViewDelegate {
    private let source: DraftFile
    private let scroll = UIScrollView()
    private let imageView = UIImageView()
    private let toolbar = UIStackView()
    private var titleTop: NSLayoutConstraint!
    private var imageStart: NSLayoutConstraint!
    private var imageEnd: NSLayoutConstraint!

    private lazy var album = GlyphButton("square.grid.2x2","Depth album") { [weak self] in self?.showAlbum() }
    private lazy var share = GlyphButton("square.and.arrow.up","Share") { [weak self] in self?.sharePhoto() }
    private lazy var close = GlyphButton("xmark","Close") { [weak self] in self?.dismiss(animated:true) }
    private let ambient = UIImageView()
    private var imageBottom:NSLayoutConstraint!
    private var inlineDepth:UIButton.Configuration!
    private var inRail = false
    private let action = PressFeedbackButton(type: .custom)
    private let status = UIActivityIndicatorView(style: .medium)
    private let message = UILabel()
    private var job: Task<Void,Never>?
    private var lastSize: CGSize = .zero

    init(_ file: DraftFile) {
        source = file
        super.init(nibName:nil,bundle:nil)
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .crossDissolve
        overrideUserInterfaceStyle = .dark
    }
    required init?(coder:NSCoder) { fatalError() }
    deinit { job?.cancel() }
    override var preferredStatusBarStyle:UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let safe = view.safeAreaLayoutGuide
        ambient.contentMode = .scaleAspectFill
        ambient.clipsToBounds = true
        ambient.alpha = 0.34
        let diffusion = UIVisualEffectView(effect:UIBlurEffect(style:.systemChromeMaterialDark))
        if !UIAccessibility.isReduceTransparencyEnabled {
            for layer in [ambient,diffusion] {
                view.install(layer)
                layer.pinEdges(to:view)
            }
        }
        scroll.delegate = self
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.maximumZoomScale = 6
        scroll.bouncesZoom = true
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = source.name
        imageView.accessibilityTraits = .image
        scroll.addSubview(imageView)
        let zoom = UITapGestureRecognizer(target:self,action:#selector(doubleTap(_:)))
        zoom.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(zoom)
        let swipe = UISwipeGestureRecognizer(target:self,action:#selector(swipeDown))
        swipe.direction = .down
        scroll.addGestureRecognizer(swipe)
        [scroll,toolbar,message,status].forEach { view.install($0) }
        let title = label("",.list)
        title.text = source.name
        title.font = .preferredFont(forTextStyle:.headline)
        title.numberOfLines = 1
        title.lineBreakMode = .byTruncatingMiddle
        title.textAlignment = .center
        title.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        album.accessibilityIdentifier = "lightbox.album"
        let metadata = label("",.caption,color:TideTheme.secondary)
        metadata.font = .preferredFont(forTextStyle:.caption1)
        metadata.text = source.detail
        metadata.textAlignment = .center
        metadata.numberOfLines = 1
        let caption = UIStackView(arrangedSubviews:[title,metadata])
        caption.axis = .vertical
        caption.spacing = 2
        toolbar.spacing = 12
        toolbar.alignment = .center
        toolbar.addArrangedSubview(caption)
        [close,share,album].forEach(view.addSubview)
        titleTop = toolbar.topAnchor.constraint(equalTo:safe.topAnchor,constant:8)
        imageStart = scroll.leadingAnchor.constraint(equalTo:safe.leadingAnchor)
        imageEnd = scroll.trailingAnchor.constraint(equalTo:safe.trailingAnchor)
        var config = UIButton.Configuration.tideGlass(primary:true)
        config.title = L10n.string("vault.depth.depth", table: .vault)
        config.image = UIImage(systemName:"cube.transparent",withConfiguration:UIImage.SymbolConfiguration(pointSize:20,weight:.medium))
        config.imagePadding = 9
        config.baseBackgroundColor = .white
        config.baseForegroundColor = .black
        config.contentInsets = .init(top:13,leading:24,bottom:13,trailing:24)
        inlineDepth = config
        view.addSubview(action)
        imageBottom = scroll.bottomAnchor.constraint(equalTo:safe.bottomAnchor,constant:-78)
        action.accessibilityLabel = L10n.string("accessibility.photo_lightbox.depth", table: .accessibility)
        action.configuration = config
        action.accessibilityIdentifier = "lightbox.depth"
        action.accessibilityHint = L10n.string("accessibility.photo_lightbox.create_a_depth_map_or", table: .accessibility)
        action.isHidden = true
        action.addAction(UIAction { [weak self] _ in self?.openEditor() },for:.touchUpInside)
        message.font = .preferredFont(forTextStyle:.body)
        message.textAlignment = .center
        message.numberOfLines = 0
        message.textColor = .secondaryLabel
        NSLayoutConstraint.activate([
            titleTop,toolbar.heightAnchor.constraint(greaterThanOrEqualToConstant:44),
            toolbar.leadingAnchor.constraint(equalTo:safe.leadingAnchor,constant:72),
            toolbar.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-72),
            imageStart,imageEnd,
            scroll.topAnchor.constraint(equalTo:toolbar.bottomAnchor,constant:8),
            imageBottom,
            status.centerXAnchor.constraint(equalTo:scroll.centerXAnchor),
            status.centerYAnchor.constraint(equalTo:scroll.centerYAnchor),
            message.centerYAnchor.constraint(equalTo:scroll.centerYAnchor),
            message.leadingAnchor.constraint(equalTo:safe.leadingAnchor,constant:22),
            message.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-22)
        ])
        message.isUserInteractionEnabled = false
        status.startAnimating()
        job = Task { [weak self,source] in
            let image = await DraftImageDecoder.shared.decode(source.bytes,pixels:4096)
            guard let self,!Task.isCancelled else { return }
            status.stopAnimating()
            guard let image else { message.text = L10n.string("vault.photo_lightbox.could_not_open_file", table: .vault); return }
            imageView.image = UIImage(cgImage:image)
            ambient.image = imageView.image
            action.isHidden = false
            view.setNeedsLayout()
        }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let margin = safe.width >= 600 ? min(48,safe.width*0.04) : 0
        titleTop.constant = margin > 0 ? 20 : 8
        imageStart.constant = margin
        imageEnd.constant = -margin
        let rail = DuoActionRail.media(in:view)
        let useRail = rail.map { $0.buttonFrame(3).maxY <= $0.bottom } ?? false
        if useRail != inRail {
            inRail = useRail
            var config = inlineDepth!
            if useRail {
                config.title = nil
                config.imagePadding = 0
                config.contentInsets = .zero
                config.cornerStyle = .capsule
                config.preferredSymbolConfigurationForImage = .init(pointSize:18,weight:.medium)
            }
            action.configuration = config
        }
        if useRail, let rail {
            action.frame = rail.buttonFrame(3)
            imageBottom.constant = -16
        } else {
            let size = action.sizeThatFits(safe.size)
            let height = max(50,size.height)
            action.frame = CGRect(x:safe.midX-size.width/2,y:safe.maxY-16-height,width:size.width,height:height)
            imageBottom.constant = -height-28
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let rail = DuoActionRail.media(in:view) {
            for (index,button) in [close,share,album].enumerated() { button.frame = rail.buttonFrame(index) }
        } else {
            let safe = view.safeAreaLayoutGuide.layoutFrame
            let edge = max(16,min(48,safe.width*0.04))
            let side = TideTheme.hit
            close.frame = CGRect(x:safe.minX+edge,y:toolbar.center.y-side/2,width:side,height:side)
            share.frame = CGRect(x:safe.maxX-edge-side,y:close.frame.minY,width:side,height:side)
            album.frame = CGRect(x:share.frame.minX,y:action.center.y-side/2,width:side,height:side)
        }
        let box = scroll.bounds.size
        guard box != lastSize,box.width > 0,box.height > 0,let size = imageView.image?.size else { return }
        lastSize = box
        scroll.zoomScale = 1
        let scale = min(box.width/size.width,box.height/size.height)
        let fitted = CGSize(width:size.width*scale,height:size.height*scale)
        imageView.frame = CGRect(origin:.zero,size:fitted)
        scroll.contentSize = fitted
        scrollViewDidZoom(scroll)
    }

    func viewForZooming(in scrollView:UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scrollView:UIScrollView) {
        let x = max(0,(scroll.bounds.width-scroll.contentSize.width)/2)
        let y = max(0,(scroll.bounds.height-scroll.contentSize.height)/2)
        scroll.contentInset = UIEdgeInsets(top:y,left:x,bottom:y,right:x)
    }
    @objc private func doubleTap(_ tap:UITapGestureRecognizer) {
        let point = tap.location(in:imageView)
        let target = scroll.zoomScale > 1.01 ? 1.0 : 2.5
        let size = CGSize(width:scroll.bounds.width/target,height:scroll.bounds.height/target)
        scroll.zoom(to:CGRect(x:point.x-size.width/2,y:point.y-size.height/2,width:size.width,height:size.height),
                    animated:!UIAccessibility.isReduceMotionEnabled)
    }
    @objc private func swipeDown() {
        if scroll.zoomScale <= 1 { dismiss(animated:true) }
    }
    private func sharePhoto() {
        guard let image = imageView.image else { return }
        let sheet = ReplyShareController(picture:.init(preview:image,file:source))
        present(sheet,animated:true)
    }
    private func openEditor() {
        guard let image = imageView.image, presentedViewController == nil else { return }
        TouchFeedback.shared.play(.expand)
        let editor = DepthEditorController(image:image)
        editor.onSave = { DepthAlbumController.record($0) }
        if #available(iOS 18,*), !UIAccessibility.isReduceMotionEnabled {
            editor.preferredTransition = .zoom { [weak self] _ in self?.imageView }
        }
        present(editor,animated:true)
    }
    private func showAlbum() {
        let album = DepthAlbumController()
        album.modalPresentationStyle = .fullScreen
        present(album,animated:true)
    }
}

extension UIViewController {
    func presentAttachment(_ file:DraftFile) {
        if file.isImage {
            view.window?.endEditing(true)
            present(PhotoLightbox(file),animated:true)
        }
        else { present(DraftPreviewController(file),animated:true) }
    }

    func previewPhoto(at url:URL) -> Bool {
        guard let type = UTType(filenameExtension:url.pathExtension),type.conforms(to:.image),
              let bytes = try? Data(contentsOf:url,options:.mappedIfSafe) else { return false }
        presentAttachment(DraftFile(name:url.lastPathComponent,mime:type.preferredMIMEType ?? "image/*",bytes:bytes))
        return true
    }
}
