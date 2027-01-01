import CoreImage
import Metal
import MetalKit
import SwiftUI
import UIKit

private struct TMChamberUniforms {
    var resolution: SIMD2<Float>
    var progress: Float
    var velocity: Float
    var vanishingPoint: SIMD2<Float>
    var parallax: SIMD2<Float>
    var accentColor: SIMD4<Float>
    var isDark: Float
    var motionAllowed: Float
    var pad: SIMD2<Float> = .zero
}

private struct TMBokehUniforms {
    var texelSize: SIMD2<Float>
    var blurRadiusPx: Float
    var highlightBoost: Float
}

/// GPU-backed Metal vanishing-point spatial light field rendered behind stacked Liquid Glass windows.
///
/// Uses on-demand redraws (`enableSetNeedsDisplay = true`, `isPaused = true`) driven by
/// `TimeMachineNavigationState` so idle views consume 0 GPU frames while drags run at full ProMotion speed.
final class TimeMachineMetalBackdropView: UIView, MTKViewDelegate {
    private var mtkView: MTKView?
    private var commandQueue: MTLCommandQueue?
    private var pipelineState: MTLRenderPipelineState?
    private let fallbackGradient = CAGradientLayer()

    private var currentProgress: Double = 0
    private var currentVelocity: Double = 0
    private var currentParallax: CGPoint = .zero
    private var accentColor: UIColor = TideTheme.controlAccent.color
    private var vanishingPoint: CGPoint = CGPoint(x: 0.46, y: 0.13)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        setupRenderer()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.refreshRenderState()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        mtkView?.frame = bounds
        fallbackGradient.frame = bounds
        mtkView?.setNeedsDisplay()
    }

    func configure(accent: UIColor, vanishingPoint: CGPoint) {
        self.accentColor = accent
        self.vanishingPoint = vanishingPoint
        refreshRenderState()
    }

    func updateCameraState(progress: Double, velocity: Double, parallax: CGPoint) {
        if abs(currentProgress - progress) < 0.0005,
           abs(currentVelocity - velocity) < 0.02,
           abs(currentParallax.x - parallax.x) < 0.001,
           abs(currentParallax.y - parallax.y) < 0.001 {
            return
        }
        currentProgress = progress
        currentVelocity = velocity
        currentParallax = parallax
        mtkView?.setNeedsDisplay()
    }

    private func setupRenderer() {
        fallbackGradient.colors = fallbackColors()
        fallbackGradient.startPoint = CGPoint(x: 0.5, y: 0.0)
        fallbackGradient.endPoint = CGPoint(x: 0.5, y: 1.0)
        layer.addSublayer(fallbackGradient)

        guard let device = MTLCreateSystemDefaultDevice(),
              let library = device.makeDefaultLibrary(),
              let vertexFn = library.makeFunction(name: "tmFullScreenVertex"),
              let fragmentFn = library.makeFunction(name: "tmChamberFragment"),
              let queue = device.makeCommandQueue()
        else {
            return
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFn
        descriptor.fragmentFunction = fragmentFn
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm

        guard let pso = try? device.makeRenderPipelineState(descriptor: descriptor) else {
            return
        }

        let view = MTKView(frame: bounds, device: device)
        view.colorPixelFormat = .bgra8Unorm
        view.isOpaque = true
        view.framebufferOnly = true
        view.enableSetNeedsDisplay = true
        view.isPaused = true
        view.preferredFramesPerSecond = 120
        view.delegate = self
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(view)

        mtkView = view
        commandQueue = queue
        pipelineState = pso
        fallbackGradient.isHidden = true
    }

    private func refreshRenderState() {
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        mtkView?.isHidden = reduceTransparency
        fallbackGradient.isHidden = !reduceTransparency && mtkView != nil
        fallbackGradient.colors = fallbackColors()
        mtkView?.setNeedsDisplay()
    }

    private func fallbackColors() -> [CGColor] {
        let isDark = traitCollection.userInterfaceStyle == .dark
        return isDark
            ? [UIColor(red: 0.06, green: 0.07, blue: 0.09, alpha: 1).cgColor,
               UIColor(red: 0.03, green: 0.035, blue: 0.045, alpha: 1).cgColor]
            : [UIColor(red: 0.89, green: 0.91, blue: 0.94, alpha: 1).cgColor,
               UIColor(red: 0.95, green: 0.96, blue: 0.98, alpha: 1).cgColor]
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        view.setNeedsDisplay()
    }

    func draw(in view: MTKView) {
        guard !view.isHidden,
              let pipelineState,
              let commandQueue,
              let renderPass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass)
        else {
            return
        }

        let resolvedAccent = accentColor.resolvedColor(with: traitCollection)
        var r: CGFloat = 0.25, g: CGFloat = 0.56, b: CGFloat = 0.95, a: CGFloat = 1
        resolvedAccent.getRed(&r, green: &g, blue: &b, alpha: &a)

        var uniforms = TMChamberUniforms(
            resolution: SIMD2<Float>(Float(max(view.drawableSize.width, 1)), Float(max(view.drawableSize.height, 1))),
            progress: Float(currentProgress),
            velocity: Float(currentVelocity),
            vanishingPoint: SIMD2<Float>(Float(vanishingPoint.x), Float(vanishingPoint.y)),
            parallax: SIMD2<Float>(Float(currentParallax.x), Float(currentParallax.y)),
            accentColor: SIMD4<Float>(Float(r), Float(g), Float(b), 1.0),
            isDark: traitCollection.userInterfaceStyle == .dark ? 1.0 : 0.0,
            motionAllowed: UIAccessibility.isReduceMotionEnabled ? 0.0 : 1.0
        )

        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<TMChamberUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

/// Weak reference bridge allowing 120Hz `CADisplayLink` ticks to drive Metal without SwiftUI body churn.
@MainActor
final class TimeMachineMetalBackdropProxy {
    weak var view: TimeMachineMetalBackdropView?

    func update(progress: Double, velocity: Double) {
        view?.updateCameraState(progress: progress, velocity: velocity, parallax: .zero)
    }
}

/// SwiftUI bridge syncing the Metal backdrop to continuous Time Machine camera state.
struct TimeMachineMetalBackdropRepresentable: UIViewRepresentable {
    var proxy: TimeMachineMetalBackdropProxy
    var accentColor: UIColor
    var progress: Double
    var velocity: Double
    var vanishingPoint: CGPoint

    func makeUIView(context: Context) -> TimeMachineMetalBackdropView {
        let view = TimeMachineMetalBackdropView()
        proxy.view = view
        view.configure(accent: accentColor, vanishingPoint: vanishingPoint)
        view.updateCameraState(progress: progress, velocity: velocity, parallax: .zero)
        return view
    }

    func updateUIView(_ uiView: TimeMachineMetalBackdropView, context: Context) {
        proxy.view = uiView
        uiView.configure(accent: accentColor, vanishingPoint: vanishingPoint)
        uiView.updateCameraState(progress: progress, velocity: velocity, parallax: .zero)
    }
}

/// GPU Circle-of-Confusion optical bokeh generator (`tmOpticalBokehFragment`) for card-local Rack Focus.
///
/// Pre-renders bounded aperture-defocus textures strictly inside each window's coordinate space
/// so Rack Focus continuously transitions between crisp foreground and optical bokeh without crossing
/// occlusion boundaries or forcing 120Hz full-screen offscreen passes.
@MainActor
final class TimeMachineOpticalDefocusEngine {
    static let shared = TimeMachineOpticalDefocusEngine()

    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let bokehPipeline: MTLRenderPipelineState?
    private let ciContext: CIContext

    private init() {
        let dev = MTLCreateSystemDefaultDevice()
        self.device = dev
        self.commandQueue = dev?.makeCommandQueue()
        if let dev {
            self.ciContext = CIContext(mtlDevice: dev, options: [.useSoftwareRenderer: false])
            if let library = dev.makeDefaultLibrary(),
               let vertexFn = library.makeFunction(name: "tmFullScreenVertex"),
               let fragFn = library.makeFunction(name: "tmOpticalBokehFragment") {
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = vertexFn
                desc.fragmentFunction = fragFn
                desc.colorAttachments[0].pixelFormat = .bgra8Unorm
                self.bokehPipeline = try? dev.makeRenderPipelineState(descriptor: desc)
            } else {
                self.bokehPipeline = nil
            }
        } else {
            self.ciContext = CIContext()
            self.bokehPipeline = nil
        }
    }

    func purgeCaches() {
        ciContext.clearCaches()
    }

    /// Generates a full-Retina-resolution optical Vogel-spiral bokeh texture from a crisp card raster.
    func renderOpticalBokeh(from sourceImage: UIImage, radiusPoints: CGFloat, highlightBoost: CGFloat = 0.22) -> UIImage? {
        guard let cgImage = sourceImage.cgImage, radiusPoints > 0.35 else { return sourceImage }
        let scale = sourceImage.scale
        let pixelRadius = Float(radiusPoints * scale)

        if let gpuImage = renderWithMetalBokeh(
            cgImage: cgImage,
            scale: scale,
            radiusPixels: pixelRadius,
            highlightBoost: Float(highlightBoost)
        ) {
            return gpuImage
        }

        let ciInput = CIImage(cgImage: cgImage)
        guard let filter = CIFilter(name: "CIBokehBlur") else { return nil }
        filter.setValue(ciInput, forKey: kCIInputImageKey)
        filter.setValue(radiusPoints * scale, forKey: kCIInputRadiusKey)
        filter.setValue(0.20, forKey: "inputRingAmount")
        filter.setValue(0.35, forKey: "inputSoftness")
        guard let output = filter.outputImage?.cropped(to: ciInput.extent),
              let outCG = ciContext.createCGImage(output, from: ciInput.extent)
        else {
            return nil
        }
        return UIImage(cgImage: outCG, scale: scale, orientation: .up)
    }

    private func renderWithMetalBokeh(
        cgImage: CGImage,
        scale: CGFloat,
        radiusPixels: Float,
        highlightBoost: Float
    ) -> UIImage? {
        guard let device, let commandQueue, let bokehPipeline else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 4, height > 4 else { return nil }

        // Dynamically scale offscreen render target under memory pressure while staying native Retina when normal.
        let renderScale = MemoryGovernor.shared.recommendedRenderScale()
        let outW = max(8, Int((CGFloat(width) * renderScale).rounded()))
        let outH = max(8, Int((CGFloat(height) * renderScale).rounded()))

        guard let sourceTex = makeTexture(from: cgImage, device: device) else { return nil }

        let dstDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: outW,
            height: outH,
            mipmapped: false
        )
        dstDesc.usage = [.renderTarget, .shaderRead]
        dstDesc.storageMode = .shared
        guard let dstTex = device.makeTexture(descriptor: dstDesc) else { return nil }

        let passDesc = MTLRenderPassDescriptor()
        passDesc.colorAttachments[0].texture = dstTex
        passDesc.colorAttachments[0].loadAction = .clear
        passDesc.colorAttachments[0].storeAction = .store
        passDesc.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let cmdBuf = commandQueue.makeCommandBuffer(),
              let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDesc)
        else {
            return nil
        }

        var uniforms = TMBokehUniforms(
            texelSize: SIMD2<Float>(1.0 / Float(width), 1.0 / Float(height)),
            blurRadiusPx: radiusPixels,
            highlightBoost: highlightBoost
        )

        encoder.setRenderPipelineState(bokehPipeline)
        encoder.setFragmentTexture(sourceTex, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<TMBokehUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()

        return makeUIImage(from: dstTex, scale: scale)
    }

    private func makeTexture(from cgImage: CGImage, device: MTLDevice) -> MTLTexture? {
        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = width * 4
        var raw = Data(count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        let drew = raw.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return nil }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        raw.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                tex.replace(
                    region: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: bytesPerRow
                )
            }
        }
        return tex
    }

    private func makeUIImage(from texture: MTLTexture, scale: CGFloat) -> UIImage? {
        let width = texture.width
        let height = texture.height
        let bytesPerRow = width * 4
        var bytes = Data(count: bytesPerRow * height)
        bytes.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress {
                texture.getBytes(
                    base,
                    bytesPerRow: bytesPerRow,
                    from: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0
                )
            }
        }
        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        guard let cgImage = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else {
            return nil
        }
        return UIImage(cgImage: cgImage, scale: max(scale, 0.5), orientation: .up)
    }
}
