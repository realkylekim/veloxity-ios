import QuickLook
import SwiftUI
import UIKit

/// One line of a conversation: what the bubble shows, and what stands around it.
struct MeshLine:Equatable {
    var turn:LocalTurn
    var name:String?
    var fate:String?
    var writing = false
}

/// A conversation in StarMesh. Bubbles, composer, pictures, camera and commands are the ones of Chat.
class MeshTranscript:UIViewController,UITableViewDataSource,UITableViewDelegate,UITextViewDelegate,UIGestureRecognizerDelegate,QLPreviewControllerDataSource {
    let hub = StarMesh.shared.hub
    let way:MeshWay
    let table = TranscriptTable(frame:.zero,style:.plain), dock = GlassInput(), media = MediaSelection()
    private(set) var lines:[MeshLine] = []
    var drafts:[DraftFile] = []
    var flight:MessageFlight?
    /// Answers of a model run over the page. Between people everyone has a bubble.
    var articles:Bool { false }
    var store:ChatAttachments? { nil }
    private let status = label("",.meta,color:TideTheme.secondary)
    private var bar:UIViewController!, panel:UIViewController!, blank:UIViewController!
    private var trailX:NSLayoutConstraint?, trailY:NSLayoutConstraint?, floor:NSLayoutConstraint!, wide:NSLayoutConstraint!, sides:[NSLayoutConstraint] = []
    private weak var lifted:MessageActions?
    private var previewing:URL?
    private var openingBottom:NSLayoutConstraint?, openingRest:NSLayoutConstraint?
    private var bottomInset = CGFloat(0)

    init(_ way:MeshWay) { self.way = way; super.init(nibName:nil,bundle:nil) }
    required init?(coder:NSCoder) { fatalError() }

    // MARK: For the pages

    func header() -> AnyView { AnyView(EmptyView()) }
    /// The one button of the page, across from the way back.
    func corner() -> AnyView? { nil }
    /// Stands where the composer would be, while nothing can be written.
    func footer() -> AnyView { AnyView(EmptyView()) }
    /// Fills the page until there is a first line.
    func opening() -> AnyView { AnyView(EmptyView()) }
    /// Scrollable opening pages need a finite viewport above the composer.
    var fillsOpening:Bool { false }
    var writable:Bool { true }
    var busy:Bool { false }
    func content() -> [MeshLine] { [] }
    func commands(_ index:Int) -> [PaletteItem] { [] }
    func quote(_ index:Int) {}
    func portrait(_ file:LocalAttachment,_ line:MeshLine) -> UIView? { nil }
    func openFile(_ file:LocalAttachment) {}
    func send() {}

    // MARK: Page

