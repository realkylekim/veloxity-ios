import SwiftUI
import UIKit

/// What the assistant wrote, where the keys were. Versions lie side by side, words in them can be chosen and changed, and
/// nothing reaches the text field before a tap.
final class AnswerPage:UIView,UIScrollViewDelegate,UITextViewDelegate {
    var onUse:((String,Bool)->Void)?, onAgain:(()->Void)?, onAnswer:((Bool)->Void)?, onPart:(()->Void)?, onLeave:(()->URL?)?
    /// Follows a finger that pulls the page away. True when it is let go for good.
    var onPull:((CGFloat,CGFloat,Bool)->Void)?
    private let pages = UIScrollView(), note = UILabel(), dots = PageDots()
    private let again:UIButton, insert = WordButton(strong:false), replace = WordButton(strong:true)
    private let head = UILabel(), body = UILabel(), yes = WordButton(strong:true), no = WordButton(strong:false)
    private let state = ShineLabel()
    private var texts:[UITextView] = []
    private var link:UIView?
    private(set) var answer = KeyboardAnswer()
    private var at = 0
    private var phase = WritingDesk.Phase.idle
    private var streamed = ""

    override init(frame:CGRect) {
        weak var me:AnswerPage?
        again = .worded("Try again",id:"answer.again") { me?.onAgain?() }
        super.init(frame:frame)
        me = self
        clipsToBounds = true
        pages.isPagingEnabled = true
        pages.showsHorizontalScrollIndicator = false
        pages.delegate = self
        note.font = .systemFont(ofSize:13.5); note.textColor = KeyInk.quiet; note.numberOfLines = 2
        note.accessibilityIdentifier = "answer.note"
        head.font = .systemFont(ofSize:18,weight:.semibold); head.textColor = KeyInk.text; head.numberOfLines = 2
        head.accessibilityTraits = .header
        body.font = .systemFont(ofSize:16); body.textColor = KeyInk.text; body.numberOfLines = 0
        for (button,name,id) in [(insert,"Insert","insert"),(replace,"Replace","replace"),(no,"Not now","no"),(yes,"Remember","yes")] { button.title = KeyWords.say(name); button.accessibilityIdentifier = "answer." + id }
        insert.act = { [weak self] in self?.use(false) }
        replace.act = { [weak self] in self?.use(true) }
        yes.act = { [weak self] in self?.onAnswer?(true) }
        no.act = { [weak self] in self?.onAnswer?(false) }
        dots.onPick = { [weak self] index in guard let self else { return }; pages.setContentOffset(CGPoint(x:CGFloat(index) * pages.bounds.width,y:0),animated:!KeyMotion.still) }
        for view in [pages,note,dots,again,insert,replace,head,body,yes,no,state] as [UIView] { addSubview(view) }
        let pan = UIPanGestureRecognizer(target:self,action:#selector(pulled))
        pan.delegate = self
        addGestureRecognizer(pan)
    }
    required init?(coder:NSCoder) { fatalError() }

    /// The words chosen in the draft on screen, if there are any.
    var part:String { guard texts.indices.contains(at), let range = texts[at].selectedTextRange else { return "" }; return texts[at].text(in:range) ?? "" }
    var draft:String { answer.drafts.indices.contains(at) ? answer.drafts[at] : "" }
    private func use(_ replacing:Bool) { guard !draft.isEmpty else { return }; onUse?(draft,replacing) }

    func show(_ next:WritingDesk.Phase,doing:String?,canReplace:Bool,tidy:Bool) {
        let before = phase
        phase = next
        link?.removeFromSuperview(); link = nil
        var asking = false, message:String? = nil
        switch next {
        case .idle: return
        case .running(let text):
            message = text.isEmpty ? (doing ?? KeyWords.say("Thinking")) : nil
            answer = KeyboardAnswer(drafts:text.isEmpty ? [] : [text])
            if text.isEmpty { streamed = ""; fill([]) } else { stream(text) }
        case .done(let found):
            answer = found
            // The text that was being written becomes the finished text in place.
            if case .running(let text) = before, !text.isEmpty, found.drafts.count == 1, texts.count == 1 { texts[0].attributedText = Self.dressed(found.drafts[0]) }
            else { fill(found.drafts,arrives:true) }
            UIAccessibility.post(notification:.announcement,argument:found.drafts.first)
        case .asking(let preview):
            asking = true
            head.text = preview.title
            let words = NSMutableAttributedString()
            for line in preview.lines { words.append(NSAttributedString(string:(words.length > 0 ? "\n" : "") + line.text,attributes:[.foregroundColor:KeyInk.text,.font:UIFont.systemFont(ofSize:16)])) }
            if !preview.caution.isEmpty { words.append(NSAttributedString(string:"\n" + preview.caution,attributes:[.foregroundColor:KeyInk.quiet,.font:UIFont.systemFont(ofSize:14)])) }
            body.attributedText = words
            yes.title = preview.confirm
            UIAccessibility.post(notification:.layoutChanged,argument:head)
        case .failed(let why): message = why; answer = KeyboardAnswer(); fill([])
        case .away:
            message = KeyWords.say(tidy ? "Keyboards can’t use the microphone. Speak in Veloxity, then come back and your words are here." : "This model runs in the app. Open Veloxity, let it write, then come back and the text is here.")
            fill([])
            if let onLeave { attach(onLeave) }
        }
        var running = false; if case .running = next { running = true }
        var failed = false; if case .failed = next { failed = true }
        let ready = !running && !answer.drafts.isEmpty && !asking
        state.show(message,shines:running)
        for view in [head,body,yes,no] as [UIView] { view.isHidden = !asking }
        pages.isHidden = asking || message != nil
        note.text = ready ? answer.note : nil
        note.isHidden = note.text?.isEmpty != false
        again.isHidden = !(ready || failed) || tidy
        insert.isHidden = !ready
        replace.isHidden = !ready || !canReplace
        // The likely one is the filled one.
        insert.strong = !(canReplace && answer.replaces)
        replace.strong = !insert.strong
        dots.count = ready ? answer.drafts.count : 0
        setNeedsLayout()
    }
    private static func dressed(_ text:String,fading:Int = 0) -> NSAttributedString {
        let look = NSMutableParagraphStyle()
        look.lineSpacing = 3
        look.alignment = .natural
        let words = NSMutableAttributedString(string:text,attributes:[.font:UIFont.systemFont(ofSize:18),.foregroundColor:KeyInk.text,.paragraphStyle:look])
        let count = text.utf16.count
        for step in 0..<min(fading,count) { words.addAttribute(.foregroundColor,value:KeyInk.text.withAlphaComponent(0.12 + 0.8 * CGFloat(step) / CGFloat(max(1,fading))),range:NSRange(location:count - 1 - step,length:1)) }
        return words
    }
    private func make() -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top:10,left:13,bottom:10,right:13)
        view.showsVerticalScrollIndicator = false
        view.alwaysBounceVertical = false
        view.tintColor = KeyInk.accent
        view.delegate = self
        view.accessibilityIdentifier = "answer.text"
        return view
    }
    private func fill(_ drafts:[String],arrives:Bool = false) {
        guard texts.map(\.text) != drafts else { return }
        let old = texts
        texts = drafts.map { let view = make(); view.attributedText = Self.dressed($0); pages.addSubview(view); return view }
        at = 0
        pages.contentOffset = .zero
        for view in old { KeyMotion.fade(0.14) { view.alpha = 0 } done:{ _ in view.removeFromSuperview() } }
        guard arrives else { return }
        for view in texts { view.alpha = 0 }
        KeyMotion.fade(0.24) { self.texts.forEach { $0.alpha = 1 } }
    }
    /// The newest letters come in from faint to full, so the text grows instead of jumping.
    private func stream(_ text:String) {
        if texts.count != 1 { fill([text]) }
        texts[0].attributedText = KeyMotion.still ? Self.dressed(text) : Self.dressed(text,fading:max(0,min(14,text.utf16.count - streamed.commonPrefix(with:text).utf16.count + 6)))
        streamed = text
        let bottom = texts[0].contentSize.height - texts[0].bounds.height
        if bottom > 0 { texts[0].contentOffset.y = bottom }
    }
    /// A keyboard may only open its own app from a tap, and SwiftUI's link is the way the system allows it.
    private func attach(_ leave:@escaping ()->URL?) {
        let host = _UIHostingView(rootView:AnyView(Link(destination:URL(string:"veloxity://keyboard")!) {
            Text(KeyWords.say("Open Veloxity")).font(.system(size:16,weight:.semibold)).foregroundStyle(Color(uiColor:KeyInk.onStrong))
                .padding(.horizontal,20).frame(height:40).background(Color(uiColor:KeyInk.strong),in:.capsule)
        }.accessibilityIdentifier("answer.open").environment(\.openURL,OpenURLAction { _ in
            guard let url = leave() else { return .discarded }
            return .systemAction(url)
        })))
        host.backgroundColor = .clear
        addSubview(host)
        link = host
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height, rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        guard w > 80, h > 80 else { return }
        func place(_ view:UIView,_ rect:CGRect) { view.frame = rtl ? CGRect(x:w - rect.maxX,y:rect.minY,width:rect.width,height:rect.height) : rect }
        let foot = h - 50
        let noted = note.isHidden ? 0 : ceil(note.sizeThatFits(CGSize(width:w - 36,height:60)).height) + 6
        let area = CGRect(x:0,y:0,width:w,height:foot - noted)
        if pages.frame != area { pages.frame = area }
        for (index,view) in texts.enumerated() { let frame = CGRect(x:CGFloat(index) * w,y:0,width:w,height:area.height); if view.frame != frame { view.frame = frame } }
        pages.contentSize = CGSize(width:CGFloat(texts.count) * w,height:area.height)
        place(note,CGRect(x:18,y:foot - noted,width:w - 36,height:noted))
        place(again,CGRect(x:6,y:foot + 1,width:again.worth + 24,height:44))
        var x = w - 10
        for button in [replace,insert].sorted(by:{ $0.strong && !$1.strong }) where !button.isHidden { let size = button.ideal; x -= size; place(button,CGRect(x:x,y:foot + 3,width:size,height:40)); x -= 2 }
        let lead = again.isHidden ? 18 : again.worth + 36
        dots.frame = CGRect(x:lead,y:foot + 3,width:max(0,min(x,w - 70) - lead - 4),height:40)
        if rtl { dots.frame.origin.x = w - dots.frame.maxX }
        state.frame = CGRect(x:18,y:14,width:w - 36,height:min(area.height - 10,state.sizeThatFits(CGSize(width:w - 36,height:area.height)).height))
        head.frame = CGRect(x:18,y:14,width:w - 36,height:head.sizeThatFits(CGSize(width:w - 36,height:60)).height)
        body.frame = CGRect(x:18,y:head.frame.maxY + 8,width:w - 36,height:min(foot - head.frame.maxY - 12,body.sizeThatFits(CGSize(width:w - 36,height:400)).height))
        var end = w - 10
        for button in [yes,no] { let size = button.ideal; end -= size; place(button,CGRect(x:end,y:foot + 3,width:size,height:40)); end -= 2 }
        link?.frame = CGRect(x:w / 2 - 120,y:foot - 6,width:240,height:46)
    }
    func scrollViewDidScroll(_ view:UIScrollView) {
        guard view === pages, view.bounds.width > 0, view.isDragging || view.isDecelerating || view.isTracking || texts.count > 1 else { return }
        let place = view.contentOffset.x / view.bounds.width
        dots.place = place
        let next = min(texts.count - 1,max(0,Int(place.rounded())))
        if next != at { at = next; UISelectionFeedbackGenerator().selectionChanged(); onPart?() }
    }
    func textViewDidChangeSelection(_ view:UITextView) { onPart?() }

    @objc private func pulled(_ pan:UIPanGestureRecognizer) {
        let y = pan.translation(in:superview).y, speed = pan.velocity(in:superview).y
        switch pan.state {
        case .changed: onPull?(max(0,y),speed,false)
        case .ended, .cancelled: onPull?(max(0,y),speed,true)
        default: break
        }
    }
}
extension AnswerPage:UIGestureRecognizerDelegate {
    override func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer, pan.view === self else { return true }
        let move = pan.velocity(in:self)
        // A long text scrolls first. The page moves once its top is reached.
        return move.y > abs(move.x) * 1.3 && (texts.indices.contains(at) ? texts[at].contentOffset.y <= 0 : true)
    }
    func gestureRecognizer(_ gesture:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool { false }
    func gestureRecognizer(_ gesture:UIGestureRecognizer,shouldBeRequiredToFailBy other:UIGestureRecognizer) -> Bool { other is UIPanGestureRecognizer && other.view is UITextView }
}

