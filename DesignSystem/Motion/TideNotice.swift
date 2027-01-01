import UIKit

/// A short word about what just happened. On a phone with a Dynamic Island it grows out of the island and goes back in,
/// so nothing on the page is covered. Elsewhere it hangs below the status bar in the same black.
final class TideNotice:UIView {
    enum Kind { case done, failed }
    private static let camera = CGSize(width:126,height:37)
    private var expiry:Task<Void,Never>?
    private let mark = CAShapeLayer(), title = UILabel(), inside = UIView()
    private var island = false

    /// `symbol` only decides between a tick and a warning; the mark itself is drawn as it arrives.
    static func show(_ text:String,symbol:String = "checkmark",in host:UIView) { show(text,kind:symbol.contains("checkmark") ? .done : .failed,in:host) }
    /// For SwiftUI pages, which have no view of their own to name.
    static func say(_ text:String,kind:Kind = .done) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let window = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.keyWindow { show(text,kind:kind,in:window) }
    }
    static func show(_ text:String,kind:Kind,in host:UIView) {
        guard let window = host.window ?? (host as? UIWindow) else { return }
        let old = window.subviews.compactMap { $0 as? TideNotice }.last
        let notice = old ?? TideNotice(frame:.zero)
        if old == nil { window.addSubview(notice) } else { window.bringSubviewToFront(notice) }
        notice.present(text,kind,fresh:old == nil)
    }

    private override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled = false
        accessibilityIdentifier = "actionNotice"
        backgroundColor = .black
        clipsToBounds = true
        layer.cornerCurve = .continuous
        title.textColor = .white
        title.font = UIFontMetrics(forTextStyle:.subheadline).scaledFont(for:.face(ofSize:15,weight:.medium),maximumPointSize:21)
        title.numberOfLines = 2
        mark.fillColor = nil; mark.lineWidth = 2.2; mark.lineCap = .round; mark.lineJoin = .round
        inside.layer.addSublayer(mark); inside.addSubview(title); addSubview(inside)
    }
    required init?(coder:NSCoder) { fatalError() }

    private func present(_ text:String,_ kind:Kind,fresh:Bool) {
        guard let window = superview else { return }
        expiry?.cancel()
        title.text = text
        let safe = window.safeAreaInsets.top, room = window.bounds
        island = window.traitCollection.userInterfaceIdiom == .phone && safe >= 59 && room.width < 450 && room.height > room.width
        let size = title.sizeThatFits(CGSize(width:min(300,room.width - 96),height:80))
        let content = CGSize(width:18 + 9 + ceil(size.width),height:max(20,ceil(size.height)))
        let width = max(island ? Self.camera.width + 12 : 0,content.width + 40)
        let top = island ? safe - 48 : safe + 6, over = island ? Self.camera.height : 0
        let open = CGRect(x:(room.width - width) / 2,y:top,width:width,height:over + content.height + (island ? 18 : 24))
        let shut = island ? CGRect(x:(room.width - Self.camera.width) / 2,y:top,width:Self.camera.width,height:Self.camera.height)
            : CGRect(x:open.minX,y:-open.height,width:open.width,height:open.height)
        let still = UIAccessibility.isReduceMotionEnabled
        let place = { [self] in
            inside.frame = CGRect(x:(width - content.width) / 2,y:over + (island ? 5 : 12),width:content.width,height:content.height)
            title.frame = CGRect(x:27,y:(content.height - size.height) / 2,width:ceil(size.width),height:size.height)
        }
        draw(kind,y:content.height / 2,still:still)
        if fresh {
            place()
            frame = still ? open : shut; alpha = still || !island ? 0 : 1; inside.alpha = 0
            round(frame.height)
            if !still, island { inside.center.x = shut.width / 2; inside.transform = .init(scaleX:0.8,y:0.8) }
        }
        UIView.animate(withDuration:still ? 0.12 : 0.46,delay:0,usingSpringWithDamping:0.78,initialSpringVelocity:0.3,options:[.beginFromCurrentState]) { [self] in
            alpha = 1; frame = open; round(open.height); inside.transform = .identity; place()
        }
        UIView.animate(withDuration:0.18,delay:still || !fresh ? 0 : 0.09,options:[.beginFromCurrentState]) { self.inside.alpha = 1 }
        UIAccessibility.post(notification:.announcement,argument:text)
        // Long enough to read: about a second and a half, more for a sentence.
        let stay = min(4,1.3 + Double(text.count) * 0.03)
        expiry = Task { [weak self] in
            try? await Task.sleep(for:.seconds(stay))
            guard let self, !Task.isCancelled else { return }
            UIView.animate(withDuration:0.12,delay:0,options:[.beginFromCurrentState]) { self.inside.alpha = 0 }
            UIView.animate(withDuration:still ? 0.12 : 0.3,delay:0,usingSpringWithDamping:0.95,initialSpringVelocity:0,options:[.beginFromCurrentState]) {
                if still { self.alpha = 0 } else { self.frame = shut; self.round(shut.height); self.inside.center.x = shut.width / 2; if !self.island { self.alpha = 0 } }
            } completion:{ _ in if self.expiry?.isCancelled == false { self.removeFromSuperview() } }
        }
    }
    private func round(_ height:CGFloat) { layer.cornerRadius = min(height / 2,26) }
    private func draw(_ kind:Kind,y:CGFloat,still:Bool) {
        let path = UIBezierPath()
        if kind == .done { path.move(to:CGPoint(x:2.5,y:y + 0.5)); path.addLine(to:CGPoint(x:7,y:y + 5)); path.addLine(to:CGPoint(x:15.5,y:y - 5)) }
        else { path.move(to:CGPoint(x:9,y:y - 7)); path.addLine(to:CGPoint(x:9,y:y + 1.5)); path.move(to:CGPoint(x:9,y:y + 6.4)); path.addLine(to:CGPoint(x:9,y:y + 6.5)) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        mark.path = path.cgPath; mark.strokeColor = (kind == .done ? UIColor.white : .systemOrange).cgColor
        CATransaction.commit()
        guard !still else { return }
        let stroke = CABasicAnimation(keyPath:"strokeEnd"); stroke.fromValue = 0; stroke.toValue = 1; stroke.duration = 0.28; stroke.beginTime = CACurrentMediaTime() + 0.16
        stroke.fillMode = .backwards; stroke.timingFunction = CAMediaTimingFunction(name:.easeOut); mark.add(stroke,forKey:"draw")
    }
}
