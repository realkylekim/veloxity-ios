import UIKit

/// One thing that can be done or chosen.
struct HelmItem {
    var title:String, icon:String?, on = false, closes = true
    let act:()->Void
}
/// A part of the panel. There is only ever one level: what does not fit the computer or the moment is left out.
enum HelmPart {
    /// One of a few, with a line that says what the chosen one does.
    case pick(String,[HelmItem],note:String)
    case tiles([HelmItem])
    /// What is on or off.
    case switches([HelmItem])
    /// Things there may be many of, such as windows.
    case chips(String,[HelmItem])
}

/// Everything else a computer can do, in one panel that grows out of the control.
final class HelmPanel:UIView,UIScrollViewDelegate {
    var closed:(()->Void)?, grew:(()->Void)?
    private let scroll = UIScrollView(), stack = UIStackView(), fade = CAGradientLayer()
    private static let side:CGFloat = 14

    init() {
        super.init(frame:.zero)
        clipsToBounds = true
        scroll.showsVerticalScrollIndicator = false; scroll.alwaysBounceVertical = false; scroll.delegate = self
        stack.axis = .vertical; stack.spacing = 16
        addSubview(scroll); scroll.addSubview(stack)
        accessibilityViewIsModal = true
    }
    required init?(coder:NSCoder) { fatalError() }
    override func accessibilityPerformEscape() -> Bool { closed?(); return true }
    func top() { scroll.contentOffset = .zero }
    func height(_ width:CGFloat) -> CGFloat { tall(width) + Self.side * 2 }
    private func tall(_ width:CGFloat) -> CGFloat { stack.systemLayoutSizeFitting(CGSize(width:max(100,width - Self.side * 2),height:0),withHorizontalFittingPriority:.required,verticalFittingPriority:.fittingSizeLevel).height }
    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        let high = tall(bounds.width)
        stack.frame = CGRect(x:Self.side,y:Self.side,width:bounds.width - Self.side * 2,height:high)
        scroll.contentSize = CGSize(width:bounds.width,height:high + Self.side * 2)
        seam()
    }
    /// Where it goes on it fades out instead of being cut.
    private func seam() {
        let more = scroll.contentSize.height > bounds.height + 1
        layer.mask = more ? fade : nil
        guard more else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let part = min(0.2,30 / max(1,bounds.height)), up = scroll.contentOffset.y > 4 ? part : 0, low = scroll.contentOffset.y < scroll.contentSize.height - bounds.height - 4 ? part : 0
        fade.frame = bounds; fade.colors = [UIColor.clear.cgColor,UIColor.black.cgColor,UIColor.black.cgColor,UIColor.clear.cgColor]; fade.locations = [0,NSNumber(value:Double(up)),NSNumber(value:Double(1 - low)),1]
        CATransaction.commit()
    }
    func scrollViewDidScroll(_ scroll:UIScrollView) { seam() }

    /// How the hands work is on top, then what can be done, then how everything is set: one line each, with what it is set to.
    func fill(_ parts:[HelmPart]) {
        for view in stack.arrangedSubviews { view.removeFromSuperview() }
        var tops:[UIView] = [], tools:[HelmItem] = [], lines:[UIView] = []
        for part in parts {
            switch part {
            case .pick(let title,let items,let note) where !items.isEmpty: title.isEmpty ? tops.append(pick(title,items,note)) : lines.append(HelmLine(title,items,note) { [weak self] in self?.closed?() })
            case .tiles(let items): tools += items
            case .chips(let title,let items) where !items.isEmpty: lines.append(HelmLine(title,items,"") { [weak self] in self?.closed?() })
            case .switches(let items): lines += items.map { item in HelmLine(switch:item) }
            default: break
            }
        }
        for view in tops { stack.addArrangedSubview(view) }
        if !tools.isEmpty { stack.addArrangedSubview(tiles(tools)) }
        if !lines.isEmpty {
            let list = column([],0)
            for (at,line) in lines.enumerated() {
                if at > 0 { let hair = UIView(); hair.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.08); hair.heightAnchor.constraint(equalToConstant:1).isActive = true; list.addArrangedSubview(hair) }
                list.addArrangedSubview(line)
            }
            stack.addArrangedSubview(list)
        }
        setNeedsLayout()
    }
    private func tap(_ button:UIButton,_ item:HelmItem) {
        button.addAction(UIAction { [weak self] _ in
            TouchFeedback.shared.play(.detent)
            if item.closes { self?.closed?() }
            item.act()
        },for:.touchUpInside)
        if item.on { button.accessibilityTraits.insert(.selected) }
    }
    private func words(_ text:String,_ style:UIFont.TextStyle,_ color:UIColor) -> UILabel {
        let label = UILabel()
        label.text = text; label.font = .face(forTextStyle:style); label.textColor = color; label.numberOfLines = 0; label.adjustsFontForContentSizeCategory = true; label.maximumContentSizeCategory = .accessibilityMedium
        return label
    }
    private func column(_ views:[UIView],_ space:CGFloat = 8) -> UIStackView { let one = UIStackView(arrangedSubviews:views); one.axis = .vertical; one.spacing = space; return one }

    private func pick(_ title:String,_ items:[HelmItem],_ note:String) -> UIView {
        let track = UIStackView(); track.distribution = .fillEqually; track.spacing = 2
        track.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.07); track.layer.cornerRadius = 16; track.layer.cornerCurve = .continuous
        track.isLayoutMarginsRelativeArrangement = true; track.layoutMargins = UIEdgeInsets(top:3,left:3,bottom:3,right:3)
        for item in items {
            let button = PressFeedbackButton(type:.custom), face = UIStackView()
            face.axis = .vertical; face.alignment = .center; face.spacing = 3; face.isUserInteractionEnabled = false
            let ink = item.on ? TideTheme.ink.color : TideTheme.secondary.color
            if let icon = item.icon { let view = UIImageView(image:glyph(icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.medium))); view.tintColor = ink; view.contentMode = .scaleAspectFit; view.heightAnchor.constraint(equalToConstant:22).isActive = true; face.addArrangedSubview(view) }
            let label = words(item.title,.footnote,ink); label.numberOfLines = 1; label.adjustsFontSizeToFitWidth = true; label.minimumScaleFactor = 0.75
            face.addArrangedSubview(label)
            button.addSubview(face); face.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([face.centerXAnchor.constraint(equalTo:button.centerXAnchor),face.centerYAnchor.constraint(equalTo:button.centerYAnchor),face.widthAnchor.constraint(lessThanOrEqualTo:button.widthAnchor,constant:-8),button.heightAnchor.constraint(equalToConstant:item.icon == nil ? 40 : 56)])
            button.layer.cornerRadius = 13; button.layer.cornerCurve = .continuous
            button.backgroundColor = item.on ? TideTheme.ink.color.withAlphaComponent(0.13) : .clear
            button.accessibilityLabel = item.title; button.isAccessibilityElement = true
            tap(button,item)
            track.addArrangedSubview(button)
        }
        var views:[UIView] = [track]
        if !title.isEmpty { views.insert(words(title,.footnote,TideTheme.secondary.color),at:0) }
        if !note.isEmpty { views.append(words(note,.footnote,TideTheme.secondary.color)) }
        return column(views)
    }
    /// Two beside each other with their names, and an odd last one has the whole line. So no row is ever half empty.
    private func tiles(_ items:[HelmItem]) -> UIView {
        let across = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 1 : 2, all = column([],8)
        for start in stride(from:0,to:items.count,by:across) {
            let line = UIStackView(); line.distribution = .fillEqually; line.spacing = 8
            for item in items[start..<min(items.count,start + across)] {
                let button = PressFeedbackButton(type:.custom), icon = UIImageView(image:item.icon.flatMap { glyph($0,withConfiguration:UIImage.SymbolConfiguration(pointSize:18,weight:.medium)) }), label = words(item.title,.subheadline,TideTheme.ink.color)
                label.numberOfLines = 2; label.adjustsFontSizeToFitWidth = true; label.minimumScaleFactor = 0.8
                icon.tintColor = TideTheme.ink.color; icon.contentMode = .center
                button.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.07); button.layer.cornerRadius = 15; button.layer.cornerCurve = .continuous
                for view in [icon,label] as [UIView] { view.isUserInteractionEnabled = false; view.translatesAutoresizingMaskIntoConstraints = false; button.addSubview(view) }
                NSLayoutConstraint.activate([button.heightAnchor.constraint(greaterThanOrEqualToConstant:50),icon.leadingAnchor.constraint(equalTo:button.leadingAnchor,constant:12),icon.widthAnchor.constraint(equalToConstant:24),icon.centerYAnchor.constraint(equalTo:button.centerYAnchor),
                    label.leadingAnchor.constraint(equalTo:icon.trailingAnchor,constant:9),label.trailingAnchor.constraint(equalTo:button.trailingAnchor,constant:-8),label.centerYAnchor.constraint(equalTo:button.centerYAnchor),label.topAnchor.constraint(greaterThanOrEqualTo:button.topAnchor,constant:6)])
                button.accessibilityLabel = item.title; button.isAccessibilityElement = true
                tap(button,item)
                line.addArrangedSubview(button)
            }
            all.addArrangedSubview(line)
        }
        return all
    }
}

