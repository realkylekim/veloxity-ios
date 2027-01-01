import CoreBluetooth
import Foundation

/// A Bluetooth LE channel. Slow, but it reaches through where Wi-Fi is off. Letters fit; models should wait for Wi-Fi.
final class BluePipe:NSObject,MeshPipe,StreamDelegate,@unchecked Sendable {
    let kind = MeshLinkKind.bluetooth, arriving:AsyncStream<Data>
    private let into:AsyncStream<Data>.Continuation, channel:CBL2CAPChannel
    private var framer = MeshFramer(), out = Data(), waiting:[(Int,CheckedContinuation<Void,any Error>)] = [], sent = 0, given = 0, over = false
    var ended:(@Sendable ()->Void)?
    private var ends:[Stream] { [channel.inputStream,channel.outputStream] }
    /// Streams need a thread that listens.
    private static let loop:RunLoop = {
        let ready = DispatchSemaphore(value:0); nonisolated(unsafe) var made:RunLoop!
        let thread = Thread { made = .current; made.add(NSMachPort(),forMode:.default); ready.signal(); while true { RunLoop.current.run(mode:.default,before:.distantFuture) } }
        thread.name = "starmesh.bluetooth"; thread.start(); ready.wait(); return made
    }()
    init(_ channel:CBL2CAPChannel) {
        self.channel = channel; (arriving,into) = AsyncStream.makeStream(); super.init()
        Self.loop.perform { [self] in for one in ends { one.delegate = self; one.schedule(in:Self.loop,forMode:.default); one.open() } }
    }
    func stream(_ stream:Stream,handle event:Stream.Event) {
        switch event {
        case .hasBytesAvailable:
            var buffer = [UInt8](repeating:0,count:4096)
            while channel.inputStream.hasBytesAvailable { let got = channel.inputStream.read(&buffer,maxLength:buffer.count); guard got > 0 else { break }; do { for piece in try framer.take(Data(buffer[..<got])) { into.yield(piece) } } catch { finish(); return } }
        case .hasSpaceAvailable: push()
        case .endEncountered,.errorOccurred: finish()
        default: break
        }
    }
    private func push() {
        while !out.isEmpty, channel.outputStream.hasSpaceAvailable {
            let piece = [UInt8](out.prefix(2048)), many = channel.outputStream.write(piece,maxLength:piece.count)
            guard many > 0 else { break }
            out = Data(out.dropFirst(many)); sent += many
        }
        while let first = waiting.first, first.0 <= sent { waiting.removeFirst().1.resume() }
    }
    func send(_ data:Data) async throws {
        try await withCheckedThrowingContinuation { (next:CheckedContinuation<Void,any Error>) in
            Self.loop.perform { [self] in
                guard !over else { next.resume(throwing:MeshFault.closed); return }
                let framed = MeshFramer.wrap(data); out.append(framed); given += framed.count; waiting.append((given,next)); push()
            }
        }
    }
    private func finish() {
        guard !over else { return }
        over = true
        for one in ends { one.close(); one.remove(from:Self.loop,forMode:.default) }
        waiting.forEach { $0.1.resume(throwing:MeshFault.closed) }; waiting = []; into.finish(); ended?(); ended = nil
    }
    func close() { Self.loop.perform { [self] in finish() } }
}

final class BluePort:NSObject,MeshPort,CBCentralManagerDelegate,CBPeripheralDelegate,CBPeripheralManagerDelegate,@unchecked Sendable {
    let kind = MeshLinkKind.bluetooth
    private static let service = CBUUID(string:"5A7E3E5B-7D6B-4E0A-9C1B-57A2ED1F5E01"), door = CBUUID(string:"5A7E3E5B-7D6B-4E0A-9C1B-57A2ED1F5E02")
    private let queue = DispatchQueue(label:"starmesh.bluetooth.manager")
    private var central:CBCentralManager?, shown:CBPeripheralManager?
    private var mine = "", seen = true, running = false, psm:CBL2CAPPSM = 0
    private var near:[UUID:CBPeripheral] = [:], rest:[UUID:Date] = [:], names:[UUID:String] = [:], pipes:[UUID:BluePipe] = [:]
    private var line:(@Sendable (any MeshPipe)->Void)?, state:(@Sendable (MeshPortState)->Void)?
    func start(_ address:MeshAddress,seen:Bool,line:@escaping @Sendable (any MeshPipe)->Void,state:@escaping @Sendable (MeshPortState)->Void) {
        queue.async { [self] in
            halt(); mine = address; self.seen = seen; running = true; self.line = line; self.state = state
            central = CBCentralManager(delegate:self,queue:queue,options:[CBCentralManagerOptionShowPowerAlertKey:false])
            if seen { shown = CBPeripheralManager(delegate:self,queue:queue,options:[CBPeripheralManagerOptionShowPowerAlertKey:false]) }
        }
    }
    private func halt() {
        running = false; central?.delegate = nil; if central?.state == .poweredOn { central?.stopScan(); near.values.forEach { central?.cancelPeripheralConnection($0) } }
        shown?.delegate = nil; if shown?.state == .poweredOn { shown?.stopAdvertising(); if psm != 0 { shown?.unpublishL2CAPChannel(psm) }; shown?.removeAllServices() }
        pipes.values.forEach { $0.close() }; central = nil; shown = nil; near = [:]; rest = [:]; names = [:]; pipes = [:]; psm = 0
    }
    func stop() { queue.async { [self] in halt(); state?(.off) } }

