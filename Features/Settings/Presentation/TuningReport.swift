import SwiftUI
import Charts

struct LabReport:View {
    let experiment:TuningExperiment
    @Binding var candidate:Int
    let live:Bool
    let vote:(TuningVote)->Void
    let fork:(RuntimeTuning)->Void
    @State private var split = TuningSplit.search
    @State private var selected:Int?
    @State private var detail = 0
    @State private var reviewer = 1
    @State private var comparing = false

    private var records:[TuningRecord] { experiment.records.filter { $0.example.split == split } }
    private var trials:[TuningRecord] { records.filter { $0.candidate == candidate } }
    private var candidates:[Int] { Set(records.map(\.candidate)).sorted() }
    private var comparisons:Int { max(1,experiment.search.budget) }

    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            LabeledContent(lab("cases")) {
                Choice(lab("cases"),selection:$split) {
                    ForEach(TuningSplit.allCases,id:\.self) { split in
                        let count = experiment.records.filter { $0.example.split == split }.count
                        if count > 0 { Text(lab(split.rawValue)+", "+String(count)).tag(split) }
                    }
                }
            }
            .onChange(of:split) { _,_ in if !candidates.contains(candidate) { candidate = candidates.first ?? 0 } }
            .onChange(of:candidate) { _,_ in selected = nil }
            if !live && !experiment.task.objective, candidates.count > 1 {
                blind
            }
            if experiment.task.objective || reviewed {
                scores
                if !live && experiment.task.objective {
                    LabDistribution(records:records,search:split == .search)
                }
                if !live,experiment.candidates.indices.contains(candidate) {
                    Button(labCommon("Compare"),icon:"rectangle.split.2x1") { comparing = true }
                        .sheet(isPresented:$comparing) {
                            LabComparison(source:experiment, arm:candidate, split:split)
                        }
                }
                if let tuning = trials.first?.tuning {
                    Text(labSignature(tuning)).monospacedDigit().font(.face(.callout,.medium))
                    Text((tuning.sampling ?? SamplingPolicy()).order.map(\.rawValue).joined(separator:" → "))
                        .font(.face(.caption,design:.monospaced)).foregroundStyle(.secondary)
                    if !live {
                        Button(lab("fork"),icon:"arrow.branch") {
                            if experiment.candidates.indices.contains(candidate) { fork(experiment.candidates[candidate]) }
                        }
                    }
                }
                if !live {
                    if let result = TuningAnalysis.compare(records,candidate:candidate,split:split,comparisons:comparisons) {
                        stats(result)
                    }
                    if split == .search && experiment.task.objective {
                        DisclosureGroup(lab("sensitivity")) {
                            LabEffects(records:records)
                        }
                    }
                }
                if !trials.isEmpty {
                    Divider()
                    measurements(trials)
                }
            }
        }
    }

    private var reviewed: Bool {
        let votes = Set(experiment.votes.filter { $0.reviewer == String(reviewer) }.map(\.id))
        return !live && candidates.count > 1 && records.allSatisfy { $0.candidate == 0 || votes.contains($0.id) }
    }

    private var blind: some View {
        let reviewerID = String(reviewer)
        let votes = Set(experiment.votes.filter { $0.reviewer == reviewerID }.map(\.id))
        let pool = candidates.filter { $0 > 0 }.flatMap { index in
            TuningAnalysis.blind(records,candidate:index,reviewer:reviewerID,salt:experiment.salt)
        }.sorted { $0.id.uuidString < $1.id.uuidString }
        return DisclosureGroup(lab("blind")+" · "+String(pool.filter{!votes.contains($0.id)}.count)) {
            VStack(alignment:.leading,spacing:12) {
                Stepper(lab("reviewer")+" · "+reviewerID,value:$reviewer,in:1...50)
                if let pair = pool.first(where:{ !votes.contains($0.id) }) {
                    Text(experiment.task.rubric.keys.sorted().map { $0+" × "+String(experiment.task.rubric[$0] ?? 0) }.joined(separator:" · ")).font(.caption)
                    Text(([pair.instruction]+pair.history+[pair.prompt]).joined(separator:"\n")).font(.callout).foregroundStyle(.secondary)
                    Text("A").font(.headline)
                    Text(verbatim:pair.left)
                    Text("B").font(.headline)
                    Text(verbatim:pair.right)
                    HStack {
                        Button("A") { vote(pair.vote(.left)) }
                        Button(lab("tie")) { vote(pair.vote(.tie)) }
                        Button("B") { vote(pair.vote(.right)) }
                    }.buttonStyle(.glass).controlSize(.large).id(pair.id)
                }
                if reviewed, let result = TuningAnalysis.compare(experiment.votes.filter { v in pool.contains(where:{ $0.id == v.id }) },candidate:candidate,comparisons:comparisons) {
                    stats(result)
                }
            }.padding(.vertical,10)
        }
    }

    private func stats(_ stats:TuningComparison) -> some View {
        VStack(alignment:.leading,spacing:9) {
            Text("Δ · #\(candidate) − #0").font(.headline)
            Chart {
                RuleMark(x:.value("Δ",0)).foregroundStyle(.secondary)
                RuleMark(xStart:.value("CI",stats.lower),xEnd:.value("CI",stats.upper),y:.value("Δ",0)).foregroundStyle(Color.hubAccent)
                PointMark(x:.value("Δ",stats.mean),y:.value("Δ",0))
            }.frame(height:62).chartYAxis(.hidden)
            LabeledContent("Δ · CI",value:"\(labNumber(stats.mean)) [\(labNumber(stats.lower)), \(labNumber(stats.upper))]")
            LabeledContent("W / T / L",value:"\(stats.wins) / \(stats.ties) / \(stats.losses)")
            LabeledContent("n · p adj.",value:"\(stats.cases) · \(labNumber(stats.adjustedP))")
            LabeledContent("P50 · σ",value:labNumber(stats.median)+" · "+(stats.standardDeviation.map(labNumber) ?? "—"))
            if let effect = stats.effectSize { LabeledContent("d",value:labNumber(effect)) }
            if let variance = stats.seedVariance { LabeledContent("σ² · "+tuningLabel("seed"),value:labNumber(variance)) }
        }.font(.subheadline.monospacedDigit())
    }

    private struct Row:Identifiable {
        let id:Int
        let score:Double?
        let latency:Double
        let count:Int
    }

    private var scores:some View {
        let grouped = Dictionary(grouping:records,by:\.candidate)
        let rows = grouped.map { key,values in
            let scores = values.compactMap { r in r.score.value.map { r.score.rejected ? 0.0 : $0 } }
            let latency = values.reduce(0.0) { $0 + $1.run.seconds } / Double(values.count)
            return Row(id:key,score:TuningAnalysis.summary(scores)?.mean,latency:latency,count:values.count)
        }.sorted { a,b in
            if a.score != b.score { return (a.score ?? -1) > (b.score ?? -1) }
            return a.id < b.id
        }
        let frontier = !live && split == .search ? TuningAnalysis.frontier(records) : []
        return VStack(alignment:.leading,spacing:8) {
            if rows.contains(where:{$0.score != nil}) {
                Chart(rows) { row in
                    if let score = row.score {
                        PointMark(x:.value("TTFT",row.latency),y:.value(lab("quality"),score))
                            .symbolSize(row.id == candidate ? 100 : 36)
                            .foregroundStyle(frontier.contains(row.id) ? Color.hubAccent : Color.secondary)
                    }
                }.chartXSelection(value:$latency).chartXAxisLabel("TTFT · s").chartYAxisLabel(lab("quality"))
                    .frame(height:162)
                    .onChange(of:latency) { _,x in
                        if let x, let nearest = rows.min(by:{ abs($0.latency-x) < abs($1.latency-x) }) { candidate = nearest.id }
                    }
            }
            HStack {
                Text(lab("candidates"))
                Spacer()
                Text(lab("quality")+" · TTFT")
            }.font(.caption).foregroundStyle(.secondary)
            ForEach(rows) { row in
                Button {
                    candidate = row.id
                    TouchFeedback.shared.play(.detent)
                } label: {
                    HStack {
                        Image(icon:candidate == row.id ? "checkmark.circle.fill" : "circle")
                        Text("#\(row.id) · n \(row.count)")
                        if frontier.contains(row.id) { Text("Pareto").font(.face(.caption,.semibold)).foregroundStyle(Color.hubAccent) }
                        Spacer()
                        Text((row.score.map(labNumber) ?? "—")+" · "+labNumber(row.latency)+" s")
                    }.frame(minHeight:44).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.monospacedDigit()
    }
    @State private var latency:Double?

    @ViewBuilder private func measurements(_ runs:[TuningRecord]) -> some View {
        let i = min(runs.count-1,max(0,(selected ?? runs.count)-1))
        let row = runs[i]
        VStack(alignment:.leading,spacing:10) {
            Choice(labCommon("History"),selection:$detail) {
                Text("TTFT").tag(0)
                if runs.contains(where:{ $0.run.peakBytes != nil }) { Text(labCommon("common.lab.peak")).tag(1) }
                if experiment.task.objective { Text(lab("quality")).tag(2) }
            }
            Chart(Array(runs.enumerated()),id:\.element.id) { index,record in
                if let y = metric(record) {
                    PointMark(x:.value("n",index+1),y:.value("y",y)).symbolSize(index == i ? 80 : 24)
                }
            }.chartXSelection(value:$selected).frame(height:150)
            Stepper("#\(i+1) · "+(metric(row).map(labNumber) ?? "—")+(detail == 1 ? " MB" : detail == 0 ? " s" : ""),value:Binding(get:{i+1},set:{selected = $0}),in:1...runs.count)
            Text(row.example.id+" · "+tuningLabel("seed")+" "+String(row.seed)).font(.face(.caption,design:.monospaced))
            Text(([row.example.instruction]+row.example.history+[row.example.prompt]).joined(separator:"\n")).font(.callout).foregroundStyle(.secondary)
            Text(verbatim:row.output).textSelection(.enabled)
            if row.score.rejected { Label(lab("rejected"),icon:"xmark.circle") }
            if let expected = row.example.expected {
                LabeledContent(lab("expected"),value:expected)
            }
            if let effective = row.run.tuning {
                DisclosureGroup(tuningLabel("effective")) {
                    LabeledContent(tuningLabel("context"),value:String(row.run.context))
                    LabeledContent(tuningLabel("threads"),value:String(effective.threads))
                    LabeledContent(tuningLabel("batch"),value:String(effective.batch))
                    LabeledContent(tuningLabel("gpu"),value:String(effective.gpuLayers))
                    LabeledContent(tuningLabel("output"),value:String(effective.maxOutput))
                    LabeledContent(tuningLabel("sampling"),value:labSignature(effective))
                    LabeledContent(tuningLabel("repetition"),value:labNumber(effective.repetition))
                }.font(.subheadline.monospacedDigit())
            }
            if let first = row.run.firstVisibleSeconds { LabeledContent(lab("visible"),value:labNumber(first)+" s") }
            if let speed = row.run.speed { LabeledContent(labCommon("common.lab.generation"),value:labNumber(speed)+" "+labCommon("common.lab.rate")) }
            if let intervals = row.run.interTokenSeconds, let summary = TuningAnalysis.summary(intervals) {
                LabeledContent("P50 / P95 / P99 · ms",value:[summary.median,summary.p95,summary.p99].map { labNumber($0*1000) }.joined(separator:" / "))
            }
            if let trace = row.run.trace, !trace.isEmpty {
                LabTrace(trace:trace).id(row.id)
            }
        }
    }
    private func metric(_ row:TuningRecord) -> Double? {
        switch detail {
        case 1: row.run.peakBytes.map { Double($0)/1e6 }
        case 2: row.score.value.map { row.score.rejected ? 0 : $0 }
        default: row.run.seconds
        }
    }
}

private struct LabEffects:View {
    let records:[TuningRecord]
    @State private var temperature:Double?
    @State private var minP:Double?
    var body:some View {
        let surface = TuningAnalysis.surface(records)
        let effects = TuningAnalysis.sensitivity(records) + TuningAnalysis.interactions(records)
        VStack(alignment:.leading,spacing:8) {
            if !surface.isEmpty {
                Chart(surface.indices,id:\.self) { i in
                    let point = surface[i]
                    RectangleMark(x:.value("T",point.temperature),y:.value("Min-P",point.minP),width:14,height:14)
                        .foregroundStyle(by:.value(lab("quality"),point.mean))
                }.frame(height:160).chartXAxisLabel("T").chartYAxisLabel("Min-P")
                    .chartXSelection(value:$temperature).chartYSelection(value:$minP)
                if let temperature, let minP, let cell = surface.min(by:{
                    abs($0.temperature-temperature) + abs($0.minP-minP) < abs($1.temperature-temperature) + abs($1.minP-minP)
                }) {
                    Text("T \(labNumber(cell.temperature)) · Min-P \(labNumber(cell.minP)) · μ \(labNumber(cell.mean)) · n \(cell.count)")
                }
            }
            if effects.isEmpty { Text(lab("noMatch")).foregroundStyle(.secondary) }
            else {
                Chart(effects.indices,id:\.self) { i in
                    BarMark(x:.value("Δ",effects[i].delta),y:.value(lab("sensitivity"),effects[i].name))
                }.frame(height:max(90,CGFloat(effects.count)*30))
            }
            ForEach(effects.indices,id:\.self) { i in
                LabeledContent(effects[i].name,value:"Δ \(labNumber(effects[i].delta)) · n \(effects[i].pairs)")
            }
        }.font(.footnote.monospacedDigit())
    }
}

private struct LabTrace: View {
    let trace:[SamplingTrace]
    @State private var index:Int?
    @State private var stage = ""
    var body:some View {
        let stages = Set(trace.map(\.stage)).sorted()
        let chosen = Binding(get:{stage.isEmpty ? trace[0].stage : stage},set:{stage = $0})
        let values = trace.filter { $0.stage == chosen.wrappedValue }
        DisclosureGroup(lab("trace")) {
            Choice(lab("order"),selection:chosen,named:true) {
                ForEach(stages,id:\.self) { Text(verbatim:$0).tag($0) }
            }
            Chart(values,id:\.tokenIndex) { point in
                LineMark(x:.value("i",point.tokenIndex),y:.value("H",point.entropy))
            }.frame(height:160).chartXSelection(value:$index).chartYAxisLabel("H · nat")
            if let point = values.first(where:{ $0.tokenIndex == index }) ?? values.first {
                Text("#\(point.tokenIndex) · H \(labNumber(point.entropy)) · n \(point.count) · Σp \(labNumber(point.retainedMass))")
                Text("T \(labNumber(point.temperature)) · H/Hₘₐₓ \(labNumber(point.normalizedEntropy)) · exp(H) \(labNumber(point.effectiveCandidates))")
                Text("p₁ \(labNumber(point.topProbability)) · p₁ − p₂ \(labNumber(point.margin))")
                if let p = point.logProbability { Text("log p \(labNumber(p))") }
                ForEach(point.top,id:\.id) { token in
                    LabeledContent("#"+String(token.id),value:labNumber(token.probability))
                }
            }
        }.font(.callout.monospacedDigit())
    }
}

private struct LabComparison:View {
    let source:TuningExperiment
    let arm:Int
    let split:TuningSplit
    @Environment(\.dismiss) private var dismiss
    @State private var other:TuningExperiment?
    @State private var reference = 0
    @State private var index = 0
    @State private var selected:UUID?
    @State private var options:[Option] = []
    @State private var failed = false
    private struct Option:Identifiable {
        let model:LocalModel
        let id:UUID
    }
    private struct Pair {
        let a,b:TuningRecord
    }
    private var target:TuningExperiment { other ?? source }
    private var pairs:[Pair] {
        guard target.dataset == source.dataset, target.evaluator == source.evaluator,
              target.task == source.task, target.runtime == source.runtime, target.device == source.device,
              target.trace == source.trace else { return [] }
        let lhs = source.records.filter { $0.candidate == arm && $0.example.split == split }
        let rhs = target.records.filter { $0.candidate == reference && $0.example.split == split }
        return lhs.compactMap { a in
            guard let b = rhs.first(where:{ b in
                b.example.id == a.example.id && b.seed == a.seed && b.example.history == a.example.history &&
                b.example.instruction == a.example.instruction && b.example.prompt == a.example.prompt &&
                b.run.engine == a.run.engine
            }) else { return nil }
            return Pair(a:a,b:b)
        }
    }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Text("A · "+title(source,arm)).font(.headline)
                    HStack(spacing:9) { Text("B · "+title(target,reference)); ChoiceMark(count:options.count,at:options.firstIndex { $0.id == selected }) }.frame(minHeight:44).unfolds("B",selection:$selected) {
                        ForEach(options) { option in Text(hubName(option.model.repo).0+" · "+option.model.quant+" · "+String(option.id.uuidString.prefix(8))).tag(Optional(option.id)) }
                    }
                    Choice(lab("candidates"),selection:$reference,named:true) {
                        ForEach(target.candidates.indices,id:\.self) { i in
                            Text("#\(i) · "+labSignature(target.candidates[i])).tag(i)
                        }
                    }.onChange(of:reference) { _,_ in index = 0 }
                    if failed {
                        Text(lab("failed"))
                    } else if selected != nil && target.id != selected {
                        ProgressView()
                    } else if target.candidates.indices.contains(reference) {
                        differences
                        let matched = pairs
                        if matched.indices.contains(index) {
                            let pair = matched[index]
                            Stepper("\(index+1) / \(matched.count)",value:$index,in:0...(matched.count-1))
                            Text(verbatim:pair.a.example.id+" · "+tuningLabel("seed")+" "+String(pair.a.seed)).font(.face(.caption,design:.monospaced))
                            Text(verbatim:pair.a.example.prompt).foregroundStyle(.secondary)
                            result("A",pair.a)
                            result("B",pair.b)
                        } else { Text(lab("noMatch")) }
                    }
                }.padding().frame(maxWidth:680,alignment:.leading)
            }
            .navigationTitle(labCommon("Compare")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.confirmationAction) { Button(labCommon("Done")) { dismiss() } }
            }
            .task {
                let models = LocalModel.installed.filter { !$0.adapter }
                options = await Task.detached(priority:.utility) {
                    models.flatMap { m in TuningRegistry.history(m).map { Option(model:m,id:$0) } }
                }.value
                if arm == 0 && source.candidates.count > 1 { reference = 1 }
            }
            .task(id:selected) {
                guard let option = options.first(where:{ $0.id == selected }) else { return }
                failed = false
                let data = await Task.detached(priority:.userInitiated) {
                    try? TuningRegistry.load(option.id,model:option.model)
                }.value
                guard !Task.isCancelled else { return }
                index = 0
                reference = 0
                other = data
                failed = data == nil
            }
        }
    }
    private func title(_ e:TuningExperiment,_ i:Int) -> String {
        hubName(e.model.repo).0+" · "+e.model.quant+" · "+String(e.id.uuidString.prefix(8))+" · #"+String(i)
    }
    private func result(_ label:String,_ record:TuningRecord) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(verbatim:label).font(.headline)
            Text(verbatim:record.output).textSelection(.enabled)
            Text(verbatim:lab("quality")+" "+(record.score.value.map(labNumber) ?? "—")+" · TTFT "+labNumber(record.run.seconds)+" s")
                .font(.caption.monospacedDigit())
            if record.score.rejected { Text(lab("rejected")).foregroundStyle(.secondary) }
        }
    }
    private func flattened(_ value:RuntimeTuning) -> [String:String] {
        var normalized = value
        normalized.sampling = normalized.sampling ?? SamplingPolicy()
        guard let data = try? JSONEncoder().encode(normalized),
              var fields = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { return [:] }
        if let policy = fields.removeValue(forKey:"sampling") as? [String:Any] {
            fields.merge(policy) { a,_ in a }
        }
        return fields.mapValues { item in
            guard let data = try? JSONSerialization.data(withJSONObject:item,options:[.sortedKeys,.fragmentsAllowed]) else { return "—" }
            return String(decoding:data,as:UTF8.self)
        }
    }
    private var differences:some View {
        let a = flattened(source.candidates[arm])
        let b = flattened(target.candidates[reference])
        let keys = Set(a.keys).union(b.keys).filter { a[$0] != b[$0] }.sorted()
        return DisclosureGroup(lab("differences")+" · "+String(keys.count)) {
            ForEach(keys,id:\.self) { key in
                VStack(alignment:.leading,spacing:4) {
                    Text(verbatim:key).font(.face(.callout,.medium))
                    Text("A · "+(a[key] ?? "—"))
                    Text("B · "+(b[key] ?? "—"))
                }.font(.face(.footnote,design:.monospaced)).frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,4)
            }
        }
    }
}

