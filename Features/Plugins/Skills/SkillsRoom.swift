import UIKit

/// The mark of a skill or of a crew member: its own symbol on a quiet disc.
final class SkillMark:UIView {
    private let symbol = UIImageView()
    init(_ name:String,_ kind:SkillKind,side:CGFloat = 40,muted:Bool = false) {
        super.init(frame:.zero)
        isUserInteractionEnabled = false
        let color = muted ? TideTheme.secondary.color : kind.pigment.color
        backgroundColor = UIColor { color.resolvedColor(with:$0).withAlphaComponent($0.userInterfaceStyle == .dark ? 0.18 : 0.10) }
        layer.cornerRadius = side * 0.32
        layer.cornerCurve = .continuous
        symbol.image = UIImage(icon:name,withConfiguration:UIImage.SymbolConfiguration(pointSize:side * 0.42,weight:.medium))
            ?? UIImage(icon:"doc.text",withConfiguration:UIImage.SymbolConfiguration(pointSize:side * 0.42,weight:.medium))
        symbol.tintColor = color
        symbol.contentMode = .center
        install(symbol)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant:side),heightAnchor.constraint(equalToConstant:side),
            symbol.centerXAnchor.constraint(equalTo:centerXAnchor),symbol.centerYAnchor.constraint(equalTo:centerYAnchor)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }
}

/// Mark, name and one plain line, with room for a control at the end.
final class SkillCell:UITableViewCell {
    enum End { case add(()->Void), toggle(Bool,(Bool)->Void), check(Bool), none }

    init(_ mark:UIView,_ name:String,_ about:String,lines:Int = 2,end:End = .none) {
        super.init(style:.default,reuseIdentifier:nil)
        backgroundColor = .clear
        setWorkspaceSelection(true)
        let title = UILabel()
        title.text = name
        title.font = .face(forTextStyle:.body)
        title.textColor = TideTheme.ink.color
        title.numberOfLines = 2
        let detail = UILabel()
        detail.text = about
        detail.font = .face(forTextStyle:.footnote)
        detail.textColor = TideTheme.secondary.color
        detail.numberOfLines = lines
        detail.isHidden = about.isEmpty
        for text in [title,detail] { text.adjustsFontForContentSizeCategory = true }
        let words = UIStackView(arrangedSubviews:[title,detail])
        words.axis = .vertical
        words.spacing = 2
        let line = UIStackView(arrangedSubviews:[mark,words])
        line.alignment = .center
        line.spacing = 14
        contentView.install(line)
        isAccessibilityElement = true
        accessibilityLabel = name
        accessibilityTraits = .button
        var value = about
        switch end {
        case .add(let act):
            let button = PressFeedbackButton(type:.custom)
            button.setImage(UIImage(icon:"plus.circle",withConfiguration:UIImage.SymbolConfiguration(pointSize:22,weight:.regular)),for:.normal)
            button.tintColor = TideTheme.controlAccent.color
            button.addAction(UIAction { _ in TouchFeedback.shared.play(.confirm); act() },for:.touchUpInside)
            button.widthAnchor.constraint(equalToConstant:TideTheme.hit).isActive = true
            button.heightAnchor.constraint(equalToConstant:TideTheme.hit).isActive = true
            line.addArrangedSubview(button)
            line.setCustomSpacing(4,after:words)
            accessibilityCustomActions = [UIAccessibilityCustomAction(name:L10n.string("Add",table:.common) + " " + name) { _ in act(); return true }]
        case .toggle(let on,let change):
            let control = AccentSwitch()
            control.isOn = on
            control.addAction(UIAction { [weak control] _ in change(control?.isOn == true) },for:.valueChanged)
            control.setContentCompressionResistancePriority(.required,for:.horizontal)
            line.addArrangedSubview(control)
            value = L10n.string(on ? "Enabled" : "Disabled",table:.common) + ". " + about
            accessibilityCustomActions = [UIAccessibilityCustomAction(name:L10n.string(on ? "Disable" : "Enable",table:.common)) { _ in change(!on); return true }]
        case .check(let on):
            let check = UIImageView(image:UIImage(icon:on ? "checkmark.circle.fill" : "circle",withConfiguration:UIImage.SymbolConfiguration(pointSize:21,weight:.regular)))
            check.tintColor = on ? TideTheme.controlAccent.color : TideTheme.tertiary.color
            check.setContentHuggingPriority(.required,for:.horizontal)
            check.setContentCompressionResistancePriority(.required,for:.horizontal)
            line.addArrangedSubview(check)
            if on { accessibilityTraits.insert(.selected) }
        case .none: break
        }
        accessibilityValue = value
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo:contentView.leadingAnchor,constant:22),
            line.trailingAnchor.constraint(equalTo:contentView.trailingAnchor,constant:-20),
            line.topAnchor.constraint(equalTo:contentView.topAnchor,constant:9),
            line.bottomAnchor.constraint(equalTo:contentView.bottomAnchor,constant:-9),
            contentView.heightAnchor.constraint(greaterThanOrEqualToConstant:60)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }
}

