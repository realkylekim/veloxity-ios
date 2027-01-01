import Metal
import XCTest
@testable import Veloxity

final class CompanionGraphicsTests: XCTestCase {
    func testGeneratedTravelKeepsSmallSwayAndTracksLargeStepsAtAnyFrameRate() {
        var camera = CompanionStage.TravelCamera()
        XCTAssertEqual(camera.advance(head: [0.018, -0.04], width: 0.52, dt: 0.1), .zero)
        var fast = camera
        for _ in 0..<30 { _ = camera.advance(head: [0.38, -0.2], width: 0.52, dt: 1.0 / 30) }
        for _ in 0..<60 { _ = fast.advance(head: [0.38, -0.2], width: 0.52, dt: 1.0 / 60) }
        XCTAssertEqual(camera.offset.x, fast.offset.x, accuracy: 1e-5)
        XCTAssertEqual(camera.offset.y, fast.offset.y, accuracy: 1e-5)
        XCTAssertEqual(camera.offset.x, 0.354, accuracy: 0.003)
        XCTAssertEqual(camera.offset.y, -0.12, accuracy: 0.003)
        let release = camera.advance(head: nil, width: 0.52, dt: 1.0 / 30)
        XCTAssertGreaterThan(release.x, 0.25)
        for _ in 0..<60 { _ = camera.advance(head: nil, width: 0.52, dt: 1.0 / 60) }
        XCTAssertEqual(camera.offset.x, 0, accuracy: 0.002)
    }

