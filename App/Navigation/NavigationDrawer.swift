import UIKit
import CoreImage
import LocalAuthentication


/// The blur and translation share one gesture progress.
final class NavigationDrawer: UIView, UIGestureRecognizerDelegate {
    weak var host:UIViewController?
    var source:(()->ChatArchive?)?
    var choose: ((String) -> Void)?
    private let panel = UIView()
    private let shade = UIButton(type:.custom)
    private let rows = UIStackView()
    private let scroll = UIScrollView()
    private let bottom = UIStackView()
    private let upperEdge = UIView()
    private let destinations = UIStackView()
    private let find = PressFeedbackButton(type:.custom)
    private let historySection = UIStackView()
    private let search = UISearchTextField()
    private var threads: [ThreadLink] = []
    private let filtered = UIImageView()
    private var snapshotGeneration = 0
    private var blurFrames:[Int:UIImage] = [:]
    private var blurLink:CADisplayLink?
    private func displayBlur(_ value:CGFloat) {
        let step = Int((value * value * 14).rounded())
        let index = blurFrames[step] != nil ? step : blurFrames.keys.filter { $0 <= step }.max()
        filtered.image = index.flatMap { blurFrames[$0] }
    }
    @objc private func updateBlur() {
        guard let layer = panel.layer.presentation() else { displayBlur(progress);return }
        displayBlur(max(0,min(1,1 + layer.affineTransform().tx/max(1,width))))
    }
    private static let renderingContext = CIContext(options:[.cacheIntermediates:false])
    private var settle: UIViewPropertyAnimator?
    private(set) var progress: CGFloat = 0
    private var initial: CGFloat = 0
    private var width: CGFloat { min(bounds.width, 470) }

