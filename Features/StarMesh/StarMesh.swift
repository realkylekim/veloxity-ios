import BackgroundTasks
import Network
import UIKit

/// StarMesh in the app: what it borrows from the rest of Veloxity, and when it runs. Nothing here asks a server for
/// anything, so it goes on working when there is none.
@MainActor final class StarMesh {
    static let shared = StarMesh()
    static let key = "starmesh.settings"
    let hub:MeshHub
    private(set) var preparing:[String:Double] = [:] { didSet { NotificationCenter.default.post(name:Self.changed,object:nil) } }
    static let changed = Notification.Name("starmesh.changed")
    let keeper:MeshKeeper
    /// The tunnel of the system, and entries for other blockchains that wait for the internet.
    let gate = MeshGate()
    let bridge:ChainBridge
    /// Stations nearby, and the private networks that are run from here.
    let stations:StationHub
    let sims:SimDesk
    private let outside = NWPathMonitor()

    static var turnedOn:Bool { (UserDefaults.standard.data(forKey:key).flatMap { try? JSONDecoder().decode(MeshSettings.self,from:$0) })?.on == true }

    private init() {
        let settings = UserDefaults.standard.data(forKey:Self.key).flatMap { try? JSONDecoder().decode(MeshSettings.self,from:$0) } ?? MeshSettings()
        var loans = MeshHub.Loans()
        loans.ports = [WirePort(),PeerPort(),BluePort()]
        loans.accept = { parcel,urls in try MeshCatalog.accept(parcel,urls) }
        loans.model = { Self.model?.name }
        loans.run = { rules,turns,limit,update in
            guard let model = await Self.model, let last = turns.last else { throw MeshMindWord.Refusal.off }
            let history = turns.dropLast().map { ($0.mine ? "User: " : "Assistant: ") + $0.text }
            // What others send is words to answer. It reaches no tools, no files and no memories.
            let (text,run) = try await LocalEngine.shared.generate(url:model.url,instruction:rules.isEmpty ? NearbyModel.rules : rules,history:history,prompt:last.text,limit:limit,thinking:["qwen3","qwen35"].contains(model.architecture) ? false : nil,update:update)
            return (text,run.tokens,run.seconds,model.name)
        }
        loans.dot = { dot,lines in
            let rules = "You are \(dot.name), taking part in a group conversation between people. Lines begin with the name of who wrote them. Write only your own next message, short and natural, in the language of the last message. Do not begin it with a name."
            let talk = lines.map { $0.name + ": " + String($0.text.prefix(1200)) }.joined(separator:"\n")
            return try await HybridRuntime.local(instruction:rules,history:[],prompt:talk,images:[],mode:"summary",deviceOnly:true,update:{ _ in }).trimmingCharacters(in:.whitespacesAndNewlines)
        }
        loans.room = { (try? URL.applicationSupportDirectory.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0 }
        loans.today = { Self.used }
        loans.spend = { Self.used += $0 }
        loans.given = { Self.given }
        loans.give = { Self.given += $0 }
        bridge = ChainBridge(MeshCatalog.home) { request in try await URLSession.guarded.data(for:request).0 }
        hub = MeshHub(MeshCatalog.home,vault:MeshKeychain(),settings:settings,loans:loans)
        keeper = MeshKeeper(hub)
        var door:(String,UInt16)?
        #if DEBUG
        // Looks for a station on the computer that the simulator runs on. Only in builds for development.
        if let at = ProcessInfo.processInfo.arguments.firstIndex(of:"-debug-station"), let port = ProcessInfo.processInfo.arguments.dropFirst(at + 1).first.flatMap({ UInt16($0) }) { door = ("127.0.0.1",port) }
        #endif
        SimServer.judge = { await GuardedLine.answer($0) }
        stations = StationHub(hub,vault:MeshKeychain(),home:MeshCatalog.home,door:door)
        sims = SimDesk(stations,vault:MeshKeychain(),home:MeshCatalog.home)
        stations.onNews = { [hub] title,text,id in MeshNotice.station(hub,title,text,id) }
        hub.onSettings = { [keeper] settings in UserDefaults.standard.set(try? JSONEncoder().encode(settings),forKey:Self.key); keeper.follow() }
        hub.onWord = { [hub] chat,entry in MeshNotice.word(hub,chat,entry) }
        hub.onFile = { [hub] chat,entry in MeshNotice.file(hub,chat,entry) }
        hub.onSeen = { [hub] chat in MeshNotice.clear(chat); MeshNotice.badge(hub) }
        UIDevice.current.isBatteryMonitoringEnabled = true
        let center = NotificationCenter.default
        for name in [UIDevice.batteryLevelDidChangeNotification,UIDevice.batteryStateDidChangeNotification,.NSProcessInfoPowerStateDidChange,ProcessInfo.thermalStateDidChangeNotification] {
            center.addObserver(forName:name,object:nil,queue:.main) { _ in MainActor.assumeIsolated { Self.shared.measure() } }
        }
        center.addObserver(forName:UIApplication.didEnterBackgroundNotification,object:nil,queue:.main) { _ in MainActor.assumeIsolated { Self.shared.leave() } }
        center.addObserver(forName:UIApplication.willEnterForegroundNotification,object:nil,queue:.main) { _ in MainActor.assumeIsolated { Self.shared.come() } }
        AgentKit.nearby = { MeshTools.all() }
        gate.moved = { [weak hub] path,down,up in
            guard let hub, path.count > 1 else { return }
            // The tunnel is this device too. On the globe its way begins here.
            let way = [hub.map.me] + path.dropFirst(); guard way.dropFirst().allSatisfy({ hub.map.nodes[$0] != nil }) else { return }
            if up > 0 { hub.onFlow(.init(path:way,bytes:up,sort:.mine,bulk:false)) }; if down > 0 { hub.onFlow(.init(path:way.reversed(),bytes:down,sort:.toMe,bulk:false)) }
        }
        gate.changed = { [weak hub,gate] in hub?.tunnelled = gate.active && hub?.settings.wish.strict == true; if gate.state == .on { Task { await Self.shared.bridge.flush() } } }
        outside.pathUpdateHandler = { path in if path.status == .satisfied { Task { @MainActor in await Self.shared.bridge.flush() } } }
        outside.start(queue:.main)
        measure()
    }

    // MARK: The internet of others

    private var brief:NetBrief {
        let people = hub.people.values.filter(\.trusted)
        return NetBrief(label:String(hub.name.prefix(32)),sight:hub.settings.sight,wish:hub.settings.wish,trust:Dictionary(uniqueKeysWithValues:people.map { ($0.id,$0.trust == .verified) }),known:people.reduce(into:[:]) { if let s = $1.secret { $0[$1.id] = s } },blocked:Set(hub.people.values.filter { $0.trust == .blocked }.map(\.id)),bluetooth:hub.settings.bluetooth)
    }
    func connect() async { await gate.connect(brief) }
    func wish(_ edit:(inout NetWish)->Void) { let old = hub.settings.wish; edit(&hub.settings.wish); guard hub.settings.wish != old else { return }; let new = brief; Task { await gate.change(new,old) } }
    /// Bytes that others used of the internet here today.
    static var given:Int64 {
        get { let today = Calendar.current.startOfDay(for:Date()).timeIntervalSince1970; return UserDefaults.standard.double(forKey:"starmesh.given.day") == today ? Int64(UserDefaults.standard.integer(forKey:"starmesh.given")) : 0 }
        set { UserDefaults.standard.set(Calendar.current.startOfDay(for:Date()).timeIntervalSince1970,forKey:"starmesh.given.day"); UserDefaults.standard.set(Int(newValue),forKey:"starmesh.given") }
    }

    /// Called once when the app has opened.
    func wake() {
        hub.front = UIApplication.shared.applicationState != .background
        if hub.settings.on { let settings = hub.settings; hub.settings.on = false; hub.settings = settings }
        keeper.wake()
        prepare()
        Task { await gate.find() }
    }

    // MARK: What the device can spare

    private func measure() {
        let device = UIDevice.current, info = ProcessInfo.processInfo
        hub.energy = MeshEnergy(level:device.batteryLevel < 0 ? 1 : Double(device.batteryLevel),charging:device.batteryState != .unplugged,saving:info.isLowPowerModeEnabled,hot:info.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue)
        keeper.follow()
    }
    /// The model that would answer for others: the chosen one, or the first that runs here.
    static var model:LocalModel? { LocalModel.selected ?? LocalModel.installed.first { !$0.adapter && $0.verified && $0.issue == nil && FileManager.default.fileExists(atPath:$0.url.path) && $0.grade(DeviceProfile(),installed:true) != "Incompatible" } }
    /// Seconds of today that the model here worked for others.
    static var used:Double {
        get { let today = Calendar.current.startOfDay(for:Date()).timeIntervalSince1970; return UserDefaults.standard.double(forKey:"starmesh.used.day") == today ? UserDefaults.standard.double(forKey:"starmesh.used") : 0 }
        set { UserDefaults.standard.set(Calendar.current.startOfDay(for:Date()).timeIntervalSince1970,forKey:"starmesh.used.day"); UserDefaults.standard.set(newValue,forKey:"starmesh.used") }
    }

    // MARK: Background
    // Unless the keeper holds it, iOS pauses the app soon after it leaves the screen. The network is told so, instead of
    // being left to find out.

    private func leave() {
        guard hub.running, !hub.spared, !hub.kept else { hub.front = false; return }
        var job = UIBackgroundTaskIdentifier.invalid
        let end = { if job != .invalid { UIApplication.shared.endBackgroundTask(job); job = .invalid } }
        job = UIApplication.shared.beginBackgroundTask(withName:"starmesh.goodbye") { end() }
        hub.front = false
        Task { await hub.settle(); end() }
    }
    private func come() { measure(); hub.front = true; keeper.come(); prepare() }

    private static let task = "xythera.chat.starmesh"
    private var registered = false, spare:BGContinuedProcessingTask?
    /// A transfer that the person started may go on in the background, with a bar that shows it. iOS may still end it; what
    /// has arrived is kept and the rest follows when the app is open again.
    func spareTransfer(_ title:String) {
        guard !hub.spared, !Self.simulated else { return }
        if !registered {
            registered = BGTaskScheduler.shared.register(forTaskWithIdentifier:Self.task + ".*",using:.main) { job in MainActor.assumeIsolated { if let job = job as? BGContinuedProcessingTask { Self.shared.carry(job) } } }
        }
        guard registered else { return }
        let ask = BGContinuedProcessingTaskRequest(identifier:Self.task + "." + MeshCode.random(4).hex,title:title,subtitle:meshText("Receiving from devices nearby"))
        ask.strategy = .fail
        try? BGTaskScheduler.shared.submit(ask)
    }
    private static var simulated:Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }
    private func carry(_ job:BGContinuedProcessingTask) {
        spare = job; hub.spared = true
        job.expirationHandler = { Task { @MainActor in Self.shared.uncarry(false) } }
        job.progress.totalUnitCount = 1000
        Task {
            while spare === job {
                let going = hub.getting.filter { $0.state == .running || $0.state == .checking || $0.state == .waiting }
                guard !going.isEmpty else { uncarry(true); return }
                let all = going.reduce(Int64(0)) { $0 + $1.parcel.bytes }, done = going.reduce(Int64(0)) { $0 + $1.done }
                job.progress.completedUnitCount = Int64(1000 * Double(done) / Double(max(1,all)))
                try? await Task.sleep(for:.seconds(1))
            }
        }
    }
    private func uncarry(_ done:Bool) {
        guard let job = spare else { return }
        spare = nil; hub.spared = false
        Task { await hub.settle(); job.setTaskCompleted(success:done) }
    }

