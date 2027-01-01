import UIKit

class PressFeedbackButton: UIButton {
    /// Names the icon when it is not the button's own image.
    var iconName: String?
    /// An icon added as a subview. Otherwise the button's image view moves.
    weak var iconView: UIView?
    /// How visible the button was when the finger came down. Whoever shows or hides it in the meantime has the last word.
    private var rest:CGFloat = 1
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            if isHighlighted { TouchFeedback.shared.prepare(); rest = alpha }
            let dimmed = rest * 0.7, fades = isEnabled && (isHighlighted || abs(alpha - dimmed) < 0.01)
            let reduced = UIAccessibility.isReduceMotionEnabled
            UIView.animate(withDuration:reduced ? 0 : isHighlighted ? 0.11 : 0.22, delay:0,
                           usingSpringWithDamping:isHighlighted ? 1 : 0.82,initialSpringVelocity:0,
                           options:[.allowUserInteraction,.beginFromCurrentState]) {
                self.transform = self.isHighlighted && !reduced ? CGAffineTransform(scaleX:0.97,y:0.97) : .identity
                if fades { self.alpha = self.isHighlighted ? dimmed : self.rest }
            }
        }
    }
}

/// Keep UIKit's selection when rotation or a changed text size shortens the viewport.
/// Scrolling changes the bounds origin too, so only react to changes in size.
private final class DraftTextView: UITextView {
    weak var suggestions: CommandMenu?
    /// Takes copied pictures. Without it the field takes words only.
    var receive:((DraftFile)->Void)?
    private var job:Task<Void,Never>?
    private var requested:String?
    private var hint = ""
    private lazy var ghost:UILabel = {
        let v = UILabel()
        v.isUserInteractionEnabled = true
        v.accessibilityTraits = .button
        v.isAccessibilityElement = true
        v.accessibilityIdentifier = "inlineCompletion"
        v.textColor = .label.withAlphaComponent(UIAccessibility.isDarkerSystemColorsEnabled ? 0.76 : 0.52)
        v.addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(accept)))
        v.addGestureRecognizer(UILongPressGestureRecognizer(target:self,action:#selector(part(_:))))
        addSubview(v)
        return v
    }()
    private var eligible:Bool {
        guard isFirstResponder, window != nil, WritingPolicy.inline, !isSecureTextEntry, !isHidden, suggestions == nil,
              markedTextRange == nil,selectedRange == NSRange(location:text.utf16.count,length:0),
              text.count >= 3, text.utf16.count < 15920, !text.hasPrefix("/"), !text.contains("://"),
              !text.hasSuffix("\n"), !text.hasSuffix("  "), !isWritingToolsActiveIfAvailable else { return false }
        return true
    }
    private var isWritingToolsActiveIfAvailable:Bool {
        if #available(iOS 18.1,*) { return isWritingToolsActive }
        return false
    }
    func clearGhost() {
        job?.cancel(); job = nil; requested = nil
        if !hint.isEmpty { hint = ""; ghost.text = nil; ghost.isHidden = true; ghost.layer.removeAllAnimations() }
    }
    /// `past` are the person's own conversations. Their earlier words are the best guess of the next ones.
    func suggest(_ thread:LocalThread?,past:[LocalThread]?) {
        guard eligible else { clearGhost(); return }
        guard requested != text else { return }
        clearGhost()
        let draft = text ?? "", keyboard = textInputMode?.primaryLanguage
        requested = draft
        job = Task(priority:.userInitiated) { [weak self] in
            let mind = DraftCompletion.shared
            func current() -> Bool { !Task.isCancelled && self?.eligible == true && self?.requested == draft && self?.text == draft }
            try? await Task.sleep(for:.milliseconds(140))
            guard current() else { return }
            if let past { await mind.read(past) }
            if let own = await mind.phrase(draft) { if current() { self?.show(own) }; return }
            if let word = await mind.word(draft,keyboard:keyboard) { if current() { self?.show(word) }; return }
            guard DraftCompletion.begun(draft) else { return }
            try? await Task.sleep(for:.milliseconds(520))
            guard current(), let next = await mind.sentence(draft,thread), current() else { return }
            self?.show(next)
        }
    }
    private func show(_ completion:String,fade:Bool = true) {
        let caret = caretRect(for:endOfDocument)
        let room = bounds.maxX - textContainerInset.right - caret.maxX - 1
        guard let font,room>20,caret.minY >= bounds.minY-1, caret.maxY <= bounds.maxY+2 else { return }
        let fontAttr = [NSAttributedString.Key.font:font]
        var visible = completion
        while !visible.isEmpty && (visible as NSString).size(withAttributes:fontAttr).width > room { visible.removeLast() }
        if visible.count < completion.count,let space = visible.lastIndex(of:" "),space != visible.startIndex { visible = String(visible[..<space]) }
        guard !visible.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
        hint = visible
        ghost.font = font
        ghost.text = hint
        ghost.accessibilityLabel = L10n.string("accessibility.glass_input.insert_suggestion", table: .accessibility) + " " + hint
        ghost.frame = CGRect(x:caret.maxX+1,y:caret.midY-max(22,caret.height/2),width:min(room,max(44,ceil((hint as NSString).size(withAttributes:fontAttr).width)+8)),height:max(44,caret.height))
        ghost.isHidden = false
        guard fade else { ghost.alpha = 1; return }
        ghost.alpha = 0
        UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0 : 0.14,delay:0,options:[.allowUserInteraction,.beginFromCurrentState]) { self.ghost.alpha = 1 }
    }
    @objc private func part(_ gesture:UILongPressGestureRecognizer) {
        if gesture.state == .began { acceptPart() }
    }
    @objc private func accept() { commit(hint) }
    @objc private func acceptPart() {
        let first = hint.drop(while:{ $0.isWhitespace }).prefix(while:{ !$0.isWhitespace })
        let wide = first.first?.unicodeScalars.first.map { (0x3040...0x9fff).contains($0.value) } ?? false
        commit(String(hint[..<(wide && !first.isEmpty ? first.index(after:first.startIndex) : first.endIndex)]))
    }
    @objc private func dismissHint() { clearGhost() }
    private func commit(_ value:String) {
        guard eligible,requested == text,!value.isEmpty else { clearGhost();return }
        clearGhost()
        super.insertText(value)
        TouchFeedback.shared.play(.completion)
    }
    override func insertText(_ value:String) {
        // Typing the letters of the suggestion keeps the rest of it. Space is only a space.
        if !hint.isEmpty, eligible, requested == text, hint.count > value.count, !value.isEmpty, hint.lowercased().hasPrefix(value.lowercased()) {
            let rest = String(hint.dropFirst(value.count))
            clearGhost()
            super.insertText(value)
            // The insert above already asked again. This keeps the old answer in the meantime.
            if eligible, rest.contains(where:{ !$0.isWhitespace }) { job?.cancel(); requested = text; show(rest,fade:false) }
            return
        }
        clearGhost()
        super.insertText(value)
    }
    override func setMarkedText(_ markedText:String?,selectedRange:NSRange) {
        clearGhost()
        super.setMarkedText(markedText,selectedRange:selectedRange)
    }
    override func canPerformAction(_ action:Selector,withSender sender:Any?) -> Bool {
        if action == #selector(paste(_:)), receive != nil, isEditable, PastedMedia.waiting() { return true }
        return super.canPerformAction(action,withSender:sender)
    }
    override func paste(_ sender:Any?) {
        guard let receive, PastedMedia.waiting() else { super.paste(sender); return }
        clearGhost()
        PastedMedia.read(UIPasteboard.general.itemProviders,receive:receive)
    }
    override func resignFirstResponder() -> Bool { clearGhost();return super.resignFirstResponder() }
    override func didMoveToWindow() { super.didMoveToWindow(); if window == nil { clearGhost() } }
    override var keyCommands: [UIKeyCommand]? {
        if !hint.isEmpty && eligible {
            let keys = [UIKeyCommand(input:UIKeyCommand.inputRightArrow,modifierFlags:[],action:#selector(acceptPart)),
                        UIKeyCommand(input:UIKeyCommand.inputEscape,modifierFlags:[],action:#selector(dismissHint)),
                        UIKeyCommand(input:"\t",modifierFlags:[],action:#selector(accept))]
            for key in keys { key.wantsPriorityOverSystemBehavior = true }
            return keys + (super.keyCommands ?? [])
        }
        guard suggestions != nil, markedTextRange == nil else { return super.keyCommands }
        let choices = [UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow, UIKeyCommand.inputEscape, "\r"].map {
            let key = UIKeyCommand(input:$0, modifierFlags:[], action:#selector(commandKey(_:)))
            key.wantsPriorityOverSystemBehavior = true
            return key
        }
        return choices + (super.keyCommands ?? [])
    }
    @objc private func commandKey(_ key: UIKeyCommand) {
        guard let input = key.input, markedTextRange == nil else { return }
        suggestions?.handleKey(input)
    }
    override func accessibilityPerformEscape() -> Bool {
        guard let suggestions else { return super.accessibilityPerformEscape() }
        return suggestions.accessibilityPerformEscape()
    }
    private var viewport: CGSize = .zero
    override func layoutSubviews() {
        super.layoutSubviews()
        guard viewport != bounds.size, !bounds.isEmpty else { return }
        clearGhost()
        viewport = bounds.size
        DispatchQueue.main.async { [weak self] in
            guard let self, isScrollEnabled, !isTracking, !isDecelerating,
                  let selection = selectedTextRange, selection.isEmpty, !text.isEmpty else { return }
            let rect = caretRect(for:selection.end)
            guard !rect.isNull, rect.height > 0 else { return }
            scrollRectToVisible(rect.insetBy(dx:-1,dy:-4),animated:false)
        }
    }
}

/// A single persistent piece of glass. The text view keeps its selection during keyboard transitions.
final class GlassInput: UIView {
    let photoGuide = PhotoGuidance()
    let textView:UITextView = DraftTextView()
    /// Pictures pasted into the field go the way of chosen photos.
    var onPaste:((DraftFile)->Void)? {
        get { (textView as? DraftTextView)?.receive }
        set { (textView as? DraftTextView)?.receive = newValue }
    }
    func clearCompletion() { (textView as? DraftTextView)?.clearGhost() }
    func suggest(in thread:LocalThread?,past:[LocalThread]? = nil) {
        guard selectedPlugin == nil else { clearCompletion();return }
        (textView as? DraftTextView)?.suggest(thread,past:past)
    }
    @objc private func updateWritingPolicy() {
        // System Writing Tools can offer external processing. Never offer them under the local-only contract.
        textView.writingToolsBehavior = IntelligencePolicy.current == .onDeviceOnly ? .none : .complete
    }
    var commandFiles: [String] = [] {
        didSet { if oldValue != commandFiles { refreshCommands() } }
    }
    var onCommandFile: ((String) -> Void)?
    var onPlugin: ((String) -> Void)?
    var onBrowseFiles: (() -> Void)?
    private var pluginPrefix: String?
    private let tokenButton = UIButton(type:.custom)
    var selectedPlugin:ComposerPlugin? {
        didSet {
            guard selectedPlugin != oldValue else { return }
            if let tool = selectedPlugin {
                var config = UIButton.Configuration.plain().typed
                config.image = tool.artwork
                config.imagePadding = 5
                config.contentInsets = .zero
                config.baseForegroundColor = UIColor { $0.userInterfaceStyle == .dark ? .systemCyan : .systemBlue }
                config.attributedTitle = AttributedString(tool.title,attributes:AttributeContainer([.font:UIFont.face(forTextStyle:.headline)]))
                tokenButton.configuration = config
                tokenButton.accessibilityLabel = L10n.string("accessibility.glass_input.remove", table: .accessibility) + " " + tool.title
                textView.addSubview(tokenButton)
            } else {
                tokenButton.removeFromSuperview()
                textView.textContainer.exclusionPaths = []
            }
            placeholder.isHidden = selectedPlugin != nil || !textView.text.isEmpty
            sizeEditor()
        }
    }
    private var attachedNames: [String] = []
    private weak var commandHost:NativeWorkspace?
    private var suggestions: CommandMenu?
    private var dismissedToken: CommandToken?
    private var allowsCommands = false
    private let placeholder = label("Ask anything", .list, color:TideTheme.secondary)
    let field = PressFeedbackButton(type:.custom)
    let add = SendButton(type:.custom)
    private let inlineFile = UIStackView()
    private let shelf = UIStackView()
    private let strip = UIScrollView()
    private let tiles = UIStackView()
    private lazy var stripHeight = strip.heightAnchor.constraint(equalToConstant:100)
    private var attachmentIDs:[UUID] = []
    private var closingTile: UUID?
    private var removeFile:((Int)->Void)?
    private var revealNewest = false
    let mic = SendButton(type:.custom)
    /// There once something of this conversation was covered on its way out. Tells what, and opens it.
    let shield = PressFeedbackButton(type:.custom)
    var covered = 0 {
        didSet {
            guard covered != oldValue || shield.isHidden != (covered == 0) else { return }
            shield.accessibilityLabel = ShieldWords.say("Privacy Shield"); shield.accessibilityValue = ShieldWords.say("%@ details covered",L10n.number(covered))
            let arrives = shield.isHidden && covered > 0
            shield.isHidden = covered == 0
            guard arrives, window != nil, !UIAccessibility.isReduceMotionEnabled, let picture = shield.imageView else { return }
            picture.transform = CGAffineTransform(scaleX:0.5,y:0.5).rotated(by:-0.3)
            UIView.animate(withDuration:0.5,delay:0,usingSpringWithDamping:0.62,initialSpringVelocity:0.4,options:.allowUserInteraction) { picture.transform = .identity }
        }
    }
    let dictation = DictationBar()
    private(set) var listening = false
    /// Present where a spoken conversation can start from an empty composer.
    var converse:(()->Void)?
    private var offersConversation = false
    /// Hold the empty composer to talk. Letting go keeps the words.
    var hold:((Bool)->Void)?
    @objc private func holdToTalk(_ press:UILongPressGestureRecognizer) {
        switch press.state {
        case .began: hold?(true)
        case .ended,.cancelled,.failed: hold?(false)
        default: break
        }
    }
    func listen(_ on:Bool) {
        guard listening != on else { return }
        listening = on
        dictation.wave.run(on)
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        // Fade in only the incoming row. A crossfade superimposes both glyphs.
        let incoming = on ? dictation : row
        let fade = CABasicAnimation(keyPath:"opacity")
        fade.fromValue = 0.45
        fade.toValue = 1
        fade.duration = 0.14
        incoming.layer.add(fade,forKey:"dictation")
    }
    var workMode = false
    var effort = "auto"
    private var hasFiles:Bool { !attachmentIDs.isEmpty }
    let action = SendButton(type:.custom)
    private lazy var placeholderTop = placeholder.topAnchor.constraint(equalTo:textView.topAnchor,constant:19)
    private lazy var placeholderLead = placeholder.leadingAnchor.constraint(equalTo:textView.leadingAnchor,constant:20)
    var compactBot = false
    /// Who is written to, when it is not Dot.
    var recipient:String? { didSet { placeholder.text = recipientPrompt } }
    /// Takes words only: no files and no microphone.
    var wordsOnly = false
    /// Commands and plugins belong to a conversation with a model.
    var offersCommands = true
    private lazy var effortDrag = UIPanGestureRecognizer(target:self,action:#selector(dragEffort))
    private weak var activeEffortPanel:EffortPanel?
    var begin: (() -> Void)?
    var perform: (() -> Void)?
    private let material = UIVisualEffectView()
    private lazy var materialTop = material.topAnchor.constraint(equalTo:topAnchor)
    private lazy var leadingGlass = material.leadingAnchor.constraint(equalTo:leadingAnchor)
    private lazy var trailingGlass = material.trailingAnchor.constraint(equalTo:trailingAnchor)
    private var separated = false
    private let sideGlass = [UIVisualEffectView(), UIVisualEffectView(), UIVisualEffectView()]
    private let column = UIStackView()
    private let replyContainer = UIStackView()
    private weak var replyStrip:ReplyStrip?
    private func updateReplyInsets() {
        let apart = compactBot && separated
        replyContainer.directionalLayoutMargins = .init(top:9,leading:(apart && !wordsOnly ? TideTheme.hit + 7 : 0) + 20,bottom:0,trailing:(apart ? TideTheme.hit + 12 : 0) + 4)
    }
    var replyTo:QuotedReply? {
        didSet {
            replyStrip?.removeFromSuperview()
            replyContainer.removeFromSuperview()
            materialTop.isActive = true
            guard let replyTo else {
                sizeEditor()
                updateComposerCornerRadius()
                return
            }
            let strip = ReplyStrip(replyTo,inside:false,jump:{ [weak self] in self?.revealReply?(replyTo.id) },clear:{ [weak self] in
                TouchFeedback.shared.play(.cancel)
                self?.replyTo = nil
                self?.onReplyCleared?(replyTo.id)
                self?.textView.becomeFirstResponder()
            })
            replyContainer.axis = .vertical
            replyContainer.isLayoutMarginsRelativeArrangement = true
            replyContainer.arrangedSubviews.forEach { $0.removeFromSuperview() }
            replyContainer.addArrangedSubview(strip)
            updateReplyInsets()
            column.insertArrangedSubview(replyContainer,at:0)
            replyStrip = strip
            sizeEditor()
            updateComposerCornerRadius()
            if !UIAccessibility.isReduceMotionEnabled {
                strip.alpha = 0
                strip.transform = CGAffineTransform(translationX:0,y:6).scaledBy(x:0.97,y:0.97)
                UIView.animate(withDuration:0.22,delay:0,options:[.curveEaseOut,.allowUserInteraction]) {
                    strip.alpha = 1
                    strip.transform = .identity
                }
            }
        }
    }
    private func updateComposerCornerRadius(editing:Bool? = nil) {
        let isEditing = editing ?? !textView.isHidden
        let expanded = (isEditing && !compactBot) || separated || replyTo != nil || !shelf.isHidden
        material.roundGlass(expanded ? TideTheme.expandedComposerRadius : TideTheme.compactComposerRadius)
    }
    var revealReply:((UUID)->Void)?
    var onReplyCleared:((UUID)->Void)?
    private let row = UIStackView()
    // Resting, the capsule holds one line with the same room on every side of
    // its discs. Open, the discs sit on a plain row under the editor.
    private lazy var rowHeight = row.heightAnchor.constraint(greaterThanOrEqualToConstant:TideTheme.inputHeight)
    private lazy var lineHeight = dictation.heightAnchor.constraint(greaterThanOrEqualToConstant:TideTheme.inputHeight)
    private var targetHeights:[NSLayoutConstraint] = []
    static let discInset:CGFloat = 10 - (TideTheme.hit - TideTheme.composerDisc.width) / 2
    private var opened = false
    private func arrangeRow() {
        let edge = Self.discInset
        let height = opened ? TideTheme.hit : TideTheme.inputHeight
        rowHeight.constant = height
        lineHeight.constant = height
        // Dot's row grows upward with the message. Taller targets keep the
        // discs on the middle of a single line without moving them later.
        for target in targetHeights { target.constant = compactBot && !separated ? TideTheme.inputHeight : TideTheme.hit }
        row.directionalLayoutMargins = separated ? .zero : .init(top:0,leading:edge + (wordsOnly ? 14 : 0),bottom:opened ? edge : 0,trailing:edge)
        dictation.directionalLayoutMargins = .init(top:0,leading:edge,bottom:opened ? edge : 0,trailing:edge)
    }
    private let effortPill = EffortPill()
    private weak var holdPress:UILongPressGestureRecognizer?
    private lazy var editorHeight = textView.heightAnchor.constraint(equalToConstant:44)
    private var measuredWidth: CGFloat = 0
    private let actionImage = UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        install(material)
        NSLayoutConstraint.activate([leadingGlass, trailingGlass,
            materialTop,
            material.bottomAnchor.constraint(equalTo:bottomAnchor)])
        material.roundGlass(TideTheme.compactComposerRadius)
        install(column)
        column.pinEdges(to:self)
        column.axis = .vertical
        column.spacing = 0
        installAttachments()
        column.addArrangedSubview(textView)
        column.addArrangedSubview(row)
        column.addArrangedSubview(dictation)
        dictation.isHidden = true
        let press = UILongPressGestureRecognizer(target:self,action:#selector(holdToTalk(_:)))
        press.minimumPressDuration = 0.35
        field.addGestureRecognizer(press)
        holdPress = press
        rowHeight.isActive = true
        lineHeight.isActive = true
        row.alignment = .center
        // The host positions the composer above the keyboard and the home
        // indicator. A second safe-area inset would inflate the control row.
        row.insetsLayoutMarginsFromSafeArea = false
        row.isLayoutMarginsRelativeArrangement = true
        [add,inlineFile,field,shield,mic,action].forEach(row.addArrangedSubview)
        shield.isHidden = true; shield.tintColor = TideTheme.controlAccent.color; shield.accessibilityIdentifier = "composer.shield"
        shield.setImage(glyph("shield.lefthalf.filled",withConfiguration:UIImage.SymbolConfiguration(pointSize:17,weight:.regular)),for:.normal)
        let shieldWide = shield.widthAnchor.constraint(equalToConstant:36); shieldWide.priority = .init(999); shieldWide.isActive = true
        shield.heightAnchor.constraint(equalToConstant:TideTheme.hit).isActive = true
        row.setCustomSpacing(12,after:inlineFile)
        field.install(effortPill)
        NSLayoutConstraint.activate([
            effortPill.leadingAnchor.constraint(equalTo:field.leadingAnchor),
            effortPill.trailingAnchor.constraint(lessThanOrEqualTo:field.trailingAnchor),
            effortPill.centerYAnchor.constraint(equalTo:field.centerYAnchor),
            effortPill.heightAnchor.constraint(greaterThanOrEqualToConstant:TideTheme.composerDisc.height)
        ])
        row.setCustomSpacing(9,after:add)
        tokenButton.accessibilityIdentifier = "composer.plugin"
        tokenButton.addAction(UIAction { [weak self] _ in
            self?.selectedPlugin = nil
            self?.textView.becomeFirstResponder()
            TouchFeedback.shared.play(.retract)
        },for:.touchUpInside)
        textView.install(placeholder)
        placeholder.font = .face(forTextStyle:.body)
        placeholder.numberOfLines = 1; placeholder.adjustsFontSizeToFitWidth = true; placeholder.minimumScaleFactor = 0.75
        placeholder.isAccessibilityElement = false; placeholder.isUserInteractionEnabled = false
        NSLayoutConstraint.activate([placeholderLead,
            placeholderTop,
            placeholder.widthAnchor.constraint(equalTo:textView.widthAnchor,constant:-40)])
        textView.isHidden = true
        textView.backgroundColor = .clear
        textView.showsVerticalScrollIndicator = false
        textView.textColor = TideTheme.ink.color
        updateWritingPolicy()
        NotificationCenter.default.addObserver(self,selector:#selector(updateWritingPolicy),name:IntelligencePolicy.changed,object:nil)
        textView.font = UIFont.face(forTextStyle:.body)
        textView.adjustsFontForContentSizeCategory = true
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainerInset = .init(top:19,left:20,bottom:14,right:20)
        textView.tintColor = TideTheme.controlAccent.color
        textView.accessibilityIdentifier = "nativeDraft"
        textView.accessibilityLabel = L10n.string("accessibility.glass_input.message", table: .accessibility)
        for name in [UITextView.textDidBeginEditingNotification,UITextView.textDidEndEditingNotification] {
            NotificationCenter.default.addObserver(self,selector:#selector(refreshCommands),name:name,object:textView)
        }
        textView.contentInsetAdjustmentBehavior = .never
        editorHeight.priority = .init(999)
        editorHeight.isActive = true
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self,UITraitVerticalSizeClass.self]) { (input:GlassInput,_:UITraitCollection) in
            input.stripHeight.constant = input.thumbnailHeight
            input.measuredWidth = 0
            input.setNeedsLayout()
        }
        for button in [add,mic,action] {
            let width = button.widthAnchor.constraint(equalToConstant:TideTheme.hit)
            width.priority = .init(999)
            width.isActive = true
            let height = button.heightAnchor.constraint(equalToConstant:TideTheme.hit)
            height.isActive = true
            targetHeights.append(height)
            button.tintColor = TideTheme.ink.color
        }
        for disc in [add,mic] {
            disc.capsuleSize = TideTheme.composerDisc
            disc.fill = TideTheme.disc
        }
        mic.setImage(glyph("mic"),for:.normal)
        mic.accessibilityLabel = L10n.string("accessibility.glass_input.start_dictation", table: .accessibility)
        add.setImage(glyph("plus", withConfiguration:actionImage), for:.normal)
        add.accessibilityLabel = L10n.string("accessibility.glass_input.workspace_tools", table: .accessibility)
        add.showsMenuAsPrimaryAction = false
        field.setContentHuggingPriority(.defaultLow,for:.horizontal)
        field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        field.contentHorizontalAlignment = .leading
        field.titleLabel?.font = .face(forTextStyle:.body)
        field.titleLabel?.adjustsFontForContentSizeCategory = true
        field.titleLabel?.lineBreakMode = .byTruncatingTail
        field.titleLabel?.numberOfLines = 1
        field.heightAnchor.constraint(greaterThanOrEqualToConstant: TideTheme.hit).isActive = true
        field.addGestureRecognizer(effortDrag)
        field.addAction(UIAction { [weak self] _ in self?.begin?() }, for:.touchUpInside)
        action.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if offersConversation { converse?() } else { perform?() }
        }, for: .touchUpInside)
        applyMaterial()
        NotificationCenter.default.addObserver(self, selector:#selector(applyMaterial),
            name:UIAccessibility.reduceTransparencyStatusDidChangeNotification, object:nil)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view:GlassInput,_:UITraitCollection) in view.applyMaterial() }
    }
    required init?(coder: NSCoder) { fatalError() }
    private var commandToken: CommandToken? {
        guard textView.markedTextRange == nil else { return nil }
        return CommandToken(textView.text,selection:textView.selectedRange)
    }
    private func hideCommands() {
        if let suggestions { commandHost?.menuVisibility(suggestions,visible:false) }
        suggestions?.removeFromSuperview()
        suggestions = nil
        (textView as? DraftTextView)?.suggestions = nil
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { hideCommands() }
    }
    func beginPluginSearch() {
        guard allowsCommands, onPlugin != nil, textView.becomeFirstResponder() else { return }
        dismissedToken = nil
        if commandToken == nil {
            let draft = textView.text ?? ""
            let space = draft.last?.isWhitespace == false
            textView.selectedRange = NSRange(location:draft.utf16.count,length:0)
            textView.insertText(space ? " @" : "@")
            pluginPrefix = space ? draft + " " : nil
        }
        refreshCommands()
    }
    @objc func refreshCommands() {
        guard allowsCommands, !isHidden, textView.isFirstResponder, window != nil,
              let token = commandToken else {
            dismissedToken = nil
            pluginPrefix = nil
            hideCommands()
            return
        }
        guard dismissedToken != token else { return }
        dismissedToken = nil
        var owner = next
        while let current = owner, !(current is UIViewController) { owner = current.next }
        guard let host = (owner as? UIViewController)?.view, isDescendant(of:host) else { return }
        let menu = suggestions ?? CommandMenu()
        menu.pick = { [weak self] suggestion in self?.chooseCommand(suggestion) }
        menu.cancel = { [weak self] in
            guard let self else { return }
            dismissedToken = commandToken
            hideCommands()
            UIAccessibility.post(notification:.layoutChanged,argument:textView)
        }
        commandHost = owner as? NativeWorkspace
        commandHost?.menuVisibility(menu,visible:true)
        suggestions = menu
        (textView as? DraftTextView)?.suggestions = menu
        let matches = CommandSuggestion.matches(token.query,files:attachedNames + commandFiles,plugins:onPlugin != nil)
        menu.show(matches,above:self,in:host)
    }
    func chooseCommand(_ item:CommandSuggestion) {
        guard let token = commandToken,
              CommandSuggestion.matches(token.query,files:attachedNames + commandFiles,plugins:onPlugin != nil).contains(item) else { hideCommands(); return }
        let launch = item.plugin != nil || item.id == "browse"
        var edited = token.range
        if launch, let prefix = pluginPrefix, edited.location == prefix.utf16.count, textView.text.hasPrefix(prefix) {
            edited.location -= 1
            edited.length += 1
        }
        guard let start = textView.position(from:textView.beginningOfDocument,offset:edited.location),
              let end = textView.position(from:start,offset:edited.length),
              let range = textView.textRange(from:start,to:end) else { hideCommands(); return }
        pluginPrefix = nil
        if launch {
            guard textView.delegate?.textView?(textView,shouldChangeTextIn:edited,replacementText:"") != false else { return }
            hideCommands()
            textView.replace(range,withText:"")
            textView.selectedRange = NSRange(location:edited.location,length:0)
            TouchFeedback.shared.play(.confirm)
            if let plugin = item.plugin {
                selectedPlugin = plugin
                onPlugin?(plugin.rawValue)
            } else {
                textView.resignFirstResponder()
                onBrowseFiles?()
            }
            return
        }
        let trailing = NSMaxRange(token.range) == textView.text.utf16.count
        var replacement = item.prompt ?? item.title
        if trailing && replacement.last?.isWhitespace != true { replacement += " " }
        if !trailing && replacement.last == " " { replacement.removeLast() }
        guard textView.delegate?.textView?(textView,shouldChangeTextIn:token.range,replacementText:replacement) != false else { return }
        hideCommands()
        textView.replace(range,withText:replacement)
        textView.selectedRange = NSRange(location:token.range.location + replacement.utf16.count,length:0)
        if item.prompt == nil && !attachedNames.contains(item.title) { onCommandFile?(item.title) }
        TouchFeedback.shared.play(.confirm)
        UIAccessibility.post(notification:.layoutChanged,argument:textView)
    }
    @objc private func applyMaterial() {
        applyInputSurface(material,traits:traitCollection)
        if compactBot { updateSideGlass() }
    }

    private func updateSideGlass() {
        for (index,glass) in sideGlass.enumerated() {
            if !separated {
                glass.effect = nil
                glass.backgroundColor = .clear
            } else if #available(iOS 26,*), !UIAccessibility.isReduceTransparencyEnabled {
                let effect = UIGlassEffect(style:.regular)
                effect.isInteractive = true
                if index == 2 { effect.tintColor = TideTheme.controlAccent.color }
                glass.backgroundColor = .clear
                glass.effect = effect
            } else {
                glass.effect = nil
                glass.backgroundColor = index == 2 ? TideTheme.controlAccent.color : TideTheme.button.color
            }
        }
    }
    private var thumbnailHeight: CGFloat {
        traitCollection.verticalSizeClass == .compact ? 54 : 100
    }

    private func installAttachments() {
        inlineFile.isHidden = true
        shelf.isHidden = true
        shelf.axis = .vertical
        shelf.spacing = 6
        shelf.isLayoutMarginsRelativeArrangement = true
        shelf.directionalLayoutMargins = .init(top:8,leading:8,bottom:4,trailing:8)
        strip.showsHorizontalScrollIndicator = false
        strip.alwaysBounceHorizontal = false
        strip.accessibilityIdentifier = "draftAttachments"
        strip.contentInsetAdjustmentBehavior = .never
        tiles.spacing = 7
        strip.install(tiles)
        shelf.addArrangedSubview(strip)
        stripHeight.constant = thumbnailHeight
        stripHeight.priority = .init(999)
        NSLayoutConstraint.activate([
            stripHeight,
            tiles.topAnchor.constraint(equalTo:strip.contentLayoutGuide.topAnchor),
            tiles.bottomAnchor.constraint(equalTo:strip.contentLayoutGuide.bottomAnchor),
            tiles.leadingAnchor.constraint(equalTo:strip.contentLayoutGuide.leadingAnchor),
            tiles.trailingAnchor.constraint(equalTo:strip.contentLayoutGuide.trailingAnchor),
            tiles.heightAnchor.constraint(equalTo:strip.frameLayoutGuide.heightAnchor)
        ])
    }

    func setAttachments(_ files:[DraftFile], remove:@escaping(Int)->Void) {
        removeFile = remove
        let ids = files.map(\.id)
        guard attachmentIDs != ids else { return }
        revealNewest = ids.count > attachmentIDs.count
        attachmentIDs = ids
        attachedNames = files.map(\.name)
        let inline = files.count == 1 && !files[0].isImage
        let destination = inline ? inlineFile : tiles
        // Picker callbacks can arrive one at a time. Reuse existing thumbnails so adding
        // a photo never makes the earlier photos flash or decode again.
        let old = (inlineFile.arrangedSubviews + tiles.arrangedSubviews).compactMap { $0 as? DraftTile }
        let visible = window != nil && !isHidden && UIView.areAnimationsEnabled
        let reduced = UIAccessibility.isReduceMotionEnabled
        let container = superview
        let animated = visible && (closingTile != nil || revealNewest)
        if animated { container?.layoutIfNeeded() }
        var inserted = [DraftTile]()
        for tile in old where !ids.contains(tile.id) || tile.inline != inline {
            // Animate only an explicit dismissal. A send or account switch
            // must remove the previous draft immediately.
            if animated, tile.id == closingTile, let container,
               let ghost = tile.snapshotView(afterScreenUpdates: false) {
                ghost.frame = tile.convert(tile.bounds, to: container)
                ghost.isUserInteractionEnabled = false
                ghost.accessibilityElementsHidden = true
                container.addSubview(ghost)
                UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                    ghost.alpha = 0
                    if !reduced { ghost.transform = CGAffineTransform(scaleX: 0.84, y: 0.84) }
                } completion: { _ in ghost.removeFromSuperview() }
            }
            tile.removeFromSuperview()
        }
        for (i,file) in files.enumerated() {
            let tile = old.first { $0.id == file.id && $0.inline == inline } ??
                DraftTile(file:file,inline:inline) { [weak self] id in
                    guard let self, let index = self.attachmentIDs.firstIndex(of:id) else { return }
                    TouchFeedback.shared.play(.retract)
                    self.closingTile = id
                    self.removeFile?(index)
                    self.closingTile = nil
                    UIAccessibility.post(notification:.layoutChanged,argument:self.add)
                }
            tile.setIndex(i)
            if tile.superview == nil {
                destination.insertArrangedSubview(tile, at: i)
                if animated && file.isImage { inserted.append(tile) }
            } else if destination.arrangedSubviews[i] !== tile {
                destination.removeArrangedSubview(tile)
                destination.insertArrangedSubview(tile, at: i)
            }
        }
        inlineFile.isHidden = !inline
        placeholder.text = recipientPrompt
        textView.accessibilityHint = files.isEmpty ? nil : L10n.string(DraftPreviewController.disclosure, table: .common)
        shelf.isHidden = files.isEmpty || inline
        if shelf.isHidden {
            strip.contentOffset = .zero
            shelf.removeFromSuperview()
        } else if shelf.superview == nil {
            column.insertArrangedSubview(shelf,at:replyStrip == nil ? 0 : 1)
        }
        setNeedsLayout()
        guard animated, let container else { return }
        for tile in inserted {
            tile.alpha = 0
            if !reduced {
                tile.transform = CGAffineTransform(translationX: 0, y: 7).scaledBy(x: 0.89, y: 0.89)
            }
        }
        if reduced { container.layoutIfNeeded() }
        UIView.animate(withDuration: reduced ? 0.14 : 0.29, delay: 0,
                       usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            container.layoutIfNeeded()
            for tile in inserted {
                tile.alpha = 1
                tile.transform = .identity
            }
        }
    }
    private var recipientPrompt:String {
        if let recipient { return recipient }
        return compactBot ? String(format:L10n.string("chat.glass_input.message", table: .chat),BotProfile.current.name) : L10n.string("chat.glass_input.ask_anything", table: .chat)
    }
    func refreshRecipient() {
        guard compactBot else { return }
        placeholder.text = recipientPrompt
    }
    func updateBotLayout() {
        guard compactBot else { return }
        row.alignment = .bottom
        for (button,glass) in zip([add,mic,action],sideGlass) {
            glass.isUserInteractionEnabled = false
            glass.roundGlass(TideTheme.hit / 2)
            insertSubview(glass,belowSubview:column)
            glass.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                glass.centerXAnchor.constraint(equalTo:button.centerXAnchor),
                glass.centerYAnchor.constraint(equalTo:button.centerYAnchor),
                glass.widthAnchor.constraint(equalToConstant:TideTheme.hit),
                glass.heightAnchor.constraint(equalToConstant:TideTheme.hit)
            ])
        }
        column.removeArrangedSubview(textView)
        row.insertArrangedSubview(textView,at:2)
        field.isHidden = true
        placeholder.text = recipientPrompt; placeholder.font = .face(forTextStyle:.body)
        // The prompt starts exactly where the first letter will.
        row.setCustomSpacing(5,after:add)
        placeholderLead.constant = 4
        placeholderTop.isActive = false
        placeholder.centerYAnchor.constraint(equalTo:textView.frameLayoutGuide.centerYAnchor).isActive = true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if revealNewest, !strip.bounds.isEmpty, let last = tiles.arrangedSubviews.last, !last.bounds.isEmpty {
            revealNewest = false
            strip.scrollRectToVisible(last.convert(last.bounds,to:strip),animated:false)
        }
        guard textView.bounds.width != measuredWidth else { return }
        sizeEditor()
    }

    @objc private func dragEffort(_ gesture:UIPanGestureRecognizer) {
        if gesture.state == .began {
            begin?()
            var owner:UIResponder? = self
            while let current = owner {
                if let panel = (current as? UIViewController)?.children.compactMap({ $0 as? EffortPanel }).first {
                    activeEffortPanel = panel
                    break
                }
                owner = current.next
            }
        }
        activeEffortPanel?.scrub(gesture)
    }

    // Match the editable Dot field even when Chat and Tools only display a prompt.
    private static func linePadding(_ height:CGFloat,_ room:CGFloat = TideTheme.inputHeight) -> CGFloat {
        max(11,floor((room-height)/2))
    }
    static func compactHeight(for traits:UITraitCollection) -> CGFloat {
        let line = UIFont.face(forTextStyle:.body,compatibleWith:traits).lineHeight
        return max(TideTheme.inputHeight,ceil(line + 2 * linePadding(line)))
    }

    private func sizeEditor() {
        guard !textView.isHidden || (compactBot && listening) else { return }
        let width = textView.bounds.width > 0 ? textView.bounds.width : bounds.width
        guard let font = textView.font else { return }
        measuredWidth = width
        let line = font.lineHeight
        var split = false
        if compactBot {
            // Measure at the joined width in both states so wrapping is reversible.
            let joinedWidth = width + 2 * (textView.textContainerInset.left - 4) - (separated ? 2 * Self.discInset : 0)
            let fit = textView.sizeThatFits(CGSize(width:joinedWidth,height:.greatestFiniteMagnitude))
            let multiline = width > 0 && !textView.text.isEmpty &&
                fit.height > line * 1.5 + textView.textContainerInset.top + textView.textContainerInset.bottom
            split = !listening && (multiline || replyTo != nil)
            let side: CGFloat = split ? 20 : 4
            let padding = split ? Self.linePadding(line,TideTheme.hit) : Self.linePadding(line)
            // The prompt has to stay under the caret when the text moves in.
            if placeholderLead.constant != side { placeholderLead.constant = side }
            let margins = UIEdgeInsets(top:padding,left:side,bottom:padding,right:side)
            if textView.textContainerInset != margins { textView.textContainerInset = margins }
        }
        if selectedPlugin != nil && width > 0 {
            let margins = textView.textContainerInset
            let w = min(max(30,width-margins.left-margins.right-36),ceil(tokenButton.intrinsicContentSize.width))
            tokenButton.frame = CGRect(x:margins.left,y:margins.top-5,width:w,height:line+10)
            let box = CGRect(x:0,y:0,width:w+6,height:line-1)
            if textView.textContainer.exclusionPaths.first?.bounds != box {
                textView.textContainer.exclusionPaths = [UIBezierPath(rect:box)]
            }
        }
        let inset = textView.textContainerInset.top + textView.textContainerInset.bottom
        let minimum = max(TideTheme.hit,ceil(line + inset))
        let compact = traitCollection.verticalSizeClass == .compact
        let lines:CGFloat = compact ? 2 : shelf.isHidden ? 6 : 3
        let accessibility = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let ceiling:CGFloat = compact ? 74 : !shelf.isHidden ? 108 : accessibility ? 230 : 180
        let limit = max(minimum,min(ceiling,ceil(line * lines + inset)))
        // An empty UITextView reports a different fitting height once attached to a window.
        // Reserve exactly one line from font metrics even before the first width is available.
        let height = textView.text.isEmpty || width <= 0 ? minimum :
            ceil(textView.sizeThatFits(CGSize(width:width,height:.greatestFiniteMagnitude)).height)
        let next = min(limit,max(minimum,height))
        let changing = split != separated
        if editorHeight.constant != next { editorHeight.constant = next }
        if changing {
            separated = split
            arrangeRow()
            for button in [add,mic,action] { button.detached = split }
            leadingGlass.constant = split && !wordsOnly ? TideTheme.hit + 7 : 0
            trailingGlass.constant = split ? -(TideTheme.hit + 12) : 0
            updateReplyInsets()
            updateComposerCornerRadius()
            UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0 : 0.28,
                           delay:0,usingSpringWithDamping:0.9,initialSpringVelocity:0,
                           options:[.allowUserInteraction,.beginFromCurrentState]) {
                self.updateSideGlass()
                self.superview?.layoutIfNeeded()
            }
        }
        if textView.isScrollEnabled != (height > limit) {
            textView.isScrollEnabled = height > limit
            if !textView.isScrollEnabled { textView.contentOffset = .zero }
        }
    }
    func update(editing: Bool, recording: Bool) {
        effortDrag.isEnabled = editing && !recording && !compactBot
        allowsCommands = editing && !recording && offersCommands
        add.isHidden = wordsOnly
        updateComposerCornerRadius(editing:editing)
        placeholder.isHidden = selectedPlugin != nil || !textView.text.isEmpty
        let showText = editing && (compactBot || !listening)
        if textView.isHidden == showText { textView.isHidden = !showText }
        if row.isHidden != listening { row.isHidden = listening; dictation.isHidden = !listening }
        holdPress?.isEnabled = !editing && hold != nil
        let preview = textView.text.isEmpty ? L10n.string("chat.glass_input.ask_anything", table: .chat) : String(textView.text.prefix(180)).replacingOccurrences(of:"\n",with:" ")
        let open = editing && !compactBot
        effortPill.isHidden = !open
        effortPill.text = EffortPanel.name(effort,work:workMode)
        field.setTitle(open ? nil : editing ? effortPill.text : preview, for:.normal)
        field.setTitleColor(!editing && !textView.text.isEmpty ? TideTheme.ink.color : TideTheme.secondary.color,for:.normal)
        field.accessibilityValue = editing ? EffortPanel.name(effort,work:workMode) : preview
        field.accessibilityLabel = L10n.string(editing ? "Effort" : "Write a message", table: .common)
        // Both ends of the row keep the same air between their discs.
        row.setCustomSpacing(open ? 4 : 9,after:add)
        row.setCustomSpacing(open ? 8 : UIStackView.spacingUseDefault,after:field)
        let send = (hasFiles || !textView.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty) && !recording
        let hideMic = wordsOnly || recording || (send && (compactBot || !editing))
        if mic.isHidden != hideMic { mic.isHidden = hideMic }
        let symbol = recording ? "stop.fill" : send ? "arrow.up" : "waveform"
        action.setImage(glyph(symbol, withConfiguration:actionImage), for:.normal)
        action.accessibilityLabel = L10n.string(recording ? "Stop dictation" : send ? "Send message" : "Voice conversation", table: .common)
        offersConversation = !compactBot && !send && !recording && converse != nil
        let hideAction = !send && !recording && !offersConversation
        if action.isHidden != hideAction { action.isHidden = hideAction }
        if compactBot {
            sideGlass[0].isHidden = listening || wordsOnly
            sideGlass[1].isHidden = hideMic || listening
            sideGlass[2].isHidden = hideAction || listening
        }
        sizeEditor()
        // One solid control ends the capsule. The others rest on a faint disc.
        action.capsuleSize = send ? TideTheme.sendCapsule : TideTheme.composerDisc
        action.fill = send ? TideTheme.controlAccent.color : TideTheme.ink.color
        action.tintColor = send ? TideTheme.onAccent : TideTheme.paper.color
        opened = open
        arrangeRow()
        refreshCommands()
    }
}

