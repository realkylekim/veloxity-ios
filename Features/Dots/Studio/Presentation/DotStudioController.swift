import UIKit
import AVFAudio
import SwiftUI
import UserNotifications
import AppIntents

final class DotStudioController: UINavigationController {
    private let onClose:(() -> Void)?

    fileprivate let formatsMarkdown: Bool

    init(formatsMarkdown: Bool = true, onClose:(() -> Void)? = nil) {
        self.formatsMarkdown = formatsMarkdown
        self.onClose = onClose
        super.init(nibName:nil,bundle:nil)
        _ = asPage()
        viewControllers = [StudioLibrary()]
        navigationBar.tintColor = TideTheme.controlAccent.color
        view.backgroundColor = TideTheme.paper.color
        view.clipsToBounds = true
    }

    required init?(coder:NSCoder) { fatalError() }

    fileprivate func closeStudio() {
        if let onClose { onClose() } else { finishDetail() }
    }
}

final class StudioViewport: UIScrollView {
    override func touchesShouldCancel(in view:UIView) -> Bool {
        view is UIButton || super.touchesShouldCancel(in:view)
    }
}


/// Reuse the actual buttons across resizes. Reparenting only when a column
/// changes keeps both VoiceOver focus and the inverse zoom source stable.
private final class StudioRoster: UIStackView {
    let buttons:[UIButton]
    private var columns = 0

    init(buttons:[UIButton]) {
        self.buttons = buttons
        super.init(frame:.zero)
        axis = .vertical
        spacing = 18
    }

    required init(coder:NSCoder) { fatalError() }

    func arrange(width:CGFloat) {
        let minimum = max(106,UIFontMetrics(forTextStyle:.body).scaledValue(for:104))
        let next = StudioGrid.columns(width:width,count:buttons.count,minimum:minimum)
        guard next != columns else { return }
        columns = next
        buttons.forEach { $0.removeFromSuperview() }
        arrangedSubviews.forEach { $0.removeFromSuperview() }
        for first in stride(from:0,to:buttons.count,by:columns) {
            let row = UIStackView()
            row.distribution = .fillEqually
            row.alignment = .top
            row.spacing = 8
            for offset in 0..<columns {
                let index = first + offset
                if buttons.indices.contains(index) { row.addArrangedSubview(buttons[index]) }
                else { row.addArrangedSubview(UIView()) }
            }
            addArrangedSubview(row)
        }
    }
}

