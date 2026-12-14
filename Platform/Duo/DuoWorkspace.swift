import SwiftUI
import UIKit

/// Resolve capabilities from the scene's own window. A phone without a hinge
/// keeps its original root controller and tab gesture recognizers.
@available(iOS 27.1,*)
@MainActor enum FoldingDisplay {
    static func observe(_ window:UIWindow) {
        guard let home = window.rootViewController as? HomeController else { return }
        // Geometry is available before the first asynchronous hinge event.
        // A phone scene regular on both axes starts directly in its adaptive
        // container. Do not flash the compact tab bar across both columns.
        if let traits = window.windowScene?.traitCollection,
           traits.userInterfaceIdiom == .phone,
           traits.horizontalSizeClass == .regular, traits.verticalSizeClass == .regular {
            window.rootViewController = DuoWorkspace(home:home)
        }
        let observer = UIHingeInteraction { [weak window,weak home] _,update in
            guard let window, let hinge = update.hinge,let home else { return }
            if let root = window.rootViewController as? DuoWorkspace {
                root.update(hinge.status)
            } else if window.rootViewController === home {
                let root = DuoWorkspace(home:home)
                root.update(hinge.status)
                window.rootViewController = root
                root.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
        }
        window.addInteraction(observer)
    }
}

enum FoldLayout:Equatable {
    case phone, book, desk, spread
    static func resolve(usable:CGSize,division:CGRect?,compact:Bool,minimumColumn:CGFloat) -> Self {
        if let division {
            return division.height > division.width ? .book : .desk
        }
        guard !compact, usable.width >= minimumColumn * 2 else { return .phone }
        return .spread
    }
}

/// Custom templates follow the system's selected, high-contrast and tinted
/// states, including the shared monochrome Dot mark.
@MainActor private enum RailArtwork {
    static let chat = template { c in
        c.move(to:.init(x:7,y:19))
        c.addCurve(to:.init(x:2,y:11),control1:.init(x:4,y:18),control2:.init(x:2,y:15))
        c.addCurve(to:.init(x:12,y:2.5),control1:.init(x:2,y:6),control2:.init(x:6,y:2.5))
        c.addCurve(to:.init(x:22,y:11),control1:.init(x:18,y:2.5),control2:.init(x:22,y:6))
        c.addCurve(to:.init(x:12,y:20),control1:.init(x:22,y:16),control2:.init(x:18,y:20))
        c.addQuadCurve(to:.init(x:5,y:22),control:.init(x:9,y:22))
        c.addQuadCurve(to:.init(x:7,y:19),control:.init(x:6,y:21))
        c.strokePath()
        for x in [8,12,16] { c.fillEllipse(in:CGRect(x:CGFloat(x)-1.15,y:10,width:2.3,height:2.3)) }
    }
    static let tools = template { c in
        for rect in [CGRect(x:2.5,y:2.5,width:7.5,height:7.5),CGRect(x:14,y:14,width:7.5,height:7.5)] {
            c.addPath(UIBezierPath(roundedRect:rect,cornerRadius:2.4).cgPath)
        }
        c.addEllipse(in:CGRect(x:2.5,y:14,width:7.5,height:7.5))
        c.move(to:.init(x:14,y:6.25))
        c.addLine(to:.init(x:21.5,y:6.25))
        c.move(to:.init(x:17.75,y:2.5))
        c.addLine(to:.init(x:17.75,y:10))
        c.strokePath()
    }
    private static func template(_ draw:(CGContext)->Void)->UIImage {
        UIGraphicsImageRenderer(size:.init(width:24,height:24)).image { renderer in
            let c = renderer.cgContext
            c.setLineWidth(1.9)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            draw(c)
        }.withRenderingMode(.alwaysTemplate)
    }
}

@available(iOS 27.1,*)
@MainActor final class DuoNavigation:ObservableObject {
    let home:HomeController
    let arrangement = UIArrangementViewController()
    @Published private(set) var selection = 0
    @Published private(set) var working = false
    init(home:HomeController) {
        self.home = home
        home.dotWorking = { [weak self] in self?.working = $0 }
    }