/// The effort a message will be sent with, on the same faint bed as the discs.
private final class EffortPill:UIView {
    private let name = UILabel()
    var text = "" { didSet { if text != oldValue { name.text = text } } }
    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled = false
        backgroundColor = TideTheme.disc
        name.font = UIFontMetrics(forTextStyle:.subheadline).scaledFont(for:.face(ofSize:15,weight:.medium),maximumPointSize:22)
        name.adjustsFontForContentSizeCategory = true
        name.textColor = TideTheme.reply.color
        name.lineBreakMode = .byTruncatingTail
        let mark = UIImageView(image:UIImage(icon:"chevron.down",withConfiguration:UIImage.SymbolConfiguration(pointSize:9,weight:.bold)))
        mark.tintColor = TideTheme.secondary.color
        mark.setContentCompressionResistancePriority(.required,for:.horizontal)
        let line = UIStackView(arrangedSubviews:[name,mark])
        line.spacing = 6
        line.alignment = .center
        install(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo:leadingAnchor,constant:14),
            line.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-12),
            line.topAnchor.constraint(equalTo:topAnchor,constant:5),
            line.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-5)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}

private final class DraftTile:UIView {
    let id:UUID
    let inline:Bool
    private let preview = PressFeedbackButton(type:.custom)
    private let close = PressFeedbackButton(type:.custom)
    func setIndex(_ index:Int) {
        preview.accessibilityIdentifier = "draftAttachment-\(index)"
        close.accessibilityIdentifier = "removeDraftAttachment-\(index)"
    }
    init(file:DraftFile,inline:Bool,remove:@escaping(UUID)->Void) {
        self.id = file.id
        self.inline = inline
        super.init(frame:.zero)
        preview.accessibilityLabel = file.name
        preview.accessibilityValue = file.detail
        preview.accessibilityHint = L10n.string(DraftPreviewController.disclosure, table: .common)
        preview.layer.cornerCurve = .continuous
        preview.layer.cornerRadius = inline ? 12 : 17
        preview.clipsToBounds = true
        if inline {
            let bed = UIView()
            bed.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.08)
            bed.layer.cornerCurve = .continuous
            bed.layer.cornerRadius = 11
            bed.isUserInteractionEnabled = false
            preview.install(bed)
            NSLayoutConstraint.activate([
                bed.topAnchor.constraint(equalTo:preview.topAnchor,constant:4),
                bed.bottomAnchor.constraint(equalTo:preview.bottomAnchor,constant:-4),
                bed.leadingAnchor.constraint(equalTo:preview.leadingAnchor),
                bed.trailingAnchor.constraint(equalTo:preview.trailingAnchor)
            ])
        } else {
            preview.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.08)
        }
        preview.addAction(UIAction { [weak self] _ in
            var next = self?.next
            while let responder = next {
                if let controller = responder as? UIViewController {
                    guard controller.presentedViewController == nil else { return }
                    controller.presentAttachment(file)
                    return
                }
                next = responder.next
            }
        },for:.touchUpInside)
        install(preview)
        preview.pinEdges(to:self)
        let name = label("",.meta)
        name.text = file.name
        name.lineBreakMode = .byTruncatingMiddle
        name.numberOfLines = 1
        name.font = UIFontMetrics(forTextStyle:.caption1).scaledFont(for:.face(ofSize:13,weight:.medium),maximumPointSize:16)
        let kind = label("",.meta,color:TideTheme.reply)
        kind.text = file.kind
        kind.numberOfLines = 1
        kind.font = UIFontMetrics(forTextStyle:.caption2).scaledFont(for:.face(ofSize:11),maximumPointSize:14)
        let labels = UIStackView(arrangedSubviews:[name,kind])
        labels.axis = .vertical
        labels.isUserInteractionEnabled = false
        labels.accessibilityElementsHidden = true
        preview.install(labels)
        NSLayoutConstraint.activate([
            labels.leadingAnchor.constraint(equalTo:preview.leadingAnchor,constant:inline ? 7 : 12),
            labels.trailingAnchor.constraint(equalTo:preview.trailingAnchor,constant:-40),
            labels.centerYAnchor.constraint(equalTo:preview.centerYAnchor)
        ])
        if file.isImage {
            let photo = DraftThumbnail(file:file,pixels:320)
            preview.install(photo)
            photo.pinEdges(to:preview)
            let square = widthAnchor.constraint(equalTo:heightAnchor)
            square.priority = .init(999)
            square.isActive = true
            widthAnchor.constraint(greaterThanOrEqualToConstant:96).isActive = true
        } else {
            widthAnchor.constraint(equalToConstant:inline ? 112 : 168).isActive = true
            if inline { heightAnchor.constraint(equalToConstant:TideTheme.hit).isActive = true }
        }
        close.accessibilityLabel = L10n.string("accessibility.glass_input.remove_attachment", table: .accessibility) + ", " + file.name
        let icon = UIImageView(image:glyph("xmark"))
        icon.contentMode = .scaleAspectFit
        icon.tintColor = .white
        let badge = UIView()
        badge.backgroundColor = UIColor.black.withAlphaComponent(0.68)
        badge.layer.cornerRadius = 11
        badge.isUserInteractionEnabled = false
        close.addAction(UIAction { [id] _ in remove(id) },for:.touchUpInside)
        install(close)
        close.install(badge)
        badge.install(icon)
        NSLayoutConstraint.activate([
            close.trailingAnchor.constraint(equalTo:trailingAnchor),
            close.topAnchor.constraint(equalTo:topAnchor),
            close.widthAnchor.constraint(equalToConstant:44),
            close.heightAnchor.constraint(equalToConstant:44),
            badge.centerXAnchor.constraint(equalTo:close.centerXAnchor,constant:3),
            badge.centerYAnchor.constraint(equalTo:close.centerYAnchor,constant:inline ? 0 : -3),
            badge.widthAnchor.constraint(equalToConstant:22),
            badge.heightAnchor.constraint(equalToConstant:22),
            icon.centerXAnchor.constraint(equalTo:badge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo:badge.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant:14),
            icon.heightAnchor.constraint(equalToConstant:14)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }
}

