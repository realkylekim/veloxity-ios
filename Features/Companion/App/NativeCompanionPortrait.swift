@preconcurrency import MetalKit
import OSLog
import SwiftUI
import simd

/// The portrait and its shadow maps are rendered entirely by Metal. The app supplies
/// poses and speech cues; neither the shader nor the renderer receives conversation text.
struct NativeCompanionPortrait: UIViewRepresentable {
    @ObservedObject var companion: CompanionExperience
    let graphics: CompanionGraphics
    var previewing = false
    var previewOffset: CGSize = .zero
    var editing = false
    var controlsOpen = false
    var dockEdge: CGFloat = 1
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeCoordinator() -> NativePortraitRenderer { NativePortraitRenderer(companion, graphics: graphics) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame:.zero,device:MTLCreateSystemDefaultDevice())
        view.isOpaque = false; view.backgroundColor = .clear
        view.layer.isOpaque = false
        #if DEBUG
        view.framebufferOnly = !ProcessInfo.processInfo.arguments.contains("-companion-frame") && !context.coordinator.plates
            && !context.coordinator.recordTouches && !context.coordinator.recordArrival
        if context.coordinator.introPoster {
            view.framebufferOnly = false
            view.autoResizeDrawable = false
            view.drawableSize = CGSize(width: 1440, height: 3120)
        } else if context.coordinator.proof != nil || context.coordinator.bench != nil {
            view.framebufferOnly = false
            view.autoResizeDrawable = false
            view.drawableSize = CGSize(width: 648, height: 1408)
        }
        #endif
        let touch = context.coordinator.touch
        view.addGestureRecognizer(touch)
        companion.lens.surface = touch
        companion.touchEngine = touch.perception
        touch.perception.react = { [weak model = companion] action in model?.reactToContact(action) }
        companion.lens.install(on: view)
        view.clearColor = MTLClearColorMake(0.009,0.010,0.014,1)
        view.colorPixelFormat = .bgra8Unorm; view.depthStencilPixelFormat = .invalid
        view.sampleCount = 1
        view.preferredFramesPerSecond = 60
        context.coordinator.start(view)
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        let touch = context.coordinator.touch
        let enabled = !editing && !controlsOpen && !companion.floating && !companion.choosingCharacter && !UIAccessibility.isVoiceOverRunning
        if touch.isEnabled != enabled {
            if !enabled { touch.cancelAll() }
            touch.isEnabled = enabled
        }
        context.coordinator.reduced = reduceMotion
        companion.lens.reduced = reduceMotion
        companion.bond.reduced = reduceMotion
        companion.lens.editing = editing
        context.coordinator.dockTarget = Float(dockEdge)
        context.coordinator.previewTarget = previewing ? (direction == .rightToLeft ? 0.4 : -0.4) : Float(previewOffset.width) * 2
        companion.bond.sideBySide = previewOffset.width != 0
        context.coordinator.verticalTarget = Float(previewOffset.height) * 2
        context.coordinator.choosing = companion.choosingCharacter
        context.coordinator.phase = companion.phase
    }

    static func dismantleUIView(_ view: MTKView, coordinator: NativePortraitRenderer) {
        coordinator.stopLoading()
        coordinator.touch.cancelAll()
        view.isPaused = true; view.delegate = nil
    }
}

@MainActor final class NativePortraitRenderer: NSObject, MTKViewDelegate {
    let touch: CompanionGlassInteraction
    #if DEBUG
    // Offline still for the brief interval before real-time asset upload.
    // Read the final GPU drawable, never the SwiftUI chrome or camera input.
    let introPoster = ProcessInfo.processInfo.arguments.contains("-companion-intro-poster")
    let recordTouches = ProcessInfo.processInfo.arguments.contains("-companion-touch-proof")
    private var capturedContacts = 0
    let recordArrival = ProcessInfo.processInfo.arguments.contains("-companion-arrival-proof")
    private var arrivalTimes: ArraySlice<Float> = [0, 0.30, 0.75, 1.25, 2, 3, 4]
    private var lastContactPhoto = -1.0
    #endif
    private var performance: CharacterExpressionCoordinator?
    private var npr: CompanionNPR?
    private var dockMeter: CompanionDockMeter?
    struct Frame {
        var viewProjection: simd_float4x4
        var lightProjection: simd_float4x4
        var eyeTime: SIMD4<Float>
        var keyPosition: SIMD4<Float>
        var windowPosition: SIMD4<Float>
        var fillPosition: SIMD4<Float>
        var keyColor: SIMD4<Float>
        var windowColor: SIMD4<Float>
        var bounceColor: SIMD4<Float>
        var camera: SIMD4<Float>
        var effects: SIMD4<Float>
        var surfaceOptions: SIMD4<Float>
        var world: SIMD4<Float>
        var levels: SIMD4<Float>
        var grade: SIMD4<Float>
        var head: SIMD4<Float>
        var faceAxis: SIMD4<Float>
        var headUp: SIMD4<Float>
        var screen: SIMD4<Float>
        var art, moods, landscapes: SIMD4<Float>
        var rasterOffset: SIMD2<Float>
        /// Night amount, then how broken the light shafts are.
        var daylight = SIMD2<Float>(1, 0)
        var expression: SIMD4<Float> = .zero
        var lighting = CompanionStage.SceneLightingProfile.zero

        /// The probe's spare lanes carry the air, so shaders share one profile.
        mutating func light(_ weights: SIMD8<Float>, night: Float) {
            lighting = CompanionStage.profile(weights, night: night)
            let air = CompanionStage.air(weights, night: night)
            lighting.shX.w = air.x
            lighting.shY.w = air.y
            lighting.shZ.w = air.z
            daylight = [night, air.w]
        }
    }
    private let revision: UUID
    weak var companion: CompanionExperience?
    var reduced = false
    var choosing = true
    var phase: CompanionExperience.Phase = .idle
    private var asset: YunaAsset?
    private var transparentDepth: MTLDepthStencilState?
    private var temporal: MTLRenderPipelineState?
    private var histories: [MTLTexture] = []
    private var historyIndex = 0
    private var priorView: simd_float4x4?
    private var priorLight: Int?
    private var jitterIndex = 0
    private var resetSimulation = true
    private var lips = LipArticulation()
    private var lastChoice = true

