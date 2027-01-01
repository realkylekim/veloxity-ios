import SafariServices
import UIKit

private func nextWords(_ key:String) -> String { L10n.string("settings.next." + key, table:.settings) }

extension NativeWorkspace {
    private var loadingRow:Row { Row(title:L10n.string("settings.account_settings.loading", table:.settings)) }

    static func serverDate(_ raw:Any?) -> Date? {
        guard let value = raw as? String else { return nil }
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        return format.date(from:value) ?? ISO8601DateFormatter().date(from:value)
    }

    // MARK: Appearance

    func applyAppearance(_ option:String) {
        DisplayOptions.appearance = option
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows where window.rootViewController is HomeController || window === view.window {
                window.overrideUserInterfaceStyle = DisplayOptions.style
            }
        }
    }

    func appearanceSettings() {
        let sample = ReplySampleCell()
        let theme = TileCell(group:nextWords("theme"),tiles:[
            .init(id:"System",name:L10n.string("System", table:.common),face:TileCell.both),
            .init(id:"Light",name:L10n.string("Light", table:.common),face:{ TileCell.page(dark:false) }),
            .init(id:"Dark",name:L10n.string("Dark", table:.common),face:{ TileCell.page(dark:true) })
        ],selected:DisplayOptions.appearance) { [weak self] in self?.applyAppearance($0) }
        let face = TileCell(group:nextWords("font"),tiles:[
            .init(id:"serif",name:nextWords("font.serif"),face:{ TileCell.letters(.serif) }),
            .init(id:"sans",name:nextWords("font.sans"),face:{ TileCell.letters(.sans) })
        ],selected:ReplyType.face.rawValue) { [weak sample] id in
            ReplyType.face = ReplyType.Face(rawValue:id) ?? .serif
            sample?.refresh()
        }
        let accent = AccentCell {}
        let size = ReplySizeCell { [weak sample] in sample?.refresh() }
        // The cells keep their own state, so scrolling never rebuilds them.
        showSettings("Appearance",[
            Row(title:nextWords("sample"),roomCell:{ sample }),
            Row(title:nextWords("theme"),roomCell:{ theme }),
            Row(title:L10n.string("Accent color", table:.common),roomCell:{ accent }),
            Row(title:nextWords("font"),roomCell:{ face }),
            Row(title:nextWords("size"),roomCell:{ size })
        ])
    }

    // MARK: Privacy and data

    private var onlineAccount:Bool { archive != nil && !localSettings && !deviceRoom }

    func privacySettings() {
        let page = "Privacy and data"
        guard onlineAccount else { showSettings(page,conversationDataRows()); return }
        if settingsPage != page || settingsPosition != nil { showSettings(page,[loadingRow]) }
        let api = api
        run { [weak self] in
            async let stored = try? api.json("account/data")
            async let vault = try? api.json("vault")
            let (online,prefs) = await (stored,vault)
            try Task.checkCancellation()
            guard let self, settingsPage == page else { return }
            var items:[Row] = []
            if let records = online?["stored"] as? [Object] {
                items += storedRows(records)
            } else {
                items.append(Row(title:L10n.string("settings.dot_watch_app.retry", table:.settings),detail:L10n.string("chat.native_workspace.check_your_connection_and_try", table:.chat),
                                 action:{ [weak self] in self?.privacySettings() },group:nextWords("stored")))
            }
            if let prefs {
                items.append(vaultFlag("improveModel",nextWords("improve"),note:nextWords("improve.note"),prefs,group:nextWords("use")))
                items.append(vaultFlag("personalize",nextWords("personal"),note:nextWords("personal.note"),prefs))
            }
            showSettings(page,items + conversationDataRows())
        }
    }

    private func storedRows(_ records:[Object]) -> [Row] {
        func amount(_ kind:String) -> (Int,String) {
            let record = records.first { $0["kind"] as? String == kind }
            let count = record?["items"] as? Int ?? 0
            guard count > 0 else { return (0,nextWords("nothing")) }
            let bytes = ByteCountFormatter.string(fromByteCount:Int64(record?["bytes"] as? Int ?? 0),countStyle:.file)
            return (count,"\(count.formatted()) (\(bytes))")
        }
        let journal = amount("journal"), checkpoints = amount("checkpoints")
        var rows = [
            Row(title:L10n.string("chat.native_rooms.conversations", table:.chat),action:{ [weak self] in self?.openSettingsPanel("Vault") },
                group:nextWords("stored"),value:amount("conversations").1),
            Row(title:L10n.string("Shared links", table:.common),action:{ [weak self] in self?.sharedLinks() },value:amount("shares").1),
            Row(title:nextWords("journal"),value:journal.1),
            Row(title:nextWords("checkpoints"),footer:nextWords("stored.footer"),value:checkpoints.1)
        ]
        if journal.0 + checkpoints.0 > 0 {
            rows.append(Row(title:nextWords("erase"),action:{ [weak self] in
                guard let self else { return }
                confirm(nextWords("erase.confirm"),submit:"Delete") { [weak self] in
                    self?.run { [weak self] in
                        guard let self else { return }
                        for kind in ["journal","checkpoints"] { _ = try await api.json("account/data/" + kind,"DELETE") }
                        TouchFeedback.shared.play(.delete)
                        privacySettings()
                    }
                }
            },group:"",footer:nextWords("erase.footer"),destructive:true))
        }
        return rows
    }

    /// A choice kept by the account. The switch returns if the server refuses it.
    private func vaultFlag(_ key:String,_ title:String,note:String,_ vault:Object,group:String? = nil) -> Row {
        let on = vault[key] as? Bool ?? false
        return Row(title:title,detail:L10n.string(on ? "On" : "Off", table:.common),toggle:on,action:{ [weak self] in
            guard let self, let index = rows.firstIndex(where:{ $0.title == title }), let current = rows[index].toggle else { return }
            func set(_ value:Bool) {
                guard settingsPage == "Privacy and data", let index = rows.firstIndex(where:{ $0.title == title }) else { return }
                rows[index].toggle = value
                rows[index].detail = L10n.string(value ? "On" : "Off", table:.common)
                updateVisibleSwitch(at:index)
            }
            set(!current)
            var body:Object = ["e2eeEnabled":vault["e2eeEnabled"] as? Bool ?? true]
            for (name,label) in [("improveModel",nextWords("improve")),("personalize",nextWords("personal"))] {
                body[name] = rows.first { $0.title == label }?.toggle ?? (vault[name] as? Bool ?? false)
            }
            run { [weak self] in
                do {
                    let saved = try await self?.api.json("vault/settings","PUT",body)
                    if let value = saved?[key] as? Bool { set(value) }
                } catch {
                    set(current)
                    throw error
                }
            }
        },group:group,note:note)
    }

    func sharedLinks() {
        loadSettingsData("Shared links",path:"shares",retry:{ [weak self] in self?.sharedLinks() }) { [weak self] data in
            guard let self else { return }
            let links = data["links"] as? [Object] ?? []
            var items = links.enumerated().compactMap { index,link -> Row? in
                guard let id = link["id"] as? String, UUID(uuidString:id) != nil else { return nil }
                let expires = Self.serverDate(link["expires"]).map { L10n.format("settings.next.links.expires", table:.settings,$0.formatted(date:.abbreviated,time:.shortened)) } ?? ""
                return Row(title:link["preview"] as? String ?? "",detail:expires,action:{ [weak self] in
                    self?.confirm(nextWords("links.confirm"),submit:nextWords("links.off")) { [weak self] in
                        self?.run { [weak self] in
                            _ = try await self?.api.json("shares/" + id,"DELETE")
                            self?.sharedLinks()
                        }
                    }
                })
            }
            if items.isEmpty { items = [Row(title:nextWords("links.none"),footer:nextWords("links.footer"))] }
            else { items[items.count-1].footer = nextWords("links.footer") }
            showSettings("Shared links",items)
        }
    }

    // MARK: Security and login

    func securitySettings() {
        let page = "Security and login"
        showSettings(page,[loadingRow])
        let api = api
        run { [weak self] in
            async let factors = try? api.json("auth/factors")
            async let sessions = try? api.json("account/sessions")
            let (methods,signedIn) = await (factors,sessions)
            try Task.checkCancellation()
            guard let self, settingsPage == page else { return }
            guard methods != nil || signedIn != nil else {
                showSettings(page,[Row(title:L10n.string("settings.dot_watch_app.retry", table:.settings),
                    detail:L10n.string("chat.native_workspace.check_your_connection_and_try", table:.chat),action:{ [weak self] in self?.securitySettings() })])
                return
            }
            var items:[Row] = []
            if let methods {
                items.append(Row(title:L10n.string("settings.settings.verification_code", table:.settings),group:nextWords("methods"),
                                 value:L10n.string(methods["totp"] as? Bool == true ? "Enabled" : "Disabled", table:.common)))
                for factor in methods["credentials"] as? [Object] ?? [] {
                    items.append(Row(title:L10n.string(factor["kind"] as? String == "passkey" ? "Passkey" : "Security key", table:.common),value:factor["label"] as? String ?? ""))
                }
                items.append(Row(title:L10n.string("settings.settings.manage_sign_in_methods", table:.settings),action:{ [weak self] in
                    self?.present(SFSafariViewController(url:Service.dash.appendingPathComponent("console/account")),animated:true)
                }))
            }
            showSettings(page,items + deviceRows(signedIn?["sessions"] as? [Object] ?? []))
        }
    }

    private func deviceRows(_ sessions:[Object]) -> [Row] {
        func end(_ path:String,_ method:String) {
            run { [weak self] in
                _ = try await self?.api.json("account/sessions" + path,method)
                TouchFeedback.shared.play(.confirm)
                self?.securitySettings()
            }
        }
        var rows = sessions.compactMap { session -> Row? in
            guard let id = session["id"] as? String, UUID(uuidString:id) != nil else { return nil }
            let name = session["device"] as? String ?? nextWords("devices.unknown")
            if session["current"] as? Bool == true { return Row(title:name,detail:L10n.string("This device", table:.common)) }
            let used = Self.serverDate(session["lastSeenAt"])?.formatted(.relative(presentation:.named)) ?? ""
            return Row(title:name,detail:L10n.format("settings.next.devices.last", table:.settings,used),action:{ [weak self] in
                self?.confirm(L10n.format("settings.next.devices.end", table:.settings,name),submit:"Sign out") { end("/" + id,"DELETE") }
            })
        }
        guard !rows.isEmpty else { return [] }
        rows[0].group = nextWords("devices")
        rows[rows.count-1].footer = nextWords("devices.footer")
        if rows.count > 1 {
            rows.append(Row(title:nextWords("devices.others"),action:{ [weak self] in
                self?.confirm(nextWords("devices.others.confirm"),submit:"Sign out") { end("/end-others","POST") }
            },group:"",destructive:true))
        }
        return rows
    }

    // MARK: Account

    func accountRows() -> [Row] {
        let name = user["name"] as? String ?? L10n.string("Account", table:.common), email = user["email"] as? String ?? ""
        let current = user["locale"] as? String ?? "en"
        // The languages the website and mail are written in.
        let languages = ["en","es","de","ja","fr","pt","zh-Hant","lzh"].map { code in
            (code,Locale(identifier:code).localizedString(forIdentifier:code)?.localizedCapitalized ?? code)
        }
        let menu = UIMenu(options:.singleSelection,children:languages.map { code,label in
            UIAction(title:label,state:code == current ? .on : .off) { [weak self] _ in
                guard code != current else { return }
                self?.run { [weak self] in
                    guard let self else { return }
                    user = try await api.json("auth/me","PATCH",["locale":code])
                    try await loadRoom()
                }
            }
        })
        return [
            Row(title:name,roomCell:{ ProfileCell(name:name,detail:email,opens:false) }),
            Row(title:L10n.string("settings.settings.display_name", table:.settings),action:{ [weak self] in self?.renameAccount() },group:"",value:name),
            Row(title:L10n.string("chat.native_rooms.language", table:.chat),action:{},choices:menu,footer:nextWords("language.footer"),
                value:languages.first { $0.0 == current }?.1 ?? current),
            Row(title:L10n.string("Subscription", table:.common),action:{ [weak self] in self?.openSettingsPanel("Subscription") },group:""),
            panel("Preferences"),panel("Vault"),panel("Skills"),
            signOutRow()
        ]
    }

    private func renameAccount() {
        let palette = ActionPalette("Display name",detail:L10n.string("settings.settings.this_changes_the_name_on", table:.settings))
        palette.field("Display name",value:user["name"] as? String ?? "")
        palette.canSubmit = { values in
            let name = values.first?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
            return !name.isEmpty && name.utf16.count <= 80
        }
        palette.show(in:self,submit:"Done") { [weak self] values in
            guard let self, let name = values.first else { return }
            run {
                self.user = try await self.api.json("auth/me","PATCH",["name":name.trimmingCharacters(in:.whitespacesAndNewlines)])
                try await self.loadRoom()
            }
        }
    }

    func signOutRow() -> Row {
        Row(title:L10n.string("settings.settings.sign_out", table:.settings),action:{ [weak self] in
            guard let self else { return }
            confirm("Sign out?") { [weak self] in
                guard let self else { return }
                run {
                    _ = try await self.api.json("auth/logout","POST")
                    try Task.checkCancellation()
                    self.onLogout?()
                    self.resetSession()
                }
            }
        },group:"",destructive:true)
    }
}
