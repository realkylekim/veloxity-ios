import UIKit

@MainActor protocol CandidateBarDelegate:AnyObject {
    func picked(_ item:Candidate)
    func tool(_ tool:CandidateBar.Tool)
    func hinted()
    /// The name was tapped, or dragged sideways. `open` runs from 0 to 1 while a finger holds it.
    func needled()
    func drawn(_ open:CGFloat,speed:CGFloat,done:Bool)
    func lineTapped()
    func submit()
    func quick(_ tool:QuickTool)
    func bring()
    func switchDot(_ step:Int)
}

/// The one row over the keys: the button of the assistant, the words someone may want next or the tools that fit what is
/// there, and the line to ask something. Each takes only the room it needs, and the row never changes its height.
final class CandidateBar:UIView,UIGestureRecognizerDelegate {
    enum Tool:String { case expand, undo }
    weak var delegate:(any CandidateBarDelegate)?
    let needle = NameButton()
    private let strip = QuickStrip()
    /// What one tap can do now. They stand where no words are offered.
    var tools:[QuickTool] { get { strip.tools } set { guard newValue != strip.tools else { return }; strip.show(newValue); setNeedsLayout() } }
    private let scroll = UIScrollView()
    private var cells:[CandidateCell] = [], spare:[CandidateCell] = []
    private let undo:UIButton
    private let more:UIButton
    private let entry = UILabel(), entryScroll = UIScrollView()
    private let send:LineSendButton, bring:UIButton
    private let caret = UIView()
    private(set) var items:[Candidate] = []
    private var dense = false
    private var hint:String?
    var showsMore = false
    var undoes = false { didSet { if undoes != oldValue { setNeedsLayout() } } }
    /// 0 is closed and 1 is the open line.
    var openness:CGFloat = 0 { didSet { setNeedsLayout() } }
    private var opened:Bool { openness > 0.5 }
    /// What the button at the end of the line does.
    var sendWord:String { get { send.word } set { if newValue != send.word { send.word = newValue; setNeedsLayout() } } }
    var canBring = false { didSet { setNeedsLayout() } }
    var running = false { didSet { if running != oldValue { send.running = running; setNeedsLayout() } } }
    /// The short name stands beside other words, and the invitation where there are none.
    private var name = "", invite = ""
    func name(_ name:String,invite:String) { self.name = name; self.invite = invite; setNeedsLayout() }
    private var placeholder = ""
    private var field:(before:String,marked:String,after:String) = ("","","")

