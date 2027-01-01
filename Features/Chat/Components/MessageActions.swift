import UIKit

/// The long-press presentation. One live backdrop covers the whole app, with
/// the lifted bubble, the reaction bar and the command list above it.
final class MessageActions: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let turn: LocalTurn
    private let actions: [PaletteItem]
    private let react: ((String) -> Void)?
    private let source: CGRect
    private let backdrop = UIVisualEffectView(effect:nil)
    private let shade = UIView()
    private let dismissArea = UIButton(type:.custom)
    /// Message and commands lie on one page, each at its full size.
    private let page = UIScrollView()
    private var opened = false
    private let lifted: LiftedMessage
    private lazy var menu = MessageCommandMenu(actions) { [weak self] item in self?.close(item.perform) }
    private lazy var bar = ReactionBar(selected:turn.reaction) { [weak self] index,large in self?.choose(index,large:large) }
    /// The badge that now carries the reader's reaction, after the row reloads.
    var reactionTarget: (() -> ReactionIcon?)?
    /// The transcript's own bubble. It stays hidden while its copy is lifted.
    var original: (() -> UIView?)?
    var onEnd: (() -> Void)?
    private weak var hidden: UIView?
    private var closing = false

    init(turn:LocalTurn, actions:[PaletteItem], source:CGRect, react:((String) -> Void)?, content:LiftedMessage? = nil) {
        self.turn = turn
        self.actions = actions
        self.source = source
        self.react = react
        lifted = content ?? LiftedMessage(turn:turn,size:source.size)
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }

    /// `host` is the outermost controller, so one layer covers the transcript,
    /// the composer, its fade and the floating buttons alike.
    func show(in host:UIViewController) {
        host.view.window?.endEditing(true)
        host.addChild(self)
        host.view.install(view)
        view.pinEdges(to:host.view)
        didMove(toParent:host)
        host.view.layoutIfNeeded()
        hidden = original?()
        hidden?.alpha = 0
        TouchFeedback.shared.play(.expand)
        let reduce = UIAccessibility.isReduceMotionEnabled
        menu.alpha = 0
        bar.alpha = reduce ? 0 : 1
        if !reduce {
            lifted.transform = CGAffineTransform(translationX:source.minX-resting.minX,y:source.minY-resting.minY)
            menu.unfold(from:outgoing)
            bar.animateIn()
        }
        UIView.animate(withDuration:reduce ? 0.14 : 0.28,delay:0,options:[.curveEaseOut,.allowUserInteraction]) {
            self.backdrop.effect = UIBlurEffect(style:.systemUltraThinMaterial)
            self.shade.alpha = 1
            self.menu.alpha = 1
            self.bar.alpha = 1
        }
        if !reduce {
            UIView.animate(withDuration:0.46,delay:0,usingSpringWithDamping:0.82,initialSpringVelocity:0,options:[.allowUserInteraction]) {
                self.lifted.transform = .identity
                self.menu.transform = .identity
            }
        }
        UIAccessibility.post(notification:.screenChanged,argument:lifted)
    }

    private var outgoing: Bool { turn.role == "user" }
    /// Where the bubble lies on screen, whatever animation it is in.
    private var resting: CGRect {
        CGRect(x:lifted.center.x-lifted.bounds.width/2,y:lifted.center.y-lifted.bounds.height/2-page.contentOffset.y,
               width:lifted.bounds.width,height:lifted.bounds.height)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityViewIsModal = true
        shade.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor.black.withAlphaComponent(0.34) : UIColor.black.withAlphaComponent(0.12) }
        shade.alpha = 0
        backdrop.contentView.install(shade)
        shade.pinEdges(to:backdrop.contentView)
        dismissArea.accessibilityLabel = L10n.string("accessibility.message_actions.cancel", table: .accessibility)
        dismissArea.addAction(UIAction { [weak self] _ in self?.close() },for:.touchUpInside)
        for layer in [backdrop,dismissArea] {
            view.install(layer)
            layer.pinEdges(to:view)
        }
        page.contentInsetAdjustmentBehavior = .never
        page.showsVerticalScrollIndicator = false
        page.delaysContentTouches = false
        page.clipsToBounds = false
        page.delegate = self
        let outside = UITapGestureRecognizer(target:self,action:#selector(tappedPage))
        outside.cancelsTouchesInView = false
        outside.delegate = self
        page.addGestureRecognizer(outside)
        view.install(page)
        page.pinEdges(to:view)
        menu.page = page
        [lifted,menu].forEach(page.addSubview)
        view.addSubview(bar)
        bar.isHidden = react == nil
        menu.isHidden = actions.isEmpty
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !closing else { return }
        let area = view.safeAreaLayoutGuide.layoutFrame.insetBy(dx:12,dy:8)
        guard area.width > 0, area.height > 0 else { return }
        let above: CGFloat = bar.isHidden ? 0 : ReactionBar.height + ReactionBar.gap
        let size = lifted.naturalSize
        let width = min(area.width,max(258,min(320,area.width*0.68)))
        let menuHeight = menu.isHidden ? 0 : menu.height(for:width)
        let below = menu.isHidden ? 0 : menuHeight+10
        let x = min(area.maxX+4-size.width,max(area.minX-4,source.minX))
        let menuX = min(area.maxX-width,max(area.minX,outgoing ? x+size.width-width : x))
        let tall = above+size.height+below > area.height
        // Short messages stay where they were, as far as the commands allow.
        let y = tall ? area.minY+above : min(max(area.minY+above,source.minY),area.maxY-below-size.height)
        page.isScrollEnabled = tall
        page.contentSize = CGSize(width:view.bounds.width,height:tall ? y+size.height+below+view.bounds.height-area.maxY : view.bounds.height)
        lifted.place(CGPoint(x:x,y:y))
        menu.place(CGRect(x:menuX,y:y+size.height+10,width:width,height:menuHeight),leading:!outgoing)
        if !opened {
            opened = true
            // Open on the end of the message with every command in reach.
            page.contentOffset.y = max(0,page.contentSize.height-view.bounds.height)
        }
        placeBar()
    }

    /// The reactions ride on top of the bubble and stop below the clock.
    private func placeBar() {
        guard !bar.isHidden else { return }
        let area = view.safeAreaLayoutGuide.layoutFrame.insetBy(dx:12,dy:8)
        var bubble = resting
        let top = max(area.minY+ReactionBar.height+ReactionBar.gap,bubble.minY)
        bubble.size.height = max(1,bubble.maxY-top)
        bubble.origin.y = top
        bar.place(above:bubble,in:area)
    }

    func scrollViewDidScroll(_ scrollView:UIScrollView) { if !closing { placeBar() } }
    func gestureRecognizer(_ gesture:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool { touch.view === page }
    @objc private func tappedPage() { close() }

    /// The press that opened the overlay keeps going. Let it run straight into
    /// the commands or the reactions without lifting the finger.
    func track(_ gesture:UILongPressGestureRecognizer) {
        guard !closing else { return }
        let ended = gesture.state == .ended, live = gesture.state == .changed
        if !menu.isHidden {
            let point = gesture.location(in:menu)
            if ended { if menu.finish(at:point) { return } }
            else { menu.scrub(live ? point : nil) }
        }
        guard !bar.isHidden else { return }
        bar.trackOutside(gesture.location(in:bar),live:live,ended:ended)
    }

    private func choose(_ index:Int,large:Bool) {
        guard !closing, let react else { return }
        let emoji = LocalTurn.reactions[index]
        let adds = turn.reaction != emoji
        let canvas = parent?.view
        let flight = adds && !UIAccessibility.isReduceMotionEnabled ? canvas.map { bar.extract(index,into:$0,large:large) } : nil
        react(emoji)
        hidden?.alpha = 1
        hidden = original?()
        hidden?.alpha = 0
        if let flight, let canvas, let badge = reactionTarget?(), badge.window != nil,
           canvas.bounds.intersects(badge.convert(badge.bounds,to:canvas)) {
            flight.fly(to:badge)
        } else { flight?.removeFromSuperview() }
        close()
    }

    func detach() {
        hidden?.alpha = 1
        hidden = nil
        willMove(toParent:nil)
        view.removeFromSuperview()
        removeFromParent()
        onEnd?()
        onEnd = nil
    }

    private func close(_ action:(() -> Void)? = nil) {
        guard !closing else { return }
        closing = true
        view.isUserInteractionEnabled = false
        lifted.endSelection()
        let reduce = UIAccessibility.isReduceMotionEnabled
        let home = hidden.flatMap { $0.window == nil ? nil : $0.convert($0.bounds,to:view) }
        bar.animateOut()
        UIView.animate(withDuration:reduce ? 0.1 : 0.16,delay:0,options:[.curveEaseIn]) { self.menu.alpha = 0 }
        UIView.animate(withDuration:reduce ? 0.12 : 0.3,delay:0,usingSpringWithDamping:1,initialSpringVelocity:0,options:[]) {
            self.backdrop.effect = nil
            self.shade.alpha = 0
            if !reduce { self.menu.transform = CGAffineTransform(scaleX:0.9,y:0.9) }
            if let home, !reduce {
                self.lifted.transform = CGAffineTransform(translationX:home.minX-self.resting.minX,y:home.minY-self.resting.minY)
            } else { self.lifted.alpha = 0 }
        } completion: { _ in
            guard self.parent != nil else { return }
            self.detach()
            UIAccessibility.post(notification:.screenChanged,argument:nil)
            action?()
        }
    }
    override func accessibilityPerformEscape() -> Bool { close(); return true }
}

