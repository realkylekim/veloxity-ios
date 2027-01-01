import UIKit

extension TideTheme {
    static let slab = Pigment("F2F3F6","212123")
    static let recess = Pigment("E4E6EB","2D2D30")
    /// The part of a control that is picked, on top of `recess`.
    static let raised = Pigment("FFFFFF","4A4A4E")
}

/// A settings group that draws its own content. Rows above and below keep their distance.
class SettingsBlock:UITableViewCell {
    let slab = UIView()
    let body = UIStackView()
    init(group:String? = nil,footer:String? = nil) {
        super.init(style:.default,reuseIdentifier:nil)
        backgroundColor = .clear
        selectionStyle = .none
        slab.backgroundColor = TideTheme.slab.color
        slab.layer.cornerCurve = .continuous
        slab.layer.cornerRadius = SettingCell.radius
        body.axis = .vertical
        body.spacing = 14
        slab.install(body)
        let page = UIStackView()
        page.axis = .vertical
        page.spacing = 8
        if let group { page.addArrangedSubview(Self.caption(group,header:true)) }
        page.addArrangedSubview(slab)
        if let footer { page.addArrangedSubview(Self.caption(footer,header:false)) }
        contentView.install(page)
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo:slab.topAnchor,constant:16),
            body.bottomAnchor.constraint(equalTo:slab.bottomAnchor,constant:-16),
            body.leadingAnchor.constraint(equalTo:slab.leadingAnchor,constant:18),
            body.trailingAnchor.constraint(equalTo:slab.trailingAnchor,constant:-18),
            page.topAnchor.constraint(equalTo:contentView.topAnchor),
            page.leadingAnchor.constraint(equalTo:contentView.leadingAnchor,constant:16),
            page.trailingAnchor.constraint(equalTo:contentView.trailingAnchor,constant:-16),
            page.bottomAnchor.constraint(equalTo:contentView.bottomAnchor,constant:-26)
        ])
    }
    required init?(coder:NSCoder) { fatalError() }

    static func text(_ copy:String,_ style:UIFont.TextStyle,_ color:UIColor = TideTheme.ink.color) -> UILabel {
        let label = UILabel()
        label.text = copy
        label.font = .face(forTextStyle:style)
        label.textColor = color
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        return label
    }
    static func caption(_ copy:String,header:Bool) -> UIStackView {
        let label = text(copy,header ? .subheadline : .footnote,TideTheme.secondary.color)
        if header { label.accessibilityTraits.insert(.header) }
        let row = UIStackView(arrangedSubviews:[label])
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = .init(top:0,leading:18,bottom:0,trailing:18)
        return row
    }
}

/// The person and their plan, first on the page.
final class ProfileCell:SettingsBlock {
    init(name:String,detail:String,opens:Bool) {
        super.init()
        let letters = name.split(whereSeparator:\.isWhitespace).prefix(2).compactMap(\.first).map(String.init).joined().localizedUppercase
        let mark = Self.text(letters,.title3,TideTheme.bubbleInk)
        mark.adjustsFontForContentSizeCategory = false
        mark.font = Typeface.heading.font(21,.medium)
        mark.textAlignment = .center
        mark.backgroundColor = TideTheme.bubbleFill
        mark.layer.cornerRadius = 26
        mark.clipsToBounds = true
        let names = UIStackView(arrangedSubviews:[Self.text(name,.title3)])
        if !detail.isEmpty { names.addArrangedSubview(Self.text(detail,.subheadline,TideTheme.secondary.color)) }
        names.axis = .vertical
        names.spacing = 2
        let row = UIStackView(arrangedSubviews:[mark,names])
        row.alignment = .center
        row.spacing = 14
        if opens {
            let next = UIImageView(image:UIImage(icon:"chevron.forward",withConfiguration:UIImage.SymbolConfiguration(pointSize:12,weight:.medium)))
            next.tintColor = TideTheme.secondary.color
            next.setContentHuggingPriority(.required,for:.horizontal)
            row.addArrangedSubview(next)
        }
        body.addArrangedSubview(row)
        NSLayoutConstraint.activate([mark.widthAnchor.constraint(equalToConstant:52),mark.heightAnchor.constraint(equalToConstant:52)])
        isAccessibilityElement = true
        accessibilityLabel = name
        accessibilityValue = detail.isEmpty ? nil : detail
        accessibilityTraits = opens ? .button : .staticText
    }
    required init?(coder:NSCoder) { fatalError() }
    override func setHighlighted(_ highlighted:Bool,animated:Bool) {
        super.setHighlighted(highlighted,animated:animated)
        guard accessibilityTraits.contains(.button) else { return }
        slab.alpha = highlighted ? 0.6 : 1
    }
}

