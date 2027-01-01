import UIKit

/// A window that shows one thing beside the app itself, such as a computer.
@MainActor protocol SideScene:AnyObject {}
extension UIApplication {
    /// The window the app itself is in, however many others there are.
    var homeWindow:UIWindow? {
        let scenes = connectedScenes.compactMap { $0 as? UIWindowScene }.filter { !($0.delegate is SideScene) && $0.session.role == .windowApplication }
        return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first { $0.activationState == .foregroundInactive } ?? scenes.first)?.keyWindow
    }
}