    #if DEBUG
    func testStageValidationPipelines() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let root = try XCTUnwrap(Bundle.main.resourceURL).appendingPathComponent("CompanionAssets")
        for failure in try CompanionStage.validationFailures(device, root: root) {
            XCTFail(failure)
        }
    }
    #endif

    @MainActor
    func testFrameSlotRejectsReuseUntilSubmissionCompletes() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let command = try XCTUnwrap(queue.makeCommandBuffer())
        let slot = try CompanionFrameSlot(device: device)
        XCTAssertTrue(slot.acquire())
        XCTAssertFalse(slot.acquire())
        slot.release() // A frame discarded before any encoding.
        XCTAssertTrue(slot.acquire())
        slot.releaseAfter(command)
        XCTAssertFalse(slot.acquire())
        command.commit()
        command.waitUntilCompleted()
        XCTAssertEqual(command.status, .completed)
        XCTAssertTrue(slot.acquire())
        slot.release()
    }

    func testBundledPortraitAndWindowPipelinesCompile() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let root = try XCTUnwrap(Bundle.main.resourceURL).appendingPathComponent("CompanionAssets")
        let source = try CompanionStage.shaderSource(in: root)
        let library = try device.makeLibrary(source: source, options: nil)
        func check(_ vertex: String, _ fragment: String, color: MTLPixelFormat, depth: Bool) throws {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = try XCTUnwrap(library.makeFunction(name: vertex))
            descriptor.fragmentFunction = try XCTUnwrap(library.makeFunction(name: fragment))
            descriptor.colorAttachments[0].pixelFormat = color
            if depth { descriptor.depthAttachmentPixelFormat = .depth32Float }
            _ = try device.makeRenderPipelineState(descriptor: descriptor)
        }
        try check("companionCompositeVertex", "companionSceneCard", color: .rgba8Unorm, depth: false)
        try check("companionCompositeVertex", "companionWindowLight", color: .rgba16Float, depth: false)
        try check("companionShadowVertex", "companionCutoutShadow", color: .invalid, depth: true)
        try check("companionPortraitVertex", "companionPaintedFragment", color: .rgba16Float, depth: true)
        try check("companionPortraitVertex", "companionPortraitFragment", color: .rgba16Float, depth: true)
        try check("companionPortraitVertex", "companionVisibilityFragment", color: .rgba8Unorm, depth: true)
        try check("companionCompositeVertex", "companionRimFragment", color: .rgba8Unorm, depth: false)
        try check("companionInkVertex", "companionAnimeFragment", color: .rgba16Float, depth: true)
        let probe = try XCTUnwrap(library.makeFunction(name: "companionPrefilterStage"))
        _ = try device.makeComputePipelineState(function: probe)
        let materials = try XCTUnwrap(library.makeFunction(name: "companionAnimeFragment"))
        XCTAssertGreaterThan(materials.makeArgumentEncoder(bufferIndex: 6).encodedLength, 0)
        try check("companionCompositeVertex", "companionCompositeFragment", color: .bgra8Unorm, depth: false)
    }

    func testSceneLightingUsesLinearPrimariesAndBlendsBeforeExposure() {
        let sunset = CompanionStage.profile([1,0,0,0,0,0,0,0], night: 0)
        let moon = CompanionStage.profile([0,0,0,1,0,0,0,0], night: 1)
        let mid = CompanionStage.profile([0.5,0,0,0.5,0,0,0,0], night: 1)
        XCTAssertEqual(MemoryLayout<CompanionStage.SceneLightingProfile>.stride, 9 * 16)
        XCTAssertEqual(moon.key.x, 0.571125, accuracy: 0.0001)
        XCTAssertEqual(moon.key.z, 1, accuracy: 0.0001)
        XCTAssertGreaterThan(sunset.key.x, sunset.key.z)
        XCTAssertLessThan(moon.ambient.w, sunset.ambient.w)
        let dusk = CompanionStage.profile([1,0,0,0,0,0,0,0], night: 1)
        XCTAssertEqual(mid.key, (dusk.key + moon.key) * 0.5)
        XCTAssertEqual(mid.fill, (dusk.fill + moon.fill) * 0.5)
        XCTAssertEqual(mid.shadow, (dusk.shadow + moon.shadow) * 0.5)
        XCTAssertEqual(mid.ambient, (dusk.ambient + moon.ambient) * 0.5)
        XCTAssertLessThan(moon.shY.x, moon.shY.z)
    }

    func testEverySceneHasItsOwnDayAndNight() {
        for scene in CompanionStage.backgrounds.indices {
            var weights = SIMD8<Float>.zero
            weights[scene] = 1
            let day = CompanionStage.profile(weights, night: 0), night = CompanionStage.profile(weights, night: 1)
            let name = CompanionStage.backgrounds[scene]
            XCTAssertNotEqual(day.key, night.key, name)
            XCTAssertGreaterThan(day.ambient.x + day.ambient.y, night.ambient.x + night.ambient.y, name)
            for look in [day, night] {
                // Shadows carry a hue, and a rim always outshines the fill.
                let shade = SIMD3(look.shadow.x, look.shadow.y, look.shadow.z)
                XCTAssertGreaterThan(shade.max() / shade.min(), 1.4, name)
                XCTAssertGreaterThan(look.rim.w, look.fill.w, name)
            }
            // A system switch must not swing a shadow across the face.
            let a = CompanionStage.lights(scene, night: 0), b = CompanionStage.lights(scene, night: 1)
            // Only candlelight moves, to the side its flames stand on.
            if scene == CompanionPreferences.candlelight {
                XCTAssertLessThan(b.key.x * a.key.x, 0, name)
                XCTAssertLessThan(b.window.x * a.window.x, 0, name)
            } else {
                XCTAssertEqual(a.key, b.key, name)
                XCTAssertEqual(a.window, b.window, name)
            }
            // The quiet presets put nothing between her and the lens.
            let quiet = ["goldenHour", "blueHour", "rain"].contains(name)
            XCTAssertEqual(CompanionStage.air(weights, night: 1).x == 0, quiet || name == "candlelight", name)
            XCTAssertEqual(CompanionStage.air(weights, night: 0).x == 0, quiet, name)
        }
    }

    func testHourFollowsTheSystemUnlessTheAppChose() {
        XCTAssertFalse(CompanionStage.isNight(chosen: nil, system: .light))
        XCTAssertTrue(CompanionStage.isNight(chosen: "System", system: .dark))
        XCTAssertFalse(CompanionStage.isNight(chosen: "Light", system: .dark))
        XCTAssertTrue(CompanionStage.isNight(chosen: "Dark", system: .light))
        var hour = CompanionDaylight()
        // Opens in the right light, then crosses without a jump.
        XCTAssertEqual(hour.advance(dark: true, delta: 0, reduced: false), 1)
        var last: Float = 1
        for _ in 0..<40 {
            let next = hour.advance(dark: false, delta: 1 / 60, reduced: false)
            XCTAssertLessThanOrEqual(next, last)
            XCTAssertLessThan(last - next, 0.05)
            last = next
        }
        let turned = hour.advance(dark: true, delta: 0, reduced: false)
        XCTAssertEqual(turned, last, accuracy: 0.0001)
        XCTAssertEqual(hour.advance(dark: true, delta: 2, reduced: false), 1)
    }

    func testSpeechReducesSecondaryPassesBeforePortraitDetail() {
        var budget = CompanionBudget()
        budget.sample(at: 0, resources: .init(), speech: true, inference: false,
                      gpuSeconds: 0.008, frameSeconds: 1 / 60, fps: 60)
        let options = CompanionOptions.preset(.ultra)
        let first = budget.apply(to: options, dynamic: true, adaptive: true)
        XCTAssertEqual(first.scale, options.scale)
        XCTAssertEqual(first.facial, options.facial)
        XCTAssertEqual(first.hair, options.hair)
        XCTAssertLessThan(first.shadow, options.shadow)
        XCTAssertLessThan(first.volume, options.volume)
    }

    func testRenderMenuKeysExistInEveryShippedVoiceCatalog() throws {
        let root = try XCTUnwrap(Bundle.main.resourceURL)
        let panel = ["scene", "halloween", "renderPass", "adjustLights", "help", "tab.scene", "tab.display",
                     "tab.lighting", "tab.simulation", "tab.live"]
        let effects = ["tab.effects", "effects", "effects.style", "effects.density", "effects.glow",
                       "effects.motion", "effects.symbols", "effects.help", "effects.preview", "effects.emotion",
                       "effects.transition", "effects.intensity", "effects.replay", "effects.gpu", "effects.particles"]
        let emotionNames = CompanionEmotion.allCases.map { "emotion." + $0.rawValue }
        let modes = CompanionEmotionStyle.allCases.map(\.rawValue)
        let render = CompanionStage.backgrounds + CompanionPass.allCases.map(\.key)
        let options = panel + render + effects + emotionNames + modes
        let keys = options.map { "companion.graphics." + $0 } +
            ["companion.switchCamera", "companion.retake", "companion.closeCamera", "companion.dismissAttachments"]
        for locale in SupportedLocale.allCases {
            let url = root.appendingPathComponent(locale.rawValue + ".lproj/Voice.strings")
            let strings = try PropertyListDecoder().decode([String: String].self, from: Data(contentsOf: url))
            for key in keys {
                let value = try XCTUnwrap(strings[key], "\(locale.rawValue) / \(key)")
                XCTAssertFalse(value.isEmpty || value == key, "\(locale.rawValue) / \(key)")
            }
        }
    }

    func testScalingAppliesAfterLongEdgeCapAndPreservesAspect() {
        var options = CompanionOptions(resolution: 1440, scale: 0.75)
        let vertical = options.targetSize(CGSize(width: 1200, height: 2400))
        XCTAssertEqual(vertical.width, 540)
        XCTAssertEqual(vertical.height, 1080)
        options.resolution = 0
        let horizontal = options.targetSize(CGSize(width: 2400, height: 1200))
        XCTAssertEqual(horizontal.width, 1800)
        XCTAssertEqual(horizontal.height, 900)
    }

    func testThermalPressureAndIndependentRecovery() {
        var policy = CompanionBudget()
        let base = CompanionOptions.preset(.cinematic)
        policy.sample(at: 0, resources: CompanionResources(thermal: .critical), speech: false,
                      inference: false, gpuSeconds: nil, frameSeconds: nil, fps: 60)
        XCTAssertEqual(policy.load, 4)
        let scaled = policy.apply(to: base, dynamic: true, adaptive: false)
        XCTAssertLessThan(scaled.scale, base.scale)
        XCTAssertEqual(scaled.shadow, base.shadow)
        XCTAssertEqual(scaled.rayTracing, base.rayTracing)
        XCTAssertEqual(scaled.simHz, base.simHz)
        XCTAssertEqual(scaled.iterations, base.iterations)
        let reduced = policy.apply(to: base, dynamic: false, adaptive: true)
        XCTAssertEqual(reduced.scale, base.scale)
        XCTAssertLessThan(reduced.shadow, base.shadow)
        XCTAssertFalse(reduced.rayTracing)
        XCTAssertEqual(reduced.simHz, 30)
        XCTAssertEqual(reduced.iterations, 2)
        for key in [\CompanionOptions.hairPhysics, \.softBody, \.cloth, \.collisions, \.animation, \.facial] {
            XCTAssertEqual(reduced[keyPath: key], 1)
            XCTAssertEqual(scaled[keyPath: key], base[keyPath: key])
        }
        // Critical system pressure still imposes the safety FPS ceiling.
        // Manual resolution and quality must survive that temporary cap.
        var thermallyLimited = base
        thermallyLimited.fps = 24
        XCTAssertEqual(policy.apply(to: base, dynamic: false, adaptive: false), thermallyLimited)
        for second in 1...10 {
            policy.sample(at: Double(second), resources: CompanionResources(), speech: false,
                          inference: false, gpuSeconds: 0.005, frameSeconds: 1/60, fps: 60)
            if second == 2 { XCTAssertEqual(policy.load, 4) }
            if second == 3 { XCTAssertEqual(policy.load, 3) }
        }
        XCTAssertEqual(policy.apply(to: base, dynamic: true, adaptive: true), base)
    }

    func testTransientHitchAndSustainedGPUOrInferenceLoad() {
        var policy = CompanionBudget()
        func sample(_ time: Double, _ gpu: Double, inference: Bool = false) {
            policy.sample(at: time, resources: CompanionResources(), speech: false, inference: inference,
                          gpuSeconds: gpu, frameSeconds: 1/60, fps: 60)
        }
        sample(0, 0.025)
        sample(1, 0.005)
        XCTAssertEqual(policy.load, 0)
        sample(2, 0.020)
        sample(3, 0.020)
        XCTAssertEqual(policy.load, 1)
        sample(4, 0.010, inference: true)
        XCTAssertEqual(policy.load, 2)
        XCTAssertEqual(CompanionResources(headroomMB: 190).recommended(family: 9, physicalGB: 8), .low)
        XCTAssertEqual(CompanionResources(headroomMB: 2500).recommended(family: 9, physicalGB: 8), .ultra)
    }

    @MainActor func testCustomSettingsSurviveRoundTripAndAreSanitized() throws {
        let suite = "companion.test." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let first = CompanionGraphics(defaults: store)
        first.settings = CompanionPreferences(scene: 2, quality: .custom, dynamicResolution: false,
                                              adaptiveQuality: true, custom: .preset(.cinematic))
        let second = CompanionGraphics(defaults: store)
        XCTAssertEqual(first.settings, second.settings)
        XCTAssertFalse(second.options.rayTracing)
        XCTAssertTrue(second.settings.custom.rayTracing)
        second.settings.scene = 100
        second.settings.custom.shadow = -1
        second.settings.custom.scale = 4
        let safe = CompanionGraphics(defaults: store)
        XCTAssertEqual(safe.settings.scene, CompanionPreferences.candlelight)
        XCTAssertEqual(CompanionStage.backgrounds[CompanionPreferences().scene], "candlelight")
        XCTAssertEqual(safe.options.scale, 1.25)
        XCTAssertEqual(safe.options.shadow, 1536)
    }

    func testLightingSurvivesPresetsAndClampsUnsafeValues() throws {
        var preferences = CompanionPreferences()
        preferences.lighting.azimuth = -50
        preferences.lighting.kelvin = 9200
        preferences.lighting.fill = -.infinity
        preferences.lighting.exposure = -1
        preferences.quality = .low
        preferences.validate()
        let data = try JSONEncoder().encode(preferences)
        let result = try JSONDecoder().decode(CompanionPreferences.self, from: data)
        XCTAssertEqual(result.lighting.fill, CompanionLighting().fill)
        XCTAssertEqual(result.lighting.kelvin, 8500)
        XCTAssertEqual(result.lighting.azimuth, -50)
        XCTAssertEqual(result.lighting.exposure, -1)
    }

    func testRenderViewsMatchShaderIDsAndAvailablePipelines() {
        XCTAssertEqual(CompanionPass.allCases.map(\.rawValue), Array(0...14))
        XCTAssertEqual(CompanionPass.monochrome.rawValue, 8)
        let common: [CompanionPass] = [.final, .baseColor, .normals, .direct, .indirect, .visibility, .roughness, .materials]
        let stylized = common + [.depth, .rim, .outline, .bands, .ramp, .flow]
        XCTAssertEqual(CompanionPass.animeViews, stylized)
    }

    @MainActor func testQualityChangesDoNotSaveDiagnostics() throws {
        let suite = "companion.style." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let graphics = CompanionGraphics(defaults: store, arguments: [])
        graphics.settings.quality = .low
        graphics.pass = .normals
        graphics.composerIsBright = true
        let restored = CompanionGraphics(defaults: store, arguments: [])
        XCTAssertEqual(restored.settings.quality, .low)
        XCTAssertEqual(restored.pass, .final)
        XCTAssertFalse(restored.composerIsBright)
    }

    #if DEBUG
    @MainActor func testLiveNPRTuningIsAtomicAndRestoresTheCurrentLook() throws {
        let tuner = CompanionArtTuner(arguments: [])
        var art = CompanionArt(.lumine)
        XCTAssertNil(tuner.update(&art, look: .lumine, time: 0))
        let originalFace = art.brushes[2].highlights
        let snapshot = #"{"pass":16,"palette":{"rim":[3,0.2,1.3,0.25]},"brushes":{"6":{"highlights":[0.38,0.11,0.05,-0.08]}}}"#
        try tuner.apply(Data(snapshot.utf8), to: &art, look: .lumine)
        XCTAssertEqual(tuner.pass, 16)
        XCTAssertEqual(art.palette.rim, [3, 0.2, 1.3, 0.25])
        XCTAssertEqual(art.brushes[6].highlights, [0.38, 0.11, 0.05, -0.08])
        XCTAssertEqual(art.brushes[2].highlights, originalFace)
        for invalid in [
            #"{"pass":15,"palette":{"warm":[1,0.5,0.2,0.6]},"brushes":{"6":{"shade":[0.2,0.1,0.9,0.2]}}}"#,
            #"{"pass":19}"#, #"{"pass":true}"#, #"{"palette":{"camera":[1,0,0,0]}}"#,
            #"{"brushes":{"12":{}}}"#, #"{"brushes":{"1":{"edge":[1,2,3]}}}"#,
            #"{"palette":{"rim":[1,1,1,1]}}"#, #"{"palette":{"key":[true,1,1,1]}}"#, "{"
        ] {
            XCTAssertThrowsError(try tuner.apply(Data(invalid.utf8), to: &art, look: .lumine))
            XCTAssertEqual(tuner.pass, 16)
            XCTAssertEqual(art.palette.rim.x, 3)
            XCTAssertEqual(art.brushes[6].highlights.x, 0.38)
        }
        for value in 17...18 {
            try tuner.apply(Data("{\"pass\":\(value)}".utf8), to: &art, look: .lumine)
            XCTAssertEqual(tuner.pass, value)
        }
        try tuner.apply(Data(#"{"pass":15}"#.utf8), to: &art, look: .lumine)
        XCTAssertEqual(tuner.pass, 15)
        XCTAssertEqual(art.palette.rim, CompanionArt(.lumine).palette.rim)
        try tuner.apply(Data("{}".utf8), to: &art, look: .ribbon)
        XCTAssertNil(tuner.pass)
        XCTAssertEqual(art.brushes[6].highlights, CompanionArt(.ribbon).brushes[6].highlights)
    }

    @MainActor func testCaptureArgumentsOverrideOnlyThisSession() throws {
        let suite = "companion.capture." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        func launch(_ args: String...) -> CompanionGraphics { CompanionGraphics(defaults: store, arguments: args) }
        store.set(0, forKey: "companion.renderStyle.v1")
        let capture = launch("-companion-style", "0", "-companion-pass", "10")
        XCTAssertEqual(capture.pass, .rim)
        XCTAssertEqual(launch("-companion-pass", "10").pass, .rim)
        XCTAssertEqual(launch("-companion-pass", "8").pass, .final)
        XCTAssertEqual(launch("-companion-pass").pass, .final)
    }
    #endif

    func testLightPresetsShareAKeyAndBacklightDirection() {
        let rigs = [Float(0), 1].flatMap { hour in
            CompanionStage.backgrounds.indices.map { CompanionStage.lights($0, night: hour) }
        }
        // Sixteen lights, none of them a copy of another.
        XCTAssertEqual(Set(rigs.map { $0.windowColor }).count, CompanionStage.backgrounds.count * 2)
        for rig in rigs {
            XCTAssertGreaterThan(rig.key.x * rig.window.x, 0)
            XCTAssertLessThan(rig.fill.x * rig.key.x, 0)
            XCTAssertGreaterThan(rig.key.z, 0)
            XCTAssertLessThan(rig.window.z, 0)
            XCTAssertGreaterThan(rig.bounce.min(), 0)
        }
        XCTAssertGreaterThan(rigs[0].windowColor.x, rigs[0].windowColor.z)
    }

    func testChangingBackgroundDuringFadePreservesVisibleLight() {
        var ramp = CompanionMoodTransition()
        XCTAssertEqual(ramp.advance(to: 1, delta: 0, reduced: false), [0,1,0,0,0,0,0,0])
        let halfway = ramp.advance(to: 3, delta: 0.43, reduced: false)
        XCTAssertEqual(halfway, [0,0.5,0,0.5,0,0,0,0])
        let mixed = CompanionStage.blendedLights(halfway, night: 1)
        XCTAssertEqual(mixed.keyColor, (CompanionStage.lights(1, night: 1).keyColor + CompanionStage.lights(3, night: 1).keyColor) * 0.5)
        XCTAssertEqual(ramp.advance(to: 2, delta: 0, reduced: false), halfway)
        for i in 0..<80 {
            let w = ramp.advance(to: (i / 8) % CompanionStage.backgrounds.count, delta: 1 / 60, reduced: false)
            XCTAssertGreaterThanOrEqual(w.min(), 0)
            XCTAssertEqual(w.sum(), 1, accuracy: 0.00001)
        }
        XCTAssertEqual(ramp.advance(to: 3, delta: 0.2, reduced: true), [0,0,0,1,0,0,0,0])
    }

    @MainActor func testAllBackgroundsPersistAndBlendWithTheirOwnLightRig() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let graphics = CompanionGraphics(defaults: defaults, arguments: [])
        var transition = CompanionMoodTransition()
        for scene in CompanionStage.backgrounds.indices {
            graphics.settings.scene = scene
            XCTAssertEqual(CompanionGraphics(defaults: defaults, arguments: []).settings.scene, scene)
            let weights = transition.advance(to: scene, delta: 1, reduced: false)
            XCTAssertEqual(weights[scene], 1)
            XCTAssertEqual(CompanionStage.blendedLights(weights, night: 1).windowColor, CompanionStage.lights(scene, night: 1).windowColor)
        }
    }

    @MainActor func testHalloweenSelectionPersists() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let graphics = CompanionGraphics(defaults: defaults, arguments: [])
        graphics.settings.scene = 3
        let restored = CompanionGraphics(defaults: defaults, arguments: [])
        XCTAssertEqual(restored.settings.scene, 3)
    }

    func testSoftLightBufferHasBoundedCostAndFollowsAspect() {
        for size in [CGSize(width: 1179, height: 2556), CGSize(width: 2752, height: 2064)] {
            let (width,height) = CompanionStage.lightSize(size)
            XCTAssertLessThanOrEqual(max(width,height), 384)
            for detail in 0...3 {
                let (w, h) = CompanionStage.lightSize(size, detail: detail)
                XCTAssertEqual(max(w,h), 384 + 192 * min(detail, 2))
                XCTAssertEqual(Double(w) / Double(h), size.width / size.height, accuracy: 0.01)
            }
            XCTAssertEqual(Double(width)/Double(height),size.width/size.height,accuracy:0.01)
            // Flames and drops get a finer backdrop that shrinks under load.
            let steps = (0...2).map { CompanionStage.lightSize(size, detail: $0, fine: true) }
            XCTAssertEqual(steps.map { max($0.0, $0.1) }.sorted(by: >), steps.map { max($0.0, $0.1) })
            XCTAssertLessThanOrEqual(max(steps[0].0, steps[0].1), 1344)
            XCTAssertGreaterThan(max(steps[2].0, steps[2].1), 576)
        }
    }

    func testRecommendationRequiresStableHeadroomAndRestoresOnePresetAtATime() {
        var recommendation = CompanionRecommendation()
        func sample(_ time: Double, _ headroom: Int, warning: Bool = false) -> CompanionQuality {
            recommendation.sample(at: time, resources: CompanionResources(headroomMB: headroom, warning: warning),
                                  family: 9, physicalGB: 8)
        }
        XCTAssertEqual(sample(0, 2300), .ultra)
        XCTAssertEqual(sample(1, 1700), .high)
        XCTAssertEqual(sample(2, 1820), .high)
        XCTAssertEqual(sample(8, 1820), .high)
        XCTAssertEqual(sample(9, 2300, warning: true), .low)
        XCTAssertEqual(sample(10, 2300), .low)
        XCTAssertEqual(sample(14, 2300), .medium)
        XCTAssertEqual(sample(18, 2300), .high)
        XCTAssertEqual(sample(22, 2300), .ultra)
        XCTAssertEqual(CompanionResources(headroomMB: 2300, lowPower: true).recommended(family: 9, physicalGB: 8), .medium)
        XCTAssertEqual(CompanionResources(headroomMB: 2300).recommended(family: 7, physicalGB: 6), .high)
        XCTAssertEqual(CompanionResources(headroomMB: 2300).recommended(family: 9, physicalGB: 3), .low)
    }

    func testAutomaticKeepsDisabledControlsFixedOnRecommendationChange() {
        let initial = CompanionOptions.preset(.ultra)
        let lower = CompanionOptions.preset(.low)
        XCTAssertEqual(initial.following(.low, dynamic: true, adaptive: true), lower)
        XCTAssertEqual(initial.following(.low, dynamic: false, adaptive: false), initial)
        let scaled = initial.following(.low, dynamic: true, adaptive: false)
        XCTAssertEqual(scaled.scale, lower.scale)
        XCTAssertEqual(scaled.resolution, lower.resolution)
        XCTAssertEqual(scaled.shadow, initial.shadow)
        XCTAssertEqual(scaled.fps, initial.fps)
        let reduced = initial.following(.low, dynamic: false, adaptive: true)
        XCTAssertEqual(reduced.scale, initial.scale)
        XCTAssertEqual(reduced.resolution, initial.resolution)
        XCTAssertEqual(reduced.textures, lower.textures)
    }

    func testSustainedVoiceMemoryAndGPUAdaptationDoNotIncreaseManualSettings() {
        var budget = CompanionBudget()
        let base = CompanionOptions(fps: 24, aa: 0, gi: 0, ao: 0, scale: 0.5)
        budget.sample(at: 0, resources: .init(), speech: true, inference: false,
                      gpuSeconds: nil, frameSeconds: nil, fps: 24)
        XCTAssertEqual(budget.load, 1)
        budget.sample(at: 1, resources: .init(headroomMB: 570), speech: false, inference: false,
                      gpuSeconds: nil, frameSeconds: nil, fps: 24)
        XCTAssertGreaterThanOrEqual(budget.load, 2)
        budget.sample(at: 2, resources: .init(warning: true), speech: false, inference: false,
                      gpuSeconds: nil, frameSeconds: nil, fps: 24)
        let reduced = budget.apply(to: base, dynamic: true, adaptive: true)
        XCTAssertEqual(reduced.aa, 0)
        XCTAssertEqual(reduced.gi, 0)
        XCTAssertEqual(reduced.ao, 0)
        XCTAssertEqual(reduced.fps, 24)
        XCTAssertLessThan(reduced.textures, base.textures)
        for time in 3...10 {
            budget.sample(at: Double(time), resources: .init(), speech: false, inference: false,
                          gpuSeconds: 0.037, frameSeconds: 1/24, fps: 24)
        }
        XCTAssertEqual(budget.load, 4)
    }

    @MainActor func testDisplayAndRayConstraintsLeaveSavedRequestIntact() throws {
        let suite = "companion.test." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let graphics = CompanionGraphics(defaults: store)
        let request = CompanionOptions(fps: 120, rayTracing: true)
        graphics.settings = CompanionPreferences(quality: .custom, custom: request)
        XCTAssertEqual(graphics.options.fps, 60)
        XCTAssertFalse(graphics.options.rayTracing)
        XCTAssertEqual(graphics.requestedOptions, request)
        graphics.updateDisplay(120)
        XCTAssertEqual(graphics.options.fps, 120)
        graphics.recommend(.init(headroomMB: 1234))
        graphics.report(.init())
        XCTAssertEqual(graphics.telemetry.availableMB, 1234)
        graphics.recommend(.init(headroomMB: 0))
        graphics.report(.init())
        XCTAssertNil(graphics.telemetry.availableMB)
        XCTAssertEqual(CompanionGraphics(defaults: store).settings.custom, request)
    }

    func testOptionsAreSafeBeforeAnyGPUAllocation() {
        var invalid = CompanionOptions(resolution: -1, fps: 240, aa: 7, textures: 42, anisotropy: 3,
                                       shadow: 20480, gi: -1, ao: 9, volume: 99, reflections: -2,
                                       dof: 4, hair: -8, skin: -1, scale: .nan, rayTracing: true)
        invalid.validate()
        XCTAssertEqual(invalid, CompanionOptions(aa: 3, gi: 0, ao: 3, volume: 3, reflections: 0,
                                               dof: 1, hair: 0, skin: 0, rayTracing: true))
        XCTAssertEqual(invalid.targetSize(CGSize(width: 9600, height: 4800)).width, 5120)
        XCTAssertEqual(invalid.targetSize(.zero).height, 32)
        for quality in CompanionQuality.allCases {
            var preset = CompanionOptions.preset(quality)
            preset.validate()
            XCTAssertEqual(preset, .preset(quality))
        }
    }

    @MainActor func testBackgroundDefocusStaysSubtleAcrossPresetsAndStoredSettings() throws {
        XCTAssertEqual(CompanionOptions.defocusRange, 0...1)
        for quality in CompanionQuality.allCases {
            let options = CompanionOptions.preset(quality)
            XCTAssertEqual(options.dof, quality == .low ? 0 : 1)
        }
        let suite = "companion.defocus." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let key = "companion.graphics.v1"
        let data = Data(#"{"scene":2,"quality":"custom","dynamicResolution":false,"adaptiveQuality":true,"custom":{"dof":3,"gi":3,"fps":24}}"#.utf8)
        store.set(data, forKey: key)
        let graphics = CompanionGraphics(defaults: store)
        XCTAssertEqual(graphics.settings.custom.dof, 1)
        XCTAssertEqual(graphics.options.dof, 1)
        XCTAssertEqual(graphics.settings.scene, 2)
        XCTAssertEqual(graphics.options.gi, 3)
        XCTAssertEqual(graphics.options.fps, 24)
        func storedValue() throws -> Int? {
            let bytes = try XCTUnwrap(store.data(forKey: key))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            return (object["custom"] as? [String: Any])?["dof"] as? Int
        }
        XCTAssertEqual(try storedValue(), 1)
        graphics.settings.custom.dof = -8
        XCTAssertEqual(graphics.requestedOptions.dof, 0)
        XCTAssertEqual(try storedValue(), 0)
        graphics.settings.custom.dof = 8
        XCTAssertEqual(try storedValue(), 1)
        XCTAssertEqual(CompanionGraphics(defaults: store).options.dof, 1)
    }

    func testSimulationValidationPreservesValidRatesAndBoundsCustomWork() {
        var options = CompanionOptions(hairPhysics: -1, softBody: 5, cloth: 0, collisions: 4,
                                       iterations: 9, simHz: 75, animation: -3, facial: 4)
        options.validate()
        XCTAssertEqual(options, CompanionOptions(hairPhysics: 1, softBody: 3, cloth: 1, collisions: 3,
                                                 iterations: 8, simHz: 60, animation: 1, facial: 3))
        for hz in [30, 60, 90, 120] {
            options.simHz = hz
            options.iterations = 0
            options.validate()
            XCTAssertEqual(options.simHz, hz)
            XCTAssertEqual(options.iterations, 2)
        }
    }

    func testCinematicRetainsHighRateSimulationAtFilmFrameRate() {
        let film = CompanionOptions.preset(.cinematic)
        XCTAssertEqual(film.aa, 3)
        XCTAssertEqual(film.fps, 30)
        XCTAssertEqual(film.simHz, 120)
        XCTAssertEqual(film.iterations, 8)
        let low = CompanionOptions.preset(.low)
        var budget = CompanionBudget()
        budget.sample(at: 0, resources: .init(), speech: false, inference: true,
                      gpuSeconds: nil, frameSeconds: nil, fps: low.fps)
        XCTAssertEqual(budget.apply(to: low, dynamic: false, adaptive: true), low)
        let limited = budget.apply(to: film, dynamic: false, adaptive: true)
        XCTAssertLessThan(limited.simHz, film.simHz)
        XCTAssertLessThan(limited.iterations, film.iterations)
        XCTAssertLessThan(limited.aa, film.aa)
    }

    func testRecoveryChecksGPUCostAtTheHigherFrameRate() {
        var budget = CompanionBudget()
        budget.sample(at: 0, resources: .init(), speech: false, inference: true,
                      gpuSeconds: nil, frameSeconds: nil, fps: 60)
        for t in 1...6 {
            budget.sample(at: Double(t), resources: .init(), speech: false, inference: false,
                          gpuSeconds: 0.018, frameSeconds: 1/30, fps: 30, requestedFPS: 60)
        }
        // 18 ms fits 30 Hz but would miss 60 Hz even before restoring more detail.
        XCTAssertEqual(budget.load, 2)
        for t in 7...9 {
            budget.sample(at: Double(t), resources: .init(), speech: false, inference: false,
                          gpuSeconds: 0.009, frameSeconds: 1/30, fps: 30, requestedFPS: 60)
        }
        XCTAssertEqual(budget.load, 1)
    }

    @MainActor func testLegacyPreferencesPreserveStudioLightAndCustomRendering() throws {
        let suite = "companion.test." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let legacy = """
        {"scene":2,"spatial":true,"quality":"custom","dynamicResolution":false,"adaptiveQuality":true,
         "custom":{"resolution":1440,"fps":24,"aa":2,"textures":1,"anisotropy":8,"shadow":2048,
                   "gi":3,"ao":2,"volume":1,"reflections":0,"dof":1,"hair":2,"skin":1,
                   "scale":0.75,"rayTracing":true}}
        """
        store.set(Data(legacy.utf8), forKey: "companion.graphics.v1")
        let graphics = CompanionGraphics(defaults: store)
        XCTAssertEqual(graphics.settings.scene, 2)
        XCTAssertEqual(graphics.settings.quality, .custom)
        XCTAssertFalse(graphics.settings.dynamicResolution)
        XCTAssertEqual(graphics.requestedOptions,
                       CompanionOptions(resolution: 1440, fps: 24, aa: 2, textures: 1, anisotropy: 8, shadow: 2048,
                                        gi: 3, ao: 2, volume: 1, reflections: 0, dof: 1, hair: 2, skin: 1,
                                        scale: 0.75, rayTracing: true))
        graphics.settings.scene = 1
        let data = try XCTUnwrap(store.data(forKey: "companion.graphics.v1"))
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(saved["spatial"])
        let custom = try XCTUnwrap(saved["custom"] as? [String: Any])
        XCTAssertEqual(custom["simHz"] as? Int, 60)
        XCTAssertEqual(custom["iterations"] as? Int, 4)
        XCTAssertEqual(CompanionGraphics(defaults: store).settings, graphics.settings)
    }
}