class StudioPage: UIViewController {
    let stack = UIStackView()
    let scroll = StudioViewport()
    let api = ChatAPI()
    private var work:Task<Void,Never>?
    private var poll:Task<Void,Never>?
    private var margin:NSLayoutConstraint!
    private var lastResponse:NSDictionary?
    private var needsPolling = false
    var fixedHeader:UIView? { nil }
    var includeWorkspace:Bool { false }
    private var saving = false
    var resource:String? { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.backButtonDisplayMode = .minimal
        view.backgroundColor = TideTheme.paper.color
        view.tintColor = TideTheme.controlAccent.color
        view.install(scroll)
        if let header = fixedHeader {
            view.install(header)
            let safe = view.safeAreaLayoutGuide
            NSLayoutConstraint.activate([
                header.topAnchor.constraint(equalTo:safe.topAnchor,constant:16),
                header.heightAnchor.constraint(equalToConstant:44),
                header.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
                header.widthAnchor.constraint(lessThanOrEqualTo:safe.widthAnchor,constant:-32),
                header.widthAnchor.constraint(lessThanOrEqualToConstant:680)
            ])
            let width = header.widthAnchor.constraint(equalTo:safe.widthAnchor,constant:-32)
            width.priority = .defaultHigh
            width.isActive = true
        }
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        if fixedHeader == nil {
            let upper = UIView()
            upper.isUserInteractionEnabled = false
            view.install(upper)
            NSLayoutConstraint.activate([
                upper.leadingAnchor.constraint(equalTo:scroll.leadingAnchor),
                upper.trailingAnchor.constraint(equalTo:scroll.trailingAnchor),
                upper.topAnchor.constraint(equalTo:scroll.topAnchor),
                upper.bottomAnchor.constraint(equalTo:view.safeAreaLayoutGuide.topAnchor)
            ])
            scroll.tideEdges(top:[upper],bottom:[])
            scroll.tidePageEdges()
        }
        scroll.install(stack)
        stack.axis = .vertical
        stack.spacing = 10
        let content = scroll.contentLayoutGuide, frame = scroll.frameLayoutGuide
        margin = stack.widthAnchor.constraint(equalTo:frame.widthAnchor,constant:-44)
        margin.priority = .init(999)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo:view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo:view.safeAreaLayoutGuide.trailingAnchor),
            scroll.topAnchor.constraint(equalTo:fixedHeader == nil ? view.topAnchor : view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo:fixedHeader == nil ? view.keyboardLayoutGuide.topAnchor : view.bottomAnchor),
            stack.centerXAnchor.constraint(equalTo:frame.centerXAnchor),
            content.widthAnchor.constraint(equalTo:frame.widthAnchor),
            stack.topAnchor.constraint(equalTo:content.topAnchor,constant:18),
            stack.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-56),
            stack.widthAnchor.constraint(lessThanOrEqualTo:frame.widthAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant:680), margin
        ])
        if resource != nil {
            let refresh = UIRefreshControl()
            refresh.addAction(UIAction { [weak self] _ in self?.reload() },for:.valueChanged)
            scroll.refreshControl = refresh
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        margin.constant = -2 * workspaceSpacing.controls
        if fixedHeader != nil {
            let bottom = view.safeAreaInsets.bottom + 68
            if scroll.contentInset.bottom != bottom {
                scroll.contentInset.bottom = bottom
                scroll.verticalScrollIndicatorInsets.bottom = bottom
            }
        }
    }

    override func viewWillAppear(_ animated:Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    override func viewDidDisappear(_ animated:Bool) {
        super.viewDidDisappear(animated)
        poll?.cancel()
        if !saving { work?.cancel() }
    }

    private func clear() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    }

    func render(_ value:Object) throws -> Bool { false }

    func showLoading() {
        let spinner = UIActivityIndicatorView(style:.medium)
        spinner.startAnimating()
        stack.addArrangedSubview(spinner)
    }

    final func reload() {
        guard let resource, !saving else {
            scroll.refreshControl?.endRefreshing()
            return
        }
        poll?.cancel()
        work?.cancel()
        if lastResponse == nil {
            clear()
            showLoading()
        }
        work = Task { [weak self, api] in
            do {
                var value = try await api.json(resource)
                if self?.includeWorkspace == true {
                    value["workspace"] = try await api.json("dots")
                }
                guard !Task.isCancelled, let self else { return }
                self.scroll.refreshControl?.endRefreshing()
                if self.lastResponse != value as NSDictionary {
                    self.clear()
                    self.needsPolling = try self.render(value)
                    self.lastResponse = value as NSDictionary
                }
                if self.needsPolling, self.view.window != nil {
                    self.poll = Task { [weak self] in
                        try? await Task.sleep(for:.seconds(5))
                        guard !Task.isCancelled, self?.viewIfLoaded?.window != nil else { return }
                        self?.reload()
                    }
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.lastResponse = nil
                self.scroll.refreshControl?.endRefreshing()
                self.clear()
                self.navigationItem.rightBarButtonItems = nil
                let note = InkNote(.offline,L10n.string("dots.dot_studio.couldn_t_refresh", table: .dots),error.localizedDescription)
                self.stack.addArrangedSubview(note)
                self.stack.setCustomSpacing(24,after:note)
                self.primary(L10n.string("dots.dot_studio.try_again", table: .dots),"arrow.clockwise") { [weak self] in self?.reload() }
            }
        }
    }

    func submit(_ path:String, _ method:String = "POST", _ body:Object? = nil,
                then:@escaping (Object) -> Void) {
        guard !saving else { return }
        saving = true
        view.endEditing(true)
        work?.cancel()
        poll?.cancel()
        let previous = navigationItem.rightBarButtonItems
        let spinner = UIActivityIndicatorView(style:.medium)
        spinner.startAnimating()
        navigationItem.rightBarButtonItem = UIBarButtonItem(customView:spinner)
        stack.isUserInteractionEnabled = false
        work = Task { [weak self,api] in
            let result:Result<Object,Error>
            do {
                result = .success(try await api.json(path,method,body))
                if path == "dots" || (path.hasPrefix("dots/") && UUID(uuidString:String(path.dropFirst(5))) != nil) {
                    VeloxityShortcuts.updateAppShortcutParameters()
                }
            } catch { result = .failure(error) }
            guard let self else { return }
            self.saving = false
            self.navigationItem.rightBarButtonItems = previous
            self.stack.isUserInteractionEnabled = true
            guard self.navigationController?.topViewController === self else { return }
            switch result {
            case .success(let value):
                TouchFeedback.shared.play(.success)
                then(value)
            case .failure(let error):
                self.alert(error.localizedDescription)
                self.reload()
            }
        }
    }

    func alert(_ text:String) {
        TouchFeedback.shared.play(.warning)
        ActionPalette(L10n.string("dots.dot_studio.check_details", table: .dots),detail:text,
                      items:[PaletteItem(L10n.string("dots.dot_studio.ok", table: .dots),icon:"checkmark") {}]).show(in:self)
    }

    func confirm(_ text:String, _ command:String, action:@escaping ()->Void) {
        ActionPalette(text).show(in:self,submit:command,destructive:true) { _ in action() }
    }

    func push(_ page:UIViewController) {
        guard let navigationController,navigationController.topViewController === self,
              navigationController.transitionCoordinator == nil else { return }
        navigationController.pushViewController(page,animated:true)
    }

    func bind(_ button:UIButton,action:@escaping ()->Void) {
        button.addAction(UIAction { _ in action() },for:.touchUpInside)
    }
    func back() { navigationController?.popViewController(animated:true) }

    func item(_ symbol:String, _ name:String, action:@escaping ()->Void) -> UIBarButtonItem {
        let button = UIBarButtonItem(image:UIImage(icon:symbol,withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.regular)),primaryAction:UIAction { _ in action() })
        button.accessibilityLabel = name
        return button
    }

    func heading(_ text:String, _ detail:String? = nil) {
        if let previous = stack.arrangedSubviews.last { stack.setCustomSpacing(28,after:previous) }
        let title = label(text,.title)
        title.setContentCompressionResistancePriority(.required,for:.vertical)
        title.accessibilityTraits.insert(.header)
        stack.addArrangedSubview(title)
        if let detail, !detail.isEmpty { note(detail) }
    }

    func note(_ text:String) {
        let value = label(text,.caption,color:TideTheme.reply)
        value.setContentCompressionResistancePriority(.required,for:.vertical)
        stack.addArrangedSubview(value)
    }

    private func line(_ title:String, _ detail:String?, _ symbol:String, _ image:UIImage?,
                      _ trailing:UIView, _ destructive:Bool) -> UIStackView {
        let icon = UIImageView(image:image ?? glyph(symbol,withConfiguration:UIImage.SymbolConfiguration(pointSize:21,weight:.regular)))
        icon.contentMode = image == nil ? .center : .scaleAspectFit
        icon.tintColor = destructive ? .systemRed : TideTheme.controlAccent.color
        let size:CGFloat = image == nil ? 30 : 48
        icon.widthAnchor.constraint(equalToConstant:size).isActive = true
        icon.heightAnchor.constraint(equalToConstant:size).isActive = true
        let text = UIStackView()
        text.axis = .vertical
        text.spacing = 3
        let name = label(title,.list)
        if destructive { name.textColor = .systemRed }
        name.numberOfLines = 3
        text.addArrangedSubview(name)
        if let detail, !detail.isEmpty {
            let sub = label(detail,.caption,color:TideTheme.reply)
            sub.setContentCompressionResistancePriority(.required,for:.vertical)
            sub.numberOfLines = 3
            text.addArrangedSubview(sub)
        }
        let row = UIStackView(arrangedSubviews:[icon,text,trailing])
        row.alignment = .center
        row.spacing = 12
        row.heightAnchor.constraint(greaterThanOrEqualToConstant:48).isActive = true
        trailing.setContentHuggingPriority(.required,for:.horizontal)
        trailing.setContentCompressionResistancePriority(.required,for:.horizontal)
        return row
    }

    func row(_ title:String, _ symbol:String, _ detail:String? = nil, image:UIImage? = nil,
             destructive:Bool = false, key:String? = nil, action:@escaping ()->Void) {
        let button = PressFeedbackButton(type:.custom)
        let chevron = UIImageView(image:UIImage(icon:"chevron.forward",withConfiguration:UIImage.SymbolConfiguration(pointSize:13,weight:.semibold)))
        chevron.tintColor = .tertiaryLabel
        chevron.isHidden = destructive
        let row = line(title,detail,symbol,image,chevron,destructive)
        row.isUserInteractionEnabled = false
        button.install(row)
        row.pinEdges(to:button)
        button.accessibilityLabel = title
        button.accessibilityValue = detail
        bind(button,action:action)
        stack.addArrangedSubview(button)
    }

    @discardableResult func toggle(_ title:String, _ symbol:String, _ detail:String?, _ enabled:Bool,
                                   image:UIImage? = nil) -> UISwitch {
        let control = AccentSwitch()
        control.isOn = enabled
        control.accessibilityLabel = title
        control.accessibilityHint = detail
        let row = line(title,detail,symbol,image,control,false)
        stack.addArrangedSubview(row)
        return control
    }

    func primary(_ title:String, _ icon:String, action:@escaping ()->Void) {
        var config = UIButton.Configuration.tideGlass(primary:true)
        config.image = UIImage(icon:icon)
        config.imagePadding = 8
        config.title = title
        config.baseBackgroundColor = TideTheme.controlAccent.color
        config.baseForegroundColor = TideTheme.onAccent
        let button = PressFeedbackButton(type:.custom)
        button.configuration = config
        button.heightAnchor.constraint(greaterThanOrEqualToConstant:50).isActive = true
        bind(button,action:action)
        let row = UIStackView(arrangedSubviews:[button])
        row.axis = .vertical
        row.alignment = .center
        stack.addArrangedSubview(row)
    }

    func history(_ snapshot:StudioSnapshot, _ runs:[StudioRun]) {
        guard !runs.isEmpty else { return }
        heading(L10n.string("dots.dot_journal_schema.activity", table: .dots))
        for run in runs {
            let owner = snapshot.owner(run.dotId,run.groupId)
            row(run.displayTask,run.symbol,"\(owner) · \(run.statusLabel) · \(studioTimestamp(run.updatedAt))",key:run.id) { [weak self] in
                self?.push(StudioActivity(snapshot,run.id))
            }
        }
    }
}

