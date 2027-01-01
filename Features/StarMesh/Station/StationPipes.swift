import CoreBluetooth
import Foundation
import Network

/// A line over the Wi-Fi of the station itself. It never takes the way over the cellular network or a tunnel.
final class StationWire:StationPipe,@unchecked Sendable {
    let reach = StationReach.wifi, arriving:AsyncStream<Data>
    private let into:AsyncStream<Data>.Continuation, line:NWConnection
    static let port:UInt16 = 7474, host = "192.168.4.1"
    /// `over` asks for one kind of network, to find out whether that very network leads there.
    init(_ host:String,_ port:UInt16,over:NWInterface.InterfaceType? = .wifi) {
        (arriving,into) = AsyncStream.makeStream()
        let how = NWParameters(tls:nil,tcp:{ let tcp = NWProtocolTCP.Options(); tcp.noDelay = true; tcp.connectionTimeout = 6; tcp.enableKeepalive = true; tcp.keepaliveIdle = 20; return tcp }())
        if let over { how.requiredInterfaceType = over }; how.preferNoProxies = true
        line = NWConnection(host:.init(host),port:.init(rawValue:port)!,using:how)
    }
    func start() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (next:CheckedContinuation<Void,any Error>) in
                let once = Once(next)
                line.stateUpdateHandler = { [weak self] state in
                    switch state { case .ready: once.end(nil); case .failed,.cancelled: once.end(StationFault.closed); self?.into.finish(); default: break }
                }
                line.start(queue:.global(qos:.userInitiated))
                DispatchQueue.global().asyncAfter(deadline:.now() + 7) { [line] in if once.end(StationFault.slow) { line.cancel() } }
            }
        } onCancel:{ line.cancel() }
        read()
    }
    private func read() {
        line.receive(minimumIncompleteLength:1,maximumLength:16_384) { [weak self] data,_,done,error in
            guard let self else { return }
            if let data, !data.isEmpty { into.yield(data) }
            if done || error != nil { into.finish(); line.cancel() } else { read() }
        }
    }
    func send(_ data:Data) async throws { try await withCheckedThrowingContinuation { (next:CheckedContinuation<Void,any Error>) in line.send(content:data,completion:.contentProcessed { error in if let error { next.resume(throwing:error) } else { next.resume() } }) } }
    /// iOS tells an app nothing about the strength of Wi-Fi. The station does, for its side.
    func signal() async -> Int? { nil }
    func close() { into.finish(); line.cancel() }
    /// This device stands in the network of a station: the address says so.
    static var near:Bool {
        var first:UnsafeMutablePointer<ifaddrs>?; guard getifaddrs(&first) == 0 else { return false }; defer { freeifaddrs(first) }
        var at = first
        while let one = at?.pointee {
            at = one.ifa_next
            guard let a = one.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), String(cString:one.ifa_name).hasPrefix("en") else { continue }
            let ip = a.withMemoryRebound(to:sockaddr_in.self,capacity:1) { UInt32(bigEndian:$0.pointee.sin_addr.s_addr) }
            if ip >> 8 == 0xC0A804 { return true }
        }
        return false
    }
}
private final class Once:@unchecked Sendable {
    private let lock = NSLock(); private var next:CheckedContinuation<Void,any Error>?
    init(_ next:CheckedContinuation<Void,any Error>) { self.next = next }
    @discardableResult func end(_ error:(any Error)?) -> Bool { let next = lock.withLock { defer { self.next = nil }; return self.next }; guard let next else { return false }; if let error { next.resume(throwing:error) } else { next.resume() }; return true }
}

/// Looks for stations over Bluetooth and opens lines to them.
final class StationRadio:NSObject,CBCentralManagerDelegate,CBPeripheralDelegate,@unchecked Sendable {
    static let service = CBUUID(string:"5A7E3E5B-7D6B-4E0A-9C1B-57A2ED1F5E10"), inbox = CBUUID(string:"5A7E3E5B-7D6B-4E0A-9C1B-57A2ED1F5E11"), outbox = CBUUID(string:"5A7E3E5B-7D6B-4E0A-9C1B-57A2ED1F5E12")
    private let queue = DispatchQueue(label:"starmesh.station.radio")
    private var central:CBCentralManager?, near:[UUID:CBPeripheral] = [:], lines:[UUID:Line] = [:]
    private let found:@Sendable (UUID,String,Int)->Void, changed:@Sendable (Bool)->Void
    init(found:@escaping @Sendable (UUID,String,Int)->Void,changed:@escaping @Sendable (Bool)->Void) { self.found = found; self.changed = changed }
    func start() { queue.async { [self] in if central == nil { central = CBCentralManager(delegate:self,queue:queue,options:[CBCentralManagerOptionShowPowerAlertKey:false]) } else { look() } } }
    func stop() { queue.async { [self] in central?.stopScan(); for one in Array(lines.values) { one.finish() }; near = [:]; central = nil } }
    private func look() { guard central?.state == .poweredOn else { return }; central?.scanForPeripherals(withServices:[Self.service],options:[CBCentralManagerScanOptionAllowDuplicatesKey:false]) }
    /// Asks again who is there, for a signal that is fresh.
    func again() { queue.async { [self] in guard central?.state == .poweredOn else { return }; central?.stopScan(); look() } }