func applyInputSurface(_ material:UIVisualEffectView, traits:UITraitCollection) {
    // The system draws the edge and the shadow of its glass. Only the opaque
    // surface that stands in for it needs a line of its own.
    let solid = UIAccessibility.isReduceTransparencyEnabled
    let surface = glassMaterial()
    // In the dark the field is the page itself, seen through its lit edge.
    if #available(iOS 26,*), traits.userInterfaceStyle == .dark, let glass = surface as? UIGlassEffect {
        glass.tintColor = TideTheme.paper.color.resolvedColor(with:traits).withAlphaComponent(0.49)
    }
    material.effect = solid ? nil : surface
    material.backgroundColor = solid ? TideTheme.button.color : .clear
    material.layer.borderWidth = solid ? 0.5 : 0
    material.layer.borderColor = TideTheme.stroke.resolvedColor(with:traits).cgColor
}

final class SendButton:PressFeedbackButton {
    // Keep the backing layer below UIButton's replaceable image view, even
    // when the recording or appearance state changes in the same frame.
    var detached = false { didSet { capsule.isHidden = detached } }
    private let capsule = CALayer()
    var capsuleSize = TideTheme.sendCapsule { didSet { if oldValue != capsuleSize { setNeedsLayout() } } }
    var fill:UIColor = .clear { didSet { setNeedsLayout() } }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if capsule.superlayer == nil {
            capsule.zPosition = -1
            layer.insertSublayer(capsule,at:0)
        }
        capsule.bounds = CGRect(origin:.zero,size:capsuleSize)
        capsule.position = CGPoint(x:bounds.midX,y:bounds.midY)
        capsule.cornerRadius = capsule.bounds.height/2
        capsule.backgroundColor = fill.resolvedColor(with:traitCollection).cgColor
        CATransaction.commit()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }
}