    override init(frame:CGRect) {
        super.init(frame:frame)
        isHidden = true
        accessibilityViewIsModal = true
        addSubview(filtered)
        shade.backgroundColor = UIColor { traits in
            let dark = traits.userInterfaceStyle == .dark
            return UIColor(white:dark ? 0 : 1, alpha:UIAccessibility.isReduceTransparencyEnabled ? 1 : dark ? 0.69 : 0.74)
        }
        shade.accessibilityLabel = L10n.string("accessibility.navigation_drawer.close", table: .accessibility)
        shade.addAction(UIAction { [weak self] _ in self?.finish(false) }, for:.touchUpInside)
        addSubview(shade)
        panel.backgroundColor = .clear
        addSubview(panel)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 7
        panel.install(scroll)
        scroll.contentInsetAdjustmentBehavior = .never
        upperEdge.isUserInteractionEnabled = false
        panel.install(upperEdge)
        scroll.keyboardDismissMode = .interactive
        scroll.alwaysBounceVertical = true
        scroll.showsVerticalScrollIndicator = false
        scroll.install(stack)
        rows.axis = .vertical
        destinations.axis = .vertical
        destinations.spacing = 12
        stack.addArrangedSubview(destinations)
        for (id,icon) in [("Chat","house"),("Dot","bot"),("Tools","circle.grid.2x2")] {
            destinations.addArrangedSubview(button(id == "Chat" ? "Home" : id == "Tools" ? "More" : id,icon,id))
        }
        stack.setCustomSpacing(48, after:destinations)
        historySection.axis = .vertical
        historySection.spacing = 14
        historySection.isHidden = true
        stack.addArrangedSubview(historySection)
        let heading = label("Chats",.aside)
        heading.font = .preferredFont(forTextStyle:.headline)
        heading.accessibilityTraits.insert(.header)
        heading.transform = CGAffineTransform(translationX:20,y:0)
        historySection.addArrangedSubview(heading)
        historySection.addArrangedSubview(rows)
        styleSearch(search)
        search.attributedPlaceholder = NSAttributedString(string:L10n.string("Search chats, files and projects", table: .common),attributes:[.foregroundColor:TideTheme.secondary.color])
        search.accessibilityLabel = L10n.string("accessibility.navigation_drawer.search_conversations", table: .accessibility)
        search.addTarget(self, action:#selector(filterRows), for:.editingChanged)
        let new = button("New conversation","new","new")
        let settings = button("Settings","gearshape","settings")
        if #available(iOS 26,*) {
            var primary = UIButton.Configuration.prominentGlass(); primary.cornerStyle = .capsule
            primary.image = glyph("new"); primary.imagePadding = 6
            primary.baseBackgroundColor = TideTheme.controlAccent.color; new.configuration = primary
        }
        new.configuration?.title = L10n.string("New", table: .common)
        new.configuration?.baseForegroundColor = TideTheme.onAccent
        if #unavailable(iOS 26) { new.backgroundColor = TideTheme.controlAccent.color }; new.layer.cornerRadius = 22
        find.tintColor = TideTheme.ink.color
        find.setImage(glyph("magnifyingglass"),for:.normal)
        find.accessibilityLabel = L10n.string("accessibility.navigation_drawer.search_conversations", table: .accessibility)
        find.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            TouchFeedback.shared.play(search.isHidden ? .expand : .retract)
            setSearching(search.isHidden)
        },for:.touchUpInside)
        settings.configuration?.title = nil; settings.accessibilityLabel = L10n.string("accessibility.navigation_drawer.settings", table: .accessibility)
        let utility = UIVisualEffectView(effect:glassMaterial(interactive:true))
        utility.layer.cornerRadius = 22; utility.clipsToBounds = true
        utility.backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? TideTheme.button.color : .clear
        let controls = UIStackView(arrangedSubviews:[find,settings]); controls.distribution = .fillEqually
        utility.contentView.install(controls); controls.pinEdges(to:utility.contentView)
        utility.widthAnchor.constraint(equalToConstant:98).isActive = true
        utility.heightAnchor.constraint(equalToConstant:44).isActive = true
        new.contentHorizontalAlignment = .center
        new.titleLabel?.adjustsFontSizeToFitWidth = true
        new.widthAnchor.constraint(greaterThanOrEqualToConstant:100).isActive = true
        settings.contentHorizontalAlignment = .center
        search.isHidden = true
        bottom.addArrangedSubview(new)
        bottom.addArrangedSubview(utility)
        bottom.distribution = .equalSpacing
        panel.install(bottom)
        panel.install(search)
        scroll.tideEdges(top:[upperEdge],bottom:[bottom,search])
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo:panel.topAnchor),
            upperEdge.topAnchor.constraint(equalTo:panel.topAnchor),
            upperEdge.bottomAnchor.constraint(equalTo:panel.safeAreaLayoutGuide.topAnchor),
            upperEdge.leadingAnchor.constraint(equalTo:panel.leadingAnchor),
            upperEdge.trailingAnchor.constraint(equalTo:panel.trailingAnchor),
            scroll.leadingAnchor.constraint(equalTo:panel.safeAreaLayoutGuide.leadingAnchor,constant:8),scroll.trailingAnchor.constraint(equalTo:panel.safeAreaLayoutGuide.trailingAnchor,constant:-8),
            scroll.bottomAnchor.constraint(equalTo:panel.bottomAnchor),
            stack.topAnchor.constraint(equalTo:scroll.contentLayoutGuide.topAnchor),stack.bottomAnchor.constraint(equalTo:scroll.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo:scroll.contentLayoutGuide.leadingAnchor),stack.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor),
            search.leadingAnchor.constraint(equalTo:scroll.leadingAnchor,constant:16),search.trailingAnchor.constraint(equalTo:scroll.trailingAnchor,constant:-16),
            search.bottomAnchor.constraint(equalTo:bottom.topAnchor,constant:-8),search.heightAnchor.constraint(greaterThanOrEqualToConstant:44),
            bottom.leadingAnchor.constraint(equalTo:scroll.leadingAnchor,constant:16),bottom.trailingAnchor.constraint(equalTo:scroll.trailingAnchor,constant:-16),
            bottom.bottomAnchor.constraint(equalTo:keyboardLayoutGuide.topAnchor,constant:-8)
        ])
        let swipe = UIPanGestureRecognizer(target:self,action:#selector(pan(_:)))
        swipe.delegate = self
        addGestureRecognizer(swipe)
        scroll.panGestureRecognizer.require(toFail:swipe)
        let tap = UITapGestureRecognizer(target:self,action:#selector(closeFromBackground))
        tap.delegate = self
        panel.addGestureRecognizer(tap)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        filtered.frame = bounds
        filtered.backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? TideTheme.paper.color : .clear
        shade.frame = bounds
        panel.bounds.size = CGSize(width:width,height:bounds.height)
        panel.center = CGPoint(x:width/2,y:bounds.midY)
        updateInsets()
    }
    private func updateInsets() {
        let previous = scroll.contentInset
        let keyboard = max(safeAreaInsets.bottom,bounds.height-keyboardLayoutGuide.layoutFrame.minY)
        let inset = UIEdgeInsets(top:safeAreaInsets.top+32,left:0,bottom:keyboard+(search.isHidden ? 92 : 148),right:0)
        guard previous != inset else { return }
        let atTop = scroll.contentOffset.y <= -previous.top + 1
        scroll.contentInset = inset
        if atTop { scroll.contentOffset.y = -inset.top }
    }
    private func button(_ name:String,_ icon:String?,_ id:String) -> UIButton {
        let b = icon == nil ? DrawerThreadButton(type:.custom) : PressFeedbackButton(type:.custom)
        var c = UIButton.Configuration.plain()
        c.title = icon == nil ? name : L10n.string(name, table: .common)
        c.image = icon == "bot" ? DotMark.image : icon.flatMap { glyph($0) }
        if icon == "bot" { b.tintColor = TideTheme.ink.color }
        c.imagePadding = 16
        c.titleLineBreakMode = .byTruncatingTail
        c.baseForegroundColor = TideTheme.ink.color
        let inset:CGFloat = ["new","settings"].contains(id) ? 4 : 20
        c.contentInsets = .init(top:4,leading:inset,bottom:4,trailing:inset+4)
        c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var attrs = attrs
            if ["Chat","Dot","Tools"].contains(id) {
                attrs.font = UIFontMetrics(forTextStyle:.title2).scaledFont(for:.systemFont(ofSize:22,weight:.medium))
            } else { attrs.font = .preferredFont(forTextStyle:.body) }
            return attrs
        }
        b.configuration = c
        b.accessibilityIdentifier = "drawer-"+id
        b.contentHorizontalAlignment = .leading
        b.heightAnchor.constraint(greaterThanOrEqualToConstant:icon == nil ? 48 : 44).isActive = true
        b.addAction(UIAction { [weak self] _ in TouchFeedback.shared.play(.confirm); self?.finish(false); self?.choose?(id) },for:.touchUpInside)
        return b
    }
    func setThreads(_ items:[ThreadLink]) {
        threads = items
        filterRows()
    }

    private func setSearching(_ active:Bool) {
        destinations.isHidden = active
        search.isHidden = !active
        find.setImage(glyph(active ? "xmark" : "magnifyingglass"),for:.normal)
        find.accessibilityLabel = L10n.string(active ? "Cancel" : "Search conversations", table: .common)
        updateInsets()
        scroll.setContentOffset(CGPoint(x:0,y:-scroll.contentInset.top),animated:false)
        if active { search.becomeFirstResponder() }
        else {
            search.resignFirstResponder()
            search.text = nil
            filterRows()
        }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer:UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let v = pan.velocity(in:self)
        return abs(v.x) > 1.25 * abs(v.y)
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer is UITapGestureRecognizer else { return true }
        var ancestor = touch.view
        while let item = ancestor {
            if item is UIControl { return false }
            ancestor = item.superview
        }
        return true
    }
    @objc private func closeFromBackground() {
        if search.isHidden { finish(false) } else { setSearching(false) }
    }
    override func accessibilityPerformEscape() -> Bool { closeFromBackground(); return true }
    @objc private func filterRows() {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        historySection.isHidden = threads.isEmpty
        guard !threads.isEmpty else { return }
        let query = (search.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        for item in threads where item.matches(query) {
            let entry = button(item.title,nil,item.id)
            (entry as? DrawerThreadButton)?.configure { [weak self] in
                self?.menu(for:item.id)
            }
            if item.pinned {
                entry.configuration?.image = glyph("pin")
                entry.accessibilityValue = L10n.string("accessibility.navigation_drawer.pinned", table: .accessibility)
            }
            rows.addArrangedSubview(entry)
        }
        if rows.arrangedSubviews.isEmpty {
            let empty = label("No matching conversations.",.caption,color:TideTheme.reply)
            empty.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
            rows.addArrangedSubview(empty)
        }
    }
    // Each frame is opaque. Gesture progress controls optical radius, never a dissolve.
    private func prepareVariableBlur() {
        guard !UIAccessibility.isReduceTransparencyEnabled, let surface = superview,
              !surface.bounds.isEmpty else { return }
        snapshotGeneration += 1
        let generation = snapshotGeneration
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(1, 940 / max(surface.bounds.width, surface.bounds.height)); format.opaque = true
        let image = UIGraphicsImageRenderer(bounds:surface.bounds,format:format).image { _ in
            surface.drawHierarchy(in:surface.bounds,afterScreenUpdates:false)
        }
        guard let input = image.cgImage else { return }
        blurFrames = [0:image]
        filtered.image = image
        let scale = Double(format.scale)
        let renderer = Self.renderingContext
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let source = CIImage(cgImage:input)
            let area = source.extent
            let mask = CIFilter(name:"CILinearGradient",parameters:[
                "inputPoint0":CIVector(x:0,y:area.midY), "inputPoint1":CIVector(x:area.maxX,y:area.midY),
                "inputColor0":CIColor.white, "inputColor1":CIColor.black
            ])?.outputImage
            guard let mask else { return }
            for level in [2,5,10,14,1,3,4,6,7,8,9,11,12,13] {
                guard let bitmap = autoreleasepool(invoking:{ () -> CGImage? in
                    let softened = source.clampedToExtent().applyingFilter("CIMaskedVariableBlur",parameters:[
                        "inputMask":mask.cropped(to:area), "inputRadius":Double(level)*2.6*scale
                    ]).cropped(to:area)
                    return renderer.createCGImage(softened,from:area)
                }) else { continue }
                DispatchQueue.main.async { [weak self] in
                    guard let self,self.snapshotGeneration == generation,!self.isHidden else { return }
                    self.blurFrames[level] = UIImage(cgImage:bitmap)
                    self.updateBlur()
                }
            }
        }
    }
    func begin() {
        blurLink?.invalidate(); blurLink = nil
        if let settle, settle.isRunning {
            let x = panel.layer.presentation()?.affineTransform().tx ?? panel.transform.tx
            settle.stopAnimation(true)
            self.settle = nil
            set(1 + x / max(1,width))
        }
        if isHidden { scroll.setContentOffset(CGPoint(x:0,y:-scroll.contentInset.top),animated:false); prepareVariableBlur() }
        isHidden = false
        initial = progress
        set(progress)
    }
    func set(_ fraction:CGFloat) {
        progress = min(1,max(0,fraction))
        panel.transform = CGAffineTransform(translationX:width*(progress-1),y:0)
        if settle == nil { displayBlur(progress) }
        shade.alpha = UIAccessibility.isReduceTransparencyEnabled ? 1 : min(1,progress*1.7)
    }
    func drive(_ pan:UIPanGestureRecognizer) {
        switch pan.state {
        case .began: TouchFeedback.shared.prepare(); begin()
        case .changed: set(initial + pan.translation(in:self).x/max(1,width))
        case .ended:
            let open = progress + pan.velocity(in:self).x/2000 > 0.5
            if open != (initial > 0.5) { TouchFeedback.shared.play(.drawer,velocity:pan.velocity(in:self).x,distance:pan.translation(in:self).x) }; finish(open)
        case .cancelled,.failed: finish(initial > 0.5)
        default: break
        }
    }
    @objc private func pan(_ gesture:UIPanGestureRecognizer) { drive(gesture) }
    func finish(_ open:Bool) {
        begin()
        if !open { endEditing(true) }
        if UIAccessibility.isReduceMotionEnabled {
            set(open ? 1 : 0)
            completeTransition(open)
            return
        }
        let animator = UIViewPropertyAnimator(duration:open ? 0.32 : 0.24,dampingRatio:0.96) {
            self.set(open ? 1 : 0)
        }
        settle = animator
        animator.addCompletion { [weak self] pos in
            guard pos == .end, let self else { return }
            self.completeTransition(open)
        }
        let link = CADisplayLink(target:self,selector:#selector(updateBlur))
        blurLink = link; link.add(to:.main,forMode:.common)
        animator.startAnimation()
    }
    private func completeTransition(_ open:Bool) {
        blurLink?.invalidate(); blurLink = nil; displayBlur(progress)
        isHidden = !open
        settle = nil
        if open { UIAccessibility.post(notification:.screenChanged,argument:destinations.arrangedSubviews.first) }
        else {
            if !search.isHidden { setSearching(false) }
            snapshotGeneration += 1
            blurFrames.removeAll()
            filtered.image = nil
        }
    }
}

