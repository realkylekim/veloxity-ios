import UIKit
import LocalAuthentication

/// The navigation under a phone page. The page itself slides aside, so one
/// progress value moves everything and the two are never both in view as layers.
final class NavigationDrawer:UIView, UIGestureRecognizerDelegate {
    weak var host:UIViewController?
    var source:(()->ChatArchive?)?
    var choose:((String)->Void)?
    /// Only the part the page has uncovered is visible.
    private let reveal = UIView()
    private let panel = UIView()
    private let shade = UIButton(type:.custom)
    private let rows = UIStackView()
    private let scroll = UIScrollView()
    private let bottom = UIStackView()
    private let heading = UIView()
    private let destinations = UIStackView()
    private let historySection = UIStackView()
    private let filter = UIButton(type:.system)
    private var pinnedOnly = false
    private var threads:[ThreadLink] = []
    private var page:UIView?
    /// The real page, moved only while it returns from a choice made here.
    private var carried:(view:UIView,clips:Bool)?
    private var openRadius: CGFloat = 0
    private var settle:UIViewPropertyAnimator?
    private(set) var progress:CGFloat = 0
    private var initial:CGFloat = 0
    private static let recent = 5
    private var width:CGFloat { min(bounds.width * 0.88,380) }

    override init(frame:CGRect) {
        super.init(frame:frame)
        isHidden = true
        accessibilityViewIsModal = true
        backgroundColor = TideTheme.column.color
        reveal.clipsToBounds = true
        addSubview(reveal)
        reveal.addSubview(panel)
        // Drawn over the page, exactly on its outline.
        shade.layer.borderWidth = 0.5
        shade.layer.cornerCurve = .continuous
        shade.backgroundColor = .clear
        shade.accessibilityLabel = L10n.string("accessibility.navigation_drawer.close",table:.accessibility)
        shade.addAction(UIAction { [weak self] _ in self?.finish(false) },for:.touchUpInside)
        addSubview(shade)

        let title = label("Veloxity",.list)
        title.font = TideTheme.serif(29,.medium,.title1)
        title.accessibilityTraits.insert(.header)
        heading.install(title)

        rows.axis = .vertical
        let recents = caption("Recents")
        filter.setImage(UIImage(icon:"line.3.horizontal.decrease",withConfiguration:UIImage.SymbolConfiguration(pointSize:17,weight:.regular)),for:.normal)
        filter.tintColor = TideTheme.secondary.color
        filter.accessibilityLabel = L10n.string("Filter",table:.common)
        filter.widthAnchor.constraint(equalToConstant:TideTheme.hit).isActive = true
        filter.heightAnchor.constraint(equalToConstant:TideTheme.hit).isActive = true
        let line = UIStackView(arrangedSubviews:[recents,filter])
        line.isLayoutMarginsRelativeArrangement = true
        line.directionalLayoutMargins = .init(top:0,leading:Self.margin,bottom:0,trailing:Self.margin - 11)
        historySection.axis = .vertical
        historySection.addArrangedSubview(line)
        historySection.addArrangedSubview(rows)
        historySection.addArrangedSubview(allConversations())

        destinations.axis = .vertical
        let more = caption("More")
        let moreLine = UIStackView(arrangedSubviews:[more])
        moreLine.isLayoutMarginsRelativeArrangement = true
        moreLine.directionalLayoutMargins = .init(top:0,leading:Self.margin,bottom:8,trailing:Self.margin)
        destinations.addArrangedSubview(moreLine)
        for (id,name,icon) in [("Dot","Dot","bot"),("projects","Projects","folder"),("files","Files","doc"),
                               ("scheduled","Scheduled","clock"),("starmesh","StarMesh","starmesh"),("Tools","Tools","circle.grid.2x2")] {
            destinations.addArrangedSubview(button(L10n.string(name,table:.common),icon,id))
        }
        let stack = UIStackView(arrangedSubviews:[historySection,destinations])
        stack.axis = .vertical
        stack.spacing = 30
        panel.install(scroll)
        panel.install(heading)
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = true
        scroll.showsVerticalScrollIndicator = false
        scroll.install(stack)

        let settings = GlyphButton("gearshape","Settings") { [weak self] in self?.pick("settings") }
        settings.accessibilityIdentifier = "drawer-settings"
        let new = GlyphButton("square.and.pencil","New conversation",primary:true) { [weak self] in self?.pick("new") }
        new.accessibilityIdentifier = "drawer-new"
        for control in [settings,new] {
            control.constraints.filter { $0.firstItem === control && $0.secondItem == nil && ($0.firstAttribute == .width || $0.firstAttribute == .height) }
                .forEach { $0.constant = TideTheme.bar }
        }
        bottom.addArrangedSubview(settings)
        bottom.addArrangedSubview(searchField())
        bottom.addArrangedSubview(new)
        bottom.spacing = 12
        panel.install(bottom)
        scroll.tideEdges(top:[heading],bottom:[bottom])
        // The reveal starts at zero width. Its descendants may not inherit
        // the window safe area until the first horizontal animation is underway.
        let safe = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo:heading.leadingAnchor,constant:Self.margin),
            title.trailingAnchor.constraint(lessThanOrEqualTo:heading.trailingAnchor,constant:-Self.margin),
            title.centerYAnchor.constraint(equalTo:heading.centerYAnchor),
            heading.topAnchor.constraint(equalTo:safe.topAnchor,constant:4),
            heading.heightAnchor.constraint(greaterThanOrEqualToConstant:52),
            heading.heightAnchor.constraint(greaterThanOrEqualTo:title.heightAnchor),
            heading.leadingAnchor.constraint(equalTo:panel.leadingAnchor),
            heading.trailingAnchor.constraint(equalTo:panel.trailingAnchor),
            scroll.topAnchor.constraint(equalTo:panel.topAnchor),scroll.bottomAnchor.constraint(equalTo:panel.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo:panel.leadingAnchor),scroll.trailingAnchor.constraint(equalTo:panel.trailingAnchor),
            stack.topAnchor.constraint(equalTo:scroll.contentLayoutGuide.topAnchor),stack.bottomAnchor.constraint(equalTo:scroll.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo:scroll.contentLayoutGuide.leadingAnchor),stack.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor),
            bottom.leadingAnchor.constraint(equalTo:panel.leadingAnchor,constant:Self.margin - 2),
            bottom.trailingAnchor.constraint(equalTo:panel.trailingAnchor,constant:-Self.margin + 2),
            bottom.bottomAnchor.constraint(equalTo:safe.bottomAnchor,constant:-6)
        ])
        let swipe = UIPanGestureRecognizer(target:self,action:#selector(pan(_:)))
        swipe.delegate = self
        addGestureRecognizer(swipe)
        scroll.panGestureRecognizer.require(toFail:swipe)
        updateFilter()
        filterRows()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view:NavigationDrawer,_:UITraitCollection) in view.tint() }
        tint()
    }
    required init?(coder:NSCoder) { fatalError() }
    private static let margin:CGFloat = 26
    private func tint() { shade.layer.borderColor = TideTheme.tertiary.color.resolvedColor(with:traitCollection).withAlphaComponent(0.55).cgColor }

    private func caption(_ name:String) -> UILabel {
        let title = label(name,.caption,color:TideTheme.secondary)
        title.font = UIFontMetrics(forTextStyle:.subheadline).scaledFont(for:.face(ofSize:15,weight:.semibold))
        title.accessibilityTraits.insert(.header)
        return title
    }
    private func allConversations() -> UIButton {
        let all = button(L10n.string("All conversations",table:.common),nil,"history")
        all.configuration?.baseForegroundColor = TideTheme.reply.color
        let mark = UIImageView(image:UIImage(icon:"chevron.forward",withConfiguration:UIImage.SymbolConfiguration(pointSize:13,weight:.semibold)))
        mark.tintColor = TideTheme.reply.color
        all.install(mark)
        NSLayoutConstraint.activate([mark.trailingAnchor.constraint(equalTo:all.trailingAnchor,constant:-Self.margin - 5),
                                     mark.centerYAnchor.constraint(equalTo:all.centerYAnchor)])
        return all
    }
    /// Opens the search palette. It reads as the field it leads to.
    private func searchField() -> UIButton {
        let find = PressFeedbackButton(type:.custom)
        var look:UIButton.Configuration
        if #available(iOS 26,*) { look = .glass().typed } else { look = .gray().typed }
        look.cornerStyle = .capsule
        look.title = L10n.string("Search",table:.common)
        look.baseForegroundColor = TideTheme.reply.color
        look.contentInsets = .init(top:0,leading:18,bottom:0,trailing:18)
        find.configuration = look
        find.contentHorizontalAlignment = .leading
        find.accessibilityLabel = L10n.string("accessibility.navigation_drawer.search_conversations",table:.accessibility)
        find.heightAnchor.constraint(equalToConstant:TideTheme.bar).isActive = true
        find.setContentHuggingPriority(.defaultLow,for:.horizontal)
        find.addAction(UIAction { [weak self] _ in self?.pick("search") },for:.touchUpInside)
        return find
    }
    private func pick(_ id:String) {
        TouchFeedback.shared.play(id == "search" ? .expand : .confirm)
        // The next page is laid out while the panel still covers it, then that
        // same page slides back. Nothing of the last page is left to show through.
        choose?(id)
        carry()
        finish(false)
    }
    private func button(_ name:String,_ icon:String?,_ id:String) -> UIButton {
        let b = icon == nil ? DrawerThreadButton(type:.custom) : PressFeedbackButton(type:.custom)
        var c = UIButton.Configuration.plain().typed
        c.title = name
        c.image = icon == "bot" ? DotMark.row : icon.flatMap { glyph($0,withConfiguration:UIImage.SymbolConfiguration(pointSize:20,weight:.light)) }
        c.imagePadding = 16
        c.titleLineBreakMode = .byTruncatingTail
        c.baseForegroundColor = TideTheme.ink.color
        c.contentInsets = .init(top:6,leading:Self.margin - (icon == nil ? 0 : 2),bottom:6,trailing:Self.margin)
        c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFontMetrics(forTextStyle:.body).scaledFont(for:.face(ofSize:18))
            return attributes
        }
        b.tintColor = TideTheme.ink.color
        b.configuration = c
        b.accessibilityIdentifier = "drawer-" + id
        b.contentHorizontalAlignment = .leading
        b.heightAnchor.constraint(greaterThanOrEqualToConstant:icon == nil ? 48 : 52).isActive = true
        b.addAction(UIAction { [weak self] _ in self?.pick(id) },for:.touchUpInside)
        return b
    }
    private func updateFilter() {
        let choices = [("All",false),("Pinned",true)].map { name,value in
            UIAction(title:L10n.string(name,table:.common),state:pinnedOnly == value ? .on : .off) { [weak self] _ in
                guard let self else { return }
                pinnedOnly = value
                updateFilter()
                UIView.transition(with:rows,duration:0.2,options:.transitionCrossDissolve) { self.filterRows() }
            }
        }
        let menu = UIMenu(options:.singleSelection,children:choices)
        filter.unfold { menu }
        filter.accessibilityValue = L10n.string(pinnedOnly ? "Pinned" : "All",table:.common)
    }
    func setThreads(_ items:[ThreadLink]) {
        // Rebuilding the rows under a moving finger stops the scroll.
        guard items != threads else { return }
        threads = items
        filterRows()
    }
    private func filterRows() {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        filter.isHidden = threads.isEmpty
        for item in threads.filter({ !pinnedOnly || $0.pinned }).prefix(Self.recent) {
            let entry = button(item.title,nil,item.id)
            (entry as? DrawerThreadButton)?.configure { [weak self] view in self?.menu(for:item.id,from:view) }
            if item.pinned {
                entry.configuration?.image = glyph("pin",withConfiguration:UIImage.SymbolConfiguration(pointSize:13,weight:.regular))
                entry.configuration?.imagePlacement = .trailing
                entry.configuration?.imagePadding = 8
                entry.accessibilityValue = L10n.string("accessibility.navigation_drawer.pinned",table:.accessibility)
            }
            rows.addArrangedSubview(entry)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = UIEdgeInsets(top:safeAreaInsets.top + 78,left:0,bottom:safeAreaInsets.bottom + 72,right:0)
        if scroll.contentInset != inset {
            let atTop = scroll.contentOffset.y <= -scroll.contentInset.top + 1
            scroll.contentInset = inset
            if atTop, !scroll.isTracking, !scroll.isDecelerating { scroll.contentOffset.y = -inset.top }
        }
        if settle == nil, placed != bounds.size { place() }
    }
    private var placed = CGSize.zero
    private func place() {
        placed = bounds.size
        let shift = (width * progress).rounded()
        let full = CGRect(origin:.zero,size:bounds.size)
        reveal.frame = CGRect(x:0,y:0,width:shift,height:full.height)
        // A little slower than the page, so it reads as lying underneath.
        panel.frame = CGRect(x:(progress - 1) * width * 0.16,y:0,width:width,height:full.height)
        let radius = openRadius * progress
        let frame = full.offsetBy(dx:shift,dy:0)
        if let carried {
            carried.view.transform = CGAffineTransform(translationX:shift,y:0)
            carried.view.layer.cornerRadius = radius
            shade.frame = frame.offsetBy(dx:self.frame.minX,dy:self.frame.minY)
        } else {
            page?.frame = frame
            page?.layer.cornerRadius = radius
            shade.frame = frame
        }
        shade.layer.cornerRadius = radius
        let dark = traitCollection.userInterfaceStyle == .dark
        shade.backgroundColor = (dark ? UIColor(TideTheme.column) : .white).withAlphaComponent(0.55 * progress)
    }
    // Keep UIKit's real presentation hierarchy stationary. A cancelled pan,
    // detached window or full-screen presentation can only move this preview.
    private func enter() -> Bool {
        guard let base = host?.outermost.viewIfLoaded, base.window != nil,
              let preview = base.snapshotView(afterScreenUpdates:false) else { return false }
        frame = base.bounds
        autoresizingMask = [.flexibleWidth,.flexibleHeight]
        preview.isUserInteractionEnabled = false
        preview.accessibilityElementsHidden = true
        preview.clipsToBounds = true
        preview.layer.cornerCurve = .continuous
        page = preview
        insertSubview(preview,belowSubview:shade)
        base.addSubview(self)
        openRadius = base.safeAreaInsets.bottom > 0 ? 55 : 24
        placed = .zero
        place()
        return true
    }
    /// Swaps the still for the live page and lies underneath it. A page that
    /// presented something keeps the still, so its presentation is never moved.
    private func carry() {
        guard carried == nil else { return }
        guard !isHidden, let page, let base = superview, let stage = base.superview,
              base.window != nil, base === host?.outermost.viewIfLoaded, base.transform.isIdentity,
              let owner = host?.outermost, owner.presentedViewController == nil, !owner.isBeingDismissed else {
            superview?.bringSubviewToFront(self)
            return
        }
        settle?.stopAnimation(true)
        settle = nil
        UIView.performWithoutAnimation {
            page.removeFromSuperview()
            self.page = nil
            base.layoutIfNeeded()
            carried = (base,base.clipsToBounds)
            stage.insertSubview(self,belowSubview:base)
            frame = base.frame
            stage.insertSubview(shade,aboveSubview:base)
            base.clipsToBounds = true
            base.layer.cornerCurve = .continuous
            place()
        }
    }
    private func leave() {
        if let carried {
            carried.view.transform = .identity
            carried.view.layer.cornerRadius = 0
            carried.view.clipsToBounds = carried.clips
            addSubview(shade)
            self.carried = nil
        }
        page?.removeFromSuperview()
        page = nil
        removeFromSuperview()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window == nil, page != nil || carried != nil else { return }
        settle?.stopAnimation(true)
        settle = nil
        progress = 0
        isHidden = true
        leave()
    }
    override func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer else { return true }
        let v = pan.velocity(in:self)
        return abs(v.x) > 1.25 * abs(v.y)
    }
    override func accessibilityPerformEscape() -> Bool { finish(false); return true }

    func begin() {
        if let settle, settle.isRunning {
            let shift = shade.layer.presentation()?.frame.minX ?? shade.frame.minX
            settle.stopAnimation(true)
            self.settle = nil
            progress = max(0,min(1,shift / max(1,width)))
        }
        initial = progress
        if isHidden {
            UIView.performWithoutAnimation {
                guard enter() || (host == nil && superview != nil) else { return }
                isHidden = false
                place()
                // Resolve the first stack layout and scroll origin before the
                // spring captures its start frame, including on a cold launch.
                setNeedsLayout()
                layoutIfNeeded()
                panel.layoutIfNeeded()
                scroll.contentOffset.y = -scroll.contentInset.top
                scroll.layoutIfNeeded()
            }
            // The still was taken with a finger on the menu button and would
            // keep it pressed. The live page lets the button go by itself.
            carry()
        } else {
            place()
        }
    }
    func set(_ fraction:CGFloat) {
        progress = min(1,max(0,fraction))
        place()
    }
    func drive(_ pan:UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            TouchFeedback.shared.prepare()
            begin()
            fallthrough
        case .changed: set(initial + pan.translation(in:superview).x / max(1,width))
        case .ended:
            let speed = pan.velocity(in:superview).x
            set(initial + pan.translation(in:superview).x / max(1,width))
            let open = progress + speed / 2000 > 0.5
            if open != (initial > 0.5) { TouchFeedback.shared.play(.drawer,velocity:speed,distance:pan.translation(in:superview).x) }
            finish(open,speed:speed)
        case .cancelled,.failed: finish(initial > 0.5)
        default: break
        }
    }
    @objc private func pan(_ gesture:UIPanGestureRecognizer) { drive(gesture) }
    func finish(_ open:Bool,speed:CGFloat = 0) {
        guard open || !isHidden else { return }
        begin()
        guard !isHidden else { return }
        if UIAccessibility.isReduceMotionEnabled || window == nil {
            set(open ? 1 : 0)
            complete(open)
            return
        }
        let distance = width * ((open ? 1 : 0) - progress)
        let velocity = abs(distance) < 1 ? 0 : max(-12,min(12,speed / distance))
        let spring = UISpringTimingParameters(mass:1,stiffness:300,damping:35,initialVelocity:CGVector(dx:velocity,dy:0))
        let motion = UIViewPropertyAnimator(duration:0,timingParameters:spring)
        settle = motion
        motion.addAnimations { self.set(open ? 1 : 0) }
        motion.addCompletion { [weak self,weak motion] position in
            guard let self, let motion, settle === motion else { return }
            complete(position == .end && open)
        }
        motion.startAnimation()
    }
    private func complete(_ open:Bool) {
        settle = nil
        set(open ? 1 : 0)
        isHidden = !open
        if open { UIAccessibility.post(notification:.screenChanged,argument:heading.subviews.first) }
        else { leave() }
    }
}

