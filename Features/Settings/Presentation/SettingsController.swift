import UIKit
import Observation
import SafariServices
import UserNotifications

extension DisplayOptions {
    static var startPage: String {
        get {
            let page = UserDefaults.standard.string(forKey: "display.startPage") ?? "Home"
            return page == "Bot" ? "Dot" : page
        }
        set { UserDefaults.standard.set(newValue, forKey: "display.startPage") }
    }
    static var autoCorrection: Bool {
        get { UserDefaults.standard.object(forKey: "display.autocorrect") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "display.autocorrect") }
    }
    static var speakReplies: Bool {
        get { UserDefaults.standard.object(forKey: "voice.speakReplies") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "voice.speakReplies") }
    }
    static var speechSpeed: String {
        get { UserDefaults.standard.string(forKey: "voice.speed") ?? "Normal" }
        set { UserDefaults.standard.set(newValue, forKey: "voice.speed") }
    }
}

@MainActor private extension SpeechQuality {
    var settingsLabel: String {
        switch self {
        case .adaptive: return L10n.string("settings.voice.quality.adaptive", table: .settings)
        case .expressive: return L10n.string("settings.voice.quality.expressive", table: .settings)
        case .lightweight: return L10n.string("settings.voice.quality.lightweight", table: .settings)
        }
    }

    var settingsDetail: String {
        switch self {
        case .adaptive: return L10n.string("settings.voice.quality.adaptive.detail", table: .settings)
        case .expressive: return L10n.string("settings.voice.quality.expressive.detail", table: .settings)
        case .lightweight: return L10n.string("settings.voice.quality.lightweight.detail", table: .settings)
        }
    }
}

struct PlanUsage {
    let used: Int
    let quota: Int
    var fraction: Double { min(1, Double(used) / Double(quota)) }
    init?(_ plan: Object) {
        guard let used = plan["usedThisMonth"] as? Int, used >= 0,
              let quota = plan["grantedQuota"] as? Int, quota > 0 else { return nil }
        self.used = used
        self.quota = quota
    }
}

@MainActor private extension IntelligencePolicy {
    var settingsTitle: String {
        switch self {
        case .automatic: return L10n.string("settings.custom_provider_settings.automatic", table: .settings)
        case .cloudOnly: return L10n.string("settings.settings.cloud_only", table: .settings)
        case .onDeviceOnly: return L10n.string("settings.settings.apple_intelligence", table: .settings)
        }
    }

    var settingsDetail: String {
        switch self {
        case .automatic: return L10n.string("settings.settings.use_the_cloud_first_if", table: .settings)
        case .cloudOnly: return L10n.string("settings.settings.send_requests_to_the_cloud", table: .settings)
        case .onDeviceOnly: return NativeWorkspace.intelligenceStatus
        }
    }
}

