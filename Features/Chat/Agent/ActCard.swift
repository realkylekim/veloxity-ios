import UIKit

/// What was really done for an answer, right under it. A date is a leaf from a calendar, so it can be checked at a glance.
final class ActCard:UIView {
    private let act:TurnAct
    private let undone:(TurnAct)->Void
    private let words_ = UIStackView()
    private let stack = UIStackView()
    // The buttons sit 6 points in, so their corners are 6 less.
    private let corner:CGFloat = 24, inset:CGFloat = 6

    init(_ act:TurnAct,undone:@escaping (TurnAct)->Void) {
        self.act = act
        self.undone = undone
        super.init(frame:.zero)
        backgroundColor = TideTheme.floating.color
        layer.cornerCurve = .continuous
        layer.cornerRadius = corner
        accessibilityIdentifier = "act-card"
        build()
    }
    required init?(coder:NSCoder) { fatalError() }

    private var faded:Bool { act.state != .done }
    private func build() {
        let title = UILabel()
        title.text = switch act.state {
        case .done: act.title
        case .undone: words("Undone")
        case .declined: words("Not done")
        case .failed: words("It did not work")
        }
        title.font = .face(forTextStyle:.footnote)
        title.textColor = TideTheme.secondary.color
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        words_.axis = .vertical
        words_.spacing = 2
        words_.addArrangedSubview(title)
        for line in act.lines.prefix(6) {
            words_.addArrangedSubview(label(line.text,.body,TideTheme.ink.color,struck:faded))
            if !line.detail.isEmpty { words_.addArrangedSubview(label(line.detail,.subheadline,TideTheme.reply.color,struck:false)) }
        }
        if act.lines.count > 6 { words_.addArrangedSubview(label(L10n.format("and %lld more",table:.personal,act.lines.count - 6),.subheadline,TideTheme.secondary.color,struck:false)) }
        let lead = act.day.map { DayLeaf($0) as UIView } ?? tile()
        lead.alpha = faded ? 0.45 : 1
        let top = UIStackView(arrangedSubviews:[lead,words_])
        top.spacing = 14
        top.alignment = act.lines.count > 2 ? .top : .center
        top.isLayoutMarginsRelativeArrangement = true
        top.directionalLayoutMargins = .init(top:8,leading:8,bottom:8,trailing:12)
        top.isAccessibilityElement = true
        top.accessibilityLabel = ([title.text ?? ""] + act.lines.flatMap { [$0.text,$0.detail] }).filter { !$0.isEmpty }.joined(separator:", ")
        stack.axis = .vertical
        stack.spacing = 2
        stack.addArrangedSubview(top)
        var actions:[UIView] = []
        if act.state == .done, let link = act.link.flatMap(URL.init(string:)) {
            actions.append(button(act.source == "calendar" ? words("Open in Calendar") : act.source == "reminders" ? words("Open in Reminders") : words("Open")) { [weak self,act] _ in if let file = ComputerFileLink.open(act.link ?? "") { FileSheet.show(file,from:self) } else { UIApplication.shared.open(link) } })
        }
        if act.state == .done, act.undo != nil {
            actions.append(button(words("Undo")) { [weak self] button in
                guard let self else { return }
                button.isEnabled = false
                Task {
                    if await PersonalUndo.run(self.act) {
                        TouchFeedback.shared.play(.success)
                        var now = self.act
                        now.state = .undone
                        now.undo = nil
                        self.undone(now)
                    } else {
                        TouchFeedback.shared.play(.warning)
                        button.setTitle(words("Could not undo"),for:.normal)
                    }
                }
            })
        }
        if !actions.isEmpty {
            let row = UIStackView(arrangedSubviews:actions)
            row.spacing = inset
            row.distribution = .fillEqually
            stack.addArrangedSubview(row)
        }
        install(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo:topAnchor,constant:inset),stack.bottomAnchor.constraint(equalTo:bottomAnchor,constant:-inset),
            stack.leadingAnchor.constraint(equalTo:leadingAnchor,constant:inset),stack.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-inset)
        ])
    }
    private func label(_ text:String,_ style:UIFont.TextStyle,_ color:UIColor,struck:Bool) -> UILabel {
        let label = UILabel()
        label.font = .face(forTextStyle:style)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textColor = struck ? TideTheme.secondary.color : color
        label.attributedText = NSAttributedString(string:text,attributes:struck ? [.strikethroughStyle:NSUnderlineStyle.single.rawValue] : [:])
        return label
    }
    private func tile() -> UIView {
        let tile = UIView(), mark = UIImageView(image:glyph(act.icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.regular)))
        tile.backgroundColor = TideTheme.button.color
        tile.layer.cornerCurve = .continuous
        tile.layer.cornerRadius = corner - inset - 4
        mark.tintColor = TideTheme.ink.color
        mark.contentMode = .scaleAspectFit
        tile.install(mark)
        NSLayoutConstraint.activate([tile.widthAnchor.constraint(equalToConstant:44),tile.heightAnchor.constraint(equalToConstant:44),
                                     mark.widthAnchor.constraint(equalToConstant:22),mark.heightAnchor.constraint(equalToConstant:22),
                                     mark.centerXAnchor.constraint(equalTo:tile.centerXAnchor),mark.centerYAnchor.constraint(equalTo:tile.centerYAnchor)])
        return tile
    }
    private func button(_ title:String,_ act:@escaping (UIButton)->Void) -> UIButton {
        let button = PressFeedbackButton(type:.custom)
        button.setTitle(title,for:.normal)
        button.setTitleColor(TideTheme.ink.color,for:.normal)
        button.setTitleColor(TideTheme.secondary.color,for:.disabled)
        button.titleLabel?.font = .face(forTextStyle:.subheadline)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.8
        button.backgroundColor = TideTheme.button.color
        button.layer.cornerCurve = .continuous
        button.layer.cornerRadius = corner - inset
        button.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
        button.addAction(UIAction { [weak button] _ in if let button { act(button) } },for:.touchUpInside)
        return button
    }
}

/// The weekday over the day of the month.
private final class DayLeaf:UIView {
    init(_ day:Date) {
        super.init(frame:.zero)
        let week = UILabel(), number = UILabel()
        week.text = Self.part(day,"EEE")
        week.font = .face(ofSize:11,weight:.semibold)
        week.textColor = TideTheme.controlAccent.color
        number.text = Self.part(day,"d")
        number.font = TideTheme.serif(24,.regular,.title2)
        number.textColor = TideTheme.ink.color
        let stack = UIStackView(arrangedSubviews:[week,number])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = -2
        backgroundColor = TideTheme.button.color
        layer.cornerCurve = .continuous
        layer.cornerRadius = 14
        install(stack)
        NSLayoutConstraint.activate([widthAnchor.constraint(equalToConstant:52),heightAnchor.constraint(equalToConstant:56),
                                     stack.centerXAnchor.constraint(equalTo:centerXAnchor),stack.centerYAnchor.constraint(equalTo:centerYAnchor)])
    }
    required init?(coder:NSCoder) { fatalError() }
    private static func part(_ day:Date,_ pattern:String) -> String {
        let form = DateFormatter()
        form.locale = Locale(identifier:Bundle.main.preferredLocalizations.first ?? "en")
        form.dateFormat = pattern
        return form.string(from:day)
    }
}
