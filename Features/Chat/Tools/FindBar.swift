import UIKit

/// Finds words in the open chat. It takes the place of the header, marks every match in the messages themselves and
/// steps through them.
final class FindBar:UIView,UITextFieldDelegate {
    private weak var room:NativeWorkspace?
    private let glass = UIVisualEffectView(effect:glassMaterial(interactive:true))
    private let field = UITextField()
    private let count = UILabel()
    private let up = PressFeedbackButton(type:.custom), down = PressFeedbackButton(type:.custom)
    /// Message, and which match inside it.
    private var hits:[(row:Int,part:Int)] = []
    private var current = 0
    private var covered:[UIView] = []

    static func show(in room:NativeWorkspace) {
        let stage = room.outermost.view!
        guard !stage.subviews.contains(where:{ $0 is FindBar }) else { return }
        let bar = FindBar(room)
        stage.install(bar)
        let safe = stage.safeAreaLayoutGuide
        let wide = bar.widthAnchor.constraint(equalTo:room.view.widthAnchor,constant:-24)
        wide.priority = .init(999)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo:safe.topAnchor,constant:4),bar.centerXAnchor.constraint(equalTo:room.view.centerXAnchor),
            wide,bar.widthAnchor.constraint(lessThanOrEqualToConstant:620),bar.heightAnchor.constraint(greaterThanOrEqualToConstant:50)
        ])
        stage.layoutIfNeeded()
        // The header's own buttons would sit half under it.
        let strip = bar.frame
        bar.covered = stage.subviews.filter { $0 !== bar && !$0.isHidden && $0.alpha > 0.5 && $0.bounds.height < 70 && $0.frame.intersects(strip) }
        bar.alpha = 0
        let still = UIAccessibility.isReduceMotionEnabled
        if !still { bar.transform = CGAffineTransform(translationX:0,y:-14).scaledBy(x:0.94,y:0.94) }
        UIView.animate(withDuration:0.42,delay:0,usingSpringWithDamping:0.84,initialSpringVelocity:0,options:[.allowUserInteraction]) {
            bar.alpha = 1
            bar.transform = .identity
            bar.covered.forEach { $0.alpha = 0 }
        }
        bar.field.becomeFirstResponder()
    }

    private init(_ room:NativeWorkspace) {
        self.room = room
        super.init(frame:.zero)
        accessibilityIdentifier = "find-bar"
        install(glass)
        glass.pinEdges(to:self)
        glass.contentView.backgroundColor = glass.effect == nil ? TideTheme.button.color : .clear
        let lens = UIImageView(image:glyph("magnifyingglass"))
        lens.tintColor = TideTheme.secondary.color
        lens.contentMode = .scaleAspectFit
        field.font = .face(forTextStyle:.body)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = TideTheme.ink.color
        field.tintColor = TideTheme.controlAccent.color
        field.attributedPlaceholder = NSAttributedString(string:L10n.string("Find in chat",table:.common),attributes:[.foregroundColor:TideTheme.secondary.color])
        field.accessibilityLabel = L10n.string("Find in chat",table:.common)
        field.returnKeyType = .search
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.delegate = self
        field.addAction(UIAction { [weak self] _ in self?.search() },for:.editingChanged)
        count.font = UIFontMetrics(forTextStyle:.footnote).scaledFont(for:.monospacedDigitSystemFont(ofSize:13,weight:.regular))
        count.textColor = TideTheme.secondary.color
        count.setContentCompressionResistancePriority(.required,for:.horizontal)
        count.setContentHuggingPriority(.required,for:.horizontal)
        let shut = PressFeedbackButton(type:.custom)
        for (button,icon,name,work) in [(up,"chevron.up",words("Previous match"),{ [weak self] in self?.step(-1) }),(down,"chevron.down",words("Next match"),{ [weak self] in self?.step(1) }),
                                        (shut,"xmark",L10n.string("Close",table:.common),{ [weak self] in self?.close() })] as [(UIButton,String,String,()->Void)] {
            button.setImage(icon == "chevron.up" ? glyph("chevron.down")?.withOrientation(.down) : glyph(icon),for:.normal)
            button.tintColor = TideTheme.ink.color
            button.accessibilityLabel = name
            button.widthAnchor.constraint(equalToConstant:40).isActive = true
            button.addAction(UIAction { _ in work() },for:.touchUpInside)
        }
        let line = UIStackView(arrangedSubviews:[lens,field,count,up,down,shut])
        line.alignment = .fill
        line.setCustomSpacing(10,after:lens)
        line.setCustomSpacing(8,after:field)
        line.setCustomSpacing(4,after:count)
        lens.widthAnchor.constraint(equalToConstant:19).isActive = true
        glass.contentView.install(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo:glass.contentView.leadingAnchor,constant:17),line.trailingAnchor.constraint(equalTo:glass.contentView.trailingAnchor,constant:-6),
            line.topAnchor.constraint(equalTo:glass.contentView.topAnchor),line.bottomAnchor.constraint(equalTo:glass.contentView.bottomAnchor)
        ])
        paint()
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() { super.layoutSubviews(); glass.roundGlass(bounds.height / 2) }
    override func didMoveToWindow() { super.didMoveToWindow(); if window == nil { finish() } }

    private func search() {
        guard let room else { return }
        let term = (field.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        hits = []
        if !term.isEmpty {
            for (row,turn) in (room.thread?.turns ?? []).enumerated() {
                let parts = TurnCell.matches(of:term,in:turn.content.isEmpty ? turn.files.map(\.name).joined(separator:" ") : turn.content).count
                hits += (0..<parts).map { (row,$0) }
            }
        }
        room.finding = term
        // The newest match is usually the one wanted.
        current = max(0,hits.count - 1)
        paint()
        show()
    }
    private func paint() {
        let any = !hits.isEmpty
        count.text = room?.finding.isEmpty != false ? "" : any ? "\(current + 1) / \(hits.count)" : L10n.string("No results",table:.common)
        for button in [up,down] { button.isEnabled = hits.count > 1; button.alpha = button.isEnabled ? 1 : 0.32 }
    }
    private func step(_ by:Int) {
        guard !hits.isEmpty else { return }
        current = (current + by + hits.count) % hits.count
        TouchFeedback.shared.play(.detent)
        paint()
        show()
        UIAccessibility.post(notification:.announcement,argument:count.text)
    }
    private func show() {
        guard let room else { return }
        room.findingAt = hits.indices.contains(current) ? hits[current] : nil
        room.paintMatches()
        if let hit = room.findingAt { room.revealMessage(hit.row) }
    }
    func textFieldShouldReturn(_ textField:UITextField) -> Bool { step(-1); return false }
    override func accessibilityPerformEscape() -> Bool { close(); return true }

    private func finish() {
        room?.finding = ""
        room?.findingAt = nil
        room?.paintMatches()
        covered.forEach { $0.alpha = 1 }
        covered = []
    }
    func close() {
        field.resignFirstResponder()
        isUserInteractionEnabled = false
        let back = covered
        finish()
        back.forEach { $0.alpha = 0 }
        UIView.animate(withDuration:0.24,delay:0,options:[.curveEaseOut]) {
            self.alpha = 0
            back.forEach { $0.alpha = 1 }
            if !UIAccessibility.isReduceMotionEnabled { self.transform = CGAffineTransform(translationX:0,y:-12).scaledBy(x:0.95,y:0.95) }
        } completion:{ _ in self.removeFromSuperview() }
    }
}

