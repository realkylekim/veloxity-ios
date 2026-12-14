import Foundation
import llama
import Metal
import os

struct LocalFailure: LocalizedError {
    var errorDescription:String?
    init(_ message:String) { errorDescription = L10n.string(message, table: .common) }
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
    var batteryDelta:Float?
    var machine:String?
    var memoryDelta:Int64?
    var engine:String?
    var summary:String {
        let rate = speed.map { String(format:"%.1f tok/s",$0) } ?? "—"
        return "\(rate) · " + String(format:"%.2f s",seconds) + " TTFT · \(context) ctx · \(thermal)"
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
    private var resident:(url:URL, model:OpaquePointer, metal:Bool)?
    private var releaseAfterRun = false
    private var busy = false

    func releaseWeights() {
        guard !busy else { releaseAfterRun = true; return }
        if let resident { llama_model_free(resident.model) }
        resident = nil
        releaseAfterRun = false
    }

    private func weights(_ url:URL, useGPUOffload:Bool = true, useMemoryMapping:Bool = true, progress:Progress? = nil) throws -> OpaquePointer {
        if let resident, resident.url == url { return resident.model }
        precondition(resident == nil)
        _ = Self.initialized
        var mp = llama_model_default_params()
        mp.check_tensors = true
        mp.load_mode = (useMemoryMapping && llama_supports_mmap()) ? LLAMA_LOAD_MODE_MMAP : LLAMA_LOAD_MODE_NONE
        mp.lazy_mode = LLAMA_LAZY_MODE_AUTO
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
        mp.n_gpu_layers = (useGPUOffload && llama_supports_gpu_offload()) ? 999 : 0
        #endif
        guard let model = llama_model_load_from_file(url.path,mp) else { throw LocalFailure("Cannot load this GGUF model.") }
        resident = (url,model,mp.n_gpu_layers > 0)
        return model
    }

    private var selection: LocalModel? {
        guard LocalModel.enabled, !CustomProvider.active, let m = LocalModel.selected, m.verified else { return nil }
        return m
    }

    @discardableResult func prepareSelection() -> Bool {
        (try? prepare(progress:nil)) != nil
    }

    func prepare(progress:Progress?) throws {
        guard let m = selection else {
            releaseWeights()
            throw LocalFailure("Choose a verified model in Local Model Hub.")
        }
        if resident?.url == m.url {
            releaseAfterRun = false
            return
        }
        guard !busy else { throw LocalFailure("Another local task is running.") }
        releaseWeights()
        let plan = MemoryGovernor.shared.llmPlan(modelFileSize: m.size, residentAlreadyLoaded: false)
        guard plan.fits else {
            throw LocalFailure("Not enough free memory or the device is too warm.")
        }
        guard try m.url.resourceValues(forKeys:[.fileSizeKey]).fileSize == Int(m.size) else {
            throw LocalFailure("Incomplete download.")
        }
        let model = try weights(m.url, useGPUOffload: plan.useGPUOffload, useMemoryMapping: plan.useMemoryMapping, progress: progress)
        guard llama_model_get_vocab(model) != nil, llama_model_chat_template(model,nil) != nil,
              llama_model_n_ctx_train(model) >= 512 else {
            releaseWeights()
            throw LocalFailure("A supported chat template is required.")
        }
    }

    func generate(url:URL,instruction:String,history:[String],prompt:String,limit:Int = 512,images:[Data] = [],projector:URL? = nil,thinking:Bool? = nil,
                  sampling:SamplingProfile? = nil,update:@escaping AppleModel.Update) async throws -> (String,LocalRun) {
        var waitedMs = 0
        while busy && waitedMs < 650 {
            try Task.checkCancellation()
            try await Task.sleep(for:.milliseconds(16))
            waitedMs += 16
        }
        guard !busy else { throw LocalFailure("Another local task is running.") }
        if resident?.url != url { releaseWeights() }
        busy = true
        defer {
            busy = false
            if releaseAfterRun || selection?.url != url { releaseWeights() }
        }
        try Task.checkCancellation()
        let device = DeviceProfile()
        let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        let extra = try projector?.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        let alreadyResident = (resident?.url == url)
        let prePlan = MemoryGovernor.shared.llmPlan(
            modelFileSize: Int64(size),
            projectorFileSize: Int64(extra),
            residentAlreadyLoaded: alreadyResident,
            snapshot: device.snapshot
        )
        guard size > 0, prePlan.fits else {
            throw LocalFailure("Not enough free memory or the device is too warm.")
        }
        let start = ProcessInfo.processInfo.systemUptime
        let model = try weights(url, useGPUOffload: prePlan.useGPUOffload, useMemoryMapping: prePlan.useMemoryMapping)
        guard let vocab = llama_model_get_vocab(model),let template = llama_model_chat_template(model,nil) else {
            throw LocalFailure("A supported chat template is required.")
        }
        let trainedCtx = Int(llama_model_n_ctx_train(model))
        let postPlan = MemoryGovernor.shared.llmPlan(
            modelFileSize: Int64(size),
            projectorFileSize: Int64(extra),
            modelTrainedContext: trainedCtx,
            residentAlreadyLoaded: true
        )
        guard postPlan.fits else {
            releaseWeights()
            throw LocalFailure("Not enough free memory or the device is too warm.")
        }
        let constrained = ProcessInfo.processInfo.isLowPowerModeEnabled || device.thermal == .fair || device.snapshot.tier >= .elevated
        var budget = postPlan.recommendedContext
        guard budget >= 512 else { throw LocalFailure("Context is too small.") }
        func allocateContext(contextLength: Int, batchLength: Int) -> OpaquePointer? {
            var cp = llama_context_default_params()
            cp.n_ctx = UInt32(contextLength)
            cp.n_batch = UInt32(batchLength)
            cp.n_ubatch = UInt32(batchLength)
            cp.n_threads = Int32(min(constrained ? 2 : 4, ProcessInfo.processInfo.activeProcessorCount))
            cp.n_threads_batch = cp.n_threads
            return llama_init_from_model(model, cp)
        }
        let allocatedCtx: OpaquePointer
        if let primary = allocateContext(contextLength: budget, batchLength: postPlan.recommendedBatch) {
            allocatedCtx = primary
        } else {
            // Dynamic fallback: halve context and batch once under transient allocation pressure before failing.
            budget = max(512, budget / 2)
            guard let fallback = allocateContext(contextLength: budget, batchLength: max(128, postPlan.recommendedBatch / 2)) else {
                releaseWeights()
                throw LocalFailure("Could not allocate the model context.")
            }
            allocatedCtx = fallback
        }
        let ctx = allocatedCtx
        defer { llama_free(ctx) }
        var cap = min(limit,budget/2)
        var lowestAvailable = device.available
        var formatted = ""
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
            if thinking == false {
                let tail = String(decoding:bytes.prefix(Int(n)).suffix(50).map { UInt8(bitPattern:$0) },as:UTF8.self)
                let close = tail.hasSuffix("<think>\n") ? "\n</think>\n\n" : tail.hasSuffix("<|im_start|>assistant\n") ? "<think>\n\n</think>\n\n" : ""
                bytes.insert(contentsOf:close.utf8CString.dropLast(),at:Int(n))
                n += Int32(close.utf8.count)
            }
            if !images.isEmpty { formatted = String(decoding:bytes.prefix(Int(n)).map { UInt8(bitPattern:$0) },as:UTF8.self) }
            var ids = [Int32](repeating:0,count:budget-min(cap,128))
            let count = llama_tokenize(vocab,bytes,n,&ids,Int32(ids.count),true,true)
            return count > 0 ? Array(ids.prefix(Int(count))) : []
        }
        var turns = history.suffix(24)
        var ids = try tokens(turns)
        while ids.isEmpty && !turns.isEmpty {
            turns = turns.dropFirst(min(2,turns.count))
            ids = try tokens(turns)
        }
        if ids.isEmpty, instruction.hasPrefix(DotContext.policy) {
            // Above estimates can undercount CJK or emoji. Retry with the real
            // tokenizer, dropping only complete optional records in reverse rank.
            var lines = submitted.components(separatedBy:"\n")
            while ids.isEmpty, let line = lines.last,
                  ["conversation","memory","user","skill","relationship"].contains(String(line.prefix(while: { $0 != "." }))) {
                lines.removeLast()
                submitted = lines.joined(separator:"\n")
                ids = try tokens(turns)
            }
        }
        guard !ids.isEmpty else { throw LocalFailure("Shorten your message to fit this model.") }
        #if DEBUG
        if images.isEmpty { await DotContextInspector.measured(instruction,tokens:ids.count,actual:submitted) }
        #endif
        cap = min(cap,budget-ids.count)
        guard let buffer = llama_batch_ext_init(ctx) else { throw LocalFailure("Could not allocate a token batch.") }
        defer { llama_batch_ext_free(buffer) }
        var position:Int32 = 0
        func decode(_ batch:inout [Int32]) throws {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.thermalState.rawValue < 2 else { throw LocalFailure("Let the device cool down before continuing.") }
            llama_batch_ext_clear(buffer)
            for token in batch {
                let idx = llama_batch_ext_add_token(buffer,0,token)
                guard idx >= 0 else { throw LocalFailure("Invalid token.") }
                llama_batch_ext_set_pos(buffer,idx,&position)
                position += 1
            }
            llama_batch_ext_set_output_logits(buffer,Int32(batch.count-1),true)
            let result = llama_process(ctx,LLAMA_PROCESS_TYPE_DECODE,buffer)
            guard result == 0 else { throw LocalFailure("Local decoding failed.") }
        }
        if images.isEmpty {
            for offset in stride(from:0,to:ids.count,by:256) {
                var batch = Array(ids[offset...].prefix(256))
                try decode(&batch)
            }
        } else {
            guard let projector, images.count <= 3 else { throw LocalFailure("Install a matching vision adapter and use up to three images.") }
            var params = mtmd_context_params_default()
            params.use_gpu = resident?.metal == true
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
            #if DEBUG
            await DotContextInspector.measured(instruction,tokens:Int(mtmd_helper_get_n_tokens(chunks)),actual:submitted)
            #endif
            guard mtmd_helper_eval_chunks(vision,ctx,chunks,0,0,256,true,&position) == 0 else { throw LocalFailure("Vision inference failed.") }
        }
        guard let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params()) else {
            throw LocalFailure("Sampler unavailable.")
        }
        defer { llama_sampler_free(sampler) }
        let profile = sampling ?? .deterministic
        let penaltyWindow = min(profile.repeatLastN, Int32(max(32, cap)))
        if profile.greedy {
            if let penalty = llama_sampler_init_penalties(llama_vocab_n_tokens(vocab), penaltyWindow, profile.repeatPenalty, profile.frequencyPenalty, profile.presencePenalty) {
                llama_sampler_chain_add(sampler, penalty)
            }
            guard let greedy = llama_sampler_init_greedy() else { throw LocalFailure("Sampler unavailable.") }
            llama_sampler_chain_add(sampler, greedy)
        } else {
            if let topK = llama_sampler_init_top_k(profile.topK) { llama_sampler_chain_add(sampler, topK) }
            if let topP = llama_sampler_init_top_p(profile.topP, 1) { llama_sampler_chain_add(sampler, topP) }
            if let minP = llama_sampler_init_min_p(profile.minP, 1) { llama_sampler_chain_add(sampler, minP) }
            if let penalty = llama_sampler_init_penalties(llama_vocab_n_tokens(vocab), penaltyWindow, profile.repeatPenalty, profile.frequencyPenalty, profile.presencePenalty) {
                llama_sampler_chain_add(sampler, penalty)
            }
            if let temp = llama_sampler_init_temp(profile.temperature) { llama_sampler_chain_add(sampler, temp) }
            guard let dist = llama_sampler_init_dist(UInt32.random(in: 1...UInt32.max)) else {
                throw LocalFailure("Sampler unavailable.")
            }
            llama_sampler_chain_add(sampler, dist)
        }
        func visible(_ raw:String)->String {
            var value = raw
            for stop in ["<|im_end|>", "<|eot_id|>", "<end_of_turn>", "</s>"] {
                if let range = value.range(of: stop) {
                    value = String(value[..<range.lowerBound])
                }
            }
            let trimmed = value.trimmingCharacters(in:.whitespacesAndNewlines)
            if let end = trimmed.range(of:"</think>") {
                return DotOutput.scrubControlLeaks(String(trimmed[end.upperBound...]))
            }
            return trimmed.hasPrefix("<think>") || "<think>".hasPrefix(trimmed) ? "" : DotOutput.scrubControlLeaks(value)
        }
        var bytes = Data(), first = 0.0, last = 0.0, count = 0
        // Reserve an answer window when a thinking model uses the whole budget.
        var injected = 0
        var closedReasoning = false
        while count < cap {
            if thinking == true, !closedReasoning, count >= cap*2/3 {
                closedReasoning = true
                let raw = String(decoding:bytes,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
                if raw.hasPrefix("<think>"), !raw.contains("</think>") {
                    let end = "\n</think>\n\n"
                    var boundary = [Int32](repeating:0,count:32)
                    let n = llama_tokenize(vocab,end,Int32(end.utf8.count),&boundary,32,false,true)
                    if n > 0, count+Int(n) < cap {
                        var tail = Array(boundary.prefix(Int(n)))
                        try decode(&tail)
                        bytes.append(contentsOf:end.utf8)
                        injected = Int(n)
                        count += injected
                    }
                }
            }
            try Task.checkCancellation()
            if count % 16 == 0 {
                let liveSnap = MemoryGovernor.shared.snapshot()
                lowestAvailable = min(lowestAvailable, Int64(clamping: liveSnap.availableHeadroomBytes))
                if MemoryGovernor.shared.shouldAbortActiveGeneration(snapshot: liveSnap) {
                    releaseAfterRun = true
                    break
                }
            }
            let token = llama_sampler_sample(sampler,ctx,-1)
            if llama_vocab_is_eog(vocab,token) { break }
            var buf = [CChar](repeating:0,count:4096)
            let n = llama_token_to_piece(vocab,token,&buf,Int32(buf.count),0,false)
            guard n >= 0 else { throw LocalFailure("Invalid model output.") }
            bytes.append(contentsOf:buf.prefix(Int(n)).map { UInt8(bitPattern:$0) })
            count += 1
            if let currentText = String(data:bytes,encoding:.utf8),
               ["<|im_end|>", "<|eot_id|>", "<end_of_turn>", "</s>"].contains(where: { currentText.contains($0) }) {
                break
            }
            let now = ProcessInfo.processInfo.systemUptime
            if count == 1 { first = now }
            if now-last > 0.04,let text = String(data:bytes,encoding:.utf8) { last = now; let answer = visible(text); if !answer.isEmpty { await update(answer) } }
            var one = [token]
            try decode(&one)
        }
        count -= injected
        let elapsed = ProcessInfo.processInfo.systemUptime-first
        let result = visible(String(decoding:bytes,as:UTF8.self))
        guard !result.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw LocalFailure("The model returned no text.") }
        await update(result)
        return (result,LocalRun(seconds:first-start,speed:count > 1 && elapsed > 0 ? Double(count-1)/elapsed : nil,
            tokens:count,context:budget,thermal:DeviceProfile().heat,date:Date(),batteryDelta:nil,
            machine:device.hardware,memoryDelta:lowestAvailable > 0 && lowestAvailable < device.available ? device.available-lowestAvailable : nil,
            engine:resident?.metal == true ? "Metal" : "CPU"))
    }
}
