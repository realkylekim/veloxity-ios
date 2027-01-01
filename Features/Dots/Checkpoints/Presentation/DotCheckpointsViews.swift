import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Root Time Machine View

struct DotCheckpointsRootView: View {
    @Bindable var model: DotCheckpointsViewModel
    let onClose: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        ZStack {
            if model.items.isEmpty {
                CheckpointWelcomeView(model: model)
                    .padding(.top, 52)
            } else {
                TimeMachineMetalBackdropRepresentable(
                    proxy: model.backdropProxy,
                    accentColor: model.activeAccentUIColor,
                    progress: model.navigation.continuousProgress,
                    velocity: 0,
                    vanishingPoint: TimeMachineCamera().vanishingPoint(isWideCanvas: sizeClass == .regular)
                )
                .ignoresSafeArea()

                // 2. Full-screen virtualized 3D glass window stack + optical Rack Focus.
                TimeMachineSpatialStackRepresentable(
                    items: model.items,
                    navigation: model.navigation,
                    onTapForeground: { item in
                        model.restoreTarget = item.manifest
                    }
                )
                .ignoresSafeArea()

                // 3. Unified Precision Vernier Timeline anchored at trailing edge.
                HStack {
                    Spacer(minLength: 0)
                    TimeMachineTimelineRail(
                        items: model.items,
                        navigation: model.navigation
                    )
                    .frame(width: sizeClass == .regular ? 116 : 86)
                    .padding(.top, 64)
                    .padding(.bottom, 78)
                }
            }

            // 4. Minimal native Liquid Glass chrome & bottom action dock.
            VStack(spacing: 0) {
                topChromeBar
                Spacer(minLength: 0)
                if !model.items.isEmpty {
                    bottomControlDock
                }
            }
        }
        .onAppear {
            TimeMachineHaptics.shared.prepare()
            model.reload(preservingFocus: true)
        }
        .sheet(isPresented: $model.showingCreateSheet) {
            CreateCheckpointSheet { label, note, kind in
                model.captureSnapshot(label: label, note: note, kind: kind)
            }
        }
        .sheet(item: $model.diffPresentation) { pair in
            CheckpointDiffSheet(from: pair.from, to: pair.to, diff: pair.diff)
        }
        .sheet(item: $model.restoreTarget) { target in
            CheckpointRestorePlanSheet(model: model, target: target)
        }
        .sheet(item: $model.forkTarget) { target in
            CheckpointForkSheet(target: target) { newName in
                model.forkCheckpoint(target, newName: newName)
            }
        }
        .sheet(item: $model.advancedTarget) { target in
            CheckpointAdvancedDetailsSheet(
                manifest: target,
                groupedVersions: model.groupedVersions(for: target),
                totalBlobCount: model.totalBlobCount,
                events: model.events
            )
        }
        .sheet(item: $model.shareItem) { share in
            CheckpointActivitySheet(url: share.url)
        }
        .sheet(isPresented: $model.showingSettingsSheet) {
            CheckpointSettingsSheet(model: model)
        }
        .fileImporter(
            isPresented: $model.showingImportPicker,
            allowedContentTypes: [.data, .json],
            onCompletion: { result in
                if case .success(let url) = result {
                    model.importCheckpoint(from: url)
                }
            }
        )
        .alert(
            L10n.string("checkpoints.dot_checkpoints.remove", table: .checkpoints),
            isPresented: Binding(
                get: { model.deletionTarget != nil },
                set: { if !$0 { model.deletionTarget = nil } }
            ),
            presenting: model.deletionTarget
        ) { target in
            Button(L10n.string("checkpoints.dot_checkpoints.remove", table: .checkpoints), role: .destructive) {
                model.deleteCheckpoint(target)
            }
            Button(L10n.string("checkpoints.dot_checkpoints_sheets.cancel", table: .checkpoints), role: .cancel) {}
        } message: { target in
            Text(L10n.format(
                "checkpoints.dot_checkpoints.remove_confirmation", table: .checkpoints,
                String(target.version), target.label.isEmpty ? target.kind.title : target.label
            ))
        }
        .alert(
            L10n.string("checkpoints.dot_checkpoints_sheets.storage_maintenance", table: .checkpoints),
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )
        ) {
            Button(L10n.string("checkpoints.dot_checkpoints_sheets.done", table: .checkpoints), role: .cancel) {
                model.errorMessage = nil
            }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    // MARK: - Top Minimal Chrome

    private var topChromeBar: some View {
        let isDark = colorScheme == .dark
        return ZStack {
            Text(L10n.string("checkpoints.dot_checkpoints.time_machine", table: .checkpoints))
                .font(.face(.subheadline,.semibold))
                .foregroundStyle(isDark ? Color.white.opacity(0.84) : Color.black.opacity(0.78))
                .lineLimit(1)

            HStack(spacing: 10) {
                if let onClose {
                    Button(action: onClose) {
                        Image(icon: "chevron.backward")
                            .font(.face(size: 13.5, weight: .semibold))
                            .foregroundStyle(isDark ? Color.white.opacity(0.90) : Color.black.opacity(0.82))
                            .frame(width: 36, height: 36)
                    }
                    .accessibilityLabel(L10n.string("Back", table: .common))
                    .applyLiquidGlass(in: Circle(), reduceTransparency: reduceTransparency)
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    if model.branches.count > 1 {
                            Image(icon: "arrow.triangle.branch")
                                .font(.face(size: 13.5, weight: .semibold))
                                .foregroundStyle(isDark ? Color.white.opacity(0.90) : Color.black.opacity(0.82))
                                .frame(width: 36, height: 36)
                        .applyLiquidGlass(in: Circle(), reduceTransparency: reduceTransparency)
                        .unfolds(L10n.string("checkpoints.dot_checkpoints.branches", table: .checkpoints),
                                 selection: Binding(get: { model.selectedBranchId }, set: { model.selectedBranchId = $0; model.reload(preservingFocus: false) })) {
                            Text(L10n.string("checkpoints.dot_checkpoints.all_branches", table: .checkpoints)).tag(UUID?.none)
                            ForEach(model.branches) { Text($0.name).tag(Optional($0.id)) }
                        }
                    }

                    Menu {
                        if let target = model.selectedManifest {
                            Button {
                                model.advancedTarget = target
                            } label: {
                                Label(
                                    L10n.string("checkpoints.dot_checkpoints_sheets.advanced_details", table: .checkpoints),
                                    icon: "info.circle"
                                )
                            }
                            Button {
                                model.openCompareForSelected()
                            } label: {
                                Label(
                                    L10n.string("checkpoints.dot_checkpoints.compare", table: .checkpoints),
                                    icon: "arrow.left.arrow.right"
                                )
                            }
                            .disabled(model.manifests.count < 2)

                            Button {
                                model.forkTarget = target
                            } label: {
                                Label(
                                    L10n.string("checkpoints.dot_checkpoints.fork", table: .checkpoints),
                                    icon: "arrow.triangle.branch"
                                )
                            }

                            Button {
                                model.exportSelectedCheckpoint()
                            } label: {
                                Label(
                                    L10n.string("checkpoints.dot_checkpoints.export_snapshot_vxcheckpoint", table: .checkpoints),
                                    icon: "square.and.arrow.up"
                                )
                            }
                            Divider()
                        }

                        Button {
                            model.showingImportPicker = true
                        } label: {
                            Label(
                                L10n.string("checkpoints.dot_checkpoints.import_snapshot", table: .checkpoints),
                                icon: "square.and.arrow.down"
                            )
                        }

                        Button {
                            model.showingSettingsSheet = true
                        } label: {
                            Label(
                                L10n.string("checkpoints.dot_checkpoints.backup_sync_settings", table: .checkpoints),
                                icon: "icloud.and.arrow.up"
                            )
                        }
                        if model.selectedManifest != nil {
                            Divider()
                            Button(role: .destructive) {
                                model.requestRemoval()
                            } label: {
                                Label(L10n.string("checkpoints.dot_checkpoints.remove", table: .checkpoints), icon: "trash")
                            }
                            .disabled(model.syncing)
                        }
                    } label: {
                        Image(icon: "ellipsis")
                            .font(.face(size: 14, weight: .semibold))
                            .foregroundStyle(isDark ? Color.white.opacity(0.90) : Color.black.opacity(0.82))
                            .frame(width: 36, height: 36)
                    }
                    .accessibilityLabel(L10n.string("accessibility.dot_checkpoints.more", table: .accessibility))
                    .applyLiquidGlass(in: Circle(), reduceTransparency: reduceTransparency)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    // MARK: - Bottom Liquid Glass Control Dock

    private var bottomControlDock: some View {
        let isDark = colorScheme == .dark
        let subtleHighlight = isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)

        return HStack(spacing: 4) {
            Button {
                model.showingCreateSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(icon: "camera.aperture")
                        .font(.face(size: 13.5, weight: .medium))
                    Text(L10n.string("checkpoints.dot_checkpoints_sheets.capture", table: .checkpoints))
                        .font(.face(.subheadline,.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(isDark ? Color.white.opacity(0.94) : Color.black.opacity(0.88))
                .padding(.horizontal, 13)
                .padding(.vertical, 8.5)
                .background(subtleHighlight, in: Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .fixedSize()

            if let target = model.selectedManifest {
                Button {
                    model.restoreTarget = target
                } label: {
                    HStack(spacing: 5) {
                        Image(icon: "arrow.uturn.backward")
                            .font(.face(size: 13, weight: .medium))
                        Text(L10n.string("checkpoints.dot_checkpoints_sheets.restore", table: .checkpoints))
                            .font(.face(.subheadline,.medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isDark ? Color.white.opacity(0.88) : Color.black.opacity(0.82))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8.5)
                }
                .buttonStyle(.plain)
                .fixedSize()

                if model.manifests.count > 1 {
                    Button {
                        model.openCompareForSelected()
                    } label: {
                        Image(icon: "arrow.left.arrow.right")
                            .font(.face(size: 13.5, weight: .medium))
                            .foregroundStyle(isDark ? Color.white.opacity(0.78) : Color.black.opacity(0.72))
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.string("checkpoints.dot_checkpoints.compare", table: .checkpoints))
                }

                Button {
                    model.forkTarget = target
                } label: {
                    Image(icon: "arrow.triangle.branch")
                        .font(.face(size: 13.5, weight: .medium))
                        .foregroundStyle(isDark ? Color.white.opacity(0.78) : Color.black.opacity(0.72))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("checkpoints.dot_checkpoints.fork", table: .checkpoints))

                Button {
                    model.exportSelectedCheckpoint()
                } label: {
                    Image(icon: "square.and.arrow.up")
                        .font(.face(size: 13.5, weight: .medium))
                        .foregroundStyle(isDark ? Color.white.opacity(0.78) : Color.black.opacity(0.72))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("accessibility.inline_plugin.share", table: .accessibility))
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .applyLiquidGlass(in: Capsule(style: .continuous), reduceTransparency: reduceTransparency, interactive: true)
        .shadow(color: Color.black.opacity(isDark ? 0.34 : 0.12), radius: 14, y: 5)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }
}

// MARK: - First checkpoint

private struct CheckpointWelcomeView: View {
    let model: DotCheckpointsViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var unfolded = false

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 24) {
                    portraitStack
                    VStack(spacing: 10) {
                        Text(L10n.format("checkpoints.dot_checkpoints.begin_s_timeline", table: .checkpoints, model.dotName))
                            .font(.face(.title2,.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text(L10n.string("checkpoints.dot_checkpoints.capture_dot_s_personality_memories", table: .checkpoints))
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                    VStack(spacing: 8) {
                        Button {
                            model.showingCreateSheet = true
                        } label: {
                            Label(L10n.string("checkpoints.dot_checkpoints.create_first_checkpoint", table: .checkpoints),
                                  icon: "camera.aperture")
                                .font(.headline)
                                .foregroundStyle(Color(uiColor: .systemBackground))
                                .padding(.horizontal, 20)
                                .padding(.vertical, 14)
                                .background(Color(uiColor: .label), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("checkpoints.createFirst")
                        if model.selectedBranchId != nil {
                            Button(L10n.string("checkpoints.dot_checkpoints.all_branches", table: .checkpoints)) {
                                model.selectedBranchId = nil
                                model.reload(preservingFocus: false)
                            }
                            .frame(minHeight: 44)
                        } else {
                            Button {
                                model.showingImportPicker = true
                            } label: {
                                Label(L10n.string("checkpoints.dot_checkpoints.import_snapshot", table: .checkpoints),
                                      icon: "square.and.arrow.down")
                                    .frame(minHeight: 44)
                            }
                        }
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
    }

    private var portraitStack: some View {
        let accent = Color(uiColor: DotCheckpointKind.manual.accent.color)
        return ZStack {
            ForEach([-1, 1], id: \.self) { side in
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(accent.opacity(0.09))
                    .overlay(RoundedRectangle(cornerRadius: 24).stroke(accent.opacity(0.18)))
                    .frame(width: 108, height: 122)
                    .rotationEffect(.degrees(unfolded ? Double(side) * 13 : 0))
                    .offset(x: unfolded ? CGFloat(side) * 26 : 0, y: 6)
            }
            Image(uiImage: model.portrait ?? BotProfile.current.avatar(size: 112))
                .resizable().scaledToFit()
                .frame(width: 86, height: 86)
                .clipShape(Circle())
                .frame(width: 108, height: 122)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24))
                .overlay(RoundedRectangle(cornerRadius: 24).stroke(accent.opacity(0.24)))
                .shadow(color: accent.opacity(0.14), radius: 12, y: 6)
                .overlay(alignment: .bottomTrailing) {
                    Image(icon: "clock.arrow.circlepath")
                        .font(.face(size: 18, weight: .semibold))
                        .foregroundStyle(accent)
                        .frame(width: 38, height: 38)
                        .background(Color(uiColor: .systemBackground), in: Circle())
                        .offset(x: 5, y: 5)
                }
        }
        .frame(height: 158)
        .accessibilityHidden(true)
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.45)) { unfolded = true }
        }
    }
}

// MARK: - Native Liquid Glass View Modifier

private extension View {
    @ViewBuilder
    func applyLiquidGlass<S: Shape>(
        in shape: S,
        reduceTransparency: Bool,
        interactive: Bool = false
    ) -> some View {
        if #available(iOS 26.0, *), !reduceTransparency {
            if interactive {
                self.glassEffect(.regular.interactive(), in: shape)
            } else {
                self.glassEffect(.regular, in: shape)
            }
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
    }
}
