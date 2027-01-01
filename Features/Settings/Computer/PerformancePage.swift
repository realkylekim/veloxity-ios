import SwiftUI

private func say(_ key:String,_ values:CVarArg...) -> String { values.isEmpty ? L10n.string(key,table:.computer) : L10n.filled(key,table:.computer,values) }

/// What the Linux on this device costs. It is measured once a second while this page can be seen, and never otherwise.
@MainActor private final class Pulse:ObservableObject {
    @Published private(set) var now:RuntimeReading?
    @Published private(set) var trace:[Double] = []
    @Published private(set) var pictures = 0.0
    /// Read together with `now`, which tells the page about all of them.
    private(set) var chip = 0.0, reads = 0.0, writes = 0.0
    func run() async {
        var before = await Self.read(), drawn = RuntimeKeeper.shared.drawn?()
        now = before
        while !Task.isCancelled {
            try? await Task.sleep(for:.seconds(1))
            guard !Task.isCancelled else { return }
            let next = await Self.read(), later = RuntimeKeeper.shared.drawn?(), time = max(0.001,next.at.timeIntervalSince(before.at))
            pictures = Double((later?.pictures ?? 0) - (drawn?.pictures ?? 0)) / time; chip = ((later?.chip ?? 0) - (drawn?.chip ?? 0)) / time
            reads = Double(next.figures.readBytes &- before.figures.readBytes) / time; writes = Double(next.figures.writtenBytes &- before.figures.writtenBytes) / time
            trace = Array((trace + [next.linux]).suffix(60)); now = next; before = next; drawn = later
        }
    }
    @concurrent private static func read() async -> RuntimeReading { RuntimeMeter.read() }
}

struct PerformancePage:View {
    @State private var plan = RuntimePlan.load()
    @StateObject private var pulse = Pulse()
    @ObservedObject private var agent = ComputerAgent.shared
    var body:some View {
        VStack(alignment:.leading,spacing:22) {
            modes
            if plan.mode == .custom { custom }
            if let now = pulse.now, now.figures.programs > 0 || agent.sessions.contains(where:{ $0.link is LinuxLink }) { memory(now); processor(now); work(now); starts } else {
                Text(say("The figures appear here while the Linux on this device is running.")).font(.face(.body)).foregroundStyle(SheetKit.soft).padding(.horizontal,18)
            }
            ways
        }
        .task { await pulse.run() }
        .onChange(of:plan) { _,next in RuntimeKeeper.shared.choose(next); agent.repace() }
    }

    // MARK: How much it may take

    private func name(_ mode:RuntimePlan.Mode) -> String { switch mode { case .automatic: say("Automatic"); case .balanced: say("Balanced"); case .performance: say("Performance"); case .efficiency: say("Efficiency"); case .custom: say("Custom") } }
    private func about(_ mode:RuntimePlan.Mode) -> String {
        switch mode {
        case .automatic: say("Fast while you watch or a Dot works, sparing in between. Makes room for local models and web pages, and slows down before the device gets hot.")
        case .balanced: say("60 pictures a second, and a good part of the memory.")
        case .performance: say("As fast as it goes, with as much memory as fits. The device gets warmer and the battery lasts shorter.")
        case .efficiency: say("Takes its time, with 30 pictures a second and little memory.")
        case .custom: say("Your own limits.")
        }
    }
    private var modes:some View {
        Slab(note:about(plan.mode)) {
            PlateRow(title:say("Mode")) { Choice(say("Mode"),selection:$plan.mode) { ForEach(RuntimePlan.Mode.allCases,id:\.self) { Text(name($0)).tag($0) } } }
        }
    }
    private var custom:some View {
        Slab {
            PlateRow(title:say("Pictures a second")) { Choice(say("Pictures a second"),selection:$plan.frames) { ForEach([15,30,60,90,120],id:\.self) { Text(L10n.number($0)).tag($0) } } }
            PlateLine(inset:18)
            PlateRow(title:say("Memory for programs")) { Choice(say("Memory for programs"),selection:$plan.memory) { Text(say("What fits")).tag(0); ForEach([512,1024,2048,4096],id:\.self) { Text(size(UInt64($0) << 20)).tag($0) } } }
            PlateLine(inset:18)
            PlateRow(title:say("Rest when unused for")) { Choice(say("Rest when unused for"),selection:$plan.still) { ForEach([20,60,300,600],id:\.self) { Text(Duration.seconds($0).formatted(.units(allowed:[.minutes,.seconds],width:.abbreviated))).tag($0) } } }
            PlateLine(inset:18)
            PlateRow(title:say("Use the fast cores")) { Toggle("",isOn:$plan.fast).labelsHidden().accessibilityLabel(say("Use the fast cores")) }
        }
    }

