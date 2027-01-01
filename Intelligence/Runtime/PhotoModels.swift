import Foundation

/// A choice is scoped to photos in the current conversation. Changing global intelligence
/// settings would replace the archive and could move an unsent draft across accounts.
enum PhotoModel: Equatable, Sendable {
    case apple
    case local(PhotoPair)
    case cloud
    case provider(id: String, model: String)

    var onDevice: Bool {
        switch self {
        case .apple, .local: true
        case .cloud, .provider: false
        }
    }

    var title: String {
        switch self {
        case .apple: L10n.string("Apple Intelligence")
        case .local(let pair): pair.name
        case .cloud: L10n.string("photo.cloud", table: .chat)
        case .provider(_, let model): model
        }
    }

    enum Scope: Equatable {
        case device, cloud, provider(String)

        static var online: Self {
            CustomProvider.selected.map(Self.provider) ?? .cloud
        }

        static func chat(owner: String?, privateReply: Bool) -> Self {
            if let id = CustomProvider.selected { return .provider(id) }
            if privateReply || owner == HybridRuntime.deviceSpace || HybridRuntime.requiresDevice { return .device }
            return .cloud
        }

        var current: PhotoModel? {
            switch self {
            case .cloud: return .cloud // ChatAPI always sends attachments to vision/completions.
            case .provider(let id):
                // The model picked for pictures. It may live with another service than the one for conversations.
                guard id == CustomProvider.selected, case .model(let model)? = AIHub.shared.state.routing.choices[.vision]?.first else { return nil }
                return .provider(id: model.provider.uuidString, model: model.name)
            case .device:
                if !LocalModel.enabled { return AppleModel.supportsImages ? .apple : nil }
                guard let selected = LocalModel.selected,
                      let pair = PhotoPair.options(installed: PhotoPair.installed, variants: [], preferred: selected)
                        .first(where: { $0.base.digest == selected.digest }) else { return nil }
                return .local(pair)
            }
        }

        func permits(_ choice: PhotoModel, count: Int) -> Bool {
            guard count > 0, count <= 6, !ServiceRegion.unavailable else { return false }
            switch (self, choice) {
            case (.cloud, .cloud):
                return !HybridRuntime.offline && IntelligencePolicy.current != .onDeviceOnly
            case let (.provider(id), .provider(other, model)):
                guard !HybridRuntime.offline, id == CustomProvider.selected, !model.isEmpty, let other = UUID(uuidString: other),
                      let service = AIHub.shared.state.provider(other) else { return false }
                return service.isOn && service.grants.answer(.photos) != .never
            case (.device, .apple):
                return (try? HybridRuntime.checkDevice()) != nil && AppleModel.supportsImages
            case (.device, .local(let pair)):
                return count <= 3 && (try? HybridRuntime.checkDevice()) != nil && pair.isReady
            default: return false
            }
        }
    }

    /// Models that are said to read pictures. A name says nothing, and neither does making pictures.
    static func providerModels(_ state: AIProviderRegistry.State) -> [Self] {
        state.providers.filter { $0.isOn && $0.grants.answer(.photos) != .never }.flatMap { service in
            state.models(service.id).filter { $0.can(.vision).answer == .yes }.map { .provider(id: service.id.uuidString, model: $0.name) }
        }
    }

    /// Restrict a temporary vision override to exactly this model.
    func complete(_ prompt: CustomProvider.Prompt, update: @escaping AppleModel.Update) async throws -> String {
        try HybridRuntime.checkDevice()
        guard case let .provider(id, model) = self, !prompt.images.isEmpty, let provider = UUID(uuidString: id), !HybridRuntime.offline else { throw HybridRuntime.needsCloud }
        var asked = prompt
        asked.only = AIModelID(provider: provider, name: model)
        return try await CustomProvider(id: provider, model: model).complete(asked, update: update)
    }
}

struct PhotoPair: Equatable, Sendable {
    let base: LocalModel
    let projector: LocalModel

    var name: String {
        base.name.replacingOccurrences(of: "-GGUF", with: "", options: [.caseInsensitive, .anchored, .backwards])
    }

