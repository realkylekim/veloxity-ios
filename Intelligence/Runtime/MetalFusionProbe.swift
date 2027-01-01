import Foundation
import llama

/// Opt-in, process-wide ggml Metal pattern counts. Sample only around a
/// serialized lab run, at synchronized phase boundaries. The upstream debug
/// switch also changes encoder concurrency, so keep it out of speed profiles.
final class MetalFusionProbe {
    private var previous:[String:UInt64]

    init?(enabled:Bool) {
        guard enabled, let snapshot = Self.snapshot() else { return nil }
        previous = snapshot
    }

    func delta() -> [String:UInt64]? {
        guard let now = Self.snapshot() else { return nil }
        defer { previous = now }
        return Self.difference(from:previous,to:now)
    }

    static func difference(from before:[String:UInt64],to after:[String:UInt64]) -> [String:UInt64]? {
        guard before.keys == after.keys else { return nil }
        var result:[String:UInt64] = [:]
        for (name,count) in after {
            guard let prior = before[name], count >= prior else { return nil }
            if count > prior { result[name] = count - prior }
        }
        return result
    }

    private static func snapshot() -> [String:UInt64]? {
        #if DEBUG && os(iOS) && !targetEnvironment(simulator)
        // These two diagnostics use the pinned ggml registry's extension ABI,
        // not a stable cross-version API. Never resolve an unknown revision.
        let pin = "88405c1afe4557e6e90e078650d94d61a3a568aa"
        guard ProcessInfo.processInfo.environment["GGML_METAL_FUSION_DEBUG"] == "1",
              let revision = ggml_commit().flatMap({ String(validatingCString:$0) }),
              revision == pin || revision == String(pin.prefix(9)),
              let version = ggml_version(), String(cString:version) == "1.2.0",
              let registry = ggml_backend_reg_by_name("MTL"),
              ggml_backend_reg_dev_count(registry) == 1,
              let device = ggml_backend_reg_dev_get(registry,0),
              let get = ggml_backend_reg_get_proc_address(registry,"ggml_backend_fusion_get"),
              let read = ggml_backend_reg_get_proc_address(registry,"ggml_backend_fusion_stats_get") else { return nil }

        typealias Handle = UnsafeMutableRawPointer
        typealias Get = @convention(c) (OpaquePointer) -> Handle?
        typealias Read = @convention(c) (Handle,UnsafeMutablePointer<UnsafePointer<CChar>?>?,UnsafeMutablePointer<UInt64>?,Int32) -> Int32
        guard let handle = unsafeBitCast(get,to:Get.self)(device) else { return nil }
        let stats = unsafeBitCast(read,to:Read.self)
        let count = stats(handle,nil,nil,0)
        guard (1...512).contains(count) else { return nil }
        var labels = [UnsafePointer<CChar>?](repeating:nil,count:Int(count))
        var counts = [UInt64](repeating:0,count:Int(count))
        guard stats(handle,&labels,&counts,count) == count else { return nil }
        var snapshot:[String:UInt64] = [:]
        for i in labels.indices {
            guard let pointer = labels[i], let name = String(validatingCString:pointer), !name.isEmpty else { return nil }
            let (sum,overflow) = snapshot[name,default:0].addingReportingOverflow(counts[i])
            guard !overflow else { return nil }
            snapshot[name] = sum
        }
        return snapshot
        #else
        return nil
        #endif
    }
}