    // MARK: What it costs

    private func size(_ bytes:UInt64) -> String { FileTools.size(Int64(clamping:bytes)) }
    private func figure(_ title:String,_ value:String,_ detail:String = "") -> some View {
        PlateRow(title:title,detail:detail) { Text(value).font(.face(.body)).monospacedDigit().foregroundStyle(SheetKit.soft).contentTransition(.numericText()) }
    }
    /// Who holds the memory this app may have: one ribbon, from the first byte to the limit iOS set.
    private func memory(_ now:RuntimeReading) -> some View {
        let linux = min(now.figures.usedBytes,now.held), rest = now.held - linux, free = now.ceiling > now.held ? now.ceiling - now.held : 0
        return Slab(note:say("The end of the bar is what this device lets the app have at this moment.")) {
            VStack(alignment:.leading,spacing:14) {
                Ribbon(parts:[(Double(linux),SheetKit.tint),(Double(rest),SheetKit.ink.opacity(0.42)),(Double(free),SheetKit.ink.opacity(0.09))])
                ViewThatFits(in:.horizontal) {
                    HStack(alignment:.top,spacing:18) { legend(linux,rest,free) }
                    VStack(alignment:.leading,spacing:8) { legend(linux,rest,free) }
                }
            }.padding(18)
            PlateLine(inset:18)
            figure(say("Used by programs"),size(now.figures.usedBytes),now.figures.limitBytes > 0 ? say("%@ at most",size(now.figures.limitBytes)) : "")
            PlateLine(inset:18)
            figure(say("Asked for by programs"),size(now.figures.virtualBytes))
            PlateLine(inset:18)
            figure(say("Compressed by the system"),size(now.squeezed))
        }
    }
    @ViewBuilder private func legend(_ linux:UInt64,_ rest:UInt64,_ free:UInt64) -> some View {
        key(say("Linux"),size(linux),SheetKit.tint); key(say("Rest of the app"),size(rest),SheetKit.ink.opacity(0.42)); key(say("Free"),size(free),SheetKit.ink.opacity(0.14))
    }
    private func key(_ title:String,_ value:String,_ colour:Color) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:8) {
            Circle().fill(colour).frame(width:8,height:8)
            VStack(alignment:.leading,spacing:1) { Text(value).font(.face(.callout,.medium)).monospacedDigit(); Text(title).font(.face(.footnote)).foregroundStyle(SheetKit.soft) }
        }.accessibilityElement(children:.combine)
    }
    private func processor(_ now:RuntimeReading) -> some View {
        Slab {
            VStack(alignment:.leading,spacing:12) {
                HStack(alignment:.firstTextBaseline) {
                    Text(say("Processor")).font(.face(.body)); Spacer()
                    Text(say("%@ cores",now.linux.formatted(.number.precision(.fractionLength(2))))).font(.face(.body)).monospacedDigit().foregroundStyle(SheetKit.soft)
                }
                Trace(values:pulse.trace).frame(height:56).accessibilityHidden(true)
            }.padding(18)
            PlateLine(inset:18)
            figure(say("Heat"),[say("Normal"),say("A little warm"),say("Hot"),say("Too hot")][min(3,now.heat.rawValue)])
        }
    }
    private func work(_ now:RuntimeReading) -> some View {
        Slab(note:say("The graphics chip puts the windows on the screen. Programs in Linux draw with the processor.")) {
            figure(say("Pictures a second"),L10n.number(Int(pulse.pictures.rounded())))
            PlateLine(inset:18)
            figure(say("Graphics chip"),pulse.chip.formatted(.percent.precision(.fractionLength(1))))
            PlateLine(inset:18)
            figure(say("Files read"),say("%@ a second",size(UInt64(max(0,pulse.reads)))))
            PlateLine(inset:18)
            figure(say("Files written"),say("%@ a second",size(UInt64(max(0,pulse.writes)))))
            if let hits = now.figures.hits { PlateLine(inset:18); figure(say("Code found ready"),hits.formatted(.percent.precision(.fractionLength(1))),say("Of the searches that left the fastest path")) }
        }
    }
    @ViewBuilder private var starts:some View {
        let all = agent.sessions.filter { $0.link is LinuxLink }.flatMap { RuntimeKeeper.shared.starts($0.id) }
        if !all.isEmpty {
            Slab {
                ForEach(Array(all.enumerated()),id:\.offset) { at,one in
                    if at > 0 { PlateLine(inset:18) }
                    figure([.cold:say("First start"),.warm:say("Start"),.resumed:say("Woken up"),.desktop:say("Desktop")][one.kind] ?? "",Duration.seconds(one.seconds).formatted(.units(allowed:[.seconds,.milliseconds],width:.abbreviated)))
                }
            }
        }
    }

    // MARK: How programs are run

    private func title(_ kind:RuntimeBackend.Kind) -> String { switch kind { case .interpreted: say("Interpreter"); case .remote: say("Another computer"); case .virtualized: say("Virtual machine"); case .translated: say("Translation while running"); case .emulated: say("A whole imitated computer") } }
    private func about(_ one:RuntimeBackend) -> String {
        switch one.barrier {
        case .hypervisor: say("iOS and iPadOS do not let apps use the hardware for this.")
        case .code: say("iOS and iPadOS do not let apps make new machine code.")
        case .slower: say("Possible, but slower than the interpreter for every program.")
        case nil: one.kind == .remote ? say("Its own processor runs the programs. Best for heavy work.") : say("Runs on this device. Programs for %@.",one.machines.joined(separator:", "))
        }
    }
    private var ways:some View {
        VStack(alignment:.leading,spacing:8) {
            Text(say("How programs are run")).font(.face(.subheadline)).foregroundStyle(SheetKit.soft).padding(.leading,18).accessibilityAddTraits(.isHeader)
            Slab {
                ForEach(RuntimeBackend.all) { one in
                    if one.id != RuntimeBackend.all.first?.id { PlateLine(inset:18) }
                    PlateRow(title:title(one.kind),detail:about(one)) { if one.open { Mark(name:"checkmark",size:16).foregroundStyle(SheetKit.tint) } }.opacity(one.open ? 1 : 0.62)
                }
            }
        }
    }
}