private final class StudioLibrary: StudioPage {
    override var resource:String? { "dots" }
    private var snapshot:StudioSnapshot?
    private weak var roster:StudioRoster?

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        roster?.arrange(width:stack.bounds.width)
    }

    private func member(_ dot:StudioDot,in data:StudioSnapshot) -> UIButton {
        let button = PressFeedbackButton(type:.custom)
        let avatar = UIImageView(image:dot.portrait(72))
        avatar.contentMode = .scaleAspectFit
        avatar.widthAnchor.constraint(equalToConstant:72).isActive = true
        avatar.heightAnchor.constraint(equalToConstant:72).isActive = true
        avatar.alpha = dot.enabled ? 1 : 0.48
        let name = label(dot.name,.list)
        name.numberOfLines = 2
        name.textAlignment = .center
        name.lineBreakMode = .byTruncatingTail
        let content = UIStackView(arrangedSubviews:[avatar,name])
        content.axis = .vertical
        content.alignment = .center
        content.spacing = 6
        content.isUserInteractionEnabled = false
        button.install(content)
        content.pinEdges(to:button)
        let active = data.runs(for:.dot(dot.id)).first { !StudioRun.actions($0.status).isEmpty }
        let status = dot.enabled ? active?.statusLabel : L10n.string("dots.dot_studio.disabled", table: .dots)
        if let status {
            let caption = label(status,.meta,color:TideTheme.reply)
            caption.textAlignment = .center
            content.addArrangedSubview(caption)
        }
        button.accessibilityLabel = dot.name
        button.accessibilityValue = [status,dot.goal].compactMap { $0 }.joined(separator:", ")
        button.accessibilityIdentifier = "studio.dot.\(dot.id)"
        bind(button) { [weak self] in
            self?.push(StudioProfile(data,.dot(dot.id)))
        }
        return button
    }

    private func groupPortrait(_ group:StudioGroup, in data:StudioSnapshot) -> UIImage {
        let portraits = group.members.compactMap { id in data.dots.first { $0.id == id } }
        return UIGraphicsImageRenderer(size:.init(width:48,height:48)).image { _ in
            for (index,dot) in portraits.prefix(2).enumerated().reversed() {
                dot.portrait(34).draw(in:CGRect(x:index == 0 ? 0 : 14,y:index == 0 ? 13 : 1,width:34,height:34))
            }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Dot Studio"
        navigationItem.leftBarButtonItem = item("chevron.backward",L10n.string("dots.dot_personality.back", table: .dots)) { [weak self] in
            (self?.navigationController as? DotStudioController)?.closeStudio()
        }
    }

    private func create() {
        guard let snapshot else { return }
        let editor = PersonalityEditor(nil) { [weak self] genome in
            let editor = StudioEditor(snapshot,.dot(nil))
            editor.genome = genome
            self?.push(editor)
        }
        present(editor,animated:true)
    }

    override func render(_ value:Object) throws -> Bool {
        let data = try StudioSnapshot.parse(value)
        snapshot = data
        KeyboardDeck.refresh(data.eligible)
        let audit = item("clock.arrow.circlepath",L10n.string("dots.dot_studio.activity_log", table: .dots)) { [weak self] in
            self?.push(StudioLog(data,after:0))
        }
        if data.dots.isEmpty {
            navigationItem.rightBarButtonItems = data.runs.isEmpty ? nil : [audit]
            let cast = UIStackView()
            cast.alignment = .center
            cast.spacing = -12
            cast.isAccessibilityElement = false
            for (index, style) in [BotProfile.Character.sunny,.cloud,.sprout].enumerated() {
                var profile = BotProfile()
                profile.character = style
                let size:CGFloat = index == 1 ? 116 : 66
                let icon = UIImageView(image:profile.avatar(size:size))
                icon.contentMode = .scaleAspectFit
                icon.widthAnchor.constraint(equalToConstant:size).isActive = true
                icon.heightAnchor.constraint(equalToConstant:size).isActive = true
                if index == 1 { icon.layer.zPosition = 1 }
                else { icon.transform = CGAffineTransform(rotationAngle:index == 0 ? -0.18 : 0.18).translatedBy(x:0,y:16) }
                cast.addArrangedSubview(icon)
            }
            let hero = UIStackView()
            hero.axis = .vertical
            hero.alignment = .center
            hero.spacing = 12
            hero.isLayoutMarginsRelativeArrangement = true
            hero.directionalLayoutMargins = .init(top:64,leading:12,bottom:18,trailing:12)
            hero.addArrangedSubview(cast)
            hero.setCustomSpacing(28,after:cast)
            let headline = label(L10n.string("dots.dot_studio.meet_your_team", table: .dots),.title)
            headline.accessibilityTraits.insert(.header)
            let subtitle = label(L10n.string("dots.dot_studio.give_a_dot_a_goal", table: .dots),.aside,color:TideTheme.reply)
            headline.textAlignment = .center
            subtitle.textAlignment = .center
            subtitle.widthAnchor.constraint(lessThanOrEqualToConstant:330).isActive = true
            hero.addArrangedSubview(headline)
            hero.addArrangedSubview(subtitle)
            stack.addArrangedSubview(hero)
            primary(L10n.string("dots.dot_studio.create_a_dot", table: .dots),"plus") { [weak self] in self?.create() }
        } else {
            let plus = item("plus",L10n.string("dots.dot_studio.create_a_dot", table: .dots)) { [weak self] in self?.create() }
            let inbox = item("tray",L10n.string("dots.dot_studio.dot_inbox", table: .dots)) { [weak self] in self?.push(StudioAttention()) }
            navigationItem.rightBarButtonItems = [plus,inbox,audit]
            heading(L10n.string("dots.dot_studio.my_dots", table: .dots))
            let roster = StudioRoster(buttons:data.dots.map { member($0,in:data) })
            self.roster = roster
            stack.addArrangedSubview(roster)
            roster.arrange(width:stack.bounds.width)
            heading(L10n.string("dots.dot_studio.groups", table: .dots))
            for group in data.groups {
                let names = group.members.map { data.owner($0,nil) }.joined(separator:" · ")
                row(group.name,"person.2",names,image:groupPortrait(group,in:data),key:group.id) { [weak self] in self?.push(StudioProfile(data,.group(group.id))) }
            }
            if data.eligible.count >= 2 {
                row(L10n.string("dots.dot_studio.new_group", table: .dots),"person.2.badge.plus") { [weak self] in
                    self?.push(StudioEditor(data,.group(nil)))
                }
            } else {
                note(L10n.string("dots.dot_studio.enable_collaboration_on_at_least", table: .dots))
            }
        }
        if !data.schedules.isEmpty {
            heading(L10n.string("dots.dot_studio.automations", table: .dots))
            for schedule in data.schedules {
                let event = schedule.eventKey ?? ""
                let owner = data.owner(schedule.dotId,schedule.groupId)
                let when = !schedule.enabled ? L10n.string("dots.dot_studio.inactive", table: .dots) :
                    (event.isEmpty ? studioTimestamp(schedule.nextAt) : StudioSchedule.eventTitle(event))
                row(schedule.task,event.isEmpty ? "calendar.badge.clock":"bolt.horizontal","\(owner) · \(when)",key:schedule.id) { [weak self] in
                    self?.push(StudioAutomation(schedule,owner))
                }
            }
        }
        history(data,data.runs)
        return !data.dots.isEmpty || !data.schedules.isEmpty
    }
}

private final class StudioProfile: StudioPage {
    private let snapshot:StudioSnapshot
    private let target:StudioTarget

    init(_ snapshot:StudioSnapshot, _ target:StudioTarget) {
        self.snapshot = snapshot
        self.target = target
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }

    private weak var portrait:DotPortrait?
    private func showPortrait(_ dot:StudioDot) {
        title = dot.name
        let avatar = DotPortrait()
        avatar.display(dot.character,size:126)
        avatar.contentMode = .center
        stack.addArrangedSubview(avatar)
        portrait = avatar
    }

    override func showLoading() {
        if case .dot(let id) = target,let dot = snapshot.dots.first(where:{ $0.id == id }) {
            showPortrait(dot)
        }
        super.showLoading()
    }

    override var includeWorkspace:Bool {
        if case .dot = target { return true }
        return false
    }

    override var resource:String? {
        if case .dot(let id) = target { return "dots/\(id)" }
        return "dots"
    }