/// A word that can be pressed: filled for the likely choice, plain for the other.
final class WordButton:UIControl {
    private let label = UILabel()
    var act:(()->Void)?
    var title = "" { didSet { label.text = title; accessibilityLabel = title; superview?.setNeedsLayout() } }
    var strong:Bool { didSet { paint() } }
    init(strong:Bool) {
        self.strong = strong
        super.init(frame:.zero)
        label.textAlignment = .center
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
        addAction(UIAction { [weak self] _ in self?.act?() },for:.touchUpInside)
        paint()
    }
    required init?(coder:NSCoder) { fatalError() }
    var ideal:CGFloat { label.intrinsicContentSize.width + 34 }
    private func paint() { backgroundColor = strong ? KeyInk.strong : .clear; label.textColor = strong ? KeyInk.onStrong : KeyInk.text; label.font = .systemFont(ofSize:16.5,weight:strong ? .semibold : .medium) }
    override func layoutSubviews() { super.layoutSubviews(); label.frame = bounds; layer.cornerRadius = bounds.height / 2 }
    override var isHighlighted:Bool { didSet { alpha = isHighlighted ? 0.7 : 1; KeyMotion.spring(isHighlighted ? 0.1 : 0.36,isHighlighted ? 0 : 0.34) { self.transform = self.isHighlighted ? CGAffineTransform(scaleX:0.95,y:0.95) : .identity } } }
}