    private func host(_ view:AnyView,intrinsic:Bool = true) -> UIViewController {
        let made = UIHostingController(rootView:view.environment(\.meshWay,way).foregroundStyle(SheetKit.ink).tint(SheetKit.tint).typed())
        made.view.backgroundColor = .clear
        if intrinsic { made.sizingOptions = .intrinsicContentSize }
        made.safeAreaRegions = []
        addChild(made); self.view.install(made.view); made.didMove(toParent:self)
        return made
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.install(table)
        sides = [table.leadingAnchor.constraint(equalTo:view.safeAreaLayoutGuide.leadingAnchor),view.safeAreaLayoutGuide.trailingAnchor.constraint(equalTo:table.trailingAnchor)]
        NSLayoutConstraint.activate(sides + [table.topAnchor.constraint(equalTo:view.topAnchor),table.bottomAnchor.constraint(equalTo:view.bottomAnchor)])
        table.backgroundColor = .clear; table.separatorStyle = .none; table.dataSource = self; table.delegate = self
        table.contentInsetAdjustmentBehavior = .never; table.keyboardDismissMode = .interactive
        table.rowHeight = UITableView.automaticDimension; table.estimatedRowHeight = 58
        table.cellLayoutMarginsFollowReadableWidth = true
        table.chatting = true; table.anchorLatest = true
        blank = host(opening(),intrinsic:!fillsOpening); bar = host(header()); panel = host(footer())
        view.install(status); view.install(dock)
        status.numberOfLines = 0; status.textAlignment = .center
        dock.compactBot = true; dock.updateBotLayout(); dock.offersCommands = false
        dock.accessibilityIdentifier = "meshComposer"
        dock.textView.delegate = self
        dock.perform = { [weak self] in self?.send() }
        dock.revealReply = { [weak self] id in self?.reveal(id) }
        dock.add.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            media.availableSlots = 8 - drafts.count
            media.showMenu(over:self,anchor:dock.add,includePlugins:false) {}
        },for:.touchUpInside)
        media.host = self
        dock.onPaste = { [weak self] file in self?.media.receive?(file) }
        media.receive = { [weak self] file in guard let self, drafts.count < 8 else { return }; drafts.append(file); updateDock() }
        table.tideEdges(top:[bar.view],bottom:[dock])
        if !articles { table.installTimelineGesture(identity:bar.view) }
        let press = UILongPressGestureRecognizer(target:self,action:#selector(hold(_:)))
        press.delegate = self
        table.addGestureRecognizer(press)
        let safe = view.safeAreaLayoutGuide; wide = dock.widthAnchor.constraint(equalTo:safe.widthAnchor,constant:-24)
        wide.priority = .init(999)
        floor = dock.bottomAnchor.constraint(equalTo:view.keyboardLayoutGuide.topAnchor,constant:-4)
        NSLayoutConstraint.activate([
            bar.view.topAnchor.constraint(equalTo:safe.topAnchor),bar.view.leadingAnchor.constraint(equalTo:safe.leadingAnchor),bar.view.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            blank.view.topAnchor.constraint(equalTo:bar.view.bottomAnchor,constant:8),blank.view.leadingAnchor.constraint(equalTo:safe.leadingAnchor),blank.view.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            wide,dock.widthAnchor.constraint(lessThanOrEqualToConstant:756),dock.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            floor,
            status.leadingAnchor.constraint(equalTo:dock.leadingAnchor,constant:16),status.trailingAnchor.constraint(equalTo:dock.trailingAnchor,constant:-16),
            status.bottomAnchor.constraint(equalTo:dock.topAnchor,constant:-8),
            panel.view.leadingAnchor.constraint(equalTo:safe.leadingAnchor),panel.view.trailingAnchor.constraint(equalTo:safe.trailingAnchor),panel.view.bottomAnchor.constraint(equalTo:safe.bottomAnchor)
        ])
        if fillsOpening {
            // GeometryReader's ideal size is 10 points. Give the scrollable opening the
            // spare height instead of stretching the bottom-aligned composer stack.
            blank.view.setContentHuggingPriority(.init(1),for:.vertical)
            blank.view.setContentCompressionResistancePriority(.init(1),for:.vertical)
            let compact = dock.heightAnchor.constraint(equalToConstant:TideTheme.inputHeight)
            // The editor's measured height (999) wins for multiline text and Dynamic Type.
            compact.priority = .init(500)
            compact.isActive = true
            openingBottom = blank.view.bottomAnchor.constraint(equalTo:status.topAnchor,constant:-4)
            openingRest = blank.view.bottomAnchor.constraint(equalTo:panel.view.topAnchor,constant:-12)
            openingBottom?.isActive = writable
            openingRest?.isActive = !writable
        }
        if let corner = corner() {
            let button = host(corner).view!
            trailX = button.centerXAnchor.constraint(equalTo:view.leftAnchor); trailY = button.centerYAnchor.constraint(equalTo:view.topAnchor)
            NSLayoutConstraint.activate([trailX!,trailY!,button.widthAnchor.constraint(equalToConstant:TideTheme.hit),button.heightAnchor.constraint(equalToConstant:TideTheme.hit)])
        }
        updateDock()
    }
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let place = way.seat.place, space = workspaceSpacing, writing = view.keyboardLayoutGuide.layoutFrame.minY < view.safeAreaLayoutGuide.layoutFrame.maxY - 1
        // The same margins as the composer and the lines of Chat.
        wide.constant = -2 * (writing || place.beside ? space.composer : space.dock)
        for side in sides { side.constant = space.reading }
        trailX?.constant = place.corner.x; trailY?.constant = place.corner.y
        // At rest the composer ends where the tabs beside it end.
        floor.constant = writing ? -8 : place.beside ? -4 : place.foot
    }
    /// What the network changed is drawn from here. Reading it is what asks for the next call.
    override func updateProperties() {
        super.updateProperties()
        guard isViewLoaded else { return }
        if dock.isHidden == writable { dock.isHidden = !writable; view.setNeedsLayout() }
        panel.view.isHidden = writable
        if let openingBottom, let openingRest, openingBottom.isActive != writable {
            NSLayoutConstraint.deactivate([openingBottom,openingRest])
            (writable ? openingBottom : openingRest).isActive = true
        }
        show(content())
        if let trailX, trailX.constant != way.seat.place.corner.x { view.setNeedsLayout() }
    }
    func refresh() { setNeedsUpdateProperties() }
    private func show(_ next:[MeshLine]) {
        blank.view.isHidden = !next.isEmpty
        guard next != lines else { return }
        let old = lines
        lines = next
        guard old.map(\.turn.id) == next.map(\.turn.id), table.window != nil else {
            table.reloadData()
            table.layoutIfNeeded()
            return
        }
        let changed = next.indices.filter { old[$0] != next[$0] }.map { IndexPath(row:$0,section:0) }
        UIView.performWithoutAnimation { table.reconfigureRows(at:changed); table.layoutIfNeeded() }
    }
    func updateDock() {
        dock.setAttachments(drafts) { [weak self] at in guard let self, drafts.indices.contains(at) else { return }; drafts.remove(at:at); updateDock() }
        dock.update(editing:true,recording:busy)
    }
    func say(_ trouble:String) { status.text = trouble; if !trouble.isEmpty { UIAccessibility.post(notification:.announcement,argument:trouble) } }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let floor = writable ? dock.frame.minY - (status.text?.isEmpty == false ? status.bounds.height + 10 : 0) : panel.view.frame.minY
        let insets = UIEdgeInsets(top:bar.view.frame.maxY + 14,left:0,bottom:max(0,view.bounds.maxY - floor) + 12,right:0)
        guard table.contentInset != insets else { return }
        table.contentInset = insets
        table.verticalScrollIndicatorInsets = insets
        table.setNeedsLayout()
    }

    // MARK: Sending

    /// The words leave the composer and land in their bubble, as they do in Chat.
    func lift(_ words:String,_ files:[LocalAttachment],_ act:()throws->UUID) rethrows {
        flight?.finish()
        view.layoutIfNeeded()
        let next = MessageFlight(turn:LocalTurn(role:"user",content:words,files:files),dock:dock,table:table,host:view)
        do {
            let id = try act()
            next?.retarget(id)
            flight = next
        } catch { next?.finish(); throw error }
        TouchFeedback.shared.play(.send)
        dock.replyTo = nil
        dock.textView.text = ""
        drafts = []
        say("")
        updateDock()
        table.anchorLatest = true
        show(content())
        view.layoutIfNeeded()
        flight?.launch()
    }

    // MARK: Lines

    func tableView(_ tableView:UITableView,numberOfRowsInSection section:Int) -> Int { lines.count }
    private func joined(_ a:MeshLine,_ b:MeshLine) -> Bool { !a.writing && !b.writing && a.turn.joins(b.turn) && b.name == nil }
    func tableView(_ tableView:UITableView,cellForRowAt path:IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier:"turn") as? TurnCell ?? TurnCell(style:.default,reuseIdentifier:"turn")
        let at = path.row, line = lines[at], turn = line.turn
        let wide = max(100,tableView.bounds.width * (articles ? 0.90 : 0.73) - 18)
        let formatted = turn.role == "assistant" && !turn.content.isEmpty ? MessageMarkdown.attributed(turn.content,font:.reply(),ink:TideTheme.ink.color,cacheable:!line.writing,mathWidth:wide) : nil
        cell.portray = { [weak self] file in self?.portrait(file,line) }
        cell.render(turn,formatted:formatted,cost:nil,above:at > 0 && joined(lines[at - 1],line),below:at + 1 < lines.count && joined(line,lines[at + 1]),
                    showsTime:false,streaming:line.writing,plainAnswer:articles,timeline:!articles,showDelivery:false,workingIcon:line.writing && !articles ? "" : nil,
                    retry:nil,attachments:store,onReply:{ [weak self] id in self?.reveal(id) },onFile:{ [weak self] file in self?.openFile(file) })
        cell.sign(line.name,line.fate)
        flight?.configure(cell)
        if !line.writing, writable, !articles { cell.onQuote = { [weak self] in self?.quote(at) } }
        cell.accessibilityCustomActions = line.writing ? nil : commands(at).map { item in UIAccessibilityCustomAction(name:item.title) { _ in item.perform(); return true } }
        return cell
    }
    func reveal(_ id:UUID) {
        guard let at = lines.firstIndex(where:{ $0.turn.id == id }) else { return }
        table.anchorLatest = false
        table.scrollToRow(at:IndexPath(row:at,section:0),at:.middle,animated:!UIAccessibility.isReduceMotionEnabled)
    }
    func scrollViewWillBeginDragging(_ scroll:UIScrollView) { table.anchorLatest = false; flight?.finish() }
    func scrollViewDidScroll(_ scroll:UIScrollView) {
        flight?.reconcile()
        guard table.isDragging || table.isDecelerating else { return }
        table.anchorLatest = table.contentSize.height + table.contentInset.bottom - table.bounds.height - table.contentOffset.y < 32
    }

    // MARK: Commands

    private var night:UIViewController { var top:UIViewController = self; while let parent = top.parent, !(top is StarMeshController) { top = parent }; return top }
    @objc private func hold(_ press:UILongPressGestureRecognizer) {
        if let lifted { lifted.track(press); return }
        guard press.state == .began, let path = table.indexPathForRow(at:press.location(in:table)), lines.indices.contains(path.row), !lines[path.row].writing,
              let cell = table.cellForRow(at:path) as? TurnCell else { return }
        let turn = lines[path.row].turn, items = commands(path.row)
        guard !items.isEmpty else { return }
        let stage = night
        let overlay = MessageActions(turn:turn,actions:items,source:cell.messageView.convert(cell.messageView.bounds,to:stage.view),react:nil,content:LiftedMessage(turn:turn,cell:cell))
        overlay.original = { [weak self] in
            guard let self, let at = lines.firstIndex(where:{ $0.turn.id == turn.id }) else { return nil }
            return (table.cellForRow(at:IndexPath(row:at,section:0)) as? TurnCell)?.messageView
        }
        lifted = overlay
        overlay.show(in:stage)
    }
    func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
        var hit = table.hitTest(gesture.location(in:table),with:nil)
        while let view = hit, view !== table { if let text = view as? UITextView, text.isSelectable { return false }; hit = view.superview }
        return true
    }
    func copyItem(_ turn:LocalTurn) -> PaletteItem? { turn.content.isEmpty ? nil : PaletteItem("Copy") { UIPasteboard.general.string = turn.content; TouchFeedback.shared.play(.confirm) } }

    // MARK: Files

    func preview(_ url:URL) {
        guard QLPreviewController.canPreview(url as NSURL) else { share([url]); return }
        previewing = url
        let page = QLPreviewController(); page.dataSource = self
        present(page,animated:true)
    }
    func share(_ items:[Any]) {
        let sheet = UIActivityViewController(activityItems:items,applicationActivities:nil)
        sheet.popoverPresentationController?.sourceView = dock
        present(sheet,animated:true)
    }
    func numberOfPreviewItems(in controller:QLPreviewController) -> Int { previewing == nil ? 0 : 1 }
    func previewController(_ controller:QLPreviewController,previewItemAt index:Int) -> QLPreviewItem { previewing! as NSURL }

    // MARK: Writing

    func textViewDidChange(_ textView:UITextView) { say(""); updateDock(); dock.suggest(in:nil) }
    func textViewDidChangeSelection(_ textView:UITextView) { dock.refreshCommands() }
    func textViewDidEndEditing(_ textView:UITextView) { dock.clearCompletion() }
}