extension CompanionGraphicsTests {
    private func intent(_ id: Int, _ emotion: CompanionEmotion, intensity: Float = 0.94,
                        salience: Float = 0.98, direct: Bool = false, noEffect: Bool = false) -> CompanionEmotionIntent {
        CompanionEmotionIntent(id: id, emotion: emotion, intensity: intensity, confidence: 0.97,
                               salience: salience, noEffect: noEffect, direct: direct, affection: 0.9)
    }

    func testReopeningConversationRemembersRecentEffectsWithoutReplayingThem() {
        func perform(_ director: inout EmotionEffectDirector) -> [EffectTimeline] {
            director.advance(dt: 1/60, phase: "idle", emotion: "calm", intensity: 0,
                             context: .init(), settings: .init(), reduced: false, selecting: false,
                             intent: intent(1, .surprise, direct: true))
        }
        var original = EmotionEffectDirector()
        XCTAssertEqual(perform(&original).count, 1)
        var reopened = EmotionEffectDirector()
        reopened.resume(original.policy, elapsed: 2, style: .graceful)
        XCTAssertTrue(perform(&reopened).isEmpty)
        var later = EmotionEffectDirector()
        later.resume(original.policy, elapsed: 58, style: .graceful)
        XCTAssertEqual(perform(&later).count, 1)
    }

