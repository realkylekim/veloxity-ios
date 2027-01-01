import Foundation
import CoreML
import CryptoKit
import llama
import Metal
import os

struct LocalFailure: LocalizedError {
    var errorDescription:String?
    /// It ran and wrote nothing. To a question beside the answer that is an answer too.
    var silent = false
    init(_ message:String,silent:Bool = false) { errorDescription = L10n.string(message, table: .common); self.silent = silent }
}

struct DeviceProfile {
    let snapshot: MemorySnapshot
    let physical: Int64
    let available: Int64
    let effectiveLimit: Int64
    let footprint: Int64
    let gpuWorkingSet: Int64
    let storage: Int64
    let gpu: String
    let thermal: ProcessInfo.ThermalState

    init(snapshot: MemorySnapshot = MemoryGovernor.shared.snapshot()) {
        self.snapshot = snapshot
        self.physical = Int64(clamping: snapshot.physicalMemoryBytes)
        self.available = Int64(clamping: snapshot.availableHeadroomBytes)
        self.effectiveLimit = Int64(clamping: snapshot.effectiveProcessLimitBytes)
        self.footprint = Int64(clamping: snapshot.physicalFootprintBytes)
        self.gpuWorkingSet = Int64(clamping: snapshot.gpuRecommendedWorkingSetBytes)
        self.storage = Int64((try? URL.applicationSupportDirectory.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0)
        self.gpu = MTLCreateSystemDefaultDevice()?.name ?? "CPU"
        self.thermal = snapshot.thermalState
    }

    var hardware:String {
        var info = utsname()
        uname(&info)
        return withUnsafePointer(to:&info.machine) { String(cString:UnsafeRawPointer($0).assumingMemoryBound(to:CChar.self)) }
    }
    var heat:String {
        switch thermal {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        default: return "Critical"
        }
    }
    static func size(_ bytes:Int64)->String { ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file) }
    func estimate(_ size:Int64)->Int64 {
        let plan = MemoryGovernor.shared.llmPlan(modelFileSize: size, snapshot: snapshot)
        return Int64(clamping: plan.estimatedTotalBytes)
    }
    func fits(_ size:Int64, projector:Int64 = 0, residentAlreadyLoaded:Bool = false)->Bool {
        MemoryGovernor.shared.llmPlan(
            modelFileSize: size,
            projectorFileSize: projector,
            residentAlreadyLoaded: residentAlreadyLoaded,
            snapshot: snapshot
        ).fits
    }
}

struct LocalRun:Codable,Sendable {
    let seconds:Double
    let speed:Double?
    let tokens:Int
    let context:Int
    let thermal:String
    let date:Date
    var measurement: RuntimeMeasurement? = nil
    var batteryDelta:Float?
    var machine:String?
    var memoryDelta:Int64?
    var engine:String?
    var elapsed: Double?
    var prefillSeconds: Double?
    var promptTokens: Int?
    var peakBytes: Int64?
    var tuning: RuntimeTuning?
    var thermalStart: String?
    var loadSeconds: Double?
    var coldStart: Bool?
    var truncated: Bool?
    var trace: [SamplingTrace]?
    var interTokenSeconds: [Double]?
    var firstVisibleSeconds: Double?
    var tokenizerFingerprint: String?
    var parameterCount: UInt64?
    var storageMetrics: ExtendedMemory.Metrics?
    var prefillSpeed: Double? {
        guard let promptTokens, let prefillSeconds, prefillSeconds > 0 else { return nil }
        return Double(measurement?.submitted ?? promptTokens) / prefillSeconds
    }
    var summary:String {
        let rate = speed.map { String(format:"%.1f tok/s",$0) } ?? "—"
        return "\(rate) · " + String(format:"%.2f s",seconds) + " TTFT · \(context) ctx · \(thermal)"
    }
}

enum InferenceThreads {
    /// The CPU only feeds the GPU when every layer is there. More threads just spin.
    static func threads(_ wanted:Int,layers:Int?,offloaded:Int,thermal:ProcessInfo.ThermalState,lowPower:Bool) -> Int {
        if thermal.rawValue >= ProcessInfo.ThermalState.serious.rawValue || lowPower { return min(wanted,2) }
        if let layers, offloaded > layers { return min(wanted,2) }
        return wanted
    }
}