/// Hand-drawn paths on one grid keep the menu, swipe affordance and reply controls aligned.
enum MessageGlyph {
    private static let paths: [String:UIImage] = {
        let symbols = ["copy","speaker.wave.2","share","ellipsis","text.quote","branch","bookmark","trash"]
        return Dictionary(uniqueKeysWithValues:symbols.map { ($0,draw($0)) })
    }()

    static func image(_ name:String) -> UIImage? {
        let mapped = ["doc.on.doc":"copy","square.and.arrow.up":"share","arrow.triangle.branch":"branch",
                      "retry":"arrow.triangle.2.circlepath","new":"pencil","doc":"doc.text"]
        let key = mapped[name] ?? name
        return paths[key] ?? UIImage(icon:key,withConfiguration:UIImage.SymbolConfiguration(pointSize:17,weight:.regular))
    }

    private static func draw(_ name:String) -> UIImage {
        UIGraphicsImageRenderer(size:CGSize(width:22,height:22)).image { context in
            let ctx = context.cgContext
            ctx.setLineWidth(1.55)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            func p(_ x:CGFloat,_ y:CGFloat) -> CGPoint { CGPoint(x:x,y:y) }
            func line(_ points:CGPoint...) { ctx.addLines(between:points); ctx.strokePath() }
            switch name {
            case "copy":
                ctx.addPath(UIBezierPath(roundedRect:CGRect(x:2.8,y:7.4,width:11.8,height:11.8),cornerRadius:3.2).cgPath)
                ctx.move(to:p(7.5,4.8))
                ctx.addQuadCurve(to:p(10.7,2.8),control:p(8,2.8))
                ctx.addLine(to:p(16,2.8))
                ctx.addQuadCurve(to:p(19.2,6),control:p(19.2,2.8))
                ctx.addLine(to:p(19.2,11.3))
                ctx.addQuadCurve(to:p(17.3,14.4),control:p(19.2,14))
                ctx.strokePath()
            case "speaker.wave.2":
                line(p(2,8),p(5.5,8),p(10.5,4),p(10.5,18),p(5.5,14),p(2,14),p(2,8))
                for radius:CGFloat in [5,9] {
                    ctx.addArc(center:p(11,11),radius:radius,startAngle:-0.72,endAngle:0.72,clockwise:false)
                    ctx.strokePath()
                }
            case "share":
                line(p(11,13),p(11,2.5))
                line(p(7,6.5),p(11,2.5),p(15,6.5))
                ctx.move(to:p(6,9))
                ctx.addQuadCurve(to:p(3.5,12),control:p(3.5,9))
                ctx.addLine(to:p(3.5,16))
                ctx.addQuadCurve(to:p(7,19.5),control:p(3.5,19.5))
                ctx.addLine(to:p(15,19.5))
                ctx.addQuadCurve(to:p(18.5,16),control:p(18.5,19.5))
                ctx.addLine(to:p(18.5,12))
                ctx.addQuadCurve(to:p(16,9),control:p(18.5,9))
                ctx.strokePath()
            case "ellipsis":
                for x:CGFloat in [4,11,18] { ctx.fillEllipse(in:CGRect(x:x-1.55,y:9.45,width:3.1,height:3.1)) }
            case "text.quote":
                line(p(9,4),p(2.5,10),p(9,16))
                ctx.move(to:p(2.5,10))
                ctx.addLine(to:p(11,10))
                ctx.addQuadCurve(to:p(19.5,18),control:p(19.5,10))
                ctx.strokePath()
            case "branch":
                line(p(5,4),p(5,18))
                ctx.move(to:p(5,17))
                ctx.addCurve(to:p(18,7),control1:p(5,10),control2:p(18,13))
                ctx.strokePath()
                for center in [p(5,4),p(5,18),p(18,5)] {
                    ctx.clear(CGRect(x:center.x-2,y:center.y-2,width:4,height:4))
                    ctx.strokeEllipse(in:CGRect(x:center.x-2,y:center.y-2,width:4,height:4))
                }
            case "bookmark":
                ctx.move(to:p(4.5,19.5))
                ctx.addLine(to:p(4.5,6))
                ctx.addQuadCurve(to:p(8,2.5),control:p(4.5,2.5))
                ctx.addLine(to:p(14,2.5))
                ctx.addQuadCurve(to:p(17.5,6),control:p(17.5,2.5))
                ctx.addLine(to:p(17.5,19.5))
                ctx.addLine(to:p(11,15.5))
                ctx.closePath()
                ctx.strokePath()
            default:
                line(p(3,6),p(19,6))
                line(p(8,5.8),p(8,3),p(14,3),p(14,5.8))
                line(p(5,6),p(6,19),p(16,19),p(17,6))
                line(p(9,10),p(9.3,15))
                line(p(13,10),p(12.7,15))
            }
        }.withRenderingMode(.alwaysTemplate)
    }
}