    // Low-discrepancy jitter, applied in internal pixel units.
    private static let jitter: [SIMD2<Float>] = [
        [0,-0.1667],[-0.25,0.1667],[0.25,-0.3889],[-0.375,-0.0556],
        [0.125,0.2778],[-0.125,-0.2778],[0.375,0.0556],[-0.4375,0.3889]
    ]
    #if DEBUG
    let proof: CompanionMotionProof?
    let bench: CompanionActionBench?
    let plates = ProcessInfo.processInfo.arguments.contains("-companion-plates")
    private let tuner = CompanionArtTuner()
    private var frozenFrame: Frame?
    private var plateBones: [simd_float4x4]?
    private let profiling = ProcessInfo.processInfo.arguments.contains("-yuna-gpu-times")
    private var sampleIndex = 0
    #endif
    private var sceneColor: MTLTexture?
    private var sceneDepth: MTLTexture?
    private var composite: MTLRenderPipelineState?
    private var portal: MTLRenderPipelineState?
    /// The finished page, kept only while a film bends it.
    private var portalPage: MTLTexture?
    private var rayPortrait: MTLRenderPipelineState?
    private var rayContour: MTLComputePipelineState?
    private let graphics: CompanionGraphics
    private var lightPipeline: MTLRenderPipelineState?
    private var cardPipeline: MTLRenderPipelineState?
    private var cardPending = false
    private var lightTexture: MTLTexture?
    private var mood = CompanionMoodTransition()
    private var lastMoods = SIMD4<Float>.zero
    private var hour = CompanionDaylight()
    private var isNight = true
    /// Scene cards drawn for the other time of day.
    private var staleStills = Set<Int>()
    #if DEBUG
    private static let hourOverride: Bool? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let i = arguments.firstIndex(of: "-companion-hour"), i + 1 < arguments.count else { return nil }
        return arguments[i + 1] == "night"
    }()
    #endif
    private var lastNight: Float = -1
    private var lastLandscapes = SIMD4<Float>.zero
    private var lightStamp: SIMD4<Float>?
    private var lastLightEye = SIMD4<Float>.zero
    private var lastLightTime: Float = -.infinity
    private var rayMesh: CompanionRayMesh?
    private var sampler: MTLSamplerState?
    private var anisotropy = 0
    private var budget = CompanionBudget()
    private var intervalStart: CFTimeInterval = 0
    private var completedFrames = 0
    private var timedFrames = 0
    private var gpuTime = 0.0
    private var degradedUntil: CFTimeInterval = 0
    private var previewShift: Float = 0
    var previewTarget: Float = 0
    var verticalTarget: Float = 0
    var dockTarget: Float = 1
    private var dock: Float = 1
    private var verticalShift: Float = 0
    private var shadows: MTLRenderPipelineState?
    private var depth: MTLDepthStencilState?
    private var shadowMap: MTLTexture?
    private var portraitTile: MTLTexture?
    private var cardTile: MTLTexture?
    private var atlasTask: Task<YunaAsset.Atlases, Error>?
    private var loading: Task<Void, Never>?
    private var queue: MTLCommandQueue?
    private var first = true
    private var reveal = CompanionReveal()
    private var portraitQueued = false
    private var lastPortrait: Double = -.infinity
    private var lastLighting: CompanionLighting?
    private var lastPass: CompanionPass?
    #if DEBUG
    private var exportIndex = -3
    private let exporting = ProcessInfo.processInfo.arguments.contains("-companion-export-portraits")
    private var traceFrame = ProcessInfo.processInfo.arguments.contains("-companion-metal-trace")
    #endif
    private var duration: Float = 0
    private var last = CACurrentMediaTime()
    private var framing: Float = 1
    private var travelCamera = CompanionStage.TravelCamera()

    init(_ companion: CompanionExperience, graphics: CompanionGraphics) {
        #if DEBUG
        proof = CompanionMotionProof(look: companion.character.id)
        bench = CompanionActionBench(look: companion.character.id)
        #endif
        self.revision = companion.revision
        self.companion = companion
        self.graphics = graphics
        touch = CompanionGlassInteraction(graphics: graphics)
    }

    private enum PortraitError: Error { case resource, format, shader, texture }

    private var workload: ComputeResourceCoordinator.Lease?
    func start(_ view: MTKView) {
        workload = ComputeResourceCoordinator.shared.begin(.companion)
        loading = Task { @MainActor [weak self, weak view] in
            guard let self, let view, !Task.isCancelled else { return }
            await prepare(view)
        }
    }

    func stopLoading() {
        workload = nil
        loading?.cancel()
        atlasTask?.cancel()
    }

    private func prepare(_ view: MTKView) async {
        defer { atlasTask = nil }
        var stage = "device"
        do {
            guard let device = view.device, let queue = device.makeCommandQueue(),
                  let root = Bundle.main.resourceURL?.appendingPathComponent("CompanionAssets",isDirectory:true)
            else { throw PortraitError.resource }
            self.queue = queue
            queue.label = "Companion stage"
            guard let companion, companion.revision == revision else { return }
            let character = companion.character
            let folder = character.folder(in: root)
            let upload = Task.detached(priority: .userInitiated) {
                try YunaAsset.Atlases(device: device, folder: folder)
            }
            atlasTask = upload
            let plan = Task.detached(priority: .userInitiated) { try YunaAsset.Blueprint(root: root, character: character) }
            defer { plan.cancel() }
            let cache = CompanionPipelineCache.shared
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-companion-check-pipelines") {
                stage = "validation probes"
                _ = try CompanionStage.validationFailures(device, root: root)
            }
            #endif
            stage = "shader library"
            let library = try await cache.compiled(device, root: root)
            guard !Task.isCancelled, companion.revision == revision else { return }
            companion.staged = 0.3
            func describe(_ vertex: String,_ fragment: String, isShadow: Bool, in source: MTLLibrary) -> MTLRenderPipelineDescriptor {
                let d = MTLRenderPipelineDescriptor()
                d.label = isShadow ? "Companion light-space cutout shadow" : fragment
                d.vertexFunction = source.makeFunction(name:vertex)
                d.fragmentFunction = source.makeFunction(name:fragment)
                if !isShadow {
                    d.colorAttachments[0].pixelFormat = .rgba16Float
                    d.rasterSampleCount = 1
                    let color = d.colorAttachments[0]!
                    color.isBlendingEnabled = true
                    color.sourceRGBBlendFactor = .one
                    color.sourceAlphaBlendFactor = .one
                    color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
                d.depthAttachmentPixelFormat = .depth32Float
                return d
            }
            func screen(_ fragment: String, _ label: String, _ format: MTLPixelFormat) -> MTLRenderPipelineDescriptor {
                let d = MTLRenderPipelineDescriptor()
                d.label = label
                d.vertexFunction = library.makeFunction(name:"companionCompositeVertex")
                d.fragmentFunction = library.makeFunction(name:fragment)
                d.colorAttachments[0].pixelFormat = format
                return d
            }
            let animePass = describe("companionInkVertex", "companionAnimeFragment", isShadow: false, in: library)
            let shadowPass = describe("companionShadowVertex", "companionCutoutShadow", isShadow: true, in: library)
            let finalPass = screen("companionCompositeFragment", "Companion depth-aware cinema composite", view.colorPixelFormat)
            let portalPass = screen("companionPortal", "Companion film portal", view.colorPixelFormat)
            let lightPass = screen("companionWindowLight", "Companion defocused light", .rgba16Float)
            let cardPass = screen("companionSceneCard", "Companion background previews", .rgba8Unorm)
            let temporalPass = screen("yunaTemporal", "Yuna HDR temporal reconstruction", .rgba16Float)
            stage = "pipelines"
            // Everything below is a lookup once these have compiled.
            async let particles: Void = ParticleRenderer.warm(device, root: root)
            await cache.warm(library, passes: [animePass, shadowPass, finalPass, portalPass, lightPass, cardPass, temporalPass]
                             + CompanionNPR.passes(library) + (character == .ribbon ? [CompanionFur.pass(library)].compactMap(\.self) : []))
            await particles
            guard !Task.isCancelled, companion.revision == revision else { return }
            companion.staged = 0.55
            let anime = try cache.pipeline(animePass)
            stage = "dock meter"
            dockMeter = try CompanionDockMeter(library: library)
            stage = "shadow and composite"
            shadows = try cache.pipeline(shadowPass)
            composite = try cache.pipeline(finalPass)
            portal = try? cache.pipeline(portalPass)
            lightPipeline = try cache.pipeline(lightPass)
            cardPipeline = try? cache.pipeline(cardPass)
            let d = MTLDepthStencilDescriptor(); d.depthCompareFunction = .lessEqual; d.isDepthWriteEnabled = true
            depth = device.makeDepthStencilState(descriptor:d)
            d.isDepthWriteEnabled = false
            transparentDepth = device.makeDepthStencilState(descriptor:d)
            temporal = try cache.pipeline(temporalPass)
            #if !targetEnvironment(simulator)
            if device.supportsRaytracing, device.supportsRaytracingFromRender {
                do {
                    let rt = try await cache.compiled(device, root: root, variant: .inlineRays)
                    let pass = describe("companionInkVertex", "companionAnimeFragment", isShadow: false, in: rt)
                    await cache.warm(rt, passes: [pass], rays: true, kernels: false)
                    rayPortrait = try cache.pipeline(pass, rayTracing: true)
                } catch {
                    Logger(subsystem: Bundle.main.bundleIdentifier ?? "xythera.chat",category:"CompanionDiagnostics").warning("Ray pipeline unavailable: \(String(describing: error), privacy: .public)")
                }
            }
            // Some devices allow traversal in compute only. Reuse the
            // visibility pass without compiling any fragment ray queries.
            if device.supportsRaytracing, rayPortrait == nil, device.readWriteTextureSupport == .tier2 {
                do {
                    let rt = try await cache.compiled(device, root: root, variant: .computeRays)
                    guard let kernel = rt.makeFunction(name: "companionRayContour") else { throw PortraitError.shader }
                    rayContour = try await device.makeComputePipelineState(function: kernel)
                } catch {
                    Logger(subsystem: Bundle.main.bundleIdentifier ?? "xythera.chat", category: "CompanionDiagnostics")
                        .warning("Compute ray contour unavailable: \(String(describing: error), privacy: .public)")
                }
            }
            #endif
            stage = "atlas upload"
            let atlases = try await upload.value, blueprint = try await plan.value
            guard !Task.isCancelled, companion.revision == revision else { return }
            companion.staged = 0.8
            stage = "rig, physics and skinning"
            let loaded = try YunaAsset(device: device, library: library, root: root,
                                       character: character, prepared: atlases, blueprint: blueprint)
            stage = "material table and probe"
            npr = try CompanionNPR(library: library, anime: anime, look: character, asset: loaded)
            performance = CharacterExpressionCoordinator(device: device, root: root, asset: loaded)
            touch.query = CompanionSurfaceQuery(asset: loaded, folder: folder, library: library)
            asset = loaded
            companion.staged = 0.9
            last = CACurrentMediaTime()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.companion?.revision == self.revision else { return }
                self.graphics.configure(device: device, rays: self.rayPortrait != nil || self.rayContour != nil)
            }
            #if DEBUG
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "xythera.chat",category:"CompanionDiagnostics").notice("Native unified stage ready: character=\(self.asset?.draws.count ?? 0,privacy:.public), hardware RT support=\(device.supportsRaytracing,privacy:.public)")
            #endif
        } catch {
            atlasTask?.cancel()
            guard !Task.isCancelled else { return }
            #if DEBUG
            print("Companion Metal initialization failed at", stage, error)
            #endif
            view.isPaused=true
            DispatchQueue.main.async { [weak self] in
                guard let self, let model = self.companion, model.revision == self.revision else { return }
                model.note = companionText("companion.renderError")
            }
            Logger(subsystem: Bundle.main.bundleIdentifier ?? "xythera.chat",category:"CompanionDiagnostics").error("Native portrait initialization failed at \(stage,privacy:.public): \(String(describing:error),privacy:.public)")
        }
    }

    private func disableRays(_ device: MTLDevice) {
        rayMesh = nil
        rayPortrait = nil
        rayContour = nil
        graphics.configure(device: device, rays: false)
    }

    // Encode at most one still per frame. Read back only the tiny card after
    // the GPU has finished, never the drawable or the portrait render target.
    private func previewBackground(_ command: MTLCommandBuffer, source: Frame) {
        guard graphics.wantsBackgrounds, !cardPending, let cardPipeline,
              let index = CompanionStage.backgrounds.indices.first(where: { graphics.backgroundStills[$0] == nil || staleStills.contains($0) })
        else { return }
        let w = 160, h = 104
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .renderTarget
        if cardTile == nil { cardTile = command.device.makeTexture(descriptor: descriptor) }
        guard let tile = cardTile else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tile
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        var still = source
        let dark = isNight, night: Float = dark ? 1 : 0
        let light = CompanionStage.lights(index, night: night)
        still.eyeTime.w = 8
        still.headUp.w = 1
        still.keyPosition = .init(light.key, 0)
        still.windowPosition = .init(light.window, 0)
        still.windowColor = .init(light.windowColor, 0)
        still.keyColor = .init(light.keyColor, 0)
        var weights = SIMD8<Float>.zero
        weights[index] = 1
        still.light(weights, night: night)
        still.bounceColor = .init(light.bounce, 0)
        still.camera.x = 1
        still.world.w = 0.68
        still.bounceColor.w = Float(h)
        still.moods = .zero
        still.landscapes = .zero
        if index < 4 { still.moods[index] = 1 }
        else { still.landscapes[index - 4] = 1 }
        encoder.label = "Scene preview • " + CompanionStage.backgrounds[index]
        encoder.setRenderPipelineState(cardPipeline)
        encoder.setFragmentBytes(&still, length: MemoryLayout<Frame>.stride, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        cardPending = true
        command.addCompletedHandler { [weak self] result in
            defer { Task { @MainActor in self?.cardPending = false } }
            guard result.status == .completed else { return }
            var data = Data(count: w * h * 4)
            data.withUnsafeMutableBytes { buffer in
                if let base = buffer.baseAddress {
                    tile.getBytes(base, bytesPerRow: w * 4, from: MTLRegionMake2D(0,0,w,h), mipmapLevel: 0)
                }
            }
            guard let provider = CGDataProvider(data: data as CFData),
                  let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            else { return }
            Task { @MainActor in
                guard let self, self.isNight == dark else { return }
                self.graphics.backgroundStills[index] = image
                self.staleStills.remove(index)
            }
        }
    }

    /// The soft light changes much more slowly than facial animation. A small
    /// scene-linear texture also lets a static Reduce Motion view reuse it.
    private func lightField(_ command: MTLCommandBuffer, frame: inout Frame) -> MTLTexture? {
        guard let lightPipeline, let lightTexture else { return nil }
        let stamp = SIMD4(frame.world.x, reduced ? framing + 2 : frame.world.z,
                          frame.effects.z + 4 * frame.effects.w, frame.surfaceOptions.x)
        let time = frame.eyeTime.w
        let halloween = frame.moods.w > 0
        let water = frame.landscapes.x + frame.landscapes.y + frame.landscapes.z > 0
        // Flames and running water need more than the still rooms do.
        let lively = halloween || frame.landscapes.w > 0 || frame.moods.z * frame.daylight.x > 0
        let cadence: Float = water ? (frame.effects.w > 1 ? 36 : 24) : (lively && frame.effects.z >= 1 ? 24 : 12)
        let stable = reduced ? frame.eyeTime == lastLightEye :
            time - lastLightTime < 1 / cadence && abs(framing - (choosing ? 1 : 0)) < 0.01
        if stable && companion?.lens.moving != true && stamp == lightStamp && frame.moods == lastMoods
            && frame.landscapes == lastLandscapes && frame.daylight.x == lastNight {
            return lightTexture
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = lightTexture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.label = halloween ? "Halloween moon, mist and lanterns" : frame.landscapes == .zero ? "Window light and aperture" : "Atmospheric landscape"
        encoder.setRenderPipelineState(lightPipeline)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<Frame>.stride, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        if frame.effects.w > 0, npr?.updateProbe(command, light: lightTexture, frame: &frame) != true {
            lightStamp = nil
            return nil
        }
        lastMoods = frame.moods
        lastNight = frame.daylight.x
        lastLandscapes = frame.landscapes
        lightStamp = stamp
        lastLightEye = frame.eyeTime
        lastLightTime = time
        return lightTexture
    }

    // Allocate only the attachments that changed. Submitted frames retain their own
    // resources. None of these switches touch the mesh archive, pose, clock or voice.
    private func configureTargets(_ view: MTKView, options: CompanionOptions) -> Bool {
        guard let device = view.device else { return false }
        if options.anisotropy != anisotropy {
            let d = MTLSamplerDescriptor()
            d.minFilter = .linear
            d.magFilter = .linear
            d.mipFilter = .linear
            d.sAddressMode = .repeat
            d.tAddressMode = .repeat
            d.maxAnisotropy = options.anisotropy
            guard let state = device.makeSamplerState(descriptor: d) else { return false }
            sampler = state
            anisotropy = options.anisotropy
        }
        func target(_ format: MTLPixelFormat, _ width: Int, _ height: Int, _ label: String) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.storageMode = .private
            d.usage = [.renderTarget, .shaderRead]
            let texture = device.makeTexture(descriptor: d)
            texture?.label = label
            return texture
        }
        let gothic = graphics.settings.scene == 3 || lastMoods.w > 0
        let water = graphics.settings.scene >= 4 || lastLandscapes != .zero
        let detail = min(2,max(0, gothic ? options.volume : water ? options.reflections : 0))
        let reduction = graphics.settings.adaptiveQuality ? min(2, budget.load) : 0
        let fine = graphics.settings.scene == 7 || (graphics.settings.scene == CompanionPreferences.candlelight && isNight)
        // For a fine backdrop the detail argument counts steps down, not up.
        let (lw, lh) = CompanionStage.lightSize(view.drawableSize, detail: fine ? reduction : max(0, detail - reduction), fine: fine)
        if lightTexture?.width != lw || lightTexture?.height != lh {
            guard let next = target(.rgba16Float, lw, lh, "Companion aperture") else { return false }
            lightTexture = next
            lightStamp = nil
        }
        let (w, h) = options.targetSize(view.drawableSize)
        if sceneColor?.width != w || sceneColor?.height != h {
            guard let color = target(.rgba16Float, w, h, "Companion linear HDR"),
                  let depth = target(.depth32Float, w, h, "Companion focus depth") else { return false }
            sceneColor = color
            sceneDepth = depth
        }
        if options.aa != 3 {
            histories = []
            priorView = nil
        } else if histories.first?.width != w || histories.first?.height != h {
            guard let a = target(.rgba16Float,w,h,"Yuna history A"),
                  let b = target(.rgba16Float,w,h,"Yuna history B") else { return false }
            histories = [a,b]
            priorView = nil
        }
        if shadowMap?.width != options.shadow {
            guard let shadow = target(.depth32Float, options.shadow, options.shadow, "Companion key shadow") else { return false }
            shadowMap = shadow
        }
        return true
    }

    private func unveils(at now: Double, fps: Int) -> Bool {
        #if DEBUG
        // Offline captures count frames from the first one.
        if proof != nil || bench != nil || introPoster || recordArrival { return true }
        #endif
        return reveal.frame(at: now, fps: fps)
    }

    private func frameCompleted(at now: Double, gpu: Double, request: CompanionOptions, actual: CompanionOptions,
                                width: Int, height: Int, rays: Bool, fpsLimit: Int) {
        let elapsed = now - intervalStart
        guard intervalStart > 0, elapsed < 2.5 else {
            intervalStart = now
            completedFrames = 0
            timedFrames = 0
            gpuTime = 0
            return
        }
        completedFrames += 1
        if gpu.isFinite && gpu > 0 {
            gpuTime += gpu
            timedFrames += 1
        }
        guard elapsed >= 0.75 else { return }
        let resources = CompanionResources.sample()
        let interval = elapsed / Double(completedFrames)
        let meanGPU = timedFrames > 0 ? gpuTime / Double(timedFrames) : nil
        #if DEBUG
        if profiling {
            print("YUNA_INTERVAL", width, height, 1 / interval, interval * 1000, meanGPU.map { $0 * 1000 } ?? -1, resources.footprintMB as Any)
        }
        #endif
        budget.sample(at: now, resources: resources, speech: phase != .idle && phase != .muted, inference: phase == .thinking,
                      gpuSeconds: meanGPU, frameSeconds: interval, fps: fpsLimit, requestedFPS: request.fps)
        performance?.samplePower(resources)
        graphics.recommend(resources)
        var report = CompanionTelemetry(fps: 1 / interval, frameMS: interval * 1000, gpuMS: meanGPU.map { $0 * 1000 },
                                           gpuBusy: meanGPU.map { min(1, $0 / interval) }, memoryMB: resources.footprintMB,
                                           width: width, height: height, adapted: request != actual, rayActive: rays)
        #if DEBUG
        report.decisions = asset?.motion.motionDecisions
        report.playback = asset?.motion.playback
        #endif
        graphics.report(report)
        intervalStart = now
        completedFrames = 0
        timedFrames = 0
        gpuTime = 0
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private func mix(_ a: Float,_ b: Float,_ amount: Float) -> Float { a+(b-a)*amount }
    private func clamp(_ x: Float) -> Float { max(0,min(1,x)) }
    private func resolve(_ command: MTLCommandBuffer, current: MTLTexture, depth: MTLTexture,
                         camera: simd_float4x4, scene: Int) -> MTLTexture {
        guard histories.count == 2, let temporal else { return current }
        let pass = MTLRenderPassDescriptor()
        let next = histories[1-historyIndex]
        pass.colorAttachments[0].texture = next
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor:pass) else { return current }
        encoder.label = "Yuna temporal reconstruction"
        encoder.setRenderPipelineState(temporal)
        encoder.setFragmentTexture(current,index:0)
        encoder.setFragmentTexture(priorView == nil ? current : histories[historyIndex],index:1)
        encoder.setFragmentTexture(depth,index:2)
        var transform = (priorView ?? camera) * camera.inverse
        var blend: Float = priorView == nil || priorLight != scene ? 0 : phase == .speaking ? 0.48 : 0.72
        encoder.setFragmentBytes(&transform,length:MemoryLayout<simd_float4x4>.stride,index:0)
        encoder.setFragmentBytes(&blend,length:4,index:1)
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        encoder.endEncoding()
        priorView = camera
        priorLight = scene
        historyIndex = 1-historyIndex
        return next
    }

    /// The stage always wears dark chrome, so the view's own traits say nothing
    /// about the hour. Ask the app's appearance, then the system's.
    private func dark(in view: MTKView) -> Bool {
        #if DEBUG
        if let hour = Self.hourOverride { return hour }
        #endif
        guard let scene = view.window?.windowScene else { return isNight }
        return CompanionStage.isNight(chosen: UserDefaults.standard.string(forKey: "display.appearance"), system: scene.traitCollection.userInterfaceStyle)
    }

    func draw(in view: MTKView) {
        guard let device = view.device, let queue, depth != nil, let composite, let art = npr, let shadows,
              let asset, view.drawableSize.width > 0, view.drawableSize.height > 0 else { return }
        let time = CACurrentMediaTime()
        let maximum = view.window?.windowScene?.screen.maximumFramesPerSecond ?? 60
        graphics.updateDisplay(maximum, drawableSize: view.drawableSize)
        let request = graphics.options
        let preferences = graphics.settings
        var options = budget.apply(to: request, dynamic: preferences.dynamicResolution, adaptive: preferences.adaptiveQuality)
        #if DEBUG
        proof?.configure(&options, index: sampleIndex)
        if plates { options = .preset(.ultra) }
        if introPoster { options = .preset(.cinematic) }
        #endif
        if companion?.bond.small == true {
            options.resolution = options.resolution == 0 ? 1100 : min(options.resolution, 1100)
            options.fps = min(options.fps, 30)
        }
        if time < degradedUntil || !configureTargets(view, options: options) {
            if time >= degradedUntil { degradedUntil = time + 8 }
            options = .preset(.low)
            guard configureTargets(view, options: options) else { return }
        }
        let sceneIndex = preferences.scene
        if !options.rayTracing { rayMesh = nil }
        // MTKView rounds to a display divisor. Keep 24 a ceiling even at 60 Hz.
        let preferred = options.fps == 24 && maximum == 60 ? 20 : min(maximum, options.fps)
        if view.preferredFramesPerSecond != preferred { view.preferredFramesPerSecond = preferred }
        // Reserve before acquiring the drawable or advancing motion. GPU
        // backpressure retains the previous pose and its solver history.
        guard let slot = art.acquire() else { return }
        var submitted = false
        defer { if !submitted { slot.release() } }
        #if DEBUG
        let ready = !first && performance?.readyForTrace != false
        let capturing = traceFrame && ready && CompanionFrameProof.beginFrameCapture(queue)
        if ready { traceFrame = false }
        if capturing { lightStamp = nil }
        defer { if capturing { MTLCaptureManager.shared().stopCapture() } }
        #endif
        guard let sceneColor, let sceneDepth, let shadowMap, sampler != nil, let drawable = view.currentDrawable,
              let command = queue.makeCommandBuffer() else { return }
        command.label = "Companion portrait"
        guard let companion, companion.revision == revision else { return }
        // Voice publishes the context and phase together. Do not pair a
        // cached SwiftUI phase with a newer audio callback's cue.
        phase = companion.phase
        var rawDelta = Float(time-last)
        #if DEBUG
        if plates || introPoster { rawDelta = 1 / 60 }
        if bench != nil { rawDelta = 1 / 30 }
        if proof != nil {
            rawDelta = 1 / 30
            duration = 0
            framing = 0
        }
        #endif
        last = time
        let dt = rawDelta.isFinite ? min(0.1, max(0, rawDelta)) : 0
        duration += dt
        // A missed drawable is not a pose cut. Let XPBD consume the same
        // bounded interval as the composer and only reset on a real pause.
        let reset = resetSimulation || !rawDelta.isFinite || rawDelta > 0.5 || rawDelta < 0
        if reset || choosing != lastChoice { priorView = nil }
        lastChoice = choosing
        let motion: Float = reduced ? 0 : 1
        let touchQuality = min(options.animation, options.simHz < 60 ? 1 : 3)
        touch.update(companion, asset: asset, now: time, reduced: reduced)
        let speech = companion.performance()
        let expression = speech?.emotion ?? companion.expression.rawValue
        let intensity = speech?.intensity ?? companion.intensity
        let level = speech?.beat.level ?? (phase == .speaking ? 0 : Float(companion.level))
        var mouth = speech?.lips ?? speech?.mouth ?? [:]
        #if !COMPANION_STANDALONE
        // Claire must contribute before JawRoot is solved. Late changes to
        // V_Open moved the lips without moving the teeth or lower jaw.
        if let speech, asset.motion.layer >= .face, !asset.motion.ownsGeneratedFace {
            companion.articulate(at: speech.time, dt: dt, morphs: &mouth)
        }
        #endif
        let generated = reduced || !asset.motion.acceptsResidual ? nil : asset.generator?.advance(now: time, delta: dt, phase: phase.rawValue,
            emotion: expression, gain: intensity, level: level,
            visemes: mouth, quality: options.animation, reset: reset)
        var behavior = companion.motionContext(adult: asset.rig.adultCharacter == true)
        if phase == .speaking {
            #if COMPANION_STANDALONE
            behavior.beat = speech?.beat
            #else
            behavior.beat = speech?.beat ?? SpeechBeat()
            #endif
        }
        behavior.environment = sceneIndex
        var live = true
        #if DEBUG
        live = !plates && proof == nil && bench == nil
        if plates || proof != nil { behavior.inference = false }
        if let bench, sampleIndex == 0 {
            asset.motion.trace = CompanionPoseTrace(look:companion.character.id, rig:asset.rig, stop:bench.frames)
        }
        bench?.drive(&behavior, index: sampleIndex)
        let startedMotion = CACurrentMediaTime()
        #endif
        #if COMPANION_STANDALONE
        var audioPose: EMAGEPose? = nil
        #else
        var audioPose = reduced || !asset.motion.acceptsSpeechMotion ? nil : speech.flatMap { companion.spokenPose(at: $0.time) }
        #endif
        // A draft is a listening cue for animation only. It must not start the mic.
        var actingPhase = phase == .idle && companion.hasDraft ? "listening" : phase.rawValue
        #if DEBUG
        if let bench, bench.speaking {
            actingPhase = "speaking"
            audioPose = bench.audioPose
        }
        #endif
        if live {
            performance?.advance(dt, companion: companion, graphics: graphics, perception: touch.perception,
                                 context: &behavior, emotion: expression, intensity: intensity,
                                 articulation: mouth["V_Open"] ?? 0, reduced: reduced,
                                 resumed: rawDelta > 0.5 || rawDelta < 0 || !rawDelta.isFinite)
        }
        if live && !reduced && asset.motion.layer >= .motion {
            behavior.arrival = companion.arrival(dt: companion.ready ? dt : 0, phase: actingPhase, context: behavior)
        }
        let generate = live && !reduced && behavior.inference && asset.motion.layer >= .motion
        var animation = asset.motion.update(dt:dt,phase:actingPhase,emotion:expression,
            visemes:mouth,energy:level,animation:options.animation,
            facial:options.facial,reduced:reduced,intensity:intensity,generated:generated,context:behavior,audioPose:audioPose,
            generate: { command in
                companion.openANI.advance(dt: dt, playback: speech?.time, phase: actingPhase, context: behavior,
                    intent: companion.emotionIntent, garment: asset.motion.garment.values, active: generate, command: command)
            })
        if live && behavior.arrival != nil {
            companion.openANI.recordOpening(asset.motion.initialArms(animation.bones))
        }
        if live && asset.motion.layer >= .face {
            performance?.blend(&animation.morphs, speaking: phase == .speaking)
        }
        if asset.motion.layer >= .face && !reduced {
            for side in ["L","R"] {
                let blink = "Eye_Blink_" + side
                let smile = "Mouth_Corner_Pull_" + side
                if touch.perception.blink > 0.001 {
                    animation.morphs[blink] = max(animation.morphs[blink] ?? 0, touch.perception.blink)
                }
                if phase != .speaking && touch.perception.smile > 0.001 {
                    animation.morphs[smile] = max(animation.morphs[smile] ?? 0, touch.perception.smile)
                }
            }
        }
        // Lips are composed last, so no earlier layer can reset a heard phone.
        if asset.motion.layer >= .face {
            let effort = 0.84 + 0.22 * level + 0.2 * (speech?.beat.emphasis ?? 0)
            lips.compose(speech?.lips, effort: effort, dt: dt, into: &animation.morphs)
        }
        // Keep animation and audio continuous when entering the conversation.
        var poseCommand = command
        #if DEBUG
        if asset.motion.layer >= .face { bench?.articulate(&animation.morphs) }
        if introPoster {
            // A directed expression for the portrait still. Never alter live dialogue.
            for side in ["L","R"] {
                animation.morphs["Mouth_Corner_Pull_" + side] = side == "L" ? 0.64 : 0.56
                animation.morphs["Mouth_Corner_Depress_" + side] = 0
                animation.morphs["Eye_Blink_" + side] = 0
                animation.morphs["Cheek_Raise_" + side] = 0.20
            }
            animation.morphs["V_Open"] = sampleIndex < 40 ? 0.12 : 0.035
        }
        let motionMS = (CACurrentMediaTime() - startedMotion) * 1000
        if let proof {
            animation.bones = proof.keyPose(asset, neutral: animation.bones, index: sampleIndex)
            animation.morphs = [:]
        }
        // Repeatable neutral pose across launches, including hair solver warm-up.
        // Do not seed the comparison with the live random gaze or generated motion.
        if plates && sampleIndex < 25 {
            if plateBones == nil {
                let neutral = YunaMotion(names: asset.rig.names, parents: asset.rig.parents, rest: asset.rig.rest)
                plateBones = neutral.update(dt: 0, phase: "idle", emotion: "neutral", visemes: [:],
                                            energy: 0, animation: 3, facial: 3, reduced: true).bones
            }
            if let plateBones { animation.bones = plateBones }
            animation.morphs = [:]
        }
        sampleIndex += 1
        let measure = profiling && !plates && (20...140).contains(sampleIndex)
        if measure, let separate = queue.makeCommandBuffer() {
            poseCommand = separate
            separate.label = "Yuna isolated GPU deformation sample"
        }
        #endif
        #if DEBUG
        let holdPose = plates && frozenFrame != nil && sampleIndex <= 49
        #else
        let holdPose = false
        #endif
        #if DEBUG
        if asset.motion.layer < .physics {
            options.softBody = 0
            options.cloth = 0
            if asset.motion.layer < .hair { options.hairPhysics = 0 }
        }
        #endif
        guard holdPose || asset.deform(command:poseCommand,pose:animation.bones,expressions:animation.morphs,
                           delta:dt,reset:reset,options:options) else { resetSimulation = true; return }
        resetSimulation = false
        #if DEBUG && !COMPANION_STANDALONE
        if let trace = CompanionSpeechTrace.current {
            let lower = asset.rig.names.firstIndex(of: "JawRoot") ?? asset.rig.names.firstIndex(of: "CC_Base_JawRoot")
            let head = animation.bones[asset.headJoint]
            let hinge = lower.map { simd_quatf(head.inverse * animation.bones[$0]).angle * 180 / .pi } ?? 0
            trace.record(.init(utterance: trace.utterance, host: time, dt: Double(dt), playback: speech?.time, phase: phase.rawValue,
                audible: trace.level(at: speech?.time), generated: companion.openANI.generatedVoice,
                neuralSample: asset.motion.ownsGeneratedFace, claire: companion.claireActive, cue: speech?.lips ?? [:], timed: speech?.lips != nil,
                rendered: asset.submitted(CompanionSpeechTrace.channels), jaw: hinge))
        }
        #endif
        #if DEBUG
        bench?.snapshot(asset:asset, command:poseCommand, index:sampleIndex-1)
        if poseCommand !== command {
            let index = sampleIndex
            poseCommand.addCompletedHandler { cb in
                print("YUNA_COMPUTE_MS",index,(cb.gpuEndTime-cb.gpuStartTime)*1000)
            }
            poseCommand.commit()
        }
        #endif
        var localRays: MTLAccelerationStructure?
        if options.rayTracing && (rayPortrait != nil || rayContour != nil) {
            if rayMesh == nil { rayMesh = CompanionRayMesh(device:device,asset:asset) }
            localRays = rayMesh?.encode(command:command)
            if localRays == nil { disableRays(device) }
        }
        let aspect=Float(view.drawableSize.width/max(1,view.drawableSize.height))
        // Behind the curtain the camera is already where it will be seen.
        framing = reduced || !companion.ready ? (choosing ? 1 : 0) : mix(framing, choosing ? 1 : 0, clamp(dt * 6))
        // A lens shift keeps the face circular when the inspector opens. No camera cut.
        previewShift = reduced ? previewTarget : mix(previewShift, previewTarget, 1 - exp(-dt * 13))
        verticalShift = reduced ? verticalTarget : mix(verticalShift, verticalTarget, 1 - exp(-dt * 13))
        // The CC5 crown is at 1.648 m and eyes at 1.516 m in bind pose.
        dock = reduced ? dockTarget : mix(dock, dockTarget, 1 - exp(-dt * 16))
        var lens = companion.lens.advance(dt, aspect:aspect, selecting:choosing, inspecting:verticalTarget != 0,
                                          headWidth: asset.fur?.framingWidth ?? 0,
                                          crownToEyes: asset.rig.crown - asset.eyeHeight)
        #if DEBUG
        if introPoster {
            let clearance = max(0, asset.rig.crown - asset.eyeHeight - 0.16)
            lens.x = 0.69 + clearance * 1.5
            lens.y = 0.105
            lens.z = 0.045
        }
        #endif
        let placed = choosing ? nil : companion.bond.frame(dt, span: lens.x)
        if let placed {
            let free = companion.bond.isOpen ? Float(0) : exp(-6 * dt)
            lens.x = placed.span
            lens.y *= free
            lens.z *= free
        }
        let portrait = asset.rig.framing == "shoulders"
        let span = portrait ? max(0.46, min(0.62, 0.253 / max(0.3, aspect))) : lens.x
        let anchor = animation.bones[asset.headJoint] * SIMD4<Float>(0, asset.eyeHeight, 0.035, 1)
        let full = clamp((span-1.42)/0.80)
        let fov = mix(25,33,clamp((span-0.55)/1.2)) * Float.pi / 180
        let radius = span/(2*tan(fov * 0.5))
        let pitch = lens.z + 0.043 + 0.053 * clamp((span-0.7)/0.7)
        let yaw = lens.y
        let regularTop: Float = aspect > 1.25 ? 0.175 : 0.141
        let cornerClearance: Float = asset.fur != nil && !choosing
            ? max(0, 0.20 - regularTop) * clamp((1.04 - span) / 0.19) : 0
        let headroom = min(regularTop + cornerClearance, max(0.045, dock - 0.44))
        let crown = asset.rig.crown
        let targetY = mix(crown - span * (0.5 - headroom), crown * 0.515, full)
        // Follow lateral ear sway only in portrait close-ups.
        let top = animation.bones[asset.headJoint] * SIMD4<Float>(0, crown - 0.05, 0, 1)
        let follow: Float = asset.fur == nil ? 0 : clamp((0.98 - span) / 0.17)
        let earShift = top.x * follow * 0.86
        let trackBody = live && !reduced && asset.motion.ownsGeneratedBody
        let head = SIMD2<Float>(anchor.x - earShift, anchor.z - 0.035)
        if reduced { travelCamera = .init() }
        let travel = travelCamera.advance(head: trackBody ? head : nil, width: span * aspect, dt: dt)
        let look = SIMD3<Float>(earShift + travel.x, targetY, 0.025 + travel.y)
        let radial = SIMD3<Float>(sin(yaw)*cos(pitch),sin(pitch),cos(yaw)*cos(pitch))
        let eye = look + radial * radius
        let moods = mood.advance(to: sceneIndex, delta: dt, reduced: reduced)
        if isNight != dark(in: view) {
            isNight.toggle()
            // Cards keep their old picture until the new hour is drawn.
            staleStills = Set(CompanionStage.backgrounds.indices)
        }
        let night = hour.advance(dark: isNight, delta: dt, reduced: reduced)
        var rig = CompanionStage.blendedLights(moods, night: night)
        let water = moods.highHalf.sum()
        if water > 0 {
            // Low-frequency reflected skylight, shared by the skin, fur and toon passes.
            let t = duration * motion
            let flux: Float = 0.014 + 0.004 * sin(1.71*t) + 0.003 * sin(2.83*t + yaw)
            rig.bounce += rig.windowColor * (water * flux)
        }
        let profile = preferences.lighting
        var pass = graphics.pass
        #if DEBUG
        // 25 frozen-pose captures leave settings and the live avatar unchanged.
        let plate = plates && (25...49).contains(sampleIndex) ? sampleIndex - 25 : nil
        var inspection: Int?
        if plate == nil {
            inspection = tuner.update(&art.profile, look: companion.character, time: time)
            if let inspection {
                pass = CompanionPass(rawValue: inspection) ?? .final
                if inspection >= 15 { priorView = nil }
            }
        }
        if let plate {
            pass = CompanionPass(rawValue: plate) ?? .final
        }
        // Reset history even when consecutive plates share the composite pass.
        if holdPose { priorView = nil }
        #endif
        if lastLighting != profile || lastPass != pass {
            priorView = nil
            lightStamp = nil
            lastLighting = profile
            lastPass = pass
        }
        let sourceAzimuth = atan2(rig.key.x, rig.key.z)
        let az = sourceAzimuth + (profile.azimuth - CompanionLighting().azimuth) * Float.pi / 180
        let side: Float = az < 0 ? -1 : 1
        // A scene may light her from the other side. The set behind her turns
        // only when the person moves the light across.
        let turned: Float = (sourceAzimuth < 0 ? -az : az) < 0 ? -1 : 1
        let swing = max(-1, min(1, az / 0.3))
        let distance = simd_length(SIMD2(rig.key.x, rig.key.z))
        let light = SIMD3<Float>(distance*sin(az) + motion*0.028*sin(duration*0.087), rig.key.y, distance*cos(az))
        let back = SIMD3<Float>(abs(rig.window.x) * swing, rig.window.y, rig.window.z)
        let fill = SIMD3<Float>(-abs(rig.fill.x) * swing, rig.fill.y, rig.fill.z)
        let up = animation.bones[asset.headJoint].columns.1
        let faceAxis = animation.bones[asset.headJoint].columns.0
        let lightView=CompanionStage.viewAt(light, SIMD3<Float>(0,1.31,0.02))
        let key = rig.keyColor * (1 + motion*0.024*sin(duration*0.074))
        let sky = rig.windowColor * (1 + motion*0.053*sin(duration*0.092))
        var projection = CompanionStage.perspective(fov, aspect, 0.035, 11)
        projection.columns.2.x = -previewShift
        projection.columns.2.y = verticalShift + 2 * (placed?.shift ?? 0)
        var rasterOffset = SIMD2<Float>.zero
        if options.aa == 3 {
            let jitter = Self.jitter[jitterIndex % Self.jitter.count]
            jitterIndex += 1
            // clip.w = -view.z and the texture origin is at top left. Keep history
            // in raster space and sample the subject in stable display space once.
            rasterOffset = [-jitter.x / Float(sceneColor.width), jitter.y / Float(sceneColor.height)]
            projection.columns.2.x -= 2 * rasterOffset.x
            projection.columns.2.y += 2 * rasterOffset.y
        }
        var frame=Frame(viewProjection:projection*CompanionStage.viewAt(eye,look),
                        lightProjection:(CompanionStage.orthogonal(0.61,0.71,1.1,4.4))*lightView,
                        eyeTime:SIMD4<Float>(eye,duration*motion),
                        keyPosition:SIMD4<Float>(light,yaw),windowPosition:SIMD4<Float>(back,framing),
                        fillPosition:SIMD4<Float>(fill,companion.lens.editing ? 1 : 0),keyColor:SIMD4<Float>(key,dock),
                        windowColor:SIMD4<Float>(sky,0),bounceColor:SIMD4<Float>(rig.bounce,Float(lightTexture?.height ?? 384)),
                        camera:SIMD4<Float>(dot(eye - SIMD3<Float>(anchor.x,anchor.y,anchor.z), normalize(eye - look)),0.035,11,options.shadow <= 512 ? 0 : options.shadow <= 1024 ? 1 : 2),
                        effects:SIMD4(Float(options.gi),Float(options.ao),Float(options.volume),Float(options.reflections)),
                        surfaceOptions:SIMD4(Float(options.dof),Float(options.hair),Float(options.skin),Float(options.aa)),
                        world:SIMD4(Float(sceneIndex),Float(2-options.textures),motion,aspect),
                        levels:[profile.fill, profile.ambient, profile.rim, profile.softness],
                        grade:[profile.exposure,profile.shoulder,pass == .monochrome ? 0 : Float(pass.rawValue),(profile.kelvin-5600)/2900],
                        head:anchor, faceAxis:faceAxis, headUp:SIMD4<Float>(up.x,up.y,up.z,turned),
                        screen:[Float(sceneColor.width), Float(sceneColor.height),
                                portrait ? headroom + (crown - 1.318)/span + verticalShift*0.5 : 0, Float(options.skin)],
                        art: asset.rig.artDirection ?? [0.14, 0.45, 0.8, 1], moods: moods.lowHalf, landscapes: moods.highHalf,
                        rasterOffset: rasterOffset, expression: live ? performance?.material ?? .zero : .zero)
        frame.light(moods, night: night)
        // Candles after dark: key and rim breathe with the same flames.
        let flame = moods[CompanionPreferences.candlelight] * night * motion
        if flame > 0 {
            let tremor = 1 + flame * (0.030 * sin(5.3 * duration + 1.3) + 0.022 * sin(8.9 * duration + 2.7))
            frame.lighting.key.w *= tremor
            frame.lighting.rim.w *= 1 + (tremor - 1) * 1.8
        }
        frame.grade.x += frame.lighting.ambient.w
        #if DEBUG
        if let inspection, inspection >= 15 { frame.grade.z = Float(inspection) }
        if let plate {
            if plate == 0 { frozenFrame = frame }
            if let frozenFrame { frame = frozenFrame }
            frame.grade.z = pass == .monochrome ? 0 : Float(pass.rawValue)
            if plate >= 21 { frame.grade.z = Float(plate - 6) } // diffuse, specular, wireframe, tangent
        } else if frozenFrame != nil {
            frozenFrame = nil
            resetSimulation = true
        }
        #endif
        if graphics.wantsBackgrounds { previewBackground(command, source: frame) }
        // Anime already includes material-aware contact. Avoid a second
        // unmasked screenContact multiplication over the eyes and cheeks.
        frame.effects.y = min(2.4, frame.effects.y * 0.8)
        let mapPass=MTLRenderPassDescriptor()
        mapPass.depthAttachment.texture=shadowMap
        mapPass.depthAttachment.loadAction = .clear
        mapPass.depthAttachment.storeAction = .store
        mapPass.depthAttachment.clearDepth=1
        let scene=MTLRenderPassDescriptor()
        scene.colorAttachments[0].texture=sceneColor
        scene.colorAttachments[0].loadAction = .clear
        scene.colorAttachments[0].storeAction = .store
        scene.colorAttachments[0].clearColor=MTLClearColorMake(0,0,0,0)
        scene.depthAttachment.texture=sceneDepth
        scene.depthAttachment.loadAction = .clear
        let hasParticles = live && frame.grade.z == 0 && performance?.hasEffects == true
        let needsDepth = options.ao == 3 || options.aa == 3 || hasParticles
        scene.depthAttachment.storeAction = needsDepth ? .store : .dontCare
        scene.depthAttachment.clearDepth=1
        slot.write(&frame)
        let surfaces = CompanionSurfacePass(constants: slot.uniforms, depth: depth, transparentDepth: transparentDepth,
                                            sampler: sampler, graphics: graphics)
        let materialPipeline = localRays == nil ? art.anime : (rayPortrait ?? art.anime)
        guard let background = lightField(command,frame:&frame),
              surfaces.encode(command,pass:mapPass,asset:asset,state:shadows,frame:&frame,shadow:nil,rays:nil,art:art)
        else { lightStamp=nil; resetSimulation=true; return }
        do {
            // Size in internal pixels scales with the final upsample ratio.
            // Zooming changes the coverage of the mesh, never the nib size.
            let size = min(2.5, max(0.46, frame.screen.y / 1480))
            var stage: Float = 5
            #if DEBUG
            if let plate, (16...20).contains(plate) { stage = Float(plate - 16) }
            #endif
            art.profile.palette.camera = [size, Float(options.hair), stage, 0]
            art.profile.palette.headUp = frame.headUp
            guard let visibility = art.prepare(sceneDepth, writableEdges: localRays != nil && rayContour != nil),
                  surfaces.encode(command, pass: visibility, asset: asset, state: art.visibility, frame: &frame,
                                shadow: shadowMap, rays: nil, art: art, visibility: true),
                  art.illuminate(command, depth: sceneDepth, frame: &frame)
            else { lightStamp=nil; resetSimulation=true; degradedUntil=time+8; return }
        }
        if let mesh = localRays, let rayContour,
           !art.traceContour(command, state: rayContour, mesh: mesh, depth: sceneDepth,
                             constants: slot.uniforms, viewProjection: frame.viewProjection) {
            localRays = nil
            disableRays(device)
        }
        guard surfaces.encode(command,pass:scene,asset:asset,state:materialPipeline,frame:&frame,
                            shadow:shadowMap,rays:rayPortrait == nil ? nil : localRays,
                            pixelsPerMeter:Float(sceneColor.height) / span,art:art)
        else { lightStamp=nil; resetSimulation=true; return }
        // Render into the same linear, premultiplied target as the avatar.
        // The particle pass samples the resolved geometry depth, never UI depth.
        if hasParticles {
            performance?.encode(command, frame: frame, bones: animation.bones, color: sceneColor,
                                depth: sceneDepth, background: background, settings: graphics.effects,
                                quality: min(options.animation, 4 - budget.load), reduced: reduced)
        }
        let hdr = resolve(command,current:sceneColor,depth:sceneDepth,camera:frame.viewProjection,scene:sceneIndex)
        #if DEBUG
        if frame.grade.z >= 15 || holdPose { priorView = nil }
        #endif
        if frame.grade.z == 0 {
            dockMeter?.sample(command, frame: &frame, hdr: hdr, background: background, time: time, graphics: graphics)
        }
        // The live image, halo and transition into the character's film share one optical axis.
        companion.bond.center = 0.5 + previewShift * 0.5
        let journey = choosing || portal == nil ? nil : companion.bond.travel(dt, device: device, aspect: aspect, time: Float(duration))
        let bent = journey.flatMap { _ in portalTarget(device, like: drawable.texture) }
        let grade=MTLRenderPassDescriptor()
        grade.colorAttachments[0].texture = bent ?? drawable.texture
        grade.colorAttachments[0].loadAction = .dontCare
        grade.colorAttachments[0].storeAction = .store
        guard let output=command.makeRenderCommandEncoder(descriptor:grade) else {
            lightStamp=nil; priorView=nil; resetSimulation=true; return
        }
        output.label = "Focus, edge filtering and grade"
        output.setRenderPipelineState(composite)
        output.setFragmentTexture(hdr,index:0)
        output.setFragmentTexture(needsDepth ? sceneDepth : shadowMap,index:1)
        output.setFragmentTexture(background,index:2)
        output.setFragmentBuffer(slot.uniforms, offset: 0, index: 2)
        let viewport = graphics.glassRegions[0], caption = graphics.captionFrame
        var region = SIMD4<Float>.zero
        if !viewport.isEmpty && !caption.isEmpty {
            region = SIMD4(Float((caption.midX - viewport.minX) / viewport.width),
                           Float((caption.midY - viewport.minY) / viewport.height),
                           Float((caption.width / 2 + 22) / viewport.width),
                           Float((caption.height / 2 + 18) / viewport.height))
        }
        output.setFragmentBytes(&region, length: MemoryLayout<SIMD4<Float>>.stride, index: 3)
        let tip = asset.pinch(animation.bones).map { point -> SIMD2<Float> in
            let clip = frame.viewProjection * SIMD4(point, 1)
            return SIMD2(0.5 + clip.x / clip.w * 0.5, 0.5 - clip.y / clip.w * 0.5) - frame.rasterOffset
        }
        var glow = companion.bond.glow(dt, tip: tip, held: asset.motion.held, aspect: aspect)
        output.setFragmentBytes(&glow, length: MemoryLayout<CompanionBond.Glow>.stride, index: 4)
        output.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        output.endEncoding()
        if let journey, let bent, let portal {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            if let encoder = command.makeRenderCommandEncoder(descriptor: pass) {
                encoder.label = "Film portal"
                encoder.setRenderPipelineState(portal)
                encoder.setFragmentTexture(bent, index: 0)
                encoder.setFragmentTexture(journey.picture, index: 1)
                var uniforms = journey.portal
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CompanionFilm.Portal>.stride, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                encoder.endEncoding()
            }
            // The decoder may reuse a frame as soon as its wrapper is released.
            let owner = journey.owner
            command.addCompletedHandler { _ in withExtendedLifetime(owner) {} }
        } else { portalPage = nil }
        if !portraitQueued, !holdPose, frame.grade.z == 0, pass == .final || pass == .monochrome, time - lastPortrait >= 1.0 / 12,
           !reduced || companion.portrait.image == nil {
            lastPortrait = time
            let head = frame.viewProjection * (anchor + SIMD4<Float>(0,portrait ? 0 : companion.character == .ribbon ? 0.052 : 0.026,0,0))
            let center = SIMD2<Float>(0.5+head.x/head.w*0.5, 0.5-head.y/head.w*0.5) - frame.rasterOffset
            portraitQueued = encodePortrait(command, hdr: hdr, light: background, depth: needsDepth ? sceneDepth : shadowMap,
                                            frame: &frame, center: center, span: span * (portrait ? 1.18 : companion.character == .ribbon ? 0.68 : 0.84),
                                            aspect: aspect, pipeline: composite)
        }
        #if DEBUG
        if recordTouches, capturedContacts < 18, time - lastContactPhoto > 0.115,
           let sample = touch.contacts.first(where: { $0.active && $0.hit != nil }), let hit = sample.hit {
            lastContactPhoto = time
            capturedContacts += 1
            let name = "Touch-\(companion.character.id)-\(capturedContacts)-\(hit.body.rawValue).png"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            CompanionFrameProof.capture(drawable.texture, on: command, url: url)
        } else if let proof {
            proof.write(drawable.texture, on: command, index: sampleIndex - 1)
        } else if let bench {
            bench.sample(asset.motion, rig: asset.rig, pose: animation.bones, frame: drawable.texture,
                         command: command, index: sampleIndex - 1, cpuMS: motionMS)
        } else if let plate {
            let name = "Plate-" + companion.character.id + "-" + String(plate) + ".png"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            CompanionFrameProof.capture(drawable.texture, on: command, url: url)
        } else if introPoster, [32, 52].contains(sampleIndex) {
            let name = "Intro-\(companion.character.id)-\(sampleIndex).jpg"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            CompanionFrameProof.capture(drawable.texture, on: command, url: url)
        } else if recordArrival, let threshold = arrivalTimes.first, duration >= threshold {
            arrivalTimes.removeFirst()
            let name = "Arrival-\(companion.character.id)-\(Int(threshold * 1000)).jpg"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            print("Arrival sample", duration, "windows", companion.openANI.generatedWindows,
                  "engaged", behavior.arrival?.engaged == true, url.path)
            CompanionFrameProof.capture(drawable.texture, on: command, url: url)
        } else if !view.framebufferOnly, sampleIndex == 32 {
            let file = "Companion-" + companion.character.id + "-" + String(pass.rawValue) + ".png"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(file)
            CompanionFrameProof.capture(drawable.texture, on: command, url: url)
        }
        if measure {
            let index = sampleIndex
            command.addCompletedHandler { cb in
                print("YUNA_RENDER_MS",index,(cb.gpuEndTime-cb.gpuStartTime)*1000)
            }
        }
        #endif
        let actual = options
        let w = sceneColor.width, h = sceneColor.height
        let rays = localRays != nil
        command.addCompletedHandler { [weak self] buffer in
            let elapsed = buffer.gpuEndTime - buffer.gpuStartTime
            let completed = CACurrentMediaTime()
            let success = buffer.status == .completed
            DispatchQueue.main.async { [weak self] in
                guard let self, self.companion?.revision == self.revision else { return }
                if !success {
                    self.lightStamp = nil
                    self.resetSimulation = true
                    self.priorView = nil
                    if rays { self.disableRays(device) }
                    self.degradedUntil = completed + 8
                    return
                }
                if self.first {
                    self.first = false
                    self.companion?.shouldersOnly = portrait
                    self.companion?.staged = 1
                }
                if self.companion?.ready == false, self.unveils(at: completed, fps: preferred) { self.companion?.ready = true }
                self.frameCompleted(at: completed, gpu: elapsed, request: request, actual: actual,
                                    width: w, height: h, rays: rays, fpsLimit: preferred)
            }
        }
        // The surface reader holds one pending GPU job. Only enqueue it
        // when there are no remaining fallible encoders before commit.
        if !holdPose && !choosing {
            touch.sample(command, asset: asset, frame: frame, now: time, quality: touchQuality)
        }
        command.present(drawable)
        slot.releaseAfter(command)
        submitted = true
        command.commit()
        if rays { rayMesh?.didSubmit(on: command.commandQueue) }
    }
}