    override func render(_ value:Object) throws -> Bool {
        var data = snapshot
        let editor:StudioEditor.Mode
        let removal:String
        let canRun:Bool
        switch target {
        case .dot(let id):
            if let workspace = value["workspace"] as? Object {
                data = try StudioSnapshot.parse(workspace)
            }
            let dot = try JSONDecoder().decode(StudioDot.self,from:JSONSerialization.data(withJSONObject:value))
            showPortrait(dot)
            let model = dot.model ?? "auto"
            let mode = dot.environment == "shared" ? L10n.string("dots.dot_studio.collaborative", table: .dots) : L10n.string("dots.dot_studio.isolated", table: .dots)
            let subtitle = label("\(mode) · \(model)",.caption,color:TideTheme.reply)
            subtitle.textAlignment = .center
            stack.addArrangedSubview(subtitle)
            if let goal = dot.goal, !goal.isEmpty {
                let text = label(goal,.aside)
                text.textAlignment = .center
                stack.addArrangedSubview(text)
            }
            row(L10n.string("dots.personality_studio.personality_studio", table: .dots),"waveform.path",DotGenome(dot.dna)?.signature) { [weak self] in
                self?.present(PersonalityEditor(DotGenome(dot.dna),dotID:id,identity:dot.character),animated:true)
            }
            row(L10n.string("dots.personality_studio.autonomy", table: .dots),"clock.badge.checkmark",L10n.string("dots.dot_studio.hours_budget_and_decisions", table: .dots)) { [weak self] in
                self?.push(StudioAttention(id))
            }
            row(L10n.string("dots.dot_activity.journal", table: .dots),"dot.journal",L10n.string("dots.dot_studio.activity_archive_discoveries_and_reflectio", table: .dots)) { [weak self] in
                guard let self else { return }
                let subject = DotJournalSubject(
                    dotId: dot.id,
                    name: dot.name,
                    isCloudDot: true,
                    portrait: dot.portrait(84),
                    identity: .studio(dot)
                )
                let navigator = DotJournalNavigator(
                    openThread: nil,
                    openResearch: nil,
                    openStudioRun: { [weak self] runId in
                        guard let self else { return }
                        self.navigationController?.pushViewController(StudioActivity(data, runId), animated: true)
                    }
                )
                self.push(DotJournalViewController(subject: subject, api: self.api, navigator: navigator, presentsCloseButton: false))
            }
            row(L10n.string("dots.dot_activity.checkpoints", table: .dots),"clock.arrow.circlepath",L10n.string("dots.dot_studio.state_snapshots_diffs_recovery_and", table: .dots)) { [weak self] in
                guard let self else { return }
                self.push(DotCheckpointsViewController(
                    dotId: dot.id,
                    dotName: dot.name,
                    studioDot: dot,
                    portrait: dot.portrait(84),
                    api: self.api,
                    presentsCloseButton: false
                ))
            }
            canRun = dot.enabled
            editor = .dot(dot)
            removal = "dots/\(id)"
            if canRun {
                newTask(data)
                if let goal = dot.goal, !goal.isEmpty {
                    row(L10n.string("dots.dot_studio.monitor_goal", table: .dots),"scope",
                        L10n.string("dots.dot_studio.choose_when_to_check_progress", table: .dots)) { [weak self] in
                        guard let self else { return }
                        let editor = StudioEditor(data,.task(self.target))
                        editor.monitorGoal = goal
                        self.push(editor)
                    }
                }
            } else { note(L10n.string("dots.dot_studio.enable_this_dot_in_edit", table: .dots)) }
            heading(L10n.string("dots.dot_journal_schema.memory", table: .dots))
            if dot.tools?.contains("memory") != true { note(L10n.string("dots.dot_studio.memory_access_is_off", table: .dots)) }
            if let memory = dot.memory, !memory.isEmpty { stack.addArrangedSubview(label(memory,.aside)) }
            if let memories = dot.memories, !memories.isEmpty {
                for memory in memories {
                    note(studioTimestamp(memory.createdAt))
                    stack.addArrangedSubview(label(memory.text,.aside))
                }
                row(L10n.string("dots.dot_studio.forget_learned_memories", table: .dots),"brain",destructive:true) { [weak self] in
                    self?.confirm(L10n.string("dots.dot_studio.clear_learned_memories", table: .dots),L10n.string("dots.dot_studio.clear", table: .dots)) { [weak self] in
                        self?.submit("dots/\(id)/memories","DELETE") { [weak self] _ in self?.reload() }
                    }
                }
            } else if dot.tools?.contains("memory") == true {
                note(L10n.string("dots.dot_studio.no_learned_memories_yet", table: .dots))
            }
        case .group(let id):
            data = try StudioSnapshot.parse(value)
            guard let group = data.groups.first(where:{ $0.id == id }) else {
                throw ChatFault(status:404,message:L10n.string("errors.dot_studio.group_unavailable", table: .errors))
            }
            title = group.name
            editor = .group(group)
            removal = "dots/groups/\(id)"
            canRun = group.members.allSatisfy { key in data.eligible.contains { $0.id == key } }
            let cast = UIStackView()
            cast.spacing = group.members.count > 2 ? -6 : 2
            cast.alignment = .center
            for member in group.members {
                guard let dot = data.dots.first(where:{ $0.id == member }) else { continue }
                let avatar = DotPortrait()
                avatar.display(dot.character,size:group.members.count > 2 ? 60 : 86)
                avatar.contentMode = .scaleAspectFit
                cast.addArrangedSubview(avatar)
            }
            let hero = UIStackView(arrangedSubviews:[cast])
            hero.axis = .vertical
            hero.alignment = .center
            stack.addArrangedSubview(hero)
            if canRun { newTask(data) } else { note(L10n.string("dots.dot_studio.check_each_member_s_collaboration", table: .dots)) }
            heading(L10n.string("dots.dot_studio.members", table: .dots))
            for name in group.members {
                guard let dot = data.dots.first(where:{ $0.id == name }) else { continue }
                row(dot.name,"person",dot.goal,image:dot.portrait(48)) { [weak self] in
                    self?.push(StudioProfile(data,.dot(dot.id)))
                }
            }
        }
        navigationItem.rightBarButtonItem = item("pencil",L10n.string("dots.dot_journal.edit", table: .dots)) { [weak self] in
            self?.push(StudioEditor(data,editor))
        }
        let runs = data.runs(for:target)
        history(data,runs)
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(36,after:last) }
        let remove = L10n.string("dots.dot_studio.delete", table: .dots) + (title ?? "")
        row(remove,"trash",destructive:true) { [weak self] in
            self?.confirm(remove + "?",L10n.string("dots.dot_journal.delete", table: .dots)) { [weak self] in
                self?.submit(removal,"DELETE") { [weak self] _ in self?.back() }
            }
        }
        return runs.contains { !StudioRun.actions($0.status).isEmpty }
    }

    private func newTask(_ snapshot:StudioSnapshot) {
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(20,after:last) }
        primary(L10n.string("dots.dot_studio.assign_task", table: .dots),"plus") { [weak self] in
            guard let self else { return }
            self.push(StudioEditor(snapshot,.task(self.target)))
        }
    }
}