extension NativeWorkspace {
    func localEntry(_ title:String = ModelHub.entry) -> Row {
        Row(title:L10n.string(title, table: .common),detail:LocalModel.selected?.name ?? "",action:{ [weak self] in
            guard let self else { return }
            ModelHub.show(self) { [weak self] in self?.open(.settings) }
        })
    }
    func settingsHub() {
        media.invalidatePending()
        importing = false
        keyFile = nil
        let deviceOnly = IntelligencePolicy.current == .onDeviceOnly, account = archive != nil && !localSettings
        var items: [Row] = []
        if deviceOnly { items.append(localEntry("Local Model Hub")) } else if localSettings {
            items.append(Row(title:L10n.string("settings.settings.account", table: .settings),detail:L10n.string("settings.settings.connect_to_manage_your_account", table: .settings),action:{ [weak self] in
                guard let self else { return }
                run {
                    let account:Object
                    do { account = try await self.api.json("auth/me") }
                    catch let fault as ChatFault where fault.status == 401 {
                        try Task.checkCancellation()
                        self.presentSignIn()
                        return
                    }
                    guard let id = Service.accountID(account) else { throw HybridRuntime.needsCloud }
                    let archive = try await Task.detached { try ChatArchive(user:id) }.value
                    try Task.checkCancellation()
                    self.user = account
                    self.vault.scope(id)
                    self.archive = archive
                    self.localSettings = false
                    self.settingsHub()
                }
            }))
        } else if archive == nil {
            items.append(Row(title: L10n.string("settings.settings.sign_in", table: .settings), detail: L10n.string("settings.settings.connect_your_veloxity_account", table: .settings), action: { [weak self] in self?.presentSignIn() }))
        } else {
            let name = user["name"] as? String ?? "", email = user["email"] as? String ?? ""
            items.append(Row(title:L10n.string("Account", table:.common),action:{ [weak self] in self?.openSettingsPanel("Account") },
                             roomCell:{ ProfileCell(name:name,detail:email,opens:true) }))
        }

        items.append(reachRow())
        items.append(Row(title: L10n.string("settings.settings.intelligence", table: .settings), action: { [weak self] in self?.intelligenceSettings() }, group:"",
                         value: CustomProvider.label ?? (LocalModel.enabled ? L10n.string("settings.settings.local_models", table: .settings) : IntelligencePolicy.current.settingsTitle)))
        if !deviceOnly { items.append(localEntry("Local Model Hub")) }

        if account {
            items.append(panel("Subscription", value: user["personalPlan"] as? String ?? "", group: L10n.string("settings.next.plan", table:.settings)))
            items.append(Row(title: L10n.string("settings.settings.usage_and_limits", table: .settings), action: { [weak self] in self?.loadUsage() }, value: finder.usage ?? ""))
        }

        items.append(Row(title: L10n.string("settings.settings.customize_dot", table: .settings), action: { [weak self] in self?.showDotEditor() },
                         group: L10n.string("settings.next.assistant", table:.settings)))
        if archive != nil { items.append(panel("Preferences")) }
        items.append(Row(title: L10n.string("settings.settings.voice", table: .settings), action: { [weak self] in self?.voiceSettings() }))
        items.append(Row(title:BrowserAgent.say("Browsing"),action:{ [weak self] in self?.guarded { $0.browsingSettings() } },value:BrowserSettings.load().engine.name,symbol:"globe"))
        items.append(Row(title:ComputerAgent.say("Computer"),action:{ [weak self] in self?.guarded { $0.computerSettings() } },value:ComputerSettings.load().on ? L10n.number(ComputerBook.shared.all.count) : L10n.string("Off",table:.common),symbol:"desktopcomputer"))
        if TorLink.present { items.append(Row(title:BrowserAgent.say("Network"),action:{ [weak self] in self?.guarded { $0.networkSettings() } },value:BrowserSettings.load().throughTor ? "Tor" : "",symbol:"network")) }
        items.append(Row(title:"StarMesh",action:{ [weak self] in self?.guarded { $0.meshSettings() } },value:StarMesh.turnedOn ? L10n.string("On",table:.common) : "",symbol:"starmesh"))
        if archive != nil {
            items.append(Row(title: L10n.string("settings.settings.plugins", table: .settings), action: { [weak self] in self?.openSettingsPanel("Plugins") }))
            items.append(panel("Skills"))
        }

        items.append(Row(title: L10n.string("Appearance", table: .common), action: { [weak self] in self?.appearanceSettings() },
                         group: L10n.string("settings.next.app", table:.settings), value: L10n.string(DisplayOptions.appearance, table:.common)))
        items.append(Row(title: L10n.string("settings.settings.general", table: .settings), action: { [weak self] in self?.generalSettings() }))
        items.append(Row(title: KeyWords.say("Keyboard"), action: { [weak self] in self.map { KeyboardRoom.show($0) } }))
        items.append(Row(title: L10n.string("settings.settings.notifications", table: .settings), action: { [weak self] in self?.notificationSettings() }))

        var safety: [Row] = []
        if archive != nil { safety.append(Row(title:L10n.string("Privacy and data", table:.common), action:{ [weak self] in self?.privacySettings() })) }
        if account { safety.append(Row(title: L10n.string("settings.settings.security_and_login", table: .settings), action: { [weak self] in self?.securitySettings() })) }
        safety.append(archive == nil ? offlineVaultRow() : panel("Vault", value: localSettings ? L10n.string("settings.model_hub.on_this_device", table: .settings) : ""))
        safety[0].group = L10n.string("Privacy", table:.common)
        items += safety
        if account { items.append(signOutRow()) }
        showSettings("Settings", finder.rebuilt(items))
        if account { glanceUsage() }
    }

