import AVFoundation
import CoreVideo
import Metal
import UIKit

/// A short film of the character, reached through the stage itself. Frames go to
/// the renderer that draws her, so the portrait and the film bend through the
/// same tunnel, and nothing is shown until a real frame is in hand.
@MainActor final class CompanionFilm: ObservableObject {
    @Published private(set) var isPlaying = false
    /// False when this character has no film to show.
    @Published private(set) var isAvailable = false

    /// The layout `companionPortal` reads from buffer 0.
    struct Portal {
        /// Progress, force of the warp, aspect, seconds.
        var state = SIMD4<Float>.zero
        /// How the film fills the hero: scale x and y, top edge, crop.
        var film = SIMD4<Float>.zero
        /// Where the film fades out, the eye of the tunnel, and whether it moves.
        var fade = SIMD4<Float>.zero
        /// Horizontal center and half-width of the portrait column.
        var axis = SIMD2<Float>(0.5, 0)
    }

    static let opening: Float = 1.05
    static let closing: Float = 0.90
    /// The film rolls here, just ahead of the moment it takes over.
    static let cue: Float = 0.40

    private(set) var clock: Float = 0
    private var waited: Float = 0
    private var player: AVPlayer?
    private var output: AVPlayerItemVideoOutput?
    private var watches: [NSObjectProtocol] = []
    private var readiness: NSKeyValueObservation?
    private var rolling = false
    private var recovery: Task<Void, Never>?
    private var recoveryStart: CFTimeInterval?
    private var recovered: (image: CVPixelBuffer, time: Double)?
    private(set) var pictureTime: Double?
    private var stalled: Float = 0
    private var outputFailed = false
    private var movieURL: URL?
    private let sound = FilmSound()
    private var cache: CVMetalTextureCache?
    private var frame: CVMetalTexture?
    private var aspect: Float = 0.753
    private var look: String?
    /// Stops whatever she is saying or hearing before the film is heard.
    var quiet: () -> Void = {}
    #if DEBUG
    /// `-companion-film 0.5` starts the film by itself and holds the journey there.
    private let held = UserDefaults.standard.object(forKey: "companion-film").map { _ in UserDefaults.standard.float(forKey: "companion-film") }
    private var autoplay: Float = 2.5
    #endif

    /// True while the stage has to draw through the portal.
    var isOpen: Bool { clock > 0 }
    /// How much of the picture belongs to the film.
    var presence: Float { Self.ramp(0.50, 0.64, Self.ease(clock)) }

