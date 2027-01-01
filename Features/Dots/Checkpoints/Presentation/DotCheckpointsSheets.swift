import SwiftUI
import UIKit

// MARK: - Share Sheet Helper

struct CheckpointShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

typealias CheckpointActivitySheet = LocalFileShareSheet

// MARK: - Create Checkpoint Sheet

struct CreateCheckpointSheet: View {
    let onSave: (String, String?, DotCheckpointKind) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var label = ""
    @State private var note = ""
    @State private var kind: DotCheckpointKind = .manual

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(
                        L10n.string("checkpoints.dot_checkpoints_sheets.title_e_g_before_personality", table: .checkpoints),
                        text: $label
                    )
                    Choice(L10n.string("checkpoints.dot_checkpoints_sheets.type", table: .checkpoints), selection: $kind, named: true) {
                        Text(DotCheckpointKind.manual.title).tag(DotCheckpointKind.manual)
                        Text(DotCheckpointKind.milestone.title).tag(DotCheckpointKind.milestone)
                    }
                    TextField(
                        L10n.string("checkpoints.dot_checkpoints_sheets.why_capture_this_moment_optional", table: .checkpoints),
                        text: $note,
                        axis: .vertical
                    )
                    .lineLimit(3...6)
                } header: {
                    Text(L10n.string("checkpoints.dot_checkpoints_sheets.checkpoint_details", table: .checkpoints))
                }
            }
            .navigationTitle(L10n.string("checkpoints.dot_checkpoints_sheets.new_checkpoint", table: .checkpoints))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("checkpoints.dot_checkpoints_sheets.cancel", table: .checkpoints)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("checkpoints.dot_checkpoints_sheets.capture", table: .checkpoints)) {
                        onSave(label, note.isEmpty ? nil : note, kind)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

// MARK: - Semantic Diff Sheet

struct CheckpointDiffSheet: View {
    let from: DotCheckpointManifest
    let to: DotCheckpointManifest
    let diff: DotCheckpointSemanticDiff
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section(L10n.string("checkpoints.dot_checkpoints_sheets.evolution_summary", table: .checkpoints)) {
                    HStack {
                        Text("v\(from.version)")
                            .font(.face(.subheadline,.semibold).monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                        Image(icon: "arrow.right")
                            .font(.face(.caption,.semibold))
                            .foregroundStyle(.secondary)
                        Text("v\(to.version)")
                            .font(.face(.subheadline,.semibold).monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color(TideTheme.controlAccent.color).opacity(0.18), in: Capsule())
                            .foregroundStyle(Color(TideTheme.controlAccent.color))
                        Spacer()
                        Text(to.createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(diff.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if !diff.personalityDeltas.isEmpty || diff.toneChanged != nil {
                    Section(L10n.string("checkpoints.dot_checkpoints_sheets.personality_evolution", table: .checkpoints)) {
                        if let tone = diff.toneChanged {
                            HStack {
                                Text(L10n.string("checkpoints.dot_checkpoints_sheets.tone", table: .checkpoints))
                                Spacer()
                                Text("\(tone.from.capitalized) → \(tone.to.capitalized)")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        ForEach(diff.personalityDeltas) { axis in
                            HStack {
                                Text(axis.axisName)
                                Spacer()
                                Text("\(axis.before) → \(axis.after)")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(axis.delta > 0 ? "+\(axis.delta)" : "\(axis.delta)")
                                    .font(.face(.caption,.semibold).monospacedDigit())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background((axis.delta > 0 ? Color.green : Color.orange).opacity(0.16), in: Capsule())
                                    .foregroundStyle(axis.delta > 0 ? .green : .orange)
                            }
                        }
                    }
                }

                if let avatar = diff.avatarChanged {
                    Section(L10n.string("checkpoints.dot_checkpoints_sheets.appearance", table: .checkpoints)) {
                        HStack {
                            Text(L10n.string("checkpoints.dot_checkpoints_sheets.character", table: .checkpoints))
                            Spacer()
                            Text("\(avatar.from) → \(avatar.to)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !diff.memoriesAdded.isEmpty || !diff.memoriesRemoved.isEmpty || !diff.memoriesModified.isEmpty {
                    Section(L10n.string("checkpoints.dot_checkpoints_sheets.memory_changes", table: .checkpoints)) {
                        ForEach(diff.memoriesAdded) { item in
                            Label(item.text, icon: "plus.circle.fill")
                                .foregroundStyle(.green)
                        }
                        ForEach(diff.memoriesRemoved) { item in
                            Label(item.text, icon: "minus.circle.fill")
                                .foregroundStyle(.red)
                        }
                        ForEach(diff.memoriesModified, id: \.after.id) { pair in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(pair.before.text)
                                    .strikethrough()
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(pair.after.text)
                                    .font(.subheadline)
                            }
                        }
                    }
                }

                if !diff.skillsAdded.isEmpty || !diff.skillsRemoved.isEmpty {
                    Section(L10n.string("checkpoints.dot_checkpoints_sheets.skills_tools", table: .checkpoints)) {
                        ForEach(diff.skillsAdded, id: \.self) { s in
                            Label(s, icon: "plus.circle").foregroundStyle(.green)
                        }
                        ForEach(diff.skillsRemoved, id: \.self) { s in
                            Label(s, icon: "minus.circle").foregroundStyle(.red)
                        }
                    }
                }

                if let goal = diff.goalChanged {
                    Section(L10n.string("checkpoints.dot_checkpoints_sheets.active_goal", table: .checkpoints)) {
                        VStack(alignment: .leading, spacing: 4) {
                            if !goal.from.isEmpty {
                                Text(goal.from).strikethrough().font(.caption).foregroundStyle(.secondary)
                            }
                            Text(goal.to.isEmpty ? L10n.string("checkpoints.dot_checkpoints_sheets.cleared", table: .checkpoints) : goal.to)
                                .font(.subheadline)
                        }
                    }
                }
            }
            .navigationTitle(L10n.string("checkpoints.dot_checkpoints_sheets.compare_versions", table: .checkpoints))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("checkpoints.dot_checkpoints_sheets.done", table: .checkpoints)) { dismiss() }
                }
            }
        }
    }
}

// MARK: - Restore Plan Sheet

struct CheckpointRestorePlanSheet: View {
    @State var model: DotCheckpointsViewModel
    let target: DotCheckpointManifest
    @Environment(\.dismiss) private var dismiss
    @State private var selectedDomains: Set<DotCheckpointDomain> = DotCheckpointDomain.allSet
    @State private var confirmExecute = false

    private var plan: DotCheckpointRestorePlan? {
        model.buildRestorePlan(target: target, domains: selectedDomains)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.string("checkpoints.dot_checkpoints_sheets.restore_scope", table: .checkpoints)) {
                    HStack(spacing: 8) {
                        scopePill(
                            title: L10n.string("checkpoints.dot_checkpoints_sheets.full_state", table: .checkpoints),
                            active: selectedDomains == DotCheckpointDomain.allSet
                        ) {
                            TouchFeedback.shared.play(.detent)
                            selectedDomains = DotCheckpointDomain.allSet
                        }
                        scopePill(
                            title: L10n.string("checkpoints.dot_checkpoints_sheets.personality", table: .checkpoints),
                            active: selectedDomains == DotCheckpointDomain.personalityOnly
                        ) {
                            TouchFeedback.shared.play(.detent)
                            selectedDomains = DotCheckpointDomain.personalityOnly
                        }
                        scopePill(
                            title: L10n.string("checkpoints.dot_checkpoints_sheets.memory", table: .checkpoints),
                            active: selectedDomains == DotCheckpointDomain.memoryOnly
                        ) {
                            TouchFeedback.shared.play(.detent)
                            selectedDomains = DotCheckpointDomain.memoryOnly
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                }

                if let plan {
                    Section(L10n.string("checkpoints.dot_checkpoints_sheets.what_will_change", table: .checkpoints)) {
                        if plan.willModify.isEmpty {
                            Text(L10n.format("checkpoints.dot_checkpoints_sheets.selected_domains_already_match_v", table: .checkpoints, String(describing: target.version)))
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(plan.willModify) { change in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(change.domain.title).font(.face(.subheadline,.semibold))
                                    Text(change.description).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        ForEach(plan.willDelete, id: \.self) { item in
                            Label(item, icon: "exclamationmark.triangle")
                                .font(.subheadline)
                                .foregroundStyle(.orange)
                        }
                        ForEach(plan.migrationNotes, id: \.self) { note in
                            Label(note, icon: "arrow.triangle.swap")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section(L10n.string("checkpoints.dot_checkpoints_sheets.safety_guarantees", table: .checkpoints)) {
                        Label(
                            L10n.string("checkpoints.dot_checkpoints_sheets.a_pre_restore_safety_checkpoint", table: .checkpoints),
                            icon: "shield.lefthalf.filled"
                        )
                        .font(.caption)
                        ForEach(plan.excludedNonRollbackable, id: \.self) { item in
                            Text("• " + item)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section(L10n.string("checkpoints.dot_checkpoints_sheets.customize_domains", table: .checkpoints)) {
                    ForEach(DotCheckpointDomain.allCases, id: \.self) { domain in
                        Toggle(isOn: Binding(
                            get: { selectedDomains.contains(domain) },
                            set: { on in
                                TouchFeedback.shared.play(.detent)
                                if on { selectedDomains.insert(domain) } else { selectedDomains.remove(domain) }
                            }
                        )) {
                            Label(domain.title, icon: domain.symbol)
                        }
                    }
                }
            }
            .navigationTitle(L10n.format("checkpoints.dot_checkpoints_sheets.restore_to_v", table: .checkpoints, String(describing: target.version)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("checkpoints.dot_checkpoints_sheets.cancel", table: .checkpoints)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("checkpoints.dot_checkpoints_sheets.restore", table: .checkpoints)) {
                        confirmExecute = true
                    }
                    .fontWeight(.semibold)
                    .disabled(selectedDomains.isEmpty || plan?.isCompatible != true)
                }
            }
            .confirmationDialog(
                L10n.format("checkpoints.dot_checkpoints_sheets.restore_dot_to_v", table: .checkpoints, String(describing: target.version)),
                isPresented: $confirmExecute,
                titleVisibility: .visible
            ) {
                Button(L10n.string("checkpoints.dot_checkpoints_sheets.execute_atomic_restore", table: .checkpoints), role: .destructive) {
                    if let plan {
                        model.executeRestore(plan: plan)
                        dismiss()
                    }
                }
            } message: {
                Text(L10n.string("checkpoints.dot_checkpoints_sheets.your_current_state_will_be", table: .checkpoints))
            }
        }
    }

    private func scopePill(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.face(size: 13, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(
                    active ? Color(TideTheme.controlAccent.color) : Color(TideTheme.floating.color),
                    in: Capsule()
                )
                .foregroundStyle(active ? Color.white : Color(TideTheme.ink.color))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Fork Sheet

struct CheckpointForkSheet: View {
    let target: DotCheckpointManifest
    let onFork: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L10n.string("checkpoints.dot_checkpoints_sheets.new_dot_name", table: .checkpoints), text: $name)
                } header: {
                    Text(L10n.format("checkpoints.dot_checkpoints_sheets.fork_from_v", table: .checkpoints, String(describing: target.version)))
                }
            }
            .navigationTitle(L10n.string("checkpoints.dot_checkpoints_sheets.fork_dot", table: .checkpoints))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("checkpoints.dot_checkpoints_sheets.cancel", table: .checkpoints)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("checkpoints.dot_checkpoints_sheets.create_fork", table: .checkpoints)) {
                        onFork(name)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

// MARK: - Backup & Sync Settings Sheet

struct CheckpointSettingsSheet: View {
    @State var model: DotCheckpointsViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(
                        L10n.string("checkpoints.dot_checkpoints_sheets.cloud_checkpoint_backup", table: .checkpoints),
                        isOn: Binding(
                            get: { model.cloudBackupAuthorized },
                            set: { model.toggleCloudBackup($0) }
                        )
                    )
                    if model.cloudBackupAuthorized {
                        Button {
                            Task { await model.syncNow() }
                        } label: {
                            HStack {
                                Label(L10n.string("checkpoints.dot_checkpoints_sheets.sync_checkpoints_now", table: .checkpoints), icon: "arrow.triangle.2.circlepath")
                                Spacer()
                                if model.syncing { ProgressView() }
                            }
                        }
                    }
                }

                Section(L10n.string("checkpoints.dot_checkpoints_sheets.storage_maintenance", table: .checkpoints)) {
                    Button {
                        model.compactStorage()
                    } label: {
                        Label(L10n.string("checkpoints.dot_checkpoints_sheets.compact_older_automatic_snapshots", table: .checkpoints), icon: "archivebox")
                    }
                }
            }
            .navigationTitle(L10n.string("checkpoints.dot_checkpoints_sheets.backup_sync", table: .checkpoints))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("checkpoints.dot_checkpoints_sheets.done", table: .checkpoints)) { dismiss() }
                }
            }
        }
    }
}

// MARK: - Advanced Details Sheet (Engineering & Cryptographic Telemetry)

struct CheckpointAdvancedDetailsSheet: View {
    let manifest: DotCheckpointManifest
    let groupedVersions: [DotCheckpointManifest]
    let totalBlobCount: Int
    let events: [DotCheckpointEventRecord]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section(L10n.string("checkpoints.dot_checkpoints_sheets.snapshot_identity", table: .checkpoints)) {
                    detailRow(L10n.string("checkpoints.dot_checkpoints_sheets.version", table: .checkpoints), "v\(manifest.version)")
                    detailRow(L10n.string("checkpoints.dot_checkpoints_sheets.branch", table: .checkpoints), manifest.branchName)
                    detailRow(L10n.string("checkpoints.dot_checkpoints_sheets.state_hash_sha_256", table: .checkpoints), String(manifest.stateHash.prefix(24)) + "…")
                    detailRow(L10n.string("checkpoints.dot_checkpoints_sheets.schema_version", table: .checkpoints), "v\(manifest.schemaVersion)")
                    detailRow(
                        L10n.string("checkpoints.dot_checkpoints_sheets.encryption", table: .checkpoints),
                        "AES-256-GCM · Keychain"
                    )
                    detailRow(
                        L10n.string("checkpoints.dot_checkpoints_sheets.cloud_status", table: .checkpoints),
                        manifest.isCloudBackedUp
                            ? L10n.string("checkpoints.dot_checkpoints_sheets.backed_up", table: .checkpoints)
                            : L10n.string("checkpoints.dot_checkpoints_sheets.local_only", table: .checkpoints)
                    )
                }

                Section(L10n.string("checkpoints.dot_checkpoints_sheets.content_addressed_storage_cas", table: .checkpoints)) {
                    detailRow(L10n.string("checkpoints.dot_checkpoints_sheets.total_cas_blocks_on_disk", table: .checkpoints), "\(totalBlobCount)")
                    detailRow(L10n.string("checkpoints.dot_checkpoints_sheets.domains_in_snapshot", table: .checkpoints), "\(manifest.blobHashes.count)")
                    if let delta = manifest.deltaFromParent {
                        detailRow(L10n.string("checkpoints.dot_checkpoints_sheets.changed_domains", table: .checkpoints), "\(delta.changedDomains.count)")
                        detailRow(L10n.string("checkpoints.dot_checkpoints_sheets.new_blocks_written", table: .checkpoints), "\(delta.newBlobCount)")
                        detailRow(L10n.string("checkpoints.dot_checkpoints_sheets.deduplicated_blocks_reused", table: .checkpoints), "\(delta.reusedBlobCount)")
                    }
                }

                Section(L10n.string("checkpoints.dot_checkpoints_sheets.runtime_dependencies", table: .checkpoints)) {
                    detailRow(L10n.string("checkpoints.dot_checkpoints_sheets.model_route", table: .checkpoints), manifest.dependencyManifest.modelRoute)
                    if let modelId = manifest.dependencyManifest.modelIdentifier {
                        detailRow(L10n.string("checkpoints.dot_checkpoints_sheets.model", table: .checkpoints), modelId)
                    }
                    detailRow(L10n.string("checkpoints.dot_checkpoints_sheets.app_version", table: .checkpoints), manifest.dependencyManifest.appVersion)
                    detailRow(L10n.string("checkpoints.dot_checkpoints_sheets.skill_package", table: .checkpoints), "v\(manifest.dependencyManifest.skillPackageVersion)")
                }

                if groupedVersions.count > 1 {
                    Section(L10n.format("checkpoints.dot_checkpoints_sheets.grouped_identical_captures", table: .checkpoints, String(describing: groupedVersions.count))) {
                        ForEach(groupedVersions) { item in
                            HStack {
                                Text("v\(item.version)")
                                    .font(.face(.subheadline,.semibold).monospacedDigit())
                                Text(item.kind.title)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(item.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if !events.isEmpty {
                    Section(L10n.string("checkpoints.dot_checkpoints_sheets.versioned_event_journal", table: .checkpoints)) {
                        ForEach(events.prefix(15)) { event in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(event.type.rawValue)
                                        .font(.face(.caption,.semibold).monospaced())
                                    Spacer()
                                    Text(event.timestamp.formatted(date: .omitted, time: .shortened))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Text(event.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(L10n.string("checkpoints.dot_checkpoints_sheets.advanced_details", table: .checkpoints))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("checkpoints.dot_checkpoints_sheets.done", table: .checkpoints)) { dismiss() }
                }
            }
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.subheadline.monospacedDigit())
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }
}