/// Which place answers, and which one takes over. The choice is above; below it the two
/// places stand in the order they are asked, and one that is never asked steps back.
final class ReachCell:SettingsBlock {
    private enum Part { case first, spare, unused }
    private static let choices:[IntelligencePolicy] = [.onDeviceOnly,.automatic,.cloudOnly]
    private let picker:GlassTabs
    private let order = UIStackView()
    private let device:Place, cloud:Place
    private let story = SettingsBlock.text("",.footnote,TideTheme.secondary.color)
    private var chosen:Int?
    private let choose:(IntelligencePolicy) -> Bool
    private let explain:(IntelligencePolicy?) -> String

    /// One place an answer can come from.
    private final class Place:UIStackView {
        private let icon = UIImageView()
        private let name:UILabel
        private let note = SettingsBlock.text("",.subheadline,TideTheme.secondary.color)
        init(_ title:String,symbol:String) {
            name = SettingsBlock.text(title,.body)
            super.init(frame:.zero)
            icon.image = UIImage(icon:symbol,withConfiguration:UIImage.SymbolConfiguration(textStyle:.body,scale:.medium))
            icon.contentMode = .center
            icon.setContentHuggingPriority(.required,for:.horizontal)
            icon.widthAnchor.constraint(equalToConstant:26).isActive = true
            note.textAlignment = .natural
            let words = UIStackView(arrangedSubviews:[name,note])
            words.axis = .vertical
            words.spacing = 1
            addArrangedSubview(icon)
            addArrangedSubview(words)
            alignment = .center
            spacing = 12
            isAccessibilityElement = true
        }
        required init(coder:NSCoder) { fatalError() }
        func show(_ part:Part) {
            note.text = L10n.string(["settings.next.runs.first","settings.next.runs.spare","settings.next.runs.unused"][part == .first ? 0 : part == .spare ? 1 : 2],table:.settings)
            icon.tintColor = part == .first ? TideTheme.controlAccent.color : TideTheme.secondary.color
            name.textColor = part == .unused ? TideTheme.secondary.color : TideTheme.ink.color
            icon.alpha = part == .unused ? 0.55 : 1
            accessibilityLabel = name.text
            accessibilityValue = note.text
        }
    }

    init(_ policy:IntelligencePolicy?,explain:@escaping (IntelligencePolicy?)->String,choose:@escaping (IntelligencePolicy)->Bool) {
        self.choose = choose
        self.explain = explain
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        device = Place(L10n.string("This device",table:.common),symbol:pad ? "ipad" : "iphone")
        cloud = Place(L10n.string("settings.next.runs.cloud",table:.settings),symbol:"cloud")
        chosen = policy.flatMap { Self.choices.firstIndex(of:$0) }
        let titles = [L10n.string("This device",table:.common),L10n.string("Automatic",table:.common),L10n.string("settings.next.runs.cloud",table:.settings)]
        picker = GlassTabs(titles,identifiers:Self.choices.map { "reach-" + $0.rawValue })
        super.init()
        body.addArrangedSubview(Self.text(L10n.string("settings.next.runs",table:.settings),.body))
        if let chosen { picker.select(chosen,animated:false) }
        picker.changed = { [weak self] in self?.pick($0) }
        let line = UIView(); line.install(picker)
        NSLayoutConstraint.activate([picker.topAnchor.constraint(equalTo:line.topAnchor),picker.bottomAnchor.constraint(equalTo:line.bottomAnchor),picker.centerXAnchor.constraint(equalTo:line.centerXAnchor),picker.leadingAnchor.constraint(greaterThanOrEqualTo:line.leadingAnchor)])
        body.addArrangedSubview(line)

        order.axis = .vertical
        order.spacing = 12
        body.addArrangedSubview(order)
        body.addArrangedSubview(story)
        arrange()
    }
    required init?(coder:NSCoder) { fatalError() }