/// Search, a new skill, and what the skills are for.
final class SkillsHeader:UIStackView {
    let search = UISearchTextField()
    var create:(()->Void)?
    var changed:(()->Void)?
    private(set) var kind:SkillKind?
    private(set) var tabs:GlassTabs!
    private(set) var installedOnly = false
    private let scope = PressFeedbackButton(type:.custom)
    func updateScope(count:Int) {
        let caption = L10n.string("common.plugin_rooms.installed",table:.common)
        var look = UIButton.Configuration.plain().typed
        look.title = caption + "  " + count.formatted()
        look.image = UIImage(icon:installedOnly ? "checkmark.circle.fill" : "checkmark.circle")
        look.imagePadding = 7
        look.baseForegroundColor = installedOnly ? TideTheme.controlAccent.color : TideTheme.secondary.color
        scope.configuration = look
        scope.isSelected = installedOnly
        scope.accessibilityIdentifier = "skills.installed"
    }

    init(_ kinds:[SkillKind]) {
        super.init(frame:.zero)
        axis = .vertical
        spacing = 12
        styleSearch(search)
        search.accessibilityIdentifier = "skills.search"
        search.attributedPlaceholder = NSAttributedString(string:L10n.string("common.plugin_rooms.search_skills",table:.common),attributes:[.foregroundColor:TideTheme.secondary.color])
        search.returnKeyType = .done
        search.autocorrectionType = .no
        search.autocapitalizationType = .none
        search.addAction(UIAction { [weak self] _ in self?.changed?() },for:.editingChanged)
        search.addAction(UIAction { [weak self] _ in self?.search.resignFirstResponder() },for:.editingDidEndOnExit)
        search.heightAnchor.constraint(equalToConstant:max(44,UIFont.face(forTextStyle:.body).lineHeight + 14)).isActive = true
        let title = UILabel()
        title.text = L10n.string("common.plugin_rooms.marketplace",table:.common)
        title.font = TideTheme.serif(23,.regular,.title2)
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        title.accessibilityTraits = .header
        updateScope(count:0)
        scope.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            installedOnly.toggle()
            changed?()
        },for:.touchUpInside)
        scope.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
        let row = UIStackView(arrangedSubviews:[title,scope])
        row.alignment = .center
        title.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        addArrangedSubview(row)
        let top = UIStackView(arrangedSubviews:[search,GlyphButton("plus","Add skill") { [weak self] in self?.create?() }])
        top.spacing = 10
        top.alignment = .center
        addArrangedSubview(top)
        let every = [nil] + kinds.map(Optional.some)
        tabs = GlassTabs(every.map { $0?.title ?? L10n.string("All",table:.common) },identifiers:every.map { "skills.kind." + ($0?.rawValue ?? "all") })
        let line = UIView()
        line.install(tabs)
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo:line.topAnchor),tabs.bottomAnchor.constraint(equalTo:line.bottomAnchor),
            tabs.centerXAnchor.constraint(equalTo:line.centerXAnchor),tabs.leadingAnchor.constraint(greaterThanOrEqualTo:line.leadingAnchor),tabs.trailingAnchor.constraint(lessThanOrEqualTo:line.trailingAnchor)
        ])
        addArrangedSubview(line)
        tabs.changed = { [weak self] index in
            self?.kind = every[index]
            self?.changed?()
        }
    }
    required init(coder:NSCoder) { fatalError() }
}

extension NativeWorkspace {
    func loadSkills() async throws {
        let data:Object = deviceRoom ? ["skills":try DeviceSkills.read()] : try await api.json("skills")
        try Task.checkCancellation()
        heading.text = L10n.string("Skills",table:.common)
        let installed = data["skills"] as? [Object] ?? []
        let existing = actions.arrangedSubviews.first as? SkillsHeader
        let shelf = SkillSource.catalog.filter { !deviceRoom || $0.standsAlone }
        let header = existing ?? SkillsHeader(SkillKind.allCases.filter { kind in
            shelf.contains { $0.kind == kind } || DeviceSkills.groups.contains { $0.kind == kind }
        })
        if existing == nil {
            settingsBackButton()
            actions.addArrangedSubview(header)
            header.widthAnchor.constraint(equalTo:self.header.widthAnchor).isActive = true
            header.tabs.follow(table)
            header.create = { [weak self] in self?.presentSkill(nil) }
        }
        header.changed = { [weak self,weak header] in
            guard let self, let header else { return }
            showSkills(installed,shelf,header)
            table.setContentOffset(CGPoint(x:0,y:-table.adjustedContentInset.top),animated:false)
        }
        showSkills(installed,shelf,header)
    }