    func testEverydayEmotionChangesDoNotRequireEffects() {
        var director = EmotionEffectDirector()
        var context = MotionContext(style: .lively)
        context.beat = SpeechBeat(level: 0.86, emphasis: 1)
        for i in 0..<90 {
            let daily = intent(i / 30, .joy, salience: i < 30 ? 0.25 : 1, noEffect: i >= 30)
            let effects = director.advance(dt: 1/30, phase: "speaking", emotion: "warm", intensity: 0.9,
                                           context: context, settings: .init(), reduced: false, selecting: false, intent: daily)
            XCTAssertTrue(effects.isEmpty)
        }
        XCTAssertGreaterThan(director.state.valence, 0.25)
        XCTAssertEqual(director.expression, .joy)
        XCTAssertGreaterThan(director.expressionStrength, 0.35)

        // The delivery fallback must not inherit the previous gesture's peak.
        let peak = director.expressionStrength
        context.beat = nil
        for tick in 0..<60 {
            _ = director.advance(dt: 1/60, phase: "listening", emotion: "concerned", intensity: 0.9,
                                 context: context, settings: .init(), reduced: false, selecting: false, intent: nil)
            if tick == 0 {
                XCTAssertEqual(director.expression, .joy)
                XCTAssertGreaterThan(director.expressionStrength, 0.8 * peak)
            }
        }
        XCTAssertEqual(director.expression, .hurt)
        XCTAssertLessThan(director.expressionStrength, 0.30)
    }