    func select(_ index:Int) {
        if selection != index { selection = index }
    }
    func activate(_ index:Int) {
        select(index)
        home.activateTab(index)
    }
    func attach(to host:UIViewController,index:Int) {
        guard selection == index, arrangement.parent !== host else { return }
        let focus = arrangement.viewIfLoaded?.activeEditor
        if arrangement.parent != nil {
            arrangement.willMove(toParent:nil)
            arrangement.view.removeFromSuperview()
            arrangement.removeFromParent()
        }
        host.addChild(arrangement)
        host.view.install(arrangement.view)
        arrangement.view.pinEdges(to:host.view)
        arrangement.didMove(toParent:host)
        restoreFocus(focus)
    }
    func restoreFocus(_ focus:UIView?) {
        guard let focus else { return }
        DispatchQueue.main.async { [weak focus] in
            guard let focus, let window = focus.window, window.activeEditor == nil else { return }
            focus.becomeFirstResponder()
        }
    }
}

@available(iOS 27.1,*)
private struct DuoTab:UIViewControllerRepresentable {
    @ObservedObject var navigation:DuoNavigation
    let index:Int
    func makeUIViewController(context:Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = TideTheme.paper.color
        return controller
    }
    func updateUIViewController(_ controller:UIViewController,context:Context) {
        navigation.attach(to:controller,index:index)
    }
}

@available(iOS 27.1,*)
private struct DuoTabs:View {
    @ObservedObject var navigation:DuoNavigation
    var body:some View {
        TabView(selection:Binding(get:{ navigation.selection },set:navigation.activate)) {
            Tab(value:0) { pane(0) } label:{
                Label { Text(L10n.string("Chat", table: .common)) } icon:{ Image(uiImage:RailArtwork.chat) }
            }
            Tab(value:1) { pane(1) } label:{
                Label { Text("Dot") } icon:{ Image(uiImage:DotMark.image) }
            }.badge(navigation.working ? Text("•••") : nil)
            Tab(value:2) { pane(2) } label:{
                Label { Text(L10n.string("Tools", table: .common)) } icon:{ Image(uiImage:RailArtwork.tools) }
            }
        }
        .tabViewStyle(.tabBarOnly)
    }
    private func pane(_ index:Int) -> some View {
        DuoTab(navigation:navigation,index:index)
            .toolbarVisibility(.visible,for:.tabBar)
            // Let the pane background reach the home indicator. Its UIKit
            // controls still use their own safe area and keyboard guides.
            .ignoresSafeArea(.container)
    }
}

@available(iOS 27.1,*)
final class DuoWorkspace:UIViewController {
    func showHealth() { navigation.home.openHealth() }
    private var arrangement:UIArrangementViewController { navigation.arrangement }
    private let sidebar = PadSidebar(hasNativeTabs:true)
    private let navigation:DuoNavigation
    private lazy var content = UIHostingController(rootView:DuoTabs(navigation:navigation))
    private var layout:FoldLayout?
    private var collapsedByUser = false
    private var hinge:UIHinge.Status = .unknown
    init(home:HomeController) {
        navigation = DuoNavigation(home:home)
        super.init(nibName:nil,bundle:nil)
        home.onNativeTab = { [weak navigation] index in
            navigation?.select(index)
        }
        home.onNativeMenu = { [weak self] in
            guard let self else { return false }
            if layout == .book || layout == .desk {
                // Keep the hinge clear and avoid stacking a second drawer.
                navigation.home.receive(.show(.history))
                return true
            }
            guard layout == .spread else { return false }
            collapsedByUser.toggle()
            applyColumns(animated:!UIAccessibility.isReduceMotionEnabled)
            return true
        }
        home.sidebar = sidebar
        sidebar.perform = { [weak home] action in home?.receive(action) }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TideTheme.paper.color
        // Navigation surrounds the arrangement, so the native tab rail tracks
        // the physical display edge in both landscape and Split View.
        // UIKit keyboard guides track editing in each pane. SwiftUI must
        // not also resize the entire arrangement for that same keyboard.
        content.safeAreaRegions = .container
        arrangement.setViewController(navigation.home,for:.primary)
        addChild(content)
        view.install(content.view)
        // Keep the system tab bar above a docked keyboard. A floating
        // keyboard must not shrink a full-width workspace.
        let keyboard = view.keyboardLayoutGuide
        keyboard.usesBottomSafeArea = false
        let floor = content.view.bottomAnchor.constraint(equalTo:view.bottomAnchor)
        floor.priority = .defaultHigh
        NSLayoutConstraint.activate([
            content.view.leadingAnchor.constraint(equalTo:view.leadingAnchor),
            content.view.trailingAnchor.constraint(equalTo:view.trailingAnchor),
            content.view.topAnchor.constraint(equalTo:view.topAnchor),floor,
            content.view.bottomAnchor.constraint(lessThanOrEqualTo:keyboard.topAnchor)
        ])
        content.didMove(toParent:self)
    }
    func update(_ status:UIHinge.Status) {
        guard hinge != status else { return }
        hinge = status
        viewIfLoaded?.setNeedsLayout()
    }
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let usable = view.safeAreaLayoutGuide.layoutFrame
        guard !usable.isEmpty else { return }
        // During closure the scene can still report the previous division.
        let divider = hinge == .closed ? nil : view.reservedRegions(kind:.division)
            .first { $0.frame.intersects(usable) }?.frame
        updateOcclusions(inside:usable)
        let minimum = UIFontMetrics(forTextStyle:.body).scaledValue(for:320)
        let next = FoldLayout.resolve(usable:usable.size,division:divider,compact:traitCollection.horizontalSizeClass == .compact || hinge == .closed,minimumColumn:minimum)
        guard layout != next else { return }
        layout = next
        // Size and hinge changes already have a system transition. A second
        // split animation here moves a compact-width pane through the centre
        // of an expanding window before the new safe area is in place.
        UIView.performWithoutAnimation { applyColumns(animated:false) }
    }
    private func updateOcclusions(inside usable:CGRect) {
        // Hardware margins are already part of the reserved frame. Only
        // reserve the exposed remainder on the nearest physical edge.
        var extra = UIEdgeInsets.zero
        for region in view.reservedRegions(kind:.occlusion) {
            let overlap = region.frame.intersection(usable)
            guard !overlap.isEmpty else { continue }
            let distances = [overlap.maxX-usable.minX,usable.maxX-overlap.minX,
                             overlap.maxY-usable.minY,usable.maxY-overlap.minY]
            let edges:[WritableKeyPath<UIEdgeInsets,CGFloat>] = [\.left,\.right,\.top,\.bottom]
            guard let index = distances.indices.min(by:{ distances[$0] < distances[$1] }) else { continue }
            extra[keyPath:edges[index]] = max(extra[keyPath:edges[index]],distances[index])
        }
        if content.additionalSafeAreaInsets != extra { content.additionalSafeAreaInsets = extra }
    }

