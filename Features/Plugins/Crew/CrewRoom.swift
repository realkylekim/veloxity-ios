import UIKit

/// Where a task is written down before it is handed over.
final class CrewBrief:UIView,UITextViewDelegate {
    let text = UITextView()
    var send:((String,Set<String>)->Bool)?
    /// Members picked by hand. With none, Dot picks for each task.
    private(set) var picked:[String] = []
    var names:[String:String] = [:] { didSet { paint() } }
    var repick:(()->Void)?
    private let hint = label("What should get done?",.aside,color:TideTheme.secondary)
    private let who = UILabel()
    private var go:GlyphButton!
    private var height:NSLayoutConstraint!

    init() {
        super.init(frame:.zero)
        backgroundColor = TideTheme.button.color
        layer.cornerRadius = 26
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        go = GlyphButton("arrow.up","Hand over",primary:true) { [weak self] in self?.submit() }
        go.accessibilityIdentifier = "crew.send"
        text.delegate = self
        text.backgroundColor = .clear
        text.font = .face(forTextStyle:.body)
        text.adjustsFontForContentSizeCategory = true
        text.textColor = TideTheme.ink.color
        text.tintColor = TideTheme.controlAccent.color
        text.textContainerInset = .init(top:16,left:14,bottom:4,right:14)
        text.accessibilityIdentifier = "crew.brief"
        text.accessibilityLabel = L10n.string("What should get done?",table:.common)
        hint.font = .face(forTextStyle:.body)
        hint.isAccessibilityElement = false
        hint.isUserInteractionEnabled = false
        who.font = .face(forTextStyle:.footnote)
        who.adjustsFontForContentSizeCategory = true
        who.textColor = TideTheme.secondary.color
        who.numberOfLines = 2
        for child in [text,hint,who,go!] { install(child) }
        height = text.heightAnchor.constraint(equalToConstant:56)
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo:topAnchor),text.leadingAnchor.constraint(equalTo:leadingAnchor),text.trailingAnchor.constraint(equalTo:trailingAnchor),height,
            hint.topAnchor.constraint(equalTo:text.topAnchor,constant:16),hint.leadingAnchor.constraint(equalTo:leadingAnchor,constant:19),
            hint.trailingAnchor.constraint(lessThanOrEqualTo:trailingAnchor,constant:-19),
            go.topAnchor.constraint(equalTo:text.bottomAnchor,constant:4),
            go.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-8),go.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-8),
            who.leadingAnchor.constraint(equalTo:leadingAnchor,constant:19),who.trailingAnchor.constraint(equalTo:go.leadingAnchor,constant:-12),
            who.centerYAnchor.constraint(equalTo:go.centerYAnchor)
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view:CrewBrief,_:UITraitCollection) in view.edge() }
        edge()
        paint()
    }
    required init?(coder:NSCoder) { fatalError() }
    private func edge() { layer.borderColor = TideTheme.line.color.resolvedColor(with:traitCollection).cgColor }

    func toggle(_ id:String) {
        if let index = picked.firstIndex(of:id) { picked.remove(at:index) } else { picked.append(id) }
        TouchFeedback.shared.play(.tab)
        paint()
        repick?()
    }
    private func paint() {
        let chosen = picked.compactMap { names[$0] }
        let count = CrewDesk.split(text.text).count
        if count > 1 { who.text = L10n.format("%@ separate tasks",table:.common,String(min(count * max(1,chosen.count),CrewDesk.atOnce))) }
        else { who.text = chosen.isEmpty ? L10n.string("Dot picks who fits",table:.common) : ListFormatter.localizedString(byJoining:chosen) }
        hint.isHidden = !text.text.isEmpty
        go.isEnabled = !text.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        go.alpha = go.isEnabled ? 1 : 0.35
    }
    func textViewDidChange(_ view:UITextView) {
        paint()
        fit()
    }
    private func fit() {
        guard bounds.width > 0 else { return }
        let line = text.font?.lineHeight ?? 20
        let wanted = min(max(line + 32,text.sizeThatFits(CGSize(width:bounds.width,height:.greatestFiniteMagnitude)).height),line * 5 + 24)
        text.isScrollEnabled = text.contentSize.height > wanted + 1
        if abs(height.constant - wanted) > 0.5 { height.constant = wanted }
    }
    override func layoutSubviews() { super.layoutSubviews(); fit() }
    private func submit() {
        guard send?(text.text,Set(picked)) == true else { return }
        TouchFeedback.shared.play(.confirm)
        text.text = ""
        text.resignFirstResponder()
        picked = []
        paint()
        fit()
        repick?()
    }
}

