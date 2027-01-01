import Combine
import SwiftUI
import UIKit
import WebKit

/// The pages of one place with everything that belongs to them: the controls, the page at its width, and the inspector.
/// The same is used over the conversation, in a half of a folded device and in a window of the system.
final class PreviewRoom:UIViewController {
    enum Want { case shrink, full, side, float, window, close }
    /// Which pages are shown here. Nothing means those of the app itself.
    let place:UUID?
    let frame = PreviewFrame(), bar = PreviewBar(), empty = PreviewEmpty()
    var want:((Want)->Void)?, ways:(()->[(String,String,Want)])?
    var mini = false { didSet { guard mini != oldValue else { return }; if mini { _ = bar.address.resignFirstResponder(); inspects = false }; frame.mini = mini; view.accessibilityElementsHidden = mini; view.setNeedsLayout() } }
    private(set) var page:PreviewPage?
    private var inspector:UIHostingController<PreviewInspector>?, share:CGFloat = 0.46, held:CGFloat = 0
    private var inspects = false { didSet { if inspects != oldValue { seatInspector() } } }
    private var watch:Set<AnyCancellable> = [], inner:Set<AnyCancellable> = [], queued = false, board:CGFloat = 0
    private var writes = false
    private let desk = PreviewDesk.shared, grab = UIView()

