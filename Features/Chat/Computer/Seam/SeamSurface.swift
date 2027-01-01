import Metal
import UIKit

/// The content of one window on the graphics chip. The chip reads the pixels where they arrived, so the processor makes no
/// second copy of them. A window that rests is never drawn.
final class SeamSurface:UIView,FramePainter,@unchecked Sendable {
    override class var layerClass:AnyClass { CAMetalLayer.self }
    /// Kept apart from the view, because the beat runs on a thread of its own.
    private var metal:CAMetalLayer!
    private let line = NSLock()
    private var asleep = false, slow = 0.0, painted = 0.0, waits = false
    /// Only the beat touches these.
    private var picture:SeamPicture?, pixels:(any MTLBuffer)?, last = CGSize.zero
    private let find:@Sendable ()->SeamPicture?
    /// Its size in pixels, once a picture of that size can be seen.
    var shown:((CGSize)->Void)?

    init(clear:Bool,_ find:@escaping @Sendable ()->SeamPicture?) {
        self.find = find
        super.init(frame:.zero)
        metal = layer as? CAMetalLayer
        metal.device = FrameBeat.device; metal.pixelFormat = .bgra8Unorm; metal.framebufferOnly = false; metal.maximumDrawableCount = 2; metal.allowsNextDrawableTimeout = true
        metal.magnificationFilter = .linear; metal.minificationFilter = .trilinear
        isUserInteractionEnabled = false; backgroundColor = clear ? .clear : .black
        // The view decides this for its layer. The fourth byte of a pixel means nothing in a window without transparent places.
        isOpaque = !clear; metal.isOpaque = !clear
    }
    required init?(coder:NSCoder) { fatalError() }
    var rests = false { didSet { guard rests != oldValue else { return }; line.withLock { asleep = rests }; if !rests { changed() } } }
    /// From any thread.
    func changed() {
        let wait = line.withLock { () -> Double? in
            guard !asleep, !waits else { return nil }
            let left = slow > 0 ? painted + slow - CACurrentMediaTime() : 0
            if left > 0 { waits = true } else { painted = CACurrentMediaTime() }
            return max(0,left)
        }
        guard let wait else { return }
        if wait == 0 { FrameBeat.shared.ask(self) } else { DispatchQueue.global(qos:.userInteractive).asyncAfter(deadline:.now() + wait) { [weak self] in guard let self else { return }; line.withLock { self.waits = false }; changed() } }
    }
    /// Seconds between two pictures of a window that only stands at the side. Nothing gets lost, the last change is always painted.
    var pace = 0.0 { didSet { guard pace != oldValue else { return }; line.withLock { slow = pace }; if pace == 0 { changed() } } }

    func paint(_ frame:any MTLCommandBuffer) -> Bool {
        guard line.withLock({ !asleep }), let now = find(), let device = FrameBeat.device else { return true }
        if picture !== now {
            // The buffer holds on to the picture for as long as the chip may read it.
            pixels = device.makeBuffer(bytesNoCopy:now.pixels,length:now.room,options:.storageModeShared) { _,_ in _ = now }
            picture = now
        }
        guard let pixels else { return true }
        let size = CGSize(width:now.width,height:now.height)
        if metal.drawableSize != size { metal.drawableSize = size }
        guard let target = metal.nextDrawable(), target.texture.width == now.width, target.texture.height == now.height, let copy = frame.makeBlitCommandEncoder() else { return false }
        now.lend()
        copy.copy(from:pixels,sourceOffset:0,sourceBytesPerRow:now.stride,sourceBytesPerImage:now.stride * now.height,sourceSize:MTLSize(width:now.width,height:now.height,depth:1),to:target.texture,destinationSlice:0,destinationLevel:0,destinationOrigin:MTLOrigin(x:0,y:0,z:0))
        copy.endEncoding()
        frame.addCompletedHandler { _ in now.giveBack() }
        frame.present(target)
        if size != last { last = size; DispatchQueue.main.async { [weak self] in self?.shown?(size) } }
        return true
    }
}
