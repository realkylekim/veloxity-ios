import Foundation
import llama

struct ExtendedMemorySettings: Equatable, Codable, Sendable {
    enum Mode: String, Codable, CaseIterable, Sendable { case performance, adaptive, maximumCapacity }
    enum Precision: String, Codable, CaseIterable, Sendable { case f16, q8, q4 }
    enum Streaming: String, Codable, CaseIterable, Sendable { case automatic, mapped, layered }
    var mode: Mode = .adaptive
    var ramMiB = 0
    var diskMiB = 1024
    var precision: Precision = .q8
    var streaming: Streaming = .automatic
    var persistentPrefix = false
    static let changed = Notification.Name("local.extendedMemory.changed")
    private static let key = "local.extendedMemory.v1"
    var bounded: Self {
        var copy = self
        copy.ramMiB = ramMiB <= 0 ? 0 : min(32768,max(256,ramMiB))
        copy.diskMiB = diskMiB <= 0 ? 0 : min(32768,max(128,diskMiB))
        copy.persistentPrefix = persistentPrefix && copy.diskMiB > 0
        return copy
    }
    var prefixLimit: Int { persistentPrefix ? min(512,diskMiB/4) << 20 : 0 }
    static var current: Self {
        get {
            guard let data = UserDefaults.standard.data(forKey:key),
                  let decoded = try? JSONDecoder().decode(Self.self,from:data) else { return Self() }
            return decoded.bounded
        }
        set {
            let old = current, next = newValue.bounded
            guard old != next, let data = try? JSONEncoder().encode(next) else { return }
            UserDefaults.standard.set(data,forKey:key)
            if old.prefixLimit > next.prefixLimit { PrefixCache.trim(to:next.prefixLimit) }
            NotificationCenter.default.post(name:changed,object:nil)
            Task { await LocalEngine.shared.releaseWeights() }
        }
    }
}

/// Budgets are incremental to the existing process. Count runtime scratch,
/// tokenizer, double-buffered reads, active KV and cached tensors separately.
/// Cold KV has exclusive use of the disk budget left after the prefix quota.
enum ExtendedMemory {
    static let unit: Int64 = 1 << 20
    enum Route: String, Codable, Sendable { case native, assisted, unsupported }
    struct Assessment: Sendable {
        let route: Route
        let ramBytes, diskBytes: Int64
        var weightCache = 0
        var activeKV = 0
        var blockBytes = 0
        var context = 0
        var expertCache = 0
        var scratch = 0
    }
    struct Metrics: Codable, Sendable {
        var route: Route = .native
        var readBytes: Int64 = 0
        var writtenBytes: Int64 = 0
        var hitRate: Double?
        var prefixTokens = 0
        var readSeconds: Double = 0
        var servedBytes: Int64 = 0
        var kvReadBytes: Int64 = 0
        var peakHotBytes: Int64 = 0
        var cacheEvictions = 0
        var prefetchHits = 0
        var activeDiskBytes: Int64 = 0
        var expertBudgetBytes: Int64 = 0
        var pressureTrims = 0
        var expertSelections = 0
        var expertProjections = 0
        var writeSeconds: Double = 0
        var precision: ExtendedMemorySettings.Precision?
        var weightReadCalls = 0
        var budgetBytes: Int64 = 0
        var weightHits = 0
        var readAmplification: Double? {
            servedBytes > 0 ? Double(readBytes - kvReadBytes)/Double(servedBytes) : nil
        }
    }