/// Parts of one whole, side by side. They glide to a new share, and a part that is there never gets too thin to see.
private struct Ribbon:View {
    let parts:[(share:Double,colour:Color)]
    @Environment(\.accessibilityReduceMotion) private var still
    var body:some View {
        GeometryReader { room in
            let all = max(1,parts.reduce(0) { $0 + $1.share }), gap:CGFloat = 3, wide = room.size.width - gap * CGFloat(parts.count - 1)
            HStack(spacing:gap) { ForEach(parts.indices,id:\.self) { at in parts[at].colour.frame(width:max(4,wide * parts[at].share / all)) } }
                .frame(width:room.size.width,alignment:.leading).clipShape(RoundedRectangle(cornerRadius:7,style:.continuous))
                .animation(still ? nil : .smooth(duration:0.5),value:parts.map(\.share))
        }.frame(height:26).accessibilityHidden(true)
    }
}
/// The last minute. The top is the highest value seen, and at least one core.
private struct Trace:View {
    let values:[Double]
    var body:some View {
        Canvas { room,size in
            guard values.count > 1 else { return }
            let top = max(1,values.max() ?? 1), step = size.width / 59, from = size.width - step * CGFloat(values.count - 1)
            var path = Path()
            for (at,value) in values.enumerated() { let point = CGPoint(x:from + step * CGFloat(at),y:size.height - 1 - (size.height - 3) * value / top); if at == 0 { path.move(to:point) } else { path.addLine(to:point) } }
            var under = path; under.addLine(to:CGPoint(x:size.width,y:size.height)); under.addLine(to:CGPoint(x:from,y:size.height)); under.closeSubpath()
            room.fill(under,with:.linearGradient(Gradient(colors:[SheetKit.tint.opacity(0.22),SheetKit.tint.opacity(0)]),startPoint:.zero,endPoint:CGPoint(x:0,y:size.height)))
            room.stroke(path,with:.color(SheetKit.tint),style:StrokeStyle(lineWidth:2,lineCap:.round,lineJoin:.round))
        }
    }
}
