import UIKit
import UserNotifications
import SafariServices

extension NativeWorkspace {
    private static let topics = [
        ("plugins","Plugins"),("dots","Dots"),("groups","Group chats"),("health","Health"),
        ("marketing","Marketing"),("tips","Personalized tips"),("projects","Projects"),
        ("responses","Responses"),("tasks","Tasks")
    ]
    private static let channels = [("off","Off"),("push","Push"),("email","Email"),("both","Push and email")]

    func notificationSettings(saving change: Object? = nil) {
        let center = UNUserNotificationCenter.current()
        if settingsPage != "Notifications" { showSettings("Notifications", [Row(title:L10n.string("settings.account_settings.loading", table: .settings))]) }
        NotificationCenter.default.removeObserver(self, name:UIApplication.didBecomeActiveNotification, object:nil)
        NotificationCenter.default.addObserver(self, selector:#selector(refreshNotificationSettings),
                                               name:UIApplication.didBecomeActiveNotification, object:nil)
        run { [weak self] in
            guard let self else { return }
            if change != nil { table.isUserInteractionEnabled = false }
            defer { if change != nil { table.isUserInteractionEnabled = true } }
            let state = await center.notificationSettings().authorizationStatus
            try Task.checkCancellation()
            let unknown = state == .notDetermined
            let manage = { [weak self] in
                if unknown {
                    self?.run { [weak self] in
                        _ = try await center.requestAuthorization(options:[.alert,.sound])
                        try Task.checkCancellation()
                        self?.notificationSettings()
                    }
                } else if let url = URL(string:UIApplication.openNotificationSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            var items = [Row]()
            if unknown || state == .denied {
                let title = L10n.string("settings.account_settings.this_device_has_notifications_turned", table: .settings)
                items.append(Row(title:title, roomCell:{
                    AccountBlock.notice(title, manage:manage)
                }))
            }
            if let archive {
                if deviceRoom {
                    let allowed = !unknown && state != .denied
                    if allowed {
                        items.append(flag("Local Dot notifications",DeviceDotNotice.enabled) { DeviceDotNotice.enabled = $0 })
                    } else {
                        items.append(Row(title:L10n.string("settings.account_settings.local_dot_notifications", table: .settings),detail:L10n.string(unknown ? "Allow":"Off", table: .common),action:{ [weak self] in
                            guard unknown else { manage();return }
                            self?.run { [weak self] in
                                DeviceDotNotice.enabled = try await center.requestAuthorization(options:[.alert,.sound])
                                self?.notificationSettings()
                            }
                        }))
                    }
                } else {
                    do {
                        let data = try await api.json("account/notifications",change == nil ? "GET":"POST",change)
                        try Task.checkCancellation()
                        guard let preferences = data["preferences"] as? [String:String],
                              let keys = data["channels"] as? [String], !keys.isEmpty else {
                            throw ChatFault(status:0,message:L10n.string("errors.account_settings.couldn_t_load_notification_preferences", table: .errors))
                        }
                        let channels = Self.channels.filter { keys.contains($0.0) }
                        for (topic,name) in Self.topics {
                            guard let key = preferences[topic], let current = channels.first(where:{$0.0 == key}) else { continue }
                            let title = L10n.string(name, table: .common)
                            items.append(choiceRow(title,channels.map { L10n.string($0.1, table: .common) },selected:L10n.string(current.1, table: .common),picked:{ [weak self] picked in
                                    guard let channel = channels.first(where:{ L10n.string($0.1, table: .common) == picked }), channel.0 != key else { return }
                                    self?.notificationSettings(saving:["topic":topic,"channel":channel.0])
                            }))
                        }
                    } catch {
                        guard !Task.isCancelled else { return }
                        items.append(Row(title:L10n.string("settings.dot_watch_app.retry", table: .settings),detail:Self.readableError(error),action:{ [weak self] in
                            self?.notificationSettings(saving:change)
                        }))
                    }
                }
                let count = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(LocalReminder.prefix(archive)) }.count
                try Task.checkCancellation()
                items.append(Row(title:L10n.string("settings.account_settings.scheduled", table: .settings),detail:String(format:L10n.string("settings.account_settings.pending_reminders", table: .settings),count),action:{ [weak self] in
                    self?.present(ScheduledController(archive:archive),animated:true)
                }))
            }
            if !unknown && state != .denied {
                items.append(Row(title:L10n.string("settings.account_settings.manage_notifications", table: .settings),detail:L10n.string("settings.account_settings.notifications_are_allowed_on_this", table: .settings),action:manage))
            }
            let offset = table.contentOffset
            showSettings("Notifications",items)
            if change != nil { table.layoutIfNeeded(); table.setContentOffset(offset,animated:false) }
        }
    }

    private static func resetDate(_ raw:Any?) -> String? {
        guard let value = raw as? String else { return nil }
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        guard let date = format.date(from:value) ?? ISO8601DateFormatter().date(from:value) else { return nil }
        return date.formatted(date:.abbreviated,time:.shortened)
    }

    func loadUsage() {
        finder.usage = nil
        loadSettingsData("Usage and limits",path:"account/limits",retry:{ [weak self] in self?.loadUsage() }) { [weak self] data in
            guard let self else { return }
            let plan = data["subscription"] as? Object
            var items = [Row]()
            let windows = data["windows"] as? [Object] ?? []
            for (index,window) in windows.enumerated() {
                guard let used = window["used"] as? Int, used >= 0, let limit = window["limit"] as? Int, limit > 0 else { continue }
                let title = L10n.string(window["kind"] as? String == "dots" ? "Dot runs" : "Plugin runs", table: .common)
                let next = Self.resetDate(window["nextRelease"]).map { L10n.string("settings.account_settings.next_slot_returns", table: .settings) + " " + $0 }
                items.append(Row(title:title,roomCell:{ [weak self] in
                    let block = AccountBlock()
                    if index == 0 {
                        block.section(L10n.string("settings.account_settings.agentic_usage_limit", table: .settings), help:L10n.string("settings.account_settings.each_run_counts_for_24", table: .settings),table:self?.table)
                    }
                    block.meter(title,used:used,limit:limit,note:next ?? L10n.string("settings.account_settings.no_starts_in_the_last", table: .settings))
                    return block
                }))
            }
            if let plan, let usage = PlanUsage(plan) {
                items.append(Row(title:L10n.string("settings.account_settings.monthly_usage", table: .settings),roomCell:{
                    let block = AccountBlock()
                    let date = Self.resetDate(data["monthlyReset"])
                    block.meter(L10n.string("settings.account_settings.monthly_usage", table: .settings),used:usage.used,limit:usage.quota,note:date.map { L10n.string("settings.account_settings.resets", table: .settings) + " " + $0 } ?? "")
                    return block
                }))
            }
            items.append(Row(title:L10n.string("settings.account_settings.usage_limit_resets", table: .settings),roomCell:{ [weak self] in
                let block = AccountBlock()
                block.section(L10n.string("settings.account_settings.usage_limit_resets", table: .settings),help:L10n.string("settings.account_settings.run_limits_recover_automatically_monthly", table: .settings),table:self?.table)
                block.message(L10n.string("settings.account_settings.no_manual_usage_resets_are", table: .settings))
                return block
            }))
            let credits = data["credits"] as? [Object] ?? []
            if credits.isEmpty {
                items.append(Row(title:L10n.string("settings.account_settings.credits", table: .settings),roomCell:{
                    let block = AccountBlock()
                    block.section(L10n.string("settings.account_settings.credits", table: .settings))
                    block.message(L10n.string("settings.account_settings.only_tenant_members_with_billing", table: .settings))
                    return block
                }))
            }
            for item in credits {
                guard let id = item["tenantId"] as? String, UUID(uuidString:id) != nil,
                      let name = item["name"] as? String, let cents = item["balanceCents"] as? Int else { continue }
                items.append(Row(title:L10n.string("settings.account_settings.credits", table: .settings),roomCell:{
                    let block = AccountBlock()
                    block.section(L10n.string("settings.account_settings.credits", table: .settings) + " (" + name + ")")
                    block.message(L10n.string("settings.account_settings.credits_remaining", table: .settings) + "   " + (Double(cents)/100).formatted(.currency(code:"USD")))
                    return block
                }))
                items.append(Row(title:L10n.string("settings.account_settings.buy_credits", table: .settings),action:{ [weak self] in
                    self?.present(SFSafariViewController(url:Service.dash.appendingPathComponent("t/"+id+"/billing")),animated:true)
                }))
            }
            items.append(self.panel("Subscription",detail:plan?["name"] as? String ?? L10n.string("settings.account_settings.free_plan", table: .settings)))
            if let period = plan?["periodEnd"] as? String, plan?["granted"] as? Bool != true {
                items.append(Row(title:L10n.string("settings.account_settings.billing_period_ends", table: .settings),detail:period))
            }
            self.showSettings("Usage and limits",items)
        }
    }
}

private final class AccountBlock: UITableViewCell {
    private let stack = UIStackView()
    private let body = UIStackView()
    init() {
        super.init(style:.default,reuseIdentifier:nil)
        backgroundColor = .clear
        selectionStyle = .none
        isAccessibilityElement = false
        stack.axis = .vertical
        stack.spacing = 8
        body.axis = .vertical
        body.spacing = 10
        body.layer.cornerCurve = .continuous
        body.layer.cornerRadius = SettingCell.radius
        body.backgroundColor = TideTheme.slab.color
        body.isLayoutMarginsRelativeArrangement = true
        body.directionalLayoutMargins = NSDirectionalEdgeInsets(top:18,leading:20,bottom:18,trailing:20)
        stack.addArrangedSubview(body)
        contentView.install(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo:contentView.leadingAnchor,constant:16),
            stack.trailingAnchor.constraint(equalTo:contentView.trailingAnchor,constant:-16),
            stack.topAnchor.constraint(equalTo:contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo:contentView.bottomAnchor,constant:-24)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }
    private func label(_ text:String,_ style:UIFont.TextStyle = .body,secondary:Bool = false) -> UILabel {
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.font = .face(forTextStyle:style)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = secondary ? TideTheme.reply.color : TideTheme.ink.color
        return label
    }
    func section(_ title:String,help:String? = nil,table:UITableView? = nil) {
        let head = label(title,.subheadline,secondary:true)
        head.accessibilityTraits.insert(.header)
        let row = UIStackView(arrangedSubviews:[head])
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top:0,leading:20,bottom:0,trailing:16)
        stack.insertArrangedSubview(row,at:0)
        guard let help else { return }
        let note = label(help,.footnote,secondary:true)
        note.isHidden = true
        stack.insertArrangedSubview(note,at:1)
        let info = UIButton(type:.system)
        info.tintColor = TideTheme.reply.color
        info.setImage(UIImage(icon:"info.circle"),for:.normal)
        info.accessibilityLabel = title + " · " + L10n.string("accessibility.dot_checkpoints.more", table: .accessibility)
        info.widthAnchor.constraint(equalToConstant:44).isActive = true
        info.heightAnchor.constraint(equalToConstant:44).isActive = true
        info.addAction(UIAction { [weak table,weak note,weak info] _ in
            guard let note else { return }
            note.isHidden.toggle()
            info?.accessibilityValue = note.isHidden ? nil : help
            table?.performBatchUpdates(nil)
        },for:.touchUpInside)
        row.addArrangedSubview(info)
        row.addArrangedSubview(UIView())
        head.setContentHuggingPriority(.required,for:.horizontal)
    }
    func message(_ content:String) { body.addArrangedSubview(label(content,.body,secondary:true)) }
    func meter(_ title:String,used:Int,limit:Int,note:String) {
        let fraction = max(0,1-Double(used)/Double(limit))
        let percent = String(format:L10n.string("settings.account_settings.remaining", table: .settings),fraction.formatted(.percent.precision(.fractionLength(0))))
        let amount = label(percent,.callout,secondary:true)
        amount.textAlignment = .right
        let row = UIStackView(arrangedSubviews:[label(title),amount])
        row.spacing = 8
        row.alignment = .firstBaseline
        body.addArrangedSubview(row)
        let bar = UIProgressView(progressViewStyle:.default)
        bar.progressTintColor = TideTheme.controlAccent.color
        bar.trackTintColor = TideTheme.recess.color
        bar.progress = Float(fraction)
        bar.heightAnchor.constraint(equalToConstant:8).isActive = true
        bar.layer.cornerRadius = 4
        bar.clipsToBounds = true
        bar.isAccessibilityElement = false
        body.addArrangedSubview(bar)
        body.addArrangedSubview(label("\(used.formatted()) / \(limit.formatted())" + (note.isEmpty ? "" : "\n" + note),.footnote,secondary:true))
    }
    static func notice(_ title:String,manage:@escaping ()->Void) -> AccountBlock {
        let block = AccountBlock()
        block.body.addArrangedSubview(block.label(title,.headline))
        block.message(L10n.string("settings.account_settings.you_won_t_receive_push", table: .settings))
        var style = UIButton.Configuration.filled().typed
        style.title = L10n.string("settings.account_settings.manage_notifications", table: .settings)
        style.baseBackgroundColor = TideTheme.ink.color
        style.baseForegroundColor = TideTheme.paper.color
        style.cornerStyle = .fixed
        style.background.cornerRadius = 12
        style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var output = attributes
            output.font = .face(forTextStyle:.headline)
            return output
        }
        style.titleLineBreakMode = .byWordWrapping
        let button = UIButton(configuration:style,primaryAction:UIAction { _ in manage() })
        button.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
        let row = UIStackView(arrangedSubviews:[button,UIView()])
        button.setContentHuggingPriority(.required,for:.horizontal)
        block.body.addArrangedSubview(row)
        return block
    }
}