    private func applyColumns(animated:Bool) {
        let alongside = layout == .book || layout == .desk || (layout == .spread && !collapsedByUser)
        var split = UISplitArrangement().axes(layout == .desk ? .vertical : .horizontal)
        if alongside && layout == .spread {
            var primary = split.defaultViewProperties
            primary.width.preferred = .fractional(0.31)
            primary.width.minimum = .absolute(252)
            primary.width.maximum = .absolute(340)
            split.setViewProperties(primary,for:.primary)
        }
        // A split keeps its second slot even with no controller. A lone
        // primary in an overlay fills the available scene on cover displays
        // and when a user hides the sidebar.
        if alongside {
            arrangement.updateArrangement(split,animated:animated)
        } else {
            arrangement.updateArrangement(UIOverlayArrangement(),animated:animated)
        }
        // For a horizontal fold put reading and editing above the keyboard.
        // A one-pane arrangement always needs its controller in primary.
        let leading = alongside && layout != .desk
        let primary:UIViewController = leading ? sidebar : navigation.home
        let secondary:UIViewController? = !alongside ? nil : (leading ? navigation.home : sidebar)
        if arrangement.viewController(for:.primary) !== primary || arrangement.viewController(for:.secondary) !== secondary {
            let focus = arrangement.viewIfLoaded?.activeEditor
            arrangement.setViewController(nil,for:.secondary)
            arrangement.setViewController(nil,for:.primary)
            arrangement.setViewController(primary,for:.primary)
            if let secondary { arrangement.setViewController(secondary,for:.secondary) }
            navigation.restoreFocus(focus)
        }
        navigation.home.layoutColumns(expanded:alongside)
    }
}

