import SwiftUI

// MARK: - Updates (Intelligent Update Management — All 7 States)

struct HubUpdatesView: View {
    let store: HubStore
    let onExplore: () -> Void
    let onOpenDetail: (String) -> Void
    let onOpenStudio: (LocalModel) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @State private var availableWidth: CGFloat = 0
    @State private var viewportHeight: CGFloat = 0
    @State private var expandedChangeIDs: Set<String> = []

    private var updateHistory: [ModelDownloadReceipt] {
        store.receipts.filter { $0.previousDigest != nil }
    }

    private var primaryUpdates: [HubStore.UpdateChange] {
        store.updateChanges.filter { $0.kind == .weights || $0.kind == .generation }
    }

    private var device: DeviceProfile { DeviceProfile() }

    var body: some View {
        let margin = hubMargin(availableWidth)
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                switch store.updateState {
                case .noModels:
                    HubEmptyStateView(
                        symbol: "arrow.triangle.2.circlepath",
                        title: hubLabel("versionsTitle"),
                        message: hubLabel("versionsBody"),
                        accent: Color.hubAccent,
                        actionTitle: hubLabel("choose"),
                        actionSymbol: "sparkles",
                        action: onExplore
                    )
                    .frame(minHeight: max(360, viewportHeight * 0.78))

                case .checking(let completed, let total):
                    checkingView(completed: completed, total: total)
                        .frame(minHeight: max(340, viewportHeight * 0.72))

                case .upToDate(let lastChecked):
                    HubEmptyStateView(
                        symbol: "checkmark.seal.fill",
                        title: L10n.string("intelligence.hub.current", table: .intelligence),
                        message: "\(hubLabel("checkedBody"))\n\(lastCheckedLabel(lastChecked))",
                        accent: .green,
                        actionTitle: L10n.string("Check for updates", table: .common),
                        actionSymbol: "arrow.clockwise",
                        action: { store.checkUpdates() }
                    )
                    .frame(minHeight: updateHistory.isEmpty ? max(360, viewportHeight * 0.78) : 280)

                case .offline(let lastChecked):
                    let detail = lastChecked.map {
                        "\(L10n.string("intelligence.hub.partial", table: .intelligence))\n\(lastCheckedLabel($0))"
                    } ?? L10n.string("intelligence.hub.partial", table: .intelligence)
                    HubEmptyStateView(
                        symbol: "wifi.exclamationmark",
                        title: hubLabel("incomplete"),
                        message: detail,
                        accent: .orange,
                        actionTitle: L10n.string("Retry", table: .common),
                        actionSymbol: "arrow.clockwise",
                        action: { store.checkUpdates() }
                    )
                    .frame(minHeight: updateHistory.isEmpty ? max(360, viewportHeight * 0.78) : 280)

                case .available(_, _, let partial):
                    if !primaryUpdates.isEmpty || partial {
                        updatesAvailableHeader(partial: partial)
                    }

                    ForEach(HubStore.UpdateChange.Kind.allCases, id: \.rawValue) { kind in
                        let items = store.updateChanges.filter { $0.kind == kind }
                        if !items.isEmpty {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(kind.title)
                                        .font(.hubSerif(21))
                                        .accessibilityAddTraits(.isHeader)
                                    Spacer()
                                    Text("\(items.count)")
                                        .font(.face(.caption,.semibold).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }

                                LazyVStack(alignment: .leading, spacing: 14) {
                                    ForEach(items) { change in
                                        updateChangeCard(change)
                                    }
                                }
                            }
                        }
                    }
                }

