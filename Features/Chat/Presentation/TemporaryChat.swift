import UIKit

/// The same canvas as the page beneath, so only the ghost appears to arrive.
/// Neutral paper extends behind the home indicator in both appearances.
final class PrivateSky:UIView {
    override class var layerClass:AnyClass { CAGradientLayer.self }
    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled = false
        updateColors()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (sky:PrivateSky, _:UITraitCollection) in
            sky.updateColors()
        }
    }
    private func updateColors() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let stops = dark ? [0x181818,0x181818] : [0xFFFFFF,0xFFFFFF]
        (layer as! CAGradientLayer).colors = stops.map { value in
            UIColor(red:CGFloat(value >> 16)/255,green:CGFloat((value >> 8)&255)/255,blue:CGFloat(value&255)/255,alpha:1).cgColor
        }
    }
    required init?(coder:NSCoder) { fatalError() }
}

@MainActor enum TemporaryChat {
    static let symbol = GhostMark.outline
    static func discard(in host:UIViewController) {
        for case let editor as NativeWorkspace in host.children where editor.temporary {
            editor.finishSession()
            detach(editor)
        }
    }
    private static func detach(_ editor:NativeWorkspace) {
        guard editor.parent != nil else { return }
        editor.cancelPrivateReveal?()
        editor.cancelPrivateReveal = nil
        editor.reopenPrivate = nil
        editor.ghostFlight?.cancel()
        editor.ghostFlight = nil
        editor.onClose = nil
        editor.willMove(toParent:nil)
        editor.view.removeFromSuperview()
        editor.removeFromParent()
        editor.restoreHost?()
        editor.restoreHost = nil
    }
    static func show(in host:UIViewController,from button:UIView? = nil) {
        // Tapped again while the chat is on its way out: it turns around.
        if let leaving = host.children.lazy.compactMap({ $0 as? NativeWorkspace }).first(where:{ $0.temporary }), let reopen = leaving.reopenPrivate {
            reopen()
            return
        }
        guard host.presentedViewController == nil,
              !host.children.contains(where:{ ($0 as? NativeWorkspace)?.temporary == true }) else { return }
        if let parent = host as? NativeWorkspace {
            parent.speech.stop()
            parent.replyReader.stop()
        }
        host.view.endEditing(true)
        TouchFeedback.shared.play(.temporaryIn)
        let editor = NativeWorkspace()
        editor.temporary = true
        editor.ghostButton = button
        editor.openingGhost = button != nil && !UIAccessibility.isReduceMotionEnabled
        editor.temporaryFooter = (host as? HomeController)?.duoChatFooter
        let hidden = host.view.subviews.filter { !$0.accessibilityElementsHidden }
        hidden.forEach { $0.accessibilityElementsHidden = true }
        // A masked glass effect can sample a sibling below its parent. Remove
        // the underlying composer from the backdrop without changing layout.
        let composers = host.view.subviews.flatMap { [$0] + $0.subviews }.compactMap { $0 as? GlassInput }
        if let original = composers.first(where:{ !$0.isHidden && $0.superview?.isHidden == false }) ?? composers.first {
            editor.compactEntry = original.textView.isHidden
            editor.dock.effort = original.effort
            editor.dock.workMode = original.workMode
        }
        host.addChild(editor)
        host.view.install(editor.view)
        editor.view.pinEdges(to:host.view)
        editor.view.accessibilityViewIsModal = true
        editor.didMove(toParent:host)
        host.view.layoutIfNeeded()
        editor.open(.newChat)
        if editor.temporaryFooter != nil {
            host.view.layoutIfNeeded()
            composers.forEach { $0.alpha = 0 }
        }
        editor.restoreHost = {
            hidden.forEach { $0.accessibilityElementsHidden = false }
            composers.forEach { $0.alpha = 1 }
            button?.alpha = 1
            (button as? UIButton)?.imageView?.alpha = 1
        }
        editor.onClose = { [weak editor] in
            guard let editor,editor.view.isUserInteractionEnabled else { return }
            editor.view.endEditing(true)
            editor.view.isUserInteractionEnabled = false
            TouchFeedback.shared.play(.temporaryOut)
            editor.cancelPrivateReveal?()
            editor.cancelPrivateReveal = nil
            if editor.temporaryFooter == nil { composers.forEach { $0.alpha = 1 } }
            editor.reopenPrivate = { [weak editor] in
                guard let editor else { return }
                editor.reopenPrivate = nil
                editor.cancelPrivateReveal?()
                editor.cancelPrivateReveal = nil
                editor.view.isUserInteractionEnabled = true
                TouchFeedback.shared.play(.temporaryIn)
                editor.sendGhost(home:false)
                enter()
            }
            editor.sendGhost(home:true)
            sweep(editor,entering:false) {
                // The page is gone before the ghost is. It lands in the button first.
                let leave = {
                    editor.finishSession()
                    detach(editor)
                    UIAccessibility.post(notification:.screenChanged,argument:nil)
                }
                if editor.ghostFlight == nil { leave() } else { editor.ghostHome = leave }
            }
        }
        func enter() {
            sweep(editor,entering:true) { [weak editor] in
                if let editor, editor.parent != nil, editor.view.isUserInteractionEnabled {
                    composers.forEach { $0.alpha = 0 }
                }
                if let editor, editor.view.window != nil { UIAccessibility.post(notification:.screenChanged,argument:editor.heading) }
            }
        }
        enter()
    }