    // Immutable Hub snapshots keep sizes and device checks available without a
    // network request. ModelTransfers verifies both SHA-256 digests before use.
    static let catalog: [LocalModel] = {
        func files(_ name: String, revision: String, parameters: Int64,
                   weights: (Int64, String), vision: (Int64, String)) -> [LocalModel] {
            [(name + "-Q4_K_M.gguf", weights), ("mmproj-F16.gguf", vision)].map { file, data in
                LocalModel(repo: "unsloth/" + name + "-GGUF", revision: revision, file: file,
                           digest: data.1, size: data.0, architecture: "qwen35", license: "apache-2.0",
                           context: 262144, parameterTotal: parameters)
            }
        }
        return files("Qwen3.5-0.8B", revision: "6ab461498e2023f6e3c1baea90a8f0fe38ab64d0", parameters: 752393024,
                     weights: (532517120, "bd258782e35f7f458f8aced1adc053e6e92e89bc735ba3be89d38a06121dc517"),
                     vision: (204987232, "56e4c6cfe73b0c82e3e82bc518d7591997e61d81f723fc41a586f4fa69ea2453"))
             + files("Qwen3.5-2B", revision: "f6d5376be1edb4d416d56da11e5397a961aca8ae", parameters: 1881825088,
                     weights: (1280835840, "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223"),
                     vision: (668227264, "7035e9cb8d7c6a9681d07eef9a364783e86ea4cd73faab2eabb4f43a101830c7"))
    }()

    static var installed: [LocalModel] {
        LocalModel.installed.filter { model in
            model.verified && model.issue == nil &&
                (try? model.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(model.size)
        }
    }

    var isReady: Bool { missing(from: Self.installed).isEmpty }

    func missing(from installed: [LocalModel]) -> [LocalModel] {
        [base, projector].filter { file in
            !installed.contains { $0.digest == file.digest && $0.size == file.size }
        }
    }

    struct Fit {
        let memory: Int64
        let download: Int64
        let enoughSpace: Bool
        let fits: Bool
    }

    func fit(installed: [LocalModel], device: DeviceProfile = DeviceProfile()) -> Fit {
        let plan = MemoryGovernor.shared.llmPlan(modelFileSize: base.size, projectorFileSize: projector.size,
                                                modelTrainedContext: base.context ?? 8192, snapshot: device.snapshot)
        let download = missing(from: installed).reduce(Int64(0)) { $0 + $1.size }
        return Fit(memory: Int64(clamping: plan.estimatedTotalBytes), download: download,
                   enoughSpace: download == 0 || device.storage > download + 256_000_000,
                   fits: plan.fits && !MemoryGovernor.shared.shouldAbortActiveGeneration(snapshot: device.snapshot))
    }

    /// Recommend one variant per repository revision. Prefer installed weights, then a
    /// small supported build. The runtime requires both files from the same revision.
    static func options(installed: [LocalModel], variants: [LocalModel], preferred: LocalModel?) -> [Self] {
        let files = (installed + variants).filter { $0.issue == nil && $0.size > 0 && $0.size < Int64.max / 4 }
        let available = Set(installed.map(\.digest))
        func priority(_ file: LocalModel) -> Int {
            if file.digest == preferred?.digest { return 0 }
            if available.contains(file.digest) { return 1 }
            if file.quant == "Q4_K_M" || (file.adapter && file.quant == "F16") { return 2 }
            return 3
        }
        let ordered = files.sorted { (priority($0), $0.size, $0.file) < (priority($1), $1.size, $1.file) }
        var seen = Set<String>()
        var results = [Self]()
        for base in ordered where !base.adapter {
            let key = base.repo + "@" + base.revision
            guard !seen.contains(key), let adapter = ordered.first(where: {
                $0.adapter && $0.repo == base.repo && $0.revision == base.revision &&
                    $0.architecture == base.architecture && $0.digest != base.digest
            }) else { continue }
            seen.insert(key)
            results.append(Self(base: base, projector: adapter))
        }
        return results.sorted {
            func order(_ pair: Self) -> (Int, Int64, String) {
                let size = pair.missing(from: installed).reduce(Int64(0)) { $0 + $1.size }
                return (size == 0 ? 0 : pair.base.digest == preferred?.digest ? 1 : 2, size, pair.name)
            }
            return order($0) < order($1)
        }
    }
}