    func testEffectsRespectSpeechTimingHysteresisAndBargeIn() throws {
        var director = EmotionEffectDirector()
        var context = MotionContext()
        let unexpected = intent(1, .surprise)
        func draw(_ input: CompanionEmotionIntent?, phase: String = "speaking") -> [EffectTimeline] {
            director.advance(dt: 1/60, phase: phase, emotion: "surprised", intensity: 1,
                             context: context, settings: .init(), reduced: false, selecting: false, intent: input)
        }
        context.beat = SpeechBeat()
        for _ in 0..<6 { XCTAssertTrue(draw(unexpected).isEmpty) }
        context.beat = SpeechBeat(level: 0.73, emphasis: 1)
        let start = try XCTUnwrap(draw(unexpected).first)
        XCTAssertEqual(start.emotion, .surprise)
        XCTAssertFalse(start.direct)
        XCTAssertEqual(start.age, 0)
        for _ in 0..<5 { XCTAssertEqual(draw(unexpected).first?.id, start.id) }

        let fading = try XCTUnwrap(draw(nil, phase: "listening").first)
        XCTAssertGreaterThan(fading.opacity, 0)
        for _ in 0..<36 { _ = draw(nil, phase: "listening") }
        XCTAssertTrue(draw(nil, phase: "listening").isEmpty)
        // The interrupted phrase must not replay when audio resumes.
        XCTAssertTrue(draw(unexpected).isEmpty)
        for i in 2...10 { XCTAssertTrue(draw(intent(i, .surprise)).isEmpty) }
        director.reset()
        XCTAssertTrue(draw(intent(10, .surprise)).isEmpty)
    }