    override init(frame:CGRect) {
        weak var me:CandidateBar?
        more = .worded("More",name:"All suggestions",id:"bar.more") { me?.delegate?.tool(.expand) }
        undo = .worded("Undo",id:"bar.undo") { me?.delegate?.tool(.undo) }
        undo.setTitleColor(KeyInk.text,for:.normal)
        bring = .worded("Paste",name:"Bring in a message or a screenshot",id:"line.bring") { me?.delegate?.bring() }
        send = LineSendButton(frame:.zero)
        super.init(frame:frame)
        me = self
        scroll.showsHorizontalScrollIndicator = false
        scroll.delaysContentTouches = false
        // The system blurs what is near the edge of a scroll view. Here that is all the words.
        if #available(iOS 26,*) { for edge in [scroll.topEdgeEffect,scroll.bottomEdgeEffect,scroll.leftEdgeEffect,scroll.rightEdgeEffect] { edge.isHidden = true } }
        entryScroll.showsHorizontalScrollIndicator = false
        entryScroll.isUserInteractionEnabled = false
        entry.font = .systemFont(ofSize:17)
        entry.isAccessibilityElement = true
        entry.accessibilityIdentifier = "line.entry"
        caret.backgroundColor = KeyInk.accent
        caret.layer.cornerRadius = 1
        entryScroll.addSubview(entry)
        entryScroll.addSubview(caret)
        send.addAction(UIAction { [weak self] _ in self?.delegate?.submit() },for:.touchUpInside)
        needle.addAction(UIAction { [weak self] _ in self?.delegate?.needled() },for:.touchUpInside)
        strip.onPick = { [weak self] tool in self?.delegate?.quick(tool) }
        for view in [scroll,strip,undo,more,entryScroll,bring,send,needle] { addSubview(view) }
        let pull = UIPanGestureRecognizer(target:self,action:#selector(pulled))
        pull.delegate = self
        addGestureRecognizer(pull)
        addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(tapped)))
        gestureRecognizers?.last?.delegate = self
    }
    required init?(coder:NSCoder) { fatalError() }

    // MARK: Gestures

    override func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
        let point = gesture.location(in:self)
        if gesture is UITapGestureRecognizer { return opened && entryScroll.frame.contains(point) }
        guard let pan = gesture as? UIPanGestureRecognizer else { return true }
        let move = pan.velocity(in:self)
        return abs(move.x) > abs(move.y) && (opened ? items.isEmpty && !strip.frame.insetBy(dx:0,dy:-6).contains(strip.isHidden ? CGPoint(x:-99,y:-99) : point) : needle.frame.insetBy(dx:-6,dy:-6).contains(point))
    }
    private var pullsLine = true
    private var way:CGFloat { effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1 }
    @objc private func pulled(_ pan:UIPanGestureRecognizer) {
        let x = pan.translation(in:self).x * way, room = max(120,bounds.width - 60), speed = pan.velocity(in:self).x * way
        switch pan.state {
        case .began: pullsLine = !opened || needle.frame.insetBy(dx:-10,dy:-10).contains(pan.location(in:self))
        case .changed:
            if pullsLine { delegate?.drawn(min(1.04,max(0,(opened ? 1 : 0) + x / room)),speed:0,done:false) }
            // An empty line slides to the next Dot.
            else if field.before.isEmpty { entryScroll.transform = CGAffineTransform(translationX:x * way * 0.35,y:0); entryScroll.alpha = 1 - min(0.7,abs(x) / 160) }
        case .ended, .cancelled:
            if pullsLine {
                let at = (opened ? 1 : 0) + x / room
                delegate?.drawn(at + speed / room * 0.16 > 0.5 ? 1 : 0,speed:abs(speed) / room,done:true)
            } else {
                if abs(x) > 46 || abs(speed) > 500, field.before.isEmpty { delegate?.switchDot(x < 0 ? 1 : -1); entryScroll.transform = CGAffineTransform(translationX:x < 0 ? 36 * way : -36 * way,y:0) }
                KeyMotion.spring(0.36,0.16) { self.entryScroll.transform = .identity; self.entryScroll.alpha = 1 }
            }
        default: break
        }
    }
    @objc private func tapped() { delegate?.lineTapped() }

    // MARK: What it shows

    func line(_ field:(before:String,marked:String,after:String),placeholder:String,ready:Bool) {
        self.field = field
        self.placeholder = placeholder
        let words = NSMutableAttributedString(), ink:[NSAttributedString.Key:Any] = [.foregroundColor:KeyInk.text,.font:UIFont.systemFont(ofSize:17)]
        let empty = (field.before + field.marked + field.after).isEmpty
        if empty { words.append(NSAttributedString(string:placeholder,attributes:[.foregroundColor:KeyInk.quiet,.font:UIFont.systemFont(ofSize:17)])) }
        else {
            words.append(NSAttributedString(string:field.before,attributes:ink))
            words.append(NSAttributedString(string:field.marked,attributes:ink.merging([.underlineStyle:NSUnderlineStyle.single.rawValue,.underlineColor:KeyInk.quiet]) { a,_ in a }))
            words.append(NSAttributedString(string:field.after,attributes:ink))
        }
        entry.attributedText = words
        entry.accessibilityLabel = placeholder
        entry.accessibilityValue = field.before + field.marked + field.after
        send.isEnabled = ready || running
        setNeedsLayout()
        placeEntry()
    }
    private func placeEntry() {
        let size = entry.intrinsicContentSize, room = entryScroll.bounds
        guard room.width > 0 else { return }
        let rtl = way < 0
        entry.frame = CGRect(x:0,y:0,width:max(size.width,room.width),height:room.height)
        entry.textAlignment = rtl ? .right : .left
        let at = ((field.before + field.marked) as NSString).size(withAttributes:[.font:UIFont.systemFont(ofSize:17)]).width
        caret.frame = CGRect(x:rtl ? entry.frame.width - at - 1 : at,y:room.height / 2 - 11,width:2,height:22)
        entryScroll.contentOffset.x = rtl ? max(0,entry.frame.width - at - room.width + 12) : max(0,min(at + 18 - room.width,entry.frame.width + 4 - room.width))
    }
    /// The cursor breathes while the keys type here.
    var typing = false {
        didSet {
            guard typing != oldValue else { return }
            caret.isHidden = !typing
            caret.layer.removeAnimation(forKey:"blink")
            guard typing, !KeyMotion.still else { return }
            let blink = CAKeyframeAnimation(keyPath:"opacity")
            blink.values = [1,1,0,0,1]; blink.keyTimes = [0,0.45,0.6,0.9,1]; blink.duration = 1.1; blink.repeatCount = .infinity
            caret.layer.add(blink,forKey:"blink")
        }
    }

    /// `hint` comes from the writing model and stays apart from the engine's own words.
    func show(_ next:[Candidate],dense:Bool,hint:String?) {
        guard next != items || dense != self.dense || hint != self.hint else { return }
        items = next; self.dense = dense; self.hint = hint
        let texts = (hint.map { [$0] } ?? []) + next.prefix(dense ? 28 : 6).map(\.text)
        let quoted = !dense && next.first?.kind == .raw
        var kept = Dictionary(grouping:cells,by:\.text)
        var list:[CandidateCell] = []
        for (index,text) in texts.enumerated() {
            let at = index - (hint == nil ? 0 : 1)
            // The marked one is what Space puts in. For an alphabet that is a correction or a shortcut, and nothing else.
            let kind = at >= 0 ? next[at].kind : .prediction
            let main = dense ? at == 0 && kind != .prediction && kind != .emoji : at == (quoted ? 1 : 0) && (kind == .correction || kind == .phrase)
            let cell:CandidateCell
            // A word that is still offered moves to its new place instead of being drawn again.
            if let known = kept[text]?.first { kept[text]!.removeFirst(); cell = known; cell.fresh = false }
            else { cell = spare.popLast() ?? make(); cell.fresh = true; cell.alpha = 0; cell.transform = .identity; scroll.addSubview(cell) }
            cell.show(text,quoted:at == 0 && quoted,main:main,hint:at < 0,position:index + 1,line:!dense && index < texts.count - 1)
            list.append(cell)
        }
        for cell in kept.values.joined() {
            KeyMotion.fade(0.09) { cell.alpha = 0 } done:{ [weak self] _ in guard let self, !cells.contains(cell) else { return }; cell.removeFromSuperview(); if spare.count < 30, !spare.contains(cell) { spare.append(cell) } }
        }
        cells = list
        scroll.setContentOffset(.zero,animated:false)
        setNeedsLayout()
    }
    private func make() -> CandidateCell {
        let cell = CandidateCell()
        cell.addAction(UIAction { [weak self,weak cell] _ in
            guard let self, let cell, let index = cells.firstIndex(of:cell) else { return }
            if hint != nil, index == 0 { delegate?.hinted(); return }
            let at = index - (hint == nil ? 0 : 1)
            if items.indices.contains(at) { delegate?.picked(items[at]) }
        },for:.touchUpInside)
        return cell
    }

    // MARK: Layout

    private func mirrored(_ rect:CGRect) -> CGRect { way > 0 ? rect : CGRect(x:bounds.width - rect.maxX,y:rect.minY,width:rect.width,height:rect.height) }
    /// Alone, or beside a few tools, the button carries its name. Beside words, or more tools than fit, it is only the sign.
    private var caption:String { !cells.isEmpty || needle.worth(invite) + strip.need + (undoes ? undo.worth + 28 : 0) + 12 > bounds.width ? "" : invite }
    private var needleWide:CGFloat {
        guard !name.isEmpty else { return 0 }
        let shut = needle.worth(caption)
        return shut + (min(NameButton.side,bounds.height - 7) - shut) * min(1,max(0,openness))
    }
    /// Where the surface rests, closed and open. It keeps the same distance to the edge as the keys.
    var disc:CGRect { let side = min(38,bounds.height - 7); return mirrored(CGRect(x:4,y:(bounds.height - side) / 2 - 1,width:needleWide,height:side)) }
    var whole:CGRect { let side = min(38,bounds.height - 7); return CGRect(x:4,y:(bounds.height - side) / 2 - 1,width:bounds.width - 8,height:side) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let high = bounds.height - 2, t = min(1,max(0,openness)), listed = !cells.isEmpty
        let left = 4 + (name.isEmpty ? 0 : disc.width + 4)
        let undoWide = undoes ? undo.worth + 28 : 0
        let fade = max(0,1 - t * 2.4), empty = (field.before + field.marked + field.after).isEmpty
        let mute = name.isEmpty && !invite.isEmpty && !listed && !opened && strip.tools.isEmpty
        needle.show(mute ? invite : opened ? "" : caption,name:invite.isEmpty ? name : invite,open:t,ready:!name.isEmpty)
        needle.frame = mute ? CGRect(x:4,y:disc.minY,width:max(0,bounds.width - undoWide - 8),height:disc.height) : disc
        needle.isHidden = !mute && name.isEmpty
        undo.isHidden = !undoes || opened
        undo.alpha = fade
        undo.frame = mirrored(CGRect(x:bounds.width - undoWide - 4,y:0,width:undoWide,height:high))
        // Open: the line, with words beside it only while a syllable is being made.
        let inner = max(0,(t - 0.45) / 0.55)
        for view in [entryScroll,bring,send] as [UIView] { view.isHidden = !opened; view.alpha = inner }
        let sendWide = send.worth + 26
        send.frame = mirrored(CGRect(x:whole.maxX - sendWide - 3,y:whole.minY + 3,width:sendWide,height:whole.height - 6))
        // Tools and pasting are offered until something has been written.
        let tooled = !strip.tools.isEmpty && !listed && (!opened || empty)
        let brings = canBring && !(opened && listed) && empty && !tooled
        let bringWide = bring.worth + 22
        bring.isHidden = !opened || !brings
        bring.frame = mirrored(CGRect(x:whole.maxX - sendWide - bringWide - 5,y:0,width:bringWide,height:high))
        let end = whole.maxX - sendWide - (brings ? bringWide + 6 : 8)
        let asked = min((end - left) * 0.42,ceil((placeholder as NSString).size(withAttributes:[.font:UIFont.systemFont(ofSize:17)]).width) + 10)
        let words = opened && listed ? max(84,(end - left) * 0.34) : opened && tooled ? asked : end - left
        entryScroll.bounds.size = CGSize(width:max(0,words),height:high)
        entryScroll.center = CGPoint(x:mirrored(CGRect(x:left,y:0,width:words,height:high)).midX,y:high / 2)
        placeEntry()
        more.isHidden = !(showsMore && dense && items.count > 6) || opened
        let start = opened ? left + words + 8 : left, stop = opened ? end : more.isHidden ? bounds.width - 4 : bounds.width - more.worth - 26
        more.frame = mirrored(CGRect(x:bounds.width - more.worth - 24,y:0,width:more.worth + 20,height:high))
        scroll.isHidden = !listed
        scroll.alpha = opened ? inner : fade
        scroll.frame = mirrored(CGRect(x:start,y:0,width:max(0,stop - start),height:high))
        strip.isHidden = !tooled
        strip.alpha = opened ? inner : fade
        strip.frame = mirrored(CGRect(x:start,y:whole.minY,width:max(0,(opened ? end : bounds.width - max(4,undoWide)) - start),height:whole.height))
        layoutCells(high)
    }
    private func layoutCells(_ high:CGFloat) {
        guard !cells.isEmpty, scroll.bounds.width > 0 else { return }
        var widths = cells.map { min(scroll.bounds.width * 0.8,$0.ideal + (dense ? 22 : 18)) }
        let total = widths.reduce(0,+)
        // Three words share the row evenly, as on the system keyboard.
        if !dense, total < scroll.bounds.width {
            let even = scroll.bounds.width / CGFloat(widths.count)
            widths = widths.allSatisfy { $0 <= even } ? widths.map { _ in even } : widths.map { $0 + (scroll.bounds.width - total) / CGFloat(widths.count) }
        }
        var x:CGFloat = 0
        for (index,cell) in cells.enumerated() {
            let frame = CGRect(x:x,y:0,width:widths[index],height:high)
            x += widths[index]
            if cell.fresh {
                UIView.performWithoutAnimation { cell.frame = frame; cell.layoutIfNeeded() }
                cell.fresh = false
                if index < 9, !KeyMotion.still { cell.transform = CGAffineTransform(translationX:0,y:3); KeyMotion.spring(0.24,0.1) { cell.transform = .identity } }
                KeyMotion.fade(0.12) { cell.alpha = 1 }
            } else {
                if cell.alpha < 1 { KeyMotion.fade(0.1) { cell.alpha = 1 } }
                if cell.frame != frame { if index < 9, window != nil { KeyMotion.spring(0.26,0.08) { cell.frame = frame; cell.layoutIfNeeded() } } else { cell.frame = frame } }
            }
        }
        scroll.contentSize = CGSize(width:x,height:high)
    }
}

