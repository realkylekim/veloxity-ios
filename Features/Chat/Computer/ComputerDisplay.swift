import UIKit

/// A display that is connected to the device. While a computer fills the device, the display shows its desktop and nothing
/// else, and the device keeps the controls. At any other time this scene has no window, so the system mirrors the device.
final class ComputerDisplay:UIResponder,UIWindowSceneDelegate {
    var window:UIWindow?
    private static weak var shared:ComputerDisplay?
    private static weak var wanted:(any ComputerScreen)?
    /// Whether the desktop is on another display right now.
    static var shows:Bool { shared?.window != nil }
    private weak var scene:UIWindowScene?
    private let canvas = ScreenCanvas()

    func scene(_ scene:UIScene,willConnectTo session:UISceneSession,options:UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        self.scene = scene; Self.shared = self
        Self.show(Self.wanted)
    }
    func sceneDidDisconnect(_ scene:UIScene) { canvas.show(nil); window?.isHidden = true; window = nil; if Self.shared === self { Self.shared = nil } }

    static var there:Bool { shared?.scene != nil }
    /// Something else that has the display for a while, such as a page. The computer comes back after it.
    private(set) static var guest:UIViewController?
    static func lend(_ host:UIViewController?) {
        guard let shared, let scene = shared.scene else { guest = nil; return }
        shared.canvas.show(nil); shared.window?.isHidden = true; shared.window?.windowScene = nil; shared.window = nil; guest = host
        guard let host else { show(wanted); return }
        let window = UIWindow(windowScene:scene); window.rootViewController = host; window.isHidden = false; shared.window = window
    }
    static func show(_ screen:(any ComputerScreen)?) {
        wanted = screen
        guard let shared, let scene = shared.scene, guest == nil else { return }
        guard let screen else {
            shared.canvas.show(nil); shared.window?.isHidden = true; shared.window?.windowScene = nil; shared.window = nil
            return
        }
        if shared.window == nil {
            let window = UIWindow(windowScene:scene), room = Room()
            room.canvas = shared.canvas; room.backgroundColor = .black; room.addSubview(shared.canvas)
            shared.canvas.resized = { [weak room] in room?.setNeedsLayout() }
            let host = UIViewController(); host.view = room
            window.rootViewController = host; window.isHidden = false
            shared.window = window
        }
        shared.canvas.show(screen)
    }
    /// As large as it fits, with nothing cut off.
    private final class Room:UIView {
        weak var canvas:ScreenCanvas?
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let canvas, let size = canvas.screen?.size, size.width > 0, size.height > 0 else { return }
            let each = min(bounds.width / size.width,bounds.height / size.height)
            canvas.frame = CGRect(x:(bounds.width - size.width * each) / 2,y:(bounds.height - size.height * each) / 2,width:size.width * each,height:size.height * each)
        }
    }
}
