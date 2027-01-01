import UIKit
import QuickLook

extension NativeWorkspace {
    func loadRoom() async throws {
        composing = false; updateDock()
        roomRefresh?.cancel(); roomRefresh = nil
        switch destination {
        case .files:
            if filesRoom == nil { filesRoom = FilesRoom(self) }
            try await filesRoom?.load()
        case .agents:
            try await loadSubagents()
        case .plugins:
            try await loadPlugins()
        case .settings:
            if settingsPage == "Skills" {
                try await loadSkills()
                restoreSettingsOffset()
                return
            }
            heading.text = L10n.string(settingsPage, table: .common); buttons([])
            switch settingsPage {
            case "Preferences": try preferencesRoom()
            case "Privacy and data": privacySettings(); return
            case "Subscription":
                let data:Object
                do { data = try await api.json("account/subscription") }
                catch {
                    try Task.checkCancellation()
                    rows = [Row(title:L10n.string("chat.native_rooms.retry", table: .chat),detail:Self.readableError(error),action:{ [weak self] in self?.reloadRoom() }),localEntry()]
                    break
                }
                try Task.checkCancellation()
                let plan = data["subscription"] as? Object
                rows = [Row(title:plan?["name"] as? String ?? "Free plan")]
                if let plan {
                    let cancel = plan["cancelAtPeriodEnd"] as? Bool ?? false
                    let action = cancel ? "resume" : "cancel"
                    rows.append(Row(title:L10n.string(cancel ? "Resume renewal" : "Cancel renewal", table: .common),action:{ self.confirm(action.capitalized+" renewal?", submit:cancel ? "Resume renewal" : "Cancel renewal", destructive:!cancel){ self.mutate("account/subscription/"+action,"POST",nil) } }))
                }
                rows += (data["invoices"] as? [Object] ?? []).map{ Row(title:($0["number"] ?? $0["id"]) as? String ?? "Invoice",detail:$0["status"] as? String ?? "") }
                rows.append(localEntry())
            case "Vault":
                if deviceRoom { try deviceVault(); break }
                let vault:Object,usage:Object
                do {
                    vault = try await api.json("vault")
                    usage = try await api.json("vault/usage")
                } catch {
                    try Task.checkCancellation()
                    rows = [offlineVaultRow()] + (archive?.backup.map(backupRows) ?? [])
                    rows.append(Row(title:L10n.string("chat.native_rooms.retry", table: .chat),detail:L10n.string("chat.native_rooms.account_vault_unavailable", table: .chat),action:{ [weak self] in self?.reloadRoom() }))
                    break
                }
                try Task.checkCancellation()
                let mode = vault["storageMode"] as? String ?? (vault["e2eeEnabled"] as? Bool == true ? L10n.string("chat.native_rooms.encrypted", table: .chat):L10n.string("chat.native_rooms.local", table: .chat))
                rows = vaultOverview(mode,"\(usage["percent"] ?? 0)%",L10n.string("chat.native_rooms.usage", table: .chat),extra:[
                    (L10n.string("chat.native_rooms.conversations", table: .chat),String(try archive?.latestThreads().filter { $0.deleted == nil && $0.locked != true }.count ?? 0)),
                    (L10n.string("chat.native_rooms.encryption", table: .chat),L10n.string(vault["e2eeEnabled"] as? Bool == true ? "On" : "Off", table: .common))
                ])
                var local = offlineVaultRow()
                local.group = ""
                rows.append(local)
                if let backup = archive?.backup { rows += backupRows(backup) }
                if self.vault.sealed(vault) {
                    let enrolled = vault["enrolled"] as? Bool == true
                    rows.append(Row(title:L10n.string(self.vault.unlocked ? "Lock vault" : enrolled ? "Unlock vault":"Set vault password", table: .common),action:{
                        self.vaultCredential(vault)
                    }))
                }
                rows.append(Row(title:L10n.string("chat.native_rooms.sync_conversations", table: .chat),action:{ self.run {
                    if let archive = self.archive { try await self.vault.sync(archive); self.status.text = "Synced" }
                } }))
            default:
                rows = accountRows()
            }
            settingsBackButton()
        default: return
        }
        table.reloadData(); refreshEmptyState()
        restoreSettingsOffset()
    }
    func configureStorage(_ providers:[Object],saved:[String:String]) {
        let names = providers.compactMap{$0["title"] as? String}
        choose("Storage connection",names){ name in
            guard let provider = providers.first(where:{$0["title"] as? String == name}),let id = provider["id"] as? String,
                  let fields = provider["fields"] as? [Object] else { return }
            let dialog = ActionPalette(name)
            for field in fields {
                let key = field["key"] as? String ?? ""
                let secure = field["secret"] as? Bool == true
                dialog.field(field["label"] as? String ?? key,value:secure ? "" : saved[key] ?? "",secure:secure)
            }
            dialog.show(in:self,submit:"Connect") { values in
                var config:[String:String] = [:]
                for (field,value) in zip(fields,values) { if let key = field["key"] as? String { config[key] = value } }
                self.mutate("files/store","PUT",["provider":id,"config":config])
            }
        }
    }
    func backupRows(_ backup:ICloudBackup) -> [Row] {
        let enabled = backup.enabled
        let title = L10n.string("chat.native_rooms.icloud_backup", table: .chat)
        var controls = [Row(title:title,detail:L10n.string(enabled ? "On":"Off", table: .common),toggle:enabled,action:{ [weak self] in
            guard let self,let index = rows.firstIndex(where:{ $0.title == title }) else { return }
            backup.setEnabled(!enabled)
            rows.replaceSubrange(index..<(index + (enabled ? 2 + ICloudBackup.Extra.allCases.count : 1)),with:backupRows(backup))
            status.text = nil
            table.reloadData()
        })]
        if enabled {
            if !backup.available {
                let paused = L10n.string("chat.native_rooms.backup_paused", table: .chat)
                controls.append(Row(title:paused,detail:backup.detail,action:{ [weak self] in
                    guard let self else { return }
                    let settings = PaletteItem(L10n.string("chat.native_rooms.check_again", table: .chat),icon:"arrow.clockwise") { [weak self] in
                        self?.reloadRoom()
                    }
                    ActionPalette(paused,detail:L10n.string("chat.native_rooms.your_data_is_on_this", table: .chat),items:[settings]).show(in:self)
                }))
            } else {
                controls.append(Row(title:L10n.string("chat.native_rooms.backup_options", table: .chat),detail:backup.detail,action:{ [weak self] in
                    guard let self else { return }
                    let actions = [
                        PaletteItem(L10n.string("chat.native_rooms.back_up_now", table: .chat),icon:"icloud.and.arrow.up") { [weak self] in self?.performBackup(backup,restore:false) },
                        PaletteItem(L10n.string("chat.native_rooms.restore_from_icloud", table: .chat),icon:"icloud.and.arrow.down") { [weak self] in self?.performBackup(backup,restore:true) }
                    ]
                    ActionPalette(title,detail:L10n.string("chat.native_rooms.restore_adds_missing_chats_and", table: .chat),items:actions).show(in:self)
                }))
            }
            for item in ICloudBackup.Extra.allCases {
                let label = L10n.string("chat.backup."+item.rawValue,table:.chat)
                controls.append(flag(label,backup.includes(item),
                    group:item == .drafts ? L10n.string("chat.backup.include",table:.chat) : nil,
                    footer:item == .device ? L10n.string("chat.backup.scope",table:.chat) : nil) {
                    backup.include(item,$0)
                })
            }
        }
        return controls
    }