    func testSustainedInputDoesNotRetriggerAndDistinctHighValueEventsCanOverlap() throws {
        var director = EmotionEffectDirector()
        let context = MotionContext(style: .shy, romance: true, affection: .bashful)
        func frame(_ input: CompanionEmotionIntent, _ step: Float = 1/60) -> [EffectTimeline] {
            director.advance(dt: step, phase: "idle", emotion: "warm", intensity: 0.9,
                             context: context, settings: .init(), reduced: false, selecting: false, intent: input)
        }
        let shy = intent(1, .shy, direct: true)
        let first = try XCTUnwrap(frame(shy).first)
        XCTAssertTrue(first.direct)
        for _ in 0..<30 { XCTAssertEqual(frame(shy).count, 1) }
        let joy = intent(2, .joy, direct: true)
        let blend = frame(joy)
        XCTAssertEqual(Set(blend.map(\.emotion)), [.shy, .joy])
        for _ in 0..<5 { _ = frame(joy) }
        XCTAssertGreaterThan(try XCTUnwrap(frame(joy).first { $0.emotion == .shy }).brightening, 0)
        for i in 0..<360 {
            let held = frame(intent(3 + i / 5, .joy, direct: true), 1/20)
            XCTAssertFalse(held.contains { $0.age == 0 })
        }
    }

