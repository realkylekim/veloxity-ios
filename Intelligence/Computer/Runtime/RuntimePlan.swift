import Foundation

/// How much of the device the Linux on it may take. Automatic looks at what is going on; the others say it once.
struct RuntimePlan:Codable,Equatable,Sendable {
    enum Mode:String,Codable,CaseIterable,Sendable { case automatic, balanced, performance, efficiency, custom }
    var mode = Mode.automatic
    /// Only for `custom`. Pictures in a second, megabytes (0 for what fits), seconds until unused programs stand still.
    var frames = 60, memory = 0, still = 60, fast = true

    init(_ mode:Mode = .automatic) { self.mode = mode }
    init(from decoder:Decoder) throws {
        let box = try decoder.container(keyedBy:CodingKeys.self)
        func get<T:Decodable>(_ key:CodingKeys,_ old:T) -> T { (try? box.decodeIfPresent(T.self,forKey:key)) ?? old }
        mode = get(.mode,mode); frames = get(.frames,frames); memory = get(.memory,memory); still = get(.still,still); fast = get(.fast,fast)
    }

    /// What is true at this moment.
    struct Moment:Equatable,Sendable {
        var heat = ProcessInfo.ThermalState.nominal, saving = false, pressure = MemoryPressureTier.normal
        /// What the app may hold at most, what is still free of it, and what Linux holds now. Bytes.
        var ceiling:UInt64 = 0, free:UInt64 = 0, held:UInt64 = 0
        /// Somebody looks, or a Dot works there.
        var used = true
    }
    struct Rules:Equatable,Sendable {
        /// The most pictures in a second.
        var frames:Int
        /// Bytes that Linux may hold, 0 for no limit.
        var memory:UInt64
        /// Seconds without use until its programs stand still.
        var still:Int
        /// 2 for work somebody waits for, 1 for work that may take the time it takes, 0 for whatever is left over.
        var urgency:Int
    }
    func rules(_ now:Moment) -> Rules {
        let hot = now.heat.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        // What is free now belongs to everybody: the model, the pages and the Linux. A part of it always stays free.
        func room(_ share:Double) -> UInt64 {
            guard now.ceiling > 0 else { return 0 }
            let reserve = now.ceiling / (now.pressure >= .warning ? 6 : 10)
            let most = min(UInt64(Double(now.ceiling) * share),now.held &+ (now.free > reserve ? now.free - reserve : 0))
            // Never less than it has already and a little to breathe, or programs would fail for no reason of their own.
            return max(most,now.held &+ (64 << 20),256 << 20)
        }
        switch mode {
        case .automatic:
            let calm = now.saving || hot
            return Rules(frames:hot ? 30 : now.saving ? 60 : 120,memory:room(0.5),still:now.pressure >= .elevated || calm ? 20 : 60,urgency:!now.used || calm ? 1 : 2)
        case .balanced: return Rules(frames:hot ? 30 : 60,memory:room(0.4),still:60,urgency:now.used ? 2 : 1)
        case .performance: return Rules(frames:hot ? 60 : 120,memory:room(0.7),still:600,urgency:2)
        case .efficiency: return Rules(frames:30,memory:room(0.3),still:20,urgency:now.used ? 1 : 0)
        case .custom: return Rules(frames:min(120,max(10,frames)),memory:memory > 0 ? max(UInt64(memory) << 20,now.held &+ (16 << 20)) : room(0.7),still:max(10,still),urgency:fast ? 2 : 1)
        }
    }
    static let key = "computer.runtime"
    static func load(_ store:UserDefaults = .standard) -> Self { store.data(forKey:key).flatMap { try? JSONDecoder().decode(Self.self,from:$0) } ?? Self() }
    func save(_ store:UserDefaults = .standard) { store.set(try? JSONEncoder().encode(self),forKey:Self.key) }
}
