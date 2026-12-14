import Vision
import CoreML
import MetalKit

struct DepthEdit: Equatable {
    enum Mode: Int { case flat, layers, cloud }
    var mode: Mode = .flat
    var palette = 2
    var custom = SIMD3<Float>(0.85, 0.35, 0.80)
    var strength: Float = 0.4, farBright = true, overlay: Float = 0
    var brightness: Float = 0, contrast: Float = 1, grain: Float = 0.04
    var gradient: Float = 0, angle: Float = 0, offset: Float = 0
    var wave: Float = 0, frequency: Float = 8, phase: Float = 0
    var dots: Float = 0, spacing: Float = 60, radius: Float = 0.4
    var cropRatio: Float = 0, zoom: Float = 1, centerX: Float = 0.5, centerY: Float = 0.5
    var yaw: Float = -0.55, pitch: Float = -0.23, scale: Float = 0.66
    var relief: Float = 1, layers: Float = 6, pointSize: Float = 1.05

    var colors: [SIMD3<Float>] {
        switch palette {
        case 1: return [[0.05,0,0],[0.94,0.30,0.04],[1,0.89,0.68]]
        case 2: return [[0.005,0.015,0.07],[0.08,0.32,0.61],[0.90,0.99,1]]
        case 3: return [[0.08,0.02,0.34],[0.06,0.66,0.69],[1,0.95,0.50]]
        case 4: return [[0.00,0.025,0.018],[0.01,0.43,0.23],[0.87,1,0.74]]
        case 5: return [custom * 0.08,custom,custom * 0.35 + SIMD3(repeating: 0.65)]
        default: return [.zero,SIMD3(repeating: 0.5),SIMD3(repeating: 1)]
        }
    }
}

/// All inference, rendering, and readback run on the editor's serial work queue.
/// The prediction is normalized once and reused even when the photo is reframed.
final class DepthRenderer {
    enum Failure: Error { case photo, model, rendering }
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let photo: MTLTexture
    private let depth: MTLTexture
    private let surface, cloud: MTLRenderPipelineState
    private let zTest: MTLDepthStencilState

    init(_ image: CGImage) throws {
        guard let gpu = MTLCreateSystemDefaultDevice(), let commands = gpu.makeCommandQueue() else {
            throw Failure.rendering
        }
        device = gpu
        queue = commands
        photo = try MTKTextureLoader(device: gpu).newTexture(cgImage: image, options: [.SRGB: false])
        depth = try Self.estimate(image, gpu)
        let library = try gpu.makeLibrary(source: Self.shader, options: nil)
        func pipeline(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.colorAttachments[0].pixelFormat = .rgba8Unorm
            desc.vertexFunction = library.makeFunction(name: vertex)
            desc.fragmentFunction = library.makeFunction(name: fragment)
            if vertex == "points" { desc.depthAttachmentPixelFormat = .depth32Float }
            return try gpu.makeRenderPipelineState(descriptor: desc)
        }
        surface = try pipeline("depthQuad", "flatColor")
        cloud = try pipeline("points", "dotColor")
        let z = MTLDepthStencilDescriptor()
        z.depthCompareFunction = .lessEqual
        z.isDepthWriteEnabled = true
        guard let test = gpu.makeDepthStencilState(descriptor: z) else { throw Failure.rendering }
        zTest = test
    }

