import SwiftUI
import UniformTypeIdentifiers

func lab(_ key: String) -> String {
    L10n.string("intelligence.lab." + key, table: .intelligence)
}
func labCommon(_ key: String) -> String { L10n.string(key, table: .common) }
func labNumber(_ value: Double) -> String {
    value.formatted(.number.precision(.significantDigits(1...4)))
}

private struct LabDraft {
    var base: RuntimeTuning
    var policy: SamplingPolicy
    var task = TuningTask.math
    var paired = false
    var corpus: TuningCorpus?
    var method = TuningMethod.tpe
    var goal = TuningGoal.quality
    var space = TuningSpace()
    var count = 6
    var minutes = 15
    var tokens = 16384
    var seed: UInt64 = 42
    var trace = false
    var stops = "", breakers = "", bias = ""
    init(_ tuning: RuntimeTuning) {
        base = tuning
        policy = tuning.sampling ?? SamplingPolicy()
        stops = Self.json(policy.stop)
        breakers = Self.json(policy.breakers)
        bias = Self.json(Dictionary(uniqueKeysWithValues: policy.bias.map { (String($0.key),$0.value) }))
    }

    private static func json<T:Encodable>(_ value:T) -> String {
        guard let data = try? JSONEncoder().encode(value) else { return "" }
        return String(decoding:data,as:UTF8.self)
    }

    func tuning() throws -> RuntimeTuning {
        var tuning = base
        var sampling = policy
        let decoder = JSONDecoder()
        sampling.stop = try decoder.decode([String].self,from:Data(stops.utf8))
        sampling.breakers = try decoder.decode([String].self,from:Data(breakers.utf8))
        let values = try decoder.decode([String:Float].self,from:Data(bias.utf8))
        sampling.bias = [:]
        for (key,value) in values {
            guard let id = Int32(key), id >= 0, sampling.bias[id] == nil else { throw SamplingPolicy.Invalid.range }
            sampling.bias[id] = value
        }
        tuning.sampling = sampling
        try sampling.validate(tuning)
        return tuning
    }

    var search: TuningSearch {
        var result = TuningSearch(method:method,budget:count,seed:seed)
        result.space = space
        return result
    }

    var maximumMinimumTokens: Int { min(base.bounded.maxOutput, task.tokenLimit) - 1 }
    var validMinimum: Bool { (0...maximumMinimumTokens).contains(policy.minimumTokens) }
    var validLaunch: Bool { validMinimum && space.isValid && (try? tuning()) != nil }
}

