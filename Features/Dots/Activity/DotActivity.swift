import UIKit
import MetalKit
import CoreImage

private final class ProfileBridge: MTKView {
    private var pipeline: MTLRenderPipelineState?
    private var queue: MTLCommandQueue?
    private var values = SIMD4<Float>.zero

    static func make() -> ProfileBridge? {
        guard let device = MTLCreateSystemDefaultDevice(), let lib = device.makeDefaultLibrary(),
              let queue = device.makeCommandQueue() else { return nil }
        let spec = MTLRenderPipelineDescriptor()
        spec.vertexFunction = lib.makeFunction(name:"prismVertex")
        spec.fragmentFunction = lib.makeFunction(name:"profileBridge")
        spec.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor:spec) else { return nil }
        let bridge = ProfileBridge(frame:.zero,device:device)
        bridge.pipeline = pipeline
        bridge.queue = queue
        bridge.isOpaque = false
        bridge.backgroundColor = .clear
        bridge.clearColor = MTLClearColorMake(0,0,0,0)
        bridge.isUserInteractionEnabled = false
        bridge.isPaused = true
        bridge.isHidden = true
        return bridge
    }

    func render(anchor:CGPoint,r:CGFloat,distance:CGFloat,progress:CGFloat,speed:CGFloat) {
        frame = CGRect(x:anchor.x-2*r,y:anchor.y-r,width:4*r,height:4*r)
        isHidden = false
        values = SIMD4(4/Float(max(1,drawableSize.width)),Float(distance/r),Float(progress),Float(speed*0.08))
        draw()
    }

    override func draw(_ rect:CGRect) {
        guard let pipeline, let buffer = queue?.makeCommandBuffer(),
              let pass = currentRenderPassDescriptor,let target = currentDrawable,
              let encoder = buffer.makeRenderCommandEncoder(descriptor:pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&values,length:MemoryLayout<SIMD4<Float>>.stride,index:0)
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        encoder.endEncoding()
        buffer.present(target)
        buffer.commit()
    }
}

extension NativeWorkspace {
    func showDotActivity(status:String? = nil,source:UIView) {
        guard botMode, composing, !temporary, presentedViewController == nil else { return }
        view.endEditing(true)
        let page = DotActivityController(workspace:self)
        if let status { page.updateProgress(status) }
        var pane = false
        if #available(iOS 27.1,*), view.window?.rootViewController is DuoWorkspace {
            pane = view.bounds.width < (view.window?.bounds.width ?? 0) - 60
        }
        if pane { definesPresentationContext = true }
        if pane {
            _ = page.asPage()
            page.modalPresentationStyle = .overCurrentContext
        } else if UIAccessibility.isReduceMotionEnabled {
            page.modalPresentationStyle = .fullScreen
            page.modalTransitionStyle = .crossDissolve
        } else {
            // The name opens into its page, and the page closes into the name.
            page.modalPresentationStyle = .fullScreen
            page.preferredTransition = .zoom { [weak source] _ in source }
        }
        present(page, animated:true)
    }

    func dotActivityDidChange(_ status:String) {
        (presentedViewController as? DotActivityController)?.updateProgress(status)
    }

    func afterDotActivity(_ action:@escaping (NativeWorkspace)->Void) {
        if let page = presentedViewController as? DotActivityController {
            page.leave(action)
        } else {
            action(self)
        }
    }
}

/// A topic is one request and its actual response in this personal Dot's
/// transcript. Studio runs belong to other agents and must not appear here.
struct DotTopic {
    let request:LocalTurn
    var answer:LocalTurn?
    var bookmarked:Bool { request.bookmarked || answer?.bookmarked == true }
    var hasFiles:Bool { !request.files.isEmpty || answer?.files.isEmpty == false }

    static func timeline(_ turns:[LocalTurn]) -> [Self] {
        var items:[Self] = []
        for turn in turns {
            if turn.role == "user" { items.append(Self(request:turn)) }
            else if turn.role == "assistant", let last = items.indices.last, items[last].answer == nil {
                items[last].answer = turn
            }
        }
        return items.reversed()
    }

