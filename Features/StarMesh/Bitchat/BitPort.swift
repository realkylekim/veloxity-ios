import CoreBluetooth
import Foundation

/// The radio side of Bitchat. Every device looks for others and can be found, both at once.
final class BitPort:NSObject,CBCentralManagerDelegate,CBPeripheralDelegate,CBPeripheralManagerDelegate,@unchecked Sendable {
    static let service = CBUUID(string:"F47B5E2D-4A9E-4C5A-9B3F-8E1D2C3A4B5C"), door = CBUUID(string:"A1B2C3D4-E5F6-4A5B-8C9D-0E1F2A3B4C5D")
    private let queue = DispatchQueue(label:"starmesh.bitchat")
    private var central:CBCentralManager?, shown:CBPeripheralManager?, mine:CBMutableCharacteristic?
    private var near:[UUID:CBPeripheral] = [:], rest:[UUID:Date] = [:], calls:[UUID:Call] = [:], guests:[UUID:Guest] = [:], long:[UUID:Data] = [:]
    private var running = false
    private let mesh:BitMesh, state:@Sendable (MeshPortState)->Void
    init(_ mesh:BitMesh,state:@escaping @Sendable (MeshPortState)->Void) { self.mesh = mesh; self.state = state }

    /// A device this one has called. It writes there.
    private final class Call:BitLink,@unchecked Sendable {
        let id = UUID(), one:CBPeripheral, door:CBCharacteristic, limit:Int
        weak var port:BitPort?
        var line:[Data] = []
        init(_ one:CBPeripheral,_ door:CBCharacteristic,_ port:BitPort) { self.one = one; self.door = door; self.port = port; limit = max(64,min(512,one.maximumWriteValueLength(for:.withoutResponse))) }
        func send(_ data:Data) { port?.queue.async { [self] in guard line.count < 800 else { return }; line.append(data); push() } }
        func push() { while !line.isEmpty, one.state == .connected, one.canSendWriteWithoutResponse { one.writeValue(line.removeFirst(),for:door,type:.withoutResponse) } }
    }
    /// A device that has called this one. It is told.
    private final class Guest:BitLink,@unchecked Sendable {
        let id = UUID(), one:CBCentral, limit:Int
        weak var port:BitPort?
        var line:[Data] = []
        init(_ one:CBCentral,_ port:BitPort) { self.one = one; self.port = port; limit = max(64,min(512,one.maximumUpdateValueLength)) }
        func send(_ data:Data) { port?.queue.async { [self] in guard line.count < 800 else { return }; line.append(data); push() } }
        func push() { guard let port, let door = port.mine else { return }; while let first = line.first, port.shown?.updateValue(first,for:door,onSubscribedCentrals:[one]) == true { line.removeFirst() } }
    }

    func start() { queue.async { [self] in
        halt(); running = true
        central = CBCentralManager(delegate:self,queue:queue,options:[CBCentralManagerOptionShowPowerAlertKey:false]); shown = CBPeripheralManager(delegate:self,queue:queue,options:[CBPeripheralManagerOptionShowPowerAlertKey:false])
    } }
    func stop() { queue.asyncAfter(deadline:.now() + 0.2) { [self] in halt(); state(.off) } }
    private func halt() {
        running = false; central?.delegate = nil; if central?.state == .poweredOn { central?.stopScan(); near.values.forEach { central?.cancelPeripheralConnection($0) } }
        shown?.delegate = nil; if shown?.state == .poweredOn { shown?.stopAdvertising(); shown?.removeAllServices() }
        for link in calls.values { drop(link.id) }; for link in guests.values { drop(link.id) }
        central = nil; shown = nil; mine = nil; near = [:]; rest = [:]; calls = [:]; guests = [:]; long = [:]
    }
    private func drop(_ link:UUID) { Task { [mesh] in await mesh.detach(link) } }
    /// In the order in which it came.
    private var last:Task<Void,Never>?
    private func hand(_ data:Data,_ link:UUID,whole:Bool) { let before = last; last = Task { [mesh] in await before?.value; await mesh.take(data,from:link,whole:whole) } }

