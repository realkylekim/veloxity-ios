import UIKit
import CryptoKit
import Metal
import os
import llama

@main final class ProbeDelegate:UIResponder,UIApplicationDelegate {
    func applicationDidReceiveMemoryWarning(_ application:UIApplication) { Probe.interrupt(.pressure) }
}

private enum L10n {
    static func string(_ key:String) -> String {
        Bundle.main.localizedString(forKey:key,value:nil,table:"Probe")
    }
}

final class ProbeScene:UIResponder,UIWindowSceneDelegate {
    private let status = UILabel(), count = UILabel()
    private let indicator = UIActivityIndicatorView(style:.large)
    private let progress = UIProgressView(progressViewStyle:.default)

    private let cancel = UIButton(type:.system)

    private func show(_ mode:String,_ completed:Int,_ total:Int,_ elapsed:Int,_ target:Int) {
        let key = mode.hasPrefix("error") ? "error" : mode
        let done = ["checked","finished","error"].contains(key)
        let reason = mode.hasPrefix("error: ") ? String(mode.dropFirst(7)) : ""
        let detail = ["interrupted","background","pressure","serious","critical"].contains(reason) ? reason : key
        status.text = L10n.string(detail)
        cancel.isHidden = done
        count.text = target > 0
            ? String(format:L10n.string("soak"),completed,elapsed/60,elapsed%60,target/60)
            : String(format:L10n.string("count"),completed,total)
        count.isHidden = key == "checked" || total == 0
        progress.isHidden = count.isHidden
        progress.progress = target > 0 ? min(1,Float(elapsed)/Float(target)) : Float(completed)/Float(max(1,total))
        if done {
            indicator.stopAnimating()
            UIAccessibility.post(notification:.announcement,argument:status.text)
        } else { indicator.startAnimating() }
    }

    var window:UIWindow?
    private var started = false
    func scene(_ scene:UIScene,willConnectTo session:UISceneSession,options connectionOptions:UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene:scene)
        let controller = UIViewController()
        controller.view.backgroundColor = .systemBackground
        let title = UILabel()
        title.text = CoreMLProbe.requested ? CoreMLProbe.modelName : L10n.string("title")
        title.accessibilityTraits.insert(.header)
        for (label,style) in [(title,UIFont.TextStyle.title1),(status,.headline),(count,.body)] {
            label.font = .preferredFont(forTextStyle:style)
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
            label.textAlignment = .center
        }
        count.textColor = .secondaryLabel
        let accent = UIColor(red:0.77,green:0.38,blue:0.25,alpha:1)
        progress.progressTintColor = accent
        progress.isAccessibilityElement = false
        indicator.color = accent
        indicator.isAccessibilityElement = false
        cancel.configuration = .tinted()
        cancel.configuration?.title = L10n.string("stop")
        cancel.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
        cancel.addAction(UIAction { [weak self] _ in
            Probe.interrupt(.interrupted)
            self?.cancel.isEnabled = false
            self?.cancel.configuration?.title = L10n.string("stopping")
        },for:.touchUpInside)
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(scroll)
        let stack = UIStackView(arrangedSubviews:[title,indicator,status,progress,count,cancel])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        let area = controller.view.safeAreaLayoutGuide
        let content = scroll.contentLayoutGuide, frame = scroll.frameLayoutGuide
        let fit = content.heightAnchor.constraint(equalTo:frame.heightAnchor)
        fit.priority = .defaultLow
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo:area.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo:area.trailingAnchor),
            scroll.topAnchor.constraint(equalTo:area.topAnchor),
            scroll.bottomAnchor.constraint(equalTo:area.bottomAnchor),
            content.widthAnchor.constraint(equalTo:frame.widthAnchor),
            content.heightAnchor.constraint(greaterThanOrEqualTo:frame.heightAnchor),fit,
            stack.centerXAnchor.constraint(equalTo:content.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo:content.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo:content.topAnchor,constant:16),
            stack.widthAnchor.constraint(equalTo:content.widthAnchor,multiplier:0.8)
        ])
        show("starting",0,0,0,0)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        self.window = window
    }
    func sceneDidBecomeActive(_ scene:UIScene) {
        guard !started else { return }
        started = true
        UIApplication.shared.isIdleTimerDisabled = true
        let worker = Probe { [weak self] mode,completed,total,elapsed,target in
            self?.show(mode,completed,total,elapsed,target)
        }
        if CoreMLProbe.requested {
            Task.detached(priority:.userInitiated) {
                await worker.runCoreML()
                await MainActor.run { UIApplication.shared.isIdleTimerDisabled = false }
            }
            return
        }
        DispatchQueue.global(qos:.userInitiated).async {
            worker.run()
            DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = false }
        }
    }
    func sceneDidEnterBackground(_ scene:UIScene) { Probe.interrupt(.background) }
}