private extension UIImage {
    func withOrientation(_ orientation:UIImage.Orientation) -> UIImage? {
        cgImage.map { UIImage(cgImage:$0,scale:scale,orientation:orientation).withRenderingMode(.alwaysTemplate) }
            ?? UIImage(icon:"chevron.up",withConfiguration:UIImage.SymbolConfiguration(pointSize:15,weight:.regular))
    }
}

extension NativeWorkspace {
    /// Marks the matches in the rows on screen. Rows that arrive later are marked as they are built.
    func paintMatches() {
        for case let cell as TurnCell in table.visibleCells {
            guard let row = table.indexPath(for:cell)?.row else { continue }
            markMatches(in:cell,row:row)
        }
    }
    func markMatches(in cell:TurnCell,row:Int) {
        cell.mark(finding,current:findingAt?.row == row ? findingAt?.part : nil)
    }
}

extension TurnCell {
    static func matches(of term:String,in text:String) -> [NSRange] {
        guard !term.isEmpty else { return [] }
        let whole = text as NSString
        var from = 0, result:[NSRange] = []
        while from < whole.length {
            let found = whole.range(of:term,options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive],range:NSRange(location:from,length:whole.length - from),locale:.current)
            guard found.location != NSNotFound, found.length > 0 else { break }
            result.append(found)
            from = NSMaxRange(found)
        }
        return result
    }
    /// Colours the matches behind the words. The words themselves are left alone.
    func mark(_ term:String,current:Int?) {
        func paint(_ text:NSAttributedString?) -> NSAttributedString? {
            guard let text else { return nil }
            let copy = NSMutableAttributedString(attributedString:text), all = NSRange(location:0,length:text.length)
            copy.enumerateAttribute(Self.found,in:all) { value,range,_ in
                guard value != nil else { return }
                copy.removeAttribute(Self.found,range:range)
                copy.removeAttribute(.backgroundColor,range:range)
            }
            let ranges = Self.matches(of:term,in:text.string)
            for (index,range) in ranges.enumerated() {
                let here = index == (current.map { min($0,ranges.count - 1) } ?? -1)
                copy.addAttributes([Self.found:true,.backgroundColor:TideTheme.controlAccent.color.withAlphaComponent(here ? 0.62 : 0.24)],range:range)
            }
            return copy
        }
        func visit(_ view:UIView) {
            if let answer = view as? UITextView {
                if !term.isEmpty || answer.hasMarks(Self.found) { answer.attributedText = paint(answer.attributedText) }
                return
            }
            if let label = view as? UILabel {
                if !term.isEmpty || label.attributedText?.hasMarks(Self.found) == true { label.attributedText = paint(label.attributedText) }
                return
            }
            view.subviews.forEach(visit)
        }
        if let bubble = bubbleView { visit(bubble) }
    }
    private static let found = NSAttributedString.Key("veloxity.found")

    /// Answers a jump: the message lifts a little and settles.
    func nudge() {
        guard let bubble = bubbleView, !UIAccessibility.isReduceMotionEnabled else { return }
        UIView.animate(withDuration:0.16,delay:0,options:[.curveEaseOut,.allowUserInteraction]) { bubble.transform = CGAffineTransform(scaleX:1.025,y:1.025) } completion:{ _ in
            UIView.animate(withDuration:0.42,delay:0,usingSpringWithDamping:0.6,initialSpringVelocity:0,options:.allowUserInteraction) { bubble.transform = .identity }
        }
    }
}
private extension NSAttributedString {
    func hasMarks(_ key:NSAttributedString.Key) -> Bool {
        var found = false
        enumerateAttribute(key,in:NSRange(location:0,length:length)) { value,_,stop in if value != nil { found = true; stop.pointee = true } }
        return found
    }
}
private extension UITextView { func hasMarks(_ key:NSAttributedString.Key) -> Bool { attributedText?.hasMarks(key) == true } }