                if !updateHistory.isEmpty {
                    updateHistorySection
                }
            }
            .frame(maxWidth: 960, alignment: .topLeading)
            .padding(.horizontal, margin)
            .padding(.top, 10)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectHidden(true, for: .top).scrollEdgeEffectStyle(.soft, for: .bottom)
        .refreshable {
            store.checkUpdates()
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            if size.width > 0 { availableWidth = size.width }
            if size.height > 0 { viewportHeight = size.height }
        }
        .toolbar {
            if !store.installed.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        HubHaptics.filterDetent()
                        store.checkUpdates()
                    } label: {
                        Image(icon: "arrow.clockwise")
                    }
                    .accessibilityLabel(L10n.string("Check for updates", table: .common))
                }
            }
        }
        .onAppear {
            store.ensureUpdatesChecked()
        }
    }

    // MARK: - Checking State (Bespoke Liquid Glass Orbital Loader, No Bottom Bar)

    private func checkingView(completed: Int, total: Int) -> some View {
        VStack(spacing: 18) {
            HubOrbitalSpinner(progress: Double(completed) / Double(max(1, total)))
            VStack(spacing: 6) {
                Text(hubLabel("checking"))
                    .font(.face(.headline,.semibold))
                Text("\(completed) / \(max(1, total))")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(reduced ? .identity : .numericText())
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Available Summary & Safe Atomic Update All

    private func updatesAvailableHeader(partial: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !primaryUpdates.isEmpty {
                HStack {
                    Spacer()
                    let onAccent = Color.hubAccentForeground(for: scheme)
                    Button {
                        store.queueAllPrimaryUpdates()
                    } label: {
                        Text(L10n.string("hub.updates.update_all", table: .settings))
                            .font(.face(.subheadline,.semibold))
                            .foregroundStyle(onAccent)
                            .padding(.horizontal, 16)
                            .frame(height: 38)
                            .hubGlassCapsule(interactive: true, tint: Color.hubAccent)
                    }
                    .buttonStyle(.plain)
                }
            }

            if partial {
                HStack(spacing: 8) {
                    Image(icon: "wifi.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(L10n.string("intelligence.hub.partial", table: .intelligence))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .hubGlassCard(cornerRadius: 14, tint: Color.orange.opacity(0.14))
            }
        }
    }

    // MARK: - Update Change Card (In-Place Morph Download + Diff)

    private func updateChangeCard(_ change: HubStore.UpdateChange) -> some View {
        let old = change.current
        let new = change.candidate
        let info = HubModelPresentation.present(new)
        let sizeDelta = new.size - old.size
        let isExpanded = expandedChangeIDs.contains(change.id)
        let beforeEst = RuntimeTuning.load(old).estimate(old, snapshot: device.snapshot)
        let afterEst = RuntimeTuning.load(old).estimate(new, snapshot: device.snapshot)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 13) {
                Button {
                    HubHaptics.selectModel()
                    onOpenDetail(new.repo)
                } label: {
                    HStack(spacing: 13) {
                        HubBrandIcon(family: info.family, size: 48)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(info.title)
                                .font(.face(.body,.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text("\(info.developer) · \(new.quant)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            let fromTag = old.quant == new.quant ? String(old.revision.prefix(7)) : old.quant
                            let toTag = old.quant == new.quant ? String(new.revision.prefix(7)) : new.quant
                            let sizeSuffix = new.digest != old.digest ? " · \(DeviceProfile.size(new.size))" : ""
                            Text("\(fromTag) → \(toTag)\(sizeSuffix)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)

                if change.kind == .revision {
                    Button {
                        HubHaptics.selectModel()
                        onOpenDetail(change.repository.id)
                    } label: {
                        Text(L10n.string("Preview", table: .common))
                            .font(.face(.caption,.semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .hubGlassCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)
                } else {
                    HubMorphDownloadButton(model: new, store: store) {
                        onOpenStudio(new)
                    }
                }
            }

            // Expandable diff details (size delta, RAM delta, license, context)
            Button {
                HubHaptics.filterDetent()
                withAnimation(reduced ? nil : .snappy(duration: 0.26)) {
                    if !expandedChangeIDs.insert(change.id).inserted {
                        expandedChangeIDs.remove(change.id)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(L10n.string("hub.updates.whats_changed", table: .settings))
                        .font(.face(.caption,.medium))
                    if sizeDelta != 0 && new.digest != old.digest {
                        Text(deltaLabel(sizeDelta))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(sizeDelta > 0 ? Color.secondary : Color.green)
                    }
                    Spacer()
                    Image(icon: "chevron.down")
                        .font(.face(.caption2,.semibold))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    Divider()
                    diffRow(
                        L10n.string("intelligence.hub.revisions", table: .intelligence),
                        String(old.revision.prefix(8)),
                        String(new.revision.prefix(8))
                    )
                    diffRow(
                        L10n.string("Size", table: .common),
                        DeviceProfile.size(old.size),
                        DeviceProfile.size(new.size)
                    )
                    if !old.adapter {
                        diffRow(
                            L10n.string("intelligence.compatibility.estimate", table: .intelligence),
                            DeviceProfile.size(beforeEst.totalBytes),
                            DeviceProfile.size(afterEst.totalBytes)
                        )
                        diffRow(
                            L10n.string("intelligence.compatibility.context", table: .intelligence),
                            HubModelPresentation.formatContext(beforeEst.context),
                            HubModelPresentation.formatContext(afterEst.context)
                        )
                    }
                    if old.license != new.license {
                        diffRow(
                            L10n.string("intelligence.hub.license", table: .intelligence),
                            old.license,
                            new.license
                        )
                    }
                    HStack(spacing: 12) {
                        Button(L10n.string("intelligence.hub.original", table: .intelligence)) {
                            HubHaptics.selectModel()
                            onOpenStudio(old)
                        }
                        .font(.face(.caption,.medium))
                        Spacer()
                        Button(L10n.string("hub.action.view_details", table: .settings)) {
                            HubHaptics.selectModel()
                            onOpenDetail(new.repo)
                        }
                        .font(.face(.caption,.medium))
                    }
                    .padding(.top, 2)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(18)
        .hubGlassCard(cornerRadius: 22)
    }

    // MARK: - Update History

    private var updateHistorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.string("hub.updates.history", table: .settings))
                .font(.hubSerif(21))
                .accessibilityAddTraits(.isHeader)

            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(updateHistory) { receipt in
                    let normalized = HubModelPresentation.normalizeName(repoID: receipt.repo)
                    let family = HubModelFamily.resolve(repo: receipt.repo)
                    HStack(spacing: 12) {
                        HubBrandIcon(family: family, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(normalized.title)
                                .font(.face(.subheadline,.semibold))
                                .lineLimit(1)
                            Text("\(receipt.file) · \(receipt.completedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let previous = receipt.previousDigest {
                            Text("\(String(previous.prefix(6))) → \(String(receipt.digest.prefix(6)))")
                                .font(.face(.caption2,design:.monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.vertical, 10)
                    if receipt.id != updateHistory.last?.id {
                        Divider().padding(.leading, 52)
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func diffRow(_ title: String, _ before: String, _ after: String) -> some View {
        HStack {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Text(before)
                    .foregroundStyle(.secondary)
                Image(icon: "arrow.forward")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Text(after)
                    .fontWeight(.semibold)
            }
            .font(.caption.monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }

    private func deltaLabel(_ bytes: Int64) -> String {
        let sign = bytes > 0 ? "+" : "−"
        return "(\(sign)\(DeviceProfile.size(abs(bytes))))"
    }

    private func lastCheckedLabel(_ date: Date) -> String {
        let rel = date.formatted(.relative(presentation: .named))
        return "\(L10n.string("hub.updates.last_checked", table: .settings)) \(rel)"
    }
}

// MARK: - Custom Liquid Glass Orbital Spinner

private struct HubOrbitalSpinner: View {
    let progress: Double
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @State private var angle: Double = 0

    var body: some View {
        let clamped = min(1, max(0, progress.isFinite ? progress : 0))
        ZStack {
            // Subtle progress track ring
            Circle()
                .stroke(Color.primary.opacity(scheme == .dark ? 0.10 : 0.08), lineWidth: 3)
                .frame(width: 44, height: 44)

            // Determinate completion arc
            if clamped > 0 {
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(
                        Color.hubAccent.opacity(0.35),
                        style: StrokeStyle(lineWidth: 3, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .frame(width: 44, height: 44)
                    .animation(reduced ? nil : .spring(response: 0.42, dampingFraction: 0.86), value: clamped)
            }

            // Continuous luminous orbital sweep
            Circle()
                .trim(from: 0.06, to: 0.34)
                .stroke(
                    AngularGradient(
                        colors: [Color.hubAccent.opacity(0.0), Color.hubAccent.opacity(0.65), Color.hubAccent],
                        center: .center,
                        startAngle: .degrees(20),
                        endAngle: .degrees(125)
                    ),
                    style: StrokeStyle(lineWidth: 3.2, lineCap: .round)
                )
                .frame(width: 44, height: 44)
                .rotationEffect(.degrees(angle))

            Image(icon: "arrow.triangle.2.circlepath")
                .font(.face(size: 16, weight: .semibold))
                .foregroundStyle(Color.hubAccent)
        }
        .frame(width: 64, height: 64)
        .hubGlassCapsule(interactive: false)
        .onAppear {
            guard !reduced else { return }
            withAnimation(.linear(duration: 1.05).repeatForever(autoreverses: false)) {
                angle = 360
            }
        }
    }
}
