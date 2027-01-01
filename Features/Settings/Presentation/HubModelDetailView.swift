import SwiftUI

// MARK: - Model Details Product Page (Reimagined Editorial Bento Architecture)

struct HubModelDetailView: View {
    let repoID: String
    let showAllVariants: Bool
    let store: HubStore
    let onOpenStudio: (LocalModel) -> Void
    let onActivated: () -> Void

    struct VariantOption: Identifiable {
        let model: LocalModel
        let rating: HubRanking.Rating
        let isRecommended: Bool
        var id: String { model.digest }
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var dynamicType

    @State private var repository: HubRepository?
    @State private var loading = true
    @State private var loadError: String?
    @State private var selectedDigest: String?
    @State private var showIncompatibleVariants = false
    @State private var showTechnicalSpecs = false
    @State private var width: CGFloat = 390
    @State private var memorySettings = ExtendedMemorySettings.current

    private var isWideBento: Bool { width >= 620 && !dynamicType.isAccessibilitySize }
    private var family: HubModelFamily { HubModelFamily.resolve(repo: repoID, family: repository?.family) }
    private var normalized: (title: String, sizeToken: String?) { HubModelPresentation.normalizeName(repoID: repoID) }
    private var isFavorite: Bool { store.favorites.contains(repoID) }

    private var rankedItem: HubRanking.Item? {
        guard let repository else { return nil }
        let ranking = HubRanking(device: DeviceProfile(), storage: DeviceProfile().storage, installed: store.installed)
        return ranking.rank([repository]).first
    }

    private var variants: [VariantOption] {
        guard let repository else { return [] }
        let profile = DeviceProfile()
        let ranking = HubRanking(device: profile, storage: profile.storage, installed: store.installed, settings: memorySettings)
        let raw = repository.variants
        let rated = raw.map { m in (model: m, rating: ranking.rating(m)) }
        let bestRecommended = rated
            .filter { !$0.model.adapter && $0.rating.fits }
            .sorted { a, b in
                if a.rating.memory?.route != b.rating.memory?.route { return a.rating.memory?.route == .native }
                if a.model.priority != b.model.priority { return a.model.priority < b.model.priority }
                return a.model.size < b.model.size
            }
            .first?.model.digest
        return rated.map { entry in
            VariantOption(
                model: entry.model,
                rating: entry.rating,
                isRecommended: entry.model.digest == bestRecommended
            )
        }
    }

    private var selectedOption: VariantOption? {
        if let selectedDigest, let match = variants.first(where: { $0.id == selectedDigest }) {
            return match
        }
        return variants.first(where: \.isRecommended)
            ?? variants.first(where: { !$0.model.adapter && $0.rating.downloadable })
            ?? variants.first
    }