    var icon:String {
        if let file = (request.files.first ?? answer?.files.first) {
            return file.mime.hasPrefix("image/") ? "🖼️" : "📄"
        }
        let text = String(request.content.prefix(200)).lowercased()
        if let emoji = text.first(where:{ $0.unicodeScalars.first?.properties.isEmojiPresentation == true }) {
            return String(emoji)
        }
        for (icon,words) in [
            ("🎬",["presentation","slides","ppt","簡報","演示","動画","影片"]),
            ("📊",["report","chart","data","報告","报告","數據","数据"]),
            ("🔎",["research","search","audit","查","審","研究","検索"]),
            ("💻",["code","swift","python","程式","代码","開發"]),
            ("📚",["study","learn","教","学","學"]),
            ("📝",["write","draft","translate","寫","写","翻譯","翻译"])
        ] where words.contains(where:text.contains) { return icon }
        return "💬"
    }

    func preview(_ turn:LocalTurn) -> String {
        let text = String(turn.excerpt.prefix(360))
        let plain = MessageMarkdown.render(text,cacheable:false)
        return String(plain.characters).split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ")
    }
}

private final class DotActivityController:UIViewController,UITableViewDataSource,UITableViewDelegate {
    private enum Filter:String,CaseIterable {
        case timeline = "Timeline", bookmarks = "Bookmarks", files = "Files"
        var symbol:String { switch self { case .timeline: "clock"; case .bookmarks: "bookmark"; case .files: "paperclip" } }
    }
    private weak var workspace:NativeWorkspace?
    private let generation:UUID
    private var observation:Task<Void,Never>?
    private var progressText = L10n.string("dots.dot_activity.thinking", table: .dots)
    private var filter = Filter.timeline
    private var topics:[DotTopic] = []
    private let list = UITableView(frame:.zero,style:.plain)
    private let avatar = DotPortrait()
    private let avatarSize:CGFloat = 68
    private let edit = PressFeedbackButton(type:.custom)
    private let bridge = ProfileBridge.make()
    private let neck = CAShapeLayer()
    private let softened = CALayer()
    private var blurFrames:[CGImage] = []
    private static let renderer = CIContext(options:[.cacheIntermediates:false])

    // Precompute a small, alpha-preserving blur pyramid off the scroll path.
    // Padding keeps the soft contour intact even at the strongest defocus.
    private func preparePortrait(_ image:UIImage) {
        guard let source = image.cgImage else { return }
        let renderer = Self.renderer
        Task { [weak self] in
            let frames = await Task.detached(priority:.userInitiated) {
                let input = CIImage(cgImage:source)
                let w = input.extent.width
                let pad = ceil(w/3)
                let bounds = input.extent.insetBy(dx:-pad,dy:-pad)
                return (0...28).compactMap { level in
                    let progress = CGFloat(level)/28
                    let blur = min(1,progress/0.72)
                    let sigma = w * 0.083 * blur * blur * (3-2*blur)
                    // Attenuate the actual portrait before defocus. Overlaying
                    // black on blurred alpha leaves a bright fringe and splits
                    // the face in two when the island crosses the eyes.
                    let fade = max(0,min(1,(progress-0.32)/0.52))
                    let light = 1-fade*fade*(3-2*fade)
                    let shaded = input.applyingFilter("CIColorMatrix",parameters:[
                        "inputRVector":CIVector(x:light,y:0,z:0,w:0),
                        "inputGVector":CIVector(x:0,y:light,z:0,w:0),
                        "inputBVector":CIVector(x:0,y:0,z:light,w:0)
                    ])
                    return renderer.createCGImage(shaded.applyingGaussianBlur(sigma:sigma),from:bounds)
                }
            }.value
            self?.blurFrames = frames
            self?.updateMerge()
        }
    }
    private let profile = UIView()
    private let name = label("",.title)
    private let glow = CAGradientLayer()
    private var toolbarTop:NSLayoutConstraint!
    private let filterButton = PressFeedbackButton(type:.system)
    private let menuButton = PressFeedbackButton(type:.system)