    private static func estimate(_ image: CGImage, _ gpu: MTLDevice) throws -> MTLTexture {
        guard let url = Bundle.main.url(forResource: "DepthAnythingV2SmallF16P6", withExtension: "mlmodelc") else {
            throw Failure.model
        }
        let config = MLModelConfiguration()
        #if targetEnvironment(simulator)
        config.computeUnits = .cpuOnly
        #endif
        let model = try MLModel(contentsOf: url, configuration: config)
        guard let input = model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint else { throw Failure.model }
        let value = try MLFeatureValue(cgImage: image, constraint: input, options: [
            .cropAndScale: VNImageCropAndScaleOption.scaleFill.rawValue
        ])
        let prediction = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image":value]))
        guard let map = prediction.featureValue(for: "depth")?.imageBufferValue,
              CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_OneComponent16Half,
              CVPixelBufferLockBaseAddress(map, .readOnly) == kCVReturnSuccess else { throw Failure.model }
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(map) else { throw Failure.model }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
        let stride = CVPixelBufferGetBytesPerRow(map)
        var samples = [Float](repeating: 0, count: w*h)
        var lo = Float.infinity, hi = -Float.infinity
        for row in 0..<h {
            let src = base.advanced(by: row * stride).assumingMemoryBound(to: Float16.self)
            for col in 0..<w {
                let sample = Float(src[col])
                guard sample.isFinite else { throw Failure.model }
                samples[row*w+col] = sample
                lo = min(lo, sample)
                hi = max(hi, sample)
            }
        }
        let span = max(hi-lo, 1e-6)
        for i in samples.indices { samples[i] = (samples[i]-lo) / span }
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: w, height: h, mipmapped: false)
        spec.storageMode = .shared
        guard let texture = gpu.makeTexture(descriptor: spec) else { throw Failure.rendering }
        texture.replace(region: MTLRegionMake2D(0,0,w,h), mipmapLevel: 0, withBytes: samples, bytesPerRow: w*4)
        return texture
    }

    func render(_ edit: DepthEdit, maxEdge: Int) throws -> CGImage {
        let governedMaxEdge = MemoryGovernor.shared.recommendedMaxRenderEdge(requested: maxEdge)
        let sourceRatio = Float(photo.width) / Float(photo.height)
        let ratio = edit.cropRatio > 0 ? edit.cropRatio : sourceRatio
        let cropW = min(1,ratio/sourceRatio) / edit.zoom
        let cropH = min(1,sourceRatio/ratio) / edit.zoom
        let factor = min(Float(governedMaxEdge),max(Float(photo.width)*cropW,Float(photo.height)*cropH))
        let w = max(1,Int((factor * min(1,ratio)).rounded()))
        let h = max(1,Int((factor * min(1,1/ratio)).rounded()))
        let spatial = edit.mode != .flat
        let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
        spec.usage = .renderTarget
        spec.storageMode = .shared
        guard let output = device.makeTexture(descriptor: spec), let commands = queue.makeCommandBuffer() else {
            throw Failure.rendering
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0.052,0.05,0.06,1)
        pass.colorAttachments[0].storeAction = .store
        if spatial {
            spec.pixelFormat = .depth32Float
            spec.storageMode = .private
            guard let z = device.makeTexture(descriptor: spec) else { throw Failure.rendering }
            pass.depthAttachment.texture = z
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.storeAction = .dontCare
        }
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { throw Failure.rendering }
        let step = max(1,Float(max(w,h)) / (edit.mode == .layers ? 820 : 495))
        let cols = max(1,Int(Float(w)/step)), rows = max(1,Int(Float(h)/step))
        let colors = edit.colors
        let params: [SIMD4<Float>] = [
            [cropW,cropH,(1-cropW)*edit.centerX,(1-cropH)*edit.centerY],
            [edit.strength,edit.farBright ? 1 : 0,edit.overlay,edit.brightness],
            [edit.contrast,edit.grain,edit.gradient,edit.angle],
            [edit.offset,edit.wave,edit.frequency,edit.phase],
            [edit.dots,edit.spacing,edit.radius,ratio],
            [edit.yaw,edit.pitch,edit.scale,edit.relief],
            [Float(cols),Float(rows),step*edit.pointSize,edit.mode == .layers ? edit.layers : 0],
            SIMD4(colors[0],0),SIMD4(colors[1],0),SIMD4(colors[2],0)
        ]
        encoder.setRenderPipelineState(spatial ? cloud : surface)
        if spatial {
            encoder.setDepthStencilState(zTest)
            encoder.setVertexTexture(photo, index: 0)
            encoder.setVertexTexture(depth, index: 1)
            encoder.setVertexBytes(params, length: params.count * 16, index: 0)
        } else {
            encoder.setFragmentTexture(photo, index: 0)
            encoder.setFragmentTexture(depth, index: 1)
            encoder.setFragmentBytes(params, length: params.count * 16, index: 0)
        }
        encoder.drawPrimitives(type: spatial ? .point : .triangle, vertexStart: 0, vertexCount: spatial ? cols*rows : 3)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { throw Failure.rendering }
        var data = Data(count: w*h*4)
        data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            output.getBytes(bytes.baseAddress!, bytesPerRow: w*4, from: MTLRegionMake2D(0,0,w,h), mipmapLevel: 0)
        }
        guard let provider = CGDataProvider(data: data as CFData),
              let result = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w*4,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw Failure.rendering }
        return result
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Style {
        float4 crop, tint, tone, wave, dots, orbit, grid, low, mid, high;
    };
    struct Sample { float3 rgb; float depth; };
    Sample shade(float2 uv, constant Style& s, texture2d<float> photo, texture2d<float> depth) {
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 xy = (uv - 0.5) * float2(s.dots.w,1);
        float2 p = uv*s.crop.xy+s.crop.zw;
        float z = depth.sample(linearSampler,p,level(0)).r;
        p.x += 0.045*s.wave.y*sin(6.283185*(s.wave.z*xy.y+s.wave.w+z));
        z = depth.sample(linearSampler,p,level(0)).r;
        float3 original = photo.sample(linearSampler,p,level(0)).rgb;
        float v = mix(z,1-z,s.tint.y);
        v = saturate((v-0.5)*s.tone.x+0.5+s.tint.w+s.tone.z*(dot(xy,float2(sin(s.tone.w),-cos(s.tone.w)))+s.wave.x));
        float3 rgb = mix(s.low.rgb,s.mid.rgb,min(1.0,v*2));
        rgb = mix(rgb,s.high.rgb,max(0.0,v*2-1));
        rgb = mix(float3(v),rgb,s.tint.x);
        rgb = mix(rgb,original,s.tint.z);
        float dist = length(fract(xy*s.dots.y)-0.5);
        rgb *= 1.0-s.dots.x*smoothstep(s.dots.z-0.04,s.dots.z+0.04,dist);
        float noise = fract(52.982*fract(dot(p*1300,float2(0.06711,0.005837))));
        rgb += (noise-0.5)*s.tone.y;
        return {rgb,z};
    }
    struct Flat { float4 pos [[position]]; float2 uv; };
    vertex Flat depthQuad(uint i [[vertex_id]]) {
        float2 uv = float2((i<<1)&2,i&2);
        return {float4(uv*float2(2,-2)+float2(-1,1),0,1),uv};
    }
    fragment float4 flatColor(Flat in [[stage_in]], constant Style& s [[buffer(0)]],
                              texture2d<float> photo [[texture(0)]], texture2d<float> depth [[texture(1)]]) {
        return float4(shade(in.uv,s,photo,depth).rgb,1);
    }
    struct Point { float4 pos [[position]]; float size [[point_size]]; float3 color; };
    vertex Point points(uint i [[vertex_id]], constant Style& s [[buffer(0)]],
                        texture2d<float> photo [[texture(0)]], texture2d<float> depth [[texture(1)]]) {
        uint width = uint(s.grid.x);
        float2 uv = (float2(i%width,i/width)+0.5)/s.grid.xy;
        Sample sample = shade(uv,s,photo,depth);
        bool layers = s.grid.w > 0;
        float z = layers ? round(sample.depth*(s.grid.w-1))/(s.grid.w-1) : sample.depth;
        float aspect = s.dots.w;
        float2 plane = float2(min(1.0,aspect),min(1.0,1.0/aspect));
        float distance = (z-0.5)*s.orbit.w*(layers ? 1.1 : 1.8);
        float2 screen = (uv-0.5)*float2(2,-2)*plane*(layers ? 1.0 : (1-distance*0.22));
        float x = screen.x*cos(s.orbit.x) + distance*sin(s.orbit.x);
        float d = distance*cos(s.orbit.x) - screen.x*sin(s.orbit.x);
        float y = screen.y*cos(s.orbit.y) - d*sin(s.orbit.y);
        float front = d*cos(s.orbit.y)+screen.y*sin(s.orbit.y);
        float scale = s.orbit.z / (1-front*(layers ? 0.05 : 0.22));
        float size = s.grid.z*scale*(layers ? 2.0 : 1.0);
        return {float4(float2(x,y)*scale/plane,0.5-front*0.15,1),max(size,1.0),sample.rgb};
    }
    fragment float4 dotColor(Point in [[stage_in]]) { return float4(in.color,1); }
    """
}