    var body: some View {
        let margin = hubMargin(width)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                heroShowcaseCard
                    .padding(.horizontal, margin)

                if loading && repository == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else if let loadError, repository == nil {
                    HubEmptyStateView(
                        symbol: "wifi.exclamationmark",
                        title: L10n.string("settings.discover.error", table: .settings),
                        message: loadError,
                        accent: .orange,
                        actionTitle: L10n.string("Retry", table: .common),
                        actionSymbol: "arrow.clockwise",
                        action: { Task { await resolve(refresh: true) } }
                    )
                } else if isWideBento {
                    // Wide Bento Composition (iPhone Duo Unfolded / iPad) — Asymmetric 2-Column Spatial Grid
                    HStack(alignment: .top, spacing: 20) {
                        // Left Primary Decision Column (~56%)
                        VStack(alignment: .leading, spacing: 20) {
                            quantizationBentoCard
                            if let repository {
                                capabilitiesAndLanguagesBentoCard(repository)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        // Right Telemetry & Specs Column (~44%)
                        VStack(alignment: .leading, spacing: 20) {
                            specBentoGrid
                            if let option = selectedOption {
                                compatibilityBentoCard(option)
                                performanceBentoCard(option)
                            }
                            if let repository {
                                aboutAndTechnicalBentoCard(repository)
                            }
                        }
                        .frame(width: min(390, max(280, (min(1080, width) - margin * 2 - 20) * 0.43)), alignment: .leading)
                    }
                    .padding(.horizontal, margin)
                } else {
                    // Compact Bento Composition (iPhone) — Breaks Linearity with 2x2 Bento Metric Grid
                    VStack(alignment: .leading, spacing: 18) {
                        specBentoGrid
                        if let option = selectedOption {
                            compatibilityBentoCard(option)
                        }
                        quantizationBentoCard
                        if let repository {
                            capabilitiesAndLanguagesBentoCard(repository)
                        }
                        if let option = selectedOption {
                            performanceBentoCard(option)
                        }
                        if let repository {
                            aboutAndTechnicalBentoCard(repository)
                        }
                    }
                    .padding(.horizontal, margin)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 44)
            .frame(maxWidth: 1080, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    store.toggleFavorite(repoID)
                } label: {
                    Image(icon: isFavorite ? "star.fill" : "star")
                        .foregroundStyle(isFavorite ? Color.yellow : Color.primary)
                }
                .accessibilityLabel(isFavorite ? L10n.string("hub.action.unfavorite", table: .settings) : L10n.string("hub.action.favorite", table: .settings))

                if let url = Optional(ModelSource.current)?.appendingPathComponent(repoID) {
                    ShareLink(item: url) {
                        Image(icon: "square.and.arrow.up")
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
        .onReceive(NotificationCenter.default.publisher(for: ExtendedMemorySettings.changed)) { _ in
            memorySettings = .current
            if !variants.contains(where: \.rating.fits) { showIncompatibleVariants = true }
        }
        .task(id: repoID) {
            memorySettings = .current
            await resolve(refresh: false)
        }
    }

    // MARK: - 1. Unified Hero Showcase Card (Artwork + Identity + Liquid Glass Action Cluster)

    private var heroShowcaseCard: some View {
        let presentation = rankedItem.map(HubModelPresentation.present)

        return VStack(alignment: .leading, spacing: 0) {
            // Integrated identity & action footer inside the same Liquid Glass showcase card
            Group {
                if isWideBento {
                    HStack(alignment: .center, spacing: 18) {
                        heroIdentityBlock(presentation: presentation)
                        Spacer(minLength: 12)
                        heroActionCluster
                    }
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        heroIdentityBlock(presentation: presentation)
                        heroActionCluster
                    }
                }
            }
            .padding(18)
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .hubGlassCard(cornerRadius: 26)
    }

    private func heroIdentityBlock(presentation: HubModelPresentation?) -> some View {
        HStack(alignment: .top, spacing: 15) {
            HubBrandIcon(family: family, size: 48)

            VStack(alignment: .leading, spacing: 4) {
                Text(presentation?.displayName ?? normalized.title)
                    .font(.hubSerif(24, .title2))
                    .fixedSize(horizontal: false, vertical: true)

                Text(repository?.author ?? String(repoID.prefix(while: { $0 != "/" })))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let base = presentation?.baseModelName {
                    Text("Based on \(base)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let option = selectedOption {
                    Label(option.rating.grade.label, icon: option.rating.fits ? "checkmark" : "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(option.rating.fits ? Color.secondary : Color.orange)
                }

                if let summary = presentation?.purposeSummary {
                    Text(summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
        }
    }

    @ViewBuilder
    private var heroActionCluster: some View {
        if let option = selectedOption {
            if !store.installed.contains(where: { $0.digest == option.model.digest }) { HubNearbyOffer(model: option.model) }
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    HubMorphDownloadButton(model: option.model, store: store, prominent: true) {
                        onOpenStudio(option.model)
                    }
                    if store.installed.contains(where: { $0.digest == option.model.digest }) {
                        Button {
                            HubHaptics.selectModel()
                            onOpenStudio(option.model)
                        } label: {
                            Text("Studio")
                                .font(.face(.subheadline,.semibold))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 18)
                                .frame(height: 46)
                                .hubGlassCapsule(interactive: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - 2. 2×2 Liquid Glass Spec Bento Tiles (Replaces Linear Horizontal Strip)

    private var specBentoGrid: some View {
        let option = selectedOption
        let contextText = (option?.model.context ?? repository?.gguf?.context_length).map(HubModelPresentation.formatContext) ?? "—"
        let sizeText = option.map { DeviceProfile.size($0.model.size) } ?? "—"
        let paramText = HubModelPresentation.formatParameters(repository?.parameters) ?? normalized.sizeToken ?? "—"
        let licenseText = (repository?.cardData?.license ?? option?.model.license ?? "—").uppercased()

        let columns = [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12)
        ]

        return LazyVGrid(columns: columns, spacing: 12) {
            bentoMetricTile(icon: "cpu", label: "PARAMETERS", value: paramText, accent: family.iconAccent)
            bentoMetricTile(icon: "arrow.down.circle", label: "DOWNLOAD", value: sizeText, accent: .hubAccent)
            bentoMetricTile(icon: "text.alignleft", label: "CONTEXT", value: contextText, accent: Color(red: 0.22, green: 0.74, blue: 0.70))
            bentoMetricTile(icon: "doc.text", label: "LICENSE", value: licenseText, accent: .secondary)
        }
    }

    private func bentoMetricTile(icon: String, label: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(icon: icon)
                    .font(.face(.caption,.semibold))
                    .foregroundStyle(accent)
                Text(label)
                    .font(.face(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.hubSerif(20))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hubGlassCard(cornerRadius: 18)
        .accessibilityElement(children: .combine)
    }

    // MARK: - 3. Device Compatibility & Memory Budget Visualizer Bento Card

    private func compatibilityBentoCard(_ option: VariantOption) -> some View {
        let estimate = option.rating.estimate
        let fits = option.rating.fits
        let accent: Color = fits ? .green : .orange

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(icon: fits ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.rating.grade.label)
                        .font(.headline)
                    if option.rating.memory == nil || (!fits && !option.rating.requiresInspection) {
                        Text(option.rating.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if let memory = option.rating.memory {
                ExtendedMemoryLink()
                if option.rating.downloadable {
                    MemoryRouteSummary(plan: memory, installed: !option.rating.requiresInspection)
                }
            }
            if let estimate {
                let totalMem = max(Int64(1), estimate.availableBytes - estimate.reserveBytes)
                let weightsBytes = option.model.size
                let kvBytes = estimate.kvBytes
                let totalNeed = estimate.totalBytes
                let ratio = min(1.0, Double(totalNeed) / Double(totalMem))

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L10n.string("intelligence.compatibility.estimate", table: .intelligence))
                            .font(.face(.caption,.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(DeviceProfile.size(totalNeed)) / \(DeviceProfile.size(totalMem))")
                            .font(.face(.caption,.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    GeometryReader { geo in
                        let w = max(1, geo.size.width)
                        let weightsW = w * CGFloat(min(1, Double(weightsBytes) / Double(totalMem)))
                        let kvW = w * CGFloat(min(max(0, 1 - Double(weightsBytes) / Double(totalMem)), Double(kvBytes) / Double(totalMem)))
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.12 : 0.08))
                            HStack(spacing: 1.5) {
                                Rectangle().fill(Color.hubAccent).frame(width: max(4, weightsW))
                                Rectangle().fill(Color.orange.opacity(0.85)).frame(width: max(3, kvW))
                            }
                            .frame(maxWidth: w * CGFloat(max(0.06, ratio)), alignment: .leading)
                            .clipShape(Capsule())
                        }
                    }
                    .frame(height: 8)

                    HStack(spacing: 12) {
                        legendDot(color: .hubAccent, label: L10n.string("intelligence.compatibility.file", table: .intelligence) + " " + DeviceProfile.size(weightsBytes))
                        legendDot(color: .orange.opacity(0.85), label: L10n.string("intelligence.compatibility.kv", table: .intelligence) + " " + DeviceProfile.size(kvBytes))
                        Spacer()
                        Text(HubModelPresentation.formatContext(estimate.context))
                            .accessibilityLabel(L10n.string("intelligence.compatibility.context", table: .intelligence))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(18)
        .hubGlassCard(cornerRadius: 22)
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 4. Interactive Quantization Picker (Primary Left Bento Surface)

    private var quantizationBentoCard: some View {
        let visible = variants.filter { showIncompatibleVariants || $0.rating.downloadable || ($0.model.adapter && $0.model.issue == nil) }
        let hiddenCount = max(0, variants.count - visible.count)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.string("Quantization", table: .common))
                        .font(.hubSerif(21))
                        .accessibilityAddTraits(.isHeader)
                    Text("Compare quality, memory usage, and download size")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if hiddenCount > 0 {
                    Button(showIncompatibleVariants ? "Hide Large" : "Show All (\(variants.count))") {
                        HubHaptics.filterDetent()
                        withAnimation(reduced ? nil : .snappy(duration: 0.28)) {
                            showIncompatibleVariants.toggle()
                        }
                    }
                    .font(.face(.caption,.semibold))
                    .foregroundStyle(Color.hubAccent)
                }
            }

            if visible.isEmpty {
                Text(L10n.string("settings.model_hub.no_single_file_gguf_weights", table: .settings))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hubGlassCard(cornerRadius: 18)
            } else {
                VStack(spacing: 10) {
                    ForEach(visible) { option in
                        variantCard(option)
                    }
                }
            }
        }
    }

    private func variantCard(_ option: VariantOption) -> some View {
        let m = option.model
        let isSelected = selectedOption?.id == option.id
        return HStack(spacing: 12) {
            Button {
                HubHaptics.filterDetent()
                withAnimation(reduced ? nil : .snappy(duration: 0.24)) {
                    selectedDigest = option.id
                }
            } label: {
                HStack(spacing: 12) {
                    Image(icon: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.face(size: 20))
                        .foregroundStyle(isSelected ? Color.hubAccent : .secondary.opacity(0.5))

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            Text(m.adapter ? L10n.string("common.local.vision", table: .common) : m.quant)
                                .font(.face(.subheadline,.bold))
                                .foregroundStyle(.primary)

                            if option.isRecommended {
                                Text(L10n.string("common.scheduled.recommended", table: .common))
                                    .font(.face(.caption2,.semibold))
                                    .foregroundStyle(Color.hubAccent)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.hubAccent.opacity(scheme == .dark ? 0.20 : 0.12)))
                            }
                        }

                        Text(m.adapter ? "Multimodal vision projector" : HubModelPresentation.quantizationSummary(m.quant))
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 6) {
                            Text(DeviceProfile.size(m.size)).monospacedDigit()
                            if let est = option.rating.estimate {
                                Text("·").foregroundStyle(.quaternary)
                                Text(L10n.string("intelligence.compatibility.estimate", table: .intelligence) + " " + DeviceProfile.size(est.totalBytes)).monospacedDigit()
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if option.rating.downloadable || (m.adapter && m.issue == nil) {
                HubMorphDownloadButton(model: m, store: store) {
                    onOpenStudio(m)
                }
            } else {
                Text(option.rating.grade.label)
                    .font(.face(.caption,.semibold))
                    .foregroundStyle(.orange)
            }
        }
        .padding(15)
        .hubGlassCard(
            cornerRadius: 18,
            interactive: true,
            tint: isSelected ? Color.hubAccent.opacity(scheme == .dark ? 0.16 : 0.10) : nil
        )
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.hubAccent.opacity(0.45), lineWidth: 1.0)
            }
        }
    }

    // MARK: - 5. Capabilities & Supported Languages Bento Card

    private func capabilitiesAndLanguagesBentoCard(_ repo: HubRepository) -> some View {
        let caps = HubCapability.allCases.filter { cap in
            guard let item = rankedItem else { return false }
            return cap.matches(item)
        }
        let langs = repo.languages.prefix(8).map { Locale.current.localizedString(forLanguageCode: $0) ?? $0.uppercased() }

        return Group {
            if !caps.isEmpty || !langs.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    if !caps.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Capabilities")
                                .font(.headline)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 10)], alignment: .leading, spacing: 10) {
                                ForEach(caps) { cap in
                                    HStack(spacing: 8) {
                                        Image(icon: cap.symbol)
                                            .font(.face(size: 14, weight: .semibold))
                                            .imageScale(.medium)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 20, height: 20)
                                        Text(cap.shortLabel)
                                            .font(.face(.subheadline,.medium))
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(Color.primary.opacity(scheme == .dark ? 0.06 : 0.04))
                                    )
                                }
                            }
                        }
                    }

                    if !langs.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.string("Language", table: .common))
                                .font(.face(.subheadline,.semibold))
                            Text(langs.joined(separator: " · "))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(18)
                .hubGlassCard(cornerRadius: 22)
            }
        }
    }

    // MARK: - 6. Real Benchmark vs Hardware Estimate Bento Card

    private func performanceBentoCard(_ option: VariantOption) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.string("common.lab.title", table: .common)).font(.headline)
            if option.model.verified && !option.model.adapter { InferenceSettingsLink(model:option.model).id(option.id) }
            if let run = option.rating.benchmark {
                MemoryRunSummary(run: run)
            } else {
                Text(L10n.string("common.lab.empty", table: .common))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .hubGlassCard(cornerRadius: 22)
    }

    // MARK: - 7. Technical Specifications & Links Bento Card

    private func aboutAndTechnicalBentoCard(_ repo: HubRepository) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            DisclosureGroup(L10n.string("settings.model_hub.technical_details", table: .settings), isExpanded: $showTechnicalSpecs) {
                VStack(alignment: .leading, spacing: 10) {
                    techRow("Repository", repo.id)
                    if let arch = repo.gguf?.architecture { techRow("Architecture", arch) }
                    if let sha = repo.sha { techRow("Revision", String(sha.prefix(12))) }
                    if !repo.containers.isEmpty { techRow("Formats", repo.containers.joined(separator: ", ")) }
                    if let license = repo.cardData?.license { techRow("License", license) }
                    if let created = repo.createdAt {
                        techRow("Published", created.formatted(date: .abbreviated, time: .omitted))
                    }
                    if let downloads = repo.downloads {
                        techRow("Community Downloads", downloads.formatted())
                    }
                }
                .padding(.top, 10)
            }
            .font(.face(.subheadline,.semibold))
            .tint(.primary)

            Divider()

            if let url = Optional(ModelSource.current)?.appendingPathComponent(repo.id) {
                Link(destination: url) {
                    HStack {
                        Label(L10n.string("Model card and license", table: .common), icon: "doc.text")
                            .font(.face(.subheadline,.medium))
                        Spacer()
                        Image(icon: "arrow.up.right")
                            .font(.face(.caption,.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 40)
                }
            }

            if let option = selectedOption {
                Divider()
                Button {
                    HubHaptics.selectModel()
                    onOpenStudio(option.model)
                } label: {
                    HStack {
                        Label(L10n.string("hub.action.open_studio", table: .settings), icon: "slider.horizontal.3")
                            .font(.face(.subheadline,.medium))
                        Spacer()
                        Image(icon: "chevron.forward")
                            .font(.face(.caption,.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .hubGlassCard(cornerRadius: 22)
    }

    private func techRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.face(.caption,design:.monospaced))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }

    // MARK: - Resolution

    private func resolve(refresh: Bool) async {
        loading = true
        loadError = nil
        if let existing = store.catalogItems.first(where: { $0.repo.id == repoID })?.repo, !existing.variants.isEmpty, !refresh {
            repository = existing
            showIncompatibleVariants = showAllVariants || !variants.contains(where: \.rating.fits)
            if selectedDigest == nil { selectedDigest = selectedOption?.id }
            loading = false
            return
        }
        if store.isDebugFixtureMode {
            repository = store.catalogItems.first(where: { $0.repo.id == repoID })?.repo
            showIncompatibleVariants = showAllVariants
            selectedDigest = selectedOption?.id
            loading = false
            return
        }
        do {
            let fetched = try await HubRepository.fetch(repoID, refresh: refresh)
            guard !Task.isCancelled else { return }
            repository = fetched
            showIncompatibleVariants = showAllVariants || !variants.contains(where: \.rating.fits)
            if selectedDigest == nil { selectedDigest = selectedOption?.id }
        } catch {
            if !Task.isCancelled { loadError = error.localizedDescription }
        }
        if !Task.isCancelled { loading = false }
    }
}
