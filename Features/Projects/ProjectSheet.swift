import UIKit

/// Creates a project, or changes one that exists.
final class ProjectSheet:UIViewController,UITextFieldDelegate,UITextViewDelegate {
    var close:(()->Void)?
    /// Receives the finished draft. A thrown error is shown under the name.
    var submit:((Project,[UUID:DraftFile]) throws -> Void)?
    private var draft:Project
    private let isExisting:Bool
    private var files:[UUID:DraftFile] = [:]
    private let media = MediaSelection()

    private let scroll = UIScrollView()
    private let column = UIStackView()
    private let name = UITextField()
    private let problem = label("",.meta,color:TideTheme.reply)
    private let badge = PressFeedbackButton(type:.custom)
    private let picker = UIStackView()
    private var iconButtons:[UIButton] = []
    private var tintButtons:[UIButton] = []
    private let goal = UITextView()
    private let hint = label("Finalize the Q3 launch plan",.list,color:TideTheme.secondary)
    private let context = UIStackView()
    private lazy var cross = GlyphButton("xmark","Close") { [weak self] in self?.close?() }
    private lazy var check = GlyphButton("check",isExisting ? "Done" : "Create a project",primary:true) { [weak self] in self?.finish() }

    init(_ project:Project? = nil) {
        draft = project ?? Project(name:"")
        isExisting = project != nil
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }

    private func caption(_ text:String) -> UIView {
        let words = label(text,.caption,color:TideTheme.secondary)
        words.font = UIFontMetrics(forTextStyle:.subheadline).scaledFont(for:.face(ofSize:15.5))
        let holder = UIView()
        holder.install(words)
        NSLayoutConstraint.activate([
            words.leadingAnchor.constraint(equalTo:holder.leadingAnchor,constant:20),
            words.trailingAnchor.constraint(lessThanOrEqualTo:holder.trailingAnchor,constant:-20),
            words.topAnchor.constraint(equalTo:holder.topAnchor),
            words.bottomAnchor.constraint(equalTo:holder.bottomAnchor)
        ])
        return holder
    }
    private func plate() -> UIView {
        let plate = UIView()
        plate.backgroundColor = TideTheme.floating.color
        plate.layer.cornerCurve = .continuous
        plate.layer.cornerRadius = 26
        return plate
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TideTheme.paper.color
        let title = label(isExisting ? "Edit project" : "New project",.list)
        title.font = .face(forTextStyle:.headline)
        title.accessibilityTraits.insert(.header)
        title.textAlignment = .center
        view.install(scroll)
        view.install(title)
        view.install(cross)
        view.install(check)
        check.accessibilityIdentifier = "project-submit"
        scroll.keyboardDismissMode = .interactive
        scroll.alwaysBounceVertical = true
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.install(column)
        scroll.tideEdges(top:[title,cross,check],bottom:[])
        column.axis = .vertical
        column.spacing = 10

        let nameRow = plate()
        badge.layer.cornerCurve = .continuous
        badge.layer.cornerRadius = 11
        badge.accessibilityLabel = L10n.string("Choose an icon",table:.common)
        badge.accessibilityIdentifier = "project-icon"
        badge.addAction(UIAction { [weak self] _ in self?.togglePicker() },for:.touchUpInside)
        name.text = draft.name
        name.font = .face(forTextStyle:.body)
        name.adjustsFontForContentSizeCategory = true
        name.textColor = TideTheme.ink.color
        name.attributedPlaceholder = NSAttributedString(string:L10n.string("Project name",table:.common),attributes:[.foregroundColor:TideTheme.secondary.color])
        name.accessibilityLabel = L10n.string("Name",table:.common)
        name.accessibilityIdentifier = "project-name"
        name.returnKeyType = .next
        name.delegate = self
        name.addAction(UIAction { [weak self] _ in self?.refresh() },for:.editingChanged)
        nameRow.install(badge)
        nameRow.install(name)
        NSLayoutConstraint.activate([
            nameRow.heightAnchor.constraint(greaterThanOrEqualToConstant:60),
            badge.leadingAnchor.constraint(equalTo:nameRow.leadingAnchor,constant:16),
            badge.centerYAnchor.constraint(equalTo:nameRow.centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant:36),badge.heightAnchor.constraint(equalToConstant:36),
            name.leadingAnchor.constraint(equalTo:badge.trailingAnchor,constant:12),
            name.trailingAnchor.constraint(equalTo:nameRow.trailingAnchor,constant:-18),
            name.topAnchor.constraint(equalTo:nameRow.topAnchor),name.bottomAnchor.constraint(equalTo:nameRow.bottomAnchor)
        ])
        buildPicker()

        let goalPlate = plate()
        goal.text = draft.goal
        goal.font = .face(forTextStyle:.body)
        goal.adjustsFontForContentSizeCategory = true
        goal.textColor = TideTheme.ink.color
        goal.tintColor = TideTheme.controlAccent.color
        goal.backgroundColor = .clear
        goal.isScrollEnabled = false
        goal.textContainer.lineFragmentPadding = 0
        goal.textContainerInset = .init(top:18,left:20,bottom:18,right:20)
        goal.delegate = self
        goal.accessibilityLabel = L10n.string("What do you want to work on? (optional)",table:.common)
        goal.accessibilityIdentifier = "project-goal"
        hint.font = .face(forTextStyle:.body)
        hint.isUserInteractionEnabled = false
        hint.isAccessibilityElement = false
        goalPlate.install(goal)
        goalPlate.install(hint)
        goal.pinEdges(to:goalPlate)
        NSLayoutConstraint.activate([
            goalPlate.heightAnchor.constraint(greaterThanOrEqualToConstant:94),
            hint.leadingAnchor.constraint(equalTo:goalPlate.leadingAnchor,constant:20),
            hint.trailingAnchor.constraint(equalTo:goalPlate.trailingAnchor,constant:-20),
            hint.topAnchor.constraint(equalTo:goalPlate.topAnchor,constant:18)
        ])
        let contextPlate = plate()
        contextPlate.clipsToBounds = true
        context.axis = .vertical
        contextPlate.install(context)
        context.pinEdges(to:contextPlate)

        problem.isHidden = true
        for item in [caption("Name"),nameRow,picker,problem,caption("What do you want to work on? (optional)"),goalPlate,caption("Context (optional)"),contextPlate] {
            column.addArrangedSubview(item)
        }
        for item in [nameRow,picker,problem,goalPlate] { column.setCustomSpacing(26,after:item) }
        media.host = self
        media.receive = { [weak self] file in
            guard let self else { return }
            guard draft.context.filter({ $0.file != nil || self.files[$0.id] != nil }).count < 6, file.bytes.count <= 8 * 1024 * 1024 else {
                media.error("Up to 6 files, 8 MB each")
                return
            }
            let note = Project.Note(title:file.name)
            files[note.id] = file
            draft.context.append(note)
            showContext()
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            cross.leadingAnchor.constraint(equalTo:safe.leadingAnchor,constant:20),
            cross.topAnchor.constraint(equalTo:view.topAnchor,constant:18),
            check.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-20),
            check.centerYAnchor.constraint(equalTo:cross.centerYAnchor),
            title.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            title.centerYAnchor.constraint(equalTo:cross.centerYAnchor),
            title.leadingAnchor.constraint(greaterThanOrEqualTo:cross.trailingAnchor,constant:8),
            title.trailingAnchor.constraint(lessThanOrEqualTo:check.leadingAnchor,constant:-8),
            scroll.topAnchor.constraint(equalTo:view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo:safe.leadingAnchor),scroll.trailingAnchor.constraint(equalTo:safe.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo:view.keyboardLayoutGuide.topAnchor),
            column.topAnchor.constraint(equalTo:scroll.contentLayoutGuide.topAnchor),
            column.bottomAnchor.constraint(equalTo:scroll.contentLayoutGuide.bottomAnchor),
            column.leadingAnchor.constraint(equalTo:scroll.contentLayoutGuide.leadingAnchor,constant:20),
            column.trailingAnchor.constraint(equalTo:scroll.contentLayoutGuide.trailingAnchor,constant:-20),
            column.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor,constant:-40)
        ])
        scroll.contentInset = .init(top:18 + TideTheme.hit + 28,left:0,bottom:24,right:0)
        paintBadge()
        showContext()
        refresh()
        hint.isHidden = !goal.text.isEmpty
    }
    override func viewDidAppear(_ animated:Bool) {
        super.viewDidAppear(animated)
        if !isExisting, name.text?.isEmpty == true { name.becomeFirstResponder() }
    }

    // MARK: Icon

    private func paintBadge() {
        badge.setImage(glyph(draft.icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:17,weight:.regular)),for:.normal)
        badge.tintColor = draft.color
        badge.backgroundColor = draft.color.withAlphaComponent(0.14)
        for (index,button) in iconButtons.enumerated() {
            let chosen = Project.icons[index] == draft.icon
            button.tintColor = chosen ? draft.color : TideTheme.glyph.color
            button.backgroundColor = chosen ? draft.color.withAlphaComponent(0.14) : .clear
            button.isSelected = chosen
        }
        for (index,button) in tintButtons.enumerated() {
            let chosen = Project.tints[index].rawValue == draft.tint
            button.layer.borderWidth = chosen ? 2 : 0
            button.layer.borderColor = TideTheme.ink.color.resolvedColor(with:traitCollection).cgColor
            button.isSelected = chosen
        }
    }
    private func buildPicker() {
        picker.axis = .vertical
        picker.spacing = 6
        picker.isHidden = true
        for start in stride(from:0,to:Project.icons.count,by:7) {
            let row = UIStackView()
            row.distribution = .fillEqually
            for symbol in Project.icons[start..<min(start + 7,Project.icons.count)] {
                let button = PressFeedbackButton(type:.custom)
                button.setImage(glyph(symbol,withConfiguration:UIImage.SymbolConfiguration(pointSize:18,weight:.regular)),for:.normal)
                button.accessibilityLabel = symbol.replacingOccurrences(of:".",with:" ")
                button.layer.cornerRadius = 13
                button.layer.cornerCurve = .continuous
                button.heightAnchor.constraint(equalToConstant:TideTheme.hit).isActive = true
                button.addAction(UIAction { [weak self] _ in
                    TouchFeedback.shared.play(.detent)
                    self?.draft.icon = symbol
                    self?.paintBadge()
                },for:.touchUpInside)
                iconButtons.append(button)
                row.addArrangedSubview(button)
            }
            picker.addArrangedSubview(row)
        }
        let row = UIStackView()
        row.distribution = .equalSpacing
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = .init(top:8,leading:10,bottom:0,trailing:10)
        for tint in Project.tints {
            let button = PressFeedbackButton(type:.custom)
            button.backgroundColor = tint.pigment.color
            button.layer.cornerRadius = 14
            button.accessibilityLabel = tint.name
            button.widthAnchor.constraint(equalToConstant:28).isActive = true
            button.heightAnchor.constraint(equalToConstant:28).isActive = true
            button.addAction(UIAction { [weak self] _ in
                TouchFeedback.shared.play(.detent)
                self?.draft.tint = tint.rawValue
                self?.paintBadge()
            },for:.touchUpInside)
            tintButtons.append(button)
            row.addArrangedSubview(button)
        }
        picker.addArrangedSubview(row)
    }
    private func togglePicker() {
        TouchFeedback.shared.play(picker.isHidden ? .expand : .retract)
        view.endEditing(true)
        let show = picker.isHidden
        picker.alpha = show ? 0 : 1
        UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0 : 0.32,delay:0,usingSpringWithDamping:0.92,initialSpringVelocity:0,options:.allowUserInteraction) {
            self.picker.isHidden = !show
            self.picker.alpha = show ? 1 : 0
            self.view.layoutIfNeeded()
        }
    }

    // MARK: Context

    private func showContext() {
        context.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for note in draft.context {
            let icon = UIImageView(image:glyph(note.text == nil ? "doc" : "text.bubble"))
            icon.tintColor = TideTheme.glyph.color
            icon.contentMode = .scaleAspectFit
            icon.widthAnchor.constraint(equalToConstant:22).isActive = true
            let title = label("",.list)
            title.text = note.title
            title.font = .face(forTextStyle:.body)
            title.numberOfLines = 1
            title.lineBreakMode = .byTruncatingMiddle
            let remove = PressFeedbackButton(type:.custom)
            remove.setImage(glyph("xmark"),for:.normal)
            remove.tintColor = TideTheme.secondary.color
            remove.accessibilityLabel = L10n.string("Remove",table:.common) + " " + note.title
            remove.widthAnchor.constraint(equalToConstant:TideTheme.hit).isActive = true
            remove.addAction(UIAction { [weak self] _ in
                self?.draft.context.removeAll { $0.id == note.id }
                self?.files[note.id] = nil
                TouchFeedback.shared.play(.retract)
                self?.showContext()
            },for:.touchUpInside)
            let row = UIStackView(arrangedSubviews:[icon,title,remove])
            row.spacing = 16
            row.alignment = .fill
            row.isLayoutMarginsRelativeArrangement = true
            row.directionalLayoutMargins = .init(top:0,leading:20,bottom:0,trailing:6)
            row.heightAnchor.constraint(greaterThanOrEqualToConstant:54).isActive = true
            context.addArrangedSubview(row)
        }
        var look = UIButton.Configuration.plain().typed
        look.image = glyph("plus")
        look.imagePadding = 16
        look.title = L10n.string("Add context",table:.common)
        look.baseForegroundColor = TideTheme.ink.color
        look.contentInsets = .init(top:16,leading:20,bottom:16,trailing:20)
        look.titleTextAttributesTransformer = .init { var copy = $0; copy.font = .face(forTextStyle:.body); return copy }
        let add = PressFeedbackButton(configuration:look)
        add.contentHorizontalAlignment = .leading
        add.accessibilityIdentifier = "project-context"
        add.showsMenuAsPrimaryAction = true
        add.menu = UIMenu(children:[
            UIAction(title:L10n.string("Photos",table:.common),image:glyph("photo.on.rectangle")) { [weak self] _ in self?.view.endEditing(true); self?.media.photos() },
            UIAction(title:L10n.string("Files",table:.common),image:glyph("doc")) { [weak self] _ in self?.view.endEditing(true); self?.media.documents() },
            UIAction(title:L10n.string("Write a note",table:.common),image:glyph("new")) { [weak self] _ in self?.writeNote() }
        ])
        add.heightAnchor.constraint(greaterThanOrEqualToConstant:58).isActive = true
        context.addArrangedSubview(add)
    }
    private func writeNote() {
        let palette = ActionPalette("Write a note",detail:L10n.string("Every task in this project can read it.",table:.common))
        palette.field("Note").autocapitalizationType = .sentences
        palette.canSubmit = { !($0.first ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
        palette.show(in:self,submit:"Add") { [weak self] values in
            guard let self, let text = values.first?.trimmingCharacters(in:.whitespacesAndNewlines), !text.isEmpty else { return }
            draft.context.append(Project.Note(title:String(text.prefix(60)),text:text))
            showContext()
        }
    }

    // MARK: Finish

    private func refresh() {
        let text = (name.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        let objection = text.isEmpty ? nil : ProjectDesk.shared.objection(to:text,except:isExisting ? draft.id : nil)
        problem.text = objection
        problem.isHidden = objection == nil
        check.isEnabled = !text.isEmpty && objection == nil
        check.alpha = check.isEnabled ? 1 : 0.45
    }
    private func finish() {
        guard check.isEnabled else { return }
        draft.name = name.text ?? ""
        draft.goal = goal.text.trimmingCharacters(in:.whitespacesAndNewlines)
        view.endEditing(true)
        do { try submit?(draft,files); TouchFeedback.shared.play(.confirm); close?() }
        catch {
            TouchFeedback.shared.play(.warning)
            problem.text = NativeWorkspace.readableError(error)
            problem.isHidden = false
        }
    }
    func textFieldShouldReturn(_ textField:UITextField) -> Bool { goal.becomeFirstResponder(); return true }
    func textViewDidChange(_ textView:UITextView) { hint.isHidden = !textView.text.isEmpty }
    func textView(_ textView:UITextView,shouldChangeTextIn range:NSRange,replacementText text:String) -> Bool {
        (textView.text as NSString).length - range.length + (text as NSString).length <= 4000
    }
}