struct TuningLab: View {
    let model: LocalModel
    private var validComparison: Bool {
        guard draft.paired else { return true }
        let baseline = RuntimeTuning.load(model)
        return draft.policy.minimumTokens < min(draft.task.tokenLimit,baseline.bounded.maxOutput)
            && (try? TuningSearch(comparing:draft.tuning(),against:baseline,seed:draft.seed)) != nil
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var type
    @StateObject private var session: TuningSession
    @State private var draft: LabDraft
    @State private var pane = 0
    @State private var drafts: [RuntimeTuning] = []
    @State private var issue = false
    @State private var importing = false
    @State private var readingCorpus = false
    @State private var invalidCorpus = false
    @State private var files: [URL] = []
    @State private var canRollback = false
    @State private var active: Int?
    @State private var confirmPromotion = false
    @State private var candidate = 0
    @State private var position = ScrollPosition(edge:.top)

    init(model: LocalModel) {
        self.model = model
        _session = StateObject(wrappedValue:TuningSession(model:model))
        _draft = State(initialValue: LabDraft(RuntimeTuning.load(model)))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    HStack(spacing:14) {
                        HubBrand(repo:model.repo)
                        VStack(alignment:.leading,spacing:4) {
                            Text(hubName(model.repo).0).font(.face(.title2,.semibold))
                            Text([model.architecture,model.quant,String(model.digest.prefix(10))].joined(separator:" · "))
                                .font(.face(.caption,design:.monospaced)).foregroundStyle(.secondary)
                        }
                    }.accessibilityElement(children:.combine)
                    if let message = session.message, !message.isEmpty {
                        Label(message,icon:"info.circle").font(.subheadline).foregroundStyle(.secondary)
                    }
                    switch pane {
                    case 0: setup.disabled(session.running)
                    case 1: LabSampler(draft:$draft).disabled(session.running)
                    default: reports
                    }
                }
                .frame(maxWidth:740, alignment:.leading)
                .padding(.horizontal,22).padding(.vertical,14)
                .frame(maxWidth:.infinity)
            }
            .scrollPosition($position)
            .scrollDismissesKeyboard(.interactively)
            .scrollEdgeEffectStyle(.soft,for:.vertical)
            .safeAreaBar(edge:.bottom,spacing:0) {
                actions.padding(.horizontal,18).padding(.vertical,8).frame(maxWidth:.infinity)
            }
            .navigationTitle(lab("title")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.confirmationAction) {
                    Button(labCommon("Done")) { session.pause(); dismiss() }
                }
                ToolbarItem(placement:.cancellationAction) {
                    history
                }
            }
            .safeAreaBar(edge:.top,spacing:0) {
                controls.padding(.horizontal,20).padding(.vertical,6)
            }
            .onAppear { reload() }
            .fileImporter(isPresented:$importing,allowedContentTypes:[.json]) { result in
                guard case .success(let url) = result else { invalidCorpus = true; return }
                readingCorpus = true
                Task {
                    defer { readingCorpus = false }
                    do {
                        let corpus = try await Task.detached(priority:.userInitiated) {
                            try TuningCorpus.read(url)
                        }.value
                        guard let first = corpus.cases.first else { invalidCorpus = true; return }
                        draft.task = first.task
                        draft.corpus = corpus
                    } catch { invalidCorpus = true }
                }
            }
            .alert(lab("badCorpus"),isPresented:$invalidCorpus) { Button(labCommon("Done")) {} }
            .onChange(of:phase) { _,new in if new != .active && session.running { session.pause() } }
            .onDisappear { if session.running { session.pause() } }
            .onChange(of:session.experiment?.id) { _,_ in files = []; candidate = session.experiment?.finalist ?? 0; reload() }
            .onChange(of:session.running) { _,active in if !active { reload() } }
            .onChange(of:pane) { _,_ in
                position.scrollTo(edge:.top)
                TouchFeedback.shared.play(.tab)
            }
            .alert(lab("invalid"),isPresented:$issue) { Button(labCommon("Done")) {} }
            .confirmationDialog(lab("activate"),isPresented:$confirmPromotion,titleVisibility:.visible) {
                Button(lab("activate")) {
                    guard let e = session.experiment else { return }
                    commit { try TuningProfiles.promote(e,model:model,candidate:candidate) }
                }
            }
        }
    }

    private func reload() {
        drafts = TuningProfiles.drafts(model)
        canRollback = TuningProfiles.canRollback(model)
        active = session.experiment.flatMap { TuningProfiles.activeCandidate(model,experiment:$0.id) }
    }

    private func commit(_ operation:() throws -> Void) {
        do {
            try operation()
            reload()
            TouchFeedback.shared.play(.confirm)
        } catch {
            issue = true
            TouchFeedback.shared.play(.warning)
        }
    }

    private var controls:some View {
        @ViewBuilder var names:some View {
            Text(labCommon("Search")).tag(0)
            Text(tuningLabel("sampling")).tag(1)
            Text(lab("results")).tag(2)
        }
        return Group {
            if type.isAccessibilitySize { Choice(lab("title"),selection:$pane) { names } }
            else { Picker(lab("title"),selection:$pane) { names }.pickerStyle(.segmented) }
        }.frame(maxWidth:560).accessibilityIdentifier("tuning.panes")
    }

    private var history:some View {
        Menu {
            ForEach(session.history,id:\.self) { id in
                Button(String(id.uuidString.prefix(12))) {
                    session.load(id)
                    pane = 2
                }
            }
        } label: { Label(labCommon("History"),icon:"clock.arrow.circlepath") }
        .disabled(session.running || session.history.isEmpty)
    }

    @ViewBuilder private var actions:some View {
        if session.running {
            Button {
                session.pause()
                TouchFeedback.shared.play(.retract)
            } label: {
                Label(labCommon("Pause")+" · "+String(session.experiment?.records.count ?? 0),icon:"pause.fill")
                    .monospacedDigit().contentTransition(reduced ? .identity : .numericText())
            }.buttonStyle(.glass).controlSize(.large).accessibilityIdentifier("tuning.pause")
        } else if pane == 0 {
            Button {
                commit {
                    let tuning = try draft.tuning()
                    files = []
                    let baseline = draft.paired ? RuntimeTuning.load(model) : tuning
                    let plan = draft.paired ? try TuningSearch(comparing:tuning,against:baseline,seed:draft.seed) : draft.search
                    session.start(tuning:baseline,task:draft.task,search:plan,seconds:draft.minutes*60,tokens:draft.tokens,trace:draft.trace,goal:draft.task.objective && !draft.paired ? draft.goal : .quality,corpus:draft.corpus)
                    pane = 2
                }
            } label: { Label(lab("start"),icon:"play.fill") }
                .buttonStyle(.glassProminent).controlSize(.large).accessibilityIdentifier("tuning.start")
                .disabled(readingCorpus || !draft.validLaunch || !validComparison)
        } else if pane == 1 {
            Button {
                commit { try TuningProfiles.saveDraft(draft.tuning(),model:model) }
            } label: { Label(lab("save"),icon:"bookmark") }
                .buttonStyle(.glass).controlSize(.large).accessibilityIdentifier("tuning.save")
                .disabled((try? draft.tuning()) == nil)
        } else if let experiment = session.experiment {
            HStack {
                if experiment.status != .completed {
                    Button {
                        files = []
                        if experiment.stopReason == "budget" { session.resume(seconds:draft.minutes*60,tokens:draft.tokens) }
                        else { session.resume() }
                    } label: { Label(labCommon("Resume"),icon:"play.fill") }
                        .buttonStyle(.glass).accessibilityIdentifier("tuning.resume")
                }
                if candidate != active && TuningProfiles.canPromote(experiment,model:model,candidate:candidate) {
                    Button(lab("activate")) { confirmPromotion = true }.buttonStyle(.glassProminent)
                }
                if files.isEmpty {
                    Button { commit { files = try session.export() } } label: {
                        Label(lab("export"),icon:"doc.badge.arrow.up")
                    }.buttonStyle(.glass)
                } else {
                    ShareLink(items:files) { Label(labCommon("Share"),icon:"square.and.arrow.up") }.buttonStyle(.glass)
                }
            }.controlSize(.large)
        } else {
            Button(labCommon("Search")) { pane = 0 }.buttonStyle(.glass)
        }
    }

    @ViewBuilder private var setup:some View {
        VStack(alignment:.leading,spacing:10) {
            Text(lab("study")).font(.face(.title3,.semibold))
            Text(lab("privacy")).font(.subheadline).foregroundStyle(.secondary)
            LabeledContent(labCommon("Task")) {
                Choice(labCommon("Task"),selection:$draft.task) {
                    ForEach(TuningTask.allCases,id:\.self) { task in Text(lab(task.rawValue)).tag(task) }
                }.disabled(draft.corpus != nil || readingCorpus)
            }
            if !draft.validLaunch {
                Button { pane = 1 } label: {
                    Label(draft.validMinimum ? lab("invalid") : lab("min")+" ≤ "+String(draft.maximumMinimumTokens),
                          icon:"exclamationmark.triangle")
                }.font(.subheadline)
            }
            Toggle(lab("paired"),isOn:$draft.paired).accessibilityIdentifier("tuning.paired")
            if draft.paired {
                Text(lab("pairedNote")).font(.footnote).foregroundStyle(.secondary)
                if !validComparison {
                    Button(lab("editPolicy")) { pane = 1 }.accessibilityIdentifier("tuning.editPolicy")
                }
            } else {
                LabeledContent(lab("method")) {
                    Choice(lab("method"),selection:$draft.method) {
                        ForEach(TuningMethod.allCases,id:\.self) { method in Text(lab(method.rawValue)).tag(method) }
                    }
                }
            }
            if draft.task.objective && !draft.paired {
                LabeledContent(tuningLabel("strategy")) {
                    Choice(tuningLabel("strategy"),selection:$draft.goal) {
                        ForEach(TuningGoal.allCases,id:\.self) { goal in Text(lab(goal.rawValue)).tag(goal) }
                    }
                }
            }
            let name = draft.corpus.map { String($0.identity.prefix(17)) } ?? TuningDataset.version
            DisclosureGroup(lab("cases")+" · "+name) {
                ForEach(TuningSplit.allCases,id:\.self) { split in
                    let examples = (draft.corpus?.cases ?? TuningDataset.cases).filter { $0.task == draft.task && $0.split == split }
                    LabeledContent(lab(split.rawValue),value:examples.count.formatted()).padding(.vertical,5)
                }
                if readingCorpus {
                    ProgressView()
                } else if draft.corpus == nil {
                    Button(lab("selectCorpus"),icon:"doc.badge.plus") { importing = true }
                } else {
                    Button(labCommon("Remove"),icon:"minus.circle") { draft.corpus = nil }
                }
            }
        }
        Divider()
        VStack(alignment:.leading,spacing:12) {
            Text(lab("limits")).font(.face(.title3,.semibold))
            if !draft.paired {
                Stepper(lab("candidates")+" · "+String(draft.count),value:$draft.count,in:1...100)
            }
            if draft.corpus != nil {
                Label(lab("localCases"),icon:"lock").font(.footnote).foregroundStyle(.secondary)
            } else if !draft.task.objective || !TuningAnalysis.sufficientForPromotion(task:draft.task,comparisons:draft.paired ? 1 : draft.count) {
                Label(lab(draft.task.objective ? "smallStudy" : "blindOnly"),icon:"info.circle")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Stepper(lab("minutes")+" · "+String(draft.minutes),value:$draft.minutes,in:1...1440)
            Stepper(lab("generated")+" · "+draft.tokens.formatted(),value:$draft.tokens,in:256...1_000_000,step:256)
            LabeledContent(tuningLabel("seed")) {
                TextField(tuningLabel("seed"),value:$draft.seed,format:.number.grouping(.never))
                    .multilineTextAlignment(.trailing).keyboardType(.numberPad)
            }
            Toggle(lab("trace"),isOn:$draft.trace)
            if draft.trace {
                Label(lab("traceNote"),icon:"info.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !draft.paired {
                DisclosureGroup(lab("bounds")) {
                    LabSpace(space:$draft.space,policy:draft.policy).padding(.top,12)
                }
            }
        }.monospacedDigit()
        if !drafts.isEmpty || canRollback {
            Divider()
            if !drafts.isEmpty {
                Menu {
                    ForEach(drafts.indices,id:\.self) { i in
                        Button("#\(i+1) · "+labSignature(drafts[i])) {
                            draft = LabDraft(drafts[i])
                            pane = 1
                        }
                    }
                } label: { Label(lab("drafts")+" · "+String(drafts.count),icon:"bookmark") }
            }
            if canRollback {
                Button(lab("rollback"),icon:"arrow.uturn.backward") {
                    commit {
                        try TuningProfiles.rollback(model)
                        draft = LabDraft(RuntimeTuning.load(model))
                    }
                }
            }
        }
    }

    @ViewBuilder private var reports:some View {
        if let e = session.experiment {
            Text(lab(e.status.rawValue)).font(.face(.title2,.semibold))
            Text([lab(e.task.rawValue), L10n.date(e.created,timeStyle:.standard),String(e.id.uuidString.prefix(8))].joined(separator:" · "))
                .font(.footnote).foregroundStyle(.secondary)
            LabeledContent(lab("generated"),value:e.consumed.formatted()+" / "+e.tokens.formatted())
                .font(.subheadline.monospacedDigit())
            LabeledContent(labCommon("Duration"),value:labNumber(e.duration)+" / "+String(e.seconds)+" s")
                .font(.subheadline.monospacedDigit())
            if let active { Label(L10n.string("studio.active",table:.settings)+" · #"+String(active),icon:"checkmark.seal") }
            if !session.running, let reason = e.stopReason, session.message == nil {
                Label(lab(reason),icon:"info.circle").font(.subheadline).foregroundStyle(.secondary)
            }
            if e.stopReason == "budget" {
                Stepper("+ "+String(draft.minutes)+" "+lab("minutes"),value:$draft.minutes,in:1...1440)
                Stepper("+ "+draft.tokens.formatted()+" "+lab("generated"),value:$draft.tokens,in:256...1_000_000,step:256)
            }
            if !e.failures.isEmpty {
                DisclosureGroup(lab("failed")+" · "+String(e.failures.count)) {
                    ForEach(e.failures.indices,id:\.self) { Text(e.failures[$0]).textSelection(.enabled) }
                }
            }
            if !e.records.isEmpty {
                LabReport(experiment:e,candidate:$candidate,live:session.running) { vote in
                    files = []
                    session.vote(vote)
                } fork:{ configuration in
                    draft = LabDraft(configuration)
                    draft.task = e.task
                    draft.corpus = e.corpus
                    pane = 1
                }.id(e.id)
            } else if session.running {
                ProgressView().frame(maxWidth:.infinity)
            }
        } else if !session.history.isEmpty {
            Text(labCommon("History")).font(.face(.title2,.semibold)).accessibilityAddTraits(.isHeader)
            ForEach(session.history,id:\.self) { id in
                Button { session.load(id) } label: {
                    HStack {
                        Label(String(id.uuidString.prefix(12)),icon:"clock.arrow.circlepath")
                            .font(.face(.body,design:.monospaced))
                        Spacer()
                        Image(icon:"chevron.forward").font(.face(.footnote,.medium)).foregroundStyle(.secondary)
                    }.frame(minHeight:44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("tuning.history." + id.uuidString)
            }
        } else {
            InkState(kind:.chart,title:lab("empty"),detail:lab("privacy"))
                .accessibilityIdentifier("tuning.empty")
        }
    }
}

func labSignature(_ value:RuntimeTuning) -> String {
    "T \(labNumber(value.temperature))  ·  K \(value.topK)  ·  P \(labNumber(value.topP))  ·  Min-P \(labNumber(value.minP))"
}

private struct LabSpace: View {
    @Binding var space:TuningSpace
    let policy: SamplingPolicy
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            bounds("temperature",$space.temperature,0.01...2)
            if policy.order.contains(.topP) { bounds("topP",$space.topP,0.01...1) }
            if policy.order.contains(.minP) { bounds("minP",$space.minP,0...1) }
            bounds("repetition",$space.repetition,1...2)
            if policy.order.contains(.topK) {
                bounds("topK",Binding(get:{Double(space.topK.lowerBound)...Double(space.topK.upperBound)},set:{
                    space.topK = Int($0.lowerBound)...Int($0.upperBound)
                }),1...200)
            }
            if SamplingPolicy.orders.contains(policy.order) { Toggle(lab("order"),isOn:$space.varyOrder) }
            if policy.mirostat == 0 && policy.grammar.isEmpty && policy.temperatureDelta == 0 && policy.adaptivePTarget < 0 {
                Toggle(lab("adaptive"),isOn:$space.varyAdaptive)
            }
            Toggle(String("DRY"),isOn:$space.varyDry)
        }
    }
    private func bounds(_ key:String,_ range:Binding<ClosedRange<Double>>,_ domain:ClosedRange<Double>) -> some View {
        LabeledContent(tuningLabel(key)) {
            HStack {
                TextField("≥",value:Binding(get:{range.wrappedValue.lowerBound},set:{
                    range.wrappedValue = min(range.wrappedValue.upperBound,max(domain.lowerBound,$0))...range.wrappedValue.upperBound
                }),format:.number)
                Text("–")
                TextField("≤",value:Binding(get:{range.wrappedValue.upperBound},set:{
                    range.wrappedValue = range.wrappedValue.lowerBound...max(range.wrappedValue.lowerBound,min(domain.upperBound,$0))
                }),format:.number)
            }.monospacedDigit().frame(maxWidth:168).keyboardType(.decimalPad)
        }
    }
}

private struct LabSampler: View {
    @Binding var draft: LabDraft
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var miro:Bool { draft.policy.mirostat != 0 }
    private var adaptiveP: Bool { draft.policy.adaptivePTarget >= 0 }
    private var constrained: Bool { !draft.policy.grammar.isEmpty }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(lab("order")).font(.face(.title3,.semibold))
                Spacer()
                Button(tuningLabel("reset")) {
                    let reset = LabDraft(RuntimeTuning())
                    draft.policy = reset.policy
                    draft.bias = reset.bias
                    draft.stops = reset.stops
                    draft.breakers = reset.breakers
                    draft.base.temperature = reset.base.temperature
                    draft.base.topK = reset.base.topK
                    draft.base.topP = reset.base.topP
                    draft.base.minP = reset.base.minP
                    draft.base.repetition = reset.base.repetition
                    draft.base.maxOutput = reset.base.maxOutput
                }
            }
            Text(draft.policy.order.map(\.rawValue).joined(separator:" → "))
                .font(.face(.subheadline,design:.monospaced)).foregroundStyle(.secondary)
            DisclosureGroup(lab("edit")) {
                ForEach(draft.policy.order,id:\.self) { stage in
                    HStack {
                        Text(verbatim:stage.rawValue).monospaced()
                        Spacer()
                        move(stage,-1)
                        move(stage,1)
                    }
                }
            }
            if (try? draft.tuning()) == nil {
                Label(lab("invalid"),icon:"exclamationmark.triangle").foregroundStyle(.orange).font(.footnote)
            }
        }
        Divider()
        VStack(alignment:.leading,spacing:15) {
            LabeledContent(String("Mirostat")) {
                Choice(String("Mirostat"),selection:$draft.policy.mirostat) {
                    Text(labCommon("Disabled")).tag(0)
                    Text(verbatim:"1.0").tag(1)
                    Text(verbatim:"2.0").tag(2)
                }
            }.disabled(constrained && !miro)
                .onChange(of:miro) { _,on in
                    draft.policy.order = on ? [.penalties,.dry,.temperature] : SamplingPolicy.orders[0]
                    if on {
                        draft.policy.sigma = 0
                        draft.policy.typicalP = 1
                        draft.policy.xtcProbability = 0
                        draft.policy.adaptivePTarget = -1
                        draft.policy.adaptive = false
                    }
                }
            number(tuningLabel("temperature"),$draft.base.temperature,0...2)
            if draft.base.temperature > 0 && !adaptiveP && !draft.policy.adaptive {
                number("ΔT",$draft.policy.temperatureDelta,0...max(0,min(draft.base.temperature,2-draft.base.temperature)))
                if draft.policy.temperatureDelta > 0 { number("ΔT · γ",$draft.policy.temperatureExponent,0.1...5) }
            }
            if draft.base.temperature == 0 {
                Label(lab("greedy"),icon:"info.circle").font(.footnote)
            } else if miro {
                number("Mirostat · τ",$draft.policy.tau,0.1...10)
                number("Mirostat · η",$draft.policy.eta,0.001...1)
            } else {
                probability
            }
        }
        DisclosureGroup(tuningLabel("repetition")) { penalties.padding(.vertical,12) }.disabled(draft.base.temperature == 0)
        DisclosureGroup(lab("constraints")) { constraints.padding(.vertical,12) }
    }

    private var probability: some View {
        Group {
            integer(tuningLabel("topK"),$draft.base.topK,1...200)
            number(tuningLabel("topP"),$draft.base.topP,0.01...1)
            number(tuningLabel("minP"),$draft.base.minP,0...1)
            number("Typical-P",$draft.policy.typicalP,0.01...1)
            number("Top-nσ",$draft.policy.sigma,0...10)
            number("XTC · P",$draft.policy.xtcProbability,0...1).disabled(constrained)
            if draft.policy.xtcProbability > 0 {
                number("XTC · θ",$draft.policy.xtcThreshold,0...0.5)
            }
            Toggle(lab("adaptive"),isOn:$draft.policy.adaptive)
                .disabled(!draft.policy.adaptive && (adaptiveP || constrained || draft.policy.temperatureDelta > 0))
            Toggle(String("Adaptive-P"),isOn:Binding(get:{adaptiveP},set:{ draft.policy.adaptivePTarget = $0 ? 0.5 : -1 }))
                .disabled(!adaptiveP && (draft.policy.adaptive || constrained || draft.policy.temperatureDelta > 0))
            if adaptiveP {
                number("Adaptive-P · P",$draft.policy.adaptivePTarget,0...1)
                number("Adaptive-P · λ",$draft.policy.adaptivePDecay,0...0.999)
            }
        }
    }

    private var penalties:some View {
        VStack(spacing:16) {
            number(tuningLabel("repetition"),$draft.base.repetition,1...2)
            number(lab("frequency"),$draft.policy.frequency,-2...2)
            number(lab("presence"),$draft.policy.presence,-2...2)
            integer(lab("window"),$draft.policy.repetitionWindow,0...8192)
            number("DRY · ×",$draft.policy.dryMultiplier,0...4)
            if draft.policy.dryMultiplier > 0 {
                number(lab("dryBase"),$draft.policy.dryBase,1...4)
                integer(lab("allow"),$draft.policy.dryAllowedLength,1...32)
                integer("DRY · "+lab("window"),$draft.policy.dryWindow,1...8192)
                code(lab("breakers"),$draft.breakers)
            }
        }
    }

    private var constraints:some View {
        VStack(alignment:.leading,spacing:16) {
            integer(tuningLabel("output"),$draft.base.maxOutput,32...8192)
            integer(lab("min"),$draft.policy.minimumTokens,0...draft.maximumMinimumTokens)
            number("EOS · Δ",$draft.policy.eosBias,-100...100)
            code(lab("bias"),$draft.bias)
            code(lab("stop"),$draft.stops)
            code("GBNF",$draft.policy.grammar)
        }
    }

    private func move(_ stage:SamplingStage,_ offset:Int) -> some View {
        let i = draft.policy.order.firstIndex(of:stage) ?? 0
        let j = i+offset
        return Button {
            guard draft.policy.order.indices.contains(i), draft.policy.order.indices.contains(j) else { return }
            withAnimation(reduced ? nil : .snappy(duration:0.25)) { draft.policy.order.swapAt(i,j) }
            TouchFeedback.shared.play(.detent)
        } label: { Image(icon:offset == -1 ? "arrow.up" : "arrow.down").frame(width:44,height:44) }
            .accessibilityIdentifier("tuning.move." + stage.rawValue + (offset == -1 ? ".up" : ".down"))
            .disabled(!draft.policy.order.indices.contains(j))
    }

    private func number(_ title:String,_ binding:Binding<Double>,_ limits:ClosedRange<Double>) -> some View {
        LabeledContent {
            TextField(title,value:Binding(get:{binding.wrappedValue},set:{
                if $0.isFinite { binding.wrappedValue = max(limits.lowerBound,min(limits.upperBound,$0)) }
            }),format:.number.precision(.fractionLength(0...6)))
                .keyboardType(.numbersAndPunctuation).frame(width:94).multilineTextAlignment(.trailing).monospacedDigit()
        } label: {
            Text(verbatim:title)
            Text(labNumber(limits.lowerBound)+" … "+labNumber(limits.upperBound)).font(.caption)
        }
    }

    private func integer(_ title:String,_ binding:Binding<Int>,_ limits:ClosedRange<Int>) -> some View {
        LabeledContent {
            TextField(title,value:Binding(get:{binding.wrappedValue},set:{
                binding.wrappedValue = max(limits.lowerBound,min(limits.upperBound,$0))
            }),format:.number.grouping(.never))
                .keyboardType(.numberPad).frame(width:94).multilineTextAlignment(.trailing).monospacedDigit()
        } label: {
            Text(verbatim:title)
            Text("\(limits.lowerBound) … \(limits.upperBound)").font(.caption)
        }
    }

    private func code(_ label:String,_ value:Binding<String>) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(verbatim:label).font(.face(.subheadline,.medium))
            TextField(label,text:value,axis:.vertical)
                .textFieldStyle(.roundedBorder).textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(.face(.callout,design:.monospaced)).lineLimit(1...6)
        }
    }
}