    // Avoid rescanning GGUF metadata on every row of a scrolling library.
    private final class Cached: NSObject {
        let data: StreamedDecoder.Metadata
        init(_ data: StreamedDecoder.Metadata) { self.data = data }
    }
    private static let cache: NSCache<NSString,Cached> = {
        let c = NSCache<NSString,Cached>()
        c.countLimit = 16
        return c
    }()
    private static func metadata(_ file:URL, size:Int64) -> StreamedDecoder.Metadata? {
        guard let attr = try? file.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]),
              let bytes = attr.fileSize, bytes == size, let modified = attr.contentModificationDate else { return nil }
        let key = "\(file.path)|\(size)|\(modified.timeIntervalSince1970)" as NSString
        if let known = cache.object(forKey:key) { return known.data }
        guard let data = try? StreamedDecoder.inspect(file) else { return nil }
        cache.setObject(Cached(data),forKey:key)
        return data
    }
    static func assess(size:Int64, architecture:String?, url:URL? = nil, profile:DeviceProfile = DeviceProfile(),
                       settings:ExtendedMemorySettings = .current, resident:Bool = false,
                       projector:Int64 = 0, context:Int = 16384) -> Assessment {
        let no = Assessment(route:.unsupported, ramBytes:0, diskBytes:0)
        guard size > 0, size <= 64 << 30, projector >= 0, projector <= 64 << 30,
              !MemoryGovernor.shared.shouldAbortActiveGeneration(snapshot:profile.snapshot) else { return no }
        let policy = settings.bounded
        let native = MemoryGovernor.shared.llmPlan(modelFileSize:size,projectorFileSize:projector,
            modelTrainedContext:context,residentAlreadyLoaded:resident,snapshot:profile.snapshot)
        let pool = profile.available > 0 ? profile.available : profile.physical / 2
        let free = max(0,pool - Int64(clamping:native.safetyReserveBytes))
        let ram = min(free,policy.ramMiB > 0 ? Int64(policy.ramMiB)*unit : Int64.max)
        let base = Int64(clamping:native.estimatedTotalBytes)
        let arch = architecture?.lowercased() ?? ""
        let moe = arch.contains("moe") || arch == "llama4"
        let allowLayer = projector == 0 && policy.mode != .performance && policy.streaming != .mapped &&
            (arch.isEmpty || ["llama","qwen2","qwen3","qwen3moe"].contains(arch))
        let preferLayer = allowLayer && (policy.streaming == .layered ||
            (policy.mode == .maximumCapacity && size > ram/2))
        let fits = native.fits && (policy.ramMiB == 0 || base + (resident ? size : 0) <= ram)
        if fits && !preferLayer {
            var result = Assessment(route:.native,ramBytes:base,diskBytes:0)
            if moe && native.useGPUOffload && policy.mode != .performance {
                result.expertCache = Int(min(512*unit,max(0,ram-base)/3))
                if result.expertCache < 64 << 20 { result.expertCache = 0 }
            }
            return result
        }
        guard allowLayer, ram >= 192*unit else { return no }
        let disk = min(max(0, profile.storage - 512*unit),
                       Int64(policy.diskMiB)*unit - Int64(policy.prefixLimit))
        guard let url else {
            // Download candidate only. The installed file must pass the
            // tensor, RoPE and vocabulary checks again before activation.
            guard !arch.isEmpty, profile.storage >= size+512*unit else { return no }
            return Assessment(route:.assisted,ramBytes:ram,diskBytes:0)
        }
        guard let meta = metadata(url,size:size), (1...256).contains(meta.layerCount),
              (1...256).contains(meta.kvHeads), (1...512).contains(meta.headDim),
              (1...524288).contains(meta.vocabSize), (1...262144).contains(meta.ffn),
              (1...32768).contains(meta.width), (1...16<<20).contains(meta.maxRowBytes) else {
            if fits && policy.streaming != .layered { return Assessment(route:.native,ramBytes:base,diskBytes:0) }
            return no
        }
        let values = meta.kvHeads * meta.headDim
        let quantScales = 2*((values+31)/32)
        let row: Int
        switch policy.precision {
        case .f16: row = 2*values
        case .q8: row = values+quantScales
        case .q4: row = (values+1)/2+quantScales
        }
        let perToken = meta.layerCount * 2 * row
        let io = max(meta.maxRowBytes,policy.mode == .maximumCapacity ? 1<<20 : 2<<20)
        let scratch = (96<<20) + 256*meta.vocabSize + 64*4*(10*meta.width + 5*meta.ffn) + 4*io
        let remaining = Int(ram)-scratch
        guard remaining >= max(16<<20,perToken*2) else { return no }
        let hot = min(remaining*2/3,max(16<<20,min(perToken*1024,remaining/3)))
        let maxWindow = min(16384,context,meta.contextLength)
        // Include authentication tags even if pressure shrinks the active
        // block to a single row. Keep space for one partial block per layer.
        let perCold = perToken + 28*meta.layerCount
        let protectedRows = max(0,hot/perToken-128)
        let window = min(maxWindow,protectedRows + Int(disk)/perCold)
        guard window >= 512 else { return no }
        let weights = min(remaining-hot,Int(size),policy.mode == .maximumCapacity ? 256<<20 : 768<<20)
        let cold = min(Int(disk),perCold * window)
        return Assessment(route:.assisted,ramBytes:Int64(scratch + hot + weights),diskBytes:Int64(cold),
                          weightCache:weights,activeKV:hot,blockBytes:io,context:window,scratch:scratch)
    }
}