    func testEmotionPreviewPlaybackAndAccessibilityRestrictions() throws {
        var director = EmotionEffectDirector()
        var settings = CompanionEffectsSettings()
        func preview(_ emotion: CompanionEmotion?, reduced: Bool = false, to: CompanionEmotion? = nil) -> [EffectTimeline] {
            director.advance(dt: 1/30, phase: "idle", emotion: "calm", intensity: 0, context: .init(),
                             settings: settings, reduced: reduced, selecting: false, intent: nil,
                             preview: emotion, previewIntensity: 0.85, transitionTo: to)
        }
        for emotion in CompanionEmotion.allCases {
            director.reset()
            let event = try XCTUnwrap(preview(emotion).first)
            XCTAssertEqual(event.emotion, emotion)
            XCTAssertTrue(event.isPreview)
            XCTAssertGreaterThan(event.duration, 0)
            XCTAssertFalse(event.direct)
        }
        director.reset()
        _ = preview(.anger, to: .relaxation)
        let frames = (0..<90).map { _ in preview(nil) }
        XCTAssertTrue(frames.contains { $0.contains { $0.emotion == .relaxation } })
        XCTAssertTrue(frames.contains { $0.contains { $0.emotion == .anger && $0.opacity < 1 } })
        XCTAssertTrue(preview(.anger, reduced: true).isEmpty)
        settings.style = .off
        XCTAssertTrue(preview(.joy).isEmpty)
    }

    func testGestureAndSpeechEvidenceCannotOverrideContextBoundaries() {
        var director = EmotionEffectDirector()
        var context = MotionContext(romance: true, affection: .fond)
        let line = intent(1, .heartbeat)
        func frame(_ input: CompanionEmotionIntent) -> [EffectTimeline] {
            director.advance(dt: 1/60, phase: "speaking", emotion: "warm", intensity: 0.9,
                             context: context, settings: .init(), reduced: false, selecting: false, intent: input)
        }
        context.beat = SpeechBeat()
        XCTAssertTrue(frame(line).isEmpty)
        context.romance = false
        context.beat = SpeechBeat(level: 0.9, emphasis: 1)
        XCTAssertTrue(frame(line).isEmpty)
        XCTAssertEqual(director.report?.outcome, .context)
        context.affection = .boundary
        XCTAssertTrue(frame(intent(2, .joy, direct: true)).isEmpty)
        XCTAssertEqual(director.report?.outcome, .boundary)
        context.affection = .none
        context.selecting = true
        XCTAssertTrue(frame(intent(3, .surprise, direct: true)).isEmpty)
        context.selecting = false
        var uncertain = intent(4, .anger, direct: true)
        uncertain.confidence = .nan
        XCTAssertTrue(frame(uncertain).isEmpty)
        XCTAssertEqual(director.report?.outcome, .lowConfidence)
        XCTAssertTrue(director.state.valence.isFinite)
    }

    func testAngerDoesNotReplaceMildDispleasureOrSadness() {
        for (mood, level, expected) in [(CompanionEmotion.anger, Float(0.96), CompanionEmotion.anger),
                                        (.anger, 0.55, .displeasure), (.hurt, 0.92, .hurt), (.sadness, 0.95, .sadness)] {
            var director = EmotionEffectDirector()
            let event = intent(1, mood, intensity: level, direct: true)
            let result = director.advance(dt: 1/60, phase: "idle", emotion: "concerned", intensity: level,
                                          context: .init(), settings: .init(), reduced: false, selecting: false, intent: event)
            XCTAssertEqual(result.first?.emotion, expected)
        }
    }

    func testMeaningfulSmallAccentsDoNotNeedHighArousalOrAFullBurst() throws {
        let cases: [(CompanionEmotion, MotionPhrase, MotionAffection)] = [
            (.fondness, .agreement, .fond), (.shy, .answer, .bashful), (.playful, .joke, .none),
            (.jealousy, .answer, .playful), (.anger, .denial, .none), (.joy, .celebration, .none)
        ]
        for (emotion, phrase, relation) in cases {
            var director = EmotionEffectDirector()
            var context = MotionContext(phrase: phrase, rapport: 0.65, romance: relation != .none, affection: relation)
            context.beat = .init(level: 0.22, emphasis: 0.38)
            var cue = intent(1, emotion, intensity: 0.32, salience: 0.43)
            cue.confidence = 0.65
            cue.affection = relation == .fond ? 0.72 : 0
            var emissions = [EffectTimeline]()
            for frame in 0..<360 {
                cue.id = 1 + frame / 10
                let active = director.advance(dt: 1/30, phase: "speaking", emotion: "calm", intensity: 0.32,
                                              context: context, settings: .init(), reduced: false, selecting: false, intent: cue)
                emissions += active.filter { $0.age == 0 }
                if frame == 18 { XCTAssertTrue(active.contains { $0.opacity > 0 && $0.opacity < 1 }, emotion.rawValue) }
                if frame == 27 { XCTAssertTrue(active.isEmpty, emotion.rawValue) }
            }
            let first = try XCTUnwrap(emissions.first, emotion.rawValue)
            XCTAssertEqual(emissions.count, 1, "Sustained input must latch even below conversational intensity")
            XCTAssertEqual(first.tier, .subtle)
            XCTAssertEqual(first.emotion, emotion == .anger ? .displeasure : emotion)
        }
    }

    func testRoutineSpeechAndExplicitOptOutVetoEvenAHighScore() {
        for phrase in [MotionPhrase.greeting, .explanation, .joke] {
            var director = EmotionEffectDirector()
            let context = MotionContext(phrase: phrase, beat: .init(level: 0.85, emphasis: 0.93))
            let cue = intent(1, .playful, noEffect: phrase == .joke)
            let active = director.advance(dt: 1/30, phase: "speaking", emotion: "amused", intensity: 1,
                                          context: context, settings: .init(), reduced: false, selecting: false, intent: cue)
            XCTAssertTrue(active.isEmpty, phrase.rawValue)
        }
    }