    // MARK: The shelf

    private var making:Task<Void,Never>?
    /// Puts what was chosen on the shelf. New things are read once from start to end for their checksums.
    func prepare() {
        guard hub.settings.share else { making?.cancel(); making = nil; Task { for item in MeshCatalog.items() { if let old = offered[item.id] { await hub.depot.withdraw(old) } }; offered = [:] }; return }
        let last = making; last?.cancel()
        making = Task {
            await last?.value
            let items = MeshCatalog.items(), wanted = items.filter { hub.settings.offered.contains($0.id) && $0.free }
            for (id,parcel) in offered where !wanted.contains(where:{ $0.id == id }) { await hub.depot.withdraw(parcel); offered[id] = nil }
            let keys = hub.keys, name = hub.name
            for item in wanted where offered[item.id] == nil {
                guard !Task.isCancelled else { return }
                if !MeshCatalog.ready(item) { preparing[item.id] = 0 }
                let made = Task.detached(priority:.utility) { try MeshCatalog.parcel(item,keys:keys,name:name) { part in Task { @MainActor in if Self.shared.preparing[item.id].map({ part - $0 > 0.01 }) == true { Self.shared.preparing[item.id] = part } } } }
                let parcel = await withTaskCancellationHandler { try? await made.value } onCancel:{ made.cancel() }
                preparing[item.id] = nil
                if let parcel { await hub.depot.offer(parcel,item.files.map(\.url)); offered[item.id] = parcel.id }
            }
        }
    }
    private(set) var offered:[String:String] = [:]
    func offer(_ item:MeshItem,_ on:Bool) { if on { hub.settings.offered.insert(item.id) } else { hub.settings.offered.remove(item.id) }; prepare() }