    /// The place that is asked first stands first.
    private func arrange() {
        let policy = chosen.map { Self.choices[$0] }
        let places = policy == .onDeviceOnly ? [device,cloud] : [cloud,device]
        for place in places { order.addArrangedSubview(place) }
        device.show(policy == .onDeviceOnly ? .first : policy == .automatic ? .spare : .unused)
        cloud.show(policy == .automatic || policy == .cloudOnly ? .first : .unused)
        story.text = explain(policy)
    }
    private func pick(_ index:Int) {
        let previous = chosen
        chosen = index
        guard choose(Self.choices[index]) else { chosen = previous; if let previous { picker.select(previous,animated:true) }; return }
        let change = {
            self.arrange()
            self.body.layoutIfNeeded()
        }
        if UIAccessibility.isReduceMotionEnabled { change() }
        else { UIView.animate(withDuration:0.3,delay:0,usingSpringWithDamping:1,initialSpringVelocity:0,options:[.beginFromCurrentState,.allowUserInteraction],animations:change) }
        (superview as? UITableView)?.performBatchUpdates(nil)
    }
}

/// A question and an answer in the type someone is choosing.
final class ReplySampleCell:SettingsBlock {
    private let answer = SettingsBlock.text(L10n.string("settings.next.sample.answer", table:.settings),.body)
    init() {
        super.init()
        let bubble = UIView()
        bubble.backgroundColor = TideTheme.bubbleFill
        bubble.layer.cornerCurve = .continuous
        bubble.layer.cornerRadius = 19
        let question = Self.text(L10n.string("settings.next.sample.question", table:.settings),.body,TideTheme.bubbleInk)
        bubble.install(question)
        let row = UIStackView(arrangedSubviews:[UIView(),bubble])
        body.addArrangedSubview(row)
        body.addArrangedSubview(answer)
        NSLayoutConstraint.activate([
            question.topAnchor.constraint(equalTo:bubble.topAnchor,constant:9),question.bottomAnchor.constraint(equalTo:bubble.bottomAnchor,constant:-9),
            question.leadingAnchor.constraint(equalTo:bubble.leadingAnchor,constant:15),question.trailingAnchor.constraint(equalTo:bubble.trailingAnchor,constant:-15),
            bubble.widthAnchor.constraint(lessThanOrEqualTo:body.widthAnchor,multiplier:0.82)
        ])
        refresh()
    }
    required init?(coder:NSCoder) { fatalError() }
    func refresh() {
        answer.font = .reply()
        (superview as? UITableView)?.performBatchUpdates(nil)
    }
}