extension NativePortraitRenderer {
    private func portalTarget(_ device: MTLDevice, like drawable: MTLTexture) -> MTLTexture? {
        if let portalPage, portalPage.width == drawable.width, portalPage.height == drawable.height { return portalPage }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: drawable.pixelFormat, width: drawable.width,
                                                                  height: drawable.height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        portalPage = device.makeTexture(descriptor: descriptor)
        portalPage?.label = "Companion page behind the film"
        return portalPage
    }

    private func encodePortrait(_ command: MTLCommandBuffer, hdr: MTLTexture, light: MTLTexture,
                                depth: MTLTexture, frame: inout Frame, center: SIMD2<Float>,
                                span: Float, aspect: Float, pipeline: MTLRenderPipelineState) -> Bool {
        let size = 144
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
            width: size, height: size, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .renderTarget
        if portraitTile == nil { portraitTile = command.device.makeTexture(descriptor: descriptor) }
        guard let tile = portraitTile else { return false }
        tile.label = "Yuna identity crop"
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tile
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        // Keep the full square covered even on a narrow split view or a
        // close lens. Clamp its origin only when a face approaches the edge.
        let viewport = CompanionLens.avatarViewport(size: size, span: span, aspect: aspect, center: center)
        encoder.label = "Yuna avatar"
        encoder.setViewport(viewport)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(hdr,index:0)
        encoder.setFragmentTexture(depth,index:1)
        encoder.setFragmentTexture(light,index:2)
        encoder.setFragmentBytes(&frame,length:MemoryLayout<Frame>.stride,index:2)
        var noCaption = SIMD4<Float>.zero
        encoder.setFragmentBytes(&noCaption, length: MemoryLayout<SIMD4<Float>>.stride, index: 3)
        var noGlow = CompanionBond.Glow()
        encoder.setFragmentBytes(&noGlow, length: MemoryLayout<CompanionBond.Glow>.stride, index: 4)
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        encoder.endEncoding()
        command.addCompletedHandler { [weak self] buffer in
            guard buffer.status == .completed else {
                DispatchQueue.main.async { [weak self] in self?.portraitQueued = false }
                return
            }
            var pixels = Data(count: size*size*4)
            pixels.withUnsafeMutableBytes { data in
                tile.getBytes(data.baseAddress!, bytesPerRow: size*4,
                              from: MTLRegionMake2D(0,0,size,size), mipmapLevel: 0)
            }
            let info = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
            guard let provider = CGDataProvider(data: pixels as CFData),
                  let image = CGImage(width:size, height:size, bitsPerComponent:8, bitsPerPixel:32,
                    bytesPerRow:size*4, space:CGColorSpaceCreateDeviceRGB(), bitmapInfo:info,
                    provider:provider, decode:nil, shouldInterpolate:true, intent:.defaultIntent) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let model = self.companion, model.revision == self.revision else { return }
                self.portraitQueued = false
                let avatar = UIImage(cgImage: image)
                model.portrait.image = avatar
                #if DEBUG
                if self.exporting, self.exportIndex < 48 {
                    defer { self.exportIndex += 1 }
                    guard self.exportIndex >= 0 else { return }
                    let output = FileManager.default.temporaryDirectory.appendingPathComponent("Portraits")
                    let dir = output.appendingPathComponent(model.character.id)
                    if self.exportIndex == 0 {
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        try? avatar.pngData()?.write(to: output.appendingPathComponent(model.character.id + ".png"))
                    }
                    let frame = String(format: "%02d.jpg", self.exportIndex)
                    try? avatar.jpegData(compressionQuality: 0.88)?.write(to: dir.appendingPathComponent(frame))
                    if self.exportIndex == 47, let i = CompanionCharacter.installed.firstIndex(of: model.character),
                       i + 1 < CompanionCharacter.installed.count {
                        model.select(CompanionCharacter.installed[i + 1])
                    }
                }
                #endif
            }
        }
        return true
    }
}