/// One task: how it stands, who has it, and the first line of what came back.
final class CrewRunCell:UITableViewCell {
    init(_ title:String,_ detail:String,_ state:Project.Errand.State,act:(()->Void)?) {
        super.init(style:.default,reuseIdentifier:nil)
        backgroundColor = .clear
        setWorkspaceSelection(true)
        let mark = ErrandMark(state,side:22)
        let name = UILabel()
        name.text = title
        name.font = .face(forTextStyle:.body)
        name.textColor = TideTheme.ink.color
        let info = UILabel()
        info.text = detail
        info.font = .face(forTextStyle:.footnote)
        info.textColor = TideTheme.secondary.color
        for text in [name,info] { text.adjustsFontForContentSizeCategory = true; text.numberOfLines = 2 }
        let words = UIStackView(arrangedSubviews:[name,info])
        words.axis = .vertical
        words.spacing = 2
        let line = UIStackView(arrangedSubviews:[mark,words])
        line.alignment = .center
        line.spacing = 16
        if let act, state != .done {
            let open = state == .waiting || state == .running
            let button = PressFeedbackButton(type:.custom)
            button.setImage(open ? UIImage(icon:"stop.fill",withConfiguration:UIImage.SymbolConfiguration(pointSize:13,weight:.regular)) : glyph("retry"),for:.normal)
            button.tintColor = TideTheme.glyph.color
            button.accessibilityLabel = L10n.string(open ? "Stop" : "Retry",table:.common) + " " + title
            button.addAction(UIAction { _ in TouchFeedback.shared.play(.confirm); act() },for:.touchUpInside)
            button.widthAnchor.constraint(equalToConstant:TideTheme.hit).isActive = true
            button.heightAnchor.constraint(equalToConstant:TideTheme.hit).isActive = true
            line.addArrangedSubview(button)
        }
        contentView.install(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo:contentView.leadingAnchor,constant:30),
            line.trailingAnchor.constraint(equalTo:contentView.trailingAnchor,constant:-14),
            line.topAnchor.constraint(equalTo:contentView.topAnchor,constant:10),
            line.bottomAnchor.constraint(equalTo:contentView.bottomAnchor,constant:-10)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }
}

/// What the account service adds to the room.
struct CrewCloud {
    var studio:StudioSnapshot?
    var names:[String] = [], tasks:[Object] = [], lines:[Object] = []
}

