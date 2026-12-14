import UIKit
import ImageIO
import UniformTypeIdentifiers

struct DraftFile: Sendable {
    let id = UUID()
    let name:String, mime:String
    let bytes:Data

    var isImage:Bool {
        mime.lowercased().hasPrefix("image/") ||
        UTType(filenameExtension:(name as NSString).pathExtension)?.conforms(to:.image) == true
    }
    var kind:String {
        let ext = (name as NSString).pathExtension
        if !ext.isEmpty, ext.count < 10 { return ext.uppercased() }
        return UTType(mimeType:mime)?.preferredFilenameExtension?.uppercased() ?? mime
    }
    var detail:String {
        kind + " · " + ByteCountFormatter.string(fromByteCount:Int64(bytes.count),countStyle:.file)
    }
}

/// Serial decoding bounds peak memory when the picker returns a batch of large photos.
/// Only the requested pixel size is decoded. The original bytes remain untouched for saving.
actor DraftImageDecoder {
    static let shared = DraftImageDecoder()

    func decode(_ data:Data, pixels:Int) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let input = [kCGImageSourceShouldCache:false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData,input) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceShouldCacheImmediately:true,
            kCGImageSourceThumbnailMaxPixelSize:pixels
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source,0,options)
    }
}

final class DraftThumbnail:UIImageView {
    private var decoding:Task<Void,Never>?
    init(file:DraftFile,pixels:Int) {
        super.init(frame:.zero)
        contentMode = .scaleAspectFill
        clipsToBounds = true
        isAccessibilityElement = false
        decoding = Task { [weak self] in
            let bitmap = await DraftImageDecoder.shared.decode(file.bytes,pixels:pixels)
            guard !Task.isCancelled, let self else { return }
            guard let bitmap else {
                if contentMode == .scaleAspectFit {
                    let failure = label("Could not open file",.caption,color:TideTheme.reply)
                    failure.textAlignment = .center
                    install(failure)
                    failure.pinEdges(to:self)
                    isAccessibilityElement = true
                    accessibilityLabel = failure.text
                }
                return
            }
            self.backgroundColor = TideTheme.floating.color
            self.image = UIImage(cgImage:bitmap)
        }
    }
    required init?(coder:NSCoder) { fatalError() }
    deinit { decoding?.cancel() }
}

/// In-memory preview, including for an unsent draft. No temporary attachment is written to disk.
final class DraftPreviewController:UIViewController {
    static let disclosure = "The model receives these attachments."
    private let file:DraftFile

    init(_ file:DraftFile) {
        self.file = file
        super.init(nibName:nil,bundle:nil)
        modalPresentationStyle = .pageSheet
        sheetPresentationController?.detents = [.medium(),.large()]
        sheetPresentationController?.prefersGrabberVisible = true
    }
    required init?(coder:NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TideTheme.paper.color
        let close = GlyphButton("xmark","Close") { [weak self] in self?.dismiss(animated:true) }
        let scroll = UIScrollView()
        view.install(close)
        view.install(scroll)
        let name = label("",.list)
        name.text = file.name
        name.accessibilityTraits.insert(.header)
        let detail = label("",.caption,color:TideTheme.reply)
        detail.text = file.detail
        let note = label(Self.disclosure,.caption,color:TideTheme.reply)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 6
        scroll.install(stack)
        [name,detail,note].forEach(stack.addArrangedSubview)
        stack.setCustomSpacing(16,after:detail)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            close.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-16),
            close.topAnchor.constraint(equalTo:safe.topAnchor,constant:14),
            scroll.topAnchor.constraint(equalTo:close.bottomAnchor,constant:12),
            scroll.bottomAnchor.constraint(equalTo:safe.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo:safe.leadingAnchor,constant:20),
            scroll.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-20),
            stack.topAnchor.constraint(equalTo:scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo:scroll.contentLayoutGuide.bottomAnchor,constant:-20),
            stack.leadingAnchor.constraint(equalTo:scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo:scroll.contentLayoutGuide.trailingAnchor),
            stack.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor)
        ])
    }
}

