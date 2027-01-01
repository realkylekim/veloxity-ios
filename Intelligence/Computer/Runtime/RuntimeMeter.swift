import Darwin
import Foundation

/// What the Linux on this device costs right now. Everything here is measured when somebody asks and never in between.
struct RuntimeReading:Equatable,Sendable {
    var at = Date()
    /// Shares of one processor core: 1.5 is one and a half cores.
    var linux = 0.0, app = 0.0
    /// Bytes. `held` is what the whole app has in memory as iOS counts it, `ceiling` what it may have.
    var held:UInt64 = 0, ceiling:UInt64 = 0, squeezed:UInt64 = 0
    var figures = VXLinuxFigures()
    var heat = ProcessInfo.ThermalState.nominal
}
extension VXLinuxFigures:@retroactive Equatable {
    public static func == (a:Self,b:Self) -> Bool { withUnsafeBytes(of:a) { a in withUnsafeBytes(of:b) { b in a.elementsEqual(b) } } }
    /// The share of searches for a piece of code that ended at once. Nil until there were enough to mean something.
    var hits:Double? { lookups > 1000 ? Double(hits_) / Double(lookups) : nil }
}
enum RuntimeMeter {
    /// The numbers of one machine, or of all of them.
    static func figures(_ machine:String? = nil) -> VXLinuxFigures { var out = VXLinuxFigures(); VXLinuxMeasure(machine,&out); return out }
    static func read(_ machine:String? = nil) -> RuntimeReading {
        var now = RuntimeReading()
        (now.linux,now.app) = cores()
        let memory = MemoryGovernor.shared.snapshot()
        now.held = memory.physicalFootprintBytes; now.ceiling = memory.effectiveProcessLimitBytes; now.heat = memory.thermalState
        now.squeezed = squeezed(); now.figures = figures(machine)
        return now
    }
    private static func squeezed() -> UInt64 {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let state = withUnsafeMutablePointer(to:&info) { $0.withMemoryRebound(to:integer_t.self,capacity:Int(count)) { task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),$0,&count) } }
        return state == KERN_SUCCESS ? info.compressed : 0
    }
    /// Each process of the Linux is a thread here, and its name ends with its number.
    static func isGuest(_ name:String) -> Bool { guard let dash = name.lastIndex(of:"-") else { return false }; let tail = name[name.index(after:dash)...]; return !tail.isEmpty && tail.count <= 6 && tail.allSatisfy(\.isNumber) }
    private static func cores() -> (linux:Double,app:Double) {
        var list:thread_act_array_t?, count = mach_msg_type_number_t(0)
        guard task_threads(mach_task_self_,&list,&count) == KERN_SUCCESS, let list else { return (0,0) }
        defer { vm_deallocate(mach_task_self_,vm_address_t(UInt(bitPattern:list)),vm_size_t(Int(count) * MemoryLayout<thread_t>.stride)) }
        var linux = 0.0, app = 0.0
        for at in 0..<Int(count) {
            defer { mach_port_deallocate(mach_task_self_,list[at]) }
            var info = thread_extended_info_data_t(), size = mach_msg_type_number_t(MemoryLayout<thread_extended_info_data_t>.size / MemoryLayout<natural_t>.size)
            let state = withUnsafeMutablePointer(to:&info) { $0.withMemoryRebound(to:integer_t.self,capacity:Int(size)) { thread_info(list[at],thread_flavor_t(THREAD_EXTENDED_INFO),$0,&size) } }
            guard state == KERN_SUCCESS else { continue }
            let share = Double(info.pth_cpu_usage) / Double(TH_USAGE_SCALE)
            let name = withUnsafeBytes(of:info.pth_name) { String(decoding:$0.prefix { $0 != 0 },as:UTF8.self) }
            if isGuest(name) { linux += share } else { app += share }
        }
        return (linux,app)
    }
}