/// One setting: its name, what it is now, and everything it could be behind a touch.
final class HelmLine:PressFeedbackButton {
    private let name = UILabel(), value = UILabel(), mark = UIImageView()
    init(_ title:String,_ items:[HelmItem],_ note:String,_ close:@escaping ()->Void) {
        super.init(frame:.zero)
        let now = items.first(where:\.on)
        dress(title,now?.title ?? "\(items.count)")
        mark.image = glyph("chevron.up.chevron.down",withConfiguration:UIImage.SymbolConfiguration(pointSize:12,weight:.medium)); mark.tintColor = TideTheme.secondary.color
        addAction(UIAction { [weak self] _ in
            guard let self else { return }
            TouchFeedback.shared.play(.detent)
            KitMenu.open(self,value.convert(value.bounds,to:self).union(mark.frame)) {
                KitPage(groups:[items.map { item in KitItem(title:item.title,icon:item.icon,mark:item.on ? .chosen : .none) { if item.closes { close() }; item.act() } }],hint:note.isEmpty ? nil : note)
            }
        },for:.touchUpInside)
    }
    init(switch item:HelmItem) {
        super.init(frame:.zero)
        dress(item.title,"")
        let pill = KitSwitch(item.on); pill.isUserInteractionEnabled = false; pill.translatesAutoresizingMaskIntoConstraints = false; addSubview(pill)
        NSLayoutConstraint.activate([pill.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-2),pill.centerYAnchor.constraint(equalTo:centerYAnchor),pill.widthAnchor.constraint(equalToConstant:44),pill.heightAnchor.constraint(equalToConstant:26)])
        accessibilityValue = ComputerAgent.say(item.on ? "On" : "Off"); mark.isHidden = true
        addAction(UIAction { _ in TouchFeedback.shared.play(.traitSnap); item.act() },for:.touchUpInside)
    }
    required init?(coder:NSCoder) { fatalError() }
    private func dress(_ title:String,_ now:String) {
        for (label,text,ink) in [(name,title,TideTheme.ink.color),(value,now,TideTheme.secondary.color)] {
            label.text = text; label.textColor = ink; label.font = .face(forTextStyle:.subheadline); label.adjustsFontForContentSizeCategory = true; label.maximumContentSizeCategory = .accessibilityMedium; label.lineBreakMode = .byTruncatingTail
        }
        for view in [name,value,mark] as [UIView] { view.isUserInteractionEnabled = false; view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        name.setContentCompressionResistancePriority(.required,for:.horizontal); value.setContentHuggingPriority(.required,for:.horizontal)
        NSLayoutConstraint.activate([heightAnchor.constraint(greaterThanOrEqualToConstant:46),name.leadingAnchor.constraint(equalTo:leadingAnchor,constant:2),name.centerYAnchor.constraint(equalTo:centerYAnchor),name.topAnchor.constraint(greaterThanOrEqualTo:topAnchor,constant:8),
            mark.trailingAnchor.constraint(equalTo:trailingAnchor,constant:-2),mark.centerYAnchor.constraint(equalTo:centerYAnchor),mark.widthAnchor.constraint(equalToConstant:16),
            value.trailingAnchor.constraint(equalTo:mark.leadingAnchor,constant:-6),value.centerYAnchor.constraint(equalTo:centerYAnchor),value.leadingAnchor.constraint(greaterThanOrEqualTo:name.trailingAnchor,constant:14)])
        isAccessibilityElement = true; accessibilityLabel = title; accessibilityValue = now
    }
}

