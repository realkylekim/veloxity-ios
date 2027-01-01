import Foundation

/// What the tunnel tells the app about itself. Everything in it has been measured.
struct NetReport:Codable,Sendable,Equatable {
    struct Exit:Codable,Sendable,Equatable,Identifiable { let id:MeshAddress, person:MeshPersonID?, name:String, steps:Int, delay:Double?, loss:Double, main:Bool, ready:Bool, refused:UInt8?, path:[MeshAddress] }
    var exits:[Exit] = [], up:Int64 = 0, down:Int64 = 0, upRate = 0.0, downRate = 0.0, streams = 0, since:Date?, suite:MeshSuite?, nodes = 0, bytes = 0
}
/// The client of the gateway: packets of the system on one side, the mesh on the other.
actor NetClient {
    private let node:MeshNode, write:@Sendable ([Data])->Void
    private var stack = NetStack(), chooser = NetChooser(), wish:NetWish
    private var map = MeshMap(), clock:Task<Void,Never>?, listening:Task<Void,Never>?
    private var direct:NetExit?, since:Date?, rates = (Int64(0),Int64(0),ContinuousClock.now,0.0,0.0)
    private var trust:[MeshPersonID:Bool], me:MeshPersonID = ""
    /// Called when the first exit is there and when the last has gone.
    private var online:(@Sendable (Bool)->Void)?, was = false
    private let home:Bool
    private static let here = "direct"

    /// `trust` holds the people this device knows, and whether they were met in person.
    init(_ node:MeshNode,wish:NetWish,trust:[MeshPersonID:Bool],home:Bool = false,write:@escaping @Sendable ([Data])->Void) { stack.home = home; self.home = home; self.node = node; self.wish = wish; self.trust = trust; self.write = write }
    func start(online:(@Sendable (Bool)->Void)? = nil) async {
        self.online = online; me = await node.keys.card("").id
        let made = NetExit(inner:home) { [weak self] data,_ in await self?.take(data,Self.here) }
        var terms = NetTerms(); terms.on = true; terms.mobile = true; terms.most = 1
        await made.set(terms); await made.take([.ask],from:Self.here,why:nil); direct = made
        listening = Task { [weak self,node] in for await event in node.events { await self?.take(event) } }
        clock = Task { [weak self] in while !Task.isCancelled { await self?.tick(); try? await Task.sleep(for:.seconds(1)) } }
    }
    func stop() async { clock?.cancel(); listening?.cancel(); await direct?.close(); await node.stop() }
    func set(_ wish:NetWish,trust:[MeshPersonID:Bool]) { self.wish = wish; self.trust = trust; see() }

    private func take(_ event:MeshNode.Event) {
        switch event {
        case .map(let new): map = new; see()
        case .letter(let inner,_,let from): if inner.body.first == NetFrame.mark { take(inner.body,from) }
        default: break
        }
    }
    private func allowed(_ who:MeshPersonID?) -> Bool { switch wish.people { case .everyone: true; case .known: who.flatMap { trust[$0] } != nil; case .verified: who.flatMap { trust[$0] } == true; case .nobody: false } }
    private func see() {
        let before = Set(chooser.exits.keys)
        chooser.see(map.nodes.values.compactMap { node in
            guard let sign = node.exit, sign.free > 0 || before.contains(node.id), let steps = node.steps, steps <= wish.steps else { return nil }
            let who = node.card?.id ?? node.known
            // The app on this same device can be seen from here too. Its internet is what is missing.
            guard who == nil || who != me else { return nil }
            guard allowed(who), wish.exit.isEmpty || who == wish.exit else { return nil }
            return .init(id:node.id,person:who,name:node.card?.name ?? "",steps:steps,sign:sign,verified:who.flatMap { trust[$0] } == true)
        })
        for gone in before.subtracting(chooser.exits.keys) { stack.lost(gone) }
        flush(); note()
    }
    private func note() { let now = chooser.main != nil; guard now != was else { return }; was = now; since = now ? Date() : nil; online?(now) }
    private func take(_ data:Data,_ from:MeshAddress) {
        guard from == Self.here || chooser.exits[from] != nil else { return }
        for frame in NetFrame.read(data) {
            switch frame {
            case .welcome,.no,.answer: if from != Self.here { if case .no = frame { stack.lost(from) }; chooser.take(frame,from:from); note() }
            default: stack.take(frame,from:from)
            }
        }
        flush()
    }
    /// Packets of the apps on this device.
    func take(_ packets:[Data]) {
        let wish = wish, names = stack.names; var chooser = chooser
        stack.choose = { host,_ in
            guard let host else { return chooser.pick(spread:false) ?? (wish.strict ? nil : Self.here) }
            switch NetRule.way(wish.rules,host,names[host],wish.reach) { case .mesh: return chooser.pick(spread:wish.spread) ?? (wish.strict ? nil : Self.here); case .direct: return Self.here; case .block: return nil }
        }
        for one in packets { stack.take(one) }
        stack.choose = { _,_ in nil }
        self.chooser = chooser
        flush()
    }
    private var sending:Set<MeshAddress> = []
    private func flush() {
        if !stack.toApps.isEmpty { write(stack.toApps); stack.toApps = [] }
        for exit in stack.toExits.keys where !sending.contains(exit) { sending.insert(exit); Task { await drain(exit) } }
    }
    /// One after another for each exit, so that the order holds and nothing piles up in the radio.
    private func drain(_ exit:MeshAddress) async {
        while let all = stack.toExits[exit], !all.isEmpty {
            var some:[NetFrame] = [], size = 0
            for one in all { let many = one.bytes.count; if !some.isEmpty, size + many > 32_000 { break }; some.append(one); size += many }
            if some.count == all.count { stack.toExits[exit] = nil } else { stack.toExits[exit]!.removeFirst(some.count) }
            if exit == Self.here { await direct?.take(some,from:Self.here,why:nil) } else { _ = await node.pass(NetFrame.pack(some),to:exit,bulk:size > 20_000) }
        }
        sending.remove(exit)
    }
    private func tick() {
        stack.tick()
        for (id,frame) in chooser.work() { stack.toExits[id,default:[]].append(frame) }
        let now = ContinuousClock.now, took = max(0.2,(now - rates.2) / .seconds(1))
        rates = (stack.up,stack.down,now,Double(stack.up - rates.0) / took,Double(stack.down - rates.1) / took)
        flush(); note()
    }
    func report() async -> NetReport {
        let suite:MeshSuite? = if let main = chooser.main { await node.tunnel(to:main) } else { nil }
        return NetReport(exits:chooser.exits.values.sorted { NetChooser.cost($0) < NetChooser.cost($1) }.map { e in
            .init(id:e.id,person:e.person,name:e.name,steps:e.steps,delay:e.delay,loss:e.loss,main:e.id == chooser.main,ready:e.state == .ready,refused:{ if case .refused(let why) = e.state { why.rawValue } else { nil } }(),path:map.ways[e.id] ?? [])
        },up:stack.up,down:stack.down,upRate:rates.3,downRate:rates.4,streams:stack.streams,since:since,suite:suite,nodes:map.nodes.count,bytes:NetMemory.used)
    }
}
enum NetMemory {
    /// What the process takes up, the number iOS judges a tunnel by.
    static var used:Int {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let done = withUnsafeMutablePointer(to:&info) { $0.withMemoryRebound(to:integer_t.self,capacity:Int(count)) { task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),$0,&count) } }
        return done == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }
}