/// Side by side choices that show what they do.
final class TileCell:SettingsBlock {
    struct Tile { let id:String, name:String, face:()->UIView }
    private var tiles:[(id:String,control:UIControl,frame:UIView,name:UILabel)] = []
    private var chosen:String
    init(group:String,tiles list:[Tile],selected:String,picked:@escaping(String)->Void) {
        chosen = selected
        super.init(group:group)
        let row = UIStackView()
        row.distribution = .fillEqually
        row.spacing = 12
        for tile in list {
            let control = PressFeedbackButton(type:.custom)
            let frame = UIView()
            frame.isUserInteractionEnabled = false
            frame.layer.cornerCurve = .continuous
            frame.layer.cornerRadius = 16
            let picture = tile.face()
            picture.isUserInteractionEnabled = false
            frame.install(picture)
            picture.layer.cornerCurve = .continuous
            picture.layer.cornerRadius = 12
            picture.clipsToBounds = true
            let name = Self.text(tile.name,.subheadline)
            name.textAlignment = .center
            let column = UIStackView(arrangedSubviews:[frame,name])
            column.axis = .vertical
            column.spacing = 6
            column.isUserInteractionEnabled = false
            control.install(column)
            column.pinEdges(to:control)
            NSLayoutConstraint.activate([
                picture.topAnchor.constraint(equalTo:frame.topAnchor,constant:4),picture.bottomAnchor.constraint(equalTo:frame.bottomAnchor,constant:-4),
                picture.leadingAnchor.constraint(equalTo:frame.leadingAnchor,constant:4),picture.trailingAnchor.constraint(equalTo:frame.trailingAnchor,constant:-4),
                frame.heightAnchor.constraint(equalToConstant:84)
            ])
            control.accessibilityLabel = tile.name
            control.accessibilityIdentifier = "tile-" + tile.id
            control.addAction(UIAction { [weak self] _ in
                guard let self, chosen != tile.id else { return }
                chosen = tile.id
                TouchFeedback.shared.play(.detent)
                paint()
                picked(tile.id)
            },for:.touchUpInside)
            row.addArrangedSubview(control)
            tiles.append((tile.id,control,frame,name))
        }
        body.addArrangedSubview(row)
        paint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self,TideTheme.AccentTrait.self]) { (cell:TileCell,_:UITraitCollection) in cell.paint() }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func didMoveToWindow() { super.didMoveToWindow(); paint() }
    private func paint() {
        for tile in tiles {
            let active = tile.id == chosen
            tile.frame.layer.borderWidth = active ? 2 : 0
            tile.frame.layer.borderColor = TideTheme.controlAccent.color.resolvedColor(with:traitCollection).cgColor
            tile.name.textColor = active ? TideTheme.ink.color : TideTheme.secondary.color
            tile.control.accessibilityTraits = active ? [.button,.selected] : .button
        }
    }

    /// A small conversation on the paper it would be read on.
    static func page(dark:Bool) -> UIView {
        let page = UIView()
        page.overrideUserInterfaceStyle = dark ? .dark : .light
        page.backgroundColor = TideTheme.paper.color
        let mine = UIView(), first = UIView(), second = UIView()
        mine.backgroundColor = TideTheme.controlAccent.color
        for (view,width,height,top,trailing) in [(mine,CGFloat(0.42),CGFloat(13),CGFloat(14),true),(first,0.66,5,40,false),(second,0.46,5,51,false)] {
            if view !== mine { view.backgroundColor = TideTheme.tertiary.color }
            view.layer.cornerRadius = height/2
            page.install(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo:page.topAnchor,constant:top),view.heightAnchor.constraint(equalToConstant:height),
                view.widthAnchor.constraint(equalTo:page.widthAnchor,multiplier:width),
                trailing ? view.trailingAnchor.constraint(equalTo:page.trailingAnchor,constant:-10) : view.leadingAnchor.constraint(equalTo:page.leadingAnchor,constant:10)
            ])
        }
        return page
    }
    static func both() -> UIView {
        let row = UIStackView(arrangedSubviews:[page(dark:false),page(dark:true)])
        row.distribution = .fillEqually
        return row
    }
    static func letters(_ face:ReplyType.Face) -> UIView {
        let label = UILabel()
        label.text = "Aa"
        label.textAlignment = .center
        label.font = (face == .serif ? Typeface.reply : .interface).font(30)
        label.textColor = TideTheme.ink.color
        label.backgroundColor = TideTheme.recess.color
        return label
    }
}

