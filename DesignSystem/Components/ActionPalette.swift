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
    private let card = UIVisualEffectView(effect:glassMaterial())
    private let column = UIStackView()
    private let scroll = UIScrollView()
    private let dim = UIButton(type:.custom)
    private var targetHeight: NSLayoutConstraint!
    private let titleText: String
    private let detail: String?
    private let items: [PaletteItem]
    private var fields: [UITextField] = []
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
        field.font = .preferredFont(forTextStyle:.body)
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
        dim.backgroundColor = UIColor.black.withAlphaComponent(source == nil ? 0.21 : 0.12)
        dim.isAccessibilityElement = false
        dim.addAction(UIAction { [weak self] _ in self?.close() },for:.touchUpInside)
        view.install(card)
        card.clipsToBounds = true
        card.layer.cornerCurve = .continuous
        card.layer.cornerRadius = source == nil ? 30 : 26
        card.contentView.backgroundColor = TideTheme.button.color.withAlphaComponent(UIAccessibility.isReduceTransparencyEnabled ? 1 : 0.52)
        card.contentView.install(scroll)
        scroll.pinEdges(to:card.contentView)
        scroll.install(column)
        column.axis = .vertical
        column.spacing = 4
        column.isLayoutMarginsRelativeArrangement = true
        column.directionalLayoutMargins = .init(top:10,leading:14,bottom:14,trailing:14)
        let header = UIStackView()
        header.alignment = .center
        let title = label(titleText,.list)
        title.font = .preferredFont(forTextStyle:.headline)
        title.accessibilityTraits.insert(.header)
        header.addArrangedSubview(title)
        let cancel = GlyphButton("xmark","Cancel") { [weak self] in self?.close() }
        header.addArrangedSubview(cancel)
        header.isLayoutMarginsRelativeArrangement = true
        header.directionalLayoutMargins.leading = 10
        column.addArrangedSubview(header)
        if let detail, !detail.isEmpty {
            let preview = label(detail,.caption,color:TideTheme.reply)
            preview.numberOfLines = fields.isEmpty && items.count > 1 ? 3 : 0
            let inset = UIView()
            inset.install(preview)
            NSLayoutConstraint.activate([
                preview.leadingAnchor.constraint(equalTo:inset.leadingAnchor,constant:10),
                preview.trailingAnchor.constraint(equalTo:inset.trailingAnchor,constant:-10),
                preview.topAnchor.constraint(equalTo:inset.topAnchor),
                preview.bottomAnchor.constraint(equalTo:inset.bottomAnchor)
            ])
            column.addArrangedSubview(inset)
            column.setCustomSpacing(12,after:inset)
        }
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
        for item in items { addCommand(item,primary:false) }
        let safe = view.safeAreaLayoutGuide
        targetHeight = card.heightAnchor.constraint(equalToConstant:320)
        targetHeight.priority = .init(999)
        let width = card.widthAnchor.constraint(equalTo:safe.widthAnchor,constant:-32)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            width,card.widthAnchor.constraint(lessThanOrEqualToConstant:420),targetHeight,
            card.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            card.bottomAnchor.constraint(equalTo:view.keyboardLayoutGuide.topAnchor,constant:-10),
            card.topAnchor.constraint(greaterThanOrEqualTo:safe.topAnchor,constant:8),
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

    private func addCommand(_ item:PaletteItem,primary:Bool) {
        var config = primary ? UIButton.Configuration.tideGlass(primary:true) : .plain()
        config.image = glyph(item.icon)
        config.imagePadding = 14
        config.title = item.title
        config.titleAlignment = .leading
        config.titleLineBreakMode = .byWordWrapping
        config.cornerStyle = .fixed
        config.background.cornerRadius = 15
        config.titleTextAttributesTransformer = .init { attrs in
            var result = attrs
            result.font = UIFont.preferredFont(forTextStyle:primary ? .headline : .body)
            return result
        }
        config.baseForegroundColor = primary ? (item.destructive ? .white : TideTheme.onAccent) : item.destructive ? .systemRed : TideTheme.ink.color
        if primary { config.baseBackgroundColor = item.destructive ? .systemRed : TideTheme.controlAccent.color }
        config.contentInsets = .init(top:10,leading:12,bottom:10,trailing:12)
        let command = PressFeedbackButton(configuration:config,primaryAction:UIAction { [weak self] _ in self?.close(item.perform) })
        if item.icon == "checkmark.circle.fill" { command.accessibilityTraits.insert(.selected); command.tintColor = TideTheme.controlAccent.color }
        command.accessibilityIdentifier = primary ? "paletteSubmit" : "palette-" + item.title
        command.contentHorizontalAlignment = primary ? .center : .leading
        command.heightAnchor.constraint(greaterThanOrEqualToConstant:48).isActive = true
        column.addArrangedSubview(command)
    }

    func show(in host:UIViewController, submit:String? = nil, destructive:Bool = false, onSubmit:(([String])->Void)? = nil) {
        // A browser shares the home footer. A modal must cover that footer too.
        if let browser = host as? CollectionBrowser, browser.sharesSearch, let owner = browser.parent {
            browser.stopEditing()
            show(in:owner,submit:submit,destructive:destructive,onSubmit:onSubmit)
            return
        }
        guard !host.children.contains(where: { $0 is ActionPalette }) else { return }
        host.view.endEditing(true)
        host.addChild(self)
        host.view.install(view)
        view.pinEdges(to:host.view)
        didMove(toParent:host)
        (host as? NativeWorkspace)?.menuVisibility(self,visible:true)
        if let submit,let onSubmit {
            if let last = column.arrangedSubviews.last { column.setCustomSpacing(12,after:last) }
            let action = PaletteItem(submit,icon:destructive ? (titleText == L10n.string("Sign out?", table: .common) ? "logout" : "exclamationmark.triangle") : "check",destructive:destructive) { [fields] in
                onSubmit(fields.map { $0.text ?? "" })
            }
            addCommand(action,primary:true)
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
                    else if let button = column.arrangedSubviews.last as? UIButton, button.isEnabled {
                        button.sendActions(for:.touchUpInside)
                    }
                },for:.editingDidEndOnExit)
            }
            updateSubmit()
        }
        host.view.layoutIfNeeded()
        fields.first?.becomeFirstResponder()
        TouchFeedback.shared.play(.expand)
        view.alpha = 0
        if !UIAccessibility.isReduceMotionEnabled {
            let start = source.map { $0.convert($0.bounds,to:view).midY - card.frame.midY } ?? 32
            card.transform = CGAffineTransform(translationX:0,y:min(48,max(-48,start))).scaledBy(x:0.94,y:0.94)
        }
        UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0.12 : 0.32,delay:0,usingSpringWithDamping:0.91,initialSpringVelocity:0) {
            self.view.alpha = 1
            self.card.transform = .identity
        }
        UIAccessibility.post(notification:.screenChanged,argument:fields.first ?? column.arrangedSubviews.first)
    }

    @objc private func updateSubmit() {
        guard let canSubmit,let button = column.arrangedSubviews.last as? UIButton else { return }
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
            if !UIAccessibility.isReduceMotionEnabled { self.card.transform = CGAffineTransform(translationX:0,y:20) }
        }) { _ in
            (self.parent as? NativeWorkspace)?.menuVisibility(self,visible:false)
            self.willMove(toParent:nil)
            self.view.removeFromSuperview()
            self.removeFromParent()
            then?()
        }
    }
}