private extension UIColor {
    convenience init(_ pigment:TideTheme.Pigment) { self.init { pigment.color.resolvedColor(with:$0) } }
}

private final class DrawerThreadButton: UIButton {
    private let glow = UIView()
    private var hovering = false
    func configure(_ subject:@escaping (UIView)->PeekMenu.Subject?) {
        glow.backgroundColor = .secondarySystemFill
        glow.isUserInteractionEnabled = false
        glow.layer.cornerCurve = .continuous
        glow.alpha = 0
        clipsToBounds = false
        insertSubview(glow,at:0)
        addGestureRecognizer(UIHoverGestureRecognizer(target:self,action:#selector(hover(_:))))
        PeekPress(on:self) { [weak self] _ in self.flatMap(subject) }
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
    private func menu(for id:String,from view:UIView)->PeekMenu.Subject? {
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
        return ConversationPeek.subject(item,archive:archive,host:host,from:view,items:items,open:{ [weak self] in self?.pick(item.id.uuidString) },refresh:refresh)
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

    @discardableResult static func present(_ item:LocalThread,archive:ChatArchive,host:UIViewController,from view:UIView,items:[PaletteItem],
                                           open:(()->Void)?,refresh:@escaping(LocalThread)->Void) -> PeekMenu? {
        subject(item,archive:archive,host:host,from:view,items:items,open:open,refresh:refresh).flatMap(PeekMenu.present)
    }

    static func subject(_ item:LocalThread,archive:ChatArchive,host:UIViewController,from view:UIView,items:[PaletteItem],
                        open:(()->Void)?,refresh:@escaping(LocalThread)->Void) -> PeekMenu.Subject? {
        guard item.locked != true,let current = try? archive.latestThreads().first(where:{ $0.id == item.id }),
              current.locked != true,current.updated == item.updated else { return nil }
        var actions = items
        if item.deleted == nil {
            actions.insert(PaletteItem("Lock chat") { [weak host] in
                Task { @MainActor in
                    guard let host else { return }
                    do {
                        guard try await LAContext().evaluatePolicy(.deviceOwnerAuthentication,localizedReason:L10n.string("Verify your identity to change the chat lock.", table: .common)),host.view.window != nil else { return }
                        var copy = item
                        copy.locked = true
                        save(copy,archive:archive,host:host,refresh:refresh)
                    } catch { failure(error,host) }
                }
            },at:min(2,actions.count))
        }
        let size = host.view.window?.bounds.size ?? host.view.bounds.size
        return .init(source:view,radius:28,items:actions,preview:ConversationCard(item,size:size,attachments:archive.attachments),open:open)
    }
}

/// The end of a conversation, drawn by the transcript's own rows so it looks the way it will when it opens.
private final class ConversationCard:UIView {
    private let fade = CAGradientLayer()
    init(_ item:LocalThread,size:CGSize,attachments:ChatAttachments) {
        let width = min(480,max(200,size.width-32)), most = min(420,size.height*0.44)
        super.init(frame:CGRect(x:0,y:0,width:width,height:most))
        backgroundColor = TideTheme.paper.color
        let bot = item.bot == true, plain = !bot && !item.belongsToDesk
        var y:CGFloat = 8
        let start = item.turns.lastIndex { $0.role == "user" } ?? max(0,item.turns.count-1)
        for turn in item.turns.dropFirst(start).prefix(4) where y < most {
            var shown = turn
            if shown.content.count > 1600 { shown.content = String(shown.content.prefix(1600)) }
            let text = turn.role == "assistant" ? MessageMarkdown.attributed(shown.content,font:plain ? .reply() : .face(forTextStyle:.body),ink:TideTheme.ink.color,
                                                                            cacheable:false,mathWidth:max(100,width * (plain ? 0.90 : 0.73) - 18)) : nil
            let cell = TurnCell(style:.default,reuseIdentifier:nil)
            cell.render(shown,formatted:text,cost:nil,above:false,below:false,showsTime:false,streaming:false,plainAnswer:plain,showDelivery:false,
                        retry:nil,attachments:attachments,onFile:{ _ in })
            cell.isUserInteractionEnabled = false
            let height = cell.contentView.systemLayoutSizeFitting(CGSize(width:width,height:0),withHorizontalFittingPriority:.required,verticalFittingPriority:.fittingSizeLevel).height
            cell.frame = CGRect(x:0,y:y,width:width,height:height)
            addSubview(cell)
            cell.layoutIfNeeded()
            y += height
        }
        if item.turns.isEmpty {
            let title = label(item.title,.prompt)
            title.frame = CGRect(x:20,y:16,width:width-40,height:44)
            addSubview(title)
            y = 68
        }
        bounds.size.height = min(most,y+14)
        guard y+14 > most else { return }
        // There is more than fits, so the last lines fade.
        fade.frame = bounds
        fade.colors = [UIColor.black.cgColor,UIColor.black.cgColor,UIColor.black.withAlphaComponent(0.12).cgColor]
        fade.locations = [0,0.8,1]
        let content = UIView(frame:bounds)
        subviews.forEach(content.addSubview)
        content.layer.mask = fade
        addSubview(content)
    }
    required init?(coder:NSCoder) { fatalError() }
}
