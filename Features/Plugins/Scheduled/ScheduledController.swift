import UIKit
import UserNotifications

struct LocalReminder: Codable, Identifiable, Equatable {
    enum Frequency: Int, Codable, CaseIterable {
        case once, daily, weekly
        var title:String {
            switch self {
            case .once: return L10n.string("common.scheduled.once", table: .common)
            case .daily: return L10n.string("common.scheduled.daily", table: .common)
            case .weekly: return L10n.string("common.scheduled.weekly", table: .common)
            }
        }
    }
    enum State: Int, CaseIterable {
        case active, paused, completed
        var title:String {
            switch self {
            case .active: return L10n.string("common.scheduled.active", table: .common)
            case .paused: return L10n.string("common.plugin_desk.paused", table: .common)
            case .completed: return L10n.string("common.scheduled.completed", table: .common)
            }
        }
    }
    var id = UUID()
    var title:String
    var date:Date
    var frequency:Frequency = .once
    var paused = false
    var completed = false

    func state(at now:Date) -> State {
        if completed { return .completed }
        if paused { return .paused }
        return frequency == .once && date <= now ? .completed : .active
    }
    var components:DateComponents {
        var units:Set<Calendar.Component> = [.hour,.minute]
        switch frequency {
        case .once: units.formUnion([.year,.month,.day,.second])
        case .daily: break
        case .weekly: units.insert(.weekday)
        }
        return Calendar.current.dateComponents(units,from:date)
    }
    var trigger:UNCalendarNotificationTrigger {
        UNCalendarNotificationTrigger(dateMatching:components,repeats:frequency != .once)
    }
    var summary:String {
        let when = frequency == .once ? date : (trigger.nextTriggerDate() ?? date)
        return frequency.title + " · " + when.formatted(date:.abbreviated,time:.shortened)
    }
    static func prefix(_ archive:ChatArchive) -> String { "chat.reminder." + archive.folder.lastPathComponent + "." }
    func identifier(_ archive:ChatArchive) -> String { Self.prefix(archive) + id.uuidString }
    static func load(_ archive:ChatArchive) throws -> [Self] {
        let url = archive.folder.appendingPathComponent("reminders.json")
        guard FileManager.default.fileExists(atPath:url.path) else { return [] }
        return try JSONDecoder().decode([Self].self,from:Data(contentsOf:url))
    }
    static func save(_ items:[Self],in archive:ChatArchive) throws {
        ChatArchive.writeLock.lock()
        defer { ChatArchive.writeLock.unlock() }
        try JSONEncoder().encode(items).write(to:archive.folder.appendingPathComponent("reminders.json"),options:[.atomic,.completeFileProtection])
        archive.backup?.schedule()
    }
}

final class ScheduledController: CollectionBrowser {
    private let archive:ChatArchive
    private var reminders:[LocalReminder] = []
    private let notifications = UNUserNotificationCenter.current()
    private var permissionDenied = false
    private var loaded = false
    private var saving = false
    private var timer:Timer?
    private let titleText = L10n.string("Scheduled", table: .common)
    private let createLabel = L10n.string("common.scheduled.new_reminder", table: .common)
    private let pausedLabel = L10n.string("common.scheduled.save_paused", table: .common)
    private let settingsLabel = L10n.string("Manage notifications", table: .common)

    init(archive:ChatArchive) {
        self.archive = archive
        super.init(nibName:nil,bundle:nil)
        _ = asPage()
    }
    required init?(coder:NSCoder) { fatalError() }