private final class StudioEditor: StudioPage, UITextViewDelegate {
    enum Mode {
        case dot(StudioDot?), group(StudioGroup?), task(StudioTarget)
    }
    private let data:StudioSnapshot
    private let mode:Mode
    private var fields:[String:UITextView] = [:]
    private var flags:[String:UISwitch] = [:]
    private var model = "auto"
    private var memberOrder = [String]()
    private let lead = UILabel()
    private let date = UIDatePicker()
    private var plugin:ComposerPlugin?
    private var urgent:UISwitch?
    private var deadline:UISwitch?
    private var dependency:String?
    private let timing = UISegmentedControl(items:[L10n.string("dots.dot_studio.now", table: .dots),L10n.string("dots.dot_studio.once", table: .dots),
                                                 L10n.string("dots.dot_studio.repeat", table: .dots),L10n.string("dots.dot_studio.event", table: .dots)])
    private var request = StudioRetry()
    var genome:DotGenome?
    var initialTask:String?
    var monitorGoal:String?
    private let trigger = UISegmentedControl(items:[L10n.string("dots.dot_studio.custom_event", table: .dots),L10n.string("dots.studio.file_uploaded", table: .dots)])
    private var save:UIBarButtonItem!
    private var previousSize = CGSize.zero

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard scroll.bounds.size != previousSize else { return }
        previousSize = scroll.bounds.size
        if let field = fields.values.first(where:{ $0.isFirstResponder }) {
            scroll.scrollRectToVisible(field.convert(field.bounds,to:scroll).insetBy(dx:0,dy:-24),animated:false)
        }
    }

    init(_ snapshot:StudioSnapshot, _ mode:Mode) {
        data = snapshot
        self.mode = mode
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        save = item("checkmark",L10n.string("dots.dot_journal_sheets.save", table: .dots)) { [weak self] in self?.send() }
        navigationItem.rightBarButtonItem = save
        switch mode {
        case .dot(let dot): dotForm(dot)
        case .group(let group): groupForm(group)
        case .task: taskForm()
        }
    }

    private func input(_ key:String, _ caption:String, _ value:String? = nil, lines:Int = 1) {
        let group = UIStackView()
        group.spacing = 7
        group.axis = .vertical
        let field = UITextView()
        field.text = value
        field.accessibilityIdentifier = "studio.\(key)"
        field.accessibilityLabel = caption
        field.delegate = self
        field.font = TideTheme.TypeRole.aside.font
        field.adjustsFontForContentSizeCategory = true
        field.textColor = TideTheme.ink.color
        field.backgroundColor = TideTheme.floating.color
        field.layer.cornerCurve = .continuous
        field.layer.cornerRadius = 15
        field.textContainerInset = .init(top:12,left:10,bottom:12,right:10)
        let height = field.heightAnchor.constraint(equalToConstant:CGFloat(lines) * TideTheme.TypeRole.aside.font.lineHeight + 26)
        height.priority = .init(999)
        height.isActive = true
        field.returnKeyType = lines == 1 ? .done : .default
        fields[key] = field
        group.addArrangedSubview(label(caption,.caption,color:TideTheme.reply))
        group.addArrangedSubview(field)
        stack.addArrangedSubview(group)
        stack.setCustomSpacing(18,after:group)
    }

    func textViewDidBeginEditing(_ textView:UITextView) {
        view.layoutIfNeeded()
        scroll.scrollRectToVisible(textView.convert(textView.bounds,to:scroll).insetBy(dx:0,dy:-36),
                                   animated:!UIAccessibility.isReduceMotionEnabled)
    }

    func textView(_ textView:UITextView,shouldChangeTextIn range:NSRange,replacementText text:String) -> Bool {
        if textView.returnKeyType == .done, text == "\n" {
            textView.resignFirstResponder()
            return false
        }
        return true
    }

    private func text(_ key:String) -> String { fields[key]?.text.trimmingCharacters(in:.whitespacesAndNewlines) ?? "" }
    private func on(_ key:String) -> Bool { flags[key]?.isOn == true }

    private func dotForm(_ dot:StudioDot?) {
        title = dot == nil ? L10n.string("dots.dot_studio.new_dot", table: .dots) : L10n.string("dots.dot_studio.edit_dot", table: .dots)
        if let genome {
            let info = label(genome.signature,.caption,color:TideTheme.reply)
            info.textAlignment = .center
            stack.addArrangedSubview(info)
            row(L10n.string("dots.personality_studio.personality_studio", table: .dots),"waveform.path") { [weak self,weak info] in
                self?.present(PersonalityEditor(self?.genome) { [weak self,weak info] next in
                    self?.genome = next
                    info?.text = next.signature
                },animated:true)
            }
        }
        input("name",L10n.string("dots.dot_studio.name", table: .dots),dot?.name)
        input("goal",L10n.string("dots.dot_studio.goal", table: .dots),dot?.goal,lines:3)
        input("personality",L10n.string("dots.dot_studio.personality_working_style", table: .dots),dot?.personality,lines:3)
        model = dot?.model ?? "auto"
        let picker = PressFeedbackButton(type:.custom)
        var config = UIButton.Configuration.plain().typed
        config.title = model
        picker.configuration = config
        picker.contentHorizontalAlignment = .trailing
        picker.accessibilityLabel = L10n.string("accessibility.dot_studio.model", table: .accessibility)
        picker.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
        let models = UIMenu(options:.singleSelection,children:(data.models.contains(model) ? data.models : [model] + data.models).map { name in
            UIAction(title:name,state:name == model ? .on : .off) { [weak self] _ in self?.model = name }
        })
        picker.unfold(turning:true) { models }
        let modelRow = UIStackView(arrangedSubviews:[label(L10n.string("dots.dot_journal.model", table: .dots),.list),picker])
        modelRow.alignment = .center
        stack.addArrangedSubview(modelRow)
        flags["enabled"] = toggle(L10n.string("dots.dot_studio.enabled", table: .dots),"power",nil,dot?.enabled ?? true)
        flags["shared"] = toggle(L10n.string("dots.dot_studio.collaboration", table: .dots),"person.2",
            L10n.string("dots.dot_studio.share_work_with_other_dots", table: .dots),dot?.environment == "shared")
        heading(L10n.string("dots.dot_studio.tools_permissions", table: .dots))
        let tools = dot?.tools ?? []
        flags["clock"] = toggle(L10n.string("dots.dot_studio.current_time", table: .dots),"clock",nil,tools.contains("clock"))
        flags["notes"] = toggle(L10n.string("dots.dot_studio.prior_results", table: .dots),"doc.text.magnifyingglass",
            L10n.string("dots.dot_studio.look_up_this_dot_s", table: .dots),tools.contains("notes"))
        flags["memory"] = toggle(L10n.string("dots.dot_studio.learn_from_tasks", table: .dots),"brain",
            L10n.string("dots.dot_studio.use_long_term_instructions_and", table: .dots),tools.contains("memory"))
        input("memory",L10n.string("dots.dot_studio.long_term_instructions", table: .dots),dot?.memory,lines:3)
        flags["knowledge"] = toggle(L10n.string("dots.dot_studio.use_knowledge", table: .dots),"books.vertical",
            L10n.string("dots.dot_studio.consult_the_material_below_while", table: .dots),tools.contains("knowledge"))
        input("knowledge",L10n.string("dots.dot_studio.reference_material", table: .dots),dot?.knowledge,lines:5)
    }

    private func groupForm(_ group:StudioGroup?) {
        title = group == nil ? L10n.string("dots.dot_studio.new_group", table: .dots) : L10n.string("dots.dot_studio.edit_group", table: .dots)
        input("name",L10n.string("dots.dot_studio.group_name", table: .dots),group?.name)
        heading(L10n.string("dots.dot_studio.choose_members", table: .dots),
                L10n.string("dots.dot_studio.choose_two_to_four_dots", table: .dots))
        memberOrder = group?.members ?? []
        lead.font = TideTheme.TypeRole.caption.font
        lead.adjustsFontForContentSizeCategory = true
        lead.textColor = TideTheme.reply.color
        lead.numberOfLines = 0
        stack.addArrangedSubview(lead)
        updateLead()
        for dot in data.dots where memberOrder.contains(dot.id) || (dot.enabled && dot.environment == "shared") {
            let available = dot.enabled && dot.environment == "shared"
            let subtitle = available ? dot.goal : L10n.string("dots.dot_studio.unavailable_remove_this_member_before", table: .dots)
            let control = toggle(dot.name,"person",subtitle,memberOrder.contains(dot.id),image:dot.portrait(48))
            control.addAction(UIAction { [weak self,weak control] _ in
                guard let self else { return }
                self.memberOrder.removeAll { $0 == dot.id }
                if control?.isOn == true { self.memberOrder.append(dot.id) }
                if !available { control?.isEnabled = false }
                self.updateLead()
            },for:.valueChanged)
        }
    }

    private func updateLead() {
        if let first = memberOrder.first {
            let name = data.owner(first,nil)
            lead.text = L10n.format("dots.dot_studio.plans_the_work_and_delivers", table: .dots, String(describing: name))
        } else {
            lead.text = L10n.string("dots.dot_studio.the_first_dot_you_select", table: .dots)
        }
    }

    private func taskForm() {
        let goalTask = monitorGoal.map { goal in
            L10n.string("dots.dot_studio.check_progress_toward_this_goal", table: .dots) + "\n\n" + goal
        }
        title = goalTask == nil ? L10n.string("dots.dot_studio.new_task", table: .dots) : L10n.string("dots.dot_studio.monitor_goal", table: .dots)
        input("task",L10n.string("dots.dot_studio.what_should_be_done", table: .dots),goalTask ?? initialTask,lines:6)
        heading(L10n.string("dots.dot_studio.when", table: .dots))
        timing.selectedSegmentIndex = goalTask == nil ? 0 : 2
        timing.selectedSegmentTintColor = TideTheme.controlAccent.color
        timing.setTitleTextAttributes([.foregroundColor:TideTheme.onAccent],for:.selected)
        stack.addArrangedSubview(timing)
        let priority = UIStackView()
        priority.axis = .vertical
        priority.spacing = 4
        let urgent = toggle(L10n.string("dots.dot_studio.urgent", table: .dots),"flag",L10n.string("dots.dot_studio.prioritize_before_autonomous_work", table: .dots),false)
        let deadline = toggle(L10n.string("dots.dot_studio.deadline", table: .dots),"calendar.badge.clock",nil,false)
        self.urgent = urgent
        self.deadline = deadline
        for v in [urgent,deadline] {
            if let line = v.superview, line.superview === stack {
                line.removeFromSuperview()
                priority.addArrangedSubview(line)
            }
        }
        stack.addArrangedSubview(priority)
        let pending = data.runs.filter { ["queued","running","paused"].contains($0.status) }
        if !pending.isEmpty {
            let after = UIButton(type:.system)
            var config = UIButton.Configuration.tinted().typed
            if #available(iOS 26,*) { config = .glass().typed }
            config.title = L10n.string("dots.dot_studio.no_dependency", table: .dots)
            config.image = UIImage(icon:"arrow.triangle.branch")
            config.imagePadding = 8
            config.titleLineBreakMode = .byTruncatingTail
            after.configuration = config
            let order = UIMenu(options:.singleSelection,children:[
                UIAction(title:L10n.string("dots.dot_studio.no_dependency", table: .dots),state:.on) { [weak self] _ in self?.dependency = nil }
            ] + pending.map { run in
                UIAction(title:L10n.string("dots.dot_studio.after", table: .dots)+String(run.displayTask.prefix(55))) { [weak self] _ in self?.dependency = run.id }
            })
            after.unfold(turning:true) { order }
            priority.addArrangedSubview(after)
        }
        deadline.addAction(UIAction { [weak self] _ in self?.date.isHidden = self?.deadline?.isOn != true },for:.valueChanged)
        date.datePickerMode = .dateAndTime
        date.minimumDate = Date().addingTimeInterval(60)
        date.date = Date().addingTimeInterval(goalTask == nil ? 3600 : 86400)
        date.preferredDatePickerStyle = .compact
        stack.addArrangedSubview(date)
        input("interval",L10n.string("dots.dot_studio.repeat_every_minutes_at_least", table: .dots),goalTask == nil ? "60" : "1440")
        fields["interval"]?.keyboardType = .numberPad
        trigger.selectedSegmentIndex = 0
        trigger.selectedSegmentTintColor = TideTheme.controlAccent.color
        trigger.setTitleTextAttributes([.foregroundColor:TideTheme.onAccent],for:.selected)
        stack.addArrangedSubview(trigger)
        input("event",L10n.string("dots.dot_studio.event_key", table: .dots))
        fields["event"]?.autocapitalizationType = .none
        fields["event"]?.autocorrectionType = .no
        let picker=PressFeedbackButton(type:.custom)
        picker.configuration = .plain().typed
        picker.accessibilityIdentifier="studio.plugin"
        picker.accessibilityLabel=L10n.string("accessibility.dot_studio.before_running", table: .accessibility)
        picker.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive=true
        let choice=UIStackView(arrangedSubviews:[label(L10n.string("dots.dot_studio.before_running", table: .dots),.list),picker])
        choice.alignment = .center
        choice.distribution = .equalSpacing
        choice.axis=traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical:.horizontal
        stack.addArrangedSubview(choice)
        let disclosure=label("",.caption,color:TideTheme.reply)
        disclosure.isHidden=true
        stack.addArrangedSubview(disclosure)
        let tools=UIMenu(options:.singleSelection,children:([nil,.search,.research,.study] as [ComposerPlugin?]).map { tool in
            UIAction(title:tool?.title ?? L10n.string("dots.dot_studio.no_plugin", table: .dots),image:tool?.artwork ?? UIImage(icon:"minus.circle"),state:tool==nil ? .on:.off) { [weak self,weak disclosure] _ in
                self?.plugin=tool
                disclosure?.text=tool == .study ? L10n.string("dots.dot_studio.create_a_lesson_from_the", table: .dots) : L10n.string("dots.dot_studio.search_providers_receive_queries_based", table: .dots)
                disclosure?.isHidden=tool==nil
            }
        })
        picker.unfold(turning:true) { tools }
        let help = label("",.caption,color:TideTheme.reply)
        stack.addArrangedSubview(help)
        let update = { [weak self] in
            guard let self else { return }
            let index = self.timing.selectedSegmentIndex
            choice.isHidden=index != 0
            disclosure.isHidden=index != 0 || self.plugin==nil
            priority.isHidden = index != 0
            urgent.superview?.isHidden = index != 0
            deadline.superview?.isHidden = index != 0
            self.date.isHidden = index != 1 && index != 2 && !(index == 0 && deadline.isOn)
            self.fields["interval"]?.superview?.isHidden = index != 2
            self.trigger.isHidden = index != 3
            let upload = self.trigger.selectedSegmentIndex == 1
            self.fields["event"]?.superview?.isHidden = index != 3 || upload
            if index == 3 {
                help.text = upload ? StudioSchedule.fileDescription :
                    L10n.string("dots.dot_studio.give_this_event_a_key", table: .dots)
            } else if index == 2 {
                help.text = L10n.string("dots.dot_studio.choose_the_first_run_and", table: .dots)
            } else {
                help.text = L10n.string("dots.dot_studio.work_continues_on_the_server", table: .dots)
            }
            self.save.image = UIImage(icon:index == 0 ? "play.fill" : "checkmark")
            self.save.accessibilityLabel = index == 0 ? L10n.string("accessibility.dot_studio.run_task", table: .accessibility) : L10n.string("accessibility.dot_studio.save_automation", table: .accessibility)
        }
        trigger.addAction(UIAction { [weak self] _ in self?.view.endEditing(true); update() },for:.valueChanged)
        timing.addAction(UIAction { [weak self] _ in self?.view.endEditing(true); update() },for:.valueChanged)
        update()
    }

    private func send() {
        if case .task(let target) = mode { assign(target); return }
        guard !text("name").isEmpty, text("name").count <= 64 else {
            alert(L10n.string("dots.dot_studio.enter_a_name_with_1", table: .dots))
            return
        }
        let path:String
        let id:String?
        var body:Object = ["name":text("name")]
        switch mode {
        case .dot(let dot):
            path = "dots"
            id = dot?.id
            if id == nil, let genome { body["dna"] = genome.values }
            for key in ["goal","personality","memory","knowledge"] { body[key] = text(key) }
            body["model"] = model
            body["tools"] = ["clock","notes","knowledge","memory"].filter(on)
            body["enabled"] = on("enabled")
            body["environment"] = on("shared") ? "shared" : "isolated"
        case .group(let group):
            path = "dots/groups"
            id = group?.id
            let members = memberOrder
            guard (2...4).contains(members.count) else {
                alert(L10n.string("dots.dot_studio.choose_two_to_four_members", table: .dots))
                return
            }
            body["members"] = members
        case .task: return
        }
        submit(path + (id.map { "/\($0)" } ?? ""),id == nil ? "POST":"PATCH",body) { [weak self] _ in self?.back() }
    }

    private func assign(_ target:StudioTarget) {
        let task = text("task")
        guard !task.isEmpty, task.utf16.count <= 3000 else {
            alert(L10n.string("dots.dot_studio.enter_a_task_with_1", table: .dots))
            return
        }
        var body = target.fields
        body["task"] = task
        switch timing.selectedSegmentIndex {
        case 0:
            body["urgent"] = urgent?.isOn == true
            if deadline?.isOn == true { body["deadline"] = ISO8601DateFormatter().string(from:date.date) }
            if let dependency { body["dependsOn"] = dependency }
            if let plugin {
                guard task.utf16.count<=2400,plugin != .study || task.utf8.count<=1800 else {
                    alert(L10n.string("dots.dot_studio.shorten_the_task_for_this", table: .dots));return
                }
                body["tool"]=plugin.rawValue
            }
            body["requestId"] = request.id(for:body)
            submit("dots/runs","POST",body) { [weak self] value in
                guard let self, let nav = self.navigationController else { return }
                guard let id = value["id"] as? String else { self.back(); return }
                nav.setViewControllers([nav.viewControllers[0],StudioActivity(self.data,id)],animated:true)
            }
            return
        case 3:
            let key = trigger.selectedSegmentIndex == 1 ? StudioSchedule.fileEvent : text("event")
            if trigger.selectedSegmentIndex == 0 && key == StudioSchedule.fileEvent {
                trigger.selectedSegmentIndex = 1
                trigger.sendActions(for:.valueChanged)
                return
            }
            guard key.range(of:#"^[\p{L}\p{N}_.-]{1,80}$"#,options:.regularExpression) != nil else {
                alert(L10n.string("dots.dot_studio.use_up_to_80_letters", table: .dots))
                return
            }
            body = target.eventSchedule(task:task,key:key)
        default:
            let interval = Int(text("interval")) ?? 0
            if timing.selectedSegmentIndex == 2 && !(15...525600).contains(interval) {
                alert(L10n.string("dots.dot_studio.enter_15_to_525_600", table: .dots))
                return
            }
            guard date.date > Date() else { alert(L10n.string("dots.dot_studio.choose_a_future_time", table: .dots)); return }
            body["intervalMinutes"] = timing.selectedSegmentIndex == 2 ? interval : 0
            body["nextAt"] = ISO8601DateFormatter().string(from:date.date)
            body["enabled"] = true
        }
        body["requestId"] = request.id(for:body)
        submit("dots/schedules","POST",body) { [weak self] _ in self?.navigationController?.popToRootViewController(animated:true) }
    }
}