    private func showSkills(_ installed:[Object],_ shelf:[SkillSource],_ header:SkillsHeader) {
        header.updateScope(count:installed.count)
        let needle = (header.search.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines), only = header.kind
        func fits(_ kind:SkillKind?,_ words:String) -> Bool {
            (only == nil || kind == only) && (needle.isEmpty || words.localizedStandardContains(needle))
        }
        let own = DeviceSkills.groups.flatMap { group in group.entries.map { (group.kind,$0) } }
        var owned = Set<String>(), result:[Row] = []
        for skill in installed {
            guard let id = skill["id"] as? String, let title = skill["name"] as? String else { continue }
            let known = shelf.first { [$0.slug,$0.name.lowercased()].contains(title.lowercased()) }
            let house = own.first { $0.1.name.lowercased() == title.lowercased() }
            owned.formUnion([title.lowercased(),known?.slug,known?.name.lowercased()].compactMap { $0 })
            let kind = (skill["kind"] as? String).flatMap(SkillKind.init) ?? known?.kind ?? house?.0
            let about = known?.blurb ?? skill["description"] as? String ?? ""
            guard fits(kind,title + " " + about) else { continue }
            if result.isEmpty { result.append(section(L10n.string("common.plugin_rooms.installed",table:.common))) }
            let on = skill["enabled"] as? Bool == true
            let symbol = skill["symbol"] as? String ?? known?.symbol ?? house?.1.symbol ?? "doc.text"
            let shown = known?.name ?? title
            let menu = [PaletteItem(on ? "Disable" : "Enable") { [weak self] in self?.editSkill(id,enabled:!on) },
                        PaletteItem("Delete",destructive:true) { [weak self] in
                            self?.confirm(L10n.format("common.plugin_rooms.delete",table:.common,shown)) { [weak self] in self?.editSkill(id,enabled:nil) }
                        }]
            result.append(Row(title:shown,detail:about,action:{ [weak self] in
                guard let self else { return }
                ActionPalette(shown,detail:about,items:menu).show(in:self)
            },menu:menu,roomCell:{
                SkillCell(SkillMark(symbol,kind ?? .work,muted:!on),shown,about,end:.toggle(on) { [weak self] in self?.editSkill(id,enabled:$0) })
            }))
        }
        func offer(_ entry:SkillSource) -> Row {
            let about = entry.blurb ?? entry.credit
            let open:()->Void = { [weak self] in self?.presentSkill(entry) }
            // Someone else's instructions are read before they are installed.
            return Row(title:entry.name,detail:about,action:open,roomCell:{ SkillCell(SkillMark(entry.symbol,entry.kind),entry.name,about,end:.add(open)) })
        }
        let free = shelf.filter { !owned.contains($0.slug) && !owned.contains($0.name.lowercased()) && fits($0.kind,[$0.name,$0.slug,$0.author,$0.blurb ?? ""].joined(separator:" ")) }
        let popular = !header.installedOnly && only == nil && needle.isEmpty ? free.filter(\.popular) : []
        if !popular.isEmpty {
            result.append(section(L10n.string("Popular",table:.common)))
            result += popular.map(offer)
        }
        for kind in SkillKind.allCases where !header.installedOnly {
            var items:[Row] = own.filter { $0.0 == kind && !owned.contains($0.1.name.lowercased()) && fits(kind,kind.title + " " + $0.1.name + " " + $0.1.body) }.map { _,skill in
                let add:()->Void = { [weak self] in self?.addSkill(skill,kind) }
                return Row(title:skill.name,detail:skill.body,action:{ [weak self] in
                    guard let self else { return }
                    ActionPalette(skill.name,detail:skill.body).show(in:self,submit:"Add") { _ in add() }
                },roomCell:{ SkillCell(SkillMark(skill.symbol,kind),skill.name,skill.body,end:.add(add)) })
            }
            items += free.filter { entry in entry.kind == kind && !popular.contains { $0.slug == entry.slug && $0.author == entry.author } }.map(offer)
            guard !items.isEmpty else { continue }
            result.append(section(kind.title))
            result += items
        }
        if result.isEmpty {
            result.append(item(L10n.string("No matches",table:.common),L10n.string("common.plugin_rooms.try_a_different_skill_or",table:.common),icon:("magnifyingglass",.secondaryLabel)))
        }
        rows = result
        table.reloadData()
        refreshEmptyState()
    }

    private func addSkill(_ skill:DeviceSkills.Entry,_ kind:SkillKind) {
        guard deviceRoom else {
            mutate("skills","POST",["filename":skill.name.replacingOccurrences(of:"/",with:"-") + ".md","body":skill.body,"source":"auto"])
            return
        }
        do { try DeviceSkills.add(skill.name,body:skill.body,symbol:skill.symbol,kind:kind); reloadRoom() }
        catch { status.text = error.localizedDescription }
    }
}