    func connect(_ id:UUID) async throws -> any StationPipe {
        try await withCheckedThrowingContinuation { next in
            queue.async { [self] in
                guard let central, central.state == .poweredOn, let one = near[id] ?? central.retrievePeripherals(withIdentifiers:[id]).first else { next.resume(throwing:StationFault.closed); return }
                lines[id]?.finish(); near[id] = one; one.delegate = self
                let line = Line(one,queue,next) { [weak self] in self?.lines[id] = nil; self?.central?.cancelPeripheralConnection(one) }
                lines[id] = line; central.connect(one)
                queue.asyncAfter(deadline:.now() + 12) { [weak line] in line?.late() }
            }
        }
    }
    func centralManagerDidUpdateState(_ central:CBCentralManager) { changed(central.state == .poweredOn); if central.state == .poweredOn { look() } else { for one in Array(lines.values) { one.finish() } } }
    func centralManager(_ central:CBCentralManager,didDiscover one:CBPeripheral,advertisementData data:[String:Any],rssi:NSNumber) { near[one.identifier] = one; found(one.identifier,data[CBAdvertisementDataLocalNameKey] as? String ?? one.name ?? "",rssi.intValue) }
    func centralManager(_ central:CBCentralManager,didConnect one:CBPeripheral) { one.discoverServices([Self.service]) }
    func centralManager(_ central:CBCentralManager,didFailToConnect one:CBPeripheral,error:(any Error)?) { lines[one.identifier]?.finish() }
    func centralManager(_ central:CBCentralManager,didDisconnectPeripheral one:CBPeripheral,error:(any Error)?) { lines[one.identifier]?.finish() }
    func peripheral(_ one:CBPeripheral,didDiscoverServices error:(any Error)?) { guard let service = one.services?.first(where:{ $0.uuid == Self.service }) else { lines[one.identifier]?.finish(); return }; one.discoverCharacteristics([Self.inbox,Self.outbox],for:service) }
    func peripheral(_ one:CBPeripheral,didDiscoverCharacteristicsFor service:CBService,error:(any Error)?) {
        guard let line = lines[one.identifier], let to = service.characteristics?.first(where:{ $0.uuid == Self.inbox }), let from = service.characteristics?.first(where:{ $0.uuid == Self.outbox }) else { lines[one.identifier]?.finish(); return }
        line.inbox = to; one.setNotifyValue(true,for:from)
    }
    func peripheral(_ one:CBPeripheral,didUpdateNotificationStateFor from:CBCharacteristic,error:(any Error)?) { if error == nil, from.isNotifying { lines[one.identifier]?.ready() } else { lines[one.identifier]?.finish() } }
    func peripheral(_ one:CBPeripheral,didUpdateValueFor from:CBCharacteristic,error:(any Error)?) { if let data = from.value { lines[one.identifier]?.came(data) } }
    func peripheralIsReady(toSendWriteWithoutResponse one:CBPeripheral) { lines[one.identifier]?.push() }
    func peripheral(_ one:CBPeripheral,didReadRSSI rssi:NSNumber,error:(any Error)?) { lines[one.identifier]?.measured(error == nil ? rssi.intValue : nil) }

    /// Everything in here runs on the queue of the radio.
    private final class Line:StationPipe,@unchecked Sendable {
        let reach = StationReach.bluetooth, arriving:AsyncStream<Data>
        private let into:AsyncStream<Data>.Continuation, one:CBPeripheral, queue:DispatchQueue, ended:()->Void
        var inbox:CBCharacteristic?
        private var opening:CheckedContinuation<any StationPipe,any Error>?, out = Data(), waiting:CheckedContinuation<Void,any Error>?, asking:[CheckedContinuation<Int?,Never>] = [], over = false
        init(_ one:CBPeripheral,_ queue:DispatchQueue,_ opening:CheckedContinuation<any StationPipe,any Error>,_ ended:@escaping ()->Void) { self.one = one; self.queue = queue; self.opening = opening; self.ended = ended; (arriving,into) = AsyncStream.makeStream() }
        func ready() { opening?.resume(returning:self); opening = nil }
        func late() { if opening != nil { finish() } }
        func came(_ data:Data) { into.yield(data) }
        func push() {
            guard let inbox, !over else { return }
            let most = one.maximumWriteValueLength(for:.withoutResponse)
            while !out.isEmpty, one.canSendWriteWithoutResponse { one.writeValue(Data(out.prefix(most)),for:inbox,type:.withoutResponse); out = Data(out.dropFirst(most)) }
            if out.isEmpty { waiting?.resume(); waiting = nil }
        }
        func send(_ data:Data) async throws { try await withCheckedThrowingContinuation { (next:CheckedContinuation<Void,any Error>) in queue.async { [self] in guard !over else { next.resume(throwing:StationFault.closed); return }; out.append(data); waiting?.resume(); waiting = next; push() } } }
        func measured(_ rssi:Int?) { asking.forEach { $0.resume(returning:rssi) }; asking = [] }
        func signal() async -> Int? { await withCheckedContinuation { next in queue.async { [self] in guard !over else { next.resume(returning:nil); return }; asking.append(next); if asking.count == 1 { one.readRSSI() } } } }
        func finish() {
            guard !over else { return }
            over = true; opening?.resume(throwing:StationFault.closed); opening = nil; waiting?.resume(throwing:StationFault.closed); waiting = nil; measured(nil); into.finish(); ended()
        }
        func close() { queue.async { [self] in finish() } }
    }
}
