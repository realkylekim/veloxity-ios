import UIKit
import MetalKit

/// Fragments share one cropped image. Limit the visible area and layer count even
/// if the selected reply spans many screens. The image never leaves the view.
enum MessageDust {
    /// Keep a one-frame replica until the GPU actually presents the first drawable.
    /// The table can commit its new data synchronously without showing it early.
    @MainActor final class Handoff {
        private let still:UIImageView
        var onPresent:(()->Void)?
        init(_ image:UIImage, frame:CGRect, host:UIView) {
            still = UIImageView(image:image)
            still.frame = frame
            still.isAccessibilityElement = false
            host.addSubview(still)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.24) { [self] in present() }
        }
        func present() {
            still.removeFromSuperview()
            onPresent?()
            onPresent = nil
        }
    }

    @MainActor static func scatter(_ column:UIView, in table:UITableView) -> Handoff? {
        guard !UIAccessibility.isReduceMotionEnabled, column.window != nil else { return nil }
        let visible = table.bounds.inset(by:table.adjustedContentInset)
        let frame = column.convert(column.bounds.insetBy(dx:-6,dy:0),to:table).intersection(visible).integral
        guard !frame.isEmpty, frame.width.isFinite, frame.height.isFinite else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(2,table.traitCollection.displayScale)
        let offset = column.convert(CGPoint.zero,to:table)
        let image = UIGraphicsImageRenderer(size:frame.size,format:format).image { renderer in
            renderer.cgContext.translateBy(x:offset.x-frame.minX,y:offset.y-frame.minY)
            column.layer.render(in:renderer.cgContext)
        }
        if let host = table.superview, let dust = GrainView(image:image,frame:table.convert(frame,to:host)) {
            host.addSubview(dust)
            let handoff = Handoff(image,frame:table.convert(frame,to:host),host:host)
            dust.handoff = handoff
            dust.play()
            return handoff
        }
        let cloud = CALayer()
        cloud.frame = frame
        let pitch = max(4,ceil(sqrt(frame.width*frame.height/540)))
        let start = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        table.layer.addSublayer(cloud)
        for y in stride(from:CGFloat.zero,to:frame.height,by:pitch) {
            for x in stride(from:CGFloat.zero,to:frame.width,by:pitch) {
                let grain = CALayer()
                let w = min(pitch,frame.width-x), h = min(pitch,frame.height-y)
                grain.frame = CGRect(x:x,y:y,width:w,height:h)
                grain.contents = image.cgImage
                grain.contentsRect = CGRect(x:x/frame.width,y:y/frame.height,width:w/frame.width,height:h/frame.height)
                grain.opacity = 0
                cloud.addSublayer(grain)
                let offset = CGFloat.random(in:-16...38)
                let drift = CABasicAnimation(keyPath:"position")
                drift.fromValue = grain.position
                drift.toValue = CGPoint(x:grain.position.x+offset+18,y:grain.position.y-CGFloat.random(in:14...89))
                let shrink = CABasicAnimation(keyPath:"transform")
                shrink.fromValue = CATransform3DIdentity
                shrink.toValue = CATransform3DRotate(CATransform3DMakeScale(0.15,0.15,1),offset/9,0,0,1)
                let fade = CABasicAnimation(keyPath:"opacity")
                fade.fromValue = 1
                fade.toValue = 0
                let group = CAAnimationGroup()
                group.animations = [drift,shrink,fade]
                group.duration = Double.random(in:0.27...0.5)
                group.beginTime = start + x/frame.width*0.17 + Double.random(in:0...0.09)
                group.fillMode = .backwards
                group.timingFunction = CAMediaTimingFunction(name:.easeOut)
                grain.add(group,forKey:"evaporate")
            }
        }
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline:.now()+0.8) { cloud.removeFromSuperlayer() }
        return nil
    }
}

/// One draw call per frame. No particle buffers or persistent message textures.
private final class GrainView:MTKView {
    private struct Pipeline {
        let device:MTLDevice
        let queue:MTLCommandQueue
        let state:MTLRenderPipelineState
        init?() {
            guard let device = MTLCreateSystemDefaultDevice(),let queue = device.makeCommandQueue(),
                  let library = device.makeDefaultLibrary() else { return nil }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name:"chatGrainVertex")
            descriptor.fragmentFunction = library.makeFunction(name:"chatGrainFragment")
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            guard let pipeline = try? device.makeRenderPipelineState(descriptor:descriptor) else { return nil }
            self.device = device
            self.queue = queue
            self.state = pipeline
        }
    }
    private static let pipeline = Pipeline()
    private let texture:MTLTexture
    private var start:CFTimeInterval?
    private var geometry:SIMD4<Float>
    private let pitch:Float
    private let count:Int

    init?(image:UIImage,frame:CGRect) {
        guard let pipeline = Self.pipeline,let pixels = image.cgImage,
              let photo = try? MTKTextureLoader(device:pipeline.device).newTexture(cgImage:pixels,options:[.SRGB:false]) else { return nil }
        texture = photo
        geometry = SIMD4(Float(frame.width),Float(frame.height),112,112)
        pitch = max(0.78,sqrt(geometry.x*geometry.y/140000))
        count = Int(ceil(geometry.x/pitch)*ceil(geometry.y/pitch))
        super.init(frame:frame.insetBy(dx:-112,dy:-112),device:pipeline.device)
        isOpaque = false
        backgroundColor = .clear
        clearColor = MTLClearColorMake(0,0,0,0)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        isPaused = true
    }
    weak var handoff:MessageDust.Handoff?
    private var link:CADisplayLink?
    func play() {
        let display = CADisplayLink(target:self,selector:#selector(tick))
        display.preferredFramesPerSecond = 60
        display.add(to:.main,forMode:.common)
        link = display
        draw()
        DispatchQueue.main.asyncAfter(deadline:.now()+1.65) { [weak self] in
            self?.link?.invalidate()
            self?.removeFromSuperview()
        }
    }
    required init(coder:NSCoder) { fatalError() }

    @objc private func tick() {
        guard window != nil else { link?.invalidate(); return }
        draw()
    }

    override func draw(_ rect:CGRect) {
        guard let pipeline = Self.pipeline,let pass = currentRenderPassDescriptor,let drawable = currentDrawable,
              let buffer = pipeline.queue.makeCommandBuffer(),let encoder = buffer.makeRenderCommandEncoder(descriptor:pass) else { return }
        let now = CACurrentMediaTime()
        if start == nil {
            start = now
            // Simulator's MTLDrawable omits the presentation callback.
            #if targetEnvironment(simulator)
            buffer.addCompletedHandler { [weak handoff] _ in
                Task { @MainActor in handoff?.present() }
            }
            #else
            drawable.addPresentedHandler { [weak handoff] _ in
                Task { @MainActor in handoff?.present() }
            }
            #endif
        }
        var time = SIMD4(Float(now-(start ?? now)),pitch,Float(drawableSize.width/bounds.width),0)
        encoder.setRenderPipelineState(pipeline.state)
        encoder.setVertexTexture(texture,index:0)
        encoder.setVertexBytes(&geometry,length:16,index:0)
        encoder.setVertexBytes(&time,length:16,index:1)
        encoder.drawPrimitives(type:.point,vertexStart:0,vertexCount:count)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}
