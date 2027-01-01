import UIKit

/// One row of a settings group, with the label above and the explanation below it.
final class SettingCell: UITableViewCell {
    static let radius:CGFloat = 26
    private let slab = UIView()
    var surface:UIView { slab }
    private let head = UILabel(), foot = UILabel()
    private lazy var headline = Self.wrap(head)
    private lazy var footline = Self.wrap(foot)
    private static func wrap(_ label:UILabel) -> UIStackView {
        let row = UIStackView(arrangedSubviews:[label])
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = .init(top:0,leading:18,bottom:0,trailing:18)
        label.numberOfLines = 0
        label.textColor = TideTheme.secondary.color
        label.adjustsFontForContentSizeCategory = true
        return row
    }
    private let separator = UIView()
    private let icon = UIImageView()
    private let title = label("", .list)
    private let subtitle = label("", .meta, color: TideTheme.reply)
    private let chevron = UIImageView()
    private let value = label("", .aside, color:TideTheme.secondary)
    private let spinner = UIActivityIndicatorView(style:.medium)
    private var iconWidth:NSLayoutConstraint!, iconHeight:NSLayoutConstraint!
    private let toggle = AccentSwitch()
    private var change:(()->Void)?
    private let colors = UIButton(type:.system)
    private var trailing: NSLayoutConstraint!
    private static let symbols = [
        "Intelligence":"cpu", "Automatic":"arrow.triangle.2.circlepath", "Cloud Only":"cloud",
        "Local models":"cpu", "Apple Intelligence":"apple.intelligence", "Conversation privacy":"hand.raised",
        "Terms of Service":"doc.text","Privacy Policy":"hand.raised","Sign in":"person.crop.circle",
        "Local Model Hub":"shippingbox", "Account":"person.crop.circle","Subscription":"creditcard","Sign out":"rectangle.portrait.and.arrow.right",
        "Preferences":"slider.horizontal.3","Accent color":"paintpalette","Appearance":"circle.lefthalf.filled","Haptic feedback":"hand.tap", "Haptic Lab":"waveform.path",
        "Vault":"lock","Skills":"sparkles","Reply style":"text.bubble",
        "General":"gearshape", "Browsing":"globe", "Keyboard":"keyboard", "Customize Dot":"person.crop.circle.badge.plus", "Voice":"waveform",
        "Usage and limits":"chart.bar", "Monthly usage":"chart.bar", "Billing period ends":"calendar",
        "Security and login":"lock.shield", "Manage sign-in methods":"key", "Verification code":"number",
        "Privacy and data":"hand.raised","Notifications":"bell", "Manage notifications":"bell", "Enable notifications":"bell.badge",
        "Scheduled":"calendar", "Start screen":"house", "Auto-correct spelling":"textformat.abc",
        "Display name":"person", "App language":"globe", "Speech rate":"metronome", "Read voice replies aloud":"speaker.wave.2",
        "Microphone and speech recognition":"mic", "Plugins":"puzzlepiece.extension", "Loading…":"clock"
    ].merging(PaletteItem.symbols) { current, _ in current }