private final class DrawerThreadButton: UIButton {
    private let glow = UIView()
    private var hovering = false
    private final class MenuDelegate:NSObject,UIContextMenuInteractionDelegate {
        var provider:(()->UIContextMenuConfiguration?)?
        func contextMenuInteraction(_ interaction:UIContextMenuInteraction,configurationForMenuAtLocation location:CGPoint)->UIContextMenuConfiguration? {
            provider?()
        }
    }
    private let menuDelegate = MenuDelegate()

    func configure(_ provider:@escaping ()->UIContextMenuConfiguration?) {
        menuDelegate.provider = provider
        glow.backgroundColor = .secondarySystemFill
        glow.isUserInteractionEnabled = false
        glow.layer.cornerCurve = .continuous
        glow.alpha = 0
        clipsToBounds = false
        insertSubview(glow,at:0)
        addGestureRecognizer(UIHoverGestureRecognizer(target:self,action:#selector(hover(_:))))
        addInteraction(UIContextMenuInteraction(delegate:menuDelegate))
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let label = titleLabel else { return }
        let text = label.convert(label.bounds,to:self)
        var rect = text
        if let imageView, imageView.image != nil { rect = rect.union(imageView.convert(imageView.bounds,to:self)) }
        glow.frame = CGRect(x:rect.minX-18,y:2,width:rect.width+36,height:bounds.height-4)
        glow.layer.cornerRadius = min(20,glow.bounds.height/2)
    }
    override var isHighlighted:Bool { didSet { updateGlow() } }
    @objc private func hover(_ gesture:UIHoverGestureRecognizer) {
        hovering = gesture.state == .began || gesture.state == .changed
        updateGlow()
    }
    private func updateGlow() {
        let target:CGFloat = hovering || isHighlighted ? 1 : 0
        guard glow.alpha != target else { return }
        UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0 : 0.14,delay:0,options:[.beginFromCurrentState,.allowUserInteraction]) {
            self.glow.alpha = target
        }
    }
}

extension NavigationDrawer {
    private func menu(for id:String)->UIContextMenuConfiguration? {
        guard let host, let archive = source?(), let item = archive.threads.first(where:{ $0.id.uuidString == id }),
              item.archived != true, item.deleted == nil else { return nil }
        let refresh:(LocalThread)->Void = { [weak self,weak host] changed in
            guard let self else { return }
            setThreads(ThreadLink.visible(archive.threads))
            if let workspace = host as? NativeWorkspace, workspace.thread?.id == changed.id {
                workspace.thread = changed
                if changed.locked == true || changed.deleted != nil || changed.archived == true {
                    finish(false)
                    workspace.open(.history)
                }
            }
        }
        let edit:((inout LocalThread)->Void)->Void = { [weak host] change in
            guard let host else { return }
            var copy = item
            change(&copy)
            ConversationPeek.save(copy,archive:archive,host:host,refresh:refresh)
        }
        let items = [
            PaletteItem(item.pinned ? "Unpin":"Pin"){ edit { $0.pinned.toggle() } },
            PaletteItem("Rename",icon:"pencil"){ [weak host] in
                guard let host else { return }
                let form = ActionPalette("Rename")
                _ = form.field("Rename",value:item.title)
                form.canSubmit = { !$0[0].trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
                form.show(in:host,submit:"Done"){ values in edit { $0.title = values[0]; $0.permitsNaming = false } }
            },
            PaletteItem("Archive",icon:"archivebox"){ edit { $0.archived = true } },
            PaletteItem("Delete",icon:"trash",destructive:true){ edit { $0.deleted = Date() } }
        ]
        return ConversationPeek.configuration(item,archive:archive,host:host,items:items,refresh:refresh)
    }
}

@MainActor enum ConversationPeek {
    static func save(_ item:LocalThread,archive:ChatArchive,host:UIViewController,refresh:(LocalThread)->Void) {
        var copy = item
        copy.updated = Date()
        do { try archive.store(copy); refresh(copy) }
        catch { failure(error,host) }
    }

