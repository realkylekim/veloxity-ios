import UIKit

/// Windows of the system that show pages of a computer. Pages move there as they are: nothing loads again, and nothing
/// that was typed into them is lost.
@MainActor enum PreviewScenes {
    static let activity = "xythera.chat.preview"
    static func activity(_ page:PreviewPage) -> NSUserActivity {
        let one = NSUserActivity(activityType:activity); one.title = page.title.isEmpty ? page.short : page.title
        one.userInfo = ["preview":page.url.absoluteString,"of":page.computer.uuidString,"page":page.id.uuidString]
        one.targetContentIdentifier = "preview|" + page.id.uuidString
        return one
    }
    static func open(_ page:PreviewPage) {
        let options = UIWindowScene.ActivationRequestOptions(); options.requestingScene = UIApplication.shared.connectedScenes.first { $0.activationState == .foregroundActive }
        // A phone keeps every window that was ever opened, so one that was left is taken again.
        let left = UIDevice.current.userInterfaceIdiom == .phone ? UIApplication.shared.openSessions.first { $0.userInfo?["preview"] != nil && ($0.scene == nil || ($0.scene?.delegate as? PreviewScene)?.gone == true) } : nil
        let one = activity(page); left?.userInfo = one.userInfo as? [String:Any]
        let request = left.map { UISceneSessionActivationRequest(session:$0,options:options) } ?? UISceneSessionActivationRequest(role:.windowApplication,userActivity:one,options:options)
        // It has a place of its own from now on, so the app does not show it any more.
        page.place = page.id
        UIApplication.shared.activateSceneSession(for:request) { _ in page.place = nil; TouchFeedback.shared.play(.warning) }
    }
    static func isOurs(_ session:UISceneSession,_ options:UIScene.ConnectionOptions) -> Bool { options.userActivities.contains { $0.activityType == activity } || session.stateRestorationActivity?.activityType == activity || session.userInfo?["preview"] != nil }
}

final class PreviewScene:UIResponder,UIWindowSceneDelegate,SideScene {
    var window:UIWindow?
    private(set) var gone = false
    private var room:PreviewRoom?, address:URL?, computer:UUID?, job:Task<Void,Never>?

    func scene(_ scene:UIScene,willConnectTo session:UISceneSession,options:UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        scene.sizeRestrictions?.minimumSize = CGSize(width:320,height:360)
        Typeface.dress()
        let window = UIWindow(windowScene:scene); self.window = window
        window.traitOverrides[TideTheme.AccentTrait.self] = TideTheme.accentHex; window.tintColor = TideTheme.controlAccent.color
        fill(options.userActivities.first { $0.activityType == PreviewScenes.activity }?.userInfo ?? session.userInfo.map { $0 as [AnyHashable:Any] } ?? session.stateRestorationActivity?.userInfo ?? [:],session)
        window.makeKeyAndVisible()
    }
    private func fill(_ info:[AnyHashable:Any],_ session:UISceneSession) {
        gone = false
        address = (info["preview"] as? String).flatMap(URL.init); computer = (info["of"] as? String).flatMap(UUID.init)
        session.userInfo = info as? [String:Any]
        let desk = PreviewDesk.shared, known = (info["page"] as? String).flatMap(UUID.init)
        guard let address, let computer, PreviewPage.local(address.host()) else { return wait(ComputerAgent.say("This page is no longer there.")) }
        if let page = desk.pages.first(where:{ $0.id == known }) { show(page); return }
        // After a new start of the app the computer has to come first. Its server may be gone, and then the page says so.
        guard let book = ComputerBook.shared[computer] else { return wait(ComputerAgent.say("This page is no longer there.")) }
        wait(book.name,loads:true)
        job = Task { [weak self] in
            do { _ = try await ComputerAgent.shared.connect(book); guard !Task.isCancelled, let self else { return }; let page = PreviewDesk.shared.open(address,on:computer,new:true,person:false,place:UUID()); show(page) }
            catch { if !Task.isCancelled { self?.wait(ComputerText.fault(error)) } }
        }
    }
    private func show(_ page:PreviewPage) {
        let place = page.place ?? page.id; page.place = place; PreviewDesk.shared.current = page.id
        let room = PreviewRoom(place); self.room = room
        room.bar.shrinks = ("pip","Back to the conversation")
        room.want = { [weak self] want in switch want { case .shrink,.side,.float,.full: self?.home(); default: self?.close() } }
        room.ways = { [("Back to the conversation","pip",.shrink)] }
        window?.rootViewController = room; window?.windowScene?.title = page.title.isEmpty ? page.short : page.title
    }
    private func wait(_ text:String,loads:Bool = false) {
        let page = UIViewController(); page.view.backgroundColor = TideTheme.paper.color
        var one = loads ? UIContentUnavailableConfiguration.loading() : .empty(); one.text = text; page.contentUnavailableConfiguration = one; window?.rootViewController = page
    }
    private func home() {
        guard let mine = window?.windowScene?.session, room?.place != nil else { return close() }
        ComputerScenes.front(mine) { [weak self] in self?.handOver() }
    }
    private func handOver() {
        guard let place = room?.place else { return close() }
        let pages = PreviewDesk.shared.pages(in:place); for page in pages { page.place = nil }
        room?.want = nil; room = nil; close()
        if let page = pages.last { PreviewDesk.shared.current = page.id; PreviewDesk.shared.show?(page,true) }
    }
    private func close() {
        leave()
        guard let session = window?.windowScene?.session, UIDevice.current.userInterfaceIdiom != .phone else { wait(ComputerAgent.say("This page is no longer there.")); return }
        UIApplication.shared.requestSceneSessionDestruction(session,options:nil)
    }
    private func leave() {
        gone = true; job?.cancel()
        if let place = room?.place { room?.want = nil; for page in PreviewDesk.shared.pages(in:place) { PreviewDesk.shared.close(page) } }
        room = nil
    }
    func sceneDidBecomeActive(_ scene:UIScene) { if gone, scene.session.userInfo?["page"] as? String != nil, let info = scene.session.userInfo { fill(info,scene.session) } }
    func sceneDidDisconnect(_ scene:UIScene) { leave() }
    func stateRestorationActivity(for scene:UIScene) -> NSUserActivity? { room?.page.map(PreviewScenes.activity) }
}

/// The page on a display that is connected to the device. The controls and the inspector stay in the hand.
@MainActor enum PreviewDisplay {
    private static weak var page:PreviewPage?
    static var possible:Bool { ComputerDisplay.there }
    static func shows(_ one:PreviewPage) -> Bool { page === one && ComputerDisplay.there && one.view.window != nil && one.view.window === ComputerDisplay.guest?.view.window }
    static func show(_ next:PreviewPage?) {
        page = next
        guard let next else { ComputerDisplay.lend(nil); return }
        let host = Host(); host.web = next.view; ComputerDisplay.lend(host)
    }
    private final class Host:UIViewController {
        var web:UIView?
        override func viewDidLoad() { super.viewDidLoad(); view.backgroundColor = .black; if let web { web.removeFromSuperview(); web.transform = .identity; view.addSubview(web) } }
        override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); if web?.superview === view { web?.frame = view.bounds } }
    }
}
