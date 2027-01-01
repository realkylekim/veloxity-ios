import Metal
import QuartzCore

/// Something that shows a part of a computer. It is asked for a picture only after it said that it has a new one.
protocol FramePainter:AnyObject,Sendable {
    /// Adds its picture to the frame. False when it could not yet, and wants to be asked again.
    func paint(_ frame:any MTLCommandBuffer) -> Bool
}

/// The beat all pictures of computers are drawn in: the one of the display. Every window that changed since the last beat goes
/// into one frame for the graphics chip. When nothing changes the beat stops, and nothing wakes the processor.
final class FrameBeat:NSObject,@unchecked Sendable {
    static let shared = FrameBeat()
    static let device = MTLCreateSystemDefaultDevice()
    static let queue = device?.makeCommandQueue()
    /// What was drawn since the app started. For whoever wants to show a rate, two readings make one.
    struct Count:Equatable,Sendable { var frames = 0, pictures = 0, copied = 0, late = 0; /** Seconds the graphics chip worked on them. */ var chip = 0.0 }

    private let line = NSLock()
    private var asked:[ObjectIdentifier:any FramePainter] = [:], sums = Count(), quiet = 0, moving = false, most:Float = 120
    private var link:CADisplayLink?, loop:CFRunLoop?

    private override init() {
        super.init()
        let ready = DispatchSemaphore(value:0)
        let thread = Thread { [weak self] in
            guard let self else { return }
            let link = CADisplayLink(target:self,selector:#selector(beat))
            link.isPaused = true; link.add(to:.current,forMode:.common)
            self.link = link; loop = CFRunLoopGetCurrent(); ready.signal()
            CFRunLoopRun()
        }
        thread.name = "computer.frames"; thread.qualityOfService = .userInteractive; thread.start()
        ready.wait()
    }
    var count:Count { line.withLock { sums } }
    /// Bytes that the processor had to copy for a picture.
    func copied(_ bytes:Int) { line.withLock { sums.copied += bytes } }
    /// The most pictures in a second. The display may show fewer.
    func limit(_ rate:Float) {
        line.withLock { most = rate }
        run { [weak self] in self?.pace() }
    }
    /// From any thread. Many questions before the next beat are one.
    func ask(_ painter:any FramePainter) {
        let begin = line.withLock { () -> Bool in asked[ObjectIdentifier(painter)] = painter; quiet = 0; defer { moving = true }; return !moving }
        if begin { run { [weak self] in guard let self else { return }; pace(); link?.isPaused = false } }
    }
    private func pace() { let most = line.withLock { most }; link?.preferredFrameRateRange = CAFrameRateRange(minimum:min(24,most),maximum:most,preferred:most) }
    private func run(_ job:@escaping ()->Void) { guard let loop else { return }; CFRunLoopPerformBlock(loop,CFRunLoopMode.commonModes.rawValue,job); CFRunLoopWakeUp(loop) }

    @objc private func beat(_ link:CADisplayLink) {
        let (now,stop) = line.withLock { () -> ([any FramePainter],Bool) in
            let now = Array(asked.values); asked = [:]
            quiet = now.isEmpty ? quiet + 1 : 0
            // A few empty beats cost less than stopping and starting between two letters.
            let stop = quiet > 6; if stop { moving = false }
            return (now,stop)
        }
        if stop { link.isPaused = true; return }
        guard !now.isEmpty, let frame = Self.queue?.makeCommandBuffer() else { return }
        var drawn = 0
        for one in now { if one.paint(frame) { drawn += 1 } else { ask(one) } }
        frame.addCompletedHandler { [weak self] done in guard let self else { return }; line.withLock { self.sums.chip += max(0,done.gpuEndTime - done.gpuStartTime) } }
        frame.commit()
        let late = CACurrentMediaTime() > link.targetTimestamp
        line.withLock { sums.frames += drawn > 0 ? 1 : 0; sums.pictures += drawn; sums.late += late ? 1 : 0 }
    }
}