extension NativeWorkspace {
    func loadSubagents() async throws {
        let ticket = generation
        heading.text = L10n.string("Subagents",table:.common)
        let brief:CrewBrief
        if let existing = actions.arrangedSubviews.first as? CrewBrief { brief = existing } else {
            buttons([])
            brief = CrewBrief()
            actions.addArrangedSubview(brief)
            brief.widthAnchor.constraint(equalTo:header.widthAnchor).isActive = true
            brief.repick = { [weak self] in self?.showCrew() }
        }
        if let owner = archive?.attachments.owner { try CrewDesk.shared.connect(owner) }
        brief.send = { [weak self] text,picked in self?.handOver(text,picked) ?? false }
        if deviceRoom {
            crewCloud = nil
            crewSkills = try DeviceSkills.read()
            showCrew()
            return
        }
        showCrew()
        var warning:String?
        do {
            let room = try await api.json("chat/agents/room")
            var cloud = CrewCloud(names:room["names"] as? [String] ?? [],tasks:room["tasks"] as? [Object] ?? [],lines:room["lines"] as? [Object] ?? [])
            warning = room["warning"] as? String
            do { cloud.studio = try await DotCommand.workspace(api:api) } catch { warning = Self.readableError(error) }
            try Task.checkCancellation()
            guard generation == ticket, destination == .agents else { return }
            crewCloud = cloud
        } catch {
            try Task.checkCancellation()
            guard generation == ticket, destination == .agents else { return }
            warning = Self.readableError(error)
        }
        status.text = warning
        showCrew()
        roomRefresh = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(5)) } catch { return }
            guard let self, generation == ticket, destination == .agents, viewIfLoaded?.window != nil else { return }
            do { try await loadSubagents() } catch { if !Task.isCancelled { status.text = Self.readableError(error) } }
        }
    }
    func crewChanged() { if isViewLoaded { showCrew() } }

    /// The standing crew, then the skills that were added here.
    private var crew:[CrewMember] {
        let standing = CrewMember.standing
        let added = crewSkills.compactMap { skill -> CrewMember? in
            guard skill["enabled"] as? Bool == true, let id = skill["id"] as? String, let name = skill["name"] as? String else { return nil }
            let known = SkillSource.catalog.first { $0.name == name || $0.slug == name }
            let kind = (skill["kind"] as? String).flatMap(SkillKind.init) ?? known?.kind ?? .work
            let body = SkillRouter.core(skill["body"] as? String ?? "")
            return CrewMember(id:id,name:name,role:known?.blurb ?? skill["description"] as? String ?? "",symbol:skill["symbol"] as? String ?? known?.symbol ?? "doc.text",
                              kind:kind,rules:HybridRuntime.requiresDevice && !CustomProvider.active ? String(body.prefix(4000)) : body)
        }
        return standing + added
    }
    private var dots:[StudioDot] { crewCloud?.studio?.dots.filter(\.enabled) ?? [] }

    private func handOver(_ text:String,_ picked:Set<String>) -> Bool {
        let members = crew
        let own = members.filter { picked.contains($0.id) }, away = dots.filter { picked.contains($0.id) }
        do {
            if !own.isEmpty || away.isEmpty { try CrewDesk.shared.hand(text,to:own,among:members) }
        } catch { status.text = Self.readableError(error); return false }
        guard !away.isEmpty else { return true }
        roomRefresh?.cancel()
        let tasks = CrewDesk.split(text)
        run { [weak self] in
            guard let self else { return }
            for dot in away { for task in tasks { _ = try await DotCommand(dot:ShortcutDot(id:dot.id,name:dot.name),task:task).send(api:api) } }
            try Task.checkCancellation()
            try await loadRoom()
        }
        return true
    }

    private func showCrew() {
        guard destination == .agents, let brief = actions.arrangedSubviews.first as? CrewBrief else { return }
        let members = crew
        let names = Dictionary(members.map { ($0.id,$0.name) } + dots.map { ($0.id,$0.name) },uniquingKeysWith:{ first,_ in first })
        if brief.names != names { brief.names = names }
        var items:[Row] = []
        let runs = CrewDesk.shared.runs, studio = crewCloud?.studio
        if !runs.isEmpty || studio?.runs.isEmpty == false {
            items.append(section(L10n.string("Handed over",table:.common)))
            items += runs.prefix(crewShowsAll ? CrewDesk.most : 5).map(row)
            if runs.count > 5 {
                items.append(item(L10n.string(crewShowsAll ? "Show less" : "Show all",table:.common),"",icon:(crewShowsAll ? "chevron.up" : "chevron.down",.secondaryLabel)) { [weak self] in
                    self?.crewShowsAll.toggle(); self?.showCrew()
                })
            }
            if let studio { items += studio.runs.prefix(3).map { row($0,studio) } }
        }
        items.append(section(L10n.string("Crew",table:.common)))
        for dot in dots {
            let on = brief.picked.contains(dot.id), about = [dot.goal,dot.personality].compactMap { $0 }.first { !$0.isEmpty } ?? ""
            items.append(Row(title:dot.name,detail:about + (on ? "+" : "-"),action:{ [weak brief] in brief?.toggle(dot.id) },roomCell:{
                let face = UIImageView(image:dot.portrait(40))
                face.widthAnchor.constraint(equalToConstant:40).isActive = true
                face.heightAnchor.constraint(equalToConstant:40).isActive = true
                return SkillCell(face,dot.name,about,lines:1,end:.check(on))
            }))
        }
        for member in members {
            let on = brief.picked.contains(member.id)
            items.append(Row(title:member.name,detail:member.role + (on ? "+" : "-"),action:{ [weak brief] in brief?.toggle(member.id) },roomCell:{
                let cell = SkillCell(SkillMark(member.symbol,member.kind),member.name,member.role,lines:1,end:.check(on))
                cell.accessibilityIdentifier = "crew.member." + member.id
                return cell
            }))
        }
        items.append(item(L10n.string("Add from skills",table:.common),"",icon:("plus",.label)) { [weak self] in self?.openSettingsPanel("Skills") })
        items += team()
        // A row that did not change keeps its cell, so a scroll or a press
        // survives the refresh.
        let same = rows.count == items.count && table.numberOfRows(inSection:0) == items.count
        let changes = items.indices.filter { same && (rows[$0].title != items[$0].title || rows[$0].detail != items[$0].detail) }.map { IndexPath(row:$0,section:0) }
        rows = items
        if !same { table.reloadData() }
        else if !changes.isEmpty { UIView.performWithoutAnimation { table.reloadRows(at:changes,with:.none) } }
        refreshEmptyState()
    }

    private func row(_ run:CrewRun) -> Row {
        let when = (run.finished ?? run.created).formatted(.relative(presentation:.named))
        let note:String = switch run.state {
        case .done: run.line ?? run.state.words
        case .failed: run.problem ?? run.state.words
        default: run.state.words
        }
        let detail = run.member + ", " + (run.isOpen ? note.lowercased() : when + "\n" + note)
        let menu = [PaletteItem("Delete",destructive:true) { [weak self] in
            do { try CrewDesk.shared.remove(run.id) } catch { self?.status.text = Self.readableError(error) }
        }]
        return Row(title:run.title,detail:detail,action:{ [weak self] in self?.homeRoute?(.thread(run.thread.uuidString)) },menu:menu,roomCell:{
            let cell = CrewRunCell(run.title,detail,run.state) { run.isOpen ? CrewDesk.shared.stop(run.id) : CrewDesk.shared.retry(run.id) }
            cell.accessibilityIdentifier = "crew.run"
            return cell
        })
    }
    private func row(_ run:StudioRun,_ studio:StudioSnapshot) -> Row {
        let owner = studio.owner(run.dotId,run.groupId)
        let task = run.displayTask
        var summary = task
        if task.hasPrefix("Earlier voice exchanges (context only):\n"), let marker = task.range(of:"\nCurrent request:\n",options:.backwards) { summary = String(task[marker.upperBound...]) }
        let state:Project.Errand.State = switch run.status {
        case "completed": .done
        case "failed": .failed
        case "running": .running
        case "queued","paused": .waiting
        default: .stopped
        }
        let detail = owner + ", " + run.statusLabel.lowercased() + (run.result.map { "\n" + CrewDesk.line($0) } ?? "")
        return Row(title:summary,detail:detail,action:{ [weak self] in
            guard let self else { return }
            let output = run.result.map { self.formatsMarkdown ? String(MessageMarkdown.render($0).characters) : $0 }
            ActionPalette(owner,detail:[summary,output,run.error].compactMap { $0 }.joined(separator:"\n\n"),items:[PaletteItem("Dot Studio",icon:"square.stack.3d.up") { [weak self] in self?.openStudio() }]).show(in:self)
        },roomCell:{ CrewRunCell(summary,detail,state,act:nil) })
    }
    private func openStudio() {
        if let onDestination { onDestination(.studio) } else { present(DotStudioController(formatsMarkdown:formatsMarkdown),animated:true) }
    }

    /// Agents shared with other people, and what they have said.
    private func team() -> [Row] {
        guard let cloud = crewCloud else { return [] }
        let say:(String?)->Void = { [weak self] name in
            guard let self else { return }
            let prefix = name.map { "@\($0) " } ?? ""
            let form = ActionPalette(name ?? L10n.string("Message",table:.common),detail:L10n.string("common.plugin_rooms.shared_with_this_team_use",table:.common))
            form.field("Message",value:prefix)
            form.canSubmit = { !$0[0].trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && $0[0] != prefix }
            form.show(in:self,submit:"Send message") { [weak self] values in self?.mutate("chat/agents/say","POST",["text":values[0]]) }
        }
        var items:[Row] = []
        if !cloud.names.isEmpty || !cloud.tasks.isEmpty { items.append(section(L10n.string("common.plugin_rooms.team",table:.common))) }
        for name in cloud.names {
            let doing = cloud.tasks.first { $0["name"] as? String == name }?["doing"] as? String ?? ""
            items.append(Row(title:name.capitalized,detail:doing,action:{ say(name) },roomCell:{ SkillCell(SkillMark("person.wave.2",.connected),name.capitalized,doing) }))
        }
        for task in cloud.tasks {
            guard let title = task["name"] as? String, !cloud.names.contains(title) else { continue }
            let doing = task["doing"] as? String ?? ""
            items.append(Row(title:title,detail:doing,action:{ say(title) },roomCell:{ SkillCell(SkillMark("waveform",.connected),title,doing) }))
        }
        items.append(section(L10n.string("common.plugin_rooms.team_activity",table:.common)))
        items.append(item(L10n.string("common.plugin_rooms.message_the_team",table:.common),"",icon:("bubble.left.and.bubble.right",.label)) { say(nil) })
        for line in cloud.lines.reversed() {
            guard let body = (line["text"] ?? line["doing"]) as? String else { continue }
            let mine = line["kind"] as? String == "user"
            let title = mine ? L10n.string("You",table:.common) : (line["name"] as? String)?.capitalized ?? L10n.string("Subagents",table:.common)
            let time = (line["at"] as? Double).map { Date(timeIntervalSince1970:$0/1000).formatted(date:.abbreviated,time:.shortened) }
            items.append(item(title,body,icon:(mine ? "person" : "text.bubble",.label),trailing:time))
        }
        return items
    }
}