/// Every accent at once, so choosing one is a single tap.
final class AccentCell:SettingsBlock {
    private var dots:[(TideTheme.AccentChoice,UIButton)] = []
    init(picked:@escaping()->Void) {
        super.init(group:L10n.string("Accent color", table:.common))
        body.spacing = 6
        let choices = TideTheme.AccentChoice.allCases
        for start in stride(from:0,to:choices.count,by:6) {
            let row = UIStackView()
            row.distribution = .fillEqually
            for index in start..<start+6 {
                guard choices.indices.contains(index) else { row.addArrangedSubview(UIView()); continue }
                let choice = choices[index]
                let button = PressFeedbackButton(type:.custom)
                button.accessibilityLabel = choice.name
                button.heightAnchor.constraint(equalToConstant:46).isActive = true
                button.addAction(UIAction { [weak self] _ in
                    guard choice != TideTheme.accentChoice else { return }
                    TideTheme.setAccent(choice)
                    TouchFeedback.shared.play(.detent)
                    self?.paint()
                    picked()
                },for:.touchUpInside)
                row.addArrangedSubview(button)
                dots.append((choice,button))
            }
            body.addArrangedSubview(row)
        }
        paint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell:AccentCell,_:UITraitCollection) in cell.paint() }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func didMoveToWindow() { super.didMoveToWindow(); paint() }
    private func paint() {
        for (choice,button) in dots {
            let active = choice == TideTheme.accentChoice
            let color = choice == .white ? TideTheme.ink.color : choice.pigment.color
            let fill = color.resolvedColor(with:traitCollection)
            button.accessibilityTraits = active ? [.button,.selected] : .button
            button.setImage(UIGraphicsImageRenderer(size:CGSize(width:42,height:42)).image { context in
                let c = context.cgContext
                c.setFillColor(fill.cgColor)
                c.fillEllipse(in:CGRect(x:6,y:6,width:30,height:30))
                guard active else { return }
                c.setStrokeColor(fill.cgColor)
                c.setLineWidth(2)
                c.strokeEllipse(in:CGRect(x:2,y:2,width:38,height:38))
            },for:.normal)
        }
    }
}

/// Five sizes between a small A and a large one.
final class ReplySizeCell:SettingsBlock {
    private let slider = UISlider()
    init(changed:@escaping()->Void) {
        super.init(group:L10n.string("settings.next.size", table:.settings),footer:L10n.string("settings.next.size.footer", table:.settings))
        let small = Self.text("A",.footnote), large = Self.text("A",.title1)
        for mark in [small,large] {
            mark.font = Typeface.reply.font(mark === small ? 14 : 25)
            mark.isAccessibilityElement = false
            mark.setContentHuggingPriority(.required,for:.horizontal)
        }
        slider.minimumValue = Float(ReplyType.steps.lowerBound)
        slider.maximumValue = Float(ReplyType.steps.upperBound)
        slider.value = Float(ReplyType.step)
        slider.minimumTrackTintColor = TideTheme.controlAccent.color
        slider.accessibilityLabel = L10n.string("settings.next.size", table:.settings)
        slider.accessibilityIdentifier = "reply-size"
        slider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let step = Int(slider.value.rounded())
            if !slider.isTracking { slider.setValue(Float(step),animated:!UIAccessibility.isReduceMotionEnabled) }
            guard step != ReplyType.step else { return }
            ReplyType.step = step
            TouchFeedback.shared.play(.detent)
            changed()
        },for:.valueChanged)
        slider.addAction(UIAction { [weak self] _ in self?.slider.setValue(Float(ReplyType.step),animated:true) },for:[.touchUpInside,.touchUpOutside])
        let row = UIStackView(arrangedSubviews:[small,slider,large])
        row.alignment = .center
        row.spacing = 14
        body.addArrangedSubview(row)
    }
    required init?(coder:NSCoder) { fatalError() }
}
