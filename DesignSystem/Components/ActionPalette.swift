import UIKit

struct PaletteItem {
    let title: String
    let icon: String
    let destructive: Bool
    let perform: () -> Void

    init(_ title: String, icon: String? = nil, destructive: Bool = false, perform: @escaping () -> Void) {
        self.title = L10n.string(title, table: .common)
        self.icon = icon ?? Self.symbols[title] ?? "text.bubble"
        self.destructive = destructive
        self.perform = perform
    }

    static let symbols = [
        "New conversation":"square.and.pencil",
        "Lock chat":"lock","Unlock chat":"lock.open","Archive":"archivebox","Unarchive":"tray.and.arrow.up",
        "Use saved memory":"brain", "Follow replies":"arrow.down.to.line", "Show reply costs":"dollarsign.circle",
        "Format Markdown":"textformat", "Conversation files":"paperclip", "Appearance":"circle.lefthalf.filled", "Haptic feedback":"waveform",
        "System":"iphone", "Light":"sun.max", "Dark":"moon", "Custom":"slider.horizontal.3", "Tutor":"graduationcap",
        "Comprehensive":"text.alignleft", "Concise":"text.justify.left", "Formal":"briefcase", "Search":"magnifyingglass", "Copy":"copy", "Bookmark":"bookmark", "Remove bookmark":"bookmark",
        "Bookmarks":"bookmark", "Branch":"branch", "Regenerate":"retry", "Edit":"new", "Rename":"new",
        "Timeline":"clock", "Instructions":"doc", "Memory":"spark", "Project":"folder", "Cite a conversation":"link",
        "Share":"share", "Pin":"pin", "Unpin":"pin", "Trash":"trash", "Move to Trash":"trash", "Restore":"retry",
        "Delete":"trash", "Tags":"tag", "Refresh":"retry", "Account":"account", "Upload":"share",
        "Folder":"folder", "New":"new", "History":"clock", "Conversation":"more", "Conversations":"text.bubble",
        "Skills":"spark", "Message":"new", "Effort":"slider.horizontal.3", "Disconnect":"link", "Enable":"check",
        "Disable":"xmark", "Sign in":"account", "Passkey":"key", "Security key":"lock", "Open sign-in email link":"mail",
        "Subscription":"card", "Preferences":"slider.horizontal.3", "Vault":"lock", "Sign out":"logout",
        "Language":"globe", "Add skill":"plus", "Saved memory":"spark", "Reply style":"text.bubble",
        "Export conversations":"share", "Import conversations":"down", "Sync conversations":"retry",
        "Set vault password":"key", "Unlock vault":"lock", "Lock vault":"lock", "Usage":"card",
        "Personalization":"account", "Parent folder":"folder", "Connect":"link", "Retry":"retry"
    ]
}

/// A single glass surface for commands and forms, kept inside the presenting scene.
final class ActionPalette: UIViewController {
    var canSubmit:(([String])->Bool)?
    weak var source:UIView?
    private weak var room:NativeWorkspace?
    private let card = UIVisualEffectView(effect:glassMaterial())
    private let column = UIStackView()
    private let scroll = UIScrollView()
    private let dim = UIButton(type:.custom)
    private var targetHeight: NSLayoutConstraint!
    private let titleText: String
    private let detail: String?
    private let items: [PaletteItem]
    private var fields: [UITextField] = []
    private var submitButton: UIButton?
    private let heading = UILabel()
    private var closing = false

    init(_ title: String, detail:String? = nil, items:[PaletteItem] = []) {
        titleText = L10n.string(title, table: .common)
        self.detail = detail
        self.items = items
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }

    @discardableResult func field(_ hint:String,value:String = "",secure:Bool = false) -> UITextField {
        let field = UITextField()
        field.attributedPlaceholder = NSAttributedString(string:L10n.string(hint, table: .common),attributes:[.foregroundColor:TideTheme.secondary.color])
        field.accessibilityLabel = L10n.string(hint, table: .common)
        field.text = value
        field.isSecureTextEntry = secure
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.font = .face(forTextStyle:.body)
        field.adjustsFontForContentSizeCategory = true
        field.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.07)
        field.layer.cornerRadius = 17
        field.leftView = UIView(frame:CGRect(x:0,y:0,width:14,height:1))
        field.leftViewMode = .always
        field.heightAnchor.constraint(greaterThanOrEqualToConstant:50).isActive = true
        fields.append(field)
        return field
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityViewIsModal = true
        // Dim the scene once. Only the command surface samples its backdrop.
        view.install(dim)
        dim.pinEdges(to:view)
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.42)
        dim.isAccessibilityElement = false
        dim.addAction(UIAction { [weak self] _ in self?.close() },for:.touchUpInside)
        view.install(card)
        card.clipsToBounds = true
        card.layer.cornerCurve = .continuous
        card.layer.cornerRadius = 30
        card.contentView.backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? .secondarySystemBackground : .clear
        card.contentView.install(scroll)
        scroll.pinEdges(to:card.contentView)
        scroll.install(column)
        column.axis = .vertical
        column.spacing = 4
        column.isLayoutMarginsRelativeArrangement = true
        column.directionalLayoutMargins = .init(top:26,leading:20,bottom:10,trailing:20)
        heading.text = titleText
        heading.font = UIFontMetrics(forTextStyle:.title3).scaledFont(for:.face(ofSize:20,weight:.bold))
        heading.adjustsFontForContentSizeCategory = true
        heading.numberOfLines = 0
        heading.textAlignment = .center
        heading.accessibilityTraits.insert(.header)
        column.addArrangedSubview(heading)
        if let detail, !detail.isEmpty {
            let preview = UILabel()
            preview.text = detail
            preview.font = .face(forTextStyle:.subheadline)
            preview.adjustsFontForContentSizeCategory = true
            preview.textColor = .secondaryLabel
            preview.numberOfLines = 0
            preview.textAlignment = .center
            column.setCustomSpacing(8,after:heading)
            column.addArrangedSubview(preview)
        }
        if let last = column.arrangedSubviews.last { column.setCustomSpacing(22,after:last) }
        for field in fields {
            if fields.count > 1 {
                let caption = label(field.accessibilityLabel ?? "",.meta,color:TideTheme.reply)
                caption.isAccessibilityElement = false
                column.addArrangedSubview(caption)
                field.attributedPlaceholder = nil
            }
            column.addArrangedSubview(field)
            column.setCustomSpacing(10,after:field)
        }
        for item in items { addCommand(item) }
        let safe = view.safeAreaLayoutGuide
        targetHeight = card.heightAnchor.constraint(equalToConstant:320)
        targetHeight.priority = .init(999)
        let area = UILayoutGuide()
        view.addLayoutGuide(area)
        let width = card.widthAnchor.constraint(equalTo:safe.widthAnchor,constant:-40)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            area.topAnchor.constraint(equalTo:safe.topAnchor),
            area.bottomAnchor.constraint(equalTo:view.keyboardLayoutGuide.topAnchor),
            area.leadingAnchor.constraint(equalTo:safe.leadingAnchor),
            area.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            width,card.widthAnchor.constraint(lessThanOrEqualToConstant:356),targetHeight,
            card.centerXAnchor.constraint(equalTo:area.centerXAnchor),
            card.centerYAnchor.constraint(equalTo:area.centerYAnchor),
            card.topAnchor.constraint(greaterThanOrEqualTo:area.topAnchor,constant:12),
            column.topAnchor.constraint(equalTo:scroll.contentLayoutGuide.topAnchor),
            column.bottomAnchor.constraint(equalTo:scroll.contentLayoutGuide.bottomAnchor),
            column.leadingAnchor.constraint(equalTo:scroll.contentLayoutGuide.leadingAnchor),
            column.trailingAnchor.constraint(equalTo:scroll.contentLayoutGuide.trailingAnchor),
            column.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let height = column.systemLayoutSizeFitting(CGSize(width:card.bounds.width,height:0),
            withHorizontalFittingPriority:.required,verticalFittingPriority:.fittingSizeLevel).height
        if abs(targetHeight.constant-height) > 0.5 { targetHeight.constant = ceil(height) }
    }

    private func addCommand(_ item: PaletteItem) {
        var config = UIButton.Configuration.plain().typed
        config.image = glyph(item.icon)
        config.imagePadding = 14
        config.title = item.title
        config.titleAlignment = .leading
        config.titleLineBreakMode = .byWordWrapping
        config.baseForegroundColor = item.destructive ? .systemRed : .label
        config.contentInsets = .init(top:10,leading:10,bottom:10,trailing:10)
        let command = PressFeedbackButton(configuration:config,primaryAction:UIAction { [weak self] _ in self?.close(item.perform) })
        if item.icon == "checkmark.circle.fill" { command.accessibilityTraits.insert(.selected); command.tintColor = TideTheme.controlAccent.color }
        command.accessibilityIdentifier = "palette-" + item.title
        command.contentHorizontalAlignment = .leading
        command.heightAnchor.constraint(greaterThanOrEqualToConstant:48).isActive = true
        column.addArrangedSubview(command)
    }

    private func addAction(_ title: String, filled: Bool, destructive: Bool = false, perform: (() -> Void)? = nil) {
        var config = filled ? UIButton.Configuration.filled().typed : .plain().typed
        config.title = L10n.string(title, table:.common)
        config.titleAlignment = .center
        config.titleLineBreakMode = .byWordWrapping
        config.cornerStyle = .capsule
        config.contentInsets = .init(top:10,leading:14,bottom:10,trailing:14)
        if filled { config.baseBackgroundColor = .label }
        config.baseForegroundColor = destructive ? .systemRed : (filled ? .systemBackground : .label)
        config.titleTextAttributesTransformer = .init { attributes in
            var result = attributes
            result.font = UIFontMetrics(forTextStyle:filled ? .body : .callout)
                .scaledFont(for:.face(ofSize:filled ? 17 : 16,weight:filled ? .semibold : .medium))
            // Glass restyles semantic label colors. A fixed pair keeps the title readable on its capsule.
            if filled && !destructive { result.foregroundColor = UIColor { $0.userInterfaceStyle == .dark ? .black : .white } }
            return result
        }
        let button = PressFeedbackButton(configuration:config,primaryAction:UIAction { [weak self] _ in
            self?.close(perform)
        })
        if filled {
            // The system's disabled fill darkens with the glass while the title
            // stays black. Pair a quiet fill with a title that reads on it.
            let ready = config
            button.configurationUpdateHandler = { button in
                guard !button.isEnabled else { button.configuration = ready; return }
                var waiting = ready
                waiting.background.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.12)
                waiting.titleTextAttributesTransformer = .init { attributes in
                    var result = ready.titleTextAttributesTransformer?(attributes) ?? attributes
                    result.foregroundColor = TideTheme.secondary.color
                    return result
                }
                button.configuration = waiting
            }
        }
        button.heightAnchor.constraint(greaterThanOrEqualToConstant:filled ? 50 : 48).isActive = true
        if perform != nil {
            submitButton = button
            button.accessibilityIdentifier = "paletteSubmit"
        } else {
            button.accessibilityIdentifier = "paletteCancel"
        }
        column.addArrangedSubview(button)
    }

    private func addSymbol(_ name: String, destructive: Bool) {
        let configuration = UIImage.SymbolConfiguration(pointSize:34,weight:.medium)
        let icon = UIImageView(image:UIImage(icon:name,withConfiguration:configuration))
        icon.contentMode = .center
        icon.tintColor = destructive ? .systemRed : .label
        icon.isAccessibilityElement = false
        column.insertArrangedSubview(icon,at:0)
        column.setCustomSpacing(14,after:icon)
    }

    func show(in host:UIViewController, submit:String? = nil, destructive:Bool = false, onSubmit:(([String])->Void)? = nil) {
        // One layer over everything, tab bar included, so nothing under it is lifted or blurred on its own.
        let room = host, host = host.outermost
        guard !host.children.contains(where: { $0 is ActionPalette }) else { return }
        self.room = room as? NativeWorkspace
        host.view.endEditing(true)
        host.addChild(self)
        host.view.install(view)
        view.pinEdges(to:host.view)
        didMove(toParent:host)
        self.room?.menuVisibility(self,visible:true)
        if let submit,let onSubmit {
            if fields.isEmpty && items.isEmpty {
                switch submit {
                case "Move to Trash", "Delete": addSymbol("trash",destructive:destructive)
                case "Sign out": addSymbol("rectangle.portrait.and.arrow.right",destructive:destructive)
                default: addSymbol(destructive ? "exclamationmark.triangle" : "info.circle",destructive:destructive)
                }
            }
            if !fields.isEmpty, let last = column.arrangedSubviews.last { column.setCustomSpacing(16,after:last) }
            if destructive { addAction("Cancel",filled:true) }
            addAction(submit,filled:!destructive,destructive:destructive) { [fields] in
                onSubmit(fields.map { $0.text ?? "" })
            }
            if !destructive {
                if submit == "OK" { column.directionalLayoutMargins.bottom = 20 }
                else { addAction("Cancel",filled:false) }
            }
            for (index,field) in fields.enumerated() {
                field.addTarget(self,action:#selector(updateSubmit),for:.editingChanged)
                field.addAction(UIAction { [weak self,weak field] _ in
                    guard let self,let field else { return }
                    let rect = field.convert(field.bounds,to:scroll).insetBy(dx:0,dy:-28)
                    scroll.scrollRectToVisible(rect,animated:!UIAccessibility.isReduceMotionEnabled)
                },for:.editingDidBegin)
                field.returnKeyType = index == fields.count-1 ? .done : .next
                field.addAction(UIAction { [weak self] _ in
                    guard let self else { return }
                    if fields.indices.contains(index+1) { fields[index+1].becomeFirstResponder() }
                    else if let button = submitButton, button.isEnabled {
                        button.sendActions(for:.touchUpInside)
                    }
                },for:.editingDidEndOnExit)
            }
            updateSubmit()
        } else {
            if items.isEmpty { addSymbol("info.circle",destructive:false) }
            else if let last = column.arrangedSubviews.last { column.setCustomSpacing(12,after:last) }
            addAction(items.isEmpty ? "OK" : "Cancel",filled:true)
            column.directionalLayoutMargins.bottom = 20
        }
        host.view.layoutIfNeeded()
        fields.first?.becomeFirstResponder()
        TouchFeedback.shared.play(.expand)
        view.alpha = 0
        if !UIAccessibility.isReduceMotionEnabled {
            card.transform = CGAffineTransform(scaleX:0.965,y:0.965)
        }
        UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0.1 : 0.22,delay:0,options:.curveEaseOut) {
            self.view.alpha = 1
            self.card.transform = .identity
        }
        UIAccessibility.post(notification:.screenChanged,argument:(fields.first as UIView?) ?? heading)
    }

    @objc private func updateSubmit() {
        guard let canSubmit,let button = submitButton else { return }
        button.isEnabled = canSubmit(fields.map { $0.text ?? "" })
    }

    override func accessibilityPerformEscape() -> Bool { close(); return true }

    private func close(_ then:(()->Void)? = nil) {
        guard !closing else { return }
        closing = true
        if then == nil {
            for field in fields where field.isSecureTextEntry { field.text = "" }
        }
        view.endEditing(true)
        TouchFeedback.shared.play(then == nil ? .retract : .confirm)
        UIView.animate(withDuration:0.16,animations:{
            self.view.alpha = 0
            if !UIAccessibility.isReduceMotionEnabled { self.card.transform = CGAffineTransform(scaleX:0.965,y:0.965) }
        }) { _ in
            self.room?.menuVisibility(self,visible:false)
            self.willMove(toParent:nil)
            self.view.removeFromSuperview()
            self.removeFromParent()
            then?()
        }
    }
}