/// Compare means only when every candidate covers the full set of baseline cases.
private struct LabDistribution:View {
    let records:[TuningRecord]
    let search:Bool
    @State private var selected:Int?
    @State private var score:Double?
    private struct Point:Identifiable {
        let id:Int
        let value:Double
        let best:Double
    }
    private var points:[Point] {
        let groups = Dictionary(grouping:records,by:\.candidate)
        guard let baseline = groups[0], !baseline.isEmpty else { return [] }
        let keys = Set(baseline.map { $0.example.id+"#"+String($0.seed) })
        var result = [Point]()
        for i in groups.keys.sorted() {
            guard let rows = groups[i], rows.count == keys.count,
                  Set(rows.map { $0.example.id+"#"+String($0.seed) }) == keys else { continue }
            let scores = rows.compactMap { trial in trial.score.value.map { trial.score.rejected ? 0.0 : $0 } }
            guard scores.count == rows.count, let mean = TuningAnalysis.summary(scores)?.mean else { continue }
            result.append(Point(id:i,value:mean,best:max(result.last?.best ?? mean,mean)))
        }
        return result
    }
    var body:some View {
        let data = points
        if data.count > 1 {
            DisclosureGroup(lab("distribution")+" · n "+String(data.count)) {
                VStack(alignment:.leading,spacing:12) {
                    let bins = Dictionary(grouping:data) { min(9,max(0,Int(($0.value*10).rounded(.down)))) }
                    Chart(0..<10,id:\.self) { bucket in
                        BarMark(x:.value(lab("quality"),Double(bucket)/10+0.05),
                                y:.value("n",bins[bucket]?.count ?? 0))
                    }.chartXScale(domain:0...1).chartXSelection(value:$score).frame(height:128)
                    if let score {
                        let i = min(9,max(0,Int((score*10).rounded(.down))))
                        let labels = (bins[i] ?? []).map { "#"+String($0.id)+" · "+labNumber($0.value) }
                        Text(labels.isEmpty ? "n = 0" : labels.joined(separator:"   "))
                    }
                    if search {
                        Text(lab("best")).font(.headline)
                        Chart(data) { point in
                            LineMark(x:.value("#",point.id),y:.value(lab("best"),point.best))
                                .interpolationMethod(.stepEnd)
                            PointMark(x:.value("#",point.id),y:.value(lab("quality"),point.value))
                                .foregroundStyle(.secondary)
                        }.chartXSelection(value:$selected).frame(height:136)
                        if let point = data.min(by:{abs($0.id-(selected ?? 0)) < abs($1.id-(selected ?? 0))}), selected != nil {
                            Text("#\(point.id) · \(labNumber(point.value)) · max \(labNumber(point.best))")
                        }
                    }
                }.font(.footnote.monospacedDigit()).padding(.vertical,8)
            }
        }
    }
}