    func updateProgress(_ text:String) {
        guard !text.isEmpty, text != progressText else { return }
        progressText = text
        guard isViewLoaded, let current = topics.first, let active = workspace?.thread?.turns.last,
              current.answer?.id == active.id, workspace?.streamTask != nil else { return }
        let path = IndexPath(row:0,section:0)
        guard list.cellForRow(at:path) != nil else { return }
        UIView.performWithoutAnimation { list.reloadRows(at:[path],with:.none) }
    }

    init(workspace:NativeWorkspace) {
        self.workspace = workspace
        generation = workspace.generation
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "dot.activity"
        view.backgroundColor = TideTheme.paper.color
        glow.type = .radial
        glow.startPoint = CGPoint(x:0.5,y:0.3)
        glow.endPoint = CGPoint(x:1.12,y:1)
        view.layer.addSublayer(glow)
        view.install(list)
        list.backgroundColor = .clear
        list.contentInsetAdjustmentBehavior = .never
        list.separatorStyle = .none
        list.estimatedRowHeight = 118
        list.dataSource = self
        list.delegate = self
        list.register(DotTopicCell.self,forCellReuseIdentifier:"topic")
        list.register(DotActivityEmptyCell.self,forCellReuseIdentifier:"empty")
        let width = list.widthAnchor.constraint(equalTo:view.safeAreaLayoutGuide.widthAnchor)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo:view.topAnchor),list.bottomAnchor.constraint(equalTo:view.bottomAnchor),
            list.centerXAnchor.constraint(equalTo:view.safeAreaLayoutGuide.centerXAnchor),
            list.widthAnchor.constraint(lessThanOrEqualToConstant:720),width
        ])
        makeProfile()
        makeToolbar()
        // Keep the live account watermark above task previews, including
        // updates received while the activity surface is visible.
        if let workspace, workspace.markTask != nil {
            view.install(workspace.watermark)
            workspace.watermark.pinEdges(to:view)
        }
        reload()
        NotificationCenter.default.addObserver(self,selector:#selector(close),name:IntelligencePolicy.changed,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(close),name:UIApplication.didEnterBackgroundNotification,object:nil)
        if let stream = workspace?.streamTask {
            observation = Task { [weak self] in
                await stream.value
                guard let self, !Task.isCancelled else { return }
                reload()
            }
        }
    }

    override func viewDidDisappear(_ animated:Bool) {
        super.viewDidDisappear(animated)
        observation?.cancel()
        if let workspace, workspace.watermark.superview === view {
            workspace.view.install(workspace.watermark)
            workspace.watermark.pinEdges(to:workspace.view)
        }
    }

    private func makeProfile() {
        let person = BotProfile.current
        avatar.display(person,size:avatarSize)
        avatar.contentMode = .scaleAspectFit
        name.text = person.name
        name.textAlignment = .center
        name.accessibilityTraits.insert(.header)

        edit.accessibilityIdentifier = "dot.activity.edit"
        edit.accessibilityLabel = L10n.string("accessibility.dot_activity.customize_dot", table: .accessibility)
        edit.addAction(UIAction { [weak self] _ in self?.leave { $0.showDotEditor() } },for:.touchUpInside)
        let glyphView = UIVisualEffectView(effect:glassMaterial(interactive:true))
        glyphView.isUserInteractionEnabled = false
        glyphView.clipsToBounds = true
        if #available(iOS 26,*) { glyphView.cornerConfiguration = .capsule() }
        else { glyphView.layer.cornerRadius = 16 }
        let pencil = UIImageView(image:UIImage(icon:"pencil",withConfiguration:UIImage.SymbolConfiguration(pointSize:16,weight:.semibold)))
        pencil.contentMode = .center
        pencil.tintColor = .label
        glyphView.contentView.install(pencil)
        pencil.pinEdges(to:glyphView.contentView)
        profile.install(avatar)
        if let image = avatar.image { preparePortrait(image) }
        softened.isHidden = true
        profile.layer.addSublayer(softened)
        neck.fillColor = UIColor.black.cgColor
        profile.layer.insertSublayer(neck,below:avatar.layer)
        if let bridge { profile.insertSubview(bridge,belowSubview:avatar) }
        profile.install(name)
        let entry = personalityButton { [weak self] in self?.leave { $0.presentPersonality() } }
        let journal = GlyphButton("dot.journal",L10n.string("dots.dot_activity.journal", table: .dots)) { [weak self] in
            self?.leave { $0.showDotJournal(source:nil) }
        }
        journal.accessibilityIdentifier = "dot.journal"
        let history = GlyphButton("clock.arrow.circlepath",L10n.string("dots.dot_activity.calls", table: .dots)) { [weak self] in
            guard let self,let workspace = self.workspace else { return }
            DotCalls.shared.history(from:self,workspace:workspace)
        }
        history.accessibilityIdentifier = "dot.calls"
        let group = UIStackView(arrangedSubviews:[entry,journal,history])
        group.spacing = 10
        journal.widthAnchor.constraint(equalToConstant:44).isActive = true
        history.widthAnchor.constraint(equalToConstant:44).isActive = true
        profile.install(group)
        profile.install(edit)
        edit.install(glyphView)
        NSLayoutConstraint.activate([
            avatar.topAnchor.constraint(equalTo:profile.topAnchor),avatar.centerXAnchor.constraint(equalTo:profile.centerXAnchor),
            avatar.widthAnchor.constraint(equalToConstant:avatarSize),avatar.heightAnchor.constraint(equalToConstant:avatarSize),
            name.topAnchor.constraint(equalTo:avatar.bottomAnchor,constant:12),group.topAnchor.constraint(equalTo:name.bottomAnchor,constant:12),
            group.centerXAnchor.constraint(equalTo:profile.centerXAnchor),
            group.bottomAnchor.constraint(equalTo:profile.bottomAnchor,constant:-14),
            name.leadingAnchor.constraint(equalTo:profile.leadingAnchor,constant:24),name.trailingAnchor.constraint(equalTo:profile.trailingAnchor,constant:-24),
            edit.widthAnchor.constraint(equalToConstant:44),edit.heightAnchor.constraint(equalToConstant:44),
            edit.centerXAnchor.constraint(equalTo:avatar.trailingAnchor,constant:-6),edit.centerYAnchor.constraint(equalTo:avatar.bottomAnchor,constant:-6),
            glyphView.centerXAnchor.constraint(equalTo:edit.centerXAnchor),glyphView.centerYAnchor.constraint(equalTo:edit.centerYAnchor),
            glyphView.widthAnchor.constraint(equalToConstant:32),glyphView.heightAnchor.constraint(equalToConstant:32)
        ])
    }

    private func makeToolbar() {
        let back = GlyphButton("chevron.backward","Back") { [weak self] in self?.close() }
        back.accessibilityIdentifier = "dot.activity.close"
        let bar = UIVisualEffectView(effect:glassMaterial())
        bar.clipsToBounds = true
        if #available(iOS 26,*) { bar.cornerConfiguration = .capsule() }
        else { bar.layer.cornerRadius = 22 }
        if bar.effect == nil { bar.backgroundColor = .secondarySystemBackground }
        let actions = UIStackView(arrangedSubviews:[filterButton,menuButton])
        actions.distribution = .fillEqually
        bar.contentView.install(actions)
        actions.pinEdges(to:bar.contentView)
        let symbols = UIImage.SymbolConfiguration(pointSize:18,weight:.medium)
        for (button,id,title,icon) in [(filterButton,"filter","Filter","line.3.horizontal.decrease"),(menuButton,"menu","More","ellipsis")] {
            button.accessibilityIdentifier = "dot.activity."+id
            button.accessibilityLabel = L10n.string(title, table: .common)
            button.tintColor = TideTheme.ink.color
            button.setImage(UIImage(icon:icon,withConfiguration:symbols),for:.normal)
            button.showsMenuAsPrimaryAction = id == "menu"
        }
        view.install(back)
        view.install(bar)
        toolbarTop = back.topAnchor.constraint(equalTo:view.safeAreaLayoutGuide.topAnchor,constant:16)
        NSLayoutConstraint.activate([
            toolbarTop,
            back.leadingAnchor.constraint(equalTo:list.leadingAnchor,constant:20),
            bar.trailingAnchor.constraint(equalTo:list.trailingAnchor,constant:-20),bar.centerYAnchor.constraint(equalTo:back.centerYAnchor),
            bar.widthAnchor.constraint(equalToConstant:96),bar.heightAnchor.constraint(equalToConstant:44)
        ])
        // The portrait scrolls with the topics. A soft edge spanning the
        // toolbar would dim the character even when the list is at rest.
        if #available(iOS 26,*) { list.topEdgeEffect.isHidden = true }
    }

    private func reload() {
        guard let workspace, workspace.generation == generation else { close(); return }
        topics = DotTopic.timeline(workspace.thread?.turns ?? []).filter {
            switch filter { case .timeline: true; case .bookmarks: $0.bookmarked; case .files: $0.hasFiles }
        }
        filterButton.accessibilityValue = L10n.string(filter.rawValue, table: .common)
        filterButton.tintColor = filter == .timeline ? TideTheme.ink.color : .systemBlue
        let filters = UIMenu(options:.singleSelection,children:Filter.allCases.map { choice in
            UIAction(title:L10n.string(choice.rawValue, table: .common),image:UIImage(icon:choice.symbol),state:choice == filter ? .on : .off) { [weak self] _ in
                guard let self, choice != filter else { return }
                filter = choice
                reload()
                list.setContentOffset(CGPoint(x:0,y:-list.adjustedContentInset.top),animated:!UIAccessibility.isReduceMotionEnabled)
            }
        })
        filterButton.unfold { filters }
        menuButton.menu = UIMenu(children:[
            UIAction(title:L10n.string("dots.dot_activity.journal", table: .dots),image:DotJournalGlyph.image(pointSize: 17, weight: .regular)) { [weak self] _ in self?.leave { $0.showDotJournal(source:nil) } },
            UIAction(title:L10n.string("dots.dot_activity.checkpoints", table: .dots),image:UIImage(icon:"clock.arrow.circlepath")) { [weak self] _ in self?.leave { $0.showDotCheckpoints(source:nil) } },
            UIAction(title:L10n.string("dots.dot_activity.customize_dot", table: .dots),image:UIImage(icon:"pencil")) { [weak self] _ in self?.leave { $0.showDotEditor() } },
            UIAction(title:L10n.string("dots.dot_activity.voice_conversation", table: .dots),image:UIImage(icon:"phone"),attributes:workspace.canTalk ? [] : .disabled) { [weak self] _ in self?.leave { $0.startConversation() } },
            UIAction(title:L10n.string("dots.dot_activity.effort", table: .dots),image:UIImage(icon:"slider.horizontal.3")) { [weak self] _ in self?.leave { $0.dock.begin?() } },
            UIMenu(title:L10n.string("dots.dot_activity.conversation", table: .dots),image:UIImage(icon:"bubble.left.and.bubble.right"),children:workspace.conversationMenu().children)
        ])
        list.reloadData()
    }

    private var duoHeaderCenterY:CGFloat? { (workspace?.parent as? HomeController)?.duoHeaderCenterY }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        if let center = duoHeaderCenterY {
            toolbarTop.constant = center - view.safeAreaInsets.top - TideTheme.hit / 2
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glow.frame = view.bounds
        glow.colors = [UIColor.systemCyan.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.13 : 0.08).cgColor,UIColor.clear.cgColor]
        CATransaction.commit()
        let width = list.bounds.width
        guard width > 0 else { return }
        // A narrow pane needs a second row to keep the edit badge clear of the menu.
        let portraitTop:CGFloat
        if let center = duoHeaderCenterY {
            portraitTop = width < 326 ? center + TideTheme.hit / 2 + 8 : center - avatarSize / 2
        } else {
            portraitTop = view.safeAreaInsets.top + (width < 326 ? 68 : 16)
        }
        let inset = UIEdgeInsets(top:portraitTop,left:0,bottom:view.safeAreaInsets.bottom+12,right:0)
        if list.contentInset != inset {
            let atTop = list.contentOffset.y <= -list.contentInset.top + 1
            list.contentInset = inset
            if atTop { list.contentOffset.y = -inset.top }
        }
        let height = profile.systemLayoutSizeFitting(CGSize(width:width,height:0),withHorizontalFittingPriority:.required,verticalFittingPriority:.fittingSizeLevel).height
        let size = CGSize(width:width,height:ceil(height))
        if profile.bounds.size != size || list.tableHeaderView == nil {
            profile.frame = CGRect(origin:.zero,size:size)
            list.tableHeaderView = profile
        }
        updateMerge()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateMerge()
    }

    // All geometry is in the profile's coordinate space. No timed animation
    // can outlive the pan or fight an interactive reversal.
    private func updateMerge() {
        guard profile.window != nil, avatar.bounds.height > 0 else { return }
        let safe = view.safeAreaInsets.top
        let anchor = profile.convert(CGPoint(x:view.bounds.midX,y:safe * 0.52),from:view)
        let r = avatar.bounds.height / 2
        let delta = avatar.center.y - anchor.y
        let island = traitCollection.userInterfaceIdiom == .phone && safe > 54 &&
            view.bounds.height > view.bounds.width && abs(anchor.x-avatar.center.x) < r &&
            !UIAccessibility.isReduceMotionEnabled
        // Like Telegram ProfileCollapse, solve the centre, radius and shade
        // independently from travel. Never paint the bridge over the face.
        func smooth(_ x:CGFloat) -> CGFloat {
            let t = max(0,min(x,1))
            return t*t*(3-2*t)
        }
        // The Duo toolbar can sit close to the physical top. Do not start
        // collapsing the portrait or hiding its edit badge while at rest.
        let restingDistance = list.adjustedContentInset.top + r - safe * 0.52
        let range = duoHeaderCenterY == nil ? r*2.25 : min(r*2.25,max(1,restingDistance))
        let p = min(1,max(0,1 - delta / range))
        let speed = min(1,abs(list.panGestureRecognizer.velocity(in:list).y)/2200)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        edit.alpha = 1-smooth(p*3)
        edit.isUserInteractionEnabled = edit.alpha > 0.5
        neck.path = nil
        softened.isHidden = true
        avatar.isHidden = island && p >= 1
        guard island, p > 0, p < 1 else {
            bridge?.isHidden = true
            avatar.transform = .identity
            return
        }
        let reach = delta*(1-0.35*smooth(p))
        let radius = pow(1-p,0.52)
        let xOffset = (anchor.x-avatar.center.x)*p
        let transform = CGAffineTransform(translationX:xOffset,y:reach-delta).scaledBy(x:radius,y:radius)
        if blurFrames.isEmpty {
            avatar.transform = transform
        } else {
            avatar.isHidden = true
            softened.isHidden = false
            let defocus = p
            let blurred = blurFrames[Int((defocus * CGFloat(blurFrames.count-1)).rounded())]
            let side = 2*r*CGFloat(blurred.width)/CGFloat(avatar.image?.cgImage?.width ?? blurred.width)
            softened.bounds = CGRect(x:0,y:0,width:side,height:side)
            softened.position = avatar.center
            softened.setAffineTransform(transform)
            softened.contents = blurred
        }
        let join = smooth((p-0.17)/0.21)*(1-smooth((p-0.79)/0.21))
        if let bridge {
            bridge.render(anchor:anchor,r:r,distance:reach,progress:p,speed:speed)
            return
        }
        let x = anchor.x, top = anchor.y, y = top+reach
        let w = r*radius*0.73, foot = r*join
        let mid = (top+y)/2
        let path = UIBezierPath()
        path.move(to:CGPoint(x:x-foot,y:top))
        path.addCurve(to:CGPoint(x:x-w,y:y),controlPoint1:CGPoint(x:x-foot*0.23,y:mid),controlPoint2:CGPoint(x:x-w,y:mid))
        path.addLine(to:CGPoint(x:x+w,y:y))
        path.addCurve(to:CGPoint(x:x+foot,y:top),controlPoint1:CGPoint(x:x+w,y:mid),controlPoint2:CGPoint(x:x+foot*0.23,y:mid))
        path.close()
        neck.path = path.cgPath
        neck.opacity = Float(join)
    }

    @objc private func close() { leave { _ in } }
    override func accessibilityPerformEscape() -> Bool { close(); return true }
    func leave(_ action:@escaping (NativeWorkspace)->Void) {
        guard !isBeingDismissed else { return }
        dismiss(animated:true) { [weak workspace,generation] in
            guard let workspace, workspace.generation == generation else { return }
            action(workspace)
        }
    }
    func tableView(_ tableView:UITableView,numberOfRowsInSection section:Int)->Int { max(1,topics.count) }
    func tableView(_ tableView:UITableView,cellForRowAt path:IndexPath)->UITableViewCell {
        if topics.isEmpty {
            let cell = tableView.dequeueReusableCell(withIdentifier:"empty",for:path) as! DotActivityEmptyCell
            let filtered = filter != .timeline
            cell.configure(filtered:filtered,space:list.bounds.height-list.adjustedContentInset.top-profile.bounds.height) { [weak self] in
                guard let self else { return }
                if filtered { filter = .timeline; reload() }
                else { leave { $0.dock.textView.becomeFirstResponder() } }
            }
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier:"topic",for:path) as! DotTopicCell
        let topic = topics[path.row]
        let active = path.row == 0 && workspace?.streamTask != nil && topic.answer?.id == workspace?.thread?.turns.last?.id
        var detail = active ? progressText : topic.answer?.failed == true ? L10n.string("dots.dot_activity.reply_interrupted", table: .dots) : topic.answer.map(topic.preview) ?? ""
        if let ms = topic.request.at {
            let date = Date(timeIntervalSince1970:Double(ms)/1000)
            let time = date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time:.shortened)
            detail = detail.isEmpty ? time : time + " · " + detail
        }
        cell.configure(title:topic.request.localTopic ?? topic.preview(topic.request),detail:detail,icon:topic.icon,last:path.row == topics.count-1,active:active)
        return cell
    }
    func tableView(_ tableView:UITableView,didSelectRowAt path:IndexPath) {
        tableView.deselectRow(at:path,animated:true)
        guard topics.indices.contains(path.row) else { return }
        let topic = topics[path.row]
        let target = filter == .bookmarks && topic.answer?.bookmarked == true ? topic.answer?.id : topic.request.id
        leave { room in
            guard let index = room.thread?.turns.firstIndex(where:{ $0.id == target }) else { return }
            room.revealMessage(index)
        }
    }
}