/// Which version is on screen. The mark stretches between two places while the page moves.
final class PageDots:UIControl {
    var onPick:((Int)->Void)?
    var count = 0 { didSet { place = 0; isHidden = count < 2; setNeedsDisplay(); accessibilityValue = "1 / \(count)" } }
    var place:CGFloat = 0 { didSet { setNeedsDisplay(); accessibilityValue = "\(Int(place.rounded()) + 1) / \(count)" } }
    override init(frame:CGRect) {
        super.init(frame:frame)
        isOpaque = false
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityLabel = KeyWords.say("Versions")
        accessibilityIdentifier = "answer.versions"
        addAction(UIAction { [weak self] _ in guard let self, count > 1 else { return }; onPick?((Int(place.rounded()) + 1) % count) },for:.touchUpInside)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func accessibilityIncrement() { onPick?(min(count - 1,Int(place.rounded()) + 1)) }
    override func accessibilityDecrement() { onPick?(max(0,Int(place.rounded()) - 1)) }
    override func draw(_ rect:CGRect) {
        guard count > 1 else { return }
        let size:CGFloat = 6, step:CGFloat = 13, start:CGFloat = 4, y = bounds.midY - size / 2
        KeyInk.line.setFill()
        for index in 0..<count { UIBezierPath(ovalIn:CGRect(x:start + CGFloat(index) * step,y:y,width:size,height:size)).fill() }
        let low = floor(place), part = place - low, from = start + (low + max(0,part * 2 - 1)) * step, to = start + (low + min(1,part * 2)) * step + size
        KeyInk.text.setFill()
        UIBezierPath(roundedRect:CGRect(x:from,y:y,width:to - from,height:size),cornerRadius:size / 2).fill()
    }
}

/// One line about what is going on. While it runs, a soft light passes through the letters.
final class ShineLabel:UIView {
    private let label = UILabel(), light = CAGradientLayer()
    override init(frame:CGRect) {
        super.init(frame:frame)
        label.font = .systemFont(ofSize:17)
        label.textColor = KeyInk.quiet
        label.numberOfLines = 0
        addSubview(label)
        light.startPoint = CGPoint(x:0,y:0.5); light.endPoint = CGPoint(x:1,y:0.5)
        light.colors = [UIColor(white:0,alpha:1).cgColor,UIColor(white:0,alpha:0.35).cgColor,UIColor(white:0,alpha:1).cgColor]
        light.locations = [-0.6,-0.3,0]
        isAccessibilityElement = true
        accessibilityIdentifier = "answer.state"
    }
    required init?(coder:NSCoder) { fatalError() }
    func show(_ text:String?,shines:Bool) {
        isHidden = text == nil
        accessibilityLabel = text
        if label.text != text { UIView.transition(with:label,duration:KeyMotion.still ? 0 : 0.2,options:[.transitionCrossDissolve,.beginFromCurrentState]) { self.label.text = text } }
        let runs = shines && text != nil && !KeyMotion.still
        label.layer.mask = runs ? light : nil
        guard runs else { light.removeAllAnimations(); return }
        guard light.animation(forKey:"shine") == nil else { return }
        let move = CABasicAnimation(keyPath:"locations")
        move.fromValue = [-0.6,-0.3,0]; move.toValue = [1,1.3,1.6]; move.duration = 1.6; move.repeatCount = .infinity
        light.add(move,forKey:"shine")
    }
    override func sizeThatFits(_ size:CGSize) -> CGSize { label.sizeThatFits(size) }
    override func layoutSubviews() { super.layoutSubviews(); label.frame = bounds; light.frame = label.bounds }
}