    // Looking
    func centralManagerDidUpdateState(_ central:CBCentralManager) {
        switch central.state {
        case .poweredOn: state?(.looking); central.scanForPeripherals(withServices:[Self.service])
        case .unauthorized: state?(.denied)
        case .poweredOff,.unsupported: state?(.missing)
        default: break
        }
    }
    func centralManager(_ central:CBCentralManager,didDiscover one:CBPeripheral,advertisementData:[String:Any],rssi:NSNumber) {
        guard running, near[one.identifier] == nil, near.count < 5, rest[one.identifier].map({ $0 < Date() }) ?? true else { return }
        near[one.identifier] = one; one.delegate = self; central.connect(one)
        // iOS waits for ever by itself.
        queue.asyncAfter(deadline:.now() + 20) { [weak self] in if let self, near[one.identifier] === one, pipes[one.identifier] == nil { leave(one,60) } }
    }
    private func leave(_ one:CBPeripheral,_ pause:TimeInterval) {
        rest[one.identifier] = Date() + pause; near[one.identifier] = nil; pipes.removeValue(forKey:one.identifier)?.close(); if central?.state == .poweredOn { central?.cancelPeripheralConnection(one); central?.stopScan(); central?.scanForPeripherals(withServices:[Self.service]) }
        queue.asyncAfter(deadline:.now() + pause + 1) { [weak self] in if let central = self?.central, central.state == .poweredOn { central.stopScan(); central.scanForPeripherals(withServices:[Self.service]) } }
    }
    func centralManager(_ central:CBCentralManager,didConnect one:CBPeripheral) { one.discoverServices([Self.service]) }
    func centralManager(_ central:CBCentralManager,didFailToConnect one:CBPeripheral,error:(any Error)?) { leave(one,15) }
    func centralManager(_ central:CBCentralManager,didDisconnectPeripheral one:CBPeripheral,error:(any Error)?) { if near[one.identifier] != nil { leave(one,6) } }
    func peripheral(_ one:CBPeripheral,didDiscoverServices error:(any Error)?) { guard let service = one.services?.first(where:{ $0.uuid == Self.service }) else { leave(one,60); return }; one.discoverCharacteristics([Self.door],for:service) }
    func peripheral(_ one:CBPeripheral,didDiscoverCharacteristicsFor service:CBService,error:(any Error)?) { guard let door = service.characteristics?.first(where:{ $0.uuid == Self.door }) else { leave(one,60); return }; one.readValue(for:door) }
    func peripheral(_ one:CBPeripheral,didUpdateValueFor door:CBCharacteristic,error:(any Error)?) {
        guard let value = door.value, value.count == 18 else { leave(one,60); return }
        let theirs = Data(value.dropFirst(2)).hex
        // The other side calls when its address is the smaller one.
        guard theirs != mine, !seen || mine < theirs else { leave(one,120); return }
        one.openL2CAPChannel(CBL2CAPPSM(value[value.startIndex]) << 8 | CBL2CAPPSM(value[value.startIndex + 1]))
    }
    func peripheral(_ one:CBPeripheral,didOpen channel:CBL2CAPChannel?,error:(any Error)?) {
        guard let channel, running else { leave(one,15); return }
        let pipe = BluePipe(channel); pipes[one.identifier] = pipe
        pipe.ended = { [weak self] in self?.queue.async { if self?.near[one.identifier] != nil { self?.leave(one,6) } } }
        line?(pipe)
    }

    // Being found
    func peripheralManagerDidUpdateState(_ shown:CBPeripheralManager) { if shown.state == .poweredOn, running { shown.publishL2CAPChannel(withEncryption:false) } }
    func peripheralManager(_ shown:CBPeripheralManager,didPublishL2CAPChannel psm:CBL2CAPPSM,error:(any Error)?) {
        guard error == nil, running, let address = Data(hex:mine) else { return }
        self.psm = psm
        let service = CBMutableService(type:Self.service,primary:true)
        service.characteristics = [CBMutableCharacteristic(type:Self.door,properties:.read,value:Data([UInt8(psm >> 8),UInt8(psm & 255)]) + address,permissions:.readable)]
        shown.add(service); shown.startAdvertising([CBAdvertisementDataServiceUUIDsKey:[Self.service]])
    }
    func peripheralManager(_ shown:CBPeripheralManager,didOpen channel:CBL2CAPChannel?,error:(any Error)?) { if let channel, running { line?(BluePipe(channel)) } }
}