    func testDistinctReactionCanFollowMediumAccentWithoutAWholeSceneCooldown() throws {
        var director = EmotionEffectDirector()
        var context = MotionContext(phrase: .thinking, beat: .init(level: 0.34, emphasis: 0.41))
        let quiet = intent(1, .thinking, intensity: 0.52, salience: 0.64)
        func draw(_ input: CompanionEmotionIntent) -> [EffectTimeline] {
            director.advance(dt: 1/30, phase: "speaking", emotion: "calm", intensity: input.intensity,
                             context: context, settings: .init(), reduced: false, selecting: false, intent: input)
        }
        XCTAssertEqual(try XCTUnwrap(draw(quiet).last).tier, .medium)
        for _ in 0..<14 { _ = draw(quiet) }
        context.phrase = .question
        let reaction = draw(intent(2, .surprise))
        XCTAssertEqual(reaction.count, 2)
        XCTAssertEqual(reaction.last?.tier, .strong)
        XCTAssertEqual(reaction.last?.emotion, .surprise)
    }

    func testLocalAccentUsesPlannedStressOnQuietSpeechAndHonorsOptOut() throws {
        let context = MotionContext(beat: .init(level: 0.034, emphasis: 0.81))
        for optOut in [true, false] {
            var director = EmotionEffectDirector()
            var cue = intent(1, .playful, intensity: 0.61, salience: 0.5, noEffect: optOut)
            cue.confidence = 0.62
            cue.phrase = .joke
            cue.allowsLocalEvidence = true
            cue.accentDelay = 1.1
            cue.voiceElapsed = 0.35
            func draw() -> [EffectTimeline] {
                director.advance(dt: 1/60, phase: "speaking", emotion: "amused", intensity: 0.61,
                                 context: context, settings: .init(), reduced: false, selecting: false, intent: cue)
            }
            for _ in 0..<78 { XCTAssertTrue(draw().isEmpty) }
            cue.voiceElapsed = 1.1
            if optOut { XCTAssertTrue(draw().isEmpty) }
            else { XCTAssertEqual(try XCTUnwrap(draw().last).tier, .subtle) }
        }
    }

    func testEffectRecipesSupportEachLookAtIntensityExtremes() {
        for look in CompanionCharacter.allCases {
            var signatures = Set<[Float]>()
            for emotion in CompanionEmotion.allCases {
                let soft = EffectTimeline(id: 1, emotion: emotion, intensity: 0.2)
                let full = EffectTimeline(id: 1, emotion: emotion, intensity: 1)
                let low = EffectLibrary.emitters(for: [soft], character: look)
                let high = EffectLibrary.emitters(for: [full], character: look)
                XCTAssertEqual(low.map(\.count), [1], emotion.rawValue)
                XCTAssertGreaterThanOrEqual(high.count, low.count)
                XCTAssertEqual(high.map(\.end).max(), full.duration)
                XCTAssertTrue(high.allSatisfy { $0.count > 0 && $0.delay >= 0 && $0.lifetime > 0 && $0.size > 0 })
                // Identical paths with different tints cannot count as different performances.
                let path: [Float] = high.flatMap {
                    [$0.offset.x, $0.offset.y, $0.offset.z, $0.velocity.x, $0.velocity.y, $0.velocity.z,
                     $0.acceleration.y, $0.gravity, $0.spin, $0.size, $0.noise, $0.delay, $0.interval, $0.lifetime]
                }
                XCTAssertTrue(path.allSatisfy(\.isFinite))
                XCTAssertTrue(signatures.insert(path).inserted, "\(look) / \(emotion)")
            }
        }
    }

    @MainActor func testEffectsPreferencesAreIndependentAndPreviewIsTransient() throws {
        let suite = "companion.effects." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let panel = CompanionGraphics(defaults: store)
        let quality = panel.settings
        XCTAssertEqual(panel.effects.style, .balanced)
        panel.effects = .init(style: .expressive, density: 2, comicSymbols: false, glow: .nan, motionAmplitude: -1)
        #if DEBUG
        panel.effectPreview = .init(emotion: .shy, intensity: 0.8, transitionTo: .joy)
        #endif
        let fresh = CompanionGraphics(defaults: store)
        XCTAssertEqual(fresh.settings, quality)
        XCTAssertEqual(fresh.effects, .init(style: .expressive, density: 1.5, comicSymbols: false, glow: 1, motionAmplitude: 0))
        #if DEBUG
        XCTAssertNil(fresh.effectPreview)
        panel.effects.style = .off
        XCTAssertNil(panel.effectPreview)
        #endif
    }

    func testCurtainOpensOnlyOnASteadyStage() {
        var smooth = CompanionReveal(), opened: Int?
        for i in 0..<60 where smooth.frame(at: Double(i) / 60, fps: 60) { opened = i; break }
        XCTAssertEqual(opened, CompanionReveal.steady)
        // A stall starts the count again.
        var stalled = CompanionReveal(), now = 0.0
        for i in 0..<CompanionReveal.steady { XCTAssertFalse(stalled.frame(at: now, fps: 60)); now += i == 4 ? 0.3 : 1.0 / 60 }
        // A slow device is not kept waiting for ever, yet never opens on its first frame.
        var slow = CompanionReveal(), frames = 0
        repeat { frames += 1 } while !slow.frame(at: Double(frames) * 0.2, fps: 60) && frames < 60
        XCTAssertGreaterThan(frames, 1)
        XCTAssertLessThan(Double(frames) * 0.2, 2)
        // A capped frame rate counts as steady.
        var capped = CompanionReveal(), twenty: Int?
        for i in 0..<60 where capped.frame(at: Double(i) / 20, fps: 20) { twenty = i; break }
        XCTAssertEqual(twenty, CompanionReveal.steady)
    }

    func testSwitcherThumbTracksSnapsAndResistsAtTheEdges() {
        let slots = [CGRect(x: 0, y: 0, width: 120, height: 54), CGRect(x: 122, y: 0, width: 140, height: 54)]
        XCTAssertEqual(SwitcherTrack.center(100, in: slots), 100)
        XCTAssertEqual(SwitcherTrack.width(at: 60, in: slots), 120)
        XCTAssertEqual(SwitcherTrack.width(at: 192, in: slots), 140)
        XCTAssertEqual(SwitcherTrack.width(at: 126, in: slots), 130, accuracy: 0.1)
        XCTAssertEqual(SwitcherTrack.nearest(125, in: slots), 0)
        XCTAssertEqual(SwitcherTrack.nearest(127, in: slots), 1)
        var last: CGFloat = 192
        for x in stride(from: CGFloat(200), through: 900, by: 50) {
            let held = SwitcherTrack.center(x, in: slots)
            XCTAssertGreaterThan(held, last)
            XCTAssertLessThan(held, 192 + 15)
            last = held
        }
        XCTAssertEqual(SwitcherTrack.center(-900, in: slots) - 60, -(SwitcherTrack.center(192 + 960, in: slots) - 192), accuracy: 0.001)
    }
}
