import UIKit
import AVFoundation

/// A study session has two editors with different meanings. Keep the pending
/// topic (including its attachment) separate from each unanswered exercise.
final class StudyPractice: UIStackView, UITextViewDelegate, AVSpeechSynthesizerDelegate {
    let input: UITextView
    private let submit: UIButton
    private let attachment: UIButton
    private let composer = UIStackView()
    private let prompt = UILabel()
    private let note = UILabel()
    private let lesson = UIStackView()
    private let speaker = AVSpeechSynthesizer()
    private weak var speechButton: UIButton?
    private var speech: AVSpeechUtterance?
    private var inputHeight: NSLayoutConstraint!
    private var exercise: String?
    private var answers = [String:String]()
    var importName: String? { didSet { update() } }
    var canSubmit = false { didSet { update() } }

    init(input: UITextView, submit: UIButton, attachment: UIButton) {
        self.input = input
        self.submit = submit
        self.attachment = attachment
        super.init(frame: .zero)
        axis = .vertical
        spacing = 18
        lesson.axis = .vertical
        lesson.spacing = 10
        addArrangedSubview(lesson)
        composer.axis = .vertical
        composer.spacing = 2
        composer.backgroundColor = TideTheme.column.color
        composer.layer.cornerRadius = 26
        composer.layer.cornerCurve = .continuous
        composer.isLayoutMarginsRelativeArrangement = true
        composer.directionalLayoutMargins = .init(top:2,leading:10,bottom:10,trailing:10)
        input.backgroundColor = .clear
        input.textContainerInset = .init(top:16,left:5,bottom:8,right:5)
        input.delegate = self
        inputHeight = input.heightAnchor.constraint(equalToConstant:96)
        inputHeight.isActive = true
        input.install(prompt)
        prompt.isAccessibilityElement = false
        prompt.font = .face(forTextStyle:.body)
        prompt.adjustsFontForContentSizeCategory = true
        prompt.numberOfLines = 0
        prompt.textColor = .researchDetail
        NSLayoutConstraint.activate([
            prompt.leadingAnchor.constraint(equalTo:input.frameLayoutGuide.leadingAnchor,constant:10),
            prompt.trailingAnchor.constraint(equalTo:input.frameLayoutGuide.trailingAnchor,constant:-10),
            prompt.topAnchor.constraint(equalTo:input.frameLayoutGuide.topAnchor,constant:16)
        ])
        composer.addArrangedSubview(input)
        note.font = .face(forTextStyle:.footnote)
        note.adjustsFontForContentSizeCategory = true
        note.textColor = .researchDetail
        note.numberOfLines = 2
        note.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        let actions = UIStackView(arrangedSubviews:[attachment,note,submit])
        actions.alignment = .center
        actions.spacing = 10
        composer.addArrangedSubview(actions)
        for control in [attachment,submit] {
            control.configuration?.contentInsets = .zero
            control.configuration?.imagePadding = 0
            let width = control.widthAnchor.constraint(equalToConstant:44)
            width.priority = .init(999)
            width.isActive = true
            control.heightAnchor.constraint(equalToConstant:44).isActive = true
        }
        submit.configuration?.image = UIImage(icon:"arrow.up",withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.semibold))
        speaker.delegate = self
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) { (editor:StudyPractice,_) in editor.update() }
    }
    required init(coder:NSCoder) { fatalError() }

    private func label(_ value:String, _ style:UIFont.TextStyle, color:UIColor = .label, bold:Bool = false) -> UILabel {
        let v = UILabel()
        v.numberOfLines = 0
        v.adjustsFontForContentSizeCategory = true
        v.font = bold ? TideTheme.serif(style == .title1 ? 28 : style == .title2 ? 23 : 20,.medium,style) : .face(forTextStyle:style)
        v.textColor = color
        v.text = value
        return v
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { speaker.stopSpeaking(at:.immediate) }
    }

    private func clearLesson() {
        if window != nil, !UIAccessibility.isReduceMotionEnabled {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.18
            lesson.layer.add(transition,forKey:"study-content")
        }
        speaker.stopSpeaking(at:.immediate)
        speech = nil
        lesson.arrangedSubviews.forEach { $0.removeFromSuperview() }
        arrangedSubviews.compactMap { $0 as? PluginExamples }.forEach { $0.removeFromSuperview() }
    }

    func saveAnswer() {
        if let exercise {
            answers[exercise] = input.text.isEmpty ? nil : input.text
        }
    }

    func library() {
        input.resignFirstResponder()
        clearLesson()
        exercise = nil
        let title = label(L10n.string("common.study_practice.what_would_you_like_to", table: .common),.title1,bold:true)
        title.accessibilityTraits = .header
        let intro = label(L10n.string("common.study_practice.practise_one_question_at_a", table: .common),.subheadline,color:.researchDetail)
        lesson.addArrangedSubview(PluginPrelude("study",title:title,detail:intro))
        if composer.superview == nil { addArrangedSubview(composer) }
        addArrangedSubview(PluginExamples("study",field:input))
        attachment.isHidden = false
        attachment.configuration?.image = UIImage(icon:importName == nil ? "paperclip" : "xmark.circle")
        input.accessibilityLabel = L10n.string("accessibility.study_practice.study_topic", table: .accessibility)
        submit.accessibilityLabel = L10n.string("accessibility.study_practice.start_practice", table: .accessibility)
        prompt.text = L10n.string("common.study_practice.enter_a_topic_or_paste", table: .common)
        update()
    }

    func pending(_ query:String) {
        clearLesson()
        composer.removeFromSuperview()
        lesson.addArrangedSubview(label(query,.title3,bold:true))
    }

    func show(_ output:Object, question:String, query:String, id:String, active:Bool, accent:UIColor) {
        clearLesson()
        if exercise != id { input.text = answers[id] ?? "" }
        exercise = active ? id : nil
        canSubmit = active
        let concept = output["concept"] as? String ?? L10n.string("common.study_practice.practice", table: .common)
        let title = label(concept.prefix(1).uppercased()+concept.dropFirst(),.headline)
        title.accessibilityTraits = .header
        let details = UIStackView(arrangedSubviews:[title])
        details.axis = .vertical
        details.spacing = 4
        if let prerequisite = output["prerequisite"] as? String,!prerequisite.isEmpty {
            details.addArrangedSubview(label(L10n.string("common.study_practice.builds_on", table: .common)+prerequisite,.subheadline,color:.researchDetail))
        }
        if let value=output["mastery"] as? Int {
            let score=min(100,max(0,value))
            let scoreText = label(L10n.string("common.study_practice.mastery", table: .common)+"  \(score)%",.headline,color:accent)
            let header = UIStackView(arrangedSubviews:[details,scoreText])
            header.spacing = 12
            header.alignment = .center
            if traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
                header.axis = .vertical
                header.alignment = .leading
            }
            scoreText.setContentHuggingPriority(.required,for:.horizontal)
            scoreText.setContentCompressionResistancePriority(.required,for:.horizontal)
            lesson.addArrangedSubview(header)
            let meter = UIProgressView(progressViewStyle:.default)
            meter.isAccessibilityElement = false
            meter.trackTintColor = .tertiarySystemFill
            meter.progressTintColor = accent
            meter.setProgress(Float(score)/100,animated:!UIAccessibility.isReduceMotionEnabled && window != nil)
            lesson.addArrangedSubview(meter)
            lesson.setCustomSpacing(20,after:meter)
        } else {
            title.textColor=accent
            lesson.addArrangedSubview(details)
        }
        if output["topic"] as? String != query, !query.isEmpty {
            let reply = label(query,.subheadline,color:.researchDetail)
            let marker = UIView()
            marker.backgroundColor = accent.withAlphaComponent(0.6)
            marker.layer.cornerRadius = 1.5
            marker.widthAnchor.constraint(equalToConstant:3).isActive = true
            let quote = UIStackView(arrangedSubviews:[marker,reply])
            quote.spacing = 10
            quote.isAccessibilityElement = true
            quote.accessibilityLabel = L10n.string("accessibility.study_practice.your_answer", table: .accessibility)
            quote.accessibilityValue = query
            lesson.addArrangedSubview(quote)
            lesson.setCustomSpacing(16,after:quote)
        }
        if let feedback = output["feedback"] as? String, !feedback.isEmpty {
            if output["topic"] as? String != query {
                let heading = label(L10n.string("common.study_practice.feedback", table: .common),.headline)
                lesson.addArrangedSubview(heading)
                lesson.setCustomSpacing(5,after:heading)
            }
            let copy = label(feedback,.body)
            lesson.addArrangedSubview(copy)
            lesson.setCustomSpacing(22,after:copy)
        }
        let task = label(question,.title2,bold:true)
        task.accessibilityTraits = .header
        task.accessibilityIdentifier = "study-question"
        lesson.addArrangedSubview(task)
        let tools = UIStackView()
        tools.spacing = 12
        tools.alignment = .center
        tools.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        lesson.addArrangedSubview(tools)
        if let hint = output["hint"] as? String,!hint.isEmpty {
            let clue = label(hint,.callout,color:.researchDetail)
            clue.isHidden = true
            lesson.addArrangedSubview(clue)
            let reveal = tool(L10n.string("common.study_practice.show_a_hint", table: .common),"lightbulb")
            reveal.accessibilityIdentifier = "study-hint"
            reveal.addAction(UIAction { [weak self,weak reveal,weak clue] _ in
                guard let self, let clue else { return }
                let show = clue.isHidden
                reveal?.configuration?.title = show ? L10n.string("common.study_practice.hide_hint", table: .common) : L10n.string("common.study_practice.show_a_hint", table: .common)
                UIView.animate(withDuration:UIAccessibility.isReduceMotionEnabled ? 0 : 0.22,delay:0,options:[.beginFromCurrentState,.allowUserInteraction]) {
                    clue.isHidden = !show
                    self.layoutIfNeeded()
                }
                UIAccessibility.post(notification:.layoutChanged,argument:show ? clue : reveal)
            },for:.touchUpInside)
            tools.addArrangedSubview(reveal)
        }
        let listen = tool(L10n.string("common.study_practice.listen", table: .common),"speaker.wave.2")
        listen.accessibilityLabel = L10n.string("accessibility.study_practice.read_question_aloud", table: .accessibility)
        listen.addAction(UIAction { [weak self] _ in self?.speak(question) },for:.touchUpInside)
        tools.addArrangedSubview(listen)
        speechButton = listen
        if tools.axis == .horizontal { tools.addArrangedSubview(UIView()) }
        if active {
            if composer.superview == nil {addArrangedSubview(composer)}
            attachment.isHidden = true
            prompt.text = L10n.string("common.study_practice.explain_your_answer", table: .common)
            input.accessibilityLabel = L10n.string("accessibility.study_practice.your_answer", table: .accessibility)
            submit.accessibilityLabel = L10n.string("accessibility.study_practice.check_answer", table: .accessibility)
        } else { composer.removeFromSuperview() }
        update()
    }

    func practiceNotes(_ output:Object, updated:String?,in results:UIStackView) {
        if let next = output["nextStep"] as? String,!next.isEmpty {
            // A practice recommendation may give away an unanswered exercise.
            let note = label(next,.body)
            if exercise != nil {
                note.isHidden = true
                let show = L10n.string("common.study_practice.show_next_step", table: .common)
                let hide = L10n.string("common.study_practice.hide_next_step", table: .common)
                let plan = tool(show,"chevron.forward.circle")
                plan.accessibilityIdentifier = "study-next-step"
                plan.addAction(UIAction { [weak note,weak plan] _ in
                    guard let note, let plan else { return }
                    note.isHidden.toggle()
                    plan.configuration?.title = note.isHidden ? show : hide
                    plan.configuration?.image = UIImage(icon:note.isHidden ? "chevron.forward.circle" : "chevron.down.circle")
                    UIAccessibility.post(notification:.layoutChanged,argument:note.isHidden ? plan : note)
                },for:.touchUpInside)
                results.addArrangedSubview(plan)
            } else {
                results.addArrangedSubview(label(L10n.string("common.study_practice.next_step", table: .common),.headline))
            }
            results.addArrangedSubview(note)
        }
        if let days = output["intervalDays"] as? Int {
            var review = days == 1 ? L10n.string("common.study_practice.review_tomorrow", table: .common) : L10n.format("common.study_practice.review_in_days", table: .common, String(describing: days))
            if let updated {
                let parser = ISO8601DateFormatter()
                parser.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
                if let started = parser.date(from:updated) ?? ISO8601DateFormatter().date(from:updated),
                   let due = Calendar.current.date(byAdding:.day,value:days,to:started) {
                    if Calendar.current.isDateInToday(due) {
                        review = L10n.string("common.study_practice.review_today", table: .common)
                    } else if !Calendar.current.isDateInTomorrow(due) {
                        let date = due.formatted(date:.abbreviated,time:.omitted)
                        review = L10n.string("common.study_practice.review_date", table: .common)+date
                    } else {
                        review = L10n.string("common.study_practice.review_tomorrow", table: .common)
                    }
                }
            }
            if let streak = output["streak"] as? Int,streak > 1 {
                review += L10n.format("common.study_practice.streak_of", table: .common, String(describing: streak))
            }
            results.addArrangedSubview(label(review,.subheadline,color:.researchDetail))
        }
    }

    private func tool(_ title:String,_ image:String) -> UIButton {
        var config = UIButton.Configuration.plain().typed
        config.image = UIImage(icon:image)
        config.title = title
        config.imagePadding = 7
        config.contentInsets = .init(top:4,leading:0,bottom:4,trailing:8)
        config.titleLineBreakMode = .byWordWrapping
        let button = UIButton(configuration:config)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
        return button
    }

    private func speak(_ question:String) {
        if speaker.isSpeaking { speaker.stopSpeaking(at:.immediate); return }
        let utterance = AVSpeechUtterance(string:question)
        speech = utterance
        speechButton?.configuration?.image = UIImage(icon:"stop.fill")
        speechButton?.configuration?.title = L10n.string("common.plugin_desk.stop", table: .common)
        speechButton?.accessibilityLabel = L10n.string("accessibility.study_practice.stop", table: .accessibility)
        speaker.speak(utterance)
    }
    private func stopReading(_ id:ObjectIdentifier) {
        guard let speech, ObjectIdentifier(speech) == id else {return}
        self.speech = nil
        speechButton?.configuration?.title = L10n.string("common.study_practice.listen", table: .common)
        speechButton?.configuration?.image = UIImage(icon:"speaker.wave.2")
        speechButton?.accessibilityLabel = L10n.string("accessibility.study_practice.read_question_aloud", table: .accessibility)
    }
    nonisolated func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer,didFinish utterance:AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in self?.stopReading(id) }
    }
    nonisolated func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer,didCancel utterance:AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in self?.stopReading(id) }
    }

    func update() {
        let focus = input.isFirstResponder
        composer.layer.borderColor = (focus ? tintColor : UIColor.separator).withAlphaComponent(focus ? 0.82 : 0.28).cgColor
        composer.layer.borderWidth = focus ? 1.4 : 0.7
        prompt.isHidden = !input.text.isEmpty
        submit.configuration?.title = nil
        let value = input.text.trimmingCharacters(in:.whitespacesAndNewlines)
        // Console limits initial lesson titles by UTF-8 bytes and answers by Java String length.
        let overLimit = exercise == nil ? value.utf8.count > 1800 : value.utf16.count > 2400
        submit.isEnabled = canSubmit && !value.isEmpty && !overLimit && submit.configuration?.showsActivityIndicator != true
        note.textColor = overLimit ? .systemRed : .researchDetail
        if overLimit {
            note.text = exercise == nil ? L10n.string("common.study_practice.shorten_the_topic_or_attach", table: .common) : L10n.string("common.study_practice.shorten_your_answer", table: .common)
        } else {
            note.text = exercise == nil ? importName ?? L10n.string("common.study_practice.pdf_text_or_photo", table: .common) : L10n.string("common.plugin_desk.your_answer", table: .common)
        }
        inputHeight.constant = max(exercise == nil ? 96:74,min(240,4*UIFont.face(forTextStyle:.body).lineHeight + 10))
    }
    func textViewDidChange(_ textView:UITextView) { update() }
    func textViewDidBeginEditing(_ textView:UITextView) {
        update()
        if let scroll = superview?.superview as? UIScrollView {
            scroll.scrollRectToVisible(composer.convert(composer.bounds,to:scroll).insetBy(dx:0,dy:-16),animated:!UIAccessibility.isReduceMotionEnabled)
        }
    }
    func textViewDidEndEditing(_ textView:UITextView) { update() }
}
