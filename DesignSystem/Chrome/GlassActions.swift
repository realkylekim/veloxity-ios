import SwiftUI
import UIKit

/// The actions in a top corner share one glass container, as items in a system bar
/// do. A second action divides from the first and flows back into it, and a glyph
/// gives way to the next with the system's own replacement.
final class GlassActions:UIVisualEffectView {
    private var swap:UIViewController?
    private var swapID = UUID()

    init() {
        if #available(iOS 26,*) {
            let effect = UIGlassContainerEffect()
            // Shorter than the gap at rest, so the two stay round and only
            // run together while one is leaving the other.
            effect.spacing = 6
            super.init(effect:effect)
        } else { super.init(effect:nil) }
    }
    required init?(coder:NSCoder) { fatalError() }

    /// Only the buttons take touches. The page keeps the rest of the screen.
    override func hitTest(_ point:CGPoint,with event:UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point,with:event), hit !== self, hit !== contentView else { return nil }
        return hit
    }
    func hold(_ button:UIView) { contentView.install(button) }

    func divide(_ part:UIButton,from whole:UIView,visible:Bool) {
        part.isUserInteractionEnabled = visible
        part.accessibilityElementsHidden = !visible
        layoutIfNeeded()
        let away = CGAffineTransform(translationX:whole.center.x - part.center.x,y:whole.center.y - part.center.y).scaledBy(x:0.72,y:0.72)
        if visible, part.isHidden {
            part.transform = away
            part.alpha = 0
            part.isHidden = false
        }
        // UIKit can rebuild a configuration's image view when the native
        // rail reparents us. Animate the whole button, never its private glyph.
        part.imageView?.alpha = 1
        UIView.animate(withDuration:visible ? 0.42 : 0.26,delay:0,
                       usingSpringWithDamping:visible ? 0.8 : 1,initialSpringVelocity:0,
                       options:[.beginFromCurrentState,.allowUserInteraction]) {
            part.transform = visible ? .identity : away
            part.alpha = visible ? 1 : 0
        } completion:{ [weak part] finished in
            guard finished, let part, !part.isUserInteractionEnabled else { return }
            part.isHidden = true
            part.transform = .identity
        }
    }

    /// `blurReplace` belongs to SwiftUI and takes any artwork, not only symbols. It
    /// runs above the button once, and the button owns its glyph again after that.
    func replace(_ image:UIImage?,on button:UIButton,animated:Bool) {
        let id = UUID()
        swapID = id
        let image = image.map(Self.drawn)
        let old = button.configuration?.image ?? button.image(for:.normal)
        func set(_ image:UIImage?) {
            if button.configuration != nil { button.configuration?.image = image } else { button.setImage(image,for:.normal) }
        }
        clear()
        guard animated, button.window != nil, !button.isHidden, let old, let image else { set(image); return }
        let host = UIHostingController(rootView:GlyphSwap(old:old,new:image,tint:Color(uiColor:TideTheme.ink.color)))
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.view.accessibilityElementsHidden = true
        host.safeAreaRegions = []
        host.view.frame = button.bounds
        host.view.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        button.addSubview(host.view)
        swap = host
        // An empty picture of the same size keeps the button's own layout.
        set(UIGraphicsImageRenderer(size:image.size).image { _ in })
        DispatchQueue.main.asyncAfter(deadline:.now() + 0.42) { [weak self,weak button] in
            guard let self, swapID == id, let button else { return }
            if button.configuration != nil { button.configuration?.image = image } else { button.setImage(image,for:.normal) }
            button.layoutIfNeeded()
            clear()
        }
    }
    /// A symbol takes its size from whoever shows it. One drawing at one size
    /// looks the same during the change and after it.
    private static func drawn(_ image:UIImage) -> UIImage {
        let side:CGFloat = 24
        let fit = min(1,side / max(image.size.width,image.size.height,1))
        let size = CGSize(width:image.size.width * fit,height:image.size.height * fit)
        return UIGraphicsImageRenderer(size:CGSize(width:side,height:side)).image { _ in
            image.withTintColor(.black,renderingMode:.alwaysOriginal)
                .draw(in:CGRect(x:(side - size.width) / 2,y:(side - size.height) / 2,width:size.width,height:size.height))
        }.withRenderingMode(.alwaysTemplate)
    }
    /// Glass is drawn by the container, which fades as one piece. Fading a
    /// single button would take its glyph and leave an empty circle behind.
    func follow(opacity:CGFloat,x:CGFloat) {
        layer.removeAllAnimations()
        alpha = opacity
        transform = CGAffineTransform(translationX:x,y:0)
    }
    func settle() {
        guard alpha < 1 || !transform.isIdentity else { return }
        UIView.animate(withDuration:0.32,delay:0,usingSpringWithDamping:0.9,initialSpringVelocity:0,options:[.beginFromCurrentState,.allowUserInteraction]) {
            self.alpha = 1
            self.transform = .identity
        }
    }
    private func clear() {
        swap?.view.removeFromSuperview()
        swap = nil
    }
}

private struct GlyphSwap:View {
    let old:UIImage, new:UIImage, tint:Color
    @State private var changed = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body:some View {
        ZStack {
            if changed { glyph(new) } else { glyph(old) }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .onAppear { withAnimation(.smooth(duration:0.34)) { changed = true } }
    }
    private func glyph(_ image:UIImage) -> some View {
        Image(uiImage:image).renderingMode(.template).foregroundStyle(tint)
            .transition(reduced ? AnyTransition.opacity : AnyTransition(.blurReplace))
    }
}