    init() {
        super.init(style: .default, reuseIdentifier: "settings")
        backgroundColor = .clear
        selectionStyle = .none
        head.font = .face(forTextStyle:.subheadline)
        head.accessibilityTraits = .header
        foot.font = .face(forTextStyle:.footnote)
        let page = UIStackView(arrangedSubviews:[headline,slab,footline])
        page.axis = .vertical
        page.setCustomSpacing(8,after:headline)
        page.setCustomSpacing(8,after:slab)
        contentView.install(page)
        slab.layer.cornerCurve = .continuous
        slab.layer.cornerRadius = Self.radius
        slab.clipsToBounds = true
        slab.install(colors)
        colors.pinEdges(to:slab)
        colors.isAccessibilityElement = false
        separator.backgroundColor = TideTheme.line.color
        slab.install(separator)
        let names = UIStackView(arrangedSubviews: [title, subtitle])
        names.axis = .vertical
        names.spacing = 4
        title.font = .face(forTextStyle: .body)
        subtitle.font = .face(forTextStyle: .footnote)
        subtitle.numberOfLines = 0
        value.font = .face(forTextStyle:.body)
        value.textAlignment = .natural
        value.numberOfLines = 1
        value.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        value.setContentHuggingPriority(.defaultHigh,for:.horizontal)
        title.setContentCompressionResistancePriority(.defaultHigh,for:.horizontal)
        chevron.tintColor = TideTheme.secondary.color
        chevron.contentMode = .center
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        icon.contentMode = .scaleAspectFit
        toggle.addAction(UIAction { [weak self] _ in self?.change?() },for:.valueChanged)
        toggle.isAccessibilityElement = false
        spinner.hidesWhenStopped = true
        let stack = UIStackView(arrangedSubviews: [icon, names, value, toggle, spinner, chevron])
        stack.alignment = .center
        stack.spacing = 12
        stack.setCustomSpacing(5,after:value)
        slab.install(stack)
        slab.bringSubviewToFront(colors)
        trailing = page.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        let height = slab.heightAnchor.constraint(greaterThanOrEqualToConstant: 56)
        height.priority = .defaultHigh
        iconWidth = icon.widthAnchor.constraint(equalToConstant:22)
        iconHeight = icon.heightAnchor.constraint(equalToConstant:22)
        iconWidth.priority = .init(999)
        NSLayoutConstraint.activate([
            height, trailing, page.topAnchor.constraint(equalTo: contentView.topAnchor),
            page.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            page.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            iconWidth,iconHeight,
            value.widthAnchor.constraint(lessThanOrEqualTo:slab.widthAnchor,multiplier:0.5),

            stack.leadingAnchor.constraint(equalTo: slab.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: slab.trailingAnchor, constant: -18),
            stack.centerYAnchor.constraint(equalTo: slab.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: slab.topAnchor, constant: 11),
            separator.leadingAnchor.constraint(equalTo: names.leadingAnchor), separator.trailingAnchor.constraint(equalTo: slab.trailingAnchor, constant: -18),
            separator.bottomAnchor.constraint(equalTo: slab.bottomAnchor), separator.heightAnchor.constraint(equalToConstant: 0.5)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configureChoices(_ menu:UIMenu) {
        colors.isHidden = false
        chevron.image = ChoiceMark.image(menu)
        colors.unfold(area:{ [weak self] in
            guard let self else { return .zero }
            let box = chevron.convert(chevron.bounds,to:colors), words = value.isHidden ? box : value.convert(value.bounds,to:colors)
            return box.union(words).insetBy(dx:-12,dy:-6)
        }) { [weak menu] in menu }
        kept = menu
        accessibilityTraits.insert(.button)
    }
    private var kept:UIMenu?
    func openColors() { colors.performPrimaryAction() }

    func updateSwitch(_ row:NativeWorkspace.Row) {
        guard let enabled = row.toggle else { return }
        accessibilityValue = row.detail
        toggle.isEnabled = row.action != nil
        change = row.action
        if toggle.isOn != enabled { toggle.setOn(enabled,animated:!UIAccessibility.isReduceMotionEnabled) }
    }

    func markLocalModel() {
        accessibilityIdentifier = "intelligence-localModel"
        accessibilityTraits = LocalModel.enabled ? [.button,.selected] : .button
        if LocalModel.enabled {
            chevron.image = UIImage(icon:"checkmark",withConfiguration:UIImage.SymbolConfiguration(pointSize:16,weight:.semibold))
            chevron.tintColor = TideTheme.controlAccent.color
        }
    }

    func markPolicy(_ policy: IntelligencePolicy, animated: Bool) {
        let selected = !CustomProvider.active && !LocalModel.enabled && IntelligencePolicy.current == policy
        accessibilityIdentifier = "intelligence-" + policy.rawValue
        accessibilityTraits = selected ? [.button, .selected] : .button
        chevron.image = UIImage(icon:"checkmark", withConfiguration:UIImage.SymbolConfiguration(pointSize:16, weight:.semibold))
        chevron.tintColor = TideTheme.controlAccent.color
        let update = { self.chevron.alpha = selected ? 1 : 0 }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration:0.17, delay:0, options:.beginFromCurrentState, animations:update)
        } else { update() }
    }

    func show(_ row:NativeWorkspace.Row, first:Bool, last:Bool, page:String) {
        let root = page == "Settings"
        accessibilityIdentifier = root && row.title == L10n.string("settings.settings.intelligence", table: .settings) ? "intelligence-policy" : nil
        chevron.alpha = 1
        let promoted = root && row.title == L10n.string("settings.settings.sign_in", table: .settings)
        let destructive = row.destructive
        let name = row.symbol ?? (row.title == ProvidersRoom.heading ? "server.rack" : Self.symbols.first { L10n.string($0.key, table: .common) == row.title }?.value)
        let portrait = root && row.title == L10n.string("settings.settings.customize_dot", table: .settings)
        let needsSpinner = row.title == L10n.string("settings.account_settings.loading", table: .settings)
        let isPicker = row.choices != nil
        let compact = !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let aside = row.value.isEmpty && isPicker ? row.detail : row.value
        let inline = compact && row.toggle == nil && !aside.isEmpty
        let below = row.note ?? (row.toggle != nil ? "" : inline && isPicker ? "" : row.detail.isEmpty && !inline ? aside : row.detail)
        let hasIcon = root || page == "Intelligence" || page == "Veloxity" || row.symbol != nil
        icon.isHidden = !hasIcon || name == nil || needsSpinner
        iconWidth.constant = portrait ? 26 : 22
        iconHeight.constant = iconWidth.constant
        icon.image = portrait ? BotProfile.current.avatar(size:26).withRenderingMode(.alwaysOriginal) :
            name.flatMap { glyph($0,withConfiguration:UIImage.SymbolConfiguration(pointSize:20,weight:.regular)) }
        title.numberOfLines = page == "Shared links" ? 2 : inline ? 1 : 0
        title.text = row.title
        title.textColor = promoted ? TideTheme.onAccent : destructive ? .systemRed : TideTheme.ink.color
        icon.tintColor = title.textColor
        subtitle.text = below
        subtitle.textColor = promoted ? TideTheme.onAccent : TideTheme.reply.color
        subtitle.isHidden = below.isEmpty
        value.text = inline ? aside : nil
        value.isHidden = !inline
        if needsSpinner { spinner.startAnimating() } else { spinner.stopAnimating() }
        colors.isHidden = true
        kept = nil
        change = row.toggle == nil ? nil : row.action
        toggle.isHidden = row.toggle == nil
        toggle.isEnabled = row.action != nil
        toggle.isOn = row.toggle == true
        chevron.isHidden = row.action == nil || row.toggle != nil || destructive
        chevron.image = UIImage(icon:isPicker ? "chevron.up.chevron.down" : "chevron.forward",
            withConfiguration:UIImage.SymbolConfiguration(pointSize:12,weight:.medium))
        chevron.tintColor = promoted ? TideTheme.onAccent : TideTheme.secondary.color
        let fill = promoted ? TideTheme.controlAccent.color : TideTheme.slab.color
        slab.backgroundColor = fill
        head.text = row.group
        headline.isHidden = !first || row.group?.isEmpty != false
        foot.text = row.footer
        footline.isHidden = row.footer == nil
        var mask: CACornerMask = []
        if first { mask.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
        if last { mask.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
        slab.layer.maskedCorners = mask
        trailing.constant = last ? -26 : 0
        separator.isHidden = last
        isAccessibilityElement = true
        accessibilityTraits = row.action == nil ? .staticText : .button
        if row.toggle != nil { accessibilityTraits.insert(.toggleButton) }
        accessibilityLabel = row.title
        let spoken = [aside,row.toggle != nil ? row.detail : below].filter { !$0.isEmpty }
        accessibilityValue = spoken.isEmpty ? nil : spoken.joined(separator:", ")
        accessibilityHint = row.toggle != nil ? row.note : row.footer != nil ? row.footer : row.menu == nil ? nil : L10n.string("accessibility.dot_checkpoints.more", table: .accessibility)
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        guard toggle.isHidden else { slab.alpha = 1; return }
        UIView.animate(withDuration: highlighted || UIAccessibility.isReduceMotionEnabled ? 0 : 0.2,
                       delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.slab.alpha = highlighted ? 0.6 : 1
        }
    }
}