private final class Probe {
    private static let stop = OSAllocatedUnfairLock<Fault?>(initialState:nil)
    static func interrupt(_ reason:Fault) { stop.withLock { if $0 == nil { $0 = reason } } }
    private let destination = URL.documentsDirectory.appending(path:"results.json")
    private let update:@MainActor @Sendable (String,Int,Int,Int,Int)->Void
    private var total = 0, target = 0
    private var started:Double?
    private var stopped:Double?
    private var elapsed:Double { started.map { (stopped ?? now) - $0 } ?? 0 }
    private var journal:FileHandle?
    private var timeline = [[String:Any]]()
    private var previousThermal = -1
    private var completedTokens = 0, promptTokens = 0, reusedTokens = 0
    init(update:@escaping @MainActor @Sendable (String,Int,Int,Int,Int)->Void) { self.update = update }
    private var rows = [[String:Any]]()
    private var report:[String:Any] = ["status":"starting","context":4096,"batch":256,"threads":2,"kv":"f16"]
    private var now:Double { ProcessInfo.processInfo.systemUptime }
    private var thermal:Int { ProcessInfo.processInfo.thermalState.rawValue }
    private var peak:UInt64 = 0
    private let sign = OSSignposter(subsystem:"xythera.veloxity.runtimeprobe26",category:"Inference")
    private func check() throws {
        if let cause = Self.stop.withLock({ $0 }) { throw cause }
        let state = ProcessInfo.processInfo.thermalState
        if state.rawValue != previousThermal {
            timeline.append(["uptime":now,"state":state.rawValue])
            previousThermal = state.rawValue
        }
        if let failure = ProbePlan.safetyStop(thermal:state,available:os_proc_available_memory(),soak:target > 0) {
            throw failure
        }
    }
    private static func permitLoad(soak:Bool) -> Bool {
        if let failure = ProbePlan.safetyStop(thermal:ProcessInfo.processInfo.thermalState,
                                              available:os_proc_available_memory(),soak:soak) {
            interrupt(failure)
        }
        return stop.withLock { $0 == nil }
    }
    private func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue:info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to:&info) { pointer in
            pointer.withMemoryRebound(to:integer_t.self,capacity:Int(count)) {
                task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),$0,&count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        peak = max(peak,info.phys_footprint)
        return info.phys_footprint
    }
    private func save(_ status:String) throws {
        let terminal = status == "finished" || status.hasPrefix("error") || status == "checked"
        let duration = elapsed
        report["status"] = status
        report["completed"] = rows.count
        report["completedTokens"] = completedTokens
        report["promptTokens"] = promptTokens
        report["reusedTokens"] = reusedTokens
        report["elapsedSeconds"] = duration
        report["thermalTimeline"] = timeline
        // Re-encoding all preceding rows every turn would perturb sustained measurements.
        // While running a soak the append-only journal contains all completed turns.
        if journal == nil || terminal { report["rows"] = rows }
        report["thermal"] = thermal
        report["available"] = os_proc_available_memory()
        report["footprint"] = footprint()
        report["sampledPeak"] = peak
        try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]).write(to:destination,options:.atomic)
        DispatchQueue.main.async { [update,completed=rows.count,total,target] in
            update(status,completed,total,Int(duration),target)
        }
        print("VXPROBE",status,rows.count,thermal)
        fflush(stdout)
    }
    func runCoreML() async {
        let probe = CoreMLProbe()
        await probe.run(check: {
            if let cause = Self.stop.withLock({ $0 }) { throw cause }
            if let cause = ProbePlan.safetyStop(thermal:ProcessInfo.processInfo.thermalState,
                                                available:os_proc_available_memory(),soak:true) {
                throw cause
            }
        }, update: { [update] status in
            DispatchQueue.main.async { update(status,0,0,0,0) }
        })
    }
    func run() {
        defer { try? journal?.close() }
        do {
            let file = URL.documentsDirectory.appending(path:"model.gguf")
            let plan = try ProbePlan(arguments:CommandLine.arguments)
            target = plan.seconds
            total = plan.variants.count * plan.turns
            report["variants"] = plan.variants
            report["cap"] = plan.cap
            report["turnsPerCycle"] = plan.turns
            report["targetSeconds"] = target
            report["startUnixTime"] = Date().timeIntervalSince1970
            report["startUptime"] = now
            report["startThermal"] = thermal
            report["os"] = ProcessInfo.processInfo.operatingSystemVersionString
            report["metal"] = MTLCreateSystemDefaultDevice()?.name
            report["physical"] = ProcessInfo.processInfo.physicalMemory
            let free = (try? FileManager.default.attributesOfFileSystem(forPath:URL.documentsDirectory.path)[.systemFreeSize] as? NSNumber)?.int64Value ?? -1
            report["freeStorage"] = free
            print("VXSPACE",free,os_proc_available_memory(),thermal)
            if CommandLine.arguments.contains("--check") {
                try save("checked")
                return
            }
            if target > 0 {
                let url = URL.documentsDirectory.appending(path:"turns-\(UUID().uuidString).jsonl")
                try Data().write(to:url,options:.withoutOverwriting)
                journal = try FileHandle(forWritingTo:url)
                report["journal"] = url.lastPathComponent
            }
            try save("starting")
            guard let bytes = try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize, bytes > 0 else { throw Fault.model }
            report["modelBytes"] = bytes
            try check()
            llama_log_set({ _,_,_ in },nil)
            llama_backend_init()
            defer { llama_backend_free() }
            guard llama_supports_gpu_offload() else { throw Fault.model }
            var mp = llama_model_default_params()
            mp.n_gpu_layers = 999
            mp.load_mode = LLAMA_LOAD_MODE_MMAP
            mp.check_tensors = false
            if target > 0 {
                mp.progress_callback = { _,_ in Probe.permitLoad(soak:true) }
            } else {
                mp.progress_callback = { _,_ in Probe.permitLoad(soak:false) }
            }
            try save("loading")
            let start = now
            guard let model = llama_model_load_from_file(file.path,mp) else { try check(); throw Fault.model }
            defer { llama_model_free(model) }
            report["loadSeconds"] = now - start
            report["parameters"] = llama_model_n_params(model)
            report["hybrid"] = llama_model_is_hybrid(model)
            report["recurrent"] = llama_model_is_recurrent(model)
            report["ggml"] = String(cString:ggml_commit())
            for name in plan.variants {
                try check()
                try save(name)
                try measure(model,name,plan)
            }
            try check()
            try save("finished")
        } catch {
            report["failure"] = String(describing:error)
            do { try save("error: " + String(describing:error)) }
            catch {
                DispatchQueue.main.async { [update,completed=rows.count,total,target,duration=elapsed] in
                    update("error",completed,total,Int(duration),target)
                }
                print("VXPROBE save error",error)
            }
            print("VXPROBE error",error)
        }
    }

    // Fixed prior assistant text keeps the next prompt identical even if a sampled ID diverges.
    private func input(_ vocab:OpaquePointer,_ template:UnsafePointer<CChar>,_ turn:Int) throws -> [Int32] {
        var strings = [UnsafeMutablePointer<CChar>]()
        defer { strings.forEach { free($0) } }
        func ptr(_ s:String) -> UnsafePointer<CChar> {
            let p = strdup(s)!
            strings.append(p)
            return UnsafePointer(p)
        }
        var messages = [llama_chat_message]()
        func add(_ role:String,_ text:String) {
            messages.append(llama_chat_message(role:ptr(role),content:ptr(text)))
        }
        add("system","You copy text exactly.\n" + String(repeating:"Use the requested language. Keep the punctuation.\n",count:18))
        let line = "The quick brown fox jumps over the lazy dog. The quick brown fox jumps over the lazy dog."
        for i in 0...turn {
            add("user","Line \(i). Copy exactly: " + line)
            if i < turn { add("assistant",line) }
        }
        var text = [CChar](repeating:0,count:65536)
        let n = llama_chat_apply_template(template,messages,messages.count,true,&text,65536)
        guard n > 0, n < 65536 else { throw Fault.tokenization }
        var ids = [Int32](repeating:0,count:4096)
        let count = llama_tokenize(vocab,text,n,&ids,4096,true,true)
        guard count > 0 else { throw Fault.tokenization }
        return Array(ids.prefix(Int(count)))
    }

    private func measure(_ model:OpaquePointer,_ variant:String,_ plan:ProbePlan) throws {
        let cap = plan.cap
        let cow = variant != "baseline", backend = variant == "backend"
        var cp = llama_context_default_params()
        cp.n_ctx = 4096
        cp.n_batch = 256
        cp.n_ubatch = 256
        cp.n_threads = 2
        cp.n_threads_batch = 2
        cp.n_seq_max = cow ? 2 : 1
        if cow { cp.kv_unified = true }
        cp.n_outputs_max = cp.n_seq_max
        cp.n_outputs_max_per_seq = 1
        cp.offload_kqv = true
        cp.op_offload = true
        cp.type_k = GGML_TYPE_F16
        cp.type_v = GGML_TYPE_F16
        cp.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_AUTO
        cp.no_perf = true
        let start = now
        guard let vocab = llama_model_get_vocab(model), let template = llama_model_chat_template(model,nil),
              let ctx = llama_init_from_model(model,cp) else { throw Fault.context }
        defer { llama_free(ctx) }
        let setup = now - start
        guard let buffer = llama_batch_ext_init(ctx) else { throw Fault.batch }
        defer { llama_batch_ext_free(buffer) }
        var session = InferenceSessionManager(model:model,context:ctx)
        if started == nil {
            started = now
            report["workloadUptime"] = started
        }
        stopped = nil
        defer { stopped = now }
        var completed = 0
        while plan.needsTurn(completed:completed,elapsed:elapsed) {
            try check()
            let turn = completed % plan.turns
            let cycle = completed / plan.turns
            if turn == 0 && cycle > 0 {
                guard let memory = llama_get_memory(ctx) else { throw Fault.context }
                llama_memory_clear(memory,true)
                session = InferenceSessionManager(model:model,context:ctx)
            }
            let initial = thermal
            let began = now
            var phaseName = "Tokenization", partialTokens = 0
            var complete = false
            defer {
                if !complete {
                    report["interruptedTurn"] = ["mode":variant,"turn":turn,"cycle":cycle,
                        "phase":phaseName,"tokens":partialTokens,"elapsed":now-began] as [String:Any]
                }
            }
            let ids = try input(vocab,template,turn)
            guard ids.count+cap <= 4096 else { throw Fault.tokenization }
            phaseName = "Sampler"
            let projector = UnsafeMutablePointer<llama_sampler_i>.allocate(capacity:1)
            projector.initialize(to:llama_sampler_i())
            defer { projector.deinitialize(count:1); projector.deallocate() }
            guard let chain = llama_sampler_chain_init(llama_sampler_chain_default_params()) else { throw Fault.sampler }
            defer { llama_sampler_free(chain) }
            guard let greedy = llama_sampler_init_greedy() else { throw Fault.sampler }
            llama_sampler_chain_add(chain,greedy)
            if backend {
                projector.pointee.name = { _ in
                    let name:StaticString = "selected-token"
                    return UnsafeRawPointer(name.utf8Start).assumingMemoryBound(to:CChar.self)
                }
                projector.pointee.apply = { _,_ in }
                projector.pointee.backend_init = { _,_,_ in true }
                projector.pointee.backend_apply = { _,_,_,data in
                    guard let data,data.pointee.sampled != nil else { return }
                    data.pointee.logits = nil; data.pointee.probs = nil; data.pointee.candidates = nil
                }
                guard let terminal = llama_sampler_init(projector,nil) else { throw Fault.sampler }
                llama_sampler_chain_add(chain,terminal)
                guard llama_set_sampler(ctx,0,chain) else { throw Fault.sampler }
            }
            defer { if backend { _ = llama_set_sampler(ctx,0,nil) } }
            phaseName = "Prefill"
            let prefillStart = now
            let phase = sign.beginInterval("Prefill")
            var prefillDone = false
            defer {
                if !prefillDone {
                    llama_synchronize(ctx)
                    sign.endInterval("Prefill",phase)
                }
            }
            let shared = turn > 0 ? session.restore(ctx,input:ids,output:cap) : 0
            var position = Int32(shared)
            var held = Array(ids.prefix(shared))
            let checkpoint = session.boundary(for:ids.count)
            func decode(_ tokens:ArraySlice<Int32>,_ logits:Bool) throws {
                try check()
                llama_batch_ext_clear(buffer)
                for id in tokens {
                    let i = llama_batch_ext_add_token(buffer,0,id)
                    guard i >= 0 else { throw Fault.batch }
                    llama_batch_ext_set_pos(buffer,i,&position)
                    position += 1
                }
                if logits { llama_batch_ext_set_output_logits(buffer,Int32(tokens.count-1),true) }
                guard llama_process(ctx,LLAMA_PROCESS_TYPE_DECODE,buffer) == 0 else { throw Fault.decode }
                held.append(contentsOf:tokens)
            }
            while Int(position) < ids.count {
                let from = Int(position)
                var end = min(from+256,ids.count)
                if let checkpoint,from < checkpoint { end = min(end,checkpoint) }
                try decode(ids[from..<end],!cow || end == ids.count)
                if end == checkpoint { session.save(ctx,tokens:held) }
            }
            llama_synchronize(ctx)
            sign.endInterval("Prefill",phase)
            prefillDone = true
            let prefill = now - prefillStart
            _ = footprint()
            phaseName = "Decode"
            let decodePhase = sign.beginInterval("Decode")
            var decodeDone = false
            defer {
                if !decodeDone {
                    llama_synchronize(ctx)
                    sign.endInterval("Decode",decodePhase)
                }
            }
            var tokens = [Int32](), first = 0.0, last = 0.0, backendSelected = 0
            while tokens.count < cap {
                try check()
                if backend && llama_get_sampled_token_ith(ctx,-1) != LLAMA_TOKEN_NULL { backendSelected += 1 }
                let id = llama_sampler_sample(chain,ctx,-1)
                if first == 0 { first = now }
                if llama_vocab_is_eog(vocab,id) { break }
                tokens.append(id)
                partialTokens = tokens.count
                last = now
                try decode(tokens.suffix(1),true)
            }
            llama_synchronize(ctx)
            sign.endInterval("Decode",decodePhase)
            decodeDone = true
            session.commit(held)
            let elapsed = now - began
            let digest = tokens.withUnsafeBytes { SHA256.hash(data:$0).map { String(format:"%02x",$0) }.joined() }
            let promptHash = ids.withUnsafeBytes { SHA256.hash(data:$0).map { String(format:"%02x",$0) }.joined() }
            let row:[String:Any] = [
                "mode":variant,"turn":turn,"cycle":cycle,"sequence":rows.count,"startUptime":began,
                "prompt":ids.count,"reused":shared,"tokens":tokens.count,
                "ttft":first-began,"prefill":prefill,"elapsed":elapsed,"contextSetup":setup,
                "speed":last > first ? Double(tokens.count - 1)/(last-first) : 0,
                "sha256":digest,"promptSHA256":promptHash,"backendSelected":backendSelected,
                "thermalStart":initial,"thermalEnd":thermal,"footprint":footprint(),"available":os_proc_available_memory()
            ]
            print("VXROW",variant,turn,ids.count,shared,tokens.count,first-began,prefill,digest.prefix(16))
            rows.append(row)
            completed += 1
            completedTokens += tokens.count
            promptTokens += ids.count
            reusedTokens += shared
            complete = true
            try autoreleasepool {
                if let journal {
                    var line = try JSONSerialization.data(withJSONObject:row)
                    line.append(10)
                    try journal.write(contentsOf:line)
                }
                try save(variant)
            }
            try check()
        }
    }
}