    /// Notification payloads never include a user's reminder text.
    static func signOut(_ archive:ChatArchive) {
        let prefix = LocalReminder.prefix(archive)
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            center.removePendingNotificationRequests(withIdentifiers:requests.map(\.identifier).filter { $0.hasPrefix(prefix) })
        }
        center.getDeliveredNotifications { notes in
            center.removeDeliveredNotifications(withIdentifiers:notes.map { $0.request.identifier }.filter { $0.hasPrefix(prefix) })
        }
        do {
            let now = Date()
            var items = try LocalReminder.load(archive)
            guard !items.isEmpty else { return }
            for i in items.indices where items[i].state(at:now) == .active { items[i].paused = true }
            try LocalReminder.save(items,in:archive)
        } catch {
            NSLog("Unable to pause saved reminders on sign out: %@",error.localizedDescription)
        }
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        configure(titleText,hint:L10n.string("common.scheduled.search_tasks", table: .common),tabs:LocalReminder.State.allCases.map(\.title),plus:createLabel)
        NotificationCenter.default.addObserver(self,selector:#selector(refresh),name:UIApplication.didBecomeActiveNotification,object:nil)
    }
    override func viewDidAppear(_ animated:Bool) {
        super.viewDidAppear(animated)
        refresh()
    }
    override func viewWillDisappear(_ animated:Bool) {
        super.viewWillDisappear(animated); timer?.invalidate()
    }
    @objc private func refresh() {
        guard !saving else { return }
        do {
            reminders = try LocalReminder.load(archive)
            loaded = true
            render()
            Task { [weak self] in
                guard let self else { return }
                let settings = await notifications.notificationSettings()
                let denied = settings.authorizationStatus == .denied
                if denied != permissionDenied { permissionDenied = denied; render() }
            }
        } catch {
            loaded = false
            show([Entry(title:L10n.string("common.scheduled.couldn_t_load_reminders", table: .common),detail:L10n.string("Retry", table: .common),icon:"arrow.clockwise",open:{ [weak self] in self?.refresh() })],empty:"")
        }
    }
    private var samples:[(String,String,String,LocalReminder.Frequency)] {
        [
            ("laptopcomputer",L10n.string("common.scheduled.software_updates", table: .common),L10n.string("common.scheduled.check_release_notes_for_tools", table: .common),.weekly),
            ("newspaper",L10n.string("common.scheduled.news_roundup", table: .common),L10n.string("common.scheduled.catch_up_on_today_s", table: .common),.daily),
            ("envelope",L10n.string("common.scheduled.inbox_review", table: .common),L10n.string("common.scheduled.take_a_few_minutes_to", table: .common),.daily),
            ("book",L10n.string("common.scheduled.weekend_reading", table: .common),L10n.string("common.scheduled.pick_something_from_your_reading", table: .common),.weekly),
            ("tag",L10n.string("common.scheduled.price_check", table: .common),L10n.string("common.scheduled.check_the_price_of_an", table: .common),.daily),
            ("ticket",L10n.string("common.scheduled.find_concerts", table: .common),L10n.string("common.scheduled.look_for_new_shows_near", table: .common),.weekly)
        ]
    }
    override func render() {
        guard loaded else { return }
        timer?.invalidate()
        let now = Date()
        let state = LocalReminder.State(rawValue:selection) ?? .active
        if let due = reminders.filter({ $0.frequency == .once && $0.state(at:now) == .active }).map(\.date).min() {
            timer = Timer.scheduledTimer(withTimeInterval:max(0.5,due.timeIntervalSince(now)),repeats:false) { [weak self] _ in
                Task { @MainActor in self?.render() }
            }
        }
        var rows:[Entry] = []
        if permissionDenied && state == .active && query.isEmpty {
            rows.append(Entry(title:L10n.string("common.scheduled.notifications_are_off", table: .common),detail:settingsLabel,icon:"bell.slash",open:{ [weak self] in self?.settings() }))
        }
        let tasks = reminders.filter { $0.state(at:now) == state && (query.isEmpty || $0.title.localizedStandardContains(query)) }
        for item in tasks.sorted(by:{ $0.date < $1.date }) {
            rows.append(Entry(title:item.title,detail:item.summary,icon:state == .completed ? "checkmark.circle" : state == .paused ? "pause.circle" : "bell",
                              more:{ [weak self] in self?.options(item) },open:{ [weak self] in self?.edit(item) }))
        }
        if state == .active && query.isEmpty {
            rows.append(Entry(title:L10n.string("common.scheduled.recommended", table: .common),icon:"",style:.heading))
            for (icon,name,detail,frequency) in samples {
                rows.append(Entry(title:name,detail:detail,icon:icon,color:TideTheme.reply.color,style:.suggestion,open:{ [weak self] in
                    let calendar = Calendar.current
                    let when = calendar.nextDate(after:Date(),matching:DateComponents(hour:9,minute:0,weekday:icon == "book" ? 7 : nil),matchingPolicy:.nextTime) ?? Date().addingTimeInterval(3600)
                    self?.edit(LocalReminder(title:name,date:when,frequency:frequency))
                }))
            }
        }
        show(rows,empty:state == .paused ? L10n.string("common.scheduled.no_paused_reminders", table: .common) : L10n.string("common.scheduled.no_completed_reminders", table: .common),icon:state == .paused ? "pause.circle" : "checkmark.circle")
    }
    override func compose() {
        guard loaded else { refresh(); return }
        edit(LocalReminder(title:"",date:Date().addingTimeInterval(3600)))
    }
    private func settings() {
        if let url = URL(string:UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
    }
    private func edit(_ item:LocalReminder) {
        let editor = ReminderEditor(item:item,title:reminders.contains(where:{ $0.id == item.id }) ? L10n.string("common.scheduled.edit_reminder", table: .common) : createLabel)
        editor.save = { [weak self] changed in self?.activate(changed) }
        present(editor,animated:true)
    }
    private func options(_ item:LocalReminder) {
        var items:[PaletteItem] = []
        let state = item.state(at:Date())
        if state == .active {
            items.append(PaletteItem(L10n.string("Pause", table: .common),icon:"pause") { [weak self] in
                var change = item; change.paused = true; self?.deactivate(change)
            })
        } else if state == .paused {
            items.append(PaletteItem(L10n.string("Resume", table: .common),icon:"play") { [weak self] in
                if item.date <= Date() && item.frequency == .once { self?.edit(item) }
                else { self?.activate(item) }
            })
        }
        if state != .completed {
            items.append(PaletteItem(L10n.string("common.scheduled.mark_completed", table: .common),icon:"checkmark.circle") { [weak self] in
                var change = item; change.completed = true; change.paused = false; self?.deactivate(change)
            })
        }
        items.append(PaletteItem("Delete",destructive:true) { [weak self] in
            guard let self else { return }
            ActionPalette(L10n.string("common.scheduled.delete_reminder", table: .common),detail:item.title).show(in:self,submit:"Delete",destructive:true) { [weak self] _ in
                self?.deactivate(item,delete:true)
            }
        })
        ActionPalette(item.title,items:items).show(in:self)
    }
    private func persist(_ item:LocalReminder,delete:Bool = false) throws {
        var next = try LocalReminder.load(archive)
        guard next.first(where:{ $0.id == item.id }) == reminders.first(where:{ $0.id == item.id }) else {
            throw ChatFault(status:409,message:L10n.string("errors.scheduled.this_reminder_changed_reopen_it", table: .errors))
        }
        next.removeAll { $0.id == item.id }
        if !delete { next.append(item) }
        try LocalReminder.save(next,in:archive)
        reminders = next
        if !delete { search.text = nil; setTab(item.state(at:Date()).rawValue) }
        render()
        TouchFeedback.shared.play(.confirm)
    }
    private func deactivate(_ item:LocalReminder,delete:Bool = false) {
        do {
            try persist(item,delete:delete)
            let id = item.identifier(archive)
            notifications.removePendingNotificationRequests(withIdentifiers:[id])
            notifications.removeDeliveredNotifications(withIdentifiers:[id])
        } catch { problem(error.localizedDescription) }
    }
    private func activate(_ item:LocalReminder) {
        guard !saving else { return }
        saving = true
        view.isUserInteractionEnabled = false
        Task { [self] in
            defer { saving = false; view.isUserInteractionEnabled = true }
            var active = item; active.paused = false; active.completed = false
            do {
                let allowed = try await notifications.requestAuthorization(options:[.alert,.sound])
                permissionDenied = !allowed
                guard allowed else {
                    render()
                    ActionPalette(L10n.string("common.scheduled.notifications_are_off", table: .common),detail:L10n.string("common.scheduled.allow_notifications_in_settings_or", table: .common),items:[
                        PaletteItem(pausedLabel,icon:"pause.circle") { [weak self] in
                            var copy = active; copy.paused = true; self?.deactivate(copy)
                        },
                        PaletteItem(settingsLabel,icon:"gearshape") { [weak self] in self?.settings() }
                    ]).show(in:self)
                    return
                }
                guard active.trigger.nextTriggerDate() != nil else { edit(active); return }
                let id = item.identifier(archive)
                let pending = await notifications.pendingNotificationRequests()
                let previous = pending.first { $0.identifier == id }
                guard previous != nil || pending.count < 64 else {
                    throw ChatFault(status:0,message:L10n.string("errors.scheduled.pause_another_reminder_to_schedule", table: .errors))
                }
                let content = UNMutableNotificationContent()
                content.title = "Veloxity"
                content.body = L10n.string("common.scheduled.you_have_a_scheduled_reminder", table: .common)
                content.sound = .default
                try await notifications.add(UNNotificationRequest(identifier:id,content:content,trigger:active.trigger))
                do { try persist(active) }
                catch {
                    notifications.removePendingNotificationRequests(withIdentifiers:[id])
                    if let previous { try await notifications.add(previous) }
                    throw error
                }
            } catch {
                ActionPalette(L10n.string("common.scheduled.couldn_t_schedule_reminder", table: .common),detail:error.localizedDescription,items:[
                    PaletteItem("Retry") { [weak self] in self?.activate(item) },
                    PaletteItem("Edit") { [weak self] in self?.edit(item) }
                ]).show(in:self)
            }
        }
    }
}

private final class ReminderEditor: UIViewController,UITextFieldDelegate {
    private var item:LocalReminder
    private let field = UITextField()
    private let date = UIDatePicker()
    private let recurrence = UISegmentedControl(items:LocalReminder.Frequency.allCases.map(\.title))
    private let explanation = label("",.caption,color:TideTheme.reply)
    private lazy var done = GlyphButton("checkmark",L10n.string("common.scheduled.schedule_reminder", table: .common),primary:true) { [weak self] in self?.submit() }
    var save:((LocalReminder)->Void)?