/// Follow the physical status strip when present, regardless of posture.
/// A horizontal tab bar or a split without this strip keeps its title bar.
struct DuoActionRail: Equatable {
    let centerX: CGFloat
    let top: CGFloat
    let bottom: CGFloat
    static let spacing: CGFloat = 8

    /// A presented viewer has no tab bar. Only use the system's reserved
    /// status column when it leaves a usable, unobstructed strip underneath.
    @MainActor static func media(in view:UIView) -> Self? {
        guard #available(iOS 27.1,*), view.window?.rootViewController is DuoWorkspace else { return nil }
        let safe = view.safeAreaLayoutGuide.layoutFrame
        guard let status = view.reservedRegions(kind:.occlusion).map({ $0.frame.intersection(view.bounds) })
            .first(where:{ !$0.isEmpty && $0.minX >= safe.maxX-1 && $0.minY <= safe.minY+1 }),
              status.width >= TideTheme.hit+spacing*2 else { return nil }
        let top = status.maxY + spacing
        let bottom = safe.maxY - 2*spacing
        let center = status.midX - (status.width - TideTheme.bar) / 6
        guard bottom-top >= 3*TideTheme.hit+2*spacing else { return nil }
        return Self(centerX:center,top:top,bottom:bottom)
    }

    func buttonFrame(_ index:Int) -> CGRect {
        CGRect(x:centerX-TideTheme.hit/2,y:top+CGFloat(index)*(TideTheme.hit+Self.spacing),
               width:TideTheme.hit,height:TideTheme.hit)
    }

    func toolFrame(count:Int) -> CGRect? {
        let available = bottom - buttonFrame(1).maxY - 2*Self.spacing
        let step = min(58,floor((available-8)/CGFloat(count)))
        guard step >= TideTheme.hit else { return nil }
        let height = step*CGFloat(count)+8
        return CGRect(x:centerX-30,y:bottom-height,width:60,height:height)
    }

    @MainActor static func layout(in owner:UIViewController,minimumActions:Int = 2) -> Self? {
        guard #available(iOS 27.1,*), let view = owner.viewIfLoaded,
              view.window?.rootViewController is DuoWorkspace,
              let controller = owner.tabBarController else { return nil }
        let tabs = controller.tabBar
        guard tabs.bounds.height > tabs.bounds.width,
              !tabs.isHidden, !tabs.bounds.isEmpty else { return nil }
        let safe = view.safeAreaLayoutGuide.layoutFrame
        guard let status = view.reservedRegions(kind:.occlusion).first(where:{ region in
            region.frame.minX >= safe.maxX - 1 && region.frame.minY <= safe.minY + 1 &&
            region.frame.intersects(view.bounds)
        })?.frame.intersection(view.bounds), status.width >= TideTheme.bar else { return nil }
        let top = status.maxY + spacing
        // The host shrinks with the keyboard. Reserve the tab footprint
        // once in controller space, then intersect with the visible pane.
        let tabArea = controller.view.convert(controller.contentLayoutGuide.layoutFrame,to:view)
        let count = tabs.items?.count ?? controller.tabs.count
        let nativeSize = tabs.sizeThatFits(tabs.bounds.size)
        let footprint = max(CGFloat(count) * TideTheme.bar,
                            min(nativeSize.height, CGFloat(count) * (TideTheme.bar + 2 * spacing)))
        let bottom = min(safe.maxY,tabArea.maxY - footprint) - spacing * 2
        let required = CGFloat(minimumActions) * (TideTheme.hit + spacing) - spacing
        guard bottom >= top + required else { return nil }
        // The native rail uses one gutter toward the content, two toward
        // the rounded outer corner. Adapt if the reserved strip narrows.
        let gutter = (status.width - TideTheme.bar) / 3
        return Self(centerX:status.minX + gutter + TideTheme.bar / 2, top:top,bottom:bottom)
    }
    @MainActor func constraints(in view:UIView,first:UIView,second:UIView?) -> [NSLayoutConstraint] {
        var pins = [first.centerXAnchor.constraint(equalTo:view.leftAnchor,constant:centerX),
         first.topAnchor.constraint(equalTo:view.topAnchor,constant:top)]
        if let second {
            pins += [second.centerXAnchor.constraint(equalTo:first.centerXAnchor),
         second.topAnchor.constraint(equalTo:first.bottomAnchor,constant:Self.spacing)]
        }
        return pins
    }
}