    private func performBackup(_ backup:ICloudBackup,restore:Bool) {
        guard let archive else { return }
        run { [weak self] in
            guard let self else { return }
            status.text = L10n.string("chat.native_rooms.loading", table: .chat)
            do {
                try await backup.perform(restore:restore)
                try Task.checkCancellation()
                guard self.archive === archive,settingsPage == "Vault" else { return }
                if restore {
                    archive.threads = try archive.latestThreads()
                    archive.cachedPreferences = nil
                    if backup.includes(.companion) { CompanionMessages.shared.reloadAfterRestore(archive.folder.lastPathComponent) }
                    if deviceRoom { try deviceVault() }
                }
                status.text = restore ? L10n.string("chat.native_rooms.restore_complete", table: .chat) : L10n.string("chat.native_rooms.queued_for_icloud", table: .chat)
                if let index = rows.firstIndex(where:{ $0.title == L10n.string("chat.native_rooms.backup_options", table: .chat) }) {
                    rows[index].detail = backup.detail
                }
                table.reloadData()
            } catch {
                guard !Task.isCancelled else { return }
                status.text = (error as? ICloudBackup.Issue)?.message ?? L10n.string("chat.native_rooms.check_icloud_and_try_again", table: .chat)
            }
        }
    }

    func reloadRoom() { run { try await self.loadRoom() } }
    func mutate(_ path:String,_ method:String,_ body:Object?) {
        run { _ = try await self.api.json(path,method,body); try await self.loadRoom() }
    }
    func confirm(_ message:String, submit:String? = nil, destructive:Bool = true, _ perform:@escaping()->Void) {
        let command = submit ?? (message == "Sign out?" ? "Sign out" : "Confirm")
        ActionPalette(message).show(in:self,submit:command,destructive:destructive) { _ in perform() }
    }
}

extension NativeWorkspace {
    func vaultOverview(_ mode:String,_ amount:String,_ metric:String,extra:[(String,String)])->[Row] {
        ([(L10n.string("chat.native_rooms.storage", table: .chat),mode),(metric,amount)] + extra).enumerated().map { index,pair in
            Row(title:pair.0.prefix(1).localizedUppercase + pair.0.dropFirst(),group:index == 0 ? "" : nil,value:pair.1)
        }
    }
    func deviceVault() throws {
        guard let archive else { throw CocoaError(.fileNoSuchFile) }
        let count = try archive.latestThreads().filter { $0.deleted == nil && $0.locked != true }.count
        rows = vaultOverview(L10n.string("chat.native_rooms.on_this_device", table: .chat),String(count),L10n.string("chat.native_rooms.conversations", table: .chat),extra:[
                    (L10n.string("chat.native_rooms.local_models", table: .chat),DeviceProfile.size(LocalModel.installed.reduce(Int64.zero){ $0 + $1.size })),
                    (L10n.string("chat.native_rooms.skills", table: .chat),String(try DeviceSkills.read().filter { $0["enabled"] as? Bool == true }.count)+" "+L10n.string("chat.native_rooms.enabled", table: .chat).lowercased())
                ])
        var local = offlineVaultRow()
        local.group = ""
        rows.append(local)
        if let backup = archive.backup { rows += backupRows(backup) }
        if count > 0 { rows.append(
                Row(title:L10n.string("chat.workspace_preferences.export_conversations", table: .chat),action:{ [weak self] in
                    do { self?.share([try archive.exportChats(includeTrash:false)]) } catch { self?.status.text = error.localizedDescription }
                })) }
        rows.append(localEntry("Local Model Hub"))
        status.text = nil
    }
}