    init(item:LocalReminder,title:String) {
        self.item = item
        super.init(nibName:nil,bundle:nil)
        self.title = title
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = [.medium(),.large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 28
        }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TideTheme.paper.color
        let close = GlyphButton("xmark","Close") { [weak self] in self?.dismiss(animated:true) }
        var saveStyle = UIButton.Configuration.tideGlass(primary:true)
        saveStyle.cornerStyle = .capsule
        saveStyle.contentInsets = .zero
        saveStyle.baseForegroundColor = TideTheme.onAccent
        saveStyle.baseBackgroundColor = TideTheme.controlAccent.color
        saveStyle.image = UIImage(icon:"checkmark",withConfiguration:UIImage.SymbolConfiguration(pointSize:18,weight:.semibold))
        done.backgroundColor = .clear
        done.configuration = saveStyle
        let heading = label(title ?? "",.list)
        heading.accessibilityTraits.insert(.header); heading.textAlignment = .center
        let header = UIStackView(arrangedSubviews:[close,heading,done])
        header.alignment = .center
        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        view.install(header); view.install(scroll)
        field.placeholder = L10n.string("common.scheduled.what_should_i_remember", table: .common)
        field.accessibilityLabel = field.placeholder
        field.text = item.title; field.font = TideTheme.TypeRole.title.font
        field.adjustsFontForContentSizeCategory = true; field.clearButtonMode = .whileEditing
        field.returnKeyType = .done; field.delegate = self
        field.addTarget(self,action:#selector(update),for:.editingChanged)
        date.preferredDatePickerStyle = .compact
        date.tintColor = TideTheme.controlAccent.color
        date.contentHorizontalAlignment = .leading
        date.date = item.date
        date.addTarget(self,action:#selector(update),for:.valueChanged)
        recurrence.selectedSegmentIndex = item.frequency.rawValue
        recurrence.setTitleTextAttributes([.font:TideTheme.TypeRole.meta.font,.foregroundColor:TideTheme.ink.color],for:.normal)
        if #unavailable(iOS 26) { recurrence.selectedSegmentTintColor = TideTheme.button.color }
        recurrence.addTarget(self,action:#selector(update),for:.valueChanged)
        recurrence.accessibilityLabel = L10n.string("accessibility.scheduled.repeat", table: .accessibility)
        let local = label(L10n.string("common.scheduled.this_iphone_sends_a_private", table: .common),.meta,color:TideTheme.secondary)
        let column = UIStackView(arrangedSubviews:[field,recurrence,date,explanation,local])
        column.axis = .vertical; column.spacing = 16
        scroll.install(column)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo:view.safeAreaLayoutGuide.leadingAnchor,constant:18),
            header.trailingAnchor.constraint(equalTo:view.safeAreaLayoutGuide.trailingAnchor,constant:-18),
            header.topAnchor.constraint(equalTo:view.safeAreaLayoutGuide.topAnchor,constant:18),
            scroll.topAnchor.constraint(equalTo:header.bottomAnchor,constant:8),
            scroll.leadingAnchor.constraint(equalTo:header.leadingAnchor),scroll.trailingAnchor.constraint(equalTo:header.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo:view.keyboardLayoutGuide.topAnchor),
            column.topAnchor.constraint(equalTo:scroll.contentLayoutGuide.topAnchor,constant:12),
            column.bottomAnchor.constraint(equalTo:scroll.contentLayoutGuide.bottomAnchor,constant:-16),
            column.leadingAnchor.constraint(equalTo:scroll.contentLayoutGuide.leadingAnchor,constant:4),
            column.trailingAnchor.constraint(equalTo:scroll.contentLayoutGuide.trailingAnchor,constant:-4),
            column.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor,constant:-8),
            field.heightAnchor.constraint(greaterThanOrEqualToConstant:50),
            date.heightAnchor.constraint(greaterThanOrEqualToConstant:44),
            recurrence.heightAnchor.constraint(greaterThanOrEqualToConstant:TideTheme.hit)
        ])
        update()
    }
    override func viewDidAppear(_ animated:Bool) {
        super.viewDidAppear(animated)
        if item.title.isEmpty { field.becomeFirstResponder() }
    }
    func textFieldShouldReturn(_ textField:UITextField)->Bool { textField.resignFirstResponder(); return true }
    @objc private func update() {
        item.frequency = LocalReminder.Frequency(rawValue:recurrence.selectedSegmentIndex) ?? .once
        let mode:UIDatePicker.Mode = item.frequency == .daily ? .time : .dateAndTime
        if date.datePickerMode != mode { date.datePickerMode = mode }
        item.title = (field.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        item.date = Calendar.current.dateInterval(of:.minute,for:date.date)?.start ?? date.date
        let next = item.trigger.nextTriggerDate()
        let valid = next != nil && (item.frequency != .once || item.date > Date())
        done.isEnabled = valid && !item.title.isEmpty && item.title.count <= 180
        done.alpha = done.isEnabled ? 1 : 0.42
        explanation.textColor = TideTheme.reply.color
        if item.title.count > 180 {
            explanation.text = L10n.string("common.scheduled.use_up_to_180_characters", table: .common)
            explanation.textColor = .systemRed
        } else if valid,let next {
            let prefix = item.frequency == .weekly ? L10n.string("common.scheduled.weekly_next_on", table: .common) : L10n.string("common.scheduled.next_reminder_on", table: .common)
            explanation.text = prefix + next.formatted(.dateTime.weekday().day().month().hour().minute())
        } else {
            explanation.text = L10n.string("common.scheduled.choose_a_time_in_the", table: .common)
            explanation.textColor = .systemRed
        }
    }
    private func submit() {
        update()
        guard done.isEnabled else { return }
        dismiss(animated:true) { [save,item] in save?(item) }
    }
}
