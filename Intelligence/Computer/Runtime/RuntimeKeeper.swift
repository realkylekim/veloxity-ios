import Foundation

/// Applies the plan to the running Linux, and gives memory back when the device needs it. It acts on news. Only while somebody
/// looks or works there it also looks now and then how much is free, because a model that leaves tells nobody.
final class RuntimeKeeper:@unchecked Sendable {
    static let shared = RuntimeKeeper()
    private let line = NSLock(), work = DispatchQueue(label:"computer.keeper",qos:.utility)
    private var used = false, running = false, token:UUID?, last:RuntimePlan.Rules?
    private var look:DispatchSourceTimer?
    /// Told when the most pictures in a second change. The drawing side is not known here.
    var frames:(@Sendable (Int)->Void)?
    /// How many pictures were drawn since the app started, and how many seconds the graphics chip worked on them.
    var drawn:(@Sendable ()->(pictures:Int,chip:Double))?
    /// How long the last starts took, and what kind they were. Seconds.
    struct Start:Equatable,Sendable { enum Kind:String,Sendable { case cold, warm, resumed, desktop }; var kind:Kind, seconds:Double, at = Date() }
    private var began:[UUID:[Start]] = [:]

    private init() {
        token = MemoryGovernor.shared.registerResponder(name:"Linux",priority:.cache) { [weak self] tier,_ in self?.give(tier) }
        for name in [ProcessInfo.thermalStateDidChangeNotification,.NSProcessInfoPowerStateDidChange,.memoryGovernorPressureDidChange] {
            NotificationCenter.default.addObserver(forName:name,object:nil,queue:nil) { [weak self] _ in self?.apply() }
        }
    }
    func started(_ id:UUID,_ kind:Start.Kind,_ seconds:Double) { line.withLock { began[id] = ((began[id] ?? []).filter { $0.kind != kind }) + [Start(kind:kind,seconds:seconds)] }; line.withLock { running = true }; apply() }
    func starts(_ id:UUID) -> [Start] { line.withLock { began[id] ?? [] } }
    /// Whether anybody looks or works there right now.
    func use(_ on:Bool) {
        guard line.withLock({ defer { used = on }; return used != on }) else { return }
        apply()
        work.async { [self] in
            look?.cancel(); look = nil
            guard on else { return }
            let next = DispatchSource.makeTimerSource(queue:work); next.schedule(deadline:.now() + 15,repeating:15,leeway:.seconds(5)); next.setEventHandler { [weak self] in self?.apply() }; next.resume(); look = next
        }
    }
    var rules:RuntimePlan.Rules { RuntimePlan.load().rules(moment()) }
    func moment() -> RuntimePlan.Moment {
        let now = MemoryGovernor.shared.snapshot(), used = line.withLock { used }
        return .init(heat:now.thermalState,saving:now.lowPowerMode,pressure:now.tier,ceiling:now.effectiveProcessLimitBytes,free:Self.free(now),held:RuntimeMeter.figures().usedBytes,used:used)
    }
    /// Nothing free means that the system did not say. Then it is what lies between the limit and what the app holds.
    static func free(_ now:MemorySnapshot) -> UInt64 { now.availableHeadroomBytes > 0 ? now.availableHeadroomBytes : now.effectiveProcessLimitBytes - min(now.effectiveProcessLimitBytes,now.physicalFootprintBytes) }
    func apply() {
        work.async { [self] in
            guard line.withLock({ running }) else { return }
            let next = rules
            guard line.withLock({ defer { last = next }; return last != next }) else { return }
            VXLinuxLimit(Int(clamping:next.memory)); VXLinuxUrgency(Int32(next.urgency))
            frames?(next.frames)
        }
    }
    /// First what costs nothing to have again, and only when it is really short also what has to be searched for. Nothing is
    /// written to the storage of the device.
    private func give(_ tier:MemoryPressureTier) {
        guard tier >= .elevated, line.withLock({ running }) else { return }
        work.async { _ = VXLinuxTrim(tier >= .warning ? 2 : 1) }
        apply()
    }
    /// The person or a Dot chose something else.
    func choose(_ plan:RuntimePlan) { plan.save(); apply() }
    /// After programs ended or stand still.
    func tidy(_ deep:Bool) { work.async { _ = VXLinuxTrim(deep ? 2 : 1) } }
}