    // Looking
    func centralManagerDidUpdateState(_ central:CBCentralManager) {
        switch central.state { case .poweredOn: state(.looking); scan(); case .unauthorized: state(.denied); case .poweredOff,.unsupported: state(.missing); default: break }
    }
    private func scan() { guard let central, central.state == .poweredOn, running else { return }; central.stopScan(); central.scanForPeripherals(withServices:[Self.service]) }
    func centralManager(_ central:CBCentralManager,didDiscover one:CBPeripheral,advertisementData:[String:Any],rssi:NSNumber) {
        guard running, near[one.identifier] == nil, near.count < 5, rest[one.identifier].map({ $0 < Date() }) ?? true else { return }
        near[one.identifier] = one; one.delegate = self; central.connect(one)
        queue.asyncAfter(deadline:.now() + 15) { [weak self] in if let self, near[one.identifier] === one, calls[one.identifier] == nil { leave(one,40) } }
    }
    private func leave(_ one:CBPeripheral,_ pause:TimeInterval) {
        rest[one.identifier] = Date() + pause; near[one.identifier] = nil
        if let call = calls.removeValue(forKey:one.identifier) { drop(call.id) }
        if central?.state == .poweredOn { central?.cancelPeripheralConnection(one) }
        queue.asyncAfter(deadline:.now() + pause + 0.5) { [weak self] in self?.scan() }
    }
    func centralManager(_ central:CBCentralManager,didConnect one:CBPeripheral) { one.discoverServices([Self.service]) }
    func centralManager(_ central:CBCentralManager,didFailToConnect one:CBPeripheral,error:(any Error)?) { leave(one,15) }
    func centralManager(_ central:CBCentralManager,didDisconnectPeripheral one:CBPeripheral,error:(any Error)?) { if near[one.identifier] != nil { leave(one,4) } }
    func peripheral(_ one:CBPeripheral,didDiscoverServices error:(any Error)?) { guard let service = one.services?.first(where:{ $0.uuid == Self.service }) else { leave(one,60); return }; one.discoverCharacteristics([Self.door],for:service) }
    func peripheral(_ one:CBPeripheral,didDiscoverCharacteristicsFor service:CBService,error:(any Error)?) { guard let door = service.characteristics?.first(where:{ $0.uuid == Self.door }) else { leave(one,60); return }; one.setNotifyValue(true,for:door) }
    func peripheral(_ one:CBPeripheral,didUpdateNotificationStateFor door:CBCharacteristic,error:(any Error)?) {
        guard door.isNotifying, running, calls[one.identifier] == nil else { return }
        let call = Call(one,door,self); calls[one.identifier] = call
        Task { [mesh] in await mesh.attach(call) }
    }
    func peripheral(_ one:CBPeripheral,didUpdateValueFor door:CBCharacteristic,error:(any Error)?) { if let data = door.value, let call = calls[one.identifier] { hand(data,call.id,whole:false) } }
    func peripheralIsReady(toSendWriteWithoutResponse one:CBPeripheral) { calls[one.identifier]?.push() }

    // Being found
    func peripheralManagerDidUpdateState(_ shown:CBPeripheralManager) {
        guard shown.state == .poweredOn, running else { return }
        let door = CBMutableCharacteristic(type:Self.door,properties:[.read,.write,.writeWithoutResponse,.notify],value:nil,permissions:[.readable,.writeable])
        let service = CBMutableService(type:Self.service,primary:true); service.characteristics = [door]; mine = door
        shown.add(service); shown.startAdvertising([CBAdvertisementDataServiceUUIDsKey:[Self.service]])
    }
    func peripheralManager(_ shown:CBPeripheralManager,central:CBCentral,didSubscribeTo door:CBCharacteristic) {
        guard running, guests.count < 8 else { return }
        let guest = Guest(central,self); guests[central.identifier] = guest
        Task { [mesh] in await mesh.attach(guest) }
    }
    func peripheralManager(_ shown:CBPeripheralManager,central:CBCentral,didUnsubscribeFrom door:CBCharacteristic) { if let guest = guests.removeValue(forKey:central.identifier) { drop(guest.id) } }
    func peripheralManagerIsReady(toUpdateSubscribers shown:CBPeripheralManager) { guests.values.forEach { $0.push() } }
    func peripheralManager(_ shown:CBPeripheralManager,didReceiveWrite requests:[CBATTRequest]) {
        guard let first = requests.first else { return }
        for one in requests {
            guard let data = one.value, let guest = guests[one.central.identifier] else { continue }
            // A long write comes in pieces that say where they belong.
            if requests.count > 1 || one.offset > 0 { var held = long[guest.id] ?? Data(); if one.offset == 0 { held = Data() }; guard one.offset == held.count, held.count < 1_000_000 else { continue }; held += data; long[guest.id] = held }
            else { hand(data,guest.id,whole:true) }
        }
        if let guest = guests[first.central.identifier], let held = long.removeValue(forKey:guest.id) { hand(held,guest.id,whole:true) }
        shown.respond(to:first,withResult:.success)
    }
    func peripheralManager(_ shown:CBPeripheralManager,didReceiveRead one:CBATTRequest) { one.value = Data(); shown.respond(to:one,withResult:.success) }
}