private final class CandidateCell:UIControl {
    private let label = UILabel(), back = UIView(), line = UIView()
    var fresh = true
    private(set) var text = ""
    override init(frame:CGRect) {
        super.init(frame:frame)
        back.layer.cornerRadius = 10
        back.layer.cornerCurve = .continuous
        back.isUserInteractionEnabled = false
        label.textAlignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        line.backgroundColor = KeyInk.line
        for view in [back,label,line] { addSubview(view) }
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
    required init?(coder:NSCoder) { fatalError() }
    var ideal:CGFloat { max(26,label.intrinsicContentSize.width) }
    private var main = false
    func show(_ text:String,quoted:Bool,main:Bool,hint:Bool,position:Int,line shows:Bool) {
        self.text = text
        self.main = main
        label.text = quoted ? "“" + text + "”" : text
        TaiwanFlag.mend(label)
        label.font = .systemFont(ofSize:18.5,weight:main ? .medium : .regular)
        label.textColor = hint ? KeyInk.accentText : KeyInk.text
        line.isHidden = !shows
        accessibilityLabel = text
        accessibilityHint = hint ? KeyWords.say("Suggested by Intelligence") : nil
        accessibilityIdentifier = "candidate.\(position)"
        paint()
    }
    override var isHighlighted:Bool { didSet { paint(); KeyMotion.spring(isHighlighted ? 0.1 : 0.34,isHighlighted ? 0 : 0.3) { self.label.transform = self.isHighlighted ? CGAffineTransform(scaleX:0.93,y:0.93) : .identity } } }
    private func paint() { back.backgroundColor = isHighlighted ? KeyInk.pressed : main ? KeyInk.letter : .clear }
    override func layoutSubviews() {
        super.layoutSubviews()
        back.frame = bounds.insetBy(dx:2,dy:5)
        label.bounds.size = CGSize(width:max(0,bounds.width - 12),height:bounds.height)
        label.center = CGPoint(x:bounds.midX,y:bounds.midY)
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        line.frame = CGRect(x:rtl ? 0 : bounds.width - 0.5,y:bounds.height * 0.3,width:1,height:bounds.height * 0.4)
    }
}

final class LineSendButton:UIControl {
    private let label = UILabel()
    var word = "Ask" { didSet { write() } }
    var running = false { didSet { write(); if running { isEnabled = true } } }
    var worth:CGFloat { ceil(label.intrinsicContentSize.width) }
    override init(frame:CGRect) {
        super.init(frame:frame)
        backgroundColor = KeyInk.strong
        label.font = .systemFont(ofSize:16,weight:.semibold)
        label.textColor = KeyInk.onStrong
        label.textAlignment = .center
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "line.send"
        write()
    }
    required init?(coder:NSCoder) { fatalError() }
    private func write() { label.text = KeyWords.say(running ? "Stop" : word); accessibilityLabel = label.text }
    override func point(inside point:CGPoint,with event:UIEvent?) -> Bool { bounds.insetBy(dx:-6,dy:-7).contains(point) }
    override func layoutSubviews() { super.layoutSubviews(); label.frame = bounds; layer.cornerRadius = bounds.height / 2 }
    override var isEnabled:Bool { didSet { label.alpha = isEnabled ? 1 : 0.6; backgroundColor = isEnabled ? KeyInk.strong : KeyInk.strong.withAlphaComponent(0.3) } }
    override var isHighlighted:Bool { didSet { KeyMotion.spring(isHighlighted ? 0.1 : 0.36,isHighlighted ? 0 : 0.36) { self.transform = self.isHighlighted ? CGAffineTransform(scaleX:0.92,y:0.92) : .identity } } }
}
