import Metal
import MetalPerformanceShaders
import UIKit

/// Draws the screen of a computer. Only the parts that changed are copied to the graphics chip, a frame is only made when
/// something moved, and a screen that rests costs nothing.
final class ScreenCanvas:UIView,FramePainter,@unchecked Sendable {
    override class var layerClass:AnyClass { CAMetalLayer.self }
    /// Kept apart from the view, because the beat runs on a thread of its own.
    private var metal:CAMetalLayer!
    private let id = UUID()
    private var texture:MTLTexture?, dirty = ScreenDamage()
    private let line = NSLock()
    private var asleep = false
    private(set) var screen:(any ComputerScreen)?
    var resized:(()->Void)?, copied:((String)->Void)?
    /// Something was typed. The little piece of the picture that changes right after it is where the letters go, in every kind of desktop.
    func typed() { line.withLock { listens = Date().timeIntervalSinceReferenceDate + 0.4 } }
    var wrote:((CGRect)->Void)?
    private var listens = 0.0
    private func heard(_ area:CGRect) {
        guard area.width <= 260, area.height <= 90, line.withLock({ listens }) > Date().timeIntervalSinceReferenceDate else { return }
        DispatchQueue.main.async { [weak self] in self?.wrote?(area) }
    }
    /// Nobody can see it. What happens meanwhile is drawn once, when it comes back.
    var rests = false { didSet { line.withLock { asleep = rests }; if oldValue, !rests, screen != nil { changed(.infinite) } } }
    /// The width in pixels it is shown at, 0 for all of them. A small window does not need a large picture.
    private var wanted = 0
    private static let scaler = FrameBeat.device.flatMap { MPSSupportsMTLDevice($0) ? MPSImageBilinearScale(device:$0) : nil }
    func fit(_ points:CGFloat) {
        guard let screen, Self.scaler != nil else { return }
        let pixels = points * traitCollection.displayScale, next = pixels < screen.size.width * 0.8 ? Int(pixels.rounded(.up)) : 0
        guard line.withLock({ () -> Bool in defer { wanted = next }; return wanted != next }) else { return }
        changed(.infinite)
    }

    init() {
        super.init(frame:.zero)
        metal = layer as? CAMetalLayer
        metal.device = FrameBeat.device
        metal.pixelFormat = .bgra8Unorm
        metal.framebufferOnly = false
        metal.isOpaque = true
        metal.maximumDrawableCount = 2
        metal.minificationFilter = .linear
        isUserInteractionEnabled = false
        backgroundColor = .black
    }
    required init?(coder:NSCoder) { fatalError() }
    deinit { screen?.news.hear(id,nil) }

    func show(_ next:(any ComputerScreen)?) {
        guard next !== screen else { return }
        screen?.news.hear(id,nil)
        screen = next
        guard let next else { return }
        next.news.hear(id) { [weak self] event in
            switch event {
            case .drew(let area): self?.changed(area); self?.heard(area)
            case .sized: self?.changed(.infinite); DispatchQueue.main.async { self?.resized?() }
            case .copied(let text): DispatchQueue.main.async { self?.copied?(text) }
            default: break
            }
        }
        changed(.infinite)
        resized?()
    }
    /// Asleep it only keeps in mind what changed.
    private func changed(_ area:CGRect) { if line.withLock({ dirty.add(area); return !asleep }) { FrameBeat.shared.ask(self) } }
    func paint(_ frame:any MTLCommandBuffer) -> Bool {
        guard let damage = line.withLock({ () -> ScreenDamage? in if asleep { return nil }; defer { dirty = ScreenDamage() }; return dirty }), !damage.isEmpty, let screen, let device = FrameBeat.device else { return true }
        let size = screen.size
        guard size.width >= 1, size.height >= 1 else { return true }
        func later(_ what:ScreenDamage) -> Bool { line.withLock { dirty.add(what) }; return false }
        var whole = false
        if texture == nil || texture!.width != Int(size.width) || texture!.height != Int(size.height) {
            let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:Int(size.width),height:Int(size.height),mipmapped:false)
            shape.usage = .shaderRead
            texture = device.makeTexture(descriptor:shape)
            whole = true
        }
        guard let texture else { return true }
        let narrow = line.withLock { wanted }, share = narrow > 0 && narrow < texture.width ? Double(narrow) / Double(texture.width) : 1
        let shown = CGSize(width:(Double(texture.width) * share).rounded(),height:max(1,(Double(texture.height) * share).rounded()))
        if metal.drawableSize != shown { metal.drawableSize = shown }
        guard let target = metal.nextDrawable() else { return later(whole ? .all : damage) }
        let fits = screen.look { pixels,width,height,stride -> Bool in
            guard width == texture.width, height == texture.height else { return false }
            for part in (whole ? .all : damage).inside(size) {
                let x = Int(part.minX), y = Int(part.minY), wide = Int(part.width), high = Int(part.height)
                texture.replace(region:MTLRegionMake2D(x,y,wide,high),mipmapLevel:0,withBytes:pixels + y * stride + x * 4,bytesPerRow:stride)
                FrameBeat.shared.copied(wide * high * 4)
            }
            return true
        }
        // It has another size by now. The news of that is on its way and draws everything.
        guard fits == true else { self.texture = nil; return true }
        if target.texture.width == texture.width, target.texture.height == texture.height {
            guard let copy = frame.makeBlitCommandEncoder() else { return later(damage) }
            copy.copy(from:texture,to:target.texture)
            copy.endEncoding()
        } else if let scaler = Self.scaler { scaler.encode(commandBuffer:frame,sourceTexture:texture,destinationTexture:target.texture) } else { return true }
        frame.present(target)
        return true
    }
}
