import SwiftUI
import UIKit

enum MeshPage:Hashable { case talks, talk(String), room, shelf, mine, ask(MeshAddress), person(MeshPersonID), card, scan, rules, group(String?), internet, sharing, ways, mailbox, chains, chain(Data), found, publish(Data), bridge, bit(String)
    case stations, station(String), stationPart(String,StationPart), newStation, join(StationCard), pass(String), profile(String), seen(Data), sims, sim(String), subscriber(String?,MeshPersonID?,String), line(String) }

/// The room of StarMesh. It is always night here, because the sky is what the network looks like.
final class StarMeshController:UIViewController,UIGestureRecognizerDelegate {
    private let stack = UINavigationController()
    private lazy var railBack = GlyphButton("chevron.backward","Back") { [weak self] in self?.back() }
    /// One planet lies under every page, so that going somewhere is a flight and not a new screen.
    private let sky = MeshSky(StarMesh.shared.hub), journey = MeshJourney()
    private var scenes:[ObjectIdentifier:MeshSky.Scene] = [:]
    private func scene(_ page:UIViewController) -> MeshSky.Scene { page === stack.viewControllers.first ? .home : scenes[ObjectIdentifier(page)] ?? .gone }
    @objc private func pulled(_ pan:UIScreenEdgePanGestureRecognizer) {
        let ahead:CGFloat = pan.edges == .right ? -1 : 1, part = min(1,max(0,pan.translation(in:view).x * ahead / max(1,view.bounds.width)))
        switch pan.state {
        case .began: view.endEditing(true); journey.begin(); stack.popViewController(animated:true)
        case .changed: journey.move(part)
        case .ended,.cancelled,.failed: let speed = pan.velocity(in:view).x * ahead; journey.end(pan.state == .ended && (part > 0.42 || speed > 520) && speed > -300) { [weak self] in self?.setNeedsStatusBarAppearanceUpdate() }
        default: break
        }
    }
    private let first:MeshPage?
    /// One arrival is enough until the app is opened anew.
    private static var landed = false
    init(_ first:MeshPage? = nil) { self.first = first; super.init(nibName:nil,bundle:nil) }
    required init?(coder:NSCoder) { fatalError() }
    override var preferredStatusBarStyle:UIStatusBarStyle { stack.topViewController === shelf && shelf?.overrideUserInterfaceStyle == .light ? .darkContent : .lightContent }
    /// The bookcase stands indoors. It alone follows the light and dark of the rest of the app.
    private weak var shelf:UIViewController?
    private var watch:(any UITraitChangeRegistration)?
    private func day(_ page:UIViewController) -> UIViewController { shelf = page; follow(); return page }
    private func follow() { shelf?.overrideUserInterfaceStyle = view.window?.traitCollection.userInterfaceStyle ?? .dark; setNeedsStatusBarAppearanceUpdate() }
    override func viewIsAppearing(_ animated:Bool) {
        super.viewIsAppearing(animated); follow()
        if watch == nil, let window = view.window { watch = window.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { [weak self] (_:UIWindow,_:UITraitCollection) in self?.follow() } }
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = UIColor(Night.paper)
        view.install(sky); sky.pinEdges(to:view)
        stack.setNavigationBarHidden(true,animated:false); stack.view.backgroundColor = .clear
        addChild(stack); view.install(stack.view); stack.view.pinEdges(to:view); stack.didMove(toParent:self)
        railBack.isHidden = true
        railBack.accessibilityIdentifier = "mesh.back"
        view.addSubview(railBack)
        journey.scene = { [weak self] in self?.scene($0) ?? .gone }; journey.sky = sky
        stack.delegate = journey; stack.interactivePopGestureRecognizer?.isEnabled = false
        let pull = UIScreenEdgePanGestureRecognizer(target:self,action:#selector(pulled(_:))); pull.edges = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? .right : .left; pull.delegate = self; view.addGestureRecognizer(pull)
        stack.viewControllers = [host(MeshHome())]
        if let first { go(first,animated:false) } else if !Self.landed { seat.landed = false; sky.land { [weak self] in self?.seat.landed = true } }
        Self.landed = true
    }
    func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool { stack.viewControllers.count > 1 }
    private var way:MeshWay { MeshWay(go:{ [weak self] in self?.go($0) },grow:{ [weak self] page,spot in self?.go(page,from:spot) },stage:{ [weak self] in self?.stage($0) },sky:sky,back:{ [weak self] in self?.back() },replace:{ [weak self] in self?.go($0,replace:true) },closeGroup:{ [weak self] in
        guard let self else { return }
        let pages = stack.viewControllers
        stack.popToViewController(pages[max(0,pages.count - 3)],animated:true)
    },seat:seat) }
    private func host<V:View>(_ page:V) -> UIViewController {
        let made = UIHostingController(rootView:page.environment(\.meshWay,way).foregroundStyle(SheetKit.ink).tint(SheetKit.tint).typed())
        made.view.backgroundColor = .clear
        return made
    }
    private func back() {
        view.endEditing(true)
        guard stack.transitionCoordinator == nil else { return }
        if stack.viewControllers.count > 1 { stack.popViewController(animated:true); setNeedsStatusBarAppearanceUpdate() }
        else if presentingViewController != nil { dismiss(animated:true) }
        else { leave?() }
    }
    var leave:(()->Void)?
    /// The pages keep the corners, the lower edge and the strip under the clock where the rest of the workspace has them.
    private let seat = MeshSeat()
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let space = workspaceSpacing, safe = view.safeAreaLayoutGuide.layoutFrame, half = TideTheme.hit / 2
        guard safe.width > 0 else { return }
        let rail = DuoActionRail.layout(in:self,minimumActions:2), mirrored = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let side = space.controls, top = space.top
        railBack.isHidden = rail == nil
        if let rail {
            railBack.bounds.size = rail.buttonFrame(0).size
            railBack.center = CGPoint(x:rail.centerX,y:rail.buttonFrame(0).midY)
        }
        let corner = rail.map { CGPoint(x:$0.centerX,y:$0.buttonFrame(1).midY) } ?? CGPoint(x:mirrored ? safe.minX + side + half : safe.maxX - side - half,y:safe.minY + top + half)
        seat.set(.init(side:side,top:top,foot:DuoActionRail.footerOffset(in:self) ?? -max(10,space.bottom),corner:corner,middle:safe.midX / max(1,view.bounds.width),beside:rail == nil))
    }
    /// The page on top wants to be seen from somewhere else.
    private func stage(_ to:MeshSky.Scene) { guard let page = stack.topViewController, scenes[ObjectIdentifier(page)] != to else { return }; scenes[ObjectIdentifier(page)] = to; sky.fly(to) }
    func go(_ page:MeshPage,from spot:CGRect? = nil,animated:Bool = true,replace:Bool = false) {
        let next:UIViewController = switch page {
        case .talks: host(MeshTalks()); case .talk(let id): MeshTalkController(id,way); case .room: MeshRoomController(way); case .shelf: day(host(MeshShelf())); case .mine: host(MeshMine())
        case .ask(let node): MeshAskController(node,way); case .person(let id): host(MeshPersonPage(id:id)); case .card: host(MeshCardPage()); case .scan: host(MeshScan())
        case .rules: host(MeshPane(meshText("StarMesh settings")) { MeshRules() }); case .group(let id): host(MeshGroupPage(id:id))
        case .internet: host(MeshInternet()); case .sharing: host(MeshSharing()); case .ways: host(MeshWays()); case .mailbox: host(MeshMailbox())
        case .chains: host(MeshChains()); case .chain(let id): host(MeshChainPage(id:id)); case .found: host(MeshFoundChain()); case .publish(let id): host(MeshPublish(id:id)); case .bridge: host(MeshBridgePage()); case .bit(let id): MeshBitController(id,way)
        case .stations: host(StationsPage()); case .station(let id): host(StationPage(id:id)); case .stationPart(let id,let part): host(StationPartPage(id:id,part:part)); case .newStation: host(StationNewPage()); case .join(let card): host(StationJoinPage(card:card))
        case .pass(let id): host(StationPassPage(id:id)); case .profile(let id): host(StationMakePage(id:id)); case .seen(let data): host(StationSeenPage(data:data))
        case .sims: host(SimsPage()); case .sim(let id): host(SimPage(id:id)); case .subscriber(let net,let person,let eid): host(SubscriberPage(network:net,person:person,eid:eid)); case .line(let id): host(SimLinePage(id:id))
        }
        defer { setNeedsStatusBarAppearanceUpdate() }
        scenes = scenes.filter { key,_ in stack.viewControllers.contains { ObjectIdentifier($0) == key } }
        scenes[ObjectIdentifier(next)] = switch page { case .internet: .ground; case .ask: .ground; case .mailbox: .post; case .card,.chains,.chain: .low; default: .gone }
        journey.spot(spot.flatMap { $0.width > 1 ? view.convert($0,from:nil) : nil },for:next)
        if replace, stack.viewControllers.count > 1 { stack.setViewControllers(stack.viewControllers.dropLast() + [next],animated:animated) } else { stack.pushViewController(next,animated:animated) }
    }
}
struct MeshWay { var go:(MeshPage)->Void = { _ in }, grow:(MeshPage,CGRect)->Void = { _,_ in }, stage:(MeshSky.Scene)->Void = { _ in }, sky:MeshSky?, back:()->Void = {}, replace:(MeshPage)->Void = { _ in }, closeGroup:()->Void = {}, seat = MeshSeat() }
/// Where the corners of a page are.
@MainActor @Observable final class MeshSeat {
    struct Place:Equatable { var side:CGFloat = 20, top:CGFloat = 0, foot:CGFloat = -10, corner = CGPoint.zero, middle:CGFloat = 0.5, beside = true }
    private(set) var place = Place()
    /// Before that only the sky is there.
    var landed = true
    nonisolated init() {}
    func set(_ next:Place) { if next != place { place = next } }
}
/// The one button that belongs to a page. It stands across from the way back, or under the clock where there is a strip for it.
struct MeshCorner<Button:View>:ViewModifier {
    let button:Button
    @Environment(\.meshWay) private var way
    @Environment(\.layoutDirection) private var direction
    func body(content:Content) -> some View {
        content.overlay {
            GeometryReader { _ in button.environment(\.layoutDirection,direction).frame(width:TideTheme.hit,height:TideTheme.hit).position(way.seat.place.corner) }.environment(\.layoutDirection,.leftToRight).ignoresSafeArea()
        }
    }
}
/// The planet goes along when a page is scrolled.
struct MeshDrift:ViewModifier {
    @Environment(\.meshWay) private var way
    func body(content:Content) -> some View { content.onScrollGeometryChange(for:CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action:{ _,y in way.sky?.scrolled = y } }
}
extension EnvironmentValues { @Entry var meshWay = MeshWay() }

/// One page: the way back, the title, and what is on it.
struct MeshPane<Content:View,Trailing:View>:View {
    let title:String
    @ViewBuilder let content:Content
    @ViewBuilder let trailing:Trailing
    @Environment(\.meshWay) private var way
    init(_ title:String,@ViewBuilder content:()->Content,@ViewBuilder trailing:()->Trailing) { self.title = title; self.content = content(); self.trailing = trailing() }
    var body:some View {
        ScrollView { VStack(alignment:.leading,spacing:22) { content }.padding(.horizontal,way.seat.place.side).padding(.top,8).padding(.bottom,36).frame(maxWidth:720).frame(maxWidth:.infinity) }
            .scrollDismissesKeyboard(.interactively)
            .scrollEdgeEffectStyle(.soft,for:.vertical)
            .safeAreaBar(edge:.top,spacing:0) {
                MeshBar(title:title).background {
                    LinearGradient(colors:[Night.paper,Night.paper.opacity(0.98),Night.paper.opacity(0.88),.clear],startPoint:.top,endPoint:.bottom)
                        .padding(.bottom,-20).ignoresSafeArea(edges:.top)
                }
            }
            .modifier(MeshCorner(button:trailing))
            .modifier(MeshDrift())
    }
}
extension MeshPane where Trailing == EmptyView { init(_ title:String,@ViewBuilder content:()->Content) { self.init(title,content:content,trailing:{ EmptyView() }) } }
struct MeshBar:View {
    let title:String
    var detail = ""
    @Environment(\.meshWay) private var way
    var body:some View {
        ZStack {
            VStack(spacing:1) {
                Text(title).font(.face(.headline)).lineLimit(1).accessibilityAddTraits(.isHeader)
                if !detail.isEmpty { Text(detail).font(.face(.caption)).foregroundStyle(SheetKit.soft).lineLimit(1) }
            }.padding(.horizontal,64)
            if way.seat.place.beside {
                HStack { RoundGlass("chevron.backward",label:L10n.string("Back",table:.common),action:way.back); Spacer() }
            }
        }.frame(minHeight:TideTheme.hit).padding(.horizontal,way.seat.place.side).padding(.top,way.seat.place.top).padding(.bottom,8)
    }
}