    private static func failure(_ error:Error,_ host:UIViewController) {
        let alert = UIAlertController(title:nil,message:error.localizedDescription,preferredStyle:.alert)
        alert.addAction(UIAlertAction(title:L10n.string("common.ok", table: .common),style:.default))
        host.present(alert,animated:true)
    }

    static func configuration(_ item:LocalThread,archive:ChatArchive,host:UIViewController,items:[PaletteItem],refresh:@escaping(LocalThread)->Void)->UIContextMenuConfiguration? {
        guard item.locked != true,let current = try? archive.latestThreads().first(where:{ $0.id == item.id }),
              current.locked != true,current.updated == item.updated else { return nil }
        let size = host.view.bounds.size
        return UIContextMenuConfiguration(identifier:item.id.uuidString as NSString,previewProvider:{
            preview(item,size:size,attachments:archive.attachments)
        }) { [weak host] _ in
            var actions = items.map { command in
                UIAction(title:command.title,image:glyph(command.icon),attributes:command.destructive ? .destructive : []) { _ in command.perform() }
            }
            if item.deleted == nil {
                let lock = UIAction(title:L10n.string("Lock chat", table: .common),image:UIImage(systemName:"lock")) { [weak host] _ in
                    Task { @MainActor in
                        guard let host else { return }
                        do {
                            guard try await LAContext().evaluatePolicy(.deviceOwnerAuthentication,localizedReason:L10n.string("Verify your identity to change the chat lock.", table: .common)),host.view.window != nil else { return }
                            var copy = item
                            copy.locked = true
                            save(copy,archive:archive,host:host,refresh:refresh)
                        } catch { failure(error,host) }
                    }
                }
                actions.insert(lock,at:min(2,actions.count))
            }
            return UIMenu(title:item.updated.formatted(date:.omitted,time:.shortened),children:actions)
        }
    }