/// The switch of our own, as a picture: whoever holds it is what is pressed.
final class KitSwitch:UIView {
    private let on:Bool, knob = UIView()
    init(_ on:Bool) {
        self.on = on; super.init(frame:.zero)
        backgroundColor = on ? TideTheme.controlAccent.color : TideTheme.ink.color.withAlphaComponent(0.18); layer.cornerRadius = 13
        knob.backgroundColor = .white; addSubview(knob)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        let side = bounds.height - 6, right = on != (effectiveUserInterfaceLayoutDirection == .rightToLeft)
        knob.frame = CGRect(x:right ? bounds.width - side - 3 : 3,y:3,width:side,height:side); knob.layer.cornerRadius = side / 2
    }
}

/// A line to the Dot, written or spoken, without leaving the computer.
final class HelmTell:UIView,UITextViewDelegate {
    var sent:((String) async -> Bool)?, closed:(()->Void)?, grew:(()->Void)?, active:((Bool)->Void)?
    private let text = UITextView(), hint = UILabel(), leave = ComputerHelm.icon("xmark"), go = PressFeedbackButton(type:.custom), wave = VoiceWave()
    private lazy var speech:VoiceDraft = {
        let speech = VoiceDraft()
        speech.onText = { [weak self] words in guard let self else { return }; text.text = before.isEmpty ? words : before + " " + words; changed() }
        speech.onState = { [weak self] on in self?.wave.isHidden = !on; self?.changed() }
        speech.onLevel = { [weak self] level in self?.wave.hear(level) }
        speech.onError = { [weak self] words in self?.hint.text = words; self?.changed() }
        return speech
    }()
    private var before = "", sending = false

