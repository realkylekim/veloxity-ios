import MetalKit
import UIKit

/// A short-lived, in-memory sample of the ordinary page. Nothing from the
/// private conversation is rendered into the texture. Never cache this view.
final class PrismEdge: UIView {
    override class var layerClass:AnyClass { CAMetalLayer.self }
    private static let device = MTLCreateSystemDefaultDevice()
    private static let pipeline:MTLRenderPipelineState? = {
        guard let device,let library = device.makeDefaultLibrary() else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name:"prismVertex")
        descriptor.fragmentFunction = library.makeFunction(name:"prismEdge")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        return try? device.makeRenderPipelineState(descriptor:descriptor)
    }()
    private let queue:MTLCommandQueue
    private let scene:MTLTexture
    private let sceneSize:CGSize
    private var link:CADisplayLink?
    private var crest:((Double)->CGFloat)?
    private var rise:CGFloat = 0
    private var epoch:CFTimeInterval = 0
    private var length:TimeInterval = 0
    init?(sampling host:UIView) {
        guard !host.bounds.isEmpty,!UIAccessibility.isReduceMotionEnabled,!UIAccessibility.isReduceTransparencyEnabled,
              Self.pipeline != nil,let device = Self.device,let queue = device.makeCommandQueue() else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = min(2,1560/max(host.bounds.width,host.bounds.height))
        let image = UIGraphicsImageRenderer(bounds:host.bounds,format:format).image { context in
            host.layer.render(in:context.cgContext)
        }
        guard let cgImage = image.cgImage,let texture = try? MTKTextureLoader(device:device).newTexture(cgImage:cgImage,options:[.SRGB:false]) else { return nil }
        self.queue = queue
        scene = texture
        sceneSize = host.bounds.size
        super.init(frame:host.bounds)
        isUserInteractionEnabled = false
        isOpaque = false
        let surface = layer as! CAMetalLayer
        surface.device = device
        surface.pixelFormat = .bgra8Unorm
        surface.allowsNextDrawableTimeout = true
    }
    required init?(coder:NSCoder) { fatalError() }
    func start(duration:TimeInterval,rise:CGFloat,curve:@escaping(Double)->CGFloat) {
        // Move this narrow drawable with the same Core Animation transaction
        // as the mask. A late Metal frame can only delay the sampled scene,
        // never draw a second crest behind the leading edge.
        layer.anchorPoint = CGPoint(x:0.5,y:0)
        bounds.size.height = rise+60
        let pixelHeight = ceil(bounds.height*CGFloat(scene.height)/sceneSize.height)
        (layer as! CAMetalLayer).drawableSize = CGSize(width:CGFloat(scene.width),height:pixelHeight)
        self.rise = rise
        self.crest = curve
        length = duration
        epoch = CACurrentMediaTime()
        let link = CADisplayLink(target:self,selector:#selector(drawEdge))
        self.link = link
        link.add(to:.main,forMode:.common)
    }
    func finish() {
        link?.invalidate()
        link = nil
        removeFromSuperview()
    }
    @objc private func drawEdge(_ link:CADisplayLink) {
        let t = (link.targetTimestamp - epoch) / length
        guard t < 1,window != nil,let crest else { finish(); return }
        let y = crest(max(0,t))
        guard y > -rise-40,y < sceneSize.height+20 else { isHidden = true; return }
        isHidden = false
        let surface = layer as! CAMetalLayer
        guard let pipeline = Self.pipeline,let command = queue.makeCommandBuffer(),let drawable = surface.nextDrawable() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor:pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        var lens = SIMD4(Float(sceneSize.width),Float(sceneSize.height),Float(y),Float(rise))
        var scale = SIMD2(Float(bounds.width)/Float(drawable.texture.width),Float(bounds.height)/Float(drawable.texture.height))
        encoder.setFragmentBytes(&lens,length:MemoryLayout.size(ofValue:lens),index:0)
        encoder.setFragmentBytes(&scale,length:MemoryLayout.size(ofValue:scale),index:1)
        encoder.setFragmentTexture(scene,index:0)
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
    }
}