    static func url(for character: CompanionCharacter) -> URL? {
        guard let root = Bundle.main.resourceURL else { return nil }
        let url = root.appending(path: "CompanionAssets/Characters/\(character.id)/Film.mp4")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Opens the file and decodes the first frames, so a tap never waits.
    func prepare(_ character: CompanionCharacter) {
        guard look != character.id else { return }
        close()
        look = character.id
        guard let url = Self.url(for: character) else { return }
        movieURL = url
        isAvailable = true
        let item = AVPlayerItem(url: url)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true])
        output.suppressesPlayerRendering = true
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false
        player.preventsDisplaySleepDuringVideoPlayback = true
        self.player = player
        self.output = output
        readiness = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let state = item.status
            Task { @MainActor in
                guard let self, self.player?.currentItem === item else { return }
                if state == .readyToPlay, !self.isPlaying { self.rewind() }
                if state == .failed { self.outputDidFail() }
            }
        }
        let center = NotificationCenter.default
        func watch(_ name: Notification.Name, _ object: Any?, _ action: @escaping @MainActor (CompanionFilm) -> Void) {
            watches.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            })
        }
        watch(AVPlayerItem.didPlayToEndTimeNotification, item) { $0.stop() }
        watch(AVPlayerItem.failedToPlayToEndTimeNotification, item) { $0.outputDidFail() }
        watch(UIApplication.didEnterBackgroundNotification, nil) { $0.cut() }
        watch(AVAudioSession.interruptionNotification, nil) { $0.stop() }
    }

    // AVPlayer also reports failedToPlayToEnd when only its audio queue
    // failed. A bundled video remains readable independently of that route.
    private func outputDidFail() {
        guard isPlaying, !outputFailed else { return }
        outputFailed = true
        rolling = false
        player?.pause()
        sound.end()
        if recovery == nil { recoverVideo() }
    }

    func play() {
        guard isAvailable, !isPlaying, let player else { return }
        quiet()
        isPlaying = true
        waited = 0
        stalled = 0
        outputFailed = false
        clock = max(clock, 0.0001)
        player.volume = 0
        sound.begin()
    }

    /// Back through the same tunnel. The last frame holds until she is there.
    func stop() {
        guard isPlaying else { return }
        isPlaying = false
        rolling = false
        endRecovery()
        player?.pause()
    }

    /// Ends at once, for when there is no stage left to travel back to.
    func cut() {
        stop()
        guard clock > 0 else { return }
        clock = 0
        finish()
    }

    func close() {
        cut()
        watches.forEach(NotificationCenter.default.removeObserver)
        watches = []
        readiness = nil
        player?.replaceCurrentItem(with: nil)
        player = nil
        output = nil
        frame = nil
        cache = nil
        look = nil
        movieURL = nil
        if isAvailable { isAvailable = false }
    }

    private func finish() {
        rewind()
        sound.end()
    }

    private func rewind() {
        rolling = false
        frame = nil
        pictureTime = nil
        guard let player, player.currentItem?.status == .readyToPlay else { return }
        player.pause()
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak player] done in
            guard done else { return }
            Task { @MainActor in if player?.rate == 0 { player?.preroll(atRate: 1) } }
        }
    }

    /// Called by the renderer for every frame it draws. Nil means an ordinary stage.
    func advance(_ dt: Float, device: MTLDevice, view: Float, heart: Float, fade: SIMD2<Float>, rise: Float,
                 time: Float, reduced: Bool, center: Float = 0.5, split: Bool = false) -> (portal: Portal, picture: MTLTexture?, owner: CVMetalTexture?)? {
        guard isAvailable else { return nil }
        if frame == nil || rolling || recovered != nil { fetch(device) }
        #if DEBUG
        if held != nil, autoplay > 0 { autoplay -= dt; if autoplay <= 0 { play() } }
        #endif
        guard clock > 0 else { return nil }
        if isPlaying {
            var next = clock + dt / (reduced ? 0.5 : Self.opening)
            if frame == nil, next > Self.cue {
                // Hold inside the tunnel until there is something at its end.
                next = Self.cue
                if recovery == nil { recoverVideo() }
                waited += dt
                if waited > 1.5 { stop() }
            }
            #if DEBUG
            if let held { next = min(next, held) }
            #endif
            clock = min(1, next)
            // Some decoders do not vend the first pixel buffer while paused.
            // Let the timebase advance at the cue, keeping the transition and
            // sound behind the first real frame. The stall timeout still applies.
            if clock >= Self.cue, !rolling, !outputFailed, isPlaying, let player, player.currentItem?.status == .readyToPlay {
                rolling = true
                stalled = 0
                if let start = recoveryStart {
                    // Bind both decoders to the same clock during the handoff.
                    player.setRate(1, time: .zero, atHostTime: CMTime(seconds: start, preferredTimescale: 60000))
                } else {
                    player.playImmediately(atRate: 1)
                }
            }
            if clock >= Self.cue, frame != nil, isPlaying {
                // Count active render time. A single long audio callback
                // must not start and cancel the alternate reader in one tick.
                stalled += min(dt, 0.1)
                if stalled > 0.45, recovery == nil { recoverVideo() }
                if stalled > 2 { stop() }
            }
        } else {
            clock = max(0, clock - dt / (reduced ? 0.4 : Self.closing))
            if clock == 0 { finish(); return nil }
        }
        let synced = !outputFailed && (recoveryStart == nil || abs((player?.currentTime().seconds ?? -1) - (pictureTime ?? 0)) < 0.15)
        player?.volume = frame == nil || !synced ? 0 : Self.ramp(0.36, 0.80, clock)
        let eased = Self.ease(clock)
        // Fill the hero from its top edge and crop what is left over.
        let half: Float = split ? min(0.31, center, 1 - center) : 0.5
        let natural = view / aspect, height = max(natural * half * 2, fade.y - rise)
        let portal = Portal(state: [eased, reduced ? 0 : Self.force(eased), view, time],
                            film: [natural / height, 1 / height, rise, presence],
                            fade: [fade.x, fade.y, heart, reduced ? 0 : 1], axis: [center, split ? half : 0])
        return (portal, frame.flatMap(CVMetalTextureGetTexture), frame)
    }

    // A local movie can stall before .readyToPlay while the audio route
    // starts. Decode its video track off the render thread only in that case.
    // Keep just the newest frame and hand back to the player once it catches up.
    private func recoverVideo() {
        guard let url = movieURL else { return }
        let elapsed = outputFailed ? 0 : player?.currentTime().seconds ?? 0
        let offset = max(pictureTime ?? 0, elapsed.isFinite ? elapsed : 0)
        recovery = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let asset = AVURLAsset(url: url)
                guard let track = try await asset.loadTracks(withMediaType: .video).first,
                      !Task.isCancelled else { return }
                let reader = try AVAssetReader(asset: asset)
                let video = AVAssetReaderTrackOutput(track: track, outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferMetalCompatibilityKey as String: true])
                video.alwaysCopiesSampleData = false
                guard reader.canAdd(video) else { return }
                reader.add(video)
                if offset > 0 {
                    reader.timeRange = CMTimeRange(start: CMTime(seconds: offset, preferredTimescale: 600), duration: .positiveInfinity)
                }
                guard reader.startReading() else { return }
                defer { reader.cancelReading() }
                var origin: CFTimeInterval?
                while !Task.isCancelled, let sample = video.copyNextSampleBuffer() {
                    guard let image = CMSampleBufferGetImageBuffer(sample) else { continue }
                    let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                    guard pts.isFinite else { continue }
                    let start = origin ?? CACurrentMediaTime() - pts
                    origin = start
                    let delay = start + pts - CACurrentMediaTime()
                    if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                    try Task.checkCancellation()
                    guard let self else { return }
                    await self.receive(image, at: pts, start: start)
                }
                if origin != nil, !Task.isCancelled { await self?.endOfVideo() }
            } catch { /* No picture follows the same bounded timeout as the player. */ }
        }
    }

    private func receive(_ image: CVPixelBuffer, at time: Double, start: CFTimeInterval) {
        guard isPlaying, !Task.isCancelled else { return }
        recoveryStart = start
        recovered = (image, time)
    }

    private func endOfVideo() {
        if !Task.isCancelled, recoveryStart != nil { stop() }
    }

    private func endRecovery() {
        recovery?.cancel()
        recovery = nil
        recovered = nil
        recoveryStart = nil
    }

    private func fetch(_ device: MTLDevice) {
        guard let output else { return }
        let host = CACurrentMediaTime()
        let now = rolling ? output.itemTime(forHostTime: host) : .zero
        let buffer: CVPixelBuffer
        var displayed = CMTime.invalid
        let fromPlayer: Bool
        let time: Double
        // A late zero-time preroll must not replace a moving picture.
        if !outputFailed, (recoveryStart == nil || rolling), now.isNumeric,
           let current = output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: &displayed),
           displayed.isNumeric, displayed.seconds >= (pictureTime ?? -.infinity),
           recoveryStart.map({ abs(host - $0 - displayed.seconds) < 0.15 }) ?? true {
            buffer = current
            time = displayed.seconds
            fromPlayer = true
        } else if let recovered {
            self.recovered = nil
            guard recovered.time >= (pictureTime ?? -.infinity) else { return }
            buffer = recovered.image
            time = recovered.time
            fromPlayer = false
        } else { return }
        if cache == nil { CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) }
        guard let cache else { return }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        var next: CVMetalTexture?
        guard CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, .bgra8Unorm, width, height, 0, &next) == kCVReturnSuccess,
              let next else { return }
        if fromPlayer, recovery != nil { endRecovery() }
        if pictureTime != time { stalled = 0 }
        pictureTime = time
        aspect = Float(width) / Float(max(1, height))
        frame = next
    }

    nonisolated static func ease(_ t: Float) -> Float { t * t * (3 - 2 * t) }
    nonisolated static func ramp(_ a: Float, _ b: Float, _ x: Float) -> Float { ease(min(1, max(0, (x - a) / (b - a)))) }
    /// Nothing at either end, everything at the crossing.
    nonisolated static func force(_ t: Float) -> Float { ramp(0, 0.46, t) * (1 - ramp(0.52, 1, t)) }
}

/// Take and return the audio route on the same queue. An immediate replay
/// must read the restored category, never the preceding movie's category.
private final class FilmSound: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "companion.film.audio", qos: .userInitiated)
    private var previous: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?

    func begin() {
        Self.queue.async { [self] in
            guard previous == nil else { return }
            let audio = AVAudioSession.sharedInstance()
            let before = (audio.category, audio.mode, audio.categoryOptions)
            do {
                try audio.setCategory(.playback, mode: .moviePlayback)
                previous = before
                try audio.setActive(true)
            } catch { restore() }
        }
    }

    func end() {
        Self.queue.async { [self] in restore() }
    }

    private func restore() {
        guard let before = previous else { return }
        previous = nil
        let audio = AVAudioSession.sharedInstance()
        guard audio.category == .playback, audio.mode == .moviePlayback else { return }
        try? audio.setActive(false, options: .notifyOthersOnDeactivation)
        try? audio.setCategory(before.0, mode: before.1, options: before.2)
    }
}