private final class StudioAutomation: StudioPage {
    let schedule:StudioSchedule
    private var request = StudioRetry()

    init(_ schedule:StudioSchedule,_ name:String) {
        self.schedule = schedule
        super.init(nibName:nil,bundle:nil)
        title = name
    }
    required init?(coder:NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        heading(schedule.task)
        if let key = schedule.eventKey, !key.isEmpty {
            heading(L10n.string("dots.dot_studio.on_event", table: .dots),StudioSchedule.eventTitle(key))
            if key == StudioSchedule.fileEvent {
                note(StudioSchedule.fileDescription)
            } else if schedule.enabled {
                row(L10n.string("dots.dot_studio.send_event", table: .dots),"bolt.horizontal",
                    L10n.string("dots.dot_studio.starts_all_enabled_automations_with", table: .dots)) { [weak self] in
                    guard let self else { return }
                    let sheet = ActionPalette(key)
                    sheet.field(L10n.string("dots.dot_studio.event_details", table: .dots))
                    sheet.canSubmit = { (1...1000).contains(($0.first ?? "").trimmingCharacters(in:.whitespacesAndNewlines).count) }
                    sheet.show(in:self,submit:L10n.string("dots.dot_studio.send_event", table: .dots)) { [weak self] fields in
                        guard let self, let text = fields.first else { return }
                        var body:Object = ["eventKey":key,"text":text]
                        body["requestId"] = self.request.id(for:body)
                        self.submit("dots/events","POST",body) { [weak self] _ in
                            self?.navigationController?.popToRootViewController(animated:true)
                        }
                    }
                }
            }
        } else if schedule.enabled {
            heading(L10n.string("dots.dot_studio.next_run", table: .dots),studioTimestamp(schedule.nextAt))
            if let interval = schedule.intervalMinutes, interval > 0 {
                note(L10n.format("dots.dot_studio.every_minutes", table: .dots, String(describing: interval)))
            }
        } else { note(L10n.string("dots.dot_studio.inactive", table: .dots)) }
        row(L10n.string("dots.dot_studio.delete_automation", table: .dots),"trash",destructive:true) { [weak self] in
            self?.confirm(L10n.string("dots.dot_studio.delete_this_automation", table: .dots),L10n.string("dots.dot_journal.delete", table: .dots)) { [weak self] in
                guard let self else { return }
                self.submit("dots/schedules/\(self.schedule.id)","DELETE") { [weak self] _ in self?.back() }
            }
        }
    }
}

