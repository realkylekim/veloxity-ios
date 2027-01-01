import SwiftUI
import UniformTypeIdentifiers
import CoreML

private func runtimeLabel(_ key: String) -> String {
    L10n.string("inference."+key,table:.settings)
}

private extension InferenceBackend {
    var title: String {
        switch self {
        case .automatic: return L10n.string("Automatic",table:.common)
        case .metal: return "llama.cpp · Metal"
        case .cpu: return "llama.cpp · CPU"
        case .coreML: return "Core ML · " + L10n.string("Automatic",table:.common)
        case .neuralEngine: return "Core ML · CPU + Neural Engine"
        case .coreMLGPU: return "Core ML · CPU + GPU"
        case .coreMLCPU: return "Core ML · CPU"
        case .hybrid: return runtimeLabel("hybrid")
        }
    }
}

struct InferenceSettingsLink: View {
    let model: LocalModel
    var showModel = false
    @State private var open = false
    var body: some View {
        Button {
            open = true
        } label: {
            HStack {
                Label(showModel ? model.name : runtimeLabel("title"),systemImage:"cpu")
                Spacer()
                Image(systemName:"chevron.forward").font(.footnote).foregroundStyle(.secondary)
            }.frame(minHeight:44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("studio.inference")
        .sheet(isPresented:$open) { InferenceSettings(model:model) }
    }
}

private struct InferenceSettings: View {
    let model: LocalModel
    @Environment(\.dismiss) private var dismiss
    @State private var artifact: CoreMLArtifact?
    @State private var selected = InferenceBackend.automatic
    @State private var chooseFolder = false
    @State private var chooseProfile = false
    @State private var remove = false
    @State private var remote = false
    @State private var source = ""
    @State private var pin = ""
    @State private var task: Task<Void,Never>?
    @State private var problem: String?
    @State private var planned: String?
    @State private var last: LocalRun?
    @State private var hasProfile = false

    private var digest: String { model.digest }
    private var unknown: String { L10n.string("settings.browser.unverified",table:.settings) }
    private func refresh() {
        artifact = CoreMLArtifact.installed(for:digest)
        selected = .preference(digest)
        last = model.generationHistory.first
        hasProfile = UserDefaults.standard.data(forKey:"inference.energy."+digest) != nil
    }
    private func perform(exclusive: Bool = true, _ action:@escaping () async throws -> Void) {
        guard task == nil else { return }
        problem = nil
        task = Task {
            defer { refresh(); task = nil }
            do {
                if exclusive { try await InferenceCoordinator.shared.enter() }
                defer { if exclusive { Task { await InferenceCoordinator.shared.leave() } } }
                try Task.checkCancellation()
                guard model.verified, !(await LocalEngine.shared.isBusy) else { throw LocalFailure("Another local task is running.") }
                try await action()
                try Task.checkCancellation()
            } catch is CancellationError {} catch {
                problem = error is CoreMLDecoderError ? runtimeLabel("failed") : error.localizedDescription
            }
        }
    }
    private func choose(_ mode: InferenceBackend) {
        selected = mode
        planned = nil
        mode.select(digest)
        Task { if LocalModel.selected?.digest == digest { await LocalEngine.shared.releaseWeights() } }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(runtimeLabel("title"), selection: Binding(get:{ selected },set:choose)) {
                        ForEach(InferenceBackend.allCases,id:\.self) { mode in
                            Text(verbatim:mode.title).tag(mode).disabled(mode.units != nil && artifact == nil)
                        }
                    }
                    .accessibilityIdentifier("inference.backend")
                    .disabled(task != nil)
                    if selected.units != nil && artifact == nil {
                        LabeledContent("Core ML",value:runtimeLabel("unavailable")+" → GGUF")
                            .accessibilityIdentifier("inference.missingPackage")
                    } else if let artifact, selected.units != nil {
                        let requested = min(RuntimeTuning.load(model).context,model.context ?? Int.max)
                        if requested > artifact.context {
                            Text(runtimeLabel("capacity")).foregroundStyle(.secondary)
                        }
                    }
                } header: { Text(verbatim:model.name) } footer: { Text(runtimeLabel("note")) }
                package
                if let task {
                    Section {
                        HStack {
                            ProgressView()
                            Spacer()
                            Button(L10n.string("Cancel",table:.common),role:.cancel) { task.cancel() }
                        }
                    }
                }
                if let problem { Text(problem).foregroundStyle(.red) }
                if let last, let metrics = last.measurement { report(last,metrics) }
                Section {
                    Button(runtimeLabel("profile")) { chooseProfile = true }
                        .fileImporter(isPresented:$chooseProfile,allowedContentTypes:[.json]) { result in
                            guard let url = try? result.get() else { return }
                            perform {
                                let scoped = url.startAccessingSecurityScopedResource()
                                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                                try EnergyProfile.install(url,model:model)
                            }
                        }
                    if hasProfile {
                        Button(L10n.string("Remove",table:.common),role:.destructive) {
                            UserDefaults.standard.removeObject(forKey:"inference.energy."+digest)
                            refresh()
                        }
                    }
                } header: { Text(verbatim:"J/token") }
                .disabled(task != nil)
            }
            .navigationTitle(runtimeLabel("title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.confirmationAction) {
                    Button(L10n.string("Done",table:.common)) { dismiss() }.disabled(task != nil)
                }
            }
            .onAppear { refresh() }
            .interactiveDismissDisabled(task != nil)
        }
    }

    private var package: some View {
        Section {
            if let artifact {
                LabeledContent(L10n.string("Storage",table:.common),value:DeviceProfile.size(artifact.bytes))
                LabeledContent(tuningLabel("context"),value:String(artifact.context))
                LabeledContent("MLState",value:DeviceProfile.size(artifact.stateBytes))
                LabeledContent("SHA-256",value:String(artifact.id.prefix(16))).textSelection(.enabled)
                if !artifact.compiled {
                    Button(runtimeLabel("compile")) { perform { _ = try await artifact.compile() } }
                } else {
                    LabeledContent("ML Program",value:L10n.string("intelligence.lab.ready",table:.intelligence))
                }
                Button(runtimeLabel("plan")) {
                    perform {
                        await LocalEngine.shared.releaseWeights()
                        planned = try await CoreMLDecoder.inspect(artifact,units:selected.units ?? .all) ?? unknown
                    }
                }
                if let planned { Text(planned).font(.footnote).foregroundStyle(.secondary) }
                if artifact.hasPrevious {
                    Button(L10n.string("Restore",table:.common)) {
                        perform {
                            await LocalEngine.shared.releaseWeights()
                            try CoreMLArtifact.rollback(for:digest)
                            planned = nil
                        }
                    }
                }
            }
            Button(runtimeLabel("folder")) { chooseFolder = true }
                .fileImporter(isPresented:$chooseFolder,allowedContentTypes:[.folder]) { result in
                    guard let url = try? result.get() else { return }
                    perform {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        _ = try await CoreMLArtifact.install(from:url,for:digest)
                        planned = nil
                        if LocalModel.selected?.digest == digest { await LocalEngine.shared.releaseWeights() }
                    }
                }
            DisclosureGroup(L10n.string("Download",table:.common),isExpanded:$remote) {
                TextField("HTTPS",text:$source).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("manifest.json · SHA-256",text:$pin).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(L10n.string("Download",table:.common)) {
                    guard let url = URL(string:source), url.scheme == "https" else { problem = runtimeLabel("failed"); return }
                    perform(exclusive:false) {
                        _ = try await CoreMLArtifact.download(from:url,manifestSHA256:pin,for:digest)
                        planned = nil
                        remote = false
                        if LocalModel.selected?.digest == digest { await LocalEngine.shared.releaseWeights() }
                    }
                }.disabled(pin.count != 64 || source.isEmpty)
            }
            if artifact != nil {
                Button(L10n.string("Remove",table:.common),role:.destructive) { remove = true }
                    .confirmationDialog("Core ML",isPresented:$remove,titleVisibility:.visible) {
                        Button(L10n.string("Remove",table:.common),role:.destructive) {
                            perform {
                                if LocalModel.selected?.digest == digest { await LocalEngine.shared.releaseWeights() }
                                try CoreMLArtifact.remove(for:digest)
                                if selected.units != nil { choose(.automatic) }
                                planned = nil
                            }
                        }
                    }
            }
        } header: { Text(verbatim:"Core ML · FP16") }
        .disabled(task != nil)
    }

    private func report(_ run:LocalRun,_ m:RuntimeMeasurement) -> some View {
        Section {
            LabeledContent(runtimeLabel("requested"),value:m.requested.title)
            LabeledContent(L10n.string("hub.status.active_ready",table:.settings),value:m.backend.title)
            if let reason = m.fallback { Text(runtimeLabel(reason.rawValue)).foregroundStyle(.secondary) }
            if m.artifact != nil {
                LabeledContent(runtimeLabel("plan"),value:m.planned ?? unknown)
                LabeledContent(runtimeLabel("observed"),value:m.observed ?? unknown)
            }
            if let resident = m.residentBytes {
                LabeledContent("RSS",value:DeviceProfile.size(Int64(clamping:resident)))
            }
            if let peak = run.peakBytes { LabeledContent("phys_footprint ↑",value:DeviceProfile.size(peak)) }
            LabeledContent("TTFT",value:String(format:"%.3f s",run.seconds))
            if let rate = run.speed { LabeledContent("tok/s",value:String(format:"%.2f",rate)) }
            LabeledContent("KV",value:"\(run.storageMetrics?.prefixTokens ?? 0) / \(run.promptTokens ?? 0)")
            LabeledContent("J/token",value:m.joules.map { String(format:"%.3f",$0/Double(max(1,run.tokens))) } ?? unknown)
            LabeledContent("DRAM B/token",value:m.dramBytes.map { String($0/UInt64(max(1,run.tokens))) } ?? unknown)
        } header: { Text(L10n.string("settings.browser.lastRun",table:.settings)) }
    }
}