private final class DotActivityEmptyCell:UITableViewCell {
    private let heading = label("",.prompt)
    private let detail = label("Send a message or add a file.",.aside,color:TideTheme.secondary)
    private let button = PressFeedbackButton(type:.system)
    private var tap:(()->Void)?
    private var top:NSLayoutConstraint!

    override init(style:UITableViewCell.CellStyle,reuseIdentifier:String?) {
        super.init(style:style,reuseIdentifier:reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        isAccessibilityElement = false
        heading.textAlignment = .center
        detail.textAlignment = .center
        button.accessibilityIdentifier = "dot.activity.start"
        button.addAction(UIAction { [weak self] _ in self?.tap?() },for:.touchUpInside)
        heading.font = TideTheme.serif(24,.regular,.title2)
        let sketch = InkSketch(.clock,side:104)
        let stack = UIStackView(arrangedSubviews:[sketch,heading,detail,button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 6
        stack.setCustomSpacing(16,after:sketch)
        stack.setCustomSpacing(22,after:detail)
        contentView.install(stack)
        top = stack.topAnchor.constraint(equalTo:contentView.topAnchor)
        NSLayoutConstraint.activate([
            top,stack.leadingAnchor.constraint(equalTo:contentView.leadingAnchor,constant:24),
            stack.trailingAnchor.constraint(equalTo:contentView.trailingAnchor,constant:-24),
            stack.bottomAnchor.constraint(equalTo:contentView.bottomAnchor,constant:-24),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant:44)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }
    func configure(filtered:Bool,space:CGFloat,action:@escaping ()->Void) {
        tap = action
        top.constant = min(148,max(28,(space-274)*0.34))
        heading.text = L10n.string(filtered ? "No results":"No activity yet", table: .common)
        detail.isHidden = filtered
        var config:UIButton.Configuration
        if #available(iOS 26,*) { config = .glass().typed }
        else { config = .gray().typed }
        config.baseForegroundColor = TideTheme.ink.color
        config.image = UIImage(icon:filtered ? "clock":"square.and.pencil")
        config.imagePadding = 8
        config.title = L10n.string(filtered ? "Timeline":"Write a message", table: .common)
        config.cornerStyle = .capsule
        config.contentInsets = .init(top:10,leading:18,bottom:10,trailing:18)
        button.configuration = config
    }
}

private final class DotTopicCell:UITableViewCell {
    private let title = label("",.list)
    private let detail = label("",.aside,color:TideTheme.secondary)
    private let icon = UILabel()
    private let rule = UIView()
    private let progress = UIActivityIndicatorView(style:.medium)
    override init(style:UITableViewCell.CellStyle,reuseIdentifier:String?) {
        super.init(style:style,reuseIdentifier:reuseIdentifier)
        backgroundColor = .clear
        setWorkspaceSelection(true)
        isAccessibilityElement = true
        accessibilityTraits = .button
        title.font = .face(forTextStyle:.headline)
        title.numberOfLines = 1
        detail.numberOfLines = 2
        let reply = UIStackView(arrangedSubviews:[progress,detail])
        reply.spacing = 6
        reply.alignment = .center
        let text = UIStackView(arrangedSubviews:[title,reply])
        text.axis = .vertical
        text.spacing = 6
        icon.textAlignment = .center
        icon.font = .face(ofSize:27)
        icon.layer.cornerRadius = 12
        icon.clipsToBounds = true
        icon.backgroundColor = .tertiarySystemFill
        rule.backgroundColor = .quaternaryLabel
        [text,icon,rule].forEach(contentView.install)
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo:contentView.topAnchor,constant:22),text.bottomAnchor.constraint(equalTo:contentView.bottomAnchor,constant:-22),
            text.leadingAnchor.constraint(equalTo:contentView.leadingAnchor,constant:24),text.trailingAnchor.constraint(equalTo:icon.leadingAnchor,constant:-18),
            icon.trailingAnchor.constraint(equalTo:contentView.trailingAnchor,constant:-24),icon.centerYAnchor.constraint(equalTo:contentView.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant:48),icon.heightAnchor.constraint(equalToConstant:48),
            rule.leadingAnchor.constraint(equalTo:text.leadingAnchor),rule.trailingAnchor.constraint(equalTo:icon.trailingAnchor),
            rule.heightAnchor.constraint(equalToConstant:0.5),rule.bottomAnchor.constraint(equalTo:contentView.bottomAnchor)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }
    func configure(title:String,detail:String,icon:String,last:Bool,active:Bool = false) {
        self.title.text = title
        if active { progress.startAnimating() } else { progress.stopAnimating() }
        progress.isHidden = !active
        self.detail.text = detail
        self.detail.isHidden = detail.isEmpty
        self.icon.text = icon
        rule.isHidden = last
        accessibilityLabel = [title,detail].filter { !$0.isEmpty }.joined(separator:", ")
    }
}