final class MediaSelection: NSObject, UIDocumentPickerDelegate {
    weak var host:UIViewController?
    var receive: ((DraftFile)->Void)?
    var availableSlots = 8

    // The picker dismisses before its file providers finish. Discard both
    // successes and failures if the original composer has since gone away.
    private var scope = UUID()
    func invalidatePending() { scope = UUID() }

    func photos() { presentPanel(.photos) }

    private func presentPanel(_ mode:MediaPanel.Mode,back:(()->Void)? = nil) {
        guard availableSlots > 0 else { return }
        let ticket = scope
        let panel = MediaPanel(mode,limit:availableSlots,back:back) { [weak self] files in
            guard let self, scope == ticket else { return }
            for file in files { receive?(file) }
        }
        panel.effortHost = host as? EffortCameraHost
        panel.choosePhotos = { [weak self] in self?.presentPanel(.photos,back:back) }
        host?.view.endEditing(true)
        host?.present(panel,animated:true)
    }
    func documents() {
        // Open private documents in place so UIKit creates no imported copy.
        let ephemeral = (host as? NativeWorkspace)?.temporary == true
        let picker = UIDocumentPickerViewController(forOpeningContentTypes:[.data],asCopy:!ephemeral)
        picker.allowsMultipleSelection = true; picker.delegate = self
        host?.present(picker,animated:true)
    }
    func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]) {
        let ticket = scope
        let ephemeral = (host as? NativeWorkspace)?.temporary == true
        for url in urls {
            DispatchQueue.global(qos:.userInitiated).async { [weak self] in
                let type = UTType(filenameExtension:url.pathExtension)
                guard ephemeral else { self?.read(url,type:type,name:nil,ticket:ticket); return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                var failure:NSError?
                NSFileCoordinator().coordinate(readingItemAt:url,options:.withoutChanges,error:&failure) { access in
                    self?.read(access,type:type,name:url.lastPathComponent,ticket:ticket)
                }
                if failure != nil { self?.report("Could not open file",ticket:ticket) }
            }
        }
    }
    private func report(_ message:String,ticket:UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self, scope == ticket else { return }
            error(message)
        }
    }
    private func read(_ url:URL,type:UTType?,name:String?,ticket:UUID) {
        do {
            let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize
            guard let size,size <= 8*1024*1024 else { report("Maximum file size is 8 MB",ticket:ticket); return }
            let data = try Data(contentsOf:url)
            let item = DraftFile(name:name ?? url.lastPathComponent,mime:type?.preferredMIMEType ?? "application/octet-stream",bytes:data)
            DispatchQueue.main.async { [weak self] in
                guard let self, scope == ticket else { return }
                receive?(item)
            }
        } catch { report("Could not open file",ticket:ticket) }
    }
    func error(_ message:String) {
        guard let host else { return }
        ActionPalette(message).show(in:host,submit:"OK") { _ in }
    }
}

private final class AttachmentMenu: UIViewController {
    var close: (() -> Void)?
    let backdrop = UIButton(type:.custom)
    let panel = UIVisualEffectView(effect:glassMaterial(interactive:true))

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The full backdrop still handles touches. Keep its accessibility
        // frame clear of the actions even when the keyboard moves the panel.
        guard panel.superview != nil else { return }
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let edge = panel.center.y - panel.bounds.height / 2
        var target = CGRect(x:safe.minX,y:safe.minY,width:safe.width,height:max(0,edge-safe.minY))
        if target.height < TideTheme.hit {
            let left = panel.center.x - panel.bounds.width / 2
            let right = panel.center.x + panel.bounds.width / 2
            target = CGRect(x:safe.minX,y:edge,width:max(0,left-safe.minX),height:panel.bounds.height)
            if safe.maxX - right > target.width {
                target = CGRect(x:right,y:edge,width:safe.maxX-right,height:panel.bounds.height)
            }
        }
        backdrop.accessibilityFrame = UIAccessibility.convertToScreenCoordinates(target,in:view)
    }

    override func accessibilityPerformEscape() -> Bool { close?(); return true }
}