private final class StudioActivity: StudioPage {
    let data:StudioSnapshot
    let id:String
    private var retry = StudioRetry()
    private var receiptTask:Task<Void,Never>?
    private var cursors:[String:Int64] = [:]
    private var reads:[String:String] = [:]
    override var resource:String? { "dots/runs/\(id)" }

    init(_ snapshot:StudioSnapshot,_ id:String) {
        self.data = snapshot
        self.id = id
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }

    override func render(_ value:Object) throws -> Bool {
        let run = try JSONDecoder().decode(StudioRun.self,from:JSONSerialization.data(withJSONObject:value))
        title = data.owner(run.dotId,run.groupId)
        heading(run.displayTask)
        var metrics = [run.statusLabel]
        if let steps = run.steps {
            metrics.append(L10n.format("dots.studio.steps_count", table: .dots, steps))
        }
        if let cost = run.costMicros { metrics.append(String(format:"≈ $%.6f",Double(cost) / 1_000_000)) }
        note(metrics.joined(separator:" · "))
        receiptTask?.cancel()
        let actors = run.participantIds ?? run.dotId.map { [$0] } ?? []
        let receipt = label("",.meta,color:TideTheme.secondary)
        receipt.numberOfLines = 0
        receipt.isHidden = true
        stack.addArrangedSubview(receipt)
        receiptTask = Task { [weak self,weak receipt] in
            guard let self else { return }
            for actor in actors where UUID(uuidString:actor) != nil {
                do {
                    var cursor = cursors[actor] ?? 0
                    while !Task.isCancelled {
                        let page = try await DotCloud.activity(api,dot:actor,after:cursor)
                        try Task.checkCancellation()
                        if !page.receipts { reads[actor] = nil }
                        else if let event = page.events.last(where:{$0.runId == UUID(uuidString:run.id) && $0.type == "read"}) {
                            reads[actor] = event.createdAt
                        }
                        cursors[actor] = page.cursor
                        if page.events.count < 100 || page.cursor <= cursor { break }
                        cursor = page.cursor
                    }
                    guard !Task.isCancelled else { return }
                    receipt?.text = actors.compactMap { dot in
                        self.reads[dot].map { self.data.owner(dot,nil)+" · "+L10n.string("dots.dot_studio.read", table: .dots)+" "+studioTimestamp($0) }
                    }.joined(separator:"\n")
                    receipt?.isHidden = receipt?.text?.isEmpty != false
                } catch { return }
            }
        }
        let commands = StudioRun.actions(run.status)
        if !commands.isEmpty {
            if commands.contains("resume") {
                row(L10n.string("dots.dot_studio.resume", table: .dots),"play") { [weak self] in self?.change("resume") }
            } else {
                row(L10n.string("dots.dot_studio.pause", table: .dots),"pause") { [weak self] in self?.change("pause") }
            }
            row(L10n.string("dots.dot_studio.add_instructions", table: .dots),"text.bubble") { [weak self] in
                guard let self else { return }
                let sheet = ActionPalette(L10n.string("dots.dot_studio.add_instructions", table: .dots))
                sheet.field(L10n.string("dots.dot_studio.what_should_change", table: .dots))
                sheet.canSubmit = { (1...1000).contains(($0.first ?? "").trimmingCharacters(in:.whitespacesAndNewlines).count) }
                sheet.show(in:self,submit:L10n.string("dots.dot_studio.send", table: .dots)) { [weak self] input in
                    if let text = input.first { self?.change("intervene",["text":text]) }
                }
            }
            row(L10n.string("dots.dot_studio.stop_task", table: .dots),"stop",destructive:true) { [weak self] in
                self?.confirm(L10n.string("dots.dot_studio.stop_this_task", table: .dots),L10n.string("dots.dot_studio.stop", table: .dots)) { [weak self] in self?.change("cancel") }
            }
        }
        if let error = run.error, !error.isEmpty { heading(L10n.string("dots.dot_studio.issue", table: .dots),error) }
        if run.status == "failed" || run.status == "cancelled" {
            let target = run.groupId.map(StudioTarget.group) ?? run.dotId.map(StudioTarget.dot)
            if let target {
                row(L10n.string("dots.dot_studio.retry_task", table: .dots),"arrow.clockwise") { [weak self] in
                    guard let self else { return }
                    let sheet = ActionPalette(L10n.string("dots.dot_studio.start_a_new_run", table: .dots),
                        detail:L10n.string("dots.dot_studio.use_this_task_and_your", table: .dots))
                    sheet.show(in:self,submit:L10n.string("dots.dot_studio.run_again", table: .dots)) { [weak self] _ in
                        self?.restart(run,target:target)
                    }
                }
            }
        }
        let formatsMarkdown = (navigationController as? DotStudioController)?.formatsMarkdown ?? true
        if run.status == "completed", let dotId = run.dotId,
           let dot = data.dots.first(where: { $0.id == dotId }),
           let result = run.result, !result.isEmpty {
            Task { @MainActor in
                await DotJournalPipeline.shared.ingestStudioRun(run: run, dot: dot)
            }
        }
        if let result = run.result, !result.isEmpty {
            heading(L10n.string("dots.dot_studio.result", table: .dots))
            let output = UITextView()
            output.backgroundColor = .clear
            output.isEditable = false
            output.isScrollEnabled = false
            output.textContainerInset = .zero
            output.textContainer.lineFragmentPadding = 0
            output.font = TideTheme.TypeRole.aside.font
            output.adjustsFontForContentSizeCategory = true
            output.textColor = TideTheme.ink.color
            if formatsMarkdown {
                output.attributedText = MessageMarkdown.attributed(result, font: TideTheme.TypeRole.aside.font, ink: TideTheme.ink.color)
            } else {
                output.text = result
            }
            stack.addArrangedSubview(output)
            if run.status == "completed",value["ownerReadAt"] as? String == nil {
                row(L10n.string("dots.dot_studio.share_read_receipt", table: .dots),"checkmark.message") { [weak self] in
                    guard let self else { return }
                    submit("dots/runs/\(id)/read","PUT",[:]) { [weak self] response in
                        self?.alert(response["readAt"] as? String == nil ? L10n.string("dots.dot_studio.receipts_are_off", table: .dots) : L10n.string("dots.dot_studio.read_receipt_shared", table: .dots))
                    }
                }
            }
            navigationItem.rightBarButtonItem = item("doc.on.doc",L10n.string("dots.dot_studio.copy_result", table: .dots)) {
                UIPasteboard.general.string = result
                TouchFeedback.shared.play(.copy)
            }
        }
        if let events = run.events, !events.isEmpty {
            heading(L10n.string("dots.dot_studio.timeline", table: .dots))
            for event in events {
                let action = event.type.replacingOccurrences(of:"_",with:" ").replacingOccurrences(of:".",with:" ").capitalized
                let actor = event.dotId.map { data.owner($0,nil) }
                note([actor,action,studioTimestamp(event.createdAt)].compactMap { $0 }.joined(separator:" · "))
                if let detail = event.text, !detail.isEmpty {
                    let message:String
                    if event.type == "queued", detail.hasPrefix("event ") {
                        message = L10n.string("dots.dot_studio.started_by_an_event", table: .dots)
                    } else if event.type == "queued", detail == "manual" {
                        message = L10n.string("dots.dot_studio.started_manually", table: .dots)
                    } else if event.type == "queued", detail.hasPrefix("schedule ") {
                        message = L10n.string("dots.dot_studio.started_on_schedule", table: .dots)
                    } else {
                        message = detail
                    }
                    let text = label(message,.aside)
                    if formatsMarkdown {
                        text.attributedText = MessageMarkdown.attributed(message, font: text.font, ink: text.textColor)
                    }
                    stack.addArrangedSubview(text)
                    stack.setCustomSpacing(22,after:text)
                }
            }
        }
        return !commands.isEmpty
    }

