import SwiftUI

enum StudioCommand {
    case download, pause, cancel, verify, run, stop, activate, leave, remove, variants, output
    case inspect(LocalModel)
}

@MainActor final class StudioSession: ObservableObject {
    @Published var sample = ""
    @Published var running = false
    @Published var checking = false
    @Published var failure: String?
    func refresh() { objectWillChange.send() }
}

/// The same control follows a digest in discovery and Studio. Only the transfer
/// manager owns progress and performs downloads, including resumed attempts.
struct HubDownload: View {
    let model: LocalModel
    let compact: Bool
    var perform: ((StudioCommand) -> Void)? = nil
    let manage: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.scenePhase) private var scenePhase
    @State private var state: Snapshot?
    @State private var confirmCancel = false

    private enum Phase: String {
        case download, pause, resume, retry, verifying, pending, manage, blocked
        var canCancel: Bool { self == .pause || self == .resume || self == .retry }
        var waiting: Bool { self == .verifying || self == .pending }
        var symbol: String {
            switch self {
            case .download: "arrow.down"
            case .pause: "pause.fill"
            case .resume: "play.fill"
            case .retry: "arrow.clockwise"
            case .manage: "checkmark.circle.fill"
            case .blocked: "lock.fill"
            case .verifying, .pending: "hourglass"
            }
        }
        var title: String {
            switch self {
            case .download, .blocked: L10n.string("Download", table: .common)
            case .pause: L10n.string("Pause", table: .common)
            case .resume: L10n.string("Resume", table: .common)
            case .retry: L10n.string("Retry", table: .common)
            case .manage: L10n.string("intelligence.hub.manage", table: .intelligence)
            case .verifying: L10n.string("Verifying SHA-256…", table: .common)
            case .pending: L10n.string("common.local.downloading", table: .common)
            }
        }
    }

    private struct Snapshot: Equatable {
        let phase: Phase
        var progress: Double = 0
        var detail: String?
    }

    private var transfer: ModelTransfers { .shared }
    private var cancelTitle: String { L10n.string("Cancel transfer", table: .common) }

    private func read() -> Snapshot {
        guard transfer.current?.digest == model.digest else {
            if LocalModel.installed.contains(where: { $0.digest == model.digest }) { return Snapshot(phase: .manage) }
            if transfer.current != nil {
                return Snapshot(phase: .blocked, detail: L10n.string("common.local.other_download", table: .common))
            }
            return Snapshot(phase: .download)
        }
        let progress = min(1, max(0, transfer.progress))
        if transfer.verifying { return Snapshot(phase: .verifying, progress: 1) }
        if transfer.running {
            var detail: String?
            if !compact, let speed = transfer.bytesPerSecond, let eta = transfer.remainingSeconds,
               speed < Double(Int64.max), eta < Double(Int64.max) {
                let amount = DeviceProfile.size(Int64(speed.rounded()))
                let time = Duration.seconds(eta.rounded(.up)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
                detail = amount + "/s  ·  ≈ " + time
            }
            return Snapshot(phase: transfer.canPause ? .pause : .pending, progress: progress, detail: detail)
        }
        return Snapshot(phase: transfer.error == nil && transfer.canResume ? .resume : .retry,
                        progress: progress, detail: transfer.error)
    }

    private func refresh() {
        let next = read()
        if state != next { state = next }
    }

    var body: some View {
        let snapshot = state ?? read()
        let phase = snapshot.phase
        let progress = snapshot.progress
        let percent = HubFormat.integerPercent(progress)
        HStack(spacing: 0) {
            Button { act(phase) } label: {
                VStack(spacing: 1) {
                    HStack(spacing: compact ? 4 : 8) {
                        if phase.waiting {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(icon: phase.symbol)
                                .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                        }
                        if !compact || (!phase.waiting && phase != .pause) {
                            Text(phase.title)
                        }
                        if phase == .pause || (!compact && phase == .resume) {
                            Text(percent).monospacedDigit()
                                .contentTransition(reduced ? .identity : .numericText())
                        } else if phase == .download && !compact {
                            Text(DeviceProfile.size(model.size)).monospacedDigit()
                        }
                    }
                    if !compact, let detail = snapshot.detail {
                        Text(detail).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .font(compact ? .face(.caption,.semibold) : .face(.subheadline,.semibold))
                .lineLimit(1).minimumScaleFactor(0.72)
                .padding(.horizontal, compact && phase.canCancel ? 3 : 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .disabled(phase.waiting || phase == .blocked)
            .accessibilityIdentifier("models." + phase.rawValue)
            .accessibilityLabel(phase.title + ", " + model.name)
            .accessibilityValue(phase.canCancel ? percent : "")
            .accessibilityHint(snapshot.detail ?? "")
            if phase.canCancel {
                Button {
                    TouchFeedback.shared.play(.detent)
                    confirmCancel = true
                } label: {
                    Image(icon: "xmark").font(.face(.footnote,.semibold))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .overlay(alignment: .leading) { Divider().frame(height: 18) }
                .accessibilityIdentifier("models.cancel")
                .accessibilityLabel(cancelTitle)
                .transition(reduced ? .identity : .opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .frame(width: compact ? 108 : nil, height: compact ? 44 : 50)
        .frame(maxWidth: compact ? 108 : 340)
        .background {
            GeometryReader { proxy in
                let fillW = progress > 0 ? max(compact ? 18 : 26, proxy.size.width * CGFloat(progress)) : 0
                if fillW > 0 {
                    Capsule(style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.hubAccent.opacity(opaque ? 0.28 : 0.22),
                                    Color.hubAccent.opacity(opaque ? 0.44 : 0.36)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .overlay(alignment: .top) {
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(opaque ? 0.0 : 0.18))
                                .frame(height: (compact ? 44 : 50) * 0.36)
                                .padding(.horizontal, 8)
                                .padding(.top, 2)
                        }
                        .frame(width: fillW)
                        .animation(reduced ? nil : .spring(response: 0.34, dampingFraction: 0.88), value: progress)
                }
            }
            .clipShape(Capsule(style: .continuous))
        }
        .background {
            if #available(iOS 26, *), !opaque {
                Capsule().fill(.clear).glassEffect(.regular.interactive(), in: Capsule())
            } else {
                Capsule().fill(Color(uiColor: .secondarySystemFill))
            }
        }
        .animation(reduced ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: phase)
        .onAppear { refresh() }
        .onChange(of: model.digest) { refresh() }
        .onChange(of: scenePhase) { if scenePhase == .active { refresh() } }
        .onReceive(NotificationCenter.default.publisher(for: ModelTransfers.changed)) { _ in
            if transfer.current == nil || transfer.current?.digest == model.digest || state?.phase == .download { refresh() }
        }
        .alert(cancelTitle, isPresented: $confirmCancel) {
            Button(L10n.string("Cancel", table: .common), role: .cancel) {}
            Button(cancelTitle, role: .destructive) {
                guard transfer.current?.digest == model.digest, read().phase.canCancel else { return }
                TouchFeedback.shared.play(.cancel)
                if let perform { perform(.cancel) } else { transfer.discard() }
            }
        } message: { Text(model.file) }
    }

    private func act(_ phase: Phase) {
        guard read().phase == phase else { refresh(); return }
        switch phase {
        case .download, .resume, .retry:
            if phase == .download, ["Limited", "Incompatible"].contains(model.grade(DeviceProfile(), installed: false)) {
                TouchFeedback.shared.play(.warning)
                manage()
                return
            }
            TouchFeedback.shared.play(phase == .retry ? .retry : phase == .resume ? .expand : .confirm)
            if let perform { perform(.download) } else { transfer.start(model) }
        case .pause:
            TouchFeedback.shared.play(.retract)
            if let perform { perform(.pause) } else { transfer.pause() }
        case .manage:
            TouchFeedback.shared.play(.detent)
            manage()
        case .verifying, .pending, .blocked: break
        }
    }
}

struct ModelStudio: View {
    let model: LocalModel
    @ObservedObject var session: StudioSession
    let perform: (StudioCommand) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.dynamicTypeSize) private var type
    @Namespace private var tabSpace
    @State private var pane = 0
    @State private var expanded = false
    @State private var fetching = false
    @State private var revision: HubRepository?
    @State private var error: String?
    @State private var lookup: Task<Void,Never>?
    @State private var containerWidth: CGFloat = 0
    private var transfer: ModelTransfers { .shared }
    private var installed: Bool { LocalModel.installed.contains { $0.digest == model.digest } }
    private var active: Bool { LocalModel.enabled && LocalModel.selected?.digest == model.digest }
    private var receiving: Bool { transfer.current?.digest == model.digest }
    private var validating: Bool { session.checking || (receiving && transfer.verifying) }
    private var grade: String { model.grade(DeviceProfile(),installed:installed) }
    private var update: LocalModel? { revision?.variants.first { $0.file == model.file && $0.digest != model.digest } }
    private var motion: Animation? { reduced ? nil : .spring(response:0.36,dampingFraction:0.86) }
    private func word(_ key:String) -> String { L10n.string("studio."+key,table:.settings) }
    private func common(_ key:String) -> String { L10n.string(key,table:.common) }
    private var name: String {
        let clean = model.name.replacingOccurrences(of:"-GGUF",with:"").replacingOccurrences(of:"-",with:" ")
        if let size = clean.range(of:#"(?i)\b\d+(?:\.\d+)?[bm]\b"#,options:.regularExpression) {
            return String(clean[..<size.upperBound])
        }
        return clean
    }
    private var status: String {
        if session.checking { return common("Verifying SHA-256…") }
        if session.running { return word("bench") }
        if model.invalid { return common("Checksum mismatch. Download again.") }
        if active { return word("active") }
        if installed { return word("installed") }
        return "GGUF"
    }

    var body: some View {
        let wide = containerWidth >= 740 && !type.isAccessibilitySize && !model.adapter
        Group {
            if wide {
                HStack(alignment: .top, spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            identity
                            StudioCompatibility(model: model, installed: installed)
                        }
                        .padding(.horizontal, 22)
                        .padding(.top, 2)
                        .padding(.bottom, 22)
                    }
                    .modifier(StudioScrollEdge())
                    .frame(width: min(410, max(300, containerWidth * 0.44)))
                    Divider()
                        .ignoresSafeArea(.container, edges: .vertical)
                    workspace(wide: true)
                }
            } else {
                workspace(wide: false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { containerWidth = $0 } }
        .modifier(StudioActionBar { actions.animation(motion, value: installed) })
        .onChange(of: wide) { _, value in if value && pane == 0 { pane = 1 } }
        .onAppear { if wide && pane == 0 { pane = 1 } }
        .onDisappear { lookup?.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: RuntimeTuning.changed)) { _ in session.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: ExtendedMemorySettings.changed)) { _ in session.refresh() }
    }

    private func workspace(wide:Bool) -> some View {
        ScrollView {
            VStack(alignment:.leading,spacing:22) {
                if !wide { identity }
                if let message = session.failure ?? error {
                    Text(message).font(.callout).foregroundStyle(.red)
                }
                if !model.adapter {
                    tabs(wide:wide)
                    Group {
                        switch pane {
                        case 1:
                            StudioLab(model:model,running:session.running,sample:session.sample)
                            if !session.running && !session.sample.isEmpty {
                                Button(L10n.string("settings.model_hub.model_output",table:.settings)) { perform(.output) }.accessibilityIdentifier("studio.output")
                            }
                        case 2: StudioTuning(model:model).disabled(session.running || model.issue != nil)
                        case 3: assets
                        default: StudioCompatibility(model:model,installed:installed)
                        }
                    }.transition(reduced ? .identity : .asymmetric(insertion:.opacity.combined(with:.offset(y:6)),removal:.identity))
                } else { assets }
            }
            .frame(maxWidth:640,alignment:.leading).padding(.horizontal,21).padding(.top,2).padding(.bottom,22)
            .frame(maxWidth:.infinity)
        }
        .modifier(StudioScrollEdge())
    }

    private var brandLine: some View {
            HStack(spacing:8) {
                HubBrand(repo:model.repo)
                Text(HubModelPresentation.present(model).developer).font(.face(.subheadline,.medium)).fixedSize(horizontal:false,vertical:true)
                Spacer()
                if session.checking || session.running { ProgressView().controlSize(.small) }
                else { Circle().fill(active ? Color.green : Color.secondary).frame(width:6,height:6) }
                Text(status).font(.face(.caption,.medium))
            }
    }

    private var identity: some View {
        VStack(alignment:.leading,spacing:12) {
            brandLine
            Text(name).font(.face(.title,.semibold)).tracking(-0.5)
                .fixedSize(horizontal:false,vertical:true).accessibilityLabel(model.name)
            Text(model.architecture+"   /   "+model.quant).font(.face(.footnote,design:.monospaced)).foregroundStyle(.secondary)
            if model.issue == nil {
                HStack(spacing:15) {
                    if !model.adapter { Label(word("text"),icon:"text.alignleft") }
                    if model.adapter || model.vision != nil { Label(common("common.local.vision"),icon:"eye") }
                }.font(.face(.caption,.medium))
            }
        }
    }

    private func tabs(wide:Bool) -> some View {
        let titles = [word("device"),word("lab"),word("runtime"),word("assets")]
        return ViewThatFits(in:.horizontal) {
            tabRow(titles,wide:wide).fixedSize(horizontal:true,vertical:false)
            Choice("",selection:Binding(get:{ pane },set:{ change($0) })) { ForEach((wide ? 1 : 0)..<4,id:\.self) { i in Text(titles[i]).tag(i) } }
        }.frame(maxWidth:.infinity,alignment:.leading).overlay(alignment:.bottom) { Divider() }
    }
    private func tabRow(_ titles:[String],wide:Bool) -> some View {
        HStack(spacing:17) {
            ForEach((wide ? 1 : 0)..<4,id:\.self) { i in
                Button { change(i) } label: {
                    Text(titles[i]).font(.face(.subheadline,.semibold)).foregroundStyle(pane == i ? Color.primary : Color.secondary)
                        .frame(minWidth:44,minHeight:44)
                        .overlay(alignment:.bottom) {
                            if pane == i {
                                Rectangle().fill(Color.hubAccent).frame(height:2)
                                    .matchedGeometryEffect(id:"studioPane",in:tabSpace)
                            }
                        }
                }.buttonStyle(.plain).accessibilityIdentifier("studio.tab.\(i)")
                    .accessibilityAddTraits(pane == i ? .isSelected : [])
            }
        }
    }
    private func change(_ i:Int) {
        TouchFeedback.shared.play(.detent)
        withAnimation(motion) { pane = i }
    }

    @ViewBuilder private var actions: some View {
        if session.checking { HStack { ProgressView(); Text(status) }.frame(height: 50) }
        else if session.running { control(common("Stop"),"stop.fill","stop",.stop) }
        else if installed && !receiving {
            ViewThatFits(in:.horizontal) {
                HStack { installedActions }.fixedSize(horizontal:true,vertical:false)
                VStack { installedActions }
            }.frame(minHeight: 50)
        } else if !receiving && (grade == "Limited" || grade == "Incompatible") {
            Text(model.issue ?? common("common.local.device_limits")).font(.callout).padding(.horizontal,16).padding(.vertical,12).glassEffect(.regular,in:RoundedRectangle(cornerRadius:20))
        } else {
            HubDownload(model: model, compact: false, perform: perform) { change(3) }
        }
    }

    @ViewBuilder private var installedActions: some View {
        if active { control(word("disable"),"power","leave",.leave) }
        if model.invalid || !model.verified || model.adapter {
            control(common("Verify SHA-256"),"shield","verify",.verify)
        } else {
            if !active && model.readyToActivate {
                control(word("use"),"play.fill","activate",.activate)
            }
            if model.issue == nil { control(word("bench"),"gauge.with.dots.needle.67percent","benchmark",.run) }
        }
        if let update { control(word("update"),"arrow.down.circle","update",.inspect(update)) }
    }

    @ViewBuilder private func control(_ title:String,_ symbol:String,_ id:String,_ command:StudioCommand) -> some View {
        let button = Button {
            TouchFeedback.shared.play(.confirm)
            if id == "benchmark" { change(1) }
            perform(command)
        } label: { Label(title,icon:symbol).font(.face(.subheadline,.semibold)).padding(.horizontal,5).frame(minHeight:32) }
            .accessibilityIdentifier("models."+id).tint(.primary)
        if #available(iOS 26,*), !opaque { button.buttonStyle(.glass) }
        else { button.buttonStyle(.bordered) }
    }

    private var assets: some View {
        VStack(alignment:.leading,spacing:17) {
            Text(model.file).font(.face(.callout,design:.monospaced)).textSelection(.enabled)
            Text(DeviceProfile.size(model.size)+" · "+model.license).font(.subheadline).foregroundStyle(.secondary)
            if installed && model.verified { Label(common("SHA-256 verified"),icon:"checkmark.shield").font(.callout) }
            if !model.adapter && ["qwen35","gemma3"].contains(model.architecture) {
                Divider()
                if let adapter = model.vision {
                    Button { perform(.inspect(adapter)) } label: { Label(adapter.file,icon:"eye") }
                } else {
                    Text(L10n.string("settings.model_hub.requires_the_same_repository_revision",table:.settings)).font(.footnote)
                    if model.origin == nil { Button(common("common.local.find_vision")) { perform(.variants) } }
                }
            }
            Divider()
            DisclosureGroup(isExpanded:$expanded) {
                VStack(alignment:.leading,spacing:10) {
                    Text(model.repo).textSelection(.enabled)
                    Text("Git · "+model.revision).textSelection(.enabled)
                    Text("SHA-256 · "+model.digest).textSelection(.enabled)
                    if !model.adapter { Text("Tokenizer · GGUF") }
                    let device = DeviceProfile()
                    Text(device.hardware+" · "+device.gpu)
                }.font(.face(.caption,design:.monospaced)).padding(.vertical,10)
                Button(L10n.string("settings.model_hub.copy_sha_256",table:.settings)) {
                    UIPasteboard.general.string = model.digest
                    TouchFeedback.shared.play(.copy)
                }
            } label: { Text(L10n.string("settings.model_hub.technical_details",table:.settings)).foregroundStyle(.primary) }
            .onChange(of:expanded) { _,_ in TouchFeedback.shared.play(.detent) }
            Divider()
            if model.origin == nil { Link(common("Model card and license"),destination:ModelSource.current.appendingPathComponent(model.repo)) }
            else { Text(String(format:words("Licence in the file: %@"),model.license)).font(.footnote) }
            if installed {
                if !model.adapter, model.origin == nil {
                    Button(L10n.string("settings.model_hub.check_for_updates",table:.settings)) { check() }.disabled(fetching)
                    if fetching { ProgressView() }
                    if let revision, update == nil {
                        Text(revision.sha == model.revision || revision.variants.contains(where:{$0.digest == model.digest}) ? word("latest") : word("missing")).font(.footnote)
                    }
                }
                if model.verified && !model.adapter { control(common("Verify SHA-256"),"shield","verify",.verify) }
                Button(role:.destructive) { perform(.remove) } label: {
                    Label(L10n.string("settings.model_hub.delete_model",table:.settings),icon:"trash")
                }.accessibilityIdentifier("models.delete").disabled(active)
            }
        }.disabled(session.running || validating)
    }

    private func check() {
        fetching = true
        error = nil
        revision = nil
        TouchFeedback.shared.play(.detent)
        lookup = Task { @MainActor in
            defer { fetching = false }
            do { revision = try await HubRepository.fetch(model.repo, refresh:true) }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

private struct StudioActionBar<Controls: View>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @ViewBuilder let controls: () -> Controls

    private var bar: some View {
        controls()
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
    }

    func body(content: Content) -> some View {
        if #available(iOS 26, *), !opaque {
            content
                .scrollEdgeEffectStyle(.soft, for: .vertical)
                .safeAreaBar(edge: .bottom, spacing: 0) { bar }
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                bar.background(Color(uiColor: .systemBackground))
            }
        }
    }
}

// Native iOS 26 progressive soft edge blur on both top and bottom scroll boundaries without adding redundant top gap.
private struct StudioScrollEdge: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .contentMargins(.bottom, 8, for: .scrollContent)
    }
}