extension MediaSelection {
    func showMenu(over controller:UIViewController,anchor:UIView,rect:CGRect? = nil,includePlugins:Bool = true,plugins:@escaping ()->Void) {
        let editor = controller.view.activeEditor
        let foldedKeyboard = controller.traitCollection.verticalSizeClass == .compact && editor != nil
        if foldedKeyboard { editor?.resignFirstResponder() }
        let overlay = AttachmentMenu()
        (controller as? NativeWorkspace)?.menuVisibility(overlay,visible:true)
        // The Dot viewport ends above the tab bar. Host its glass in the
        // parent so the optical edge can extend past the viewport.
        let workspace = controller as? NativeWorkspace
        let host = workspace?.botMode == true ? controller.parent ?? controller : controller
        host.addChild(overlay)
        let root = overlay.view!
        host.view.install(root); root.pinEdges(to:host.view)
        overlay.didMove(toParent:host); host.view.layoutIfNeeded()
        root.accessibilityViewIsModal = true
        root.backgroundColor = .clear
        TouchFeedback.shared.play(.expand)
        let close = overlay.backdrop
        close.accessibilityIdentifier = "dismissMedia"
        close.accessibilityLabel = L10n.string("accessibility.navigation_drawer.close", table: .accessibility); root.install(close); close.pinEdges(to:root)
        let glass = overlay.panel
        glass.backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? TideTheme.floating.color : .clear
        glass.layer.cornerRadius = 40; glass.layer.cornerCurve = .continuous; glass.clipsToBounds = true
        glass.layer.borderWidth = 0.5; glass.layer.borderColor = UIColor.systemGray.withAlphaComponent(0.5).cgColor
        root.install(glass)
        let stack = UIStackView(); stack.axis = .vertical; stack.distribution = .fillEqually
        glass.contentView.install(stack)
        let anchorRect = anchor.convert(rect ?? anchor.bounds,to:root)
        let idealLeading = glass.leadingAnchor.constraint(equalTo:anchor.leadingAnchor)
        idealLeading.priority = .defaultHigh
        let idealTop = glass.topAnchor.constraint(equalTo:root.topAnchor,constant:anchorRect.midY-148)
        idealTop.priority = .defaultLow
        let panelHeight = glass.heightAnchor.constraint(equalToConstant:includePlugins ? 292 : 228)
        let menuWidth = glass.widthAnchor.constraint(equalToConstant:controller.traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 344 : TideTheme.mediaWidth)
        menuWidth.priority = .defaultHigh
        panelHeight.priority = .defaultHigh
        if controller.traitCollection.verticalSizeClass == .compact {
            var ancestor:UIView? = anchor
            while let view = ancestor, !(view is GlassInput) { ancestor = view.superview }
            if let composer = ancestor {
                let aboveDraft = glass.bottomAnchor.constraint(lessThanOrEqualTo:composer.topAnchor,constant:-6)
                aboveDraft.priority = .init(950)
                let rowMinimum = glass.heightAnchor.constraint(greaterThanOrEqualToConstant:4 * TideTheme.hit + 20)
                rowMinimum.priority = .init(990)
                NSLayoutConstraint.activate([aboveDraft,rowMinimum])
            }
        }
        NSLayoutConstraint.activate([idealLeading,glass.leadingAnchor.constraint(greaterThanOrEqualTo:root.safeAreaLayoutGuide.leadingAnchor,constant:12),
            idealTop,glass.topAnchor.constraint(greaterThanOrEqualTo:root.safeAreaLayoutGuide.topAnchor,constant:2),
            glass.bottomAnchor.constraint(lessThanOrEqualTo:foldedKeyboard ? root.safeAreaLayoutGuide.bottomAnchor : controller.view.keyboardLayoutGuide.topAnchor,constant:-4),menuWidth,glass.trailingAnchor.constraint(lessThanOrEqualTo:root.safeAreaLayoutGuide.trailingAnchor,constant:-12),
            panelHeight,
            stack.leadingAnchor.constraint(equalTo:glass.leadingAnchor,constant:20),stack.trailingAnchor.constraint(equalTo:glass.trailingAnchor,constant:-12),
            stack.topAnchor.constraint(equalTo:glass.topAnchor,constant:10),stack.bottomAnchor.constraint(equalTo:glass.bottomAnchor,constant:-10)])
        root.layoutIfNeeded()
        let folded = UIAccessibility.isReduceMotionEnabled ? CGAffineTransform.identity :
            CGAffineTransform(translationX:anchorRect.midX-glass.frame.midX,y:anchorRect.midY-glass.frame.midY).scaledBy(x:0.12,y:0.12)
        let dismiss: ((()->Void)?) -> Void = { [weak root,weak glass,weak overlay,weak workspace] then in
            guard let root,let glass,let overlay,root.isUserInteractionEnabled else { return }; root.isUserInteractionEnabled = false
            root.accessibilityElementsHidden = true
            root.accessibilityViewIsModal = false
            TouchFeedback.shared.play(then == nil ? .retract : .confirm)
            UIView.animate(withDuration:TideTheme.reducedTransition,delay:0,options:[.allowUserInteraction,.beginFromCurrentState,.curveEaseOut],animations:{ glass.alpha = 0; glass.transform = folded }) { _ in
                workspace?.menuVisibility(overlay,visible:false)
                overlay.willMove(toParent:nil); root.removeFromSuperview(); overlay.removeFromParent()
                if foldedKeyboard && then == nil { editor?.becomeFirstResponder() }
                then?()
            }
        }
        overlay.close = { dismiss(nil) }
        close.addAction(UIAction { _ in dismiss(nil) },for:.touchUpInside)
        let back = { [weak self,weak controller,weak anchor] in
            guard let self, let controller, let anchor else { return }
            self.showMenu(over:controller,anchor:anchor,rect:rect,includePlugins:includePlugins,plugins:plugins)
        }
        for (title,icon,action) in [("Camera","camera",{ self.presentPanel(.camera,back:back) }),("Photos","photo.on.rectangle",{ self.presentPanel(.photos,back:back) }),
                                    ("Files","paperclip",{ self.documents() }),("Plugins","link",plugins)] where includePlugins || title != "Plugins" {
            let b = PressFeedbackButton(type:.custom)
            b.accessibilityLabel = L10n.string(title, table: .common)
            let badge = UIImageView(image:glyph(icon)); badge.contentMode = .center
            badge.tintColor = TideTheme.ink.color; badge.backgroundColor = UIColor.systemGray.withAlphaComponent(0.22)
            badge.layer.cornerRadius = 21
            let label = UILabel()
            label.text = L10n.string(title, table: .common)
            label.font = UIFontMetrics(forTextStyle:.body).scaledFont(for:.systemFont(ofSize:19),maximumPointSize:32)
            label.adjustsFontForContentSizeCategory = true
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.74
            label.textColor = TideTheme.ink.color
            label.isAccessibilityElement = false
            if availableSlots <= 0 && title != "Plugins" { b.isEnabled = false; b.alpha = 0.4 }
            b.install(badge); b.install(label)
            NSLayoutConstraint.activate([badge.leadingAnchor.constraint(equalTo:b.leadingAnchor),badge.centerYAnchor.constraint(equalTo:b.centerYAnchor),
                badge.widthAnchor.constraint(equalToConstant:42),badge.heightAnchor.constraint(equalToConstant:42),
                label.trailingAnchor.constraint(equalTo:b.trailingAnchor,constant:-8),
                label.leadingAnchor.constraint(equalTo:badge.trailingAnchor,constant:15),label.centerYAnchor.constraint(equalTo:b.centerYAnchor)])
            b.addAction(UIAction { _ in dismiss(action) },for:.touchUpInside); stack.addArrangedSubview(b)
        }
        glass.alpha = 0; glass.transform = folded
        UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0.12 : TideTheme.menuExpand,delay:0,usingSpringWithDamping:TideTheme.menuDamping,initialSpringVelocity:0.3,options:[.beginFromCurrentState,.allowUserInteraction]) {
            glass.alpha = 1; glass.transform = .identity
        }
        UIAccessibility.post(notification:.screenChanged,argument:stack.arrangedSubviews.first)
    }
}