    private static func preview(_ item:LocalThread,size:CGSize,attachments:ChatAttachments)->UIViewController {
        let vc = UIViewController()
        let width = min(480,max(200,size.width-40))
        let canvas = vc.view!
        canvas.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? .black : .white }
        var y:CGFloat = 14
        let height = min(440,size.height*0.46)
        let start = item.turns.lastIndex { $0.role == "user" } ?? 0
        for turn in item.turns.dropFirst(start).prefix(4) where y < height {
            let user = turn.role == "user"
            let label = UILabel()
            label.numberOfLines = 0
            label.font = .preferredFont(forTextStyle:.body)
            let photo = turn.files.first { $0.mime.hasPrefix("image/") }
            if let photo {
                let w = width*0.68
                let image = UIImageView(frame:CGRect(x:user ? width-w-16 : 16,y:y,width:w,height:min(w*0.66,height*0.41)))
                image.backgroundColor = .secondarySystemFill
                image.contentMode = .scaleAspectFill
                image.layer.cornerRadius = 18
                image.clipsToBounds = true
                canvas.addSubview(image)
                let caption = UILabel(frame:image.bounds.insetBy(dx:10,dy:0))
                caption.text = photo.name
                caption.textAlignment = .center
                image.addSubview(caption)
                Task { [weak image] in
                    guard let decoded = await attachments.thumbnail(photo,pixels:768),let image else { return }
                    image.image = UIImage(cgImage:decoded)
                    caption.removeFromSuperview()
                }
                y += image.bounds.height+8
            }
            let source = (turn.files.filter { $0.id != photo?.id }.map(\.name) + [String(turn.content.prefix(2000)).trimmingCharacters(in:.whitespacesAndNewlines)]).joined(separator:"\n")
            guard !source.isEmpty else { continue }
            if user {
                label.text = source
                label.textColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red:0.57,green:0.86,blue:1,alpha:1) : UIColor(red:0,green:0.25,blue:0.48,alpha:1) }
            } else {
                label.attributedText = MessageMarkdown.attributed(source,font:label.font,ink:.label,cacheable:false)
            }
            let fit = label.sizeThatFits(CGSize(width:user ? width*0.74-28 : width-32,height:CGFloat.greatestFiniteMagnitude))
            if user {
                let bubble = UIView(frame:CGRect(x:width-fit.width-44,y:y,width:fit.width+28,height:fit.height+20))
                bubble.layer.cornerCurve = .continuous
                bubble.layer.cornerRadius = 20
                bubble.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.15)
                canvas.addSubview(bubble)
                label.frame = bubble.bounds.insetBy(dx:14,dy:10)
                bubble.addSubview(label)
                y += bubble.bounds.height+30
            } else {
                label.frame = CGRect(origin:CGPoint(x:16,y:y),size:fit)
                canvas.addSubview(label)
                y += fit.height+16
            }
        }
        if item.turns.isEmpty {
            let title = UILabel(frame:CGRect(x:16,y:y,width:width-32,height:40))
            title.text = item.title
            title.font = .preferredFont(forTextStyle:.headline)
            canvas.addSubview(title)
            y += 54
        }
        vc.preferredContentSize = CGSize(width:width,height:min(height,y))
        return vc
    }
}