    // MARK: A borrowed model for the conversations of the app

    func borrow(_ node:MeshMap.Node?) {
        guard let node, let person = hub.person(at:node), person.trusted, node.steps != nil, !node.gives.mind.isEmpty else { NearbyModel.loan = nil; return }
        let id = person.id, model = node.gives.mind
        NearbyModel.loan = .init(name:model,owner:person.title,peerID:id) { rules,history,prompt,limit,update in
            let turns = history.suffix(12).map { line in line.hasPrefix("User: ") ? MeshMindWord.Turn(mine:true,text:String(line.dropFirst(6))) : .init(mine:false,text:line.hasPrefix("Assistant: ") ? String(line.dropFirst(11)) : line) } + [.init(mine:true,text:prompt)]
            return try await Self.shared.borrowed(id,model,rules,turns,limit,update)
        }
    }
    private func borrowed(_ id:MeshPersonID,_ model:String,_ rules:String,_ turns:[MeshMindWord.Turn],_ limit:Int,_ update:@escaping AppleModel.Update) async throws -> String {
        guard hub.people[id]?.trusted == true, let node = hub.minds.first(where:{ hub.person(at:$0)?.id == id && $0.gives.mind == model }) else { throw LocalFailure(meshText("The device whose model you use is not nearby.")) }
        do { return try await hub.ask(node.id,rules:rules,turns:turns,limit:limit) { text,_ in if !text.isEmpty { Task { await update(text) } } }.text }
        catch let no as MeshMindWord.Refusal { throw LocalFailure(meshText(no)) }
    }
}

func meshText(_ key:String) -> String { L10n.string(key,table:.mesh) }
func meshText(_ key:String,_ values:CVarArg...) -> String { String(format:L10n.string(key,table:.mesh),locale:.current,arguments:values) }
func meshText(_ no:MeshMindWord.Refusal) -> String {
    let key = switch no {
    case .off: "That device does not share a model."
    case .people: "Its owner shares the model only with people they know."
    case .busy: "The model is busy. Try again in a moment."
    case .tired: "That device is saving its battery."
    case .spent: "That device has given all the time it shares today."
    case .failed: "The model could not answer."
    case .gone: "The connection to that device was lost."
    }
    return meshText(key)
}
