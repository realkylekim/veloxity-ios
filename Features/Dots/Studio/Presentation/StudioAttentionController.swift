import UIKit
import AVFAudio
import SwiftUI
import UserNotifications
import AppIntents

#if DEBUG
@MainActor func attentionPreview(_ agent:String?,snapshot:Object) throws -> UIViewController {
    let controller = StudioAttention(agent)
    controller.loadViewIfNeeded()
    _ = try controller.render(snapshot)
    controller.preview = true
    return controller
}
#endif
final class StudioAttention:StudioPage {
    #if DEBUG
    var preview = false
    #endif
    let agent:String?
    init(_ agent:String? = nil) {
        self.agent = agent
        super.init(nibName:nil,bundle:nil)
        title = agent == nil ? L10n.string("dots.dot_studio.dot_inbox", table: .dots) : L10n.string("dots.personality_studio.autonomy", table: .dots)
        NotificationCenter.default.addObserver(self,selector:#selector(pushIssue),name:.init("dot.registrationFailed"),object:nil)
    }
    required init?(coder:NSCoder) { fatalError() }
    @objc private func pushIssue() {
        if viewIfLoaded?.window != nil { alert(L10n.string("dots.studio_attention.push_unavailable_results_are_in", table: .dots)) }
    }
    override var resource:String? {
        #if DEBUG
        if preview { return nil }
        #endif
        return agent.map { "dots/\($0)/attention" } ?? "dots/inbox" }
    private func choose(_ title:String,_ options:[String],_ index:Int)->UIButton {
        let button = PressFeedbackButton(type:.system)
        var config = UIButton.Configuration.tinted().typed
        if #available(iOS 26,*) { config = .glass().typed }
        config.title = title
        config.baseForegroundColor = .label
        button.configuration = config
        button.heightAnchor.constraint(greaterThanOrEqualToConstant:46).isActive = true
        let menu = UIMenu(options:.singleSelection,children:options.enumerated().map { i,value in
            UIAction(title:value,state:i==index ? .on : .off) { [weak button] _ in button?.tag = i }
        })
        button.tag = index
        button.accessibilityLabel = title
        button.unfold(turning:true) { menu }
        stack.addArrangedSubview(button)
        return button
    }
    override func render(_ value:Object) throws -> Bool {
        guard let agent else {
            let messages = value["messages"] as? [Object] ?? []
            if messages.isEmpty { note(L10n.string("dots.studio_attention.updates_worth_sharing_will_appear", table: .dots)) }
            for message in messages {
                guard let result = message["result"] as? String,let run = message["run_id"] as? String else { continue }
                heading(message["name"] as? String ?? "Dot",studioTimestamp(message["created_at"] as? String))
                stack.addArrangedSubview(label(result,.aside))
                if message["seen"] as? Bool != true {
                    row(L10n.string("dots.studio_attention.mark_read", table: .dots),"checkmark") { [weak self] in
                        self?.submit("dots/inbox/\(run)/read") { _ in self?.reload() }
                    }
                }
            }
            return false
        }
        let policy = value["policy"] as? Object ?? [:]
        heading(L10n.string("dots.personality_studio.initiative", table: .dots),L10n.string("dots.studio_attention.separate_from_tasks_you_assign", table: .dots))
        let mode = choose(title ?? "",[L10n.string("dots.dot_journal_schema.off", table: .dots),L10n.string("dots.studio_attention.follow_ups", table: .dots),L10n.string("dots.studio_attention.advance_goals", table: .dots),L10n.string("dots.studio_attention.explore", table: .dots)],policy["level"] as? Int ?? 0)
        let topic = UITextField()
        topic.text = policy["interests"] as? String
        let hint = L10n.string("dots.studio_attention.research_topic", table: .dots)
        topic.attributedPlaceholder = NSAttributedString(string:hint,attributes:[.foregroundColor:UIColor.secondaryLabel])
        topic.accessibilityLabel = hint
        topic.backgroundColor = .secondarySystemBackground
        topic.layer.cornerCurve = .continuous
        topic.layer.cornerRadius = 16
        topic.leftView = UIView(frame:CGRect(x:0,y:0,width:16,height:1))
        topic.leftViewMode = .always
        topic.clearButtonMode = .whileEditing
        topic.font = .face(forTextStyle:.body)
        topic.adjustsFontForContentSizeCategory = true
        topic.heightAnchor.constraint(greaterThanOrEqualToConstant:46).isActive = true
        stack.addArrangedSubview(topic)
        let web = toggle(L10n.string("dots.studio_attention.web_research", table: .dots),"globe",L10n.string("dots.studio_attention.explore_may_send_the_topic", table: .dots),policy["web_research"] as? Bool ?? false)
        let team = toggle(L10n.string("dots.studio_attention.collaborate", table: .dots),"person.2",L10n.string("dots.studio_attention.only_with_opted_in_shared", table: .dots),policy["cross_agent"] as? Bool ?? false)
        let zone = policy["zone"] as? String ?? TimeZone.current.identifier
        heading(L10n.string("dots.studio_attention.working_hours", table: .dots),zone+" · "+L10n.string("dots.studio_attention.equal_times_allow_all_day", table: .dots))
        let times = (0..<24).map { String(format:"%02d:00",$0) }
        let start = choose(L10n.string("dots.studio_attention.from_2181", table: .dots),times.map { L10n.string("dots.studio_attention.from", table: .dots)+$0 },policy["start_hour"] as? Int ?? 9)
        let end = choose(L10n.string("dots.studio_attention.until_7caf", table: .dots),times.map { L10n.string("dots.studio_attention.until", table: .dots)+$0 },policy["end_hour"] as? Int ?? 18)
        heading(L10n.string("dots.studio_attention.daily_budget", table: .dots),L10n.string("dots.studio_attention.rolling_24_hours_a_basic", table: .dots))
        let values = [0,50000,100000,250000,500000,1000000,2000000]
        let budget = choose(L10n.string("dots.studio_attention.budget", table: .dots),values.map { $0.formatted() },values.firstIndex(of:policy["daily_micros"] as? Int ?? 100000) ?? 0)
        let notify = toggle(L10n.string("dots.studio_attention.proactive_updates", table: .dots),"bell",L10n.string("dots.studio_attention.deliver_significant_findings_to_dot", table: .dots),policy["notify"] as? Bool ?? false)
        let invites = toggle(L10n.string("dots.studio_attention.voice_invitations", table: .dots),"phone",L10n.string("dots.studio_attention.urgent_findings_only_at_most", table: .dots),policy["voice_invites"] as? Bool ?? false)
        let deadline = UIDatePicker()
        deadline.minimumDate = Date().addingTimeInterval(60)
        deadline.maximumDate = Date().addingTimeInterval(29*86400)
        deadline.datePickerMode = .dateAndTime
        deadline.preferredDatePickerStyle = .compact
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let raw = policy["voice_deadline"] as? String ?? ""
        let previous = formatter.date(from:raw) ?? ISO8601DateFormatter().date(from:raw)
        deadline.date = previous ?? Date().addingTimeInterval(3600)
        let timed = toggle(L10n.string("dots.studio_attention.time_sensitive_deadline", table: .dots),"clock",L10n.string("dots.studio_attention.allow_invitations_in_the_final", table: .dots),previous.map{$0>Date()} ?? false)
        let deadlineRow = timed.superview
        stack.addArrangedSubview(deadline)
        let refresh = { [weak invites,weak deadline,weak deadlineRow,weak timed] in
            deadlineRow?.isHidden = invites?.isOn != true
            deadline?.isHidden = invites?.isOn != true || timed?.isOn != true
        }
        invites.addAction(UIAction { _ in refresh() },for:.valueChanged)
        timed.addAction(UIAction { _ in refresh() },for:.valueChanged)
        refresh()
        let count = choose(L10n.string("dots.studio_attention.updates", table: .dots),(0...10).map { String($0)+L10n.string("dots.studio_attention.per_day", table: .dots) },policy["attention"] as? Int ?? 2)
        primary(L10n.string("dots.dot_journal_sheets.save", table: .dots),"checkmark") { [weak self,weak topic] in
            guard let self else { return }
            var body:Object = ["level":mode.tag,"zone":zone,"startHour":start.tag,"endHour":end.tag,"notify":notify.isOn,"attention":count.tag,"dailyMicros":values[budget.tag],"interests":topic?.text ?? "","webResearch":web.isOn,"crossAgent":team.isOn]
            let enabled = invites.isOn && notify.isOn && mode.tag > 0
            if invites.isOn && !enabled {
                alert(L10n.string("dots.studio_attention.enable_initiative_and_proactive_updates", table: .dots))
                return
            }
            body["voiceInvites"] = enabled
            if enabled && timed.isOn { body["voiceDeadline"] = ISO8601DateFormatter().string(from:deadline.date) }
            submit("dots/\(agent)/attention","PUT",body) { [weak self] _ in
                self?.reload()
                if enabled { UserDefaults.standard.set(true,forKey:"dot.voiceInvites") }
                if notify.isOn && mode.tag > 0 {
                    Task {
                        if (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.sound,.alert])) == true {
                            UserDefaults.standard.set(true,forKey:"dot.push.requested")
                            UIApplication.shared.registerForRemoteNotifications()
                        } else { self?.pushIssue() }
                    }
                }
            }
        }
        let history = value["trace"] as? [Object] ?? []
        if !history.isEmpty { heading(L10n.string("dots.studio_attention.decision_history", table: .dots)) }
        for decision in history.prefix(25) {
            let source = decision["source"] as? String ?? ""
            let stage = decision["stage"] as? String ?? ""
            let reason = decision["reason"] as? String ?? ""
            row(source+" · "+stage,"clock",reason+" · "+studioTimestamp(decision["created_at"] as? String)) { [weak self] in
                let details = (decision["factors"] as? String ?? "").replacingOccurrences(of:"\"",with:"").trimmingCharacters(in:CharacterSet(charactersIn:"{}")).replacingOccurrences(of:", ",with:"\n")
                self?.alert("Priority \(decision["priority"] ?? 0) · Cost \(decision["cost"] ?? 0)\n\n"+details)
            }
        }
        return false
    }
}