    /// Where replies come from, and what that means for someone's messages.
    private func reachRow() -> Row {
        func words(_ policy:IntelligencePolicy?) -> String {
            guard let policy else { return L10n.format("settings.next.runs.provider", table:.settings,CustomProvider.label ?? "") }
            if policy != .onDeviceOnly { return policy.settingsDetail }
            if LocalModel.enabled, let model = LocalModel.selected { return L10n.format("settings.next.runs.model", table:.settings,model.name) }
            let promise = L10n.string("settings.next.runs.device", table:.settings)
            return AppleModel.available ? promise : promise + " " + NativeWorkspace.intelligenceStatus
        }
        let current:IntelligencePolicy? = CustomProvider.active ? nil : LocalModel.enabled ? .onDeviceOnly : IntelligencePolicy.current
        return Row(title:L10n.string("settings.next.runs", table:.settings),roomCell:{ [weak self] in
            ReachCell(current,explain:words) { [weak self] policy in
                guard let self else { return false }
                guard policy != .onDeviceOnly || ManagedAccess.current == .unmanaged else {
                    status.text = HybridRuntime.needsCloud.message
                    return false
                }
                IntelligencePolicy.choose(policy)
                // Let the choice settle before the page changes around it.
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for:.milliseconds(380))
                    guard let self, destination == .settings, settingsPage == "Settings", IntelligencePolicy.current == policy else { return }
                    if localSettings != HybridRuntime.requiresDevice { open(.settings) } else { settingsHub() }
                }
                return true
            }
        })
    }

    /// The month so far, beside its row, without having to open the page.
    private func glanceUsage() {
        guard finder.usage == nil else { return }
        let api = api, ticket = generation
        Task { [weak self] in
            guard let data = try? await api.json("account/limits"), let plan = (data["subscription"] as? Object).flatMap(PlanUsage.init),
                  let self, generation == ticket else { return }
            finder.usage = String(format:L10n.string("settings.account_settings.remaining", table:.settings),(1-plan.fraction).formatted(.percent.precision(.fractionLength(0))))
            guard destination == .settings, settingsPage == "Settings",
                  let index = rows.firstIndex(where:{ $0.title == L10n.string("settings.settings.usage_and_limits", table:.settings) }) else { return }
            rows[index].value = finder.usage ?? ""
            table.reconfigureRows(at:[IndexPath(row:index,section:0)])
        }
    }

    /// Not for a device that an organization manages.
    private func guarded(_ open:(NativeWorkspace)->Void) {
        guard ManagedAccess.current == .unmanaged else { status.text = HybridRuntime.needsCloud.message; return }
        open(self)
    }
    /// Opens the libraries Dot can read without the web.
    private func webRow(_ title:String,detail:String = "",value:String = "",symbol:String? = nil,group:String? = nil) -> Row {
        Row(title:BrowserAgent.say(title),detail:detail.isEmpty ? "" : BrowserAgent.say(detail),action:{ [weak self] in
            guard let self else { return }
            guard ManagedAccess.current == .unmanaged else { status.text = HybridRuntime.needsCloud.message; return }
            var page:UIViewController?
            let close = { page?.dismiss(animated:true); page = nil }
            page = SheetKit.host(LibrariesPage(close:close))
            present(page!,animated:true)
        },group:group,value:value,symbol:symbol)
    }

    func panel(_ page: String, detail: String = "", value: String = "", group: String? = nil) -> Row {
        Row(title: L10n.string(page, table: .common), detail: detail, action: { [weak self] in self?.openSettingsPanel(page) }, group: group, value: value)
    }

    func openSettingsPanel(_ page:String, fromPlugins:Bool = false) {
        if fromPlugins { settingsPage = "Plugins" }
        showSettings(page, [Row(title:L10n.string("settings.account_settings.loading", table: .settings))])
        if page == "Plugins" { destination = .plugins }
        run { [weak self] in
            guard let self else { return }
            do { try await self.loadRoom() }
            catch {
                guard !Task.isCancelled else { return }
                self.settingsPosition = nil
                self.rows = [Row(title:L10n.string("settings.dot_watch_app.retry", table: .settings),detail:Self.readableError(error),action:{ [weak self] in self?.openSettingsPanel(page) })]
                self.table.reloadData()
                self.refreshEmptyState()
            }
        }
    }

    func navigateBack() {
        guard let previous = settingsStack.popLast() else { leave(); return }
        requestTask?.cancel()
        media.invalidatePending()
        keyFile = nil
        importing = false
        let saved = settingsParents.popLast()
        settingsPosition = previous.offset
        // Something may have been deleted one level down.
        if previous.page == "Privacy and data" { privacySettings(); return }
        if previous.page == "Browsing" { browsingSettings(); return }
        if previous.page == "Computer" { computerSettings(); return }
        if previous.page != "Settings",previous.page != "Plugins",let saved,!saved.isEmpty,saved.first?.title != L10n.string("settings.account_settings.loading", table: .settings) {
            showSettings(previous.page,saved)
            // These pages have a name of their own that is no text, and their one row carries what is written above it.
            if previous.page.hasPrefix("Computer.") { heading.text = saved.first?.title }
            return
        }
        switch previous.page {
        case "Settings":
            if settingsPage == "Intelligence", localSettings != HybridRuntime.requiresDevice {
                open(.settings)
            } else { settingsHub() }
        case "Usage and limits": loadUsage()
        default: openSettingsPanel(previous.page)
        }
    }

    func resetSettingsNavigation() {
        pageMotion.reset()
        settingsParents.removeAll()
        settingsStack.removeAll()
        settingsPosition = nil
        guard !botMode, let headerMenu else { return }
        if temporary {
            styleHeaderControl(0,"xmark","End incognito chat")
            headerMenu.isHidden = true
            return
        }
        restoreRoomControls()
    }

    private func restoreRoomControls() {
        styleHeaderControl(0, "chevron.left", "Back")
        if let menu = headerMenu {
            menu.isEnabled = false
            menu.accessibilityElementsHidden = true
            menu.alpha = 0
        }
    }

    private func styleHeaderControl(_ index:Int, _ symbol:String, _ title:String) {
        guard let button = index == 0 ? headerBack : headerMenu else { return }
        let image = UIImage(icon:symbol, withConfiguration:UIImage.SymbolConfiguration(pointSize:18, weight:.regular))
        if var config = button.configuration { config.image = image; button.configuration = config }
        else { button.setImage(image,for:.normal) }
        button.accessibilityLabel = L10n.string(title, table: .common)
        button.accessibilityIdentifier = nil
        button.isEnabled = true
        button.accessibilityElementsHidden = false
        button.alpha = 1
    }

    private var accountShortcut:Bool {
        !deviceRoom && archive != nil && ["Preferences", "Subscription", "Vault", "Skills"].contains(settingsPage)
    }

    func settingsTrailingAction() {
        if pluginsFromSettings { openSettingsPanel("Skills"); return }
        guard case .settings = destination else { showDrawer(); return }
        if accountShortcut {
            if settingsStack.last?.page == "Account" { navigateBack() }
            else { openSettingsPanel("Account") }
        } else if settingsPage == "Settings" {
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
            var items = [Row(title:"Veloxity", detail:version, roomCell:{ AboutHero(version:version) })]
            for (title, path) in [("Terms of Service","terms"),("Privacy Policy","privacy")] {
                items.append(Row(title:L10n.string(title, table: .common),action:{ [weak self] in
                    guard let url = URL(string:"https://veloxity.si/legal/"+path) else { return }
                    self?.present(SFSafariViewController(url:url),animated:true)
                }))
            }
            items.append(Row(title:"Animated Noto Emoji",detail:"Google · CC BY 4.0",action:{ [weak self] in
                if let url = URL(string:"https://googlefonts.github.io/noto-emoji-files/?view=docs") {
                    self?.present(SFSafariViewController(url:url),animated:true)
                }
            }))
            showSettings("Veloxity", items)
        }
    }

    func restoreSettingsOffset() {
        defer { finder.point() }
        guard let position = settingsPosition, rows.first?.title != L10n.string("settings.account_settings.loading", table: .settings) else { return }
        settingsPosition = nil
        view.layoutIfNeeded()
        table.layoutIfNeeded()
        let limit = table.contentSize.height + table.adjustedContentInset.bottom - table.bounds.height
        table.setContentOffset(CGPoint(x:0,y:max(-table.adjustedContentInset.top,min(position - table.adjustedContentInset.top,limit))), animated:false)
    }

    func showSettings(_ page:String, _ items:[Row]) {
        let isPop = settingsPosition != nil
        let changed = settingsPage != page

        if changed && !isPop {
            if page != "Settings" { requestTask?.cancel() }
            if page == "Settings" {
                settingsStack.removeAll()
                settingsParents.removeAll()
                pageMotion.reset()
            } else {
                pageMotion.push(view)
                settingsParents.append(rows)
                settingsStack.append((settingsPage,max(0,table.contentOffset.y + table.adjustedContentInset.top)))
            }
        }
        table.layer.removeAnimation(forKey:"settingsDepth")
        heading.layer.removeAnimation(forKey:"settingsTitle")
        destination = .settings
        settingsPage = page
        heading.text = L10n.string(page, table: .common)
        status.text = nil
        rows = items
        settingsBackButton()
        table.reloadData()
        refreshEmptyState()
        if changed {
            table.setContentOffset(CGPoint(x:0,y:-table.adjustedContentInset.top),animated:false)
            // Measuring the new rows can move the offset kept from a longer page.
            view.layoutIfNeeded()
            table.layoutIfNeeded()
            table.setContentOffset(CGPoint(x:0,y:-table.adjustedContentInset.top),animated:false)
            UIAccessibility.post(notification:.screenChanged,argument:heading)
        }
        restoreSettingsOffset()
    }

    func settingsBackButton() {
        viewIfLoaded?.setNeedsLayout()
        buttons([])
        guard !botMode, let headerMenu else { return }
        if settingsPage == "Settings" {
            styleHeaderControl(0,"xmark","Close")
            styleHeaderControl(2,"info.circle","Veloxity")
        } else if settingsPage == "Plugins", !pluginsFromSettings {
            restoreRoomControls()
        } else {
            styleHeaderControl(0,"chevron.backward","Back")
            if accountShortcut { styleHeaderControl(2,"person.crop.circle","Account") }
            else if settingsPage == "Plugins" { styleHeaderControl(2,"sparkles","Skills") }
            else {
                // Preserve the symmetry of the title while removing the inactive action from VoiceOver.
                headerMenu.isEnabled = false
                headerMenu.accessibilityElementsHidden = true
                headerMenu.alpha = 0
            }
        }
    }

    // Keep UIKit tracking the same switch through the entire gesture. A table
    // reload here would replace the control while its thumb was still moving.
    func flag(_ name:String,_ enabled:Bool,note:String? = nil,group:String? = nil,footer:String? = nil,_ write:@escaping (Bool) throws -> Void) -> Row {
        let title = L10n.string(name, table: .common)
        return Row(title:title,detail:L10n.string(enabled ? "On":"Off", table: .common),toggle:enabled,action:{ [weak self] in
            guard let self, let index = rows.firstIndex(where:{ $0.title == title }),
                  let previous = rows[index].toggle else { return }
            do {
                try write(!previous)
                rows[index].toggle = !previous
                rows[index].detail = L10n.string(previous ? "Off":"On", table: .common)
            } catch {
                status.text = error.localizedDescription
            }
            updateVisibleSwitch(at:index)
        },group:group,footer:footer,note:note)
    }

    func updateVisibleSwitch(at index:Int) {
        let cell = table.cellForRow(at:IndexPath(row:index,section:0)) as? SettingCell
        cell?.updateSwitch(rows[index])
    }

    func labRow() -> Row {
        Row(title: L10n.string("settings.settings.haptic_lab", table: .settings), action: { [weak self] in
            let panel = UINavigationController(rootViewController: HapticLab())
            panel.modalPresentationStyle = .formSheet
            panel.sheetPresentationController?.prefersGrabberVisible = true
            self?.present(panel, animated: true)
        })
    }

    fileprivate static var intelligenceStatus: String {
        if ManagedAccess.current != .unmanaged { return L10n.string("settings.settings.this_action_requires_cloud_access", table: .settings) }
        return AppleModel.available
            ? L10n.string(AppleModel.supportsImages ? "Ready for text and images." : "Ready for text.", table: .common)
            : L10n.string(AppleModel.status, table: .common)
    }

    private func intelligenceSettings() {
        var items = IntelligencePolicy.allCases.map { policy in
            Row(title: policy.settingsTitle, detail: policy.settingsDetail, action: { [weak self] in
                guard let self, CustomProvider.active || LocalModel.enabled || IntelligencePolicy.current != policy else { return }
                if policy == .onDeviceOnly && ManagedAccess.current != .unmanaged {
                    status.text = HybridRuntime.needsCloud.message
                    return
                }
                let wasProvider = CustomProvider.active
                IntelligencePolicy.choose(policy)
                if wasProvider { open(.settings);return }
                if let index = rows.firstIndex(where:{ $0.title == L10n.string("settings.settings.local_models", table: .settings) }) {
                    rows[index].detail = L10n.string("settings.settings.choose_a_downloaded_model_in", table: .settings)
                    table.reconfigureRows(at:[IndexPath(row:index,section:0)])
                }
                TouchFeedback.shared.play(.detent)
                for cell in table.visibleCells.compactMap({ $0 as? SettingCell }) {
                    guard let index = table.indexPath(for:cell)?.row,
                          IntelligencePolicy.allCases.indices.contains(index) else { continue }
                    cell.markPolicy(IntelligencePolicy.allCases[index], animated:true)
                }
            })
        }
        let statusRow = IntelligencePolicy.allCases.firstIndex(of:.onDeviceOnly)!
        items.append(Row(title:L10n.string("settings.settings.local_models", table: .settings),detail:LocalModel.selected?.name ?? L10n.string("settings.settings.choose_a_downloaded_model_in", table: .settings),action:{ [weak self] in
            guard let self else { return }
            guard ManagedAccess.current == .unmanaged else { status.text = HybridRuntime.needsCloud.message; return }
            ModelHub.show(self) { [weak self] in self?.open(.settings) }
        }))
        items.append(Row(title:ProvidersRoom.heading,detail:ProvidersRoom.detail,action:{ [weak self] in
            guard let self else { return }
            guard ManagedAccess.current == .unmanaged else { status.text = HybridRuntime.needsCloud.message;return }
            ProvidersRoom.show(self) { [weak self] in self?.open(.settings) }
        }))
        items.append(Row(title:ShieldRoom.heading,detail:ShieldRoom.detail,action:{ [weak self] in
            guard let self else { return }
            ShieldRoom.show(self) { [weak self] in self?.open(.settings) }
        },symbol:"shield"))
        items[items.count-1].group = ""
        items[IntelligencePolicy.allCases.count-1].footer = L10n.string("settings.settings.cloud_requests_can_include_recent", table: .settings)
        items.append(flag("Automatic titles",WritingPolicy.naming,group:L10n.string("settings.settings.on_device_writing", table: .settings)) { WritingPolicy.naming = $0 })
        items.append(flag("Inline replies",WritingPolicy.inline,note:L10n.string("settings.settings.tap_a_suggestion_or_press", table: .settings),footer:WritingPolicy.detail) { WritingPolicy.inline = $0 })
        items.append(Row(title:words("Personal Intelligence"),detail:words("What Dot may know about your days"),action:{ [weak self] in
            guard let self else { return }
            guard ManagedAccess.current == .unmanaged else { status.text = HybridRuntime.needsCloud.message; return }
            var page:UIViewController?
            page = SheetKit.host(PersonalPage(close:{ [weak self] in page?.dismiss(animated:true); page = nil; self?.intelligenceSettings() }))
            present(page!,animated:true)
        },group:"",symbol:"person.text.rectangle"))
        items.append(webRow("Offline libraries",detail:"Wikipedia and more, without a connection",symbol:"book",group:""))
        showSettings("Intelligence", items)
        // Track model preparation without polling or interrupting VoiceOver focus on the picker.
        if #available(iOS 26, *) {
            requestTask = Task { @MainActor [weak self] in
                for await detail in Observations({ @MainActor in NativeWorkspace.intelligenceStatus }) {
                    guard let self, !Task.isCancelled, destination == .settings,
                          settingsPage == "Intelligence", rows.indices.contains(statusRow) else { return }
                    guard rows[statusRow].detail != detail else { continue }
                    rows[statusRow].detail = detail
                    table.reconfigureRows(at:[IndexPath(row:statusRow, section:0)])
                }
            }
        }
    }

    func generalSettings() {
        let resolvedAppLocale = AppLocalePreferences.shared.resolvedAppLocale
        showSettings("General", [
            choiceRow("Start screen",["Home","Dot","History"],selected:DisplayOptions.startPage,picked:{ [weak self] page in
                    DisplayOptions.startPage = page
                    self?.generalSettings()
            }),
            Row(
                title: L10n.string("settings.language.section_title", table: .settings, defaultValue: "Language & Region"),
                action: { [weak self] in self?.languageSettings() },
                value: resolvedAppLocale.nativeDisplayName
            ),
            flag("Auto-correct spelling", DisplayOptions.autoCorrection, group:"") { DisplayOptions.autoCorrection = $0 },
            flag("Haptic feedback", DisplayOptions.haptics) {
                DisplayOptions.haptics = $0
                TouchFeedback.shared.enabledChanged()
            },
            labRow()
        ])
    }

    private func languageSettings() {
        let prefs = AppLocalePreferences.shared
        let followApp = L10n.string("settings.language.follow_app", table: .settings, defaultValue: "Follow App Language")
        let systemDefault = L10n.string("settings.language.system_default", table: .settings, defaultValue: "System Default")

        func labelFor(_ tag: String?, fallback: String) -> String {
            guard let tag, !tag.isEmpty else { return fallback }
            return SupportedLocale.resolve(tag).nativeDisplayName
        }

        func pickLocale(titleKey: String, current: String?, fallbackTitle: String, onSelect: @escaping (String?) -> Void) {
            var actions = [PaletteItem(fallbackTitle, icon: current == nil ? "checkmark" : "globe") {
                onSelect(nil)
            }]
            actions += SupportedLocale.allCases.map { loc in
                PaletteItem(loc.nativeDisplayName, icon: current == loc.rawValue ? "checkmark" : "character.bubble") {
                    onSelect(loc.rawValue)
                }
            }
            ActionPalette(L10n.string(titleKey, table: .settings), items: actions).show(in: self)
        }

        showSettings(L10n.string("settings.language.section_title", table: .settings, defaultValue: "Language & Region"), [
            Row(
                title: L10n.string("settings.language.app_interface", table: .settings, defaultValue: "App Interface Language"),
                detail: prefs.resolvedAppLocale.nativeDisplayName,
                action: {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            ),
            Row(
                title: L10n.string("settings.language.ai_conversation", table: .settings, defaultValue: "AI Conversation Language"),
                detail: labelFor(prefs.aiConversationLanguage, fallback: followApp),
                action: { [weak self] in
                    pickLocale(titleKey: "settings.language.ai_conversation", current: prefs.aiConversationLanguage, fallbackTitle: followApp) { tag in
                        prefs.aiConversationLanguage = tag
                        self?.languageSettings()
                    }
                }
            ),
            Row(
                title: L10n.string("settings.language.voice_speech", table: .settings, defaultValue: "Voice & Speech Language"),
                detail: labelFor(prefs.voiceLanguage, fallback: followApp),
                action: { [weak self] in
                    pickLocale(titleKey: "settings.language.voice_speech", current: prefs.voiceLanguage, fallbackTitle: followApp) { tag in
                        prefs.voiceLanguage = tag
                        self?.languageSettings()
                    }
                }
            ),
            Row(
                title: L10n.string("settings.language.regional_formats", table: .settings, defaultValue: "Regional Formats"),
                detail: labelFor(prefs.regionalFormatIdentifier, fallback: systemDefault),
                action: { [weak self] in
                    pickLocale(titleKey: "settings.language.regional_formats", current: prefs.regionalFormatIdentifier, fallbackTitle: systemDefault) { tag in
                        prefs.regionalFormatIdentifier = tag
                        self?.languageSettings()
                    }
                }
            )
        ])
    }

    private func voiceQualityRow() -> Row {
        let title = L10n.string("settings.voice.quality.title", table: .settings)
        let current = SpeechQuality.current
        let options = SpeechQuality.allCases.map { quality in
            let action = UIAction(title: quality.settingsLabel, state: quality == current ? .on : .off) { [weak self] _ in
                guard quality != SpeechQuality.current else { return }
                SpeechQuality.current = quality
                self?.voiceSettings()
            }
            action.subtitle = quality.settingsDetail
            return action
        }
        let menu = UIMenu(title: title, options: .singleSelection, children: options)
        return Row(title: title, detail: current.settingsLabel, action: { [weak self] in
            guard let self, let index = rows.firstIndex(where: { $0.choices === menu }) else { return }
            (table.cellForRow(at: IndexPath(row: index, section: 0)) as? SettingCell)?.openColors()
        }, choices: menu)
    }

    private func voiceSettings() {
        showSettings("Voice", [
            flag("Read voice replies aloud", DisplayOptions.speakReplies) { DisplayOptions.speakReplies = $0 },
            voiceQualityRow(),
            Row(title: "PrimeTTS v2.1", detail: L10n.string("speech.prime.generated", table: .voice)),
            choiceRow("Speech rate",["Slow","Normal","Fast"],selected:DisplayOptions.speechSpeed,picked:{ [weak self] speed in
                    DisplayOptions.speechSpeed = speed
                    self?.voiceSettings()
            }),
            Row(title: L10n.string("settings.settings.microphone_and_speech_recognition", table: .settings), action: {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }, group: "", footer: L10n.string("settings.settings.only_confirmed_text_is_sent", table: .settings))
        ])
    }

    @objc func refreshNotificationSettings() {
        guard case .settings = destination, settingsPage == "Notifications" else { return }
        notificationSettings()
    }

    func loadSettingsData(_ page: String, path: String, retry: @escaping () -> Void, render: @escaping (Object) -> Void) {
        showSettings(page, [Row(title: L10n.string("settings.account_settings.loading", table: .settings))])
        run { [weak self] in
            guard let self else { return }
            do {
                let data = try await self.api.json(path)
                try Task.checkCancellation()
                render(data)
            } catch {
                guard !Task.isCancelled else { return }
                self.showSettings(page, [Row(title: L10n.string("settings.dot_watch_app.retry", table: .settings), detail: Self.readableError(error), action: retry)])
            }
        }
    }

    // Both routes push Skills. Popping back to the root of Tools must restore
    // the Skills row and the workspace menu, preserving the original scroll offset.
    var pluginsFromSettings: Bool {
        settingsPage == "Plugins" && !settingsStack.isEmpty
    }

    var isSettingsList: Bool {
        destination == .settings || (destination == .plugins && pluginsFromSettings)
    }

    func settingsCell(at path: IndexPath) -> UITableViewCell? {
        guard isSettingsList, rows.indices.contains(path.row) else { return nil }
        let row = rows[path.row]

        func starts(_ index:Int) -> Bool {
            index == 0 || rows[index].group != nil || rows[index-1].roomCell != nil || rows[index].roomCell != nil || rows[index-1].footer != nil
        }
        let first = starts(path.row), last = path.row == rows.count - 1 || starts(path.row + 1)
        let cell = table.dequeueReusableCell(withIdentifier: "settings") as? SettingCell ?? SettingCell()
        cell.show(row, first:first, last:last, page:settingsPage)
        if let menu = row.choices { cell.configureChoices(menu) }
        if settingsPage == "Intelligence", IntelligencePolicy.allCases.indices.contains(path.row) {
            cell.markPolicy(IntelligencePolicy.allCases[path.row], animated:false)
        }
        if settingsPage == "Intelligence",row.title == ProvidersRoom.heading {
            cell.accessibilityIdentifier = "intelligence-provider"
            if CustomProvider.active { cell.accessibilityTraits.insert(.selected) }
        }
        if settingsPage == "Intelligence",row.title == L10n.string("settings.settings.local_models", table: .settings) {
            cell.markLocalModel()
        }
        cell.accessibilityCustomActions = row.menu?.map { item in
            UIAccessibilityCustomAction(name:item.title) { _ in item.perform(); return true }
        }
        return cell
    }
}