// An actor owns the entire model lifetime. Never reuse a KV cache across
// conversations, and never allocate a second model while yielding a token.
actor LocalEngine {
    static let shared = LocalEngine()
    private static let initialized:Void = {
        // mtmd debug output may include entire formatted prompts.
        llama_log_set({ _,_,_ in },nil)
        mtmd_helper_log_set({ _,_,_ in },nil)
        llama_backend_init()
    }()
    static func tokenBudget(_ effort:String) -> Int {
        switch effort {
        case "fast": 256
        case "medium": 1024
        case "high": 1536
        case "ultra": 2048
        default: 768
        }
    }
    private var resident:(url:URL, model:OpaquePointer, gpuLayers:Int, requested:Int, expertCache:Int)?
    private var tokenizerFingerprint: String?
    private let ml = ModelResidencyManager()
    private var expiration: Task<Void,Never>?
    private var liveScope: String?
    private var invalidated = false
    private var loadedIdentity: String?
    private var verifiedVocabulary: String?
    private var abort: GenerationAbort?
    private var releaseAfterRun = false
    private var busy = false
    /// Background tasks look here and wait for their turn.
    var isBusy:Bool { busy }

    /// The last conversation's context stays for a short while, so its next
    /// question only reads what is new. It is compared token by token.
    private struct Kept {
        let scope:String
        let context:OpaquePointer
        let outputRows:Int
        let settings, effective:RuntimeTuning
        let session: InferenceSessionManager
        let storage: ExtendedMemorySettings
    }
    private var kept:Kept?
    static let patience = 150.0

    private func forget() {
        expiration?.cancel()
        expiration = nil
        if let kept { llama_free(kept.context) }
        if ml.scope != nil { ml.reset() }
        kept = nil
    }
    /// A deleted, locked or edited conversation leaves nothing behind.
    func forget(scope:String?) {
        if busy {
            if scope == nil || liveScope == scope || (scope.map { liveScope?.hasPrefix($0+"|") == true } ?? false) {
                invalidated = true
                abort?.cancel()
            }
            return
        }
        if let scope, let owner = kept?.scope ?? ml.scope, owner != scope && !owner.hasPrefix(scope+"|") { return }
        forget()
    }
    private func scheduleExpiration() {
        expiration?.cancel()
        expiration = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(Self.patience)) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.expire()
        }
    }
    private func expire() {
        guard !busy else { return }
        forget()
    }
    /// How much of `old` can stay in front of `new`. One token is always read
    /// again, because the next one is predicted from it.
    static func shared(_ old:[Int32],_ new:[Int32]) -> Int {
        var count = 0
        let most = min(old.count,new.count - 1)
        while count < most, old[count] == new[count] { count += 1 }
        return max(0,count)
    }

    /// At most 24 messages. The oldest leave eight at a time, so what was
    /// already read stays valid for several more questions.
    static func window<Turn>(_ turns:[Turn]) -> ArraySlice<Turn> {
        turns.count > 24 ? turns.dropFirst((turns.count - 24 + 7) / 8 * 8) : turns[...]
    }

    func evictIdleSession() {
        guard !busy else { return }
        if ml.decoder != nil { releaseWeights() } else { forget() }
    }

    func releaseWeights() {
        guard !busy else { releaseAfterRun = true; return }
        let timer = InferenceCoordinator.trace.beginInterval("Release")
        defer { InferenceCoordinator.trace.endInterval("Release",timer) }
        forget()
        ml.release()
        loadedIdentity = nil
        if let resident { llama_model_free(resident.model) }
        resident = nil
        tokenizerFingerprint = nil
        releaseAfterRun = false
    }

    private func weights(_ url:URL, requested:Int, useGPUOffload:Bool = true, useMemoryMapping:Bool = true, share:Double = 1, expertCache:Int = 0, progress:Progress? = nil) throws -> OpaquePointer {
        if let resident, resident.url == url { return resident.model }
        precondition(resident == nil)
        _ = Self.initialized
        var mp = llama_model_default_params()
        // Checking reads the whole file. Once is enough for the same bytes.
        let identity = Self.identity(url)
        let checked = identity.map { UserDefaults.standard.string(forKey:"tensors.checked") == $0 } ?? false
        mp.check_tensors = !checked
        mp.load_mode = (useMemoryMapping && llama_supports_mmap()) ? LLAMA_LOAD_MODE_MMAP : LLAMA_LOAD_MODE_NONE
        mp.lazy_mode = share < 1 ? LLAMA_LAZY_MODE_ON : LLAMA_LAZY_MODE_AUTO
        if let progress {
            mp.progress_callback_user_data = Unmanaged.passUnretained(progress).toOpaque()
            mp.progress_callback = { value, pointer in
                guard let pointer else { return false }
                let meter = Unmanaged<Progress>.fromOpaque(pointer).takeUnretainedValue()
                meter.completedUnitCount = Int64(value * 1000)
                return !meter.isCancelled
            }
        }
        defer { withExtendedLifetime(progress) {} }
        #if targetEnvironment(simulator)
        mp.n_gpu_layers = 0
        #else
        mp.n_gpu_layers = (useGPUOffload && llama_supports_gpu_offload()) ? Int32(requested) : 0
        // The rest stays in the mapped file. iOS can drop those pages and read
        // them again, so they don't count against the app.
        if share < 1, mp.n_gpu_layers > 0 {
            mp.n_gpu_layers = min(mp.n_gpu_layers,Int32(Double(try Self.layers(url)) * share))
        }
        #endif
        // Keep routed FFN tensors on the host. The runtime owns per-layer
        // expert placement and device misses. Do not pin the full GGUF.
        func load() -> OpaquePointer? {
            guard expertCache > 0, mp.n_gpu_layers > 0 else {
                return llama_model_load_from_file(url.path,mp)
            }
            return #"\.ffn_(gate|up|down|gate_up)_exps\."#.withCString { pattern in
                let overrides = [llama_model_tensor_buft_override(pattern:pattern,buft:ggml_backend_cpu_buffer_type()),
                                 llama_model_tensor_buft_override(pattern:nil,buft:nil)]
                return overrides.withUnsafeBufferPointer { entries in
                    var parameters = mp
                    parameters.tensor_buft_overrides = entries.baseAddress
                    return llama_model_load_from_file(url.path,parameters)
                }
            }
        }
        guard let model = load() else { throw LocalFailure("Cannot load this GGUF model.") }
        if let identity, !checked { UserDefaults.standard.set(identity,forKey:"tensors.checked") }
        loadedIdentity = identity
        resident = (url,model,min(Int(mp.n_gpu_layers), Int(llama_model_n_layer(model)) + 1),requested,mp.n_gpu_layers > 0 ? expertCache : 0)
        return model
    }

    private static func identity(_ url:URL) -> String? {
        var info = stat()
        guard stat(url.path,&info) == 0 else { return nil }
        return "\(url.path)|\(info.st_ino)|\(info.st_size)|\(info.st_ctimespec.tv_sec)|\(info.st_ctimespec.tv_nsec)"
    }
    private static func layers(_ url:URL) throws -> Int {
        let header = try vocabularyOnly(url)
        defer { llama_model_free(header) }
        func value(_ key:String) -> String? {
            var buffer = [CChar](repeating:0,count:64)
            let count = llama_model_meta_val_str(header,key,&buffer,buffer.count)
            return count > 0 && count < buffer.count ? String(cString:buffer) : nil
        }
        return value("general.architecture").flatMap { value($0 + ".block_count") }.flatMap(Int.init) ?? 0
    }

    private var selection: LocalModel? {
        guard LocalModel.enabled, !CustomProvider.active, let m = LocalModel.selected, m.verified else { return nil }
        return m
    }

    private func plan(_ model: LocalModel?, device: DeviceProfile, settings: RuntimeTuning, images: Bool,
                      lab: Bool, prompt: Int = 0) -> ExecutionPlan {
        let valid = !lab && model?.verified == true
        let preference = valid ? InferenceBackend.preference(model!.digest) : .automatic
        let artifact = valid ? CoreMLArtifact.installed(for:model!.digest) : nil
        let limits = MemoryGovernor.shared.llmPlan(modelFileSize:model?.size ?? 0,snapshot:device.snapshot)
        let capacity = min(settings.context,model?.context ?? settings.context)
        #if targetEnvironment(simulator)
        let pool = device.physical / 2
        #else
        let pool = device.available
        #endif
        let matrix = BackendCapabilityMatrix(hardware:.init(device:device),artifact:artifact,requiredContext:capacity,
            headroom:pool - Int64(clamping:limits.safetyReserveBytes),images:images,
            warmID:loadedIdentity != nil && model.map({ Self.identity($0.url) == loadedIdentity }) == true ? ml.decoder?.artifact.id : nil,
            warmUnits:ml.decoder?.units, liveState:ml.decoder?.hasState == true,precision:model?.quant ?? "")
        var active: InferenceBackend?
        if let warm = ml.decoder, matrix.warmID == warm.artifact.id {
            active = InferenceBackend.allCases.first { $0.units == warm.units }
        } else if let resident, resident.url == model?.url { active = resident.gpuLayers > 0 ? .metal : .cpu }
        let qualified = valid && !["F32","BF16"].contains(model!.quant) ? EnergyProfile.choice(model:model!, hardware:matrix.hardware,
            settings:settings,artifact:artifact?.id,prompt:prompt,resident:active) : nil
        return ExecutionPlanner.plan(preference:preference,matrix:matrix,settings:settings,measured:qualified)
    }

    private func loadCore(_ artifact: CoreMLArtifact, model: LocalModel, units: MLComputeUnits) async throws {
        guard let identity = Self.identity(model.url), model.verified else { throw LocalFailure("Incomplete download.") }
        if ml.decoder?.artifact.id == artifact.id, ml.decoder?.units == units, loadedIdentity == identity { return }
        precondition(resident == nil)
        ml.release()
        _ = Self.initialized
        if verifiedVocabulary != identity {
            try model.verify(model.url)
            guard identity == Self.identity(model.url) else { throw LocalFailure("Checksum mismatch. Download again.") }
            verifiedVocabulary = identity
        }
        let vocab = try Self.vocabularyOnly(model.url)
        var installed = false
        defer { if !installed { llama_model_free(vocab) } }
        guard let tokens = llama_model_get_vocab(vocab), llama_vocab_n_tokens(tokens) == artifact.vocabSize,
              llama_model_chat_template(vocab,nil) != nil else { throw LocalFailure("Unsupported chat template.") }
        let timer = InferenceCoordinator.trace.beginInterval("CoreMLLoad")
        defer { InferenceCoordinator.trace.endInterval("CoreMLLoad",timer) }
        let decoder = try await CoreMLDecoder.load(artifact,units:units)
        try Task.checkCancellation()
        guard identity == Self.identity(model.url), model.verified else { throw LocalFailure("Checksum mismatch. Download again.") }
        ml.install(decoder,vocabulary:vocab)
        loadedIdentity = identity
        installed = true
    }

    @discardableResult func prepareSelection() async -> Bool {
        (try? await prepare(progress:nil)) != nil
    }

    func prepare(progress:Progress?) async throws {
        try await InferenceCoordinator.shared.enter()
        defer { Task { await InferenceCoordinator.shared.leave() } }
        try Task.checkCancellation()
        guard let m = selection else {
            releaseWeights()
            throw LocalFailure("Choose a verified model in Local Model Hub.")
        }
        guard !busy else { throw LocalFailure("Another local task is running.") }
        var settings = RuntimeTuning.load(m)
        let device = DeviceProfile()
        guard !MemoryGovernor.shared.shouldAbortActiveGeneration(snapshot:device.snapshot) else {
            throw LocalFailure("Not enough free memory or the device is too warm.")
        }
        let execution = plan(m,device:device,settings:settings,images:false,lab:false)
        if let artifact = execution.artifact, let units = execution.metrics.backend.units {
            if resident != nil { releaseWeights() }
            busy = true
            defer {
                busy = false
                if releaseAfterRun { releaseWeights() }
            }
            try await loadCore(artifact,model:m,units:units)
            progress?.completedUnitCount = 1000
            return
        }
        settings.gpuLayers = execution.layers
        if resident?.url == m.url, resident?.requested == settings.gpuLayers, loadedIdentity == Self.identity(m.url) { return }
        releaseWeights()
        let assessment = ExtendedMemory.assess(size:m.size,architecture:m.architecture,url:m.url,context:settings.context)
        if assessment.route == .assisted {
            _ = Self.initialized
            let vocab = try Self.vocabularyOnly(m.url)
            defer { llama_model_free(vocab) }
            guard llama_model_chat_template(vocab,nil) != nil else { throw LocalFailure("A supported chat template is required.") }
            progress?.completedUnitCount = 1000
            return
        }
        let plan = MemoryGovernor.shared.llmPlan(modelFileSize: m.size, residentAlreadyLoaded: false)
        guard assessment.route == .native && plan.fits else {
            throw LocalFailure("Not enough free memory or the device is too warm.")
        }
        guard try m.url.resourceValues(forKeys:[.fileSizeKey]).fileSize == Int(m.size) else {
            throw LocalFailure("Incomplete download.")
        }
        let model = try weights(m.url, requested: settings.gpuLayers, useGPUOffload: plan.useGPUOffload, useMemoryMapping: plan.useMemoryMapping, share: plan.gpuShare, expertCache:assessment.expertCache, progress: progress)
        guard llama_model_get_vocab(model) != nil, llama_model_chat_template(model,nil) != nil,
              llama_model_n_ctx_train(model) >= 512 else {
            releaseWeights()
            throw LocalFailure("A supported chat template is required.")
        }
    }

    /// Check the actual runtime before accepting a new photo model. No draft bytes are needed.
    func validateVision(_ pair: PhotoPair) throws {
        try Task.checkCancellation()
        guard !busy, pair.isReady else { throw LocalFailure("Vision unavailable.") }
        if resident?.url != pair.base.url { releaseWeights() }
        let plan = MemoryGovernor.shared.llmPlan(modelFileSize: pair.base.size, projectorFileSize: pair.projector.size,
                                                residentAlreadyLoaded: resident != nil)
        guard plan.fits else { throw LocalFailure("Not enough free memory or the device is too warm.") }
        defer { if selection?.url != pair.base.url { releaseWeights() } }
        let model = try weights(pair.base.url, requested: RuntimeTuning.load(pair.base).bounded.gpuLayers,
                                useGPUOffload: plan.useGPUOffload, useMemoryMapping: plan.useMemoryMapping)
        try Task.checkCancellation()
        var params = mtmd_context_params_default()
        params.use_gpu = (resident?.gpuLayers ?? 0) > 0
        params.image_max_tokens = 512
        guard llama_model_get_vocab(model) != nil, llama_model_chat_template(model, nil) != nil,
              let adapter = mtmd_init_from_file(pair.projector.url.path, model, params) else {
            throw LocalFailure("Cannot load vision adapter.")
        }
        defer { mtmd_free(adapter) }
        guard mtmd_support_vision(adapter) else { throw LocalFailure("Vision unavailable.") }
    }

    private static func vocabularyOnly(_ url: URL) throws -> OpaquePointer {
        var params = llama_model_default_params()
        params.vocab_only = true
        params.n_gpu_layers = 0
        guard let model = llama_model_load_from_file(url.path,params) else {
            throw LocalFailure("Cannot load this GGUF model.")
        }
        return model
    }

    func generate(url:URL,instruction:String,history:[String],prompt:String,limit:Int = 512,stops halts:[String] = [],images:[Data] = [],projector:URL? = nil,thinking:Bool? = nil,
                  greedy:Bool = false,tuning:RuntimeTuning? = nil,lab:Bool = false,trace:Bool = false,
                  mode:String? = nil,prefixScope:String? = nil,conversation:String? = nil,auxiliary:Bool = false,memoryOverride:ExtendedMemorySettings? = nil,delta:TokenStream.OnDelta? = nil,update:@escaping AppleModel.Update) async throws -> (String,LocalRun) {
        let cancellation = GenerationAbort()
        return try await withTaskCancellationHandler {
            try await generateRequest(url:url,instruction:instruction,history:history,prompt:prompt,limit:limit,stops:halts,
                images:images,projector:projector,thinking:thinking,greedy:greedy,tuning:tuning,lab:lab,trace:trace,
                mode:mode,prefixScope:prefixScope,conversation:conversation,auxiliary:auxiliary,memoryOverride:memoryOverride,delta:delta,
                cancellation:cancellation,update:update)
        } onCancel: { cancellation.cancel() }
    }

    private func generateRequest(url:URL,instruction:String,history:[String],prompt:String,limit:Int = 512,stops halts:[String] = [],images:[Data] = [],projector:URL? = nil,thinking:Bool? = nil,
                  greedy:Bool = false,tuning:RuntimeTuning? = nil,lab:Bool = false,trace:Bool = false,
                  mode:String? = nil,prefixScope:String? = nil,conversation:String? = nil,auxiliary:Bool = false,memoryOverride:ExtendedMemorySettings? = nil,delta:TokenStream.OnDelta? = nil,cancellation:GenerationAbort,update:@escaping AppleModel.Update) async throws -> (String,LocalRun) {
        try await InferenceCoordinator.shared.enter()
        defer { Task { await InferenceCoordinator.shared.leave() } }
        try Task.checkCancellation()
        guard !busy else { throw LocalFailure("Another local task is running.") }
        let sign = InferenceCoordinator.trace
        let request = sign.beginInterval("Request")
        let lease = ComputeResourceCoordinator.shared.begin(.llm)
        defer { sign.endInterval("Request",request); withExtendedLifetime(lease) {} }
        let start = ProcessInfo.processInfo.systemUptime
        let installed = LocalModel.installed.first { $0.url == url }
        var settings = (tuning ?? installed.map(RuntimeTuning.load) ?? RuntimeTuning()).bounded
        let device = DeviceProfile()
        guard !MemoryGovernor.shared.shouldAbortActiveGeneration(snapshot:device.snapshot) else {
            throw LocalFailure("Not enough free memory or the device is too warm.")
        }
        let execution = plan(installed, device:device, settings:settings, images:!images.isEmpty,
                             lab:lab,prompt:prompt.utf8.count)
        var metric = execution.metrics
        let warmCore = execution.artifact != nil && ml.decoder?.artifact.id == execution.artifact?.id &&
            ml.decoder?.units == metric.backend.units && loadedIdentity == Self.identity(url)
        settings.gpuLayers = execution.layers
        if !warmCore && (execution.artifact != nil || resident?.url != url ||
                          resident?.requested != settings.gpuLayers || loadedIdentity != Self.identity(url)) { releaseWeights() }
        busy = true
        invalidated = false
        abort = cancellation
        var complete = false
        let scope = lab || !images.isEmpty ? nil : (conversation ?? prefixScope).flatMap { $0.isEmpty ? nil : $0 }
        liveScope = scope
        defer {
            liveScope = nil
            abort = nil
            busy = false
            if releaseAfterRun || (!lab && selection?.url != url) { releaseWeights() }
            else if ml.decoder != nil {
                if invalidated || auxiliary || !complete || scope == nil || MemoryGovernor.shared.snapshot().tier != .normal { ml.reset() }
                else { scheduleExpiration() }
            }
        }
        let loadStart = ProcessInfo.processInfo.systemUptime
        let loadTimer = sign.beginInterval("ModelLoad")
        if let artifact = execution.artifact, let installed, let units = metric.backend.units {
            do {
                try await loadCore(artifact, model:installed, units:units)
                metric.planned = ml.decoder?.planned
            } catch is CancellationError { throw CancellationError() }
            catch let error as LocalFailure { throw error }
            catch {
                ml.release()
                if case CoreMLDecoderError.insufficientMemory = error { metric.fallback = .memory }
                else { metric.fallback = .load }
                metric.artifact = nil
                metric.version = InferenceCoordinator.version
            }
        }
        try cancellation.check()
        let core = ml.decoder
        let storage = (lab ? memoryOverride?.bounded : nil) ?? ExtendedMemorySettings.current
        let reuse = scope != nil && kept?.scope == scope && kept?.settings == settings && kept?.storage == storage && resident?.url == url
        if !reuse && core == nil { forget() }
        let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        let extra = try projector?.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        let assessment = ExtendedMemory.assess(size:Int64(size),architecture:installed?.architecture,url:url,
            profile:device,settings:storage,resident:resident?.url == url,projector:Int64(extra),context:settings.context)
        let assisted = core == nil && assessment.route == .assisted && !reuse
        if assisted {
            if let resident { llama_model_free(resident.model) }
            resident = nil
            tokenizerFingerprint = nil
        }
        let alreadyResident = warmCore || resident?.url == url
        let prePlan = MemoryGovernor.shared.llmPlan(
            modelFileSize: Int64(size),
            projectorFileSize: Int64(extra),
            residentAlreadyLoaded: alreadyResident,
            snapshot: device.snapshot
        )
        guard size > 0, (core != nil || assisted || reuse || (assessment.route == .native && prePlan.fits)), !MemoryGovernor.shared.shouldAbortActiveGeneration(snapshot: device.snapshot) else {
            throw LocalFailure("Not enough free memory or the device is too warm.")
        }
        _ = Self.initialized
        let model = try ml.vocabulary ?? (assisted ? Self.vocabularyOnly(url) : weights(url, requested: settings.gpuLayers,
            useGPUOffload:prePlan.useGPUOffload,useMemoryMapping:prePlan.useMemoryMapping,share:prePlan.gpuShare,expertCache:assessment.expertCache))
        sign.endInterval("ModelLoad",loadTimer)
        defer { if assisted { llama_model_free(model) } }
        let stream = assisted ? try StreamedDecoder(url:url,maxTokens:assessment.context,
            weightCacheBytes:assessment.weightCache,hotKVBytes:assessment.activeKV,maxBatchBytes:assessment.blockBytes,
            precision:storage.precision,diskBytes:Int(assessment.diskBytes)) : nil
        defer { stream?.close() }
        guard let vocab = llama_model_get_vocab(model),let template = llama_model_chat_template(model,nil) else {
            throw LocalFailure("A supported chat template is required.")
        }
        let loadSeconds = ProcessInfo.processInfo.systemUptime - loadStart
        let trainedCtx = core?.artifact.context ?? stream?.contextLength ?? Int(llama_model_n_ctx_train(model))
        let snapshot = MemoryGovernor.shared.snapshot()
        var peak = max(device.footprint, Int64(clamping: snapshot.physicalFootprintBytes))
        let shape: RuntimeTuning.CacheShape? = core != nil ? nil : stream.map { decoder in
            let values = decoder.layerCount * decoder.kvHeads * decoder.headDim
            return RuntimeTuning.CacheShape(layers:decoder.layerCount,keysPerToken:values,valuesPerToken:values,supportsQ8:true)
        } ?? cacheShape(model, architecture: installed?.architecture ?? "")
        if core == nil, !lab, let installed, installed.cacheShape != shape { installed.cacheShape = shape }
        let postPlan = MemoryGovernor.shared.llmPlan(
            modelFileSize: Int64(size),
            projectorFileSize: Int64(extra),
            modelTrainedContext: trainedCtx,
            residentAlreadyLoaded: true, snapshot: snapshot
        )
        guard core != nil || assisted || reuse || postPlan.fits else {
            releaseAfterRun = true
            throw LocalFailure("Not enough free memory or the device is too warm.")
        }
        var effective = (assisted || core != nil) ? settings : settings.resolved(postPlan, snapshot: snapshot, size: Int64(size), shape: shape,
                                          resident: true, projectorSize: Int64(extra))
        effective.gpuLayers = resident?.gpuLayers ?? 0
        if shape == nil { effective.quantizeKeys = false }
        if let core {
            effective.context = min(trainedCtx,settings.context,core.artifact.context)
            effective.batch = min(effective.batch,core.artifact.batch)
            effective.quantizeKeys = false
        } else {
            if metric.backend == .metal && effective.gpuLayers == 0 && metric.fallback == nil { metric.fallback = .memory }
            metric.backend = effective.gpuLayers > 0 ? .metal : .cpu
        }
        // Hybrid KV has no uniform per-token shape. The layer count is still
        // available on the native weights and matters for partial offload.
        let nativeLayers = resident.map { Int(llama_model_n_layer($0.model)) }
        if !assisted, !lab, core == nil {
            effective.threads = InferenceThreads.threads(effective.threads,layers:nativeLayers,offloaded:effective.gpuLayers,
                                                  thermal:snapshot.thermalState,lowPower:snapshot.lowPowerMode)
        }
        if reuse, let kept {
            let liveThreads = effective.threads
            effective = kept.effective
            effective.threads = liveThreads
        }
        if let stream {
            guard let vocabulary = llama_model_get_vocab(model), Int(llama_vocab_n_tokens(vocabulary)) == stream.vocabSize else {
                throw LocalFailure("Invalid model output.")
            }
            effective.context = assessment.context
            effective.batch = min(64,effective.batch)
            effective.quantizeKeys = storage.precision != .f16
        }
        var budget = effective.context
        guard trainedCtx >= 512, budget >= 512 else { throw LocalFailure("Context is too small.") }
        let tight = !assisted && !storage.persistentPrefix && budget < min(8192,trainedCtx)
        let recurrent = core == nil && !assisted && (llama_model_is_recurrent(model) || llama_model_is_hybrid(model))
        let window = core == nil && !assisted ? llama_model_n_swa(model) : 0
        let roomy = snapshot.tier == .normal && (device.available > 384 << 20 || device.available == 0)
        let eligible = !lab && images.isEmpty && window == 0 && roomy
        let lookup = !auxiliary && eligible && (!recurrent || installed?.architecture == "qwen35") &&
            settings.lookupEnabled == true
        var branches = eligible && scope != nil
        var outputs = lookup ? 5 : 1
        var quantizeValues = true
        func allocateContext() -> OpaquePointer? {
            var cp = llama_context_default_params()
            cp.n_ctx = UInt32(budget)
            cp.n_batch = UInt32(effective.batch)
            cp.n_ubatch = UInt32(min(effective.batch,settings.microbatch ?? effective.batch))
            if branches {
                cp.n_seq_max = 2
                cp.kv_unified = true
            }
            if outputs > 1 && recurrent { cp.n_rs_seq = UInt32(outputs-1) }
            cp.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_AUTO
            // Bound vocabulary scratch by the verification width, not prompt size.
            if images.isEmpty {
                cp.n_outputs_max = UInt32(max(Int(cp.n_seq_max),outputs))
                cp.n_outputs_max_per_seq = UInt32(outputs)
            }
            cp.no_perf = true
            // Models with a sliding window don't need the cache outside of it.
            if tight { cp.swa_full = false }
            cp.n_threads = Int32(effective.threads)
            cp.n_threads_batch = cp.n_threads
            cp.offload_kqv = effective.gpuLayers > 0
            // Copying the layers left in the file to the GPU would undo the saving.
            cp.op_offload = effective.gpuLayers > 0 && effective.gpuLayers > (nativeLayers ?? Int.max)
            if let bytes = resident?.expertCache, bytes > 0 {
                cp.moe_cache_size = bytes
                cp.moe_cache_cpu_share = 0.25
                cp.n_ubatch = min(32,cp.n_batch)
            }
            if effective.quantizeKeys {
                cp.type_k = GGML_TYPE_Q8_0
                // The runtime turns flash attention on for this, or refuses.
                if quantizeValues { cp.type_v = GGML_TYPE_Q8_0 }
            }
            return llama_init_from_model(model, cp)
        }
        var ctx: OpaquePointer?
        if reuse, let kept {
            ctx = kept.context
            outputs = kept.outputRows
            llama_set_n_threads(kept.context, Int32(effective.threads), Int32(effective.threads))
        }
        else if stream == nil && core == nil {
            ctx = allocateContext()
            if ctx == nil && (branches || outputs > 1) {
                branches = false
                outputs = 1
                ctx = allocateContext()
            }
            if ctx == nil, effective.quantizeKeys {
                quantizeValues = false
                ctx = allocateContext()
            }
            if ctx == nil {
                effective.batch = max(32, effective.batch / 2)
                ctx = allocateContext()
            }
            guard let ctx else {
                releaseAfterRun = true
                throw LocalFailure("Could not allocate the model context.")
            }
            budget = min(budget, Int(llama_n_ctx(ctx)))
            effective.context = budget
            effective.batch = min(effective.batch, Int(llama_n_batch(ctx)))
        }
        let allocated = effective
        let session = ctx.map { kept?.session ?? InferenceSessionManager(model:model,context:$0) }
        var held: [Int32]? = scope == nil || auxiliary ? nil : []
        var borrowed = false
        kept = nil
        defer {
            if let ctx {
                if let session, let scope, complete, !invalidated, !releaseAfterRun,
                   MemoryGovernor.shared.snapshot().tier == .normal,
                   (borrowed ? session.finishAuxiliary(ctx) : held?.isEmpty == false) {
                    if let held { session.commit(held) }
                    kept = Kept(scope:scope, context:ctx,outputRows:outputs,settings:settings,effective:allocated,session:session,storage:storage)
                    scheduleExpiration()
                } else { llama_free(ctx) }
            } else if let held, core != nil && complete { ml.keep(held) }
        }
        if let ctx { cancellation.install(ctx) }
        defer {
            if let ctx { llama_set_abort_callback(ctx,nil,nil) }
            withExtendedLifetime(cancellation) {}
        }
        metric.logicalBatch = effective.batch
        metric.microbatch = ctx.map { Int(llama_n_ubatch($0)) } ?? effective.batch
        metric.kvEstimate = core?.artifact.stateBytes ?? shape.map { Int64($0.bytesPerToken(quantized:effective.quantizeKeys) * budget) }
        var stats = ExtendedMemory.Metrics(route:core != nil || reuse ? .native : assessment.route)
        stats.expertBudgetBytes = Int64(resident?.expertCache ?? 0)
        var pressure = false
        var logits = [Float]()
        var cap = min(limit, effective.maxOutput, budget/2)
        guard cap > 0 else { throw LocalFailure("Context is too small.") }
        var lowestAvailable = device.available
        func sampleMemory() throws {
            let live = MemoryGovernor.shared.snapshot()
            peak = max(peak, Int64(clamping: live.physicalFootprintBytes))
            lowestAvailable = min(lowestAvailable, Int64(clamping: live.availableHeadroomBytes))
            if let stream, live.tier >= .elevated, !pressure {
                stream.trim()
                stats.pressureTrims += 1
                pressure = true
            } else if live.tier == .normal { pressure = false }
            if MemoryGovernor.shared.shouldAbortActiveGeneration(snapshot: live) ||
                (assisted && storage.ramMiB > 0 && peak-device.footprint > Int64(storage.ramMiB) << 20) {
                releaseAfterRun = true
                throw LocalFailure("Not enough free memory or the device is too warm.")
            }
        }
        let tokenStart = ProcessInfo.processInfo.systemUptime
        let tokenTimer = sign.beginInterval("Tokenization")
        var formatted = ""
        var opensReasoning = false
        var submitted = instruction
        func tokens(_ turns:ArraySlice<String>) throws -> [Int32] {
            var strings:[UnsafeMutablePointer<CChar>] = []
            defer { for p in strings { free(p) } }
            func ptr(_ value:String) throws -> UnsafePointer<CChar> {
                guard !value.utf8.contains(0),let p = strdup(value) else { throw LocalFailure("Invalid message.") }
                strings.append(p)
                return UnsafePointer(p)
            }
            var pairs:[(role:String, content:String)] = []
            func appendMerged(_ role:String,_ text:String) {
                let clean = text.trimmingCharacters(in:.whitespacesAndNewlines)
                guard !clean.isEmpty else { return }
                if let last = pairs.last, last.role == role && role != "system" {
                    pairs[pairs.count - 1].content = last.content + "\n" + clean
                } else {
                    pairs.append((role, clean))
                }
            }
            if !submitted.isEmpty { appendMerged("system",submitted) }
            for item in turns {
                let assistant = item.hasPrefix("Assistant: ")
                appendMerged(assistant ? "assistant" : "user",DotContext.literal(String(item.dropFirst(assistant ? 11 : 6))))
            }
            let marker = images.isEmpty ? "" : String(cString:mtmd_default_marker())+"\n"
            appendMerged("user",String(repeating:marker,count:images.count)+DotContext.literal(prompt))
            var chat = [llama_chat_message]()
            for pair in pairs {
                chat.append(try llama_chat_message(role:ptr(pair.role),content:ptr(pair.content)))
            }
            var bytes = [CChar](repeating:0,count:256*1024)
            var n = llama_chat_apply_template(template,chat,chat.count,true,&bytes,Int32(bytes.count))
            guard n > 0 else { throw LocalFailure("Unsupported chat template.") }
            if n >= bytes.count { return [] }
            // Qwen may put the opening tag in the template rather than in generated text.
            let tail = String(decoding:bytes.prefix(Int(n)).suffix(50).map { UInt8(bitPattern:$0) },as:UTF8.self)
            opensReasoning = thinking == true && tail.trimmingCharacters(in:.whitespacesAndNewlines).hasSuffix("<think>")
            if thinking == false {
                let close = tail.hasSuffix("<think>\n") ? "\n</think>\n\n" : tail.hasSuffix("<|im_start|>assistant\n") ? "<think>\n\n</think>\n\n" : ""
                bytes.insert(contentsOf:close.utf8CString.dropLast(),at:Int(n))
                n += Int32(close.utf8.count)
            }
            if !images.isEmpty { formatted = String(decoding:bytes.prefix(Int(n)).map { UInt8(bitPattern:$0) },as:UTF8.self) }
            var ids = [Int32](repeating:0,count:budget-min(cap,128))
            let count = llama_tokenize(vocab,bytes,n,&ids,Int32(ids.count),true,true)
            return count > 0 ? Array(ids.prefix(Int(count))) : []
        }
        var turns = lab ? history[...] : Self.window(history)
        var ids = try tokens(turns)
        while !lab && ids.isEmpty && !turns.isEmpty {
            turns = turns.dropFirst(min(2,turns.count))
            ids = try tokens(turns)
        }
        if !lab, ids.isEmpty, submitted.contains("\n") {
            // Above estimates can undercount CJK or emoji. Retry with the real
            // tokenizer, dropping trailing optional instruction/background lines while keeping core identity.
            var lines = submitted.components(separatedBy:"\n")
            while ids.isEmpty, lines.count > 1 {
                lines.removeLast()
                submitted = lines.joined(separator:"\n")
                ids = try tokens(turns)
            }
        }
        guard !ids.isEmpty else { throw LocalFailure("Shorten your message to fit this model.") }
        cap = min(cap,budget-ids.count)
        sign.endInterval("Tokenization",tokenTimer)
        metric.tokenizer = ProcessInfo.processInfo.systemUptime-tokenStart
        effective.maxOutput = cap
        if core == nil, !lab, let mode, let installed, !greedy, images.isEmpty, thinking != true, tuning == nil {
            effective = TuningProfiles.resolve(model:installed,mode:mode,prompt:prompt,settings:settings,
                                               effective:effective,promptTokens:ids.count,limit:cap)
            cap = min(cap,effective.maxOutput)
        }
        let sampler = try SamplingPipeline(vocab:vocab, effective:&effective, greedy:greedy, trace:lab && trace)
        let buffer = ctx.flatMap { llama_batch_ext_init($0) }
        defer { if let buffer { llama_batch_ext_free(buffer) } }
        // Bind only to text generation. Never install a different sampler
        // between verification rows. Deregister before destroying either object.
        let gpuSampling = settings.backendSampling ?? (effective.gpuLayers > 0 && greedy)
        if let ctx, !lab, images.isEmpty, gpuSampling, outputs == 1 {
            metric.backendSampler = sampler.attach(context:ctx)
        }
        defer {
            if let ctx, metric.backendSampler { sampler.detach(context:ctx) }
        }
        let prefix = !auxiliary && ctx != nil && stream == nil && images.isEmpty && !lab && storage.persistentPrefix && installed?.verified == true
            ? PrefixCache(scope:prefixScope,modelDigest:installed?.digest ?? "",tuning:effective,shape:shape,
                          tokens:ids,budgetBytes:storage.prefixLimit) : nil
        var position:Int32 = 0
        func decode(_ batch:ArraySlice<Int32>, verify:Bool = false) async throws {
            try cancellation.check()
            guard ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.critical.rawValue else { throw LocalFailure("Let the device cool down before continuing.") }
            if let core {
                do { try await core.advance(batch, position:Int(position), logits:Int(position)+batch.count >= ids.count) }
                catch CoreMLDecoderError.insufficientMemory {
                    releaseAfterRun = true
                    throw LocalFailure("Not enough free memory or the device is too warm.")
                }
                try cancellation.check()
                position += Int32(batch.count)
                held?.append(contentsOf:batch)
                try Task.checkCancellation()
                return
            }
            if let stream {
                logits = try stream.decode(Array(batch), position:Int(position), logits:Int(position)+batch.count >= ids.count)
                position += Int32(batch.count)
                try sampleMemory()
                return
            }
            guard !invalidated else { throw CancellationError() }
            guard let ctx, let buffer else { throw LocalFailure("Could not allocate a token batch.") }
            llama_batch_ext_clear(buffer)
            for token in batch {
                let idx = llama_batch_ext_add_token(buffer,0,token)
                guard idx >= 0 else { throw LocalFailure("Invalid token.") }
                llama_batch_ext_set_pos(buffer,idx,&position)
                if verify { llama_batch_ext_set_output_logits(buffer,idx,true) }
                position += 1
            }
            if !verify && position >= ids.count { llama_batch_ext_set_output_logits(buffer,Int32(batch.count-1),true) }
            let result = llama_process(ctx,LLAMA_PROCESS_TYPE_DECODE,buffer)
            try cancellation.check()
            guard result == 0 else { held = nil; throw LocalFailure("Local decoding failed.") }
            held?.append(contentsOf:batch)
        }
        try sampleMemory()
        let prefillStart = ProcessInfo.processInfo.systemUptime
        let fusions = MetalFusionProbe(enabled: lab && ctx != nil && effective.gpuLayers > 0)
        let prefillTimer = sign.beginInterval("Prefill")
        if images.isEmpty {
            let matchTimer = sign.beginInterval("Prefix")
            if reuse, let ctx, let session {
                if auxiliary {
                    borrowed = session.beginAuxiliary(ctx,required:ids.count+cap)
                    if !borrowed, let memory = llama_get_memory(ctx) { llama_memory_clear(memory,true) }
                } else {
                    stats.prefixTokens = session.restore(ctx,input:ids,output:cap)
                }
            } else if core != nil {
                stats.prefixTokens = try ml.start(auxiliary ? nil : scope,input:ids)
            }
            position = Int32(stats.prefixTokens)
            if held != nil { held = Array(ids.prefix(stats.prefixTokens)) }
            sign.endInterval("Prefix",matchTimer)
            metric.prefixMatch = ProcessInfo.processInfo.systemUptime-prefillStart
            if let ctx, let prefix, position == 0 {
                stats.prefixTokens = prefix.restore(ctx)
                position = Int32(stats.prefixTokens)
                held = Array(ids.prefix(stats.prefixTokens))
            }
            let checkpoint = auxiliary ? nil : session?.boundary(for:ids.count)
            while Int(position) < ids.count {
                let offset = Int(position)
                var end = min(ids.count,offset+effective.batch)
                if let checkpoint, offset < checkpoint { end = min(end,checkpoint) }
                if let prefix, offset < prefix.checkpoint { end = min(end,prefix.checkpoint) }
                if offset > 0 { try sampleMemory() }
                try await decode(ids[offset..<end])
                if let ctx, let prefix, end == prefix.checkpoint { prefix.save(ctx) }
                if let ctx, let held, end == checkpoint { session?.save(ctx,tokens:held) }
            }
        } else {
            guard let ctx, let projector, images.count <= 3 else { throw LocalFailure("Install a matching vision adapter and use up to three images.") }
            var params = mtmd_context_params_default()
            params.use_gpu = effective.gpuLayers > 0
            params.image_max_tokens = 512
            guard let vision = mtmd_init_from_file(projector.path,model,params) else { throw LocalFailure("Cannot load vision adapter.") }
            defer { mtmd_free(vision) }
            guard mtmd_support_vision(vision),let chunks = mtmd_input_chunks_init() else { throw LocalFailure("Vision unavailable.") }
            defer { mtmd_input_chunks_free(chunks) }
            var bitmaps = [OpaquePointer?]()
            defer { for bitmap in bitmaps { mtmd_bitmap_free(bitmap) } }
            for image in images {
                try Task.checkCancellation()
                guard image.starts(with:[0xff,0xd8]) || image.starts(with:[137,80,78,71]) else { throw LocalFailure("Use a JPEG or PNG image.") }
                let wrapper = image.withUnsafeBytes { bytes in
                    mtmd_helper_bitmap_init_from_buf(vision,bytes.bindMemory(to:UInt8.self).baseAddress,bytes.count,false,mtmd_helper_init_opt_default())
                }
                guard let bitmap = wrapper.bitmap else { throw LocalFailure("Cannot read image.") }
                bitmaps.append(bitmap)
            }
            let status = formatted.withCString { pointer in
                var input = mtmd_input_text(text:pointer,text_len:strlen(pointer),add_special:true,parse_special:true)
                return mtmd_tokenize(vision,chunks,&input,bitmaps,bitmaps.count)
            }
            guard status == 0, mtmd_helper_get_n_tokens(chunks) <= budget-cap else { throw LocalFailure("Cannot fit images in this context.") }
            try Task.checkCancellation()
            guard mtmd_helper_eval_chunks(vision,ctx,chunks,0,0,Int32(effective.batch),true,&position) == 0 else { throw LocalFailure("Vision inference failed.") }
        }
        // A lab timing boundary needs completion. A live request already
        // synchronizes when consuming the first output.
        if let ctx, lab { llama_synchronize(ctx) }
        sign.endInterval("Prefill",prefillTimer)
        metric.prefillFusions = fusions?.delta()
        let prefillSeconds = ProcessInfo.processInfo.systemUptime - prefillStart
        let promptTokens = Int(position)
        metric.submitted = max(0,promptTokens-stats.prefixTokens)
        let customStops = (effective.sampling?.stop ?? []) + halts
        var output = TokenStream(stops:customStops, opensReasoning:opensReasoning,
                                 toolCalls:halts.contains("</tool_call>"))
        var piece = TokenPieceBuffer()
        var one = [Int32](repeating:0,count:1)
        let maxDraft: Int = {
            guard let ctx, lookup else { return 0 }
            return recurrent ? min(outputs-1,Int(llama_n_rs_seq(ctx))) : outputs-1
        }()
        var draft = PromptLookup(prompt:ids,maximum:maxDraft)
        var pending = [Int32]()
        var row = 0
        var normalSteps = 0
        var normalCost = 0.0
        var verificationCost = 0.0
        var stepStart = 0.0
        var verifying = false
        func rollback() throws {
            defer { pending.removeAll(keepingCapacity:true); row = 0 }
            let unused = pending.count - row
            guard unused > 0, let ctx else { return }
            let t = ProcessInfo.processInfo.systemUptime
            let timer = sign.beginInterval("Rollback")
            defer { sign.endInterval("Rollback",timer) }
            let past = position - Int32(unused)
            guard let memory = llama_get_memory(ctx), llama_memory_seq_rm(memory,0,past,-1),
                  llama_memory_seq_pos_max(memory,0) == past - 1 else {
                held = nil
                throw LocalFailure("Local decoding failed.")
            }
            held?.removeLast(unused)
            position = past
            metric.rollbacks += 1
            metric.rollback += ProcessInfo.processInfo.systemUptime-t
        }
        var intervals: [Double] = []
        if lab { intervals.reserveCapacity(cap) }
        var firstVisible: Double?
        var cooled = false
        var first = 0.0, last = 0.0, lastToken = 0.0, count = 0
        // Reserve an answer window when a thinking model uses the whole budget.
        var injected = 0
        var closedReasoning = false
        while count < cap {
            if thinking == true, !closedReasoning, count >= cap*2/3 {
                closedReasoning = true
                if output.inReasoning {
                    let end = "\n</think>\n\n"
                    var boundary = [Int32](repeating:0,count:32)
                    let n = llama_tokenize(vocab,end,Int32(end.utf8.count),&boundary,32,false,true)
                    if n > 0, count+Int(n) < cap {
                        try rollback()
                        try await decode(boundary.prefix(Int(n)))
                        injected = Int(n)
                        count += injected
                        output.append(end.utf8)
                        if output.stopped { break }
                    }
                }
            }
            try Task.checkCancellation()
            if invalidated { throw CancellationError() }
            if count % 16 == 0 { try sampleMemory() }
            let token: Int32
            let sampled = ProcessInfo.processInfo.systemUptime
            let sampleTimer = sign.beginInterval("Sampling")
            if let ctx { token = try sampler.sample(context:ctx,index:count-injected, row:pending.isEmpty ? -1 : Int32(row)) }
            else if let core {
                token = try core.withLogits { try sampler.sample(logits:$0,index:count-injected) }
            } else { token = try sampler.sample(logits:logits,index:count-injected) }
            sign.endInterval("Sampling",sampleTimer)
            let sampleEnd = ProcessInfo.processInfo.systemUptime
            metric.sampling += sampleEnd-sampled
            // Include the next dependent sample in admission costs. GPU work
            // submitted by llama_process is asynchronous until this point.
            if stepStart > 0 {
                if verifying { verificationCost += sampleEnd-stepStart }
                else { normalSteps += 1; normalCost += sampleEnd-stepStart }
                stepStart = 0
            }
            if llama_vocab_is_eog(vocab,token) {
                // A completed immediate EOS is a hard quality failure, not a transport
                // interruption. Report time to the first sampled token, no visible TTFT.
                if count == 0 && lab { first = ProcessInfo.processInfo.systemUptime }
                break
            }
            try piece.append(vocab:vocab,token:token,to:&output)
            count += 1
            let now = ProcessInfo.processInfo.systemUptime
            if count == 1 { first = now }
            if lab, lastToken > 0 { intervals.append(now-lastToken) }
            if firstVisible == nil, output.hasVisibleText { firstVisible = now - start }
            lastToken = now
            if output.stopped { break }
            let heat = ProcessInfo.processInfo.thermalState
            if heat != snapshot.thermalState || !metric.thermalChanges.isEmpty {
                let state = String(heat.rawValue)
                if metric.thermalChanges.last?.hasSuffix(":"+state) != true { metric.thermalChanges.append(String(count)+":"+state) }
            }
            if output.hasChanges, now-last > (heat == .nominal ? 0.05 : 0.12) {
                last = now
                let streaming = sign.beginInterval("Streaming")
                defer {
                    sign.endInterval("Streaming",streaming)
                    metric.streaming += ProcessInfo.processInfo.systemUptime-now
                }
                if let delta {
                    if let change = output.takeDelta() { await delta(change) }
                } else { await update(output.snapshot()) }
            }
            if invalidated { throw CancellationError() }
            if row < pending.count && pending[row] == token {
                row += 1
                draft.accept(last:row == pending.count)
                _ = draft.observe(token,room:0,propose:false)
                continue
            }
            if !pending.isEmpty {
                if row < pending.count { draft.reject() }
                try rollback()
                if normalSteps >= 2 {
                    draft.evaluate(cost:verificationCost+metric.rollback,baseline:normalCost/Double(normalSteps))
                }
            }
            // A token at the configured boundary has no dependent prediction.
            guard count < cap else { break }
            let untilInjection = thinking == true && !closedReasoning ? cap*2/3-count : cap-count
            let room = min(cap-count-1,untilInjection-1,budget-Int(position)-1)
            pending = draft.observe(token,room:room,propose:room >= 2)
            verifying = !pending.isEmpty
            stepStart = ProcessInfo.processInfo.systemUptime
            metric.decodeBatches += 1
            if verifying {
                let timer = sign.beginInterval("Verification")
                defer { sign.endInterval("Verification",timer) }
                var batch = [token]
                batch.append(contentsOf:pending)
                try await decode(batch[...],verify:true)
                metric.verification += ProcessInfo.processInfo.systemUptime-stepStart
            } else {
                let timer = sign.beginInterval("Decode")
                defer { sign.endInterval("Decode",timer) }
                one[0] = token
                try await decode(one[...])
                metric.decode += ProcessInfo.processInfo.systemUptime-stepStart
            }
            if !lab, let ctx, !cooled, heat.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
                cooled = true
                llama_set_n_threads(ctx,min(2,Int32(effective.threads)),min(2,Int32(effective.threads)))
            }
        }
        try rollback()
        metric.proposed = draft.proposed
        metric.accepted = draft.accepted
        metric.verificationBatches = draft.batches
        count -= injected
        let elapsed = lastToken - first
        let total = ProcessInfo.processInfo.systemUptime - start
        try Task.checkCancellation()
        peak = max(peak, Int64(clamping: MemoryGovernor.shared.snapshot().physicalFootprintBytes))
        let result = output.finish()
        guard lab || !result.isEmpty else { throw LocalFailure("The model returned no text.",silent:true) }
        try cancellation.check()
        await update(output.snapshot())
        try cancellation.check()
        if lab && tokenizerFingerprint == nil {
            tokenizerFingerprint = try Self.fingerprint(vocab:vocab, template:template)
        }
        if let stream {
            let kv = stream.kv.metrics, w = stream.weights.metrics
            stats.readBytes = Int64(w.bytesRead + kv.bytesRead)
            stats.kvReadBytes = Int64(kv.bytesRead)
            stats.writtenBytes = Int64(kv.bytesWritten)
            stats.readSeconds = w.readSeconds + kv.readSeconds
            stats.writeSeconds = kv.writeSeconds
            stats.expertSelections = stream.expertSelections
            stats.expertProjections = stream.expertProjections
            stats.precision = storage.precision
            stats.budgetBytes = assessment.ramBytes
            stats.weightReadCalls = w.readCalls
            stats.weightHits = w.cacheHits
            stats.servedBytes = Int64(w.bytesServed)
            stats.hitRate = kv.hits + kv.misses > 0 ? Double(kv.hits)/Double(kv.hits+kv.misses) : nil
            stats.cacheEvictions = w.evictions + kv.evictions
            stats.prefetchHits = w.prefetchHits
            stats.peakHotBytes = Int64(kv.peakHotBytes + w.peakBytes)
            stats.activeDiskBytes = Int64(kv.coldBytes)
        } else if let prefix {
            stats.readBytes = prefix.readBytes
            stats.writtenBytes = prefix.writtenBytes
        }
        if let fusions, let ctx {
            llama_synchronize(ctx)
            metric.decodeFusions = fusions.delta()
        }
        let vm = MemoryGovernor.processResidency()
        metric.residentBytes = vm.resident
        metric.gpuBytes = MemoryGovernor.shared.snapshot().gpuCurrentAllocatedBytes
        let run = LocalRun(seconds:first > 0 ? first-start : total,speed:count > 1 && elapsed > 0 ? Double(count-1)/elapsed : nil,
            tokens:count,context:budget,thermal:DeviceProfile().heat,date:Date(),measurement:metric,batteryDelta:nil,
            machine:device.hardware,memoryDelta:lowestAvailable > 0 && lowestAvailable < device.available ? device.available-lowestAvailable : nil,
            engine:core != nil ? "Core ML" : assisted ? "GGML · streamed" : effective.gpuLayers > 0 ? "Metal" : "CPU",
            elapsed: total, prefillSeconds: prefillSeconds, promptTokens: promptTokens,
            peakBytes: peak > 0 ? peak : nil, tuning: effective, thermalStart: device.heat,
            loadSeconds: alreadyResident ? 0 : loadSeconds, coldStart: !alreadyResident,
            truncated: count + injected >= cap, trace: lab && trace ? sampler.traces : nil,
            interTokenSeconds: lab ? intervals : nil, firstVisibleSeconds: firstVisible,
            tokenizerFingerprint: lab ? tokenizerFingerprint : nil,
            parameterCount: lab && !assisted ? llama_model_n_params(model) : nil, storageMetrics:stats)
        try Task.checkCancellation()
        complete = true
        if !lab { installed?.recordGeneration(run) }
        return (result, run)
    }

    // The public vocabulary ABI exposes scores, spellings and token attributes,
    // but not all merge tables. Always pair this signature with the GGUF digest.
    private static func fingerprint(vocab: OpaquePointer, template: UnsafePointer<CChar>) throws -> String {
        var hash = SHA256()
        var block = Data("xythera-vocab-1".utf8)
        func append(_ number: UInt32) {
            withUnsafeBytes(of:number.littleEndian) { block.append(contentsOf:$0) }
        }
        func appendString(_ text:UnsafePointer<CChar>) {
            let count = strlen(text)
            append(UInt32(count))
            block.append(UnsafeRawPointer(text).assumingMemoryBound(to:UInt8.self),count:count)
        }
        appendString(template)
        for id in 0..<llama_vocab_n_tokens(vocab) {
            if id % 2048 == 0 { try Task.checkCancellation() }
            append(UInt32(id))
            append(llama_vocab_get_score(vocab,id).bitPattern)
            append(UInt32(truncatingIfNeeded:llama_vocab_get_attr(vocab,id).rawValue))
            guard let text = llama_vocab_get_text(vocab,id) else { throw SamplingPolicy.Invalid.vocabulary }
            appendString(text)
            if block.count >= 65536 {
                hash.update(data:block)
                block.removeAll(keepingCapacity:true)
            }
        }
        hash.update(data:block)
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }

    private func cacheShape(_ model: OpaquePointer, architecture: String) -> RuntimeTuning.CacheShape? {
        guard !llama_model_is_recurrent(model), !llama_model_is_hybrid(model) else { return nil }
        let layers = Int(llama_model_n_layer(model))
        let heads = Int(llama_model_n_head(model))
        let kv = Int(llama_model_n_head_kv(model))
        guard (1...1024).contains(layers), (1...4096).contains(heads), (1...heads).contains(kv) else { return nil }
        func dimension(_ suffix: String) -> Int {
            var buffer = [CChar](repeating: 0, count: 32)
            let key = architecture + ".attention." + suffix
            let count = llama_model_meta_val_str(model, key, &buffer, buffer.count)
            if count > 0, count < buffer.count, let length = Int(String(cString: buffer)) { return length }
            return Int(llama_model_n_embd(model)) / heads
        }
        let key = dimension("key_length"), value = dimension("value_length")
        guard (1...4096).contains(key), (1...4096).contains(value) else { return nil }
        let supported = RuntimeTuning.q8Architectures.contains(architecture)
        return .init(layers: layers, keysPerToken: layers * kv * key, valuesPerToken: layers * kv * value,
                     supportsQ8: supported && key.isMultiple(of: 32) && value.isMultiple(of: 32))
    }
}