extension GlassInput {
    /// Preserve a single material surface while its title gives way to the editor.
    func animateExpansion(in container:UIView,expanding:Bool,update:()->Void) {
        container.layoutIfNeeded()
        let reduce = UIAccessibility.isReduceMotionEnabled
        let duration = reduce ? 0.14 : expanding ? 0.4 : 0.32
        // Freeze only the old controls, never the glass or the keyboard. The
        // stack changes alignment and intrinsic sizes as it expands; drawing
        // its new labels during that layout would stretch their glyphs.
        let outgoing = reduce ? nil : column.snapshotView(afterScreenUpdates:false)
        if let outgoing {
            outgoing.frame = column.frame
            outgoing.isUserInteractionEnabled = false
            outgoing.accessibilityElementsHidden = true
            material.contentView.addSubview(outgoing)
        }
        if !reduce {
            let fade = CAKeyframeAnimation(keyPath:"opacity")
            fade.values = [0,0,1]
            fade.keyTimes = [0,0.44,1]
            fade.duration = 0.28
            column.layer.add(fade,forKey:"composer.controls")
        }
        update()
        UIView.animate(withDuration:duration,delay:0,usingSpringWithDamping:0.89,
                       initialSpringVelocity:0,options:[.allowUserInteraction,.beginFromCurrentState]) {
            container.layoutIfNeeded()
        }
        UIView.animate(withDuration:0.10,delay:0,options:[.allowUserInteraction,.curveEaseOut]) {
            outgoing?.alpha = 0
        } completion:{ _ in outgoing?.removeFromSuperview() }
    }
}