    private func restart(_ run:StudioRun,target:StudioTarget) {
        guard run.retryTask.utf16.count <= 3000 else {
            let editor = StudioEditor(data,.task(target))
            editor.initialTask = run.retryTask
            push(editor)
            return
        }
        var body = target.fields
        body["task"] = run.retryTask
        body["requestId"] = retry.id(for:body)
        submit("dots/runs","POST",body) { [weak self] result in
            guard let self,let nav = self.navigationController,let id = result["id"] as? String else { return }
            var pages = Array(nav.viewControllers.dropLast())
            pages.append(StudioActivity(self.data,id))
            nav.setViewControllers(pages,animated:true)
        }
    }

    private func change(_ action:String, _ body:Object = [:]) {
        submit("dots/runs/\(id)/\(action)","POST",body) { [weak self] _ in self?.reload() }
    }
}

/// The audit stream includes configuration and schedule changes as well as run events.
private final class StudioLog: StudioPage {
    private struct Entry:Decodable {
        let seq:Int, type:String, text:String?
        let runId:String?, dotId:String?, createdAt:String?
    }
    let snapshot:StudioSnapshot
    let after:Int
    override var resource:String? { "dots/audit?after=\(after)" }

    init(_ snapshot:StudioSnapshot,after:Int) {
        self.snapshot = snapshot
        self.after = after
        super.init(nibName:nil,bundle:nil)
        title = L10n.string("dots.dot_studio.activity_log", table: .dots)
    }
    required init?(coder:NSCoder) { fatalError() }

    override func render(_ value:Object) throws -> Bool {
        let entries = try JSONDecoder().decode([Entry].self,from:JSONSerialization.data(withJSONObject:value["items"] ?? NSNull(),options:.fragmentsAllowed))
        if entries.isEmpty { note(L10n.string("dots.dot_studio.you_re_up_to_date", table: .dots)) }
        for entry in entries {
            let run = snapshot.runs.first { $0.id == entry.runId }
            let groupID = entry.text?.split(separator:" ").first.map(String.init)
            let group = snapshot.groups.first { $0.id == groupID }
            let actor = entry.dotId.map { snapshot.owner($0,nil) } ?? group?.name
            let title = entry.type.replacingOccurrences(of:".",with:" ").replacingOccurrences(of:"_",with:" ").capitalized
            let date = studioTimestamp(entry.createdAt)
            if let id = entry.runId {
                let owner = run.map { snapshot.owner($0.dotId,$0.groupId) }
                let detail = [actor,actor == owner ? nil : owner,date].compactMap { $0 }.joined(separator:" · ")
                let action = [title,run?.displayTask].compactMap { $0 }.joined(separator:" · ")
                row(action,"clock",detail) { [weak self] in
                    guard let self else { return }
                    self.push(StudioActivity(self.snapshot,id))
                }
            } else {
                let caption = [title,actor].compactMap { $0 }.joined(separator:" · ")
                stack.addArrangedSubview(label(caption,.list))
                note(date)
                if let text = entry.text, !text.isEmpty, text != actor,
                   UUID(uuidString:text) == nil, !entry.type.hasPrefix("group.") {
                    note(text)
                }
                if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(24,after:last) }
            }
        }
        if entries.count == 100, let next = entries.last?.seq {
            row(L10n.string("dots.dot_studio.more_activity", table: .dots),"arrow.forward") { [weak self] in
                guard let self else { return }
                self.push(StudioLog(self.snapshot,after:next))
            }
        }
        return false
    }
}