    init() {
        super.init(frame:.zero)
        text.delegate = self; text.backgroundColor = .clear; text.font = .face(forTextStyle:.body); text.textColor = TideTheme.ink.color; text.tintColor = TideTheme.controlAccent.color
        text.textContainerInset = UIEdgeInsets(top:8,left:0,bottom:8,right:0); text.returnKeyType = .send; text.showsVerticalScrollIndicator = false; text.adjustsFontForContentSizeCategory = true; text.maximumContentSizeCategory = .accessibilityMedium
        text.accessibilityIdentifier = "helm.text"
        hint.font = text.font; hint.textColor = TideTheme.secondary.color; hint.adjustsFontSizeToFitWidth = true; hint.minimumScaleFactor = 0.8
        leave.accessibilityLabel = L10n.string("Close",table:.common); leave.addAction(UIAction { [weak self] _ in TouchFeedback.shared.play(.detent); self?.closed?() },for:.touchUpInside)
        go.layer.cornerRadius = 21; go.accessibilityIdentifier = "helm.send"
        go.addAction(UIAction { [weak self] _ in self?.press() },for:.touchUpInside)
        wave.isHidden = true; wave.isUserInteractionEnabled = false
        for view in [text,hint,wave,leave,go] as [UIView] { addSubview(view) }
        changed()
    }
    required init?(coder:NSCoder) { fatalError() }
    func begin() { hint.text = ComputerAgent.say("What should the Dot do?"); text.accessibilityLabel = hint.text; changed(); active?(true); text.becomeFirstResponder() }
    func end() { if speechOn { speech.stop() }; text.resignFirstResponder(); active?(false) }
    private var empty:Bool { text.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    private func changed() {
        hint.isHidden = !text.text.isEmpty
        let listens = speechOn, icon = empty ? (listens ? "stop.fill" : "mic") : "arrow.up"
        go.setImage(glyph(icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:18,weight:.semibold)),for:.normal)
        go.accessibilityLabel = empty ? ComputerAgent.say(listens ? "Stop listening" : "Speak") : ComputerAgent.say("Send")
        go.backgroundColor = empty ? TideTheme.ink.color.withAlphaComponent(0.08) : TideTheme.controlAccent.color
        go.tintColor = empty ? TideTheme.ink.color : TideTheme.onAccent
        go.alpha = sending ? 0.4 : 1; go.isUserInteractionEnabled = !sending
        grew?()
    }
    private var made = false
    private var speechOn:Bool { made && speech.active }
    private func press() {
        if empty {
            made = true
            if speech.active { TouchFeedback.shared.play(.voiceStop); speech.stop() } else { before = ""; TouchFeedback.shared.play(.voiceListen); Task { await speech.start(); changed() } }
            return
        }
        send()
    }
    private func send() {
        guard !empty, !sending else { return }
        if speechOn { speech.stop() }
        let words = text.text.trimmingCharacters(in:.whitespacesAndNewlines)
        sending = true; TouchFeedback.shared.play(.send); changed()
        Task {
            let done = await sent?(words) ?? false
            sending = false
            if done { text.text = "" } else { hint.text = ComputerAgent.say("There is no conversation open to send it to.") }
            changed()
        }
    }
    func textViewDidChange(_ view:UITextView) { changed() }
    func textView(_ view:UITextView,shouldChangeTextIn range:NSRange,replacementText new:String) -> Bool { if new == "\n" { send(); return false }; return true }
    func height(_ width:CGFloat) -> CGFloat { min(140,max(ComputerHelm.thick,text.sizeThatFits(CGSize(width:max(40,width - 108),height:400)).height + 14)) }
    override func layoutSubviews() {
        super.layoutSubviews()
        let right = effectiveUserInterfaceLayoutDirection == .rightToLeft, wide = bounds.width, low = bounds.height - 6 - 42
        leave.frame = CGRect(x:right ? wide - 48 : 4,y:low - 1,width:44,height:44)
        go.frame = CGRect(x:right ? 6 : wide - 48,y:low,width:42,height:42)
        let room = CGRect(x:54,y:7,width:max(0,wide - 108),height:bounds.height - 14)
        text.frame = room; hint.frame = CGRect(x:room.minX + 5,y:bounds.height - ComputerHelm.thick,width:room.width - 10,height:ComputerHelm.thick)
        wave.frame = CGRect(x:room.minX,y:bounds.height - 9,width:room.width,height:6)
    }
}

/// How loud it hears, as one quiet line under the words.
final class VoiceWave:UIView {
    private let bar = UIView()
    init() { super.init(frame:.zero); bar.backgroundColor = TideTheme.controlAccent.color; bar.layer.cornerRadius = 1.5; addSubview(bar) }
    required init?(coder:NSCoder) { fatalError() }
    private var level:CGFloat = 0
    func hear(_ next:CGFloat) { level = max(next,level * 0.82); setNeedsLayout() }
    override func layoutSubviews() { super.layoutSubviews(); let wide = max(8,bounds.width * min(1,level)); bar.frame = CGRect(x:bounds.midX - wide / 2,y:1,width:wide,height:3) }
}