    private static func sweep(_ editor:NativeWorkspace, entering:Bool, completion:@escaping ()->Void) {
        let page = editor.view!
        let reduced = UIAccessibility.isReduceMotionEnabled
        let motion = UIViewPropertyAnimator(duration:reduced ? 0.15 : (entering ? 0.34 : 0.23),
            controlPoint1:CGPoint(x:0.2,y:0.76),controlPoint2:CGPoint(x:0.25,y:1))
        // Keep a single glass composer fully visible throughout the Duo transition.
        // PrivateSky supplies the background as the other views fade around it.
        let fixedComposer = editor.temporaryFooter != nil
        if fixedComposer { page.backgroundColor = .clear }
        let fading = fixedComposer ? page.subviews.filter { $0 !== editor.dock && !$0.isHidden && $0.alpha == 1 } : [page]
        let drift = reduced ? CGAffineTransform.identity : CGAffineTransform(translationX:0,y:12)
        // A page that was already moving carries on from where it is.
        if entering, editor.header.transform.isIdentity, page.alpha == 1 {
            fading.forEach { $0.alpha = 0 }
            editor.header.transform = drift
        }
        motion.addAnimations {
            fading.forEach { $0.alpha = entering ? 1 : 0 }
            editor.header.transform = entering ? .identity : drift
            editor.table.transform = entering ? .identity : drift
        }
        motion.addCompletion { [weak editor] position in
            guard position == .end else { return }
            editor?.cancelPrivateReveal = nil
            completion()
        }
        // Stopping leaves every view as it looks now, which is where the next movement starts.
        editor.cancelPrivateReveal = { motion.stopAnimation(true) }
        motion.startAnimation()
    }
}

extension NativeWorkspace {
    private func ghostPlace(_ view:UIView,in host:UIView) -> CGPoint {
        // The page may be drifting. Aim for where it will stop.
        let moved = view.isDescendant(of:table) || view.isDescendant(of:self.view) ? table.transform.ty : 0
        let place = view.convert(CGPoint(x:view.bounds.midX,y:view.bounds.midY),to:host)
        return CGPoint(x:place.x,y:place.y - (statePanel?.isDescendant(of:table) == true ? moved : 0))
    }
    /// Fly the ghost from its button to the middle of the page.
    func revealIncognito(_ intro:IncognitoIntro) {
        guard openingGhost else { return }
        openingGhost = false
        parent?.view.layoutIfNeeded()
        guard !intro.ghost.bounds.isEmpty else { return }
        sendGhost(home:false)
    }
    /// One ghost makes both trips. An unused chat sends it home, and a used one
    /// has already replaced it.
    func sendGhost(home:Bool) {
        guard !UIAccessibility.isReduceMotionEnabled, let intro = incognitoIntro, let ghostButton, let host = parent?.view else {
            ghostButton?.alpha = 1
            return
        }
        let button = ghostPlace(ghostButton,in:host), page = ghostPlace(intro.ghost,in:host)
        let mark = (ghostButton as? UIButton)?.imageView
        let flight = ghostFlight ?? GhostFlight(size:intro.ghost.bounds.width,at:home ? page : button,small:!home,in:host)
        ghostFlight = flight
        intro.ghost.alpha = 0
        mark?.alpha = 0
        UIView.animate(withDuration:0.2,delay:0,options:[.beginFromCurrentState,.allowUserInteraction]) { ghostButton.alpha = home ? 1 : 0 }
        if !home { intro.revealWords() }
        flight.head(to:home ? button : page,home:home) { [weak self] in
            guard let self else { return }
            ghostFlight = nil
            if home { mark?.alpha = 1 } else { intro.ghost.alpha = 1 }
            ghostHome?()
            ghostHome = nil
        }
    }
}