    init(_ place:UUID? = nil) { self.place = place; super.init(nibName:nil,bundle:nil) }
    required init?(coder:NSCoder) { fatalError() }
    static func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.computer) : L10n.filled(key,table:.computer,values) }
    private func say(_ key:String) -> String { Self.say(key) }
    private var still:Bool { UIAccessibility.isReduceMotionEnabled }

    override func loadView() { view = Ground(); view.clipsToBounds = true }
    /// A page is drawn by another process. Next to one, VoiceOver only finds what is named here: the controls first, then the page.
    private final class Ground:UIView {
        override var accessibilityElements:[Any]? { get { let all = subviews.filter { !$0.isHidden && $0.alpha > 0.01 }; return all.filter { $0 is PreviewBar } + all.filter { !($0 is PreviewBar) } } set {} }
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "preview"
        view.backgroundColor = TideTheme.paper.color
        for one in [frame,empty,bar] as [UIView] { view.addSubview(one) }
        bar.act = { [weak self] in self?.act($0) }; bar.menu = { [weak self] in self?.menu() ?? KitPage() }
        frame.sized = { [weak self] in self?.page?.size = $0 }
        frame.picked = { [weak self] at in self?.pick(at) }
        empty.again = { [weak self] in self?.retry() }
        bar.address.superview?.addInteraction(UIDragInteraction(delegate:self))
        grab.isAccessibilityElement = true; grab.accessibilityLabel = say("Height of the inspector"); grab.accessibilityTraits = .adjustable
        let line = UIView(frame:CGRect(x:0,y:0,width:36,height:5)); line.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.25); line.layer.cornerRadius = 2.5; line.tag = 1; grab.addSubview(line)
        grab.addGestureRecognizer(UIPanGestureRecognizer(target:self,action:#selector(pull(_:))))
        desk.objectWillChange.sink { [weak self] _ in self?.soon() }.store(in:&watch)
        LocalServers.shared.objectWillChange.sink { [weak self] _ in self?.soon() }.store(in:&watch)
        NotificationCenter.default.addObserver(self,selector:#selector(boardMoved(_:)),name:UIResponder.keyboardWillChangeFrameNotification,object:nil)
        for name in [UITextField.textDidBeginEditingNotification,UITextField.textDidEndEditingNotification] { NotificationCenter.default.addObserver(self,selector:#selector(wrote(_:)),name:name,object:nil) }
        refresh()
    }
    private func soon() { guard !queued else { return }; queued = true; DispatchQueue.main.async { [weak self] in self?.queued = false; self?.refresh() } }
    private func refresh() {
        let mine = desk.pages(in:place), next = mine.first { $0.id == desk.current } ?? page.flatMap { old in mine.first { $0 === old } } ?? mine.last
        if next !== page {
            page = next; inner = []; frame.show(next); frame.picks = false
            if let next {
                next.objectWillChange.sink { [weak self] _ in self?.soon() }.store(in:&inner)
                next.record.objectWillChange.throttle(for:.milliseconds(120),scheduler:RunLoop.main,latest:true).sink { [weak self] _ in self?.soon() }.store(in:&inner)
                next.asks = { [weak self] in await self?.answer($0) }; next.saved = { [weak self] in self?.offer($0) }; next.outside = { [weak self] in self?.leave(to:$0) }
            }
            if inspects { seatInspector() }
        } else if let next, next.view.superview == nil, !PreviewDisplay.shows(next) { frame.show(next) }
        guard let page else { want?(.close); return }
        let server = desk.server(of:page)
        bar.read(page,mine,server)
        let sent = PreviewDisplay.shows(page)
        empty.read(page,server,restarts:server.map(desk.canRestart) ?? false,away:sent)
        frame.isHidden = empty.shown && !mini || sent
        // Around a page of this size there is nothing, so the ground takes its colour.
        frame.resize()
        view.backgroundColor = empty.shown ? TideTheme.paper.color : page.size == .fit ? page.view.underPageBackgroundColor ?? TideTheme.paper.color : Self.table
        view.setNeedsLayout()
    }
    private static let table = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white:0.05,alpha:1) : UIColor(white:0.93,alpha:1) }
    @objc private func boardMoved(_ note:Notification) {
        guard let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect), view.window != nil else { return }
        board = max(0,view.bounds.maxY - view.convert(end,from:nil).minY)
        guard bar.address.isEditing || writes || board == 0 else { return }
        UIView.animate(withDuration:(note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25) { self.view.setNeedsLayout(); self.view.layoutIfNeeded() }
    }

    /// Somebody writes in the inspector, which then has to stand above the keyboard.
    @objc private func wrote(_ note:Notification) {
        guard let field = note.object as? UIView, let panel = inspector?.view, field.isDescendant(of:panel) else { return }
        let now = note.name == UITextField.textDidBeginEditingNotification
        if now != writes { writes = now; move() }
    }

    // MARK: Where everything lies

    private var above:Bool { view.bounds.width > 620 }
    private var beside:Bool { view.bounds.width > 860 && view.bounds.width > view.bounds.height * 0.9 }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let all = view.bounds, safe = view.safeAreaInsets
        guard all.width > 20 else { return }
        bar.isHidden = mini; grab.isHidden = !inspects || beside
        if mini { frame.frame = all; empty.frame = all; return }
        let high = bar.high, wide = min(all.width - safe.left - safe.right - 16,above ? .infinity : 560), raise = bar.address.isEditing ? board : 0
        let low = max(safe.bottom,above ? 0 : 8)
        bar.frame = CGRect(x:safe.left + (all.width - safe.left - safe.right - wide) / 2,y:above ? safe.top + 6 : all.height - max(low,raise + 8) - high,width:wide,height:high)
        var room = above ? CGRect(x:safe.left,y:bar.frame.maxY + 8,width:all.width - safe.left - safe.right,height:all.height - bar.frame.maxY - 8) : CGRect(x:safe.left,y:safe.top,width:all.width - safe.left - safe.right,height:all.height - low - high - 8 - safe.top)
        if inspects, let panel = inspector?.view {
            if beside { panel.frame = CGRect(x:room.maxX - 380,y:room.minY,width:372,height:room.height - max(8,safe.bottom)); room.size.width -= 388 }
            else {
                let tall = max(150,min(room.height - 120,room.height * share))
                panel.frame = CGRect(x:room.minX + 8,y:room.maxY - tall,width:room.width - 16,height:tall)
                grab.frame = CGRect(x:room.midX - 60,y:panel.frame.minY - 22,width:120,height:44); grab.viewWithTag(1)?.center = CGPoint(x:60,y:30)
                view.bringSubviewToFront(grab); room.size.height -= tall + 8
            }
            // The page keeps its size meanwhile. Only the inspector moves, and it lies over the page.
            let over = writes ? panel.frame.maxY - (all.height - board - 8) : 0
            if over > 0 {
                let top = max(safe.top + 8,panel.frame.minY - over); panel.frame = CGRect(x:panel.frame.minX,y:top,width:panel.frame.width,height:max(150,all.height - board - 8 - top))
                if !beside { grab.frame.origin.y = top - 22; view.bringSubviewToFront(panel); view.bringSubviewToFront(grab) }
            }
        }
        frame.frame = room; empty.frame = room
    }
    override func viewSafeAreaInsetsDidChange() { super.viewSafeAreaInsetsDidChange(); view.setNeedsLayout() }

    // MARK: What the controls do

    private func act(_ deed:PreviewBar.Deed) {
        guard let page else { return }
        switch deed {
        case .shrink: want?(.shrink)
        case .back: page.view.goBack()
        case .forward: page.view.goForward()
        case .reload: page.loading ? page.view.stopLoading() : page.reload()
        case .inspect: inspects.toggle()
        case .address(let text):
            if !page.go(typed:text) {
                TouchFeedback.shared.play(.warning)
                if let url = URL(string:text.contains("://") ? text : "https://" + text), url.host()?.contains(".") == true { leave(to:url) } else { note(say("Only addresses of this computer can be opened here, such as localhost:3000 or /about.")) }
            }
        case .pick(let id): desk.current = id
        case .shut(let id): if let one = desk.pages.first(where:{ $0.id == id }) { desk.close(one) }
        }
    }
    func inspect(_ on:Bool) { inspects = on }
    private func seatInspector() {
        if let old = inspector { inspector = nil; writes = false; old.willMove(toParent:nil); let gone = { old.view.removeFromSuperview(); old.removeFromParent() }
            if inspects { gone() } else { UIView.animate(withDuration:0.18,animations:{ old.view.alpha = 0 }) { _ in gone() } } }
        grab.removeFromSuperview()
        guard inspects, let page else { page?.chosen = nil; frame.picks = false; if let page { Task { await page.choose(nil) } }; move(); return }
        let made = UIHostingController(rootView:PreviewInspector(page:page,record:page.record,close:{ [weak self] in self?.inspects = false },find:{ [weak self] in self?.frame.picks = true }))
        made.view.backgroundColor = TideTheme.floating.color; made.view.layer.cornerRadius = 24; made.view.layer.cornerCurve = .continuous; made.view.clipsToBounds = true; made.safeAreaRegions = []
        addChild(made); view.addSubview(made.view); made.didMove(toParent:self); inspector = made; view.addSubview(grab)
        made.view.alpha = 0; view.setNeedsLayout(); view.layoutIfNeeded()
        if !still { made.view.transform = beside ? CGAffineTransform(translationX:24,y:0) : CGAffineTransform(translationX:0,y:24) }
        UIView.animate(withDuration:0.28,delay:0,usingSpringWithDamping:1,initialSpringVelocity:0,options:[.allowUserInteraction]) { made.view.alpha = 1; made.view.transform = .identity }
    }
    private func move() { UIView.animate(withDuration:still ? 0 : 0.24,delay:0,options:[.beginFromCurrentState,.curveEaseOut]) { self.view.setNeedsLayout(); self.view.layoutIfNeeded() } }
    @objc private func pull(_ pan:UIPanGestureRecognizer) {
        guard let panel = inspector?.view else { return }
        let room = panel.frame.maxY - max(view.safeAreaInsets.top,above ? bar.frame.maxY : 0)
        if pan.state == .began { held = panel.frame.height }
        let high = held - pan.translation(in:view).y; share = min(0.8,max(0.2,high / max(1,room))); view.setNeedsLayout(); view.layoutIfNeeded()
        // Pulled far enough down it is put away.
        if pan.state == .ended, high < 130 || pan.velocity(in:view).y > 1400 { share = 0.46; inspects = false }
    }
    private func pick(_ at:CGPoint) {
        frame.picks = false; TouchFeedback.shared.play(.confirm)
        guard let page else { return }
        Task { if let found = try? await page.ask(PageScript.at,["x":at.x,"y":at.y]) { await page.choose((found as? [String:Any])?["ref"] ?? found) } }
    }
    private func retry() {
        guard let page else { return }
        if PreviewDisplay.shows(page) { PreviewDisplay.show(nil); refresh(); return }
        if let server = desk.server(of:page), server.state == .stopped, desk.canRestart(server) { empty.busy = true; Task { do { try await desk.restart(server) } catch { note(ComputerText.fault(error)) }; empty.busy = false } } else { page.reload() }
    }

    private func menu() -> KitPage {
        guard let page else { return KitPage() }
        func one(_ name:String,_ icon:String,_ on:Bool = false,_ act:@escaping ()->Void) -> KitItem { KitItem(title:say(name),icon:icon,mark:on ? .chosen : .none,act:act) }
        var sizes = [PreviewSize.fit,.phone,.tablet,.desktop].map { size in one(size.title,size.icon,page.size == size) { page.size = size } }
        if case .custom(let wide,_) = page.size { sizes.append(KitItem(title:Self.say("%lld wide",wide),icon:"arrow.left.arrow.right",mark:.chosen) {}) }
        let looks = [(UIUserInterfaceStyle.unspecified,"Like this device","circle.lefthalf.filled"),(.light,"Light","sun.max"),(.dark,"Dark","moon")].map { look,name,icon in one(name,icon,page.look == look) { page.look = look } }
        let running = LocalServers.shared.servers(of:page.computer).filter { $0.port != page.port }.map { server in
            KitItem(title:server.title.isEmpty ? server.kind.displayName : server.title,icon:"globe",note:server.kind.displayName + ", " + String(server.port)) { [weak self] in guard let self else { return }; desk.open(server.address,on:server.computer).place = place; refresh() }
        }
        var places = (ways?() ?? []).map { name,icon,to in one(name,icon) { [weak self] in self?.want?(to) } }
        if PreviewDisplay.possible { places.append(one("Show on the other display","display",PreviewDisplay.shows(page)) { [weak self] in PreviewDisplay.show(PreviewDisplay.shows(page) ? nil : page); self?.refresh() }) }
        var tools = [one("New tab","plus.square.on.square") { [weak self] in guard let self else { return }; let made = desk.open(page.url,on:page.computer,new:true); made.place = place; refresh() },
                     one("Find on the page","magnifyingglass") { page.view.findInteraction?.presentFindNavigator(showingReplace:false) },
                     one("Copy address","link") { UIPasteboard.general.url = page.url },
                     one("Servers","server.rack") { [weak self] in self?.servers() }]
        if page.forward, !above { tools.insert(one("Forward","chevron.forward") { page.view.goForward() },at:0) }
        let views = [KitItem(title:say("Size of the page"),icon:page.size.icon,page:{ KitPage(groups:[sizes]) }),KitItem(title:say("Appearance"),icon:"circle.lefthalf.filled",page:{ KitPage(groups:[looks]) })]
        return KitPage(groups:[views,running,tools,places,[one("Close preview","xmark") { [weak self] in self?.want?(.close) }]].filter { !$0.isEmpty })
    }
    func servers() { guard let id = page?.computer else { return }; top?.present(SheetKit.host(PreviewServers(computer:id),tall:false),animated:true) }

    // MARK: What the page wants to know

    var top:UIViewController? {
        guard var top = view.window?.rootViewController else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
    private func note(_ text:String) { if let host = stand { KitAsk.open(host,title:"",text:text,answers:[.init(title:L10n.string("OK",table:.common),look:.main)]) } }
    /// What a page asks is always under the name of that page, so that it cannot be taken for a question of the app.
    /// Where a question is asked: over the preview alone, unless that is too small for one.
    private var stand:UIView? { view.window.map { mini || view.bounds.width < 280 ? $0 : view } }
    private func answer(_ ask:PreviewAsk) async -> String? {
        // It holds up the page and nothing beside it.
        guard let host = stand, let page else { return nil }
        return await withCheckedContinuation { next in
            let ok = L10n.string("OK",table:.common), no = KitAsk.Answer(title:L10n.string("Cancel",table:.common)) { next.resume(returning:nil) }
            switch ask.kind {
            case .tell: KitAsk.open(host,title:page.short,text:ask.text,answers:[.init(title:ok,look:.main) { next.resume(returning:"") }])
            case .write(let text): KitAsk.open(host,title:page.short,text:ask.text,field:text,answers:[.init(title:ok,look:.main,said:{ next.resume(returning:$0) }),no])
            default: KitAsk.open(host,title:page.short,text:ask.text,answers:[.init(title:ok,look:.main) { next.resume(returning:"") },no])
            }
        }
    }
    private func offer(_ file:URL) {
        let one = UIActivityViewController(activityItems:[file],applicationActivities:nil)
        one.popoverPresentationController?.sourceView = bar; one.popoverPresentationController?.sourceRect = bar.bounds
        one.completionWithItemsHandler = { _,_,_,_ in try? FileManager.default.removeItem(at:file.deletingLastPathComponent()) }
        top?.present(one,animated:true)
    }
    private func leave(to url:URL) {
        guard ["http","https"].contains(url.scheme), let host = stand else { return }
        KitAsk.open(host,title:say("Open in the browser?"),text:url.host() ?? "",answers:[.init(title:say("Open"),look:.main) { UIApplication.shared.open(url) },.init(title:L10n.string("Cancel",table:.common))])
    }
}
/// The address can be dragged into another app, or to the edge of the screen for a window of its own.
extension PreviewRoom:UIDragInteractionDelegate {
    func dragInteraction(_ interaction:UIDragInteraction,itemsForBeginning session:any UIDragSession) -> [UIDragItem] {
        guard let page, !bar.address.isEditing else { return [] }
        let item = NSItemProvider(object:page.url as NSURL); if ComputerScenes.possible { item.registerObject(PreviewScenes.activity(page),visibility:.ownProcess) }
        return [UIDragItem(itemProvider:item)]
    }
}

/// What stands where the page would be when there is none.
final class PreviewEmpty:UIView {
    var again:(()->Void)?
    var busy = false { didSet { button.isEnabled = !busy; button.configuration?.showsActivityIndicator = busy } }
    private(set) var shown = false
    private let title = UILabel(), text = UILabel(), button = UIButton(configuration:.glass()), stack = UIStackView()
    init() {
        super.init(frame:.zero)
        for (label,style,ink) in [(title,UIFont.TextStyle.title3,TideTheme.ink.color),(text,.subheadline,TideTheme.secondary.color)] { label.font = .face(forTextStyle:style); label.adjustsFontForContentSizeCategory = true; label.textColor = ink; label.numberOfLines = 0; label.textAlignment = .center; stack.addArrangedSubview(label) }
        button.addAction(UIAction { [weak self] _ in TouchFeedback.shared.play(.confirm); self?.again?() },for:.touchUpInside)
        stack.addArrangedSubview(button); stack.axis = .vertical; stack.spacing = 10; stack.alignment = .center; stack.setCustomSpacing(20,after:text)
        addSubview(stack); isHidden = true
    }
    required init?(coder:NSCoder) { fatalError() }
    func read(_ page:PreviewPage,_ server:LocalServer?,restarts:Bool,away:Bool) {
        let gone = server?.state == .stopped || page.fault != nil && server == nil
        shown = page.fault != nil || away; isHidden = !shown
        guard shown else { return }
        func say(_ key:String,_ values:[CVarArg] = []) -> String { values.isEmpty ? L10n.string(key,table:.computer) : L10n.filled(key,table:.computer,values) }
        title.text = away ? say("This page is on the other display") : gone ? say("Nothing answers on port %@",[String(page.port)]) : say("The page could not be loaded")
        text.text = away ? "" : gone ? say("The page comes back by itself as soon as its server runs again.") : page.fault
        button.configuration?.title = away ? say("Bring it back") : server?.state == .stopped && restarts ? say("Start the server again") : say("Try again")
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let wide = min(420,bounds.width - 40), size = stack.systemLayoutSizeFitting(CGSize(width:wide,height:0),withHorizontalFittingPriority:.required,verticalFittingPriority:.fittingSizeLevel)
        stack.frame = CGRect(x:(bounds.width - wide) / 2,y:max(12,(bounds.height - size.height) / 2),width:wide,height:size.height)
        stack.isHidden = bounds.width < 260
    }
}
